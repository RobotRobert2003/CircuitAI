#include "../../global.as"
#include "../../task.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
/******************************************************************************

TECH REZ BOT SWEEP (owner 2026-12-06)

Owner: TECH used to build a rez bot early that reclaimed the map's metal rocks,
then its trees, to fuel its economy; maps like Rosetta now keep their rocks.
Before the experimental build (a86aab222, 2026-09-21) every TECH builder ran
native's builder logic, where a rez bot took the reclaim jobs native offers for
map features. Since then TECH's builders answer only to TechBuild::MakeTask
(D-066), and native's rez bot map metal (7749f9dcc) never reaches them, so a
TECH rez bot, if the lab made one at all, only assisted or waited.

  factory  TECH's T1 bot lab makes RezSweepBots rez bots (Lazarus armrectr,
           Graverobber cornecro, Zagreus legrezbot) once its opening
           constructors stand, while the map holds RezSweepMinMapMetal of
           reclaimable metal or RezSweepMinMapEnergy of energy on threat-free
           ground within RezSweepRadius of the start (CBuilderManager::
           GetSweepValue, checked every RezSweepValueSeconds).
  builder  a TECH rez bot asks CBuilderManager::FindSweepTask first: the
           nearest safe metal feature (rocks, heaps, wrecks), and only once
           none is left the nearest safe tree; one area reclaim (CONTROL, the
           engine takes metal first in the circle), rez bots only. Safe =
           threat-free spot, the whole circle outside 90% of the reach of seen
           or ghost enemy porc and the straight leg clear of it (the rez bot
           keep-out of 5818923a7), reachable on a safe path. Nothing to sweep:
           TECH's usual builder rows (assist) as before.

Cost: Wanted is O(1) between value checks; a value check is O(F) over the
C++ feature snapshot (refreshed at most every 3 s). BuilderTask is O(F log F)
for the candidate sort, at most every RezSweepAskSeconds per rez bot, with at
most 12 path queries.

******************************************************************************/
namespace TechRezSweep {

    float metalValue = 0.0f;
    float energyValue = 0.0f;
    int valueAt = -1000000;
    int lastWant = -1;
    dictionary askAt;   // rez bot id -> frame of its next scan

    bool IsRezBot(const CCircuitDef@ d)
    {
        if (d is null) return false;
        const string n = d.GetName();
        return n == "armrectr" || n == "cornecro" || n == "legrezbot";
    }

    void RefreshValue()
    {
        if (ai.frame - valueAt < Global::RoleSettings::Tech::RezSweepValueSeconds * SECOND) return;
        valueAt = ai.frame;
        const AIFloat3 start = Global::Map::StartPos;
        const float r = Global::RoleSettings::Tech::RezSweepRadius;
        metalValue = aiBuilderMgr.GetSweepValue(start, r, false);
        energyValue = aiBuilderMgr.GetSweepValue(start, r, true);
        const bool want = metalValue >= Global::RoleSettings::Tech::RezSweepMinMapMetal
            || energyValue >= Global::RoleSettings::Tech::RezSweepMinMapEnergy;
        if ((want ? 1 : 0) != lastWant) {   // one line when the gate opens or closes
            lastWant = want ? 1 : 0;
            GenericHelpers::LogUtil("[TECH][RezSweep] map value within " + int(r) + " of (" + int(start.x) + "," + int(start.z)
                + "): metal " + int(metalValue) + " energy " + int(energyValue) + " (map-wide metal "
                + int(aiBuilderMgr.GetSweepValue(start, 1.0e6f, false)) + " energy " + int(aiBuilderMgr.GetSweepValue(start, 1.0e6f, true))
                + ")" + (want ? ": rez bots wanted" : ": none wanted"), 1);
        }
    }

    // Rez bots TECH wants now (0: none).
    int Wanted()
    {
        if (!Global::RoleSettings::Tech::RezSweep) return 0;
        RefreshValue();
        if (metalValue < Global::RoleSettings::Tech::RezSweepMinMapMetal
            && energyValue < Global::RoleSettings::Tech::RezSweepMinMapEnergy) return 0;
        return Global::RoleSettings::Tech::RezSweepBots;
    }

    // Keeps the rez bot cap at least the sweep's count (Tech_IncomeBuilderLimits
    // resets it from income every economy update).
    int Cap(int incomeCap)
    {
        const int want = Wanted();
        return want > incomeCap ? want : incomeCap;
    }

    // T1 bot lab: one rez bot per ask while fewer than Wanted stand or are queued.
    IUnitTask@ FactoryTask(CCircuitUnit@ lab)
    {
        if (lab is null || lab.circuitDef is null || !UnitHelpers::IsT1BotLab(lab.circuitDef.GetName())) return null;
        const int want = Wanted();
        if (want <= 0) return null;
        array<string> names = UnitHelpers::GetRezBots(UnitHelpers::GetSideForUnitName(lab.circuitDef.GetName()));
        if (names.length() == 0) return null;
        CCircuitDef@ rez = ai.GetCircuitDef(names[0]);
        if (rez is null || !rez.IsAvailable(ai.frame)) return null;
        const int have = rez.count + aiFactoryMgr.GetPendingRecruitCount(rez);
        if (have >= want) return null;
        if (rez.maxThisUnit < want) rez.maxThisUnit = want;
        GenericHelpers::LogUtil("[TECH][RezSweep] " + lab.circuitDef.GetName() + " " + lab.id + ": rez bot " + (have + 1)
            + " of " + want + " (map metal " + int(metalValue) + ", energy " + int(energyValue) + ")", 1);
        return aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, rez, lab.GetPos(ai.frame), 64.f));
    }

    // The throwaway T1 lab's reclaim (lab.t1.reclaim) waits while it still owes
    // sweep rez bots, until RezSweepLabHoldSeconds.
    bool HoldLab(CCircuitUnit@ lab)
    {
        if (lab is null || lab.circuitDef is null) return false;
        if (ai.frame >= Global::RoleSettings::Tech::RezSweepLabHoldSeconds * SECOND) return false;
        const int want = Wanted();
        if (want <= 0) return false;
        array<string> names = UnitHelpers::GetRezBots(UnitHelpers::GetSideForUnitName(lab.circuitDef.GetName()));
        if (names.length() == 0) return false;
        CCircuitDef@ rez = ai.GetCircuitDef(names[0]);
        if (rez is null) return false;
        return rez.count < want;
    }

    // A TECH rez bot: its sweep circle, or null for TECH's usual rows.
    IUnitTask@ BuilderTask(CCircuitUnit@ u)
    {
        if (!Global::RoleSettings::Tech::RezSweep || u is null || !IsRezBot(u.circuitDef)) return null;
        const string key = "" + u.id;
        int64 next = 0;
        if (askAt.get(key, next) && ai.frame < int(next)) {
            // Between scans: keep a sweep circle it already holds.
            IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
            if (cur !is null && Task::BuildType(cur.GetBuildType()) == Task::BuildType::RECLAIM && cur.target is null) return u.task;
            return null;
        }
        askAt.set(key, int64(ai.frame + Global::RoleSettings::Tech::RezSweepAskSeconds * SECOND));
        return aiBuilderMgr.FindSweepTask(u, Global::Map::StartPos, Global::RoleSettings::Tech::RezSweepRadius,
            Global::RoleSettings::Tech::RezSweepMetalArea, Global::RoleSettings::Tech::RezSweepEnergyArea,
            Global::RoleSettings::Tech::RezSweepMinMetal, Global::RoleSettings::Tech::RezSweepMinEnergy);
    }
}
