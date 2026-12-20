namespace Global { namespace DefensiveGroups {
    bool Enabled = true;
    float Boundary = 0.4f;            // normalized home -> enemy progress
    float ContactRadius = 1000.0f;
    // Owner 2026-12-18 (White Fire Remake AI 15: "make sure brush guard production works for t1 pushes and t2
    // pushes when they're past 40% of the map to our base"): a no-commander push of any tier on our side of
    // Boundary that killed something there opens a Brush Guard once its force (BrushMinEnemies units, or the
    // brush_guard template's brush_min_metal) has held BrushSustainSeconds; it no longer has to keep growing
    // (DLL Growth::Observe). 30 -> 15 s.
    int BrushSustainSeconds = 15;
    int BrushMinEnemies = 8;
    // Owner 2026-12-18 (White Fire Remake AI 15 kept its T2 plant on the artillery screen while a push walked into
    // its base): "Have the artillery battlegroup production halted and remembered when an attack comes close (the
    // kind that summons a defensive squad, like brush guard)". While this AI answers a Commander Intercept, a Brush
    // Guard still defending (not yet a Frontline Assault) or an allied AIR's emergency, and ArtyHaltResumeSeconds
    // after the last one ends, no artillery battlegroup production runs: the artillery screen orders nothing and its
    // unstarted orders are cancelled; a gathering T2 artillery squad cancels its unstarted orders, keeps its
    // members at the rally and its missing ones on its list, and re-orders them when the halt ends (its gather
    // clock stops meanwhile); no new artillery squad roll (T2 tank mass, T3 shift, T2 bot lab) or lane porc
    // artillery squad starts, and the rolls wait for the halt to end instead of being lost. Log [DefensiveGroups]
    // "artillery production halted/resumed", [FRONT][ArtySquad] "paused/resumes".
    bool ArtyHaltOnDefense = true;
    int ArtyHaltResumeSeconds = 20;
    // Owner 2026-12-18: "the proper course was to make a brush guard against t2 and immediately hammer out bulls and
    // jaguars". A T2 vehicle plant answering a Brush Guard builds its faction's heavy and fast T2 tanks at once,
    // mixed BrushFastPerHeavy : 1 (Armada Bull armbull / Jaguar armlatnk, Cortex Tiger correap / Salamander corsala,
    // Legion Prometheus legaheattank / Gladiator legaskirmtank; checked against language/en/units.json); its radar,
    // jammer and flak come only once this AI has BrushUtilityAfter tanks (living + ordered) in the group, and no
    // artillery support is ordered for it.
    int BrushUtilityAfter = 6;
    // Owner 2026-12-19: "3 jaguars for every 2 bulls" (fast T2 tanks per heavy in that answer, T3 shift included).
    float BrushFastPerHeavy = 1.5f;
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
    // Owner 2026-12-19 (All That Glitters, AI 13): "The unit mix rule doesn't apply until the defense has more than
    // 10 units and always exempts the heavy/light tank pair." 3 -> 12: the share is checked only once the group
    // already holds more than 10 units (living members plus pending recruits), i.e. from the 12th unit on. The
    // Brush Guard T2 tank pair is exempt at any size (DefensiveGroups::Recruit pair=true).
    int MixMinGroup = 12;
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
        "legaskirmtank",
        // Owner 2026-12-11: "add hounds recluse Sheldon's and Arquebus to both battlegroups" (T2 ranged bots;
        // checked against language/en/units.json: Hound armfido, Recluse armsptk, Sheldon cormort, Arquebus legsrail).
        "armfido", "armsptk", "cormort", "legsrail",
        // Owner 2026-12-11: Goblin (leggob, units.json) added so both battlegroups can use it.
        "leggob" };
    // Owner 2026-12-11: "have the sending FRONTS build fewer grunt/pawm/goblin/blitz/incisor when the enemy is
    // composed of over 33% of centurion + pounder. They are antispam weapons and trade too well against those
    // units. Cap the listed 5 at 25% of battle group composition until centurion and pounder percent diminishes."
    // Both Commander Intercept and Brush Guard: while more than AntiSpamEnemyShare of the armed-looking mobile
    // ground enemies (no builders, no aircraft) within AntiSpamEnemyRadius of the push are AntiSpamUnits, the
    // AntiSpamPrey types together may make up at most AntiSpamPreyMaxShare of the group (living members plus
    // pending recruits, the new one counted). Factories then build the least-represented other MixFill fighter;
    // allied bot donations switch to a non-prey bot. Re-read every AntiSpamSampleSeconds; with no enemy in
    // sight the last reading stays. Names checked against language/en/units.json 2026-12-11:
    // Grunt corak, Pawn armpw, Goblin leggob, Blitz armflash, Incisor corgator; Centurion armwar, Pounder corlevlr.
    array<string> AntiSpamPrey = {"corak", "armpw", "leggob", "armflash", "corgator"};
    array<string> AntiSpamUnits = {"armwar", "corlevlr"};
    float AntiSpamEnemyShare = 0.33f;
    float AntiSpamPreyMaxShare = 0.25f;
    float AntiSpamEnemyRadius = 2500.0f;
    int AntiSpamSampleSeconds = 5;
    int AntiSpamMinEnemies = 6;       // fewer mobile ground enemies in reach: the last reading stays
    // Owner 2026-12-11: "I'd like more unit variety in the groups such that units like arquebus, hounds, and
    // Sheldon's, and recluses regularly get built for both battlegroups by fronts that have made it to t2."
    // A T2 bot lab answering either battlegroup builds the least-represented RangedT2Bots unit it can (ties keep
    // this order) while those units are under RangedT2Share of the group (living plus pending, the new one
    // counted); then it goes back to the mixed list. Hera 12-11: before this, T2 bot labs made 24 battlegroup
    // units in one game and only 2 were Sheldons.
    array<string> RangedT2Bots = {"armfido", "armsptk", "cormort", "legsrail"};
    float RangedT2Share = 0.3f;
    // Owner 2026-12-11: "Don't count the grunts, pawns, incisors, blitzes, alaris, Phobos, Helios, and goblins ...
    // against the unit caps for both groups. They are good for vision and damage absorb. But the main killing
    // power will be from the t2 units ... Commander intercept and brush guard should stop building them when
    // each AI has at most 40 of them per AI." LightUnits never count toward BrushMaxMembers; factories stop
    // building them for either battlegroup once this AI has LightMaxPerAI of them in its battlegroups (living
    // members plus pending recruits) and build the group's other units instead. 0 = no limit.
    // Names checked against language/en/units.json 2026-12-11: Grunt corak, Pawn armpw, Incisor corgator,
    // Blitz armflash, Alaris leghades, Phobos legcen, Helios leghelios, Goblin leggob.
    array<string> LightUnits = {"corak", "armpw", "corgator", "armflash", "leghades", "legcen", "leghelios", "leggob"};
    int LightMaxPerAI = 40;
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
    // Owner 2026-12-11: count 0.75 -> 0.60 ("minimum 60% of local enemy unit count, and minimum 75% of
    // local enemy metal value").
    float InterceptCountRatio = 0.60f;
    float InterceptCostRatio = 0.75f;
    // Owner 2026-12-18 (Moonshine replay: AI 15 launched with 1,665 metal into 8 Centurions and the commander, 1,890
    // metal; "AI is responding with a high bonus and multiple AI, so it should be able to overwhelm"): a push heavy
    // in Centurion + Pounder (the AntiSpamHeavy rule) needs this x the escort's metal instead of InterceptCostRatio,
    // and the gather timeout then needs that metal too. 0 = InterceptCostRatio, timeout without metal.
    float InterceptAntiSpamCostRatio = 1.0f;
    // Owner 2026-12-18 (Moonshine replay, AI 14: 201 factory recruits joined two launched Commander Intercepts and
    // each walked alone into 15-22 Centurions; 62 units, 8,305 metal lost 10-15 min): a recruit for a launched
    // intercept waits at a gather point behind the squad, out of enemy threat, and goes in once ReinforceBatchMin
    // recruits stand within ReinforceArrive of that point. 0 = off (each joins the squad at once).
    int ReinforceBatchMin = 5;
    float ReinforceArrive = 400.0f;
    // Owner 2026-12-18 (same replay: rallies 57-544 elmos from a 13-22 Centurion ball, Centurion range 325; the
    // rally only stepped out of turret reach): a rally, or a reinforcement gather point, steps RallyPorcStep toward
    // our start, at most RallyThreatSteps times, while the threat map shows more than RallyThreatMax surface threat
    // there (any enemy unit or turret in reach). < 0 = off.
    float RallyThreatMax = 1.0f;
    int RallyThreatSteps = 15;
    // Owner 2026-12-19 (Moonshine replay-copy arena: a Brush Guard against 12-16 Centurions parked ~550 from our
    // factories held 0-3 of 8-10 units at its rally for 4-6 minutes; members died 350-500 forward of the rally as
    // created). Until launch, script re-pins the rally every RallyRepinSeconds (native drift no longer moves it):
    // RallyBehind behind the current site, GatherFallBack further toward our start for every GatherLossBack
    // members lost before launch (at most GatherFallSteps times), then out of enemy threat. 0 = off.
    int RallyRepinSeconds = 2;
    int GatherLossBack = 3;
    float GatherFallBack = 500.0f;
    int GatherFallSteps = 3;
    // Owner 2026-12-19 (same arena: the commander stood ~1,200 behind its push as an unidentified radar dot, so
    // no intercept opened until 8:45): native reports the nearest unidentified ground dot behind a brush push
    // (within intercept_contact_radius); one fast unit (ProbeMaxCost or cheaper; else the fastest member of a
    // Brush Guard keeping ProbeMinMembers) goes to look, for at most ProbeSeconds, one probe at a time, the next
    // no sooner than ProbeCooldownSeconds after the last start. ProbeSeconds 0 = off.
    int ProbeSeconds = 60;
    int ProbeLostSeconds = 10;
    int ProbeCooldownSeconds = 20;
    float ProbeMaxCost = 400.0f;
    int ProbeMinMembers = 4;
    // Owner 2026-12-19 (Esker Creek: 14-16 Centurions with no commander walked from AI 14's lane into TECH's base;
    // "translate how to kill centurion attacks quickly to the non-commander defending battlegroup"):
    //  - BrushAntiCenturion: a Brush Guard against a Centurion + Pounder push (AntiSpamHeavy) gets the intercept's
    //    rules: the full metal gate (InterceptAntiSpamCostRatio) and the Deep Push depth boost and extra lanes;
    //  - BrushOutlivesIntercept: an ending Commander Intercept no longer ends a Brush Guard sharing its squad (Esker
    //    11:21: 39 committed units dissolved, the Brush Guard reopened with none and launched after TECH's Fusion
    //    died). The Brush Guard keeps the units it admitted in a squad of its own; the intercept's own units still
    //    join the artillery screen (owner 2026-12-12: an ended intercept is never handed to a Brush Guard);
    //  - CoalitionGatherNeedCap: the coalition's gather share counts against at most this x the unit need, not
    //    every committed unit (Esker 11:18: 38 committed against a need of 8 waited for 29 at the rally).
    bool BrushAntiCenturion = true;
    // Round 8 (Esker arena, round 7: the depth boost doubled a Brush Guard's need while TECH's base burned): the
    // Brush Guard keeps the full metal gate and the extra lanes but not the depth boost unless this is on.
    bool BrushDeepBoost = false;
    // Round 9 (Esker: the Centurions killed nothing on the way, so no brush push was admitted until TECH's base
    // died): a seen Centurion/Pounder mass on our side of Boundary is called as a brush push without kills
    // (HeavyMass in systems/combat/defensive_groups.as). MassMinCount 0 = off.
    int MassMinCount = 8;
    float MassMinMetal = 1500.0f;
    // Round 10: an unlaunched Brush Guard against such a mass re-pins its rally ahead of the push when the mass moves
    // MassAheadMinMove+ in MassAheadSeconds toward an ally's start within MassAheadRange (cosine MassAheadCos+).
    // MassAheadSeconds 0 = off. Off since round 12: on the Esker arena the rally on the mass's walk (round 10) lost
    // 10.4-11.8k metal and the rally at the threatened base (round 11) 9.3-11.6k, against 7.5-8.3k for round 9; the
    // units crossed the Centurions' walk on the way and launched later.
    int MassAheadSeconds = 0;
    float MassAheadMinMove = 150.0f;
    float MassAheadRange = 6000.0f;
    float MassAheadCos = 0.7f;
    float MassAheadBaseOffset = 700.0f;   // round 11: the rally stands this far from the threatened start toward the mass
    // Owner 2026-12-19 (Swirly Rock: AI 10's Brush Guard refilled for 9 minutes against a commander parked at 56%
    // behind its porc): a launched Brush Guard with a seen enemy commander within BrushRetreatRadius standing past
    // BrushRetreatProgress for BrushRetreatSeconds ends, and its units join the artillery screen down the lane
    // (BrushRetreatTick). BrushRetreatProgress 0 = off.
    float BrushRetreatProgress = 0.5f;
    float BrushRetreatRadius = 3000.0f;
    int BrushRetreatSeconds = 20;
    bool BrushOutlivesIntercept = true;
    float CoalitionGatherNeedCap = 1.5f;
    // Owner 2026-12-11 (Hera Planum live, teams 10 and 12: each AI answered three or four defense operations at
    // once, brush-10, brush-12, comm-27111 and comm-9538, each in its own squad with its own leader and launch
    // clock, so part of an army held at a rally while another part attacked; team 12's main army never joined
    // and held while teams 10 and 11 lost theirs): "the lane under threat and 1 nearby lane (sometimes more)
    // should already count their combined strength ... then coordinate their combined armies to attack at the
    // same time with their full units". With Coalition on:
    //   - one battlegroup per AI per front: a defense operation opening within CoalitionRadius of one this AI
    //     already answers shares that operation's squad (a Commander Intercept drives it over a Brush Guard);
    //   - while an operation gathers, every CoalitionPullSeconds this AI pulls its standing fighters within
    //     CoalitionPullRadius of the site (MixFill types count for Brush Guard too) and whole lane battlegroups
    //     (Intercept Lane Attack, Idle Sweep) standing within CoalitionRadius, each one whole or not at all;
    //   - each AI reports its committed strength (all members, wherever they are) beside its strength at the
    //     rally; a leader whose coalition is still short of the ratios after CoalitionWidenSeconds calls one
    //     more FRONT lane, up to CoalitionMaxLanes;
    //   - the launch needs the ratios at the rallies; once any member of the coalition launches, every leader
    //     sharing that squad gives its own go, so all squads commit together with all their units; a Brush
    //     Guard launches without its repair crew CoalitionCrewWaitSeconds after the go.
    bool Coalition = true;
    float CoalitionRadius = 3500.0f;
    float CoalitionPullRadius = 5000.0f;
    int CoalitionPullSeconds = 5;
    int CoalitionWidenSeconds = 30;
    int CoalitionMaxLanes = 3;
    int CoalitionCrewWaitSeconds = 5;
    // Before launch, hold the biggest escort estimate this long when the escort drops out of sight.
    int CoalitionEnemyHoldSeconds = 30;
    // Owner 2026-12-11 (second pass): "The entirety of the forces should be counted against the minimum 60% units
    // and 75% enemy metal gates to attack": the gate counts every committed member, wherever it stands. Once it
    // passes, the coalition waits until CoalitionGatherShare of the committed units stand at the rally, at most
    // CoalitionGatherSeconds, so the whole force arrives together.
    float CoalitionGatherShare = 0.75f;
    int CoalitionGatherSeconds = 20;
    // Owner 2026-12-11: "The brush guard should be merged into a commander intercept battle group if a commander
    // is detected among the attackers": a Commander Intercept opening near our Brush Guard moves that battlegroup
    // whole into a new Commander Intercept battlegroup (its fan, dodge and attack windows), launched if it was.
    bool InterceptMergesBrush = true;
    // Owner 2026-12-18 (Moonshine Run quejour, Pawn Retreat Vic/Aslan: commander pushes deep into our lanes while
    // our raider waves (FrontTankMass/FrontOpener batches, native raid squads) were elsewhere): "converting
    // nearby/within half a map raider groups into commander hunting ... battlegroups bearing down on the commander",
    // then "a similar battlegroup to commander-intercept but named differently since it involves an earlier attack
    // and a mostly unescorted commander, or lightly escorted commander. It should dive commanders like
    // commander-intercept". Commander Dive: when the first responder calls a Commander Intercept before
    // DiveEarlySeconds of game time, or on a commander escorted by at most DiveMaxEscort armed ground units, it also
    // calls a Commander Dive ("dive-<commander>", its own battlegroup). Every AI that has a raider group (native RAID /
    // ATTACK squad task, or a FrontOpener batch still gathering) whose centre stands within DiveMapShare x the
    // longer map side of the commander opens its share and moves those groups in whole, every DivePullSeconds,
    // before and after launch. A dive takes only raider groups (no lane squads, standing units or bot requests);
    // it musters, launches and dives like Commander Intercept. The intercept itself no longer takes raider groups.
    bool CommanderDive = true;
    float DiveMapShare = 0.5f;
    int DivePullSeconds = 5;
    int DiveEarlySeconds = 360;
    int DiveMaxEscort = 4;
    // Owner 2026-12-18 (Moonshine arena, reach-fix build): a dive is opened while the commander is inside Boundary,
    // but it ended "released" 1 s after launch every time, because the commander stepped back past Boundary (0.4 of
    // the way home -> enemy) and CommanderInterceptState read that as "left". A dive bears down on the commander
    // ("dive commanders"), so it ends only past DiveBoundary.
    float DiveBoundary = 0.75f;
    // Owner 2026-12-20 (Stronghold 12-19: AI 10/11's dives held their Blitz at the rally for 10 minutes, the escort
    // gate never passed): "having the originating factory restock the dive to its necessary numbers to kill a
    // commander ... so that it launches, and then it launches". The numbers are the D-gun ring arena's (12-19, the
    // commander D-guns every raider in range, 3 of 3 reps): 8 Blitz, 10 Incisors, 12 Alaris kill it. A dive
    // launches once that many raiders are committed (DiveKillCounts of its raider kind, the coalition counts every
    // AI's share) with CoalitionGatherShare at the rally; the escort gate does not apply to a dive. While short,
    // the factory that built most of the dive's raiders (any of our factories that builds them, if it is gone)
    // builds that raider for it: its living members plus orders, plus the allies' reported shares. 0 counts or
    // DiveRestock=false: the escort gate as before and no restock.
    array<string> DiveKillRaiders = {"armflash", "corgator", "leghades"};
    array<int> DiveKillCounts = {8, 10, 12};
    bool DiveRestock = true;
    // Owner 2026-12-20: "when a waiting dive loses members, release them to any existing commander-intercept or
    // brush guard". A dive that loses a member before launch ends; its survivors join our nearest Commander
    // Intercept, else our nearest Brush Guard (no fall-back of the dive's rally). With neither open the dive
    // keeps waiting and its factory restocks the loss.
    bool DiveReleaseOnLoss = true;
    // Owner 2026-12-11: "ignore ... threats from unreachable or long-pathing land bases by land": a FRONT seat
    // whose land route to the site is over ResponseMaxDetour x the straight line (and the line over
    // ResponseDetourMinDistance) never answers it; no seat left = the threat is ignored. 0 = off.
    // Owner 2026-12-16 (Rock Jungle AI 13: the land route from its seat round a lake to an enemy commander was
    // ~1.6 x the straight line, under the old 2.0, so its 9 Blitz and 13 more answered across the water and were
    // stranded on their own shore): 1.5. The same limit drops a standing unit (CoalitionPull, recruits) whose own
    // land route to the site is that long.
    float ResponseMaxDetour = 1.5f;
    float ResponseDetourMinDistance = 1500.0f;
    // Owner 2026-12-16: a Commander Intercept opens only when one of our units reaches the commander's spot
    // within this radius: the native intercept ends an operation whose target no member reaches exactly (radius
    // 0), so opening one at 250 pulled 22 units off their lane only to end it the next second.
    // Owner 2026-12-18: the native intercept now keeps its target within behaviour.json intercept_reach_radius
    // (200), so the opening test uses the same radius. Keep the two equal.
    float InterceptReachRadius = 200.0f;
    // 2026-12-18: with no eligible unit left to test the path, our ground commander tests it (Moonshine arena)
    bool InterceptReachByCommander = true;
    // Owner 2026-12-11: "Retreats should be at most 300 Elmos behind the front line, so that large mobile units
    // are not too far away to re-engage": a gathering rally more than RallyMaxBehindFront behind our porc front
    // line (PorcFrontLine) moves forward toward the site until it is not, but never into known enemy porc reach
    // and never closer than RallyMinFromSite to the site. < 0 = off; no porc line near the rally = unchanged.
    float RallyMaxBehindFront = 300.0f;
    float RallyMinFromSite = 400.0f;
    int InterceptMinGroup = 5;
    // Owner 2026-12-14 (Rock Jungle AI 14: comm-17443 gathered 15:15-18:30+, unit gate met 19/18 but metal stuck near
    // half while the escort grew 4,230 -> 14,155 metal): a Commander Intercept launches InterceptGatherSeconds after
    // it opened once its unit gate is met (committed units >= the InterceptCountRatio need, and at least
    // InterceptTimeoutMinGroup at the rally), whatever the metal. Was 0 (no timeout).
    int InterceptGatherSeconds = 90;
    int InterceptTimeoutMinGroup = 8;
    // Owner 2026-12-14 ("artillery under fire should be engaged/charged, not sat in"): a gathering group (either
    // kind) shelled at its rally for ShelledLaunchSeconds (BattleSquadShelled: hits from enemies beyond the hit
    // member's reach) launches once its unit gate is met and its committed metal is at least ShelledMetalShare of
    // the metal gate. Otherwise the native squad moves its rally out of the shooters' reach (shelled_pull_seconds
    // in the template). 0 = off.
    int ShelledLaunchSeconds = 8;
    float ShelledMetalShare = 0.5f;
    // Owner 2026-12-18 (Thermal Shock: comm-9680 and comm-21121 launched five times with 0-7 units at the rally
    // against a dozen Centurions; the committed members walked in one by one and died piecemeal): the coalition
    // fallback, the gather timeout and the shelled launch also need LaunchRallyShare of the unit need standing at
    // the rally, and the shelled launch counts rally metal only. 0 = off (committed units anywhere count).
    float LaunchRallyShare = 1.0f;
    // A coalition responder still mustering after the leader's go gets the go repeated only once LateBatchMin of
    // its units stand at its rally (all of its committed units when it has fewer). 0 = off (sent in at once).
    int LateBatchMin = 5;
    // Owner 2026-12-18 Lane Curtail (Moonshine Run: the edge lane FRONT kept making T1 constructors to grow its
    // economy while the push stood in its lane; "curtail constructor production when the lane is pushed in that
    // far. Not 40% but whatever the actual % was where the beamers were built"). The lane is pushed in when enemy
    // armed ground units and structures worth CurtailMinMetal stand at or behind CurtailProgress (team home -> enemy
    // progress, as Boundary) within CurtailLaneWidth sideways of our start; losses of CurtailLossMetal (a ledger
    // halving every CurtailLossSeconds, 0 = off) curtail too. Then, and CurtailHoldSeconds after, T1 labs make no
    // T1 constructors but FRONT's commander-group replacement (or with the metal bank full).
    bool Curtail = true;
    int CurtailSampleSeconds = 3;
    float CurtailProgress = 0.31f;     // Moonshine Run: the Beamers stood at 27-30%
    float CurtailLaneWidth = 1500.0f;
    float CurtailMinMetal = 600.0f;
    float CurtailLossMetal = 2500.0f;
    int CurtailLossSeconds = 60;
    int CurtailHoldSeconds = 45;
    // Owner 2026-12-18 Deep Push (Moonshine Run: human 0 struck deep with the commander, T1.5 porc and Centurions;
    // "AI is responding with a high bonus and multiple AI, so it should be able to overwhelm"). Per Commander
    // Intercept, every DeepSampleSeconds: depth = how far past Boundary toward our start the push stands (0 at the
    // boundary, 1 at our start), and the enemy armed structures within DeepPorcRadius of it.
    //  - each such structure counts DeepPorcCount escort units and DeepPorcWeight x its metal;
    //  - the unit and metal need grow x (1 + DeepBoost x deepest depth);
    //  - InterceptFronts + DeepExtraLanes x deepest depth FRONT lanes answer;
    //  - with porc there, ground labs keep DeepAntiPorcShare of the group in DeepAntiPorc (they outrange Beamer 490,
    //    Twin Guard 490, Cacophony 575, Warden and Overwatch 620);
    //  - with porc there or a push deeper than DeepHoldDepth, the intercept ends only past Boundary + DeepChase.
    bool DeepPush = true;
    int DeepSampleSeconds = 3;
    float DeepPorcRadius = 1200.0f;
    int DeepPorcCount = 2;
    float DeepPorcWeight = 1.5f;
    float DeepBoost = 1.0f;
    int DeepExtraLanes = 2;
    float DeepHoldDepth = 0.3f;
    float DeepChase = 0.15f;
    float DeepAntiPorcShare = 0.35f;
    // Shellshocker, Wolverine, Lance (T1); Mauser, Quaker, Cleaver, Sheldon, Hound, Arquebus (T2): units.json 12-18
    array<string> DeepAntiPorc = {"armart", "corwolv", "legrail", "armmart", "cormart", "legamcluster", "cormort",
        "armfido", "legsrail"};
    // Owner 2026-12-06: a launched intercept whose commander has been out of sight this long becomes a lane
    // battlegroup (Frontline Assault down its lane) instead of waiting at the last sighting. 0 = off.
    int InterceptLostSeconds = 45;
    // Owner 2026-12-08 (Supreme Isthmus: two intercept groups idled on a commander walking the sea floor): an
    // intercept, launched or still gathering, whose commander stays under water this long ends the same way
    // (land weapons cannot target it). 0 = off.
    int InterceptUnderwaterSeconds = 15;
    // Owner 2026-12-06: the ended intercept's survivors: this share (by metal) to the lane reserve, the rest a
    // caution lane battlegroup on this template (each unit fires from max range, the group moves as one).
    float InterceptReserveShare = 0.25f;
    string InterceptLaneTemplate = "lane_caution";
    // Owner 2026-12-12 (Supreme Isthmus lag: brush-14 inherited a merged Commander Intercept squad and flooded
    // 860 orders/s): an ended Commander Intercept never hands its squad back to a Brush Guard. Its survivors
    // (every unit of the squad, the merged Brush Guards' too) join this AI's one artillery screen battlegroup
    // on ScreenTemplate: artillery at the back by its usual target priorities, the rest a screen in front,
    // the group fighting down the land lane nearest it. While it stands, our existing factories add the
    // ScreenArtillery units (least represented first) until ScreenArtilleryMax of them live or are ordered,
    // at most ScreenPendingMax orders at a time. Def IDs checked against language/en/units.json:
    // Mauser armmart, Starlight armmanni, Ambassador armmerl, Sharpshooter armsnipe, Fatboy armfboy,
    // Negotiator corvroc, Quaker cormart, Banisher corban, Tremor cortrem, Tzar corgol, Mammoth corsumo,
    // Sheldon cormort, Arbiter corhrk, Incinerator leginc, Belcher legbart, Inferno leginf, Thanatos leghrk,
    // Arquebus legsrail, Cleaver legamcluster, Boreas legavroc, Prometheus legaheattank.
    bool Screen = true;
    string ScreenTemplate = "artillery_screen";
    // Owner 2026-12-16 (Salt Reef AI 14: 12-13 guns behind 2-4 Tzars; the screen died and the guns went with it):
    // screen first. ScreenArtillery is the guns; ScreenHulls the screen, built (least represented first, ties in
    // list order) whenever the squad's screen hulls, living + ordered, are fewer than ScreenPerGun x its guns.
    // Checked against language/en/units.json: Tzar corgol, Mammoth corsumo, Sumo corcan, Tiger correap,
    // Fatboy armfboy, Bull armbull, Welder armzeus, Gunslinger armmav, Incinerator leginc, Prometheus legaheattank,
    // Belcher legbart, Hoplite legstr, Phalanx legshot.
    array<string> ScreenArtillery = {"armmart", "armmanni", "armmerl", "armsnipe", "corvroc", "cormart",
        "corban", "cortrem", "cormort", "corhrk", "leginf", "leghrk", "legsrail", "legamcluster", "legavroc"};
    array<string> ScreenHulls = {"corgol", "corsumo", "corcan", "correap", "armfboy", "armbull", "armmav", "armzeus",
        "leginc", "legaheattank", "legbart", "legstr", "legshot"};
    float ScreenPerGun = 0.5f;
    int ScreenArtilleryMax = 16;
    int ScreenPendingMax = 2;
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
    // Owner 2026-12-09 (Swirly Rock 12-08, team 11: the rally of a Commander Intercept sat 643 from a Bulwark and
    // 581 from a Scorpion; 21 members died there before launch, 4 Ambassadors among them): the rally steps
    // RallyPorcStep further toward our start, up to RallyPorcSteps times, while any known enemy armed
    // structure (seen or ghost, exact height-aware reach, ground range <= RallyPorcMaxRange so LRPCs and
    // super weapons do not count) reaches it within RallyPorcMargin. Brush Guard rallies the same way.
    float RallyPorcMargin = 150.0f;
    float RallyPorcStep = 200.0f;
    int RallyPorcSteps = 15;
    float RallyPorcMaxRange = 1800.0f;
    // Owner 2026-12-09: long-range launchers keep their siege job; a Commander Intercept never takes a
    // standing one (Ambassador, Negotiator, Boreas, Arbiter, Thanatos).
    array<string> InterceptSkip = {"armmerl", "corvroc", "legavroc", "corhrk", "leghrk"};
    // Owner 2026-12-08 (water/mountain reach): a FRONT seat answers a Commander Intercept or Brush Guard only
    // when its start has a land route to the site (lane grid, its start lab's movement class) and that route
    // takes at most ResponseMaxTravelSeconds at the mean speed of the AirEmergencyDefenseUnits its start lab
    // builds (ResponseFallbackSpeed elmos/s when it builds none). Seats rank by route length, not straight
    // distance. 0 = no time limit (cut-off seats are still skipped). Shared with the air emergency ranking.
    int ResponseMaxTravelSeconds = 150;
    float ResponseFallbackSpeed = 50.0f;
    // Owner 2026-12-06 (Swirly Rock: too few rez bots to repair after each brush pass): one rez bot per
    // CrewPerUnits members, CrewMin..CrewMax; allied rez-bot donations are asked whenever the crew is short of
    // that (was: only below CrewMin, max 6, all on the single most damaged unit).
    int CrewMin = 3, CrewMax = 12;
    // Owner 2026-12-17: "area-repair for 3+ rezbots at the same time": a crew of this many bots or more works in
    // teams of at least this many, each on one shared repair-with-area order; the area covers the squad's damaged
    // members plus RepairAreaPad elmos (engine clamps to 128-1000).
    int RepairAreaMin = 3;
    float RepairAreaPad = 150.0f;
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
    // Owner 2026-12-16: "These commander intercept and brush guard defends battlegroups leave a lot of metal. Let's
    // have a special battlegroup of rezbots follow after them reclaiming or rezzing all the metal"
    // (systems/combat/defend_salvage.as). Each Commander Intercept / Brush Guard squad this AI drives gets a
    // salvage crew of its own rez bots (separate from the repair crew above, which repairs members): one bot per
    // SalvagePerUnits members, SalvageMin..SalvageMax. Idle own rez bots are taken first (never the repair crew's
    // or the commander group's); while short, one of our T1 bot labs builds one (at most SalvagePendingMax orders
    // at a time). The crew walks SalvageBehind behind the squad (toward our start, stepped back while any enemy
    // reaches the spot) and works the wrecks within SalvageRadius of the squad and SalvageTrailRadius of the
    // points it passed (one every SalvageTrailSeconds, the last SalvageTrailMax), best value per distance first.
    // Resurrect or reclaim: a wreck whose unit costs at least SalvageRezMinMetal is resurrected while energy is
    // at least SalvageRezEnergy of storage; with metal storage at SalvageFullMetal or more (reclaim would be
    // wasted) every resurrectable wreck is resurrected while energy is at least SalvageFullEnergy, and nothing
    // is reclaimed; else the wreck is reclaimed. Inside short enemy porc reach a wreck is always reclaimed.
    // Safety: no wreck within SalvageReachMargin of the true (height-aware) ground reach of any known armed enemy,
    // unit or structure (the complement of the 98% firing rule), nor inside the rez keep-out (porc, enemy sight).
    // When the squad ends, its crew finishes the wrecks left on its trail for up to SalvageLingerSeconds (until
    // none is left for SalvageDoneSeconds) and then goes back to ordinary rez bot work. Unit names checked against
    // language/en/units.json 2026-12-16: Lazarus armrectr, Graverobber cornecro, Zagreus legrezbot.
    bool Salvage = true;
    // Owner 2026-12-17: "area rez for 3+ rezbots simultaneously, and area reclaim for 3+ rezbots simultaneously":
    // a salvage crew has at least 3 bots, and when one opens or joins an area order every free crew bot joins it.
    int SalvageMin = 3, SalvageMax = 6;
    int SalvagePerUnits = 8;
    float SalvageBehind = 450.0f;
    float SalvageRadius = 1000.0f;
    // Owner 2026-12-17: "They should get their own special bulk orders": the crew shares one area order
    // (resurrect or reclaim) of this radius at a time, in its own pool (SalvagePoolBase + squad), so the
    // general bulk orders (rez_bulk.as) never join it and the crew never joins theirs.
    float SalvageArea = 350.0f;
    int SalvagePoolBase = 100000;
    float SalvageTrailRadius = 700.0f;
    int SalvageTrailSeconds = 6;
    int SalvageTrailMax = 20;
    float SalvageTrailStep = 250.0f;   // a trail point is kept only after the squad moved this far
    float SalvageReachMargin = 100.0f;
    float SalvageRezMinMetal = 200.0f;
    float SalvageRezEnergy = 0.5f;
    float SalvageFullMetal = 0.9f;
    float SalvageFullEnergy = 0.3f;
    int SalvageScanSeconds = 2;        // a bot with no job looks again this often
    int SalvageJobSeconds = 60;        // one reclaim or resurrect order
    float SalvageLeash = 3000.0f;      // a job this far from the squad (or the last trail point) is dropped
    bool SalvageProduce = true;
    int SalvagePendingMax = 1;
    int SalvageLingerSeconds = 180;
    bool SalvageWreck = true;          // owner 2026-12-18: rez bots to the end of an intercepted commander's fight
    int SalvageDoneSeconds = 20;
    int SalvageLog = 1;                // [DefendSalvage] lines
} }
