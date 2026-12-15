#ifndef SRC_CIRCUIT_CONTROL_KERNEL_NAVALLANE_H_
#define SRC_CIRCUIT_CONTROL_KERNEL_NAVALLANE_H_

#include <algorithm>
#include <cstddef>
#include <vector>

namespace circuit::naval_lane {

template <typename Point, typename DistanceSquared>
std::size_t NextWaypointIndex(
	const std::vector<Point>& route,
	const Point& current,
	std::size_t previous,
	float minimumLeg,
	DistanceSquared distanceSquared)
{
	if (route.empty()) return 0;
	const std::size_t last = route.size() - 1;
	std::size_t nearest = std::min(previous, last);
	float nearestDistance = distanceSquared(route[nearest], current);
	for (std::size_t i = nearest + 1; i < route.size(); ++i) {
		const float distance = distanceSquared(route[i], current);
		if (distance < nearestDistance) {
			nearest = i;
			nearestDistance = distance;
		}
	}
	const float squaredMinimum = minimumLeg * minimumLeg;
	for (std::size_t i = nearest; i < route.size(); ++i) {
		if (distanceSquared(route[i], current) >= squaredMinimum) return i;
	}
	return last;
}

}  // namespace circuit::naval_lane

#endif
