// Air constructors build a FRONT's static artillery on high ground its ground builders cannot reach
// (owner, 2026-12-01).
//
// Owner: "test situations where a constructor cannot get there, but requesting air for 2 air cons and tasking
// them to build in that location would work. In such a case, a special nano turret should be placed by
// commander-group t1 con that is in range of that new construction."
//
// Protocol over AiSendMessage (allies only, Team::HandleMessage):
//     barbairbuild|req|<serial>|<tier>|<x>|<z>     FRONT -> one AIR (nearest by start, Team::Roster)
//     barbairbuild|ack|<serial>|<def>[|<ids>]      AIR   -> FRONT: AirBuildCons air constructors are on it; with
//                                                  AirBuildTrade (owner 2026-12-05) <ids> were given to the FRONT
//     barbairbuild|nack|<serial>|<why>             AIR   -> FRONT: none free; the FRONT tries the next AIR
//     barbairbuild|wait|<serial>|<seconds>         AIR   -> FRONT: none free now; queued, one is being built (owner
//                                                  2026-12-07); ack or nack follows within <seconds>
//     barbairbuild|done|<serial>|<unitId>          AIR   -> FRONT: the gun stands (it is the AIR's unit)
//     barbairbuild|fail|<serial>|<why>             AIR   -> FRONT: the order ended with no gun
//     barbairbuild|cancel|<serial>                 FRONT -> AIR: no longer wanted; the AIR aborts the order
// Owner 2026-12-01: every crew id and task handle is re-resolved and null-checked on each Tick; a crew member that
// died or was taken by other work is put back on the job while free, else replaced by a free one of the same tier;
// a job left with no crew for AirBuildCrewlessSeconds, or past its time, is aborted and reported. T1 air constructors
// are restocked only by AIR's own count rule (air.as, MinT1AirConstructorCount); T2 air constructors on these jobs are
// replaced at once: air.as raises its T2 target by LentT2() while they are away (non-trade jobs only: a traded
// constructor leaves our count, so the count rule rebuilds it). Owner 2026-12-07: a request that finds none free waits
// (Wait / Waiting): air.as adds WantedT1/WantedT2 to its count rules, MakeTask (builder.as) holds a free constructor of
// that tier for the next Tick, and the oldest waiting request takes it.
// tier 1: the AIR's T1 gun (Gauntlet / Agitator / Amputator) by T1 air constructors; tier 2: its T2 gun
// (Rattlesnake / Persecutor / Eviscerator) by T2 air constructors (BAR buildoptions: armca/corca/legca build
// the T1 gun, armaca/coraca/legaca the T2 gun). The requester side lives in air_build_request.as (owner 2026-12-02:
// porc cluster, forward agitator and commander group guns alike).
// Cost: AIR side one owned-unit pass per accepted request and one task check per live job per Tick.
// Owner 2026-12-16: the AIR's own jobs (air_anti_aa_artillery.as: guns against enemy anti-air near home) run here as
// team -1: no messages, no trade, their own crew size and clock; their end is reported to AirAntiAAArtillery::Ended.
#include "../../global.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"

namespace AirArtillery {
    const string MSG = "barbairbuild";

    class Job {
        int serial = -1;
        int team = -1;              // the FRONT that asked
        int tier = 1;
        AIFloat3 site;
        IUnitTask@ task;
        CCircuitDef@ gun;
        array<int> crew;            // air constructor ids on it (re-resolved every Tick)
        int target = -1;            // the frame, once placed
        int until = 0;
        int crewless = -1;          // frame the crew went to zero
        uint want = 0;              // crew size (AirBuildCons for a FRONT's request)
    }
    array<Job@> jobs;
    // owner 2026-12-07: requests that found no free air constructor of their tier, oldest first (bounded: one per
    // FRONT request, dropped when served, cancelled or past AirBuildWaitSeconds)
    class WaitReq {
        int serial = -1;
        int team = -1;
        int tier = 1;
        AIFloat3 site;
        int until = 0;
        CCircuitDef@ gun;           // owner 2026-12-16: the AIR's own request names its gun (null: the tier's first)
        uint want = 0;
        int orderSeconds = 0;
    }
    array<WaitReq@> waiting;

    // team < 0: the AIR's own job (owner 2026-12-16), nobody to tell
    void Send(const string &in msg, int team) { if (team >= 0) AiSendMessage(msg, team); }
    // The AIR's own job or waiting request (team -1) is open
    bool OwnOpen() {
        for (uint j = 0; j < jobs.length(); ++j) if (jobs[j] !is null && jobs[j].team < 0) return true;
        for (uint i = 0; i < waiting.length(); ++i) if (waiting[i] !is null && waiting[i].team < 0) return true;
        return false;
    }

    void Log(const string &in s) { GenericHelpers::LogUtil("[AirArtillery] " + s, 1); }

    CCircuitDef@ GunFor(int tier, CCircuitUnit@ builder) {
        if (builder is null || builder.circuitDef is null) return null;
        const array<string>@ names = tier >= 2 ? Global::RoleSettings::Front::PorcClusterT2Guns : Global::RoleSettings::Front::PorcClusterT1Guns;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null && builder.circuitDef.CanBuild(d) && d.IsAvailable(ai.frame)) return d;
        }
        return null;
    }
    // The task is one of our jobs' orders (air_build.as must not cancel it as an unowned native order)
    bool Ours(IUnitTask@ t) {
        if (t is null) return false;
        for (uint j = 0; j < jobs.length(); ++j) if (jobs[j] !is null && jobs[j].task is t) return true;
        return false;
    }
    bool OnJob(CCircuitUnit@ u) {
        if (u is null) return false;
        if (InCrew(u.id, null)) return true;   // owner 2026-12-04: listed on a crew counts even before its task switches
        if (u.task is null) return false;
        for (uint j = 0; j < jobs.length(); ++j) if (jobs[j] !is null && jobs[j].task !is null && u.task is jobs[j].task) return true;
        return false;
    }
    // Owner 2026-12-04 (Glitters test: one Advanced Construction Aircraft joined requests 6 and 7 in the same Tick,
    // so both were "never placed"): an id on the crew of a job other than `self`.
    bool InCrew(int id, Job@ self) {
        for (uint j = 0; j < jobs.length(); ++j)
            if (jobs[j] !is null && !(jobs[j] is self) && jobs[j].crew.find(id) >= 0) return true;
        return false;
    }
    // An air constructor of ours not on a started frame, not on a job of another system that owns it.
    bool FreeAirCon(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null || !UnitHelpers::IsAirConstructor(u.circuitDef) || u.GetBuildProgress() < 1.0f) return false;
        if (u.task is null || u.task.IsDead()) return true;
        if (u.task.IsExternalControlled() || u.task.GetType() == int(Task::Type::RETREAT) || u.task.GetType() == int(Task::Type::PLAYER)) return false;
        if (LolCannon::IsCrew(u.id) || OnJob(u) || AirPadCrew::Owns(u.id) || EarlyMexUpgraders::IsClaimed(u.id)) return false;
        IBuilderTask@ bt = cast<IBuilderTask>(u.task);
        return bt is null || bt.target is null || bt.GetBuildType() >= int(Task::BuildType::REPAIR);
    }
    // Free air constructors that build `gun` (or, with gun null, the tier's first gun), nearest `site` first;
    // the gun they build is left in crewGun.
    CCircuitDef@ crewGun;
    array<CCircuitUnit@>@ FreeCrew(int tier, CCircuitDef@ gun, const AIFloat3 &in site, uint want) {
        array<CCircuitUnit@> cons;
        array<float> dist;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; ids !is null && i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (!FreeAirCon(u)) continue;
            CCircuitDef@ d = GunFor(tier, u);
            if (d is null || (gun !is null && !(d is gun))) continue;
            @gun = d;
            const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), site);
            uint at = 0;
            while (at < dist.length() && dist[at] <= sq) ++at;
            cons.insertAt(at, u); dist.insertAt(at, sq);
        }
        while (cons.length() > want) cons.removeLast();
        @crewGun = gun;
        return cons;
    }
    // T2 air constructors away on these jobs: air.as builds this many over its own T2 target (owner 2026-12-01)
    int LentT2() {
        int n = 0;
        for (uint j = 0; j < jobs.length(); ++j) if (jobs[j] !is null && jobs[j].tier >= 2 && jobs[j].team >= 0) n += int(jobs[j].crew.length());
        return n;
    }

    // AIR: take a request with up to AirBuildCons free air constructors that can build the tier's gun.
    void Take(int serial, int tier, const AIFloat3 &in site, int fromTeam) {
        if (Global::AISettings::Role != AiRole::AIR || !Global::RoleSettings::Front::AirBuildEnabled) {
            AiSendMessage(MSG + "|nack|" + serial + "|not AIR", fromTeam); return;
        }
        for (uint j = 0; j < jobs.length(); ++j)
            if (jobs[j] !is null && jobs[j].serial == serial && jobs[j].team == fromTeam) return;   // a repeated request
        if (FindWait(serial, fromTeam) >= 0) return;                                               // already queued
        array<CCircuitUnit@>@ cons = FreeCrew(tier, null, site, uint(Global::RoleSettings::Front::AirBuildCons));
        CCircuitDef@ gun = crewGun;
        if (gun is null || cons is null || cons.length() == 0) {
            // owner 2026-12-07: queue it while we can build an air constructor of that tier, else refuse
            const int wait = Global::RoleSettings::Front::AirBuildWaitSeconds;
            // owner 2026-12-07: "oblige the request if the t2 factory is down, and there is not a high priority task
            // like air emergency active"
            if (wait > 0 && AirProduction::EmergencyRecent()) {
                AiSendMessage(MSG + "|nack|" + serial + "|air emergency", fromTeam);
                Log("team " + fromTeam + " request " + serial + ": no free T" + tier + " air constructor and an air/base emergency is on; refused");
                return;
            }
            if (wait > 0 && HasPlant(tier)) {
                WaitReq@ w = WaitReq(); w.serial = serial; w.team = fromTeam; w.tier = tier >= 2 ? 2 : 1; w.site = site;
                w.until = ai.frame + wait * SECOND;
                waiting.insertLast(w);
                AiSendMessage(MSG + "|wait|" + serial + "|" + wait, fromTeam);
                Log("team " + fromTeam + " request " + serial + ": no free T" + w.tier + " air constructor; queued ("
                    + Waiting(w.tier) + " waiting, " + (w.tier >= 2 ? WantedT2() : WantedT1()) + " more being built)");
                return;
            }
            AiSendMessage(MSG + "|nack|" + serial + "|no free T" + tier + " air constructor", fromTeam); return;
        }
        Serve(serial, tier, site, fromTeam, cons, gun);
    }
    // The order (or, with AirBuildTrade, the hand-over) for a request with its crew found
    bool Serve(int serial, int tier, const AIFloat3 &in site, int fromTeam, array<CCircuitUnit@>@ cons, CCircuitDef@ gun,
            uint want = 0, int orderSeconds = 0) {
        if (gun is null || cons is null || cons.length() == 0) { Send(MSG + "|nack|" + serial + "|no free T" + tier + " air constructor", fromTeam); return false; }
        if (Global::RoleSettings::Front::AirBuildTrade && fromTeam >= 0 && fromTeam != ai.teamId) { Trade(serial, tier, site, fromTeam, cons, gun); return true; }
        if (orderSeconds <= 0) orderSeconds = Global::RoleSettings::Front::AirBuildOrderSeconds;
        if (gun.maxThisUnit >= 0 && gun.maxThisUnit <= gun.count) gun.maxThisUnit = gun.count + 1;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH, gun, site, 0.0f, true,
            orderSeconds * SECOND));
        if (t is null || t.IsDead()) { Send(MSG + "|nack|" + serial + "|order refused", fromTeam); return false; }
        // owner 2026-12-02: no native auto-abort (IBuilderTask::UpdatePath drops an unstarted order whose walk is not
        // safe at the builder's power: air constructors at the front, Mescaline 12-02 "never placed" 4 frames after
        // the ack). The job's own timeout, crew replacement and crewless rule end it instead.
        IBuilderTask@ bt0 = cast<IBuilderTask>(t);
        if (bt0 !is null) { bt0.canAutoAbort = false; bt0.siteRadius = Global::RoleSettings::Front::AirBuildSiteDrift; bt0.siteIgnoreThreat = true; }   // owner 2026-12-08
        Job@ j = Job(); j.serial = serial; j.team = fromTeam; j.tier = tier; j.site = site; @j.task = t; @j.gun = gun;
        j.until = ai.frame + orderSeconds * SECOND;
        j.want = want > 0 ? want : uint(Global::RoleSettings::Front::AirBuildCons);
        for (uint i = 0; i < cons.length(); ++i) {
            if (cons[i] is null) continue;
            aiBuilderMgr.AssignTask(cons[i], t);
            j.crew.insertLast(cons[i].id);
        }
        jobs.insertLast(j);
        Send(MSG + "|ack|" + serial + "|" + gun.GetName(), fromTeam);
        Log((fromTeam < 0 ? "own" : "team " + fromTeam) + " request " + serial + ": " + j.crew.length() + " T" + tier + " air constructors build " + gun.GetName()
            + " at (" + int(site.x) + "," + int(site.z) + ")" + (tier >= 2 ? "; T2 air constructors lent " + LentT2() : ""));
        return true;
    }

    // Owner 2026-12-16: the AIR's own request (air_anti_aa_artillery.as). 1: served, 2: queued for a free air
    // constructor (the same wait rules as a FRONT's request), 0: refused (why says so).
    int TakeOwn(int serial, int tier, CCircuitDef@ gun, const AIFloat3 &in site, uint want, int orderSeconds, string &out why) {
        why = "";
        if (gun is null) { why = "no gun"; return 0; }
        array<CCircuitUnit@>@ cons = FreeCrew(tier, gun, site, want);
        if (crewGun !is null && cons !is null && cons.length() > 0) {
            if (Serve(serial, tier, site, -1, cons, gun, want, orderSeconds)) return 1;
            why = "order refused"; return 0;
        }
        const int wait = Global::RoleSettings::Front::AirBuildWaitSeconds;
        if (wait <= 0) { why = "no free T" + tier + " air constructor"; return 0; }
        if (AirProduction::EmergencyRecent()) { why = "no free T" + tier + " air constructor and an air/base emergency is on"; return 0; }
        if (!HasPlant(tier)) { why = "no free T" + tier + " air constructor and no T" + tier + " aircraft plant"; return 0; }
        WaitReq@ w = WaitReq(); w.serial = serial; w.team = -1; w.tier = tier >= 2 ? 2 : 1; w.site = site;
        w.until = ai.frame + wait * SECOND; @w.gun = gun; w.want = want; w.orderSeconds = orderSeconds;
        waiting.insertLast(w);
        Log("own request " + serial + ": no free T" + w.tier + " air constructor for " + gun.GetName() + "; queued ("
            + Waiting(w.tier) + " waiting, " + (w.tier >= 2 ? WantedT2() : WantedT1()) + " more being built)");
        return 2;
    }

    // ---- owner 2026-12-07: waiting requests ----
    // Cost: Waiting/WantedT* walk the queue (a handful at most: one entry per FRONT request); ServeWaiting runs once a
    // Tick and does one FreeCrew pass (owned units) only while a request waits; HoldsFor is one queue pass per
    // MakeTask of an AIR air constructor, returning at once when nothing waits.
    int FindWait(int serial, int team) {
        for (uint i = 0; i < waiting.length(); ++i)
            if (waiting[i] !is null && waiting[i].serial == serial && waiting[i].team == team) return int(i);
        return -1;
    }
    bool HasPlant(int tier) {
        array<string> plants;
        if (tier >= 2) plants = UnitHelpers::GetAllT2AircraftPlants();
        else plants = UnitHelpers::GetAllT1AircraftPlants();
        for (uint i = 0; i < plants.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(plants[i]);
            if (d !is null && d.count > 0) return true;
        }
        return false;
    }
    int Waiting(int tier) {
        int n = 0;
        for (uint i = 0; i < waiting.length(); ++i) if (waiting[i] !is null && waiting[i].tier == (tier >= 2 ? 2 : 1)) ++n;
        return n;
    }
    // air constructors of the tier air.as builds over its own count rule while requests wait (AirBuildWaitExtraCons cap)
    int Wanted(int tier) {
        if (Global::AISettings::Role != AiRole::AIR || Global::RoleSettings::Front::AirBuildWaitSeconds <= 0) return 0;
        const int n = Waiting(tier);
        const int cap = Global::RoleSettings::Front::AirBuildWaitExtraCons;
        return n < cap ? n : (cap > 0 ? cap : 0);
    }
    int WantedT1() { return Wanted(1); }
    // `d` ordered or on a frame, not yet finished (AirProduction orders a waiting request's crew while this is below
    // Wanted). One owned-unit pass, only while a request waits and a plant asks for work.
    int Underway(CCircuitDef@ d) {
        if (d is null) return 0;
        int n = aiFactoryMgr.GetPendingRecruitCount(d);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; ids !is null && i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && u.circuitDef is d && u.GetBuildProgress() < 1.0f) ++n;
        }
        return n;
    }
    int WantedT2() { return Wanted(2); }
    // Builder MakeTask (builder.as): a free air constructor that builds a waiting request's gun stays free for the
    // next Tick (no new frame started meanwhile); false: its usual work
    bool HoldsFor(CCircuitUnit@ u) {
        if (waiting.length() == 0 || u is null || u.circuitDef is null || !UnitHelpers::IsAirConstructor(u.circuitDef)) return false;
        if (!FreeAirCon(u)) return false;
        for (uint i = 0; i < waiting.length(); ++i)
            if (waiting[i] !is null && GunFor(waiting[i].tier, u) !is null) return true;
        return false;
    }
    // Once a Tick: the oldest waiting request whose tier has a free air constructor is served; expired ones refused
    void ServeWaiting() {
        for (int i = int(waiting.length()) - 1; i >= 0; --i) {
            WaitReq@ w = waiting[i];
            if (w is null) { waiting.removeAt(i); continue; }
            if (ai.frame > w.until) {
                Send(MSG + "|nack|" + w.serial + "|no T" + w.tier + " air constructor in "
                    + Global::RoleSettings::Front::AirBuildWaitSeconds + " s", w.team);
                if (w.team < 0) AirAntiAAArtillery::Ended(w.serial, false, "no T" + w.tier + " air constructor came free");
                Log("team " + w.team + " request " + w.serial + ": waited " + Global::RoleSettings::Front::AirBuildWaitSeconds
                    + " s, no T" + w.tier + " air constructor came free; refused");
                waiting.removeAt(i);
            }
        }
        bool tried1 = false, tried2 = false;   // one FreeCrew pass per tier per Tick
        for (uint i = 0; i < waiting.length(); ) {
            WaitReq@ w = waiting[i];
            if (w is null) { waiting.removeAt(i); continue; }
            if ((w.tier >= 2 && tried2) || (w.tier < 2 && tried1)) { ++i; continue; }
            array<CCircuitUnit@>@ cons = FreeCrew(w.tier, w.gun, w.site, w.want > 0 ? w.want : uint(Global::RoleSettings::Front::AirBuildCons));
            CCircuitDef@ gun = crewGun;
            if (gun is null || cons is null || cons.length() == 0) {
                if (w.gun !is null) { ++i; continue; }   // a gun-pinned wait leaves the tier's pass to the others
                if (w.tier >= 2) tried2 = true; else tried1 = true;
                ++i; continue;
            }
            waiting.removeAt(i);   // before Serve: its constructors leave FreeCrew for the next waiting request
            Log((w.team < 0 ? "own" : "team " + w.team) + " request " + w.serial + ": a T" + w.tier + " air constructor came free; served after waiting");
            if (!Serve(w.serial, w.tier, w.site, w.team, cons, gun, w.want, w.orderSeconds) && w.team < 0)
                AirAntiAAArtillery::Ended(w.serial, false, "order refused");
        }
    }
    void CancelWait(int serial, int team) {
        const int at = FindWait(serial, team);
        if (at < 0) return;
        waiting.removeAt(uint(at));
        Log("team " + team + " request " + serial + ": cancelled while waiting");
    }

    // Owner 2026-12-05: "when FRONT asks for an AIR constructor to build an elevated Agitator or a Persecutor, the AIR
    // con should be traded to that FRONT and stay on the job until it's finished. If that con dies, FRONT asks for
    // another, at most once every 20 seconds." The AIR gives the constructors away and keeps no job: the FRONT owns
    // the order, the crew and the re-asks (air_build_request.as). AIR's own count rules (air.as) restock its air
    // constructors. Ack: barbairbuild|ack|<serial>|<def>|<id>,<id>
    void Trade(int serial, int tier, const AIFloat3 &in site, int fromTeam, array<CCircuitUnit@>@ cons, CCircuitDef@ gun) {
        array<CCircuitUnit@> gift;
        string ids;
        for (uint i = 0; i < cons.length(); ++i) {
            if (cons[i] is null) continue;
            gift.insertLast(cons[i]);
            ids += (ids.length() > 0 ? "," : "") + cons[i].id;
        }
        if (gift.length() == 0) { AiSendMessage(MSG + "|nack|" + serial + "|no free T" + tier + " air constructor", fromTeam); return; }
        // the ack first: the FRONT knows the ids before the engine hands them over
        AiSendMessage(MSG + "|ack|" + serial + "|" + gun.GetName() + "|" + ids, fromTeam);
        ai.GiveUnits(gift, fromTeam);
        Log("team " + fromTeam + " request " + serial + ": traded " + gift.length() + " T" + tier + " air constructors (" + ids
            + ") to build " + gun.GetName() + " at (" + int(site.x) + "," + int(site.z) + ")");
    }
    void End(uint i, const string &in kind, const string &in why) {
        Job@ j = jobs[i];
        if (j is null) { jobs.removeAt(i); return; }
        if (j.task !is null && !j.task.IsDead()) aiBuilderMgr.AbortTask(j.task);   // frees the crew for AIR's own work
        if (kind != "") Send(MSG + "|" + kind + "|" + j.serial + "|" + why, j.team);
        if (j.team < 0) AirAntiAAArtillery::Ended(j.serial, kind == "done", why);
        Log("request " + j.serial + " of " + (j.team < 0 ? "our own" : "team " + j.team) + ": " + kind + " (" + why + ")");
        jobs.removeAt(i);
    }

    // owner 2026-12-08: the unplaced order's build spot slid off the asked high ground (engine FindBuildSite moved it)
    bool SlidOff(IBuilderTask@ bt, const AIFloat3 &in site, string &out why) {
        if (bt is null || bt.IsDead() || bt.target !is null) return false;
        const AIFloat3 p = bt.GetBuildPos();
        if (p.x < 0.0f || p.z < 0.0f || site.x < 0.0f) return false;
        const float drift = Global::RoleSettings::Front::AirBuildSiteDrift;
        const float drop = aiTerrainMgr.GetOriginalElevation(site) - aiTerrainMgr.GetOriginalElevation(p);
        if (MapHelpers::SqDist(p, site) <= drift * drift && drop < Global::RoleSettings::Front::AirBuildSiteDrop) return false;
        why = "order moved off the high ground to (" + int(p.x) + "," + int(p.z) + "), " + int(sqrt(MapHelpers::SqDist(p, site)))
            + " away, " + int(drop) + " lower";
        return true;
    }

    // AIR: keep each crew on its job, replace lost members, report each job's end once.
    void Tick() {
        AirAntiAAArtillery::Tick();   // owner 2026-12-16: AIR's own guns against enemy anti-air near home
        if (waiting.length() > 0) ServeWaiting();
        for (int i = int(jobs.length()) - 1; i >= 0; --i) {
            Job@ j = jobs[i];
            if (j is null) { jobs.removeAt(i); continue; }
            IBuilderTask@ bt = cast<IBuilderTask>(j.task);
            if (bt !is null && !bt.IsDead() && bt.target !is null) j.target = bt.target.id;
            string slid;
            if (j.target < 0 && SlidOff(bt, j.site, slid)) { End(uint(i), "fail", slid); continue; }
            if (j.task is null || j.task.IsDead() || ai.frame > j.until) {
                CCircuitUnit@ g = j.target >= 0 ? ai.GetTeamUnit(j.target) : null;
                if (g !is null && g.circuitDef !is null && g.GetBuildProgress() >= 1.0f) End(uint(i), "done", "" + g.id);
                else End(uint(i), "fail", j.target >= 0 ? "frame left unfinished" : "never placed");
                continue;
            }
            // the crew: dead -> dropped; taken by other work -> back on the job when free
            for (int k = int(j.crew.length()) - 1; k >= 0; --k) {
                CCircuitUnit@ u = ai.GetTeamUnit(j.crew[k]);
                if (u is null || u.circuitDef is null) { j.crew.removeAt(k); continue; }
                if (u.task is j.task) continue;
                if (InCrew(u.id, j)) { j.crew.removeAt(k); continue; }   // another job holds it
                j.crew.removeAt(k);                                        // FreeAirCon must not see it as ours
                if (FreeAirCon(u)) { aiBuilderMgr.AssignTask(u, j.task); j.crew.insertAt(k, u.id); }
            }
            const uint want = j.want > 0 ? j.want : uint(Global::RoleSettings::Front::AirBuildCons);
            if (j.crew.length() < want) {
                array<CCircuitUnit@>@ more = FreeCrew(j.tier, j.gun, j.site, want - j.crew.length());
                for (uint m = 0; more !is null && m < more.length(); ++m) {
                    if (more[m] is null) continue;
                    aiBuilderMgr.AssignTask(more[m], j.task);
                    j.crew.insertLast(more[m].id);
                    Log("request " + j.serial + ": " + more[m].circuitDef.GetName() + " " + more[m].id + " joins the crew");
                }
            }
            if (j.crew.length() > 0) { j.crewless = -1; continue; }
            if (j.crewless < 0) j.crewless = ai.frame;
            else if (ai.frame - j.crewless > Global::RoleSettings::Front::AirBuildCrewlessSeconds * SECOND) End(uint(i), "fail", "no air constructor left");
        }
    }

    bool HandleMessage(const string &in msg, int fromTeamId) {
        if (msg.findFirst(MSG + "|") != 0) return false;
        array<string>@ p = msg.split("|");
        if (p is null || p.length() < 3) return true;
        const int serial = parseInt(p[2]);
        if (p[1] == "req" && p.length() >= 6) {
            Take(serial, parseInt(p[3]), AIFloat3(parseFloat(p[4]), 0.0f, parseFloat(p[5])), fromTeamId);
        } else if (p[1] == "cancel") {
            CancelWait(serial, fromTeamId);
            for (uint j = 0; j < jobs.length(); ++j)
                if (jobs[j] !is null && jobs[j].serial == serial && jobs[j].team == fromTeamId) { End(j, "", "cancelled by team " + fromTeamId); break; }
        } else {
            AirBuildRequest::Reply(p[1], serial, p.length() >= 4 ? p[3] : "", p.length() >= 5 ? p[4] : "", fromTeamId);
        }
        return true;
    }
}