// Advanced construction subs stay on water work (owner, 2026-12-12). Live Supreme Isthmus v1.7
// (PC, AI 3 team 11, SEA): coracsub 3586 was claimed by the early mex upgrader program and spent
// 07:27-07:30 assisting land mex upgrades from the shore ([MexUpT2] ... assists a mex upgrade,
// [ReachSnap] goal not standable). A sub's build range reaches structures just inland, so native
// reachability lets it help them; the owner wants no land project of any kind for these units.
//
// One test, used by every path that can hand a builder work:
//  - Builder::AiMakeTask (manager/builder.as) passes its answer through Filter: a land-anchored
//    task (construction, assist, repair, guard, reclaim) for an advanced con sub is refused and the
//    sub gets water work or a short wait instead. That covers every program in the builder chain,
//    the role handlers and native DefaultMakeTask, and a crew or seat that "keeps" its land task
//    (native re-asks a busy builder every few seconds, so a land task handed out directly through
//    aiBuilderMgr.AssignTask is dropped at the next ask).
//  - Builder::AiTaskAssigned reports such a direct hand-out ([SubLand] assigned), so any path that
//    bypasses AiMakeTask shows up in the log by name of the task.
// Land = the task's anchor stands on ground at or above sea level (aiBattle.Height >= 0).
// Cost: one name compare per ask for non-subs; for a sub one cast and one height read.
namespace SubLandGuard {
    int lastLog = -100000;
    int refused = 0;

    bool IsSub(CCircuitUnit@ u) {
        return u !is null && UnitHelpers::IsAdvancedConSub(u.circuitDef);
    }

    // A builder task anchored on land (player orders and retreats are never touched)
    bool OnLand(IUnitTask@ t) {
        if (t is null || t.IsDead()) return false;
        if (t.GetType() == int(Task::Type::PLAYER) || t.GetType() == int(Task::Type::RETREAT)) return false;
        IBuilderTask@ b = cast<IBuilderTask>(t);
        if (b is null || NotAProject(b)) return false;
        const AIFloat3 p = b.GetBuildPos();
        if (p.x < 0.0f || p.z < 0.0f) return false;
        return aiBattle.Height(p) >= 0.0f;
    }

    // waits and patrols are movement, not work on a structure
    bool NotAProject(IBuilderTask@ b) {
        const Task::BuildType k = Task::BuildType(b.GetBuildType());
        return k == Task::BuildType::WAIT || k == Task::BuildType::PATROL;
    }

    string Describe(IUnitTask@ t) {
        IBuilderTask@ b = cast<IBuilderTask>(t);
        if (b is null) return "?";
        const AIFloat3 p = b.GetBuildPos();
        return "type " + b.GetBuildType() + (b.buildDef is null ? "" : " " + b.buildDef.GetName())
            + " at (" + int(p.x) + "," + int(p.z) + ")";
    }

    void Log(CCircuitUnit@ u, IUnitTask@ t, const string &in what) {
        refused++;
        if (ai.frame - lastLog < 10 * SECOND) return;
        lastLog = ai.frame;
        GenericHelpers::LogUtil("[SubLand] " + u.circuitDef.GetName() + " " + u.id + " " + what + " " + Describe(t)
            + " (" + refused + " so far)", 1);
    }

    // A refused task nobody works on is dropped, so it does not linger in the queue
    void Drop(IUnitTask@ t) {
        IBuilderTask@ b = cast<IBuilderTask>(t);
        if (b is null || b.IsDead() || b.target !is null) return;
        if (b.GetUnits().length() == 0) aiBuilderMgr.AbortTask(t);
    }

    IUnitTask@ Wait() { return aiBuilderMgr.Enqueue(TaskB::Wait(5 * SECOND)); }   // 5 s: a land offer repeated each ask (headless 12-12: a shore reclaim, 38 refusals in 20 s) is not re-judged every second

    // Water work for a sub whose answer was a land task: the SEA layout's ladder when it runs
    // (it gives T2 subs the naval fusion and advanced converters), else a short wait.
    IUnitTask@ WaterWork(CCircuitUnit@ u) {
        const int id = u.id;
        if (SeaLayout::Enabled()) {
            IUnitTask@ t = SeaLayout::Active() ? SeaBuild::MakeTask(u) : SeaBuild::LegacyTask(u);
            @u = ai.GetTeamUnit(id);
            if (u is null) return null;
            if (t !is null && !t.IsDead() && !OnLand(t)) return t;
            if (t !is null && t !is u.task) Drop(t);
        }
        return Wait();
    }

    // Builder::AiMakeTask's answer, checked. null (keep the current task) is checked against
    // the current task, so a land task a crew handed out directly ends at the next ask.
    IUnitTask@ Filter(CCircuitUnit@ u, IUnitTask@ t) {
        if (!IsSub(u)) return t;
        IUnitTask@ check = (t is null) ? u.task : t;
        if (!OnLand(check)) return t;
        Log(u, check, t is null ? "dropped land task" : "refused land task");
        if (t !is null && t !is u.task) Drop(t);
        return WaterWork(u);
    }

    // Builder::AiTaskAssigned: observation only (no re-assignment inside the native call)
    void Assigned(CCircuitUnit@ u) {
        if (!IsSub(u) || !OnLand(u.task)) return;
        Log(u, u.task, "assigned land task directly");
    }
}
