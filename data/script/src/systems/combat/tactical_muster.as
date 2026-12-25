namespace TacticalMuster {
    class Wave {
        string kind;
        AIFloat3 rally=AIFloat3(-1,0,-1);
        AIFloat3 focus=AIFloat3(-1,0,-1);
        int born=0;
        bool released=false;
        array<AIFloat3> route;
        uint next=0;
        int progressFrame=0;
        float bestDistance=1e30f;
        array<IUnitTask@> focused;
        array<string> remaining;
        array<string> pendingNames;
        array<IUnitTask@> pendingTasks;
        array<int> members;
        array<string> memberNames;
        IUnitTask@ gather;
    }
    array<Wave@> waves;

    void Advance(Wave@ wave,const AIFloat3 &in pos) {
        const float radius=Global::RoleSettings::Tactical::LaneFocusRadius;
        const uint before=wave.next;
        while(wave.next+1<wave.route.length()
            && MapHelpers::SqDist(pos,wave.route[wave.next])<=radius*radius)
            ++wave.next;
        if(wave.next>=wave.route.length()) return;
        wave.focus=wave.route[wave.next];
        if(before==wave.next) return;
        wave.focused.resize(0);
        wave.bestDistance=1e30f;
        if(wave.released)
            GenericHelpers::LogUtil("[TACTICAL][Muster] lane focus kind="+wave.kind
                +" from="+int(pos.x)+","+int(pos.z)
                +" to="+int(wave.focus.x)+","+int(wave.focus.z),1);
    }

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
        // Freeze the lane once per wave. Start at the rally's nearest point,
        // then only move forward, even when the squad splits or takes losses.
        const AIFloat3 enemy=Lanes::TacticalEnemyStart();
        const int cls=kind=="amphibious" ? Lanes::AMPH : Lanes::HOVER;
        const int lane=Lanes::BestLaneTo(cls,enemy);
        if(lane>=0) {
            const int steps=AiMax(2,int(aiBattle.GetLaneLength(lane)
                /AiMax(256.0f,Global::RoleSettings::Tactical::LaneFocusRadius)));
            for(int i=0;i<=steps;++i)
                wave.route.insertLast(aiBattle.GetLanePoint(lane,float(i)/float(steps)));
        } else if(CoverageLanes::tacticalLanePoints.length()>=2)
            wave.route=CoverageLanes::tacticalLanePoints;
        for(uint i=1;i<wave.route.length();++i)
            if(MapHelpers::SqDist(rally,wave.route[i])<MapHelpers::SqDist(rally,wave.route[wave.next]))
                wave.next=i;
        if(enemy.x>=0) wave.route.insertLast(enemy);
        Advance(wave,rally);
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
        }
        for(uint i=0;i<waves.length();++i) {
            Wave@ wave=waves[i];
            if(wave.released) continue;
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
        if(wave.released) {
            for(uint i=0;i<wave.focused.length();++i)
                if(!wave.focused[i].IsDead()) return wave.focused[i];
            IUnitTask@ attack=aiMilitaryMgr.Enqueue(TaskF::Common(Task::FightType::ATTACK));
            if(attack !is null && wave.focus.x>=0 && aiMilitaryMgr.SetGatherFocus(
                attack,wave.focus,Global::RoleSettings::Tactical::LaneFocusRadius))
                wave.focused.insertLast(attack);
            return attack;
        }
        if(wave.gather is null || wave.gather.IsDead()) {
            @wave.gather=aiMilitaryMgr.EnqueueGather(
                TaskF::Defend(Task::FightType::ATTACK,1.0e9f),
                wave.rally,ai.frame+30*MINUTE);
            if(wave.gather is null) return null;
            if(wave.focus.x>=0
                && !aiMilitaryMgr.SetGatherFocus(
                    wave.gather,wave.focus,
                    Global::RoleSettings::Tactical::LaneFocusRadius)) {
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
                for(int t=int(wave.focused.length())-1;t>=0;--t)
                    if(wave.focused[t].IsDead()) wave.focused.removeAt(t);
                for (int member=int(wave.members.length())-1;member>=0;--member) {
                    CCircuitUnit@ unit=ai.GetTeamUnit(wave.members[member]);
                    if(unit is null) {
                        wave.members.removeAt(member);
                        continue;
                    }
                    if(unit.task is null || unit.task.IsExternalControlled()
                        || unit.task.GetType()==int(Task::Type::PLAYER)) continue;
                    IFighterTask@ fighter=cast<IFighterTask>(unit.task);
                    if(fighter is null || fighter.GetFightType()!=int(Task::FightType::ATTACK)) continue;
                    const AIFloat3 pos=unit.GetPos(ai.frame);
                    Advance(wave,pos);
                    // A path can finish short of its waypoint. Retry only after
                    // the whole wave stops closing, never on each combat tick.
                    const float distance=MapHelpers::SqDist(pos,wave.focus);
                    if(distance<wave.bestDistance) {
                        wave.bestDistance=distance;
                        wave.progressFrame=ai.frame;
                    } else if(ai.frame-wave.progressFrame>=10*SECOND
                        && wave.bestDistance>Global::RoleSettings::Tactical::LaneFocusRadius
                            *Global::RoleSettings::Tactical::LaneFocusRadius) {
                        wave.focused.resize(0);
                        wave.progressFrame=ai.frame;
                        wave.bestDistance=1e30f;
                    }
                    // SetGatherFocus clears the current combat target and requests
                    // a new path, so apply each waypoint only once per attack.
                    if(wave.focus.x>=0 && wave.focused.findByRef(unit.task)<0
                        && aiMilitaryMgr.SetGatherFocus(unit.task,wave.focus,
                            Global::RoleSettings::Tactical::LaneFocusRadius))
                        wave.focused.insertLast(unit.task);
                }
                if (wave.members.length()==0) waves.removeAt(i);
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
                    +" at="+int(wave.rally.x)+","+int(wave.rally.z)
                    +" focus="+int(wave.focus.x)+","+int(wave.focus.z),1);
                wave.released=true;
                @wave.gather=null;
            }
        }
    }
}
