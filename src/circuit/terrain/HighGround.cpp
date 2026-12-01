/*
 * HighGround.cpp
 *
 * Owner 2026-11-30: see HighGround.h.
 */

#include "terrain/HighGround.h"
#include "terrain/TerrainManager.h"
#include "terrain/TerrainData.h"
#include "module/EconomyManager.h"
#include "unit/CircuitDef.h"
#include "unit/CircuitUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace circuit {

using springai::AIFloat3;

namespace {
constexpr float RING_STEP=48.f;      // elmos between rings and between samples round a ring
constexpr int CHECKED_MAX=8;         // highest samples given the engine checks
constexpr float TAU=6.28318530718f;
}

AIFloat3 HighGroundSite(CCircuitAI* ai, CCircuitDef* def, const AIFloat3& site,
	CCircuitUnit* builder, const AIFloat3& forward, float radius, float minGain, float maxForward)
{
	if (ai == nullptr || def == nullptr || builder == nullptr || radius < RING_STEP) return site;
	CTerrainManager* terrain = ai->GetTerrainManager();
	const auto* area = terrain->GetAreaData();
	if (area == nullptr) return site;
	const float width = float(CTerrainManager::GetTerrainWidth()), height = float(CTerrainManager::GetTerrainHeight());
	const auto onMap = [&](const AIFloat3& p) { return p.x >= 0.f && p.z >= 0.f && p.x < width && p.z < height; };
	if (!onMap(site)) return site;
	const float base = area->GetElevationAt(site.x, site.z);
	const float forwardLength = std::sqrt(forward.x * forward.x + forward.z * forward.z);
	struct Sample { AIFloat3 pos; float height; float distance; };
	std::vector<Sample> samples;
	for (float r = RING_STEP; r <= radius + 1.f; r += RING_STEP) {
		const int count = std::max(6, int(std::ceil(TAU * r / RING_STEP)));
		for (int i = 0; i < count; ++i) {
			const float a = TAU * float(i) / float(count);
			AIFloat3 p(site.x + r * std::cos(a), 0.f, site.z + r * std::sin(a));
			if (!onMap(p)) continue;
			if (forwardLength > .1f
				&& ((p.x - site.x) * forward.x + (p.z - site.z) * forward.z) / forwardLength > maxForward) continue;
			p.y = area->GetElevationAt(p.x, p.z);
			if (p.y < base + minGain) continue;
			samples.push_back({p, p.y, r});
		}
	}
	if (samples.empty()) return site;
	std::sort(samples.begin(), samples.end(), [](const Sample& a, const Sample& b) {
		return a.height != b.height ? a.height > b.height : a.distance < b.distance; });
	CEconomyManager* economy = ai->GetEconomyManager();
	const bool siteClear = economy->EnemyPorcClearance(site) >= 0.f;
	const float reach = builder->GetCircuitDef()->GetBuildDistance();
	int checked = 0;
	for (const auto& s : samples) {
		if (++checked > CHECKED_MAX) break;
		if (!terrain->CanBeBuiltAtSafe(def, s.pos)) continue;
		if (siteClear && economy->EnemyPorcClearance(s.pos) < 0.f) continue;
		if (economy->EnemyPorcClearance(builder, s.pos) < 0.f) continue;  // a porc-guarded vehicle drops it (DropIfPorc)
		if (!terrain->CanReachAtSafe(builder, s.pos, reach)) continue;
		return s.pos;
	}
	return site;
}

} // namespace circuit
