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
//
// Drop alert (owner 2026-12-19). Stronghold 12-19 replay: the human's Osprey (armhvytrans) was queued at 1:13,
// loaded the commander 1:57-2:20 and set it down at mid-map at 2:57, 2,100 elmos in front of our nearest
// start. Our plant was finished at 1:48 and built scout, 2 constructors, 2 edge scouts, then the first Valiant
// (2:47). The edge scout saw the transport at 2:51; the squad held with 1 of 8. Trials on that route
// (early-push-1219 transport kit): a transport that is shot down takes the commander with it, and two
// Valiants kill an Osprey 1.3 s after reaching it, so what decides is when the fighters arrive.
//  - DropInterceptEarlyFighters of the squad follow the first constructor, ahead of the edge scouts.
//  - Before DropAlertUntilSeconds a scouted enemy T1 aircraft plant, or a heavy transport seen anywhere
//    (standing too: an unarmed aircraft that costs what a heavy transport costs), raises the alert: the
//    plant builds the squad first up to DropAlertFightersFirst (all of it while a heavy transport is
//    tracked), the squad grows to DropAlertFighters, and it patrols a forward line across the way from
//    the sighting to the allied start nearest it (DropAlertPostFraction of the way out).
//  - A seen heavy transport is a track wherever it is, also standing at its plant (its last seen place is
//    where the squad flies), and under the alert the squad flies with DropAlertLaunchMin planes plus
//    DropAlertPerEscort for every armed aircraft seen within DropAlertEscortRadius of it, at most the
//    usual DropInterceptLaunchMin.
namespace AirDropIntercept {
    class Track {
        int id = -1;
        AIFloat3 pos(-1, 0, -1), vel(0, 0, 0);
        int seen = -1;
        bool identified = false;
        bool heavy = false;      // a heavy transport seen itself (owner 2026-12-19)
        int escorts = 0;         // most armed aircraft seen near it
    }
    array<Track@> tracks;
    dictionary owned;            // plane id -> true
    CRouteTask@ group;
    int target = -1;             // track id the squad is after
    int restocks = 0;
    int nextTick = 0, nextLog = 0, lastLaunchLog = -100000;
    bool parked = false;
    // drop alert (owner 2026-12-19)
    int alertFrame = -1;             // when it was raised; -1: never
    AIFloat3 alertPos(-1, 0, -1);    // the sighting that raised it
    AIFloat3 postAt(-1, 0, -1);      // the post the parked route was issued for
    int alertLost = 0;               // planes lost under the alert
    bool alertSpent = false;         // DropAlertLossBudget is gone: the alert is over for this game
    int postUnsafeUntil = 0;         // the forward post is under fire until this frame
    bool defsReady = false;
    array<float> heavyCost;          // metal cost of each heavy transport def
    array<string> plantNames;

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
    // dictionary integers are int64: reading one into an int returned garbage (silo_antinukes 11-18)
    int SideInt(const dictionary@ table, const string &in side, int fallback) {
        if (table is null) return fallback;
        int64 v = 0;
        if (table.get(side, v)) return int(v);
        return fallback;
    }
    bool AlertWindow() {
        return Global::RoleSettings::Air::DropAlertEnabled && ai.frame < Global::RoleSettings::Air::DropAlertUntilSeconds * SECOND;
    }
    bool Alert() { return alertFrame >= 0 && !alertSpent && AlertWindow(); }
    bool HeavyTracked() {
        for (uint k = 0; k < tracks.length(); ++k) if (tracks[k].heavy) return true;
        return false;
    }
    // squad size: larger under the alert
    int Want() {
        const int base = Global::RoleSettings::Air::DropInterceptFighters;
        if (!Alert()) return base;
        return AiMax(base, SideInt(Global::RoleSettings::Air::DropAlertFighters, Global::AISettings::Side, base));
    }
    void EnsureDefs() {
        if (defsReady) return;
        defsReady = true;
        for (uint i = 0; i < Global::RoleSettings::Air::DropAlertTransportDefs.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(Global::RoleSettings::Air::DropAlertTransportDefs[i]);
            if (d !is null) heavyCost.insertLast(d.costM);
        }
        for (uint i = 0; i < Global::RoleSettings::Air::DropAlertPlantDefs.length(); ++i)
            plantNames.insertLast(Global::RoleSettings::Air::DropAlertPlantDefs[i]);
    }
    bool IsHeavyCost(float cost) {
        for (uint i = 0; i < heavyCost.length(); ++i) if (abs(cost - heavyCost[i]) < 0.5f) return true;
        return false;
    }
    bool IsPlantDef(int defId) {
        CCircuitDef@ d = ai.GetCircuitDef(defId);
        if (d is null) return false;
        return plantNames.find(d.GetName()) >= 0;
    }
    AIFloat3 NearestAllyStart(const AIFloat3 &in p) {
        array<AIFloat3> allies = Lanes::AllyStarts();
        AIFloat3 best = Global::Map::StartPos; float bestSq = 1.0e30f;
        for (uint i = 0; i < allies.length(); ++i) {
            const float sq = MapHelpers::SqDist(p, allies[i]);
            if (sq < bestSq) { bestSq = sq; best = allies[i]; }
        }
        return best;
    }
    // where the squad waits: our starts' centroid, or under the alert a line across the way the sighting
    // would come, DropAlertPostFraction out from the allied start nearest it
    array<AIFloat3> PostRoute() {
        array<AIFloat3> route;
        if (!Alert() || alertPos.x < 0.0f) { route.insertLast(AirScreen::Clamp(AllyCentre())); return route; }
        const AIFloat3 a = NearestAllyStart(alertPos);
        const float f = Global::RoleSettings::Air::DropAlertPostFraction;
        const AIFloat3 c(a.x + (alertPos.x - a.x) * f, 0, a.z + (alertPos.z - a.z) * f);
        if (PostUnderFire(c)) { route.insertLast(AirScreen::Clamp(AllyCentre())); return route; }
        const float dx = alertPos.x - a.x, dz = alertPos.z - a.z, len = sqrt(dx * dx + dz * dz);
        if (len < 1.0f) { route.insertLast(AirScreen::Clamp(c)); return route; }
        const float h = Global::RoleSettings::Air::DropAlertPostHalfWidth;
        route.insertLast(AirScreen::Clamp(AIFloat3(c.x - dz / len * h, 0, c.z + dx / len * h)));
        route.insertLast(AirScreen::Clamp(AIFloat3(c.x + dz / len * h, 0, c.z - dx / len * h)));
        return route;
    }
    // whole-game check 2026-12-20: something that shoots aircraft, seen or remembered, within
    // DropAlertPostClearRadius of the forward post: the squad waits at our starts' centroid, and stays there
    // for a minute after the last such sighting. Two O(contacts) passes per squad tick, none while it holds.
    bool PostUnderFire(const AIFloat3 &in c) {
        if (ai.frame < postUnsafeUntil) return true;
        const float r = Global::RoleSettings::Air::DropAlertPostClearRadius;
        if (r <= 0.0f) return false;
        int hit = -1; AIFloat3 at(-1, 0, -1);
        const int nc = aiBattle.GetGroundContactCount();
        for (int i = 0; i < nc && hit < 0; ++i) {
            const AIFloat3 p = aiBattle.GetGroundContactPos(i);
            if (MapHelpers::SqDist(c, p) > r * r) continue;
            CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d !is null && d.HasSurfToAir()) { hit = aiBattle.GetGroundContactDefId(i); at = p; }
        }
        const int ng = aiBattle.GetGhostCount();
        for (int i = 0; i < ng && hit < 0; ++i) {
            const AIFloat3 p = aiBattle.GetGhostPos(i);
            if (MapHelpers::SqDist(c, p) > r * r) continue;
            CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGhostDefId(i));
            if (d !is null && d.HasSurfToAir()) { hit = aiBattle.GetGhostDefId(i); at = p; }
        }
        if (hit < 0) return false;
        if (postUnsafeUntil == 0 || ai.frame - postUnsafeUntil > 30 * SECOND)
            GenericHelpers::LogUtil("[AIR][DropIntercept] forward post under fire: " + ai.GetCircuitDef(hit).GetName() + " at "
                + int(at.x) + "," + int(at.z) + "; the squad waits at home " + Clock(ai.frame), 1);
        postUnsafeUntil = ai.frame + 60 * SECOND;
        return true;
    }
    void Park() {
        array<AIFloat3> route = PostRoute();
        group.SetAirTarget(-1);
        group.SetRoute(route);
        parked = true; target = -1; postAt = route[0];
    }
    void RaiseAlert(const AIFloat3 &in at, const string &in what) {
        alertFrame = ai.frame; alertPos = at;
        array<AIFloat3> route = PostRoute();
        GenericHelpers::LogUtil("[AIR][DropIntercept] ALERT: " + what + " at " + int(at.x) + "," + int(at.z) + " " + Clock(ai.frame)
            + "; squad " + owned.getSize() + " of " + Want() + ", post " + int(route[0].x) + "," + int(route[0].z), 1);
    }
    int ArmedAirNear(const AIFloat3 &in p, float radius) {
        int n = 0;
        const int na = aiBattle.GetAirContactCount();
        for (int i = 0; i < na; ++i)
            if (aiBattle.IsAirContactArmed(i) && MapHelpers::SqDist(p, aiBattle.GetAirContactPos(i)) <= radius * radius) ++n;
        return n;
    }
    Track@ Find(int id) {
        for (uint k = 0; k < tracks.length(); ++k) if (tracks[k].id == id) return tracks[k];
        return null;
    }
    // A heavy transport's measured velocity counts only while it points within 60 degrees of the allied start
    // nearest it: at lift-off it turns on the spot (Stronghold 12-20: read as 74,7 going east at 2:20, the lead
    // point went 1,800 elmos east to the map edge and the first Valiant followed it; the Osprey flew south).
    // Otherwise it is taken as standing, so the squad flies at where it was last seen and meets it head-on.
    AIFloat3 Vel(Track@ t) {
        if (!t.heavy) return t.vel;
        const float sp = sqrt(t.vel.x * t.vel.x + t.vel.z * t.vel.z);
        if (sp < 1.0f) return AIFloat3(0, 0, 0);
        const AIFloat3 a = NearestAllyStart(t.pos);
        const float dx = a.x - t.pos.x, dz = a.z - t.pos.z, len = sqrt(dx * dx + dz * dz);
        if (len < 1.0f || (t.vel.x * dx + t.vel.z * dz) / (sp * len) >= 0.5f) return t.vel;
        return AIFloat3(0, 0, 0);
    }
    AIFloat3 Predict(Track@ t) {
        const float age = float(ai.frame - t.seen) / SECOND;
        const AIFloat3 v = Vel(t);
        return AIFloat3(t.pos.x + v.x * age, 0, t.pos.z + v.z * age);
    }

    float NearestPlaneSq(const AIFloat3 &in q) {
        float best = 1.0e30f;
        array<string>@ keys = owned.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u !is null && u.task is group) best = AiMin(best, MapHelpers::SqDist(u.GetPos(ai.frame), q));
        }
        return best;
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
    IUnitTask@ Produce(CCircuitUnit@ plant) { return ProduceUpTo(plant, Want()); }
    // AirProduction::MakeTask, T1 plant, right after the opening scout (owner 2026-12-19): the early fighters,
    // DropInterceptFightersBeforeConstructor of them before the first constructor is ordered; under the alert
    // the squad up to DropAlertFightersFirst ahead of everything, and all of it while a heavy transport is tracked
    IUnitTask@ ProduceFirst(CCircuitUnit@ plant) {
        if (!Global::RoleSettings::Air::DropAlertEnabled || !Active() || plant is null) return null;
        const string side = UnitHelpers::GetSideForUnitName(plant.circuitDef.GetName());
        int first = SideInt(Global::RoleSettings::Air::DropInterceptEarlyFighters, side, 0);
        if (Alert()) {
            first = AiMax(first, SideInt(Global::RoleSettings::Air::DropAlertFightersFirst, side, first));
            if (HeavyTracked()) first = Want();
        } else if (AirProduction::Projected(ai.GetCircuitDef(UnitHelpers::GetT1AirConstructorNameForSide(side))) < 1)
            first = AiMin(first, SideInt(Global::RoleSettings::Air::DropInterceptFightersBeforeConstructor, side, 0));
        if (first <= 0) return null;
        return ProduceUpTo(plant, AiMin(first, Want()));
    }
    IUnitTask@ ProduceUpTo(CCircuitUnit@ plant, int want) {
        if (!Active() || plant is null || !UnitHelpers::IsT1AircraftPlant(plant.circuitDef.GetName())
            || Lifecycle::IsRetiring(plant)) return null;
        const int have = int(owned.getSize());
        if (have >= want) return null;
        if (restocks >= Global::RoleSettings::Air::DropInterceptRestocks + Want()) return null;   // first fill + restocks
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
        array<AIFloat3> route = PostRoute();
        group.SetAirControl(true); group.SetPatrol(true); group.SetRoute(route);
        parked = true; postAt = route[0];
    }
    // Legion's Noctua is fighter and scout in one, and the edge watch asks for a finished one before the squad does
    // (Stronghold scripted drop 12-20: the Noctuas of 2:11 and 2:22 went to the two map edges and the squad was
    // empty when the transport was found at 2:26). Inside the alert window the squad's early planes, or under the
    // alert its first planes, come before the edge watch. O(1).
    bool WantsFirst(CCircuitUnit@ u) {
        if (!Active() || !AlertWindow() || u is null || Owns(u.id)) return false;
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        if (u.circuitDef.GetName() != AirEconomy::Fighter(false, side)) return false;
        const int opening = aiTerrainMgr.GetLayoutInt("air.scout.id", -1);
        if (opening == -1 || u.id == opening) return false;
        const int first = Alert() ? SideInt(Global::RoleSettings::Air::DropAlertFightersFirst, side, 0)
            : SideInt(Global::RoleSettings::Air::DropInterceptEarlyFighters, side, 0);
        return int(owned.getSize()) < AiMin(first, Want());
    }
    // Air_MilitaryAiMakeTask: a finished T1 fighter while the squad is short
    IUnitTask@ TaskFor(CCircuitUnit@ u) {
        if (!Active() || u is null || u.GetBuildProgress() < 1.0f || !AirRecon::Controlled(u)) return null;
        if (Owns(u.id)) { EnsureGroup(); return group; }
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        if (u.circuitDef.GetName() != AirEconomy::Fighter(false, side)) return null;
        if (AirEdgeWatch::Owns(u.id) || AirEdgeInfiltrate::Owns(u.id) || AirRadarPickets::Owns(u.id) || AirScoutSweep::Flying(u.id)) return null;
        if (int(owned.getSize()) >= Want()) return null;
        // Legion's Noctua is also its T1 scout: never the opening scout. The opening scout is assigned by HomeTask,
        // which runs after this hook, so while there is none yet (-1) the first finished one is left for it
        // (Stronghold scripted drop 12-19: the squad took Legion's opening scout at 2:01, nobody flew to the enemy
        // plant, the transport was never seen and five Noctuas watched the commander land).
        const int opening = aiTerrainMgr.GetLayoutInt("air.scout.id", -1);
        if (u.id == opening) return null;
        if (opening == -1 && u.circuitDef.GetName() == UnitHelpers::GetT1AirScoutForSide(side)) return null;
        EnsureGroup();
        if (group is null) return null;
        owned.set("" + u.id, true);
        ++restocks;
        AirScoutSweep::Exclude(u);
        AirProduction::home.delete("" + u.id); AirScreen::Removed(u.id);
        u.SetIdleMode(0); u.SetFireState(2);
        GenericHelpers::LogUtil("[AIR][DropIntercept] plane=" + u.id + " joins, squad " + owned.getSize() + "/"
            + Want() + " at " + Clock(ai.frame), 1);
        return group;
    }
    void Removed(CCircuitUnit@ u) {
        if (u is null || !Owns(u.id)) return;
        owned.delete("" + u.id);
        const AIFloat3 at = u.GetPos(ai.frame);
        GenericHelpers::LogUtil("[AIR][DropIntercept] lost plane=" + u.id + " at " + int(at.x) + "," + int(at.z) + " " + Clock(ai.frame)
            + ", squad " + owned.getSize(), 1);
        // whole-game check 2026-12-20: the alert has a loss budget, then the squad is back on its own rules
        if (Alert()) {
            ++alertLost;
            const int budget = SideInt(Global::RoleSettings::Air::DropAlertLossBudget, Global::AISettings::Side, 0);
            if (budget > 0 && alertLost >= budget) {
                alertSpent = true;
                // and the squad comes home: its heavy transport tracks go, the next tick parks it
                for (int k = int(tracks.length()) - 1; k >= 0; --k)
                    if (tracks[k].heavy) { if (target == tracks[k].id) target = -1; tracks.removeAt(k); }
                GenericHelpers::LogUtil("[AIR][DropIntercept] alert over: " + alertLost + " planes lost under it " + Clock(ai.frame), 1);
            }
        }
    }

    // suspects seen now update their tracks; stale or off-map tracks go
    void Observe() {
        const AIFloat3 A = AllyCentre(), E = EnemyCentre();
        const float ax = E.x < 0 ? 0.0f : A.x - E.x, az = E.x < 0 ? 0.0f : A.z - E.z;
        for (int i = 0; i < aiBattle.GetSuspectAirCount(); ++i) {
            const int id = aiBattle.GetSuspectAirId(i);
            const AIFloat3 p = aiBattle.GetSuspectAirPos(i), v = aiBattle.GetSuspectAirVel(i);
            Track@ t = Find(id);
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
        // owner 2026-12-19: heavy transports seen anywhere (standing at their plant too) and the alert. Only
        // before DropAlertUntilSeconds, every DropInterceptUpdateSeconds: one pass over the seen enemy
        // aircraft, and until the alert is raised one over the seen and remembered enemy structures.
        if (AlertWindow() && !alertSpent) {
            EnsureDefs();
            const int na = aiBattle.GetAirContactCount();
            for (int i = 0; i < na; ++i) {
                if (aiBattle.IsAirContactArmed(i) || !IsHeavyCost(aiBattle.GetAirContactCost(i))) continue;
                const int id = aiBattle.GetAirContactId(i);
                const AIFloat3 p = aiBattle.GetAirContactPos(i);
                Track@ t = Find(id);
                if (t is null) {
                    @t = Track(); t.id = id; tracks.insertLast(t);
                    GenericHelpers::LogUtil("[AIR][DropIntercept] track id=" + id + " heavy transport seen at " + int(p.x) + "," + int(p.z) + " " + Clock(ai.frame), 1);
                }
                // in flight the suspect pass above has already set its place and velocity this tick
                if (t.seen != ai.frame) { t.pos = p; t.vel = AIFloat3(0, 0, 0); t.seen = ai.frame; }
                t.identified = true; t.heavy = true;
                t.escorts = AiMax(t.escorts, ArmedAirNear(p, Global::RoleSettings::Air::DropAlertEscortRadius));
                if (alertFrame < 0) RaiseAlert(p, "heavy transport seen");
            }
            if (alertFrame < 0) {
                const int nc = aiBattle.GetGroundContactCount();
                for (int i = 0; i < nc && alertFrame < 0; ++i)
                    if (IsPlantDef(aiBattle.GetGroundContactDefId(i))) RaiseAlert(aiBattle.GetGroundContactPos(i), "enemy aircraft plant seen");
                const int ng = aiBattle.GetGhostCount();
                for (int i = 0; i < ng && alertFrame < 0; ++i)
                    if (IsPlantDef(aiBattle.GetGhostDefId(i))) RaiseAlert(aiBattle.GetGhostPos(i), "enemy aircraft plant seen");
            }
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
        // a standing heavy transport is no suspect (those fly): Observe stamped it this tick
        Track@ t = Find(id);
        return t !is null && t.heavy && t.seen == ai.frame;
    }

    // Legion's opening scout is a Noctua, and it is the plane that finds the transport. Once a heavy transport is
    // tracked under the alert it joins the squad (Stronghold scripted drop 12-20: identified at 2:26 by the scout
    // with the squad at 0 of 16, the first squad Noctua came at 2:43 and the commander landed). O(1) per tick.
    void AdoptScout() {
        if (!Alert() || !HeavyTracked()) return;
        const int id = aiTerrainMgr.GetLayoutInt("air.scout.id", -1);
        if (id < 0 || Owns(id)) return;
        CCircuitUnit@ u = ai.GetTeamUnit(id);
        if (u is null || u.GetBuildProgress() < 1.0f) return;
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        if (u.circuitDef.GetName() != AirEconomy::Fighter(false, side)) return;
        EnsureGroup();
        if (group is null || !aiMilitaryMgr.TransferUnit(u, group)) return;
        owned.set("" + id, true);
        aiTerrainMgr.SetLayoutInt("air.scout.id", -2);   // AirProduction lends a new scout after its replacement delay
        @AirProduction::openingScout = null;
        AirScoutSweep::Exclude(u);
        u.SetIdleMode(0); u.SetFireState(2);
        GenericHelpers::LogUtil("[AIR][DropIntercept] opening scout plane=" + id + " joins, squad " + owned.getSize() + "/" + Want() + " at " + Clock(ai.frame), 1);
    }
    void Tick() {
        if (!Active() || ai.frame < nextTick) return;
        nextTick = ai.frame + Global::RoleSettings::Air::DropInterceptUpdateSeconds * SECOND;
        Observe();
        AdoptScout();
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
        // (any plane of it: the centre is pulled home by planes that have just joined, Stronghold 12-20: six
        // Valiants circled a dropped commander for 40 s after they had killed its transport)
        if (pick !is null && !SeenNow(pick.id) && AiMin(MapHelpers::SqDist(S, Predict(pick)), NearestPlaneSq(Predict(pick))) < 900.0f * 900.0f
            && ai.frame - pick.seen > (pick.heavy ? 8 : 3) * SECOND) {   // a heavy transport's line is known: longer
            GenericHelpers::LogUtil("[AIR][DropIntercept] track id=" + pick.id + " not where predicted, dropped " + Clock(ai.frame), 1);
            for (uint k = 0; k < tracks.length(); ++k) if (tracks[k] is pick) { tracks.removeAt(k); break; }
            if (target == pick.id) target = -1;
            @pick = null;
        }
        int launchMin = AiMin(Global::RoleSettings::Air::DropInterceptLaunchMin, Want());
        if (pick !is null && target == pick.id) launchMin = AiMax(2, launchMin / 2);   // launched: carry on with half
        // owner 2026-12-19: under the alert fly with what is ready, more for every escort seen with it
        if (pick !is null && Alert())
            launchMin = AiMin(launchMin, AiMax(1, Global::RoleSettings::Air::DropAlertLaunchMin
                + Global::RoleSettings::Air::DropAlertPerEscort * pick.escorts));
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
            // the post moves when the alert is raised or ends
            array<AIFloat3> post = PostRoute();
            if (!parked || MapHelpers::SqDist(postAt, post[0]) > 200.0f * 200.0f) {
                const bool was = parked;
                Park();
                GenericHelpers::LogUtil("[AIR][DropIntercept] squad " + (was ? "moves" : "back") + " to its post " + int(postAt.x) + "," + int(postAt.z)
                    + " " + Clock(ai.frame), 1);
            }
            return;
        }
        // lead: the first time t a fighter from S reaches the transport's path P + V t
        const AIFloat3 P = Predict(pick), V = Vel(pick);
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
        alertFrame = -1; alertPos = AIFloat3(-1, 0, -1); postAt = AIFloat3(-1, 0, -1);
        alertLost = 0; alertSpent = false; postUnsafeUntil = 0;
    }
}
