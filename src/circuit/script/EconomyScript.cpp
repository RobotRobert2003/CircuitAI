/*
 * EconomyScript.cpp
 *
 *  Created on: Apr 19, 2019
 *      Author: rlcevg
 */

#include "script/EconomyScript.h"
#include "script/ScriptManager.h"
#include "module/EconomyManager.h"
#include "module/BuilderManager.h"
#include "resource/EnergyManager.h"
#include "spring/SpringMap.h"
#include "task/builder/BuilderTask.h"
#include "CircuitAI.h"
#include "terrain/TerrainManager.h"
#include "spring/SpringCallback.h"
#include "unit/ally/AllyUnit.h"
#include "unit/CircuitUnit.h"
#include "unit/CircuitDef.h"
#include "util/Utils.h"
#include "util/ExtAS.h"
#include "angelscript/include/angelscript.h"
#include "angelscript/add_on/scriptarray/scriptarray.h"

namespace circuit {

using namespace springai;

static IUnitTask* EnqueueWorkerEnergy(CEconomyManager* economy, CCircuitUnit* builder)
{
    if (!builder) return nullptr;
    return economy->UpdateEnergyTasks(builder->GetPos(economy->GetCircuit()->GetLastFrame()), builder, true);
}

// Explicit script opt-in. BAR permits an advanced geo over an owned T1 geo;
// its upgrade gadget retires/refunds the old unit on completion. Never reclaim
// the source here. Scan immutable vent positions, then only local occupants.
// D-465: airOnly serves only vents no ground claimant reaches (an AIR air
// constructor's theatre vents); those may lie inside an ally's zone, which
// that ally cannot build. Ground builders additionally need a 3D build stance
// (CanReachMex): CanReachAtSafe alone accepted a vent on a cliff-ringed
// plateau next to a connected sector (KI-640), and the builder stalled below.
// The coarse 128-elmo tests first (cheap, KI-640's 3D stance included). Played
// (All That Simmers 12-16): lava pools beside every vent left the vent's sector
// and the sector centres within build range out of the builder's area, so the
// coarse tests refused every vent there; a vent they refuse gets the fine
// slope-map test (CTerrainManager::CanReachBuildSpotFineSafe).
static bool CanReachGeo(CEconomyManager* economy, CTerrainManager* terrain, CCircuitUnit* builder,
        const AIFloat3& position, bool flying)
{
    const float range = builder->GetCircuitDef()->GetBuildDistance();
    if (terrain->CanReachAtSafe(builder, position, range) && (flying || economy->CanReachMex(builder, position))) return true;
    return !flying && terrain->CanReachBuildSpotFineSafe(builder, position, range);
}

static IUnitTask* EnqueueGeo(CEconomyManager* economy, CCircuitUnit* builder,
        CCircuitDef* definition, const AIFloat3& center, float radius, bool airOnly)
{
    if (!builder || !definition || radius <= 0.f || !definition->GetDef()->IsNeedGeo()
        || !builder->GetCircuitDef()->CanBuild(definition)) return nullptr;
    const bool flying = builder->GetCircuitDef()->IsAbleToFly();
    if (airOnly && !flying) return nullptr;
    auto* circuit = economy->GetCircuit();
    auto* manager = circuit->GetBuilderManager();
    auto* terrain = circuit->GetTerrainManager();
    const int frame = circuit->GetLastFrame();
    if (!definition->IsAvailable(frame)) return nullptr;
    const auto& sites = circuit->GetEnergyManager()->GetSpots();
    int chosen = -1;
    float best = radius * radius;
    for (size_t index = 0; index < sites.size(); ++index) {
        const auto& position = sites[index];
        const float distance = position.SqDistance2D(center);
        if (distance > best || (!airOnly && terrain->IsZoneAlly(position))
            || !economy->IsMexSpotSafe(builder, position)  // owner 2026-11-04: geo safety
            || !CanReachGeo(economy, terrain, builder, position, flying)
            || (airOnly && !economy->IsGeoAirOnly(position))
            || !terrain->CanBeBuiltAtSafe(definition, position)
            || terrain->IsAllyLayoutBlocked(definition, position, UNIT_NO_FACING)) continue;
        bool occupied = false;
        for (auto* task : manager->GetTasks(IBuilderTask::BuildType::GEO)) {
            if (task->GetPosition().SqDistance2D(position) < 64.f) { occupied = true; break; }
        }
        if (occupied) continue;
        for (int id : circuit->GetCallback()->GetFriendlyUnitIdsIn(position, 32.f, false)) {
            auto* friendly = circuit->GetFriendlyUnit(id);
            if (!friendly || !friendly->GetCircuitDef() || !friendly->GetCircuitDef()->GetDef()->IsNeedGeo()) continue;
            auto* owned = circuit->GetTeamUnit(id);
            if (!owned || !owned->IsFinished()
                || economy->GetEnergyMake(owned->GetCircuitDef()) >= economy->GetEnergyMake(definition)) {
                occupied = true; break;
            }
        }
        if (occupied || !circuit->GetMap()->IsPossibleToBuildAt(definition->GetDef(), position, UNIT_NO_FACING)) continue;
        best = distance;
        chosen = static_cast<int>(index);
    }
    if (chosen < 0) return nullptr;
    return manager->Enqueue(TaskB::Spot(IBuilderTask::BuildType::GEO,
        IBuilderTask::Priority::HIGH, definition, sites[chosen], chosen));
}

static IUnitTask* EnqueueLocalGeo(CEconomyManager* economy, CCircuitUnit* builder,
        CCircuitDef* definition, const AIFloat3& center, float radius)
{
    return EnqueueGeo(economy, builder, definition, center, radius, false);
}

static IUnitTask* EnqueueAirGeo(CEconomyManager* economy, CCircuitUnit* builder,
        CCircuitDef* definition, const AIFloat3& center, float radius)
{
    return EnqueueGeo(economy, builder, definition, center, radius, true);
}

static bool IsGeoAirOnly(CEconomyManager* economy, const AIFloat3& pos) { return economy->IsGeoAirOnly(pos); }

// The reach test EnqueueLocalGeo applies (coarse, then fine), for script crews joining a
// vent order and for the refusal log.
static bool CanReachGeoSpot(CEconomyManager* economy, CCircuitUnit* builder, const AIFloat3& pos)
{
    return builder && CanReachGeo(economy, economy->GetCircuit()->GetTerrainManager(), builder, pos, builder->GetCircuitDef()->IsAbleToFly());
}

// D-488: an order already queued within this distance of a vent owns it
// (matches GeoFortify.cpp).
static constexpr float FORTIFIED_GEO_TASK_RADIUS = 64.f;

// D-488: the CEconomyManager::GeoFortify code for builder and def at a forward vent.
static int GeoFortifyState(CEconomyManager* economy, CCircuitUnit* builder, CCircuitDef* definition,
        int spot, float maxThreat)
{
    AIFloat3 site;
    int facing = UNIT_NO_FACING;
    return static_cast<int>(economy->CheckGeoFortify(builder, definition, spot, maxThreat, site, facing));
}

// D-488: orders the fortified geo where it fits (over the standing plant when
// it stacks there); an order already at the vent is returned when builder can
// join it. Null otherwise; the script reads GeoFortifyState for the reason.
static IUnitTask* EnqueueFortifiedGeo(CEconomyManager* economy, CCircuitUnit* builder, CCircuitDef* definition,
        int spot, float maxThreat)
{
    AIFloat3 site;
    int facing = UNIT_NO_FACING;
    CCircuitUnit* frameUnit = nullptr;
    const auto state = economy->CheckGeoFortify(builder, definition, spot, maxThreat, site, facing, &frameUnit);
    auto* circuit = economy->GetCircuit();
    auto* manager = circuit->GetBuilderManager();
    if (state == CEconomyManager::GeoFortify::BUSY) {
        const AIFloat3& vent = circuit->GetEnergyManager()->GetSpots()[spot];
        for (auto* task : manager->GetTasks(IBuilderTask::BuildType::GEO)) {
            if (task->GetPosition().SqDistance2D(vent) < SQUARE(FORTIFIED_GEO_TASK_RADIUS)
                && !task->IsDead() && task->CanAssignTo(builder)) return task;
        }
        return nullptr;
    }
    if (state != CEconomyManager::GeoFortify::READY) return nullptr;
    return economy->EnqueueGeoFortify(definition, spot, site, facing, frameUnit);
}

static CCircuitUnit* OwnGeoAt(CEconomyManager* economy, int spot) { return economy->OwnGeoAt(spot); }

static void CEconomyManager_SetEnergyCondition(CEconomyManager* mgr, const CCircuitDef* cdef, int limit, float mi, float ei)
{
	mgr->SetEnergyCondition(const_cast<CCircuitDef*>(cdef), limit, mi, ei);
}

static int CEconomyManager_GetEnergyLimit(CEconomyManager* mgr, const CCircuitDef* cdef)
{
	return mgr->GetEnergyLimit(const_cast<CCircuitDef*>(cdef));
}

// D-290: the metal storage a definition adds to the team (UnitDef metalStorage).
// One engine definition read per call; called only when a reclaim is decided.
static float CEconomyManager_GetMetalStorageOf(CEconomyManager* mgr, const CCircuitDef* cdef)
{
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr) || (mgr->GetMetalRes() == nullptr)) {
		return 0.f;
	}
	return std::max(0.f, cdef->GetDef()->GetStorage(mgr->GetMetalRes()));
}

static void CEconomyManager_ClearAllyStarts(CEconomyManager* mgr) { mgr->ClearAllyStarts(); }
static void CEconomyManager_AddAllyStart(CEconomyManager* mgr, const AIFloat3& pos) { mgr->AddAllyStart(pos); }
static void CEconomyManager_AddAllyStartTeam(CEconomyManager* mgr, const AIFloat3& pos, int team) { mgr->AddAllyStart(pos, team); }
static void CEconomyManager_SetMexCapture(CEconomyManager* mgr, bool enabled) { mgr->SetMexCapture(enabled); }
static int CEconomyManager_MexCaptureOwner(CEconomyManager* mgr, const AIFloat3& pos) { return mgr->MexCaptureOwner(pos); }
static void SetMexOwnership(CEconomyManager* mgr, bool enabled, float seconds) { mgr->SetMexOwnership(enabled, seconds); }
static void SetMexAllyStart(CEconomyManager* mgr, int team, const AIFloat3& pos, int commander) { mgr->SetMexAllyStart(team, pos, commander); }
static bool CanReachMex(CEconomyManager* mgr, CCircuitUnit* unit, const AIFloat3& pos) { return mgr->CanReachMex(unit, pos); }
static bool IsMexSpotSafe(CEconomyManager* mgr, CCircuitUnit* unit, const AIFloat3& pos) { return mgr->IsMexSpotSafe(unit, pos); }  // owner 2026-11-02
// D-352 mex theatres: policy from the roster (claims, enemy classes, settings), queries for the roles and the widget.
static void CEconomyManager_SetMexTheatres(CEconomyManager* mgr, bool enabled, float theatreSeconds, float homeRadius) { mgr->SetMexTheatres(enabled, theatreSeconds, homeRadius); }
static void CEconomyManager_SetMexLaneSettings(CEconomyManager* mgr, float mergeRadius, float mergeShare, float bandRadius) { mgr->SetMexLaneSettings(mergeRadius, mergeShare, bandRadius); }
static void CEconomyManager_SetMexAllyClaim(CEconomyManager* mgr, int team, const AIFloat3& start, const AIFloat3& anchor,
		const std::string& groundDef, const std::string& classDef, int readyFrame, float secureSeconds,
		const std::string& combatDef, int combatReadyFrame, bool laneSpots) {
	mgr->SetMexAllyClaim(team, start, anchor, groundDef.c_str(), classDef.c_str(), readyFrame, secureSeconds, combatDef.c_str(), combatReadyFrame, laneSpots);
}
static void CEconomyManager_RemoveMexAllyClaim(CEconomyManager* mgr, int team) { mgr->RemoveMexAllyClaim(team); }
// D-357: a FRONT ally's coverage corridor; at most 4096 points, an empty array clears it.
static void CEconomyManager_SetMexCorridor(CEconomyManager* mgr, int team, const CScriptArray* input, float halfWidth) {
	std::vector<AIFloat3> points;
	if (input != nullptr && input->GetSize() <= 4096) {
		points.reserve(input->GetSize());
		for (asUINT i = 0; i < input->GetSize(); ++i) points.push_back(*static_cast<const AIFloat3*>(input->At(i)));
	}
	mgr->SetMexCorridor(team, points, halfWidth);
}
// Owner 2026-12-16: the map's SEA start spots (both sides) for the sea-lane island rule; empty clears it.
static void CEconomyManager_SetMexSeaLane(CEconomyManager* mgr, const CScriptArray* input, float laneDistance, float slack, float homeRadius, float maxIsland, int maxSpots, bool archipelago, int mirror) {
	std::vector<AIFloat3> points;
	if (input != nullptr && input->GetSize() <= 64) {
		for (asUINT i = 0; i < input->GetSize(); ++i) points.push_back(*static_cast<const AIFloat3*>(input->At(i)));
	}
	mgr->SetMexSeaLane(points, laneDistance, slack, homeRadius, maxIsland, maxSpots, archipelago, mirror);
}
static void CEconomyManager_SetMexSeaLaneKeep(CEconomyManager* mgr, const CScriptArray* input, float radius) {
	std::vector<AIFloat3> points;
	if (input != nullptr && input->GetSize() <= 64) {
		for (asUINT i = 0; i < input->GetSize(); ++i) points.push_back(*static_cast<const AIFloat3*>(input->At(i)));
	}
	mgr->SetMexSeaLaneKeep(points, radius);
}
static int CEconomyManager_MexSeaLaneSpotCount(CEconomyManager* mgr) { return mgr->MexSeaLaneSpotCount(); }
static void CEconomyManager_SetMexEnemyClass(CEconomyManager* mgr, const std::string& classDef, float readySeconds) { mgr->SetMexEnemyClass(classDef.c_str(), readySeconds); }
static int CEconomyManager_MexTheatre(CEconomyManager* mgr, const AIFloat3& pos) { return mgr->MexTheatre(pos); }
static int CEconomyManager_MexSpotOwner(CEconomyManager* mgr, const AIFloat3& pos) { return mgr->MexSpotOwner(pos); }
static int CEconomyManager_MexSpotRule(CEconomyManager* mgr, const AIFloat3& pos) { return mgr->MexSpotRule(pos); }
static float CEconomyManager_MexSpotEnemySeconds(CEconomyManager* mgr, const AIFloat3& pos) { return mgr->MexSpotEnemySeconds(pos); }
static float CEconomyManager_MexSpotValue(CEconomyManager* mgr, const AIFloat3& pos, int team) { return mgr->MexSpotValue(pos, team); }
static int CEconomyManager_MexSpotAdmission(CEconomyManager* mgr, CCircuitUnit* builder, const AIFloat3& pos) { return mgr->MexSpotAdmission(builder, pos); }
static int CEconomyManager_MexLaneCount(CEconomyManager* mgr) { return mgr->MexLaneCount(); }
static int CEconomyManager_MexLane(CEconomyManager* mgr, const AIFloat3& pos) { return mgr->MexLane(pos); }
static AIFloat3 CEconomyManager_MexLaneChoke(CEconomyManager* mgr, int lane) { return mgr->MexLaneChoke(lane); }
static AIFloat3 CEconomyManager_MexLaneMidpoint(CEconomyManager* mgr, int lane) { return mgr->MexLaneMidpoint(lane); }
static float CEconomyManager_MexLaneWidth(CEconomyManager* mgr, int lane) { return mgr->MexLaneWidth(lane); }
static bool CEconomyManager_MexLaneMember(CEconomyManager* mgr, int lane, int team) { return mgr->MexLaneMember(lane, team); }
static CScriptArray* CEconomyManager_MexLaneSpine(CEconomyManager* mgr, int lane, int step) {
	asIScriptEngine* engine = asGetActiveContext()->GetEngine();
	auto* cache = static_cast<CScriptManager::STypeInfoCache*>(engine->GetUserData());
	const auto points = mgr->MexLaneSpine(lane, step);
	CScriptArray* array = CScriptArray::Create(cache->vec3Array, static_cast<asUINT>(points.size()));
	for (asUINT i = 0; i < array->GetSize(); ++i) *static_cast<AIFloat3*>(array->At(i)) = points[i];
	return array;
}
static std::string CEconomyManager_DescribeMexTerritory(CEconomyManager* mgr) { return mgr->DescribeMexTerritory(); }
static void CEconomyManager_DumpMexTerritory(CEconomyManager* mgr, const std::string& why) { mgr->DumpMexTerritory(why.c_str()); }
static bool CEconomyManager_IsMexTheatresEnabled(CEconomyManager* mgr) { return mgr->IsMexTheatresEnabled(); }
static bool IsOwnMex(CEconomyManager* mgr, const AIFloat3& pos) { return mgr->IsOwnSpot(pos); }

static IUnitTask* CEconomyManager_EnqueueMexWithinAware(
		CEconomyManager* mgr, CCircuitUnit* builder, const AIFloat3& center, float radius, int maxSpots, bool allyAware)
{
	return mgr->EnqueueMexWithin(builder, center, radius, maxSpots, allyAware);
}

static IUnitTask* CEconomyManager_EnqueueMexWithin(
		CEconomyManager* mgr, CCircuitUnit* builder, const AIFloat3& center, float radius, int maxSpots)
{
	return mgr->EnqueueMexWithin(builder, center, radius, maxSpots);
}

static IUnitTask* CEconomyManager_EnqueueMexAvoiding(CEconomyManager* mgr,
        CCircuitUnit* builder, const AIFloat3& center, float radius, bool allyAware, CScriptArray* avoid)
{
    std::vector<AIFloat3> excluded;
    if (avoid != nullptr) {
        excluded.reserve(avoid->GetSize());
        for (asUINT i=0; i<avoid->GetSize(); ++i) excluded.push_back(*static_cast<AIFloat3*>(avoid->At(i)));
    }
    return mgr->EnqueueMexWithin(builder, center, radius, 0, allyAware, excluded);
}

// Policy-side admission for explicit mex searches. A cached open spot/queued
// order can outlive allied ownership or a completed extractor. Reevaluate
// would immediately reject it, leaving a SEA ship choosing the same job on
// every idle ask. Bounded local callback only for a candidate, not every tick.
// The caller chooses exclusion/backoff; legacy/native task selection is intact.
static bool CEconomyManager_IsMexTaskUsable(CEconomyManager* mgr, IUnitTask* task)
{
    if (!task || task->IsDead() || task->GetType()!=IUnitTask::Type::BUILDER) return false;
    auto* mex=static_cast<IBuilderTask*>(task);
    if (mex->GetBuildType()!=IBuilderTask::BuildType::MEX || !mex->GetBuildDef()) return false;
    if (mex->GetTarget()) return !mex->GetTarget()->IsDead() && !mex->GetTarget()->IsFinished();
    auto* circuit=mgr->GetCircuit();
    auto* terrain=circuit->GetTerrainManager();
    const auto& pos=mex->GetPosition();
    // D-387: a spot captured for its owner is usable; the owner receives it.
    if (!geom::is_valid(pos) || (mgr->IsMexNavigationEnabled() ? !mgr->IsMexSpotAdmissible(pos)
            : (terrain->IsZoneAlly(pos) && mgr->MexCaptureOwner(pos) < 0))
        || terrain->IsAllyLayoutBlocked(mex->GetBuildDef(),pos,mex->GetFacing())) return false;
    const auto& ids=circuit->GetCallback()->GetFriendlyUnitIdsIn(pos,mex->GetBuildDef()->GetExtrRangeM(),false);
    for (int id:ids) {
        auto* ally=circuit->GetFriendlyUnit(id);
        if (ally && ally->GetCircuitDef()->IsMex()) return false;
    }
    return true;
}

static IUnitTask* CEconomyManager_EnqueueFieldUpgrade(CEconomyManager* mgr, CCircuitUnit* builder, const AIFloat3& center, float radius)
{
	return mgr->EnqueueFieldUpgrade(builder, center, radius);
}

static IUnitTask* EnqueueMexUpgrade(CEconomyManager* mgr, CCircuitUnit* builder, CCircuitUnit* target)
{
    return mgr->EnqueueMexUpgrade(builder,target);
}
static IUnitTask* EnqueueLocalMexUpgrade(CEconomyManager* mgr, CCircuitUnit* builder, float radius)
{
    return mgr->EnqueueLocalMexUpgrade(builder, radius);
}

CEconomyScript::CEconomyScript(CScriptManager* scr, CEconomyManager* mgr)
		: IModuleScript(scr, mgr)
{
	asIScriptEngine* engine = script->GetEngine();

//	r = engine->RegisterObjectType("SResourceInfo", sizeof(CEconomyManager::SResourceInfo), asOBJ_VALUE | asOBJ_POD | asGetTypeTraits<CEconomyManager::SResourceInfo>()); ASSERT(r >= 0);
	int r = engine->RegisterObjectType("SResourceInfo", sizeof(CEconomyManager::SResourceInfo), asOBJ_REF | asOBJ_NOCOUNT); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SResourceInfo", "const float current", asOFFSET(CEconomyManager::SResourceInfo, current)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SResourceInfo", "const float storage", asOFFSET(CEconomyManager::SResourceInfo, storage)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SResourceInfo", "const float pull", asOFFSET(CEconomyManager::SResourceInfo, pull)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SResourceInfo", "const float income", asOFFSET(CEconomyManager::SResourceInfo, income)); ASSERT(r >= 0);

	r = engine->RegisterObjectType("CEconomyManager", 0, asOBJ_REF | asOBJ_NOHANDLE); ASSERT(r >= 0);
	r = engine->RegisterGlobalProperty("CEconomyManager aiEconomyMgr", manager); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueWorkerEnergy(CCircuitUnit@)", asFUNCTION(EnqueueWorkerEnergy), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueLocalGeo(CCircuitUnit@, CCircuitDef@, const AIFloat3& in, float)", asFUNCTION(EnqueueLocalGeo), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsMexSpotSafe(CCircuitUnit@, const AIFloat3& in)", asFUNCTION(IsMexSpotSafe), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueAirGeo(CCircuitUnit@, CCircuitDef@, const AIFloat3& in, float)", asFUNCTION(EnqueueAirGeo), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsGeoAirOnly(const AIFloat3& in)", asFUNCTION(IsGeoAirOnly), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool CanReachGeoSpot(CCircuitUnit@, const AIFloat3& in)", asFUNCTION(CanReachGeoSpot), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetGeoForward(int, bool)", asMETHOD(CEconomyManager, SetGeoForward), asCALL_THISCALL); ASSERT(r >= 0);  // D-488
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsGeoForward(int) const", asMETHOD(CEconomyManager, IsGeoForward), asCALL_THISCALL); ASSERT(r >= 0);  // D-488
	r = engine->RegisterObjectMethod("CEconomyManager", "int GeoFortifyState(CCircuitUnit@, CCircuitDef@, int, float)", asFUNCTION(GeoFortifyState), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);  // D-488
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueFortifiedGeo(CCircuitUnit@, CCircuitDef@, int, float)", asFUNCTION(EnqueueFortifiedGeo), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);  // D-488
	r = engine->RegisterObjectMethod("CEconomyManager", "CCircuitUnit@ OwnGeoAt(int)", asFUNCTION(OwnGeoAt), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);  // D-488
	r = engine->RegisterObjectMethod("CEconomyManager", "bool CanSpareGeo(CCircuitUnit@)", asMETHOD(CEconomyManager, CanSpareGeo), asCALL_THISCALL); ASSERT(r >= 0);  // D-488
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsMetalMap() const", asMETHOD(CEconomyManager, IsMetalMap), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetEffectiveUnitLimit() const", asMETHOD(CEconomyManager, GetEffectiveUnitLimit), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetFieldMexCount(const AIFloat3& in, float) const", asMETHOD(CEconomyManager, GetFieldMexCount), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float GetFieldYield(const CCircuitDef@, const AIFloat3& in)", asMETHOD(CEconomyManager, GetFieldYield), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueFieldUpgrade(CCircuitUnit@, const AIFloat3& in, float)", asFUNCTION(CEconomyManager_EnqueueFieldUpgrade), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueMexUpgrade(CCircuitUnit@, CCircuitUnit@)", asFUNCTION(EnqueueMexUpgrade), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueLocalMexUpgrade(CCircuitUnit@, float)", asFUNCTION(EnqueueLocalMexUpgrade), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "const SResourceInfo metal", asOFFSET(CEconomyManager, metal)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "const SResourceInfo energy", asOFFSET(CEconomyManager, energy)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool isMetalEmpty", asOFFSET(CEconomyManager, isMetalEmpty)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool isMetalFull", asOFFSET(CEconomyManager, isMetalFull)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool isEnergyStalling", asOFFSET(CEconomyManager, isEnergyStalling)); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsEnergyLow(float)", asMETHOD(CEconomyManager, IsEnergyLow), asCALL_THISCALL); ASSERT(r >= 0);  // D-493
	r = engine->RegisterObjectProperty("CEconomyManager", "bool isEnergyEmpty", asOFFSET(CEconomyManager, isEnergyEmpty)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool isEnergyFull", asOFFSET(CEconomyManager, isEnergyFull)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "float reclConvertEff", asOFFSET(CEconomyManager, reclConvertEff)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "float reclEnergyEff", asOFFSET(CEconomyManager, reclEnergyEff)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool assistNanoEnabled", asOFFSET(CEconomyManager, assistNanoEnabled)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "float assistNanoIncomeMod", asOFFSET(CEconomyManager, assistNanoIncomeMod)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool holdStartFactory", asOFFSET(CEconomyManager, holdStartFactory)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool autoStorageEnabled", asOFFSET(CEconomyManager, autoStorageEnabled)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "bool reclaimOldConvertersAlways", asOFFSET(CEconomyManager, reclaimOldConvertersAlways)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CEconomyManager", "float startMexTravel", asOFFSET(CEconomyManager, startMexTravel)); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float GetMetalMake(const CCircuitDef@) const", asMETHOD(CEconomyManager, GetMetalMake), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float GetEnergyMake(const CCircuitDef@) const", asMETHOD(CEconomyManager, GetEnergyMake), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float GetEnergyUse(const CCircuitDef@) const", asMETHOD(CEconomyManager, GetEnergyUse), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetMexSpotCountWithin(CCircuitUnit@, const AIFloat3& in, float, int)", asMETHOD(CEconomyManager, GetMexSpotCountWithin), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "AIFloat3 GetMexCentroidWithin(const AIFloat3& in, float, int) const", asMETHOD(CEconomyManager, GetMexCentroidWithin), asCALL_THISCALL); ASSERT(r >= 0);  // D-086
	// D-106: allied teams' economies (humans included), refreshed on demand, and resource sending
	r = engine->RegisterObjectMethod("CEconomyManager", "bool UpdateTeamEconomy(int)", asMETHOD(CEconomyManager, UpdateTeamEconomy), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int UpdateAllTeamEconomy()", asMETHOD(CEconomyManager, UpdateAllTeamEconomy), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetAllyTeamCount()", asMETHOD(CEconomyManager, GetAllyTeamCount), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetAllyTeamIdAt(int)", asMETHOD(CEconomyManager, GetAllyTeamIdAt), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float GetTeamEco(int, int, int) const", asMETHOD(CEconomyManager, GetTeamEco), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetTeamEcoFrame(int) const", asMETHOD(CEconomyManager, GetTeamEcoFrame), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsTeamAlive(int) const", asMETHOD(CEconomyManager, IsTeamAlive), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool SendResourceTo(int, float, int)", asMETHOD(CEconomyManager, SendResourceTo), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float GetOwnEco(int, int)", asMETHOD(CEconomyManager, GetOwnEco), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetClaimedMexCountWithin(CCircuitUnit@, const AIFloat3& in, float, int)", asMETHOD(CEconomyManager, GetClaimedMexCountWithin), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueMexWithin(CCircuitUnit@, const AIFloat3& in, float, int)", asFUNCTION(CEconomyManager_EnqueueMexWithin), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueMexWithin(CCircuitUnit@, const AIFloat3& in, float, int, bool allyAware)", asFUNCTION(CEconomyManager_EnqueueMexWithinAware), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void ClearAllyStarts()", asFUNCTION(CEconomyManager_ClearAllyStarts), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void AddAllyStart(const AIFloat3& in)", asFUNCTION(CEconomyManager_AddAllyStart), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	// D-387: the start's team names the recipient of a captured spot.
	r = engine->RegisterObjectMethod("CEconomyManager", "void AddAllyStart(const AIFloat3& in, int)", asFUNCTION(CEconomyManager_AddAllyStartTeam), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexCapture(bool)", asFUNCTION(CEconomyManager_SetMexCapture), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexCaptureOwner(const AIFloat3& in)", asFUNCTION(CEconomyManager_MexCaptureOwner), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexOwnership(bool, float)", asFUNCTION(SetMexOwnership), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexAllyStart(int, const AIFloat3& in, int)", asFUNCTION(SetMexAllyStart), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool CanReachMex(CCircuitUnit@, const AIFloat3& in)", asFUNCTION(CanReachMex), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsOwnMex(const AIFloat3& in)", asFUNCTION(IsOwnMex), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetMexTaskCountWithin(const AIFloat3& in, float) const", asMETHOD(CEconomyManager, GetMexTaskCountWithin), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "IUnitTask@+ EnqueueMexAvoiding(CCircuitUnit@, const AIFloat3& in, float, bool, array<AIFloat3>@)", asFUNCTION(CEconomyManager_EnqueueMexAvoiding), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsMexTaskUsable(IUnitTask@)", asFUNCTION(CEconomyManager_IsMexTaskUsable), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	// D-352 mex theatres (resource/MexTerritory.h): claims and enemy classes are policy from the roster.
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexTheatres(bool, float theatreSeconds, float homeRadius)", asFUNCTION(CEconomyManager_SetMexTheatres), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexLaneSettings(float mergeRadius, float mergeShare, float bandRadius)", asFUNCTION(CEconomyManager_SetMexLaneSettings), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexAllyClaim(int team, const AIFloat3& in start, const AIFloat3& in anchor, const string& in groundDef, const string& in classDef, int readyFrame, float secureSeconds, const string& in combatDef, int combatReadyFrame, bool laneSpots)", asFUNCTION(CEconomyManager_SetMexAllyClaim), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void RemoveMexAllyClaim(int)", asFUNCTION(CEconomyManager_RemoveMexAllyClaim), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexCorridor(int team, const array<AIFloat3>@ points, float halfWidth)", asFUNCTION(CEconomyManager_SetMexCorridor), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexSeaLane(const array<AIFloat3>@ seaSpots, float laneDistance, float slack, float homeRadius, float maxIsland, int maxSpots, bool archipelago = false, int mirror = -1)", asFUNCTION(CEconomyManager_SetMexSeaLane), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexSeaLaneKeep(const array<AIFloat3>@ points, float radius)", asFUNCTION(CEconomyManager_SetMexSeaLaneKeep), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexSeaLaneSpotCount()", asFUNCTION(CEconomyManager_MexSeaLaneSpotCount), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetMexEnemyClass(const string& in, float readySeconds)", asFUNCTION(CEconomyManager_SetMexEnemyClass), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool IsMexTheatresEnabled()", asFUNCTION(CEconomyManager_IsMexTheatresEnabled), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexTheatre(const AIFloat3& in)", asFUNCTION(CEconomyManager_MexTheatre), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexSpotOwner(const AIFloat3& in)", asFUNCTION(CEconomyManager_MexSpotOwner), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexSpotRule(const AIFloat3& in)", asFUNCTION(CEconomyManager_MexSpotRule), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float MexSpotEnemySeconds(const AIFloat3& in)", asFUNCTION(CEconomyManager_MexSpotEnemySeconds), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float MexSpotValue(const AIFloat3& in, int team)", asFUNCTION(CEconomyManager_MexSpotValue), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexSpotAdmission(CCircuitUnit@, const AIFloat3& in)", asFUNCTION(CEconomyManager_MexSpotAdmission), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexLaneCount()", asFUNCTION(CEconomyManager_MexLaneCount), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int MexLane(const AIFloat3& in)", asFUNCTION(CEconomyManager_MexLane), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "AIFloat3 MexLaneChoke(int)", asFUNCTION(CEconomyManager_MexLaneChoke), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "AIFloat3 MexLaneMidpoint(int)", asFUNCTION(CEconomyManager_MexLaneMidpoint), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float MexLaneWidth(int)", asFUNCTION(CEconomyManager_MexLaneWidth), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "bool MexLaneMember(int lane, int team)", asFUNCTION(CEconomyManager_MexLaneMember), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "array<AIFloat3>@ MexLaneSpine(int lane, int step)", asFUNCTION(CEconomyManager_MexLaneSpine), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "string DescribeMexTerritory()", asFUNCTION(CEconomyManager_DescribeMexTerritory), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "void DumpMexTerritory(const string& in)", asFUNCTION(CEconomyManager_DumpMexTerritory), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	// Per-role energy table overrides (D-047); -1 keeps a field.
	r = engine->RegisterObjectMethod("CEconomyManager", "void SetEnergyCondition(const CCircuitDef@, int limit, float metalIncome, float energyIncome)", asFUNCTION(CEconomyManager_SetEnergyCondition), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "int GetEnergyLimit(const CCircuitDef@) const", asFUNCTION(CEconomyManager_GetEnergyLimit), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CEconomyManager", "float GetMetalStorageOf(const CCircuitDef@) const", asFUNCTION(CEconomyManager_GetMetalStorageOf), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);  // D-290
}

CEconomyScript::~CEconomyScript()
{
}

bool CEconomyScript::Init()
{
	asIScriptModule* mod = script->GetEngine()->GetModule(CScriptManager::mainName.c_str());
	int r = mod->SetDefaultNamespace("Economy"); ASSERT(r >= 0);
	InitModule(mod);
	economyInfo.updateEconomy = script->GetFunc(mod, "void AiUpdateEconomy()");
	economyInfo.unitAdded = script->GetFunc(mod, "void AiUnitAdded(CCircuitUnit@, Unit::UseAs)");
	economyInfo.unitRemoved = script->GetFunc(mod, "void AiUnitRemoved(CCircuitUnit@, Unit::UseAs)");
	return true;
}

void CEconomyScript::UpdateEconomy()
{
	if (economyInfo.updateEconomy == nullptr) {
		return;
	}
	asIScriptContext* ctx = script->PrepareContext(economyInfo.updateEconomy);
	script->Exec(ctx);
	script->ReturnContext(ctx);
}

} // namespace circuit
