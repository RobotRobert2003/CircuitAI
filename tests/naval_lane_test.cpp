#include <cassert>
#include <cmath>
#include <vector>

#include "circuit/control/kernel/NavalLane.h"

struct Point {
	float x;
	float z;
};

static float DistanceSquared(const Point& a, const Point& b)
{
	const float x = a.x - b.x;
	const float z = a.z - b.z;
	return x * x + z * z;
}

int main()
{
	const std::vector<Point> route = {{0, 0}, {100, 0}, {200, 0}, {1000, 0}, {2000, 0}};
	assert(circuit::naval_lane::NextWaypointIndex(
		route, {900, 0}, 0, 600, DistanceSquared) == 4);
	assert(circuit::naval_lane::NextWaypointIndex(
		route, {1100, 0}, 2, 600, DistanceSquared) == 4);
	assert(circuit::naval_lane::NextWaypointIndex(
		route, {2050, 0}, 3, 600, DistanceSquared) == 4);
	return 0;
}
