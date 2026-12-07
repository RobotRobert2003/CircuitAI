// Mixed reconnaissance packages reuse native per-unit MOVE routes and the
// existing spawn geometry, income window, recruitment and allied roster APIs.
namespace AirScoutSweep {
    bool requested = false, forming = false, dispatching = false;
    int firstPlantFrame = -1, nextPeriodic = -1, checked = -SECOND, planAfter = 0;
    dictionary excluded, members, arrived, flying, endpoints, expires, caps;
    array<AIFloat3> starts, goals;
    const array<string> scoutDefs={"armpeep","corfink","legfig"};
    const array<string> radarDefs={"armawac","corawac","legwhisper"};
    CRouteTask@ assembly;

    bool Enabled() { return Global::RoleSettings::Air::ScoutSweepEnabled; }
    bool Gate() {
        return Economy::IncomeWindowReady()
            && Economy::GetMinMetalIncomeLast10s() >= Global::RoleSettings::Air::ScoutSweepMetal
            && Economy::GetMinEnergyIncomeLast10s() >= Global::RoleSettings::Air::ScoutSweepEnergy;
    }
    int Kind(const string &in name) {
        const string side = UnitHelpers::GetSideForUnitName(name);
        return name == UnitHelpers::GetT1AirScoutForSide(side) ? 0 : name == AirRecon::Name(side) ? 1 : -1;
    }
    // A requested package's own counts (lolcannon, owner 2026-10-26): pending until the
    // package begins, in force while it forms, -1 for the settings.
    int pendT1 = -1, pendRadar = -1, wantT1 = -1, wantRadar = -1;
    // and its target (owner 2026-10-27): each plane to its own point spread round
    // the target, then on to the far edge (LolCannonRecon::Route); x < 0 none.
    AIFloat3 pendAt(-1,0,-1), wantAt(-1,0,-1);
    float pendSpread = 0.0f, wantSpread = 0.0f;
    bool Targeted() { return wantAt.x >= 0.0f; }
    // The nuke rush's request (owner 2026-10-28) skips the T2-plant and income
    // gates: T1 scouts at once, radar planes only once a T2 plant is up.
    bool pendUrgent = false, wantUrgent = false;
    // The rush scout under pressure (owner 2026-10-31): the request first drafts
    // aircraft already built (Draft); what it lacked is built once the base is
    // no longer in an emergency, then flies to the latest nuked spot, or across
    // to the enemy bases when nothing flew. -1: no draft this game.
    int draftT1 = -1, draftRadar = 0, formedAt = -1;
    AIFloat3 nukedAt(-1,0,-1);
    float nukedSpread = 0.0f;
    bool owedNuke = false;
    // The early call's package is held (owner 2026-11-06, Rosetta): it forms at
    // staging and waits for TECH's half-stockpile call, then flies with what it
    // has (base contact or not), so it crosses ~1 min before the first missile
    // instead of ~2 min before the silo stocks. heldUntil: the hold's expiry frame
    // (-1 none); released: the hold ended, fly now with the members.
    int heldUntil = -1;
    bool released = false;
    // A nuke wave (owner 2026-11-06, Wave): 10 T1 + 10 radar built first (no
    // draft, no form timeout), flying when complete or when TECH's half-stockpile
    // call releases it; each plane to the far buildable edge of its lane and
    // back to its staging point (edges, turning).
    bool pendFull = false, untilFull = false;
    // The mini wave (owner 2026-11-30): ScoutMiniT1Count T1 scouts at ScoutMiniSeconds, across
    // to the opposite map edge and back on a 45-degree diagonal (Diagonal). Once a game.
    bool miniDone = false, pendMini = false, wantMini = false;
    void Mini() {
        miniDone = true;
        const int count = Global::RoleSettings::Air::ScoutMiniT1Count;
        if (count <= 0 || forming || requested) {
            GenericHelpers::LogUtil("[AIR][ScoutSweep] mini wave skipped: "+(count <= 0 ? "off" : "a package is already due"),1);
            return;
        }
        pendT1 = count; pendRadar = 0; pendAt = AIFloat3(-1,0,-1); pendSpread = 0.0f;
        pendUrgent = true; pendFull = true; pendMini = true; requested = true;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] mini wave: T1="+count+" across to the opposite edge, 45-degree diagonal home",1);
    }
    // From the edge point back toward home at 45 degrees: as far sideways (to the roomier
    // side, inside the map) as it comes back along the axis, then on to its staging point.
    AIFloat3 Diagonal(const AIFloat3 &in edge, const AIFloat3 &in home) {
        AIFloat3 h, e;
        WaveAxis(h, e);
        const float dx = e.x-h.x, dz = e.z-h.z, length = sqrt(dx*dx+dz*dz);
        if (length < 1.0f) return home;
        const float fx = dx/length, fz = dz/length;
        const float back = AiMax(0.0f, (edge.x-home.x)*fx+(edge.z-home.z)*fz);
        const float left = LolCannonRecon::ToEdge(edge,-fz,fx,128.0f), right = LolCannonRecon::ToEdge(edge,fz,-fx,128.0f);
        const float side = left >= right ? 1.0f : -1.0f;
        const float run = AiMin(back, AiMax(left, right));
        return AIFloat3(edge.x-fx*run+(-fz)*side*run, 0, edge.z-fz*run+fx*side*run);
    }
    array<AIFloat3> edges;
    dictionary turning;  // flying wave planes not yet at their edge point
    // Spawn tour (owner 2026-11-30, Hades Ponds: 4 Whispers of a lane sweep sat idle over a
    // mostly dead base after arriving): a plain sweep plane, on reaching its lane goal, tours
    // every enemy spawn spot (map file, enemy box: Lanes::EnemyStarts) nearest first, then
    // flies home. tours: planes still due their tour. <= 8 spots, once per arrival.
    dictionary tours, touring;  // touring: on the tour now (its end is logged with the reason)
    // last seen place of each flying plane and its launch frame (owner 2026-12-05,
    // Coastlines Dry): a lost plane logs where it died, how far along the wave axis
    // and the known air threat there, so a sweep that falls short shows where and why
    dictionary lastSeen, launched;
    array<AIFloat3>@ Tour(const AIFloat3 &in from) {
        array<AIFloat3> left = Lanes::EnemyStarts();
        array<AIFloat3> route;
        AIFloat3 at = from;
        while (!left.isEmpty()) {
            uint best = 0;
            for (uint i = 1; i < left.length(); ++i)
                if (MapHelpers::SqDist(at, left[i]) < MapHelpers::SqDist(at, left[best])) best = i;
            at = left[best]; route.insertLast(AirScreen::Clamp(at)); left.removeAt(best);
        }
        route.insertLast(AirScreen::Clamp(Global::Map::StartPos));
        return route;
    }
    bool Held() { return heldUntil >= 0 && ai.frame < heldUntil; }
    bool Flying(int id) { return flying.exists(""+id); }
    int Wanted(int kind) {
        if (kind == 0) return wantT1 >= 0 ? wantT1 : Global::RoleSettings::Air::ScoutSweepT1Count;
        return wantRadar >= 0 ? wantRadar : Global::RoleSettings::Air::ScoutSweepRadarCount;
    }
    void Exclude(CCircuitUnit@ u) {
        if(forming && u !is null && Kind(u.circuitDef.GetName())>=0) excluded.set(""+u.id,true);
    }
    int Count(int kind) {
        int count = 0;
        array<string>@ ids = members.getKeys();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(ids[i]));
            if (u !is null && Kind(u.circuitDef.GetName()) == kind) ++count;
        }
        return count;
    }
    void PlantFinished(CCircuitUnit@ u) {
        if (!Enabled() || !AirEconomy::Active() || firstPlantFrame >= 0 || u is null
            || u.GetBuildProgress() < 1.0f || !UnitHelpers::IsT2AircraftPlant(u.circuitDef.GetName())) return;
        firstPlantFrame = ai.frame;
        nextPeriodic = ai.frame + Global::RoleSettings::Air::ScoutSweepFirstSeconds * SECOND;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] first T2 plant=" + u.id + " due=" + nextPeriodic, 1);
        RadarJoin();
    }
    // Radar for a nuke wave that began before the first T2 plant (owner 2026-12-05,
    // Coastlines_Dry 11:26: TECH's silo call came at 14:00, AIR's T2 plant at 14:56, and
    // the 10 Blinks crossed alone at 15:20; all were shot down by 81% of the way, none
    // reached the far edge). A radar plane has ~10x a Blink's health and 2400-2500
    // radar, so from where the Blinks died it covers the far end. A wave still forming
    // takes NukeScoutRadarCount radar planes (its lanes re-planned for the larger
    // package) and waits for them or TECH's half-stockpile call; a wave that already
    // flew without radar is followed by a radar-only one (RadarFollow).
    int radarlessWave = -1;  // frame a nuke wave with T1 and no radar flew; -1 none
    void RadarJoin() {
        const int radar = Global::RoleSettings::Air::NukeScoutRadarCount;
        if (radar <= 0) return;
        if (forming && !dispatching && wantUrgent && !Targeted() && !wantMini && !released && Wanted(1) == 0 && Wanted(0) > 0) {
            const int before = wantRadar;
            wantRadar = radar;
            if (!Plan()) {
                wantRadar = before;
                GenericHelpers::LogUtil("[AIR][ScoutSweep] T2 plant up: no lanes for radar planes, the nuke wave stays T1="+Count(0)+"/"+Wanted(0),1);
                return;
            }
            // every member takes a slot of the new plan and flies to its staging point again
            array<string>@ ids = members.getKeys();
            for (uint i = 0; i < ids.length(); ++i) members.set(ids[i], -1);
            arrived.deleteAll();
            if (assembly !is null && !assembly.IsDead()) assembly.SetRoute(array<AIFloat3> = {starts[0]});
            GenericHelpers::LogUtil("[AIR][ScoutSweep] T2 plant up: radar planes join the forming nuke wave T1="+Count(0)+"/"+Wanted(0)
                +" radar=0/"+Wanted(1),1);
            return;
        }
        if (radarlessWave >= 0 && ai.frame-radarlessWave <= Global::RoleSettings::Air::ScoutSweepTimeoutSeconds*SECOND)
            RadarFollow(radar, "the nuke wave flew without radar planes "+(ai.frame-radarlessWave)/SECOND+" s ago");
    }
    // A radar-only nuke wave: across to the far edge like the T1, flying when full or
    // at the form timeout with what is built. Never chained: a radar-only wave queues none.
    void RadarFollow(int radar, const string &in why) {
        radarlessWave = -1;
        if (radar <= 0 || firstPlantFrame < 0) return;
        if (forming || requested) {
            GenericHelpers::LogUtil("[AIR][ScoutSweep] radar follow-up skipped ("+why+"): a package is already due",1);
            return;
        }
        pendT1 = 0; pendRadar = radar; pendAt = AIFloat3(-1,0,-1); pendSpread = 0.0f;
        pendUrgent = true; pendFull = false; pendMini = false; requested = true;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] radar follow-up: radar="+radar+" across to the far edge ("+why+")",1);
    }
    void Request() { if (Enabled() && AirEconomy::Active()) requested = true; }
    void Request(int t1, int radar, const AIFloat3 &in at, float spread) {
        if (!Enabled() || !AirEconomy::Active()) return;
        if (forming && !dispatching && Targeted() && at.x >= 0.0f) {
            // the targeted package still forming flies to the newest area instead
            wantAt = at; wantSpread = spread;
            GenericHelpers::LogUtil("[AIR][ScoutSweep] forming package retargeted x="+int(at.x)+" z="+int(at.z),1);
            return;
        }
        pendT1 = AiMax(0, t1); pendRadar = AiMax(0, radar); pendAt = at; pendSpread = spread; requested = true;
    }
    // An ungated package of 10 T1 + 3 radar at a nuked spot (owner 2026-10-31), no draft.
    void Request(int t1, int radar, const AIFloat3 &in at, float spread, bool urgent) {
        Request(t1, radar, at, spread);
        if (!urgent || !Enabled() || !AirEconomy::Active()) return;
        if (forming && !dispatching) wantUrgent = true; else pendUrgent = true;
    }
    // where an ally's nuke last went (team/nuke_recon.as NukeLaunchRecon)
    void Nuked(const AIFloat3 &in at, float spread) {
        if (at.x < 0.0f) return;
        nukedAt = at; nukedSpread = spread;
    }
    bool Draftable(CCircuitUnit@ u, dictionary@ picked, bool ownMembers) {
        if (u is null || u.GetBuildProgress() < 1.0f || !AirRecon::Controlled(u) || picked.exists(""+u.id) || AirRadarPickets::Owns(u.id) || AirEdgeWatch::Owns(u.id) || AirEdgeInfiltrate::Owns(u.id)
            || Flying(u.id) || (!ownMembers && members.exists(""+u.id)) || AirOperations::Committed(u.id)) return false;
        IUnitTask@ task = u.task;
        if (task !is null && (task.GetType() == int(Task::Type::RETREAT) || task.IsExternalControlled())) return false;
        CAirWaveTask@ wave = cast<CAirWaveTask>(task);
        return wave is null || wave.IsDead();  // offensive commitments are never recalled
    }
    void Fly(CCircuitUnit@ u, array<AIFloat3>@ route) {
        CRouteTask@ task = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
        if (task is null) return;
        task.SetAirControl(true); task.SetTraversal(true,256,false); task.SetRoute(route);
        if (!aiMilitaryMgr.TransferUnit(u,task)) { task.Abort(); return; }
        const string key = ""+u.id;
        u.SetIdleMode(0); u.SetFireState(0);
        AirProduction::home.delete(key); AirScreen::Removed(u.id); AirWaves::heldFighters.delete(key);
        flying.set(key,@task); endpoints.set(key,route[route.length()-1]);
        expires.set(key,ai.frame+Global::RoleSettings::Air::ScoutSweepTimeoutSeconds*SECOND);
        GenericHelpers::LogUtil("[AIR][ScoutSweep] drafted unit="+u.id+" def="+u.circuitDef.GetName()+" x="+int(route[0].x)+" z="+int(route[0].z)
            +(route.length()>1 ? " then x="+int(route[route.length()-1].x)+" z="+int(route[route.length()-1].z) : ""),1);
    }
    // Aircraft already built fly the rush scout at once: T1 scouts, then T1
    // fighters, then any fighter (owner: 10 fighters when every plant is on
    // base defence), plus finished radar planes. Each flies to its own point
    // over the aim and on to the far edge; with no aim, over an enemy start.
    // The base-emergency draft (Emergency) takes scouts and radar planes only,
    // the forming package's own members included. O(owned units) x 4 passes,
    // once per draft (a nuke request, or an emergency start at most once per
    // ScoutSweepEmergencyRearmSeconds), never per tick.
    void Draft(const AIFloat3 &in at, float spread) {
        Draft(at, spread, Global::RoleSettings::Air::ScoutSweepT1Count, Global::RoleSettings::Air::NukeScoutRadarCount, true, false, "nuke");
    }
    void Draft(const AIFloat3 &in at, float spread, int wantT1, int wantR, bool fighters, bool ownMembers, const string &in why) {
        const string side = Global::AISettings::Side;
        const string scout = UnitHelpers::GetT1AirScoutForSide(side), fighter = AirEconomy::Fighter(false), radar = AirRecon::Name(side);
        dictionary picked;
        array<CCircuitUnit@> units;
        int t1 = 0, r = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (int pass = 0; pass < 4; ++pass) {
            if (!fighters && (pass == 1 || pass == 2)) continue;
            for (uint i = 0; i < ids.length(); ++i) {
                if (pass < 3 ? t1 >= wantT1 : r >= wantR) break;
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (!Draftable(u, picked, ownMembers)) continue;
                const string name = u.circuitDef.GetName();
                if (pass == 0 ? name != scout : pass == 1 ? name != fighter
                    : pass == 2 ? !AirScreen::IsFighter(u.circuitDef) : name != radar) continue;
                picked.set(""+u.id,true); units.insertLast(u);
                if (pass < 3) ++t1; else ++r;
            }
        }
        // the script's enemy starts, else the start-box spots (owner 2026-11-16: with starts chosen
        // in game the script lists none, and an aimless draft flew nobody while it still took the
        // members out of the package, stranding ~23 Finches on Esker Creek); with neither, each
        // plane sweeps across the map to the point opposite its own through the centre
        const array<AIFloat3> enemies = Lanes::EnemyStarts();
        for (uint i = 0; i < units.length(); ++i) {
            const AIFloat3 from = units[i].GetPos(ai.frame);
            const string key = ""+units[i].id;
            members.delete(key); arrived.delete(key);   // a forming member leaves the package for its own flight
            if (at.x >= 0.0f) Fly(units[i], LolCannonRecon::Route(from,at,int(i),int(units.length()),spread));
            else if (!enemies.isEmpty()) Fly(units[i], LolCannonRecon::Route(from,enemies[i%enemies.length()],0,1,0.0f));
            else Fly(units[i], LolCannonRecon::Route(from,CrossMap(from),0,1,0.0f));
        }
        draftT1 = t1;
        draftRadar = r;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] "+why+" draft T1="+draftT1+"/"+wantT1+" radar="+draftRadar+"/"+wantR
            +" baseContact="+AirBaseResponse::Emergency(),1);
    }
    // the point opposite p through the map centre, 200 elmos inside the edge (owner 2026-11-16:
    // with nowhere known to fly, a cross-map sweep to the other side)
    AIFloat3 CrossMap(const AIFloat3 &in p) {
        const float w = float(aiTerrainMgr.GetTerrainWidth()), h = float(aiTerrainMgr.GetTerrainHeight());
        return AIFloat3(AiMax(200.0f, AiMin(w - 200.0f, w - p.x)), 0.0f, AiMax(200.0f, AiMin(h - 200.0f, h - p.z)));
    }
    // Base emergency (owner 2026-11-03), modelled on the nuke rush scout: when the
    // base response's contact goes on while a package is forming or due, the
    // scouts and radar planes already built (the forming members first among
    // them) fly it now, to its target or across to the enemy starts; what they
    // lacked is owed as a fresh package. It forms while the base defends (its
    // clock is held, Tick) and flies once the emergency is over; at the next
    // emergency start its built members are drafted the same way.
    int emergencyDraftFrame = -1;
    bool owedEmergency = false;
    void EmergencyStarted() {
        if (!Enabled() || !AirEconomy::Active() || !Global::RoleSettings::Air::ScoutSweepEmergencyDraft) return;
        if (dispatching || (!forming && !requested)) return;   // nothing due, or the package is already flying out
        // owner 2026-11-30: the 5:00 mini wave keeps its own route (opposite edge, 45-degree home);
        // headless Kings Assault 12-02 drafted it to single enemy spawns at the first base contact
        if ((forming && wantMini) || (!forming && pendMini)) return;
        if (emergencyDraftFrame >= 0 && ai.frame - emergencyDraftFrame < Global::RoleSettings::Air::ScoutSweepEmergencyRearmSeconds * SECOND) return;
        // the due package's counts and target: the forming one's, else the pending request's
        const int dueT1 = forming ? Wanted(0) : (pendT1 >= 0 ? pendT1 : Global::RoleSettings::Air::ScoutSweepT1Count);
        const int dueRadar = forming ? Wanted(1) : (pendRadar >= 0 ? pendRadar : Global::RoleSettings::Air::ScoutSweepRadarCount);
        // target: the forming package's, else a pending request's (a lolcannon area behind a lane sweep)
        const bool pendAim = requested && pendAt.x >= 0.0f && !(forming && Targeted());
        const AIFloat3 at = pendAim ? pendAt : (forming ? wantAt : pendAt);
        const float spread = pendAim ? pendSpread : (forming ? wantSpread : pendSpread);
        const bool urgent = forming ? wantUrgent : pendUrgent;
        emergencyDraftFrame = ai.frame;
        Draft(at, spread, dueT1, dueRadar, false, true, "emergency");
        int restT1 = AiMax(0, dueT1 - draftT1), restRadar = AiMax(0, dueRadar - draftRadar);
        AIFloat3 owedAt = at;
        float owedSpread = spread;
        bool owedUrgent = urgent;
        if (forming && requested) {
            // a request still pending behind the forming package (a lolcannon's area) is not lost:
            // the owed package takes its target and the larger counts
            if (pendAt.x >= 0.0f) { owedAt = pendAt; owedSpread = pendSpread; }
            restT1 = AiMax(restT1, pendT1 >= 0 ? pendT1 : 0); restRadar = AiMax(restRadar, pendRadar >= 0 ? pendRadar : 0);
            owedUrgent = owedUrgent || pendUrgent;
        }
        if (forming) {
            // the package re-plans for what is owed; members not drafted (none finished) go home
            array<string>@ left = members.getKeys();
            for (uint i = 0; i < left.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(parseInt(left[i]));
                if (u !is null && u.task is assembly) { u.SetIdleMode(1); u.SetFireState(u.circuitDef.GetFireState()); }
            }
            if (assembly !is null && !assembly.IsDead()) assembly.Abort();
            @assembly = null; forming = false; excluded.deleteAll(); members.deleteAll(); arrived.deleteAll();
            wantT1 = -1; wantRadar = -1; wantAt = AIFloat3(-1,0,-1); wantUrgent = false;
        }
        if (restT1 + restRadar <= 0) {
            requested = false; pendT1 = -1; pendRadar = -1; pendAt = AIFloat3(-1,0,-1); pendUrgent = false; owedEmergency = false;
            GenericHelpers::LogUtil("[AIR][ScoutSweep] emergency: the whole package flew now, nothing owed",1);
            return;
        }
        pendT1 = restT1; pendRadar = restRadar; pendAt = owedAt; pendSpread = owedSpread; pendUrgent = owedUrgent;
        requested = true; owedEmergency = true;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] emergency: owed T1="+restT1+" radar="+restRadar
            +(owedAt.x >= 0.0f ? " to ("+int(owedAt.x)+","+int(owedAt.z)+")" : " (lane sweep)")+", flies once the base is clear",1);
    }
    void EmergencyEnded() {
        if (!owedEmergency) return;
        if (!forming && !requested) { owedEmergency = false; return; }
        GenericHelpers::LogUtil("[AIR][ScoutSweep] emergency over: the owed package "+(forming ? "forms (T1="+Count(0)+"/"+Wanted(0)
            +" radar="+Count(1)+"/"+Wanted(1)+"), its clock runs again" : "is due"),1);
    }
    void Urgent(const AIFloat3 &in at, float spread) { Urgent(at, spread, false); }
    // early: TECH's silo-frame call. Nothing is drafted then (built aircraft would
    // cross minutes early); the whole package is owed and held at staging.
    void Urgent(const AIFloat3 &in at, float spread, bool early) {
        if (!Enabled() || !AirEconomy::Active()) return;
        if (probeSince < 0) probeSince = ai.frame;
        probeCall = ai.frame; probeCallBest = -1000.0f;
        if (early) {
            draftT1 = 0; draftRadar = 0;
            // a second TECH's early call joins the hold already running, never extends it
            if (!Held() && !(forming && released)) { heldUntil = ai.frame + Global::RoleSettings::Air::NukeScoutHoldSeconds * SECOND; released = false; }
            GenericHelpers::LogUtil("[AIR][ScoutSweep] nuke early call: package built and held at staging until the half-stockpile call (max "
                + Global::RoleSettings::Air::NukeScoutHoldSeconds + " s)", 1);
        } else {
            Draft(at, spread);
            if (Held()) {
                // a package not begun yet forms as an ordinary urgent one
                heldUntil = -1; released = forming && !dispatching;
                GenericHelpers::LogUtil("[AIR][ScoutSweep] held package released by the half-stockpile call T1="+Count(0)+"/"+Wanted(0)
                    +" radar="+Count(1)+"/"+Wanted(1),1);
            }
        }
        // What the draft lacked is built and flown later: the whole 10 T1 when
        // short of them, 3 radar planes when short of those (only with a T2 plant).
        const int restT1 = draftT1 >= Global::RoleSettings::Air::ScoutSweepT1Count ? 0 : Global::RoleSettings::Air::ScoutSweepT1Count;
        const int restRadar = draftRadar >= Global::RoleSettings::Air::NukeScoutRadarCount ? 0 : Global::RoleSettings::Air::NukeScoutRadarCount;
        if (restT1 == 0 && (restRadar == 0 || firstPlantFrame < 0)) return;
        // nothing flew: the owed package crosses to the enemy bases instead of the aim
        const bool across = draftT1 == 0;
        owedNuke = true;
        if (forming && !dispatching) {
            // the package already forming takes the nuke's target and loses its gates
            if (at.x >= 0.0f && Targeted()) { wantAt = at; wantSpread = spread; }
            wantUrgent = true;
            GenericHelpers::LogUtil("[AIR][ScoutSweep] forming package takes the nuke request x="+int(at.x)+" z="+int(at.z),1);
            return;
        }
        pendT1 = restT1; pendRadar = restRadar;
        pendAt = across ? AIFloat3(-1,0,-1) : at; pendSpread = spread; pendUrgent = true; requested = true;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] nuke package owed T1="+restT1+" radar="+restRadar+(across ? " across" : " to the latest nuke"),1);
    }

    void Wave(const string &in why) {
        if (!Enabled() || !AirEconomy::Active()) return;
        if (probeSince < 0) probeSince = ai.frame;
        probeCall = ai.frame; probeCallBest = -1000.0f;
        owedNuke = false;  // the wave flies across, never to the latest nuke
        pendMini = false; wantMini = false;  // a nuke wave takes over a mini wave
        if (forming && !dispatching) {
            wantUrgent = true; untilFull = !released;
            if (wantT1 >= 0) wantT1 = AiMax(wantT1, Global::RoleSettings::Air::ScoutSweepT1Count);
            GenericHelpers::LogUtil("[AIR][ScoutSweep] nuke wave ("+why+") joins the forming package T1="+Count(0)+"/"+Wanted(0)+" radar="+Count(1)+"/"+Wanted(1),1);
            return;
        }
        pendT1 = Global::RoleSettings::Air::ScoutSweepT1Count; pendRadar = Global::RoleSettings::Air::NukeScoutRadarCount;
        pendAt = AIFloat3(-1,0,-1); pendSpread = 0.0f; pendUrgent = true; pendFull = true; requested = true;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] nuke wave ("+why+"): T1="+pendT1+" radar="+(firstPlantFrame >= 0 ? pendRadar : 0)
            +" across to the far edge and back"+(firstPlantFrame < 0 ? " (no T2 plant: no radar)" : ""),1);
    }
    // TECH's half-stockpile call: a package still forming flies now with what it has.
    void Release() {
        if (!Enabled() || !AirEconomy::Active()) return;
        if (!forming || dispatching) {
            pendFull = false;  // a wave not begun yet forms with the ordinary clock
            GenericHelpers::LogUtil("[AIR][ScoutSweep] half-stockpile call: no package forming"+(requested ? " (one is pending)" : ""),1);
            return;
        }
        heldUntil = -1; untilFull = false; released = true;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] half-stockpile call releases the forming package T1="+Count(0)+"/"+Wanted(0)+" radar="+Count(1)+"/"+Wanted(1),1);
        FighterFill();
    }
    // A nuke wave the half-stockpile call finds short of T1 scouts (owner 2026-12-05:
    // "scouts, or fighters if lacking scouts", the sweep at the far map end before the
    // first stockpile finishes; headless Coastlines_Dry had 2-6 of 10 Blinks then): home
    // fighters fly the missing lanes now, out to the far edge and back like the scouts.
    // Never during a base emergency (the base keeps its fighters, as the emergency draft).
    bool NukeWaveForming() { return forming && !dispatching && wantUrgent && !Targeted() && !wantMini; }
    void FighterFill() {
        if (!NukeWaveForming()) return;
        const int missing = Wanted(0) - Count(0);
        if (missing <= 0) return;
        if (AirBaseResponse::Emergency()) {
            GenericHelpers::LogUtil("[AIR][ScoutSweep] fighter fill skipped: base contact (T1 "+Count(0)+"/"+Wanted(0)+")",1);
            return;
        }
        int lanes = int(starts.length());
        if (int(edges.length()) < lanes) lanes = int(edges.length());
        array<bool> used(lanes, false);
        array<string>@ keys = members.getKeys();
        for (uint i = 0; i < keys.length(); ++i) { int slot = -1; members.get(keys[i], slot); if (slot >= 0 && slot < lanes) used[slot] = true; }
        // free lanes, T1 lanes first (radar lanes stay for the radar planes still due)
        array<int> lanesFree;
        for (int pass = 0; pass < 2; ++pass)
            for (int n = 0; n < lanes; ++n) {
                if (used[n]) continue;
                const int kind = ((n+1)*Wanted(1)/lanes != n*Wanted(1)/lanes) ? 1 : 0;
                if ((pass == 0) == (kind == 0)) lanesFree.insertLast(n);
            }
        dictionary picked;
        int sent = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length() && sent < missing && sent < int(lanesFree.length()); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (!Draftable(u, picked, false) || !AirScreen::IsFighter(u.circuitDef)) continue;
            picked.set(""+u.id, true);
            const int slot = lanesFree[sent];
            array<AIFloat3>@ route = array<AIFloat3>();
            route.insertLast(edges[slot]); route.insertLast(starts[lanes > 1 ? (slot + lanes / 2) % lanes : slot]);
            Fly(u, route);
            if (Flying(u.id)) { turning.set(""+u.id, edges[slot]); ++sent; }
        }
        GenericHelpers::LogUtil("[AIR][ScoutSweep] fighter fill: "+sent+" fighters fly the wave's missing T1 lanes ("+Count(0)+"/"+Wanted(0)+" scouts built)",1);
    }

    AIFloat3 Mean(const array<AIFloat3> &in points, const AIFloat3 &in fallback) {
        if (points.isEmpty()) return fallback;
        AIFloat3 result(0,0,0);
        for (uint i = 0; i < points.length(); ++i) { result.x += points[i].x; result.z += points[i].z; }
        result.x /= float(points.length()); result.z /= float(points.length());
        return result;
    }
    // The nuke wave's axis (owner 2026-11-30, Kings Assault): lobby games list no
    // script starts, so the axis ran from this AIR's own start (a corner spot) to
    // its point mirror, the opposite corner. The lanes then ran diagonally and
    // their far edges bunched on one map edge round TECH's first nuke target
    // instead of crossing the map. A wave runs from our team's starts (the allied
    // spots) to the enemy's (lobby start boxes, Lanes::EnemyStarts), so each lane
    // flies across to the map edge opposite our side.
    void WaveAxis(AIFloat3 &out home, AIFloat3 &out enemy) {
        home = Mean(Lanes::AllyStarts(), Global::Map::StartPos);
        const AIFloat3 mirror(float(AiTerrainWidth())-home.x, 0, float(AiTerrainHeight())-home.z);
        enemy = Mean(Lanes::EnemyStarts(), mirror);
        if (MapHelpers::SqDist(home, enemy) < 512.0f*512.0f) enemy = mirror;
    }
    bool Plan() {
        // a nuke wave (TECH's silo call, every 3rd launch, an overnuke round): untargeted and urgent
        const bool wave = wantUrgent && !Targeted();
        AIFloat3 home, enemy;
        if (wave) WaveAxis(home, enemy);
        else {
            home = Mean(Lanes::ScriptStarts(false), Global::Map::StartPos);
            enemy = Mean(Lanes::ScriptStarts(true), AirScreen::Enemy(home));
        }
        const float dx = enemy.x-home.x, dz = enemy.z-home.z;
        const float length = sqrt(dx*dx+dz*dz);
        if (length < 1.0f) return false;
        const AIFloat3 forward(dx/length,0,dz/length), across(-dz/length,0,dx/length);
        const AIFloat3 centre((home.x+enemy.x)*0.5f,0,(home.z+enemy.z)*0.5f);
        const float left = AirRecon::Extent(centre,-across.x,-across.z);
        const float right = AirRecon::Extent(centre,across.x,across.z);
        CCircuitDef@ ground = ai.GetCircuitDef("armllt");
        CCircuitDef@ water = ai.GetCircuitDef("armtide");
        if (ground is null) return false;
        array<AIFloat3> staging, targets, rims;
        // At most 56 * 12 terrain samples per side, once per package (not per
        // aircraft/tick). Quantiles of valid strips spread over buildable ground
        // without collapsing individual points onto the same map edge.
        for (int lane = 0; lane < 56; ++lane) {
            const float offset = -left+(left+right)*(float(lane)+0.5f)/56.0f;
            AIFloat3 start(-1,0,0), goal(-1,0,0);
            for (int depth = 0; depth < 12; ++depth) {
                const float along = 0.12f+float(depth)*0.025f;
                const AIFloat3 a(home.x+forward.x*length*along+across.x*offset,0,home.z+forward.z*length*along+across.z*offset);
                const AIFloat3 b(enemy.x-forward.x*length*along+across.x*offset,0,enemy.z-forward.z*length*along+across.z*offset);
                if (start.x < 0 && AirLayout::Inside(a,128) && AirHome::Friendly(a)
                    && (aiTerrainMgr.CanUpgradeTerrain(ground,a) || (water !is null && aiTerrainMgr.CanUpgradeTerrain(water,a)))) start=a;
                if (goal.x < 0 && AirLayout::Inside(b,128) && !AirHome::Friendly(b)
                    && (aiTerrainMgr.CanUpgradeTerrain(ground,b) || (water !is null && aiTerrainMgr.CanUpgradeTerrain(water,b)))) goal=b;
            }
            if (start.x < 0 || (goal.x < 0 && !Targeted() && !wave)) continue;
            // A wave's lane ends on the map edge across from our side (owner 2026-11-30;
            // 2026-11-06: the last buildable sample past the enemy starts, which on a
            // corner axis was the near map edge round the first nuke target): straight
            // on from staging along the axis, 128 inside the edge, water or not.
            AIFloat3 rim = goal;
            if (wave) {
                const float reach = LolCannonRecon::ToEdge(start,forward.x,forward.z,128.0f);
                rim = AIFloat3(start.x+forward.x*reach,0,start.z+forward.z*reach);
                if (goal.x < 0) goal = rim;
            }
            staging.insertLast(start); targets.insertLast(goal); rims.insertLast(rim);
        }
        const int total = Wanted(0)+Wanted(1);
        if (total <= 0 || int(staging.length()) < total) return false;
        starts.resize(0); goals.resize(0); edges.resize(0);
        // A wave picks, in each of its `total` equal bands across the map, the candidate
        // lane with the least known air threat out to the far edge (owner 2026-12-05,
        // Coastlines Dry: Blinks flying the band centres died at 62-87% of the way over
        // the enemy's air defence). A band with no known threat keeps its centre lane.
        const int n = int(staging.length());
        array<float> threat(n, 0.0f);
        // padding 96: the rim stands 128 inside the map edge and AirThreatAlong returns
        // infinity for a corridor that touches the edge (every lane read inf at 128)
        if (wave) for (int c = 0; c < n; ++c) threat[c] = aiBattle.AirThreatAlong(staging[c], rims[c], 96.0f);
        float centreSum = 0.0f, pickedSum = 0.0f; int moved = 0;
        for (int i = 0; i < total; ++i) {
            const int mid = AiMin(n-1,int((float(i)+0.5f)*float(n)/float(total)));
            int index = mid;
            if (wave) {
                const int lo = AiMin(n-1,int(float(i)*float(n)/float(total)));
                const int hi = AiMax(lo+1,AiMin(n,int(float(i+1)*float(n)/float(total))));
                for (int c = lo; c < hi; ++c)
                    if (threat[c] < threat[index] - 0.001f
                        || (threat[c] <= threat[index] + 0.001f && AiMax(c-mid,mid-c) < AiMax(index-mid,mid-index))) index = c;
                centreSum += threat[mid]; pickedSum += threat[index];
                if (index != mid) ++moved;
            }
            starts.insertLast(staging[index]); goals.insertLast(targets[index]); edges.insertLast(rims[index]);
        }
        if (wave) GenericHelpers::LogUtil("[AIR][ScoutSweep] wave lanes: "+moved+"/"+total+" moved off their band centre for less known air threat"
            +" (sum "+centreSum+" -> "+pickedSum+")",1);
        return true;
    }
    void Begin() {
        if (ai.frame<planAfter) return;
        wantT1=pendT1; wantRadar=pendRadar; wantAt=pendAt; wantSpread=pendSpread; wantUrgent=pendUrgent; untilFull=pendFull; wantMini=pendMini;
        if (wantUrgent && firstPlantFrame<0) wantRadar=0;  // radar planes need the T2 plant
        if (Wanted(0)+Wanted(1)<=0) { pendT1=-1; pendRadar=-1; pendAt=AIFloat3(-1,0,-1); pendUrgent=false; requested=false; owedNuke=false;
            wantT1=-1; wantRadar=-1; wantAt=AIFloat3(-1,0,-1); wantUrgent=false; return; }
        if (!Plan()) { wantT1=-1; wantRadar=-1; wantAt=AIFloat3(-1,0,-1); wantUrgent=false; planAfter=ai.frame+10*SECOND; return; }
        pendT1=-1; pendRadar=-1; pendAt=AIFloat3(-1,0,-1); pendUrgent=false; pendFull=false; pendMini=false; released=false;
        excluded.deleteAll(); members.deleteAll(); arrived.deleteAll();
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(ids[i]);
            // Existing units, including unfinished frames, are not the new
            // package. Never steal the opening scout or a player's aircraft.
            if (u !is null && Kind(u.circuitDef.GetName()) >= 0) excluded.set(""+u.id,true);
        }
        @assembly=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
        if (assembly is null) return;
        assembly.SetAirControl(true); assembly.SetPatrol(true); assembly.SetTraversal(true,128,false);
        assembly.SetRoute(array<AIFloat3> = {starts[0]});
        forming=true; requested=false; dispatching=false; formedAt=ai.frame;
        GenericHelpers::LogUtil("[AIR][ScoutSweep] package requested scouts="+Wanted(0)+" radar="+Wanted(1)+(wantUrgent ? " (nuke, ungated)" : ""),1);
    }
    IUnitTask@ TaskFor(CCircuitUnit@ u) {
        if (!Enabled() || !AirEconomy::Active() || !AirRecon::Controlled(u) || AirRadarPickets::Owns(u.id) || AirEdgeWatch::Owns(u.id) || AirEdgeInfiltrate::Owns(u.id)) return null;
        CRouteTask@ task;
        const string key=""+u.id;
        if (flying.get(key,@task) && task !is null && !task.IsDead()) return task;
        if (!forming || assembly is null || assembly.IsDead() || excluded.exists(key) || u.GetBuildProgress()<1.0f) return null;
        const int kind=Kind(u.circuitDef.GetName());
        if (kind<0) return null;
        if (!members.exists(key)) {
            if (Count(kind)>=Wanted(kind)) return null;
            members.set(key,-1);
        }
        u.SetIdleMode(0); u.SetFireState(0);
        return assembly;
    }
    IUnitTask@ Produce(CCircuitUnit@ plant) {
        if (!Enabled() || !AirEconomy::Active() || !forming || dispatching || !AirRecon::Controlled(plant)
            || Lifecycle::IsRetiring(plant) || (!wantUrgent && !Gate())) return null;
        const string side=UnitHelpers::GetSideForUnitName(plant.circuitDef.GetName());
        const int kind=UnitHelpers::IsT1AircraftPlant(plant.circuitDef.GetName()) ? 0 : 1;
        if (Wanted(kind)<=0) return null;   // a radar-only package builds no T1 (outside can exceed projected)
        CCircuitDef@ def=ai.GetCircuitDef(kind==0 ? UnitHelpers::GetT1AirScoutForSide(side) : AirRecon::Name(side));
        if (def is null || !plant.circuitDef.CanBuild(def)) return null;
        // Native definition counts cover finished aircraft and factory frames;
        // the pending index covers orders without frames. Only the small
        // pre-package scout ledger is reread, never the whole late-game army.
        int outside=0, projected=0;
        for(uint i=0;i<scoutDefs.length();++i) {
            CCircuitDef@ candidate=ai.GetCircuitDef(kind==0 ? scoutDefs[i] : radarDefs[i]);
            if(candidate !is null) projected+=candidate.count+aiFactoryMgr.GetPendingRecruitCount(candidate);
        }
        array<string>@ ids=excluded.getKeys();
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(parseInt(ids[i]));
            if (u !is null && Kind(u.circuitDef.GetName())==kind) ++outside;
        }
        if (kind==1) outside+=AirRadarPickets::Count();   // lane pickets are not the package's
        if (kind==0) outside+=int(AirEdgeWatch::owned.getSize());   // nor the edge watch scouts
        const int missing=Wanted(kind)-(projected-outside);
        if (missing<=0) return null;
        if (!caps.exists(def.GetName())) caps.set(def.GetName(),int(def.maxThisUnit));
        def.maxThisUnit=2147483647;
        return AirProduction::Recruit(plant,def.GetName(),AirProduction::Projected(def)+missing,"scout.sweep",Task::Priority::HIGH);
    }
    // A nuke wave under base contact (owner 2026-11-06): every other plant order
    // goes to its scouts, the rest to the base's defence (AirProduction::MakeTask).
    int underFireTurn = 0;
    IUnitTask@ ProduceUnderFire(CCircuitUnit@ plant) {
        if (!forming || dispatching || !wantUrgent) return null;
        if ((underFireTurn++ % 2) != 0) return null;
        return Produce(plant);
    }
    // Nuke scout probe (owner 2026-11-02): from TECH's first nuke request, the
    // furthest any scout-sweep aircraft got toward the enemy starts
    // (NukeScoutProbe::Progress) and when one first passed 80%.
    // probeCall*: the same since TECH's latest call (the half-stockpile redraft)
    int probeSince = -1, probe80 = -1, probeBestId = -1, probeCall = -1;
    float probeBest = -1000.0f, probeCallBest = -1000.0f;
    float ProbeNow(int &out count) {
        float now = -1000.0f; count = 0;
        array<string>@ ids = flying.getKeys();
        array<string>@ staged = members.getKeys();
        for (uint i = 0; i < staged.length(); ++i) ids.insertLast(staged[i]);
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(ids[i]));
            if (u is null) continue;
            ++count;
            const float p = NukeScoutProbe::Progress(u.GetPos(ai.frame));
            if (p > now) now = p;
            if (p > probeBest) { probeBest = p; probeBestId = u.id; }
            if (p > probeCallBest) probeCallBest = p;
        }
        if (probeBest >= 80.0f && probe80 < 0) probe80 = ai.frame;
        return now;
    }
    void ProbeReport(const string &in ev, int tech) {
        if (probeSince < 0) {
            GenericHelpers::LogUtil("[AIR][NukeScout] TECH="+tech+" "+ev+" at "+NukeScoutProbe::Clock(ai.frame)
                +": no nuke scout request yet (T2 plant "+NukeScoutProbe::Clock(firstPlantFrame)+")",1);
            return;
        }
        int count = 0;
        const float now = ProbeNow(count);
        GenericHelpers::LogUtil("[AIR][NukeScout] TECH="+tech+" "+ev+" at "+NukeScoutProbe::Clock(ai.frame)
            +": request "+NukeScoutProbe::Clock(probeSince)+" furthest="+(probeBest > -1000.0f ? int(probeBest)+"% unit="+probeBestId : "none")
            +" now="+(count > 0 ? int(now)+"%" : "none")+" aircraft="+count+" forming="+forming+" T1="+Count(0)+"/"+Wanted(0)
            +" radar="+Count(1)+"/"+Wanted(1)+" past80="+NukeScoutProbe::Clock(probe80)
            +" latest call "+NukeScoutProbe::Clock(probeCall)+" furthest="+(probeCallBest > -1000.0f ? int(probeCallBest)+"%" : "none")+" pass80="+(probeBest >= 80.0f ? "yes" : "NO"),1);
    }
    void Lost(const string &in key) {
        AIFloat3 at;
        if (!lastSeen.get(key, at)) return;
        int64 from = -1;  // int64: dictionary::get into an int can read garbage
        launched.get(key, from);
        const bool outward = turning.exists(key);
        GenericHelpers::LogUtil("[AIR][ScoutSweep] lost unit="+key+" at x="+int(at.x)+" z="+int(at.z)
            +" axis="+int(NukeScoutProbe::Progress(at))+"% "+(outward ? "outbound" : "homebound")
            +(from >= 0 ? " after "+(ai.frame-int(from))/SECOND+" s" : "")
            +" known air threat="+aiBattle.AirThreatAlong(at, at, 0.0f),1);
    }
    void Tick() {
        if (!Enabled() || !AirEconomy::Active() || ai.frame-checked<SECOND) return;
        checked=ai.frame;
        if (probeSince >= 0) { int count = 0; ProbeNow(count); }
        // Lifecycle factory list: O(F) only until the first completed T2 plant.
        if (firstPlantFrame<0) for (uint i=0;i<Factory::factoryList.length();++i) PlantFinished(Factory::factoryList[i]);
        if (!miniDone && Global::RoleSettings::Air::ScoutMiniSeconds > 0 && ai.frame >= Global::RoleSettings::Air::ScoutMiniSeconds*SECOND) Mini();
        if (nextPeriodic>=0 && ai.frame>=nextPeriodic) {
            GenericHelpers::LogUtil("[AIR][ScoutSweep] periodic due="+nextPeriodic,1);
            requested=true;
            do { nextPeriodic+=AiMax(1,Global::RoleSettings::Air::ScoutSweepIntervalSeconds)*SECOND; } while(nextPeriodic<=ai.frame);
        }
        array<string>@ away=flying.getKeys();
        for (uint i=0;i<away.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(parseInt(away[i])); CRouteTask@ task; flying.get(away[i],@task);
            AIFloat3 end; endpoints.get(away[i],end); int deadline=0; expires.get(away[i],deadline);
            if (u !is null) lastSeen.set(away[i], u.GetPos(ai.frame));
            else Lost(away[i]);
            AIFloat3 rim;
            if (turning.get(away[i],rim)) {
                // out to the edge first: home is the route's end, not yet its arrival
                if (u !is null && MapHelpers::SqDist(u.GetPos(ai.frame),rim)<=512.0f*512.0f) {
                    turning.delete(away[i]);
                    GenericHelpers::LogUtil("[AIR][ScoutSweep] edge reached unit="+u.id+" x="+int(rim.x)+" z="+int(rim.z),1);
                }
                else if (u !is null && u.task is task && task !is null && !task.IsDead() && ai.frame<deadline) continue;
            }
            if (u !is null && u.task is task && task !is null && !task.IsDead()
                && ai.frame<deadline && MapHelpers::SqDist(u.GetPos(ai.frame),end)>256.0f*256.0f) continue;
            if (u !is null && u.task is task && task !is null && !task.IsDead()
                && MapHelpers::SqDist(u.GetPos(ai.frame),end)<=256.0f*256.0f) {
                GenericHelpers::LogUtil("[AIR][ScoutSweep] arrived unit="+u.id,1);
                if (tours.exists(away[i])) {
                    tours.delete(away[i]);
                    array<AIFloat3>@ tour = Tour(u.GetPos(ai.frame));
                    if (tour.length() > 1 && task.SetUnitRoute(u, tour, 256.0f)) {
                        endpoints.set(away[i], tour[tour.length()-1]);
                        expires.set(away[i], ai.frame+Global::RoleSettings::Air::ScoutSweepTimeoutSeconds*SECOND);
                        GenericHelpers::LogUtil("[AIR][ScoutSweep] spawn tour unit="+u.id+" spawns="+(tour.length()-1)+" then home",1);
                        touring.set(away[i], ai.frame);
                        continue;
                    }
                }
            }
            int64 toured = -1;  // int64: dictionary::get into an int can read garbage
            if (touring.get(away[i], toured)) {
                const string why = u is null ? "lost" : (u.task !is task || task is null || task.IsDead()) ? "taken"
                    : MapHelpers::SqDist(u.GetPos(ai.frame),end)<=256.0f*256.0f ? "home" : "timeout";
                GenericHelpers::LogUtil("[AIR][ScoutSweep] spawn tour ended unit="+away[i]+" "+why+" after "+(ai.frame-int(toured))/SECOND+" s",1);
                touring.delete(away[i]);
            }
            if (u !is null && u.task is task) { u.SetIdleMode(1); u.SetFireState(u.circuitDef.GetFireState()); }
            flying.delete(away[i]); endpoints.delete(away[i]); expires.delete(away[i]); turning.delete(away[i]); tours.delete(away[i]);
            lastSeen.delete(away[i]); launched.delete(away[i]);
            if (task !is null && !task.IsDead()) task.Abort();
        }
        if (!forming && requested && ((firstPlantFrame>=0 && Gate()) || pendUrgent)) Begin();
        if (!forming) return;
        if (assembly is null || assembly.IsDead()) {
            if (Targeted() && pendAt.x < 0.0f) { pendT1=wantT1; pendRadar=wantRadar; pendAt=wantAt; pendSpread=wantSpread; }
            if (wantUrgent) pendUrgent=true;
            forming=false; requested=true; return;
        }
        array<string>@ ids=members.getKeys(); ids.sortAsc();
        array<bool> used(starts.length(),false);
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(parseInt(ids[i])); int slot=-1; members.get(ids[i],slot);
            if (!AirRecon::Controlled(u) || u.task !is assembly) {
                if (u !is null) excluded.set(ids[i],true);
                members.delete(ids[i]); arrived.delete(ids[i]); continue;
            }
            if (slot>=0 && slot<int(used.length())) used[slot]=true;
        }
        @ids=members.getKeys(); ids.sortAsc();
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(parseInt(ids[i])); int slot=-1; members.get(ids[i],slot);
            if (slot<0) {
                const int kind=Kind(u.circuitDef.GetName());
                for (uint n=0;n<used.length();++n) {
                    const int slotKind = (int(n+1)*Wanted(1)/int(used.length()) != int(n)*Wanted(1)/int(used.length())) ? 1 : 0;
                    if (!used[n] && kind==slotKind) { slot=int(n); used[n]=true; break; }
                }
                if (slot<0) continue;
                if (!assembly.SetUnitRoute(u,array<AIFloat3> = {starts[slot]},128)) continue;
                members.set(ids[i],slot);
            }
            if (MapHelpers::SqDist(u.GetPos(ai.frame),starts[slot])<=480.0f*480.0f) arrived.set(ids[i],true);
        }
        // A package forming for ScoutSweepFormSeconds outside a base emergency flies
        // with what it has; an empty one is dropped, unless it is the owed nuke scout
        // (owner 2026-10-31). The clock stops while the base defends.
        bool late=false;
        if (!dispatching && heldUntil>=0 && !Held()) {
            heldUntil=-1; released=true;
            GenericHelpers::LogUtil("[AIR][ScoutSweep] hold expired without a half-stockpile call: flying with T1="+Count(0)+"/"+Wanted(0),1);
        }
        if (!dispatching) {
            // held: the form clock waits; released: the nuke is about a minute out, so
            // the members fly now even while the base defends (Rosetta 2026-11-06)
            if (Held() || untilFull) formedAt=ai.frame;  // a wave waits for its full count or the release
            else if (released && !members.isEmpty()) late=true;
            else if (AirBaseResponse::Emergency()) formedAt=ai.frame;
            else if (ai.frame-formedAt>=Global::RoleSettings::Air::ScoutSweepFormSeconds*SECOND) {
                if (!members.isEmpty()) late=true;
                else if (!wantUrgent) {
                    GenericHelpers::LogUtil("[AIR][ScoutSweep] package dropped: nothing joined in "+Global::RoleSettings::Air::ScoutSweepFormSeconds+" s",1);
                    assembly.Abort(); @assembly=null; forming=false; excluded.deleteAll(); wantT1=-1; wantRadar=-1; wantAt=AIFloat3(-1,0,-1); return;
                }
            }
        }
        if (!dispatching && !late && (Held() || (!wantUrgent && !Gate()) || Count(0)!=Wanted(0) || Count(1)!=Wanted(1) || arrived.getSize()!=members.getSize())) return;
        if (late) GenericHelpers::LogUtil("[AIR][ScoutSweep] forming timeout: flying with T1="+Count(0)+"/"+Wanted(0)+" radar="+Count(1)+"/"+Wanted(1),1);
        if (!dispatching && owedNuke && wantUrgent && Targeted() && nukedAt.x>=0.0f) { wantAt=nukedAt; wantSpread=nukedSpread; }
        if (!dispatching && wantUrgent) owedNuke=false;
        if (!dispatching && owedEmergency) { owedEmergency=false; GenericHelpers::LogUtil("[AIR][ScoutSweep] the owed emergency package flies",1); }
        // a nuke wave with T1 leaving short of radar planes (owner 2026-12-05): before the
        // T2 plant RadarJoin sends them later; with it, the missing ones follow at once
        int radarShort = -1;
        if (!dispatching && wantUrgent && !Targeted() && !wantMini && Wanted(0) > 0) {
            if (firstPlantFrame < 0) radarlessWave = ai.frame;
            else if (Wanted(1) > 0 && Count(1) < Wanted(1)) radarShort = Wanted(1)-Count(1);
        }
        dispatching=true;
        // One task per aircraft lets a surviving route be released independently.
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(parseInt(ids[i])); int slot=-1; members.get(ids[i],slot);
            if (slot<0) continue;
            CRouteTask@ task=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
            if (task is null) continue;
            array<AIFloat3>@ route = null;
            if (Targeted()) @route = LolCannonRecon::Route(starts[slot],wantAt,slot,int(starts.length()),wantSpread);
            else if (wantUrgent && slot < int(edges.length())) {
                // a nuke wave: out to the lane's opposite map edge, then (owner 2026-11-30) a
                // diagonal rebound home: back to the staging point half the package's width
                // along, so the return leg crosses ground the outbound lanes did not
                const int lanes = int(starts.length());
                const int back = lanes > 1 ? (slot + lanes / 2) % lanes : slot;
                @route = array<AIFloat3>(); route.insertLast(edges[slot]);
                if (wantMini) { route.insertLast(Diagonal(edges[slot],starts[slot])); route.insertLast(starts[slot]); }  // 45-degree home
                else route.insertLast(starts[back]);
                turning.set(ids[i], edges[slot]);
            }
            else { @route = array<AIFloat3>(); route.insertLast(goals[slot]); tours.set(ids[i], true); }  // then the spawn tour
            const AIFloat3 end=route[route.length()-1];
            task.SetAirControl(true); task.SetTraversal(true,256,false); task.SetRoute(route);
            if (!aiMilitaryMgr.TransferUnit(u,task)) { task.Abort(); continue; }
            flying.set(ids[i],@task); endpoints.set(ids[i],end); expires.set(ids[i],ai.frame+Global::RoleSettings::Air::ScoutSweepTimeoutSeconds*SECOND);
            lastSeen.set(ids[i], u.GetPos(ai.frame)); launched.set(ids[i], int64(ai.frame));
            members.delete(ids[i]); arrived.delete(ids[i]);
            GenericHelpers::LogUtil("[AIR][ScoutSweep] crossing unit="+u.id+" def="+u.circuitDef.GetName()+" x="+int(route[0].x)+" z="+int(route[0].z)
                +(route.length()>1 ? " then x="+int(end.x)+" z="+int(end.z) : ""),1);
        }
        if (late) {
            // members still without a staging slot stay home
            array<string>@ left=members.getKeys();
            for (uint i=0;i<left.length();++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(parseInt(left[i]));
                if (u !is null && u.task is assembly) { u.SetIdleMode(1); u.SetFireState(u.circuitDef.GetFireState()); }
                members.delete(left[i]); arrived.delete(left[i]);
            }
        }
        if (members.isEmpty()) { assembly.Abort(); @assembly=null; forming=false; excluded.deleteAll(); wantT1=-1; wantRadar=-1; wantAt=AIFloat3(-1,0,-1); wantUrgent=false; released=false; untilFull=false; wantMini=false; }
        if (radarShort > 0) RadarFollow(radarShort, "the nuke wave flew with "+(Global::RoleSettings::Air::NukeScoutRadarCount-radarShort)+" radar planes");
    }
    void Reset() {
        array<string>@ controlled=members.getKeys();
        array<string>@ flights=flying.getKeys();
        for(uint i=0;i<flights.length();++i) controlled.insertLast(flights[i]);
        for(uint i=0;i<controlled.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(parseInt(controlled[i])); CRouteTask@ task;
            if(!flying.get(controlled[i],@task)) @task=assembly;
            if(u !is null && u.task is task) { u.SetIdleMode(1); u.SetFireState(u.circuitDef.GetFireState()); }
        }
        if (assembly !is null && !assembly.IsDead()) assembly.Abort();
        array<string>@ ids=flying.getKeys();
        for(uint i=0;i<ids.length();++i) { CRouteTask@ task; flying.get(ids[i],@task); if(task !is null && !task.IsDead()) task.Abort(); }
        @ids=caps.getKeys();
        for(uint i=0;i<ids.length();++i) { CCircuitDef@ def=ai.GetCircuitDef(ids[i]); int cap=0; if(def !is null && caps.get(ids[i],cap)) def.maxThisUnit=cap; }
        pendT1=-1; pendRadar=-1; wantT1=-1; wantRadar=-1; pendAt=AIFloat3(-1,0,-1); wantAt=AIFloat3(-1,0,-1); pendUrgent=false; wantUrgent=false;
        draftT1=-1; draftRadar=0; formedAt=-1; probeSince=-1; probe80=-1; probeBestId=-1; probeBest=-1000.0f; probeCall=-1; probeCallBest=-1000.0f; nukedAt=AIFloat3(-1,0,-1); nukedSpread=0.0f; owedNuke=false; heldUntil=-1; released=false; pendFull=false; untilFull=false;
        emergencyDraftFrame=-1; owedEmergency=false; miniDone=false; pendMini=false; wantMini=false; radarlessWave=-1;
        @assembly=null; forming=false; dispatching=false; requested=false; firstPlantFrame=-1; nextPeriodic=-1; checked=-SECOND; planAfter=0;
        excluded.deleteAll(); members.deleteAll(); arrived.deleteAll(); flying.deleteAll(); endpoints.deleteAll(); expires.deleteAll(); caps.deleteAll(); starts.resize(0); goals.resize(0); edges.resize(0); turning.deleteAll(); tours.deleteAll(); touring.deleteAll(); lastSeen.deleteAll(); launched.deleteAll();
    }
}
