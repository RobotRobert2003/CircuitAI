// TECH energy-reclaim transition: three stable worker seats, claimed on existing asks.
// No periodic army census or per-frame placement scan. IDs are revalidated on each use;
// air replacement releases a bot without interrupting its paid construction.
namespace TechGrowth {
    bool active=false;
    // Owner 2026-11-24 (Baryon Tar Lake): once our own mexes are upgraded to T2 the T2 constructors
    // split at once: one AFUS seat, one T2 converter seat (the defence crew keeps Pinpointers and the
    // antinuke). Before this the two T2 seats waited for T1 energy reclaim (~14 min there), and the
    // Pinpointers took both T2 constructors for 2 min after the second AFUS. Latched: a new T1 mex
    // later does not drop the seats.
    bool t2Seats=false;
    bool T2SeatsOn() {
        if(t2Seats) return true;
        if(!Global::RoleSettings::Tech::GrowthT2SeatsAfterMexUpgrade) return false;
        if(Economy::MexTracker::myMexes.length()==0 || EarlyMexUpgraders::UpgradedCount()==0
            || EarlyMexUpgraders::OpenCount()>0) return false;
        t2Seats=true;
        GenericHelpers::LogUtil("[TECH][Growth] own mexes upgraded ("+EarlyMexUpgraders::UpgradedCount()
            +"): T2 AFUS and converter seats open",1);
        return true;
    }
    bool SeatsOn() { return active || T2SeatsOn(); }
    int Finished(const string &in name) {
        CCircuitDef@ d=ai.GetCircuitDef(name);
        return d is null?0:d.count-aiBuilderMgr.GetUnfinishedCount(d);
    }
    bool FoundationReady() {
        const string side=Global::AISettings::Side;
        if(UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors())
            +UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2AirConstructors())==0) return false;
        if(Finished(UnitHelpers::GetFusionNameForSide(side))+Finished(UnitHelpers::GetAdvFusionNameForSide(side))==0) return false;
        const int owned=int(Economy::MexTracker::myMexes.length());
        return EarlyMexUpgraders::OpenCount()==0
            || EarlyMexUpgraders::UpgradedCount()>=AiMin(Global::RoleSettings::Tech::GrowthSeatMexUpgrades,AiMax(1,owned));
    }
    bool reclaimMarked=false;
    int lastTick=-SECOND;
    int nanoId=-1, afusId=-1, converterId=-1;
    void MarkEnergyReclaim() {
        // Commit only after an actual reclaim task is accepted. Recruitment is
        // deferred until the next policy tick, outside that task's assignment.
        reclaimMarked=true;
        aiTerrainMgr.SetLayoutInt("tech.growth.reclaim",1);
    }
    bool Available(CCircuitUnit@ u) {
        if(u is null || u.circuitDef is null || u.GetBuildProgress()<1.f) return false;
        if(TechAirFoundry::Owns(u.id) || Team::Ferry::IsGift(u.id) || Team::Recovery::IsGift(u.id)
            || UnitHelpers::IsCommander(u.circuitDef) || SeaConstructor::IsT1(u.circuitDef)
            || SeaConstructor::IsT2(u.circuitDef) || TechHarbour::IsHoverConstructor(u.circuitDef)
            || FrontlineEngineering::members.exists(""+u.id) || TechDefenceCrew::Owns(u.id) || EarlyMexUpgraders::IsClaimed(u.id)
            || LolCannon::IsCrew(u.id) || LrpcBlock::IsCrew(u.id)) return false;
        return u.task is null || (!u.task.IsExternalControlled() && !u.task.IsEnemyReclaim()
            && u.task.GetType()!=int(Task::Type::PLAYER) && u.task.GetType()!=int(Task::Type::RETREAT));
    }
    bool Alive(int id) { return id>=0 && Available(ai.GetTeamUnit(id)); }
    bool CanBuild(CCircuitUnit@ u,const string& in name) {
        CCircuitDef@ def=ai.GetCircuitDef(name);
        return def !is null && u.circuitDef.CanBuild(def);
    }
    void Tick() {
        if(ai.frame<lastTick+SECOND) return;
        lastTick=ai.frame;
        if(!Global::RoleSettings::Tech::GrowthEnabled || Global::AISettings::Role!=AiRole::TECH) {
            active=false; nanoId=-1; afusId=-1; converterId=-1; return;
        }
        // Owner 2026-11-30: the seats open with a T2 constructor, a standing fusion/AFUS and the mex
        // foundation (GrowthSeatMexUpgrades own mexes upgraded, or none open). Once a second until
        // latched: a few fixed-roster count reads, no unit scan.
        if(!t2Seats && Global::RoleSettings::Tech::GrowthSeatsAtFusion && FoundationReady()) {
            t2Seats=true;
            GenericHelpers::LogUtil("[TECH][Growth] fusion and mex foundation stand (upgraded "+EarlyMexUpgraders::UpgradedCount()
                +", open "+EarlyMexUpgraders::OpenCount()+"): AFUS and converter seats open (dedicated eco builders)",1);
        }
        if(!active && (reclaimMarked || aiTerrainMgr.GetLayoutInt("tech.growth.reclaim",0)>0)) {
            active=true;
            GenericHelpers::LogUtil("[TECH][Growth] enabled: T1 energy reclaim started",1);
            Recruit();
        }
        // The transition is permanent. Resource admission controls construction,
        // not worker ownership, so spending the reclaim bank cannot oscillate roles.
        if(!Alive(nanoId)) nanoId=-1;
        if(!Alive(afusId)) afusId=-1;
        if(!Alive(converterId)) converterId=-1;
        if(SeatsOn() && Alive(TechBuild::airAfusId)) afusId=TechBuild::airAfusId;
        if(SeatsOn() && Alive(TechBuild::airConvId)) converterId=TechBuild::airConvId;
    }
    bool Dedicated(CCircuitUnit@ u) {return u !is null && ((active && u.id==nanoId) || (SeatsOn() && (u.id==afusId || u.id==converterId)));}
    // Owner 2026-11-30: the AFUS/converter seat holders and the D-108 air roles are exclusive.
    bool EcoSeat(CCircuitUnit@ u) {
        return u !is null && ((SeatsOn() && (u.id==afusId || u.id==converterId)) || TechBuild::IsDedicatedAirCon(u));
    }
    bool Exclusive(CCircuitUnit@ u) {
        if(Global::AISettings::Role!=AiRole::TECH || !Global::RoleSettings::Tech::EcoSeatsExclusive
            || !Global::RoleSettings::Tech::ExperimentalBuild || !EcoSeat(u)) return false;
        // Owner 2026-12-15: while the T2 heavy rush holds the AFUS, the AFUS seat and the D-108 air AFUS
        // builder are ordinary builders (no AFUS to build or help); the converter seat stays its own.
        if(TechHeavyRush::HoldsAfus() && (u.id==afusId || u.id==TechBuild::airAfusId)) return false;
        return true;
    }
    // Rows a seat holder may take: its own construction, its seat, the support turret for its site,
    // and the rush's chain while the nuke rush runs (eco.growth/air.dedicated are skipped then).
    bool SeatRow(const string &in key, bool nukeRush) {
        return key=="ferry.cargo" || key=="keep.current" || key=="eco.growth" || key=="air.dedicated"
            || key=="eco.support" || (nukeRush && key=="chain.next")
            || (key=="defence.antinuke" && AntiNukeOwed())
            // The AFUS block's flak (EcoFlak: the minimum once an AFUS stands, more when enemy air
            // comes near; one order per 30 s cooldown): headless 12-01, the seats held the T2
            // constructors that used to build it and bomber raids set off the packed AFUS.
            || key=="eco.flak";
    }
    // The first antinuke is owed (due by time, none standing, or its frame up) and no defence crew
    // lives to build it: the seats may build or help it. Headless 11-30 Carrot nuke batch: the seats
    // held the only free T2 constructors, no antinuke was ordered and both candidate bases fell.
    bool AntiNukeOwed() {
        if(ai.frame<Global::RoleSettings::Tech::AntiNukeAfterSeconds*SECOND) return false;
        if(TechDefenceCrew::crewId>=0 && ai.GetTeamUnit(TechDefenceCrew::crewId) !is null) return false;
        return Layout::AntiNukeFrame() !is null || EconomyHelpers::GetAntiNukeCount()==0;
    }
    // A newly finished T2 constructor fills a vacant AFUS/converter seat before donation can take it.
    bool ClaimOnBuilt(CCircuitUnit@ u) {
        if(!Global::RoleSettings::Tech::GrowthSeatsAtFusion || u is null) return false;
        Tick();
        if(!SeatsOn() || (afusId>=0 && converterId>=0)) return false;
        const int seat=Claim(u);
        if(seat>=2) GenericHelpers::LogUtil("[TECH][Growth] new "+u.circuitDef.GetName()+" "+u.id+" takes the "+(seat==2?"AFUS":"converter")+" seat",1);
        return seat>=2;
    }
    // The seat has been open EcoSeatVacantSeconds: the T2 bot lab makes a constructor for it.
    int vacantSince=-1;
    bool SeatVacantLong() {
        if(!Global::RoleSettings::Tech::GrowthSeatsAtFusion || !SeatsOn() || (afusId>=0 && converterId>=0)) { vacantSince=-1; return false; }
        if(vacantSince<0) vacantSince=ai.frame;
        return ai.frame-vacantSince>=Global::RoleSettings::Tech::EcoSeatVacantSeconds*SECOND;
    }
    void Recruit() {
        // Once on mode entry, not per tick: reuse the revision-owned constructor
        // subset. Wake only the three seats; do not abandon paid construction.
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Global::AISettings::Side));
        if(nano is null) return;
        array<Id>@ workers=OwnedEconomy::Workers(nano);
        for(uint i=0;i<workers.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(workers[i]);
            IBuilderTask@ task=u is null?null:cast<IBuilderTask>(u.task);
            // Leave the builder that started retirement to collect its refund.
            // It may claim a still-vacant seat on its next ordinary work ask.
            if(task !is null && task.GetBuildType()==int(Task::BuildType::RECLAIM)) continue;
            Claim(u);
        }
        array<int> seats={nanoId,afusId,converterId};
        for(uint i=0;i<seats.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(seats[i]);
            if(u is null || u.task is null || u.task.IsExternalControlled() || u.task.IsEnemyReclaim()
                || u.task.GetType()==int(Task::Type::PLAYER) || u.task.GetType()==int(Task::Type::RETREAT)) continue;
            if(TechBuild::KeepCurrent(u) is null) aiBuilderMgr.AssignTask(u,TechBuild::Wait(SECOND));
        }
    }
    int Claim(CCircuitUnit@ u) {
        Tick();
        if(!SeatsOn() || !Available(u)) return 0;
        const string side=Global::AISettings::Side;
        const int tier=UnitHelpers::GetConstructorTier(u.circuitDef);
        if(active && tier==1 && CanBuild(u,UnitHelpers::GetT1NanoNameForSide(side))) {
            CCircuitUnit@ current=ai.GetTeamUnit(nanoId);
            if(nanoId<0 || (UnitHelpers::IsAirConstructor(u.circuitDef) && current !is null
                && !UnitHelpers::IsAirConstructor(current.circuitDef))) nanoId=u.id;
        }
        if(tier>=2) {
            if(afusId<0 && u.id!=converterId && CanBuild(u,UnitHelpers::GetAdvFusionNameForSide(side))) afusId=u.id;
            else if(converterId<0 && u.id!=afusId && CanBuild(u,UnitHelpers::GetAdvEnergyConverterNameForSide(side))) converterId=u.id;
        }
        return u.id==nanoId?1:u.id==afusId?2:u.id==converterId?3:0;
    }
    float PowerTarget(const EcoPlanner::State@ state, CCircuitUnit@ project) {
        const float backlogTarget=TechEconomyMath::GrowthPowerTarget(aiEconomyMgr.metal.income,aiEconomyMgr.metal.current,
            Global::RoleSettings::Tech::GrowthMetalReserve,Global::RoleSettings::Tech::GrowthDrainSeconds,
            Global::RoleSettings::Tech::EcoBuildPowerPerMetal);
        const float projectTarget=TechEconomyMath::CapacityTarget(state.mIncome,
            Global::RoleSettings::Tech::EcoBuildPowerPerMetal,Global::RoleSettings::Tech::PowerBuildPowerPerMetal,
            state.eIncome,aiEconomyMgr.energy.current,Global::RoleSettings::Tech::PowerCapacityBankSeconds,
            project is null?0.f:project.circuitDef.GetBuildTime(),project is null?0.f:project.circuitDef.costE);
        // A full bank is direct evidence of unspent capacity. Use the
        // existing per-income ceiling rather than whichever nearby frame
        // happened to populate the shared context (often a small turret).
        const bool full=state.mStor>0.f && state.mCur>=state.mStor*.9f
            && state.eStor>0.f && state.eCur>=state.eStor*.5f;
        const float fundedCeiling=full ? AiMax(state.mIncome,aiEconomyMgr.metal.income)
            * Global::RoleSettings::Tech::PowerBuildPowerPerMetal : 0.f;
        return AiMax(AiMax(backlogTarget,projectTarget),fundedCeiling);
    }
    IUnitTask@ SupportCurrentReactor(CCircuitUnit@ u,const EcoPlanner::State@ state) {
        IBuilderTask@ task=cast<IBuilderTask>(Builder::EnergyBuildTask);
        if(task is null || task.IsDead() || task.target is null || task.buildDef is null
            || task.buildDef.GetName()!=UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side)
            || task.target.GetBuildProgress()>=1.f || Layout::nano is null
            || aiEconomyMgr.isEnergyStalling || aiEconomyMgr.metal.current<Layout::nano.costM) return null;
        const AIFloat3 at=task.target.GetPos(ai.frame);
        // Reuse the current project handle: no extra unfinished-unit census.
        // Aggregate home power cannot serve an AFUS outside those turrets' reach.
        // The native power query scans O(N) owned units on this worker's work ask,
        // not every Tick. Keep this cost in the deferred 16-AI comparisons.
        const float local=aiBuilderMgr.GetStaticBuildPowerNear(at,Layout::nano.GetBuildDistance());
        const float desired=AiMin(PowerTarget(state,task.target),task.buildDef.GetBuildTime()
            /AiMax(1.f,Global::RoleSettings::Tech::GrowthDrainSeconds));
        if(local+state.arrivingBuildPower>=desired) return null;
        Layout::PrepareEconomySupport(at,u);
        return Layout::EconomySupport(u);
    }
    // Owner 2026-11-30 (dedicated eco builders): the AFUS seat (2) and the converter seat (3) trade
    // places with the energy balance, so neither stands idle while the other's structure is wanted:
    // a floating bank sends the AFUS seat to converters; no conversion headroom sends the converter
    // seat to the AFUS frame. Each branch is one admission check and at most one bounded native
    // lookup (FindUnfinishedNear) on this worker's own ask; no scan, no extra commands.
    // Seat diagnostics: the branch each seat took, logged when it changes (at most one line per
    // seat per 20 s). Two strings and two ints; no scan.
    array<string> seatWhy={"","","",""};
    array<int> seatWhyFrame={-100000,-100000,-100000,-100000};
    IUnitTask@ Note(int seat,CCircuitUnit@ u,const string &in why,IUnitTask@ work) {
        if(seat>=0 && seat<4 && (seatWhy[seat]!=why) && ai.frame-seatWhyFrame[seat]>=20*SECOND) {
            seatWhy[seat]=why; seatWhyFrame[seat]=ai.frame;
            GenericHelpers::LogUtil("[TECH][Growth] seat "+(seat==2?"AFUS":"converter")+" "+u.id+": "+why
                +" | M +"+int(aiEconomyMgr.metal.income)+" bank "+int(aiEconomyMgr.metal.current)
                +", E +"+int(aiEconomyMgr.energy.income)+" bank "+int(aiEconomyMgr.energy.current)+"/"+int(aiEconomyMgr.energy.storage),1);
        }
        return work;
    }
    int floatStallSince=-1;   // energy floats and no converter could be placed or helped since this frame
    int afusIdleSince=-1;     // energy floats and the AFUS seat had no AFUS to start or help since this frame
    // The AFUS seat (2): turrets at its reactor, the chain's first fusion while owed, then start the next
    // AFUS (funded, energy not floating, or idle EcoSeatFloatStallSeconds on a floating bank) or help the
    // one going up. Never converters, flak or other work. Same admission as before (CanStartAfus,
    // EnergyAllowed, the rush chains' fusion-owed gate); one bounded lookup per ask, no scan.
    IUnitTask@ AfusSeatWork(CCircuitUnit@ u,const EcoPlanner::State@ state,CCircuitDef@ afus,const string &in afusName,
            bool floats,bool funded,const string &in flags) {
        if(afus is null) return Note(2,u,"waits (no def)"+flags,null);
        TechBuild::LiftCapForRole(afusName);
        IUnitTask@ work=SupportCurrentReactor(u,state);
        if(work !is null) return Note(2,u,"turret for the AFUS frame"+flags,work);
        const bool fusionOwed=TechChain::FusionOwed();
        if(fusionOwed) {
            const string fusName=UnitHelpers::GetFusionNameForSide(Global::AISettings::Side);
            @work=TechBuild::AssistNearestOf(u,fusName);
            if(work is null) {
                CCircuitDef@ fus=ai.GetCircuitDef(fusName);
                if(fus !is null && aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY),fus)==0) {
                    TechBuild::LiftCapForRole(fusName);
                    @work=TechBuild::BuildByLayout(u,fusName,Task::BuildType::ENERGY);
                }
            }
            if(work !is null) return Note(2,u,"builds/assists the first fusion (before any AFUS)"+flags,work);
        }
        if(!floats) afusIdleSince=-1;
        const int waitFrames=Global::RoleSettings::Tech::EcoSeatFloatStallSeconds*SECOND;
        const bool stalled=floats && afusIdleSince>=0 && ai.frame-afusIdleSince>=waitFrames;
        if(!fusionOwed && (!floats || funded || stalled)) {
            @work=TechBuild::BuildByLayout(u,afusName,Task::BuildType::ENERGY,funded || stalled);
            if(work !is null) {
                afusIdleSince=-1;
                return Note(2,u,(stalled && !funded?"builds/assists an AFUS (idle on a floating bank)":"builds/assists an AFUS")+flags,work);
            }
        }
        @work=TechBuild::AssistAfus(u);
        if(work is null) @work=TechBuild::AssistNearestOf(u,afusName);
        if(work !is null) { afusIdleSince=-1; return Note(2,u,"helps the AFUS frame"+flags,work); }
        if(floats && afusIdleSince<0) afusIdleSince=ai.frame;
        string why;
        if(fusionOwed) why="first fusion owed";
        else if(TechHeavyRush::HoldsAfus()) why="heavy rush holds the AFUS";
        else if(!TechBuild::CanStartAfus(afus)) why="AFUS commitment";
        else if(floats && !funded && !stalled) why="not funded, floating "+((ai.frame-afusIdleSince)/SECOND)+" of "
            +Global::RoleSettings::Tech::EcoSeatFloatStallSeconds+" s";
        else if(!TechBuild::EnergyAllowed(afusName) && !(funded || stalled)) why="energy not allowed";
        else why="no AFUS site";
        return Note(2,u,"waits ("+why+")"+flags,null);
    }
    IUnitTask@ SeatWork(CCircuitUnit@ u,int seat,const EcoPlanner::State@ state) {
        const string side=Global::AISettings::Side;
        const string afusName=UnitHelpers::GetAdvFusionNameForSide(side);
        const string convName=UnitHelpers::GetAdvEnergyConverterNameForSide(side);
        CCircuitDef@ conv=ai.GetCircuitDef(convName);
        CCircuitDef@ afus=ai.GetCircuitDef(afusName);
        IUnitTask@ work;
        const bool floats=TechChain::EnergyBankFloats();
        const bool headroom=conv !is null && EcoPlanner::TechConversionHeadroom()>=aiEconomyMgr.GetEnergyUse(conv);
        // Both banks full (headless 11-30 Bismuth 15 min: metal 3,854 with energy floating): the metal
        // already funds the next AFUS, so the AFUS seat starts it instead of more converters.
        const bool funded=afus !is null && TechEconomyMath::FundedGrowthReactor(
            aiEconomyMgr.metal.current,afus.costM,TechBuild::MetalIncomeMin(),
            Global::RoleSettings::Tech::GrowthFundShare,Global::RoleSettings::Tech::GrowthFundSeconds,
            aiEconomyMgr.energy.current,aiEconomyMgr.energy.storage,aiEconomyMgr.energy.income,afus.costE,
            Global::RoleSettings::Tech::GrowthDrainSeconds,aiEconomyMgr.isEnergyStalling);
        // Owner 2026-12-04: a full metal bank makes no converter worth building (Bismuth 19:00-21:30:
        // both seats on converters at 95% metal); the converter seat helps the AFUS instead.
        const bool metalFull=TechEconomyMath::MetalBankFull(aiEconomyMgr.metal.current,aiEconomyMgr.metal.storage);
        const string flags=(floats?" floats":"")+(headroom?" headroom":"")+(funded?" funded":"")+(metalFull?" metalfull":"");
        if(!floats) floatStallSince=-1;
        // Owner 2026-12-12 (Scylla, TECH team 8 nuke rush): the AFUS seat does AFUS work only, one
        // AFUS after another; converters are the converter seat's.
        if(seat==2) return AfusSeatWork(u,state,afus,afusName,floats,funded,flags);
        if((seat==3 && !metalFull) || (floats && !funded)) {
            if(headroom || floats) {
                TechBuild::LiftCapForRole(convName);
                @work=TechBuild::BuildByLayout(u,convName,Task::BuildType::CONVERT);
                if(work !is null) { floatStallSince=-1; return Note(seat,u,"builds a converter"+flags,work); }
                @work=TechBuild::AssistNearestOf(u,convName);
                if(work !is null) { floatStallSince=-1; return Note(seat,u,"helps a converter frame"+flags,work); }
                if(floats && floatStallSince<0) floatStallSince=ai.frame;
            }
        }
        if(seat==2 || !headroom || metalFull) {
            TechBuild::LiftCapForRole(afusName);
            if(seat==2) {
                // Turrets at the reactor first while its local build power is short of the
                // income-scaled target: the AFUS goes up faster each time (the growth curve).
                @work=SupportCurrentReactor(u,state);
                if(work !is null) return Note(seat,u,"turret for the AFUS frame"+flags,work);
            }
            // A floating bank whose converters cannot be placed (their support turret pending,
            // no room) for EcoSeatFloatStallSeconds: the AFUS goes up anyway (headless 11-30
            // Glitters nuke rush: no AFUS from 11:20 to 14:47 while the converters waited).
            const bool stalled=seat==2 && floats && floatStallSince>=0
                && ai.frame-floatStallSince>=Global::RoleSettings::Tech::EcoSeatFloatStallSeconds*SECOND;
            // Owner 2026-12-02 (Scylla, TECH team 8): the seat opened at 8:52 with no fusion standing,
            // started an AFUS at 9:49 on an empty energy bank, and the chain's fusion (no free T2
            // constructor: two seats, the mex upgrader, the defence crew) came at 10:38, both at once.
            // While the chain's first fusion is owed the AFUS seat builds or helps that fusion and
            // starts no AFUS. One queued-count read and the existing bounded frame lookup.
            const bool fusionOwed=seat==2 && TechChain::FusionOwed();
            if(fusionOwed) {
                const string fusName=UnitHelpers::GetFusionNameForSide(side);
                @work=TechBuild::AssistNearestOf(u,fusName);
                if(work is null) {
                    CCircuitDef@ fus=ai.GetCircuitDef(fusName);
                    if(fus !is null && aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY),fus)==0) {
                        TechBuild::LiftCapForRole(fusName);
                        @work=TechBuild::BuildByLayout(u,fusName,Task::BuildType::ENERGY);
                    }
                }
                if(work !is null) return Note(seat,u,"builds/assists the first fusion (before any AFUS)"+flags,work);
            }
            if(seat==2 && !fusionOwed && (!floats || funded || stalled)) {
                @work=TechBuild::BuildByLayout(u,afusName,Task::BuildType::ENERGY,funded || stalled);
                if(work !is null && stalled) return Note(seat,u,"builds/assists an AFUS (converters stalled)"+flags,work);
                if(work !is null) return Note(seat,u,"builds/assists an AFUS"+flags,work);
            }
            @work=TechBuild::AssistAfus(u);
            if(work is null) @work=TechBuild::AssistNearestOf(u,afusName);
            if(work !is null) return Note(seat,u,"helps the AFUS frame"+flags,work);
        }
        // A reserved site waiting for its support turret: build that turret rather than wait.
        @work=Layout::EconomySupport(u);
        if(work !is null) return Note(seat,u,"support turret for a reserved site"+flags,work);
        // No AFUS or converter to start: help any energy project of ours already going up.
        if(Builder::EnergyBuildTask !is null && !Builder::EnergyBuildTask.IsDead())
            return Note(seat,u,"helps the energy project"+flags,
                Builder::EnqueueAssistEnergy(Task::Priority::HIGH,30*SECOND,Global::RoleSettings::Tech::EnergyFocusMaxAssists));
        string afusWhy=afus is null?"no def":TechHeavyRush::HoldsAfus()?"heavy rush holds the AFUS":(!TechBuild::CanStartAfus(afus)?"AFUS commitment":(!TechBuild::EnergyAllowed(afusName)?"energy not allowed":"no AFUS site"));
        return Note(seat,u,"waits ("+afusWhy+")"+flags,null);
    }
    IUnitTask@ Work(CCircuitUnit@ u, const EcoPlanner::State@ state, CCircuitUnit@ project) {
        const int seat=Claim(u);
        if(seat==0) return null;
        IUnitTask@ keep=TechBuild::KeepCurrent(u);
        if(keep !is null) return keep;
        IUnitTask@ work;
        if(seat==1) {
            // A reserved reactor/converter may be waiting for this exact
            // support turret. Satisfy that dependency before aggregate capacity
            // checks; otherwise a full old cluster strands the next one.
            @work=Layout::EconomySupport(u);
            if(work !is null) return work;
            @work=SupportCurrentReactor(u,state);
            if(work !is null) return work;
            const float target=PowerTarget(state,project);
            const float power=state.buildPowerNear+state.arrivingBuildPower;
            if(!aiEconomyMgr.isEnergyStalling && power<target && Layout::nano !is null
                && aiEconomyMgr.metal.current>=Layout::nano.costM) {
                // Reserve one funded bootstrap slot even while a dear frame
                // occupies the ordinary concurrency budget. Still one shared
                // nano order at a time; no speculative queue of new projects.
                @work=Layout::NanoTask(u,Task::Priority::HIGH,1);
            }
        } else if(Global::RoleSettings::Tech::GrowthSeatsAtFusion) {
            // The AFUS block's flak first when EcoFlak owes one (its minimum once an AFUS stands, or
            // enemy air near a cluster; 30 s cooldown, one order at a time): headless 12-01, candidate
            // bases fell to 5-7 bomber raids at 22-30 min while the seats held the T2 constructors.
            if(seat==3) {   // owner 2026-12-12: the AFUS seat builds no flak
                @work=EcoFlak::Work(u);
                if(work !is null) return Note(seat,u,"flak for the economy block",work);
            }
            @work=SeatWork(u,seat,state);
        } else {
            const string name=seat==2?UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side)
                :UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side);
            TechBuild::LiftCapForRole(name);
            CCircuitDef@ def=ai.GetCircuitDef(name);
            const bool funded=seat==2 && def !is null && TechEconomyMath::FundedGrowthReactor(
                aiEconomyMgr.metal.current,def.costM,TechBuild::MetalIncomeMin(),
                Global::RoleSettings::Tech::GrowthFundShare,Global::RoleSettings::Tech::GrowthFundSeconds,
                aiEconomyMgr.energy.current,aiEconomyMgr.energy.storage,aiEconomyMgr.energy.income,def.costE,
                Global::RoleSettings::Tech::GrowthDrainSeconds,aiEconomyMgr.isEnergyStalling);
            @work=TechBuild::BuildByLayout(u,name,seat==2?Task::BuildType::ENERGY:Task::BuildType::CONVERT,funded);
            if(work is null) @work=TechBuild::AssistNearestOf(u,name);
        }
        if(work !is null) {
            GenericHelpers::LogUtil("[TECH][Growth] worker="+u.id+" seat="+seat,2);
            return work;
        }
        return TechBuild::Wait(3*SECOND);
    }
}
