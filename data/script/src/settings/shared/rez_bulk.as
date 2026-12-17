// Owner 2026-12-17: "In order to speed up our idle rezbots that are waiting for orders, when rezbots of an AI
// number 3 or more, give them more bulk rez & reclaim orders IE the same order given to 3-10 at once and with
// an emphasis that we never have an idle rezbot for more than 2 seconds." Policy: systems/construction/rez_bulk.as.
// Rez bots (checked in language/en/units.json): armrectr = Lazarus, cornecro = Graverobber, legrezbot = Zagreus.
namespace Global {
namespace RezBulk {
    bool Enabled = true;
    int MinBots = 3;                  // the AI's own rez bots before bulk orders start
    int GroupMax = 10;                // bots on one order (the owner's 3-10)
    float SearchRadius = 4000.0f;     // wrecks this far from an idle bot are looked at
    float AreaRadius = 400.0f;        // the area order's circle (shrinks to the enemy-reach clearance)
    float ReachMargin = 100.0f;       // kept outside every known armed enemy's true reach by this much
    float RezMinMetal = 60.0f;        // a wreck is raised only if its unit costs at least this much metal
    float RezEnergy = 0.3f;           // energy storage share to resurrect (below: reclaim)
    float FullMetal = 0.9f;           // metal storage share at which only resurrections are given
    int JobSeconds = 60;              // an order's timeout
    int NoJobRetrySeconds = 2;        // a bot that got nothing is looked at again after this
    int Log = 1;                      // 1: orders + a census line every 60 s
}
}
