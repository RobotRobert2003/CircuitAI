// Lolcannons (owner, 2026-10-21; reworked 2026-10-26): Ragnarok, Calamity, Starfall.
#include "../../global.as"
#include "../../task.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/math/lolcannon_math.as"
#include "lolcannon_scouts.as"
#include "lolcannon_clear.as"
#include "../world/land_route.as"
#include "site_safety.as"

/******************************************************************************

LOLCANNON

The three super cannons (armvulc Ragnarok, corbuzz Calamity, legstarfall
Starfall), "lolcannons", are built by FRONT and TECH only, and only through
this program (owner, 2026-10-26):

  gates   one cannon per entry of the role's gates, then one more every step
          metal/s past the last (owner 2026-10-27): TECH MetalIncomeGates (600)
          + ExtraCannonMetalStep (80), so 600, 680, 760, ...; FRONT
          FrontMetalIncomeGates (500) + FrontExtraCannonMetalStep (500), so
          500, 1000, 1500, ...; MaxCannons caps the count. Each also at
          MinEnergyIncome (5000) energy/s, as 10 s minima
          (Economy::GetMin*IncomeLast10s, so sustained over 10 s). A further
          cannon starts only while every earlier one stands.
  site    on rings round each enemy FRONT spawn (StartSpot role; every enemy
          spawn on a map without roles) that no earlier cannon was sited
          against, so the second covers a different spawn (TargetStarts),
          with the same blueprint, just inside the cannon's range
          (range - SiteRangeMarginMax .. range - SiteRangeMarginMin), the
          candidate nearest our base first, facing that start. The ground is
          measured the way TECH's layout measures its turret box (flat x
          buildable fraction, LayoutBoxMaxSlope) over the cannon, the turret
          block on one side and the storage strip on the other (FRONT keeps
          FrontBlockGap (64) of ground between them and the cannon, for the
          engine's own site search; TECH 16), and must hold
          the cannon's footprint and MinTurrets (16) turrets out of the block
          and its TurretSpareRows, centre out: each footprint is reserved
          through the layout reservations. The storages reserve where they can
          and never refuse a site; the rest are ordered at their spots.
          Further back (owner 2026-10-27): every BackOffAfter (3) failures for
          one cannon - a site search that found nothing, or a cannon order that
          put no frame down over GunMinTrySeconds (30) of orders - move the
          rings SiteBackStep (500)
          further out from the enemy start, past the cannon's reach if need be
          (no enemy start in range is allowed there), up to SiteBackLevels (6).
          When the cannon orders are what failed, the site moves at once (the
          crews stay); a rebuild on a done site that keeps failing gives the
          site up and the cannon is planned afresh. TECH
          keeps the reservations and pins its orders to them; FRONT runs no layout, so
          its orders go to the same spots unpinned: the cannon's, the turret
          block's and the storage strip's reservations are held (owner
          2026-10-28), each let go just before its own order and held again
          every 10 s while empty with no order, so no storage, ally or other
          build of ours lands on them while the turrets go up. An unpinned
          order may go up a little off its slot, so the turrets and storages
          are also counted round the block and the strip, wherever they
          stand: once there are as many as slots, nothing more is ordered
          (a live game put up 20+ storages per cannon). A cannon order alive GunFrameSeconds (300)
          with no frame down is aborted as a failure; a site whose turret
          block stands moves back only after BlockSiteFailures (6) of them.
          The engine drops a build order silently when the site has enemy
          threat on it or the builder cannot reach it, so the cannon is not
          ordered (logged "held back"); GunFrameSeconds of that is a failure.
          FRONT orders no storage before the cannon's frame is down (unpinned,
          one can land in the cannon's yard), and a starter within 400 of a
          45 s old order with no frame is given the order afresh once a minute.
  cover   (owner 2026-12-16) every candidate, for all three cannons, must be
          able to fire upon and hit CoverageStarts (2) enemy player starts, or
          1 start plus 1 scouted enemy AFUS cluster: within its height-aware
          reach and, for the Ragnarok and Calamity, a clear low arc, for the
          Starfall a clear high arc (Covers). Rings are also laid round the
          midpoint of every pair of enemy starts (PairCandidates). Back levels
          move the rings out only up to the reach (BackFor), so "further back"
          only ever chooses among passing candidates; with none, no cannon is
          ordered and the search retries in 30 s. Hazardous candidates (enemy
          heavy porc, long-range plasma, our structures being lost) are
          refused (HazardAt). A passing site blocked only by kinds T3 unstick
          may reclaim is cleared (lolcannon_clear.as). With a layout (TECH)
          the cannon waits for FrameStores (3) storages too, and T2 ground
          constructors fill the storage crew with no T2 air plant.
  porc    (owner 2026-11-15) no candidate whose cannon spot, cannon footprint
          corners, turret slots or storage slots lie within the height-aware
          reach (aiBattle.EnemyStaticCovering) + SitePorcMargin (120) of a seen
          or ghost enemy armed structure of flat range up to SitePorcMaxRange
          (2000): Bastion, Pulsar, Bulwark and the like. Such candidates do not
          count toward SiteProbes. While the cannon goes up the whole layout is
          checked every SitePorcCheckSeconds (1); porc scouted onto it moves the
          site in the same tick, abandoning a frame already down while it is
          under CannonKeepProgress (50%) built.
  losses  (owner 2026-11-15) while the cannon goes up, deaths of crew members
          and of our turrets, storages and cannon frame within CasualtyRadius
          (1200) of the site are counted over CasualtyWindowSeconds (60) (main
          AiUnitDestroyed -> Destroyed). CasualtyLimit (8) of them, or turret
          losses of half the most turrets that stood (at least 2), abandon the
          site ("site (x, z) abandoned" + a REPORT line): the area is barred for
          SiteBarSeconds (90) within SiteBarRadius (1500), every order and
          repair there is aborted, the unfinished frame included, and a new
          site is planned at once with the same crews (released only when no
          site is found; the search is retried every 30 s as before).
  crews   taken off every other task (Builder AiMakeTask asks here first):
            starter  one T2 air constructor: orders the cannon once
                     TurretsBeforeCannon (16) turrets stand (owner
                     2026-10-28: two FRONT cannons went up with none), or
                     TurretWaitSeconds (300) pass with no turret crew at all,
                     or TurretMaxWaitSeconds (900) in any case; turrets
                     meanwhile. A slot given up after three orders is tried
                     again every TurretRetrySeconds (120);
            air      AirCrew (50) air constructors, T1 or T2: build the
                     Turrets (22) of the TurretCols x TurretRows (4x4)
                     block and its spare rows, then assist;
            T1 ground GroundCrew (10) T1 bot or vehicle constructors
                     (owner 2026-10-28), while the block is short: the same
                     as the air crew; ordered from our T1 ground labs, so a
                     FRONT with no air plant still builds its block;
            store    StoreCrew (5) T2 air constructors: build the storages
                     (7 armuwadves / coruwadves, 9 legadvestore for the
                     Starfall) as a strip StorageCols (2) wide, then assist.
                     A storage slot that does not reserve, or whose orders
                     keep failing, moves to the nearest free spot round the
                     strip, ring by ring out to StoreSearchMaxRadius, off the
                     turret block and off every other storage slot.
          Our own finished air constructors are claimed first, new ones as
          they come out; the rest are ordered from our air plants,
          CrewRecruitBatch every CrewOrderSeconds. With no plant that makes a
          T2 air constructor, T2 ground constructors stand in for the starter
          and storage crews.
  done    the turret crews first finish any turrets still short, the starter
          and storage crew any storages, up to StoreFinishSeconds; then
  cover   (owner 2026-10-31) the same crews, none released, build
          ExtraShields (2) of the side's shield (armgate / corgate /
          legdeflector) just ahead of the cannon, ExtraHeavyPorc (2) of its
          heavy porc (armanni Pulsar / cordoom Bulwark / legbastion Bastion)
          ExtraPorcAhead (200) further towards the enemy start the cannon is
          sited against, ExtraPorcSpread (480) apart across the facing, and
          ExtraFlak (3) T2 flak (armflak / corflak / legflak) behind the
          cannon, and (owner 2026-11-18) ExtraJammers (1) T2 jammer (armveil
          Veil / corshroud Shroud / legajam) near the middle of the site (the
          cannon, its turret block and its storage strip), within
          ExtraJammerReach of it; then, last (owner 2026-11-19), once all of
          those stand or are given up, ExtraLaunchers (1) T2 tactical launcher
          (armemp Paralyzer / cortron Catalyst / legperdition Perdition) within
          ExtraLauncherReach of the same middle. Each slot reserves the nearest free spot round its place;
          T2 constructors order, the rest help the frames. Once all stand
          (or each short slot failed three orders, or no crew member can
          build them, or ExtrasFinishSeconds (900) pass) the crews are
          released and the cannon's fire is tiered (below). A lost cannon is
          rebuilt on its own site (its missing cover with it).
  fire    Military::AiMakeTask hands each lolcannon's CSuperTask the roster
          below and sets FireState (2, fire at will, owner 2026-10-26; kept
          once a minute); a roster target in range is ordered, best tier first:
            1 advanced fusions, advanced geothermals
            2 fusions, land and naval (owner 2026-11-19: above the heavy porc);
              geothermals, land and offshore (owner 2026-11-30)
            3 Pulsar, Bulwark, Bastion
            4 Keeper, Overseer, Soteria; anti-nukes (Citadel, Prevailer,
              Aegis, Rampart); Prude, Cerberus (owner 2026-11-30)
            5 commanders, advanced energy converters
            6 T3 units (what a gantry builds)
            7 T2 factories of every kind (a factory that builds a T2
              constructor); dense nano fields (owner 2026-11-30): a nano
              turret counts only where NanoFieldMin (9) or more of them stand
              within the gun's NanoField*Radius, the ground one volley kills
              them on (CSuperTask::SetTierCluster)
            8 T1 porc, T1 economy, T2 porc (owner 2026-11-30: was tier 6)
          Porc is any armed structure that is not a super weapon; T1 is what a
          T1 constructor or commander can build, T2 what only a T2
          constructor can. Native picks the best tier in range, keeps its
          target inside a tier, else the dearest (CSuperTask::UpdateTiered).
          Areas (owner 2026-10-27): the roster targets in range are grouped
          into areas of AreaRadius (300) round the best target left; an area
          ranks by its best tier, then by its roster metal, and is fired at
          its best target. Ragnarok and Calamity work down the top GunAreas
          (6), GunAreaSeconds (30) on each; the Starfall the top
          StarfallAreas (3), StarfallShotsPerArea (2) shots on each; then back
          to the top. Scouting that changes the top area (its best target
          gone, or a better one found) sends the gun back to the top at once
          (CSuperTask::SetTierRotation; TierTargeting.h).
          Likely killed (owner 2026-11-12): a fusion, advanced fusion or
          advanced geo on the roster that is out of sight is watched on a ring
          of ground just outside its footprint; when its own death crater
          sinks that ring (BlastMinPoints of 8 points by BlastDropElmos) it is
          marked likely killed, with every roster structure out of sight its
          death blast would kill, and they fall BlastTierPenalty tiers (metal
          0) until radar or LOS shows them again. Each new blast sends a scout
          package there (ScoutAreas). CSuperTask::SetTierBlastWatch.
  scouts  the first strike asks the allied AIR for ReconT1Scouts (10) T1
          scouts and ReconRadarScouts (3) radar planes at the strike, spread
          over ReconSpread (600) round it and on to the far map edge; every
          ReScoutSeconds (120) after, the same at the gun's current
          highest-rated area, and at once (at most every ReScoutMinSeconds,
          60) when that area moves further than ReconSpread from the last.
          A cannon that stands BlindScoutSeconds (60) knowing no roster
          target in range has the enemy spawn it was sited against scouted
          instead (again whenever a re-scout is due and none knows one).
          With no AIR on the map TECH builds and flies the package itself
          (team/lolcannon_recon.as, lolcannon_scouts.as).

Every other path is closed: each cannon def's maxThisUnit is held at its count
(every native path - the porc chain's slot 21, AIR's chain, the C++ super
weapon - checks IsAvailable), and any construction task for a cannon that this
program did not order is aborted (AiTaskAdded, then the next tick), whatever
created it. TECH's super cluster and Builder::EnqueueLRPCHeavy defer to this.

Cost: Tick once a second: three cap writes and, while building, a few
FindOwnNear lookups. The crew scan walks our units every CrewOrderSeconds while
a crew is short. The site search runs once per cannon (retried every 30 s on
failure): at most SiteProbes ground scores and reservation tries out of
starts x rings x SiteAngles candidates. The roster is built once a game: one
pass over the defs, CanBuild per constructor def x structure.

******************************************************************************/
namespace LolCannon {

    const int IDLE = 0, BUILD = 1, STORES = 2;   // STORES: the cannon stands, its storage crew finishes the strip
    const int EXTRAS = 3;            // EXTRAS: all stand; the same crews build the cover (shields, heavy porc, flak)
    const int CLEAR = 4;             // CLEAR (owner 2026-11-18): the crews reclaim a blocked site's T1 eco/porc/AA first (lolcannon_clear.as)
    const int STARTER = 0, AIR = 1, STORE = 2, GROUND = 3;   // GROUND: the T1 ground turret crew
    const array<string> CANNONS = { "armvulc", "corbuzz", "legstarfall" };
    const array<string> T2_GROUND = { "armack", "armacv", "corack", "coracv", "legack", "legacv" };
    const array<string> T1_GROUND = { "armck", "armcv", "corck", "corcv", "legck", "legcv" };
    // the cover, armada / cortex / legion: Keeper, Overseer, Soteria; Pulsar, Bulwark, Bastion; T2 flak
    const array<string> SHIELDS = { "armgate", "corgate", "legdeflector" };
    const array<string> HEAVY_PORC = { "armanni", "cordoom", "legbastion" };
    const array<string> T2_FLAK = { "armflak", "corflak", "legflak" };
    // owner 2026-11-18: a T2 jammer (Veil / Shroud / Legion's T2 jammer) near the middle of the cannon's site
    const array<string> T2_JAMMERS = { "armveil", "corshroud", "legajam" };
    // owner 2026-11-19: the side's T2 tactical launcher (Paralyzer / Catalyst / Perdition) as the cover's last step
    const array<string> T2_LAUNCHERS = { "armemp", "cortron", "legperdition" };
    const int COVER_GROUPS = 5;      // the cover: 0 shields, 1 heavy porc, 2 T2 flak, 3 T2 jammer, 4 T2 tactical launcher
    const int LAUNCHER = 4;

    int phase = IDLE;
    int built = 0;                   // cannons finished by the program (the gate index)
    bool rebuild = false;            // this BUILD restores a lost cannon on a done site
    int started = -1;
    bool ordering = false;
    array<IUnitTask@> pendingAbort;
    array<IUnitTask@> mine;

    // the crews
    dictionary crewOf;               // unit id -> STARTER / AIR / STORE / GROUND
    array<int> crewCount = { 0, 0, 0, 0 };
    array<IUnitTask@> recruitsT2;    // starter and storage crew orders in flight
    array<IUnitTask@> recruitsAir;   // air crew orders in flight
    array<IUnitTask@> recruitsGround;   // T1 ground crew orders in flight
    bool turretsOpen = true;         // a turret slot is still neither standing nor given up (Advance, once a second)
    dictionary orphanHand;           // "<list>:<slot>" -> times its unworked order was handed out
    dictionary orphanSince;          // "<list>:<slot>" -> frame of that order's first hand-out
    dictionary groundLabs;           // lab id -> true: labs given a T2 ground stand-in order
    int nextCrewOrder = 0;

    // the site
    AIFloat3 site(-1.0f, 0.0f, -1.0f);
    int facing = 0;
    int gunRes = -1;
    IUnitTask@ gunTask;
    int gunUnitId = -1;             // associated task target; never a borrowed unit handle across ticks
    AIFloat3 blockCentre(-1.0f, 0.0f, -1.0f);
    AIFloat3 stripCentre(-1.0f, 0.0f, -1.0f);
    array<AIFloat3> turretPos;
    array<int> turretRes;
    array<IUnitTask@> turretTask;
    array<int> turretMiss;           // orders that came to nothing per slot
    array<AIFloat3> storePos;
    array<int> storeRes;
    array<IUnitTask@> storeTask;
    array<int> storeMiss;
    array<bool> storeDead;           // slots no free spot near the strip was found for
    array<AIFloat3> doneSites;       // the site of every cannon built, for a rebuild
    array<int> doneFacings;
    array<AIFloat3> doneTargets;     // the enemy spawn each finished cannon was sited against
    AIFloat3 siteTarget(-1.0f, 0.0f, -1.0f);   // ... and the one the current site is against
    int nextFireCheck = 0;
    // further back (owner 2026-10-27)
    int fails = 0;                   // failed site searches and cannon orders for this cannon
    int siteLevel = 0;               // the back-off level the current site was found at
    bool moveBack = false;           // the cannon orders failed BackOffAfter times: Advance moves the site
    int nextGunTry = 0;
    int gunOrderedAt = -1;           // the frame the current cannon order was given
    int gunTryFrom = -1;             // the frame the current try (orders with no frame yet) began, -1 none
    int quickEnds = 0;               // orders of this try that ended with no frame
    int unsafeFrom = -1;             // the frame the site was first found unsafe for an order, -1 safe
    int nextUnsafeLog = 0;
    int nextPorcCheck = 0;           // owner 2026-11-15: next height-aware enemy porc check of an unframed site
    bool casualtyMove = false;       // owner 2026-11-18: this MoveBack follows a casualty abandon (released crews go home)
    bool forceMove = false;          // owner 2026-11-15: MoveBack may abandon an unfinished frame (porc under CannonKeepProgress, casualties)
    // owner 2026-11-15: losses round the site while the cannon goes up (Destroyed), and barred areas
    array<int> lossFrame, lossKind;  // kind: 0 crew, 1 turret, 2 storage, 3 cannon frame
    array<AIFloat3> lossPos;
    int peakTurrets = 0;             // the most turrets that stood round the block on this site
    int lastRemovedCrew = -1;        // UnitRemoved runs before AiUnitDestroyed and forgets the crew member
    array<AIFloat3> barPos;          // abandoned sites: no new site within SiteBarRadius until barUntil
    array<int> barUntil;
    array<AIFloat3> badStoreSpots;   // storage spots whose orders kept failing: not chosen again
    array<AIFloat3> failedSites;     // sites this cannon moved back from: later searches keep SiteAvoidRadius off them
    // owner 2026-12-15: a site given up is replaced only by one nearer home (SiteSafety::StepBackElmos), and
    // the crews wait at home until a moved (or fought-over) site is safe
    float stepCap = -1.0f;           // no site further from home than this (-1 none); reset per cannon
    int stepCapFrame = -1;           // frame stepCap was last set (lifted StepCapResetSeconds later)
    SiteSafety::Hold hold;

    // the fire roster: def id -> tier 1..8, 0 none
    array<int> tierByDef;
    bool rosterReady = false;

    // the report (owner, 2026-10-26): "[LolCannon] REPORT" lines for the playtest analysis
    int orderFrame = -1;             // the cannon's first order
    int frameFrame = -1;             // its nanoframe first seen
    array<int> watchIds;             // finished cannons whose first target is not yet logged
    array<int> watchSince;

    int nextTick = 0;
    int nextPlan = 0;
    int nextGateLog = 0;
    int storesUntil = 0;
    int nextStoreFix = 0;
    int nextLog = 0;
    int nextTurretWaitLog = 0;
    int nextHold = 0;
    int nextTurretRetry = 0;
    int nextGunHoldLog = 0;
    int nanosNear = 0, nanosNearAll = 0, storesNear = 0, storesNearAll = 0;   // CountSite
    // the cover (owner 2026-10-31): group 0 shields, 1 heavy porc, 2 T2 flak
    array<array<AIFloat3>> extraPos(COVER_GROUPS);
    array<array<int>> extraRes(COVER_GROUPS);
    array<array<IUnitTask@>> extraTask(COVER_GROUPS);
    array<array<int>> extraMiss(COVER_GROUPS);
    array<array<AIFloat3>> extraBase(COVER_GROUPS), extraSide(COVER_GROUPS), extraAlong(COVER_GROUPS);   // each slot's laid-out spot and axes, for a re-pick
    array<array<bool>> extraAhead(COVER_GROUPS);
    array<array<int>> extraRepicks(COVER_GROUPS);
    array<AIFloat3> badExtraSpots;
    AIFloat3 extraFwd(0.0f, 0.0f, 1.0f);   // the line to the enemy start the cover is laid along
    int nextExtraFix = 0;
    int nextCoverClaim = 0;
    int extrasStarted = 0, extrasUntil = 0, nextExtrasLog = 0;
    int blockFails = 0;              // cannon order failures on a site whose turret block stands
    // owner 2026-11-11: the next cannon waits NextCannonDelaySeconds after a program ends
    int lastProgramEnd = -1;         // the frame the last program (cover included) ended, -1 none
    // owner 2026-11-11: a lost cannon's cratered ground is restored before the rebuild
    int nextRestoreAsk = 0;
    int restoreHoldFrom = -1;        // the frame the cannon order was first held for cratered ground, -1 none
    int nextRestoreLog = 0;
    // owner 2026-11-12: the cover is laid out the moment the cannon stands, not after the strip
    bool coverPlaced = false;
    // owner 2026-11-13: the storage top-up (Smolders, TECH team 11: the Starfall stood
    // with 4 of 9 storages, the strip reached 8 and the crew gave up after 300 s; the
    // 9th was never built). Per done site its turret block centre and search reach.
    array<AIFloat3> doneBlocks;
    array<float> topReach;
    array<int> topCrew;              // T2 constructors on the top-up (unit ids)
    array<IUnitTask@> topTask;       // top-up storage orders in flight
    array<AIFloat3> topSpot;         // ... their spots
    array<int> topSince;             // ... the frame each was ordered
    int topSite = -1;                // the done site being topped up, -1 none
    int nextTopUp = 0, nextTopLog = 0;

    bool Enabled() { return Global::LolCannon::Enabled; }
    bool RoleMay() { return Global::AISettings::Role == AiRole::FRONT || Global::AISettings::Role == AiRole::TECH; }
    bool IsCannon(const string &in name) { return CANNONS.find(name) >= 0; }
    string Side() { return Global::AISettings::Side; }
    string Key(int id) { return "" + id; }
    int CrewKind(int id)
    {
        int64 kind = -1;
        return crewOf.get(Key(id), kind) ? int(kind) : -1;
    }

    CCircuitDef@ Gun() { return ai.GetCircuitDef(UnitHelpers::GetLRPCHeavyNameForSide(Side())); }
    CCircuitDef@ Store()
    {
        const string s = Side();
        return ai.GetCircuitDef(s == "legion" ? "legadvestore" : (s == "cortex" ? "coruwadves" : "armuwadves"));
    }
    int StoresNeeded() { return (Side() == "legion") ? Global::LolCannon::LegionStorages : Global::LolCannon::Storages; }
    CCircuitDef@ Nano() { return ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Side())); }
    // The cover's defs: 0 the shield, 1 the heavy porc, 2 the T2 flak.
    CCircuitDef@ ExtraDef(int g)
    {
        const string s = Side();
        const int i = (s == "legion") ? 2 : (s == "cortex" ? 1 : 0);
        if (g == 0) return ai.GetCircuitDef(SHIELDS[i]);
        if (g == 1) return ai.GetCircuitDef(HEAVY_PORC[i]);
        if (g == 2) return ai.GetCircuitDef(T2_FLAK[i]);
        if (g == 3) return ai.GetCircuitDef(T2_JAMMERS[i]);
        return ai.GetCircuitDef(T2_LAUNCHERS[i]);
    }
    int ExtraWanted(int g)
    {
        if (g == 0) return AiMax(0, Global::LolCannon::ExtraShields);
        if (g == 1) return AiMax(0, Global::LolCannon::ExtraHeavyPorc);
        if (g == 2) return AiMax(0, Global::LolCannon::ExtraFlak);
        if (g == 3) return AiMax(0, Global::LolCannon::ExtraJammers);
        return AiMax(0, Global::LolCannon::ExtraLaunchers);
    }
    string ExtraWhat(int g) { return g == 0 ? "shield" : (g == 1 ? "heavy porc" : (g == 2 ? "T2 flak" : (g == 3 ? "T2 jammer" : "T2 tactical launcher"))); }
    bool ExtrasOn()
    {
        return Global::LolCannon::Extras && ExtraWanted(0) + ExtraWanted(1) + ExtraWanted(2) + ExtraWanted(3) + ExtraWanted(4) > 0;
    }
    bool IsT2Air(const string &in n) { return n == "armaca" || n == "coraca" || n == "legaca"; }
    bool IsT1Air(const string &in n) { return n == "armca" || n == "corca" || n == "legca"; }

    bool Gates(string &out why)
    {
        const float m = Economy::GetMinMetalIncomeLast10s(), e = Economy::GetMinEnergyIncomeLast10s();
        const int secs = ai.frame / SECOND;
        const array<float>@ gates = GateList();
        const int gate = int(Gate());
        // owner 2026-11-11: a further cannon only NextCannonDelaySeconds after the last program
        // (the cannon, its turrets, storages and cover, or their retries given up) ended
        const int sinceEnd = (lastProgramEnd < 0) ? -1 : (ai.frame - lastProgramEnd) / SECOND;
        const bool waited = built == 0 || lastProgramEnd < 0 || sinceEnd >= Global::LolCannon::NextCannonDelaySeconds;
        why = "cannon " + (built + 1) + ": metal " + int(m) + "/" + gate + ", energy " + int(e) + "/"
            + int(Global::LolCannon::MinEnergyIncome) + " (10 s minima)"
            + (built > 0 && lastProgramEnd >= 0 ? ", " + sinceEnd + "/" + Global::LolCannon::NextCannonDelaySeconds + " s since cannon " + built + "'s program ended" : "");
        return Economy::IncomeWindowReady() && secs >= Global::LolCannon::MinGameSeconds && MoreCannons() && waited
            && LolCannonMath::GateOpen(built, m, e, gates, Global::LolCannon::MinEnergyIncome, GateStep());
    }

    // Public (owner 2026-11-11, for the LRPC block): cannons finished by this AI's
    // program, and the enemy starts they were sited against.
    int Built() { return built; }
    bool TargetedStart(const AIFloat3 &in p) { return Targeted(p); }
    // Public (owner 2026-12-14, for the LRPC block): n cannons stand and the program that built the
    // last of them (storages and cover included) has ended; the program is idle.
    bool ProgramOverAfter(int n) { return n > 0 && built >= n && lastProgramEnd >= 0 && phase == IDLE; }

    // The program ended (cover included): the next cannon's delay counts from here.
    void ProgramEnded()
    {
        lastProgramEnd = ai.frame;
        restoreHoldFrom = -1;
        phase = IDLE;
        nextPlan = ai.frame + 30 * SECOND;
    }

    // The role's metal gates (owner 2026-10-27: TECH from 600 every 80, FRONT every 500).
    bool IsFront() { return Global::AISettings::Role == AiRole::FRONT; }
    array<float>@ GateList() { return IsFront() ? @Global::LolCannon::FrontMetalIncomeGates : @Global::LolCannon::MetalIncomeGates; }
    float GateStep() { return IsFront() ? Global::LolCannon::FrontExtraCannonMetalStep : Global::LolCannon::ExtraCannonMetalStep; }

    // The next cannon's metal gate, -1 none.
    float Gate()
    {
        return LolCannonMath::GateFor(built, GateList(), GateStep());
    }

    bool MoreCannons()
    {
        return Gate() >= 0.0f && (Global::LolCannon::MaxCannons <= 0 || built < Global::LolCannon::MaxCannons);
    }

    // Public (owner 2026-12-15): the program's crews are clearing a site (LolCannonClear is ours)
    bool Clearing() { return phase == CLEAR; }

    int Level()
    {
        return LolCannonMath::BackLevel(fails, Global::LolCannon::BackOffAfter, Global::LolCannon::SiteBackLevels);
    }

    // ---------------------------------------------------------------- the lock

    void Lock()
    {
        for (uint i = 0; i < CANNONS.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(CANNONS[i]);
            if (d !is null && d.maxThisUnit != d.count) d.maxThisUnit = d.count;
        }
    }

    // Public: a lolcannon crew member (other systems leave these alone), one released
    // from a site abandoned for its casualties on its way home, or a storage top-up builder.
    bool IsCrew(int id) { return (phase != IDLE && CrewKind(id) >= 0) || IsEvacuating(id) || topCrew.find(id) >= 0; }

    // ---------------------------------------------------------------- the walk home (owner 2026-11-18)

    // Stronghold 11-18, TECH team 8: the site (2184, 2728) was abandoned at 34:18 for its
    // casualties, no other site was found and the 55 crew were released where they hovered:
    // their aborted orders left them idle at the unsafe site, and native kept them there.
    // A crew released after a casualty abandon now flies home on an explicit move (a held wait
    // plus CmdMoveTo, re-issued every 8 s; the front_recovery.as WalkHome pattern) and goes back
    // to the normal constructor pool once within EvacHomeRadius of home, or after EvacSeconds.
    // A new program may claim it on the way. At most the crew count (~60) of entries.
    array<int> evacIds;
    array<IUnitTask@> evacTask;
    array<int> evacEnd;
    array<int> evacMove;
    AIFloat3 evacFrom(-1.0f, 0.0f, -1.0f);
    int evacHome = 0;                // reached home since the last summary line
    int evacTimeout = 0;
    int evacClaimed = 0;             // taken by a new lolcannon program on the way
    int evacLost = 0;                // died or left us on the way

    bool IsEvacuating(int id) { return evacIds.find(id) >= 0; }

    void EvacForget(uint i, bool abortWait)
    {
        IUnitTask@ w = evacTask[i];
        evacIds.removeAt(i); evacTask.removeAt(i); evacEnd.removeAt(i); evacMove.removeAt(i);
        if (abortWait && w !is null && !w.IsDead()) aiBuilderMgr.AbortTask(w);
    }

    void EvacDrop(int id)
    {
        const int i = evacIds.find(id);
        if (i >= 0) EvacForget(uint(i), false);
    }

    IUnitTask@ EvacWalk(uint i)
    {
        IUnitTask@ w = aiBuilderMgr.Enqueue(TaskB::Wait(20 * SECOND));
        if (w is null) return null;
        @evacTask[i] = w;
        evacMove[i] = -1;   // the move goes out on the next Tick, once the wait is its task
        return w;
    }

    // Before ReleaseCrew, after a casualty abandon: every crew member alive leaves for home.
    void EvacuateCrew(const AIFloat3 &in from)
    {
        if (!Global::LolCannon::EvacuateOnAbandon) return;
        evacFrom = from;
        array<string>@ keys = crewOf.getKeys();
        int sent = 0;
        for (uint k = 0; k < keys.length(); ++k) {
            const int id = parseInt(keys[k]);
            CCircuitUnit@ u = ai.GetTeamUnit(id);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || IsEvacuating(id)) continue;
            if (u.task !is null && !u.task.IsDead() && u.task.GetType() == int(Task::Type::PLAYER)) continue;
            evacIds.insertLast(id); evacTask.insertLast(null);
            evacEnd.insertLast(ai.frame + Global::LolCannon::EvacSeconds * SECOND); evacMove.insertLast(-1);
            IUnitTask@ w = EvacWalk(evacIds.length() - 1);
            if (w !is null) aiBuilderMgr.AssignTask(u, w);
            ++sent;
        }
        GenericHelpers::LogUtil("[LolCannon] " + sent + " crew sent home from the abandoned site (" + int(from.x) + ", " + int(from.z)
            + "); each rejoins the constructor pool within " + int(Global::LolCannon::EvacHomeRadius) + " of home or after "
            + Global::LolCannon::EvacSeconds + " s", 1);
    }

    // Builder AiMakeTask, asked first: an evacuating crew member keeps its walk home.
    IUnitTask@ EvacWork(CCircuitUnit@ u)
    {
        if (u is null || evacIds.length() == 0) return null;
        const int i = evacIds.find(u.id);
        if (i < 0) return null;
        if (evacTask[i] !is null && !evacTask[i].IsDead() && u.task is evacTask[i]) return evacTask[i];
        return EvacWalk(uint(i));   // its wait ran out (20 s) or was taken from it: a new one
    }

    // Once a second (Tick): moves re-issued, arrivals and timeouts back to the pool.
    void EvacTick()
    {
        if (evacIds.length() == 0 && evacHome + evacTimeout + evacClaimed + evacLost == 0) return;
        const AIFloat3 home = Home();
        const float r = Global::LolCannon::EvacHomeRadius;
        for (int i = int(evacIds.length()) - 1; i >= 0; --i) {
            CCircuitUnit@ u = ai.GetTeamUnit(evacIds[i]);
            if (u is null) { ++evacLost; EvacForget(uint(i), false); continue; }
            const bool arrived = MapHelpers::SqDist(u.GetPos(ai.frame), home) <= r * r;
            if (arrived || ai.frame >= evacEnd[i]) {
                if (arrived) ++evacHome; else ++evacTimeout;
                // its wait is aborted: idle, and native (or any program) hands it its next job
                EvacForget(uint(i), u.task is evacTask[i]);
                continue;
            }
            if (u.task is null || u.task.IsDead() || u.task !is evacTask[i]) continue;   // re-asked: EvacWork gives it a new walk
            if (evacMove[i] < 0 || ai.frame - evacMove[i] >= 8 * SECOND) { u.CmdMoveTo(home); evacMove[i] = ai.frame; }
        }
        if (evacIds.length() == 0 && evacHome + evacTimeout + evacClaimed + evacLost > 0) {
            GenericHelpers::LogUtil("[LolCannon] the walk home from (" + int(evacFrom.x) + ", " + int(evacFrom.z) + ") is over: "
                + evacHome + " reached home, " + evacTimeout + " timed out (both back in the constructor pool), "
                + evacClaimed + " taken by the next cannon site, " + evacLost + " lost", 1);
            evacHome = 0; evacTimeout = 0; evacClaimed = 0; evacLost = 0;
        }
    }

    // The starter taken off its cannon order by another system (c18e812e test:
    // FRONT's mex upgrades pulled it as a "helper" of the shared order, for up to
    // 15 min): handed the order back while it stands with no frame. Every 5 s.
    int nextTakeBack = 0;
    void TakeBackStarter()
    {
        if (ai.frame < nextTakeBack || phase != BUILD || gunTask is null || gunTask.IsDead()) return;
        nextTakeBack = ai.frame + 5 * SECOND;
        if (Gun() is null || ProjectGun() !is null) return;
        ProbeOrder();
        array<string>@ keys = crewOf.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            if (CrewKind(parseInt(keys[i])) != STARTER) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null) continue;
            if (u.task is gunTask) {
                NudgeStarter(u);
                continue;
            }
            IUnitTask@ t = u.task;
            if (t !is null && Mine(t)) continue;   // on a turret or storage of ours
            string unsafe;
            if (!SiteSafe(u, unsafe)) continue;   // the engine would drop it straight off the order again
            GenericHelpers::LogUtil("[LolCannon] starter " + u.circuitDef.GetName() + " " + u.id + " taken back to its cannon order", 1);
            aiBuilderMgr.AssignTask(u, gunTask);
        }
    }

    // Diagnostic (fix 5 test: FRONT orders on safe, reachable sites still put no
    // frame down for 300-1264 s): every 30 s while the order stands with no
    // frame, who is on it, whether the engine found it a build position, and
    // where each starter is and what it does.
    int nextProbe = 0;
    void ProbeOrder()
    {
        if (ai.frame < nextProbe || ai.frame - gunOrderedAt < 20 * SECOND) return;
        nextProbe = ai.frame + 30 * SECOND;
        IBuilderTask@ bt = cast<IBuilderTask>(gunTask);
        array<CCircuitUnit@>@ on = gunTask.GetUnits();
        string s = "[LolCannon] probe: cannon order at (" + int(site.x) + ", " + int(site.z) + ") stands "
            + ((ai.frame - gunOrderedAt) / SECOND) + " s, " + on.length() + " unit(s) on it";
        for (uint i = 0; i < on.length(); ++i) s += (i == 0 ? " [" : ", ") + on[i].circuitDef.GetName() + " " + on[i].id;
        if (on.length() > 0) s += "]";
        if (bt !is null) {
            const AIFloat3 bp = bt.GetBuildPos();
            s += bp.x < 0.0f ? ", no build position" : ", build position (" + int(bp.x) + ", " + int(bp.z) + ") " + int(bp.distance2D(site)) + " off the site";
        }
        array<string>@ keys = crewOf.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            if (CrewKind(parseInt(keys[i])) != STARTER) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null) continue;
            IUnitTask@ t = u.task;
            IBuilderTask@ ut = cast<IBuilderTask>(t);
            s += "; starter " + u.circuitDef.GetName() + " " + u.id + " " + int(u.GetPos(ai.frame).distance2D(site)) + " from the site, "
                + (t is null ? "no task" : (t is gunTask ? "on the order" : "task type " + t.GetType()
                + (ut is null ? "" : " build " + ut.GetBuildType() + (ut.buildDef is null ? "" : " " + ut.buildDef.GetName()))
                + (Mine(t) ? " (ours)" : "")));
        }
        GenericHelpers::LogUtil(s, 1);
    }

    // A starter on the order near the site with no frame for a while had never
    // been given the build command (fix 8 replay: T13's moved round the site and
    // repaired other units for minutes, 135-182 from it). Taken off for a moment;
    // TakeBackStarter hands it the order again, which starts it afresh.
    int nextNudge = 0;
    void NudgeStarter(CCircuitUnit@ u)
    {
        if (ai.frame < nextNudge || ai.frame - gunOrderedAt < 45 * SECOND) return;
        if (u.GetPos(ai.frame).distance2D(site) > 400.0f) return;   // still on its way
        nextNudge = ai.frame + 60 * SECOND;
        GenericHelpers::LogUtil("[LolCannon] starter " + u.circuitDef.GetName() + " " + u.id + " "
            + int(u.GetPos(ai.frame).distance2D(site)) + " from its cannon order with no frame after "
            + ((ai.frame - gunOrderedAt) / SECOND) + " s: given the order afresh", 1);
        aiBuilderMgr.AssignTask(u, Wait(2));
        nextTakeBack = ai.frame + 3 * SECOND;
    }

    bool Mine(IUnitTask@ t)
    {
        for (uint i = 0; i < mine.length(); ++i) if (mine[i] is t) return true;
        return false;
    }

    // Builder AiTaskAdded: a cannon construction this program did not order is aborted
    void TaskAdded(IUnitTask@ task)
    {
        if (!Enabled() || ordering || task is null) return;
        IBuilderTask@ bt = cast<IBuilderTask>(task);
        if (bt is null || bt.buildDef is null || Task::BuildType(bt.GetBuildType()) >= Task::BuildType::REPAIR) return;
        if (!IsCannon(bt.buildDef.GetName())) return;
        pendingAbort.insertLast(task);
        GenericHelpers::LogUtil("[LolCannon] " + bt.buildDef.GetName() + " ordered outside the lolcannon program (type "
            + int(bt.GetBuildType()) + "); aborting it", 1);
    }

    // ---------------------------------------------------------------- the crews

    int Wanted(int kind)
    {
        if (kind == STARTER) return 1;
        if (kind == STORE) return Global::LolCannon::StoreCrew;
        if (kind == GROUND) return Global::LolCannon::GroundCrew;
        return Global::LolCannon::AirCrew;
    }

    // The crew a constructor of this def may join now, -1 none.
    int KindFor(const string &in name, bool groundStandIn)
    {
        if (T1_GROUND.find(name) >= 0) return (turretsOpen && crewCount[GROUND] < Wanted(GROUND)) ? GROUND : -1;
        const bool t2 = IsT2Air(name) || (groundStandIn && T2_GROUND.find(name) >= 0);
        if (!t2 && !IsT1Air(name)) return -1;
        const int kind = LolCannonMath::CrewFor(t2, crewCount[STARTER], crewCount[STORE], Wanted(STORE),
            crewCount[AIR], (groundStandIn && !IsT2Air(name)) ? 0 : Wanted(AIR));
        return kind;
    }

    // TECH's dedicated energy builders (D-108 air AFUS/converter builders, the growth seats) are never
    // crew; while a D-108 role is vacant a T2 air constructor is left for it. Bismuth Valley 11-24
    // team 8: storage crew took both D-108 builders at 42:16 and 42:56; no AFUS after 43 min.
    bool TechEnergyBuilder(CCircuitUnit@ u)
    {
        if (Global::AISettings::Role != AiRole::TECH || u is null) return false;
        if (TechBuild::IsDedicatedAirCon(u) || TechGrowth::Dedicated(u)) return true;
        // owner 2026-11-29 (Scylla laptop: the gantry's corack 25921 became the starter 15 s after it joined)
        if (TechGantryCrew::Holds(u)) return true;
        return TechBuild::IsT2AirCon(u) && TechBuild::AirRoleVacant();
    }

    bool Claim(CCircuitUnit@ u, int kind, const string &in how)
    {
        if (u is null || kind < 0 || kind > GROUND || topCrew.find(u.id) >= 0) return false;   // the storage top-up keeps its own
        crewOf.set(Key(u.id), int64(kind));
        if (IsEvacuating(u.id)) { ++evacClaimed; EvacDrop(u.id); }   // a new program takes it off its walk home
        ++crewCount[kind];
        GenericHelpers::LogUtil("[LolCannon] " + (kind == STARTER ? "starter" : (kind == STORE ? "storage crew " : (kind == GROUND ? "T1 ground crew " : "air crew ")))
            + (kind == STARTER ? "" : ("" + crewCount[kind] + " of " + Wanted(kind))) + ": " + u.circuitDef.GetName() + " " + u.id + " (" + how + ")", 1);
        return true;
    }

    // owner 2026-12-16: a finished plant of ours that makes our side's T2 air constructor (cached a second)
    int t2AirPlantFrame = -1000;
    bool t2AirPlant = false;
    bool HasT2AirPlant()
    {
        if (ai.frame - t2AirPlantFrame < SECOND) return t2AirPlant;
        t2AirPlantFrame = ai.frame;
        t2AirPlant = false;
        CCircuitDef@ t2Air = ai.GetCircuitDef(UnitHelpers::GetT2AirConstructorNameForSide(Side()));
        if (t2Air is null) return false;
        array<string>@ keys = Factory::allFactories.getKeys();
        for (uint i = 0; i < keys.length() && !t2AirPlant; ++i) {
            CCircuitUnit@ f = null;
            if (!Factory::allFactories.get(keys[i], @f) || f is null || f.circuitDef is null || f.GetBuildProgress() < 1.0f) continue;
            t2AirPlant = f.circuitDef.CanBuild(t2Air);
        }
        return t2AirPlant;
    }
    // owner 2026-12-16 (Swirly Rock: storage crew 0/5 with no T2 air plant): T2 ground constructors fill the
    // storage crew (and an empty starter seat) while no plant makes a T2 air constructor
    bool GroundStoreStandIn(const string &in name)
    {
        return Global::LolCannon::GroundStoreCrew && T2_GROUND.find(name) >= 0
            && (crewCount[STARTER] < 1 || crewCount[STORE] < Wanted(STORE)) && !HasT2AirPlant();
    }

    void UnitAdded(CCircuitUnit@ unit)
    {
        if (!Enabled() || (phase != BUILD && phase != CLEAR) || unit is null || unit.circuitDef is null || crewOf.exists(Key(unit.id))) return;
        if (LrpcBlock::IsCrew(unit.id)) return;   // the TECH heavy LRPC block's crew (owner, 2026-11-02)
        if (TechEnergyBuilder(unit)) return;
        const string name = unit.circuitDef.GetName();
        const bool standIn = (groundLabs.exists(Key(unit.GetProducerId())) && unit.GetProductionFrame() >= started) || GroundStoreStandIn(name);
        Claim(unit, KindFor(name, standIn), "new");
    }

    void UnitRemoved(CCircuitUnit@ unit)
    {
        if (unit is null) return;
        if (IsEvacuating(unit.id)) { ++evacLost; EvacDrop(unit.id); }
        const int top = topCrew.find(unit.id);
        if (top >= 0) topCrew.removeAt(top);
        const int kind = CrewKind(unit.id);
        if (kind < 0) return;
        lastRemovedCrew = unit.id;   // AiUnitDestroyed (Destroyed) follows in the same call when it died
        crewOf.delete(Key(unit.id));
        if (kind <= GROUND && crewCount[kind] > 0) --crewCount[kind];
    }

    void ReleaseCrew(const string &in why)
    {
        GenericHelpers::LogUtil("[LolCannon] crews released (" + crewCount[STARTER] + " starter, " + crewCount[AIR] + " air, "
            + crewCount[STORE] + " storage, " + crewCount[GROUND] + " T1 ground): " + why, 1);
        crewOf.deleteAll();
        for (uint k = 0; k < crewCount.length(); ++k) crewCount[k] = 0;
        recruitsT2.resize(0);
        recruitsAir.resize(0);
        recruitsGround.resize(0);
        groundLabs.deleteAll();
    }

    // Our own finished air constructors off their tasks, every CrewOrderSeconds while short.
    // O(our units) per scan, only while a crew is short.
    void ClaimOwn()
    {
        if (crewCount[STARTER] >= 1 && crewCount[STORE] >= Wanted(STORE) && crewCount[AIR] >= Wanted(AIR)
            && (crewCount[GROUND] >= Wanted(GROUND) || !turretsOpen)) return;
        // no starter StarterGraceSeconds into the program: our own T2 ground
        // constructors may start the cannon (and fill the storage crew)
        const bool groundT2 = crewCount[STARTER] < 1 && ai.frame - started >= Global::LolCannon::StarterGraceSeconds * SECOND;
        HasT2AirPlant();   // GroundStoreStandIn reads it per unit: refreshed once here
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int taken = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f || crewOf.exists(Key(u.id))) continue;
            if (u.task !is null && u.task.GetType() == int(Task::Type::PLAYER)) continue;   // a player's own unit
            if (LrpcBlock::IsCrew(u.id)) continue;   // the TECH heavy LRPC block's crew (owner, 2026-11-02)
            // owner 2026-11-12: one on a structure frame of its own finishes it first (taken on a later scan).
            // Live game 11-12, TECH team 14 at 31:32: legaca 15618 was taken 17 s into its Eviscerator frame,
            // the only one on it, and the frame was left standing unfinished
            IBuilderTask@ own = cast<IBuilderTask>(u.task);
            if (own !is null && !own.IsDead() && own.target !is null && own.GetBuildType() < int(Task::BuildType::REPAIR)) continue;
            if (Team::CatalystTrade::IsTraded(u.id)) continue;   // a Cortex T2 traded to us for Catalysts (owner, 2026-11-13)
            if (TechEnergyBuilder(u)) continue;
            const bool standIn = (groundT2 && T2_GROUND.find(u.circuitDef.GetName()) >= 0) || GroundStoreStandIn(u.circuitDef.GetName());
            const int kind = KindFor(u.circuitDef.GetName(), standIn);
            if (kind < 0 || !Claim(u, kind, standIn ? "taken off its task, ground stand-in" : "taken off its task")) continue;
            IUnitTask@ t = BuilderTask(u);
            if (t !is null) aiBuilderMgr.AssignTask(u, t);
            ++taken;
        }
        if (taken > 0) GenericHelpers::LogUtil("[LolCannon] " + taken + " of our constructors taken for the crews", 1);
    }

    int Alive(array<IUnitTask@>@ tasks)
    {
        for (int i = int(tasks.length()) - 1; i >= 0; --i)
            if (tasks[i] is null || tasks[i].IsDead()) tasks.removeAt(i);
        return int(tasks.length());
    }

    int Queue(CCircuitDef@ d, array<CCircuitUnit@>@ labs, int count, array<IUnitTask@>@ into, bool standIn)
    {
        if (d is null || labs.length() == 0 || count <= 0) return 0;
        if (d.maxThisUnit <= d.count + count) d.maxThisUnit = d.count + count + 1;   // role caps yield to the crew
        int queued = 0;
        for (int k = 0; k < count; ++k) {
            CCircuitUnit@ lab = labs[k % labs.length()];
            IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, d, lab.GetPos(ai.frame), 64.0f));
            if (r is null) continue;
            into.insertLast(r);
            if (standIn) groundLabs.set(Key(lab.id), true);
            ++queued;
        }
        return queued;
    }

    void Recruit()
    {
        const int needT2 = (1 - crewCount[STARTER]) + (Wanted(STORE) - crewCount[STORE]) - Alive(recruitsT2);
        const int needAir = Wanted(AIR) - crewCount[AIR] - Alive(recruitsAir);
        const int needGround = turretsOpen ? Wanted(GROUND) - crewCount[GROUND] - Alive(recruitsGround) : 0;
        if (needT2 <= 0 && needAir <= 0 && needGround <= 0) return;
        const string s = Side();
        CCircuitDef@ t1Air = ai.GetCircuitDef(UnitHelpers::GetT1AirConstructorNameForSide(s));
        CCircuitDef@ t2Air = ai.GetCircuitDef(UnitHelpers::GetT2AirConstructorNameForSide(s));
        array<CCircuitUnit@> t1Labs, t2Labs, groundT2Labs, groundT1Labs;
        array<CCircuitDef@> groundDefs, groundT1Defs;
        array<string>@ keys = Factory::allFactories.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = null;
            if (!Factory::allFactories.get(keys[i], @f) || f is null || f.circuitDef is null || f.GetBuildProgress() < 1.0f) continue;
            if (t2Air !is null && f.circuitDef.CanBuild(t2Air)) { t2Labs.insertLast(f); continue; }
            if (t1Air !is null && f.circuitDef.CanBuild(t1Air)) { t1Labs.insertLast(f); continue; }
            bool t1Ground = false;
            for (uint n = 0; n < T1_GROUND.length() && !t1Ground; ++n) {
                CCircuitDef@ d = ai.GetCircuitDef(T1_GROUND[n]);
                if (d is null || !f.circuitDef.CanBuild(d)) continue;
                groundT1Labs.insertLast(f); groundT1Defs.insertLast(d);
                t1Ground = true;
            }
            if (t1Ground) continue;
            for (uint n = 0; n < T2_GROUND.length(); ++n) {
                CCircuitDef@ d = ai.GetCircuitDef(T2_GROUND[n]);
                if (d is null || !f.circuitDef.CanBuild(d)) continue;
                groundT2Labs.insertLast(f); groundDefs.insertLast(d);
                break;
            }
        }
        int budget = Global::LolCannon::CrewRecruitBatch, queued = 0;
        string how = "";
        if (needT2 > 0) {
            int q = 0;
            if (t2Labs.length() > 0) { q = Queue(t2Air, t2Labs, AiMin(needT2, budget), recruitsT2, false); how += q + " " + t2Air.GetName(); }
            else if (groundT2Labs.length() > 0) {
                q = Queue(groundDefs[0], groundT2Labs, AiMin(needT2, budget), recruitsT2, true);
                how += q + " " + groundDefs[0].GetName() + " (no plant makes a T2 air constructor)";
            }
            budget -= q; queued += q;
        }
        if (needAir > 0 && budget > 0) {
            int q = 0;
            if (t1Labs.length() > 0) q = Queue(t1Air, t1Labs, AiMin(needAir, budget), recruitsAir, false);
            else if (t2Labs.length() > 0) q = Queue(t2Air, t2Labs, AiMin(needAir, budget), recruitsAir, false);
            if (q > 0) how += (how == "" ? "" : ", ") + q + " for the air crew";
            queued += q;
        }
        if (needGround > 0 && groundT1Labs.length() > 0) {
            // its own batch: the turret block is the one job T1 ground constructors do here
            int q = 0;
            const int n = AiMin(needGround, Global::LolCannon::CrewRecruitBatch);
            for (int k = 0; k < n; ++k) {
                const uint i = uint(k) % groundT1Labs.length();
                CCircuitDef@ d = groundT1Defs[i];
                if (d.maxThisUnit <= d.count + n) d.maxThisUnit = d.count + n + 1;   // role caps yield to the crew
                IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, d,
                    groundT1Labs[i].GetPos(ai.frame), 64.0f));
                if (r is null) continue;
                recruitsGround.insertLast(r);
                ++q;
            }
            if (q > 0) how += (how == "" ? "" : ", ") + q + " for the T1 ground crew";
            queued += q;
        }
        GenericHelpers::LogUtil("[LolCannon] crews short (starter " + crewCount[STARTER] + "/1, storage " + crewCount[STORE] + "/" + Wanted(STORE)
            + ", air " + crewCount[AIR] + "/" + Wanted(AIR) + ", T1 ground " + crewCount[GROUND] + "/" + Wanted(GROUND) + (turretsOpen ? "" : ", turrets done") + "): "
            + (queued > 0 ? "queued " + how : "no plant to order them from"), 1);
    }

    void OrderCrews()
    {
        if (ai.frame < nextCrewOrder) return;
        nextCrewOrder = ai.frame + Global::LolCannon::CrewOrderSeconds * SECOND;
        ClaimOwn();
        Recruit();
    }

    // ---------------------------------------------------------------- the site

    AIFloat3 Home()
    {
        return (Global::AISettings::Role == AiRole::TECH && Layout::HasComplex()) ? Layout::BaseCentre() : Global::Map::StartPos;
    }

    AIFloat3 At(const AIFloat3 &in c, const AIFloat3 &in side, float across, const AIFloat3 &in fwd, float along)
    {
        return AIFloat3(c.x + side.x * across + fwd.x * along, 0.0f, c.z + side.z * across + fwd.z * along);
    }

    void ReleaseAll(array<int>@ ids)
    {
        for (uint i = 0; i < ids.length(); ++i) if (ids[i] >= 0) aiTerrainMgr.ReleaseReservation(ids[i]);
    }

    // The first `want` candidates that reserve, in order; with `fill`, refused ones
    // (id -1, ordered unpinned) make up the count. Returns the reserved count.
    int Pick(CCircuitDef@ d, const array<AIFloat3> &in cand, int f, int want, bool fill, array<AIFloat3>@ pos, array<int>@ ids)
    {
        pos.resize(0); ids.resize(0);
        array<AIFloat3> refused;
        for (uint i = 0; i < cand.length() && int(pos.length()) < want; ++i) {
            const int id = aiTerrainMgr.CanReserveBuilding(d, cand[i], f) ? aiTerrainMgr.ReserveBuilding(d, cand[i], f) : -1;
            if (id >= 0) { pos.insertLast(aiTerrainMgr.GetReservationPos(id)); ids.insertLast(id); }
            else refused.insertLast(cand[i]);
        }
        const int n = int(pos.length());
        for (uint i = 0; fill && i < refused.length() && int(pos.length()) < want; ++i) { pos.insertLast(refused[i]); ids.insertLast(-1); }
        return n;
    }

    array<AIFloat3> First(const array<AIFloat3> &in a, int n)
    {
        array<AIFloat3> r;
        for (uint i = 0; i < a.length() && int(r.length()) < n; ++i) r.insertLast(a[i]);
        return r;
    }

    int TurretsWanted()
    {
        const int slots = Global::LolCannon::TurretCols * (Global::LolCannon::TurretRows + AiMax(0, Global::LolCannon::TurretSpareRows));
        return AiMin(slots, AiMax(Global::LolCannon::MinTurrets, Global::LolCannon::Turrets));
    }

    // Ground between the cannon and its turret block / storage strip. TECH's pinned
    // order goes straight onto its slot; FRONT's unpinned order goes through the
    // engine's site search, which also wants the cannon's block_map yard
    // (_default_: 3 cells, 48 elmos, each side) clear of turrets and of held
    // slots - with 16 it found no site once the turrets stood (fix 6 test).
    // FRONT is told by the layout state before the site search switches the
    // layout on for its reservations (fix 7 test: read inside it, the gap was
    // always TECH's).
    bool unpinnedOrders = false;
    float BlockGap()
    {
        return (unpinnedOrders || !aiTerrainMgr.IsLayoutEnabled()) ? Global::LolCannon::FrontBlockGap : 16.0f;
    }

    // The cannon at gp facing f: the turret block's candidate slots on side `hand`
    // (+1/-1) and the storage strip's on the other, each centre out, spare rows last.
    void Slots(CCircuitDef@ gun, CCircuitDef@ nano, CCircuitDef@ st, const AIFloat3 &in gp, int f, float hand,
        array<AIFloat3> &out turrets, array<AIFloat3> &out stores, AIFloat3 &out block, AIFloat3 &out strip)
    {
        const AIFloat3 fwd = Layout::Fwd(f), side = Layout::Side(f);
        const float gunHalf = LolCannonMath::Pitch(Layout::Across(gun, f)) * 0.5f;
        const int cols = Global::LolCannon::TurretCols, rows = Global::LolCannon::TurretRows + AiMax(0, Global::LolCannon::TurretSpareRows);
        const float nA = LolCannonMath::Pitch(Layout::Across(nano, f)), nL = LolCannonMath::Pitch(Layout::Along(nano, f));
        block = At(gp, side, hand * (gunHalf + BlockGap() + float(cols) * nA * 0.5f), fwd, 0.0f);
        turrets.resize(0);
        for (int i = 0; i < rows; ++i) {
            const int r = LolCannonMath::CentreOut(i, rows);
            for (int c = 0; c < cols; ++c)
                turrets.insertLast(At(block, side, LolCannonMath::Offset(c, cols, nA), fwd, LolCannonMath::Offset(r, rows, nL)));
        }
        const int sc = Global::LolCannon::StorageCols;
        const int sr = LolCannonMath::Rows(StoresNeeded(), sc) + AiMax(0, Global::LolCannon::StorageSpareRows);
        const float sA = LolCannonMath::Pitch(Layout::Across(st, f)), sL = LolCannonMath::Pitch(Layout::Along(st, f));
        strip = At(gp, side, -hand * (gunHalf + BlockGap() + float(sc) * sA * 0.5f), fwd, 0.0f);
        stores.resize(0);
        for (int i = 0; i < sr; ++i) {
            const int r = LolCannonMath::CentreOut(i, sr);
            for (int c = 0; c < sc; ++c)
                stores.insertLast(At(strip, side, LolCannonMath::Offset(c, sc, sA), fwd, LolCannonMath::Offset(r, sr, sL)));
        }
    }

    // TECH's box measure over the cannon, its block and its strip.
    float GroundScore(CCircuitDef@ gun, CCircuitDef@ nano, CCircuitDef@ st, const AIFloat3 &in p, int f)
    {
        const float gunHalf = LolCannonMath::Pitch(Layout::Across(gun, f)) * 0.5f;
        const float blockW = float(Global::LolCannon::TurretCols) * LolCannonMath::Pitch(Layout::Across(nano, f));
        const float stripW = float(Global::LolCannon::StorageCols) * LolCannonMath::Pitch(Layout::Across(st, f));
        const float halfAcross = gunHalf + BlockGap() + AiMax(blockW, stripW);
        const float blockL = float(Global::LolCannon::TurretRows) * LolCannonMath::Pitch(Layout::Along(nano, f));
        const float stripL = float(LolCannonMath::Rows(StoresNeeded(), Global::LolCannon::StorageCols)) * LolCannonMath::Pitch(Layout::Along(st, f));
        const float halfAlong = AiMax(LolCannonMath::Pitch(Layout::Along(gun, f)), AiMax(blockL, stripL)) * 0.5f;
        return aiTerrainMgr.FlatFraction(p, f, halfAcross, halfAlong, Global::RoleSettings::Tech::LayoutBoxMaxSlope)
            * aiTerrainMgr.BuildableFraction(nano, p, halfAcross, halfAlong, f);
    }

    // why the last search found nothing (the "no site" line)
    int refusedGun = 0, shortTurrets = 0, bestTurrets = 0;
    int skipResource = 0, skipLayout = 0, skipFailed = 0;

    bool NearFailed(const AIFloat3 &in p)
    {
        const float r = Global::LolCannon::SiteAvoidRadius;
        for (uint i = 0; i < failedSites.length(); ++i)
            if (MapHelpers::SqDist(failedSites[i], p) < r * r) return true;
        return false;
    }

    // The cannon's footprint at the candidate or one of TrySite's slides: off
    // metal/geo spots and off ally layouts, reservations and structures
    // (CanReserveArea). Cheap rectangle tests before the ground score; what is
    // left for TrySite is our own zones and the engine's ground test.
    bool GunGroundFree(CCircuitDef@ gun, const AIFloat3 &in p, int f)
    {
        const float hA = LolCannonMath::Pitch(Layout::Across(gun, f)) * 0.5f, hL = LolCannonMath::Pitch(Layout::Along(gun, f)) * 0.5f;
        const AIFloat3 side = Layout::Side(f), fwd = Layout::Fwd(f);
        const array<float> slide = { 0.0f, 0.5f, -0.5f, 1.0f, -1.0f };
        bool resource = false;
        for (uint k = 0; k < slide.length(); ++k) {
            const AIFloat3 q = At(p, side, slide[k] * hA * 2.0f, fwd, 0.0f);
            if (aiTerrainMgr.IsResourceAreaBlocked(q, f, hA, hL)) { resource = true; continue; }
            if (aiTerrainMgr.CanReserveArea(q, f, hA, hL)) return true;
        }
        if (resource) ++skipResource; else ++skipLayout;
        return false;
    }
    int storesReserved = 0;          // of the site found
    AIFloat3 firstRefused;           // the first candidate whose cannon was refused, for the native reason
    int firstRefusedF = 0;

    // ---------------------------------------------------------------- alternate turret blocks (owner 2026-12-18)
    // "Enhance the lolcannon block after several denies": once AltBlockAfterDenies searches in a row ended with no
    // site and at least one candidate whose cannon reserved but whose 4 x 6 turret block did not fit (turrets
    // short), TrySite also tries split blocks: two full 2 x 4 blocks (either way round), else three full 2 x 3,
    // each anywhere round the cannon that every turret in it can assist from (the Construction Turret's
    // build distance less AltBlockReachMargin, centre to centre; the cannon's own radius is not counted), never
    // in its yard (BlockGap) and never behind its back edge (that ground is the storages'). Further blocks,
    // partly reserved, top the count up to TurretsWanted(). The storages then go to the rear, away from the
    // construction: a 2-wide strip of Rows(StoresNeeded(), 2) + AltStorageSpareRows (2 x 5 for 7, 2 x 6 for 9),
    // either way round, AltStorageBackGap or more behind the cannon and a turret pitch clear of every turret
    // slot; as in the standard layout they never refuse the site. The first standard site found turns this
    // off again. O(candidate blocks x their slots) reservation probes per candidate site, at most
    // AltBlockTries blocks per mode and 5 x 2 x AltStorageBackSteps strips.
    bool altBlock = false;           // the site found uses split blocks (turretPos is their slots)
    float blockRadius = 260.0f;      // turrets counted round blockCentre: 260 for the 4 x 6 block, the split blocks' own reach
    int blockDenies = 0;             // searches in a row with turrets short and no site
    string altWhat = "";
    bool AltOn() { return Global::LolCannon::AltBlocks && blockDenies >= AiMax(1, Global::LolCannon::AltBlockAfterDenies); }
    bool RectsOverlap(float a1, float l1, float ha1, float hl1, float a2, float l2, float ha2, float hl2)
    {
        return AiMax(a1 - a2, a2 - a1) < ha1 + ha2 && AiMax(l1 - l2, l2 - l1) < hl1 + hl2;
    }
    // The slots of a cols x rows block centred `a` across and `l` along from gp (pitch pA x pL).
    void BlockSlots(const AIFloat3 &in gp, int f, int cols, int rows, float a, float l, float pA, float pL, array<AIFloat3> &out res)
    {
        const AIFloat3 fwd = Layout::Fwd(f), side = Layout::Side(f);
        res.resize(0);
        for (int r = 0; r < rows; ++r)
            for (int c = 0; c < cols; ++c)
                res.insertLast(At(gp, side, a + LolCannonMath::Offset(c, cols, pA), fwd, l + LolCannonMath::Offset(r, rows, pL)));
    }
    // Split turret blocks round the cannon reserved at gp: true with tp / tr holding at least MinTurrets
    // reserved slots; false with nothing held (got: the most reserved). See the section comment.
    bool TryAltBlocks(CCircuitDef@ gun, CCircuitDef@ nano, const AIFloat3 &in gp, int f, array<AIFloat3> &out tp, array<int> &out tr,
        int &out got)
    {
        got = 0;
        tp.resize(0); tr.resize(0);
        if (gun is null || nano is null) return false;
        const float nA = LolCannonMath::Pitch(Layout::Across(nano, f)), nL = LolCannonMath::Pitch(Layout::Along(nano, f));
        const float gA = LolCannonMath::Pitch(Layout::Across(gun, f)) * 0.5f, gL = LolCannonMath::Pitch(Layout::Along(gun, f)) * 0.5f;
        const float gap = BlockGap();
        const float reach = nano.GetBuildDistance() - Global::LolCannon::AltBlockReachMargin;
        if (reach <= gA + gap) return false;
        const float step = AiMin(nA, nL) * 2.0f;
        const int span = int(reach / step) + 1;
        const int wanted = TurretsWanted();
        for (int mode = 0; mode < 2; ++mode) {
            const int longSide = (mode == 0) ? 4 : 3;
            const int per = 2 * longSide;
            const int need = (Global::LolCannon::MinTurrets + per - 1) / per;
            // candidate block centres, nearest the cannon first (insertion order by distance)
            array<float> ca, cl, cd;
            array<int> co;
            for (int o = 0; o < 2; ++o) {
                const int cols = (o == 0) ? 2 : longSide, rows = (o == 0) ? longSide : 2;
                const float ha = float(cols) * nA * 0.5f, hl = float(rows) * nL * 0.5f;
                for (int i = -span; i <= span; ++i) {
                    for (int j = -span; j <= span; ++j) {
                        const float a = float(i) * step, l = float(j) * step;
                        if (RectsOverlap(a, l, ha, hl, 0.0f, 0.0f, gA + gap, gL + gap)) continue;   // the cannon and its yard
                        if (l < -gL) continue;                                                     // the rear is the storages'
                        const float fa = AiMax(a, -a) + ha - nA * 0.5f, fl = AiMax(l, -l) + hl - nL * 0.5f;
                        if (fa * fa + fl * fl > reach * reach) continue;                           // every turret in reach
                        const float d = a * a + l * l;
                        uint at = cd.length();
                        while (at > 0 && cd[at - 1] > d) --at;
                        ca.insertAt(at, a); cl.insertAt(at, l); cd.insertAt(at, d); co.insertAt(at, o);
                    }
                }
            }
            array<float> ua, ul, uha, uhl;   // blocks taken
            int full = 0, tries = 0;
            for (uint k = 0; k < ca.length() && tries < Global::LolCannon::AltBlockTries && int(tp.length()) < wanted; ++k) {
                const int cols = (co[k] == 0) ? 2 : longSide, rows = (co[k] == 0) ? longSide : 2;
                const float ha = float(cols) * nA * 0.5f, hl = float(rows) * nL * 0.5f;
                bool clash = false;
                for (uint u = 0; u < ua.length() && !clash; ++u) clash = RectsOverlap(ca[k], cl[k], ha, hl, ua[u], ul[u], uha[u], uhl[u]);
                if (clash) continue;
                ++tries;
                array<AIFloat3> slots, bp;
                array<int> br;
                BlockSlots(gp, f, cols, rows, ca[k], cl[k], nA, nL, slots);
                const bool extra = full >= need;
                const int n = Pick(nano, slots, f, extra ? AiMin(int(slots.length()), wanted - int(tp.length())) : int(slots.length()), false, bp, br);
                if (n == 0 || (!extra && n < int(slots.length()))) { ReleaseAll(br); continue; }
                for (uint s = 0; s < bp.length(); ++s) { tp.insertLast(bp[s]); tr.insertLast(br[s]); }
                ua.insertLast(ca[k]); ul.insertLast(cl[k]); uha.insertLast(ha); uhl.insertLast(hl);
                if (!extra) ++full;
            }
            if (full >= need && int(tp.length()) >= Global::LolCannon::MinTurrets) {
                altWhat = "" + full + " blocks of 2 x " + longSide + (int(ua.length()) > full ? " + " + (int(ua.length()) - full) + " partial" : "");
                return true;
            }
            got = AiMax(got, int(tp.length()));
            ReleaseAll(tr);
            tp.resize(0); tr.resize(0);
        }
        return false;
    }
    // The storages behind the cannon at gp, clear of the turret slots tp: the first strip that reserves all
    // StoresNeeded(), else the one that reserved most, its refused slots ordered unpinned (id -1). Returns the
    // reserved count; strip is its centre.
    int RearStrip(CCircuitDef@ gun, CCircuitDef@ nano, CCircuitDef@ st, const AIFloat3 &in gp, int f, const array<AIFloat3> &in tp,
        array<AIFloat3> &out sp, array<int> &out sr, AIFloat3 &out strip)
    {
        sp.resize(0); sr.resize(0);
        strip = gp;
        if (gun is null || nano is null || st is null) return 0;
        const int want = StoresNeeded();
        const int rowsN = LolCannonMath::Rows(want, 2) + AiMax(0, Global::LolCannon::AltStorageSpareRows);
        const float sA = LolCannonMath::Pitch(Layout::Across(st, f)), sL = LolCannonMath::Pitch(Layout::Along(st, f));
        const float gL = LolCannonMath::Pitch(Layout::Along(gun, f)) * 0.5f;
        const float nP = AiMax(LolCannonMath::Pitch(Layout::Across(nano, f)), LolCannonMath::Pitch(Layout::Along(nano, f)));
        const AIFloat3 fwd = Layout::Fwd(f), side = Layout::Side(f);
        const array<float> sides = { 0.0f, 1.0f, -1.0f, 2.0f, -2.0f };
        int bestN = -1;
        float bestA = 0.0f, bestL = 0.0f;
        int bestO = 0;
        for (int back = 0; back < AiMax(1, Global::LolCannon::AltStorageBackSteps); ++back) {
            for (int o = 0; o < 2; ++o) {
                const int cols = (o == 0) ? 2 : rowsN, rows = (o == 0) ? rowsN : 2;
                const float ha = float(cols) * sA * 0.5f, hl = float(rows) * sL * 0.5f;
                const float l = -(gL + Global::LolCannon::AltStorageBackGap + hl + float(back) * 2.0f * sL);
                for (uint s = 0; s < sides.length(); ++s) {
                    const float a = sides[s] * 2.0f * ha;
                    // away from the construction: a turret pitch clear of every turret slot
                    bool near = false;
                    for (uint k = 0; k < tp.length() && !near; ++k) {
                        const float dx = tp[k].x - gp.x, dz = tp[k].z - gp.z;
                        const float ta = dx * side.x + dz * side.z, tl = dx * fwd.x + dz * fwd.z;
                        near = RectsOverlap(a, l, ha + nP, hl + nP, ta, tl, nP * 0.5f, nP * 0.5f);
                    }
                    if (near) continue;
                    array<AIFloat3> slots, p;
                    array<int> r;
                    BlockSlots(gp, f, cols, rows, a, l, sA, sL, slots);
                    const int n = Pick(st, slots, f, want, false, p, r);
                    if (n >= want) { sp = p; sr = r; strip = At(gp, side, a, fwd, l); return n; }
                    ReleaseAll(r);
                    if (n > bestN) { bestN = n; bestA = a; bestL = l; bestO = o; }
                }
            }
        }
        if (bestN < 0) return 0;
        const int cols = (bestO == 0) ? 2 : rowsN, rows = (bestO == 0) ? rowsN : 2;
        array<AIFloat3> slots;
        BlockSlots(gp, f, cols, rows, bestA, bestL, sA, sL, slots);
        strip = At(gp, side, bestA, fwd, bestL);
        return Pick(st, slots, f, want, true, sp, sr);
    }
    // blockCentre / blockRadius for the turret slots tp (the split blocks), or the 4 x 6 block's
    void SetBlock(bool alt, const array<AIFloat3> &in tp)
    {
        altBlock = alt;
        blockRadius = 260.0f;
        if (!alt || tp.length() == 0) return;
        float x = 0.0f, z = 0.0f;
        for (uint k = 0; k < tp.length(); ++k) { x += tp[k].x; z += tp[k].z; }
        blockCentre = AIFloat3(x / float(tp.length()), 0.0f, z / float(tp.length()));
        float r2 = 0.0f;
        for (uint k = 0; k < tp.length(); ++k) r2 = AiMax(r2, MapHelpers::SqDist(tp[k], blockCentre));
        blockRadius = sqrt(r2) + 40.0f;
    }

    // One candidate: the cannon and MinTurrets turrets reserved, either hand; the
    // storages reserve where they can and never refuse the site. On success the
    // slots are kept (TECH), or held (FRONT, keep false; HoldBlock) and let go
    // one by one for their own unpinned orders.
    bool TrySite(CCircuitDef@ gun, CCircuitDef@ nano, CCircuitDef@ st, const AIFloat3 &in p, int f, bool keep)
    {
        // the cannon at the candidate, else slid sideways (along the ring) up to its own width
        const AIFloat3 side = Layout::Side(f);
        const float w = LolCannonMath::Pitch(Layout::Across(gun, f));
        const array<float> slide = { 0.0f, 0.5f, -0.5f, 1.0f, -1.0f };
        int id = -1;
        for (uint k = 0; k < slide.length() && id < 0; ++k) {
            const AIFloat3 q = At(p, side, slide[k] * w, Layout::Fwd(f), 0.0f);
            if (aiTerrainMgr.CanReserveBuilding(gun, q, f)) id = aiTerrainMgr.ReserveBuilding(gun, q, f);
        }
        if (id < 0) {
            if (refusedGun++ == 0) { firstRefused = p; firstRefusedF = f; }
            return false;
        }
        const AIFloat3 gp = aiTerrainMgr.GetReservationPos(id);
        for (int h = 0; h < 2; ++h) {
            array<AIFloat3> tc, sc, tp, sp;
            AIFloat3 bc, stc;
            Slots(gun, nano, st, gp, f, (h == 0) ? 1.0f : -1.0f, tc, sc, bc, stc);
            array<int> tr, sr;
            const int turrets = Pick(nano, tc, f, TurretsWanted(), false, tp, tr);
            if (turrets < Global::LolCannon::MinTurrets) {
                bestTurrets = AiMax(bestTurrets, turrets);
                ReleaseAll(tr);
                continue;
            }
            storesReserved = Pick(st, sc, f, StoresNeeded(), true, sp, sr);
            site = gp; facing = f; blockCentre = bc; stripCentre = stc;
            turretPos = tp; storePos = sp;
            SetBlock(false, tp);
            if (keep) { gunRes = id; turretRes = tr; storeRes = sr; }
            else {
                gunRes = id;
                turretRes = tr; storeRes = sr;
            }
            return true;
        }
        // owner 2026-12-18: after several denies, the split blocks and the rear storage strip
        if (AltOn()) {
            array<AIFloat3> tp, sp;
            array<int> tr, sr;
            int got = 0;
            if (TryAltBlocks(gun, nano, gp, f, tp, tr, got)) {
                AIFloat3 stc;
                storesReserved = RearStrip(gun, nano, st, gp, f, tp, sp, sr, stc);
                site = gp; facing = f; stripCentre = stc;
                turretPos = tp; storePos = sp;
                gunRes = id; turretRes = tr; storeRes = sr;
                SetBlock(true, tp);
                GenericHelpers::LogUtil("[LolCannon] alternate turret block at (" + int(gp.x) + ", " + int(gp.z) + ") after " + blockDenies
                    + " denied searches: " + altWhat + ", " + tp.length() + " turret slots within " + int(nano.GetBuildDistance()) + " of the cannon; "
                    + storesReserved + " of " + StoresNeeded() + " storages reserved in a 2 x " + (LolCannonMath::Rows(StoresNeeded(), 2)
                    + AiMax(0, Global::LolCannon::AltStorageSpareRows)) + " strip behind it at (" + int(stc.x) + ", " + int(stc.z) + ")", 1);
                return true;
            }
            bestTurrets = AiMax(bestTurrets, got);
        }
        ++shortTurrets;
        aiTerrainMgr.ReleaseReservation(id);
        return false;
    }

    bool IsFrontSpawn(const AIFloat3 &in p)
    {
        if (Global::Map::Config is null) return true;
        StartSpot@[]@ spots = Global::Map::Config.StartSpots;
        if (spots is null || spots.length() == 0) return true;   // no roles on this map: every spawn counts
        StartSpot@ sp = MapHelpers::NearestSpot(p, spots);
        return sp is null || MapHelpers::SqDist(sp.pos, p) > 800.0f * 800.0f || sp.aiRole == AiRole::FRONT;
    }

    bool Targeted(const AIFloat3 &in p)
    {
        for (uint i = 0; i < doneTargets.length(); ++i)
            if (MapHelpers::SqDist(doneTargets[i], p) < 400.0f * 400.0f) return true;
        return false;
    }

    // The enemy spawns this cannon may be sited against (owner, 2026-10-26): enemy
    // FRONT spawns no earlier cannon was sited against; else any such enemy spawn;
    // else (every spawn taken) the front spawns again.
    array<AIFloat3> TargetStarts(string &out why)
    {
        const array<AIFloat3> all = Lanes::EnemyStarts();
        array<AIFloat3> fresh, freshAny, fronts;
        for (uint i = 0; i < all.length(); ++i) {
            const bool front = IsFrontSpawn(all[i]), taken = Targeted(all[i]);
            if (front) fronts.insertLast(all[i]);
            if (!taken) { freshAny.insertLast(all[i]); if (front) fresh.insertLast(all[i]); }
        }
        if (fresh.length() > 0) { why = fresh.length() + " enemy FRONT spawn(s) no cannon is sited against"; return fresh; }
        if (freshAny.length() > 0) { why = "no untargeted enemy FRONT spawn; " + freshAny.length() + " other enemy spawn(s)"; return freshAny; }
        if (Global::LolCannon::NewStartEachCannon && doneTargets.length() > 0) {
            // owner 2026-11-11: a further cannon is never sited against a start an earlier one took
            why = "every enemy spawn already has a cannon sited against it";
            array<AIFloat3> none;
            return none;
        }
        why = "every enemy spawn already has a cannon; " + (fronts.length() > 0 ? "the FRONT spawns again" : "all spawns again");
        return fronts.length() > 0 ? fronts : all;
    }

    // owner 2026-11-15: the enemy armed structure whose height-aware reach covers p, else -1
    int PorcOver(const AIFloat3 &in p)
    {
        if (Global::LolCannon::SitePorcCheckSeconds <= 0 || p.x < 0.0f) return -1;
        return aiBattle.EnemyStaticCovering(p, Global::LolCannon::SitePorcMargin, Global::LolCannon::SitePorcMaxRange);
    }

    // owner 2026-11-15: the whole layout of the current site (the cannon's footprint corners,
    // every turret slot, every storage slot) against seen/ghost enemy porc; the first enemy
    // id that reaches any of it, else -1. Cost: one EnemyStaticCovering (O(enemy infos)) over
    // the layout's bounding circle; only when that hits, one per point (~4 + 22 + 9).
    int LayoutPorc()
    {
        if (Global::LolCannon::SitePorcCheckSeconds <= 0 || site.x < 0.0f) return -1;
        CCircuitDef@ gun = Gun();
        const float hA = (gun is null) ? 64.0f : LolCannonMath::Pitch(Layout::Across(gun, facing)) * 0.5f;
        const float hL = (gun is null) ? 64.0f : LolCannonMath::Pitch(Layout::Along(gun, facing)) * 0.5f;
        float bound2 = hA * hA + hL * hL;
        for (uint i = 0; i < turretPos.length(); ++i) bound2 = AiMax(bound2, MapHelpers::SqDist(turretPos[i], site));
        for (uint i = 0; i < storePos.length(); ++i) bound2 = AiMax(bound2, MapHelpers::SqDist(storePos[i], site));
        const float bound = sqrt(bound2) + 48.0f;   // + half a slot: a footprint's far edge
        if (aiBattle.EnemyStaticCovering(site, Global::LolCannon::SitePorcMargin + bound, Global::LolCannon::SitePorcMaxRange) < 0) return -1;
        int over = PorcOver(site);
        const AIFloat3 side = Layout::Side(facing), fwd = Layout::Fwd(facing);
        for (int c = 0; c < 4 && over < 0; ++c)
            over = PorcOver(At(site, side, ((c & 1) == 0) ? -hA : hA, fwd, ((c & 2) == 0) ? -hL : hL));
        for (uint i = 0; i < turretPos.length() && over < 0; ++i) over = PorcOver(turretPos[i]);
        for (uint i = 0; i < storePos.length() && over < 0; ++i) over = PorcOver(storePos[i]);
        return over;
    }

    // owner 2026-11-15: an abandoned site's area, barred for SiteBarSeconds (expired bars dropped)
    bool Barred(const AIFloat3 &in p)
    {
        if (p.x < 0.0f) return false;
        const float r = Global::LolCannon::SiteBarRadius;
        for (int i = int(barPos.length()) - 1; i >= 0; --i) {
            if (ai.frame >= barUntil[i]) { barPos.removeAt(i); barUntil.removeAt(i); continue; }
            if (MapHelpers::SqDist(barPos[i], p) < r * r) return true;
        }
        return false;
    }

    // ---------------------------------------------------------------- terrain blockers (owner 2026-11-19)

    // the muzzle over the ground for the low-arc cannons; < 0 for the Starfall (not checked)
    float ArcMuzzle(const CCircuitDef@ gun)
    {
        if (gun is null || !Global::LolCannon::ArcCheck) return -1.0f;
        const string n = gun.GetName();
        if (n == "armvulc") return Global::LolCannon::ArcMuzzleRagnarok;
        if (n == "corbuzz") return Global::LolCannon::ArcMuzzleCalamity;
        return -1.0f;
    }

    // seen and ghost enemy structures on the fire roster, best tier first, then dearest
    // (the order CSuperTask ranks its areas by); rebuilt once per Plan, O(contacts x kept)
    array<AIFloat3> arcTargets;
    array<int> arcTier, arcDef;
    array<float> arcMetal;
    void RankArcTargets()
    {
        arcTargets.resize(0); arcTier.resize(0); arcDef.resize(0); arcMetal.resize(0);
        BuildRoster();
        const int keep = AiMax(2, Global::LolCannon::ArcTargetsKept);
        const int nc = aiBattle.GetGroundContactCount(), ng = aiBattle.GetGhostCount();
        for (int i = 0; i < nc + ng; ++i) {
            const int defId = (i < nc) ? aiBattle.GetGroundContactDefId(i) : aiBattle.GetGhostDefId(i - nc);
            if (defId <= 0 || defId >= int(tierByDef.length()) || tierByDef[defId] <= 0 || IsNanoDef(defId)) continue;
            CCircuitDef@ d = ai.GetCircuitDef(defId);
            if (d is null || d.IsMobile()) continue;
            const AIFloat3 p = (i < nc) ? aiBattle.GetGroundContactPos(i) : aiBattle.GetGhostPos(i - nc);
            if (p.x < 0.0f || p.z < 0.0f) continue;
            if (UnderwaterMex(d, p)) continue;   // owner 2026-12-14
            const int t = tierByDef[defId];
            const float m = d.costM;
            if (int(arcTargets.length()) >= keep) {
                const uint l = arcTargets.length() - 1;
                if (arcTier[l] < t || (arcTier[l] == t && arcMetal[l] >= m)) continue;
            }
            uint at = arcTargets.length();
            while (at > 0 && (arcTier[at - 1] > t || (arcTier[at - 1] == t && arcMetal[at - 1] < m))) --at;
            arcTargets.insertAt(at, p); arcTier.insertAt(at, t); arcDef.insertAt(at, defId); arcMetal.insertAt(at, m);
            if (int(arcTargets.length()) > keep) { arcTargets.removeLast(); arcTier.removeLast(); arcDef.removeLast(); arcMetal.removeLast(); }
        }
    }

    // CannonArcBlock, cached per (32-elmo site cell, 64-elmo aim cell); the whole cache is
    // dropped every ArcCacheSeconds (craters and new buildings change the ground slowly)
    dictionary arcCache;
    int arcCacheUntil = 0;
    int arcCalls = 0, arcHits = 0;    // this search: arcs computed, arcs read from the cache
    float ArcAt(CCircuitDef@ gun, const AIFloat3 &in from, const AIFloat3 &in to, float muzzle)
    {
        if (ai.frame >= arcCacheUntil) {
            arcCache.deleteAll();
            arcCacheUntil = ai.frame + AiMax(1, Global::LolCannon::ArcCacheSeconds) * SECOND;
        }
        const string key = gun.id + ":" + int(from.x / 32.0f) + "," + int(from.z / 32.0f) + ":" + int(to.x / 64.0f) + "," + int(to.z / 64.0f);
        double v = 0.0;
        if (arcCache.get(key, v)) { ++arcHits; return float(v); }
        ++arcCalls;
        const float r = aiBattle.CannonArcBlockClear(gun, from, to, muzzle, Global::LolCannon::ArcStep, AiMax(0.0f, Global::LolCannon::ArcClearance));
        arcCache.set(key, double(r));
        return r;
    }

    // owner 2026-12-14: a metal extractor standing deeper than UnderwaterMexDepth under water
    bool UnderwaterMex(const CCircuitDef@ d, const AIFloat3 &in p)
    {
        return d !is null && Global::LolCannon::UnderwaterMexDepth >= 0.0f && d.GetExtractsMetal() > 0.0f
            && aiBattle.Height(p) < -Global::LolCannon::UnderwaterMexDepth;
    }

    string ArcWord(float r)
    {
        if (r == 0.0f) return "clear";
        if (r < 0.0f) return "out of reach";
        return "blocked " + int(r) + " out";
    }

    // The gun's aim-from piece over its base (settings *AimHeight): where the engine measures reach from.
    float AimHeight(const CCircuitDef@ gun)
    {
        if (gun is null) return 0.0f;
        const string n = gun.GetName();
        if (n == "legstarfall") return Global::LolCannon::StarfallAimHeight;
        if (n == "corbuzz") return Global::LolCannon::CalamityAimHeight;
        return Global::LolCannon::RagnarokAimHeight;
    }

    // owner 2026-11-24: the reach of `gun` stood at p towards ground point q, height-aware
    // (higher ground reaches further, lower falls short); the flat range with SiteHeightReach off.
    float ReachTo(CCircuitDef@ gun, const AIFloat3 &in p, const AIFloat3 &in q)
    {
        if (!Global::LolCannon::SiteHeightReach) return gun.GetMaxRange();
        return aiBattle.ReachFrom(gun, p, AimHeight(gun), q, 0.0f) - Global::LolCannon::ReachMargin;
    }

    // The 2-of-3 rule at candidate p: the enemy start and the top two roster targets in
    // range. Aim points out of reach are left out; a site with none judged passes.
    // At most 3 cached arcs; the target scan stops at the second target in range.
    bool ArcOk(CCircuitDef@ gun, const AIFloat3 &in p, const AIFloat3 &in start, float range, string &out why)
    {
        why = "";
        const float muzzle = ArcMuzzle(gun);
        if (muzzle < 0.0f) return true;
        int clear = 0, judged = 0;
        float r = ArcAt(gun, p, start, muzzle);
        if (r >= 0.0f) { ++judged; if (r == 0.0f) ++clear; }
        why = "start " + ArcWord(r);
        int found = 0;
        AIFloat3 first;
        const float ar = Global::LolCannon::AreaRadius;
        for (uint i = 0; i < arcTargets.length() && found < 2; ++i) {
            const float reach = ReachTo(gun, p, arcTargets[i]);
            if (MapHelpers::SqDist(arcTargets[i], p) > reach * reach) continue;
            if (found == 1 && MapHelpers::SqDist(arcTargets[i], first) < ar * ar) continue;
            if (found == 0) first = arcTargets[i];
            ++found;
            r = ArcAt(gun, p, arcTargets[i], muzzle);
            if (r >= 0.0f) { ++judged; if (r == 0.0f) ++clear; }
            CCircuitDef@ d = ai.GetCircuitDef(arcDef[i]);
            why += ", #" + found + " " + (d is null ? "?" : d.GetName()) + " tier " + arcTier[i] + " " + ArcWord(r);
        }
        const int need = AiMin(AiMax(1, Global::LolCannon::ArcNeed), judged);
        why += " (" + clear + "/" + judged + " clear, need " + need + ")";
        return clear >= need;
    }

    // ---------------------------------------------------------------- the coverage gate (owner 2026-12-16)

    // Swirly Rock 12-16, TECH team 8: the Starfall's third site, back level 5, stood 8,335 from the
    // start it was sited against (reach 6,282) and hit only targets on its own side. Owner: every
    // cannon must be "able to fire upon and hit" 2 enemy player starts, or 1 start + 1 scouted AFUS
    // cluster, wherever the search takes it. Gathered once per Plan: the enemy starts, the scouted
    // AFUS clusters and the hazard emitters (heavy porc, long-range plasma), O(contacts + ghosts).
    array<AIFloat3> covStarts;
    array<AIFloat3> covCluster;      // each cluster's first member (its centre for grouping and logs)
    array<array<AIFloat3>> covMembers;
    array<AIFloat3> hazPos;
    array<int> hazDef;
    array<float> hazMargin;
    // our structures lost (bombardment), fed by Destroyed; pruned to HazardLossSeconds
    array<AIFloat3> bombPos;
    array<int> bombFrame;

    bool InNames(const array<string> &in names, const CCircuitDef@ d) { return d !is null && names.find(d.GetName()) >= 0; }

    void GatherCoverage()
    {
        covStarts = Lanes::EnemyStarts();
        covCluster.resize(0); covMembers.resize(0);
        hazPos.resize(0); hazDef.resize(0); hazMargin.resize(0);
        const float ar = Global::LolCannon::AreaRadius;
        const int nc = aiBattle.GetGroundContactCount(), ng = aiBattle.GetGhostCount();
        const int defs = ai.GetDefCount();
        for (int i = 0; i < nc + ng; ++i) {
            const int defId = (i < nc) ? aiBattle.GetGroundContactDefId(i) : aiBattle.GetGhostDefId(i - nc);
            if (defId < 1 || defId > defs) continue;   // ai.GetCircuitDef(Id) indexes without a bounds check
            CCircuitDef@ d = ai.GetCircuitDef(defId);
            if (d is null || d.IsMobile()) continue;
            const AIFloat3 p = (i < nc) ? aiBattle.GetGroundContactPos(i) : aiBattle.GetGhostPos(i - nc);
            if (p.x < 0.0f || p.z < 0.0f) continue;
            if (InNames(Global::LolCannon::CoverageClusterDefs, d)) {
                int at = -1;
                for (uint c = 0; c < covCluster.length() && at < 0; ++c)
                    if (MapHelpers::SqDist(covCluster[c], p) <= ar * ar) at = int(c);
                if (at < 0) { covCluster.insertLast(p); covMembers.insertLast(array<AIFloat3>()); at = int(covCluster.length()) - 1; }
                covMembers[at].insertLast(p);
                continue;
            }
            if (!Global::LolCannon::HazardCheck) continue;
            const bool heavy = InNames(Global::LolCannon::HazardHeavyPorc, d);
            if (!heavy && !InNames(Global::LolCannon::HazardBombard, d)) continue;
            hazPos.insertLast(p); hazDef.insertLast(defId);
            hazMargin.insertLast(heavy ? Global::LolCannon::HazardHeavyMargin : Global::LolCannon::HazardBombardMargin);
        }
    }

    // Destroyed: one of our structures died (bombardment evidence for HazardAt)
    void NoteStructureLoss(CCircuitUnit@ u)
    {
        if (!Global::LolCannon::HazardCheck || u is null || u.circuitDef is null || u.circuitDef.IsMobile()) return;
        PruneBomb();
        bombPos.insertLast(u.GetPos(ai.frame)); bombFrame.insertLast(ai.frame);
        if (bombPos.length() > 400) { bombPos.removeAt(0); bombFrame.removeAt(0); }
    }
    void PruneBomb()
    {
        const int from = ai.frame - Global::LolCannon::HazardLossSeconds * SECOND;
        int n = 0;
        while (uint(n) < bombFrame.length() && bombFrame[n] < from) ++n;
        if (n > 0) { bombFrame.removeRange(0, n); bombPos.removeRange(0, n); }
    }

    // "" when p is no hazardous site, else why (owner 2026-12-16: "not hazardous open sites near enemy
    // bombardment or enemy units or enemy heavy porc (pulsar-tier and rattlesnake-tier)"; enemy units are
    // SiteSafety's fight test, asked just before). O(emitters + recent structure losses).
    string HazardAt(const AIFloat3 &in p)
    {
        if (!Global::LolCannon::HazardCheck) return "";
        for (uint i = 0; i < hazPos.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(hazDef[i]);
            if (d is null) continue;
            const float reach = aiBattle.ReachFrom(d, hazPos[i], 0.0f, p, 0.0f) + hazMargin[i];
            if (reach > 0.0f && MapHelpers::SqDist(hazPos[i], p) <= reach * reach)
                return (InNames(Global::LolCannon::HazardBombard, d) ? "under long-range plasma " : "near heavy porc ")
                    + d.GetName() + " at (" + int(hazPos[i].x) + ", " + int(hazPos[i].z) + ")";
        }
        if (Global::LolCannon::HazardStructureLosses > 0 && bombPos.length() > 0) {
            PruneBomb();
            const float r = Global::LolCannon::HazardLossRadius;
            int n = 0;
            for (uint i = 0; i < bombPos.length(); ++i) if (MapHelpers::SqDist(bombPos[i], p) <= r * r) ++n;
            if (n >= Global::LolCannon::HazardStructureLosses)
                return "bombarded: " + n + " of our structures lost within " + int(r) + " in " + Global::LolCannon::HazardLossSeconds + " s";
        }
        return "";
    }

    // The Starfall's high arc (highTrajectory 1) from p (muzzle StarfallMuzzle over the ground) to the ground
    // at q: 0 clear, > 0 the 2-D distance of the first sample whose ground stands above the shell. The high
    // root of g x^2 (1 + t^2) / (2 v^2) - x t + dy = 0 with v^2 / g taken as the gun's flat range (never
    // above the real ballistic range, so the tested arc is never above the real one: conservative); with no
    // solution (beyond that range) the 45-degree arc. Same sampling and clearance as CannonArcBlockClear.
    // Cached as ArcAt. O(dist / ArcStep) height reads.
    float HighArcAt(CCircuitDef@ gun, const AIFloat3 &in from, const AIFloat3 &in to)
    {
        if (ai.frame >= arcCacheUntil) {
            arcCache.deleteAll();
            arcCacheUntil = ai.frame + AiMax(1, Global::LolCannon::ArcCacheSeconds) * SECOND;
        }
        const string key = "h" + gun.id + ":" + int(from.x / 32.0f) + "," + int(from.z / 32.0f) + ":" + int(to.x / 64.0f) + "," + int(to.z / 64.0f);
        double v = 0.0;
        if (arcCache.get(key, v)) { ++arcHits; return float(v); }
        ++arcCalls;
        float r = 0.0f;
        const float dx = to.x - from.x, dz = to.z - from.z;
        const float dist = sqrt(dx * dx + dz * dz);
        if (dist >= 1.0f) {
            const float y0 = AiMax(0.0f, aiBattle.Height(from)) + Global::LolCannon::StarfallMuzzle;
            const float dy = AiMax(0.0f, aiBattle.Height(to)) - y0;
            const float c = dist * dist / (2.0f * AiMax(1.0f, gun.GetMaxRange()));   // g d^2 / (2 v^2)
            const float disc = dist * dist - 4.0f * c * (c + dy);
            const float tanA = (disc >= 0.0f) ? (dist + sqrt(disc)) / (2.0f * c) : 1.0f;
            const float k = (dist * tanA - dy) / (dist * dist);   // y(x) = y0 + x tanA - k x^2 lands on (dist, dy)
            const float s = AiMax(8.0f, Global::LolCannon::ArcStep);
            const float ux = dx / dist, uz = dz / dist;
            const float clear = AiMax(0.0f, Global::LolCannon::ArcClearance);
            for (float x = s; x <= dist - 32.0f && r == 0.0f; x += s) {
                const float ground = aiBattle.Height(AIFloat3(from.x + ux * x, 0.0f, from.z + uz * x));
                const float need = (x <= dist - 96.0f) ? clear : 0.0f;
                if (ground + need > y0 + x * (tanA - k * x)) r = x;
            }
        }
        arcCache.set(key, double(r));
        return r;
    }

    // Can `gun` stood at p fire upon and hit the ground point q? Height-aware reach, then the projectile path
    // (Ragnarok and Calamity: the low arc; Starfall: the high arc). how: "" or why not.
    bool HitsAt(CCircuitDef@ gun, const AIFloat3 &in p, const AIFloat3 &in q, string &out how)
    {
        how = "";
        const float reach = ReachTo(gun, p, q);
        const float d2 = MapHelpers::SqDist(p, q);
        if (reach <= 0.0f || d2 > reach * reach) { how = "out of reach (" + int(sqrt(d2)) + " vs " + int(reach) + ")"; return false; }
        const float muzzle = ArcMuzzle(gun);
        float r = 0.0f;
        if (muzzle >= 0.0f) r = ArcAt(gun, p, q, muzzle);
        else if (Global::LolCannon::StarfallArcCheck && gun.GetName() == "legstarfall") r = HighArcAt(gun, p, q);
        if (r != 0.0f) { how = "arc " + ArcWord(r); return false; }
        return true;
    }

    // CoverageStarts, or every enemy start when fewer exist (a team of one: its start alone qualifies)
    int NeedStarts() { return AiMax(1, AiMin(Global::LolCannon::CoverageStarts, int(covStarts.length()))); }

    // Reach alone (the candidate pre-filter while the rings are laid): how many enemy starts, and whether one
    // AFUS cluster member, lie within height-aware reach of p. O(starts + cluster members), flat bound first.
    bool CoverReachOnly(CCircuitDef@ gun, const AIFloat3 &in p, float bound)
    {
        int n = 0;
        for (uint i = 0; i < covStarts.length(); ++i) {
            const float d2 = MapHelpers::SqDist(p, covStarts[i]);
            if (d2 > bound * bound) continue;
            const float reach = ReachTo(gun, p, covStarts[i]);
            if (d2 <= reach * reach) ++n;
        }
        if (n >= NeedStarts()) return true;
        if (n < Global::LolCannon::CoverageStartsWithCluster || Global::LolCannon::CoverageClusters <= 0) return false;
        for (uint c = 0; c < covMembers.length(); ++c)
            for (uint m = 0; m < covMembers[c].length(); ++m) {
                const float d2 = MapHelpers::SqDist(p, covMembers[c][m]);
                if (d2 > bound * bound) continue;
                const float reach = ReachTo(gun, p, covMembers[c][m]);
                if (d2 <= reach * reach) return true;
            }
        return false;
    }

    // The gate: true when p hits CoverageStarts enemy starts, or CoverageStartsWithCluster starts plus
    // CoverageClusters scouted AFUS clusters (a cluster within AreaRadius of a start hit does not count
    // again). what: the hits and misses, for the site / no-site lines. At most starts + members cached arcs.
    bool Covers(CCircuitDef@ gun, const AIFloat3 &in p, string &out what, AIFloat3 &out aim)
    {
        what = "";
        aim = AIFloat3(-1.0f, 0.0f, -1.0f);
        array<AIFloat3> hit;
        string miss = "";
        for (uint i = 0; i < covStarts.length(); ++i) {
            string how;
            if (HitsAt(gun, p, covStarts[i], how)) {
                // the site's target (layout facing, one cannon per start): the nearest start it hits
                if (aim.x < 0.0f || MapHelpers::SqDist(p, covStarts[i]) < MapHelpers::SqDist(p, aim)) aim = covStarts[i];
                hit.insertLast(covStarts[i]); what += (what.length() > 0 ? " " : "") + "start (" + int(covStarts[i].x) + ", " + int(covStarts[i].z) + ")"; }
            else if (miss.length() == 0 && how.substr(0, 3) == "arc") miss = "start (" + int(covStarts[i].x) + ", " + int(covStarts[i].z) + ") " + how;
            if (int(hit.length()) >= NeedStarts()) {
                for (uint j = i + 1; j < covStarts.length(); ++j)   // a nearer start further down the list
                    if (MapHelpers::SqDist(p, covStarts[j]) < MapHelpers::SqDist(p, aim) && HitsAt(gun, p, covStarts[j], how)) aim = covStarts[j];
                return true;
            }
        }
        int clusters = 0;
        if (int(hit.length()) >= Global::LolCannon::CoverageStartsWithCluster && Global::LolCannon::CoverageClusters > 0) {
            const float ar = Global::LolCannon::AreaRadius;
            for (uint c = 0; c < covMembers.length() && clusters < Global::LolCannon::CoverageClusters; ++c) {
                bool onStart = false;
                for (uint h = 0; h < hit.length() && !onStart; ++h) onStart = MapHelpers::SqDist(hit[h], covCluster[c]) <= ar * ar;
                if (onStart) continue;
                for (uint m = 0; m < covMembers[c].length(); ++m) {
                    string how;
                    if (!HitsAt(gun, p, covMembers[c][m], how)) continue;
                    ++clusters;
                    what += " AFUS cluster (" + int(covCluster[c].x) + ", " + int(covCluster[c].z) + ")";
                    break;
                }
            }
        }
        const bool ok = int(hit.length()) >= Global::LolCannon::CoverageStartsWithCluster && clusters >= Global::LolCannon::CoverageClusters;
        if (!ok) what = hit.length() + " start(s)" + (what.length() > 0 ? " [" + what + "]" : "") + ", " + clusters + " AFUS cluster(s) of "
            + covCluster.length() + " scouted" + (miss.length() > 0 ? "; " + miss : "");
        return ok;
    }

    // The back level's ring shift: under the coverage gate the rings never move past reach, so the
    // shift stops once the band's inner margin reaches 0 (every further level is the same band).
    float BackFor(int level)
    {
        const float back = LolCannonMath::BackShift(level, Global::LolCannon::SiteBackStep);
        return Global::LolCannon::CoverageGate ? AiMin(back, AiMax(0.0f, Global::LolCannon::SiteRangeMarginMin)) : back;
    }

    bool Plan()
    {
        // owner 2026-12-15: the step-back limit lasts StepCapResetSeconds; then the search starts at the front again
        if (SiteSafety::CapExpired(stepCap, stepCapFrame)) {
            GenericHelpers::LogUtil("[LolCannon] the step-back cap " + int(stepCap) + " from home is lifted after "
                + Global::SiteSafety::StepCapResetSeconds + " s (back level " + Level() + " -> 0): our forces may have moved forward", 1);
            stepCap = -1.0f; stepCapFrame = -1; fails = 0;
        }
        CCircuitDef@ gun = Gun();
        CCircuitDef@ nano = Nano();
        CCircuitDef@ st = Store();
        if (gun is null || nano is null || st is null) return false;
        string targetWhy;
        const array<AIFloat3> starts = TargetStarts(targetWhy);
        if (starts.length() == 0) {
            GenericHelpers::LogUtil("[LolCannon] no enemy start to site against (" + (targetWhy == "" ? "none known" : targetWhy) + "); site search retried in 30 s", 1);
            return false;
        }
        const AIFloat3 home = Home();
        const float range = gun.GetMaxRange();
        const float margin = 160.0f;
        // further back after repeated failures: the rings move out, past the cannon's reach if need be
        const int level = Level();
        // owner 2026-12-16: under the coverage gate the rings move out only up to the reach (BackFor)
        const bool gate = Global::LolCannon::CoverageGate;
        const float back = BackFor(level);
        const float marginMin = Global::LolCannon::SiteRangeMarginMin - back, marginMax = Global::LolCannon::SiteRangeMarginMax - back;
        const string backWhy = (level == 0) ? "" : "; back level " + level + " (rings " + int(back) + " further out after " + fails
            + " failures" + (marginMin < 0.0f ? ", the enemy start may be out of reach" : (gate ? ", never past reach" : "")) + ")";
        if (gate) GatherCoverage();
        // the reach pre-filter's flat bound: no gun reaches past its flat range x SiteReachOuter (hilltops included)
        const float coverBound = range * AiMax(1.0f, Global::LolCannon::SiteReachOuter);
        int coverSkips = 0;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        // The SiteProbes candidates nearest home, kept sorted (insertion; n = starts x rings x angles).
        array<AIFloat3> best; array<float> bestD; array<int> bestF, bestS;
        // candidates kept: SiteProbes x 4 nearest home; SiteProbes of them may be tried
        const int probes = AiMax(1, Global::LolCannon::SiteProbes) * 4;
        // owner 2026-11-24: with SiteHeightReach the rings span SiteReachInner..SiteReachOuter of the
        // flat range and each candidate is kept only where its own height-aware reach to the start
        // puts the start between reach - marginMax and reach - marginMin (higher ground: further out)
        const bool heightReach = Global::LolCannon::SiteHeightReach;
        const float ringRange = heightReach ? range * AiMax(1.0f, Global::LolCannon::SiteReachOuter) : range;
        const float ringMarginMax = heightReach ? AiMax(marginMax, ringRange - range * AiMin(1.0f, Global::LolCannon::SiteReachInner) + marginMax) : marginMax;
        int heightSkips = 0;
        for (uint s = 0; s < starts.length(); ++s) {
            for (int k = 0; ; ++k) {
                const float r = LolCannonMath::RingRadius(ringRange, marginMin, ringMarginMax, Global::LolCannon::SiteRangeStep, k);
                if (r < 0.0f) break;
                for (int a = 0; a < Global::LolCannon::SiteAngles; ++a) {
                    const float ang = float(a) * 6.2831853f / float(AiMax(1, Global::LolCannon::SiteAngles));
                    const AIFloat3 p(starts[s].x + cos(ang) * r, 0.0f, starts[s].z + sin(ang) * r);
                    if (p.x < margin || p.z < margin || p.x > w - margin || p.z > h - margin) continue;
                    if (heightReach) {
                        const float reach = ReachTo(gun, p, starts[s]);
                        if (r > reach - marginMin || r < reach - marginMax) { ++heightSkips; continue; }
                    }
                    const float d = MapHelpers::SqDist(p, home);
                    if (int(best.length()) >= probes && d >= bestD[best.length() - 1]) continue;
                    // owner 2026-12-16: only candidates with 2 starts (or 1 + an AFUS cluster) in reach are kept
                    if (gate && !CoverReachOnly(gun, p, coverBound)) { ++coverSkips; continue; }
                    uint at = best.length();
                    while (at > 0 && bestD[at - 1] > d) --at;
                    best.insertAt(at, p); bestD.insertAt(at, d);
                    bestF.insertAt(at, LolCannonMath::Facing(starts[s].x - p.x, starts[s].z - p.z));
                    bestS.insertAt(at, int(s));
                    if (int(best.length()) > probes) { best.removeLast(); bestD.removeLast(); bestF.removeLast(); bestS.removeLast(); }
                }
            }
        }
        // owner 2026-12-16: candidates between pairs of enemy starts. Round the midpoint M of a target start A
        // and any other enemy start B (|AB| < 2 x range), at radius rho both lie within sqrt(rho^2 + (|AB|/2)^2)
        // of the spots across the AB line: rings of rho = sqrt(range^2 - (|AB|/2)^2) - margin, so 2-start sites
        // exist where neither start's own ring has one. Each candidate faces M and is sited against A.
        int pairRings = 0;
        if (gate && Global::LolCannon::PairCandidates) {
            for (uint s = 0; s < starts.length(); ++s) {
                for (uint o = 0; o < covStarts.length(); ++o) {
                    const float half2 = MapHelpers::SqDist(starts[s], covStarts[o]) * 0.25f;
                    if (half2 < 1.0f || half2 >= ringRange * ringRange * 0.9f) continue;   // the same start, or too far apart
                    // each unordered pair once when both are target starts
                    bool seen = false;
                    for (uint e = 0; e < s && !seen; ++e) seen = MapHelpers::SqDist(starts[e], covStarts[o]) < 1.0f;
                    if (seen) continue;
                    const AIFloat3 mid((starts[s].x + covStarts[o].x) * 0.5f, 0.0f, (starts[s].z + covStarts[o].z) * 0.5f);
                    const float pairRange = sqrt(ringRange * ringRange - half2);
                    ++pairRings;
                    for (int k = 0; ; ++k) {
                        const float r = LolCannonMath::RingRadius(pairRange, marginMin, ringMarginMax, Global::LolCannon::SiteRangeStep, k);
                        if (r < 0.0f) break;
                        for (int a = 0; a < Global::LolCannon::SiteAngles; ++a) {
                            const float ang = float(a) * 6.2831853f / float(AiMax(1, Global::LolCannon::SiteAngles));
                            const AIFloat3 p(mid.x + cos(ang) * r, 0.0f, mid.z + sin(ang) * r);
                            if (p.x < margin || p.z < margin || p.x > w - margin || p.z > h - margin) continue;
                            const float d = MapHelpers::SqDist(p, home);
                            if (int(best.length()) >= probes && d >= bestD[best.length() - 1]) continue;
                            if (!CoverReachOnly(gun, p, coverBound)) { ++coverSkips; continue; }
                            uint at = best.length();
                            while (at > 0 && bestD[at - 1] > d) --at;
                            best.insertAt(at, p); bestD.insertAt(at, d);
                            bestF.insertAt(at, LolCannonMath::Facing(mid.x - p.x, mid.z - p.z));
                            bestS.insertAt(at, int(s));
                            if (int(best.length()) > probes) { best.removeLast(); bestD.removeLast(); bestF.removeLast(); bestS.removeLast(); }
                        }
                    }
                }
            }
        }
        // FRONT runs no layout: the reservations are taken for the search only.
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        unpinnedOrders = !layoutOn;
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) {
            GenericHelpers::LogUtil("[LolCannon] the profile's layout gate is closed; no site can be measured", 1);
            return false;
        }
        int scored = 0, tried = 0;
        // owner 2026-11-19: terrain blockers on the low arc (Ragnarok, Calamity)
        const bool arcOn = ArcMuzzle(gun) >= 0.0f;
        if (arcOn && !gate) RankArcTargets();
        arcCalls = 0; arcHits = 0;
        int skipArc = 0, skipCover = 0, skipHazard = 0;
        string firstArc = "", siteArc = "", firstCover = "", firstHazard = "";
        AIFloat3 coverAim(-1.0f, 0.0f, -1.0f);   // under the gate: the nearest start the candidate hits
        // the clearing candidates' targets: starts, plus (under the gate) each kept candidate's nearest start hit
        array<AIFloat3> clrTargets = starts;
        refusedGun = 0; shortTurrets = 0; bestTurrets = 0;
        bool found = false;
        skipResource = 0; skipLayout = 0; skipFailed = 0;
        int skipPorc = 0, firstPorc = -1, skipBar = 0, skipIsland = 0;
        // owner 2026-12-15: never further forward than a site given up; our side, no live fight, a safe flight
        int skipForward = 0, skipUnsafe = 0;
        string firstUnsafe = "";
        // owner 2026-11-18: candidates refused only for what stands on them (footprint not free, ground
        // score short, cannon not reserving, turrets short), nearest home first, for LolCannonClear
        const bool mayClear = LolCannonClear::MayClear();
        array<AIFloat3> clr; array<int> clrF, clrS; array<float> clrD;
        const int clearKeep = mayClear ? AiMax(0, Global::LolCannon::ClearProbes) : 0;
        bool clearTried = false;   // PickClear ran this search (a free site ClearPreferElmos further from home than a blocked one)
        for (uint i = 0; i < best.length() && !found && tried < Global::LolCannon::SiteProbes; ++i) {
            if (NearFailed(best[i])) { ++skipFailed; continue; }
            if (Barred(best[i])) { ++skipBar; continue; }
            // owner 2026-12-08: a ring spot our land constructors cannot walk to (island, cliff-ringed plateau)
            // is never a site; one cached sector test per candidate (LandRoute::GroundReach)
            if (!LandRoute::GroundReach(home, best[i], 200.0f)) { ++skipIsland; continue; }
            const int porcAt = PorcOver(best[i]);
            if (porcAt >= 0) { if (skipPorc++ == 0) firstPorc = porcAt; continue; }
            if (aiTerrainMgr.IsZoneAlly(best[i])) continue;
            if (stepCap >= 0.0f && bestD[i] > stepCap * stepCap) { ++skipForward; continue; }
            {
                const string unsafe = SiteSafety::Refuse(best[i], home, Global::SiteSafety::CannonAirRouteThreat);
                if (unsafe.length() > 0) {
                    if (skipUnsafe++ == 0) firstUnsafe = "(" + int(best[i].x) + ", " + int(best[i].z) + ") " + unsafe;
                    continue;
                }
            }
            if (gate) {
                // owner 2026-12-16: hazardous open sites (heavy porc, long-range plasma, bombardment) are refused
                const string haz = HazardAt(best[i]);
                if (haz.length() > 0) {
                    if (skipHazard++ == 0) firstHazard = "(" + int(best[i].x) + ", " + int(best[i].z) + ") " + haz;
                    continue;
                }
                // the coverage gate, before the footprint tests: a site that hits too little is never cleared either
                string coverWhy;
                if (!Covers(gun, best[i], coverWhy, coverAim)) {
                    if (skipCover++ == 0) firstCover = "(" + int(best[i].x) + ", " + int(best[i].z) + "): " + coverWhy;
                    continue;
                }
                siteArc = coverWhy;
            } else if (arcOn) {
                // before the footprint tests: terrain no clearing can fix keeps a candidate off the clear list too
                string arcWhy;
                if (!ArcOk(gun, best[i], starts[bestS[i]], range, arcWhy)) {
                    if (skipArc++ == 0) firstArc = "(" + int(best[i].x) + ", " + int(best[i].z) + "): " + arcWhy;
                    continue;
                }
                siteArc = arcWhy;
            }
            const bool keepForClear = int(clr.length()) < clearKeep && !LolCannonClear::Failed(best[i]);
            int clrT = bestS[i];
            if (keepForClear && gate && coverAim.x >= 0.0f) { clrTargets.insertLast(coverAim); clrT = int(clrTargets.length()) - 1; }
            const int layoutSkips = skipLayout;
            if (!GunGroundFree(gun, best[i], bestF[i])) {
                if (keepForClear && skipLayout > layoutSkips) {
                    clr.insertLast(best[i]); clrF.insertLast(bestF[i]); clrS.insertLast(clrT); clrD.insertLast(bestD[i]);
                }
                continue;
            }
            // a better (nearer) site behind the front: a blocked candidate ClearPreferElmos nearer home than
            // this free-looking one is cleared instead, when one is clearable
            if (IsFront() && !Global::LolCannon::ClearPreferOpen && !clearTried && clr.length() > 0 && sqrt(bestD[i]) > sqrt(clrD[0]) + Global::LolCannon::ClearPreferElmos) {
                clearTried = true;
                const float within = sqrt(bestD[i]) - Global::LolCannon::ClearPreferElmos;
                if (PickClear(gun, nano, st, clr, clrF, clrS, clrD, clrTargets, targetWhy + backWhy, within * within)) {
                    LolCannonClear::Log("clearing instead of the free candidate at (" + int(best[i].x) + ", " + int(best[i].z) + "), "
                        + int(sqrt(bestD[i])) + " from home");
                    break;
                }
            }
            ++scored;
            const float score = GroundScore(gun, nano, st, best[i], bestF[i]);
            if (score < Global::LolCannon::SiteMinScore) {
                if (keepForClear) { clr.insertLast(best[i]); clrF.insertLast(bestF[i]); clrS.insertLast(clrT); clrD.insertLast(bestD[i]); }
                continue;
            }
            ++tried;
            found = TrySite(gun, nano, st, best[i], bestF[i], layoutOn);
            if (!found && keepForClear) { clr.insertLast(best[i]); clrF.insertLast(bestF[i]); clrS.insertLast(clrT); clrD.insertLast(bestD[i]); }
            if (found) {
                // the turret block and the storage strip stand beside the cannon: under porc they die first.
                // owner 2026-11-15: every footprint of the layout is checked, and a site in a barred
                // (abandoned) area is refused too; neither counts toward SiteProbes "tried"
                const bool barred = Barred(site) || Barred(blockCentre) || Barred(stripCentre);
                const int blockPorc = barred ? -1 : LayoutPorc();
                if (barred || blockPorc >= 0) {
                    if (barred) ++skipBar;
                    else if (skipPorc++ == 0) firstPorc = blockPorc;
                    --tried;
                    aiTerrainMgr.ReleaseReservation(gunRes); gunRes = -1;
                    ReleaseAll(turretRes); ReleaseAll(storeRes);
                    turretRes.resize(0); storeRes.resize(0);
                    found = false;
                }
            }
            if (found) { siteTarget = (gate && coverAim.x >= 0.0f) ? coverAim : starts[bestS[i]]; siteLevel = level; }
            if (found)
                GenericHelpers::LogUtil("[LolCannon] site for " + gun.GetName() + " (range " + int(range) + ") at (" + int(site.x) + ", " + int(site.z)
                    + "), facing " + facing + ", " + int(sqrt(bestD[i])) + " from home, ground " + int(score * 100.0f) + "%; "
                    + turretPos.length() + " turrets and " + storePos.length() + " " + st.GetName() + " beside it ("
                    + storesReserved + " storage slots reserved)"
                    + (layoutOn ? " (reserved)" : " (FRONT: cannon, turret block and storage strip held, orders unpinned)") + "; against the enemy spawn at (" + int(siteTarget.x) + ", "
                    + int(siteTarget.z) + "), " + int(sqrt(MapHelpers::SqDist(site, siteTarget))) + " away, height-aware reach " + int(ReachTo(gun, site, siteTarget))
                    + " (ground " + int(aiBattle.Height(site)) + " here, " + int(aiBattle.Height(siteTarget)) + " there; " + heightSkips + " ring spots out of reach skipped): " + targetWhy + backWhy
                    + (skipPorc > 0 ? "; " + skipPorc + " nearer candidate(s) under enemy porc (first: " + aiBattle.DescribeEnemy(firstPorc) + ")" : "")
                    + (skipBar > 0 ? "; " + skipBar + " nearer candidate(s) in an abandoned site's barred area" : "")
                    + (skipUnsafe > 0 ? "; " + skipUnsafe + " nearer candidate(s) unsafe (first " + firstUnsafe + ")" : "")
                    + (stepCap >= 0.0f ? "; step-back cap " + int(stepCap) + " from home (" + skipForward + " further skipped)" : "")
                    + (gate ? "; covers " + siteArc + (skipCover > 0 ? "; " + skipCover + " nearer candidate(s) hit too little (first " + firstCover + ")" : "")
                        + (skipHazard > 0 ? "; " + skipHazard + " nearer candidate(s) hazardous (first " + firstHazard + ")" : "")
                        + " [" + arcCalls + " arcs, " + arcHits + " cached; " + coverSkips + " ring spots with too little in reach, " + pairRings + " start pairs]"
                    : (arcOn ? "; arc " + siteArc + (skipArc > 0 ? "; " + skipArc + " nearer candidate(s) terrain-blocked (first " + firstArc + ")" : "")
                        + " [" + arcCalls + " arcs, " + arcHits + " cached, " + arcTargets.length() + " roster targets]" : "")), 1);
        }
        if (!found && refusedGun > 0) {
            // one non-quiet try: native logs "RESERVE: refused <def> ...: <why>" (terrain, a blocked cell, the engine's ground test)
            const int probe = aiTerrainMgr.ReserveBuilding(gun, firstRefused, firstRefusedF);
            if (probe >= 0) aiTerrainMgr.ReleaseReservation(probe);
            GenericHelpers::LogUtil("[LolCannon] first refused cannon spot (" + int(firstRefused.x) + ", " + int(firstRefused.z) + ") facing "
                + firstRefusedF + ": " + (probe >= 0 ? "reserves without the pre-check (zone, ally layout or exit lane)" : "see the RESERVE line above"), 1);
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        // owner 2026-11-18: no free site; the nearest blocked one our crews may clear starts a round
        if (!found && clr.length() > 0 && !LolCannonClear::Active()) {
            PickClear(gun, nano, st, clr, clrF, clrS, clrD, clrTargets, targetWhy + backWhy, 1.0e30f);
            if (yieldFound) { yieldFound = false; found = true; }   // a site freed by a gantry plan's yield, reserved
        }
        // owner 2026-12-18: a search with turrets short and no site is a deny; enough in a row turn the split blocks on
        if (found && !altBlock) blockDenies = 0;
        else if (!found && shortTurrets > 0) {
            ++blockDenies;
            if (Global::LolCannon::AltBlocks && blockDenies == AiMax(1, Global::LolCannon::AltBlockAfterDenies))
                GenericHelpers::LogUtil("[LolCannon] alternate turret blocks on after " + blockDenies + " searches with turrets short", 1);
        }
        if (!found)
            GenericHelpers::LogUtil("[LolCannon] no site for " + gun.GetName() + " (range " + int(range) + ") just inside reach of "
                + starts.length() + " enemy start(s): " + best.length() + " candidates (" + heightSkips + " ring spots out of height-aware reach), " + scored + " scored, " + tried
                + " tried (cannon refused " + refusedGun + ", turrets short " + shortTurrets + ", best " + bestTurrets + "/"
                + Global::LolCannon::MinTurrets + "); skipped: " + skipResource + " on metal/geo spots, " + skipLayout
                + " on ally layouts, reservations or structures, " + skipFailed + " near a failed site, " + skipPorc + " under enemy porc, "
                + skipBar + " in a barred area, " + skipIsland + " out of land reach, " + skipUnsafe + " unsafe"
                + (skipUnsafe > 0 ? " (first " + firstUnsafe + ")" : "")
                + (stepCap >= 0.0f ? ", " + skipForward + " further from home than the step-back cap " + int(stepCap) : "")
                + (gate ? ", " + skipHazard + " hazardous" + (skipHazard > 0 ? " (first " + firstHazard + ")" : "")
                    + ", " + skipCover + " hitting too little (need " + NeedStarts() + " enemy starts, or "
                    + Global::LolCannon::CoverageStartsWithCluster + " + " + Global::LolCannon::CoverageClusters + " scouted AFUS cluster; "
                    + covStarts.length() + " starts, " + covCluster.length() + " clusters known)" + (skipCover > 0 ? " (first " + firstCover + ")" : "")
                    + " [" + arcCalls + " arcs, " + arcHits + " cached; " + coverSkips + " ring spots with too little in reach, " + pairRings + " start pairs]"
                : (arcOn ? ", " + skipArc + " terrain-blocked" + (skipArc > 0 ? " (first " + firstArc + ")" : "")
                    + " [" + arcCalls + " arcs, " + arcHits + " cached, " + arcTargets.length() + " roster targets]" : ""))
                + (clr.length() > 0 ? "; " + clr.length() + " blocked by structures kept for clearing"
                    + (LolCannonClear::Ours() ? " (clearing " + LolCannonClear::At(LolCannonClear::site) + ")" : " (none clearable)") : "")
                + (firstPorc >= 0 ? " (first: " + aiBattle.DescribeEnemy(firstPorc) + ")" : "") + backWhy
                + (gate ? "; no cannon is ordered" : "") + "; retry in 30 s", 1);
        return found;
    }

    // ---------------------------------------------------------------- clearing (owner 2026-11-18)

    // The site's rectangle as GroundScore measures it (the cannon, the turret block on either hand and
    // the storage strip), + 16 elmos: half across / along the facing, and the same as world half x / z.
    void SiteRect(CCircuitDef@ gun, CCircuitDef@ nano, CCircuitDef@ st, int f, float &out halfAcross, float &out halfAlong,
        float &out hx, float &out hz)
    {
        const float gunHalf = LolCannonMath::Pitch(Layout::Across(gun, f)) * 0.5f;
        const float blockW = float(Global::LolCannon::TurretCols) * LolCannonMath::Pitch(Layout::Across(nano, f));
        const float stripW = float(Global::LolCannon::StorageCols) * LolCannonMath::Pitch(Layout::Across(st, f));
        halfAcross = gunHalf + BlockGap() + AiMax(blockW, stripW) + 16.0f;
        const float blockL = float(Global::LolCannon::TurretRows) * LolCannonMath::Pitch(Layout::Along(nano, f));
        const float stripL = float(LolCannonMath::Rows(StoresNeeded(), Global::LolCannon::StorageCols)) * LolCannonMath::Pitch(Layout::Along(st, f));
        halfAlong = AiMax(LolCannonMath::Pitch(Layout::Along(gun, f)), AiMax(blockL, stripL)) * 0.5f + 16.0f;
        hx = ((f & 1) == 0) ? halfAcross : halfAlong;
        hz = ((f & 1) == 0) ? halfAlong : halfAcross;
    }

    // Owner 2026-11-24: 17 live clearing rounds reclaimed their blockers and none reserved its site: the
    // candidates kept for clearing were refused for reserved ground too (our layout zones and slots, the
    // allies' plans, factory lanes), and reclaim frees none of that. Before a round, the site must pass:
    // the cannon (one of TrySite's slides) and MinTurrets turrets of either hand reserve once `own` (our
    // blockers) and, allyGo, the allied structures on them are gone (native ClearedReserveBlock, which
    // lifts their marks for the test only). "" passes, else why ("cannon: ..." / "turrets 9/16: ...").
    // allyNames collects each allied structure over them ("name:id"). Also names what still holds a
    // cleared site that is refused (own empty, allyGo false), so a fresh reservation over the reclaimed
    // ground shows by name. O(5 slides x (1 + 2 x turret slots)) native tests; only when no free site.
    string ReservedAfterClear(CCircuitDef@ gun, CCircuitDef@ nano, CCircuitDef@ st, const AIFloat3 &in p, int f,
        const array<int> &in own, bool allyGo, array<string> &inout allyNames)
    {
        const AIFloat3 side = Layout::Side(f), fwd = Layout::Fwd(f);
        const float w = LolCannonMath::Pitch(Layout::Across(gun, f));
        const array<float> slide = { 0.0f, 0.5f, -0.5f, 1.0f, -1.0f };
        string first = "";
        string turretWhy = "";
        int best = -1;
        string ad;
        for (uint k = 0; k < slide.length(); ++k) {
            const AIFloat3 q = At(p, side, slide[k] * w, fwd, 0.0f);
            const string why = aiTerrainMgr.ClearedReserveBlock(gun, q, f, own, allyGo, ad);
            AddAllyNames(ad, allyNames);
            if (why.length() > 0) { if (first.length() == 0) first = why; continue; }
            const AIFloat3 gp = aiTerrainMgr.CanonicalBuildPosition(gun, q, f);
            for (int h = 0; h < 2; ++h) {
                array<AIFloat3> tc, sc;
                AIFloat3 bc, stc;
                Slots(gun, nano, st, gp, f, (h == 0) ? 1.0f : -1.0f, tc, sc, bc, stc);
                int nFree = 0;
                string firstT = "";
                for (uint j = 0; j < tc.length(); ++j) {
                    const string tw = aiTerrainMgr.ClearedReserveBlock(nano, tc[j], f, own, allyGo, ad);
                    AddAllyNames(ad, allyNames);
                    if (tw.length() == 0) ++nFree;
                    else if (firstT.length() == 0) firstT = tw;
                }
                if (nFree >= Global::LolCannon::MinTurrets) return "";
                if (nFree > best) { best = nFree; turretWhy = firstT; }
            }
        }
        if (best >= 0) return "turrets " + best + "/" + Global::LolCannon::MinTurrets + ": " + turretWhy;
        return "cannon: " + (first.length() > 0 ? first : "no footprint");
    }
    void AddAllyNames(const string &in list, array<string> &inout names)
    {
        if (list.length() == 0) return;
        array<string>@ parts = list.split(",");
        for (uint i = 0; i < parts.length(); ++i) if (parts[i].length() > 0 && names.find(parts[i]) < 0) names.insertLast(parts[i]);
    }
    string JoinNames(const array<string> &in names)
    {
        string r = "";
        for (uint i = 0; i < names.length(); ++i) r += (i > 0 ? " " : "") + names[i];
        return r;
    }

    // From Plan, no free site: the nearest kept candidate that stands behind the front, on flat ground off
    // metal/geo spots, with only clearable structures of ours (or, once a cannon, none of ours: the allied
    // SMRTBARbs are asked) starts a clearing round. O(our units) once + O(cells) per candidate.
    bool allyOnlyAsked = false;
    // owner 2026-12-18 (SitePriority): a candidate freed by a gantry plan's yield with nothing of ours left on it
    // was reserved by TryCleared at once (no round): Plan takes it as found
    bool yieldFound = false;
    bool PickClear(CCircuitDef@ gun, CCircuitDef@ nano, CCircuitDef@ st, const array<AIFloat3> &in cand, const array<int> &in candF,
        const array<int> &in candS, const array<float> &in candD, const array<AIFloat3> &in starts, const string &in why, float maxSqD)
    {
        LolCannonClear::SetKeepAround();   // our finished cannons and LRPC blocks keep their turret blocks
        LolCannonClear::judgeRound = LolCannonClear::roundsThisCannon + 1;   // T3 unstick's list for the round to run
        LolCannonClear::Index();
        SitePriority::NewSearch();
        yieldFound = false;
        LolCannonClear::pFirstKept = "";
        LolCannonClear::pKeptShown = 0;
        int front = 0, kept = 0, many = 0, ground = 0, allyOnly = 0, reserved = 0;
        string firstReserved = "";
        bool allies = false;   // an allied SMRTBARb that could answer an "lc." request
        array<Team::Roster::Entry@>@ roster = Team::Roster::All();
        for (uint i = 0; i < roster.length() && !allies; ++i) allies = roster[i] !is null && roster[i].teamId != ai.teamId;
        array<int> hit;
        for (uint i = 0; i < cand.length() && candD[i] < maxSqD; ++i) {
            const AIFloat3 p = cand[i];
            const int f = candF[i];
            float hA, hL, hx, hz;
            SiteRect(gun, nano, st, f, hA, hL, hx, hz);
            const float gA = LolCannonMath::Pitch(Layout::Across(gun, f)) * 0.5f, gL = LolCannonMath::Pitch(Layout::Along(gun, f)) * 0.5f;
            if (aiTerrainMgr.IsResourceAreaBlocked(p, f, gA, gL)
                || aiTerrainMgr.FlatFraction(p, f, hA, hL, Global::RoleSettings::Tech::LayoutBoxMaxSlope) < Global::LolCannon::SiteMinScore) { ++ground; continue; }
            float metal = 0.0f;
            const int n = LolCannonClear::Assess(p, starts[candS[i]], p, hx, hz, hit, metal);
            if (n == -2) { ++front; continue; }
            if (n == -1) { ++kept; continue; }
            if (n == -3) { ++many; continue; }
            // owner 2026-11-24: reserved ground reclaim cannot free refuses the site here, before any round
            array<int> own;
            for (uint j = 0; j < hit.length(); ++j) {
                CCircuitUnit@ b = LolCannonClear::sUnit[hit[j]];
                if (ai.IsOwnedUnit(b)) own.insertLast(b.id);
            }
            array<string> allyNames;
            string held = ReservedAfterClear(gun, nano, st, p, f, own, true, allyNames);
            // owner 2026-12-18: past 2 gantries and 600 M/s, our unstarted gantry plans on the site give it up
            // (SitePriority::Yield releases them; tested again at once, no task dispatch between)
            bool yielded = false;
            if (held.length() > 0 && SitePriority::Yield(SitePriority::LOL, p, hx, hz) > 0) {
                yielded = true;
                allyNames.resize(0);
                held = ReservedAfterClear(gun, nano, st, p, f, own, true, allyNames);
                SitePriority::Log("lolcannon site " + LolCannonClear::At(p) + (held.length() == 0 ? " passes after the yield" : " still refused: " + held));
            }
            if (held.length() > 0) {
                if (yielded) LolCannonClear::failed.insertLast(p);   // the gantry plan stays released and re-plans elsewhere
                if (reserved++ == 0) firstReserved = LolCannonClear::At(p) + " " + held;
                continue;
            }
            // an allied structure the allies never hand over (not on the "lc." list) keeps the site
            string allyKeep = "";
            for (uint a = 0; a < allyNames.length() && allyKeep.length() == 0; ++a) {
                array<string>@ nm = allyNames[a].split(":");
                if (!LolCannonClear::KeyKind("lc.", nm[0])) allyKeep = allyNames[a];
            }
            if (allyKeep.length() > 0) {
                if (LolCannonClear::pKeptShown < 4) {
                    LolCannonClear::pFirstKept += (LolCannonClear::pKeptShown > 0 ? "; " : "") + "allied " + allyKeep + " not on the list";
                    ++LolCannonClear::pKeptShown;
                }
                ++kept;
                continue;
            }
            // nothing of ours there: allied structures only (asked for), or nothing at all (refused for the
            // engine's ground, which no round fixes)
            if (n == 0 && (!allies || allyNames.length() == 0)) {
                // freed by the yield with nothing of ours on it: no round, the site is tried at once
                if (yielded) {
                    LolCannonClear::site = p; LolCannonClear::facing = f; LolCannonClear::startIndex = candS[i];
                    LolCannonClear::target = starts[candS[i]];
                    if (TryCleared()) { yieldFound = true; return false; }
                    LolCannonClear::failed.insertLast(p);
                }
                ++allyOnly;
                continue;
            }
            ++LolCannonClear::nPicks;
            string how;
            const string pick = "candidate " + (i + 1) + " of " + cand.length() + ", " + int(sqrt(candD[i])) + " from home, "
                + int(LolCannonClear::SiteBehind(p, starts[candS[i]], how)) + " behind the front (" + how + "), against (" + int(starts[candS[i]].x) + ", "
                + int(starts[candS[i]].z) + "), " + LolCannonClear::CannonsStanding() + " lolcannon(s) on our team"
                + (i > 0 ? "; nearer: " + front + " in front, " + kept + " with a kept structure"
                + (LolCannonClear::pFirstKept.length() > 0 ? " (" + LolCannonClear::pFirstKept + ")" : "") + ", " + many + " too many, "
                + ground + " ground, " + allyOnly + " none of ours, " + reserved + " on reserved ground"
                + (firstReserved.length() > 0 ? " (first " + firstReserved + ")" : "") : "")
                + "; reserves once cleared (" + own.length() + " of ours" + (allyNames.length() > 0 ? ", allied " + JoinNames(allyNames) : "") + ")";
            if (LolCannonClear::Start(p, f, candS[i], starts[candS[i]], p, hx, hz, hit, pick, gun)) return true;
            // owner 2026-12-18 (Hellas Basin 12-17: the lease refused 3 times for our own held gantry zone): the
            // lease over the whole rectangle refused for our unstarted gantry plans: they yield, and Start once more
            if (LolCannonClear::leaseRefused && SitePriority::Yield(SitePriority::LOL, p, hx, hz) > 0) {
                const bool ok = LolCannonClear::Start(p, f, candS[i], starts[candS[i]], p, hx, hz, hit, pick + "; after a gantry plan's yield", gun);
                SitePriority::Log("lolcannon site " + LolCannonClear::At(p) + (ok ? ": the clearing lease holds after the yield" : ": still refused after the yield"));
                if (ok) return true;
                LolCannonClear::failed.insertLast(p);
            }
        }
        LolCannonClear::Log("no clearable site among " + cand.length() + " blocked candidates" + (maxSqD < 1.0e29f ? " within "
            + int(sqrt(maxSqD)) + " of home (a free one further out)" : "") + ": " + front + " in front of the front line, "
            + kept + " with a structure we keep" + (LolCannonClear::pFirstKept.length() > 0 ? " (first: " + LolCannonClear::pFirstKept + ")" : "")
            + ", " + many + " with too many or too dear blockers, " + ground + " on steep ground or a metal/geo spot, "
            + allyOnly + " with nothing of ours on them, " + reserved + " on reserved ground reclaim cannot free"
            + (firstReserved.length() > 0 ? " (first " + firstReserved + ")" : ""));
        return false;
    }

    // The cleared site, tried as Plan tries a candidate (FRONT: the layout on for its reservations only)
    bool TryCleared()
    {
        CCircuitDef@ gun = Gun();
        CCircuitDef@ nano = Nano();
        CCircuitDef@ st = Store();
        if (gun is null || nano is null || st is null) return false;
        const AIFloat3 p = LolCannonClear::site;
        const int f = LolCannonClear::facing;
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        unpinnedOrders = !layoutOn;
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) return false;
        refusedGun = 0; shortTurrets = 0; bestTurrets = 0;
        bool found = TrySite(gun, nano, st, p, f, layoutOn);
        if (found && (Barred(site) || Barred(blockCentre) || Barred(stripCentre) || LayoutPorc() >= 0)) {
            aiTerrainMgr.ReleaseReservation(gunRes); gunRes = -1;
            ReleaseAll(turretRes); ReleaseAll(storeRes);
            turretRes.resize(0); storeRes.resize(0);
            found = false;
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (!found) {
            // owner 2026-11-24: name what holds it now (a reservation laid over the reclaimed ground shows here)
            array<int> none;
            array<string> allyNow;
            const string holds = ReservedAfterClear(gun, nano, st, p, f, none, false, allyNow);
            LolCannonClear::Log("cleared site " + LolCannonClear::At(p) + " facing " + f + " refused: cannon refused " + refusedGun
                + ", turrets short " + shortTurrets + " (best " + bestTurrets + "/" + Global::LolCannon::MinTurrets + "); held by "
                + (holds.length() > 0 ? holds : "nothing the layout knows (the engine's ground test)")
                + (allyNow.length() > 0 ? "; allied structures still on it: " + JoinNames(allyNow) : ""));
            return false;
        }
        siteTarget = LolCannonClear::target;
        siteLevel = Level();
        GenericHelpers::LogUtil("[LolCannon] site for " + gun.GetName() + " (range " + int(gun.GetMaxRange()) + ") at (" + int(site.x) + ", " + int(site.z)
            + "), facing " + facing + ", " + int(site.distance2D(Home())) + " from home, cleared; " + turretPos.length() + " turrets and "
            + storePos.length() + " " + st.GetName() + " beside it (" + storesReserved + " storage slots reserved)"
            + (layoutOn ? " (reserved)" : " (FRONT: cannon, turret block and storage strip held, orders unpinned)") + "; against the enemy spawn at ("
            + int(siteTarget.x) + ", " + int(siteTarget.z) + "), " + int(site.distance2D(siteTarget)) + " away", 1);
        return true;
    }

    void BeginClear(const string &in why)
    {
        phase = CLEAR;
        if (crewOf.isEmpty()) started = ai.frame;   // StarterGraceSeconds counts from the first round
        nextCrewOrder = 0;
        turretsOpen = true;
        GenericHelpers::LogUtil("[LolCannon] clearing a site first (" + why + "): crews of 1 + " + Wanted(AIR) + " air + " + Wanted(STORE)
            + " storage + " + Wanted(GROUND) + " T1 ground reclaim its blockers, then build there", 1);
    }

    // Once a second in CLEAR: the crews reclaim; when the round is over the site is tried, else the next
    // search runs at once (a free site, or another round), else the crews go.
    void AdvanceClear()
    {
        if (!LolCannonClear::Ours()) {
            ReleaseClearCrew("no clearing round");
            phase = IDLE;
            nextPlan = ai.frame + 30 * SECOND;
            return;
        }
        OrderCrews();
        LolCannonClear::Tick(crewCount[STARTER] + crewCount[AIR] + crewCount[STORE] + crewCount[GROUND]);
        const int porc = PorcOver(LolCannonClear::site);
        if (porc < 0 && LolCannonClear::Busy()) return;
        LolCannonClear::End(porc >= 0 ? "enemy porc reaches it: " + aiBattle.DescribeEnemy(porc) : "blockers gone or time up");
        // End aborts reclaim tasks while the lease still protects against idle
        // builder callbacks. Transfer to exact gun/support slots synchronously;
        // no task dispatch or simulation frame occurs between these calls.
        LolCannonClear::ReleaseProtection();
        const bool ok = porc < 0 && TryCleared();
        LolCannonClear::Result(ok);
        if (ok) { Begin(false); return; }
        if (Plan()) { Begin(false); return; }
        if (LolCannonClear::Ours()) return;   // Plan started another round: the crews stay
        ++fails;
        ReleaseClearCrew("no lolcannon site after clearing");
        phase = IDLE;
        nextPlan = ai.frame + 30 * SECOND;
    }

    // Owner 2026-12-18: the crew of a clearing that found no site has no old task to go back to: a member still on
    // one of our waits is taken off it (as AbandonAll does), so native idle hands it fresh work at once; reclaims
    // were aborted by LolCannonClear::End. Ids read before the release; each re-read with ai.IsOwnedUnit; a
    // player's or a retreating unit is left alone. O(crew).
    void ReleaseClearCrew(const string &in why)
    {
        array<string>@ keys = crewOf.getKeys();
        array<int> ids;
        for (uint k = 0; keys !is null && k < keys.length(); ++k) ids.insertLast(parseInt(keys[k]));
        ReleaseCrew(why);
        int idled = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (!ai.IsOwnedUnit(u) || u.circuitDef is null) continue;
            IUnitTask@ t = u.task;
            if (t is null || t.IsDead() || t.GetType() == int(Task::Type::PLAYER) || t.GetType() == int(Task::Type::RETREAT)) continue;
            IBuilderTask@ b = cast<IBuilderTask>(t);
            if (b is null || Task::BuildType(b.GetBuildType()) != Task::BuildType::WAIT) continue;
            aiBuilderMgr.AbortTask(t);
            ++idled;
        }
        if (idled > 0) GenericHelpers::LogUtil("[LolCannon] " + idled + " clearing crew taken off their waits", 2);
    }

    void ResetSlots()
    {
        @gunTask = null;
        gunUnitId = -1;
        turretTask.resize(0); turretMiss.resize(0);
        for (uint i = 0; i < turretPos.length(); ++i) { turretTask.insertLast(null); turretMiss.insertLast(0); }
        storeTask.resize(0); storeMiss.resize(0); storeDead.resize(0); badStoreSpots.resize(0);
        orphanHand.deleteAll(); orphanSince.deleteAll();
        gunTryFrom = -1; quickEnds = 0;
        peakTurrets = 0; lossFrame.resize(0); lossKind.resize(0); lossPos.resize(0);   // a new site counts its own losses
        nextPorcCheck = 0;
        turretsOpen = true; nextHold = 0; nextTurretWaitLog = 0; blockFails = 0;
        nextTurretRetry = ai.frame + Global::LolCannon::TurretRetrySeconds * SECOND;
        turretsReadyFrom = -1; slotUnsafeFrom = -1; slotUnsafeSeen = -1;
        stageWait.deleteAll(); stageMoved.deleteAll();
        for (uint i = 0; i < storePos.length(); ++i) { storeTask.insertLast(null); storeMiss.insertLast(0); storeDead.insertLast(false); }
        nextStoreFix = 0;
    }

    // **Invariant.** A program-owned cannon frame remains the same project when
    // native placement differs from its anchor. One ID lookup / active task per
    // call; no owned-unit scan. ResetSlots invalidates the ID for a new project.
    CCircuitUnit@ ProjectGun()
    {
        CCircuitDef@ gun = Gun();
        if (gun is null || site.x < 0.0f) return null;
        CCircuitUnit@ g = gunUnitId < 0 ? null : ai.GetTeamUnit(gunUnitId);
        if (g !is null && g.circuitDef is gun) return g;
        gunUnitId = -1;
        IBuilderTask@ bt = (gunTask is null || gunTask.IsDead()) ? null : cast<IBuilderTask>(gunTask);
        @g = bt is null ? null : bt.target;
        if (g is null) @g = aiBuilderMgr.FindUnfinishedNear(site, Global::LolCannon::GunSiteRadius, gun);
        if (g is null) @g = aiBuilderMgr.FindOwnNear(site, Global::LolCannon::GunSiteRadius, gun);
        if (g is null || g.circuitDef !is gun) return null;
        gunUnitId = g.id;
        const AIFloat3 p = g.GetPos(ai.frame);
        GenericHelpers::LogUtil("[LolCannon] project cannon unit=" + g.id + " at (" + int(p.x) + ", " + int(p.z)
            + "), " + int(sqrt(MapHelpers::SqDist(p, site))) + " from anchor (" + int(site.x) + ", " + int(site.z) + ")", 1);
        return g;
    }

    CCircuitUnit@ StandingGun()
    {
        CCircuitUnit@ g = ProjectGun();
        return (g !is null && g.GetBuildProgress() >= 1.0f) ? g : null;
    }

    // ---------------------------------------------------------------- orders

    // owner 2026-11-15: the crews' repair orders on this site's frames (cannon, turrets,
    // storages), aborted when the site is abandoned; dead ones dropped as new ones come
    array<IUnitTask@> siteRepairs;
    IUnitTask@ SiteRepair(IUnitTask@ t)
    {
        if (t is null) return null;
        for (int i = int(siteRepairs.length()) - 1; i >= 0; --i)
            if (siteRepairs[i] is null || siteRepairs[i].IsDead()) siteRepairs.removeAt(i);
        siteRepairs.insertLast(t);
        return t;
    }

    IUnitTask@ Ordered(IUnitTask@ t)
    {
        if (t !is null) mine.insertLast(t);
        return t;
    }

    // Pinned to its reservation while it holds (TECH), else at the spot itself.
    IUnitTask@ OrderAt(Task::BuildType type, CCircuitDef@ d, const AIFloat3 &in p, int id, bool requiredPin = false)
    {
        if (d is null) return null;
        const bool pin = id >= 0 && aiTerrainMgr.GetReservationState(id) == 0;
        if (requiredPin && !pin) return null;   // a stale slot must not turn into an unrestricted TECH search
        const AIFloat3 at = pin ? aiTerrainMgr.GetReservationPos(id) : p;
        ordering = true;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(type, Task::Priority::HIGH, d, at, 0.0f, true, 180 * SECOND));
        ordering = false;
        if (t is null) return null;
        if (pin && !AiPinReservation(t, id)) {
            aiBuilderMgr.AbortTask(t);
            GenericHelpers::LogUtil("[LolCannon] could not pin " + d.GetName() + " to slot " + id, 1);
            return null;
        }
        return Ordered(t);
    }

    // A live build order of the list with no frame down and nobody on it, else null.
    // Its first hand-out starts a clock: 45 s with no frame down (11-07 test: crews
    // took storage 7 in turn for 300 s and never framed it) and it is aborted, so its
    // slot counts a miss and is ordered again, then moved after 3, like any failed
    // order. Hand-outs are not counted: crews drop a fresh order at once and native
    // passes it on, and counting them aborted good cover orders within seconds (All
    // That Glitters 2026-11-07: both shield slots given up in 18 s).
    IUnitTask@ Unworked(array<IUnitTask@>@ tasks, const string &in list, bool &out first)
    {
        first = false;
        for (uint k = 0; k < tasks.length(); ++k) {
            if (tasks[k] is null || tasks[k].IsDead()) continue;
            IBuilderTask@ b = cast<IBuilderTask>(tasks[k]);
            const string key = list + ":" + k;
            if (b is null || b.target !is null) { orphanHand.delete(key); orphanSince.delete(key); continue; }
            if (b.GetUnits().length() > 0) continue;
            int64 n = 0, since = 0;
            if (!orphanHand.get(key, n)) n = 0;
            if (!orphanSince.get(key, since)) since = ai.frame;
            if (ai.frame - since > 45 * SECOND) {
                orphanHand.delete(key); orphanSince.delete(key);
                aiBuilderMgr.AbortTask(tasks[k]);
                GenericHelpers::LogUtil("[LolCannon] " + list + " " + (k + 1) + ": its order went out " + n + " time(s) over "
                    + ((ai.frame - since) / SECOND) + " s with no frame down; aborted", 1);
                continue;
            }
            first = n == 0;
            orphanHand.set(key, n + 1);
            if (first) orphanSince.set(key, int64(ai.frame));
            return tasks[k];
        }
        return null;
    }

    IUnitTask@ Wait(int seconds) { return aiBuilderMgr.Enqueue(TaskB::Wait(seconds * SECOND)); }

    // A slot list's next piece of work: finish an unfinished one, order a free slot
    // (at most `atOnce` in flight), or help one on its way; null when the list is done.
    // With `full` (as many of d stand or are framed round the list as it has slots,
    // wherever they went up) nothing new is ordered.
    IUnitTask@ SlotWork(CCircuitUnit@ u, CCircuitDef@ d, Task::BuildType type, const array<AIFloat3> &in at, array<int>@ ids,
        array<IUnitTask@>@ tasks, array<int>@ misses, const AIFloat3 &in centre, int atOnce, const string &in what, bool full,
        float near = 260.0f)
    {
        if (d is null || !u.circuitDef.CanBuild(d)) return null;
        CCircuitUnit@ unf = aiBuilderMgr.FindUnfinishedNear(centre, near, d);
        if (unf !is null) return SiteRepair(aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, unf, 30 * SECOND)));
        if (full) {
            // once the cannon stands, an order nobody works (its crew member was taken off
            // it, to the cannon or by a native re-ask) is still counted in flight, so with
            // `full` it was never handed out again (All That Glitters 2026-11-06: storage 7's
            // order sat unworked from the cannon's finish to the game's end, 58 crew idle on
            // the 300 s timer). Not while building: there units leave fresh orders at once
            // (11-07 test) and native hands them on as before.
            bool first = false;
            // owner 2026-11-24 (cannon 1 left 7 of 9 storages for 7 minutes): storage
            // orders are handed out while building too; with 7 standing and 2 in flight the
            // strip counted full and nobody took the 2 their crew had dropped. The 45 s clock
            // runs from the first hand-out, so a fresh order is never aborted for being re-asked.
            IUnitTask@ orphan = (phase == STORES || type == Task::BuildType::STORE) ? Unworked(tasks, what, first) : null;
            if (first)
                GenericHelpers::LogUtil("[LolCannon] " + u.circuitDef.GetName() + " " + u.id + " takes an unworked " + what + " order", 1);
            return orphan;
        }
        int flying = 0;
        IUnitTask@ help = null;
        for (uint k = 0; k < tasks.length(); ++k)
            if (tasks[k] !is null && !tasks[k].IsDead()) { ++flying; if (help is null) @help = tasks[k]; }
        for (uint k = 0; k < at.length() && flying < atOnce; ++k) {
            if ((tasks[k] !is null && !tasks[k].IsDead()) || misses[k] >= 3) continue;
            if (aiBuilderMgr.FindOwnNear(at[k], 24.0f, d) !is null) continue;
            // owner 2026-12-05 (All That Glitters 11-27: every turret order at the next site died
            // under enemy threat, all slots were given up for 120 s and 50 air crew hovered):
            // the engine drops an order on ground it judges unsafe, so such a slot is held,
            // not ordered, and its miss is not counted (the cannon's own rule, SiteSafe)
            if (!aiTerrainMgr.CanReachAtSafe(u, at[k], u.circuitDef.GetBuildDistance())) {
                if (tasks[k] !is null && tasks[k].IsDead()) @tasks[k] = null;
                if (slotUnsafeFrom < 0) slotUnsafeFrom = ai.frame;
                slotUnsafeSeen = ai.frame;
                continue;
            }
            if (tasks[k] !is null) ++misses[k];   // its last order ended with nothing standing
            if (ids[k] >= 0 && !aiTerrainMgr.IsLayoutEnabled()) {
                // FRONT: a held slot is let go for its own order, which goes there unpinned
                aiTerrainMgr.ReleaseReservation(ids[k]);
                ids[k] = -1;
            }
            @tasks[k] = OrderAt(type, d, at[k], ids[k]);
            orphanHand.delete(what + ":" + k); orphanSince.delete(what + ":" + k);
            if (tasks[k] is null) { ++misses[k]; continue; }
            GenericHelpers::LogUtil("[LolCannon] " + u.circuitDef.GetName() + " " + u.id + " orders " + what + " " + (k + 1) + " of "
                + at.length() + " at (" + int(at[k].x) + ", " + int(at[k].z) + ")", 2);
            return tasks[k];
        }
        return help;
    }

    IUnitTask@ TurretWork(CCircuitUnit@ u)
    {
        return SlotWork(u, Nano(), Task::BuildType::NANO, turretPos, turretRes, turretTask, turretMiss, blockCentre,
            Global::LolCannon::TurretsAtOnce, "turret", nanosNearAll >= int(turretPos.length()), blockRadius);
    }

    IUnitTask@ StoreWork(CCircuitUnit@ u)
    {
        // FRONT: no storage before the cannon's frame is down. Unpinned, the engine
        // put T13's next to the footprint, inside the cannon's yard, while the
        // cannon was being ordered (fix 8 test: 18 orders refused the ground).
        if (phase == BUILD && !aiTerrainMgr.IsLayoutEnabled() && StandingGun() is null
            && ProjectGun() is null) return null;
        // full counts the orders in flight too (each may not have its frame down yet):
        // short for a moment at worst, never over
        int flying = 0;
        for (uint k = 0; k < storeTask.length(); ++k) if (storeTask[k] !is null && !storeTask[k].IsDead()) ++flying;
        return SlotWork(u, Store(), Task::BuildType::STORE, storePos, storeRes, storeTask, storeMiss, stripCentre, 2, "storage",
            storesNearAll + flying >= int(storePos.length()), StoreReach());
    }

    // Our units of d within r of c: finished, and all (frames too).
    void CountNear(CCircuitDef@ d, const AIFloat3 &in c, float r, int &out done, int &out all)
    {
        done = 0; all = 0;
        if (d is null || c.x < 0.0f) return;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef !is d || MapHelpers::SqDist(u.GetPos(ai.frame), c) > r * r) continue;
            ++all;
            if (u.GetBuildProgress() >= 1.0f) ++done;
        }
    }

    // The turrets and storages round the block and the strip, wherever each went up
    // (owner 2026-10-28: a live game put up 20+ storages per cannon, each built a
    // little off its slot, so the slot saw none and ordered again). Once a second.
    void CountSite()
    {
        CountNear(Nano(), blockCentre, blockRadius, nanosNear, nanosNearAll);
        // the storages over a wider ring round the cannon: an unpinned order whose
        // spot was taken goes up wherever native finds room (c18e812e test: 1-6 extra)
        const float storeR = (stripCentre.x < 0.0f) ? 0.0f : StoreReach() + sqrt(MapHelpers::SqDist(site, stripCentre));
        CountNear(Store(), site, AiMax(Global::LolCannon::StoreCountRadius, storeR), storesNear, storesNearAll);
    }

    // Turret slots neither standing nor given up (three orders came to nothing);
    // none once as many turrets stand round the block as it has slots.
    int OpenTurrets()
    {
        CCircuitDef@ nano = Nano();
        if (nanosNear >= int(turretPos.length())) return 0;
        int n = 0;
        for (uint k = 0; k < turretPos.length(); ++k)
            if ((k >= turretMiss.length() || turretMiss[k] < 3) && (nano is null || aiBuilderMgr.FindOwnNear(turretPos[k], 24.0f, nano) is null)) ++n;
        return n;
    }

    // A storage at q would overlap the turret block (its slots and spare rows).
    bool OnTurretBlock(CCircuitDef@ st, const AIFloat3 &in q)
    {
        if (!altBlock) return OnBlockAt(st, q, blockCentre, facing);
        // the split blocks: on or touching any of their slots
        CCircuitDef@ nano = Nano();
        if (nano is null || st is null) return false;
        const float r = (LolCannonMath::Pitch(Layout::Across(nano, facing)) + LolCannonMath::Pitch(Layout::Across(st, facing))) * 0.5f;
        for (uint k = 0; k < turretPos.length(); ++k)
            if (AiMax(q.x - turretPos[k].x, turretPos[k].x - q.x) < r && AiMax(q.z - turretPos[k].z, turretPos[k].z - q.z) < r) return true;
        return false;
    }

    // ... the turret block centred at `centre`, laid out facing f.
    bool OnBlockAt(CCircuitDef@ st, const AIFloat3 &in q, const AIFloat3 &in centre, int f)
    {
        CCircuitDef@ nano = Nano();
        if (nano is null || st is null || centre.x < 0.0f) return false;
        const AIFloat3 side = Layout::Side(f), fwd = Layout::Fwd(f);
        const float dx = q.x - centre.x, dz = q.z - centre.z;
        const float across = dx * side.x + dz * side.z, along = dx * fwd.x + dz * fwd.z;
        const int rows = Global::LolCannon::TurretRows + AiMax(0, Global::LolCannon::TurretSpareRows);
        const float halfA = float(Global::LolCannon::TurretCols) * LolCannonMath::Pitch(Layout::Across(nano, f)) * 0.5f
            + LolCannonMath::Pitch(Layout::Across(st, f)) * 0.5f;
        const float halfL = float(rows) * LolCannonMath::Pitch(Layout::Along(nano, f)) * 0.5f
            + LolCannonMath::Pitch(Layout::Along(st, f)) * 0.5f;
        return AiMax(across, -across) < halfA && AiMax(along, -along) < halfL;
    }

    // Every TurretRetrySeconds a turret slot given up (three orders came to nothing)
    // is tried again while nothing stands on it.
    void RetryTurrets()
    {
        if (ai.frame < nextTurretRetry) return;
        nextTurretRetry = ai.frame + Global::LolCannon::TurretRetrySeconds * SECOND;
        int n = 0;
        for (uint k = 0; k < turretMiss.length(); ++k)
            if (turretMiss[k] >= 3) { turretMiss[k] = 0; ++n; }
        if (n > 0) GenericHelpers::LogUtil("[LolCannon] " + n + " given-up turret slot(s) tried again", 1);
    }

    // FRONT (layout off): every empty turret and storage slot with no order in
    // flight, and the cannon's footprint while no cannon order is in flight and no
    // frame stands, are held again, so nothing else is built there. Every 10 s
    // while the crews work.
    void HoldBlock()
    {
        if (ai.frame < nextHold || aiTerrainMgr.IsLayoutEnabled()) return;
        nextHold = ai.frame + 10 * SECOND;
        CCircuitDef@ nano = Nano();
        CCircuitDef@ gun = Gun();
        if (nano is null || gun is null) return;
        bool switched = false;
        int held = 0;
        if (phase == BUILD && gunRes < 0 && (gunTask is null || gunTask.IsDead()) && StandingGun() is null
            && ProjectGun() is null) {
            if (!aiTerrainMgr.SetLayoutEnabled(true)) return;
            switched = true;
            if (aiTerrainMgr.CanReserveBuilding(gun, site, facing)) gunRes = aiTerrainMgr.ReserveBuilding(gun, site, facing);
            if (gunRes >= 0 || ai.frame >= nextGunHoldLog) {
                nextGunHoldLog = ai.frame + 60 * SECOND;
                GenericHelpers::LogUtil("[LolCannon] the cannon's footprint at (" + int(site.x) + ", " + int(site.z) + ") "
                    + (gunRes >= 0 ? "held again" : "not held for now (the engine refuses the ground: a structure or units on it)"), 1);
            }
        }
        for (uint k = 0; k < turretPos.length() && k < turretRes.length(); ++k) {
            if (turretRes[k] >= 0 || turretMiss[k] >= 3 || (turretTask[k] !is null && !turretTask[k].IsDead())) continue;
            if (aiBuilderMgr.FindOwnNear(turretPos[k], 24.0f, nano) !is null) continue;
            if (!switched) {
                if (!aiTerrainMgr.SetLayoutEnabled(true)) return;
                switched = true;
            }
            if (!aiTerrainMgr.CanReserveBuilding(nano, turretPos[k], facing)) continue;
            turretRes[k] = aiTerrainMgr.ReserveBuilding(nano, turretPos[k], facing);
            if (turretRes[k] >= 0) ++held;
        }
        CCircuitDef@ st = Store();
        int heldStores = 0;
        for (uint k = 0; st !is null && k < storePos.length() && k < storeRes.length(); ++k) {
            if (storeRes[k] >= 0 || storeDead[k] || storeMiss[k] >= 3 || (storeTask[k] !is null && !storeTask[k].IsDead())) continue;
            if (storesNear >= int(storePos.length()) || aiBuilderMgr.FindOwnNear(storePos[k], 32.0f, st) !is null) continue;
            if (!switched) {
                if (!aiTerrainMgr.SetLayoutEnabled(true)) return;
                switched = true;
            }
            if (!aiTerrainMgr.CanReserveBuilding(st, storePos[k], facing)) continue;
            storeRes[k] = aiTerrainMgr.ReserveBuilding(st, storePos[k], facing);
            if (storeRes[k] >= 0) ++heldStores;
        }
        if (switched) aiTerrainMgr.SetLayoutEnabled(false);
        if (held + heldStores > 0)
            GenericHelpers::LogUtil("[LolCannon] " + held + " empty turret slot(s) and " + heldStores + " storage slot(s) held again", 1);
    }

    // FRONT's held turret slots still empty when the program ends are let go (and
    // the cannon's footprint, should it still be held).
    void ReleaseHeldBlock()
    {
        if (aiTerrainMgr.IsLayoutEnabled()) return;   // TECH keeps its layout
        ReleaseAll(turretRes);
        for (uint k = 0; k < turretRes.length(); ++k) turretRes[k] = -1;
        ReleaseAll(storeRes);
        for (uint k = 0; k < storeRes.length(); ++k) storeRes[k] = -1;
        if (gunRes >= 0) aiTerrainMgr.ReleaseReservation(gunRes);
        gunRes = -1;
    }

    // Another storage slot's spot (still to build or standing) within a storage's
    // pitch of q: two slots moved in one pass took the same free spot.
    bool TakenStoreSpot(uint slot, const AIFloat3 &in q, float step)
    {
        const float r = step * 0.9f;
        for (uint j = 0; j < storePos.length(); ++j)
            if (j != slot && !storeDead[j] && MapHelpers::SqDist(storePos[j], q) < r * r) return true;
        return false;
    }

    // How far from the strip's centre the storage slots reach: StoreSearchRadius, or
    // further when a slot moved out in the widening search (owner 2026-11-24); its
    // frames and standing storages are looked for this far out.
    float StoreReach()
    {
        float r2 = Global::LolCannon::StoreSearchRadius * Global::LolCannon::StoreSearchRadius;
        if (stripCentre.x >= 0.0f)
            for (uint k = 0; k < storePos.length(); ++k)
                if (!storeDead[k]) r2 = AiMax(r2, MapHelpers::SqDist(storePos[k], stripCentre));
        return sqrt(r2) + 64.0f;
    }

    bool BadStoreSpot(const AIFloat3 &in q)
    {
        for (uint i = 0; i < badStoreSpots.length(); ++i)
            if (MapHelpers::SqDist(badStoreSpots[i], q) < 24.0f * 24.0f) return true;
        return false;
    }

    // The nearest spot round the strip, ring by ring further and further out to
    // StoreSearchMaxRadius (owner 2026-11-24: never give a slot up short), where
    // a storage reserves (kept and pinned when `keep`); never within 24 of `avoid`,
    // never on the turret block (owner 2026-10-28), never on another storage slot's spot.
    bool FreeStoreSpot(CCircuitDef@ st, uint slot, const AIFloat3 &in avoid, bool keep, AIFloat3 &out at, int &out id)
    {
        id = -1;
        at = avoid;
        const float step = AiMax(LolCannonMath::Pitch(Layout::Across(st, facing)), LolCannonMath::Pitch(Layout::Along(st, facing)));
        const int rings = int(AiMax(Global::LolCannon::StoreSearchRadius, Global::LolCannon::StoreSearchMaxRadius) / step);
        const AIFloat3 side = Layout::Side(facing), fwd = Layout::Fwd(facing);
        for (int r = 0; r <= rings; ++r)
            for (int i = -r; i <= r; ++i)
                for (int j = -r; j <= r; ++j) {
                    if (AiMax(AiMax(i, -i), AiMax(j, -j)) != r) continue;   // this ring's edge only
                    const AIFloat3 q = At(stripCentre, side, float(i) * step, fwd, float(j) * step);
                    if (MapHelpers::SqDist(q, avoid) < 24.0f * 24.0f || BadStoreSpot(q) || OnTurretBlock(st, q) || TakenStoreSpot(slot, q, step)
                        || !aiTerrainMgr.CanReserveBuilding(st, q, facing)) continue;
                    if (keep) {
                        id = aiTerrainMgr.ReserveBuilding(st, q, facing);
                        if (id < 0) continue;
                        at = aiTerrainMgr.GetReservationPos(id);
                    } else at = q;
                    return true;
                }
        return false;
    }

    // Storage slots that cannot be built where the strip put them (refused at the
    // site search, or three orders there came to nothing) move to the nearest free
    // spot round the strip. Every 10 s while the crews work.
    void ReplaceStores()
    {
        if (ai.frame < nextStoreFix) return;
        nextStoreFix = ai.frame + 10 * SECOND;
        CCircuitDef@ st = Store();
        if (st is null || stripCentre.x < 0.0f) return;
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        bool switched = false;
        for (uint k = 0; k < storePos.length(); ++k) {
            if (storeDead[k] || (storeTask[k] !is null && !storeTask[k].IsDead())) continue;
            const bool failing = storeMiss[k] >= 3;
            if (!failing && (storeRes[k] >= 0 || !layoutOn)) continue;   // reserved, or FRONT's unpinned slot still on its first tries
            if (aiBuilderMgr.FindOwnNear(storePos[k], 24.0f, st) !is null) continue;
            if (!switched && !layoutOn) {
                if (!aiTerrainMgr.SetLayoutEnabled(true)) return;
                switched = true;
            }
            const AIFloat3 old = storePos[k];
            if (storeRes[k] >= 0) { aiTerrainMgr.ReleaseReservation(storeRes[k]); storeRes[k] = -1; }
            AIFloat3 at;
            int id = -1;
            bool ok = false;
            if (!failing && aiTerrainMgr.CanReserveBuilding(st, old, facing)) {   // free again where it was laid out
                id = aiTerrainMgr.ReserveBuilding(st, old, facing);
                ok = id >= 0;
                if (ok) at = aiTerrainMgr.GetReservationPos(id);
            }
            if (failing) badStoreSpots.insertLast(old);   // never back to a spot whose orders kept failing
            if (!ok) ok = FreeStoreSpot(st, k, failing ? old : AIFloat3(-1000.0f, 0.0f, -1000.0f), layoutOn, at, id);
            if (!ok) {
                storeDead[k] = true;
                GenericHelpers::LogUtil("[LolCannon] storage " + (k + 1) + " of " + storePos.length() + " at (" + int(old.x) + ", " + int(old.z)
                    + "): no free spot within " + int(AiMax(Global::LolCannon::StoreSearchRadius, Global::LolCannon::StoreSearchMaxRadius)) + " of the strip", 1);
                continue;
            }
            storePos[k] = at; storeRes[k] = id; storeMiss[k] = 0; @storeTask[k] = null;
            GenericHelpers::LogUtil("[LolCannon] storage " + (k + 1) + " of " + storePos.length() + " moved from (" + int(old.x) + ", " + int(old.z)
                + ") to (" + int(at.x) + ", " + int(at.z) + "), " + int(sqrt(MapHelpers::SqDist(at, stripCentre))) + " from the strip"
                + (failing ? " after 3 failed orders" : ", its slot did not reserve"), 1);
        }
        if (switched) aiTerrainMgr.SetLayoutEnabled(false);
    }

    // Storage slots neither standing nor given up.
    int OpenStores()
    {
        CCircuitDef@ st = Store();
        if (storesNear >= int(storePos.length())) return 0;
        int n = 0;
        for (uint k = 0; k < storePos.length(); ++k)
            if (!storeDead[k] && (st is null || aiBuilderMgr.FindOwnNear(storePos[k], 24.0f, st) is null)) ++n;
        return n;
    }

    // A new cannon order only with `mayOrder` (the starter, or anyone able with no
    // starter in the crew); an order in flight is handed to whoever asks, to help.
    IUnitTask@ CannonWork(CCircuitUnit@ u, bool mayOrder)
    {
        CCircuitDef@ gun = Gun();
        if (gun is null || StandingGun() !is null) return null;
        CCircuitUnit@ gf = ProjectGun();
        if (gf !is null) {
            gunTryFrom = -1; quickEnds = 0;
            return SiteRepair(aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, gf, 60 * SECOND)));
        }
        if (!u.circuitDef.CanBuild(gun) || moveBack) return null;
        if (gunTask !is null && !gunTask.IsDead()) {
            if (ai.frame - gunOrderedAt < Global::LolCannon::GunFrameSeconds * SECOND) return gunTask;
            // alive with no frame down this long (Swirly Rock: 922 s): a failed try
            aiBuilderMgr.AbortTask(gunTask);
            gunTryFrom = -1; quickEnds = 0;
            nextGunTry = ai.frame + 3 * SECOND;
            GunFailed("the order stood " + ((ai.frame - gunOrderedAt) / SECOND) + " s with no frame down");
            return null;
        }
        if (!mayOrder) return null;
        if (ai.frame < nextGunTry || !TurretsReady() || !StoresReady()) return null;
        // owner 2026-11-11: cratered ground under the footprint (a lost cannon's death
        // explosion; the cannon takes 13 degrees of slope at most) is restored first: the
        // order waits RestoreWaitSeconds at most, the restore asked meanwhile (Advance)
        float depth = 0.0f;
        if (Global::LolCannon::RestoreLostSite && SiteCratered(depth)) {
            if (restoreHoldFrom < 0) restoreHoldFrom = ai.frame;
            const int held = (ai.frame - restoreHoldFrom) / SECOND;
            if (held < Global::LolCannon::RestoreWaitSeconds) {
                nextGunTry = ai.frame + 5 * SECOND;
                if (ai.frame >= nextRestoreLog) {
                    nextRestoreLog = ai.frame + 60 * SECOND;
                    GenericHelpers::LogUtil("[LolCannon] cannon order at (" + int(site.x) + ", " + int(site.z) + ") held for the ground: "
                        + int(depth) + " elmos off its start height under the footprint; restore asked (" + held + " of "
                        + Global::LolCannon::RestoreWaitSeconds + " s)", 1);
                }
                return null;
            }
        } else if (restoreHoldFrom >= 0) {
            GenericHelpers::LogUtil("[LolCannon] the ground at (" + int(site.x) + ", " + int(site.z) + ") is restored after "
                + ((ai.frame - restoreHoldFrom) / SECOND) + " s; the cannon is ordered", 1);
            restoreHoldFrom = -1;
        }
        string unsafe;
        if (!SiteSafe(u, unsafe)) {
            // The engine's build-site search only takes ground with no enemy threat
            // that the builder can reach, and drops the order silently otherwise
            // (97cf37d7 test: most FRONT orders never started). Held, not ordered.
            if (unsafeFrom < 0) unsafeFrom = ai.frame;
            const int held = (ai.frame - unsafeFrom) / SECOND;
            nextGunTry = ai.frame + 5 * SECOND;
            if (held >= Global::LolCannon::GunFrameSeconds) {
                unsafeFrom = -1;
                GunFailed("the site stayed " + unsafe + " for " + held + " s");
                return null;
            }
            if (ai.frame >= nextUnsafeLog) {
                nextUnsafeLog = ai.frame + 60 * SECOND;
                GenericHelpers::LogUtil("[LolCannon] cannon order at (" + int(site.x) + ", " + int(site.z) + ") held back: the site is "
                    + unsafe + " for " + u.circuitDef.GetName() + " " + u.id + " (" + held + " s); the engine only builds on safe, reachable ground", 1);
            }
            return null;
        }
        unsafeFrom = -1;
        if (gunTask !is null) {
            // An order that ended with no frame: a try is GunMinTrySeconds of orders with
            // no frame, so a handover (a starter drafted or reassigned) is ordered again,
            // and orders that keep dying count one failure per GunMinTrySeconds.
            @gunTask = null;
            ++quickEnds;
            if (gunTryFrom < 0) gunTryFrom = gunOrderedAt;
            const int tried = (ai.frame - gunTryFrom) / SECOND;
            if (tried >= Global::LolCannon::GunMinTrySeconds) {
                const int n = quickEnds;
                gunTryFrom = ai.frame; quickEnds = 0;
                if (GunFailed(n + " order(s) over " + tried + " s, none put a frame down")) return null;
            }
        }
        const bool layout = aiTerrainMgr.IsLayoutEnabled();
        if (layout && (gunRes < 0 || aiTerrainMgr.GetReservationState(gunRes) != 0)) {
            // Only reached without a live order or a project frame. The prior
            // order can consume/erase its plain reservation; reacquire our own
            // footprint instead of silently sending the retry to PackNearPoint.
            if (gunRes >= 0) aiTerrainMgr.ReleaseReservation(gunRes);
            gunRes = aiTerrainMgr.CanReserveBuilding(gun, site, facing) ? aiTerrainMgr.ReserveBuilding(gun, site, facing) : -1;
            GenericHelpers::LogUtil("[LolCannon] cannon retry reservation=" + gunRes + " at (" + int(site.x) + ", " + int(site.z) + ")", 1);
            if (gunRes < 0) {
                nextGunTry = ai.frame + 10 * SECOND;
                GunFailed("the exact cannon footprint could not be reserved again");
                return null;
            }
        }
        if (gunRes >= 0 && !layout) {
            // FRONT: the held footprint is let go for the order, which goes there unpinned
            aiTerrainMgr.ReleaseReservation(gunRes);
            gunRes = -1;
        }
        @gunTask = OrderAt(Task::BuildType::BIG_GUN, gun, site, gunRes, layout);
        if (gunTask is null) {
            nextGunTry = ai.frame + 10 * SECOND;
            GunFailed("the order was refused");
            return null;
        }
        // Every role has the same bounded fallback contract, including rebuilds.
        IBuilderTask@ bt = cast<IBuilderTask>(gunTask);
        if (bt !is null) bt.siteRadius = Global::LolCannon::GunSiteRadius;
        if (orderFrame < 0) orderFrame = ai.frame;
        gunOrderedAt = ai.frame;
        nextGunTry = ai.frame + 3 * SECOND;   // one order at a time: crews asking in the same frame help this one
        string why;
        Gates(why);
        GenericHelpers::LogUtil("[LolCannon] " + u.circuitDef.GetName() + " " + u.id + " orders " + gun.GetName() + " at (" + int(site.x)
            + ", " + int(site.z) + "); " + why, 1);
        return gunTask;
    }

    // Turrets first (owner 2026-10-28): TurretsBeforeCannon stand, or TurretWaitSeconds
    // into the program with no turret crew at all, or TurretMaxWaitSeconds in any case.
    bool TurretsReady()
    {
        const int standing = AiMax(CountStanding(Nano(), turretPos, 24.0f), nanosNear);
        const int want = AiMin(Global::LolCannon::TurretsBeforeCannon, int(turretPos.length()));
        if (standing >= want) return true;
        const bool noCrew = crewCount[AIR] + crewCount[GROUND] == 0 && Alive(recruitsAir) + Alive(recruitsGround) == 0;
        const int waited = (ai.frame - started) / SECOND;
        if ((noCrew && waited >= Global::LolCannon::TurretWaitSeconds) || waited >= Global::LolCannon::TurretMaxWaitSeconds) {
            if (ai.frame >= nextTurretWaitLog) {
                nextTurretWaitLog = ai.frame + 60 * SECOND;
                GenericHelpers::LogUtil("[LolCannon] " + (noCrew ? "no turret crew" : "the turrets are still short") + " after " + waited
                    + " s; the cannon is ordered with " + standing + " of " + want + " turrets", 1);
            }
            return true;
        }
        if (ai.frame >= nextTurretWaitLog) {
            nextTurretWaitLog = ai.frame + 60 * SECOND;
            GenericHelpers::LogUtil("[LolCannon] the cannon waits for its turrets: " + standing + " of " + want + " stand (crews "
                + crewCount[AIR] + " air, " + crewCount[GROUND] + " T1 ground)", 1);
        }
        return false;
    }

    // owner 2026-12-16 (Swirly Rock: the Starfall stood with 0 of 9 storages): with a layout (TECH) the cannon
    // waits for FrameStores of its storages too, or FrameStoreMaxWaitSeconds into the program. FRONT orders no
    // storage before its frame (StoreWork: unpinned, one lands in the cannon's yard) and is not held here.
    int nextStoreWaitLog = 0;
    // the frame still waits for storages (no log); O(storage slots)
    bool StoresShort()
    {
        if (Global::LolCannon::FrameStores <= 0 || !aiTerrainMgr.IsLayoutEnabled()) return false;
        const int want = AiMin(Global::LolCannon::FrameStores, StoresNeeded());
        if (AiMax(storesNear, CountStanding(Store(), storePos, 24.0f)) >= want) return false;
        return (ai.frame - started) / SECOND < Global::LolCannon::FrameStoreMaxWaitSeconds;
    }
    bool StoresReady()
    {
        if (Global::LolCannon::FrameStores <= 0 || !aiTerrainMgr.IsLayoutEnabled()) return true;
        const int want = AiMin(Global::LolCannon::FrameStores, StoresNeeded());
        const int standing = AiMax(storesNear, CountStanding(Store(), storePos, 24.0f));
        if (standing >= want) return true;
        const int waited = (ai.frame - started) / SECOND;
        const bool timeUp = waited >= Global::LolCannon::FrameStoreMaxWaitSeconds;
        if (ai.frame >= nextStoreWaitLog) {
            nextStoreWaitLog = ai.frame + 60 * SECOND;
            GenericHelpers::LogUtil("[LolCannon] " + (timeUp ? "storages still short after " + waited + " s; the cannon is ordered with "
                : "the cannon waits for its storages: ") + standing + " of " + want + " stand (storage crew " + crewCount[STORE] + "/"
                + Wanted(STORE) + ", T2 air plant " + (HasT2AirPlant() ? "yes" : "none") + ")", 1);
        }
        return timeUp;
    }

    // A cannon order that came to nothing; true when the site is to move further back.
    // The engine's own test for a build site (IBuilderTask::FindBuildSite): no
    // enemy threat on it and the builder can reach it.
    bool SiteSafe(CCircuitUnit@ u, string &out why)
    {
        const float bd = u.circuitDef.GetBuildDistance();
        if (aiTerrainMgr.CanReachAtSafe(u, site, bd)) return true;
        why = aiTerrainMgr.CanReachAt(u, site, bd) ? "under enemy threat" : "out of reach";
        return false;
    }

    // ---------------------------------------------------------------- the ground (owner 2026-11-11)

    // The largest height change (elmos, dug or raised, against the heightmap at game
    // start) under the cannon's footprint; the cached 10 s heightmap, no engine call.
    bool SiteCratered(float &out depth)
    {
        depth = 0.0f;
        CCircuitDef@ gun = Gun();
        if (gun is null || site.x < 0.0f || StandingGun() !is null || ProjectGun() !is null) return false;
        // the four quarters of the footprint: two or more off their start height make a
        // crater the native restore takes on (a lone dent is below its min_cells and would
        // hold the order for nothing)
        const float q = LolCannonMath::Pitch(Layout::Across(gun, facing)) * 0.25f;
        int quarters = 0;
        for (int i = 0; i < 4; ++i) {
            const AIFloat3 p(site.x + ((i & 1) == 0 ? -q : q), 0.0f, site.z + ((i & 2) == 0 ? -q : q));
            const float d = aiTerrainMgr.GetTerrainDamage(p, q);
            if (d > depth) depth = d;
            if (d >= Global::LolCannon::RestoreDamage) ++quarters;
        }
        return quarters >= 2;
    }

    // One restore request for p when its ground (RestoreRadius round it) is off its
    // start height; native checks the patch on its next scan (structures' pads are not
    // damage there) and sends a restorer (commander, T1 and air constructors, rez bots).
    string AskRestoreAt(const AIFloat3 &in p, const string &in what)
    {
        if (p.x < 0.0f) return "";
        const float r = Global::LolCannon::RestoreRadius;
        const float d = aiTerrainMgr.GetTerrainDamage(p, r);
        if (d < Global::LolCannon::RestoreDamage) return "";
        const bool ok = aiBuilderMgr.RequestRestore(p, r);
        return what + " (" + int(p.x) + ", " + int(p.z) + ") " + int(d) + " elmos" + (ok ? "" : " (cooling down or covered)");
    }

    // Once every RestoreAskSeconds while a cannon is to be built with no frame down: the
    // footprint, the turret block and the storage strip. Cost: three bounded heightmap
    // reads (51 x 51 cells at the 200 radius) every 10 s, only in BUILD.
    void AskRestore()
    {
        if (!Global::LolCannon::RestoreLostSite || ai.frame < nextRestoreAsk || site.x < 0.0f) return;
        nextRestoreAsk = ai.frame + AiMax(1, Global::LolCannon::RestoreAskSeconds) * SECOND;
        if (StandingGun() !is null || ProjectGun() !is null) return;
        string said = AskRestoreAt(site, "cannon");
        const string b = AskRestoreAt(blockCentre, "turret block");
        if (b != "") said += (said == "" ? "" : ", ") + b;
        const string s = AskRestoreAt(stripCentre, "storage strip");
        if (s != "") said += (said == "" ? "" : ", ") + s;
        if (said != "" && ai.frame >= nextRestoreLog) {
            nextRestoreLog = ai.frame + 60 * SECOND;
            GenericHelpers::LogUtil("[LolCannon] restore asked for the " + (rebuild ? "lost cannon's " : "") + "site: " + said, 1);
        }
    }

    // The cannon was lost while its storages or cover were still going up (CheckLost
    // only ran once the program was idle, up to ExtrasFinishSeconds later): the cover
    // orders are dropped and the same crews rebuild the cannon at once.
    bool LostBeforeIdle()
    {
        CCircuitDef@ gun = Gun();
        if (gun is null || site.x < 0.0f || aiBuilderMgr.FindOwnNear(site, 96.0f, gun) !is null) return false;
        for (int g = 0; g < COVER_GROUPS; ++g) {
            for (uint k = 0; k < extraTask[g].length(); ++k)
                if (extraTask[g][k] !is null && !extraTask[g][k].IsDead()) aiBuilderMgr.AbortTask(extraTask[g][k]);
            ReleaseAll(extraRes[g]);
            for (uint k = 0; k < extraRes[g].length(); ++k) extraRes[g][k] = -1;
        }
        ReleaseHeldBlock();
        GenericHelpers::LogUtil("[LolCannon] the cannon at (" + int(site.x) + ", " + int(site.z) + ") was lost during its "
            + (phase == EXTRAS ? "cover" : "storage strip") + "; the same crews rebuild it", 1);
        phase = IDLE;
        if (CheckLost()) return true;
        ReleaseCrew("the cannon was lost and no done site needs it");
        ProgramEnded();
        return true;
    }

    bool GunFailed(const string &in why)
    {
        @gunTask = null;
        const int want = AiMin(Global::LolCannon::TurretsBeforeCannon, int(turretPos.length()));
        if (!rebuild && want > 0 && AiMax(CountStanding(Nano(), turretPos, 24.0f), nanosNear) >= want) {
            // the turret block stands: the site is worth more tries before it is left
            ++blockFails;
            const bool leave = blockFails >= Global::LolCannon::BlockSiteFailures;
            GenericHelpers::LogUtil("[LolCannon] cannon order at (" + int(site.x) + ", " + int(site.z) + ") failed: " + why + " (" + blockFails
                + " of " + Global::LolCannon::BlockSiteFailures + " failures with the turret block standing" + (leave ? "; moving further back" : "") + ")", 1);
            if (leave) {
                fails = (Level() + 1) * Global::LolCannon::BackOffAfter;   // one level further back
                blockFails = 0;
                moveBack = true;
            }
            return leave;
        }
        const int before = Level();
        ++fails;
        const bool back = Level() > before || (rebuild && fails >= Global::LolCannon::BackOffAfter);
        GenericHelpers::LogUtil("[LolCannon] cannon order at (" + int(site.x) + ", " + int(site.z) + ") failed: " + why + " (" + fails
            + " failures" + (back ? "; moving further back" : "") + ")", 1);
        if (back) moveBack = true;
        return back;
    }

    // The cannon orders keep failing: a new site further back (the crews stay), or,
    // for a rebuild on a done site, that site given up and the cannon planned afresh.
    // owner 2026-12-15: under a step-back cap the search steps back at once, level by level (rings further out
    // from the enemy start, so nearer home), instead of a 30 s retry per BackOffAfter failures
    bool PlanBack()
    {
        if (Plan()) return true;
        if (stepCap < 0.0f || LolCannonClear::Ours()) return false;
        while (Level() < Global::LolCannon::SiteBackLevels) {
            // owner 2026-12-16: under the coverage gate the rings stop at the reach; a level whose band is the
            // same as this one's would search the same candidates again (Swirly Rock: levels 1-5 in one tick)
            if (BackFor(Level() + 1) <= BackFor(Level())) break;
            fails = (Level() + 1) * Global::LolCannon::BackOffAfter;
            if (Plan()) return true;
            if (LolCannonClear::Ours()) return false;
        }
        return false;
    }

    // Once a second in BUILD (owner 2026-12-15): a live fight at the site or enemy air threat on the flight
    // from home, before the cannon frame is down, holds the crews at home (BuilderTask, StageTick); the hold
    // ends once the site has been safe HoldQuietSeconds, and HoldMaxSeconds unsafe moves the site one step back.
    void HoldTick()
    {
        if (site.x < 0.0f) return;
        const string unsafe = SiteSafety::Unsafe(site, Home(), Global::SiteSafety::CannonAirRouteThreat);
        if (!hold.Active()) {
            if (unsafe.length() == 0 || ProjectGun() !is null) return;
            hold.Begin(unsafe);
            GenericHelpers::LogUtil("[LolCannon] site (" + int(site.x) + ", " + int(site.z) + "): " + unsafe + "; the crews wait at home until it is safe", 1);
            return;
        }
        const int r = hold.Tick(unsafe);
        if (r > 0) {
            GenericHelpers::LogUtil("[LolCannon] site (" + int(site.x) + ", " + int(site.z) + ") safe for " + Global::SiteSafety::HoldQuietSeconds
                + " s: the crews go to work", 1);
        } else if (r < 0) {
            GenericHelpers::LogUtil("[LolCannon] site (" + int(site.x) + ", " + int(site.z) + ") still unsafe after " + hold.Seconds() + " s ("
                + hold.why + "); moving the site one step back", 1);
            hold.End();
            moveBack = true;
            forceMove = true;
            casualtyMove = true;
        }
    }

    void MoveBack()
    {
        moveBack = false;
        const bool force = forceMove;
        forceMove = false;
        const bool casualty = casualtyMove;
        casualtyMove = false;
        // never abandon a frame already associated with this project, except (owner 2026-11-15)
        // one under enemy porc below CannonKeepProgress, or a site losing its crews (forceMove)
        if (!force && ProjectGun() !is null) return;
        if (gunTask !is null && !gunTask.IsDead()) aiBuilderMgr.AbortTask(gunTask);
        @gunTask = null;
        gunUnitId = -1;
        for (uint k = 0; k < siteRepairs.length(); ++k) if (siteRepairs[k] !is null && !siteRepairs[k].IsDead()) aiBuilderMgr.AbortTask(siteRepairs[k]);
        siteRepairs.resize(0);
        for (uint k = 0; k < turretTask.length(); ++k) if (turretTask[k] !is null && !turretTask[k].IsDead()) aiBuilderMgr.AbortTask(turretTask[k]);
        for (uint k = 0; k < storeTask.length(); ++k) if (storeTask[k] !is null && !storeTask[k].IsDead()) aiBuilderMgr.AbortTask(storeTask[k]);
        if (gunRes >= 0) aiTerrainMgr.ReleaseReservation(gunRes);
        gunRes = -1;
        ReleaseAll(turretRes); ReleaseAll(storeRes);
        turretRes.resize(0); storeRes.resize(0);
        const AIFloat3 old = site;
        // owner 2026-12-15: the next site stands nearer home than this one (StepBackElmos), never further forward
        const float oldHome = sqrt(MapHelpers::SqDist(old, Home()));
        if (!rebuild && old.x >= 0.0f) {
            const float cap = AiMax(0.0f, oldHome - Global::SiteSafety::StepBackElmos);
            stepCap = (stepCap < 0.0f) ? cap : AiMin(stepCap, cap);
            stepCapFrame = ai.frame;
        }
        // owner 2026-11-11: a lost cannon's own site is not avoided (its ground is restored
        // and close by is still good ground); only sites a first build moved back from are
        if (!rebuild) failedSites.insertLast(old);
        restoreHoldFrom = -1;
        if (rebuild) {
            for (uint i = 0; i < doneSites.length(); ++i) {
                if (MapHelpers::SqDist(doneSites[i], old) > 1.0f) continue;
                doneSites.removeAt(i); doneFacings.removeAt(i); doneTargets.removeAt(i);
                if (i < doneBlocks.length()) doneBlocks.removeAt(i);
                if (i < topReach.length()) topReach.removeAt(i);
                if (topSite >= int(i)) topSite = -1;
                break;
            }
            if (built > 0) --built;
            rebuild = false;
            GenericHelpers::LogUtil("[LolCannon] the rebuild at (" + int(old.x) + ", " + int(old.z) + ") keeps failing; that site is given up and cannon "
                + (built + 1) + " is planned afresh", 1);
        } else if (PlanBack()) {
            ResetSlots();
            orderFrame = -1; frameFrame = -1;
            hold.End();
            hold.Begin("moved");
            GenericHelpers::LogUtil("[LolCannon] site moved back from (" + int(old.x) + ", " + int(old.z) + ") " + int(oldHome) + " from home to ("
                + int(site.x) + ", " + int(site.z) + ") " + int(sqrt(MapHelpers::SqDist(site, Home()))) + " from home, back level " + siteLevel
                + "; the crews stay and wait at home until it has been safe " + Global::SiteSafety::HoldQuietSeconds + " s", 1);
            return;
        } else if (LolCannonClear::Ours()) {
            BeginClear("the site moved from (" + int(old.x) + ", " + int(old.z) + ")");
            return;
        }
        // owner 2026-11-18: the crew of an unsafe site leaves it; owner 2026-12-05: every site
        // given up with no new one (enemy porc, failed orders too - All That Glitters 11-27: 44
        // air crew released under a Doomsday Machine), not only a casualty abandon
        if (casualty || Global::LolCannon::EvacuateOnEveryAbandon) EvacuateCrew(old);
        ReleaseCrew("the cannon's site moved");
        phase = IDLE;
        nextPlan = ai.frame + 30 * SECOND;
    }

    // Builder AiMakeTask, asked first: a crew member's next piece of work.
    //   starter: the cannon order (once the turrets stand) and its frame, else turrets
    //   air, T1 ground: turrets, then the cannon
    //   storage: storages, then turrets, then the cannon
    // Once the cannon stands (STORES): the turret crews finish the turrets, the
    // starter and storage crew the storages.
    IUnitTask@ BuilderTask(CCircuitUnit@ u)
    {
        if (u !is null && topCrew.find(u.id) >= 0) {
            IUnitTask@ w = TopUpWork(u);
            return (w is null) ? Wait(3) : w;   // released in TopUp once every cannon has its storages
        }
        if (!Enabled() || (phase != BUILD && phase != STORES && phase != EXTRAS && phase != CLEAR) || u is null || u.circuitDef is null || crewOf.isEmpty()) return null;
        const int kind = CrewKind(u.id);
        if (kind < 0) return null;
        if (phase == CLEAR) {
            // owner 2026-11-18: the site's blockers first (the nearest with room on its reclaim), else wait for the round
            IUnitTask@ c = LolCannonClear::CrewTask(u);
            return (c is null) ? Wait(3) : c;
        }
        if (phase == EXTRAS) {
            IUnitTask@ w = ExtraWork(u);
            return (w is null) ? Wait(3) : w;   // the phase ends in FinishExtras
        }
        if (phase == STORES) {
            // owner 2026-11-12: the cover goes up at once beside the strip. T2 crew (starter,
            // storage) build the cover first, then the storages; the turret crews finish the
            // turrets, then help the cover's frames (any constructor can), then the strip.
            const bool turretCrew = kind == AIR || kind == GROUND;
            IUnitTask@ w = null;
            if (turretCrew) {
                @w = TurretWork(u);
                if (w is null && coverPlaced) @w = ExtraWork(u);
                if (w is null) @w = StoreWork(u);
            } else if (kind == STORE) {
                // owner 2026-11-24: the storage crew finish the strip first (cannon 1 stood at
                // 7 of 9 and the last 2 waited 4 min behind the cover); the starter takes the cover
                @w = StoreWork(u);
                if (w is null && coverPlaced) @w = ExtraWork(u);
                if (w is null) @w = TurretWork(u);
            } else {
                if (coverPlaced) @w = ExtraWork(u);
                if (w is null) @w = StoreWork(u);
                if (w is null) @w = TurretWork(u);
            }
            return (w is null) ? Wait(3) : w;   // the phase ends in FinishStores, not on one crew member's empty hand
        }
        if (hold.Active() && ProjectGun() is null) {
            // owner 2026-12-15: the site is not safe yet - wait at home (StageTick flies the crew there)
            IUnitTask@ hw = Wait(3);
            if (hw !is null) stageWait.set(Key(u.id), @hw);
            return hw;
        }
        IUnitTask@ t = null;
        // the starter keeps its cannon order when native asks again (Swirly Rock: a
        // FRONT ground starter walking out was handed turret work on a re-ask, and
        // its order stood 300 s untouched)
        if (kind == STARTER) @t = CannonWork(u, true);
        if (t is null && kind == STORE) @t = StoreWork(u);
        if (t is null) @t = TurretWork(u);
        // owner 2026-12-16: the turrets done and the frame waiting for its storages: every crew member able to
        // build them helps (SlotWork: only one that can build the storage)
        if (t is null && kind != STORE && StoresShort()) @t = StoreWork(u);
        if (t is null) @t = CannonWork(u, crewCount[STARTER] == 0 || MayTakeOverCannon(u));
        if (t !is null) return t;
        // owner 2026-12-05: nothing to build here yet - wait, and StageTick flies a crew member
        // that is far from the site (or on unsafe ground) to the site's home side
        IUnitTask@ w = Wait(3);
        if (w !is null) stageWait.set(Key(u.id), @w);
        return w;
    }

    // owner 2026-12-05 (Swirly Rock 11-27: 17/17 turrets and 9/9 storages stood for 2.5 min,
    // the T2 ground stand-in starter sat idle at home 3300 out and no one else could order the
    // cannon): once the turrets are ready, a crew member able to build the cannon orders it
    // when the starter is a ground stand-in and this one flies, when the starter is more than
    // StarterFarElmos from the site, or StarterTakeoverSeconds after the turrets were ready
    // with no order. starterId/starterFar/starterGround are refreshed once a second (StageTick).
    bool MayTakeOverCannon(CCircuitUnit@ u)
    {
        CCircuitDef@ gun = Gun();
        if (gun is null || turretsReadyFrom < 0 || (gunTask !is null && !gunTask.IsDead()) || !u.circuitDef.CanBuild(gun)) return false;
        if (starterId < 0 || starterId == u.id) return true;
        if (starterGround && u.circuitDef.IsAbleToFly()) return true;
        if (starterFar) return true;
        return ai.frame - turretsReadyFrom >= Global::LolCannon::StarterTakeoverSeconds * SECOND;
    }

    // ---------------------------------------------------------------- staging (owner 2026-12-05)

    dictionary stageWait;            // crew id -> the Wait task BuilderTask handed it
    dictionary stageMoved;           // crew id -> frame of its last staging move
    int turretsReadyFrom = -1;       // first frame TurretsReady() held on this site
    int starterId = -1;
    bool starterGround = false, starterFar = false;
    int slotUnsafeFrom = -1;         // first frame a turret/storage slot was held for threat (cleared after 10 s of none)
    int slotUnsafeSeen = -1;
    int nextStarterLog = 0;

    // The staging point: the site, StageBack elmos towards home.
    AIFloat3 StagePoint()
    {
        const AIFloat3 home = Home();
        const float d = sqrt(MapHelpers::SqDist(site, home));
        if (d <= Global::LolCannon::StageBack) return home;
        const float t = Global::LolCannon::StageBack / d;
        return AIFloat3(site.x + (home.x - site.x) * t, site.y, site.z + (home.z - site.z) * t);
    }

    // Once a second in BUILD. O(crew): the starter's state for MayTakeOverCannon, the turrets'
    // ready frame, the long threat hold (site moved), and crew members idle on our Wait far from
    // the site (or where it is unsafe for them) sent to StagePoint (home if that is unsafe too),
    // at most every StageMoveSeconds each.
    void StageTick()
    {
        if (phase != BUILD || site.x < 0.0f || crewOf.isEmpty()) {
            stageWait.deleteAll(); stageMoved.deleteAll();
            return;
        }
        if (turretsReadyFrom < 0 && TurretsReady()) turretsReadyFrom = ai.frame;
        if (slotUnsafeFrom >= 0 && ai.frame - slotUnsafeSeen > 10 * SECOND) slotUnsafeFrom = -1;
        if (slotUnsafeFrom >= 0 && ai.frame - slotUnsafeFrom >= Global::LolCannon::SlotUnsafeMoveSeconds * SECOND && !moveBack
            && ProjectGun() is null) {
            GenericHelpers::LogUtil("[LolCannon] site (" + int(site.x) + ", " + int(site.z) + "): its turret or storage slots stayed under enemy threat for "
                + ((ai.frame - slotUnsafeFrom) / SECOND) + " s; moving the site", 1);
            slotUnsafeFrom = -1;
            moveBack = true;
            forceMove = true;
            casualtyMove = true;   // no new site: the crews walk home
        }
        starterId = -1; starterGround = false; starterFar = false;
        const bool holding = hold.Active();
        const AIFloat3 stage = holding ? Home() : StagePoint();
        const float r = Global::LolCannon::StageRadius;
        array<string>@ keys = crewOf.getKeys();
        for (uint k = 0; k < keys.length(); ++k) {
            const int id = parseInt(keys[k]);
            CCircuitUnit@ u = ai.GetTeamUnit(id);
            if (u is null || u.circuitDef is null) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            const float sq = MapHelpers::SqDist(p, site);
            if (CrewKind(id) == STARTER) {
                starterId = id;
                starterGround = !u.circuitDef.IsAbleToFly();
                starterFar = sq > Global::LolCannon::StarterFarElmos * Global::LolCannon::StarterFarElmos;
                if (turretsReadyFrom >= 0 && (gunTask is null || gunTask.IsDead()) && ai.frame >= nextStarterLog
                    && ai.frame - turretsReadyFrom >= Global::LolCannon::StarterTakeoverSeconds * SECOND) {
                    nextStarterLog = ai.frame + 60 * SECOND;
                    GenericHelpers::LogUtil("[LolCannon] starter " + u.circuitDef.GetName() + " " + id + " has not ordered the cannon "
                        + ((ai.frame - turretsReadyFrom) / SECOND) + " s after the turrets were ready (" + int(sqrt(sq)) + " from the site, task "
                        + (u.task is null ? "none" : "" + u.task.GetType()) + "); any able crew member may order it", 1);
                }
            }
            IUnitTask@ w;
            if (!stageWait.get(keys[k], @w) || w is null || w.IsDead() || u.task !is w) { stageWait.delete(keys[k]); continue; }
            const bool unsafeHere = !aiTerrainMgr.CanReachAtSafe(u, p, 0.0f);
            if (!holding && sq <= r * r && !unsafeHere) continue;
            int64 last = 0;
            if (stageMoved.get(keys[k], last) && ai.frame - int(last) < Global::LolCannon::StageMoveSeconds * SECOND) continue;
            AIFloat3 to = stage;
            if (!aiTerrainMgr.CanReachAtSafe(u, to, 0.0f)) to = Home();
            const float near = holding ? 600.0f : 200.0f;
            if (MapHelpers::SqDist(p, to) < near * near) continue;
            u.CmdMoveTo(to);
            stageMoved.set(keys[k], int64(ai.frame));
        }
    }

    // ---------------------------------------------------------------- the fire roster

    void Tier(int tier, CCircuitDef@ d)
    {
        if (d is null || d.id < 0 || d.id >= int(tierByDef.length()) || tierByDef[d.id] != 0) return;
        tierByDef[d.id] = tier;
    }

    void TierNames(int tier, const array<string> &in names)
    {
        for (uint i = 0; i < names.length(); ++i) Tier(tier, ai.GetCircuitDef(names[i]));
    }

    bool BuiltBy(CCircuitDef@ d, const array<CCircuitDef@> &in builders)
    {
        for (uint i = 0; i < builders.length(); ++i) if (builders[i].CanBuild(d)) return true;
        return false;
    }

    // d builds one of `units`
    bool BuildsAny(CCircuitDef@ d, const array<CCircuitDef@> &in units)
    {
        for (uint i = 0; i < units.length(); ++i) if (d.CanBuild(units[i])) return true;
        return false;
    }

    // nano turret defs on the roster (tier 7, dense fields only)
    array<CCircuitDef@> nanoDefs;
    bool IsNanoDef(int defId)
    {
        for (uint i = 0; i < nanoDefs.length(); ++i) if (nanoDefs[i].id == defId) return true;
        return false;
    }

    // Once a game: the first tier a def is put in wins.
    void BuildRoster()
    {
        if (rosterReady) return;
        rosterReady = true;
        const int n = ai.GetDefCount() + 1;
        tierByDef.resize(n);
        for (int i = 0; i < n; ++i) tierByDef[i] = 0;
        // owner 2026-12-14: never on the roster (-1 blocks every Tier() below): the naval T2 metal extractors
        for (uint i = 0; i < Global::LolCannon::UnderwaterMexDefs.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(Global::LolCannon::UnderwaterMexDefs[i]);
            if (d !is null && d.id > 0 && d.id < n) tierByDef[d.id] = -1;
        }
        const array<string> sides = { "armada", "cortex", "legion" };
        // 1 advanced fusions and advanced geothermals
        TierNames(1, UnitHelpers::GetAllAdvancedFusionReactors());
        TierNames(1, array<string> = { "armageo", "corageo", "legageo", "armuwageo", "coruwageo", "leganavaladvgeo" });
        // 2 fusions (owner 2026-11-19: all 3 factions' fusions above the T2 heavy porc)
        TierNames(2, UnitHelpers::GetAllFusionReactors());
        // owner 2026-12-16: the enemy lolcannons - Ragnarok, Calamity, Starfall (names from units.json); their
        // "super" role kept them off every tier (tier 8 takes only non-super armed structures)
        TierNames(2, array<string> = { "armvulc", "corbuzz", "legstarfall" });
        TierNames(2, array<string> = { "armckfus", "armuwfus", "coruwfus", "leganavalfusion" });
        // owner 2026-11-30: the plain geothermals, land and offshore (tier 1 keeps only the advanced ones)
        TierNames(2, array<string> = { "armgeo", "corgeo", "leggeo", "armuwgeo", "coruwgeo", "leguwgeo" });
        // 3 Pulsar, Bulwark, Bastion
        TierNames(3, array<string> = { "armanni", "cordoom", "legbastion" });
        // 4 Keeper, Overseer, Soteria; the anti-nukes (Citadel, Prevailer, Aegis, Rampart)
        TierNames(4, array<string> = { "armgate", "corgate", "legdeflector", "legrampart" });
        // owner 2026-11-30: Prude (armgmm, safe geothermal) and Cerberus (corbhmth, geothermal plasma
        // battery); Rampart (legrampart) was already here
        TierNames(4, array<string> = { "armgmm", "corbhmth" });
        TierNames(4, UnitHelpers::GetAllAntiNukes());
        // 5 commanders, advanced energy converters
        for (int i = 1; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(i);
            if (UnitHelpers::IsCommander(d)) Tier(5, d);
        }
        for (uint s = 0; s < sides.length(); ++s) {
            Tier(5, ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(sides[s])));
            Tier(5, ai.GetCircuitDef(UnitHelpers::GetAdvNavalEnergyConverterNameForSide(sides[s])));
        }
        // 6, 7 and 8 from the build trees: who can build it decides its tech level
        array<CCircuitDef@> t1, t2, gantries;
        for (int i = 1; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(i);
            if (d is null || !d.IsMobile() || d.GetBuildSpeed() <= 0.0f) continue;
            const int level = UnitHelpers::IsCommander(d) ? 1 : UnitHelpers::GetConstructorTier(d);
            if (level == 1) t1.insertLast(d); else if (level == 2) t2.insertLast(d);
        }
        const array<string> gantryNames = UnitHelpers::GetAllGantries();
        for (uint i = 0; i < gantryNames.length(); ++i) {
            CCircuitDef@ g = ai.GetCircuitDef(gantryNames[i]);
            if (g !is null) gantries.insertLast(g);
        }
        const array<string> t1Eco = { "armsolar", "corsolar", "legsolar", "armadvsol", "coradvsol", "legadvsol",
            "armwin", "corwin", "legwin", "armtide", "cortide", "legtide", "armgeo", "corgeo", "leggeo", "armuwgeo", "coruwgeo", "leguwgeo",
            "armmakr", "cormakr", "legeconv", "armfmkr", "corfmkr", "legfeconv",
            "armestor", "corestor", "legestor", "armmstor", "cormstor", "legmstor", "armuwes", "coruwes", "leguwestore", "armuwms", "coruwms", "leguwmstore" };
        // 6 T3 units
        for (int i = 1; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(i);
            if (d !is null && tierByDef[i] == 0 && d.IsMobile() && BuiltBy(d, gantries)) Tier(6, d);
        }
        // 7 (owner 2026-11-30) T2 factories of every kind: a structure that builds a T2
        // constructor (bot, vehicle, aircraft, seaplane, ship, hover...); gantries build none.
        // Nano turrets (every side's *nanotc*: T1, T2, platforms): their tier only counts
        // in dense fields (FireControl: SetTierCluster). Air repair pads also build and make
        // nothing, so the name, not the build tree, says what a nano is.
        nanoDefs.resize(0);
        for (int i = 1; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(i);
            if (d is null || tierByDef[i] != 0 || d.IsMobile() || d.GetBuildSpeed() <= 0.0f) continue;
            if (BuildsAny(d, t2)) { Tier(7, d); continue; }   // T2 factories
            if (d.GetName().findFirst("nanotc") < 0) continue;
            Tier(7, d);
            nanoDefs.insertLast(d);
        }
        // 8 T1 porc, T1 economy, T2 porc (owner 2026-11-30: T2 porc down from 6)
        for (int i = 1; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(i);
            if (d is null || tierByDef[i] != 0 || d.IsMobile()) continue;
            const bool armed = d.HasSurfToLand() || d.HasSurfToWater() || d.HasSubToWater() || d.HasSurfToAir();
            const bool porc = armed && !d.IsRoleAny(Unit::Role::SUPER.mask);
            const bool eco = !armed && (d.GetExtractsMetal() > 0.0f || t1Eco.find(d.GetName()) >= 0);
            if (!porc && !eco) continue;
            if (BuiltBy(d, t1)) Tier(8, d);             // T1 porc, T1 economy
            else if (porc && BuiltBy(d, t2)) Tier(8, d);   // T2 porc
        }
        array<int> per(9, 0);
        for (int i = 0; i < n; ++i) if (tierByDef[i] > 0 && tierByDef[i] < 9) ++per[tierByDef[i]];
        for (int t = 1; t <= 8 && ai.teamId == ai.GetLeadTeamId(); ++t) {   // the names, once per ally team
            string names = "";
            for (int i = 0; i < n; ++i) {
                if (tierByDef[i] != t) continue;
                CCircuitDef@ d = ai.GetCircuitDef(i);
                if (d !is null) names += (names == "" ? "" : " ") + d.GetName() + "=" + int(d.costM);
            }
            GenericHelpers::LogUtil("[LolCannon] fire roster tier " + t + " (" + per[t] + "): " + names, 1);
        }
        GenericHelpers::LogUtil("[LolCannon] fire roster: tier 1 " + per[1] + ", 2 " + per[2] + ", 3 " + per[3] + ", 4 " + per[4]
            + ", 5 " + per[5] + ", 6 " + per[6] + ", 7 " + per[7] + " (" + nanoDefs.length() + " nano turrets, fields of "
            + Global::LolCannon::NanoFieldMin + "+), 8 " + per[8] + " defs (" + t1.length() + " T1 and " + t2.length() + " T2 constructor defs, "
            + gantries.length() + " gantries)", 1);
    }

    // Shields (owner 2026-11-20): the shield count, downrank, chain and dwell levers (settings/shared/lolcannon.as Shield*).
    void ShieldControl(CCircuitUnit@ u, CSuperTask@ st)
    {
        const string name = u.circuitDef.GetName();
        const bool star = (name == "legstarfall");
        const bool cal = (name == "corbuzz");
        const float muzzle = star ? Global::LolCannon::StarfallMuzzle : (cal ? Global::LolCannon::CalamityMuzzle : Global::LolCannon::RagnarokMuzzle);
        st.SetTierShields(Global::LolCannon::ShieldMax, Global::LolCannon::ShieldTierPenalty, Global::LolCannon::ShieldDwellAreas, muzzle, star);
        st.SetTierChain(Global::LolCannon::ShieldChain);
        // owner 2026-11-23: fire targets get the site search's arc test (ArcMuzzle < 0: Starfall, or ArcCheck off)
        const float arcMuzzle = ArcMuzzle(u.circuitDef);
        st.SetTierArc(arcMuzzle >= 0.0f ? AiMax(0, Global::LolCannon::ArcFireTierPenalty) : 0, AiMax(0.0f, arcMuzzle), Global::LolCannon::ArcStep);
        st.SetTierArcClearance(AiMax(0.0f, Global::LolCannon::ArcClearance));   // owner 2026-12-14: 16 elmos, as the site search
        st.SetTierUnderwaterMex(Global::LolCannon::UnderwaterMexDepth);         // owner 2026-12-14: no underwater metal extractors
        // owner 2026-11-24: roster targets only within the height-aware reach, a target never held without a shot
        st.SetTierReach(AimHeight(u.circuitDef), Global::LolCannon::ReachMargin, Global::LolCannon::NoFireSeconds, Global::LolCannon::NoFireSkipSeconds);
        if (Global::LolCannon::ShieldMax <= 0) return;
        // seconds become frames for Ragnarok and Calamity; Starfall volleys stay shots
        const float unit = star ? 1.0f : float(SECOND);
        const float afusBase = star ? Global::LolCannon::StarfallAfusBase : (cal ? Global::LolCannon::CalamityAfusBase : Global::LolCannon::RagnarokAfusBase);
        const float afusPer = star ? Global::LolCannon::StarfallAfusPerShield : (cal ? Global::LolCannon::CalamityAfusPerShield : Global::LolCannon::RagnarokAfusPerShield);
        const float otherBase = star ? Global::LolCannon::StarfallOtherBase : (cal ? Global::LolCannon::CalamityOtherBase : Global::LolCannon::RagnarokOtherBase);
        const float otherPer = star ? Global::LolCannon::StarfallOtherPerShield : (cal ? Global::LolCannon::CalamityOtherPerShield : Global::LolCannon::RagnarokOtherPerShield);
        const array<string> afus = UnitHelpers::GetAllAdvancedFusionReactors();
        for (uint i = 0; i < tierByDef.length(); ++i) {
            if (tierByDef[i] <= 0) continue;
            CCircuitDef@ d = ai.GetCircuitDef(int(i));
            if (d is null) continue;
            const bool isAfus = afus.find(d.GetName()) >= 0;
            st.SetTierDwell(d, (isAfus ? afusBase : otherBase) * unit, (isAfus ? afusPer : otherPer) * unit);
        }
    }

    // Military AiMakeTask: a lolcannon's CSuperTask orders roster targets; the unit fires at will otherwise.
    void FireControl(CCircuitUnit@ u, IUnitTask@ t)
    {
        if (!Enabled() || !Global::LolCannon::FireTiers || u is null || u.circuitDef is null || t is null
            || !IsCannon(u.circuitDef.GetName())) return;
        CSuperTask@ st = cast<CSuperTask>(t);
        if (st is null) return;
        BuildRoster();
        for (uint i = 0; i < tierByDef.length(); ++i)
            if (tierByDef[i] > 0) st.SetTargetTier(ai.GetCircuitDef(int(i)), tierByDef[i]);
        // owner 2026-11-30: nano turrets only where one volley's ground holds NanoFieldMin of them
        const string gunName = u.circuitDef.GetName();
        const float fieldR = (gunName == "legstarfall") ? Global::LolCannon::NanoFieldRadiusStarfall
            : (gunName == "corbuzz" ? Global::LolCannon::NanoFieldRadiusCalamity : Global::LolCannon::NanoFieldRadiusRagnarok);
        for (uint i = 0; i < nanoDefs.length(); ++i) st.SetTierCluster(nanoDefs[i], fieldR, Global::LolCannon::NanoFieldMin);
        st.SetTierRetarget(Global::LolCannon::FireRetargetFrames);
        if (u.circuitDef.GetName() == "legstarfall")
            st.SetTierRotation(Global::LolCannon::StarfallAreas, SECOND, Global::LolCannon::StarfallShotsPerArea, Global::LolCannon::AreaRadius);
        else
            st.SetTierRotation(Global::LolCannon::GunAreas, Global::LolCannon::GunAreaSeconds * SECOND, 0, Global::LolCannon::AreaRadius);
        st.SetTierBlastWatch(Global::LolCannon::BlastMinRadius, Global::LolCannon::BlastDropElmos,
            Global::LolCannon::BlastMinPoints, Global::LolCannon::BlastTierPenalty);
        st.SetTierBlastDepth(Global::LolCannon::BlastDepthScale, Global::LolCannon::BlastDropShare);
        ShieldControl(u, st);
        u.SetFireState(Global::LolCannon::FireState);   // owner 2026-10-26: fire at will; the tiered orders pick the target when one is in range
        GenericHelpers::LogUtil("[LolCannon] " + u.circuitDef.GetName() + " " + u.id + " fires at " + st.GetTierCount()
            + " roster defs, best tier first; fire state " + Global::LolCannon::FireState, 1);
    }

    // ---------------------------------------------------------------- the program

    void Begin(bool again)
    {
        rebuild = again;
        started = ai.frame;
        restoreHoldFrom = -1;
        nextRestoreAsk = 0;
        coverPlaced = false;
        orderFrame = -1;
        frameFrame = -1;
        nextCrewOrder = 0;
        ResetSlots();
        phase = BUILD;
        CCircuitDef@ st = Store();
        GenericHelpers::LogUtil("[LolCannon] program " + (again ? "rebuilds the lost cannon" : "starts cannon " + (built + 1)) + ": crews of 1 + "
            + Wanted(AIR) + " air + " + Wanted(STORE) + " storage + " + Wanted(GROUND) + " T1 ground; " + turretPos.length() + " turrets, " + storePos.length() + " "
            + (st is null ? "storages" : st.GetName()) + ", " + (Gun() is null ? "cannon" : Gun().GetName())
            + (siteLevel > 0 ? "; site at back level " + siteLevel : ""), 1);
    }

    int CountStanding(CCircuitDef@ d, const array<AIFloat3> &in at, float radius)
    {
        int n = 0;
        for (uint k = 0; k < at.length(); ++k) if (d !is null && aiBuilderMgr.FindOwnNear(at[k], radius, d) !is null) ++n;
        return n;
    }

    // One line per finished cannon: when it was ordered, framed, finished, and what stands beside it.
    void Report(CCircuitUnit@ g)
    {
        const float secs = (frameFrame >= 0) ? float(ai.frame - frameFrame) / float(SECOND) : -1.0f;
        GenericHelpers::LogUtil("[LolCannon] REPORT finished cannon=" + (rebuild ? built : built + 1) + (rebuild ? " (rebuild)" : "")
            + " def=" + g.circuitDef.GetName() + " unit=" + g.id + " role=" + (Global::AISettings::Role == AiRole::TECH ? "TECH" : "FRONT")
            + " site=" + int(site.x) + "," + int(site.z) + " program=" + (started / SECOND) + "s ordered=" + (orderFrame < 0 ? -1 : orderFrame / SECOND)
            + "s framed=" + (frameFrame < 0 ? -1 : frameFrame / SECOND) + "s finished=" + (ai.frame / SECOND) + "s build=" + int(secs)
            + "s back=" + siteLevel + " fails=" + fails + " nanos=" + CountStanding(Nano(), turretPos, 24.0f) + "/" + turretPos.length()
            + " storages=" + CountStanding(Store(), storePos, 32.0f) + "/" + storePos.length()
            + " crews=" + crewCount[STARTER] + "+" + crewCount[AIR] + "+" + crewCount[STORE] + "+" + crewCount[GROUND]
            + " metal=" + int(Economy::GetMinMetalIncomeLast10s()) + " energy=" + int(Economy::GetMinEnergyIncomeLast10s()), 1);
        watchIds.insertLast(g.id);
        watchSince.insertLast(ai.frame);
    }

    // The first roster target each finished cannon takes (CSuperTask's TIER log names it).
    void WatchFirstTargets()
    {
        for (int i = int(watchIds.length()) - 1; i >= 0; --i) {
            CCircuitUnit@ g = ai.GetTeamUnit(watchIds[i]);
            CSuperTask@ st = (g is null || g.task is null) ? null : cast<CSuperTask>(g.task);
            const int target = (st is null) ? -1 : st.GetTierTargetId();
            const int waited = (ai.frame - watchSince[i]) / SECOND;
            if (target < 0 && g !is null && waited < 1200) {
                if (waited > 0 && waited % 120 == 0)
                    GenericHelpers::LogUtil("[LolCannon] unit " + watchIds[i] + " no roster target yet after " + waited + "s: task "
                        + (g.task is null ? "none" : (st is null ? "not a super task (type " + g.task.GetType() + ")" : "tiered over " + st.GetTierCount() + " defs")), 1);
                continue;
            }
            GenericHelpers::LogUtil("[LolCannon] REPORT first_target unit=" + watchIds[i] + " enemy=" + target + " at=" + (ai.frame / SECOND)
                + "s after_finish=" + waited + "s" + (g is null ? " (cannon lost)" : (target < 0 ? " (none in 20 min)" : "")), 1);
            watchIds.removeAt(i); watchSince.removeAt(i);
        }
    }

    void Finish()
    {
        CCircuitUnit@ g = StandingGun();
        if (g is null) return;
        // Cover, scouting and lost-cannon checks use the real completed position.
        // Existing turret/storage slot arrays retain their own reserved positions.
        const AIFloat3 actual = g.GetPos(ai.frame);
        if (rebuild) {
            for (uint i = 0; i < doneSites.length(); ++i)
                if (MapHelpers::SqDist(doneSites[i], site) < 1.0f) { doneSites[i] = actual; break; }
        }
        site = actual;
        Report(g);
        if (!rebuild) {
            ++built;
            doneSites.insertLast(site);
            doneFacings.insertLast(facing);
            doneTargets.insertLast(siteTarget);
            doneBlocks.insertLast(blockCentre);
            topReach.insertLast(Global::LolCannon::TopUpFirstReach);
        }
        rebuild = false;
        fails = 0; siteLevel = 0; moveBack = false; failedSites.resize(0);
        stepCap = -1.0f; hold.End();
        LolCannonClear::NewCannon();   // the next cannon gets its own clearing rounds
        allyOnlyAsked = false;
        CountSite();
        const int stores = AiMax(CountStanding(Store(), storePos, 32.0f), storesNear);
        const int turrets = AiMax(CountStanding(Nano(), turretPos, 24.0f), nanosNear);
        const bool turretsShort = OpenTurrets() > 0;
        if ((stores < int(storePos.length()) || turretsShort) && Global::LolCannon::StoreFinishSeconds > 0) {
            // the storages and turrets are part of the order: their crews stay on them
            // with the cover to come every crew stays (owner 2026-10-31: the constructors
            // that built the cannon stay on the project until the cover stands)
            KeepOnly(STARTER, STORE, turretsShort || ExtrasOn(), Gun().GetName() + " stands; " + stores + " of " + storePos.length() + " storages, "
                + turrets + " of " + turretPos.length() + " turrets; their crews finish them" + (ExtrasOn() ? ", then the cover" : ""));
            phase = STORES;
            storesUntil = ai.frame + Global::LolCannon::StoreFinishSeconds * SECOND;
            // owner 2026-11-12: crews sat idle 60-300 s after the cannon stood while one or
            // two storages were short (the cover only began once the strip was done or
            // StoreFinishSeconds passed). The cover is laid out now and built alongside.
            if (ExtrasOn()) {
                PlaceExtras();
                coverPlaced = true;
                extrasStarted = ai.frame;
                GenericHelpers::LogUtil("[LolCannon] cover laid out as the cannon stands; built alongside the last storages and turrets", 1);
            }
            return;
        }
        if (BeginExtras(Gun().GetName() + " stands with its turrets and storages")) { ReleaseHeldBlock(); return; }
        ReleaseHeldBlock();
        ReleaseCrew(Gun().GetName() + " stands (" + built + " built; the next at " + int(Gate()) + " metal/s)");
        ProgramEnded();
    }

    // The finishing phase: done when every storage stands or no slot is left to
    // build (each short one found no free spot), and no turret slot is left open;
    // or after StoreFinishSeconds. The turret crews go once the turrets are done.
    void FinishStores()
    {
        const int stores = AiMax(CountStanding(Store(), storePos, 32.0f), storesNear);
        const bool done = stores >= int(storePos.length());
        const bool stuck = !done && OpenStores() == 0
            && aiBuilderMgr.FindUnfinishedNear(stripCentre, StoreReach(), Store()) is null;
        const bool turretsDone = !turretsOpen && aiBuilderMgr.FindUnfinishedNear(blockCentre, blockRadius, Nano()) is null;
        if (turretsDone && crewCount[AIR] + crewCount[GROUND] > 0 && !(done || stuck) && !ExtrasOn())
            KeepOnly(STARTER, STORE, false, "turrets " + CountStanding(Nano(), turretPos, 24.0f) + " of " + turretPos.length() + " done");
        if (!((done || stuck) && turretsDone) && ai.frame < storesUntil) return;
        string why = "";
        if (stuck) why = " (no free spot near the strip for the other " + (int(storePos.length()) - stores) + ")";
        else if (!done) why = " (gave up after " + Global::LolCannon::StoreFinishSeconds + " s)";
        GenericHelpers::LogUtil("[LolCannon] REPORT storages " + stores + "/" + storePos.length() + " turrets " + CountStanding(Nano(), turretPos, 24.0f)
            + "/" + turretPos.length() + " at=" + (ai.frame / SECOND) + "s" + why, 1);
        if (BeginExtras("storage strip " + (done ? "done" : "left short") + ", turrets " + (turretsDone ? "done" : "left short"))) { ReleaseHeldBlock(); return; }
        ReleaseHeldBlock();
        ReleaseCrew("storage strip " + (done ? "done" : "left short") + ", turrets " + (turretsDone ? "done" : "left short"));
        ProgramEnded();
    }

    // ---------------------------------------------------------------- the storage top-up

    // owner 2026-11-13 (Smolders, TECH team 11): a cannon that stands short of its
    // storages cannot fire well (the Starfall needs all 9 legadvestore). The strip's
    // crew gives up after StoreFinishSeconds, so once a cannon stands and its program
    // is past the strip (IDLE, EXTRAS or a later cannon's BUILD), every TopUpCheckSeconds
    // the first done site short of StoresNeeded() gets up to TopUpAtOnce storage
    // orders and as many of our T2 constructors to build them, until every storage
    // stands; nothing gives up while the cannon stands. Spots: a grid of storage
    // pitch round the cannon, aligned to its facing, out to the site's reach; scored
    // by distance, plus TopUpAheadPenalty per elmo towards the enemy, minus
    // TopUpPackBonus pitches per storage already beside it (a tidy block). The reach
    // grows TopUpReachStep (to TopUpMaxReach) whenever no spot reserves within it or
    // an order there came to nothing (that spot is then never chosen again).
    // Cost: one owned-unit scan per check while a site is short (the count and the
    // crew pick); a search only when an order is placed: candidates ~ (2 reach /
    // pitch)^2 scored once, at most TopUpProbes reservation tests.

    // The storages counted for done site i: ours (frames too) within this of it.
    float TopCountRadius(uint i, float step)
    {
        return AiMax(Global::LolCannon::StoreCountRadius, topReach[i] + step);
    }

    void TopGrow(uint i, const string &in why)
    {
        if (i >= topReach.length()) return;
        const float old = topReach[i];
        topReach[i] = AiMin(Global::LolCannon::TopUpMaxReach, topReach[i] + Global::LolCannon::TopUpReachStep);
        if (topReach[i] > old)
            GenericHelpers::LogUtil("[LolCannon] storage top-up: " + why + "; the search reaches " + int(topReach[i]) + " round the cannon now", 1);
    }

    bool TopSpotTaken(const AIFloat3 &in q, float step)
    {
        const float r = step * 0.9f;
        for (uint k = 0; k < topSpot.length(); ++k) if (MapHelpers::SqDist(topSpot[k], q) < r * r) return true;
        return false;
    }

    // The best free spot for a storage round done site i (see above); `id` its pinned
    // reservation (TECH), -1 for FRONT (ordered unpinned at the spot).
    bool TopSpot(uint i, AIFloat3 &out at, int &out id)
    {
        id = -1;
        at = doneSites[i];
        CCircuitDef@ st = Store();
        CCircuitDef@ gun = Gun();
        if (st is null || gun is null) return false;
        const int f = doneFacings[i];
        const AIFloat3 c = doneSites[i];
        const AIFloat3 side = Layout::Side(f), fwd = Layout::Fwd(f);
        const float step = AiMax(LolCannonMath::Pitch(Layout::Across(st, f)), LolCannonMath::Pitch(Layout::Along(st, f)));
        const float reach = topReach[i];
        const int rings = int(reach / step);
        // the cannon's footprint and one storage pitch round it stay clear (its yard)
        const float gunA = LolCannonMath::Pitch(Layout::Across(gun, f)) * 0.5f + step;
        const float gunL = LolCannonMath::Pitch(Layout::Along(gun, f)) * 0.5f + step;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        const AIFloat3 block = (i < doneBlocks.length()) ? doneBlocks[i] : AIFloat3(-1.0f, 0.0f, -1.0f);
        // the storages already standing near: the block grows beside them
        array<AIFloat3> have;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        const float haveR = reach + 2.0f * step;
        for (uint n = 0; n < ids.length(); ++n) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[n]);
            if (u is null || u.circuitDef !is st) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            if (MapHelpers::SqDist(p, c) <= haveR * haveR) have.insertLast(p);
        }
        const float packR = step * 1.6f;
        array<AIFloat3> cand;
        array<float> score;
        for (int a = -rings; a <= rings; ++a) {
            for (int b = -rings; b <= rings; ++b) {
                const float across = float(a) * step, along = float(b) * step;
                const float d2 = across * across + along * along;
                if (d2 > reach * reach) continue;
                if (AiMax(across, -across) < gunA && AiMax(along, -along) < gunL) continue;
                const AIFloat3 q = At(c, side, across, fwd, along);
                if (q.x < 64.0f || q.z < 64.0f || q.x > w - 64.0f || q.z > h - 64.0f) continue;
                if (BadStoreSpot(q) || OnBlockAt(st, q, block, f) || TopSpotTaken(q, step)) continue;
                int beside = 0;
                for (uint k = 0; k < have.length(); ++k) if (MapHelpers::SqDist(have[k], q) < packR * packR) ++beside;
                cand.insertLast(q);
                score.insertLast(sqrt(d2) + Global::LolCannon::TopUpAheadPenalty * AiMax(0.0f, along)
                    - Global::LolCannon::TopUpPackBonus * step * float(beside));
            }
        }
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) return false;
        bool ok = false;
        for (int probe = 0; probe < Global::LolCannon::TopUpProbes && !ok; ++probe) {
            int best = -1;
            for (uint k = 0; k < cand.length(); ++k)
                if (score[k] < 1e29f && (best < 0 || score[k] < score[best])) best = int(k);
            if (best < 0) break;
            const AIFloat3 q = cand[best];
            score[best] = 1e30f;   // tested
            if (!aiTerrainMgr.CanReserveBuilding(st, q, f)) continue;
            if (layoutOn) {
                id = aiTerrainMgr.ReserveBuilding(st, q, f);
                if (id < 0) continue;
                at = aiTerrainMgr.GetReservationPos(id);
            } else at = q;
            ok = true;
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        return ok;
    }

    // Once a second from Tick; the work every TopUpCheckSeconds.
    void TopUp()
    {
        if (!Global::LolCannon::StoreTopUp || ai.frame < nextTopUp) return;
        nextTopUp = ai.frame + AiMax(1, Global::LolCannon::TopUpCheckSeconds) * SECOND;
        CCircuitDef@ st = Store();
        CCircuitDef@ gun = Gun();
        if (st is null || gun is null) return;
        const float step = AiMax(LolCannonMath::Pitch(Layout::Across(st, 0)), LolCannonMath::Pitch(Layout::Along(st, 0)));
        // the orders: an ended one with nothing standing, or one alive with no frame for
        // TopUpNoFrameSeconds, marks its spot bad and widens the search
        for (int k = int(topTask.length()) - 1; k >= 0; --k) {
            IBuilderTask@ bt = cast<IBuilderTask>(topTask[k]);
            if (topTask[k] !is null && !topTask[k].IsDead()) {
                if (bt !is null && bt.target !is null) continue;   // its frame is down
                if (bt !is null && bt.GetBuildPos().x >= 0.0f) topSpot[k] = bt.GetBuildPos();
                if (ai.frame - topSince[k] < Global::LolCannon::TopUpNoFrameSeconds * SECOND) continue;
                aiBuilderMgr.AbortTask(topTask[k]);
                badStoreSpots.insertLast(topSpot[k]);
                if (topSite >= 0) TopGrow(uint(topSite), "a storage order at (" + int(topSpot[k].x) + ", " + int(topSpot[k].z) + ") put no frame down in "
                    + Global::LolCannon::TopUpNoFrameSeconds + " s");
            } else if (aiBuilderMgr.FindOwnNear(topSpot[k], 48.0f, st) is null
                && aiBuilderMgr.FindUnfinishedNear(topSpot[k], 48.0f, st) is null) {
                badStoreSpots.insertLast(topSpot[k]);
                if (topSite >= 0) TopGrow(uint(topSite), "a storage order at (" + int(topSpot[k].x) + ", " + int(topSpot[k].z) + ") ended with nothing standing");
            }
            topTask.removeAt(k); topSpot.removeAt(k); topSince.removeAt(k);
        }
        // the first done site whose cannon stands short of its storages; the current
        // program's own site while its strip crew still works it (BUILD, STORES) is left to them
        int pick = -1, missing = 0, unframed = 0;
        for (uint k = 0; k < topTask.length(); ++k) {
            IBuilderTask@ bt = cast<IBuilderTask>(topTask[k]);
            if (bt is null || bt.target is null) ++unframed;
        }
        for (uint i = 0; i < doneSites.length() && i < topReach.length() && pick < 0; ++i) {
            if ((phase == BUILD || phase == STORES) && MapHelpers::SqDist(doneSites[i], site) < 1.0f) continue;
            if (aiBuilderMgr.FindOwnNear(doneSites[i], 96.0f, gun) is null) continue;   // lost: CheckLost rebuilds it
            int done, all;
            CountNear(st, doneSites[i], TopCountRadius(i, step), done, all);
            const int lack = StoresNeeded() - all - ((topSite == int(i)) ? unframed : 0);
            // kept while a storage frame near it is unfinished (its order may have died) or our orders fly
            if (lack <= 0 && all - done <= 0 && !(topSite == int(i) && topTask.length() > 0)) continue;
            pick = int(i); missing = AiMax(0, lack);
            if (ai.frame >= nextTopLog) {
                nextTopLog = ai.frame + 60 * SECOND;
                GenericHelpers::LogUtil("[LolCannon] storage top-up: cannon at (" + int(doneSites[i].x) + ", " + int(doneSites[i].z) + ") has "
                    + done + " of " + StoresNeeded() + " " + st.GetName() + " (" + (all - done) + " framed), " + topTask.length()
                    + " order(s) in flight, " + topCrew.length() + " constructor(s) on it, reach " + int(topReach[i]), 1);
            }
        }
        if (pick != topSite) {
            // another site (or none): the old site's orders still unframed are dropped
            for (uint k = 0; k < topTask.length(); ++k) {
                IBuilderTask@ bt = cast<IBuilderTask>(topTask[k]);
                if (topTask[k] !is null && !topTask[k].IsDead() && (bt is null || bt.target is null)) aiBuilderMgr.AbortTask(topTask[k]);
            }
            topTask.resize(0); topSpot.resize(0); topSince.resize(0);
            topSite = pick;
        }
        if (pick < 0) {
            if (topCrew.length() > 0) {
                GenericHelpers::LogUtil("[LolCannon] storage top-up: every cannon has its " + StoresNeeded() + " " + st.GetName() + "; "
                    + topCrew.length() + " constructor(s) released", 1);
                topCrew.resize(0);
            }
            return;
        }
        // the crew: our nearest finished T2 constructors able to build it
        const int want = AiMin(AiMax(1, Global::LolCannon::TopUpAtOnce), AiMax(1, missing + int(topTask.length())));
        for (int k = int(topCrew.length()) - 1; k >= 0; --k)
            if (ai.GetTeamUnit(topCrew[k]) is null) topCrew.removeAt(k);
        while (int(topCrew.length()) < want) {
            array<Id>@ ids = ai.GetOwnedUnitIds();
            CCircuitUnit@ best = null;
            float bestD = 1e30f;
            for (uint n = 0; n < ids.length(); ++n) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[n]);
                if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f || !u.circuitDef.CanBuild(st)) continue;
                const string name = u.circuitDef.GetName();
                if (!IsT2Air(name) && T2_GROUND.find(name) < 0) continue;   // constructors only, never labs or turrets
                if (topCrew.find(u.id) >= 0 || crewOf.exists(Key(u.id)) || LrpcBlock::IsCrew(u.id)) continue;
                if (u.task !is null && u.task.GetType() == int(Task::Type::PLAYER)) continue;   // a player's own unit
                if (Team::CatalystTrade::IsTraded(u.id)) continue;
                // one on a structure frame of its own finishes it first (taken on a later check)
                IBuilderTask@ own = cast<IBuilderTask>(u.task);
                if (own !is null && !own.IsDead() && own.target !is null && own.GetBuildType() < int(Task::BuildType::REPAIR)) continue;
                const float d = MapHelpers::SqDist(u.GetPos(ai.frame), doneSites[pick]);
                if (d < bestD) { bestD = d; @best = u; }
            }
            if (best is null) break;
            topCrew.insertLast(best.id);
            GenericHelpers::LogUtil("[LolCannon] storage top-up: " + best.circuitDef.GetName() + " " + best.id + " taken off its task, "
                + int(sqrt(bestD)) + " from the cannon", 1);
            IUnitTask@ t = TopUpWork(best);
            if (t !is null) aiBuilderMgr.AssignTask(best, t);
        }
        if (topCrew.length() == 0) return;   // nobody able yet: the orders wait for a constructor
        // the orders
        while (missing > 0 && int(topTask.length()) < AiMax(1, Global::LolCannon::TopUpAtOnce)) {
            AIFloat3 at;
            int id = -1;
            if (!TopSpot(uint(pick), at, id)) {
                if (topReach[pick] >= Global::LolCannon::TopUpMaxReach) {
                    if (ai.frame >= nextTopLog) {
                        nextTopLog = ai.frame + 60 * SECOND;
                        GenericHelpers::LogUtil("[LolCannon] storage top-up: no free spot within " + int(topReach[pick]) + " of the cannon; tried again", 1);
                    }
                    // spots marked bad may be good again later (wrecks cleared, ground restored)
                    badStoreSpots.resize(0);
                } else TopGrow(uint(pick), "no free spot within " + int(topReach[pick]));
                break;
            }
            IUnitTask@ t = OrderAt(Task::BuildType::STORE, st, at, id);
            if (t is null) {
                if (id >= 0) aiTerrainMgr.ReleaseReservation(id);
                badStoreSpots.insertLast(at);
                break;
            }
            topTask.insertLast(t); topSpot.insertLast(at); topSince.insertLast(ai.frame);
            --missing;
            GenericHelpers::LogUtil("[LolCannon] storage top-up: " + st.GetName() + " ordered at (" + int(at.x) + ", " + int(at.z) + "), "
                + int(at.distance2D(doneSites[pick])) + " from the cannon" + (id >= 0 ? ", pinned" : ""), 1);
        }
    }

    // A top-up constructor's next piece of work: a storage frame near the site helped,
    // else the order in flight with the fewest hands; null when there is none.
    IUnitTask@ TopUpWork(CCircuitUnit@ u)
    {
        CCircuitDef@ st = Store();
        if (st is null || topSite < 0 || topSite >= int(doneSites.length())) return null;
        const float step = AiMax(LolCannonMath::Pitch(Layout::Across(st, 0)), LolCannonMath::Pitch(Layout::Along(st, 0)));
        CCircuitUnit@ unf = aiBuilderMgr.FindUnfinishedNear(doneSites[topSite], TopCountRadius(uint(topSite), step), st);
        if (unf !is null) return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, unf, 30 * SECOND));
        IUnitTask@ best = null;
        uint hands = 0;
        for (uint k = 0; k < topTask.length(); ++k) {
            if (topTask[k] is null || topTask[k].IsDead()) continue;
            const uint n = topTask[k].GetUnits().length();
            if (best is null || n < hands) { @best = topTask[k]; hands = n; }
        }
        return best;
    }

    // ---------------------------------------------------------------- the cover

    // A free spot for cover group g's def d round `base`: rings rFrom..rTo of the def's
    // pitch along side/fwd, nearest first, that reserves, is clear of allied buildings
    // and buildable. ExtraSpotOk keeps each group where it does its job; spots near an
    // earlier failed one are skipped.
    bool FindExtraSpot(CCircuitDef@ d, const AIFloat3 &in base, int g, const AIFloat3 &in side, const AIFloat3 &in fwd, bool ahead,
        int rFrom, int rTo, AIFloat3 &out at, int &out id)
    {
        id = -1;
        const float step = ExtraStep(d);
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        for (int r = rFrom; r <= rTo; ++r) {
            for (int a = -r; a <= r; ++a) {
                for (int b = -r; b <= r; ++b) {
                    if (AiMax(a, -a) != r && AiMax(b, -b) != r) continue;   // the ring only
                    const AIFloat3 q = At(base, side, float(a) * step, fwd, float(b) * step);
                    if (q.x < 64.0f || q.z < 64.0f || q.x > w - 64.0f || q.z > h - 64.0f) continue;
                    if (!ExtraSpotOk(g, q, base, ahead, step)) continue;
                    if (aiTerrainMgr.IsAllyLayoutBlocked(d, q, facing)) continue;
                    if (!aiTerrainMgr.CanReserveBuilding(d, q, facing)) continue;
                    const int r2 = aiTerrainMgr.ReserveBuilding(d, q, facing);
                    if (r2 < 0) continue;
                    if (!aiTerrainMgr.IsReservationBuildable(r2)) { aiTerrainMgr.ReleaseReservation(r2); continue; }
                    at = aiTerrainMgr.GetReservationPos(r2);
                    id = r2;
                    return true;
                }
            }
        }
        return false;
    }

    float ExtraStep(CCircuitDef@ d)
    {
        return AiMax(LolCannonMath::Pitch(Layout::Across(d, facing)), LolCannonMath::Pitch(Layout::Along(d, facing))) + 16.0f;
    }

    // Where cover group g may go (owner 2026-11-07: when the best spots are blocked by
    // allied buildings or terrain, a new spot that still lets the shields cover the
    // cannon and keeps the heavy porc staggered forward towards the enemy).
    //   with `ahead`: nearer the enemy start than the cannon by 64 (Scylla 2026-10-31)
    //   shields: within ExtraShieldReach of the cannon
    //   heavy porc: no further back along the line to the enemy than its laid-out
    //     spot less one pitch
    //   all: inside ExtraCountRadius (less 64), where they are counted
    //   none within 48 of a spot whose orders failed
    bool ExtraSpotOk(int g, const AIFloat3 &in q, const AIFloat3 &in base, bool ahead, float step)
    {
        if (q.distance2D(site) > Global::LolCannon::ExtraCountRadius - 64.0f) return false;
        if (ahead && siteTarget.x >= 0.0f && q.distance2D(siteTarget) > site.distance2D(siteTarget) - 64.0f) return false;
        if (g == 0 && q.distance2D(site) > Global::LolCannon::ExtraShieldReach) return false;
        if (g == 3 && q.distance2D(base) > Global::LolCannon::ExtraJammerReach) return false;   // the jammer stays by the middle
        if (g == LAUNCHER && q.distance2D(base) > Global::LolCannon::ExtraLauncherReach) return false;   // ... and the launcher
        if (g == 1) {
            const float qa = (q.x - site.x) * extraFwd.x + (q.z - site.z) * extraFwd.z;
            const float ba = (base.x - site.x) * extraFwd.x + (base.z - site.z) * extraFwd.z;
            if (qa < ba - step) return false;
        }
        for (uint i = 0; i < badExtraSpots.length(); ++i)
            if (MapHelpers::SqDist(badExtraSpots[i], q) < 48.0f * 48.0f) return false;
        return true;
    }

    // A shield with no room ahead (All That Glitters 2026-11-07: the turret block and
    // the storages filled the ring ahead of a Ragnarok): any free spot round the cannon
    // within ExtraShieldReach, to the sides or behind, still covers it; the nearest to
    // the enemy start first, and away from the other shield.
    bool ShieldRoundCannon(CCircuitDef@ d, int k, AIFloat3 &out at, int &out id)
    {
        id = -1;
        const float step = ExtraStep(d);
        const int rings = int(Global::LolCannon::ExtraShieldReach / step) + 1;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        const AIFloat3 side = Layout::Side(facing), fwd = Layout::Fwd(facing);
        float best = 1e30f;
        AIFloat3 bestAt;
        for (int a = -rings; a <= rings; ++a) {
            for (int b = -rings; b <= rings; ++b) {
                const AIFloat3 q = At(site, side, float(a) * step, fwd, float(b) * step);
                if (q.x < 64.0f || q.z < 64.0f || q.x > w - 64.0f || q.z > h - 64.0f) continue;
                if (q.distance2D(site) > Global::LolCannon::ExtraShieldReach) continue;
                if (!ExtraSpotOk(0, q, q, false, step)) continue;
                bool clash = false;   // two shields apart, not stacked
                for (uint j = 0; j < extraPos[0].length(); ++j)
                    if (int(j) != k && extraPos[0][j].distance2D(q) < 160.0f) clash = true;
                if (clash) continue;
                const float score = (siteTarget.x >= 0.0f) ? q.distance2D(siteTarget) : q.distance2D(site);
                if (score >= best) continue;
                if (aiTerrainMgr.IsAllyLayoutBlocked(d, q, facing) || !aiTerrainMgr.CanReserveBuilding(d, q, facing)) continue;
                best = score; bestAt = q;
            }
        }
        if (best > 1e29f) return false;
        const int r2 = aiTerrainMgr.ReserveBuilding(d, bestAt, facing);
        if (r2 < 0) return false;
        if (!aiTerrainMgr.IsReservationBuildable(r2)) { aiTerrainMgr.ReleaseReservation(r2); return false; }
        at = aiTerrainMgr.GetReservationPos(r2);
        id = r2;
        return true;
    }

    // The cover's slot for def d centred on `base`: the nearest good spot round it
    // (3 rings), else further out (to ExtraRepickRings), else `base` itself, unpinned.
    void PlaceExtra(CCircuitDef@ d, const AIFloat3 &in base, int g, const AIFloat3 &in side, const AIFloat3 &in fwd, bool ahead)
    {
        AIFloat3 at;
        int id = -1;
        bool ok = FindExtraSpot(d, base, g, side, fwd, ahead, 0, 3, at, id);
        if (!ok) ok = FindExtraSpot(d, base, g, side, fwd, ahead, 4, Global::LolCannon::ExtraRepickRings, at, id);
        if (!ok && g == 0) ok = ShieldRoundCannon(d, int(extraPos[g].length()), at, id);
        extraPos[g].insertLast(ok ? at : base);
        extraRes[g].insertLast(ok ? id : -1);
        extraBase[g].insertLast(base);
        extraSide[g].insertLast(side);
        extraAlong[g].insertLast(fwd);
        extraAhead[g].insertLast(ahead);
        extraRepicks[g].insertLast(0);
    }

    // Once every 10 s in EXTRAS: a slot whose orders came to nothing three times, with
    // nothing of its group standing on it, gets a new spot (up to ExtraRepicks times).
    void ReplaceExtras()
    {
        if (ai.frame < nextExtraFix) return;
        nextExtraFix = ai.frame + 10 * SECOND;
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        bool switched = false;
        for (int g = 0; g < COVER_GROUPS; ++g) {
            CCircuitDef@ d = ExtraDef(g);
            if (d is null) continue;
            for (uint k = 0; k < extraPos[g].length(); ++k) {
                if (extraMiss[g][k] < 3 || extraRepicks[g][k] >= Global::LolCannon::ExtraRepicks) continue;
                if (extraTask[g][k] !is null && !extraTask[g][k].IsDead()) continue;
                if (aiBuilderMgr.FindOwnNear(extraPos[g][k], 40.0f, d) !is null) continue;
                if (!switched && !layoutOn) {
                    if (!aiTerrainMgr.SetLayoutEnabled(true)) return;
                    switched = true;
                }
                const AIFloat3 old = extraPos[g][k];
                badExtraSpots.insertLast(old);
                if (extraRes[g][k] >= 0) { aiTerrainMgr.ReleaseReservation(extraRes[g][k]); extraRes[g][k] = -1; }
                ++extraRepicks[g][k];
                AIFloat3 at;
                int id = -1;
                bool found = FindExtraSpot(d, extraBase[g][k], g, extraSide[g][k], extraAlong[g][k], extraAhead[g][k], 0,
                        Global::LolCannon::ExtraRepickRings, at, id);
                if (!found && g == 0) found = ShieldRoundCannon(d, k, at, id);
                if (!found) {
                    extraRepicks[g][k] = Global::LolCannon::ExtraRepicks;   // nowhere left: given up
                    GenericHelpers::LogUtil("[LolCannon] cover " + ExtraWhat(g) + " " + (k + 1) + " of " + extraPos[g].length() + " at (" + int(old.x)
                        + ", " + int(old.z) + "): 3 failed orders and no other free spot; given up", 1);
                    continue;
                }
                extraPos[g][k] = at; extraRes[g][k] = id; extraMiss[g][k] = 0; @extraTask[g][k] = null;
                GenericHelpers::LogUtil("[LolCannon] cover " + ExtraWhat(g) + " " + (k + 1) + " of " + extraPos[g].length() + " moved from (" + int(old.x)
                    + ", " + int(old.z) + ") to (" + int(at.x) + ", " + int(at.z) + ") after 3 failed orders, " + int(at.distance2D(site)) + " from the cannon", 1);
            }
        }
        if (switched) aiTerrainMgr.SetLayoutEnabled(false);
    }

    // The cover's slots round the cannon, facing the enemy start it is sited against
    // (Layout::Fwd(facing) points at it): the shields just ahead of the cannon's front
    // edge (and of the block's and the strip's), the heavy porc ExtraPorcAhead past
    // them, both spread across the facing; the flak behind the cannon.
    void PlaceExtras()
    {
        CCircuitDef@ gun = Gun();
        CCircuitDef@ nano = Nano();
        CCircuitDef@ st = Store();
        for (int g = 0; g < COVER_GROUPS; ++g) {
            extraPos[g].resize(0); extraRes[g].resize(0); extraTask[g].resize(0); extraMiss[g].resize(0);
            extraBase[g].resize(0); extraSide[g].resize(0); extraAlong[g].resize(0); extraAhead[g].resize(0); extraRepicks[g].resize(0);
        }
        if (gun is null) return;
        const int f = facing;
        const float gunHalfL = LolCannonMath::Pitch(Layout::Along(gun, f)) * 0.5f;
        const int rows = Global::LolCannon::TurretRows + AiMax(0, Global::LolCannon::TurretSpareRows);
        const float blockHalfL = (nano is null) ? 0.0f : float(rows) * LolCannonMath::Pitch(Layout::Along(nano, f)) * 0.5f;
        const int sr = LolCannonMath::Rows(StoresNeeded(), Global::LolCannon::StorageCols) + AiMax(0, Global::LolCannon::StorageSpareRows);
        const float stripHalfL = (st is null) ? 0.0f : float(sr) * LolCannonMath::Pitch(Layout::Along(st, f)) * 0.5f;
        const float front = AiMax(gunHalfL, AiMax(blockHalfL, stripHalfL)) + 32.0f;
        const AIFloat3 side = Layout::Side(f), fwd = Layout::Fwd(f);
        // the shields and the heavy porc go out along the true line to the enemy start,
        // spread across it (Scylla test 2026-10-31: spread across the cardinal facing, with
        // the start 40 degrees off it, one heavy porc stood further from the start than the
        // cannon). `front` / cos keeps them clear of the cannon's, block's and strip's front edge.
        AIFloat3 tFwd = fwd, tSide = side;
        float cosT = 1.0f;
        if (siteTarget.x >= 0.0f) {
            const float dx = siteTarget.x - site.x, dz = siteTarget.z - site.z, len = sqrt(dx * dx + dz * dz);
            if (len > 1.0f) {
                tFwd = AIFloat3(dx / len, 0.0f, dz / len);
                tSide = AIFloat3(-tFwd.z, 0.0f, tFwd.x);
                cosT = AiMax(0.7f, tFwd.x * fwd.x + tFwd.z * fwd.z);
            }
        }
        const float frontT = front / cosT;
        extraFwd = tFwd;
        badExtraSpots.resize(0);
        nextExtraFix = 0;
        // the reservations need the layout on (FRONT runs none: switched on for this only)
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) {
            GenericHelpers::LogUtil("[LolCannon] cover: the profile's layout gate is closed; its slots go unreserved", 1);
        }
        CCircuitDef@ shield = ExtraDef(0);
        CCircuitDef@ porc = ExtraDef(1);
        CCircuitDef@ flak = ExtraDef(2);
        float shieldAhead = frontT;
        if (shield !is null) {
            const float half = LolCannonMath::Pitch(Layout::Along(shield, f)) * 0.5f;
            shieldAhead = frontT + half;
            const int n = ExtraWanted(0);
            for (int k = 0; k < n; ++k)
                PlaceExtra(shield, At(site, tSide, LolCannonMath::Offset(k, n, n > 1 ? Global::LolCannon::ExtraShieldSpread / float(n - 1) : 0.0f), tFwd, shieldAhead), 0, tSide, tFwd, true);
            shieldAhead += half;
        }
        if (porc !is null) {
            const float half = LolCannonMath::Pitch(Layout::Along(porc, f)) * 0.5f;
            const float along = shieldAhead + Global::LolCannon::ExtraPorcAhead + half;
            const int n = ExtraWanted(1);
            for (int k = 0; k < n; ++k)
                PlaceExtra(porc, At(site, tSide, LolCannonMath::Offset(k, n, n > 1 ? Global::LolCannon::ExtraPorcSpread / float(n - 1) : 0.0f), tFwd, along), 1, tSide, tFwd, true);
        }
        if (flak !is null) {
            const float half = LolCannonMath::Pitch(Layout::Along(flak, f)) * 0.5f;
            const int n = ExtraWanted(2);
            for (int k = 0; k < n; ++k)
                PlaceExtra(flak, At(site, side, LolCannonMath::Offset(k, n, 160.0f), fwd, -(front + half)), 2, side, fwd, false);
        }
        CCircuitDef@ jammer = ExtraDef(3);
        if (jammer !is null) {
            // owner 2026-11-18: near the middle of the site (the cannon, its turret block and its storage strip),
            // so its jamming radius hides all of them; the nearest free spot round that middle
            AIFloat3 mid = site;
            if (blockCentre.x >= 0.0f && stripCentre.x >= 0.0f)
                mid = AIFloat3((site.x + blockCentre.x + stripCentre.x) / 3.0f, 0.0f, (site.z + blockCentre.z + stripCentre.z) / 3.0f);
            const int n = ExtraWanted(3);
            for (int k = 0; k < n; ++k)
                PlaceExtra(jammer, At(mid, side, LolCannonMath::Offset(k, n, 160.0f), fwd, 0.0f), 3, side, fwd, false);
        }
        CCircuitDef@ launcher = ExtraDef(LAUNCHER);
        if (launcher !is null) {
            // owner 2026-11-19: the side's T2 tactical launcher, within the site like the jammer (its slot is the
            // nearest free spot round the same middle, the jammer's already taken); ordered last (CoverBeforeLauncher)
            AIFloat3 mid = site;
            if (blockCentre.x >= 0.0f && stripCentre.x >= 0.0f)
                mid = AIFloat3((site.x + blockCentre.x + stripCentre.x) / 3.0f, 0.0f, (site.z + blockCentre.z + stripCentre.z) / 3.0f);
            const int n = ExtraWanted(LAUNCHER);
            for (int k = 0; k < n; ++k)
                PlaceExtra(launcher, At(mid, side, LolCannonMath::Offset(k, n, 200.0f), fwd, 0.0f), LAUNCHER, side, fwd, false);
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        for (int g = 0; g < COVER_GROUPS; ++g)
            for (uint k = 0; k < extraPos[g].length(); ++k) { extraTask[g].insertLast(null); extraMiss[g].insertLast(0); }
    }

    // Our cover of group g: finished, and all (frames too), each within 96 of one of
    // the group's slots (not every one of ours within ExtraCountRadius: All That
    // Glitters 2026-11-07 read an older T2 flak as the cover's), at most one a slot.
    void ExtraCount(int g, int &out done, int &out all)
    {
        done = 0; all = 0;
        CCircuitDef@ d = ExtraDef(g);
        if (d is null) return;
        const int want = int(extraPos[g].length());
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef !is d) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            bool near = false;
            for (int k = 0; k < want && !near; ++k) near = MapHelpers::SqDist(p, extraPos[g][k]) <= 96.0f * 96.0f;
            if (!near) continue;
            ++all;
            if (u.GetBuildProgress() >= 1.0f) ++done;
        }
        if (all > want) all = want;
        if (done > want) done = want;
    }

    // Slot k of group g has one of ours finished on it.
    bool ExtraStands(int g, int k)
    {
        CCircuitDef@ d = ExtraDef(g);
        return d !is null && aiBuilderMgr.FindOwnNear(extraPos[g][k], 96.0f, d) !is null;
    }

    int ExtraFlying(int g)
    {
        int n = 0;
        for (uint k = 0; k < extraTask[g].length(); ++k) if (extraTask[g][k] !is null && !extraTask[g][k].IsDead()) ++n;
        return n;
    }

    // The cover stands (or every short slot was given up) once a second.
    bool ExtraGroupDone(int g, int &out done)
    {
        int all;
        ExtraCount(g, done, all);
        const int want = int(extraPos[g].length());
        if (done >= want) return true;
        if (ExtraFlying(g) > 0 || all > done) return false;
        for (uint k = 0; k < extraMiss[g].length(); ++k) {
            if (ExtraStands(g, int(k))) continue;   // a standing slot is not short
            if (extraMiss[g][k] < 3 || extraRepicks[g][k] < Global::LolCannon::ExtraRepicks) return false;
        }
        return true;   // every short slot came to nothing three times, on each spot it was given
    }

    // The cover begins (owner 2026-10-31): the turrets, the storages and the cannon
    // stand; every crew stays on. False when there is no cover to build.
    bool BeginExtras(const string &in why)
    {
        if (!ExtrasOn() || Gun() is null || site.x < 0.0f) return false;
        if (!coverPlaced) { PlaceExtras(); extrasStarted = ai.frame; }
        coverPlaced = true;
        int slots = 0, reserved = 0;
        string at = "";
        for (int g = 0; g < COVER_GROUPS; ++g) {
            slots += int(extraPos[g].length());
            for (uint k = 0; k < extraPos[g].length(); ++k) {
                if (extraRes[g][k] >= 0) ++reserved;
                at += (at == "" ? "" : ", ") + ExtraWhat(g) + " (" + int(extraPos[g][k].x) + ", " + int(extraPos[g][k].z) + ")";
            }
        }
        if (slots == 0) return false;
        phase = EXTRAS;
        ReleaseUnable();
        nextCoverClaim = 0;
        ClaimCoverCrew();
        extrasUntil = ai.frame + Global::LolCannon::ExtrasFinishSeconds * SECOND;
        nextExtrasLog = ai.frame + 60 * SECOND;
        CCircuitDef@ d0 = ExtraDef(0);
        CCircuitDef@ d1 = ExtraDef(1);
        CCircuitDef@ d2 = ExtraDef(2);
        CCircuitDef@ d3 = ExtraDef(3);
        CCircuitDef@ d4 = ExtraDef(LAUNCHER);
        GenericHelpers::LogUtil("[LolCannon] cover begins (" + why + "): " + ExtraWanted(0) + " " + (d0 is null ? "?" : d0.GetName()) + ", "
            + ExtraWanted(1) + " " + (d1 is null ? "?" : d1.GetName()) + ", " + ExtraWanted(2) + " " + (d2 is null ? "?" : d2.GetName())
            + ", " + ExtraWanted(3) + " " + (d3 is null ? "?" : d3.GetName()) + ", then " + ExtraWanted(LAUNCHER) + " " + (d4 is null ? "?" : d4.GetName())
            + " facing " + facing + " towards (" + int(siteTarget.x) + ", " + int(siteTarget.z) + "), " + reserved + " of " + slots
            + " slots reserved: " + at + "; crews kept " + crewCount[STARTER] + "+" + crewCount[AIR] + "+" + crewCount[STORE] + "+" + crewCount[GROUND], 1);
        return true;
    }

    // A crew member's piece of the cover: a free slot ordered (any group, shields
    // first), else a frame of the cover helped (any constructor can), else an order
    // in flight helped; null when nothing is left for this unit.
    // owner 2026-11-19: the tactical launcher is the cover's final step: it is ordered only once the shields,
    // the heavy porc, the flak and the jammer stand (or each short slot was given up, ExtraGroupDone).
    // Cached per frame: crews ask many times a second, each check is O(slots) FindOwnNear.
    int launcherGateFrame = -1;
    bool launcherGate = false;
    bool CoverBeforeLauncher()
    {
        if (launcherGateFrame == ai.frame) return launcherGate;
        launcherGateFrame = ai.frame;
        launcherGate = true;
        for (int g = 0; g < LAUNCHER && launcherGate; ++g) {
            int done;
            if (!ExtraGroupDone(g, done)) launcherGate = false;
        }
        return launcherGate;
    }

    IUnitTask@ ExtraWork(CCircuitUnit@ u)
    {
        for (int g = 0; g < COVER_GROUPS; ++g) {
            CCircuitDef@ d = ExtraDef(g);
            if (d is null || !u.circuitDef.CanBuild(d)) continue;
            if (g == LAUNCHER && !CoverBeforeLauncher()) continue;   // the last step, after the rest of the cover
            int done, all;
            ExtraCount(g, done, all);
            if (all + ExtraFlying(g) >= int(extraPos[g].length())) {   // full: as many stand, are framed or ordered as slots
                bool first = false;
                IUnitTask@ orphan = Unworked(extraTask[g], "cover " + ExtraWhat(g), first);   // but one nobody works is handed out (see SlotWork)
                if (orphan is null) continue;
                if (first) GenericHelpers::LogUtil("[LolCannon] " + u.circuitDef.GetName() + " " + u.id + " takes an unworked cover " + ExtraWhat(g) + " order", 1);
                return orphan;
            }
            for (uint k = 0; k < extraPos[g].length(); ++k) {
                IUnitTask@ t = extraTask[g][k];
                if ((t !is null && !t.IsDead()) || extraMiss[g][k] >= 3) continue;
                if (aiBuilderMgr.FindOwnNear(extraPos[g][k], 40.0f, d) !is null) continue;
                if (t !is null) ++extraMiss[g][k];   // its last order ended with nothing standing
                if (extraRes[g][k] >= 0 && !aiTerrainMgr.IsLayoutEnabled()) {
                    // FRONT: a held slot is let go for its own order, which goes there unpinned
                    aiTerrainMgr.ReleaseReservation(extraRes[g][k]);
                    extraRes[g][k] = -1;
                }
                // the jammer as DEFENCE too: a RADAR task was left at once by its builder every time (headless 11-18)
                const Task::BuildType type = (g == 1) ? Task::BuildType::BUNKER : Task::BuildType::DEFENCE;
                @extraTask[g][k] = OrderAt(type, d, extraPos[g][k], extraRes[g][k]);
                orphanHand.delete("cover " + ExtraWhat(g) + ":" + k); orphanSince.delete("cover " + ExtraWhat(g) + ":" + k);
                if (extraTask[g][k] is null) { ++extraMiss[g][k]; continue; }
                extraRes[g][k] = -1;   // pinned (TECH) or let go (FRONT): the order owns the spot now
                GenericHelpers::LogUtil("[LolCannon] " + u.circuitDef.GetName() + " " + u.id + " orders cover " + ExtraWhat(g) + " " + d.GetName()
                    + " " + (k + 1) + " of " + extraPos[g].length() + " at (" + int(extraPos[g][k].x) + ", " + int(extraPos[g][k].z) + ")", 1);
                return extraTask[g][k];
            }
        }
        for (int g = 0; g < COVER_GROUPS; ++g) {
            CCircuitUnit@ unf = (ExtraDef(g) is null) ? null : aiBuilderMgr.FindUnfinishedNear(site, Global::LolCannon::ExtraCountRadius, ExtraDef(g));
            if (unf !is null) return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, unf, 30 * SECOND));
        }
        for (int g = 0; g < COVER_GROUPS; ++g) {
            CCircuitDef@ d = ExtraDef(g);
            if (d is null || !u.circuitDef.CanBuild(d)) continue;
            for (uint k = 0; k < extraTask[g].length(); ++k)
                if (extraTask[g][k] !is null && !extraTask[g][k].IsDead()) return extraTask[g][k];
        }
        return null;
    }

    // Once a second in EXTRAS: the crews go once every group stands or is given up,
    // no crew member can build any of it, or ExtrasFinishSeconds pass.
    void FinishExtras()
    {
        array<int> done(COVER_GROUPS, 0);
        bool all = true;
        for (int g = 0; g < COVER_GROUPS; ++g) if (!ExtraGroupDone(g, done[g])) all = false;
        bool able = false;
        array<string>@ keys = crewOf.getKeys();
        for (uint i = 0; i < keys.length() && !able; ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null || u.circuitDef is null) continue;
            for (int g = 0; g < COVER_GROUPS && !able; ++g) if (ExtraDef(g) !is null && u.circuitDef.CanBuild(ExtraDef(g))) able = true;
        }
        bool frames = false;
        for (int g = 0; g < COVER_GROUPS && !frames; ++g)
            frames = ExtraDef(g) !is null && aiBuilderMgr.FindUnfinishedNear(site, Global::LolCannon::ExtraCountRadius, ExtraDef(g)) !is null;
        const bool stuck = !all && !able && !frames;
        const bool late = ai.frame >= extrasUntil;
        const string tally = "shields=" + done[0] + "/" + extraPos[0].length() + " heavy=" + done[1] + "/" + extraPos[1].length()
            + " flak=" + done[2] + "/" + extraPos[2].length() + " jammer=" + done[3] + "/" + extraPos[3].length()
            + " launcher=" + done[LAUNCHER] + "/" + extraPos[LAUNCHER].length();
        if (!all && !stuck && !late) {
            if (ai.frame >= nextExtrasLog) {
                nextExtrasLog = ai.frame + 60 * SECOND;
                GenericHelpers::LogUtil("[LolCannon] cover: " + tally + ", " + (ExtraFlying(0) + ExtraFlying(1) + ExtraFlying(2) + ExtraFlying(3) + ExtraFlying(LAUNCHER)) + " order(s) in flight, crews "
                    + crewCount[STARTER] + "+" + crewCount[AIR] + "+" + crewCount[STORE] + "+" + crewCount[GROUND], 1);
            }
            return;
        }
        const string why = all ? "done" : (stuck ? "no crew member can build the rest" : "gave up after " + Global::LolCannon::ExtrasFinishSeconds + " s");
        GenericHelpers::LogUtil("[LolCannon] REPORT cover " + tally + " at=" + (ai.frame / SECOND) + "s took=" + ((ai.frame - extrasStarted) / SECOND) + "s (" + why + ")", 1);
        // slots never ordered still hold their reservation (TECH too: an ordered one is -1, owned by its order)
        for (int g = 0; g < COVER_GROUPS; ++g) { ReleaseAll(extraRes[g]); for (uint k = 0; k < extraRes[g].length(); ++k) extraRes[g][k] = -1; }
        ReleaseCrew("cover " + why + " (" + built + " built; the next at " + int(Gate()) + " metal/s, "
            + Global::LolCannon::NextCannonDelaySeconds + " s from now at the earliest)");
        ProgramEnded();
    }

    // The cover begins: crew members that can build none of it (the T1 air and ground
    // crews) go back to native work instead of idling through it.
    void ReleaseUnable()
    {
        array<string>@ keys = crewOf.getKeys();
        int let = 0;
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            bool able = false;
            if (u !is null && u.circuitDef !is null)
                for (int g = 0; g < COVER_GROUPS && !able; ++g) able = ExtraDef(g) !is null && u.circuitDef.CanBuild(ExtraDef(g));
            if (able) continue;
            int64 v = -1;
            crewOf.get(keys[i], v);
            const int kind = int(v);
            crewOf.delete(keys[i]);
            if (kind >= 0 && kind <= GROUND && crewCount[kind] > 0) --crewCount[kind];
            ++let;
        }
        recruitsAir.resize(0); recruitsGround.resize(0);
        if (let > 0) GenericHelpers::LogUtil("[LolCannon] cover: " + let + " crew released that can build none of it", 1);
    }

    // The cover needs T2 constructors (All That Glitters 2026-11-07: the crew had lost
    // its starter and 3 of 5 storage crew by then; 11-07 test: two covers ended in 1 s
    // with no crew member able to build any of it). Every 10 s in EXTRAS our finished
    // constructors that can build the cover (the T2 air ones, and T2 ground ones as
    // stand-ins) are taken off their tasks, up to 1 + Storages crew able to build it.
    void ClaimCoverCrew()
    {
        if (ai.frame < nextCoverClaim) return;
        nextCoverClaim = ai.frame + 10 * SECOND;
        const int want = 1 + Wanted(STORE);
        int able = 0;
        array<string>@ keys = crewOf.getKeys();
        for (uint i = 0; i < keys.length(); ++i)
            if (CanCover(ai.GetTeamUnit(parseInt(keys[i])))) ++able;
        if (able >= want) return;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int taken = 0;
        for (uint i = 0; i < ids.length() && able < want; ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f || crewOf.exists(Key(u.id))) continue;
            const string name = u.circuitDef.GetName();
            if (!IsT2Air(name) && T2_GROUND.find(name) < 0) continue;   // constructors only, never labs or turrets
            if (u.task !is null && u.task.GetType() == int(Task::Type::PLAYER)) continue;   // a player's own unit
            if (LrpcBlock::IsCrew(u.id)) continue;
            if (!CanCover(u) || !Claim(u, STORE, "taken off its task for the cover")) continue;
            IUnitTask@ t = BuilderTask(u);
            if (t !is null) aiBuilderMgr.AssignTask(u, t);
            ++able; ++taken;
        }
        if (taken > 0) GenericHelpers::LogUtil("[LolCannon] cover: " + taken + " T2 constructor(s) taken for it, " + able + " of " + want + " able", 1);
    }

    bool CanCover(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null) return false;
        for (int g = 0; g < COVER_GROUPS; ++g) if (ExtraDef(g) !is null && u.circuitDef.CanBuild(ExtraDef(g))) return true;
        return false;
    }

    // Release every crew member but the two kinds given (and the turret crews, air
    // and T1 ground, with `turretCrews`).
    void KeepOnly(int a, int b, bool turretCrews, const string &in why)
    {
        array<string>@ keys = crewOf.getKeys();
        int let = 0;
        for (uint i = 0; i < keys.length(); ++i) {
            int64 v = -1;
            crewOf.get(keys[i], v);
            const int kind = int(v);
            if (kind == a || kind == b || (turretCrews && (kind == AIR || kind == GROUND))) continue;
            crewOf.delete(keys[i]);
            if (kind >= 0 && kind <= GROUND && crewCount[kind] > 0) --crewCount[kind];
            ++let;
        }
        if (!turretCrews) { recruitsAir.resize(0); recruitsGround.resize(0); }
        GenericHelpers::LogUtil("[LolCannon] " + let + " crew released, " + (crewCount[a] + crewCount[b] + (turretCrews ? crewCount[AIR] + crewCount[GROUND] : 0))
            + " kept: " + why, 1);
    }

    // A done site whose cannon is gone: rebuilt on the same spot, unpinned.
    bool CheckLost()
    {
        CCircuitDef@ gun = Gun();
        CCircuitDef@ nano = Nano();
        CCircuitDef@ st = Store();
        if (gun is null || nano is null || st is null) return false;
        for (uint i = 0; i < doneSites.length(); ++i) {
            if (aiBuilderMgr.FindOwnNear(doneSites[i], 96.0f, gun) !is null) continue;
            site = doneSites[i]; facing = doneFacings[i];
            siteTarget = doneTargets[i];   // the cover faces the start this cannon was sited against
            array<AIFloat3> tc, sc;
            Slots(gun, nano, st, site, facing, 1.0f, tc, sc, blockCentre, stripCentre);
            const array<AIFloat3> tp = First(tc, TurretsWanted()), sp = First(sc, StoresNeeded());
            turretPos = tp; storePos = sp;
            SetBlock(false, tp);   // a rebuild is laid out as the 4 x 6 block (known gap: a split-block site's own layout is not kept)
            gunRes = -1; turretRes.resize(0); storeRes.resize(0);
            for (uint k = 0; k < tp.length(); ++k) turretRes.insertLast(-1);
            for (uint k = 0; k < sp.length(); ++k) storeRes.insertLast(-1);
            fails = 0; siteLevel = 0; moveBack = false; failedSites.resize(0);
            stepCap = -1.0f; hold.End();
            GenericHelpers::LogUtil("[LolCannon] the cannon at (" + int(site.x) + ", " + int(site.z) + ") was lost; the crews rebuild it there", 1);
            Begin(true);
            return true;
        }
        return false;
    }

    // ---------------------------------------------------------------- casualties (owner 2026-11-15)

    // Main AiUnitDestroyed: one of ours died. While the cannon goes up, a crew member, a
    // turret, a storage or the cannon frame (finished or not) within CasualtyRadius of the
    // site is recorded. Cost: O(1) per death outside BUILD; inside, a distance test and a
    // dictionary lookup, and the window is pruned as it grows (at most a few dozen entries).
    void Destroyed(CCircuitUnit@ unit)
    {
        SiteSafety::Loss(unit);   // owner 2026-12-15: live-fight test for the lolcannon and LRPC block sites
        NoteStructureLoss(unit);  // owner 2026-12-16: bombardment evidence for the site search (HazardAt)
        const int removed = lastRemovedCrew;
        lastRemovedCrew = -1;
        if (!Enabled() || phase != BUILD || unit is null || unit.circuitDef is null || site.x < 0.0f) return;
        const AIFloat3 p = unit.GetPos(ai.frame);
        const float r = Global::LolCannon::CasualtyRadius;
        if (MapHelpers::SqDist(p, site) > r * r) return;
        int kind = -1;
        if (removed == unit.id || CrewKind(unit.id) >= 0) kind = 0;
        else if (unit.circuitDef is Nano()) kind = 1;
        else if (unit.circuitDef is Store()) kind = 2;
        else if (unit.circuitDef is Gun()) kind = 3;
        if (kind < 0) return;
        PruneLosses();
        lossFrame.insertLast(ai.frame); lossKind.insertLast(kind); lossPos.insertLast(p);
    }

    void PruneLosses()
    {
        const int from = ai.frame - Global::LolCannon::CasualtyWindowSeconds * SECOND;
        int n = 0;
        while (uint(n) < lossFrame.length() && lossFrame[n] < from) ++n;
        if (n == 0) return;
        lossFrame.removeRange(0, n); lossKind.removeRange(0, n); lossPos.removeRange(0, n);
    }

    // Once a second in BUILD: too many losses round the site in the window abandon it -
    // the area is barred for SiteBarSeconds, every order there (the unfinished frame too)
    // is aborted, and MoveBack (called by Advance at once) plans a new site with the crews.
    bool CasualtyAbandon()
    {
        if (Global::LolCannon::CasualtyLimit <= 0 || lossFrame.length() == 0) return false;
        PruneLosses();
        array<int> by(4, 0);
        for (uint i = 0; i < lossKind.length(); ++i) ++by[lossKind[i]];
        const int n = int(lossKind.length());
        const int turretLimit = AiMax(Global::LolCannon::CasualtyMinTurretLosses,
            int(ceil(float(peakTurrets) * Global::LolCannon::CasualtyTurretShare)));
        const bool many = n >= Global::LolCannon::CasualtyLimit;
        const bool turrets = peakTurrets > 0 && by[1] >= turretLimit;
        if (!many && !turrets) return false;
        CCircuitUnit@ gf = ProjectGun();
        const string frame = (gf is null) ? "n" : "y " + int(gf.GetBuildProgress() * 100.0f) + "%";
        GenericHelpers::LogUtil("[LolCannon] site (" + int(site.x) + ", " + int(site.z) + ") abandoned: " + n + " losses in "
            + Global::LolCannon::CasualtyWindowSeconds + " s (" + by[0] + " crew, " + by[1] + " turrets of " + peakTurrets + " that stood, "
            + by[2] + " storages, frame " + frame + (by[3] > 0 ? ", frame lost" : "") + "); no site within "
            + int(Global::LolCannon::SiteBarRadius) + " of it for " + Global::LolCannon::SiteBarSeconds + " s", 1);
        GenericHelpers::LogUtil("[LolCannon] REPORT abandoned at=" + (ai.frame / SECOND) + "s site=" + int(site.x) + "," + int(site.z)
            + " losses=" + n + " crew=" + by[0] + " turrets=" + by[1] + "/" + peakTurrets + " storages=" + by[2] + " frame=" + frame
            + " crews=" + crewCount[STARTER] + "+" + crewCount[AIR] + "+" + crewCount[STORE] + "+" + crewCount[GROUND]
            + " program=" + (started / SECOND) + "s", 1);
        barPos.insertLast(site);
        barUntil.insertLast(ai.frame + Global::LolCannon::SiteBarSeconds * SECOND);
        lossFrame.resize(0); lossKind.resize(0); lossPos.resize(0);
        moveBack = true;
        forceMove = true;
        casualtyMove = true;
        return true;
    }

    // ---------------------------------------------------------------- low income (owner 2026-12-06)

    int lowIncomeFrom = -1;          // first frame of the current low-income spell, -1 none

    // Rosetta 12-06, AI 8: income collapsed while its Calamity went up (starter dead, no T2 air
    // constructor left to order it) and 43 air + 5 ground crew idled at the site. Once metal income
    // stays under LowIncomeMetal AND energy income under LowIncomeEnergy for LowIncomeSeconds,
    // the program is abandoned in any phase: every order of ours is aborted, reservations are let
    // go, the clearing round (if any) ends, and the whole crew returns to the constructor pool
    // idle, where the role's own rules (TECH's rebuild-from-nothing) give them work. The gates
    // keep the next program away until income is back. O(crew + our orders), once per spell.
    // Null-safe throughout: every unit is looked up by id and may be gone; every task may be
    // null or dead already.
    bool IncomeLow()
    {
        return Global::LolCannon::LowIncomeAbandon && aiEconomyMgr.metal.income < Global::LolCannon::LowIncomeMetal
            && aiEconomyMgr.energy.income < Global::LolCannon::LowIncomeEnergy;
    }

    bool LowIncomeAbandon()
    {
        if (!Global::LolCannon::LowIncomeAbandon || phase == IDLE) { lowIncomeFrom = -1; return false; }
        const float m = aiEconomyMgr.metal.income, e = aiEconomyMgr.energy.income;
        if (!IncomeLow()) { lowIncomeFrom = -1; return false; }
        if (lowIncomeFrom < 0) { lowIncomeFrom = ai.frame; return false; }
        if (ai.frame - lowIncomeFrom < Global::LolCannon::LowIncomeSeconds * SECOND) return false;
        const int held = (ai.frame - lowIncomeFrom) / SECOND;
        lowIncomeFrom = -1;
        AbandonProgram("income fell to +" + int(m) + " metal and +" + int(e) + " energy for " + held + " s (under +"
            + int(Global::LolCannon::LowIncomeMetal) + " and +" + int(Global::LolCannon::LowIncomeEnergy) + ")");
        return true;
    }

    // owner 2026-12-06 (Rosetta AI 8; reproduced headless on Full Metal Plate: 22/22 turrets,
    // no T2 constructor ever joined, 10 air crew waited 7+ min): the turrets are ready, no
    // cannon order or frame exists, and no crew member can build the cannon (the T1 air crew
    // cannot) for NoBuilderAbandonSeconds - the program is given up and the crew released.
    // O(crew) once a second in BUILD only.
    int noBuilderFrom = -1;
    bool NoBuilderAbandon()
    {
        if (phase != BUILD || Global::LolCannon::NoBuilderAbandonSeconds <= 0 || turretsReadyFrom < 0
            || (gunTask !is null && !gunTask.IsDead()) || ProjectGun() !is null) { noBuilderFrom = -1; return false; }
        CCircuitDef@ gun = Gun();
        if (gun is null || Alive(recruitsT2) > 0) { noBuilderFrom = -1; return false; }   // a T2 constructor is on its way
        array<string>@ keys = crewOf.getKeys();
        for (uint k = 0; k < keys.length(); ++k) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[k]));
            if (u !is null && u.circuitDef !is null && u.circuitDef.CanBuild(gun)) { noBuilderFrom = -1; return false; }
        }
        if (noBuilderFrom < 0) { noBuilderFrom = ai.frame; return false; }
        const int held = (ai.frame - noBuilderFrom) / SECOND;
        if (held < Global::LolCannon::NoBuilderAbandonSeconds) return false;
        noBuilderFrom = -1;
        AbandonProgram("the turrets stood " + held + " s with no crew member able to build " + gun.GetName(), "no_builder");
        nextPlan = ai.frame + Global::LolCannon::NoBuilderRetrySeconds * SECOND;   // not straight back into the same wait
        return true;
    }

    void AbortIfLive(IUnitTask@ t)
    {
        if (t !is null && !t.IsDead()) aiBuilderMgr.AbortTask(t);
    }

    // The whole program given up where it stands (no new site, no walk home): see LowIncomeAbandon.
    void AbandonProgram(const string &in why, const string &in tag = "low_income")
    {
        const int was = phase;
        // the crew, by id, before the lists are cleared
        array<int> crewIds;
        array<string>@ keys = crewOf.getKeys();
        for (uint k = 0; k < keys.length(); ++k) crewIds.insertLast(parseInt(keys[k]));
        GenericHelpers::LogUtil("[LolCannon] program abandoned at (" + int(site.x) + ", " + int(site.z) + "), phase " + was + ": " + why
            + "; " + crewIds.length() + " crew back to the constructor pool", 1);
        GenericHelpers::LogUtil("[LolCannon] REPORT abandoned_" + tag + " at=" + (ai.frame / SECOND) + "s site=" + int(site.x) + "," + int(site.z)
            + " phase=" + was + " crews=" + crewCount[STARTER] + "+" + crewCount[AIR] + "+" + crewCount[STORE] + "+" + crewCount[GROUND], 1);
        // crew and phase first: aborting an order below can make native re-ask a builder at once
        // (AiMakeTask -> BuilderTask), which must find no program and no crew by then
        ReleaseCrew("program abandoned: " + why);
        stageWait.deleteAll(); stageMoved.deleteAll();
        phase = IDLE;
        // a clearing round: its reclaims and its protected ground
        if (was == CLEAR && LolCannonClear::Ours()) {
            LolCannonClear::End("lolcannon program abandoned: " + why);
            LolCannonClear::DropEarlyGun();
            LolCannonClear::ReleaseProtection();
        }
        // every order of ours: the cannon, its frame's repairs, turrets, storages, cover
        AbortIfLive(gunTask);
        @gunTask = null;
        gunUnitId = -1;
        for (uint k = 0; k < siteRepairs.length(); ++k) AbortIfLive(siteRepairs[k]);
        siteRepairs.resize(0);
        for (uint k = 0; k < turretTask.length(); ++k) { AbortIfLive(turretTask[k]); @turretTask[k] = null; }
        for (uint k = 0; k < storeTask.length(); ++k) { AbortIfLive(storeTask[k]); @storeTask[k] = null; }
        for (int g = 0; g < COVER_GROUPS; ++g) {
            for (uint k = 0; k < extraTask[g].length(); ++k) { AbortIfLive(extraTask[g][k]); @extraTask[g][k] = null; }
            ReleaseAll(extraRes[g]);
            for (uint k = 0; k < extraRes[g].length(); ++k) extraRes[g][k] = -1;
        }
        for (uint k = 0; k < mine.length(); ++k) AbortIfLive(mine[k]);
        mine.resize(0);
        // the ground held for the program
        if (gunRes >= 0) aiTerrainMgr.ReleaseReservation(gunRes);
        gunRes = -1;
        ReleaseAll(turretRes); ReleaseAll(storeRes);
        // the crew back to the pool: a crew member still on one of our waits is made idle below,
        // so native asks the role for its next job at once
        int idled = 0;
        for (uint i = 0; i < crewIds.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(crewIds[i]);
            if (u is null || u.circuitDef is null) continue;   // died or left us
            IUnitTask@ t = u.task;
            if (t is null || t.IsDead()) continue;
            if (t.GetType() == int(Task::Type::PLAYER) || t.GetType() == int(Task::Type::RETREAT)) continue;
            IBuilderTask@ b = cast<IBuilderTask>(t);
            if (b is null || Task::BuildType(b.GetBuildType()) != Task::BuildType::WAIT) continue;
            aiBuilderMgr.AbortTask(t);
            ++idled;
        }
        if (idled > 0) GenericHelpers::LogUtil("[LolCannon] " + idled + " released crew taken off their waits", 2);
        if (was == BUILD && !rebuild) failedSites.insertLast(site);   // the next program starts elsewhere
        rebuild = false;
        moveBack = false; forceMove = false; casualtyMove = false;
        ProgramEnded();
    }

    void Advance()
    {
        // owner 2026-12-06: income collapsed - the whole program is given up and its crew released
        if (LowIncomeAbandon()) return;
        if (NoBuilderAbandon()) return;
        // owner 2026-11-11: a cannon killed while its strip or cover still went up is rebuilt at once
        if ((phase == STORES || phase == EXTRAS) && LostBeforeIdle()) return;
        if (phase == CLEAR) { AdvanceClear(); return; }
        if (phase == BUILD) AskRestore();
        if (phase == BUILD || phase == STORES) {
            CountSite();
            RetryTurrets();
            turretsOpen = OpenTurrets() > 0;
            HoldBlock();
            ReplaceStores();
        }
        if (phase == STORES) {
            if (coverPlaced) ReplaceExtras();   // blocked cover slots re-picked while the strip finishes
            FinishStores();
            return;
        }
        if (phase == EXTRAS) {
            ClaimCoverCrew();
            ReplaceExtras();
            FinishExtras();
            return;
        }
        if (phase == IDLE) {
            // owner 2026-12-06: a lost cannon is not rebuilt while income is low (the rebuild would
            // only be abandoned again LowIncomeSeconds later)
            if (!IncomeLow() && CheckLost()) return;
            if (!MoreCannons() || ai.frame < nextPlan || IncomeLow()) return;
            // a further cannon only while every earlier one stands (a lost one is rebuilt first, above)
            for (uint i = 0; i < doneSites.length(); ++i)
                if (aiBuilderMgr.FindOwnNear(doneSites[i], 96.0f, Gun()) is null) return;
            // owner 2026-12-14: TECH's further LRPC block goes up between these two cannons
            string holdWhy;
            if (LrpcBlock::HoldsLolCannon(built + 1, holdWhy)) {
                if (ai.frame >= nextGateLog) {
                    nextGateLog = ai.frame + 60 * SECOND;
                    GenericHelpers::LogUtil("[LolCannon] cannon " + (built + 1) + " held for the LRPC block: " + holdWhy, 1);
                }
                return;
            }
            string why;
            if (!Gates(why)) {
                if (ai.frame >= nextGateLog && Economy::GetMinMetalIncomeLast10s() >= Gate() * 0.5f) {
                    nextGateLog = ai.frame + 60 * SECOND;
                    GenericHelpers::LogUtil("[LolCannon] waiting for the gates: " + why, 1);
                }
                return;
            }
            nextPlan = ai.frame + 30 * SECOND;
            if (Gun() is null || Store() is null) return;
            if (!Plan()) {
                if (LolCannonClear::Ours()) { BeginClear("gates open: " + why); return; }
                ++fails;   // BackOffAfter of these move the next search's rings further out
                // nothing even at the last level: start over from the first rings (the
                // ground and the layouts change as the game goes); failed sites stay avoided
                if (fails >= Global::LolCannon::BackOffAfter * (Global::LolCannon::SiteBackLevels + 1)) {
                    fails = 0;
                    if (stepCap >= 0.0f) GenericHelpers::LogUtil("[LolCannon] the step-back cap " + int(stepCap) + " from home is lifted", 1);
                    stepCap = -1.0f;
                    GenericHelpers::LogUtil("[LolCannon] no site even " + int(BackFor(Global::LolCannon::SiteBackLevels)) + " further back; the search starts over from the first rings", 1);
                }
                return;
            }
            GenericHelpers::LogUtil("[LolCannon] gates open: " + why, 1);
            Begin(false);
            return;
        }
        if (phase == BUILD && !moveBack) {
            peakTurrets = AiMax(peakTurrets, nanosNear);
            if (CasualtyAbandon()) {
                MoveBack();
                if (phase != BUILD) return;
            }
        }
        if (phase == BUILD && !moveBack) HoldTick();
        if (phase == BUILD && !moveBack && Global::LolCannon::SitePorcCheckSeconds > 0 && ai.frame >= nextPorcCheck) {
            nextPorcCheck = ai.frame + Global::LolCannon::SitePorcCheckSeconds * SECOND;
            // owner 2026-11-15: the whole layout, every second; a frame under CannonKeepProgress is given up too
            CCircuitUnit@ gf = ProjectGun();
            const float progress = (gf is null) ? 0.0f : gf.GetBuildProgress();
            if (gf is null || progress < Global::LolCannon::CannonKeepProgress) {
                const int over = LayoutPorc();
                if (over >= 0) {
                    GenericHelpers::LogUtil("[LolCannon] site (" + int(site.x) + ", " + int(site.z) + ") is under enemy porc: "
                        + aiBattle.DescribeEnemy(over) + " reaches its layout (height-aware range); "
                        + (gf is null ? "" : "the cannon frame at " + int(progress * 100.0f) + "% is abandoned; ") + "moving the site now", 1);
                    moveBack = true;
                    forceMove = gf !is null;
                }
            }
        }
        if (moveBack && phase == BUILD) {
            MoveBack();
            if (phase != BUILD) return;
        }
        OrderCrews();
        TakeBackStarter();
        if (frameFrame < 0 && ProjectGun() !is null) {
            frameFrame = ai.frame;
            GenericHelpers::LogUtil("[LolCannon] REPORT framed at=" + (ai.frame / SECOND) + "s ordered=" + (orderFrame < 0 ? -1 : orderFrame / SECOND) + "s", 1);
        }
        if (StandingGun() !is null) {
            Finish();
            return;
        }
        if (ai.frame >= nextLog) {
            nextLog = ai.frame + 60 * SECOND;
            const int turrets = CountStanding(Nano(), turretPos, 24.0f), stores = CountStanding(Store(), storePos, 32.0f);
            CCircuitUnit@ gf = ProjectGun();
            GenericHelpers::LogUtil("[LolCannon] building: crews " + crewCount[STARTER] + "+" + crewCount[AIR] + "+" + crewCount[STORE] + "+" + crewCount[GROUND]
                + " (" + recruitsT2.length() + "+" + recruitsAir.length() + "+" + recruitsGround.length() + " ordered), turrets " + turrets + " of " + turretPos.length()
                + ", storages " + stores + " of " + storePos.length() + ", cannon " + (gf is null ? "not started" : int(gf.GetBuildProgress() * 100.0f) + "%"), 1);
        }
    }

    // Economy AiUpdateEconomy: once a second
    void Tick()
    {
        if (!Enabled() || ai.frame < nextTick) return;
        nextTick = ai.frame + SECOND;
        Lock();
        for (uint i = 0; i < pendingAbort.length(); ++i)
            if (pendingAbort[i] !is null && !pendingAbort[i].IsDead() && !Mine(pendingAbort[i])) aiBuilderMgr.AbortTask(pendingAbort[i]);
        pendingAbort.resize(0);
        for (int i = int(mine.length()) - 1; i >= 0; --i)
            if (mine[i] is null || mine[i].IsDead()) mine.removeAt(i);
        if (RoleMay()) { Advance(); StageTick(); TopUp(); }
        EvacTick();
        if (watchIds.length() > 0) WatchFirstTargets();
        ScoutAreas();
        LolCannonScouts::Tick();
        LolCannonClear::IdleTick();   // owner 2026-12-18: a round's helpers back on a task
        if (ai.frame >= nextFireCheck) {
            nextFireCheck = ai.frame + 60 * SECOND;
            KeepFireState();
        }
    }

    // ---------------------------------------------------------------- scouting the strikes

    int nextScout = -1;             // -1: no package yet
    bool struck = false;            // a cannon of ours has fired: its first strike was scouted
    int lastScoutFrame = -1;
    AIFloat3 lastScoutAt(-1, 0, -1);

    void SendScouts(const AIFloat3 &in at, const string &in why)
    {
        lastScoutFrame = ai.frame;
        lastScoutAt = at;
        nextScout = ai.frame + Global::LolCannon::ReScoutSeconds * SECOND;
        LolCannonRecon::Send(Global::LolCannon::ReconT1Scouts, Global::LolCannon::ReconRadarScouts, at,
            Global::LolCannon::ReconSpread, why);
    }

    // One line per cannon: its ranked areas, the one under fire marked.
    void LogAreas(CCircuitUnit@ g, CSuperTask@ st, const string &in why)
    {
        string areas = "";
        const int n = st.GetTierAreaCount(), under = st.GetTierAreaIndex();
        for (int i = 0; i < n; ++i) {
            const AIFloat3 p = st.GetTierAreaPos(i);
            areas += (i > 0 ? "; " : "") + (i == under ? "*" : "") + "#" + (i + 1) + " tier " + st.GetTierAreaTier(i) + " "
                + int(st.GetTierAreaMetal(i)) + "m (" + int(p.x) + "," + int(p.z) + ") target " + st.GetTierAreaTargetId(i);
        }
        GenericHelpers::LogUtil("[LolCannon] AREAS unit=" + g.id + " " + g.circuitDef.GetName() + " (" + why + "): "
            + (n == 0 ? "no roster target in range" : areas), 1);
    }

    // main.as AiSuperWeaponFired: the first strike of any cannon of ours sends the scouts there.
    void Fired(CCircuitUnit@ u, const AIFloat3 &in aim)
    {
        if (!Enabled() || u is null || u.circuitDef is null || !IsCannon(u.circuitDef.GetName())) return;
        if (aim.x < 0.0f || aim.z < 0.0f || struck) return;
        struck = true;
        CSuperTask@ st = (u.task is null) ? null : cast<CSuperTask>(u.task);
        if (st !is null) LogAreas(u, st, "first strike");
        SendScouts(aim, "first strike");
    }

    // After the first strike: the scouts to the current highest-rated area of the
    // first standing cannon that has one, every ReScoutSeconds, or sooner when
    // that area moved. A cannon that has stood BlindScoutSeconds knowing no
    // roster target in range (b4: twelve cannons never fired, so no scouts flew)
    // has the enemy spawn it was sited against scouted instead, before any
    // strike and whenever a re-scout is due and no cannon knows a target.
    // O(done sites) a second.
    int blindSince = -1;
    dictionary blastScouted;          // cannon id -> the last blast serial scouted
    void ScoutAreas()
    {
        if (Global::LolCannon::ReScoutSeconds <= 0) return;
        const bool due = nextScout >= 0 && ai.frame >= nextScout;
        if (nextScout >= 0 && !due && ai.frame - lastScoutFrame < Global::LolCannon::ReScoutMinSeconds * SECOND) return;
        CCircuitDef@ gun = Gun();
        if (gun is null) return;
        // likely killed (owner 2026-11-12): a new death blast read from the ground at
        // a roster target out of sight; the scouts confirm it (seen again: back on its
        // tier) or clear its image from the roster
        for (uint i = 0; i < doneSites.length(); ++i) {
            CCircuitUnit@ g = aiBuilderMgr.FindOwnNear(doneSites[i], 96.0f, gun);
            CSuperTask@ st = (g is null || g.task is null) ? null : cast<CSuperTask>(g.task);
            if (st is null) continue;
            const int serial = st.GetTierBlastSerial();
            int64 seen = 0;
            if (!blastScouted.get(Key(g.id), seen)) seen = 0;
            if (serial <= int(seen)) continue;
            blastScouted.set(Key(g.id), int64(serial));
            const AIFloat3 at = st.GetTierBlastPos();
            if (at.x < 0.0f) continue;
            LogAreas(g, st, "likely kill: " + st.GetTierLikelyKilledCount() + " roster target(s) marked");
            SendScouts(at, "a likely-killed target's death blast");
            return;
        }
        int blind = -1;
        for (uint i = 0; i < doneSites.length(); ++i) {
            CCircuitUnit@ g = aiBuilderMgr.FindOwnNear(doneSites[i], 96.0f, gun);
            CSuperTask@ st = (g is null || g.task is null) ? null : cast<CSuperTask>(g.task);
            if (st is null) continue;
            if (st.GetTierAreaCount() <= 0) {
                if (blind < 0) blind = int(i);
                continue;
            }
            blindSince = -1;
            if (nextScout < 0) return;   // the first strike sends the first package
            const AIFloat3 top = st.GetTierAreaPos(0);
            const float spread = Global::LolCannon::ReconSpread;
            const bool moved = MapHelpers::SqDist(top, lastScoutAt) > spread * spread;
            if (!due && !moved) return;
            LogAreas(g, st, due ? "re-scout" : "top area moved");
            SendScouts(top, due ? "highest-rated area" : "highest-rated area moved");
            return;
        }
        if (blind < 0 || doneTargets[blind].x < 0.0f) { blindSince = -1; return; }
        if (blindSince < 0) blindSince = ai.frame;
        if (nextScout < 0 ? ai.frame - blindSince >= Global::LolCannon::BlindScoutSeconds * SECOND : due) {
            GenericHelpers::LogUtil("[LolCannon] AREAS: no cannon of ours knows a roster target in range ("
                + (ai.frame - blindSince) / SECOND + " s); scouting the enemy spawn it was sited against", 1);
            SendScouts(doneTargets[blind], "no roster target in range");
        }
    }

    // Every standing lolcannon of ours at its fire state, once a minute (a task or a
    // player may have changed it). O(done sites).
    void KeepFireState()
    {
        CCircuitDef@ gun = Gun();
        if (gun is null) return;
        for (uint i = 0; i < doneSites.length(); ++i) {
            CCircuitUnit@ g = aiBuilderMgr.FindOwnNear(doneSites[i], 96.0f, gun);
            if (g !is null && g.GetBuildProgress() >= 1.0f) g.SetFireState(Global::LolCannon::FireState);
        }
    }
}
