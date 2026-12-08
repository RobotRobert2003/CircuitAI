#include "task/fighter/EngageMicro.h"
#include "task/UnitTask.h"
#include "task/fighter/RangedWorld.h"
#include "control/group/BattleSquads.h"
#include "module/MilitaryManager.h"
#include "terrain/TerrainManager.h"
#include "unit/CircuitDef.h"
#include "unit/CircuitUnit.h"
#include "unit/enemy/EnemyUnit.h"
#include "util/Utils.h"
#include "spring/SpringMap.h"
#include "CircuitAI.h"

#include "Log.h"
#include "UnitDef.h"

#include <algorithm>
#include <cmath>

namespace circuit {

using namespace springai;

namespace {
constexpr int HOLD_FRAMES = FRAMES_PER_SEC + 2;     // the gate outlives one missed 15-frame run
constexpr float RESEND_DIST = 24.f;                 // a goal this close is the same order
constexpr int RESEND_FRAMES = FRAMES_PER_SEC * 2;
constexpr float TAKE_SLACK = 24.f;                  // take only this far outside the engage reach (no flapping)
constexpr float LONG_SLACK = 32.f;                  // the longer weapon "has" the target within its reach + this
}

CEngageMicro::CEngageMicro(CCircuitAI* circuit) : circuit(circuit) {}

void CEngageMicro::Release(CCircuitUnit* unit, State& s, int frame)
{
    if (!s.owned) return;
    s.owned = false; s.target = -1; s.goal = AIFloat3(-1.f, 0.f, -1.f);
    if (unit != nullptr) {
        unit->SetMicroUntil(-1);
        unit->ForceUpdate(frame);   // the task re-sends its orders on its next update
    }
    ++cntRelease;
}

void CEngageMicro::Update()
{
    const int frame = circuit->GetLastFrame();
    CMilitaryManager* military = circuit->GetMilitaryManager();
    if (military == nullptr) return;
    bool any = false;
    for (const auto& kv : circuit->GetTeamUnits()) {
        const CCircuitDef* d = kv.second != nullptr ? kv.second->GetCircuitDef() : nullptr;
        if (d != nullptr && d->GetEngageRank() >= 2) { any = true; break; }
    }
    if (!any) { states.clear(); return; }
    auto world = military->GetRangedWorld();
    if (world == nullptr) return;
    world->Refresh();   // no-op when already refreshed this frame
    const CBattleSquads* squads = military->GetBattleSquads();
    CTerrainManager* terrain = circuit->GetTerrainManager();
    const int land = circuit->GetLandCategory();
    const auto& contacts = world->Contacts();

    alive.clear();
    for (const auto& kv : circuit->GetTeamUnits()) {
        CCircuitUnit* unit = kv.second;
        if (unit == nullptr) continue;
        CCircuitDef* def = unit->GetCircuitDef();
        if (def == nullptr || def->GetEngageRank() < 2 || unit->IsDead() || !unit->IsFinished()) continue;
        const CRangedWorld::Weapon* engage = world->EngageWeapon(def, land);
        if (engage == nullptr) continue;
        alive.insert(unit->GetId());
        State& s = states[unit->GetId()];
        IUnitTask* task = unit->GetTask();
        if (task == nullptr || task->GetType() != IUnitTask::Type::FIGHTER || task->IsExternalControlled()
            || (squads != nullptr && squads->Owns(unit)) || def->GetAssaultPolicy().enabled)
        {
            Release(unit, s, frame);
            continue;
        }
        ++cntUnits;
        const float fraction = def->GetEngageFraction();
        const AIFloat3 pos = unit->GetPos(frame);
        // The longer ground weapons (the rockets): the engine stops this hull once one of them reaches.
        const auto& caps = world->CapabilitiesFor(def);
        float longest = 0.f;
        for (const auto& w : caps.weapons) {
            if (w.fake || w.range <= engage->range || (w.category & land) == 0 || w.damage.empty() || w.damage[0] <= 0.f) continue;
            longest = std::max(longest, w.range);
        }
        if (longest <= 0.f) { Release(unit, s, frame); continue; }
        world->Nearby(pos, longest * 1.3f + 64.f, nearby);

        bool inReach = false;
        int pick = -1; float pickD = 0.f; bool pickArmed = false;
        for (int i : nearby) {
            if (i < 0 || i >= int(contacts.size())) continue;
            const auto& c = contacts[i];
            if (c.def == nullptr || c.ghost || c.def->IsAbleToFly() || c.pos.y < -20.f) continue;
            if ((engage->category & c.def->GetCategory()) == 0) continue;
            const CEnemyInfo* enemy = circuit->GetEnemyInfo(c.id);
            if (enemy == nullptr || enemy->IsHidden() || !enemy->IsInRadarOrLOS()) continue;
            const float d = std::sqrt(pos.SqDistance2D(c.pos));
            // the engine measures to the target's edge; half its radius keeps the shot inside
            const float reach = world->Range(*engage, pos, c.pos) * fraction + c.radius * .5f;
            if (d <= reach + (s.owned ? 0.f : TAKE_SLACK)) { inReach = true; break; }
            float longReach = 0.f;
            for (const auto& w : caps.weapons) {
                if (w.fake || w.range <= engage->range || (w.category & c.def->GetCategory()) == 0) continue;
                if (w.damage.empty() || w.damage[0] <= 0.f) continue;
                longReach = std::max(longReach, world->Range(w, pos, c.pos));
            }
            if (d > longReach + c.radius * .5f + LONG_SLACK) continue;
            // armed enemies first (they shoot back), then the nearest
            if (pick < 0 || (c.armed && !pickArmed) || (c.armed == pickArmed && d < pickD)) { pick = i; pickD = d; pickArmed = c.armed; }
        }
        if (inReach) { ++cntInReach; Release(unit, s, frame); continue; }
        if (pick < 0) { Release(unit, s, frame); continue; }

        const auto& c = contacts[pick];
        AIFloat3 dir(pos.x - c.pos.x, 0.f, pos.z - c.pos.z);
        const float len = std::sqrt(dir.x * dir.x + dir.z * dir.z);
        dir = len > 1.f ? AIFloat3(dir.x / len, 0.f, dir.z / len) : AIFloat3(1.f, 0.f, 0.f);
        const float r = world->StandoffRange(*engage, c.pos, dir, fraction);
        if (r <= 0.f) { Release(unit, s, frame); continue; }   // no stand on this line reaches it (a cliff top)
        AIFloat3 goal(c.pos.x + dir.x * r, 0.f, c.pos.z + dir.z * r);
        CTerrainManager::CorrectPosition(goal);
        if (terrain == nullptr || !terrain->CanMoveToPos(unit->GetArea(), goal)) { Release(unit, s, frame); continue; }
        goal.y = circuit->GetMap()->GetElevationAt(goal.x, goal.z);

        const bool fresh = !s.owned || s.target != c.id;
        if (!s.owned) {   // one line per take; target switches while owned only count
            ++cntTake;
            circuit->LOG("[EngageMicro] f=%d take %s %d -> %s %d d=%.0f engage=%.0f stand=%.0f at %.0f,%.0f",
                frame, def->GetDef()->GetName(), unit->GetId(), c.def->GetDef()->GetName(), c.id, pickD,
                engage->range, r, goal.x, goal.z);
        }
        s.owned = true; s.target = c.id;
        unit->SetMicroUntil(frame + HOLD_FRAMES);
        if (fresh || s.goal.x < 0.f || goal.SqDistance2D(s.goal) >= SQUARE(RESEND_DIST) || frame - s.moveFrame >= RESEND_FRAMES)
        {
            unit->SetMicroIssuing(true);
            TRY_UNIT(circuit, unit,
                unit->CmdMoveTo(goal, 0, frame + FRAMES_PER_SEC * 10);
            )
            unit->SetMicroIssuing(false);
            s.goal = goal; s.moveFrame = frame;
            ++cntMoves;
        }
    }
    for (auto it = states.begin(); it != states.end();) {
        it = alive.count(it->first) ? std::next(it) : states.erase(it);
    }
    if (frame - lastSummary >= FRAMES_PER_SEC * 60) {
        lastSummary = frame;
        if (cntUnits > 0) {
            circuit->LOG("[EngageMicro] f=%d hull-runs=%d in-reach=%d takes=%d moves=%d releases=%d",
                frame, cntUnits, cntInReach, cntTake, cntMoves, cntRelease);
        }
        cntUnits = cntTake = cntMoves = cntRelease = cntInReach = 0;
    }
}

} // namespace circuit
