/*
 * SquadTask.cpp
 *
 *  Created on: Jan 23, 2016
 *      Author: rlcevg
 */

#include "task/fighter/SquadTask.h"
#include "task/fighter/NavalFormation.h"
#include "task/fighter/StaticDefencePolicy.h"
#include "control/kernel/NavalStaticRule.h"
#include "task/IdleTask.h"
#include "map/InfluenceMap.h"
#include "map/ThreatMap.h"
#include "module/BuilderManager.h"
#include "module/MilitaryManager.h"
#include "terrain/TerrainManager.h"
#include "terrain/path/PathFinder.h"
#include "terrain/path/QueryLineMap.h"
#include "unit/action/TravelAction.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include "AISCommands.h"
#include "Log.h"

#include <cmath>

namespace circuit {

using namespace springai;
using namespace terrain;

ISquadTask::ISquadTask(ITaskModule* mgr, FightType type, float powerMod)
		: IFighterTask(mgr, type, powerMod)
		, lowestRange(std::numeric_limits<float>::max())
		, highestRange(.0f)
		, lowestSpeed(std::numeric_limits<float>::max())
		, highestSpeed(.0f)
		, leader(nullptr)
		, groupPos(-RgtVector)
		, prevGroupPos(-RgtVector)
		, pPath(std::make_shared<CPathInfo>())
		, groupFrame(0)
		, attackFrame(-1)
{
}

ISquadTask::~ISquadTask()
{
}

bool ISquadTask::IsSupportFollower(const CCircuitDef* def) const
{
	// Task-scoped policy is set before assignment, carried into promotion,
	// and checked on merge; ordinary support squads retain their behavior.
	return !supportAsCombat && def->IsRoleSupport();
}

void ISquadTask::AssignTo(CCircuitUnit* unit)
{
	IFighterTask::AssignTo(unit);
	CCircuitDef* cdef = unit->GetCircuitDef();
	// Casualties must be counted in every SEA-owned combat phase. A fleet can
	// spend most of a fight in DEFEND while its packet holds or approaches;
	// waiting for ATTACK promotion made a surviving unit's losses invisible.
	if (casualtyRecovery != nullptr) {
		casualtyRecovery->Add(unit->GetId());
	}

	const float range = cdef->GetMinRange();
	rangeUnits[range].insert(unit);

	if (leader == nullptr) {
		lowestRange  = cdef->GetMaxRange();
		highestRange = cdef->GetMaxRange();
		lowestSpeed  = cdef->GetSpeed();
		highestSpeed = cdef->GetSpeed();
		leader = unit;
	} else {
		lowestRange  = std::min(lowestRange,  cdef->GetMaxRange());
		highestRange = std::max(highestRange, cdef->GetMaxRange());
		lowestSpeed  = std::min(lowestSpeed,  cdef->GetSpeed());
		highestSpeed = std::max(highestSpeed, cdef->GetSpeed());
		if (IsSupportFollower(cdef)) {
			return;
		}
		if ((leader->GetArea() == nullptr) ||
			IsSupportFollower(leader->GetCircuitDef()) ||
			((unit->GetArea() != nullptr) && (unit->GetArea()->percentOfMap < leader->GetArea()->percentOfMap)))
		{
			leader = unit;
		}
	}
}

void ISquadTask::RemoveAssignee(CCircuitUnit* unit)
{
	IFighterTask::RemoveAssignee(unit);
	if (casualtyRecovery != nullptr
		&& casualtyRecovery->members.find(unit->GetId()) != casualtyRecovery->members.end()) {
		if (handlingDestroyedUnit) {
			if (casualtyRecovery->Destroy(unit->GetId())) {
				casualtyRecovery->NoteContact(manager->GetCircuit()->GetLastFrame());
			}
			if (casualtyRecovery->triggered) {
				casualtyRecovery->triggered = false;
				recoveryNextMoveFrame = manager->GetCircuit()->GetLastFrame();
				recoveryPatrolStep = 0;
				SetTarget(nullptr);
				state = State::REGROUP;
				manager->GetCircuit()->LOG(
					"SEA_RECOVERY: fleet lost=%i/%i live=%i target=%i home=%.0f,%.0f",
					casualtyRecovery->destroyed, casualtyRecovery->committed,
					int(casualtyRecovery->members.size()), casualtyRecovery->target,
					casualtyRecovery->homeX, casualtyRecovery->homeZ);
			}
		} else {
			// A transfer is not a loss. A receiving fleet task re-adds the ID.
			casualtyRecovery->Remove(unit->GetId());
		}
	}

	CCircuitDef* cdef = unit->GetCircuitDef();
	const float range = cdef->GetMinRange();
	std::set<CCircuitUnit*>& setUnits = rangeUnits[range];
	setUnits.erase(unit);
	if (setUnits.empty()) {
		rangeUnits.erase(range);
	}

	leader = nullptr;
	lowestRange = lowestSpeed = std::numeric_limits<float>::max();
	highestRange = highestSpeed = .0f;

	if (units.empty()) {
		return;
	}

	FindLeader(units.begin(), units.end());
}

void ISquadTask::Merge(ISquadTask* task)
{
	const std::set<CCircuitUnit*>& rookies = task->GetAssignees();
	// 2026-12-13: a leader or rookie without a travel action is skipped, not dereferenced
	ITravelAction* leaderAct = (leader != nullptr) ? leader->GetTravelAct() : nullptr;
	const IAction::State state = (leaderAct != nullptr) ? leaderAct->GetState() : IAction::State::WAIT;
	const std::shared_ptr<CPathInfo> lPath = (leaderAct != nullptr) ? leaderAct->GetPath() : nullptr;
	for (CCircuitUnit* unit : rookies) {
		unit->SetTask(this);
		if (IsSupportFollower(unit->GetCircuitDef())) {
			continue;
		}
		if (ITravelAction* travelAct = unit->GetTravelAct(); (travelAct != nullptr) && (lPath != nullptr)) {
			travelAct->SetPath(lPath);
			travelAct->SetState(state);
		}
	}
	units.insert(rookies.begin(), rookies.end());
	attackPower += task->GetAttackPower();
	const std::set<CCircuitUnit*>& sh = task->GetShields();
	shields.insert(sh.begin(), sh.end());

	const std::map<float, std::set<CCircuitUnit*>>& rangers = task->GetRangeUnits();
	for (const auto& kv : rangers) {
		rangeUnits[kv.first].insert(kv.second.begin(), kv.second.end());
	}
	FindLeader(rookies.begin(), rookies.end());
	if (navalFormationColumns>0 && pPath != nullptr
		&& pPath->posPath.size()>=2) ActivePath(lowestSpeed);
}

void ISquadTask::OnUnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	handlingDestroyedUnit = true;
	IFighterTask::OnUnitDestroyed(unit, attacker);
	handlingDestroyedUnit = false;
}

void ISquadTask::SetCasualtyRecovery(
	const std::shared_ptr<squad_recovery::SState>& recovery)
{
	casualtyRecovery = recovery;
}

void ISquadTask::CopyCasualtyRecoveryFrom(const ISquadTask& other)
{
	casualtyRecovery = other.casualtyRecovery;
	staticDefenceMinimumShips = other.staticDefenceMinimumShips;
	staticDefenceRangeMargin = other.staticDefenceRangeMargin;
	minimumAttackShips = other.minimumAttackShips;
	navalFormationColumns = other.navalFormationColumns;
	navalFormationLaneSpacing = other.navalFormationLaneSpacing;
	navalFormationRowSpacing = other.navalFormationRowSpacing;
	navalFormationLegLength = other.navalFormationLegLength;
	recoveryNextMoveFrame = other.recoveryNextMoveFrame;
	recoveryPatrolStep = other.recoveryPatrolStep;
}

void ISquadTask::CopyNavalCombatPolicyFrom(const ISquadTask& other)
{
	SetNavalCombat(other.navalCombat);
	supportAsCombat = other.supportAsCombat;
	combatRetreat = other.combatRetreat;
	navalTransit = other.navalTransit;
}

void ISquadTask::SetStaticDefencePolicy(int minimumShips, float rangeMargin)
{
	staticDefenceMinimumShips = std::isfinite(rangeMargin) && minimumShips > 0
		? minimumShips : 0;
	staticDefenceRangeMargin = staticDefenceMinimumShips > 0
		? std::max(0.f, rangeMargin) : 0.f;
}

bool ISquadTask::RequiresStaticDefencePack(float staticRange) const
{
	const int live=casualtyRecovery == nullptr
		? int(units.size()) : std::max(int(units.size()),int(casualtyRecovery->members.size()));
	return static_defence::RequiresPack(lowestRange, staticRange, live,
		staticDefenceMinimumShips, staticDefenceRangeMargin);
}

bool ISquadTask::StaticDefencePackReady(float staticRange) const
{
	return staticDefenceMinimumShips>0 && !RequiresStaticDefencePack(staticRange);
}

bool ISquadTask::RequiresStaticDefencePack(float staticRange,int liveShips) const
{
	return static_defence::RequiresPack(lowestRange,staticRange,liveShips,
		staticDefenceMinimumShips,staticDefenceRangeMargin);
}

void ISquadTask::SetMinimumAttackShips(int minimumShips)
{
	minimumAttackShips=std::max(0,minimumShips);
}

void ISquadTask::SetNavalFormation(int columns, float laneSpacing, float rowSpacing, float legLength)
{
	navalFormationColumns=std::clamp(columns,0,12);
	navalFormationLaneSpacing=std::isfinite(laneSpacing)
		? std::clamp(laneSpacing,0.f,256.f) : 0.f;
	navalFormationRowSpacing=std::isfinite(rowSpacing)
		? std::clamp(rowSpacing,0.f,256.f) : 0.f;
	navalFormationLegLength=std::isfinite(legLength)
		? std::max(0.f,legLength) : 0.f;
}

bool ISquadTask::AttackPackReady() const
{
	return static_defence::AttackPackReady(int(units.size()),minimumAttackShips);
}

bool ISquadTask::CanMergeCasualtyRecovery(const ISquadTask& other) const
{
	if (casualtyRecovery == other.casualtyRecovery) return true;
	return casualtyRecovery != nullptr && other.casualtyRecovery != nullptr
		&& casualtyRecovery->policy.SameAs(other.casualtyRecovery->policy)
		&& std::abs(casualtyRecovery->homeX - other.casualtyRecovery->homeX) <= SQUARE_SIZE * 8
		&& std::abs(casualtyRecovery->homeZ - other.casualtyRecovery->homeZ) <= SQUARE_SIZE * 8;
}

bool ISquadTask::ForgetUnit(CCircuitUnit* unit)
{
	// Called when a unit leaves the team by a path that skipped
	// RemoveAssignee (DeleteTeamUnit / ForgetUnitEverywhere). Every pointer
	// this squad keeps to it must go, above all the leader: the next
	// IsMergeSafe/CheckMergeTask read leader->GetPos() on a freed Unit.
	for (auto it = rangeUnits.begin(); it != rangeUnits.end();) {
		it->second.erase(unit);
		it = it->second.empty() ? rangeUnits.erase(it) : std::next(it);
	}
	if (casualtyRecovery != nullptr) {
		casualtyRecovery->Remove(unit->GetId());
	}
	const bool removed = IFighterTask::ForgetUnit(unit);
	if (leader == unit) {
		manager->GetCircuit()->LOG("SQUAD: %p forgot its leader %i; %u members left",
				(void*)this, unit->GetId(), unsigned(units.size()));
		leader = nullptr;
		lowestRange = lowestSpeed = std::numeric_limits<float>::max();
		highestRange = highestSpeed = .0f;
		if (!units.empty()) {
			FindLeader(units.begin(), units.end());
		}
	}
	return removed;
}

bool ISquadTask::WithdrawSurface(const AIFloat3& centre, const AIFloat3& danger)
{
	if (!combatRetreat || navalTransit || navalCombat.localRadius <= 0.f) return false;
	auto* circuit = manager->GetCircuit();
	const auto& policy = circuit->GetMilitaryManager()->GetSurfacePolicy();
	const int frame = circuit->GetLastFrame();
	bool moved = false;
	for (auto* hull : units) {
		if (hull->GetTask() != this || hull->IsDead() || hull->Blocker() != nullptr
				|| hull->GetPos(frame).SqDistance2D(centre) > SQUARE(policy.radius)) continue;
		moved |= hull->WithdrawSurface(danger, navalCombat.home);
	}
	return moved;
}

void ISquadTask::OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	if (!combatRetreat) return;
	if (unit->SurfaceEscaping() && unit->GetHealthPercent() > unit->GetCircuitDef()->GetRetreat()) return;
	IFighterTask::OnUnitDamaged(unit, attacker);
}

bool ISquadTask::UpdateCasualtyRecovery()
{
	if (!combatRetreat || casualtyRecovery == nullptr || !casualtyRecovery->active) return false;
	if (units.empty() || leader == nullptr) return true;
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	const int claimed=static_cast<CMilitaryManager*>(manager)
		->ClaimSquadCasualtyRecovery(this);
	if (claimed>0) {
		manager->GetCircuit()->LOG(
			"SEA_RECOVERY_CLAIM: ships=%i task=%i recovery=1",
			claimed, int(GetSeaDebugId()));
	}
	std::vector<std::pair<float,float>> positions;
	std::vector<CCircuitUnit*> recoveryUnits;
	positions.reserve(casualtyRecovery->members.size());
	recoveryUnits.reserve(casualtyRecovery->members.size());
	for (const int id : casualtyRecovery->members) {
		CCircuitUnit* member = manager->GetCircuit()->GetTeamUnit(id);
		if (member == nullptr) continue;
		const AIFloat3 pos=member->GetPos(frame);
		positions.emplace_back(pos.x,pos.z);
		recoveryUnits.push_back(member);
	}
	// Lock recovery to the first reachable survivor medoid. Replacements join
	// this forward rally; admitting each new hull must not move the whole fleet
	// toward the yard and issue a fresh formation order to every member.
	if (casualtyRecovery->rallyX<0.f || casualtyRecovery->rallyZ<0.f) {
		auto best=squad_recovery::EasiestRendezvous(positions);
		double bestCost=std::numeric_limits<double>::max();
		CTerrainManager* terrainMgr=circuit->GetTerrainManager();
		for (const auto& candidate:positions) {
			const AIFloat3 point(candidate.first,0.f,candidate.second);
			bool reachable=true;
			double cost=0;
			for (size_t i=0;i<recoveryUnits.size();++i) {
				CCircuitUnit* member=recoveryUnits[i];
				if (!terrainMgr->CanMoveToPos(member->GetArea(),point)) { reachable=false; break; }
				const double dx=positions[i].first-candidate.first;
				const double dz=positions[i].second-candidate.second;
				cost+=dx*dx+dz*dz;
			}
			if (reachable && cost<bestCost) { bestCost=cost; best=candidate; }
		}
		casualtyRecovery->rallyX=bestCost<1e30 ? best.first : casualtyRecovery->homeX;
		casualtyRecovery->rallyZ=bestCost<1e30 ? best.second : casualtyRecovery->homeZ;
		casualtyRecovery->rallyMemberCount=recoveryUnits.size();
	}
	const AIFloat3 recoveryRally(casualtyRecovery->rallyX,0.f,casualtyRecovery->rallyZ);
	const float regroupRadius = casualtyRecovery->policy.regroupRadius;
	const bool compact=squad_recovery::ChainConnected(positions,regroupRadius);
	const bool enoughMembers =
		int(casualtyRecovery->members.size()) >= casualtyRecovery->target;
	const bool rebuilt = casualtyRecovery->RebuiltLongEnough(frame);
	const bool quiet = squad_recovery::QuietElapsed(
		casualtyRecovery->lastContactFrame, frame,
		casualtyRecovery->policy.quietSeconds);
	const bool resume = quiet || rebuilt || (compact && enoughMembers);
	if (resume
		&& static_cast<CMilitaryManager*>(manager)
			->ReleaseSquadCasualtyRecovery(this, quiet || rebuilt)) {
		// The transfer may have emptied and aborted this task.
		return true;
	}
	if (frame >= casualtyRecovery->nextDiagnosticFrame) {
		manager->GetCircuit()->LOG(
			"SEA_RECOVERY_WAIT: members=%i target=%i compact=%i quiet=%i outside=%i distance=%.0f",
			int(casualtyRecovery->members.size()), casualtyRecovery->target,
			int(compact), int(quiet), -1, 0.f);
		casualtyRecovery->nextDiagnosticFrame = frame + 30 * FRAMES_PER_SEC;
	}
	const int nextFrame = circuit->GetLastFrame();
	if (nextFrame < recoveryNextMoveFrame) return true;
	recoveryNextMoveFrame = nextFrame + casualtyRecovery->policy.moveSeconds * FRAMES_PER_SEC;
	++recoveryPatrolStep;

	// Recovery is exceptional rather than a per-frame path. At most eight
	// same-area candidates are checked per surviving unit per bounded interval;
	// no worker, allocation or target scan is added to the ordinary combat loop.
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	std::sort(recoveryUnits.begin(),recoveryUnits.end(),[](CCircuitUnit* a,CCircuitUnit* b) {
		return a->GetId()<b->GetId();
	});
	const int columns=std::max(1,std::min(navalFormationColumns>0 ? navalFormationColumns : 5,
		int(recoveryUnits.size())));
	for (int slot=0;slot<int(recoveryUnits.size());++slot) {
		CCircuitUnit* unit=recoveryUnits[slot];
		const float column=float(slot%columns)-float(std::min(columns,
			int(recoveryUnits.size())-slot/columns*columns)-1)*.5f;
		const float lane=navalFormationLaneSpacing>0.f ? navalFormationLaneSpacing : 72.f;
		const float row=navalFormationRowSpacing>0.f ? navalFormationRowSpacing : 96.f;
		AIFloat3 formation(recoveryRally.x+column*lane,recoveryRally.y,
			recoveryRally.z+float(slot/columns)*row);
		AIFloat3 best = terrainMgr->GetMovePosition(unit->GetArea(), formation);
		// GetMovePosition has already corrected a slot into this hull's reachable
		// move layer. Rechecking the static area snapshot here can strand a ship
		// when the fleet formation crosses a refreshed area boundary: no MOVE is
		// emitted even though the engine can route the corrected point.
		if (!geom::is_valid(best)) continue;
		// Recovery also gathers ships that do not yet have a travel action.
		if (ITravelAction* travelAct = unit->GetTravelAct(); travelAct != nullptr) {
			travelAct->StateWait();
		}
		TRY_UNIT(circuit, unit,
			unit->CmdSetTarget(nullptr);
			unit->Gather(best,
				nextFrame + casualtyRecovery->policy.moveSeconds * FRAMES_PER_SEC * 2);
			unit->CmdWantedSpeed(FormationMoveSpeed());
		)
	}
	return true;
}

const AIFloat3& ISquadTask::GetLeaderPos(int frame) const
{
	return (leader != nullptr) ? leader->GetPos(frame) : GetPosition();
}

void ISquadTask::FindLeader(decltype(units)::iterator itBegin, decltype(units)::iterator itEnd)
{
	if (leader == nullptr) {
		for (; itBegin != itEnd; ++itBegin) {
			CCircuitUnit* ass = *itBegin;
			lowestRange  = std::min(lowestRange,  ass->GetCircuitDef()->GetMaxRange());
			highestRange = std::max(highestRange, ass->GetCircuitDef()->GetMaxRange());
			lowestSpeed  = std::min(lowestSpeed,  ass->GetCircuitDef()->GetSpeed());
			highestSpeed = std::max(highestSpeed, ass->GetCircuitDef()->GetSpeed());
			if (!IsSupportFollower(ass->GetCircuitDef())) {
				leader = ass;
				++itBegin;
				break;
			}
		}
	}
	for (; itBegin != itEnd; ++itBegin) {
		CCircuitUnit* ass = *itBegin;
		lowestRange  = std::min(lowestRange,  ass->GetCircuitDef()->GetMaxRange());
		highestRange = std::max(highestRange, ass->GetCircuitDef()->GetMaxRange());
		lowestSpeed  = std::min(lowestSpeed,  ass->GetCircuitDef()->GetSpeed());
		highestSpeed = std::max(highestSpeed, ass->GetCircuitDef()->GetSpeed());
		if (IsSupportFollower(ass->GetCircuitDef()) || (ass->GetArea() == nullptr)) {
			continue;
		}
		if ((leader->GetArea() == nullptr) ||
			IsSupportFollower(leader->GetCircuitDef()) ||
			(ass->GetArea()->percentOfMap < leader->GetArea()->percentOfMap))
		{
			leader = ass;
		}
	}
}

bool ISquadTask::IsMergeSafe() const
{
	if (leader == nullptr) return false;  // 2026-12-13: leaderless squad (fleet hand-off) never merges
	CCircuitAI* circuit = manager->GetCircuit();
	const AIFloat3& pos = leader->GetPos(circuit->GetLastFrame());
	return (circuit->GetInflMap()->GetInfluenceAt(pos) > -INFL_EPS);
}

ISquadTask* ISquadTask::CheckMergeTask()
{
	const ISquadTask* task = nullptr;

	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	const AIFloat3& pos = leader->GetPos(frame);
	SArea* area = leader->GetArea();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const float sqMaxDistCost = SQUARE(MAX_TRAVEL_SEC * lowestSpeed);
	float metric = std::numeric_limits<float>::max();

	CPathFinder* pathfinder = circuit->GetPathfinder();
	std::shared_ptr<CQueryLineMap> query = std::static_pointer_cast<CQueryLineMap>(
			pathfinder->CreateLineMapQuery(leader, circuit->GetThreatMap(), pos));

	const std::set<IFighterTask*>& tasks = static_cast<CMilitaryManager*>(manager)->GetTasks(fightType);
	for (const IFighterTask* candidate : tasks) {
		if (candidate == this) {
			continue;
		}
		const ISquadTask* candy = static_cast<const ISquadTask*>(candidate);
		// 2026-12-13: a leaderless squad (fleet hand-off, ForgetUnit) is no merge target: its
		// CanAssignTo reads its own leader (Glacial Gap headless crash in CAttackTask::CanAssignTo).
		if (candy->GetLeader() == nullptr) {
			continue;
		}
		const bool recoveryCandidate = candy->IsCasualtyRecoveryActive();
		if (!CanMergeCasualtyRecovery(*candy)
			|| !candidate->CanAssignTo(leader)
			|| (!recoveryCandidate && candidate->GetAttackPower() < attackPower)) {
			continue;
		}

		const AIFloat3& tp = candy->GetLeaderPos(frame);
		const AIFloat3& taskPos = geom::is_valid(tp) ? tp : pos;

		if (!terrainMgr->CanMoveToPos(area, taskPos)) {  // ensure that path always exists
			continue;
		}

		if (!query->IsSafeLine(pos, taskPos)) {  // ensure safe passage
			continue;
		}

		// Check time-distance to target
		float sqDistCost = pos.SqDistance2D(taskPos);
		if ((sqDistCost < metric) && (sqDistCost < sqMaxDistCost)) {
			task = candy;
			metric = sqDistCost;
		}
	}

	return const_cast<ISquadTask*>(task);
}

ISquadTask* ISquadTask::GetMergeTask()
{
	if (updCount % 32 == 1) {
		// Hellas 2026-12-13: a leader that is no longer one of this squad's
		// units is a stale pointer (the unit may already be freed). Re-pick
		// before anything reads its position.
		if ((leader != nullptr) && (units.find(leader) == units.end())) {
			manager->GetCircuit()->LOG("[INVARIANT] SQUAD: %p leader is not a member; %u members left",
					(void*)this, unsigned(units.size()));
			leader = nullptr;
			lowestRange = lowestSpeed = std::numeric_limits<float>::max();
			highestRange = highestSpeed = .0f;
			FindLeader(units.begin(), units.end());
		}
		if (leader == nullptr) {
			return nullptr;
		}
		return IsMergeSafe() ? CheckMergeTask() : nullptr;
	}
	return nullptr;
}

void ISquadTask::ReleaseStragglers(const std::vector<CCircuitUnit*>& stragglers, const char* why)
{
	// Owner 2026-11-18: a live unit is never Garbage'd from a squad (that ran
	// UnitDestroyed + UnregisterTeamUnit, so the AI never ordered it again).
	// It leaves the squad and its manager gives it a new task.
	CCircuitAI* circuit = manager->GetCircuit();
	for (CCircuitUnit* unit : stragglers) {
		if (IsDead() || (units.find(unit) == units.end()) || !circuit->IsOwnedUnit(unit)) {
			continue;
		}
		const AIFloat3& pos = unit->GetPos(circuit->GetLastFrame());
		circuit->LOG("[INVARIANT] SQUAD: %p would have dropped live %s(%i) at (%.0f, %.0f) (%s); it gets a new task",
				(void*)this, unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), pos.x, pos.z, why);
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
			unit->CmdSetMoveState(CCircuitDef::MoveType::ROAM);
		)
		// Leave this squad first: AssignTask(unit) alone only takes the unit off
		// the idle list, so it stayed in this squad's units while its new task
		// owned (and later deleted) its travel action -> ActivePath crash.
		manager->AssignTask(unit, manager->GetIdleTask());
		if (circuit->IsOwnedUnit(unit) && (unit->GetTask() == manager->GetIdleTask())) {
			manager->AssignTask(unit);
		}
	}
}

bool ISquadTask::IsMustRegroup()
{
	// SEA packet policy already owns the rally, cohesion and incoming-fire
	// retreat through SNavalCombat. Generic regroup would replace that rally
	// with a member's old position and later drop live hulls at its timeout.
	// Formations and script-owned naval tasks retain their normal move path.
	if (naval_formation::ScriptOwnsCohesion(navalFormationColumns,
			geom::is_valid(navalCombat.home), navalCombat.localRadius)) {
		state = State::ROAM;
		return false;
	}
	if ((State::ENGAGE == state) || (updCount % 16 != 15)) {
		return false;
	}

	if (!IsMergeSafe()) {  // (circuit->GetInflMap()->GetEnemyInflAt(leader->GetPos(frame)) > INFL_EPS) ?
		state = State::ROAM;
		return false;
	}

	static std::vector<CCircuitUnit*> validUnits;  // NOTE: micro-opt
//	validUnits.reserve(units.size());
	CCircuitAI* circuit = manager->GetCircuit();
	CThreatMap* threatMap = circuit->GetThreatMap();
	threatMap->SetThreatType(leader);
	const int frame = circuit->GetLastFrame();
	const AIFloat3& leadPos = leader->GetPos(frame);
	CCircuitUnit* bestPlace = leader;
	float minSqDist = std::numeric_limits<float>::max();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();;
	for (CCircuitUnit* unit : units) {
		const AIFloat3& unitPos = unit->GetPos(frame);
		if (!unit->GetCircuitDef()->IsPlane() &&
			terrainMgr->CanMoveToPos(unit->GetArea(), unitPos))
		{
			validUnits.push_back(unit);
			if ((State::REGROUP == state) || (threatMap->GetThreatAt(leadPos) >= THREAT_MIN)) {
				continue;
			}
			const float sqDist = unitPos.SqDistance2D(leadPos);
			if (minSqDist > sqDist) {
				minSqDist = sqDist;
				bestPlace = unit;
			}
		}
	}
	if (validUnits.empty()) {
		state = State::ROAM;
		return false;
	}

	if (State::REGROUP != state) {
		groupPos = bestPlace->GetLastPos();
		groupFrame = frame;
	} else if (frame >= groupFrame + FRAMES_PER_SEC * 60) {
		// eliminate buggy units: owner 2026-11-18, never forget a live unit
		// (Garbage unregistered it and it stood until killed); it gets a new task
		std::vector<CCircuitUnit*> dropped;
		const float sqMaxDist = SQUARE(std::max<float>(SQUARE_SIZE * 8 * validUnits.size(), highestRange));
		for (CCircuitUnit* unit : units) {
			if (unit->GetCircuitDef()->IsPlane()) {
				continue;
			}
			const AIFloat3& pos = unit->GetLastPos();
			const float sqDist = groupPos.SqDistance2D(pos);
			if ((sqDist > sqMaxDist) &&
				((unit->GetTaskFrame() < groupFrame) || !terrainMgr->CanMoveToPos(unit->GetArea(), pos)))
			{
				dropped.push_back(unit);
			}
		}

		validUnits.clear();
		state = State::ROAM;
		ReleaseStragglers(dropped, "regroup timeout");
		return false;
	}

	if (threatMap->GetThreatAt(groupPos) >= THREAT_MIN) {
		validUnits.clear();
		state = State::ROAM;
		return false;
	}

	bool wasRegroup = (State::REGROUP == state);
	state = State::ROAM;

	const float sqMaxDist = SQUARE(std::max<float>(SQUARE_SIZE * 8 * validUnits.size(), highestRange));
	int spread = 0;
	for (CCircuitUnit* unit : validUnits) {
		const float sqDist = groupPos.SqDistance2D(unit->GetLastPos());
		if (sqDist > sqMaxDist) {
			state = State::REGROUP;
			++spread;
		}
	}
	// Owner 2026-11-18 (Thors idled until nuked; "change it when we get past 3
	// Thors"): a squad with more than quota.t3_no_regroup (default 3) T3 ground
	// members never regroups.
	// REGROUP sent every member to the centre of the squad (Gather) and held it
	// there while one member was stuck, so none went to the front. Each member
	// keeps the squad's normal path to the front at the normal order cadence
	// instead, and the engine's pathfinding gets them round. Smaller T3 squads
	// regroup as before.
	int heavies = 0;
	for (CCircuitUnit* unit : validUnits) {
		if (unit->GetCircuitDef()->GetTechLevel() >= 3.f) {
			++heavies;
		}
	}
	if ((State::REGROUP == state) && (heavies > circuit->GetMilitaryManager()->GetT3NoRegroup())) {
		if (frame >= noRegroupLogFrame + FRAMES_PER_SEC * 30) {
			noRegroupLogFrame = frame;
			circuit->LOG("SQUAD: T3 squad %p leader=%s(%i) heavies=%i skips regroup: %i/%u members beyond %.0f of (%.0f, %.0f), leader at (%.0f, %.0f)",
					(void*)this, leader->GetCircuitDef()->GetDef()->GetName(), leader->GetId(), heavies, spread, unsigned(validUnits.size()),
					std::sqrt(sqMaxDist), groupPos.x, groupPos.z, leadPos.x, leadPos.z);
		}
		state = State::ROAM;
		validUnits.clear();
		return false;
	}

	if (!wasRegroup && (State::REGROUP == state)) {
		if (geom::is_equal_pos(prevGroupPos, groupPos)) {
			std::vector<CCircuitUnit*> stuckLeader = {leader};
			prevGroupPos = groupPos;
			validUnits.clear();
			state = State::ROAM;
			ReleaseStragglers(stuckLeader, "regroup repeats at the same point");
			return false;
		}
		prevGroupPos = groupPos;
	}

	validUnits.clear();
	return State::REGROUP == state;
}

void ISquadTask::ActivePath(float speed)
{
	// A merged or externally controlled assignee can have cleared its action
	// list while this path query was in flight. Never hand a completed path to
	// a different owner or to a unit without a live travel action.
	const auto setPath = [this, speed](CCircuitUnit* unit,
			const std::shared_ptr<CPathInfo>& path) {
		if ((unit == nullptr) || (unit->GetTask() != this)) {
			return;
		}
		ITravelAction* travelAct = unit->GetTravelAct();
		if (travelAct != nullptr) {
			travelAct->SetPath(path, speed);
		}
	};
	if (navalFormationColumns<=0 || pPath->posPath.size()<2 || units.size()<=1) {
		for (CCircuitUnit* unit : units) setPath(unit, pPath);
		return;
	}
	std::vector<CCircuitUnit*> ordered(units.begin(),units.end());
	std::sort(ordered.begin(),ordered.end(),[this](CCircuitUnit* a,CCircuitUnit* b) {
		if (a==leader) return b!=leader;
		if (b==leader) return false;
		return a->GetId()<b->GetId();
	});
	const int columns=naval_formation::Columns(int(ordered.size()),navalFormationColumns);
	CTerrainManager* terrainMgr=manager->GetCircuit()->GetTerrainManager();
	for (int slot=0;slot<int(ordered.size());++slot) {
		CCircuitUnit* unit=ordered[slot];
		if (unit == nullptr) continue;
		const naval_formation::SSlot formation=naval_formation::Slot(
			slot,int(ordered.size()),columns,
			navalFormationLaneSpacing,navalFormationRowSpacing);
		std::shared_ptr<CPathInfo> formed=std::make_shared<CPathInfo>(pPath->isEndPos);
		formed->path=pPath->path;
		formed->start=pPath->start;
		formed->posPath.reserve(pPath->posPath.size());
		AIFloat3 previousValid=unit->GetLastPos();
		bool valid=true;
		for (size_t point=0;point<pPath->posPath.size();++point) {
			const AIFloat3& original=pPath->posPath[point];
			const AIFloat3& previous=pPath->posPath[point>0 ? point-1 : 0];
			const AIFloat3& next=pPath->posPath[point+1<pPath->posPath.size() ? point+1 : point];
			AIFloat3 direction=next-previous;
			const float length=std::sqrt(direction.SqLength2D());
			if (length<1.f) direction=AIFloat3(1.f,0.f,0.f);
			else direction=AIFloat3(direction.x/length,0.f,direction.z/length);
			AIFloat3 candidate(original.x-direction.z*formation.across-direction.x*formation.behind,
				original.y, original.z+direction.x*formation.across-direction.z*formation.behind);
			CTerrainManager::CorrectPosition(candidate);
			if (!terrainMgr->CanMoveToPos(unit->GetArea(),candidate)
				|| !terrainMgr->IsDirectPassable(unit->GetArea(),previousValid,candidate)) {
				valid=false;
				break;
			}
			formed->posPath.push_back(candidate);
			previousValid=candidate;
		}
		setPath(unit, valid ? formed : pPath);
	}
}

NSMicroPather::HitFunc ISquadTask::GetHitTest() const
{
	CTerrainManager* terrainMgr = manager->GetCircuit()->GetTerrainManager();
	const std::vector<SSector>& sectors = terrainMgr->GetAreaData()->sector;
	const int sectorXSize = terrainMgr->GetSectorXSize();
	const int convert = terrainMgr->GetConvertStoP();
	const float aimLift = leader->GetCircuitDef()->GetHeight() * 0.5f;  // TODO: Use aim-pos of attacker and enemy
	const float maxHeight = leader->GetCircuitDef()->GetMaxRange() * 0.4f;
	return [&sectors, sectorXSize, aimLift, maxHeight, convert](int2 start, int2 end) {  // losTest
		const float startHeight = sectors[start.y * sectorXSize + start.x].maxElevation + aimLift;
		const float diffHeight = sectors[end.y * sectorXSize + end.x].maxElevation + SQUARE_SIZE - startHeight;
		// check vertical angle
		const float absDiffHeight = std::fabs(diffHeight);
		if (absDiffHeight > maxHeight) {
			const float dirX = (end.x - start.x) * convert;
			const float dirY = (end.y - start.y) * convert;
			const float len = std::sqrt(SQUARE(dirX) + SQUARE(dirY) + SQUARE(absDiffHeight));
			if (absDiffHeight > SQRT_3_2 * len) {  // cos(a) > sqrt(3)/2; a < 30 deg
				return false;
			}
		}
		// All octant line draw
		const int dx =  abs(end.x - start.x), sx = start.x < end.x ? 1 : -1;
		const int dy = -abs(end.y - start.y), sy = start.y < end.y ? 1 : -1;
		int err = dx + dy;  // error value e_xy
		for (int x = start.x, y = start.y;;) {
			const int e2 = 2 * err;
			if (e2 >= dy) {  // e_xy + e_x > 0
				if (x == end.x) break;
				err += dy; x += sx;
			}
			if (e2 <= dx) {  // e_xy + e_y < 0
				if (y == end.y) break;
				err += dx; y += sy;
			}

			const float t = std::fabs((dx > -dy) ? float(x - start.x) / dx : float(y - start.y) / dy);
			if (sectors[y * sectorXSize + x].maxElevation > diffHeight * t + startHeight) {
				return false;
			}
		}
		return true;
	};
}

bool ISquadTask::NavalPackWave(const int frame, const std::vector<SPackHull>& hulls, CEnemyInfo* threat)
{
	// Owner 2026-12-17: "use the artillery routine where multiple rocket artillery get a single attack
	// command at a static". ArtySnipeStep stage 2 for ships: the outranged hulls gather at a ring
	// packHoldBand outside the static's reach (+ margin); the wave goes when packShips stand there and
	// none is sailing in (or one at the ring was hit, or packWaitSeconds passed): every hull at the ring
	// gets one attack command in this frame. A hull reaching the ring later joins once packJoinEngaged
	// fired hulls fight in reach. After packAttackSeconds the order is renewed while packShips fired
	// hulls live, else the pack falls back to the ring. O(hulls) per call plus one O(enemy infos)
	// keep-out pass per gathering hull whose MOVE is renewed (at most every 8 s, NavalPackGather).
	CCircuitAI* circuit = manager->GetCircuit();
	if ((threat == nullptr) || hulls.empty()) return false;
	const naval_static::SPolicy& p = circuit->GetMilitaryManager()->GetNavalStaticPolicy();
	if (navalWave.threat != threat->GetId()) {
		navalWave = SNavalWave();
		navalWave.threat = threat->GetId();
	}
	SNavalWave& w = navalWave;
	auto member = [&hulls](int id) {
		for (const SPackHull& h : hulls) if (h.unit->GetId() == id) return true;
		return false;
	};
	for (auto it = w.fired.begin(); it != w.fired.end();) it = member(*it) ? std::next(it) : w.fired.erase(it);
	for (auto it = w.lastHp.begin(); it != w.lastHp.end();) it = member(it->first) ? std::next(it) : w.lastHp.erase(it);

	const AIFloat3& tpos = threat->GetPos();
	const CCircuitDef* tdef = threat->GetCircuitDef();
	const char* tname = (tdef != nullptr) ? tdef->GetDef()->GetName() : "?";
	const int attackTimeout = frame + FRAMES_PER_SEC * p.packAttackSeconds;
	enum class Spot { FIRED, RING, SAILING, OUTER };   // not FAR: a Windows macro
	static std::vector<Spot> spots;   // main thread only; reused
	spots.assign(hulls.size(), Spot::OUTER);
	int atRing = 0, sailing = 0, farther = 0, engaged = 0, firedLive = 0;
	bool ringHit = false;
	for (std::size_t i = 0; i < hulls.size(); ++i) {
		CCircuitUnit* u = hulls[i].unit;
		const int id = u->GetId();
		const float d = std::sqrt(u->GetPos(frame).SqDistance2D(tpos));
		const float edge = hulls[i].reach + p.keepOutMargin;
		const float ring = edge + p.packHoldBand;
		const float hp = u->GetHealthPercent();
		auto hpIt = w.lastHp.find(id);
		const bool lost = (hpIt != w.lastHp.end()) && (hp < hpIt->second - 0.001f);
		w.lastHp[id] = hp;
		if (w.fired.count(id) > 0) {
			spots[i] = Spot::FIRED;
			++firedLive;
			if (d <= hulls[i].own + 100.f) ++engaged;
		} else if ((d <= ring + 64.f) && (d >= edge)) {
			spots[i] = Spot::RING;
			++atRing;
			ringHit = ringHit || lost;
		} else if (d <= ring + p.packWaveBand) {
			spots[i] = Spot::SAILING;
			++sailing;
		} else {
			++farther;
		}
	}
	auto owned = [this](CCircuitUnit* u) {
		return (u->GetTask() == this) && (u->GetTravelAct() != nullptr) && (u->Blocker() == nullptr);
	};
	auto attack = [&](CCircuitUnit* u) {
		u->GetTravelAct()->StateWait();
		u->NavalPackAttack(threat, attackTimeout);
		w.fired.insert(u->GetId());
	};
	if (w.released < 0) {
		if (atRing == 0) {
			w.firstHold = -1;
			w.hit = false;
		} else if (w.firstHold < 0) {
			w.firstHold = frame;
		}
		w.hit = w.hit || ringHit;
		const naval_static::WaveGo go = naval_static::PackWaveRelease(atRing, sailing, w.hit,
			(w.firstHold >= 0) ? (frame - w.firstHold) : 0, FRAMES_PER_SEC * p.packWaitSeconds, p);
		if (go != naval_static::WaveGo::HOLD) {
			circuit->LOG("[SEA][StaticRule] pack wave on static=%i(%s): %i at the ring, %i sailing in, %i farther%s task=%i",
				threat->GetId(), tname, atRing, sailing, farther,
				(go == naval_static::WaveGo::HIT) ? " (one was hit)" : (go == naval_static::WaveGo::WAITED) ? " (wave wait)" : "",
				GetSeaDebugId());
			for (std::size_t i = 0; i < hulls.size(); ++i) {
				if ((spots[i] == Spot::RING) && owned(hulls[i].unit)) {
					attack(hulls[i].unit);
					spots[i] = Spot::FIRED;
				}
			}
			w.released = frame;
		}
	} else {
		if (frame - w.released > FRAMES_PER_SEC * p.packAttackSeconds) {
			if (naval_static::PackAllowed(firedLive, p)) {
				circuit->LOG("[SEA][StaticRule] pack wave keeps attacking static=%i(%s): %i fired, %i in reach task=%i",
					threat->GetId(), tname, firedLive, engaged, GetSeaDebugId());
				for (std::size_t i = 0; i < hulls.size(); ++i) {
					if ((spots[i] == Spot::FIRED) && owned(hulls[i].unit)) attack(hulls[i].unit);
				}
				w.released = frame;
			} else {
				circuit->LOG("[SEA][StaticRule] pack wave down to %i on static=%i(%s), falls back to the ring task=%i",
					firedLive, threat->GetId(), tname, GetSeaDebugId());
				w.fired.clear();
				w.released = -1;
				w.firstHold = -1;
				w.hit = false;
				for (Spot& s : spots) if (s == Spot::FIRED) s = Spot::SAILING;
			}
		}
		// The artillery's "joins the fight under way": a hull at the ring joins a fighting wave.
		if ((w.released >= 0) && (p.packJoinEngaged > 0) && (engaged >= p.packJoinEngaged)) {
			for (std::size_t i = 0; i < hulls.size(); ++i) {
				if ((spots[i] != Spot::RING) || !owned(hulls[i].unit)) continue;
				circuit->LOG("[SEA][StaticRule] hull=%i joins the pack wave on static=%i(%s): %i fighting",
					hulls[i].unit->GetId(), threat->GetId(), tname, engaged);
				attack(hulls[i].unit);
				spots[i] = Spot::FIRED;
			}
		}
	}
	// Everyone not fired sails to (or holds at) its ring, outside every static's reach.
	for (std::size_t i = 0; i < hulls.size(); ++i) {
		if ((spots[i] == Spot::FIRED) || !owned(hulls[i].unit)) continue;
		hulls[i].unit->GetTravelAct()->StateWait();
		hulls[i].unit->NavalPackGather(threat, hulls[i].reach + p.keepOutMargin + p.packHoldBand - 25.f,
			frame + FRAMES_PER_SEC * 10);
	}
	return true;
}

void ISquadTask::Attack(const int frame)
{
	Attack(frame, GetTarget()->GetUnit()->IsCloaked());
}

void ISquadTask::Attack(const int frame, const bool isGround)
{
	const auto ownedTravel = [this](CCircuitUnit* unit) -> ITravelAction* {
		if ((unit == nullptr) || (unit->GetTask() != this)) {
			return nullptr;
		}
		return unit->GetTravelAct();
	};

	// Standoff-capable naval squads never queue ATTACK. Each hull advances on
	// MOVE and acquires the highest-metal eligible unit in its own range via
	// BAR SET_TARGET, retaining that target while it remains shootable.
	CCircuitDef* leaderDef = leader->GetCircuitDef();
	if (leaderDef->GetStandoff() > 0.f
			&& (leaderDef->IsFloater() || leaderDef->IsSurfer())) {
		if (navalTransit) {
			// Opening light assault keeps its enemy-base MOVE active while
			// fire-at-will handles ships crossed on the route. Persistent
			// target intent would replace that MOVE with a standoff orbit.
			for (CCircuitUnit* unit : units) {
				if (unit == nullptr || unit->IsDead() || unit->Blocker() != nullptr)
					continue;
				unit->CmdSetFireState(CCircuitDef::FireType::OPEN);
				unit->CmdSetTarget(nullptr);
			}
			if (ContinueNavalTransit()) return;
		}
		// Defensive standoff is firing permission, not permission to replace
		// the rally queue with a 90%-range orbit. Existing rally movement
		// keeps running while SET_TARGET lets every hull fire from it.
		if (!leader->SurfaceMicro() && HoldsNavalDefence() && navalCombat.defend
				&& geom::is_valid(navalCombat.home)) {
			CEnemyInfo* target = GetTarget();
			for (CCircuitUnit* unit : units) {
				if (unit == nullptr || unit->IsDead() || unit->Blocker() != nullptr)
					continue;
				unit->CmdSetFireState(CCircuitDef::FireType::OPEN);
				unit->CmdSetTarget(target);
			}
			return;
		}
		const bool capture = CapturesSeaDecision();
		if (capture) {
			seaDecision.microCandidates.clear();
			seaDecision.microFrame = frame;
		}
		const int timeout = frame + FRAMES_PER_SEC * 10;
		// Owner 2026-12-16 (Deeploria AI 11 Argonauts vs Urchins): hulls a static outranges may attack it
		// only together, at least packShips of them that can hit it. Owner 2026-12-17: a hull counts when
		// it is within its true reach + engageBand of the static, and such a static is taken ahead of
		// a task target farther from the leader (the current wave's static first, then the task
		// target, then the nearest). Cost: one O(enemy infos) pass, and O(members) per static within
		// 2500 elmos of the leader; GhostReach2D is cached per def; buffers reused.
		int packStatic = -1;
		CEnemyInfo* packThreat = nullptr;
		CCircuitAI* circuit = manager->GetCircuit();
		const naval_static::SPolicy& staticPolicy = circuit->GetMilitaryManager()->GetNavalStaticPolicy();
		static std::vector<SPackHull> packHulls;   // main thread only; reused, no allocation once grown
		static std::vector<SPackHull> packTry;
		packHulls.clear();
		if (staticPolicy.enabled) {
			const AIFloat3 lead = leader->GetPos(frame);
			auto collect = [&](CEnemyInfo* e, std::vector<SPackHull>& out) {
				out.clear();
				for (CCircuitUnit* unit : units) {
					if (!IsNavalStandoffDef(unit->GetCircuitDef())) continue;
					const AIFloat3 pos = unit->GetPos(frame);
					float own = 0.f, reach = 0.f;
					// false: no such static, or it cannot hit this hull (the hull is free)
					if (!NavalStaticReaches(circuit, unit->GetCircuitDef(), pos, e, staticPolicy.seaOnly, own, reach)) continue;
					if (!(own > 0.f) || naval_static::Outranges(own, reach, staticPolicy)) continue;
					if (pos.SqDistance2D(e->GetPos()) > SQUARE(own + staticPolicy.engageBand)) continue;
					out.push_back({unit, own, reach});
				}
				return naval_static::PackAllowed(int(out.size()), staticPolicy);
			};
			CEnemyInfo* task = GetTarget();
			const float taskSq = (task != nullptr) ? lead.SqDistance2D(task->GetPos()) : std::numeric_limits<float>::max();
			CEnemyInfo* sticky = (navalWave.threat >= 0) ? circuit->GetEnemyInfo(navalWave.threat) : nullptr;
			if ((sticky != nullptr) && collect(sticky, packTry)) {
				packThreat = sticky;
				packHulls.swap(packTry);
			} else if ((task != nullptr) && collect(task, packTry)) {
				packThreat = task;
				packHulls.swap(packTry);
			} else {
				float bestSq = std::min(taskSq, SQUARE(2500.f));
				for (const auto& kv : circuit->GetEnemyInfos()) {
					CEnemyInfo* e = kv.second;
					if ((e == task) || (e == sticky)) continue;
					const CCircuitDef* edef = e->GetCircuitDef();
					if ((edef == nullptr) || edef->IsMobile()) continue;
					const float sq = lead.SqDistance2D(e->GetPos());
					if (sq > bestSq) continue;
					if (!collect(e, packTry)) continue;
					packThreat = e;
					bestSq = sq;
					packHulls.swap(packTry);
				}
			}
			if (packThreat != nullptr) packStatic = packThreat->GetId();
			if (packStatic != navalPackStatic) {
				if (packStatic >= 0) circuit->LOG("[SEA][StaticRule] pack attack static=%i ships=%i outranged=%i%s task=%i",
					packStatic, int(units.size()), int(packHulls.size()),
					(packThreat == task) ? "" : " (ahead of the task target)", GetSeaDebugId());
				navalPackStatic = packStatic;
			}
		}
		// Owner 2026-12-17: the pack attacks like rocket artillery on a heavy (NavalPackWave); its hulls
		// are left out of the per-hull stand-off below, which keeps every other hull out of the reach.
		const bool waveOwns = (packStatic >= 0) && NavalPackWave(frame, packHulls, packThreat);
		if ((packStatic < 0) && (navalWave.threat >= 0)) navalWave = SNavalWave();
		auto inWave = [&](const CCircuitUnit* unit) {
			if (!waveOwns) return false;
			for (const SPackHull& h : packHulls) if (h.unit == unit) return true;
			return false;
		};
		std::vector<CCircuitUnit*> ordered(units.begin(),units.end());
		std::sort(ordered.begin(),ordered.end(),[this](CCircuitUnit* a,CCircuitUnit* b) {
			if (a==leader) return b!=leader;
			if (b==leader) return false;
			return a->GetId()<b->GetId();
		});
		const int columns=naval_formation::Columns(
			int(ordered.size()),std::max(1,navalFormationColumns));
		const int rows=(int(ordered.size())-1)/columns+1;
		const float rowCentre=float(rows-1)*.5f*navalFormationRowSpacing;
		const AIFloat3 formationAnchor=leader->GetPos(frame);
		for (int slot=0;slot<int(ordered.size());++slot) {
			CCircuitUnit* unit=ordered[slot];
			if (inWave(unit)) continue;
			ITravelAction* travelAct = ownedTravel(unit);
			if (travelAct == nullptr) continue;
			if (unit->Blocker() != nullptr) {
				if (capture) {
					seaDecision.microCandidates.emplace_back();
					SSeaCandidate& row = seaDecision.microCandidates.back();
					row.ownHull = unit->GetId(); row.phase = "hull outcome";
					row.x = -1.f; row.z = -1.f;
					row.reason = "blocked by action owner; standoff not evaluated";
				}
				continue;
			}
			travelAct->StateWait();
			const naval_formation::SSlot formation=naval_formation::Slot(
				slot,int(ordered.size()),columns,
				navalFormationLaneSpacing,navalFormationRowSpacing);
			unit->DriveNavalStandoff(GetTarget(), timeout, capture ? &seaDecision : nullptr,
				navalFormationColumns>0 ? &formationAnchor : nullptr,
				formation.across,formation.behind-rowCentre,navalFormationLegLength,-1);
			unit->CmdWantedSpeed(FormationMoveSpeed());
		}
		return;
	}
	const AIFloat3& tPos = GetTarget()->GetPos();
	const bool isRepeatAttack = (frame >= attackFrame + FRAMES_PER_SEC * 3);
	attackFrame = isRepeatAttack ? frame : attackFrame;

	auto it = rangeUnits.begin()->second.begin();
	std::advance(it, rangeUnits.begin()->second.size() / 2);  // TODO: Optimize
	AIFloat3 dir = (*it)->GetPos(frame) - tPos;

	if (leader->GetCircuitDef()->IsPlane() || (std::fabs(dir.y) > leader->GetCircuitDef()->GetMaxRange() * 0.5f)) {
		if (isRepeatAttack) {
			for (CCircuitUnit* unit : units) {
				ITravelAction* travelAct = ownedTravel(unit);
				if (travelAct == nullptr) continue;
				if (unit->Blocker() != nullptr) {
					continue;  // Do not interrupt current action
				}
				travelAct->StateWait();

				unit->Attack(GetTarget(), isGround, frame + FRAMES_PER_SEC * 60);
			}
		}
		return;
	}

	const int targetTile = manager->GetCircuit()->GetInflMap()->Pos2Index(tPos);
	const float alpha = std::atan2(dir.z, dir.x);
	CCircuitDef* edef = GetTarget()->GetCircuitDef();
	const bool isStatic = (edef != nullptr) && !edef->IsMobile();
	// incorrect, it should check aoe in vicinity
	const float aoe = (edef != nullptr) ? edef->GetAoe() : SQUARE_SIZE;

	int row = 0;
	for (const auto& kv : rangeUnits) {
		CCircuitDef* rowDef = (*kv.second.begin())->GetCircuitDef();
		const float range = kv.first * RANGE_MOD;
		// NOTE: 1st unit in 1st row will scout, ignoring GetTarget()->IsInRadarOrLOS()
		//       as unit may wobble back and forth without firing if turret turn is slow.
		float range0 = range;
		if ((row++ == 0) && (isStatic || !GetTarget()->IsInRadarOrLOS())) {
			range0 = std::min(kv.first, rowDef->GetLosRadius()) * RANGE_MOD;
		}
		const float maxDelta = (M_PI * 0.9f) / kv.second.size();
		// NOTE: float delta = asinf(cdef->GetRadius() / range);
		//       but sin of a small angle is similar to that angle, omit asinf() call
		float delta = (3.0f * (rowDef->GetRadius() + aoe)) / (range + DIV0_SLACK);
		if (delta > maxDelta) {
			delta = maxDelta;
		}

		float beta = -delta * (kv.second.size() / 2);
		const float end1 = alpha + beta;
		const float end2 = alpha - beta;
		AIFloat3 newPos1(tPos.x + range * cosf(end1), tPos.y, tPos.z + range * sinf(end1));
		AIFloat3 newPos2(tPos.x + range * cosf(end2), tPos.y, tPos.z + range * sinf(end2));
		const AIFloat3 testPos = (*kv.second.begin())->GetPos(frame);
		if (testPos.SqDistance2D(newPos1) > testPos.SqDistance2D(newPos2)) {
			delta = -delta;
			beta = -beta;
		}

		int iterNum = 0;
		for (CCircuitUnit* unit : kv.second) {
			ITravelAction* travelAct = ownedTravel(unit);
			if (travelAct == nullptr) continue;
			if (unit->Blocker() != nullptr) {
				continue;  // Do not interrupt current action
			}
			travelAct->StateWait();

			if (isRepeatAttack
				|| (unit->GetTarget() != GetTarget())
				|| (unit->GetTargetTile() != targetTile))
			{
				const float angle = alpha + beta;
				const float r = (iterNum == 0) ? range0 : range;
				AIFloat3 newPos(tPos.x + r * cosf(angle), tPos.y, tPos.z + r * sinf(angle));
				CTerrainManager::CorrectPosition(newPos);
				unit->Attack(newPos, GetTarget(), targetTile, isGround, isStatic, frame + FRAMES_PER_SEC * 60);
			}

			beta += delta;
			++iterNum;
		}
	}
}

#ifdef DEBUG_VIS
void ISquadTask::Log()
{
	IFighterTask::Log();

	CCircuitAI* circuit = manager->GetCircuit();
	circuit->LOG("pPath: %p | size: %i | TravelAct: %i", pPath.get(), pPath ? pPath->posPath.size() : 0,
			(leader != nullptr && leader->GetTravelAct() != nullptr) ? int(leader->GetTravelAct()->GetState()) : -1);
	if (leader != nullptr) {
		circuit->GetDrawer()->AddPoint(leader->GetPos(circuit->GetLastFrame()), leader->GetCircuitDef()->GetDef()->GetName());
	}
}
#endif

} // namespace circuit
