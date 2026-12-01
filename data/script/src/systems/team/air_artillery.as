// Air constructors build a FRONT's static artillery on high ground its ground builders cannot reach
// (owner, 2026-12-01).
//
// Owner: "test situations where a constructor cannot get there, but requesting air for 2 air cons and tasking
// them to build in that location would work. In such a case, a special nano turret should be placed by
// commander-group t1 con that is in range of that new construction."
//
// Protocol over AiSendMessage (allies only, Team::HandleMessage):
//     barbairbuild|req|<serial>|<tier>|<x>|<z>     FRONT -> one AIR (nearest by start, Team::Roster)
//     barbairbuild|ack|<serial>|<def>              AIR   -> FRONT: AirBuildCons air constructors are on it
//     barbairbuild|nack|<serial>|<why>             AIR   -> FRONT: none free; the FRONT tries the next AIR
//     barbairbuild|done|<serial>|<unitId>          AIR   -> FRONT: the gun stands (it is the AIR's unit)
//     barbairbuild|fail|<serial>|<why>             AIR   -> FRONT: the order ended with no gun
// tier 1: the AIR's T1 gun (Gauntlet / Agitator / Amputator) by T1 air constructors; tier 2: its T2 gun
// (Rattlesnake / Persecutor / Eviscerator) by T2 air constructors (BAR buildoptions: armca/corca/legca build
// the T1 gun, armaca/coraca/legaca the T2 gun). The requester side lives in front_porc_cluster_counter.as.
// Cost: AIR side one owned-unit pass per accepted request and one task check per live job per Tick.
#include "../../global.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"

namespace AirArtillery {
    const string MSG = "barbairbuild";

    class Job {
        int serial = -1;
        int team = -1;              // the FRONT that asked
        AIFloat3 site;
        IUnitTask@ task;
        int target = -1;            // the frame, once placed
        int until = 0;
    }
    array<Job@> jobs;

    void Log(const string &in s) { GenericHelpers::LogUtil("[AirArtillery] " + s, 1); }

    CCircuitDef@ GunFor(int tier, CCircuitUnit@ builder) {
        const array<string>@ names = tier >= 2 ? Global::RoleSettings::Front::PorcClusterT2Guns : Global::RoleSettings::Front::PorcClusterT1Guns;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null && builder.circuitDef.CanBuild(d) && d.IsAvailable(ai.frame)) return d;
        }
        return null;
    }
    // An air constructor of ours not on a started frame, not on a job of another system that owns it.
    bool FreeAirCon(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null || !UnitHelpers::IsAirConstructor(u.circuitDef) || u.GetBuildProgress() < 1.0f) return false;
        if (u.task is null || u.task.IsDead()) return true;
        if (u.task.IsExternalControlled() || u.task.GetType() == int(Task::Type::RETREAT) || u.task.GetType() == int(Task::Type::PLAYER)) return false;
        if (LolCannon::IsCrew(u.id)) return false;
        for (uint j = 0; j < jobs.length(); ++j) if (jobs[j] !is null && u.task is jobs[j].task) return false;
        IBuilderTask@ bt = cast<IBuilderTask>(u.task);
        return bt is null || bt.target is null || bt.GetBuildType() >= int(Task::BuildType::REPAIR);
    }

    // AIR: take a request with up to AirBuildCons free air constructors that can build the tier's gun.
    void Take(int serial, int tier, const AIFloat3 &in site, int fromTeam) {
        if (Global::AISettings::Role != AiRole::AIR || !Global::RoleSettings::Front::AirBuildEnabled) {
            AiSendMessage(MSG + "|nack|" + serial + "|not AIR", fromTeam); return;
        }
        array<Id>@ ids = ai.GetOwnedUnitIds();
        array<CCircuitUnit@> cons;
        array<float> dist;
        CCircuitDef@ gun = null;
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
        if (gun is null || cons.length() == 0) { AiSendMessage(MSG + "|nack|" + serial + "|no free air constructor", fromTeam); return; }
        if (gun.maxThisUnit >= 0 && gun.maxThisUnit <= gun.count) gun.maxThisUnit = gun.count + 1;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH, gun, site, 0.0f, true,
            Global::RoleSettings::Front::AirBuildOrderSeconds * SECOND));
        if (t is null) { AiSendMessage(MSG + "|nack|" + serial + "|order refused", fromTeam); return; }
        const uint n = uint(Global::RoleSettings::Front::AirBuildCons) < cons.length() ? uint(Global::RoleSettings::Front::AirBuildCons) : cons.length();
        for (uint i = 0; i < n; ++i) aiBuilderMgr.AssignTask(cons[i], t);
        Job@ j = Job(); j.serial = serial; j.team = fromTeam; j.site = site; @j.task = t;
        j.until = ai.frame + Global::RoleSettings::Front::AirBuildOrderSeconds * SECOND;
        jobs.insertLast(j);
        AiSendMessage(MSG + "|ack|" + serial + "|" + gun.GetName(), fromTeam);
        Log("team " + fromTeam + " request " + serial + ": " + n + " air constructors build " + gun.GetName()
            + " at (" + int(site.x) + "," + int(site.z) + ")");
    }

    // AIR: report each job's end once.
    void Tick() {
        for (int i = int(jobs.length()) - 1; i >= 0; --i) {
            Job@ j = jobs[i];
            if (j is null) { jobs.removeAt(i); continue; }
            IBuilderTask@ bt = cast<IBuilderTask>(j.task);
            if (bt !is null && !bt.IsDead() && bt.target !is null) j.target = bt.target.id;
            const bool dead = j.task is null || j.task.IsDead() || ai.frame > j.until;
            if (!dead) continue;
            CCircuitUnit@ g = j.target >= 0 ? ai.GetTeamUnit(j.target) : null;
            if (g !is null && g.GetBuildProgress() >= 1.0f) {
                AiSendMessage(MSG + "|done|" + j.serial + "|" + g.id, j.team);
                Log("request " + j.serial + " of team " + j.team + ": " + g.circuitDef.GetName() + " " + g.id + " stands");
            } else {
                AiSendMessage(MSG + "|fail|" + j.serial + "|" + (j.target >= 0 ? "frame left unfinished" : "never placed"), j.team);
                Log("request " + j.serial + " of team " + j.team + ": ended with no gun");
            }
            jobs.removeAt(i);
        }
    }

    bool HandleMessage(const string &in msg, int fromTeamId) {
        if (msg.findFirst(MSG + "|") != 0) return false;
        array<string>@ p = msg.split("|");
        if (p.length() < 3) return true;
        const int serial = parseInt(p[2]);
        if (p[1] == "req" && p.length() >= 6) {
            Take(serial, parseInt(p[3]), AIFloat3(parseFloat(p[4]), 0.0f, parseFloat(p[5])), fromTeamId);
        } else {
            FrontPorcClusterCounter::AirReply(p[1], serial, p.length() >= 4 ? p[3] : "", fromTeamId);
        }
        return true;
    }
}
