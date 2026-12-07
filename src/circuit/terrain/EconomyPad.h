#pragma once
#include "BaseLayoutGeometry.h"
#include <algorithm>
#include <cmath>
#include <vector>

// FRONT mini eco pad (owner 2026-12-02): pure, bounded blueprint geometry. A 16-turret block (4 x 4 or
// 2 x 8 turrets), a 2 x 2 advanced fusion block flush against one long edge of it (the fusions stand in the
// same bays), and advanced converters on a regular lattice flush against the turret block's other edges, in
// layers, nearest first. Every footprint is aligned to the turret block's edges, so turrets, reactors and
// converters form one rectangular grid in both directions. Half-cell coordinates as economy_spine; no
// UnitDef, terrain callback or borrowed object is retained. Test: tests/economy_pad_test.cpp.
namespace circuit::economy_pad {
using namespace base_layout;
enum Family { SUPPORT = 0, REACTOR = 1, CONVERTER = 2 };
struct Site { Slot slot; Family family; int layer = 0; };
struct Plan {
    std::vector<Site> sites;   // support, then reactors, then converters in priority order
    Rect bounds;               // turret and reactor blocks plus every converter layer
    int columns = 0, rows = 0, facing = 0;
    bool mirrored = false;
};
inline float DistanceSquared(Point a, Point b) {
    const float dx = float(a.x2 - b.x2) * HALF_CELL_ELMOS, dz = float(a.z2 - b.z2) * HALF_CELL_ELMOS;
    return dx * dx + dz * dz;
}
inline bool Overlaps(const Rect& a, const Rect& b) {
    return a.minX < b.maxX && b.minX < a.maxX && a.minZ < b.maxZ && b.minZ < a.maxZ;
}
// Turrets of the plan's support block within reach of p (centre to centre)
inline int SupportInReach(const Plan& plan, Point p, float reach) {
    int n = 0;
    for (const auto& s : plan.sites) n += s.family == SUPPORT && DistanceSquared(s.slot.centre, p) <= reach * reach;
    return n;
}
// columns x rows turrets (across x along the facing): 4 x 4 or 2 x 8. The reactor block (reactorColumns x
// reactorRows) stands on the +across side, or -across when mirrored, centred along the turret block.
// convLayers converter layers ring the turret block on its other sides and the reactor block's ends; a
// converter site is kept only when at least one turret reaches it, a reactor site only when at least
// minReactorSupport turrets reach it. Empty plan on invalid input.
inline Plan Generate(Point origin, int facing, bool mirrored, Footprint nano, Footprint reactor, Footprint converter,
    int columns, int rows, int reactorColumns, int reactorRows, int convLayers, float reach, int minReactorSupport)
{
    Plan plan;
    if (!IsFacingValid(facing) || columns < 1 || rows < 1 || columns * rows > 64 || reactorColumns < 1 || reactorRows < 1
        || reactorColumns * reactorRows > 16 || convLayers < 0 || convLayers > 4 || nano.x <= 0 || nano.z <= 0
        || reactor.x <= 0 || reactor.z <= 0 || converter.x <= 0 || converter.z <= 0 || reach <= 0) return plan;
    plan.columns = columns; plan.rows = rows; plan.facing = facing; plan.mirrored = mirrored;
    const int s = mirrored ? -1 : 1;                         // the reactor side, across
    const int NW = columns * nano.x, NL = rows * nano.z;     // turret block half extents (half-cells)
    const int RW = reactorColumns * reactor.x, RL = reactorRows * reactor.z;
    const int cA = converter.x, cB = converter.z;
    auto add = [&](Family family, Footprint fp, int across2, int along2, int layer) {
        Site site;
        site.slot.centre = Offset(origin, facing, along2, across2);
        site.slot.footprint = fp; site.slot.facing = facing;
        site.slot.order = int(plan.sites.size());
        site.family = family; site.layer = layer;
        plan.sites.push_back(site);
    };
    for (int r = 0; r < rows; ++r)
        for (int c = 0; c < columns; ++c)
            add(SUPPORT, nano, -NW + (2 * c + 1) * nano.x, NL - (2 * r + 1) * nano.z, 0);
    for (int j = 0; j < reactorRows; ++j)
        for (int i = 0; i < reactorColumns; ++i)
            add(REACTOR, reactor, s * (NW + (2 * i + 1) * reactor.x), -RL + (2 * j + 1) * reactor.z, 0);
    for (size_t i = size_t(columns * rows); i < plan.sites.size(); ++i)
        if (SupportInReach(plan, plan.sites[i].slot.centre, reach) < minReactorSupport) return {};
    // The two blocks' cell rectangles: converters must not overlap them, nor each other.
    std::vector<Rect> taken;
    for (const auto& site : plan.sites) taken.push_back(RectFromCentre(site.slot.centre, site.slot.footprint, facing));
    // Candidate lattices, each flush against its own edge. Across: the turret block's free side (-s), and
    // the reactor side beyond the reactor block where the turret block is longer. Along: both ends, spanning
    // both blocks across.
    const int aMin = s > 0 ? -NW - 2 * convLayers * cA : -NW - 2 * RW - 2 * convLayers * cA;
    const int aMax = s > 0 ? NW + 2 * RW + 2 * convLayers * cA : NW + 2 * convLayers * cA;
    const int bSpan = NL + 2 * convLayers * cB;
    struct Candidate { int a, b, layer; float d; };
    std::vector<Candidate> cands;
    for (int k = 0; k < convLayers; ++k) {
        // across bands: the free side and the reactor side
        for (int side : {-s, s}) {
            const int a = side * (NW + (2 * k + 1) * cA);
            for (int b = NL - cB; b >= -bSpan + cB; b -= 2 * cB) cands.push_back({a, b, k, 0.f});
            for (int b = NL + cB; b <= bSpan - cB; b += 2 * cB) cands.push_back({a, b, k, 0.f});
        }
        // along bands: both ends, across the whole width
        for (int end : {1, -1}) {
            const int b = end * (NL + (2 * k + 1) * cB);
            for (int a = -NW + cA; a <= aMax - cA; a += 2 * cA) cands.push_back({a, b, k, 0.f});
            for (int a = -NW - cA; a >= aMin + cA; a -= 2 * cA) cands.push_back({a, b, k, 0.f});
        }
    }
    const Point centre = origin;
    for (auto& c : cands) c.d = DistanceSquared(Offset(origin, facing, c.b, c.a), centre);
    std::stable_sort(cands.begin(), cands.end(), [](const Candidate& x, const Candidate& y) {
        return x.layer != y.layer ? x.layer < y.layer : x.d < y.d;
    });
    for (const auto& c : cands) {
        const Point p = Offset(origin, facing, c.b, c.a);
        const Rect r = RectFromCentre(p, converter, facing);
        bool clash = false;
        for (const auto& t : taken) if (Overlaps(r, t)) { clash = true; break; }
        if (clash || SupportInReach(plan, p, reach) < 1) continue;
        taken.push_back(r);
        add(CONVERTER, converter, c.a, c.b, c.layer);
    }
    bool first = true;
    for (const auto& t : taken) {
        if (first) { plan.bounds = t; first = false; continue; }
        plan.bounds.minX = std::min(plan.bounds.minX, t.minX); plan.bounds.minZ = std::min(plan.bounds.minZ, t.minZ);
        plan.bounds.maxX = std::max(plan.bounds.maxX, t.maxX); plan.bounds.maxZ = std::max(plan.bounds.maxZ, t.maxZ);
    }
    return plan;
}
} // namespace circuit::economy_pad
