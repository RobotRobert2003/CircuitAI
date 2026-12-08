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
#include "spring/SpringMap.h"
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
constexpr int STAND_DIRS=12;            // standing spots tried round a candidate site
constexpr float STAND_SHARE=.6f;         // ... at this share of the builder's reach
constexpr float STAND_REACH=.9f;         // 3D distance to the site within this share of the reach
constexpr float STAND_WALK=24.f;         // the builder walks to within this of the spot
constexpr float EDGE_MARGIN=40.f;        // candidates at least this far from the map edges
// Owner 2026-12-08 (All That Glitters, Rattlesnake #6018): the sector test passed a rock pillar top the engine refuses
// for the gun's footprint/slope; the build order then slid 260 elmos down to low ground. Candidates take the engine
// test; a refused one snaps to the nearest legal spot within SNAP_RADIUS that stays within SNAP_DROP of its height
// and at or above the ring's need.
constexpr float SNAP_RADIUS=48.f;
constexpr float SNAP_DROP=24.f;

template<class OnMap>
bool StandingSpot(CTerrainManager* terrain, const terrain::SAreaData* area, CCircuitUnit* builder,
	const AIFloat3& site, float reach, const OnMap& onMap)
{
	const float d = reach * STAND_SHARE;
	for (int i = 0; i < STAND_DIRS; ++i) {
		const float a = TAU * float(i) / float(STAND_DIRS);
		AIFloat3 p(site.x + d * std::cos(a), 0.f, site.z + d * std::sin(a));
		if (!onMap(p)) continue;
		p.y = area->GetElevationAt(p.x, p.z);
		const float dy = p.y - site.y;
		if (d * d + dy * dy > SQUARE(reach * STAND_REACH)) continue;
		if (terrain->CanReachAtSafe(builder, p, STAND_WALK)) return true;
	}
	return false;
}
}

AIFloat3 HighGroundSite(CCircuitAI* ai, CCircuitDef* def, const AIFloat3& site,
	CCircuitUnit* builder, const AIFloat3& forward, float radius, float minGain, float maxForward, AIFloat3* airOnly,
	float airForward, float airPrefer, float farRadius, float farGain)
{
	if (airOnly != nullptr) *airOnly = AIFloat3(-1.f, 0.f, -1.f);
	// Owner 2026-12-04: weigh air-only high ground against the ground pick (see HighGround.h)
	const bool prefer = airPrefer >= 0.f;
	AIFloat3 airLocal(-1.f, 0.f, -1.f);
	AIFloat3* air = (airOnly != nullptr) ? airOnly : (prefer ? &airLocal : nullptr);
	const float airLimit = (prefer && airForward > maxForward) ? airForward : maxForward;
	if (ai == nullptr || def == nullptr || builder == nullptr || radius < RING_STEP) return site;
	CTerrainManager* terrain = ai->GetTerrainManager();
	const auto* area = terrain->GetAreaData();
	if (area == nullptr) return site;
	const float width = float(CTerrainManager::GetTerrainWidth()), height = float(CTerrainManager::GetTerrainHeight());
	const auto onMap = [&](const AIFloat3& p) { return p.x >= 0.f && p.z >= 0.f && p.x < width && p.z < height; };
	if (!onMap(site)) return site;
	const float base = area->GetElevationAt(site.x, site.z);
	const float forwardLength = std::sqrt(forward.x * forward.x + forward.z * forward.z);
	struct Sample { AIFloat3 pos; float height; float distance; bool ahead; float need; };
	std::vector<Sample> samples;
	const float outer = std::max(radius, farRadius);  // owner 2026-12-04: adjacent plateaus past `radius`
	for (float r = RING_STEP; r <= outer + 1.f; r += RING_STEP) {
		const float need = base + minGain + ((r > radius + 1.f) ? std::max(0.f, farGain) : 0.f);
		const int count = std::max(6, int(std::ceil(TAU * r / RING_STEP)));
		for (int i = 0; i < count; ++i) {
			const float a = TAU * float(i) / float(count);
			AIFloat3 p(site.x + r * std::cos(a), 0.f, site.z + r * std::sin(a));
			if (!onMap(p)) continue;
			// Owner 2026-12-04: Glitters test asks at x=2 and x=32 were "never placed": keep the footprint on the map
			if (p.x < EDGE_MARGIN || p.z < EDGE_MARGIN || p.x > width - EDGE_MARGIN || p.z > height - EDGE_MARGIN) continue;
			const float along = (forwardLength > .1f)
				? ((p.x - site.x) * forward.x + (p.z - site.z) * forward.z) / forwardLength : 0.f;
			if (along > airLimit) continue;
			p.y = area->GetElevationAt(p.x, p.z);
			if (p.y < need) continue;
			samples.push_back({p, p.y, r, along > maxForward, need});  // ahead: an air-only sample
		}
	}
	if (samples.empty()) return site;
	std::sort(samples.begin(), samples.end(), [](const Sample& a, const Sample& b) {
		return a.height != b.height ? a.height > b.height : a.distance < b.distance; });
	CEconomyManager* economy = ai->GetEconomyManager();
	const bool siteClear = economy->EnemyPorcClearance(site) >= 0.f;
	const float reach = builder->GetCircuitDef()->GetBuildDistance();
	int checked = 0, checkedAhead = 0;  // separate budgets: air-only samples ahead never crowd out ground picks
	CMap* map = ai->GetMap();
	for (auto& s : samples) {
		if (s.ahead) { if (++checkedAhead > CHECKED_MAX) continue; }
		else if (++checked > CHECKED_MAX) break;
		if (!terrain->CanBeBuiltAtSafe(def, s.pos)) continue;
		if ((map != nullptr) && !map->IsPossibleToBuildAt(def->GetDef(), s.pos, UNIT_NO_FACING)) {
			AIFloat3 snap = terrain->FindBuildSite(def, s.pos, SNAP_RADIUS, 0);
			if (!onMap(snap) || snap.x < EDGE_MARGIN || snap.z < EDGE_MARGIN) continue;
			snap.y = area->GetElevationAt(snap.x, snap.z);
			if (snap.y < s.need || snap.y < s.height - SNAP_DROP) continue;
			if (!map->IsPossibleToBuildAt(def->GetDef(), snap, UNIT_NO_FACING)) continue;
			s.pos = snap;
		}
		if (siteClear && economy->EnemyPorcClearance(s.pos) < 0.f) continue;
		if (economy->EnemyPorcClearance(builder, s.pos) < 0.f) continue;  // a porc-guarded vehicle drops it (DropIfPorc)
		// Owner 2026-12-01: the builder needs a standing spot it can walk to with the site within its build
		// distance in 3D (a plateau's foot is often far below its top). STAND_DIRS points at STAND_SHARE of the
		// reach round the site; the first walkable one wins.
		if (!StandingSpot(terrain, area, builder, s.pos, reach, onMap)) {
			if ((air != nullptr) && (air->x < 0.f)) *air = s.pos;  // the highest a builder cannot reach on foot
			continue;
		}
		if (s.ahead) continue;  // reachable on foot but past maxForward: neither a ground nor an air site
		// Owner 2026-12-04: much higher ground only air reaches beats a lower ground spot: the caller asks AIR.
		if (prefer && (air != nullptr) && (air->x >= 0.f) && (air->y >= s.pos.y + airPrefer)) return site;
		return s.pos;
	}
	return site;
}

} // namespace circuit
