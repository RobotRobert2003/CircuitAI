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
// failed three times. A ground builder not already standing dry inside the engine's build
// range (buildDistance + the geo's model radius, less a 16-elmo margin for height) first
// moves to the nearest dry stand in that range it reaches without wading; the build order
// is then queued behind the move. No dry stand: the old direct order. One BFS per Execute
// (start and idle only, see CTerrainManager::FindDryBuildStand).
short CBGeoTask::ParkOnDryStand(CCircuitUnit* unit, int frame)
{
	CCircuitAI* circuit = manager->GetCircuit();
	if (unit->GetCircuitDef()->IsAbleToFly()) return UNIT_CMD_OPTION;
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const AIFloat3 upos = unit->GetPos(frame);
	const float reach = EngineBuildRange(unit) - SQUARE_SIZE * 2;
	if ((upos.SqDistance2D(buildPos) <= SQUARE(reach))
		&& (terrainMgr->GetAreaData()->GetElevationAt(upos.x, upos.z) >= 0.f))
	{
		return UNIT_CMD_OPTION;  // dry and in range: build from here
	}
	const AIFloat3 stand = terrainMgr->FindDryBuildStand(unit, buildPos, reach);
	if (!geom::is_valid(stand) || (stand.SqDistance2D(upos) < SQUARE(SQUARE_SIZE * 4))) {
		return UNIT_CMD_OPTION;
	}
	TRY_UNIT(circuit, unit,
		unit->CmdMoveTo(stand, UNIT_CMD_OPTION, frame + FRAMES_PER_SEC * 60);
	)
	circuit->LOG("[GeoStand] builder=%i %s at %.0f,%.0f parks at %.0f,%.0f (%.0f from site %.0f,%.0f, reach %.0f)",
			unit->GetId(), unit->GetCircuitDef()->GetDef()->GetName(), upos.x, upos.z, stand.x, stand.z,
			std::sqrt(stand.SqDistance2D(buildPos)), buildPos.x, buildPos.z, reach);
	return UNIT_COMMAND_OPTION_SHIFT_KEY;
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
