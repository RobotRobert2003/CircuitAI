// Lane porc artillery (owner 2026-12-14; systems/production/lane_porc_arty.as).
namespace Global { namespace LanePorcArty {
    bool Enabled = true;
    // behaviour.json "squad_formations" template of the squad: t2_artillery's members, bombarding from 98% of
    // the true (height-aware) reach. Missing template: the squad falls back to t2_artillery.
    string Template = "lane_porc_artillery";
    // Heavy laser towers, checked against BAR language/en/units.json 2026-12-14: armhlt Overwatch, corhlt Warden
    // ("Area Control Laser Tower"), armfhlt Manta, corfhlt Coral ("Floating Heavy Laser Tower"). Legion has none:
    // its porc counts by metal.
    array<string> HeavyLasers = {"armhlt", "corhlt", "armfhlt", "corfhlt"};
    int HeavyLaserCount = 2;               // this many counted heavy laser towers of one enemy in our lane trigger it ...
    float MetalShare = 1.0f;               // ... or that enemy's counted lane porc metal >= HeavyLaserCount x the cheapest
                                           //     heavy laser tower's metal (armhlt 440 on 12-14: 880) x this share
    float LaneHalfWidth = 900.0f;          // porc this far or less off our lane is in it ...
    bool NearestLaneOnly = true;           // ... unless an allied FRONT lane passes nearer to it (that is their lane)
    float PorcMaxRange = 1500.0f;          // porc = enemy ground-armed statics with at most this reach (no supers)
    float ScanSeconds = 5.0f;              // enemy porc census
    int MaxSquads = 1;                     // squads per game (one per triggering enemy, at most this many)
    float RetrySeconds = 30.0f;            // a squad that could not be queued (nothing buildable) is tried again this late
    float LogSeconds = 60.0f;              // census line while not triggered
} }
