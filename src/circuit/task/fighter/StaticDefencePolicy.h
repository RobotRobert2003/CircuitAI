#ifndef SRC_CIRCUIT_TASK_FIGHTER_STATICDEFENCEPOLICY_H_
#define SRC_CIRCUIT_TASK_FIGHTER_STATICDEFENCEPOLICY_H_

#include <algorithm>
#include <cmath>

namespace circuit::static_defence {

inline bool RequiresPack(float ownShortestRange, float staticRange,
	int liveShips, int minimumShips, float rangeMargin)
{
	if (minimumShips <= 0 || liveShips >= minimumShips
		|| !std::isfinite(ownShortestRange) || !std::isfinite(staticRange)
		|| !std::isfinite(rangeMargin)) return false;
	return ownShortestRange <= staticRange + std::max(0.f, rangeMargin);
}

inline bool AttackPackReady(int liveShips, int minimumShips)
{
	return minimumShips <= 0 || liveShips >= minimumShips;
}

} // namespace circuit::static_defence

#endif // SRC_CIRCUIT_TASK_FIGHTER_STATICDEFENCEPOLICY_H_
