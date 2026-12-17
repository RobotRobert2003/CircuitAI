// Front radar (owner, 2026-10-27; systems/combat/front_radar.as): long-range
// radars (armarad / corarad / legarad) just behind our front-most mexes and
// guns, on top of the porc chain's one per well-funded defence point.
namespace Global { namespace FrontRadar {
    bool Enabled = false;                  // on in experimental_balanced
    bool Report = false;                   // log the radar census even while Enabled is off (baseline tests)
    bool FrontRoleOnly = true;             // only a FRONT orders them; every role still reports its radars to allies
    // The ladder: step k wants k+1 of our long-range radars standing at the front
    // once the sustained (10 s minimum) metal and energy income reach it.
    array<float> Metal = { 60.0f, 100.0f, 150.0f, 220.0f };
    array<float> Energy = { 1200.0f, 2000.0f, 3000.0f, 4500.0f };
    float Depth = 1500.0f;      // anchors (finished mexes and guns) up to this much farther from the enemy than our front-most one are front
    float Back = 450.0f;        // the radar stands this far behind its anchor, toward our start
    float Spacing = 2200.0f;    // no front radar this close to another long-range radar, ours or an allied SMRTBARb's
    float MaxThreat = 1.0f;     // enemy surface threat at the site above this: that anchor is skipped for now
    float Shake = 200.0f;       // native looks this far round the site for room
    int FailSeconds = 180;      // a site whose order died with no radar is skipped this long
    int LostSeconds = 600;      // a spot where one of our long-range radars died is skipped this long, doubled per further loss there
    int LostMaxSeconds = 2400;  // cap on that doubling
    int OrderSeconds = 300;     // an order with no radar frame near its site this long after it was placed is aborted
    int ReportSeconds = 120;    // census line interval
    int BroadcastSeconds = 60;  // our radar list goes to the allies at least this often
    // Ghost radars (owner, 2026-10-27): the FRONT commander's "radar_ghost" ladder rung
    // (commander.json front_ladder) puts a T1 radar where it reaches the last-known
    // images of enemy structures that neither our team's radar nor LOS covers now.
    bool GhostEnabled = false;          // on in experimental_balanced
    float GhostRadarRange = 2100.0f;    // T1 radar (armrad / corrad / legrad) radardistance
    float GhostT2RadarRange = 3500.0f;  // long-range radar radardistance
    float GhostCoverage = 0.85f;        // an image within this fraction of a radar's range counts as reached
    float GhostTravel = 800.0f;         // the commander walks at most this far to the site
    float GhostMaxThreat = 1.0f;        // enemy surface threat at the site above this: skipped
    float GhostShake = 96.0f;           // native looks this far round the site for room
    float GhostSiteRadius = 192.0f;     // the radar goes no further than this from the shaken site (with GhostShake under the 315 range margin); no room there fails the order
    float GhostSpacing = 1000.0f;       // no ghost radar within this of another radar of ours (T1 or long-range, frames too) or an ally's
    float GhostFailRadius = 400.0f;     // a failed order blocks sites this close to it
    int GhostMaxCandidates = 48;        // unreached images considered per ask
    int GhostIntervalSeconds = 20;      // least time between two ghost radar orders of this AI
    int GhostOrderSeconds = 60;         // native timeout of the order; one with no radar frame this long after it was placed is aborted
    int GhostFailSeconds = 180;         // a spot whose order died with no radar is skipped this long
    int GhostAllySeconds = 90;          // an allied SMRTBARb's ghost order counts as a radar this long
    int GhostAllySpacingSeconds = 180;  // ...and keeps our sites GhostSpacing away this long (allies' T1 radars are not broadcast); 600 rejected most sites near allies (2026-10-28 diagnostics)
    // Forward radar (owner 2026-10-28): the most forward scouted enemy base stays under radar, overlap allowed
    float ForwardBand = 1200.0f;        // images this much further from our start than the nearest one still count as the forward base
    float ForwardTurn = 0.45f;          // radians: a hot site is turned this far round the image, per step
    int ForwardTurns = 3;               // steps each way (2 until fwd5)
    float ForwardTravel = 3500.0f;      // a builder walks at most this far to the forward site (5000: long cross-map walks died; 2500 until fwd5)
    float ForwardCommanderTravel = 1500.0f; // ...and the FRONT commander this far (2500 starved its own ghost rung)
    // Owner 2026-12-16 (cap radars at 3, All That Glitters: one Legion AI's forward T2 radars stacked 8 in one patch,
    // each placed a radar range back from a slightly different image): a site with this many of our radars
    // (finished or not, T1 or long range) within ForwardSiteCapRadius is skipped and the site turns round the image. 0: off
    int ForwardSiteCap = 3;
    float ForwardSiteCapRadius = 1000.0f;
    // Owner 2026-12-16: no forward site within this of one of our radars (finished or not) or of a forward site
    // ordered in the last ForwardRecentSeconds (its frame may not be in the last scan). 0: off
    float ForwardMinSpacing = 300.0f;
    int ForwardRecentSeconds = 180;
    float ForwardFromFront = 2500.0f;   // the site must lie this close to one of our front structures (FrontRadar anchors); at 1500 it was behind all 3,981 no-site scans (fwd4)
    float ForwardMaxThreat = 4.0f;      // enemy surface threat above this at a forward site or on the walk to it: skipped (1.0 in fwd4 lost more builders)
    bool ForwardT2 = true;              // T2 builders put a long-range radar GhostT2RadarRange back from the forward image (fwd4: ~half of T1 orders died with no radar)
    int ForwardStartSeconds = 300;      // no forward orders before this
    int ForwardBackoff = 15;            // after a forward order ends with no radar the next waits this, doubling per failure
    int ForwardBackoffMax = 60;         // 180: the backoff was the largest "with a site" block (fwd4)
    int ForwardCommanderWait = 30;      // the FRONT commander takes a forward site only after it stood this long with no builder order
    int ForwardOrderSeconds = 120;      // an order with no frame this long after it was placed is dropped
    float GhostPathStep = 200.0f;       // the walk to the site is sampled this often for enemy surface threat (GhostMaxThreat)
} }
