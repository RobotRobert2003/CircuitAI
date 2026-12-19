#include "terrain/WaterBasin.h"

#include <cassert>
#include <vector>

int main()
{
	{
		std::vector<int> bodies={0, -1, -1, -1};
		const std::vector<float> height={-8.f, -3.f, -2.f, 1.f};
		circuit::water::AttachShallow(bodies,height,4,1,2.f);
		assert((bodies == std::vector<int>{0, 0, 0, -1}));
	}
	{
		std::vector<int> bodies={-1, -1, -1, -1};
		const std::vector<float> height={-3.f, -3.f, -3.f, -3.f};
		circuit::water::AttachShallow(bodies,height,2,2,2.f);
		assert((bodies == std::vector<int>{-1, -1, -1, -1}));
	}
	{
		std::vector<int> bodies={0, -1, -1, -1, 7};
		const std::vector<float> height={-8.f, -3.f, -3.f, -3.f, -8.f};
		circuit::water::AttachShallow(bodies,height,5,1,2.f);
		assert(bodies[0] == 0 && bodies[4] == 7);
		assert(bodies[1] >= 0 && bodies[2] >= 0 && bodies[3] >= 0);
		assert((bodies[2] == bodies[1] || bodies[2] == bodies[3]));
	}
	return 0;
}
