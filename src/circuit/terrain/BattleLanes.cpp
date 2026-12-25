/*
 * BattleLanes.cpp
 *
 * D-127: lanes between both teams' start positions, per movement class
 * (doc/roles/tech-lanes.md). Passability is the engine's own test, computed
 * once in field::FinePassability (D-358) at 16 elmos and downsampled here: the
 * slope map (1 - cos(angle)) against each BAR movedef class's maxslope, and
 * the depth limits (gamedata/movedefs.lua):
 *   land (tanks, TANK2..HTANK4)      27 deg -> 0.109, wade 20
 *   bot (BOT2..HBOT7)                54 deg -> 0.412, wade 20
 *   amphibious (ABOT3, ATANK3, ...)  54 deg on land, any water
 *   hover (HOVER2..HHOVER4)          33 deg -> 0.161 on land, any water
 *   all-terrain (TBOT3, HTBOT6)      90 deg, wade 20
 *   naval (BOAT3..5)                 8 deep
 *   air                              everywhere; cost rises with enemy AA
 * For each class, least capable first, a Dijkstra from every enemy start to
 * all cells; from each of our team's starts, the path to the nearest enemy
 * start; repeated with the used cells penalised for alternatives. A path that
 * runs mostly within the merge radius of a lane already found joins it, so a
 * lane is kept under the least capable class that can use it: an all-terrain
 * lane is one only spiders and all-terrain bots can take.
 */

#include "terrain/BattleAnalysis.h"
#include "terrain/TerrainManager.h"
#include "terrain/TerrainData.h"
#include "terrain/TerrainCorridor.h"
#include "terrain/LaneRaster.h"
#include "terrain/field/PreviewRoute.h"
#include "terrain/FieldService.h"
#include "terrain/field/FieldCorridors.h"
#include "util/GameAttribute.h"
#include "unit/CircuitDef.h"
#include "unit/ally/AllyUnit.h"
#include "unit/ally/AllyTeam.h"
#include "control/service/CombatSnapshot.h"
#include "Unit.h"
#include <sstream>
#include "spring/SpringCallback.h"
#include "UnitDef.h"
#include "MoveData.h"
#include "map/ThreatMap.h"
#include "resource/MetalManager.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "util/Performance.h"
#include "spring/SpringMap.h"

#include "Log.h"
#include "scheduler/Scheduler.h"
#include <chrono>
#include <algorithm>
#include <functional>
#include <limits>
#include <cmath>
#include <exception>

#include <algorithm>
#include <cmath>
#include <limits>
#include <queue>
#include <map>

namespace circuit {

using namespace springai;

static const int NB[8][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {1, -1}, {-1, 1}, {-1, -1}};

// D-358: the slope and depth limits live in terrain/field/FieldCorridors.h
// (field::kSlopeTank..kSubDepth); this file reads passability through
// field::FinePassability and never the slope map for that purpose.


namespace {
using LaneClock = std::chrono::steady_clock;
double LaneMilliseconds(LaneClock::time_point start) {
    return std::chrono::duration<double, std::milli>(LaneClock::now()-start).count();
}
float LaneFinite(float v, float fallback, float lo, float hi) {
    return std::isfinite(v) ? std::clamp(v, lo, hi) : fallback;
}
}

lane::Request CBattleAnalysis::CaptureLaneRequest(int alternatives, float mergeRadius, float threatWeight,
        float specialistBias, float highGroundRise, float highGroundDetour, int highGroundRoutes)
{
    // Engine access is confined to this main-thread boundary. Terrain is built
    // once per AI and shared by its jobs; dynamic threats and endpoints are
    // copied per request, never shared across teams with different knowledge.
    EnsureGrid();
    BuildWater();
    if (!laneTerrain) {
        auto snapshot = std::make_shared<lane::Terrain>();
        snapshot->gw = gw; snapshot->gh = gh; snapshot->cellSize = cellSize;
        snapshot->height = height; snapshot->surfaceSlope = surfaceSlope; snapshot->body8 = body8;
        for (int c = 0; c < _LANE_CLASSES_; ++c) snapshot->pass[c] = pass[c];
        laneTerrain = std::move(snapshot);
    }
    lane::Request r;
    r.settings = laneSettings;
    r.alternatives = std::clamp(alternatives, 1, 8);
    r.highGroundRoutes = std::clamp(highGroundRoutes, 0, 16);
    r.mergeRadius = LaneFinite(mergeRadius, 450.f, 0.f, 4096.f);
    r.threatWeight = LaneFinite(threatWeight, 1.f, 0.f, 100.f);
    r.specialistBias = LaneFinite(specialistBias, 1.f, 1.f, 8.f);
    r.highGroundRise = LaneFinite(highGroundRise, 128.f, 0.f, 8192.f);
    r.highGroundDetour = LaneFinite(highGroundDetour, 3.f, 1.f, 16.f);
    auto copyEnds = [](const std::vector<AIFloat3>& input, std::vector<lane::Point>& output) {
        output.reserve(input.size());
        for (const auto& p : input) if (std::isfinite(p.x) && std::isfinite(p.z)) output.emplace_back(p.x,p.y,p.z);
    };
    copyEnds(allyEnds, r.allyEnds); copyEnds(enemyEnds, r.enemyEnds);
    r.airThreat.resize(height.size()); r.surfThreat.resize(height.size());
    const CThreatMap* threat = circuit->GetThreatMap();
    for (int c = 0; c < gw*gh; ++c) {
        const auto p = CellPos(c);
        r.airThreat[c] = LaneFinite(threat->GetAirThreatAtPos(p), 0.f, 0.f, 1e9f);
        r.surfThreat[c] = LaneFinite(threat->GetSurfThreatAtPos(p), 0.f, 0.f, 1e9f);
    }
    return r;
}

bool CBattleAnalysis::StartLaneAnalysis(bool background, int alternatives, float mergeRadius, float threatWeight,
        float specialistBias, float highGroundRise, float highGroundDetour, int highGroundRoutes)
{
    const auto token = laneJobs.Begin();
    if (token == 0) return false; // coalesce, including while a cancelled worker winds down
    const auto begin = LaneClock::now();
    try {
        auto request = CaptureLaneRequest(alternatives,mergeRadius,threatWeight,specialistBias,
            highGroundRise,highGroundDetour,highGroundRoutes);
        const double captureMs = LaneMilliseconds(begin);
        laneCancel = std::make_shared<std::atomic<bool>>(false);
        // Never capture this or circuit on a worker. Immutable snapshot ownership
        // outlives teardown; the weak AI owner is locked ONLY by main completion.
        // The scheduler's finish queue is the happens-before handoff for results.
        struct Result {
            std::vector<lane::Route> routes;
            std::uint64_t searches = 0, expanded = 0, fingerprint = 0;
            double queueMs = 0, solveMs = 0;
            std::exception_ptr error;
        };
        auto result = std::make_shared<Result>();
        // Allocate the return callback on main as well. Even an allocation
        // failure inside the solver is caught; nothing escapes the worker entry.
        auto complete = CScheduler::GameJob([owner = weak_from_this(), token, cancel = laneCancel,
                                            result, captureMs, background]() {
            const auto self = owner.lock();
            if (!self || !self->laneJobs.Finish(token)) return;
            self->laneCancel.reset();
            if (cancel->load(std::memory_order_relaxed)) return;
            if (result->error) {
                try { std::rethrow_exception(result->error); }
                catch (const std::exception& e) { self->circuit->LOG("LANES: worker failed: %s", e.what()); }
                catch (...) { self->circuit->LOG("LANES: worker failed: unknown exception"); }
                return; // retain last good lanes; script observes failed completion
            }
            const auto publish = LaneClock::now();
            self->lanes.swap(result->routes); // complete generation; readers run only on main
            ++self->laneRevision;
            self->circuit->LOG("LANE_PERF team=%i revision=%i mode=%s cells=%i lanes=%i snapshot_ms=%.3f queue_ms=%.3f solve_ms=%.3f publish_ms=%.3f searches=%llu expanded=%llu fingerprint=%llu",
                self->circuit->GetTeamId(), self->laneRevision, background ? "worker" : "sync", self->gw*self->gh,
                int(self->lanes.size()), captureMs, result->queueMs, result->solveMs, LaneMilliseconds(publish),
                static_cast<unsigned long long>(result->searches), static_cast<unsigned long long>(result->expanded),
                static_cast<unsigned long long>(result->fingerprint));
        });
        auto work = [terrain = laneTerrain, request = std::move(request), cancel = laneCancel,
                     result, complete, queued = LaneClock::now()]() -> std::shared_ptr<IMainJob> {
            result->queueMs = LaneMilliseconds(queued);
            const auto start = LaneClock::now();
            try {
                lane::Solver solver(*terrain, request.settings, cancel.get());
                result->routes = solver.Run(request);
                result->searches = solver.Searches(); result->expanded = solver.Expanded();
                result->fingerprint = lane::Fingerprint(result->routes);
            } catch (...) {
                result->error = std::current_exception(); // includes cooperative cancellation
            }
            result->solveMs = LaneMilliseconds(start);
            return complete;
        };
        if (background) circuit->GetScheduler()->RunBackgroundJob(CScheduler::WorkJob(std::move(work)), "lanes");
        else work()->Run(); // profiling/reference mode uses exactly the same solver and publication
        return true;
    } catch (const std::exception& e) {
        laneJobs.Finish(token);
        circuit->LOG("LANES: snapshot failed: %s", e.what());
    } catch (...) {
        laneJobs.Finish(token);
        circuit->LOG("LANES: snapshot failed: unknown exception");
    }
    return false;
}

bool CBattleAnalysis::RequestLanes(int alternatives, float mergeRadius, float threatWeight, float specialistBias,
        float highGroundRise, float highGroundDetour, int highGroundRoutes)
{
    return StartLaneAnalysis(true, alternatives, mergeRadius, threatWeight, specialistBias,
        highGroundRise, highGroundDetour, highGroundRoutes);
}
int CBattleAnalysis::AnalyseLanes(int alternatives, float mergeRadius, float threatWeight, float specialistBias,
        float highGroundRise, float highGroundDetour, int highGroundRoutes)
{
    StartLaneAnalysis(false, alternatives, mergeRadius, threatWeight, specialistBias,
        highGroundRise, highGroundDetour, highGroundRoutes);
    return GetLaneCount();
}
void CBattleAnalysis::EndLanePostprocess()
{
    circuit->LOG("LANE_POST team=%i revision=%i main_ms=%.3f", circuit->GetTeamId(), laneRevision,
        LaneMilliseconds(lanePostStart));
}
void CBattleAnalysis::CancelLaneRequest()
{
    laneJobs.Invalidate();
    if (laneCancel) laneCancel->store(true, std::memory_order_relaxed);
}

void CBattleAnalysis::BuildPass()
{
	// D-358: one definition of passability. The 16-elmo per-class raster comes
	// from field::FinePassability (the function the field's corridor planner
	// runs on the same engine maps); this 64-elmo lane cell is open when half
	// of its 16 fine cells are, the rule D-127 chose so a narrow ramp survives
	// the downsample. surfaceSlope keeps the mean engine slope for the solver's
	// sideways-cliff cost. O(N16) once per AI.
	const size_t N = height.size();
	if (N > static_cast<size_t>(std::numeric_limits<int>::max())) return;
	FloatVec slope;
	circuit->GetMap()->GetSlopeMap(slope);
	const int sw = std::max(1, CTerrainManager::GetTerrainWidth() / 16);
	const int sh = std::max(1, CTerrainManager::GetTerrainHeight() / 16);
	const auto* area = circuit->GetTerrainManager()->GetAreaData();
	const int hw = std::max(1, area->heightMapXSize);
	const int hh = hw > 0 ? int(area->heightMap.size() / hw) : 0;
	field::SFinePass fine;
	field::FinePassability(slope, sw, sh, area->heightMap, hw, hh, circuit->GetGameAttribute()->GetTerrainData().waterIsHarmful, fine);
	const int per = cellSize / 16;   // fine cells a lane cell side
	static const int laneToField[_LANE_CLASSES_] = {field::C_VEH, field::C_BOT, field::C_AMPH, field::C_HOVER, field::C_ALLT, field::C_SHIP, -1};
	for (int k = 0; k < _LANE_CLASSES_; ++k) pass[k].assign(N, 0);
	surfaceSlope.assign(N, 0.f);
	for (size_t c = 0; c < N; ++c) {
		const int cx = c % gw, cz = c / gw;
		int n = 0, ok[_LANE_CLASSES_] = {0, 0, 0, 0, 0, 0, 0};
		for (int z = cz * per; z < (cz + 1) * per && z < sh; ++z) {
			for (int x = cx * per; x < (cx + 1) * per && x < sw; ++x) {
				const size_t i = size_t(z) * sw + x;
				surfaceSlope[c] += std::clamp(i < slope.size() ? slope[i] : 0.f, 0.f, 1.f);
				++n;
				for (int k = 0; k < _LANE_CLASSES_; ++k) {
					if (laneToField[k] >= 0 && fine.Pass(laneToField[k], fine.g.Index(x, z))) ++ok[k];
				}
			}
		}
		n = std::max(1, n);
		surfaceSlope[c] /= n;
		for (int k = 0; k < _LANE_CLASSES_; ++k) pass[k][c] = (ok[k] * 2 >= n);
		pass[L_NAVAL][c] = maxHeight[c] <= -field::kShipDepth;   // the lane grid's own conservative water body rule
		pass[L_AIR][c] = 1;
	}
}

// ---------------------------------------------------------------- corridors (D-358)

constexpr float kSamePointElmos = 1.f;   // D-359: consecutive lane vertices closer than this are one vertex

static std::shared_ptr<const field::SModel> FieldModelOf(CCircuitAI* circuit)
{
	return circuit->GetGameAttribute()->GetFieldService().GetModel();
}

int CBattleAnalysis::CorridorRevision() const
{
	const auto m = FieldModelOf(circuit);
	return m ? int(m->fingerprint % 1000000007ull) + 1 : 0;
}

std::vector<int> CBattleAnalysis::CorridorsForClass(int cls, const AIFloat3& axisFrom, const AIFloat3& axisTo, float minWidth) const
{
	const auto m = FieldModelOf(circuit);
	const int fcls = field::FieldClassOfLane(cls);
	if (!m || fcls < 0 || !std::isfinite(minWidth)) return {};
	return field::CorridorsOrdered(*m, fcls, {axisFrom.x, axisFrom.z}, {axisTo.x, axisTo.z}, std::max(0.f, minWidth));
}

std::vector<AIFloat3> CBattleAnalysis::CorridorCentre(int corridor, const AIFloat3& from, const AIFloat3& to) const
{
	const auto m = FieldModelOf(circuit);
	if (!m || corridor < 0 || corridor >= int(m->corridors.size())) return {};
	const field::SCorridor& c = m->corridors[corridor];
	if (c.centre.size() < 2) return {};
	// D-359: both legs are routed on the field grid to the centre vertex nearest
	// by travel (RouteToCentre), so a lane never joins its corridor across a
	// mesa; the centre is followed between the two vertices reached, from first.
	// Empty when either end cannot reach the corridor: the script then keeps
	// its fallback. Two O(N log N) searches per assignment, not per frame.
	int i0 = -1, i1 = -1;
	const auto legIn = field::RouteToCentre(*m, c.cls, {from.x, from.z}, c, &i0);
	const auto legOut = field::RouteToCentre(*m, c.cls, {to.x, to.z}, c, &i1);
	if (i0 < 0 || i1 < 0) return {};
	std::vector<AIFloat3> out;
	out.reserve(legIn.size() + legOut.size() + c.centre.size() + 2);
	auto push = [&](float x, float z) {
		if (!out.empty() && std::abs(out.back().x - x) < kSamePointElmos && std::abs(out.back().z - z) < kSamePointElmos) return;
		out.emplace_back(x, Height({x, 0.f, z}), z);
	};
	push(from.x, from.z);
	for (const auto& p : legIn) push(p.x, p.z);
	const int step = i1 >= i0 ? 1 : -1;
	for (int i = i0; ; i += step) {
		push(c.centre[(std::size_t)i].x, c.centre[(std::size_t)i].z);
		if (i == i1) break;
	}
	for (auto it = legOut.rbegin(); it != legOut.rend(); ++it) push(it->x, it->z);
	push(to.x, to.z);
	return out;
}

std::vector<AIFloat3> CBattleAnalysis::CorridorLink(int corridor, const AIFloat3& from) const
{
	const auto m = FieldModelOf(circuit);
	if (!m || corridor < 0 || corridor >= int(m->corridors.size())) return {};
	const field::SCorridor& c = m->corridors[corridor];
	if (c.centre.empty() || !std::isfinite(from.x) || !std::isfinite(from.z)) return {};
	int v = -1;
	const auto leg = field::RouteToCentre(*m, c.cls, {from.x, from.z}, c, &v);
	if (v < 0) return {};
	std::vector<AIFloat3> out;
	out.reserve(leg.size() + 2);
	auto push = [&](float x, float z) {
		if (!out.empty() && std::abs(out.back().x - x) < kSamePointElmos && std::abs(out.back().z - z) < kSamePointElmos) return;
		out.emplace_back(x, Height({x, 0.f, z}), z);
	};
	push(from.x, from.z);
	for (const auto& p : leg) push(p.x, p.z);
	push(c.centre[(std::size_t)v].x, c.centre[(std::size_t)v].z);
	return out;
}

bool CBattleAnalysis::CorridorOpen(int cls, const AIFloat3& p) const
{
	const auto m = FieldModelOf(circuit);
	const int fcls = field::FieldClassOfLane(cls);
	if (!m || fcls < 0 || !std::isfinite(p.x) || !std::isfinite(p.z) || m->cell <= 0) return false;
	if (field::CorridorAt(*m, fcls, p.x, p.z, 0) < 0) return false;
	// D-362: strict, every 16-elmo quarter of the cell passable
	const auto& safe = m->clearanceOf[fcls];
	const int cx = std::clamp((int)(p.x / m->cell), 0, m->gw - 1), cz = std::clamp((int)(p.z / m->cell), 0, m->gh - 1);
	const std::size_t i = (std::size_t)cz * m->gw + cx;
	return i < safe.size() && safe[i] > 0;
}

AIFloat3 CBattleAnalysis::CorridorPoint(int corridor, float progress) const
{
	const auto m = FieldModelOf(circuit);
	if (!m || corridor < 0 || corridor >= int(m->corridors.size()) || !std::isfinite(progress)) return AIFloat3(-1.f, 0.f, -1.f);
	const field::SPoint p = field::CorridorPoint(m->corridors[corridor], std::clamp(progress, 0.f, 1.f));
	if (p.x < 0.f) return AIFloat3(-1.f, 0.f, -1.f);
	return AIFloat3(p.x, Height({p.x, 0.f, p.z}), p.z);
}

float CBattleAnalysis::CorridorWidth(int corridor) const
{
	const auto m = FieldModelOf(circuit);
	return (m && corridor >= 0 && corridor < int(m->corridors.size())) ? m->corridors[corridor].narrowest : 0.f;
}

float CBattleAnalysis::CorridorLength(int corridor) const
{
	const auto m = FieldModelOf(circuit);
	return (m && corridor >= 0 && corridor < int(m->corridors.size())) ? m->corridors[corridor].length : 0.f;
}

AIFloat3 CBattleAnalysis::CorridorChoke(int corridor) const
{
	const auto m = FieldModelOf(circuit);
	if (!m || corridor < 0 || corridor >= int(m->corridors.size())) return AIFloat3(-1.f, 0.f, -1.f);
	const field::SPoint p = m->corridors[corridor].choke;
	return AIFloat3(p.x, Height({p.x, 0.f, p.z}), p.z);
}

int CBattleAnalysis::CorridorAtPoint(int cls, const AIFloat3& p) const
{
	const auto m = FieldModelOf(circuit);
	const int fcls = field::FieldClassOfLane(cls);
	if (!m || fcls < 0 || !std::isfinite(p.x) || !std::isfinite(p.z)) return -1;
	return field::CorridorAt(*m, fcls, p.x, p.z);
}

bool CBattleAnalysis::IsPassable(const AIFloat3& pos, int cls) const
{
	if ((cls < 0) || (cls >= _LANE_CLASSES_) || pass[cls].empty()) {
		return false;
	}
	return pass[cls][Cell(pos)];
}

void CBattleAnalysis::LandDistance(const std::vector<AIFloat3>& from, int cls, std::vector<float>& dist) const
{
	dist.clear();
	if (cls < 0 || cls >= _LANE_CLASSES_ || pass[cls].empty() || gw <= 0 || gh <= 0) return;
	const std::vector<char>& p = pass[cls];
	const int N = gw * gh;
	if (int(p.size()) != N) return;
	dist.assign(N, std::numeric_limits<float>::max());
	using QE = std::pair<float, int>;
	std::vector<QE> q;
	const auto push = [&](float d, int c) {
		if (d >= dist[c]) return;
		dist[c] = d; q.emplace_back(d, c); std::push_heap(q.begin(), q.end(), std::greater<QE>());
	};
	for (const AIFloat3& f : from) {
		const int c = Cell(f);
		if (p[c]) { push(0.f, c); continue; }
		// A member on a closed cell (a ramp edge, a shore): the open cells within 2 cells, at their distance.
		const int cx = c % gw, cz = c / gw;
		for (int dz = -2; dz <= 2; ++dz) for (int dx = -2; dx <= 2; ++dx) {
			const int nx = cx + dx, nz = cz + dz;
			if (nx < 0 || nz < 0 || nx >= gw || nz >= gh || !p[nz * gw + nx]) continue;
			push(cellSize * std::sqrt(float(dx * dx + dz * dz)), nz * gw + nx);
		}
	}
	while (!q.empty()) {
		std::pop_heap(q.begin(), q.end(), std::greater<QE>());
		const QE e = q.back(); q.pop_back();
		const int c = e.second;
		if (e.first > dist[c]) continue;
		const int cx = c % gw, cz = c / gw;
		for (const auto& d : NB) {
			const int nx = cx + d[0], nz = cz + d[1];
			if (nx < 0 || nz < 0 || nx >= gw || nz >= gh) continue;
			const int n = nz * gw + nx;
			if (!p[n]) continue;
			if (d[0] != 0 && d[1] != 0 && (!p[cz * gw + nx] || !p[nz * gw + cx])) continue;
			push(e.first + cellSize * ((d[0] != 0 && d[1] != 0) ? 1.4142f : 1.f), n);
		}
	}
}

float CBattleAnalysis::LandDistanceAt(const std::vector<float>& dist, const AIFloat3& pos) const
{
	if (gw <= 0 || int(dist.size()) != gw * gh) return -1.f;
	const int c = Cell(pos);
	if (dist[c] < std::numeric_limits<float>::max()) return dist[c];
	const int cx = c % gw, cz = c / gw;
	float best = -1.f;
	for (int dz = -2; dz <= 2; ++dz) for (int dx = -2; dx <= 2; ++dx) {
		const int nx = cx + dx, nz = cz + dz;
		if (nx < 0 || nz < 0 || nx >= gw || nz >= gh) continue;
		const float v = dist[nz * gw + nx];
		if (v >= std::numeric_limits<float>::max()) continue;
		const float d = v + cellSize * std::sqrt(float(dx * dx + dz * dz));
		if (best < 0.f || d < best) best = d;
	}
	return best;
}

AIFloat3 CBattleAnalysis::LandDescend(const std::vector<float>& dist, const AIFloat3& from, float length) const
{
	const AIFloat3 none(-1.f, 0.f, -1.f);
	constexpr float kUnreached = std::numeric_limits<float>::max();
	if (gw <= 0 || int(dist.size()) != gw * gh) return none;
	int c = Cell(from);
	float walked = 0.f;
	if (dist[c] >= kUnreached) {
		// a start on a closed cell: the open reached cell within 2 cells that is nearest the source
		const int cx = c % gw, cz = c / gw;
		int best = -1; float bestD = kUnreached;
		for (int dz = -2; dz <= 2; ++dz) for (int dx = -2; dx <= 2; ++dx) {
			const int nx = cx + dx, nz = cz + dz;
			if (nx < 0 || nz < 0 || nx >= gw || nz >= gh) continue;
			const float d = dist[nz * gw + nx];
			if (d >= kUnreached) continue;
			const float total = d + cellSize * std::sqrt(float(dx * dx + dz * dz));
			if (total < bestD) { bestD = total; best = nz * gw + nx; }
		}
		if (best < 0) return none;
		walked = cellSize * std::sqrt(float((best % gw - cx) * (best % gw - cx) + (best / gw - cz) * (best / gw - cz)));
		c = best;
	}
	while (walked < length && dist[c] > 0.f) {
		const int cx = c % gw, cz = c / gw;
		int next = -1; float nextD = dist[c];
		for (const auto& d : NB) {
			const int nx = cx + d[0], nz = cz + d[1];
			if (nx < 0 || nz < 0 || nx >= gw || nz >= gh) continue;
			const int n = nz * gw + nx;
			if (dist[n] >= nextD) continue;
			if (d[0] != 0 && d[1] != 0 && (dist[cz * gw + nx] >= kUnreached || dist[nz * gw + cx] >= kUnreached)) continue;
			nextD = dist[n]; next = n;
		}
		if (next < 0) break;
		walked += cellSize * ((next % gw != cx && next / gw != cz) ? 1.4142f : 1.f);
		c = next;
	}
	return CellPos(c);
}

void CBattleAnalysis::Clearance(std::vector<int>& clr, int cls) const
{
    lane::Solver::Clearance(gw, gh, pass[cls], clr);
}

int CBattleAnalysis::GetLaneClass(int i) const { return ((i >= 0) && (i < (int)lanes.size())) ? lanes[i].cls : -1; }
int CBattleAnalysis::GetLaneMask(int i) const { return ((i >= 0) && (i < (int)lanes.size())) ? lanes[i].mask : 0; }
void CBattleAnalysis::SetCliffDescentParams(int approachClass, float minDrop, float maxRun, float minProgress)
{
	laneSettings.cliffApproachClass = (approachClass >= L_LAND && approachClass <= L_BOT) ? approachClass : -1;
	laneSettings.cliffMinDrop = std::isfinite(minDrop) ? std::clamp(minDrop, 64.f, 2000.f) : 256.f;
	laneSettings.cliffMaxRun = std::isfinite(maxRun) ? std::clamp(maxRun, 128.f, 4096.f) : 1600.f;
	laneSettings.cliffMinProgress = std::isfinite(minProgress) ? std::clamp(minProgress, 0.f, 1.f) : 0.6f;
}
void CBattleAnalysis::SetMountainPathParams(float gradeWeight, float peakTolerance)
{
	laneSettings.mountainGradeWeight = std::isfinite(gradeWeight) ? std::clamp(gradeWeight, 0.f, 64.f) : 8.f;
	laneSettings.mountainPeakTolerance = std::isfinite(peakTolerance) ? std::clamp(peakTolerance, 0.f, 1024.f) : 256.f;
}
void CBattleAnalysis::SetMountainShelfParams(float surfaceWeight, float heightWeight)
{
	laneSettings.mountainSurfaceWeight = std::isfinite(surfaceWeight) ? std::clamp(surfaceWeight, 0.f, 64.f) : 12.f;
	laneSettings.mountainHeightWeight = std::isfinite(heightWeight) ? std::clamp(heightWeight, 0.f, 32.f) : 4.f;
}
void CBattleAnalysis::SetCliffPreference(float weight, float qualityTolerance, float heightFraction)
{
	laneSettings.cliffPreference = std::isfinite(weight) ? std::clamp(weight, 0.f, 32.f) : 8.f;
	laneSettings.cliffQualityTolerance = std::isfinite(qualityTolerance) ? std::clamp(qualityTolerance, 0.f, 1.f) : 0.1f;
	laneSettings.cliffHeightFraction = std::isfinite(heightFraction) ? std::clamp(heightFraction, 0.f, 1.f) : 0.5f;
}
AIFloat3 CBattleAnalysis::GetLaneAscent(int i) const
{
	return (i >= 0 && i < int(lanes.size()) && lanes[i].ascent >= 0) ? CellPos(lanes[i].ascent) : AIFloat3(-1.f, 0.f, 0.f);
}
float CBattleAnalysis::GetLaneCliffQuality(int i, int end) const
{
	return (i >= 0 && i < int(lanes.size()) && end >= 0 && end < 2) ? lanes[i].cliffQuality[end] : 0.f;
}
AIFloat3 CBattleAnalysis::GetLaneDescent(int i) const
{
	return (i >= 0 && i < int(lanes.size()) && lanes[i].descent >= 0) ? CellPos(lanes[i].descent) : AIFloat3(-1.f, 0.f, 0.f);
}
float CBattleAnalysis::GetLaneLength(int i) const { return ((i >= 0) && (i < (int)lanes.size())) ? lanes[i].length : 0.f; }
float CBattleAnalysis::GetLaneWidth(int i) const { return ((i >= 0) && (i < (int)lanes.size())) ? lanes[i].width : 0.f; }
float CBattleAnalysis::GetLaneThreat(int i) const { return ((i >= 0) && (i < (int)lanes.size())) ? lanes[i].threat : 0.f; }
float CBattleAnalysis::GetLaneFront(int i) const { return ((i >= 0) && (i < (int)lanes.size())) ? lanes[i].front : -1.f; }
int CBattleAnalysis::GetLaneHeat(int i) const { return ((i >= 0) && (i < (int)lanes.size())) ? lanes[i].heat : 0; }

AIFloat3 CBattleAnalysis::GetLaneChoke(int i) const
{
	return ((i >= 0) && (i < (int)lanes.size())) ? CellPos(lanes[i].choke) : AIFloat3(-1.f, 0.f, 0.f);
}

AIFloat3 CBattleAnalysis::GetLanePoint(int i, float share) const
{
	if ((i < 0) || (i >= (int)lanes.size()) || lanes[i].cells.empty()) {
		return AIFloat3(-1.f, 0.f, 0.f);
	}
	const std::vector<int>& p = lanes[i].cells;
	const float f = std::max(0.f, std::min(1.f, share)) * (p.size() - 1);
	const int a = int(f);
	const int b = std::min((int)p.size() - 1, a + 1);
	const AIFloat3 pa = CellPos(p[a]), pb = CellPos(p[b]);
	const float t = f - a;
	AIFloat3 r(pa.x + (pb.x - pa.x) * t, 0.f, pa.z + (pb.z - pa.z) * t);
	r.y = Height(r);
	return r;
}

std::vector<AIFloat3> CBattleAnalysis::GetPreviewRoute(const AIFloat3& from, const AIFloat3& to,
		int cls, int radius, int snap) const
{
	const auto& terrain = circuit->GetGameAttribute()->GetTerrainData();
	const auto& slopes = terrain.GetSlopeMap();
	const int sw = terrain.GetSlopeMapXSize();
	const auto* area = circuit->GetTerrainManager()->GetAreaData();
	const int width = CTerrainManager::GetTerrainWidth(), depth = CTerrainManager::GetTerrainHeight();
	const auto inside = [width, depth](const AIFloat3& p) {
		return p.x >= 0 && p.z >= 0 && p.x < width && p.z < depth;
	};
	if (!inside(from) || !inside(to) || sw < width / 16 || !area || area->heightMapXSize < width / 8 ||
			(cls != L_HOVER && cls != L_LAND && cls != L_NAVAL)) return {};
	const field::PreviewTerrain passCell{slopes, area->heightMap, sw,
			static_cast<int>(area->heightMapXSize), field::FieldClassOfLane(cls)};
	const auto path = field::PreviewRoute(width, depth, {static_cast<int>(from.x), static_cast<int>(from.z)},
			{static_cast<int>(to.x), static_cast<int>(to.z)}, radius, snap, passCell);
	std::vector<AIFloat3> result;
	result.reserve(path.size());
	for (const auto p : path) result.emplace_back(static_cast<float>(p.x), 0.f, static_cast<float>(p.z));
	return result;
}

std::vector<AIFloat3> CBattleAnalysis::GetTerrainRoute(const AIFloat3& from, const AIFloat3& to,
        int cls, float landCost, float waterCost, float threatWeight, float maxWaterThreat)
{
    EnsureGrid();
    if (!laneTerrain) CaptureLaneRequest(1, 0.f, 0.f, 1.f, 0.f, 1.f, 0);
    if (routeSnapshotTerrain != laneTerrain) {
        routeSnapshotTerrain = laneTerrain;
        for (auto& snapshot : routeSnapshots) { snapshot.version = 0; snapshot.workspace.version = 0; }
        amphRouteWorkspace.version = 0;
    }
    auto& snapshot = routeSnapshots[cls == L_AIR ? 1 : 0];
    auto& threat = cls == L_AMPH ? amphRouteThreat : snapshot.threat;
    const auto version = circuit->GetThreatMap()->GetPublicationVersion();
    if (cls == L_AMPH || snapshot.version != version || threat.size() != height.size()) {
        threat.resize(height.size());
        for (size_t c = 0; c < threat.size(); ++c) {
            const auto p = CellPos(c);
            threat[c] = cls == L_AIR ? AirThreat(p) : (cls == L_AMPH ? AmphThreat(p) : SurfThreat(p));
        }
        if (cls != L_AMPH) snapshot.version = version;
    }
    auto& workspace = cls == L_AMPH ? amphRouteWorkspace : snapshot.workspace;
    const auto cells = lane::Solver(*laneTerrain, laneSettings).PointRoute(
        {from.x, from.y, from.z}, {to.x, to.y, to.z}, cls, threat,
        landCost, waterCost, threatWeight, maxWaterThreat, nullptr, &workspace, cls == L_AMPH ? 0 : version);
    static const bool verify = std::getenv("CIRCUIT_VERIFY_POINT_ROUTES") != nullptr;
    if (verify) {
        Grid fresh(height.size());
        for (size_t c=0; c<fresh.size(); ++c) {
            const auto p=CellPos(c);
            fresh[c]=cls==L_AIR ? AirThreat(p) : cls==L_AMPH ? AmphThreat(p) : SurfThreat(p);
        }
        const auto expected=lane::Solver(*laneTerrain,laneSettings).PointRoute(
            {from.x,from.y,from.z},{to.x,to.y,to.z},cls,fresh,landCost,waterCost,threatWeight,maxWaterThreat);
        if (cells!=expected) circuit->LOG("[INVARIANT] INV-176 published route cache differs from fresh query");
    }
    std::vector<AIFloat3> result;
    result.reserve(cells.size());
    for (int c : cells) { auto p = CellPos(c); p.y = Height(p); result.push_back(p); }
    return result;
}

std::vector<AIFloat3> CBattleAnalysis::GetDistributedRoute(const AIFloat3& from,const AIFloat3& to,
        const AIFloat3& axisFrom,const AIFloat3& axisTo,int cls,float share,int seats,
        float tolerance,float spacingWeight,float resourceWeight,float depthWeight) {
    EnsureGrid();
    if(!laneTerrain) CaptureLaneRequest(1,0.f,0.f,1.f,0.f,1.f,0);
    const auto started=LaneClock::now();
    std::vector<lane::Point> resources;
    constexpr int minimumSpots=2;
    resources.reserve(circuit->GetMetalManager()->GetClusters().size());
    for (const auto& cluster: circuit->GetMetalManager()->GetClusters()) {
        // A lone mex is too weak an objective to bend every strategic SEA lane.
        // The solver receives actual cluster centroids so multi-mex chains still
        // spread lanes through valuable parts of the map.
        if (int(cluster.idxSpots.size())<minimumSpots) continue;
        resources.emplace_back(cluster.weightCentr.x,cluster.weightCentr.y,cluster.weightCentr.z);
    }
    lane::Solver solver(*laneTerrain,laneSettings);
    const auto cells=solver.DistributedRoute({from.x,from.y,from.z},{to.x,to.y,to.z},
        {axisFrom.x,axisFrom.y,axisFrom.z},{axisTo.x,axisTo.y,axisTo.z},cls,share,seats,
        tolerance,spacingWeight,resourceWeight,resources,depthWeight);
    std::vector<AIFloat3> result;result.reserve(cells.size());
    for(int c:cells)result.push_back(CellPos(c));
    circuit->LOG("[CoverageLane] team=%i class=%i share=%.4f seats=%i points=%i solve_ms=%.3f expanded=%llu",
        circuit->GetTeamId(),cls,share,seats,int(cells.size()),LaneMilliseconds(started),static_cast<unsigned long long>(solver.Expanded()));
    return result;
}

bool CBattleAnalysis::SetFrontLane(const std::vector<AIFloat3>& points,float halfWidth) {
    if(points.size()>4096 || !std::isfinite(halfWidth) || halfWidth<0) return false;
    EnsureGrid();
    std::vector<lane::Point> path;path.reserve(points.size());
    for(const auto& p:points) {
        if(!std::isfinite(p.x) || !std::isfinite(p.y) || !std::isfinite(p.z) || p.x<0 || p.z<0 || p.x>=gw*cellSize || p.z>=gh*cellSize) return false;
        path.emplace_back(p.x,p.y,p.z);
    }
    // Seed every crossed cell: field corridor centres intentionally omit
    // collinear vertices. Vertex-only seeding cuts holes in long straight lanes.
    frontLaneDistance=lane::CorridorDistances(path,gw,gh,cellSize);
    frontLanePath.Set(std::move(path));
    ++frontLaneRevision;
    laneFront.Reset(frontLanePath.Length());
    laneFrontFrame=-1;
    frontLaneWidth=std::clamp(halfWidth,64.f,2048.f);
    // Damage callbacks must not project O(P) route segments per projectile.
    // Rasterize B<=128 lane samples into the existing coarse heat grid once
    // per route change: O(H + B*R^2), H heat cells, R corridor radius in cells.
    // Reads are O(1), and route replacement owns all invalidation.
    frontCombatBin.assign(hw*hh,-1);
    std::vector<float> nearest(hw*hh,std::numeric_limits<float>::max());
    const float reach=frontLaneWidth+laneFront.step*.5f+heatCell;
    for(int i=0;i<laneFront.count;++i) {
        const auto p=frontLanePath.At((i+.5f)*laneFront.step);
        const int x0=std::max(0,int((p.x-reach)/heatCell)),x1=std::min(hw-1,int((p.x+reach)/heatCell));
        const int z0=std::max(0,int((p.z-reach)/heatCell)),z1=std::min(hh-1,int((p.z+reach)/heatCell));
        for(int z=z0;z<=z1;++z)for(int x=x0;x<=x1;++x) {
            const float d=std::hypot((x+.5f)*heatCell-p.x,(z+.5f)*heatCell-p.z);
            const int index=z*hw+x;
            if(d<nearest[index]){nearest[index]=d;frontCombatBin[index]=i;}
        }
    }
    return true;
}
void CBattleAnalysis::SetLaneFrontOptions(float horizon,float memory,float ratio,float margin,float minimumCost) {
    if(!std::isfinite(horizon) || !std::isfinite(memory) || !std::isfinite(ratio)
        || !std::isfinite(margin) || !std::isfinite(minimumCost))return;
    laneFrontHorizon=std::clamp(horizon,0.f,30.f);
    laneFrontMemory=std::clamp(memory,0.f,120.f);
    laneFrontRatio=std::clamp(ratio,1.f,10.f);
    laneFrontMargin=std::clamp(margin,0.f,1024.f);
    laneFrontMinimumCost=std::clamp(minimumCost,0.f,10000.f);
    laneFrontFrame=-1;
}

void CBattleAnalysis::RecordLaneCombat(const AIFloat3& pos) {
    if(laneFrontHorizon<=0 || !laneFront.count || !std::isfinite(pos.x) || !std::isfinite(pos.z))return;
    if(pos.x<0 || pos.z<0 || pos.x>=gw*cellSize || pos.z>=gh*cellSize || GetFrontLaneDistance(pos)>frontLaneWidth)return;
    const int x=std::min(hw-1,int(pos.x)/heatCell),z=std::min(hh-1,int(pos.z)/heatCell);
    const int bin=frontCombatBin[z*hw+x];
    if(bin>=0)laneFront.bins[bin].damage=circuit->GetLastFrame();
}

void CBattleAnalysis::UpdateLaneFront() {
    const int frame=circuit->GetLastFrame();
    if(laneFrontHorizon<=0 || !laneFront.count)return;
    const auto& snapshot=circuit->GetAllyTeam()->GetCombatSnapshot();
    snapshot.Want(frame);
    if(laneFrontFrame>=0 && frame-laneFrontFrame<30)return;
    laneFrontFrame=frame;
    laneFront.Begin();
    // One enclosing-circle query per assigned lane per second, never per unit
    // consumer. O(cells + E*P + F*P + (E+F)*B), P route segments, B<=128,
    // E/F candidates. No path solves; fixed bins and retained snapshot buckets.
    // Long/curved lanes can encompass much of the map. This is not O(1), and
    // 16-AI cost remains queued. Route replacement resets evidence and stamps.
    float minx=1e30f,minz=1e30f,maxx=0,maxz=0;
    for(int i=0;i<=laneFront.count;++i) {
        const auto p=frontLanePath.At(i*laneFront.step);
        minx=std::min(minx,p.x);minz=std::min(minz,p.z);maxx=std::max(maxx,p.x);maxz=std::max(maxz,p.z);
    }
    const AIFloat3 center((minx+maxx)*.5f,0,(minz+maxz)*.5f);
    const float radius=std::hypot(maxx-minx,maxz-minz)*.5f+frontLaneWidth+laneFront.step;
    for(int id:circuit->GetCallback()->GetFriendlyUnitIdsIn(center,radius,false)) {
        auto* ally=circuit->GetFriendlyUnit(id);
        if(!ally)continue;
        auto* def=ally->GetCircuitDef();
        if(!def || def->IsAbleToFly() || !def->IsAttacker() || def->IsRoleComm() || def->IsRoleScout() || def->IsRoleArty()
            || def->GetCostM()<laneFrontMinimumCost || def->GetMaxRange(CCircuitDef::RangeType::LAND)<=0)continue;
        const auto pos=ally->GetPos(frame);
        const auto p=frontLanePath.Project({pos.x,pos.y,pos.z});
        if(p.distance>frontLaneWidth || ally->GetUnit()->IsBeingBuilt())continue;
        if(def->IsMobile()) {
            const auto area=circuit->GetTerrainManager()->GetCurrentMapArea(def,pos);
            if(!area.second || !area.first || !circuit->GetTerrainManager()->CanMoveToPos(area.first,GetFrontLanePoint(p.progress)))continue;
        }
        const float health=std::clamp(ally->GetUnit()->GetHealth()/std::max(1.f,def->GetHealth()),0.f,1.f);
        if(health<=0)continue;
        const float reach=def->GetMaxRange(CCircuitDef::RangeType::LAND);
        laneFront.Add(p.progress-reach,p.progress+reach,def->GetPower()*health,true);
    }
    // All route vertices bound the broad phase, including bends between bins.
    // Long-range weapons in other corridors retain their full reach.
    const auto lo=frontLanePath.Lower(),hi=frontLanePath.Upper();
    snapshot.QueryInfluencing({lo.x,lo.z},{hi.x,hi.z},frontLaneWidth+600.f+CCombatSnapshot::RADAR_ERROR,[&](const CCombatSnapshot::Entry& e) {
        auto* def=e.defId>=0?circuit->GetCircuitDefSafe(e.defId):nullptr;
        if(def && (def->IsAbleToFly() || !def->IsAttacker() || def->GetMaxRange(CCircuitDef::RangeType::LAND)<=0))return;
        const float age=std::max(0.f,float(frame-e.lastObserved)/30.f);
        const bool remembered=!e.los && !e.radar;
        if(remembered && e.speed>0 && age>laneFrontMemory)return;
        const auto p=frontLanePath.Project({e.pos.x,0,e.pos.z});
        const float range=def?def->GetMaxRange(CCircuitDef::RangeType::LAND):300.f;
        const float uncertainty=std::min(600.f,e.speed*age)+(e.los?0.f:CCombatSnapshot::RADAR_ERROR);
        // Movement prediction is only along this lane; cross-lane weapons
        // contribute firing reach but cannot magically walk through a ridge.
        const float travel=p.distance<=frontLaneWidth?e.speed*laneFrontHorizon:0.f;
        const float reach=range+uncertainty+travel;
        if(p.distance>frontLaneWidth+reach)return;
        const float along=std::sqrt(std::max(0.f,reach*reach-std::pow(std::max(0.f,p.distance-frontLaneWidth),2.f)));
        laneFront.Add(p.progress-along,p.progress+along,def?def->GetPower():0.f,false,remembered || !def);
    });
}

float CBattleAnalysis::AssessLaneAdvance(float from,float goal,bool* stale) {
    if(stale)*stale=false;
    UpdateLaneFront();
    if(laneFrontHorizon<=0)return goal;
    // Missing/stale enemy publications cannot authorize further deployment.
    const int observed=circuit->GetAllyTeam()->GetCombatSnapshot().Frame();
    if(observed<0 || circuit->GetLastFrame()-observed>60) {if(stale)*stale=true;return std::min(from,goal);}
    return laneFront.Limit(from,goal,laneFrontMargin,laneFrontRatio,circuit->GetLastFrame(),90);
}

// Local query over the ally-owned publication: O(touched cells + local contacts),
// no per-reader world census/allocation. Script owns radius, memory and reaction.
// -2 means stale publication, -1 means no identified land contact.
int CBattleAnalysis::LocalGroundContact(const AIFloat3& from, float radius, float memorySeconds, AIFloat3& position) {
    position = AIFloat3(-1.f, 0.f, -1.f);
    if (!std::isfinite(radius) || radius <= 0.f || !std::isfinite(memorySeconds)
        || !std::isfinite(from.x) || !std::isfinite(from.z)) return -1;
    const int frame = circuit->GetLastFrame();
    auto& snapshot = circuit->GetAllyTeam()->GetCombatSnapshot();
    snapshot.Want(frame);
    if (snapshot.Frame() < 0 || frame - snapshot.Frame() > 60) return -2;
    const int memory = int(std::clamp(memorySeconds, 0.f, 120.f) * FRAMES_PER_SEC);
    float nearest = radius * radius;
    int selected = -1;
    snapshot.Query({from.x, from.z}, radius, [&](const CCombatSnapshot::Entry& e) {
        if (!e.los && !e.radar && frame - e.lastObserved > memory) return;
        const auto* def = circuit->GetCircuitDefSafe(e.defId);
        if (def == nullptr || def->IsAbleToFly()) return;
        const AIFloat3 pos(e.pos.x, e.elevation, e.pos.z);
        if (Height(pos) < 0.f) return; // land footholds, not submerged/naval contacts
        const float distance = from.SqDistance2D(pos);
        if (distance > nearest || (distance == nearest && selected >= 0 && e.id >= selected)) return;
        nearest = distance; selected = e.id; position = pos;
    });
    return selected;
}

bool CBattleAnalysis::KnownEnemyNear(const AIFloat3& from,float radius,float memorySeconds) {
    if(!std::isfinite(radius) || radius<=0 || !std::isfinite(memorySeconds)) return false;
    const int frame=circuit->GetLastFrame();
    auto& snapshot=circuit->GetAllyTeam()->GetCombatSnapshot();snapshot.Want(frame);
    // A missing observation cannot clear a production emergency safely.
    if(snapshot.Frame()<0 || frame-snapshot.Frame()>60) return true;
    const int memory=int(std::clamp(memorySeconds,0.f,120.f)*FRAMES_PER_SEC);
    bool found=false;
    snapshot.Query({from.x,from.z},radius,[&](const CCombatSnapshot::Entry& e) {
        const float dx=e.pos.x-from.x,dz=e.pos.z-from.z;
        if((e.los || e.radar || frame-e.lastObserved<=memory) && dx*dx+dz*dz<=radius*radius) found=true;
    });
    return found;
}
float CBattleAnalysis::LaneCombatDistance(const AIFloat3& from,float memorySeconds) {
    UpdateLaneFront();
    if(laneFrontHorizon<=0 || !laneFront.count || !std::isfinite(from.x) || !std::isfinite(from.z))
        return std::numeric_limits<float>::infinity();
    const int frame=circuit->GetLastFrame();
    const int observed=circuit->GetAllyTeam()->GetCombatSnapshot().Frame();
    return laneFront.CombatDistance(GetFrontLaneProgress(from),frame,
        int(std::clamp(memorySeconds,0.f,120.f)*FRAMES_PER_SEC),observed>=0 && frame-observed<=60);
}

bool CBattleAnalysis::LaneWorkAllowed(const AIFloat3& site) {
    UpdateLaneFront();
    if(laneFrontHorizon<=0 || !laneFront.count)return true;
    if(!std::isfinite(site.x) || !std::isfinite(site.z))return false;
    const auto p=frontLanePath.Project({site.x,site.y,site.z});
    const auto state=laneFront.Status(laneFront.Index(p.progress),circuit->GetLastFrame(),90);
    return state!=lane::Front::ACTIVE && state!=lane::Front::EXPECTED && state!=lane::Front::ENEMY;
}

std::string CBattleAnalysis::DescribeLaneFront() {
    UpdateLaneFront();
    std::ostringstream out;
    out<<laneFrontFrame;
    // Bounded run-length zones, sampled along the actual curved route by the
    // renderer. States are evidence labels, not calibrated probabilities.
    for(int i=0;i<laneFront.count;) {
        const auto state=laneFront.Status(i,circuit->GetLastFrame(),90);
        int end=i+1;
        while(end<laneFront.count && laneFront.Status(end,circuit->GetLastFrame(),90)==state)++end;
        out<<'|'<<i*laneFront.step<<','<<end*laneFront.step<<','<<int(state);
        i=end;
    }
    return out.str();
}

float CBattleAnalysis::GetLaneHeldProgress() {
    UpdateLaneFront();
    const int frame=circuit->GetLastFrame();
    const int observed=circuit->GetAllyTeam()->GetCombatSnapshot().Frame();
    if(laneFrontHorizon<=0 || observed<0 || frame-observed>60) return -1.f;
    return laneFront.HeldProgress(frame,90);
}

float CBattleAnalysis::GetFrontLaneDistance(const AIFloat3& p) const {
    if(frontLaneDistance.empty())return 0.f;
    return frontLaneDistance[Cell(p)];
}
AIFloat3 CBattleAnalysis::GetFrontLanePoint(float distance) const {
    const auto p=frontLanePath.At(distance);return {p.x,p.y,p.z};
}
AIFloat3 CBattleAnalysis::GetFrontLaneGoal(const AIFloat3& from,float advance) const {
    if(frontLanePath.Length()<=0)return {-1,0,-1};
    const auto p=frontLanePath.Project({from.x,from.y,from.z});
    // Signed travel also returns a commander from local work beyond its anchor.
    // Outside the corridor, rejoin first; At clamps either end of the path.
    return GetFrontLanePoint(p.progress+(p.distance>frontLaneWidth?0.f:advance));
}

std::vector<AIFloat3> CBattleAnalysis::GetUnitTerrainRoute(const CCircuitDef* def,
        const AIFloat3& from, const AIFloat3& to, bool dry, float landCost,
        float waterCost, float threatWeight, float maxWaterThreat, float exitRadius)
{
    return UnitTerrainRoute(def, from, to, dry, landCost, waterCost, threatWeight, maxWaterThreat, nullptr, 0.f, exitRadius);
}

std::vector<AIFloat3> CBattleAnalysis::SafeAirRoute(const AIFloat3& from, const AIFloat3& to,
        float maxThreat, float padding)
{
    if (!std::isfinite(maxThreat) || maxThreat < 0.f || !std::isfinite(padding) || padding < 0.f) return {};
    // D-312: the common clear leg needs no grid solve. The same corridor check
    // validates every shortcut and each live flight leg, including endpoint joins.
    if (AirThreatAlong(from, to, padding) <= maxThreat) return {to};
    EnsureGrid();
    auto inside = [this](const AIFloat3& p) {
        return std::isfinite(p.x) && std::isfinite(p.z) && p.x >= 0 && p.z >= 0
            && p.x < gw * cellSize && p.z < gh * cellSize;
    };
    if (!inside(from) || !inside(to)) return {};
    if (!laneTerrain) CaptureLaneRequest(1, 0.f, 0.f, 1.f, 0.f, 1.f, 0);
    if (!laneTerrain) return {};
    // On-demand only: O(G*r^2 + sum weapon-disc cells) mask, O(G log G)
    // search. Scratch belongs to this AI and is overwritten on each solve;
    // no stale visibility cache or engine callbacks on a worker. r is padding
    // in grid cells. Refuse a covered origin rather than waive the AA rule.
    ferryAirThreat.assign(height.size(), 0.f);
    ferryAirBlocked.assign(height.size(), 0);
    const int radius = int(std::ceil(std::min(padding, 512.f) / cellSize)) + 1;
    for (int z = 0; z < gh; ++z) for (int x = 0; x < gw; ++x) {
        if (AirThreat(CellPos(z * gw + x)) <= maxThreat) continue;
        for (int dz = -radius; dz <= radius; ++dz) for (int dx = -radius; dx <= radius; ++dx)
            if (x+dx >= 0 && x+dx < gw && z+dz >= 0 && z+dz < gh)
                ferryAirBlocked[(z+dz)*gw+x+dx] = 1;
    }
    RefreshAirWeapons();
    for (const auto& weapon : airWeapons) {
        const float r = weapon.range + padding + 2.f*circuit->GetThreatMap()->GetSquareSize() + cellSize;
        const int x0 = std::max(0, int((weapon.pos.x-r)/cellSize));
        const int x1 = std::min(gw-1, int((weapon.pos.x+r)/cellSize));
        const int z0 = std::max(0, int((weapon.pos.z-r)/cellSize));
        const int z1 = std::min(gh-1, int((weapon.pos.z+r)/cellSize));
        for (int z=z0; z<=z1; ++z) for (int x=x0; x<=x1; ++x)
            if (CellPos(z*gw+x).SqDistance2D(weapon.pos) <= r*r) ferryAirBlocked[z*gw+x] = 1;
    }
    const auto cells = lane::Solver(*laneTerrain,laneSettings).PointRoute(
        {from.x,from.y,from.z},{to.x,to.y,to.z},L_AIR,ferryAirThreat,
        1.f,1.f,0.f,1e9f,&ferryAirBlocked,&ferryAirWorkspace,0);
    if (cells.empty()) return {};
    // Linear shortcut pass; never cut a corner through known weapon coverage.
    std::vector<AIFloat3> result;
    AIFloat3 anchor=from, previous=from;
    for (size_t i=0; i<=cells.size(); ++i) {
        const AIFloat3 next=i<cells.size()?CellPos(cells[i]):to;
        if (AirThreatAlong(anchor,next,padding)>maxThreat) {
            if (anchor.SqDistance2D(previous)<1.f || AirThreatAlong(previous,next,padding)>maxThreat) return {};
            result.push_back(previous); anchor=previous;
        }
        previous=next;
    }
    result.push_back(to);
    return result;
}

std::vector<AIFloat3> CBattleAnalysis::GetUnitRaidRoute(const CCircuitDef* def,
        const AIFloat3& from, const AIFloat3& to, float hazardMargin, float hazardWeight, bool avoidHazards)
{
    // D-296: a dry land route whose cells inside observed armed-ground
    // coverage (+margin) have a hazardWeight cost floor over the legacy
    // surface threat, or are blocked on request. Same UNIT_ROUTE accounting as
    // GetUnitTerrainRoute; the overlay adds O(1) per cell to its threat fill.
    if (def == nullptr || !std::isfinite(hazardWeight) || hazardWeight < 0.f) return {};
    performance::Scope routeScope(circuit, performance::UNIT_ROUTE);
    EnsureGrid();
    auto inside = [this](const AIFloat3& p) {
        return std::isfinite(p.x) && std::isfinite(p.z) && p.x>=0 && p.z>=0
            && p.x<gw*cellSize && p.z<gh*cellSize;
    };
    if (!inside(from) || !inside(to)) return {};
    std::unique_ptr<MoveData> move(def->GetDef()->GetMoveData());
    if (!move) return {};
    int cls;
    switch (move->GetSpeedModClass()) {
        case 0: cls = L_LAND; break;  // MoveDef::Tank
        case 1: cls = L_BOT; break;   // MoveDef::KBot
        case 2: cls = L_HOVER; break; // MoveDef::Hover
        default: return {};           // ships are not land raiders
    }
    if (!laneTerrain) CaptureLaneRequest(1, 0.f, 0.f, 1.f, 0.f, 1.f, 0);
    if (!laneTerrain) return {};
    EnsureGroundHazard(hazardMargin);
    const float weight = std::min(hazardWeight, 1e6f);
    {
    performance::Scope threatScope(circuit, performance::UNIT_ROUTE_THREAT);
    // Base surface threat once per ThreatMap publication (O(G) lookups), then
    // an O(G) overlay of the current hazard per solve: a dot painted this
    // second is in the next solve. No per-definition terrain is built.
    const auto version = circuit->GetThreatMap()->GetPublicationVersion();
    if (raidBaseVersion != version || raidBaseThreat.size() != height.size()) {
        raidBaseThreat.resize(height.size());
        for (size_t c = 0; c < raidBaseThreat.size(); ++c) raidBaseThreat[c] = SurfThreat(CellPos(c));
        raidBaseVersion = version;
    }
    raidRouteThreat.resize(height.size());
    // Script chooses hard avoidance for a clear start, soft costs for escape.
    // D-311: O(G) bytes retained per AI, filled in the existing O(G) overlay;
    // no new world scan/cache epoch. Tests: single-tick-backline arena and
    // terrain_route_test's live obstacle/blocked-origin differential cases.
    if (avoidHazards) raidRouteBlocked.resize(height.size());
    for (size_t c = 0; c < raidRouteThreat.size(); ++c) {
        raidRouteThreat[c] = observedGroundHazard[c] > 0.f ? std::max(raidBaseThreat[c], weight) : raidBaseThreat[c];
        if (avoidHazards) raidRouteBlocked[c] = observedGroundHazard[c] > 0.f;
    }
    }
    std::vector<int> cells;
    {
    performance::Scope searchScope(circuit, performance::UNIT_ROUTE_SEARCH);
    // threatVersion 0: penalties are rebuilt per solve (the overlay changes);
    // the route cache is bypassed for the same reason. Water cells cost like
    // land; requested hazard obstacles additionally block covered land.
    cells = lane::Solver(*laneTerrain, laneSettings).PointRoute({from.x, from.y, from.z}, {to.x, to.y, to.z},
        cls, raidRouteThreat, 1.f, 1.f, 1.f, 1e9f,
        avoidHazards ? &raidRouteBlocked : nullptr, &raidRouteWorkspace, 0);
    }
    if (cells.empty()) return {};
    std::vector<AIFloat3> result;
    result.reserve(cells.size() + 2);
    result.emplace_back(from.x, Height(from), from.z);
    for (int c : cells) { auto p = CellPos(c); p.y = Height(p); result.push_back(p); }
    result.emplace_back(to.x, Height(to), to.z);
    return result;
}

std::vector<AIFloat3> CBattleAnalysis::UnitTerrainRoute(const CCircuitDef* def,
        const AIFloat3& from, const AIFloat3& to, bool dry, float landCost,
        float waterCost, float threatWeight, float maxWaterThreat, const Grid* hazard, float hazardValue, float exitRadius)
{
    performance::Scope routeScope(circuit, performance::UNIT_ROUTE);
    EnsureGrid();
    auto inside = [this](const AIFloat3& p) {
        return std::isfinite(p.x) && std::isfinite(p.z) && p.x>=0 && p.z>=0
            && p.x<gw*cellSize && p.z<gh*cellSize;
    };
    if (def == nullptr || !inside(from) || !inside(to)) return {};
    std::unique_ptr<MoveData> move(def->GetDef()->GetMoveData());
    if (!move || move->GetSpeedModClass()>1) return {}; // ground mechanisms only
    auto& cache = unitTerrain[def->GetId()*2 + int(dry)];
    const auto* area = circuit->GetTerrainManager()->GetAreaData();
    const int sw = CTerrainManager::GetTerrainWidth()/16;
    const float halfWidth = std::max(move->GetXSize(),move->GetZSize())*SQUARE_SIZE*0.5f;
    const float slopeLimit = move->GetMaxSlope(), depth = move->GetDepth();
    auto elevation = [&](float x, float z) {
        return inside({x,0,z}) ? area->GetElevationAt(x,z) : std::numeric_limits<float>::quiet_NaN();
    };
    auto slopeAt = [&](float x, float z) {
        if (!inside({x,0,z})) return std::numeric_limits<float>::quiet_NaN();
        const size_t i=int(z/16)*sw+int(x/16);
        return i<cache.slope.size() ? cache.slope[i] : std::numeric_limits<float>::quiet_NaN();
    };
    auto corridor = [&](const AIFloat3& a, const AIFloat3& b) {
        return lane::TerrainCorridor(a.x,a.z,b.x,b.z,halfWidth,slopeLimit,depth,dry,elevation,slopeAt);
    };
    auto& t=cache.grid;
    const int frame=circuit->GetLastFrame();
    static const bool verify = std::getenv("CIRCUIT_VERIFY_UNIT_ROUTES") != nullptr;
    bool rebuild = t.height.empty();
    const bool refresh = rebuild || frame < cache.frame || frame-cache.frame>=60*FRAMES_PER_SEC;
    if (refresh) {
        performance::Scope refreshScope(circuit, performance::UNIT_TERRAIN_REFRESH);
        cache.frame=frame;
        circuit->GetMap()->GetSlopeMap(unitRouteSlope);
        // Preserve the old sixty-second freshness boundary. Only reuse exact
        // immutable inputs: fine height publication, fine slopes and coarse
        // shelf slopes. O(S+G) comparison replaces O(G*8*K) corridor sampling
        // on unchanged terrain; no per-definition fine-height copies. Fresh
        // endpoints below still read the current height publication.
        rebuild = rebuild || area->heightRevision == 0
            || cache.heightRevision != area->heightRevision
            || cache.slope != unitRouteSlope || t.surfaceSlope != surfaceSlope
            || t.gw != gw || t.gh != gh || t.cellSize != cellSize;
        cache.slope.swap(unitRouteSlope);
        cache.heightRevision = area->heightRevision;
    }
    const auto buildTerrain = [&](lane::Terrain& built) {
        built.gw=gw; built.gh=gh; built.cellSize=cellSize;
        built.height.resize(height.size()); built.surfaceSlope=surfaceSlope; built.body8.assign(height.size(),0);
        built.edges.assign(height.size(),0);
        for (auto& p:built.pass) p.assign(height.size(),0);
        for (int c=0;c<gw*gh;++c) {
            const auto p=CellPos(c);
            built.height[c]=elevation(p.x,p.z);
            built.pass[L_AMPH][c]=corridor(p,p);
        }
        for (int c=0;c<gw*gh;++c) if (built.pass[L_AMPH][c]) {
            for (int d=0;d<8;++d) {
                const int x=c%gw+NB[d][0],z=c/gw+NB[d][1];
                if (x<0 || z<0 || x>=gw || z>=gh) continue;
                const int n=z*gw+x;
                if (built.pass[L_AMPH][n] && corridor(CellPos(c),CellPos(n))) built.edges[c]|=1u<<d;
            }
        }
    };
    if (rebuild) {
        performance::Scope buildScope(circuit, performance::UNIT_TERRAIN_BUILD);
        buildTerrain(t);
        circuit->LOG("UNIT_TERRAIN def=%s dry=%i cells=%i",def->GetDef()->GetName(),int(dry),gw*gh);
    } else if (refresh && verify) {
        lane::Terrain fresh;
        buildTerrain(fresh);
        if (fresh.height != t.height || fresh.surfaceSlope != t.surfaceSlope
            || fresh.pass != t.pass || fresh.edges != t.edges)
            circuit->LOG("[INVARIANT] INV-176 retained unit terrain differs from refresh");
    }
    // Endpoints must connect to their grid centres; never snap over a cliff.
    const bool originConnected=corridor(from,CellPos(Cell(from)));
    exitRadius=std::isfinite(exitRadius)?std::clamp(exitRadius,0.f,1024.f):0.f;
    if ((!originConnected && exitRadius<=0) || !corridor(CellPos(Cell(to)),to)) return {};
    auto& threat = unitRouteThreat;
    {
    performance::Scope threatScope(circuit, performance::UNIT_ROUTE_THREAT);
    threat.resize(height.size());
    for (size_t c=0;c<threat.size();++c) threat[c]=dry ? SurfThreat(CellPos(c)) : AmphThreat(CellPos(c));
    if (hazard != nullptr && hazard->size() == threat.size()) {
        for (size_t c=0;c<threat.size();++c) if ((*hazard)[c] > 0.f) threat[c]=std::max(threat[c],hazardValue);
    }
    }
    // Exclude allied structures; the engine still resolves mobile traffic.
    auto& obstacles = unitRouteObstacles;
    std::vector<std::array<float,4>> localFootprints;
    {
    performance::Scope obstacleScope(circuit, performance::UNIT_ROUTE_OBSTACLES);
    obstacles.assign(height.size(),0);
    circuit->UpdateFriendlyUnits();
    for (const auto& kv:circuit->GetFriendlyUnits()) {
        const auto* building=circuit->GetCircuitDefSafe(circuit->GetCallback()->Unit_GetDefId(kv.first));
        if (building==nullptr || building->IsMobile()) continue;
        const auto p=kv.second->GetPos(frame);
        const float r=std::max(building->GetDef()->GetXSize(),building->GetDef()->GetZSize())*SQUARE_SIZE*0.5f+halfWidth+cellSize*0.5f;
        const float fineRadius=r-cellSize*.5f+2.f;
        if(exitRadius>0 && std::abs(p.x-from.x)<=exitRadius+fineRadius && std::abs(p.z-from.z)<=exitRadius+fineRadius)
            localFootprints.push_back({p.x-fineRadius,p.z-fineRadius,p.x+fineRadius,p.z+fineRadius});
        for (int z=std::max(0,int((p.z-r)/cellSize));z<=std::min(gh-1,int((p.z+r)/cellSize));++z)
            for (int x=std::max(0,int((p.x-r)/cellSize));x<=std::min(gw-1,int((p.x+r)/cellSize));++x)
                obstacles[z*gw+x]=1;
    }
    }
    std::vector<int> cells;
    {
        performance::Scope searchScope(circuit, performance::UNIT_ROUTE_SEARCH);
        if(originConnected) cells=lane::Solver(t,laneSettings).PointRoute({from.x,from.y,from.z},{to.x,to.y,to.z},
            L_AMPH,threat,landCost,waterCost,threatWeight,maxWaterThreat,&obstacles,&unitRouteWorkspace,0);
    }
    // Same inputs and ordered route oracle; deliberately excluded from timing.
    if (verify && exitRadius<=0) {
        const auto expected=lane::Solver(t,laneSettings).PointRoute({from.x,from.y,from.z},{to.x,to.y,to.z},
            L_AMPH,threat,landCost,waterCost,threatWeight,maxWaterThreat,&obstacles);
        if (cells!=expected) circuit->LOG("[INVARIANT] INV-176 unit route scratch differs from fresh search");
    }
    if(cells.empty() && exitRadius>0 && !obstacles[Cell(to)]) {
        // D-419 opt-in only: coarse building dilation can seal a builder in
        // open ground. One full goal field, not one search per exit candidate.
        // O(G log G + K*(local footprints + fine corridor)), bounded K by the
        // requested radius. Fresh footprints share the existing obstacle scan.
        lane::Solver solver(t,laneSettings);
        auto& ws=unitRouteWorkspace;
        if(solver.PointRoute({to.x,to.y,to.z},{to.x,to.y,to.z},L_AMPH,threat,
            landCost,waterCost,threatWeight,maxWaterThreat,&obstacles,&ws,0).empty()) return {};
        solver.DijkstraMulti({Cell(to)},ws.penalty,L_AMPH,nullptr,ws.distance,ws.previous,
            true,0.f,&ws.blocked,0.f,true,nullptr,-1,&ws.search);
        int best=-1;float nearest=exitRadius*exitRadius;
        const int radius=int(std::ceil(exitRadius/cellSize));
        const int ox=Cell(from)%gw,oz=Cell(from)/gw;
        for(int z=std::max(0,oz-radius);z<=std::min(gh-1,oz+radius);++z)
            for(int x=std::max(0,ox-radius);x<=std::min(gw-1,ox+radius);++x) {
                const int cell=z*gw+x;const auto point=CellPos(cell);
                const float distance=point.SqDistance2D(from);
                if(obstacles[cell] || !ws.search.Seen(cell) || distance>=nearest || !corridor(from,point)) continue;
                bool clear=true;
                for(const auto& box:localFootprints)
                    if(!lane::SegmentOutsideBox(from.x,from.z,point.x,point.z,box[0],box[1],box[2],box[3])) {clear=false;break;}
                if(clear) {best=cell;nearest=distance;}
            }
        for(size_t steps=0;best>=0 && steps<height.size();++steps) {
            cells.push_back(best);
            if(best==Cell(to)) break;
            best=ws.previous[best];
        }
        if(cells.empty() || cells.back()!=Cell(to)) return {};
    }
    if (cells.empty()) return {};
    std::vector<AIFloat3> result;
    result.reserve(cells.size()+2);
    result.emplace_back(from.x,elevation(from.x,from.z),from.z);
    for (int c:cells) { auto p=CellPos(c);p.y=t.height[c];result.push_back(p); }
    result.emplace_back(to.x,elevation(to.x,to.z),to.z);
    return result;
}

std::vector<AIFloat3> CBattleAnalysis::GetLaneRoute(int lane, const AIFloat3& from, int cls) const
{
	std::vector<AIFloat3> result;
	if (lane < 0 || lane >= static_cast<int>(lanes.size()) || cls < 0 || cls >= _LANE_CLASSES_
			|| !(lanes[lane].mask & (1 << cls)) || lanes[lane].cells.empty()
			|| !std::isfinite(from.x) || !std::isfinite(from.z) || from.x < 0.f || from.z < 0.f
			|| from.x >= gw * cellSize || from.z >= gh * cellSize) return result;
	// Never snap an inaccessible start across water or a cliff to another component.
	const int origin = Cell(from), entry = lanes[lane].cells.front();
	if (!pass[cls][origin] || !pass[cls][entry]) return result;
	// This consumer needs only the origin-to-entry chain, never the remaining
    // distance field. Same strict tie rules, with lazy scratch initialization.
    auto& ws=laneJoinWorkspace;
    ws.penalty.resize(height.size(),1.f);
    auto& distance=ws.distance; auto& previous=ws.previous;
    lane::Solver solver(*laneTerrain,laneSettings);
    solver.DijkstraMulti({entry},ws.penalty,cls,nullptr,distance,previous,
        true,0.f,nullptr,0.f,true,nullptr,origin,&ws.search);
    if (!ws.search.Seen(origin) || distance[origin] == std::numeric_limits<float>::max()) return result;
    if (std::getenv("CIRCUIT_VERIFY_POINT_ROUTES") != nullptr) {
        Grid fullDistance; std::vector<int> fullPrevious;
        solver.DijkstraMulti({entry},Grid(height.size(),1.f),cls,nullptr,fullDistance,fullPrevious);
        int cell=origin;
        for (size_t i=0;i<height.size() && cell!=entry && cell>=0;++i) {
            if (distance[cell]!=fullDistance[cell] || previous[cell]!=fullPrevious[cell]) {
                circuit->LOG("[INVARIANT] INV-176 lane-join route differs from full search"); break;
            }
            cell=previous[cell];
        }
    }
	int at = origin;
	for (size_t step = 0; step < height.size() && at != entry; ++step) {
		result.push_back(CellPos(at));
		at = previous[at];
		if (at < 0) return {};
	}
	if (at != entry) return {};
	for (int cell : lanes[lane].cells) result.push_back(CellPos(cell));
	return result;
}

} // namespace circuit

void circuit::CBattleAnalysis::SetSpecialistSpan(float minimum, float fraction)
{
    laneSettings.specialistMinSpan = std::isfinite(minimum) ? std::clamp(minimum, 0.f, 16384.f) : 1024.f;
    laneSettings.specialistSpanFraction = std::isfinite(fraction) ? std::clamp(fraction, 0.f, 1.f) : 0.45f;
}

bool circuit::CBattleAnalysis::IsLaneSpecialist(int i) const
{
    return i >= 0 && i < int(lanes.size()) && lanes[i].cls == L_ALLTERRAIN && lanes[i].mountainQualified;
}
