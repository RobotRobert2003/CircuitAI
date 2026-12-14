#include "../../systems/sea/sea_economy.as"
#include "../../systems/sea/sea_combat.as"

namespace SeaFactories {
    bool T2Finished(const string &in side) {
        CCircuitDef@ d=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(side));
        return d !is null && d.count>aiBuilderMgr.GetUnfinishedCount(d);
    }
    const int TechBranchUnknown=0, TechBranchGantry=1, TechBranchSeaplane=2;
    int TechBranch(const string &in side) {
        int branch=aiTerrainMgr.GetLayoutInt("sea.tech.branch",TechBranchUnknown);
        if (branch==TechBranchGantry || branch==TechBranchSeaplane) return branch;
        CCircuitDef@ platform=ai.GetCircuitDef(UnitHelpers::GetSeaplanePlatformNameForSide(side));
        CCircuitDef@ gantry=ai.GetCircuitDef(SeaInvasion::Gantry(side));
        const bool havePlatform=platform !is null && platform.count
            +aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY),platform)>0;
        const bool haveGantry=gantry !is null && gantry.count
            +aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY),gantry)>0;
        if (havePlatform) {
            branch=TechBranchSeaplane;
        } else if (haveGantry) {
            branch=TechBranchGantry;
        } else if (platform is null || !platform.IsAvailable(ai.frame)) {
            branch=TechBranchGantry;
        } else if (gantry is null || !gantry.IsAvailable(ai.frame)) {
            branch=TechBranchSeaplane;
        } else {
            const float chance=AiMax(0.0f,AiMin(1.0f,
                Global::RoleSettings::Sea::SeaplaneBranchChance));
            branch=SeaMath::SeaplaneBranch(AiRandom(0,999),chance)
                ? TechBranchSeaplane : TechBranchGantry;
        }
        aiTerrainMgr.SetLayoutInt("sea.tech.branch",branch);
        GenericHelpers::LogUtil("[SEA][TechBranch] seaplane="
            +(branch==TechBranchSeaplane ? 1 : 0)+" chance="
            +int(Global::RoleSettings::Sea::SeaplaneBranchChance*100),1);
        return branch;
    }
    bool AirBranch(const string &in side) { return TechBranch(side)==TechBranchSeaplane; }
    bool GantryBranch(const string &in side) { return TechBranch(side)==TechBranchGantry; }
    bool NeedSeaplane(const string &in side) {
        CCircuitDef@ d=ai.GetCircuitDef(UnitHelpers::GetSeaplanePlatformNameForSide(side));
        return AirBranch(side) && d !is null && d.IsAvailable(ai.frame) && SeaMath::SeaplaneNext(Global::RoleSettings::Sea::SeaplanesAfterT2,
            T2Finished(side),d.count,aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY),d));
    }
    bool FactoryAllowed(const CCircuitDef@ d, bool capacityExpansion=false) {
        // Explicit SEA overflow admission only. Ordinary native switching and
        // invasion objectives retain their previous gates. Placement still
        // requires a surveyed forward berth, allied reservations and an exit.
        if (capacityExpansion && d !is null && Global::RoleSettings::Sea::OverflowFactories
            && SeaEconomy::capacityPressure) {
            const string side=UnitHelpers::GetSideForUnitName(d.GetName());
            if (RR04Flagship(side,d.GetName())) {
                CCircuitDef@ flagshipCruiser=ai.GetCircuitDef(
                    side=="armada" ? "armcrus" : side=="cortex" ? "corcrus" : "leganavycruiser");
                CCircuitDef@ flagshipBattleship=ai.GetCircuitDef(
                    side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship");
                const int cruisers=flagshipCruiser is null ? 0
                    : flagshipCruiser.count+aiFactoryMgr.GetPendingRecruitCount(flagshipCruiser);
                const int battleships=flagshipBattleship is null ? 0
                    : flagshipBattleship.count+aiFactoryMgr.GetPendingRecruitCount(flagshipBattleship);
                if (!SeaMath::CapitalPacketReady(true,cruisers,battleships,
                    Global::RoleSettings::Sea::FlagshipRequiredCruisers,
                    Global::RoleSettings::Sea::FlagshipRequiredBattleships)) return false;
            }
            if (UnitHelpers::IsSeaplanePlatform(d.GetName())) return AirBranch(side)
                && T2Finished(side) && SeaEconomy::SeaplaneReady(ai.GetCircuitDef(d.id));
            if (UnitHelpers::IsWaterGantry(d.GetName())) return GantryBranch(side);
            if (UnitHelpers::IsT2Shipyard(d.GetName())) return T2Finished(side) || SeaEconomy::TechCommitted() || SeaEconomy::TechReady(ai.GetCircuitDef(d.id));
            return UnitHelpers::IsT1Shipyard(d.GetName()) || (SeaInvasion::Active() && SeaInvasion::Factory(d) && T2Finished(side));
        }
        // Native switching must not bypass SEA's surveyed forward staging.
        if (SeaInvasion::Active() && SeaInvasion::Factory(d)) return false;
        if (d is null || !Global::RoleSettings::Sea::SeaplanesAfterT2) return true;
        const string side=UnitHelpers::GetSideForUnitName(d.GetName());
        if (UnitHelpers::IsT2Shipyard(d.GetName()) && d.count==0 && !SeaEconomy::TechCommitted() && !SeaEconomy::TechReady(ai.GetCircuitDef(d.id))) return false;
        if (UnitHelpers::IsSeaplanePlatform(d.GetName())) return AirBranch(side)
            && T2Finished(side) && SeaEconomy::SeaplaneReady(d);
        if (UnitHelpers::IsWaterGantry(d.GetName())) return GantryBranch(side);
        // A lost opening yard must remain recoverable. Other discretionary
        // factory purchases wait for the post-T2 platform commitment.
        return (UnitHelpers::IsT1Shipyard(d.GetName()) && d.count==0) || !NeedSeaplane(side);
    }
    int nextForward=0, stableSince=-1;
    AIFloat3 forwardSite(-1,0,-1);
    dictionary draining;
    dictionary urgentProducts;
    const int ScoutOpeningOff=1, ScoutOpeningOn=2;
    int ScoutOpeningState() {
        int state=aiTerrainMgr.GetLayoutInt("sea.scout.opener",0);
        if (state==ScoutOpeningOff || state==ScoutOpeningOn) return state;
        const float chance=AiMax(0.0f,AiMin(1.0f,Global::RoleSettings::Sea::ScoutOpeningChance));
        state=chance>0 && AiRandom(0,999)<int(chance*1000.0f) ? ScoutOpeningOn : ScoutOpeningOff;
        aiTerrainMgr.SetLayoutInt("sea.scout.opener",state);
        GenericHelpers::LogUtil("[SEA][ScoutOpening] selected="+(state==ScoutOpeningOn)
            +" count="+Global::RoleSettings::Sea::ScoutOpeningCount
            +" chance="+int(chance*100),1);
        return state;
    }
    string LightAssaultName(const string &in side) {
        return side=="armada" ? "armdecade"
            : side=="cortex" ? "coresupp" : "legnavyscout";
    }
    CCircuitDef@ LightAssaultDef() {
        return ai.GetCircuitDef(LightAssaultName(Global::AISettings::Side));
    }
    bool LightAssaultSelected() {
        return ScoutOpeningState()==ScoutOpeningOn;
    }
    bool LightAssaultHull(const CCircuitDef@ definition) {
        if (definition is null || !LightAssaultSelected()
            || aiTerrainMgr.GetLayoutInt("sea.lightAssault.released",0)!=0) return false;
        return definition.GetName()==LightAssaultName(UnitHelpers::GetSideForUnitName(definition.GetName()));
    }
    bool LightAssaultComplete() {
        if (!LightAssaultSelected()) return true;
        CCircuitDef@ definition=LightAssaultDef();
        const int completed=definition is null ? 0
            : AiMax(0,definition.count-aiBuilderMgr.GetUnfinishedCount(definition));
        return completed>=AiMax(1,Global::RoleSettings::Sea::ScoutOpeningCount);
    }
    int LightAssaultQueued() {
        CCircuitDef@ definition=LightAssaultDef();
        return definition is null ? 0 : definition.count
            +aiFactoryMgr.GetPendingRecruitCount(definition);
    }
    IUnitTask@ LightAssaultOpening(CCircuitUnit@ yard) {
        if (yard is null || !SeaEconomy::Yard(yard.circuitDef)
            || UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName())
            || !LightAssaultSelected()) return null;
        const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
        CCircuitDef@ constructor=ai.GetCircuitDef(SeaEconomy::Constructor(side,false));
        if (constructor is null
            || constructor.count+aiFactoryMgr.GetPendingRecruitCount(constructor)>0) return null;
        CCircuitDef@ assault=LightAssaultDef();
        const int wanted=AiMax(1,Global::RoleSettings::Sea::ScoutOpeningCount);
        if (assault !is null && LightAssaultQueued()<wanted) {
            IUnitTask@ task=Recruit(yard,assault,Task::RecruitType::FIREPOWER);
            if (task !is null) {
                SeaComposition::Pending(yard,true);
                GenericHelpers::LogUtil("[SEA][LightAssault] recruit="+assault.GetName()
                    +" queued="+LightAssaultQueued()+" wanted="+wanted,1);
                return task;
            }
        }
        if (!LightAssaultComplete())
            return aiFactoryMgr.Enqueue(TaskS::Wait(false,3*SECOND));
        return null;
    }
    bool CombatHull(const CCircuitDef@ d) {
        // Profiles intentionally zero naval threat weights. Combat role masks
        // remain valid for friendly cover; threat weights are enemy valuation.
        return d !is null && d.IsMobile() && !d.IsAbleToFly() && d.GetBuildSpeed()<=0
            && d.IsRoleAny(Unit::Role::ASSAULT.mask | Unit::Role::SKIRM.mask | Unit::Role::RAIDER.mask
                | Unit::Role::RIOT.mask | Unit::Role::ARTY.mask | Unit::Role::AS.mask);
    }
    bool Hold(CCircuitUnit@ u) { return SeaLayout::Active() && u !is null && (Lifecycle::IsRetiring(u) || draining.exists(""+u.id)); }
    bool RR04Heavy(const string &in name) {
        return name=="armepoch" || name=="armbats" || name=="corblackhy" || name=="corbats"
            || name=="leganavyflagship" || name=="leganavyartyship" || name=="leganavybattleship"
            || name=="armseadragon" || name=="cordesolator" || name=="coresuppt3" || name=="corprince";
    }
    bool RR04FirstCapital(const string &in side,const string &in name) {
        return name==(side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship")
            || name==(side=="armada" ? "armepoch" : side=="cortex" ? "corblackhy" : "leganavyflagship")
            || (side=="legion" && name=="leganavyartyship");
    }
    bool RR04Flagship(const string &in side,const string &in name) {
        return name==(side=="armada" ? "armepoch" : side=="cortex" ? "corblackhy" : "leganavyflagship");
    }
    bool RR04HeavyAllowed(CCircuitUnit@ yard, const CCircuitDef@ d) {
        if (!SeaCombat::Active() || !Global::RoleSettings::Sea::RR04Combat || yard is null
            || d is null || !RR04Heavy(d.GetName()) || !UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName())) return true;
        const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
        array<string> conventional={
            UnitHelpers::GetNavalT2DestroyerNameForSide(side),UnitHelpers::GetNavalAAShipNameForSide(side),
            UnitHelpers::GetNavalJammerShipNameForSide(side),UnitHelpers::GetNavalMissileShipNameForSide(side),
            side=="armada" ? "armlship" : side=="cortex" ? "corfship" : "leganavyantiswarm",
            SeaCombat::AssaultSubName(side),
            side=="armada" ? "armserp" : side=="cortex" ? "corssub" : "leganavyheavysub",
            UnitHelpers::GetNavalAntiNukeShipNameForSide(side)
        };
        if (Global::ModOptions::ExperimentalExtraUnits && side!="legion")
            conventional.insertLast(side=="armada" ? "armexcalibur" : "coronager");
        int fleet=0;
        for (uint i=0;i<conventional.length();++i) {
            CCircuitDef@ def=ai.GetCircuitDef(conventional[i]);
            if (def !is null) fleet+=def.count;
        }
        const bool firstCapital=RR04FirstCapital(side,d.GetName())
            && Global::RoleSettings::Sea::RR04MinimumCruisers>0
            && d.count+aiFactoryMgr.GetPendingRecruitCount(d)<1
            && fleet>=Global::RoleSettings::Sea::RR04FirstCapitalFleetUnits;
        if (fleet<Global::RoleSettings::Sea::RR04SuperFleetUnits && !firstCapital) return false;
        // Per heavy candidate: O(C+H+U), over conventional/heavy definitions
        // and owned heavy hulls. The def index is updated on ownership changes;
        // reread build progress because pending recruits exclude started frames.
        array<string> heavy;
        if (side=="armada") heavy={"armepoch","armbats","armseadragon"};
        else if (side=="cortex") heavy={"corblackhy","corbats","cordesolator","coresuppt3","corprince"};
        else heavy={"leganavyflagship","leganavyartyship","leganavybattleship"};
        array<Id> ids;
        for (uint i=0;i<heavy.length();++i) {
            CCircuitDef@ def=ai.GetCircuitDef(heavy[i]);
            if (def is null) continue;
            if (aiFactoryMgr.GetPendingRecruitCount(def)>0) return false;
            if (def.count<=0) continue;
            ids.resize(0);
            ai.GetOwnedUnitIdsForDef(def,ids);
            for (uint j=0;j<ids.length();++j) {
                CCircuitUnit@ unit=ai.GetTeamUnit(ids[j]);
                if (unit !is null && unit.GetBuildProgress()<1.0f) return false;
            }
        }
        return true;
    }
    IUnitTask@ Recruit(CCircuitUnit@ yard, CCircuitDef@ d, Task::RecruitType type, bool funded=false, bool urgent=false) {
        if (d is null || !d.IsAvailable(ai.frame) || !yard.circuitDef.CanBuild(d)
            || !RR04HeavyAllowed(yard,d)
            || (SeaCombat::MissileShip(d)
                && !SeaCombat::MissileShipReady(UnitHelpers::GetSideForUnitName(d.GetName())))) return null;
        IUnitTask@ t=aiFactoryMgr.Enqueue(TaskS::Recruit(type,Task::Priority::HIGH,d,yard.GetPos(ai.frame),64.0f));
        if (t !is null) {
            if (urgent) urgentProducts.set(""+yard.id,int(d.id)); else urgentProducts.delete(""+yard.id);
        }
        if (t !is null && funded) SeaEconomy::Admit(d,true);
        return t;
    }
    IUnitTask@ RR04Count(CCircuitUnit@ yard, const string &in name, int target) {
        CCircuitDef@ def=ai.GetCircuitDef(name);
        if (def is null || target<=0 || def.count+aiFactoryMgr.GetPendingRecruitCount(def)>=target) return null;
        IUnitTask@ task=Recruit(yard,def,Task::RecruitType::FIREPOWER);
        if (task !is null) GenericHelpers::LogUtil("[SEA][RR04Production] recruit="+name+" target="+target,1);
        return task;
    }
    IUnitTask@ RR04CoreCapital(CCircuitUnit@ yard,const string &in side) {
        if (!Global::RoleSettings::Sea::CapitalShips) return null;
        CCircuitDef@ cruiser=ai.GetCircuitDef(
            side=="armada" ? "armcrus" : side=="cortex" ? "corcrus" : "leganavycruiser");
        if (cruiser is null) return null;
        const int cruisers=cruiser.count+aiFactoryMgr.GetPendingRecruitCount(cruiser);
        const int required=Global::RoleSettings::Sea::RR04MinimumCruisers;
        if (required<=0) return null;
        if (cruisers<required) return null;
        CCircuitDef@ battleship=ai.GetCircuitDef(
            side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship");
        const int battleships=battleship is null ? 0
            : battleship.count+aiFactoryMgr.GetPendingRecruitCount(battleship);
        const int wanted=SeaMath::CapitalTarget(cruisers,required,
            Global::RoleSettings::Sea::CruisersPerBattleship,
            Global::RoleSettings::Sea::MaxBattleships);
        if (battleships<wanted) {
            IUnitTask@ task=Recruit(yard,battleship,Task::RecruitType::FIREPOWER);
            if (task !is null) {
                GenericHelpers::LogUtil("[SEA][RR04Capital] recruit="+battleship.GetName()
                    +" cruisers="+cruisers+" conventional="+Global::RoleSettings::Sea::RR04FirstCapitalFleetUnits,1);
                return task;
            }
        }
        array<string> capitalNames;
        if (side=="armada") capitalNames.insertLast("armepoch");
        else if (side=="cortex") capitalNames.insertLast("corblackhy");
        else {
            capitalNames.insertLast("leganavyflagship");
            capitalNames.insertLast("leganavyartyship");
        }
        CCircuitDef@ selected=null;
        int flagships=0, smallest=2147483647;
        for (uint i=0;i<capitalNames.length();++i) {
            CCircuitDef@ candidate=ai.GetCircuitDef(capitalNames[i]);
            if (candidate is null || !candidate.IsAvailable(ai.frame)
                || !yard.circuitDef.CanBuild(candidate)) continue;
            const int count=candidate.count+aiFactoryMgr.GetPendingRecruitCount(candidate);
            flagships+=count;
            if (count<smallest) { smallest=count; @selected=candidate; }
        }
        const bool subsSafe=SeaComposition::EnemySubMetal()
            <Global::RoleSettings::Sea::SiegeMaxEnemySubMetal;
        if (selected !is null && SeaMath::FlagshipReady(SeaCombat::fleet,cruisers,
            battleships,flagships,Global::RoleSettings::Sea::MaxFlagships,
            Global::RoleSettings::Sea::FlagshipRequiredCruisers,
            Global::RoleSettings::Sea::FlagshipRequiredBattleships,
            Global::RoleSettings::Sea::FlagshipFleetMetal,
            SeaEconomy::HoldingWater(),subsSafe)) {
            IUnitTask@ task=Recruit(yard,selected,Task::RecruitType::FIREPOWER);
            if (task !is null) {
                GenericHelpers::LogUtil("[SEA][RR04Capital] recruit="+selected.GetName()
                    +" fleet="+int(SeaCombat::fleet)+" cruisers="+cruisers,1);
                return task;
            }
        }
        return null;
    }
    bool RR04ExtraReady(const string &in name, const string &in clock, int cooldown, float metal, float energy) {
        CCircuitDef@ d=ai.GetCircuitDef(name);
        return d !is null && d.count+aiFactoryMgr.GetPendingRecruitCount(d)<1
            && ai.frame-aiTerrainMgr.GetLayoutInt(clock,-1000000000)>=cooldown*SECOND
            && Economy::GetMinMetalIncomeLast10s()>=metal && Economy::GetMinEnergyIncomeLast10s()>=energy;
    }
    void RR04NoteExtra(const string &in name) {
        if (name=="armseadragon" || name=="cordesolator")
            aiTerrainMgr.SetLayoutInt("sea.rr04.extraNuke",ai.frame);
        else if (name=="coresuppt3")
            aiTerrainMgr.SetLayoutInt("sea.rr04.extraSuper",ai.frame);
    }
    IUnitTask@ RR04LateProduction(CCircuitUnit@ yard, const string &in side) {
        array<string> names={
            side=="armada" ? "armepoch" : side=="cortex" ? "corblackhy" : "leganavyflagship",
            side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship",
            side=="armada" ? "armepoch" : side=="cortex" ? "corblackhy" : "leganavyartyship",
            SeaCombat::AssaultSubName(side),
            side=="armada" ? "armserp" : side=="cortex" ? "corssub" : "leganavyheavysub",
            UnitHelpers::GetNavalT2DestroyerNameForSide(side),UnitHelpers::GetNavalMissileShipNameForSide(side),
            side=="armada" ? "armlship" : side=="cortex" ? "corfship" : "leganavyantiswarm",
            UnitHelpers::GetNavalJammerShipNameForSide(side)
        };
        array<int> weights={30,20,10,25,10,20,1,1,1};
        if (Global::ModOptions::ExperimentalExtraUnits && side!="legion") {
            names.insertLast(side=="armada" ? "armexcalibur" : "coronager"); weights.insertLast(25);
            if (side=="cortex") { names.insertLast("corprince"); weights.insertLast(10); }
            const string nuke=side=="armada" ? "armseadragon" : "cordesolator";
            if (RR04ExtraReady(nuke,"sea.rr04.extraNuke",Global::RoleSettings::Sea::RR04ExtraNukeCooldownSeconds,2.0f,20.0f)) {
                names.insertLast(nuke); weights.insertLast(10);
            }
            if (side=="cortex" && RR04ExtraReady("coresuppt3","sea.rr04.extraSuper",
                Global::RoleSettings::Sea::RR04ExtraSuperCooldownSeconds,3.5f,70.0f)) {
                names.insertLast("coresuppt3"); weights.insertLast(10);
            }
        }
        int total=0;
        for (uint i=0;i<names.length();++i) {
            CCircuitDef@ d=ai.GetCircuitDef(names[i]);
            if (d is null || !d.IsAvailable(ai.frame) || !yard.circuitDef.CanBuild(d)
                || !RR04HeavyAllowed(yard,d)
                || (SeaCombat::MissileShip(d) && !SeaCombat::MissileShipReady(side))) weights[i]=0;
            total+=weights[i];
        }
        if (total<=0) return null;
        int roll=AiRandom(0,total-1);
        for (uint i=0;i<names.length();++i) {
            if (roll>=weights[i]) { roll-=weights[i]; continue; }
            IUnitTask@ task=Recruit(yard,ai.GetCircuitDef(names[i]),Task::RecruitType::FIREPOWER);
            if (task is null) GenericHelpers::LogUtil("[SEA][RR04Production] Late selection failed for "+names[i],1);
            else {
                RR04NoteExtra(names[i]);
                GenericHelpers::LogUtil("[SEA][RR04Production] late recruit="+names[i],2);
            }
            return task;
        }
        GenericHelpers::LogUtil("[SEA][RR04Production] Late selection exhausted its weights",1);
        return null;
    }
    IUnitTask@ RR04Advanced(CCircuitUnit@ yard, const string &in side) {
        CCircuitDef@ assault=ai.GetCircuitDef(SeaCombat::AssaultSubName(side));
        int assaultCount=assault is null ? 0 : assault.count;
        if (Global::ModOptions::ExperimentalExtraUnits && side!="legion") {
            CCircuitDef@ extra=ai.GetCircuitDef(side=="armada" ? "armexcalibur" : "coronager");
            if (extra !is null) assaultCount+=extra.count;
        }
        const bool seaWon=assaultCount>=Global::RoleSettings::Sea::RR04SeaWonAssaultSubs;
        CCircuitDef@ aa=ai.GetCircuitDef(UnitHelpers::GetNavalAAShipNameForSide(side));
        CCircuitDef@ frigate=ai.GetCircuitDef(side=="armada" ? "armpship"
            : side=="cortex" ? "corpship" : "legnavyfrigate");
        CCircuitDef@ t1Destroyer=ai.GetCircuitDef(UnitHelpers::GetNavalDestroyerNameForSide(side));
        CCircuitDef@ t2Destroyer=ai.GetCircuitDef(UnitHelpers::GetNavalT2DestroyerNameForSide(side));
        const int frigates=frigate is null ? 0
            : frigate.count+aiFactoryMgr.GetPendingRecruitCount(frigate);
        const int destroyers=(t1Destroyer is null ? 0
            : t1Destroyer.count+aiFactoryMgr.GetPendingRecruitCount(t1Destroyer))
            +(t2Destroyer is null ? 0
                : t2Destroyer.count+aiFactoryMgr.GetPendingRecruitCount(t2Destroyer));
        const int aaTarget=SeaMath::AAProductionTarget(
            Global::RoleSettings::Sea::RR04MinimumAA,frigates,destroyers,
            Global::RoleSettings::Sea::FrigatesPerAntiAirShip,
            Global::RoleSettings::Sea::RR04MaximumAA);
        const int commissioned=SeaCombat::AACommissioned();
        const int pending=aa is null ? 0 : aiFactoryMgr.GetPendingRecruitCount(aa);
        IUnitTask@ task=null;
        if (aa !is null && commissioned+pending<aaTarget) {
            GenericHelpers::LogUtil("[SEA][AATarget] target="+aaTarget
                +" commissioned="+commissioned+" pending="+pending
                +" frigates="+frigates+" destroyers="+destroyers,1);
            @task=RR04Count(yard,aa.GetName(),aaTarget);
        }
        if (task !is null) return task;
        if (!seaWon) {
            @task=RR04Count(yard,UnitHelpers::GetNavalT2DestroyerNameForSide(side),
                Global::RoleSettings::Sea::RR04MinimumCruisers);
            if (task !is null) return task;
        }
        CCircuitDef@ yardDef=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(side));
        const int yards=yardDef is null ? 0 : AiMax(0,yardDef.count-aiBuilderMgr.GetUnfinishedCount(yardDef));
        @task=RR04Count(yard,UnitHelpers::GetNavalAntiNukeShipNameForSide(side),yards);
        if (task !is null) return task;
        @task=RR04CoreCapital(yard,side);
        if (task !is null) return task;
        if (!seaWon && Global::RoleSettings::Sea::RR04MinimumCruisers>0) {
            CCircuitDef@ cruiser=ai.GetCircuitDef(
                UnitHelpers::GetNavalT2DestroyerNameForSide(side));
            CCircuitDef@ battleship=ai.GetCircuitDef(
                side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship");
            const int cruisers=cruiser is null ? 0
                : cruiser.count+aiFactoryMgr.GetPendingRecruitCount(cruiser);
            const int battleships=battleship is null ? 0
                : battleship.count+aiFactoryMgr.GetPendingRecruitCount(battleship);
            const int cruiserTarget=SeaMath::CruiserGrowthTarget(
                cruisers,battleships,Global::RoleSettings::Sea::RR04MinimumCruisers,
                Global::RoleSettings::Sea::RR04CruiserTarget,
                Global::RoleSettings::Sea::CruisersPerBattleship,
                Global::RoleSettings::Sea::MaxBattleships);
            @task=RR04Count(yard,UnitHelpers::GetNavalT2DestroyerNameForSide(side),
                cruiserTarget);
            if (task !is null) return task;
        }
        const int fastSubs=assault is null ? 0
            : assault.count+aiFactoryMgr.GetPendingRecruitCount(assault);
        CCircuitDef@ rearSub=ai.GetCircuitDef(side=="armada" ? "armserp"
            : side=="cortex" ? "corssub" : "leganavyheavysub");
        const int wantedRear=SeaMath::SubmarineBattleRearTarget(fastSubs,
            AiMax(1,Global::RoleSettings::Sea::SubmarineBattleFastShips));
        if (rearSub !is null
            && rearSub.count+aiFactoryMgr.GetPendingRecruitCount(rearSub)<wantedRear) {
            @task=Recruit(yard,rearSub,Task::RecruitType::FIREPOWER);
            if (task !is null) {
                GenericHelpers::LogUtil("[SEA][SubBattle] rear recruit="
                    +rearSub.GetName()+" fast="+fastSubs+" target="+wantedRear,1);
                return task;
            }
        }
        CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
        const int completedFusions=fusion is null ? 0 : AiMax(0,fusion.count-aiBuilderMgr.GetUnfinishedCount(fusion));
        if (completedFusions>=Global::RoleSettings::Sea::RR04LateFusions)
            return RR04LateProduction(yard,side);
        if (!seaWon) {
            @task=RR04Count(yard,UnitHelpers::GetNavalJammerShipNameForSide(side),1);
            if (task !is null) return task;
            @task=RR04Count(yard,UnitHelpers::GetNavalRadarShipNameForSide(side),1);
            if (task !is null) return task;
        }
        if (SeaCombat::MissileShipReady(side)) {
            @task=RR04Count(yard,UnitHelpers::GetNavalMissileShipNameForSide(side),
                Global::RoleSettings::Sea::RR04MissileShips);
            if (task !is null) return task;
        }
        const bool heavyFleet=aiMilitaryMgr.armyCost>=Global::RoleSettings::Sea::RR04HeavyFleetMetal;
        if (!seaWon && heavyFleet) {
            const string antiSwarm=side=="armada" ? "armlship" : side=="cortex" ? "corfship" : "leganavyantiswarm";
            @task=RR04Count(yard,antiSwarm,Global::RoleSettings::Sea::RR04AntiSwarmShips);
            if (task !is null) return task;
        }
        if (!seaWon && Global::ModOptions::ExperimentalExtraUnits && side!="legion") {
            @task=RR04Count(yard,side=="armada" ? "armexcalibur" : "coronager",2);
            if (task !is null) return task;
        }
        if (!seaWon && heavyFleet) {
            @task=Recruit(yard,assault,Task::RecruitType::FIREPOWER);
            if (task !is null) return task;
        }
        if (!seaWon) {
            @task=RR04Count(yard,SeaCombat::AssaultSubName(side),Global::RoleSettings::Sea::RR04AssaultSubs);
            if (task !is null) return task;
        }
        if (Global::ModOptions::ExperimentalExtraUnits && side!="legion") {
            const string nuke=side=="armada" ? "armseadragon" : "cordesolator";
            if (RR04ExtraReady(nuke,"sea.rr04.extraNuke",Global::RoleSettings::Sea::RR04ExtraNukeCooldownSeconds,2.0f,20.0f)
                && AiRandom(0,100)<(seaWon ? 75 : 20)) {
                @task=Recruit(yard,ai.GetCircuitDef(nuke),Task::RecruitType::FIREPOWER);
                if (task !is null) { RR04NoteExtra(nuke); return task; }
            }
        }
        const string artillery=side=="armada" ? "armepoch" : side=="cortex"
            ? (Global::ModOptions::ExperimentalExtraUnits ? "corprince" : "corblackhy") : "leganavyartyship";
        CCircuitDef@ art=ai.GetCircuitDef(artillery);
        const bool extraArtillery=Global::ModOptions::ExperimentalExtraUnits && side=="cortex";
        if (art !is null && ((!extraArtillery && heavyFleet)
            || art.count+aiFactoryMgr.GetPendingRecruitCount(art)<1)) {
            @task=Recruit(yard,art,Task::RecruitType::FIREPOWER);
            if (task !is null) return task;
        }
        if (heavyFleet) {
            @task=RR04Count(yard,side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship",5);
            if (task !is null) return task;
        }
        const string flagship=side=="armada" ? "armepoch" : side=="cortex" ? "corblackhy" : "leganavyflagship";
        CCircuitDef@ flag=ai.GetCircuitDef(flagship);
        if (flag !is null && (heavyFleet || flag.count+aiFactoryMgr.GetPendingRecruitCount(flag)<1)) {
            @task=Recruit(yard,flag,Task::RecruitType::FIREPOWER);
            if (task !is null) return task;
        }
        if (Global::ModOptions::ExperimentalExtraUnits && side=="cortex" && heavyFleet
            && RR04ExtraReady("coresuppt3","sea.rr04.extraSuper",
                Global::RoleSettings::Sea::RR04ExtraSuperCooldownSeconds,3.5f,70.0f)) {
            @task=Recruit(yard,ai.GetCircuitDef("coresuppt3"),Task::RecruitType::FIREPOWER);
            if (task !is null) { RR04NoteExtra("coresuppt3"); return task; }
        }
        return null;
    }
    IUnitTask@ RR04T1Ratio(CCircuitUnit@ yard, const string &in side) {
        CCircuitDef@ frigate=ai.GetCircuitDef(side=="armada" ? "armpship" : side=="cortex" ? "corpship" : "legnavyfrigate");
        CCircuitDef@ destroyer=ai.GetCircuitDef(side=="armada" ? "armroy" : side=="cortex" ? "corroy" : "legnavydestro");
        if (frigate is null || destroyer is null) return null;
        const int f=frigate.count+aiFactoryMgr.GetPendingRecruitCount(frigate);
        const int d=destroyer.count+aiFactoryMgr.GetPendingRecruitCount(destroyer);
        const int ratio=AiMax(1,Global::RoleSettings::Sea::RR04FrigatesPerDestroyer);
        if (f<ratio*d) return Recruit(yard,frigate,Task::RecruitType::FIREPOWER);
        if (f>=ratio*(d+1)) return Recruit(yard,destroyer,Task::RecruitType::FIREPOWER);
        return null;
    }
    IUnitTask@ RR04AdvancedFallback(CCircuitUnit@ yard, const string &in side) {
        array<string> names={SeaCombat::AssaultSubName(side),UnitHelpers::GetNavalT2DestroyerNameForSide(side),
            UnitHelpers::GetNavalAAShipNameForSide(side)};
        for (uint i=0;i<names.length();++i) {
            IUnitTask@ task=Recruit(yard,ai.GetCircuitDef(names[i]),Task::RecruitType::FIREPOWER);
            if (task !is null) return task;
        }
        GenericHelpers::LogUtil("[SEA][RR04Production] No safe T2 fallback for yard="+yard.id,1);
        return aiFactoryMgr.Enqueue(TaskS::Wait(false,3*SECOND));
    }
    int t1TransitionState=-1;
    bool t1TransitionReleased=false;
    int UsefulT2CombatHulls(const string &in side) {
        array<string> names={
            SeaCombat::AssaultSubName(side),
            UnitHelpers::GetNavalT2DestroyerNameForSide(side),
            UnitHelpers::GetNavalAAShipNameForSide(side),
            UnitHelpers::GetNavalMissileShipNameForSide(side),
            side=="armada" ? "armlship" : side=="cortex" ? "corfship" : "leganavyantiswarm",
            side=="armada" ? "armserp" : side=="cortex" ? "corssub" : "leganavyheavysub",
            side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship"
        };
        int count=0;
        array<Id>@ ids=ai.GetOwnedUnitIds();
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (unit is null || unit.GetBuildProgress()<1.0f
                || names.find(unit.circuitDef.GetName())<0) continue;
            ++count;
        }
        return count;
    }
    bool T1ProductionTransitionHold(const string &in side) {
        if (t1TransitionReleased) return false;
        const int release=Global::RoleSettings::Sea::T1ProductionPauseT2Hulls;
        if (release<=0) return false;
        CCircuitDef@ yard=ai.GetCircuitDef(UnitHelpers::GetT2ShipyardForSide(side));
        CCircuitDef@ constructor=ai.GetCircuitDef(SeaEconomy::Constructor(side,true));
        const bool yardReady=yard !is null && yard.count>aiBuilderMgr.GetUnfinishedCount(yard);
        const int completedConstructors=constructor is null ? 0
            : AiMax(0,constructor.count-aiBuilderMgr.GetUnfinishedCount(constructor));
        const bool workforceReady=completedConstructors
            >=AiMax(2,Global::RoleSettings::Sea::T2ConstructionShips);
        const bool yardLost=yard !is null && yard.count==0 && aiTerrainMgr.GetLayoutInt("sea.tech.branch",0)>0;
        const bool contested=SeaEconomy::SeaContested();
        const int hulls=UsefulT2CombatHulls(side);
        const bool hold=SeaMath::T2TransitionHold(yardReady,workforceReady,yardLost,contested,
            hulls,release);
        if (!hold && yardReady && (hulls>=release || contested || yardLost)) t1TransitionReleased=true;
        const int state=hold ? 1 : 0;
        if (state!=t1TransitionState) {
            t1TransitionState=state;
            GenericHelpers::LogUtil("[SEA][T1Transition] hold="+hold+" hulls="+hulls
                +" release="+release+" t2Ready="+yardReady+" workers="+completedConstructors
                +" contested="+contested+" yardLost="+yardLost
                +" released="+t1TransitionReleased,1);
        }
        return hold;
    }
    IUnitTask@ Utility(CCircuitUnit@ yard) {
        if (!SeaCombat::Active() || yard is null) return null;
        const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
        const bool advanced=UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName());
        if (advanced && Global::RoleSettings::Sea::RR04Combat) {
            IUnitTask@ task=RR04Advanced(yard,side);
            if (task !is null) return task;
        }
        array<string> names;
        if (!advanced && Global::RoleSettings::Sea::EnableEarlyRezSub) {
            CCircuitDef@ rez=ai.GetCircuitDef(side=="armada" ? "armrecl" : side=="cortex" ? "correcl" : "legnavyrezsub");
            const int target=SeaMath::RecoveryProductionTarget(
                SeaRecovery::Demand(rez),
                SeaMath::RecoveryCount(aiEconomyMgr.metal.income,SeaCombat::fleet,
                    Global::RoleSettings::Sea::MetalIncomePerRezSub,
                    Global::RoleSettings::Sea::FleetMetalPerRezSub),
                Global::RoleSettings::Sea::RezSubMaximum);
            if (rez !is null && rez.count+aiFactoryMgr.GetPendingRecruitCount(rez)<target
                && aiFactoryMgr.GetPendingRecruitCount(rez)==0) {
                // A free requesting yard is available capacity. Fund both the
                // hull and energy before allocating this discretionary support.
                SeaEconomy::Tick();
                if (SeaEconomy::Fund(rez,AiMax(yard.circuitDef.GetBuildSpeed(),SeaEconomy::LocalPower(yard)))) {
                    IUnitTask@ t=Recruit(yard,rez,Task::RecruitType::BUILDPOWER,true);
                    if (t !is null) { GenericHelpers::LogUtil("[SEA][Recovery] recruit "+rez.GetName()+" target="+target,1); return t; }
                }
            }
        }
        if (advanced && SeaCombat::fleet>=5000) {
            CCircuitDef@ protection=ai.GetCircuitDef(UnitHelpers::GetNavalAntiNukeShipNameForSide(side));
            if (protection !is null && SeaProtection::EscortSupply(protection)
                +aiFactoryMgr.GetPendingRecruitCount(protection)<SeaProtection::Demand()) {
                IUnitTask@ task=Recruit(yard,protection,Task::RecruitType::FIREPOWER);
                if (task !is null) return task;
            }
            CCircuitDef@ jammer=ai.GetCircuitDef(UnitHelpers::GetNavalJammerShipNameForSide(side));
            if (jammer !is null && SeaProtection::EscortSupply(jammer)
                +aiFactoryMgr.GetPendingRecruitCount(jammer)<SeaProtection::JammerDemand()) {
                IUnitTask@ task=Recruit(yard,jammer,Task::RecruitType::FIREPOWER);
                if (task !is null) return task;
            }
            CCircuitDef@ aa=ai.GetCircuitDef(side=="armada" ? "armaas"
                : side=="cortex" ? "corarch" : "leganavyaaship");
            if (aa !is null && SeaProtection::EscortSupply(aa)
                +aiFactoryMgr.GetPendingRecruitCount(aa)<SeaProtection::AADemand()) {
                IUnitTask@ task=Recruit(yard,aa,Task::RecruitType::FIREPOWER);
                if (task !is null) return task;
            }
        }
        for (uint i=0;i<names.length();++i) {
            CCircuitDef@ d=ai.GetCircuitDef(names[i]);
            if (d !is null && d.count+aiFactoryMgr.GetPendingRecruitCount(d)==0) {
                IUnitTask@ t=Recruit(yard,d,Task::RecruitType::FIREPOWER);
                if (t !is null) return t;
            }
        }
        return null;
    }
    IUnitTask@ Workforce(CCircuitUnit@ yard) {
        if (!SeaLayout::Enabled() || yard is null || !SeaEconomy::Yard(yard.circuitDef)) return null;
        SeaEconomy::Tick();
        const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
        const bool advanced=UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName());
        CCircuitDef@ con=ai.GetCircuitDef(SeaEconomy::Constructor(side,advanced));
        if (con is null || !yard.circuitDef.CanBuild(con)) return null;
        const int pending=aiFactoryMgr.GetPendingRecruitCount(con), have=con.count+pending;
        const int minimum=advanced ? AiMax(2,Global::RoleSettings::Sea::T2ConstructionShips) : 2;
        if (have<minimum) return Recruit(yard,con,Task::RecruitType::BUILDPOWER);
        if (!advanced && have<3 && pending==0) {
            CCircuitDef@ opening=ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(side));
            if (opening !is null && aiEconomyMgr.energy.income>=Global::RoleSettings::Sea::BuildT1ConvertersMinimumEnergyIncome
                && SeaEconomy::FundGrowth(yard,con,opening)) return Recruit(yard,con,Task::RecruitType::BUILDPOWER,true);
        }
        const float energyGoal=advanced ? aiEconomyMgr.metal.income*Global::RoleSettings::Sea::EnergyPerMetal : SeaEconomy::HomeEnergyTarget();
        // Every extra worker must have growth work, not just an absent local
        // assistant. This prevents reclassifying factory guards from causing
        // an unlimited queue of constructors with nothing useful to build.
        if (aiEconomyMgr.energy.income>=energyGoal && !SeaEconomy::capacityPressure) return null;
        CCircuitDef@ project=ai.GetCircuitDef(advanced ? UnitHelpers::GetNavalFusionNameForSide(side) : UnitHelpers::GetTidalNameForSide(side));
        if (project is null) return null;
        const uint tier=advanced ? 1 : 0;
        const float shortage=BuildPowerMath::Shortage(SeaEconomy::UsefulPower(project,Global::RoleSettings::Sea::EconomyIncomeShare),SeaEconomy::homePower[tier],SeaEconomy::homePending[tier]);
        if (shortage<con.GetBuildSpeed()*.5f || SeaEconomy::homeIdle[tier]>=con.GetBuildSpeed() || pending>0 || project is null) return null;
        if (!SeaEconomy::FundGrowth(yard,con,project)) return null;
        IUnitTask@ task=Recruit(yard,con,Task::RecruitType::BUILDPOWER,true);
        if (task !is null) GenericHelpers::LogUtil("[SEA][Workforce] recruit "+con.GetName()+" shortage="+shortage,1);
        return task;
    }
    IUnitTask@ Produce(CCircuitUnit@ yard) {
        if (yard is null || !SeaEconomy::Yard(yard.circuitDef)) return aiFactoryMgr.MakeFactoryTask(yard,true,Global::RoleSettings::Sea::KeepFactoriesQueued);
        if (Hold(yard)) return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
        SeaEconomy::Tick();
        const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
        const bool advanced=UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName());
        CCircuitDef@ con=ai.GetCircuitDef(SeaEconomy::Constructor(side,advanced));
        if (advanced || !T1ProductionTransitionHold(side)) {
            IUnitTask@ lightAssault=LightAssaultOpening(yard);
            if (lightAssault !is null) return lightAssault;
        }
        if (con !is null && con.count+aiFactoryMgr.GetPendingRecruitCount(con)>=1) {
            CCircuitDef@ counter=SeaCombat::Select(yard,true);
            if (counter !is null) { SeaComposition::Pending(yard,true); IUnitTask@ response=Recruit(yard,counter,Task::RecruitType::FIREPOWER,false,true); if (response !is null) return response; }
        }
        if (!advanced && SeaEconomy::TechHold()) {
            // D-300: bank for the first advanced yard. Threat counters above
            // still run; keep the two constructors that build and assist it.
            if (con !is null && con.count+aiFactoryMgr.GetPendingRecruitCount(con)<2) {
                IUnitTask@ worker=Recruit(yard,con,Task::RecruitType::BUILDPOWER); if (worker !is null) return worker;
            }
            return aiFactoryMgr.Enqueue(TaskS::Wait(false,3*SECOND));
        }
        IUnitTask@ workforce=Workforce(yard); if (workforce !is null) { SeaComposition::Pending(yard,true); return workforce; }
        if (SeaCombat::Active()) {
            // Single recruits keep scout replacement responsive and stop the
            // stream when coverage is complete; do not hide it behind batches.
            CCircuitDef@ priority=SeaCombat::T1Priority(yard);
            if (priority !is null) {
                SeaComposition::Pending(yard,true);
                IUnitTask@ task=Recruit(yard,priority,Task::RecruitType::FIREPOWER);
                if (task !is null) return task;
            }
            // Shared by both economic implementations; counter emergencies
            // above retain precedence over discretionary utility hulls.
            IUnitTask@ utility=Utility(yard); if (utility !is null) return utility;
            if (!advanced && T1ProductionTransitionHold(side))
                return aiFactoryMgr.Enqueue(TaskS::Wait(false,3*SECOND));
            if (!advanced && Global::RoleSettings::Sea::RR04Combat) {
                IUnitTask@ ratio=RR04T1Ratio(yard,side);
                if (ratio !is null) { SeaComposition::Pending(yard,true); return ratio; }
            }
            IUnitTask@ pending=SeaComposition::Pending(yard); if (pending !is null) return pending;
            CCircuitDef@ selected=SeaCombat::Select(yard);
            if (selected !is null) {
                IUnitTask@ combat=Global::RoleSettings::Sea::BalancedFleetComposition
                    ? SeaComposition::Enqueue(yard,selected) : Recruit(yard,selected,Task::RecruitType::FIREPOWER);
                if (combat !is null) return combat;
            }
        }
        if (!advanced && Global::RoleSettings::Sea::EnableEarlyRezSub) {
            CCircuitDef@ rez=SeaCombat::ResurrectionSubPriority(yard);
            if (rez !is null) {
                IUnitTask@ task=Recruit(yard,rez,Task::RecruitType::FIREPOWER); if (task !is null) return task;
            }
        }
        if (advanced && !SeaCombat::Active()) {
            // Preserve the existing fleet mix; queue-aware deficits avoid overshoot.
            array<string> names={UnitHelpers::GetNavalT2DestroyerNameForSide(side),UnitHelpers::GetNavalAAShipNameForSide(side),
                UnitHelpers::GetNavalJammerShipNameForSide(side),UnitHelpers::GetNavalRadarShipNameForSide(side),
                UnitHelpers::GetNavalMissileShipNameForSide(side),UnitHelpers::GetNavalAntiNukeShipNameForSide(side),
                side=="armada" ? "armepoch" : side=="cortex" ? "corblackhy" : "leganavyflagship"};
            array<int> goals={Global::RoleSettings::Sea::MinT2DestroyerCount,2,1,1,5,1,1};
            if (side=="legion") { names.insertLast("leganavyartyship"); goals.insertLast(1); }
            for (uint i=0; i<names.length(); ++i) {
                CCircuitDef@ d=ai.GetCircuitDef(names[i]);
                if (d is null || !yard.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame)) continue;
                if (SeaCombat::MissileShip(d) && !SeaCombat::MissileShipReady(side)) continue;
                if (SeaMath::Missing(goals[i],d.count,aiFactoryMgr.GetPendingRecruitCount(d),1)>0) {
                    IUnitTask@ t=Recruit(yard,d,Task::RecruitType::FIREPOWER); if (t !is null) return t;
                }
            }
        }
        if (advanced && SeaCombat::Active() && Global::RoleSettings::Sea::RR04Combat)
            return RR04AdvancedFallback(yard,side);
        return aiFactoryMgr.MakeFactoryTask(yard,true,Global::RoleSettings::Sea::KeepFactoriesQueued);
    }
    bool Safe(const AIFloat3 &in p) {
        if (aiBattle.AmphThreat(p)>Global::RoleSettings::Sea::HarborMaxThreat || aiBattle.AirThreat(p)>Global::RoleSettings::Sea::HarborMaxThreat) return false;
        // Current nearby naval presence supplies vision and protects the site.
        float cover=0;
        for (uint i=0; i<SeaEconomy::owned.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (u is null || u.GetBuildProgress()<1 || !CombatHull(u.circuitDef)
                || aiBattle.WaterBody(u.GetPos(ai.frame),false)<0) continue;
            if (MapHelpers::SqDist(p,u.GetPos(ai.frame))<600.0f*600.0f) {
                cover+=u.circuitDef.costM;
                if (cover>=1500.0f) return true;
            }
        }
        return cover>=1500.0f;
    }
    void Tick() {
        if (!SeaLayout::Active()) return;
        // Complete the handover before considering another replacement.
        for (uint i=0; i<SeaLayout::berths.length(); ++i) {
            SeaLayout::Berth@ b=SeaLayout::berths[i];
            if (b.oldUnit<0) continue;
            CCircuitUnit@ old=ai.GetTeamUnit(b.oldUnit);
            CCircuitUnit@ fresh=ai.GetTeamUnit(b.unit);
            if (old is null) { b.oldUnit=-1; SeaLayout::Save(b); continue; }
            if (Lifecycle::IsRetiring(old)) continue;
            if (fresh is null && !Safe(b.anchor)) {
                array<IUnitTask@> work=SeaEconomy::projects;
                for (uint j=0; j<work.length(); ++j) {
                    IBuilderTask@ task=cast<IBuilderTask>(work[j]);
                    if (task is null || task.IsDead() || task.target !is null || AiTaskReservationId(task)!=b.slot) continue;
                    array<CCircuitUnit@>@ workers=task.GetUnits();
                    for (uint w=0; w<workers.length(); ++w) if (workers[w] !is null && workers[w].task is task) workers[w].CmdStop();
                    aiBuilderMgr.AbortTask(task);
                }
                draining.delete(""+old.id); b.oldUnit=-1; b.retired=true; SeaLayout::Save(b);
                GenericHelpers::LogUtil("[SEA][Harbor] cancelled unsafe unstarted replacement",1);
                continue;
            }
            const bool ready=fresh !is null && fresh.GetBuildProgress()>=1 && b.exited && Safe(b.centre);
            if (!ready) { draining.delete(""+old.id); continue; }
            draining.set(""+old.id,true);
            const bool busy=SeaEconomy::Busy(old.id);
            if (SeaMath::RetireReady(true,b.exited,true,old.circuitDef is fresh.circuitDef,busy,
                aiEconomyMgr.metal.storage-aiEconomyMgr.metal.current,old.circuitDef.costM)) {
                if (old.task !is null && !old.task.IsDead()) aiFactoryMgr.AbortTask(old.task);
                Lifecycle::Retire(old,"SEA replacement "+fresh.id+" has produced an exiting ship");
                for (uint j=0; j<SeaLayout::berths.length(); ++j) if (SeaLayout::berths[j].unit==old.id) {
                    SeaLayout::berths[j].retired=true; SeaLayout::Save(SeaLayout::berths[j]);
                }
                if (!b.exited) Invariants::Violation("INV-130",b.key,"SEA retired before verified egress");
            }
        }
        if (!Global::RoleSettings::Sea::ForwardHarbors || ai.frame<nextForward) return;
        nextForward=ai.frame+5*SECOND;
        for (uint i=0; i<SeaLayout::berths.length(); ++i) if (SeaLayout::berths[i].oldUnit>=0) return;
        CCircuitUnit@ old=null;
        for (uint i=0; i<SeaEconomy::owned.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (u !is null && SeaEconomy::Yard(u.circuitDef) && u.GetBuildProgress()>=1 && !Lifecycle::IsRetiring(u)
                && (old is null || MapHelpers::SqDist(u.GetPos(ai.frame),Global::Map::StartPos)<MapHelpers::SqDist(old.GetPos(ai.frame),Global::Map::StartPos))) @old=u;
        }
        if (old is null || SeaEconomy::mobilePower<500.0f || aiEconomyMgr.metal.income<60) return;
        AIFloat3 best(-1,0,-1); float gain=Global::RoleSettings::Sea::ForwardMinimumGain;
        const AIFloat3 target=LayoutHelpers::TerrainCentre(), from=old.GetPos(ai.frame);
        array<AIFloat3> candidates;
        array<float> gains;
        for (uint i=0; i<SeaEconomy::owned.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaEconomy::owned[i]);
            if (u is null || !CombatHull(u.circuitDef) || aiBattle.WaterBody(u.GetPos(ai.frame),false)<0) continue;
            const AIFloat3 ship=u.GetPos(ai.frame);
            const float dist=sqrt(MapHelpers::SqDist(ship,from));
            if (dist<Global::RoleSettings::Sea::ForwardStep) continue;
            const float f=AiMin(Global::RoleSettings::Sea::ForwardStep*2.0f,AiMax(Global::RoleSettings::Sea::ForwardStep,dist-400.0f))/dist;
            const AIFloat3 p(from.x+(ship.x-from.x)*f,0,from.z+(ship.z-from.z)*f);
            const float saved=sqrt(MapHelpers::SqDist(from,target))-sqrt(MapHelpers::SqDist(p,target));
            if (saved<=gain) continue;
            bool duplicate=false;
            for (uint j=0; j<candidates.length(); ++j) if (MapHelpers::SqDist(p,candidates[j])<256.0f*256.0f) { duplicate=true; break; }
            if (duplicate) continue;
            if (candidates.length()<16) { candidates.insertLast(p); gains.insertLast(saved); }
            else {
                uint lowest=0; for (uint j=1; j<gains.length(); ++j) if (gains[j]<gains[lowest]) lowest=j;
                if (saved>gains[lowest]) { candidates[lowest]=p; gains[lowest]=saved; }
            }
        }
        // At most sixteen full cover checks, independent of fleet size.
        for (uint i=0; i<candidates.length(); ++i) if (gains[i]>gain && Safe(candidates[i])) { best=candidates[i]; gain=gains[i]; }
        if (best.x<0) { stableSince=-1; return; }
        if (SeaMath::RestartStability(stableSince,forwardSite.x<0 || MapHelpers::SqDist(best,forwardSite)>256.0f*256.0f)) { forwardSite=best; stableSince=ai.frame; return; }
        if (stableSince<0 || ai.frame-stableSince<Global::RoleSettings::Sea::ForwardStableSeconds*SECOND) return;
        CCircuitDef@ def=ai.GetCircuitDef(old.circuitDef.GetName());
        if (!SeaEconomy::Fund(def,SeaEconomy::mobilePower*.5f)) return;
        SeaLayout::Add(def.GetName(),forwardSite,old.id);
        nextForward=ai.frame+Global::RoleSettings::Sea::ForwardRecheckSeconds*SECOND;
        GenericHelpers::LogUtil("[SEA][Harbor] replacement candidate old="+old.id+" at="+int(forwardSite.x)+","+int(forwardSite.z),1);
    }
}
