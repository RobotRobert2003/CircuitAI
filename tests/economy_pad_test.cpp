#include "circuit/terrain/EconomyPad.h"
#include <iostream>
#include <string>
using namespace circuit::economy_pad;
// Draws a plan: N turret, A reactor, C converter (one letter per 16-elmo cell)
static void Draw(const Plan& plan) {
    const Rect b = plan.bounds;
    std::vector<std::string> grid(b.Depth(), std::string(b.Width(), '.'));
    for (const auto& s : plan.sites) {
        const Rect r = RectFromCentre(s.slot.centre, s.slot.footprint, s.slot.facing);
        const char ch = s.family == SUPPORT ? 'N' : s.family == REACTOR ? 'A' : 'C';
        for (int z = r.minZ; z < r.maxZ; ++z) for (int x = r.minX; x < r.maxX; ++x) {
            char& cell = grid[z - b.minZ][x - b.minX];
            cell = cell == '.' ? ch : '!';
        }
    }
    for (const auto& row : grid) std::cout << row << "\n";
}
int main(int argc, char**) {
    int failures = 0, checks = 0;
    auto check = [&](bool v) { ++checks; if (!v) ++failures; };
    const Footprint nano{3,3}, afus{6,6}, conv{4,4};
    for (int shape = 0; shape < 2; ++shape) for (int facing = 0; facing < 4; ++facing) for (bool mirror : {false, true}) {
        const int cols = shape == 0 ? 4 : 2, rows = shape == 0 ? 4 : 8;
        const Plan plan = Generate({1000, 1000}, facing, mirror, nano, afus, conv, cols, rows, 2, 2, 2, 400, 8);
        int n = 0, a = 0, c = 0;
        for (const auto& s : plan.sites) { n += s.family == SUPPORT; a += s.family == REACTOR; c += s.family == CONVERTER; }
        check(n == 16 && a == 4 && c >= 16);
        // no two footprints overlap; every reactor reached by at least 8 turrets; every slot aligned
        for (size_t i = 0; i < plan.sites.size(); ++i) {
            const auto& si = plan.sites[i];
            check(IsAligned(si.slot.centre, si.slot.footprint, facing));
            if (si.family == REACTOR) check(SupportInReach(plan, si.slot.centre, 400) >= 8);
            for (size_t j = i + 1; j < plan.sites.size(); ++j)
                check(!Overlaps(RectFromCentre(si.slot.centre, si.slot.footprint, facing),
                    RectFromCentre(plan.sites[j].slot.centre, plan.sites[j].slot.footprint, facing)));
        }
        // the first layer of converters is flush against the turret block: some converter touches it
        if (argc > 1 && facing == 0 && !mirror) { std::cout << (shape == 0 ? "4x4" : "2x8") << " converters " << c << "\n"; Draw(plan); }
    }
    check(Generate({0,0}, 5, false, nano, afus, conv, 4, 4, 2, 2, 2, 400, 8).sites.empty());
    std::cout << checks << " economy pad checks; " << failures << " failures\n";
    return failures != 0;
}
