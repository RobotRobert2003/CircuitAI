namespace SeaExpansionEscortProbe {
    int last=-100000;
    bool ran=false;
    void Tick() {
        if (ran || ai.teamId!=0 || ai.frame<30*SECOND) return;
        last=ai.frame; ran=true;
        CCircuitUnit@ worker=null;
        array<int> guards;
        array<Id>@ ids=ai.GetOwnedUnitIds();
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (unit is null) continue;
            if (SeaConstructor::IsT1(unit.circuitDef)) @worker=unit;
            if (unit.circuitDef.GetName()=="armdecade"
                || unit.circuitDef.GetName()=="coresupp"
                || unit.circuitDef.GetName()=="legnavyscout")
                guards.insertLast(unit.id);
        }
        if (worker is null) { AiLog("[SEA][ExpansionEscortProbe] missing worker"); return; }
        SeaExpansion::Added(worker);
        IUnitTask@ mex=SeaExpansion::Make(worker);
        IBuilderTask@ build=cast<IBuilderTask>(mex);
        if (mex !is null && !mex.IsDead()) aiBuilderMgr.AssignTask(worker,mex);
        const bool assigned=worker.task is mex;
        AiLog("[SEA][Expansion] mex ship="+worker.id+" probe="
            +(build !is null && build.GetBuildType()==int(Task::BuildType::MEX) ? 1 : 0)
            +" assigned="+(assigned ? 1 : 0));
        for (uint i=0;i<guards.length();++i) {
            CCircuitUnit@ guard=ai.GetTeamUnit(guards[i]);
            IUnitTask@ task=SeaExpansion::MilitaryTask(guard);
            AiLog("[SEA][ExpansionEscortProbe] unit="+guards[i]
                +" task="+(task !is null ? 1 : 0));
        }
    }
}
