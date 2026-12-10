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
    bool Active() { return Global::AISettings::Role==AiRole::SEA && Global::RoleSettings::Sea::AdaptiveFleet; }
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
    void MilitaryAdded(CCircuitUnit@ u, Unit::UseAs usage) {
        TrackAAUnit(u);
    }
    void MilitaryRemoved(CCircuitUnit@ u, Unit::UseAs usage) {
        if (u !is null) lightAssaultUnits.delete(""+u.id);
        SeaNativeWaves::Removed(u);
        SeaRR04Combat::Removed(u);
    }
    class FleetPacket {
        int body=-1, started=0, phase=0, claimShips=-1, defendState=-1, defendContactFrame=-1;
        bool lightAssault=false, defendContact=false, focusValid=false;
        AIFloat3 point(-1,0,-1), focus(-1,0,-1);
        IUnitTask@ gather;
        IUnitTask@ target;
        array<int> ids;
    }
    dictionary lightAssaultUnits;
    bool LightAssaultUnit(int id) { return lightAssaultUnits.exists(""+id); }
    bool T2AAUnit(const CCircuitDef@ d) {
        return d !is null
            && d.GetName()==UnitHelpers::GetNavalAAShipNameForSide(Global::AISettings::Side);
    }
    void TrackAAUnit(CCircuitUnit@ unit) {
        if (unit is null || !T2AAUnit(unit.circuitDef)) return;
        const string seen="sea.aa.seen."+unit.id;
        if (aiTerrainMgr.GetLayoutInt(seen,0)!=0) return;
        aiTerrainMgr.SetLayoutInt(seen,1);
        const int commissioned=aiTerrainMgr.GetLayoutInt("sea.aa.commissioned",0);
        if (commissioned<Global::RoleSettings::Sea::RR04MinimumAA)
            aiTerrainMgr.SetLayoutInt("sea.aa.opening."+unit.id,1);
        aiTerrainMgr.SetLayoutInt("sea.aa.commissioned",commissioned+1);
        GenericHelpers::LogUtil("[SEA][AA] commissioned="+(commissioned+1)
            +" opening="+(commissioned<Global::RoleSettings::Sea::RR04MinimumAA ? 1 : 0)
            +" unit="+unit.id,1);
    }
    int AACommissioned() {
        const int saved=aiTerrainMgr.GetLayoutInt("sea.aa.commissioned",0);
        CCircuitDef@ aa=ai.GetCircuitDef(
            UnitHelpers::GetNavalAAShipNameForSide(Global::AISettings::Side));
        return aa is null ? saved : AiMax(saved,aa.count);
    }
    bool OpeningAAUnit(CCircuitUnit@ unit) {
        return unit !is null && T2AAUnit(unit.circuitDef)
            && aiTerrainMgr.GetLayoutInt("sea.aa.opening."+unit.id,0)!=0;
    }
    bool MainFleetUnit(CCircuitUnit@ u) {
        return u !is null && !LightAssaultUnit(u.id) && !OpeningAAUnit(u)
            && (SeaOperations::NativeSurfaceUnit(u) || SeaRR04Combat::IsAA(u.circuitDef));
    }
    bool PacketHull(CCircuitUnit@ u) {
        if (u !is null && SeaFactories::LightAssaultHull(u.circuitDef)) return !LightAssaultUnit(u.id);
        return MainFleetUnit(u)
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
    bool PacketAttackFocus(int body,const AIFloat3 &in origin,AIFloat3 &out focus) {
        focus=AIFloat3(-1,0,-1);
        if (SeaSquads::AssignedGoalForBody(body,focus)) return true;
        float best=1e30f;
        const int contacts=aiBattle.GetSeaForceCount();
        for (int i=0;i<contacts;++i) {
            if ((aiBattle.GetSeaForceFlags(i)&1)!=0
                || aiBattle.GetSeaForceBody(i)!=body) continue;
            const AIFloat3 point=aiBattle.GetSeaForcePos(i);
            const float distance=MapHelpers::SqDist(origin,point);
            if (distance<best) { best=distance; focus=point; }
        }
        if (focus.x>=0) return true;
        array<AIFloat3>@ starts=Lanes::EnemyStarts();
        for (int pass=0;pass<2 && focus.x<0;++pass) {
            for (uint i=0;i<starts.length();++i) {
                AIFloat3 water,land;
                if (SeaLanes::Final(body,starts[i],water,land)!=pass) continue;
                const float distance=MapHelpers::SqDist(origin,water);
                if (distance<best) { best=distance; focus=water; }
            }
        }
        return focus.x>=0;
    }
    int PacketMinimum(FleetPacket@ packet) {
        if (packet !is null && packet.lightAssault)
            return AiMax(1,Global::RoleSettings::Sea::ScoutOpeningCount);
        const int normal=AiMax(1,Global::RoleSettings::Sea::SquadMinShips);
        if (packet is null || packet.phase==3 || !PacketHasTierTwo(packet)) return normal;
        return AiMax(1,AiMin(normal,Global::RoleSettings::Sea::T2PacketRequiredCruisers
            +Global::RoleSettings::Sea::T2PacketRequiredBattleships));
    }
    bool PacketCapitalCoreReady(FleetPacket@ packet) {
        if (packet is null || packet.phase==3) return true;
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
    AIFloat3 PacketRallyPoint(FleetPacket@ packet,CCircuitUnit@ unit,int body) {
        const AIFloat3 fallback=unit is null ? Global::Map::StartPos : unit.GetPos(ai.frame);
        if (packet is null || packet.lightAssault || unit is null) return fallback;
        const AIFloat3 home=SeaRR04Combat::RecoveryHome(unit);
        const AIFloat3 goal=packet.focus;
        if (home.x<0 || goal.x<0) return fallback;
        array<AIFloat3>@ route=aiBattle.GetTerrainRoute(home,goal,5,10,1,3,1000000);
        if (route is null || route.length()<2) return fallback;
        CoverageLanes::NavalOffshoreRoute(route,body);
        const float fraction=AiMax(.05f,AiMin(.80f,
            Global::RoleSettings::Sea::FleetRallyLaneFraction));
        const AIFloat3 point=SeaSquads::RoutePoint(route,fraction);
        if (point.x<0 || point.x>=AiTerrainWidth() || point.z<0 || point.z>=AiTerrainHeight()
            || aiBattle.WaterBody(point,false)!=body || aiBattle.Height(point)>=-8.0f)
            return fallback;
        GenericHelpers::LogUtil("[SEA][Packet] forward-rally body="+body
            +" fraction="+int(fraction*100)
            +" home="+int(home.x)+","+int(home.z)
            +" rally="+int(point.x)+","+int(point.z)
            +" goal="+int(goal.x)+","+int(goal.z),1);
        return point;
    }
    IUnitTask@ PacketGather(FleetPacket@ packet,CCircuitUnit@ unit,const AIFloat3 &in point) {
        if (packet is null || unit is null) return null;
        IUnitTask@ gather=aiMilitaryMgr.EnqueueGather(
            TaskF::Defend(Task::FightType::ATTACK,1.0e9f),point,
            ai.frame+15*60*SECOND);
        if (gather is null) return null;
        AIFloat3 laneGoal=packet.focus;
        bool hasGoal=laneGoal.x>=0;
        if (!hasGoal && packet.lightAssault) {
            // No dedicated SEA seat: project the opposing start onto this
            // basin once at muster, instead of using ATTACK's base fallback.
            const AIFloat3 enemy=Lanes::NearestEnemyStart(point);
            AIFloat3 land;
            hasGoal=SeaLanes::Final(packet.body,enemy,laneGoal,land)>=0;
            if (!hasGoal) {
                for (int step=1;step<16 && !hasGoal;++step) {
                    laneGoal=enemy+(point-enemy)*(float(step)/16.0f);
                    hasGoal=aiBattle.Height(laneGoal)<-8.0f
                        && aiBattle.WaterBody(laneGoal,false)==packet.body;
                }
            }
        }
        if (hasGoal && !aiMilitaryMgr.SetGatherFocus(
                gather,laneGoal,Global::RoleSettings::Sea::TaskForceRadius)) {
            gather.Abort();
            return null;
        }
        const bool recovery=SeaRR04Combat::ConfigureCasualtyRecovery(unit,gather,
            !packet.lightAssault || !Global::RoleSettings::Sea::LightAssaultNoRetreat) !is null;
        if (packet.lightAssault && Global::RoleSettings::Sea::LightAssaultNoRetreat
            && !aiMilitaryMgr.SetSquadCombatRetreat(gather,false)) {
            gather.Abort(); return null;
        }
        const bool naval=aiMilitaryMgr.SetNavalCombat(gather,point,
            Global::RoleSettings::Sea::TaskForceRadius,
            Global::RoleSettings::Sea::AlliedHarborDefenseRadius,true);
        if (!recovery || !naval) {
            gather.Abort();
            GenericHelpers::LogUtil("[SEA][Packet] gather configuration failed unit="+unit.id
                +" recovery="+(recovery?1:0)+" naval="+(naval?1:0),1);
            return null;
        }
        return gather;
    }
    IUnitTask@ PacketMilitaryTask(CCircuitUnit@ u) {
        if (u is null || !Global::RoleSettings::Sea::RR04Combat || !PacketHull(u)) return null;
        const int body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
        if (body<0) return null;
        FleetPacket@ packet;
        const string key=""+body;
        if (!fleetPackets.get(key,@packet) || packet is null) {
            @packet=FleetPacket(); packet.body=body; packet.started=ai.frame;
            packet.lightAssault=SeaFactories::LightAssaultHull(u.circuitDef);
            packet.focusValid=PacketAttackFocus(body,u.GetPos(ai.frame),packet.focus);
            if (!packet.focusValid) {
                GenericHelpers::LogUtil("[SEA][Packet] no connected enemy-water focus body="
                    +body+" unit="+u.id,1);
                packet.focus=u.GetPos(ai.frame);
            } else {
                GenericHelpers::LogUtil("[SEA][Packet] strategic focus body="+body
                    +" unit="+u.id+" goal="+int(packet.focus.x)+","+int(packet.focus.z),1);
            }
            packet.point=PacketRallyPoint(packet,u,body);
            @packet.gather=PacketGather(packet,u,packet.point);
            if (packet.gather is null) return null;
            fleetPackets.set(key,@packet);
            GenericHelpers::LogUtil("[SEA][Packet] opened body="+body+" unit="+u.id
                +" rally="+int(packet.point.x)+","+int(packet.point.z),1);
        } else if (packet.gather is null || packet.gather.IsDead()) {
            fleetPackets.delete(key); return PacketMilitaryTask(u);
        }
        // A maintenance gather is a frozen snapshot of the fleet that fell
        // apart. New production must not grow its membership forever and move
        // the connected-release condition beyond reach.
        if (packet.phase==3 && packet.ids.find(u.id)<0) return null;
        if (packet.ids.find(u.id)<0) packet.ids.insertLast(u.id);
        return packet.gather;
    }
    IUnitTask@ MilitaryTask(CCircuitUnit@ u) {
        if (u is null) return null;
        TrackAAUnit(u);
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
        if (!MainFleetUnit(u) || u.task is null) return;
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
        for (uint i=0;i<total;++i) {
            bool joined=false;
            for (uint j=0;j<positions.length() && !joined;++j)
                if (i!=j && MapHelpers::SqDist(positions[i],positions[j])<=radius*radius)
                    joined=true;
            if (!joined) return false;
        }
        return true;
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
    bool LocalBattleMetal(const PacketGroup@ group,int body,float &out own,float &out enemy) {
        own=0; enemy=0;
        if (group is null || group.ids.length()==0 || body<0) return false;
        const int contacts=aiBattle.GetSeaForceCount();
        int anchor=-1; float nearest=1.0e30f;
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&(1|8|128))!=0 || aiBattle.GetSeaForceBody(i)!=body) continue;
            const int defId=aiBattle.GetSeaForceDefId(i);
            const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
            const bool armed=d !is null && d.GetBuildSpeed()<=0 && !d.IsAbleToFly()
                && (d.HasSurfToLand() || d.HasSubToLand()
                    || d.HasSurfToWater() || d.HasSubToWater());
            if (!armed && (flags&16)==0) continue;
            for (uint member=0;member<group.ids.length();++member) {
                CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[member]);
                if (unit is null) continue;
                const float distance=MapHelpers::SqDist(
                    unit.GetPos(ai.frame),aiBattle.GetSeaForcePos(i));
                if (distance<nearest) { nearest=distance; anchor=i; }
            }
        }
        const float radius=Global::RoleSettings::Sea::FleetScreenRadius;
        if (anchor<0 || nearest>radius*radius) return false;
        const AIFloat3 centre=aiBattle.GetSeaForcePos(anchor);
        for (uint member=0;member<group.ids.length();++member) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[member]);
            if (unit !is null && MapHelpers::SqDist(unit.GetPos(ai.frame),centre)<=radius*radius)
                own+=unit.circuitDef.costM*unit.GetHealthPercent();
        }
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&(1|8|128))!=0 || aiBattle.GetSeaForceBody(i)!=body
                || MapHelpers::SqDist(centre,aiBattle.GetSeaForcePos(i))>radius*radius) continue;
            const int defId=aiBattle.GetSeaForceDefId(i);
            const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
            const bool armed=d !is null && d.GetBuildSpeed()<=0 && !d.IsAbleToFly()
                && (d.HasSurfToLand() || d.HasSubToLand()
                    || d.HasSurfToWater() || d.HasSubToWater());
            if (armed) enemy+=aiBattle.GetSeaForceCost(i);
            else if ((flags&16)!=0) enemy+=Global::RoleSettings::Sea::UnknownSubContactMetal;
        }
        return true;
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
            if (!MainFleetUnit(unit) || unit.task is null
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
            float own=0,enemy=0;
            const bool contact=LocalBattleMetal(group,body,own,enemy);
            if (body<0 || group.ids.length()==0) continue;
            AIFloat3 goal(-1,0,-1);
            const bool attack=contact ? SeaMath::DefendAttackReady(
                own,enemy,Global::RoleSettings::Sea::DefendAttackRatio)
                : SeaSquads::AssignedGoalForBody(body,goal);
            aiMilitaryMgr.SetNavalCombat(unit.task,SeaRR04Combat::RecoveryHome(unit),
                Global::RoleSettings::Sea::TaskForceRadius,
                Global::RoleSettings::Sea::AlliedHarborDefenseRadius,!attack);
            aiMilitaryMgr.SetSquadAttackPermission(unit.task,attack);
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
        if (ids.length()<uint(PacketMinimum(packet))) return false;
        if (!PacketCapitalCoreReady(packet)) {
            GenericHelpers::LogUtil("[SEA][Packet] holding T2 hulls for "
                +int(Global::RoleSettings::Sea::T2PacketRequiredCruisers)+" cruisers and "
                +int(Global::RoleSettings::Sea::T2PacketRequiredBattleships)+" battleship body="
                +packet.body+" ships="+ids.length(),2);
            return false;
        }
        PacketGroup@ group=PacketGroup();
        PacketGroupForTask(gather,packet.body,group);
        float own=0,enemy=0;
        const bool contact=LocalBattleMetal(group,packet.body,own,enemy);
        if (contact) {
            packet.defendContact=true;
            packet.defendContactFrame=ai.frame;
        }
        const bool winning=SeaMath::DefendAttackReady(
            own,enemy,Global::RoleSettings::Sea::DefendAttackRatio)
            || packet.defendContact && enemy<=0
                && ai.frame-packet.defendContactFrame
                    >=Global::RoleSettings::Sea::DefendVictorySeconds*SECOND;
        const bool laneAdvance=!packet.lightAssault && enemy<=0 && packet.focusValid;
        const int defendState=winning ? 1 : 0;
        if (!packet.lightAssault && packet.defendState!=defendState) {
            packet.defendState=defendState;
            GenericHelpers::LogUtil("[SEA][Packet] defend-state body="+packet.body
                +" own="+int(own)+" enemy="+int(enemy)+" winning="+defendState
                +" ships="+ids.length(),1);
        }
        GenericHelpers::LogUtil("[SEA][Packet] launch power body="+packet.body
            +" own="+int(own)+" enemy="+int(enemy)+" ships="+ids.length(),2);
        if (!packet.lightAssault && !winning && !laneAdvance) {
            GenericHelpers::LogUtil("[SEA][Packet] launch held body="+packet.body
                +" ships="+ids.length()+" own="+int(own)+" enemy="+int(enemy),2);
            return false;
        }
        CCircuitUnit@ anchor=packet.ids.length()>0 ? ai.GetTeamUnit(packet.ids[0]) : null;
        if (!aiMilitaryMgr.SetNavalCombat(gather,
            anchor is null ? packet.point : SeaRR04Combat::RecoveryHome(anchor),
            Global::RoleSettings::Sea::TaskForceRadius,
            Global::RoleSettings::Sea::AlliedHarborDefenseRadius,false)) return false;
        if (!aiMilitaryMgr.ReleaseGather(gather,ids)) return false;
        if (packet.lightAssault) {
            for (uint i=0;i<ids.length();++i) lightAssaultUnits.set(""+ids[i],true);
            aiTerrainMgr.SetLayoutInt("sea.lightAssault.released",1);
            GenericHelpers::LogUtil("[SEA][LightAssault] released ships="+ids.length(),1);
        }
        if (packet.phase==3)
            packetMaintenanceAfter.set(""+packet.body,ai.frame+30*SECOND);
        GenericHelpers::LogUtil("[SEA][Packet] released body="+packet.body
            +" ships="+ids.length(),1);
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
            if (!packet.lightAssault
                && (packet.gather is null || packet.gather.IsDead() || packet.ids.length()==0)) {
                fleetPackets.delete(keys[p]); continue;
            }
            if (packet.gather is null || packet.gather.IsDead() || packet.ids.length()==0) continue;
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
                if (!ConnectedFleet(packet.ids,none)) {
                    if (ai.frame-packet.started
                            >=Global::RoleSettings::Sea::FleetRallyWaitSeconds*SECOND) {
                        GenericHelpers::LogUtil("[SEA][Packet] bounded rally release body="+packet.body
                            +" ships="+packet.ids.length(),1);
                        if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    }
                    GenericHelpers::LogUtil("[SEA][Packet] holding body="+packet.body
                        +" ships="+packet.ids.length()+" for 100-elmo muster",2);
                    continue;
                }
                PacketGroup@ main=LargestNativeGroup(packet);
                if (main is null || main.ids.length()==0) {
                    if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    continue;
                }
                // Production is an append to an active mission, never a new
                // owner that calls the main fleet home.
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
                    +" packet="+packet.ids.length()+" main="+main.ids.length(),1);
                continue;
            }
            if (packet.phase==1) {
                array<int> targetIds;
                PacketGroup@ target=PacketGroup();
                PacketGroupForTask(packet.target,packet.body,target);
                for (uint i=0;i<target.ids.length();++i) targetIds.insertLast(target.ids[i]);
                if (targetIds.length()==0 || !ConnectedFleet(packet.ids,targetIds)) continue;
                if (TransferPacketUnits(packet,packet.target)) fleetPackets.delete(keys[p]);
                continue;
            }
            array<int> none;
            const bool connected=ConnectedFleet(packet.ids,none);
            if (connected
                || packet.phase==3 && ai.frame-packet.started
                    >=Global::RoleSettings::Sea::FleetRallyWaitSeconds*SECOND) {
                if (packet.phase==3 && !connected) {
                    GenericHelpers::LogUtil("[SEA][Packet] bounded maintenance release body="+packet.body
                        +" ships="+packet.ids.length(),1);
                }
                if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
            }
        }
        array<IUnitTask@> checked;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!PacketHull(unit) || unit.task is null || PacketTask(unit.task)
                || unit.task.GetType()==int(Task::Type::RETREAT)
                || aiMilitaryMgr.IsSquadCasualtyRecoveryActive(unit.task)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null || fighter.GetFightType()!=int(Task::FightType::ATTACK)) continue;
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
            const int minimum=AiMax(1,Global::RoleSettings::Sea::SquadMinShips);
            array<int> none;
            if (group.ids.length()<uint(minimum) || ConnectedFleet(group.ids,none)) continue;
            float own=0,enemy=0;
            const bool contact=LocalBattleMetal(group,body,own,enemy);
            if (!contact || !SeaMath::ActiveFleetRegroup(own,enemy)
                || LocalEnemyInRange(body,group)) {
                packetMaintenanceAfter.set(""+body,ai.frame+30*SECOND);
                continue;
            }
            FleetPacket@ packet=FleetPacket();
            packet.body=body; packet.started=ai.frame; packet.phase=3;
            packet.point=group.centre;
            packet.focusValid=SeaSquads::AssignedGoalForBody(body,packet.focus);
            if (!packet.focusValid) {
                packet.focus=packet.point;
                if (PacketAttackFocus(body,group.centre,packet.focus))
                    packet.focusValid=true;
            }
            for (uint j=0;j<group.ids.length();++j) packet.ids.insertLast(group.ids[j]);
            @packet.gather=PacketGather(packet,unit,group.centre);
            if (packet.gather is null) continue;
            bool transferred=true;
            if (!TransferPacketUnits(packet,packet.gather)) transferred=false;
            if (!transferred) {
                packet.gather.Abort();
                continue;
            }
            fleetPackets.set(""+body,@packet);
            GenericHelpers::LogUtil("[SEA][Packet] maintenance regroup body="+body
                +" ships="+packet.ids.length()+" own="+int(own)+" enemy="+int(enemy)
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
            if (!MainFleetUnit(u) || u.task is null
                || PacketTask(u.task)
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
            // Recovery admits only its missing replacements. Healthy packet
            // members beyond that cap must not inherit the DEFEND task.
            if (groups[i].recovery) continue;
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
            if (!MainFleetUnit(u) || u.task is null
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
            if (PacketTask(u.task) && !target.attacking) continue;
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
            if (!MainFleetUnit(u)) continue;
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
                if (ship is null || !MainFleetUnit(ship)) continue;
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
        lightAssaultUnits.deleteAll();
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
            TrackAAUnit(u);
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
    CCircuitDef@ ResurrectionSubPriority(CCircuitUnit@ yard) {
        if (yard is null || !UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName())) return null;
        const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
        const string rezName=side=="armada" ? "armrecl"
            : side=="cortex" ? "correcl" : "legnavyrezsub";
        CCircuitDef@ rez=ai.GetCircuitDef(rezName);
        if (rez is null || !rez.IsAvailable(ai.frame) || !yard.circuitDef.CanBuild(rez)) return null;
        const int body=aiBattle.WaterBody(yard.GetPos(ai.frame),false);
        int surfaceShips=0;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!MainFleetUnit(unit)
                || SeaOperations::PatrolScout(unit.circuitDef)
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=body) continue;
            ++surfaceShips;
        }
        const int wanted=surfaceShips/5;
        const int have=rez.count+aiFactoryMgr.GetPendingRecruitCount(rez);
        if (wanted<=have) return null;
        GenericHelpers::LogUtil("[SEA][RezSub] body="+body
            +" surface="+surfaceShips+" wanted="+wanted+" have="+have,1);
        return rez;
    }
    CCircuitDef@ T1Priority(CCircuitUnit@ yard) {
        if (!Active()) return null;
        Tick();
        if (UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName())) {
            const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
            CCircuitDef@ scout=ai.GetCircuitDef(side=="armada" ? "armpt" : side=="cortex" ? "corpt" : "legnavyscout");
            const int desired=Global::RoleSettings::Sea::RR04Combat ? Global::RoleSettings::Sea::RR04ScoutMusterSize
                : fleet<1000 ? 1 : Global::RoleSettings::Sea::FleetScouts;
            const int scouts=scout is null ? 0 : scout.count+aiFactoryMgr.GetPendingRecruitCount(scout);
            // One live scout is always replaced; further losses wait out the
            // cooldown instead of re-queuing every death at once (D-300).
            if (!SeaFactories::LightAssaultSelected()
                && scout !is null && scouts<desired && !SmallBoatFull(scout)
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
