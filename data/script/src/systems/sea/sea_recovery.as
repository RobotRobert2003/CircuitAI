// SEA policy only. Native queries own legality/reachability and task lifetimes.
#include "../../helpers/math/sea_math.as"
namespace SeaRecovery {
    array<int> subs;
    dictionary jobs, repairBodies, repairUnits, nextScan;
    int repairCount=0, salvageCount=0;
    int nextUpdate=0;
    bool lowMetal=false;
    int opportunityFrame=-100000;
    float safeWreckMetal=0, damagedMetal=0;
    class Escort {
        int id=-1;
        AIFloat3 goal;
        CRouteTask@ route;
        array<AIFloat3> points;
        bool escaping=false;
    }
    dictionary escorts;
    int Demand(const CCircuitDef@ recovery) {
        if (recovery is null || !SeaEconomy::HoldingWater()) return 0;
        if (ai.frame-opportunityFrame>=10*SECOND) {
            opportunityFrame=ai.frame; safeWreckMetal=0; damagedMetal=0;
            CCircuitUnit@ survey=null;
            for (uint i=0;i<SeaCombat::owned.length();++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(SeaCombat::owned[i]);
                if (u is null || u.GetBuildProgress()<1) continue;
                if (survey is null && SeaEconomy::ConstructorDef(u.circuitDef)) @survey=u;
                if (u.circuitDef.GetBuildSpeed()>0 || u.circuitDef.IsAbleToFly() || !u.circuitDef.IsMobile()) continue;
                const AIFloat3 p=u.GetPos(ai.frame);
                const float radius=Global::RoleSettings::Sea::RecoverySearchRadius;
                if (aiBattle.WaterBody(p,false)>=0 && aiBattle.AmphThreat(p)<=.1f
                    && MapHelpers::SqDist(p,Global::Map::StartPos)<radius*radius && u.GetHealthPercent()<.8f)
                    damagedMetal+=u.circuitDef.costM*(1-u.GetHealthPercent());
            }
            if (survey !is null) safeWreckMetal=aiBuilderMgr.GetRecoveryMetal(survey,Global::RoleSettings::Sea::RecoverySearchRadius);
        }
        return int((safeWreckMetal+damagedMetal)/(AiMax(1.0f,recovery.costM)*Global::RoleSettings::Sea::RecoveryOpportunityMultiple));
    }
    bool IsSub(const CCircuitDef@ d) {
        if (d is null) return false;
        const string n=d.GetName();
        return n=="armrecl" || n=="correcl" || n=="legnavyrezsub";
    }
    bool Protected(CCircuitUnit@ u) {
        return u is null || u.task !is null && (u.task.GetType()==int(Task::Type::PLAYER)
            || u.task.GetType()==int(Task::Type::RETREAT) || u.task.IsEnemyReclaim() || u.task.IsExternalControlled());
    }
    bool RepairUnit(CCircuitUnit@ u) {
        if (u is null || !IsSub(u.circuitDef)) return false;
        int job=-1;
        return !Global::RoleSettings::Sea::RecoverySplitRoles || (jobs.get(""+u.id,job) && job==0);
    }
    // Rebuilt by the existing fleet census, not by each damaged ship.
    // O(S) provider inserts, O(1) body lookup; no borrowed handles are retained.
    void NoteRepairBody(int id,int body) {
        if (body<0) return;
        const string key=""+body;
        int count=0; repairBodies.get(key,count); repairBodies.set(key,count+1);
        repairUnits.set(""+id,body);
    }
    bool HasRepair(int body) {
        return body>=0 && repairBodies.exists(""+body);
    }
    SeaCombat::EnemyContact@ RecoveryThreatAt(
        int body,const AIFloat3 &in position,SeaCombat::EnemyContact@ ignored=null) {
        array<string>@ ids=SeaCombat::enemyContacts.getKeys();
        // A fleet remembers a contact 90 s, also after it died. For a rez
        // sub that ghost sat on its own wreck, so every wreck of a sea fight
        // was refused for 90 s. Recovery counts only recently seen contacts.
        const int memory=AiMin(Global::RoleSettings::Sea::SquadEnemyMemorySeconds,
            Global::RoleSettings::Sea::RecoveryContactSeconds)*SECOND;
        for (uint i=0;ids !is null && i<ids.length();++i) {
            SeaCombat::EnemyContact@ contact;
            if (!SeaCombat::enemyContacts.get(ids[i],@contact) || contact is null
                || contact is ignored
                || ai.frame-contact.seen>memory || contact.body!=body
                || !SeaMath::RecoveryContactDanger(
                    contact.identified,contact.submarine,contact.antiSub)) continue;
            const float clearance=SeaMath::RecoveryDangerRadius(
                Global::RoleSettings::Sea::RecoveryRepairCombatClearance,
                contact.antiSubRange);
            if (MapHelpers::SqDist(position,contact.position)<=clearance*clearance)
                return contact;
        }
        return null;
    }
    SeaCombat::EnemyContact@ RecoveryThreatOnPath(
        CCircuitUnit@ u,int body,const array<AIFloat3>& in points,
        SeaCombat::EnemyContact@ ignored=null) {
        if (u is null) return null;
        AIFloat3 previous=u.GetPos(ai.frame);
        for (uint i=0;i<points.length();++i) {
            const AIFloat3 point=points[i];
            const int samples=AiMax(1,int(sqrt(MapHelpers::SqDist(previous,point))/128.0f)+1);
            for (int sample=1;sample<=samples;++sample) {
                const AIFloat3 probe=previous+(point-previous)*(float(sample)/float(samples));
                SeaCombat::EnemyContact@ threat=RecoveryThreatAt(body,probe,ignored);
                if (threat !is null) return threat;
            }
            previous=point;
        }
        return null;
    }
    bool RecoveryPathSafe(CCircuitUnit@ u,int body,const array<AIFloat3>& in points) {
        return RecoveryThreatOnPath(u,body,points) is null;
    }
    bool AvoidThreat(CCircuitUnit@ u) {
        if (u is null) return false;
        const int body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
        SeaCombat::EnemyContact@ threat=body<0 ? null : RecoveryThreatAt(body,u.GetPos(ai.frame));
        if (threat is null) return false;
        const float clearance=SeaMath::RecoveryDangerRadius(
            Global::RoleSettings::Sea::RecoveryRepairCombatClearance,
            threat.antiSubRange);
        AIFloat3 away=u.GetPos(ai.frame)-threat.position;
        const float length=AiMax(1.0f,sqrt(away.x*away.x+away.z*away.z));
        away=AIFloat3(away.x/length,0,away.z/length);
        const AIFloat3 across(-away.z,0,away.x);
        const float diagonal=.70710678f;
        const array<AIFloat3> directions={
            away,
            away*diagonal+across*diagonal,
            across,
            across*diagonal-away*diagonal,
            AIFloat3(0,0,0)-away,
            AIFloat3(0,0,0)-away*diagonal-across*diagonal,
            AIFloat3(0,0,0)-across,
            away*diagonal-across*diagonal
        };
        const string key=""+u.id;
        Escort@ escort;
        if (!escorts.get(key,@escort) || escort is null) {
            @escort=Escort(); escort.id=u.id; escorts.set(key,@escort);
        }
        if (escort.escaping && escort.route !is null && !escort.route.IsDead()
            && u.task is escort.route
            && RecoveryThreatAt(body,escort.goal) is null
            && RecoveryThreatOnPath(u,body,escort.points,threat) is null) return true;
        AIFloat3 goal;
        array<AIFloat3> path;
        bool found=false;
        // Try the whole reachable basin, not only a geometric away ray: narrow
        // seas often have land immediately behind the hostile contact.
        for (int ring=1;ring<=3 && !found;++ring)
            for (uint direction=0;direction<directions.length();++direction) {
                const AIFloat3 candidate=u.GetPos(ai.frame)
                    +directions[direction]*(clearance+float(ring)*384.0f);
                if (aiBattle.WaterBody(candidate,false)!=body
                    || !aiTerrainMgr.CanMoveTo(u,candidate)
                    || RecoveryThreatAt(body,candidate) !is null) continue;
                array<AIFloat3>@ points=aiBattle.GetTerrainRoute(
                    u.GetPos(ai.frame),candidate,5,10,1,3,1000000);
                if (points.length()<2) {
                    points.resize(0); points.insertLast(candidate);
                }
                if (RecoveryThreatOnPath(u,body,points,threat) !is null) continue;
                goal=candidate; path=points; found=true; break;
            }
        if (!found) {
            GenericHelpers::LogUtil("[SEA][RecoveryAvoid] sub="+u.id
                +" target="+int(u.GetPos(ai.frame).x)+","+int(u.GetPos(ai.frame).z)
                +" threat="+(threat.submarine ? "submarine" : "antisub")+" escape=blocked",1);
            if (u.task !is null && (u.task.GetType()==int(Task::Type::WAIT)
                || (cast<IBuilderTask>(u.task) !is null
                    && cast<IBuilderTask>(u.task).GetBuildType()==int(Task::BuildType::WAIT))))
                return true;
            IUnitTask@ wait=aiBuilderMgr.Enqueue(TaskB::Wait(SECOND));
            if (wait !is null && wait !is u.task) aiBuilderMgr.AssignTask(u,wait);
            return true;
        }
        if (escort.route is null || escort.route.IsDead()) {
            @escort.route=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
            if (escort.route is null) return false;
            escort.route.SetSeaControl(true); escort.route.SetLanes(1,0.0f,0.0f);
            escort.route.SetRowSpacing(0.0f); escort.route.SetHoldPosition(true);
            escort.route.SetCombatRetreat(false); escort.route.SetRepairThreshold(0);
        }
        escort.route.SetTraversal(true,64,false);
        escort.route.SetRoute(path);
        escort.goal=goal;
        escort.points=path;
        escort.escaping=true;
        if (u.task !is escort.route && !aiMilitaryMgr.TransferUnit(u,escort.route)) {
            StopEscort(u.id);
            return false;
        }
        GenericHelpers::LogUtil("[SEA][RecoveryAvoid] sub="+u.id
            +" target="+int(goal.x)+","+int(goal.z)
            +" threat="+(threat.submarine ? "submarine" : "antisub")+" escape=1",1);
        return true;
    }
    bool OwnsRecoveryTask(CCircuitUnit@ worker,IUnitTask@ task) {
        if (worker is null || task is null) return false;
        IBuilderTask@ build=cast<IBuilderTask>(task);
        if (build is null) return true;
        AIFloat3 target=build.GetBuildPos();
        if (build.target !is null) target=build.target.GetPos(ai.frame);
        const int body=aiBattle.WaterBody(worker.GetPos(ai.frame),false);
        // Recovery is a local economy/repair job: the target must be on the sub's
        // own water body (PR #93). The fleet's sector split is for warships; a rez
        // sub may work the whole reachable sea unless RecoveryOwnedSectorOnly.
        if (body<0 || aiBattle.WaterBody(target,false)!=body) return false;
        if (Global::RoleSettings::Sea::RecoveryOwnedSectorOnly
            && !SeaSquads::OwnsPosition(body,target)) return false;
        // Owner 2026-12-14: the native picker no longer applies the influence
        // map to subs (it counted surface guns such as a Syracusia heatray), so
        // this is the only gate: mobile anti-sub contacts below, plus static
        // torpedo/depth-charge weapons (sea contacts skip statics).
        if (!aiBattle.OutsideStaticWaterWeapons(target,128.0f,0.0f)) {
            GenericHelpers::LogUtil("[SEA][RecoveryAvoid] sub="+worker.id
                +" target="+int(target.x)+","+int(target.z)+" threat=static destination=reject",2);
            return false;
        }
        if (build.GetBuildType()==int(Task::BuildType::RESURRECT)) {
            const int laneSide=SeaSquads::RecoveryLaneSide(body,target);
            if (laneSide==0 || laneSide==1) {
                GenericHelpers::LogUtil("[SEA][RecoveryAvoid] sub="+worker.id
                    +" resurrection="+int(target.x)+","+int(target.z)
                    +" fleet_lane="+laneSide+" destination=wait-until-passed",2);
                return false;
            }
        }
        array<AIFloat3> targetPath={target};
        SeaCombat::EnemyContact@ threat=RecoveryThreatOnPath(worker,body,targetPath);
        if (threat is null) return true;
        GenericHelpers::LogUtil("[SEA][RecoveryAvoid] sub="+worker.id
            +" target="+int(target.x)+","+int(target.z)
            +" threat="+(threat.submarine ? "submarine" : "antisub")+" destination=reject",2);
        return false;
    }
    void StopEscort(int id) {
        const string key=""+id;
        Escort@ escort;
        if (escorts.get(key,@escort) && escort !is null
            && escort.route !is null && !escort.route.IsDead()) escort.route.Abort();
        escorts.delete(key);
    }
    bool Standby(IUnitTask@ task) {
        if (task is null || task.GetType()==int(Task::Type::WAIT)) return true;
        IBuilderTask@ builder=cast<IBuilderTask>(task);
        return builder !is null && builder.GetBuildType()==int(Task::BuildType::WAIT);
    }
    bool EscortRegroup(CCircuitUnit@ u,IUnitTask@ selected) {
        if (u is null || !RepairUnit(u) || !Standby(selected)) return false;
        AIFloat3 goal;
        const int body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
        if (body<0 || !SeaSquads::RecoveryPoint(body,goal)) {
            StopEscort(u.id);
            return false;
        }
        const string key=""+u.id;
        Escort@ escort;
        if (!escorts.get(key,@escort) || escort is null) {
            @escort=Escort(); escort.id=u.id; escorts.set(key,@escort);
        }
        if (escort.route !is null && !escort.route.IsDead()
            && u.task is escort.route && MapHelpers::SqDist(goal,escort.goal)<128.0f*128.0f) {
            if (RecoveryPathSafe(u,body,escort.points)) return true;
            StopEscort(u.id);
            return false;
        }
        array<AIFloat3>@ points=aiBattle.GetTerrainRoute(u.GetPos(ai.frame),goal,5,10,1,3,1000000);
        if (points.length()<2) {
            if (MapHelpers::SqDist(u.GetPos(ai.frame),goal)>=128.0f*128.0f) return false;
            points.resize(0); points.insertLast(goal);
        }
        bool waterClear=true;
        for (uint point=0;point<points.length();++point)
            if (aiBattle.WaterBody(points[point],false)!=body || !aiTerrainMgr.CanMoveTo(u,points[point]))
                { waterClear=false; break; }
        if (waterClear && !RecoveryPathSafe(u,body,points)) {
            GenericHelpers::LogUtil("[SEA][RecoveryAvoid] sub="+u.id
                +" route="+int(goal.x)+","+int(goal.z),2);
            waterClear=false;
        }
        if (!waterClear) {
            GenericHelpers::LogUtil("[SEA][RouteReject] recovery="+u.id
                +" body="+body+" goal="+int(goal.x)+","+int(goal.z),2);
            return false;
        }
        if (escort.route is null || escort.route.IsDead()) {
            @escort.route=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
            if (escort.route is null) return false;
            escort.route.SetSeaControl(true); escort.route.SetLanes(1,0.0f,0.0f);
            escort.route.SetRowSpacing(0.0f); escort.route.SetHoldPosition(true);
            escort.route.SetCombatRetreat(false); escort.route.SetRepairThreshold(0);
        }
        escort.route.SetTraversal(true,64,false);
        escort.route.SetRoute(points);
        escort.goal=goal;
        escort.points=points;
        escort.escaping=false;
        if (u.task !is escort.route && !aiMilitaryMgr.TransferUnit(u,escort.route)) {
            StopEscort(u.id);
            return false;
        }
        GenericHelpers::LogUtil("[SEA][RepairEscort] sub="+u.id+" body="+body
            +" goal="+int(goal.x)+","+int(goal.z),1);
        return true;
    }
    // D-347: a sub on a resurrection keeps it until the native task ends
    // (wreck raised, gone or aborted), so repair jobs found every 2 s no longer
    // pull it away half done. RecoveryResurrectCommitSeconds bounds a stuck
    // task. Keyed by unit id; O(1) per tick.
    dictionary resurrectSince;
    bool Resurrecting(CCircuitUnit@ u) {
        IBuilderTask@ b=cast<IBuilderTask>(u.task);
        const string key=""+u.id;
        if (b is null || b.IsDead() || b.GetBuildType()!=int(Task::BuildType::RESURRECT)) { resurrectSince.delete(key); return false; }
        int since=ai.frame;
        if (!resurrectSince.get(key,since)) { resurrectSince.set(key,ai.frame); return true; }
        if (ai.frame-since<Global::RoleSettings::Sea::RecoveryResurrectCommitSeconds*SECOND) return true;
        resurrectSince.delete(key);
        GenericHelpers::LogUtil("[SEA][Recovery] sub="+u.id+" resurrection commit expired",1);
        return false;
    }
    bool ConfigureRepairArea(CCircuitUnit@ worker,IBuilderTask@ task) {
        const float radius=Global::RoleSettings::Sea::RecoveryRepairAreaRadius;
        if (worker is null || task is null || task.IsDead()
            || task.GetBuildType()!=int(Task::BuildType::REPAIR) || radius<=0) return false;
        CCircuitUnit@ target=task.target;
        if (target is null || target.GetHealthPercent()>=1.0f
            || aiTerrainMgr.CanMoveTo(worker,target.GetPos(ai.frame))==false) return false;
        AIFloat3 centre=target.GetPos(ai.frame), hold;
        if (target.task !is null && target.task.GetType()==int(Task::Type::RETREAT)
            && SeaRetreat::holds.get(""+target.id,hold)) centre=hold;
        return aiBuilderMgr.SetRepairArea(task,centre,radius);
    }
    IUnitTask@ FindRepairWork(CCircuitUnit@ u,float radius,SeaDebug::Decision@ debug=null) {
        IUnitTask@ task=aiBuilderMgr.FindRecoveryTask(u,1,radius,null,1,false,
            Global::RoleSettings::Sea::RecoveryRepairCombatClearance);
        if (task is null) return null;
        array<IBuilderTask@> refused;
        if (!Admit(u,task,refused)) { DropRefused(refused); return null; }
        IBuilderTask@ repair=cast<IBuilderTask>(task);
        if (repair is null || Global::RoleSettings::Sea::RecoveryRepairAreaRadius>0
            && !ConfigureRepairArea(u,repair)) {
            if (!task.IsDead()) task.Abort();
            return null;
        }
        if (debug !is null) debug.reason="native combat repair area selected";
        return task;
    }
    // Owner 2026-12-12 (Supreme Isthmus ~15:00, 4 rez subs idle): a rez sub is
    // always resurrecting or reclaiming while any safe, reachable feature is
    // left in its sea. Order: ship wrecks to resurrect (metal not low), then
    // the nearest reclaimable feature (wrecks of any kind, heaps, rocks), then
    // a rez-only area sweep. A pick refused by the anti-sub contact check is
    // held until the next search has run, so that search skips its feature
    // (native skips a feature another task already claims), then dropped if
    // nobody joined it. Before: reclaim ran only at low metal, the sector
    // ownership gate refused most of the sea, and a refused new task stayed
    // queued with no crew, so the same nearest wreck was offered and refused
    // every scan (the sub waited for ever). No handle outlives this call.
    // Cost per sub per RecoveryScanSeconds: a bounded candidate pass of at
    // most RecoveryForwardSearchAttempts native searches per recovery kind,
    // plus the existing sweep. Each search is O(F) over the 1 s feature
    // snapshot; the sweep sorts, O(F log F).
    int rejectedPicks=0;
    bool Admit(CCircuitUnit@ u,IUnitTask@ task,array<IBuilderTask@>@ refused) {
        if (task is null) return false;
        if (OwnsRecoveryTask(u,task)) return true;
        ++rejectedPicks;
        IBuilderTask@ b=cast<IBuilderTask>(task);
        if (b !is null && !b.IsDead() && b.GetUnits().length()==0) refused.insertLast(b);
        return false;
    }
    void DropRefused(array<IBuilderTask@>@ refused) {
        for (uint i=0;i<refused.length();++i)
            if (refused[i] !is null && !refused[i].IsDead() && refused[i].GetUnits().length()==0)
                aiBuilderMgr.AbortTask(refused[i]);
        refused.resize(0);
    }
    int RecoveryTaskLaneSide(int body,IUnitTask@ task) {
        IBuilderTask@ build=cast<IBuilderTask>(task);
        if (build is null || build.IsDead() || body<0) return 2;
        return SeaSquads::RecoveryLaneSide(body,build.GetBuildPos());
    }
    void HoldRecoveryCandidate(IUnitTask@ task,array<IBuilderTask@>@ refused) {
        IBuilderTask@ build=cast<IBuilderTask>(task);
        if (build is null || build.IsDead() || build.GetUnits().length()>0) return;
        for (uint i=0;i<refused.length();++i) if (refused[i] is build) return;
        refused.insertLast(build);
    }
    IUnitTask@ FindSalvageWork(CCircuitUnit@ u,float radius,SeaDebug::Decision@ debug=null) {
        array<IBuilderTask@> refused;
        IUnitTask@ task=null;
        const int body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
        const int attempts=AiMax(1,Global::RoleSettings::Sea::RecoveryForwardSearchAttempts);
        if (!lowMetal && SeaMath::RecoveryResurrectAllowed(lowMetal)) {
            for (int attempt=0;attempt<attempts;++attempt) {
                @task=aiBuilderMgr.FindRecoveryTask(u,2,radius,null,
                    AiMax(1,Global::RoleSettings::Sea::RecoveryResurrectionGroupSize),true);
                if (task is null) break;
                const int laneSide=RecoveryTaskLaneSide(body,task);
                if (laneSide==2 || laneSide<0) {
                    if (Admit(u,task,refused)) {
                        DropRefused(refused);
                        if (debug !is null) debug.reason=laneSide<0
                            ? "resurrect wreck behind main fleet"
                            : "native resurrection job selected";
                        return task;
                    }
                } else HoldRecoveryCandidate(task,refused);
            }
            DropRefused(refused);
        }
        if (lowMetal || Global::RoleSettings::Sea::RecoveryReclaimAlways) {
            for (int attempt=0;attempt<attempts;++attempt) {
                @task=aiBuilderMgr.FindRecoveryTask(u,0,radius,null);
                if (task is null) break;
                const int laneSide=RecoveryTaskLaneSide(body,task);
                if (laneSide==2 || laneSide>0) {
                    if (Admit(u,task,refused)) {
                        DropRefused(refused);
                        if (debug !is null) debug.reason=laneSide>0
                            ? "reclaim wreck ahead of main fleet"
                            : "native reclaim job selected";
                        return task;
                    }
                } else HoldRecoveryCandidate(task,refused);
            }
            DropRefused(refused);
            @task=aiBuilderMgr.FindRecoveryTask(u,0,radius,null);
            if (Admit(u,task,refused)) {
                DropRefused(refused);
                if (debug !is null) debug.reason="nearest reclaim fallback selected";
                return task;
            }
            DropRefused(refused);
        }
        if (Global::RoleSettings::Sea::RecoverySweepArea>0) {
            @task=aiBuilderMgr.FindSweepTask(u,u.GetPos(ai.frame),radius,
                Global::RoleSettings::Sea::RecoverySweepArea,Global::RoleSettings::Sea::RecoverySweepArea,
                Global::RoleSettings::Sea::RecoverySweepMinMetal,1.0e9f);
            if (Admit(u,task,refused)) {
                DropRefused(refused);
                if (debug !is null) debug.reason="rez-only sweep circle selected";
                return task;
            }
        }
        DropRefused(refused);
        return null;
    }
    IUnitTask@ Make(CCircuitUnit@ u) {
        if (Protected(u)) return u is null ? null : u.task;
        SeaDebug::Decision@ debug;
        if (SeaDebug::Active()) {
            array<int> member={u.id};
            @debug=SeaDebug::Begin("recovery-"+u.id,"recovery submarine",u.GetPos(ai.frame),member);
            debug.reason="standby: no permitted native recovery job";
        }
        if (Global::RoleSettings::Sea::RecoverySplitRoles && !jobs.exists(""+u.id)) Added(u);
        const bool split=Global::RoleSettings::Sea::RecoverySplitRoles;
        const bool repair=RepairUnit(u);
        const bool salvage=!split || !repair;
        const bool dynamicAssist=Global::RoleSettings::Sea::RecoveryDynamicRoleAssist;
        if (debug !is null) debug.metrics="repair_role="+repair+";salvage_role="+salvage
            +";low_metal="+lowMetal+";search_radius="+SeaDebug::Number(Global::RoleSettings::Sea::RecoverySearchRadius)
            +";native_candidate_search=not_exposed";
        IBuilderTask@ current=cast<IBuilderTask>(u.task);
        if (current !is null && !current.IsDead()) {
            const int kind=current.GetBuildType();
            // A live native recovery task owns its target, command and
            // completion. Re-selecting it every two seconds repeats full
            // friendly/wreck scans only to receive the same task again.
            if (kind==int(Task::BuildType::REPAIR)
                && (repair || dynamicAssist) && OwnsRecoveryTask(u,current)) {
                if (Global::RoleSettings::Sea::RecoveryRepairAreaRadius<=0
                    || ConfigureRepairArea(u,current)) {
                    if (debug !is null) debug.reason="retain native repair area";
                    return current;
                }
            }
            if ((salvage || dynamicAssist) && (kind==int(Task::BuildType::RECLAIM)
                || kind==int(Task::BuildType::RESURRECT))) {
                if (OwnsRecoveryTask(u,current)) {
                    if (debug !is null) debug.reason="retain native reclaim/resurrection task";
                    return current;
                }
                if (kind==int(Task::BuildType::RESURRECT) && !current.IsDead()) {
                    current.Abort();
                    resurrectSince.delete(""+u.id);
                    if (debug !is null) debug.reason="release resurrection ahead of main fleet";
                }
            }
        }
        if (salvage && SeaMath::RecoveryResurrectAllowed(lowMetal)
            && Resurrecting(u) && OwnsRecoveryTask(u,u.task)) return u.task;
        const float radius=Global::RoleSettings::Sea::RecoverySearchRadius;
        IUnitTask@ t=null;
        if (lowMetal && (salvage || dynamicAssist)) {
            @t=FindSalvageWork(u,radius,debug);
            if (t !is null) return t;
        }
        if (!split || repair) {
            @t=FindRepairWork(u,radius,debug);
            if (t !is null) return t;
        }
        if (!lowMetal && (!split || salvage)) {
            @t=FindSalvageWork(u,radius,debug);
            if (t !is null) return t;
        }
        if (!lowMetal && dynamicAssist && split && repair) {
            @t=FindSalvageWork(u,radius,debug);
            if (t !is null) return t;
        } else if (dynamicAssist && split && salvage) {
            @t=FindRepairWork(u,radius,debug);
            if (t !is null) return t;
        }
        if (salvage && lowMetal) {
            if (debug !is null) debug.reason="standby: metal low, no reclaim job; resurrection prohibited";
            if (u.task !is null && u.task.GetType()==int(Task::Type::WAIT)) return u.task;
            if (u.task !is null && u.task.GetType()==int(Task::Type::BUILDER)) {
                IBuilderTask@ old=cast<IBuilderTask>(u.task);
                if (old !is null && old.GetBuildType()==int(Task::BuildType::WAIT)) return old;
            }
            return aiBuilderMgr.Enqueue(TaskB::Wait(5*SECOND));
        }
        // A short wait is recovery standby, never factory assistance (these
        // subs cannot assist construction). New opportunities interrupt it.
        if (u.task !is null && u.task.GetType()==int(Task::Type::WAIT)) return u.task;
        if (u.task !is null && u.task.GetType()==int(Task::Type::BUILDER)) {
            IBuilderTask@ old=cast<IBuilderTask>(u.task);
            if (old !is null && old.GetBuildType()==int(Task::BuildType::WAIT)) return old;
        }
        return aiBuilderMgr.Enqueue(TaskB::Wait(5*SECOND));
    }
    void Added(CCircuitUnit@ u) {
        if (u is null || !IsSub(u.circuitDef) || subs.find(u.id)>=0) return;
        subs.insertLast(u.id);
        const int cadence=AiMax(1,Global::RoleSettings::Sea::RecoveryScanSeconds)*SECOND;
        nextScan.set(""+u.id,ai.frame+AiMax(1,u.id%cadence));
        if (!Global::RoleSettings::Sea::RecoverySplitRoles) return;
        const string key="sea.recovery.job."+u.id;
        int job=aiTerrainMgr.GetLayoutInt(key,-1);
        if (job!=0 && job!=1) job=repairCount<=salvageCount ? 0 : 1;
        jobs.set(""+u.id,job);
        if (job==0) ++repairCount; else ++salvageCount;
        // Persist the seat, not array parity: a casualty must not swap every
        // survivor's work or interrupt a salvage crew's resurrection.
        aiTerrainMgr.SetLayoutInt(key,job);
        GenericHelpers::LogUtil("[SEA][RecoveryRole] sub="+u.id+" group="+(job==0 ? "repair" : "salvage"),1);
    }
    void Forget(int id) {
        const string key=""+id;
        int body=-1;
        if (repairUnits.get(key,body)) {
            repairUnits.delete(key);
            int count=0; repairBodies.get(""+body,count);
            if (count<=1) repairBodies.delete(""+body);
            else repairBodies.set(""+body,count-1);
            SeaOperations::RepairSupportLost(body);
        }
        int job=-1;
        if (jobs.get(key,job)) {
            if (job==0) --repairCount; else --salvageCount;
            jobs.delete(key);
            aiTerrainMgr.SetLayoutInt("sea.recovery.job."+id,-1);
        }
        resurrectSince.delete(key);
        nextScan.delete(key);
    }
    void Removed(CCircuitUnit@ u) {
        if (u is null) return;
        const int i=subs.find(u.id); if (i>=0) subs.removeAt(i);
        Forget(u.id);
    }
    void Reset() {
        subs.resize(0); jobs.deleteAll(); repairBodies.deleteAll(); repairUnits.deleteAll(); repairCount=0; salvageCount=0;
        escorts.deleteAll(); nextScan.deleteAll();
        resurrectSince.deleteAll(); nextUpdate=0; censusAt=0; rejectedPicks=0; lowMetal=false; opportunityFrame=-100000; safeWreckMetal=0; damagedMetal=0;
        array<Id>@ ids=ai.GetOwnedUnitIds();
        for (uint i=0;i<ids.length();++i) Added(ai.GetTeamUnit(ids[i]));
    }
    void Leave() {
        repairBodies.deleteAll(); repairUnits.deleteAll();
        for (uint i=0;i<subs.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(subs[i]);
            if (!Protected(u)) aiBuilderMgr.AssignTask(u,aiBuilderMgr.Enqueue(TaskB::Wait(SECOND)));
            Forget(subs[i]);
        }
        for (uint i=0;i<subs.length();++i) StopEscort(subs[i]);
        subs.resize(0); repairBodies.deleteAll();
    }
    // What every rez sub is doing, one line a minute (O(S), no orders).
    int censusAt=0;
    void Census() {
        const int every=Global::RoleSettings::Sea::RecoveryCensusSeconds*SECOND;
        if (every<=0 || ai.frame<censusAt || subs.length()==0) return;
        censusAt=ai.frame+every;
        int rez=0, recl=0, rep=0, wait=0, escort=0, retreat=0, other=0;
        for (uint i=0;i<subs.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(subs[i]);
            if (u is null || u.GetBuildProgress()<1) continue;
            IUnitTask@ t=u.task;
            if (Standby(t)) { ++wait; continue; }
            if (t.GetType()==int(Task::Type::RETREAT)) { ++retreat; continue; }
            IBuilderTask@ b=cast<IBuilderTask>(t);
            if (b !is null) {
                const int kind=b.GetBuildType();
                if (kind==int(Task::BuildType::RESURRECT)) ++rez;
                else if (kind==int(Task::BuildType::RECLAIM)) ++recl;
                else if (kind==int(Task::BuildType::REPAIR)) ++rep;
                else ++other;
                continue;
            }
            Escort@ e;
            if (escorts.get(""+u.id,@e) && e !is null && e.route !is null && t is e.route) ++escort;
            else ++other;
        }
        GenericHelpers::LogUtil("[SEA][RecoveryCensus] subs="+subs.length()+" resurrect="+rez+" reclaim="+recl
            +" repair="+rep+" wait="+wait+" escort="+escort+" retreat="+retreat+" other="+other
            +" refused="+rejectedPicks+" lowMetal="+lowMetal,1);
        rejectedPicks=0;
    }
    void Tick() {
        if (Global::AISettings::Role!=AiRole::SEA || ai.frame<nextUpdate) return;
        nextUpdate=ai.frame+SECOND;
        lowMetal=SeaMath::RecoveryLowMetal(lowMetal,aiEconomyMgr.metal.current,aiEconomyMgr.metal.storage,
            Global::RoleSettings::Sea::RecoveryMetalLowFraction,Global::RoleSettings::Sea::RecoveryMetalResumeFraction);
        Census();
        // IDs survive callbacks; borrowed units/tasks are resolved only while
        // this AI owns the callback. O(S) calls reuse native feature snapshots.
        for (int i=int(subs.length())-1;i>=0;--i) {
            CCircuitUnit@ u=ai.GetTeamUnit(subs[i]);
            if (u is null) { Forget(subs[i]); subs.removeAt(i); continue; }
            if (Protected(u) || u.GetBuildProgress()<1) continue;
            int due=0;
            if (nextScan.get(""+u.id,due) && ai.frame<due) continue;
            const int scanSeconds=lowMetal
                ? AiMin(2,AiMax(1,Global::RoleSettings::Sea::RecoveryScanSeconds))
                : AiMax(1,Global::RoleSettings::Sea::RecoveryScanSeconds);
            nextScan.set(""+u.id,ai.frame+scanSeconds*SECOND);
            if (AvoidThreat(u)) continue;
            IUnitTask@ selected=Make(u);
            if (EscortRegroup(u,selected)) continue;
            StopEscort(u.id);
            if (selected !is null && selected !is u.task) {
                aiBuilderMgr.AssignTask(u,selected);
                IBuilderTask@ b=cast<IBuilderTask>(selected);
                if (b !is null) {
                    const int kind=b.GetBuildType();
                    if (kind==int(Task::BuildType::RESURRECT)) {
                        // Inspect only on a new assignment, not every update.
                        array<CCircuitUnit@>@ crew=selected.GetUnits();
                        if (crew.length()>uint(AiMax(1,Global::RoleSettings::Sea::RecoveryResurrectionGroupSize)))
                            Invariants::Violation("INV-182",""+u.id,"SEA resurrection crew exceeds configured group size");
                        GenericHelpers::LogUtil("[SEA][RecoveryGroup] sub="+u.id+" crew="+crew.length()
                            +" x="+b.GetBuildPos().x+" z="+b.GetBuildPos().z,1);
                    }
                    GenericHelpers::LogUtil("[SEA][Recovery] sub="+u.id+" task="+kind+" lowMetal="+lowMetal,1);
                    bool allowed=kind==int(Task::BuildType::WAIT) || kind==int(Task::BuildType::REPAIR)
                        || kind==int(Task::BuildType::RECLAIM) || kind==int(Task::BuildType::RESURRECT);
                    if (Global::RoleSettings::Sea::RecoverySplitRoles
                        && !Global::RoleSettings::Sea::RecoveryDynamicRoleAssist
                        && kind!=int(Task::BuildType::WAIT))
                        allowed=RepairUnit(u) ? kind==int(Task::BuildType::REPAIR)
                            : kind==int(Task::BuildType::RECLAIM) || kind==int(Task::BuildType::RESURRECT);
                    if (!allowed) Invariants::Violation("INV-153",""+u.id,"SEA recovery task incompatible with recovery seat");
                }
            }
        }
    }
}
