// Supplied task demand isolates assistance; placement and joining remain native.
namespace SeaEconomyAssistProbe {
    bool done=false;
    bool priorityChain=false;
    int leader=-1, phase=0;
    IUnitTask@ order=null;
    array<bool> capChecked(2,false);
    IUnitTask@ MakeTask(CCircuitUnit@ u) {
        if (ai.teamId!=0 || ai.frame<10*SECOND || !SeaConstructor::IsT1(u.circuitDef)) return SeaBuild::Wait();
        IBuilderTask@ current=cast<IBuilderTask>(u.task);
        if (current !is null && !current.IsDead()
            && current.GetBuildType()<int(Task::BuildType::REPAIR)) return current;
        SeaEconomy::Tick();
        if (leader<0) leader=u.id;
        const string name=phase==0 ? "armtide" : "armfmkr";
        CCircuitDef@ d=ai.GetCircuitDef(name);
        if (d is null) return SeaBuild::Wait();
        if (d.count-aiBuilderMgr.GetUnfinishedCount(d)>=2) {
            if (phase==0) { phase=1; @order=null; return SeaBuild::Wait(); }
            if (!done) { done=true; GenericHelpers::LogUtil("[SeaEconomyAssistProbe] DONE",1); }
            return SeaBuild::Wait();
        }
        if ((order is null || order.IsDead()) && u.id==leader) {
            const Task::BuildType kind=phase==0 ? Task::BuildType::ENERGY : Task::BuildType::CONVERT;
            @order=SeaBuild::Place(u,name,kind);
            GenericHelpers::LogUtil("[SeaEconomyAssistProbe] order unit="+name+" worker="+u.id
                +" accepted="+(order !is null),1);
            return order is null ? SeaBuild::Wait() : order;
        }
        if (order !is null && !order.IsDead() && !capChecked[phase]) {
            const Task::BuildType kind=phase==0 ? Task::BuildType::ENERGY : Task::BuildType::CONVERT;
            IUnitTask@ duplicate=SeaBuild::Place(u,name,kind);
            GenericHelpers::LogUtil("[SeaEconomyAssistProbe] "+(duplicate is null ? "PASS cap" : "FAIL duplicate")
                +" unit="+name,1);
            capChecked[phase]=true;
        }
        if (u.id==SeaEconomy::mexWorker || SeaExpansion::Worker(u)) return SeaBuild::Wait();
        if (priorityChain) {
            // Supply an available helper at the framed-project decision point;
            // unframed native build-power limits need not permit a second seat.
            IBuilderTask@ project=cast<IBuilderTask>(order);
            if (project is null || project.IsDead() || project.target is null
                || project.target.GetBuildProgress()>=1) return SeaBuild::Wait();
            SeaExpansion::jobs.delete(""+u.id);
        }
        IUnitTask@ help=priorityChain ? SeaBuild::PriorityGrowth(u) : SeaBuild::EconomyAssist(u);
        return help is null ? SeaBuild::Wait() : help;
    }
    IUnitTask@ Produce(CCircuitUnit@ u) { return aiFactoryMgr.Enqueue(TaskS::Wait(false,SECOND)); }
}
