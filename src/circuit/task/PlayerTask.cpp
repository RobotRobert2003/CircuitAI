/*
 * PlayerTask.cpp
 *
 *  Created on: Feb 3, 2015
 *      Author: rlcevg
 */

#include "task/PlayerTask.h"
#include "unit/CircuitUnit.h"
#include "util/Utils.h"
#include "unit/RouteLimit.h"
#include "module/TaskModule.h"
#include "CircuitAI.h"
#include "spring/SpringUnit.h"
#include "AISCommands.h"
#include <algorithm>
#include <climits>

namespace circuit {

CPlayerTask::CPlayerTask(ITaskModule* mgr)
		: IUnitTask(mgr, Priority::HIGH, Type::PLAYER, -1)
{
}

CPlayerTask::~CPlayerTask()
{
}

void CPlayerTask::Start(CCircuitUnit* unit)
{
}

void CPlayerTask::Update()
{
}

void CPlayerTask::OnUnitIdle(CCircuitUnit* unit)
{
	SendOrderRoute(unit);  // mass mode: the rest of its one-shot route
}

bool CPlayerTask::SendOrderRoute(CCircuitUnit* unit)
{
	if (unit == nullptr || unit->orderRoute.empty() || unit->GetUnit() == nullptr || unit->GetManager() == nullptr) return false;
	auto& route = unit->orderRoute;
	const size_t count = std::min(route.size(), size_t(MAX_MOVE_WAYPOINTS));
	TRY_UNIT(unit->GetManager()->GetCircuit(), unit,
		for (size_t i = 0; i < count; ++i) {
			const short options = (i == 0) ? 0 : UNIT_COMMAND_OPTION_SHIFT_KEY;
			if (unit->orderFight) unit->GetUnit()->Fight(route[i], options, INT_MAX);
			else unit->GetUnit()->MoveTo(route[i], options, INT_MAX);
		}
	)
	route.erase(route.begin(), route.begin() + count);
	return true;
}

void CPlayerTask::OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
}

void CPlayerTask::OnUnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	RemoveAssignee(unit);
}

} // namespace circuit
