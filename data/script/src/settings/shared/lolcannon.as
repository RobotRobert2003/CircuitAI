// Lolcannons (owner, 2026-10-21; reworked 2026-10-26): the Ragnarok (armvulc),
// Calamity (corbuzz) and Starfall (legstarfall). Policy: systems/construction/lolcannon.as.
namespace Global {
namespace LolCannon {
    // Off by default; experimental_balanced/main.as turns it on. When on, every
    // other path to the three cannons is closed for every role (native porc
    // chain slot 21, AIR's chain, the C++ super weapon, TECH's super cluster,
    // the LRPC_HEAVY objective) and only FRONT and TECH may build one, here.
    bool Enabled = false;
    // gates, all required (10 s minimum income, as Economy::GetMin*IncomeLast10s).
    // One cannon per entry of the role's gates, then one more every step metal/s
    // past the last of them (0: none). Owner 2026-10-27: TECH at 600, 680, 760, ...;
    // FRONT at 500, 1000, 1500, ... A lost cannon is rebuilt on its own site.
    // Owner 2026-11-11: TECH's second cannon at 650 (third on at 730, 810, ...)
    array<float> MetalIncomeGates = { 600.0f, 650.0f };  // TECH
    float ExtraCannonMetalStep = 80.0f;                  // TECH
    // Owner 2026-11-11: a further cannon waits this long after the previous program
    // ended (its cover standing, or given up after its retries / ExtrasFinishSeconds)
    int NextCannonDelaySeconds = 60;
    // Owner 2026-11-11: each further cannon is sited against an enemy start no earlier
    // cannon was sited against; true never falls back to a start already taken
    bool NewStartEachCannon = true;
    // Owner 2026-11-11: a lost cannon's cratered ground is restored before the rebuild
    // (CMD_RESTORE through aiBuilderMgr.RequestRestore): the site, its turret block and its
    // storage strip are asked for every RestoreAskSeconds while their ground is off its
    // start height by RestoreDamage elmos or more; the cannon order waits for it up to
    // RestoreWaitSeconds, and the rebuild never gives the site up while the ground is
    // still being restored
    bool RestoreLostSite = true;
    float RestoreDamage = 12.0f;
    float RestoreRadius = 200.0f;
    int RestoreAskSeconds = 10;
    int RestoreWaitSeconds = 300;
    array<float> FrontMetalIncomeGates = { 500.0f };
    float FrontExtraCannonMetalStep = 500.0f;
    int MaxCannons = 0;                                  // a cap on the count, 0 none
    float MinEnergyIncome = 5000.0f;
    int MinGameSeconds = 0;
    // the site: on a ring round an enemy start, just inside the cannon's range
    // (range - SiteRangeMarginMax .. range - SiteRangeMarginMin), the candidate
    // nearest our base first. The ground must score SiteMinScore (flat x
    // buildable, TECH's layout measure) over the cannon, its turret block and
    // its storage strip, and hold the cannon's footprint and MinTurrets turrets.
    float SiteRangeMarginMin = 150.0f;
    float SiteRangeMarginMax = 650.0f;
    // owner 2026-11-24: "range" above is the gun's height-aware reach from the candidate to the
    // enemy start (aiBattle.ReachFrom: the engine's CWeapon::TestRange + CCannon::GetStaticRange2D
    // from the gun's aim-from piece): a site on high ground sits further out, one below closer in.
    // The rings run from SiteReachInner x range to SiteReachOuter x range round the start.
    bool SiteHeightReach = true;
    float SiteReachInner = 0.6f;
    float SiteReachOuter = 1.35f;
    float SiteRangeStep = 125.0f;
    int SiteAngles = 64;            // candidates per ring
    int SiteProbes = 96;            // candidates whose footprint is actually tried, nearest our base first, out of the
                                    // 4 x SiteProbes nearest; ones whose cannon footprint sits on a metal/geo spot or
                                    // an ally layout, reservation or structure are skipped before they count
    float SiteMinScore = 0.7f;
    // enemy porc (owner 2026-11-15, Kolmogorov: Agitators on a hilltop out-ranged their
    // flat range onto the site): no site, nor its turret block, within the height-aware
    // reach (aiBattle.EnemyStaticCovering: the engine's cannon/beam formulas, downhill
    // boost included) plus SitePorcMargin of a seen or ghost enemy armed structure whose
    // flat range is at most SitePorcMaxRange (long-range plasma batteries excluded).
    // While the cannon is not framed yet, the site is re-checked every SitePorcCheckSeconds
    // and moved (another ring or another enemy start) once such porc covers it. 0 = off.
    float SitePorcMargin = 120.0f;
    float SitePorcMaxRange = 2000.0f;
    // terrain blockers (owner 2026-11-19): the Ragnarok and the Calamity fire a low cannon arc
    // (the Starfall's high arc rarely meets terrain and is not checked). A candidate site is
    // tested against three aim points: the enemy start it is sited against and the two
    // highest-rated roster targets in its range (best tier, then metal; seen or ghost enemy
    // structures, the second at least AreaRadius from the first). Each arc is the engine's
    // low-trajectory solution from the muzzle (the model's flare piece over the ground) with
    // the weapon's projectile speed and gravity (aiBattle.CannonArcBlockClear); the whole
    // flight, rising and falling half (owner 2026-12-14; before: rising half only), is checked
    // every ArcStep elmos, and ground within ArcClearance of the shell blocks it. The site needs ArcNeed of the aim points clear (fewer when fewer are known;
    // an aim point out of reach for its height is left out of the vote). Results are cached
    // per site and aim point (32 / 64 elmo cells) for ArcCacheSeconds. false = off.
    bool ArcCheck = true;
    int ArcNeed = 2;
    float ArcStep = 48.0f;
    // owner 2026-12-14 (All That Glitters, AI 8's Calamity: fire arcs that cleared a hill crest by 1-6 elmos lost
    // 40-80% of their shells to it): the shell must pass at least ArcClearance elmos over the ground, on the rising
    // and the falling half of its flight, in the site search and in fire-target choice alike (aiBattle.CannonArcBlockClear; the last 96 elmos before the target,
    // where the shell comes down onto the target's ground, keep the plain test). 0 = the old test.
    float ArcClearance = 16.0f;
    // owner 2026-12-14 (RobotRobert: lolcannons targeted underwater metal extractors, T1 and T2; the splash
    // barely touches them and they are very bad targets): the naval T2 extractors below are off the fire roster,
    // and any metal extractor standing in water deeper than UnderwaterMexDepth elmos (a T1 one built on the
    // sea floor) is skipped, as a fire target and as a site-search aim point. UnderwaterMexDepth < 0: off.
    array<string> UnderwaterMexDefs = { "armuwmme", "coruwmme", "leganavalmex" };
    float UnderwaterMexDepth = 0.0f;
    float ArcMuzzleRagnarok = 133.0f;   // armvulc.s3o flare piece
    float ArcMuzzleCalamity = 118.0f;   // corbuzz.s3o spindle (its six flares turn round it, 59..177)
    int ArcCacheSeconds = 120;
    int ArcTargetsKept = 128;           // roster targets ranked per site search
    // owner 2026-12-16 (Swirly Rock, team 8: a Starfall sited 8,335 from its target with a reach of
    // 6,282): the coverage gate. Every candidate site, for all three cannons, must be able to hit
    // CoverageStarts (2) enemy player starts, or CoverageStartsWithCluster (1) start plus
    // CoverageClusters (1) scouted enemy advanced-fusion cluster (seen or ghost CoverageClusterDefs
    // grouped within AreaRadius; one standing within AreaRadius of a start that counts does not
    // count again). "Hit" = within the gun's height-aware reach (ReachTo) and, for the Ragnarok
    // and the Calamity, a clear low arc (ArcAt, ArcClearance); for the Starfall, its high arc
    // (StarfallArcCheck, a script test of the high root from StarfallMuzzle: conservative, the
    // gun's flat range taken as its ballistic range, so the arc tested is never above the real
    // one). A start or cluster out of reach is a miss. Replaces ArcOk's 2-of-3 vote while on.
    // Candidates are also laid on rings round the midpoint of every pair of enemy starts no
    // further apart than twice the range (PairCandidates), so 2-start sites exist to be found.
    // With nothing passing, no cannon is ordered and the search is retried in 30 s.
    bool CoverageGate = true;
    int CoverageStarts = 2;             // capped at the number of enemy starts (an enemy team of one)
    int CoverageStartsWithCluster = 1;
    int CoverageClusters = 1;
    array<string> CoverageClusterDefs = { "armafus", "corafus", "legafus", "armafust3", "corafust3", "legafust3" };
    bool PairCandidates = true;
    bool StarfallArcCheck = true;
    // owner 2026-12-16: hazardous open sites are refused before the ground tests (and never kept
    // for clearing): within HazardHeavyMargin of the height-aware reach of a seen or ghost enemy
    // heavy porc (Pulsar tier armanni / cordoom / legbastion, Rattlesnake tier armamb / cortoast /
    // legacluster), within HazardBombardMargin of an enemy long-range plasma cannon's reach
    // (armbrtha / corint / leglrpc), or where HazardStructureLosses of our structures died within
    // HazardLossRadius in the last HazardLossSeconds (bombardment). Enemy units: SiteSafety's fight test.
    bool HazardCheck = true;
    array<string> HazardHeavyPorc = { "armanni", "cordoom", "legbastion", "armamb", "cortoast", "legacluster" };
    float HazardHeavyMargin = 400.0f;
    array<string> HazardBombard = { "armbrtha", "corint", "leglrpc" };
    float HazardBombardMargin = 200.0f;
    // 0 = off. Headless Glitters 12-16: with 2 losses in 1200 / 120 s, raids on our base flagged 223 and
    // 282 of the candidates (no site at all); the loss carries no attacker, so it cannot tell shelling
    // from a bomber pass. Long-range shelling is HazardBombard's reach, live fights SiteSafety's.
    int HazardStructureLosses = 0;
    float HazardLossRadius = 1200.0f;
    int HazardLossSeconds = 120;
    // owner 2026-11-23 (Baryon Tar Lake: a Calamity opened on an AFUS behind a ridge): the
    // same arc test rates every fire target too (CSuperTask::SetTierArc); a target whose
    // arc is blocked falls ArcFireTierPenalty tiers (below every live tier, above likely
    // killed) and adds no metal to its area. 0 = off. Needs ArcCheck.
    int ArcFireTierPenalty = 8;     // owner 2026-11-30: 8 tiers now (was 7)
    // owner 2026-11-15 (TECH Calamity sited under scouted Bastions): the whole layout - the
    // cannon footprint's corners, every turret slot and every storage slot - is checked, every
    // second, and a hit moves the site in the same tick. A cannon frame already down is
    // abandoned for porc only while under CannonKeepProgress built (above it, it is finished).
    int SitePorcCheckSeconds = 1;
    float CannonKeepProgress = 0.5f;
    // casualties (owner 2026-11-15): while the cannon goes up (BUILD), deaths of crew members
    // and of our turrets, storages and the cannon frame (finished or not) within CasualtyRadius
    // of the site are counted over the last CasualtyWindowSeconds. CasualtyLimit of them, or
    // turret losses that are at least CasualtyTurretShare of the most turrets that stood (and
    // at least CasualtyMinTurretLosses), abandon the site: every order there is aborted, the
    // unfinished frame included, the crews stay and a new site is planned at once. For
    // SiteBarSeconds no site (cannon, turret block or storage strip centre) is picked within
    // SiteBarRadius of an abandoned one.
    float CasualtyRadius = 1200.0f;
    int CasualtyWindowSeconds = 60;
    int CasualtyLimit = 8;
    float CasualtyTurretShare = 0.5f;
    int CasualtyMinTurretLosses = 2;
    int SiteBarSeconds = 90;
    float SiteBarRadius = 1500.0f;
    // owner 2026-11-18: when an abandoned site's crews are released (no new site found), each
    // flies home and rejoins the constructor pool within EvacHomeRadius of home or after EvacSeconds
    bool EvacuateOnAbandon = true;
    bool EvacuateOnEveryAbandon = true;   // owner 2026-12-05: also porc moves and failed orders with no new site
    float EvacHomeRadius = 1200.0f;
    int EvacSeconds = 90;
    // further back (owner 2026-10-27): every BackOffAfter failures for one cannon (a site
    // search that found nothing, or a cannon order that came to nothing) move the rings
    // SiteBackStep further out from the enemy start, past the cannon's reach if need be,
    // at most SiteBackLevels times. A cannon order that keeps failing moves the site at once.
    int BackOffAfter = 3;
    int GunMinTrySeconds = 30;      // cannon orders with no frame count one failure per this long (a quick handover alone does not)
    float SiteBackStep = 500.0f;
    int SiteBackLevels = 6;
    // a site the cannon moved back from is not tried again (nor anything this near it)
    // for that cannon; a search that finds nothing at the last level starts over from level 0
    float SiteAvoidRadius = 400.0f;
    // the construction turret block beside the cannon (cols x rows, across x along).
    // A site must hold MinTurrets; Turrets are built, out of the block and its spare
    // rows (owner 2026-10-27: 16 + 6 for a margin of error; the gate stays at 16)
    int TurretCols = 4;
    int TurretRows = 4;
    int MinTurrets = 16;
    int Turrets = 22;
    // spare rows round the block, tried after the middle ones (centre out): a
    // site holds when any MinTurrets of the (rows + spare) x cols slots reserve
    int TurretSpareRows = 2;
    // owner 2026-12-18 (systems/construction/lolcannon.as, alternate turret blocks): after
    // AltBlockAfterDenies searches in a row with turrets short and no site, a candidate whose
    // 4 x 6 block does not fit may take two full 2 x 4 blocks, else three full 2 x 3, anywhere
    // every turret can assist the cannon from (build distance less AltBlockReachMargin, not
    // behind the cannon), at most AltBlockTries blocks tried per shape; the storages then go
    // behind the cannon, AltStorageBackGap or more back, in a 2-wide strip of
    // Rows(storages, 2) + AltStorageSpareRows (2 x 5 for 7, 2 x 6 for Legion's 9), moved back
    // up to AltStorageBackSteps times. The first standard site found turns it off again.
    bool AltBlocks = true;
    int AltBlockAfterDenies = 3;
    float AltBlockReachMargin = 16.0f;
    int AltBlockTries = 40;
    int AltStorageSpareRows = 1;
    float AltStorageBackGap = 96.0f;
    int AltStorageBackSteps = 4;
    int TurretsAtOnce = 8;          // turret orders in flight at once (the crew helps the rest)
    // turrets first (owner 2026-10-28: two FRONT cannons went up with none): the
    // cannon is ordered only once TurretsBeforeCannon turrets stand, or every slot
    // still empty has failed three orders, or TurretWaitSeconds pass with no turret
    // crew at all. Turrets still short when it stands are finished by the turret
    // crews, as the storages are (StoreFinishSeconds).
    int TurretsBeforeCannon = 16;
    int TurretWaitSeconds = 300;
    int TurretMaxWaitSeconds = 900;  // the cannon is ordered after this long however few stand
    // owner 2026-12-16 (Swirly Rock: a Starfall went up with 0 of 9 storages): with a layout (TECH;
    // FRONT orders no storage before the frame, see StoreWork) the cannon is also ordered only once
    // FrameStores of its storages stand (StoresNeeded() if fewer), or FrameStoreMaxWaitSeconds pass.
    int FrameStores = 3;
    int FrameStoreMaxWaitSeconds = 900;
    // a turret slot given up after three orders came to nothing is tried again this often
    int TurretRetrySeconds = 120;
    // the block and the cannon's own footprint are held on FRONT sites too: each
    // reservation stays until its own order, so no storage, ally or other build of
    // ours lands on them while the turrets go up; one whose order came to nothing
    // is held again
    // a cannon order alive this long with no frame down is aborted and counts as failed
    int GunFrameSeconds = 300;
    float GunSiteRadius = 128.0f;   // all roles: bounded placement and nearby-frame adoption; associated frames are tracked by ID
    // FRONT: elmos between the cannon's footprint and its turret block / storage
    // strip (TECH 16). The engine's unpinned site search keeps the cannon's
    // block_map yard (48 elmos a side) clear of turrets and held slots.
    float FrontBlockGap = 64.0f;
    // a site whose turret block stands (TurretsBeforeCannon) moves back only after
    // this many cannon order failures, not BackOffAfter
    int BlockSiteFailures = 6;
    // advanced (hardened) energy storages, in a narrow strip two wide on the
    // other side of the cannon (armuwadves / coruwadves; legadvestore for the Starfall)
    int Storages = 7;               // owner 2026-10-27: + 1 for a margin of error
    int LegionStorages = 9;
    int StorageCols = 2;
    // spare rows round the strip; the storages never gate the site: the ones
    // that do not reserve are ordered at their spots unpinned
    int StorageSpareRows = 2;
    // storages still short when the cannon stands: the starter and storage crew
    // stay on them up to this long before every crew is released (0: release at once)
    int StoreFinishSeconds = 300;
    // a storage slot that does not reserve, or whose orders keep coming to nothing,
    // moves to the nearest free spot within this of the strip's centre
    float StoreSearchRadius = 400.0f;
    // owner 2026-11-24: a slot with no free spot within StoreSearchRadius keeps
    // searching in widening rings (nearest first) out to this before it is given up
    float StoreSearchMaxRadius = 1600.0f;
    // our advanced storages within this of the cannon count toward its storages,
    // wherever they went up (an unpinned FRONT order goes where native finds room)
    float StoreCountRadius = 900.0f;
    // owner 2026-11-13: the storage top-up. Once a cannon stands and its strip crew is
    // done or gave up, up to TopUpAtOnce of our T2 constructors keep ordering the
    // missing storages until StoresNeeded stand (counted within StoreCountRadius,
    // or the reach when further), however long it takes. Spots: a grid of storage
    // pitch round the cannon within the reach; score = distance + TopUpAheadPenalty x
    // elmos towards the enemy - TopUpPackBonus x pitch per storage beside it (a tidy
    // block behind and beside the cannon). The reach starts at TopUpFirstReach and
    // grows TopUpReachStep (to TopUpMaxReach) each time nothing reserves in it or an
    // order there puts no frame down in TopUpNoFrameSeconds or ends with nothing.
    bool StoreTopUp = true;
    int TopUpCheckSeconds = 5;
    int TopUpAtOnce = 2;
    float TopUpFirstReach = 600.0f;
    float TopUpReachStep = 160.0f;
    float TopUpMaxReach = 2400.0f;
    float TopUpAheadPenalty = 3.0f;
    float TopUpPackBonus = 0.6f;
    int TopUpNoFrameSeconds = 60;
    int TopUpProbes = 40;
    // the crews. One T2 air constructor orders the cannon; AirCrew air
    // constructors (T1 or T2) are taken off every other task, build the
    // turret block and then assist the cannon; StoreCrew T2 air constructors
    // build the storages, then assist. Our own air constructors are claimed
    // first, the rest ordered from our air plants (CrewRecruitBatch a round).
    // With no air plant that can make them, T2 ground constructors stand in.
    // GroundCrew T1 ground constructors (owner 2026-10-28: "a turret block with
    // t1 cons") build the turret block beside the air crew while it is short:
    // our own claimed first, the rest ordered from our T1 bot and vehicle labs.
    int AirCrew = 50;
    int StoreCrew = 5;
    int GroundCrew = 10;
    int CrewRecruitBatch = 10;
    int CrewOrderSeconds = 20;      // claims and recruit orders this often
    int StarterGraceSeconds = 60;   // no T2 air constructor by then: our own T2 ground constructors may start the cannon
    // owner 2026-12-16 (Swirly Rock: the storage crew stayed 0/5 with no Legion Advanced Aircraft Plant
    // until 28:00): with no finished plant of ours that makes a T2 air constructor, our own T2 ground
    // constructors (Advanced Construction Bots and Vehicles) fill the storage crew too, whatever the starter
    // seat holds (before: only while the starter seat was empty past StarterGraceSeconds).
    bool GroundStoreCrew = true;
    // owner 2026-12-05 (Swirly Rock 11-27): once the turrets are ready, any crew member able to
    // build the cannon orders it when the starter has not after StarterTakeoverSeconds, is more
    // than StarterFarElmos from the site, or is a ground stand-in and that member flies
    int StarterTakeoverSeconds = 20;
    // owner 2026-12-06 (Rosetta, AI 8): metal income under LowIncomeMetal and energy income under
    // LowIncomeEnergy, both for LowIncomeSeconds, abandons the program in any phase and releases
    // the whole crew to the constructor pool (the role's rebuild rules take them)
    bool LowIncomeAbandon = true;
    float LowIncomeMetal = 100.0f;
    float LowIncomeEnergy = 2000.0f;
    int LowIncomeSeconds = 10;
    // owner 2026-12-06: turrets ready, no cannon order or frame, and no crew member able to build
    // the cannon for this long - the program is given up and its crew released (0: off)
    int NoBuilderAbandonSeconds = 120;
    int NoBuilderRetrySeconds = 300;   // the next program no sooner than this after such an abandon
    float StarterFarElmos = 1500.0f;
    // owner 2026-12-05 (All That Glitters 11-27): a crew member with nothing to build waits at
    // the site's home side (StageBack towards home), sent there when it idles more than
    // StageRadius from the site or on unsafe ground (home if that point is unsafe too), at most
    // every StageMoveSeconds; turret/storage slots under enemy threat are held (no miss), and
    // SlotUnsafeMoveSeconds of that with no frame moves the site (crews walk home if none)
    float StageRadius = 600.0f;
    float StageBack = 400.0f;
    int StageMoveSeconds = 8;
    int SlotUnsafeMoveSeconds = 90;
    // firing: only the roster below, best tier first (CSuperTask::SetTargetTier),
    // the engine's own targeting otherwise (FireState)
    bool FireTiers = true;
    int FireState = 2;              // owner 2026-10-26: fire at will (0 hold, 1 return, 2 fire at will)
    int FireRetargetFrames = 60;
    // areas (owner 2026-10-27): roster targets in range grouped round the best one
    // left; an area ranks by its best tier, then its roster metal. Ragnarok and
    // Calamity fire at the top GunAreas in turn, GunAreaSeconds each; the Starfall
    // at the top StarfallAreas, StarfallShotsPerArea shots each; then the top again.
    // Scouting that changes the top area sends the gun back to it at once.
    float AreaRadius = 300.0f;
    int GunAreas = 6;
    int GunAreaSeconds = 30;        // owner 2026-10-28: 30 (was 20); the Starfall keeps StarfallShotsPerArea
    int StarfallAreas = 3;
    int StarfallShotsPerArea = 2;
    // dense nano fields (owner 2026-11-30, tier 7: "where the splash will kill more than 8
    // nanos"): an enemy nano turret is a target only where NanoFieldMin or more of them
    // (itself included) stand within the gun's radius below (CSuperTask::SetTierCluster).
    // The radius is the ground one shot or volley kills a T1 nano (560 hp) on: Ragnarok
    // 1625 dmg, AoE 135, edge 0.15 -> 47; Calamity 2000, AoE 157, edge 0.15 -> 59; the
    // Starfall's 63-shell salvo (600 dmg, AoE 256, edge 0.95, spray 500) covers far more.
    // A field packed on the 48-elmo grid puts 5 nanos within 59 and 9 only within 68, so
    // Ragnarok and Calamity strike fields only where nanos stand closer than that.
    int NanoFieldMin = 9;
    float NanoFieldRadiusRagnarok = 47.0f;
    float NanoFieldRadiusCalamity = 59.0f;
    float NanoFieldRadiusStarfall = 200.0f;
    // shields (owner 2026-11-20; CSuperTask::SetTierShields, TierTargeting.h ArcSpheres):
    // every enemy block shield known (seen, radar or a remembered image) is a sphere
    // of its radius (Keeper/Overseer/Soteria 550) at its position; a roster target
    // counts the spheres its shell's arc enters (the low arc for Ragnarok and
    // Calamity, the high one for the Starfall, from the muzzle). Behind ShieldMax or
    // more it falls ShieldTierPenalty tiers (below every live tier, above likely
    // killed). The top ShieldDwellAreas areas dwell by their aim's shields (the
    // lines below). ShieldChain: a downranked target that a lesser-protected roster
    // target's death blasts would kill makes that one worth its tier (blasts are not
    // stopped by shields). Owner 2026-12-14: a target whose arc is blocked by terrain is
    // in the chain too: a hittable neighbour whose death blasts would kill it takes its
    // tier and adds its metal (needs ShieldChain). ShieldMax 0: off.
    int ShieldMax = 7;
    int ShieldTierPenalty = 8;      // owner 2026-11-30: 8 tiers now (was 7)
    int ShieldDwellAreas = 3;
    bool ShieldChain = true;
    // muzzle heights over the gun's ground (s3o: armvulc flare 133, corbuzz spindle 118)
    float RagnarokMuzzle = 133.0f;
    float CalamityMuzzle = 118.0f;
    float StarfallMuzzle = 120.0f;
    // owner 2026-11-24: the engine measures a weapon's reach from its aim-from piece (the unit
    // script's AimFromWeapon), not the muzzle: armvulc spindle 115.7, corbuzz spindle 118.4,
    // legstarfall turretHeadingPivot 23.0 elmos over the base (s3o piece offsets). Fire and site
    // reach use these; ReachMargin elmos are kept inside the computed reach.
    float RagnarokAimHeight = 116.0f;
    float CalamityAimHeight = 118.0f;
    float StarfallAimHeight = 23.0f;
    float ReachMargin = 24.0f;
    // a roster target ordered this long with no shot while the gun has a shot's energy is struck
    // off for NoFireSkipSeconds (Starfall reload 14 s + windup 5 s); 0: off
    int NoFireSeconds = 45;
    int NoFireSkipSeconds = 300;
    // dwell lines: base + perShield x shields; seconds for Ragnarok and Calamity,
    // volleys for the Starfall; "Afus" for advanced fusions, "Other" for every other
    // roster def. Measured headless (tools/playtest/run_lolcannon_shield.py, BAR\lolshield-runs):
    // the time in which 90% of trials killed the target, at full energy.
    float RagnarokAfusBase = 40.0f;
    float RagnarokAfusPerShield = 16.0f;
    float RagnarokOtherBase = 40.0f;
    float RagnarokOtherPerShield = 16.0f;
    float CalamityAfusBase = 40.0f;
    float CalamityAfusPerShield = 16.0f;
    float CalamityOtherBase = 40.0f;
    float CalamityOtherPerShield = 16.0f;
    float StarfallAfusBase = 2.0f;
    float StarfallAfusPerShield = 1.0f;
    float StarfallOtherBase = 2.0f;
    float StarfallOtherPerShield = 1.0f;
    // scouting (owner 2026-10-27): at the first strike, then every ReScoutSeconds at
    // the gun's highest-rated area, AIR (TECH with no AIR on the map) flies this
    // package, spread over ReconSpread round the area and on to the far map edge
    int ReconT1Scouts = 10;
    int ReconRadarScouts = 3;
    float ReconSpread = 600.0f;
    int ReScoutSeconds = 120;
    // and at once (no more often than ReScoutMinSeconds) when the top area moves
    // further than ReconSpread from where the last package went
    int ReScoutMinSeconds = 60;
    // a cannon standing this long with no roster target in range (no strike, so no
    // first package) has the enemy spawn it was sited against scouted instead
    int BlindScoutSeconds = 60;
    // likely killed (owner 2026-11-12): a roster structure out of sight whose death
    // blast is BlastMinRadius (200; fusions 240, advanced fusions and advanced geos
    // 640) or more is watched on a ring of 8 ground points just outside its
    // footprint; when BlastMinPoints of them sank BlastDropElmos or more it is
    // likely killed (its own death crater), with every roster structure out of
    // sight that blast would kill. They fall BlastTierPenalty tiers (below every
    // live target, metal 0) until radar or LOS shows them again, and a scout
    // package goes to the blast (no more often than ReScoutMinSeconds).
    // BlastMinRadius 0: off. CSuperTask::SetTierBlastWatch, TierTargeting.h.
    float BlastMinRadius = 200.0f;
    float BlastDropElmos = 0.5f;    // the floor of the drop line
    // the drop line per def (owner 2026-11-12: from what the ground restore
    // measured): a ring point must sink BlastDropShare of what the engine's crater
    // formula says its def's ring should, over the map's hardness (TierTargeting.h
    // ExpectedRingDepth). Calibrated 2026-11-12 in BAR\blastkill-runs: an advanced
    // fusion's ring (192) sank 2.5 on Proving Grounds (hardness 350) and 4.4 on
    // Forge v2.3 (hardness 200); the bare formula gave 0.9 and 1.6, so x2.8 on both.
    // (The restore runs' 22-38 elmos on Forge were the bowl's deepest, several
    // advanced fusions together.) A cannon shell digs about a tenth of an advanced
    // fusion at its own centre. BlastDepthScale 0: the floor only.
    float BlastDepthScale = 2.8f;
    float BlastDropShare = 0.35f;
    int BlastMinPoints = 4;
    int BlastTierPenalty = 16;      // owner 2026-11-30: below tier 8 + a shield/arc penalty of 8 (was 10)
    // the cover (owner 2026-10-31): once the turrets, the storages and the cannon
    // stand, the same crews (none released) build ExtraShields of the side's shield
    // (Keeper armgate, Overseer corgate, Soteria legdeflector) just ahead of the
    // cannon, ExtraHeavyPorc of its heavy porc (Pulsar armanni, Bulwark cordoom,
    // Bastion legbastion) further ahead, towards the enemy start the cannon is
    // sited against, ExtraPorcSpread apart across the facing, and ExtraFlak T2 flak
    // (armflak, corflak, legflak) behind the cannon. The crews are released once
    // all of them stand, every slot is given up, or ExtrasFinishSeconds pass.
    bool Extras = true;
    int ExtraShields = 2;
    int ExtraHeavyPorc = 2;
    int ExtraFlak = 3;      // owner 2026-11-12: 3 T2 flak (was 1), 160 elmos apart
    int ExtraJammers = 1;   // owner 2026-11-18: a T2 jammer (Veil, Shroud, legajam) near the middle of the site
    float ExtraJammerReach = 320.0f;    // ... within this of that middle (the nearest free spot round it)
    // owner 2026-11-19: then, as the cover's final step (after the shields, heavy porc, flak and jammer stand or
    // are given up), the side's T2 tactical launcher (armemp / cortron / legperdition) within this of the same middle
    int ExtraLaunchers = 1;
    float ExtraLauncherReach = 480.0f;
    float ExtraShieldSpread = 320.0f;   // elmos between the two shields, across the facing
    float ExtraPorcAhead = 200.0f;      // elmos from the shields' front edge to the heavy porc
    float ExtraPorcSpread = 480.0f;     // elmos between the heavy porc, across the facing
    float ExtraCountRadius = 900.0f;    // our cover structures this near the cannon count, wherever they went up
    int ExtrasFinishSeconds = 900;
    // a blocked cover slot (allied buildings, terrain, or 3 failed orders) is re-picked
    // up to ExtraRepicks times, out to ExtraRepickRings rings of its def's pitch; the
    // shields stay within ExtraShieldReach of the cannon so they still cover it, the
    // heavy porc no further back than laid out (owner 2026-11-07)
    int ExtraRepicks = 2;
    int ExtraRepickRings = 8;
    float ExtraShieldReach = 420.0f;
    // site clearing (owner, 2026-11-18; systems/construction/lolcannon_clear.as): with no free
    // site, a candidate blocked only by structures of ours the crews may reclaim is cleared, the
    // allied SMRTBARbs asked for theirs, and tried again. Only while fewer than ClearMaxCannons
    // lolcannons stand on our ally team, and only for a site behind the front line: at least
    // ClearFrontMargin further from the enemy start it is sited against than the line drawn
    // ClearFrontShare of the way from that start to the allied start nearest it.
    // owner 2026-12-18: what may be reclaimed is exactly T3 unstick's list for the round
    // (T3Unstick::Clearable(name, round), settings/shared/t3_unstick.as), cleared T3-unstick style
    // (T3Unstick::EnqueueReclaim) for every cannon (ClearMaxCannons 99). The LRPC block uses the same.
    bool ClearSites = true;
    int ClearMaxCannons = 99;
    float ClearFrontShare = 0.5f;
    float ClearFrontMargin = 0.0f;
    int ClearProbes = 24;           // blocked candidates kept per search, nearest home first
    float ClearPreferElmos = 500.0f;   // a clearable site this much nearer home than the first free one is cleared and used instead
    bool ClearPreferOpen = true;    // owner 2026-12-16: an open site that passes is always preferred (ClearPreferElmos off)
    int ClearMaxBlockers = 40;      // structures of ours a site may be cleared of (owner 2026-12-16: 16 -> 40, walls and mexes)
    float ClearMaxMetal = 6000.0f;  // ... and their metal at most (4000 -> 6000)
    int ClearRoundSeconds = 120;    // a round's reclaims are given up after this
    int ClearMaxRounds = 4;         // rounds per cannon
    int ClearCrewPerBlocker = 3;    // crew members on one blocker's reclaim
    // Position rule (where, not what; owner 2026-11-18): T2 pop-up porc (Pit Bull, Scorpion, Chimera)
    // and heavy pop-up artillery (Rattlesnake, Persecutor, Eviscerator) go only ClearDeepMargin behind
    // our porc front line; the other porc and AA (T1 / T1.5 porc and AA, T2 flak, plasma batteries) need
    // Global::PorcFrontLine::BehindMargin (500) behind it (systems/world/porc_front_line.as); none on the
    // line itself (the furthest-forward defences alive 2+ min) is ever cleared
    float ClearDeepMargin = 1500.0f;
    array<string> ClearDeepKinds = { "armpb", "corvipe", "legapopupdef", "armamb", "cortoast", "legacluster" };
}
}
