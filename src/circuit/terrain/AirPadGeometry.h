#pragma once
#include "BaseLayoutGeometry.h"
#include <algorithm>
#include <cmath>
#include <vector>

// AIR eco pad v13 (owner 2026-12-04): pure, bounded blueprint geometry with a partial-fit rule.
//
// A turret block of columns x rows construction turrets (4 x 6 up to 4 x 12; the four facings give the
// transposed 6 x 4 to 12 x 4), advanced fusions (reactors) on a lattice flush against the block, and
// advanced converters on a lattice flush against whatever edge is left. Every site is classed by the
// caller as FREE, CLEARABLE (standing transitory eco or porc that can be reclaimed) or BLOCKED (terrain,
// a mex spot, a fusion or AFUS, a factory, another team's committed work). Blocked sites are dropped one
// by one instead of rejecting the whole pad:
//   - the plan is accepted when at least fitShare of the turret sites fit (80%: 4 of 20, 9 of 48 may fail);
//   - a reactor site is kept only when at least reachShare of the fitting turrets reach it, and the plan
//     needs ceil(fitShare * reactors) of them (80%: 10 of 12);
//   - converters are best effort, at least one turret in reach.
// Reactors and converters are taken flush first (layer 0 before layer 1), then nearest the block centre,
// so twelve reactors on a long block form two side-by-side runs (pairs, 6 x 2 or 3 x 4 blocks), never a
// lone far corner.
// Half-cell coordinates and the (across, along) convention of economy_pad; no UnitDef, terrain callback
// or borrowed object is retained. The classifier is called once per candidate site; callers memoise it
// per planning transaction. Cost: O(T + C * (T + K)) per candidate with T <= 64 turrets, C <= ~200
// lattice candidates, K kept sites. Test: tests/air_pad_test.cpp.
namespace circuit::air_pad {

enum Family { SUPPORT = 0, REACTOR = 1, CONVERTER = 2 };
enum Fit { FREE = 0, CLEARABLE = 1, BLOCKED = 2 };

struct Site {
    base_layout::Slot slot;
    Family family = SUPPORT;
    Fit fit = FREE;
    int layer = 0;
    int reach = 0;   // fitting turrets that reach this site (reactors and converters)
};

struct Params {
    base_layout::Footprint nano, reactor, converter;
    int columns = 4, rows = 12;     // turret block, across x along the facing
    int reactors = 12;              // reactor sites wanted
    int converters = 32;            // converter sites wanted (best effort)
    int reactorLayers = 2;          // reactor lattice layers around the turret block
    int convLayers = 2;             // converter lattice layers around the turret block
    float reach = 0.0f;             // turret build distance, elmos
    float fitShare = 0.8f;
    float reachShare = 0.8f;
};

struct Plan {
    std::vector<Site> sites;        // turrets, then reactors, then converters, each in priority order
    base_layout::Rect bounds;
    int columns = 0, rows = 0, facing = 0;
    bool mirrored = false;
    int turretsPlanned = 0, turrets = 0, reactors = 0, converters = 0, clearable = 0;
    bool accepted = false;
};

inline float DistanceSquared(base_layout::Point a, base_layout::Point b) {
    const float dx = float(a.x2 - b.x2) * base_layout::HALF_CELL_ELMOS;
    const float dz = float(a.z2 - b.z2) * base_layout::HALF_CELL_ELMOS;
    return dx * dx + dz * dz;
}
inline bool Overlaps(const base_layout::Rect& a, const base_layout::Rect& b) {
    return a.minX < b.maxX && b.minX < a.maxX && a.minZ < b.maxZ && b.minZ < a.maxZ;
}
// The engine admits a build when the builder is within its build distance of the target's edge; the
// smaller half-extent of the target keeps this conservative for non-square footprints.
inline float ReachTo(float reach, const base_layout::Footprint& target) {
    return reach + float(std::min(target.x, target.z)) * base_layout::CELL_ELMOS * 0.5f;
}
inline int TurretsInReach(const Plan& plan, base_layout::Point p, float reach) {
    const float r2 = reach * reach;
    int n = 0;
    for (const auto& s : plan.sites) n += s.family == SUPPORT && DistanceSquared(s.slot.centre, p) <= r2;
    return n;
}
inline int CeilShare(float share, int count) {
    return int(std::ceil(std::clamp(share, 0.0f, 1.0f) * float(count) - 1e-4f));
}

// classify(Family, const base_layout::Slot&) -> Fit. An accepted plan has accepted == true; a rejected
// plan still reports its counts (for the survey log) and has no sites beyond its turrets.
template <class Classify>
Plan Generate(base_layout::Point origin, int facing, bool mirrored, const Params& p, Classify&& classify)
{
    using namespace base_layout;
    Plan plan;
    plan.columns = p.columns; plan.rows = p.rows; plan.facing = facing; plan.mirrored = mirrored;
    if (!IsFacingValid(facing) || p.columns < 1 || p.rows < 1 || p.columns * p.rows > 64
        || p.reactors < 0 || p.reactors > 24 || p.converters < 0 || p.converters > 96
        || p.reactorLayers < 0 || p.reactorLayers > 3 || p.convLayers < 0 || p.convLayers > 3
        || p.nano.x <= 0 || p.nano.z <= 0 || p.reactor.x <= 0 || p.reactor.z <= 0
        || p.converter.x <= 0 || p.converter.z <= 0 || !(p.reach > 0.0f)) return plan;
    const int s = mirrored ? -1 : 1;   // the side taken first on a distance tie
    const int NW = p.columns * p.nano.x, NL = p.rows * p.nano.z;   // turret block half extents (half-cells)
    std::vector<Rect> taken;
    auto add = [&](Family family, Footprint fp, int across2, int along2, int layer, Fit fit) {
        Site site;
        site.slot.centre = Offset(origin, facing, along2, across2);
        site.slot.footprint = fp; site.slot.facing = facing;
        site.slot.order = int(plan.sites.size());
        site.family = family; site.layer = layer; site.fit = fit;
        plan.sites.push_back(site);
        taken.push_back(RectFromCentre(site.slot.centre, fp, facing));
        plan.clearable += fit == CLEARABLE;
    };
    // 1. Turrets: every fitting site is kept; the plan stands or falls on their share.
    plan.turretsPlanned = p.columns * p.rows;
    for (int r = 0; r < p.rows; ++r)
        for (int c = 0; c < p.columns; ++c) {
            Slot probe;
            const int a = -NW + (2 * c + 1) * p.nano.x, b = NL - (2 * r + 1) * p.nano.z;
            probe.centre = Offset(origin, facing, b, a); probe.footprint = p.nano; probe.facing = facing;
            const Fit fit = classify(SUPPORT, probe);
            if (fit == BLOCKED) continue;
            add(SUPPORT, p.nano, a, b, 0, fit);
            ++plan.turrets;
        }
    if (plan.turrets < CeilShare(p.fitShare, plan.turretsPlanned)) return plan;
    // Lattice candidates for one footprint flush around the turret block, in layers: both across sides,
    // then both ends spanning the block plus the outer layers. Along/across steps are the footprint's.
    struct Candidate { int a, b, layer; float d; };
    auto lattice = [&](Footprint fp, int layers, std::vector<Candidate>& out) {
        out.clear();
        const int fa = fp.x, fl = fp.z;
        const int bSpan = NL + 2 * layers * fl, aSpan = NW + 2 * layers * fa;
        for (int k = 0; k < layers; ++k) {
            for (int side : {s, -s}) {
                const int a = side * (NW + (2 * k + 1) * fa);
                for (int b = NL - fl; b >= -bSpan + fl; b -= 2 * fl) out.push_back({a, b, k, 0.f});
                for (int b = NL + fl; b <= bSpan - fl; b += 2 * fl) out.push_back({a, b, k, 0.f});
            }
            for (int end : {1, -1}) {
                const int b = end * (NL + (2 * k + 1) * fl);
                for (int a = -NW + fa; a <= aSpan - fa; a += 2 * fa) out.push_back({a, b, k, 0.f});
                for (int a = -NW - fa; a >= -aSpan + fa; a -= 2 * fa) out.push_back({a, b, k, 0.f});
            }
        }
        for (auto& c : out) c.d = DistanceSquared(Offset(origin, facing, c.b, c.a), origin);
        std::stable_sort(out.begin(), out.end(), [](const Candidate& x, const Candidate& y) {
            return x.layer != y.layer ? x.layer < y.layer : x.d < y.d;
        });
    };
    auto place = [&](Family family, Footprint fp, int layers, int wanted, int minReach) {
        std::vector<Candidate> cands;
        lattice(fp, layers, cands);
        const float reach = ReachTo(p.reach, fp);
        int kept = 0;
        for (const auto& c : cands) {
            if (kept >= wanted) break;
            const Point centre = Offset(origin, facing, c.b, c.a);
            const Rect r = RectFromCentre(centre, fp, facing);
            bool clash = false;
            for (const auto& t : taken) if (Overlaps(r, t)) { clash = true; break; }
            if (clash) continue;
            const int inReach = TurretsInReach(plan, centre, reach);
            if (inReach < minReach) continue;
            Slot probe; probe.centre = centre; probe.footprint = fp; probe.facing = facing;
            const Fit fit = classify(family, probe);
            if (fit == BLOCKED) continue;
            add(family, fp, c.a, c.b, c.layer, fit);
            plan.sites.back().reach = inReach;
            ++kept;
        }
        return kept;
    };
    // 2. Reactors: reach share of the fitting turrets, flush first.
    plan.reactors = place(REACTOR, p.reactor, p.reactorLayers, p.reactors, std::max(1, CeilShare(p.reachShare, plan.turrets)));
    if (plan.reactors < CeilShare(p.fitShare, p.reactors)) {
        plan.sites.resize(size_t(plan.turrets));
        return plan;
    }
    // 3. Converters: best effort on whatever edge is left, flush first.
    plan.converters = place(CONVERTER, p.converter, p.convLayers, p.converters, 1);
    bool first = true;
    for (const auto& t : taken) {
        if (first) { plan.bounds = t; first = false; continue; }
        plan.bounds.minX = std::min(plan.bounds.minX, t.minX); plan.bounds.minZ = std::min(plan.bounds.minZ, t.minZ);
        plan.bounds.maxX = std::max(plan.bounds.maxX, t.maxX); plan.bounds.maxZ = std::max(plan.bounds.maxZ, t.maxZ);
    }
    plan.accepted = true;
    return plan;
}

// Ranking between accepted plans: more reactor sites, then more turrets, then the larger block, then more
// converters, then fewer sites to clear, then the caller's travel (smaller first). Deterministic: the
// first candidate wins every tie.
struct Rank {
    int reactors = -1, turrets = -1, planned = -1, converters = -1, clearable = 0;
    float travel = 0.0f;
};
inline Rank RankOf(const Plan& plan, float travel) {
    return {plan.reactors, plan.turrets, plan.turretsPlanned, plan.converters, plan.clearable, travel};
}
inline bool Better(const Rank& a, const Rank& b) {
    if (a.reactors != b.reactors) return a.reactors > b.reactors;
    if (a.turrets != b.turrets) return a.turrets > b.turrets;
    if (a.planned != b.planned) return a.planned > b.planned;
    if (a.converters != b.converters) return a.converters > b.converters;
    if (a.clearable != b.clearable) return a.clearable < b.clearable;
    return a.travel < b.travel;
}

} // namespace circuit::air_pad
