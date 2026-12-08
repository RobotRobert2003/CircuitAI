namespace Global { namespace DefensiveGroups {
    bool Enabled = true;
    float Boundary = 0.4f;            // normalized home -> enemy progress
    float ContactRadius = 1000.0f;
    int BrushSustainSeconds = 30;
    int BrushMinEnemies = 8;
    int QuietSeconds = 90;
    int InterceptFronts = 2;
    int BrushLanes = 2;               // impacted lane and nearest living FRONT
    // Owner 2026-12-06: two battlegroups defend: Commander Intercept (a push with an enemy commander) and
    // Brush Guard (a push without one). FRONT Home Defense was removed. Brush Guard is answered by the two
    // nearest living FRONTs, bot FRONTs included (their labs build AirEmergencyDefenseUnits); true restores
    // the old vehicle-FRONT-only Brush Guard.
    bool BrushVehicleOnly = false;
    // Owner 2026-12-07: a Brush Guard is filled once one AI has admitted this many units to it (standing units
    // plus factory recruits, all paths). Then it never recruits again: losses are not replaced and the AI's
    // factories return to normal battlegroup and unit production while the group fights on. 0 = no cap.
    // Owner 2026-12-08: raised 30 -> 45 ("raise brush guard cap to 45 units").
    int BrushMaxMembers = 45;
    // Owner 2026-12-08 (King's Assault: AI 14 fed 55 Grunts to one Brush Guard and 49 to one Commander
    // Intercept): "no more than 60% of the total count grunts, and fill in rest with thugs and other units
    // from t1 & t2" (Legion: Alaris, mix in Karkinos). No single unit type may make up more than MixMaxShare
    // of a Brush Guard or Commander Intercept (living members plus pending recruits). The share is enforced
    // once the group, counting the new unit, reaches MixMinGroup units; smaller groups take anything.
    // Standing units over the share stay with the normal army; a factory whose pick is over the share builds
    // the least-represented MixFill unit it can build instead.
    float MixMaxShare = 0.6f;
    // 5 -> 3 after the Forge test 2026-12-08: groups losing units as fast as they gather stayed under 5
    // living members, so a Brush Guard took 38 Incisors and nothing else.
    int MixMinGroup = 3;
    // T1 and T2 ground fighters that bot labs (rotated together with AirEmergencyDefenseUnits) and vehicle
    // plants (when their pick is over the share) fill groups with. Each factory uses the ones it can build.
    // Names checked against language/en/units.json 2026-12-08:
    // Cortex: Thug corthud, Aggravator corstorm, Grunt corak, Fiend corpyro, Brute corraid, Incisor corgator,
    //   Pounder corlevlr, Lasher cormist, Sumo corcan, Termite cortermite, Tiger correap.
    // Armada: Mace armham, Centurion armwar, Rocketeer armrock, Pawn armpw, Stout armstump, Blitz armflash,
    //   Janus armjanus, Whistler armsam, Welder armzeus, Sprinter armfast, Gunslinger armmav, Bull armbull,
    //   Jaguar armlatnk.
    // Legion: Karkinos legkark, Satyr leglob, Phobos legcen, Ballista legbal, Decurion leggat, Helios leghelios,
    //   Alaris leghades, Lance legrail, Hoplite legstr, Phalanx legshot, Gladiator legaskirmtank.
    array<string> MixFill = { "corthud", "corstorm", "corak", "corpyro", "corraid", "corgator", "corlevlr", "cormist",
        "corcan", "cortermite", "correap",
        "armham", "armwar", "armrock", "armpw", "armstump", "armflash", "armjanus", "armsam", "armzeus", "armfast",
        "armmav", "armbull", "armlatnk",
        "legkark", "leglob", "legcen", "legbal", "leggat", "leghelios", "leghades", "legrail", "legstr", "legshot",
        "legaskirmtank" };
    int MinGroup = 5;                 // same muster as air emergency
    float GroupCostRatio = 0.5f;
    float BrushCostRatio = 1.1f;       // unused since 2026-12-06: Brush Guard launches on the Intercept ratios below
    int GatherSeconds = 45;
    // Owner 2026-12-06 (Coastlines Dry, second rule; replaces the 12-unit / 1.0x commander-metal gate):
    // both defense groups use it (Brush Guard: the pushing force's count and metal; never a timeout).
    // An intercept launches once ALL AIs answering the same commander together have mustered at their
    // rallies at least InterceptCountRatio x the commander's attacking escort count AND
    // InterceptCostRatio x the escort's metal. The commander itself is excluded from both (the native
    // pressure scan already counts only the armed mobile ground units around it). Every responder
    // launches on the leader's common clock. InterceptMinGroup is only a floor for a near-lone commander.
    // InterceptGatherSeconds 0 = no timeout (launch only on the ratio rule).
    float InterceptCountRatio = 0.75f;
    float InterceptCostRatio = 0.75f;
    int InterceptMinGroup = 5;
    int InterceptGatherSeconds = 0;
    int InterceptTimeoutMinGroup = 8;
    // Owner 2026-12-06: a launched intercept whose commander has been out of sight this long becomes a lane
    // battlegroup (Frontline Assault down its lane) instead of waiting at the last sighting. 0 = off.
    int InterceptLostSeconds = 45;
    // Owner 2026-12-06: the ended intercept's survivors: this share (by metal) to the lane reserve, the rest a
    // caution lane battlegroup on this template (each unit fires from max range, the group moves as one).
    float InterceptReserveShare = 0.25f;
    string InterceptLaneTemplate = "lane_caution";
    // Owner 2026-12-06: a gantry builds T3 for an intercept only before launch and while the operation's living +
    // pending T3 members are under this; then it returns to normal production.
    int InterceptGantryMax = 6;
    // Owner 2026-12-06: FRONT land fighters idle (no order) within IdleSweepRadius of our start for IdleSweepSeconds,
    // at least IdleSweepMin of them, become a lane battlegroup (DefensiveGroups::IdleSweep). Needs the 12-06 DLL (IdleArmy).
    bool IdleSweep = true;
    int IdleSweepSeconds = 90;
    float IdleSweepRadius = 2500.0f;
    int IdleSweepMin = 4;
    // Owner 2026-12-06: T1 vehicle plants answering an intercept keep these pairs level: Blitz = Stout,
    // Incisor = Brute, Helios + Alaris (combined) = Decurion. "|" joins units that count together on the
    // fast side; the plant builds the side with fewer units (fast side first on a tie). Same faction order.
    array<string> InterceptVehicleFast = {"armflash", "corgator", "leghelios|leghades"};
    array<string> InterceptVehicleSlow = {"armstump", "corraid", "leggat"};
    float RallyBehind = 1000.0f;
    // Owner 2026-12-06 (Swirly Rock: too few rez bots to repair after each brush pass): one rez bot per
    // CrewPerUnits members, CrewMin..CrewMax; allied rez-bot donations are asked whenever the crew is short of
    // that (was: only below CrewMin, max 6, all on the single most damaged unit).
    int CrewMin = 3, CrewMax = 12;
    int CrewPerUnits = 3;
    float CrewBehind = 250.0f;
    int LaneSearchSteps = 2;
    int ArtilleryRetrySeconds = 60;
    int InterceptBotLanes = 3;
    int InterceptBotBatch = 8; // grouped donation, within the requested 6-10
    int InterceptBotLeaseSeconds = 30;
    array<string> InterceptBots = {"armpw", "corak", "legcen"};
    string InterceptTemplate = "commander_intercept";
    string BrushTemplate = "brush_guard";
    array<string> Medium = {"armstump", "corraid", "leggat"};
    array<string> T1Ranged = {"armsam", "cormist", "legrail", "legbar"};
    array<string> T1Riot = {"armjanus", "corlevlr", "leghelios"};
    array<string> Heavy = {"armbull", "correap", "legaheattank"};
    // Same faction order as Heavy. This is a one-time completed opening batch;
    // subsequent support recruitment retains the heavy-tank percentage rules.
    array<string> T2Opening = {"armlatnk", "corsala", "legaskirmtank"};
    array<int> T2OpeningCount = {10, 5, 10};
    array<string> T2Support = {"armlatnk", "armmart", "corgol", "legmed", "legamcluster"};
    array<string> Radar = {"armseer", "corvrad", "legavrad"};
    array<string> Jammer = {"armjam", "coreter", "legavjam"};
    array<string> Flak = {"armyork", "corsent", "legvflak"};
} }
