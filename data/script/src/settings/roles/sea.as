// SEA defaults. Namespaces and mutable values are API-compatible.
// Profile hooks/JSON loaders may override these; do not reapply defaults at runtime.
// Role entry: ../../roles/sea/sea.as
namespace Global {
namespace RoleSettings {
namespace Sea {
            bool CoordinateTech = true;
            float TechYardTargetSeconds = 90.0f;
            int TechMinimumTurrets = 2; // preferred caretaker target, never a T2 yard admission requirement
            float TechContestedYardTargetSeconds = 180.0f;
            int TechContestedMinimumTurrets = 1;
            float TechHomeHarborRadius = 1200.0f;
            // D-343: a teammate's finished naval yard within TechHomeHarborRadius
            // counts as home for admitting a first T2 yard (crowded shared coast).
            bool AlliedHarborIsHome = true;
            bool TechReclaimT1 = true;
            float RearEconomyDistance = 650.0f;
            float ConversionGrowthStep = 150.0f;
            // Provisional basin control never equates missing contacts with victory.
            int SeaControlQuietSeconds = 90;
            int SeaControlSurveySeconds = 180;
            float SeaControlSurveyFraction = 0.60f;
            float SeaControlMinimumFleet = 600.0f;
            float ShoreAlliedAssetRadius = 640.0f;
            float ShoreStationCoverageRadius = 640.0f;
            float ExpansionRadarSpacing = 1400.0f;

            // D-268: shared shoreline intelligence and regional naval policy.
            bool CoordinatedFleet = true;
            int ShoreAccessCandidatesPerTick = 24;
            // Public 64-elmo terrain cells: exclude small rocks and narrow fragments.
            int ShoreMinimumLandCells = 64;
            array<string> ShoreFactoryDefinitions = {"armlab", "corlab", "leglab"};
            float ShoreFactoryClearance = 32.0f;
            float ShoreFactoryHeightVariation = 12.0f;
            float ShoreFactoryMaximumGrade = 0.25f;
            float ShoreFactoryAccessRadius = 640.0f;
            int ShoreMinimumInteriorCells = 16;
            int SubmarinePerimeterGroupSize = 4;
            int ConstructorShoreRevisitSeconds = 90;
            int OtherShoreRevisitSeconds = 180;
            int InteriorRevisitSeconds = 300;
            float ShoreTravelScoreScale = 12000.0f;
            float ShoreEnemyDistanceWeight = 2.0f;
            // Scout sight must cover shallow offshore yard sites as well as
            // the first water cell. This does not move submarine shore anchors.
            float ScoutShoreProbeRadius = 640.0f;
            // A due enemy beach outranks a first look at an ordinary shore.
            // Fresh sectors still cool down, leaving time for general survey.
            int EnemyShoreScoutPriority = 6;
            int EnemyShoreEdgeBonus = 3; // Edge approaches outrank interior beach revisits.
            int EnemyShoreRevisitSeconds = 45; // eligibility plus travel must fit an early-warning cycle
            float ScoutShoreSeparation = 960.0f;
            bool ScoutEdgeOverwatch = true;
            float ShoreApproachGrade = 0.65f; // Ranking hint; native movement remains authoritative.
            float SubmarineFocusRadius = 2200.0f;
            float SubmarineAdvanceStep = 512.0f;
            float SubmarineLineSpacing = 96.0f;
            int SubmarineDepartureCount = 3;
            int SubmarineDepartureSeconds = 30;
            bool BalancedFleetComposition = true;
            int FleetRecruitBatch = 3;
            // Ordered submarine / surface screen / heavier surface hull.
            // T2 retains existing T1 yards and their useful frigate baseline.
            array<string> ArmadaTierOneComposition={"armsub","armpship","armroy"};
            array<string> CortexTierOneComposition={"corsub","corpship","corroy"};
            array<string> LegionTierOneComposition={"legnavysub","legnavyfrigate","legnavydestro"};
            array<string> ArmadaTierTwoComposition={"armserp","armlship","armcrus"};
            array<string> CortexTierTwoComposition={"corssub","corfship","corcrus"};
            array<string> LegionTierTwoComposition={"leganavyheavysub","leganavyantiswarm","leganavycruiser"};
            float SubmarineCompositionRatio = 1.0f;
            float FrigateCompositionRatio = 1.0f;
            float DestroyerCompositionRatio = 1.0f;
            int FrigatesPerAntiAirShip = 2;
            // D-301 naval meta review: per-faction {sub, screen, heavy} count
            // ratios, replacing the flat 1:1:1 (the three ratios above stay as
            // the fallback for a profile that empties these arrays).
            // Armada T1: Corsair core, ~2 Ellysaw per Corsair, Eels a minority.
            // Cortex T1: Riptide:Oppressor ~5:2 (Build Atlas, Supreme 8v8).
            // Legion T1: Argonaut (anti-sub) : Syracusia (no ASW) ~3:1.
            // T2: the cruiser (Paladin/Buccaneer/Thalassa) is the core.
            array<float> ArmadaTierOneRatios={0.5f,4.0f,1.0f};
            array<float> CortexTierOneRatios={0.5f,4.0f,1.0f};
            array<float> LegionTierOneRatios={0.5f,4.0f,1.0f};
            int PreT2SurfaceShipsBeforeSubmarine = 6;
            array<float> ArmadaTierTwoRatios={0.5f,0.5f,2.0f};
            array<float> CortexTierTwoRatios={0.5f,0.5f,2.0f};
            array<float> LegionTierTwoRatios={0.5f,0.5f,2.0f};
            // D-301 capital step at the T2 yard: a battleship behind every
            // CruisersPerBattleship cruisers (from CapitalAfterCruisers, at
            // most MaxBattleships); shore siege ships once the fleet holds
            // SiegeFleetMetal, one per SiegeShipFleetMetal (max MaxSiegeShips).
            bool CapitalShips = true;
            int CapitalAfterCruisers = 3;
            int CruisersPerBattleship = 3;
            int MaxBattleships = 5;
            int FlagshipRequiredCruisers = 10;
            int FlagshipRequiredBattleships = 2;
            int FlagshipRequiredFusions = 3;
            int T2PacketInitialFrontline = 0;
            int T2PacketFrontlineGrowth = 0;
            int MissileShipMinimumFrontlineT2 = 0;
            int T2PacketRequiredCruisers = 3;
            int T2PacketRequiredBattleships = 1;
            // Owner 2026-12-13: before battleships a packet's core is
            // T2PacketRequiredCruisers cruisers and this many missile ships.
            int T2PacketRequiredMissileShips = 1;
            // Owner 2026-12-13 SEA fleet plan (doc/sea-production.md). After
            // the advanced constructors the T2 yard builds cruisers and
            // missile ships FleetCruisersPerMissileShip:1 over the standing
            // inventory. Once cruisers (built and queued; owner 2026-12-14: 3)
            // reach FleetBattleshipPhaseShips it builds battleships, cruisers
            // and missile ships FleetPhaseTwo* (2:2:1) from then on. There is
            // no cap on any of the three. FleetOpeningShips fleet hulls come
            // before the anti-nuke ship, jammer, radar and the submarine steps.
            int FleetCruisersPerMissileShip = 3;
            int FleetBattleshipPhaseShips = 3;
            int FleetPhaseTwoBattleships = 2;
            int FleetPhaseTwoCruisers = 2;
            int FleetPhaseTwoMissileShips = 1;
            int FleetOpeningShips = 4;
            float FlagshipFleetMetal = 8000.0f;
            float FlagshipSubCoverRatio = 1.25f;
            int MaxFlagships = 1;
            int FlagshipFleetCycles = 1; // 1-2 weighted phase-two cycles between capital ships
            int FlagshipJammerEscort = 1;
            int FlagshipAAEscort = 4;
            float SiegeShipFleetMetal = 5000.0f;
            int MaxSiegeShips = 4;
            float TierOneSiegeFleetMetal = 3000.0f; // Legion Octeres at the T1 yard
            int MaxTierOneSiegeShips = 2;
            // Siege hulls (no anti-sub weapon) wait while at least this much
            // known enemy submarine metal is on the home water.
            float SiegeMaxEnemySubMetal = 400.0f;
            // D-301: T2 AA ships (and Legion's Iapetus) escort the fleet
            // instead of patrolling home; an armed warship within its engage
            // range of a cohort is scored x EngagedTargetMultiplier.
            bool FleetAAEscort = true;
            // D-301: coast support only bombards targets the station outranges.
            float CoastStandoffMargin = 64.0f;
            float CoastCommanderReach = 450.0f;
            // Coast stations also stay outside every other known armed ground
            // contact's reach (+CoastStandoffMargin), not only the target's.
            bool CoastAllCover = true;
            float EngagedTargetMultiplier = 3.0f;
            float EngagedTargetMargin = 300.0f;
            float FrigateFiringRangeFraction = 0.85f;
            float FrigateKiteRangeFraction = 0.65f;
            float FleetStrafeStep = 384.0f;
            int FrigateMovementCommitSeconds = 4;
            // KI-611: gun hulls that outrange a hover kite it, holding fire from
            // outside its reach plus this margin (elmos).
            bool HoverKite = true;
            // KI-611: hulls that cannot out-trade an armed hover (no gun,
            // hover-blind, siege, or a gun that does not outrange it) step
            // home when one is within its reach plus this margin (elmos).
            bool HoverEvade = true;
            // KI-611: Legion drone carriers (legdrone). Their objective score
            // is multiplied so the fleet kills the carrier, not the drones.
            array<string> DroneCarrierHulls={"legnavydestro","leganavyantinukecarrier","legfhive","legspcarrier"};
            float DroneCarrierMultiplier = 2.0f;
            float HoverEvadeMargin = 200.0f;
            // A live advanced-yard frame owns the T2 transition even when its
            // original construction task loses the builder. Leaving it empty
            // stalls the economy and blocks the other SEA transition lease.
            bool TechRestaffFrame = true;
            // KI-611: hulls whose only weapons cannot target hovers (BAR
            // NOTHOVER torpedoes: the Legion Argonaut). They never take a
            // hover objective; when enemy hovers hold HoverResponseMetal on
            // the home water, HoverResponseShare of that hull's composition
            // share moves to the gun hull (the heavy slot).
            array<string> HoverBlindHulls={"legnavyfrigate"};
            float HoverResponseMetal = 1200.0f;
            float HoverResponseShare = 0.75f;
            float HoverKiteMargin = 60.0f;
            float HoverTargetMultiplier = 1.25f; // match ordinary ships for priority without making blind hulls engage
            // D-341: a gun cohort whose local surface power is at least this many
            // times the local enemy (armed hovers included) stands against hovers:
            // no HoverEvade step-away, no HoverKite back-off, and an uncatchable
            // hover chase ends at the engagement anchor instead of a withdrawal.
            // Lower = bolder. 0 disables (always the cautious D-302 micro).
            float HoverHoldAdvantage = 2.0f;
            // D-342: seconds a tidal/converter/fusion may find no water-layout site
            // (crowded allied coast) before SEA keeps the native placement for it.
            // 0 keeps layout-only placement (the old behaviour).
            int LayoutFallbackSeconds = 60;
            // owner 2026-12-12: advanced naval constructors whose layout order is deferred assist water builds within this radius
            float WaterAssistRadius = 1600.0f;
            // owner 2026-12-12: naval constructors (ships, advanced subs, naval engineers) keep out of
            // the true weapon reach of enemy ships an ally sees (systems/sea/sea_con_safety.as):
            // reach * ConSafetyFactor + ConSafetyPad, withdrawing ConSafetyWithdrawExtra past that
            // edge on a Wait of ConSafetyWaitSeconds
            float ConSafetyFactor = 1.02f;
            float ConSafetyPad = 32.0f;
            float ConSafetyWithdrawExtra = 160.0f;
            int ConSafetyWaitSeconds = 6;
            // D-343: every SEA economy/turret reservation must leave the side's
            // flagship a path from each yard's exit mouth LanePathDistance out to
            // open water and RearPathDistance back behind the yard.
            bool FlagshipPathCheck = true;
            float LanePathDistance = 800.0f;
            float RearPathDistance = 900.0f;
            // D-343: finished yards (own and teammates') within this distance of a
            // new SEA reservation are path-checked; farther yards cannot be affected.
            float YardPathRadius = 2500.0f;
            // Owner 2026-12-15 (narrow sea spawns: 8 Horses, Rock Jungle, Erebos
            // Lakes): size each shipyard berth's exit by the biggest hull it
            // builds, not by the yard: hull half-width (68 for a flagship's
            // 136-elmo move footprint) + FlagshipLaneClearance each side, for
            // FlagshipLaneLength straight past the yard front (the flagship turns
            // after ~140 elmos at full speed). Then the flagship must still sail
            // from the lane end to FlagshipEscapeRadius from the yard past every
            // structure and reservation, at planning and for every later
            // reservation (FlagshipPathCheck). Off: the old ExitLength x
            // (yard width + 2*ExitMargin) lane and the 800-elmo straight probe.
            bool FlagshipLane = false;
            float FlagshipLaneLength = 300.0f;
            float FlagshipLaneClearance = 12.0f;
            float FlagshipEscapeRadius = 1800.0f;
            // D-343: when the planned turret block cannot fit behind the harbor,
            // search rings around the shipyard and shrink the block (4x4 to 2x2).
            bool DynamicTurrets = true;
            // D-343: an economy zone that touches a teammate's reservation is
            // shrunk clear of it instead of being refused whole (shared coasts).
            bool ZoneAroundAllies = true;
            // D-344: converter annexes a full economy block may grow (0 disables),
            // and ring candidates tried per ask (one ask every two seconds at most).
            // Diagnostic [SEA][State]: ships within this distance of the start count as home.
            float DiagnosticHomeRadius = 1500.0f;
            // D-346: damaged ships fall back just outside known enemy reach
            // (+ ForwardRepairBuffer) and wait there to be healed, instead of
            // sailing to base. false restores the base retreat.
            bool ForwardRepair = true;
            bool RecoverySplitRoles = false;
            bool RepairRequireRecovery = false;
            // D-347: a rez sub keeps a resurrection this long before it may be
            // reassigned (repair jobs used to interrupt it every 2 s).
            int RecoveryResurrectCommitSeconds = 120;
            // D-348: route-order volume (2026-10-19 online lag with 144 subs).
            int FleetRerouteSeconds = 3;        // same-target re-route interval
            int FleetRoutesPerTick = 16;        // combat re-routes per census, rest next census
            bool MergeChasingCohorts = true;    // one pack per hull chasing one target
            float ChaseMergeRadius = 900.0f;
            // 0 preserves legacy target switching. Balanced enables a short
            // commitment so competing contacts cannot route-flip every census.
            int SubmarineTargetCommitSeconds = 0;
            int SubmarineTargetSignalGraceSeconds = 0;
            // D-351: submarine routes go out one leg at a time (elmos); the
            // next leg follows when the leg is walked. 0 = whole route.
            float SubmarineLegLength = 1024.0f;
            float FleetLegLength = 0.0f;          // balanced cuts surface routes into 500-elmo legs
            // D-351: a cohort keeps its current objective unless another of the
            // same rank scores this many times higher. 1 = no hold.
            float TargetHoldRatio = 1.5f;
            int FleetReunionFrames = 10; // independent attack tasks rejoin the main fleet within one third of a second
            bool PreferStrongestInRange = false;
            float ForwardRepairBuffer = 250.0f;
            float ForwardRepairLeadDistance = 512.0f; // extra headroom so a closing enemy does not pin the hold
            int ForwardRepairSearchCells = 3;     // 7x7 cells: include long-ranged naval fire before choosing a hold
            float ForwardRepairHealth = 0.75f;     // publish a point below this health
            float SquadronPushHealth = 0.50f;      // average fleet health required before a re-push
            float ForwardRepairMaxDistance = 3000.0f;
            int ForwardRepairSeconds = 30;         // a point expires unless renewed
            float UnknownContactRange = 500.0f;    // sonar contact with no definition
            int ConverterAnnexes = 4;
            int AnnexCandidates = 6;
            int T1ConverterPatchSize = 6;
            float SubmarineRetreatRadius = 2000.0f;
            // Lost-water recovery only; ordinary naval economy/combat is unchanged.
            bool CoastalFallback = true;
            int CoastLossSeconds = 30;
            int CoastRetakeSeconds = 60;
            float CoastDepotDistance = 800.0f;
            float CoastT2MetalIncome = 25.0f;
            float CoastT2EnergyIncome = 600.0f;
            bool AmphibiousInvasion = true;
            int InvasionSurveySeconds = 600; // all 64-elmo water samples need LOS AND sonar
            int InvasionQuietSeconds = 30;
            float InvasionSecureCoverage = 0.985f;
            float InvasionEscortMetal = 1500;
            float InvasionOffshoreDistance = 640;
            float InvasionWeaponMargin = 256;
            float InvasionMinMetal = 60, InvasionMinEnergy = 1200;
            int InvasionLabTurrets = 6, InvasionGantryTurrets = 12;
            int GantryHoversPerSignature = 10;
            int InvasionWaveSize = 6, InvasionWaveSeconds = 90;
            bool CompactEconomy = true; // compact layout/economy policy; independent of experimental fleet/production
            bool ContinuousEconomy = false;
            int OpeningTidals = 0;
            int OpeningMexes = 4;
            float OpeningMexRadius = 2400.0f;
            // Owner 2026-12-18: the opening marches to water enemy territory touches
            // (then a sea), never a pond with no enemy start; see sea_opening_water.as.
            bool OpeningSeaTarget = true;
            float OpeningSeaMaxMarch = 4000.0f;        // elmos from the start
            float OpeningSeaFriendlyPenalty = 2000.0f; // a sea no enemy touches scores this much farther
            float OpeningSeaLocalRadius = 640.0f;      // shallow water this close to the target counts as there
            float OpeningSeaArrive = 96.0f;            // walk until within build distance + this of the target
            int OpeningSeaWalkSeconds = 240;           // then give up and build where the commander stands
            int EconomyTurretSide = 4;
            bool T2EconomyTemplate = false;
            float CompactPadClearance = 32.0f;   // exact mini-pad reservation margin; keeps adjacent pads tileable
            float CompactPadFusionGap = 16.0f;    // gap between the nano band and rear fusion envelope
            int CompactPadMaxBlocks = 4;          // compact 2x2/fusion modules may tile after the prior block is complete
            int TidalClusterSites = 48;
            float FactoryEconomyClearance = 128.0f;
            int FusionMinimumTurrets = 2;
            int T2EconomyCaretakerTarget = 2;
            int T2EconomyArmadaFusionTarget = 4;
            int T2EconomyOtherFusionTarget = 6;
            // Owner 2026-12-15: the T2 template is one of two compact blueprints,
            // each 4 naval fusions + 8 advanced naval converters + 8 (strip,
            // 592x304) or 9 (square, 432x416) naval turrets, laid so at least
            // CompactReachShare of the turrets reach every fusion and converter.
            // Sites are searched in rings round the harbour (rear first, then
            // the sides, then forward), CompactTemplateRingStep apart out to
            // EconomyBlockRadius; the flagship's escape vetoes a site. The plan
            // waits for the first T2 berth (at most CompactBerthWaitSeconds) so
            // the yard and its lane are reserved first.
            bool CompactTemplate = false;
            float CompactReachShare = 0.8f;
            float CompactTemplateInner = 256.0f;
            float CompactTemplateRingStep = 64.0f;
            int CompactBerthWaitSeconds = 90;
            // Owner 2026-12-15: compact search reach from the harbour (8 Horses:
            // the channel near the yard holds its exits, tidals and defences).
            float CompactTemplateRadius = 2200.0f;
            // Owner 2026-12-15: the free cluster's reach for fusions and
            // converters from its turret grid centre (turrets within 113).
            float CompactClusterRadius = 287.0f;
            // Owner 2026-12-18: elmos between neighbouring turrets of the compact 3x3
            // grid (square and cluster). 0 = footprints touch; the old grid left 32.
            float CompactTurretGap = 0.0f;
            // Owner 2026-12-18: elmos between the turret block and the naval fusions and
            // advanced naval converters, and between those pieces. 0 = flush (was 16).
            float CompactPieceGap = 0.0f;
            // Owner 2026-12-15: length of a standing yard's straight exit zone;
            // 0 keeps ExitLength (test lever for narrow channels).
            float YardExitCone = 0.0f;
            // Owner 2026-12-13: FRONT-style eco pad when the T2 template never fits (systems/sea/sea_eco_pad.as).
            bool EcoPad = false;
            int EcoPadAfterSweeps = 2;           // failed 84-probe template sweeps (~40 s each) before the fallback
            int EcoPadAfterCompactSweeps = 1;    // complete compact-pad sweeps after the main template before FRONT-style fallback
            int EcoPadShapes = 3;                // 1 = 4x4 turrets, 2 = 2x8, 3 = both
            int EcoPadConverterLayers = 2;
            float EcoPadConverterShare = 0.8f;   // of four naval fusions' energy
            int EcoPadMaxConverters = 16;
            int EcoPadMinReactorBays = 2;
            int EcoPadMinSupport = 8;
            int EcoPadCandidates = 144;
            float EcoPadSearchRadius = 256.0f;
            float EcoPadNeighbourClearance = 0.0f;
            int EcoPadPlanTries = 16;
            int EcoPadRetrySeconds = 120;
            int EcoPadFirstNanos = 4;
            int EcoPadNanosPerFusion = 3;
            int EcoPadNanosInFlight = 2;
            int EcoPadNanoWaitSeconds = 90;      // the first fusion waits at most this long for FusionMinimumTurrets
            int EcoPadOverflowCandidates = 48;
            int EcoPadPrintMinutes = 10;
            // SEA layout economies size conversion from actual surplus, not
            // the legacy 40 M/s ceiling (still retained for legacy callers).
            int ConverterParallelProjects = 3;
            int TidalParallelProjects = 1;
            bool AssistEconomyProjects = false;
            float ConverterEnergyReserve = 100.0f;
            float FusionBudgetSeconds = 360.0f;
            float EconomyBlockRadius = 1400.0f;
            // D-188: independent policy over the shared native reservation engine.
            bool ExperimentalBuild = false;
            bool ForwardHarbors = true;
            bool AdaptiveFleet = true; // SEA combat is independent of base-layout migration
            bool RR04Combat = false;
            int RR04ScoutMusterSize = 1;
            int RR04ScoutMusterSeconds = 120;
            bool RR04ScoutAvoidStaticDefences = true;
            float ScoutStaticDefenceMargin = 256.0f;
            // owner 2026-12-16: 5 ships attacking one static together may take on a
            // static that outranges them (was 7).
            int StaticDefenceMinimumShips = 5;
            // owner 2026-12-16 (Deeploria AI 11 Argonauts vs Urchins): a ship never targets
            // or enters the reach of a sea static that outranges it unless a pack of
            // NavalStaticPackShips attacks it with one command; ships that outrange a static
            // engage from NavalStaticStandoff of their true (height-aware) range and give
            // NavalStaticGhostVolleys volleys at ghost images. Native: SetNavalStaticPolicy.
            bool NavalStaticRule = true;
            bool NavalStaticSeaOnly = true;
            float NavalStaticStandoff = 0.98f;
            float NavalStaticKeepOut = 32.0f;
            int NavalStaticPackShips = 5;
            int NavalStaticGhostVolleys = 2;
            // Owner 2026-12-17: outranged ships form a pack on a static within their true range +
            // this, and ships that outrange it sail to a ghost image within their true range + this.
            float NavalStaticEngageBand = 400.0f;
            // Owner 2026-12-17: the pack attacks like rocket artillery on a heavy: gather at a ring
            // NavalPackHoldBand outside the static's reach, wait for ships within NavalPackWaveBand of
            // it (at most NavalPackWaitSeconds once NavalStaticPackShips are there, or until one is
            // hit), then every ship at the ring gets one attack command in the same frame. A ship
            // arriving later joins when NavalPackJoinEngaged are fighting. Native: SetNavalPackWave.
            float NavalPackHoldBand = 150.0f;
            float NavalPackWaveBand = 500.0f;
            int NavalPackWaitSeconds = 20;
            int NavalPackJoinEngaged = 2;
            int NavalPackAttackSeconds = 30;
            int MinimumAttackShips = 3;
            float DefendAttackRatio = 1.08f;
            int DefendVictorySeconds = 5;
            float StaticDefenceRangeMargin = 128.0f;
            int RR04MinimumAA = 1;
            int RR04MaximumAA = 5;
            float RR04HeavyAirCost = 2000.0f;
            int RR04AAPerHeavyAir = 3;
            int RR04AssaultSubs = 5;
            int RR04SeaWonAssaultSubs = 60;
            int RR04SuperFleetUnits = 20;
            int RR04FirstCapitalFleetUnits = 12;
            int T1CombatStopAtT2Ships = 10;
            int T1AttackSubMaximum = -1;
            int RR04ExtraNukeCooldownSeconds = 120;
            int RR04FrigatesPerDestroyer = 4;
            int RR04T1AntiSubShips = 3;
            bool NativeSurfaceCombat = false; // RR04-compatible native DEFEND/ATTACK surface squads
            bool NativeSurfaceMetalWaves = false;
            bool NativeSurfaceReinforcements = false;
            float NativeSurfaceReinforceRadius = 768.0f;
            int NativeSurfaceReinforceRouteSeconds = 10;
            float NativeSurfaceRallyFraction = 0.25f;
            int NativeSurfaceWaveMinShips = 5;
            int NativeSurfaceWaveMaximumShips = 20;
            int NativeSurfaceWaveStagingMinimumSeconds = 30;
            int NativeSurfaceWaveStagingMaximumSeconds = 45;
            float NativeSurfaceWaveMinPower = 0.0f;
            int NativeSurfaceFailureGrowthShips = 2;
            int NativeSurfaceFailureMaximumShips = 20;
            int NativeSurfaceFailureResetSeconds = 90;
            float NativeSurfaceFailureStrengthRatio = 0.0f; // zero retains the legacy count policy
            bool NativeSurfaceLocalThreats = false;
            float NativeSurfaceEnemyMetalRatio = 1.05f;
            float NativeSurfaceSmallContactMetal = 1200.0f;
            int NativeSurfaceSmallContactMinShips = 3;
            int NativeSurfaceWaveTimeoutSeconds = 120;
            int NativeSurfaceUrgentMinShips = 3;
            float NativeSurfaceUrgentHomeMetal = 1.0f;
            bool NativePacketAlliedCoordination = false;
            int NativePacketSummarySeconds = 2;
            int NativePacketSummaryExpirySeconds = 8;
            int NativePacketAllyWaitSeconds = 45;
            int NativePacketResumeQuietSeconds = 45;
            int NativePacketLowContactSeconds = 30;
            float NativePacketResumeShipShare = 0.60f;
            float NativePacketCombinedEnemyRatio = 1.05f;
            float NativePacketRallyLaneFraction = 0.15f;
            float NativePacketFallbackLaneStep = 0.15f;
            float FleetThreatRangeMargin = 500.0f;
            int AirNavalSupportExpirySeconds = 20;
            int VictoryQuietSeconds = 60;
            int VictorySurfaceReserve = 36;
            bool FleetOperations = true;
            bool FleetAttackKnownBases = true;
            bool SubmarineHoldFireline = true;
            bool SubmarineBattleGroups = false;
            bool SubmarineAdvanceWithoutTarget = false; // opt-in offensive lane search for untargeted T1/T2 subs
            int SubmarineBattleFastShips = 4;
            float SubmarineBattleJoinRadius = 2400.0f;
            float SubmarineBattleRearGap = 480.0f;
            float SubmarineBattleRangeFraction = 0.98f; // owner 12-06 rule: 98% of true range (PR #93 had 0.90 nominal)
            float SubmarineReplacementRatio = 1.15f;
            float SubmarineReplacementRadius = 384.0f;
            int SubmarineReplacementSeconds = 90;
            int SubmarineReplacementHoldSeconds = 60; // D-348: a reserve held this long joins the fight
            array<string> FirelineSubmarineDefinitions = { "armsub", "corsub", "legnavysub" };
            // Master switch for SEA per-hull MOVE compaction (D-243).
            bool CompactMoveRoutes = true;
            // D-340: also compact every untargeted route (withdrawal, hold, screen,
            // escort, assembly, coast). Only a close targeted approach stays exact.
            // false restores D-243's transit-only gate.
            bool CompactUntargetedRoutes = true;
            bool VerifyPowerIndex = false; // correctness games only; duplicates the legacy scan
            // D-231: SEA-only mission, grouping and economic growth controls.
            float RecoveryOpportunityMultiple = 3.0f;
            float FleetRowSpacing = 96.0f;
            int FleetFormationColumns = 0;
            float FleetFormationLeash = 0.0f;
            float FleetRallyLaneFraction = .20f;
            int FleetRallyWaitSeconds = 60;
            // Owner 2026-12-16: a main-fleet packet assembles at the furthest-forward water mex cluster
            // on our half of its water body (replaces the lane-fraction rally; that stays the fallback).
            // A spot is on our half while its share of (ally start + enemy start) distance from the
            // nearest allied start is at most FleetRallyForwardShare.
            bool FleetRallyForwardMex = false;
            float FleetRallyForwardShare = 0.50f;
            // Owner 2026-12-16: only when an allied SEA seat shares this water body, the strength gate
            // counts every allied armed ship on the body, and a packet counts allied armed ships at its
            // rally toward its minimum, so the two SEA seats assemble and launch as one group.
            bool JointSeaPacket = false;
            bool SurfaceSkirmish = false;
            float SurfaceProbeRatio = 1.0f;
            float SurfaceUnknownReach = 800.0f;
            float SurfaceRange = 0.90f;
            float SurfaceMoveArrival = 20.0f;
            float UnseenDamageShare = 0.15f;
            float FleetUnseenDamageShare = 0.10f;
            int UnseenDamageSeconds = 3;
            float JointObjectiveRadius = 2200.0f;
            float JointSeaPacketRadius = 900.0f;
            int FleetRallyHysteresisSeconds = 8;
            int CheckpointRefreshSeconds = 5;
            float CheckpointMinimumProgress = .20f;
            float CheckpointLaneRadius = 1200.0f;
            float CheckpointSpacing = 600.0f;
            float CheckpointThreatRadius = 600.0f;
            float RallyEnemyClearance = 1000.0f; // DEFEND/muster may skirmish, but never wait beside an enemy
            float LaneMexLaneRadius = 1200.0f;
            float LaneMexArrivalRadius = 384.0f;
            float FleetEnemyBaseHelpRadius = 1000.0f;
            int FleetHelpAdjacentLanes = 1; // own lane plus this many neighboring SEA seats
            float FleetLaneCorridor = 500.0f; // normal attacks stay this far from the assigned lane centre
            float FleetOwnLaneTargetMultiplier = 1.5f; // own lane wins normal target ties without ignoring urgent neighbor defense
            float FleetOtherOpponentMultiplier = 0.7f; // visible intruder in this lane is discounted, but urgent threats remain usable
            float FleetJointReserveRatio = 1.25f; // donor keeps this much force relative to its own lane enemy
            float FleetJointAttackRatio = 1.15f;  // combined recipient + donor force required against the target lane
            float FleetCohortRadius = 720.0f;
            int FleetCohortMaximum = 24;
            float FleetPursuitLeash = 1000.0f;
            float FleetClosingSeconds = 12.0f;
            float FleetRepairHealth = .45f;
            int FleetFailureSeconds = 30;
            float GrowthHomeRadius = 1600.0f;
            float GrowthReserveShare = .45f;
            float EnergyBufferSeconds = 12.0f;
            int ExpansionCandidates = 5;
            // D-300 surface task force: same-body surface combat cohorts
            // within TaskForceRadius of the lead share its target and goal.
            bool SurfaceTaskForce = true;
            float TaskForceRadius = 2200.0f;
            float ActiveFleetRegroupRatio = 1.5f;
            float FleetAverageHealthFallback = 0.0f;
            float FleetAverageHealthResume = 0.0f;
            // Owner 2026-12-14: hold a wave while the last enemy fleet that engaged ours on this
            // water body exceeds this share of our living ships' and subs' metal there (0 = off).
            float FleetStrengthAttackShare = 0.0f;
            int FleetReleaseCount = 7;
            int FleetReleaseSeconds = 60;
            int FleetHarborReleaseSeconds = 1;
            // SEA squads (SeaSquads): surface combat cohorts of one water body
            // gather at a rally and attack together, the way native
            // DEFEND/ATTACK squads do. Replaces the count/timer release and
            // the task force for surface combat cohorts when on.
            bool SquadControl = false;
            // Match allied SEA starts to distinct opposing SEA starts in
            // lateral order, then prefer that sector's contacts. Urgent home
            // threats retain permission to break the assignment.
            bool SquadOpposingStarts = false;
            int SquadMinShips = 0;
            bool LightAssaultNoRetreat = false;
            int SquadBreakoutShips = 20;
            int SquadBreakoutStartSeconds = 900;
            int SquadBreakoutStep = 5;
            int SquadBreakoutSeconds = 30;
            int SquadWaveGrowth = 0;
            float SquadLossShare = 0.0f;
            float SquadCasualtyLossShare = 0.0f;
            int SquadLargeFleetShips = 0;
            float SquadLargeFleetLossShare = 0.0f;
            float SquadCasualtyOverfillShare = 0.0f;
            float SquadCasualtyRegroupRadius = 256.0f;
            int SquadCasualtyMoveSeconds = 12;
            int SquadCasualtyQuietSeconds = 45;
            float SquadMinPower = 150.0f;        // native quota.attack equivalent (behaviour.json power)
            float SquadAttackScale = 1.0f;       // x strongest reachable enemy group influence
            float SquadFightWorthShare = 1.0f;   // required own/enemy metal share for launch
            float SquadRetreatRatio = 0.7f;      // own/enemy metal that enters bounded pressure
            float SquadGatherRadius = 900.0f;    // cohort centre to rally to count as gathered
            float PacketGatherReadyShare = 0.90f; // offensive packet members within SquadGatherRadius before release
            int PacketStagingMaxSeconds = 20;
            float PacketStagingMetalShare = 0.80f;
            int JointMetalWaitSeconds = 10;
            float SquadJoinDistance = 2400.0f;   // a launched cohort may reach an attacking squad within this
            int SquadRegroupSeconds = 16;        // native IsMustRegroup cadence
            int SquadRegroupMaxSeconds = 60;     // native regroup timeout
            float SquadRegroupArrivalRadius = 384.0f;
            float SquadReleaseCohesionRadius = 100.0f;
            float SquadLegReleaseShare = .85f;
            int SquadPressureSeconds = 3;
            int SquadPressureHoldSeconds = 15;
            int SquadPressureCooldownSeconds = 20;
            float SquadPressureStep = .05f;
            float SquadPressureMinimumStep = 500.0f;
            float SquadPressureMaximumStep = 800.0f;
            int SquadPressureResumeShare = 90;
            int SquadGatherRouteRefreshSeconds = 15; // repair a live but stalled rally queue
            int SquadStageAdvanceSeconds = 30;
            float SquadStageAdvanceStep = 0.05f;
            float SquadGatherFallbackStep = 0.10f;
            float SquadFallbackStep = 0.15f;
            float SquadRallyMinimum = 0.05f;
            float SquadRallyThreatStep = 0.05f;
            int SquadRearmSeconds = 30;
            float SquadLeadSwitchRatio = 1.5f;
            float SquadSafeThreat = 0.1f;        // aiBattle.SurfThreat at or below this counts as safe
            int SquadEnemyMemorySeconds = 15;    // retain last-seen naval strength without blocking dead fleets for a full wave
            float SeaLaneShoreClearance = 128.0f; // only clear the hull from land; do not pull open-water lanes
            // Keep assigned seats laterally distinct; resource attraction uses
            // multi-spot mex cluster centroids, never every individual spot.
            float SeaLaneResourceWeight = 1.5f;
            float SeaLaneSpacingWeight = 32.0f;
            float SeaLaneDepthWeight = 4.0f;
            int SeaLaneSimplifyLookahead = 48;
            // Joint allied fleet (SeaFleet): allied SEA squads on one water body
            // share summaries, plan together which enemy fleet to fight, meet
            // between their rallies and launch together. Each AI computes the
            // same deterministic plan; a joint move needs every partner to
            // publish the same target. Requires SquadControl.
            bool JointFleet = false;
            bool PerPlayerTargets = true;        // group enemy fleets by owning player as well as position
            float EnemyForceRadius = 1200.0f;    // contacts within this of a fleet centre join it
            float EnemySupportRadius = 2200.0f;  // other enemy fleets this close count as support
            float SquadSplitMargin = 1.3f;       // every part of a split must clear its bar by this
            bool SquadAllowSplit = true;
            int JointMeetSeconds = 60;           // then launch with whoever arrived, if still strong enough
            int JointLaunchGraceSeconds = 10;    // power-quota abort waits this long after a joint launch
            float SquadUnlocatedWeight = 1.0f;   // remembered enemy metal outside known fleets, added to every fleet's threat
            float JointReadyShare = 0.75f;       // share of available metal gathered at the meet point to report ready
            int FleetSummarySeconds = 2;
            int FleetSummaryExpirySeconds = 6;
            int FleetJointLeaseSeconds = 60;
            float SquadAllyFightRadius = 2200.0f; // credit an ally only near the same local target on the same body
            float AlliedHarborDefenseRadius = 2400.0f; // protect allied SEA starts before the enemy reaches the yard
            float AlliedHarborDefenseShare = 0.5f;     // ceil half of ready local hulls; stable cohort detachments
            bool SquadSharedWaypoint = false;     // joined surface combat uses one shared movement point
            int SquadAttackWaypointMaximum = 0;  // 0 keeps the native route; balanced uses <=4 checked naval legs
            int FleetSearchSeconds = 45;
            // Owner 2026-10-19: same-target re-route floor per cohort and cap per
            // tick (0 = off; experimental_balanced sets 3 s and 8).
            int FleetReroutesPerTick = 0;
            array<string> CombatSubmarineDefinitions = { "armsub", "corsub", "legnavysub", "armserp", "corssub", "armsubk", "corshark", "leganavyheavysub", "leganavybattlesub" };
            float SubmarineShoreMinimumDistance = 0.0f;
            float SubmarineShoreRangeFraction = 0.95f;
            float SubmarineShoreSafetyMargin = 96.0f;
            float SubmarinePerimeterMaximumThreat = 0.1f;
            int SubmarinePerimeterSeconds = 90;
            int SubmarinePerimeterCandidates = 32;
            float FleetScreenRadius = 1100.0f;
            float FleetScreenRatio = 1.2f;
            // Legion assault frigates are the torpedo/ASW screen for gun
            // destroyers when no naval contact is available to engage.
            bool FrigateDestroyerScreen = false;
            float FrigateDestroyerScreenRadius = 2200.0f;
            float FrigateDestroyerScreenDistance = 320.0f;
            int LegionFrigateHoverScoutsPerShip = 0;
            float FleetLaneSpacing = 72.0f;
            int FleetScouts = 3;
            // D-300: small-boat waste (27 Skaters built, 24 lost in a natural
            // Supreme game). Losses beyond the first live scout are replaced
            // after ScoutReplacementSeconds; Skater/scout boats from every
            // channel (scout floor, air counter, composition AA) are capped at
            // min(SmallBoatMax, SmallBoatBase + fleet metal / SmallBoatFleetMetal).
            // KI-610: scouts treat known armed enemy ships as threat (range + margin).
            bool ScoutAvoidShips = true;
            float ScoutShipMargin = 200.0f;
            float ScoutReplacementSeconds = 120.0f; // D-301: was 90 (still 10-12 built per game)
            int SmallBoatBase = 1;
            int SmallBoatMax = 4; // D-301: meta ~1 per 6-10 ships; was 6
            float ScoutOpeningChance = 0.0f;
            int ScoutOpeningCount = 1;
            int ScoutSteadyTarget = 1;
            float SmallBoatFleetMetal = 1500.0f;
            int SmallBoatAirMax = 8;            // D-301: AA-counter budget when enemy air is the deficit layer
            float SmallBoatAirFleetMetal = 750.0f;
            bool T1SubmarinesAfterT2 = true; // constructors and urgent counters retain precedence
            // Keep the normal T1 surface composition until this many naval
            // fusions are complete. 0 preserves the pre-gate T1 sub stream.
            int T1SubmarinesAfterT2Fusions = 0;
            // -1 preserves the old post-retirement stream. A non-negative
            // value enables a finite, urgent home-defense-only replacement cap.
            int T1SubmarineHomeDefenseMaximum = -1;
            bool AssaultSubResponse = false;
            int AssaultSubResponseMinimum = 3;
            float AssaultSubResponseRatio = 2.0f;
            int AssaultSubFrontlinePerShip = 0;
            float FirstT2BankSeconds = 2.0f; // startup buffer; full package still needs sustained M/E funding
            int HarborSurveySeconds = 90; // keep an untouched site stable long enough for reconnaissance
            float ShoreSurveyCell = 320.0f;
            int ShoreSurveySeconds = 45;
            float AntiNukeBaseRadius = 480.0f;
            float AntiSubArcRadians = 2.4f; // shallow concave firing line, within underwater weapon range
            float AntiSubRangeFraction = 0.92f;
            float AntiSubFrigateRangeFraction = 0.82f; // Legion: 460 torpedo range, only 400 own sonar
            bool RespectCarrierControl = true; // yield attached drones to the game's carrier gadget
            bool HybridScoutAirResponse = true; // SEA scout/dedicated AA interception, all factions
            int ScoutPatrolSeconds = 120;
            float ScoutMaximumThreat = 0.1f;
            bool ScoutDiagnostics = false;
            float ScoutArrivalRadius = 96.0f;
            float ScoutRouteThreatWeight = 8.0f;
            float ScoutRouteSampleSpacing = 80.0f;
            float ScoutRouteMinimumDepth = 12.0f;
            int ScoutFailedSectorSeconds = 30;
            bool ScoutSurfaceRaids = false; // Keep dedicated scouts on separate shore surveys.
            int ScoutRaidMinimumShips = 3;
            int ScoutRaidSurveyReserve = 1; // continue discovering other yards during a raid
            float ScoutRaidRecruitRadius = 2400.0f;
            float ScoutRaidAssemblyRadius = 640.0f;
            float ScoutRaidRangeMargin = 96.0f;
            float ScoutRaidMinimumHealth = 0.75f;
            int ScoutRaidAssemblySeconds = 30;
            int ScoutRaidMaximumSeconds = 90;
            float ScoutRaidFiringRangeFraction = 0.9f;
            float ScoutRaidArcRadians = 1.0f;
            float ScoutRaidFormationSpacing = 72.0f;
            float ScoutRaidRepositionDistance = 96.0f;
            float NavalAAFormationSpacing = 320.0f; // capped by shortest AA range for overlapping coverage
            int NavalAAColumns = 6;
            float NavalAAInterceptSeconds = 12.0f;
            int NavalAAContactMemorySeconds = 8;
            float HybridSubCoverWeight = .5f; // T1 destroyer cost includes its surface gun; avoid valuing all of it as anti-sub
            float ThreatResponseRadius = 6000.0f;
            float AirCounterRatio = 0.7f;
            float SubCounterRatio = 1.2f;
            int FleetThreatMemorySeconds = 30; // retain a lost contact's cost, never its live hidden position
            int SubThreatMemorySeconds = 120;  // D-347: submarines vanish between sonar pings; keep their cost longer
            // Owner 2026-12-14: unidentified surface radar blips closing on the
            // harbour count as urgent home threats (SeaCombat inbound blips).
            bool InboundBlips = true;
            float InboundBlipRadius = 4500.0f;        // from the harbour
            float InboundBlipMinClosing = 12.0f;      // elmos per second toward the harbour
            float UnknownSurfaceContactMetal = 300.0f; // per blip; its UnitDef is not known yet
            // Owner 2026-12-14: low-priority picket radars (SeaPicket).
            bool PicketRadarsEnabled = true;
            int PicketRadars = 1;                     // map config SeaPicketRadars overrides
            float PicketRadarDistance = 2400.0f;      // along the route from the harbour, at most 45% of it
            float PicketRadarSpacing = 1500.0f;       // a second picket at least this far from the first
            int PicketRadarStartSeconds = 240;
            float PicketRadarMinMetalIncome = 8.0f;
            float PicketRadarEnemyClearance = 900.0f;
            int PicketRadarRetrySeconds = 120;
            float UnknownSubContactMetal = 500.0f; // conservative sonar uncertainty, not a revealed UnitDef cost
            float FleetAirCoverShare = 0.06f;
            float FleetSubCoverShare = 0.3f;
            float SiegeFleetMetal = 4500.0f;
            float FleetAssemblySeconds = 120.0f;
            // D-300: SEA's own first-T2 gate. 30 M/s was never reached in a
            // natural Supreme game (plateau 26.4 M/s, T1 only for 25 min).
            float TechMinimumMetalIncome = 16.0f;
            float TechMinimumEnergyIncome = 400.0f; // SEA only; the shared ladder keeps MinimumEnergyIncomeForT2Shipyard
            int TechMinimumScreenShips = 0;
            // While the first T2 yard is wanted and unfinished, hold
            // discretionary T1 hulls (counters still answer threats) for at
            // most TechSaveMaxSeconds so the bank can fund the package.
            bool TechSave = true;
            float TechSaveMaxSeconds = 240.0f;
            int TechLateMinute = 15;          // after this, qualified SEA may frame T2 without the full package forecast
            float TechSaveContestRatio = 0.6f; // no save while enemy ships in our water exceed this share of ours
            int TechSaveTrickle = 3;           // every 3rd held factory ask still builds a T1 hull
            int TechSaveContestedTrickle = 5;
            float TechSaveContestedScreenMetal = 1200.0f;
            float CapitalAssistRadius = 900.0f;
            int CapitalAssistWorkers = 3;
            float HarborSearchRadius = 1200.0f;
            float ForwardHarborSearchRadius = 2400.0f; // crowded allied coasts can exhaust the opening-radius search
            int T2HomeSearchQueries = 8; // bounded expensive geometry probes per home T2 search call
            float TechHomeCompactSearchRadius = 2400.0f; // second-pass home T2 radius; same-water path and threat checks still apply
            float TechHomeCompactExitLength = 128.0f; // full 800-elmo exit is tried first; compact fallback keeps T2 on tight coasts
            float FirstPlannedHarborAdvance = 768.0f; // leave rear economy room when the native opening yard hugs shore/map edge
            float EnergyPerMetal = 25.0f;
            float ExitLength = 800.0f; // protected departure lane beyond densely packed support
            float ExitMargin = 48.0f;
            float HarborFogBuffer = 192.0f; // current allied LOS beyond the factory nose, admission only
            int CommanderHandoffTurrets = 4; // completed, in range; frames/reservations never count
            int T1CaretakerTarget = 0; // completed and reserved caretaker pads for each T1 shipyard
            int T1YardMinimumSupport = 0; // completed static caretakers before relying on mobile assist
            int CapacityObservationSeconds = 10;
            float CapacityHighMetal = 0.85f;
            int SupportParallelProjects = 4; // one per yard, shared live resource ledger
            bool CapacityUsesConversionEnergy = true; // subtract lost conversion metal when redirecting energy
            bool OverflowFactories = true;
            float OverflowGantryMetalReserve = 6000.0f; // bank remaining after the entire gantry cost
            float AmphibiousInterceptRadius = 5000.0f; // same connected sea; observed contacts only
            float AmphibiousInterceptMinimumMetal = 500.0f; // includes the 970-metal Marauder; not a tier proxy
            float HarborMaxThreat = 1.0f;
            int MaxProductionYards = 8;
            float TechPackageSeconds = 240.0f; // D-300: was 150 (package unaffordable below ~30 M/s)
            float TechPackageIncomeShare = 0.85f; // D-300: was 0.65; TechSave frees the T1 hull share
            float WorkforceHorizon = 45.0f;
            float EconomyIncomeShare = 0.45f;
            float ForwardMinimumGain = 800.0f;
            float ForwardStep = 900.0f;
            int ForwardStableSeconds = 30;
            int ForwardRecheckSeconds = 120;
            int MaxSupportPerBerth = 64; // finite useful local footprint, not a construction quota
            int ReservedSupportPerFactory = 64; // dense rear/sides; terrain can yield a smaller footprint
            int T2MaxSupportPerBerth = 64; // profile lever; experimental_balanced limits a T2 shipyard to 24
            bool SeaplanesAfterT2 = true;
            float SeaplaneBranchChance = .45f;
            float SeaplaneMinimumMetalIncome = 80.0f; // minimum over the shared last-ten-second window
            float SeaplaneMinimumEnergyIncome = 1500.0f;
            float SeaplaneMetalReserve = 500.0f; // retained in addition to the full platform cost
            float SeaplaneEnergyReserve = 1000.0f;
            float NearbyMexRadius = 2400.0f; // fixed home harbor radius, not an ever-moving expansion centre
            float HomeMexRadius = 0.0f; // D-352: SEA's land spots around its commander (0 = the shared MexClaim::HomeRadius)
            bool ExpandMexClusters = true; // SEA only, independent of experimental economy/layouts
            float ExpansionMexRadius = 3600.0f; // follows the constructor; no home-radius or income ceiling
            float ExpansionClusterRadius = 600.0f;
            float ExpansionMaxThreat = 0.1f; // unarmed workers wait for navy to clear known weapon coverage
            float ExpansionThreatBuffer = 256.0f;
            float ExpansionEscortMetal = 600.0f; // nearby combat ships required toward the contested frontier
            int ExpansionEscortUnits = 2;        // fast assault hulls guarding each expanding T1 con
            int ExpansionRetrySeconds = 10;
            float ExpansionSurfaceIncome = 30.0f; // torpedoes first; funded surface towers later
            // Owner 2026-12-16 (Glacial Gap 12-15): SEA keeps the mexes it builds (almost all water mexes).
            // With D-387 capture on, a forward water mex past the ownership window went to the AIR seat
            // nearest to it, which has no navy to hold it. true turns capture off for this SEA seat only.
            bool KeepOwnMexes = false;
            // Owner 2026-12-16: the first N T1 construction ships all take the expansion job
            // (1 = the even three-way split), then the split resumes.
            int ExpansionFirstWorkers = 1;
            // Owner 2026-12-16: until ExpansionWorkforceSeconds, recruit one more expansion ship per
            // this many water mex spots on our half of the home water we have no mex on (0 = off),
            // up to ExpansionWorkerCap expansion ships in all.
            int ExpansionSpotsPerWorker = 0;
            int ExpansionWorkforceSeconds = 0;
            int ExpansionWorkerCap = 5;
            // Owner 2026-12-16: before the T2 shipyard stands, the home energy target uses these
            // (0 = EnergyPerMetal / TidalEnergyIncomeMinimum as before).
            float EnergyPerMetalT1 = 0.0f;
            float TidalEnergyIncomeMinimumT1 = 0.0f;
            // Owner 2026-12-16: before the T2 shipyard stands, no new tidal while the metal bank is under
            // MetalStarvedBankShare and the energy bank over EnergyFloatBankShare; converters go first instead
            // (Rock Jungle AI 10: blocking converters too deadlocked T1 metal at 21.5 with energy full).
            bool T1MetalStarvedEnergyGate = false;
            float MetalStarvedBankShare = 0.10f;
            float EnergyFloatBankShare = 0.50f;
            // Converters in flight while starved+floating: 0 = one per live T1 construction ship (every idle
            // T1 ship converts); never below ConverterParallelProjects.
            int StarvedConverterParallelProjects = 0;
            // A starved converter needs this share of its own draw in unspent energy income (ConversionGap).
            float StarvedConverterSurplusShare = 0.5f;
            // Role switch cadence (seconds)
            int MinAiSwitchTime = 20;
            int MaxAiSwitchTime = 60;

            // NukeLimit: maximum number of nukes allowed for SEA role
            /******************** SEA BASE SETTINGS ********************/
            // All settings applied to sea role at game start, logic can change throughout game
            float AllyRange = 2000.0f;

            /******************** SEA MILITARY QUOTAS ********************/
            // Scout unit cap for SEA role
            int MilitaryScoutCap = 3;
            // Attack gate (required power to trigger attack waves)
            float MilitaryAttackThreshold = 1.0f;
            // SEA waves: shorter wait and a lower bar than the global default -
            // a navy that sits is a navy that loses the water.
            float MilitaryAttackWaitSeconds = 120.0f;
            float MilitaryAttackScale = 0.7f;
            // Raid thresholds (power)
            float MilitaryRaidMinPower = 1.0f;
            float MilitaryRaidAvgPower = 5.0f;

            /******************** SEA ECONOMY SETTINGS ********************/
            // Prefer tidals over solars at sea; consider adding tidals if energy income is below this
            float TidalEnergyIncomeMinimum = 1200.0f; // tune per map; tidals vary
            // If energy is low, allow assisting the primary T1 sea worker
            float AssistPrimaryWorkerEnergyIncomeMinimum = 500.0f;

            // Early resurrection-sub policy toggle and tuning
            // When enabled, T1 shipyards may produce resurrection submarines early based on income scaling
            bool KeepFactoriesQueued = true; // D-211: recruit tasks retain shortage priority/energy control.
            bool EnableEarlyRezSub = true;
            int RezSubShipsPerUnit = 5;
            int RezSubFleetShipCap = 50;
            int RezSubMaximum = 50;
            float FleetMetalPerRezSub = 6000.0f;
            float RecoveryMetalLowFraction = 0.20f;
            float RecoveryMetalResumeFraction = 0.40f;
            float RecoverySearchRadius = 24000.0f;
            // Bounded side-aware candidate searches per recovery kind.
            int RecoveryForwardSearchAttempts = 3;
            // Wrecks within this distance of the fleet's lane progress count as alongside.
            float RecoveryPassedMargin = 384.0f;
            int RecoveryResurrectionGroupSize = 4;
            int RecoveryScanSeconds = 5;
            bool RecoveryDynamicRoleAssist = false;
            float RecoveryRepairAreaRadius = 0.0f;
            bool CommanderEnergyStore = false;
            float CommanderEnergyIncome = 500.0f;
            float RecoveryRepairCombatClearance = 600.0f;
            // Owner 2026-12-12: rez subs always resurrect or reclaim.
            // Reclaim any feature when no resurrection is open (was: only at low metal).
            bool RecoveryReclaimAlways = true;
            // Then a rez-only area reclaim circle of this radius (0 = off).
            float RecoverySweepArea = 96.0f;
            float RecoverySweepMinMetal = 1.0f;
            // Enemy sub/anti-sub contacts a rez sub avoids: seen within this many
            // seconds (the fleet's 90 s memory kept dead ships on their wrecks).
            int RecoveryContactSeconds = 15;
            // true restores the fleet-sector gate on rez sub targets.
            bool RecoveryOwnedSectorOnly = false;
            // One [SEA][RecoveryCensus] line per this many seconds (0 = off).
            int RecoveryCensusSeconds = 60;
            // Target = 1 + min(income / MetalIncomePerRezSub, fleet / FleetMetalPerRezSub), rounded down.
            float MetalIncomePerRezSub = 60.0f;

            // Consider energy storage "low" when current < storage * percent (SEA scope)
            float EnergyStorageLowPercent = 0.90f;

            // Minimum incomes for building advanced (T2) energy converter at sea
            float MinimumMetalIncomeForAdvConverter = 18.0f;
            float MinimumEnergyIncomeForAdvConverter = 1200.0f;

            // T1 Energy converter policy (SEA-specific thresholds)
            // Build converters while metal income is below this threshold
            float BuildT1ConvertersUntilMetalIncome = 40.0f;
            // Require at least this much energy income
            float BuildT1ConvertersMinimumEnergyIncome = 250.0f;
            // Require current energy to be at least this fraction of storage (e.g., 0.90 = 90%)
            float BuildT1ConvertersMinimumEnergyCurrentPercent = 0.90f;

            // Fusion Reactor thresholds (SEA scope)
            float MinimumMetalIncomeForFUS = 30.0f; 
            float MinimumEnergyIncomeForFUS = 1200.0f;
            float MaxEnergyIncomeForFUS = 999999.0f;

            /******************** SEA BUILDER GUARD CAPS ********************/
            // Max number of workers assigned as guards to a single leader (primary or secondary) for SEA
            // Defaults mirror global caps; tune down to limit construction ships guarding.
            int BuilderMaxGuardsPerLeader = 2;
            // Max number of workers assigned as guards to a tactical SEA constructor
            int BuilderMaxGuardsPerTacticalLeader = 0;

            /******************** SEA NANO POLICY ********************/
            float NanoEnergyPerUnit = 200.0f; // energy per nano
            float NanoMetalPerUnit = 20.0f;   // metal per nano
            int NanoMaxCount = 200;            // cap
            // Reserves-based nano condition threshold
            float NanoBuildWhenOverMetal = 1000.0f;

            /******************** SEA T2 SHIPYARD THRESHOLDS ********************/
            // Economy thresholds and caps for building an Advanced Shipyard (T2)
            // Require primary T1 shipyard to exist before attempting T2
            float MinimumMetalIncomeForT2Shipyard = 40.0f;
            float MinimumEnergyIncomeForT2Shipyard = 800.0f;
            float RequiredMetalCurrentForT2Shipyard = 800.0f;
            int MaxT2Shipyards = 1;

            /******************** SEA FACTORY OUTPUT TARGETS ********************/
            // MinT2DestroyerCount / T2DestroyerBatchSize removed 2026-12-13:
            // the cruiser count is the fleet plan's (doc/sea-production.md).
            int T2ConstructionShips = 2;
            int T1ConstructionShips = 3;
            bool ReclaimTidalsForT2 = false;
            bool ReclaimT1ConvertersForT2 = false;
            float TidalReclaimEnergyMargin = 1.15f;
            float TidalReclaimRadius = 2400.0f;
            int TidalReclaimConcurrent = 2;

            /******************** COMMANDER FACTORY ASSIST (SEA) ********************/
            // Duration (in seconds) from game start during which the SEA commander
            // will prioritize guarding the primary T1 shipyard instead of falling
            // back to default builder behavior.
            int CommanderFactoryAssistDeadlineSeconds = 3 * 60; // default: first 2 minutes

            // Duration (in seconds) for each guard assignment when assisting the
            // primary T1 shipyard. Tasks may be renewed while within the
            // assist deadline window.
            int CommanderFactoryAssistGuardTimeoutSeconds = 10; // default: 10-second guard tasks

            /******************** SEA DYNAMIC QUOTA SETTINGS ********************/
            // Enemy surface cost multiplier used to determine when SEA is underpowered.
            float DynamicQuotaEnemyCostThresholdMultiplier = 1.0f;

            // Underpowered quotas: used when SEA is behind in army power vs enemy surface cost.
            float UnderpoweredAttackQuota = 100.0f;
            float UnderpoweredRaidMinQuota = 100.0f;
            float UnderpoweredRaidAvgQuota = 200.0f;

            // Delay (in seconds) before SEA starts applying dynamic quota adjustments.
            int DynamicQuotaDelaySeconds = 6 * 60;
        
        }
}
}
