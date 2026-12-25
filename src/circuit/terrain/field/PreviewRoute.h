#pragma once

#include "terrain/field/FieldCorridors.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <span>
#include <vector>

namespace circuit::field {

struct PreviewPoint {
	int x, z;
};

struct PreviewTerrain {
	std::span<const float> slopes, heights;
	int slopeStride, heightStride, movement;

	bool operator()(int x, int z) const {
		const auto i = static_cast<std::size_t>(z) * slopeStride + x;
		if (i >= slopes.size()) return false;
		float highest = -std::numeric_limits<float>::infinity();
		for (int dz = 0; dz < 2; ++dz) for (int dx = 0; dx < 2; ++dx) {
			const auto j = static_cast<std::size_t>(2 * z + dz) * heightStride + 2 * x + dx;
			if (j >= heights.size()) return false;
			const float elevation = heights[j];
			if (!std::isfinite(elevation) || (movement == field::C_VEH && elevation < 0.f)) return false;
			highest = std::max(highest, elevation);
		}
		// Mixed shoreline cells must still pass the hover slope test.
		if (movement == field::C_SHIP) return highest <= -field::kShipDepth;
		if (movement == field::C_HOVER) return highest < 0.f || slopes[i] <= field::kSlopeHover;
		return movement == field::C_VEH && slopes[i] <= field::kSlopeTank;
	}
};

// A centre every 32 elmos. Each step sweeps overlapping 16-elmo terrain
// samples; both orthogonal neighbours must also clear a diagonal. No line
// smoothing: only collinear steps can be removed from the wire geometry.
template<class Pass>
std::vector<PreviewPoint> PreviewRoute(int width, int height, PreviewPoint from,
		PreviewPoint target, int radius, int snap, Pass pass)
{
	constexpr int step = 32;
	const int w = width / step, h = height / step;
	if (w <= 0 || h <= 0 || w > std::numeric_limits<int>::max() / h ||
			radius < 16 || radius > 128 || snap < 0 || snap > 4096) return {};
	const auto point = [w](int i) { return PreviewPoint{(i % w) * step + 16, (i / w) * step + 16}; };
	const auto distance = [](PreviewPoint a, PreviewPoint b) {
		const double x = double(a.x) - b.x, z = double(a.z) - b.z;
		return x * x + z * z;
	};
	// Scratch is query-local, O(grid cells); each footprint is tested once.
	// Exhaust the reachable component only if the target cell is inaccessible.
	constexpr int unknown = -3, blocked = -2, open = -1;
	std::vector<int> parent(w * h, unknown);
	const int extent = ((radius + 15) / 16) * 16;
	auto clear = [&](int i) {
		if (parent[i] != unknown) return parent[i] != blocked;
		const auto p = point(i);
		parent[i] = blocked;
		if (p.x < extent || p.z < extent || p.x > width - extent || p.z > height - extent) return false;
		for (int z = -extent; z < extent; z += 16)
			for (int x = -extent; x < extent; x += 16)
				if (!pass((p.x + x) / 16, (p.z + z) / 16)) return false;
		parent[i] = open;
		return true;
	};
	int start = -1;
	double nearest = double(snap) * snap;
	for (int z = std::max(0, (from.z - snap) / step); z <= std::min(h - 1, (from.z + snap) / step); ++z) {
		for (int x = std::max(0, (from.x - snap) / step); x <= std::min(w - 1, (from.x + snap) / step); ++x) {
			const int i = z * w + x;
			const double d = distance(point(i), from);
			if (d <= nearest && clear(i)) { nearest = d; start = i; }
		}
	}
	if (start < 0) return {};
	int best = start;
	nearest = distance(point(start), target);
	std::vector<int> queue{start};
	parent[start] = start;
	constexpr std::array<PreviewPoint, 8> moves = {{{1,0}, {-1,0}, {0,1}, {0,-1}, {1,1}, {1,-1}, {-1,1}, {-1,-1}}};
	for (std::size_t head = 0; head < queue.size(); ++head) {
		const int i = queue[head];
		const auto p = point(i);
		const double d = distance(p, target);
		if (d < nearest) { nearest = d; best = i; }
		if (p.x / step == target.x / step && p.z / step == target.z / step) break;
		for (const auto delta : moves) {
			const int x = i % w + delta.x, z = i / w + delta.z;
			if (x < 0 || x >= w || z < 0 || z >= h) continue;
			const int j = z * w + x;
			if (parent[j] >= 0 || !clear(j)) continue;
			if (delta.x && delta.z && (!clear(i + delta.x) || !clear(i + delta.z * w))) continue;
			parent[j] = i;
			queue.push_back(j);
		}
	}
	std::vector<PreviewPoint> result;
	int previous = 0;
	for (int i = best; i != start; i = parent[i]) {
		const int direction = i - parent[i];
		if (direction != previous) result.push_back(point(i));
		previous = direction;
	}
	result.push_back(point(start));
	std::reverse(result.begin(), result.end());
	return result;
}

} // namespace circuit::field
