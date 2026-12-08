// Owner 2026-12-07: Fatboy battle groups. Settings: settings/shared/fatboy_group.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../settings/shared/fatboy_group.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../construction/lifecycle.as"

/******************************************************************************

FATBOY BATTLE GROUP

Owner 2026-12-07: "If 2 fatboys from the same AI are alive and near each other,
form a battlegroup with them, 1 radar 2 jammers and 2 flak, and 4 sharpshooters,
that then attacks down their lane in the normal artillery battlegroup fashion."

Once FatboyCount (2) free Fatboys (armfboy) of this AI stand within ClusterRadius
of each other, a finished Armada T2 bot lab (armalab) of ours opens one native
battle squad (behaviour.json "squad_formations" t2_fatboy,
control/group/BattleSquads.h) and

  - hands it the Fatboys of the densest such cluster (at most FatboyMax); they
    walk to the squad's rally RallyOffset off the lab and wait there;
  - queues SniperCount Sharpshooters (armsnipe), RadarCount Compass (armmark),
    JammerCount Smuggler (armaser) and FlakCount Archangel (armaak), with the
    unit caps of those kinds lifted while they are owed (SquadUtility::Hold).

The template ranks them: the Fatboys (700 range, 7,800 hp) are the screen in
front, the radar, jammers and flak in the middle, the Sharpshooters (900 range,
580 hp) at the back at their reach. Once every queued unit is out or the gather
time passes, the squad launches as an ordinary artillery battle group: it is
tracked down its lane (BattleSquads::Track + KeepLane, as the T1 vehicle
artillery groups), seeks the nearest armed contact, fires first, pulls back
300-500 elmos when overwhelmed, merges, breaks up and walks home as the others.

Free Fatboy: as T1VehArtyGroup::Free - finished, ours, in no battle squad, script
squad or commander group, not retreating, under no player order or external
control and on no script route. FRONT's own T2 artillery squads (which already
pair Fatboys with Sharpshooters) keep theirs. One group gathers per AI at a time.

Cost: the Fatboy index is kept on UnitAdded/UnitRemoved (O(1) each). The count
runs at most once per CheckSeconds from an armalab's ask: O(F) for F Fatboys to
filter, O(F^2) for the cluster (F is small). Commands: the queued recruits and
one transfer per claimed Fatboy, once per group.

******************************************************************************/

namespace FatboyGroup {
    array<int> fatboys;        // our finished Fatboys (index)
    int squad = -1;            // the gathering native squad, -1 none
    int plantId = -1;
    int started = -1;
    int deadline = -1;
    int nextCheck = 0;
    int groups = 0;
    array<int> slots;          // def ids still to come out of the lab
    array<string> slotNames;   // their names, for the cap holds
    array<int> members;        // ids we handed to the squad
    AIFloat3 rally;
    // Recruits still in the lab queue when the squad launched at its deadline join the launched squad
    // as they come out (the lab interleaves other work), until lateUntil; their cap holds stay till then.
    int lateSquad = -1;
    int latePlant = -1;
    int lateStarted = -1;
    int lateUntil = -1;
    array<int> lateSlots;
    array<string> lateNames;

    bool Enabled() {
        return Global::FatboyGroup::Enabled && BattleSquads::Has(Global::FatboyGroup::Template);
    }

    // A recruit this group is still waiting for: other owners (the commander group's jammer seat) must leave it.
    bool Wants(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null || members.find(unit.id) >= 0) return false;
        const int producer = unit.GetProducerId();
        if (squad >= 0 && producer == plantId && unit.GetProductionFrame() >= started && slots.find(unit.circuitDef.id) >= 0) return true;
        return lateSquad >= 0 && producer == latePlant && unit.GetProductionFrame() >= lateStarted && lateSlots.find(unit.circuitDef.id) >= 0;
    }

    void LateAdded(CCircuitUnit@ unit) {
        if (lateSquad < 0 || unit.GetProducerId() != latePlant || unit.GetProductionFrame() < lateStarted) return;
        const int k = lateSlots.find(unit.circuitDef.id);
        if (k < 0) return;
        if (aiMilitaryMgr.BattleSquadSize(lateSquad) < 0) { DropLate(); return; }
        if (!aiMilitaryMgr.BattleSquadAdd(lateSquad, unit)) return;
        SquadUtility::Unhold(lateNames[uint(k)]);
        lateSlots.removeAt(uint(k));
        lateNames.removeAt(uint(k));
        members.insertLast(unit.id);
        GenericHelpers::LogUtil("[FatboyGroup] squad " + lateSquad + ": " + unit.circuitDef.GetName() + " " + unit.id
            + " joined after launch, " + lateSlots.length() + " still to come", 1);
        if (lateSlots.length() == 0) lateSquad = -1;
    }

    void DropLate() {
        SquadUtility::UnholdAll(lateNames);
        lateSlots.resize(0);
        lateNames.resize(0);
        lateSquad = -1;
    }

    void UnitAdded(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null) return;
        if (unit.circuitDef.GetName() == "armfboy" && fatboys.find(unit.id) < 0) fatboys.insertLast(unit.id);
        if (members.find(unit.id) < 0) LateAdded(unit);
        if (squad < 0 || unit.GetProducerId() != plantId || unit.GetProductionFrame() < started) return;
        if (members.find(unit.id) >= 0) return;
        const int k = slots.find(unit.circuitDef.id);
        if (k < 0) return;
        if (!aiMilitaryMgr.BattleSquadAdd(squad, unit)) return;
        SquadUtility::Unhold(slotNames[uint(k)]);
        slots.removeAt(uint(k));
        slotNames.removeAt(uint(k));
        members.insertLast(unit.id);
        GenericHelpers::LogUtil("[FatboyGroup] squad " + squad + ": " + unit.circuitDef.GetName() + " " + unit.id + " joined, "
            + slots.length() + " to come", 1);
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (unit is null) return;
        const int a = fatboys.find(unit.id);
        if (a >= 0) fatboys.removeAt(uint(a));
        const int m = members.find(unit.id);
        if (m >= 0) members.removeAt(uint(m));
    }

    void Drop() {
        SquadUtility::UnholdAll(slotNames);
        slots.resize(0);
        slotNames.resize(0);
    }

    // Queue `count` of `name` at lab `u`, cap lifted first (a capped kind would read unavailable); the count queued.
    int Queue(CCircuitUnit@ u, const string &in name, int count, const AIFloat3 &in at, IUnitTask@ &out first) {
        @first = null;
        CCircuitDef@ d = ai.GetCircuitDef(name);
        if (d is null || count <= 0 || !u.circuitDef.CanBuild(d)) return 0;
        SquadUtility::Hold(d, count);
        if (!d.IsAvailable(ai.frame)) { for (int i = 0; i < count; ++i) SquadUtility::Unhold(name); return 0; }
        int queued = 0;
        for (int i = 0; i < count; ++i) {
            IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, d, at, 64.f));
            if (r is null) { SquadUtility::Unhold(name); continue; }
            if (first is null) @first = r;
            slots.insertLast(d.id);
            slotNames.insertLast(name);
            ++queued;
        }
        return queued;
    }

    // Factory MakeTask for an Armada T2 bot lab: start a group once FatboyCount free Fatboys stand together.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ u) {
        if (squad >= 0 || u is null || u.circuitDef is null || ai.frame < nextCheck) return null;
        if (u.circuitDef.GetName() != "armalab" || u.GetBuildProgress() < 1.0f || Lifecycle::IsRetiring(u) || !Enabled()) return null;
        nextCheck = ai.frame + AiMax(1, Global::FatboyGroup::CheckSeconds) * SECOND;
        const int need = AiMax(1, Global::FatboyGroup::FatboyCount);
        if (int(fatboys.length()) < need) return null;
        array<int> cand;
        array<AIFloat3> pos;
        for (uint i = 0; i < fatboys.length(); ++i) {
            CCircuitUnit@ f = ai.GetTeamUnit(fatboys[i]);
            if (!T1VehArtyGroup::Free(f)) continue;
            cand.insertLast(f.id);
            pos.insertLast(f.GetPos(ai.frame));
        }
        if (int(cand.length()) < need) return null;
        // the densest cluster: the Fatboy with the most others within ClusterRadius
        const float r2 = Global::FatboyGroup::ClusterRadius * Global::FatboyGroup::ClusterRadius;
        int best = -1, bestCount = 0;
        for (uint i = 0; i < cand.length(); ++i) {
            int n = 0;
            for (uint j = 0; j < cand.length(); ++j) if (pos[i].SqDistance2D(pos[j]) <= r2) ++n;
            if (n > bestCount) { bestCount = n; best = int(i); }
        }
        if (best < 0 || bestCount < need) return null;

        const AIFloat3 at = u.GetPos(ai.frame);
        rally = BattleSquads::RallyFrom(at, Global::FatboyGroup::RallyOffset);
        squad = aiMilitaryMgr.BattleSquadCreate(Global::FatboyGroup::Template, "fatboy group " + (groups + 1), rally);
        if (squad < 0) return null;
        ++groups;
        DropLate();   // a new group's recruits must not be mistaken for the last group's stragglers
        plantId = u.id; started = ai.frame;
        slots.resize(0); slotNames.resize(0); members.resize(0);
        string guns = "";
        int taken = 0;
        const int cap = AiMax(need, Global::FatboyGroup::FatboyMax);
        for (uint i = 0; i < cand.length() && taken < cap; ++i) {
            if (pos[uint(best)].SqDistance2D(pos[i]) > r2) continue;
            CCircuitUnit@ f = ai.GetTeamUnit(cand[i]);
            if (f is null || !aiMilitaryMgr.BattleSquadAdd(squad, f)) continue;
            members.insertLast(f.id);
            ++taken;
            IUnitTask@ route = aiMilitaryMgr.BattleSquadTask(f);
            if (route !is null && f.task !is route) aiMilitaryMgr.TransferUnit(f, route);
            guns += (guns == "" ? "" : ", ") + f.id;
        }
        if (taken < need) {
            // a Fatboy refused the squad: give the rest back rather than gather a group below the trigger
            GenericHelpers::LogUtil("[FatboyGroup] squad " + squad + ": only " + taken + " Fatboy(s) joined, released", 1);
            aiMilitaryMgr.BattleSquadRelease(squad);
            squad = -1;
            members.resize(0);
            return null;
        }
        array<string> names = {"armsnipe", "armmark", "armaser", "armaak"};   // Sharpshooter, Compass, Smuggler, Archangel
        array<int> counts = {Global::FatboyGroup::SniperCount, Global::FatboyGroup::RadarCount,
            Global::FatboyGroup::JammerCount, Global::FatboyGroup::FlakCount};
        IUnitTask@ first = null;
        string queued = "";
        for (uint k = 0; k < names.length(); ++k) {
            IUnitTask@ r = null;
            const int n = Queue(u, names[k], AiMax(0, counts[k]), at, r);
            if (first is null) @first = r;
            if (n > 0) queued += (queued == "" ? "" : ", ") + n + " " + names[k];
        }
        const int gather = AiMin(AiMax(30, Global::FatboyGroup::GatherMaxSeconds),
            AiMax(30, Global::FatboyGroup::GatherSeconds) + int(slots.length()) * AiMax(0, Global::FatboyGroup::GatherPerUnitSeconds));
        deadline = ai.frame + gather * SECOND;
        GenericHelpers::LogUtil("[FatboyGroup] squad " + squad + " at lab " + u.id + ": " + fatboys.length() + " Fatboys alive, "
            + cand.length() + " free, took " + taken + " (" + guns + "); queued " + (queued == "" ? "nothing" : queued)
            + "; rally (" + int(rally.x) + ", " + int(rally.z) + "), gather " + gather + " s", 1);
        return first;
    }

    // AiUpdate: launch once every recruit is out or at the deadline. O(1).
    void Update() {
        if (lateSquad >= 0 && (ai.frame > lateUntil || aiMilitaryMgr.BattleSquadSize(lateSquad) < 0)) {
            GenericHelpers::LogUtil("[FatboyGroup] squad " + lateSquad + ": " + lateSlots.length() + " late recruit(s) given up", 1);
            DropLate();
        }
        if (squad < 0) return;
        const int alive = aiMilitaryMgr.BattleSquadSize(squad);
        if (alive < 0) {
            GenericHelpers::LogUtil("[FatboyGroup] squad " + squad + " ended while gathering", 1);
            Drop();
            squad = -1;
            return;
        }
        if (slots.length() > 0 && ai.frame < deadline) return;
        if (alive <= 0) {
            Drop();
            aiMilitaryMgr.BattleSquadRelease(squad);
            squad = -1;
            return;
        }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        BattleSquads::Track(squad, rally);
        BattleSquads::KeepLane(squad);   // owner 2026-12-07: attacks down its lane as the artillery groups do
        GenericHelpers::LogUtil("[FatboyGroup] squad " + squad + " launches with " + alive + " unit(s) after "
            + ((ai.frame - started) / SECOND) + " s (" + (slots.length() == 0 ? "complete" : slots.length() + " still queued, they follow") + ")", 1);
        if (slots.length() > 0) {
            DropLate();
            lateSquad = squad; latePlant = plantId; lateStarted = started;
            lateUntil = ai.frame + AiMax(30, Global::FatboyGroup::GatherMaxSeconds) * SECOND;
            lateSlots = slots; lateNames = slotNames;   // holds move with them
            slots.resize(0); slotNames.resize(0);
        } else {
            Drop();
        }
        squad = -1;
    }

    void Load() {
        if (squad >= 0) aiMilitaryMgr.BattleSquadRelease(squad);
        Drop();
        DropLate();
        squad = -1; members.resize(0); nextCheck = 0;
    }
}
