// TECH heavy LRPC block (owner, 2026-11-02).
#include "../../global.as"
#include "../../task.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/math/lolcannon_math.as"
#include "site_safety.as"
#include "lolcannon_clear.as"

/******************************************************************************

HEAVY LRPC BLOCK

Owner, 2026-11-02: a TECH that won its roll (experimental_balanced main.as,
60%) builds, once it makes MetalIncomeGate (500) metal/s, a tight cluster of
Guns (6) long range plasma cannons (Basilica armbrtha, Basilisk corint,
Olympus leglrpc) within reach of the enemy heavy defences in front, between
RangeFar (80%) and RangeNear (50%) of the cannon's range away. Modelled on
the lolcannon program (lolcannon.as), TECH only:

  anchor  the frontmost enemy heavy defence: the one nearest our base of the
          enemy structures armed against the ground, not super weapons, of
          HeavyMinMetal (1200) metal or more (Pulsar, Bulwark, Bastion,
          Rattlesnake, ...), in sight (aiBattle ground contacts) or a ghost
          (out of sight, its spot not seen empty since). With none known
          FallbackSeconds (300) after the gate opened, the nearest known enemy
          armed structure, else the nearest enemy start. While none is known
          the allied AIR scouts the nearest enemy start every ScoutSeconds.
  site    rings round the anchor that keep the whole GunCols x GunRows (3x2)
          grid between the two fractions of the range, the candidate nearest
          our base first, facing the anchor; the ground must score
          SiteMinScore (flat x buildable) over the grid and the turret block
          beside it, every cannon footprint must reserve and MinTurrets of
          the turret slots. TECH keeps the reservations and pins its orders.
  crew    CrewShare (75%) of our T1 and T2 constructors, ground and air (not
          commanders, not a lolcannon crew, not a player's unit), quickest to the
          site first (distance / speed), taken off every other task (Builder AiMakeTask asks here
          right after the lolcannon). T2 constructors order the cannons and
          the cover; T1 build the turrets and help every frame.
  order   Turrets (6) construction turrets first; the cannons once
          TurretsBeforeGuns (4) stand or TurretWaitSeconds (120) passed,
          GunsAtOnce (3) orders in flight, the crew helping.
  cover   once the cannons stand, the same crew builds Shields (2) of the
          side's shield just ahead of the block, HeavyPorc (2) heavy porc
          PorcAhead further towards the anchor, PorcSpread apart, and Flak (1)
          T2 flak behind (as the lolcannon's cover), and (owner 2026-12-08)
          Jammers (1) of the side's T2 jammer (armveil Veil, corshroud Shroud,
          legajam Erebus) just behind the block beside the flak, its 700-760
          elmo jamming radius over every cannon; then the crew is
          released. One block a game; GiveUpSeconds (1800) without it done
          releases the crew and tries a new site after RetrySeconds.

Owner 2026-12-06: with the lolcannons on and AfterGantries (1) > 0, every TECH
builds the block (no roll) once its first gantry stands and MetalIncomeGate (500)
holds, before the lolcannon program's 600 gate; heavy-defence anchor as above.
AfterLolCannons is now 0 (was 2: the block almost never came).

Owner 2026-12-14: a further block between the first and the second lolcannon
(BeforeLolCannon 2). Once lolcannon 1's program (cannon, storages, cover) has
ended, TECH builds another block with the same gate, anchor, layout and crew,
SiteAvoidRadius (500) from every block that stands; a block still going up
finishes first. LolCannon Advance holds cannon 2's planning (HoldsLolCannon)
until that block stands, gives up once, or BeforeLolCannonHoldSeconds (2400)
pass. A give-up with a block already standing ends the program (no retry).

Owner 2026-12-17: a second block once the first stands, while at least one of our
gantries stands (SecondWhileGantry; checked before it begins). Same gate, anchor
rules, layout, safety and crew, but its site keeps at least max(SecondMinElmos
2000, half the map's wide side) from the first block, else at least the smaller
of the two (the wide side: the map dimension each team's starts spread across
most, by variance round that team's own mean, so the gap between teams does not
count). One anchor rarely allows a site that
far (the band round it is 0.5-0.8 of the cannon's range), so PlanDistant tries
the usual anchors in their usual order, enemy heavy defences nearest home first,
then other armed structures and enemy starts, at most SecondAnchors (8), skipping
any whose band cannot reach the distance. When lolcannon 1's program ends before
the second block begins, that block is also the one lolcannon 2 waits for; a
block after the second (the 12-14 rule) keeps the same distance from the first.
Cost: the gantry count every 30 s while block 2 waits; PlanDistant at most every
30 s while no site is found: one pass over ground contacts and ghosts kept to the
2 x SecondAnchors nearest home, then up to 2 x SecondAnchors PlanBack searches.

Owner 2026-12-07 (Tartar Steppe, TECH team 8, 33-34 min): 54 air constructors
idled while slow T2 bots walked to the block and a T2 air constructor (coraca)
stood by. Three causes, three changes:
  - one coraca ordered cannons 1, 2 and 3 in 0.1 s: native re-asks a builder
    every few seconds and keeps its task when the answer is the same build type,
    so each re-ask placed a new cannon order nobody took. A crew member on one
    of the block's live orders now keeps it (HoldsOurOrder).
  - the cannons went to whichever T2 constructor asked first, usually a bot
    minutes away. DispatchGuns (once a second) now gives each free cannon slot to
    the crew T2 constructor that can reach it safely in the least time
    (distance / speed): a T2 air constructor beats the bots. The crew is
    claimed by travel time too, so air constructors join first.
  - Help handed an in-flight cannon order to a constructor the site was unsafe
    for (enemy AA for air), which the order then dropped; Help now checks Safe.
  T1 air constructors cannot build the cannon and repair its frame as soon as
  one stands (Help, unchanged).
Owner 2026-12-07, later (same game: 2 of 6 cannons stood, then 25 min with no
order and the crew waiting): the standing cannons' slots kept the cannon group
from ever counting as done, and the other four were out of misses (orphaned
orders died within seconds). The cannon spots now time out and move:
  - SlotTimeouts: an order with no frame on its spot after SlotTimeoutSeconds
    (90) is dropped, and a spot no safe crew builder could take for that long
    counts too: each a miss.
  - Resite: after SlotMisses (2) misses the cannon moves to the nearest free spot
    round the block, closest first in rings of ResiteStep out to ResiteRadius
    (560, inside CountRadius), still RangeNear..RangeFar from the anchor, away
    from the spots given up; at most MaxResites (3) moves per cannon.
  - GroupDone counts a slot whose cannon stands as done, so the cover follows
    once every cannon stands or every missing one is out of spots.

Owner 2026-11-11 (off since 2026-12-06): with the lolcannons on (LolCannon::Enabled) and
AfterLolCannons > 0, every TECH builds the block, with no roll and no
metal gate, once its second lolcannon stands; the anchor is an enemy start
neither lolcannon was sited against (the nearest our base first, the next
after each failed search or give-up), so the block stands 50-80% of the LRPC's
range from a third spawn. A map with no such start falls back to the heavy
defence anchor above.

Cost: Tick once a second, nothing while off or done. The anchor scan walks
aiBattle's ground contacts and ghosts once every 10 s while waiting for a
site. The site search runs at most every 30 s until one is found: rings x
SiteAngles candidates, SiteProbes ground scores and reservation tries. The
crew scan walks our units every CrewOrderSeconds while the program runs.

******************************************************************************/
namespace LrpcBlock {

    const int IDLE = 0, BUILD = 1, COVER = 2, DONE = 3, CLEAR = 4;
    const array<string> SHIELDS = { "armgate", "corgate", "legdeflector" };
    const array<string> HEAVY_PORC = { "armanni", "cordoom", "legbastion" };
    const array<string> T2_FLAK = { "armflak", "corflak", "legflak" };
    // owner 2026-12-08: a T2 jammer beside the cannons (Veil, Shroud, Erebus)
    const array<string> T2_JAMMERS = { "armveil", "corshroud", "legajam" };
    const array<string> T1_CONS = { "armck", "corck", "legck", "armcv", "corcv", "legcv", "armch", "corch", "legch",
        "armca", "corca", "legca", "armbeaver", "cormuskrat", "legotter" };
    const array<string> T2_CONS = { "armack", "corack", "legack", "armacv", "coracv", "legacv", "armaca", "coraca", "legaca" };

    int phase = IDLE;
    int started = -1;
    int gateOpenAt = -1;
    int nextTick = 0, nextPlan = 0, nextCrew = 0, nextLog = 0, nextGateLog = 0, nextScout = 0, nextAnchor = 0;
    dictionary crew;                 // unit id -> true
    int crewCount = 0;

    AIFloat3 anchor(-1.0f, 0.0f, -1.0f);
    string anchorWhat = "";
    AIFloat3 site(-1.0f, 0.0f, -1.0f);
    int facing = 0;
    AIFloat3 blockCentre(-1.0f, 0.0f, -1.0f);
    array<AIFloat3> failedSites;
    // owner 2026-12-15: step back, never forward; crews held home until a moved or fought-over site is safe
    float stepCap = -1.0f;           // no site further from home than this (-1 none); reset per block
    int stepCapFrame = -1;           // frame stepCap was last set (lifted StepCapResetSeconds later)
    int backLevel = 0;               // rings SiteBackStep further from the anchor per level
    int siteMoves = 0;               // moves of this block's site (MaxSiteMoves)
    int clearRounds = 0;             // clearing rounds for this block (ClearMaxRounds)
    SiteSafety::Hold hold;
    dictionary holdMoved;            // crew id -> frame of its last move home

    // slot groups: 0 cannons, 1 turrets, 2 shields, 3 heavy porc, 4 flak, 5 jammer
    const int GUN = 0, NANO = 1, SHIELD = 2, PORC = 3, FLAK = 4, JAM = 5, GROUPS = 6;
    array<array<AIFloat3>> pos(GROUPS);
    array<array<int>> res(GROUPS);
    array<array<IUnitTask@>> tasks(GROUPS);
    array<array<int>> miss(GROUPS);
    // owner 2026-12-07: when each slot's order went out, since when no safe builder could take it, re-sites
    array<array<int>> orderedAt(GROUPS);
    array<array<int>> heldSince(GROUPS);
    array<array<int>> resites(GROUPS);
    array<AIFloat3> deadSpots;       // cannon spots given up this block (a re-site keeps away from them)
    int coverStarted = -1;

    // Owner 2026-11-11: with the lolcannons on, the block follows the AfterLolCannons-th
    // lolcannon (every TECH, no roll) and is anchored on a third enemy start.
    bool FollowsLolCannons() { return Global::LolCannon::Enabled && Global::LrpcBlock::AfterLolCannons > 0; }
    // Owner 2026-12-06: with the lolcannons on, every TECH builds the block after its AfterGantries-th
    // gantry, at MetalIncomeGate - before the lolcannon program's own gate
    bool FollowsGantry() { return Global::LolCannon::Enabled && Global::LrpcBlock::AfterGantries > 0 && !FollowsLolCannons(); }
    bool BaseOn() { return (Global::LrpcBlock::Enabled || FollowsLolCannons() || FollowsGantry()) && Global::AISettings::Role == AiRole::TECH; }
    // Owner 2026-12-14: a further block between lolcannon BeforeLolCannon-1 and lolcannon BeforeLolCannon
    bool ExtraOn() { return Global::LolCannon::Enabled && Global::LrpcBlock::BeforeLolCannon >= 2 && Global::AISettings::Role == AiRole::TECH; }
    bool On() { return BaseOn() || ExtraOn(); }

    // the further block (owner 2026-12-14)
    int blocksDone = 0;
    array<AIFloat3> doneSites;       // every block that stood (the next keeps SiteAvoidRadius away)
    int extraFrom = -1;              // the frame lolcannon BeforeLolCannon-1's program was seen ended, -1 not yet
    bool extraRunning = false;       // the program now running is the further block
    bool extraDone = false, extraGaveUp = false, extraExpired = false;
    bool ExtraPending() { return extraFrom >= 0 && !extraDone && !extraGaveUp; }

    // the second block while a gantry stands (owner 2026-12-17)
    bool SecondOn() { return Global::LrpcBlock::SecondWhileGantry && BaseOn(); }
    bool secondBegun = false;        // block 2 was started by the gantry rule
    int gantriesAlive = 0, nextGantryCheck = 0, nextSecondLog = 0;
    // every block after the first keeps minSep from sepFrom (the first block's site); 0 none
    float minSep = 0.0f;
    AIFloat3 sepFrom(-1.0f, 0.0f, -1.0f);
    string sepNote = "";
    bool quiet = false;              // PlanDistant: Plan logs no failure of its own
    bool Distant() { return blocksDone >= 1 && doneSites.length() > 0 && Global::LrpcBlock::SecondMinElmos > 0.0f; }

    // Our finished gantries, counted at most every 30 s (O(our units)).
    int Gantries()
    {
        if (ai.frame >= nextGantryCheck) {
            nextGantryCheck = ai.frame + 30 * SECOND;
            gantriesAlive = OwnGantries();
        }
        return gantriesAlive;
    }

    // Once a second while the first block stands and nothing else runs: block 2 begins once a gantry stands.
    bool SecondDue()
    {
        if (!SecondOn() || blocksDone != 1 || secondBegun) return false;
        const int g = Gantries();
        if (g < 1) {
            if (ai.frame >= nextSecondLog) {
                nextSecondLog = ai.frame + 120 * SECOND;
                GenericHelpers::LogUtil("[LrpcBlock] block 2 waits: no gantry of ours stands", 1);
            }
            return false;
        }
        secondBegun = true;
        GenericHelpers::LogUtil("[LrpcBlock] block 1 stands and " + g + " gantr" + (g == 1 ? "y stands" : "ies stand") + " at="
            + (ai.frame / SECOND) + "s: block 2 goes up, distant from block 1", 1);
        return true;
    }

    // Once a second (and from the lolcannon's hold): lolcannon BeforeLolCannon-1's program has ended.
    void CheckExtra()
    {
        if (extraFrom >= 0 || !ExtraOn() || !LolCannon::ProgramOverAfter(Global::LrpcBlock::BeforeLolCannon - 1)) return;
        extraFrom = ai.frame;
        GenericHelpers::LogUtil("[LrpcBlock] lolcannon " + (Global::LrpcBlock::BeforeLolCannon - 1) + "'s program ended at=" + (ai.frame / SECOND)
            + "s: a further block goes up before lolcannon " + Global::LrpcBlock::BeforeLolCannon + " (block phase "
            + (phase == IDLE ? "idle" : (phase == DONE ? "done" : "busy: it finishes first")) + ", " + blocksDone + " stand)", 1);
        if (phase == IDLE) nextPlan = AiMin(nextPlan, ai.frame);
    }

    // Public (owner 2026-12-14, LolCannon Advance before it plans cannon n): hold it while the further
    // block is wanted and neither stands nor gave up, for at most BeforeLolCannonHoldSeconds.
    bool HoldsLolCannon(int n, string &out why)
    {
        if (!ExtraOn() || n != Global::LrpcBlock::BeforeLolCannon) return false;
        CheckExtra();
        if (!ExtraPending()) return false;
        const int held = (ai.frame - extraFrom) / SECOND;
        if (held >= Global::LrpcBlock::BeforeLolCannonHoldSeconds) {
            if (!extraExpired) {
                extraExpired = true;
                GenericHelpers::LogUtil("[LrpcBlock] REPORT lolcannon " + n + " no longer held after " + held + " s (block "
                    + (extraRunning ? (phase == COVER ? "in cover: " : "building: ") + Tally() : "not started") + ")", 1);
            }
            return false;
        }
        why = (extraRunning ? (phase == COVER ? "cover " : "building ") + Tally()
            : ((phase == BUILD || phase == COVER) ? "block " + (blocksDone + 1) + " still going up first (" + Tally() + ")" : "waiting for its gate/site"))
            + ", " + held + "/"
            + Global::LrpcBlock::BeforeLolCannonHoldSeconds + " s";
        return true;
    }

    // The program begins (phase BUILD): the further block once lolcannon BeforeLolCannon-1's program ended.
    void Began()
    {
        if (ExtraPending() && !extraRunning) extraRunning = true;
    }

    // The further block after one already stood: the slots and site start over.
    void NewBlock(const string &in why)
    {
        ClearSlots();
        site = AIFloat3(-1.0f, 0.0f, -1.0f);
        anchor = AIFloat3(-1.0f, 0.0f, -1.0f);
        anchorWhat = "";
        started = -1; coverStarted = -1;
        nextPlan = ai.frame; nextAnchor = 0; nextCrew = 0; nextLog = 0;
        ResetStepBack();
        minSep = 0.0f; sepNote = "";
        phase = IDLE;
        GenericHelpers::LogUtil("[LrpcBlock] block " + (blocksDone + 1) + " (" + why + "): a new site, " + int(Global::LrpcBlock::SiteAvoidRadius)
            + "+ from the " + blocksDone + " that stand" + (Distant() ? ", distant from block 1" : ""), 1);
    }

    // Our finished gantries (land and water). O(our units); called at most every 30 s while waiting.
    int OwnGantries()
    {
        const array<string> names = UnitHelpers::GetAllGantries();
        int n = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f) continue;
            if (names.find(u.circuitDef.GetName()) >= 0) ++n;
        }
        return n;
    }
    int startTries = 0;              // failed site searches against the untargeted starts (rotates through them)

    // The enemy starts no lolcannon of ours was sited against, nearest our base first.
    array<AIFloat3> FreeStarts()
    {
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        const AIFloat3 home = Home();
        array<AIFloat3> found; array<float> d;
        for (uint i = 0; i < starts.length(); ++i) {
            if (LolCannon::TargetedStart(starts[i])) continue;
            const float sq = MapHelpers::SqDist(starts[i], home);
            uint at = found.length();
            while (at > 0 && d[at - 1] > sq) --at;
            found.insertAt(at, starts[i]); d.insertAt(at, sq);
        }
        return found;
    }

    // The anchor in lolcannon mode: an enemy start neither lolcannon was sited against;
    // the nearest first, the next one after each failed site search. With none (a map
    // with two enemy starts), the frontmost heavy defence as before.
    bool ThirdStartAnchor()
    {
        const array<AIFloat3> free = FreeStarts();
        if (free.length() == 0) return FindAnchor();
        const uint i = uint(startTries) % free.length();
        anchor = free[i];
        anchorWhat = "enemy start " + (i + 1) + " of " + free.length() + " no lolcannon is sited against";
        return true;
    }
    string Key(int id) { return "" + id; }
    string Side() { return Global::AISettings::Side; }
    int SideIndex() { const string s = Side(); return (s == "legion") ? 2 : (s == "cortex" ? 1 : 0); }

    // Public: a block crew member (other programs leave these alone).
    bool IsCrew(int id) { return (phase == BUILD || phase == COVER || phase == CLEAR) && crew.exists(Key(id)); }

    CCircuitDef@ Def(int g)
    {
        if (g == GUN) return ai.GetCircuitDef(UnitHelpers::GetLRPCNameForSide(Side()));
        if (g == NANO) return ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Side()));
        if (g == SHIELD) return ai.GetCircuitDef(SHIELDS[SideIndex()]);
        if (g == PORC) return ai.GetCircuitDef(HEAVY_PORC[SideIndex()]);
        if (g == JAM) return ai.GetCircuitDef(T2_JAMMERS[SideIndex()]);
        return ai.GetCircuitDef(T2_FLAK[SideIndex()]);
    }
    string What(int g)
    {
        return g == GUN ? "LRPC" : (g == NANO ? "turret" : (g == SHIELD ? "shield" : (g == PORC ? "heavy porc" : (g == JAM ? "T2 jammer" : "T2 flak"))));
    }
    Task::BuildType TypeOf(int g)
    {
        if (g == GUN) return Task::BuildType::BIG_GUN;
        if (g == NANO) return Task::BuildType::NANO;
        if (g == PORC) return Task::BuildType::BUNKER;
        // the jammer as DEFENCE too: a RADAR task was left at once by its builder (lolcannon, headless 11-18)
        return Task::BuildType::DEFENCE;
    }
    float Range()
    {
        CCircuitDef@ gun = Def(GUN);
        return (gun is null) ? 0.0f : gun.GetMaxRange();
    }

    AIFloat3 Home()
    {
        return Layout::HasComplex() ? Layout::BaseCentre() : Global::Map::StartPos;
    }

    AIFloat3 At(const AIFloat3 &in c, const AIFloat3 &in side, float across, const AIFloat3 &in fwd, float along)
    {
        return AIFloat3(c.x + side.x * across + fwd.x * along, 0.0f, c.z + side.z * across + fwd.z * along);
    }

    void ReleaseAll(array<int>@ ids)
    {
        for (uint i = 0; i < ids.length(); ++i) if (ids[i] >= 0) { aiTerrainMgr.ReleaseReservation(ids[i]); ids[i] = -1; }
    }

    void ClearSlots()
    {
        for (int g = 0; g < GROUPS; ++g) {
            ReleaseAll(res[g]);
            pos[g].resize(0); res[g].resize(0); tasks[g].resize(0); miss[g].resize(0);
            orderedAt[g].resize(0); heldSince[g].resize(0); resites[g].resize(0);
        }
    }

    void FillTasks(int g)
    {
        tasks[g].resize(0); miss[g].resize(0); orderedAt[g].resize(0); heldSince[g].resize(0); resites[g].resize(0);
        for (uint k = 0; k < pos[g].length(); ++k) {
            tasks[g].insertLast(null); miss[g].insertLast(0);
            orderedAt[g].insertLast(-1); heldSince[g].insertLast(-1); resites[g].insertLast(0);
        }
        if (g == GUN) deadSpots.resize(0);
    }

    // ---------------------------------------------------------------- the anchor

    bool IsHeavy(CCircuitDef@ d)
    {
        return d !is null && !d.IsMobile() && d.HasSurfToLand() && !d.IsRoleAny(Unit::Role::SUPER.mask)
            && d.costM >= Global::LrpcBlock::HeavyMinMetal;
    }
    bool IsArmedStatic(CCircuitDef@ d)
    {
        return d !is null && !d.IsMobile() && d.HasSurfToLand() && !d.IsRoleAny(Unit::Role::SUPER.mask);
    }

    // ai.GetCircuitDef(Id) indexes without a bounds check
    CCircuitDef@ DefOf(int id) { return (id >= 1 && id <= ai.GetDefCount()) ? ai.GetCircuitDef(id) : null; }

    // The enemy structure nearest home that passes `heavy` (else any armed one),
    // in sight or a ghost. O(ground contacts + ghosts), every 10 s while waiting.
    bool NearestEnemy(bool heavy, AIFloat3 &out at, string &out what)
    {
        const AIFloat3 home = Home();
        float best = -1.0f;
        const int nc = aiBattle.GetGroundContactCount();
        for (int i = 0; i < nc; ++i) {
            CCircuitDef@ d = DefOf(aiBattle.GetGroundContactDefId(i));
            if (heavy ? !IsHeavy(d) : !IsArmedStatic(d)) continue;
            const AIFloat3 p = aiBattle.GetGroundContactPos(i);
            const float sq = MapHelpers::SqDist(p, home);
            if (best >= 0.0f && sq >= best) continue;
            best = sq; at = p; what = d.GetName() + " in sight";
        }
        const int ng = aiBattle.GetGhostCount();
        for (int i = 0; i < ng; ++i) {
            CCircuitDef@ d = DefOf(aiBattle.GetGhostDefId(i));
            if (heavy ? !IsHeavy(d) : !IsArmedStatic(d)) continue;
            const AIFloat3 p = aiBattle.GetGhostPos(i);
            if (p.x < 0.0f) continue;
            const float sq = MapHelpers::SqDist(p, home);
            if (best >= 0.0f && sq >= best) continue;
            best = sq; at = p; what = d.GetName() + " last seen";
        }
        return best >= 0.0f;
    }

    bool FindAnchor()
    {
        AIFloat3 at;
        string what;
        if (NearestEnemy(true, at, what)) { anchor = at; anchorWhat = "heavy defence " + what; return true; }
        const bool fallback = gateOpenAt >= 0 && ai.frame - gateOpenAt >= Global::LrpcBlock::FallbackSeconds * SECOND;
        if (ai.frame >= nextScout) {
            nextScout = ai.frame + Global::LrpcBlock::ScoutSeconds * SECOND;
            const AIFloat3 start = NearestStart();
            if (start.x >= 0.0f && Global::LrpcBlock::ScoutT1 + Global::LrpcBlock::ScoutRadar > 0)
                LolCannonRecon::Send(Global::LrpcBlock::ScoutT1, Global::LrpcBlock::ScoutRadar, start, Global::LrpcBlock::ScoutSpread,
                    "LRPC block: no enemy heavy defence known");
        }
        if (!fallback) return false;
        if (NearestEnemy(false, at, what)) { anchor = at; anchorWhat = "armed structure " + what + " (no heavy defence known)"; return true; }
        const AIFloat3 start = NearestStart();
        if (start.x < 0.0f) return false;
        anchor = start; anchorWhat = "enemy start (no enemy defence known)";
        return true;
    }

    AIFloat3 NearestStart()
    {
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        const AIFloat3 home = Home();
        AIFloat3 best(-1.0f, 0.0f, -1.0f);
        float bd = -1.0f;
        for (uint i = 0; i < starts.length(); ++i) {
            const float sq = MapHelpers::SqDist(starts[i], home);
            if (bd < 0.0f || sq < bd) { bd = sq; best = starts[i]; }
        }
        return best;
    }

    // ---------------------------------------------------------------- the site

    // Half extents of the cannon grid (across, along) at facing f.
    void GridHalf(CCircuitDef@ gun, int f, float &out hA, float &out hL)
    {
        const float pA = LolCannonMath::Pitch(Layout::Across(gun, f)) + Global::LrpcBlock::GunGap;
        const float pL = LolCannonMath::Pitch(Layout::Along(gun, f)) + Global::LrpcBlock::GunGap;
        hA = (float(AiMax(1, Global::LrpcBlock::GunCols)) * pA - Global::LrpcBlock::GunGap) * 0.5f;
        hL = (float(AiMax(1, Global::LrpcBlock::GunRows)) * pL - Global::LrpcBlock::GunGap) * 0.5f;
    }

    int TurretRowsAll() { return Global::LrpcBlock::TurretRows + AiMax(0, Global::LrpcBlock::TurretSpareRows); }

    float GroundScore(CCircuitDef@ gun, CCircuitDef@ nano, const AIFloat3 &in p, int f)
    {
        float hA, hL;
        GridHalf(gun, f, hA, hL);
        const float blockW = float(Global::LrpcBlock::TurretCols) * LolCannonMath::Pitch(Layout::Across(nano, f));
        const float blockL = float(TurretRowsAll()) * LolCannonMath::Pitch(Layout::Along(nano, f));
        const float halfAcross = hA + 16.0f + blockW;   // the block may go either side
        const float halfAlong = AiMax(hL, blockL * 0.5f);
        return aiTerrainMgr.FlatFraction(p, f, halfAcross, halfAlong, Global::RoleSettings::Tech::LayoutBoxMaxSlope)
            * aiTerrainMgr.BuildableFraction(nano, p, halfAcross, halfAlong, f);
    }

    // The cannon grid and the turret block on side `hand` at p, facing f: every
    // cannon must reserve and MinTurrets turrets. Keeps the reservations on success.
    bool TrySite(CCircuitDef@ gun, CCircuitDef@ nano, const AIFloat3 &in p, int f)
    {
        const AIFloat3 fwd = Layout::Fwd(f), side = Layout::Side(f);
        const int cols = AiMax(1, Global::LrpcBlock::GunCols), rows = AiMax(1, Global::LrpcBlock::GunRows);
        const float pA = LolCannonMath::Pitch(Layout::Across(gun, f)) + Global::LrpcBlock::GunGap;
        const float pL = LolCannonMath::Pitch(Layout::Along(gun, f)) + Global::LrpcBlock::GunGap;
        array<AIFloat3> gp; array<int> gr;
        const int guns = AiMin(Global::LrpcBlock::Guns, cols * rows);
        for (int r = 0; r < rows && int(gp.length()) < guns; ++r)
            for (int c = 0; c < cols && int(gp.length()) < guns; ++c) {
                const AIFloat3 q = At(p, side, LolCannonMath::Offset(c, cols, pA), fwd, LolCannonMath::Offset(r, rows, pL));
                const int id = aiTerrainMgr.CanReserveBuilding(gun, q, f) ? aiTerrainMgr.ReserveBuilding(gun, q, f) : -1;
                if (id < 0) { ReleaseAll(gr); return false; }
                gp.insertLast(aiTerrainMgr.GetReservationPos(id)); gr.insertLast(id);
            }
        float hA, hL;
        GridHalf(gun, f, hA, hL);
        const int tc = AiMax(1, Global::LrpcBlock::TurretCols), tr = TurretRowsAll();
        const float nA = LolCannonMath::Pitch(Layout::Across(nano, f)), nL = LolCannonMath::Pitch(Layout::Along(nano, f));
        const int want = AiMin(tc * tr, AiMax(Global::LrpcBlock::MinTurrets, Global::LrpcBlock::Turrets));
        for (int h = 0; h < 2; ++h) {
            const float hand = (h == 0) ? 1.0f : -1.0f;
            const AIFloat3 bc = At(p, side, hand * (hA + 16.0f + float(tc) * nA * 0.5f), fwd, 0.0f);
            array<AIFloat3> np; array<int> nr;
            for (int i = 0; i < tr && int(np.length()) < want; ++i) {
                const int r = LolCannonMath::CentreOut(i, tr);
                for (int c = 0; c < tc && int(np.length()) < want; ++c) {
                    const AIFloat3 q = At(bc, side, LolCannonMath::Offset(c, tc, nA), fwd, LolCannonMath::Offset(r, tr, nL));
                    const int id = aiTerrainMgr.CanReserveBuilding(nano, q, f) ? aiTerrainMgr.ReserveBuilding(nano, q, f) : -1;
                    if (id < 0) continue;
                    np.insertLast(aiTerrainMgr.GetReservationPos(id)); nr.insertLast(id);
                }
            }
            if (int(np.length()) < Global::LrpcBlock::MinTurrets) { ReleaseAll(nr); continue; }
            ClearSlots();
            pos[GUN] = gp; res[GUN] = gr; pos[NANO] = np; res[NANO] = nr;
            FillTasks(GUN); FillTasks(NANO);
            site = p; facing = f; blockCentre = bc;
            return true;
        }
        ReleaseAll(gr);
        return false;
    }

    bool NearFailed(const AIFloat3 &in p)
    {
        const float r = Global::LrpcBlock::SiteAvoidRadius;
        for (uint i = 0; i < failedSites.length(); ++i) if (MapHelpers::SqDist(failedSites[i], p) < r * r) return true;
        for (uint i = 0; i < doneSites.length(); ++i) if (MapHelpers::SqDist(doneSites[i], p) < r * r) return true;
        return false;
    }

    bool Plan()
    {
        // owner 2026-12-15: the step-back limit lasts StepCapResetSeconds; then the search starts at the front again
        if (SiteSafety::CapExpired(stepCap, stepCapFrame)) {
            GenericHelpers::LogUtil("[LrpcBlock] the step-back cap " + int(stepCap) + " from home is lifted after "
                + Global::SiteSafety::StepCapResetSeconds + " s (back level " + backLevel + " -> 0): our forces may have moved forward", 1);
            stepCap = -1.0f; stepCapFrame = -1; backLevel = 0;
        }
        CCircuitDef@ gun = Def(GUN);
        CCircuitDef@ nano = Def(NANO);
        if (gun is null || nano is null || anchor.x < 0.0f) return false;
        const float range = gun.GetMaxRange();
        const AIFloat3 home = Home();
        // the grid's own depth stays inside the band: the far row within RangeFar,
        // the near row outside RangeNear (its corners a little further, within the slack)
        float hA0, hL0;
        GridHalf(gun, 0, hA0, hL0);
        const float depth = AiMax(hA0, hL0);
        // owner 2026-12-15: back levels push the outer ring SiteBackStep further from the anchor each
        const float back = float(AiMax(0, backLevel)) * Global::LrpcBlock::SiteBackStep;
        const float rMax = range * Global::LrpcBlock::RangeFar - depth + back, rMin = range * Global::LrpcBlock::RangeNear + depth;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight()), margin = 160.0f;
        const int probes = AiMax(1, Global::LrpcBlock::SiteProbes);
        array<AIFloat3> best; array<float> bestD; array<int> bestF;
        const float step = AiMax(32.0f, Global::LrpcBlock::SiteRingStep);
        for (float r = rMax; r >= rMin; r -= step) {
            for (int a = 0; a < Global::LrpcBlock::SiteAngles; ++a) {
                const float ang = float(a) * 6.2831853f / float(AiMax(1, Global::LrpcBlock::SiteAngles));
                const AIFloat3 p(anchor.x + cos(ang) * r, 0.0f, anchor.z + sin(ang) * r);
                if (p.x < margin || p.z < margin || p.x > w - margin || p.z > h - margin) continue;
                // owner 2026-12-17: a later block keeps minSep from the first (before the nearest-home cut)
                if (minSep > 0.0f && MapHelpers::SqDist(p, sepFrom) < minSep * minSep) continue;
                const float d = MapHelpers::SqDist(p, home);
                if (int(best.length()) >= probes * 2 && d >= bestD[best.length() - 1]) continue;
                uint at = best.length();
                while (at > 0 && bestD[at - 1] > d) --at;
                best.insertAt(at, p); bestD.insertAt(at, d);
                bestF.insertAt(at, LolCannonMath::Facing(anchor.x - p.x, anchor.z - p.z));
                if (int(best.length()) > probes * 2) { best.removeLast(); bestD.removeLast(); bestF.removeLast(); }
            }
        }
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) {
            GenericHelpers::LogUtil("[LrpcBlock] the profile's layout gate is closed; no site can be measured", 1);
            return false;
        }
        int tried = 0, scored = 0, avoided = 0, forward = 0, unsafeN = 0;
        string firstUnsafe = "";
        // owner 2026-12-15: candidates blocked only by what stands on them, nearest home first, for clearing
        const bool mayClear = MayClear();
        array<AIFloat3> clr; array<int> clrF; array<float> clrD;
        bool found = false, clearing = false, clearTried = false;   // one clearing pick per search (as the lolcannon)
        for (uint i = 0; i < best.length() && !found && !clearing && tried < probes; ++i) {
            if (NearFailed(best[i])) { ++avoided; continue; }
            if (aiTerrainMgr.IsZoneAlly(best[i])) continue;
            if (stepCap >= 0.0f && bestD[i] > stepCap * stepCap) { ++forward; continue; }
            {
                const string unsafe = SiteSafety::Refuse(best[i], home);
                if (unsafe.length() > 0) {
                    if (unsafeN++ == 0) firstUnsafe = "(" + int(best[i].x) + ", " + int(best[i].z) + ") " + unsafe;
                    continue;
                }
            }
            const bool keep = mayClear && int(clr.length()) < Global::LrpcBlock::ClearProbes && !LolCannonClear::Failed(best[i]);
            ++scored;
            const float score = GroundScore(gun, nano, best[i], bestF[i]);
            if (score < Global::LrpcBlock::SiteMinScore) {
                if (keep && FlatEnough(gun, nano, best[i], bestF[i])) { clr.insertLast(best[i]); clrF.insertLast(bestF[i]); clrD.insertLast(bestD[i]); }
                continue;
            }
            // a clearable candidate ClearPreferElmos nearer home than this free-looking one is cleared instead
            if (!clearTried && clr.length() > 0 && sqrt(bestD[i]) > sqrt(clrD[0]) + Global::LrpcBlock::ClearPreferElmos) {
                clearTried = true;
                const float within = sqrt(bestD[i]) - Global::LrpcBlock::ClearPreferElmos;
                clearing = PickClear(gun, nano, clr, clrF, clrD, within * within);
                if (clearing) break;
                if (yieldFound) { yieldFound = false; found = true; break; }   // freed by a gantry plan's yield, reserved
            }
            ++tried;
            found = TrySite(gun, nano, best[i], bestF[i]);
            if (!found && keep) { clr.insertLast(best[i]); clrF.insertLast(bestF[i]); clrD.insertLast(bestD[i]); }
            if (found)
                GenericHelpers::LogUtil("[LrpcBlock] site for " + pos[GUN].length() + " " + gun.GetName() + " (range " + int(range) + ") at ("
                    + int(site.x) + ", " + int(site.z) + "), facing " + facing + ", " + int(site.distance2D(anchor)) + " from the anchor ("
                    + int(range * Global::LrpcBlock::RangeNear) + ".." + int(range * Global::LrpcBlock::RangeFar) + "), "
                    + int(sqrt(bestD[i])) + " from home, ground " + int(score * 100.0f) + "%, " + pos[NANO].length() + " turret slots; anchor "
                    + anchorWhat + " at (" + int(anchor.x) + ", " + int(anchor.z) + ")" + StepWhy(unsafeN, firstUnsafe, forward) + SepWhy(), 1);
        }
        if (!found && !clearing && clr.length() > 0) {
            clearing = PickClear(gun, nano, clr, clrF, clrD, 1.0e30f);
            if (yieldFound) { yieldFound = false; found = true; }   // freed by a gantry plan's yield, reserved
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (!found && (!quiet || clearing))
            GenericHelpers::LogUtil("[LrpcBlock] no " + (clearing ? "free " : "") + "site " + int(rMin) + ".." + int(rMax) + " from the anchor " + anchorWhat + " at (" + int(anchor.x)
                + ", " + int(anchor.z) + "): " + best.length() + " candidates, " + scored + " scored, " + tried + " tried, " + avoided
                + " near a failed site" + StepWhy(unsafeN, firstUnsafe, forward) + (clr.length() > 0 ? "; " + clr.length() + " blocked kept for clearing" : "")
                + (clearing ? "; clearing " + LolCannonClear::At(LolCannonClear::site) : "; retry in 30 s"), 1);
        return found;
    }

    string StepWhy(int unsafeN, const string &in firstUnsafe, int forward)
    {
        return (backLevel > 0 ? "; back level " + backLevel + " (" + int(float(backLevel) * Global::LrpcBlock::SiteBackStep) + " further out)" : "")
            + (unsafeN > 0 ? "; " + unsafeN + " nearer candidate(s) unsafe (first " + firstUnsafe + ")" : "")
            + (stepCap >= 0.0f ? "; step-back cap " + int(stepCap) + " from home (" + forward + " further skipped)" : "");
    }

    string SepWhy()
    {
        if (minSep <= 0.0f || site.x < 0.0f || sepFrom.x < 0.0f) return "";
        return "; " + int(site.distance2D(sepFrom)) + " from block 1 (at least " + int(minSep) + ": " + sepNote + ")";
    }

    // Half the map's wide side: the dimension the start positions spread across most, measured within each
    // team (our allies' starts round their mean, the enemy's round theirs) so the gap between the two teams
    // does not count: on a north-south map the players line up across x. O(starts).
    void Spread(const array<AIFloat3> &in s, float &out vx, float &out vz)
    {
        vx = 0.0f; vz = 0.0f;
        if (s.length() < 2) return;
        float mx = 0.0f, mz = 0.0f;
        for (uint i = 0; i < s.length(); ++i) { mx += s[i].x; mz += s[i].z; }
        mx /= float(s.length()); mz /= float(s.length());
        for (uint i = 0; i < s.length(); ++i) { vx += (s[i].x - mx) * (s[i].x - mx); vz += (s[i].z - mz) * (s[i].z - mz); }
    }
    float WideHalf(string &out axis)
    {
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        float ax, az, ex, ez;
        Spread(Lanes::AllyStarts(), ax, az);
        Spread(Lanes::EnemyStarts(), ex, ez);
        float vx = ax + ex, vz = az + ez;
        if (vx <= 0.0f && vz <= 0.0f) { vx = w; vz = h; }   // no spread known (1v1): the longer side
        axis = (vx >= vz) ? "x" : "z";
        return ((vx >= vz) ? w : h) * 0.5f;
    }

    // Anchor candidates for a distant block, in the usual order: enemy heavy defences, then (once the
    // fallback time has passed) other armed structures, then enemy starts; within each kind the nearest
    // our base first, each kept to the keep nearest. O(ground contacts + ghosts) x keep.
    void Nearest(bool heavy, int keep, array<AIFloat3>@ at, array<string>@ what)
    {
        const AIFloat3 home = Home();
        array<AIFloat3> p; array<float> d; array<string> wh;
        for (int pass = 0; pass < 2; ++pass) {
            const int n = (pass == 0) ? aiBattle.GetGroundContactCount() : aiBattle.GetGhostCount();
            for (int i = 0; i < n; ++i) {
                CCircuitDef@ def = DefOf(pass == 0 ? aiBattle.GetGroundContactDefId(i) : aiBattle.GetGhostDefId(i));
                if (heavy ? !IsHeavy(def) : !IsArmedStatic(def)) continue;
                const AIFloat3 q = (pass == 0) ? aiBattle.GetGroundContactPos(i) : aiBattle.GetGhostPos(i);
                if (q.x < 0.0f) continue;
                const float sq = MapHelpers::SqDist(q, home);
                if (int(p.length()) >= keep && sq >= d[p.length() - 1]) continue;
                uint k = p.length();
                while (k > 0 && d[k - 1] > sq) --k;
                p.insertAt(k, q); d.insertAt(k, sq);
                wh.insertAt(k, (heavy ? "heavy defence " : "armed structure ") + def.GetName() + (pass == 0 ? " in sight" : " last seen"));
                if (int(p.length()) > keep) { p.removeLast(); d.removeLast(); wh.removeLast(); }
            }
        }
        for (uint i = 0; i < p.length(); ++i) { at.insertLast(p[i]); what.insertLast(wh[i]); }
    }

    // Owner 2026-12-17: a block after the first goes at least max(SecondMinElmos, half the wide side) from
    // the first block, else at least the smaller. Each anchor (up to SecondAnchors whose band can reach that
    // far, a nearer duplicate within 600 skipped) gets the usual search (PlanBack: rings, safety, ground,
    // step-back levels, clearing). A clearing round started on the way ends the search (phase CLEAR).
    bool PlanDistant()
    {
        CCircuitDef@ gun = Def(GUN);
        if (gun is null || doneSites.length() == 0) return PlanBack();
        sepFrom = doneSites[0];
        string axis;
        const float half = WideHalf(axis);
        const float a = Global::LrpcBlock::SecondMinElmos;
        const float far = AiMax(a, half), near = AiMin(a, half);
        const float reach = gun.GetMaxRange() * Global::LrpcBlock::RangeFar
            + float(AiMax(0, Global::LrpcBlock::SiteBackLevels)) * Global::LrpcBlock::SiteBackStep;
        const int keep = AiMax(1, Global::LrpcBlock::SecondAnchors) * 2;
        array<AIFloat3> at; array<string> what;
        Nearest(true, keep, @at, @what);
        const bool fallback = gateOpenAt >= 0 && ai.frame - gateOpenAt >= Global::LrpcBlock::FallbackSeconds * SECOND;
        if (fallback) {
            Nearest(false, keep, @at, @what);
            const array<AIFloat3> starts = Lanes::EnemyStarts();
            const AIFloat3 home = Home();
            array<float> sd; array<AIFloat3> sp;
            for (uint i = 0; i < starts.length(); ++i) {
                const float sq = MapHelpers::SqDist(starts[i], home);
                uint k = sp.length();
                while (k > 0 && sd[k - 1] > sq) --k;
                sp.insertAt(k, starts[i]); sd.insertAt(k, sq);
            }
            for (uint i = 0; i < sp.length(); ++i) { at.insertLast(sp[i]); what.insertLast("enemy start " + (i + 1) + " of " + sp.length()); }
        }
        const int level0 = backLevel;
        const string halfNote = "half the map's " + axis + " side " + int(half);
        int tried = 0, outOfReach = 0;
        bool ok = false;
        quiet = true;
        for (int pass = 0; pass < 2 && !ok && !ClearStarted(); ++pass) {
            if (pass == 1 && near >= far) break;
            minSep = (pass == 0) ? far : near;
            sepNote = (pass == 0 ? "the larger of " : "the smaller of (no site at " + int(far) + ") ") + int(a) + " and " + halfNote;
            array<AIFloat3> done;
            int n = 0;
            for (uint i = 0; i < at.length() && n < Global::LrpcBlock::SecondAnchors && !ok && !ClearStarted(); ++i) {
                if (at[i].distance2D(sepFrom) + reach < minSep) { ++outOfReach; continue; }
                bool dup = false;
                for (uint j = 0; j < done.length() && !dup; ++j) dup = MapHelpers::SqDist(done[j], at[i]) < 600.0f * 600.0f;
                if (dup) continue;
                done.insertLast(at[i]);
                ++n; ++tried;
                anchor = at[i]; anchorWhat = what[i];
                backLevel = level0;
                ok = PlanBack();
            }
        }
        quiet = false;
        if (!ok && !ClearStarted()) {
            if (ai.frame >= nextLog) {
                nextLog = ai.frame + 60 * SECOND;
                GenericHelpers::LogUtil("[LrpcBlock] block " + (blocksDone + 1) + ": no site " + int(far) + (near < far ? " (or " + int(near) + ")" : "")
                    + "+ from block 1 at (" + int(sepFrom.x) + ", " + int(sepFrom.z) + ") (" + int(a) + " vs " + halfNote + "): " + at.length()
                    + " anchor candidates, " + tried + " searched, " + outOfReach + " too near block 1 to reach; retry in 30 s", 1);
            }
            minSep = 0.0f;
        }
        return ok;
    }

    void ResetStepBack()
    {
        stepCap = -1.0f; stepCapFrame = -1; backLevel = 0; siteMoves = 0; clearRounds = 0;
        hold.End(); holdMoved.deleteAll();
    }

    // owner 2026-12-15: under a step-back cap (or after a failed search) the rings step back level by level at once
    // A clearing round is running for this block (a search that started one stops there)
    bool ClearStarted() { return phase == CLEAR && LolCannonClear::Active(); }

    // owner 2026-12-17: every re-plan of a later block keeps the distance rule (all usual anchors)
    bool Replan() { return Distant() ? PlanDistant() : PlanBack(); }

    bool PlanBack()
    {
        if (Plan()) return true;
        while (phase != CLEAR && backLevel < Global::LrpcBlock::SiteBackLevels) {
            ++backLevel;
            if (Plan()) return true;
        }
        return false;
    }

    // ---------------------------------------------------------------- clearing (owner 2026-12-15)

    // The rectangle GroundScore measures (the cannon grid and the turret block on either hand), axis-aligned.
    void SiteRect(CCircuitDef@ gun, CCircuitDef@ nano, int f, float &out hAcross, float &out hAlong, float &out hx, float &out hz)
    {
        float hA, hL;
        GridHalf(gun, f, hA, hL);
        const float blockW = float(Global::LrpcBlock::TurretCols) * LolCannonMath::Pitch(Layout::Across(nano, f));
        const float blockL = float(TurretRowsAll()) * LolCannonMath::Pitch(Layout::Along(nano, f));
        hAcross = hA + 16.0f + blockW;
        hAlong = AiMax(hL, blockL * 0.5f);
        const bool acrossX = (f % 2) == 0;   // SOUTH/NORTH face along z: across is x
        hx = acrossX ? hAcross : hAlong;
        hz = acrossX ? hAlong : hAcross;
    }
    // Refused for its ground score: worth clearing only when the ground itself is flat enough
    bool FlatEnough(CCircuitDef@ gun, CCircuitDef@ nano, const AIFloat3 &in p, int f)
    {
        float hAcross, hAlong, hx, hz;
        SiteRect(gun, nano, f, hAcross, hAlong, hx, hz);
        return aiTerrainMgr.FlatFraction(p, f, hAcross, hAlong, Global::RoleSettings::Tech::LayoutBoxMaxSlope) >= Global::LrpcBlock::SiteMinScore;
    }
    bool MayClear()
    {
        return Global::LrpcBlock::ClearSites && LolCannonClear::On() && !LolCannonClear::Active() && !LolCannon::Clearing()
            && clearRounds < Global::LrpcBlock::ClearMaxRounds;
    }

    // The nearest kept candidate within maxSqD of home whose blockers are all ours and of the kinds the
    // lolcannon clears (LolCannonClear::Assess: behind the front, T1 eco and porc behind the porc line,
    // at most ClearMaxBlockers / ClearMaxMetal) starts a round. O(our units) once + O(cells) per candidate.
    // owner 2026-12-18 (SitePriority): a candidate freed by a gantry plan's yield with nothing of ours on it was
    // reserved by TrySite at once (no round): Plan takes it as found
    bool yieldFound = false;
    bool PickClear(CCircuitDef@ gun, CCircuitDef@ nano, const array<AIFloat3> &in cand, const array<int> &in candF,
        const array<float> &in candD, float maxSqD)
    {
        yieldFound = false;
        if (!MayClear()) return false;
        LolCannonClear::SetKeepAround();   // our finished lolcannons and LRPC blocks keep their turret blocks
        LolCannonClear::judgeRound = clearRounds + 1;   // T3 unstick's list for the round to run
        LolCannonClear::Index();
        SitePriority::NewSearch();
        LolCannonClear::pFirstKept = "";
        LolCannonClear::pKeptShown = 0;
        int front = 0, kept = 0, many = 0, none = 0;
        array<int> hit;
        for (uint i = 0; i < cand.length() && candD[i] < maxSqD; ++i) {
            float hAcross, hAlong, hx, hz;
            SiteRect(gun, nano, candF[i], hAcross, hAlong, hx, hz);
            float metal = 0.0f;
            const int n = LolCannonClear::Assess(cand[i], anchor, cand[i], hx, hz, hit, metal);
            if (n == -2) { ++front; continue; }
            if (n == -1) { ++kept; continue; }
            if (n == -3) { ++many; continue; }
            if (n == 0) {
                // owner 2026-12-18: nothing of ours on it, refused for reserved ground: past 2 gantries and 600 M/s our
                // unstarted gantry plans on it give it up and the site is tried at once (no round, no task dispatch between)
                if (SitePriority::Yield(SitePriority::LRPC, cand[i], hx, hz) > 0) {
                    const bool ok = TrySite(gun, nano, cand[i], candF[i]);
                    SitePriority::Log("LRPC block 2 site " + LolCannonClear::At(cand[i]) + (ok ? " passes after the yield" : " still refused after the yield"));
                    if (ok) {
                        GenericHelpers::LogUtil("[LrpcBlock] site for " + pos[GUN].length() + " " + gun.GetName() + " at (" + int(site.x) + ", " + int(site.z)
                            + ") after a gantry plan's yield, " + int(sqrt(candD[i])) + " from home, " + pos[NANO].length() + " turret slots" + SepWhy(), 1);
                        yieldFound = true;
                        return false;
                    }
                    LolCannonClear::failed.insertLast(cand[i]);
                }
                ++none;
                continue;
            }
            // gun null: no early cannon reservation (the grid's centre is not a cannon spot)
            const string why = "LRPC block " + (blocksDone + 1) + ", candidate " + (i + 1) + " of " + cand.length() + ", " + int(sqrt(candD[i]))
                + " from home, " + n + " blocker(s), " + int(metal) + " M";
            if (!LolCannonClear::Start(cand[i], candF[i], -1, anchor, cand[i], hx, hz, hit, why, null)) {
                // owner 2026-12-18: the lease refused for our unstarted gantry plans: they yield, and Start once more
                if (!LolCannonClear::leaseRefused || SitePriority::Yield(SitePriority::LRPC, cand[i], hx, hz) == 0) continue;
                const bool ok = LolCannonClear::Start(cand[i], candF[i], -1, anchor, cand[i], hx, hz, hit, why + "; after a gantry plan's yield", null);
                SitePriority::Log("LRPC block 2 site " + LolCannonClear::At(cand[i]) + (ok ? ": the clearing lease holds after the yield" : ": still refused after the yield"));
                if (!ok) { LolCannonClear::failed.insertLast(cand[i]); continue; }
            }
            LolCannonClear::lrpc = true;
            if (LolCannonClear::roundsThisCannon > 0) --LolCannonClear::roundsThisCannon;   // not the lolcannon's budget
            ++clearRounds;
            site = cand[i]; facing = candF[i];
            if (phase == IDLE) started = ai.frame;
            phase = CLEAR;
            nextCrew = 0;
            GenericHelpers::LogUtil("[LrpcBlock] clearing a site first at (" + int(site.x) + ", " + int(site.z) + ") (round " + clearRounds + " of "
                + Global::LrpcBlock::ClearMaxRounds + "): the crew reclaims its blockers, then the block goes up there", 1);
            return true;
        }
        if (!quiet) LolCannonClear::Log("LRPC block: no clearable site among " + cand.length() + " blocked candidates: " + front + " in front, " + kept
            + " with a structure we keep" + (LolCannonClear::pFirstKept.length() > 0 ? " (first: " + LolCannonClear::pFirstKept + ")" : "")
            + ", " + many + " with too many or too dear blockers, " + none + " with nothing of ours");
        return false;
    }

    // Once a second in CLEAR: the crew reclaims; then the cleared site is tried, else the search runs again.
    void AdvanceClear()
    {
        if (!LolCannonClear::Active()) { GiveUp("no clearing round"); return; }
        ClaimCrew();
        LolCannonClear::Tick(crewCount);
        const int porc = aiBattle.EnemyStaticCovering(LolCannonClear::site, Global::LolCannon::SitePorcMargin, Global::LolCannon::SitePorcMaxRange);
        const string unsafe = SiteSafety::Unsafe(LolCannonClear::site, Home());
        if (porc < 0 && unsafe.length() == 0 && LolCannonClear::Busy()) return;
        LolCannonClear::End(porc >= 0 ? "enemy porc reaches it: " + aiBattle.DescribeEnemy(porc) : (unsafe.length() > 0 ? unsafe : "blockers gone or time up"));
        LolCannonClear::ReleaseProtection();
        bool ok = false;
        CCircuitDef@ gun = Def(GUN);
        CCircuitDef@ nano = Def(NANO);
        if (porc < 0 && unsafe.length() == 0 && gun !is null && nano !is null) {
            const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
            if (layoutOn || aiTerrainMgr.SetLayoutEnabled(true)) {
                ok = TrySite(gun, nano, LolCannonClear::site, LolCannonClear::facing);
                if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
            }
        }
        LolCannonClear::Result(ok);
        if (!ok) {
            site = AIFloat3(-1.0f, 0.0f, -1.0f);
            if (!Replan()) {
                if (phase == CLEAR && LolCannonClear::Active()) return;   // another round started: the crew stays
                GiveUp("no LRPC block site after clearing");
                return;
            }
            if (phase == CLEAR && LolCannonClear::Active()) return;
        } else {
            GenericHelpers::LogUtil("[LrpcBlock] site for " + pos[GUN].length() + " " + gun.GetName() + " at (" + int(site.x) + ", " + int(site.z)
                + ") after clearing, " + int(sqrt(MapHelpers::SqDist(site, Home()))) + " from home, " + pos[NANO].length() + " turret slots" + SepWhy(), 1);
        }
        phase = BUILD;
        started = ai.frame;
        Began();
        GenericHelpers::LogUtil("[LrpcBlock] program starts: block " + (blocksDone + 1) + " at=" + (ai.frame / SECOND) + "s on a cleared or new site, "
            + pos[GUN].length() + " " + gun.GetName() + ", " + pos[NANO].length() + " turrets, crew " + crewCount + " kept", 1);
    }

    // ---------------------------------------------------------------- the hold and the move (owner 2026-12-15)

    // No cannon of the block stands or is framed yet (the site may still move; turrets near it may be our
    // older ones, and losing a few turrets beats losing the crew)
    bool NothingStands()
    {
        int done, all;
        Count(GUN, done, all);
        return all == 0;
    }

    // Once a second in BUILD: a fight or air threat on the flight holds the crew at home before anything
    // stands; HoldMaxSeconds unsafe moves the site one step back. While held, the crew's waiting members
    // fly home (at most every 10 s each).
    void HoldTick()
    {
        if (site.x < 0.0f) return;
        const string unsafe = SiteSafety::Unsafe(site, Home());
        if (!hold.Active()) {
            if (unsafe.length() == 0 || !NothingStands()) return;
            hold.Begin(unsafe);
            DropUnframedOrders();
            GenericHelpers::LogUtil("[LrpcBlock] site (" + int(site.x) + ", " + int(site.z) + "): " + unsafe + "; the crew waits at home until it is safe", 1);
            return;
        }
        const int r = hold.Tick(unsafe);
        if (r > 0) {
            holdMoved.deleteAll();
            GenericHelpers::LogUtil("[LrpcBlock] site (" + int(site.x) + ", " + int(site.z) + ") safe for " + Global::SiteSafety::HoldQuietSeconds
                + " s: the crew goes to work", 1);
            return;
        }
        if (r < 0) {
            const string why = hold.why;
            hold.End();
            MoveSite("still unsafe after " + Global::SiteSafety::HoldMaxSeconds + " s (" + why + ")");
            return;
        }
        // the waiting crew home
        const AIFloat3 home = Home();
        array<string>@ keys = crew.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null || u.circuitDef is null || u.task is null) continue;
            IBuilderTask@ b = cast<IBuilderTask>(u.task);
            if (b is null || Task::BuildType(b.GetBuildType()) != Task::BuildType::WAIT) continue;
            if (MapHelpers::SqDist(u.GetPos(ai.frame), home) < 600.0f * 600.0f) continue;
            int64 last = 0;
            if (holdMoved.get(keys[i], last) && ai.frame - int(last) < 10 * SECOND) continue;
            u.CmdMoveTo(home);
            holdMoved.set(keys[i], int64(ai.frame));
        }
    }

    // A hold begins: the orders no frame stands for yet are dropped (no miss counted), so no crew flies in
    void DropUnframedOrders()
    {
        for (int g = 0; g < GROUPS; ++g) {
            CCircuitDef@ d = Def(g);
            for (uint k = 0; k < tasks[g].length(); ++k) {
                IUnitTask@ t = tasks[g][k];
                if (t is null || t.IsDead()) continue;
                if (d !is null && k < pos[g].length() && aiBuilderMgr.FindUnfinishedNear(pos[g][k], 64.0f, d) !is null) continue;
                aiBuilderMgr.AbortTask(t);
                @tasks[g][k] = null;
                if (k < orderedAt[g].length()) orderedAt[g][k] = -1;
            }
        }
    }

    // The site is left before anything stands: one step back (no further from home than it), the crew kept and
    // held at home until the new site is safe; with no such site, or MaxSiteMoves used, the block gives up.
    void MoveSite(const string &in why)
    {
        const AIFloat3 old = site;
        const float oldHome = sqrt(MapHelpers::SqDist(old, Home()));
        if (siteMoves >= Global::LrpcBlock::MaxSiteMoves || !NothingStands()) {
            GiveUp(why + (siteMoves >= Global::LrpcBlock::MaxSiteMoves ? "; " + siteMoves + " site moves used" : "; part of the block stands"));
            return;
        }
        for (int g = 0; g < GROUPS; ++g)
            for (uint k = 0; k < tasks[g].length(); ++k)
                if (tasks[g][k] !is null && !tasks[g][k].IsDead()) aiBuilderMgr.AbortTask(tasks[g][k]);
        ClearSlots();
        failedSites.insertLast(old);
        const float cap = AiMax(0.0f, oldHome - Global::SiteSafety::StepBackElmos);
        stepCap = (stepCap < 0.0f) ? cap : AiMin(stepCap, cap);
        stepCapFrame = ai.frame;
        ++siteMoves;
        site = AIFloat3(-1.0f, 0.0f, -1.0f);
        if (!Replan()) {
            if (phase == CLEAR) return;   // a clearing round on a site further back: the crew stays
            GiveUp(why + "; no site further back (cap " + int(stepCap) + " from home)");
            return;
        }
        if (phase == CLEAR) return;
        started = ai.frame;
        hold.End();
        hold.Begin("moved");
        holdMoved.deleteAll();
        GenericHelpers::LogUtil("[LrpcBlock] site moved back (" + why + ") from (" + int(old.x) + ", " + int(old.z) + ") " + int(oldHome)
            + " from home to (" + int(site.x) + ", " + int(site.z) + ") " + int(sqrt(MapHelpers::SqDist(site, Home()))) + " from home (move "
            + siteMoves + " of " + Global::LrpcBlock::MaxSiteMoves + "); the crew stays and waits at home until it has been safe "
            + Global::SiteSafety::HoldQuietSeconds + " s", 1);
    }

    // ---------------------------------------------------------------- the crew

    int Tier(const CCircuitDef@ d)
    {
        if (d is null) return 0;
        const string n = d.GetName();
        if (T2_CONS.find(n) >= 0) return 2;
        if (T1_CONS.find(n) >= 0) return 1;
        return 0;
    }

    bool Free(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f || Tier(u.circuitDef) == 0) return false;
        if (u.task !is null && u.task.GetType() == int(Task::Type::PLAYER)) return false;
        // TECH's dedicated energy builders stay on the energy (Bismuth A/B 11-24: the 75% crew took both D-108
        // builders every 20 s, each replacement too, and AFUS growth stopped at 21)
        if (LolCannon::TechEnergyBuilder(u)) return false;
        return !LolCannon::IsCrew(u.id) && !Team::Ferry::IsGift(u.id) && !Team::Recovery::IsGift(u.id);
    }

    // CrewShare of our T1 and T2 constructors, quickest to the site first. O(our units)
    // plus an insertion sort of the free constructors, every CrewOrderSeconds.
    void ClaimCrew()
    {
        if (ai.frame < nextCrew) return;
        nextCrew = ai.frame + Global::LrpcBlock::CrewOrderSeconds * SECOND;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        array<CCircuitUnit@> cand; array<float> cd;
        int total = 0;
        crewCount = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || Tier(u.circuitDef) == 0 || u.GetBuildProgress() < 1.0f) continue;
            ++total;
            if (crew.exists(Key(u.id))) { ++crewCount; continue; }
            if (!Free(u)) continue;
            // owner 2026-12-07: by travel time, not distance: air constructors join before far bots
            const float d = Eta(u, site);
            uint at = cand.length();
            while (at > 0 && cd[at - 1] > d) --at;
            cand.insertAt(at, u); cd.insertAt(at, d);
        }
        const int want = int(float(total) * Global::LrpcBlock::CrewShare + 0.5f);
        int taken = 0;
        for (uint i = 0; i < cand.length() && crewCount < want; ++i) {
            crew.set(Key(cand[i].id), true);
            ++crewCount; ++taken;
            IUnitTask@ t = BuilderTask(cand[i]);
            if (t !is null) aiBuilderMgr.AssignTask(cand[i], t);
        }
        if (taken > 0)
            GenericHelpers::LogUtil("[LrpcBlock] " + taken + " constructors taken for the crew: " + crewCount + " of " + total
                + " T1/T2 constructors (" + int(Global::LrpcBlock::CrewShare * 100.0f) + "% wanted)", 1);
    }

    void ReleaseCrew(const string &in why)
    {
        GenericHelpers::LogUtil("[LrpcBlock] crew of " + crewCount + " released: " + why, 1);
        crew.deleteAll();
        crewCount = 0;
    }

    void UnitRemoved(CCircuitUnit@ unit)
    {
        if (unit is null || !crew.exists(Key(unit.id))) return;
        crew.delete(Key(unit.id));
        if (crewCount > 0) --crewCount;
    }

    // ---------------------------------------------------------------- orders

    IUnitTask@ OrderAt(Task::BuildType type, CCircuitDef@ d, const AIFloat3 &in p, int id)
    {
        if (d is null) return null;
        if (d.maxThisUnit <= d.count + 1) d.maxThisUnit = d.count + 2;   // a role cap yields to the program
        const bool pin = id >= 0 && aiTerrainMgr.GetReservationState(id) == 0;
        const AIFloat3 at = pin ? aiTerrainMgr.GetReservationPos(id) : p;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(type, Task::Priority::HIGH, d, at, 0.0f, true, 180 * SECOND));
        if (t is null) return null;
        if (pin && !AiPinReservation(t, id)) {
            aiBuilderMgr.AbortTask(t);
            GenericHelpers::LogUtil("[LrpcBlock] could not pin " + d.GetName() + " to slot " + id, 1);
            return null;
        }
        return t;
    }

    IUnitTask@ Wait(int seconds) { return aiBuilderMgr.Enqueue(TaskB::Wait(seconds * SECOND)); }

    int Flying(int g)
    {
        int n = 0;
        for (uint k = 0; k < tasks[g].length(); ++k) if (tasks[g][k] !is null && !tasks[g][k].IsDead()) ++n;
        return n;
    }

    // Our units of group g round the block: finished, and all (frames too).
    void Count(int g, int &out done, int &out all)
    {
        done = 0; all = 0;
        CCircuitDef@ d = Def(g);
        if (d is null || site.x < 0.0f) return;
        const float r = Global::LrpcBlock::CountRadius;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef !is d || MapHelpers::SqDist(u.GetPos(ai.frame), site) > r * r) continue;
            ++all;
            if (u.GetBuildProgress() >= 1.0f) ++done;
        }
    }

    // A slot group's next piece of work for u: a free slot ordered (T2 for what
    // only T2 can build), at most atOnce in flight; null when nothing is left to order.
    IUnitTask@ Order(CCircuitUnit@ u, int g, int atOnce)
    {
        CCircuitDef@ d = Def(g);
        if (d is null || !u.circuitDef.CanBuild(d)) return null;
        int done, all;
        Count(g, done, all);
        int flying = Flying(g);
        if (all + flying >= int(pos[g].length())) return null;
        for (uint k = 0; k < pos[g].length() && flying < atOnce; ++k) {
            if (!SlotOpen(g, k, d)) continue;
            // held back while the spot is under threat or out of reach (not a miss: the
            // front moves); GiveUpSeconds bounds the wait
            string unsafe;
            if (!Safe(u, pos[g][k], unsafe)) { NoteUnsafe(g, k, u, unsafe); Held(g, k); continue; }
            @tasks[g][k] = OrderAt(TypeOf(g), d, pos[g][k], res[g][k]);
            if (tasks[g][k] is null) { ++miss[g][k]; continue; }
            res[g][k] = -1;   // pinned: the order owns the spot now
            orderedAt[g][k] = ai.frame; heldSince[g][k] = -1;
            GenericHelpers::LogUtil("[LrpcBlock] " + u.circuitDef.GetName() + " " + u.id + " orders " + What(g) + " " + d.GetName() + " "
                + (k + 1) + " of " + pos[g].length() + " at (" + int(pos[g][k].x) + ", " + int(pos[g][k].z) + ")", 1);
            return tasks[g][k];
        }
        return null;
    }

    // Slot k of group g wants an order: no live order, nothing of it standing there, fewer
    // than three misses. Counts the miss of a last order that ended with nothing standing.
    bool SlotOpen(int g, uint k, CCircuitDef@ d)
    {
        if (d is null || k >= tasks[g].length() || k >= miss[g].length() || k >= pos[g].length()) return false;
        if ((tasks[g][k] !is null && !tasks[g][k].IsDead()) || miss[g][k] >= MissLimit(g)) return false;
        if (aiBuilderMgr.FindOwnNear(pos[g][k], 40.0f, d) !is null) return false;
        if (tasks[g][k] !is null) { ++miss[g][k]; @tasks[g][k] = null; }   // its last order ended with nothing standing
        return miss[g][k] < MissLimit(g);
    }

    // Misses before a slot is given up: the cannons' SlotMisses (then a re-site), the rest 3.
    int MissLimit(int g) { return (g == GUN) ? AiMax(1, Global::LrpcBlock::SlotMisses) : 3; }

    // No safe builder could take slot k: start its hold clock (SlotTimeouts turns a long hold into a miss).
    void Held(int g, uint k)
    {
        if (k < heldSince[g].length() && heldSince[g][k] < 0) heldSince[g][k] = ai.frame;
    }

    // Owner 2026-12-07 (Tartar Steppe: 2 of 6 cannons stood, then 25 min without an order): the cannon
    // slots time out. An order with no frame on its spot after SlotTimeoutSeconds is dropped, and a
    // spot no safe builder could take for that long counts too: each a miss. Once a second in BUILD,
    // O(cannon slots) with one FindUnfinishedNear (O(our units)) per live order.
    void SlotTimeouts()
    {
        CCircuitDef@ d = Def(GUN);
        if (d is null) return;
        const int limit = AiMax(10, Global::LrpcBlock::SlotTimeoutSeconds) * SECOND;
        for (uint k = 0; k < pos[GUN].length() && k < tasks[GUN].length(); ++k) {
            IUnitTask@ t = tasks[GUN][k];
            if (t !is null && !t.IsDead()) {
                heldSince[GUN][k] = -1;
                if (orderedAt[GUN][k] < 0) { orderedAt[GUN][k] = ai.frame; continue; }
                if (ai.frame - orderedAt[GUN][k] < limit) continue;
                if (aiBuilderMgr.FindUnfinishedNear(pos[GUN][k], 64.0f, d) !is null) continue;   // a frame: the crew repairs it
                aiBuilderMgr.AbortTask(t);
                @tasks[GUN][k] = null;
                ++miss[GUN][k];
                GenericHelpers::LogUtil("[LrpcBlock] " + What(GUN) + " " + (k + 1) + " at (" + int(pos[GUN][k].x) + ", " + int(pos[GUN][k].z)
                    + ") timed out: no frame " + ((ai.frame - orderedAt[GUN][k]) / SECOND) + " s after its order (miss " + miss[GUN][k]
                    + " of " + MissLimit(GUN) + ")", 1);
                orderedAt[GUN][k] = -1;
            } else if (heldSince[GUN][k] >= 0 && ai.frame - heldSince[GUN][k] >= limit) {
                heldSince[GUN][k] = -1;
                if (miss[GUN][k] >= MissLimit(GUN)) continue;
                ++miss[GUN][k];
                GenericHelpers::LogUtil("[LrpcBlock] " + What(GUN) + " " + (k + 1) + " at (" + int(pos[GUN][k].x) + ", " + int(pos[GUN][k].z)
                    + ") timed out: no safe builder for " + Global::LrpcBlock::SlotTimeoutSeconds + " s (miss " + miss[GUN][k] + " of "
                    + MissLimit(GUN) + ")", 1);
            }
        }
    }

    // A cannon slot out of misses (nothing of it standing) moves to the nearest free spot round the
    // block: rings of ResiteStep from the block outwards (closest first) to ResiteRadius, the spot
    // RangeNear..RangeFar from the anchor, not an allied zone, away from the spots given up, and
    // reservable. At most MaxResites moves per cannon; then the slot is given up. Runs only when a
    // slot runs out: at most (ResiteRadius / ResiteStep) rings x (2 pi r / ResiteStep) reservation tests.
    void Resite()
    {
        CCircuitDef@ gun = Def(GUN);
        if (gun is null || site.x < 0.0f || anchor.x < 0.0f) return;
        for (uint k = 0; k < pos[GUN].length() && k < resites[GUN].length(); ++k) {
            if (miss[GUN][k] < MissLimit(GUN) || resites[GUN][k] >= AiMax(0, Global::LrpcBlock::MaxResites)) continue;
            if (tasks[GUN][k] !is null && !tasks[GUN][k].IsDead()) continue;
            if (aiBuilderMgr.FindOwnNear(pos[GUN][k], 40.0f, gun) !is null) continue;   // it stands after all
            const AIFloat3 old = pos[GUN][k];
            deadSpots.insertLast(old);
            if (res[GUN][k] >= 0) { aiTerrainMgr.ReleaseReservation(res[GUN][k]); res[GUN][k] = -1; }
            AIFloat3 at;
            int id = -1;
            if (FindSpot(gun, at, id)) {
                pos[GUN][k] = at; res[GUN][k] = id;
                miss[GUN][k] = 0; ++resites[GUN][k];
                @tasks[GUN][k] = null; orderedAt[GUN][k] = -1; heldSince[GUN][k] = -1;
                GenericHelpers::LogUtil("[LrpcBlock] " + What(GUN) + " " + (k + 1) + " moves from (" + int(old.x) + ", " + int(old.z) + ") to ("
                    + int(at.x) + ", " + int(at.z) + "), " + int(at.distance2D(site)) + " from the block, " + int(at.distance2D(anchor))
                    + " from the anchor (re-site " + resites[GUN][k] + " of " + Global::LrpcBlock::MaxResites + ")", 1);
            } else {
                resites[GUN][k] = AiMax(0, Global::LrpcBlock::MaxResites);
                GenericHelpers::LogUtil("[LrpcBlock] " + What(GUN) + " " + (k + 1) + " given up: no free spot within "
                    + int(Global::LrpcBlock::ResiteRadius) + " of the block", 1);
            }
        }
    }

    bool NearDeadSpot(const AIFloat3 &in p)
    {
        for (uint i = 0; i < deadSpots.length(); ++i) if (MapHelpers::SqDist(deadSpots[i], p) < 64.0f * 64.0f) return true;
        return false;
    }

    bool FindSpot(CCircuitDef@ gun, AIFloat3 &out at, int &out id)
    {
        id = -1;
        const float range = gun.GetMaxRange();
        const float rMin = range * Global::LrpcBlock::RangeNear, rMax = range * Global::LrpcBlock::RangeFar;
        const float step = AiMax(32.0f, Global::LrpcBlock::ResiteStep);
        const float reach = AiMin(Global::LrpcBlock::ResiteRadius, Global::LrpcBlock::CountRadius - 64.0f);
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight()), margin = 96.0f;
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) return false;
        bool found = false;
        for (float r = step; r <= reach && !found; r += step) {
            const int n = AiMax(8, int(6.2831853f * r / step));
            for (int a = 0; a < n && !found; ++a) {
                const float ang = float(a) * 6.2831853f / float(n);
                const AIFloat3 q(site.x + cos(ang) * r, 0.0f, site.z + sin(ang) * r);
                if (q.x < margin || q.z < margin || q.x > w - margin || q.z > h - margin) continue;
                const float da = q.distance2D(anchor);
                if (da < rMin || da > rMax || NearDeadSpot(q) || aiTerrainMgr.IsZoneAlly(q)) continue;
                if (!aiTerrainMgr.CanReserveBuilding(gun, q, facing)) continue;
                id = aiTerrainMgr.ReserveBuilding(gun, q, facing);
                if (id < 0) continue;
                at = aiTerrainMgr.GetReservationPos(id);
                found = true;
            }
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        return found;
    }

    int nextUnsafeLog = 0;
    void NoteUnsafe(int g, uint k, CCircuitUnit@ u, const string &in why)
    {
        if (ai.frame < nextUnsafeLog) return;
        nextUnsafeLog = ai.frame + 60 * SECOND;
        GenericHelpers::LogUtil("[LrpcBlock] " + What(g) + " " + (k + 1) + " at (" + int(pos[g][k].x) + ", " + int(pos[g][k].z) + ") held back: "
            + why + " for " + u.circuitDef.GetName() + " " + u.id, 1);
    }

    // The engine's own site test (IBuilderTask::FindBuildSite): no enemy threat on
    // it, and the builder can reach it; else the order is dropped silently.
    bool Safe(CCircuitUnit@ u, const AIFloat3 &in p, string &out why)
    {
        const float bd = u.circuitDef.GetBuildDistance();
        if (aiTerrainMgr.CanReachAtSafe(u, p, bd)) return true;
        why = aiTerrainMgr.CanReachAt(u, p, bd) ? "under enemy threat" : "out of reach";
        return false;
    }

    // A frame of group g round the block to help, or an order in flight u can join.
    IUnitTask@ Help(CCircuitUnit@ u, int g)
    {
        CCircuitDef@ d = Def(g);
        if (d is null) return null;
        CCircuitUnit@ unf = aiBuilderMgr.FindUnfinishedNear(site, Global::LrpcBlock::CountRadius, d);
        if (unf !is null) return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, unf, 30 * SECOND));
        if (!u.circuitDef.CanBuild(d)) return null;
        // owner 2026-12-07: only an order whose spot u can reach safely; native drops a
        // builder the site is unsafe for (enemy AA for an air constructor), which left it idle
        for (uint k = 0; k < tasks[g].length() && k < pos[g].length(); ++k) {
            if (tasks[g][k] is null || tasks[g][k].IsDead()) continue;
            string unsafe;
            if (Safe(u, pos[g][k], unsafe)) return tasks[g][k];
        }
        return null;
    }

    // Seconds for u to reach p at its full speed (a crawler counts as 1 elmo/s).
    float Eta(CCircuitUnit@ u, const AIFloat3 &in p)
    {
        if (u is null || u.circuitDef is null) return 1.0e9f;
        return sqrt(MapHelpers::SqDist(u.GetPos(ai.frame), p)) / AiMax(1.0f, u.circuitDef.GetSpeed());
    }

    // u works on one of the block's live orders. O(slots), at most 13.
    bool HoldsOurOrder(CCircuitUnit@ u)
    {
        if (u is null || u.task is null) return false;
        for (int g = 0; g < GROUPS; ++g)
            for (uint k = 0; k < tasks[g].length(); ++k)
                if (tasks[g][k] !is null && !tasks[g][k].IsDead() && tasks[g][k] is u.task) return true;
        return false;
    }

    // Owner 2026-12-07 (Tartar Steppe): each free cannon slot goes to the crew T2 constructor
    // that reaches it safely soonest (distance / speed), so a T2 air constructor near the block
    // starts the frame instead of waiting for T2 bots to walk in; the T1 crew then repairs it.
    // Once a second in BUILD with a free slot: O(crew) to list the T2 candidates (a handful),
    // an insertion sort of them, and at most GunsAtOnce x candidates Safe tests.
    int nextDispatchLog = 0;
    void DispatchGuns()
    {
        if (phase != BUILD || !GunsMayStart() || hold.Active()) return;
        CCircuitDef@ d = Def(GUN);
        if (d is null || site.x < 0.0f) return;
        int done, all;
        Count(GUN, done, all);
        int flying = Flying(GUN);
        const int atOnce = AiMax(1, Global::LrpcBlock::GunsAtOnce);
        if (flying >= atOnce || all + flying >= int(pos[GUN].length())) return;
        array<string>@ keys = crew.getKeys();
        if (keys is null) return;
        array<CCircuitUnit@> cand; array<float> eta;
        CCircuitUnit@ bestBot = null; float bestBotEta = -1.0f;
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null || u.circuitDef is null || Tier(u.circuitDef) != 2 || !u.circuitDef.CanBuild(d)) continue;
            if (u.task !is null && u.task.GetType() == int(Task::Type::PLAYER)) continue;
            if (HoldsOurOrder(u)) continue;
            const float e = Eta(u, site);
            if (!u.circuitDef.IsAbleToFly() && (bestBotEta < 0.0f || e < bestBotEta)) { @bestBot = u; bestBotEta = e; }
            uint at = cand.length();
            while (at > 0 && eta[at - 1] > e) --at;
            cand.insertAt(at, u); eta.insertAt(at, e);
        }
        if (cand.length() == 0) return;
        for (uint k = 0; k < pos[GUN].length() && flying < atOnce && cand.length() > 0; ++k) {
            if (!SlotOpen(GUN, k, d)) continue;
            int pick = -1;
            string unsafe = "";
            for (uint c = 0; c < cand.length(); ++c) {
                string why;
                if (Safe(cand[c], pos[GUN][k], why)) { pick = int(c); break; }
                if (unsafe.isEmpty()) { unsafe = why; NoteUnsafe(GUN, k, cand[c], why); }
            }
            if (pick < 0) { Held(GUN, k); continue; }
            CCircuitUnit@ u = cand[pick];
            const float e = eta[pick];
            @tasks[GUN][k] = OrderAt(TypeOf(GUN), d, pos[GUN][k], res[GUN][k]);
            if (tasks[GUN][k] is null) { ++miss[GUN][k]; continue; }
            res[GUN][k] = -1;   // pinned: the order owns the spot now
            orderedAt[GUN][k] = ai.frame; heldSince[GUN][k] = -1;
            ++flying;
            cand.removeAt(pick); eta.removeAt(pick);
            aiBuilderMgr.AssignTask(u, tasks[GUN][k]);
            const bool took = (u.task !is null && u.task is tasks[GUN][k]);
            GenericHelpers::LogUtil("[LrpcBlock] " + u.circuitDef.GetName() + " " + u.id + (u.circuitDef.IsAbleToFly() ? " (air" : " (ground")
                + ", " + int(e) + " s away) starts " + What(GUN) + " " + d.GetName() + " " + (k + 1) + " of " + pos[GUN].length()
                + " at (" + int(pos[GUN][k].x) + ", " + int(pos[GUN][k].z) + ")"
                + ((bestBot !is null && bestBot !is u) ? "; nearest ground T2 " + bestBot.circuitDef.GetName() + " " + bestBot.id + " " + int(bestBotEta) + " s away" : "")
                + (took ? "" : "; NOT taken (its task kept it), the crew joins it"), 1);
        }
    }

    bool GunsMayStart()
    {
        int done, all;
        Count(NANO, done, all);
        return done >= AiMin(Global::LrpcBlock::TurretsBeforeGuns, int(pos[NANO].length()))
            || ai.frame - started >= Global::LrpcBlock::TurretWaitSeconds * SECOND;
    }

    // Builder AiMakeTask (after the lolcannon): a crew member's next piece of work.
    IUnitTask@ BuilderTask(CCircuitUnit@ u)
    {
        if (!On() || (phase != BUILD && phase != COVER && phase != CLEAR) || u is null || u.circuitDef is null || !crew.exists(Key(u.id))) return null;
        if (phase == CLEAR) {
            // owner 2026-12-15: the site's blockers first, as the lolcannon crews clear theirs
            IUnitTask@ c = LolCannonClear::CrewTask(u);
            return (c is null) ? Wait(3) : c;
        }
        // owner 2026-12-15: the site is not safe yet - wait (HoldTick flies the crew home)
        if (phase == BUILD && hold.Active()) return Wait(3);
        // owner 2026-12-07: a member on one of the block's live orders keeps it. Native re-asks a
        // builder every few seconds and keeps its task when the answer has the same build type, so
        // an Order here placed a fresh order nobody took (Tartar Steppe: one coraca, 3 cannon orders in 0.1 s)
        if (HoldsOurOrder(u)) return u.task;
        IUnitTask@ t = null;
        if (phase == BUILD) {
            const bool guns = GunsMayStart();
            // the cannons are started by DispatchGuns (the quickest safe T2 constructor), the
            // turrets before that by the T1 crew; then everyone helps the frames and orders
            if (t is null) @t = Order(u, NANO, 3);
            if (t is null) @t = Help(u, NANO);
            if (t is null && guns) @t = Help(u, GUN);
        } else {
            for (int g = SHIELD; g <= JAM && t is null; ++g) @t = Order(u, g, 2);
            for (int g = SHIELD; g <= JAM && t is null; ++g) @t = Help(u, g);
            if (t is null) @t = Help(u, GUN);   // a damaged or rebuilt cannon frame
        }
        return (t is null) ? Wait(3) : t;
    }

    // ---------------------------------------------------------------- the cover

    void PlaceOne(CCircuitDef@ d, const AIFloat3 &in base, int g, const AIFloat3 &in side, const AIFloat3 &in fwd, bool ahead)
    {
        const float limit = ahead ? site.distance2D(anchor) - 64.0f : -1.0f;
        const float step = AiMax(LolCannonMath::Pitch(Layout::Across(d, facing)), LolCannonMath::Pitch(Layout::Along(d, facing))) + 16.0f;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        for (int r = 0; r <= 3; ++r)
            for (int a = -r; a <= r; ++a)
                for (int b = -r; b <= r; ++b) {
                    if (AiMax(a, -a) != r && AiMax(b, -b) != r) continue;   // the ring only
                    const AIFloat3 q = At(base, side, float(a) * step, fwd, float(b) * step);
                    if (q.x < 64.0f || q.z < 64.0f || q.x > w - 64.0f || q.z > h - 64.0f) continue;
                    if (limit >= 0.0f && q.distance2D(anchor) > limit) continue;
                    if (!aiTerrainMgr.CanReserveBuilding(d, q, facing)) continue;
                    const int id = aiTerrainMgr.ReserveBuilding(d, q, facing);
                    if (id < 0) continue;
                    pos[g].insertLast(aiTerrainMgr.GetReservationPos(id));
                    res[g].insertLast(id);
                    return;
                }
        pos[g].insertLast(base);
        res[g].insertLast(-1);
    }

    // Shields just ahead of the block along the true line to the anchor, the heavy
    // porc PorcAhead past them, both spread across it; the flak behind the block.
    void PlaceCover()
    {
        CCircuitDef@ gun = Def(GUN);
        CCircuitDef@ nano = Def(NANO);
        for (int g = SHIELD; g <= JAM; ++g) { ReleaseAll(res[g]); pos[g].resize(0); res[g].resize(0); }
        if (gun is null) return;
        float hA, hL;
        GridHalf(gun, facing, hA, hL);
        const float blockHalfL = (nano is null) ? 0.0f : float(TurretRowsAll()) * LolCannonMath::Pitch(Layout::Along(nano, facing)) * 0.5f;
        const float front = AiMax(hL, blockHalfL) + 32.0f;
        const AIFloat3 side = Layout::Side(facing), fwd = Layout::Fwd(facing);
        AIFloat3 tFwd = fwd, tSide = side;
        float cosT = 1.0f;
        const float dx = anchor.x - site.x, dz = anchor.z - site.z, len = sqrt(dx * dx + dz * dz);
        if (len > 1.0f) {
            tFwd = AIFloat3(dx / len, 0.0f, dz / len);
            tSide = AIFloat3(-tFwd.z, 0.0f, tFwd.x);
            cosT = AiMax(0.7f, tFwd.x * fwd.x + tFwd.z * fwd.z);
        }
        const float frontT = front / cosT;
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(true);
        CCircuitDef@ shield = Def(SHIELD);
        CCircuitDef@ porc = Def(PORC);
        CCircuitDef@ flak = Def(FLAK);
        float ahead = frontT;
        if (shield !is null) {
            const float half = LolCannonMath::Pitch(Layout::Along(shield, facing)) * 0.5f;
            ahead = frontT + half;
            const int n = AiMax(0, Global::LrpcBlock::Shields);
            for (int k = 0; k < n; ++k)
                PlaceOne(shield, At(site, tSide, LolCannonMath::Offset(k, n, n > 1 ? Global::LrpcBlock::ShieldSpread / float(n - 1) : 0.0f), tFwd, ahead), SHIELD, tSide, tFwd, true);
            ahead += half;
        }
        if (porc !is null) {
            const float half = LolCannonMath::Pitch(Layout::Along(porc, facing)) * 0.5f;
            const float along = ahead + Global::LrpcBlock::PorcAhead + half;
            const int n = AiMax(0, Global::LrpcBlock::HeavyPorc);
            for (int k = 0; k < n; ++k)
                PlaceOne(porc, At(site, tSide, LolCannonMath::Offset(k, n, n > 1 ? Global::LrpcBlock::PorcSpread / float(n - 1) : 0.0f), tFwd, along), PORC, tSide, tFwd, true);
        }
        if (flak !is null) {
            const float half = LolCannonMath::Pitch(Layout::Along(flak, facing)) * 0.5f;
            const int n = AiMax(0, Global::LrpcBlock::Flak);
            for (int k = 0; k < n; ++k)
                PlaceOne(flak, At(site, side, LolCannonMath::Offset(k, n, 160.0f), fwd, -(front + half)), FLAK, side, fwd, false);
        }
        // owner 2026-12-08: the T2 jammer just behind the block, beside the flak (its slot
        // the nearest free spot round the same point), within jamming reach of every cannon
        CCircuitDef@ jam = Def(JAM);
        if (jam !is null) {
            const float half = LolCannonMath::Pitch(Layout::Along(jam, facing)) * 0.5f;
            const int n = AiMax(0, Global::LrpcBlock::Jammers);
            for (int k = 0; k < n; ++k)
                PlaceOne(jam, At(site, side, LolCannonMath::Offset(k, n, 160.0f), fwd, -(front + half)), JAM, side, fwd, false);
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        for (int g = SHIELD; g <= JAM; ++g) FillTasks(g);
    }

    // Group g stands, or every short slot failed three orders and nothing of it is on its way.
    bool GroupDone(int g, int &out done)
    {
        int all;
        Count(g, done, all);
        if (done >= int(pos[g].length())) return true;
        CCircuitDef@ d = Def(g);
        if (Flying(g) > 0 || (d !is null && aiBuilderMgr.FindUnfinishedNear(site, Global::LrpcBlock::CountRadius, d) !is null)) return false;
        // owner 2026-12-07: a slot whose structure stands is done (Tartar Steppe: the two standing cannons'
        // slots kept GroupDone false, so the block sat in BUILD with nothing to order until GiveUpSeconds)
        for (uint k = 0; k < miss[g].length() && k < pos[g].length(); ++k) {
            if (d !is null && aiBuilderMgr.FindOwnNear(pos[g][k], 40.0f, d) !is null) continue;   // it stands
            if (miss[g][k] < MissLimit(g)) return false;
            if (g == GUN && k < resites[g].length() && resites[g][k] < AiMax(0, Global::LrpcBlock::MaxResites)) return false;
        }
        return true;
    }

    // ---------------------------------------------------------------- the program

    void GiveUp(const string &in why)
    {
        for (int g = 0; g < GROUPS; ++g)
            for (uint k = 0; k < tasks[g].length(); ++k)
                if (tasks[g][k] !is null && !tasks[g][k].IsDead()) aiBuilderMgr.AbortTask(tasks[g][k]);
        ClearSlots();
        if (phase == CLEAR && LolCannonClear::Active()) { LolCannonClear::End("the LRPC block gave up"); LolCannonClear::ReleaseProtection(); }
        if (site.x >= 0.0f) failedSites.insertLast(site);
        hold.End(); holdMoved.deleteAll();
        ++startTries;   // lolcannon mode: the next try is against the next untargeted start
        ReleaseCrew(why);
        phase = IDLE;
        nextPlan = ai.frame + Global::LrpcBlock::RetrySeconds * SECOND;
        if (extraRunning) {
            // owner 2026-12-14: the further block gave up - the held lolcannon goes ahead; with a block
            // already standing no further try (the one-block retry stays for a TECH with none)
            extraRunning = false; extraGaveUp = true;
            if (blocksDone > 0) phase = DONE;
        } else if (ExtraPending()) {
            // owner 2026-12-14: the block that was still going up when lolcannon 1's program ended gave up
            // (Isthmus T9 12-14): the further block is tried 30 s later, not RetrySeconds, while cannon 2 waits
            nextPlan = ai.frame + 30 * SECOND;
        }
        GenericHelpers::LogUtil("[LrpcBlock] REPORT given up at=" + (ai.frame / SECOND) + "s: " + why + (phase == DONE ? "; no further try"
            : "; a new site in " + ((nextPlan - ai.frame) / SECOND) + " s"), 1);
    }

    string Tally()
    {
        string s = "";
        for (int g = 0; g < GROUPS; ++g) {
            int done, all;
            Count(g, done, all);
            s += (g == 0 ? "" : " ") + (g == GUN ? "lrpc" : (g == NANO ? "nanos" : (g == SHIELD ? "shields" : (g == PORC ? "heavy" : (g == JAM ? "jammer" : "flak")))))
                + "=" + done + "/" + pos[g].length();
        }
        return s;
    }

    void Advance()
    {
        if (phase == DONE) return;
        if (phase == IDLE) {
            if (ai.frame < nextPlan) return;
            // owner 2026-12-14: no block before the further one unless the base program wants one
            if (!BaseOn() && !ExtraPending()) return;
            // owner 2026-12-17: the second block begins only while a gantry of ours stands
            if (secondBegun && blocksDone == 1 && !ExtraPending() && Gantries() < 1) {
                nextPlan = ai.frame + 30 * SECOND;
                if (ai.frame >= nextSecondLog) {
                    nextSecondLog = ai.frame + 120 * SECOND;
                    GenericHelpers::LogUtil("[LrpcBlock] block 2 waits: no gantry of ours stands", 1);
                }
                return;
            }
            if (FollowsLolCannons() && !ExtraPending()) {
                // owner 2026-11-11: once the second lolcannon stands, the block goes up in
                // range of a third enemy start (not the two the lolcannons were sited against)
                const int have = LolCannon::Built(), want = Global::LrpcBlock::AfterLolCannons;
                if (have < want) {
                    if (ai.frame >= nextGateLog && have > 0) {
                        nextGateLog = ai.frame + 120 * SECOND;
                        GenericHelpers::LogUtil("[LrpcBlock] waiting for lolcannon " + want + " (" + have + " stand)", 1);
                    }
                    return;
                }
                if (gateOpenAt < 0) {
                    gateOpenAt = ai.frame;
                    GenericHelpers::LogUtil("[LrpcBlock] gate open: lolcannon " + want + " stands", 1);
                }
                nextPlan = ai.frame + 30 * SECOND;
                if (!ThirdStartAnchor()) return;
                if (!PlanBack()) { if (phase != CLEAR) ++startTries; return; }
                started = ai.frame;
                nextCrew = 0;
                phase = BUILD;
                Began();
                GenericHelpers::LogUtil("[LrpcBlock] program starts: " + pos[GUN].length() + " " + Def(GUN).GetName() + ", " + pos[NANO].length()
                    + " turrets, crew " + int(Global::LrpcBlock::CrewShare * 100.0f) + "% of our T1/T2 constructors; anchor " + anchorWhat, 1);
                ClaimCrew();
                return;
            }
            if (FollowsGantry() && gateOpenAt < 0) {
                const int g = OwnGantries();
                if (g < Global::LrpcBlock::AfterGantries) {
                    nextPlan = ai.frame + 30 * SECOND;
                    if (ai.frame >= nextGateLog) {
                        nextGateLog = ai.frame + 120 * SECOND;
                        GenericHelpers::LogUtil("[LrpcBlock] waiting for gantry " + Global::LrpcBlock::AfterGantries + " (" + g + " stand)", 1);
                    }
                    return;
                }
            }
            const float m = Economy::GetMinMetalIncomeLast10s(), e = Economy::GetMinEnergyIncomeLast10s();
            if (!Economy::IncomeWindowReady() || m < Global::LrpcBlock::MetalIncomeGate || e < Global::LrpcBlock::MinEnergyIncome) {
                if (ai.frame >= nextGateLog && m >= Global::LrpcBlock::MetalIncomeGate * 0.5f) {
                    nextGateLog = ai.frame + 60 * SECOND;
                    GenericHelpers::LogUtil("[LrpcBlock] waiting for the gate: metal " + int(m) + "/" + int(Global::LrpcBlock::MetalIncomeGate)
                        + ", energy " + int(e) + "/" + int(Global::LrpcBlock::MinEnergyIncome) + " (10 s minima)", 1);
                }
                return;
            }
            if (gateOpenAt < 0) {
                gateOpenAt = ai.frame;
                GenericHelpers::LogUtil("[LrpcBlock] gate open: metal " + int(m) + "/" + int(Global::LrpcBlock::MetalIncomeGate) + " metal/s", 1);
            }
            if (ai.frame < nextAnchor) return;
            nextAnchor = ai.frame + 10 * SECOND;
            if (!FindAnchor()) {
                if (ai.frame >= nextLog) {
                    nextLog = ai.frame + 60 * SECOND;
                    GenericHelpers::LogUtil("[LrpcBlock] no enemy heavy defence known yet (" + ((ai.frame - gateOpenAt) / SECOND) + " s; fallback after "
                        + Global::LrpcBlock::FallbackSeconds + " s)", 1);
                }
                return;
            }
            nextPlan = ai.frame + 30 * SECOND;
            // owner 2026-12-17: a block after the first goes distant from it (any usual anchor)
            if (!Replan()) {
                if (phase == CLEAR) ClaimCrew();
                return;
            }
            started = ai.frame;
            nextCrew = 0;
            phase = BUILD;
            Began();
            GenericHelpers::LogUtil("[LrpcBlock] program starts: block " + (blocksDone + 1) + (extraRunning ? " (before lolcannon "
                + Global::LrpcBlock::BeforeLolCannon + ")" : (secondBegun && blocksDone == 1 ? " (while a gantry stands)" : ""))
                + " at=" + (ai.frame / SECOND) + "s, " + pos[GUN].length() + " " + Def(GUN).GetName() + ", " + pos[NANO].length()
                + " turrets, crew " + int(Global::LrpcBlock::CrewShare * 100.0f) + "% of our T1/T2 constructors; anchor " + anchorWhat, 1);
            ClaimCrew();
            return;
        }
        if (phase == CLEAR) { AdvanceClear(); return; }
        ClaimCrew();
        if (ai.frame - started >= Global::LrpcBlock::GiveUpSeconds * SECOND) {
            GiveUp(Tally() + " after " + Global::LrpcBlock::GiveUpSeconds + " s");
            return;
        }
        if (phase == BUILD) {
            HoldTick();
            if (phase != BUILD) return;
            if (GunsMayStart() && !hold.Active()) { SlotTimeouts(); Resite(); }
            DispatchGuns();
            int done;
            const bool gunsDone = GroupDone(GUN, done);
            if (gunsDone && done == 0) {
                // owner 2026-12-15: one step back first (Glitters 12-15: the first site's cannons were never ordered)
                if (NothingStands() && siteMoves < Global::LrpcBlock::MaxSiteMoves) { MoveSite("no cannon could be ordered (" + Tally() + ")"); return; }
                GiveUp("no cannon could be ordered (" + Tally() + ")");
                return;
            }
            if (gunsDone) {
                int nanos, all;
                Count(NANO, nanos, all);
                GenericHelpers::LogUtil("[LrpcBlock] REPORT cannons lrpc=" + done + "/" + pos[GUN].length() + " nanos=" + nanos + "/" + pos[NANO].length()
                    + " at=" + (ai.frame / SECOND) + "s took=" + ((ai.frame - started) / SECOND) + "s metal=" + int(Economy::GetMinMetalIncomeLast10s()), 1);
                PlaceCover();
                phase = COVER;
                coverStarted = ai.frame;
                GenericHelpers::LogUtil("[LrpcBlock] cover begins: " + pos[SHIELD].length() + " shields, " + pos[PORC].length() + " heavy porc, "
                    + pos[FLAK].length() + " T2 flak, " + pos[JAM].length() + " T2 jammer towards (" + int(anchor.x) + ", " + int(anchor.z) + "); crew " + crewCount + " kept", 1);
                return;
            }
        } else if (phase == COVER) {
            bool all = true;
            for (int g = SHIELD; g <= JAM; ++g) { int d; if (!GroupDone(g, d)) all = false; }
            if (all) {
                GenericHelpers::LogUtil("[LrpcBlock] REPORT done " + Tally() + " at=" + (ai.frame / SECOND) + "s took=" + ((ai.frame - started) / SECOND)
                    + "s (cover " + ((ai.frame - coverStarted) / SECOND) + " s)", 1);
                for (int g = 0; g < GROUPS; ++g) ReleaseAll(res[g]);
                ReleaseCrew("the block stands");
                phase = DONE;
                ++blocksDone;
                if (site.x >= 0.0f) doneSites.insertLast(site);
                if (extraRunning) {
                    extraRunning = false; extraDone = true;
                    GenericHelpers::LogUtil("[LrpcBlock] REPORT block " + blocksDone + " before lolcannon " + Global::LrpcBlock::BeforeLolCannon
                        + " stands at=" + (ai.frame / SECOND) + "s, " + ((ai.frame - extraFrom) / SECOND) + " s after lolcannon "
                        + (Global::LrpcBlock::BeforeLolCannon - 1) + "'s program ended", 1);
                }
                return;
            }
        }
        if (ai.frame >= nextLog) {
            nextLog = ai.frame + 60 * SECOND;
            GenericHelpers::LogUtil("[LrpcBlock] " + (phase == BUILD ? "building" : "cover") + ": " + Tally() + ", crew " + crewCount
                + ", orders in flight " + Flying(GUN) + "+" + Flying(NANO) + "+" + (Flying(SHIELD) + Flying(PORC) + Flying(FLAK) + Flying(JAM)), 1);
        }
    }

    // Economy AiUpdateEconomy: once a second
    void Tick()
    {
        if (!On() || ai.frame < nextTick) return;
        nextTick = ai.frame + SECOND;
        LolCannonClear::IdleTick();   // owner 2026-12-18: a round's helpers back on a task
        CheckExtra();
        if (phase == DONE) {
            // owner 2026-12-14: the further block once lolcannon BeforeLolCannon-1's program ended
            if (ExtraPending() && !extraRunning) NewBlock("before lolcannon " + Global::LrpcBlock::BeforeLolCannon);
            // owner 2026-12-17: the second block once the first stands, while a gantry stands
            else if (SecondDue()) NewBlock("while a gantry stands");
            else return;
        }
        Advance();
    }
}
