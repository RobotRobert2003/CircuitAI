// RR04-style SEA task admission. The native military manager owns combat
// movement; this policy only holds scouts briefly and assigns guard tasks.
namespace SeaRR04Combat {
    class Muster {
        int body=-1, started=0;
        array<int> units;
    }
    class Guard {
        int unit=-1, target=-1;
        IUnitTask@ task;
    }
    array<Muster@> musters;
    array<int> releasing;
    array<Guard@> guards;

    void RemoveId(array<int> &inout ids, int id) {
        int at=ids.find(id);
        if (at>=0) ids.removeAt(uint(at));
    }
    void Removed(CCircuitUnit@ unit) {
        if (unit is null) return;
        RemoveId(releasing,unit.id);
        for (uint i=0;i<musters.length();++i) RemoveId(musters[i].units,unit.id);
        for (int i=int(guards.length())-1;i>=0;--i)
            if (guards[i].unit==unit.id) guards.removeAt(uint(i));
    }
    void PruneGuards() {
        for (int i=int(guards.length())-1;i>=0;--i) {
            Guard@ g=guards[i];
            CCircuitUnit@ u=ai.GetTeamUnit(g.unit);
            if (u is null || g.task is null || g.task.IsDead() || u.task !is g.task)
                guards.removeAt(uint(i));
        }
    }
    void Leave() {
        // Clear ownership before Abort: task callbacks may re-enter policy.
        array<Guard@> old=guards;
        guards.resize(0); musters.resize(0); releasing.resize(0);
        for (uint i=0;i<old.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(old[i].unit);
            if (u !is null && old[i].task !is null && !old[i].task.IsDead()
                && u.task is old[i].task) old[i].task.Abort();
        }
        for (uint i=0;i<SeaCombat::owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaCombat::owned[i]);
            if (u is null || u.task is null || !aiMilitaryMgr.IsSquadSupportAsCombat(u.task)) continue;
            IUnitTask@ replacement=aiMilitaryMgr.DefaultMakeTask(u);
            if (replacement !is null && aiMilitaryMgr.TransferUnit(u,replacement)) continue;
            if (replacement !is null && !replacement.IsDead() && replacement.GetUnits().length()==0)
                replacement.Abort();
            GenericHelpers::LogUtil("[SEA][RR04Combat] failed to release squad unit="+u.id,1);
        }
    }
    bool IsAA(const CCircuitDef@ d) {
        return SeaOperations::FleetAA(d);
    }
    bool IsAntiNuke(const CCircuitDef@ d) {
        if (d is null) return false;
        const string n=d.GetName();
        return n==UnitHelpers::GetNavalAntiNukeShipNameForSide("armada")
            || n==UnitHelpers::GetNavalAntiNukeShipNameForSide("cortex")
            || n==UnitHelpers::GetNavalAntiNukeShipNameForSide("legion");
    }
    bool IsDestroyer(const CCircuitDef@ d) {
        if (d is null) return false;
        const string n=d.GetName();
        return n==UnitHelpers::GetNavalDestroyerNameForSide("armada")
            || n==UnitHelpers::GetNavalDestroyerNameForSide("cortex")
            || n==UnitHelpers::GetNavalDestroyerNameForSide("legion")
            || n==UnitHelpers::GetNavalT2DestroyerNameForSide("armada")
            || n==UnitHelpers::GetNavalT2DestroyerNameForSide("cortex")
            || n==UnitHelpers::GetNavalT2DestroyerNameForSide("legion");
    }
    AIFloat3 RecoveryHome(CCircuitUnit@ unit) {
        if (unit is null) return Global::Map::StartPos;
        const AIFloat3 position=unit.GetPos(ai.frame);
        const int body=aiBattle.WaterBody(position,false);
        AIFloat3 best=Global::Map::StartPos;
        const AIFloat3 homeAnchor=best;
        float nearest=1e30f;
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (yard is null || yard.GetBuildProgress()<1 || !SeaEconomy::Yard(yard.circuitDef)
                || aiBattle.WaterBody(yard.GetPos(ai.frame),false)!=body) continue;
            const AIFloat3 at=yard.GetPos(ai.frame);
            const float distance=MapHelpers::SqDist(homeAnchor,at);
            if (distance<nearest) { nearest=distance; best=at; }
        }
        return best;
    }
    IUnitTask@ ConfigureCasualtyRecovery(CCircuitUnit@ unit,IUnitTask@ task,bool trackLosses=true) {
        if (task is null || unit is null) return task;
        const bool combatMember=SeaOperations::NativeSurfaceUnit(unit)
            || SeaSubmarines::Handles(unit.circuitDef);
        if (!combatMember) return task;
        if (!aiMilitaryMgr.SetSquadStaticDefencePolicy(task,
            Global::RoleSettings::Sea::StaticDefenceMinimumShips,
            Global::RoleSettings::Sea::StaticDefenceRangeMargin)) {
            GenericHelpers::LogUtil("[SEA][StaticDefence] policy failed unit="+unit.id
                +" def="+unit.circuitDef.GetName(),1);
        }
        if (!aiMilitaryMgr.SetSquadMinimumAttackShips(task,
            Global::RoleSettings::Sea::MinimumAttackShips)) {
            GenericHelpers::LogUtil("[SEA][AttackPack] policy failed unit="+unit.id,1);
        }
        if (Global::RoleSettings::Sea::FleetFormationColumns>0
            && !aiMilitaryMgr.SetSquadNavalFormation(task,
                Global::RoleSettings::Sea::FleetFormationColumns,
                Global::RoleSettings::Sea::FleetLaneSpacing,
                Global::RoleSettings::Sea::FleetRowSpacing,
                Global::RoleSettings::Sea::FleetLegLength)) {
            GenericHelpers::LogUtil("[SEA][Formation] policy failed unit="+unit.id,1);
        }
        if (!trackLosses || Global::RoleSettings::Sea::SquadCasualtyLossShare<=0.0f) return task;
        if (!aiMilitaryMgr.SetSquadCasualtyRecovery(task,RecoveryHome(unit),
            Global::RoleSettings::Sea::SquadCasualtyLossShare,
            Global::RoleSettings::Sea::SquadCasualtyOverfillShare,
            Global::RoleSettings::Sea::SquadCasualtyRegroupRadius,
            Global::RoleSettings::Sea::SquadCasualtyMoveSeconds,
            Global::RoleSettings::Sea::SquadCasualtyQuietSeconds)) {
            GenericHelpers::LogUtil("[SEA][Recovery] configuration failed unit="+unit.id
                +" def="+unit.circuitDef.GetName(),1);
        }
        if (Global::RoleSettings::Sea::SquadLargeFleetShips>0
            && Global::RoleSettings::Sea::SquadLargeFleetLossShare>0.0f
            && !aiMilitaryMgr.SetSquadLargeFleetRecovery(task,
                Global::RoleSettings::Sea::SquadLargeFleetShips,
                Global::RoleSettings::Sea::SquadLargeFleetLossShare)) {
            GenericHelpers::LogUtil("[SEA][Recovery] large-fleet policy failed unit="+unit.id
                +" def="+unit.circuitDef.GetName(),1);
        }
        return task;
    }
    IUnitTask@ ConfigureScout(IUnitTask@ task) {
        if (task is null) return task;
        if (!aiMilitaryMgr.SetScoutStaticAvoidance(task,
            Global::RoleSettings::Sea::RR04ScoutAvoidStaticDefences,
            Global::RoleSettings::Sea::ScoutStaticDefenceMargin)) {
            GenericHelpers::LogUtil("[SEA][Scout] static avoidance policy failed task",1);
        }
        return task;
    }
    IUnitTask@ GuardTarget(CCircuitUnit@ u, bool yard) {
        PruneGuards();
        dictionary assigned;
        for (uint i=0;i<guards.length();++i) {
            const string key=""+guards[i].target;
            assigned.set(key,DictIntOr(assigned,key)+1);
        }
        CCircuitUnit@ best=null;
        int bestCount=2147483647;
        int bestTier=-1;
        float bestDistance=1.0e30f;
        const AIFloat3 here=u.GetPos(ai.frame);
        array<Id>@ ids=ai.GetOwnedUnitIds();
        // O(U + G) per guard assignment, not a recurring army scan; G is the
        // live SEA guard count. IDs and tasks are revalidated on each ask.
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ candidate=ai.GetTeamUnit(ids[i]);
            if (candidate is null || candidate is u || candidate.GetBuildProgress()<1) continue;
            const CCircuitDef@ d=candidate.circuitDef;
            if (yard) {
                if (!UnitHelpers::IsT2Shipyard(d.GetName())) continue;
            } else {
                if (!d.IsMobile() || d.IsAbleToFly() || d.GetBuildSpeed()>0 || IsAA(d)
                    || IsAntiNuke(d) || SeaOperations::PatrolScout(d)
                    || !d.IsRoleAny(Unit::Role::RAIDER.mask | Unit::Role::RIOT.mask
                        | Unit::Role::ASSAULT.mask | Unit::Role::SKIRM.mask | Unit::Role::ARTY.mask
                        | Unit::Role::AS.mask | Unit::Role::AH.mask)) continue;
            }
            const AIFloat3 pos=candidate.GetPos(ai.frame);
            if (aiBattle.Height(pos)>=0 || !aiTerrainMgr.CanReachAt(u,pos,u.circuitDef.GetMaxRange())) continue;
            const int count=DictIntOr(assigned,""+candidate.id);
            const float distance=MapHelpers::SqDist(here,pos);
            const int tier=yard || IsDestroyer(d) ? 1 : 0;
            if (tier>bestTier || (tier==bestTier
                    && (count<bestCount || (count==bestCount && distance<bestDistance)))) {
                @best=candidate; bestCount=count; bestDistance=distance; bestTier=tier;
            }
        }
        if (!yard && best is null) {
            // A no-destroyer fallback keeps AA useful while a yard is still
            // filling the first packet, but destroyers always win above.
            for (uint i=0;i<ids.length();++i) {
                CCircuitUnit@ candidate=ai.GetTeamUnit(ids[i]);
                if (candidate is null || candidate is u || candidate.GetBuildProgress()<1) continue;
                const CCircuitDef@ d=candidate.circuitDef;
                if (!SeaOperations::NativeSurfaceUnit(candidate)
                    || SeaOperations::PatrolScout(d) || IsAA(d)) continue;
                const AIFloat3 pos=candidate.GetPos(ai.frame);
                if (aiBattle.Height(pos)>=0 || !aiTerrainMgr.CanReachAt(u,pos,u.circuitDef.GetMaxRange())) continue;
                const int count=DictIntOr(assigned,""+candidate.id);
                const float distance=MapHelpers::SqDist(here,pos);
                if (bestTier<0 || (count<bestCount
                        || (count==bestCount && distance<bestDistance))) {
                    @best=candidate; bestCount=count; bestDistance=distance; bestTier=0;
                }
            }
        }
        if (best is null) {
            GenericHelpers::LogUtil("[SEA][RR04Guard] no reachable "+(yard ? "yard" : "fleet")+" for "+u.id,2);
            return null;
        }
        SFightTask escort=TaskF::Guard(best);
        escort.persistent=true;
        IUnitTask@ task=aiMilitaryMgr.Enqueue(escort);
        if (task is null) {
            GenericHelpers::LogUtil("[SEA][RR04Guard] enqueue failed unit="+u.id+" target="+best.id,1);
            return null;
        }
        Guard@ guard=Guard(); guard.unit=u.id; guard.target=best.id; @guard.task=task;
        guards.insertLast(guard);
        GenericHelpers::LogUtil("[SEA][RR04Guard] unit="+u.id
            +" def="+u.circuitDef.GetName()+" target="+best.id
            +" targetDef="+best.circuitDef.GetName()+" yard="+(yard ? 1 : 0),1);
        return task;
    }
    IUnitTask@ Scout(CCircuitUnit@ unit) {
        const int released=releasing.find(unit.id);
        if (released>=0) {
            releasing.removeAt(uint(released));
            return ConfigureScout(aiMilitaryMgr.DefaultMakeTask(unit));
        }
        const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
        if (body<0) return ConfigureScout(aiMilitaryMgr.DefaultMakeTask(unit));
        Muster@ muster=null;
        for (uint i=0;i<musters.length();++i)
            if (musters[i].body==body) { @muster=musters[i]; break; }
        if (muster is null) {
            @muster=Muster(); muster.body=body; muster.started=ai.frame; musters.insertLast(muster);
        }
        if (muster.units.length()==0) muster.started=ai.frame;
        if (muster.units.find(unit.id)<0) muster.units.insertLast(unit.id);
        const int wanted=AiMax(1,Global::RoleSettings::Sea::RR04ScoutMusterSize);
        const bool timeout=ai.frame-muster.started>=Global::RoleSettings::Sea::RR04ScoutMusterSeconds*SECOND;
        if (int(muster.units.length())<wanted && !timeout) return null;
        for (uint i=0;i<muster.units.length();++i) {
            if (muster.units[i]==unit.id) continue;
            CCircuitUnit@ member=ai.GetTeamUnit(muster.units[i]);
            if (member is null) continue;
            IUnitTask@ releasedTask=ConfigureScout(aiMilitaryMgr.DefaultMakeTask(member));
            if (releasedTask !is null && aiMilitaryMgr.TransferUnit(member,releasedTask)) {
                const int pending=releasing.find(member.id);
                if (pending>=0) releasing.removeAt(uint(pending));
                continue;
            }
            if (releasedTask !is null && !releasedTask.IsDead()) releasedTask.Abort();
            if (releasing.find(member.id)<0) releasing.insertLast(member.id);
        }
        GenericHelpers::LogUtil("[SEA][RR04Scout] release body="+body+" ships="+muster.units.length()
            +" timeout="+(timeout ? 1 : 0),1);
        muster.units.resize(0);
        return ConfigureScout(aiMilitaryMgr.DefaultMakeTask(unit));
    }
    IUnitTask@ MakeTask(CCircuitUnit@ unit) {
        if (IsAntiNuke(unit.circuitDef)) {
            if (SeaProtection::ReleasedFromFlagship(unit.id)) {
                if (SeaProtection::ClaimMainFleetHandoff(unit.id))
                    GenericHelpers::LogUtil("[SEA][EscortHandoff] "
                        +unit.circuitDef.GetName()+" escort="+unit.id+" to main fleet",1);
                return GuardTarget(unit,false);
            }
            return GuardTarget(unit,true);
        }
        if (SeaOperations::Jammer(unit.circuitDef)) {
            if (SeaProtection::ReleasedFromFlagship(unit.id)
                && SeaProtection::ClaimMainFleetHandoff(unit.id))
                GenericHelpers::LogUtil("[SEA][EscortHandoff] "
                    +unit.circuitDef.GetName()+" escort="+unit.id+" to main fleet",1);
            return GuardTarget(unit,false);
        }
        if (SeaOperations::PatrolScout(unit.circuitDef)) return Scout(unit);
        if (SeaOperations::NativeSurfaceUnit(unit) || IsAA(unit.circuitDef)) {
            if (SeaProtection::ReleasedFromFlagship(unit.id)
                && SeaProtection::ClaimMainFleetHandoff(unit.id))
                GenericHelpers::LogUtil("[SEA][EscortHandoff] "
                    +unit.circuitDef.GetName()+" escort="+unit.id+" to main fleet",1);
            IUnitTask@ task=aiMilitaryMgr.Enqueue(
                TaskF::Defend(Task::FightType::ATTACK,aiMilitaryMgr.quota.attack));
            if (task !is null && aiMilitaryMgr.SetSquadSupportAsCombat(task,true)) {
                @task=ConfigureCasualtyRecovery(unit,task);
                if (!Global::RoleSettings::Sea::MainFleetCombatRetreat
                    && !aiMilitaryMgr.SetSquadCombatRetreat(task,false)) {
                    if (!task.IsDead()) task.Abort();
                    return null;
                }
                if (!aiMilitaryMgr.SetSquadAttackPermission(task,false)) {
                    if (!task.IsDead()) task.Abort();
                    return null;
                }
                if (!aiMilitaryMgr.SetNavalCombat(task,RecoveryHome(unit),
                    Global::RoleSettings::Sea::TaskForceRadius,
                    Global::RoleSettings::Sea::AlliedHarborDefenseRadius,true)) {
                    if (!task.IsDead()) task.Abort();
                    return null;
                }
                return task;
            }
            if (task !is null && !task.IsDead()) task.Abort();
            GenericHelpers::LogUtil("[SEA][RR04Combat] failed to create fleet squad unit="+unit.id,1);
            return null;
        }
        return ConfigureCasualtyRecovery(unit,aiMilitaryMgr.DefaultMakeTask(unit));
    }
}
