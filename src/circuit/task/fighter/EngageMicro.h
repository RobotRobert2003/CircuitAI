#ifndef CIRCUIT_ENGAGE_MICRO_H
#define CIRCUIT_ENGAGE_MICRO_H

#include "AIFloat3.h"
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace circuit {
class CCircuitAI;
class CCircuitUnit;

// Owner 2026-12-07 (All That Glitters, AI 8: Juggernauts hit Daedalus with rockets only and never
// closed to laser range). For hulls whose behaviour has "engage_weapon" (Juggernaut corkorg, Titan
// armbanth: rank 2 = the beam laser). The engine's attack logic stops a unit as soon as ANY of its
// weapons can aim at the target (CMobileCAI::ExecuteObjectAttack), so these hulls halted at rocket
// range. While an identified ground enemy is inside the reach of a longer weapon but outside the
// engage weapon's reach, and nothing is inside the engage weapon's reach, this controller walks the
// hull to range_fraction (98%) of the engage weapon's true height-aware reach from that enemy
// (CRangedWorld::StandoffRange) with a MOVE: weapons keep firing at will on the way. It lets go
// (forced task update) once anything is inside the engage reach or nothing is in the longer reach.
// The hull keeps its task (attack, defend, route, script waves...); squad members (CBattleSquads::Owns)
// and non-fighter tasks (retreat, idle, player) are left alone: battle squads place their members at
// the engage weapon themselves.
//
// Cost per run (every 15 frames): O(U x K) for U engage hulls of this AI and K contacts near each
// (CRangedWorld::Nearby), a few elevation reads per stand point; one MOVE only when the goal changes.
class CEngageMicro {
public:
    explicit CEngageMicro(CCircuitAI* circuit);
    void Update();

private:
    struct State {
        bool owned = false;
        int target = -1, moveFrame = -100000;
        springai::AIFloat3 goal{-1.f, 0.f, -1.f};
    };
    void Release(CCircuitUnit* unit, State& s, int frame);

    CCircuitAI* circuit;
    std::unordered_map<int, State> states;
    std::unordered_set<int> alive;
    std::vector<int> nearby;
    int lastSummary = 0;
    int cntUnits = 0, cntTake = 0, cntMoves = 0, cntRelease = 0, cntInReach = 0;
};

} // namespace circuit

#endif // CIRCUIT_ENGAGE_MICRO_H
