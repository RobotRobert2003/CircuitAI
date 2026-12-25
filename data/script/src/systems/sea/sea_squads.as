// SEA squads: surface combat cohorts of one water body gather, attack, regroup
// and fall back together, the way native CDefendTask/CAttackTask squads do
// (DefendTask.cpp promotion, AttackTask.cpp abort, SquadTask.cpp regroup and
// merge). Joined per-hull cohorts are firing partitions; this layer owns their
// one shared movement point, release and group decisions. Policy only: it
// issues no orders; SeaOperations routes every joined cohort to the endpoint
// published here.
//
// Cost: one O(G + E) pass per census (G cohorts, E sea contacts) plus one
// O(enemy groups) native GetReachableGroupThreat call per active body. No
// borrowed unit handles are kept; cohorts are tracked by serial.
namespace SeaSquads {
    const int Gather=0, Attack=1, Regroup=2, Pressure=3;
    class Squad {
        int body=-1;
        bool attacking=false, regrouping=false, hasRally=false, present=false, retreating=false;
        bool failsafe=false, passedStage=false;
        int lead=-1, target=-1, launched=0;
        int regroupCheck=0, regroupSince=-1, logFrame=0;
        int pressureState=0, pressureSince=-1, pressureNextStep=0, pressureObserved=-1;
        float pressureDistance=0;
        float power=0, gathered=0, gatheredMetal=0, joinedPower=0, joinedMetal=0, enemyMetal=0, threat=0, bar=0;
        // Armed enemy naval metal seen on this body; the memory keeps the
        // largest recent observation for SquadEnemyMemorySeconds so a fleet
        // that slips into fog still counts (no positions are retained).
        float bodyEnemy=0, enemyMemory=0; int memoryFrame=-1;
        // Fresh census scratch keyed by cohort serial. Build clears it and
        // CurrentReadyValue accepts it only for that exact frame; transfers,
        // health changes and destruction cannot leak across a later census.
        int readyFrame=-100000;
        dictionary readyPower, readyMetal, readyShips, readyFirst;
        int rallyEnemyFrame=-100000;
        array<AIFloat3> rallyEnemies;
        float leadPower=0, leadRange=0;
        int ships=0, joinedShips=0, joinedLiveShips=0, joinedRepairingShips=0;
        int gatheredCohorts=0, gatheredShips=0;
        int nextWaveShips=0, committedShips=0;
        int alliedShips=0, alliedRequiredShips=0;
        float alliedPower=0, alliedMetal=0;
        int summaryFrame=-100000;
        // Per-census scratch.
        bool rallyFound=false; float rallyBest=0; AIFloat3 rallyPick;
        bool legRelease=false;
        int probeUnit=-1, bestLead=-1, bestLeadFlagship=-1; float bestLeadPower=-1;
        AIFloat3 rally, leadCentre, leadGoal, regroupPoint, pressurePoint;
        AIFloat3 musterPoint;
        bool musterLocked=false;
        bool hasStages=false;
        int stageHarbor=-1, stageRetry=0, assignedEndpoint=-1, rearmUntil=0;
        float stageFraction=.25f, rallyFraction=.25f, observedStage=.25f;
        int stageSince=0;
        AIFloat3 stageAnchor, stageEnemy, rearStage, midStage;
        array<AIFloat3> stageRoute;
        array<AIFloat3> checkpointPoints, checkpointMexes;
        array<float> checkpointProgress;
        int checkpointFrame=-100000;
        string checkpointSignature="";
        array<AIFloat3> sectorEndpoints;
        int sectorEnemy=0;
        float sectorEnemyMetal=0;
        dictionary joined;                // cohort serial -> true
        dictionary falling;               // cohort serial -> true until it reaches rear staging
        array<int> gatheredSerials;       // rebuilt each census
        array<int> looseSerials;          // not joined, not gathered
        array<AIFloat3> looseCentres;
        array<int> readySerials;
        array<int> readyShipCounts;
        int defenseTeam=-1, defenseTarget=-1, defenseFrame=-100000;
        float defenseMetal=0;
        AIFloat3 defensePoint, defenseContact;
        int candidateDefenseTeam=-1, candidateDefenseTarget=-1, candidateDefenseLane=100000;
        float candidateDefenseMetal=0;
        AIFloat3 candidateDefensePoint,candidateDefenseContact;
        dictionary defenders;
        bool nativeOwned=false;
        float nativePower=0, nativeMetal=0;
        int nativeShips=0;
        array<int> nativeIds;
        AIFloat3 nativeCentre;
        int defenseLoggedTeam=-1, defenseLoggedShips=0;
        dictionary laneTeamMetal;
        array<float> laneEnemyMetal, laneOwnerMetal;
        array<int> laneOwnerTeam;
        int opponentTeam=-1, opponentSeen=-100000, laneCount=1;
    }
    dictionary squads, breakoutThresholds;
    class EndpointAssignment {
        AIFloat3 goal(-1,0,-1);
        array<AIFloat3> endpoints;
        int selected=-1;
        int refreshFrame=-100000;
        bool shipyard=false;
    }
    dictionary endpointAssignments;
    int BreakoutThreshold(Squad@ s) {
        int threshold=Global::RoleSettings::Sea::SquadBreakoutShips;
        breakoutThresholds.get(""+s.body,threshold);
        return threshold;
    }
    void EscalateBreakout(Squad@ s) {
        breakoutThresholds.set(""+s.body,BreakoutThreshold(s)
            +AiMax(0,Global::RoleSettings::Sea::SquadBreakoutStep));
    }
    class AllyWave {
        int team=-1, body=-1, frame=-100000;
        bool attacking=false, retreating=false;
        bool contested=false;
        int held=0;
        float stage=0.25f;
        float gatheredPower=0, gatheredMetal=0, joinedPower=0, joinedMetal=0;
        int gatheredShips=0, joinedShips=0, requiredShips=0, target=-1;
        int lane=-1, laneCount=1, opponentTeam=-1, donationTeam=-1;
        float enemyMetal=0, donationPower=0, donationMetal=0;
        int donationShips=0;
        AIFloat3 fight, goal, endpoint;
    }
    dictionary allyWaves;
    dictionary allyWaveLogFrames;
    class HelpRequest {
        int team=-1, body=-1, target=-1, frame=-100000;
        float metal=0;
        AIFloat3 point;
    }
    dictionary helpRequests;
    bool HandleMessage(const string &in msg,int fromTeamId) {
        if (msg.findFirst("sea-crew|")==0) {
            Team::Roster::Entry@ sender=Team::Roster::Get(fromTeamId);
            if(sender !is null && sender.naval && fromTeamId!=ai.teamId && msg.length()<=160)
                SeaCombat::ReceiveCrew(msg,fromTeamId);
            return true;
        }
        if (msg.findFirst("sea-stage|")==0) {
            Team::Roster::Entry@ sender=Team::Roster::Get(fromTeamId);
            if (sender !is null && sender.naval && fromTeamId!=ai.teamId && msg.length()<=160)
                SeaCombat::ReceiveStage(msg,fromTeamId);
            return true;
        }
        if (msg.findFirst("sea-help|")==0) {
            if (msg.length()>192 || fromTeamId==ai.teamId) return true;
            Team::Roster::Entry@ sender=Team::Roster::Get(fromTeamId);
            if (sender is null || !sender.naval) return true;
            array<string>@ f=msg.split("|");
            if (f.length()!=7 || f[1]!="1") return true;
            HelpRequest@ help=HelpRequest();
            help.team=fromTeamId; help.body=int(parseInt(f[2]));
            help.point=AIFloat3(float(parseInt(f[3])),0,float(parseInt(f[4])));
            help.target=int(parseInt(f[5])); help.metal=float(parseInt(f[6]));
            if (help.body<0 || help.metal<0 || help.point.x<0 || help.point.z<0) return true;
            help.frame=ai.frame; helpRequests.set(""+fromTeamId+":"+help.body,@help);
            return true;
        }
        if (msg.findFirst("sea-wave|")!=0) return false;
        if (msg.length()>256 || fromTeamId==ai.teamId) return true;
        Team::Roster::Entry@ sender=Team::Roster::Get(fromTeamId);
        if (sender is null || !sender.naval) return true;
        array<string>@ f=msg.split("|");
        const bool current=f[1]=="6" && f.length()==29;
        if (!current && !(f[1]=="5" && f.length()==19) && !(f[1]=="4" && f.length()==16)) return true;
        AllyWave@ wave=AllyWave();
        wave.team=fromTeamId; wave.body=int(parseInt(f[2]));
        wave.fight=AIFloat3(float(parseInt(f[3])),0,float(parseInt(f[4])));
        wave.attacking=f[5]=="1";
        wave.retreating=f[5]=="2";
        wave.gatheredPower=float(parseInt(f[6]));
        wave.gatheredMetal=float(parseInt(f[7]));
        wave.joinedPower=float(parseInt(f[8]));
        wave.joinedMetal=float(parseInt(f[9]));
        wave.gatheredShips=int(parseInt(f[10]));
        wave.joinedShips=int(parseInt(f[11]));
        wave.requiredShips=int(parseInt(f[12]));
        wave.target=int(parseInt(f[13]));
        wave.goal=AIFloat3(float(parseInt(f[14])),0,float(parseInt(f[15])));
        if (current || f[1]=="5") {
            wave.stage=float(parseInt(f[16]))/100.0f;
            wave.held=int(parseInt(f[17]));
            wave.contested=f[18]=="1";
        }
        if (current) {
            wave.lane=int(parseInt(f[19]));
            wave.laneCount=int(parseInt(f[20]));
            wave.endpoint=AIFloat3(float(parseInt(f[21])),0,float(parseInt(f[22])));
            wave.opponentTeam=int(parseInt(f[23]));
            wave.enemyMetal=float(parseInt(f[24]));
            wave.donationTeam=int(parseInt(f[25]));
            wave.donationPower=float(parseInt(f[26]));
            wave.donationMetal=float(parseInt(f[27]));
            wave.donationShips=int(parseInt(f[28]));
        }
        if (wave.body<0 || wave.gatheredPower<0 || wave.gatheredMetal<0
            || wave.joinedPower<0 || wave.joinedMetal<0 || wave.gatheredShips<0
            || wave.joinedShips<0 || wave.requiredShips<0 || wave.held<0
            || wave.enemyMetal<0 || wave.donationPower<0 || wave.donationMetal<0
            || wave.donationShips<0 || wave.laneCount<1) return true;
        wave.frame=ai.frame;
        const string key=""+fromTeamId+":"+wave.body;
        allyWaves.set(key,@wave);
        if (current) {
            int lastLog=-100000;
            allyWaveLogFrames.get(key,lastLog);
            if (ai.frame-lastLog>=30*SECOND) {
                GenericHelpers::LogUtil("[SEA][Wave6] team="+ai.teamId
                    +" from="+fromTeamId+" body="+wave.body+" lane="+wave.lane
                    +" opponent="+wave.opponentTeam+" enemy="+int(wave.enemyMetal)
                    +" donationTeam="+wave.donationTeam+" donation="+wave.donationShips
                    +" contested="+(wave.contested ? "1" : "0"),1);
                allyWaveLogFrames.set(key,ai.frame);
            }
        }
        return true;
    }
    AIFloat3 FightPoint(Squad@ s) {
        if (s is null) return AIFloat3(-1,0,-1);
        if (s.defenseTeam>=0 && s.defensePoint.x>=0) return s.defensePoint;
        if (s.nativeOwned && s.nativeCentre.x>=0) return s.nativeCentre;
        if (s.attacking && s.leadGoal.x>=0) return s.leadGoal;
        return s.hasStages ? s.stageEnemy : AIFloat3(-1,0,-1);
    }
    AIFloat3 CoordinationPoint(Squad@ s) {
        if (s is null) return AIFloat3(-1,0,-1);
        return s.hasStages ? s.stageEnemy : FightPoint(s);
    }
    bool SharedAttackWaypoint(SeaOperations::Cohort@ g,AIFloat3 &out point) {
        point=g is null ? AIFloat3(-1,0,-1) : g.centre;
        if (!Global::RoleSettings::Sea::SquadSharedWaypoint || g is null || !Joined(g)) return false;
        Squad@ squad=Of(g);
        if (squad is null) return false;
        point=squad.leadGoal;
        if (point.x<0 || point.z<0) point=g.centre;
        return true;
    }
    float SquadPower(Squad@ s) { return AiMax(0.0f,s.gathered+s.joinedPower); }
    float SquadMetal(Squad@ s) { return AiMax(0.0f,s.gatheredMetal+s.joinedMetal); }
    int SquadShips(Squad@ s) { return AiMax(0,s.gatheredShips+s.joinedShips); }
    void JointDonation(Squad@ s,float &out power,float &out metal,int &out ships) {
        power=0.0f; metal=0.0f; ships=0;
        if (s is null || s.defenseTeam<0) return;
        if (s.nativeOwned) {
            const float arrival=Global::RoleSettings::Sea::SquadRegroupArrivalRadius;
            if (s.nativeCentre.x>=0 && s.nativeCentre.z>=0
                && MapHelpers::SqDist(s.nativeCentre,s.defensePoint)<=arrival*arrival) {
                power=s.nativePower; metal=s.nativeMetal; ships=s.nativeShips;
            }
            return;
        }
        array<string>@ selected=s.defenders.getKeys();
        for (uint i=0;i<selected.length();++i) {
            SeaOperations::Cohort@ cohort=SeaOperations::BySerial(int(parseInt(selected[i])));
            if (cohort is null) continue;
            const float arrival=Global::RoleSettings::Sea::SquadRegroupArrivalRadius;
            if (MapHelpers::SqDist(cohort.centre,s.defensePoint)>arrival*arrival) continue;
            float cohortPower=0,cohortMetal=0; int readyShips=0,firstReady=-1;
            CurrentReadyValue(s,cohort,cohortPower,cohortMetal,readyShips,firstReady);
            if (readyShips<=0) continue;
            power+=cohortPower; metal+=cohortMetal; ships+=readyShips;
        }
    }
    bool ObserveNativeFleet(int body,const AIFloat3 &in centre,const AIFloat3 &in focus,
        float power,float metal,int ships,bool attacking,bool jointEligible,
        const array<int> &in ids) {
        if (body<0 || centre.x<0 || focus.x<0 || power<=0 || ships<=0) return false;
        AIFloat3 endpoint(-1,0,-1);
        array<AIFloat3> endpoints;
        int selected=-1;
        if (!DedicatedAssignment(body,endpoint,endpoints,selected)) return false;
        const string key=""+body;
        Squad@ s;
        if (!squads.get(key,@s) || s is null) {
            @s=Squad(); s.body=body; squads.set(key,@s);
        }
        s.present=true; s.nativeOwned=true; s.attacking=attacking;
        s.nativePower=power; s.nativeMetal=metal; s.nativeShips=ships;
        s.gathered=power; s.gatheredMetal=metal; s.gatheredShips=ships;
        s.joinedPower=0; s.joinedMetal=0; s.joinedShips=0;
        s.power=power; s.ships=ships;
        s.nativeIds.resize(0);
        for (uint i=0;i<ids.length();++i) s.nativeIds.insertLast(ids[i]);
        s.sectorEndpoints.resize(0);
        for (uint i=0;i<endpoints.length();++i) s.sectorEndpoints.insertLast(endpoints[i]);
        s.assignedEndpoint=selected; s.hasStages=false; s.stageEnemy=endpoint;
        s.nativeCentre=centre; s.leadCentre=centre; s.leadGoal=focus;
        ResetLanePicture(s);
        s.bodyEnemy=0; s.sectorEnemyMetal=0; s.enemyMetal=0;
        const int contacts=aiBattle.GetSeaForceCount();
        for (int c=0;c<contacts;++c) {
            const int flags=aiBattle.GetSeaForceFlags(c);
            if ((flags&(1|128))!=0 || aiBattle.GetSeaForceBody(c)!=body) continue;
            const int defId=aiBattle.GetSeaForceDefId(c);
            const CCircuitDef@ e=defId>=0 ? ai.GetCircuitDef(defId) : null;
            if (e is null || e.GetBuildSpeed()>0 || e.IsAbleToFly()
                || !SeaMath::NavalEnemyCombatHull(SeaOperations::FleetAA(e),
                    e.HasSurfToLand(),e.HasSurfToWater(),e.HasSubToLand(),e.HasSubToWater())) continue;
            const float cost=aiBattle.GetSeaForceCost(c);
            const AIFloat3 at=aiBattle.GetSeaForcePos(c);
            AddLaneEnemy(s,at,cost,aiBattle.GetSeaForceTeam(c));
            s.bodyEnemy+=cost;
            if (LaneIndex(s,at)==s.assignedEndpoint)
                s.sectorEnemyMetal+=cost;
        }
        if (s.sectorEnemyMetal>=s.enemyMemory || s.memoryFrame<0
            || ai.frame-s.memoryFrame>Global::RoleSettings::Sea::SquadEnemyMemorySeconds*SECOND) {
            s.enemyMemory=s.sectorEnemyMetal; s.memoryFrame=ai.frame;
        }
        s.candidateDefenseTeam=-1; s.candidateDefenseTarget=-1;
        s.candidateDefenseMetal=0; s.candidateDefenseLane=100000;
        s.candidateDefensePoint=AIFloat3(-1,0,-1);
        s.candidateDefenseContact=AIFloat3(-1,0,-1);
        const float ownLaneEnemy=LaneEnemyAt(body,endpoint);
        array<string>@ allyKeys=allyWaves.getKeys();
        for (uint a=0;jointEligible && ownLaneEnemy<=0
            && allyKeys !is null && a<allyKeys.length();++a) {
            AllyWave@ ally; allyWaves.get(allyKeys[a],@ally);
            if (!JointLaneCandidate(s,ally)) continue;
            if (ally.enemyMetal<s.candidateDefenseMetal
                || (ally.enemyMetal==s.candidateDefenseMetal && s.candidateDefenseTeam>=0
                    && ally.team>=s.candidateDefenseTeam)) continue;
            if (s.candidateDefenseTeam!=ally.team)
                GenericHelpers::LogUtil("[SEA][JointLane] donor="+ai.teamId
                    +" recipient="+ally.team+" body="+s.body+" own_lane="+s.assignedEndpoint
                    +" target_lane="+ally.lane+" combined_enemy="+int(ally.enemyMetal)
                    +" donor_power="+int(SquadPower(s)),1);
            s.candidateDefenseTeam=ally.team;
            s.candidateDefenseTarget=ally.target;
            s.candidateDefenseMetal=ally.enemyMetal;
            s.candidateDefenseLane=int(abs(float(s.assignedEndpoint-ally.lane)));
            s.candidateDefensePoint=ally.fight;
            s.candidateDefenseContact=ally.goal.x>=0 ? ally.goal : ally.fight;
        }
        if (s.candidateDefenseTeam>=0) {
            s.defenseTeam=s.candidateDefenseTeam;
            s.defenseTarget=s.candidateDefenseTarget;
            s.defenseMetal=s.candidateDefenseMetal;
            s.defensePoint=s.candidateDefensePoint;
            s.defenseContact=s.candidateDefenseContact;
            s.defenseFrame=ai.frame;
        } else if (s.defenseTeam<0 || ownLaneEnemy>0
            || ai.frame-s.defenseFrame>Global::RoleSettings::Sea::FleetJointLeaseSeconds*SECOND) {
            s.defenseTeam=-1; s.defenseTarget=-1; s.defenseMetal=0;
            s.defensePoint=AIFloat3(-1,0,-1);
            s.defenseContact=AIFloat3(-1,0,-1);
        }
        Publish(s);
        return true;
    }
    bool NativeJointGoal(int body,AIFloat3 &out point,int &out team) {
        point=AIFloat3(-1,0,-1); team=-1;
        if (Global::RoleSettings::Sea::SurfaceSkirmish) return false;
        Squad@ s;
        if (!squads.get(""+body,@s) || s is null || !s.nativeOwned
            || s.defenseTeam<0 || s.defensePoint.x<0 || s.defensePoint.z<0) return false;
        point=s.defensePoint; team=s.defenseTeam;
        return true;
    }
    int LaneIndex(Squad@ s,const AIFloat3 &in target) {
        if (s is null || s.sectorEndpoints.length()==0) return -1;
        int nearest=0; float distance=MapHelpers::SqDist(target,s.sectorEndpoints[0]);
        for (uint i=1;i<s.sectorEndpoints.length();++i) {
            const float candidate=MapHelpers::SqDist(target,s.sectorEndpoints[i]);
            if (candidate<distance) { distance=candidate; nearest=int(i); }
        }
        return nearest;
    }
    bool JointDonorPreempted(int recipientTeam) {
        array<string>@ keys=allyWaves.getKeys();
        for(uint i=0;keys !is null && i<keys.length();++i) {
            AllyWave@ wave; allyWaves.get(keys[i],@wave);
            if (wave !is null && wave.donationTeam==recipientTeam && wave.team<ai.teamId
                && ai.frame-wave.frame<=Global::RoleSettings::Sea::FleetSummaryExpirySeconds*SECOND)
                return true;
        }
        return false;
    }
    float LaneEnemyAt(int body,const AIFloat3 &in endpoint) {
        Squad@ s;
        if (!squads.get(""+body,@s) || s is null) return -1.0f;
        const int lane=LaneIndex(s,endpoint);
        if (lane<0) return -1.0f;
        const float live=LaneEnemyMetal(s,lane);
        return lane==s.assignedEndpoint ? AiMax(live,s.enemyMemory) : live;
    }
    int OpponentTeamAt(int body,const AIFloat3 &in endpoint) {
        Squad@ s;
        if (!squads.get(""+body,@s) || s is null) return -1;
        const int lane=LaneIndex(s,endpoint);
        if (lane<0 || lane>=int(s.laneOwnerTeam.length())) return -1;
        if (s.laneOwnerTeam[lane]>=0) return s.laneOwnerTeam[lane];
        return lane==s.assignedEndpoint ? s.opponentTeam : -1;
    }
    float IncomingJointMetal(int body,const AIFloat3 &in endpoint) {
        float metal=0; int selectedTeam=-1;
        array<string>@ keys=allyWaves.getKeys();
        const int expiry=Global::RoleSettings::Sea::FleetSummaryExpirySeconds*SECOND;
        for (uint i=0;keys !is null && i<keys.length();++i) {
            AllyWave@ ally; allyWaves.get(keys[i],@ally);
            if (ally is null || ally.body!=body || ally.donationTeam!=ai.teamId
                || ally.donationMetal<=0 || ai.frame-ally.frame>expiry) continue;
            Squad@ s;
            if (!squads.get(""+body,@s) || s is null
                || LaneDistance(body,endpoint)>Global::RoleSettings::Sea::FleetHelpAdjacentLanes
                || (selectedTeam>=0 && (ally.donationMetal<metal
                    || (ally.donationMetal==metal && ally.team>=selectedTeam)))) continue;
            metal=ally.donationMetal; selectedTeam=ally.team;
        }
        return metal;
    }
    bool IncomingJointPending(int body,const AIFloat3 &in endpoint) {
        array<string>@ keys=allyWaves.getKeys();
        const int expiry=Global::RoleSettings::Sea::FleetSummaryExpirySeconds*SECOND;
        for (uint i=0;keys !is null && i<keys.length();++i) {
            AllyWave@ ally; allyWaves.get(keys[i],@ally);
            if (ally is null || ally.body!=body || ally.donationTeam!=ai.teamId
                || ally.donationShips>0 || ai.frame-ally.frame>expiry) continue;
            Squad@ s;
            if (!squads.get(""+body,@s) || s is null
                || s.assignedEndpoint<0 || ally.lane<0
                || abs(s.assignedEndpoint-ally.lane)
                    >Global::RoleSettings::Sea::FleetHelpAdjacentLanes) continue;
            return true;
        }
        return false;
    }
    float LaneEnemyMetal(Squad@ s,int lane) {
        return s is null || lane<0 || lane>=int(s.laneEnemyMetal.length())
            ? 0.0f : s.laneEnemyMetal[lane];
    }
    void ResetLanePicture(Squad@ s) {
        if (s is null) return;
        const uint count=AiMax(1,int(s.sectorEndpoints.length()));
        s.laneEnemyMetal.resize(count); s.laneOwnerMetal.resize(count); s.laneOwnerTeam.resize(count);
        for (uint i=0;i<count;++i) {
            s.laneEnemyMetal[i]=0.0f; s.laneOwnerMetal[i]=0.0f; s.laneOwnerTeam[i]=-1;
        }
        s.laneTeamMetal.deleteAll();
        if(ai.frame-s.opponentSeen>Global::RoleSettings::Sea::SquadEnemyMemorySeconds*SECOND)
            s.opponentTeam=-1;
        s.laneCount=int(count);
    }
    void AddLaneEnemy(Squad@ s,const AIFloat3 &in point,float metal,int owner) {
        if (s is null) return;
        const int lane=LaneIndex(s,point);
        if (lane<0 || lane>=int(s.laneEnemyMetal.length())) return;
        s.laneEnemyMetal[lane]+=metal;
        if (owner<0) return;
        const string key=""+lane+":"+owner;
        float prior=0.0f;
        if (!s.laneTeamMetal.get(key,prior)) prior=0.0f;
        const float current=prior+metal;
        s.laneTeamMetal.set(key,current);
        if (current>s.laneOwnerMetal[lane]
            || (current==s.laneOwnerMetal[lane] && (s.laneOwnerTeam[lane]<0 || owner<s.laneOwnerTeam[lane]))) {
            s.laneOwnerMetal[lane]=current;
            s.laneOwnerTeam[lane]=owner;
        }
        if (lane==s.assignedEndpoint) {
            if (s.opponentTeam!=s.laneOwnerTeam[lane])
                GenericHelpers::LogUtil("[SEA][LaneOpponent] team="+ai.teamId
                    +" body="+s.body+" lane="+lane+" opponent="+s.laneOwnerTeam[lane]
                    +" metal="+int(s.laneOwnerMetal[lane]),1);
            s.opponentTeam=s.laneOwnerTeam[lane];
            s.opponentSeen=ai.frame;
        }
    }
    void AlliedCredit(Squad@ s) {
        s.alliedShips=0; s.alliedRequiredShips=0;
        s.alliedPower=0; s.alliedMetal=0;
        int creditedTeam=-1;
        array<string>@ keys=allyWaves.getKeys();
        const int expiry=Global::RoleSettings::Sea::FleetSummaryExpirySeconds*SECOND;
        for (uint i=0;keys !is null && i<keys.length();++i) {
            AllyWave@ ally; allyWaves.get(keys[i],@ally);
            if (ally is null || ai.frame-ally.frame>expiry) { allyWaves.delete(keys[i]); continue; }
            if (ally.body!=s.body || ally.donationTeam!=ai.teamId || ally.donationShips<=0) continue;
            if (s.assignedEndpoint<0 || ally.lane<0
                || abs(s.assignedEndpoint-ally.lane)>Global::RoleSettings::Sea::FleetHelpAdjacentLanes) continue;
            if (creditedTeam>=0 && (ally.donationPower<s.alliedPower
                || (ally.donationPower==s.alliedPower && ally.team>=creditedTeam))) continue;
            creditedTeam=ally.team;
            s.alliedPower=ally.donationPower;
            s.alliedMetal=ally.donationMetal;
            s.alliedShips=ally.donationShips;
            s.alliedRequiredShips=ally.requiredShips;
        }
    }
    bool ReadyUnitPositions(Squad@ s,array<AIFloat3> &out positions,array<int> &out units) {
        positions.resize(0); units.resize(0);
        for (uint i=0;i<s.readySerials.length();++i) {
            SeaOperations::Cohort@ g=SeaOperations::BySerial(s.readySerials[i]);
            if (g is null || (!s.attacking && s.joined.exists(""+g.serial))) continue;
            if (s.attacking && s.joined.exists(""+g.serial)) continue;
            const CCircuitDef@ definition=ai.GetCircuitDef(g.defId);
            for (uint j=0;j<g.ids.length();++j) {
                CCircuitUnit@ unit=ai.GetTeamUnit(g.ids[j]);
                if (unit is null || definition is null) continue;
                const bool retreating=unit.task !is null
                    && unit.task.GetType()==int(Task::Type::RETREAT);
                if (!SeaMath::SquadShipReady(retreating,unit.GetHealthPercent(),
                    Global::RoleSettings::Sea::ForwardRepairHealth)) continue;
                units.insertLast(unit.id); positions.insertLast(unit.GetPos(ai.frame));
            }
        }
        return units.length()>0;
    }
    bool ReachableMusterPoint(Squad@ s,const AIFloat3 &in candidate,
        const array<int>& in units) {
        if (!RallySafe(s,candidate) || aiBattle.WaterBody(candidate,false)!=s.body) return false;
        for (uint i=0;i<units.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(units[i]);
            if (unit is null || !aiTerrainMgr.CanMoveTo(unit,candidate)
                || !SafeLine(unit.GetPos(ai.frame),candidate)) return false;
        }
        return true;
    }
    bool SelectMusterPoint(Squad@ s,AIFloat3 &out point) {
        point=s.hasRally ? s.rally : s.rallyPick;
        array<AIFloat3> positions; array<int> units;
        if (!ReadyUnitPositions(s,positions,units)) return false;
        if (s.musterLocked && ReachableMusterPoint(s,s.musterPoint,units)) {
            point=s.musterPoint; return true;
        }
        float best=1.0e30f;
        for (uint i=0;i<positions.length();++i) {
            if (!ReachableMusterPoint(s,positions[i],units)) continue;
            float total=0;
            for (uint j=0;j<positions.length();++j) total+=MapHelpers::SqDist(positions[i],positions[j]);
            if (total>=best) continue;
            best=total; point=positions[i];
        }
        if (best>=1.0e30f) return false;
        s.musterPoint=point; s.musterLocked=true;
        return true;
    }
    bool MusterCompact(Squad@ s,int &out arrived) {
        arrived=0;
        array<AIFloat3> positions; array<int> units;
        if (!ReadyUnitPositions(s,positions,units) || s.musterPoint.x<0) return false;
        const float radius=Global::RoleSettings::Sea::SquadReleaseCohesionRadius;
        arrived=SeaMath::ConnectedCohesionCount(positions,radius);
        return arrived==int(units.length());
    }
    bool JoinedPoint(Squad@ s,AIFloat3 &out point) {
        point=s.leadCentre;
        array<AIFloat3> positions; array<int> units;
        array<string>@ ids=s.joined.getKeys();
        for (uint i=0;i<ids.length();++i) {
            SeaOperations::Cohort@ g=SeaOperations::BySerial(int(parseInt(ids[i])));
            if (g is null) continue;
            for (uint j=0;j<g.ids.length();++j) {
                CCircuitUnit@ unit=ai.GetTeamUnit(g.ids[j]);
                if (unit is null || unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth) continue;
                units.insertLast(unit.id); positions.insertLast(unit.GetPos(ai.frame));
            }
        }
        if (units.length()==0) return false;
        float best=1.0e30f;
        for (uint i=0;i<positions.length();++i) {
            if (!ReachableMusterPoint(s,positions[i],units)) continue;
            float total=0;
            for (uint j=0;j<positions.length();++j) total+=MapHelpers::SqDist(positions[i],positions[j]);
            if (total<best) { best=total; point=positions[i]; }
        }
        return best<1.0e30f;
    }
    bool JoinedCompact(Squad@ s,const AIFloat3 &in point,int &out arrived) {
        arrived=0; int live=0;
        const float radius=Global::RoleSettings::Sea::SquadReleaseCohesionRadius;
        array<AIFloat3> positions;
        array<string>@ ids=s.joined.getKeys();
        for (uint i=0;i<ids.length();++i) {
            SeaOperations::Cohort@ g=SeaOperations::BySerial(int(parseInt(ids[i])));
            if (g is null) continue;
            for (uint j=0;j<g.ids.length();++j) {
                CCircuitUnit@ unit=ai.GetTeamUnit(g.ids[j]);
                if (unit is null || unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth) continue;
                ++live;
                positions.insertLast(unit.GetPos(ai.frame));
            }
        }
        arrived=SeaMath::ConnectedCohesionCount(positions,radius);
        return live>0 && arrived==live;
    }
    int RequiredShips(Squad@ s) {
        return SeaMath::SquadWaveMinimum(s.attacking,
            Global::RoleSettings::Sea::SquadMinShips,s.nextWaveShips);
    }
    void Publish(Squad@ s) {
        if (s is null || !s.present
            || ai.frame-s.summaryFrame<Global::RoleSettings::Sea::FleetSummarySeconds*SECOND) return;
        const AIFloat3 fight=CoordinationPoint(s);
        if (fight.x<0 || fight.z<0) return;
        s.summaryFrame=ai.frame;
        const string state=s.retreating ? "2" : (s.attacking ? "1" : "0");
        const int laneCount=AiMax(1,int(s.sectorEndpoints.length()));
        const AIFloat3 endpoint=s.assignedEndpoint>=0 && s.assignedEndpoint<int(s.sectorEndpoints.length())
            ? s.sectorEndpoints[uint(s.assignedEndpoint)] : AIFloat3(-1,0,-1);
        const float observedEnemy=LaneEnemyAt(s.body,endpoint);
        const float laneEnemy=observedEnemy>=0 ? observedEnemy : (s.assignedEndpoint>=0 ? s.sectorEnemyMetal : s.bodyEnemy);
        float donationPower=0,donationMetal=0; int donationShips=0;
        JointDonation(s,donationPower,donationMetal,donationShips);
        const float availableMetal=s.gatheredMetal+(s.attacking ? s.joinedMetal : 0.0f);
        AiSendMessage("sea-wave|6|"+s.body+"|"+int(fight.x)+"|"+int(fight.z)+"|"+state
            +"|"+int(s.gathered)+"|"+int(s.gatheredMetal)+"|"+int(s.joinedPower)+"|"+int(s.joinedMetal)
            +"|"+s.gatheredShips+"|"+s.joinedShips+"|"+RequiredShips(s)+"|"+s.target
            +"|"+int(s.leadGoal.x)+"|"+int(s.leadGoal.z)
            +"|"+int(s.stageFraction*100)+"|"+AiMax(0,(ai.frame-s.stageSince)/SECOND)
            +"|"+(laneEnemy>availableMetal ? "1" : "0")
            +"|"+s.assignedEndpoint+"|"+laneCount
            +"|"+int(endpoint.x)+"|"+int(endpoint.z)
            +"|"+s.opponentTeam+"|"+int(laneEnemy)
            +"|"+s.defenseTeam+"|"+int(donationPower)+"|"+int(donationMetal)+"|"+donationShips);
    }
    bool Handles(SeaOperations::Cohort@ g) {
        return Global::RoleSettings::Sea::SquadControl && g !is null && SeaOperations::SurfaceCombat(g);
    }
    Squad@ Of(SeaOperations::Cohort@ g) {
        Squad@ s;
        if (!squads.get(""+g.body,@s)) return null;
        return s;
    }
    bool Joined(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null && s.joined.exists(""+g.serial);
    }
    bool Failsafe(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null && s.failsafe;
    }
    bool CombatRetreatAllowed(Squad@ s) {
        if (s is null) return true;
        array<string>@ keys=s.joined.getKeys();
        for (uint i=0;i<keys.length();++i) {
            SeaOperations::Cohort@ cohort=SeaOperations::BySerial(int(parseInt(keys[i])));
            if (cohort is null) continue;
            for (uint j=0;j<cohort.ids.length();++j) {
                CCircuitUnit@ unit=ai.GetTeamUnit(cohort.ids[j]);
                if (unit !is null && unit.task !is null
                    && (!aiMilitaryMgr.IsSquadCombatRetreat(unit.task)
                        || SeaCombat::LightAssaultUnit(unit.id))) return false;
            }
        }
        return true;
    }
    bool FleetLegRelease(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g);
        return s is null || !s.joined.exists(""+g.serial) || s.legRelease;
    }
    void UpdateFleetLegRelease(Squad@ s) {
        s.legRelease=false;
        if (s is null || !s.attacking) return;
        bool hasContinuation=false;
        int fleetShips=0, arrivedShips=0;
        array<string>@ ids=s.joined.getKeys();
        for (uint i=0;i<ids.length();++i) {
            SeaOperations::Cohort@ g=SeaOperations::BySerial(int(parseInt(ids[i])));
            if (g is null || !SeaOperations::SurfaceCombat(g) || !g.legTransit) continue;
            const int ships=g.ids.length();
            fleetShips+=ships;
            if (!g.legCut) { arrivedShips+=ships; continue; }
            hasContinuation=true;
            CCircuitUnit@ lead=g.ids.length()>0 ? ai.GetTeamUnit(g.ids[0]) : null;
            if (lead !is null && g.route !is null && !g.route.IsDead()
                && g.route.IsAtEnd(lead)) arrivedShips+=ships;
        }
        s.legRelease=hasContinuation && SeaMath::SquadLegReady(arrivedShips,fleetShips,
            Global::RoleSettings::Sea::SquadLegReleaseShare);
    }
    // An aborted squad's cohorts withdraw to rear staging; the enemy that caused
    // the abort must not pull them back into the fight on the way.
    bool FallingBack(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null && s.falling.exists(""+g.serial);
    }
    bool IsLead(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null && s.attacking && s.lead==g.serial;
    }
    bool Defending(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null && s.defenders.exists(""+g.serial);
    }
    bool DefensePoint(SeaOperations::Cohort@ g,AIFloat3 &out point) {
        Squad@ s=Of(g);
        point=s is null ? AIFloat3(-1,0,-1) : s.defensePoint;
        return s !is null && Defending(g);
    }
    bool FleetDefensePoint(SeaOperations::Cohort@ g,AIFloat3 &out point) {
        Squad@ s=Of(g);
        point=s is null ? AIFloat3(-1,0,-1) : s.defensePoint;
        return s !is null && s.attacking && Defending(g) && s.defenseTeam>=0
            && point.x>=0 && point.z>=0;
    }
    bool RecoveryPoint(int body,AIFloat3 &out point) {
        Squad@ s;
        point=AIFloat3(-1,0,-1);
        if (!squads.get(""+body,@s) || s is null || !s.present) return false;
        if (s.pressureState==0 && !s.regrouping && !s.retreating) return false;
        point=s.pressureState>0 ? s.pressurePoint
            : s.regrouping ? s.regroupPoint : HoldPoint(s);
        return point.x>=0 && point.z>=0;
    }
    int RecoveryLaneSide(int body,const AIFloat3 &in target) {
        Squad@ s;
        if (!squads.get(""+body,@s) || s is null || !s.present || !s.hasStages
            || s.stageRoute.length()<2) return 2;
        const float length=RouteLength(s.stageRoute);
        if (length<=0) return 2;
        // -1: fleet already passed; 0: alongside; +1: target ahead; 2: no lane.
        return SeaMath::RecoveryLaneSide(
            RouteProgress(s.stageRoute,s.leadCentre)*length,
            RouteProgress(s.stageRoute,target)*length,
            Global::RoleSettings::Sea::RecoveryPassedMargin);
    }
    int State(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g);
        if (s is null || !s.attacking || !s.joined.exists(""+g.serial)) return Gather;
        if (s.pressureState>0) return Pressure;
        return s.regrouping ? Regroup : Attack;
    }
    AIFloat3 HoldPoint(Squad@ s) { return s.rally; }
    AIFloat3 Rally(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g);
        if (s is null || !s.hasRally) return g.centre;
        return FallingBack(g) ? PreferredStage(s,true) : HoldPoint(s);
    }
    AIFloat3 RegroupPoint(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null ? s.regroupPoint : g.centre;
    }
    AIFloat3 PressurePoint(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null ? s.pressurePoint : g.centre;
    }
    // The joined fleet's strategic target is advisory to UI diagnostics;
    // each hull cohort retains its own in-range firing target.
    int Target(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g);
        if (s is null || !s.attacking || !s.joined.exists(""+g.serial)) return -1;
        return s.target;
    }
    void SetTarget(SeaOperations::Cohort@ g,int target,const AIFloat3 &in goal) {
        Squad@ s=Of(g);
        if (s is null || s.lead!=g.serial || (s.target==target && MapHelpers::SqDist(s.leadGoal,goal)<16.0f*16.0f)) return;
        s.target=target;
        s.leadGoal=goal;
        s.summaryFrame=-100000;
        Publish(s);
    }
    AIFloat3 LeadGoal(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g); return s !is null ? s.leadGoal : g.centre;
    }
    AIFloat3 FleetAttackPoint(SeaOperations::Cohort@ g,const AIFloat3 &in target,
        bool targetSub) {
        Squad@ s=Of(g);
        if (s is null) return target;
        float minimumRange=1e30f;
        array<string>@ ids=s.joined.getKeys();
        for (uint i=0;i<ids.length();++i) {
            SeaOperations::Cohort@ member=SeaOperations::BySerial(int(parseInt(ids[i])));
            if (member is null || !SeaOperations::SurfaceCombat(member)) continue;
            const CCircuitDef@ definition=ai.GetCircuitDef(member.defId);
            if (definition is null) continue;
            const bool torpedoes=definition.HasSurfToWater() || definition.HasSubToWater();
            const bool surfaceGun=definition.HasSurfToLand();
            const int slot=SeaMath::NavalRangeSlot(targetSub,false,torpedoes,surfaceGun);
            const float range=definition.GetMaxRange(slot);
            if (range>0 && range<minimumRange) minimumRange=range;
        }
        if (minimumRange==1e30f) return target;
        const float distance=sqrt(MapHelpers::SqDist(s.leadCentre,target));
        const float desired=AiMax(64.0f,SeaMath::ApproachRange(minimumRange,0,false));
        if (distance<=desired) return s.leadCentre;
        return target+(s.leadCentre-target)*(desired/distance);
    }
    // The lead of a squad whose fleet left sight sails to its last position.
    bool RememberedGoal(SeaOperations::Cohort@ g,AIFloat3 &out goal) {
        goal=g is null ? AIFloat3(0,0,0) : g.centre;
        return false;
    }
    bool Safe(const AIFloat3 &in p) {
        return aiBattle.SurfThreat(p)<=Global::RoleSettings::Sea::SquadSafeThreat;
    }
    bool EnemyClear(int body,const AIFloat3 &in p) {
        const float clearance=Global::RoleSettings::Sea::RallyEnemyClearance;
        if (clearance<=0) return true;
        const int contacts=SeaOperations::CaptureContacts();
        for (int i=0;i<contacts;++i) {
            if (SeaOperations::contactSnapshot[i].body!=body
                || (SeaOperations::contactSnapshot[i].flags&(1|128))!=0) continue;
            if (MapHelpers::SqDist(p,SeaOperations::contactSnapshot[i].position)
                <=clearance*clearance) return false;
        }
        return true;
    }
    bool RallySafe(Squad@ s,const AIFloat3 &in p) {
        if (s is null || !Safe(p)) return false;
        if (s.rallyEnemyFrame!=ai.frame) return EnemyClear(s.body,p);
        const float clearance=Global::RoleSettings::Sea::RallyEnemyClearance;
        if (clearance<=0) return true;
        for (uint i=0;i<s.rallyEnemies.length();++i)
            if (MapHelpers::SqDist(p,s.rallyEnemies[i])<=clearance*clearance)
                return false;
        return true;
    }
    bool RallySafe(int body,const AIFloat3 &in p) {
        if (!Safe(p)) return false;
        Squad@ s;
        if (squads.get(""+body,@s) && s !is null && s.rallyEnemyFrame==ai.frame)
            return RallySafe(s,p);
        return EnemyClear(body,p);
    }
    void RefreshRallyEnemies(Squad@ s) {
        if (s is null || s.rallyEnemyFrame==ai.frame) return;
        s.rallyEnemyFrame=ai.frame;
        s.rallyEnemies.resize(0);
        const int contacts=SeaOperations::RefreshContacts();
        for (int i=0;i<contacts;++i) {
            if (SeaOperations::contactSnapshot[i].body!=s.body
                || (SeaOperations::contactSnapshot[i].flags&(1|128))!=0) continue;
            s.rallyEnemies.insertLast(SeaOperations::contactSnapshot[i].position);
        }
        if (LOG_LEVEL>=2) {
            float nearest=1.0e30f;
            for (uint i=0;i<s.rallyEnemies.length();++i)
                nearest=AiMin(nearest,sqrt(MapHelpers::SqDist(
                    s.rallyEnemies[i],s.hasRally ? s.rally : s.leadCentre)));
            GenericHelpers::LogUtil("[SEA][RallySafety] body="+s.body
                +" enemies="+s.rallyEnemies.length()
                +" nearest="+int(nearest==1.0e30f ? -1 : nearest),2);
        }
    }
    bool CheckpointSafe(const AIFloat3 &in p) {
        if (!Safe(p)) return false;
        const float radius=Global::RoleSettings::Sea::CheckpointThreatRadius;
        if (radius<=0) return true;
        const int count=aiBattle.GetSeaForceCount();
        for (int i=0;i<count;++i) {
            if ((aiBattle.GetSeaForceFlags(i)&1)!=0) continue;
            if (MapHelpers::SqDist(p,aiBattle.GetSeaForcePos(i))<=radius*radius) return false;
        }
        return true;
    }
    bool CheckpointSafe(int body,const AIFloat3 &in p) {
        return CheckpointSafe(p) && RallySafe(body,p);
    }
    void ReadyValue(SeaOperations::Cohort@ g,float &out power,float &out metal,
        int &out ships,int &out firstUnit) {
        power=0; metal=0; ships=0; firstUnit=-1;
        if (g is null) return;
        const CCircuitDef@ definition=ai.GetCircuitDef(g.defId);
        if (definition is null) return;
        for (uint i=0;i<g.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(g.ids[i]);
            if (unit is null) continue;
            const bool retreating=unit.task !is null
                && unit.task.GetType()==int(Task::Type::RETREAT);
            const float health=unit.GetHealthPercent();
            if (!SeaMath::SquadShipReady(retreating,health,
                Global::RoleSettings::Sea::ForwardRepairHealth)) continue;
            power+=definition.power*health;
            metal+=definition.costM*health;
            if (firstUnit<0) firstUnit=unit.id;
            ++ships;
        }
    }
    void CurrentReadyValue(Squad@ s,SeaOperations::Cohort@ g,float &out power,
        float &out metal,int &out ships,int &out firstUnit) {
        if (s is null || g is null || s.readyFrame!=ai.frame) {
            ReadyValue(g,power,metal,ships,firstUnit);
            return;
        }
        const string key=""+g.serial;
        if (!s.readyPower.get(key,power) || !s.readyMetal.get(key,metal)
            || !s.readyShips.get(key,ships) || !s.readyFirst.get(key,firstUnit)) {
            ReadyValue(g,power,metal,ships,firstUnit);
        }
    }
    void MemberState(SeaOperations::Cohort@ g,int &out live,int &out repairing) {
        live=0; repairing=0;
        if (g is null) return;
        for (uint i=0;i<g.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(g.ids[i]);
            if (unit is null) continue;
            ++live;
            const bool retreating=unit.task !is null
                && unit.task.GetType()==int(Task::Type::RETREAT);
            if (retreating || unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth)
                ++repairing;
        }
    }
    float RouteLength(const array<AIFloat3>& in route) {
        float length=0;
        for (uint i=1;i<route.length();++i) length+=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
        return length;
    }
    AIFloat3 RoutePoint(const array<AIFloat3>& in route,float fraction) {
        if (route.length()==0) return AIFloat3(-1,0,-1);
        if (fraction<=0) return route[0];
        if (fraction>=1) return route[route.length()-1];
        const float total=RouteLength(route), wanted=total*fraction;
        float travelled=0;
        for (uint i=1;i<route.length();++i) {
            const float length=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
            if (travelled+length>=wanted && length>0)
                return route[i-1]+(route[i]-route[i-1])*((wanted-travelled)/length);
            travelled+=length;
        }
        return route[route.length()-1];
    }
    void RouteProjection(const array<AIFloat3>& in route,const AIFloat3 &in point,
        AIFloat3 &out projected,float &out progress,float &out distance) {
        projected=route.length()>0 ? route[0] : AIFloat3(-1,0,-1);
        progress=0; distance=1.0e30f;
        const float total=RouteLength(route);
        if (total<=0) return;
        float travelled=0;
        for (uint i=1;i<route.length();++i) {
            const AIFloat3 delta=route[i]-route[i-1];
            const float lengthSquared=delta.x*delta.x+delta.z*delta.z;
            if (lengthSquared<=0) continue;
            const float t=AiMax(0.0f,AiMin(1.0f,((point.x-route[i-1].x)*delta.x
                +(point.z-route[i-1].z)*delta.z)/lengthSquared));
            const AIFloat3 on=route[i-1]+delta*t;
            const float candidateDistance=MapHelpers::SqDist(point,on);
            if (candidateDistance<distance) {
                distance=candidateDistance;
                projected=on;
                progress=(travelled+sqrt(lengthSquared)*t)/total;
            }
            travelled+=sqrt(lengthSquared);
        }
    }
    float RouteProgress(const array<AIFloat3>& in route,const AIFloat3 &in point) {
        AIFloat3 projected;
        float progress=0,distance=0;
        RouteProjection(route,point,projected,progress,distance);
        return progress;
    }
    void ClearCheckpoints(Squad@ s) {
        s.checkpointPoints.resize(0); s.checkpointMexes.resize(0);
        s.checkpointProgress.resize(0); s.checkpointFrame=-100000;
        s.checkpointSignature="";
    }
    void RefreshCheckpoints(Squad@ s) {
        if (s is null || !s.present || !s.hasStages || s.stageRoute.length()<2) return;
        if (ai.frame-s.checkpointFrame<AiMax(1,
            Global::RoleSettings::Sea::CheckpointRefreshSeconds)*SECOND) {
            return;
        }
        s.checkpointFrame=ai.frame;
        // Builder callbacks cover normal construction, but gifts, supplied
        // fixtures, save/load and role switches can bypass that lifecycle.
        // Reconcile only at this bounded snapshot cadence, never per unit tick.
        array<Id>@ ownedIds=ai.GetOwnedUnitIds();
        for (uint i=0;i<ownedIds.length();++i) {
            CCircuitUnit@ owned=ai.GetTeamUnit(ownedIds[i]);
            if (owned !is null && owned.GetBuildProgress()>=1.0f
                && owned.circuitDef.GetExtractsMetal()>0.0f)
                Economy::MexTracker::RegisterMex(owned.GetPos(ai.frame));
        }
        array<AIFloat3> points,mexes;
        array<float> progress;
        const float total=RouteLength(s.stageRoute);
        if (total<=0) { ClearCheckpoints(s); return; }
        for (uint i=0;i<Economy::MexTracker::myMexes.length();++i) {
            const AIFloat3 mex=Economy::MexTracker::myMexes[i].pos;
            if (aiBattle.Height(mex)>=0 || aiBattle.WaterBody(mex,false)!=s.body) continue;
            AIFloat3 projected;
            float at=0,lateralSquared=0;
            RouteProjection(s.stageRoute,mex,projected,at,lateralSquared);
            if (projected.x<0
                || lateralSquared>Global::RoleSettings::Sea::CheckpointLaneRadius
                    *Global::RoleSettings::Sea::CheckpointLaneRadius
                || at<Global::RoleSettings::Sea::CheckpointMinimumProgress
                || aiBattle.WaterBody(projected,false)!=s.body
            ) continue;
            points.insertLast(projected); mexes.insertLast(mex); progress.insertLast(at);
        }
        for (uint i=1;i<progress.length();++i) {
            uint at=i;
            while (at>0 && progress[at-1]>progress[at]) {
                const float swapProgress=progress[at]; progress[at]=progress[at-1]; progress[at-1]=swapProgress;
                const AIFloat3 swapPoint=points[at]; points[at]=points[at-1]; points[at-1]=swapPoint;
                const AIFloat3 swapMex=mexes[at]; mexes[at]=mexes[at-1]; mexes[at-1]=swapMex;
                --at;
            }
        }
        s.checkpointPoints.resize(0); s.checkpointMexes.resize(0); s.checkpointProgress.resize(0);
        float previous=-1.0f;
        const float minimum=Global::RoleSettings::Sea::CheckpointMinimumProgress;
        const float spacing=Global::RoleSettings::Sea::CheckpointSpacing/AiMax(1.0f,total);
        for (uint i=0;i<progress.length();++i) {
            if (!SeaMath::CheckpointSpaced(progress[i],previous,minimum,spacing)) continue;
            s.checkpointPoints.insertLast(points[i]);
            s.checkpointMexes.insertLast(mexes[i]);
            s.checkpointProgress.insertLast(progress[i]);
            previous=progress[i];
        }
        string signature="";
        for (uint i=0;i<s.checkpointProgress.length();++i)
            signature+=int(s.checkpointProgress[i]*1000.0f)+":"+int(s.checkpointMexes[i].x)
                +","+int(s.checkpointMexes[i].z)+";";
        if (signature!=s.checkpointSignature) {
            s.checkpointSignature=signature;
            const int last=int(s.checkpointPoints.length())-1;
            GenericHelpers::LogUtil("[SEA][Checkpoint] team="+ai.teamId+" body="+s.body
                +" count="+s.checkpointPoints.length()+" rally="
                +(last>=0 ? int(s.checkpointPoints[last].x)+","+int(s.checkpointPoints[last].z)
                    : "-1,-1"),1);
        }
    }
    bool CheckpointRallyAt(Squad@ s,float fleetProgress,
        const AIFloat3 &in fallback,AIFloat3 &out point,bool probeNewest=false) {
        point=fallback;
        if (s is null) return false;
        RefreshCheckpoints(s);
        const int first=probeNewest
            ? int(s.checkpointPoints.length())-1
            : SeaMath::CheckpointBehind(s.checkpointProgress,fleetProgress);
        for (int selected=first;selected>=0;--selected) {
            if (selected>=int(s.checkpointPoints.length())) continue;
            const AIFloat3 candidate=s.checkpointPoints[selected];
            if (candidate.x<0 || aiBattle.WaterBody(candidate,false)!=s.body
                || !CheckpointSafe(s.body,candidate)) continue;
            point=candidate;
            return true;
        }
        return false;
    }
    bool CheckpointRally(Squad@ s,const AIFloat3 &in fallback,AIFloat3 &out point,
        bool probeNewest=false) {
        return CheckpointRallyAt(s,s is null ? -1.0f : StageProgress(s),fallback,point,
            probeNewest);
    }
    bool RallyForBody(int body,const array<AIFloat3>& in route,
        const AIFloat3 &in fleetPoint,const AIFloat3 &in fallback,AIFloat3 &out point,
        bool probeNewest=false) {
        point=fallback;
        if (route.length()<2) return false;
        Squad@ s;
        if (!squads.get(""+body,@s) || s is null) {
            @s=Squad();
            s.body=body;
            squads.set(""+body,@s);
        }
        s.present=true;
        if (s.stageRoute.length()<2) {
            s.stageRoute.resize(0);
            for (uint i=0;i<route.length();++i) s.stageRoute.insertLast(route[i]);
            s.stageAnchor=route[0];
        }
        array<AIFloat3> laneRoute;
        if (!s.hasStages && AssignedLaneRoute(body,route[0],laneRoute)) {
            s.stageRoute.resize(0);
            for (uint i=0;i<laneRoute.length();++i) s.stageRoute.insertLast(laneRoute[i]);
            s.stageAnchor=laneRoute[0]; s.stageEnemy=laneRoute[laneRoute.length()-1];
            s.hasStages=true; s.checkpointFrame=-100000;
        }
        if (!s.hasStages) { s.hasStages=true; s.checkpointFrame=-100000; }
        RefreshRallyEnemies(s);
        if (CheckpointRallyAt(s,RouteProgress(s.stageRoute,fleetPoint),fallback,point,
            probeNewest)) return true;
        const float step=AiMax(0.01f,Global::RoleSettings::Sea::SquadRallyThreatStep);
        float progress=RouteProgress(s.stageRoute,fallback);
        while (progress>=0) {
            const AIFloat3 candidate=RoutePoint(s.stageRoute,progress);
            if (RallySafe(s,candidate)) {
                point=candidate;
                return true;
            }
            if (progress<=0) break;
            progress=AiMax(0.0f,progress-step);
        }
        return false;
    }
    AIFloat3 HarborAnchor(Squad@ s,const AIFloat3 &in fallback) {
        AIFloat3 best(-1,0,-1); float nearest=1e30f; s.stageHarbor=-1;
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (yard is null || yard.GetBuildProgress()<1 || !SeaEconomy::Yard(yard.circuitDef)
                || aiBattle.WaterBody(yard.GetPos(ai.frame),false)!=s.body) continue;
            const AIFloat3 at=yard.GetPos(ai.frame);
            const float distance=MapHelpers::SqDist(at,Global::Map::StartPos);
            if (distance<nearest) { nearest=distance; best=at; s.stageHarbor=yard.id; }
        }
        if (best.x>=0) return best;
        if (aiBattle.WaterBody(Global::Map::StartPos,false)==s.body) return Global::Map::StartPos;
        return fallback;
    }
    AIFloat3 EnemyWater(int body,const AIFloat3 &in start) {
        for (int ring=0;ring<=12;++ring) for (int spoke=0;spoke<16;++spoke) {
            const float a=float(spoke)*6.2831853f/16.0f, distance=float(ring)*128.0f;
            const AIFloat3 point(start.x+cos(a)*distance,0,start.z+sin(a)*distance);
            if (point.x<0 || point.z<0 || point.x>=AiTerrainWidth() || point.z>=AiTerrainHeight()) continue;
            if (ValidEndpoint(body,point)) return point;
        }
        return AIFloat3(-1,0,-1);
    }
    bool ValidEndpoint(int body,const AIFloat3 &in point) {
        return body>=0 && SeaMath::NavalEndpointValid(
            point.x,point.z,float(AiTerrainWidth()),float(AiTerrainHeight()),
            aiBattle.Height(point),aiBattle.WaterBody(point,false),body,64.0f);
    }
    bool EnemySeaStart(const AIFloat3 &in start) {
        if (Global::Map::Config.StartSpots is null) return false;
        const int index=MapHelpers::NearestSpotIdx(start,Global::Map::Config.StartSpots);
        return index>=0 && index<int(Global::Map::Config.StartSpots.length())
            && Global::Map::Config.StartSpots[index].aiRole==AiRole::SEA
            && start.SqDistance2D(Global::Map::Config.StartSpots[index].pos)<=512.0f*512.0f;
    }
    bool InsertEndpoint(int body,array<AIFloat3> &inout endpoints,const AIFloat3 &in point) {
        if (!ValidEndpoint(body,point)) return false;
        for (uint i=0;i<endpoints.length();++i)
            if (MapHelpers::SqDist(endpoints[i],point)<=256.0f*256.0f) return false;
        endpoints.insertLast(point);
        return true;
    }
    int EndpointIndex(const array<AIFloat3>& in endpoints,const AIFloat3 &in point) {
        for (uint i=0;i<endpoints.length();++i)
            if (MapHelpers::SqDist(endpoints[i],point)<=256.0f*256.0f) return int(i);
        return -1;
    }
    bool EnemyShipyardEndpoints(int body,array<AIFloat3> &out endpoints,bool allowMemory=false) {
        endpoints.resize(0);
        const int contacts=aiBattle.GetSeaForceCount();
        const int passes=allowMemory ? 2 : 1;
        for (int pass=0;pass<passes;++pass) {
            for (int i=0;i<contacts;++i) {
                const int flags=aiBattle.GetSeaForceFlags(i);
                if ((flags&1)!=0 || aiBattle.GetSeaForceBody(i)!=body
                    || (flags&8)==0 || (flags&32)==0
                    || (((flags&128)!=0) != (pass==1))) continue;
                CCircuitDef@ definition=ai.GetCircuitDef(aiBattle.GetSeaForceDefId(i));
                if (definition is null
                    || (!UnitHelpers::IsT1Shipyard(definition.GetName())
                        && !UnitHelpers::IsT2Shipyard(definition.GetName()))) continue;
                InsertEndpoint(body,endpoints,aiBattle.GetSeaForcePos(i));
            }
            if (endpoints.length()>0) return true;
        }
        return false;
    }
    bool OwnsForwardEndpoint(const AIFloat3 &in point,
        const AIFloat3 &in axisStart,const AIFloat3 &in axisEnd) {
        array<Team::Roster::Entry@>@ seats=CoverageLanes::Seats(AiRole::SEA);
        if (seats.length()<=1) return true;
        array<int> teams;
        array<float> sides;
        for (uint i=0;i<seats.length();++i) {
            teams.insertLast(seats[i].teamId);
            sides.insertLast(CoverageLanes::Side(seats[i].startPos,axisStart,axisEnd));
        }
        const int owner=SeaMath::ClosestLateralSeat(
            teams,sides,CoverageLanes::Side(point,axisStart,axisEnd),ai.teamId);
        return owner==ai.teamId;
    }
    void SortEndpoints(array<AIFloat3> &inout endpoints,
        const AIFloat3 &in axisStart,const AIFloat3 &in axisEnd) {
        for (uint i=1;i<endpoints.length();++i) {
            const AIFloat3 point=endpoints[i]; uint at=i;
            while (at>0 && CoverageLanes::Side(endpoints[at-1],axisStart,axisEnd)
                >CoverageLanes::Side(point,axisStart,axisEnd)) {
                endpoints[at]=endpoints[at-1]; --at;
            }
            endpoints[at]=point;
        }
    }
    bool DedicatedEndpoints(int body,array<AIFloat3> &out endpoints,bool &out shipyard) {
        endpoints.resize(0);
        shipyard=false;
        AIFloat3 axisStart,axisEnd;
        CoverageLanes::Load();
        if (!CoverageLanes::Axis(axisStart,axisEnd)) return false;
        array<AIFloat3>@ starts=Lanes::EnemyStarts();
        for (uint i=0;i<starts.length();++i) {
            if (!EnemySeaStart(starts[i])) continue;
            const AIFloat3 water=EnemyWater(body,starts[i]);
            if (water.x>=0) InsertEndpoint(body,endpoints,water);
        }
        // Dedicated map start locations are authoritative even when the
        // lobby's actual spawn is offset from the configured map spot.
        if (Global::Map::Config.StartSpots !is null) {
            for (uint i=0;i<Global::Map::Config.StartSpots.length();++i) {
                const StartSpot@ spot=Global::Map::Config.StartSpots[i];
                if (spot is null || spot.aiRole!=AiRole::SEA
                    || aiSetupMgr.EnemyStartBoxAt(spot.pos)!=1) continue;
                const AIFloat3 water=EnemyWater(body,spot.pos);
                if (water.x>=0) InsertEndpoint(body,endpoints,water);
            }
        }
        SortEndpoints(endpoints,axisStart,axisEnd);
        array<AIFloat3> ownedYards;
        array<AIFloat3> shipyards;
        if (EnemyShipyardEndpoints(body,shipyards,endpoints.length()==0)) {
            for (uint i=0;i<shipyards.length();++i)
                if (OwnsForwardEndpoint(shipyards[i],axisStart,axisEnd))
                    ownedYards.insertLast(shipyards[i]);
        }
        if (endpoints.length()==0) {
            if (ownedYards.length()==0) return false;
            SortEndpoints(ownedYards,axisStart,axisEnd);
            for (uint i=0;i<ownedYards.length();++i) endpoints.insertLast(ownedYards[i]);
            shipyard=true;
            return true;
        }
        if (ownedYards.length()==0) return true;
        int rank=0,count=1;
        CoverageLanes::Seat(AiRole::SEA,axisStart,axisEnd,rank,count);
        const int selected=SeaMath::AssignedSector(rank,count,int(endpoints.length()));
        if (selected<0 || selected>=int(endpoints.length())) return true;
        int nearest=0;
        float distance=MapHelpers::SqDist(ownedYards[0],endpoints[uint(selected)]);
        for (uint i=1;i<ownedYards.length();++i) {
            const float candidate=MapHelpers::SqDist(ownedYards[i],endpoints[uint(selected)]);
            if (candidate<distance) { distance=candidate; nearest=int(i); }
        }
        // Preserve the complete enemy start table and replace exactly this
        // SEA seat's slot. A one-entry shipyard list would make every lane use
        // the same AssignedSector(0), collapsing the whole allied SEA line.
        endpoints[uint(selected)]=ownedYards[uint(nearest)];
        shipyard=true;
        return true;
    }
    bool DedicatedAssignment(int body,AIFloat3 &out endpoint,array<AIFloat3> &out endpoints,
        int &out selected) {
        endpoint=AIFloat3(-1,0,-1); endpoints.resize(0); selected=-1;
        if (!Global::RoleSettings::Sea::SquadOpposingStarts) return false;
        const string key=""+body;
        EndpointAssignment@ cached;
        if (endpointAssignments.get(key,@cached) && cached !is null
            && ai.frame-cached.refreshFrame<SECOND && ValidEndpoint(body,cached.goal)
            && cached.selected>=0 && cached.selected<int(cached.endpoints.length())) {
            endpoint=cached.goal; selected=cached.selected;
            for (uint i=0;i<cached.endpoints.length();++i) endpoints.insertLast(cached.endpoints[i]);
            return selected>=0;
        }
        bool shipyard=false;
        if (!DedicatedEndpoints(body,endpoints,shipyard)) return false;
        AIFloat3 axisStart,axisEnd; int rank=0,count=1;
        if (!CoverageLanes::Axis(axisStart,axisEnd)) return false;
        CoverageLanes::Seat(AiRole::SEA,axisStart,axisEnd,rank,count);
        const int priorEndpoints=cached !is null ? int(cached.endpoints.length()) : 0;
        if (cached !is null && cached.shipyard && shipyard) {
            array<AIFloat3> ordered;
            for (uint i=0;i<cached.endpoints.length();++i)
                if (EndpointIndex(endpoints,cached.endpoints[i])>=0)
                    InsertEndpoint(body,ordered,cached.endpoints[i]);
            for (uint i=0;i<endpoints.length();++i) InsertEndpoint(body,ordered,endpoints[i]);
            endpoints.resize(0);
            for (uint i=0;i<ordered.length();++i) endpoints.insertLast(ordered[i]);
            selected=EndpointIndex(endpoints,cached.goal);
        }
        if (selected<0) selected=SeaMath::AssignedSector(rank,count,int(endpoints.length()));
        if (selected<0 || selected>=int(endpoints.length())) return false;
        endpoint=endpoints[selected];
        const bool changed=cached is null || cached.shipyard!=shipyard
            || cached.selected!=selected
            || cached.endpoints.length()!=endpoints.length()
            || MapHelpers::SqDist(cached.goal,endpoint)>1.0f;
        const bool restored=cached !is null && cached.shipyard && !shipyard;
        const AIFloat3 previousGoal=cached is null ? AIFloat3(-1,0,-1) : cached.goal;
        @cached=EndpointAssignment(); cached.goal=endpoint; cached.selected=selected;
        cached.refreshFrame=ai.frame; cached.shipyard=shipyard;
        for (uint i=0;i<endpoints.length();++i) cached.endpoints.insertLast(endpoints[i]);
        endpointAssignments.set(key,@cached);
        if (shipyard && endpoints.length()>uint(priorEndpoints)) {
            GenericHelpers::LogUtil("[SEA][Endpoint] secondary body="+body
                +" bases="+endpoints.length()+" primary="
                +int(endpoint.x)+","+int(endpoint.z),1);
        }
        if (restored) {
            GenericHelpers::LogUtil("[SEA][Endpoint] restored team="+ai.teamId
                +" body="+body+" from="+int(previousGoal.x)+","+int(previousGoal.z)
                +" to="+int(endpoint.x)+","+int(endpoint.z),1);
        }
        if (changed) GenericHelpers::LogUtil("[SEA][Endpoint] team="+ai.teamId+" body="+body
            +" seat="+rank+"/"+count+" endpoint="+selected+"/"+endpoints.length()
            +" source="+(shipyard ? "shipyard" : "start")
            +" goal="+int(endpoint.x)+","+int(endpoint.z),1);
        return true;
    }
    bool OpposingEndpoints(Squad@ s,AIFloat3 &out endpoint) {
        endpoint=AIFloat3(-1,0,-1);
        if (!Global::RoleSettings::Sea::SquadOpposingStarts) return false;
        s.sectorEndpoints.resize(0); s.assignedEndpoint=-1;
        return DedicatedAssignment(s.body,endpoint,s.sectorEndpoints,s.assignedEndpoint);
    }
    bool AssignedLaneRoute(int body,const AIFloat3 &in from,
        array<AIFloat3> &out route) {
        route.resize(0);
        AIFloat3 endpoint(-1,0,-1);
        array<AIFloat3> endpoints;
        int selected=-1;
        if (!DedicatedAssignment(body,endpoint,endpoints,selected)) return false;
        AIFloat3 axisStart,axisEnd;
        int rank=0,count=1;
        CoverageLanes::Load();
        if (!CoverageLanes::Axis(axisStart,axisEnd)) return false;
        CoverageLanes::Seat(AiRole::SEA,axisStart,axisEnd,rank,count);
        const float share=(float(rank)+.5f)/float(AiMax(1,count));
        array<AIFloat3>@ assigned=CoverageLanes::Route(
            from,endpoint,axisStart,axisEnd,Lanes::NAVAL,share,count);
        if (assigned is null || assigned.length()<2) return false;
        for (uint i=0;i<assigned.length();++i) route.insertLast(assigned[i]);
        return route.length()>1;
    }
    AIFloat3 LaneAdvanceFocus(int body,const AIFloat3 &in fleetPoint,const AIFloat3 &in fallback) {
        // A split fleet's centre can be on land. Project it onto the same
        // cached lane as the yards instead of routing from that moving point.
        const AIFloat3 mouth=SeaLanes::SharedMouth(null,body);
        array<AIFloat3> route;
        if (!AssignedLaneRoute(body,mouth.x>=0 ? mouth : fleetPoint,route)) return fallback;
        const float length=RouteLength(route);
        if (length<=0) return fallback;
        float step=Global::RoleSettings::Sea::FleetLegLength;
        if (step<=0) step=Global::RoleSettings::Sea::FleetLaneCorridor;
        const float target=AiMin(length,RouteProgress(route,fleetPoint)*length+AiMax(64.0f,step));
        float travelled=0;
        for (uint i=1;i<route.length();++i) {
            travelled+=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
            if (travelled>=target) return route[i];
        }
        return route[route.length()-1];
    }
    void ConfigureStages(Squad@ s,const AIFloat3 &in fallback) {
        const AIFloat3 anchor=HarborAnchor(s,fallback);
        if (ai.frame<s.stageRetry) return;
        // Enemy starts and the terrain path are immutable for this game. Once
        // configured, only a materially moved/new harbor causes another
        // terrain route search.
        if (s.hasStages && MapHelpers::SqDist(anchor,s.stageAnchor)<=256.0f*256.0f) return;
        AIFloat3 endpoint(-1,0,-1); float nearest=1e30f;
        if (!OpposingEndpoints(s,endpoint)) {
            array<AIFloat3>@ starts=Lanes::EnemyStarts();
            for (uint i=0;i<starts.length();++i) {
                const AIFloat3 water=EnemyWater(s.body,starts[i]);
                if (water.x<0) continue;
                const float distance=MapHelpers::SqDist(anchor,water);
                if (distance<nearest) { nearest=distance; endpoint=water; }
            }
        }
        if (anchor.x<0 || endpoint.x<0) {
            s.hasStages=false; s.stageRetry=ai.frame+30*SECOND;
            return;
        }
        array<AIFloat3>@ route=null;
        if (s.assignedEndpoint>=0) {
            AIFloat3 a,b; int rank=0,count=1;
            CoverageLanes::Load();
            if (CoverageLanes::Axis(a,b)) {
                CoverageLanes::Seat(AiRole::SEA,a,b,rank,count);
                const float share=(float(rank)+.5f)/float(AiMax(1,count));
                @route=CoverageLanes::Route(anchor,endpoint,a,b,Lanes::NAVAL,share,count);
            }
        }
        if (route is null || route.length()<2)
            @route=aiBattle.GetTerrainRoute(anchor,endpoint,5,10,1,3,1000000);
        if (route.length()==0 || RouteLength(route)<=0) {
            s.hasStages=false; s.stageRetry=ai.frame+30*SECOND;
            return;
        }
        s.stageRoute.resize(0);
        for (uint i=0;i<route.length();++i) s.stageRoute.insertLast(route[i]);
        s.stageAnchor=anchor; s.stageEnemy=endpoint; s.stageFraction=.25f; s.stageSince=ai.frame;
        s.rearStage=RoutePoint(s.stageRoute,.25f);
        s.midStage=RoutePoint(s.stageRoute,.5f);
        s.hasStages=Safe(s.rearStage) && Safe(s.midStage)
            && aiBattle.WaterBody(s.rearStage,false)==s.body
            && aiBattle.WaterBody(s.midStage,false)==s.body;
        if (!s.hasStages) {
            s.stageRoute.resize(0);
            s.stageRetry=ai.frame+30*SECOND;
            ClearCheckpoints(s);
        } else {
            s.stageRetry=0;
            s.checkpointFrame=-100000;
        }
    }
    int LaneDistance(int body,const AIFloat3 &in target) {
        AIFloat3 axisStart,axisEnd;
        CoverageLanes::Load();
        if (CoverageLanes::Axis(axisStart,axisEnd)) {
            array<Team::Roster::Entry@>@ seats=CoverageLanes::Seats(AiRole::SEA);
            int own=-1,count=1;
            CoverageLanes::Seat(AiRole::SEA,axisStart,axisEnd,own,count);
            if (count>1 && seats.length()>1) {
                Team::Roster::Entry@ nearest=null;
                float best=1e30f;
                const float targetSide=CoverageLanes::Side(target,axisStart,axisEnd);
                for (uint i=0;i<seats.length();++i) {
                    const float distance=abs(CoverageLanes::Side(
                        seats[i].startPos,axisStart,axisEnd)-targetSide);
                    if (distance<best) { best=distance; @nearest=seats[i]; }
                }
                if (nearest !is null) {
                    int candidate=0,seatCount=1;
                    CoverageLanes::SeatOf(nearest.teamId,nearest.startPos,
                        AiRole::SEA,axisStart,axisEnd,candidate,seatCount);
                    return candidate>=own ? candidate-own : own-candidate;
                }
            }
        }
        array<AIFloat3> endpoints; AIFloat3 endpoint(-1,0,-1); int selected=-1;
        if (!DedicatedAssignment(body,endpoint,endpoints,selected)
            || selected<0 || selected>=int(endpoints.length())) return 0;
        int nearest=0; float distance=MapHelpers::SqDist(target,endpoints[0]);
        for (uint i=1;i<endpoints.length();++i) {
            const float candidate=MapHelpers::SqDist(target,endpoints[i]);
            if (candidate<distance) { distance=candidate; nearest=int(i); }
        }
        return nearest>=selected ? nearest-selected : selected-nearest;
    }
    bool OwnsLanePosition(int body,const AIFloat3 &in target) {
        return LaneDistance(body,target)<=Global::RoleSettings::Sea::FleetHelpAdjacentLanes;
    }
    bool OwnsPosition(int body,const AIFloat3 &in target) {
        AIFloat3 axisStart,axisEnd;
        CoverageLanes::Load();
        if (CoverageLanes::Axis(axisStart,axisEnd)
            && CoverageLanes::Seats(AiRole::SEA).length()>1)
            return OwnsLanePosition(body,target);
        if (!squads.exists(""+body)) return OwnsLanePosition(body,target);
        Squad@ s;
        if (!squads.get(""+body,@s) || s is null
            || s.assignedEndpoint<0 || s.sectorEndpoints.length()==0) return OwnsLanePosition(body,target);
        int nearest=s.assignedEndpoint; float distance=MapHelpers::SqDist(target,s.sectorEndpoints[nearest]);
        for (uint i=0;i<s.sectorEndpoints.length();++i) {
            const float candidate=MapHelpers::SqDist(target,s.sectorEndpoints[i]);
            if (candidate<distance) { distance=candidate; nearest=int(i); }
        }
        const int laneDistance=nearest>=s.assignedEndpoint
            ? nearest-s.assignedEndpoint : s.assignedEndpoint-nearest;
        return laneDistance<=Global::RoleSettings::Sea::FleetHelpAdjacentLanes;
    }
    bool OwnsTarget(SeaOperations::Cohort@ g,const AIFloat3 &in target) {
        Squad@ s=Of(g);
        if (s is null || s.assignedEndpoint<0 || s.sectorEndpoints.length()==0) return true;
        const int laneDistance=LaneDistance(g.body,target);
        const bool jointHelp=s.defenseTeam>=0 && ai.frame-s.defenseFrame
            <=Global::RoleSettings::Sea::FleetJointLeaseSeconds*SECOND;
        const AIFloat3 help=s.defenseContact.x>=0
            ? s.defenseContact : s.defensePoint;
        const float helpSquared=help.x>=0
            ? MapHelpers::SqDist(target,help) : 1.0e30f;
        AIFloat3 projected;
        float progress=0,lateralSquared=0;
        if (s.stageRoute.length()>=2)
            RouteProjection(s.stageRoute,target,projected,progress,lateralSquared);
        return SeaMath::FleetLaneTargetAllowed(laneDistance,lateralSquared,
            Global::RoleSettings::Sea::FleetLaneCorridor,jointHelp,helpSquared,
            Global::RoleSettings::Sea::TaskForceRadius);
    }
    bool JointLaneCandidate(Squad@ s,AllyWave@ ally) {
        if (s is null || ally is null || !s.present || s.assignedEndpoint<0
            || ally.lane<0 || ally.laneCount!=int(s.sectorEndpoints.length())
            || ally.retreating || ally.donationTeam>=0 || ally.body!=s.body || !ally.contested
            || ally.enemyMetal<=0.0f || ally.endpoint.x<0
            || abs(ally.lane-s.assignedEndpoint)!=1
            || JointDonorPreempted(ally.team)) return false;
        const float donorPower=SquadPower(s);
        const float donorOwnEnemy=AiMax(0.0f,LaneEnemyAt(
            s.body,s.sectorEndpoints[uint(s.assignedEndpoint)]));
        const float recipientPower=AiMax(0.0f,ally.gatheredPower+ally.joinedPower);
        return SeaMath::JointLaneAttack(donorPower,donorOwnEnemy,recipientPower,ally.enemyMetal,
            Global::RoleSettings::Sea::AlliedHarborDefenseShare,
            Global::RoleSettings::Sea::FleetJointReserveRatio,
            Global::RoleSettings::Sea::FleetJointAttackRatio);
    }
    bool SectorActive(SeaOperations::Cohort@ g) {
        Squad@ s=Of(g);
        // An empty assigned sea is still owned. Falling back to the other
        // endpoint whenever our contact set is quiet makes both SEA AIs
        // bounce onto one fight and leaves the abandoned coast exposed.
        return s !is null && s.assignedEndpoint>=0;
    }
    bool AtAssignedGoal(SeaOperations::Cohort@ g,float radius) {
        AIFloat3 goal(-1,0,-1);
        return g !is null && AssignedGoalForBody(g.body,goal)
            && ValidEndpoint(g.body,goal)
            && MapHelpers::SqDist(g.centre,goal)<=radius*radius;
    }
    bool AssignedGoal(SeaOperations::Cohort@ g,AIFloat3 &out goal) {
        if (g is null) return false;
        return AssignedGoalForBody(g.body,goal);
    }
    bool AssignedGoalForBody(int body,AIFloat3 &out goal) {
        array<AIFloat3> endpoints; AIFloat3 endpoint(-1,0,-1); int selected=-1;
        if (!DedicatedAssignment(body,endpoint,endpoints,selected)) return false;
        Squad@ s;
        if (squads.get(""+body,@s) && s !is null) {
            bool changed=s.assignedEndpoint!=selected
                || s.sectorEndpoints.length()!=endpoints.length();
            for (uint i=0;!changed && i<endpoints.length();++i)
                changed=MapHelpers::SqDist(s.sectorEndpoints[i],endpoints[i])>1.0f;
            if (changed) {
                s.sectorEndpoints.resize(0);
                for (uint i=0;i<endpoints.length();++i)
                    s.sectorEndpoints.insertLast(endpoints[i]);
                s.assignedEndpoint=selected;
                s.hasStages=false;
                s.stageRetry=0;
            }
        }
        goal=endpoint;
        return true;
    }
    bool LaneMexAdvance(int body,const AIFloat3 &in fleetPoint,AIFloat3 &out goal) {
        goal=AIFloat3(-1,0,-1);
        array<AIFloat3> route;
        if (!AssignedLaneRoute(body,fleetPoint,route) || route.length()<2) return false;
        int selected=-1;
        float selectedProgress=1.0e30f;
        const int count=ai.GetMetalSpotCount();
        for (int i=0;i<count;++i) {
            const AIFloat3 mex=ai.GetMetalSpot(i);
            if (mex.x<0 || aiBattle.Height(mex)>=0
                || aiBattle.WaterBody(mex,false)!=body
                || !aiBattle.IsPassable(mex,Lanes::NAVAL)) continue;
            AIFloat3 projected;
            float progress=0,lateralSquared=0;
            RouteProjection(route,mex,projected,progress,lateralSquared);
            if (lateralSquared>Global::RoleSettings::Sea::LaneMexLaneRadius
                    *Global::RoleSettings::Sea::LaneMexLaneRadius
                || MapHelpers::SqDist(fleetPoint,mex)
                    <=Global::RoleSettings::Sea::LaneMexArrivalRadius
                        *Global::RoleSettings::Sea::LaneMexArrivalRadius
                || progress<.01f || progress>=.98f) continue;
            if (progress<selectedProgress) {
                selectedProgress=progress; selected=i;
            }
        }
        if (selected<0) return false;
        goal=ai.GetMetalSpot(selected);
        GenericHelpers::LogUtil("[SEA][LaneMex] team="+ai.teamId+" body="+body
            +" from="+int(fleetPoint.x)+","+int(fleetPoint.z)
            +" next="+int(goal.x)+","+int(goal.z)
            +" progress="+int(selectedProgress*100),1);
        return true;
    }
    bool AttackGuide(SeaOperations::Cohort@ g,const AIFloat3 &in goal,array<AIFloat3> &inout points) {
        Squad@ s=Of(g);
        if (s is null || !s.attacking || !s.hasStages || !s.joined.exists(""+g.serial)) return false;
        const float current=RouteProgress(s.stageRoute,g.centre);
        const float destination=RouteProgress(s.stageRoute,goal);
        // Regroup/withdrawal toward the rear retains the native direct route.
        if (destination+.04f<current) return false;
        const float total=RouteLength(s.stageRoute);
        if (total<=0) return false;
        points.resize(0); points.insertLast(g.centre);
        float travelled=0;
        for (uint i=1;i<s.stageRoute.length();++i) {
            travelled+=sqrt(MapHelpers::SqDist(s.stageRoute[i-1],s.stageRoute[i]));
            if (travelled/total>=current+.04f
                && (destination<=current+.04f || travelled/total<=destination+.04f))
                points.insertLast(s.stageRoute[i]);
        }
        if (points.length()==1 || MapHelpers::SqDist(points[points.length()-1],goal)>128.0f*128.0f) {
            const AIFloat3 from=points[points.length()-1];
            array<AIFloat3>@ tail=aiBattle.GetTerrainRoute(from,goal,5,10,1,3,1000000);
            for (uint i=1;i<tail.length();++i) points.insertLast(tail[i]);
        }
        return points.length()>1;
    }
    float StageProgress(Squad@ s) {
        return s.hasStages ? RouteProgress(s.stageRoute,s.leadCentre) : 0;
    }
    AIFloat3 PreferredStage(Squad@ s,bool fallingBack) {
        if (!s.hasStages) return s.rally;
        const float minimum=AiMax(0.0f,Global::RoleSettings::Sea::SquadRallyMinimum);
        const float step=AiMax(0.01f,Global::RoleSettings::Sea::SquadRallyThreatStep);
        float fraction=s.stageFraction;
        AIFloat3 checkpoint;
        const bool checkpointProbe=CheckpointRally(
            s,RoutePoint(s.stageRoute,fraction),checkpoint,true);
        if (checkpointProbe) {
            fraction=RouteProgress(s.stageRoute,checkpoint);
        }
        AIFloat3 point=RoutePoint(s.stageRoute,fraction);
        // The route stage is an intent, not a permanent rally. An enemy camp
        // on the quarter line must not receive every reinforcement one by one.
        // Walk rearward on the route until both the muster point and approach
        // are clear; the desired stage remains intact for when the threat goes.
        while (!checkpointProbe && fraction>minimum
            && (!RallySafe(s,point) || !SafeLine(s.stageAnchor,point))) {
            fraction=AiMax(minimum,fraction-step);
            point=RoutePoint(s.stageRoute,fraction);
        }
        if (!checkpointProbe && (!RallySafe(s,point) || !SafeLine(s.stageAnchor,point))
            && Safe(s.stageAnchor)) {
            fraction=0;
            point=s.stageAnchor;
        }
        s.rallyFraction=fraction;
        return point;
    }
    void AdvanceStage(Squad@ s) {
        if (!s.hasStages) return;
        const float before=s.stageFraction;
        s.stageFraction=SeaMath::AdvanceSquadStage(s.stageFraction,StageProgress(s),
            (ai.frame-s.stageSince)/SECOND,Global::RoleSettings::Sea::SquadStageAdvanceSeconds,
            Global::RoleSettings::Sea::SquadStageAdvanceStep,.06f,.85f);
        if (s.stageFraction!=before) {
            s.stageSince=ai.frame;
            GenericHelpers::LogUtil("[SEA][SquadStage] team="+ai.teamId+" body="+s.body
                +" fraction="+int(s.stageFraction*100),1);
        }
    }
    int DiagnosticReason(Squad@ s,int requiredShips,float requiredPower,float requiredMetal) {
        if (!s.attacking && ai.frame<s.rearmUntil) return 1;
        if (s.attacking && s.pressureState>0) return 7;
        if (s.regrouping) return 6;
        if (s.attacking) return 5;
        if (!SeaMath::SquadMusterReady(s.gatheredShips,0,requiredShips)) return 2;
        if (s.gathered<requiredPower) return 3;
        if (s.gatheredMetal<requiredMetal) return 4;
        return 0;
    }
    string Diagnostics() {
        string text="";
        array<string>@ keys=squads.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Squad@ s; squads.get(keys[i],@s);
            if (s is null || !s.present) continue;
            const int requiredShips=RequiredShips(s);
            const float requiredPower=s.bar;
            const float requiredMetal=s.enemyMemory*Global::RoleSettings::Sea::SquadAttackScale
                *Global::RoleSettings::Sea::SquadFightWorthShare;
            const int reason=DiagnosticReason(s,requiredShips,requiredPower,requiredMetal);
            const int ships=s.attacking ? s.joinedShips : s.gatheredShips;
            const float power=s.attacking ? s.joinedPower : s.gathered;
            const float metal=s.attacking ? s.joinedMetal : s.gatheredMetal;
            text+=";"+s.body+","+(s.pressureState>0 ? Pressure : s.regrouping ? 2 : s.attacking ? 1 : 0)+","+reason
                +","+int(s.stageFraction*100)+","+ships+","+requiredShips+","+int(power)+","+int(requiredPower)
                +","+int(metal)+","+int(requiredMetal)+","+int(s.rally.x)+","+int(s.rally.z)
                +","+AiMax(0,(s.rearmUntil-ai.frame)/SECOND)
                +","+s.alliedShips+","+int(s.alliedPower)+","+int(s.alliedMetal)
                +","+s.joinedLiveShips+","+s.joinedRepairingShips
                +","+int(s.pressurePoint.x)+","+int(s.pressurePoint.z)
                +","+AiMax(0,(s.pressureNextStep-ai.frame)/SECOND)
                +","+int(s.leadGoal.x)+","+int(s.leadGoal.z);
        }
        return text;
    }
    // Native CheckMergeTask: a path exists (same water body) and the line is
    // threat-free. Three interior samples bound the cost; endpoints excluded.
    bool SafeLine(const AIFloat3 &in a,const AIFloat3 &in b) {
        for (int i=1;i<=3;++i) {
            const float t=float(i)/4.0f;
            if (!Safe(AIFloat3(a.x+(b.x-a.x)*t,0,a.z+(b.z-a.z)*t))) return false;
        }
        return true;
    }
    void Log(Squad@ s,const string &in event) {
        s.logFrame=ai.frame;
        GenericHelpers::LogUtil("[SEA][Squad] team="+ai.teamId+" body="+s.body+" "+event+" state="+(s.attacking ? (s.regrouping ? "regroup" : "attack") : "gather")
            +" power="+int(s.power)+" gathered="+int(s.gathered)+" bar="+int(s.bar)+" threat="+int(s.threat)
            +" joined="+s.joined.getSize()+" ships="+s.joinedShips+"/"+s.ships+" metal="+int(s.joinedMetal)
            +" live="+s.joinedLiveShips+" repair="+s.joinedRepairingShips
            +" enemy="+int(s.enemyMetal)+" known="+int(s.bodyEnemy)+" memory="+int(s.enemyMemory)
            +" allyPower="+int(s.alliedPower)+" allyMetal="+int(s.alliedMetal)
            +" allyShips="+s.alliedShips+" requiredShips="+RequiredShips(s)
            +" gatheredMetal="+int(s.gatheredMetal)+" gatheredShips="+s.gatheredShips+" nextWave="+s.nextWaveShips
            +" committedShips="+s.committedShips+" lead="+s.lead+" target="+s.target
            +" rally="+int(s.rally.x)+","+int(s.rally.z)
            +" stage="+int(s.stageFraction*100)+" safeRally="+int(s.rallyFraction*100)
            +" mid="+int(s.midStage.x)+","+int(s.midStage.z)
            +" progress="+int(StageProgress(s)*100)
            +" fleetGoal="+int(s.leadGoal.x)+","+int(s.leadGoal.z)
            +" regroup="+int(s.regroupPoint.x)+","+int(s.regroupPoint.z)
            +" pressure="+s.pressureState+" pressureDistance="+int(s.pressureDistance)
            +" pressurePoint="+int(s.pressurePoint.x)+","+int(s.pressurePoint.z),1);
    }
    void Leave() {
        squads.deleteAll(); allyWaves.deleteAll(); helpRequests.deleteAll();
        breakoutThresholds.deleteAll(); endpointAssignments.deleteAll();
    }
    void RegressStage(Squad@ s) {
        if (!s.hasStages) return;
        const AIFloat3 rear=RoutePoint(s.stageRoute,SeaMath::RegressSquadStage(
            s.stageFraction,Global::RoleSettings::Sea::SquadFallbackStep,
            Global::RoleSettings::Sea::SquadRallyMinimum));
        AIFloat3 checkpoint;
        s.stageFraction=CheckpointRally(s,rear,checkpoint)
            ? RouteProgress(s.stageRoute,checkpoint) : RouteProgress(s.stageRoute,rear);
        s.stageSince=ai.frame;
        s.rearmUntil=ai.frame+Global::RoleSettings::Sea::SquadRearmSeconds*SECOND;
        s.rally=RoutePoint(s.stageRoute,s.stageFraction);
        s.hasRally=true;
        GenericHelpers::LogUtil("[SEA][SquadStage] team="+ai.teamId+" body="+s.body
            +" fallback="+int(s.stageFraction*100)+" hold="+Global::RoleSettings::Sea::SquadRearmSeconds,1);
    }
    bool SelectPressurePoint(Squad@ s,AIFloat3 &out point) {
        point=s.leadCentre;
        if (s is null || !s.hasStages) return false;
        const float total=RouteLength(s.stageRoute);
        const float fraction=SeaMath::SquadPressureBack(StageProgress(s),total,
            Global::RoleSettings::Sea::SquadPressureStep,
            Global::RoleSettings::Sea::SquadPressureMinimumStep,
            Global::RoleSettings::Sea::SquadPressureMaximumStep);
        const AIFloat3 candidate=RoutePoint(s.stageRoute,fraction);
        CCircuitUnit@ lead=ai.GetTeamUnit(s.probeUnit);
        if (candidate.x<0 || aiBattle.WaterBody(candidate,false)!=s.body
            || aiBattle.SurfThreat(candidate)>aiBattle.SurfThreat(s.leadCentre)
            || !Safe(candidate)
            || (lead !is null && !aiTerrainMgr.CanReachAt(lead,candidate,128))) return false;
        point=candidate;
        AIFloat3 checkpoint;
        if (CheckpointRallyAt(s,RouteProgress(s.stageRoute,candidate),candidate,checkpoint))
            point=checkpoint;
        return true;
    }
    bool PressureCompact(Squad@ s,int &out arrived) {
        arrived=0;
        if (s is null || s.pressurePoint.x<0) return false;
        const float arrival=Global::RoleSettings::Sea::SquadRegroupArrivalRadius;
        array<string>@ ids=s.joined.getKeys();
        for (uint i=0;i<ids.length();++i) {
            SeaOperations::Cohort@ g=SeaOperations::BySerial(int(parseInt(ids[i])));
            if (g !is null && MapHelpers::SqDist(g.centre,s.pressurePoint)<=arrival*arrival)
                arrived+=g.ids.length();
        }
        return SeaMath::SquadPressureResume(false,
            (ai.frame-s.pressureSince)/SECOND,
            Global::RoleSettings::Sea::SquadPressureHoldSeconds,
            arrived,s.joinedLiveShips,Global::RoleSettings::Sea::SquadPressureResumeShare);
    }
    void EnterPressure(Squad@ s,const string &in why) {
        if (s is null || s.failsafe || s.joinedLiveShips<=0) return;
        AIFloat3 point;
        bool stepped=s.enemyMetal>0 && SelectPressurePoint(s,point);
        if (!stepped && s.enemyMetal>0) {
            const AIFloat3 fallback=PreferredStage(s,true);
            CCircuitUnit@ lead=ai.GetTeamUnit(s.probeUnit);
            if (fallback.x>=0 && aiBattle.WaterBody(fallback,false)==s.body && Safe(fallback)
                && (lead is null || aiTerrainMgr.CanReachAt(lead,fallback,128))) {
                point=fallback;
                stepped=MapHelpers::SqDist(point,s.leadCentre)>64.0f*64.0f;
            }
        }
        if (s.enemyMetal<=0 || !stepped && point.x<0) point=s.leadCentre;
        s.pressurePoint=point;
        s.pressureDistance=stepped ? sqrt(MapHelpers::SqDist(point,s.leadCentre)) : 0;
        s.pressureState=1;
        s.pressureSince=ai.frame;
        s.pressureNextStep=ai.frame+Global::RoleSettings::Sea::SquadPressureCooldownSeconds*SECOND;
        s.regrouping=false;
        if (s.pressurePoint.x>=0 && s.enemyMetal>0)
            AiSendMessage("sea-help|1|"+s.body+"|"+int(s.pressurePoint.x)+"|"+int(s.pressurePoint.z)
                +"|"+s.target+"|"+int(AiMax(s.enemyMetal,s.bodyEnemy)));
        Log(s,"pressure "+why+(stepped ? " step" : " hold"));
    }
    bool IncomingFire(SeaOperations::Cohort@ g,int target,const AIFloat3 &in position,float metal) {
        Squad@ s=Of(g);
        if (s is null || !s.present || !s.attacking || !s.joined.exists(""+g.serial)
            || s.failsafe || position.x<0 || position.z<0) return false;
        s.enemyMetal=AiMax(s.enemyMetal,metal);
        s.target=target;
        if (s.pressureState==0) EnterPressure(s,"incoming fire while regrouping");
        return s.pressureState>0 && s.pressurePoint.x>=0;
    }
    void UpdatePressure(Squad@ s,bool outmatched) {
        if (s is null || !s.attacking || s.failsafe) return;
        if (s.pressureState==0) {
            if (!outmatched) { s.pressureObserved=-1; return; }
            if (s.pressureObserved<0) s.pressureObserved=ai.frame;
            if (ai.frame-s.pressureObserved>=Global::RoleSettings::Sea::SquadPressureSeconds*SECOND
                && ai.frame>=s.pressureNextStep) {
                Abort(s,"outmatched to rally");
            }
            return;
        }
        if (outmatched && ai.frame>=s.pressureNextStep && !Safe(s.pressurePoint)) {
            EnterPressure(s,"pursued");
            return;
        }
        int arrived=0;
        const bool compact=PressureCompact(s,arrived);
        if (!outmatched && compact) {
            const int held=(ai.frame-s.pressureSince)/SECOND;
            s.pressureState=0; s.pressureObserved=-1;
            s.pressureDistance=0;
            s.stageSince=ai.frame;
            GenericHelpers::LogUtil("[SEA][SquadPressure] team="+ai.teamId+" body="+s.body
                +" resume ships="+arrived+"/"+s.joinedLiveShips+" hold="+held,1);
            Log(s,"pressure resume");
        }
    }
    void Abort(Squad@ s,const string &in why) {
        Log(s,"fallback "+why);
        const AIFloat3 helpPoint=s.leadGoal.x>=0 ? s.leadGoal : s.leadCentre;
        const float helpMetal=AiMax(s.enemyMetal,s.bodyEnemy);
        if (helpPoint.x>=0 && helpPoint.z>=0 && helpMetal>0)
            AiSendMessage("sea-help|1|"+s.body+"|"+int(helpPoint.x)+"|"+int(helpPoint.z)
                +"|"+s.target+"|"+int(helpMetal));
        RegressStage(s);
        s.attacking=false; s.regrouping=false; s.retreating=true;
        s.pressureState=0; s.pressureSince=-1; s.pressureObserved=-1; s.pressureDistance=0;
        s.lead=-1; s.target=-1;
        array<string>@ ids=s.joined.getKeys();
        for (uint i=0;i<ids.length();++i) s.falling.set(ids[i],true);
        s.joined.deleteAll();
        s.summaryFrame=-100000;
        Publish(s);
    }
    // Gathered cohorts join the attack. A fresh launch picks the strongest
    // gathered cohort as lead; a later wave reinforces the running attack.
    void Launch(Squad@ s,const string &in why) {
        if (!SeaMath::SquadWaveReady(s.attacking,s.gatheredShips,0,RequiredShips(s))) return;
        const bool fresh=!s.attacking;
        for (uint j=0;j<s.gatheredSerials.length();++j) s.joined.set(""+s.gatheredSerials[j],true);
        if (fresh) {
            EscalateBreakout(s);
            s.committedShips=0;
            s.nextWaveShips=SeaMath::SquadNextWaveShips(s.gatheredShips,
                Global::RoleSettings::Sea::SquadWaveGrowth);
            s.attacking=true; s.regrouping=false; s.retreating=false; s.launched=ai.frame;
            s.musterLocked=false;
            s.pressureState=0; s.pressureSince=-1; s.pressureObserved=-1; s.pressureDistance=0;
            s.pressurePoint=AIFloat3(-1,0,-1);
            s.summaryFrame=-100000;
            s.regroupCheck=ai.frame+Global::RoleSettings::Sea::SquadRegroupSeconds*SECOND;
            s.lead=s.gatheredSerials.length()>0 ? s.gatheredSerials[0] : -1;
            float top=-1; int capital=-1;
            for (uint j=0;j<s.gatheredSerials.length();++j) {
                SeaOperations::Cohort@ g=SeaOperations::BySerial(s.gatheredSerials[j]);
                if (g is null) continue;
                float p,metal; int readyShips,firstReady;
                CurrentReadyValue(s,g,p,metal,readyShips,firstReady);
                const CCircuitDef@ definition=ai.GetCircuitDef(g.defId);
                if (readyShips>0 && SeaProtection::Flagship(definition)
                    && (capital<0 || g.serial<capital)) capital=g.serial;
                if (readyShips>0 && p>top) { top=p; s.lead=g.serial; s.leadCentre=g.centre; s.leadGoal=g.centre; s.leadRange=definition.GetMaxRange(1); s.target=-1; }
            }
            if (capital>=0) {
                SeaOperations::Cohort@ g=SeaOperations::BySerial(capital);
                if (g !is null) {
                    s.lead=g.serial; s.leadCentre=g.centre; s.leadGoal=g.centre;
                    s.leadRange=ai.GetCircuitDef(g.defId).GetMaxRange(1); s.target=-1;
                }
            }
        }
        s.joinedPower+=s.gathered; s.joinedMetal+=s.gatheredMetal;
        s.joinedShips+=s.gatheredShips; s.committedShips+=s.gatheredShips;
        Log(s,(fresh ? "launch" : "reinforce")+why);
    }
    void ForceBreakout(Squad@ s) {
        if (s is null || s.failsafe || s.readySerials.length()==0) return;
        s.failsafe=true; s.attacking=true; s.regrouping=false; s.retreating=false;
        s.pressureState=0; s.pressureSince=-1; s.pressureObserved=-1; s.pressureDistance=0;
        s.pressurePoint=AIFloat3(-1,0,-1);
        EscalateBreakout(s);
        s.joined.deleteAll(); s.falling.deleteAll();
        s.target=-1; s.committedShips=s.ships; s.nextWaveShips=0;
        float top=-1; int capital=-1;
        for (uint i=0;i<s.readySerials.length();++i) {
            const int serial=s.readySerials[i];
            s.joined.set(""+serial,true);
            SeaOperations::Cohort@ g=SeaOperations::BySerial(serial);
            if (g is null) continue;
            const CCircuitDef@ definition=ai.GetCircuitDef(g.defId);
            float power,metal; int readyShips,firstReady;
            CurrentReadyValue(s,g,power,metal,readyShips,firstReady);
            if (readyShips>0 && SeaProtection::Flagship(definition)
                && (capital<0 || serial<capital)) capital=serial;
            if (readyShips>0 && power>top) {
                top=power; s.lead=serial; s.leadCentre=g.centre;
                s.leadRange=definition.GetMaxRange(1); s.leadGoal=g.centre;
            }
        }
        if (capital>=0) {
            SeaOperations::Cohort@ g=SeaOperations::BySerial(capital);
            if (g !is null) {
                s.lead=g.serial; s.leadCentre=g.centre; s.leadGoal=g.centre;
                s.leadRange=ai.GetCircuitDef(g.defId).GetMaxRange(1);
            }
        }
        s.summaryFrame=-100000;
        GenericHelpers::LogUtil("[SEA][Breakout] team="+ai.teamId+" body="+s.body
            +" ships="+s.ships+" stage="+int(s.stageFraction*100)
            +" goal="+int(s.stageEnemy.x)+","+int(s.stageEnemy.z),1);
    }
    // Single-squad promotion: the gathered wave launches when it can match the
    // strongest enemy group it can reach and the known enemy naval metal on
    // this body. Once running, every ready arrival batch joins that one fleet;
    // the shared fleet's strength and remembered-metal gates remain the
    // admission authority rather than opening a second wave.
    void LegacyPromote(Squad@ s) {
        if (ai.frame<s.rearmUntil) return;
        const float waveMetal=s.gatheredMetal+(s.attacking ? s.joinedMetal : 0.0f)
            +s.alliedMetal;
        const float wavePower=s.gathered+(s.attacking ? s.joinedPower : 0.0f)
            +s.alliedPower;
        if (s.gatheredCohorts>0 && (!s.attacking || s.gathered>=Global::RoleSettings::Sea::SquadMinPower)
            && SeaMath::SquadPromote(wavePower,Global::RoleSettings::Sea::SquadMinPower,s.threat,
            Global::RoleSettings::Sea::SquadAttackScale,waveMetal,s.enemyMemory,
            Global::RoleSettings::Sea::SquadFightWorthShare)) Launch(s,"");
    }
    void Build(int contacts) {
        if (!Global::RoleSettings::Sea::SquadControl) return;
        array<string>@ keys=squads.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Squad@ s; squads.get(keys[i],@s);
            s.present=false; s.power=0; s.gathered=0; s.gatheredMetal=0; s.joinedPower=0; s.joinedMetal=0; s.enemyMetal=0; s.bodyEnemy=0;
            s.readyFrame=ai.frame;
            s.readyPower.deleteAll(); s.readyMetal.deleteAll();
            s.readyShips.deleteAll(); s.readyFirst.deleteAll();
            s.rallyEnemyFrame=ai.frame; s.rallyEnemies.resize(0);
            s.alliedShips=0; s.alliedRequiredShips=0; s.alliedPower=0; s.alliedMetal=0;
            s.sectorEnemy=0; s.sectorEnemyMetal=0;
            s.ships=0; s.joinedShips=0; s.joinedLiveShips=0; s.joinedRepairingShips=0;
            s.gatheredCohorts=0; s.gatheredShips=0;
            s.rallyFound=false; s.rallyBest=0; s.probeUnit=-1;
            s.bestLead=-1; s.bestLeadFlagship=-1; s.bestLeadPower=-1;
            s.gatheredSerials.resize(0); s.looseSerials.resize(0); s.looseCentres.resize(0);
            s.readySerials.resize(0); s.readyShipCounts.resize(0);
            s.candidateDefenseTeam=-1; s.candidateDefenseTarget=-1; s.candidateDefenseMetal=0;
            s.candidateDefenseLane=100000;
            s.candidateDefensePoint=AIFloat3(-1,0,-1); s.candidateDefenseContact=AIFloat3(-1,0,-1);
        }
        // O(G): live serials, best lead, rally candidate and one unit to ask
        // the native reachable-group threat with.
        dictionary alive;
        const float gatherRadius=Global::RoleSettings::Sea::SquadGatherRadius;
        for (uint i=0;i<SeaOperations::groups.length();++i) {
            SeaOperations::Cohort@ g=SeaOperations::groups[i];
            if (g.ids.length()==0 || !Handles(g)) continue;
            const string key=""+g.body;
            Squad@ s;
            if (!squads.get(key,@s)) {
                @s=Squad(); s.body=g.body; s.readyFrame=ai.frame;
                squads.set(key,@s);
            }
            s.present=true;
            float power,metal; int readyShips,firstReady;
            ReadyValue(g,power,metal,readyShips,firstReady);
            const string readyKey=""+g.serial;
            s.readyPower.set(readyKey,power); s.readyMetal.set(readyKey,metal);
            s.readyShips.set(readyKey,readyShips); s.readyFirst.set(readyKey,firstReady);
            int liveShips=0, repairingShips=0;
            MemberState(g,liveShips,repairingShips);
            if (liveShips>0) alive.set(key+":"+g.serial,true);
            if (s.joined.exists(""+g.serial)) {
                s.joinedLiveShips+=liveShips;
                s.joinedRepairingShips+=repairingShips;
            }
            if (readyShips<=0) continue;
            s.power+=power; s.ships+=readyShips;
            s.readySerials.insertLast(g.serial); s.readyShipCounts.insertLast(readyShips);
            if (s.probeUnit<0) s.probeUnit=firstReady;
            // Rally candidate: the safe cohort nearest the start, where new
            // hulls leave the yard.
            const float home=MapHelpers::SqDist(g.centre,Global::Map::StartPos);
            if ((!s.rallyFound || home<s.rallyBest) && Safe(g.centre)) {
                s.rallyFound=true; s.rallyBest=home; s.rallyPick=g.centre;
            }
            if (s.joined.exists(""+g.serial)) {
                s.joinedPower+=power; s.joinedMetal+=metal; s.joinedShips+=readyShips;
                if (power>s.bestLeadPower) { s.bestLeadPower=power; s.bestLead=g.serial; }
                if (SeaProtection::Flagship(ai.GetCircuitDef(g.defId))
                    && (s.bestLeadFlagship<0 || g.serial<s.bestLeadFlagship))
                    s.bestLeadFlagship=g.serial;
                if (g.serial==s.lead) {
                    s.leadPower=power; s.leadCentre=g.centre;
                    s.leadRange=ai.GetCircuitDef(g.defId).GetMaxRange(1);
                    s.leadGoal=g.route !is null && !g.route.IsDead() ? g.goal : g.centre;
                    s.target=g.target>=0 ? g.target : -1;
                }
            }
        }
        @keys=squads.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Squad@ s; squads.get(keys[i],@s);
            ConfigureStages(s,s.rallyFound ? s.rallyPick : s.rally);
            if (s.hasStages) { s.rally=s.rearStage; s.hasRally=true; }
            AIFloat3 muster;
            if (SelectMusterPoint(s,muster)) {
                s.rally=muster; s.hasRally=true;
            }
            int arrived=0;
            const bool compact=MusterCompact(s,arrived);
            for (uint r=0;r<s.readySerials.length();++r) {
                SeaOperations::Cohort@ g=SeaOperations::BySerial(s.readySerials[r]);
                if (g is null || s.joined.exists(""+g.serial)) continue;
                if (!compact) { s.looseSerials.insertLast(g.serial); s.looseCentres.insertLast(g.centre); continue; }
                float power,metal; int readyShips,firstReady;
                CurrentReadyValue(s,g,power,metal,readyShips,firstReady);
                s.falling.delete(""+g.serial);
                s.gatheredShips+=readyShips;
                s.gathered+=power; s.gatheredMetal+=metal;
                ++s.gatheredCohorts; s.gatheredSerials.insertLast(g.serial);
            }
            if (compact) s.musterLocked=true;
        }
        // One O(E) contact pass: armed enemy naval metal per body, and near
        // each attacking squad's lead. Currently observed contacts only
        // (stale positions excluded); builders and unarmed hulls ignored.
        array<Team::Roster::Entry@>@ allies=Team::Roster::WithRole(AiRole::SEA);
        @keys=squads.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Squad@ reset; squads.get(keys[i],@reset);
            if (reset !is null) ResetLanePicture(reset);
        }
        for (int c=0;c<contacts;++c) {
            const int flags=SeaOperations::contactSnapshot[c].flags;
            if ((flags&(1|128))!=0) continue;
            Squad@ s;
            if (!squads.get(""+SeaOperations::contactSnapshot[c].body,@s) || !s.present) continue;
            s.rallyEnemies.insertLast(SeaOperations::contactSnapshot[c].position);
            const int defId=SeaOperations::contactSnapshot[c].definitionId;
            const CCircuitDef@ e=defId>=0 ? ai.GetCircuitDef(defId) : null;
            if (e is null || e.GetBuildSpeed()>0 || e.IsAbleToFly()
                || !SeaMath::NavalEnemyCombatHull(SeaOperations::FleetAA(e),
                    e.HasSurfToLand(),e.HasSurfToWater(),e.HasSubToLand(),e.HasSubToWater())) continue;
            const float cost=SeaOperations::contactSnapshot[c].cost;
            const AIFloat3 contact=SeaOperations::contactSnapshot[c].position;
            AddLaneEnemy(s,contact,cost,SeaOperations::contactSnapshot[c].owner);
            const float defenseRadius=Global::RoleSettings::Sea::AlliedHarborDefenseRadius;
            for (uint ally=0;ally<allies.length();++ally) {
                Team::Roster::Entry@ entry=allies[ally];
                if (entry is null || entry.teamId==ai.teamId
                    || !aiEconomyMgr.IsTeamAlive(entry.teamId)
                    || MapHelpers::SqDist(contact,entry.startPos)>defenseRadius*defenseRadius
                    || !OwnsPosition(s.body,entry.startPos)) continue;
                const int lane=LaneDistance(s.body,entry.startPos);
                if (lane<s.candidateDefenseLane || (lane==s.candidateDefenseLane
                    && (cost>s.candidateDefenseMetal || (cost==s.candidateDefenseMetal
                    && (s.candidateDefenseTarget<0 || MapHelpers::SqDist(contact,entry.startPos)
                        <MapHelpers::SqDist(s.candidateDefenseContact,s.candidateDefensePoint)))))) {
                    s.candidateDefenseTeam=entry.teamId;
                    s.candidateDefenseTarget=SeaOperations::contactSnapshot[c].id;
                    s.candidateDefenseMetal=cost;
                    s.candidateDefenseLane=lane;
                    s.candidateDefensePoint=entry.startPos;
                    s.candidateDefenseContact=contact;
                }
            }
            s.bodyEnemy+=cost;
            if (s.assignedEndpoint>=0) {
                int nearest=0; float distance=1e30f;
                for (uint endpoint=0;endpoint<s.sectorEndpoints.length();++endpoint) {
                    const float candidate=MapHelpers::SqDist(contact,s.sectorEndpoints[endpoint]);
                    if (candidate<distance) { distance=candidate; nearest=int(endpoint); }
                }
                if (nearest==s.assignedEndpoint) { ++s.sectorEnemy; s.sectorEnemyMetal+=cost; }
            }
            if (s.attacking) {
                const float screen=AiMax(Global::RoleSettings::Sea::FleetScreenRadius,s.leadRange+400.0f);
                if (MapHelpers::SqDist(contact,s.leadCentre)<=screen*screen) s.enemyMetal+=cost;
            }
        }
        @keys=squads.getKeys();
        for (uint i=0;i<keys.length();++i) {
            Squad@ s; squads.get(keys[i],@s);
            const AIFloat3 ownFight=CoordinationPoint(s);
            array<string>@ helpKeys=helpRequests.getKeys();
            for (uint h=0;helpKeys !is null && h<helpKeys.length();++h) {
                HelpRequest@ help; helpRequests.get(helpKeys[h],@help);
                if (help is null || ai.frame-help.frame>Global::RoleSettings::Sea::SquadRearmSeconds*SECOND) {
                    helpRequests.delete(helpKeys[h]); continue;
                }
                const int lane=LaneDistance(s.body,help.point);
                if (lane>Global::RoleSettings::Sea::FleetHelpAdjacentLanes
                    || !SeaMath::AlliedFight(s.body,help.body,ownFight.x,ownFight.z,
                    help.point.x,help.point.z,Global::RoleSettings::Sea::SquadAllyFightRadius)
                    || !OwnsPosition(s.body,help.point)
                    || (lane==s.candidateDefenseLane && help.metal<=s.candidateDefenseMetal)
                    || lane>s.candidateDefenseLane) continue;
                s.candidateDefenseTeam=help.team;
                s.candidateDefenseTarget=help.target;
                s.candidateDefenseMetal=help.metal;
                s.candidateDefenseLane=lane;
                s.candidateDefensePoint=help.point;
                s.candidateDefenseContact=help.point;
            }
            array<string>@ allyKeys=allyWaves.getKeys();
            for (uint a=0;allyKeys !is null && a<allyKeys.length();++a) {
                AllyWave@ ally; allyWaves.get(allyKeys[a],@ally);
                if (!JointLaneCandidate(s,ally)) continue;
                const int lane=int(abs(float(s.assignedEndpoint-ally.lane)));
                if (lane>s.candidateDefenseLane
                    || (lane==s.candidateDefenseLane && (ally.enemyMetal<s.candidateDefenseMetal
                        || (ally.enemyMetal==s.candidateDefenseMetal
                            && s.candidateDefenseTeam>=0 && ally.team>=s.candidateDefenseTeam)))) continue;
                if (s.candidateDefenseTeam!=ally.team)
                    GenericHelpers::LogUtil("[SEA][JointLane] donor="+ai.teamId
                        +" recipient="+ally.team+" body="+s.body+" own_lane="+s.assignedEndpoint
                        +" target_lane="+ally.lane+" combined_enemy="+int(ally.enemyMetal)
                        +" donor_power="+int(SquadPower(s)),1);
                s.candidateDefenseTeam=ally.team;
                s.candidateDefenseTarget=ally.target;
                s.candidateDefenseMetal=ally.enemyMetal;
                s.candidateDefenseLane=lane;
                s.candidateDefensePoint=ally.fight;
                s.candidateDefenseContact=ally.goal.x>=0 ? ally.goal : ally.fight;
            }
            const bool defenseChanged=s.defenseTeam!=s.candidateDefenseTeam;
            s.defenseTeam=s.candidateDefenseTeam; s.defenseTarget=s.candidateDefenseTarget;
            s.defenseMetal=s.candidateDefenseMetal; s.defensePoint=s.candidateDefensePoint;
            s.defenseContact=s.candidateDefenseContact;
            if (defenseChanged || s.defenseTeam<0) {
                s.defenders.deleteAll();
                s.defenseLoggedTeam=-1;
                s.defenseLoggedShips=0;
            }
            if (s.defenseTeam>=0) {
                dictionary next;
                int selectedShips=0;
                const int requested=SeaMath::SquadAssistShips(s.ships,
                    Global::RoleSettings::Sea::AlliedHarborDefenseShare);
                for (int phase=0;phase<2 && selectedShips<requested;++phase) {
                    while (selectedShips<requested) {
                        int best=-1; float nearest=1e30f;
                        for (uint c=0;c<s.readySerials.length();++c) {
                            const string key=""+s.readySerials[c];
                            const bool prior=s.defenders.exists(key);
                            if (next.exists(key) || (phase==0)!=prior) continue;
                            SeaOperations::Cohort@ cohort=SeaOperations::BySerial(s.readySerials[c]);
                            if (cohort is null) continue;
                            const float distance=MapHelpers::SqDist(cohort.centre,s.defenseContact);
                            if (distance<nearest) { nearest=distance; best=int(c); }
                        }
                        if (best<0) break;
                        next.set(""+s.readySerials[best],true);
                        selectedShips+=s.readyShipCounts[best];
                    }
                }
                s.defenders.deleteAll();
                array<string>@ selected=next.getKeys();
                for (uint j=0;j<selected.length();++j) s.defenders.set(selected[j],true);
                if (s.defenseLoggedTeam!=s.defenseTeam || s.defenseLoggedShips!=selectedShips) {
                    GenericHelpers::LogUtil("[SEA][HomeAssist] team="+ai.teamId
                        +" ally="+s.defenseTeam+" body="+s.body+" ships="+selectedShips
                        +"/"+s.ships+" target="+s.defenseTarget
                        +" danger="+int(s.defensePoint.x)+","+int(s.defensePoint.z)
                        +" contact="+int(s.defenseContact.x)+","+int(s.defenseContact.z),1);
                    s.defenseLoggedTeam=s.defenseTeam; s.defenseLoggedShips=selectedShips;
                }
            }
            if (!s.present) {
                if (s.attacking) Abort(s,"spent");
                if (Global::RoleSettings::Sea::SquadWaveGrowth<=0) squads.delete(keys[i]);
                continue;
            }
            const float observedEnemy=s.assignedEndpoint>=0 ? s.sectorEnemyMetal : s.bodyEnemy;
            if (observedEnemy>=s.enemyMemory || s.memoryFrame<0
                || ai.frame-s.memoryFrame>Global::RoleSettings::Sea::SquadEnemyMemorySeconds*SECOND) {
                s.enemyMemory=observedEnemy; s.memoryFrame=ai.frame;
            }
            // Drop joined serials whose cohort is gone (destroyed or merged).
            array<string>@ members=s.joined.getKeys();
            for (uint j=0;j<members.length();++j)
                if (!alive.exists(keys[i]+":"+members[j])) s.joined.delete(members[j]);
            UpdateFleetLegRelease(s);
            @members=s.falling.getKeys();
            for (uint j=0;j<members.length();++j)
                if (!alive.exists(keys[i]+":"+members[j])) s.falling.delete(members[j]);
            // A water-connected strategic corridor keeps normal gatherings away
            // from the shipyard. It is rebuilt only when the harbor or enemy
            // endpoint changes. The old safe-cohort anchor is the no-route
            // compatibility fallback.
            ConfigureStages(s,s.rallyFound ? s.rallyPick : s.rally);
            AlliedCredit(s);
            if (abs(s.stageFraction-s.observedStage)>.001f) {
                s.observedStage=s.stageFraction; s.passedStage=false;
            }
            for (uint ready=0;ready<s.readySerials.length();++ready) {
                SeaOperations::Cohort@ cohort=SeaOperations::BySerial(s.readySerials[ready]);
                if (cohort !is null && s.hasStages
                    && RouteProgress(s.stageRoute,cohort.centre)>s.stageFraction+.04f)
                    s.passedStage=true;
            }
            if (ai.frame>=Global::RoleSettings::Sea::SquadBreakoutStartSeconds*SECOND
                && !s.failsafe && s.ships>=BreakoutThreshold(s)
                && !s.passedStage
                && ai.frame-s.stageSince>=Global::RoleSettings::Sea::SquadBreakoutSeconds*SECOND)
                ForceBreakout(s);
            if (!s.attacking && ai.frame>=s.rearmUntil) s.retreating=false;
            if (s.hasStages) {
                const float stageEnemyMetal=s.assignedEndpoint>=0 ? s.sectorEnemyMetal : s.bodyEnemy;
                const float gatheredMetal=s.gatheredMetal;
                const bool gathered=SeaMath::SquadMusterReady(s.gatheredShips,0,
                    RequiredShips(s));
                const int held=(ai.frame-s.stageSince)/SECOND;
                if (!s.attacking && gathered && held>=Global::RoleSettings::Sea::SquadStageAdvanceSeconds) {
                    const float before=s.stageFraction;
                    if (stageEnemyMetal>0 && gatheredMetal<stageEnemyMetal) {
                        s.stageFraction=SeaMath::RegressSquadStage(s.stageFraction,
                            Global::RoleSettings::Sea::SquadGatherFallbackStep,
                            Global::RoleSettings::Sea::SquadRallyMinimum);
                        s.rearmUntil=ai.frame+Global::RoleSettings::Sea::SquadRearmSeconds*SECOND;
                    } else if (stageEnemyMetal<=0) {
                        s.stageFraction=SeaMath::AdvanceSquadStage(s.stageFraction,
                            s.stageFraction+.06f,held,
                            Global::RoleSettings::Sea::SquadStageAdvanceSeconds,
                            Global::RoleSettings::Sea::SquadStageAdvanceStep,.06f,.85f);
                    }
                    if (s.stageFraction!=before) {
                        s.stageSince=ai.frame;
                        GenericHelpers::LogUtil("[SEA][SquadStage] team="+ai.teamId
                            +" body="+s.body+" gather="+int(s.stageFraction*100)
                            +" enemy="+int(stageEnemyMetal)+" metal="+int(gatheredMetal),1);
                    }
                }
                const bool combatRetreat=CombatRetreatAllowed(s);
                const bool outmatched=combatRetreat && s.attacking && SeaMath::SquadUnderPressure(s.joinedPower,
                    Global::RoleSettings::Sea::SquadMinPower,s.joinedMetal,s.enemyMetal,
                    Global::RoleSettings::Sea::SquadRetreatRatio);
                // Winning attacks advance one 5% rung after holding 30 s.
                // Reinforcements no longer sail to 25% while the main fleet is
                // already near or beyond the map midline.
                UpdatePressure(s,outmatched);
                if (s.attacking && !s.failsafe && !outmatched && s.pressureState==0) AdvanceStage(s);
                s.rally=PreferredStage(s,false);
                s.hasRally=true;
            } else if (s.rallyFound && (!s.hasRally || (!Safe(s.rally) && MapHelpers::SqDist(s.rallyPick,s.rally)>512.0f*512.0f))) {
                s.rally=s.rallyPick; s.hasRally=true;
            }
            CCircuitUnit@ unit=ai.GetTeamUnit(s.probeUnit);
            s.threat=unit !is null ? aiMilitaryMgr.GetReachableGroupThreat(unit) : 0;
            s.bar=s.threat*Global::RoleSettings::Sea::SquadAttackScale;
            if (s.bar<Global::RoleSettings::Sea::SquadMinPower) s.bar=Global::RoleSettings::Sea::SquadMinPower;
            if (!s.failsafe && s.attacking && s.joinedLiveShips<=0) Abort(s,"spent");
            const bool combatRetreat=CombatRetreatAllowed(s);
            if (combatRetreat && !s.failsafe && s.attacking && SeaMath::SquadRebuild(s.joinedLiveShips,s.committedShips,
                Global::RoleSettings::Sea::SquadMinShips,Global::RoleSettings::Sea::SquadLossShare)) {
                Abort(s,"casualties"); continue;
            }
            // A flagship leads while present; otherwise keep the strongest
            // joined cohort with normal hysteresis.
            const int preferredLead=s.bestLeadFlagship>=0 ? s.bestLeadFlagship : s.bestLead;
            const bool replaceLead=s.bestLeadFlagship>=0
                ? s.lead!=s.bestLeadFlagship
                : !SeaMath::SquadKeepLead(s.joined.exists(""+s.lead),s.leadPower,s.bestLeadPower,
                    Global::RoleSettings::Sea::SquadLeadSwitchRatio);
            if (s.attacking && replaceLead && preferredLead>=0) {
                s.lead=preferredLead;
                SeaOperations::Cohort@ g=SeaOperations::BySerial(preferredLead);
                if (g !is null) {
                    float power,metal; int readyShips,firstReady;
                    CurrentReadyValue(s,g,power,metal,readyShips,firstReady);
                    s.leadPower=power; s.leadCentre=g.centre; s.leadRange=ai.GetCircuitDef(g.defId).GetMaxRange(1);
                    s.leadGoal=g.route !is null && !g.route.IsDead() ? g.goal : g.centre;
                    s.target=g.target>=0 ? g.target : -1;
                }
            }
            // Promotion (native DEFEND -> ATTACK). Joint fleet: the shared
            // plan decides; with nothing known it falls back to these rules.
            if (s.failsafe) for (uint ready=0;ready<s.readySerials.length();++ready)
                s.joined.set(""+s.readySerials[ready],true);
            LegacyPromote(s);
            Publish(s);
            if (!s.attacking) {
                if (ai.frame-s.logFrame>=30*SECOND) Log(s,"hold");
                continue;
            }
            // Native merge: a loose cohort joins only when the squad is not
            // fighting, it is close and the line to the lead is threat-free.
            const float join=Global::RoleSettings::Sea::SquadJoinDistance;
            // Count-gated waves must muster at the rally, not trickle into
            // the attack through the native loose-cohort merge shortcut.
            if (Global::RoleSettings::Sea::SquadMinShips<=0 && Safe(s.leadCentre)) for (uint j=0;j<s.looseSerials.length();++j) {
                if (MapHelpers::SqDist(s.looseCentres[j],s.leadCentre)<=join*join && SafeLine(s.looseCentres[j],s.leadCentre))
                    s.joined.set(""+s.looseSerials[j],true);
            }
            // Native IsMustRegroup: every SquadRegroupSeconds, if not in
            // contact and a member is beyond the spread, stop and close up.
            if (s.failsafe) {
                s.regrouping=false;
            } else if (s.pressureState>0) {
                s.regrouping=false;
            } else if (s.regrouping) {
                int arrived=0;
                const bool compact=JoinedCompact(s,s.regroupPoint,arrived);
                const bool safe=Safe(s.regroupPoint);
                const int elapsed= s.regroupSince<0 ? 0 : (ai.frame-s.regroupSince)/SECOND;
                if (SeaMath::SquadRegroupDone(compact,safe,elapsed,Global::RoleSettings::Sea::SquadRegroupMaxSeconds)) {
                    const string reason=compact ? "regrouped" : !safe ? "regroup unsafe" : "regroup timeout";
                    s.regrouping=false; Log(s,reason);
                }
            } else if (ai.frame>=s.regroupCheck) {
                s.regroupCheck=ai.frame+Global::RoleSettings::Sea::SquadRegroupSeconds*SECOND;
                if (Safe(s.leadCentre)) {
                    int arrived=0;
                    if (!JoinedCompact(s,s.leadCentre,arrived)) {
                        s.regrouping=true; s.regroupSince=ai.frame;
                        s.regroupPoint=PreferredStage(s,false);
                        Log(s,"regroup cohesion="+int(Global::RoleSettings::Sea::SquadReleaseCohesionRadius)
                            +" arrived="+arrived+" trigger=periodic spread rally");
                    }
                }
            }
            if (ai.frame-s.logFrame>=30*SECOND) Log(s,"status");
        }
    }
}
