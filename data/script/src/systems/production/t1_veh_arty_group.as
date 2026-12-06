// Owner 2026-12-02: T1 vehicle artillery battle groups. Settings: settings/shared/t1_veh_arty_group.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../settings/shared/t1_veh_arty_group.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../construction/lifecycle.as"

/******************************************************************************

T1 VEHICLE ARTILLERY GROUP

Once ArtyCount (5) of our T1 vehicle artillery stand free - Shellshocker (armart),
Wolverine (corwolv), Barrage (legbar), Lance (legrail) - a finished T1 vehicle
plant of ours opens one native battle squad (behaviour.json "squad_formations"
t1_vehicle_artillery, control/group/BattleSquads.h) and

  - hands it the ArtyCount free artillery nearest the plant (they walk to the
    squad's rally ArtySquadRallyOffset off the plant and wait there);
  - queues ScreenCount short-range tanks of its faction - Blitz (armflash),
    Incisor (corgator), Legion ScreenLegion (Helios, leghelios) - and AACount
    anti-air - Whistler (armsam), Lasher (cormist), Legion Lance (legrail).

The template ranks them: tanks screen in front of the guns and keep in front of
them as they move, Whistler/Lasher in the middle, artillery (with Lance, which is
artillery and AA) at the back at its ground reach. The squad leaves once every
queued unit is out or GatherSeconds pass, and from then on is an ordinary battle
squad (orders, lanes, merges, break-up and home as every other one).

Free artillery: finished, ours, in no battle squad, script squad or commander
group, not retreating, under a player order or external control, and not on
another script's route (a spam lane or an air emergency owns those on purpose).
One group gathers per AI at a time; the next count waits for it to leave.

Cost: the artillery index is maintained on UnitAdded/UnitRemoved (O(1) each).
The count runs at most once per CheckSeconds, from a T1 vehicle plant's ask, over
the index (O(A) for A artillery); the claim sorts at most A candidates once per
group. No engine commands beyond the 6 recruits and one transfer per claimed gun.

******************************************************************************/

namespace T1VehArtyGroup {
    array<int> arty;           // our finished T1 vehicle artillery (index)
    int squad = -1;            // the gathering native squad, -1 none
    int plantId = -1;
    int started = -1;
    int deadline = -1;
    int nextCheck = 0;
    int groups = 0;
    array<int> slots;          // def ids still to come out of the plant
    array<int> members;        // ids we handed to the squad (artillery and recruits)
    string side = "";
    AIFloat3 rally;

    bool IsArty(const string &in n) {
        return n == "armart" || n == "corwolv" || n == "legbar" || n == "legrail";
    }

    bool Enabled() {
        return Global::T1VehArtyGroup::Enabled && BattleSquads::Has(Global::T1VehArtyGroup::Template);
    }

    string SideOf(const string &in plant) {
        if (plant == "armvp") return "armada";
        if (plant == "corvp") return "cortex";
        if (plant == "legvp") return "legion";
        return "";
    }

    // The plant's screen and AA (owner 2026-12-02; ids checked against language/en/units.json).
    void Composition(const string &in s, string &out screen, string &out aa) {
        if (s == "armada") { screen = "armflash"; aa = "armsam"; }              // Blitz, Whistler
        else if (s == "cortex") { screen = "corgator"; aa = "cormist"; }        // Incisor, Lasher
        else if (s == "legion") { screen = Global::T1VehArtyGroup::ScreenLegion; aa = "legrail"; }   // Helios, Lance
        else { screen = ""; aa = ""; }
    }

    // Military UnitAdded: index our artillery; claim the plant's recruits for the gathering squad.
    void UnitAdded(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null) return;
        if (IsArty(unit.circuitDef.GetName()) && arty.find(unit.id) < 0) arty.insertLast(unit.id);
        if (squad < 0 || unit.GetProducerId() != plantId || unit.GetProductionFrame() < started) return;
        if (members.find(unit.id) >= 0) return;
        const int k = slots.find(unit.circuitDef.id);
        if (k < 0) return;
        if (!aiMilitaryMgr.BattleSquadAdd(squad, unit)) return;
        slots.removeAt(uint(k));
        members.insertLast(unit.id);
        GenericHelpers::LogUtil("[T1ArtyGroup] squad " + squad + ": " + unit.circuitDef.GetName() + " " + unit.id + " joined, "
            + slots.length() + " to come", 1);
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (unit is null) return;
        const int a = arty.find(unit.id);
        if (a >= 0) arty.removeAt(uint(a));
        const int m = members.find(unit.id);
        if (m >= 0) members.removeAt(uint(m));
    }

    // Free for a new group: see the header.
    bool Free(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f) return false;
        if (aiMilitaryMgr.BattleSquadOf(u.id) >= 0 || CommanderGroup::Owns(u.id) || FrontArtySquad::SquadOf(u.id) !is null) return false;
        IUnitTask@ t = u.task;
        if (t is null) return true;
        const int type = t.GetType();
        if (type == int(Task::Type::PLAYER) || type == int(Task::Type::RETREAT) || t.IsExternalControlled()) return false;
        return cast<CRouteTask>(cast<IFighterTask>(t)) is null;
    }

    // Factory MakeTask for a T1 vehicle plant: start a group once ArtyCount artillery stand free.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ u) {
        if (squad >= 0 || u is null || u.circuitDef is null || ai.frame < nextCheck) return null;
        const string s = SideOf(u.circuitDef.GetName());
        if (s == "" || u.GetBuildProgress() < 1.0f || Lifecycle::IsRetiring(u) || !Enabled()) return null;
        nextCheck = ai.frame + AiMax(1, Global::T1VehArtyGroup::CheckSeconds) * SECOND;
        const int need = AiMax(1, Global::T1VehArtyGroup::ArtyCount);
        if (int(arty.length()) < need) return null;
        // the free artillery, nearest the plant first
        const AIFloat3 at = u.GetPos(ai.frame);
        array<float> dist;
        array<int> ids;
        for (uint i = 0; i < arty.length(); ++i) {
            CCircuitUnit@ a = ai.GetTeamUnit(arty[i]);
            if (!Free(a)) continue;
            const float d = MapHelpers::SqDist(at, a.GetPos(ai.frame));
            uint k = 0;
            while (k < dist.length() && dist[k] <= d) ++k;
            dist.insertAt(k, d); ids.insertAt(k, a.id);
        }
        if (int(ids.length()) < need) return null;
        string screen, aa;
        Composition(s, screen, aa);
        array<string> names;
        for (int i = 0; i < AiMax(0, Global::T1VehArtyGroup::ScreenCount); ++i) names.insertLast(screen);
        for (int i = 0; i < AiMax(0, Global::T1VehArtyGroup::AACount); ++i) names.insertLast(aa);

        rally = BattleSquads::RallyFrom(at, Global::T1VehArtyGroup::RallyOffset);
        squad = aiMilitaryMgr.BattleSquadCreate(Global::T1VehArtyGroup::Template, "t1 vehicle artillery " + (groups + 1), rally);
        if (squad < 0) return null;
        ++groups;
        plantId = u.id; started = ai.frame; side = s;
        deadline = ai.frame + AiMax(30, Global::T1VehArtyGroup::GatherSeconds) * SECOND;
        slots.resize(0); members.resize(0);
        string guns = "";
        for (int i = 0; i < need; ++i) {
            CCircuitUnit@ a = ai.GetTeamUnit(ids[i]);
            if (a is null || !aiMilitaryMgr.BattleSquadAdd(squad, a)) continue;
            members.insertLast(a.id);
            IUnitTask@ route = aiMilitaryMgr.BattleSquadTask(a);
            if (route !is null && a.task !is route) aiMilitaryMgr.TransferUnit(a, route);
            guns += (guns == "" ? "" : ", ") + a.circuitDef.GetName() + " " + a.id;
        }
        IUnitTask@ first = null;
        string queued = "", skipped = "";
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ def = ai.GetCircuitDef(names[i]);
            if (def is null || !u.circuitDef.CanBuild(def) || !def.IsAvailable(ai.frame)) {
                skipped += (skipped == "" ? "" : ", ") + names[i];
                continue;
            }
            IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, def, at, 64.f));
            if (r is null) { skipped += (skipped == "" ? "" : ", ") + names[i]; continue; }
            if (first is null) @first = r;
            slots.insertLast(def.id);
            queued += (queued == "" ? "" : ", ") + names[i];
        }
        GenericHelpers::LogUtil("[T1ArtyGroup] squad " + squad + " (" + side + ") at plant " + u.id + ": " + ids.length()
            + " free artillery, took " + guns + "; queued " + (queued == "" ? "nothing" : queued)
            + (skipped == "" ? "" : "; unavailable " + skipped) + "; rally (" + int(rally.x) + ", " + int(rally.z)
            + "), deadline " + (deadline / SECOND) + " s", 1);
        return first;
    }

    // AiUpdate: launch once every recruit is out or at the deadline. O(1).
    void Update() {
        if (squad < 0) return;
        const int alive = aiMilitaryMgr.BattleSquadSize(squad);
        if (alive < 0) {
            GenericHelpers::LogUtil("[T1ArtyGroup] squad " + squad + " ended while gathering", 1);
            squad = -1;
            return;
        }
        if (slots.length() > 0 && ai.frame < deadline) return;
        if (alive <= 0) {
            aiMilitaryMgr.BattleSquadRelease(squad);
            squad = -1;
            return;
        }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        BattleSquads::Track(squad, rally);
        BattleSquads::KeepLane(squad);   // owner 2026-12-06: T1 artillery keeps its front lane
        GenericHelpers::LogUtil("[T1ArtyGroup] squad " + squad + " launches with " + alive + " unit(s) after "
            + ((ai.frame - started) / SECOND) + " s (" + (slots.length() == 0 ? "complete" : slots.length() + " never came, deadline") + ")", 1);
        slots.resize(0);
        squad = -1;
    }

    void Load() {
        if (squad >= 0) aiMilitaryMgr.BattleSquadRelease(squad);
        squad = -1; slots.resize(0); members.resize(0); nextCheck = 0;
    }
}
