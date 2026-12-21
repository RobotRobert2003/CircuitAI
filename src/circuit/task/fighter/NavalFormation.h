#ifndef SRC_CIRCUIT_TASK_FIGHTER_NAVALFORMATION_H_
#define SRC_CIRCUIT_TASK_FIGHTER_NAVALFORMATION_H_

#include <algorithm>
#include <cmath>

namespace circuit::naval_formation {

struct SSlot {
	float across;
	float behind;
};

inline int Columns(int members, int maximumColumns)
{
	return std::clamp(members, 1, std::max(1, maximumColumns));
}

inline SSlot Slot(int index, int members, int maximumColumns,
	float laneSpacing, float rowSpacing)
{
	const int columns = Columns(members, maximumColumns);
	const int row = index / columns;
	const int rowMembers = std::min(columns, members - row * columns);
	const float column = float(index % columns);
	return {
		(column - float(rowMembers - 1) * 0.5f) * laneSpacing,
		float(row) * rowSpacing
	};
}

inline float AdvanceFraction(float distance, float maximumLeg)
{
	return maximumLeg>0.f && std::isfinite(distance) && distance>maximumLeg
		? maximumLeg/distance : 1.f;
}

inline bool ScriptOwnsCohesion(int columns, bool homeValid, float localRadius)
{
	return columns>0 || (homeValid && std::isfinite(localRadius) && localRadius>0.f);
}

} // namespace circuit::naval_formation

#endif // SRC_CIRCUIT_TASK_FIGHTER_NAVALFORMATION_H_
