/*
 * RouteTask.cpp
 *
 * See RouteTask.h. Orders default to moves (CmdMoveTo) queued with SHIFT so the
 * engine walks the waypoints in order. Ordinary spam fires while travelling;
 * opt-in standoff units pause the route to hold weapon range during contact.
 * Specialist routes can finish with fight; patrol mode loops patrol points.
 */

#include "task/fighter/RouteTask.h"
#include "task/fighter/MissileTargetPolicy.h"
#include "module/MilitaryManager.h"
#include "terrain/BattleAnalysis.h"
#include "terrain/TerrainManager.h"
#include "terrain/RangedGeometry.h"
#include "unit/CircuitUnit.h"
#include "unit/RouteLimit.h"
#include "unit/enemy/EnemyUnit.h"
#include "CircuitAI.h"
#include "spring/SpringCallback.h"
#include "spring/CustomCommand.h"
#include "spring/SpringUnit.h"
#include "spring/SpringMap.h"
#include "task/RetreatTask.h"
#include "util/Utils.h"

#include "AISCommands.h"
#include "Sim/Units/CommandAI/Command.h"
#include "Log.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <limits>

namespace circuit {

using namespace springai;

CRouteTask::CRouteTask(ITaskModule* mgr)
		: IFighterTask(mgr, FightType::ROUTE, 1.f)
		, laneCount(1)
		, laneSpacing(0.f)
		, laneEndSpread(0.f)
		, laneDealt(0)
		, version(0)
		, dirty(false)
		, arriveRadius(SQUARE_SIZE * 32)
{
}

CRouteTask::~CRouteTask()
{
}

bool CRouteTask::CanAssignTo(CCircuitUnit* unit) const
{
	return true;  // script decides membership
}

void CRouteTask::AssignTo(CCircuitUnit* unit)
{
	IFighterTask::AssignTo(unit);
    hadAssignee = true;
	// Deal lanes from the centre outwards: 0, +1, -1, +2, -2 ... so a small
	// stream still straddles the line rather than drifting to one side.
	unsigned int slot;
    if (rowSpacing > 0.f && !freeFormationSlots.empty()) {
        slot = *freeFormationSlots.begin();
        freeFormationSlots.erase(freeFormationSlots.begin());
    } else {
        slot = laneDealt++;
    }
    // Reuse casualties' slots in O(log N), without shuffling survivors or
    // growing an arbitrarily deep formation after repeated reinforcements.
    if (rowSpacing > 0.f) formationSlots[unit] = slot;
	const unsigned int k = slot % std::max(1, laneCount);
	const int lane = (k == 0) ? 0 : (((k % 2) == 1) ? int((k + 1) / 2) : -int(k / 2));
	lanes[unit] = lane;
    rows[unit] = slot / std::max(1, laneCount);
}

void CRouteTask::RemoveAssignee(CCircuitUnit* unit)
{
    if (seaTarget >= 0) {
        // BAR accepts an ID-specific cancel, including pending out-of-range
        // targets. Do not cancel a player's replacement priority list.
        TRY_UNIT(manager->GetCircuit(), unit,
            unit->CancelTaskTarget(seaTarget);
        )
        unit->TrySetFireState(unit->GetCircuitDef()->GetFireState());
    }
	// The task belongs to a factory and outlives its units; script aborts it
	// when the factory is gone. Fighter tasks have no timeout, so an empty
	// route task simply idles in the update list.
	IFighterTask::RemoveAssignee(unit);
	ghostFire.erase(unit->GetId());
	sniping.erase(unit);
	held.erase(unit);
	lanes.erase(unit);
    rows.erase(unit);
    const auto slot = formationSlots.find(unit);
    if (slot != formationSlots.end()) {
        freeFormationSlots.insert(slot->second);
        formationSlots.erase(slot);
    }
	unitRoutes.erase(unit);
    unitArrival.erase(unit);
	issuing.erase(unit);
	lastIssue.erase(unit);
	retryUnits.erase(unit);
	engaging.erase(unit);
    issuedVersion.erase(unit);
    dispatches.erase(unit);
    movesLeft.erase(unit);
    windowEnd.erase(unit);
    echoPending.erase(unit);
    issueTrace.erase(unit);
    stalls.erase(unit);
    lastSkip.erase(unit);
    if (holdPosition) unit->TrySetMoveState(unit->GetCircuitDef()->GetMoveState());
    if (ManagedControl() && hadAssignee && units.empty()) manager->AbortTask(this);
}

void CRouteTask::SetLanes(int count, float spacing, float endSpread)
{
	laneCount = std::max(1, count);
	laneSpacing = std::max(0.f, spacing);
	laneEndSpread = std::min(1.f, std::max(0.f, endSpread));
}

void CRouteTask::SetRowSpacing(float spacing)
{
    rowSpacing = std::isfinite(spacing) ? std::clamp(spacing, 0.f, 512.f) : 0.f;
}

void CRouteTask::SetTraversal(bool preserve, float radius, bool fight)
{
	preserveWaypoints = preserve;
	arriveRadius = std::isfinite(radius) ? std::clamp(radius, 16.f, 512.f) : 48.f;
	fightAtEnd = fight;
}

// Owner 2026-12-07 (Glacial Gap cliff walkers): see RouteTask.h.
static constexpr float STALL_PROGRESS = SQUARE_SIZE * 6;  // 48 elmos closer resets the clock
static constexpr int STALL_SKIP_GAP = FRAMES_PER_SEC * 3;   // move-failed skips at most this often

void CRouteTask::SetStallSkip(float seconds)
{
	stallFrames = (std::isfinite(seconds) && seconds > 0.f) ? int(std::clamp(seconds, 3.f, 120.f) * FRAMES_PER_SEC) : 0;
	if (stallFrames == 0) { stalls.clear(); lastSkip.clear(); }
}

bool CRouteTask::IsBlockedPoint(const AIFloat3& p) const
{
	const auto it = blockedPoints.find({int(p.x) / 32, int(p.z) / 32});
	return (it != blockedPoints.end()) && (it->second >= 2);
}

bool CRouteTask::StallStep(CCircuitUnit* unit, int frame)
{
	if ((unit == nullptr) || (stallFrames <= 0) || !preserveWaypoints || patrol || ManagedControl()) return false;
	if ((unit->GetTask() != this) || unit->IsDead() || (issuing.count(unit) != 0) || (unitRoutes.count(unit) != 0)) return false;
	CCircuitAI* circuit = manager->GetCircuit();
	if ((circuit == nullptr) || (circuit->GetUnitAPI() == nullptr)) return false;
	float hx = 0.f, hz = 0.f;
	if (!circuit->GetUnitAPI()->HeadMove(unit->GetId(), hx, hz)) { stalls.erase(unit); return false; }
	const AIFloat3& pos = unit->GetPos(frame);
	const float d = std::sqrt(SQUARE(pos.x - hx) + SQUARE(pos.z - hz));
	auto& s = stalls[unit];
	if ((s.since < 0) || (SQUARE(s.x - hx) + SQUARE(s.z - hz) > SQUARE(SQUARE_SIZE * 2))) {
		s.x = hx; s.z = hz; s.best = d; s.since = frame;  // a new head order: new clock
		return false;
	}
	if (d < s.best - STALL_PROGRESS) { s.best = d; s.since = frame; return false; }
	if (frame - s.since < stallFrames) return false;
	return SkipHead(unit, frame, "no progress");
}

bool CRouteTask::SkipHead(CCircuitUnit* unit, int frame, const char* why)
{
	if ((unit == nullptr) || (why == nullptr) || route.size() < 2 || (unitRoutes.count(unit) != 0)) return false;
	CCircuitAI* circuit = manager->GetCircuit();
	if ((circuit == nullptr) || (circuit->GetUnitAPI() == nullptr)) return false;
	// The head order's route index: the nearest lane point (GroundGoal may have moved it up to 160).
	unsigned int head = NearestAheadIndex(unit);
	float hx = 0.f, hz = 0.f;
	if (circuit->GetUnitAPI()->HeadMove(unit->GetId(), hx, hz)) {
		float bestSq = SQUARE(ROUTE_ECHO_TOLERANCE);
		for (unsigned int i = 0; i < route.size(); ++i) {
			const AIFloat3 p = LanePoint(unit, i);
			const float sq = SQUARE(p.x - hx) + SQUARE(p.z - hz);
			if (sq < bestSq) { bestSq = sq; head = i; }
		}
	}
	if (head + 1 >= route.size()) { stalls.erase(unit); return false; }  // the end: arrival/fight handles it
	const AIFloat3 blocked = LanePoint(unit, head);
	const int skips = ++blockedPoints[{int(route[head].x) / 32, int(route[head].z) / 32}];
	const AIFloat3& pos = unit->GetPos(frame);
	const auto st = stalls.find(unit);
	const float waited = (st != stalls.end() && st->second.since >= 0) ? float(frame - st->second.since) / FRAMES_PER_SEC : 0.f;
	unsigned int next = head + 1;
	while ((next + 1 < route.size()) && IsBlockedPoint(route[next])) ++next;  // known-blocked points too
	circuit->LOG("[RouteStall] %s(%i) %s %.0f s at (%.0f, %.0f): waypoint %u/%u (%.0f, %.0f) dist %.0f; sent on from %u (point skipped by %i unit(s))",
			unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), why, waited, pos.x, pos.z,
			head, unsigned(route.size()), blocked.x, blocked.z, std::sqrt(pos.SqDistance2D(blocked)), next, skips);
	stalls.erase(unit);
	lastSkip[unit] = frame;
	retryUnits.erase(unit);
	IssueRoute(unit, next);
	return true;
}

void CRouteTask::OnUnitMoveFailed(CCircuitUnit* unit)
{
	// Owner 2026-12-07: with SetStallSkip a failed move goes on from the next waypoint, not a
	// 1 s sideways move followed by the same waypoint again. At most once per 3 s per unit;
	// otherwise (and without SetStallSkip) the usual handling.
	if ((unit != nullptr) && (stallFrames > 0) && preserveWaypoints && !patrol && !ManagedControl()
		&& (held.count(unit) == 0) && (engaging.count(unit) == 0) && (sniping.count(unit) == 0)
		&& (unit->GetTask() == this) && !unit->IsDead())
	{
		CCircuitAI* circuit = manager->GetCircuit();
		const int frame = circuit->GetLastFrame();
		const auto last = lastSkip.find(unit);
		if ((last == lastSkip.end() || frame - last->second >= STALL_SKIP_GAP) && SkipHead(unit, frame, "move failed")) return;
	}
	IFighterTask::OnUnitMoveFailed(unit);
}

int CRouteTask::LaneOf(CCircuitUnit* unit) const
{
	auto it = lanes.find(unit);
	return (it == lanes.end()) ? 0 : it->second;
}

AIFloat3 CRouteTask::LanePoint(CCircuitUnit* unit, unsigned int idx) const
{
	const auto& route = RouteFor(unit);
	if (unitRoutes.count(unit)) return route[idx];
	const AIFloat3& p = route[idx];
	const int lane = LaneOf(unit);
	if (((lane == 0) && rowSpacing <= 0.f) || (laneSpacing <= 0.f) || (route.size() < 2)) {
		return p;
	}
	// Sideways is perpendicular to the leg arriving at this point (for the
	// first point, the leg leaving it), so the band follows the line's bends.
	const AIFloat3& a = route[(idx == 0) ? 0 : idx - 1];
	const AIFloat3& b = route[(idx == 0) ? 1 : idx];
	AIFloat3 dir(b.x - a.x, 0.f, b.z - a.z);
	const float len = std::sqrt(dir.x * dir.x + dir.z * dir.z);
	if (len < 1.f) {
		return p;
	}
	const float scale = (idx + 1 == route.size()) ? laneEndSpread : 1.f;
	const float off = laneSpacing * float(lane) * scale;
	const auto row = rows.find(unit);
    const float behind = row == rows.end() ? 0.f : rowSpacing * row->second;
    AIFloat3 out(p.x + (-dir.z / len) * off - dir.x / len * behind,
        p.y, p.z + (dir.x / len) * off - dir.z / len * behind);
	CTerrainManager::CorrectPosition(out);
	// Formation offsets can cross a coast even when the centre route is legal.
	// Both land spam and SEA collapse that member to the route instead of
	// issuing an unreachable cliff/coast order. This uses the existing movement
	// area lookup, not a new path query; aircraft have no restricted area.
	if (!manager->GetCircuit()->GetTerrainManager()->CanMoveToPos(unit->GetArea(), out)) return p;
	return out;
}

void CRouteTask::Start(CCircuitUnit* unit)
{
    if (holdPosition) unit->TrySetMoveState(CCircuitDef::MoveType::HOLD_POS);
	// A unit rejoining mid-field (adopted, re-tasked) carries on from where it
	// stands; a fresh unit at its factory is before the first leg, so index 0.
	IssueRoute(unit, (resumeAhead && !patrol) ? AheadIndex(unit) : 0);
    if (seaTarget >= 0) IssuePriorityTarget(unit, seaTarget, navalTarget, landTarget);
}

void CRouteTask::Update()
{
	const bool changed = dirty;
	dirty = false;
	// The route changed, which means the destination changed: send everything
	// already in the air straight at the new one. Re-running the new lane from
	// its nearest waypoint would walk units backwards to pick the lane up,
	// and a spam unit's value is pressure and vision forward, not formation.
	// Units produced after this still get the full lane from Start().
	for (CCircuitUnit* unit : units) {
		CCircuitAI* circuit = manager->GetCircuit();
		CCircuitDef* def = unit->GetCircuitDef();
		ObserveProgress(unit);  // spam lanes: which waypoint the live queue is on
		if (held.count(unit) != 0) continue;  // owner 2026-12-06: its squad holds it to fire (SetHeld)
        // A defensive formation deliberately replaces individual commander avoidance,
        // artillery snipe and range micro. Its own controller supplies all movement.
        if (squadGuns && !formationControl) {
            // Owner 2026-12-16: fire on what is in reach without moving; the squad places the gun.
            const int f = circuit->GetLastFrame();
            if (ArtyRadarDotStep(circuit, unit, f, unit->GetPos(f))
                || GhostFireStep(circuit, unit, unit->GetPos(f), f, ghostFire[unit->GetId()], ghostSupport,
                    ghostVolleys ? def->GetRangedPolicy().ghostVolleys : 0, true,
                    ghostVolleys ? def->GetRangedPolicy().ghostVolleysHeavy : 0)) {
                engaging.insert(unit);
                continue;
            }
            engaging.erase(unit);
        }
        if (formationControl || squadGuns) {
            if (!changed && IsAtEnd(unit)) { retryUnits.erase(unit); continue; }
            if (!changed && TopUp(unit)) continue;
            // Arrival leaves an empty queue deliberately. Only a displaced/
            // failed route requests recovery; reuse the normal route's bounded
            // idle retry rather than issuing the same MOVE every update.
            const bool retry=retryUnits.count(unit) && circuit->GetLastFrame()-lastIssue[unit]>=formationRetryFrames;
            if (changed || retry) { retryUnits.erase(unit); IssueRoute(unit,NearestAheadIndex(unit)); }
            continue;
        }
		// Owner 2026-11-03: the artillery snipe comes before range micro and
		// ghost fire; the route resumes (below) once it lets go.
		if (ArtySpamRetreatStep(circuit, unit, circuit->GetLastFrame())) {
			engaging.insert(unit);  // 2026-11-06: backing off from spam; route orders wait (ArtySnipeOwns)
			continue;
		}
		if (ArtySnipeStep(circuit, unit, circuit->GetLastFrame())) {
			sniping.insert(unit);
			engaging.insert(unit);
			continue;
		}
		sniping.erase(unit);
		CEnemyInfo* nearest = nullptr;
		float nearestSq = SQUARE(def->GetMaxRange() * 1.1f);
		// Owner 2026-11-04 16:58Z: a locked target is kept (not the nearest re-pick)
		// within range + margin; a locked structure farther out gets a step in,
		// never the route resume.
		float lockDist = 0.f;
		CEnemyInfo* locked = ArtyLockGet(circuit, unit, circuit->GetLastFrame(), lockDist);
		if ((locked != nullptr) && (lockDist > def->GetMaxRange(CCircuitDef::RangeType::LAND)
				+ circuit->GetMilitaryManager()->GetArtyCommInfo().lockMargin)) {
			if (ArtyLockDrive(circuit, unit, circuit->GetLastFrame(), locked, lockDist)) {
				engaging.insert(unit);
				continue;
			}
		}
		// Owner 2026-12-16 (Rock Jungle AI 11 Arquebus 2810): a flat-trajectory gun keeps range only on a
		// target some stand on its own ground can shoot with a clear straight ray (CBattleAnalysis::CanEverHit,
		// 98% of the true reach; cached, 3 fresh tests a frame, unknown counts as hittable). A locked target
		// it can never hit is let go.
		CBattleAnalysis* battle = circuit->GetBattle();
		const bool flatGun = (battle != nullptr) && battle->IsFlatShot(def);
		auto neverHits = [&](CEnemyInfo* e) {
			if (!flatGun || e == nullptr) return false;
			CCircuitDef* edef = e->GetCircuitDef();
			const float aim = (edef != nullptr) ? edef->GetHeight() * .5f : 16.f;
			return battle->CannotEverHit(def, unit->GetArea(), unit->GetPos(circuit->GetLastFrame()), e->GetPos(), aim);
		};
		if ((locked != nullptr) && neverHits(locked)) {
			circuit->LOG("RANGE: %s(%i) drops lock %i: no clear shot from any stand", def->GetDef()->GetName(), unit->GetId(), locked->GetId());
			circuit->GetMilitaryManager()->GetArtySnipeState(unit->GetId(), circuit->GetLastFrame()).lockId = -1;
			locked = nullptr;
		}
		if (locked != nullptr) {
			nearest = locked;
			nearestSq = SQUARE(lockDist);
			ArtyLockHeld(circuit, unit, circuit->GetLastFrame());
		} else if (def->GetStandoff() > 0.f && !(seaControl && holdPosition)) {
			const AIFloat3 here = unit->GetPos(circuit->GetLastFrame());
			for (const auto& kv : circuit->GetEnemyInfos()) {
				CEnemyInfo* enemy = kv.second;
				const CCircuitDef* edef = enemy->GetCircuitDef();
				if (enemy->IsHidden() || !enemy->IsInRadarOrLOS() || !MissileTargetAllowed(def, enemy) || edef == nullptr
						|| !(edef->GetCategory() & def->GetTargetCategory())
						|| (!def->HasSurfToWater() && enemy->GetPos().y < -SQUARE_SIZE * 5)) continue;
				const float sq = here.SqDistance(enemy->GetPos());
				if (sq < nearestSq && !neverHits(enemy)) { nearestSq = sq; nearest = enemy; }
			}
			// 2026-11-07 (@Barscrewl): LOS and identified radar contacts share one tier
			// (nearest first); the LOS-first override for the 3 slow launchers is gone.
		}
		ArtyRangeTargetCheck(circuit, unit, nearest);  // 2026-11-06: a target turned identified T1 is dropped
		if (nearest != nullptr) {
			if (engaging.insert(unit).second) { // before Stop can cause an idle callback
				circuit->LOG("RANGE: %s(%i) pauses route at %.0f for weapon range %.0f",
						def->GetDef()->GetName(), unit->GetId(), std::sqrt(nearestSq), def->GetMaxRange());
			}
			if (locked == nullptr) ArtyLockSet(circuit, unit, circuit->GetLastFrame(), nearest);
			if (unit->KeepWeaponRange(nearest, circuit->GetLastFrame() + FRAMES_PER_SEC * 10)) continue;
		} else if (ArtyRadarDotStep(circuit, unit, circuit->GetLastFrame(), unit->GetPos(circuit->GetLastFrame()))) {
			engaging.insert(unit);  // owner 2026-11-04 20:03Z: unidentified radar dot in range
			continue;
		} else if (GhostFireStep(circuit, unit, unit->GetPos(circuit->GetLastFrame()), circuit->GetLastFrame(),
				ghostFire[unit->GetId()], ghostSupport,
				ghostVolleys ? def->GetRangedPolicy().ghostVolleys : 0, true,
				ghostVolleys ? def->GetRangedPolicy().ghostVolleysHeavy : 0)) {
			// Owner 2026-11-02: a ghost volley pauses the route like range micro;
			// the route resumes on the next update once it has fired.
			engaging.insert(unit);
			continue;
		}
		const bool resume = engaging.erase(unit) != 0;
		if (resume) circuit->LOG("RANGE: %s(%i) resumes specialist route", def->GetDef()->GetName(), unit->GetId());
		if (resume) stalls.erase(unit);  // owner 2026-12-07: range micro time is not a stall
		// Owner 2026-12-07 (SetStallSkip): a head waypoint it cannot reach is skipped.
		if (!changed && !resume && StallStep(unit, circuit->GetLastFrame())) continue;
        // Owner 2026-11-30: the next 2 route points once the unit is on its
        // last queued leg (MAX_MOVE_WAYPOINTS).
        if (!changed && !resume && TopUp(unit)) continue;
        bool retry=retryUnits.count(unit) && circuit->GetLastFrame()-lastIssue[unit]>=FRAMES_PER_SEC;
        if ((ManagedControl() || maxDispatchWaypoints > 0) && retry
            && circuit->GetCallback()->Unit_HasCommands(unit->GetId())) {
            // Idle events can describe an order just replaced by another
            // callback. Preserve that live queue; only repair an empty one.
            retryUnits.erase(unit);
            retry = false;
        }
        if (!changed && !resume && !retry) continue;
        if (ManagedControl() && !resume && !retry && issuedVersion.count(unit) && issuedVersion[unit] == version) continue;
        retryUnits.erase(unit);
        if (!changed && !resume && !ManagedControl() && IsAtEnd(unit)) continue;
		if (patrol) IssueRoute(unit, 0);
		// Spam lanes (retry after idle, range resume): the queue from where the
		// unit is; IssueDirect would cut every remaining bend (the lane's L) short.
		// Never behind the waypoint its own queue had reached (owner 2026-11-07:
		// a retrace end near an earlier waypoint must not skip the legs between).
		else if (resumeAhead) IssueRoute(unit, std::max(AheadIndex(unit), ProgressIndex(unit)));
		else if (preserveWaypoints) IssueRoute(unit, NearestAheadIndex(unit));
		else IssueDirect(unit);
	}
}

void CRouteTask::OnUnitIdle(CCircuitUnit* unit)
{
	if (issuing.count(unit) != 0) return;
	if (held.count(unit) != 0) return;  // owner 2026-12-06: its squad holds it to fire (SetHeld)
    if (formationControl || squadGuns) {
        if (engaging.count(unit) != 0) return;   // owner 2026-12-16: a radar-dot / ghost volley owns it
        if (!IsAtEnd(unit)) retryUnits.insert(unit);
        return;
    }
    // Idle notifications can arrive after an earlier callback installed the
    // same route. Only an exact live suffix owned by this task may absorb it;
    // STOP, expiry, foreign orders and changed intent still recover at once.
    auto* circuit = manager->GetCircuit();
    const auto previous = dispatches.find(unit);
    if (unit->GetTask() == this && previous != dispatches.end()
        && previous->second.version == version
        && circuit->GetUnitAPI()->HasRouteIntent(unit->GetId(), previous->second.commands, circuit->GetLastFrame())) return;
    // A rejected/zero-length waypoint can synchronously idle again. Bound
    // opt-in exact routes instead of filling the engine's command/event queues.
	if (engaging.count(unit) != 0) return;  // Update owns contact loss and lane resumption.
	if (patrol && !route.empty()) {
		if (ManagedControl()) { retryUnits.insert(unit); return; }
		IssueRoute(unit, 0);
		return;
	}
	if (route.empty() || IsAtEnd(unit)) {
		return;  // holding at the destination; weapons keep firing on their own
	}
    // Spam lanes: Update re-issues from the waypoint ahead at most once a second
    // per unit (lastIssue), so a unit blocked short of the end cannot turn its
    // own idle callbacks into a command storm.
    if (preserveWaypoints || resumeAhead) { retryUnits.insert(unit); return; }
	// Stuck or the queue was cleared: continue from the nearest waypoint ahead
	IssueRoute(unit, NearestAheadIndex(unit));
}

void CRouteTask::OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
    if (formationControl || squadGuns) return;
    ArtySpamRetreatDamaged(manager->GetCircuit(), unit, attacker);  // 2026-11-06
    if (seaControl && !combatRetreat) return;
    if (seaControl && repairThreshold > 0.f && unit->GetHealthPercent() < repairThreshold) {
        // Opt-in task policy, never mutate a shared UnitDef retreat threshold.
        // Native retreat owns safe destination, repair, completion and return.
        auto* military = static_cast<CMilitaryManager*>(manager);
        military->AssignTask(unit, military->EnqueueRetreat());
        return;
    }
    if (seaControl) IFighterTask::OnUnitDamaged(unit, attacker);
	// No retreat: spam trades bodies for pressure.
}

void CRouteTask::SetRepairThreshold(float value)
{
    repairThreshold = std::isfinite(value) ? std::clamp(value, 0.f, .9f) : 0.f;
}

bool CRouteTask::SetSeaTarget(int id) { return SetPriorityTarget(id, false); }
bool CRouteTask::SetNavalTarget(int id) { return SetPriorityTarget(id, true); }
bool CRouteTask::SetNavalAttack(int id)
{
    if (!seaControl || id < 0) return false;
    CCircuitAI* circuit = manager->GetCircuit();
    CEnemyInfo* enemy = circuit->GetEnemyInfo(id);
    if (enemy == nullptr || enemy->GetCircuitDef() == nullptr || !enemy->IsInRadarOrLOS()
        || enemy->GetCircuitDef()->IsAbleToFly() || enemy->GetUnit() == nullptr) return false;
    const auto data = enemy->GetData()->GetData();
    if (data.losStatus & (SEnemyData::LosMask::HIDDEN | SEnemyData::LosMask::NEUTRAL
        | SEnemyData::LosMask::DYING | SEnemyData::LosMask::DEAD)) return false;

    if (seaTarget >= 0) {
        for (CCircuitUnit* unit : units) IssuePriorityTarget(unit, -1, navalTarget, landTarget);
        seaTarget = -1;
        landTarget = false;
    }
    const int timeout = circuit->GetLastFrame() + FRAMES_PER_SEC * 60;
    for (CCircuitUnit* unit : units) {
        if (!unit->GetCircuitDef()->HasSubToWater() && !unit->GetCircuitDef()->HasSurfToWater()
            && !unit->GetCircuitDef()->HasSurfToLand() && !unit->GetCircuitDef()->HasSubToLand()) continue;
        TRY_UNIT(circuit, unit,
            unit->GetUnit()->Attack(enemy->GetUnit(),
                UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
        )
    }
    return true;
}

void CRouteTask::IssuePriorityTarget(CCircuitUnit* unit, int id, bool naval, bool land)
{
    auto* circuit = manager->GetCircuit();
    const auto* def = unit->GetCircuitDef();
    if (id >= 0) {
        const auto* enemy = circuit->GetEnemyInfo(id);
        if (enemy == nullptr || !enemy->IsInRadarOrLOS()) return;
        if (land) {
            if (!(def->HasSurfToLand() || def->HasSubToLand())) return;
        } else if (naval) {
            auto* targetDef = enemy->GetCircuitDef();
            const auto& p = enemy->GetPos();
            const bool submerged = targetDef != nullptr && targetDef->IsInWater(circuit->GetMap()->GetElevationAt(p.x,p.z),p.y);
            const bool waterWeapon = def->HasSurfToWater() || def->HasSubToWater();
            // Surface ships and floating factories are torpedo targets too.
            // Keep this in the opt-in naval path: dry coastal targets still
            // require a land weapon; a submerged target requires a water one.
            const bool waterTarget = circuit->GetMap()->GetElevationAt(p.x,p.z) < -8.f;
            if (submerged ? !waterWeapon : !(def->HasSurfToLand() || def->HasSubToLand()
                || (waterTarget && waterWeapon))) return;
        } else if (!def->HasSurfToAir()) return;
    }
    TRY_UNIT(circuit, unit,
        if (id >= 0) unit->SendTaskTarget(id); else unit->CancelTaskTarget(seaTarget);
        unit->TrySetFireState(id >= 0 ? CCircuitDef::FireType::OPEN : def->GetFireState());
    )
}

bool CRouteTask::SetPriorityTarget(int id, bool naval)
{
    if (!seaControl) return false;
    auto* circuit = manager->GetCircuit();
    if (id >= 0) {
        const auto* enemy = circuit->GetEnemyInfo(id);
        if (enemy == nullptr || !enemy->IsInRadarOrLOS() || enemy->GetCircuitDef() == nullptr
            || enemy->GetCircuitDef()->IsAbleToFly() == naval) return false;
        const auto data = enemy->GetData()->GetData();
        if (data.losStatus & (SEnemyData::LosMask::HIDDEN | SEnemyData::LosMask::NEUTRAL
            | SEnemyData::LosMask::DYING | SEnemyData::LosMask::DEAD)) return false;
        if (data.IsIgnore() && (!enemy->GetCircuitDef()->IsIgnore()
            || enemy->GetUnit() == nullptr
            || enemy->GetUnit()->GetRulesParamFloat("ignoredByAI", 0.f) > 0.f)) return false;
    }
    if (id == seaTarget && naval == navalTarget && !landTarget) return true;
    // O(members) only on intent changes; new assignees receive the current
    // priority in Start. Cancel the old ID so out-of-range lists cannot grow.
    // Movement remains the route/formation, never an engine ATTACK chase.
    for (auto* unit : units) {
        if (seaTarget >= 0) IssuePriorityTarget(unit, -1, navalTarget, landTarget);
        if (id >= 0) IssuePriorityTarget(unit, id, naval);
    }
    seaTarget = id;
    navalTarget = naval;
    landTarget = false;
    return true;
}

bool CRouteTask::SetLandTarget(int id)
{
    // D-296: same validation and ID-specific cancel contract as the SEA path,
    // for a ground contact. O(members) only when the intent changes.
    auto* circuit = manager->GetCircuit();
    if (id >= 0) {
        const auto* enemy = circuit->GetEnemyInfo(id);
        if (enemy == nullptr || !enemy->IsInRadarOrLOS() || enemy->GetCircuitDef() == nullptr
            || enemy->GetCircuitDef()->IsAbleToFly()) return false;
        const auto data = enemy->GetData()->GetData();
        if (data.losStatus & (SEnemyData::LosMask::HIDDEN | SEnemyData::LosMask::NEUTRAL
            | SEnemyData::LosMask::DYING | SEnemyData::LosMask::DEAD)) return false;
        if (data.IsIgnore() && (!enemy->GetCircuitDef()->IsIgnore()
            || enemy->GetUnit() == nullptr
            || enemy->GetUnit()->GetRulesParamFloat("ignoredByAI", 0.f) > 0.f)) return false;
    }
    if (id == seaTarget && (id < 0 || landTarget)) return true;
    for (auto* unit : units) {
        if (seaTarget >= 0) IssuePriorityTarget(unit, -1, navalTarget, landTarget);
        if (id >= 0) IssuePriorityTarget(unit, id, false, true);
    }
    seaTarget = id;
    navalTarget = false;
    landTarget = id >= 0;
    return true;
}

void CRouteTask::SetRoute(std::vector<AIFloat3>&& waypoints)
{
    // AIR/SEA and spam lanes (resumeAhead): an unchanged route is not re-issued.
    // Spam refreshes every lane whenever the combat front or focus moves; an
    // edge lane's points never change and its units were sent straight to the end.
    if (((ManagedControl() && unitRoutes.empty()) || resumeAhead) && waypoints.size() == route.size()
        && std::equal(route.begin(), route.end(), waypoints.begin(), [](const AIFloat3& a, const AIFloat3& b) {
            return a.x == b.x && a.y == b.y && a.z == b.z;
        })) return;
    if (resumeAhead && !patrol) {
        // Spam lanes (owner, 2026-10-24): a unit already on the lane keeps the
        // queue it was given - its own lane points, as issued - to the very end;
        // the new route is for units that join after this. Nothing is re-issued,
        // so a lane refresh sends no commands to units on the field.
        // O(units x route size) per route change, which script makes only when
        // the front or the focus moves.
        for (CCircuitUnit* unit : units) {
            if (route.empty() || unitRoutes.count(unit) != 0) continue;
            std::vector<AIFloat3> own;
            const auto sent = dispatches.find(unit);
            if (sent != dispatches.end() && !sent->second.commands.empty()) {
                // exactly the orders it was given (from where they were issued),
                // then the old lane points it has not been sent yet (2-point window)
                own.reserve(sent->second.commands.size());
                for (const auto& c : sent->second.commands) own.push_back(AIFloat3(c.x, c.y, c.z));
                const auto we = windowEnd.find(unit);
                if (we != windowEnd.end()) {
                    for (unsigned int i = we->second; i < route.size(); ++i) own.push_back(LanePoint(unit, i));
                    we->second = unsigned(sent->second.commands.size());
                }
            } else {
                own.reserve(route.size());
                for (unsigned int i = 0; i < route.size(); ++i) own.push_back(LanePoint(unit, i));
            }
            unitRoutes[unit] = std::move(own);
            unitArrival[unit] = arriveRadius;
        }
        route = std::move(waypoints);
        ++version;
        if (!route.empty()) {
            position = route.back();
        }
        return;
    }
	unitRoutes.clear();
    unitArrival.clear();
	route = std::move(waypoints);
	++version;
	dirty = !route.empty();
	if (!route.empty()) {
		position = route.back();
	}
}

bool CRouteTask::IsAtEnd(CCircuitUnit* unit) const
{
	const auto& route = RouteFor(unit);
	if (route.empty()) {
		return true;
	}
	if (!patrol && WindowOpen(unit)) return false;  // route points not sent yet (2-point window)
	const int frame = manager->GetCircuit()->GetLastFrame();
	const auto it=unitArrival.find(unit);
    const float radius=it==unitArrival.end() ? arriveRadius : it->second;
    // SEA formation completion is relative to this member's lane/row, not
    // the cohort center. Otherwise an offset ship idles and requeues forever.
    AIFloat3 goal=LanePoint(unit,route.size()-1);
    // Spam lanes: the final move order the unit was actually given. LanePoint
    // can differ from it by a lane offset, because its terrain fallback reads
    // the unit's current movement area (seen: 204 elmos at hand-back).
    const auto sent=dispatches.find(unit);
    if (resumeAhead && sent!=dispatches.end() && !sent->second.commands.empty()) {
        const auto& last=sent->second.commands.back();
        goal=AIFloat3(last.x,last.y,last.z);
    }
    if (unit->GetPos(frame).SqDistance2D(goal) >= SQUARE(radius)) return false;
    if (!resumeAhead) return true;
    // Owner 2026-11-07: near the final point is not enough - the final move
    // must be the current order. A unit passing the end on an earlier leg
    // (retrace / jackknife lanes) keeps its queue.
    ObserveProgress(unit);
    const auto left=movesLeft.find(unit);
    if (left==movesLeft.end()) return true;  // never dispatched here: distance only
    if (left->second<=1) return true;
    // Queue already empty (finished, or stopped): only accepted when the
    // final move was next in line - two waypoints consumed between checks.
    return left->second==2 && !manager->GetCircuit()->GetCallback()->Unit_HasCommands(unit->GetId());
}

void CRouteTask::ObserveProgress(CCircuitUnit* unit) const
{
    if (!resumeAhead) return;
    const auto left=movesLeft.find(unit);
    const auto sent=dispatches.find(unit);
    if (left==movesLeft.end() || sent==dispatches.end() || sent->second.commands.empty()) return;
    auto* circuit=manager->GetCircuit();
    const int count=circuit->GetUnitAPI()->GetCMDQueueSize(unit->GetId());
    if (count<=0 || unsigned(count)>=left->second) return;
    // Lowered only while the live queue still ends at our final move: a
    // foreign order (range micro, snipe) replaces the queue and proves nothing.
    // Looser than the exact-suffix match (HasRouteIntent) on purpose: a
    // lag-dropped leg or a changed option/height must not freeze the count,
    // and the release only needs "one queued command, at our final point".
    const auto& last=sent->second.commands.back();
    if (!circuit->GetUnitAPI()->LastMoveAt(unit->GetId(),count,last.x,last.z,8.f)) return;
    left->second=unsigned(count);
    // Opt-in diagnosis only (CIRCUIT_TRACE_ROUTE), as TraceIssue
    static const bool trace=std::getenv("CIRCUIT_TRACE_ROUTE")!=nullptr;
    if (trace) circuit->LOG("[RouteProgress] frame=%d unit=%d movesLeft=%u of %u",
        circuit->GetLastFrame(),unit->GetId(),left->second,unsigned(sent->second.commands.size()));
}

unsigned int CRouteTask::ProgressIndex(CCircuitUnit* unit) const
{
    const auto left=movesLeft.find(unit);
    const unsigned int size=RouteFor(unit).size();
    // Dispatches end at windowEnd (2-point window), the route's end at the last.
    const auto we=windowEnd.find(unit);
    const unsigned int end=(we==windowEnd.end()) ? size : std::min(we->second, size);
    if (left==movesLeft.end() || left->second==0 || left->second>end) return 0;
    return end-left->second;
}

bool CRouteTask::WindowOpen(CCircuitUnit* unit) const
{
    const auto we=windowEnd.find(unit);
    if (we==windowEnd.end()) return false;
    const size_t n=RouteFor(unit).size();
    // a windowed patrol keeps windowEnd < n; a whole loop or full route sets n
    return we->second<n;
}

bool CRouteTask::TopUp(CCircuitUnit* unit)
{
    if (issuing.count(unit)!=0 || unit->GetTask()!=this || !WindowOpen(unit)) return false;
    if (airControl && airTarget>=0) return false;  // attacking its air target, not routing
    if (!formationControl && ((sniping.count(unit)!=0) || ArtySnipeOwns(manager->GetCircuit(), unit))) return false;
    auto* circuit=manager->GetCircuit();
    const int frame=circuit->GetLastFrame();
    const auto last=lastIssue.find(unit);
    if (last!=lastIssue.end() && frame-last->second<FRAMES_PER_SEC/2) return false;
    const unsigned int we=windowEnd[unit];
    unsigned int from;
    if (patrol) {
        // Windowed patrol loops between its 2 points: move on once at the second.
        const auto it=unitArrival.find(unit);
        const float radius=it==unitArrival.end() ? arriveRadius : it->second;
        if (unit->GetPos(frame).SqDistance2D(LanePoint(unit,we))>=SQUARE(radius)) return false;
        // still at the point after a move-on: wait for that window's echo
        if (AwaitingEcho(unit, circuit->GetUnitAPI()->GetCMDQueueSize(unit->GetId()), frame)) return false;
        from=we;
    } else {
        const int queued=circuit->GetUnitAPI()->GetCMDQueueSize(unit->GetId());
        // Owner 2026-12-02: the live queue still shows the previous window until
        // our last order comes back; reading it as "1 left" skipped 2 points.
        if (AwaitingEcho(unit, queued, frame)) return false;
        if (queued>1) return false;
        // On the window's last leg: re-send it with the next point behind it.
        from=(queued==1 && we>0) ? we-1
            : (resumeAhead ? std::max(AheadIndex(unit), ProgressIndex(unit)) : NearestAheadIndex(unit));
    }
    IssueRoute(unit, from);
    retryUnits.erase(unit);
    return true;
}

bool CRouteTask::AwaitingEcho(CCircuitUnit* unit, int queued, int frame)
{
    // O(queue) callbacks only while an order is in flight (usually < 1 s).
    const auto it=echoPending.find(unit);
    if (it==echoPending.end()) return false;
    if (queued>0 && manager->GetCircuit()->GetUnitAPI()->QueueHasMoveAt(unit->GetId(),
            it->second.x, it->second.z, ROUTE_ECHO_TOLERANCE)) {
        echoPending.erase(it);
        return false;
    }
    const auto last=lastIssue.find(unit);
    if (last!=lastIssue.end() && frame-last->second<ROUTE_ECHO_WAIT_FRAMES) return true;
    echoPending.erase(it);  // never came back (dropped or replaced): trust the live queue
    return false;
}

bool CRouteTask::CapExempt(CCircuitUnit* unit) const
{
    return moveCapExempt || unit->IsMoveCapExempt();
}

unsigned int CRouteTask::NearestAheadIndex(CCircuitUnit* unit) const
{
	const auto& route = RouteFor(unit);
	// Nearest waypoint, then the one after it unless it is the last: a unit
	// standing on waypoint k should head for k+1.
	if (route.empty()) {
		return 0;
	}
	const int frame = manager->GetCircuit()->GetLastFrame();
	const AIFloat3& pos = unit->GetPos(frame);
	unsigned int best = 0;
	float bestSq = std::numeric_limits<float>::max();
	for (unsigned int i = 0; i < route.size(); ++i) {
		const float sq = pos.SqDistance2D(route[i]);
		if (sq < bestSq) {
			bestSq = sq;
			best = i;
		}
	}
	if ((best + 1 < route.size()) && (bestSq < SQUARE(arriveRadius))) {
		++best;
	}
	return best;
}

unsigned int CRouteTask::AheadIndex(CCircuitUnit* unit) const
{
	const auto& route = RouteFor(unit);
	if (route.size() < 2) {
		return 0;
	}
	const AIFloat3& pos = unit->GetPos(manager->GetCircuit()->GetLastFrame());
	// Unlike NearestAheadIndex (nearest waypoint), a unit half way along a long
	// leg is never sent back to the leg's start: the nearest LEG decides.
	unsigned int best = 0;
	float bestSq = std::numeric_limits<float>::max();
	for (unsigned int i = 1; i < route.size(); ++i) {
		const AIFloat3& a = route[i - 1];
		const AIFloat3& b = route[i];
		const float dx = b.x - a.x, dz = b.z - a.z;
		const float lenSq = dx * dx + dz * dz;
		float t = (lenSq > 1.f) ? ((pos.x - a.x) * dx + (pos.z - a.z) * dz) / lenSq : 1.f;
		const unsigned int next = (t <= 0.f) ? i - 1 : i;  // before the leg: its start is next
		t = std::clamp(t, 0.f, 1.f);
		const float ox = a.x + dx * t - pos.x, oz = a.z + dz * t - pos.z;
		const float sq = ox * ox + oz * oz;
		if (sq < bestSq) {
			bestSq = sq;
			best = next;
		}
	}
	if ((best + 1 < route.size()) && (pos.SqDistance2D(route[best]) < SQUARE(arriveRadius))) {
		++best;
	}
	return best;
}

void CRouteTask::IssueDirect(CCircuitUnit* unit)
{
	if (!formationControl && ((sniping.count(unit) != 0) || ArtySnipeOwns(manager->GetCircuit(), unit))) return;  // ArtySnipeStep owns it (also right after a transfer); resumes after
	const auto& route = RouteFor(unit);
	if (route.empty()) {
		return;
	}
	CCircuitAI* circuit = manager->GetCircuit();
    // Direct refocus moves can synchronously generate idle too; use the same
    // dispatch guard as queued routes (not a time/APM limiter).
    if (!issuing.insert(unit).second) return;
    TraceIssue(unit,route.size()-1,true);
    lastIssue[unit] = circuit->GetLastFrame();
    auto& dispatch = dispatches[unit];
    const auto goal = LanePoint(unit, route.size() - 1);
    const int timeout = circuit->GetLastFrame() + FRAMES_PER_SEC * 600;
    dispatch.commands.clear(); dispatch.version = -1;
	TRY_UNIT(circuit, unit,
		unit->CmdWantedSpeed(NO_SPEED_LIMIT);
		unit->CmdMoveTo(goal, 0, timeout);
        dispatch.commands.push_back({CMD_MOVE,0,timeout,goal.x,goal.y,goal.z});
        dispatch.version = version;
        movesLeft[unit] = 1;
        windowEnd[unit] = unsigned(route.size());
        echoPending[unit] = goal;
	)
    issuing.erase(unit);
}

void CRouteTask::IssueRoute(CCircuitUnit* unit, unsigned int fromIdx)
{
	if (!formationControl && ((sniping.count(unit) != 0) || ArtySnipeOwns(manager->GetCircuit(), unit))) return;  // ArtySnipeStep owns it (also right after a transfer); resumes after
	if (held.count(unit) != 0) return;  // owner 2026-12-06: its squad holds it to fire (SetHeld)
    if (airControl && airTarget >= 0) {
        auto* circuit = manager->GetCircuit();
        auto* enemy = circuit->GetEnemyInfo(airTarget);
        if (enemy != nullptr && !enemy->IsHidden() && enemy->IsInRadarOrLOS()) {
            if (!issuing.insert(unit).second) return;
            TRY_UNIT(circuit, unit, unit->Attack(enemy, false, circuit->GetLastFrame() + FRAMES_PER_SEC * 3600, false);)
            issuing.erase(unit); issuedVersion[unit] = version; lastIssue[unit] = circuit->GetLastFrame();
            return;
        }
    }
	const auto& route = RouteFor(unit);
	if (route.empty()) {
		return;
	}
	CCircuitAI* circuit = manager->GetCircuit();
	if (!issuing.insert(unit).second) return;
	TraceIssue(unit,fromIdx,false);
	lastIssue[unit]=circuit->GetLastFrame();
	const int timeout = circuit->GetLastFrame() + FRAMES_PER_SEC * 600;
	// Project every ORIGINAL waypoint before reducing commands: projecting a
    // simplified fleet centerline changes offsets at turns and shallow coasts.
    // Only ordinary MOVE legs participate; joining endpoints, reversals and
    // all PATROL/FIGHT transitions retain their original dispatch path.
    if (!patrol && !fightAtEnd && fromIdx < route.size()) {
        const auto& points = RouteFor(unit);
        const size_t dispatchEnd = routecommand::DispatchWindowEnd(
            fromIdx, points.size(), maxDispatchWaypoints);
        std::vector<AIFloat3> projected;
        projected.reserve(dispatchEnd-fromIdx);
        for (size_t i=fromIdx; i<dispatchEnd; ++i) projected.push_back(LanePoint(unit,i));
        const std::vector<AIFloat3> original = (seaControl && compactMoves) ? projected : std::vector<AIFloat3>{};
        if (seaControl && compactMoves) CompactNavalPolyline(unit, projected);
        // Owner 2026-11-30: at most MAX_MOVE_WAYPOINTS points per dispatch;
        // TopUp sends the next ones. windowEnd maps the last point sent back
        // to its route index (compaction keeps original points, so nearest).
        unsigned int end = unsigned(dispatchEnd);
        if (!CapExempt(unit) && projected.size() > MAX_MOVE_WAYPOINTS) {  // air, all-terrain, spam lanes: full route
            projected.resize(MAX_MOVE_WAYPOINTS);
            if (original.empty()) {
                end = fromIdx + MAX_MOVE_WAYPOINTS;
            } else {
                float bestSq = std::numeric_limits<float>::max();
                for (size_t i=0; i<original.size(); ++i) {
                    const float sq = original[i].SqDistance2D(projected.back());
                    if (sq < bestSq) { bestSq = sq; end = fromIdx + unsigned(i) + 1; }
                }
            }
        }
        windowEnd[unit] = end;
        // Diagnostic only: correlate the exact dispatch-time policy with a
        // replay queue. A script census can precede dispatch and have changed
        // its combat/transit mode in between. No callbacks in ordinary play.
        static const bool traceGeometry = std::getenv("CIRCUIT_TRACE_ROUTE") != nullptr;
        if (traceGeometry && seaControl && route.size()-fromIdx >= 64) {
            circuit->LOG("[RouteGeometry] frame=%d unit=%d def=%s version=%d input=%u output=%u compact=%d target=%d",
                circuit->GetLastFrame(),unit->GetId(),unit->GetCircuitDef()->GetDef()->GetName(),version,
                unsigned(route.size()-fromIdx),unsigned(projected.size()),int(compactMoves),seaTarget);
        }
        auto& old = dispatches[unit];
        std::vector<routecommand::Command> commands;
        commands.reserve(projected.size());
        // A matching intent retains its ORIGINAL deadline, never silently
        // extends it. The live callback below still detects same-frame STOP,
        // command rejection, expiry, takeover and engine-internal detours.
        // A new raw path/version can reduce to exactly the same per-member
        // intent. Revalidate that intent and the live queue, then promote its
        // version; requiring the old version here would miss this useful case.
        bool same = old.version >= 0 && old.target == seaTarget && old.naval == navalTarget && old.hold == holdPosition
            && !retryUnits.count(unit) && !engaging.count(unit)
            && unit->GetTask() == this && !unit->IsDead();
        for (size_t i=0; i<projected.size(); ++i) {
            const auto& p=projected[i];
            routecommand::Command c{CMD_MOVE, i==0 ? 0 : UNIT_COMMAND_OPTION_SHIFT_KEY, timeout,p.x,p.y,p.z};
            commands.push_back(c);
        }
        const AIFloat3 here = unit->GetPos(circuit->GetLastFrame());
        size_t retainedCount = 0;
        same = same && routecommand::RemainingIntent(old.commands, commands,
            here.x, here.y, here.z, UNIT_COMMAND_OPTION_SHIFT_KEY, &retainedCount);
        // The engine must already have consumed any removed prefix. Otherwise
        // retaining it could preserve a bend the newly requested path removed.
        const std::vector<routecommand::Command> remaining = same
            ? std::vector<routecommand::Command>(old.commands.end()-retainedCount,old.commands.end())
            : std::vector<routecommand::Command>{};
        bool sent = false;
        TRY_UNIT(circuit, unit,
            unit->CmdWantedSpeed(NO_SPEED_LIMIT);
            if (same && circuit->GetUnitAPI()->HasRouteIntent(unit->GetId(),remaining,circuit->GetLastFrame())) {
                old.version = version;
                movesLeft[unit] = unsigned(remaining.size());
                sent = true;
            } else {
                // Clear first: a partial/rejected dispatch cannot be claimed
                // as an authoritative queue on the next recovery attempt.
                old.commands.clear(); old.version = -1;
                {
                    CCircuitUnit::MoveCapBypass bypass(unit, moveCapExempt);  // spam lane: whole lane queued
                    for (const auto& c:commands) unit->CmdMoveTo({c.x,c.y,c.z},c.options,c.timeout);
                }
                if (!commands.empty()) echoPending[unit] = AIFloat3(commands.back().x, commands.back().y, commands.back().z);
                movesLeft[unit] = unsigned(commands.size());
                old.commands=std::move(commands); old.version=version; old.target=seaTarget; old.naval=navalTarget; old.hold=holdPosition;
                sent = true;
            }
        )
        issuing.erase(unit);
        if (sent) issuedVersion[unit]=version;
        return;
    }
	dispatches.erase(unit);
	movesLeft.erase(unit);
	const unsigned int n = unsigned(route.size());
	const bool exempt = CapExempt(unit);  // air, all-terrain, spam lanes: full route
	CCircuitUnit::MoveCapBypass bypass(unit, moveCapExempt);
	if (patrol && !exempt && n > MAX_MOVE_WAYPOINTS) {
		// Owner 2026-11-30: windowed patrol, 2 points at a time (move to one,
		// patrol to the next); TopUp moves the window on at its second point.
		const unsigned int a = fromIdx % n, b = (a + 1) % n;
		windowEnd[unit] = b;
		TRY_UNIT(circuit, unit,
			unit->CmdWantedSpeed(NO_SPEED_LIMIT);
			unit->CmdMoveTo(LanePoint(unit, a), 0, timeout);
			unit->CmdPatrolTo(LanePoint(unit, b), UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
		)
		echoPending[unit] = LanePoint(unit, b);
		issuing.erase(unit);
		if (ManagedControl()) issuedVersion[unit] = version;
		return;
	}
	// A short patrol loops whole; other routes retain the legacy 2-point cap
	// unless script explicitly supplies a dispatch window (TECH flanks).
	const auto& points = RouteFor(unit);
	const size_t dispatchLimit = (patrol || exempt) ? 0
		: (maxDispatchWaypoints > 0 ? maxDispatchWaypoints : MAX_MOVE_WAYPOINTS);
	const unsigned int end = unsigned(routecommand::DispatchWindowEnd(
		fromIdx, points.size(), dispatchLimit));
	windowEnd[unit] = end;
	TRY_UNIT(circuit, unit,
		unit->CmdWantedSpeed(NO_SPEED_LIMIT);
		for (size_t i = fromIdx; i < end; ++i) {
			// Owner 2026-12-07 (SetStallSkip): a point two units could not reach is left out
			// (never the first order sent, never the route's end).
			if ((stallFrames > 0) && (i != fromIdx) && (i + 1 < n) && IsBlockedPoint(route[i])) continue;
			const short options = (i == fromIdx) ? 0 : UNIT_COMMAND_OPTION_SHIFT_KEY;
			if (patrol && i > fromIdx) unit->CmdPatrolTo(LanePoint(unit, i), options, timeout);
			else if (fightAtEnd && i + 1 == points.size()) unit->CmdFightTo(LanePoint(unit, i), options, timeout);
			else unit->CmdMoveTo(LanePoint(unit, i), options, timeout);
		}
	)
	if (end > fromIdx) echoPending[unit] = LanePoint(unit, end - 1);
	issuing.erase(unit);
    if (ManagedControl()) issuedVersion[unit] = version;
}

void CRouteTask::CompactNavalPolyline(CCircuitUnit* unit, std::vector<AIFloat3>& points) const
{
    if (points.size()<3) return;
    const size_t originalCount=points.size();
    const AIFloat3 first=points.front(), last=points.back();
    const auto* terrain = manager->GetCircuit()->GetTerrainManager();
    const auto* movement = terrain->GetMobileType(unit->GetCircuitDef()->GetId());
    if (movement == nullptr || !movement->canFloat) return;
    // D-340: a ship's limit is its negative draft (-minWaterDepth). A hover's
    // maxElevation is positive (it can also cross land), which used to skip
    // compaction entirely: every hover route kept all its 64-elmo cells. For
    // hovers accept only an all-water corridor (elevation below 0), which a
    // hover can always cross; legs touching land keep their original points.
    const float elevationLimit = std::min(movement->maxElevation, 0.0f);
    const auto* area = terrain->GetAreaData();
    const int extent = std::max(unit->GetCircuitDef()->GetMoveXSize(),unit->GetCircuitDef()->GetMoveZSize())/2 + 1;
    const float width=CTerrainManager::GetTerrainWidth(), height=CTerrainManager::GetTerrainHeight();
    // Validate the union of adjacent projected legs once, not the growing
    // merged segment repeatedly (quadratic). Direct height-array reads on the
    // owner thread, sampled at terrain-square spacing across the footprint.
    // Maximum geometry drift is 1/16 elmo, smaller than the padded footprint
    // samples by two orders of magnitude. A fixed corridor prevents the
    // unbounded drift of a per-angle epsilon. tests/route_command_test.cpp.
    constexpr double roundingHalfCorridor = 1.0 / 32.0;
    ranged::CompactValidatedCorridorRoute(points, [&](const AIFloat3& a, const AIFloat3& b) {
        const int steps=std::max(1,int(std::ceil(std::sqrt(a.SqDistance2D(b))/SQUARE_SIZE)));
        for (int i=0; i<=steps; ++i) for (int dx=-extent; dx<=extent; ++dx) for (int dz=-extent; dz<=extent; ++dz) {
            const float x=a.x+(b.x-a.x)*i/steps+dx*SQUARE_SIZE, z=a.z+(b.z-a.z)*i/steps+dz*SQUARE_SIZE;
            if (x<0 || z<0 || x>=width || z>=height) return false;
            const float elevation=area->GetElevationAt(x,z);
            if (!std::isfinite(elevation) || elevation>elevationLimit) return false;
        }
        return true;
    }, roundingHalfCorridor);
    // Constant-cost live promise; the full corridor/failed-leg proof belongs
    // to the geometry tests, not a second per-ship terrain scan.
    if (points.empty() || points.size()>originalCount
        || points.front().SqDistance(first)!=0 || points.back().SqDistance(last)!=0)
        manager->GetCircuit()->LOG("[INVARIANT] INV-186 naval compaction changed route endpoints or grew the queue");
}

const std::vector<AIFloat3>& CRouteTask::RouteFor(CCircuitUnit* unit) const
{
    const auto it=unitRoutes.find(unit);
    return it==unitRoutes.end() ? route : it->second;
}

void CRouteTask::TraceIssue(CCircuitUnit* unit, unsigned int fromIndex, bool direct)
{
    // Opt-in diagnosis only: no state allocation/callback/log on normal runs.
    // Emit at most once per unit per game second, and only on a repeated
    // dispatch storm. This is an observation bound, NEVER an order rate limit.
    static const bool enabled=std::getenv("CIRCUIT_TRACE_ROUTE")!=nullptr;
    if (!enabled) return;
    auto* circuit=manager->GetCircuit();
    const int frame=circuit->GetLastFrame();
    auto& trace=issueTrace[unit];
    if (frame-trace.frame>=FRAMES_PER_SEC || trace.frame<0) { trace.frame=frame; trace.count=0; }
    if (++trace.count<3 || frame-trace.reported<FRAMES_PER_SEC) return;
    trace.reported=frame;
    const auto& path=RouteFor(unit);
    const auto here=unit->GetPos(frame), goal=LanePoint(unit,path.size()-1);
    const auto next=LanePoint(unit,std::min(fromIndex,unsigned(path.size()-1)));
    circuit->LOG("[RouteBurst] frame=%d unit=%d def=%s version=%d count=%d direct=%d from=%u points=%u pos=%.1f,%.1f next=%.1f,%.1f goal=%.1f,%.1f radius=%.1f commands=%d sea=%d preserve=%d",
        frame,unit->GetId(),unit->GetCircuitDef()->GetDef()->GetName(),version,trace.count,int(direct),fromIndex,unsigned(path.size()),
        here.x,here.z,next.x,next.z,goal.x,goal.z,arriveRadius,int(circuit->GetCallback()->Unit_HasCommands(unit->GetId())),int(seaControl),int(preserveWaypoints));
}

bool CRouteTask::SetUnitRoute(CCircuitUnit* unit, std::vector<AIFloat3>&& points, float radius)
{
    if (unit==nullptr || units.count(unit)==0 || points.empty() || !std::isfinite(radius)) return false;
    for (const auto& p:points) if (!std::isfinite(p.x) || !std::isfinite(p.y) || !std::isfinite(p.z)) return false;
    unitRoutes[unit]=std::move(points);
    unitArrival[unit]=std::clamp(radius,16.f,512.f);
    IssueRoute(unit,0);
    return true;
}

} // namespace circuit
