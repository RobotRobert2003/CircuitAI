namespace SeaRecoveryGroups {
    dictionary passed;
    bool reset=false;
    void Check(const string &in key,bool ok) {
        if (passed.exists(key)) return;
        passed.set(key,true);
        AiLog("[SeaRecoveryGroups] "+(ok ? "PASS " : "FAIL ")+key);
    }
    void Tick() {
        if (ai.teamId!=0) return;
        const int seconds=ai.frame/SECOND;
        const int body=aiBattle.WaterBody(AIFloat3(6200,0,10700),false);
        if (seconds>=20 && seconds<30) Check("empty",!SeaRecovery::HasRepair(body));
        if (seconds>=36 && seconds<60) {
            Check("split",SeaRecovery::repairCount==2 && SeaRecovery::salvageCount==2 && SeaRecovery::HasRepair(body));
            if (!passed.exists("other-body")) {
                int other=-1;
                for (int z=256;z<AiTerrainHeight() && other<0;z+=512)
                    for (int x=256;x<AiTerrainWidth();x+=512) {
                        const int candidate=aiBattle.WaterBody(AIFloat3(x,0,z),false);
                        if (candidate>=0 && candidate!=body) { other=candidate; break; }
                    }
                Check("other-body",other>=0 && !SeaRecovery::HasRepair(other));
            }
            for (uint i=0;i<SeaRecovery::subs.length();++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(SeaRecovery::subs[i]);
                IBuilderTask@ task=u is null ? null : cast<IBuilderTask>(u.task);
                if (task is null) continue;
                const int kind=task.GetBuildType();
                if ((SeaRecovery::RepairUnit(u) && (kind==int(Task::BuildType::RECLAIM) || kind==int(Task::BuildType::RESURRECT)))
                    || (!SeaRecovery::RepairUnit(u) && kind==int(Task::BuildType::REPAIR)))
                    Check("ownership",false);
            }
        }
        if (seconds>=60 && !reset) {
            reset=true;
            array<int> ids=SeaRecovery::subs, roles;
            for (uint i=0;i<ids.length();++i) roles.insertLast(SeaRecovery::RepairUnit(ai.GetTeamUnit(ids[i])) ? 0 : 1);
            SeaRecovery::Reset();
            bool same=SeaRecovery::repairCount==2 && SeaRecovery::salvageCount==2;
            for (uint i=0;i<ids.length();++i)
                same=same && roles[i]==(SeaRecovery::RepairUnit(ai.GetTeamUnit(ids[i])) ? 0 : 1);
            Check("reset",same);
        }
        if (seconds>=76 && seconds<90)
            Check("salvage-only",SeaRecovery::repairCount==0 && SeaRecovery::salvageCount==2 && !SeaRecovery::HasRepair(body));
        if (seconds>=98)
            Check("replacement",SeaRecovery::repairCount==1 && SeaRecovery::salvageCount==2 && SeaRecovery::HasRepair(body));
    }
}
