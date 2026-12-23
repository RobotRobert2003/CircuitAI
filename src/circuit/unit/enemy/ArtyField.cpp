/*
 * ArtyField.cpp
 *
 * See ArtyField.h for the contract (owner 2026-12-19, artyfield).
 */

#include "unit/enemy/ArtyField.h"
#include "unit/enemy/EnemyManager.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/CircuitDef.h"
#include "terrain/TerrainManager.h"
#include "CircuitAI.h"
#include "Log.h"  // circuit->LOG
#include "util/Defines.h"

#include "spring/SpringMap.h"

#include <cstdlib>
#include <cstring>

namespace circuit {

using namespace springai;

// Counting sort of the layer's entries into cell order (stable: ascending id inside a cell). O(entries + cells).
void CArtyField::Build(Grid& g, uint8_t layer, int cols, int rows)
{
	g.cols = cols;
	g.rows = rows;
	const size_t n = size_t(cols) * rows;
	g.start.assign(n + 1, 0u);
	g.cellHazard.assign(n, 0.f);
	g.rowHazard.assign(size_t(rows), 0.f);
	g.maxHazard = 0.f;
	for (const Entry& en : entries) {
		if (en.layer == layer) ++g.start[g.CellOf(en.x, en.z) + 1];
	}
	for (size_t b = 0; b < n; ++b) g.start[b + 1] += g.start[b];
	g.items.resize(g.start[n]);
	cursor.assign(g.start.begin(), g.start.end() - 1);
	for (const Entry& en : entries) {
		if (en.layer != layer) continue;
		const int b = g.CellOf(en.x, en.z);
		g.items[cursor[b]++] = Item{en.x, en.z, en.hazard, en.id};
		if ((en.hazard > 0.f) && (en.hazard <= LONG_HAZARD)) {
			g.cellHazard[b] = std::max(g.cellHazard[b], en.hazard);
			g.rowHazard[b / cols] = std::max(g.rowHazard[b / cols], en.hazard);
			g.maxHazard = std::max(g.maxHazard, en.hazard);
		}
	}
}

void CArtyField::Refresh(CCircuitAI* circuit, int frame, int interval)
{
	nowFrame = frame;
	artyprof::frameNow = frame;
	CEnemyManager* enemyMgr = circuit->GetEnemyManager();
	if (artyprof::Profiling()) {
		if (frame >= artyprof::nextFlush) artyprof::Flush(circuit, frame);
		if (frame >= statsFlush) {
			const int minute = frame / (FRAMES_PER_SEC * 60);
			if (statsFlush > 0) {
				const double rb = (stats.rebuilds > 0) ? double(stats.rebuilds) : 1.0;
				circuit->LOG("[ArtyField] min=%d ally=%i rebuilds=%llu rebuildMs=%.3f avgEntries=%.0f static=%.0f ground=%.0f air=%.0f"
						" moving=%.0f near=%llu avgNearOut=%.1f hazard=%llu avgHazardTests=%.1f",
						minute, circuit->GetAllyTeamId(), (unsigned long long)stats.rebuilds, stats.rebuildNs / 1e6,
						stats.entries / rb, stats.statics / rb, stats.ground / rb, stats.air / rb, stats.moving / rb,
						(unsigned long long)stats.nearCalls, (stats.nearCalls > 0) ? double(stats.nearOut) / stats.nearCalls : 0.0,
						(unsigned long long)stats.hazardCalls, (stats.hazardCalls > 0) ? double(stats.hazardTests) / stats.hazardCalls : 0.0);
			}
			stats = Stats();
			statsFlush = (minute + 1) * FRAMES_PER_SEC * 60;
		}
	}
	const bool stale = (frame - builtFrame >= std::max(1, interval)) || (frame < builtFrame) || enemyMgr->ArtyFreshOverflow();
	if (!stale) {
		const std::vector<int>& src = enemyMgr->GetArtyFresh();
		if (src.size() != fresh.size()) fresh.assign(src.begin(), src.end());  // append-only between rebuilds
		for (int i = 0; i < 3; ++i) {
			const float m = enemyMgr->GetArtyMovedSq(i);
			if (m != padSq[i]) {
				padSq[i] = m;
				pad[i] = std::sqrt(m) + 0.5f;
			}
		}
		return;
	}

	artyprof::Scope prof(artyprof::FIELD_REBUILD);
	const auto t0 = artyprof::Clock::now();
	builtFrame = frame;
	prevEntries.swap(entries);
	entries.clear();
	const CEnemyManager::EnemyUnits& units = enemyMgr->GetEnemyUnits();
	entries.reserve(units.size());
	CMap* map = circuit->GetMap();
	for (const auto& kv : units) {
		CEnemyUnit* e = kv.second;
		if (e == nullptr) continue;
		Entry en;
		en.id = kv.first;
		const CCircuitDef* d = e->GetCircuitDef();
		const AIFloat3& p = e->GetPos();
		en.x = p.x;
		en.z = p.z;
		if (d != nullptr) {
			en.defId = d->GetId();
			en.hazard = d->HasSurfToLand() ? std::max(0.f, d->GetMaxRange(CCircuitDef::RangeType::LAND)) : 0.f;
			en.layer = !d->IsMobile() ? STATIC : (d->IsAbleToFly() ? AIR : GROUND);
		} else {
			en.flags |= F_DOT;
			en.layer = (p.y > std::max(0.f, map->GetElevationAt(p.x, p.z)) + 100.f) ? AIR : GROUND;
		}
		e->SetArtySnap(en.x, en.z, (en.layer == STATIC) ? 0 : ((en.layer == AIR) ? 2 : 1));
		entries.push_back(en);
	}
	std::sort(entries.begin(), entries.end(), [](const Entry& a, const Entry& b) { return a.id < b.id; });

	// moving flag: the same id's position at the previous rebuild (both lists ascending)
	uint64_t moving = 0;
	{
		size_t j = 0;
		for (Entry& en : entries) {
			while ((j < prevEntries.size()) && (prevEntries[j].id < en.id)) ++j;
			if ((j < prevEntries.size()) && (prevEntries[j].id == en.id)) {
				const float dx = en.x - prevEntries[j].x, dz = en.z - prevEntries[j].z;
				if (dx * dx + dz * dz > STILL_ELMOS * STILL_ELMOS) en.flags |= F_MOVING;
			} else {
				en.flags |= F_NEW;
			}
			if (en.flags & F_MOVING) ++moving;
		}
	}

	const int cols = std::max(1, int(std::ceil(float(CTerrainManager::GetTerrainWidth()) / CELL)));
	const int rows = std::max(1, int(std::ceil(float(CTerrainManager::GetTerrainHeight()) / CELL)));
	Build(statics, STATIC, cols, rows);
	Build(ground, GROUND, cols, rows);
	Build(air, AIR, cols, rows);
	staticIds.clear();
	mobileIds.clear();
	longHazards.clear();
	for (auto& kv : byDef) kv.second.clear();
	uint64_t nStatic = 0, nGround = 0, nAir = 0;
	for (const Entry& en : entries) {
		if (en.hazard > LONG_HAZARD) longHazards.push_back(LongItem{en.x, en.z, en.hazard, en.id, en.layer});
		if (en.defId >= 0) {
			((en.layer == STATIC) ? staticIds : mobileIds).push_back(en.id);
			byDef[en.defId].push_back(en.id);
		}
		if (en.layer == STATIC) ++nStatic; else if (en.layer == AIR) ++nAir; else ++nGround;
	}
	enemyMgr->ClearArtyFresh();
	fresh.clear();
	enemyMgr->ClearArtyMoved();
	for (int i = 0; i < 3; ++i) pad[i] = padSq[i] = 0.f;

	++stats.rebuilds;
	stats.rebuildNs += artyprof::NsSince(t0);
	stats.entries += entries.size();
	stats.statics += nStatic;
	stats.ground += nGround;
	stats.air += nAir;
	stats.moving += moving;
}

void CArtyField::Near(float x, float z, float radius, uint8_t layers, std::vector<int>& out) const
{
	out.clear();
	++stats.nearCalls;
	AppendFresh(out);
	for (uint8_t layer : {STATIC, GROUND, AIR}) {
		if ((layers & layer) == 0) continue;
		const Grid& g = GridOf(layer);
		if (g.items.empty()) continue;
		const float r = std::max(0.f, radius) + Pad(layer);
		const float rr = r * r;
		const float qz = g.ClampZ(z);
		const int z0 = g.Cell(z - r, g.rows), z1 = g.Cell(z + r, g.rows);
		const Item* const items = g.items.data();
		for (int cz = z0; cz <= z1; ++cz) {
			// the row's chord of the circle: one contiguous run of items
			const float dz = Grid::Gap(qz, cz);
			const float half2 = rr - dz * dz;
			if (half2 < 0.f) continue;
			const float half = std::sqrt(half2);
			const int base = cz * g.cols;
			const Item* it = items + g.start[base + g.Cell(x - half, g.cols)];
			const Item* const end = items + g.start[base + g.Cell(x + half, g.cols) + 1];
			for (; it != end; ++it) {
				if ((x - it->x) * (x - it->x) + (z - it->z) * (z - it->z) <= rr) out.push_back(it->id);
			}
		}
	}
	SortUnique(out);
	stats.nearOut += out.size();
}

void CArtyField::All(uint8_t layers, std::vector<int>& out) const
{
	out.clear();
	AppendFresh(out);
	if ((layers & ALL) == ALL) {
		for (const Entry& e : entries) out.push_back(e.id);
	} else if (layers == STATIC) {
		out.insert(out.end(), staticIds.begin(), staticIds.end());  // every STATIC entry is identified
	} else {
		for (const Entry& e : entries) {
			if (e.layer & layers) out.push_back(e.id);
		}
	}
	SortUnique(out);
}

const CArtyField::Entry* CArtyField::Find(int id) const
{
	auto it = std::lower_bound(entries.begin(), entries.end(), id, [](const Entry& e, int v) { return e.id < v; });
	return ((it != entries.end()) && (it->id == id)) ? &*it : nullptr;
}

namespace artyprof {

std::array<SiteStat, SITE_COUNT> stats;
int nextFlush = 0;
int frameNow = 0;

namespace {
struct SDiffNote { int site, frame; };
std::vector<SDiffNote> diffNotes;
}

void NoteDiff(int site)
{
	if (diffNotes.size() < 32) diffNotes.push_back(SDiffNote{site, frameNow});
}

static bool EnvOn(const char* name)
{
	const char* v = std::getenv(name);
	return (v != nullptr) && (v[0] != '\0') && (std::strcmp(v, "0") != 0);
}

bool UseField()
{
	static const bool on = []() {
		const char* v = std::getenv("CIRCUIT_ARTY_FIELD");
		return !((v != nullptr) && (std::strcmp(v, "0") == 0));
	}();
	return on;
}

bool Verify()
{
	static const bool on = EnvOn("CIRCUIT_ARTY_VERIFY");
	return on;
}

bool Profiling()
{
	static const bool on = EnvOn("CIRCUIT_ARTY_PROFILE") || Verify();
	return on;
}

const char* SiteName(int s)
{
	static const char* names[SITE_COUNT] = {
		"static_in_range", "porc_first", "radar_dot", "real_unsafe", "hold_move", "approach", "ghost_fire", "double_heavy",
		"priority", "call_comm", "slow_pick", "stage0_threats", "stage0_cands", "snipe_hazards", "prep_porc", "find_target",
		"path_targets", "ranged_march", "ranged_ghost",
		"total_execute", "total_snipe_step", "total_ghost_step", "field_rebuild",
	};
	return ((s >= 0) && (s < SITE_COUNT)) ? names[s] : "?";
}

void Flush(CCircuitAI* circuit, int frame)
{
	const double cpm = CyclesPerMs();  // 0 on the first call (starts the calibration) and off Windows
	if ((nextFlush > 0) && (cpm > 0.0)) {
		// what one empty scope adds to a site's CPU figure (the two counter reads)
		static double scopeCpuNs = -1.0;
		if (scopeCpuNs < 0.0) {
			uint64_t sum = 0;
			for (int i = 0; i < 2000; ++i) { const uint64_t c = ThreadCycles(); (void)Clock::now(); (void)Clock::now(); sum += ThreadCycles() - c; }
			scopeCpuNs = double(sum) / 2000.0 / cpm * 1e6;
		}
		circuit->LOG("[ArtyProfCal] min=%d cyclesPerMs=%.0f scopeCpuNs=%.1f", frame / (FRAMES_PER_SEC * 60), cpm, scopeCpuNs);
	}
	if (nextFlush > 0) {
		const int minute = frame / (FRAMES_PER_SEC * 60);
		const char* mode = Verify() ? "verify" : (UseField() ? "field" : "legacy");
		const double perMs = (cpm > 0.0) ? cpm : 1e30;
		for (int s = 0; s < SITE_COUNT; ++s) {
			const SiteStat& st = stats[s];
			if ((st.calls == 0) && (st.oldNs == 0)) continue;
			circuit->LOG("[ArtyProf] min=%d mode=%s site=%s calls=%llu ms=%.3f oldMs=%.3f verified=%llu differ=%llu maxMs=%.3f slow=%llu slowMs=%.3f cpuMs=%.3f oldCpuMs=%.3f",
					minute, mode, SiteName(s), (unsigned long long)st.calls, st.ns / 1e6, st.oldNs / 1e6,
					(unsigned long long)st.verified, (unsigned long long)st.differ,
					st.maxNs / 1e6, (unsigned long long)st.slowCalls, st.slowNs / 1e6,
					double(st.cyc) / perMs, double(st.oldCyc) / perMs);
		}
	}
	for (const SDiffNote& d : diffNotes) circuit->LOG("[ArtyDiff] site=%s frame=%d", SiteName(d.site), d.frame);
	diffNotes.clear();
	stats = std::array<SiteStat, SITE_COUNT>();
	nextFlush = (frame / (FRAMES_PER_SEC * 60) + 1) * FRAMES_PER_SEC * 60;
}

}  // namespace artyprof

}  // namespace circuit
