// Site priority (owner, 2026-12-18; systems/construction/site_priority.as): for TECH, once
// MinGantries of our gantries stand and the 10 s minimum metal income holds MinMetalIncome,
// clearing a lolcannon site (until our first lolcannon stands) and the second LRPC block's site
// (until it stands) takes the ground of any gantry cluster that has not started yet; while it
// searches or clears, no new gantry cluster is planned over that ground (the keep-out list).
namespace Global { namespace SitePriority {
    bool Enabled = true;
    int MinGantries = 2;                  // our own gantries finished and alive
    float MinMetalIncome = 600.0f;        // 10 s minimum metal income (Economy::GetMinMetalIncomeLast10s)
    bool Lolcannon = true;                // the lolcannon program, until one of ours stands
    bool LrpcSecond = true;               // the LRPC block program while block 2 is placed, until it stands
    int MaxYieldsPerSearch = 1;           // unstarted gantry clusters yielded by one site search
    int MaxYieldsPerProgram = 3;          // ... and in all, per beneficiary until it stands
    int KeepOutMax = 8;                   // yielded rectangles gantry planning steps around
    int KeepOutLingerSeconds = 60;        // the keep-out list empties this long after the gate went off
    // an allied Fusion Reactor (an "lc." request of round FusionRound+) is given only while its owner's
    // 10 s minimum energy income less its output stays this far above that AI's lolcannon
    // MinEnergyIncome gate (owner 2026-12-18; our own fusions in our own rounds have no such guard)
    float FusionEnergyMargin = 500.0f;
} }
