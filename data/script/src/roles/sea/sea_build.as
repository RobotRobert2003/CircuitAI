#include "sea_factories.as"
#include "../../systems/sea/sea_eco_layout.as"
#include "../../systems/sea/sea_lanes.as"
#include "../../systems/sea/sea_expansion.as"

namespace SeaBuild {
    int lastTick=-1;
    int openingLog=-100000;
    int overflowStorageLog=-100000;
    int overflowStorageAttempt=-100000;
    array<AIFloat3> openingMexClosed;
    array<AIFloat3> openingMexClaimed;
    bool openingMexLoaded=false;
    void RememberOpeningMex(IBuilderTask@ work) {
        if (work is null || work.GetBuildType()!=int(Task::BuildType::MEX)) return;
        const AIFloat3 pos=work.GetBuildPos();
        bool known=false;
        for (uint i=0;i<openingMexClosed.length();++i)
            if (openingMexClosed[i].SqDistance2D(pos)<=64.0f*64.0f) { known=true; break; }
        if (!known) {
            const uint index=openingMexClosed.length();
            openingMexClosed.insertLast(pos);
            aiTerrainMgr.SetLayoutInt("sea.opening.x."+index,int(pos.x));
            aiTerrainMgr.SetLayoutInt("sea.opening.z."+index,int(pos.z));
            aiTerrainMgr.SetLayoutInt("sea.opening.closed",int(openingMexClosed.length()));
        }
        for (uint i=0;i<openingMexClaimed.length();++i)
            if (openingMexClaimed[i].SqDistance2D(pos)<=64.0f*64.0f) return;
        const uint index=openingMexClaimed.length();
        openingMexClaimed.insertLast(pos);
        aiTerrainMgr.SetLayoutInt("sea.opening.claimedX."+index,int(pos.x));
        aiTerrainMgr.SetLayoutInt("sea.opening.claimedZ."+index,int(pos.z));
        aiTerrainMgr.SetLayoutInt("sea.opening.claimed",int(openingMexClaimed.length()));
    }
    int OpeningFinishedMexes(const string &in side, const AIFloat3 &in home, float radius) {
        int count=0;
        const string t1=side=="armada" ? "armmex" : side=="cortex" ? "cormex" : "legmex";
        const string t2=UnitHelpers::GetT2MexNameForSide(side);
        array<Id>@ ids=ai.GetOwnedUnitIds();
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (unit is null || unit.GetBuildProgress()<1) continue;
            const string name=unit.circuitDef.GetName();
            if (name!=t1 && name!=t2) continue;
            if (MapHelpers::SqDist(unit.GetPos(ai.frame),home)<=radius*radius) ++count;
        }
        return count;
    }
    // D-342 / INV-231: first frame this AI had a harbor, and whether the
    // economy-progress invariant already reported (once per game).
    int firstHarborFrame=-1; bool economyStallReported=false;
    dictionary supportRetry, siteRetry;
    class SiteProgress { string key; AIFloat3 pos; int since=0; }
    dictionary siteProgress;
    string SiteKey(IBuilderTask@ task) { const AIFloat3 p=task.GetBuildPos(); return ""+task.buildDef.id+":"+int(p.x/32)+":"+int(p.z/32); }
    bool RejectSite(CCircuitUnit@ u,IUnitTask@ task) {
        IBuilderTask@ work=cast<IBuilderTask>(task);
        if (work is null || work.buildDef is null || work.target !is null || work.IsEnemyReclaim() || work.IsExternalControlled()) return false;
        const int kind=work.GetBuildType();
        if (kind!=int(Task::BuildType::GEO) && kind!=int(Task::BuildType::GEOUP)) return false;
        int64 until=0; const string key=SiteKey(work);
        const bool blocked=siteRetry.get(key,until) && ai.frame<until;
        if (!blocked && aiTerrainMgr.CanReachAt(u,work.GetBuildPos(),u.circuitDef.GetBuildDistance())) return false;
        if (work.GetUnits().length()==0) aiBuilderMgr.AbortTask(task);
        return true;
    }
    void ObserveSiteProgress(CCircuitUnit@ u,IBuilderTask@ work) {
        const string unitKey=""+u.id;
        if (work is null || work.buildDef is null || work.target !is null || work.IsExternalControlled()
            || (work.GetBuildType()!=int(Task::BuildType::GEO) && work.GetBuildType()!=int(Task::BuildType::GEOUP))) { siteProgress.delete(unitKey); return; }
        const string key=SiteKey(work); const AIFloat3 p=u.GetPos(ai.frame);
        SiteProgress@ state;
        if (!siteProgress.get(unitKey,@state) || state is null || state.key!=key) {
            @state=SiteProgress(); state.key=key; state.pos=p; state.since=ai.frame; siteProgress.set(unitKey,@state); return;
        }
        if (MapHelpers::SqDist(p,state.pos)>64.0f*64.0f) { state.pos=p; state.since=ai.frame; return; }
        if (ai.frame-state.since<60*SECOND) return;
        siteRetry.set(key,int64(ai.frame+90*SECOND)); siteProgress.delete(unitKey);
        // Release this stalled worker only; frames/other workers retain their
        // native claims. The next ask may choose economy instead of the site.
        aiBuilderMgr.AssignTask(u,Wait());
        GenericHelpers::LogUtil("[SEA][Economy] blocked geo released worker="+u.id,1);
    }
    int placementLog=-100000;
    // D-342: true when the last Place call passed every economic gate and only
    // the water layout had no site. Funding/need refusals are not site
    // failures and never fall back.
    bool placeNoSite=false;
    // D-342: first frame each economy building found no layout site, keyed by
    // name; cleared when the layout places it again. Bounded by the handful
    // of SEA economy definitions.
    dictionary layoutDeferredSince;
    int fallbackLog=-100000;
    bool LayoutFallback(const string &in name, bool placed) {
        // D-344: only a placement resets the clock. A funding or need refusal
        // between asks (converters, often) is no evidence a site exists.
        if (placed) { layoutDeferredSince.delete(name); return false; }
        if (!placeNoSite) return false;
        int since=ai.frame;
        if (!layoutDeferredSince.get(name,since)) { layoutDeferredSince.set(name,ai.frame); since=ai.frame; }
        const int limit=Global::RoleSettings::Sea::LayoutFallbackSeconds;
        return limit>0 && ai.frame-since>=limit*SECOND;
    }
    int techQueueLog=-100000;
    IUnitTask@ Wait() { return aiBuilderMgr.Enqueue(TaskB::Wait(SECOND)); }
    IUnitTask@ OpeningMex(CCircuitUnit@ u) {
        if (SeaExpansion::Active()) return SeaExpansion::Make(u);
        if (u is null || u !is Builder::primaryT1SeaConstructor || !SeaConstructor::IsT1(u.circuitDef)) return null;
        if (u.task !is null && (u.task.IsEnemyReclaim() || u.task.GetType()==int(Task::Type::PLAYER))) return u.task;
        IBuilderTask@ current=cast<IBuilderTask>(u.task);
        if (current !is null && !current.IsDead() && current.GetBuildType()<int(Task::BuildType::REPAIR)) return current;
        // A ship's safe reachability query rejects routes across land/other
        // ponds and accepts reachable coastal mexes. Native owns spot claims,
        // allied occupancy and duplicate orders; do not duplicate its scan.
        const AIFloat3 home=Factory::primaryT1Shipyard is null ? Global::Map::StartPos : Factory::primaryT1Shipyard.GetPos(ai.frame);
        IUnitTask@ task=aiEconomyMgr.EnqueueMexWithin(u,home,Global::RoleSettings::Sea::NearbyMexRadius,0,true);
        if (task !is null) {
            IBuilderTask@ mex=cast<IBuilderTask>(task);
            if (mex is null || mex.GetBuildType()!=int(Task::BuildType::MEX))
                Invariants::Violation("INV-150",""+u.id,"SEA opening mex priority returned non-mex work");
            GenericHelpers::LogUtil("[SEA][Mex] first ship="+u.id+" takes nearby metal",1);
        }
        return task;
    }
    IUnitTask@ Seaplane(CCircuitUnit@ u) {
        if (u is null || !u.circuitDef.IsMobile()) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        if (!SeaFactories::NeedSeaplane(side)) return null;
        CCircuitDef@ d=ai.GetCircuitDef(UnitHelpers::GetSeaplanePlatformNameForSide(side));
        if (!u.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame) || !SeaEconomy::SeaplaneReady(d)
            || !SeaEconomy::Fund(d,u.circuitDef.GetBuildSpeed(),0,0,
                Global::RoleSettings::Sea::SeaplaneMetalReserve,Global::RoleSettings::Sea::SeaplaneEnergyReserve)) return null;
        IUnitTask@ task=SeaLayout::Enabled() ? SeaLayout::Factory(u,d.GetName())
            : Builder::EnqueueSeaplanePlatform(side,Factory::GetT2ShipyardPos(),SQUARE_SIZE*24,600*SECOND);
        if (task !is null) {
            // The compact census resets admissions; with layouts explicitly
            // disabled native owns the order and its commitment accounting.
            if (SeaLayout::Enabled()) SeaEconomy::Admit(d,false,true);
            GenericHelpers::LogUtil("[SEA][Factory] post-T2 seaplane admitted "+d.GetName()
                +" minM="+Economy::GetMinMetalIncomeLast10s()+" minE="+Economy::GetMinEnergyIncomeLast10s()
                +" bankM="+aiEconomyMgr.metal.current+" bankE="+aiEconomyMgr.energy.current,1);
        }
        return task;
    }
    int SupportFootprint(CCircuitDef@ nano, const AIFloat3 &in centre, int stopAt=0) {
        if (nano is null) return 0;
        int count=0;
        // Placement-only query over reserved slots, never per-unit micro.
        // Include valid consumed slots: completed turrets still own footprint.
        for (uint p=0;p<SeaLayout::patches.length();++p) {
            SeaLayout::Patch@ patch=SeaLayout::patches[p];
            if (patch.name!=nano.GetName()) continue;
            for (uint s=0;s<patch.slots.length();++s) {
                const int state=aiTerrainMgr.GetReservationState(patch.slots[s]);
                if (state>=0 && state<4 && MapHelpers::SqDist(aiTerrainMgr.GetReservationPos(patch.slots[s]),centre)
                    <=nano.GetBuildDistance()*nano.GetBuildDistance()) {
                    ++count;
                    if (stopAt>0 && count>=stopAt) return count;
                }
            }
        }
        return count;
    }
    Task::BuildType PlacementKind(CCircuitDef@ d, int kind) {
        if (d is null) return Task::BuildType(kind);
        const string name=d.GetName(), side=UnitHelpers::GetSideForUnitName(name);
        if (name==UnitHelpers::GetT1NavalNanoNameForSide(side)) return Task::BuildType::NANO;
        if (name==UnitHelpers::GetTidalNameForSide(side) || name==UnitHelpers::GetNavalFusionNameForSide(side)) return Task::BuildType::ENERGY;
        if (SeaEcoLayout::Managed(d)) return Task::BuildType::CONVERT;
        return Task::BuildType(kind);
    }
    bool ControlledEconomy(CCircuitDef@ d) {
        if (d is null) return false;
        const string name=d.GetName(), side=UnitHelpers::GetSideForUnitName(name);
        return SeaEcoLayout::Managed(d) || name==UnitHelpers::GetTidalNameForSide(side)
            || name==UnitHelpers::GetT1NavalNanoNameForSide(side);
    }
    void Leave() {
        @techOrder=null;
        for (uint i=0;i<SeaEconomy::owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (u !is null && u.circuitDef.GetBuildSpeed()>0) u.SetBuildPriorityOverride(-1);
        }
        SeaFactories::urgentProducts.deleteAll();
        tidalReclaims.resize(0);
        SeaCoast::Leave();
        SeaExpansion::Reset();
        SeaInvasion::Leave();
        SeaRecovery::Leave();
        SeaCombat::Leave();
        siteRetry.deleteAll(); siteProgress.deleteAll();
        SeaEconomy::projects.resize(0); SeaFactories::draining.deleteAll();
        SeaEconomy::lastProducts.deleteAll(); SeaEconomy::capacityBanks.resize(0);
        SeaEconomy::capacityFrame=-1; SeaEconomy::capacityFull=0; SeaEconomy::capacityPressure=false;
        supportRetry.deleteAll();
        SeaTech::Release();
        SeaEcoLayout::Reset();
        SeaLayout::Leave();
    }
    bool ReserveSupport(CCircuitDef@ nano, const AIFloat3 &in centre, int facing, CCircuitDef@ factory=null, const string &in owner="") {
        if (nano is null || factory is null || owner=="") return false;
        const int minimum=UnitHelpers::IsT1Shipyard(factory.GetName())
            ? AiMax(0,Global::RoleSettings::Sea::T1CaretakerTarget) : 0;
        // A SEA AI may reach T2 without a live opening yard (the natural
        // 16-start Glacial game placed corasy/legadvshipyard as berth zero).
        // Reserve the converter/nano/fusion module before either yard class
        // claims its support envelope, or no rotated candidate remains.
        if (UnitHelpers::IsT1Shipyard(factory.GetName())
            || UnitHelpers::IsT2Shipyard(factory.GetName())) SeaEcoLayout::Preplan();
        for (uint i=0;i<SeaLayout::patches.length();++i) {
            SeaLayout::Patch@ p=SeaLayout::patches[i];
            if (p.owner!=owner || p.slots.length()==0) continue;
            if (minimum>0 && int(p.slots.length())>minimum) {
                SeaLayout::ReleaseSupport(owner); break;
            }
            if (!p.active && LayoutHelpers::ActivationState(p.slots)==1) {
                SeaLayout::ReleaseSupport(owner); break; // untouched blocked bank is replanned
            }
            if (!p.active && int(p.slots.length())<minimum) {
                SeaLayout::ReleaseSupport(owner); break;
            }
            return false;
        }
        int64 retry=0;
        if (supportRetry.get(owner,retry) && ai.frame<retry) return false;
        supportRetry.set(owner,int64(ai.frame+10*SECOND));
        const int ceiling=minimum>0 ? minimum
            : UnitHelpers::IsT2Shipyard(factory.GetName())
                ? AiMin(Global::RoleSettings::Sea::MaxSupportPerBerth,
                    AiMin(Global::RoleSettings::Sea::ReservedSupportPerFactory,
                        Global::RoleSettings::Sea::T2MaxSupportPerBerth))
                : AiMin(Global::RoleSettings::Sea::MaxSupportPerBerth,
                    Global::RoleSettings::Sea::ReservedSupportPerFactory);
        const int count=AiMax(0,AiMin(128,ceiling));
        const string key="sea.support."+owner;
        const int n=aiTerrainMgr.PlanNavalSupport(key,nano,factory,centre,facing,count,4,Global::RoleSettings::Sea::ExitMargin);
        if (n>0) {
            SeaLayout::Patch plan; plan.name=nano.GetName(); plan.owner=owner; plan.centre=centre; plan.facing=facing;
            for (int s=0;s<n;++s) plan.slots.insertLast(aiTerrainMgr.GetLayoutInt(key+".slot."+s,-1));
            SeaLayout::patches.insertLast(plan); SeaLayout::SavePatch(SeaLayout::patches.length()-1);
            GenericHelpers::LogUtil("[SEA][Capacity] reserved owner="+owner+" slots="+n+" at="+int(centre.x)+","+int(centre.z),1);
        }
        // The caller stops this scan after one transaction. Tick has separate
        // planned-berth and existing-factory scans: at most two attempts/tick.
        return true;
    }
    void Tick() {
        if (!SeaLayout::Enabled() || ai.frame-lastTick<SECOND) return;
        lastTick=ai.frame; SeaEconomy::Tick();
        SeaLanes::Tick(); // D-345: widget visualisation only; no unit reads the lanes
        CCircuitDef@ techYard=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(Global::AISettings::Side));
        if (techYard !is null && techYard.count>0) {
            if (techYard.count>aiBuilderMgr.GetUnfinishedCount(techYard)
                && SeaEconomy::Number(SeaEconomy::Constructor(Global::AISettings::Side,true),true)>0) SeaTech::Release();
            else {
                const AIFloat3 harbor=SeaEcoLayout::Harbor();
                if (harbor.x>=0) SeaTech::Permit(aiBattle.WaterBody(harbor,false),2);
            }
        }
        SeaLayout::RefreshGeometry();
        if (SeaLayout::Active()) { SeaCombat::Tick(); SeaFactories::Tick(); }
        const string side=Global::AISettings::Side;
        // INV-231: a SEA AI with a harbor and a construction ship gets some
        // naval energy within the layout fallback plus a generous grace. O(1).
        if (!economyStallReported && SeaEcoLayout::Harbor().x>=0) {
            if (firstHarborFrame<0) firstHarborFrame=ai.frame;
            const int limit=Global::RoleSettings::Sea::LayoutFallbackSeconds;
            // Only while energy is actually short: cheat/supplied economies and
            // a full bank legitimately need no naval energy yet.
            // D-351: only inside a window after the harbor (the fallback limit
            // plus 5 to 15 minutes). A late dip in a healthy land-energy economy
            // is not a stalled naval economy (Glacial team 4, 1,000 E/s, minute 34).
            if (limit>0 && ai.frame-firstHarborFrame>(limit+300)*SECOND && ai.frame-firstHarborFrame<(limit+900)*SECOND
                && aiEconomyMgr.energy.current<aiEconomyMgr.energy.storage*.5f
                && SeaEconomy::Number(SeaEconomy::Constructor(side,false),true)>0) {
                CCircuitDef@ tidal=ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(side));
                CCircuitDef@ converter=ai.GetCircuitDef(UnitHelpers::GetNavalEnergyConverterNameForSide(side));
                if ((tidal is null || tidal.count==0) && (converter is null || converter.count==0)) {
                    economyStallReported=true;
                    Invariants::Violation("INV-231",side,"SEA harbor and construction ship but no tidal or naval converter after the layout fallback window");
                }
            }
        }
        for (uint p=0;p<SeaLayout::patches.length();++p) {
            const string owner=SeaLayout::patches[p].owner;
            if (owner.findFirst("unit.")==0 && ai.GetTeamUnit(int(parseInt(owner.substr(5)))) is null) {
                SeaLayout::ReleaseSupport(owner); break; // one lost-owner cleanup per tick
            }
        }
        CCircuitDef@ platform=ai.GetCircuitDef(UnitHelpers::GetSeaplanePlatformNameForSide(side));
        const bool planAir=Global::RoleSettings::Sea::SeaplanesAfterT2
            && platform !is null && platform.IsAvailable(ai.frame)
            && SeaFactories::AirBranch(side);
        if (SeaLayout::Active() && SeaLayout::berths.length()==0 && !SeaLayout::hadFactory)
            SeaLayout::Add(UnitHelpers::GetT1ShipyardForSide(side),Global::Map::StartPos);
        Preplan(side,planAir);
        // Diagnostic (2026-12-15 Erebos: the T2 order died in 5 s and the
        // berth never came back): each berth's state once a minute. O(berths).
        if (ai.frame-berthStateLog>=60*SECOND) {
            berthStateLog=ai.frame;
            for (uint i=0; i<SeaLayout::berths.length(); ++i) {
                SeaLayout::Berth@ s=SeaLayout::berths[i];
                GenericHelpers::LogUtil("[SEA][BerthState] "+s.key+" "+s.name+" slot="+s.slot+" state="+aiTerrainMgr.GetReservationState(s.slot)
                    +" active="+s.active+" retired="+s.retired+" unit="+s.unit+" old="+s.oldUnit+" at="+int(s.centre.x)+","+int(s.centre.z),1);
            }
        }
        HoldEscapeRoutes();
        for (uint i=0; i<SeaLayout::berths.length(); ++i) {
            SeaLayout::Validate(SeaLayout::berths[i]);
            if (SeaLayout::berths[i].slot<0 && !SeaLayout::berths[i].active && !SeaLayout::berths[i].retired) { SeaLayout::Search(SeaLayout::berths[i]); break; }
        }
        // Reserve rear support before energy can consume the yard's build reach.
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(side));
        if (nano !is null) for (uint b=0; b<SeaLayout::berths.length(); ++b) {
            SeaLayout::Berth@ berth=SeaLayout::berths[b]; if (berth.slot<0 || berth.retired) continue;
            if (ReserveSupport(nano,berth.centre,berth.facing,ai.GetCircuitDef(berth.name),berth.key)) break;
        }
        // Amphibious complexes and other naval production use the same support
        // banks without entering shipyard tech/replacement bookkeeping.
        for (uint i=0; i<SeaEconomy::productionFactories.length(); ++i) {
            CCircuitUnit@ factory=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (factory is null) continue;
            // D-212 owns the coastal 6/12-pad footprint. Retrying the generic
            // 24-pad rectangle here every second duplicates that search and
            // often cannot fit the same coast. Income-based Support() below
            // remains available to add real build power above the initial pad.
            if (SeaInvasion::OwnsSupport(factory)) continue;
            bool planned=false;
            for (uint b=0;b<SeaLayout::berths.length();++b) if (SeaLayout::berths[b].unit==factory.id) { planned=true; break; }
            if (!planned && ReserveSupport(nano,factory.GetPos(ai.frame),aiTerrainMgr.GetBuildingFacing(factory),ai.GetCircuitDef(factory.circuitDef.id),"unit."+factory.id)) break;
        }
        const array<string> rejectedSites=siteRetry.getKeys();
        for (uint i=0;i<rejectedSites.length();++i) { int64 until=0; if (!siteRetry.get(rejectedSites[i],until) || ai.frame>=until) siteRetry.delete(rejectedSites[i]); }
        const array<string> siteWorkers=siteProgress.getKeys();
        for (uint i=0;i<siteWorkers.length();++i) if (ai.GetTeamUnit(int(parseInt(siteWorkers[i]))) is null) siteProgress.delete(siteWorkers[i]);
        SeaEcoLayout::Tick();
        PlanCapacityExpansion(side);
        bool capacityGuardConsidered=false;
        // Preserve claimed pins while their builders approach the reserved site.
        for (uint i=0; i<SeaEconomy::owned.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaEconomy::owned[i]); if (u is null) continue;
            ResourcePriority(u);
            IBuilderTask@ t=cast<IBuilderTask>(u.task);
            ObserveSiteProgress(u,t);
            if (u.task !is t) continue;
            // Native dormant chain links are deleted without a removed hook.
            // Inspect live unit ownership instead of retaining those pointers.
            if (t !is null && t.buildDef !is null && t.target is null && !SeaEconomy::OwnsTask(t)) {
                if (ControlledEconomy(t.buildDef) || UnitHelpers::IsSeaplanePlatform(t.buildDef.GetName()) || (SeaLayout::hadFactory && SeaEconomy::Yard(t.buildDef))) {
                    u.CmdStop(); aiBuilderMgr.AbortTask(t); continue;
                }
            }
            if (t is null || t.GetBuildType()!=int(Task::BuildType::GUARD) || UnitHelpers::IsCommander(u.circuitDef)) continue;
            CCircuitUnit@ target=ai.GetTeamUnit(t.GetGuardTargetId());
            IBuilderTask@ targetWork=target is null ? null : cast<IBuilderTask>(target.task);
            const bool productive=target !is null && !Lifecycle::IsRetiring(target)
                && (target.GetBuildProgress()<1 || SeaEconomy::Busy(target.id)
                    || (targetWork !is null && !targetWork.IsDead() && targetWork.target !is null
                        && targetWork.target.GetBuildProgress()<1));
            // A productive factory guard need not go idle to invest a full
            // bank. Consider one eligible T1 assistant during the EXISTING
            // census, and transfer only after real funded work was enqueued.
            // Frames, commander, expansion, recovery and external orders keep
            // ownership. No stop/reassign loop or additional owned-unit scan.
            if (!capacityGuardConsidered && SeaEconomy::capacityPressure && target !is null
                && target.GetBuildProgress()>=1 && SeaEconomy::SupportedFactory(target.circuitDef)
                && SeaConstructor::IsT1(u.circuitDef) && u.id!=SeaEconomy::mexWorker
                && !SeaExpansion::Worker(u) && !t.IsExternalControlled() && !t.IsEnemyReclaim()) {
                capacityGuardConsidered=true;
                IUnitTask@ capacityWork=Support(u);
                if (capacityWork is null) @capacityWork=CapacityFactory(u);
                if (capacityWork !is null) {
                    aiBuilderMgr.AssignTask(u,capacityWork);
                    GenericHelpers::LogUtil("[SEA][Capacity] factory assistant reassigned worker="+u.id,1);
                    continue;
                }
            }
            if (!productive) { aiBuilderMgr.AssignTask(u,Wait()); u.CmdStop(); }
        }
        LayoutHelpers::CheckAlliedPlacements();
    }
    void ResourcePriority(CCircuitUnit@ u) {
        if (u.circuitDef.GetBuildSpeed()<=0 || SeaEconomy::SupportedFactory(u.circuitDef)) return;
        IUnitTask@ task=u.task;
        int overridePriority=-1;
        if (task !is null && !task.IsExternalControlled() && !task.IsEnemyReclaim()
            && task.GetType()!=int(Task::Type::PLAYER) && task.GetType()!=int(Task::Type::RETREAT)) {
            IBuilderTask@ work=cast<IBuilderTask>(task);
            if (work !is null) {
                const int kind=work.GetBuildType();
                if (kind==int(Task::BuildType::ENERGY) || kind==int(Task::BuildType::MEX)
                    || kind==int(Task::BuildType::MEXUP) || kind==int(Task::BuildType::NANO)
                    || kind==int(Task::BuildType::CONVERT)) overridePriority=1;
                if ((UnitHelpers::IsCommander(u.circuitDef) || !u.circuitDef.IsMobile())
                    && (kind==int(Task::BuildType::GUARD) || kind==int(Task::BuildType::REPAIR))) {
                    const int yard=kind==int(Task::BuildType::GUARD) ? work.GetGuardTargetId()
                        : work.target is null ? -1 : work.target.GetProducerId();
                    CCircuitDef@ product=SeaEconomy::Product(yard);
                    int urgent=-1;
                    const bool emergency=SeaFactories::urgentProducts.get(""+yard,urgent) && product !is null && int(product.id)==urgent;
                    overridePriority=SeaMath::AssistPriority(product is null,product !is null && product.GetBuildSpeed()>0,emergency);
                }
            }
        }
        // One pass over the existing census. Native suppresses identical
        // effective priorities even when an old task re-evaluates between ticks.
        u.SetBuildPriorityOverride(overridePriority);
    }
    SeaLayout::Berth@ Planned(const string &in name) {
        for (uint i=0;i<SeaLayout::berths.length();++i)
            if (!SeaLayout::berths[i].retired && SeaLayout::berths[i].name==name) return SeaLayout::berths[i];
        return null;
    }
    int berthStateLog=-100000;
    // Owner 2026-12-15 (8 Horses arenas: a native Harpoon, then our own tidals
    // and converters, walled the flagship in at 16:35-16:53; by the time the T2
    // yard was ordered planned slots had already closed the way out): from the
    // moment a T2 berth is planned, hold its escape route as zones and re-route
    // it each minute round what was built, keeping the old route when no new
    // one is found. Native placers avoid the zones; SEA's eco block search,
    // itself escape-checked, sees through them (OpenEscapeRoutes). O(T2
    // berths) per minute, one bounded flood each.
    int routeNext=0;
    bool BerthHoldsRoute(SeaLayout::Berth@ b) {
        return !b.retired && b.slot>=0 && UnitHelpers::IsT2Shipyard(b.name);
    }
    void HoldEscapeRoutes(bool force=false) {
        if (!Global::RoleSettings::Sea::FlagshipLane || (!force && ai.frame<routeNext)) return;
        if (!force) routeNext=ai.frame+60*SECOND;
        for (uint i=0; i<SeaLayout::berths.length(); ++i) {
            SeaLayout::Berth@ b=SeaLayout::berths[i];
            if (!BerthHoldsRoute(b)) continue;
            const int held=aiTerrainMgr.HoldNavalEscapeRoute(b.key,Global::RoleSettings::Sea::FlagshipLaneClearance,
                Global::RoleSettings::Sea::FlagshipEscapeRadius);
            if (!force) GenericHelpers::LogUtil("[SEA][EscapeRoute] "+b.key+" zones="+held+" active="+b.active,1);
        }
    }
    int OpenEscapeRoutes() {
        if (!Global::RoleSettings::Sea::FlagshipLane) return 0;
        int n=0;
        for (uint i=0; i<SeaLayout::berths.length(); ++i)
            if (BerthHoldsRoute(SeaLayout::berths[i])) n+=aiTerrainMgr.ReleaseNavalEscapeRoute(SeaLayout::berths[i].key);
        return n;
    }
    void Preplan(const string &in side,bool planAir) {
        if (!SeaLayout::hadFactory) return;
        SeaLayout::Berth@ t2=Planned(UnitHelpers::GetT2ShipyardForSide(side));
        if (t2 is null) {
            AIFloat3 home=SeaEcoLayout::Harbor(); if (home.x<0) home=Global::Map::StartPos;
            CCircuitUnit@ primary=Factory::primaryT1Shipyard;
            if (primary !is null && primary.GetBuildProgress()>=1) home=primary.GetPos(ai.frame);
            @t2=SeaLayout::Add(UnitHelpers::GetT2ShipyardForSide(side),home);
        }
        if (t2.slot<0) return;
        const string opposite=planAir ? SeaInvasion::Gantry(side)
            : UnitHelpers::GetSeaplanePlatformNameForSide(side);
        for (uint b=0;b<SeaLayout::berths.length();++b) {
            SeaLayout::Berth@ stale=SeaLayout::berths[b];
            if (stale.name!=opposite || stale.retired || stale.active) continue;
            const int state=aiTerrainMgr.GetReservationState(stale.slot);
            if (state>=1 && state<=3) continue;
            SeaLayout::ReleaseSupport(stale.key);
            if (stale.slot>=0) aiTerrainMgr.ReleasePersistentBuilding(stale.slot);
            if (stale.exitZone>0) aiTerrainMgr.ReleaseZone(stale.exitZone);
            stale.slot=-1; stale.exitZone=0; stale.retired=true; SeaLayout::Save(stale);
        }
        // Separate assist discs, preserving a ship-sized cross passage between
        // clusters. Terrain search may move them; native allied corridors veto
        // candidate footprints. Preplanning does not bypass purchase gates.
        if (planAir && Planned(UnitHelpers::GetSeaplanePlatformNameForSide(side)) is null)
            SeaLayout::Add(UnitHelpers::GetSeaplanePlatformNameForSide(side),LayoutHelpers::Offset(t2.centre,SeaLayout::facing,960,0));
        if (SeaFactories::GantryBranch(side) && SeaInvasion::gantrySlot<0
            && Planned(SeaInvasion::Gantry(side)) is null)
            SeaLayout::Add(SeaInvasion::Gantry(side),LayoutHelpers::Offset(t2.centre,SeaLayout::facing,-960,0));
    }
    bool FreeSupport(CCircuitUnit@ yard) {
        for (uint i=0;i<SeaLayout::patches.length();++i) {
            SeaLayout::Patch@ patch=SeaLayout::patches[i];
            CCircuitDef@ d=ai.GetCircuitDef(patch.name);
            if (d is null || d.GetBuildSpeed()<=0) continue;
            for (uint j=0;j<patch.slots.length();++j) {
                const int slot=patch.slots[j], state=aiTerrainMgr.GetReservationState(slot);
                if (state>=0 && state<=2 && (state!=0 || aiTerrainMgr.IsReservationBuildable(slot))
                    && MapHelpers::SqDist(aiTerrainMgr.GetReservationPos(slot),yard.GetPos(ai.frame))<=d.GetBuildDistance()*d.GetBuildDistance()) return true;
            }
        }
        return false;
    }
    void PlanCapacityExpansion(const string &in side) {
        if (!SeaEconomy::capacityPressure || int(SeaEconomy::productionFactories.length())>=Global::RoleSettings::Sea::MaxProductionYards) return;
        CCircuitUnit@ last=null;
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (yard is null || !SeaEconomy::Yard(yard.circuitDef)) continue;
            if (FreeSupport(yard)) return;
            if (last is null || SeaLayout::Along(yard.GetPos(ai.frame))>SeaLayout::Along(last.GetPos(ai.frame))) @last=yard;
        }
        if (last is null) return;
        const string name=UnitHelpers::GetT2ShipyardForSide(side);
        for (uint i=0;i<SeaLayout::berths.length();++i)
            if (SeaLayout::berths[i].name==name && !SeaLayout::berths[i].retired && !SeaLayout::berths[i].active) return;
        SeaLayout::Add(name,LayoutHelpers::Offset(last.GetPos(ai.frame),SeaLayout::facing,960,Global::RoleSettings::Sea::ForwardStep));
        GenericHelpers::LogUtil("[SEA][Capacity] all support occupied; preplan next forward yard",1);
    }
    IUnitTask@ CapacityFactory(CCircuitUnit@ u) {
        if (!Global::RoleSettings::Sea::OverflowFactories || !SeaEconomy::capacityPressure
            || !u.circuitDef.IsMobile() || u.id==SeaEconomy::mexWorker
            || int(SeaEconomy::productionFactories.length())>=Global::RoleSettings::Sea::MaxProductionYards) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        // Pending capacity is already spending the bank; do not create one
        // factory per idle worker. Count live work, not just completed yards.
        for (uint project=0;project<SeaEconomy::projects.length();++project) {
            IBuilderTask@ work=cast<IBuilderTask>(SeaEconomy::projects[project]);
            if (work !is null && !work.IsDead() && (work.GetBuildType()==int(Task::BuildType::FACTORY)
                || work.GetBuildType()==int(Task::BuildType::NANO))) return null;
        }
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(side));
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            // An unreachable/blocked reserved pad is not available capacity.
            // Prefer turrets if this worker can actually add them; a T2 worker
            // without that build option can still unlock another funded yard.
            if (yard !is null && nano !is null && u.circuitDef.CanBuild(nano)
                && SeaEconomy::LocalPower(yard)<yard.circuitDef.GetBuildSpeed()+float(Global::RoleSettings::Sea::MaxSupportPerBerth)*nano.GetBuildSpeed()
                && AvailableSupportSlot(u,nano,yard)>=0) return null;
        }
        // Five finite alternatives, on free-builder decisions only. The
        // gantry is admitted only with its entire cost PLUS the configured
        // bank reserve. Failed placements continue to another usable type.
        const array<string> candidates={SeaInvasion::Gantry(side),UnitHelpers::GetSeaplanePlatformNameForSide(side),
            UnitHelpers::GetT2ShipyardForSide(side),SeaInvasion::Lab(side),UnitHelpers::GetT1ShipyardForSide(side)};
        for (uint index=0;index<candidates.length();++index) {
            CCircuitDef@ definition=ai.GetCircuitDef(candidates[index]);
            if (definition is null || !u.circuitDef.CanBuild(definition) || !definition.IsAvailable(ai.frame)
                || !SeaFactories::FactoryAllowed(definition,true)) continue;
            const float reserve=index==0 ? Global::RoleSettings::Sea::OverflowGantryMetalReserve : 0.0f;
            if (aiEconomyMgr.metal.current<definition.costM+reserve
                || !SeaEconomy::Fund(definition,u.circuitDef.GetBuildSpeed(),0,0,reserve,0,0,0,0,
                    Global::RoleSettings::Sea::CapacityUsesConversionEnergy)) continue;
            IUnitTask@ task=SeaLayout::Factory(u,definition.GetName(),-1,AIFloat3(-1,0,-1),true);
            if (task is null) continue;
            SeaEconomy::Admit(definition,false,true);
            GenericHelpers::LogUtil("[SEA][Capacity] overflow factory="+definition.GetName()+" builder="+u.id,1);
            return task;
        }
        return null;
    }
    IUnitTask@ Place(CCircuitUnit@ u, const string &in name, Task::BuildType kind, int size=6) {
        placeNoSite=false;
        CCircuitDef@ d=ai.GetCircuitDef(name);
        if (d is null) return null;
        const string side=UnitHelpers::GetSideForUnitName(d.GetName());
        const bool retiredTidal=Global::RoleSettings::Sea::ReclaimTidalsForT2
            && d.GetName()==UnitHelpers::GetTidalNameForSide(side);
        const bool tidal=d.GetName()==UnitHelpers::GetTidalNameForSide(side);
        // Owner 2026-12-16 (Rock Jungle): metal starved with energy floating, every idle T1 ship may
        // convert, so the starved cap replaces the normal one (headless fix1: cap 1 held the rest idle).
        const bool starvedConvert=kind==Task::BuildType::CONVERT && SeaEconomy::MetalStarvedEnergyFloat();
        const int parallelLimit=tidal
            ? AiMax(1,Global::RoleSettings::Sea::TidalParallelProjects)
            : kind==Task::BuildType::CONVERT
                ? (starvedConvert ? SeaEconomy::StarvedConverterCap() : AiMax(1,Global::RoleSettings::Sea::ConverterParallelProjects))
                : 2;
        if (SeaEconomy::InFlight(d)>=parallelLimit) return null;
        if (retiredTidal) {
            if (aiTerrainMgr.GetLayoutInt("sea.tidal.retired",0)!=0) return null;
            CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
            if (fusion !is null && fusion.count-aiBuilderMgr.GetUnfinishedCount(fusion)>0) return null;
        }
        // All new converter paths, including a native/legacy fallback, use
        // the same live budget. Existing frames/owned tasks return before
        // Place and are never cancelled merely because spending changed.
        if (kind==Task::BuildType::CONVERT) {
            if (!SeaEconomy::NeedsConverter(d)) return null;
            // Starved+floating: the converter is paid in energy, which is floating; the metal budget is the
            // shortage it fixes (headless fix1 refused "unfunded" at metal 0 with energy 1560/1600).
            if (!starvedConvert && !SeaEconomy::Fund(d,u.circuitDef.GetBuildSpeed())) { SeaEconomy::ConversionRefused("unfunded"); return null; }
        }
        if (SeaEcoLayout::Managed(d)) {
            IUnitTask@ packed=SeaEcoLayout::Place(u,d,kind);
            placeNoSite=packed is null;
            IBuilderTask@ order=cast<IBuilderTask>(packed);
            if (order !is null && order.buildDef is d) SeaEconomy::Admit(d,false,true);
            return packed;
        }
        AIFloat3 anchor=LayoutHelpers::Offset(Global::Map::StartPos,SeaLayout::facing,0,-Global::RoleSettings::Sea::RearEconomyDistance);
        const AIFloat3 harbor=SeaEcoLayout::Harbor();
        if (harbor.x>=0) anchor=LayoutHelpers::Offset(harbor,SeaEcoLayout::direction,0,-Global::RoleSettings::Sea::RearEconomyDistance);
        IUnitTask@ t=SeaLayout::Place(u,d,kind,anchor,size);
        placeNoSite=t is null;
        if (t !is null) SeaEconomy::Admit(d,false,true);
        return t;
    }
    IUnitTask@ Upgrade(CCircuitUnit@ u) {
        if (!SeaConstructor::IsT2(u.circuitDef)) return null;
        if (aiEconomyMgr.IsMetalMap()) return aiEconomyMgr.EnqueueFieldUpgrade(u,Global::Map::StartPos,2000.0f);
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ d=ai.GetCircuitDef(side=="armada" ? "armuwmme" : side=="cortex" ? "coruwmme" : "leganavalmex");
        if (d is null || !d.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(d)) return null;
        AIFloat3 p(-1,0,-1); float distance=2400.0f*2400.0f;
        for (uint i=0; i<SeaEconomy::owned.length(); ++i) {
            CCircuitUnit@ mex=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (mex is null || mex.GetBuildProgress()<1 || mex.circuitDef.GetExtractsMetal()<=0
                || mex.circuitDef.GetExtractsMetal()>=d.GetExtractsMetal()) continue;
            const AIFloat3 at=mex.GetPos(ai.frame);
            const float sq=MapHelpers::SqDist(at,u.GetPos(ai.frame));
            if (sq>=distance || Economy::MexTracker::AnyUpgradeInProgressNear(at,96.0f)
                || !aiTerrainMgr.CanUpgradeTerrain(d,at) || !aiTerrainMgr.CanReachAt(u,at,u.circuitDef.GetBuildDistance())) continue;
            distance=sq; p=at;
        }
        if (p.x<0) return null;
        return aiBuilderMgr.Enqueue(TaskB::Spot(Task::BuildType::MEXUP,Task::Priority::HIGH,d,p,-1));
    }
    IUnitTask@ AdvancedSonar(CCircuitUnit@ u) {
        if (u is null || !SeaConstructor::IsT2(u.circuitDef)) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ d=ai.GetCircuitDef(UnitHelpers::GetAdvancedNavalSonarNameForSide(side));
        if (d is null || !d.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(d) || d.count>0)
            return null;
        IUnitTask@ queued=aiBuilderMgr.FindQueuedTask(u,int(Task::BuildType::SONAR));
        IBuilderTask@ work=cast<IBuilderTask>(queued);
        if (work !is null && work.buildDef is d) return queued;
        if (aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::SONAR),d)>0) return null;
        int slot=-1;
        const AIFloat3 origin=u.GetPos(ai.frame);
        for (int ring=0;ring<=16 && slot<0;++ring) {
            if (ring==0) {
                if (aiTerrainMgr.CanReserveBuilding(d,origin,0)
                    && aiTerrainMgr.CanReachAt(u,origin,u.circuitDef.GetBuildDistance()))
                    slot=aiTerrainMgr.ReserveBuilding(d,origin,0);
                continue;
            }
            const float radius=float(ring)*128.0f;
            for (int spoke=0;spoke<16;++spoke) {
                const float angle=float(spoke)*6.2831853f/16.0f;
                const AIFloat3 point=origin+AIFloat3(cos(angle)*radius,0,sin(angle)*radius);
                if (!aiTerrainMgr.CanReserveBuilding(d,point,0)
                    || !aiTerrainMgr.CanReachAt(u,point,u.circuitDef.GetBuildDistance())) continue;
                slot=aiTerrainMgr.ReserveBuilding(d,point,0);
                if (slot>=0) break;
            }
        }
        if (slot<0) return null;
        IUnitTask@ task=SeaLayout::Pinned(d,slot,Task::BuildType::SONAR,Task::Priority::NOW);
        if (task is null) { aiTerrainMgr.ReleaseReservation(slot); return null; }
        if (task !is null) {
            SeaEconomy::Admit(d,false,true);
            GenericHelpers::LogUtil("[SEA][Sonar] advanced="
                +d.GetName()+" builder="+u.id+" at="
                +int(aiTerrainMgr.GetReservationPos(slot).x)+","
                +int(aiTerrainMgr.GetReservationPos(slot).z),1);
        }
        return task;
    }
    IUnitTask@ Support(CCircuitUnit@ u) {
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(side));
        if (nano is null || !u.circuitDef.CanBuild(nano) || !nano.IsAvailable(ai.frame)) return null;
        // A travelling/unfinished pad counts against the shared bound, but
        // must not serialize every independent harbor behind one slow ship.
        // O(projects + factories * pending pads); pending pads are bounded by
        // SupportParallelProjects. Native pins and Fund close same-frame races.
        array<AIFloat3> pendingSupport;
        for (uint i=0;i<SeaEconomy::projects.length();++i) {
            IBuilderTask@ t=cast<IBuilderTask>(SeaEconomy::projects[i]);
            if (t !is null && !t.IsDead() && t.GetBuildType()==int(Task::BuildType::NANO)) pendingSupport.insertLast(t.GetBuildPos());
        }
        if (!SeaMath::SupportProjectAvailable(int(pendingSupport.length()),Global::RoleSettings::Sea::SupportParallelProjects,false)) return null;
        CCircuitUnit@ selected=null;
        float bestFill=1.0f, selectedLocal=0, selectedTarget=0;
        bool selectedT1=false, selectedHome=false;
        for (uint i=0; i<SeaEconomy::productionFactories.length(); ++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (yard is null || yard.GetBuildProgress()<1 || SeaFactories::Hold(yard)) continue;
            bool pendingAtYard=false;
            for (uint project=0;project<pendingSupport.length();++project)
                if (MapHelpers::SqDist(pendingSupport[project],yard.GetPos(ai.frame))<=nano.GetBuildDistance()*nano.GetBuildDistance()) { pendingAtYard=true; break; }
            if (pendingAtYard) continue;
            int64 retry=0;
            if (supportRetry.get(""+yard.id,retry) && ai.frame<retry) continue;
            CCircuitDef@ product=SeaEconomy::Product(yard.id);
            if (product is null || product.GetBuildTime()<=0) continue;
            const float local=SeaEconomy::LocalPower(yard);
            const bool t1=UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName());
            if (t1 && CompletedSupport(yard)>=Global::RoleSettings::Sea::T1CaretakerTarget) continue;
            float target=SeaEconomy::SupportTarget(yard,product);
            if (SeaEconomy::capacityPressure) target=AiMax(target,local+nano.GetBuildSpeed());
            if (t1 && CompletedSupport(yard)<Global::RoleSettings::Sea::T1CaretakerTarget)
                target=AiMax(target,local+nano.GetBuildSpeed());
            const int completedSupport=CompletedSupport(yard);
            if (UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName())
                && completedSupport<Global::RoleSettings::Sea::T1YardMinimumSupport) {
                target=AiMax(target,local+float(Global::RoleSettings::Sea::T1YardMinimumSupport
                    -completedSupport)*nano.GetBuildSpeed());
            }
            if (UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName()) && completedSupport<Global::RoleSettings::Sea::CommanderHandoffTurrets)
                target=AiMax(target,local+nano.GetBuildSpeed()); // mobile assist cannot substitute for four turrets
            if (!SeaMath::SupportNeeded(target,local,yard.circuitDef.GetBuildSpeed(),nano.GetBuildSpeed(),
                Global::RoleSettings::Sea::MaxSupportPerBerth)) continue;
            const float fill=local/target;
            const bool home=t1 && Factory::primaryT1Shipyard is yard;
            if ((t1 && !selectedT1) || (t1==selectedT1 && ((home && !selectedHome)
                || (home==selectedHome && fill<bestFill)))) {
                @selected=yard; bestFill=fill; selectedLocal=local; selectedTarget=target;
                selectedT1=t1; selectedHome=home;
            }
        }
        if (selected !is null) {
            CCircuitDef@ product=SeaEconomy::Product(selected.id);
            // Sustained gifted-bank pressure can fund one complete turret
            // even at a nominal deficit. Shorten only metal's observation
            // horizon; reserve the full unpaid cost and keep the normal energy
            // horizon. No predicted future donation enters either balance.
            const float horizon=SeaEconomy::capacityPressure && aiEconomyMgr.metal.income<TeamEconomy::OwnMetal(TeamEconomy::USAGE)
                ? float(Global::RoleSettings::Sea::CapacityObservationSeconds) : Global::RoleSettings::Sea::WorkforceHorizon;
            if (!SeaEconomy::Fund(nano,u.circuitDef.GetBuildSpeed(),nano.GetBuildSpeed()*product.costM/product.GetBuildTime(),
                nano.GetBuildSpeed()*product.costE/product.GetBuildTime(),0,0,horizon,0,0,
                Global::RoleSettings::Sea::CapacityUsesConversionEnergy)) return null;
            // Serve only preplanned pads. The generic six-pad fallback could
            // strand turrets or keep searching an already saturated harbor.
            IUnitTask@ t=SupportSlot(u,nano,selected);
            if (t !is null) {
                SeaEconomy::Admit(nano,true,true);
                IBuilderTask@ build=cast<IBuilderTask>(t);
                if (build is null || MapHelpers::SqDist(build.GetBuildPos(),selected.GetPos(ai.frame))>nano.GetBuildDistance()*nano.GetBuildDistance())
                    Invariants::Violation("INV-135",""+selected.id,"SEA support order cannot reach its production factory");
                GenericHelpers::LogUtil("[SEA][Support] factory="+selected.id+" name="+selected.circuitDef.GetName()
                    +" product="+product.GetName()+" local="+selectedLocal+" target="+selectedTarget,1);
                return t;
            }
            supportRetry.set(""+selected.id,int64(ai.frame+5*SECOND)); // blocked placement must not starve other factories
        }
        return null;
    }
    int CompletedSupport(CCircuitUnit@ yard) {
        int count=0;
        for (uint i=0;i<SeaEconomy::owned.length();++i) {
            CCircuitUnit@ nano=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (nano is null || nano.GetBuildProgress()<1 || nano.circuitDef.IsMobile()
                || SeaEconomy::SupportedFactory(nano.circuitDef) || nano.circuitDef.GetBuildSpeed()<=0
                || Lifecycle::IsRetiring(nano)) continue;
            const float reach=nano.circuitDef.GetBuildDistance();
            if (MapHelpers::SqDist(nano.GetPos(ai.frame),yard.GetPos(ai.frame))<=reach*reach) ++count;
        }
        return count;
    }
    int AvailableSupportSlot(CCircuitUnit@ u,CCircuitDef@ nano,CCircuitUnit@ yard) {
        if (UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName())
            && CompletedSupport(yard)>=Global::RoleSettings::Sea::T1CaretakerTarget)
            return -1;
        for (uint p=0;p<SeaLayout::patches.length();++p) {
            SeaLayout::Patch@ patch=SeaLayout::patches[p]; if (patch.name!=nano.GetName()) continue;
            for (uint s=0;s<patch.slots.length();++s) {
                const int slot=patch.slots[s];
                if (aiTerrainMgr.GetReservationState(slot)!=0) continue;
                const AIFloat3 at=aiTerrainMgr.GetReservationPos(slot);
                if (MapHelpers::SqDist(at,yard.GetPos(ai.frame))>nano.GetBuildDistance()*nano.GetBuildDistance()
                    || !aiTerrainMgr.IsReservationBuildable(slot) || !aiTerrainMgr.CanReachAt(u,at,u.circuitDef.GetBuildDistance())) continue;
                return slot;
            }
        }
        return -1;
    }
    IUnitTask@ SupportSlot(CCircuitUnit@ u,CCircuitDef@ nano,CCircuitUnit@ yard) {
        const int slot=AvailableSupportSlot(u,nano,yard);
        if (slot<0) return null;
        IUnitTask@ task=SeaLayout::Pinned(nano,slot,Task::BuildType::NANO,Task::Priority::HIGH);
        if (task !is null) for (uint index=0;index<SeaLayout::patches.length();++index) {
            SeaLayout::Patch@ patch=SeaLayout::patches[index];
            if (patch.slots.find(slot)<0) continue;
            patch.active=true; SeaLayout::SavePatch(index); break;
        }
        return task;
    }
    IUnitTask@ IncomeEnergyStorage(CCircuitUnit@ u) {
        if (!Global::RoleSettings::Sea::CommanderEnergyStore
            || u is null || !UnitHelpers::IsCommander(u.circuitDef)
            || aiEconomyMgr.energy.income
                <Global::RoleSettings::Sea::CommanderEnergyIncome) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ yard=ai.GetCircuitDef(UnitHelpers::GetT1ShipyardForSide(side));
        if (yard is null || yard.count<=aiBuilderMgr.GetUnfinishedCount(yard)) return null;
        CCircuitDef@ store=ai.GetCircuitDef(UnitHelpers::GetNavalEnergyStorageNameForSide(side));
        if (store is null) return null;
        int existingStores=0;
        array<string> storeNames=UnitHelpers::GetAllEnergyStorages();
        for (uint storageIndex=0;storageIndex<storeNames.length();++storageIndex) {
            CCircuitDef@ existing=ai.GetCircuitDef(storeNames[storageIndex]);
            if (existing is null) continue;
            existingStores+=SeaEconomy::Have(existing)
                +aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::STORE),existing);
        }
        if (existingStores>=1) return null;
        if (ai.frame-overflowStorageAttempt<10*SECOND) return null;
        CCircuitUnit@ t1Yard=null;
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ candidate=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (candidate !is null && candidate.circuitDef is yard
                && candidate.GetBuildProgress()>=1
                && (t1Yard is null || MapHelpers::SqDist(candidate.GetPos(ai.frame),u.GetPos(ai.frame))
                    <MapHelpers::SqDist(t1Yard.GetPos(ai.frame),u.GetPos(ai.frame)))) @t1Yard=candidate;
        }
        const bool buildable=store.IsAvailable(ai.frame) && u.circuitDef.CanBuild(store);
        const bool funded=SeaEconomy::Fund(store,u.circuitDef.GetBuildSpeed());
        if (ai.frame-overflowStorageLog>=10*SECOND) {
            overflowStorageLog=ai.frame;
            GenericHelpers::LogUtil("[SEA][IncomeStorage] eligible income="
                +int(aiEconomyMgr.energy.income)+" E/s"
                +" store="+store.GetName()+" have="+existingStores
                +" buildable="+(buildable ? 1 : 0)+" funded="+(funded ? 1 : 0)
                +" yard="+(t1Yard is null ? -1 : t1Yard.id),1);
        }
        if (t1Yard is null || !buildable || !funded) return null;
        overflowStorageAttempt=ai.frame;
        IUnitTask@ storage=aiBuilderMgr.Enqueue(TaskB::Common(
            Task::BuildType::STORE,Task::Priority::NOW,store,
            t1Yard.GetPos(ai.frame),768.0f,true,120*SECOND));
        if (storage is null) {
            GenericHelpers::LogUtil("[SEA][IncomeStorage] placement failed store="+store.GetName(),1);
            return null;
        }
        SeaEconomy::Admit(store,false,false);
        GenericHelpers::LogUtil("[SEA][Opening] income energy storage near T1 yard income="
            +int(aiEconomyMgr.energy.income),1);
        return storage;
    }
    // Owner 2026-12-18: walk to the opening sea before the first tidal order.
    // Native never assigns a commander a cheap energy order more than its
    // build distance + 128 away (CBEnergyTask::CanAssignTo), so a far order
    // would sit unassigned. The Front WalkHome pattern: a held wait task plus
    // CmdMoveTo, re-issued every 8 s. After OpeningSeaWalkSeconds the target
    // is dropped and the opening builds where it stands (old behaviour).
    int openingWalkStart=-1, openingWalkMove=-100000;
    IUnitTask@ OpeningWalk(CCircuitUnit@ u) {
        if (!Global::RoleSettings::Sea::OpeningSeaTarget || SeaOpeningWater::gaveUp) return null;
        int body=-1;
        const AIFloat3 target=SeaOpeningWater::Target(Global::Map::StartPos,body);
        if (target.x<0) return null;
        const AIFloat3 pos=u.GetPos(ai.frame);
        const float build=u.circuitDef.GetBuildDistance();
        if (pos.distance2D(target)<=build+Global::RoleSettings::Sea::OpeningSeaArrive) return null;
        const int here=aiBattle.WaterBody(pos,false);
        if (aiBattle.Height(pos)<0 && (SeaOpeningWater::Allowed(here)
            || (here<0 && pos.distance2D(target)<=Global::RoleSettings::Sea::OpeningSeaLocalRadius))) return null;
        if (!aiTerrainMgr.CanReachAt(u,target,build)) return null;
        if (openingWalkStart<0) openingWalkStart=ai.frame;
        if (ai.frame-openingWalkStart>=Global::RoleSettings::Sea::OpeningSeaWalkSeconds*SECOND) {
            SeaOpeningWater::gaveUp=true;
            GenericHelpers::LogUtil("[SEA][OpeningWater] walk timed out builder="+u.id+" at="+int(pos.x)+","+int(pos.z)
                +" target="+int(target.x)+","+int(target.z)+"; build where it stands",1);
            return null;
        }
        IUnitTask@ cur=u.task;
        if (cur !is null && !cur.IsDead() && cur.GetType()==int(Task::Type::WAIT)) {
            if (ai.frame-openingWalkMove>=8*SECOND) { u.CmdMoveTo(target); openingWalkMove=ai.frame; }
            return cur;
        }
        IUnitTask@ wait=aiBuilderMgr.Enqueue(TaskB::Wait(20*SECOND));
        if (wait is null) return null;
        u.CmdMoveTo(target); openingWalkMove=ai.frame;
        GenericHelpers::LogUtil("[SEA][OpeningWater] walk builder="+u.id+" body="+body+" to="+int(target.x)+","+int(target.z)
            +" from="+int(pos.x)+","+int(pos.z)+" left="+int(pos.distance2D(target)),1);
        return wait;
    }
    IUnitTask@ CommanderOpening(CCircuitUnit@ u) {
        const int tidals=Global::RoleSettings::Sea::OpeningTidals;
        if (tidals<=0 || aiTerrainMgr.GetLayoutInt("sea.opening.phase",0)>=3) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ yard=ai.GetCircuitDef(UnitHelpers::GetT1ShipyardForSide(side));
        if (!openingMexLoaded) {
            openingMexLoaded=true;
            const int n=aiTerrainMgr.GetLayoutInt("sea.opening.closed",0);
            for (int i=0;i<n;++i) openingMexClosed.insertLast(AIFloat3(
                aiTerrainMgr.GetLayoutInt("sea.opening.x."+i,0),0,aiTerrainMgr.GetLayoutInt("sea.opening.z."+i,0)));
            const int claimed=aiTerrainMgr.GetLayoutInt("sea.opening.claimed",0);
            for (int i=0;i<claimed;++i) openingMexClaimed.insertLast(AIFloat3(
                aiTerrainMgr.GetLayoutInt("sea.opening.claimedX."+i,0),0,
                aiTerrainMgr.GetLayoutInt("sea.opening.claimedZ."+i,0)));
        }
        IBuilderTask@ current=cast<IBuilderTask>(u.task);
        if (aiTerrainMgr.GetLayoutInt("sea.opening.phase",0)<2) {
            IUnitTask@ premature=aiBuilderMgr.FindQueuedTask(u,int(Task::BuildType::FACTORY));
            IBuilderTask@ queued=cast<IBuilderTask>(premature);
            if (queued !is null && queued.buildDef is yard && queued.target is null) {
                array<CCircuitUnit@>@ workers=queued.GetUnits();
                for (uint i=0;i<workers.length();++i)
                    if (workers[i] !is null) workers[i].CmdStop();
                aiBuilderMgr.AbortTask(premature);
                GenericHelpers::LogUtil("[SEA][Opening] held premature shipyard until 3 tidals",1);
            }
            if (current !is null && !current.IsDead()
                && current.GetBuildType()==int(Task::BuildType::FACTORY)
                && current.buildDef is yard && current.target is null) {
                u.CmdStop();
                aiBuilderMgr.AbortTask(current);
                @current=null;
                GenericHelpers::LogUtil("[SEA][Opening] cancelled current shipyard until 3 tidals",1);
            }
        }
        if (current !is null && !current.IsDead()
            && current.GetBuildType()<int(Task::BuildType::REPAIR)) {
            RememberOpeningMex(current);
            return current;
        }
        if (aiTerrainMgr.GetLayoutInt("sea.opening.phase",0)==2 && yard !is null
            && (SeaLayout::hadFactory || yard.count>0)) {
            if (yard.count<=aiBuilderMgr.GetUnfinishedCount(yard)) return null;
            // Stay on the yard across gaps between hulls, even when the busy census is empty.
            if (!SeaFactories::LightAssaultComplete()) {
                CCircuitUnit@ primary=Factory::primaryT1Shipyard;
                if (primary is null || Lifecycle::IsRetiring(primary)) return null;
                return GuardHelpers::AssignWorkerGuard(u,primary,Task::Priority::HIGH,false,
                    Global::RoleSettings::Sea::CommanderFactoryAssistGuardTimeoutSeconds*SECOND);
            }
            const string name=side=="armada" ? "armfrad" : side=="cortex" ? "corfrad" : "legfrad";
            CCircuitDef@ radar=ai.GetCircuitDef(name);
            if (radar !is null && radar.count>aiBuilderMgr.GetUnfinishedCount(radar)) {
                aiTerrainMgr.SetLayoutInt("sea.opening.phase",3); return null;
            }
            int started=aiTerrainMgr.GetLayoutInt("sea.opening.radarStart",0);
            if (started==0) {
                started=ai.frame;
                aiTerrainMgr.SetLayoutInt("sea.opening.radarStart",started);
                GenericHelpers::LogUtil("[SEA][Opening] shipyard complete; floating radar next",1);
            }
            if (radar is null || !radar.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(radar)
                || ai.frame-started>=180*SECOND) {
                GenericHelpers::LogUtil("[SEA][Opening] floating radar unavailable or timed out; resume economy",1);
                aiTerrainMgr.SetLayoutInt("sea.opening.phase",3); return null;
            }
            IUnitTask@ offer=aiBuilderMgr.FindQueuedTask(u,int(Task::BuildType::RADAR));
            IBuilderTask@ queued=cast<IBuilderTask>(offer);
            if (queued !is null && queued.buildDef is radar) {
                GenericHelpers::LogUtil("[SEA][Opening] floating radar after shipyard builder="+u.id+" def="+name,1);
                return offer;
            }
            if (radar.count>0 || aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::RADAR),radar)>0) return Wait();
            IUnitTask@ radarTask=aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::RADAR,Task::Priority::NOW,
                radar,u.GetPos(ai.frame),256.0f,true,90*SECOND));
            if (radarTask !is null) {
                GenericHelpers::LogUtil("[SEA][Opening] floating radar after shipyard builder="+u.id+" def="+name,1);
                return radarTask;
            }
            return Wait();
        }
        if (SeaLayout::hadFactory || (yard !is null && yard.count>0)) {
            aiTerrainMgr.SetLayoutInt("sea.opening.phase",3); return null;
        }
        // Only idle commander offers query native spot ownership/reachability;
        // persist phase transitions so new expansion spots cannot restart it.
        if (aiTerrainMgr.GetLayoutInt("sea.opening.phase",0)==0) {
            const int openingMexMaximum=AiMax(0,Global::RoleSettings::Sea::OpeningMexes);
            const int finishedMexes=OpeningFinishedMexes(side,Global::Map::StartPos,
                Global::RoleSettings::Sea::OpeningMexRadius);
            if (openingMexMaximum>0 && (openingMexClaimed.length()>=uint(openingMexMaximum)
                    || finishedMexes>=openingMexMaximum)) {
                aiTerrainMgr.SetLayoutInt("sea.opening.phase",1);
                GenericHelpers::LogUtil("[SEA][Opening] nearby mex cap secured="+openingMexMaximum
                    +" max="+openingMexMaximum+"; tidals="+tidals,1);
                return Wait();
            }
            IUnitTask@ mex=aiEconomyMgr.IsMetalMap()
                ? aiEconomyMgr.EnqueueMexWithin(u,Global::Map::StartPos,
                    Global::RoleSettings::Sea::OpeningMexRadius,
                    openingMexMaximum>0 ? openingMexMaximum : 3,true)
                : aiEconomyMgr.EnqueueMexAvoiding(u,Global::Map::StartPos,
                    Global::RoleSettings::Sea::OpeningMexRadius,true,openingMexClosed);
            if (mex !is null) {
                IBuilderTask@ work=cast<IBuilderTask>(mex);
                if (work !is null && !aiEconomyMgr.IsMexTaskUsable(mex)) {
                    // The pinned DLL may re-offer a completed/occupied spot.
                    // Exclude it only for this opening, never from expansion.
                    const AIFloat3 pos=work.GetBuildPos();
                    const uint index=openingMexClosed.length();
                    openingMexClosed.insertLast(pos);
                    aiTerrainMgr.SetLayoutInt("sea.opening.x."+index,int(pos.x));
                    aiTerrainMgr.SetLayoutInt("sea.opening.z."+index,int(pos.z));
                    aiTerrainMgr.SetLayoutInt("sea.opening.closed",int(openingMexClosed.length()));
                    if (work.GetUnits().length()==0) aiBuilderMgr.AbortTask(mex);
                    GenericHelpers::LogUtil("[SEA][Opening] occupied mex skipped at="+int(pos.x)+","+int(pos.z),1);
                    return Wait();
                }
                if (work !is null) {
                    RememberOpeningMex(work);
                }
                if (ai.frame-openingLog>=30*SECOND) {
                    openingLog=ai.frame;
                    const AIFloat3 pos=work is null ? Global::Map::StartPos : work.GetBuildPos();
                    GenericHelpers::LogUtil("[SEA][Opening] mex builder="+u.id+" at="+int(pos.x)+","+int(pos.z),1);
                }
                return mex;
            }
            aiTerrainMgr.SetLayoutInt("sea.opening.phase",1);
            GenericHelpers::LogUtil("[SEA][Opening] nearby mexes secured; tidals="+tidals,1);
        }
        CCircuitDef@ tidal=ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(side));
        IUnitTask@ task=null;
        if (tidal !is null && tidal.count-aiBuilderMgr.GetUnfinishedCount(tidal)>=tidals) {
            aiTerrainMgr.SetLayoutInt("sea.opening.phase",2);
            IUnitTask@ offer=aiBuilderMgr.FindQueuedTask(u,int(Task::BuildType::FACTORY));
            IBuilderTask@ queued=cast<IBuilderTask>(offer);
            // Replan only an unstarted, unassigned native opening order.
            // Its old start-position anchor predates the mex walk.
            if (queued !is null && queued.buildDef is yard && queued.target is null && queued.GetUnits().length()==0)
                aiBuilderMgr.AbortTask(offer);
            @task=SeaLayout::Factory(u,UnitHelpers::GetT1ShipyardForSide(side));
            if (task !is null) GenericHelpers::LogUtil("[SEA][Opening] shipyard after "+tidals+" tidals builder="+u.id,1);
        } else if (tidal !is null && tidal.IsAvailable(ai.frame) && u.circuitDef.CanBuild(tidal)) {
            @task=aiBuilderMgr.FindQueuedTask(u,int(Task::BuildType::ENERGY));
            IBuilderTask@ queued=cast<IBuilderTask>(task);
            if (queued is null || queued.buildDef !is tidal) {
                IUnitTask@ walk=OpeningWalk(u);
                if (walk !is null) return walk;
                @task=aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::ENERGY,Task::Priority::NOW,tidal,
                    SeaLayout::OpeningAnchor(u,UnitHelpers::GetT1ShipyardForSide(side)),256.0f,true,180*SECOND));
            }
            if (task !is null) {
                SeaEconomy::Added(task);
                GenericHelpers::LogUtil("[SEA][Opening] tidal "+(tidal.count+SeaEconomy::Pending(tidal))+"/"+tidals+" builder="+u.id,1);
            }
        }
        if (task !is null) return task;
        if (ai.frame-openingLog>=30*SECOND) {
            openingLog=ai.frame;
            GenericHelpers::LogUtil("[SEA][Opening] deferred phase="+aiTerrainMgr.GetLayoutInt("sea.opening.phase",0)+" builder="+u.id,1);
        }
        return Wait();
    }
    IUnitTask@ Commander(CCircuitUnit@ u) {
        if (!SeaLayout::Enabled() || u is null || !UnitHelpers::IsCommander(u.circuitDef)) return null;
        if (u.task !is null && (u.task.IsEnemyReclaim() || u.task.GetType()==int(Task::Type::PLAYER)
            || u.task.GetType()==int(Task::Type::RETREAT))) return u.task;
        IUnitTask@ incomeStorage=IncomeEnergyStorage(u);
        if (incomeStorage !is null) return incomeStorage;
        IUnitTask@ opening=CommanderOpening(u);
        if (opening !is null) return opening;
        IBuilderTask@ current=cast<IBuilderTask>(u.task);
        if (current !is null && !current.IsDead() && current.GetBuildType()<int(Task::BuildType::REPAIR)) return current;
        SeaEconomy::Tick();
        CCircuitUnit@ yard=null; CCircuitUnit@ idleYard=null; float distance=1.0e20f, idleDistance=1.0e20f; bool handoff=false; int handoffYard=-1;
        for (uint i=0;i<SeaEconomy::owned.length();++i) {
            CCircuitUnit@ candidate=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (candidate is null || !SeaEconomy::Yard(candidate.circuitDef) || Lifecycle::IsRetiring(candidate)) continue;
            const bool t2=UnitHelpers::IsT2Shipyard(candidate.circuitDef.GetName());
            const int turrets=t2 && candidate.GetBuildProgress()>=1 ? CompletedSupport(candidate) : 0;
            handoff=handoff || SeaMath::CommanderHandoff(t2 && candidate.GetBuildProgress()>=1,turrets,Global::RoleSettings::Sea::CommanderHandoffTurrets);
            if (SeaMath::CommanderHandoff(t2 && candidate.GetBuildProgress()>=1,turrets,Global::RoleSettings::Sea::CommanderHandoffTurrets)) handoffYard=candidate.id;
            const float sq=MapHelpers::SqDist(candidate.GetPos(ai.frame),u.GetPos(ai.frame));
            if (sq<idleDistance) { @idleYard=candidate; idleDistance=sq; }
            if ((SeaEconomy::Busy(candidate.id) || candidate.GetBuildProgress()<1) && sq<distance) { @yard=candidate; distance=sq; }
        }
        if (handoff) {
            CCircuitUnit@ target=null; float best=-1;
            const bool energyLow=aiEconomyMgr.energy.current<aiEconomyMgr.energy.storage*.3f;
            for (uint i=0;i<SeaEconomy::projects.length();++i) {
                IBuilderTask@ project=cast<IBuilderTask>(SeaEconomy::projects[i]);
                if (project is null || project.IsDead() || project.target is null || project.target.GetBuildProgress()>=1) continue;
                const int kind=project.GetBuildType();
                const float priority=kind==int(Task::BuildType::ENERGY) ? (energyLow ? 100.0f : 70.0f)
                    : kind==int(Task::BuildType::MEXUP) || kind==int(Task::BuildType::MEX) ? 90.0f
                    : kind==int(Task::BuildType::NANO) ? 80.0f : kind==int(Task::BuildType::CONVERT) ? 40.0f : 0.0f;
                const float sq=MapHelpers::SqDist(project.target.GetPos(ai.frame),u.GetPos(ai.frame));
                if (priority<=0 || sq>Global::RoleSettings::Sea::CapitalAssistRadius*Global::RoleSettings::Sea::CapitalAssistRadius) continue;
                const float score=priority-sqrt(sq)/1000.0f;
                if (score>best && aiTerrainMgr.CanReachAt(u,project.target.GetPos(ai.frame),u.circuitDef.GetBuildDistance())) { best=score; @target=project.target; }
            }
            if (target !is null) {
                CCircuitUnit@ verified=ai.GetTeamUnit(handoffYard);
                if (verified is null || !SeaMath::CommanderHandoff(verified.GetBuildProgress()>=1,CompletedSupport(verified),Global::RoleSettings::Sea::CommanderHandoffTurrets)) {
                    Invariants::Violation("INV-162",""+u.id,"SEA commander economy handoff without completed T2 and four usable turrets"); return null;
                }
                if (current !is null && !current.IsDead() && current.target is target) return current;
                GenericHelpers::LogUtil("[SEA][Commander] handoff eco="+target.id+" requiredTurrets="+Global::RoleSettings::Sea::CommanderHandoffTurrets,1);
                return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH,target,10*SECOND));
            }
        }
        if (yard !is null) {
            if (current !is null && !current.IsDead() && current.GetGuardTargetId()==yard.id) return current;
            GenericHelpers::LogUtil("[SEA][Commander] assist yard="+yard.id+" handoff="+handoff,1);
            return GuardHelpers::AssignWorkerGuard(u,yard,Task::Priority::HIGH,false,Global::RoleSettings::Sea::CommanderFactoryAssistGuardTimeoutSeconds*SECOND);
        }
        if (!handoff && idleYard !is null && (SeaEconomy::mobilePower>0 || aiEconomyMgr.energy.current>aiEconomyMgr.energy.storage*.2f))
            return Wait(); // a product gap is not permission to walk away
        // No productive yard/workforce/energy: native emergency recovery can
        // restart production rather than keeping a permanently idle guard.
        return null;
    }
    IUnitTask@ Assist(CCircuitUnit@ u) {
        CCircuitUnit@ reclaim=aiBuilderMgr.FindReclaimTargetFor(u);
        if (reclaim !is null) return aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH,reclaim,30*SECOND));
        const float radius=u.circuitDef.IsMobile() ? 800.0f : u.circuitDef.GetBuildDistance();
        CCircuitUnit@ target=aiBuilderMgr.FindUnfinishedNear(u.GetPos(ai.frame),radius,null);
        if (target !is null && !Lifecycle::IsRetiring(target)
            && aiTerrainMgr.CanReachAt(u,target.GetPos(ai.frame),u.circuitDef.GetBuildDistance()))
            return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::NORMAL,target,30*SECOND));
        for (uint i=0; i<SeaEconomy::productionFactories.length(); ++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (yard is null || SeaFactories::Hold(yard) || !SeaEconomy::Busy(yard.id)) continue;
            const float reach=u.circuitDef.GetBuildDistance();
            if (MapHelpers::SqDist(yard.GetPos(ai.frame),u.GetPos(ai.frame))>reach*reach) continue;
            return GuardHelpers::AssignWorkerGuard(u,yard,Task::Priority::LOW,true,10*SECOND);
        }
        return null;
    }
    // owner 2026-12-12 (live Supreme Isthmus v1.7, team 11: three advanced con subs idle from minute 15
    // to 18 while the T2 economy template never fitted): an advanced naval constructor whose layout order
    // is deferred helps a build in water instead of waiting. Own SEA projects first (the builder's own
    // economy), then the nearest unfinished structure of ours in water, then a busy yard in reach.
    // Land targets are never chosen: subs must stay off land work (SubLandGuard).
    int waterAssistLog=-100000;
    bool InWater(const AIFloat3 &in p) { return aiBattle.Height(p)<0.0f; }
    IUnitTask@ WaterAssistLog(CCircuitUnit@ u, IUnitTask@ t, const string &in what) {
        if (t !is null && ai.frame-waterAssistLog>10*SECOND) {
            waterAssistLog=ai.frame;
            GenericHelpers::LogUtil("[SEA][WaterAssist] "+u.circuitDef.GetName()+" "+u.id+" "+what,1);
        }
        return t;
    }
    IUnitTask@ WaterAssist(CCircuitUnit@ u) {
        if (u is null || !u.circuitDef.IsMobile() || SeaConstructor::IsT1(u.circuitDef)
            || UnitHelpers::IsCommander(u.circuitDef)) return null;
        const AIFloat3 from=u.GetPos(ai.frame);
        const float reach=u.circuitDef.GetBuildDistance();
        const float radius=Global::RoleSettings::Sea::WaterAssistRadius;
        for (uint i=0;i<SeaEconomy::projects.length();++i) {
            IBuilderTask@ project=cast<IBuilderTask>(SeaEconomy::projects[i]);
            if (project is null || project.IsDead() || project.buildDef is null
                || project.IsExternalControlled() || project.IsEnemyReclaim()) continue;
            CCircuitUnit@ target=project.target;
            if (target !is null) {
                @target=ai.GetTeamUnit(target.id);
                if (target is null || target.GetBuildProgress()>=1 || Lifecycle::IsRetiring(target)) continue;
            }
            const AIFloat3 at=target is null ? project.GetBuildPos() : target.GetPos(ai.frame);
            if (!InWater(at) || MapHelpers::SqDist(at,from)>radius*radius
                || !aiTerrainMgr.CanReachAt(u,at,reach)) continue;
            if (target !is null)
                return WaterAssistLog(u,aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::NORMAL,target,15*SECOND)),
                    "assists "+project.buildDef.GetName()+" "+target.id);
            array<CCircuitUnit@>@ builders=project.GetUnits();
            for (uint b=0;b<builders.length();++b) {
                CCircuitUnit@ worker=builders[b];
                if (worker is null) continue;
                @worker=ai.GetTeamUnit(worker.id);
                if (worker is null || worker is u || worker.task !is project) continue;
                IUnitTask@ help=aiBuilderMgr.SupportAssist(u,worker,radius);
                if (help !is null) return WaterAssistLog(u,help,"joins "+project.buildDef.GetName()+" with "+worker.id);
            }
        }
        CCircuitUnit@ frame=aiBuilderMgr.FindUnfinishedNear(from,radius,null);
        if (frame !is null && !Lifecycle::IsRetiring(frame) && InWater(frame.GetPos(ai.frame))
            && aiTerrainMgr.CanReachAt(u,frame.GetPos(ai.frame),reach))
            return WaterAssistLog(u,aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::NORMAL,frame,15*SECOND)),
                "assists "+frame.circuitDef.GetName()+" "+frame.id);
        for (uint i=0; i<SeaEconomy::productionFactories.length(); ++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (yard is null || SeaFactories::Hold(yard) || !SeaEconomy::Busy(yard.id)) continue;
            if (MapHelpers::SqDist(yard.GetPos(ai.frame),from)>radius*radius
                || !aiTerrainMgr.CanReachAt(u,yard.GetPos(ai.frame),reach)) continue;
            return WaterAssistLog(u,GuardHelpers::AssignWorkerGuard(u,yard,Task::Priority::LOW,true,15*SECOND),
                "guards yard "+yard.circuitDef.GetName()+" "+yard.id);
        }
        return null;
    }
    IUnitTask@ IdleOrAssist(CCircuitUnit@ u) { IUnitTask@ t=WaterAssist(u); return t is null ? Wait() : t; }
    IUnitTask@ EconomyAssist(CCircuitUnit@ u) {
        if (!SeaLayout::PolicyActive() || !Global::RoleSettings::Sea::AssistEconomyProjects || u is null
            || !SeaConstructor::IsT1(u.circuitDef) || u.id==SeaEconomy::mexWorker
            || SeaExpansion::Worker(u)) return null;
        if (u.task !is null && (u.task.IsExternalControlled() || u.task.IsEnemyReclaim()
            || u.task.GetType()==int(Task::Type::PLAYER) || u.task.GetType()==int(Task::Type::RETREAT))) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        const string tidal=UnitHelpers::GetTidalNameForSide(side);
        const string converter=UnitHelpers::GetNavalEnergyConverterNameForSide(side);
        const int requestingId=u.id;
        // Only on a free builder's task ask: O(P+B) over live projects and
        // their assignees, not all units. Native owns joins/repair completion
        // and applies its build-power, solo, threat and assignment checks.
        for (uint i=0;i<SeaEconomy::projects.length();++i) {
            IBuilderTask@ project=cast<IBuilderTask>(SeaEconomy::projects[i]);
            if (project is null || project.IsDead() || project.buildDef is null
                || project.IsExternalControlled() || project.IsEnemyReclaim()) continue;
            const int kind=project.GetBuildType();
            const string name=project.buildDef.GetName();
            if (!((kind==int(Task::BuildType::ENERGY) && name==tidal)
                || (kind==int(Task::BuildType::CONVERT) && name==converter))) continue;
            CCircuitUnit@ target=project.target;
            if (target !is null) {
                @target=ai.GetTeamUnit(target.id);
                if (target is null || target.GetBuildProgress()>=1 || Lifecycle::IsRetiring(target)) continue;
            }
            const AIFloat3 at=target is null ? project.GetBuildPos() : target.GetPos(ai.frame);
            const int targetId=target is null ? -1 : target.id;
            if (!aiTerrainMgr.CanReachAt(u,at,u.circuitDef.GetBuildDistance())) continue;
            array<CCircuitUnit@>@ builders=project.GetUnits();
            for (uint b=0;b<builders.length();++b) {
                CCircuitUnit@ worker=builders[b];
                if (worker is null) continue;
                @worker=ai.GetTeamUnit(worker.id);
                if (worker is null || worker is u || worker.task !is project) continue;
                IUnitTask@ help=aiBuilderMgr.SupportAssist(u,worker,Global::RoleSettings::Sea::CapitalAssistRadius);
                if (help !is null) {
                    GenericHelpers::LogUtil("[SEA][EconomyAssist] worker="+requestingId+" project="+name
                        +" target="+targetId,1);
                    return help;
                }
            }
        }
        return null;
    }
    IUnitTask@ CapitalAssist(CCircuitUnit@ u) {
        if (!SeaConstructor::IsT1(u.circuitDef) && !UnitHelpers::IsCommander(u.circuitDef)) return null;
        // Finish a funded tech investment with nearby existing power. T2
        // constructors retain mex-upgrade ownership, and the expansion ship
        // stays available to take metal. No extra workforce is purchased here.
        if (u.id==SeaEconomy::mexWorker || aiEconomyMgr.metal.current<aiEconomyMgr.metal.storage*.35f
            || aiEconomyMgr.energy.current<aiEconomyMgr.energy.storage*.35f) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        const string fusion=UnitHelpers::GetNavalFusionNameForSide(side);
        CCircuitUnit@ target=null; float distance=Global::RoleSettings::Sea::CapitalAssistRadius*Global::RoleSettings::Sea::CapitalAssistRadius;
        for (uint i=0;i<SeaEconomy::owned.length();++i) {
            CCircuitUnit@ candidate=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (candidate is null || candidate.GetBuildProgress()>=1 || Lifecycle::IsRetiring(candidate)
                || (!UnitHelpers::IsT2Shipyard(candidate.circuitDef.GetName()) && candidate.circuitDef.GetName()!=fusion)) continue;
            const float sq=MapHelpers::SqDist(u.GetPos(ai.frame),candidate.GetPos(ai.frame));
            if (sq<distance && aiTerrainMgr.CanReachAt(u,candidate.GetPos(ai.frame),u.circuitDef.GetBuildDistance())) { @target=candidate; distance=sq; }
        }
        if (target is null) return null;
        int assigned=0;
        for (uint i=0;i<SeaEconomy::owned.length();++i) {
            CCircuitUnit@ worker=ai.GetTeamUnit(SeaEconomy::owned[i]); if (worker is null) continue;
            IBuilderTask@ task=cast<IBuilderTask>(worker.task);
            if (task !is null && task.target is target) {
                if (worker is u) return task;
                ++assigned;
            }
        }
        if (assigned>=Global::RoleSettings::Sea::CapitalAssistWorkers) return null;
        const float power=u.circuitDef.GetBuildSpeed(), horizon=Global::RoleSettings::Sea::WorkforceHorizon;
        const float m=BuildPowerMath::Room(aiEconomyMgr.metal.current,0,aiEconomyMgr.metal.income,TeamEconomy::OwnMetal(TeamEconomy::USAGE),0,horizon);
        const float e=BuildPowerMath::Room(aiEconomyMgr.energy.current,0,aiEconomyMgr.energy.income,TeamEconomy::OwnEnergy(TeamEconomy::USAGE),0,horizon);
        if (m<power*target.circuitDef.costM/target.circuitDef.GetBuildTime()
            || e<power*target.circuitDef.costE/target.circuitDef.GetBuildTime()) return null;
        return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH,target,60*SECOND));
    }
    IUnitTask@ NativeTask(CCircuitUnit@ u) {
        // Reuse native path-cost expansion, reclaim, geo, storage, defence and
        // auxiliary factories. Only controlled structures are re-planned here.
        aiBuilderMgr.experimentalBuild=false;
        IUnitTask@ task=aiBuilderMgr.DefaultMakeTask(u);
        aiBuilderMgr.experimentalBuild=true;
        if (RejectSite(u,task)) return null;
        IBuilderTask@ build=cast<IBuilderTask>(task);
        if (build is null || build.buildDef is null || build.target !is null || SeaEconomy::OwnsTask(task)) return task;
        const Task::BuildType kind=PlacementKind(build.buildDef,build.GetBuildType());
        CCircuitDef@ def=build.buildDef;
        const bool controlled=kind==Task::BuildType::ENERGY || kind==Task::BuildType::CONVERT || kind==Task::BuildType::NANO
            || (kind==Task::BuildType::FACTORY && (SeaEconomy::Yard(def) || UnitHelpers::IsSeaplanePlatform(def.GetName()) || !SeaFactories::FactoryAllowed(def)));
        if (!controlled) return task;
        // Never abandon another worker's order. Native queued work is adopted
        // only when this call is its sole prospective assignee.
        if (build.GetUnits().length()>0) return task;
        aiBuilderMgr.AbortTask(task);
        if (kind==Task::BuildType::FACTORY) {
            if (SeaInvasion::Active() && SeaInvasion::Factory(def)) return SeaInvasion::Build(u);
            if (UnitHelpers::IsT2Shipyard(def.GetName()) && !SeaEconomy::TechReady(def)) return null;
            return SeaLayout::Factory(u,def.GetName());
        }
        if (kind==Task::BuildType::NANO) return Support(u);
        if (kind==Task::BuildType::CONVERT && aiEconomyMgr.IsMetalMap()) return null;
        return Place(u,def.GetName(),kind,6);
    }
    IUnitTask@ Resume(CCircuitUnit@ u) {
        const int job=SeaExpansion::Job(u);
        // Recover an admitted factory before admitting more repeatable economy.
        // Native only offers unassigned reachable work; current productive tasks
        // are preserved by the caller. This does not forcibly re-staff a frame.
        array<int> kinds={int(Task::BuildType::SONAR),int(Task::BuildType::FACTORY),
            int(Task::BuildType::ENERGY),int(Task::BuildType::NANO),int(Task::BuildType::CONVERT)};
        if (job==2) { kinds[2]=int(Task::BuildType::CONVERT); kinds[4]=int(Task::BuildType::ENERGY); }
        for (uint i=0; i<kinds.length(); ++i) {
            IUnitTask@ task=aiBuilderMgr.FindQueuedTask(u,kinds[i]);
            if (task is null) continue;
            IBuilderTask@ build=cast<IBuilderTask>(task);
            if (!SeaEconomy::OwnsTask(task)) {
                if (build !is null && build.target is null && build.buildDef !is null
                    && UnitHelpers::IsT2Shipyard(build.buildDef.GetName())) {
                    // Native fallback can leave an unassigned yard outside our
                    // ledger, permanently blocking TechYard's duplicate guard.
                    // FindQueuedTask proved it unassigned/reachable. Re-admit
                    // through the common lease, completed-support and funding
                    // path; never take over a frame or another worker's task.
                    const string name=build.buildDef.GetName();
                    aiBuilderMgr.AbortTask(task);
                    if (ai.frame-techQueueLog>=30*SECOND) {
                        techQueueLog=ai.frame;
                        GenericHelpers::LogUtil("[SEA][TechSave] reconcile native queued "+name,1);
                    }
                    if (SeaEconomy::TechCommitted()) {
                        @task=SeaLayout::Factory(u,name); if (task !is null) return task;
                    }
                }
                continue;
            }
            if (build !is null && build.buildDef !is null && UnitHelpers::IsT2Shipyard(build.buildDef.GetName())) {
                // Framed work retains CapitalAssist/D-301's funding and recovery
                // policy; only unstarted orders belong to this queue recovery.
                if (build.target !is null || !SeaTech::Permit(aiBattle.WaterBody(build.GetBuildPos(),false),1)) continue;
            }
            return task;
        }
        return null;
    }
    IUnitTask@ HomeEnergy(CCircuitUnit@ u) {
        if (!SeaConstructor::IsT1(u.circuitDef) || (SeaExpansion::Worker(u) && !SeaExpansion::blocked.exists(""+u.id))) return null;
        // With the commander on production, the second ship must grow home
        // energy itself. Following the mex ship leaves both ships offshore
        // and allows factory assistance to consume the entire opening economy.
        const float target=SeaEconomy::HomeEnergyTarget();
        if (aiEconomyMgr.energy.income+SeaEconomy::FundedEnergySoon(30.0f)>=target) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        return Place(u,UnitHelpers::GetTidalNameForSide(side),Task::BuildType::ENERGY);
    }
    IUnitTask@ ConversionWork(CCircuitUnit@ u) {
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ d=ai.GetCircuitDef(SeaConstructor::IsT2(u.circuitDef)
            ? UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side) : UnitHelpers::GetNavalEnergyConverterNameForSide(side));
        if (d is null || !u.circuitDef.CanBuild(d) || !SeaEconomy::NeedsConverter(d)) return null;
        IUnitTask@ task=Place(u,d.GetName(),Task::BuildType::CONVERT);
        if (task is null) SeaEconomy::ConversionRefused("no-reachable-slot-or-native-rejection");
        return task;
    }
    class TidalReclaimJob { int target=-1; IUnitTask@ task; }
    array<TidalReclaimJob@> tidalReclaims;
    void PruneTidalReclaims() {
        for (int i=int(tidalReclaims.length())-1;i>=0;--i) {
            TidalReclaimJob@ job=tidalReclaims[i];
            if (job.task is null || job.task.IsDead() || ai.GetTeamUnit(job.target) is null)
                tidalReclaims.removeAt(i);
        }
    }
    IUnitTask@ FundT2EconomyWithTidals(CCircuitUnit@ u) {
        if (!Global::RoleSettings::Sea::ReclaimTidalsForT2 || u is null
            || !SeaConstructor::IsT2(u.circuitDef)) return null;
        PruneTidalReclaims();
        if (tidalReclaims.length()>=uint(Global::RoleSettings::Sea::TidalReclaimConcurrent)) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
        CCircuitDef@ converter=ai.GetCircuitDef(UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side));
        CCircuitDef@ tidal=ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(side));
        if (fusion is null || converter is null || tidal is null
            || fusion.count-aiBuilderMgr.GetUnfinishedCount(fusion)<=0) return null;
        if (SeaLayout::RetiringTidalCount(tidal)>=Global::RoleSettings::Sea::TidalReclaimConcurrent) return null;
        const bool needsFusion=fusion.count+SeaEconomy::Pending(fusion)<1
            || (!SeaEconomy::FusionFunded(fusion)
                && aiBuilderMgr.GetUnfinishedCount(fusion)+SeaEconomy::Pending(fusion)==0
                && aiEconomyMgr.metal.current<fusion.costM
                && aiEconomyMgr.energy.income>=Global::RoleSettings::Sea::MinimumEnergyIncomeForFUS);
        const bool needsConverter=SeaEconomy::NeedsConverter(converter)
            && aiEconomyMgr.metal.current<converter.costM;
        if (!needsFusion && !needsConverter) return null;
        float pendingOutput=0,pendingRefund=0;
        for (uint i=0;i<tidalReclaims.length();++i) {
            CCircuitUnit@ target=ai.GetTeamUnit(tidalReclaims[i].target);
            if (target is null) continue;
            pendingOutput+=aiEconomyMgr.GetEnergyMake(target.circuitDef);
            pendingRefund+=target.circuitDef.costM;
        }
        array<Id>@ ids=ai.GetOwnedUnitIds();
        CCircuitUnit@ best=null; float nearest=Global::RoleSettings::Sea::TidalReclaimRadius
            *Global::RoleSettings::Sea::TidalReclaimRadius;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ target=ai.GetTeamUnit(ids[i]);
            if (target is null || target.circuitDef !is tidal || target.GetBuildProgress()<1
                || Lifecycle::IsRetiring(target)) continue;
            bool busy=false;
            for (uint j=0;j<tidalReclaims.length() && !busy;++j)
                busy=tidalReclaims[j].target==target.id;
            const float output=aiEconomyMgr.GetEnergyMake(target.circuitDef);
            if (busy || !SeaMath::TidalReclaimFits(aiEconomyMgr.energy.income,
                TeamEconomy::OwnEnergy(TeamEconomy::USAGE),output,pendingOutput,
                Global::RoleSettings::Sea::TidalReclaimEnergyMargin,
                aiEconomyMgr.metal.current,aiEconomyMgr.metal.storage,
                target.circuitDef.costM,pendingRefund)
                || !aiTerrainMgr.CanReachAt(u,target.GetPos(ai.frame),u.circuitDef.GetBuildDistance())) continue;
            const float distance=MapHelpers::SqDist(u.GetPos(ai.frame),target.GetPos(ai.frame));
            if (distance<nearest) { nearest=distance; @best=target; }
        }
        if (best is null) return null;
        IUnitTask@ task=aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::NORMAL,best,120*SECOND));
        if (task is null) return null;
        TidalReclaimJob job; job.target=best.id; @job.task=task;
        tidalReclaims.insertLast(job);
        aiTerrainMgr.SetLayoutInt("sea.tidal.retired",1);
        SeaLayout::ReleaseUnitReservation(best);
        Lifecycle::Retire(best,"SEA T2 funds fusion/converter scaling by recycling obsolete tidal energy");
        GenericHelpers::LogUtil("[SEA][TidalReclaim] id="+best.id+" worker="+u.id
            +" fusion="+needsFusion+" converter="+needsConverter,1);
        return task;
    }
    IUnitTask@ GroupWork(CCircuitUnit@ u) {
        const int job=SeaExpansion::Job(u);
        if (job<0) return null;
        // Useful conversion gets a dedicated ask before optional support/T2.
        // Preserve productive frames in the caller; no repeated guard orders.
        IUnitTask@ task=null;
        // Owner 2026-12-16 (Rock Jungle AI 10): with metal starved and energy floating every idle
        // T1 ship converts, including the energy ship and an expansion ship with no safe mex.
        if (job==2 || (SeaEconomy::MetalStarvedEnergyFloat() && SeaConstructor::IsT1(u.circuitDef)
            && (job==1 || (job==0 && SeaExpansion::blocked.exists(""+u.id))))) {
            @task=ConversionWork(u); if (task !is null) return task;
        }
        if (job==1 || job==2) {
            if (SeaEconomy::TechSaving()) {
                @task=TechYard(u); if (task !is null) return task;
            }
            @task=HomeEnergy(u); if (task !is null) return task;
        }
        return null;
    }
    IUnitTask@ ContinuousGrowth(CCircuitUnit@ u, bool recoveryOnly) {
        if (!Global::RoleSettings::Sea::ContinuousEconomy) return null;
        const bool advanced=SeaConstructor::IsT2(u.circuitDef);
        if (!advanced && (!SeaConstructor::IsT1(u.circuitDef) || SeaExpansion::Worker(u))) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
        CCircuitDef@ converter=ai.GetCircuitDef(advanced
            ? UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side) : UnitHelpers::GetNavalEnergyConverterNameForSide(side));
        if (fusion is null || converter is null) return null;
        CCircuitDef@ t2Yard=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(side));
        if (!advanced && (fusion.count>aiBuilderMgr.GetUnfinishedCount(fusion)
            || (t2Yard !is null && t2Yard.count>0))) return null;
        if (advanced && !recoveryOnly) {
            IUnitTask@ reclaim=FundT2EconomyWithTidals(u);
            if (reclaim !is null) return reclaim;
        }
        // Owner 2026-12-16: before T2, starved metal with floating energy builds no tidal; a
        // converter only (NeedsConverter admits it, parallel cap kept).
        if (!advanced && SeaEconomy::MetalStarvedEnergyFloat()) {
            if (converter.IsAvailable(ai.frame) && u.circuitDef.CanBuild(converter) && SeaEconomy::NeedsConverter(converter)) {
                IUnitTask@ convert=Place(u,converter.GetName(),Task::BuildType::CONVERT);
                if (convert !is null) return convert;
            }
            // Below the T2 yard's energy minimum tidals still grow (HoldTidals), else nothing.
            if (SeaEconomy::HoldTidals()) return null;
        }
        const bool energyReady=aiEconomyMgr.energy.storage>0
            && aiEconomyMgr.energy.current>=aiEconomyMgr.energy.storage*Global::RoleSettings::Sea::EnergyStorageLowPercent;
        const int project=SeaMath::EconomyProject(advanced,SeaEconomy::EnergyDeficit(),SeaEconomy::MetalDeficit(),
            energyReady,SeaEconomy::Have(fusion),SeaEconomy::Have(converter),recoveryOnly);
        if (project==0) return null;
        CCircuitDef@ def=project==2 ? converter : advanced ? fusion : ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(side));
        if (def is null || !def.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(def)
            || SeaEconomy::Pending(def)+aiBuilderMgr.GetUnfinishedCount(def)>0) return null;
        if (def is fusion && (!SeaEconomy::FusionFunded(def) || !SeaEconomy::HoldingWater())) return null;
        IUnitTask@ task=Place(u,def.GetName(),project==2 ? Task::BuildType::CONVERT : Task::BuildType::ENERGY);
        IBuilderTask@ work=cast<IBuilderTask>(task);
        if (work !is null && work.buildDef is def) GenericHelpers::LogUtil("[SEA][Economy] continuous "+def.GetName()
            +" recovery="+recoveryOnly+" fusions="+SeaEconomy::Have(fusion)+" converters="+SeaEconomy::Have(converter),1);
        return task;
    }
    IUnitTask@ ReclaimT1Converters(CCircuitUnit@ u) {
        if (!Global::RoleSettings::Sea::ReclaimT1ConvertersForT2
            || !SeaConstructor::IsT2(u.circuitDef) || SeaEconomy::SeaContested()) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ advanced=ai.GetCircuitDef(UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side));
        CCircuitDef@ legacy=ai.GetCircuitDef(UnitHelpers::GetNavalEnergyConverterNameForSide(side));
        if (advanced is null || legacy is null
            || advanced.count<=aiBuilderMgr.GetUnfinishedCount(advanced)) return null;
        for (uint i=0;i<SeaEconomy::owned.length();++i) {
            CCircuitUnit@ old=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (old is null || old.circuitDef !is legacy || old.GetBuildProgress()<1
                || Lifecycle::IsRetiring(old) || SeaEconomy::Busy(old.id)
                || !aiTerrainMgr.CanReachAt(u,old.GetPos(ai.frame),u.circuitDef.GetBuildDistance())) continue;
            IUnitTask@ task=aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::NORMAL,old,120*SECOND));
            if (task is null) continue;
            Lifecycle::Retire(old,"SEA T2 grid replaces obsolete T1 converter");
            SeaLayout::ReleaseUnitReservation(old);
            GenericHelpers::LogUtil("[SEA][T2Eco] reclaim legacy converter="+old.id,1);
            return task;
        }
        return null;
    }
    // Shared only by SEA's compact and experimental builders. Keep the old
    // helper ladder unchanged for TACTICAL and explicit layout opt-outs.
    IUnitTask@ EconomyGrowth(CCircuitUnit@ u) {
        if (!SeaConstructor::IsT1(u.circuitDef) && !SeaConstructor::IsT2(u.circuitDef)) return null;
        IUnitTask@ task=Upgrade(u); if (task !is null) return task;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ yard=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(side));
        if (yard !is null && u.circuitDef.CanBuild(yard) && SeaEconomy::Have(yard)==0 && SeaEconomy::TechReady(yard)) {
            @task=SeaLayout::Factory(u,yard.GetName());
            if (task !is null) return task;
        }
        if (Global::RoleSettings::Sea::ContinuousEconomy && SeaConstructor::IsT2(u.circuitDef))
            return ContinuousGrowth(u,false);
        int pending=0;
        const float gap=SeaEconomy::ConversionGap(pending);
        CCircuitDef@ converter=ai.GetCircuitDef(SeaConstructor::IsT2(u.circuitDef)
            ? UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side) : UnitHelpers::GetNavalEnergyConverterNameForSide(side));
        const float draw=aiEconomyMgr.GetEnergyUse(converter);
        if (converter !is null && u.circuitDef.CanBuild(converter) && (SeaEconomy::MetalStarvedEnergyFloat()
            ? SeaEconomy::NeedsConverter(converter) : SeaMath::ConversionReady(aiEconomyMgr.IsMetalMap(),aiEconomyMgr.energy.current,aiEconomyMgr.energy.storage,
                ai.GetTeamRulesParam("mmLevel",.75f),aiEconomyMgr.energy.income,
                Global::RoleSettings::Sea::BuildT1ConvertersMinimumEnergyIncome,gap,draw,pending,
                Global::RoleSettings::Sea::ConverterParallelProjects))) {
            @task=Place(u,converter.GetName(),Task::BuildType::CONVERT);
            if (task !is null) {
                int after=0; SeaEconomy::ConversionCapacity(after);
                if (!SeaEconomy::OwnsTask(task) || after!=pending+1)
                    Invariants::Violation("INV-177",converter.GetName(),"SEA converter admission missing from live capacity ledger");
                GenericHelpers::LogUtil("[SEA][Conversion] build="+converter.GetName()+" gap="+gap+" draw="+draw+" pending="+pending,1);
                return task;
            }
        }
        CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
        // One capital-energy project at a time. Convert existing surplus
        // before growing another reactor; bootstrap the first funded reactor
        // even when tidals already satisfy the old energy/metal ratio.
        if (fusion !is null && u.circuitDef.CanBuild(fusion) && SeaEconomy::Pending(fusion)+aiBuilderMgr.GetUnfinishedCount(fusion)==0
            && (fusion.count==0 || gap<draw*.75f) && SeaEconomy::FusionFunded(fusion) && SeaEconomy::HoldingWater()) {
            @task=Place(u,fusion.GetName(),Task::BuildType::ENERGY,2);
            if (task !is null) return task;
        }
        return null;
    }
    // Keep normal SEA decisions, but use one owner for economy placement.
    IUnitTask@ PriorityGrowth(CCircuitUnit@ u) {
        // Both builder modes must give funded production capacity a turn before
        // repeatable converters/tidals. Otherwise one home ship can build those
        // forever without reaching Support. Support bounds live projects per
        // yard and checks both resource budgets; expansion and other
        // home workers remain free to grow energy. Existing work is retained by
        // the caller. This reorders one existing query, adding no periodic scan.
        IUnitTask@ task=null;
        // A capped economy project needs its free assistants before another
        // support proposal can claim them. The caller keeps assigned work.
        if (Global::RoleSettings::Sea::ContinuousEconomy && u.id==SeaEconomy::criticalWorker) {
            @task=ContinuousGrowth(u,true); if (task !is null) return task;
            @task=HomeEnergy(u); if (task !is null) return task;
            @task=TechYard(u); if (task !is null) return task;
        }
        @task=EconomyAssist(u); if (task !is null) return task;
        @task=ReclaimT1Converters(u); if (task !is null) return task;
        // A standing T1 yard's pre-reserved caretaker pads are production
        // capacity, not optional late economy. Build them before repeatable
        // conversion/tidal/fusion growth; Support's live two-resource gate still
        // falls through when a pad is not affordable.
        if (SeaConstructor::IsT1(u.circuitDef) && !SeaExpansion::Worker(u)) {
            @task=Support(u); if (task !is null) return task;
        }
        @task=ContinuousGrowth(u,true); if (task !is null) return task;
        @task=GroupWork(u); if (task !is null) return task;
        @task=CapacityFactory(u); if (task !is null) return task;
        @task=EconomyGrowth(u); if (task !is null) return task;
        @task=SeaEcoLayout::Support(u); if (task !is null) return task;
        return HomeEnergy(u);
    }
    // D-300: once the tech save commits, the first idle T1 construction ship
    // orders the first advanced yard where the legacy ladder would (beside the
    // primary T1 yard). One order: a queued yard task blocks a second.
    int techYardLog=-100000;
    int techSupportLog=-100000;
    // The one live T2 yard order (D-300). Held across frames like the economy
    // project ledger; an assigned order that is not yet a frame is neither
    // "queued" nor counted, so without this handle a second order went out.
    IUnitTask@ techOrder=null;
    bool techFundingWait=false;
    void TaskRemoved(IUnitTask@ task,bool done) {
        if (task !is techOrder) return;
        @techOrder=null;
        techFundingWait=false;
        IBuilderTask@ b=cast<IBuilderTask>(task);
        GenericHelpers::LogUtil("[SEA][TechSave] order released done="+done
            +(b is null ? "" : " at="+int(b.GetBuildPos().x)+","+int(b.GetBuildPos().z)+" frame="+(b.target !is null)+" units="+b.GetUnits().length()),1);
    }
    IUnitTask@ PrepareTech(CCircuitUnit@ u,CCircuitDef@ yard,SeaLayout::Berth@ berth,bool &out ready) {
        ready=false; techFundingWait=false;
        if (berth is null || berth.slot<0) return null;
        const int body=aiBattle.WaterBody(berth.centre,false);
        if (!SeaTech::Permit(body,1)) { TechYardRefused("waiting for shared-sea lease"); return null; }
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(UnitHelpers::GetSideForUnitName(yard.GetName())));
        if (nano is null) return null;
        ReserveSupport(nano,berth.centre,berth.facing,yard,berth.key);
        const bool contested=SeaEconomy::SeaContested();
        const float targetSeconds=contested ? Global::RoleSettings::Sea::TechContestedYardTargetSeconds
            : Global::RoleSettings::Sea::TechYardTargetSeconds;
        const int minimumTurrets=contested ? Global::RoleSettings::Sea::TechContestedMinimumTurrets
            : Global::RoleSettings::Sea::TechMinimumTurrets;
        const int wanted=SeaMath::TechSupportCount(yard.GetBuildTime(),targetSeconds,
            u.circuitDef.GetBuildSpeed(),nano.GetBuildSpeed(),minimumTurrets);
        int complete=0, pending=0, available=-1;
        for (uint p=0;p<SeaLayout::patches.length();++p) {
            SeaLayout::Patch@ patch=SeaLayout::patches[p];
            if (patch.name!=nano.GetName() || patch.owner!=berth.key) continue;
            for (uint i=0;i<patch.slots.length();++i) {
                const int slot=patch.slots[i];
                const AIFloat3 at=aiTerrainMgr.GetReservationPos(slot);
                if (MapHelpers::SqDist(at,berth.centre)>nano.GetBuildDistance()*nano.GetBuildDistance()) continue;
                CCircuitUnit@ built=aiTerrainMgr.GetReservationUnit(slot);
                if (built !is null && ai.GetTeamUnit(built.id) !is null && built.GetBuildProgress()>=1) ++complete;
                else if (aiTerrainMgr.GetReservationState(slot)>0 && aiTerrainMgr.GetReservationState(slot)<4) ++pending;
                else if (available<0 && aiTerrainMgr.IsReservationBuildable(slot)
                    && aiTerrainMgr.CanReachAt(u,at,u.circuitDef.GetBuildDistance())) available=slot;
            }
        }
        if (SeaMath::TechSupportFirst(complete,pending,wanted,available>=0,u.circuitDef.CanBuild(nano))
            && SeaEconomy::Fund(nano,u.circuitDef.GetBuildSpeed())) {
            IUnitTask@ task=SeaLayout::Pinned(nano,available,Task::BuildType::NANO,Task::Priority::HIGH);
            if (task !is null) {
                SeaEconomy::Admit(nano,false,true);
                for (uint p=0;p<SeaLayout::patches.length();++p) {
                    if (SeaLayout::patches[p].owner==berth.key) {
                        SeaLayout::patches[p].active=true; SeaLayout::SavePatch(p);
                    }
                }
                GenericHelpers::LogUtil("[SEA][TechPrepare] turret completed="+complete+" required="+wanted,1);
            }
            return task;
        }
        if (complete<wanted && ai.frame-techSupportLog>=30*SECOND) {
            techSupportLog=ai.frame;
            GenericHelpers::LogUtil("[SEA][TechPrepare] support constrained: completed="+complete
                +" pending="+pending+" desired="+wanted+" available="+available
                +" -> proceeding with yard reservation",1);
        }
        CCircuitDef@ constructor=ai.GetCircuitDef(SeaEconomy::Constructor(UnitHelpers::GetSideForUnitName(yard.GetName()),true));
        if (constructor is null) return null;
        // Reserve the first advanced constructor and fund at the target build
        // rate. Reclaim receipts are bank, never promised income.
        float queuedM=0,queuedE=0; SeaEconomy::UnframedCosts(queuedM,queuedE);
        const float horizon=AiMax(1.0f,targetSeconds);
        const float conversion=AiMax(0.0f,ai.GetTeamRulesParam("mmUse",0.0f));
        float redirect=SeaMath::TechConversionRedirect(aiEconomyMgr.energy.current,0,
            queuedE+SeaEconomy::recruitAdmittedE,aiEconomyMgr.energy.income,TeamEconomy::OwnEnergy(TeamEconomy::USAGE),
            yard.costE+constructor.costE,horizon,conversion);
        if (redirect>0) redirect=AiMin(conversion,redirect+1.0f); // rounding margin at the funding boundary
        // Price only the conversion needed by this yard, including its lost
        // metal. Turning ALL conversion off in the forecast deadlocked a full
        // bank in the prepared-T2 fixture despite ample combined resources.
        const float lostMetal=redirect*AiMax(0.0f,ai.GetTeamRulesParam("mmAvgEffi",0.0f));
        const float metalUsage=TeamEconomy::OwnMetal(TeamEconomy::USAGE)+lostMetal;
        const float metalQueued=queuedM+SeaEconomy::recruitAdmittedM;
        // Pay the whole package within the target window. An up-front cash
        // reserve for the constructor's entire energy cost can exceed natural
        // storage capacity, even when income readily funds it after the yard.
        const bool metalFunded=BuildPowerMath::Funded(aiEconomyMgr.metal.current,0,aiEconomyMgr.metal.income,
            metalUsage,metalQueued,yard.costM+constructor.costM,horizon,0,horizon);
        const bool energyFunded=BuildPowerMath::Funded(aiEconomyMgr.energy.current,0,aiEconomyMgr.energy.income,
            SeaMath::GrowthUsage(TeamEconomy::OwnEnergy(TeamEconomy::USAGE),redirect),queuedE+SeaEconomy::recruitAdmittedE,
            yard.costE+constructor.costE,horizon,0,horizon);
        const bool late=SeaEconomy::TechLate();
        ready=late || (metalFunded && energyFunded);
        if (late && (!metalFunded || !energyFunded))
            GenericHelpers::LogUtil("[SEA][TechLate] minute="+(ai.frame/(60*SECOND))
                +" allows yard before package funding M="+int(Economy::GetMinMetalIncomeLast10s())
                +" E="+int(Economy::GetMinEnergyIncomeLast10s()),1);
        if (ready) return null;
        CCircuitUnit@ old=Factory::primaryT1Shipyard;
        CCircuitDef@ oldDef=old is null ? null : ai.GetCircuitDef(old.circuitDef.id);
        const bool metalShort=!metalFunded;
        const bool queueIdle=old !is null && (old.task is null || old.task.GetType()==int(Task::Type::WAIT)
            || old.task.GetType()==int(Task::Type::IDLE));
        // Reclaim cannot repair an energy deficit or an unaffordable package.
        // The predicted refund admits reclaim only; actual receipts still fund
        // the yard via the same package checks on the next ask.
        const bool reclaimFunds=oldDef !is null && energyFunded
            && BuildPowerMath::Funded(aiEconomyMgr.metal.current+oldDef.costM,0,aiEconomyMgr.metal.income,
                metalUsage,metalQueued,yard.costM+constructor.costM,horizon,0,horizon);
        // Conservative coverage proof: another completed owned T1 yard in this
        // body. Allied production alone is not an enforceable availability promise.
        bool coverage=false;
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ other=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (other !is null && other !is old && UnitHelpers::IsT1Shipyard(other.circuitDef.GetName())
                && aiBattle.WaterBody(other.GetPos(ai.frame),false)==body && !SeaFactories::Hold(other)) coverage=true;
        }
        if (Global::RoleSettings::Sea::TechReclaimT1 && metalShort && coverage && reclaimFunds && queueIdle && oldDef !is null
            && !SeaEconomy::Busy(old.id) && !SeaEconomy::SeaContested()
            && SeaEconomy::Number(SeaEconomy::Constructor(Global::AISettings::Side,false),true)>=3
            && aiTerrainMgr.CanReachAt(u,old.GetPos(ai.frame),u.circuitDef.GetBuildDistance())) {
            if (!Lifecycle::IsRetiring(old)) Lifecycle::Retire(old,"SEA prepared T2 funding with alternate yard");
            GenericHelpers::LogUtil("[SEA][TechReclaim] yard="+old.id+" bank="+aiEconomyMgr.metal.current,1);
            return aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH,old,120*SECOND));
        }
        techFundingWait=true;
        TechYardRefused("support ready; package lacks funding"); return null;
    }
    void TechYardRefused(const string &in reason) {
        if (ai.frame-techYardLog<30*SECOND) return;
        techYardLog=ai.frame; GenericHelpers::LogUtil("[SEA][TechSave] order refused: "+reason,1);
    }
    IUnitTask@ TechYard(CCircuitUnit@ u) {
        if (!SeaConstructor::IsT1(u.circuitDef) || !SeaEconomy::TechCommitted()) return null;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ yard=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(side));
        if (yard is null || !u.circuitDef.CanBuild(yard)) { TechYardRefused("builder cannot build it"); return null; }
        // Never join or re-return a live order here: assignment re-enters
        // role policy synchronously, and a refused assignment recursed until
        // the engine crashed (played, Legion). Other ships assist the frame
        // through CapitalAssist and native assist.
        if (techOrder !is null && !techOrder.IsDead()) {
            techFundingWait=false;
            IBuilderTask@ live=cast<IBuilderTask>(techOrder);
            // Head-to-head play: a started frame was abandoned (no builder on
            // it) and the yard never finished. Re-staff the frame with a fresh
            // repair task on the nanoframe (as CapitalAssist does); never
            // re-return the order itself, which recursed to a crash.
            if (Global::RoleSettings::Sea::TechRestaffFrame && live !is null && live.target !is null && live.GetUnits().length()==0) {
                IUnitTask@ staff=aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH,live.target,60*SECOND));
                if (staff !is null) { GenericHelpers::LogUtil("[SEA][TechSave] restaff frame builder="+u.id,1); return staff; }
            }
            TechYardRefused(live is null ? "ordered" : "ordered at "+int(live.GetBuildPos().x)+","+int(live.GetBuildPos().z)
                +" units="+live.GetUnits().length()+" frame="+(live.target !is null)+" height="+int(aiBattle.Height(live.GetBuildPos())));
            return null;
        }
        if (SeaEconomy::Have(yard)>0 || aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY),yard)>0) { TechYardRefused("framed or queued"); return null; }
        if (Factory::primaryT1Shipyard is null) { TechYardRefused("no primary T1 yard"); return null; }
        // Beside the T1 yard, as the shared ladder did; native placement
        // honours SEA's reservations and exits. The harbor layout is the
        // fallback: its forward/visibility admission is meant for later
        // forward harbors and rejected home sites for minutes in played games.
        IUnitTask@ task=SeaLayout::Factory(u,yard.GetName());
        IBuilderTask@ ordered=cast<IBuilderTask>(task);
        if (ordered is null || ordered.buildDef !is yard) return task; // preparation is a nano/reclaim task, not the yard order
        if (task !is null) { @techOrder=task; GenericHelpers::LogUtil("[SEA][TechSave] order "+yard.GetName()+" builder="+u.id,1); }
        else TechYardRefused("native (placement or 180 s T2 cooldown) and layout found no site allowed="+yard.IsBuildAllowed()+" available="+yard.IsAvailable(ai.frame)+" max="+yard.maxThisUnit+" count="+yard.count);
        return task;
    }
    IUnitTask@ LegacyTask(CCircuitUnit@ u) {
        if (u is null) return null;
        SeaEconomy::Tick();
        if (u.task !is null && (u.task.IsEnemyReclaim() || u.task.GetType()==int(Task::Type::PLAYER))) return u.task;
        IBuilderTask@ current=cast<IBuilderTask>(u.task);
        if (current !is null && !current.IsDead() && current.GetBuildType()<int(Task::BuildType::REPAIR)
            && (current.target !is null || SeaEconomy::OwnsTask(current))) return current;
        if (!u.circuitDef.IsMobile()) { IUnitTask@ help=Assist(u); return help is null ? Wait() : help; }
        // The compact mode must also adopt owned unframed orders. Otherwise
        // pending converters consume capacity forever while workers fall back
        // to guards. Job ordering gives the conversion group first claim.
        IUnitTask@ resumed=Resume(u); if (resumed !is null) return resumed;
        IUnitTask@ task=null;
        // A committed T2 save owns the construction ship. Repeatable converter,
        // tidal and nano growth otherwise consumes the income the yard package
        // forecast expects, so the package stays unaffordable forever.
        if (SeaEconomy::TechSaving()) {
            @task=TechYard(u); if (task !is null) return task;
            @task=CapitalAssist(u); if (task !is null) return task;
            // Wait only while an actual yard order exists. A failed/unfunded
            // preparation must not park the constructor: continue growing
            // energy below and retry T2 on a later idle ask.
            if (techOrder !is null && !techOrder.IsDead()) return Wait();
        }
        @task=PriorityGrowth(u); if (task !is null) return task;
        // Not wrapped by LayoutTask: its placement deferral aborted this order.
        @task=TechYard(u); if (task !is null) return task;
        @task=CapitalAssist(u); if (task !is null) return task;
        @task=Seaplane(u); if (task !is null) return task;
        @task=CapacityFactory(u); if (task !is null) return task;
        return LayoutTask(u,RoleSea::Sea_LegacyBuilderTask(u));
    }
    // Also applied to the shared manager's native fallback, which runs after
    // a role returns null. Keep null as null so normal expansion can continue.
    IUnitTask@ LayoutTask(CCircuitUnit@ u, IUnitTask@ task) {
        if (RejectSite(u,task)) return null;
        IBuilderTask@ build=cast<IBuilderTask>(task);
        if (build is null || build.buildDef is null || build.target !is null || SeaEconomy::OwnsTask(task)) return task;
        const Task::BuildType kind=PlacementKind(build.buildDef,build.GetBuildType());
        if (kind==Task::BuildType::MEX && SeaExpansion::Active() && SeaExpansion::Worker(u)
            && (!aiEconomyMgr.IsMexTaskUsable(task) || !SeaExpansion::SafeApproach(u.GetPos(ai.frame),build.GetBuildPos()) || !SeaExpansion::Escorted(u,build.GetBuildPos()))) {
            if (build.GetUnits().length()==0) aiBuilderMgr.AbortTask(task);
            return Wait();
        }
        if (kind==Task::BuildType::FACTORY && SeaInvasion::Active() && SeaInvasion::Factory(build.buildDef)) {
            // The invasion controller is the only admission/placement owner.
            // Its pinned tasks returned above are already accounted for.
            if (build.GetUnits().length()>0) return task;
            aiBuilderMgr.AbortTask(task);
            IUnitTask@ invasion=SeaInvasion::Build(u);
            return invasion is null ? Wait() : invasion;
        }
        if (kind==Task::BuildType::FACTORY && !SeaFactories::FactoryAllowed(build.buildDef)) {
            // Do not cancel a structure that another builder already started.
            array<CCircuitUnit@>@ workers=build.GetUnits();
            for (uint i=0;i<workers.length();++i) if (workers[i] !is null) workers[i].CmdStop();
            aiBuilderMgr.AbortTask(task);
            IUnitTask@ platform=Seaplane(u); return platform is null ? Wait() : platform;
        }
        // Coastal commanders still need land energy and normal mex expansion.
        // Only naval buildings belong to this water layout.
        const bool yard=SeaEconomy::Yard(build.buildDef) || UnitHelpers::IsSeaplanePlatform(build.buildDef.GetName());
        SeaLayout::RefreshGeometry();
        if (UnitHelpers::IsT1Shipyard(build.buildDef.GetName()) && !SeaLayout::hadFactory) {
            AiPreferFactoryFacing(task,SeaLayout::facing);
            return task; // single-yard exception; prefer forward, opposite last
        }
        if (!ControlledEconomy(build.buildDef) && !yard) return task;
        const string name=build.buildDef.GetName();
        // D-342: ask the layout before cancelling the native order. SEA's
        // Pending counts only its own projects, so the native task does not
        // block the layout. If the water layout has found no site for this
        // economy building for LayoutFallbackSeconds (crowded allied coast,
        // KI-657), keep the native order: tidals and converters must not
        // stall for the whole game because the planned block cannot fit.
        // Yards and nano pads keep their layout-only placement.
        placeNoSite=false;
        IUnitTask@ placed=yard ? SeaLayout::Factory(u,name) : kind==Task::BuildType::NANO ? Support(u) : Place(u,name,kind);
        const bool t2TemplateEconomy=Global::RoleSettings::Sea::T2EconomyTemplate
            && (name==UnitHelpers::GetNavalFusionNameForSide(UnitHelpers::GetSideForUnitName(name))
                || name==UnitHelpers::GetAdvNavalEnergyConverterNameForSide(UnitHelpers::GetSideForUnitName(name)));
        // owner 2026-12-12 (live Supreme Isthmus v1.7, AI 3: "T2 template did not fit" every 40 s, the second
        // coracsub waited the whole game): after LayoutFallbackSeconds without a template site the T2 economy
        // order takes the native placement like the T1 economy (KI-657) instead of waiting for ever
        if (placed is null && t2TemplateEconomy && !LayoutFallback(name,false)) return IdleOrAssist(u);
        if (placed is null && !yard && kind!=Task::BuildType::NANO && LayoutFallback(name,false)) {
            if (ai.frame-fallbackLog>30*SECOND) {
                fallbackLog=ai.frame;
                GenericHelpers::LogUtil("[SEA][Placement] fallback native "+name+" builder="+u.circuitDef.GetName()+" no layout site",1);
            }
            // D-351: SEA owns the admitted order, so Tick's economy filter no
            // longer aborts it a second later (the ship stopped and was
            // re-ordered every second and the tidal never started).
            SeaEconomy::Added(task);
            return task;
        }
        if (placed !is null) LayoutFallback(name,true);
        array<CCircuitUnit@>@ workers=build.GetUnits();
        for (uint i=0;i<workers.length();++i) if (workers[i] !is null) workers[i].CmdStop();
        aiBuilderMgr.AbortTask(task);
        @task=placed;
        if (task is null && ai.frame-placementLog>30*SECOND) {
            placementLog=ai.frame;
            CCircuitDef@ definition=ai.GetCircuitDef(name);
            GenericHelpers::LogUtil("[SEA][Placement] deferred "+name+" builder="+u.circuitDef.GetName()+" available="+definition.IsAvailable(ai.frame)
                +" pending="+SeaEconomy::Pending(definition)+" projects="+SeaEconomy::projects.length(),1);
        }
        return task is null ? IdleOrAssist(u) : task;
    }
    IUnitTask@ MakeTask(CCircuitUnit@ u) {
        if (u is null) return null;
        SeaEconomy::Tick();
        if (u.task !is null && (u.task.IsEnemyReclaim() || u.task.GetType()==int(Task::Type::PLAYER))) return u.task;
        IBuilderTask@ current=cast<IBuilderTask>(u.task);
        if (current !is null && !current.IsDead() && current.GetBuildType()<int(Task::BuildType::REPAIR)) return current;
        if (!u.circuitDef.IsMobile()) { IUnitTask@ t=Assist(u); return t is null ? Wait() : t; }
        IUnitTask@ queued=Resume(u); if (queued !is null) return queued;
        @queued=AdvancedSonar(u); if (queued !is null) return queued;
        IUnitTask@ homeEnergy=PriorityGrowth(u); if (homeEnergy !is null) return homeEnergy;
        @queued=Seaplane(u); if (queued !is null) return queued;
        @queued=SeaEcoLayout::Support(u); if (queued !is null) return queued;
        @queued=CapitalAssist(u); if (queued !is null) return queued;
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ t1=ai.GetCircuitDef(UnitHelpers::GetT1ShipyardForSide(side));
        CCircuitDef@ t2=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(side));
        const float mi=aiEconomyMgr.metal.income, ei=aiEconomyMgr.energy.income;
        const bool empty=SeaEconomy::Have(t1)+SeaEconomy::Have(t2)==0;
        IUnitTask@ t=null;
        if (empty && mi<5.0f) @t=aiEconomyMgr.EnqueueMexWithin(u,Global::Map::StartPos,1000.0f,3,true);
        if (t !is null) return t;
        if (empty && t1 !is null) { @t=SeaLayout::Factory(u,t1.GetName()); if (t !is null) return t; }
        // Energy expansion must not indefinitely postpone useful local power
        // while both banks fill. These turrets can help nearby energy frames
        // as well as the yard; Support still checks actual two-resource funding.
        if (!empty && aiEconomyMgr.metal.current>aiEconomyMgr.metal.storage*.5f
            && aiEconomyMgr.energy.current>aiEconomyMgr.energy.storage*.5f
            && ei>TeamEconomy::OwnEnergy(TeamEconomy::USAGE)*1.1f) {
            @t=Support(u); if (t !is null) return t;
        }
        // Factory pull can greatly exceed available income. Keep one expanding
        // ship while the other workers grow reliable energy toward the T2 gate.
        if (SeaConstructor::IsT1(u.circuitDef) && u.id!=SeaEconomy::mexWorker
            && ei<SeaEconomy::HomeEnergyTarget()) {
            if (ei+SeaEconomy::FundedEnergySoon(30.0f)<SeaEconomy::HomeEnergyTarget())
                @t=Place(u,UnitHelpers::GetTidalNameForSide(side),Task::BuildType::ENERGY);
            if (t !is null) return t;
        }
        // The dedicated expansion ship must try reachable safe metal before
        // native discretionary tasks can assign it a repair or factory guard.
        if (!empty && u.id==SeaEconomy::mexWorker) {
            @t=aiEconomyMgr.EnqueueMexWithin(u,u.GetPos(ai.frame),2400.0f,0,true);
            if (t !is null) return t;
        }
        if (UnitHelpers::IsCommander(u.circuitDef) && !empty && SeaEconomy::Number(SeaEconomy::Constructor(side,false),true)>=2) {
            @t=NativeTask(u); if (t !is null) return t;
        }
        const bool energyLow=aiEconomyMgr.energy.current<aiEconomyMgr.energy.storage*.45f && ei<aiEconomyMgr.energy.pull*1.1f;
        if (!empty && UnitHelpers::IsCommander(u.circuitDef) && SeaEconomy::Number(SeaEconomy::Constructor(side,false),true)<2 && !energyLow) {
            @t=Assist(u); if (t !is null) return t;
        }
        if (energyLow) {
            CCircuitDef@ fus=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
            if (fus !is null && u.circuitDef.CanBuild(fus) && mi>=30 && SeaEconomy::Pending(fus)+aiBuilderMgr.GetUnfinishedCount(fus)==0)
                @t=Place(u,fus.GetName(),Task::BuildType::ENERGY,2);
            if (t is null) @t=Place(u,UnitHelpers::GetTidalNameForSide(side),Task::BuildType::ENERGY);
            if (t !is null) return t;
        }
        // A selected, protected relocation must reach an actual builder before
        // native discretionary expansion can claim every free constructor.
        for (uint i=0; i<SeaLayout::berths.length(); ++i) {
            SeaLayout::Berth@ b=SeaLayout::berths[i]; if (b.oldUnit<0) continue;
            CCircuitUnit@ old=ai.GetTeamUnit(b.oldUnit);
            if (old !is null && Lifecycle::IsRetiring(old) && aiTerrainMgr.CanReachAt(u,old.GetPos(ai.frame),u.circuitDef.GetBuildDistance()))
                return aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH,old,120*SECOND));
            if (!b.active && SeaFactories::Safe(b.anchor)) { @t=SeaLayout::Factory(u,b.name,b.oldUnit,b.anchor); if (t !is null) return t; }
        }
        @t=Upgrade(u); if (t !is null) return t;
        if (SeaConstructor::IsT2(u.circuitDef) && mi>=Global::RoleSettings::Sea::MinimumMetalIncomeForFUS
            && ei<mi*Global::RoleSettings::Sea::EnergyPerMetal) {
            CCircuitDef@ reactor=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
            if (reactor !is null && SeaEconomy::Pending(reactor)+aiBuilderMgr.GetUnfinishedCount(reactor)==0) {
                @t=Place(u,reactor.GetName(),Task::BuildType::ENERGY,2); if (t !is null) return t;
            }
        }
        if (!empty && t2 !is null && SeaEconomy::Have(t2)==0 && SeaEconomy::TechReady(t2)) {
            @t=SeaLayout::Factory(u,t2.GetName()); if (t !is null) return t;
        }
        if (u.id==SeaEconomy::mexWorker || UnitHelpers::IsCommander(u.circuitDef)) {
            @t=aiEconomyMgr.EnqueueMexWithin(u,u.id==SeaEconomy::mexWorker ? u.GetPos(ai.frame) : Global::Map::StartPos,
                u.id==SeaEconomy::mexWorker ? 2400.0f : 1000.0f,0,true);
            if (t !is null) return t;
        }
        if (SeaConstructor::IsT1(u.circuitDef)) {
            @t=RoleSea::Sea_TryHandleObjective(u,u.GetPos(ai.frame),side,mi,ei);
            if (t !is null) return t;
        }
        @t=Support(u); if (t !is null) return t;
        @t=CapacityFactory(u); if (t !is null) return t;
        // Existing threat-driven tasks retain native placement, which observes
        // the same allied reservations and exit corridors as the new planner.
        const array<int> kinds={int(Task::BuildType::DEFENCE),int(Task::BuildType::SONAR),int(Task::BuildType::RADAR),
            int(Task::BuildType::BUNKER),int(Task::BuildType::GEO),int(Task::BuildType::GEOUP),int(Task::BuildType::REPAIR)};
        for (uint i=0; i<kinds.length(); ++i) { @t=aiBuilderMgr.FindQueuedTask(u,kinds[i]); if (t !is null && !RejectSite(u,t)) return t; }
        @t=NativeTask(u); if (t !is null) return t;
        @t=Place(u,UnitHelpers::GetTidalNameForSide(side),Task::BuildType::ENERGY);
        if (t !is null) return t;
        @t=Assist(u); return t is null ? Wait() : t;
    }
}
