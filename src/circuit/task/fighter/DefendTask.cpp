/*
 * DefendTask.cpp
 *
 *  Created on: Feb 12, 2016
 *      Author: rlcevg
 */

#include "task/fighter/DefendTask.h"
#include "task/fighter/AttackTask.h"
#include "task/fighter/TargetPreference.h"
#include "Log.h"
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
#include "control/kernel/NavalStaticRule.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include <algorithm>
#include <utility>
#include <vector>

#include "spring/SpringMap.h"

#include "OOAICallback.h"
#include "AISCommands.h"

namespace circuit {

using namespace springai;
using namespace terrain;

CDefendTask::CDefendTask(ITaskModule* mgr, const AIFloat3& position,
						 FightType check, FightType promote, float maxPower, float powerMod, int gatherDeadline)
		: ISquadTask(mgr, FightType::DEFEND, powerMod)
		, check(check)
		, promote(promote)
		, maxPower(maxPower * powerMod)
		, createdFrame(mgr->GetCircuit()->GetLastFrame())
		, gatherDeadline(gatherDeadline)
{
	this->position = position;
}

CDefendTask::~CDefendTask()
{
}

void CDefendTask::SetNavalCombat(const SNavalCombat& value)
{
	ISquadTask::SetNavalCombat(value);
	if (value.defend && geom::is_valid(value.home)) {
		position = value.home;
	}
}

void CDefendTask::SetPosition(const AIFloat3& pos)
{
	if (position.SqDistance2D(pos) <= SQUARE(32.f)) return;
	position = pos;
	if (navalCombat.defend) navalCombat.home = pos;
	CCircuitAI* circuit = manager->GetCircuit();
	const int timeout = circuit->GetLastFrame() + FRAMES_PER_SEC * 60;
	for (CCircuitUnit* unit : units) {
		if (unit == nullptr || unit->IsDead() || unit->GetTask() != this
			|| unit->Blocker() != nullptr) continue;
		const CCircuitDef* def = unit->GetCircuitDef();
		if (def == nullptr || (!def->IsFloater() && !def->IsSurfer()
			&& !def->IsSubmarine())) continue;
		unit->CmdSetTarget(nullptr);
		unit->CmdMoveTo(position, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
		unit->CmdWantedSpeed(FormationMoveSpeed());
	}
}

void CDefendTask::SetAttackFocus(const AIFloat3& pos, float radius)
{
    attackFocus = geom::is_valid(pos) ? pos : AIFloat3(-1.f, 0.f, -1.f);
    attackFocusRadius = std::isfinite(radius) ? std::max(0.f, radius) : 0.f;
}

bool CDefendTask::CanAssignTo(CCircuitUnit* unit) const
{
	// Neither direction may merge a script-owned cohort into ordinary defence.
	CDefendTask* current = static_cast<CDefendTask*>(unit->GetTask());  // 2026-10-22: null-safe
	if (current == nullptr || IsGather() || current->IsGather()
		|| TreatSupportAsCombat() != current->TreatSupportAsCombat()
		|| GetCombatRetreat() != current->GetCombatRetreat()
		|| !CanMergeCasualtyRecovery(*current)) return false;
	return (leader == nullptr || leader->GetCircuitDef()->GetTargetMinCost() == unit->GetCircuitDef()->GetTargetMinCost())
        && (attackPower < maxPower) && (current->GetPromote() == promote);
}

void CDefendTask::AssignTo(CCircuitUnit* unit)
{
	ISquadTask::AssignTo(unit);
	CCircuitDef* cdef = unit->GetCircuitDef();
	highestRange = std::max(highestRange, cdef->GetLosRadius());

	if (IsSupportFollower(cdef) && (leader != unit)) {
		unit->PushBack(new CSupportAction(unit));
	}

	int squareSize = manager->GetCircuit()->GetPathfinder()->GetSquareSize();
	ITravelAction* travelAction;
	if (cdef->IsAttrSiege() && cdef->GetStandoff() <= 0.f) {
		travelAction = new CFightAction(unit, squareSize);
	} else {
		travelAction = new CMoveAction(unit, squareSize);
	}
	unit->PushTravelAct(travelAction);
	travelAction->StateWait();
	unit->SetAllowedToJump(cdef->IsAbleToJump() && cdef->IsAttrJump());
}

void CDefendTask::RemoveAssignee(CCircuitUnit* unit)
{
	ISquadTask::RemoveAssignee(unit);
	if (leader == nullptr) {
		manager->AbortTask(this);
	}
}

void CDefendTask::Start(CCircuitUnit* unit)
{
	CCircuitAI* circuit = manager->GetCircuit();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const CCircuitDef* def = unit->GetCircuitDef();
	const bool naval = def != nullptr
		&& (def->IsFloater() || def->IsSurfer() || def->IsSubmarine());
	const bool compactNavalGather = IsGather() && navalCombat.defend && def != nullptr
		&& naval;
	AIFloat3 pos = geom::get_radial_pos(position,
		SQUARE_SIZE * (compactNavalGather ? 8 : 32));
	CTerrainManager::CorrectPosition(pos);
	if (!compactNavalGather) {
		AIFloat3 freePos = terrainMgr->FindBuildSite(unit->GetCircuitDef(), pos, 300.0f, UNIT_NO_FACING, true);
		// AIFloat3 freePos = terrainMgr->FindSpringBuildSite(unit->GetCircuitDef(), pos, 300.0f, UNIT_NO_FACING);
		pos = geom::is_valid(freePos) ? freePos : pos;
	}

	TRY_UNIT(circuit, unit,
		// Standoff hulls acquire fire targets only through SET_TARGET. FIGHT
		// is retained for legacy/land squads, but would independently target
		// nearby ships and override naval kite decisions.
		if (naval) {
			unit->CmdMoveTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY,
					circuit->GetLastFrame() + FRAMES_PER_SEC * 60);
		} else {
			unit->CmdFightTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY,
					circuit->GetLastFrame() + FRAMES_PER_SEC * 60);
		}
		unit->CmdWantedSpeed(FormationMoveSpeed());
	)
}

void CDefendTask::Update()
{
	++updCount;
	if (UpdateCasualtyRecovery()) return;

	/*
	 * Promote task if possible
	 */
	if (updCount % 32 == 1) {
		CMilitaryManager* militaryMgr = static_cast<CMilitaryManager*>(manager);
		/*
		 * Wait cap. maxPower is re-set every 5 s from the strongest enemy group
		 * (see CMilitaryManager::UpdateDefenceTasks), so a squad that never
		 * outgrows it never attacks: cruisers were seen massing for most of a
		 * game against a threat they could not reach. A role that sets
		 * quota.attackWait promotes any squad that has waited that long and is
		 * at least the base attack quota - a wave now beats parity never.
		 */
		const bool naval = GetNavalCombat().localRadius > 0.f;
		const float waitSec = militaryMgr->GetAttackWaitSeconds(naval);
		const int frame = manager->GetCircuit()->GetLastFrame();
		const bool waitedOut = !IsGather() && (waitSec > 0.f) && (promote == FightType::ATTACK)
				&& (frame - createdFrame > int(waitSec * FRAMES_PER_SEC))
				&& (attackPower >= militaryMgr->GetMinAttackers(naval));
		if (waitedOut) {
			manager->GetCircuit()->LOG("DEFEND: squad of %i waited %.0fs at power %.0f (needed %.0f); attacking anyway",
					int(units.size()), float(frame - createdFrame) / FRAMES_PER_SEC, attackPower, maxPower);
		}
		const bool gatherExpired = IsGather() && frame >= gatherDeadline;
		const bool attackPackReady = promote != FightType::ATTACK || AttackPackReady();
		if (!attackPackReady && frame-createdFrame >= 5*FRAMES_PER_SEC) {
			manager->GetCircuit()->LOG(
				"DEFEND: attack admission waits for minimum pack ships=%i need=%i",
				int(units.size()), GetMinimumAttackShips());
		}
		const bool powerPermission=attackPermissionSet ? attackPermission
			: ((attackPower>=maxPower) || gatherExpired || waitedOut
				|| (!IsGather() && !militaryMgr->GetTasks(check).empty()));
		if (attackPackReady && powerPermission) {
			if (IsGather()) {
				manager->GetCircuit()->LOG("[Gather] launch units=%i power=%.5f threshold=%.5f expired=%i",
						int(units.size()), attackPower, maxPower, int(gatherExpired));
			}
			IFighterTask* task = militaryMgr->Enqueue(TaskF::Common(promote));
			if (auto* squad = dynamic_cast<ISquadTask*>(task)) {
				squad->CopyCasualtyRecoveryFrom(*this);
				squad->CopyNavalCombatPolicyFrom(*this);
			}
            if (IsGather() && geom::is_valid(attackFocus)) {
                if (auto* attack = dynamic_cast<CAttackTask*>(task)) {
                    attack->SetAttackFocus(attackFocus, attackFocusRadius);
                }
            }
			decltype(units) tmpUnits = units;
			for (CCircuitUnit* unit : tmpUnits) {
				manager->AssignTask(unit, task);
			}
//			manager->DoneTask(this);  // NOTE: RemoveAssignee() will abort task
			return;
		}
	}

	/*
	 * Merge tasks if possible
	 */
	// A gathering standoff hull keeps its finite rally task, but nearby
	// contacts are handled through MOVE + SET_TARGET instead of an ATTACK that
	// would pin the ship in place. One bounded enemy scan per 16 updates.
	if (IsGather()) {
		if (updCount % 16 == 2) {
			IFighterTask::Update(); // preserve shield retreat checks
			if (leader == nullptr) return;
			const auto* leaderDef = leader->GetCircuitDef();
			if (leaderDef->GetStandoff() <= 0.f
					|| (!leaderDef->IsFloater() && !leaderDef->IsSurfer())) return;
			CCircuitAI* circuit = manager->GetCircuit();
			const int frame = circuit->GetLastFrame();
			const AIFloat3 rally = position;
			const bool hasEnemy = FindTarget();
			position = rally;
			const float contactRange = highestRange * 1.1f;
			if (hasEnemy && GetTarget() != nullptr
					&& (leader->SurfaceMicro() ? leader->GetPos(frame) : rally)
						.SqDistance2D(GetTarget()->GetPos()) <= SQUARE(contactRange)) {
				Attack(frame);
			} else {
				const int timeout = frame + FRAMES_PER_SEC * 20;
				for (CCircuitUnit* unit : units) {
					if (unit->Blocker() != nullptr) continue;
					unit->CmdSetTarget(nullptr);
					if (unit->GetPos(frame).SqDistance2D(rally) > SQUARE(96.f)) {
						unit->CmdMoveTo(rally, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
						unit->CmdWantedSpeed(FormationMoveSpeed());
					}
				}
			}
		}
		return;
	}
	ISquadTask* task = GetMergeTask();
	if (task != nullptr) {
		task->Merge(this);
		units.clear();
		manager->AbortTask(this);
		return;
	}

	/*
	 * No regroup
	 */
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	bool isExecute = (updCount % 16 == 2);
	if (!isExecute) {
		for (CCircuitUnit* unit : units) {
			isExecute |= unit->IsForceUpdate(frame);
		}
		if (!isExecute) {
			return;
		}
	} else {
		ISquadTask::Update();
		if (leader == nullptr) {  // task aborted
			return;
		}
	}

	/*
	 * Update target
	 */
	const bool isTargetsFound = FindTarget();

	const AIFloat3& startPos = leader->GetPos(frame);
	state = State::ROAM;
	if ((GetTarget() != nullptr) || isTargetsFound) {
		const float slack = (circuit->GetInflMap()->GetAllyDefendInflAt(position) > INFL_EPS) ? 500.f : 300.f;
		if (position.SqDistance2D(startPos) < SQUARE(highestRange + slack)) {
			state = State::ENGAGE;
			Attack(frame);
			return;
		}
	}

	if (!IsQueryReady(leader)) {
		return;
	}

	if (!isTargetsFound) {  // enemyPositions.empty()
		FallbackFrontPos();
		return;
	}

	CThreatMap* threatMap = circuit->GetThreatMap();
	const float eps = threatMap->GetSquareSize() * 2.f;
	const float pathRange = std::max(highestRange - eps, eps);

	CPathFinder* pathfinder = circuit->GetPathfinder();
	std::shared_ptr<IPathQuery> query = pathfinder->CreatePathMultiQuery(
			leader, threatMap,
			startPos, pathRange, enemyPositions);
	pathQueries[leader] = query;

	pathfinder->RunQuery(circuit->GetScheduler().get(), query, [this](const IPathQuery* query) {
		this->ApplyTargetPath(static_cast<const CQueryPathMulti*>(query));
	});
}

void CDefendTask::Merge(ISquadTask* task)
{
	CCircuitAI* circuit = manager->GetCircuit();
	int frame = circuit->GetLastFrame();
	const AIFloat3& leadPos = leader->GetPos(frame);
	frame += FRAMES_PER_SEC * 60;

	const std::set<CCircuitUnit*>& rookies = task->GetAssignees();
	for (CCircuitUnit* unit : rookies) {
		unit->SetTask(this);

		TRY_UNIT(circuit, unit,
			if (unit->GetCircuitDef()->GetStandoff() > 0.f
					&& (unit->GetCircuitDef()->IsFloater() || unit->GetCircuitDef()->IsSurfer())) {
				unit->CmdMoveTo(leadPos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, frame);
			} else {
				unit->CmdFightTo(leadPos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, frame);
			}
		)
	}
	units.insert(rookies.begin(), rookies.end());
	// The wait cap counts from the older squad: merging into a newer one must
	// not restart it, or repeated merges defer the attack for ever (CR-012).
	createdFrame = std::min(createdFrame, static_cast<CDefendTask*>(task)->GetCreatedFrame());
	maxPower = std::max(maxPower, static_cast<CDefendTask*>(task)->GetMaxPower());
	attackPower += task->GetAttackPower();
	const std::set<CCircuitUnit*>& sh = task->GetShields();
	shields.insert(sh.begin(), sh.end());

	const std::map<float, std::set<CCircuitUnit*>>& rangers = task->GetRangeUnits();
	for (const auto& kv : rangers) {
		rangeUnits[kv.first].insert(kv.second.begin(), kv.second.end());
	}
}

bool CDefendTask::FindTarget()
{
	const bool capture = CapturesSeaDecision();
	if (capture) {
		seaDecision.frame = manager->GetCircuit()->GetLastFrame();
		seaDecision.status = "no eligible defensive target";
		seaDecision.gate = "defend";
		seaDecision.power = attackPower; seaDecision.modifier = powerMod;
		seaDecision.candidates.clear();
	}
	CCircuitAI* circuit = manager->GetCircuit();
	CMap* map = circuit->GetMap();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CThreatMap* threatMap = circuit->GetThreatMap();
	CInfluenceMap* inflMap = circuit->GetInflMap();
	const AIFloat3& pos = leader->GetPos(circuit->GetLastFrame());
	SArea* area = leader->GetArea();
	CCircuitDef* cdef = leader->GetCircuitDef();
	const float maxPower = attackPower * powerMod;
	const float weaponRange = cdef->GetMaxRange() * 0.9f;
	const int canTargetCat = cdef->GetTargetCategory();
	const int noChaseCat = cdef->GetNoChaseCategory();

	const AIFloat3& basePos = circuit->GetSetupManager()->GetBasePos();
	const float baseRange = circuit->GetMilitaryManager()->GetBaseDefRange();
	const float sqBaseRange = SQUARE(baseRange);

	CEnemyInfo* bestTarget = nullptr;
    CEnemyInfo* preferred = nullptr;
    float preferredMetric = std::numeric_limits<float>::max();
    const float minimumCost = cdef->GetTargetMinCost();
	float minSqDist = std::numeric_limits<float>::max();

	SetTarget(nullptr);  // make adequate enemy->GetTasks().size()
	if (cdef->IsSurfaceFireOnly()
		&& cdef->IsInWater(map->GetElevationAt(pos.x, pos.z), pos.y)) {
		leader->TrySetFireState(CCircuitDef::FireType::HOLD);
		enemyPositions.clear();
		urgentPositions.clear();
		if (capture) seaDecision.status = "submerged; defensive fire held";
		return false;
	}
	if (cdef->IsSurfaceFireOnly()) {
		leader->TrySetFireState(cdef->GetFireState());
	}
	enemyPositions.clear();
	threatMap->SetThreatType(leader);
	const CCircuitAI::EnemyInfos& enemies = circuit->GetEnemyInfos();
	// Owner 2026-12-16 naval static rule (as CAttackTask::FindTarget): a sea static that no member
	// outranges, with fewer than packShips outranged members able to hit it, is not a defend target,
	// and nothing inside its reach is either. Distinct member defs O(members); circles O(enemies x defs).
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
	struct SBlocker {
		AIFloat3 pos;
		float radius;
	};
	std::vector<SBlocker> blockers;
	std::vector<ICoreUnit::Id> blockedStatics;
	for (auto& kv : enemies) {
		if (memberDefs.empty()) break;
		const CEnemyInfo* enemy = kv.second;
		if ((enemy == nullptr) || (enemy->GetCircuitDef() == nullptr) || enemy->GetCircuitDef()->IsMobile()) continue;
		int outranging = 0, outranged = 0;
		float reach = 0.f;
		bool qualifies = false;
		for (const auto& entry : memberDefs) {
			float own = 0.f, its = 0.f;
			if (!NavalStaticReaches(circuit, entry.first, pos, enemy, staticPolicy.seaOnly, own, its)) break;
			qualifies = true;
			reach = std::max(reach, its);
			if (!(own > 0.f)) continue;
			if (naval_static::Outranges(own, its, staticPolicy)) outranging += entry.second;
			else outranged += entry.second;
		}
		if (qualifies && !naval_static::TaskMayTarget(outranging, outranged, staticPolicy)) {
			blockers.push_back({enemy->GetPos(), reach + staticPolicy.keepOutMargin});
			blockedStatics.push_back(enemy->GetId());
		}
	}
	for (auto& kv : enemies) {
		CEnemyInfo* enemy = kv.second;
		SSeaCandidate* trace = nullptr;
		if (capture) {
			seaDecision.candidates.emplace_back();
			trace = &seaDecision.candidates.back();
			trace->id = enemy->GetId();
			trace->cost = enemy->GetCost();
			trace->reason = "eligible; not selected";
		}
		if (enemy->IsHidden() || (enemy->GetTasks().size() > 2)) {
			if (trace != nullptr) trace->reason = "hidden or assigned to more than two tasks";
			continue;
		}

		const AIFloat3& ePos = enemy->GetPos();
		if (trace != nullptr) {
			trace->x = ePos.x; trace->z = ePos.z;
			trace->observedFrame = enemy->GetData()->GetLastSeen();
		}
		if ((inflMap->GetAllyDefendInflAt(ePos) < INFL_EPS)
			|| !terrainMgr->CanMoveToPos(area, ePos))
		{
			if (trace != nullptr) trace->reason = "outside allied defense influence or unreachable";
			continue;
		}

		const float sqEBDist = basePos.SqDistance2D(ePos);
		float checkPower = maxPower;
		if (sqEBDist < sqBaseRange) {
			checkPower *= 4.0f - 3.0f / baseRange * sqrtf(sqEBDist);  // 400% near base
		}
		const float targetThreat = threatMap->GetThreatAt(ePos);
		if (trace != nullptr) {
			trace->checkPower = checkPower; trace->influence = targetThreat;
			trace->checkPowerEvaluated = true; trace->influenceEvaluated = true;
		}
		if (checkPower <= targetThreat) {
			if (trace != nullptr) trace->reason = "insufficient defense power";
			continue;
		}

		const float elevation = map->GetElevationAt(ePos.x, ePos.z);
		const bool IsInWater = cdef->IsPredictInWater(elevation);
		CCircuitDef* edef = enemy->GetCircuitDef();
		if (edef != nullptr) {
			if (((edef->GetCategory() & canTargetCat) == 0)
				|| ((edef->GetCategory() & noChaseCat) != 0)
				|| circuit->GetCircuitDef(edef->GetId())->IsIgnore()
				|| (edef->IsAbleToFly() && !(IsInWater ? cdef->HasSubToAir() : cdef->HasSurfToAir())))  // notAA
			{
				if (trace != nullptr) trace->reason = "category, ignore or weapon incompatibility";
				continue;
			}
			float elevation = map->GetElevationAt(ePos.x, ePos.z);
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
		} else {
			if (!(IsInWater ? cdef->HasSubToWater() : cdef->HasSurfToWater()) && (ePos.y < -SQUARE_SIZE * 5)) {  // notAW
				if (trace != nullptr) trace->reason = "unknown deep target; no water weapon";
				continue;
			}
		}
		if (!blockers.empty()) {
			bool guarded = std::find(blockedStatics.begin(), blockedStatics.end(), enemy->GetId()) != blockedStatics.end();
			for (const SBlocker& b : blockers) {
				if (guarded) break;
				guarded = ePos.SqDistance2D(b.pos) < SQUARE(b.radius);
			}
			if (guarded) {
				if (trace != nullptr) trace->reason = "a static that outranges this squad guards it";
				continue;
			}
		}

		float sqDist = pos.SqDistance2D(ePos);
		if (trace != nullptr) { trace->metric = sqDist; trace->metricEvaluated = true; }
		// Owner 2026-11-24: never pick a target no stand we can reach can shoot (cached per def/cell)
		if (!cdef->IsAbleToFly() && circuit->GetBattle()->CannotEverHit(cdef, area, pos, ePos, (edef != nullptr) ? edef->GetHeight() * 0.5f : 16.f)) {
			continue;
		}
            // Fold preference into this existing eligibility scan: no extra
            // enemy traversal, callbacks or allocation for fortress targeting.
            if (edef != nullptr && targeting::Preferred(minimumCost, edef->GetCostM(),
                    edef->IsEnemyRoleAny(CCircuitDef::RoleMask::COMM), edef->IsEnemyRoleAny(CCircuitDef::RoleMask::AA))
                    && sqDist < preferredMetric) {
                preferredMetric = sqDist; preferred = enemy;
            }
		if (minSqDist > sqDist) {
			minSqDist = sqDist;
			bestTarget = enemy;
		}
		enemyPositions.push_back(ePos);
	}

    if (preferred != nullptr && (bestTarget == nullptr || targeting::WithinDetour(
            pos.SqDistance2D(preferred->GetPos()), pos.SqDistance2D(bestTarget->GetPos()), SQUARE(cdef->GetMaxRange())))) {
        bestTarget = preferred;
    }
	if (bestTarget != nullptr) {
		SetTarget(bestTarget);
		position = GetTarget()->GetPos();
		if (capture) {
			seaDecision.status = "defensive target accepted";
			for (SSeaCandidate& candidate : seaDecision.candidates) {
				if (candidate.id == bestTarget->GetId()) candidate.reason = "selected";
			}
		}
	}
	if (enemyPositions.empty()) {
		return false;
	}

	return true;
	// Return: target, startPos=leader->pos, enemyPositions
}

void CDefendTask::ApplyTargetPath(const CQueryPathMulti* query)
{
	if (IsCasualtyRecoveryActive()) return;
	pPath = query->GetPathInfo();

	if (!pPath->posPath.empty()) {
		ActivePath(lowestSpeed);
	} else {
		Fallback();
	}
}

void CDefendTask::FallbackFrontPos()
{
	CCircuitAI* circuit = manager->GetCircuit();
	circuit->GetMilitaryManager()->FillFrontPos(leader, urgentPositions, true);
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

void CDefendTask::ApplyFrontPos(const CQueryPathMulti* query)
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

void CDefendTask::FallbackBasePos()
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

void CDefendTask::ApplyBasePos(const CQueryPathSingle* query)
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

void CDefendTask::Fallback()
{
	// should never happen
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	for (CCircuitUnit* unit : units) {
		// Hellas 2026-12-13 crash: a squad unit without a travel action
		if (ITravelAction* travelAct = unit->GetTravelAct(); travelAct != nullptr) {
			travelAct->StateWait();
		}
		TRY_UNIT(circuit, unit,
			if (unit->GetCircuitDef()->GetStandoff() > 0.f
					&& (unit->GetCircuitDef()->IsFloater() || unit->GetCircuitDef()->IsSurfer())) {
				unit->CmdMoveTo(position, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, frame + FRAMES_PER_SEC * 60);
			} else {
				unit->CmdFightTo(position, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, frame + FRAMES_PER_SEC * 60);
			}
			unit->CmdWantedSpeed(lowestSpeed);
		)
	}
}

} // namespace circuit
