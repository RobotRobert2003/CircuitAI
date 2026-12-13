// Owner 2026-11-24: the TECH t3rush opening's units (RoleTech::Tech_T3RushProduce: Razorback +
// Vanguard, Shiva + Catapult, Daedalus + Myrmidon, T3RushUnitCount in all from the gantries) form
// one native battle squad (behaviour.json "squad_formations" t3_rush, control/group/BattleSquads.h)
// instead of leaving one by one. On the first rush order the squad asks for its utility, 2 radar,
// 2 jammer, 2 flak of a T2 lab's type (systems/production/squad_utility.as: our lab, else an allied
// BARb's, since TECH reclaims its own T2 lab early). The squad holds at a rally off the gantry until
// every rush unit is out and the utility is in or its wait is over (or T3RushSquadGatherSeconds
// pass), then moves out as an artillery squad: assault mechs in front,
// utility in the middle, the long-range artillery at the back at its height-aware reach.
// Settings: Global::RoleSettings::Tech::T3RushSquad*. Log [TECH][RushSquad].
#include "../../define.as"
#include "../../unit.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"

namespace TechRushSquad {
    int squad = -1;          // the held native squad, -1 none
    int started = -1;
    int deadline = -1;
    int expected = 0;        // rush units the hold waits for (less losses); utility: SquadUtility::Ready
    int admitted = 0;
    array<int> members;
    array<string> rushNames;
    AIFloat3 rally;

    bool Enabled() {
        return Global::RoleSettings::Tech::T3RushSquad && BattleSquads::Has("t3_rush");
    }

    // RoleTech::Tech_T3RushProduce, on the opening's first order. O(factories).
    // Owner 2026-12-12: Armada (Razorback + Vanguard) and Cortex (Shiva + Catapult) stand closer: screen
    // nearer the guns, utility between them (T3RushSquadCloseTemplate); Legion keeps t3_rush. O(1).
    string TemplateFor(const string &in side) {
        // owner 2026-12-12 later: Legion's Daedalus + Myrmidon get their own close template (with a screen leash)
        const string close = side == "legion" ? Global::RoleSettings::Tech::T3RushSquadCloseTemplateLegion
                                              : Global::RoleSettings::Tech::T3RushSquadCloseTemplate;
        if (close != "" && BattleSquads::Has(close)) return close;
        return "t3_rush";
    }

    void Begin(CCircuitUnit@ gantry, const array<string> &in pair, int total, const string &in side) {
        if (squad >= 0 || started >= 0 || !Enabled() || gantry is null) return;
        started = ai.frame;
        deadline = ai.frame + AiMax(60, Global::RoleSettings::Tech::T3RushSquadGatherSeconds) * SECOND;
        rally = BattleSquads::RallyFrom(gantry.GetPos(ai.frame), Global::RoleSettings::Tech::T3RushSquadRallyOffset);
        const string tmpl = TemplateFor(side);
        squad = aiMilitaryMgr.BattleSquadCreate(tmpl, "t3 rush", rally);
        if (squad < 0) return;
        rushNames = pair;
        expected = total;
        GenericHelpers::LogUtil("[TECH][RushSquad] battle squad " + squad + " (" + tmpl + ") holds at (" + int(rally.x) + ", " + int(rally.z)
            + ") for " + total + " rush units; deadline " + (deadline / SECOND) + " s", 1);
        // owner 2026-11-29: its radar, jammer and flak: our T2 lab, else an allied one (systems/production/squad_utility.as)
        SquadUtility::Request(squad, rally, false, "[TECH][RushSquad] t3 rush");
    }

    // Military UnitAdded: a rush unit from a gantry made since the start (utility: SquadUtility).
    void UnitAdded(CCircuitUnit@ unit) {
        if (squad < 0 || unit is null || unit.circuitDef is null || unit.GetProductionFrame() < started) return;
        if (members.find(unit.id) >= 0) return;
        const string n = unit.circuitDef.GetName();
        bool mine = false;
        if (rushNames.find(n) >= 0) {
            CCircuitUnit@ p = ai.GetTeamUnit(unit.GetProducerId());
            mine = p !is null && p.circuitDef !is null && UnitHelpers::IsGantryLab(p.circuitDef.GetName());
        }
        if (!mine || !aiMilitaryMgr.BattleSquadAdd(squad, unit)) return;
        members.insertLast(unit.id);
        ++admitted;
        GenericHelpers::LogUtil("[TECH][RushSquad] held " + admitted + "/" + expected + " " + n + " " + unit.id, 1);
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (squad < 0 || unit is null) return;
        const int k = members.find(unit.id);
        if (k < 0) return;
        members.removeAt(uint(k));
        expected = AiMax(0, expected - 1);
        --admitted;
    }

    // AiUpdate: launch once full or at the deadline. O(1).
    void Update() {
        if (squad < 0) return;
        const int alive = aiMilitaryMgr.BattleSquadSize(squad);
        if (alive < 0) { squad = -1; return; }
        // owner 2026-11-29: full = every rush unit out (members: rush units only) and the utility in or its wait over
        const bool full = members.length() > 0 && int(members.length()) >= expected && SquadUtility::Ready(squad);
        if (!full && ai.frame < deadline) return;
        if (alive <= 0) {
            aiMilitaryMgr.BattleSquadRelease(squad);
            GenericHelpers::LogUtil("[TECH][RushSquad] deadline with no unit out: no squad", 1);
            squad = -1;
            return;
        }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        BattleSquads::Track(squad, rally);
        GenericHelpers::LogUtil("[TECH][RushSquad] battle squad " + squad + " moves out with " + alive + " unit(s) after "
            + ((ai.frame - started) / SECOND) + " s (" + (full ? "rush units out" : "deadline, " + expected + " rush expected") + ", "
            + SquadUtility::Waiting(squad) + " utility still coming)", 1);
        squad = -1;
    }

    void Load() { squad = -1; }
}
