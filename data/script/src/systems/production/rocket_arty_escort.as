// Owner 2026-12-05: heavy rocket artillery escort. Settings: settings/shared/rocket_arty_escort.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../settings/shared/rocket_arty_escort.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../construction/lifecycle.as"

/******************************************************************************

HEAVY ROCKET ARTILLERY ESCORT

Owner 2026-12-05: "when a single AI has 3 or more living Boreas, Ambassadors or
Negotiators, it produces 3 Prometheus, Bulls or Tigers (match by faction) and
puts them all in a battle group that moves with the artillery." Modelled on the
T1 vehicle artillery group (t1_veh_arty_group.as), with one difference the owner
asked for: the artillery is NOT handed to the squad. Ambassador (armmerl),
Negotiator (corvroc) and Boreas (legavroc) keep their own controller (artillery
snipe, ghost volleys, target tiers, Bastion first, synced volleys and join calls
all unchanged); the squad only follows them.

Once ArtyCount (3) of our launchers are alive, in no battle squad (a FRONT
t2_artillery squad has its own screen) and escorted by no squad of ours, a
finished T2 vehicle plant of ours opens one native battle squad (behaviour.json
"squad_formations" t2_rocket_escort, control/group/BattleSquads.h) and

  - makes it an escort of the launchers clustered around the one with the most
    such launchers within ClusterRadius (BattleSquadFollow);
  - queues TankCount tanks of its faction: Bull (armbull) at an Armada plant,
    Tiger (correap) at Cortex, Prometheus (legaheattank, the heat-ray tank) at
    Legion (names checked against language/en/units.json).

The tanks wait at the rally until all are out or GatherSeconds pass, then the
squad launches and the native escort mode (CBattleSquads::DecideEscort) keeps
them screen_ahead in front of the launchers' centroid, stepping out toward an
armed enemy unit near the guns (escort_leash at most), and moving wherever the
guns move. When every escorted launcher is gone the squad is released and the
tanks go back to ordinary military orders. One escort gathers per AI at a time.

Cost: the launcher index is kept on UnitAdded/UnitRemoved (O(1) each). The count
runs at most once per CheckSeconds from a T2 vehicle plant's ask: O(A x S) for A
launchers and S escort squads, O(A^2) for the cluster (A is small).

******************************************************************************/

namespace RocketArtyEscort {
    array<int> arty;           // our finished Ambassadors / Negotiators / Boreas (index)
    array<int> escorts;        // our escort squads, gathering or launched
    int squad = -1;            // the gathering escort, -1 none
    int plantId = -1;
    int started = -1;
    int deadline = -1;
    int nextCheck = 0;
    int groups = 0;
    array<int> slots;          // tank def ids still to come out of the plant
    array<int> members;        // tank ids we handed to the squad
    AIFloat3 rally;

    bool IsLauncher(const string &in n) {
        return n == "armmerl" || n == "corvroc" || n == "legavroc";   // Ambassador, Negotiator, Boreas
    }

    bool Enabled() {
        return Global::RocketArtyEscort::Enabled && BattleSquads::Has(Global::RocketArtyEscort::Template);
    }

    // The T2 vehicle plant's heavy tank (owner 2026-12-05; ids checked against language/en/units.json).
    string TankFor(const string &in plant) {
        if (plant == "armavp") return "armbull";        // Bull
        if (plant == "coravp") return "correap";        // Tiger
        if (plant == "legavp") return "legaheattank";   // Prometheus (heat-ray tank; leghack shares the name)
        return "";
    }

    void UnitAdded(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null) return;
        if (IsLauncher(unit.circuitDef.GetName()) && arty.find(unit.id) < 0) arty.insertLast(unit.id);
        if (squad < 0 || unit.GetProducerId() != plantId || unit.GetProductionFrame() < started) return;
        if (members.find(unit.id) >= 0) return;
        const int k = slots.find(unit.circuitDef.id);
        if (k < 0) return;
        if (!aiMilitaryMgr.BattleSquadAdd(squad, unit)) return;
        slots.removeAt(uint(k));
        members.insertLast(unit.id);
        GenericHelpers::LogUtil("[RocketEscort] squad " + squad + ": " + unit.circuitDef.GetName() + " " + unit.id + " joined, "
            + slots.length() + " to come", 1);
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (unit is null) return;
        const int a = arty.find(unit.id);
        if (a >= 0) arty.removeAt(uint(a));
        const int m = members.find(unit.id);
        if (m >= 0) members.removeAt(uint(m));
    }

    // Live launchers no escort of ours follows and no battle squad owns.
    array<int> Unescorted() {
        array<int> loose;
        for (uint i = 0; i < arty.length(); ++i) {
            CCircuitUnit@ a = ai.GetTeamUnit(arty[i]);
            if (a is null || a.GetBuildProgress() < 1.0f || aiMilitaryMgr.BattleSquadOf(a.id) >= 0) continue;
            loose.insertLast(a.id);
        }
        return loose;
    }

    // Drop escort squads that are gone. O(S).
    void Prune() {
        for (int i = int(escorts.length()) - 1; i >= 0; --i)
            if (aiMilitaryMgr.BattleSquadSize(escorts[i]) < 0 && escorts[i] != squad) escorts.removeAt(uint(i));
    }

    // Factory MakeTask for a T2 vehicle plant: start an escort once ArtyCount launchers go unescorted.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ u) {
        if (squad >= 0 || u is null || u.circuitDef is null || ai.frame < nextCheck) return null;
        const string tankName = TankFor(u.circuitDef.GetName());
        if (tankName == "" || u.GetBuildProgress() < 1.0f || Lifecycle::IsRetiring(u) || !Enabled()) return null;
        nextCheck = ai.frame + AiMax(1, Global::RocketArtyEscort::CheckSeconds) * SECOND;
        const int need = AiMax(1, Global::RocketArtyEscort::ArtyCount);
        if (int(arty.length()) < need) return null;
        Prune();
        array<int> loose = Unescorted();
        if (int(loose.length()) < need) return null;
        // escorted by none of our squads (each squad follows a set; a launcher already in one is skipped)
        array<int> cand;
        for (uint i = 0; i < loose.length(); ++i) {
            bool taken = false;
            for (uint s = 0; s < escorts.length() && !taken; ++s) taken = aiMilitaryMgr.BattleSquadFollows(escorts[s], loose[i]);
            if (!taken) cand.insertLast(loose[i]);
        }
        if (int(cand.length()) < need) return null;
        // the densest cluster: the launcher with the most others within ClusterRadius, and those others
        const float r2 = Global::RocketArtyEscort::ClusterRadius * Global::RocketArtyEscort::ClusterRadius;
        array<AIFloat3> pos;
        for (uint i = 0; i < cand.length(); ++i) pos.insertLast(ai.GetTeamUnit(cand[i]).GetPos(ai.frame));
        int best = -1, bestCount = 0;
        for (uint i = 0; i < cand.length(); ++i) {
            int n = 0;
            for (uint j = 0; j < cand.length(); ++j) if (pos[i].SqDistance2D(pos[j]) <= r2) ++n;
            if (n > bestCount) { bestCount = n; best = int(i); }
        }
        if (best < 0 || bestCount < need) return null;
        CCircuitDef@ tank = ai.GetCircuitDef(tankName);
        if (tank is null || !u.circuitDef.CanBuild(tank) || !tank.IsAvailable(ai.frame)) return null;

        const AIFloat3 at = u.GetPos(ai.frame);
        rally = BattleSquads::RallyFrom(at, Global::RocketArtyEscort::RallyOffset);
        squad = aiMilitaryMgr.BattleSquadCreate(Global::RocketArtyEscort::Template, "rocket artillery escort " + (groups + 1), rally);
        if (squad < 0) return null;
        ++groups;
        escorts.insertLast(squad);
        plantId = u.id; started = ai.frame;
        deadline = ai.frame + AiMax(30, Global::RocketArtyEscort::GatherSeconds) * SECOND;
        slots.resize(0); members.resize(0);
        string guns = "";
        for (uint i = 0; i < cand.length(); ++i) {
            if (pos[uint(best)].SqDistance2D(pos[i]) > r2) continue;
            CCircuitUnit@ a = ai.GetTeamUnit(cand[i]);
            if (a is null || !aiMilitaryMgr.BattleSquadFollow(squad, a)) continue;
            guns += (guns == "" ? "" : ", ") + a.circuitDef.GetName() + " " + a.id;
        }
        IUnitTask@ first = null;
        for (int i = 0; i < AiMax(1, Global::RocketArtyEscort::TankCount); ++i) {
            IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, tank, at, 64.f));
            if (r is null) continue;
            if (first is null) @first = r;
            slots.insertLast(tank.id);
        }
        GenericHelpers::LogUtil("[RocketEscort] squad " + squad + " at plant " + u.id + " (" + u.circuitDef.GetName() + "): "
            + arty.length() + " launchers alive, " + cand.length() + " unescorted, escorts " + guns + "; queued "
            + slots.length() + " " + tankName + "; rally (" + int(rally.x) + ", " + int(rally.z) + "), deadline "
            + (deadline / SECOND) + " s", 1);
        if (slots.length() == 0) {
            aiMilitaryMgr.BattleSquadRelease(squad);
            escorts.removeAt(escorts.length() - 1);
            squad = -1;
        }
        return first;
    }

    // AiUpdate: launch once every tank is out or at the deadline. O(1).
    void Update() {
        if (squad < 0) return;
        const int alive = aiMilitaryMgr.BattleSquadSize(squad);
        if (alive < 0) {
            GenericHelpers::LogUtil("[RocketEscort] squad " + squad + " ended while gathering", 1);
            squad = -1;
            return;
        }
        if (aiMilitaryMgr.BattleSquadFollowing(squad) <= 0) {
            GenericHelpers::LogUtil("[RocketEscort] squad " + squad + ": every escorted launcher died while gathering", 1);
            aiMilitaryMgr.BattleSquadRelease(squad);
            squad = -1;
            return;
        }
        if (slots.length() > 0 && ai.frame < deadline) return;
        if (alive <= 0) {
            aiMilitaryMgr.BattleSquadRelease(squad);
            squad = -1;
            return;
        }
        aiMilitaryMgr.BattleSquadLaunch(squad);   // not tracked by BattleSquads: no lane goal, it follows the guns
        GenericHelpers::LogUtil("[RocketEscort] squad " + squad + " launches with " + alive + " tank(s) escorting "
            + aiMilitaryMgr.BattleSquadFollowing(squad) + " launcher(s) after " + ((ai.frame - started) / SECOND) + " s ("
            + (slots.length() == 0 ? "complete" : slots.length() + " never came, deadline") + ")", 1);
        slots.resize(0);
        squad = -1;
    }

    void Load() {
        if (squad >= 0) aiMilitaryMgr.BattleSquadRelease(squad);   // launched escorts keep following (native state)
        squad = -1; slots.resize(0); members.resize(0); nextCheck = 0;
    }
}
