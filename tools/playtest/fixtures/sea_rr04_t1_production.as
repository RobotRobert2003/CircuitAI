namespace SeaRR04T1Probe {
    int last=-100000;
    int readyCruisers=0, readyAssaultSubs=0;
    bool injectPending=false, injected=false, cleared=false, ratioProbe=false, ratioProbed=false, advancedProbe=false, gateProbe=false, extraProbe=false, missileProbe=false;
    int missileProbeStage=0;
    int extraProbeFrame=-1;
    array<IUnitTask@> pendingTasks;
    void Tick() {
        if (ai.teamId!=0 || ai.frame<30*SECOND || ai.frame-last<5*SECOND) return;
        last=ai.frame;
        const string side=Global::AISettings::Side;
        const string yardName=advancedProbe ? UnitHelpers::GetT2ShipyardForSide(side)
            : side=="armada" ? "armsy" : side=="cortex" ? "corsy" : "legsy";
        const string unitName=side=="armada" ? "armroy" : side=="cortex" ? "corroy" : "legnavyfrigate";
        CCircuitUnit@ yard=null;
        for (uint i=0;i<SeaCombat::owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaCombat::owned[i]);
            if (u !is null && u.circuitDef.GetName()==yardName) { @yard=u; break; }
        }
        if (yard is null) return;
        if (missileProbe && ((missileProbeStage==0 && ai.frame>=40*SECOND)
            || (missileProbeStage==1 && ai.frame>=70*SECOND))) {
            ++missileProbeStage;
            const int completed=SeaCombat::CompletedTierTwoFrontline(side);
            const bool ready=SeaCombat::MissileShipReady(side);
            CCircuitDef@ missile=ai.GetCircuitDef(UnitHelpers::GetNavalMissileShipNameForSide(side));
            IUnitTask@ task=missile is null ? null
                : SeaFactories::Recruit(yard,missile,Task::RecruitType::FIREPOWER);
            AiLog("[RR04MissileGate] completed="+completed
                +" ready="+(ready ? 1 : 0)+" queued="+(task !is null ? 1 : 0));
            if (task !is null && !task.IsDead()) task.Abort();
        }
        CCircuitDef@ anti=ai.GetCircuitDef(unitName);
        if (anti is null) { AiLog("[RR04T1Probe] ERROR missing="+unitName); return; }
        if (extraProbe && extraProbeFrame<0 && ai.frame>=40*SECOND) {
            CCircuitDef@ cruisers=ai.GetCircuitDef(UnitHelpers::GetNavalT2DestroyerNameForSide(side));
            if (readyCruisers>0 && (cruisers is null || cruisers.count<readyCruisers)) return;
            CCircuitDef@ def=ai.GetCircuitDef("cordesolator");
            if (def is null || !yard.circuitDef.CanBuild(def)) {
                AiLog("[RR04ExtraProbe] ERROR missing build edge");
                extraProbeFrame=0;
            } else {
                const bool before=SeaFactories::RR04ExtraReady("cordesolator","sea.rr04.extraNuke",120,0,0);
                IUnitTask@ task=SeaFactories::Recruit(yard,def,Task::RecruitType::FIREPOWER);
                const bool pending=SeaFactories::RR04ExtraReady("cordesolator","sea.rr04.extraNuke",120,0,0);
                if (task !is null && !task.IsDead()) task.Abort();
                const bool cancelled=SeaFactories::RR04ExtraReady("cordesolator","sea.rr04.extraNuke",120,0,0);
                SeaFactories::RR04NoteExtra("cordesolator");
                const bool cooldown=SeaFactories::RR04ExtraReady("cordesolator","sea.rr04.extraNuke",120,0,0);
                AiLog("[RR04ExtraProbe] before="+(before ? 1 : 0)+" queued="+(task !is null ? 1 : 0)
                    +" pending="+(pending ? 1 : 0)+" cancelled="+(cancelled ? 1 : 0)+" cooldown="+(cooldown ? 1 : 0));
                extraProbeFrame=ai.frame;
            }
        }
        if (extraProbe && extraProbeFrame>0 && ai.frame-extraProbeFrame>=120*SECOND) {
            AiLog("[RR04ExtraProbe] expired="+(SeaFactories::RR04ExtraReady("cordesolator","sea.rr04.extraNuke",120,0,0) ? 1 : 0));
            extraProbeFrame=0;
        }
        if (ratioProbe && !ratioProbed && ai.frame>=40*SECOND) {
            if (readyCruisers>0) {
                CCircuitDef@ cruisers=ai.GetCircuitDef(UnitHelpers::GetNavalT2DestroyerNameForSide(side));
                if (cruisers is null || cruisers.count<readyCruisers) return;
            }
            if (readyAssaultSubs>0) {
                CCircuitDef@ subs=ai.GetCircuitDef(SeaCombat::AssaultSubName(side));
                if (subs is null || subs.count<readyAssaultSubs) return;
                AiLog("[RR04T2Probe] assaultSubs="+subs.count);
                if (Global::ModOptions::ExperimentalExtraUnits && side=="cortex") {
                    CCircuitDef@ extra=ai.GetCircuitDef("coronager");
                    AiLog("[RR04T2Probe] extraAssaultSubs="+(extra is null ? 0 : extra.count));
                }
            }
            ratioProbed=true;
            if (!advancedProbe && SeaFleetPlan::Have(ai.GetCircuitDef("corsub"))==49) {
                CCircuitDef@ submarine=ai.GetCircuitDef("corsub");
                IUnitTask@ lastSlot=SeaFactories::Recruit(yard,submarine,Task::RecruitType::FIREPOWER);
                IUnitTask@ excess=SeaFactories::Recruit(yard,submarine,Task::RecruitType::FIREPOWER);
                if (excess !is null) excess.Abort();
                if (lastSlot !is null) lastSlot.Abort();
                AiLog("[SubCapProbe] fiftieth="+(lastSlot !is null ? 1 : 0)
                    +" excess="+(excess !is null ? 1 : 0)+" reopened="+(SeaFactories::AttackSubsFull() ? 0 : 1));
            }
            if (advancedProbe) {
                CCircuitDef@ con=ai.GetCircuitDef(SeaEconomy::Constructor(side,true));
                CCircuitDef@ swarm=ai.GetCircuitDef(side=="armada" ? "armlship" : side=="cortex" ? "corfship" : "leganavyantiswarm");
                CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
                AiLog("[RR04T2Probe] role="+Global::AISettings::Role+" active="+(SeaCombat::Active() ? 1 : 0)
                    +" rr04="+(Global::RoleSettings::Sea::RR04Combat ? 1 : 0)
                    +" workers="+(con is null ? -1 : con.count)
                    +" army="+aiMilitaryMgr.armyCost
                    +" side="+side+" yardSide="+UnitHelpers::GetSideForUnitName(yardName)
                    +" t1="+(UnitHelpers::IsT1Shipyard(yardName) ? 1 : 0)
                    +" t2="+(UnitHelpers::IsT2Shipyard(yardName) ? 1 : 0)
                    +" swarmCanBuild="+(swarm !is null && yard.circuitDef.CanBuild(swarm) ? 1 : 0)
                    +" swarmAvailable="+(swarm !is null && swarm.IsAvailable(ai.frame) ? 1 : 0)
                    +" completedFusions="+(fusion is null ? 0 : fusion.count-aiBuilderMgr.GetUnfinishedCount(fusion)));
            }
            if (gateProbe) {
                CCircuitDef@ heavy=ai.GetCircuitDef(side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship");
                if (heavy is null) AiLog("[RR04GateProbe] ERROR missing heavy");
                else {
                    const bool before=SeaFactories::RR04HeavyAllowed(yard,heavy);
                    IUnitTask@ first=SeaFactories::Recruit(yard,heavy,Task::RecruitType::FIREPOWER);
                    const bool during=SeaFactories::RR04HeavyAllowed(yard,heavy);
                    IUnitTask@ selected=RoleSea::Sea_FactoryAiMakeTask(yard);
                    IBuilderTask@ selectedBuild=selected is null ? null : cast<IBuilderTask>(selected);
                    const string selectedName=selectedBuild is null || selectedBuild.buildDef is null
                        ? "none" : selectedBuild.buildDef.GetName();
                    AiLog("[RR04GateProbe] duringSelected="+selectedName);
                    if (selected !is null && !selected.IsDead()) {
                        if (selectedBuild is null || selectedBuild.target !is null || selected.GetUnits().length()>0)
                            AiLog("[RR04GateProbe] ERROR selected task not disposable");
                        else selected.Abort();
                    }
                    if (first !is null && !first.IsDead()) first.Abort();
                    const bool after=SeaFactories::RR04HeavyAllowed(yard,heavy);
                    AiLog("[RR04GateProbe] before="+(before ? 1 : 0)+" queued="+(first !is null ? 1 : 0)
                        +" during="+(during ? 1 : 0)+" after="+(after ? 1 : 0));
                }
            }
            IUnitTask@ task=RoleSea::Sea_FactoryAiMakeTask(yard);
            IBuilderTask@ build=task is null ? null : cast<IBuilderTask>(task);
            const string chosen=build is null || build.buildDef is null ? "none" : build.buildDef.GetName();
            AiLog("[RR04T1RatioProbe] layout="+(SeaLayout::Active() ? 1 : 0)+" selected="+chosen);
            if (task !is null && !task.IsDead()) {
                if (build is null || build.target !is null || task.GetUnits().length()>0)
                    AiLog("[RR04T1RatioProbe] ERROR task not disposable");
                else task.Abort();
            }
        }
        if (injectPending && !injected && ai.frame>=65*SECOND && SeaFactories::T2Finished(side)) {
            injected=true;
            for (int i=0;i<3;++i) {
                IUnitTask@ task=SeaFactories::Recruit(yard,anti,Task::RecruitType::FIREPOWER);
                if (task is null) { AiLog("[RR04T1Probe] ERROR pending enqueue"); return; }
                pendingTasks.insertLast(task);
            }
        }
        if (injectPending && injected && !cleared && ai.frame>=85*SECOND) {
            cleared=true;
            for (uint i=0;i<pendingTasks.length();++i)
                if (pendingTasks[i] !is null && !pendingTasks[i].IsDead()) pendingTasks[i].Abort();
            pendingTasks.resize(0);
        }
        CCircuitDef@ result=SeaCombat::T1Priority(yard);
        AiLog("[RR04T1Probe] t2="+(SeaFactories::T2Finished(side) ? 1 : 0)
            +" unit="+unitName+" have="+anti.count
            +" pending="+aiFactoryMgr.GetPendingRecruitCount(anti)
            +" selected="+(result is null ? "none" : result.GetName()));
    }
}
