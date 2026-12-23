// Owner 2026-12-17: "In order to speed up our idle rezbots that are waiting for orders, when rezbots of an AI
// number 3 or more, give them more bulk rez & reclaim orders IE the same order given to 3-10 at once and with
// an emphasis that we never have an idle rezbot for more than 2 seconds."
//
// Every economy update (1 s) each own rez bot (armrectr Lazarus / cornecro Graverobber / legrezbot Zagreus,
// checked in units.json) that stands idle gets an area order through the native FindBulkRecoveryTask: it
// joins a live bulk order within 4 x AreaRadius that has a worker and fewer than GroupMax, or opens a new one
// on the richest safe wreck cluster. Idle bots standing together therefore share one order (3-10 at once),
// Crew bots never join these orders and never get one: owner 2026-12-17 "respect the special rezbots that heal
// battlegroups or pick up wreckage (rez or reclaim) from battlegroups. They should get their own special bulk
// orders" (defend repair crew: shared repair orders; salvage crew: one area order per crew, its own pool;
// the native battle group rezzer leases are FIGHTER tasks and never idle here).
// and the engine walks each bot wreck to wreck inside the circle without a stop to ask between wrecks.
// A bot is idle when it has no task or sits in the native idle task (the native picker found nothing: the
// fast re-task after a job already ran). Bots other programs hold (defend repair crew, salvage crew,
// commander group, player, retreat, fighter leases, external control) are left alone.
// Rez rule (as the salvage crew): metal storage >= FullMetal: resurrect only; energy >= RezEnergy: resurrect
// wrecks worth RezMinMetal or more, reclaim the rest; else reclaim. Inside short porc reach always reclaim.
// Cost: O(rez bots) per second plus one native search per idle bot (no job: retried after NoJobRetrySeconds).
#include "../../settings/shared/rez_bulk.as"

namespace RezBulk {
    array<string> names;
    dictionary idleSince;   // rez bot id -> first frame seen idle
    dictionary retryAt;     // rez bot id -> frame of the next search after none was found
    int nextTick = 0, nextCensus = 0;
    int joins = 0, opened = 0, none = 0, idleBotSeconds = 0, botSeconds = 0, longIdle = 0, maxIdleFrames = 0;

    void Log(const string &in m) {
        if (Global::RezBulk::Log > 0) GenericHelpers::LogUtil("[RezBulk] " + m, 1);
    }
    string P(const AIFloat3 &in p) { return "" + int(p.x) + "," + int(p.z); }

    bool IsRez(const CCircuitDef@ d) {
        if (names.length() == 0) names = UnitHelpers::GetAllRezBots();
        return d !is null && names.find(d.GetName()) >= 0;
    }

    bool Idle(CCircuitUnit@ u) {
        IUnitTask@ t = u.task;
        return t is null || t.GetType() == int(Task::Type::IDLE);
    }

    bool HeldElsewhere(CCircuitUnit@ u) {
        if (DefensiveGroups::CrewOwner(u.id) !is null || DefendSalvage::Owns(u.id) || CommanderGroup::Owns(u.id)) return true;
        IUnitTask@ t = u.task;
        return t !is null && t.IsExternalControlled();
    }

    int Mode() {
        const float ms = aiEconomyMgr.metal.storage, es = aiEconomyMgr.energy.storage;
        const float metal = ms > 0.0f ? aiEconomyMgr.metal.current / ms : 0.0f;
        const float energy = es > 0.0f ? aiEconomyMgr.energy.current / es : 0.0f;
        if (metal >= Global::RezBulk::FullMetal) return 2;
        return energy >= Global::RezBulk::RezEnergy ? 1 : 0;
    }

    void Tick() {
        if (ai.frame < nextTick) return;   // the census also runs with Enabled=false (A/B baseline)
        nextTick = ai.frame + SECOND;
        array<CCircuitUnit@> bots;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f || !IsRez(u.circuitDef)) continue;
            bots.insertLast(u);
        }
        botSeconds += int(bots.length());
        const bool few = int(bots.length()) < Global::RezBulk::MinBots;
        const int mode = Mode();
        int idleNow = 0;
        for (uint i = 0; i < bots.length(); ++i) {
            CCircuitUnit@ u = bots[i];
            const string key = "" + u.id;
            if (!Idle(u) || HeldElsewhere(u)) { idleSince.delete(key); continue; }
            ++idleNow;
            int64 since = ai.frame;
            if (!idleSince.get(key, since)) idleSince.set(key, since);
            const int idleFrames = ai.frame - int(since);
            if (idleFrames > maxIdleFrames) maxIdleFrames = idleFrames;
            if (idleFrames > 2 * SECOND) ++longIdle;
            if (!Global::RezBulk::Enabled || few) continue;
            int64 retry = 0;
            if (retryAt.get(key, retry) && ai.frame < int(retry)) continue;
            IUnitTask@ t = aiBuilderMgr.FindBulkRecoveryTask(u, u.GetPos(ai.frame), Global::RezBulk::SearchRadius, Global::RezBulk::AreaRadius,
                Global::RezBulk::RezMinMetal, Global::RezBulk::ReachMargin, mode, Global::RezBulk::JobSeconds,
                Global::RezBulk::GroupMax, 0);   // pool 0: the general orders (crews have their own pools)
            if (t is null) {
                ++none;
                retryAt.set(key, int64(ai.frame + Global::RezBulk::NoJobRetrySeconds * SECOND));
                continue;
            }
            retryAt.delete(key);
            IBuilderTask@ b = cast<IBuilderTask>(t);
            const bool fresh = (b is null) || b.GetUnits().length() == 0;
            if (fresh) ++opened; else ++joins;
            aiBuilderMgr.AssignTask(u, t);
            idleSince.delete(key);
            if (b !is null)
                Log((fresh ? "opens " : "joins ") + (Task::BuildType(b.GetBuildType()) == Task::BuildType::RESURRECT ? "resurrect" : "reclaim")
                    + " area at " + P(b.GetBuildPos()) + ": " + u.circuitDef.GetName() + " " + u.id
                    + " (idle " + (idleFrames / SECOND) + " s, mode " + mode + ", on it " + b.GetUnits().length() + ")");
        }
        idleBotSeconds += idleNow;
        Census(int(bots.length()), idleNow);
    }

    void Census(int bots, int idleNow) {
        if (ai.frame < nextCensus) return;
        nextCensus = ai.frame + 60 * SECOND;
        Log("census bots=" + bots + " idleNow=" + idleNow + " idleBotSeconds=" + idleBotSeconds + "/" + botSeconds
            + " over2s=" + longIdle + " maxIdle=" + (maxIdleFrames / SECOND) + "s opened=" + opened + " joins=" + joins
            + " none=" + none);
        maxIdleFrames = 0;
    }

    void Load() { idleSince.deleteAll(); retryAt.deleteAll(); nextTick = 0; nextCensus = 0; }
}
