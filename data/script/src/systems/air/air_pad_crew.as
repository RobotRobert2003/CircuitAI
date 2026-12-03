// Owner 2026-12-03: AIR's eco pad gets its own T2 constructor. Once the pad exists and an
// advanced air plant stands (the first-fusion gates), the plant builds one extra T2 air
// constructor; the first T2 air constructor that asks for work while none is held is
// claimed (ahead of the early mex upgraders) and reserved for the pad: its fusions, its
// advanced fusions, advanced converters while energy floats, and assisting the pad reactor
// under way, and the pad's advanced converters as the pad's converter cap and energy
// overflow dictate (owner, same day). It never upgrades mexes, assists other construction or reclaims. It goes back
// to normal duty only when the pad is full (no free reactor bay, no frame to help, no room
// to pack another reactor), so a full pad never leaves it waiting for ever.
// Null safety: the constructor is held by id and resolved with ai.GetTeamUnit on every ask;
// a dead, gifted or retiring unit clears the claim (UnitRemoved too). The factory order is
// held as a handle and dropped once dead. Every reservation helper below returns -1 or null
// on a full pad, and each caller checks it.
// Cost: O(1) per ask outside the pad's own rules (two id compares); the pad rules are the
// ones AIR already runs (PadFirstFusion, PadReactor, PadSlot).
namespace AirPadCrew {
    int crewId = -1;
    IUnitTask@ recruit = null;
    int holdUntil = -1;
    int recruits = 0;
    int releasedFull = -1;     // frame the crew went back to normal duty with a full pad (-1: never)
    int lastLog = -100000;

    bool On() { return Global::RoleSettings::Air::EcoPadCrew && Global::AISettings::Role == AiRole::AIR; }
    bool Owns(int id) { return crewId >= 0 && id == crewId; }
    CCircuitUnit@ Crew()
    {
        if (crewId < 0) return null;
        CCircuitUnit@ u = ai.GetTeamUnit(crewId);
        if (u is null || u.circuitDef is null || Lifecycle::IsRetiring(u)) { crewId = -1; return null; }
        return u;
    }
    bool IsT2AirCon(CCircuitUnit@ u)
    {
        return u !is null && u.circuitDef !is null && u.circuitDef.IsMobile() && !UnitHelpers::IsCommander(u.circuitDef)
            && UnitHelpers::GetConstructorTier(u.circuitDef) >= 2 && UnitHelpers::IsAirConstructor(u.circuitDef);
    }
    // The pad has work for its crew: a free reactor, fusion or converter bay, a reactor frame
    // under way, or the pad can still pack one into its spare ground.
    bool PadOpen()
    {
        AirEcoLayout::Block@ b = AirEcoLayout::Pad();
        if (b is null) return false;
        if (AirBuild::ReactorPending()) return true;
        const string side = Global::AISettings::Side;
        CCircuitDef@ af = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side));
        if (af is null) return false;
        if (AirEcoLayout::PadFreeBays(b, b.reactorGroup, af) > 0) return true;
        CCircuitDef@ conv = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(side));
        if (conv !is null && AirEcoLayout::PadFreeBays(b, b.convGroup, conv) > 0) return true;
        for (uint i = 0; i < b.fusionSlots.length(); ++i)
            if (b.fusionSlots[i] >= 0 && aiTerrainMgr.GetReservationState(b.fusionSlots[i]) == 0) return true;
        return aiTerrainMgr.CanPackNearGroup(b.zone, af, b.group, b.facing, 0.0f, 0.0f);
    }
    bool Wanted()
    {
        return On() && releasedFull < 0 && AirEcoLayout::PadActive() && AirEconomy::t2 > 0 && !MetalEconomy::Active() && PadOpen();
    }
    void UnitRemoved(CCircuitUnit@ unit)
    {
        if (unit !is null && Owns(unit.id)) {
            crewId = -1;
            GenericHelpers::LogUtil("[AIR][PadCrew] pad constructor lost", 1);
        }
    }
    // Factory hook (AIR, before the early mex upgraders): one extra T2 air constructor for the pad.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ factory)
    {
        if (!Wanted() || factory is null || factory.circuitDef is null
            || !UnitHelpers::IsT2AircraftPlant(factory.circuitDef.GetName()) || Crew() !is null) return null;
        if (recruit !is null && !recruit.IsDead()) return null;
        // the constructor just built asks for work (and is claimed) within a few seconds
        if (recruit !is null) { @recruit = null; holdUntil = ai.frame + 10 * SECOND; }
        if (ai.frame < holdUntil || recruits >= AiMax(1, Global::RoleSettings::Air::EcoPadCrewRecruits)) return null;
        CCircuitDef@ d = ai.GetCircuitDef(UnitHelpers::GetT2AirConstructorNameForSide(Global::AISettings::Side));
        if (d is null || !d.IsAvailable(ai.frame) || !factory.circuitDef.CanBuild(d)) return null;
        @recruit = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, d, factory.GetPos(ai.frame), 64.f));
        if (recruit !is null && recruit.IsDead()) @recruit = null;
        if (recruit !is null) {
            ++recruits;
            GenericHelpers::LogUtil("[AIR][PadCrew] " + factory.circuitDef.GetName() + " builds " + d.GetName() + " for the eco pad (" + recruits + ")", 1);
        }
        return recruit;
    }
    IUnitTask@ Hold(CCircuitUnit@ u)
    {
        return aiBuilderMgr.Enqueue(TaskB::Wait(3 * SECOND));
    }
    // The pad's work for its constructor, or null when there is none right now.
    IUnitTask@ PadWork(CCircuitUnit@ u)
    {
        IUnitTask@ t = AirGrowth::PadFirstFusion(u);
        if (t !is null) return AirBuild::Record(t, "padcrew.fusion.first", u);
        @t = AirGrowth::PadReactor(u);
        if (t !is null) return AirBuild::Record(t, "padcrew.reactor", u);
        // A reactor frame of ours on the pad without a completed reactor yet (PadReactor
        // assists only with HasReactor or an order pending): help it.
        CCircuitUnit@ frame = AirBuild::FirstFusionFrame();
        if (frame !is null && aiTerrainMgr.CanReachAt(u, frame.GetPos(ai.frame), u.circuitDef.GetBuildDistance())) {
            @t = aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 20 * SECOND));
            if (t !is null) return AirBuild::Record(t, "padcrew.fusion.assist", u);
        }
        // Owner 2026-12-03: the pad's advanced converters too, as the pad logic dictates (the
        // reactors' energy: AirEcoLayout::PadConverterCap) and as energy overflow dictates
        // (PadConverterCap lifts while energy floats and metal does not). Never while metal
        // floats. AirLayout::Place -> PlaceBlocks applies the same caps and the income draw
        // share again and returns null on a full pad (no bay, no spare ground), checked here.
        if (AirEconomy::HasReactor() && !AirEconomy::MetalFloating()) {
            CCircuitDef@ conv = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side));
            if (conv !is null && AirBuild::Can(u, conv)) {
                const int have = conv.count + aiBuilderMgr.GetUnfinishedCount(conv);
                const int inFlight = aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::CONVERT), conv) + aiBuilderMgr.GetUnfinishedCount(conv);
                const bool overflow = AirEconomy::EnergyFloating();
                if ((overflow || have < AirEcoLayout::PadConverterCap(conv)) && inFlight < AirThinHome::ConverterParallel()) {
                    @t = AirLayout::Place(u, conv, Task::BuildType::CONVERT, overflow ? Task::Priority::HIGH : Task::Priority::NORMAL);
                    if (t !is null) return AirBuild::Record(t, overflow ? "padcrew.converter.overflow" : "padcrew.converter", u);
                }
            }
        }
        return null;
    }
    // Builder hook, before the early mex upgraders. keep = true: u is the pad's and must not
    // fall through to other programs (it waits for the pad's next job instead).
    IUnitTask@ Work(CCircuitUnit@ u, bool &out keep)
    {
        keep = false;
        if (!On() || u is null || u.circuitDef is null) return null;
        CCircuitUnit@ crew = Crew();
        if (crew is null) {
            if (!Wanted() || !IsT2AirCon(u) || EarlyMexUpgraders::IsClaimed(u.id) || EarlyMexUpgraders::OwnedElsewhere(u)) return null;
            crewId = u.id;
            @crew = u;
            GenericHelpers::LogUtil("[AIR][PadCrew] " + u.circuitDef.GetName() + " " + u.id + " reserved for the eco pad", 1);
        }
        if (crew.id != u.id) return null;
        keep = true;
        IUnitTask@ t = PadWork(u);
        if (t !is null) return t;
        if (!PadOpen()) {
            // Pad full: back to normal duty for the rest of the game (no null wait loop).
            releasedFull = ai.frame;
            crewId = -1;
            keep = false;
            GenericHelpers::LogUtil("[AIR][PadCrew] pad full: constructor " + u.id + " back to normal duty", 1);
            return null;
        }
        if (ai.frame - lastLog >= 60 * SECOND) {
            lastLog = ai.frame;
            GenericHelpers::LogUtil("[AIR][PadCrew] constructor " + u.id + " waits for the pad's next reactor (M=" + int(AirEconomy::metal)
                + " bank " + int(AirEconomy::bankM) + ")", 1);
        }
        return Hold(u);
    }
}
