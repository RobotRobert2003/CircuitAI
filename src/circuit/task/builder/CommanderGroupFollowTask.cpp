#include "task/builder/CommanderGroupFollowTask.h"
#include "module/TaskModule.h"
#include "task/RetreatTask.h"
#include "unit/CircuitUnit.h"
#include "spring/SpringUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"

namespace circuit {
using springai::AIFloat3;
CCommanderGroupFollowTask::CCommanderGroupFollowTask(ITaskModule* manager,int target,float radius,bool guard,const AIFloat3& destination)
    :IWaitTask(manager,true,-1),target(target),radius(radius),guard(guard),destination(destination) {}
void CCommanderGroupFollowTask::Start(CCircuitUnit* unit) {
    TRY_UNIT(manager->GetCircuit(),unit,unit->CmdStop();)
    Follow(unit);
}
void CCommanderGroupFollowTask::OnUnitDamaged(CCircuitUnit* unit,CEnemyInfo*) {
    if(unit->GetHealthPercent()>unit->GetCircuitDef()->GetRetreat() && !unit->IsDisarmed(manager->GetCircuit()->GetLastFrame())) return;
    manager->AssignTask(unit,manager->EnqueueRetreat());
}
void CCommanderGroupFollowTask::OnUnitIdle(CCircuitUnit* unit) { Follow(unit); }
void CCommanderGroupFollowTask::Update() {
    auto* ai=manager->GetCircuit();
    if(ai->GetLastFrame()<next) return;
    next=ai->GetLastFrame()+FRAMES_PER_SEC;
    if(!ai->GetTeamUnit(target)) { manager->AbortTask(this);return; }
    for(auto* unit:units) if(unit->GetTask()==this) Follow(unit);
}
void CCommanderGroupFollowTask::Follow(CCircuitUnit* unit) {
    auto* ai=manager->GetCircuit();
    auto* leader=ai->GetTeamUnit(target);
    if(!leader || unit->GetTask()!=this) return;
    const int frame=ai->GetLastFrame();
    // Sensors retain a live owned GUARD; idle/empty queues recover immediately.
    if(guard && target!=unit->GetId()) {
        if(sent>=0 && ai->GetUnitAPI()->HasGuardIntent(unit->GetId(),target,frame)) return;
        TRY_UNIT(ai,unit,unit->GetUnit()->Guard(leader->GetUnit());)
        sent=frame;return;
    }
    const auto at=target==unit->GetId()?destination:leader->GetPos(frame);
    if(unit->GetPos(frame).SqDistance2D(at)<=radius*radius) {
        if(!waiting) {
            TRY_UNIT(ai,unit,unit->CmdStop();unit->GetUnit()->Wait();)
            waiting=true;
        }
        return;
    }
    // Only retain an owned live move within its expiry, at the same goal.
    // No GUARD, PATROL or builder auto-work is issued by this task.
    if(!waiting && frame<sent+2*FRAMES_PER_SEC && goal.SqDistance2D(at)<SQUARE(64.f)
        && ai->GetUnitAPI()->GetCMDQueueSize(unit->GetId())>0) return;
    // Owner 2026-12-12 (Supreme Isthmus lag, throttle A): a repair-crew rez bot whose MOVE ended at once went
    // idle and got the same MOVE again ~4.5 times a frame. At most one MOVE per second to the same goal.
    if(!waiting && frame<sent+FRAMES_PER_SEC && goal.SqDistance2D(at)<SQUARE(64.f)) return;
    waiting=false;goal=at;sent=frame;
    TRY_UNIT(ai,unit,unit->CmdMoveTo(goal,0,frame+3*FRAMES_PER_SEC);)
}
}
