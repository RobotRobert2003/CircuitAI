// TECH gantry front clearing (owner, 2026-11-27).
#include "../../define.as"
#include "../../global.as"
#include "../../task.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../systems/construction/layout.as"
#include "../../systems/construction/reclaim_policy.as"
#include "../../systems/combat/t3_unstick.as"
#include "../../systems/team/ally_clear.as"
#include "tech_factories.as"

/******************************************************************************

GANTRY FRONT CLEAR

Played (VENGEANCE 11-27, live game): AI 8 TECH reserved its gantry cluster 7 at
(3072, 6112) at frame 40051 with the exit zone of TechFactories::PlanAhead in
front of it. AI 13 (FRONT) had a porc cluster with a Chimera (legapopupdef) there
and added an Eviscerator at (3096, 6055) at frame 54875. The gantry (28896)
finished at 35:22 and its T3s stood penned until T3Unstick, 20 s stuck per
round, reached the buildings (allied ones only from round 2 for pop-up porc).

Now, from the moment a gantry cluster is ACTIVATED (TechFactories::OpenCluster:
ahead=false, the gantry is the next one to be built), and for as long as its
gantry stands, the reserved front of the gantry is cleared:

  - the rectangle is PlanAhead's exit zone: Gap past the footprint's front
    edge, Length deep, Margin wider than the footprint on each side; once the
    gantry stands its own position and facing are used;
  - our own structures there that T3 unstick would take from round
    PopupRound (Team::AllyClear::GantryFrontKind: T1 porc and eco, T2 flak,
    pop-up porc and artillery, intel, converters, walls, metal storage,
    advanced solars, T1 energy storage; never fusions, mexes, factories or
    protected kinds, and not our own construction turrets, which a cluster
    refill would order again on their slot) get one native
    reclaim each (T3Unstick::EnqueueReclaim: TECH's bank gate is ignored as
    for a stuck T3, other energy storage is kept), and their sites leave our
    plans once gone (T3Unstick::AddCleared);
  - the allied SMRTBARbs are asked with a "gf.<team>.<slot>.<round>" key over
    the same rectangle (Team::AllyClear): each gives its own buildings there
    of the same kinds, which our builders reclaim (AllyClear::BuilderTask);
  - every PullSeconds the construction turrets in reach (the gantry's own 40)
    are pulled onto every blocker still standing, ours or given.

Rounds: every FirstRoundsSeconds for the first FastRounds, then every
SlowRoundSeconds while the gantry stands (a FRONT that builds there later is
caught too). Log [GantryFront]: each round that finds or asks something.

Cost: a round is one pass over our units (O(units)) plus one broadcast; at most
one round per active gantry per 30 s, 120 s after the first three minutes.
The pull is O(blockers) TurretsOnReclaim calls every 10 s while blockers stand.

******************************************************************************/
namespace TechGantryFront {
    class Front {
        TechFactories::Cluster@ cluster;
        int rounds = 0;
        int nextRound = 0;
        int lastPull = -100000;
        string allyKey = "";
        array<int> blockers;
        dictionary blockerUnit;   // id -> CCircuitUnit@ (identity of the round's blocker)
        array<AIFloat3> blockerAt;
        array<float> blockerHalf;
        int cleared = 0;          // own blockers gone so far
        int asked = 0;
    }
    array<Front@> fronts;
    int lastTick = -100000;

    bool On() { return Global::GantryFrontClear::Enabled && Global::AISettings::Role == AiRole::TECH; }
    string At(const AIFloat3 &in p) { return "(" + int(p.x) + "," + int(p.z) + ")"; }
    void Log(const string &in s) { GenericHelpers::LogUtil("[GantryFront] " + s, 1); }

    // The cluster's reserved front: PlanAhead's exit zone, from the standing gantry when there is one
    bool Rect(TechFactories::Cluster@ c, AIFloat3 &out centre, float &out hx, float &out hz, int &out f, AIFloat3 &out pos)
    {
        CCircuitDef@ d = ai.GetCircuitDef(c.defName);
        if (d is null) return false;
        pos = c.pos; f = c.facing;
        CCircuitUnit@ lab = TechFactories::LabAt(c);
        if (ai.IsOwnedUnit(lab)) { pos = lab.GetPos(ai.frame); f = aiTerrainMgr.GetBuildingFacing(lab); }
        if (f < 0 || f > 3) f = c.facing;
        const float depth = float(Layout::Along(d, f)) * SQUARE_SIZE;   // half the footprint along the facing
        const float halfLen = Global::GantryFrontClear::Length * 0.5f;
        centre = pos + Layout::Fwd(f) * (depth + Global::GantryFrontClear::Gap + halfLen);
        const float halfAcross = float(Layout::Across(d, f)) * SQUARE_SIZE + Global::GantryFrontClear::Margin;
        hx = ((f & 1) == 0) ? halfAcross : halfLen;
        hz = ((f & 1) == 0) ? halfLen : halfAcross;
        return true;
    }

    // An active gantry cluster: activated (no longer only reserved ground) or its gantry stands / is framed
    bool Active(TechFactories::Cluster@ c, bool &out standing)
    {
        standing = false;
        if (c is null || c.tier < 3 || !UnitHelpers::IsLandGantry(c.defName)) return false;
        CCircuitUnit@ lab = TechFactories::LabAt(c);
        standing = ai.IsOwnedUnit(lab);
        return standing || (!c.ahead && c.labRes >= 0);
    }

    Front@ FrontOf(TechFactories::Cluster@ c)
    {
        for (uint i = 0; i < fronts.length(); ++i) if (fronts[i].cluster is c) return fronts[i];
        return null;
    }

    CCircuitUnit@ Live(Front@ fr, int id)
    {
        CCircuitUnit@ b = null;
        if (!fr.blockerUnit.get("" + id, @b) || !ai.IsOwnedUnit(b)) return null;
        return b;
    }

    // The blockers of the last round that are gone leave our plans; the rest are forgotten (a new round lists anew)
    void Forget(Front@ fr)
    {
        for (uint i = 0; i < fr.blockers.length(); ++i) {
            if (Live(fr, fr.blockers[i]) !is null) continue;
            ++fr.cleared;
            T3Unstick::AddCleared(fr.blockerAt[i], fr.blockerHalf[i], "gantry front blocker " + fr.blockers[i]);
        }
        fr.blockers.resize(0); fr.blockerAt.resize(0); fr.blockerHalf.resize(0);
        fr.blockerUnit.deleteAll();
    }

    void Round(Front@ fr, bool standing)
    {
        TechFactories::Cluster@ c = fr.cluster;
        AIFloat3 centre, pos; float hx, hz; int f;
        if (!Rect(c, centre, hx, hz, f, pos)) return;
        Forget(fr);
        ++fr.rounds;
        const int timeout = int(Global::GantryFrontClear::ReclaimSeconds) * SECOND;
        string cleared = "", kept = "";
        array<Id>@ own = ai.GetOwnedUnitIds();
        for (uint i = 0; i < own.length(); ++i) {
            CCircuitUnit@ b = ai.GetTeamUnit(own[i]);
            if (!ai.IsOwnedUnit(b) || b.circuitDef.IsMobile()) continue;
            const AIFloat3 p = b.GetPos(ai.frame);
            const float rx = float(b.circuitDef.GetFootprintX()) * SQUARE_SIZE;   // half the footprint, elmos
            const float rz = float(b.circuitDef.GetFootprintZ()) * SQUARE_SIZE;
            if (abs(p.x - centre.x) >= hx + rx || abs(p.z - centre.z) >= hz + rz) continue;
            const string name = b.circuitDef.GetName();
            if (!Team::AllyClear::GantryFrontKind(name) || T3Unstick::StaysProtected(b)) { kept += " " + name; continue; }
            // our own construction turrets stay: TECH's cluster refills re-order a lost turret on its slot (a loop)
            if (UnitHelpers::IsT1Nano(name)) { kept += " " + name + "(turret)"; continue; }
            // as for a stuck T3 (T3Unstick::StartRound): TECH's bank gate does not hold it, energy storage stays
            bool gated = false;
            if (!TechReclaim::Allowed(b, "gantryfront")) {
                if (TechReclaim::IsEnergyStorage(b) && !T3Unstick::IsT1EnergyStorage(name)) { kept += " " + name; continue; }
                gated = true;
            }
            const int bid = b.id;
            IUnitTask@ t = T3Unstick::EnqueueReclaim(b, timeout, gated);
            @b = ai.GetTeamUnit(bid);   // Enqueue may dispatch callbacks: read the blocker again by id
            if (t is null || t.IsDead() || !ai.IsOwnedUnit(b)) { kept += " " + name + "(no task)"; continue; }
            if (!gated) TechReclaim::Track(b, t, "gantryfront");
            fr.blockers.insertLast(bid);
            fr.blockerUnit.set("" + bid, @b);
            fr.blockerAt.insertLast(p);
            fr.blockerHalf.insertLast(rx > rz ? rx : rz);
            cleared += " " + name + " " + bid + " " + At(p) + (gated ? "(bank full)" : "");
        }
        fr.allyKey = "gf." + ai.teamId + "." + c.labRes + "." + fr.rounds;
        const bool asked = Team::AllyClear::Hold(fr.allyKey, centre, hx, hz);
        if (asked) ++fr.asked;
        fr.lastPull = -100000;
        const bool fast = fr.rounds < Global::GantryFrontClear::FastRounds;
        fr.nextRound = ai.frame + int(fast ? Global::GantryFrontClear::FirstRoundsSeconds : Global::GantryFrontClear::SlowRoundSeconds) * SECOND;
        if (fr.rounds == 1 || cleared.length() > 0 || kept.length() > 0)
            Log(c.defName + " slot " + c.labRes + " at " + At(pos) + " facing " + f + (standing ? " (standing)" : " (activated)")
                + " round " + fr.rounds + ": front " + At(centre) + " " + int(hx * 2) + "x" + int(hz * 2)
                + " reclaiming [" + cleared + " ] kept [" + kept + " ]" + (asked ? ", allied SMRTBARbs asked" : "")
                + " | own cleared so far " + fr.cleared);
    }

    // Construction turrets in reach onto every blocker still standing: ours and the allies' gifts
    void Pull(Front@ fr)
    {
        if (ai.frame - fr.lastPull < int(Global::GantryFrontClear::PullSeconds) * SECOND) return;
        fr.lastPull = ai.frame;
        for (uint i = 0; i < fr.blockers.length(); ++i)
            if (Live(fr, fr.blockers[i]) !is null) aiBuilderMgr.TurretsOnReclaim(fr.blockers[i], Global::T3Unstick::TurretMargin, true, false);
        if (fr.allyKey.length() == 0) return;
        array<int>@ given = Team::AllyClear::Granted(fr.allyKey);
        for (uint i = 0; i < given.length(); ++i) aiBuilderMgr.TurretsOnReclaim(given[i], Global::T3Unstick::TurretMargin, true, false);
    }

    // A gantry plan's reserved front, logged once per slot when first seen (for the headless check that no
    // FRONT builds there: tools compare it with every structure's first frame). O(1) per cluster per second.
    dictionary plannedLogged;   // "slot" -> true
    void Planned(TechFactories::Cluster@ c)
    {
        if (c is null || c.tier < 3 || !c.ahead || c.labRes < 0 || !UnitHelpers::IsLandGantry(c.defName)) return;
        const string key = "" + c.labRes;
        if (plannedLogged.exists(key)) return;
        plannedLogged.set(key, true);
        AIFloat3 centre, pos; float hx, hz; int f;
        if (!Rect(c, centre, hx, hz, f, pos)) return;
        Log(c.defName + " slot " + c.labRes + " at " + At(pos) + " facing " + f + " planned: reserved front " + At(centre)
            + " " + int(hx * 2) + "x" + int(hz * 2) + " exit zone " + c.exitZone);
        Publish(c);
    }
    // Owner 2026-12-03 ("make FRONT eco placement check TECH's reserved gantry fronts"): every planned or active
    // gantry front goes to the allies as an ally path (Team::AllyPaths, the front's centre line and half width),
    // which FRONT's eco blocks, its eco pad and its T1-eco reclaim already honour; withdrawn when the cluster goes.
    // O(clusters) per second.
    array<int> publishedFronts;
    void Publish(TechFactories::Cluster@ c)
    {
        if (c is null || c.labRes < 0 || publishedFronts.find(c.labRes) >= 0) return;
        AIFloat3 centre, pos; float hx, hz; int f;
        if (!Rect(c, centre, hx, hz, f, pos)) return;
        publishedFronts.insertLast(c.labRes);
        Team::AllyPaths::PublishFront(c.labRes, centre, f, hx, hz);
    }
    void Withdraw()
    {
        for (int i = int(publishedFronts.length()) - 1; i >= 0; --i) {
            bool live = false;
            for (uint k = 0; k < TechFactories::clusters.length() && !live; ++k)
                live = TechFactories::clusters[k] !is null && TechFactories::clusters[k].labRes == publishedFronts[i];
            if (live) continue;
            Team::AllyPaths::WithdrawFront(publishedFronts[i]);
            publishedFronts.removeAt(uint(i));
        }
    }

    // Tech_MainUpdate
    void Tick()
    {
        if (!On() || ai.frame - lastTick < SECOND) return;
        lastTick = ai.frame;
        // fronts of clusters that went (relocated, abandoned, lost) are dropped
        for (int i = int(fronts.length()) - 1; i >= 0; --i) {
            bool standing;
            if (TechFactories::clusters.findByRef(fronts[i].cluster) < 0 || !Active(fronts[i].cluster, standing)) {
                Log(fronts[i].cluster.defName + " slot " + fronts[i].cluster.labRes + ": no longer active after "
                    + fronts[i].rounds + " round(s), " + fronts[i].cleared + " own blocker(s) cleared, allies asked " + fronts[i].asked + " time(s)");
                fronts.removeAt(uint(i));
            }
        }
        Withdraw();
        for (uint i = 0; i < TechFactories::clusters.length(); ++i) {
            TechFactories::Cluster@ c = TechFactories::clusters[i];
            bool standing;
            if (!Active(c, standing)) { Planned(c); continue; }
            Front@ fr = FrontOf(c);
            if (fr is null) { @fr = Front(); @fr.cluster = c; fronts.insertLast(fr); Publish(c); }
            if (ai.frame >= fr.nextRound) Round(fr, standing);
            Pull(fr);
        }
    }
}  // namespace TechGantryFront
