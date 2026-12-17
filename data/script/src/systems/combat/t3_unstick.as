// T3 unstick (owner, 2026-10-20): free a T3 unit penned in by our own T1
// porc, T1 eco, T1 construction turrets, T2 flak or T2 pop-up artillery so it
// can go to the enemy.
#include "../../define.as"
#include "../../global.as"
#include "../../task.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../team/ally_clear.as"

/******************************************************************************

T3 UNSTICK

Which units: every finished mobile ground unit we own that is not a builder
and either came out of a gantry or costs at least MinMetal (gifts included).

Stuck, either signal:
  - it has a fighter task and has stayed within StuckRadius for StuckSeconds
    (GraceSeconds after it is finished before the clock starts); the engine's
    own response to a failed move is a 256-elmo radial move, so a penned unit
    jiggles in place and never leaves the radius;
  - the engine gave up on it: after 40 failed moves CircuitAI stops the unit
    and orders it reclaimed (CircuitAI.cpp UnitMoveFailed). That reclaim is
    seen in Builder::AiTaskAdded, aborted on the next tick (AbortSelfReclaim)
    and starts a round at once.

A round: every structure of ours whose footprint lies within PenGap x round of
the unit's footprint is a candidate. Those in Global::Team::AllyClearPorc
(T1 porc), AllyClearEco (T1 eco), a T1 construction turret, ExtraClear (T2
flak, Rattlesnake / Persecutor / Eviscerator) or MexClear (our own T1 metal
extractors, owner 2026-11-12) are reclaimed:
one native reclaim each, construction turrets in reach pulled onto it
(TurretsOnReclaim), and mobile T1/T2 constructors within BuilderRange join
from Builder::AiMakeTask (BuildersPerBlocker each). Anything else in the ring
(a fusion, a factory, T2 porc) is logged and left. Allied SMRTBARbs are asked
through Team::AllyClear with the same rectangle; human allies are never asked.
Each ally reclaims its own blockers of the same lists in place (AllyReclaim,
owner 2026-12-16), with its construction turrets in reach and its builders.
Every T3 counts, ranged ones included (owner 2026-12-16).
TECH asks its reclaim gate (TechReclaim::Allowed, D-290) for each one.

When the blockers are gone or ReclaimSeconds pass the unit gets one move of
NudgeDistance toward the nearest enemy start, and its task takes over again.
Every blocker that is gone by then leaves the blueprint (owner, 2026-10-22):
its native layout slot was marked recycled when the reclaim was enqueued
(BuilderManager, D-101) and is forgotten, not restored, when it goes; its
site joins `cleared`, which TECH's script plans read through Cleared() before
putting a building back (TechWeapons slots, TechFortifications pieces,
TechForward defence orders, EcoFlak sites).
A unit that is still stuck gets another round after RetrySeconds with a wider
ring, MaxRounds in all; moving 4 x StuckRadius resets the count.

Cost: Tick every 2 s is O(T3 units); a round start walks our own units once.

******************************************************************************/
namespace T3Unstick {

    final class Hull {
        int id = -1;
        CCircuitUnit@ unit; // identity survives ID reuse; native graveyard owns lifetime
        int added = 0;
        AIFloat3 anchor;
        int anchorFrame = 0;
        AIFloat3 roundPos;       // where the last round started
        int rounds = 0;
        int squadRounds = 0;     // rounds while TECH's T3 reclaim squad is on (TechAirSquads)
        int nextRound = 0;
        int roundStart = -1;     // >= 0 while a round runs
        int lastPull = -100000;
        bool signalled = false;  // the engine tried to reclaim it
        string allyKey = "";
        array<int> blockers;
        array<AIFloat3> blockerAt;  // parallel to blockers: site and half footprint, read once gone
        array<float> blockerHalf;
        dictionary blockerUnits; // original identities belonging to this round
    }

    // Sites cleared for a T3 (parallel arrays, oldest first). Cleared() is
    // O(C), C <= MaxCleared, called once per planned slot per plan pass.
    array<AIFloat3> clearedAt;
    array<float> clearedHalf;

    void AddCleared(const AIFloat3 &in p, float half, const string &in why)
    {
        if (Cleared(p, half)) return;
        const int cap = AiMax(1, Global::T3Unstick::MaxCleared);
        while (int(clearedAt.length()) >= cap) { clearedAt.removeAt(0); clearedHalf.removeAt(0); }
        clearedAt.insertLast(p);
        clearedHalf.insertLast(half);
        GenericHelpers::LogUtil("[T3Unstick] " + why + " at (" + int(p.x) + "," + int(p.z) + ") cleared; its site leaves the plans", 1);
    }

    // True when a footprint of half size `half` at p overlaps a cleared site
    bool Cleared(const AIFloat3 &in p, float half = 0.0f)
    {
        for (uint i = 0; i < clearedAt.length(); ++i) {
            const float reach = clearedHalf[i] + half;
            if (abs(clearedAt[i].x - p.x) < reach && abs(clearedAt[i].z - p.z) < reach) return true;
        }
        return false;
    }

    // The round's blockers that are gone (reclaimed, or lost) leave the plans
    void NoteCleared(Hull@ h)
    {
        if (h is null) return;
        for (uint i = 0; i < h.blockers.length() && i < h.blockerAt.length(); ++i) {
            CCircuitUnit@ original = null;
            if (!h.blockerUnits.get("" + h.blockers[i], @original) || ai.IsOwnedUnit(original)) continue;
            AddCleared(h.blockerAt[i], h.blockerHalf[i], "blocker " + h.blockers[i]);
        }
    }

    array<Hull@> hulls;
    array<IUnitTask@> pendingAbort;
    dictionary reclaimTask;      // blocker id -> IUnitTask@
    dictionary blockerUnit;      // active blocker id -> current CCircuitUnit@
    dictionary blockerUsers;     // matching active rounds per current identity
    array<int> activeBlockers;   // every blocker of every running round
    // Blockers only TECH's T3 reclaim squad may take (owner, 2026-11-18; tech_air_squads.as): id -> 2, a
    // fusion reactor before FusionRound. Normal constructors and construction turrets skip it.
    dictionary squadOnly;
    int lastTick = -100000;

    bool Enabled() { return Global::T3Unstick::Enabled; }

    // Shared blockers can belong to several hulls. O(B) dictionary operations
    // plus the existing active-array removal; ending one round never drops the
    // other round's work or erases a new unit that reused the old blocker's ID.
    void ReleaseBlockers(Hull@ h)
    {
        if (h is null) return;
        for (uint i = 0; i < h.blockers.length(); ++i) {
            const string key = "" + h.blockers[i];
            CCircuitUnit@ original = null, current = null;
            if (!h.blockerUnits.get(key, @original) || !blockerUnit.get(key, @current) || current !is original) continue;
            int64 users = 0;   // int64: an int out-parameter is not reliable on a dictionary miss (11-18)
            if (!blockerUsers.get(key, users)) users = 0;
            if (users > 1) { blockerUsers.set(key, users - 1); continue; }
            const int index = activeBlockers.find(h.blockers[i]);
            if (index >= 0) activeBlockers.removeAt(uint(index));
            reclaimTask.delete(key);
            blockerUnit.delete(key);
            blockerUsers.delete(key);
            squadOnly.delete(key);
        }
        h.blockers.resize(0);
        h.blockerAt.resize(0);
        h.blockerHalf.resize(0);
        h.blockerUnits.deleteAll();
    }

    bool IsT3(CCircuitUnit@ u)
    {
        if (!ai.IsOwnedUnit(u)) return false;
        const CCircuitDef@ d = u.circuitDef;
        if (!d.IsMobile() || d.IsAbleToFly() || d.IsRoleAny(Unit::Role::BUILDER.mask)) return false;
        if (d.costM >= Global::T3Unstick::MinMetal) return true;
        if (u.GetProducerId() < 0) return false;
        CCircuitUnit@ producer = ai.GetTeamUnit(u.GetProducerId());
        return ai.IsOwnedUnit(producer) && UnitHelpers::IsGantryLab(producer.circuitDef.GetName());
    }

    Hull@ Find(int id)
    {
        for (uint i = 0; i < hulls.length(); ++i) if (hulls[i] !is null && hulls[i].id == id) return hulls[i];
        return null;
    }

    // Military::AiUnitAdded
    void UnitAdded(CCircuitUnit@ unit)
    {
        if (!Enabled() || !IsT3(unit)) return;
        Hull@ previous = Find(unit.id);
        if (previous !is null) {
            if (previous.unit is unit) return;
            // A recycled engine ID is a fresh hull, not a continuation of the
            // previous unit's stuck timer or pending blocker work.
            ReleaseBlockers(previous);
            const int index = hulls.findByRef(previous);
            if (index >= 0) hulls.removeAt(uint(index));
        }
        Hull h;
        h.id = unit.id;
        @h.unit = unit;
        h.added = ai.frame;
        h.anchor = unit.GetPos(ai.frame);
        h.anchorFrame = ai.frame;
        hulls.insertLast(h);
        GenericHelpers::LogUtil("[T3Unstick] watching " + unit.circuitDef.GetName() + " " + unit.id, 2);
    }

    // Builder::AiTaskAdded: the engine's "stuck, reclaim it" order for a T3
    void TaskAdded(IUnitTask@ task)
    {
        if (!Enabled() || !Global::T3Unstick::AbortSelfReclaim || task is null || task.IsDead()) return;
        IBuilderTask@ bt = cast<IBuilderTask>(task);
        if (bt is null || Task::BuildType(bt.GetBuildType()) != Task::BuildType::RECLAIM) return;
        CCircuitUnit@ target = bt.target;
        if (!ai.IsOwnedUnit(target)) return;
        Hull@ h = Find(target.id);
        if (h is null || h.unit !is target) return;
        pendingAbort.insertLast(task);
        h.signalled = true;
        GenericHelpers::LogUtil("[T3Unstick] engine ordered stuck " + target.circuitDef.GetName() + " " + target.id
            + " reclaimed; aborting that and clearing round it instead", 1);
    }

    // A blocker is one of the kinds the owner allows us to clear in this round (1-based; later rounds
    // add pop-up porc and fusions). O(list length), called once per structure in the ring.
    bool Clearable(const string &in name, int round = 1)
    {
        if (Global::Team::AllyClearPorc.find(name) >= 0 || Global::Team::AllyClearEco.find(name) >= 0
            || UnitHelpers::IsT1Nano(name) || Global::T3Unstick::ExtraClear.find(name) >= 0
            || Global::T3Unstick::MexClear.find(name) >= 0 || Global::T3Unstick::IntelClear.find(name) >= 0
            || Global::T3Unstick::ConverterClear.find(name) >= 0 || Global::T3Unstick::WallClear.find(name) >= 0
            || Global::T3Unstick::StorageClear.find(name) >= 0 || Global::T3Unstick::AdvSolarClear.find(name) >= 0
            || Global::T3Unstick::EnergyStorageT1.find(name) >= 0) return true;
        if (round >= Global::T3Unstick::PopupRound && Global::T3Unstick::PopupClear.find(name) >= 0) return true;
        return round >= Global::T3Unstick::FusionRound && UnitHelpers::IsAnyFusionReactor(name);
    }

    // ... and what TECH's T3 reclaim squad may take on top (owner, 2026-11-18): fusion reactors, all factions
    bool IsT1EnergyStorage(const string &in name) { return Global::T3Unstick::EnergyStorageT1.find(name) >= 0; }

    // One reclaim for a stuck T3 (owner, 2026-11-18). On TECH a T1 energy storage is natively
    // reclaim-protected (D-290): the protection is lifted for this Enqueue only and put back at once, so
    // no other path (watchdog, turret joins) can take one. `sanctioned`: TECH's reclaim audit (INV-201,
    // INV-209) is told this one is the owner's exception. O(1).
    IUnitTask@ EnqueueReclaim(CCircuitUnit@ b, int timeout, bool sanctioned)
    {
        if (!ai.IsOwnedUnit(b)) return null;
        const bool tech = Global::AISettings::Role == AiRole::TECH;
        const bool lift = tech && IsT1EnergyStorage(b.circuitDef.GetName()) && aiBuilderMgr.IsReclaimProtected(b.circuitDef);
        if (tech && (sanctioned || lift)) TechReclaim::Sanction(b.id);
        // owner 2026-11-29: Enqueue may dispatch callbacks (the blocker can die or change hands, a turret's own
        // task end): its def and id are read before, never through the handle after
        const int bid = b.id;
        const string name = b.circuitDef.GetName();
        CCircuitDef@ def = ai.GetCircuitDef(name);   // a non-const handle for the protection toggle
        if (def is null) return null;
        if (lift) aiBuilderMgr.SetReclaimProtected(def, false);
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH, b, timeout));
        if (lift) aiBuilderMgr.SetReclaimProtected(def, true);
        if (lift && t !is null && !t.IsDead())
            GenericHelpers::LogUtil("[T3Unstick] T1 energy storage " + name + " " + bid + " reclaimed for a stuck T3 (protection lifted for this order)", 1);
        return t;
    }
    // Protected by the native set and not the owner's T1 energy storage exception
    bool StaysProtected(CCircuitUnit@ b)
    {
        if (!aiBuilderMgr.IsReclaimProtected(b.circuitDef)) return false;
        return !(Global::AISettings::Role == AiRole::TECH && IsT1EnergyStorage(b.circuitDef.GetName()));
    }

    bool SquadClearable(const string &in name, int round = 1)
    {
        return Clearable(name, round) || UnitHelpers::IsAnyFusionReactor(name);
    }

    float HalfSize(const CCircuitDef@ d)   // half the footprint, elmos (as WallHelpers)
    {
        if (d is null) return 0.0f;
        return float(AiMax(d.GetFootprintX(), d.GetFootprintZ())) * SQUARE_SIZE * 0.5f;
    }

    void StartRound(Hull@ h, CCircuitUnit@ u, const AIFloat3 &in pos)
    {
        if (h is null || !ai.IsOwnedUnit(u) || h.unit !is u) return;
        // squad rounds past MaxRounds keep the widest normal ring
        const float ring = Global::T3Unstick::PenGap * float(AiMin(h.rounds + 1, AiMax(1, Global::T3Unstick::MaxRounds)));
        const float self = HalfSize(u.circuitDef);
        const bool tech = Global::AISettings::Role == AiRole::TECH;
        // owner, 2026-11-18: TECH maxed on metal with AI-to-AI donations paused calls the T3 reclaim squad;
        // while it is on, its wider list and no bank gate (tech_air_squads.as)
        const bool squad = tech && TechAirSquads::StuckT3(u);
        ReleaseBlockers(h);
        string kept = "", cleared = "";
        array<Id>@ own = ai.GetOwnedUnitIds();
        // D (owner, 2026-11-18): our own units parked around the stuck T3, collected in the same pass
        array<CCircuitUnit@> movers;
        const float clearSq = Global::T3Unstick::ClearMobilesRadius * Global::T3Unstick::ClearMobilesRadius;
        for (uint i = 0; i < own.length(); ++i) {
            CCircuitUnit@ b = ai.GetTeamUnit(own[i]);
            if (!ai.IsOwnedUnit(b)) continue;
            if (b.circuitDef.IsMobile()) {
                // Owner 2026-11-21 (Swirly Rock Daedalus): never push a ranged-controller hull: the
                // 500-elmo step toward the enemy walked waiting Daedalus into Annihilator reach.
                if (b !is u && int(movers.length()) < Global::T3Unstick::ClearMobilesMax && Clears(b)
                    && !b.circuitDef.IsAttrAny(Unit::Attr::RANGED.mask)
                    && b.GetPos(ai.frame).SqDistance2D(pos) <= clearSq) movers.insertLast(b);
                continue;
            }
            const AIFloat3 p = b.GetPos(ai.frame);
            const float reach = self + HalfSize(b.circuitDef) + ring;
            if (abs(p.x - pos.x) > reach || abs(p.z - pos.z) > reach) continue;
            const string name = b.circuitDef.GetName();
            int only = 0;   // 0 anyone, 2 the squad only (a fusion before FusionRound)
            const int round = h.rounds + 1;
            if (StaysProtected(b) || !(Clearable(name, round) || (squad && SquadClearable(name, round)))) {
                kept += " " + name;
                continue;
            }
            if (!Clearable(name, round)) only = 2;
            // Owner, 2026-11-18: a stuck T3's reclaims ignore TECH's bank gate (the refund may overflow);
            // energy storage is still never reclaimed. An ungated reclaim is not tracked, so the gate's
            // pause (TechReclaim::Tick) cannot abort it.
            bool gated = false;
            if (tech && !TechReclaim::Allowed(b, "t3unstick")) {
                if (TechReclaim::IsEnergyStorage(b) && !IsT1EnergyStorage(name)) { kept += " " + name; continue; }
                gated = true;
            }
            IUnitTask@ t = EnqueueReclaim(b, int(Global::T3Unstick::ReclaimSeconds) * SECOND, gated);
            if (!ai.IsOwnedUnit(u) || h.unit !is u) {
                // the T3 went during the enqueue: no untracked reclaim is left behind
                if (t !is null && !t.IsDead()) aiBuilderMgr.AbortTask(t);
                return;
            }
            if (t is null || t.IsDead() || !ai.IsOwnedUnit(b)) { kept += " " + name; continue; }
            if (tech && !gated) TechReclaim::Track(b, t, "t3unstick");
            reclaimTask.set("" + b.id, @t);
            const string key = "" + b.id;
            if (only > 0) squadOnly.set(key, int64(only));
            CCircuitUnit@ previousBlocker = null;
            int64 users = 0;
            if (blockerUnit.get(key, @previousBlocker) && previousBlocker is b && !blockerUsers.get(key, users)) users = 0;
            blockerUnit.set(key, @b);
            blockerUsers.set(key, users + 1);
            h.blockerUnits.set(key, @b);
            h.blockers.insertLast(b.id);
            h.blockerAt.insertLast(p);
            h.blockerHalf.insertLast(HalfSize(b.circuitDef));
            if (activeBlockers.find(b.id) < 0) activeBlockers.insertLast(b.id);
            cleared += " " + name + (only == 2 ? "(squad)" : "") + (gated ? "(bank full)" : "");
        }
        string moved = "";
        for (uint i = 0; i < movers.length(); ++i) {
            if (!ai.IsOwnedUnit(movers[i])) continue;
            if (Move(movers[i], movers[i].GetPos(ai.frame), Global::T3Unstick::ClearMobilesDistance)) moved += " " + movers[i].circuitDef.GetName();
        }
        if (moved.length() > 0)
            GenericHelpers::LogUtil("[T3Unstick] " + u.circuitDef.GetName() + " " + u.id + " round " + (h.rounds + 1)
                + ": moved our units out of its way [" + moved + " ]", 1);
        // ".s": the allied SMRTBARbs give fusion reactors too (AllyClear::IsSquadKey)
        h.allyKey = "t3." + u.id + "." + h.rounds + (squad ? ".s" : "");
        const bool asked = Team::AllyClear::Hold(h.allyKey, pos, self + ring, self + ring);
        h.rounds++;
        if (squad) h.squadRounds++;
        h.roundStart = ai.frame;
        h.roundPos = pos;
        h.lastPull = -100000;
        GenericHelpers::LogUtil("[T3Unstick] " + u.circuitDef.GetName() + " " + u.id + " stuck at (" + int(pos.x) + "," + int(pos.z)
            + ")" + (h.signalled ? " (engine gave up on it)" : " for " + ((ai.frame - h.anchorFrame) / SECOND) + " s")
            + (squad ? " [T3 squad " + TechAirSquads::T3SquadSize() + "]" : "")
            + ", round " + h.rounds + " ring " + int(ring) + ": reclaiming [" + cleared + " ] kept [" + kept + " ]"
            + (asked ? ", allied SMRTBARbs asked" : ""), 1);
        h.signalled = false;
    }

    bool RoundBusy(Hull@ h)
    {
        if (h is null || !ai.IsOwnedUnit(h.unit)) return false;
        if (ai.frame - h.roundStart >= int(Global::T3Unstick::ReclaimSeconds) * SECOND) return false;
        bool any = false;
        for (uint i = 0; i < h.blockers.length(); ++i) {
            CCircuitUnit@ b = null;
            if (!h.blockerUnits.get("" + h.blockers[i], @b) || !ai.IsOwnedUnit(b)) continue;
            any = true;
            int64 only = 0;
            if (!squadOnly.get("" + h.blockers[i], only)) only = 0;
            if (only != 2 && ai.frame - h.lastPull >= 10 * SECOND)
                aiBuilderMgr.TurretsOnReclaim(h.blockers[i], Global::T3Unstick::TurretMargin, true, false);
        }
        if (any && ai.frame - h.lastPull >= 10 * SECOND) h.lastPull = ai.frame;
        // the allied SMRTBARbs' answer and their given buildings (reclaimed via AllyClear::BuilderTask)
        if (Team::AllyClear::Busy(h.allyKey)) any = true;
        return any;
    }

    void EndRound(Hull@ h, CCircuitUnit@ u, const AIFloat3 &in pos)
    {
        if (h is null) return;
        NoteCleared(h);
        ReleaseBlockers(h);
        h.roundStart = -1;
        h.nextRound = ai.frame + int(Global::T3Unstick::RetrySeconds) * SECOND;
        h.anchor = pos;
        h.anchorFrame = ai.frame;
        Nudge(u, pos);
    }

    // A unit that may be moved out of a stuck T3's way: ground, not a builder or commander, not steered
    bool Clears(CCircuitUnit@ b)
    {
        const CCircuitDef@ d = b.circuitDef;
        if (d.IsAbleToFly() || d.IsRoleAny(Unit::Role::BUILDER.mask) || UnitHelpers::IsCommander(d)) return false;
        IUnitTask@ t = b.task;
        if (t !is null && (t.IsExternalControlled() || t.GetType() == int(Task::Type::PLAYER)
            || t.GetType() == int(Task::Type::RETREAT))) return false;
        return true;
    }

    void Nudge(CCircuitUnit@ u, const AIFloat3 &in pos)
    {
        if (Move(u, pos, Global::T3Unstick::NudgeDistance))
            GenericHelpers::LogUtil("[T3Unstick] " + u.circuitDef.GetName() + " " + u.id + " sent toward the front", 2);
    }

    // One move of `distance` toward the nearest enemy start. O(enemy starts).
    bool Move(CCircuitUnit@ u, const AIFloat3 &in pos, float distance)
    {
        if (!ai.IsOwnedUnit(u)) return false;
        array<AIFloat3> starts = Lanes::EnemyStarts();
        float best = 1.0e30f;
        int bi = -1;
        for (uint i = 0; i < starts.length(); ++i) {
            const float sq = pos.SqDistance2D(starts[i]);
            if (sq < best) { best = sq; bi = int(i); }
        }
        if (bi < 0) return false;
        const float dist = sqrt(best);
        AIFloat3 goal = starts[bi];
        if (dist > distance) {
            const float f = distance / dist;
            goal = AIFloat3(pos.x + (goal.x - pos.x) * f, pos.y, pos.z + (goal.z - pos.z) * f);
        }
        u.CmdMoveTo(goal);
        return true;
    }

    // Owner 2026-12-16 (Starwatcher: four of AI 10's construction turrets stood idle in reach of its Thistle
    // penning AI 8's Daedalus): an allied SMRTBARb's T3 request is answered by reclaiming our own listed
    // blockers in place (Team::AllyClear::HandleMessage), with our construction turrets in reach and our
    // mobile builders (BuilderTask), instead of giving them away. id -> frame the reclaim is given up.
    dictionary allyUntil;
    array<int> allyIds;
    dictionary allyPull;         // id -> last frame turrets were pulled on
    array<CCircuitUnit@> allyOrig;   // parallel to allyIds: the blocker as asked, its site and half size,
    array<AIFloat3> allyAt;          // so a reclaimed one leaves our plans (AddCleared) and is not rebuilt
    array<float> allyHalf;           // in the stuck ally's way

    // O(blockers) per request, one native reclaim each. Returns the names started.
    string AllyReclaim(array<CCircuitUnit@>@ blockers, const string &in key)
    {
        string started = "";
        if (blockers is null) return started;
        for (uint i = 0; i < blockers.length(); ++i) {
            CCircuitUnit@ b = blockers[i];
            if (!ai.IsOwnedUnit(b)) continue;
            const string k = "" + b.id;
            IUnitTask@ live = null;
            if (!(reclaimTask.get(k, @live) && Team::AllyClear::LiveReclaim(live, b))) {
                const int bid = b.id;
                const string name = b.circuitDef.GetName();
                IUnitTask@ t = EnqueueReclaim(b, int(Global::T3Unstick::ReclaimSeconds) * SECOND, true);
                if (t is null || t.IsDead() || !ai.IsOwnedUnit(b)) continue;
                reclaimTask.set(k, @t);
                started += " " + name + " " + bid;
            }
            blockerUnit.set(k, @b);
            if (activeBlockers.find(b.id) < 0) activeBlockers.insertLast(b.id);
            if (allyIds.find(b.id) < 0) {
                allyIds.insertLast(b.id); allyOrig.insertLast(b);
                allyAt.insertLast(b.GetPos(ai.frame)); allyHalf.insertLast(HalfSize(b.circuitDef));
            }
            allyUntil.set(k, int64(ai.frame + int(Global::T3Unstick::ReclaimSeconds) * SECOND));
            allyPull.set(k, int64(-100000));
        }
        return started;
    }

    // Every 2 s: turrets in reach join each in-place reclaim (every 10 s), expired or gone ones leave. O(ally blockers).
    void AllyTick()
    {
        for (int i = int(allyIds.length()) - 1; i >= 0; --i) {
            const string k = "" + allyIds[i];
            int64 until = 0, pulled = 0;
            if (!allyUntil.get(k, until)) until = 0;
            CCircuitUnit@ b = null;
            const bool alive = blockerUnit.get(k, @b) && ai.IsOwnedUnit(b) && b.id == allyIds[i];
            if (!alive || ai.frame >= until) {
                // gone (reclaimed or lost) -> its site leaves our plans, as NoteCleared does for our own rounds
                if (!ai.IsOwnedUnit(allyOrig[i])) AddCleared(allyAt[i], allyHalf[i], "ally blocker " + allyIds[i]);
                if (!blockerUsers.exists(k)) {   // not also a blocker of one of our own rounds
                    const int index = activeBlockers.find(allyIds[i]);
                    if (index >= 0) activeBlockers.removeAt(uint(index));
                    IUnitTask@ t = null;
                    if (alive && reclaimTask.get(k, @t) && Team::AllyClear::LiveReclaim(t, b)) aiBuilderMgr.AbortTask(t);
                    reclaimTask.delete(k);
                    blockerUnit.delete(k);
                }
                allyUntil.delete(k); allyPull.delete(k);
                allyIds.removeAt(uint(i)); allyOrig.removeAt(uint(i)); allyAt.removeAt(uint(i)); allyHalf.removeAt(uint(i));
                continue;
            }
            if (!allyPull.get(k, pulled)) pulled = -100000;
            if (ai.frame - int(pulled) >= 10 * SECOND) {
                aiBuilderMgr.TurretsOnReclaim(allyIds[i], Global::T3Unstick::TurretMargin, true, false);
                allyPull.set(k, int64(ai.frame));
            }
        }
    }

    // Main::AiUpdate (every 30 frames); self-limited to every 2 s
    void Tick()
    {
        if (!Enabled()) return;
        array<IUnitTask@> abortNow = pendingAbort;
        pendingAbort.resize(0); // callbacks may enqueue next-tick work
        for (uint i = 0; i < abortNow.length(); ++i)
            if (abortNow[i] !is null && !abortNow[i].IsDead()) aiBuilderMgr.AbortTask(abortNow[i]);
        if (ai.frame < lastTick + 2 * SECOND) return;
        lastTick = ai.frame;
        AllyTick();
        const float stuckSq = Global::T3Unstick::StuckRadius * Global::T3Unstick::StuckRadius;
        for (int i = int(hulls.length()) - 1; i >= 0; --i) {
            Hull@ h = hulls[i];
            if (h is null) { hulls.removeAt(uint(i)); continue; }
            CCircuitUnit@ u = h.unit;
            if (!ai.IsOwnedUnit(u)) {
                NoteCleared(h);
                ReleaseBlockers(h);
                hulls.removeAt(uint(i));
                continue;
            }
            const AIFloat3 pos = u.GetPos(ai.frame);
            if (h.roundStart >= 0) {
                if (!RoundBusy(h)) EndRound(h, u, pos);
                continue;
            }
            if (pos.SqDistance2D(h.anchor) > stuckSq) {
                if (h.rounds > 0 && pos.SqDistance2D(h.roundPos) > 16.0f * stuckSq) { h.rounds = 0; h.squadRounds = 0; }
                h.anchor = pos;
                h.anchorFrame = ai.frame;
                continue;
            }
            // a held heavy wave member waits at its rally on purpose (owner 2026-12-12); its 20 s starts at launch
            if (HeavyWave::Holds(u)) { h.anchorFrame = ai.frame; continue; }
            if (ai.frame < h.added + int(Global::T3Unstick::GraceSeconds) * SECOND) { h.anchorFrame = ai.frame; continue; }
            if (ai.frame < h.nextRound) continue;
            if (h.rounds >= Global::T3Unstick::MaxRounds) {
                // the T3 reclaim squad keeps trying (owner, 2026-11-18): it may still be on its way or being built
                if (Global::AISettings::Role != AiRole::TECH || !TechAirSquads::StuckT3(u)
                    || h.squadRounds >= Global::RoleSettings::Tech::T3SquadMaxRounds) continue;
            }
            if (!h.signalled) {
                const bool fighting = u.task !is null && u.task.GetType() == Task::Type::FIGHTER;
                if (!fighting) { h.anchorFrame = ai.frame; continue; }
                // Owner 2026-12-16 (Starwatcher Daedalus 12242): every T3 counts, whatever its attributes. The
                // 11-21 rule (a ranged hull stuck only within 400 of its own factory) let a Daedalus penned 400
                // from its gantry drop out after one round.
                // Owner 2026-12-16 (Proving Grounds retest): a T3 that has fired in the last EngagedSeconds is fighting,
                // not penned. Scripts cannot read a unit's last shot, so: an enemy seen (LOS, radar or within
                // EngagedSeconds) inside its weapon reach. A T3 group holding at the front made allies reclaim ~60
                // of their front porc without this.
                if (Global::T3Unstick::EngagedSeconds > 0.0f
                    && aiBattle.KnownEnemyNear(pos, u.circuitDef.GetMaxRange() + Global::T3Unstick::EngagedMargin,
                                               Global::T3Unstick::EngagedSeconds)) { h.anchorFrame = ai.frame; continue; }
                if (ai.frame - h.anchorFrame < int(Global::T3Unstick::StuckSeconds) * SECOND) continue;
            }
            StartRound(h, u, pos);
        }
    }

    // Builder::AiMakeTask: a mobile T1/T2 constructor near a blocker reclaims it
    IUnitTask@ BuilderTask(CCircuitUnit@ u)
    {
        if (!Enabled() || activeBlockers.length() == 0 || !ai.IsOwnedUnit(u)) return null;
        if (!u.circuitDef.IsMobile() || UnitHelpers::IsCommander(u.circuitDef)) return null;
        IBuilderTask@ current = u.task is null ? null : cast<IBuilderTask>(u.task);
        if (current !is null && Task::BuildType(current.GetBuildType()) < Task::BuildType::REPAIR) return null;
        const AIFloat3 upos = u.GetPos(ai.frame);
        const float rangeSq = Global::T3Unstick::BuilderRange * Global::T3Unstick::BuilderRange;
        CCircuitUnit@ best = null;
        float bestSq = rangeSq;
        for (uint i = 0; i < activeBlockers.length(); ++i) {
            CCircuitUnit@ b = null;
            if (!blockerUnit.get("" + activeBlockers[i], @b) || !ai.IsOwnedUnit(b) || b is u) continue;
            if (squadOnly.exists("" + b.id)) continue;   // TECH's T3 reclaim squad only (tech_air_squads.as)
            const AIFloat3 bpos = b.GetPos(ai.frame);
            const float sq = upos.SqDistance2D(bpos);
            if (sq > bestSq) continue;
            IUnitTask@ live = null;
            if (reclaimTask.get("" + b.id, @live) && Team::AllyClear::LiveReclaim(live, b)
                && int(live.GetUnits().length()) >= Global::T3Unstick::BuildersPerBlocker) continue;
            if (!aiTerrainMgr.CanReachAt(u, bpos, u.circuitDef.GetBuildDistance())) continue;
            bestSq = sq;
            @best = b;
        }
        if (best is null) return null;
        IUnitTask@ live = null;
        if (reclaimTask.get("" + best.id, @live) && Team::AllyClear::LiveReclaim(live, best)) return live;
        // owner, 2026-11-18: past TECH's bank gate (energy storage excepted); tracked only when the gate admits it
        bool track = false;
        if (Global::AISettings::Role == AiRole::TECH) {
            if (TechReclaim::IsEnergyStorage(best) && !IsT1EnergyStorage(best.circuitDef.GetName())) return null;
            if (StaysProtected(best)) return null;
            track = TechReclaim::Allowed(best, "t3unstick");
        }
        IUnitTask@ t = EnqueueReclaim(best, int(Global::T3Unstick::ReclaimSeconds) * SECOND, !track);
        if (t is null || t.IsDead()) return null;
        if (!ai.IsOwnedUnit(best)) { aiBuilderMgr.AbortTask(t); return null; }   // the blocker went (or was given away) meanwhile
        if (track) TechReclaim::Track(best, t, "t3unstick");
        reclaimTask.set("" + best.id, @t);
        blockerUnit.set("" + best.id, @best);
        // the task is recorded either way: if this builder went, others join it
        return ai.IsOwnedUnit(u) ? t : null;
    }
    // TECH's T3 reclaim squad member (tech_air_squads.as): the nearest running blocker with fewer than
    // T3SquadPerBlocker on its reclaim, any kind (squad-only included), past TECH's bank gate; then a
    // building an allied SMRTBARb gave us for a T3. Null: nothing to reclaim.
    IUnitTask@ SquadTask(CCircuitUnit@ u)
    {
        if (!Enabled() || !ai.IsOwnedUnit(u)) return null;
        const int cap = AiMax(1, Global::RoleSettings::Tech::T3SquadPerBlocker);
        const AIFloat3 upos = u.GetPos(ai.frame);
        CCircuitUnit@ best = null;
        float bestSq = 1.0e30f;
        for (uint i = 0; i < activeBlockers.length(); ++i) {
            CCircuitUnit@ b = null;
            if (!blockerUnit.get("" + activeBlockers[i], @b) || !ai.IsOwnedUnit(b) || b is u) continue;
            IUnitTask@ live = null;
            if (reclaimTask.get("" + b.id, @live) && Team::AllyClear::LiveReclaim(live, b)) {
                if (live is u.task) return live;   // already on it
                if (int(live.GetUnits().length()) >= cap) continue;
            }
            const float sq = upos.SqDistance2D(b.GetPos(ai.frame));
            if (sq < bestSq) { bestSq = sq; @best = b; }
        }
        if (best !is null) {
            IUnitTask@ live = null;
            if (reclaimTask.get("" + best.id, @live) && Team::AllyClear::LiveReclaim(live, best)) return live;
            if (StaysProtected(best) || (TechReclaim::IsEnergyStorage(best) && !IsT1EnergyStorage(best.circuitDef.GetName()))) return null;
            IUnitTask@ t = EnqueueReclaim(best, int(Global::T3Unstick::ReclaimSeconds) * SECOND, true);
            if (t is null || t.IsDead()) return null;
            if (!ai.IsOwnedUnit(best)) { aiBuilderMgr.AbortTask(t); return null; }
            reclaimTask.set("" + best.id, @t);
            blockerUnit.set("" + best.id, @best);
            return ai.IsOwnedUnit(u) ? t : null;
        }
        return Team::AllyClear::SquadTask(u, cap);
    }
}  // namespace T3Unstick
