// AIR defaults. Namespaces and mutable values are API-compatible.
// Profile hooks/JSON loaders may override these; do not reapply defaults at runtime.
// Role entry: ../../roles/air/air.as
namespace Global {
namespace RoleSettings {
namespace Air {
            // AIR owns these settings and all air.* reservations. TECH never reads them.
            bool ExperimentalBuild = true;
            float ReclaimEnergyMargin = 1.15f; // remaining income must cover current pull
            float ReclaimEnergyRadius = 2500.0f;
            int ReclaimEnergyConcurrent = 2; // bounded incremental cleanup, not fleet-wide retirement
            bool FundFirstLab = false; // balanced opt-in; later factories retain Transition
            float EcoSlotRetrySeconds = 0.0f; // owner 2026-10-19: one reactor order per eco slot per this many s (0 = off; balanced 2)
            bool FirstLabBankAssist = false; // helpers join the funded first lab once the bank covers what it still needs
            float FirstLabFundingSeconds = 180.0f;
            float FirstLabIncomeShare = 0.75f; // leave income and a bank for immediate defence
            bool ContinuousFactoryProduction = true; // refill on completion; funded T2 labs bypass discretionary growth holds
            int MaxProductionBays = 0; // zero: no AIR policy cap; terrain/income/support still gate
            bool CenteredT2FactorySupport = true; // D-381: split support banks inside the existing reserved bay
            int PlannedT2Bays = 6;
            int PlannedT1Bays = 1;
            int PlannedEcoModules = 4; // one AFUS and eight converter pins each; reservation, not a build order
            // D-292: ordinary fusion is its own module kind (reactor + support bank), planned
            // only once the fusion era starts. Reservation, not a build order.
            int PlannedFusionModules = 2;
// Owner 2026-11-24 (AIR scales like TECH): EcoBlocks replaces the module kinds above.
// A block is a reserved home zone with a construction-turret block in its middle
// (EcoBlockTurretColumns wide, EcoBlockTurretRows deep); fusions, advanced fusions and
// advanced converters are packed flush against those turrets (native PackNearGroup, as
// TECH packs around its turret rows). A new block is reserved when the last one is full.
bool EcoBlocks = true;
int EcoBlockTurretColumns = 4;
int EcoBlockTurretRows = 2;
float EcoBlockHaloElmos = 240.0f;   // packing ground around the turret block, inside a turret's reach
float EcoBlockMinGround = 0.6f;     // flat x buildable share of the block's zone
int EcoBlockMax = 6;
int EcoBlockTurretsInFlight = 2;    // turret orders at once per busy block
// Owner 2026-11-24: where the T1 wind field goes. 0 block beside it; 1 reclaim the site
// first, then the block there; 2 block beside, then a second block re-reserved on the
// cleared site; 3 block over the field at once, turrets added as the winds are reclaimed.
int EcoBlockWindMode = 3;     // A/B 11-24: mode 3 led on Glitters/Hera/Starwatcher; mode 1 trailed
// Owner 2026-11-24: past the first completed reactor AIR reclaims all its winds, solars,
// advanced solars AND T1 converters (under the energy margin) to free space for the blocks.
bool ReclaimT1ConvertersAfterFusion = true;
int EcoBlockSiteWaitSeconds = 600;  // modes 1-3: reserve anyway (or give up) this long after the first reactor
int EcoBlockSiteLeftover = 2;       // modes 1-2: the site counts as clear with this many T1 energy structures left
int EcoBlockSiteReclaimConcurrent = 4; // reclaim jobs at once while a site is clearing
float EcoBlockConverterDrawShare = 1.0f; // advanced converters' total draw stays under this share of energy income
int EcoBlockFirstSeconds = 90;     // the first block's ground is reserved this early (no T1 sprawl over it)
// Owner 2026-11-30 (half pad): AIR's first eco block is a half-length copy of TECH's
// economy spine (native PlanEconomySpine: a support column, reactor bays on one half of
// each wing, advanced converter bays on the other), reserved in the opening, before the
// winds spread, and never over an ally's ground (TECH's pad is an ally reservation).
// Its first EcoPadFusions reactor bays become the fusions, EcoPadEarlyNanos turrets go
// up with them, the T1 energy is reclaimed by every T1 constructor while the fusions
// rise, then one advanced fusion after another fills the reactor bays, with advanced
// converters matched to the reactors' energy. false = the EcoBlocks flow above alone.
bool EcoPadSpine = true;
int EcoPadSpineRows = 12;            // TECH LayoutSpineMaximumRows 24, halved
int EcoPadSpineReactors = 12;        // reactor bays kept (EcoPadFusions become fusions); TECH 21
int EcoPadSpineServiceDepth = 7;     // TECH 14, halved (native minimum 6)
int EcoPadSpineCandidates = 96;      // per origin; startup only
float EcoPadSpineSearchRadius = 384.0f;
float EcoPadSpineNeighbourClearance = 256.0f; // the pad never touches an ally's start
float EcoPadSpineTechRadius = 1024.0f;  // TECH starts as expansion preferences (TECH does the same for AIR)
int EcoPadSpineFirstSeconds = 8;     // after TECH's own spine (planned at setup)
int EcoPadSpineGiveUpSeconds = 150;  // then the ordinary first block
int EcoPadFusions = 4;               // ordinary fusions on the pad before the advanced fusions (12-03 A/B v8: 4 > 2)
int EcoPadEarlyNanos = 16; // 12-03 A/B v12: 16 + 4 per AFUS beat 8 + 2 on all 3 maps            // pad turrets raised with the first reactors
int EcoPadNanosPerAfus = 4;          // and this many more per completed advanced fusion
int EcoPadNanosInFlight = 4;
float EcoPadReclaimAtFusionProgress = 0.5f; // T1 energy reclaim starts while the first fusion is this far built
int EcoPadReclaimConcurrent = 16;
float EcoPadReclaimEnergyShare = 0.25f;   // T1 energy output retired up to this share of the reactors' energy    // reclaim jobs at once (every T1 constructor; the energy margin still holds)
float EcoPadConverterEnergyShare = 0.8f; // advanced converters' draw up to this share of the reactors' energy
float EcoPadReactorFundSeconds = 240.0f; // next pad reactor once bank + this many seconds of income covers it (Glitters v1: 120 s left 2.4 min gaps between AFUS)
float EcoPadReactorIncomeShare = 0.85f;
// Owner 2026-12-16 (Rock Jungle live, AI 8): the third pad fusion's bay could not be served
// (native "out of the builder's reach"), and its unstarted order sat with no builder for its
// 180 s timeout, then went back to the same bay, for about 11 minutes. While it stood,
// ReactorPending held every reactor, the pad crew and the shared chooser.
// An unframed reactor order with no builder this long is cancelled, with a builder three
// times this long (0 = never).
int EcoPadOrphanReactorSeconds = 30;
// A pad bay whose reactor order dies unstarted this many times in a row is skipped for
// EcoPadBaySkipSeconds; the pad takes its next bay or its spare ground meanwhile.
int EcoPadBayFailLimit = 1;   // headless 12-16: a failing bay failed again on the next order
int EcoPadBaySkipSeconds = 300;
// T1 energy reclaim while the energy bank floats: converters' draw is surplus use and is
// left out of the pull the remaining income must cover (Rock Jungle 12-16: income 3,780,
// pull 3,710 with converters on a full bank; no T1 energy reclaimed after minute 21).
bool ReclaimIgnoresConverterDraw = true;
// Owner 2026-12-16: another advanced fusion beside the one under way once the pad's fusion
// step is done, when the metal bank holds this share of its cost and the 10 s minimum metal
// income earns that share within EcoPadParallelAfusSeconds (0 share = off).
float EcoPadParallelAfusBankShare = 0.5f;
float EcoPadParallelAfusSeconds = 120.0f;
// Owner 2026-12-02 (Glitters P10): the pad took the first origin the native plan accepted,
// a strip under high cliffs (3436,9563) while open ground lay at 2908,9108. The site search
// now scores a grid of origins over the home disc (flat x buildable x relief x distance)
// and plans the spine at the best ones first; a plan that keeps too few bays is released.
// Owner 2026-12-04 (pad v13, CTerrainManager::PlanAirEcoPad): a tight 4 x 6..12 turret block with twelve AFUS
// bays flush against it and advanced converters on the edges left; a pad stands when 80% of its turret sites fit
// (blocked sites are dropped one by one, never the whole pad). Sites under our own or allied transitory
// structures (no mex, fusion or AFUS; at most EcoPadV13ClearCost metal) count as clearable. The pad is committed
// at once (FRONT, TECH and the spam labs keep off it); AFUS and converter bays are held EcoPadV13*Lead ahead
// of construction, the rest of the pad takes AIR's transitory wind, solar and T1 converters, which reclaim
// clears first and the pad re-takes bay by bay.
bool EcoPadV13 = false;
int EcoPadV13MinRows = 6;
int EcoPadV13MaxRows = 12;
int EcoPadV13Reactors = 12;
int EcoPadV13Converters = 32;
int EcoPadV13Candidates = 240;          // blueprints per native search (anchors x rows x 4 orientations)
float EcoPadV13SearchRadius = 512.0f;   // the native anchor grid round each scored origin
float EcoPadV13ClearCost = 400.0f;      // metal: structures up to this cost on a site may be reclaimed
int EcoPadV13ReactorLead = 2;           // free AFUS bays held ahead of construction
int EcoPadV13ConverterLead = 4;
int EcoPadV13RestoreBudget = 8;         // engine probes per restore (every 5 s)
float EcoPadV13TransitRadius = 900.0f;  // a builder places transitory eco on pad sites this close
int EcoPadV13TransitSlots = 48;         // transitory structures on the pad at most
int EcoPadV13Tries = 3;                 // scored origins tried per PlanPad call
bool EcoPadSiteSearch = true;
float EcoPadSiteRadius = 1400.0f;        // origins out to this far from the start
float EcoPadSiteStep = 160.0f;           // origin grid step
float EcoPadSiteMaxSlope = 0.08f;       // FlatFraction's slope (1 - cos) for the flat share
float EcoPadSiteHalfAcross = 224.0f;     // the scored rectangle (a 12-row half pad, wings included)
float EcoPadSiteHalfAlong = 288.0f;
float EcoPadSiteReliefFree = 40.0f;      // height range (max - min) over the rectangle with no penalty
float EcoPadSiteReliefSpan = 160.0f;     // ... falling to the floor this much higher
float EcoPadSiteDistanceWeight = 0.25f;  // score lost at EcoPadSiteRadius from the start
float EcoPadSiteForwardWeight = 0.15f;   // extra loss for ground toward the enemy
float EcoPadSiteSearchRadius = 192.0f;   // the native plan's own search around a scored origin
int EcoPadSiteTries = 6;                 // native plans per PlanPad call
int EcoPadSiteMinTurrets = 16;           // a plan with fewer bays is released and the next origin tried
int EcoPadSiteMinReactors = 4;
int EcoPadSiteMinConverters = 8;
// Owner 2026-12-02: the first pad fusion comes as soon as a T2 constructor exists, ahead of
// the mex upgrades, without waiting for every mex to be upgraded or the 20-minute target.
bool EcoPadFirstFusionEarly = true;
// Owner 2026-12-02: no advanced solars while the first fusion is under construction; those
// builders assist the fusion instead (rule fusion.first.assist).
bool FirstFusionHoldsAdvSolar = true;
bool EcoPadSaveUntilAfus = false;            // keep that share until the first advanced fusion stands
float EcoPadFirstFusionProductionShare = 0.3f; // aircraft income share from the first T2 plant until the first pad fusion stands
bool MexUpgradersHelpAllies = false;
// Owner 2026-12-03: one extra T2 air constructor reserved for the eco pad (fusions, AFUS,
// emergency converters), built once the pad and an advanced air plant stand.
bool EcoPadCrew = true;
int EcoPadCrewRecruits = 3;  // factory orders for it per game (a lost one is replaced)           // AIR's early T2 mex upgraders leave allied mexes to their owners
float EcoPadFirstFusionFundSeconds = 150.0f;
float EcoPadFirstFusionIncomeShare = 0.7f;
// Owner 2026-11-24: two ordinary fusions stand before the first advanced fusion
// (the energy-income gate below still opens it earlier when reached); 0 = income gate only.
int FusionsBeforeAfus = 2;
            int FusionSupportSlots = 6;
            int FusionModuleFallbackSeconds = 45; // continuous module failure before the logged ring-search fallback
            float EcoFactorySeparation = 384.0f; // districts may abut; native envelopes still exclude overlap
            float EcoReactorSpacing = 512.0f;
            float EcoConverterClearance = 128.0f;
            float OverflowGrowthSeconds = 180.0f;
            int ConverterParallel = 3;
            float ConverterDraw = 70.0f;
            float ConverterEnergyReserve = 150.0f;
            bool FloatingSupportFirst = true; // D-378: funded standing-plant support before discretionary expansion
            int T2NanoSoftLimit = 20;
            // Owner 2026-12-07: a T2 air plant first gets T2HalfSupportFraction of its turret bank; the rest
            // waits until the 10-second minimum metal income is T2HalfSupportMetalAbove over the income it had
            // when its frame went down (per plant, latched once reached). 0: off (the full bank at once).
            float T2HalfSupportFraction = 0.5f;
            float T2HalfSupportMetalAbove = 30.0f;
            int T2ExpansionSupport = 20; // completed turrets per existing T2 air lab; banked metal cannot bypass
            int T1NanoLimit = 5;
            int OpeningNanoCount = 2; // completed support near the first T1 plant before the opening raid, and before the first T2 plant (D-365)
            // D-365 (owner): the first advanced plant waits while the energy bank sits at
            // this fraction of storage with income over pull and a converter can still be
            // placed (transition.convert spends it first); converters keep coming one over
            // the plan while the energy floats, bounded by income / ConverterDraw.
            float FloatingEnergyFraction = 0.85f;
            // D-365 (owner, second report): this many of the first advanced plant's own
            // bay turrets stand (or are framed) before the plant itself is ordered, so
            // the turrets build the frame. The bay is reserved first; only the plant's
            // slot waits. 0 removes the rule.
            int FirstPlantBayTurrets = 2;
            // D-366 (owner): AIR scales its energy like SUPPORT (D-359): ordinary fusions,
            // converters alongside, until the 10-second minimum energy income reaches
            // this; the advanced fusion only after that. Also the growth milestone
            // (`air.massBombers`) when it is reached before two advanced fusions stand.
            // 0 removes the gate.
            float AdvancedFusionEnergyIncome = 4000.0f;
            bool T1OpeningRaidEnabled = true;
            int T1OpeningBomberMin = 1;
            int T1OpeningBomberMax = 10;
            int MaxT1EconomyBuilders = 40;
            int MaxT2EconomyBuilders = 24;
            float HomeMexRadius = 1400.0f;
            // D-352: race-won spots (summits, islands) the team owns through the theatre rules.
            float TheatreMexMetal = 6.0f;      // metal income before a con air leaves the home area for one (AIR sits near 7 for the first ten minutes of an 8v8)
            float TheatreMexRadius = 5000.0f;  // from the start
            float TheatreMexThreat = 0.5f;     // skip a spot whose enemy clock has passed while air threat there exceeds this
            // D-465: AIR owns geothermal vents no allied ground start reaches
            // (plateaus, islands): a con air builds one within TheatreGeoRadius
            // of the start once metal income reaches TheatreGeoMetal. A search
            // that finds none is retried after TheatreGeoRetrySeconds.
            float TheatreGeoMetal = 10.0f;
            float TheatreGeoRadius = 5000.0f;
            float TheatreGeoRetrySeconds = 10.0f;
            float HomeEconomyRadius = 2400.0f;
            float HomeDefenceRadius = 1500.0f;
            // owner 2026-11-30: light T1 AA turrets (armrl/corrl/legrl) once the T1 air plant
            // stands and OpeningAAWinds winds or OpeningAASolars solars are finished (0 = off)
            int OpeningAATurrets = 2;
            int OpeningAAWinds = 6;
            int OpeningAASolars = 3;
            float AntiNukeCoreRadius = 800.0f;
            // First antinuke on its reserved pad: from nine minutes at a natural
            // T2 opening's income, so one interceptor is stocked before twelve.
            float AntiNukeMetalIncome = 35.0f;
            float AntiNukeEnergyIncome = 700.0f;
            int AntiNukeAfterSeconds = 9 * 60;
            int EnergyParallel = 6;
            float AdvancedSolarMinimumBankEnergy = 500.0f; // Keep solar growth reachable on low-wind maps.
            float SmallProjectSeconds = 12.0f;
            float ReactorProjectSeconds = 120.0f;
            int ConstructorsPerFighter = 2;
            int CombatOrdersPerEconomyConstructor = 2; // after opening screen, even during sustained incursions
            bool StrikeCleanupMobile = false; // preserve T1 exclusion unless explicitly enabled
            int InterceptUpdateSeconds = 2;
            float InterceptCostRatio = 1.5f;
            // Owner 2026-12-04 (commander drops by heavy transport): suspicious radar
            // dots. A dot that flies (altitude, or over water/cliffs) at a constant
            // speed matching one of these transports is intercepted like an armed air
            // contact while it is in friendly territory or within SuspectGuardRadius of
            // an allied start and not flying away from it. Fighters sent: metal
            // budget = the transport's health x SuspectBudgetPerHealth.
            bool SuspectAirEnabled = true;
            array<string> SuspectAirDefs = {"armhvytrans", "corhvytrans", "legatrans", "armdfly", "corseah", "legstronghold"};
            float SuspectMinAltitude = 45.0f;      // engine radar error is at most +-19 in height
            float SuspectSpeedTolerance = 0.05f;   // radar dots carry the exact velocity
            float SuspectSteadyTolerance = 0.08f;  // max-min speed over the last 6 s
            int SuspectMinSamples = 4;             // seconds of track before a verdict
            float SuspectGuardRadius = 3500.0f;
            float SuspectBudgetPerHealth = 0.5f;   // 800 HP Hephaestus -> 400 metal of fighters
            // Owner 2026-12-04: two T1 scout planes patrol the side edges enemy transports use
            // (AirEdgeWatch), each from EdgeWatchFrom to EdgeWatchTo of the way from the enemy
            // starts to ours, EdgeWatchInset in from the border; ordered right after the opening scout.
            bool EdgeWatchEnabled = true;
            float EdgeWatchInset = 500.0f;
            float EdgeWatchFrom = 0.5f;
            float EdgeWatchTo = 0.9f;
            int EdgeWatchRestockSeconds = 60;
            int EdgeWatchRestocks = 3;
            float EdgeWatchShadowRange = 3000.0f;   // a suspect transport this near: shadow it
            int EdgeWatchShadowSeconds = 20;        // keep following its track this long after the last sighting
            // Drop intercept squad (owner 2026-12-09, AirDropIntercept): DropInterceptFighters T1 fighters ordered
            // after the edge watch scouts, kept apart from the screen at our starts' centroid, sent together to a point
            // ahead of any suspect transport heading our way (lead point + DropInterceptAheadSeconds of its track),
            // predicted DropInterceptTrackSeconds past its last sighting. Glacial Gap 12-10: 3-5 escort Valiants.
            bool DropInterceptEnabled = true;
            // fixture 12-09 (Glacial Gap route, cheat-given Hephaestus + escort Valiants): 3 escorts: none -> drop
            // landed 4:24; 6/launch 4 killed it 3:59; 8/6 at 3:43. 5 escorts: 8/6 at 4:12 (13 s short of the
            // drop); 10/8 at 4:01 (24 s short), 3 lost, all 5 escorts down.
            int DropInterceptFighters = 10;
            int DropInterceptLaunchMin = 8;         // planes ready before it flies (the escorts win piecemeal fights)
            // ...unless the track reaches an allied start within DropInterceptUrgentSeconds: then it flies with
            // DropInterceptUrgentMin or more (fixture 12-10: a late AIR plant had 5 of 8 ready 25 s before the drop;
            // 40 s launched 6-7 when 8 were 10 s away and lost to 5 escorts, d5 12-10)
            int DropInterceptUrgentSeconds = 25;
            int DropInterceptUrgentMin = 3;
            int DropInterceptRestocks = 8;          // replacements after the first fill
            int DropInterceptTrackSeconds = 45;
            float DropInterceptAheadSeconds = 4.0f;
            float DropInterceptEngageRange = 2500.0f;   // 1500 left the squad on lead routes at 1,500 while the escorts picked it off (d5 12-10)
            int DropInterceptUpdateSeconds = 2;
            // Drop alert (owner 2026-12-19, Stronghold: an Osprey armhvytrans left at 2:20 and set the human
            // commander down at mid-map at 2:57; our first Valiant was finished at 2:47, the transport was first
            // seen at 2:51 by an edge scout, and the squad held with 1 of 8). Three changes:
            //  1. DropInterceptEarlyFighters of the squad are built right after the opening scout, ahead of the
            //     first constructors (per side: Legion's Noctua does 36 a shot against 125).
            //  2. The alert: before DropAlertUntilSeconds a scouted enemy T1 aircraft plant, or a heavy transport
            //     seen anywhere (in flight, or standing = an unarmed aircraft that costs what a heavy transport
            //     costs), raises it. Under the alert the plant builds the squad ahead of everything else up to
            //     DropAlertFightersFirst, the squad grows to DropAlertFighters, and it waits at a forward post:
            //     DropAlertPostFraction of the way from the allied start nearest the sighting to the sighting.
            //  3. A seen heavy transport is tracked wherever it is (standing at its plant too: the squad flies to
            //     its last seen place), and under the alert the squad flies with DropAlertLaunchMin planes plus
            //     DropAlertPerEscort for each armed aircraft seen within DropAlertEscortRadius of the transport.
            bool DropAlertEnabled = true;
            int DropAlertUntilSeconds = 420;
            dictionary DropInterceptEarlyFighters = {{"armada", 2}, {"cortex", 2}, {"legion", 4}};
            // Stronghold scripted drop 12-19: with the first fighter after the first constructor Cortex shot the transport
            // down 400 elmos short (first Valiant 2:25) and Armada missed it by 5 s (plant 14 s later, first Falcon 2:47).
            // So this many of the early fighters come right after the opening scout, before the first constructor.
            dictionary DropInterceptFightersBeforeConstructor = {{"armada", 1}, {"cortex", 1}, {"legion", 2}};
            dictionary DropAlertFightersFirst = {{"armada", 4}, {"cortex", 4}, {"legion", 8}};
            dictionary DropAlertFighters = {{"armada", 10}, {"cortex", 10}, {"legion", 16}};
            int DropAlertLaunchMin = 1;
            int DropAlertPerEscort = 2;             // 12-09 fixture: 3 escorts needed 6, 5 escorts 8-10
            float DropAlertEscortRadius = 900.0f;
            // quejour's drops 12-06..12-19 landed 0 to 0.36 of the way from our nearest start to his plant
            float DropAlertPostFraction = 0.3f;
            float DropAlertPostHalfWidth = 600.0f;  // the forward post is a patrol line this far to each side
            // Whole-game check 12-20 (full arenas of the Hades Ponds and Stronghold games, human armies replayed):
            // the forward post sat in the human push on Hades Ponds (13 Falcons lost 4:46-5:30 with no transport
            // ever seen) and single Valiants trickled into a dropped commander's fort on Stronghold (9 lost by
            // 4:07); the AIR barb's energy income at 8:00 was about half of live's. So the forward post is used
            // only while nothing that shoots aircraft is seen or remembered within DropAlertPostClearRadius of
            // it (0 = no check), and DropAlertLossBudget planes lost under the alert end it for the game
            // (0 = no budget): the squad is then back on its own rules at our starts' centroid.
            float DropAlertPostClearRadius = 1600.0f;
            dictionary DropAlertLossBudget = {{"armada", 4}, {"cortex", 4}, {"legion", 6}};
            array<string> DropAlertPlantDefs = {"armap", "corap", "legap"};
            array<string> DropAlertTransportDefs = {"armhvytrans", "corhvytrans", "legatrans"};
            // Edge infiltration scouts (owner 2026-12-05, AirEdgeInfiltrate): this many extra T1 scouts,
            // built while TECH's first silo is built, sent at its half-stockpile call, half along each
            // side edge (EdgeInfiltrateInset from the border, the pair's second EdgeInfiltratePairStep
            // further in) to the enemy's back corner, along the back edge to its middle, then a patrol
            // of the enemy starts for EdgeInfiltratePatrolSeconds. A start counts as seen within
            // EdgeInfiltrateSpawnSeen of a plane.
            bool EdgeInfiltrateEnabled = true;
            int EdgeInfiltrateCount = 4;
            float EdgeInfiltrateInset = 160.0f;
            float EdgeInfiltratePairStep = 240.0f;
            int EdgeInfiltratePatrolSeconds = 240;
            float EdgeInfiltrateSpawnSeen = 700.0f;
            float WorkforceHorizonSeconds = 60.0f;
            float WorkforceReserveMetal = 100.0f;
            float WorkforceReserveEnergy = 200.0f;
            float WorkforceHighFill = 0.9f;
            float WorkforceLowFill = 0.65f;
            float WorkforceRefillLow = 0.8f;
            float WorkforceRiseMetal = 30.0f;
            int WorkforcePressureSeconds = 15;
            int WorkforceSafetyConstructors = 128; // pressure can exceed the ordinary tier ceilings
            int WorkforceSupportBatchMax = 8; // safety bound, actual batch is capacity/funding limited
            float WorkforceSupportSeconds = 30.0f;
            float WorkforceMinJobSeconds = 6.0f;
            float WorkforceStallSeconds = 10.0f;
            int EcoSupportSlots = 12;
            float WindClusterGap = 144.0f;
            int EconomySearchRings = 24;
            int CompactCampusAfterSeconds = 180; // rough land: rotate/narrow/split failed six-lab plans
            int FirstFusionTargetSeconds = 20 * 60;
            int FirstFusionLeadSeconds = 12 * 60;
            int PreFusionMexLimit = 6;
            // Bank funding (balanced opt-in): with this much banked metal (often allied overflow),
            // AIR funds energy, T1 constructors and T2 lab turrets even while its own mex income is low.
            bool BankFunding = false;
            float BankRichMetal = 1500.0f;
            int BankRichT1Builders = 8;
            // With BankFunding: when no free spot is left within HomeMexRadius and AIR owns fewer
            // than HomeMexMinimum mexes, it expands out to FarMexRadius (one claim at a time).
            int HomeMexMinimum = 6;
            float FarMexRadius = 2800.0f;
            // Thin home on a calm map (owner 2026-11-13, Moonshine Run: 3 home spots, wind 0):
            // average wind under GoodWindMinimumEnergy and at most ThinHomeMaxSpots metal spots
            // within HomeMexRadius. AIR there lives on converted energy, so on such a map only:
            // reactor support turrets go up with the reactor, floating energy is converted
            // faster and ahead of aircraft, and low-tier energy is reclaimed faster.
            bool ThinHomeEnabled = true;
            int ThinHomeMaxSpots = 3;
            int ThinHomeConverterParallel = 6;          // ConverterParallel while energy floats
            float ThinHomeFloatProductionShare = 0.45f; // ProductionIncomeShare while energy floats
            int ThinHomeReclaimConcurrent = 4;          // ReclaimEnergyConcurrent
            float ThinHomeReclaimMargin = 1.0f;         // ReclaimEnergyMargin (aircraft keep pull near income)
            // Owner 2026-11-13: past the first fusion, T1 converters are reclaimed and never
            // rebuilt; advanced converters take their land (field placement near the start
            // first, eco modules after). Reclaim one only while the energy bank holds this share.
            float ThinHomeConverterReclaimBank = 0.5f;
            // Owner 2026-11-13 (All That Glitters): the T1 converter retirement above runs on
            // every map once the first fusion stands, not only on a thin home.
            bool RetireT1ConvertersAfterFusion = true;
            int OverflowConverterParallel = 2; // advanced converters in flight while energy overflows past the first fusion
            float FusionAccessMinMetal = 12.0f;
            float FusionAccessMinEnergy = 450.0f;
            float WarmFactoryGapSeconds = 0.5f; // prior until measured; not cold opening time
            float ProductionIncomeShare = 0.65f;
            // D-368 (owner): production funds growth. A plant's discretionary orders (those
            // beyond the fighter floor, interception and base response) wait while the metal
            // bank is under GrowthReserveMetal and the team's pull already exceeds
            // ProductionIncomeShare of the income. Before the first advanced plant the
            // reserve is that plant's cost (banked as a player banks it, from
            // ProductionReserveSeconds with the screen up; played: the T1 plant emptied
            // the bank between minutes 4 and 8 at twice the income) and the share is
            // TransitionProductionShare. Played before: the bank sat at 150 of 15,100 for
            // twenty minutes with one plant, fusions chosen and never affordable.
            float GrowthReserveMetal = 1500.0f;
            float LateGrowthReserveMetal = 500.0f; // owner 2026-12-02: base reserve at LateBomberMetal income and above
            int PlantHoldSeconds = 1;              // owner 2026-12-02: discretionary plant holds (was 3 s)
            // owner 2026-12-16: a growth-reserve hold that has not raised the bank this much in this
            // many seconds releases the T2 plant for one order (AirProduction::ReserveStalled)
            int ReserveStallSeconds = 20;
            float ReserveStallRise = 100.0f;
            float TransitionProductionShare = 0.2f;
            int ProductionReserveSeconds = 4 * 60;
            // D-368: advanced plants follow the income, as SUPPORT's T2 bot labs do (D-361):
            // a second at T2PlantSecondMetalIncome of 10-second minimum metal income, another
            // per T2PlantMetalIncomeStep, up to MaxT2AirPlants; a full metal bank holding a
            // plant's whole cost admits one more (played: a full 3,000 bank is not one).
            // Each next plant needs T2PlantExpansionTurrets finished turrets at every
            // standing plant, completing its twenty-turret bank before expansion,
            // and PlantBankFraction of its cost banked. INV-243 reports a bank
            // full PlantOverflowSeconds with fewer plants than the income wants.
            float T2PlantSecondMetalIncome = 70.0f; // owner 2026-11-30: 50 -> 70 to help AIR eco before the 2nd plant
            float T2PlantMetalIncomeStep = 40.0f;
            int MaxT2AirPlants = 8;
            int T2PlantExpansionTurrets = 20;
            float PlantBankFraction = 0.5f;
            int PlantOverflowSeconds = 120;
            // D-368: a plant order that dies without a frame (the engine refused the pinned
            // site; played: 1,388 orders in six minutes on one bay, every eight frames) is
            // not repeated within PlantOrderRetrySeconds, and after PlantOrderRetries deaths
            // its bay is skipped for PlantBayBlockedSeconds so another bay is planned.
            int PlantOrderRetrySeconds = 20;
            int PlantOrderRetries = 3;
            int PlantBayBlockedSeconds = 300;
            float TransitionMinMetal = 50.0f;
            float T1BomberMetalStep = 8.0f;
            int T1BomberCap = 12;
            float T1SupportMetalStep = 4.0f;
            int T1SupportCap = 16;
            float TransitionMinEnergy = 1200.0f;
            int TransitionEarliestSeconds = 8 * 60;
            // Owner 2026-12-06 (Forge: the first T2 air plant at 16:40 on +11 metal, the bank capped under the
            // plant's cost): the first advanced plant is admitted once min(FirstLabBankFraction x its metal
            // cost, FirstLabBankStorageFraction x metal storage) is banked, with these incomes, from this time
            // (AirEconomy::FirstLabBanked). 0 fraction: off (the full-cost bank rule only).
            float FirstLabBankFraction = 0.5f;
            float FirstLabBankStorageFraction = 0.8f;
            float FirstLabBankMinMetal = 8.0f;
            float FirstLabBankMinEnergy = 200.0f;
            int FirstLabBankEarliestSeconds = 5 * 60;
            // D-368: the first-lab saving hold (transition.save) ends while the metal bank
            // is floating and holds the funded lab's remaining cost plus this fraction of
            // storage besides: what the hold protects is banked and the rest overflows.
            // Played before the change: 7,300 of 7,300 metal for three minutes at +99
            // while the builders reclaimed winds and waited, the lab five minutes in frame.
            float TransitionBankFreeFraction = 0.25f;
            // INV-239: a metal bank full this long before the first advanced plant stands.
            int TransitionOverflowSeconds = 120;
            int HomeFighterFloor = 6;
            int HomeFighterCeiling = 60;
            int OpeningAirConstructors = 4;   // owner 2026-12-06: was 3 (more air constructors)
            // Owner 2026-12-06 (Forge: no air constructor until 2:15, then 3 for four minutes): the first
            // EarlyAirConstructors right after the opening scout, before the edge scouts; the first-lab crew
            // (FirstLabMinT1Constructors) ahead of the rest of the opening screen once this many fighters are ordered
            int EarlyAirConstructors = 2;
            int FirstLabCrewAfterFighters = 3;
            // Owner 2026-10-27 (Moonshine Run: the first T2 air plant started with 4 T1 air constructors
            // and took 200 s): the first T2 air plant waits for this many completed T1 air constructors,
            // and the T1 air plant keeps building them up to this count until it stands (0 = off).
            int FirstLabMinT1Constructors = 6;
            // ... then this many construction turrets are built (complete) on the plant's own bay
            // support pins before the plant is ordered, so they help finish it (0 = off).
            // Merge 2026-11-01: 0, Cent's FirstPlantBayTurrets (D-365/D-368, every advanced plant's
            // bay turrets first) does this now; 2 restores ours for the first plant.
            int FirstLabPreNanos = 0;
            float CommanderEconomyRadius = 900.0f;
            float HomeAirValueRatio = 1.2f;
            int BomberOrdersClear = 6; // discretionary orders per ten, not resource percentages
            int BomberOrdersParity = 3;
            int StrikeFirstSize = 8; // legacy compatibility; experimental opening uses the range below
            int FirstBomberWaveMin = 10;
            int FirstBomberWaveMax = 20;
            float TechEconomyMinMetal = 50.0f;
            int MassBomberAfusCount = 2; // economic growth goal, not a production gate
            float BomberSustainableMetal = 30.0f;
            float StrikeEscortLead = 480.0f;
            float StrikeBacklineRiskLimit = 500.0f;
            float StrikeDistrictRadius = 1800.0f;
            bool StrikeEarlyAttack = true; // ATTACK before the final approach MOVE
            float StrikeImmediatePriority = 4.0f; // visible local AFUS interrupts a committed raid; 0 disables
            float StrikeImmediateRadius = 1800.0f;
            // Owner 2026-12-16: a ghost AFUS (out of LOS, last seen finished, not under construction) within
            // this many elmos of the wave's nearest T2 bomber overrides the chain exactly like an AFUS in
            // sight (same priority, kill and excluded-region gates); each ghost once per wave. 0 disables.
            float StrikeGhostAfusRadius = 1800.0f;
            // T1 bomber raids only (owner 2026-11-02; T2 waves rank winds below every tier
            // target). Tight wind grids chain-react under bombs (owner 2026-11-01). A grid is
            // WindGridMinimum winds linked within WindGridLink elmos (winds touch at
            // 48), at least WindGridDepth winds deep both ways; a double row is an
            // ordinary target, level with mexes. A visible grid inside
            // StrikeImmediateRadius takes over a raid's target unless that target's
            // strike priority is >= WindGridPriority (AFUS 4, adv converter 3 keep
            // theirs; labs 2, fusions 1, mexes and lone winds give way); at every new
            // pick a grid wind ranks ahead of all other targets. 0 disables.
            // Owner 2026-12-02: "dense 3-wide or 3-long stacked columns" of winds or tidal generators
            // are the override: at least WindGridMinimum, WindGridLength the long way and WindGridDepth
            // the other (was 12 winds, 3 deep both ways).
            int WindGridMinimum = 6;
            int WindGridDepth = 2;
            int WindGridLength = 3;
            float WindGridLink = 72.0f;
            float WindGridPriority = 2.5f;
            // Chained attacks (owner 2026-12-02). After an offensive wave's first attack, each time its
            // target dies or a pass is over it attacks the best target within StrikeChainRadius of the
            // bombers (no minimum distance), one after another, and only when none is left does it
            // regroup / route as before. A target is passed over after StrikeChainPassLimit passes.
            // Members of one cluster are linked within StrikeChainLinkScale footprints. T1 raids rank
            // by the owner's list (AirRaids::ConfigureChain); T2 waves by their strike weights.
            bool T1StrikeChain = true;
            bool T2StrikeChain = true;
            float StrikeChainRadius = 1800.0f; // the in-flight handoff range, StrikeImmediateRadius
            int StrikeChainPassLimit = 2;
            float StrikeChainLinkScale = 1.5f;
            int RadarWaveSize = 20;
            // Lane radar pickets (owner 2026-11-24, systems/air/air_radar_pickets.as): one T2
            // radar plane per FRONT lane (at most RadarPicketCount), RadarPicketBehind elmos
            // behind the lane's frontline. After a loss the lane's next plane stands
            // RadarPicketFallback further back for RadarPicketFallbackSeconds; two losses
            // within RadarPicketQuickSeconds stop the lane's restock for
            // RadarPicketSuspendSeconds (-1 = rest of the game).
            bool RadarPicketEnabled = true;
            int RadarPicketCount = 6;
            float RadarPicketBehind = 700.0f;
            float RadarPicketFallback = 600.0f;
            int RadarPicketFallbackSeconds = 300;
            int RadarPicketQuickSeconds = 180;
            int RadarPicketSuspendSeconds = 600;
            float RadarPicketLateral = 700.0f;      // lane half-width for the frontline scan
            float RadarPicketEnemyCost = 300.0f;    // enemy metal that marks the enemy edge
            float RadarPicketDefaultShare = 0.35f;  // front with nothing known
            float RadarPicketMinProgress = 400.0f;  // never closer to the lane's start
            float RadarPicketThreatStep = 200.0f;   // known AA over the post: back off
            float RadarPicketThreatBack = 800.0f;
            float RadarPicketPatrolRadius = 180.0f;
            float RadarPicketMetal = 30.0f;
            float RadarPicketEnergy = 1000.0f;
            int RadarPicketScanSeconds = 12;
            int RadarPicketUnderFireEvery = 3;      // under base ground contact: every 3rd T2 plant order        // every lane's front refreshed this often
            // Mixed sweeps supersede the old continuous twenty-radar controller.
            bool ScoutSweepEnabled = true;
            int ScoutSweepT1Count = 10;
            int ScoutSweepRadarCount = 4;
            int ScoutSweepFirstSeconds = 120;
            int ScoutSweepIntervalSeconds = 300;
            int ScoutSweepTimeoutSeconds = 240;
            float ScoutSweepMetal = 60.0f;
            float ScoutSweepEnergy = 2000.0f;
            // Nuke scouting (owner 2026-10-31): the rush scout and the nuked-spot scouts take
            // 3 radar planes; a package still forming this long outside a base emergency
            // flies with what it has.
            int NukeScoutRadarCount = 10;  // owner 2026-11-06: 10 T1 + 10 radar/sonar planes per nuke wave (was 3)
            int ScoutSweepFormSeconds = 90;
            // The early (silo-frame) nuke package waits at staging for the half-stockpile
            // call at most this long, then flies with what it has (owner 2026-11-06).
            int NukeScoutHoldSeconds = 300;
            // Mini scout wave (owner 2026-11-30): at ScoutMiniSeconds of game time AIR builds
            // ScoutMiniT1Count T1 scouts (ungated) that cross to the opposite map edge and come
            // home on a 45-degree diagonal; <= 0 seconds or count turns it off.
            int ScoutMiniSeconds = 300;
            int ScoutMiniT1Count = 3;
            // Base emergency (owner 2026-11-03): when the base response's contact goes on
            // while a package is forming or due, the scouts and radar planes already built
            // fly it at once (never fighters: the base needs them); the rest is owed and
            // forms while the base defends, flying once the emergency is over. A new
            // emergency within ScoutSweepEmergencyRearmSeconds of the last draft drafts
            // nothing (the contact can flip every few seconds).
            bool ScoutSweepEmergencyDraft = true;
            int ScoutSweepEmergencyRearmSeconds = 30;
            int RadarWaveIntervalSeconds = 600;
            int RadarMaxWaitSeconds = 90; // launch available planes even below the full cohort
            int RadarPatrolCheckSeconds = 2;
            float RadarPatrolRadius = 280.0f;
            float RadarThreatPadding = 320.0f;
            float RadarSafeThreat = 0.0f;
            int RadarPatrolGrid = 14; // bounded candidate lattice, not a map-wide path search
            bool NavalSupportEnabled = true;
            int NavalSupportCheckSeconds = 5;
            float NavalSupportRadius = 2400.0f;
            float NavalSupportFriendlyRadiusFactor = 1.25f;
            float NavalSupportMinDeficit = 300.0f;
            float NavalSupportReserveFactor = 1.25f;
            int NavalSupportMinWave = 2;
            int NavalSupportMaxWave = 60;
            int NavalSupportMaxWaitSeconds = 90;
            float NavalSupportApproach = 1100.0f;
            float NavalSupportMaxThreat = 180.0f; // existing threat-grid units; verified in supplied cases
            int NavalSupportSearchSeconds = 20;

            bool BaseResponseEnabled = true;
            bool BomberSupportEnabled = true;
            array<string> BomberSupportDefinitions = {"armthund", "armsb", "armpnix", "corshad", "corsb", "corhurc", "legspbomber", "legphoenix"};
            float BomberSupportMaxThreat = 1500.0f; // existing strike threat scale
            array<string> BomberSupportSpotters = {"armkam", "armsaber", "armbrawl", "armblade", "armdfly",
                "corbw", "corcut", "corape", "corcrwh", "legmos", "legspsurfacegunship", "legspcarrier", "legfort", "legstronghold"};

            float BaseResponseRadius = 1800.0f;
            int BaseResponseSearchSeconds = 20;
            int BaseResponseGunships = 20; // one shared reserve, including frames/orders
            // D-368: while the first advanced plant's cost is being banked (the production
            // budget unmet) the reserve is BaseResponseMinWave only: played, a Cortex AIR at
            // +10 metal built 53 Shadows and 36 EMP bats for allied bases over 20 minutes and
            // had no plant at 28 min.
            int BaseResponseEmpSupport = 4;
            int BaseResponseMinWave = 4;
            int BaseResponseMaxWave = 30;
            int BaseResponseMaxWaitSeconds = 45;
            float BaseResponseGroundRatio = 0.35f;
            float BaseResponseAaRatio = 2.0f;
            float BaseResponseThreatRadius = 1000.0f;
            float BaseResponseAssemblyRadius = 700.0f;
            bool BaseResponsePrioritizeAntiAir = true;
            float BaseResponseLightStaticAntiAirMaximumMetal = 400.0f;
            float RadarSightOverlap = 0.5f; // linear overlap of neighbouring ground-LOS diameters
            float RadarAssemblyRadius = 480.0f; // fixed-wing aircraft circle their assigned positions
            float RadarBacklineInset = 256.0f;
            int MassBomberOrdersClear = 8;
            int MassBomberOrdersParity = 5;
            // owner 2026-11-30: once the home fighter screen is at its target (HomeTarget,
            // capped by HomeFighterCeiling), a bigger enemy air force no longer zeroes the
            // bomber share (played: 272 home fighters vs target 60, 495 fallback fighters
            // and 19 bombers). Above LateBomberMetal income each T2 air plant then orders
            // its fallback order is a bomber.
            float LateBomberMetal = 100.0f;   // metal/s
            // owner 2026-12-16: a T2 air plant builds fighters, wave bombers and radar scouts
            // this many of the same type in a row (AirProduction::ContinueBatch); 1 = off
            int T2PlantBatch = 5;
            // owner 2026-12-16: fighters this young stay on the home screen; offensive waves and raids take
            // built fighters only, their escort share (AirOperations::Fresh)
            int FreshFighterSeconds = 120;
            int LateBomberOrders = 8;         // bomber orders per ten once the screen is full
            float LateFighterOverfill = 1.25f; // fallback fighters stop above HomeTarget x this
            float StrikeReserveSeconds = 120.0f;
            float StrikeUnknownReserve = 0.25f;
            float StrikeRiskScale = 0.002f;
            float StrikeArmyReserve = 0.15f;
            float StrikeLocalAaReserve = 0.5f;
            float StrikeLossGrowth = 1.5f;
            float StrikeRiskRecovery = 0.9f;
            float StrikeLearnedRiskMax = 3.0f;
            float StrikeFailedSurvival = 0.25f;
            int StrikeFailedRetrySeconds = 300;
            float StrikeFailedRegionRadius = 640.0f;
            float StrikeCorridorPadding = 320.0f;
            float StrikeEdgeInset = 480.0f;
            bool StrikeSynchronize = true;
            int T1RaidMinimum = 3;
            // In-flight handoff of a T1 raid to a visible override def of at least this priority that it kills
            // in one pass. Owner 2026-12-04: the T1 overrides are the 3x2 wind/tidal block (WindGrid*),
            // geothermals (2) and fusions (1) only (AirRaids AllowImmediateDef); 0 = wind block only.
            // Was every strike def >= 1: fusions, T1 converters, factories, T2 converters, AFUS (owner 2026-11-24).
            float T1ImmediatePriority = 1.0f;
            // Owner 2026-11-24: a frontline T2 wave (no affordable economy target) needs at least this many
            // bombers, and before the economy opening has flown at least the opening draw.
            int FrontlineMinBombers = 8;
            // Owner 2026-11-25 (fix A): a T2 run on a target of no tier (frontline defence, fallback) takes any
            // tier structure within StrikeImmediateRadius it kills within this many passes; 0 = old rule (AFUS only).
            float FrontHandoffKillPasses = 3.0f;
            // Owner 2026-11-25 (fix D, preference): committed re-picks divide a target's score by
            // 1 + RepickPassPenalty * (passes - 1) up to RepickMaxPasses passes, and multiply it by
            // RepickOverPassScale beyond; passes = health * margin / (survivors * pass damage). 0 max = off.
            float RepickMaxPasses = 4.0f;
            float RepickPassPenalty = 0.25f;
            float RepickOverPassScale = 0.1f;
            // Owner 2026-11-28 (All That Glitters: one run, then each bomber flew straight at the next target):
            // a committed wave regroups after its target dies and, with RegroupBetweenPasses, after each pass on
            // a target that lives. Rally RegroupStandoff elmos from the target towards home (where the bombers
            // are if already that far out); attack again or route on once StrikeAssemblyFraction of the bombers
            // are there or RegroupTimeoutSeconds pass. 0 seconds = off.
            float RegroupStandoff = 1500.0f;
            int RegroupTimeoutSeconds = 20;
            bool RegroupBetweenPasses = true;
            // Owner 2026-11-24: an offensive bomber operation that ends with no bomb released excludes its
            // launch and final aims from target picks for this long (StrikeFailedRegionRadius around each).
            int NoBombRaidExcludeSeconds = 300;
            int StrikeWaveCap = 80;
            int StrikeCadenceSeconds = 4 * 60;
            float StrikeBudgetShare = 0.35f;
            float StrikeFormationWidth = 1320.0f;
            float StrikeAssemblyRadius = 600.0f; // measured fixed-wing arrival tolerance, not lane spacing
            float StrikeAssemblyFraction = 0.8f;
            int StrikeJoinSeconds = 20;
            // Owner 2026-11-12: the home assembly flies once the bombers are there after this
            // long, whatever the escorts (0 = wait for them forever, the old behaviour).
            int StrikeAssemblyTimeoutSeconds = 45;
            float StrikeLaneSpacing = 180.0f;
            float StrikeRankSpacing = 240.0f;
            float StrikeLossAbort = 0.35f;
            float StrikeDamageMargin = 1.3f;
            float StrikePassFraction = 0.4f;
            float StrikeThreatWeight = 1.0f;
            float StrikeMaxThreat = 1500.0f;
            float StrikeMinTargetMetal = 70.0f;
            int ScoutReplaceSeconds = 120;
            int ScreenFullFighters = 40;
            int ScreenCells = 8;
            float ScreenRearWidth = 600.0f;
            // Full-strength patrols span the map, using cached legal visibility.
            float ScreenMapInset = 128.0f;
            int ScreenVisibilitySamples = 24;
            float ScreenFogSetback = 256.0f;
            float ScreenAdvanceHysteresis = 384.0f;
            float ScreenThreatPadding = 192.0f;
            float ScreenDangerRetreatStep = 512.0f;
            float ScreenRearAdvance = 400.0f;
            float ScreenFrontSetback = 600.0f;
            int CapacityStableSeconds = 20;
            int TelemetrySeconds = 10;
            bool WaveAvoidHomeFocus = true;
            // Role switch cadence (seconds)
            int MinAiSwitchTime = 20;
            int MaxAiSwitchTime = 60;

            // NukeLimit: maximum number of nukes allowed for AIR role
            /******************** AIR BASE SETTINGS ********************/
            // All settings applied to air role at game start, logic can change throughout game
            float AllyRange = 1600.0f;

            /******************** AIR MILITARY QUOTAS ********************/
            // Scout unit cap for AIR role
            int MilitaryScoutCap = 10;
            // Attack gate (required power to trigger attack waves)
            float MilitaryAttackThreshold = 1.0f;
            // Raid thresholds (power)
            float MilitaryRaidMinPower = 1.0f;
            float MilitaryRaidAvgPower = 1.0f;

            /******************** AIR DYNAMIC QUOTA SETTINGS ********************/
            // Enemy surface cost multiplier used to determine when AIR is underpowered.
            // If our estimated army metal cost is below enemySurfaceCostPerPlayer * multiplier,
            // AIR is considered underpowered and will switch to more aggressive quotas.
            float DynamicQuotaEnemyCostThresholdMultiplier = 0.9f;

            // Underpowered quotas: used when AIR is behind in army power vs enemy surface cost.
            float UnderpoweredAttackQuota = 100.0f;
            float UnderpoweredRaidMinQuota = 100.0f;
            float UnderpoweredRaidAvgQuota = 200.0f;

            // Delay (in seconds) before AIR starts applying dynamic quota adjustments.
            // Mirrors Front role behavior but scoped to AIR so roles can diverge if needed.
            int DynamicQuotaDelaySeconds = 5 * 60;

            /******************** AIR ECONOMY SETTINGS ********************/
            // Mostly delegate economy to AI for air, but give it an early start

            //Continue building normal solars if ever below this energy income level
            float SolarEnergyIncomeMinimum = 160.0f; 

            // T1 Energy converter policy (Air-specific thresholds)
            // Build converters while metal income is below this threshold
            float BuildT1ConvertersUntilMetalIncome = 20.0f;
            // Require at least this much energy income
            float BuildT1ConvertersMinimumEnergyIncome = 250.0f;
            // Require current energy to be at least this fraction of storage (e.g., 0.90 = 90%)
            float BuildT1ConvertersMinimumEnergyCurrentPercent = 0.90f;

            //Continue building advanced solars if ever below this energy income level
            float AdvancedSolarEnergyIncomeMinimum = 1100.0f; 

            //Stop building advanced solar if above this energy income level
            float AdvancedSolarEnergyIncomeMaximum = 1200.0f; 
            int AdvancedSolarEarliestSeconds = 5 * 60;
            float AdvancedSolarMinimumMetalIncome = 15.0f;
            float AdvancedSolarMinimumMetalCurrent = 250.0f;

            // Prefer cheap wind generators before advanced solar when CircuitAI's
            // effective average wind output exceeds BAR's good-wind threshold.
            float GoodWindMinimumEnergy = 7.0f;
            int CommanderWindTargetCount = 6;
            float CommanderWindEnergyIncomeTarget = 300.0f;
            float CommanderWindMinimumMetalCurrent = 80.0f;

            /******************** T2 AIRCRAFT PLANT THRESHOLDS (AIR role) ********************/
            // Economy thresholds and caps for building a T2 Aircraft Plant when in AIR role
            // Defaults mirror TECH thresholds but are scoped to AIR so air.as does not reference TECH settings.
            float RequiredMetalIncomeForT2AircraftPlant = 30.0f;
            float RequiredMetalCurrentForT2AircraftPlant = 50.0f;
            float RequiredEnergyIncomeForT2AircraftPlant = 1200.0f;
            int MaxT2AircraftPlants = 1;

            /******************** PORC: AIR DENIAL ********************/
            // AIR porcs earlier, harder, and for the whole team. Global::Porc
            // decides when a cluster gets the full chain (by time or income)
            // and how big each visit's budget is; these override it in
            // Air_Init so AIR reaches full porc mid game rather than late.
            int PorcLateGameMinutes = 12;
            float PorcLateGameMetalIncome = 50.0f;
            float PorcLateGameEnergyIncome = 800.0f;
            float PorcLateBudgetMod = 1.5f;
            // Build anti-air in allied clusters too (native porcAllyAA): the
            // enemy air goes where the allies are, and ground defence there
            // stays the ally's own business.
            bool PorcAlliedClustersAA = true;

            /******************** LATE-GAME EXPANSION ********************/
            // AIR sat at max metal late: one T2 air plant, nanos capped by
            // income, and nothing else to spend on. This ladder runs while
            // metal is floating and turns the surplus into build power, more
            // air production placed on a ring well outside the core, the energy
            // to carry it, and finally a gantry - the only route to T3 air,
            // since the experimental air plant is built solely by the T3 air
            // constructor the gantry produces.
            // "Floating": aiEconomyMgr.isMetalFull (> 80% of storage), or
            // current above LateMetalCurrent - and income above LateMetalIncome
            // either way, so a full bank on a dead economy does not trigger it.
            float LateMetalCurrent = 2500.0f;
            float LateMetalIncome = 35.0f;
            // Ring the late structures are placed on, around the start position,
            // and the site-search radius each gets. This is what grows the base.
            float LateExpansionRadius = 1400.0f;
            float LateExpansionShake = 384.0f;   // SQUARE_SIZE * 48
            int LateRingSlots = 6;
            // Build power first: nanos per T2 air plant beyond the income target.
            int LateNanosPerT2Plant = 4;
            // Then production: total T2 air plants allowed while floating.
            int LateMaxT2AircraftPlants = 3;
            // Then energy: one fusion per this much energy income shortfall, and
            // an advanced fusion once income and bank both clear these.
            float LateEnergyPerT2Plant = 900.0f;
            float LateAFUSMetalIncome = 60.0f;
            float LateAFUSMetalCurrent = 6000.0f;
            // Then T3: a gantry once this rich. Gantry production is
            // manager/factory.as's business (EnqueueGantrySignatureBatch).
            float LateGantryMetalIncome = 60.0f;
            float LateGantryMetalCurrent = 6000.0f;

            /******************** AIR NANO POLICY ********************/
            // How much income per additional T1 nano caretaker; and cap
            float NanoEnergyPerUnit = 200.0f; // energy per nano
            float NanoMetalPerUnit = 10.0f;   // metal per nano
            int NanoMaxCount = 200;            // cap
            // Reserves-based nano condition threshold
            float NanoBuildWhenOverMetal = 1000.0f;

            // Maximum staged T1 air-constructor target. When enabled, the first
            // is unconditional; later constructors require the thresholds below.
            int MinT1AirConstructorCount = 3;
            float SecondT1AirConstructorMetalIncome = 8.0f;
            float SecondT1AirConstructorEnergyIncome = 160.0f;
            float ThirdT1AirConstructorMetalIncome = 18.0f;
            float ThirdT1AirConstructorEnergyIncome = 300.0f;

            // Maximum staged T2 air-constructor target. When enabled, the first
            // is unconditional.
            int MinT2AirConstructorCount = 2;
            float SecondT2AirConstructorMetalIncome = 40.0f;
            float SecondT2AirConstructorEnergyIncome = 1200.0f;

            // Minimum number of air scouts to maintain globally for early map vision
            int MinAirScoutCount = 1;

            // Small economy-gated interception reserve. Dynamic/native production
            // handles additional air-defense demand.
            int MinT1FighterCount = 2;
            float T1CombatProductionMetalIncome = 12.0f;
            float T1CombatProductionEnergyIncome = 250.0f;

            /******************** EARLY BUILD-POWER FOCUS ********************/
            // Keep one strategic lane and one expansion lane until the economy is
            // established or the deadline expires. Additional constructors assist
            // those active lanes.
            int BuildFocusDeadlineSeconds = 6 * 60;
            float BuildFocusMetalIncome = 20.0f;
            float BuildFocusEnergyIncome = 300.0f;
            int BuildFocusAssistTimeoutSeconds = 15;
            int BuildFocusIdleWaitSeconds = 5;

            // One-time T1 strike package. Keep this small so it does not delay economy growth.
            int T1StrikeOpenerSize = 3;
            float T1StrikeOpenerMinimumMetalIncome = 12.0f;
            float T1StrikeOpenerMinimumEnergyIncome = 250.0f;

            /******************** T2 BOMBER WAVES ********************/
            // T1 bombers keep the native trickle (each bomber attacks as it is built).
            // T2 bombers are held at base with an escort of T2 fighters and released
            // together in waves that grow from FirstSize towards MaxSize. The sizing
            // algorithm and the native primitives are documented in manager/air_waves.as.
            bool BomberWavesEnabled = true;
            int BomberWaveFirstSize = 20;          // bombers in the first wave, and the floor
            int BomberWaveMaxSize = 300;           // hard cap on bombers per wave
            float BomberWaveFighterRatio = 1.0f;   // fighters held per bomber before a launch
            // Escorts do not soak AA (bombers are AA's first priority), so they
            // are only worth delaying a wave for when the enemy flies. Below the
            // first figure no escort is held; at the second the full ratio is.
            float EscortMinEnemyAirCost = 300.0f;
            float EscortFullEnemyAirCost = 3000.0f;
            // D-291: when every bomber of an offensive operation (T2 wave or T1 raid) is
            // dead, its surviving escort fighters fan out beyond the enemy base to scout,
            // then return to the home screen on arrival or timeout. Defensive sorties and
            // naval escorts are excluded. EscortScoutMax is a safety bound, not a behaviour cap.
            bool EscortScoutEnabled = true;
            int EscortScoutMax = 32;
            int EscortScoutPerBase = 8;            // fan slots per enemy base before the next base/layer
            float EscortScoutFanDegrees = 140.0f;  // fan width centred on our-base -> their-base axis
            float EscortScoutDepth = 900.0f;       // elmos beyond the enemy start
            float EscortScoutLayerStep = 450.0f;   // extra depth per further layer of fans
            float EscortScoutMinSpacing = 320.0f;  // scout points of one wipe are at least this far apart
            float EscortScoutExitDistance = 700.0f; // ignore the first part of the leg (inside the umbrella that killed the bombers)
            float EscortScoutThreatPadding = 128.0f;
            // Threat-grid units (aiBattle.AirThreatAlong: the highest threat cell touched,
            // or 1.0 when only a visible AA range intersects), the scale of
            // NavalSupportMaxThreat and StrikeMaxThreat. The destination must be clear
            // of known AA; the leg may cross the base the fighters are already over.
            float EscortScoutSafeThreat = 0.0f;     // first candidate at or below leg+point risk is taken
            float EscortScoutMaxThreat = 1.0f;      // destination at or above: under known AA; fighter goes home
            float EscortScoutMaxLegThreat = 1500.0f; // leg beyond the exit distance at or above: fighter goes home
            int EscortScoutPendingSeconds = 10;    // planned point expires if the fighter does not idle in time
            int EscortScoutLingerSeconds = 4;      // seconds at the point before returning
            int EscortScoutTimeoutSeconds = 75;
            // Growth applied to the previous wave size from its survival ratio, measured
            // EvaluateSeconds after launch: heavy losses mean the enemy anti-air is winning
            // and the next wave needs mass; light losses grow gently.
            float BomberWaveLowSurvival = 0.4f;
            float BomberWaveHighSurvival = 0.8f;
            float BomberWaveGrowthOnHeavyLoss = 2.0f;
            float BomberWaveGrowthDefault = 1.5f;
            float BomberWaveGrowthOnLightLoss = 1.25f;
            int BomberWaveEvaluateSeconds = 120;
            // Enemy anti-air floor: the wave's bomber metal must reach this fraction of the
            // enemy anti_air metal on the map (Military cost cache, refreshed every update).
            float BomberWaveEnemyAAMetalFraction = 0.5f;
            // Launch anyway once FirstSize bombers have been held this long, so production
            // that cannot reach the target in time never stalls the air war.
            int BomberWaveMaxHoldSeconds = 8 * 60;
            // After a launch, released units re-enter Military::AiMakeTask within a few
            // seconds; units that ask later than this rejoin the hold instead.
            int BomberWaveReleaseWindowSeconds = 15;
            // Minimum metal income before the T2 plant produces wave aircraft.
            float BomberWaveProductionMetalIncome = 40.0f;
            // Income floor on the wave size (D-045): every IncomeStep of metal
            // income adds SizePerIncomeStep bombers to what a wave must hold
            // before it launches - at +100 a wave is 50, at +200 it is 100.
            // The survival growth still applies above the floor.
            float BomberWaveIncomeStep = 100.0f;
            int BomberWaveSizePerIncomeStep = 50;

            /******************** WAVE ATTACK METHODS ********************/
            // Each launch draws a method by these weights (doc/air-wave-attacks.md).
            // 0 removes a method.
            float WaveWeightCarpet = 3.0f;
            float WaveWeightFlank = 2.0f;
            float WaveWeightPincer = 1.0f;
            float WaveWeightStrike = 2.0f;
            float WaveWeightDeep = 1.0f;
            float WaveWeightFeint = 1.0f;
            // Geometry, elmos: the line forms FormDistance short of the aim,
            // lanes Spacing apart, and runs Overrun past it.
            float WaveFormDistance = 1400.0f;
            float WaveLaneSpacing = 96.0f;
            float WaveOverrun = 900.0f;
            int WaveFormTimeoutSeconds = 45;   // go anyway if the line is not formed by then
            float WaveFlankMinDeg = 55.0f;     // FLANK bearing off the base->aim line
            float WaveFlankMaxDeg = 95.0f;
            float WavePincerDeg = 45.0f;       // PINCER: both lines this far off the line
            int WaveFeintHoldSeconds = 25;     // FEINT: hold the formed line this long
            // STRIKE / DEEP target filter: statics at or above this cost, plus T3 ("heavy") mobiles.
            float WaveStrikeMinStaticCost = 2500.0f;

            /******************** HEAVY AIR STRIKE POLICY (Legion/Cortex) ********************/
            // Maintain a bounded late-game heavy-air force for Legion/Cortex.
            float T2HeavyAirIncomeThreshold = 250.0f; // metal/s, 10 s minimum; also gates air_production.as heavy line
            int T2HeavyAirTargetCount = 6;
            int T2HeavyAirBatchPerFactory = 2;

            /******************** LICHES (Armada T2 nuclear bomber, systems/air/air_liches.as) ********************/
            // Off here; experimental_balanced turns it on. Liches are built from the T2 plants once the
            // 10 s minimum metal income reaches LicheMetalIncome (latched for the game), held at home,
            // and launched with each offensive T2 bomber wave: they guard one of its bombers and break off
            // for their own targets close by (systems/air/air_liches.as, owner 2026-10-24).
            bool LichesEnabled = false;
            float LicheMetalIncome = 150.0f;   // metal/s, 10 s minimum (Economy::GetMinMetalIncomeLast10s)
            int LicheReserve = 8;              // Liches held or building beyond those already on a run
            int LicheOrderEvery = 3;           // every Nth T2 bomber order is a Liche while bombers are also wanted
            // Target weights by tier (owner, 2026-10-17). Each def's native weight is TierWeight * 1000 / its metal
            // cost: the native scorer multiplies by cost, so cost cancels and only the tier, distance and route
            // risk decide. Keep each tier far enough above the next (20x) that a cheaper def of a lower tier never
            // outranks a dearer one of a higher tier; Init logs a warning when it would.
            float LicheWeightShields = 3200000.0f;    // 1) Keeper, Overseer, Soteria
            float LicheWeightHeavyDefence = 160000.0f; // 2) Pulsar, Bulwark, Bastion, Cerberus
            float LicheWeightStrategic = 8000.0f;     // 3) anti-nukes (static and mobile), nuke silos, Rampart, advanced geo
            float LicheWeightGeo = 400.0f;            // 4) geothermal, Prude
            float LicheWeightGantry = 20.0f;          // 5) T3 gantries
            float LicheWeightCommander = 4.0f;        // 6) commanders (owner 2026-10-28: above T2 factories; mobile, so not in the in-flight handoff)
            float LicheWeightT2Factory = 1.0f;        // 7) T2 air, vehicle, bot and sea factories
            float LicheWeightT3Unit = 0.05f;          // 8) every unit a gantry builds (owner 2026-10-28: last; mobile, so not in the in-flight handoff)
            // A Liche guarding the wave breaks off with an ATTACK the moment a roster target is this close
            // to it: this share of the T2 bombers' StrikeImmediateRadius. Owner 2026-10-24 cut it to a third
            // (600); owner 2026-10-26: the Liches share the bombers' full range again (1800).
            float LicheStrikeRadiusShare = 1.0f;
            int LicheStrikersPerTarget = 5;  // Liches on one target at once (owner 2026-10-26: 5); the rest keep guarding (<= 0: no cap)
            // Owner 2026-11-12: a Liche whose wave is still assembling this long after launch
            // goes home and is held for the next wave (ATG 11-11: 6 Liches parked all game).
            int LicheStallSeconds = 90;
            int LicheStrikeSeconds = 45;     // an ATTACK not resolved by then ends and the Liche rejoins the wave

            /******************** T2 BOMBER TARGET TIERS (systems/air/air_strike_tiers.as) ********************/
            // Off here; experimental_balanced turns it on. The T2 bomber waves (Blizzard, Hailstorm, Phoenix) pick
            // their economy targets the way the Liches pick theirs: by tier, cost cancelled, then distance and route
            // risk, and in flight only a strictly higher tier within StrikeImmediateRadius takes over (owner,
            // 2026-10-21). Keep each tier 20x above the next. Off, the waves keep AirOperations::Configure's
            // cost-scaled weights and StrikeImmediatePriority.
            bool BomberTiersEnabled = false;
            float BomberWeightAdvFusion = 160000.0f; // 1) advanced fusions
            float BomberWeightFusion = 8000.0f;      // 2) fusions, cloakable fusion
            float BomberWeightConverter = 400.0f;    // 3) T2 energy converters, naval T2 converters
            float BomberWeightAdvGeo = 20.0f;        // 4) advanced geothermals, Prude
            float BomberWeightFactory = 1.0f;        // 5) factories, all tiers
            // Owner 2026-12-04: 6) enemy commanders, after factories and before the porc / other-building
            // fallbacks (target class 9 first in the fallback list; chain value weight * 1000).
            bool BomberCommanderTier = true;
            float BomberWeightCommander = 0.5f;

            /******************** COMMANDER FACTORY ASSIST ********************/
            // Maximum time spent assisting the opening aircraft plant. Assistance
            // ends sooner as soon as the first construction aircraft is complete.
            int CommanderFactoryAssistDeadlineSeconds = 90;

            // Duration (in seconds) for each guard assignment when assisting the
            // primary T1 aircraft plant. Tasks may be renewed while within the
            // assist deadline window.
            int CommanderFactoryAssistGuardTimeoutSeconds = 10; // default: 10-second guard tasks

            /******************** T1 ECONOMY BLOCKS ********************/
            // Owner 2026-11-24 (Moonshine, AI 8): advanced solars and T1 energy converters are
            // packed into dense blocks (footprints touching), one open block per kind, a new
            // block when the last is full (systems/air/air_t1_blocks.as). Off = old field search.
            bool T1Blocks = true;
            int T1BlockColumns = 3;
            int T1BlockRows = 3;
            float T1BlockRearOffset = 192.0f;    // lattice anchor behind the start
            int T1BlockSearchRings = 5;          // lattice rings around the anchor
            float T1BlockMaxRadius = 1400.0f;    // block centre at most this far from the start
            float T1BlockBaySeparation = 200.0f; // clear of aircraft plant bays
            float T1BlockMinimumFill = 0.75f;    // share of a block's slots that must reserve
            float T1BlockRetrySeconds = 15.0f;   // after a failed block search
            float T1BlockFallbackSeconds = 60.0f; // no block fits this long: the old field search
            float T1BlockSlotHoldSeconds = 4.0f;  // one order per slot per this many seconds

            /******************** ANTI-AA ARTILLERY ********************/
            // Owner 2026-12-16: enemy anti-air (bots, vehicles, static) within AntiAAArtyBaseRadius of our start gets a
            // static gun in its reach, built by our own air constructors (systems/air/air_anti_aa_artillery.as): T1 gun
            // (Gauntlet / Agitator / Amputator) by T1 air constructors, or with a finished T2 aircraft plant the T2 gun
            // (Rattlesnake / Persecutor / Eviscerator) by T2 air constructors. Gates: 10 s minimum metal income and the
            // current energy income. Site: 98% of the gun's height-aware reach, the one nearest our start, outside
            // every known enemy anti-air reach + AntiAAArtyCrewMargin. Log [AIR][AntiAAArty].
            bool AntiAAArty = true;
            float AntiAAArtyBaseRadius = 1800.0f;
            float AntiAAArtyMinMetalIncome = 25.0f;     // Economy::GetMinMetalIncomeLast10s
            float AntiAAArtyMinEnergyIncome = 500.0f;   // current energy income, both tiers
            float AntiAAArtyRangeFraction = 0.98f;      // owner 12-06 rule: 98% of true (height-aware) reach
            float AntiAAArtyCrewMargin = 150.0f;        // air constructors hover within build distance (136) of the site
            int AntiAAArtyCons = 2;                     // air constructors per gun (one T1 takes ~6 min for a Gauntlet)
            int AntiAAArtyMaxT1 = 1;                    // our guns of the T1 list (Gauntlet / Agitator / Amputator), owner 12-16
            int AntiAAArtyMaxT2 = 1;                    // our guns of the T2 list (Rattlesnake / Persecutor / Eviscerator), owner 12-16
            int AntiAAArtyScanSeconds = 5;
            int AntiAAArtyHoldSeconds = 60;             // a target whose gun failed or found no site waits this long
            int AntiAAArtyTargetsPerScan = 3;           // site searches per scan

        }
}
}
