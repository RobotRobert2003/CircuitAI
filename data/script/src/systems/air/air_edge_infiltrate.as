// Edge infiltration scouts (owner 2026-12-05, pre-nuke scouting): besides the nuke
// wave (AirScoutSweep), AIR builds EdgeInfiltrateCount extra T1 scout planes (Armada
// Blink armpeep, Cortex Finch corfink, Legion Noctua legfig) while TECH's first silo is
// still being built ("nukerecon|first|prep", NukeRecon::Prep; the completion call is
// the fallback), holds them at home and sends them at TECH's half-stockpile call.
// Half of them take each side edge: they hug that edge (EdgeInfiltrateInset in from the
// border, the pair's second plane EdgeInfiltratePairStep further in) from our side to
// the enemy's back corner, cross along the back edge to its middle, then patrol the
// enemy start positions, nearest first, until lost or EdgeInfiltratePatrolSeconds have
// passed, then fly home. The wave's straight lanes cross the enemy's front line of air
// defence (headless Coastlines_Dry 12-05: Blinks lost at 50-80% of the way over known
// AA); the edges and the back of the map are where that defence is thinnest.
namespace AirEdgeInfiltrate {
    class Plane {
        int id = -1;
        int side = 0;          // -1 / +1: which side edge
        int pair = 0;          // 0 / 1: inset step within the pair
        int phase = 0;         // 0 held, 1 edge run, 2 spawn patrol, 3 home
        int leg = 0;           // next waypoint index of the edge run (logged as reached)
        int launchedAt = -1, patrolAt = -1;
        CRouteTask@ task;
        array<AIFloat3> route;
        AIFloat3 last(-1, 0, -1);
    }
    array<Plane@> planes;
    dictionary owned;          // plane id -> index in planes
    dictionary seen;           // enemy start index -> frame first seen by an infiltrator
    CRouteTask@ hold;
    bool prepared = false, launched = false;
    int prepAt = -1, nextTick = 0;

    bool Enabled() { return Global::RoleSettings::Air::EdgeInfiltrateEnabled && Global::RoleSettings::Air::EdgeInfiltrateCount > 0; }
    bool Owns(int id) { return owned.exists("" + id); }
    string Clock(int frame) { const int s = frame / SECOND; return "" + (s / 60) + ":" + (s % 60 < 10 ? "0" : "") + (s % 60); }
    int Wanted() { return launched ? 0 : AiMax(0, Global::RoleSettings::Air::EdgeInfiltrateCount - int(owned.getSize())); }

    // TECH's first silo frame stands (or, failing that call, the silo finished)
    void Prepare(const string &in why) {
        if (!Enabled() || prepared || launched) return;
        prepared = true; prepAt = ai.frame;
        GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] prepare " + Global::RoleSettings::Air::EdgeInfiltrateCount
            + " edge scouts (" + why + ") at " + Clock(ai.frame), 1);
    }
    // AirProduction::MakeTask, T1 plant: the scouts not yet ordered
    IUnitTask@ Produce(CCircuitUnit@ plant) {
        if (!Enabled() || !prepared || launched || plant is null || !AirEconomy::Active()
            || !UnitHelpers::IsT1AircraftPlant(plant.circuitDef.GetName())
            || Lifecycle::IsRetiring(plant) || !AirRecon::Controlled(plant)) return null;
        const int needed = Wanted();
        if (needed <= 0) return null;
        const string side = UnitHelpers::GetSideForUnitName(plant.circuitDef.GetName());
        CCircuitDef@ def = ai.GetCircuitDef(UnitHelpers::GetT1AirScoutForSide(side));
        if (def is null || !plant.circuitDef.CanBuild(def)) return null;
        // orders without a frame and frames still building cover the need
        int coming = aiFactoryMgr.GetPendingRecruitCount(def);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && u.circuitDef.GetName() == def.GetName() && u.GetBuildProgress() < 1.0f) ++coming;
        }
        if (coming >= needed) return null;
        AirRecon::Unlock(def);
        IUnitTask@ t = AirProduction::Recruit(plant, def.GetName(), AirProduction::Projected(def) + 1, "edge.infiltrate", Task::Priority::HIGH);
        if (t !is null) GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] order def=" + def.GetName() + " plant=" + plant.id + " still wanted=" + needed + " at " + Clock(ai.frame), 1);
        return t;
    }
    void EnsureHold() {
        if (hold !is null && !hold.IsDead()) return;
        @hold = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
        if (hold is null) return;
        array<AIFloat3> route; route.insertLast(Global::Map::StartPos);
        hold.SetAirControl(true); hold.SetPatrol(true); hold.SetTraversal(true, 128.0f, false); hold.SetRoute(route);
    }
    // Air_MilitaryAiMakeTask: a finished T1 scout (not the opening one) joins while scouts are wanted
    IUnitTask@ TaskFor(CCircuitUnit@ u) {
        if (!Enabled() || u is null || u.GetBuildProgress() < 1.0f || !AirRecon::Controlled(u)) return null;
        const string key = "" + u.id;
        if (Owns(u.id)) {
            int index = -1; owned.get(key, index);
            if (index >= 0 && index < int(planes.length()) && planes[index].task !is null && !planes[index].task.IsDead()) return planes[index].task;
            EnsureHold(); return hold;
        }
        if (!prepared || launched || Wanted() <= 0) return null;
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        if (u.circuitDef.GetName() != UnitHelpers::GetT1AirScoutForSide(side)) return null;
        const int opening = aiTerrainMgr.GetLayoutInt("air.scout.id", -1);
        if (opening == -1 || u.id == opening || AirScoutSweep::Flying(u.id) || AirEdgeWatch::Owns(u.id) || AirRadarPickets::Owns(u.id)) return null;
        EnsureHold();
        if (hold is null) return null;
        Plane@ p = Plane();
        p.id = u.id;
        const int n = int(planes.length());
        // the side with fewer live planes (2 per edge for 4); the pair's second flies further in
        int left = 0, right = 0;
        for (uint i = 0; i < planes.length(); ++i) {
            if (planes[i].phase == 4) continue;
            if (planes[i].side < 0) ++left; else ++right;
        }
        p.side = left <= right ? -1 : 1;
        p.pair = (p.side < 0 ? left : right) % 2;
        planes.insertLast(p);
        owned.set(key, n);
        AirScoutSweep::Exclude(u);
        AirProduction::home.delete(key); AirScreen::Removed(u.id);
        u.SetIdleMode(0); u.SetFireState(0);
        GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] plane=" + u.id + " held for side " + p.side + " pair " + p.pair
            + " (" + owned.getSize() + "/" + Global::RoleSettings::Air::EdgeInfiltrateCount + ") at " + Clock(ai.frame), 1);
        return hold;
    }
    // Side edge, back corner, back middle: the axis from our team's starts to the enemy's
    // (AirScoutSweep::WaveAxis); `side` picks the edge to the left or right of it.
    array<AIFloat3>@ EdgeRoute(int side, float inset) {
        array<AIFloat3>@ route = array<AIFloat3>();
        AIFloat3 ours, enemy;
        AirScoutSweep::WaveAxis(ours, enemy);
        const float ax = enemy.x - ours.x, az = enemy.z - ours.z, len = sqrt(ax * ax + az * az);
        if (len < 512.0f) return route;
        const float fx = ax / len, fz = az / len;          // towards the enemy
        const float sx = -fz * side, sz = fx * side;       // towards this side edge
        // along the side edge: level with our starts, then with points on the axis up to the enemy starts
        for (int k = 0; k <= 4; ++k) {
            const float t = float(k) / 4.0f;
            const AIFloat3 on(ours.x + ax * t, 0, ours.z + az * t);
            route.insertLast(AirEdgeWatch::ToBorder(on, sx, sz, inset));
        }
        // the back edge behind the enemy starts, its corner on this side, then its middle
        const AIFloat3 back = AirEdgeWatch::ToBorder(enemy, fx, fz, inset);
        route.insertLast(AirEdgeWatch::ToBorder(back, sx, sz, inset));
        route.insertLast(back);
        // drop points closer than 256 to the previous one (corners on axis-aligned maps)
        array<AIFloat3>@ clean = array<AIFloat3>();
        for (uint i = 0; i < route.length(); ++i)
            if (clean.isEmpty() || MapHelpers::SqDist(clean[clean.length() - 1], route[i]) > 256.0f * 256.0f) clean.insertLast(route[i]);
        return clean;
    }
    bool Fly(Plane@ p, CCircuitUnit@ u, array<AIFloat3>@ route, bool patrol) {
        if (route.length() == 0) return false;
        CRouteTask@ task = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
        if (task is null) return false;
        task.SetAirControl(true); task.SetPatrol(patrol); task.SetTraversal(true, 256.0f, false); task.SetRoute(route);
        if (!aiMilitaryMgr.TransferUnit(u, task)) { task.Abort(); return false; }
        if (p.task !is null && !p.task.IsDead() && p.task !is task) p.task.Abort();
        @p.task = task; p.route = route;
        u.SetIdleMode(0); u.SetFireState(0);
        return true;
    }
    // TECH's half-stockpile call
    void Launch() {
        if (!Enabled() || launched) return;
        if (!prepared) Prepare("half-stockpile call");
        launched = true;
        int sent = 0;
        for (uint i = 0; i < planes.length(); ++i) {
            Plane@ p = planes[i];
            CCircuitUnit@ u = ai.GetTeamUnit(p.id);
            if (u is null || p.phase != 0) continue;
            const float inset = Global::RoleSettings::Air::EdgeInfiltrateInset + Global::RoleSettings::Air::EdgeInfiltratePairStep * float(p.pair);
            array<AIFloat3>@ route = EdgeRoute(p.side, inset);
            if (!Fly(p, u, route, false)) continue;
            p.phase = 1; p.leg = 0; p.launchedAt = ai.frame;
            ++sent;
            string pts = "";
            for (uint k = 0; k < route.length(); ++k) pts += " " + int(route[k].x) + "," + int(route[k].z);
            GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] launch plane=" + p.id + " side " + p.side + " inset " + int(inset) + " route" + pts, 1);
        }
        GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] half-stockpile call: " + sent + "/" + Global::RoleSettings::Air::EdgeInfiltrateCount
            + " edge scouts sent at " + Clock(ai.frame) + (prepAt >= 0 ? " (prepared " + Clock(prepAt) + ")" : ""), 1);
        if (hold !is null && !hold.IsDead()) hold.Abort();
        @hold = null;
    }
    // the enemy starts, nearest first from `from`
    array<AIFloat3>@ SpawnTour(const AIFloat3 &in from) {
        array<AIFloat3> left = Lanes::EnemyStarts();
        array<AIFloat3>@ route = array<AIFloat3>();
        AIFloat3 at = from;
        while (!left.isEmpty()) {
            uint best = 0;
            for (uint i = 1; i < left.length(); ++i)
                if (MapHelpers::SqDist(at, left[i]) < MapHelpers::SqDist(at, left[best])) best = i;
            at = left[best]; route.insertLast(AirScreen::Clamp(at)); left.removeAt(best);
        }
        return route;
    }
    void Lost(Plane@ p, const string &in why) {
        string phase = p.phase == 0 ? "held" : p.phase == 1 ? "edge run leg " + p.leg + "/" + p.route.length() : p.phase == 2 ? "spawn patrol" : "home";
        GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] lost plane=" + p.id + " (" + why + ") in " + phase + " at x=" + int(p.last.x) + " z=" + int(p.last.z)
            + " axis=" + int(NukeScoutProbe::Progress(p.last)) + "%" + (p.launchedAt >= 0 ? " after " + (ai.frame - p.launchedAt) / SECOND + " s" : "")
            + " spawns seen " + seen.getSize() + "/" + Lanes::EnemyStarts().length(), 1);
    }
    void Removed(CCircuitUnit@ u) {
        if (u is null || !Owns(u.id)) return;
        int index = -1; owned.get("" + u.id, index);
        if (index < 0 || index >= int(planes.length())) return;
        Plane@ p = planes[index];
        p.last = u.GetPos(ai.frame);
        if (p.phase < 4) Lost(p, "destroyed");
        p.phase = 4;
        // a held plane lost before the call is replaced (owned frees its seat)
        if (!launched) owned.delete("" + u.id);
    }
    void Tick() {
        if (!Enabled() || ai.frame < nextTick) return;
        nextTick = ai.frame + SECOND;
        if (planes.length() == 0) return;
        array<AIFloat3> starts = Lanes::EnemyStarts();
        const float sight = Global::RoleSettings::Air::EdgeInfiltrateSpawnSeen;
        for (uint i = 0; i < planes.length(); ++i) {
            Plane@ p = planes[i];
            if (p.phase == 4) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(p.id);
            if (u is null) { Lost(p, "gone"); p.phase = 4; if (!launched) owned.delete("" + p.id); continue; }
            const AIFloat3 here = u.GetPos(ai.frame);
            p.last = here;
            if (p.phase == 0) {
                if (hold !is null && !hold.IsDead() && u.task !is hold && (u.task is null || u.task.GetType() == int(Task::Type::IDLE)))
                    aiMilitaryMgr.TransferUnit(u, hold);
                continue;
            }
            for (uint s = 0; s < starts.length(); ++s) {
                if (seen.exists("" + s) || MapHelpers::SqDist(here, starts[s]) > sight * sight) continue;
                seen.set("" + s, ai.frame);
                GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] plane=" + p.id + " sees enemy start " + s + " at " + int(starts[s].x) + "," + int(starts[s].z)
                    + " " + Clock(ai.frame) + " (" + seen.getSize() + "/" + starts.length() + ")", 1);
            }
            if (p.task is null || p.task.IsDead() || u.task !is p.task) {
                // something else took it (a retreat): back on its route when it is free again
                if (p.task !is null && !p.task.IsDead() && (u.task is null || u.task.GetType() == int(Task::Type::IDLE)))
                    aiMilitaryMgr.TransferUnit(u, p.task);
                continue;
            }
            if (p.phase == 1) {
                while (p.leg < int(p.route.length()) && MapHelpers::SqDist(here, p.route[p.leg]) <= 400.0f * 400.0f) {
                    GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] plane=" + p.id + " leg " + (p.leg + 1) + "/" + p.route.length()
                        + " at " + int(here.x) + "," + int(here.z) + " axis=" + int(NukeScoutProbe::Progress(here)) + "% after "
                        + (ai.frame - p.launchedAt) / SECOND + " s", 1);
                    ++p.leg;
                }
                if (p.leg >= int(p.route.length())) {
                    array<AIFloat3>@ tour = SpawnTour(here);
                    if (Fly(p, u, tour, true)) {
                        p.phase = 2; p.patrolAt = ai.frame;
                        GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] plane=" + p.id + " reached the back edge middle after "
                            + (ai.frame - p.launchedAt) / SECOND + " s: patrols " + tour.length() + " enemy starts", 1);
                    }
                }
            } else if (p.phase == 2 && ai.frame - p.patrolAt >= Global::RoleSettings::Air::EdgeInfiltratePatrolSeconds * SECOND) {
                array<AIFloat3>@ homeRoute = array<AIFloat3>(); homeRoute.insertLast(AirScreen::Clamp(Global::Map::StartPos));
                if (Fly(p, u, homeRoute, false)) {
                    p.phase = 3;
                    GenericHelpers::LogUtil("[AIR][EdgeInfiltrate] plane=" + p.id + " patrol over, home (spawns seen " + seen.getSize() + "/" + starts.length() + ")", 1);
                }
            } else if (p.phase == 3 && MapHelpers::SqDist(here, Global::Map::StartPos) <= 512.0f * 512.0f) {
                p.task.Abort(); @p.task = null; p.phase = 4;
                owned.delete("" + p.id);
                u.SetIdleMode(1); u.SetFireState(u.circuitDef.GetFireState());
            }
        }
    }
    void Reset() {
        if (hold !is null && !hold.IsDead()) hold.Abort();
        @hold = null;
        for (uint i = 0; i < planes.length(); ++i) if (planes[i].task !is null && !planes[i].task.IsDead()) planes[i].task.Abort();
        planes.resize(0); owned.deleteAll(); seen.deleteAll();
        prepared = false; launched = false; prepAt = -1;
    }
}
