namespace TacticalMuster {
    class Wave {
        string kind;
        AIFloat3 rally=AIFloat3(-1,0,-1);
        AIFloat3 focus=AIFloat3(-1,0,-1);
        int born=0;
        bool released=false;
        int focusFrame=-100000;
        array<string> remaining;
        array<string> pendingNames;
        array<IUnitTask@> pendingTasks;
        array<int> members;
        array<string> memberNames;
        IUnitTask@ gather;
    }
    array<Wave@> waves;

    int FirstRemaining(Wave@ wave,const string &in name) {
        if(wave is null) return -1;
        for(uint i=0;i<wave.remaining.length();++i)
            if(wave.remaining[i]==name) return int(i);
        return -1;
    }
    bool Add(const string &in kind,const array<string>& in names,
        const array<IUnitTask@>& in tasks,const AIFloat3 &in rally) {
        if(names.length()==0) return false;
        Wave@ wave=Wave();
        wave.kind=kind; wave.born=ai.frame; wave.rally=rally;
        for(uint i=0;i<names.length();++i) wave.remaining.insertLast(names[i]);
        for(uint i=0;i<tasks.length();++i) {
            if(tasks[i] is null) continue;
            wave.pendingTasks.insertLast(tasks[i]);
            wave.pendingNames.insertLast(i<names.length() ? names[i] : names[0]);
        }
        AIFloat3 focus(-1,0,-1);
        if (!CoverageLanes::TacticalWaterGoal(rally,Lanes::HOVER,focus))
            focus=Lanes::TacticalEnemyStart();
        wave.focus=focus;
        waves.insertLast(wave);
        GenericHelpers::LogUtil("[TACTICAL][Muster] queued kind="+kind
            +" units="+names.length()+" at="+int(rally.x)+","+int(rally.z),1);
        return true;
    }
    void TaskRemoved(IUnitTask@ task,bool done) {
        if(task is null) return;
        for(int w=int(waves.length())-1;w>=0;--w) {
            Wave@ wave=waves[w];
            for(int i=int(wave.pendingTasks.length())-1;i>=0;--i) {
                if(wave.pendingTasks[i] !is task) continue;
                const string name=wave.pendingNames[i];
                wave.pendingTasks.removeAt(i);
                wave.pendingNames.removeAt(i);
                if(done) return;
                const int remaining=FirstRemaining(wave,name);
                if(remaining>=0) wave.remaining.removeAt(remaining);
                return;
            }
        }
    }
    Wave@ Claim(CCircuitUnit@ unit) {
        if(unit is null || unit.circuitDef is null) return null;
        const string name=unit.circuitDef.GetName();
        for(uint i=0;i<waves.length();++i) {
            Wave@ wave=waves[i];
            if(wave.members.find(unit.id)>=0) return wave;
            const int next=FirstRemaining(wave,name);
            if(next<0) continue;
            wave.remaining.removeAt(next);
            wave.members.insertLast(unit.id);
            wave.memberNames.insertLast(name);
            return wave;
        }
        return null;
    }
    IUnitTask@ MilitaryTask(CCircuitUnit@ unit) {
        if(!RoleTactical::LandPath() || unit is null) return null;
        Wave@ wave=Claim(unit);
        if(wave is null) return null;
        if(wave.gather is null || wave.gather.IsDead()) {
            @wave.gather=aiMilitaryMgr.EnqueueGather(
                TaskF::Defend(Task::FightType::ATTACK,1.0e9f),
                wave.rally,ai.frame+30*MINUTE);
            if(wave.gather is null) return null;
            if(wave.focus.x>=0
                && !aiMilitaryMgr.SetGatherFocus(
                    wave.gather,wave.focus,
                    Global::RoleSettings::Sea::TaskForceRadius)) {
                wave.gather.Abort(); @wave.gather=null; return null;
            }
        }
        return wave.gather;
    }
    void Tick() {
        if(!RoleTactical::LandPath()) return;
        for(int i=int(waves.length())-1;i>=0;--i) {
            Wave@ wave=waves[i];
            if (wave.released) {
                bool alive=false;
                array<IUnitTask@> updated;
                for (uint member=0;member<wave.members.length();++member) {
                    CCircuitUnit@ unit=ai.GetTeamUnit(wave.members[member]);
                    if (unit is null) continue;
                    alive=true;
                    if (unit.task is null) continue;
                    bool duplicate=false;
                    for (uint task=0;task<updated.length();++task)
                        if (updated[task] is unit.task) { duplicate=true; break; }
                    if (duplicate) continue;
                    AIFloat3 focus(-1,0,-1);
                    if (!CoverageLanes::TacticalWaterGoal(
                            unit.GetPos(ai.frame),Lanes::HOVER,focus)) continue;
                    if (aiMilitaryMgr.SetGatherFocus(unit.task,focus,
                            Global::RoleSettings::Tactical::LaneFocusRadius)) {
                        updated.insertLast(unit.task);
                        if (ai.frame-wave.focusFrame>=10*SECOND
                            || MapHelpers::SqDist(focus,wave.focus)>128.0f*128.0f)
                            GenericHelpers::LogUtil("[TACTICAL][Muster] lane focus kind="
                                +wave.kind+" unit="+unit.id
                                +" from="+int(unit.GetPos(ai.frame).x)+","
                                +int(unit.GetPos(ai.frame).z)
                                +" to="+int(focus.x)+","+int(focus.z),2);
                        wave.focus=focus; wave.focusFrame=ai.frame;
                    }
                }
                if (!alive) waves.removeAt(i);
                continue;
            }
            for(int member=int(wave.members.length())-1;member>=0;--member) {
                CCircuitUnit@ unit=ai.GetTeamUnit(wave.members[member]);
                if(unit is null) {
                    if(member<int(wave.memberNames.length()))
                        wave.remaining.insertLast(wave.memberNames[member]);
                    wave.members.removeAt(member);
                    if(member<int(wave.memberNames.length()))
                        wave.memberNames.removeAt(member);
                    continue;
                }
                if(wave.gather !is null && !wave.gather.IsDead()
                    && unit.task !is wave.gather
                    && unit.task !is null
                    && (unit.task.GetType()==int(Task::Type::PLAYER)
                        || unit.task.IsExternalControlled())) {
                    wave.members.removeAt(member);
                    if(member<int(wave.memberNames.length()))
                        wave.memberNames.removeAt(member);
                    continue;
                }
                if(wave.gather !is null && !wave.gather.IsDead()
                    && unit.task !is wave.gather)
                    aiMilitaryMgr.TransferUnit(unit,wave.gather);
            }
            if(wave.gather is null || wave.gather.IsDead()) {
                if(wave.members.length()==0 && wave.remaining.length()==0) {
                    waves.removeAt(i); continue;
                }
                if(wave.members.length()>0)
                    MilitaryTask(ai.GetTeamUnit(wave.members[0]));
                continue;
            }
            if(wave.remaining.length()>0 || wave.members.length()==0) continue;
            const float radius=float(
                Global::RoleSettings::Tactical::MusterRadius);
            bool ready=true;
            for(uint member=0;member<wave.members.length();++member) {
                CCircuitUnit@ unit=ai.GetTeamUnit(wave.members[member]);
                if(unit is null || unit.task !is wave.gather
                    || MapHelpers::SqDist(unit.GetPos(ai.frame),wave.rally)
                        >radius*radius) {
                    ready=false; break;
                }
            }
            if(!ready) {
                aiMilitaryMgr.SetGatherPosition(wave.gather,wave.rally);
                continue;
            }
            array<int> release=wave.members;
            if(aiMilitaryMgr.ReleaseGather(wave.gather,release)) {
                GenericHelpers::LogUtil("[TACTICAL][Muster] released kind="
                    +wave.kind+" units="+release.length()
                    +" at="+int(wave.rally.x)+","+int(wave.rally.z),1);
                wave.released=true; wave.focusFrame=-100000;
            }
        }
    }
}
