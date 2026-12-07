// SEA-owned fleet procurement. Native DEFEND/ATTACK tasks own ordinary surface
// movement in NativeSurfaceCombat mode; SeaOperations retains submarine,
// specialist and compatibility control. No per-unit orders here.
#include "sea_economy.as"
#include "sea_operations.as"
#include "sea_native_waves.as"
#include "sea_patrol.as"
#include "sea_protection.as"
#include "sea_composition.as"
#include "sea_control.as"
#include "sea_rr04_combat.as"
#include "../presentation/widget_link.as"
namespace SeaCombat {
    class Hull {
        CCircuitDef@ def;
        float surface=0, underwater=0, air=0;
        bool siege=false;
        Hull(const string &in name, float s, float w, float a, bool artillery=false) {
            @def=ai.GetCircuitDef(name); surface=s; underwater=w; air=a; siege=artillery;
        }
    }
    array<Hull@> roster;
    array<int> owned;
    int frame=-100000;
    int reconcileFrame=-100000;
    int subSeen=-100000, airSeen=-100000;
    float surface=0, underwater=0, air=0, shore=0, fleet=0;
    float enemySeenMetal=0;
    int enemySeenSubmarines=0, ownSubmarines=0;
    class EnemyContact {
        float metal=0;
        int seen=-100000;
        bool submarine=false;
        int body=-1;
        int owner=-1;
        bool nativeIncluded=false;
        bool urgent=false;
        bool antiSub=false;
        float antiSubRange=0;
        AIFloat3 position;
    }
    // Unit IDs are stable for the match. Retain only the latest cost/class
    // observation for a bounded interval; hidden positions never enter policy.
    dictionary enemyContacts;
    int statsFrame=-100000;
    int nativeStatsFrame=-100000;
    int packetTick=-100000;
    dictionary fleetPackets;
    dictionary packetMaintenanceAfter;
    string statsPublished;
    dictionary victoryQuietSince, victoryCombatSeen;
    bool Active() { return Global::AISettings::Role==AiRole::SEA && Global::RoleSettings::Sea::AdaptiveFleet; }
    float HostileWaterMetal(int body) {
        if (body<0) return 0;
        float metal=0;
        const int contacts=aiBattle.GetSeaForceCount();
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if (aiBattle.GetSeaForceBody(i)!=body || (flags&(1|8|128))!=0) continue;
            const int defId=aiBattle.GetSeaForceDefId(i);
            const CCircuitDef@ definition=defId>=0 ? ai.GetCircuitDef(defId) : null;
            const bool armed=definition !is null && SeaMath::NavalEnemyCombatHull(
                SeaOperations::FleetAA(definition),definition.HasSurfToLand(),
                definition.HasSurfToWater(),definition.HasSubToLand(),
                definition.HasSubToWater());
            if (armed) metal+=aiBattle.GetSeaForceCost(i);
            else if ((flags&16)!=0) metal+=Global::RoleSettings::Sea::UnknownSubContactMetal;
        }
        return metal;
    }
    bool UrgentHostile(int body) {
        array<string>@ keys=enemyContacts.getKeys();
        const int memory=Global::RoleSettings::Sea::SquadEnemyMemorySeconds*SECOND;
        for (uint i=0;keys !is null && i<keys.length();++i) {
            EnemyContact@ contact;
            if (enemyContacts.get(keys[i],@contact) && contact !is null
                && contact.body==body && contact.urgent && ai.frame-contact.seen<=2*SECOND
                && ai.frame-contact.seen<=memory) return true;
        }
        return false;
    }
    bool VictoryStandby(int body) {
        if (!Global::RoleSettings::Sea::NativePacketAlliedCoordination || body<0)
            return false;
        const string key=""+body;
        if (HostileWaterMetal(body)>0 || UrgentHostile(body)) {
            victoryCombatSeen.set(key,true);
            victoryQuietSince.delete(key); return false;
        }
        if (!victoryCombatSeen.exists(key)) return false;
        int since=ai.frame;
        if (!victoryQuietSince.get(key,since)) {
            since=ai.frame; victoryQuietSince.set(key,since);
        }
        return SeaMath::VictoryStandbyReady(0,ai.frame-since,
            Global::RoleSettings::Sea::VictoryQuietSeconds*SECOND);
    }
    int NativeSurfaceShips(int body) {
        int ships=0;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!SeaOperations::NativeSurfaceUnit(unit)
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=body) continue;
            ++ships;
        }
        return ships;
    }
    bool VictoryProductionCapped(CCircuitUnit@ yard) {
        if (yard is null) return false;
        const int body=aiBattle.WaterBody(yard.GetPos(ai.frame),false);
        return VictoryStandby(body)
            && !SeaMath::PostVictoryProductionReady(NativeSurfaceShips(body),
                Global::RoleSettings::Sea::VictorySurfaceReserve);
    }
    string AssaultSubName(const string &in side) {
        return side=="armada" ? "armsubk" : side=="cortex" ? "corshark" : "leganavybattlesub";
    }
    // D-300 small-boat budget. O(1) per call: one def count and pending count.
    int scoutRecruited=-100000;
    bool SmallBoat(const CCircuitDef@ d) {
        if (d is null) return false;
        const string name=d.GetName();
        return name=="armpt" || name=="corpt" || name=="legnavyscout";
    }
    // Every channel shares one budget and one replacement clock: beyond the
    // first live boat, a new one waits ScoutReplacementSeconds after the last.
    bool SmallBoatFull(CCircuitDef@ d) {
        if (!SmallBoat(d)) return false;
        const int cap=AiMin(Global::RoleSettings::Sea::SmallBoatMax,Global::RoleSettings::Sea::SmallBoatBase
            +int(fleet/AiMax(1.0f,Global::RoleSettings::Sea::SmallBoatFleetMetal)));
        const int boats=d.count+aiFactoryMgr.GetPendingRecruitCount(d);
        return boats>=cap || (boats>0 && ai.frame-scoutRecruited<int(Global::RoleSettings::Sea::ScoutReplacementSeconds*SECOND));
    }
    // D-301 (played vs stock BARb: gunships were the top killer of ships).
    // When air is the counter layer, the T1 AA boat answers it from its own,
    // larger budget with no replacement delay; scouting stays capped.
    int SmallBoatAirCap() {
        return AiMin(Global::RoleSettings::Sea::SmallBoatAirMax,Global::RoleSettings::Sea::SmallBoatBase
            +int(fleet/AiMax(1.0f,Global::RoleSettings::Sea::SmallBoatAirFleetMetal)));
    }
    bool SmallBoatAirFull(CCircuitDef@ d) {
        return SmallBoat(d) && d.count+aiFactoryMgr.GetPendingRecruitCount(d)>=SmallBoatAirCap();
    }
    CCircuitDef@ NoteSmallBoat(CCircuitDef@ d, bool air=false) {
        if (!SmallBoat(d)) return d;
        const int cap=air ? SmallBoatAirCap() : AiMin(Global::RoleSettings::Sea::SmallBoatMax,Global::RoleSettings::Sea::SmallBoatBase
            +int(fleet/AiMax(1.0f,Global::RoleSettings::Sea::SmallBoatFleetMetal)));
        // INV-229: every channel respects the one small-boat budget.
        if (d.count+aiFactoryMgr.GetPendingRecruitCount(d)>=cap)
            Invariants::Violation("INV-229",d.GetName(),"SEA small boat selected over budget "+cap);
        scoutRecruited=ai.frame; return d;
    }
    void MilitaryRemoved(CCircuitUnit@ u, Unit::UseAs usage) {
        if (u !is null) lightAssaultUnits.delete(""+u.id);
        SeaNativeWaves::Removed(u);
        SeaRR04Combat::Removed(u);
    }
    class FleetPacket {
        int body=-1, started=0, phase=0, committed=0, quietSince=0, claimShips=-1;
        int lowThreatSince=-1;
        bool forceAttack=false;
        bool lightAssault=false;
        AIFloat3 point(-1,0,-1), focus(-1,0,-1);
        IUnitTask@ gather;
        IUnitTask@ target;
        array<int> ids;
    }
    class PacketSummary {
        int team=-1, body=-1, phase=0, frame=-100000, ships=0, urgent=0;
        float power=0, metal=0, enemy=0;
        bool centreReady=false;
        AIFloat3 centre(-1,0,-1), focus(-1,0,-1);
    }
    dictionary alliedPackets, packetPublished, fleetCommitment, nativeAttackMinimums;
    dictionary lightAssaultUnits;
    bool LightAssaultUnit(int id) { return lightAssaultUnits.exists(""+id); }
    class AirSupportSummary {
        int team=-1, body=-1, frame=-100000, ships=0;
        AIFloat3 target(-1,0,-1);
    }
    dictionary airSupport;
    bool HandleMessage(const string &in msg,int fromTeamId) {
        if (msg.findFirst("air-naval|")==0) {
            if (msg.length()>160 || fromTeamId==ai.teamId) return true;
            Team::Roster::Entry@ sender=Team::Roster::Get(fromTeamId);
            if (sender is null || sender.role!=AiRole::AIR) return true;
            array<string>@ f=msg.split("|");
            if (f.length()!=7 || f[1]!="1") return true;
            AirSupportSummary@ support=AirSupportSummary();
            support.team=fromTeamId; support.body=int(parseInt(f[2]));
            support.target=AIFloat3(float(parseInt(f[3])),0,float(parseInt(f[4])));
            support.ships=int(parseInt(f[5]));
            support.frame=ai.frame;
            if (support.body<0 || support.ships<=0 || support.target.x<0 || support.target.z<0) return true;
            airSupport.set(""+fromTeamId+":"+support.body,@support);
            GenericHelpers::LogUtil("[SEA][AirSupport] team="+fromTeamId+" body="+support.body
                +" ships="+support.ships+" at="+int(support.target.x)+","+int(support.target.z),1);
            return true;
        }
        if (msg.findFirst("sea-packet|")!=0) return false;
        if (msg.length()>192 || fromTeamId==ai.teamId) return true;
        Team::Roster::Entry@ sender=Team::Roster::Get(fromTeamId);
        if (sender is null || sender.role!=AiRole::SEA) return true;
        array<string>@ f=msg.split("|");
        if (f.length()!=13 || f[1]!="1") return true;
        PacketSummary@ packet=PacketSummary();
        packet.team=fromTeamId; packet.body=int(parseInt(f[2])); packet.phase=int(parseInt(f[3]));
        packet.ships=int(parseInt(f[4])); packet.power=float(parseInt(f[5]));
        packet.metal=float(parseInt(f[6])); packet.enemy=float(parseInt(f[7]));
        packet.urgent=int(parseInt(f[8]));
        packet.centre=AIFloat3(float(parseInt(f[9])),0,float(parseInt(f[10])));
        packet.focus=AIFloat3(float(parseInt(f[11])),0,float(parseInt(f[12])));
        if (packet.body<0 || packet.phase<0 || packet.phase>4 || packet.ships<0
            || packet.power<0 || packet.metal<0 || packet.enemy<0
            || packet.urgent<0 || packet.urgent>1) return true;
        packet.frame=ai.frame;
        alliedPackets.set(""+fromTeamId+":"+packet.body,@packet);
        return true;
    }
    int NativeAttackMinimum(int body) {
        int minimum=AiMax(1,Global::RoleSettings::Sea::SquadMinShips);
        if (body>=0) nativeAttackMinimums.get(""+body,minimum);
        return AiMax(1,minimum);
    }
    int ExpectedPacketShips(int body) {
        int participants=1;
        array<Team::Roster::Entry@>@ allies=Team::Roster::WithRole(AiRole::SEA);
        for (uint i=0;i<allies.length();++i) {
            Team::Roster::Entry@ entry=allies[i];
            if (entry is null || entry.teamId==ai.teamId || !aiEconomyMgr.IsTeamAlive(entry.teamId)
                || aiBattle.WaterBody(entry.startPos,false)!=body) continue;
            ++participants;
        }
        return NativeAttackMinimum(body)*participants;
    }
    void AlliedPacketStrength(int body,float &out power,float &out metal,int &out ships,
        float &out enemy,bool &out urgent,bool &out attacking,bool &out regrouping) {
        power=0; metal=0; ships=0; enemy=0; urgent=false; attacking=false; regrouping=false;
        array<string>@ keys=alliedPackets.getKeys();
        const int expiry=Global::RoleSettings::Sea::NativePacketSummaryExpirySeconds*SECOND;
        for (uint i=0;keys !is null && i<keys.length();++i) {
            PacketSummary@ packet;
            if (!alliedPackets.get(keys[i],@packet) || packet is null
                || ai.frame-packet.frame>expiry || !aiEconomyMgr.IsTeamAlive(packet.team)) {
                alliedPackets.delete(keys[i]); continue;
            }
            if (packet.body!=body || packet.ships==0) continue;
            power+=packet.power; metal+=packet.metal; ships+=packet.ships;
            enemy=AiMax(enemy,packet.enemy);
            urgent=urgent || packet.urgent!=0;
            attacking=attacking || packet.phase==1;
            regrouping=regrouping || packet.phase>=3;
        }
    }
    bool AlliedPacketAttacking(int body) {
        float power=0,metal=0,enemy=0; int ships=0;
        bool urgent=false,attacking=false,regrouping=false;
        AlliedPacketStrength(body,power,metal,ships,enemy,urgent,attacking,regrouping);
        return attacking;
    }
    int AirSupportShips(int body,const AIFloat3 &in centre) {
        int ships=0;
        array<string>@ keys=airSupport.getKeys();
        const int expiry=Global::RoleSettings::Sea::AirNavalSupportExpirySeconds*SECOND;
        for (uint i=0;keys !is null && i<keys.length();++i) {
            AirSupportSummary@ support;
            if (!airSupport.get(keys[i],@support) || support is null
                || ai.frame-support.frame>expiry || !aiEconomyMgr.IsTeamAlive(support.team)) {
                airSupport.delete(keys[i]); continue;
            }
            const float radius=Global::RoleSettings::Sea::TaskForceRadius
                +Global::RoleSettings::Sea::FleetThreatRangeMargin;
            if (support.body!=body || MapHelpers::SqDist(centre,support.target)
                >radius*radius) continue;
            ships+=support.ships;
        }
        return ships;
    }
    bool PacketHull(CCircuitUnit@ u) {
        if (SeaFactories::LightAssaultHull(u.circuitDef)) return true;
        return SeaOperations::NativeSurfaceUnit(u)
            && !SeaRR04Combat::IsAA(u.circuitDef)
            && !SeaRR04Combat::IsAntiNuke(u.circuitDef)
            && !SeaOperations::PatrolScout(u.circuitDef);
    }
    bool TierTwoPacketHull(const CCircuitDef@ definition) {
        if (definition is null) return false;
        const string name=definition.GetName();
        return name=="armcrus" || name=="armmship" || name=="armbats" || name=="armepoch"
            || name=="armlship" || name=="armexcalibur" || name=="armseadragon"
            || name=="corcrus" || name=="cormship" || name=="corbats" || name=="corblackhy"
            || name=="corfship" || name=="coronager" || name=="corprince"
            || name=="cordesolator" || name=="coresuppt3"
            || name=="leganavycruiser" || name=="leganavybattleship"
            || name=="leganavyartyship" || name=="leganavymissileship"
            || name=="leganavyflagship" || name=="leganavyantiswarm";
    }
    bool PacketHasTierTwo(FleetPacket@ packet) {
        if (packet is null) return false;
        for (uint i=0;i<packet.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
            if (PacketHull(unit) && TierTwoPacketHull(unit.circuitDef)) return true;
        }
        return false;
    }
    int PacketMinimum(FleetPacket@ packet) {
        if (packet !is null && packet.lightAssault)
            return AiMax(1,Global::RoleSettings::Sea::ScoutOpeningCount);
        const int normal=NativeAttackMinimum(packet is null ? -1 : packet.body);
        if (packet is null || packet.phase>=3 || !PacketHasTierTwo(packet)) return normal;
        return AiMax(1,AiMin(normal,Global::RoleSettings::Sea::T2PacketRequiredCruisers
            +Global::RoleSettings::Sea::T2PacketRequiredBattleships));
    }
    int PacketResumeMinimum(FleetPacket@ packet) {
        return packet is null ? AiMax(1,Global::RoleSettings::Sea::SquadMinShips)
            : SeaMath::NativePacketResumeMinimum(packet.committed,
                AiMax(1,Global::RoleSettings::Sea::SquadMinShips),
                Global::RoleSettings::Sea::NativePacketResumeShipShare);
    }
    void NoteFleetCommitment(int body,int ships) {
        if (body<0 || ships<=0) return;
        int peak=0; fleetCommitment.get(""+body,peak);
        if (ships>peak) fleetCommitment.set(""+body,ships);
    }
    bool PacketCapitalCoreReady(FleetPacket@ packet) {
        if (packet is null || packet.phase>=3) return true;
        int cruisers=0, battleships=0;
        bool tierTwo=false;
        for (uint i=0;i<packet.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
            if (!PacketHull(unit)) continue;
            const string name=unit.circuitDef.GetName();
            tierTwo=tierTwo || TierTwoPacketHull(unit.circuitDef);
            if (name=="armcrus" || name=="corcrus" || name=="leganavycruiser") ++cruisers;
            if (name=="armbats" || name=="corbats" || name=="leganavybattleship") ++battleships;
        }
        return SeaMath::CapitalPacketReady(tierTwo,cruisers,battleships,
            Global::RoleSettings::Sea::T2PacketRequiredCruisers,
            Global::RoleSettings::Sea::T2PacketRequiredBattleships);
    }
    bool PacketTask(IUnitTask@ task) {
        if (task is null) return false;
        array<string>@ keys=fleetPackets.getKeys();
        for (uint i=0;keys !is null && i<keys.length();++i) {
            FleetPacket@ packet;
            if (fleetPackets.get(keys[i],@packet) && packet !is null
                && packet.gather is task) return true;
        }
        return false;
    }
    IUnitTask@ PacketGather(FleetPacket@ packet,CCircuitUnit@ unit,const AIFloat3 &in point) {
        if (packet is null || unit is null) return null;
        IUnitTask@ gather=aiMilitaryMgr.EnqueueGather(
            TaskF::Defend(Task::FightType::ATTACK,1.0e9f),point,
            ai.frame+15*60*SECOND);
        if (gather is null) return null;
        if (packet.focus.x>=0
            && !aiMilitaryMgr.SetGatherFocus(gather,packet.focus,Global::RoleSettings::Sea::TaskForceRadius)) {
            gather.Abort(); return null;
        }
        const bool recovery=SeaRR04Combat::ConfigureCasualtyRecovery(unit,gather) !is null;
        if (packet.lightAssault && Global::RoleSettings::Sea::LightAssaultNoRetreat
            && !aiMilitaryMgr.SetSquadCombatRetreat(gather,false)) {
            gather.Abort(); return null;
        }
        const bool naval=aiMilitaryMgr.SetNavalCombat(gather,SeaRR04Combat::RecoveryHome(unit),
            Global::RoleSettings::Sea::TaskForceRadius,
            Global::RoleSettings::Sea::AlliedHarborDefenseRadius,false);
        if (!recovery || !naval) {
            gather.Abort();
            GenericHelpers::LogUtil("[SEA][Packet] gather configuration failed unit="+unit.id
                +" recovery="+(recovery?1:0)+" naval="+(naval?1:0),1);
            return null;
        }
        return gather;
    }
    AIFloat3 PacketLaneRoutePoint(int body,CCircuitUnit@ unit,const AIFloat3 &in goal,float fraction) {
        if (unit is null || body<0 || goal.x<0 || goal.z<0) return unit is null
            ? AIFloat3(-1,0,-1) : unit.GetPos(ai.frame);
        const AIFloat3 home=SeaRR04Combat::RecoveryHome(unit);
        if (home.x<0 || home.z<0) return unit.GetPos(ai.frame);
        array<AIFloat3>@ route=aiBattle.GetTerrainRoute(home,goal,5,10,1,3,1000000);
        const float target=AiMax(0.0f,AiMin(1.0f,fraction));
        float length=0;
        for (uint i=1;route !is null && i<route.length();++i)
            length+=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
        if (route is null || route.length()==0 || length<=0 || target<=0 || target>=1)
            return home;
        float travelled=0;
        for (uint i=1;i<route.length();++i) {
            const float leg=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
            if (leg<=0) continue;
            const float previous=travelled;
            travelled+=leg;
            if (travelled>=length*target) {
                const float blend=AiMax(0.0f,AiMin(1.0f,(length*target-previous)/leg));
                const AIFloat3 candidate=AIFloat3(
                    route[i-1].x+(route[i].x-route[i-1].x)*blend,0,
                    route[i-1].z+(route[i].z-route[i-1].z)*blend);
                if (aiBattle.WaterBody(candidate,false)==body
                    && aiTerrainMgr.CanMoveTo(unit,candidate)) return candidate;
                break;
            }
        }
        return home;
    }
    AIFloat3 PacketRallyPoint(int body,CCircuitUnit@ unit,const AIFloat3 &in goal) {
        return PacketLaneRoutePoint(body,unit,goal,
            Global::RoleSettings::Sea::NativePacketRallyLaneFraction);
    }
    AIFloat3 PacketFallbackPoint(int body,CCircuitUnit@ unit,const AIFloat3 &in goal,
        const AIFloat3 &in current) {
        if (unit is null || goal.x<0 || goal.z<0) return unit is null
            ? AIFloat3(-1,0,-1) : SeaRR04Combat::RecoveryHome(unit);
        const AIFloat3 home=SeaRR04Combat::RecoveryHome(unit);
        array<AIFloat3>@ route=aiBattle.GetTerrainRoute(home,goal,5,10,1,3,1000000);
        if (route is null || route.length()<2) return home;
        const float progress=SeaSquads::RouteProgress(route,current);
        const float minimum=Global::RoleSettings::Sea::NativePacketRallyLaneFraction;
        const float step=Global::RoleSettings::Sea::NativePacketFallbackLaneStep;
        float fraction=AiMax(minimum,progress-step);
        while (fraction>=minimum) {
            const AIFloat3 candidate=SeaSquads::RoutePoint(route,fraction);
            if (candidate.x>=0 && aiBattle.WaterBody(candidate,false)==body
                && aiTerrainMgr.CanMoveTo(unit,candidate)
                && aiBattle.SurfThreat(candidate)<=Global::RoleSettings::Sea::SquadSafeThreat)
                return candidate;
            fraction-=.05f;
        }
        return PacketRallyPoint(body,unit,goal);
    }
    IUnitTask@ PacketMilitaryTask(CCircuitUnit@ u) {
        if (u is null || !Global::RoleSettings::Sea::RR04Combat || !PacketHull(u)) return null;
        // A one-ship admission profile must retain the normal native DEFEND
        // task. Opening a gather here recreates a mustering gate before the
        // attack-permission path can promote the ship to ATTACK.
        if (Global::RoleSettings::Sea::SquadMinShips<=1
            && !SeaFactories::LightAssaultHull(u.circuitDef)) return null;
        const int body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
        if (body<0) return null;
        FleetPacket@ packet;
        const string key=""+body;
        if (!fleetPackets.get(key,@packet) || packet is null) {
            @packet=FleetPacket(); packet.body=body; packet.started=ai.frame;
            packet.lightAssault=SeaFactories::LightAssaultHull(u.circuitDef);
            if (!SeaSquads::AssignedGoalForBody(body,packet.focus))
                packet.focus=u.GetPos(ai.frame);
            packet.point=PacketRallyPoint(body,u,packet.focus);
            @packet.gather=PacketGather(packet,u,packet.point);
            if (packet.gather is null) return null;
            fleetPackets.set(key,@packet);
            GenericHelpers::LogUtil("[SEA][Packet] opened body="+body+" unit="+u.id
                +" rally="+int(packet.point.x)+","+int(packet.point.z),1);
        } else if (packet.gather is null || packet.gather.IsDead()) {
            fleetPackets.delete(key); return PacketMilitaryTask(u);
        }
        if (packet.ids.find(u.id)<0) packet.ids.insertLast(u.id);
        return packet.gather;
    }
    IUnitTask@ MilitaryTask(CCircuitUnit@ u) {
        if (u is null) return null;
        if (Active() && Global::RoleSettings::Sea::RespectCarrierControl
            && u.GetRulesParam("carrier_host_unit_id",-1)>=0) {
            if (u.task !is null && u.task.IsExternalControlled()) return u.task;
            return aiMilitaryMgr.EnqueueExternalControl("carrier_host_unit_id");
        }
        if (u.task !is null
            && aiMilitaryMgr.IsSquadCasualtyRecoveryActive(u.task)) return u.task;
        if (Active() && Global::RoleSettings::Sea::RR04Combat) {
            IUnitTask@ packet=PacketMilitaryTask(u);
            if (packet !is null) return packet;
        }
        if (Active() && Global::RoleSettings::Sea::RR04Combat)
            return SeaRR04Combat::MakeTask(u);
        if (Global::RoleSettings::Sea::NativeSurfaceMetalWaves) {
            IUnitTask@ wave=SeaNativeWaves::MilitaryTask(u);
            if (wave !is null) return wave;
        }
        return aiMilitaryMgr.DefaultMakeTask(u);
    }
    void EnforceNativeSurfaceOwnership(CCircuitUnit@ u) {
        if (!SeaOperations::NativeSurfaceUnit(u) || u.task is null) return;
        IFighterTask@ fighter=cast<IFighterTask>(u.task);
        CRouteTask@ route=fighter is null ? null : cast<CRouteTask>(fighter);
        if (route is null) return;
        GenericHelpers::LogUtil("[SEA][NativeSurface] route-owner violation unit="+u.id
            +" def="+u.circuitDef.GetName(),1);
        IUnitTask@ replacement=null;
        if (Global::RoleSettings::Sea::NativeSurfaceMetalWaves) {
            @replacement=SeaNativeWaves::MilitaryTask(u);
        }
        if (replacement is null) @replacement=aiMilitaryMgr.DefaultMakeTask(u);
        if (replacement !is null && !replacement.IsDead()
            && aiMilitaryMgr.TransferUnit(u,replacement)) return;
        if (replacement !is null && !replacement.IsDead()
            && replacement.GetUnits().length()==0) replacement.Abort();
        GenericHelpers::LogUtil("[SEA][NativeSurface] transfer failed unit="+u.id
            +" def="+u.circuitDef.GetName(),1);
    }
    class PacketGroup {
        IUnitTask@ task;
        array<int> ids;
        AIFloat3 centre(-1,0,-1);
    }
    void PrunePacket(FleetPacket@ packet) {
        if (packet is null) return;
        for (int i=int(packet.ids.length())-1;i>=0;--i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
            if (unit is null || !PacketHull(unit)) {
                packet.ids.removeAt(uint(i));
                continue;
            }
            if (!packet.lightAssault && packet.gather !is null && !packet.gather.IsDead()
                && unit.task !is packet.gather && packet.phase==0) {
                packet.ids.removeAt(uint(i));
            }
        }
    }
    bool LightAssaultUnitStillOpening(CCircuitUnit@ unit) {
        return unit !is null && unit.GetBuildProgress()>=1
            && SeaFactories::LightAssaultHull(unit.circuitDef);
    }
    bool RestoreLightAssaultGather(FleetPacket@ packet) {
        if (packet is null || !packet.lightAssault
            || packet.gather !is null && !packet.gather.IsDead()) return true;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!LightAssaultUnitStillOpening(unit)
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=packet.body) continue;
            @packet.gather=PacketGather(packet,unit,packet.point);
            if (packet.gather !is null) {
                GenericHelpers::LogUtil("[SEA][LightAssault] restored gather ships="
                    +packet.ids.length()+" anchor="+unit.id,1);
                return true;
            }
        }
        return false;
    }
    void ClaimLightAssaultPacket(FleetPacket@ packet) {
        if (packet is null || !packet.lightAssault || packet.gather is null
            || packet.gather.IsDead()) return;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (unit is null || !LightAssaultUnitStillOpening(unit)
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=packet.body) continue;
            if (packet.ids.find(unit.id)<0) packet.ids.insertLast(unit.id);
        }
        if (int(packet.ids.length())!=packet.claimShips) {
            packet.claimShips=int(packet.ids.length());
            GenericHelpers::LogUtil("[SEA][LightAssault] gathered ships="
                +packet.claimShips+" wanted="
                +AiMax(1,Global::RoleSettings::Sea::ScoutOpeningCount),1);
        }
        TransferPacketUnits(packet,packet.gather);
    }
    bool ConnectedFleet(const array<int>& in ids,const array<int>& in neighbours) {
        uint total=0;
        array<AIFloat3> positions;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (unit is null) continue;
            positions.insertLast(unit.GetPos(ai.frame)); ++total;
        }
        for (uint i=0;i<neighbours.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(neighbours[i]);
            if (unit is null) continue;
            positions.insertLast(unit.GetPos(ai.frame));
        }
        if (total==0) return false;
        const float radius=Global::RoleSettings::Sea::SquadReleaseCohesionRadius;
        array<bool> linked(positions.length(),false);
        array<uint> pending;
        linked[0]=true; pending.insertLast(0);
        // O(n^2) on one packet census per second. Each ship can connect through
        // other ships, but disconnected mini-clusters never count as a fleet.
        for (uint cursor=0;cursor<pending.length();++cursor) {
            const uint from=pending[cursor];
            for (uint j=0;j<positions.length();++j) {
                if (linked[j]
                    || MapHelpers::SqDist(positions[from],positions[j])>radius*radius) continue;
                linked[j]=true;
                pending.insertLast(j);
            }
        }
        return pending.length()==positions.length();
    }
    bool PacketBeyondFormationLeash(const PacketGroup@ group,AIFloat3 &out anchor) {
        anchor=AIFloat3(-1,0,-1);
        if (group is null || group.ids.length()<2) return false;
        const float leash=Global::RoleSettings::Sea::FleetFormationLeash;
        if (leash<=0) return false;
        float slowest=1.0e30f;
        array<AIFloat3> positions;
        for (uint i=0;i<group.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
            if (unit is null) continue;
            const AIFloat3 position=unit.GetPos(ai.frame);
            positions.insertLast(position);
            const float speed=unit.circuitDef.GetSpeed();
            if (speed>0 && speed<slowest) { slowest=speed; anchor=position; }
        }
        if (anchor.x<0 || positions.length()<2) return false;
        for (uint i=0;i<positions.length();++i)
            if (MapHelpers::SqDist(positions[i],anchor)>leash*leash) return true;
        return false;
    }
    void PacketGroupForTask(IUnitTask@ task,int body,PacketGroup@ group) {
        @group.task=task; group.ids.resize(0); group.centre=AIFloat3(0,0,0);
        if (task is null || task.IsDead()) return;
        array<CCircuitUnit@>@ units=task.GetUnits();
        for (uint i=0;i<units.length();++i) {
            CCircuitUnit@ unit=units[i];
            if (unit is null || !PacketHull(unit)
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=body) continue;
            group.ids.insertLast(unit.id);
            group.centre+=unit.GetPos(ai.frame);
        }
        if (group.ids.length()>0) group.centre=group.centre/float(group.ids.length());
    }
    PacketGroup@ LargestNativeGroup(FleetPacket@ packet) {
        PacketGroup@ best=null;
        array<IUnitTask@> seen;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!PacketHull(unit) || unit.task is null || unit.task is packet.gather
                || PacketTask(unit.task) || unit.task.GetType()==int(Task::Type::RETREAT)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null || (fighter.GetFightType()!=int(Task::FightType::ATTACK)
                    && fighter.GetFightType()!=int(Task::FightType::DEFEND))
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=packet.body) continue;
            bool duplicate=false;
            for (uint j=0;j<seen.length();++j)
                if (seen[j] is unit.task) { duplicate=true; break; }
            if (duplicate) continue;
            seen.insertLast(unit.task);
            PacketGroup@ candidate=PacketGroup();
            PacketGroupForTask(unit.task,packet.body,candidate);
            if (best is null || candidate.ids.length()>best.ids.length())
                @best=candidate;
        }
        return best;
    }
    bool TransferPacketUnits(FleetPacket@ packet,IUnitTask@ target) {
        if (packet is null || target is null || target.IsDead()) return false;
        bool all=true;
        for (uint i=0;i<packet.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
            if (unit is null || unit.task is target) continue;
            if (!aiMilitaryMgr.TransferUnit(unit,target)) all=false;
        }
        return all;
    }
    float LocalFleetMetal(const PacketGroup@ group) {
        if (group is null) return 0;
        float metal=0;
        for (uint i=0;i<group.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
            if (unit !is null) metal+=unit.circuitDef.costM*unit.GetHealthPercent();
        }
        return metal;
    }
    float LocalFleetPower(const PacketGroup@ group) {
        if (group is null) return 0;
        float power=0;
        for (uint i=0;i<group.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
            if (unit !is null) power+=unit.circuitDef.power*unit.GetHealthPercent();
        }
        return power;
    }
    bool FleetHealthReady(const PacketGroup@ group) {
        if (group is null || group.ids.length()==0) return false;
        float health=0;
        int count=0;
        for (uint i=0;i<group.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
            if (unit is null) continue;
            const float value=unit.GetHealthPercent();
            if (value<=Global::RoleSettings::Sea::SquadronPushHealth) return false;
            health+=value;
            ++count;
        }
        return count>0
            && health/float(count)>Global::RoleSettings::Sea::SquadronPushHealth;
    }
    float LocalEnemyMetal(int body,const PacketGroup@ group) {
        float metal=0;
        if (group is null || group.ids.length()==0) return 0;
        float radius=Global::RoleSettings::Sea::FleetThreatRangeMargin;
        for (uint i=0;i<group.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
            if (unit is null) continue;
            radius=AiMax(radius,unit.circuitDef.GetMaxRange(1)
                +Global::RoleSettings::Sea::FleetThreatRangeMargin);
        }
        const int contacts=aiBattle.GetSeaForceCount();
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&(1|8|128))!=0 || aiBattle.GetSeaForceBody(i)!=body) continue;
            bool near=false;
            for (uint j=0;j<group.ids.length() && !near;++j) {
                CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[j]);
                if (unit !is null && MapHelpers::SqDist(unit.GetPos(ai.frame),
                    aiBattle.GetSeaForcePos(i))<=radius*radius) near=true;
            }
            if (!near) continue;
            const int defId=aiBattle.GetSeaForceDefId(i);
            const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
            const bool armed=d !is null && d.GetBuildSpeed()<=0 && !d.IsAbleToFly()
                && (d.HasSurfToLand() || d.HasSubToLand()
                    || d.HasSurfToWater() || d.HasSubToWater());
            if (armed) metal+=aiBattle.GetSeaForceCost(i);
            else if ((flags&16)!=0) metal+=Global::RoleSettings::Sea::UnknownSubContactMetal;
        }
        return metal;
    }
    float LocalEnemyMetal(int body,const AIFloat3 &in centre) {
        const float radius=Global::RoleSettings::Sea::TaskForceRadius;
        float metal=0;
        const int contacts=aiBattle.GetSeaForceCount();
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&(1|8|128))!=0 || aiBattle.GetSeaForceBody(i)!=body
                || MapHelpers::SqDist(centre,aiBattle.GetSeaForcePos(i))>radius*radius) continue;
            const int defId=aiBattle.GetSeaForceDefId(i);
            const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
            if (d !is null && d.GetBuildSpeed()<=0 && !d.IsAbleToFly()
                && (d.HasSurfToLand() || d.HasSubToLand()
                    || d.HasSurfToWater() || d.HasSubToWater()))
                metal+=aiBattle.GetSeaForceCost(i);
            else if ((flags&16)!=0) metal+=Global::RoleSettings::Sea::UnknownSubContactMetal;
        }
        return metal;
    }
    bool LocalEnemyInRange(int body,const PacketGroup@ group) {
        if (group is null || group.ids.length()==0 || body<0) return false;
        const int contacts=aiBattle.GetSeaForceCount();
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&(1|8|128))!=0 || aiBattle.GetSeaForceBody(i)!=body) continue;
            const int targetDefId=aiBattle.GetSeaForceDefId(i);
            const CCircuitDef@ targetDef=targetDefId>=0 ? ai.GetCircuitDef(targetDefId) : null;
            if (targetDef is null || targetDef.GetBuildSpeed()>0 || targetDef.IsAbleToFly())
                continue;
            const bool submerged=(flags&2)!=0;
            const AIFloat3 target=aiBattle.GetSeaForcePos(i);
            for (uint member=0;member<group.ids.length();++member) {
                CCircuitUnit@ own=ai.GetTeamUnit(group.ids[member]);
                if (own is null) continue;
                const CCircuitDef@ d=own.circuitDef;
                const bool compatible=submerged ? d.HasSurfToWater() || d.HasSubToWater()
                    : d.HasSurfToLand() || d.HasSurfToWater();
                if (!compatible) continue;
                const float range=d.GetMaxRange(submerged ? 2 : 1)*1.05f;
                if (range>0 && MapHelpers::SqDist(own.GetPos(ai.frame),target)<=range*range)
                    return true;
            }
        }
        return false;
    }
    void AuthorizeNativeSurfaceAttacks() {
        if (!Global::RoleSettings::Sea::NativeSurfaceCombat
            || !Global::RoleSettings::Sea::RR04Combat) return;
        array<IUnitTask@> checked;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!SeaOperations::NativeSurfaceUnit(unit) || unit.task is null
                || PacketTask(unit.task)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null
                || fighter.GetFightType()!=int(Task::FightType::DEFEND)) continue;
            bool duplicate=false;
            for (uint j=0;j<checked.length();++j)
                if (checked[j] is unit.task) { duplicate=true; break; }
            if (duplicate) continue;
            checked.insertLast(unit.task);
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            PacketGroup@ group=PacketGroup();
            PacketGroupForTask(unit.task,body,group);
            const float own=LocalFleetMetal(group);
            if (body<0 || group.ids.length()==0 || own<=0) continue;
            const bool healthReady=FleetHealthReady(group);
            NoteFleetCommitment(body,group.ids.length());
            float enemy=LocalEnemyMetal(body,group);
            float alliedPower=0,alliedMetal=0,alliedEnemy=0; int alliedShips=0;
            bool alliedUrgent=false,alliedAttacking=false,alliedRegrouping=false;
            if (Global::RoleSettings::Sea::NativePacketAlliedCoordination) {
                AlliedPacketStrength(body,alliedPower,alliedMetal,alliedShips,alliedEnemy,
                    alliedUrgent,alliedAttacking,alliedRegrouping);
                enemy=AiMax(enemy,alliedEnemy);
            }
            const bool airCommit=group.ids.length()>=uint(AiMax(1,Global::RoleSettings::Sea::SquadMinShips))
                && AirSupportShips(body,group.centre)>0;
            const bool contact=LocalEnemyInRange(body,group);
            aiMilitaryMgr.SetSquadAttackPermission(unit.task,
                healthReady && SeaMath::NativePacketCombinedRelease(own,alliedMetal,enemy,
                    Global::RoleSettings::Sea::NativePacketCombinedEnemyRatio,
                    contact || UrgentHostile(body) || alliedUrgent || airCommit));
        }
    }
    bool ReleasePacket(FleetPacket@ packet,IUnitTask@ gather) {
        if (packet is null || gather is null || gather.IsDead()) return false;
        array<int> ids;
        if (packet.lightAssault) {
            for (uint i=0;i<packet.ids.length();++i) {
                CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
                if (unit !is null && PacketHull(unit)) ids.insertLast(unit.id);
            }
        } else {
            array<CCircuitUnit@>@ units=gather.GetUnits();
            for (uint i=0;i<units.length();++i)
                if (units[i] !is null && PacketHull(units[i])) ids.insertLast(units[i].id);
        }
        const int minimum=packet.phase==3 ? PacketResumeMinimum(packet) : PacketMinimum(packet);
        if (ids.length()<uint(minimum)) return false;
        if (!PacketCapitalCoreReady(packet)) {
            GenericHelpers::LogUtil("[SEA][Packet] holding T2 hulls for "
                +int(Global::RoleSettings::Sea::T2PacketRequiredCruisers)+" cruisers and "
                +int(Global::RoleSettings::Sea::T2PacketRequiredBattleships)+" battleship body="
                +packet.body+" ships="+ids.length(),2);
            return false;
        }
        PacketGroup@ group=PacketGroup();
        PacketGroupForTask(gather,packet.body,group);
        if (!packet.lightAssault && !FleetHealthReady(group)) {
            GenericHelpers::LogUtil("[SEA][Packet] health hold body="+packet.body
                +" ships="+group.ids.length(),1);
            return false;
        }
        const float own=LocalFleetMetal(group);
        float enemy=LocalEnemyMetal(packet.body,group);
        float alliedPower=0,alliedMetal=0,alliedEnemy=0; int alliedShips=0; bool alliedUrgent=false;
        bool alliedAttacking=false,alliedRegrouping=false;
        AlliedPacketStrength(packet.body,alliedPower,alliedMetal,alliedShips,alliedEnemy,
            alliedUrgent,alliedAttacking,alliedRegrouping);
        const bool airSupport=ids.length()>=uint(AiMax(1,Global::RoleSettings::Sea::SquadMinShips))
            && AirSupportShips(packet.body,group.centre)>0;
        const bool contact=LocalEnemyInRange(packet.body,group);
        const bool strengthUrgent=contact || UrgentHostile(packet.body) || alliedUrgent || airSupport;
        enemy=AiMax(enemy,alliedEnemy);
        const float combinedMetal=own+alliedMetal;
        const float combinedPower=alliedPower+LocalFleetPower(group);
        GenericHelpers::LogUtil("[SEA][Packet] launch power body="+packet.body
            +" own="+int(own)+" allied="+int(alliedMetal)+" enemy="+int(enemy)
            +" ships="+ids.length()+" allyShips="+alliedShips
            +" power="+int(combinedPower),2);
        if (!packet.lightAssault && !packet.forceAttack
            && !SeaMath::NativePacketCombinedRelease(own,alliedMetal,enemy,
                Global::RoleSettings::Sea::NativePacketCombinedEnemyRatio,strengthUrgent)) {
            GenericHelpers::LogUtil("[SEA][Packet] launch held body="+packet.body
                +" ships="+ids.length()+" combined="+int(combinedMetal)
                +" enemy="+int(enemy)+" urgent="+(strengthUrgent ? 1 : 0),2);
            return false;
        }
        if (!aiMilitaryMgr.ReleaseGather(gather,ids)) return false;
        if (packet.lightAssault) {
            for (uint i=0;i<ids.length();++i) lightAssaultUnits.set(""+ids[i],true);
            aiTerrainMgr.SetLayoutInt("sea.lightAssault.released",1);
            GenericHelpers::LogUtil("[SEA][LightAssault] released ships="+ids.length(),1);
        }
        if (enemy>0 || strengthUrgent) victoryCombatSeen.set(""+packet.body,true);
        if (packet.phase==3)
            packetMaintenanceAfter.set(""+packet.body,ai.frame+30*SECOND);
        const int nextMinimum=1;
        nativeAttackMinimums.set(""+packet.body,nextMinimum);
        GenericHelpers::LogUtil("[SEA][Packet] released body="+packet.body
            +" ships="+ids.length()+" nextMinimum="+nextMinimum,1);
        return true;
    }
    void AdvanceNativeSurfacePackets() {
        if (ai.frame-packetTick<SECOND || !Global::RoleSettings::Sea::RR04Combat) return;
        packetTick=ai.frame;
        array<string>@ keys=fleetPackets.getKeys();
        for (uint p=0;keys !is null && p<keys.length();++p) {
            FleetPacket@ packet;
            if (!fleetPackets.get(keys[p],@packet) || packet is null) { fleetPackets.delete(keys[p]); continue; }
            PrunePacket(packet);
            if (packet.phase==0 && packet.lightAssault
                && !RestoreLightAssaultGather(packet)) continue;
            if (packet.phase==0) ClaimLightAssaultPacket(packet);
            if ((!packet.lightAssault
                    && (packet.gather is null || packet.gather.IsDead() || packet.ids.length()==0))) {
                fleetPackets.delete(keys[p]); continue;
            }
            if (packet.gather is null || packet.gather.IsDead() || packet.ids.length()==0) continue;
            PacketGroup@ main=packet.phase==0 && !packet.lightAssault
                ? LargestNativeGroup(packet) : null;
            if (packet.phase==0 && main !is null && main.ids.length()>0) {
                // New production is a one-way append to the active majority.
                // Its units travel to the existing task; the combat fleet never
                // returns to the builder or changes its offensive owner.
                CCircuitUnit@ anchor=ai.GetTeamUnit(packet.ids[0]);
                IUnitTask@ joiner=PacketGather(packet,anchor,main.centre);
                if (joiner is null) continue;
                @packet.gather=joiner; @packet.target=main.task; packet.point=main.centre;
                packet.phase=1;
                if (!TransferPacketUnits(packet,joiner)) {
                    GenericHelpers::LogUtil("[SEA][Packet] join-transfer incomplete body="+packet.body,1);
                    continue;
                }
                GenericHelpers::LogUtil("[SEA][Packet] joins active main body="+packet.body
                    +" packet="+packet.ids.length()+" main="+main.ids.length()
                    +" at="+int(main.centre.x)+","+int(main.centre.z),1);
                continue;
            }
            const int minimum=PacketMinimum(packet);
            if (packet.ids.length()<uint(minimum)) continue;
            if (!PacketCapitalCoreReady(packet)) {
                GenericHelpers::LogUtil("[SEA][Packet] T2 core waiting body="+packet.body
                    +" ships="+packet.ids.length(),2);
                continue;
            }
            if (packet.phase==0) {
                array<int> none;
                if (packet.lightAssault) {
                    if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    continue;
                }
                if (Global::RoleSettings::Sea::NativePacketAlliedCoordination
                    && AlliedPacketAttacking(packet.body)) {
                    if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    continue;
                }
                if (!ConnectedFleet(packet.ids,none)) {
                    GenericHelpers::LogUtil("[SEA][Packet] holding body="+packet.body
                        +" ships="+packet.ids.length()+" for 100-elmo muster",2);
                    continue;
                }
                if (main is null || main.ids.length()==0) {
                    if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    continue;
                }
            }
            if (packet.phase==1) {
                if (packet.target is null || packet.target.IsDead()) {
                    packet.phase=0;
                    @packet.target=null;
                    GenericHelpers::LogUtil("[SEA][Packet] join target lost body="+packet.body
                        +" ships="+packet.ids.length(),1);
                    continue;
                }
                array<int> targetIds;
                PacketGroup@ target=PacketGroup();
                PacketGroupForTask(packet.target,packet.body,target);
                for (uint i=0;i<target.ids.length();++i) targetIds.insertLast(target.ids[i]);
                if (target.ids.length()>0
                    && MapHelpers::SqDist(packet.point,target.centre)>96.0f*96.0f
                    && aiMilitaryMgr.SetGatherPosition(packet.gather,target.centre)) {
                    packet.point=target.centre;
                    GenericHelpers::LogUtil("[SEA][Packet] join retarget body="+packet.body
                        +" packet="+packet.ids.length()+" main="+target.ids.length()
                        +" at="+int(packet.point.x)+","+int(packet.point.z),2);
                }
                if (targetIds.length()==0 || !ConnectedFleet(packet.ids,targetIds)) continue;
                if (TransferPacketUnits(packet,packet.target)) fleetPackets.delete(keys[p]);
                continue;
            }
            if (packet.phase==4) {
                if (VictoryStandby(packet.body)) {
                    packetMaintenanceAfter.set(""+packet.body,ai.frame+30*SECOND);
                    continue;
                }
                if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                continue;
            }
            if (packet.phase==3) {
                PacketGroup@ recovering=PacketGroup();
                PacketGroupForTask(packet.gather,packet.body,recovering);
                const float ownMetal=LocalFleetMetal(recovering);
                const float enemyMetal=LocalEnemyMetal(packet.body,recovering);
                const int resumeMinimum=PacketResumeMinimum(packet);
                const bool enoughShips=int(recovering.ids.length())>=resumeMinimum;
                const bool lowThreat=ownMetal>0 && enemyMetal<ownMetal;
                if (lowThreat) {
                    if (packet.lowThreatSince<0) packet.lowThreatSince=ai.frame;
                } else {
                    packet.lowThreatSince=-1;
                }
                const bool rebuilt=SeaMath::NativePacketResumeReady(
                    int(recovering.ids.length()),
                    resumeMinimum,ai.frame-packet.quietSince,
                    Global::RoleSettings::Sea::NativePacketResumeQuietSeconds*SECOND);
                const bool advantageHeld=enoughShips && lowThreat
                    && SeaMath::NativePacketLowThreatReady(
                    ownMetal,enemyMetal,ai.frame-packet.lowThreatSince,
                    Global::RoleSettings::Sea::NativePacketLowContactSeconds*SECOND);
                if (rebuilt || advantageHeld) {
                    packet.forceAttack=advantageHeld;
                    GenericHelpers::LogUtil("[SEA][Packet] bounded resume body="+packet.body
                        +" ships="+recovering.ids.length()+" required="+PacketResumeMinimum(packet)
                        +" own="+int(ownMetal)+" enemy="+int(enemyMetal)
                        +" low="+(packet.lowThreatSince<0 ? 0 : (ai.frame-packet.lowThreatSince)/SECOND)
                        +" advantage="+(advantageHeld ? 1 : 0)
                        +" age="+((ai.frame-packet.quietSince)/SECOND),1);
                    if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    continue;
                }
            }
            array<int> none;
            if (ConnectedFleet(packet.ids,none) && ReleasePacket(packet,packet.gather))
                fleetPackets.delete(keys[p]);
        }
        array<IUnitTask@> checked;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!PacketHull(unit) || unit.task is null || PacketTask(unit.task)
                || unit.task.GetType()==int(Task::Type::RETREAT)
                || aiMilitaryMgr.IsSquadCasualtyRecoveryActive(unit.task)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null) continue;
            const int fightType=fighter.GetFightType();
            if (fightType!=int(Task::FightType::ATTACK)
                && fightType!=int(Task::FightType::DEFEND)) continue;
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            if (body<0 || fleetPackets.exists(""+body)) continue;
            int maintenanceAfter=ai.frame;
            if (packetMaintenanceAfter.get(""+body,maintenanceAfter)
                && ai.frame<maintenanceAfter) continue;
            bool duplicate=false;
            for (uint j=0;j<checked.length();++j)
                if (checked[j] is unit.task) { duplicate=true; break; }
            if (duplicate) continue;
            checked.insertLast(unit.task);
            PacketGroup@ group=PacketGroup();
            PacketGroupForTask(unit.task,body,group);
            NoteFleetCommitment(body,group.ids.length());
            bool noRetreat=!aiMilitaryMgr.IsSquadCombatRetreat(unit.task);
            for (uint j=0;j<group.ids.length() && !noRetreat;++j)
                noRetreat=LightAssaultUnit(group.ids[j]);
            if (noRetreat) {
                packetMaintenanceAfter.set(""+body,ai.frame+30*SECOND);
                continue;
            }
            const bool standby=VictoryStandby(body);
            if (group.ids.length()==0) continue;
            const int minimum=1;
            AIFloat3 cohesionAnchor;
            bool reform=PacketBeyondFormationLeash(group,cohesionAnchor);
            const float own=LocalFleetMetal(group);
            float enemy=LocalEnemyMetal(body,group);
            float alliedPower=0,alliedMetal=0,alliedEnemy=0; int alliedShips=0;
            bool alliedUrgent=false,alliedAttacking=false,alliedRegrouping=false;
            if (Global::RoleSettings::Sea::NativePacketAlliedCoordination) {
                AlliedPacketStrength(body,alliedPower,alliedMetal,alliedShips,alliedEnemy,
                    alliedUrgent,alliedAttacking,alliedRegrouping);
                enemy=AiMax(enemy,alliedEnemy);
            }
            const bool airCommit=group.ids.length()>=uint(minimum)
                && AirSupportShips(body,group.centre)>0;
            const bool strengthUrgent=UrgentHostile(body) || alliedUrgent || airCommit;
            // A fast reinforcement can exceed the formation leash in clear
            // water without threatening the main fleet. The native movement
            // path carries the slowest speed and the reinforcement joins the
            // moving majority; only a real local threat warrants a full regroup.
            if (enemy<=0 && !strengthUrgent) reform=false;
            if (!reform && !standby && group.ids.length()>=uint(minimum)
                && SeaMath::NativePacketCombinedRelease(own,alliedMetal,enemy,
                    Global::RoleSettings::Sea::NativePacketCombinedEnemyRatio,strengthUrgent)) {
                packetMaintenanceAfter.set(""+body,ai.frame+30*SECOND);
                continue;
            }
            FleetPacket@ packet=FleetPacket();
            packet.body=body; packet.started=ai.frame; packet.phase=standby ? 4 : 3;
            packet.quietSince=ai.frame;
            int peak=0; fleetCommitment.get(""+body,peak);
            packet.committed=AiMax(group.ids.length(),peak);
            packet.point=reform ? cohesionAnchor : PacketFallbackPoint(body,unit,packet.focus,group.centre);
            if (packet.point.x<0) packet.point=group.centre;
            SeaSquads::AssignedGoalForBody(body,packet.focus);
            if (packet.focus.x<0) packet.focus=packet.point;
            for (uint j=0;j<group.ids.length();++j) packet.ids.insertLast(group.ids[j]);
            if (standby) for (uint j=0;j<owned.length();++j) {
                CCircuitUnit@ member=ai.GetTeamUnit(owned[j]);
                if (!PacketHull(member) || member.task is null
                    || aiBattle.WaterBody(member.GetPos(ai.frame),false)!=body
                    || packet.ids.find(member.id)>=0) continue;
                packet.ids.insertLast(member.id);
            }
            @packet.gather=PacketGather(packet,unit,packet.point);
            if (packet.gather is null) continue;
            bool transferred=true;
            if (!TransferPacketUnits(packet,packet.gather)) transferred=false;
            if (!transferred) {
                packet.gather.Abort();
                continue;
            }
            fleetPackets.set(""+body,@packet);
            GenericHelpers::LogUtil("[SEA][Packet] maintenance regroup body="+body
                +" ships="+packet.ids.length()+" reform="+(reform ? 1 : 0)
                +" own="+int(own)+" enemy="+int(enemy)
                +" at="+int(packet.point.x)+","+int(packet.point.z),1);
        }
    }
    class FleetTask {
        IUnitTask@ task;
        int body=-1;
        int members=0;
        int anchor=2147483647;
        bool recovery=false;
        bool attacking=false;
    }
    void ConsolidateNativeSurfaceFleet() {
        if (!Global::RoleSettings::Sea::NativeSurfaceCombat
            || !Global::RoleSettings::Sea::RR04Combat) return;
        array<FleetTask@> groups;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            if (!SeaOperations::NativeSurfaceUnit(u) || u.task is null
                || PacketTask(u.task)
                || SeaRR04Combat::IsAA(u.circuitDef)
                || SeaRR04Combat::IsAntiNuke(u.circuitDef)
                || SeaOperations::PatrolScout(u.circuitDef)
                || u.task.IsExternalControlled()
                || u.task.GetType()==int(Task::Type::PLAYER)
                || u.task.GetType()==int(Task::Type::RETREAT)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(u.task);
            if (fighter is null) continue;
            const int fight=fighter.GetFightType(), body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
            if (body<0 || (fight!=int(Task::FightType::ATTACK)
                    && fight!=int(Task::FightType::DEFEND))) continue;
            FleetTask@ group=null;
            for (uint g=0;g<groups.length();++g) {
                if (groups[g].body==body && groups[g].task is u.task) { @group=groups[g]; break; }
            }
            if (group is null) {
                @group=FleetTask(); @group.task=u.task; group.body=body;
                groups.insertLast(group);
            }
            ++group.members;
            group.anchor=AiMin(group.anchor,u.id);
            group.attacking=group.attacking || fight==int(Task::FightType::ATTACK);
            group.recovery=group.recovery
                || aiMilitaryMgr.IsSquadCasualtyRecoveryActive(group.task);
        }
        array<FleetTask@> targets;
        for (uint i=0;i<groups.length();++i) {
            FleetTask@ best=null;
            for (uint t=0;t<targets.length();++t)
                if (targets[t].body==groups[i].body) { @best=targets[t]; break; }
            if (best is null) {
                targets.insertLast(groups[i]);
            } else if ((groups[i].recovery && !best.recovery)
                    || (!groups[i].recovery && !best.recovery
                        && groups[i].attacking && !best.attacking)
                    || (groups[i].recovery==best.recovery
                        && groups[i].attacking==best.attacking
                        && (groups[i].members>best.members
                            || (groups[i].members==best.members
                                && groups[i].anchor<best.anchor)))) {
                for (uint t=0;t<targets.length();++t)
                    if (targets[t] is best) { @targets[t]=groups[i]; break; }
            }
        }
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            if (!SeaOperations::NativeSurfaceUnit(u) || u.task is null
                || SeaRR04Combat::IsAA(u.circuitDef)
                || SeaRR04Combat::IsAntiNuke(u.circuitDef)
                || SeaOperations::PatrolScout(u.circuitDef)
                || u.task.IsExternalControlled()
                || u.task.GetType()==int(Task::Type::PLAYER)) continue;
            const bool recoveredRetreat=u.task.GetType()==int(Task::Type::RETREAT)
                && u.GetHealthPercent()>=Global::RoleSettings::Sea::ForwardRepairHealth;
            if (u.task.GetType()==int(Task::Type::RETREAT) && !recoveredRetreat) continue;
            const int body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
            FleetTask@ target=null;
            for (uint t=0;t<targets.length();++t)
                if (targets[t].body==body) { @target=targets[t]; break; }
            if (target is null || u.task is target.task) continue;
            // Packet gathering is an explicit ownership transition. Generic
            // fleet consolidation must not steal these units in the same tick.
            if (PacketTask(u.task)) continue;
            if (aiMilitaryMgr.TransferUnit(u,target.task)) {
                GenericHelpers::LogUtil("[SEA][Fleet] reunited body="+body+" unit="+u.id
                    +" members="+target.members,1);
            } else {
                GenericHelpers::LogUtil("[SEA][Fleet] reunion failed body="+body+" unit="+u.id,1);
            }
        }
    }
    void PublishNativeSurfaceStats() {
        if (!Global::RoleSettings::Sea::NativeSurfaceCombat
            || ai.frame-nativeStatsFrame<30*SECOND) return;
        nativeStatsFrame=ai.frame;
        int nativeShips=0, routeShips=0, attackShips=0, defendShips=0;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            if (!SeaOperations::NativeSurfaceUnit(u)) continue;
            ++nativeShips;
            if (u.task is null) continue;
            IFighterTask@ fighter=cast<IFighterTask>(u.task);
            CRouteTask@ route=fighter is null ? null : cast<CRouteTask>(fighter);
            if (route !is null) { ++routeShips; continue; }
            if (fighter is null) continue;
            const int fight=fighter.GetFightType();
            if (fight==int(Task::FightType::ATTACK)) ++attackShips;
            else if (fight==int(Task::FightType::DEFEND)) ++defendShips;
            array<CCircuitUnit@>@ members=fighter.GetUnits();
            if (members.length()<=1 || members[0] !is u) continue;
            bool mixed=false; string names="", firstName="";
            for (uint member=0;member<members.length();++member) {
                CCircuitUnit@ ship=members[member];
                if (ship is null || !SeaOperations::NativeSurfaceUnit(ship)) continue;
                if (firstName.length()==0) firstName=ship.circuitDef.GetName();
                else if (ship.circuitDef.GetName()!=firstName) mixed=true;
                if (names.length()>0) names+=",";
                names+=ship.circuitDef.GetName();
            }
            GenericHelpers::LogUtil("[SEA][NativeSurfaceTask] fight="+fight
                +" units="+members.length()+" mixed="+(mixed ? 1 : 0)+" defs="+names,1);
        }
        GenericHelpers::LogUtil("[SEA][NativeSurface] owner=native ships="+nativeShips
            +" attack="+attackShips+" defend="+defendShips+" route="+routeShips,1);
    }
    void PublishPacketState() {
        if (!Global::RoleSettings::Sea::NativePacketAlliedCoordination) return;
        dictionary summaries;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!SeaOperations::NativeSurfaceUnit(unit) || unit.task is null
                || unit.task.GetType()==int(Task::Type::RETREAT)
                || unit.task.IsExternalControlled()) continue;
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            if (body<0) continue;
            const string key=""+body;
            PacketSummary@ summary;
            if (!summaries.get(key,@summary) || summary is null) {
                @summary=PacketSummary(); summary.team=ai.teamId; summary.body=body;
                summary.centre=AIFloat3(0,0,0); summaries.set(key,@summary);
            }
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter !is null && fighter.GetFightType()==int(Task::FightType::ATTACK))
                summary.phase=1;
            const float health=unit.GetHealthPercent();
            summary.ships+=1;
            summary.power+=unit.circuitDef.power*health;
            summary.metal+=unit.circuitDef.costM*health;
            summary.centre+=unit.GetPos(ai.frame);
        }
        array<string>@ packetKeys=fleetPackets.getKeys();
        for (uint p=0;p<packetKeys.length();++p) {
            FleetPacket@ packet;
            if (!fleetPackets.get(packetKeys[p],@packet) || packet is null
                || packet.gather is null || packet.gather.IsDead()) continue;
            PacketGroup@ group=PacketGroup();
            PacketGroupForTask(packet.gather,packet.body,group);
            PacketSummary@ summary=PacketSummary();
            summary.team=ai.teamId; summary.body=packet.body; summary.phase=packet.phase;
            summary.ships=int(group.ids.length()); summary.centre=group.centre;
            summary.centreReady=true;
            summary.power=LocalFleetPower(group); summary.metal=LocalFleetMetal(group);
            summary.focus=packet.focus;
            summaries.set(""+packet.body,@summary);
        }
        array<string>@ keys=summaries.getKeys();
        const int cadence=Global::RoleSettings::Sea::NativePacketSummarySeconds*SECOND;
        for (uint i=0;i<keys.length();++i) {
            PacketSummary@ summary;
            if (!summaries.get(keys[i],@summary) || summary is null || summary.ships<=0) continue;
            int published=-100000;
            packetPublished.get(keys[i],published);
            if (ai.frame-published<cadence) continue;
            packetPublished.set(keys[i],ai.frame);
            summary.frame=ai.frame;
            if (!summary.centreReady && summary.centre.x>=0 && summary.centre.z>=0) {
                summary.centre.x/=float(summary.ships);
                summary.centre.z/=float(summary.ships);
            }
            if (summary.focus.x<0 || summary.focus.z<0)
                SeaSquads::AssignedGoalForBody(summary.body,summary.focus);
            summary.enemy=LocalEnemyMetal(summary.body,summary.centre);
            summary.urgent=UrgentHostile(summary.body) ? 1 : 0;
            AiSendMessage("sea-packet|1|"+summary.body+"|"+summary.phase+"|"+summary.ships
                +"|"+int(summary.power)+"|"+int(summary.metal)+"|"+int(summary.enemy)
                +"|"+summary.urgent+"|"+int(summary.centre.x)+"|"+int(summary.centre.z)
                +"|"+int(summary.focus.x)+"|"+int(summary.focus.z));
        }
    }
    void CarrierControl() {
        if (!Global::RoleSettings::Sea::RespectCarrierControl) return;
        // Host ownership is assigned after the engine's creation callback.
        // Adopt on the next SEA census as well as at normal task assignment.
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            if (u is null || u.task is null || u.task.IsExternalControlled()
                || u.task.GetType()==int(Task::Type::PLAYER) || !u.circuitDef.IsMobile()
                || u.circuitDef.GetBuildSpeed()>0 || u.GetRulesParam("carrier_host_unit_id",-1)<0) continue;
            IUnitTask@ task=aiMilitaryMgr.EnqueueExternalControl("carrier_host_unit_id");
            if (task !is null && aiMilitaryMgr.TransferUnit(u,task))
                GenericHelpers::LogUtil("[SEA][Carrier] game owns "+u.circuitDef.GetName()+"("+u.id+")",1);
            else if (task !is null) {
                task.Abort();
                Invariants::Violation("INV-132",""+u.id,"SEA could not yield a carrier-owned military unit");
            }
        }
    }
    void Leave() {
        SeaRR04Combat::Leave();
        array<string>@ packetKeys=fleetPackets.getKeys();
        for (uint i=0;packetKeys !is null && i<packetKeys.length();++i) {
            FleetPacket@ packet;
            if (fleetPackets.get(packetKeys[i],@packet) && packet !is null
                && packet.gather !is null && !packet.gather.IsDead()) packet.gather.Abort();
        }
        fleetPackets.deleteAll(); packetMaintenanceAfter.deleteAll(); packetTick=-100000;
        alliedPackets.deleteAll(); packetPublished.deleteAll();
        airSupport.deleteAll();
        fleetCommitment.deleteAll();
        lightAssaultUnits.deleteAll();
        victoryQuietSince.deleteAll(); victoryCombatSeen.deleteAll();
        nativeAttackMinimums.deleteAll();
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (unit !is null) unit.SetRetreatWaypoint(AIFloat3(0,0,0),-1,-1);
        }
        SeaOperations::Leave();
        SeaNativeWaves::Reset();
        SeaComposition::Prune();
        SeaPatrol::Leave();
        SeaControl::Reset();
        SeaProtection::Leave();
        enemyContacts.deleteAll();
        WidgetLink::SetState("seastats","");
        statsPublished="";
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            if (u is null || u.task is null) continue;
            if (!u.task.IsExternalControlled()) continue;
            // Attachment belongs to the game, not to the SEA role. A role
            // transition must not briefly fight the gadget for its live queue.
            // The native external task resumes AI control after owner release.
            if (u.GetRulesParam("carrier_host_unit_id",-1)>=0) continue;
            IUnitTask@ old=u.task;
            IUnitTask@ task=aiMilitaryMgr.DefaultMakeTask(u);
            if (task !is null && !aiMilitaryMgr.TransferUnit(u,task)) task.Abort();
            if (old.IsExternalControlled()) old.Abort();
        }
        frame=-100000; reconcileFrame=-100000;
        nativeStatsFrame=-100000;
        subSeen=-100000; airSeen=-100000; surface=0; underwater=0; air=0; shore=0;
    }
    void Add(const string &in name,float s,float w,float a,bool siege=false) { roster.insertLast(Hull(name,s,w,a,siege)); }
    void Init() {
        if (roster.length()>0) return;
        const float hybrid=Global::RoleSettings::Sea::HybridSubCoverWeight;
        Add("armdecade",1,0,0); Add("armpt",.25f,0,.5f); Add("armpship",1,0,0); Add("armroy",1,hybrid,0); Add("armsub",0,1,0);
        Add("coresupp",1,0,0); Add("corpt",.25f,0,.7f); Add("corpship",1,0,0); Add("corroy",1,hybrid,0); Add("corsub",0,1,0);
        Add("legnavyscout",1,0,0); Add("legnavyaaship",0,0,1); Add("legnavyfrigate",0,1,0); Add("legnavydestro",1,0,0); Add("legnavysub",0,1,0); Add("legnavyartyship",1,0,0,true);
        Add("armcrus",1,1,0); Add("armsubk",0,1,0); Add("armserp",0,1.25f,0); Add("armaas",0,0,1); Add("armbats",1,0,0); Add("armmship",1,0,.2f,true); Add("armepoch",1,0,.15f,true); Add("armlship",1,0,.25f);
        Add("corcrus",1,1,0); Add("corshark",0,1,0); Add("corssub",0,1.25f,0); Add("corarch",0,0,1); Add("corbats",1,0,0); Add("cormship",1,0,.2f,true); Add("corblackhy",1,0,.15f,true); Add("corfship",1,0,.25f);
        Add("leganavycruiser",1,1,0); Add("leganavybattlesub",0,1,0); Add("leganavyheavysub",0,1.25f,0); Add("leganavyaaship",0,0,1); Add("leganavybattleship",1,0,0); Add("leganavymissileship",1,0,.2f,true); Add("leganavyartyship",1,0,0,true); Add("leganavyflagship",1,0,0,true); Add("leganavyantiswarm",1,0,.25f);
    }
    void PublishStats() {
        if (ai.frame-statsFrame<5*SECOND) return;
        statsFrame=ai.frame;
        const string text="1|"+ai.frame+"|"+int(aiMilitaryMgr.armyCost)+"|"+int(fleet)
            +"|"+int(enemySeenMetal)+"|"+ownSubmarines+"|"+enemySeenSubmarines
            +"|"+(Global::RoleSettings::Sea::NativeSurfaceMetalWaves
                ? SeaNativeWaves::Diagnostics() : SeaSquads::Diagnostics());
        if (text==statsPublished) return;
        statsPublished=text;
        WidgetLink::SetState("seastats",WidgetLink::Line("seastats",text));
    }
    void Tick() {
        if (!Active() || ai.frame-frame<SECOND) return;
        frame=ai.frame; Init();
        if (Global::RoleSettings::Sea::NativeSurfaceCombat
            && ai.frame-reconcileFrame>=5*SECOND) {
            reconcileFrame=ai.frame;
            const int adopted=ai.ReconcileTeamUnits();
            if (adopted>0)
                GenericHelpers::LogUtil("[SEA][Fleet] adopted missing live units="+adopted,1);
        }
        SeaComposition::Prune();
        // Independent of builder/layout census; IDs are owned by this policy
        // and reacquired inside each consumer, including transfer/role exit.
        array<Id>@ ids=ai.GetOwnedUnitIds(); owned.resize(0);
        for (uint i=0;i<ids.length();++i) owned.insertLast(ids[i]);
        CarrierControl(); fleet=0;
        for (uint i=0;i<roster.length();++i) if (roster[i].def !is null) fleet+=roster[i].def.costM*float(roster[i].def.count);
        ownSubmarines=0;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            EnforceNativeSurfaceOwnership(u);
            if (u !is null && u.GetBuildProgress()>=1
                && Global::RoleSettings::Sea::CombatSubmarineDefinitions.find(u.circuitDef.GetName())>=0)
                ++ownSubmarines;
        }
        AdvanceNativeSurfacePackets();
        ConsolidateNativeSurfaceFleet();
        AIFloat3 origin=Global::Map::StartPos;
        for (uint i=0;i<SeaLayout::berths.length();++i) if (SeaLayout::berths[i].slot>=0 && !SeaLayout::berths[i].retired) { origin=SeaLayout::berths[i].centre; break; }
        aiBattle.SampleNavalThreat(origin,Global::RoleSettings::Sea::ThreatResponseRadius);
        float nextSub=aiBattle.GetNavalThreatCost(1);
        const float nextAir=aiBattle.GetNavalThreatCost(2);
        const int contacts=aiBattle.GetSeaForceCount(), basin=aiBattle.WaterBody(origin,false);
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&(1|8|128))==0) {
                const int defId=aiBattle.GetSeaForceDefId(i);
                const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
                const bool armed=d !is null && SeaMath::NavalEnemyCombatHull(
                    SeaOperations::FleetAA(d),d.HasSurfToLand(),d.HasSurfToWater(),
                    d.HasSubToLand(),d.HasSubToWater());
                if (armed || (flags&(2|512))!=0) {
                    const string id=""+aiBattle.GetSeaForceId(i);
                    EnemyContact@ contact;
                    if (!enemyContacts.get(id,@contact) || contact is null) {
                        @contact=EnemyContact();
                        enemyContacts.set(id,@contact);
                    }
                    contact.metal=armed ? aiBattle.GetSeaForceCost(i)
                        : (flags&2)!=0 ? Global::RoleSettings::Sea::UnknownSubContactMetal : 0.0f;
                    contact.seen=ai.frame;
                    if (SeaDebug::Active()) contact.owner=aiBattle.GetSeaForceTeam(i);
                    contact.submarine=(flags&2)!=0;
                    contact.antiSub=d !is null && (d.HasSurfToWater() || d.HasSubToWater());
                    contact.antiSubRange=d is null ? 0
                        : AiMax(d.GetMaxRange(1),d.GetMaxRange(2));
                    contact.body=aiBattle.GetSeaForceBody(i);
                    const AIFloat3 p=aiBattle.GetSeaForcePos(i);
                    contact.position=p;
                    contact.urgent=false;
                    array<Team::Roster::Entry@>@ allies=Team::Roster::WithRole(AiRole::SEA);
                    for (uint ally=0;ally<allies.length();++ally) {
                        Team::Roster::Entry@ entry=allies[ally];
                        if (entry !is null && aiEconomyMgr.IsTeamAlive(entry.teamId)
                            && MapHelpers::SqDist(p,entry.startPos)
                                <=Global::RoleSettings::Sea::AlliedHarborDefenseRadius
                                    *Global::RoleSettings::Sea::AlliedHarborDefenseRadius) {
                            contact.urgent=true; break;
                        }
                    }
                    if (MapHelpers::SqDist(p,Global::Map::StartPos)
                        <=1600.0f*1600.0f) contact.urgent=true;
                }
            }
            if ((flags&16)==0 || (basin>=0 && aiBattle.GetSeaForceBody(i)!=basin)) continue;
            const float radius=Global::RoleSettings::Sea::ThreatResponseRadius;
            if (MapHelpers::SqDist(origin,aiBattle.GetSeaForcePos(i))<=radius*radius)
                nextSub+=Global::RoleSettings::Sea::UnknownSubContactMetal;
        }
        // One second, O(R) over remembered naval IDs. Expired records are
        // removed, so dead/vanished contacts can affect admission for at most
        // SquadEnemyMemorySeconds instead of forever or only for one frame.
        enemySeenMetal=0; enemySeenSubmarines=0;
        dictionary bodyMetal,bodyUrgent;
        SeaNativeWaves::ClearEnemy();
        SeaNativeWaves::UpdateContactScopes();
        array<string>@ contactIds=enemyContacts.getKeys();
        const int enemyMemory=Global::RoleSettings::Sea::SquadEnemyMemorySeconds*SECOND;
        for (uint i=0;contactIds !is null && i<contactIds.length();++i) {
            EnemyContact@ contact;
            if (!enemyContacts.get(contactIds[i],@contact) || contact is null) continue;
            if (ai.frame-contact.seen>enemyMemory) { enemyContacts.delete(contactIds[i]); continue; }
            enemySeenMetal+=contact.metal;
            if (contact.submarine) ++enemySeenSubmarines;
            float metal=0,urgent=0;
            const string bodyKey=""+contact.body;
            // A failed get may overwrite its &out argument; absence means zero.
            if (!bodyMetal.get(bodyKey,metal)) metal=0;
            if (!bodyUrgent.get(bodyKey,urgent)) urgent=0;
            const bool freshUrgent=contact.urgent && ai.frame-contact.seen<=2*SECOND;
            const bool included=SeaNativeWaves::OwnsContact(contact.body,contact.position,freshUrgent);
            if (SeaDebug::Active()) contact.nativeIncluded=included;
            if (included)
                bodyMetal.set(bodyKey,metal+contact.metal);
            if (freshUrgent) {
                bodyUrgent.set(bodyKey,urgent+contact.metal);
                if (!bodyMetal.exists(bodyKey)) bodyMetal.set(bodyKey,0.0f);
            }
        }
        array<string>@ enemyBodies=bodyMetal.getKeys();
        for (uint body=0;body<enemyBodies.length();++body) {
            float metal=0,urgent=0;
            if (!bodyMetal.get(enemyBodies[body],metal)) metal=0;
            if (!bodyUrgent.get(enemyBodies[body],urgent)) urgent=0;
            SeaNativeWaves::SetEnemy(int(parseInt(enemyBodies[body])),metal,urgent);
        }
        AuthorizeNativeSurfaceAttacks();
        if ((nextSub>0 && underwater==0) || (nextAir>0 && air==0))
            GenericHelpers::LogUtil("[SEA][Threat] submarine="+nextSub+" aircraft="+nextAir,1);
        if (nextSub>0) subSeen=ai.frame;
        if (nextAir>0) airSeen=ai.frame;
        const int memory=Global::RoleSettings::Sea::FleetThreatMemorySeconds*SECOND;
        surface=aiBattle.GetNavalThreatCost(0);
        // Sonar coverage can blink while a hull moves or a scout dies. Forget
        // its cost after a bounded policy interval, not at the next factory
        // ask. This retains no hidden positions and never issues a blind shot.
        // D-347: submarines hide between sonar pings. The 2026-10-19 Glacial
        // log showed the sub threat dropping to 0 thirty seconds after each
        // contact, so counters were never queued. Remember their cost longer
        // (cost only; no hidden position is kept).
        underwater=SeaMath::RememberThreat(underwater,nextSub,ai.frame-subSeen,
            AiMax(memory,Global::RoleSettings::Sea::SubThreatMemorySeconds*SECOND));
        air=SeaMath::RememberThreat(air,nextAir,ai.frame-airSeen,memory);
        shore=aiBattle.GetNavalThreatCost(3);
        SeaPatrol::Tick();
        SeaControl::Tick();
        SeaProtection::Tick();
        // Avoid the legacy map-wide army/per-player comparison. The native
        // reachable-group gate and damage-triggered response remain active.
        aiMilitaryMgr.quota.attack=Global::RoleSettings::Sea::MilitaryAttackThreshold;
        aiMilitaryMgr.quota.attackWait=Global::RoleSettings::Sea::RR04Combat
            ? Global::RoleSettings::Sea::MilitaryAttackWaitSeconds : Global::RoleSettings::Sea::FleetAssemblySeconds;
        SeaNativeWaves::Tick();
        SeaOperations::Tick();
        PublishPacketState();
        PublishNativeSurfaceStats();
        PublishStats();
    }
    float Coverage(Hull@ h,int kind) {
        const CCircuitDef@ d=h.def;
        if (d is null) return 0;
        if (kind==2) return d.HasSurfToAir() ? h.air : 0;
        if (kind==1) return d.HasSurfToWater() || d.HasSubToWater() ? h.underwater : 0;
        return d.HasSurfToLand() ? h.surface : 0;
    }
    int ResurrectionShipCount(int body) {
        int combatShips=0;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (unit is null || SeaOperations::PatrolScout(unit.circuitDef)
                || unit.circuitDef.GetBuildSpeed()>0 || unit.circuitDef.IsAbleToFly()
                || !unit.circuitDef.IsMobile()
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=body) continue;
            if (SeaOperations::NativeSurfaceUnit(unit) || SeaRR04Combat::IsAA(unit.circuitDef)
                || SeaSubmarines::Handles(unit.circuitDef)) ++combatShips;
        }
        return combatShips;
    }
    CCircuitDef@ ResurrectionSubPriority(CCircuitUnit@ yard) {
        if (yard is null || !UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName())) return null;
        const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
        const string rezName=side=="armada" ? "armrecl"
            : side=="cortex" ? "correcl" : "legnavyrezsub";
        CCircuitDef@ rez=ai.GetCircuitDef(rezName);
        if (rez is null || !rez.IsAvailable(ai.frame) || !yard.circuitDef.CanBuild(rez)) return null;
        const int body=aiBattle.WaterBody(yard.GetPos(ai.frame),false);
        const int combatShips=ResurrectionShipCount(body);
        const int wanted=SeaMath::RecoveryShipCount(combatShips,
            Global::RoleSettings::Sea::RezSubShipsPerUnit,
            Global::RoleSettings::Sea::RezSubFleetShipCap,
            Global::RoleSettings::Sea::RezSubMaximum);
        const int have=rez.count+aiFactoryMgr.GetPendingRecruitCount(rez);
        if (wanted<=have) return null;
        GenericHelpers::LogUtil("[SEA][RezSub] body="+body
            +" ships="+combatShips+" wanted="+wanted+" have="+have,1);
        return rez;
    }
    CCircuitDef@ T1Priority(CCircuitUnit@ yard) {
        if (!Active()) return null;
        Tick();
        if (UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName())) {
            const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
            CCircuitDef@ scout=ai.GetCircuitDef(side=="armada" ? "armpt" : side=="cortex" ? "corpt" : "legnavyscout");
            const int scouts=scout is null ? 0 : scout.count+aiFactoryMgr.GetPendingRecruitCount(scout);
            const bool openingPending=Global::RoleSettings::Sea::ScoutOpeningChance>0.0f
                && scouts<Global::RoleSettings::Sea::ScoutOpeningCount;
            const int desired=openingPending
                ? Global::RoleSettings::Sea::ScoutOpeningCount
                : Global::RoleSettings::Sea::ScoutSteadyTarget;
            // One live scout is always replaced; further losses wait out the
            // cooldown instead of re-queuing every death at once (D-300).
            if (scout !is null && scouts<desired && !SmallBoatFull(scout)
                && scout.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(scout)) return NoteSmallBoat(scout);
            CCircuitDef@ rez=ResurrectionSubPriority(yard);
            if (rez !is null) return rez;
            if (Global::RoleSettings::Sea::RR04Combat) {
                if (!SeaFactories::T2Finished(side)) return null;
                const string name=side=="armada" ? "armroy" : side=="cortex" ? "corroy"
                    : side=="legion" ? "legnavyfrigate" : "";
                if (name.length()==0) return null;
                CCircuitDef@ antiSub=ai.GetCircuitDef(name);
                if (antiSub !is null && antiSub.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(antiSub)
                    && antiSub.count+aiFactoryMgr.GetPendingRecruitCount(antiSub)
                        <Global::RoleSettings::Sea::RR04T1AntiSubShips) return antiSub;
                return null;
            }
            // The T2 yard supplies advanced surface/AA hulls. Keep the T1 yard
            // useful as a submarine screen/raiding stream. This is after the
            // caller's workforce, recovery and urgent air/sub counter checks.
            CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
            const int completedFusions=fusion is null ? 0
                : AiMax(0,fusion.count-aiBuilderMgr.GetUnfinishedCount(fusion));
            if (SeaMath::T1SubmarineStreamReady(Global::RoleSettings::Sea::T1SubmarinesAfterT2,
                SeaFactories::T2Finished(side),completedFusions,
                Global::RoleSettings::Sea::T1SubmarinesAfterT2Fusions)
                && SeaControl::NeedSubs(aiBattle.WaterBody(yard.GetPos(ai.frame),false))) {
                CCircuitDef@ sub=ai.GetCircuitDef(side=="armada" ? "armsub" : side=="cortex" ? "corsub" : "legnavysub");
                if (sub !is null && sub.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(sub)) {
                    GenericHelpers::LogUtil("[SEA][SubStream] recruit="+sub.GetName(),1);
                    return sub;
                }
            }
        }
        return null;
    }
    CCircuitDef@ Select(CCircuitUnit@ yard,bool urgentOnly=false) {
        if (!Active()) return null;
        Tick();
        if (!urgentOnly) { CCircuitDef@ priority=T1Priority(yard); if (priority !is null) return priority; }
        array<float> have(3,0.0f);
        dictionary localCounts;
        const int body=aiBattle.WaterBody(yard.GetPos(ai.frame),false);
        // One owned pass, then O(R) roster arithmetic. A fleet in another sea
        // cannot repay this yard's underwater deficit. Native pending recruits
        // count UNFRAMED tasks only. Include owned frames here exactly once;
        // otherwise a second yard over-orders while the first hull is building.
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            if (u is null || aiBattle.WaterBody(u.GetPos(ai.frame),false)!=body) continue;
            const string key=""+u.circuitDef.id;
            // dictionary.get uses an out parameter: on a missing key its
            // temporary need not retain our initializer. Always reset on
            // failure or phantom coverage can suppress emergency production.
            const int count=DictIntOr(localCounts,key);
            localCounts.set(key,count+1);
        }
        const bool advanced=UnitHelpers::IsT2Shipyard(yard.circuitDef.GetName());
        if (urgentOnly && advanced && Global::RoleSettings::Sea::AssaultSubResponse) {
            int enemySubmarines=0;
            const int contacts=aiBattle.GetSeaForceCount();
            for (int i=0;i<contacts;++i) {
                const int flags=aiBattle.GetSeaForceFlags(i);
                if ((flags&(1|8|128))==0 && (flags&2)!=0
                    && aiBattle.GetSeaForceBody(i)==body) ++enemySubmarines;
            }
            const int target=SeaMath::AssaultSubResponseTarget(true,enemySubmarines,
                Global::RoleSettings::Sea::AssaultSubResponseMinimum,
                Global::RoleSettings::Sea::AssaultSubResponseRatio);
            const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
            CCircuitDef@ hunter=ai.GetCircuitDef(AssaultSubName(side));
            const int ownHunter=hunter is null ? 0 : DictIntOr(localCounts,""+hunter.id)
                +aiFactoryMgr.GetPendingRecruitCount(hunter);
            if (target>0 && ownHunter<target && hunter !is null
                && hunter.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(hunter)) {
                GenericHelpers::LogUtil("[SEA][SubResponse] enemy="+enemySubmarines
                    +" target="+target+" have="+ownHunter+" recruit="+hunter.GetName(),1);
                return hunter;
            }
        }
        for (uint i=0;i<roster.length();++i) {
            Hull@ h=roster[i]; if (h.def is null) continue;
            const int count=DictIntOr(localCounts,""+h.def.id);
            const float value=h.def.costM*float(count+aiFactoryMgr.GetPendingRecruitCount(h.def));
            for (int k=0;k<3;++k) have[k]+=value*Coverage(h,k);
        }
        const float needAir=SeaMath::Deficit(air*Global::RoleSettings::Sea::AirCounterRatio,have[2],0);
        const float needSub=SeaMath::Deficit(underwater*Global::RoleSettings::Sea::SubCounterRatio,have[1],0);
        int kind=-1; float deficit=0;
        if (needAir>0) { kind=2; deficit=needAir; }
        if (needSub>deficit) { kind=1; deficit=needSub; }
        if (kind<0 && urgentOnly) return null;
        if (kind<0 && Global::RoleSettings::Sea::BalancedFleetComposition) {
            CCircuitDef@ baseline=SeaComposition::Select(yard,localCounts);
            if (baseline !is null && SeaFactories::RR04HeavyAllowed(yard,baseline)) return baseline;
        }
        if (kind<0) {
            if (have[2]<fleet*Global::RoleSettings::Sea::FleetAirCoverShare) { kind=2; deficit=fleet*Global::RoleSettings::Sea::FleetAirCoverShare-have[2]; }
            else if ((SeaFactories::T2Finished(UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName()))
                || underwater>0) && have[1]<fleet*Global::RoleSettings::Sea::FleetSubCoverShare) {
                kind=1; deficit=fleet*Global::RoleSettings::Sea::FleetSubCoverShare-have[1];
            }
            else { kind=0; deficit=AiMax(1000.0f,surface); }
        }
        CCircuitDef@ best=null; float score=0;
        const float power=SeaLayout::Enabled() ? SeaEconomy::LocalPower(yard) : yard.circuitDef.GetBuildSpeed();
        for (uint i=0;i<roster.length();++i) {
            Hull@ h=roster[i]; CCircuitDef@ d=h.def;
            if (d is null || !d.IsAvailable(ai.frame) || !yard.circuitDef.CanBuild(d)) continue;
            if (!SeaFactories::RR04HeavyAllowed(yard,d)) continue;
            if (kind==2 ? SmallBoatAirFull(d) : SmallBoatFull(d)) continue; // D-300/D-301 small-boat budgets
            if (h.siege && (urgentOnly || kind!=0 || fleet<Global::RoleSettings::Sea::SiegeFleetMetal || shore<=0)) continue;
            // Preserve a screen; expensive siege never fills the entire queue.
            if (h.siege && float(d.count+aiFactoryMgr.GetPendingRecruitCount(d))*d.costM>fleet*.25f) continue;
            const float weight=Coverage(h,kind);
            float rank=SeaMath::CounterScore(deficit,d.costM*weight,d.GetBuildTime()/AiMax(1.0f,power),weight>0);
            if (kind==0) {
                // Longer range is useful in fleet combat; cheap fast raiders
                // still appear at the opening, before a battle line exists.
                const float range=d.GetMaxRange(1); // CCircuitDef::RangeType::LAND
                rank*=1.0f+range/400.0f;
                if (range<400 && fleet>600) rank*=.3f;
                if (h.siege) rank*=1.5f;
            }
            if (rank>score) { @best=d; score=rank; }
        }
        // D-301: a capped or unbuildable counter layer (e.g. the Skater as the
        // only T1 AA) must not hand the yard to native production.
        if (best is null && !urgentOnly && Global::RoleSettings::Sea::BalancedFleetComposition) {
            CCircuitDef@ baseline=SeaComposition::Select(yard,localCounts);
            if (baseline !is null) return baseline;
        }
        if (best !is null) GenericHelpers::LogUtil("[SEA]["+(urgentOnly ? "Response" : "Production")+"] layer="+kind+" deficit="+deficit+" observedSub="+underwater+" subCover="+have[1]+" recruit="+best.GetName(),1);
        if (best !is null && ((kind==2 && !best.HasSurfToAir())
            || (kind==1 && !best.HasSurfToWater() && !best.HasSubToWater())
            || (kind==0 && !best.HasSurfToLand()))) {
            Invariants::Violation("INV-131",best.GetName(),"SEA counter lacks target-layer weapon");
            return null;
        }
        return NoteSmallBoat(best,kind==2);
    }
}
