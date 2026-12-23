/*
 * ArtyField.h
 *
 * Owner 2026-12-19 (artyfield): "make a new cached overlook of the battlefield that artillery units can
 * search as to units in range ... the emphasis is elimination of any kind of loop through all units for
 * artillery units". The LRPC path (CSuperTask::Update) reads the ally team's K-means enemy groups, rebuilt
 * on a timer and shared; those are at most 32 centroids, too coarse for artillery ranges. This is the
 * artillery equivalent: one snapshot of the ally team's enemy units, rebuilt at most every `interval`
 * frames (artillery_snipe.field_rebuild_frames) by the first query after it went stale, and shared by
 * every allied AI's artillery, ranged hulls and launchers.
 *
 * One pass over the ally team's enemy units per rebuild fills:
 *  - three uniform grids (CELL elmos): STATIC (identified non-mobile), GROUND (mobile, and unidentified
 *    dots near the ground) and AIR (aircraft, and dots more than 100 elmos above the ground);
 *  - per cell the largest weapon reach against land (hazard) of its entries, the long ones (> LONG_HAZARD)
 *    kept apart in a short list, so a hazard test looks only at cells it can be inside of;
 *  - id-ordered lists: identified statics, identified mobiles, and per unit def;
 *  - a moving flag per entry: its position against its position at the previous rebuild.
 * Entries are kept in ascending id order, so every candidate list comes back in id order, the order of
 * CCircuitAI::EnemyInfos (a std::map): a scan that replaces a full loop over it visits the same records in
 * the same order, minus the ones too far away to pass its own range test.
 *
 * Staleness contract. A stored position is at most `interval` frames old: a window query grows each layer's
 * radius by the largest distance any unit of that layer has moved from its stored place since the rebuild
 * (recorded by the one writer of an enemy's position, CEnemyUnit::UpdateInRadarData, into the manager's
 * per-layer maximum: exact, and it covers the 10-frame staggered refresh and radar error jumps that a
 * speed x age bound missed), so every unit that can be in range now is a candidate. Nothing moved: no pad.
 * Units registered or identified since the rebuild are in the manager's fresh
 * list (CEnemyManager::GetArtyFresh) and are added to every query. Only membership comes from the snapshot:
 * the caller resolves each id and checks every live state (LOS, radar, hidden, dead, dying, being built,
 * ghost gone) and the live position for the final distance, exactly as the old loop did.
 *
 * Ownership: CAllyTeam owns one (GetArtyField). Entries hold ids and def ids, never pointers, so an
 * authority change (defs re-pointed) or a freed unit cannot leave a dangling read. Engine callback thread
 * only. Memory O(E + cells), reused between rebuilds. Cost: O(E log E) per rebuild (the id sort) shared by
 * the ally team, then O(cells in the window + candidates) per query.
 *
 * Layout (v2, from the first profile: a window query on a vector-of-vectors grid cost 20 to 40 us whenever it was
 * the first of a frame, all of it cache misses on cell headers and on the entries they pointed at). Each layer is
 * now one packed array of 16-byte items (x, z, hazard, id) ordered by cell, row-major, with one offset per cell:
 * a query reads one contiguous run of items per grid row, clipped to the circle, and never follows a pointer.
 */

#ifndef SRC_CIRCUIT_UNIT_ENEMY_ARTYFIELD_H_
#define SRC_CIRCUIT_UNIT_ENEMY_ARTYFIELD_H_

#include "util/ArtySampler.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <set>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace circuit {

class CCircuitAI;

class CArtyField final {
public:
	static constexpr float CELL = 256.f;
	static constexpr float LONG_HAZARD = 1200.f;  // hazards beyond this reach go to the long list
	static constexpr float STILL_ELMOS = 8.f;     // moved less than this since the last rebuild: still

	enum Layer : uint8_t { STATIC = 1, GROUND = 2, AIR = 4, MOBILE = GROUND | AIR, ALL = STATIC | GROUND | AIR };
	enum Flag : uint8_t { F_MOVING = 1, F_DOT = 2, F_NEW = 4 };

	struct Entry {
		int id = -1;
		int defId = -1;      // -1: unidentified radar dot at the rebuild
		float x = 0.f, z = 0.f;
		float hazard = 0.f;  // weapon reach against land (HasSurfToLand), 0 none
		uint8_t layer = GROUND;
		uint8_t flags = 0;
	};

	// Rebuild when the snapshot is `interval` frames old (or the fresh list overflowed). Every query path
	// calls this first; the first caller of a stale frame pays the rebuild.
	void Refresh(CCircuitAI* circuit, int frame, int interval);

	// Ids (ascending, unique) of every entry of `layers` whose stored position is within `radius` (+ the
	// layer's staleness pad) of (x, z), plus every fresh id. The caller applies its exact test.
	void Near(float x, float z, float radius, uint8_t layers, std::vector<int>& out) const;

	// Ids (ascending) of every entry of `layers`, map-wide (no spatial bound), plus fresh ids.
	void All(uint8_t layers, std::vector<int>& out) const;

	// Ids (ascending, unique) of the entries whose def is in a or in *b (b null: none), plus fresh ids.
	template <class SetA, class SetB> void ByDefSets(const SetA& a, const SetB* b, std::vector<int>& out) const {
		out.clear();
		for (int d : a) AppendDef(d, out);
		if (b != nullptr) for (int d : *b) AppendDef(d, out);
		AppendFresh(out);
		SortUnique(out);
	}

	// Appends the ids (ascending per def; not sorted across defs, no fresh ids) of every identified def for which
	// pred(defId) holds. O(distinct defs + ids appended).
	template <class Pred> void DefsIf(Pred&& pred, std::vector<int>& out) const {
		for (const auto& kv : byDef) {
			if (!kv.second.empty() && pred(kv.first)) out.insert(out.end(), kv.second.begin(), kv.second.end());
		}
	}

	// Calls test(id) for every entry whose stored hazard disc (reach + margin + pad) holds (x, z), and for
	// every fresh id, until test returns true. The caller re-checks with live data.
	template <class F> bool AnyHazard(float x, float z, float margin, F&& test) const;

	// Nearest-first walk over `layers`: visit(ids of one ring of cells, lower bound of the distance of any
	// of them) until visit returns false. Fresh ids come with the first ring.
	template <class F> void Rings(float x, float z, uint8_t layers, F&& visit) const;

	const Entry* Find(int id) const;
	float Pad(uint8_t layer) const { return pad[(layer == STATIC) ? 0 : ((layer == AIR) ? 2 : 1)]; }  // staleness pad of a layer now
	int GetBuiltFrame() const { return builtFrame; }
	size_t Size() const { return entries.size(); }

	// Stats for the profiler lines.
	struct Stats {
		uint64_t rebuilds = 0, rebuildNs = 0, entries = 0, statics = 0, ground = 0, air = 0, moving = 0, fresh = 0;
		uint64_t nearCalls = 0, nearOut = 0, hazardCalls = 0, hazardTests = 0;
	};
	mutable Stats stats;

private:
	struct Item {  // cell-ordered copy of an entry, all a window scan reads
		float x, z;
		float hazard;
		int id;
	};
	struct LongItem {
		float x, z;
		float hazard;
		int id;
		uint8_t layer;
	};
	struct Grid {
		int cols = 0, rows = 0;
		std::vector<uint32_t> start;    // cols * rows + 1 offsets into items (cell b: [start[b], start[b + 1]))
		std::vector<Item> items;        // by cell, row-major; ascending id inside a cell
		std::vector<float> cellHazard;  // largest short hazard in the cell, 0 none
		std::vector<float> rowHazard;   // largest short hazard in the row, 0 none
		float maxHazard = 0.f;          // largest short hazard in the grid
		int Cell(float v, int n) const {
			if (!(v >= 0.f)) return 0;
			const int k = int(v / CELL);
			return (k >= n) ? (n - 1) : k;
		}
		int CellOf(float x, float z) const { return Cell(z, rows) * cols + Cell(x, cols); }
		// Distance (per axis) from a map-clamped query coordinate to cell or row band c. Positions beyond the map are
		// stored in the border cells; clamping the query into the map keeps this a lower bound of the true distance.
		static float Gap(float q, int c) {
			const float lo = c * CELL, hi = lo + CELL;
			return (q < lo) ? (lo - q) : ((q > hi) ? (q - hi) : 0.f);
		}
		float ClampX(float x) const { return std::clamp(x, 0.f, cols * CELL); }
		float ClampZ(float z) const { return std::clamp(z, 0.f, rows * CELL); }
	};
	void Build(Grid& g, uint8_t layer, int cols, int rows);
	const Grid& GridOf(uint8_t layer) const { return (layer == STATIC) ? statics : ((layer == AIR) ? air : ground); }
	void AppendFresh(std::vector<int>& out) const { out.insert(out.end(), fresh.begin(), fresh.end()); }
	void AppendDef(int d, std::vector<int>& out) const {
		auto it = byDef.find(d);
		if (it != byDef.end()) out.insert(out.end(), it->second.begin(), it->second.end());
	}
	static void SortUnique(std::vector<int>& v) { std::sort(v.begin(), v.end()); v.erase(std::unique(v.begin(), v.end()), v.end()); }

	std::vector<Entry> entries, prevEntries;     // ascending id
	std::vector<int> staticIds, mobileIds;       // identified, ascending id
	std::unordered_map<int, std::vector<int>> byDef;  // def id -> ids ascending
	std::vector<LongItem> longHazards;           // entries with hazard > LONG_HAZARD
	std::vector<uint32_t> cursor;                // Build scratch
	std::vector<int> fresh;                      // ids registered / identified since the rebuild (copied at Refresh)
	Grid statics, ground, air;
	float pad[3] = {0.f, 0.f, 0.f};              // per layer, set by Refresh from the manager's moved maximum
	float padSq[3] = {0.f, 0.f, 0.f};            // the moved maximum each pad was taken from
	int builtFrame = -1000000;
	int nowFrame = 0;
	int statsFlush = 0;
};

template <class F> bool CArtyField::AnyHazard(float x, float z, float margin, F&& test) const
{
	++stats.hazardCalls;
	for (int id : fresh) {
		++stats.hazardTests;
		if (test(id)) return true;
	}
	for (const LongItem& e : longHazards) {
		const float rr = e.hazard + margin + Pad(e.layer);
		if ((x - e.x) * (x - e.x) + (z - e.z) * (z - e.z) >= rr * rr) continue;
		++stats.hazardTests;
		if (test(e.id)) return true;
	}
	for (uint8_t layer : {STATIC, GROUND, AIR}) {
		const Grid& g = GridOf(layer);
		if (g.maxHazard <= 0.f) continue;  // no short hazard on this layer
		const float extra = margin + Pad(layer);
		const float reach = g.maxHazard + extra;
		const float qx = g.ClampX(x), qz = g.ClampZ(z);
		const int x0 = g.Cell(x - reach, g.cols), x1 = g.Cell(x + reach, g.cols);
		const int z0 = g.Cell(z - reach, g.rows), z1 = g.Cell(z + reach, g.rows);
		for (int cz = z0; cz <= z1; ++cz) {
			const float rh = g.rowHazard[cz];
			if (rh <= 0.f) continue;
			const float dz = Grid::Gap(qz, cz);
			if (dz >= rh + extra) continue;
			const int base = cz * g.cols;
			for (int cx = x0; cx <= x1; ++cx) {
				const float ch = g.cellHazard[base + cx];
				if (ch <= 0.f) continue;
				const float dx = Grid::Gap(qx, cx);
				const float edge = ch + extra;
				if (dx * dx + dz * dz >= edge * edge) continue;
				const Item* it = g.items.data() + g.start[base + cx];
				const Item* const end = g.items.data() + g.start[base + cx + 1];
				for (; it != end; ++it) {
					if ((it->hazard <= 0.f) || (it->hazard > LONG_HAZARD)) continue;
					const float rr = it->hazard + extra;
					if ((x - it->x) * (x - it->x) + (z - it->z) * (z - it->z) >= rr * rr) continue;
					++stats.hazardTests;
					if (test(it->id)) return true;
				}
			}
		}
	}
	return false;
}

template <class F> void CArtyField::Rings(float x, float z, uint8_t layers, F&& visit) const
{
	std::vector<int> ring;
	ring.reserve(64);
	ring.insert(ring.end(), fresh.begin(), fresh.end());
	std::vector<int> freshSorted;  // a fresh id comes once (ring 0), not again from its cell
	if (!fresh.empty()) {
		freshSorted.assign(fresh.begin(), fresh.end());
		SortUnique(freshSorted);
	}
	int maxK = 0;
	for (uint8_t layer : {STATIC, GROUND, AIR}) {
		if ((layers & layer) == 0) continue;
		const Grid& g = GridOf(layer);
		maxK = std::max(maxK, std::max(g.cols, g.rows));
	}
	for (int k = 0; k <= maxK; ++k) {
		float lb = std::max(0, k - 1) * CELL;
		for (uint8_t layer : {STATIC, GROUND, AIR}) {
			if ((layers & layer) == 0) continue;
			const Grid& g = GridOf(layer);
			if ((g.cols <= 0) || g.items.empty()) continue;
			const int cx0 = g.Cell(x, g.cols), cz0 = g.Cell(z, g.rows);
			// the cells [xa, xb] of row cz: one contiguous run of items
			auto addRun = [&](int cz, int xa, int xb) {
				if ((cz < 0) || (cz >= g.rows)) return;
				xa = std::max(xa, 0);
				xb = std::min(xb, g.cols - 1);
				if (xa > xb) return;
				const Item* it = g.items.data() + g.start[cz * g.cols + xa];
				const Item* const end = g.items.data() + g.start[cz * g.cols + xb + 1];
				for (; it != end; ++it) {
					if (freshSorted.empty() || !std::binary_search(freshSorted.begin(), freshSorted.end(), it->id)) ring.push_back(it->id);
				}
			};
			if (k == 0) {
				addRun(cz0, cx0, cx0);
			} else {
				addRun(cz0 - k, cx0 - k, cx0 + k);
				addRun(cz0 + k, cx0 - k, cx0 + k);
				for (int dz = -(k - 1); dz <= k - 1; ++dz) {
					addRun(cz0 + dz, cx0 - k, cx0 - k);
					addRun(cz0 + dz, cx0 + k, cx0 + k);
				}
			}
		}
		// a layer's stored positions are up to its pad off (a structure too: a radar-only one wobbles)
		float pad = 0.f;
		if (layers & STATIC) pad = std::max(pad, Pad(STATIC));
		if (layers & GROUND) pad = std::max(pad, Pad(GROUND));
		if (layers & AIR) pad = std::max(pad, Pad(AIR));
		lb = std::max(0.f, lb - pad);
		SortUnique(ring);
		if (!visit(ring, lb)) return;
		ring.clear();
	}
}

/*
 * Profiler and verify hooks (owner 2026-12-19: "custom CPU and hooks ... act like a CPU profiler"). Process-wide
 * counters per call site, written by every AI of the process (one engine thread). Off unless asked:
 *  CIRCUIT_ARTY_FIELD=0    the old full loops only (A/B with one DLL); default: the field.
 *  CIRCUIT_ARTY_PROFILE=1  time every site (steady_clock) and log "[ArtyProf]" lines each game minute.
 *  CIRCUIT_ARTY_VERIFY=1   run the field scan AND the old loop on the same inputs, time both, count the
 *                          calls whose answers differ (the field's answer is used); implies PROFILE.
 */
namespace artyprof {

enum Site : int {
	STATIC_IN_RANGE, PORC_FIRST, RADAR_DOT, REAL_UNSAFE, HOLD_MOVE, APPROACH, GHOST_FIRE, DOUBLE_HEAVY,
	PRIORITY, CALL_COMM, SLOW_PICK, STAGE0_THREATS, STAGE0_CANDS, SNIPE_HAZARDS, PREP_PORC, FIND_TARGET,
	PATH_TARGETS, RANGED_MARCH, RANGED_GHOST,
	// whole-function totals (active implementation; both in verify mode)
	TOTAL_EXECUTE, TOTAL_SNIPE_STEP, TOTAL_GHOST_STEP, FIELD_REBUILD,
	SITE_COUNT
};
const char* SiteName(int s);

// maxNs / slow*: the longest single call and the calls of 1 ms or more (new implementation; a pre-empted thread
// shows up here, the timer is wall clock), so a total can be read with and without them.
// cyc / oldCyc: CPU cycles the thread really ran inside the scope (ThreadCycles; no waiting in it). They include
// most of the two counter reads of a scope, which Flush measures and prints ([ArtyProfCal] scopeCpuNs).
struct SiteStat { uint64_t calls = 0, ns = 0, oldNs = 0, verified = 0, differ = 0, maxNs = 0, slowCalls = 0, slowNs = 0, cyc = 0, oldCyc = 0; };

bool UseField();    // false: legacy loops only
bool Verify();      // both, compare
bool Profiling();   // timing on

extern std::array<SiteStat, SITE_COUNT> stats;
extern int nextFlush;

using Clock = std::chrono::steady_clock;
inline uint64_t NsSince(Clock::time_point t) {
	return uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now() - t).count());
}

// Times its scope into stats[site].ns (or oldNs when `old`), when profiling.
struct Scope {
	Scope(int s, bool old = false) : site(s), isOld(old), on(Profiling()) {
		if (!on) return;
		prev = samplerSite;  // the sampling profiler tags its samples with the innermost scope
		samplerSite = s + (old ? int(SITE_COUNT) : 0);
		c0 = ThreadCycles();
		t0 = Clock::now();
	}
	~Scope() {
		if (!on) return;
		samplerSite = prev;
		const uint64_t ns = NsSince(t0);
		const uint64_t cyc = ThreadCycles() - c0;
		SiteStat& st = stats[site];
		if (isOld) { st.oldNs += ns; st.oldCyc += cyc; return; }
		st.ns += ns;
		st.cyc += cyc;
		++st.calls;
		if (ns > st.maxNs) st.maxNs = ns;
		if (ns >= 1000000u) { ++st.slowCalls; st.slowNs += ns; }
	}
	int site; bool isOld; bool on; int prev = -1; uint64_t c0 = 0; Clock::time_point t0;
};

extern int frameNow;  // the last frame any AI ticked the profiler or refreshed a field
// Verify mode: keeps the site and frame of the first differing answers of the minute; Flush prints them ([ArtyDiff]).
void NoteDiff(int site);
inline void Compare(int site, bool same) { ++stats[site].verified; if (!same) { ++stats[site].differ; NoteDiff(site); } }

// Logs and resets the counters once per game minute (any AI of the process may print).
void Flush(CCircuitAI* circuit, int frame);
// Calls Flush when a minute has passed; every artillery Execute calls it (the legacy mode never touches the field).
inline void Tick(CCircuitAI* circuit, int frame) { frameNow = frame; if (Profiling() && (frame >= nextFlush)) Flush(circuit, frame); }

}  // namespace artyprof

}  // namespace circuit

#endif  // SRC_CIRCUIT_UNIT_ENEMY_ARTYFIELD_H_
