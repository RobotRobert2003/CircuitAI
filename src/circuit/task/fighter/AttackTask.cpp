/*
 * AttackTask.cpp
 *
 *  Created on: Jan 28, 2015
 *      Author: rlcevg
 */

#include "task/fighter/AttackTask.h"
#include "control/kernel/NavalLane.h"
#include "control/kernel/NavalStaticRule.h"
#include "task/fighter/TargetPreference.h"
#include "map/InfluenceMap.h"
#include "map/ThreatMap.h"
#include "module/MilitaryManager.h"
#include "setup/SetupManager.h"
#include "terrain/TerrainManager.h"
#include "terrain/BattleAnalysis.h"
#include "terrain/path/PathFinder.h"
#include "terrain/path/QueryPathSingle.h"
#include "terrain/path/QueryPathMulti.h"
#include "unit/action/FightAction.h"
#include "unit/action/MoveAction.h"
#include "unit/action/SupportAction.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/CircuitUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include "spring/SpringMap.h"

#include "AISCommands.h"

#include <algorithm>
#include <utility>
#include <vector>

namespace circuit {

using namespace springai;
using namespace terrain;

CAttackTask::CAttackTask(ITaskModule* mgr, float minPower, float powerMod)
		: ISquadTask(mgr, FightType::ATTACK, powerMod)
		, minPower(minPower)
{
	CCircuitAI* circuit = manager->GetCircuit();
	float x = rand() % circuit->GetTerrainManager()->GetTerrainWidth();
	float z = rand() % circuit->GetTerrainManager()->GetTerrainHeight();
	position = AIFloat3(x, circuit->GetMap()->GetElevationAt(x, z), z);
}

CAttackTask::~CAttackTask()
{
}

void CAttackTask::SetAttackFocus(const AIFloat3& pos, float radius)
{
    if (leader && leader->SurfaceMicro() && geom::is_valid(pos) && attackFocusRadius == radius
            && attackFocus.SqDistance2D(pos) < 1.f) return;
    attackFocus = geom::is_valid(pos) ? pos : AIFloat3(-1.f, 0.f, -1.f);
    attackFocusRadius = std::isfinite(radius) ? std::max(0.f, radius) : 0.f;
    position = geom::is_valid(attackFocus) ? attackFocus : position;
    navalLaneGoal = AIFloat3(-1.f, 0.f, -1.f);
    navalLaneFrame = -1;
    navalLaneIndex = 0;
    if (leader != nullptr && !units.empty()) {
        SetTarget(nullptr);
        state = State::ROAM;
        FallbackFocusPos();
    }
}

void CAttackTask::SetNavalCombat(const SNavalCombat& value)
{
	if (navalCombat.defend == value.defend
		&& geom::is_equal_pos(navalCombat.home, value.home)
		&& navalCombat.localRadius == value.localRadius
		&& navalCombat.homeRadius == value.homeRadius) return;
	const bool changedObjective = navalCombat.defend != value.defend;
	ISquadTask::SetNavalCombat(value);
	++navalRevision;
	if (changedObjective) {
		SetTarget(nullptr);
		position = value.defend ? value.home : attackFocus;
	}
}

bool CAttackTask::CanAssignTo(CCircuitUnit* unit) const
{
	assert(leader != nullptr);
    const auto* other = dynamic_cast<const CAttackTask*>(unit->GetTask());
	if (other != nullptr && TreatSupportAsCombat() != other->TreatSupportAsCombat()) return false;
	if (other != nullptr && !CanMergeCasualtyRecovery(*other)) return false;
    if (other != nullptr && GetCombatRetreat() != other->GetCombatRetreat()) return false;
    const bool focused = geom::is_valid(attackFocus);
    const bool otherFocused = other != nullptr && geom::is_valid(other->attackFocus);
    if (focused != otherFocused
        || (focused && otherFocused
            && (!geom::is_equal_pos(attackFocus, other->attackFocus)
                || std::abs(attackFocusRadius - other->attackFocusRadius) > 1.f))) {
        return false;
    }
	if (other != nullptr
		&& (navalCombat.defend != other->navalCombat.defend
			|| navalCombat.localRadius != other->navalCombat.localRadius
			|| navalCombat.homeRadius != other->navalCombat.homeRadius
			|| (navalCombat.localRadius > 0.f
				&& !geom::is_equal_pos(navalCombat.home, other->navalCombat.home)))) return false;
    // A cheap aircraft must not become the leader and erase the fortress's
    // opt-in target policy when compatible air squads merge.
    if (leader->GetCircuitDef()->GetTargetMinCost() != unit->GetCircuitDef()->GetTargetMinCost()) return false;

	float speedLeader = leader->GetCircuitDef()->GetSpeed();
	float speedUnit = unit->GetCircuitDef()->GetSpeed();
	if (speedLeader > speedUnit) {
		std::swap(speedLeader, speedUnit);
	}
	// RR04 fleet formations intentionally hold the slowest speed, so T1 and
	// T2 hulls with compatible water movement remain one coordinated pack.
	if (navalFormationColumns <= 0 && speedLeader * 1.5f < speedUnit) {
		return false;
	}

	const int frame = manager->GetCircuit()->GetLastFrame();
	if (leader->GetPos(frame).SqDistance2D(unit->GetPos(frame)) > SQUARE(1000.f)) {
		return false;
	}
	if ((leader->GetCircuitDef()->IsAbleToFly() && unit->GetCircuitDef()->IsAbleToFly())
		|| (leader->GetCircuitDef()->IsAmphibious() && unit->GetCircuitDef()->IsAmphibious())
		|| (leader->GetCircuitDef()->IsSurfer() && unit->GetCircuitDef()->IsSurfer())
		|| (leader->GetCircuitDef()->IsSubmarine() && unit->GetCircuitDef()->IsSubmarine())
		|| (leader->GetCircuitDef()->IsLander() && unit->GetCircuitDef()->IsLander())
		|| (leader->GetCircuitDef()->IsFloater() && unit->GetCircuitDef()->IsFloater()))
	{
		return true;
	}
	return false;
}

void CAttackTask::AssignTo(CCircuitUnit* unit)
{
	ISquadTask::AssignTo(unit);
	CCircuitDef* cdef = unit->GetCircuitDef();
	highestRange = std::max(highestRange, cdef->GetLosRadius());

	if (IsSupportFollower(cdef)) {
		unit->PushBack(new CSupportAction(unit));
	}

	int squareSize = manager->GetCircuit()->GetPathfinder()->GetSquareSize();
	ITravelAction* travelAction;
	if (cdef->IsAttrSiege() && cdef->GetStandoff() <= 0.f) {
		travelAction = new CFightAction(unit, squareSize);
	} else {
		travelAction = new CMoveAction(unit, squareSize);
		// owner 2026-11-18: T3 ground units walk to the path end on the engine's pathfinding
		travelAction->SetEnginePath((cdef->GetTechLevel() >= 3.f) && !cdef->IsPlane());
	}
	unit->PushTravelAct(travelAction);
	travelAction->StateWait();
	unit->SetAllowedToJump(cdef->IsAbleToJump() && cdef->IsAttrJump());
}

void CAttackTask::RemoveAssignee(CCircuitUnit* unit)
{
	ISquadTask::RemoveAssignee(unit);
	// A committed naval opener must not turn into idle scouts on its first
	// casualty. Keep the original transit task until its last ship is gone.
	const bool committedTransit = GetNavalTransit() && !GetCombatRetreat() && !navalCombat.defend;
	const auto* military = static_cast<CMilitaryManager*>(manager);
	const float minimum = navalCombat.localRadius > 0.f && military->HasNavalQuota()
			? military->GetMinAttackers(true) : minPower;
	if (leader == nullptr || (!committedTransit && attackPower < minimum && !IsCasualtyRecoveryActive())) {
		manager->AbortTask(this);
	} else {
		highestRange = std::max(highestRange, leader->GetCircuitDef()->GetLosRadius());
	}
}

void CAttackTask::Start(CCircuitUnit* unit)
{
	if ((State::REGROUP == state) || (State::ENGAGE == state)) {
		return;
	}
	if (!pPath->posPath.empty() && (unit->GetTravelAct() != nullptr)) {  // 2026-11-18: no travel action, no path
		unit->GetTravelAct()->SetPath(pPath, lowestSpeed);
	}
}

void CAttackTask::Update()
{
	++updCount;
	const bool capture = CapturesSeaDecision();
	if (capture) {
		seaDecision.activityFrame = manager->GetCircuit()->GetLastFrame();
		seaDecision.activity = "update";
	}
	if (UpdateCasualtyRecovery()) {
		if (capture) seaDecision.activity = "casualty recovery patrol";
		return;
	}
	// 2026-12-13: a fleet hand-off can leave this task without a leader before the scheduler
	// removes it (Glacial Gap headless crash: GetMergeTask -> IsMergeSafe -> null leader).
	if (leader == nullptr) return;

	/*
	 * Merge tasks if possible
	 */
	ISquadTask* task = GetMergeTask();
	if (task != nullptr) {
		if (capture) seaDecision.activity = "merge";
		task->Merge(this);
		units.clear();
		// TODO: Deal with cowards?
		manager->AbortTask(this);
		return;
	}

	const int staticFleetShips=static_cast<CMilitaryManager*>(manager)
		->CountSquadStaticDefenceShips(this);
	if (geom::is_valid(staticDefenceTarget)
		&& staticFleetShips>=GetStaticDefenceMinimumShips()
		&& static_cast<CMilitaryManager*>(manager)->GroupSquadStaticDefence(this)) {
		staticDefenceWait=false;
		staticDefenceOrder=false;
	}

	/*
	 * Regroup if required
	 */
	bool wasRegroup = (State::REGROUP == state);
	bool mustRegroup = IsMustRegroup();
	if (IsDead() || (leader == nullptr)) {  // a straggler left and the squad was aborted
		return;
	}
	if (State::REGROUP == state) {
		if (capture) seaDecision.activity = "regroup";
		if (mustRegroup) {
			CCircuitAI* circuit = manager->GetCircuit();
			int frame = circuit->GetLastFrame() + FRAMES_PER_SEC * 60;
			for (CCircuitUnit* unit : units) {
				if (ITravelAction* travelAct = unit->GetTravelAct(); travelAct != nullptr) {
					travelAct->StateWait();
				}
				unit->Gather(groupPos, frame);
			}
		}
		return;
	}

	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	bool isExecute = (updCount % 4 == 2);
	if (!isExecute) {
		if (capture) seaDecision.activity = "between target evaluations";
		for (CCircuitUnit* unit : units) {
			isExecute |= unit->IsForceUpdate(frame);
		}
		if (!isExecute) {
			if (wasRegroup && !pPath->posPath.empty()) {
				ActivePath(lowestSpeed);
			}
			return;
		}
	} else {
		ISquadTask::Update();
		if (leader == nullptr) {  // task aborted
			return;
		}
	}

	const AIFloat3& startPos = leader->GetPos(frame);
//	if (circuit->GetInflMap()->GetInfluenceAt(startPos) < -INFL_EPS) {
//		SetTarget(nullptr);  // FIXME: back-forths group
//	} else {
		FindTarget();
		if (staticDefenceWait) {
			state = State::REGROUP;
			HoldForStaticDefence();
			return;
		}
		if (GetNavalTransit() && !navalCombat.defend && geom::is_valid(attackFocus)) {
			state = State::ROAM;
			if (capture) seaDecision.activity = "naval transit to assigned coast";
			FallbackFocusPos();
			return;
		}

//	}

	state = State::ROAM;
	if (GetTarget() != nullptr) {
		const float slack = (circuit->GetInflMap()->GetAllyDefendInflAt(position) > INFL_EPS) ? 300.f : 100.f;
		if (position.SqDistance2D(startPos) < SQUARE(highestRange + slack)) {
			int xs, ys, xe, ye;
			circuit->GetPathfinder()->Pos2PathXY(startPos, &xs, &ys);
			circuit->GetPathfinder()->Pos2PathXY(position, &xe, &ye);
			if (GetHitTest()(int2(xs, ys), int2(xe, ye))) {
				state = State::ENGAGE;
				if (capture) seaDecision.activity = "engage";
				Attack(frame);
				return;
			}
		}
	}

	if (!IsQueryReady(leader)) {
		if (capture) seaDecision.activity = "waiting for path query";
		return;
	}

	if (GetTarget() == nullptr) {
		if (capture) seaDecision.activity = navalCombat.defend ? "no accepted target; defend home harbor" : geom::is_valid(attackFocus)
			? "no accepted target; route to assigned coast" : "no accepted target; route to front";
        if (navalCombat.defend || geom::is_valid(attackFocus)) FallbackFocusPos();
        else FallbackFrontPos();
		return;
	}

	const AIFloat3& endPos = position;
	if (capture) seaDecision.activity = "path to accepted target";
	CPathFinder* pathfinder = circuit->GetPathfinder();
	const float eps = pathfinder->GetSquareSize();
	const float pathRange = std::max(highestRange - eps, eps);

	std::shared_ptr<IPathQuery> query = pathfinder->CreatePathSingleQuery(
			leader, circuit->GetThreatMap(),
			startPos, endPos, pathRange, GetHitTest(),
			attackPower / circuit->GetMilitaryManager()->GetRangeUnitCountCompensatorScale());
	pathQueries[leader] = query;

	const unsigned revision = navalRevision;
	pathfinder->RunQuery(circuit->GetScheduler().get(), query, [this, revision](const IPathQuery* query) {
		if (revision != navalRevision) return;
		this->ApplyTargetPath(static_cast<const CQueryPathSingle*>(query));
	});
}

void CAttackTask::OnUnitIdle(CCircuitUnit* unit)
{
	ISquadTask::OnUnitIdle(unit);
	if (units.empty()) {
		return;
	}

	CCircuitAI* circuit = manager->GetCircuit();
	const float maxDist = std::max<float>(lowestRange, circuit->GetPathfinder()->GetSquareSize());
	if (position.SqDistance2D(leader->GetPos(circuit->GetLastFrame())) < SQUARE(maxDist)) {
		CTerrainManager* terrainMgr = circuit->GetTerrainManager();
		position = terrainMgr->GetRandomMovePosition(leader);
	}

	if (units.find(unit) != units.end()) {
		Start(unit);  // NOTE: Not sure if it has effect
	}
}

void CAttackTask::FindTarget()
{
	const bool capture = CapturesSeaDecision();
	if (capture) {
		seaDecision.frame = manager->GetCircuit()->GetLastFrame();
		seaDecision.status = "no eligible target";
		seaDecision.gate = "attack";
		seaDecision.power = attackPower; seaDecision.modifier = powerMod;
		seaDecision.allyInfluenceSafe = INFL_SAFE;
		seaDecision.allySafeEvaluated = true;
		seaDecision.candidates.clear();
	}
	CCircuitAI* circuit = manager->GetCircuit();
	CMap* map = circuit->GetMap();
	CInfluenceMap* inflMap = circuit->GetInflMap();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const AIFloat3& basePos = circuit->GetSetupManager()->GetBasePos();
	const AIFloat3& pos = leader->GetPos(circuit->GetLastFrame());
	SArea* area = leader->GetArea();
	CCircuitDef* cdef = leader->GetCircuitDef();
	const bool isAntiStatic = cdef->IsAttrAntiStat();
	const float maxSpeed = SQUARE(highestSpeed * 1.01f / FRAMES_PER_SEC);
	const float maxPower = attackPower * powerMod;
	const float weaponRange = cdef->GetMaxRange() * 0.9f;
	const int canTargetCat = cdef->GetTargetCategory();
	const int noChaseCat = cdef->GetNoChaseCategory();

	CEnemyInfo* bestTarget = nullptr;
    CEnemyInfo* preferred = nullptr;
    float preferredMetric = std::numeric_limits<float>::max();
    const float minimumCost = cdef->GetTargetMinCost();
	const float sqOBDist = pos.SqDistance2D(basePos);  // Own to Base distance
	if (capture) {
		seaDecision.baseDistanceSq = sqOBDist;
		seaDecision.baseDistanceEvaluated = true;
	}
	float minSqDist = std::numeric_limits<float>::max();
	bool hasGoodTarget = false;

	SetTarget(nullptr);  // make adequate enemy->GetTasks().size()
	if (cdef->IsSurfaceFireOnly()
		&& cdef->IsInWater(map->GetElevationAt(pos.x, pos.z), pos.y)) {
		leader->TrySetFireState(CCircuitDef::FireType::HOLD);
		if (capture) seaDecision.status = "submerged; surface fire held";
		return;
	}
	if (cdef->IsSurfaceFireOnly()) {
		leader->TrySetFireState(cdef->GetFireState());
	}
	bool blockedStatic=false;
	float blockedStaticRange=0.f;
	float blockedStaticDistance=std::numeric_limits<float>::max();
	AIFloat3 blockedStaticTarget(-1.f, 0.f, -1.f);
	const std::vector<CEnemyManager::SEnemyGroup>& groups = circuit->GetEnemyManager()->GetEnemyGroups();
    const bool useAttackFocus = geom::is_valid(attackFocus);
    const float attackFocusRadiusSq = SQUARE(attackFocusRadius);
	const bool localCombat = navalCombat.localRadius > 0.f;
	const float localRadiusSq = SQUARE(std::max(highestRange, navalCombat.localRadius));
	const float homeRadiusSq = SQUARE(navalCombat.homeRadius);
	// D-354/D-356: a FRONT corridor keeps distant objectives inside the lane;
	// groups within range slack of the leader or base radius of home are
	// always eligible. Both margins come from coverage.json.
	const auto* battle=circuit->GetBattle();
	const bool corridor=!cdef->IsAbleToFly() && battle->ArmyFrontLanesEnabled() && battle->GetFrontLaneLength()>0.f;
	const float rangeSlackSq=SQUARE(highestRange+battle->GetFrontLaneRangeSlack());
	const float baseRadiusSq=SQUARE(battle->GetFrontLaneBaseRadius());
	// Owner 2026-12-16 (Deeploria AI 11 Argonauts vs Urchins): an armed static is this task's target only
	// when a member outranges it (it engages from 98% of its true reach) or the members it outranges
	// that can hit it number packShips or more (they attack it together). Reaches are measured from the
	// leader for each distinct member def: O(defs) per static candidate, defs gathered O(members).
	const naval_static::SPolicy& staticPolicy = circuit->GetMilitaryManager()->GetNavalStaticPolicy();
	std::vector<std::pair<CCircuitDef*, int>> memberDefs;
	if (staticPolicy.enabled) {
		for (CCircuitUnit* unit : units) {
			CCircuitDef* def = unit->GetCircuitDef();
			if (!IsNavalStandoffDef(def)) continue;
			auto it = std::find_if(memberDefs.begin(), memberDefs.end(),
				[def](const std::pair<CCircuitDef*, int>& entry) { return entry.first == def; });
			if (it == memberDefs.end()) memberDefs.emplace_back(def, 1);
			else ++it->second;
		}
	}
	// 0: free (not a qualifying static, or a member outranges it), 1: blocked, 2: only as a pack target.
	auto navalStaticClass = [&](const CEnemyInfo* enemy, float& reachOut) {
		int outranging = 0, outranged = 0;
		bool qualifies = false;
		for (const auto& entry : memberDefs) {
			float own = 0.f, reach = 0.f;
			if (!NavalStaticReaches(circuit, entry.first, pos, enemy, staticPolicy.seaOnly, own, reach)) return 0;
			qualifies = true;
			reachOut = std::max(reachOut, reach);
			if (!(own > 0.f)) continue;
			if (naval_static::Outranges(own, reach, staticPolicy)) outranging += entry.second;
			else outranged += entry.second;
		}
		if (!qualifies || (outranging > 0)) return 0;
		return naval_static::PackAllowed(outranged, staticPolicy) ? 2 : 1;
	};
	auto navalStaticBlocked = [&](const CEnemyInfo* enemy, float& reachOut) {
		return navalStaticClass(enemy, reachOut) == 1;
	};
	// Owner 2026-12-16 (Deeploria replay: 7 Argonauts sent one after another at Sthenos guarding a
	// legion base, 9:23-10:08): any target inside the reach of a static this task may not attack is
	// out of bounds too, because reaching it means sailing into that reach. One O(enemy infos x defs)
	// pass per FindTarget builds the blocking circles; each candidate is O(blockers).
	// A static only a pack may attack (no member outranges it, packShips or more it outranges) is taken
	// first: nothing inside its reach is a target until it is gone, so the pack goes for it with one
	// command (ISquadTask::Attack then lets them close in together) instead of sailing past it.
	struct SBlocker {
		ICoreUnit::Id id;
		AIFloat3 pos;
		float reach;
		float radius;
	};
	std::vector<SBlocker> blockers;
	std::vector<SBlocker> packGuards;
	if (staticPolicy.enabled && !memberDefs.empty()) {
		for (const auto& kv : circuit->GetEnemyInfos()) {
			const CEnemyInfo* enemy = kv.second;
			if ((enemy == nullptr) || (enemy->GetCircuitDef() == nullptr) || enemy->GetCircuitDef()->IsMobile()) continue;
			float reach = 0.f;
			const int cls = navalStaticClass(enemy, reach);
			if (cls == 1) blockers.push_back({enemy->GetId(), enemy->GetPos(), reach, reach + staticPolicy.keepOutMargin});
			else if (cls == 2) packGuards.push_back({enemy->GetId(), enemy->GetPos(), reach, reach + staticPolicy.keepOutMargin});
		}
	}
	auto protectedBy = [&blockers](const AIFloat3& at) -> const SBlocker* {
		for (const SBlocker& b : blockers) if (at.SqDistance2D(b.pos) < SQUARE(b.radius)) return &b;
		return nullptr;
	};
	auto behindPackGuard = [&packGuards](ICoreUnit::Id id, const AIFloat3& at) {
		for (const SBlocker& b : packGuards) if ((b.id != id) && (at.SqDistance2D(b.pos) < SQUARE(b.radius))) return true;
		return false;
	};
	for (unsigned i = 0; i < groups.size(); ++i) {
		const CEnemyManager::SEnemyGroup& group = groups[i];
		SSeaCandidate* groupTrace = nullptr;
		if (capture) {
			seaDecision.candidates.emplace_back();
			groupTrace = &seaDecision.candidates.back();
			groupTrace->group = int(i);
			groupTrace->x = group.pos.x; groupTrace->z = group.pos.z;
			groupTrace->cost = group.cost; groupTrace->influence = group.influence;
			groupTrace->checkPower = maxPower;
			groupTrace->influenceEvaluated = true; groupTrace->checkPowerEvaluated = true;
			groupTrace->members.assign(group.units.begin(), group.units.end());
			groupTrace->groupInputFrame = group.inputFrame;
			groupTrace->groupInputs = group.debugInputs;
			groupTrace->reason = "group eligible";
		}
		const bool nearby = localCombat && (pos.SqDistance2D(group.pos) <= localRadiusSq
			|| navalCombat.home.SqDistance2D(group.pos) <= homeRadiusSq);
		const bool outsideFocus = useAttackFocus && attackFocusRadiusSq > 0.f
			&& attackFocus.SqDistance2D(group.pos) > attackFocusRadiusSq;
        if ((outsideFocus && !nearby) || (localCombat && navalCombat.defend && !nearby)) {
			if (groupTrace != nullptr) groupTrace->reason = "outside assigned sector";
            continue;
        }
		if(corridor && battle->GetFrontLaneDistance(group.pos)>battle->GetFrontLaneWidth()
            && pos.SqDistance2D(group.pos)>rangeSlackSq
            && basePos.SqDistance2D(group.pos)>baseRadiusSq) {
			if (groupTrace != nullptr) groupTrace->reason = "outside front corridor";
			continue;
		}
		const bool isOverpowered = maxPower * 0.125f > group.influence;
		if (minimumCost <= 0.f && hasGoodTarget && isOverpowered) {
			if (groupTrace != nullptr) groupTrace->reason = "weak group skipped after good target";
			continue;
		}
		const float distBE = group.pos.distance2D(basePos);  // Base to Enemy distance
		const float scale = std::min(distBE / sqOBDist, 1.f);
		if (groupTrace != nullptr) {
			groupTrace->scale = scale; groupTrace->scaleEvaluated = true;
			groupTrace->enemyBaseDistance = distBE; groupTrace->enemyBaseDistanceEvaluated = true;
		}
		// Keep the original short-circuit order and query count. The reader
		// reports NaN for allied influence when this branch did not read it.
		const auto alliedInfluence = [&]() {
			const float value = inflMap->GetInfluenceAt(group.pos);
			if (groupTrace != nullptr) {
				groupTrace->allyInfluence = value; groupTrace->allyInfluenceEvaluated = true;
			}
			return value;
		};
		if (((maxPower <= group.influence * scale) && (alliedInfluence() < INFL_SAFE))
			|| !terrainMgr->CanMobileReachAt(area, group.pos, highestRange))
		{
			if (groupTrace != nullptr) groupTrace->reason =
				(maxPower <= group.influence * scale && groupTrace->allyInfluence < INFL_SAFE)
					? "insufficient power in unsafe influence" : "group unreachable";
			continue;
		}

		for (const ICoreUnit::Id eId : group.units) {
			SSeaCandidate* trace = nullptr;
			if (capture) {
				// Do not retain groupTrace across vector growth.
				groupTrace = nullptr;
				seaDecision.candidates.emplace_back();
				trace = &seaDecision.candidates.back();
				trace->id = eId; trace->group = int(i);
				trace->reason = "eligible; not selected";
			}
			CEnemyInfo* enemy = circuit->GetEnemyInfo(eId);
			if ((enemy == nullptr) || enemy->IsHidden()/* || (enemy->GetTasks().size() > 2)*/) {
				if (trace != nullptr) trace->reason = "missing or hidden";
				continue;
			}
			const AIFloat3& ePos = enemy->GetPos();
			if (trace != nullptr) {
				trace->x = ePos.x; trace->z = ePos.z; trace->cost = enemy->GetCost();
				trace->observedFrame = enemy->GetData()->GetLastSeen();
			}
			const AIFloat3& eVel = enemy->GetVel();
			if ((eVel.SqLength2D() >= maxSpeed)/* && (eVel.dot2D(pos - ePos) < 0)*/) {  // speed and direction
				if (trace != nullptr) trace->reason = "target too fast";
				continue;
			}

			const float elevation = map->GetElevationAt(ePos.x, ePos.z);
			const bool IsInWater = cdef->IsPredictInWater(elevation);
			CCircuitDef* edef = enemy->GetCircuitDef();
			if (edef != nullptr) {
				if (((edef->GetCategory() & canTargetCat) == 0)
					|| ((edef->GetCategory() & noChaseCat) != 0)
					|| (isAntiStatic && edef->IsMobile())
					|| circuit->GetCircuitDef(edef->GetId())->IsIgnore()  // NOTE: groups are created by leader, ignore flags could be different
					|| (edef->IsAbleToFly() && !(IsInWater ? cdef->HasSubToAir() : cdef->HasSurfToAir())))  // notAA
				{
					if (trace != nullptr) trace->reason = "category, ignore or weapon incompatibility";
					continue;
				}
				if (edef->IsInWater(elevation, ePos.y)) {
					if (!(IsInWater ? cdef->HasSubToWater() : cdef->HasSurfToWater())) {  // notAW
						if (trace != nullptr) trace->reason = "cannot fire at water target";
						continue;
					}
				} else {
					if (!(IsInWater ? cdef->HasSubToLand() : cdef->HasSurfToLand())) {  // notAL
						if (trace != nullptr) trace->reason = "cannot fire at land target";
						continue;
					}
				}
				if ((ePos.y - elevation > weaponRange)
					/*|| enemy->IsBeingBuilt()*/)
				{
					if (trace != nullptr) trace->reason = "target elevation exceeds weapon reach";
					continue;
				}
				float staticReach = 0.f;
				bool staticBlocked = false;
				if (!edef->IsMobile()) {
					if (staticPolicy.enabled) {
						staticBlocked = navalStaticBlocked(enemy, staticReach);
					} else if (RequiresStaticDefencePack(std::max(
						edef->GetMaxRange(CCircuitDef::RangeType::LAND),
						edef->GetMaxRange(CCircuitDef::RangeType::WATER)),
						static_cast<CMilitaryManager*>(manager)
							->CountSquadStaticDefenceShips(this))) {
						staticBlocked = true;
						staticReach = std::max(
							edef->GetMaxRange(CCircuitDef::RangeType::LAND),
							edef->GetMaxRange(CCircuitDef::RangeType::WATER));
					}
				}
				if (staticBlocked) {
					const float distance=pos.SqDistance2D(ePos);
					if (distance<blockedStaticDistance) {
						blockedStatic=true;
						blockedStaticDistance=distance;
						blockedStaticRange=staticReach;
						blockedStaticTarget=ePos;
					}
					if (trace != nullptr) trace->reason =
						"static defence requires grouped assault";
					continue;
				}
			} else {
				if (!(IsInWater ? cdef->HasSubToWater() : cdef->HasSurfToWater()) && (ePos.y < -SQUARE_SIZE * 5)) {  // notAW
					if (trace != nullptr) trace->reason = "unknown deep target; no water weapon";
					continue;
				}
			}
			if (const SBlocker* guard = protectedBy(ePos)) {
				const float distance=pos.SqDistance2D(guard->pos);
				if (distance<blockedStaticDistance) {
					blockedStatic=true;
					blockedStaticDistance=distance;
					blockedStaticRange=guard->reach;
					blockedStaticTarget=guard->pos;
				}
				if (trace != nullptr) trace->reason =
					"inside the reach of a static that outranges this squad";
				continue;
			}
			if (!packGuards.empty() && behindPackGuard(eId, ePos)) {
				if (trace != nullptr) trace->reason = "behind a static the pack must take first";
				continue;
			}

			const float sqOEDist = group.vagueMetric * pos.SqDistance2D(ePos) * scale;  // Own to Enemy distance
			if (trace != nullptr) { trace->metric = sqOEDist; trace->metricEvaluated = true; }
			// Owner 2026-11-24 (Swirly Rock AI 8 Tzars vs a cliff-top Persecutor): a target no stand
			// we can reach can shoot (shell can't climb that high, cliff lip in the way) is skipped
			// before it is picked. Only tested for a candidate that would win; cached per def/cell.
			if ((minSqDist > sqOEDist || sqOEDist < preferredMetric) && !cdef->IsAbleToFly()
				&& circuit->GetBattle()->CannotEverHit(cdef, area, pos, ePos, (edef != nullptr) ? edef->GetHeight() * 0.5f : 16.f))
			{
				continue;
			}
            // Fold preference into this existing eligibility scan: no extra
            // enemy traversal, callbacks or allocation for fortress targeting.
            if (edef != nullptr && targeting::Preferred(minimumCost, edef->GetCostM(),
                    edef->IsEnemyRoleAny(CCircuitDef::RoleMask::COMM), edef->IsEnemyRoleAny(CCircuitDef::RoleMask::AA))
                    && sqOEDist < preferredMetric) {
                preferredMetric = sqOEDist; preferred = enemy;
            }
			if (minSqDist > sqOEDist) {
				minSqDist = sqOEDist;
				bestTarget = enemy;
				hasGoodTarget |= !isOverpowered;
			}
		}
	}

    if (preferred != nullptr && (bestTarget == nullptr || targeting::WithinDetour(
            pos.SqDistance2D(preferred->GetPos()), pos.SqDistance2D(bestTarget->GetPos()), SQUARE(cdef->GetMaxRange())))) {
        bestTarget = preferred;
    }
	staticDefenceWait=bestTarget == nullptr && blockedStatic;
	if (staticDefenceWait
		&& (!geom::is_equal_pos(staticDefenceTarget, blockedStaticTarget)
			|| std::abs(staticDefenceRange-blockedStaticRange)>.5f)) {
		staticDefenceOrder=false;
		staticDefenceNextFrame=-1;
	}
	staticDefenceTarget=blockedStaticTarget;
	staticDefenceRange=blockedStaticRange;
	if (bestTarget != nullptr) {
		SetTarget(bestTarget);
		position = GetTarget()->GetPos();
		if (capture) {
			seaDecision.status = "target accepted";
			for (SSeaCandidate& candidate : seaDecision.candidates) {
				if (candidate.id == bestTarget->GetId()) candidate.reason = "selected";
			}
		}
	}
	// Return: target, startPos=leader->pos, endPos=position
}

bool CAttackTask::HoldForStaticDefence()
{
	CCircuitAI* circuit=manager->GetCircuit();
	if (leader == nullptr || !geom::is_valid(staticDefenceTarget)) return false;
	const int frame=circuit->GetLastFrame();
	if (staticDefenceOrder && frame<staticDefenceNextFrame) return true;
	staticDefenceNextFrame=frame+5*FRAMES_PER_SEC;
	staticDefenceOrder=true;

	const AIFloat3 leadPos=leader->GetPos(frame);
	const float required=staticDefenceRange
		+ std::max(0.f, staticDefenceRangeMargin)+SQUARE_SIZE*2;
	AIFloat3 away=leadPos-staticDefenceTarget;
	float length=std::sqrt(away.SqLength2D());
	const auto& recovery=GetCasualtyRecovery();
	if (length<1.f && recovery != nullptr) {
		away=AIFloat3(recovery->homeX-staticDefenceTarget.x,0.f,
			recovery->homeZ-staticDefenceTarget.z);
		length=std::sqrt(away.SqLength2D());
	}
	if (length<1.f) away=AIFloat3(1.f,0.f,0.f);
	else away/=length;

	CTerrainManager* terrainMgr=circuit->GetTerrainManager();
	AIFloat3 hold;
	bool found=false;
	for (int turn=0;turn<8 && !found;++turn) {
		const float angle=float(turn)*.7853981634f;
		const float c=std::cos(angle), s=std::sin(angle);
		const AIFloat3 direction(away.x*c-away.z*s,0.f,away.x*s+away.z*c);
		AIFloat3 candidate=staticDefenceTarget+direction*required;
		CTerrainManager::CorrectPosition(candidate);
		if (terrainMgr->CanMoveToPos(leader->GetArea(),candidate)) {
			hold=candidate; found=true;
		}
	}
	if (!found) hold=leadPos;
	for (CCircuitUnit* unit : units) {
		if (ITravelAction* travelAct = unit->GetTravelAct(); travelAct != nullptr) {
			travelAct->StateWait();
		}
		TRY_UNIT(circuit, unit,
			unit->CmdSetTarget(nullptr);
			unit->CmdStop();
			if (found) unit->CmdMoveTo(hold,UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY,
				frame+FRAMES_PER_SEC*30);
			if (found) unit->CmdWantedSpeed(FormationMoveSpeed());
		)
	}
	if (CapturesSeaDecision()) seaDecision.activity=
		found ? "hold outside static defence; wait for assault pack"
			: "stop outside static defence; no legal hold";
	return true;
}

bool CAttackTask::HoldForAttackPack()
{
	CCircuitAI* circuit=manager->GetCircuit();
	if (leader == nullptr) return false;
	const int frame=circuit->GetLastFrame();
	if (frame<attackPackNextFrame) return true;
	attackPackNextFrame=frame+5*FRAMES_PER_SEC;
	const auto& recovery=GetCasualtyRecovery();
	AIFloat3 home=recovery == nullptr
		? circuit->GetSetupManager()->GetBasePos()
		: AIFloat3(recovery->homeX,0.f,recovery->homeZ);
	home=circuit->GetTerrainManager()->GetMovePosition(leader->GetArea(),home);
	for (CCircuitUnit* unit : units) {
		if (ITravelAction* travelAct = unit->GetTravelAct(); travelAct != nullptr) {
			travelAct->StateWait();
		}
		TRY_UNIT(circuit, unit,
			unit->CmdSetTarget(nullptr);
			unit->CmdStop();
			unit->Gather(home,frame+FRAMES_PER_SEC*30);
			unit->CmdWantedSpeed(FormationMoveSpeed());
		)
	}
	return true;
}

bool CAttackTask::ContinueNavalTransit()
{
	if (navalCombat.defend || !geom::is_valid(attackFocus)) return false;
	FallbackFocusPos();
	return true;
}

void CAttackTask::ApplyTargetPath(const CQueryPathSingle* query)
{
	if (IsCasualtyRecoveryActive()) return;
	pPath = query->GetPathInfo();

	if (!pPath->posPath.empty()) {
		if (CapturesSeaDecision()) seaDecision.activity = "target path accepted";
		ActivePath(lowestSpeed);
	} else {
		if (CapturesSeaDecision()) seaDecision.activity = "empty target path; fallback";
        if (navalCombat.defend || geom::is_valid(attackFocus)) FallbackFocusPos();
        else FallbackFrontPos();
	}
}

void CAttackTask::FallbackFocusPos()
{
    CCircuitAI* circuit = manager->GetCircuit();
    const AIFloat3& startPos = leader->GetPos(circuit->GetLastFrame());
    const AIFloat3& goal = navalCombat.defend ? navalCombat.home : attackFocus;
    // Naval objective creep uses the battlefield's water-route snapshot. The
    // generic asynchronous path query repeatedly hangs on long open-water
    // goals, leaving a promoted ATTACK squad at its rally with target=-1.
    const int frame = circuit->GetLastFrame();
    if (!navalCombat.defend && geom::is_valid(navalCombat.home)
        && geom::is_valid(goal)
        && geom::is_equal_pos(navalLaneGoal, goal)
        && !pPath->posPath.empty()) {
        if (frame - navalLaneFrame < 30 * FRAMES_PER_SEC) {
            if (frame - navalLaneFrame >= 3 * FRAMES_PER_SEC) {
                navalLaneFrame = frame;
                AdvanceNavalLane();
            }
            if (CapturesSeaDecision()) seaDecision.activity = "assigned coast lane active";
            return;
        }
    }
    if (!navalCombat.defend && geom::is_valid(navalCombat.home)
        && geom::is_valid(goal)) {
        const auto route = circuit->GetBattle()->GetTerrainRoute(
            startPos, goal, 5, 10.f, 1.f, 3.f, 1000000.f);
        if (route.size() >= 2) {
            auto lane = std::make_shared<CPathInfo>();
            CPathFinder* pathfinder = circuit->GetPathfinder();
            lane->posPath.reserve(route.size());
            lane->path.reserve(route.size());
            for (const AIFloat3& point : route) lane->PushPos(point, pathfinder);
            pPath = std::move(lane);
            navalLaneGoal = goal;
            navalLaneFrame = frame;
            navalLaneIndex = 0;
            AdvanceNavalLane();
            if (CapturesSeaDecision()) seaDecision.activity = "assigned coast lane accepted";
            return;
        }
    }
    CPathFinder* pathfinder = circuit->GetPathfinder();
    const float pathRange = DEFAULT_SLACK * 4;
	const unsigned revision = navalRevision;
    std::shared_ptr<IPathQuery> query = pathfinder->CreatePathSingleQuery(
        leader, circuit->GetThreatMap(), startPos, goal, pathRange);
    pathQueries[leader] = query;
    pathfinder->RunQuery(circuit->GetScheduler().get(), query, [this, revision](const IPathQuery* query) {
        this->ApplyFocusPos(static_cast<const CQueryPathSingle*>(query), revision);
    });
}

void CAttackTask::AdvanceNavalLane()
{
    if (pPath == nullptr || pPath->posPath.empty() || leader == nullptr) return;
    const int frame = manager->GetCircuit()->GetLastFrame();
    const AIFloat3& start = leader->GetPos(frame);
    // A locked MOVE must carry the fleet through open water, not stop every
    // few seconds to pack all hulls onto the same short rally waypoint.
    const float minimumLeg = leader->SurfaceMicro()
        ? std::max(600.f, manager->GetCircuit()->GetMilitaryManager()->GetSurfacePolicy().radius)
        : 600.f;
	const auto& route = pPath->posPath;
	navalLaneIndex = naval_lane::NextWaypointIndex(route, start, navalLaneIndex, minimumLeg,
		[](const AIFloat3& a, const AIFloat3& b) { return a.SqDistance2D(b); });
	const AIFloat3 waypoint = route[navalLaneIndex];
    for (CCircuitUnit* unit : units) {
        if (unit == nullptr || unit->GetTask() != this) continue;
        TRY_UNIT(manager->GetCircuit(), unit,
            unit->CmdSetFireState(CCircuitDef::FireType::OPEN);
            unit->CmdSetTarget(GetNavalTransit() ? GetTarget() : nullptr);
            unit->CmdMoveTo(waypoint, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY,
                frame + 12 * FRAMES_PER_SEC);
            unit->CmdWantedSpeed(lowestSpeed);
        )
    }
}

void CAttackTask::ApplyFocusPos(const CQueryPathSingle* query, unsigned revision)
{
	if (IsCasualtyRecoveryActive()) return;
	// A home emergency can end while its path is in flight. Never apply that
	// obsolete objective; the existing update cadence submits the next query.
	if (revision != navalRevision) return;
    pPath = query->GetPathInfo();
    if (!pPath->path.empty()) {
		if (CapturesSeaDecision()) seaDecision.activity = "assigned coast path accepted";
        ActivePath(lowestSpeed);
        return;
    }
    Fallback();
	if (CapturesSeaDecision()) seaDecision.activity = "assigned coast path empty; fallback";
}

void CAttackTask::FallbackFrontPos()
{
	CCircuitAI* circuit = manager->GetCircuit();
	circuit->GetMilitaryManager()->FillFrontPos(leader, urgentPositions);
	if (urgentPositions.empty()) {
		FallbackBasePos();
		return;
	}

	const AIFloat3& startPos = leader->GetPos(circuit->GetLastFrame());
	const float pathRange = DEFAULT_SLACK * 4;

	CPathFinder* pathfinder = circuit->GetPathfinder();
	std::shared_ptr<IPathQuery> query = pathfinder->CreatePathMultiQuery(
			leader, circuit->GetThreatMap(),
			startPos, pathRange, urgentPositions);
	pathQueries[leader] = query;

	pathfinder->RunQuery(circuit->GetScheduler().get(), query, [this](const IPathQuery* query) {
		this->ApplyFrontPos(static_cast<const CQueryPathMulti*>(query));
	});
}

void CAttackTask::ApplyFrontPos(const CQueryPathMulti* query)
{
	if (IsCasualtyRecoveryActive()) return;
	pPath = query->GetPathInfo();

	if (!pPath->path.empty()) {
		if (pPath->path.size() > 2) {
			ActivePath(FormationMoveSpeed());
		}
	} else {
		FallbackBasePos();
	}
}

void CAttackTask::FallbackBasePos()
{
	CCircuitAI* circuit = manager->GetCircuit();
	CSetupManager* setupMgr = circuit->GetSetupManager();

	const AIFloat3& startPos = leader->GetPos(circuit->GetLastFrame());
	const AIFloat3& endPos = setupMgr->GetBasePos();
	const float pathRange = DEFAULT_SLACK * 4;

	CPathFinder* pathfinder = circuit->GetPathfinder();
	std::shared_ptr<IPathQuery> query = pathfinder->CreatePathSingleQuery(
			leader, circuit->GetThreatMap(),
			startPos, endPos, pathRange);
	pathQueries[leader] = query;

	pathfinder->RunQuery(circuit->GetScheduler().get(), query, [this](const IPathQuery* query) {
		this->ApplyBasePos(static_cast<const CQueryPathSingle*>(query));
	});
}

void CAttackTask::ApplyBasePos(const CQueryPathSingle* query)
{
	if (IsCasualtyRecoveryActive()) return;
	pPath = query->GetPathInfo();

	if (!pPath->path.empty()) {
		if (pPath->path.size() > 2) {
			ActivePath(FormationMoveSpeed());
		}
	} else {
		Fallback();
	}
}

void CAttackTask::Fallback()
{
	// should never happen
	CCircuitAI* circuit = manager->GetCircuit();
	for (CCircuitUnit* unit : units) {
		ITravelAction* travelAct = unit->GetTravelAct();
		if (travelAct == nullptr || travelAct->GetState() == IAction::State::WAIT) {
			continue;
		}
		travelAct->StateWait();
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
		)
	}
}

} // namespace circuit
