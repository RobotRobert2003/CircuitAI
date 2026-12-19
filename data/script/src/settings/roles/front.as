// FRONT defaults. Namespaces and mutable values are API-compatible.
// Profile hooks/JSON loaders may override these; do not reapply defaults at runtime.
// Role entry: ../../roles/front/front.as
namespace Global {
namespace RoleSettings {
namespace Front {
            // Economy T2 constructors upgrade nearby owned mexes before geo,
            // factory support or generic work. Zero disables this priority.
            float LocalMexUpgradeRadius = 1200.f;
            float FactoryFacingAdvance = 1024.f;
            bool FactoryLayoutsEnabled = true;
            int FactorySupportRows = 4; // reserved growth, not an instruction to build all turrets
            // D-486: fill mode. While metal floats (10 s minimum income at least
            // FillIncome, and the bank at least FillBank of storage or spare
            // income at least FillSpare, energy not stalling) base constructors
            // build construction turrets into every reserved factory turret slot,
            // the T1 cluster first, then the T2 cluster even before its plant;
            // at most FillWorkers at once; off FillHoldSeconds after it stops.
            bool FillEnabled = true;
            float FillIncome = 30.0f;
            float FillBank = 0.75f;
            float FillSpare = 10.0f;
            int FillWorkers = 2;
            float FillHoldSeconds = 20.0f;
            float FactoryUtilityBlastMargin = 32.f;
            // D-459: the opening builder's walking budget when FRONT plans
            // its first district; later factories keep their district slot.
            float FactoryTravelSeconds = 3.0f;
            // D-461: with no factory standing after this many seconds, the
            // commander takes the queued start factory itself. 0 disables.
            float StartFactoryTakeoverSeconds = 60.0f;
            // D-494: before the first factory the commander takes no mex farther than
            // this from the start; it builds the factory first (0 disables).
            float StartFactoryMexRadius = 900.0f;
            int StartFactoryOrderSeconds = 300;          // D-494: the planned start factory order's timeout
            float StartFactoryGraceSeconds = 60.0f;      // D-494: INV-267 allows this long past the takeover
            float StartFactoryRetrySeconds = 5.0f;       // D-494: after an order died without a frame
            float StartFactoryShake = 256.0f;            // D-494: the ordinary site's search radius round the start
            float FactoryProductionBudgetShare = 0.65f;
            // D-468, INV-252: a construction turret holding a repair order on a
            // target outside its reach this long is logged as a violation
            // (native releases it on the task's next update).
            float TurretRepairReachGraceSeconds = 5.0f;
            float FactoryT1BudgetShare = 0.6f;
            float BaseSupportRadius = 1000.0f; // first land constructor stays with home economy
            bool GeothermalEnabled = true;
            uint GeothermalBuilders = 2;
            float GeothermalRadius = 3200.0f;
            // FRONT funds a T1 vent over three minutes while reserving half
            // its conservative income for units and ordinary energy growth.
            float GeothermalBudgetSeconds = 180.0f;
            float GeothermalIncomeFraction = 0.5f;
            float GeothermalBootstrapEnergy = 120.0f;

            // D-463: the T1 energy seat. It first builds a free geothermal
            // vent within EnergySeatGeoRadius of the factory that produced it.
            // When the map's average wind ((min + max) / 2) is above
            // EnergySeatWindAverage it builds wind turbines in dense blocks,
            // else native's energy choice. While energy income (lowest of the
            // last 10 s) is above EnergySeatReleaseIncome it does default work.
            // D-466: before any energy, the seat builds every unbuilt mex this
            // AI owns within EnergySeatMexRadius of its start (native
            // ownership and allied-territory rules, 3D reach).
            float EnergySeatMexRadius = 1000.0f;
            // A base mex order that ends without a mex (the same spot offered
            // again) skips that spot EnergySeatMexRetrySeconds x failures;
            // after EnergySeatMexAttempts failures the seat skips it for good.
            float EnergySeatMexRetrySeconds = 60.0f;
            int EnergySeatMexAttempts = 3;
            float EnergySeatGeoRadius = 900.0f;
            // A geothermal order that ends without a geothermal (re-offered at
            // the same vent) backs off EnergySeatGeoRetrySeconds x failures;
            // after EnergySeatGeoAttempts failures the seat stops trying.
            float EnergySeatGeoRetrySeconds = 60.0f;
            int EnergySeatGeoAttempts = 3;
            // An own geothermal order not started (no frame) within this many
            // seconds is aborted and counted as a failure.
            float EnergySeatGeoOrderSeconds = 90.0f;
            float EnergySeatWindAverage = 7.0f;
            float EnergySeatReleaseIncome = 2000.0f;
            // D-463: the fifth T1 constructor builds T1 energy converters in
            // dense blocks (not on metal maps or with converters disabled)
            // until metal income (lowest of the last 10 s) first exceeds
            // ConverterSeatReleaseMetalIncome, then does default work for
            // good. A converter is ordered only with energy storage at least
            // ConverterSeatEnergyFill full and no stall; else it assists the
            // energy seat.
            bool ConverterSeatEnabled = true;
            float ConverterSeatReleaseMetalIncome = 60.0f;
            float ConverterSeatEnergyFill = 0.5f;
            // D-463 dense blocks: columns x rows touching footprints (no gap),
            // searched on a lattice behind the start position within
            // BaseSupportRadius. A block is kept when EcoBlockMinimumFill of
            // its slots reserve; a failed search retries after
            // EcoBlockRetrySeconds.
            int WindBlockColumns = 4;
            int WindBlockRows = 3;
            int ConverterBlockColumns = 4;
            int ConverterBlockRows = 3;
            float EcoBlockRearOffset = 192.0f;
            int EcoBlockSearchRings = 3;
            float EcoBlockMinimumFill = 0.75f;
            float EcoBlockRetrySeconds = 20.0f;
            float EcoBlockOrderSeconds = 120.0f;

            // Role switch cadence (seconds)
            int MinAiSwitchTime = 20;
            int MaxAiSwitchTime = 60;

            /******************** FRONT BASE SETTINGS ********************/
            // All settings applied to front role at game start, logic can change throughout game
            float AllyRange = 900.0f;

            /******************** FRONT MILITARY QUOTAS ********************/
            // Scout unit cap for FRONT role (defaults)
            // Attack gate (required power to trigger attack waves) (defaults)
            // Raid thresholds (power) (defaults)

            // Split thresholds by opening: bots vs vehicles.
            // These default to the baseline values above; tweak per-profile as needed.
            int MilitaryScoutCapBots = 7;
            int MilitaryScoutCapVehicles = 2;
            float MilitaryAttackThresholdBots = 12.0f;
            float MilitaryAttackThresholdVehicles = 30.0f;
            float MilitaryRaidMinPowerBots = 12.0f;
            float MilitaryRaidMinPowerVehicles = 40.0f;
            float MilitaryRaidAvgPowerBots = 60.0f;
            float MilitaryRaidAvgPowerVehicles = 180.0f;

            // Number of T1 scouts/raiders to rush from the very first T1 land factory
            // Only applies to the first T1 Bot Lab or Vehicle Plant built; subsequent factories use normal logic
            int ScoutRushCount = 1;

             /******************** FRONT NANO POLICY ********************/
            // How much income per additional T1 nano caretaker; and cap
            float NanoEnergyPerUnit = 150.0f; // energy per nano
            int NanoMaxCount = 200; 
            int NanoMinCount = 1;
            float NanoEnergyIncomeThresholdForMax = 2000.0f;
            // Reserves-based nano condition threshold
            float NanoBuildWhenOverMetal = 1000.0f;

            // Minimum constructor maintenance targets for factory recruitment
            int MinT1BotConstructorCount = 1;
            int MinT1VehicleConstructorCount = 1;

            // Minimum T2 constructor targets for FRONT role.
            // These mirror TECH's MinimumT2ConstructorBots but are scoped to FRONT so
            // front.as can enforce its own T2 constructor policy without cross-referencing.
            int MinT2BotConstructorCount = 1;
            int MinT2VehicleConstructorCount = 1;

            // Time triggers for T2 lab construction
            int TimeTriggerForFirstT2LabSeconds = 22 * 60; // 22 minutes
            // The time trigger above fires only while metal income is at least this (0 = no floor, as before).
            // Stops a FRONT that lost its base from ordering a T2 lab/plant at +3 metal right after rebuilding a T1 factory.
            float TimeTriggerForFirstT2LabMinMetalIncome = 0.0f;
            int TimeTriggerForT2EcoGatingSeconds = 20 * 60; // 20 minutes

            // Combat settings
            int DefaultT1CombatFireState = 3;

            // Start Caps
            int StartCapRezBots = 10;
            int StartCapT1AircraftPlants = 0;
            int StartCapNukeSilos = 0;

            // T3 gantries (owner, 2026-11-01; systems/production/front_gantry.as): build TECH's late heavies
            // (HeavyPair<Side>, HeavyMoated<Side> on a moated start), one unit per ask. false = native picker.
            bool GantryHeavies = true;
            // T3 rush opening (owner, 2026-11-18): the FRONT gantries' first GantryRushUnits units come from
            // TECH's T3Rush<Side> list (Razorback/Vanguard, Shiva/Catapult, Daedalus/Myrmidon), in turn, every
            // FRONT gantry together; then the heavies above. 0 = off.
            int GantryRushUnits = 10;
            // Gantry site clearing (owner, 2026-11-18; systems/construction/front_gantry_clear.as): when no reservable
            // gantry footprint is found round the gantry anchors, the nearest site whose only blockers are a few of
            // our own non-critical structures (rear T1 porc, T1 eco, T1 construction turrets, walls, T2 radar/jammer)
            // inside the footprint or the strip in front of its exit is cleared (allied SMRTBARbs give theirs, then
            // ours are reclaimed), checked reservable again and the gantry ordered there, facing that exit. Never
            // reclaimed: fusions, advanced fusions, antinukes, long-range AA, tactical/EMP launchers, nukes,
            // long-range plasma, factories, mexes, geos, energy storage, porc less than Global::PorcFrontLine::BehindMargin
            // (500) behind our porc front line (systems/world/porc_front_line.as) and porc in a cluster round one of
            // our factories. Log [GantryClear].
            bool GantryClear = true;
            int GantryClearMaxBlockers = 8;           // "a few": more of ours in the rectangle and the site is skipped
            float GantryClearMaxMetal = 2500.0f;      // ... or more metal than this in them
            float GantryClearExitLength = 160.0f;     // elmos of the strip in front of the gantry's exit side
            float GantryClearMargin = 16.0f;          // elmos round the footprint and the strip
            float GantryClearFactoryRadius = 640.0f;  // porc this close to one of our factories ...
            int GantryClearFactoryCluster = 4;        // ... with this many porc round that factory is its cluster: kept
            float GantryClearMaxSlope = 0.02f;        // engine slope (1 - cos) for the terrain pre-check
            float GantryClearMinFlat = 0.9f;          // share of the footprint at or under it
            float GantryClearReclaimSeconds = 120.0f; // a clearing round gives up after this
            float GantryClearBuilderRange = 2500.0f;  // mobile constructors this close to a blocker help
            int GantryClearBuildersPerBlocker = 2;
            int GantryClearMaxSites = 4;              // clearing rounds per FRONT before only engine-sited orders are left
            float GantryClearRetrySeconds = 60.0f;    // a search that found no site waits this long

            // FRONT nuclear silos (SiloGrid, NukeLimit 8, NukeMinSeconds 35 min, 175 M / 5000 E gates, SiloGrid* site search)
            // removed (owner 2026-11-18), to be refactored into another situation; restore from 040a722e7.
            // StartCapNukeSilos above keeps FRONT's native builders off silos.

            // T2 long-range AA (owner 2026-11-12; systems/construction/front_long_aa.as): Mercury / Screamer /
            // Xyston (armmercury / corscreamer / leglraa, 1600 M, 33k E, range 2400). Once the 10 s minimum metal
            // income is at least LongAAMetalIncome (100 m/s held 10 s), T2 constructors build one, then one more
            // per further LongAAMetalStep of that income, up to LongAALimit, one order at a time, spread at least
            // LongAASpacing apart round the eco anchor behind our start. Log [FRONT][LongAA].
            bool LongAA = true;
            float LongAAMetalIncome = 100.0f;   // owner 2026-11-12: 100 metal/s for 10 s
            float LongAAMetalStep = 100.0f;     // +1 allowed per 100 m/s more (100 -> 1, 200 -> 2, ...)
            int LongAALimit = 4;
            float LongAASpacing = 900.0f;       // range 2400: sites this far apart still overlap over the base
            int LongAAOrderTimeoutSeconds = 240;
            int LongAARetrySeconds = 20;        // after an order dies unbuilt

            // Edge AA (owner 2026-12-09; systems/construction/front_edge_aa.as): against heavy transport commander drops
            // that hug a side edge (Glacial Gap 12-10: Hephaestus loaded 2:10, flew the top edge 2:40-4:25, dropped
            // in the AI's corner), the FRONT nearest each map edge (not the enemy's back edge) orders 2 T1 AA turrets (Nettle / Thistle / Bramble,
            // range 765, air sight 700) EdgeAAInset in from that border beside its start, from EdgeAAOrderSeconds.
            // Log [FRONT][EdgeAA].
            bool EdgeAA = true;
            int EdgeAAOrderSeconds = 120;        // 2:00, standing by ~3:00-3:30 (drops 4:25-8:40)
            int EdgeAATickSeconds = 5;           // the order tick (one order at a time)
            float EdgeAAMaxDistance = 3500.0f;   // an edge farther than this from its nearest FRONT start is left alone
            int EdgeAAForceSeconds = 30;         // after this, a busy constructor not on a framed build takes it
            float EdgeAAInset = 250.0f;          // range 765 reaches the border and 500 past the turret inland
            float EdgeAAMaxInset = 600.0f;       // walking in from a wet border for a dry site, at most this far
            float EdgeAASpacing = 400.0f;        // apart along the edge: both fire at a transport together
            float EdgeAASiteRadius = 250.0f;     // a T1 AA of ours this near a site stands for it
            int EdgeAAOrderTimeoutSeconds = 150;
            int EdgeAARetrySeconds = 30;         // a site whose order died unbuilt
            int EdgeAARebuildSeconds = 60;       // a lost turret is rebuilt after this
            int EdgeAARebuilds = 2;              // at most this many rebuilds per FRONT

            // Dynamic Quota Settings
            float DynamicQuotaEnemyCostAttackThresholdMultiplier = 1.0f;
            float DynamicQuotaEnemyCostWithdrawThresholdMultiplier = 0.8f;
            float UnderpoweredAttackQuota = 100.0f;
            float UnderpoweredRaidMinQuota = 100.0f;
            float UnderpoweredRaidAvgQuota = 200.0f;
            int DynamicQuotaDelaySeconds = 2 * 60;

            // Economy Scaling Limits
            float MetalIncomePerLab = 35.0f;
            // Owner (2026-11-09): FRONT starts its gantry once metal income holds 125+ and energy income 2300+ (5000 until later 11-09)
            // for 10 continuous seconds each (min of the last 10 s). Played (merge1108-ab): with smrt-test's eco
            // the native gate at 250 opened 250 times and no gantry was ever picked; 250 from smrt-test, 225 from 2026-10-25
            float MetalIncomeForGantry = 125.0f;
            float EnergyIncomeForGantry = 2300.0f;
            // Owner 2026-11-24 (Tartar, team 13 held 9-10k metal and a full energy bank for 7 min at +73..133
            // metal): the income gate is waived while the metal bank holds this many gantries' metal cost and
            // the energy bank is at least GantryBankEnergyFill of storage. 0 turns the waiver off.
            float GantryBankMetalCosts = 1.0f;
            float GantryBankEnergyFill = 0.5f;
            // Owner (2026-10-25): without the eco ladder, the T2 constructors order the gantry themselves at
            // MetalIncomeForGantry (roles/front/front.as Front_TryLadderGantry), not the native factory switch
            bool DirectGantry = true;
            // Owner (2026-10-16): once a fusion stands FRONT reclaims its winds and solars, those within
            // ReclaimNearFactoryRadius of a factory first (played: Fatboys boxed in by advanced solars and
            // winds round the labs), advanced solars too at ReclaimAdvSolarMargin or with an advanced fusion.
            // Off here, on in experimental_balanced (systems/construction/front_reclaim.as).
            bool ReclaimT1EnergyAfterFusion = false;
            float ReclaimT1EnergyMargin = 1.25f;    // energy income without winds/solars covers the pull by this
            float ReclaimAdvSolarMargin = 1.5f;     // ... without advanced solars as well
            float ReclaimNearFactoryRadius = 900.0f;
            float ReclaimEnergyRadius = 3000.0f;   // from the worker
            int ReclaimEnergyConcurrent = 3;
            // Owner (2026-12-07, Tartar Steppe AI 14: coracv 15866 left advanced solar 30028 for other work while
            // construction turrets stood in reach): our construction turrets join every structure this reclaim
            // retired, with or without a constructor on it. One target per ReclaimTurretSeconds, round robin;
            // a turret helps when the target is within its build distance + ReclaimTurretMargin.
            bool ReclaimTurretHelp = true;
            int ReclaimTurretSeconds = 2;
            float ReclaimTurretMargin = 64.0f;
            // Owner (2026-11-27): the bank also passes the test: energy at ReclaimBankFill of storage or more
            float ReclaimBankFill = 0.5f;
            // Owner (2026-11-27): once a fusion stands no wind, solar, advanced solar or T1 converter is
            // ordered by anyone (native caps 0 and Global::energyAllowed); they reopen if every fusion is gone
            bool NoT1EcoAfterFusion = false;
            // Ally factory paths (owner, 2026-11-27; systems/team/ally_paths.as): every T2 lab and gantry's exit
            // lane and route, shared with the allies; FRONT eco blocks stay off them, and FRONT reclaims the T1 eco
            // standing on one first. AllyPathBlockPad: extra clearance round a planned block.
            bool AllyPaths = false;
            float AllyPathExitLength = 1600.0f;
            float AllyPathRouteLength = 3000.0f;
            float AllyPathHalfWidth = 160.0f;
            float AllyPathGantryHalfWidth = 224.0f;
            float AllyPathScanSeconds = 10.0f;
            float AllyPathBlockPad = 32.0f;
            // Owner (2026-10-16, 2026-10-17): FRONT's eco climbs to a gantry. Three fusions (winds, solars,
            // advanced solars and T1 converters reclaimed once the first stands), one advanced fusion, a
            // second (the fusions reclaimed as it builds), then the gantry, its EcoLadderGantryNanos turrets
            // ordered from the moment it is framed. T2 converters from the first fusion while energy would
            // be wasted (EcoLadderT2ConverterEnergy, EcoLadderT2ConverterReserve); past two advanced fusions,
            // one more at a time until metal income reaches EcoLadderGantryMetalIncome, which the gantry
            // waits for; once it stands with its turrets, advanced fusions resume. Converters only with the
            // energy bank at EcoLadderConvertBankPercent. The stage caps the native eco too (fusions 3,
            // advanced fusions 2, then EcoLadderMaxAdvFusions). Off here, on in experimental_balanced
            // (systems/construction/front_eco_ladder.as). Log [FRONT][Eco].
            bool EcoLadder = false;
            float EcoLadderFusionMetalIncome = 20.0f;     // first, second and third fusion
            float EcoLadderAdvFusionMetalIncome = 30.0f;  // first and second advanced fusion
            float EcoLadderStoredFraction = 0.3f;         // or a bank of this share of its metal cost
            int EcoLadderT1Converters = 5;                // unused since 2026-10-17 (no T1 converters once a fusion stands)
            int EcoLadderT2ConvertersTwoFusions = 2;      // unused since 2026-10-17 (surplus-based)
            int EcoLadderT2ConvertersPerAdvFusion = 3;    // unused since 2026-10-17 (surplus-based)
            int EcoLadderMaxT2Converters = 30;
            // T2 converters from the first fusion: one more while energy income beats the pull by a
            // converter's draw plus this reserve and the bank is at EcoLadderConvertBankPercent (owner, 2026-10-17)
            float EcoLadderT2ConverterEnergy = 600.0f;
            float EcoLadderT2ConverterReserve = 200.0f;
            float EcoLadderConvertFullPercent = 0.9f;     // or one more whenever the energy bank is this full
            int EcoLadderMaxAdvFusions = 8;               // past two, one after another while metal income is under the gantry's, and after it
            int EcoLadderGantryNanos = 6;                 // caretaker turrets on the gantry before advanced fusions resume
            // owner, 2026-10-26 (gantry turrets first): every FRONT builder (T2 constructors too) helps a gantry
            // turret frame before the gantry frame, and up to EcoLadderGantryNanoParallel turret orders go out at once
            bool EcoLadderGantryNanoFirst = false;
            int EcoLadderGantryNanoParallel = 3;
            int EcoLadderFrameHelpers = 4;                // the ladder's constructors on a reactor frame at a time
            float EcoLadderFrameHelpRadius = 3000.0f;     // a frame this near the constructor
            float EcoLadderConvertBankPercent = 0.6f;
            int EcoLadderGantryAfterAdvFusions = 2;       // the gantry step once this many advanced fusions stand (1 in experimental_balanced)
            // Owner (2026-10-31): rezzed fusions of other factions, underwater/cloaked fusions and every geothermal
            // plant (regular and advanced) count as fusions for the ladder, so one standing is "the first fusion stands"
            bool EcoLadderFusionEquivalents = false;
            // Owner (2026-10-31): energy overflow into metal (systems/construction/front_overflow.as). Off here, on in
            // experimental_balanced. OverflowLog (the per-minute [FRONT][Overflow] line) runs either way.
            bool OverflowConverters = false;
            bool OverflowLog = true;
            // Owner 2026-11-13: native's T2 converter fill-in placed in the same gap-free blocks (any profile)
            bool TidyNativeConverters = true;
            // Owner 2026-11-30 / 2026-12-02 (systems/construction/front_eco_pad.as): FRONT's mini TECH eco pad, reserved at
            // EcoPadPlanSeconds: a 16-turret block (4 x 4 or 2 x 8, EcoPadShapes bit 1 / bit 2), a 2 x 2 AFUS block flush
            // against it where the fusions also stand, and the requisite T2 converters flush against the turrets. Native
            // and ladder fusion / AFUS / T2 converter orders go to its bays. Off here, on in experimental_balanced.
            bool EcoPad = false;
            int EcoPadPlanSeconds = 40;            // the pad's ground is reserved this early (headless 11-30: mid-game bases had no room); after TECH's gantry fronts (0:31)
            int EcoPadShapes = 3;                  // 1 = 4 x 4 turrets, 2 = 2 x 8 turrets, 3 = either (the search keeps whichever holds more)
            int EcoPadConverterLayers = 2;         // converter lattice layers searched round the turret block
            float EcoPadConverterShare = 0.8f;     // the requisite converters: this share of four AFUS' energy, at a converter's draw
            int EcoPadMaxConverters = 24;
            int EcoPadMinAfusBays = 2;             // a blueprint needs this many buildable AFUS bays (4 preferred)
            int EcoPadMinSupport = 8;              // every AFUS bay within reach of at least this many turrets
            int EcoPadFusionBays = 2;              // fusions on the AFUS bays (farthest from the turrets)
            int EcoPadRestoreSeconds = 10;         // after the first fusion: blueprint bays laid back on freed ground
            int EcoPadPrintMinutes = 10;           // [FRONT][Pad][BP] blueprint printout
            int EcoPadAfterFusions = 2;            // (no longer gates the pad: it takes fusions from the first one)
            int EcoPadCandidates = 144;            // native candidates per planning call (one origin per call)
            float EcoPadSearchRadius = 256.0f;
            float EcoPadNeighbourClearance = 256.0f;   // never within this of an ally's start
            float EcoPadAllyRadius = 768.0f;           // allied starts: the pad grows away from them
            int EcoPadPlanTries = 12;              // planning calls (10 s apart, cycling 5 origins) before giving up
            int EcoPadReplans = 3;                 // a pad overrun by allied AIR / TECH layouts before use is planned again (headless 12-02)
            int EcoPadFirstNanos = 4;              // turrets once the pad has reactor or converter work
            int EcoPadNanosPerAfus = 4;            // and this many more per AFUS standing on the pad (16 at most)
            int EcoPadNanosInFlight = 2;
            int EcoPadAfusInFlight = 2;            // pad reactor orders open at once; more native ones join them
            int EcoPadConvertersInFlight = 1;      // extra constructors join one open pad converter
            // Owner 2026-12-02 ("all FRONTs end up with 4 afus built"): free T2 constructors order the pad's reactors
            bool EcoPadDrive = true;
            // Owner 2026-12-03: until a fusion stands, the pad's fusion order is asked ahead of the lab porc, agitator,
            // tactical and long-range AA rungs (front_eco_pad.as FirstFusion)
            bool EcoPadFusionFirst = true;
            int EcoPadDriveFusionMinute = 12;      // a fusion on the pad while fewer than 2 fusions are built or started
            int EcoPadAfusMinEnergyIncome = 1000;  // owner 12-04: an AFUS needs 2 fusions' worth standing and at least this E/s income
            int EcoPadDriveAfus = 4;
            // Owner 2026-12-07 (live Cells, AI 14: first T2 plant 21:49, its 4 T2 constructors held by 2 mex upgraders and
            // 2 commander-group seats, fusion ordered 30:12 by the 5th): until the first fusion stands, 1 dedicated mex
            // upgrader and no commander-group T2 seat, so the next T2 constructor reaches FrontEcoPad::FirstFusion
            bool FusionBeforeT2Programs = true;
            int MexUpgradersAllied = 1;   // owner 12-04: at most this many dedicated T2 mex upgraders do allied mexes; the rest go to the eco pad
            float EcoPadDriveBankShare = 0.3f;     // ... when the bank holds this share of the reactor's metal cost
            float EcoPadDriveMetalIncome = 40.0f;  // ... or metal income reaches this
            // Owner 2026-12-02: overflow AFUS sites once no bay is free (half the pad's turrets must reach), and extra pads
            int EcoPadMaxPads = 1;                 // pads per FRONT, the first included
            int EcoPadExtraFreeBays = 0;           // the next pad is reserved once the pads' free AFUS bays drop to this
            int EcoPadOverflowCandidates = 160;    // overflow site probes per pad per search
            float OverflowNanoBonus = 300.0f;     // owner 2026-11-13: block site score per nano turret of ours reaching it...
            int OverflowNanoCount = 4;            // ...counting at most this many
            float OverflowBankPercent = 0.9f;     // the energy bank this full...
            float OverflowSpareEnergy = 800.0f;   // ...or income beating the pull by this
            int OverflowSeconds = 20;             // for this long
            int OverflowParallel = 3;             // T2 converters unfinished at once
            int OverflowMaxConverters = 40;
            int OverflowBlockCols = 3;            // a block: cols x rows converters, no gaps
            int OverflowBlockRows = 3;
            float OverflowBlockMargin = 64.0f;    // free ground round a block (the converter's block-map yard)
            int OverflowBlockFailLimit = 3;       // failed cells before the rest of a block is given up
            float OverflowOrderBankPercent = 0.6f; // no converter order under this bank (native aborts them under 55%)
            int OverflowFullBankParallel = 1;     // converters going up at once while the bank is full, whatever the spare
            float OverflowMaxThreat = 0.0f;       // surface threat allowed at a new block
            int OverflowPullSeconds = 10;         // a helping T2 constructor moved onto a converter at most this often
            bool OverflowMexFirst = true;         // with the bank full, T1 mex upgrades before converters and reactors
            int OverflowExtraT2Seconds = 45;      // extra T2 constructors once an overflow lasts this long:
            int OverflowExtraT2Max = 3;           // 1, plus 1 per OverflowExtraT2Spare above OverflowSpareEnergy, at most this
            float OverflowExtraT2Spare = 1200.0f;
            int MexUpExtraT2Max = 3;              // extra T2 constructors while T1 mexes of ours wait for an upgrade
            int MexUpExtraAssistMax = 2;          // fast-assist bots (Butler, Twitcher, Proteus) for those upgrades
            int OverflowRecruitSeconds = 30;      // one extra recruit at most this often
            // FRONT recovery after losing the base (systems/construction/front_recovery.as); off here, on in experimental_balanced
            bool Recovery = false;
            float RecoveryEnterMetalIncome = 15.0f;      // recovery starts below this metal income...
            float RecoveryMinPeakMetalIncome = 40.0f;    // ...once income had reached this
            float RecoveryExitMetalIncome = 30.0f;       // and ends after RecoveryExitSeconds at or above this
            int RecoveryExitSeconds = 30;
            float RecoveryMexRadius = 2500.0f;           // mex spots retaken within this of the start (then of the worker)
            int RecoveryMinT1Constructors = 3;           // the T1 factory makes this many constructors first
            // Owner 2026-11-04 (AI 16, Ascendancy: the last constructor patrolled home and repaired a Recluse for 13 min,
            // income +0..3): while recovering with no factory or fewer than RebuildMexes mexes, every T1 constructor
            // (any seat) retakes the start mexes, builds wind/solar to RebuildEnergyIncome and restarts the start factory
            bool Rebuild = true;
            int RebuildMexes = 3;                        // mexes of ours (any tier) before the base counts as rebuilt
            float RebuildHomeRadius = 1000.0f;           // the start mexes: spots this close to the start first
            float RebuildEnergyIncome = 25.0f;           // wind/solar until energy income reaches this
            float RebuildWindMin = 7.0f;                 // wind when (min + max wind) / 2 is at least this, else solar
            float RebuildMetalIncome = 10.0f;            // mexes keep coming until metal income reaches this
            float RebuildHomeThreat = 8.0f;              // the start counts as enemy-held above this surface threat
            int RebuildStaleSeconds = 30;                // a rebuild energy/factory order not started by then is aborted
            // Owner 2026-12-06 (Forge team 11, Plains and Passes team 15): a FRONT whose lab stood and then died
            // rebuilds it with every T1 constructor, recovering or not, before more mexes once the bank covers
            // RebuildLabBankFraction of the lab, the start mexes stand or no mex was added for RebuildMexStallSeconds
            bool RebuildLostLab = true;
            int RebuildLostLabDelaySeconds = 5;          // no factory this long after one had stood
            float RebuildLabBankFraction = 0.5f;         // of the cheapest T1 lab's metal cost
            int RebuildMexStallSeconds = 60;             // no new mex of ours this long: the mex step yields
            bool EcoLadderLaterAdvFusionAtStart = false;  // second and later advanced fusions tried at the start before the eco anchor
            float EcoLadderGantryMetalIncome = 225.0f;    // the gantry waits for this metal income (owner, 2026-10-16; 225 since 2026-10-25)
            float EcoLadderFusionReclaimMargin = 1.0f;    // income without the fusion covers the pull (always once the second advanced fusion stands)
            float EcoLadderAnchorBack = 400.0f;           // eco this far behind the start, away from the map centre
            int EcoLadderMetalStorages = 2;               // from the first advanced fusion, while storage is under a fusion's cost plus the spare
            float EcoLadderStorageSpare = 1000.0f;
            int EcoLadderLogSeconds = 60;
            float MetalIncomePerT1Builder = 20.0f;
            int MinBuilderCap = 5;
            float MetalIncomePerT2Builder = 40.0f;

            // Misc Logic Settings
            int RaiderOpenerCount = 10;
            // Opt-in profile policy: retain the first scout, then choose tanks.
            float VehicleTankOpenerChance = 0.0f;
            // D-471: Cortex vehicle labs keep the Rascal scout, then open with
            // the RaiderOpenerCount batch as Incisors (corgator), not Rascals.
            float VehicleTankOpenerChanceCortex = 1.0f;
            // Owner (2026-12-07): Legion vehicle plants keep the one Wheelie scout, then open with the
            // RaiderOpenerCount batch as tanks, not ten Wheelies: all Alaris (leghades) or all Helios
            // (leghelios), VehicleTankOpenerHeliosShareLegion of games Helios.
            float VehicleTankOpenerChanceLegion = 1.0f;
            float VehicleTankOpenerHeliosShareLegion = 0.5f;
            // Owner (2026-11-08): an Armada T1 vehicle plant holds its RaiderOpenerCount Blitzes at the plant
            // (FrontOpener gather) and sends them out together as one raid, instead of the native raid squads
            // that trickle out after the first group leaves. Off here, on in experimental_balanced.
            bool VehicleOpenerHoldArmada = false;
            int VehicleTankGatherSeconds = 300; // release a disrupted/incomplete batch
            // Owner (2026-10-19): after the opener and until a T2 factory stands, a T1 vehicle plant rolls
            // every VehicleTankMassIntervalSeconds; on VehicleTankMassChance it builds VehicleTankMassMin..Max
            // (random) medium tanks (Stout/Brute/Decurion) in succession, held at the plant until the last is
            // out, then on normal orders. Off here, on in experimental_balanced (systems/production/front_tank_mass.as).
            float VehicleTankMassChance = 0.0f;
            int VehicleTankMassIntervalSeconds = 180;
            int VehicleTankMassMin = 5;
            int VehicleTankMassMax = 8;
            int VehicleTankMassGatherSeconds = 480; // release a disrupted/incomplete mass
            // Owner (2026-11-12): the same roll also carries VehicleTankMassBigChance for a bigger mass of
            // VehicleTankMassBigMin..Max (one draw: miss / normal / big). Off here, on in experimental_balanced.
            float VehicleTankMassBigChance = 0.0f;
            int VehicleTankMassBigMin = 9;
            int VehicleTankMassBigMax = 12;
            // Owner (2026-10-19): the same for a finished T2 vehicle plant, all game: Bull/Tiger/Prometheus,
            // held until the last is out, then sent at the enemy as one attack squad. Off here, on in experimental_balanced.
            float VehicleT2TankMassChance = 0.0f;
            int VehicleT2TankMassIntervalSeconds = 180;
            int VehicleT2TankMassMin = 5;
            int VehicleT2TankMassMax = 8;
            int VehicleT2TankMassGatherSeconds = 240;   // owner 2026-12-03: was 600 (T2 units sat at rallies)
            // Owner (2026-11-12): and VehicleT2TankMassBigChance for VehicleT2TankMassBigMin..Max. Off here.
            float VehicleT2TankMassBigChance = 0.0f;
            int VehicleT2TankMassBigMin = 9;
            int VehicleT2TankMassBigMax = 12;
            // Owner (2026-10-19): each T2 wave also gets a radar jammer, radar and flak vehicle from the same plant,
            // moved every WaveEscortUpdateSeconds to the wave's safe centre (its tanks' centroid, WaveEscortBehind
            // back toward our start) once that moves WaveEscortRepath. Off here (systems/production/front_wave_escort.as).
            bool VehicleT2WaveEscorts = false;
            // Owner (2026-11-24): the T2 tank wave with its escorts is one native battle squad (template t2_heavy).
            bool VehicleT2WaveBattleSquads = true;
            float WaveEscortBehind = 150.0f;   // owner (2026-10-20): close behind, moving with the group
            int WaveEscortUpdateSeconds = 2;
            float WaveEscortRepath = 120.0f;
            // Owner (2026-10-20): on the same T2 roll, VehicleT2ArtySquadChance for a faction artillery squad held until
            // complete, then led by its Starlight/Quaker/Cleaver, which stops at ArtySquadRangeFraction of its range from
            // the nearest known enemy; the rest follow ArtySquadFollowBehind behind, all on hold position and fire at will.
            // Off here (systems/production/front_arty_squad.as).
            float VehicleT2ArtySquadChance = 0.0f;
            int ArtySquadUpdateSeconds = 2;
            // Owner (2026-11-24): T2 squads (vehicle artillery squad and every T2 bot lab squad) become native battle
            // squads once out (control/group/BattleSquads.h, systems/combat/battle_squads.as): screen front, utility
            // middle, artillery back at height-aware reach, routed orders, merge or walk home. False, or no
            // behaviour.json "squad_formations" template, keeps the script squad below. Rally: ArtySquadRallyOffset
            // elmos from the plant toward the nearest enemy start while the squad gathers.
            bool ArtySquadBattleSquads = true;
            float ArtySquadRallyOffset = 250.0f;
            float ArtySquadRangeFraction = 0.95f;
            float ArtySquadCohesion = 450.0f;
            float ArtySquadFollowBehind = 120.0f;
            float ArtySquadRepath = 96.0f;
            int ArtySquadStragglerSeconds = 60;   // longest the lead waits for stragglers before advancing anyway
            // Owner (2026-10-31): formation. Heavies/anti-spam walk ArtySquadHeavyAhead in front of the artillery lead;
            // the lead advances ArtySquadPaceStep at a time, the next step once every member is within
            // ArtySquadPaceTolerance of its place, so the squad keeps its slowest member's pace.
            float ArtySquadHeavyAhead = 110.0f;    // owner 2026-11-01: 100-120 in front of the frontmost artillery/utility
            float ArtySquadHeavySpacing = 80.0f;    // heavies' line abreast, apart
            float ArtySquadHeavyRepath = 32.0f;     // a heavy's place is re-sent once it moved this far (others: ArtySquadRepath)
            float ArtySquadPackRadius = 170.0f;     // the other artillery's ring around the lead (support: ArtySquadFollowBehind)
            float ArtySquadPaceStep = 200.0f;
            float ArtySquadPaceTolerance = 90.0f;
            int ArtySquadPaceWaitSeconds = 20;   // longest the lead paces for one member short of its place
            // Owner (2026-11-02): artillery squads stay out of the weapon range of ghost porc (an armed enemy structure
            // known only as its last-seen image, ground range up to ArtySquadGhostMaxRange) by ArtySquadGhostMargin, and
            // wait there until other units' radar or LOS shows it; a squad already inside backs out. 0 = off.
            float ArtySquadGhostMaxRange = 2000.0f;
            float ArtySquadGhostMargin = 150.0f;
            // Owner (2026-10-31): while a finished T2 bot lab stands, every T2BotSquadIntervalSeconds, T2BotSquadChance
            // for one faction bot squad (heavy, or artillery on T2BotSquadArtyShare) with a radar, two jammer and a flak
            // bot, held at the lab until complete, then moved as the artillery squad above. Off here.
            float T2BotSquadChance = 0.0f;
            // Owner 2026-12-19: every FRONT's T2 bot lab / T2 vehicle plant queues one heavy battlegroup (heavy bot squad, or
            // Bull/Tiger/Prometheus with jammer/radar/flak) once its artillery battlegroup is complete (departed and every
            // order at that factory out), or at once without one (FrontArtySquad::HeavyFollow). The wait ends after
            // T2HeavyFollowMaxWaitSeconds anyway (a stuck order).
            bool T2HeavyFollowSquad = true;
            int T2HeavyFollowMaxWaitSeconds = 900;
            // Owner 2026-12-19: "have this early battlegroup set off with 2 of its heavies and 1 each of its
            // flak-radar-jammer and have the rest catch up on the way". Those are built first; the battlegroup departs
            // once they are out and the rest join the launched battle squad from the same factory (t2_heavy
            // join_radius keeps walkers from pulling it back). false: it gathers whole as before.
            bool T2HeavyFollowEarlyDeparture = true;
            int T2HeavyFollowEarlyHeavies = 2;
            int T2BotSquadIntervalSeconds = 180;
            float T2BotSquadArtyShare = 0.5f;
            float T2BotSquadLightShare = 0.5f;    // Armada artillery rolls that make the light squad (owner, 2026-11-01)
            int T2BotSquadGatherSeconds = 300;   // owner 2026-12-03: was 600
            // Owner (2026-11-12): T2BotSquadSuperShare of Armada and Legion heavy rolls make the superheavy squad instead:
            // Armada T2BotSquadSuperFatboyMin..Max Fatboys, Legion T2BotSquadSuperIncinerators Incinerators (with the same
            // support). Cortex keeps its heavy squad. Off here, on in experimental_balanced.
            float T2BotSquadSuperShare = 0.0f;
            int T2BotSquadSuperFatboyMin = 5;
            int T2BotSquadSuperFatboyMax = 6;
            int T2BotSquadSuperIncinerators = 5;
            // Owner (2026-10-19): bot lab FRONTs, from the opener wave until a T2 factory stands: every
            // BotWaveIntervalSeconds, BotWaveChance for BotWaveMin..Max Pawns/Grunts (Goblins: BotWaveGoblinMin..Max),
            // held at the lab until the last is out, then one attack wave. Off here, on in experimental_balanced.
            float BotWaveChance = 0.0f;
            int BotWaveIntervalSeconds = 180;
            int BotWaveMin = 10;
            int BotWaveMax = 15;
            int BotWaveGoblinMin = 15;
            int BotWaveGoblinMax = 20;
            int BotWaveGatherSeconds = 360;
            // Owner (2026-11-12): and BotWaveBigChance for BotWaveBigMin..Max. Off here.
            float BotWaveBigChance = 0.0f;
            int BotWaveBigMin = 16;
            int BotWaveBigMax = 21;
            // Owner (2026-11-07): the bot wave's rules for a T1 vehicle plant, on its own timer: every
            // VehicleRaiderWaveIntervalSeconds, VehicleRaiderWaveChance for VehicleRaiderWaveMin..Max Blitz/Incisor/Alaris,
            // held at the plant until the last is out, then one attack wave. Legion bot waves are Phobos now (BotWaveGoblin* unused).
            // Off here, on in experimental_balanced.
            float VehicleRaiderWaveChance = 0.0f;
            int VehicleRaiderWaveIntervalSeconds = 180;
            int VehicleRaiderWaveMin = 10;
            int VehicleRaiderWaveMax = 15;
            int VehicleRaiderWaveGatherSeconds = 360;
            // Owner (2026-11-12): and VehicleRaiderWaveBigChance for VehicleRaiderWaveBigMin..Max. Off here.
            float VehicleRaiderWaveBigChance = 0.0f;
            int VehicleRaiderWaveBigMin = 16;
            int VehicleRaiderWaveBigMax = 21;
            float SwitchFactoryCostMultiplier = 1.2f;
            int ScoutAssignmentLimit = 5;
            float BuilderCostThresholdForBase = 200.0f;

            // Nano Policy Extras
            float NanoMinIncomeForFirst = 10.0f;
            float T2LabStoredMetalThresholdRatio = 0.9f;

            // Transition thresholds for switching between T1 factory types (Bot <-> Vehicle)
            float MinimumMetalIncomeForT1FactoryTransition = 200.0f;

            /******************** FRONT T2 LAB THRESHOLDS ********************/
            // Economy thresholds and caps for building a T2 Bot Lab when in FRONT role
            // Mirrors FrontTech defaults but scoped to Front so front.as does not reference FrontTech settings.
            // Special-case: first T2 lab/plant fast-track threshold (bot or vehicle) when none exist yet
            // If total T2 labs (bot + vehicle) < 1 and metal income >= this, FRONT will attempt to build one.
            float MinimumMetalIncomeForFirstT2Lab = 50.0f;
            float MinimumMetalIncomeForT2Lab = 40.0f;
            // Permanent admission floor once TECH acknowledges a constructor plan.
            // Uses the existing ten-second minimum income; no plan keeps defaults.
            float DeliveredConstructorT2FactoryIncome = 40.0f;
            float MinimumEnergyIncomeForT2Lab = 2000.0f;
            float RequiredMetalCurrentForT2Lab = 200.0f;

            // Vehicle-specific T2 thresholds
            float MinimumMetalIncomeForFirstT2VehiclePlant = 50.0f;

            // Owner 2026-11-23: once a first-T2 trigger passes, a T1 lab/plant builds one extra T1 constructor whose
            // only job is the first T2 factory; released into the builder pool when it stands (front_t2_lab_crew.as)
            bool T2LabCrewEnabled = true;
            float T2LabCrewLogSeconds = 30.0f;          // [FRONT][T2Lab] gate line, at most this often per AI
            float T2LabCrewMaxBlockedSeconds = 300.0f;  // a crew blocked this long from ordering is released

            int MaxT2BotLabs = 1;
            int MaxT2VehicleLabs = 1;

            /******************** FRONT ECONOMY SETTINGS ********************/
            // Consider energy storage "low" when current < storage * percent
            float EnergyStorageLowPercent = 0.90f;

            // Minimum incomes levels before normal Fusion will be built
            float MinimumMetalIncomeForFUS = 40.0f; 
            float MinimumEnergyIncomeForFUS = 1200.0f;
            float MaxEnergyIncomeForFUS = 4000.0f;

            // T2 mex upgrades first (owner, 2026-10-22; systems/construction/front_mex_upgrade.as):
            // a FRONT T2 constructor upgrades our T1 mexes before assisting factories or other
            // constructors' non-mex work, after the eco ladder's own reactor orders. Helpers already on
            // a shared assist/build are pulled to an open upgrade (never a task's last builder).
            bool MexUpgradeFirst = true;
            float MexUpgradeRadius = 100000.0f;   // from the start position; every mex we hold
            int MexUpgradeMaxConcurrent = 3;      // MEXUP tasks of ours at once
            int MexUpgradeScanSeconds = 3;        // how often busy helpers are reconsidered
            // No ping-pong (owner, 2026-10-27): native re-evaluates a walking builder by asking for new
            // work and swaps when the kind differs, so a T2 constructor on its way to an upgrade was sent
            // to help a fusion frame or assist, and the scan above pulled it back 3 s later. A FRONT T2
            // constructor on a MEXUP is now kept on it for up to MexUpgradeCommitSeconds (0: off); the
            // task's own failure, abort and retreat handling still apply. The scan never pulls the same
            // constructor again within MexUpgradeRepullSeconds.
            int MexUpgradeCommitSeconds = 150;
            int MexUpgradeRepullSeconds = 45;
            // Owner (2026-10-27): with the eco ladder on, every T1 mex of ours goes T2 before the second
            // fusion. From the first fusion standing, the ladder's T2 constructors upgrade first (up to
            // MexUpgradeGateConcurrent at once) and the second fusion waits, the native eco capped too,
            // until no T1 mex of ours is left, metal is full, no upgrade has been under way for
            // MexUpgradeGateIdleSeconds (the rest are unreachable or unsafe), or MexUpgradeGateMaxSeconds
            // have passed. Log [FRONT][Eco] mex gate.
            bool EcoLadderMexUpBeforeSecondFusion = true;
            int MexUpgradeGateConcurrent = 4;
            int MexUpgradeGateIdleSeconds = 45;
            int MexUpgradeGateMaxSeconds = 420;

            // T2 lab turrets (owner, 2026-10-25; systems/construction/front_factory_nanos.as): from the moment
            // a T2 bot lab or vehicle plant of ours is framed, FRONT T1 constructors asking for work within
            // T2FactoryNanoReach build its turrets until T2FactoryNanos stand, are framed or are ordered there,
            // at most T2FactoryNanoParallel orders at once (past that they help a turret frame). The turret
            // cap is raised by the turrets still missing. 0: off here; experimental_balanced sets 6 (the
            // Armada and Legion T2 labs' caretaker in factory.json). Log [FRONT][LabNano].
            int T2FactoryNanos = 0;
            int T2FactoryNanosMax = 0;                 // rising to this as the metal bank nears overflow (experimental_balanced 14)
            float T2FactoryNanoBankLow = 0.5f;         // ... from this share of metal storage (none extra)
            float T2FactoryNanoBankHigh = 0.9f;        // ... to this one (all of them)
            int T2FactoryNanoParallel = 3;
            float T2FactoryNanoStartProgress = 0.0f;   // the lab frame's build progress before the first turret
            float T2FactoryNanoRadius = 400.0f;        // a turret this near (and nearer than any other factory) is the lab's
            float T2FactoryNanoReach = 2500.0f;        // idle, guarding or assisting constructors this near the lab are asked
            float T2FactoryNanoTakeRadius = 1200.0f;   // ... and ones walking to an unframed build this near
            int T2FactoryNanoScanSeconds = 2;          // turret count refresh while a lab is short

            // Gantry caretakers (owner, 2026-11-12; systems/construction/front_gantry_nanos.as): from the
            // moment a land gantry of ours is framed it gets a random GantryCaretakersMin..Max construction
            // turrets in a TECH-style turret block behind it (native ReserveNanoBlockAt, pinned orders, as
            // the t3rush gantry's cluster), and FRONT requisitions up to GantryCaretakerCons of its T1
            // constructors at high priority to build them (busy ones too, except on a factory frame, a
            // retreat or a player order). They go back to the idle pool when the complement stands.
            // Played: on Tartarus Steppes (GreenParrots, 2026-11-11) FRONT gantries stood with few turrets,
            // the seated T1 constructors never asked anything but their seat. 0: off (experimental_balanced: 10-14).
            int GantryCaretakersMin = 0;
            int GantryCaretakersMax = 0;
            int GantryCaretakerCons = 8;              // T1 constructors requisitioned at once
            int GantryCaretakerParallel = 8;          // turret orders open at once (past that a constructor helps a turret frame)
            float GantryCaretakerReach = 5000.0f;     // constructors this near the gantry are requisitioned
            float GantryCaretakerRadius = 600.0f;     // a turret this near the gantry (and nearer than any other factory) is its
            int GantryCaretakerScanSeconds = 2;       // requisition and count refresh while a gantry is short

            // T2 lab corridors and forward lab porc (owner, 2026-10-30; systems/construction/front_lab_porc.as).
            // LabCorridor: every T2 bot lab and vehicle plant of ours reserves its exit cone and a corridor
            // along its movement class's coarse route to the nearest enemy start; no structure goes
            // on it but mexes (spots are holes). Width = that unit's movement footprint x 8 x WidthFactor.
            // LabPorc: a lab more than LabPorcMinDistance from our start gets LabPorcTier's guns (1 = Pit Bull /
            // Scorpion / Chimera, 2 = Rattlesnake / Persecutor / Eviscerator, 3 = the T2 flak) from FRONT T2 constructors.
            // Both off here; experimental_balanced turns them on. Log [FRONT][LabCorridor], [FRONT][LabPorc].
            bool LabCorridor = false;
            float LabCorridorWidthFactor = 2.0f;
            float LabCorridorStopShort = 900.0f;       // the corridor ends this far short of the enemy start
            float LabCorridorExitLength = 240.0f;      // the exit cone in front of the lab
            // lab, the largest unit it makes (by movement class), that class's footprint in squares
            array<string> LabCorridorLabs = { "armalab", "armavp", "coralab", "coravp", "legalab", "legavp" };
            array<string> LabCorridorUnits = { "armfboy", "armbull", "corsumo", "corgol", "legamph", "legmed" };
            array<int> LabCorridorSquares = { 4, 4, 4, 4, 5, 4 };   // HBOT4, HTANK4, HBOT4, HTANK4, HABOT5, HTANK4
            array<int> LabCorridorClass = { 1, 0, 1, 0, 1, 0 };     // the route's lane class: 1 bots, 0 vehicles (Lanes::BOT, Lanes::LAND)
            int LabCorridorTilesPerFrame = 16;         // corridor reservations per frame over all labs (performance, owner 2026-10-30)
            float LabCorridorMaxRun = 1024.0f;         // the longest single rectangle on a straight axis run
            bool LabPorc = false;
            float LabPorcMinDistance = 900.0f;         // labs further than this from our start get guns
            array<int> LabPorcTier = { 1, 1, 2, 3 };   // build order: two pop-ups, the heavy plasma, then one T2 flak (owner 2026-10-30)
            float LabPorcPopupForward = 320.0f;        // pop-ups this far down the corridor from the lab
            float LabPorcPopupSide = 64.0f;            // ... this far outside the corridor's edge, one each side
            float LabPorcHeavyForward = 160.0f;
            float LabPorcHeavySide = 96.0f;
            float LabPorcShake = 128.0f;               // native looks this far round a slot for room
            float LabPorcRadius = 600.0f;              // our guns of those kinds this near a far lab count for it
            float LabPorcPopupMetalIncome = 15.0f;     // sustained (10 s minimum) metal income for a pop-up order
            float LabPorcHeavyMetalIncome = 15.0f;     // ... and for the heavy (T2 pop-up artillery: the pop-up's gate, owner 2026-11-02; was 30)
            float LabPorcFlakMetalIncome = 30.0f;      // ... and for the T2 flak
            float LabPorcReach = 3000.0f;              // idle, guarding or assisting T2 constructors this near the lab are asked
            float LabPorcTakeRadius = 1200.0f;         // ... and ones walking to an unframed build this near
            int LabPorcScanSeconds = 5;
            // Forward agitators and special porc (owner, 2026-11-01; systems/construction/front_agitator.as).
            // Agitator: at our most forward mex or static land gun that stands AgitatorMapShare or more of the
            // map toward the enemy (along the ally-start -> enemy-start axis, map edge to map edge), when the
            // bank holds AgitatorMinMetalStock metal and the 10 s minimum income is AgitatorMinMetalIncome or more, a FRONT
            // constructor builds the faction's T1 area-control plasma artillery there.
            // SpecialPorc: replace new T1 artillery with T2 from 12 minutes and +65 metal/s (10 s minimum).
            // Both tiers share stock, advance, coverage and four-step preparation rules.
            // Both off here; experimental_balanced turns them on. Log [FRONT][Agitator], [FRONT][SpecialPorc].
            bool Agitator = false;
            array<string> AgitatorUnits = { "armguard", "corpun", "legcluster" };   // Gauntlet, Agitator, Amputator
            float AgitatorMinMetalStock = 1000.0f;     // metal stockpiled now (owner 2026-11-03; replaced 80% then 50% of storage in the last 120 s)
            float AgitatorMinMetalIncome = 35.0f;      // and the 10 s minimum metal income at least this (owner 2026-11-02; Agitator / Gauntlet / Amputator)
            float AgitatorMapShare = 0.4f;
            float AgitatorAdvance = 500.0f;            // a further agitator waits for a spot this much further forward (elmos, lane axis)
            float AgitatorCoverRadius = 350.0f;        // a spot with one of ours this near is done
            int AgitatorMax = 6;                       // most standing at once
            float AgitatorReach = 3000.0f;             // idle, guarding or assisting constructors this near the spot are asked
            float AgitatorTakeRadius = 1500.0f;        // ... and ones walking to an unframed build this near
            float AgitatorShake = 160.0f;              // native looks this far round the spot for room
            int AgitatorScanSeconds = 5;
            bool AgitatorGroupConstructor = true;      // the commander group's T1 constructor builds them too (owner 2026-11-01)
            float AgitatorGroupReach = 2000.0f;        // ... at spots this near it
            int AgitatorReclaimAt = 3;                 // the group constructor reclaims our furthest-back agitator once this many stand (owner 2026-11-02; 0 off)
            bool AgitatorPrep = true;                  // nano, forward LLT, forward faction light gun, rear artillery
            array<string> AgitatorPrepNanoUnits = { "armnanotc", "cornanotc", "legnanotc" };
            array<string> AgitatorPrepLltUnits = { "armllt", "corllt", "leglht" };   // Sentry, Guard, Pharos
            array<string> AgitatorPrepGunUnits = { "armbeamer", "corhllt", "legmg" }; // Beamer, Twin Guard, Cacophony
            float AgitatorPrepFront = 96.0f;           // both defensive guns toward the enemy from the anchor
            float AgitatorPrepBack = 96.0f;            // artillery and nano behind the anchor
            float AgitatorPrepGunSide = 80.0f;         // defensive guns either side of the lane axis
            float AgitatorPrepNanoSide = 160.0f;       // nano beside the artillery, on the rear row
            float AgitatorPrepRangeMargin = 32.0f;     // covers native unit-midpoint offsets at both ends
            bool SpecialPorc = false;
            array<string> SpecialPorcUnits = { "armamb", "cortoast", "legacluster" };   // Rattlesnake, Persecutor, Eviscerator
            int SpecialPorcMinGameSeconds = 12 * 60;   // from here, replace new T1 artillery clusters with T2
            float SpecialPorcMinMetalIncome = 65.0f;   // 10-second minimum, inclusive; same other gates as T1
            float SpecialPorcCoverRadius = 350.0f;
            int SpecialPorcMax = 6;
            // Agitator counter (owner, 2026-11-12; systems/construction/front_agitator_counter.as). An enemy agitator
            // (AgitatorCounterTargets, seen or ghost) whose range reaches one of our AgitatorCounterPorc (+ OverlapMargin)
            // and that none of our AgitatorCounterHeavy reaches gets, at a 10 s minimum metal income of
            // AgitatorCounterMinMetalIncome or more, one commander-group T2 constructor (nearest within Reach) that drops
            // the faction's heavy at most RangeShare of its range from it (toward the porc), then the faction's pop-up
            // PopupForward in front of it, then goes back to the task it had. One job at a time. Log [FRONT][AgitatorCounter].
            bool AgitatorCounter = true;
            array<string> AgitatorCounterTargets = { "armguard", "corpun", "legcluster" };   // Gauntlet, Agitator, Amputator
            array<string> AgitatorCounterPorc = { "armllt", "corllt", "leglht",              // LLT: Sentry, Guard, Pharos
                "armbeamer", "corhllt", "legmg",                                              // Beamer, Twin Guard, Cacophony
                "armrl", "corrl", "legrl",                                                    // light AA
                "armnanotc", "cornanotc", "legnanotc" };                                      // nano turrets
            array<string> AgitatorCounterHeavy = { "armamb", "cortoast", "legacluster" };    // Rattlesnake, Persecutor, Eviscerator
            array<string> AgitatorCounterPopup = { "armpb", "corvipe", "legapopupdef" };     // Pit Bull, Scorpion, Chimera
            float AgitatorCounterMinMetalIncome = 65.0f;   // 10 s minimum, inclusive
            float AgitatorCounterRangeShare = 0.8f;        // the heavy stands at most this share of its range from the agitator
            float AgitatorCounterOverlapMargin = 32.0f;    // the agitator's range + this reaching our porc counts (hull edge)
            float AgitatorCounterPopupForward = 128.0f;    // the pop-up this far in front of the heavy, toward the agitator
            float AgitatorCounterReach = 3000.0f;          // commander-group T2s this near the heavy's site are asked
            float AgitatorCounterShake = 64.0f;            // heavy's build shake (taken off the range so it stays within RangeShare)
            float AgitatorCounterPopupShake = 96.0f;
            int AgitatorCounterMax = 6;                    // heavies of ours standing (any system) at most
            int AgitatorCounterScanSeconds = 5;
            // T2 vehicle constructors: native drops their builds inside a scouted enemy gun's reach (conPorcSafety),
            // so they only take a site outside the agitator's reach; T2 bots take any site
            array<string> AgitatorCounterVehicleUnits = { "armacv", "coracv", "legacv" };
            // T1.5 porc cluster artillery (owner, 2026-11-14; systems/construction/front_porc_cluster_counter.as).
            // More than PorcClusterMinCount - 1 of this AI's finished PorcClusterTurrets standing within
            // PorcClusterRadius of one of them make a cluster. With no gun of ours within PorcClusterCoverRadius of its
            // forward turret (nearest an enemy start), the commander group places one in the half disc PorcClusterBack
            // deep / PorcClusterSide wide behind that turret: a T2 seat at the group (within PorcClusterT2JoinRadius)
            // with a 10 s minimum metal income above PorcClusterT2MinMetalIncome builds PorcClusterT2Guns; else the
            // group's T1 constructor builds PorcClusterT1Guns. Log [FRONT][PorcCluster].
            bool PorcClusterCounter = true;
            array<string> PorcClusterTurrets = { "armbeamer", "armhlt",     // Beamer, Overwatch
                "corhllt", "corhlt",                                         // Twin Guard, Warden
                "legmg", "leghive" };                                        // Cacophony, Hive (Legion's HLT slot)
            // owner 2026-11-15: T2 pop-ups count too when in range (PorcClusterRadius) of one of the turrets above; a cluster
            // holding one always gets a T2 gun (no income gate, no T1 fallback)
            // owner 2026-11-18: the heavy laser towers Overwatch, Warden and Cacophony count PorcClusterHeavyWeight points
            // each toward PorcClusterMinCount; Beamer, Twin Guard, Hive and pop-ups count 1 (2 Cacophonies = 4 Twin Guards)
            array<string> PorcClusterHeavyTurrets = { "armhlt", "corhlt", "legmg" };   // Overwatch, Warden, Cacophony
            int PorcClusterHeavyWeight = 2;
            array<string> PorcClusterPopups = { "armpb", "corvipe", "legapopupdef" };      // Pit Bull, Scorpion, Chimera
            array<string> PorcClusterT1Guns = { "armguard", "corpun", "legcluster" };     // Gauntlet, Agitator, Amputator
            array<string> PorcClusterT2Guns = { "armamb", "cortoast", "legacluster" };    // Rattlesnake, Persecutor, Eviscerator
            int PorcClusterMinCount = 4;                  // points (owner 2026-11-18): heavy 2 each, others 1 each
            float PorcClusterRadius = 350.0f;
            float PorcClusterBack = 300.0f;               // the half disc behind the forward turret: this deep
            float PorcClusterSide = 300.0f;               // and this far to either side
            float PorcClusterCoverRadius = 450.0f;        // a gun of ours this near the forward turret covers the cluster
            // owner 2026-11-30 (Mescaline, AI 12 built 5 Agitators for neighbouring clusters): at most this many T1 guns
            // of ours within PorcClusterAreaRadius of a cluster's forward turret; past that the cluster gets a T2 gun
            // (Rattlesnake / Persecutor / Eviscerator, no income gate) or waits for a T2 seat; at most
            // PorcClusterT2AreaMax T2 guns there (the commander group's pad cap is 2 as well)
            float PorcClusterAreaRadius = 700.0f;
            int PorcClusterT1AreaMax = 2;
            int PorcClusterT2AreaMax = 2;
            // owner 2026-11-30: T1 (Agitator/Amputator/Gauntlet) and T2 (Persecutor/Rattlesnake/Eviscerator) static artillery from
            // the porc cluster and agitator rules goes onto the highest buildable ground the builder can reach at least
            // ArtilleryHighGroundGain above its site within ArtilleryHighGroundRadius (no more than ArtilleryHighGroundForward
            // closer to the enemy); with none, the original site. Native group artillery: commander_group_high_ground*.
            bool ArtilleryHighGround = true;
            float ArtilleryHighGroundRadius = 300.0f;
            float ArtilleryHighGroundGain = 24.0f;
            float ArtilleryHighGroundForward = 64.0f;
            // owner 2026-12-04 (Glitters AI 10 Rattlesnake on a slope under a plateau 280 elmos ahead): with air
            // building on, high ground only air reaches may lie up to ArtilleryHighGroundAirForward ahead, and wins
            // over a reachable ground spot it stands ArtilleryHighGroundAirPrefer above (< 0: ground always wins)
            float ArtilleryHighGroundAirForward = 300.0f;
            float ArtilleryHighGroundAirPrefer = 64.0f;
            // owner 2026-12-04 (Stronghold AI 14 Gauntlet, ~455 plateau 430 elmos to the side): high ground out to
            // ArtilleryHighGroundFarRadius counts when it stands ArtilleryHighGroundFarGain more above the site
            float ArtilleryHighGroundFarRadius = 550.0f;   // owner 2026-12-05: 480 -> 550
            float ArtilleryHighGroundFarGain = 64.0f;
            // owner 2026-11-30: the agitator four-step's T1.5 light gun (step 3) is skipped while this many heavy laser towers
            // (PorcClusterHeavyTurrets) of ours stand within PadHltRadius (the commander group's pad cap is 2 / 500 as well)
            int PadHltMax = 2;
            float PadHltRadius = 500.0f;
            // owner 2026-12-01: porc cluster guns whose higher ground no group builder can stand within build range of are
            // built by an AIR ally's air constructors (AirBuildCons of them; T1 guns by T1, T2 guns by T2 air constructors),
            // and our T1 constructor puts a nano turret within its range of the site. No answer in AirBuildAckSeconds: the next
            // AIR; none, or a failed build: the ground site, and no air request for that cluster for AirBuildRetrySeconds.
            // An air-built gun covers its cluster for AirBuildServeSeconds.
            bool AirBuildEnabled = true;
            int AirBuildCons = 2;
            int AirBuildAckSeconds = 20;
            int AirBuildOrderSeconds = 240;
            int AirBuildServeSeconds = 1200;
            int AirBuildRetrySeconds = 600;
            int AirBuildCrewlessSeconds = 30;               // AIR side: a job with no air constructor left this long is aborted
            // owner 2026-12-05: the AIR trades its air constructors to the FRONT that asked; they stay on that gun until it
            // stands. All of them dead: the FRONT asks again, at most once every AirBuildReaskSeconds. The job gives up only
            // after AirBuildJobSeconds. Traded constructors whose job ended are reused for our next air-only gun first.
            bool AirBuildTrade = true;
            int AirBuildReaskSeconds = 20;
            int AirBuildJobSeconds = 900;
            // owner 2026-12-07 (live game, AI 12 Persecutor built below the high ground at (4961,6774)): an AIR with no free
            // air constructor of the tier no longer refuses at once. While it owns an aircraft plant of that tier it answers
            // "wait", queues the request (oldest first), builds up to AirBuildWaitExtraCons constructors over its own count
            // rule, and trades the first one free. The FRONT holds the gun for up to AirBuildWaitSeconds (+ ack) before the
            // ground site. AirBuildWaitSeconds <= 0: refuse at once (old behaviour).
            int AirBuildWaitSeconds = 150;
            int AirBuildWaitExtraCons = 2;
            // a commander group ask within AirBuildMergeRadius of a pending ask of the same tier rides on that ask (one gun,
            // one crew) instead of asking the AIR again; 0: every ask is sent
            float AirBuildMergeRadius = 400.0f;
            // owner 2026-12-07: "With actual enemies shooting or anti air in range of building constructor, the job should
            // be finished with nanos in range. If no nanos are building in range, the search should be run a second time
            // rejecting spots within 100 elmos of the previous spot." Traded crew on a placed frame: a crew member lost
            // AirBuildHitDrop of its health in a second, or AirBuildThreatMax+ air threat (1 = a seen enemy AA range,
            // aiBattle.AirThreatAlong) at a crew member or the site, is danger for AirBuildDangerHoldSeconds. In danger,
            // with a finished nano turret of ours in range of the frame, the crew flies home and the nanos finish it.
            // No nano in range (and none being built, the nano order older than AirBuildNanoGraceSeconds): the nano site
            // search runs once more, skipping ring points within AirBuildNanoAvoidRadius of the previous nano site.
            bool AirBuildThreatCheck = true;
            float AirBuildThreatMax = 1.0f;
            float AirBuildThreatPadding = 64.0f;
            float AirBuildHitDrop = 0.02f;
            int AirBuildDangerHoldSeconds = 20;
            int AirBuildNanoGraceSeconds = 60;
            float AirBuildNanoAvoidRadius = 100.0f;
            // owner 2026-12-08 (All That Glitters, Rattlesnake #6018 asked on a pillar at 532, the order slid 260 elmos
            // down to 210): an unplaced air-built gun whose order moved more than AirBuildSiteDrift from the asked site,
            // or AirBuildSiteDrop or more below it, is dropped (the request fails: the commander group's ground site).
            // The order's own site search is limited to AirBuildSiteDrift (native default: 1600 elmos).
            float AirBuildSiteDrift = 160.0f;
            float AirBuildSiteDrop = 48.0f;
            // a request that lost this many traded air constructors fails (its site is retried only after
            // AirBuildRetrySeconds; the gun goes on the ground site). 0: no cap. (All That Glitters test 12-08: one site
            // under enemy AA took 10 air constructors in 10 minutes.)
            int AirBuildMaxLost = 4;
            float PorcClusterT2JoinRadius = 1200.0f;      // a T2 seat this near the group centre has reached it
            float PorcClusterT2MinMetalIncome = 65.0f;    // 10 s minimum, exclusive ("> 65")
            // owner 2026-11-18: a T1 gun this rule built is flagged; once the T2 gate passes and a T2 seat is at the group,
            // the faction's T2 gun goes behind that cluster, and once it stands the flagged T1 gun is reclaimed
            bool PorcClusterUpgrade = true;
            // owner 2026-11-23: one commander-group T2 seat (this index of CommanderGroup::members, -1: off) does only
            // the porc cluster work: upgrades and reclaims of flagged T1 guns first, then T2 guns for new clusters;
            // between jobs it guards (assists) the commander. Recruited as soon as the T2 gate passes and seat 0
            // stands, without waiting for the group's second-seat income. Other seats leave cluster T2 work to it.
            int PorcClusterSeat = 1;
            int PorcClusterSeatGuardSeconds = 20;         // guard order timeout between jobs
            float PorcClusterFlagRadius = 300.0f;         // fallback when the built gun's id was not seen: ours this near the site
            int PorcClusterT2WaitSeconds = 60;           // T2 seat on its way: the T1 waits this long, then builds
            float PorcClusterShake = 32.0f;
            float PorcClusterReach = 3000.0f;             // the builder must be this near the forward turret
            int PorcClusterMax = 6;                       // covered clusters at most
            int PorcClusterScanSeconds = 5;
            // owner 2026-12-18 (Moonshine Run, AI 14: an Amputator behind two Cacophonies with the nearest enemy start
            // 7,048 away and no enemy gun known, rebuilt after it died): a cluster gun (new, rebuilt, or T2 upgrade) is
            // ordered only while its site faces a threat: at least PorcClusterThreatContacts armed enemy ground units
            // (seen or radar, identified) seen within the last PorcClusterThreatRecentSeconds, or one known enemy static
            // ground gun (seen, radar or ghost), within PorcClusterThreatRangeFraction of the gun's true (height-aware)
            // reach from that site (owner 12-06 rule: 98%, no margin)
            bool PorcClusterThreatGate = true;
            int PorcClusterThreatContacts = 2;
            int PorcClusterThreatRecentSeconds = 60;
            float PorcClusterThreatRangeFraction = 0.98f;
            // vehicle constructors: native drops their builds inside a scouted enemy gun's reach, so they only
            // take a site outside every known enemy static ground gun's reach (+ margin)
            array<string> PorcClusterVehicleUnits = { "armcv", "corcv", "legcv", "armacv", "coracv", "legacv" };
            float PorcClusterVehicleMargin = 112.0f;      // native mex_safety porc_margin 96 + 16
            // Tactical launchers against enemy heavy turret clusters (owner, 2026-11-02; systems/construction/front_tactical.as).
            // While two known Pulsars / Bulwarks / Bastions (seen now or ghost images) stand within TacticalClusterRadius
            // of each other, every such turret with one of our mexes / static land guns within TacticalFrontRadius gets
            // one launcher of ours (Paralyzer / Catalyst / Perdition) just inside its range, built by a T2 constructor
            // with T1 constructors helping, at a 10 s minimum metal income of TacticalMinMetalIncome and an energy
            // income of TacticalMinEnergyIncome. Off here; experimental_balanced turns it on. Log [FRONT][Tactical].
            bool Tactical = false;
            array<string> TacticalUnits = { "armemp", "cortron", "legperdition" };     // Paralyzer, Catalyst, Perdition
            array<string> TacticalTargets = { "armanni", "cordoom", "legbastion" };    // Pulsar, Bulwark, Bastion
            float TacticalClusterRadius = 700.0f;      // two targets this near each other open the step
            float TacticalFrontRadius = 2250.0f;       // a target counts with one of our mexes / porc this near it
            float TacticalMinMetalIncome = 90.0f;      // 10 s minimum metal income (owner 2026-11-13: was 150)
            float TacticalMinEnergyIncome = 3800.0f;   // energy income (owner 2026-11-16: was 5000)
            float TacticalRangeMargin = 120.0f;        // the site stands this far inside the launcher's range
            float TacticalShake = 40.0f;               // native looks this far round the site for room
            int TacticalMax = 12;                      // most standing at once
            float TacticalReach = 4000.0f;             // idle, guarding or assisting T2 constructors this near the site are asked
            float TacticalTakeRadius = 2000.0f;        // ... and ones walking to an unframed build this near
            int TacticalAssistT1 = 3;                  // T1 constructors helping an order
            float TacticalAssistReach = 4000.0f;       // ... from this near the site (FrontTactical::Update pulls them)
            int TacticalScanSeconds = 5;
            // Heavy static artillery (owner, 2026-11-13): Persecutor / Rattlesnake / Eviscerator, at the same
            // TacticalClusterRadius. With no two heavy turrets clustered: 1 heavy turret + 1 artillery = the full
            // launcher set, each in range of both; 2 artillery with no heavy turret near = 1 launcher in range of
            // both; 3+ artillery with no heavy turret near = the full set, each in range of a different pair.
            // Empty turns the artillery rules off.
            array<string> TacticalArtiTargets = { "cortoast", "armamb", "legacluster" };
            float TacticalArtiMinMetalIncome = 65.0f;   // owner 2026-11-13: 10 s minimum metal income for the artillery rules
            int TacticalSetSize = 2;                   // launchers in a full set (a Legion FRONT trading for Catalysts: +1 Perdition)
// Legion (owner, 2026-11-13): one Perdition, then Catalysts from a Cortex T2 constructor a Cortex FRONT ally
// trades over (systems/team/catalyst_trade.as). Log [Team][CatalystTrade].
bool TacticalCatalystTrade = true;
int TacticalLegionPerditions = 1;          // Perditions a Legion FRONT builds while it can trade for Catalysts
int TacticalTradeOfferSeconds = 4;         // offers collected before the requester picks a donor
int TacticalTradeDeliverSeconds = 300;     // an accepted request with no constructor by then is asked again
int TacticalTradeRetrySeconds = 60;        // between requests (a lost constructor, no donor)
int TacticalTradeFallbackSeconds = 300;    // no donor: the second Perdition is allowed this long
int TacticalTradeDonorKeep = 1;            // a donor gives an idle T2 constructor only when it keeps this many others
            // Hard AFUS admission floors, unlike native energy-table preferences.
            float MinimumMetalIncomeForAFUS = 70.0f;
            float MinimumEnergyIncomeForAFUS = 4000.0f;
            // Air emergency defense (owner, 2026-11-12; systems/combat/air_emergency_defense.as). While an allied
            // AIR's base emergency (AirBaseResponse contact) is on, the AirEmergencyDefenseFronts FRONTs whose
            // starts are nearest the attacked spot switch their non-spam T1/T2 land labs to fast-defense units
            // (AirEmergencyDefenseUnits), which move to the spot and patrol it, and stay on patrol after it ends.
            // The emergency ends AirEmergencyDefenseEndSeconds after AIR's last "on" (4 s after its "off").
            // A new spot over AirEmergencyDefenseNewSite from the old one is a new emergency (new nearest FRONTs).
            // Log [FRONT][AirEmergency].
            bool AirEmergencyDefense = true;
            int AirEmergencyDefenseFronts = 2;
            int AirEmergencyDefenseEndSeconds = 12;
            float AirEmergencyDefenseNewSite = 1500.0f;
            float AirEmergencyDefenseRerouteDistance = 400.0f;  // same emergency: the patrol follows a moved spot
            float AirEmergencyDefenseSquadMerge = 1200.0f;      // a later emergency this near an old squad reuses it
            float AirEmergencyDefenseApproach = 300.0f;         // the move point, this far from the spot toward home
            int AirEmergencyDefenseMaxSquads = 12;
            // Big attacks (owner, 2026-11-12): while the enemy ground metal near the spot has peaked at
            // AirEmergencyDefenseGroupMetal or more, new units hold at a rally point AirEmergencyDefenseGroupRally
            // short of the spot (toward this FRONT's start) and go in as one group once
            // AirEmergencyDefenseGroupMin of them stand within AirEmergencyDefenseGroupRadius of it and their
            // metal is AirEmergencyDefenseGroupCostRatio x the enemy metal there now; after
            // AirEmergencyDefenseGroupMaxWaitSeconds, or when the emergency ends, everyone waiting goes.
            // Timeout and cooldown (owner, 2026-11-14): a FRONT stops sending units after
            // AirEmergencyDefenseTimeoutSeconds of one constant emergency (its squad stays on patrol), and after
            // an emergency it answered ends it does not answer another within AirEmergencyDefenseCooldownRadius
            // of that spot for AirEmergencyDefenseCooldownSeconds.
            int AirEmergencyDefenseTimeoutSeconds = 240;
            int AirEmergencyDefenseCooldownSeconds = 120;
            float AirEmergencyDefenseCooldownRadius = 1500.0f;
            // Reach (owner, 2026-11-14): a FRONT whose labs' fast-defense units cannot reach the spot (static movement
            // area test of the spot and a 300-elmo ring round it), or whose AirEmergencyDefenseStuckUnits+ units sent got
            // none to the spot in AirEmergencyDefenseStuckSeconds, passes the emergency
            // on ("airemg|pass"); every FRONT re-ranks without it and the next nearest FRONT answers.
            // Vehicle labs that cannot reach are skipped while the same FRONT's bot labs still answer.
            int AirEmergencyDefenseStuckUnits = 3;
            int AirEmergencyDefenseStuckSeconds = 150;
            float AirEmergencyDefenseGroupMetal = 500.0f;
            int AirEmergencyDefenseGroupMin = 5;
            float AirEmergencyDefenseGroupCostRatio = 0.5f;
            int AirEmergencyDefenseGroupMaxWaitSeconds = 45;
            float AirEmergencyDefenseGroupRally = 1000.0f;
            float AirEmergencyDefenseGroupRadius = 350.0f;
            // Grunt, Pawn, Blitz, Incisor, Phobos, Alaris, Fiend, Tiger, Bull, Gunslinger, Sprinter, Banisher,
            // Welder, Hoplite, Gladiator, Mammoth (owner 2026-12-05). Each lab makes the ones it can build, in turn.
            array<string> AirEmergencyDefenseUnits = { "corak", "armpw", "armflash", "corgator", "legcen", "leghades",
                "corpyro", "correap", "armbull", "armlatnk", "armmav", "armfast", "corban", "armzeus", "legstr", "legaskirmtank",
                "corsumo" };
            // T3 response (owner, 2026-11-24). While an emergency this AI answers is on, its finished T3 gantries
            // (FRONT and TECH) build AirEmergencyDefenseT3Units (Razorback, Demon, Praetorian: each gantry the one
            // it can build), over their normal production; the units join the emergency's patrol squad.
            // TECH answers too: every TECH with a finished T3 gantry whose start is within
            // AirEmergencyDefenseTechRadius of the spot (0 = any distance) sends up to AirEmergencyDefenseTechHeavyLimit standing heavy T3s
            // (AirEmergencyDefenseTechHeavies: Thor, Titan, Juggernaut, Sol Invictus) to the spot once, when it
            // answers, and its gantries build the T3 units above. Everything sent stays on patrol after the
            // emergency ends (and through later emergencies elsewhere) until AirEmergencyDefenseReleaseSeconds
            // after it was assigned. TECH never passes an emergency on
            // ("airemg|pass" is the FRONT hand-off). Log [TECH][AirEmergency].
            bool AirEmergencyDefenseT3 = true;
            array<string> AirEmergencyDefenseT3Units = { "armraz", "cordemon", "legeshotgunmech" };
            array<string> AirEmergencyDefenseTechHeavies = { "armthor", "armbanth", "corkorg", "legeheatraymech" };
            float AirEmergencyDefenseTechRadius = 5000.0f;     // owner 2026-11-24: spot to TECH start (0 = any distance)
            int AirEmergencyDefenseTechHeavyLimit = 1;          // owner 2026-11-24: standing heavies per emergency, nearest first (-1 = all); gantry builds unlimited
            // Release (owner 2026-12-02): every unit leaves its emergency squad AirEmergencyDefenseReleaseSeconds
            // after it was assigned to it (FRONT fast-defense units, gantry T3 units, TECH's heavies) and goes back
            // to normal army control (Military::AiMakeTask). A released unit never rejoins a squad by itself; a
            // TECH heavy can be sent again by a later emergency. 0 = never released (the old behaviour).
            int AirEmergencyDefenseReleaseSeconds = 600;
            // Battlegroup (owner 2026-12-07, Pawn Retreat): every emergency squad is a native battle squad of this
            // behaviour.json "squad_formations" template in Brush Guard site defense (BattleSquadDefense mode 2) on
            // the spot: it seeks and brushes the enemy within the template's engage/seek radius of the spot, peels
            // on losses and repairs, instead of the old move-and-patrol route. A big attack (GroupMetal) holds the
            // squad at the rally until it is assembled (GroupMin, GroupCostRatio) or GroupMaxWaitSeconds; a small
            // one launches at once. No such template in the profile: this AI does not answer (logged once).
            string AirEmergencyDefenseTemplate = "brush_guard";
            // Tank masses (owner 2026-12-07, Pawn Retreat: three answering labs were each held by an open tank-mass
            // batch and sent nothing): a FRONT that answers hands its open FrontTankMass batch's gathered units to the
            // emergency squad, cancels the batch's unstarted recruits and closes it, so the lab builds the response.
            // The game opener batch still holds its lab. false: tank masses hold their lab (the old rule).
            bool AirEmergencyDefenseTakeTankMass = true;
        }
}
}
