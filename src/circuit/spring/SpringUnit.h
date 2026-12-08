/*
 * SpringUnit.h
 *
 *  Created on: Jul 20, 2026
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_SPRING_SPRINGUNIT_H_
#define SRC_CIRCUIT_SPRING_SPRINGUNIT_H_

#include <vector>
#include "spring/RouteCommand.h"

struct SSkirmishAICallback;

namespace circuit {

class CUnitAPI final {
public:
	CUnitAPI(const struct SSkirmishAICallback* clb, int sAIId);
	~CUnitAPI();

	int GetCMDQueueSize(int unitId);
	int GetCMD(int unitId, int commandIdx = 0);
    bool HasQueuedCommand(int unitId, int commandId) const;
    bool HasRouteIntent(int unitId, const std::vector<routecommand::Command>& issued, int frame) const;
    // The live queue's last command is a MOVE within `tolerance` (2D) of (x, z).
    // O(1): two callbacks plus one params copy.
    bool LastMoveAt(int unitId, int count, float x, float z, float tolerance) const;
    // Owner 2026-11-30 (MAX_MOVE_WAYPOINTS): the queue's MOVE/FIGHT/PATROL orders
    // that are not engine-internal. O(queue) callbacks.
    int CountMoveOrders(int unitId) const;
    // Owner 2026-12-02: some MOVE/FIGHT/PATROL in the live queue lies within
    // `tolerance` (2D) of (x, z) - an order we sent has come back from the
    // server. O(queue) callbacks, stops at the first match.
    bool QueueHasMoveAt(int unitId, float x, float z, float tolerance) const;
    // Owner 2026-12-07: the live queue's first command, when it is a MOVE/FIGHT/PATROL
    // with a position: its x, z. False for an empty queue or any other head. O(1).
    bool HeadMove(int unitId, float& x, float& z) const;
	bool HasGuardIntent(int unitId, int targetId, int frame) const;
	// Callback-thread snapshots, without allocating per-unit C++ wrappers.
	// The buffer retains MAX_UNITS elements; only the returned prefix is valid.
	int GetFriendlyUnitIds(std::vector<int>& buffer) const;
	void GetPosition(int unitId, float* position) const;
	void GetVelocity(int unitId, float* velocity) const;
	float GetCombatHealth(int unitId) const;
    // Caller MUST establish current LOS (or own/allied ownership) first.
    int GetVisibleWeaponReload(int unitId,int weaponId) const;
    bool IsActiveSensor(int unitId) const; // own/allied or current LOS only

private:
	const struct SSkirmishAICallback* sAICallback;
	int skirmishAIId;
};

} /* namespace circuit */

#endif /* SRC_CIRCUIT_SPRING_SPRINGUNIT_H_ */
