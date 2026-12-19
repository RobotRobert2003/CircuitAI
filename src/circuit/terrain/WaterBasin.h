#pragma once

#include <cstddef>
#include <queue>
#include <vector>

namespace circuit::water {

// Extend existing deep-water labels through connected shallows without
// merging two independently labelled deep components.
inline void AttachShallow(std::vector<int>& bodies, const std::vector<float>& maxHeight,
	int width, int height, float shallowDepth)
{
	if (width <= 0 || height <= 0
		|| bodies.size() != static_cast<std::size_t>(width) * static_cast<std::size_t>(height)
		|| maxHeight.size() != bodies.size()) return;
	std::queue<std::size_t> queue;
	for (std::size_t c = 0; c < bodies.size(); ++c) if (bodies[c] >= 0) queue.push(c);
	while (!queue.empty()) {
		const std::size_t c = queue.front();
		queue.pop();
		const int x = static_cast<int>(c) % width;
		const int z = static_cast<int>(c) / width;
		const int dx[4] = {1, -1, 0, 0};
		const int dz[4] = {0, 0, 1, -1};
		for (int k = 0; k < 4; ++k) {
			const int nx = x + dx[k], nz = z + dz[k];
			if (nx < 0 || nz < 0 || nx >= width || nz >= height) continue;
			const std::size_t n = static_cast<std::size_t>(nz) * width + nx;
			if (bodies[n] >= 0 || maxHeight[n] > -shallowDepth) continue;
			bodies[n] = bodies[c];
			queue.push(n);
		}
	}
}

}  // namespace circuit::water
