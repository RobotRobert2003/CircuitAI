// Site safety for TECH's big build sites (owner, 2026-12-15): the lolcannon program
// (Ragnarok armvulc, Calamity corbuzz, Starfall legstarfall) and the 6-LRPC block
// (Basilica armbrtha, Basilisk corint, Olympus leglrpc); names from units.json.
// Policy: systems/construction/site_safety.as.
namespace Global {
namespace SiteSafety {
    bool On = true;
    // A live ground fight at a site: enemy armed mobile ground units (seen or on radar) within
    // FightRadius whose metal cost adds up to FightEnemyCost, or FightLosses of our own units
    // lost within FightRadius in the last FightLossWindowSeconds (armed aircraft not counted).
    float FightRadius = 1400.0f;
    float FightEnemyCost = 1200.0f;
    int FightLosses = 5;
    int FightLossWindowSeconds = 90;
    // Our side of the map: a site more than PorcAheadMax ahead of our porc front line
    // (PorcFrontLine) is refused; with no porc line near it, a site nearer the nearest enemy
    // start than MidlineShare of the way from that start to our nearest start is refused.
    float PorcAheadMax = 300.0f;
    float MidlineShare = 0.5f;
    // The crews' flight from home: enemy air threat along it (AirThreatAlong) above
    // AirRouteThreat, AirRoutePadding either side, refuses the site.
    float AirRoutePadding = 192.0f;
    float AirRouteThreat = 0.5f;
    // owner 2026-12-16: the lolcannon sites' limit (headless Swirly Rock: a Legion Starfall refused all 129
    // candidates for threat 2-5, a fighter or two, for 49 minutes; real air forces measured 35-52). The
    // LRPC block keeps AirRouteThreat.
    float CannonAirRouteThreat = 10.0f;
    // A site moved after a give-up (losses, threat, porc) is never further from home than the one it
    // replaces minus StepBackElmos; with none so near, the search steps back further at once.
    float StepBackElmos = 150.0f;
    // Owner 2026-12-15: the step-back limit (and the deeper back level it pushed the search to) is
    // lifted StepCapResetSeconds after it was last set, in case our forces have moved forward again.
    int StepCapResetSeconds = 180;
    // After a move (or a fight at the site before anything stands), the crews wait at home until
    // the site has been safe HoldQuietSeconds in a row; HoldMaxSeconds unsafe moves it one step back.
    int HoldQuietSeconds = 20;
    int HoldMaxSeconds = 120;
}
}
