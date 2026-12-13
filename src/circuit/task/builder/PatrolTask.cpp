/*
 * PatrolTask.cpp
 *
 *  Created on: Dec 15, 2025
 *      Author: rlcevg
 */

#include "task/builder/PatrolTask.h"
#include "unit/CircuitUnit.h"
#include "unit/CircuitDef.h"
#include "module/TaskModule.h"
#include "CircuitAI.h"
#include "unit/action/DGunAction.h"
//#include "unit/action/CaptureAction.h"
#include "util/Utils.h"
#include "util/Defines.h"

namespace circuit {

using namespace springai;

CBPatrolTask::CBPatrolTask(ITaskModule* mgr, Priority priority,
						   const AIFloat3& position,
						   int timeout)
		: IPatrolTask(mgr, priority, position, timeout)
{
}

CBPatrolTask::~CBPatrolTask()
{
}

void CBPatrolTask::AssignTo(CCircuitUnit* unit)
{
	IPatrolTask::AssignTo(unit);

	if (unit->HasDGun()) {
		const float range = std::max(unit->GetDGunRange(), unit->GetCircuitDef()->GetLosRadius());
		unit->PushDGunAct(new CDGunAction(unit, range));
	}
//	if (unit->GetCircuitDef()->IsAbleToCapture()) {
//		unit->PushBack(new CCaptureAction(unit, 500.f));
//	}
}

void CBPatrolTask::OnUnitIdle(CCircuitUnit* unit)
{
	// Owner 2026-12-12 (King's Assault, AI 14 + 15 rez bots "switching orders"): the
	// fallback patrol is on the bot's own spot, the engine ends it at once, and every
	// idle re-issued it (replays: 3 PATROLs 0.1-0.3 s apart, then a new pick, again).
	// A rez bot already at its patrol point holds until the 5 s timeout re-tasks it.
	// A patrol that leads somewhere (out of a keep-out) is re-issued as before.
	if (unit->GetCircuitDef()->IsAbleToResurrect()
		&& (unit->GetPos(manager->GetCircuit()->GetLastFrame()).SqDistance2D(position) < SQUARE(96.f)))
	{
		return;
	}
	IPatrolTask::OnUnitIdle(unit);
}

} /* namespace circuit */
