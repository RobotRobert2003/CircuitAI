// Owner 2026-12-13: the SEA T2 surface fleet (doc/sea-production.md).
// After the advanced constructors the T2 yard builds cruisers and missile
// ships 3:1 over the standing inventory. Once cruisers, built and queued,
// reach FleetBattleshipPhaseShips (3, owner 2026-12-14) it builds
// battleships, cruisers and missile ships 2:2:1 from then on. No count of
// any of the three is a cap.
//
// Unit names (checked against BAR language/en/units.json, 2026-12-13):
//   cruiser     armcrus Paladin, corcrus Buccaneer, leganavycruiser Thalassa
//   missile     armmship Longbow, cormship Messenger, leganavymissileship Ultor
//   battleship  armbats Dreadnought, corbats Despot, leganavybattleship Scylla
//
// Cost per factory ask: three def lookups and pending counts, three layout
// ints in phase two; at most three recruit attempts. No unit scan.
namespace SeaFleetPlan {
    int flagshipLogFrame=-100000;
    string CruiserName(const string &in side) { return UnitHelpers::GetNavalT2DestroyerNameForSide(side); }
    string MissileName(const string &in side) { return UnitHelpers::GetNavalMissileShipNameForSide(side); }
    string BattleshipName(const string &in side) {
        return side=="armada" ? "armbats" : side=="cortex" ? "corbats" : "leganavybattleship";
    }
    int Have(CCircuitDef@ d) {
        return d is null ? 0 : d.count+aiFactoryMgr.GetPendingRecruitCount(d);
    }
    // Live (built, building and queued) cruisers; the phase follows the
    // inventory, so heavy losses return the yard to 3:1 until 3 cruisers
    // stand again.
    bool PhaseTwo(const string &in side) {
        // Owner 2026-12-14: cruisers alone count toward the threshold (3).
        return SeaMath::FleetPhaseTwo(Have(ai.GetCircuitDef(CruiserName(side))),0,
            Global::RoleSettings::Sea::FleetBattleshipPhaseShips);
    }
    bool Battleship(const string &in side,const string &in name) {
        return name==BattleshipName(side);
    }
    // Hulls queued in phase two, per AI, so the configured weights shape the
    // production stream after the threshold, not the whole standing fleet.
    int Queued(int hull) { return aiTerrainMgr.GetLayoutInt("sea.fleet.phase2."+hull,0); }
    void NoteQueued(int hull) { aiTerrainMgr.SetLayoutInt("sea.fleet.phase2."+hull,Queued(hull)+1); }
    int PhaseQueued() { return Queued(SeaMath::FleetCruiser)+Queued(SeaMath::FleetMissile)
        +Queued(SeaMath::FleetBattleship); }
    int Allowed(CCircuitUnit@ yard,CCircuitDef@ d,int hull) {
        return d !is null && d.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(d) ? 1<<hull : 0;
    }
    int FlagshipCount(const string &in side) {
        array<string> names={side=="armada" ? "armepoch"
            : side=="cortex" ? "corblackhy" : "leganavyflagship"};
        if (side=="legion") names.insertLast("leganavyartyship");
        int count=0;
        for (uint i=0;i<names.length();++i)
            count+=Have(ai.GetCircuitDef(names[i]));
        return count;
    }
    IUnitTask@ FlagshipSupport(CCircuitUnit@ yard,const string &in side,bool &out needed) {
        needed=false;
        const int flagships=FlagshipCount(side);
        if (flagships<=0) return null;
        CCircuitDef@ jammer=ai.GetCircuitDef(
            UnitHelpers::GetNavalJammerShipNameForSide(side));
        CCircuitDef@ antiNuke=ai.GetCircuitDef(
            UnitHelpers::GetNavalAntiNukeShipNameForSide(side));
        CCircuitDef@ aa=ai.GetCircuitDef(
            UnitHelpers::GetNavalAAShipNameForSide(side));
        const int step=SeaMath::FlagshipSupportStep(flagships,Have(jammer),Have(antiNuke),Have(aa),
            Global::RoleSettings::Sea::FlagshipAAEscort,
            Global::RoleSettings::Sea::RR04MaximumAA);
        if (step<0) return null;
        needed=true;
        CCircuitDef@ support=step==0 ? jammer : (step==1 ? antiNuke : aa);
        IUnitTask@ task=SeaFactories::Recruit(yard,support,Task::RecruitType::FIREPOWER);
        if (task !is null) GenericHelpers::LogUtil("[SEA][Capital] flagship support="
            +support.GetName()+" step="+step+" flagships="+flagships,1);
        return task;
    }
    string LongRangeSubName(const string &in side) {
        // armserp Serpent, corssub Kraken, leganavyheavysub Sphyrna
        // (Long-Range Battle Submarine, units.json).
        return side=="armada" ? "armserp" : side=="cortex" ? "corssub" : "leganavyheavysub";
    }
    // Long-range submarines keep the share the T2 balanced composition gave
    // them (its first and third ratios, 0.5 : 2.0, about one per four
    // cruisers). That composition is no longer reached under RR04 because
    // the fleet plan always has a hull to build, so the share is kept here.
    IUnitTask@ LongRangeSubShare(CCircuitUnit@ yard,const string &in side) {
        if (!Global::RoleSettings::Sea::BalancedFleetComposition) return null;
        const array<float>@ ratios=side=="armada" ? Global::RoleSettings::Sea::ArmadaTierTwoRatios
            : side=="cortex" ? Global::RoleSettings::Sea::CortexTierTwoRatios
            : Global::RoleSettings::Sea::LegionTierTwoRatios;
        if (ratios.length()!=3) return null;
        CCircuitDef@ sub=ai.GetCircuitDef(LongRangeSubName(side));
        if (sub is null || !SeaMath::LongRangeSubDue(Have(sub),Have(ai.GetCircuitDef(CruiserName(side))),
            ratios[0],ratios[2])) return null;
        IUnitTask@ task=SeaFactories::Recruit(yard,sub,Task::RecruitType::FIREPOWER);
        if (task !is null) GenericHelpers::LogUtil("[SEA][FleetPlan] long-range sub="+sub.GetName()
            +" subs="+Have(sub),1);
        return task;
    }
    IUnitTask@ Flagship(CCircuitUnit@ yard,const string &in side) {
        if (yard is null || !Global::RoleSettings::Sea::CapitalShips
            || !UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName())) return null;
        array<string> names={side=="armada" ? "armepoch"
            : side=="cortex" ? "corblackhy" : "leganavyflagship"};
        if (side=="legion") names.insertLast("leganavyartyship");
        CCircuitDef@ flagship=null;
        int flagships=0, smallest=1000000000;
        for (uint i=0;i<names.length();++i) {
            CCircuitDef@ candidate=ai.GetCircuitDef(names[i]);
            if (candidate is null) continue;
            const int count=candidate.count+aiFactoryMgr.GetPendingRecruitCount(candidate);
            flagships+=count;
            if (count<smallest) { smallest=count; @flagship=candidate; }
        }
        const string name=flagship is null ? names[0] : flagship.GetName();
        CCircuitDef@ cruiser=ai.GetCircuitDef(CruiserName(side));
        CCircuitDef@ battleship=ai.GetCircuitDef(BattleshipName(side));
        const int completedCruisers=cruiser is null ? 0
            : AiMax(0,cruiser.count-aiBuilderMgr.GetUnfinishedCount(cruiser));
        const int completedBattleships=battleship is null ? 0
            : AiMax(0,battleship.count-aiBuilderMgr.GetUnfinishedCount(battleship));
        const int completedFusions=SeaEconomy::CompletedNavalFusions(side);
        const int maximum=Global::RoleSettings::Sea::MaxFlagships*int(names.length());
        const int cycleUnits=AiMax(1,Global::RoleSettings::Sea::FleetPhaseTwoCruisers
            +Global::RoleSettings::Sea::FleetPhaseTwoMissileShips
            +Global::RoleSettings::Sea::FleetPhaseTwoBattleships);
        const int phaseQueued=PhaseQueued();
        int phaseAtLast=aiTerrainMgr.GetLayoutInt("sea.fleet.lastFlagshipCycle",-1);
        if (flagships>0 && phaseAtLast<0) {
            phaseAtLast=phaseQueued;
            aiTerrainMgr.SetLayoutInt("sea.fleet.lastFlagshipCycle",phaseAtLast);
        }
        const bool cycleReady=SeaMath::FlagshipCycleReady(flagships,phaseQueued,
            phaseAtLast,cycleUnits,
            AiMax(1,AiMin(2,Global::RoleSettings::Sea::FlagshipFleetCycles)));
        const float enemySub=SeaComposition::EnemySubMetal();
        const float antiSub=SeaComposition::AntiSubMetal();
        const bool holding=SeaEconomy::HoldingWater();
        const bool subSafe=SeaMath::CapitalSubSafe(enemySub,antiSub,
            Global::RoleSettings::Sea::SiegeMaxEnemySubMetal,
            Global::RoleSettings::Sea::FlagshipSubCoverRatio);
        const bool ready=flagship !is null && flagship.IsAvailable(ai.frame)
            && yard.circuitDef.CanBuild(flagship)
            && cycleReady
            && SeaMath::FlagshipReady(SeaCombat::fleet,completedCruisers,
                completedBattleships,completedFusions,flagships,maximum,
                Global::RoleSettings::Sea::FlagshipRequiredCruisers,
                Global::RoleSettings::Sea::FlagshipRequiredBattleships,
                Global::RoleSettings::Sea::FlagshipRequiredFusions,
                Global::RoleSettings::Sea::FlagshipFleetMetal,holding,subSafe);
        if (!ready) {
            if (ai.frame-flagshipLogFrame>=30*SECOND) {
                flagshipLogFrame=ai.frame;
                GenericHelpers::LogUtil("[SEA][Capital] flagship hold name="+name
                    +" fleet="+int(SeaCombat::fleet)
                    +" cruisers="+completedCruisers
                    +" battleships="+completedBattleships
                    +" fusions="+completedFusions
                    +" existing="+flagships
                    +" cycles="+(phaseQueued-phaseAtLast)+"/"+cycleUnits
                        *AiMax(1,AiMin(2,Global::RoleSettings::Sea::FlagshipFleetCycles))
                    +" water="+(holding ? 1 : 0)
                    +" antiSub="+int(antiSub)+" enemySub="+int(enemySub),1);
            }
            return null;
        }
        IUnitTask@ task=SeaFactories::Recruit(yard,flagship,Task::RecruitType::FIREPOWER);
        if (task !is null) {
            aiTerrainMgr.SetLayoutInt("sea.fleet.lastFlagshipCycle",phaseQueued);
            GenericHelpers::LogUtil("[SEA][Capital] flagship recruit="
                +flagship.GetName()+" fleet="+int(SeaCombat::fleet)
                +" cruisers="+completedCruisers+" battleships="+completedBattleships
                +" fusions="+completedFusions
                +" antiSub="+int(antiSub)+" enemySub="+int(enemySub),1);
        }
        return task;
    }
    IUnitTask@ Produce(CCircuitUnit@ yard,const string &in side,bool opening=false) {
        if (yard is null || !UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName())) return null;
        bool supportNeeded=false;
        IUnitTask@ support=FlagshipSupport(yard,side,supportNeeded);
        if (support !is null || supportNeeded) return support;
        IUnitTask@ flagship=Flagship(yard,side);
        if (flagship !is null) return flagship;
        CCircuitDef@ cruiser=ai.GetCircuitDef(CruiserName(side));
        CCircuitDef@ missile=ai.GetCircuitDef(MissileName(side));
        CCircuitDef@ battleship=ai.GetCircuitDef(BattleshipName(side));
        const int cruisers=Have(cruiser), missiles=Have(missile);
        const bool two=!opening && SeaMath::FleetPhaseTwo(cruisers,0,
            Global::RoleSettings::Sea::FleetBattleshipPhaseShips);
        int allowed=Allowed(yard,cruiser,SeaMath::FleetCruiser)
            |Allowed(yard,missile,SeaMath::FleetMissile)
            |(two ? Allowed(yard,battleship,SeaMath::FleetBattleship) : 0);
        // A refused recruit (one heavy at a time, admission) drops that
        // hull for this ask; the deficit is caught up on a later ask.
        for (int attempt=0;attempt<3 && allowed!=0;++attempt) {
            const int hull=two
                ? SeaMath::FleetPlanPick(Queued(SeaMath::FleetCruiser),Queued(SeaMath::FleetMissile),
                    Queued(SeaMath::FleetBattleship),Global::RoleSettings::Sea::FleetPhaseTwoCruisers,
                    Global::RoleSettings::Sea::FleetPhaseTwoMissileShips,
                    Global::RoleSettings::Sea::FleetPhaseTwoBattleships,allowed)
                : SeaMath::FleetPlanPick(cruisers,missiles,0,
                    Global::RoleSettings::Sea::FleetCruisersPerMissileShip,1,0,allowed);
            if (hull<0) return null;
            CCircuitDef@ d=hull==SeaMath::FleetCruiser ? cruiser
                : hull==SeaMath::FleetMissile ? missile : battleship;
            IUnitTask@ task=SeaFactories::Recruit(yard,d,Task::RecruitType::FIREPOWER);
            if (task !is null) {
                if (two) NoteQueued(hull);
                GenericHelpers::LogUtil("[SEA][FleetPlan] recruit="+d.GetName()
                    +" phase="+(two ? 2 : 1)+" cruisers="+cruisers+" missiles="+missiles
                    +" battleships="+Have(battleship),1);
                return task;
            }
            allowed&=~(1<<hull);
        }
        return null;
    }
}
