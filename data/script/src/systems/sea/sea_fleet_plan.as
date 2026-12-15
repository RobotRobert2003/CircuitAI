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
    int Allowed(CCircuitUnit@ yard,CCircuitDef@ d,int hull) {
        return d !is null && d.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(d) ? 1<<hull : 0;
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
    // Owner 2026-12-14: the flagship gate lived only in SeaComposition::Select,
    // which a T2 yard never reaches under RR04 (this plan always has a hull),
    // so 15 sneaky-coast games built none. Ask it here, ahead of the hulls.
    // Gates unchanged in kind (FlagshipReady): completed cruisers and
    // battleships, fleet metal, holding the water, no sub threat; the
    // flagship count stays under MaxFlagships and RR04HeavyAllowed (one heavy
    // hull at a time) applies through Recruit. Names (units.json): armepoch
    // Epoch, corblackhy Black Hydra, leganavyflagship Neptune,
    // leganavyartyship Corinth. Cost: four def lookups, no unit scan.
    IUnitTask@ Flagship(CCircuitUnit@ yard,const string &in side) {
        array<string> names={side=="armada" ? "armepoch" : side=="cortex" ? "corblackhy" : "leganavyflagship"};
        if (side=="legion") names.insertLast("leganavyartyship");
        CCircuitDef@ pick=null;
        int flagships=0, smallest=1000000;
        for (uint i=0;i<names.length();++i) {
            CCircuitDef@ d=ai.GetCircuitDef(names[i]);
            if (d is null || !d.IsAvailable(ai.frame) || !yard.circuitDef.CanBuild(d)) continue;
            const int n=Have(d);
            flagships+=n;
            if (n<smallest) { smallest=n; @pick=d; }
        }
        if (pick is null) return null;
        // Owner 2026-12-14: a finished fusion reactor of any kind is also
        // required: Naval Fusion Reactor (armuwfus/coruwfus/leganavalfusion),
        // Fusion Reactor (armfus/corfus/legfus), Cloakable Fusion Reactor
        // armckfus, or Advanced Fusion Reactor (armafus/corafus/legafus).
        array<string> fusionNames={"armuwfus","coruwfus","leganavalfusion","armfus","corfus","legfus",
            "armckfus","armafus","corafus","legafus"};
        int fusions=0;
        for (uint i=0;i<fusionNames.length();++i) {
            CCircuitDef@ f=ai.GetCircuitDef(fusionNames[i]);
            if (f !is null) fusions+=AiMax(0,f.count-aiBuilderMgr.GetUnfinishedCount(f));
        }
        if (fusions<Global::RoleSettings::Sea::FlagshipRequiredFusions) return null;
        CCircuitDef@ cruiser=ai.GetCircuitDef(CruiserName(side));
        CCircuitDef@ battleship=ai.GetCircuitDef(BattleshipName(side));
        const int cruisers=Finished(cruiser);
        const int battleships=Finished(battleship);
        const bool subSafe=SeaComposition::EnemySubMetal()<Global::RoleSettings::Sea::SiegeMaxEnemySubMetal;
        if (!SeaMath::FlagshipReady(SeaCombat::fleet,cruisers,battleships,flagships,
                Global::RoleSettings::Sea::MaxFlagships,
                Global::RoleSettings::Sea::FlagshipRequiredCruisers,
                Global::RoleSettings::Sea::FlagshipRequiredBattleships,
                Global::RoleSettings::Sea::FlagshipFleetMetal,SeaEconomy::HoldingWater(),subSafe))
            return null;
        IUnitTask@ task=SeaFactories::Recruit(yard,pick,Task::RecruitType::FIREPOWER);
        if (task !is null) GenericHelpers::LogUtil("[SEA][Capital] flagship "+pick.GetName()+" fleet="+SeaCombat::fleet
            +" cruisers="+cruisers+" battleships="+battleships+" fusions="+fusions+" flagships="+flagships,1);
        return task;
    }
    // Finished hulls only: a hull still in the yard's build frame is left out.
    int Finished(CCircuitDef@ d) {
        if (d is null || d.count<=0) return 0;
        array<Id> ids;
        ai.GetOwnedUnitIdsForDef(d,ids);
        int n=0;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (unit !is null && unit.GetBuildProgress()>=1.0f) ++n;
        }
        return n;
    }
    IUnitTask@ Produce(CCircuitUnit@ yard,const string &in side,bool opening=false) {
        if (yard is null || !UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName())) return null;
        IUnitTask@ capital=Flagship(yard,side);
        if (capital !is null) return capital;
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
