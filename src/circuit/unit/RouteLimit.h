/*
 * RouteLimit.h
 *
 * Owner 2026-11-30: every unit gets at most 2 queued movement waypoints
 * (MOVE/FIGHT/PATROL) per order. Owners of longer routes send the next 2
 * as the unit advances (RouteTask, ranged controller, ranged escort, mass
 * mode). Exempt (owner 2026-11-30): aircraft and all-terrain units
 * (CCircuitUnit::IsMoveCapExempt) keep their full routes; owner 2026-12-02:
 * so do spam and edge lanes (CRouteTask::SetMoveCapExempt, set by Spam::).
 */

#ifndef SRC_CIRCUIT_UNIT_ROUTELIMIT_H_
#define SRC_CIRCUIT_UNIT_ROUTELIMIT_H_

namespace circuit {

constexpr unsigned int MAX_MOVE_WAYPOINTS = 2;
// Owner 2026-12-02: how long a top-up waits for its own order to come back
// from the server before trusting the live queue again (network latency in
// hosted games reached 15-30+ frames; a dropped order must not stall a unit).
constexpr int ROUTE_ECHO_WAIT_FRAMES = 4 * 30;
// Matching an echoed point: GroundGoal may snap a goal up to 160 elmos.
constexpr float ROUTE_ECHO_TOLERANCE = 176.f;

namespace ranged {
// The ranged controller's legs per re-path: the unit's max_waypoints, never
// above MAX_MOVE_WAYPOINTS; unset (0) means MAX_MOVE_WAYPOINTS too. An
// exempt unit keeps its configured max_waypoints (0 = no cap).
inline int MoveWaypointCap(int configured, bool exempt)
{
	if (exempt) return configured;
	const int cap = int(MAX_MOVE_WAYPOINTS);
	return (configured >= 1 && configured < cap) ? configured : cap;
}
} // namespace ranged

} // namespace circuit

#endif // SRC_CIRCUIT_UNIT_ROUTELIMIT_H_
