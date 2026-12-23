// Edge watch (owner 2026-12-04, anti commander drop): AIR builds two T1 scout
// planes (Armada Blink armpeep, Cortex Finch corfink, Legion Noctua legfig) right
// after its opening scout, so both fly well before 3:30, and each patrols one of
// the two map edges an enemy transport uses to reach our back line.
//
// Replays of quejour's heavy transport commander drops (Proving Grounds, Kings
// Assault, Ascendancy, Forge, Baryon Tar Lake): the transport leaves the enemy
// side, flies along a side edge 100-1,100 elmos in from the border, mostly over
// water, and turns in to a back-line base. So each scout patrols a segment of a
// side edge EdgeWatchInset in from the border, from EdgeWatchFrom to EdgeWatchTo
// of the way from the enemy starts' centroid to ours (just past the middle of the
// map to beside our bases). A transport it sees is identified, and the fighter
// screen (AirScreen suspects) intercepts it over our half.
//
// One AIR per ally team runs it (the lowest team id among the AIRs). A lost scout
// is replaced after EdgeWatchRestockSeconds, at most EdgeWatchRestocks times per edge.
// A scout that sees a suspect transport (AirScreen suspects) within EdgeWatchShadowRange
// leaves its patrol and shadows it, so the fighters keep it in sight (owner 2026-12-04:
// test 1 lost contact between glimpses); it flies to where the transport should be for
// EdgeWatchShadowSeconds after the last sighting, then returns to its edge.
namespace AirEdgeWatch {
    class Edge {
        AIFloat3 a(-1, 0, -1), b(-1, 0, -1);
        int plane = -1;
        int lostAt = -1;
        int restocks = 0;
        bool routed = false;
        // a suspect transport this scout shadows (keeps in sight for the fighters)
        int shadowId = -1, shadowSeen = -1;
        AIFloat3 shadowPos(-1, 0, -1), shadowVel(0, 0, 0);
    }
    array<Edge@> edges;
    dictionary owned;                  // plane id -> edge index
    CRouteTask@ group;
    bool planned = false, elected = false;
    int nextElect = 0, nextTick = 0, nextLog = 0;

    bool Enabled() { return Global::RoleSettings::Air::EdgeWatchEnabled; }
    bool Owns(int id) { return owned.exists("" + id); }
    string Clock(int frame) { const int s = frame / SECOND; return "" + (s / 60) + ":" + (s % 60 < 10 ? "0" : "") + (s % 60); }

    bool Elect() {
        if (ai.frame < nextElect) return elected;
        nextElect = ai.frame + 10 * SECOND;
        bool lowest = true;
        array<Team::Roster::Entry@>@ airs = Team::Roster::WithRole(AiRole::AIR);
        for (uint i = 0; i < airs.length(); ++i)
            if (airs[i] !is null && airs[i].teamId != ai.teamId && airs[i].teamId < ai.teamId) lowest = false;
        if (lowest != elected) GenericHelpers::LogUtil("[AIR][EdgeWatch] " + (lowest ? "running" : "left to AIR team with lower id"), 1);
        elected = lowest;
        return elected;
    }
    bool Active() { return Enabled() && AirEconomy::Active() && Elect(); }

    // The furthest point from `from` along `dir` that stays `inset` inside the map.
    AIFloat3 ToBorder(const AIFloat3 &in from, float dx, float dz, float inset) {
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        float k = 1.0e9f;
        if (dx > 0.001f) k = AiMin(k, (w - inset - from.x) / dx);
        else if (dx < -0.001f) k = AiMin(k, (inset - from.x) / dx);
        if (dz > 0.001f) k = AiMin(k, (h - inset - from.z) / dz);
        else if (dz < -0.001f) k = AiMin(k, (inset - from.z) / dz);
        if (k > 1.0e8f || k < 0.0f) k = 0.0f;
        return AirScreen::Clamp(AIFloat3(from.x + dx * k, 0, from.z + dz * k));
    }
    void Plan() {
        if (planned) return;
        planned = true;
        array<AIFloat3> allies = Lanes::AllyStarts(), enemies = Lanes::EnemyStarts();
        if (allies.length() == 0 || enemies.length() == 0) {
            GenericHelpers::LogUtil("[AIR][EdgeWatch] no edges: allies=" + allies.length() + " enemies=" + enemies.length(), 1);
            return;
        }
        AIFloat3 A(0, 0, 0), E(0, 0, 0);
        for (uint i = 0; i < allies.length(); ++i) { A.x += allies[i].x; A.z += allies[i].z; }
        for (uint i = 0; i < enemies.length(); ++i) { E.x += enemies[i].x; E.z += enemies[i].z; }
        A.x /= allies.length(); A.z /= allies.length(); E.x /= enemies.length(); E.z /= enemies.length();
        const float ax = A.x - E.x, az = A.z - E.z, len = sqrt(ax * ax + az * az);
        if (len < 512.0f) { GenericHelpers::LogUtil("[AIR][EdgeWatch] no edges: start centroids too close", 1); return; }
        const float dx = ax / len, dz = az / len;
        const float inset = Global::RoleSettings::Air::EdgeWatchInset;
        const float from = Global::RoleSettings::Air::EdgeWatchFrom, to = Global::RoleSettings::Air::EdgeWatchTo;
        const AIFloat3 p0(E.x + ax * from, 0, E.z + az * from), p1(E.x + ax * to, 0, E.z + az * to);
        for (int s = -1; s <= 1; s += 2) {
            Edge@ e = Edge();
            // perpendicular to the enemy -> ally axis, one side each
            e.a = ToBorder(p0, -dz * s, dx * s, inset);
            e.b = ToBorder(p1, -dz * s, dx * s, inset);
            if (MapHelpers::SqDist(e.a, e.b) < 256.0f * 256.0f) continue;
            edges.insertLast(e);
            GenericHelpers::LogUtil("[AIR][EdgeWatch] edge " + (edges.length() - 1) + " patrol " + int(e.a.x) + "," + int(e.a.z)
                + " -> " + int(e.b.x) + "," + int(e.b.z), 1);
        }
    }
    bool Open(Edge@ e) {
        if (e.plane >= 0) return false;
        if (e.lostAt < 0) return true;
        return e.restocks < Global::RoleSettings::Air::EdgeWatchRestocks
            && ai.frame - e.lostAt >= Global::RoleSettings::Air::EdgeWatchRestockSeconds * SECOND;
    }
    int Needed() {
        int n = 0;
        for (uint i = 0; i < edges.length(); ++i) if (Open(edges[i])) ++n;
        return n;
    }
    // AirProduction::MakeTask, T1 plant, after the opening scout
    IUnitTask@ Produce(CCircuitUnit@ plant) {
        if (!Active() || plant is null || !UnitHelpers::IsT1AircraftPlant(plant.circuitDef.GetName())
            || Lifecycle::IsRetiring(plant) || !AirRecon::Controlled(plant)) return null;
        Plan();
        const int needed = Needed();
        if (needed <= 0) return null;
        const string side = UnitHelpers::GetSideForUnitName(plant.circuitDef.GetName());
        CCircuitDef@ def = ai.GetCircuitDef(UnitHelpers::GetT1AirScoutForSide(side));
        if (def is null || !plant.circuitDef.CanBuild(def)) return null;
        // orders without a frame, frames, and finished scouts nobody holds cover the need
        int spare = aiFactoryMgr.GetPendingRecruitCount(def);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef.GetName() != def.GetName() || Owns(u.id)) continue;
            if (u.GetBuildProgress() < 1.0f) ++spare;
        }
        if (spare >= needed) return null;
        AirRecon::Unlock(def);
        IUnitTask@ t = AirProduction::Recruit(plant, def.GetName(), AirProduction::Projected(def) + 1, "edge.watch", Task::Priority::HIGH);
        if (t !is null) GenericHelpers::LogUtil("[AIR][EdgeWatch] order def=" + def.GetName() + " plant=" + plant.id + " edgesNeeding=" + needed + " at " + Clock(ai.frame), 1);
        return t;
    }
    void EnsureGroup() {
        if (group !is null && !group.IsDead()) return;
        @group = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
        if (group is null) return;
        array<AIFloat3> route = {Global::Map::StartPos};
        group.SetAirControl(true); group.SetPatrol(true); group.SetTraversal(true, 128.0f, false); group.SetRoute(route);
        for (uint i = 0; i < edges.length(); ++i) edges[i].routed = false;
    }
    // Air_MilitaryAiMakeTask: a finished T1 scout (not the opening one) takes an open edge
    IUnitTask@ TaskFor(CCircuitUnit@ u) {
        if (!Active() || u is null || u.GetBuildProgress() < 1.0f || !AirRecon::Controlled(u)) return null;
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        if (u.circuitDef.GetName() != UnitHelpers::GetT1AirScoutForSide(side)) return null;
        if (Owns(u.id)) { EnsureGroup(); return group; }
        if (AirDropIntercept::WantsFirst(u)) return null;   // owner 2026-12-19: Legion's early drop squad before the edges
        // the opening scout is assigned first (HomeTask); -1: not yet
        const int opening = aiTerrainMgr.GetLayoutInt("air.scout.id", -1);
        if (opening == -1 || u.id == opening || AirScoutSweep::Flying(u.id)) return null;
        Plan();
        int pick = -1; float best = 1.0e30f;
        const AIFloat3 here = u.GetPos(ai.frame);
        for (uint i = 0; i < edges.length(); ++i) {
            if (!Open(edges[i])) continue;
            const float d = MapHelpers::SqDist(here, edges[i].b);
            if (d < best) { best = d; pick = int(i); }
        }
        if (pick < 0) return null;
        EnsureGroup();
        if (group is null) return null;
        Edge@ e = edges[pick];
        if (e.lostAt >= 0) ++e.restocks;
        e.plane = u.id; e.routed = false;
        owned.set("" + u.id, pick);
        AirScoutSweep::Exclude(u);
        AirProduction::home.delete("" + u.id); AirScreen::Removed(u.id);
        u.SetIdleMode(0); u.SetFireState(0);
        GenericHelpers::LogUtil("[AIR][EdgeWatch] plane=" + u.id + " edge " + pick + " at " + Clock(ai.frame), 1);
        return group;
    }
    void Route(Edge@ e, CCircuitUnit@ u) {
        if (e.routed) return;
        // nearer end first, then patrol the segment
        const AIFloat3 here = u.GetPos(ai.frame);
        array<AIFloat3> route;
        if (MapHelpers::SqDist(here, e.a) < MapHelpers::SqDist(here, e.b)) { route.insertLast(e.a); route.insertLast(e.b); }
        else { route.insertLast(e.b); route.insertLast(e.a); }
        if (group.SetUnitRoute(u, route, 128.0f)) e.routed = true;
    }
    bool Shadowed(int id, Edge@ self) {
        for (uint i = 0; i < edges.length(); ++i) if (edges[i] !is self && edges[i].shadowId == id) return true;
        return false;
    }
    bool Shadow(Edge@ e, CCircuitUnit@ u) {
        const AIFloat3 here = u.GetPos(ai.frame);
        const float range = Global::RoleSettings::Air::EdgeWatchShadowRange;
        int best = -1; float bd = range * range;
        for (int i = 0; i < aiBattle.GetSuspectAirCount(); ++i) {
            const int id = aiBattle.GetSuspectAirId(i);
            if (id == e.shadowId) { best = i; break; }
            if (Shadowed(id, e)) continue;
            const float d = MapHelpers::SqDist(here, aiBattle.GetSuspectAirPos(i));
            if (d < bd) { bd = d; best = i; }
        }
        if (best >= 0) {
            const int id = aiBattle.GetSuspectAirId(best);
            if (id != e.shadowId) {
                const AIFloat3 p = aiBattle.GetSuspectAirPos(best);
                GenericHelpers::LogUtil("[AIR][EdgeWatch] plane=" + u.id + " shadows suspect=" + id + " at " + int(p.x) + "," + int(p.z) + " " + Clock(ai.frame), 1);
            }
            e.shadowId = id; e.shadowPos = aiBattle.GetSuspectAirPos(best); e.shadowVel = aiBattle.GetSuspectAirVel(best); e.shadowSeen = ai.frame;
        }
        if (e.shadowId < 0) return false;
        const float age = float(ai.frame - e.shadowSeen) / SECOND;
        if (age > Global::RoleSettings::Air::EdgeWatchShadowSeconds) {
            GenericHelpers::LogUtil("[AIR][EdgeWatch] plane=" + u.id + " lost suspect=" + e.shadowId + ", back to edge " + Clock(ai.frame), 1);
            e.shadowId = -1; e.routed = false;
            return false;
        }
        // where it should be now, two seconds ahead
        const float t = age + 2.0f;
        const AIFloat3 at = AirScreen::Clamp(AIFloat3(e.shadowPos.x + e.shadowVel.x * t, 0, e.shadowPos.z + e.shadowVel.z * t));
        array<AIFloat3> route = {at, AirScreen::Clamp(AIFloat3(at.x + e.shadowVel.x * 2.0f, 0, at.z + e.shadowVel.z * 2.0f))};
        group.SetUnitRoute(u, route, 128.0f);
        e.routed = false;   // back to the patrol route once the shadow ends
        return true;
    }
    // Air_MilitaryAiUnitRemoved
    void Removed(CCircuitUnit@ u) {
        if (u is null || !Owns(u.id)) return;
        int index = -1; owned.get("" + u.id, index); owned.delete("" + u.id);
        if (index < 0 || index >= int(edges.length())) return;
        Edge@ e = edges[index];
        if (e.plane != u.id) return;
        e.plane = -1; e.routed = false; e.lostAt = ai.frame; e.shadowId = -1;
        const AIFloat3 at = u.GetPos(ai.frame);
        GenericHelpers::LogUtil("[AIR][EdgeWatch] lost plane=" + u.id + " edge " + index + " at " + Clock(ai.frame)
            + " x=" + int(at.x) + " z=" + int(at.z) + " restocks=" + e.restocks + "/" + Global::RoleSettings::Air::EdgeWatchRestocks, 1);
    }
    void Tick() {
        if (!Active() || ai.frame < nextTick) return;
        nextTick = ai.frame + SECOND;
        Plan();
        if (owned.getSize() == 0) return;
        EnsureGroup();
        array<string>@ keys = owned.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            int index = -1; owned.get(keys[i], index);
            if (index < 0 || index >= int(edges.length())) { owned.delete(keys[i]); continue; }
            Edge@ e = edges[index];
            if (u is null || !AirRecon::Controlled(u)) {
                owned.delete(keys[i]);
                if (e.plane == parseInt(keys[i])) { e.plane = -1; e.routed = false; e.lostAt = ai.frame; e.shadowId = -1; }
                continue;
            }
            if (group is null) continue;
            if (u.task !is group) {
                // something else took it (retreat): get it back when it is free again
                if (u.task is null || u.task.GetType() == int(Task::Type::IDLE)) aiMilitaryMgr.TransferUnit(u, group);
                e.routed = false;
                continue;
            }
            if (!Shadow(e, u)) Route(e, u);
        }
        if (ai.frame >= nextLog) {
            nextLog = ai.frame + 60 * SECOND;
            string s = "[AIR][EdgeWatch] status " + Clock(ai.frame);
            for (uint i = 0; i < edges.length(); ++i) {
                string where = "";
                CCircuitUnit@ u = edges[i].plane >= 0 ? ai.GetTeamUnit(edges[i].plane) : null;
                if (u !is null) { const AIFloat3 p = u.GetPos(ai.frame); where = " at " + int(p.x) + "," + int(p.z); }
                s += " | edge " + i + (edges[i].plane >= 0 ? " p" + edges[i].plane + where : " -") + " restocks " + edges[i].restocks;
            }
            GenericHelpers::LogUtil(s, 1);
        }
    }
    void Reset() {
        if (group !is null && !group.IsDead()) group.Abort();
        @group = null; owned.deleteAll();
        for (uint i = 0; i < edges.length(); ++i) { edges[i].plane = -1; edges[i].routed = false; edges[i].shadowId = -1; }
    }
}
