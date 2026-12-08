namespace SeaNativeTaskProbe {
    bool checked=false;
    int lastDebug=-100000;
    int lastProbe=-100000;
    void Tick() {
        if (ai.teamId!=0 || ai.frame<30*SECOND) return;
        if (ai.frame-lastDebug>=15*SECOND) {
            aiMilitaryMgr.SetSeaDebug(true,30*SECOND);
            AiLog("[NativeTaskDebug] "+aiMilitaryMgr.DescribeSeaDebug());
            lastDebug=ai.frame;
        }
        if (checked && ai.frame-lastProbe<15*SECOND) return;
        checked=true; lastProbe=ai.frame;
        for (uint i=0;i<SeaCombat::owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaCombat::owned[i]);
            if (u is null || u.circuitDef.GetName()!="corroy") continue;
            IFighterTask@ f=u.task is null ? null : cast<IFighterTask>(u.task);
            AiLog("[NativeTaskProbe] unit="+u.circuitDef.GetName()+" id="+u.id
                +" type="+(u.task is null ? -1 : u.task.GetType())
                +" fight="+(f is null ? -1 : f.GetFightType())
                +" native="+(SeaOperations::NativeSurfaceUnit(u) ? 1 : 0)
                +" build="+u.GetBuildProgress()
                +" mobile="+(u.circuitDef.IsMobile() ? 1 : 0)
                +" carrier="+u.GetRulesParam("carrier_host_unit_id",-1));
        }
    }
}
