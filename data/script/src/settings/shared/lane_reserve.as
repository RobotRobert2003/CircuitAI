// Lane reserve (owner 2026-12-06; systems/combat/lane_reserve.as, native control/group/ReserveSquads.cpp).
namespace Global { namespace LaneReserve {
    bool Enabled = true;
    string Template = "lane_reserve";      // behaviour.json "squad_formations"; no template, no reserve
    float TakeShare = 0.25f;               // this share of the eligible units we produce joins the reserve (every 4th)
    // Owner 2026-12-06: "This lane reserve will also recruit 25% of rezzed units by that AI into its ranks."
    float RezTakeShare = 0.25f;            // this share of our eligible resurrected units joins (own running count)
    float RezReadyHealth = 0.6f;           // a rezzed unit still retreating to repair is judged once this healthy ...
    int RezWaitSeconds = 120;              // ... or after this long, whichever comes first
    float CapShare = 0.30f;                // the reserve stops recruiting at this share of our mobile army's metal
    int RecruitDelaySeconds = 3;           // a new unit is judged this long after it is finished (other owners first)
    float ScanSeconds = 3.0f;              // porc, jammer and army census, then the post is sent again
    float BehindPorc = 100.0f;             // the post stands this far behind the furthest front porc (toward our start)
    float LaneHalfWidth = 2500.0f;         // porc this far or less off our start -> enemy start axis is lane porc
    float PorcMaxRange = 1500.0f;          // porc = our ground-armed statics with at most this reach (no supers)
    float MinBuildShare = 0.05f;           // a porc frame counts once this far built ("reinforce building porc")
    float FrontBand = 700.0f;              // front porc: within this of the furthest one along the axis ...
    float FrontRadius = 1600.0f;           // ... and this close to it
    int FrontMax = 16;                     // at most this many front porc are guarded
    float JammerSearch = 1600.0f;          // a static jammer of ours this close to the post ...
    float JammerShare = 0.75f;             // ... keeps the post within this share of its jam radius
    float JammerMinRadius = 200.0f;        // a static whose jam radius is smaller is no jammer (headless 12-06: radius-8 statics pinned the post)
    // Not recruited: Ambassador armmerl, Negotiator corvroc, Boreas legavroc (owner); the mobile antinukes Umbrella
    // armscab, Saviour cormabm, Hera legavantinuke (MobileAntiNuke drives them). Checked against units.json 2026-12-06.
    array<string> Excluded = {"armmerl", "corvroc", "legavroc", "armscab", "cormabm", "legavantinuke"};
    float LogSeconds = 30.0f;
} }
