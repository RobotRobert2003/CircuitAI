// FRONT edge AA (owner 2026-12-09, anti commander drop): the FRONT nearest each map
// edge builds two T1 AA turrets (Armada Nettle armrl, Cortex Thistle corrl, Legion
// Bramble legrl; on water the floating ones, Naval Nettle armfrt, Slingshot corfrt,
// Polybolos legfrl) close enough to that edge that their range covers it.
//
// Glacial Gap 2026-12-10 replay: a Hephaestus (corhvytrans) framed 1:34, finished 2:06,
// loaded its commander 2:10 and flew along the top edge 14-290 elmos in from the border
// (speed 100, ~130 above the ground) from 2:40 to 4:25, then dropped it in the AI TECH's
// top-right corner, where it built a Thistle and Bot Labs. Earlier drops (quejour,
// air_edge_watch.as) landed 5:20-8:40, also after hugging an edge.
//
// Edges: the four map borders, except those nearer the enemy starts than ours (the
// enemy's back edge). Each edge goes to our ally team's FRONT whose start is nearest to
// it (ties: lower team id), if that start is within EdgeAAMaxDistance of it. The two
// sites are its start projected onto the edge, EdgeAAInset in from the border and
// EdgeAASpacing apart along it, so both fire at a transport together (range 765, air
// sight 700). A wet site walks inland for a dry spot up to EdgeAAMaxInset, else it is a
// floating turret; a site no constructor can reach walks inland the same way.
//
// When/who: from EdgeAAOrderSeconds (2:30) a tick every EdgeAATickSeconds gives the next
// open site to the nearest free T1 constructor (never the commander, nor the held energy
// / converter seats); after EdgeAAForceSeconds any one not on a framed build, factory or
// nano. One order at a time. A lost turret is rebuilt after EdgeAARebuildSeconds, at most
// EdgeAARebuilds times. Log [FRONT][EdgeAA].
namespace FrontEdgeAA {
    class Site {
        AIFloat3 pos(-1, 0, -1);
        float nx = 0.0f, nz = 0.0f;   // outward normal of its edge
        float inset = 0.0f;
        float baseAlong = 0.0f;       // its planned spot along the edge
        float baseInset = 0.0f;
        int tries = 0;
        string edge;
        bool water = false;
        bool standing = false;        // a T1 AA of ours stands (or is framed) here
        bool everStood = false;
        bool dropped = false;
        int lostAt = -1;
        int restAt = 0;               // no order here before this frame (an order died unbuilt)
    }
    array<Site@> sites;
    bool planned = false;
    int rebuilds = 0;
    IUnitTask@ pending = null;
    int pendingSite = -1, pendingFrame = 0, nextOrder = 0, nextScan = 0, nextTick = 0, nextLog = -100000;

    void Reset() {
        sites.resize(0); planned = false; rebuilds = 0;
        @pending = null; pendingSite = -1; pendingFrame = 0; nextOrder = 0; nextScan = 0; nextTick = 0; nextLog = -100000;
    }
    bool Enabled() { return Global::AISettings::Role == AiRole::FRONT && Global::RoleSettings::Front::EdgeAA; }
    string Clock(int frame) { const int s = frame / SECOND; return "" + (s / 60) + ":" + (s % 60 < 10 ? "0" : "") + (s % 60); }
    bool IsT1AA(const string &in n) {
        return n == "armrl" || n == "corrl" || n == "legrl" || n == "armfrt" || n == "corfrt" || n == "legfrl";
    }
    // distance from p to edge e (0 left x=0, 1 right x=w, 2 top z=0, 3 bottom z=h)
    float EdgeDist(const AIFloat3 &in p, int e) {
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        if (e == 0) return p.x;
        if (e == 1) return w - p.x;
        if (e == 2) return p.z;
        return h - p.z;
    }
    float Mean(const array<AIFloat3> &in pts, int e) {
        float s = 0.0f;
        for (uint i = 0; i < pts.length(); ++i) s += EdgeDist(pts[i], e);
        return pts.length() == 0 ? 1.0e9f : s / float(pts.length());
    }
    // a point of edge e: `along` the edge (x for top/bottom, z for left/right), `inset` in from it
    AIFloat3 OnEdge(int e, float along, float inset) {
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight()), m = 64.0f;
        if (e == 0) return AIFloat3(inset, 0, AiMax(m, AiMin(h - m, along)));
        if (e == 1) return AIFloat3(w - inset, 0, AiMax(m, AiMin(h - m, along)));
        if (e == 2) return AIFloat3(AiMax(m, AiMin(w - m, along)), 0, inset);
        return AIFloat3(AiMax(m, AiMin(w - m, along)), 0, h - inset);
    }
    // site placed `from` inset or deeper: the first dry spot up to EdgeAAMaxInset, else the first (water)
    bool Place(Site@ s, int e, float along, float from) {
        const float reach = AiMax(Global::RoleSettings::Front::EdgeAAInset, Global::RoleSettings::Front::EdgeAAMaxInset);
        if (from > reach) return false;
        for (float ins = from; ins <= reach; ins += 48.0f) {
            const AIFloat3 p = OnEdge(e, along, ins);
            if (aiTerrainMgr.GetOriginalElevation(p) > 0.0f) { s.pos = p; s.inset = ins; s.water = false; return true; }
        }
        s.pos = OnEdge(e, along, from); s.inset = from; s.water = true;
        return true;
    }

    void Plan() {
        if (planned) return;
        planned = true;
        const array<string> names = {"left", "right", "top", "bottom"};
        array<AIFloat3> allies = Lanes::AllyStarts(), enemies = Lanes::EnemyStarts();
        const AIFloat3 me = Global::Map::StartPos;
        array<Team::Roster::Entry@>@ fronts = Team::Roster::WithRole(AiRole::FRONT);
        const float half = Global::RoleSettings::Front::EdgeAASpacing * 0.5f;
        for (int e = 0; e < 4; ++e) {
            const float ours = Mean(allies, e), theirs = Mean(enemies, e);
            if (enemies.length() > 0 && theirs < ours) continue;   // the enemy's back edge
            const float mine = EdgeDist(me, e);
            string beatenBy = "";
            for (uint i = 0; i < fronts.length() && beatenBy.isEmpty(); ++i) {
                if (fronts[i] is null || fronts[i].teamId == ai.teamId) continue;
                const float k = EdgeDist(fronts[i].startPos, e);
                if (k < mine - 1.0f || (abs(k - mine) <= 1.0f && fronts[i].teamId < ai.teamId))
                    beatenBy = "team " + fronts[i].teamId + " (" + int(k) + ")";
            }
            if (!beatenBy.isEmpty()) {
                GenericHelpers::LogUtil("[FRONT][EdgeAA] " + names[e] + " edge (" + int(mine) + " from us) left to FRONT " + beatenBy, 1);
                continue;
            }
            if (mine > Global::RoleSettings::Front::EdgeAAMaxDistance) {
                GenericHelpers::LogUtil("[FRONT][EdgeAA] " + names[e] + " edge: nearest FRONT, but " + int(mine) + " from it (max "
                    + int(Global::RoleSettings::Front::EdgeAAMaxDistance) + ")", 1);
                continue;
            }
            const float centre = (e < 2) ? me.z : me.x;
            for (int j = -1; j <= 1; j += 2) {
                Site@ s = Site();
                s.edge = names[e];
                s.nx = (e == 0) ? -1.0f : (e == 1 ? 1.0f : 0.0f);
                s.nz = (e == 2) ? -1.0f : (e == 3 ? 1.0f : 0.0f);
                if (!Place(s, e, centre + half * j, Global::RoleSettings::Front::EdgeAAInset)) continue;
                s.baseAlong = centre + half * j; s.baseInset = s.inset;
                sites.insertLast(s);
                GenericHelpers::LogUtil("[FRONT][EdgeAA] " + names[e] + " edge site " + (sites.length() - 1) + " at " + int(s.pos.x) + ","
                    + int(s.pos.z) + " inset " + int(s.inset) + (s.water ? " (water)" : "") + "; our start " + int(mine) + " from the edge", 1);
            }
        }
        if (sites.length() == 0) GenericHelpers::LogUtil("[FRONT][EdgeAA] no edge for us", 1);
    }
    // walk a site inland (unreachable or refused); false when it has run out of room
    // a refused or unreachable site moves: 0, +192, -192, +384, -384 along the edge, then 96 deeper and again
    bool Deeper(Site@ s) {
        const int e = (s.nx < -0.5f) ? 0 : (s.nx > 0.5f ? 1 : (s.nz < -0.5f ? 2 : 3));
        ++s.tries;
        const int k = s.tries % 5, ring = s.tries / 5;
        const float shift = float((k + 1) / 2) * 192.0f * (k % 2 == 1 ? 1.0f : -1.0f);
        if (!Place(s, e, s.baseAlong + shift, s.baseInset + 96.0f * ring)) {
            s.dropped = true;
            GenericHelpers::LogUtil("[FRONT][EdgeAA] " + s.edge + " edge site dropped after " + s.tries + " tries: nothing buildable within "
                + int(Global::RoleSettings::Front::EdgeAAMaxInset) + " of the border", 1);
            return false;
        }
        return true;
    }

    // which sites have a T1 AA of ours (finished or framed); every 5 s
    void Scan() {
        if (ai.frame < nextScan) return;
        nextScan = ai.frame + 5 * SECOND;
        array<bool> have(sites.length(), false);
        const float r = Global::RoleSettings::Front::EdgeAASiteRadius;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !IsT1AA(u.circuitDef.GetName())) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            for (uint s = 0; s < sites.length(); ++s)
                if (!have[s] && MapHelpers::SqDist(p, sites[s].pos) <= r * r) { have[s] = true; break; }
        }
        for (uint s = 0; s < sites.length(); ++s) {
            Site@ e = sites[s];
            if (have[s] && !e.standing && !e.everStood) {
                e.everStood = true;
                GenericHelpers::LogUtil("[FRONT][EdgeAA] site " + s + " has its turret at " + Clock(ai.frame), 1);
            }
            if (!have[s] && e.standing) {
                e.lostAt = ai.frame;
                GenericHelpers::LogUtil("[FRONT][EdgeAA] site " + s + " lost its turret at " + Clock(ai.frame), 1);
            }
            e.standing = have[s];
        }
    }
    bool Open(Site@ e) {
        if (e.dropped || e.standing || ai.frame < e.restAt) return false;
        if (!e.everStood) return true;
        return rebuilds < Global::RoleSettings::Front::EdgeAARebuilds
            && ai.frame - e.lostAt >= Global::RoleSettings::Front::EdgeAARebuildSeconds * SECOND;
    }
    void Held(const string &in why) {
        if (ai.frame - nextLog < 30 * SECOND) return;
        nextLog = ai.frame;
        GenericHelpers::LogUtil("[FRONT][EdgeAA] held: " + why, 1);
    }

    void TaskRemoved(IUnitTask@ task, bool done) {
        if (pending is null || task !is pending) return;
        GenericHelpers::LogUtil("[FRONT][EdgeAA] order at site " + pendingSite + " ended " + (done ? "built" : "unbuilt")
            + " after " + ((ai.frame - pendingFrame) / SECOND) + " s at " + Clock(ai.frame), 1);
        if (!done && pendingSite >= 0 && pendingSite < int(sites.length())) {
            Site@ s = sites[pendingSite];
            s.restAt = ai.frame + Global::RoleSettings::Front::EdgeAARetrySeconds * SECOND;
            Deeper(s);   // refused (no spot on the site) or timed out (no way there): try the next spot
        }
        @pending = null;
        pendingSite = -1;
        nextScan = 0;
    }

    // a builder native re-asks while it is on our order keeps it
    IUnitTask@ Work(CCircuitUnit@ u) {
        if (pending is null || pending.IsDead() || u is null) return null;
        return u.task is pending ? pending : null;
    }

    bool Usable(CCircuitUnit@ u, bool forced) {
        if (u.circuitDef is null || UnitHelpers::IsCommander(u.circuitDef) || !u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f) return false;
        const int seat = FrontConstructors::Seat(u.id);
        if (seat == FrontConstructors::ENERGY || seat == FrontConstructors::CONVERTER) return false;
        if (FrontFactoryNanos::Free(u) || FrontFactoryNanos::Takeable(u)) return true;
        if (!forced) return false;
        IBuilderTask@ b = cast<IBuilderTask>(u.task);
        if (b is null || b.IsDead()) return true;
        const Task::BuildType bt = Task::BuildType(b.GetBuildType());
        return b.target is null && bt != Task::BuildType::FACTORY && bt != Task::BuildType::NANO;
    }

    // the nearest usable constructor that can build the site's turret and reach it
    CCircuitUnit@ Pick(Site@ e, bool forced, CCircuitDef@ &out bestDef, float &out bestSq, int &out capable, int &out busy, int &out unreachable) {
        CCircuitUnit@ best = null; @bestDef = null;
        bestSq = 1.0e30f; capable = 0; busy = 0; unreachable = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || UnitHelpers::IsCommander(u.circuitDef)) continue;
            const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
            CCircuitDef@ d = ai.GetCircuitDef(e.water ? UnitHelpers::GetFloatingAALightNameForSide(side) : UnitHelpers::GetStaticAALightNameForSide(side));
            if (d is null || !u.circuitDef.CanBuild(d)) continue;
            ++capable;
            if (!Usable(u, forced)) { ++busy; continue; }
            const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), e.pos);
            if (sq >= bestSq) continue;
            if (!aiTerrainMgr.CanReachAt(u, e.pos, u.circuitDef.GetBuildDistance() + 256.0f)) { ++unreachable; continue; }
            bestSq = sq; @best = u; @bestDef = d;
        }
        return best;
    }

    int emptySince = -1;
    // Front_MainUpdate, every second
    void Tick() {
        if (!Enabled()) return;
        const int from = Global::RoleSettings::Front::EdgeAAOrderSeconds * SECOND;
        if (ai.frame < from || ai.frame < nextTick) return;
        nextTick = ai.frame + Global::RoleSettings::Front::EdgeAATickSeconds * SECOND;
        const bool forced = ai.frame >= from + Global::RoleSettings::Front::EdgeAAForceSeconds * SECOND;
        if (pending !is null && !pending.IsDead()) {    // one at a time; a constructor taken off it is replaced
            array<CCircuitUnit@>@ on = pending.GetUnits();
            if (on !is null && on.length() > 0) { emptySince = -1; return; }
            if (emptySince < 0) { emptySince = ai.frame; return; }
            if (ai.frame - emptySince < 10 * SECOND || pendingSite < 0 || pendingSite >= int(sites.length())) return;
            CCircuitDef@ d; float sq; int capable, busy, unreachable;
            CCircuitUnit@ u = Pick(sites[pendingSite], true, d, sq, capable, busy, unreachable);
            if (u is null) { Held("order at site " + pendingSite + " has no constructor: capable=" + capable + " busy=" + busy); return; }
            aiBuilderMgr.AssignTask(u, pending);
            emptySince = -1;
            GenericHelpers::LogUtil("[FRONT][EdgeAA] order at site " + pendingSite + " had no constructor; " + u.circuitDef.GetName() + " " + u.id
                + " dist=" + int(sqrt(sq)) + " at " + Clock(ai.frame), 1);
            return;
        }
        @pending = null;
        emptySince = -1;
        if (ai.frame < nextOrder) return;
        Plan();
        if (sites.length() == 0) return;
        Scan();
        int pick = -1;
        for (uint s = 0; s < sites.length() && pick < 0; ++s) if (Open(sites[s])) pick = int(s);
        if (pick < 0) return;
        Site@ e = sites[pick];
        CCircuitDef@ bestDef; float bestSq; int capable, busy, unreachable;
        CCircuitUnit@ best = Pick(e, forced, bestDef, bestSq, capable, busy, unreachable);
        if (best is null) {
            if (unreachable > 0 && unreachable == capable - busy) { Deeper(e); return; }
            Held("site " + pick + ": capable=" + capable + " busy=" + busy + " unreachable=" + unreachable + (forced ? " (forced)" : ""));
            return;
        }
        if (!bestDef.IsAvailable(ai.frame)) { Held(bestDef.GetName() + " not available"); return; }
        if (bestDef.maxThisUnit >= 0 && bestDef.maxThisUnit <= bestDef.count) bestDef.maxThisUnit = bestDef.count + 1;
        // no shake, and the site search stays on the site: with the default search (up to 1,600 elmos) the
        // turret went up hundreds of elmos away, the site never counted it and FRONT ordered another every
        // 25 s (gg4 12-10, right edge). canAutoAbort off: native's safe-reach check dropped every top-edge
        // order the moment it was assigned (gg4/si3 12-10, 'ended unbuilt after 0 s').
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH, bestDef, e.pos,
            0.0f, true, Global::RoleSettings::Front::EdgeAAOrderTimeoutSeconds * SECOND));
        if (t is null) { nextOrder = ai.frame + 10 * SECOND; Held("order refused at site " + pick); return; }
        IBuilderTask@ bt = cast<IBuilderTask>(t);
        if (bt !is null) { bt.siteRadius = AiMax(64.0f, Global::RoleSettings::Front::EdgeAASiteRadius - 64.0f); bt.canAutoAbort = false; }
        @pending = t;
        pendingSite = pick;
        pendingFrame = ai.frame;
        nextOrder = ai.frame + 2 * SECOND;
        if (e.everStood) ++rebuilds;
        aiBuilderMgr.AssignTask(best, t);
        GenericHelpers::LogUtil("[FRONT][EdgeAA] " + bestDef.GetName() + " at " + e.edge + " site " + pick + " (" + int(e.pos.x) + "," + int(e.pos.z)
            + ") by " + best.circuitDef.GetName() + " " + best.id + " dist=" + int(sqrt(bestSq)) + (forced ? " forced" : "")
            + (e.everStood ? " rebuild" : "") + " at " + Clock(ai.frame), 1);
    }
}
