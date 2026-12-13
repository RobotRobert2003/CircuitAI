// Drop intercept squad (owner 2026-12-09, anti commander drop): AIR keeps a squad of
// DropInterceptFighters T1 fighters (Armada Falcon armfig, Cortex Valiant corveng,
// Legion Noctua legfig) apart from its fighter screen, and sends it together to a point
// AHEAD of an approaching suspect transport, instead of waiting for it at our bases.
//
// Glacial Gap 2026-12-10 replay (why the screen failed): the Hephaestus (corhvytrans)
// with the human commander flew the top edge 2:40-4:25 with 3-5 Valiant escorts that
// joined it 2:32-4:00. The top edge watch scout saw it at 3:20 (x 6,700 of 14,336) and was
// shot down by an escort that second; with no radar on the edge the AI lost it until
// 4:13. The transport was only a guarded suspect within SuspectGuardRadius (3,500) of a
// start, so the screen's Valiants, sent one or two at a time to TECH's corner, met it
// ~10 s before the drop; the escorts shot six of them down, and the one kill came half a
// second after the commander was out (4:25).
//
// So: the squad is ordered right after the edge watch scouts and waits at our starts'
// centroid. Every suspect transport seen anywhere (aiBattle suspects, identified or a
// radar dot) heading our way, or on our half, is tracked; its last position and velocity
// predict it for DropInterceptTrackSeconds after the last sighting (it flies straight
// at a constant speed). Once DropInterceptLaunchMin planes are ready the squad flies to
// the lead point (where a fighter reaches the transport's predicted path first) plus
// DropInterceptAheadSeconds of its track, and attacks it outright when it is in sight
// within DropInterceptEngageRange. When the track would reach an allied start within
// DropInterceptUrgentSeconds it flies with DropInterceptUrgentMin or more. One AIR per ally team runs it (the AirEdgeWatch
// election). Lost fighters are replaced, at most DropInterceptRestocks. Log [AIR][DropIntercept].
namespace AirDropIntercept {
    class Track {
        int id = -1;
        AIFloat3 pos(-1, 0, -1), vel(0, 0, 0);
        int seen = -1;
        bool identified = false;
    }
    array<Track@> tracks;
    dictionary owned;            // plane id -> true
    CRouteTask@ group;
    int target = -1;             // track id the squad is after
    int restocks = 0;
    int nextTick = 0, nextLog = 0, lastLaunchLog = -100000;
    bool parked = false;

    bool Enabled() { return Global::RoleSettings::Air::DropInterceptEnabled && Global::RoleSettings::Air::DropInterceptFighters > 0; }
    bool Active() { return Enabled() && AirEdgeWatch::Active(); }
    bool Owns(int id) { return owned.exists("" + id); }
    string Clock(int frame) { const int s = frame / SECOND; return "" + (s / 60) + ":" + (s % 60 < 10 ? "0" : "") + (s % 60); }

    AIFloat3 AllyCentre() {
        array<AIFloat3> allies = Lanes::AllyStarts();
        AIFloat3 A(0, 0, 0);
        if (allies.length() == 0) return Global::Map::StartPos;
        for (uint i = 0; i < allies.length(); ++i) { A.x += allies[i].x; A.z += allies[i].z; }
        A.x /= allies.length(); A.z /= allies.length();
        return A;
    }
    AIFloat3 EnemyCentre() {
        array<AIFloat3> enemies = Lanes::EnemyStarts();
        AIFloat3 E(-1, 0, -1);
        if (enemies.length() == 0) return E;
        E.x = 0; E.z = 0;
        for (uint i = 0; i < enemies.length(); ++i) { E.x += enemies[i].x; E.z += enemies[i].z; }
        E.x /= enemies.length(); E.z /= enemies.length();
        return E;
    }
    bool Inside(const AIFloat3 &in p) {
        return p.x >= 0.0f && p.z >= 0.0f && p.x <= float(AiTerrainWidth()) && p.z <= float(AiTerrainHeight());
    }
    AIFloat3 Predict(Track@ t) {
        const float age = float(ai.frame - t.seen) / SECOND;
        return AIFloat3(t.pos.x + t.vel.x * age, 0, t.pos.z + t.vel.z * age);
    }

    int Live() {
        int n = 0;
        array<string>@ keys = owned.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u !is null && u.GetBuildProgress() >= 1.0f) ++n;
        }
        return n;
    }
    // AirProduction::MakeTask, T1 plant, after the edge watch scouts
    IUnitTask@ Produce(CCircuitUnit@ plant) {
        if (!Active() || plant is null || !UnitHelpers::IsT1AircraftPlant(plant.circuitDef.GetName())
            || Lifecycle::IsRetiring(plant)) return null;
        const int want = Global::RoleSettings::Air::DropInterceptFighters;
        const int have = int(owned.getSize());
        if (have >= want) return null;
        if (restocks >= Global::RoleSettings::Air::DropInterceptRestocks + want) return null;   // first fill + restocks
        const string side = UnitHelpers::GetSideForUnitName(plant.circuitDef.GetName());
        CCircuitDef@ def = ai.GetCircuitDef(AirEconomy::Fighter(false, side));
        if (def is null || !plant.circuitDef.CanBuild(def)) return null;
        // frames and orders not yet framed nobody holds cover the need
        int spare = aiFactoryMgr.GetPendingRecruitCount(def);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef.GetName() != def.GetName() || Owns(u.id)) continue;
            if (u.GetBuildProgress() < 1.0f) ++spare;
        }
        if (spare >= want - have) return null;
        IUnitTask@ t = AirProduction::Recruit(plant, def.GetName(), AirProduction::Projected(def) + 1, "drop.intercept", Task::Priority::HIGH);
        if (t !is null) GenericHelpers::LogUtil("[AIR][DropIntercept] order def=" + def.GetName() + " squad " + have + "/" + want + " at " + Clock(ai.frame), 1);
        return t;
    }
    void EnsureGroup() {
        if (group !is null && !group.IsDead()) return;
        @group = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
        if (group is null) return;
        array<AIFloat3> route = {AirScreen::Clamp(AllyCentre())};
        group.SetAirControl(true); group.SetPatrol(true); group.SetRoute(route);
        parked = true;
    }
    // Air_MilitaryAiMakeTask: a finished T1 fighter while the squad is short
    IUnitTask@ TaskFor(CCircuitUnit@ u) {
        if (!Active() || u is null || u.GetBuildProgress() < 1.0f || !AirRecon::Controlled(u)) return null;
        if (Owns(u.id)) { EnsureGroup(); return group; }
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        if (u.circuitDef.GetName() != AirEconomy::Fighter(false, side)) return null;
        if (AirEdgeWatch::Owns(u.id) || AirEdgeInfiltrate::Owns(u.id) || AirRadarPickets::Owns(u.id) || AirScoutSweep::Flying(u.id)) return null;
        if (int(owned.getSize()) >= Global::RoleSettings::Air::DropInterceptFighters) return null;
        // Legion's Noctua is also its T1 scout: never the opening scout
        if (u.id == aiTerrainMgr.GetLayoutInt("air.scout.id", -1)) return null;
        EnsureGroup();
        if (group is null) return null;
        owned.set("" + u.id, true);
        ++restocks;
        AirScoutSweep::Exclude(u);
        AirProduction::home.delete("" + u.id); AirScreen::Removed(u.id);
        u.SetIdleMode(0); u.SetFireState(2);
        GenericHelpers::LogUtil("[AIR][DropIntercept] plane=" + u.id + " joins, squad " + owned.getSize() + "/"
            + Global::RoleSettings::Air::DropInterceptFighters + " at " + Clock(ai.frame), 1);
        return group;
    }
    void Removed(CCircuitUnit@ u) {
        if (u is null || !Owns(u.id)) return;
        owned.delete("" + u.id);
        const AIFloat3 at = u.GetPos(ai.frame);
        GenericHelpers::LogUtil("[AIR][DropIntercept] lost plane=" + u.id + " at " + int(at.x) + "," + int(at.z) + " " + Clock(ai.frame)
            + ", squad " + owned.getSize(), 1);
    }

    // suspects seen now update their tracks; stale or off-map tracks go
    void Observe() {
        const AIFloat3 A = AllyCentre(), E = EnemyCentre();
        const float ax = E.x < 0 ? 0.0f : A.x - E.x, az = E.x < 0 ? 0.0f : A.z - E.z;
        for (int i = 0; i < aiBattle.GetSuspectAirCount(); ++i) {
            const int id = aiBattle.GetSuspectAirId(i);
            const AIFloat3 p = aiBattle.GetSuspectAirPos(i), v = aiBattle.GetSuspectAirVel(i);
            Track@ t = null;
            for (uint k = 0; k < tracks.length(); ++k) if (tracks[k].id == id) { @t = tracks[k]; break; }
            if (t is null) {
                // heading our way, or already on our half
                const bool toward = v.x * ax + v.z * az > 0.0f;
                const bool ours = E.x < 0 || MapHelpers::SqDist(p, A) < MapHelpers::SqDist(p, E);
                if (!toward && !ours) continue;
                @t = Track(); t.id = id; tracks.insertLast(t);
                GenericHelpers::LogUtil("[AIR][DropIntercept] track id=" + id + (aiBattle.IsSuspectAirIdentified(i) ? " identified" : " radar dot")
                    + " at " + int(p.x) + "," + int(p.z) + " vel " + int(v.x) + "," + int(v.z) + " " + Clock(ai.frame), 1);
            }
            t.pos = p; t.vel = v; t.seen = ai.frame; t.identified = aiBattle.IsSuspectAirIdentified(i);
        }
        const int keep = Global::RoleSettings::Air::DropInterceptTrackSeconds * SECOND;
        for (int k = int(tracks.length()) - 1; k >= 0; --k) {
            Track@ t = tracks[k];
            const AIFloat3 q = Predict(t);
            if (ai.frame - t.seen > keep || !Inside(q)) {
                GenericHelpers::LogUtil("[AIR][DropIntercept] track id=" + t.id + " dropped (" + (Inside(q) ? "not seen for "
                    + ((ai.frame - t.seen) / SECOND) + " s" : "off the map") + ") " + Clock(ai.frame), 1);
                if (target == t.id) target = -1;
                tracks.removeAt(k);
            }
        }
    }
    bool SeenNow(int id) {
        for (int i = 0; i < aiBattle.GetSuspectAirCount(); ++i) if (aiBattle.GetSuspectAirId(i) == id) return true;
        return false;
    }

    void Tick() {
        if (!Active() || ai.frame < nextTick) return;
        nextTick = ai.frame + Global::RoleSettings::Air::DropInterceptUpdateSeconds * SECOND;
        Observe();
        if (owned.getSize() == 0) return;
        EnsureGroup();
        if (group is null) return;
        // squad centre and slowest speed; strays come back to the group
        AIFloat3 S(0, 0, 0); int n = 0; float speed = 1.0e9f;
        array<string>@ keys = owned.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null || !AirRecon::Controlled(u)) { owned.delete(keys[i]); continue; }
            if (u.task !is group) {
                if (u.task is null || u.task.GetType() == int(Task::Type::IDLE)) aiMilitaryMgr.TransferUnit(u, group);
                continue;
            }
            const AIFloat3 p = u.GetPos(ai.frame);
            S.x += p.x; S.z += p.z; ++n; speed = AiMin(speed, u.circuitDef.GetSpeed());
        }
        if (n == 0) return;
        S.x /= n; S.z /= n;
        // the track nearest an allied start (predicted) is the one that matters
        Track@ pick = null; float bestSq = 1.0e30f;
        array<AIFloat3> allies = Lanes::AllyStarts();
        for (uint k = 0; k < tracks.length(); ++k) {
            const AIFloat3 q = Predict(tracks[k]);
            float near = 1.0e30f;
            for (uint a = 0; a < allies.length(); ++a) near = AiMin(near, MapHelpers::SqDist(q, allies[a]));
            if (tracks[k].id == target) near *= 0.64f;   // keep after the one we chase unless another is much closer
            if (near < bestSq) { bestSq = near; @pick = tracks[k]; }
        }
        // the squad is where the track says it is and does not see it: it was shot down or turned away
        if (pick !is null && !SeenNow(pick.id) && MapHelpers::SqDist(S, Predict(pick)) < 900.0f * 900.0f && ai.frame - pick.seen > 3 * SECOND) {
            GenericHelpers::LogUtil("[AIR][DropIntercept] track id=" + pick.id + " not where predicted, dropped " + Clock(ai.frame), 1);
            for (uint k = 0; k < tracks.length(); ++k) if (tracks[k] is pick) { tracks.removeAt(k); break; }
            if (target == pick.id) target = -1;
            @pick = null;
        }
        int launchMin = AiMin(Global::RoleSettings::Air::DropInterceptLaunchMin, Global::RoleSettings::Air::DropInterceptFighters);
        if (pick !is null && target == pick.id) launchMin = AiMax(2, launchMin / 2);   // launched: carry on with half
        // urgent: the track reaches an allied start soon, so fly with what is ready
        float eta = -1.0f;
        if (pick !is null) {
            const float sp = sqrt(pick.vel.x * pick.vel.x + pick.vel.z * pick.vel.z);
            if (sp > 1.0f) eta = sqrt(bestSq / (target == pick.id ? 0.64f : 1.0f)) / sp;
            if (eta >= 0.0f && eta <= float(Global::RoleSettings::Air::DropInterceptUrgentSeconds))
                launchMin = AiMin(launchMin, AiMax(1, Global::RoleSettings::Air::DropInterceptUrgentMin));
        }
        if (pick is null || n < launchMin) {
            if (pick !is null && ai.frame - lastLaunchLog >= 15 * SECOND) {
                lastLaunchLog = ai.frame;
                GenericHelpers::LogUtil("[AIR][DropIntercept] holding: " + n + " of " + launchMin + " ready for track id=" + pick.id + " eta " + int(eta) + " s " + Clock(ai.frame), 1);
            }
            if (!parked) {
                group.SetAirTarget(-1);
                array<AIFloat3> route = {AirScreen::Clamp(AllyCentre())};
                group.SetRoute(route);
                parked = true; target = -1;
                GenericHelpers::LogUtil("[AIR][DropIntercept] squad back to its post " + Clock(ai.frame), 1);
            }
            return;
        }
        // lead: the first time t a fighter from S reaches the transport's path P + V t
        const AIFloat3 P = Predict(pick), V = pick.vel;
        const float dx = P.x - S.x, dz = P.z - S.z;
        const float a = V.x * V.x + V.z * V.z - speed * speed, b = 2.0f * (dx * V.x + dz * V.z), c = dx * dx + dz * dz;
        float t = 0.0f;
        if (abs(a) > 1.0f) {
            const float disc = b * b - 4.0f * a * c;
            if (disc >= 0.0f) {
                const float r1 = (-b - sqrt(disc)) / (2.0f * a), r2 = (-b + sqrt(disc)) / (2.0f * a);
                t = (r1 > 0.0f && (r1 < r2 || r2 <= 0.0f)) ? r1 : AiMax(0.0f, r2);
            }
        }
        t = AiMin(t, 120.0f) + Global::RoleSettings::Air::DropInterceptAheadSeconds;
        const AIFloat3 aim = AirScreen::Clamp(AIFloat3(P.x + V.x * t, 0, P.z + V.z * t));
        const float range = Global::RoleSettings::Air::DropInterceptEngageRange;
        const bool attack = SeenNow(pick.id) && MapHelpers::SqDist(S, P) <= range * range;
        if (target != pick.id) {
            GenericHelpers::LogUtil("[AIR][DropIntercept] launch " + n + " planes at track id=" + pick.id + " (" + int(P.x) + "," + int(P.z)
                + ") eta " + int(eta) + " s lead " + int(t) + " s to " + int(aim.x) + "," + int(aim.z) + " from " + int(S.x) + "," + int(S.z) + " " + Clock(ai.frame), 1);
        }
        target = pick.id; parked = false;
        if (attack) group.SetAirTarget(pick.id);
        else {
            group.SetAirTarget(-1);
            array<AIFloat3> route = {aim, AirScreen::Clamp(AIFloat3(aim.x + V.x * 3.0f, 0, aim.z + V.z * 3.0f))};
            group.SetRoute(route);
        }
        if (ai.frame >= nextLog) {
            nextLog = ai.frame + 10 * SECOND;
            GenericHelpers::LogUtil("[AIR][DropIntercept] chase id=" + pick.id + " " + (attack ? "attack" : "lead") + " squad " + n + " at " + int(S.x) + ","
                + int(S.z) + " target~" + int(P.x) + "," + int(P.z) + " seen " + ((ai.frame - pick.seen) / SECOND) + " s ago " + Clock(ai.frame), 1);
        }
    }
    void Reset() {
        if (group !is null && !group.IsDead()) group.Abort();
        @group = null; owned.deleteAll(); tracks.resize(0); target = -1; restocks = 0; parked = false;
    }
}
