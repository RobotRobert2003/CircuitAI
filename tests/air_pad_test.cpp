#include "circuit/terrain/AirPadGeometry.h"
#include <iostream>
#include <set>
#include <string>
#include <utility>
using namespace circuit::air_pad;
using circuit::base_layout::Footprint;
using circuit::base_layout::Point;
using circuit::base_layout::Rect;
using circuit::base_layout::Slot;
using circuit::base_layout::IsAligned;
using circuit::base_layout::RectFromCentre;

// Draws a plan: N turret, A reactor, C converter, lower case when clearable (one letter per 16-elmo cell)
static void Draw(const Plan& plan) {
    const Rect b = plan.bounds;
    std::vector<std::string> grid(b.Depth(), std::string(b.Width(), '.'));
    for (const auto& s : plan.sites) {
        const Rect r = RectFromCentre(s.slot.centre, s.slot.footprint, s.slot.facing);
        char ch = s.family == SUPPORT ? 'N' : s.family == REACTOR ? 'A' : 'C';
        if (s.fit == CLEARABLE) ch = char(ch - 'A' + 'a');
        for (int z = r.minZ; z < r.maxZ; ++z) for (int x = r.minX; x < r.maxX; ++x) {
            char& cell = grid[z - b.minZ][x - b.minX];
            cell = cell == '.' ? ch : '!';
        }
    }
    for (const auto& row : grid) std::cout << row << "\n";
}

int main(int argc, char**) {
    int failures = 0, checks = 0;
    auto check = [&](bool v, const char* what) {
        ++checks;
        if (!v) { ++failures; std::cout << "FAIL " << what << "\n"; }
    };
    Params p;
    p.nano = {3, 3}; p.reactor = {6, 6}; p.converter = {4, 4};
    p.reach = 400.0f;
    auto free = [](Family, const Slot&) { return FREE; };
    // Open ground: every shape and facing keeps all turrets and twelve reactors; nothing overlaps;
    // every reactor is reached by 80% of the turrets; every slot is grid-aligned.
    for (int rows : {6, 8, 10, 12}) for (int facing = 0; facing < 4; ++facing) for (bool mirror : {false, true}) {
        p.columns = 4; p.rows = rows;
        const Plan plan = Generate(Point{1000, 1000}, facing, mirror, p, free);
        check(plan.accepted, "open ground accepted");
        check(plan.turrets == 4 * rows, "all turrets kept");
        check(plan.reactors == 12, "twelve reactors");
        check(plan.converters >= 8, "converters packed");
        for (size_t i = 0; i < plan.sites.size(); ++i) {
            const auto& si = plan.sites[i];
            check(IsAligned(si.slot.centre, si.slot.footprint, facing), "aligned");
            if (si.family == REACTOR)
                check(TurretsInReach(plan, si.slot.centre, ReachTo(p.reach, p.reactor)) >= CeilShare(0.8f, plan.turrets), "reactor reach");
            for (size_t j = i + 1; j < plan.sites.size(); ++j)
                check(!Overlaps(RectFromCentre(si.slot.centre, si.slot.footprint, facing),
                    RectFromCentre(plan.sites[j].slot.centre, plan.sites[j].slot.footprint, facing)), "no overlap");
        }
        // reactors are flush: every reactor touches the turret block or another reactor
        if (argc > 1 && facing == 0 && !mirror) {
            std::cout << "4x" << rows << " turrets " << plan.turrets << " reactors " << plan.reactors
                      << " converters " << plan.converters << "\n";
            Draw(plan);
        }
    }
    p.rows = 12;
    // 80% turret rule: up to 9 of 48 turret sites blocked still plans; 10 do not.
    for (int blockedTurrets : {4, 9, 10}) {
        int seen = 0;
        auto rocks = [&](Family f, const Slot&) { return f == SUPPORT && seen++ < blockedTurrets ? BLOCKED : FREE; };
        const Plan plan = Generate(Point{1000, 1000}, 0, false, p, rocks);
        check(plan.accepted == (blockedTurrets <= 9), "80% turret share");
        if (plan.accepted) check(plan.turrets == 48 - blockedTurrets, "blocked turrets dropped one by one");
    }
    // Reactor ground partly blocked: the plan moves reactors to other flush sites and still holds ten.
    {
        int reactorAsks = 0;
        auto cliff = [&](Family f, const Slot& s) { return f == REACTOR && s.centre.x2 > 1000 && reactorAsks++ < 6 ? BLOCKED : FREE; };
        const Plan plan = Generate(Point{1000, 1000}, 0, false, p, cliff);
        check(plan.accepted && plan.reactors >= 10, "blocked reactor ground routed around");
        if (argc > 1) { std::cout << "reactors with six blocked on +x: " << plan.reactors << "\n"; Draw(plan); }
    }
    // Transitory eco on reactor ground is CLEARABLE: the sites stay, flagged for reclaim.
    {
        auto wind = [](Family f, const Slot&) { return f == REACTOR ? CLEARABLE : FREE; };
        const Plan plan = Generate(Point{1000, 1000}, 0, false, p, wind);
        check(plan.accepted && plan.reactors == 12 && plan.clearable == 12, "clearable sites kept and counted");
    }
    // Ranking: more reactors first, then fitting turrets, then size.
    {
        Plan a, b;
        a.reactors = 12; a.turrets = 40; a.turretsPlanned = 48;
        b.reactors = 12; b.turrets = 32; b.turretsPlanned = 32;
        check(Better(RankOf(a, 5.0f), RankOf(b, 1.0f)), "a 40-turret 4x12 beats a full 4x8");
        b.reactors = 11;
        check(Better(RankOf(a, 5.0f), RankOf(b, 1.0f)), "more reactors first");
    }
    check(!Generate(Point{0, 0}, 5, false, p, free).accepted, "invalid facing refused");
    std::cout << checks << " air pad checks; " << failures << " failures\n";
    return failures != 0;
}
