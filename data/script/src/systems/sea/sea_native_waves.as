// Finite native surface-wave admission. Script decides when one batch is
// strong enough; the CDefendTask gather and promoted CAttackTask own movement.
namespace SeaNativeWaves {
    class Wave {
        int body=-1, generation=0, started=0, releasedFrame=-1;
        float enemyMetal=0, urgentMetal=0, ownMetal=0, ownPower=0;
        float requiredMetal=0, requiredPower=0;
        int readyShips=0, reserveShips=0, minimumShips=0, stagingSince=-1;
        string reason="ship floor";
        AIFloat3 rally, harbor, focus;
        float focusRadius=0;
        array<int> readyIds, stagedIds;
        array<AIFloat3> reinforceRoute;
        uint reinforceStep=0;
        int reinforceRouteFrame=-1, reinforceAnchor=-1, rallyFrame=-100000;
        IUnitTask@ gather;
    }
    class Battle {
        int body=-1, generation=0, releasedFrame=-1, activeFrame=-1;
        int committedShips=0, minimumShips=0;
        float committedMetal=0, committedPower=0;
        int liveShips=0, healthyShips=0, repairingShips=0;
        int attackingShips=0, destroyedShips=0, departedShips=0;
        int pendingRemovedFrame=-1;
        AIFloat3 home, rally, focus;
        bool defending=false;
        string reason="";
        array<int> ids, pendingRemoved;
    }
    class Retry {
        float metal=0, power=0;
        int expires=0;
    }
    class ContactScope {
        AIFloat3 home=AIFloat3(-1,0,-1);
        AIFloat3 rally=AIFloat3(-1,0,-1);
        AIFloat3 fleet=AIFloat3(-1,0,-1);
    }
    class FocusPair {
        int team=-1, endpoint=-1;
        float length=1e30f;
    }
    dictionary waves, battles, enemyMetal, urgentMetal, generation, failureFloor;
    dictionary bodyFocus, bodyRadius, bodyFocusReady;
    dictionary retries;
    dictionary contactScopes;
    bool StrengthRetry() {
        return Global::RoleSettings::Sea::NativeSurfaceFailureStrengthRatio>0;
    }
    Retry@ CurrentRetry(int body) {
        Retry@ retry;
        const string key=""+body;
        if (!retries.get(key,@retry) || retry is null) return null;
        if (SeaMath::NativeSurfaceRetryActive(ai.frame,retry.expires)) return retry;
        retries.delete(key);
        GenericHelpers::LogUtil("[SEA][NativeWave] body="+body+" strength retry expired",1);
        return null;
    }
    void ClearEnemy() { enemyMetal.deleteAll(); urgentMetal.deleteAll(); }
    void SetEnemy(int body,float metal,float urgent) {
        enemyMetal.set(""+body,AiMax(0.0f,metal));
        urgentMetal.set(""+body,AiMax(0.0f,urgent));
    }
    float Enemy(int body) {
        float value=0;
        return enemyMetal.get(""+body,value) ? value : 0.0f;
    }
    float Urgent(int body) {
        float value=0;
        return urgentMetal.get(""+body,value) ? value : 0.0f;
    }
    int FailureFloor(int body) {
        if (StrengthRetry()) return 0;
        int value=0;
        if (!failureFloor.get(""+body,value)) return 0;
        return AiMax(0,value);
    }
    AIFloat3 Rally(CCircuitUnit@ unit,int body,AIFloat3 &out harbor) {
        AIFloat3 best=unit is null ? AIFloat3(-1,0,-1) : unit.GetPos(ai.frame);
        float nearest=1e30f;
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (yard is null || yard.GetBuildProgress()<1 || !SeaEconomy::Yard(yard.circuitDef)
                || aiBattle.WaterBody(yard.GetPos(ai.frame),false)!=body) continue;
            const AIFloat3 at=yard.GetPos(ai.frame);
            const float distance=MapHelpers::SqDist(at,Global::Map::StartPos);
            if (distance<nearest) { nearest=distance; best=at; }
        }
        harbor=best;
        AIFloat3 focus; float radius=0;
        if (!AssignedFocus(body,focus,radius) || best.x<0 || focus.x<0) return best;
        array<AIFloat3>@ route=aiBattle.GetTerrainRoute(best,focus,5,10,1,3,1000000);
        if (route.length()<2) return best;
        const float desired=AiMax(0.05f,AiMin(.5f,
            Global::RoleSettings::Sea::NativeSurfaceRallyFraction));
        const AIFloat3 candidate=RoutePoint(route,desired);
        AIFloat3 rally=candidate;
        if (SeaSquads::RallyForBody(body,route,
            unit is null ? best : unit.GetPos(ai.frame),candidate,rally,true))
            return rally;
        return aiBattle.WaterBody(candidate,false)==body
            && SeaSquads::CheckpointSafe(body,candidate) ? candidate : best;
    }
    float RouteLength(const array<AIFloat3>& in route) {
        float length=0;
        for (uint i=1;i<route.length();++i)
            length+=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
        return length;
    }
    AIFloat3 RoutePoint(const array<AIFloat3>& in route,float fraction) {
        if (route.length()==0) return AIFloat3(-1,0,-1);
        const float wanted=RouteLength(route)
            *AiMax(0.0f,AiMin(1.0f,fraction));
        float travelled=0;
        for (uint i=1;i<route.length();++i) {
            const float length=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
            if (travelled+length>=wanted && length>0)
                return route[i-1]+(route[i]-route[i-1])*((wanted-travelled)/length);
            travelled+=length;
        }
        return route[route.length()-1];
    }
    bool AssignedFocus(int body,AIFloat3 &out focus,float &out radius) {
        focus=AIFloat3(-1,0,-1); radius=0;
        const string key=""+body;
        if (bodyFocusReady.exists(key)) {
            bodyFocus.get(key,focus); bodyRadius.get(key,radius); return focus.x>=0;
        }
        array<AIFloat3> dedicated; int selected=-1;
        if (SeaSquads::DedicatedAssignment(body,focus,dedicated,selected)) {
            float nearestOther=1e30f;
            for (uint i=0;i<dedicated.length();++i) if (int(i)!=selected)
                nearestOther=AiMin(nearestOther,sqrt(MapHelpers::SqDist(focus,dedicated[i])));
            radius=nearestOther<1e29f
                ? AiMin(nearestOther*.5f,Global::RoleSettings::Sea::FleetLaneCorridor) : 0;
            bodyFocus.set(key,focus); bodyRadius.set(key,radius); bodyFocusReady.set(key,true);
            GenericHelpers::LogUtil("[SEA][NativeWaveFocus] team="+ai.teamId+" body="+body
                +" focus="+int(focus.x)+","+int(focus.z)+" radius="+int(radius)+" dedicated=1",1);
            return true;
        }
        array<Team::Roster::Entry@>@ allies=Team::Roster::WithRole(AiRole::SEA);
        bool self=false;
        for (uint i=0;i<allies.length();++i) if (allies[i].teamId==ai.teamId) { self=true; break; }
        if (!self) {
            Team::Roster::Entry@ me=Team::Roster::Entry();
            me.teamId=ai.teamId; me.role=AiRole::SEA; me.startPos=Global::Map::StartPos;
            allies.insertLast(me);
        }
        array<AIFloat3> endpoints;
        array<AIFloat3>@ enemyStarts=Lanes::EnemyStarts();
        for (uint i=0;i<enemyStarts.length();++i) {
            if (!SeaSquads::EnemySeaStart(enemyStarts[i])) continue;
            const AIFloat3 water=SeaSquads::EnemyWater(body,enemyStarts[i]);
            if (water.x>=0) endpoints.insertLast(water);
        }
        if (endpoints.length()==0) return false;
        array<FocusPair@> candidates;
        array<int> allyTeams;
        array<AIFloat3> allyWater;
        for (uint ally=0;ally<allies.length();++ally) {
            const AIFloat3 from=SeaSquads::EnemyWater(body,allies[ally].startPos);
            if (from.x<0) continue;
            allyTeams.insertLast(allies[ally].teamId); allyWater.insertLast(from);
            for (uint endpoint=0;endpoint<endpoints.length();++endpoint) {
                array<AIFloat3>@ route=aiBattle.GetTerrainRoute(from,endpoints[endpoint],5,10,1,3,1000000);
                FocusPair@ pair=FocusPair();
                pair.team=allies[ally].teamId; pair.endpoint=int(endpoint);
                pair.length=route.length()>1 ? RouteLength(route) : 1e30f;
                uint insert=0;
                while (insert<candidates.length()
                    && (candidates[insert].length<pair.length
                        || (candidates[insert].length==pair.length
                            && candidates[insert].team<=pair.team))) ++insert;
                candidates.insertAt(insert,pair);
            }
        }
        dictionary assignedTeam,assignedEndpoint;
        if (allyTeams.length()==2 && endpoints.length()>=2) {
            float best=1e30f;
            int best0=-1,best1=-1;
            for (uint e0=0;e0<endpoints.length();++e0) for (uint e1=0;e1<endpoints.length();++e1) {
                if (e0==e1) continue;
                float c0=1e30f,c1=1e30f;
                for (uint p=0;p<candidates.length();++p) {
                    FocusPair@ pair=candidates[p];
                    if (pair.team==allyTeams[0] && pair.endpoint==int(e0)) c0=pair.length;
                    if (pair.team==allyTeams[1] && pair.endpoint==int(e1)) c1=pair.length;
                }
                const float cost=c0+c1;
                if (cost<best || (cost==best && (best0<0 || (e0<uint(best0))))) {
                    best=cost; best0=int(e0); best1=int(e1);
                }
            }
            if (best<1e29f) {
                assignedTeam.set(""+allyTeams[0],best0); assignedEndpoint.set(""+best0,allyTeams[0]);
                assignedTeam.set(""+allyTeams[1],best1); assignedEndpoint.set(""+best1,allyTeams[1]);
            }
        }
        if (assignedTeam.getSize()==0) {
            for (uint i=0;i<candidates.length();++i) {
                FocusPair@ pair=candidates[i];
                if (assignedTeam.exists(""+pair.team) || assignedEndpoint.exists(""+pair.endpoint)) continue;
                assignedTeam.set(""+pair.team,pair.endpoint);
                assignedEndpoint.set(""+pair.endpoint,pair.team);
            }
        }
        int assignedSelection=-1;
        assignedTeam.get(""+ai.teamId,assignedSelection);
        if (assignedSelection<0) {
            float nearest=1e30f;
            for (uint i=0;i<endpoints.length();++i) {
                const float distance=MapHelpers::SqDist(Global::Map::StartPos,endpoints[i]);
                if (distance<nearest) { nearest=distance; assignedSelection=int(i); }
            }
        }
        if (assignedSelection<0) return false;
        focus=endpoints[uint(assignedSelection)];
        float nearestOther=1e30f;
        for (uint i=0;i<endpoints.length();++i) if (int(i)!=assignedSelection)
            nearestOther=AiMin(nearestOther,sqrt(MapHelpers::SqDist(focus,endpoints[i])));
        radius=nearestOther<1e29f
            ? AiMin(nearestOther*.5f,Global::RoleSettings::Sea::FleetLaneCorridor) : 0;
        bodyFocus.set(key,focus); bodyRadius.set(key,radius); bodyFocusReady.set(key,true);
        GenericHelpers::LogUtil("[SEA][NativeWaveFocus] team="+ai.teamId+" body="+body
            +" focus="+int(focus.x)+","+int(focus.z)+" radius="+int(radius),1);
        return true;
    }
    void UpdateContactScopes() {
        if (!Global::RoleSettings::Sea::NativeSurfaceLocalThreats) return;
        contactScopes.deleteAll();
        array<string>@ keys=waves.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Wave@ wave;
            if (!waves.get(keys[i],@wave) || wave is null || wave.gather is null || wave.gather.IsDead()) continue;
            ContactScope@ scope=ContactScope();
            scope.home=wave.harbor; scope.rally=wave.rally;
            contactScopes.set(keys[i],@scope);
        }
        keys=battles.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Battle@ battle;
            if (!battles.get(keys[i],@battle) || battle is null) continue;
            ContactScope@ scope;
            if (!contactScopes.get(keys[i],@scope) || scope is null) {
                @scope=ContactScope(); scope.home=battle.home;
                contactScopes.set(keys[i],@scope);
            }
            // One live anchor per body, not a contact-by-friendly-unit scan.
            // Reacquire here so destruction/repair does not stale the anchor.
            for (uint j=0;j<battle.ids.length();++j) {
                CCircuitUnit@ unit=ai.GetTeamUnit(battle.ids[j]);
                IFighterTask@ task=unit is null ? null : cast<IFighterTask>(unit.task);
                if (task is null || task.GetFightType()!=int(Task::FightType::ATTACK)) continue;
                scope.fleet=unit.GetPos(ai.frame); break;
            }
        }
    }
    bool OwnsContact(int body,const AIFloat3 &in point,bool urgent=false) {
        if (Global::RoleSettings::Sea::NativeSurfaceLocalThreats) {
            if (body<0 || point.x<0) return false;
            if (urgent) return true;
            ContactScope@ scope;
            if (!contactScopes.get(""+body,@scope) || scope is null) return false;
            const float local=Global::RoleSettings::Sea::TaskForceRadius;
            const float home=Global::RoleSettings::Sea::AlliedHarborDefenseRadius;
            return (scope.home.x>=0 && MapHelpers::SqDist(point,scope.home)<=home*home)
                || (scope.rally.x>=0 && MapHelpers::SqDist(point,scope.rally)<=local*local)
                || (scope.fleet.x>=0 && MapHelpers::SqDist(point,scope.fleet)<=local*local);
        }
        AIFloat3 focus; float radius=0;
        return !AssignedFocus(body,focus,radius) || radius<=0
            || MapHelpers::SqDist(point,focus)<=radius*radius;
    }
    Wave@ NewWave(CCircuitUnit@ unit,int body) {
        Wave@ wave=Wave();
        wave.body=body; wave.started=ai.frame; wave.rally=Rally(unit,body,wave.harbor);
        AssignedFocus(body,wave.focus,wave.focusRadius);
        int serial=0; generation.get(""+body,serial); wave.generation=serial+1;
        generation.set(""+body,wave.generation);
        const int deadline=ai.frame+24*60*60*SECOND;
        @wave.gather=aiMilitaryMgr.EnqueueGather(
            TaskF::Defend(Task::FightType::ATTACK,1.0e9f),wave.rally,deadline);
        if (wave.gather is null) return null;
        if (wave.focus.x>=0
            && !aiMilitaryMgr.SetGatherFocus(wave.gather,wave.focus,wave.focusRadius)) {
            wave.gather.Abort(); return null;
        }
        if (!ConfigureGather(wave,false)) { wave.gather.Abort(); return null; }
        waves.set(""+body,@wave);
        GenericHelpers::LogUtil("[SEA][NativeWave] team="+ai.teamId+" body="+body
            +" wave="+wave.generation+" harbor="+int(wave.harbor.x)+","+int(wave.harbor.z)
            +" gather="+int(wave.rally.x)+","+int(wave.rally.z)
            +" fraction="+Global::RoleSettings::Sea::NativeSurfaceRallyFraction,1);
        return wave;
    }
    bool Enabled(CCircuitUnit@ unit) {
        return Global::RoleSettings::Sea::NativeSurfaceCombat
            && Global::RoleSettings::Sea::NativeSurfaceMetalWaves
            && SeaOperations::NativeSurfaceUnit(unit);
    }
    bool ConfigureGather(Wave@ wave,bool urgent) {
        if (!Global::RoleSettings::Sea::NativeSurfaceLocalThreats) return true;
        if (aiMilitaryMgr.SetNavalCombat(wave.gather,wave.harbor,
            Global::RoleSettings::Sea::FleetLaneCorridor,
            Global::RoleSettings::Sea::AlliedHarborDefenseRadius,urgent)) return true;
        GenericHelpers::LogUtil("[SEA][NativeWave] naval combat context failed body="+wave.body,1);
        return false;
    }
    IUnitTask@ MilitaryTask(CCircuitUnit@ unit) {
        if (!Enabled(unit)) return null;
        const AIFloat3 position=unit.GetPos(ai.frame);
        const int body=aiBattle.WaterBody(position,false);
        if (body<0) return null;
        Wave@ wave;
        if (!waves.get(""+body,@wave) || wave is null || wave.gather is null || wave.gather.IsDead()) {
            @wave=NewWave(unit,body);
        }
        return wave is null ? null : wave.gather;
    }
    bool SameSelection(const array<int>& in a,const array<int>& in b) {
        if (a.length()!=b.length()) return false;
        for (uint i=0;i<a.length();++i) if (a[i]!=b[i]) return false;
        return true;
    }
    void SelectReady(Wave@ wave,const array<int>& in candidates) {
        wave.readyIds.resize(0); wave.reserveShips=0;
        const int maximum=SeaMath::NativeSurfaceWaveReleaseSize(int(candidates.length()),
            Global::RoleSettings::Sea::NativeSurfaceWaveMaximumShips);
        dictionary selectedCounts, selected;
        // Keep a live capital/flagship in the selected force first. Escorts are
        // outside NativeSurfaceUnit and therefore remain on persistent guard.
        for (uint i=0;i<candidates.length() && wave.readyIds.length()<uint(maximum);++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(candidates[i]);
            if (unit is null || !SeaProtection::Flagship(unit.circuitDef)) continue;
            const string definition=""+unit.circuitDef.id;
            int count=0; selectedCounts.get(definition,count); selectedCounts.set(definition,count+1);
            selected.set(""+unit.id,true); wave.readyIds.insertLast(unit.id);
            break;
        }
        // Round-robin by definition count. This is O(N * maximum) only at
        // admission and preserves a mixed fleet without a global unit scan.
        while (wave.readyIds.length()<uint(maximum)) {
            int bestId=-1, bestCount=1000000, bestCost=-1;
            string bestDefinition;
            for (uint i=0;i<candidates.length();++i) {
                if (selected.exists(""+candidates[i])) continue;
                CCircuitUnit@ unit=ai.GetTeamUnit(candidates[i]);
                if (unit is null) continue;
                const string definition=""+unit.circuitDef.id;
                int count=0; selectedCounts.get(definition,count);
                const int cost=int(unit.circuitDef.costM);
                if (count<bestCount || (count==bestCount && (cost>bestCost
                    || (cost==bestCost && (bestId<0 || unit.id<bestId))))) {
                    bestId=unit.id; bestCount=count; bestCost=cost; bestDefinition=definition;
                }
            }
            if (bestId<0) break;
            selected.set(""+bestId,true); wave.readyIds.insertLast(bestId);
            int count=0; selectedCounts.get(bestDefinition,count);
            selectedCounts.set(bestDefinition,count+1);
        }
        wave.readyIds.sortAsc();
        wave.reserveShips=int(candidates.length()-wave.readyIds.length());
        MeasureReady(wave);
    }
    void MeasureReady(Wave@ wave) {
        wave.readyShips=int(wave.readyIds.length()); wave.ownMetal=0; wave.ownPower=0;
        for (uint i=0;i<wave.readyIds.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(wave.readyIds[i]);
            if (unit is null) continue;
            wave.ownMetal+=unit.circuitDef.costM*unit.GetHealthPercent();
            wave.ownPower+=unit.circuitDef.power*unit.GetHealthPercent();
        }
    }
    void Ready(Wave@ wave,bool capture=false) {
        if (wave is null || wave.gather is null || wave.gather.IsDead()) return;
        wave.readyShips=0; wave.ownMetal=0; wave.ownPower=0;
        array<int> candidates;
        array<CCircuitUnit@>@ members=wave.gather.GetUnits();
        SeaDebug::Decision@ trace;
        if (capture && SeaDebug::Active()) {
            array<int> empty;
            @trace=SeaDebug::Begin("wave-"+wave.body,"native wave admission",wave.rally,empty);
        }
        for (uint i=0;i<members.length();++i) {
            CCircuitUnit@ unit=members[i];
            SeaDebug::Candidate@ row;
            if (trace !is null && unit !is null) {
                trace.members.insertLast(unit.id);
                @row=SeaDebug::Add(trace,unit.id,ai.teamId,unit.GetPos(ai.frame),unit.circuitDef.costM,"hull");
            }
            if (unit is null || unit.task !is wave.gather
                || unit.GetBuildProgress()<1
                || unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth) {
                SeaDebug::Reject(row,"excluded: task, build progress or repair health");
                continue;
            }
            candidates.insertLast(unit.id);
        }
        candidates.sortAsc();
        // Freeze an admitted batch, not its mutable health or task eligibility.
        // New arrivals used to reset every 30-second hold (arrival-staging case).
        bool retained=StrengthRetry() && wave.stagingSince>=0 && wave.stagedIds.length()>0;
        if (retained) {
            for (uint i=0;i<wave.stagedIds.length();++i)
                if (candidates.find(wave.stagedIds[i])<0) { retained=false; break; }
        }
        if (retained) {
            wave.readyIds=wave.stagedIds;
            wave.reserveShips=int(candidates.length()-wave.readyIds.length());
            MeasureReady(wave);
        } else {
            SelectReady(wave,candidates);
        }
        if (trace !is null) {
            for (uint i=0;i<trace.candidateCount;++i) {
                SeaDebug::Candidate@ row=trace.candidates[i];
                if (candidates.find(row.id)<0) continue;
                row.reason=wave.readyIds.find(row.id)>=0 ? "selected for wave" : "ready reserve; selection cap";
            }
        }
    }
    Battle@ ActiveBattle(int body) {
        Battle@ battle;
        return battles.get(""+body,@battle) && battle !is null ? battle : null;
    }
    void Reinforce(Wave@ wave,Battle@ battle,SeaDebug::Decision@ trace) {
        wave.stagingSince=-1; wave.stagedIds.resize(0);
        wave.reason="reinforcement";
        if (trace !is null) trace.reason="reinforcement: waiting for a safe rendezvous";
        if (wave.readyIds.length()==0) return;
        CCircuitUnit@ first=ai.GetTeamUnit(wave.readyIds[0]);
        if (first is null) return;
        const AIFloat3 from=first.GetPos(ai.frame);
        CCircuitUnit@ anchor=null;
        float nearest=1e30f;
        // Only this body's recorded fleet, not a global friendly-unit scan.
        // Reacquire IDs and the current task on every transfer; tasks can merge.
        for (uint i=0;i<battle.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(battle.ids[i]);
            if (unit is null || !Enabled(unit)
                || unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=wave.body) continue;
            IFighterTask@ task=cast<IFighterTask>(unit.task);
            if (task is null || task.IsDead() || task.GetFightType()!=int(Task::FightType::ATTACK)) continue;
            const float distance=MapHelpers::SqDist(from,unit.GetPos(ai.frame));
            if (distance<nearest) { nearest=distance; @anchor=unit; }
        }
        if (anchor is null) {
            if (trace !is null) trace.reason="reinforcement: no healthy active fleet anchor";
            return;
        }
        const float radius=AiMax(96.0f,Global::RoleSettings::Sea::NativeSurfaceReinforceRadius);
        const float safe=Global::RoleSettings::Sea::SquadSafeThreat;
        const AIFloat3 at=anchor.GetPos(ai.frame);
        const int anchorId=anchor.id;
        if (trace !is null) trace.metrics+=";reinforce_anchor="+anchorId+";reinforce_radius="+radius;
        int joined=0;
        for (uint i=0;i<wave.readyIds.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(wave.readyIds[i]);
            if (unit is null || unit.task !is wave.gather
                || unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth) continue;
            const AIFloat3 point=unit.GetPos(ai.frame);
            if (MapHelpers::SqDist(point,at)>radius*radius
                || aiBattle.SurfThreat(point)>safe
                || !aiTerrainMgr.CanMoveTo(unit,at)) continue;
            @anchor=ai.GetTeamUnit(anchorId);
            if (anchor is null) break;
            IUnitTask@ task=anchor.task;
            IFighterTask@ fighter=cast<IFighterTask>(task);
            if (fighter is null || task.IsDead() || fighter.GetFightType()!=int(Task::FightType::ATTACK)) break;
            const float health=unit.GetHealthPercent();
            const int id=unit.id;
            const float metal=unit.circuitDef.costM*health, power=unit.circuitDef.power*health;
            const string name=unit.circuitDef.GetName();
            if (!aiMilitaryMgr.TransferUnit(unit,task)) {
                GenericHelpers::LogUtil("[SEA][NativeReinforce] transfer failed unit="+id,1);
                continue;
            }
            @unit=ai.GetTeamUnit(id);
            if (unit is null || unit.task !is task) {
                GenericHelpers::LogUtil("[SEA][NativeReinforce] transfer ownership changed unit="+id,1);
                continue;
            }
            if (battle.ids.find(id)<0) {
                battle.ids.insertLast(id); ++battle.committedShips;
                battle.committedMetal+=metal;
                battle.committedPower+=power;
            }
            ++joined;
            GenericHelpers::LogUtil("[SEA][NativeReinforce] body="+wave.body+" joined unit="+id
                +" def="+name+" anchor="+anchorId
                +" distance="+int(sqrt(MapHelpers::SqDist(point,at))),1);
        }
        if (joined>0) {
            if (trace !is null) trace.reason="reinforcement: joined active native fleet";
            wave.reinforceRoute.resize(0); wave.reinforceRouteFrame=-1;
            return;
        }
        // One threat-aware route per body per interval, reused between checks.
        // Advance only after all selected hulls reach the current waypoint.
        bool arrived=true;
        for (uint i=0;i<wave.readyIds.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(wave.readyIds[i]);
            if (unit !is null && unit.task is wave.gather
                && MapHelpers::SqDist(unit.GetPos(ai.frame),wave.rally)>192.0f*192.0f) {
                arrived=false; break;
            }
        }
        if (!arrived) return;
        const int interval=AiMax(1,Global::RoleSettings::Sea::NativeSurfaceReinforceRouteSeconds)*SECOND;
        if (wave.reinforceRouteFrame<0 || ai.frame-wave.reinforceRouteFrame>=interval) {
            wave.reinforceRouteFrame=ai.frame; wave.reinforceAnchor=anchorId;
            const float distance=sqrt(MapHelpers::SqDist(wave.rally,at));
            const AIFloat3 rendezvous=at+(wave.rally-at)*(radius*.75f/AiMax(radius,distance));
            wave.reinforceRoute=aiBattle.GetTerrainRoute(wave.rally,rendezvous,5,10,1,3,safe);
            wave.reinforceStep=0;
            GenericHelpers::LogUtil("[SEA][NativeReinforce] body="+wave.body+" route="
                +(wave.reinforceRoute.length()>1 ? "safe" : "blocked")+" anchor="+anchorId
                +" ships="+wave.readyIds.length()+" from="+int(wave.rally.x)+","+int(wave.rally.z)
                +" rendezvous="+int(rendezvous.x)+","+int(rendezvous.z),1);
        }
        if (wave.reinforceRoute.length()<2) {
            if (trace !is null) trace.reason="reinforcement: no threat-safe water route";
            return;
        }
        const uint next=wave.reinforceStep+1;
        if (next>=wave.reinforceRoute.length()) return;
        const AIFloat3 point=wave.reinforceRoute[next];
        if (aiBattle.SurfThreat(point)>safe || aiBattle.WaterBody(point,false)!=wave.body) {
            wave.reinforceRoute.resize(0);
            if (trace !is null) trace.reason="reinforcement: route became unsafe";
            return;
        }
        for (uint i=0;i<wave.readyIds.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(wave.readyIds[i]);
            if (unit !is null && unit.task is wave.gather && !aiTerrainMgr.CanMoveTo(unit,point)) {
                if (trace !is null) trace.reason="reinforcement: waypoint unreachable for selected hull";
                return;
            }
        }
        if (!aiMilitaryMgr.SetGatherPosition(wave.gather,point)) {
            GenericHelpers::LogUtil("[SEA][NativeReinforce] rally update failed body="+wave.body,1);
            return;
        }
        wave.rally=point; wave.reinforceStep=next;
        if (trace !is null) trace.reason="reinforcement: travelling on threat-safe water route";
    }
    void RecordRelease(Wave@ wave) {
        Battle@ battle=ActiveBattle(wave.body);
        if (battle is null) {
            @battle=Battle();
            battle.body=wave.body;
            battles.set(""+wave.body,@battle);
        }
        battle.generation=wave.generation;
        battle.releasedFrame=wave.releasedFrame;
        battle.activeFrame=wave.releasedFrame;
        battle.minimumShips=AiMax(battle.minimumShips,wave.minimumShips);
        battle.reason=wave.reason;
        battle.home=wave.harbor; battle.rally=wave.rally; battle.focus=wave.focus;
        battle.defending=wave.reason=="home defense";
        battle.committedShips+=wave.readyShips;
        battle.committedMetal+=wave.ownMetal;
        battle.committedPower+=wave.ownPower;
        for (uint i=0;i<wave.readyIds.length();++i) {
            if (battle.ids.find(wave.readyIds[i])<0) battle.ids.insertLast(wave.readyIds[i]);
        }
    }
    bool Release(Wave@ wave) {
        if (wave is null || wave.gather is null || wave.gather.IsDead()) return false;
        Ready(wave,true);
        const bool urgent=wave.urgentMetal>0;
        const int contactMinimum=SeaMath::NativeSurfaceWaveMinimum(wave.readyShips,
            Global::RoleSettings::Sea::NativeSurfaceWaveMinShips,wave.enemyMetal,
            Global::RoleSettings::Sea::NativeSurfaceSmallContactMetal,
            Global::RoleSettings::Sea::NativeSurfaceSmallContactMinShips,
            urgent,Global::RoleSettings::Sea::NativeSurfaceUrgentMinShips);
        // Legacy count floors remain separate from the opt-in strength retry.
        wave.minimumShips=SeaMath::NativeSurfaceOffensiveMinimum(
            contactMinimum,FailureFloor(wave.body));
        const float normalMetal=urgent
            ? wave.urgentMetal*Global::RoleSettings::Sea::NativeSurfaceUrgentHomeMetal
            : wave.enemyMetal*Global::RoleSettings::Sea::NativeSurfaceEnemyMetalRatio;
        const float normalPower=urgent ? 0.0f
            : Global::RoleSettings::Sea::NativeSurfaceWaveMinPower;
        Retry@ retry=CurrentRetry(wave.body);
        const float requiredMetal=SeaMath::NativeSurfaceRetryRequirement(normalMetal,
            retry is null ? 0 : retry.metal,Global::RoleSettings::Sea::NativeSurfaceFailureStrengthRatio,
            retry !is null,urgent);
        const float requiredPower=SeaMath::NativeSurfaceRetryRequirement(normalPower,
            retry is null ? 0 : retry.power,Global::RoleSettings::Sea::NativeSurfaceFailureStrengthRatio,
            retry !is null,urgent);
        wave.requiredMetal=requiredMetal; wave.requiredPower=requiredPower;
        SeaDebug::Decision@ trace;
        if (SeaDebug::Active()) @trace=SeaDebug::Get("wave-"+wave.body);
        if (trace !is null) {
            trace.metrics="body="+wave.body+";generation="+wave.generation
                +";ships="+wave.readyShips+";minimum_ships="+wave.minimumShips
                +";reserve="+wave.reserveShips+";own_metal="+SeaDebug::Number(wave.ownMetal)+";enemy_metal="+SeaDebug::Number(wave.enemyMetal)
                +";urgent_metal="+SeaDebug::Number(wave.urgentMetal)+";required_metal="+SeaDebug::Number(requiredMetal)
                +";own_power="+SeaDebug::Number(wave.ownPower)+";required_power="+SeaDebug::Number(requiredPower)
                +";failure_floor="+FailureFloor(wave.body)
                +";retry_metal="+(retry is null ? 0 : retry.metal)
                +";retry_power="+(retry is null ? 0 : retry.power)
                +";retry_expires_frame="+(retry is null ? 0 : retry.expires)
                +";selected_ids="+SeaDebug::Ids(wave.readyIds)
                +";wave_age_seconds="+((ai.frame-wave.started)/SECOND)
                +";timeout_seconds="+Global::RoleSettings::Sea::NativeSurfaceWaveTimeoutSeconds
                +";allied_metal_credited=0;focus_x="+SeaDebug::Number(wave.focus.x)+";focus_z="+SeaDebug::Number(wave.focus.z)
                +";focus_radius="+SeaDebug::Number(wave.focusRadius);
            array<string>@ contacts=SeaCombat::enemyContacts.getKeys();
            for (uint i=0;i<contacts.length();++i) {
                SeaCombat::EnemyContact@ contact;
                if (!SeaCombat::enemyContacts.get(contacts[i],@contact) || contact is null) continue;
                SeaDebug::Candidate@ row=SeaDebug::Add(trace,int(parseInt(contacts[i])),
                    contact.owner,contact.position,contact.metal,"enemy admission");
                row.frame=contact.seen;
                row.metrics="body="+contact.body+";age_seconds="+((ai.frame-contact.seen)/SECOND)
                    +";urgent="+contact.urgent;
                row.reason=contact.body!=wave.body ? "different water body"
                    : contact.nativeIncluded ? (Global::RoleSettings::Sea::NativeSurfaceLocalThreats
                        ? "counted in local enemy metal" : "counted in sector enemy metal")
                    : Global::RoleSettings::Sea::NativeSurfaceLocalThreats
                        ? "outside local combat scope" : "outside assigned sector";
            }
        }
        bool release=urgent
            ? wave.readyShips>=wave.minimumShips && wave.ownMetal>=requiredMetal
            : wave.enemyMetal>0 && SeaMath::NativeSurfaceWaveReady(wave.readyShips,
                wave.ownMetal,wave.enemyMetal,wave.minimumShips,
                Global::RoleSettings::Sea::NativeSurfaceEnemyMetalRatio)
                && wave.ownMetal>=requiredMetal
                && SeaMath::NativeSurfaceWavePowerReady(wave.ownPower,requiredPower);
        if (release) wave.reason=urgent ? "home defense" : (wave.enemyMetal
            <=Global::RoleSettings::Sea::NativeSurfaceSmallContactMetal
                ? "small contact" : "metal parity");
        else if (SeaMath::NativeSurfaceWaveTimeout((ai.frame-wave.started)/SECOND,
            Global::RoleSettings::Sea::NativeSurfaceWaveTimeoutSeconds,
            wave.readyShips,wave.minimumShips,wave.enemyMetal)
            && wave.ownMetal>=requiredMetal
            && SeaMath::NativeSurfaceWavePowerReady(wave.ownPower,requiredPower)) {
            release=true; wave.reason="muster timeout";
        }
        Battle@ active=ActiveBattle(wave.body);
        if (active !is null && active.ids.length()>0) {
            if (Global::RoleSettings::Sea::NativeSurfaceReinforcements) {
                Reinforce(wave,active,trace);
                return false;
            }
            wave.stagingSince=-1; wave.stagedIds.resize(0);
            wave.reason="reserve";
            if (trace !is null) trace.reason="reserve: active wave blocks release";
            return false;
        }
        if (wave.reinforceAnchor>=0) {
            CCircuitUnit@ unit=wave.readyIds.length()>0 ? ai.GetTeamUnit(wave.readyIds[0]) : null;
            const AIFloat3 rally=Rally(unit,wave.body,wave.harbor);
            if (!aiMilitaryMgr.SetGatherPosition(wave.gather,rally)) {
                GenericHelpers::LogUtil("[SEA][NativeReinforce] reset rally failed body="+wave.body,1);
                return false;
            }
            wave.rally=rally; wave.reinforceAnchor=-1; wave.reinforceRouteFrame=-1;
            wave.reinforceRoute.resize(0);
        }
        if (!release) {
            wave.stagingSince=-1; wave.stagedIds.resize(0);
            if (wave.readyShips<wave.minimumShips) wave.reason="ship floor";
            else if (!urgent && wave.ownPower<requiredPower) wave.reason="power floor";
            else wave.reason="metal floor";
            if (trace !is null) trace.reason=wave.reason;
            return false;
        }
        if (!urgent) {
            if (wave.stagingSince<0 || !SameSelection(wave.readyIds,wave.stagedIds)) {
                wave.stagingSince=ai.frame;
                wave.stagedIds=wave.readyIds;
                wave.reason="staging";
                if (trace !is null) trace.reason="staging: selection started or changed";
                return false;
            }
            const int staged=(ai.frame-wave.stagingSince)/SECOND;
            const int requiredHold=SeaMath::NativeSurfaceStagingHold(
                wave.ownMetal,requiredMetal,wave.ownPower,requiredPower,
                Global::RoleSettings::Sea::NativeSurfaceWaveStagingMinimumSeconds,
                Global::RoleSettings::Sea::NativeSurfaceWaveStagingMaximumSeconds);
            if (trace !is null) trace.metrics+=";staged_seconds="+staged+";required_hold_seconds="+requiredHold;
            if (staged<requiredHold) {
                wave.reason="staging";
                if (trace !is null) trace.reason="staging: holding selected wave";
                return false;
            }
        }
        if (!ConfigureGather(wave,urgent)) return false;
        if (!aiMilitaryMgr.ReleaseGather(wave.gather,wave.readyIds)) {
            if (trace !is null) trace.reason="promotion failed";
            return false;
        }
        if (trace !is null) trace.reason="released: "+wave.reason;
        wave.releasedFrame=ai.frame;
        RecordRelease(wave);
        GenericHelpers::LogUtil("[SEA][NativeWave] team="+ai.teamId+" body="+wave.body
            +" wave="+wave.generation+" release="+wave.reason
            +" ships="+wave.readyShips+"/"+wave.minimumShips
            +" metal="+int(wave.ownMetal)+" required="+int(requiredMetal)
            +" enemy="+int(wave.enemyMetal)+" urgent="+int(wave.urgentMetal)
            +" power="+int(wave.ownPower)+"/"+int(requiredPower)
            +" reserve="+wave.reserveShips
            +" staged="+AiMax(0,(urgent ? 0 : (ai.frame-wave.stagingSince)/SECOND)),1);
        if (wave.gather is null || wave.gather.IsDead()) waves.delete(""+wave.body);
        else {
            int serial=0; generation.get(""+wave.body,serial);
            wave.generation=serial+1; generation.set(""+wave.body,wave.generation);
            wave.started=ai.frame; wave.releasedFrame=-1; wave.stagingSince=-1;
            wave.stagedIds.resize(0);
        }
        return true;
    }
    int ObserveBattle(Battle@ battle) {
        if (battle is null) return 0;
        // MilitaryRemoved runs before AiUnitDestroyed in the same callback.
        // Keep pending IDs until destruction has had its chance to classify them.
        // A reentrant same-frame observation must not consume that identity.
        if (ai.frame>battle.pendingRemovedFrame) {
            for (uint i=0;i<battle.pendingRemoved.length();++i) {
                const int index=battle.ids.find(battle.pendingRemoved[i]);
                if (index>=0) { battle.ids.removeAt(index); ++battle.departedShips; }
            }
            battle.pendingRemoved.resize(0);
        }
        battle.liveShips=0; battle.healthyShips=0; battle.repairingShips=0; battle.attackingShips=0;
        for (int i=int(battle.ids.length())-1;i>=0;--i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(battle.ids[i]);
            if (unit is null) {
                if (battle.pendingRemoved.find(battle.ids[i])>=0) continue;
                battle.ids.removeAt(i); ++battle.departedShips;
                continue;
            }
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            const bool attacking=fighter !is null && fighter.GetFightType()==int(Task::FightType::ATTACK);
            if (StrengthRetry()) {
                ++battle.liveShips;
                if (attacking) ++battle.attackingShips;
                if (unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth)
                    ++battle.repairingShips;
                if (!attacking) continue;
            } else if (!attacking) continue;
            if (battle.activeFrame<0) battle.activeFrame=ai.frame;
            if (!StrengthRetry()) ++battle.liveShips;
            if (unit.GetHealthPercent()>=Global::RoleSettings::Sea::ForwardRepairHealth)
                ++battle.healthyShips;
            else if (!StrengthRetry()) ++battle.repairingShips;
        }
        if (SeaDebug::Active()) {
            AIFloat3 point(-1,0,-1);
            CCircuitUnit@ lead=battle.ids.length()>0 ? ai.GetTeamUnit(battle.ids[0]) : null;
            if (lead !is null) point=lead.GetPos(ai.frame);
            SeaDebug::Decision@ trace=SeaDebug::Begin("battle-"+battle.body,"released native wave",point,battle.ids);
            trace.reason="native ATTACK owns movement and targeting";
            trace.metrics="body="+battle.body+";committed_ships="+battle.committedShips
                +";healthy_ships="+battle.healthyShips+";live_ships="+battle.liveShips
                +";repairing_ships="+battle.repairingShips+";minimum_ships="+battle.minimumShips
                +";attacking_ships="+battle.attackingShips+";destroyed_ships="+battle.destroyedShips
                +";departed_ships="+battle.departedShips
                +";committed_metal="+battle.committedMetal+";committed_power="+battle.committedPower;
        }
        return battle.healthyShips;
    }
    Wave@ EnsureGather(Battle@ battle,CCircuitUnit@ unit) {
        Wave@ wave;
        if (waves.get(""+battle.body,@wave) && wave !is null
            && wave.gather !is null && !wave.gather.IsDead()) return wave;
        return NewWave(unit,battle.body);
    }
    void Recall(Battle@ battle) {
        if (battle is null) return;
        const int nextFloor=SeaMath::NativeSurfaceFailureFloor(
            FailureFloor(battle.body),battle.committedShips,
            Global::RoleSettings::Sea::NativeSurfaceFailureGrowthShips,
            Global::RoleSettings::Sea::NativeSurfaceFailureMaximumShips);
        failureFloor.set(""+battle.body,nextFloor);
        if (StrengthRetry()) {
            failureFloor.delete(""+battle.body);
            Retry@ retry=Retry();
            retry.metal=battle.committedMetal; retry.power=battle.committedPower;
            retry.expires=ai.frame+Global::RoleSettings::Sea::NativeSurfaceFailureResetSeconds*SECOND;
            retries.set(""+battle.body,@retry);
        }
        GenericHelpers::LogUtil("[SEA][NativeWave] team="+ai.teamId+" body="+battle.body
            +" recall wave="+battle.generation+" reason=casualties"
            +" committed="+battle.committedShips+" healthy="+battle.healthyShips
            +" live="+battle.liveShips+" repairing="+battle.repairingShips
            +" next="+(StrengthRetry() ? 0 : nextFloor)+" destroyed="+battle.destroyedShips,1);
        for (uint i=0;i<battle.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(battle.ids[i]);
            if (unit is null || !SeaOperations::NativeSurfaceUnit(unit)
                || unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null || fighter.GetFightType()!=int(Task::FightType::ATTACK)) continue;
            Wave@ gather=EnsureGather(battle,unit);
            if (gather is null || gather.gather is null || unit.task is gather.gather) continue;
            if (!aiMilitaryMgr.TransferUnit(unit,gather.gather))
                GenericHelpers::LogUtil("[SEA][NativeWave] recall transfer failed unit="
                    +unit.id+" body="+battle.body,1);
        }
        battles.delete(""+battle.body);
        if (SeaDebug::Active()) SeaDebug::Outcome("battle-"+battle.body,StrengthRetry()
            ? "recalled after actual casualties; temporary strength retry"
            : "recalled after casualties; next ship floor="+nextFloor);
    }
    void ObserveBattles() {
        array<string>@ keys=battles.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Battle@ battle;
            if (!battles.get(keys[i],@battle) || battle is null) { battles.delete(keys[i]); continue; }
            const int ready=ObserveBattle(battle);
            const int age=(ai.frame-(battle.activeFrame>=0 ? battle.activeFrame : battle.releasedFrame))/SECOND;
            const bool active=battle.activeFrame>=0 || battle.ids.length()==0;
            const bool casualty=StrengthRetry()
                ? SeaMath::NativeSurfaceCasualtyRecall(battle.destroyedShips,battle.committedShips,
                    Global::RoleSettings::Sea::SquadLossShare)
                : SeaMath::NativeSurfaceBattleRebuild(ready,battle.committedShips,
                    Global::RoleSettings::Sea::SquadLossShare);
            if (active && age>=5 && casualty) {
                Recall(battle); continue;
            }
            if (StrengthRetry() && age>=5 && battle.attackingShips==0
                && battle.pendingRemoved.length()==0) {
                GenericHelpers::LogUtil("[SEA][NativeWave] body="+battle.body
                    +" completed wave="+battle.generation+" reason=native task ended"
                    +" live="+battle.liveShips+" destroyed="+battle.destroyedShips,1);
                battles.delete(keys[i]); continue;
            }
            const bool defending=Urgent(battle.body)>0;
            if (Global::RoleSettings::Sea::NativeSurfaceLocalThreats && battle.defending!=defending) {
                array<IUnitTask@> tasks;
                bool configured=true;
                for (uint j=0;j<battle.ids.length();++j) {
                    CCircuitUnit@ unit=ai.GetTeamUnit(battle.ids[j]);
                    IFighterTask@ fighter=unit is null ? null : cast<IFighterTask>(unit.task);
                    if (fighter is null || fighter.GetFightType()!=int(Task::FightType::ATTACK)) continue;
                    bool duplicate=false;
                    for (uint k=0;k<tasks.length();++k)
                        if (tasks[k] is unit.task) { duplicate=true; break; }
                    if (duplicate) continue;
                    tasks.insertLast(unit.task);
                    if (!aiMilitaryMgr.SetNavalCombat(unit.task,battle.home,
                        Global::RoleSettings::Sea::FleetLaneCorridor,
                        Global::RoleSettings::Sea::AlliedHarborDefenseRadius,defending)) {
                        configured=false;
                        GenericHelpers::LogUtil("[SEA][NativeWave] active combat context failed unit="+unit.id,1);
                    }
                }
                if (configured) {
                    battle.defending=defending;
                    GenericHelpers::LogUtil("[SEA][NativeWave] body="+battle.body
                        +" home defense="+defending+" wave="+battle.generation,1);
                }
            }
            if (FailureFloor(battle.body)>0 && age>=Global::RoleSettings::Sea::NativeSurfaceFailureResetSeconds
                && ready>=battle.committedShips
                    -int(float(battle.committedShips)*Global::RoleSettings::Sea::SquadLossShare)) {
                failureFloor.delete(keys[i]);
                GenericHelpers::LogUtil("[SEA][NativeWave] team="+ai.teamId+" body="+battle.body
                    +" failure floor cleared committed="+battle.committedShips+" healthy="+ready,1);
            }
        }
    }
    void Tick() {
        if (!Global::RoleSettings::Sea::NativeSurfaceCombat
            || !Global::RoleSettings::Sea::NativeSurfaceMetalWaves) return;
        ObserveBattles();
        array<string>@ keys=waves.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Wave@ wave; if (!waves.get(keys[i],@wave) || wave is null) { waves.delete(keys[i]); continue; }
            if (wave.gather is null || wave.gather.IsDead()) { waves.delete(keys[i]); continue; }
            if (ai.frame-wave.rallyFrame>=5*SECOND) {
                wave.rallyFrame=ai.frame;
                CCircuitUnit@ anchor=null;
                for (uint j=0;j<wave.readyIds.length();++j) {
                    @anchor=ai.GetTeamUnit(wave.readyIds[j]);
                    if (anchor !is null) break;
                }
                if (anchor is null) {
                    for (uint j=0;j<wave.stagedIds.length();++j) {
                        @anchor=ai.GetTeamUnit(wave.stagedIds[j]);
                        if (anchor !is null) break;
                    }
                }
                AIFloat3 harbor=wave.harbor;
                const AIFloat3 rally=Rally(anchor,wave.body,harbor);
                if (rally.x>=0 && MapHelpers::SqDist(rally,wave.rally)>128.0f*128.0f
                    && aiMilitaryMgr.SetGatherPosition(wave.gather,rally)) {
                    wave.rally=rally; wave.harbor=harbor;
                    GenericHelpers::LogUtil("[SEA][NativeWave] rally update body="+wave.body
                        +" rally="+int(rally.x)+","+int(rally.z),1);
                }
            }
            wave.enemyMetal=Enemy(wave.body);
            wave.urgentMetal=Urgent(wave.body);
            Release(wave);
        }
    }
    void Removed(CCircuitUnit@ unit) {
        if (unit is null) return;
        array<string>@ keys=battles.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Battle@ battle;
            if (!battles.get(keys[i],@battle) || battle is null) { battles.delete(keys[i]); continue; }
            const int index=battle.ids.find(unit.id);
            if (index>=0) {
                if (!StrengthRetry()) battle.ids.removeAt(index);
                else if (battle.pendingRemoved.find(unit.id)<0) {
                    battle.pendingRemoved.insertLast(unit.id);
                    battle.pendingRemovedFrame=ai.frame;
                }
            }
        }
    }
    void Destroyed(CCircuitUnit@ unit) {
        if (unit is null || !SeaLayout::PolicyActive() || !StrengthRetry()) return;
        array<string>@ keys=battles.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Battle@ battle;
            if (!battles.get(keys[i],@battle) || battle is null) continue;
            const int index=battle.ids.find(unit.id);
            if (index<0) continue;
            battle.ids.removeAt(index); ++battle.destroyedShips;
            const int pending=battle.pendingRemoved.find(unit.id);
            if (pending>=0) battle.pendingRemoved.removeAt(pending);
        }
    }
    string Diagnostics() {
        string text="";
        array<string>@ keys=waves.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Wave@ wave; if (!waves.get(keys[i],@wave) || wave is null || wave.gather is null
                || wave.gather.IsDead()) continue;
            Ready(wave);
            const int minimum=wave.minimumShips>0 ? wave.minimumShips
                : Global::RoleSettings::Sea::NativeSurfaceWaveMinShips;
            text+=";"+wave.body+",4,8,"+wave.generation+","+wave.readyShips+","+minimum
                +","+int(wave.ownPower)+","+int(wave.requiredPower)
                +","+int(wave.ownMetal)+","+int(wave.requiredMetal)+","+int(wave.rally.x)+","+int(wave.rally.z)
                +","+AiMax(0,Global::RoleSettings::Sea::NativeSurfaceWaveTimeoutSeconds
                    -(ai.frame-wave.started)/SECOND)
                +",0,0,0,"+wave.readyShips+",0,"
                +int(wave.rally.x)+","+int(wave.rally.z)+",0,"
                +int(wave.focus.x)+","+int(wave.focus.z);
        }
        keys=battles.getKeys();
        for (uint i=0;i<keys.length();++i) {
            if (waves.exists(keys[i])) continue;
            Battle@ battle;
            if (!battles.get(keys[i],@battle) || battle is null) continue;
            ObserveBattle(battle);
            const int minimum=AiMax(battle.minimumShips,
                Global::RoleSettings::Sea::NativeSurfaceWaveMinShips);
            const float required=Enemy(battle.body)
                *Global::RoleSettings::Sea::NativeSurfaceEnemyMetalRatio;
            text+=";"+battle.body+",1,5,"+battle.generation+","+battle.liveShips+","+minimum
                +","+int(battle.committedPower)+","
                +int(Global::RoleSettings::Sea::NativeSurfaceWaveMinPower)
                +","+int(battle.committedMetal)+","+int(required)+","
                +int(battle.rally.x)+","+int(battle.rally.z)+",0,"
                +int(battle.repairingShips)+","+int(battle.committedMetal)
                +","+int(battle.healthyShips)+","+int(battle.liveShips)
                +",0,0,0,"+int(battle.focus.x)+","+int(battle.focus.z);
        }
        return text;
    }
    void Reset() {
        waves.deleteAll(); battles.deleteAll(); enemyMetal.deleteAll(); urgentMetal.deleteAll();
        generation.deleteAll(); failureFloor.deleteAll(); retries.deleteAll(); contactScopes.deleteAll();
        bodyFocus.deleteAll(); bodyRadius.deleteAll(); bodyFocusReady.deleteAll();
    }
}
