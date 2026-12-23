/*
 * RouteTask.h
 *
 * A fighter task that owns a waypoint route; patrol traversal is opt-in.
 * Script (Spam:: in data/script/src/manager/spam.as) creates one per factory
 * with TaskF::Route(), sets the route with SetRoute() and assigns every unit
 * that factory produces. Units follow the queued waypoints, hold at the end,
 * never retreat, and are re-issued the route whenever it changes. Definitions
 * with a configured standoff fraction temporarily pause for range-controlled
 * combat, then resume their route without changing task ownership.
 */

#ifndef SRC_CIRCUIT_TASK_FIGHTER_ROUTETASK_H_
#define SRC_CIRCUIT_TASK_FIGHTER_ROUTETASK_H_

#include "task/fighter/FighterTask.h"
#include "task/fighter/ArtilleryTask.h"  // SGhostFire, GhostFireStep
#include "spring/RouteCommand.h"

#include <algorithm>
#include <map>
#include <unordered_map>
#include <vector>

namespace circuit {

class CRouteTask final: public IFighterTask {
public:
	CRouteTask(ITaskModule* mgr);
	virtual ~CRouteTask();

	virtual bool CanAssignTo(CCircuitUnit* unit) const override;
	virtual void AssignTo(CCircuitUnit* unit) override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;

	virtual void Start(CCircuitUnit* unit) override;
	virtual void Update() override;

	virtual void OnUnitIdle(CCircuitUnit* unit) override;
	virtual void OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker) override;

	// Script hooks
	void SetRoute(std::vector<springai::AIFloat3>&& waypoints);
    // AIR opts into exact final-route deduplication and transient ownership.
    void SetAirControl(bool enabled) { airControl = enabled; }
    // SEA opts into the same exact route lifetime/queue preservation, with
    // terrain-checked lane offsets. Defaults leave every other role unchanged.
    void SetSeaControl(bool enabled) { seaControl = enabled; }
    void SetMoveCompaction(bool enabled) {
        if (compactMoves != enabled) { compactMoves = enabled; ++version; dirty = !route.empty(); }
    }
    void SetDispatchLimit(int limit) {
        maxDispatchWaypoints = static_cast<size_t>(std::clamp(limit, 0, 64));
    }
    bool SetSeaTarget(int id); // Existing aircraft-only contract.
    bool SetNavalTarget(int id); // Opt-in water target, priority fire without pursuit.
    bool SetNavalAttack(int id); // Compatibility name; emits naval SET_TARGET.
    // D-296: opt-in ground priority target (BAR SET_TARGET, OPEN fire) for a
    // land route raider; not gated on SEA control. -1 cancels. Validated
    // against a live, legally observed, non-flying contact.
    bool SetLandTarget(int id);
    int GetPriorityTarget() const { return seaTarget; }
    void SetRepairThreshold(float value);
    // Task-scoped policy: never leaks a SEA firing-line choice to another role.
    void SetCombatRetreat(bool enabled) { combatRetreat = enabled; }
    void SetAirTarget(int id) { if (airControl && airTarget != id) { airTarget = id; ++version; dirty = true; } }
    bool SetUnitRoute(CCircuitUnit* unit, std::vector<springai::AIFloat3>&& waypoints, float radius);
	/*
	 * Per-unit lane spread. The route is one line; each unit assigned to the
	 * task is dealt a lane - 0, +1, -1, +2, -2 ... - and follows the line
	 * offset sideways by `spacing` per lane, so a stream of spam units crosses
	 * the map as a band rather than a single file that one shell erases and
	 * that sees only what one unit sees. `endSpread` scales the offset at the
	 * last waypoint (0 = every lane converges on the same endpoint, 1 = the
	 * band stays full width to the end); the point of the run is the same
	 * backline, so this is kept small. `count` 1 disables the spread.
	 */
	void SetLanes(int count, float spacing, float endSpread);
    void SetRowSpacing(float spacing); // opt-in rows; legacy routes use zero
	void SetTraversal(bool preserveWaypoints, float radius, bool fightAtEnd);
	/*
	 * Owner 2026-12-07 (Glacial Gap, TECH flank Recluse/Termite/Arquebus): opt-in stall skip for
	 * a waypoint route (SetTraversal preserve). The route is the lane's 64-elmo cell chain, so
	 * some points land on our own structures (a mex, the home base); the engine then circles the
	 * point at full speed and never fails it, and the 600 s order timeout never ends it. A unit
	 * whose head order has not come STALL_PROGRESS closer for `seconds`, or whose move failed,
	 * is sent on from the next waypoint instead (an alternate move, not the same point again).
	 * A point two units skipped is left out of later dispatches. 0 = off (default).
	 */
	void SetStallSkip(float seconds);
	virtual void OnUnitMoveFailed(CCircuitUnit* unit) override;
    void SetHoldPosition(bool enabled) { holdPosition = enabled; }
    void SetFormationControl(bool enabled) { formationControl = enabled; }
    // Owner 2026-12-16 (Salt Reef AI 14 artillery churn): the battle squad is the only mover of its members; the
    // solo artillery micro (spam retreat, snipe, lock, keep-weapon-range) is off, unidentified radar dots and ghost
    // porc in reach are still fired on (no moves), and a resume never re-sends the slot (the squad does).
    void SetSquadGuns(bool enabled) { squadGuns = enabled; }
    void SetFormationRetryFrames(int frames) { formationRetryFrames = std::max(1, frames); }
	// Opt-in looping engine patrol; ordinary routes retain their traversal.
	void SetPatrol(bool enabled) { patrol = enabled; dirty = !route.empty(); }
	/*
	 * Opt-in (spam lanes): a unit keeps the queue it was given to its end.
	 * A route change applies to units joining after it; units already on the
	 * lane keep their own lane points (per-unit routes) and get no new orders.
	 * Joining mid-field or going idle re-issues the queue from the next
	 * waypoint ahead (AheadIndex), never from the first one.
	 */
	void SetResumeAhead(bool enabled) { resumeAhead = enabled; }
	// Spam lanes (Spam:: marks its factory routes): the debug goal
	// (CDebugGoalTask, debug-widget-test) never takes a unit on one
	void SetSpam(bool enabled) { spam = enabled; }
	bool IsSpam() const { return spam; }
	// Owner 2026-12-02: spam and edge lanes are exempt from the 2-waypoint cap
	// (MAX_MOVE_WAYPOINTS): each unit gets its whole lane in one queued order,
	// as before 11-30. Script lever (Spam:: sets it on its factory routes).
	void SetMoveCapExempt(bool enabled) { moveCapExempt = enabled; }
	bool IsMoveCapExempt() const { return moveCapExempt; }
	int GetRouteVersion() const { return version; }
	unsigned int GetRouteSize() const { return route.size(); }
	const std::vector<springai::AIFloat3>& GetRoute() const { return route; }  // 2026-11-24: spotters keep off spam lanes
	bool IsAtEnd(CCircuitUnit* unit) const;
	// Owner 2026-12-06 (battle squads, ghost_fire): every member with RangedPolicy ghost_volleys fires
	// that many stationary volleys at ghost porc already in its reach while nothing seen is in range
	// (GhostFireStep, as the ranged controller does). Off: only the listed rocket artillery (ghost_units).
	void SetGhostVolleys(bool enabled) { ghostVolleys = enabled; }
	// Owner 2026-12-06: diagnostics for the squad stall log: the route's range micro, ghost volley or
	// artillery snipe holds this unit (its route orders wait). O(log U).
	bool IsEngaging(CCircuitUnit* unit) const { return engaging.count(unit) != 0; }
	bool IsSniping(CCircuitUnit* unit) const { return sniping.count(unit) != 0; }
	// Owner 2026-12-06 (battle squads, fire_first): a member its squad holds where it stands to fire on
	// a target in its reach (or sent in with one ATTACK order). While held the route issues it nothing:
	// Update (range micro, ghost volleys, snipe, top-ups), idle recovery and route changes skip it, so the
	// squad's own fire order is not replaced. The squad releases it and then sends its slot. O(log U).
	void SetHeld(CCircuitUnit* unit, bool hold) { if (hold) held.insert(unit); else held.erase(unit); }
	bool IsHeld(CCircuitUnit* unit) const { return held.count(unit) != 0; }

private:
	void IssueRoute(CCircuitUnit* unit, unsigned int fromIdx);
	// One move straight to the end of the route, lane waypoints skipped.
	void IssueDirect(CCircuitUnit* unit);
	unsigned int NearestAheadIndex(CCircuitUnit* unit) const;
	// The next waypoint along the route: the far end of the leg the unit is
	// nearest to (its near end when the unit is before that leg). O(route size).
	unsigned int AheadIndex(CCircuitUnit* unit) const;
	// The route point `idx` as seen from `unit`'s lane.
	springai::AIFloat3 LanePoint(CCircuitUnit* unit, unsigned int idx) const;
	int LaneOf(CCircuitUnit* unit) const;

	std::vector<springai::AIFloat3> route;
    std::map<CCircuitUnit*, std::vector<springai::AIFloat3>> unitRoutes;
    std::map<CCircuitUnit*, float> unitArrival;
    std::set<CCircuitUnit*> issuing;
    std::set<CCircuitUnit*> retryUnits;
    std::map<CCircuitUnit*, int> lastIssue;
    const std::vector<springai::AIFloat3>& RouteFor(CCircuitUnit* unit) const;
	std::map<CCircuitUnit*, int> lanes;   // unit -> signed lane index
	std::set<CCircuitUnit*> engaging;  // temporarily paused for configured range micro
	// Owner 2026-11-02: listed rocket artillery on a route (FRONT squads) also
	// fires on ghost porc in range after ghost_idle_seconds (GhostFireStep).
	std::unordered_map<int, SGhostFire> ghostFire;
	std::unordered_map<int, bool> ghostSupport;
	bool ghostVolleys = false;  // owner 2026-12-06: SetGhostVolleys
	// Owner 2026-11-03: units the artillery snipe owns (ArtySnipeStep); route
	// orders (script SetUnitRoute included) wait until it hands them back.
	std::set<CCircuitUnit*> sniping;
	std::set<CCircuitUnit*> held;  // owner 2026-12-06: SetHeld (battle squad fire_first)
	int laneCount;
	float laneSpacing;
    float rowSpacing = 0.f;
    std::map<CCircuitUnit*, unsigned int> rows;
    std::map<CCircuitUnit*, unsigned int> formationSlots;
    std::set<unsigned int> freeFormationSlots;
	float laneEndSpread;
	unsigned int laneDealt;               // round-robin counter
	int version;
	bool dirty;
	float arriveRadius;
	bool spam = false;
	bool preserveWaypoints = false;
	bool fightAtEnd = false;
	bool patrol = false;
	bool resumeAhead = false;
    bool holdPosition = false;
    bool formationControl = false; // movement and targets owned by a defensive formation
    bool squadGuns = false;        // owner 2026-12-16: SetSquadGuns
    int formationRetryFrames = 30;  // FRAMES_PER_SEC: idle-retry spacing for formation units (move cap: longer)
    bool airControl = false;
    bool seaControl = false;
    bool compactMoves = false; // policy opt-in; other roles keep their commands
    size_t maxDispatchWaypoints = 0;
    void CompactNavalPolyline(CCircuitUnit* unit, std::vector<springai::AIFloat3>& points) const;
    struct Dispatch {
        std::vector<routecommand::Command> commands;
        int version = -1, target = -1;
        bool hold = false, naval = false;
    };
    std::map<CCircuitUnit*, Dispatch> dispatches;
    // Spam lanes (resumeAhead), owner 2026-11-07: how many of the unit's own
    // dispatched moves are still queued - 1 means the final waypoint is the
    // current one. Read from the live queue's length while it still ends at our
    // final move, and only ever lowered for one dispatch; reset when a new queue is sent.
    // IsAtEnd needs it: a retrace lane's final point can lie within the
    // arrival radius of an earlier waypoint (the edge lane's first one), and
    // distance alone released units there with 2-3 waypoints still to go.
    mutable std::map<CCircuitUnit*, unsigned int> movesLeft;
    void ObserveProgress(CCircuitUnit* unit) const;
    // The route index the unit is heading to by movesLeft (0 when unknown)
    unsigned int ProgressIndex(CCircuitUnit* unit) const;
    // Owner 2026-11-30 (MAX_MOVE_WAYPOINTS): a dispatch carries at most 2
    // route points. windowEnd = route index one past the last point sent
    // (patrol: the index of the last point sent). TopUp sends the next 2 as
    // the unit starts its last queued leg (patrol: reaches the last point).
    std::map<CCircuitUnit*, unsigned int> windowEnd;
    bool WindowOpen(CCircuitUnit* unit) const;  // route points beyond the dispatch remain
    bool TopUp(CCircuitUnit* unit);
    // Owner 2026-12-02 (Carrot Mountains, AI 14): AI orders reach the unit as
    // network packets, so its live queue shows the OLD orders until the echo.
    // A dispatch waits here (unit -> last point sent) until the live queue ends
    // at that point; TopUp does nothing meanwhile (ECHO_WAIT_FRAMES fallback).
    // Without it a stale "1 order left" re-fired TopUp and skipped 2 points.
    std::map<CCircuitUnit*, springai::AIFloat3> echoPending;
    bool AwaitingEcho(CCircuitUnit* unit, int queued, int frame);
    bool moveCapExempt = false;
    bool CapExempt(CCircuitUnit* unit) const;  // unit (air, all-terrain) or task (spam lanes)
    struct IssueTrace { int frame=-1, count=0, reported=-30; };
    std::map<CCircuitUnit*, IssueTrace> issueTrace;
    void TraceIssue(CCircuitUnit* unit, unsigned int fromIndex, bool direct);
    bool ManagedControl() const { return airControl || seaControl; }
    bool hadAssignee = false;
    int airTarget = -1;
    int seaTarget = -1;
    bool navalTarget = false;
    bool landTarget = false; // D-296: seaTarget is a ground target (SetLandTarget)
    float repairThreshold = 0.f;
    bool combatRetreat = true;
    bool SetPriorityTarget(int id, bool naval);
    void IssuePriorityTarget(CCircuitUnit* unit, int id, bool naval, bool land = false);
    std::map<CCircuitUnit*, int> issuedVersion;
    // Owner 2026-12-07: SetStallSkip state. Blocked points are keyed by position (32-elmo
    // cell), so a lane recalculation that keeps the point keeps the knowledge.
    struct SStall { float x = 0.f, z = 0.f, best = 0.f; int since = -1; };
    std::map<CCircuitUnit*, SStall> stalls;
    std::map<CCircuitUnit*, int> lastSkip;
    std::map<std::pair<int, int>, int> blockedPoints;
    int stallFrames = 0;
    bool StallStep(CCircuitUnit* unit, int frame);
    bool SkipHead(CCircuitUnit* unit, int frame, const char* why);
    bool IsBlockedPoint(const springai::AIFloat3& p) const;
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_FIGHTER_ROUTETASK_H_
