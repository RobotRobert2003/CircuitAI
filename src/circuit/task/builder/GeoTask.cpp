/*
 * GeoTask.cpp
 *
 *  Created on: Jun 25, 2021
 *      Author: rlcevg
 */

#include "task/builder/GeoTask.h"
#include "module/TaskModule.h"
#include "module/EconomyManager.h"
#include "resource/EnergyManager.h"
#include "terrain/TerrainManager.h"
#include "unit/CircuitUnit.h"
#include "unit/ally/AllyUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include <algorithm>
#include <cmath>

#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"

#include "AISCommands.h"
#include "Log.h"

namespace circuit {

using namespace springai;

CBGeoTask::CBGeoTask(ITaskModule* mgr, Priority priority,
					 CCircuitDef* buildDef, int spotId, const AIFloat3& position,
					 SResource cost, int timeout)
		: IBuilderTask(mgr, priority, buildDef, position, Type::BUILDER, BuildType::GEO, cost, 0.f, timeout)
		, spotId(spotId)
{
	SetBuildPos(position);
	manager->GetCircuit()->GetEconomyManager()->SetOpenGeoSpot(spotId, false);
}

CBGeoTask::CBGeoTask(ITaskModule* mgr)
		: IBuilderTask(mgr, Type::BUILDER, BuildType::GEO)
		, spotId(-1)
{
}

CBGeoTask::~CBGeoTask()
{
}

void CBGeoTask::Cancel()
{
	if ((target == nullptr) && geom::is_valid(buildPos)) {
		if (spotId >= 0) {  // for broken Load
			manager->GetCircuit()->GetEconomyManager()->SetOpenGeoSpot(spotId, true);
		}
		IBuilderTask::SetBuildPos(-RgtVector);
	}
}

bool CBGeoTask::Execute(CCircuitUnit* unit)
{
	if ((unit == nullptr) || unit->IsDead() || IsDead() || (buildDef == nullptr)) return false;
	// Owner 2026-11-04: no geothermal or advanced geothermal plant under threat
	// or in reach of known (or ghost) enemy porc. Unstarted: dropped, the vent
	// reopens; started frame: the constructor falls back. Mirrors mex safety.
	if (DropIfUnsafe(unit, "execute")) return false;
	executors.insert(unit);

	CCircuitAI* circuit = manager->GetCircuit();
	TRY_UNIT(circuit, unit,
		unit->CmdPriority(ClampPriority());
	)

	const int frame = circuit->GetLastFrame();
    // A builder can arrive after another worker created the intended frame.
    // Reuse the normal recovery ownership mechanism rather than issuing a
    // second build over it. Adoption checks the exact requested definition.
    if (target == nullptr) AdoptStandingFrame(unit);
	const short buildOptions = ParkOnDryStand(unit, frame);
	if (target != nullptr) {
		TRY_UNIT(circuit, unit,
			unit->CmdRepair(target, buildOptions, CmdTimeout(frame));
		)
		return true;
	}
    // BAR transfers an upgraded geo to the owner of the geo underneath it.
    // Revalidate on execution, since ownership may change during travel.
    for (int id : circuit->GetCallback()->GetFriendlyUnitIdsIn(buildPos, 32.f, false)) {
        auto* friendly = circuit->GetFriendlyUnit(id);
        if (friendly && friendly->GetCircuitDef() && friendly->GetCircuitDef()->GetDef()->IsNeedGeo()
            && friendly->GetUnit()->GetTeam() != circuit->GetTeamId()) {
            circuit->LOG("[GeoDrop] ally geo on vent builder=%i site=%.0f,%.0f", unit->GetId(), buildPos.x, buildPos.z);
            manager->AbortTask(this);
            return false;
        }
    }
	if (!geom::is_valid(buildPos)) {  // cancelled meanwhile: nothing to build
		manager->AbortTask(this);
		return false;
	}
	if (!circuit->GetTerrainManager()->IsAllyLayoutBlocked(buildDef, buildPos, facing)
        && circuit->GetMap()->IsPossibleToBuildAt(buildDef->GetDef(), buildPos, facing)) {
		TRY_UNIT(circuit, unit,
			if (!BuildAtSite(unit, buildOptions, CmdTimeout(frame))) return false;
		)
	} else {
		circuit->LOG("[GeoDrop] site refused builder=%i site=%.0f,%.0f allyLayout=%i", unit->GetId(), buildPos.x, buildPos.z,
				int(circuit->GetTerrainManager()->IsAllyLayoutBlocked(buildDef, buildPos, facing)));
		// Fallback to Guard/Assist/Patrol
		manager->FallbackTask(unit);
		return false;
	}
	return true;
}

// Played (All That Simmers 12-17, team 1): the vent sits on an island in a lava lake. The
// engine walks a builder straight at it, into the lava (slowed, burning), and the order
// failed three times. A ground builder not already standing inside the engine's build
// range (buildDistance + the geo's model radius, 3D, less a 16-elmo margin) first moves to
// a dry stand in that range it reaches without wading; the build order is then queued
// behind the move. No dry stand: the old direct order. One BFS per call (start, idle and
// failed moves only, see CTerrainManager::FindDryBuildStand).
short CBGeoTask::ParkOnDryStand(CCircuitUnit* unit, int frame)
{
	CCircuitAI* circuit = manager->GetCircuit();
	if (unit->GetCircuitDef()->IsAbleToFly()) return UNIT_CMD_OPTION;
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const AIFloat3 upos = unit->GetPos(frame);
	const float reach = EngineBuildRange(unit) - SQUARE_SIZE * 2;
	if (SiteDist3(upos) <= reach) {
		stands.erase(unit);
		return UNIT_CMD_OPTION;  // in range: build from here
	}
	auto bad = badStands.find(unit);
	const AIFloat3 stand = terrainMgr->FindDryBuildStand(unit, buildPos, reach,
			(bad != badStands.end()) ? &bad->second : nullptr);
	if (!geom::is_valid(stand) || (stand.SqDistance2D(upos) < SQUARE(SQUARE_SIZE * 4))) {
		stands.erase(unit);
		return UNIT_CMD_OPTION;
	}
	stands[unit] = stand;
	TRY_UNIT(circuit, unit,
		unit->CmdMoveTo(stand, UNIT_CMD_OPTION, frame + FRAMES_PER_SEC * 60);
	)
	circuit->LOG("[GeoStand] builder=%i %s at %.0f,%.0f parks at %.0f,%.0f (%.0f from site %.0f,%.0f, reach %.0f)",
			unit->GetId(), unit->GetCircuitDef()->GetDef()->GetName(), upos.x, upos.z, stand.x, stand.z,
			SiteDist3(stand), buildPos.x, buildPos.z, reach);
	return UNIT_COMMAND_OPTION_SHIFT_KEY;
}

float CBGeoTask::SiteDist3(const AIFloat3& pos) const
{
	CTerrainManager* terrainMgr = manager->GetCircuit()->GetTerrainManager();
	const float siteY = std::max(0.f, terrainMgr->GetAreaData()->GetElevationAt(buildPos.x, buildPos.z));
	const float posY = std::max(0.f, terrainMgr->GetAreaData()->GetElevationAt(pos.x, pos.z));
	const float dy = posY - siteY;
	return std::sqrt(pos.SqDistance2D(buildPos) + dy * dy);
}

bool CBGeoTask::OrderBuildHere(CCircuitUnit* unit, short options, int frame)
{
	CCircuitAI* circuit = manager->GetCircuit();
	if (target != nullptr) {
		TRY_UNIT(circuit, unit,
			unit->CmdRepair(target, options, CmdTimeout(frame));
		)
		return true;
	}
	if (circuit->GetTerrainManager()->IsAllyLayoutBlocked(buildDef, buildPos, facing)
		|| !circuit->GetMap()->IsPossibleToBuildAt(buildDef->GetDef(), buildPos, facing))
	{
		return false;
	}
	TRY_UNIT(circuit, unit,
		if (!BuildAtSite(unit, options, CmdTimeout(frame))) return false;
	)
	return true;
}

// Pass 3 (g12, 12-17): the south lava vent's builder stood in range with the frame started,
// but every ~5 s IBuilderTask::Reevaluate saw it standing still inside a blocker cell
// (IsObstruct, the geo's own planned footprint and spacing) and sent it 64 elmos in a random
// direction ([ReachSnap] showed the MOVE), which replaced the repair; it drifted through the
// lava for minutes. A ground builder already inside the engine's 3D build range of its vent
// keeps its order: only the safety drop still applies. Out of range: the usual rules.
bool CBGeoTask::Reevaluate(CCircuitUnit* unit)
{
	if (!unit->GetCircuitDef()->IsAbleToFly() && geom::is_valid(buildPos)
		&& (SiteDist3(unit->GetPos(manager->GetCircuit()->GetLastFrame())) <= EngineBuildRange(unit)))
	{
		return !DropIfUnsafe(unit, "reevaluate");
	}
	return IBuilderTask::Reevaluate(unit);
}

void CBGeoTask::RemoveAssignee(CCircuitUnit* unit)
{
	stands.erase(unit);
	badStands.erase(unit);
	IBuilderTask::RemoveAssignee(unit);
}

// Pass 2 (g10, 12-17): with a stand, the builders still went idle 20-70 elmos short of it
// (173-218 from the vent, outside the 168 range) and a failed engine move was answered by a
// random 256-elmo hop. In stand mode an idle builder now (a) builds at once when it already
// stands inside the engine's 3D range (no engine walk), or (b) when it stopped short of its
// stand, marks that stand bad and parks on the next one; a failed move does (b) too. At most
// 8 such re-orders per task, then the old idle rules (3 fails and out). Every step is logged.
void CBGeoTask::OnUnitIdle(CCircuitUnit* unit)
{
	if (!IsDead() && (buildDef != nullptr) && geom::is_valid(buildPos) && (standKicks < 8)
		&& !unit->GetCircuitDef()->IsAbleToFly())
	{
		CCircuitAI* circuit = manager->GetCircuit();
		const int frame = circuit->GetLastFrame();
		const AIFloat3 upos = unit->GetPos(frame);
		const float d3 = SiteDist3(upos);
		const float range = EngineBuildRange(unit);
		auto it = stands.find(unit);
		if (d3 <= range - SQUARE_SIZE) {
			++standKicks;
			const bool ok = OrderBuildHere(unit, UNIT_CMD_OPTION, frame);
			circuit->LOG("[GeoKick] build-here builder=%i %s at %.0f,%.0f d3=%.0f range=%.0f target=%i ok=%i",
					unit->GetId(), unit->GetCircuitDef()->GetDef()->GetName(), upos.x, upos.z, d3, range,
					(target != nullptr) ? 1 : 0, int(ok));
			if (ok) return;
		} else if (it != stands.end()) {
			++standKicks;
			const AIFloat3 stand = it->second;
			badStands[unit].push_back(stand);
			const short options = ParkOnDryStand(unit, frame);
			circuit->LOG("[GeoKick] short-of-stand builder=%i %s at %.0f,%.0f d3=%.0f stand %.0f,%.0f off by %.0f, %s",
					unit->GetId(), unit->GetCircuitDef()->GetDef()->GetName(), upos.x, upos.z, d3, stand.x, stand.z,
					std::sqrt(upos.SqDistance2D(stand)), (options == UNIT_COMMAND_OPTION_SHIFT_KEY) ? "next stand" : "no other stand");
			if ((options == UNIT_COMMAND_OPTION_SHIFT_KEY) && OrderBuildHere(unit, options, frame)) return;
		}
	}
	IBuilderTask::OnUnitIdle(unit);
}

void CBGeoTask::OnUnitMoveFailed(CCircuitUnit* unit)
{
	CCircuitAI* circuit = manager->GetCircuit();
	if (!IsDead() && (buildDef != nullptr) && geom::is_valid(buildPos) && !unit->GetCircuitDef()->IsAbleToFly()) {
		const int frame = circuit->GetLastFrame();
		const AIFloat3 upos = unit->GetPos(frame);
		auto it = stands.find(unit);
		circuit->LOG("[GeoMoveFail] builder=%i %s at %.0f,%.0f d3=%.0f range=%.0f stand=%s kicks=%i",
				unit->GetId(), unit->GetCircuitDef()->GetDef()->GetName(), upos.x, upos.z, SiteDist3(upos),
				EngineBuildRange(unit), (it != stands.end()) ? "yes" : "no", standKicks);
		if (standKicks < 8) {
			++standKicks;
			if (it != stands.end()) badStands[unit].push_back(it->second);
			const short options = ParkOnDryStand(unit, frame);  // in range: UNIT_CMD_OPTION, build here
			if (OrderBuildHere(unit, options, frame)) return;
		}
	}
	IUnitTask::OnUnitMoveFailed(unit);
}

void CBGeoTask::SetBuildPos(const AIFloat3& pos)
{
	FindFacing(pos);
	IBuilderTask::SetBuildPos(pos);
}

#define SERIALIZE(stream, func)	\
	utils::binary_##func(stream, spotId);

bool CBGeoTask::Load(std::istream& is)
{
	IBuilderTask::Load(is);
	SERIALIZE(is, read)

	CCircuitAI* circuit = manager->GetCircuit();
	// TODO: Instead of IsSpotValid check IsPossibleToBuildAt
	if (circuit->GetEnergyManager()->IsSpotValid(spotId, GetPosition())) {
		spotId = -1;
#ifdef DEBUG_SAVELOAD
		manager->GetCircuit()->LOG("%s | spotId=%i", __PRETTY_FUNCTION__, spotId);
#endif
		return false;
	}
	circuit->GetEconomyManager()->SetOpenGeoSpot(spotId, false);
#ifdef DEBUG_SAVELOAD
	manager->GetCircuit()->LOG("%s | spotId=%i", __PRETTY_FUNCTION__, spotId);
#endif
	return true;
}

void CBGeoTask::Save(std::ostream& os) const
{
	IBuilderTask::Save(os);
	SERIALIZE(os, write)
}

} // namespace circuit
