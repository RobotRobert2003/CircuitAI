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
    // Owner 2026-12-14: an enemy hull seen only on radar, never in sight, has
    // no UnitDef, so it was missing from every SEA count. A blip on our water
    // body within InboundBlipRadius of the harbour and closing on it at
    // InboundBlipMinClosing or more is an urgent home contact worth
    // UnknownSurfaceContactMetal, which releases the native home-defence wave
    // toward it. O(B) over the blips of this frame's sea-force snapshot.
    dictionary inboundLogged;
    int inboundCount=0;
    void RecordInboundBlips(const AIFloat3 &in origin,int basin) {
        inboundCount=0;
        if (!Global::RoleSettings::Sea::InboundBlips || basin<0) return;
        const int blips=aiBattle.GetSeaBlipCount();
        const float radius=Global::RoleSettings::Sea::InboundBlipRadius;
        for (int i=0;i<blips;++i) {
            if (aiBattle.GetSeaBlipBody(i)!=basin) continue;
            const AIFloat3 p=aiBattle.GetSeaBlipPos(i);
            const float dx=origin.x-p.x, dz=origin.z-p.z, sq=dx*dx+dz*dz;
            if (sq>radius*radius || sq<1.0f) continue;
            const float dist=sqrt(sq);
            const AIFloat3 v=aiBattle.GetSeaBlipVel(i);
            const float closing=(v.x*dx+v.z*dz)/dist*float(SECOND);   // elmos per second
            if (!(closing>=Global::RoleSettings::Sea::InboundBlipMinClosing)) continue;
            const int id=aiBattle.GetSeaBlipId(i);
            const string key=""+id;
            EnemyContact@ contact;
            if (!enemyContacts.exists(key) || !enemyContacts.get(key,@contact) || contact is null) {
                @contact=EnemyContact();
                enemyContacts.set(key,@contact);
            }
            contact.metal=Global::RoleSettings::Sea::UnknownSurfaceContactMetal;
            contact.seen=ai.frame; contact.submarine=false; contact.antiSub=false; contact.antiSubRange=0;
            contact.body=basin; contact.position=p; contact.urgent=true;
            ++inboundCount;
            if (!inboundLogged.exists(key)) {
                inboundLogged.set(key,true);
                GenericHelpers::LogUtil("[SEA][Inbound] blip id="+id+" body="+basin+" dist="+int(dist)
                    +" closing="+int(closing)+" x="+int(p.x)+" z="+int(p.z),1);
            }
        }
    }
    class EnemyContact {
        float metal=0;
        int seen=-100000;
        bool submarine=false;
        int body=-1;
        int owner=-1;
        bool nativeIncluded=false;
        bool urgent=false;
        bool identified=false;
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
    int fleetReunionFrame=-100000;
    dictionary fleetPackets;
    class PacketDiagnostic {
        int body=-1, ships=0;
        AIFloat3 rally, focus;
        array<int> ids;
        array<AIFloat3> route;
    }
    dictionary packetDiagnostics;
    dictionary packetMaintenanceAfter;
    string statsPublished;
    bool Active() { return SeaLayout::PolicyActive() && Global::RoleSettings::Sea::AdaptiveFleet; }
    string AssaultSubName(const string &in side) {
        return side=="armada" ? "armsubk" : side=="cortex" ? "corshark" : "leganavybattlesub";
    }
    // D-300 small-boat budget. O(1) per call: one def count and pending count.
    int scoutRecruited=-100000;
    dictionary scoutBoats;
    dictionary releasedScouts;
    dictionary mainFleetUnits;
    bool T1ScoutHull(const CCircuitDef@ definition) {
        if (definition is null) return false;
        const string name=definition.GetName();
        return name=="armpt" || name=="corpt";
    }
    bool ScoutBoat(CCircuitUnit@ unit) {
        return unit !is null && scoutBoats.exists(""+unit.id);
    }
    bool ReleasedScout(CCircuitUnit@ unit) {
        return unit !is null && releasedScouts.exists(""+unit.id);
    }
    bool FleetT1AAUnit(CCircuitUnit@ unit) {
        return unit !is null && T1ScoutHull(unit.circuitDef) && !ScoutBoat(unit);
    }
    void AssignSmallBoatRole(CCircuitUnit@ unit) {
        if (unit is null || !T1ScoutHull(unit.circuitDef)
            || aiTerrainMgr.GetLayoutInt("sea.scout.released",0)!=0) return;
        const int primary=aiTerrainMgr.GetLayoutInt("sea.scout.primary",-1);
        if (primary>=0 && primary!=unit.id) return;
        aiTerrainMgr.SetLayoutInt("sea.scout.primary",unit.id);
        scoutBoats.set(""+unit.id,true);
        GenericHelpers::LogUtil("[SEA][Scout] opening scout assigned unit="+unit.id
            +" def="+unit.circuitDef.GetName(),1);
    }
    void ReleaseScoutBoat(CCircuitUnit@ unit) {
        if (unit is null || !ScoutBoat(unit)) return;
        scoutBoats.delete(""+unit.id);
        releasedScouts.set(""+unit.id,true);
        aiTerrainMgr.SetLayoutInt("sea.scout.released",1);
        GenericHelpers::LogUtil("[SEA][Scout] opening round complete unit="+unit.id,1);
    }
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
        AssignSmallBoatRole(u);
        TrackAAUnit(u);
        SeaProtection::UnitAdded(u);
    }
    void MilitaryRemoved(CCircuitUnit@ u, Unit::UseAs usage) {
        if (u !is null) {
            scoutBoats.delete(""+u.id);
            releasedScouts.delete(""+u.id);
            mainFleetUnits.delete(""+u.id);
            lightAssaultUnits.delete(""+u.id);
            lightAssaultDefense.delete(""+u.id);
            lightAssaultDefenseActive.delete(""+u.id);
            harborDefenseUnits.delete(""+u.id);
            harborDefenseActive.delete(""+u.id);
            waveRearmUnits.delete(""+u.id);
        }
        SeaNativeWaves::Removed(u);
        SeaRR04Combat::Removed(u);
        SeaProtection::Removed(u);
        SeaExpansion::Removed(u);
    }
    class FleetPacket {
        int meetStart=-1, partner=-1, readyFrame=-1, signalFrame=-100000;
        array<int> partners;
        AIFloat3 soloPoint;
        bool solo=false;
        AIFloat3 meet(-1,0,-1);
        int body=-1, started=0, phase=0, claimShips=-1, defendState=-1, defendContactFrame=-1;
        int jointWaitFrame=-1;
        int joinStart=-1;
        int tierTwoLogFrame=-100000, tierTwoLoggedCount=-1, tierTwoLoggedRequired=-1;
        int waveLogFrame=-100000, waveLoggedShips=-1, waveLoggedRequired=-1;
        bool lightAssault=false, defendContact=false, focusValid=false;
        AIFloat3 point(-1,0,-1), focus(-1,0,-1);
        AIFloat3 rallyHome(-1,0,-1), rallyGoal(-1,0,-1);
        int rallyFactory=-1;
        array<AIFloat3> rallyRoute;
        array<int> repairingIds;
        IUnitTask@ gather;
        IUnitTask@ target;
        array<int> ids;
    }
    dictionary lightAssaultUnits;
    dictionary lightAssaultDefense;
    dictionary lightAssaultDefenseActive;
    dictionary harborDefenseUnits;
    dictionary harborDefenseActive;
    dictionary fleetHealthFallback;
    dictionary waveRearmUnits;
    dictionary legionHoverHold;
    bool LightAssaultUnit(int id) { return lightAssaultUnits.exists(""+id); }
    bool T2AAUnit(const CCircuitDef@ d) {
        return d !is null
            && d.GetName()==UnitHelpers::GetNavalAAShipNameForSide(Global::AISettings::Side);
    }
    bool IgnoredNavalAirDrone(const CCircuitDef@ d) {
        if (d is null) return false;
        const string name=d.GetName();
        return name=="legdrone" || name=="legheavydrone"
            || name=="legheavydronesmall";
    }
    bool TierTwoFrontlineHull(const CCircuitDef@ definition) {
        if (definition is null) return false;
        const string name=definition.GetName();
        return name=="armcrus" || name=="armlship" || name=="armbats" || name=="armepoch"
            || name=="corcrus" || name=="corfship" || name=="corbats" || name=="corblackhy"
            || name=="leganavycruiser" || name=="leganavyantiswarm"
            || name=="leganavybattleship" || name=="leganavyflagship";
    }
    int CompletedTierTwoFrontline(const string &in side) {
        array<string> names;
        if (side=="armada")
            names={"armcrus","armlship","armbats","armepoch"};
        else if (side=="cortex")
            names={"corcrus","corfship","corbats","corblackhy"};
        else
            names={"leganavycruiser","leganavyantiswarm",
                "leganavybattleship","leganavyflagship"};
        int completed=0;
        for (uint i=0;i<names.length();++i) {
            CCircuitDef@ definition=ai.GetCircuitDef(names[i]);
            if (definition is null) continue;
            completed+=AiMax(0,definition.count
                -aiBuilderMgr.GetUnfinishedCount(definition));
        }
        return completed;
    }
    int CompletedTierTwoCombat(const string &in side) {
        array<string> names;
        if (side=="armada")
            names={"armcrus","armlship","armbats","armmship","armepoch",
                "armserp","armsubk","armaas"};
        else if (side=="cortex")
            names={"corcrus","corfship","corbats","cormship","corblackhy",
                "corssub","corshark","corarch"};
        else
            names={"leganavycruiser","leganavyantiswarm","leganavybattleship",
                "leganavymissileship","leganavyflagship","leganavyheavysub",
                "leganavybattlesub","leganavyaaship","leganavyartyship"};
        int completed=0;
        for (uint i=0;i<names.length();++i) {
            CCircuitDef@ definition=ai.GetCircuitDef(names[i]);
            if (definition is null) continue;
            completed+=AiMax(0,definition.count
                -aiBuilderMgr.GetUnfinishedCount(definition));
        }
        return completed;
    }
    bool T1CombatRetired(const string &in side) {
        return SeaMath::RetireT1Combat(CompletedTierTwoCombat(side),
            Global::RoleSettings::Sea::T1CombatStopAtT2Ships);
    }
    bool T1HomeDefenseSubmarineNeeded(int body, CCircuitDef@ submarine) {
        const int maximum=Global::RoleSettings::Sea::T1SubmarineHomeDefenseMaximum;
        if (maximum<0) return SeaControl::NeedSubs(body);
        bool urgentThreat=false;
        array<string>@ contactIds=enemyContacts.getKeys();
        for (uint i=0;contactIds !is null && i<contactIds.length();++i) {
            EnemyContact@ contact;
            if (!enemyContacts.get(contactIds[i],@contact) || contact is null) continue;
            if (contact.body==body && contact.urgent
                && ai.frame-contact.seen<=2*SECOND) {
                urgentThreat=true; break;
            }
        }
        int local=0;
        const float radius=Global::RoleSettings::Sea::AlliedHarborDefenseRadius;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (unit is null || submarine is null || unit.circuitDef !is submarine
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=body
                || MapHelpers::SqDist(unit.GetPos(ai.frame),Global::Map::StartPos)>radius*radius) continue;
            ++local;
        }
        const int pending=submarine is null ? 0 : aiFactoryMgr.GetPendingRecruitCount(submarine);
        return SeaMath::T1SubmarineHomeDefenseNeed(urgentThreat,local,pending,maximum);
    }
    bool MissileShip(const CCircuitDef@ definition) {
        return definition !is null
            && definition.GetName()==UnitHelpers::GetNavalMissileShipNameForSide(
                UnitHelpers::GetSideForUnitName(definition.GetName()));
    }
    bool MissileShipReady(const string &in side) {
        return SeaMath::MissileShipProductionReady(
            CompletedTierTwoFrontline(side),
            Global::RoleSettings::Sea::MissileShipMinimumFrontlineT2);
    }
    void TrackAAUnit(CCircuitUnit@ unit) {
        if (unit is null || !T2AAUnit(unit.circuitDef)) return;
        const string seen="sea.aa.seen."+unit.id;
        if (aiTerrainMgr.GetLayoutInt(seen,0)!=0) return;
        aiTerrainMgr.SetLayoutInt(seen,1);
        const int commissioned=aiTerrainMgr.GetLayoutInt("sea.aa.commissioned",0);
        aiTerrainMgr.SetLayoutInt("sea.aa.commissioned",commissioned+1);
        GenericHelpers::LogUtil("[SEA][AA] commissioned="+(commissioned+1)
            +" unit="+unit.id,1);
    }
    int AACommissioned() {
        const int saved=aiTerrainMgr.GetLayoutInt("sea.aa.commissioned",0);
        CCircuitDef@ aa=ai.GetCircuitDef(
            UnitHelpers::GetNavalAAShipNameForSide(Global::AISettings::Side));
        return aa is null ? saved : AiMax(saved,aa.count);
    }
    bool MainFleetUnit(CCircuitUnit@ u) {
        return u !is null && !LightAssaultUnit(u.id)
            && (SeaOperations::NativeSurfaceUnit(u) || SeaRR04Combat::IsAA(u.circuitDef)
                || FleetT1AAUnit(u));
    }
    bool PacketHull(CCircuitUnit@ u) {
        if (u !is null && SeaFactories::LightAssaultHull(u.circuitDef)) return !LightAssaultUnit(u.id);
        return MainFleetUnit(u)
            && !SeaRR04Combat::IsAntiNuke(u.circuitDef)
            && !SeaOperations::PatrolScout(u);
    }
    bool PacketRepairing(CCircuitUnit@ unit) {
        if (unit is null) return true;
        if (unit.GetHealthPercent()<Global::RoleSettings::Sea::ForwardRepairHealth
            && !(Global::RoleSettings::Sea::LightAssaultNoRetreat
                && SeaFactories::LightAssaultHull(unit.circuitDef))) return true;
        return unit.task !is null
            && (unit.task.GetType()==int(Task::Type::RETREAT)
                || aiMilitaryMgr.IsSquadCasualtyRecoveryActive(unit.task));
    }
    bool PacketCombatReady(CCircuitUnit@ unit) {
        return PacketHull(unit) && !PacketRepairing(unit) && !unit.SurfaceEscaping();
    }
    bool PacketAttackFocus(int body,const AIFloat3 &in origin,AIFloat3 &out focus,bool coastOnly=false) {
        focus=AIFloat3(-1,0,-1);
        AIFloat3 candidate(-1,0,-1);
        if (SeaSquads::AssignedGoalForBody(body,candidate)
            && SeaSquads::ValidEndpoint(body,candidate)) {
            focus=candidate;
            return true;
        }
        if (candidate.x>=0 || candidate.z>=0)
            GenericHelpers::LogUtil("[SEA][Packet] rejected assigned focus body="+body
                +" goal="+int(candidate.x)+","+int(candidate.z),1);
        float best=1e30f;
        // A passing raider is a firing target, not the opening fleet's destination.
        const int contacts=coastOnly ? 0 : SeaOperations::CaptureContacts();
        for (int i=0;i<contacts;++i) {
            if ((SeaOperations::contactSnapshot[i].flags&1)!=0
                || SeaOperations::contactSnapshot[i].body!=body) continue;
            const AIFloat3 point=SeaOperations::contactSnapshot[i].position;
            if (!SeaSquads::ValidEndpoint(body,point)) continue;
            const float distance=MapHelpers::SqDist(origin,point);
            if (distance<best) { best=distance; focus=point; }
        }
        if (focus.x>=0) return true;
        array<AIFloat3>@ starts=Lanes::EnemyStarts();
        for (int pass=0;pass<2 && focus.x<0;++pass) {
            for (uint i=0;i<starts.length();++i) {
                AIFloat3 water,land;
                if (SeaLanes::Final(body,starts[i],water,land)!=pass) continue;
                if (!SeaSquads::ValidEndpoint(body,water)) continue;
                const float distance=MapHelpers::SqDist(origin,water);
                if (distance<best) { best=distance; candidate=water; }
            }
        }
        if (!SeaSquads::ValidEndpoint(body,candidate)) return false;
        focus=candidate;
        return true;
    }
    int PacketMinimum(FleetPacket@ packet) {
        if (packet !is null && packet.lightAssault)
            return AiMax(1,Global::RoleSettings::Sea::ScoutOpeningCount);
        if (packet is null || packet.phase==3)
            return AiMax(1,Global::RoleSettings::Sea::SquadMinShips);
        const int previous=AiMax(0,aiTerrainMgr.GetLayoutInt(
            "sea.packet.waveShips."+packet.body,0));
        return SeaMath::FleetWaveRequirement(previous,
            Global::RoleSettings::Sea::SquadMinShips,
            Global::RoleSettings::Sea::SquadWaveGrowth,
            int(packet.ids.length()));
    }
    int PacketAdmissionTarget(FleetPacket@ packet) {
        if (packet is null || packet.phase==3)
            return AiMax(1,Global::RoleSettings::Sea::SquadMinShips);
        const int previous=AiMax(0,aiTerrainMgr.GetLayoutInt(
            "sea.packet.waveShips."+packet.body,0));
        return AiMax(AiMax(1,Global::RoleSettings::Sea::SquadMinShips),
            SeaMath::FleetWaveMinimum(previous,
                Global::RoleSettings::Sea::SquadMinShips,
                Global::RoleSettings::Sea::SquadWaveGrowth));
    }
    int PacketTierTwoCount(FleetPacket@ packet) {
        return packet is null ? 0 : PacketTierTwoCount(packet.ids);
    }
    int PacketTierTwoCount(const array<int>& in ids) {
        int frontline=0;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (PacketCombatReady(unit) && TierTwoFrontlineHull(unit.circuitDef)) ++frontline;
        }
        return frontline;
    }
    string PacketTierTwoWaveKey(int body) {
        return "sea.packet.frontlineT2."+body;
    }
    bool PacketTierTwoActive() {
        const bool active=SeaFactories::T2Finished(Global::AISettings::Side)
            || CompletedTierTwoFrontline(Global::AISettings::Side)>0
            || aiTerrainMgr.GetLayoutInt("sea.packet.frontlineT2.active",0)>0;
        if (active && aiTerrainMgr.GetLayoutInt(
                "sea.packet.frontlineT2.active",0)==0)
            aiTerrainMgr.SetLayoutInt("sea.packet.frontlineT2.active",1);
        return active;
    }
    int PacketTierTwoRequired(FleetPacket@ packet) {
        if (packet is null || packet.lightAssault || packet.phase==3
            || !PacketTierTwoActive()) return 0;
        const int previous=AiMax(0,aiTerrainMgr.GetLayoutInt(
            PacketTierTwoWaveKey(packet.body),0));
        return SeaMath::TierTwoWaveRequirement(true,previous,
            Global::RoleSettings::Sea::T2PacketInitialFrontline,
            Global::RoleSettings::Sea::T2PacketFrontlineGrowth,
            PacketTierTwoCount(packet));
    }
    bool PacketTierTwoReady(FleetPacket@ packet) {
        const int required=PacketTierTwoRequired(packet);
        return required<=0 || PacketTierTwoCount(packet)>=required;
    }
    bool PacketTierTwoReady(FleetPacket@ packet,const array<int>& in ids) {
        const int required=PacketTierTwoRequired(packet);
        return required<=0 || PacketTierTwoCount(ids)>=required;
    }
    void LogPacketTierTwoHold(FleetPacket@ packet) {
        if (packet is null) return;
        const int count=PacketTierTwoCount(packet);
        const int required=PacketTierTwoRequired(packet);
        if (count==packet.tierTwoLoggedCount && required==packet.tierTwoLoggedRequired
            && ai.frame-packet.tierTwoLogFrame<10*SECOND) return;
        packet.tierTwoLogFrame=ai.frame;
        packet.tierTwoLoggedCount=count;
        packet.tierTwoLoggedRequired=required;
        GenericHelpers::LogUtil("[SEA][PacketT2] holding body="+packet.body
            +" ships="+packet.ids.length()+" frontline="+count
            +" required="+required,1);
    }
    void LogPacketWaveHold(FleetPacket@ packet) {
        if (packet is null) return;
        const int ships=int(packet.ids.length());
        const int required=PacketMinimum(packet);
        if (ships==packet.waveLoggedShips && required==packet.waveLoggedRequired
            && ai.frame-packet.waveLogFrame<10*SECOND) return;
        packet.waveLogFrame=ai.frame;
        packet.waveLoggedShips=ships;
        packet.waveLoggedRequired=required;
        GenericHelpers::LogUtil("[SEA][PacketWave] holding body="+packet.body
            +" ships="+ships+" required="+required
            +" alliedAtRally="+AlliedHullsAtRally(packet)
            +" nextGrowth="+Global::RoleSettings::Sea::SquadWaveGrowth,1);
    }
    void CommitPacketWave(FleetPacket@ packet,bool homeDefense=false) {
        if (homeDefense || packet is null || packet.lightAssault || packet.phase==3) return;
        const int actual=int(packet.ids.length());
        if (actual<PacketMinimum(packet)) return;
        aiTerrainMgr.SetLayoutInt("sea.packet.waveShips."+packet.body,actual);
        for (uint i=0;i<packet.ids.length();++i) {
            waveRearmUnits.delete(""+packet.ids[i]);
            harborDefenseUnits.delete(""+packet.ids[i]);
            harborDefenseActive.delete(""+packet.ids[i]);
        }
        GenericHelpers::LogUtil("[SEA][PacketWave] committed body="+packet.body
            +" ships="+actual+" next="+(actual
                +AiMax(0,Global::RoleSettings::Sea::SquadWaveGrowth)),1);
    }
    void CommitPacketTierTwoWave(FleetPacket@ packet,bool homeDefense=false) {
        if (homeDefense || packet is null || packet.lightAssault || packet.phase==3) return;
        const int required=PacketTierTwoRequired(packet);
        if (required<=0) return;
        const int actual=PacketTierTwoCount(packet);
        if (actual<required) return;
        aiTerrainMgr.SetLayoutInt(PacketTierTwoWaveKey(packet.body),actual);
        GenericHelpers::LogUtil("[SEA][PacketT2] committed body="+packet.body
            +" frontline="+actual+" next="+(actual
                +Global::RoleSettings::Sea::T2PacketFrontlineGrowth),1);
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
    bool PacketCapitalCoreReady(FleetPacket@ packet) {
        return packet is null ? true : PacketCapitalCoreReady(packet,packet.ids);
    }
    bool PacketCapitalCoreReady(FleetPacket@ packet,const array<int>& in ids) {
        if (packet is null || packet.phase==3) return true;
        int cruisers=0, battleships=0, missiles=0;
        bool tierTwo=false;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (!PacketCombatReady(unit)) continue;
            const string name=unit.circuitDef.GetName();
            tierTwo=tierTwo || TierTwoPacketHull(unit.circuitDef);
            if (name=="armcrus" || name=="corcrus" || name=="leganavycruiser") ++cruisers;
            if (name=="armbats" || name=="corbats" || name=="leganavybattleship") ++battleships;
            if (name=="armmship" || name=="cormship" || name=="leganavymissileship") ++missiles;
        }
        // Owner 2026-12-13: before the battleship phase the fleet plan builds
        // 3 cruisers per missile ship, so a missile ship completes the core.
        return SeaMath::FleetPacketCoreReady(tierTwo,cruisers,battleships,missiles,
            Global::RoleSettings::Sea::T2PacketRequiredCruisers,
            Global::RoleSettings::Sea::T2PacketRequiredBattleships,
            Global::RoleSettings::Sea::T2PacketRequiredMissileShips);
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
    bool PacketRepairPoint(int body,AIFloat3 &out point) {
        point=AIFloat3(-1,0,-1);
        FleetPacket@ packet;
        if(!fleetPackets.get(""+body,@packet) || packet is null
            || packet.point.x<0 || aiBattle.WaterBody(packet.point,false)!=body)
            return false;
        point=packet.point;
        return true;
    }
    bool PacketAdmissionOpen(int body) {
        FleetPacket@ packet;
        return fleetPackets.get(""+body,@packet) && packet !is null
            && (packet.phase==0 || packet.phase==1);
    }
    // Owner 2026-12-16 (Glacial Gap 12-15): the fleet assembles at the furthest-forward water mex
    // cluster on our half of its water body instead of a fifth of the way down the lane, so it
    // escorts the mexes the construction ships are taking (SeaExpansion::Escorted counts it there).
    // Map geometry and starts do not change: computed once per body, O(S x starts) for S spots.
    dictionary forwardRallyX, forwardRallyZ;
    bool ForwardMexRally(int body,AIFloat3 &out rally) {
        rally=AIFloat3(-1,0,-1);
        if (!Global::RoleSettings::Sea::FleetRallyForwardMex || body<0) return false;
        const string key=""+body;
        if (forwardRallyX.exists(key)) {
            int64 x=-1,z=-1; forwardRallyX.get(key,x); forwardRallyZ.get(key,z);
            if (x<0 || z<0) return false;
            rally=AIFloat3(float(x),0,float(z));
            return true;
        }
        array<AIFloat3> allies=Lanes::AllyStarts();
        array<AIFloat3> enemies=Lanes::EnemyStarts();
        if (allies.length()==0 || enemies.length()==0) return false; // starts not known yet: retry later
        forwardRallyX.set(key,int64(-1)); forwardRallyZ.set(key,int64(-1));
        const float share=Global::RoleSettings::Sea::FleetRallyForwardShare;
        const float radius=Global::RoleSettings::Sea::ExpansionClusterRadius;
        array<AIFloat3> spots; array<float> enemySq;
        const int count=ai.GetMetalSpotCount();
        for (int i=0;i<count;++i) {
            const AIFloat3 p=ai.GetMetalSpot(i);
            if (p.x<0 || aiBattle.WaterBody(p,false)!=body
                || !SeaExpansion::OnOurHalf(p,allies,enemies,share)) continue;
            float e=1e30f;
            for (uint j=0;j<enemies.length();++j) e=AiMin(e,MapHelpers::SqDist(p,enemies[j]));
            spots.insertLast(p); enemySq.insertLast(e);
        }
        // The most forward spot with a neighbour (a cluster); a lone spot only when no cluster exists.
        int best=-1, lone=-1;
        for (uint i=0;i<spots.length();++i) {
            bool neighbour=false;
            for (uint j=0;j<spots.length() && !neighbour;++j)
                neighbour=j!=i && MapHelpers::SqDist(spots[i],spots[j])<=radius*radius;
            if (neighbour && (best<0 || enemySq[i]<enemySq[best])) best=int(i);
            if (lone<0 || enemySq[i]<enemySq[lone]) lone=int(i);
        }
        if (best<0) best=lone;
        if (best<0) {
            GenericHelpers::LogUtil("[SEA][Packet] no forward mex cluster body="+body+" (lane rally)",1);
            return false;
        }
        float sx=0,sz=0; int members=0;
        for (uint i=0;i<spots.length();++i) {
            if (MapHelpers::SqDist(spots[best],spots[i])>radius*radius) continue;
            sx+=spots[i].x; sz+=spots[i].z; ++members;
        }
        AIFloat3 centre(sx/members,0,sz/members);
        // Ships need open deep water: step from the centre toward the nearest allied start.
        AIFloat3 home=allies[0];
        for (uint i=1;i<allies.length();++i)
            if (MapHelpers::SqDist(centre,allies[i])<MapHelpers::SqDist(centre,home)) home=allies[i];
        const float length=sqrt(MapHelpers::SqDist(centre,home));
        bool found=false;
        for (int step=0;step<=12 && !found;++step) {
            const float t=length>1.0f ? AiMin(1.0f,64.0f*step/length) : 0.0f;
            const AIFloat3 q(centre.x+(home.x-centre.x)*t,0,centre.z+(home.z-centre.z)*t);
            if (q.x<0 || q.z<0 || q.x>=AiTerrainWidth() || q.z>=AiTerrainHeight()) continue;
            if (aiBattle.WaterBody(q,false)==body && aiBattle.Height(q)<-8.0f) { centre=q; found=true; }
        }
        if (!found) {
            GenericHelpers::LogUtil("[SEA][Packet] forward mex cluster has no deep water body="+body
                +" at="+int(spots[best].x)+","+int(spots[best].z)+" (lane rally)",1);
            return false;
        }
        forwardRallyX.set(key,int64(centre.x)); forwardRallyZ.set(key,int64(centre.z));
        GenericHelpers::LogUtil("[SEA][Packet] forward-mex rally body="+body+" spots="+spots.length()
            +" cluster="+members+" lead="+int(spots[best].x)+","+int(spots[best].z)
            +" enemy="+int(sqrt(enemySq[best]))+" rally="+int(centre.x)+","+int(centre.z),1);
        rally=centre;
        return true;
    }
    // Owner 2026-12-16: E applies only while an allied SEA seat starts on our water body. The
    // check reads the roster once every 30 s until a partner is found, then stays on.
    int jointState=0;
    int jointFrame=-100000;
    int HomeBody(const AIFloat3 &in start) {
        // Owner 2026-12-18: home water is the opening target (never a pond no
        // enemy start shares), so seats that march to one sea pair up there.
        if (Global::RoleSettings::Sea::OpeningSeaTarget) {
            const int target=SeaOpeningWater::Body(start);
            if (target>=0) return target;
        }
        int body=aiBattle.WaterBody(start,false);
        for (int ring=1;ring<=12 && body<0;++ring) {
            const float r=128.0f*ring;
            for (int a=0;a<16 && body<0;++a) {
                const float angle=a*0.3926991f;
                const AIFloat3 q(start.x+r*cos(angle),0,start.z+r*sin(angle));
                if (q.x<0 || q.z<0 || q.x>=AiTerrainWidth() || q.z>=AiTerrainHeight()) continue;
                body=aiBattle.WaterBody(q,false);
            }
        }
        return body;
    }
    class Stage {
        int team=-1, body=-1, peer=-1, ready=-1, frame=-1;
        AIFloat3 goal, point;
    }
    class Crew {
        int stamp=-1, next=0;
        bool complete=false;
        dictionary ids;
    }
    class Strike {
        int until=-1, next=0, leader=-1;
        array<int> teams;
        dictionary crews;
        dictionary confirmed;
    }
    dictionary stages, jointPartners;
    Strike@ Partner(int body) {
        Strike@ strike;
        const string key=""+body;
        if(!jointPartners.get(key,@strike)) return null;
        if(ai.frame<strike.until) return strike;
        jointPartners.delete(key);
        return null;
    }
    void ReportStrike(int body) {
        Strike@ strike=Partner(body);
        if(strike is null || ai.frame<strike.next) return;
        strike.next=ai.frame+2*SECOND;
        // One broadcast per chunk, independent of ally count. Only a contiguous
        // sequence ending in the final chunk can contribute combat metal.
        const string header="sea-crew|"+body+"|"+strike.leader+"|"+ai.frame+"|";
        int part=0;
        string message=header+part;
        // One report per basin, not just the first native squad to update.
        for(uint i=0;i<owned.length();++i) {
            CCircuitUnit@ hull=ai.GetTeamUnit(owned[i]);
            if(!PacketCombatReady(hull) || hull.task is null
                || harborDefenseUnits.exists(""+hull.id)
                || aiBattle.WaterBody(hull.GetPos(ai.frame),false)!=body) continue;
            IFighterTask@ fighter=cast<IFighterTask>(hull.task);
            if(fighter is null || fighter.GetFightType()!=int(Task::FightType::ATTACK)) continue;
            const string id="|"+hull.id;
            if(message.length()+id.length()+2>160) {
                AiSendMessage(message+"|0");
                ++part;
                message=header+part;
            }
            message+=id;
        }
        AiSendMessage(message+"|1");
    }
    void ReceiveCrew(const string &in msg,int team) {
        array<string>@ f=msg.split("|");
        if(f.length()<6) return;
        const int body=int(parseInt(f[1]));
        Strike@ strike=Partner(body);
        if(strike is null || strike.leader!=int(parseInt(f[2])) || strike.teams.find(team)<0) return;
        const int stamp=int(parseInt(f[3])), part=int(parseInt(f[4]));
        if(stamp<0 || stamp>ai.frame || ai.frame-stamp>4*SECOND) return;
        Crew@ crew;
        const string key=""+team;
        if(!strike.crews.get(key,@crew) || stamp>crew.stamp) {
            if(part!=0) return;
            @crew=Crew();
            crew.stamp=stamp;
            strike.crews.set(key,@crew);
        }
        if(crew.complete || stamp!=crew.stamp || part!=crew.next) return;
        for(uint i=5;i+1<f.length();++i) crew.ids.set(f[i],true);
        ++crew.next;
        crew.complete=f[f.length()-1]=="1";
        if(crew.complete && crew.ids.getSize()>0 && !strike.confirmed.exists(key)) {
            strike.confirmed.set(key,true);
            GenericHelpers::LogUtil("[SEA][Surface] crew team="+ai.teamId+" from="+team
                +" ships="+crew.ids.getSize()+" parts="+crew.next,1);
        }
    }
    void ReceiveStage(const string &in msg,int team) {
        array<string>@ fields=msg.split("|");
        if(fields.length()==3 && fields[2]=="cancel") {
            stages.delete(""+team+":"+fields[1]);
            return;
        }
        if(fields.length()!=8) return;
        Stage s;
        s.team=team; s.body=int(parseInt(fields[1])); s.peer=int(parseInt(fields[2]));
        s.ready=int(parseInt(fields[3])); s.frame=ai.frame;
        s.goal=AIFloat3(float(parseInt(fields[4])),0,float(parseInt(fields[5])));
        s.point=AIFloat3(float(parseInt(fields[6])),0,float(parseInt(fields[7])));
        if(s.body<0 || s.ready>ai.frame || !SeaSquads::ValidEndpoint(s.body,s.point)
            || !SeaSquads::ValidEndpoint(s.body,s.goal)) return;
        stages.set(""+team+":"+s.body,@s);
    }
    void CancelStage(FleetPacket@ packet) {
        if(packet.partner>=0 && SeaSquads::RallySafe(packet.body,packet.soloPoint)
            && aiMilitaryMgr.SetGatherPosition(packet.gather,packet.soloPoint))
            packet.point=packet.soloPoint;
        if(packet.signalFrame>=0) AiSendMessage("sea-stage|"+packet.body+"|cancel");
        packet.solo=true; packet.partner=-1; packet.readyFrame=-1;
        packet.partners.resize(0);
    }
    // One lease per operational basin; stale readiness cannot admit later reinforcements.
    bool StageWait(FleetPacket@ packet,PacketGroup@ group,int minimum,bool contact) {
        if(!Global::RoleSettings::Sea::JointSeaPacket || packet.solo || packet.phase!=0) return false;
        if(!packet.focusValid || !SeaSquads::ValidEndpoint(packet.body,packet.focus)) {
            if(packet.signalFrame>=0) CancelStage(packet);
            return false;
        }
        if(contact || (packet.meetStart>=0 && ai.frame-packet.meetStart>=Global::RoleSettings::Sea::JointMeetSeconds*SECOND)) {
            CancelStage(packet);
            return false;
        }
        const float radius=Global::RoleSettings::Sea::JointObjectiveRadius;
        // Sort the small roster, not ship IDs. Greedy pairwise admission avoids
        // bridging two incompatible objectives through a third seat.
        array<Stage@> peers;
        array<string>@ keys=stages.getKeys();
        for(uint i=0;i<keys.length();++i) {
            Stage@ s;
            if(!stages.get(keys[i],@s)) continue;
            if(ai.frame-s.frame>4*SECOND) { stages.delete(keys[i]); continue; }
            if(s.body!=packet.body
                || MapHelpers::SqDist(packet.focus,s.goal)>radius*radius) continue;
            uint pos=0;
            while(pos<peers.length() && peers[pos].team<s.team) ++pos;
            peers.insertAt(pos,s);
        }
        for(uint i=0;i<peers.length();++i) {
            for(uint j=i+1;j<peers.length();) {
                if(MapHelpers::SqDist(peers[i].goal,peers[j].goal)>radius*radius) peers.removeAt(j);
                else ++j;
            }
        }
        for(uint i=0;i<packet.partners.length();++i) {
            bool found=false;
            for(uint j=0;j<peers.length();++j)
                if(packet.partners[i]==peers[j].team) { found=true; break; }
            if(!found) { CancelStage(packet); return false; }
        }
        int leader=ai.teamId;
        if(peers.length()>0) {
            if(packet.meetStart<0) {
                packet.meetStart=ai.frame;
                packet.soloPoint=packet.point;
            }
            if(packet.partners.length()!=peers.length()) {
                packet.readyFrame=-1;
                packet.partners.resize(0);
                for(uint i=0;i<peers.length();++i) packet.partners.insertLast(peers[i].team);
            }
            packet.partner=peers[0].team;
            leader=AiMin(ai.teamId,packet.partner);
            packet.meet=leader==ai.teamId ? packet.soloPoint : peers[0].point;
            if(!SeaSquads::ValidEndpoint(packet.body,packet.meet)
                || !SeaSquads::RallySafe(packet.body,packet.meet)) {
                CancelStage(packet);
                return false;
            }
            if(MapHelpers::SqDist(packet.meet,packet.point)>1.f) {
                packet.readyFrame=-1;
                if(!aiMilitaryMgr.SetGatherPosition(packet.gather,packet.meet)) {
                    CancelStage(packet);
                    return false;
                }
                packet.point=packet.meet;
            }
            int arrived=0;
            const float near=Global::RoleSettings::Sea::SquadGatherRadius;
            for(uint i=0;i<group.ids.length();++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(group.ids[i]);
                if(PacketCombatReady(u) && MapHelpers::SqDist(u.GetPos(ai.frame),packet.meet)<=near*near) ++arrived;
            }
            array<int> none;
            if(int(group.ids.length())<minimum || !PacketTierTwoReady(packet)
                || !RallyConnectedFleet(packet.ids,none,packet.meet)
                || !PacketCapitalCoreReady(packet,group.ids)
                || !SeaMath::FleetPacketGatherReady(arrived,int(group.ids.length()),
                    Global::RoleSettings::Sea::PacketGatherReadyShare)) packet.readyFrame=-1;
            else if(packet.readyFrame<0) packet.readyFrame=ai.frame;
        }
        if(ai.frame-packet.signalFrame>=SECOND) {
            packet.signalFrame=ai.frame;
            AiSendMessage("sea-stage|"+packet.body+"|"+leader+"|"+packet.readyFrame
                +"|"+int(packet.focus.x)+"|"+int(packet.focus.z)+"|"+int(packet.point.x)+"|"+int(packet.point.z));
        }
        if(peers.length()==0) return ai.frame-packet.started<2*SECOND;
        if(packet.readyFrame<0 || ai.frame<packet.readyFrame+2*SECOND) return true;
        for(uint i=0;i<peers.length();++i) {
            Stage@ peer=peers[i];
            if(peer.peer!=leader || peer.ready<0 || ai.frame<peer.ready+2*SECOND
                || MapHelpers::SqDist(peer.point,packet.meet)>4.f) return true;
        }
        return false;
    }
    bool JointSeaActive() {
        if (!Global::RoleSettings::Sea::JointSeaPacket || !SeaLayout::PolicyActive()) return false;
        if(Global::RoleSettings::Sea::SurfaceSkirmish) return Partner(HomeBody(Global::Map::StartPos)) !is null;
        if (jointState==1) return true;
        if (ai.frame-jointFrame<30*SECOND) return false;
        jointFrame=ai.frame;
        const int own=HomeBody(Global::Map::StartPos);
        if (own<0) return false;
        array<Team::Roster::Entry@>@ all=Team::Roster::All();
        string partners="";
        for (uint i=0;all !is null && i<all.length();++i) {
            Team::Roster::Entry@ e=all[i];
            if (e is null || e.teamId==ai.teamId || !e.naval) continue;
            if (HomeBody(e.startPos)==own) partners+=(partners.isEmpty() ? "" : ",")+e.teamId;
        }
        if (!partners.isEmpty()) {
            jointState=1;
            GenericHelpers::LogUtil("[SEA][Joint] allied SEA on body="+own+" teams="+partners
                +": shared fleet strength and packet muster on",1);
        }
        return jointState==1;
    }
    // Every allied (ours included) armed ship on the body, from the shared sea snapshot.
    float AllianceFleetMetal(int body) {
        float metal=0;
        const int count=aiBattle.GetSeaForceCount();
        for (int i=0;i<count;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&1)==0 || (flags&8)!=0 || aiBattle.GetSeaForceBody(i)!=body) continue;
            metal+=aiBattle.GetSeaForceCost(i);
        }
        return metal;
    }
    // Allied armed ships (not ours) at this packet's rally; they count toward its minimum.
    int AlliedHullsAtRally(FleetPacket@ packet) {
        if(Global::RoleSettings::Sea::SurfaceSkirmish) return 0;
        if (packet is null || packet.lightAssault || packet.phase==3 || !JointSeaActive()) return 0;
        const float radius=Global::RoleSettings::Sea::JointSeaPacketRadius;
        int hulls=0;
        const int count=aiBattle.GetSeaForceCount();
        for (int i=0;i<count;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&1)==0 || (flags&8)!=0 || aiBattle.GetSeaForceBody(i)!=packet.body) continue;
            if (ai.GetTeamUnit(aiBattle.GetSeaForceId(i)) !is null) continue;
            if (MapHelpers::SqDist(aiBattle.GetSeaForcePos(i),packet.point)<=radius*radius) ++hulls;
        }
        return hulls;
    }
    void RefreshPacketRally(FleetPacket@ packet) {
        if(packet !is null && packet.partner>=0) return;
        if (packet is null || packet.phase!=0 || packet.lightAssault || packet.gather is null
            || packet.gather.IsDead() || packet.ids.length()==0) return;
        if (packet.defendContactFrame>=0
            && ai.frame-packet.defendContactFrame
                <Global::RoleSettings::Sea::FleetRallyHysteresisSeconds*SECOND) return;
        CCircuitUnit@ anchor=ai.GetTeamUnit(packet.ids[0]);
        if (anchor is null) return;
        const AIFloat3 point=PacketRallyPoint(packet,anchor,packet.body);
        if (point.x<0 || MapHelpers::SqDist(point,packet.point)<=32.0f*32.0f) return;
        if (!aiMilitaryMgr.SetGatherPosition(packet.gather,point)) return;
        packet.point=point;
        aiTerrainMgr.SetLayoutInt("sea.packet.rally."+packet.body+".x",int(point.x));
        aiTerrainMgr.SetLayoutInt("sea.packet.rally."+packet.body+".z",int(point.z));
        RememberPacket(packet);
        GenericHelpers::LogUtil("[SEA][Packet] rally update body="+packet.body
            +" rally="+int(point.x)+","+int(point.z),1);
    }
    void RememberPacket(FleetPacket@ packet,const array<int>& in ids) {
        if (packet is null || packet.lightAssault || packet.point.x<0 || !packet.focusValid) return;
        const string key=""+packet.body;
        PacketDiagnostic@ diagnostic;
        if (!packetDiagnostics.get(key,@diagnostic) || diagnostic is null) {
            @diagnostic=PacketDiagnostic();
            packetDiagnostics.set(key,@diagnostic);
        }
        const bool newFocus=diagnostic.focus.x<0
            || MapHelpers::SqDist(diagnostic.focus,packet.focus)>1.0f;
        diagnostic.body=packet.body; diagnostic.rally=packet.point; diagnostic.focus=packet.focus;
        diagnostic.ids=ids; diagnostic.ships=int(ids.length());
        if (diagnostic.route.length()<2 || newFocus) {
            diagnostic.route.resize(0);
            for (uint i=0;i<ids.length();++i) {
                CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
                if (unit is null) continue;
                array<AIFloat3>@ route=aiBattle.GetTerrainRoute(
                    SeaRR04Combat::RecoveryHome(unit),packet.focus,5,10,1,3,1000000);
                if (route is null || route.length()<2) continue;
                CoverageLanes::NavalOffshoreRoute(route,packet.body,true);
                diagnostic.route=route;
                break;
            }
        }
    }
    void RememberPacket(FleetPacket@ packet) { if (packet !is null) RememberPacket(packet,packet.ids); }
    string PacketDiagnostics() {
        string text="";
        array<string>@ keys=packetDiagnostics.getKeys();
        for (uint i=0;i<keys.length();++i) {
            PacketDiagnostic@ diagnostic;
            if (!packetDiagnostics.get(keys[i],@diagnostic) || diagnostic is null) continue;
            FleetPacket@ packet;
            const bool live=fleetPackets.get(keys[i],@packet) && packet !is null;
            if (live) {
                RememberPacket(packet);
                packetDiagnostics.get(keys[i],@diagnostic);
            }
            AIFloat3 centre(0,0,0); int ships=0;
            for (uint member=0;member<diagnostic.ids.length();++member) {
                CCircuitUnit@ unit=ai.GetTeamUnit(diagnostic.ids[member]);
                if (unit is null) continue;
                centre=centre+unit.GetPos(ai.frame); ++ships;
            }
            if (ships==0) { packetDiagnostics.delete(keys[i]); continue; }
            centre=centre/float(ships);
            if (diagnostic.route.length()>1) {
                const float fraction=AiMax(.05f,AiMin(.80f,
                    Global::RoleSettings::Sea::FleetRallyLaneFraction));
                const AIFloat3 fallback=SeaSquads::RoutePoint(diagnostic.route,fraction);
                AIFloat3 rally=fallback;
                SeaSquads::RallyForBody(diagnostic.body,diagnostic.route,centre,
                    fallback,rally,true);
                diagnostic.rally=rally;
            }
            diagnostic.ships=ships;
            const int state=live && packet.phase<2 ? 0 : 1;
            const int minimum=live ? PacketMinimum(packet) : 1;
            text+=";"+keys[i]+","+state+","+(state==1 ? 5 : 2)+",0,"
                +ships+","+minimum+",0,0,0,0,"
                +int(diagnostic.rally.x)+","+int(diagnostic.rally.z)+",0,0,0,0,"
                +ships+",0,-1,-1,0,"
                +int(diagnostic.focus.x)+","+int(diagnostic.focus.z);
        }
        return text;
    }
    CCircuitUnit@ PacketRallyFactory(FleetPacket@ packet,int body) {
        if(packet is null) return null;
        if(packet.rallyFactory>=0) {
            CCircuitUnit@ held=ai.GetTeamUnit(packet.rallyFactory);
            if(held !is null && held.GetBuildProgress()>=1
                && SeaEconomy::Yard(held.circuitDef)
                && aiBattle.WaterBody(held.GetPos(ai.frame),false)==body)
                return held;
            packet.rallyFactory=-1;
        }
        CCircuitUnit@ home=Factory::primaryT1Shipyard;
        const AIFloat3 from=home is null ? Global::Map::StartPos : home.GetPos(ai.frame);
        const float axisX=packet.focus.x-from.x,axisZ=packet.focus.z-from.z;
        const float axisLength=sqrt(axisX*axisX+axisZ*axisZ);
        if(axisLength<1.0f) return null;
        CCircuitUnit@ forward=null;
        float forwardProgress=Global::RoleSettings::Sea::ForwardMinimumGain;
        for(uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ factory=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if(factory is null || factory is home || factory.GetBuildProgress()<1
                || !SeaEconomy::Yard(factory.circuitDef)
                || aiBattle.WaterBody(factory.GetPos(ai.frame),false)!=body) continue;
            const AIFloat3 at=factory.GetPos(ai.frame);
            const float progress=((at.x-from.x)*axisX+(at.z-from.z)*axisZ)/axisLength;
            if(progress<=forwardProgress) continue;
            forwardProgress=progress;
            @forward=factory;
        }
        if(forward !is null) packet.rallyFactory=forward.id;
        return forward;
    }
    AIFloat3 PacketRallyPoint(FleetPacket@ packet,CCircuitUnit@ unit,int body) {
        const AIFloat3 fallback=unit is null ? Global::Map::StartPos : unit.GetPos(ai.frame);
        if (packet is null || packet.lightAssault || unit is null) return fallback;
        const AIFloat3 goal=packet.focus;
        CCircuitUnit@ forward=PacketRallyFactory(packet,body);
        const AIFloat3 home=forward !is null ? SeaLanes::Mouth(forward)
            : Factory::primaryT1Shipyard !is null
                ? SeaLanes::Mouth(Factory::primaryT1Shipyard)
                : SeaRR04Combat::RecoveryHome(unit);
        if (home.x<0 || !SeaSquads::ValidEndpoint(body,goal)) return fallback;
        const bool rebuild=packet.rallyHome.x<0
            || MapHelpers::SqDist(home,packet.rallyHome)>128.0f*128.0f
            || MapHelpers::SqDist(goal,packet.rallyGoal)>1.0f;
        if (rebuild) {
            packet.rallyRoute=aiBattle.GetTerrainRoute(home,goal,5,10,1,3,1000000);
            packet.rallyHome=home;
            packet.rallyGoal=goal;
            if (packet.rallyRoute.length()<2) return fallback;
            CoverageLanes::NavalOffshoreRoute(packet.rallyRoute,body,true);
            GenericHelpers::LogUtil("[SEA][Packet] route-anchor body="+body
                +" factory="+packet.rallyFactory
                +" home="+int(home.x)+","+int(home.z)
                +" goal="+int(goal.x)+","+int(goal.z)
                +" points="+packet.rallyRoute.length(),1);
        }
        if (packet.rallyRoute.length()<2) return fallback;
        // A safe forward muster survives checkpoint churn. Re-evaluate home
        // fallbacks and route changes so a cleared lane can advance again.
        const float mouth=Global::RoleSettings::Sea::FleetLaneCorridor;
        if (Global::RoleSettings::Sea::SurfaceSkirmish && !rebuild && packet.point.x>=0
            && MapHelpers::SqDist(home,packet.point)>mouth*mouth
            && SeaSquads::RallySafe(body,packet.point)) return packet.point;
        const float fraction=AiMax(.05f,AiMin(.80f,
            Global::RoleSettings::Sea::FleetRallyLaneFraction));
        AIFloat3 point=SeaSquads::RoutePoint(packet.rallyRoute,fraction);
        AIFloat3 checkpointPoint=point;
        const bool safeRally=SeaSquads::RallyForBody(
            body,packet.rallyRoute,unit.GetPos(ai.frame),point,checkpointPoint,true);
        if (!safeRally && SeaSquads::RallySafe(body,home)) checkpointPoint=home;
        point=checkpointPoint;
        if (point.x<0 || point.x>=AiTerrainWidth() || point.z<0 || point.z>=AiTerrainHeight()
            || aiBattle.WaterBody(point,false)!=body || aiBattle.Height(point)>=-8.0f)
            return fallback;
        return point;
    }
    IUnitTask@ PacketGather(FleetPacket@ packet,CCircuitUnit@ unit,const AIFloat3 &in point) {
        if (packet is null || unit is null) return null;
        IUnitTask@ gather=aiMilitaryMgr.EnqueueGather(
            TaskF::Defend(Task::FightType::ATTACK,1.0e9f),point,
            ai.frame+15*60*SECOND);
        if (gather is null) return null;
        AIFloat3 laneGoal=packet.focus;
        bool hasGoal=SeaSquads::ValidEndpoint(packet.body,laneGoal);
        if (!hasGoal && packet.lightAssault) {
            // No dedicated SEA seat: project the opposing start onto this
            // basin once at muster, instead of using ATTACK's base fallback.
            const AIFloat3 enemy=Lanes::NearestEnemyStart(point);
            AIFloat3 land;
            AIFloat3 projected(-1,0,-1);
            SeaLanes::Final(packet.body,enemy,projected,land);
            hasGoal=SeaSquads::ValidEndpoint(packet.body,projected);
            if (hasGoal) laneGoal=projected;
            if (!hasGoal) {
                for (int step=1;step<16 && !hasGoal;++step) {
                    const AIFloat3 projectedStep=enemy+(point-enemy)*(float(step)/16.0f);
                    hasGoal=SeaSquads::ValidEndpoint(packet.body,projectedStep);
                    if (hasGoal) laneGoal=projectedStep;
                }
            }
        }
        if (!hasGoal) {
            GenericHelpers::LogUtil("[SEA][Packet] no valid lane focus body="+packet.body
                +" light="+(packet.lightAssault ? "1" : "0")
                +" rejected="+int(packet.focus.x)+","+int(packet.focus.z),1);
            gather.Abort();
            return null;
        }
        // Only main fleets refresh short legs. Native transit routes the opener
        // to the coast and keeps firing while it advances.
        const AIFloat3 laneFocus=packet.lightAssault ? laneGoal
            : SeaSquads::LaneAdvanceFocus(packet.body,point,laneGoal);
        if (!aiMilitaryMgr.SetGatherFocus(
                gather,laneFocus,Global::RoleSettings::Sea::FleetLaneCorridor)) {
            gather.Abort();
            return null;
        }
        const bool recovery=SeaRR04Combat::ConfigureCasualtyRecovery(unit,gather,
            !packet.lightAssault || !Global::RoleSettings::Sea::LightAssaultNoRetreat) !is null;
        if (packet.lightAssault && Global::RoleSettings::Sea::LightAssaultNoRetreat
            && (!aiMilitaryMgr.SetSquadCombatRetreat(gather,false)
                || !aiMilitaryMgr.SetSquadStaticDefencePolicy(gather,1,0.0f))) {
            gather.Abort(); return null;
        }
        const bool naval=aiMilitaryMgr.SetNavalCombat(gather,point,
            Global::RoleSettings::Sea::FleetLaneCorridor,
            Global::RoleSettings::Sea::AlliedHarborDefenseRadius,true);
        const bool transit=!packet.lightAssault
            || aiMilitaryMgr.SetSquadNavalTransit(gather,true);
        const bool minimum=aiMilitaryMgr.SetSquadMinimumAttackShips(
            gather,PacketMinimum(packet));
        if (!recovery || !naval || !minimum || !transit) {
            gather.Abort();
            GenericHelpers::LogUtil("[SEA][Packet] gather configuration failed unit="+unit.id
                +" recovery="+(recovery?1:0)+" naval="+(naval?1:0)
                +" transit="+(transit?1:0)+" minimum="+(minimum?1:0),1);
            return null;
        }
        return gather;
    }
    IUnitTask@ PacketMilitaryTask(CCircuitUnit@ u) {
        if (u is null || !Global::RoleSettings::Sea::RR04Combat || !PacketHull(u)) return null;
        const int body=aiBattle.WaterBody(u.GetPos(ai.frame),false);
        if (body<0) return null;
        FleetPacket@ packet;
        // The opener and the normal fleet can muster concurrently on the same sea.
        const bool opening=SeaFactories::LightAssaultHull(u.circuitDef);
        const string key=opening ? "opening."+body : ""+body;
        if (fleetPackets.get(key,@packet) && packet !is null) {
            if (PacketRepairing(u)) {
                if (packet.repairingIds.find(u.id)<0)
                    packet.repairingIds.insertLast(u.id);
                const int member=packet.ids.find(u.id);
                if(member>=0) packet.ids.removeAt(uint(member));
                return null;
            }
            const int repaired=packet.repairingIds.find(u.id);
            if(repaired>=0) {
                packet.repairingIds.removeAt(uint(repaired));
                if(packet.ids.find(u.id)<0) packet.ids.insertLast(u.id);
                GenericHelpers::LogUtil("[SEA][Packet] repair re-admit body="+body
                    +" unit="+u.id+" phase="+packet.phase
                    +" ships="+packet.ids.length(),1);
            }
        }
        if (!fleetPackets.get(key,@packet) || packet is null) {
            @packet=FleetPacket(); packet.body=body; packet.started=ai.frame;
            packet.lightAssault=opening;
            packet.focusValid=PacketAttackFocus(body,u.GetPos(ai.frame),packet.focus,packet.lightAssault);
            if (!packet.focusValid) {
                GenericHelpers::LogUtil("[SEA][Packet] no connected enemy-water focus body="
                    +body+" unit="+u.id,1);
                packet.focus=AIFloat3(-1,0,-1);
            } else {
                GenericHelpers::LogUtil("[SEA][Packet] strategic focus body="+body
                    +" unit="+u.id+" goal="+int(packet.focus.x)+","+int(packet.focus.z),1);
            }
            packet.point=PacketRallyPoint(packet,u,body);
            RememberPacket(packet);
            if (!packet.lightAssault) {
                aiTerrainMgr.SetLayoutInt("sea.packet.rally."+body+".x",int(packet.point.x));
                aiTerrainMgr.SetLayoutInt("sea.packet.rally."+body+".z",int(packet.point.z));
            }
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
        if (packet.ids.find(u.id)<0) {
            if (!PacketAcceptsUnit(packet,u)) return null;
            packet.ids.insertLast(u.id);
        }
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
        IUnitTask@ expansionEscort=SeaExpansion::MilitaryTask(u);
        if (expansionEscort !is null) return expansionEscort;
        if (Active() && Global::RoleSettings::Sea::RR04Combat
            && Global::RoleSettings::Sea::NativeSurfaceMetalWaves) {
            IUnitTask@ wave=SeaNativeWaves::MilitaryTask(u);
            if (wave !is null) return wave;
        }
        if (Active() && Global::RoleSettings::Sea::RR04Combat
            && !Global::RoleSettings::Sea::NativeSurfaceMetalWaves) {
            IUnitTask@ packet=PacketMilitaryTask(u);
            if (packet !is null) return packet;
        }
        if (Active() && Global::RoleSettings::Sea::RR04Combat)
            return SeaRR04Combat::MakeTask(u);
        if (Global::RoleSettings::Sea::NativeSurfaceMetalWaves
            && !Global::RoleSettings::Sea::RR04Combat) {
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
        uint escaping=0;
        IUnitTask@ task;
        array<int> ids;
        AIFloat3 centre(-1,0,-1);
    }
    void PrunePacket(FleetPacket@ packet) {
        if (packet is null) return;
        for (int i=int(packet.ids.length())-1;i>=0;--i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
            if (unit is null || !PacketHull(unit)) {
                if(packet.repairingIds.find(packet.ids[i])>=0)
                    packet.repairingIds.removeAt(uint(packet.repairingIds.find(packet.ids[i])));
                packet.ids.removeAt(uint(i));
                continue;
            }
            if (PacketRepairing(unit)) {
                if(packet.repairingIds.find(unit.id)<0)
                    packet.repairingIds.insertLast(unit.id);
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
    bool PacketNeedsGrowth(FleetPacket@ packet) {
        if (packet is null || packet.phase!=0 || packet.lightAssault) return false;
        return int(packet.ids.length())<PacketAdmissionTarget(packet)
            || !PacketTierTwoReady(packet) || !PacketCapitalCoreReady(packet);
    }
    bool PacketAcceptsUnit(FleetPacket@ packet,CCircuitUnit@ unit) {
        if (packet is null || unit is null || !PacketCombatReady(unit)) return false;
        if (packet.lightAssault!=SeaFactories::LightAssaultHull(unit.circuitDef)) return false;
        // Later Skaters/Herrings are fleet AA, not three-boat scout reinforcements.
        // They are always admitted to the active main packet even after its
        // numeric wave floor has been reached.
        if (FleetT1AAUnit(unit)) return true;
        if (int(packet.ids.length())<PacketAdmissionTarget(packet)) return true;
        if (!PacketTierTwoReady(packet) && TierTwoFrontlineHull(unit.circuitDef)) return true;
        if (PacketCapitalCoreReady(packet)) return false;
        int cruisers=0,battleships=0,missiles=0;
        for (uint i=0;i<packet.ids.length();++i) {
            CCircuitUnit@ member=ai.GetTeamUnit(packet.ids[i]);
            if (member is null || !PacketCombatReady(member)) continue;
            const string name=member.circuitDef.GetName();
            if (name=="armcrus" || name=="corcrus" || name=="leganavycruiser") ++cruisers;
            if (name=="armbats" || name=="corbats" || name=="leganavybattleship") ++battleships;
            if (name=="armmship" || name=="cormship" || name=="leganavymissileship") ++missiles;
        }
        const string incoming=unit.circuitDef.GetName();
        if (incoming=="armcrus" || incoming=="corcrus" || incoming=="leganavycruiser")
            return cruisers<Global::RoleSettings::Sea::T2PacketRequiredCruisers;
        if (incoming=="armbats" || incoming=="corbats" || incoming=="leganavybattleship")
            return battleships<Global::RoleSettings::Sea::T2PacketRequiredBattleships;
        if (incoming=="armmship" || incoming=="cormship" || incoming=="leganavymissileship")
            return missiles<Global::RoleSettings::Sea::T2PacketRequiredMissileShips;
        return false;
    }
    bool PacketT1ScreenCoreReady(const array<int>& in ids) {
        int frigates=0,destroyers=0,aa=0;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (!PacketCombatReady(unit)) continue;
            const string name=unit.circuitDef.GetName();
            if (name=="armpship" || name=="corpship" || name=="legnavyfrigate") ++frigates;
            if (name=="armroy" || name=="corroy" || name=="legnavydestro") ++destroyers;
            if (name=="armpt" || name=="corpt" || name=="legnavyaaship") ++aa;
        }
        if (frigates==0) return true;
        const int requiredAA=AiMax(1,(frigates+1)/2);
        if (aa<requiredAA) return false;
        const int per=AiMax(1,Global::RoleSettings::Sea::RR04FrigatesPerDestroyer);
        return frigates<per || destroyers>=frigates/per;
    }
    float PacketExpectedMetal(FleetPacket@ packet) {
        float metal=0.0f;
        if (packet is null) return metal;
        for (uint i=0;i<packet.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
            if (PacketHull(unit)) metal+=unit.circuitDef.costM;
        }
        return metal;
    }
    bool PacketStagingExpired(FleetPacket@ packet) {
        return packet !is null && !packet.lightAssault && packet.phase==0
            && ai.frame-packet.started
                >=AiMax(1,Global::RoleSettings::Sea::PacketStagingMaxSeconds)*SECOND;
    }
    bool PacketConnectedCore(FleetPacket@ packet,array<int>& out ids) {
        ids.resize(0);
        if (packet is null || packet.gather is null || packet.gather.IsDead()) return false;
        const float gatherRadius=Global::RoleSettings::Sea::SquadGatherRadius;
        array<CCircuitUnit@>@ units=packet.gather.GetUnits();
        for (uint i=0;i<units.length();++i) {
            CCircuitUnit@ unit=units[i];
            if (!PacketCombatReady(unit)
                || MapHelpers::SqDist(unit.GetPos(ai.frame),packet.point)
                    >gatherRadius*gatherRadius) continue;
            ids.insertLast(unit.id);
        }
        const int minimum=AiMax(5,Global::RoleSettings::Sea::SquadMinShips);
        while (ids.length()>=uint(minimum)) {
            array<int> none;
            if (RallyConnectedFleet(ids,none,packet.point)) break;
            int furthest=-1; float distance=-1.0f;
            for (uint i=0;i<ids.length();++i) {
                CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
                if (unit is null) continue;
                const float candidate=MapHelpers::SqDist(unit.GetPos(ai.frame),packet.point);
                if (candidate>distance) { distance=candidate; furthest=int(i); }
            }
            if (furthest<0) return false;
            ids.removeAt(uint(furthest));
        }
        if (ids.length()<uint(minimum) || !PacketT1ScreenCoreReady(ids)) return false;
        const float expected=PacketExpectedMetal(packet);
        const float ready=PacketFleetMetal(ids);
        return SeaMath::FleetPacketMetalReady(
            ready,expected,Global::RoleSettings::Sea::PacketStagingMetalShare);
    }
    void ClaimNormalPacket(FleetPacket@ packet) {
        if (packet is null || packet.lightAssault || packet.phase!=0
            || packet.gather is null || packet.gather.IsDead()
            || !PacketNeedsGrowth(packet)) return;
        bool changed=false;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!PacketAcceptsUnit(packet,unit) || packet.ids.find(unit.id)>=0
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=packet.body
                || unit.task is null || unit.task is packet.gather
                || unit.task.GetType()==int(Task::Type::PLAYER)
                || unit.task.GetType()==int(Task::Type::RETREAT)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            const bool defending=fighter !is null
                && fighter.GetFightType()==int(Task::FightType::DEFEND);
            const bool rearming=waveRearmUnits.exists(""+unit.id)
                || harborDefenseUnits.exists(""+unit.id);
            if (!defending && !rearming && !FleetT1AAUnit(unit)) continue;
            packet.ids.insertLast(unit.id);
            changed=true;
        }
        if (changed) TransferPacketUnits(packet,packet.gather);
    }
    void CaptureNativeSurfacePackets() {
        if (Global::RoleSettings::Sea::NativeSurfaceMetalWaves) return;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!MainFleetUnit(unit) || unit is null || unit.task is null
                || PacketTask(unit.task) || unit.task.IsExternalControlled()
                || harborDefenseActive.exists(""+unit.id)
                || unit.task.GetType()==int(Task::Type::PLAYER)
                || unit.task.GetType()==int(Task::Type::RETREAT)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null
                || fighter.GetFightType()!=int(Task::FightType::DEFEND)) continue;
            IUnitTask@ gather=PacketMilitaryTask(unit);
            if (gather !is null && gather !is unit.task
                && !aiMilitaryMgr.TransferUnit(unit,gather)) {
                GenericHelpers::LogUtil("[SEA][Packet] capture failed unit="+unit.id,1);
            }
        }
    }
    void CaptureHarborRebuildPackets() {
        dictionary regrouped;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!MainFleetUnit(unit) || unit.task is null
                || !harborDefenseUnits.exists(""+unit.id)
                || harborDefenseActive.exists(""+unit.id)
                || PacketTask(unit.task)
                || unit.task.GetType()==int(Task::Type::PLAYER)
                || unit.task.GetType()==int(Task::Type::RETREAT)
                || unit.task.IsExternalControlled()) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null
                || fighter.GetFightType()!=int(Task::FightType::ATTACK)) continue;
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            const string key=""+body;
            if (body>=0 && !regrouped.exists(key)) {
                regrouped.set(key,true);
                GenericHelpers::LogUtil("[SEA][MainFleet] harbor-defense regroup body="
                    +body+" ships="+unit.task.GetUnits().length()
                    +" floor="+aiTerrainMgr.GetLayoutInt("sea.packet.rebuildShips."+body,0),1);
            }
            IUnitTask@ gather=PacketMilitaryTask(unit);
            if (gather !is null && gather !is unit.task
                && !aiMilitaryMgr.TransferUnit(unit,gather)) {
                GenericHelpers::LogUtil("[SEA][Packet] rebuild capture failed unit="
                    +unit.id,1);
            }
        }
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
    bool RallyConnectedFleet(const array<int>& in ids,const array<int>& in neighbours,
        const AIFloat3 &in rally) {
        if(rally.x<0) return false;
        array<AIFloat3> required,anchors;
        for(uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if(!PacketCombatReady(unit)) continue;
            required.insertLast(unit.GetPos(ai.frame));
        }
        for(uint i=0;i<neighbours.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(neighbours[i]);
            if(PacketCombatReady(unit)) anchors.insertLast(unit.GetPos(ai.frame));
        }
        if(required.length()==0) return false;
        const float radius=Global::RoleSettings::Sea::SquadReleaseCohesionRadius;
        array<bool> connected(required.length(),false);
        for(uint i=0;i<required.length();++i)
            if(MapHelpers::SqDist(required[i],rally)<=radius*radius)
                connected[i]=true;
        bool seeded=false;
        for(uint i=0;i<required.length();++i) if(connected[i]) seeded=true;
        for(uint i=0;i<anchors.length() && !seeded;++i) {
            if(MapHelpers::SqDist(anchors[i],rally)>radius*radius) continue;
            for(uint j=0;j<required.length();++j)
                if(MapHelpers::SqDist(required[j],anchors[i])<=radius*radius) {
                    connected[j]=true; seeded=true;
                }
        }
        if(!seeded) {
            if (LOG_LEVEL>=2) {
                float nearest=1.0e30f,furthest=0;
                for (uint i=0;i<required.length();++i) {
                    const float distance=sqrt(MapHelpers::SqDist(required[i],rally));
                    nearest=AiMin(nearest,distance); furthest=AiMax(furthest,distance);
                }
                GenericHelpers::LogUtil("[SEA][PacketRally] no seed ships="
                    +required.length()+" radius="+int(radius)
                    +" nearest="+int(nearest)+" furthest="+int(furthest),2);
            }
            return false;
        }
        bool changed=true;
        while(changed) {
            changed=false;
            for(uint i=0;i<required.length();++i) {
                if(!connected[i]) continue;
                for(uint j=0;j<required.length();++j) {
                    if(connected[j] || MapHelpers::SqDist(
                        required[i],required[j])>radius*radius) continue;
                    connected[j]=true; changed=true;
                }
            }
        }
        for(uint i=0;i<connected.length();++i) if(!connected[i]) {
            if (LOG_LEVEL>=2) {
                int joined=0;
                for (uint j=0;j<connected.length();++j) if (connected[j]) ++joined;
                GenericHelpers::LogUtil("[SEA][PacketRally] split ships="
                    +required.length()+" connected="+joined+" radius="+int(radius),2);
            }
            return false;
        }
        return true;
    }
    void PacketGroupForTask(IUnitTask@ task,int body,PacketGroup@ group) {
        @group.task=task; group.ids.resize(0); group.centre=AIFloat3(0,0,0);
        group.escaping=0;
        if (task is null || task.IsDead()) return;
        array<CCircuitUnit@>@ units=task.GetUnits();
        for (uint i=0;i<units.length();++i) {
            CCircuitUnit@ unit=units[i];
            if (unit is null || (!PacketHull(unit) && !LightAssaultUnit(unit.id))
                || aiBattle.WaterBody(unit.GetPos(ai.frame),false)!=body
                || PacketRepairing(unit)) continue;
            group.ids.insertLast(unit.id);
            if (Global::RoleSettings::Sea::SurfaceSkirmish && unit.SurfaceEscaping())
                ++group.escaping;
            group.centre+=unit.GetPos(ai.frame);
        }
        if (group.ids.length()>0) group.centre=group.centre/float(group.ids.length());
    }
    PacketGroup@ LargestNativeGroup(FleetPacket@ packet) {
        PacketGroup@ best=null;
        array<IUnitTask@> seen;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!PacketHull(unit) || ScoutBoat(unit)
                || unit.task is null || unit.task is packet.gather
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
            bool admitted=false;
            for (uint member=0;member<candidate.ids.length();++member)
                if (mainFleetUnits.exists(""+candidate.ids[member])) { admitted=true; break; }
            if (!admitted && candidate.ids.length()<uint(PacketMinimum(packet))) continue;
            if (best is null || candidate.ids.length()>best.ids.length())
                @best=candidate;
        }
        return best;
    }
    bool TransferPacketUnits(FleetPacket@ packet,IUnitTask@ target) {
        if (packet is null || target is null || target.IsDead()) return false;
        return TransferPacketUnits(packet.ids,target);
    }
    bool TransferPacketUnits(const array<int>& in ids,IUnitTask@ target) {
        if (target is null || target.IsDead()) return false;
        bool all=true;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (unit is null || unit.task is target) continue;
            if (!aiMilitaryMgr.TransferUnit(unit,target)) all=false;
        }
        return all;
    }
    bool CanProbe(float own,float enemy) {
        return own*Global::RoleSettings::Sea::SurfaceProbeRatio>=enemy;
    }
    float SurfaceDangerReach(const CCircuitDef@ d) {
        if (d is null) return Global::RoleSettings::Sea::SurfaceUnknownReach;
        return AiMax(d.GetMaxRange(1),d.GetMaxRange(2));
    }
    bool LocalBattleMetal(const PacketGroup@ group,int body,float &out own,float &out enemy,
        AIFloat3 &out centre) {
        own=0; enemy=0;
        centre=AIFloat3(-1,0,-1);
        if (group is null || group.ids.length()==0 || body<0) return false;
        const int contacts=SeaOperations::CaptureContacts();
        const bool surface=Global::RoleSettings::Sea::SurfaceSkirmish;
        array<AIFloat3> positions;
        AIFloat3 exposed(-1,0,-1);
        int anchor=-1; float nearest=1.0e30f;
        for (int i=0;i<contacts;++i) {
            const int flags=SeaOperations::contactSnapshot[i].flags;
            if ((flags&(1|8|128))!=0 || SeaOperations::contactSnapshot[i].body!=body) continue;
            const int defId=SeaOperations::contactSnapshot[i].definitionId;
            const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
            const bool armed=d !is null && d.GetBuildSpeed()<=0 && !d.IsAbleToFly()
                && (d.HasSurfToLand() || d.HasSubToLand()
                    || d.HasSurfToWater() || d.HasSubToWater());
            if (!armed && (flags&16)==0) continue;
            // Snapshot once per decision, not once per enemy. A retreating
            // hull cannot trigger another withdrawal while excluded from own metal.
            if (positions.length()==0) {
                for (uint member=0;member<group.ids.length();++member) {
                    CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[member]);
                    if (unit is null || (surface && unit.SurfaceEscaping())) continue;
                    positions.insertLast(unit.GetPos(ai.frame));
                }
                if (positions.length()==0) return false;
            }
            // Radar coverage is not firing range. Test each contact's reach
            // before ranking so a short-range picket cannot mask artillery.
            const float reach=surface ? SurfaceDangerReach(d) : 0;
            for (uint member=0;member<positions.length();++member) {
                const float distance=MapHelpers::SqDist(
                    positions[member],SeaOperations::contactSnapshot[i].position);
                if (surface && distance>reach*reach) continue;
                if (distance<nearest) { nearest=distance; anchor=i; exposed=positions[member]; }
            }
        }
        const float radius=surface ? Global::RoleSettings::Sea::TaskForceRadius
            : Global::RoleSettings::Sea::FleetScreenRadius;
        if (anchor<0 || nearest>radius*radius) return false;
        centre=SeaOperations::contactSnapshot[anchor].position;
        // Centre support on the threatened hull so its immediate screen
        // behind it counts even at the outer edge of enemy range.
        const float support=surface ? AiMin(radius,Global::RoleSettings::Sea::SquadGatherRadius) : radius;
        const AIFloat3 supportPoint=surface ? exposed : centre;
        for (uint member=0;member<group.ids.length();++member) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[member]);
            if (PacketCombatReady(unit)
                && MapHelpers::SqDist(unit.GetPos(ai.frame),supportPoint)<=support*support)
                own+=unit.circuitDef.costM*(surface ? 1.0f : unit.GetHealthPercent());
        }
        Strike@ strike=surface ? Partner(body) : null;
        for (int i=0;i<contacts;++i) {
            const int flags=SeaOperations::contactSnapshot[i].flags;
            if(surface && (flags&1)!=0 && (flags&(2|8))==0
                && SeaOperations::contactSnapshot[i].body==body
                && MapHelpers::SqDist(supportPoint,SeaOperations::contactSnapshot[i].position)<=support*support) {
                const int id=SeaOperations::contactSnapshot[i].id;
                CCircuitUnit@ hull=ai.GetTeamUnit(id);
                if(hull !is null) {
                    if(group.ids.find(id)<0 && PacketCombatReady(hull))
                        own+=hull.circuitDef.costM;
                } else if(strike !is null) {
                    Crew@ crew;
                    if(strike.crews.get(""+ai.GetFriendlyUnitTeam(id),@crew) && crew.complete
                        && ai.frame-crew.stamp<=4*SECOND && crew.ids.exists(""+id))
                        own+=SeaOperations::contactSnapshot[i].cost;
                }
                continue;
            }
            if ((flags&(1|8|128))!=0 || SeaOperations::contactSnapshot[i].body!=body
                || MapHelpers::SqDist(centre,SeaOperations::contactSnapshot[i].position)>radius*radius) continue;
            const int defId=SeaOperations::contactSnapshot[i].definitionId;
            const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
            const bool armed=d !is null && d.GetBuildSpeed()<=0 && !d.IsAbleToFly()
                && (d.HasSurfToLand() || d.HasSubToLand()
                    || d.HasSurfToWater() || d.HasSubToWater());
            if (surface) {
                const float reach=SurfaceDangerReach(d)+Global::RoleSettings::Sea::SquadReleaseCohesionRadius;
                if (MapHelpers::SqDist(exposed,SeaOperations::contactSnapshot[i].position)>reach*reach) continue;
            }
            if (armed) enemy+=SeaOperations::contactSnapshot[i].cost;
            else if ((flags&16)!=0) enemy+=Global::RoleSettings::Sea::UnknownSubContactMetal;
        }
        return true;
    }
    float PacketFleetMetal(const array<int> &in ids) {
        float metal=0;
        for (uint i=0;i<ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
            if (PacketCombatReady(unit))
                metal+=unit.circuitDef.costM*unit.GetHealthPercent();
        }
        return metal;
    }
    bool NativeJointEligible(bool lightAssault,const AIFloat3 &in centre,
        const AIFloat3 &in ownGoal) {
        if (!lightAssault) return true;
        const float commitRadius=Global::RoleSettings::Sea::TaskForceRadius;
        return ownGoal.x>=0 && MapHelpers::SqDist(centre,ownGoal)
            <=commitRadius*commitRadius;
    }
    bool LocalEnemyInRange(int body,const PacketGroup@ group) {
        if (group is null || group.ids.length()==0 || body<0) return false;
        const int contacts=SeaOperations::CaptureContacts();
        for (int i=0;i<contacts;++i) {
            const int flags=SeaOperations::contactSnapshot[i].flags;
            if ((flags&(1|8|128))!=0 || SeaOperations::contactSnapshot[i].body!=body) continue;
            const int targetDefId=SeaOperations::contactSnapshot[i].definitionId;
            const CCircuitDef@ targetDef=targetDefId>=0 ? ai.GetCircuitDef(targetDefId) : null;
            if (targetDef is null || targetDef.GetBuildSpeed()>0 || targetDef.IsAbleToFly())
                continue;
            const bool submerged=(flags&2)!=0;
            const AIFloat3 target=SeaOperations::contactSnapshot[i].position;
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
    bool HarborThreat(const PacketGroup@ group,int body,bool &out homeThreat) {
        homeThreat=false;
        if (group is null || group.ids.length()==0 || body<0) return false;
        CCircuitUnit@ anchor=null;
        for (uint i=0;i<group.ids.length() && anchor is null;++i)
            @anchor=ai.GetTeamUnit(group.ids[i]);
        if (anchor is null) return false;
        const AIFloat3 home=SeaRR04Combat::RecoveryHome(anchor);
        const float homeRadius=Global::RoleSettings::Sea::AlliedHarborDefenseRadius;
        const float localRadius=Global::RoleSettings::Sea::TaskForceRadius;
        bool nearHome=false;
        bool defenseAssigned=false;
        for (uint i=0;i<group.ids.length() && !nearHome;++i) {
            CCircuitUnit@ own=ai.GetTeamUnit(group.ids[i]);
            if (own !is null
                && MapHelpers::SqDist(own.GetPos(ai.frame),home)<=homeRadius*homeRadius)
                nearHome=true;
        }
        for (uint i=0;i<group.ids.length() && !defenseAssigned;++i)
            defenseAssigned=harborDefenseUnits.exists(""+group.ids[i]);
        const int contacts=SeaOperations::CaptureContacts();
        for (int i=0;i<contacts;++i) {
            const int flags=SeaOperations::contactSnapshot[i].flags;
            if ((flags&(1|8|128))!=0 || SeaOperations::contactSnapshot[i].body!=body) continue;
            const int targetDefId=SeaOperations::contactSnapshot[i].definitionId;
            const CCircuitDef@ targetDef=targetDefId>=0 ? ai.GetCircuitDef(targetDefId) : null;
            if (targetDef is null || targetDef.GetBuildSpeed()>0 || targetDef.IsAbleToFly())
                continue;
            const AIFloat3 target=SeaOperations::contactSnapshot[i].position;
            if (SeaMath::HarborDefenseThreat(
                    nearHome,defenseAssigned,MapHelpers::SqDist(target,home),homeRadius)) {
                homeThreat=true;
                return true;
            }
            for (uint member=0;member<group.ids.length();++member) {
                CCircuitUnit@ own=ai.GetTeamUnit(group.ids[member]);
                if (own !is null
                    && MapHelpers::SqDist(own.GetPos(ai.frame),target)<=localRadius*localRadius)
                    return true;
            }
        }
        return false;
    }
    bool HarborThreat(const PacketGroup@ group,int body) {
        bool homeThreat=false;
        return HarborThreat(group,body,homeThreat);
    }
    float FleetAverageHealth(const PacketGroup@ group,int body,bool contact,
        const AIFloat3 &in combatCentre,int &out localMembers,int &out totalMembers) {
        localMembers=0; totalMembers=group is null ? 0 : int(group.ids.length());
        if (group is null || group.ids.length()==0) return 1.0f;
        AIFloat3 anchor=combatCentre;
        if (!contact) {
            AIFloat3 goal(-1,0,-1);
            if (SeaSquads::AssignedGoalForBody(body,goal)) {
                float nearest=1.0e30f;
                for (uint i=0;i<group.ids.length();++i) {
                    CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
                    if (unit is null) continue;
                    const float distance=MapHelpers::SqDist(unit.GetPos(ai.frame),goal);
                    if (distance<nearest) { nearest=distance; anchor=unit.GetPos(ai.frame); }
                }
            } else {
                anchor=group.centre;
            }
        }
        const float radius=Global::RoleSettings::Sea::FleetScreenRadius;
        float health=0.0f; int live=0;
        for (uint i=0;i<group.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
            if (unit is null || anchor.x<0 || !SeaMath::FleetHealthLocalMember(
                    MapHelpers::SqDist(unit.GetPos(ai.frame),anchor),radius)) continue;
            health+=AiMax(0.0f,AiMin(1.0f,unit.GetHealthPercent()));
            ++live;
        }
        localMembers=live;
        return live>0 ? health/float(live) : 1.0f;
    }
    bool FleetHealthFallback(int body,float average,int localMembers,int totalMembers,
        const AIFloat3 &in fleetPoint) {
        const string key=""+body;
        const bool active=fleetHealthFallback.exists(key);
        const bool fallback=SeaMath::FleetHealthFallback(active,average,
            Global::RoleSettings::Sea::FleetAverageHealthFallback,
            Global::RoleSettings::Sea::FleetAverageHealthResume);
        if (fallback && !active) {
            fleetHealthFallback.set(key,true);
            const AIFloat3 rally=FleetLaneRally(body,fleetPoint,AIFloat3(-1,0,-1));
            GenericHelpers::LogUtil("[SEA][FleetHealth] fallback body="+body
                +" average="+int(average*100.0f)
                +" enter="+int(Global::RoleSettings::Sea::FleetAverageHealthFallback*100.0f)
                +" local="+localMembers+"/"+totalMembers
                +" rally="+int(rally.x)+","+int(rally.z),1);
        } else if (!fallback && active) {
            fleetHealthFallback.delete(key);
            GenericHelpers::LogUtil("[SEA][FleetHealth] resume body="+body
                +" average="+int(average*100.0f)
                +" local="+localMembers+"/"+totalMembers
                +" clear="+int(Global::RoleSettings::Sea::FleetAverageHealthResume*100.0f),1);
        }
        return fallback;
    }
    AIFloat3 FleetLaneRally(int body,const AIFloat3 &in fleetPoint,
        const AIFloat3 &in fallback) {
        const int x=aiTerrainMgr.GetLayoutInt("sea.packet.rally."+body+".x",-1);
        const int z=aiTerrainMgr.GetLayoutInt("sea.packet.rally."+body+".z",-1);
        if (x<0 || z<0 || x>=AiTerrainWidth() || z>=AiTerrainHeight()
            || aiBattle.WaterBody(AIFloat3(float(x),0,float(z)),false)!=body)
            return fallback;
        AIFloat3 point(float(x),0,float(z));
        FleetPacket@ packet;
        if (!fleetPackets.get(""+body,@packet) || packet is null) return point;
        AIFloat3 home=Global::Map::StartPos;
        for (uint i=0;i<packet.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
            if (unit !is null) { home=SeaRR04Combat::RecoveryHome(unit); break; }
        }
        array<AIFloat3>@ route=aiBattle.GetTerrainRoute(home,packet.focus,5,10,1,3,1000000);
        if (route is null || route.length()<2 || !packet.focusValid) return point;
        CoverageLanes::NavalOffshoreRoute(route,body,true);
        AIFloat3 checkpointPoint=point;
        SeaSquads::RallyForBody(body,route,fleetPoint,point,checkpointPoint);
        return checkpointPoint;
    }
    bool LegionFrigateHoverUnsafe(const PacketGroup@ group,int body,int &out frigates,
        int &out scouts,int &out destroyers) {
        frigates=0; scouts=0; destroyers=0;
        if (group is null || body<0) return false;
        array<int> frigateIds;
        for (uint i=0;i<group.ids.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(group.ids[i]);
            if (unit is null || unit.circuitDef.GetName()!="legnavyfrigate") continue;
            ++frigates; frigateIds.insertLast(unit.id);
        }
        if (frigates==0) return false;
        bool hover=false;
        const int contacts=SeaOperations::CaptureContacts();
        for (int contact=0;contact<contacts && !hover;++contact) {
            const int flags=SeaOperations::contactSnapshot[contact].flags;
            if ((flags&(1|8|512))!=512 || SeaOperations::contactSnapshot[contact].body!=body) continue;
            const int definitionId=SeaOperations::contactSnapshot[contact].definitionId;
            const CCircuitDef@ definition=definitionId>=0
                ? ai.GetCircuitDef(definitionId) : null;
            if (definition is null || !definition.HasSurfToLand()) continue;
            const float reach=definition.GetMaxRange(1)
                +Global::RoleSettings::Sea::HoverEvadeMargin;
            const AIFloat3 enemy=SeaOperations::contactSnapshot[contact].position;
            for (uint f=0;f<frigateIds.length();++f) {
                CCircuitUnit@ frigate=ai.GetTeamUnit(frigateIds[f]);
                if (frigate !is null
                    && MapHelpers::SqDist(frigate.GetPos(ai.frame),enemy)<=reach*reach) {
                    hover=true; break;
                }
            }
        }
        if (!hover) return false;
        const float radius=Global::RoleSettings::Sea::FrigateDestroyerScreenRadius;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ support=ai.GetTeamUnit(owned[i]);
            if (support is null || support.GetBuildProgress()<1
                || aiBattle.WaterBody(support.GetPos(ai.frame),false)!=body) continue;
            const string name=support.circuitDef.GetName();
            if (name!="legnavyscout" && name!="legnavydestro") continue;
            bool nearby=false;
            for (uint f=0;f<frigateIds.length();++f) {
                CCircuitUnit@ frigate=ai.GetTeamUnit(frigateIds[f]);
                if (frigate !is null
                    && MapHelpers::SqDist(support.GetPos(ai.frame),frigate.GetPos(ai.frame))
                        <=radius*radius) { nearby=true; break; }
            }
            if (!nearby) continue;
            if (name=="legnavydestro") ++destroyers;
            else ++scouts;
        }
        return !SeaMath::LegionFrigateHoverCovered(frigates,scouts,destroyers,
            Global::RoleSettings::Sea::LegionFrigateHoverScoutsPerShip);
    }
    void LegionHoverState(int body,bool unsafe,int frigates,int scouts,int destroyers) {
        const string key=""+body;
        if (unsafe && !legionHoverHold.exists(key)) {
            legionHoverHold.set(key,true);
            GenericHelpers::LogUtil("[SEA][LegionHover] hold body="+body
                +" frigates="+frigates+" scouts="+scouts+" destroyers="+destroyers,1);
        } else if (!unsafe && legionHoverHold.exists(key)) {
            legionHoverHold.delete(key);
            GenericHelpers::LogUtil("[SEA][LegionHover] clear body="+body
                +" frigates="+frigates+" scouts="+scouts+" destroyers="+destroyers,1);
        }
    }
    void AuthorizeNativeSurfaceAttacks() {
        if (!Global::RoleSettings::Sea::NativeSurfaceCombat
            || !Global::RoleSettings::Sea::RR04Combat) return;
        array<IUnitTask@> checked;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!(MainFleetUnit(unit) || LightAssaultUnit(unit.id)) || unit.task is null
                || PacketTask(unit.task)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null) continue;
            const bool mainAttack=MainFleetUnit(unit)
                && fighter.GetFightType()==int(Task::FightType::ATTACK);
            const bool emergencyAttack=harborDefenseUnits.exists(""+unit.id)
                && fighter.GetFightType()==int(Task::FightType::ATTACK);
            if (fighter.GetFightType()!=int(Task::FightType::DEFEND)
                && !emergencyAttack && !mainAttack) continue;
            bool duplicate=false;
            for (uint j=0;j<checked.length();++j)
                if (checked[j] is unit.task) { duplicate=true; break; }
            if (duplicate) continue;
            checked.insertLast(unit.task);
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            PacketGroup@ group=PacketGroup();
            PacketGroupForTask(unit.task,body,group);
            if(mainAttack && Global::RoleSettings::Sea::SurfaceSkirmish) ReportStrike(body);
            float own=0,enemy=0; AIFloat3 combatCentre(-1,0,-1);
            bool contact=LocalBattleMetal(group,body,own,enemy,combatCentre);
            if(Global::RoleSettings::Sea::SurfaceSkirmish && !LightAssaultUnit(unit.id)
                && contact && !CanProbe(own,enemy)) {
                if (!mainAttack) aiMilitaryMgr.SetSquadAttackPermission(unit.task,false);
                const bool escaping=unit.SurfaceEscaping();
                if(aiMilitaryMgr.WithdrawSurface(unit.task,combatCentre) && !escaping)
                    GenericHelpers::LogUtil("[SEA][Surface] withdraw active own="+int(own)+" enemy="+int(enemy),1);
                // Native withdrawal is radius-limited. Keep the rear on the
                // original lane when only the leading edge made contact.
                const float radius=Global::RoleSettings::Sea::TaskForceRadius;
                if (!mainAttack || MapHelpers::SqDist(group.centre,combatCentre)<=radius*radius) continue;
                contact=false;
            }
            // Losing sight of the attacker must not relaunch a withdrawing task.
            // Use live hull locks, not a second timer or the representative's state.
            if (group.escaping>0 && group.escaping==group.ids.length() && !LightAssaultUnit(unit.id)) {
                aiMilitaryMgr.SetSquadAttackPermission(unit.task,false);
                continue;
            }
            const float fleetMetal=PacketFleetMetal(group.ids);
            AIFloat3 goal(-1,0,-1);
            const bool assigned=SeaSquads::AssignedGoalForBody(body,goal);
            if (!assigned) goal=group.centre;
            const bool coordinated=SeaSquads::ObserveNativeFleet(
                body,group.centre,goal,
                fleetMetal,fleetMetal,group.ids.length(),true,
                NativeJointEligible(LightAssaultUnit(unit.id),group.centre,goal),group.ids);
            if (body<0 || group.ids.length()==0) continue;
            AIFloat3 jointGoal(-1,0,-1); int jointTeam=-1;
            const bool joint=coordinated
                && SeaSquads::NativeJointGoal(body,jointGoal,jointTeam);
            const bool jointFocus=joint && !mainAttack;
            if ((jointFocus || assigned) && !(Global::RoleSettings::Sea::SurfaceSkirmish && contact)) {
                const AIFloat3 laneFocus=jointFocus ? jointGoal
                    : Global::RoleSettings::Sea::SurfaceSkirmish && mainAttack
                        && SeaSquads::ValidEndpoint(body,goal) ? goal
                    : SeaSquads::LaneAdvanceFocus(body,group.centre,goal);
                aiMilitaryMgr.SetGatherFocus(unit.task,laneFocus,
                    jointFocus ? Global::RoleSettings::Sea::TaskForceRadius
                        : Global::RoleSettings::Sea::FleetLaneCorridor);
            }
            bool homeThreat=false;
            const bool harborThreat=HarborThreat(group,body,homeThreat);
            const bool emergencyRally=LightAssaultUnit(unit.id)
                && lightAssaultDefense.exists(""+unit.id);
            if (emergencyRally && homeThreat)
                lightAssaultDefenseActive.set(""+unit.id,true);
            else if (emergencyRally && lightAssaultDefenseActive.exists(""+unit.id)) {
                lightAssaultDefenseActive.delete(""+unit.id);
                GenericHelpers::LogUtil("[SEA][LightAssault] harbor-defense return unit="
                    +unit.id,1);
            }
            if (MainFleetUnit(unit) && harborDefenseUnits.exists(""+unit.id) && homeThreat)
                harborDefenseActive.set(""+unit.id,true);
            else if (MainFleetUnit(unit) && harborDefenseUnits.exists(""+unit.id)
                && harborDefenseActive.exists(""+unit.id)) {
                harborDefenseActive.delete(""+unit.id);
                GenericHelpers::LogUtil("[SEA][MainFleet] harbor-defense clear unit="
                    +unit.id,1);
            }
            int localMembers=0,totalMembers=0;
            const float averageHealth=FleetAverageHealth(group,body,contact,combatCentre,
                localMembers,totalMembers);
            const bool healthFallback=mainAttack
                && FleetHealthFallback(body,averageHealth,localMembers,totalMembers,combatCentre);
            bool clearedRearm=false;
            for (uint member=0;member<group.ids.length();++member) {
                if (healthFallback) waveRearmUnits.set(""+group.ids[member],true);
                else if (waveRearmUnits.exists(""+group.ids[member])) {
                    waveRearmUnits.delete(""+group.ids[member]);
                    clearedRearm=true;
                }
            }
            if (clearedRearm) GenericHelpers::LogUtil(
                "[SEA][FleetHealth] rearm clear body="+body+" ships="+group.ids.length(),1);
            int frigates=0,scouts=0,destroyers=0;
            const bool unsupportedHover=mainAttack
                && LegionFrigateHoverUnsafe(group,body,frigates,scouts,destroyers);
            LegionHoverState(body,unsupportedHover,frigates,scouts,destroyers);
            if (emergencyAttack && !homeThreat && Global::RoleSettings::Sea::SurfaceSkirmish) {
                for (uint member=0;member<group.ids.length();++member) {
                    harborDefenseUnits.delete(""+group.ids[member]);
                    harborDefenseActive.delete(""+group.ids[member]);
                }
            }
            const bool mainRearm=mainAttack
                && (healthFallback || waveRearmUnits.exists(""+unit.id)
                    || (!Global::RoleSettings::Sea::SurfaceSkirmish && emergencyAttack && !homeThreat));
            const bool attack=Global::RoleSettings::Sea::SurfaceSkirmish && contact && !emergencyRally
                ? !mainRearm && !unsupportedHover && CanProbe(own,enemy) : !mainRearm && !unsupportedHover && (jointFocus || harborThreat || (!emergencyRally && (contact ? SeaMath::DefendAttackReady(
                own,enemy,Global::RoleSettings::Sea::DefendAttackRatio)
                : SeaSquads::AssignedGoalForBody(body,goal))));
            AIFloat3 combatHome=SeaRR04Combat::RecoveryHome(unit);
            if ((mainRearm || unsupportedHover) && !homeThreat)
                combatHome=FleetLaneRally(body,combatCentre,combatHome);
            aiMilitaryMgr.SetNavalCombat(unit.task,combatHome,
                jointFocus ? Global::RoleSettings::Sea::TaskForceRadius
                    : Global::RoleSettings::Sea::FleetLaneCorridor,
                Global::RoleSettings::Sea::AlliedHarborDefenseRadius,
                homeThreat || emergencyRally || mainRearm || unsupportedHover);
            aiMilitaryMgr.SetSquadAttackPermission(unit.task,attack);
            if (clearedRearm && attack) GenericHelpers::LogUtil(
                "[SEA][FleetHealth] attack resume body="+body+" ships="+group.ids.length(),1);
        }
    }
    void ObserveActiveNativeFleets() {
        if (!Global::RoleSettings::Sea::NativeSurfaceCombat
            || !Global::RoleSettings::Sea::RR04Combat) return;
        array<IUnitTask@> checked;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!MainFleetUnit(unit) || unit.task is null
                || PacketTask(unit.task)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null || fighter.GetFightType()!=int(Task::FightType::ATTACK))
                continue;
            bool duplicate=false;
            for (uint j=0;j<checked.length();++j)
                if (checked[j] is unit.task) { duplicate=true; break; }
            if (duplicate) continue;
            checked.insertLast(unit.task);
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            PacketGroup@ group=PacketGroup();
            PacketGroupForTask(unit.task,body,group);
            if (group.ids.length()==0) continue;
            AIFloat3 goal(-1,0,-1);
            if (!SeaSquads::AssignedGoalForBody(body,goal)) continue;
            const float metal=PacketFleetMetal(group.ids);
            SeaSquads::ObserveNativeFleet(
                body,group.centre,goal,metal,metal,group.ids.length(),true,
                NativeJointEligible(LightAssaultUnit(unit.id),group.centre,goal),group.ids);
        }
    }
    bool ReleasePacket(FleetPacket@ packet,IUnitTask@ gather,bool homeDefense=false) {
        if (packet is null || gather is null || gather.IsDead()) return false;
        array<int> ids;
        const bool stagedCore=!homeDefense && PacketStagingExpired(packet);
        if (stagedCore) {
            if (!PacketConnectedCore(packet,ids)) return false;
        } else if (packet.lightAssault) {
            for (uint i=0;i<packet.ids.length();++i) {
                CCircuitUnit@ unit=ai.GetTeamUnit(packet.ids[i]);
                if (PacketCombatReady(unit)) ids.insertLast(unit.id);
            }
        } else {
            array<CCircuitUnit@>@ units=gather.GetUnits();
            for (uint i=0;i<units.length();++i)
                if (PacketCombatReady(units[i])) ids.insertLast(units[i].id);
        }
        const int minimum=stagedCore
            ? AiMax(5,Global::RoleSettings::Sea::SquadMinShips) : PacketMinimum(packet);
        const int allied=stagedCore ? 0 : AlliedHullsAtRally(packet);
        if (!homeDefense && int(ids.length())+allied<minimum) return false;
        if (homeDefense && ids.length()==0) return false;
        if (stagedCore && ids.length()<packet.ids.length()) {
            CCircuitUnit@ anchor=ai.GetTeamUnit(ids[0]);
            IUnitTask@ core=PacketGather(packet,anchor,packet.point);
            if (core is null || !TransferPacketUnits(ids,core)) {
                if (core !is null) core.Abort();
                return false;
            }
            @gather=core;
            @packet.gather=core;
            packet.ids.resize(0);
            for (uint i=0;i<ids.length();++i) packet.ids.insertLast(ids[i]);
        }
        if (!homeDefense) {
            int arrived=0;
            const float radius=Global::RoleSettings::Sea::SquadGatherRadius;
            for (uint i=0;i<ids.length();++i) {
                CCircuitUnit@ unit=ai.GetTeamUnit(ids[i]);
                if (unit !is null && MapHelpers::SqDist(
                    unit.GetPos(ai.frame),packet.point)<=radius*radius) ++arrived;
            }
            if (!SeaMath::FleetPacketGatherReady(
                arrived,int(ids.length()),
                Global::RoleSettings::Sea::PacketGatherReadyShare)) {
                GenericHelpers::LogUtil("[SEA][Packet] gathering body="+packet.body
                    +" arrived="+arrived+"/"+int(ids.length())
                    +" required="+SeaMath::FleetPacketGatherRequired(
                        int(ids.length()),Global::RoleSettings::Sea::PacketGatherReadyShare)
                    +" radius="+int(radius),2);
                return false;
            }
        }
        if (!homeDefense && !PacketTierTwoReady(packet,ids)) {
            LogPacketTierTwoHold(packet);
            return false;
        }
        if (!homeDefense && !PacketCapitalCoreReady(packet,ids)) {
            GenericHelpers::LogUtil("[SEA][Packet] holding T2 hulls for "
                +int(Global::RoleSettings::Sea::T2PacketRequiredCruisers)+" cruisers and "
                +int(Global::RoleSettings::Sea::T2PacketRequiredBattleships)+" battleship or "
                +int(Global::RoleSettings::Sea::T2PacketRequiredMissileShips)+" missile ship body="
                +packet.body+" ships="+ids.length(),2);
            return false;
        }
        PacketGroup@ group=PacketGroup();
        PacketGroupForTask(gather,packet.body,group);
        float own=0,enemy=0; AIFloat3 combatCentre(-1,0,-1);
        const bool contact=LocalBattleMetal(group,packet.body,own,enemy,combatCentre);
        const float fleetMetal=PacketFleetMetal(ids);
        const bool coordinated=!packet.lightAssault && SeaSquads::ObserveNativeFleet(
            packet.body,group.centre,packet.focusValid ? packet.focus : packet.point,
            fleetMetal,fleetMetal,ids.length(),false,
            true,ids);
        AIFloat3 jointGoal(-1,0,-1); int jointTeam=-1;
        const bool joint=coordinated
            && SeaSquads::NativeJointGoal(packet.body,jointGoal,jointTeam);
        if (joint) {
            packet.focus=jointGoal; packet.focusValid=true;
            aiMilitaryMgr.SetGatherFocus(
                gather,jointGoal,Global::RoleSettings::Sea::TaskForceRadius);
        }
        if (contact) {
            packet.defendContact=true;
            packet.defendContactFrame=ai.frame;
        }
        const float incoming=Global::RoleSettings::Sea::SurfaceSkirmish ? 0.f : SeaSquads::IncomingJointMetal(packet.body,
            packet.focusValid ? packet.focus : packet.point);
        const bool incomingPending=SeaSquads::IncomingJointPending(packet.body,
            packet.focusValid ? packet.focus : packet.point);
        if (!incomingPending) packet.jointWaitFrame=-1;
        else if (packet.jointWaitFrame<0) packet.jointWaitFrame=ai.frame;
        const bool jointWaitExpired=packet.jointWaitFrame>=0
            && ai.frame-packet.jointWaitFrame
                >=AiMax(1,Global::RoleSettings::Sea::JointMetalWaitSeconds)*SECOND;
        const float laneEnemy=SeaSquads::LaneEnemyAt(packet.body,
            packet.focusValid ? packet.focus : packet.point);
        const float releaseOwn=own+incoming;
        const float rememberedEnemy=laneEnemy>=0
            ? laneEnemy : SeaNativeWaves::Enemy(packet.body);
        const float releaseEnemy=SeaMath::RememberedEnemyMetal(enemy,rememberedEnemy);
        const bool winning=Global::RoleSettings::Sea::SurfaceSkirmish ? CanProbe(own,enemy) : joint || stagedCore || SeaMath::DefendAttackReady(
            releaseOwn,releaseEnemy,Global::RoleSettings::Sea::DefendAttackRatio)
            || packet.defendContact && enemy<=0
                && ai.frame-packet.defendContactFrame
                    >=Global::RoleSettings::Sea::DefendVictorySeconds*SECOND;
        const bool laneAdvance=!packet.lightAssault && releaseEnemy<=0 && packet.focusValid;
        const int defendState=winning ? 1 : 0;
        if (!packet.lightAssault && packet.defendState!=defendState) {
            packet.defendState=defendState;
            GenericHelpers::LogUtil("[SEA][Packet] defend-state body="+packet.body
                +" own="+int(own)+" enemy="+int(enemy)+" winning="+defendState
                +" ships="+ids.length(),1);
        }
        GenericHelpers::LogUtil("[SEA][Packet] launch power body="+packet.body
            +" own="+int(own)+" incoming="+int(incoming)+" enemy="+int(enemy)
            +" lane_enemy="+int(laneEnemy)+" remembered="+int(rememberedEnemy)
            +" ships="+ids.length(),2);
        if (!packet.lightAssault && (Global::RoleSettings::Sea::SurfaceSkirmish
            ? contact && !winning : (!winning && !laneAdvance
            || incomingPending && incoming<=0 && !jointWaitExpired))) {
            GenericHelpers::LogUtil("[SEA][Packet] launch held body="+packet.body
                +" ships="+ids.length()+" own="+int(releaseOwn)+" enemy="+int(releaseEnemy)
                +" pending_joint="+(incomingPending ? "1" : "0"),2);
            return false;
        }
        CCircuitUnit@ anchor=packet.ids.length()>0 ? ai.GetTeamUnit(packet.ids[0]) : null;
        if (!aiMilitaryMgr.SetNavalCombat(gather,
            anchor is null ? packet.point : SeaRR04Combat::RecoveryHome(anchor),
            joint ? Global::RoleSettings::Sea::TaskForceRadius
                : Global::RoleSettings::Sea::FleetLaneCorridor,
            Global::RoleSettings::Sea::AlliedHarborDefenseRadius,homeDefense)) return false;
        if (homeDefense) {
            for (uint i=0;i<ids.length();++i) {
                harborDefenseUnits.set(""+ids[i],true);
                harborDefenseActive.set(""+ids[i],true);
            }
        }
        if (homeDefense && packet.lightAssault) {
            for (uint i=0;i<ids.length();++i)
                lightAssaultDefense.set(""+ids[i],true);
            GenericHelpers::LogUtil("[SEA][LightAssault] harbor-defense release ships="
                +ids.length(),1);
        } else if (homeDefense) {
            GenericHelpers::LogUtil("[SEA][MainFleet] harbor-defense release ships="
                +ids.length(),1);
        }
        if (!aiMilitaryMgr.ReleaseGather(gather,ids)) return false;
        if(packet.partner>=0 && !homeDefense) {
            const string key=""+packet.body;
            Strike strike;
            strike.teams=packet.partners;
            strike.leader=AiMin(ai.teamId,packet.partner);
            strike.until=ai.frame+Global::RoleSettings::Sea::FleetJointLeaseSeconds*SECOND;
            jointPartners.set(key,@strike);
            GenericHelpers::LogUtil("[SEA][Surface] strike team="+ai.teamId+" peer="+packet.partner
                +" frame="+ai.frame+" at="+int(packet.point.x)+","+int(packet.point.z)
                +" leader="+strike.leader+" partners="+strike.teams.length(),1);
        }
        if (!packet.lightAssault)
            for (uint i=0;i<ids.length();++i) mainFleetUnits.set(""+ids[i],true);
        RememberPacket(packet,ids);
        if (!packet.lightAssault && packet.focusValid && !homeDefense) {
            const string goalKey="sea.packet.goal."+packet.body;
            aiTerrainMgr.SetLayoutInt(goalKey+".x",int(packet.focus.x));
            aiTerrainMgr.SetLayoutInt(goalKey+".z",int(packet.focus.z));
        }
        CommitPacketWave(packet,homeDefense);
        CommitPacketTierTwoWave(packet,homeDefense);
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
    void CaptureEndpointChanges() {
        int changedBody=-1, oldGoalX=-1, oldGoalZ=-1, changedTasks=0;
        AIFloat3 newGoal(-1,0,-1);
        array<IUnitTask@> retargeted;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (!MainFleetUnit(unit) || unit is null || unit.task is null
                || PacketTask(unit.task) || unit.task.IsExternalControlled()
                || unit.task.GetType()==int(Task::Type::PLAYER)
                || unit.task.GetType()==int(Task::Type::RETREAT)
                || aiMilitaryMgr.IsSquadCasualtyRecoveryActive(unit.task)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(unit.task);
            if (fighter is null || fighter.GetFightType()!=int(Task::FightType::ATTACK)
                || harborDefenseUnits.exists(""+unit.id)) continue;
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            AIFloat3 goal(-1,0,-1);
            if (body<0 || !SeaSquads::AssignedGoalForBody(body,goal)) continue;
            const string key="sea.packet.goal."+body;
            const int oldX=aiTerrainMgr.GetLayoutInt(key+".x",-1);
            const int oldZ=aiTerrainMgr.GetLayoutInt(key+".z",-1);
            if (oldX<0 || oldZ<0) {
                aiTerrainMgr.SetLayoutInt(key+".x",int(goal.x));
                aiTerrainMgr.SetLayoutInt(key+".z",int(goal.z));
                continue;
            }
            if (MapHelpers::SqDist(AIFloat3(float(oldX),0,float(oldZ)),goal)
                <=256.0f*256.0f) continue;
            if (changedBody>=0 && body!=changedBody) continue;
            bool duplicate=false;
            for (uint r=0;r<retargeted.length();++r)
                if (retargeted[r] is unit.task) { duplicate=true; break; }
            if (duplicate) continue;
            const AIFloat3 laneFocus=SeaSquads::LaneAdvanceFocus(body,unit.GetPos(ai.frame),goal);
            if (aiMilitaryMgr.SetGatherFocus(
                    unit.task,laneFocus,Global::RoleSettings::Sea::FleetLaneCorridor)) {
                changedBody=body; oldGoalX=oldX; oldGoalZ=oldZ; newGoal=goal;
                retargeted.insertLast(unit.task); ++changedTasks;
                continue;
            }
            IUnitTask@ gather=PacketMilitaryTask(unit);
            if (gather is null || gather is unit.task
                || !aiMilitaryMgr.TransferUnit(unit,gather)) continue;
            changedBody=body; oldGoalX=oldX; oldGoalZ=oldZ; newGoal=goal;
            retargeted.insertLast(gather); ++changedTasks;
        }
        if (changedBody>=0 && changedTasks>0) {
            const string key="sea.packet.goal."+changedBody;
            aiTerrainMgr.SetLayoutInt(key+".x",int(newGoal.x));
            aiTerrainMgr.SetLayoutInt(key+".z",int(newGoal.z));
            GenericHelpers::LogUtil("[SEA][Endpoint] retarget body="+changedBody
                +" from="+oldGoalX+","+oldGoalZ+" to="+int(newGoal.x)+","+int(newGoal.z)
                +" tasks="+changedTasks+" on active attack",1);
        }
    }
    void AdvanceNativeSurfacePackets() {
        if (ai.frame-packetTick<SECOND || !Global::RoleSettings::Sea::RR04Combat
            || Global::RoleSettings::Sea::NativeSurfaceMetalWaves) return;
        packetTick=ai.frame;
        CaptureEndpointChanges();
        CaptureNativeSurfacePackets();
        CaptureHarborRebuildPackets();
        array<string>@ keys=fleetPackets.getKeys();
        for (uint p=0;keys !is null && p<keys.length();++p) {
            FleetPacket@ packet;
            if (!fleetPackets.get(keys[p],@packet) || packet is null) { fleetPackets.delete(keys[p]); continue; }
            PrunePacket(packet);
            RefreshPacketRally(packet);
            if (packet.phase==0 && packet.lightAssault
                && !RestoreLightAssaultGather(packet)) continue;
            if (packet.phase==0) ClaimLightAssaultPacket(packet);
            if (packet.phase==0) ClaimNormalPacket(packet);
            if (packet.gather !is null && !packet.gather.IsDead())
                TransferPacketUnits(packet,packet.gather);
            if (!packet.lightAssault
                && (packet.gather is null || packet.gather.IsDead()
                    || packet.ids.length()==0 && packet.repairingIds.length()==0)) {
                fleetPackets.delete(keys[p]); continue;
            }
            if (packet.gather is null || packet.gather.IsDead()
                || packet.ids.length()==0) continue;
            const int minimum=PacketStagingExpired(packet)
                ? AiMax(5,Global::RoleSettings::Sea::SquadMinShips) : PacketMinimum(packet);
            PacketGroup@ current=PacketGroup();
            PacketGroupForTask(packet.gather,packet.body,current);
            bool homeThreat=false;
            HarborThreat(current,packet.body,homeThreat);
            // A partial harbor release consumes the one-shot opener and recalls
            // its survivors. Keep committed boats mustering under local fire.
            const bool harborDefense=homeThreat
                && !(packet.lightAssault && Global::RoleSettings::Sea::LightAssaultNoRetreat);
            const bool harborReleaseReady=harborDefense
                && ai.frame-packet.started
                    >=AiMax(0,Global::RoleSettings::Sea::FleetHarborReleaseSeconds)*SECOND;
            PacketGroup@ main=packet.phase==0 && !packet.lightAssault
                ? LargestNativeGroup(packet) : null;
            const bool joinsMain=main !is null && main.ids.length()>0;
            if(Global::RoleSettings::Sea::SurfaceSkirmish && !packet.lightAssault) {
                float own=0, enemy=0;
                AIFloat3 centre;
                const bool contact=LocalBattleMetal(current,packet.body,own,enemy,centre);
                if(contact && !CanProbe(own,enemy)) {
                    if(!packet.solo) CancelStage(packet);
                    const bool escaped=aiMilitaryMgr.WithdrawSurface(packet.gather,centre);
                    if(packet.defendState!=0) {
                        packet.defendState=0;
                        GenericHelpers::LogUtil("[SEA][Surface] "+(escaped ? "withdraw" : "blocked")
                            +" gather own="+int(own)+" enemy="+int(enemy),1);
                    }
                    continue;
                }
                if(current.escaping>0 && current.escaping==current.ids.length()) {
                    CancelStage(packet);
                    continue;
                }
                if(joinsMain && packet.partner>=0) CancelStage(packet);
                if(!joinsMain && StageWait(packet,current,minimum,contact || harborDefense)) continue;
            }
            // Partial transfers can leave a single reinforcement pursuing the fleet.
            // Only a new launch needs a full wave.
            if (packet.phase==0 && !harborDefense && !joinsMain && packet.ids.length()<uint(minimum)) {
                LogPacketWaveHold(packet);
                continue;
            }
            if (!harborDefense && !joinsMain && packet.phase==0
                && !PacketTierTwoReady(packet)) {
                LogPacketTierTwoHold(packet);
                continue;
            }
            if (packet.phase==0) {
                if (harborDefense) {
                    if (harborReleaseReady
                        && ReleasePacket(packet,packet.gather,true)) fleetPackets.delete(keys[p]);
                    continue;
                }
                array<int> none;
                if (packet.lightAssault) {
                    if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    continue;
                }
                array<int> staged;
                const bool stagedCore=PacketStagingExpired(packet)
                    && PacketConnectedCore(packet,staged);
                if (!stagedCore && !RallyConnectedFleet(packet.ids,none,packet.point)) {
                    GenericHelpers::LogUtil("[SEA][Packet] holding body="+packet.body
                        +" ships="+packet.ids.length()
                        +" at rally "+int(packet.point.x)+","+int(packet.point.z),2);
                    continue;
                }
                if (!joinsMain) {
                    if (ReleasePacket(packet,packet.gather)) fleetPackets.delete(keys[p]);
                    continue;
                }
                // Production is an append to an active mission, never a new
                // owner that calls the main fleet home.
                CCircuitUnit@ anchor=ai.GetTeamUnit(packet.ids[0]);
                IUnitTask@ joiner=PacketGather(packet,anchor,main.centre);
                if (joiner is null) continue;
                const int reinforcements=int(packet.ids.length());
                if (stagedCore) {
                    packet.ids.resize(0);
                    for (uint member=0;member<staged.length();++member)
                        packet.ids.insertLast(staged[member]);
                }
                @packet.gather=joiner; @packet.target=main.task; packet.point=main.centre;
                packet.phase=1;
                packet.joinStart=ai.frame;
                if (!TransferPacketUnits(packet,joiner)) {
                    GenericHelpers::LogUtil("[SEA][Packet] join-transfer incomplete body="+packet.body,1);
                    continue;
                }
                GenericHelpers::LogUtil("[SEA][Fleet] reunited body="+packet.body
                    +" unit="+packet.ids[0]+" members="+main.ids.length(),1);
                GenericHelpers::LogUtil("[SEA][Packet] regroups active main body="+packet.body
                    +" packet="+reinforcements+" main="+main.ids.length()
                    +" total="+packet.ids.length(),1);
                continue;
            }
            if (packet.phase==1) {
                array<int> targetIds;
                PacketGroup@ target=PacketGroup();
                PacketGroupForTask(packet.target,packet.body,target);
                for (uint i=0;i<target.ids.length();++i) targetIds.insertLast(target.ids[i]);
                if (targetIds.length()==0) {
                    if(Global::RoleSettings::Sea::SurfaceSkirmish && (packet.target is null || packet.target.IsDead())) {
                        packet.phase=0;
                        @packet.target=null;
                    }
                    continue;
                }
                // A stretched fleet can outrun its reinforcements. Join its near
                // edge in one pass, not the moving centroid or every hull pair.
                AIFloat3 admission=target.centre;
                const bool chasing=packet.joinStart>=0 && ai.frame-packet.joinStart
                    >=AiMax(1,Global::RoleSettings::Sea::PacketStagingMaxSeconds)*SECOND;
                const float join=chasing ? Global::RoleSettings::Sea::FleetLaneCorridor
                    : Global::RoleSettings::Sea::SquadReleaseCohesionRadius;
                if (Global::RoleSettings::Sea::SurfaceSkirmish && current.ids.length()>0) {
                    float nearest=MapHelpers::SqDist(current.centre,target.centre);
                    for (uint member=0;member<targetIds.length();++member) {
                        CCircuitUnit@ candidate=ai.GetTeamUnit(targetIds[member]);
                        if (!PacketCombatReady(candidate)) continue;
                        const AIFloat3 edge=candidate.GetPos(ai.frame);
                        if (MapHelpers::SqDist(edge,target.centre)>join*join) continue;
                        const float separation=MapHelpers::SqDist(current.centre,edge);
                        if (separation<nearest) {
                            nearest=separation;
                            admission=edge;
                        }
                    }
                    if (target.escaping==targetIds.length()) continue;
                }
                if (target.centre.x>=0 && MapHelpers::SqDist(packet.point,target.centre)>32.0f*32.0f
                    && aiMilitaryMgr.SetGatherPosition(packet.gather,target.centre)) {
                    packet.point=target.centre;
                }
                if (!RallyConnectedFleet(packet.ids,targetIds,packet.point)) {
                    // Walk backwards so transferring eligible hulls cannot skip a neighbour.
                    if(Global::RoleSettings::Sea::SurfaceSkirmish) {
                        // A moving formation can keep equally fast replacements
                        // outside its core indefinitely. After a staging window
                        // admit nearby hulls within the fleet's lane corridor.
                        for(int i=int(packet.ids.length())-1;i>=0;--i) {
                            CCircuitUnit@ hull=ai.GetTeamUnit(packet.ids[i]);
                            if(!PacketCombatReady(hull) || hull.task !is packet.gather
                                || MapHelpers::SqDist(hull.GetPos(ai.frame),admission)>join*join) continue;
                            if(!aiMilitaryMgr.TransferUnit(hull,packet.target)) continue;
                            packet.ids.removeAt(i);
                        }
                    }
                    continue;
                }
                if (TransferPacketUnits(packet,packet.target)) {
                    GenericHelpers::LogUtil("[SEA][Fleet] reunited body="+packet.body
                        +" unit="+packet.ids[0]+" members="+target.ids.length(),1);
                    CommitPacketWave(packet);
                    CommitPacketTierTwoWave(packet);
                    fleetPackets.delete(keys[p]);
                }
                continue;
            }
            array<int> none;
            const bool connected=RallyConnectedFleet(packet.ids,none,packet.point);
            if (connected) {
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
            float own=0,enemy=0; AIFloat3 combatCentre(-1,0,-1);
            const bool contact=LocalBattleMetal(group,body,own,enemy,combatCentre);
            if (!contact || !SeaMath::ActiveFleetRegroup(own,enemy,
                    Global::RoleSettings::Sea::ActiveFleetRegroupRatio)
                || LocalEnemyInRange(body,group)) {
                packetMaintenanceAfter.set(""+body,ai.frame+30*SECOND);
                continue;
            }
            FleetPacket@ packet=FleetPacket();
            packet.body=body; packet.started=ai.frame; packet.phase=3;
            packet.point=group.centre;
            AIFloat3 assigned(-1,0,-1);
            packet.focusValid=SeaSquads::AssignedGoalForBody(body,assigned)
                && SeaSquads::ValidEndpoint(body,assigned);
            if (packet.focusValid) packet.focus=assigned;
            if (!packet.focusValid) {
                packet.focus=AIFloat3(-1,0,-1);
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
            RememberPacket(packet);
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
            || !Global::RoleSettings::Sea::RR04Combat
            || ai.frame-fleetReunionFrame
                <AiMax(1,Global::RoleSettings::Sea::FleetReunionFrames)) return;
        fleetReunionFrame=ai.frame;
        array<FleetTask@> groups;
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(owned[i]);
            if (!MainFleetUnit(u) || u.task is null
                || PacketTask(u.task)
                || SeaRR04Combat::IsAntiNuke(u.circuitDef)
                || SeaOperations::PatrolScout(u)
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
                || SeaOperations::PatrolScout(u)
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
            // Packet membership is an admission gate, not a provisional native
            // task. In particular, do not let direct fleet consolidation bypass
            // the escalating T2-frontline requirement.
            if (PacketTask(u.task)
                || waveRearmUnits.exists(""+u.id)
                || harborDefenseUnits.exists(""+u.id)) continue;
            IFighterTask@ fighter=cast<IFighterTask>(u.task);
            if (fighter !is null
                && fighter.GetFightType()==int(Task::FightType::DEFEND)) continue;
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
        fleetPackets.deleteAll(); packetDiagnostics.deleteAll();
        packetMaintenanceAfter.deleteAll(); packetTick=-100000;
        fleetReunionFrame=-100000;
        lightAssaultUnits.deleteAll(); lightAssaultDefense.deleteAll();
        lightAssaultDefenseActive.deleteAll();
        harborDefenseUnits.deleteAll(); harborDefenseActive.deleteAll();
        fleetHealthFallback.deleteAll();
        waveRearmUnits.deleteAll();
        legionHoverHold.deleteAll();
        inboundLogged.deleteAll();
        forwardRallyX.deleteAll(); forwardRallyZ.deleteAll(); jointState=0; jointFrame=-100000;
        stages.deleteAll(); jointPartners.deleteAll();
        scoutBoats.deleteAll(); releasedScouts.deleteAll();
        mainFleetUnits.deleteAll();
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
        fleetReunionFrame=-100000;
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
        string diagnostics=Global::RoleSettings::Sea::NativeSurfaceMetalWaves
            ? SeaNativeWaves::Diagnostics() : SeaSquads::Diagnostics();
        diagnostics+=PacketDiagnostics();
        const string text="1|"+ai.frame+"|"+int(aiMilitaryMgr.armyCost)+"|"+int(fleet)
            +"|"+int(enemySeenMetal)+"|"+ownSubmarines+"|"+enemySeenSubmarines
            +"|"+diagnostics;
        if (text==statsPublished) return;
        statsPublished=text;
        WidgetLink::SetState("seastats",WidgetLink::Line("seastats",text));
    }
    void Tick() {
        if (!Active()) return;
        // Use the one-second owned-unit census while checking task ownership
        // every ten frames, so a newly promoted attack packet cannot feed away
        // from the canonical fleet for seconds.
        ConsolidateNativeSurfaceFleet();
        if (ai.frame-frame<SECOND) return;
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
        AIFloat3 origin=Global::Map::StartPos;
        for (uint i=0;i<SeaLayout::berths.length();++i) if (SeaLayout::berths[i].slot>=0 && !SeaLayout::berths[i].retired) { origin=SeaLayout::berths[i].centre; break; }
        aiBattle.SampleNavalThreat(origin,Global::RoleSettings::Sea::ThreatResponseRadius);
        const int contacts=SeaOperations::RefreshContacts(), basin=aiBattle.WaterBody(origin,false);
        array<Team::Roster::Entry@>@ allies=Team::Roster::WithRole(AiRole::SEA);
        float nextSub=aiBattle.GetNavalThreatCost(1);
        float ignoredDroneAir=0.0f;
        for (int i=0;i<contacts;++i) {
            const int flags=SeaOperations::contactSnapshot[i].flags;
            if ((flags&(1|8|128))!=0) continue;
            const int defId=SeaOperations::contactSnapshot[i].definitionId;
            CCircuitDef@ definition=defId>=0 ? ai.GetCircuitDef(defId) : null;
            if (!IgnoredNavalAirDrone(definition)) continue;
            ignoredDroneAir+=SeaOperations::contactSnapshot[i].cost;
        }
        const float nextAir=SeaMath::NavalAirResponseCost(
            aiBattle.GetNavalThreatCost(2),ignoredDroneAir);
        for (int i=0;i<contacts;++i) {
            const int flags=SeaOperations::contactSnapshot[i].flags;
            if ((flags&(1|8|128))==0) {
                const int defId=SeaOperations::contactSnapshot[i].definitionId;
                const CCircuitDef@ d=defId>=0 ? ai.GetCircuitDef(defId) : null;
                const bool armed=d !is null && SeaMath::NavalEnemyCombatHull(
                    SeaOperations::FleetAA(d),d.HasSurfToLand(),d.HasSurfToWater(),
                    d.HasSubToLand(),d.HasSubToWater());
                if (armed || (flags&(2|512))!=0) {
                    const string id=""+SeaOperations::contactSnapshot[i].id;
                    EnemyContact@ contact;
                    if (!enemyContacts.get(id,@contact) || contact is null) {
                        @contact=EnemyContact();
                        enemyContacts.set(id,@contact);
                    }
                    contact.metal=armed ? SeaOperations::contactSnapshot[i].cost
                        : (flags&2)!=0 ? Global::RoleSettings::Sea::UnknownSubContactMetal : 0.0f;
                    contact.seen=ai.frame;
                    contact.identified=d !is null;
                    contact.owner=SeaOperations::contactSnapshot[i].owner;
                    contact.submarine=(flags&2)!=0;
                    // The native snapshot selects the attacker's current
                    // surface/submerged water-weapon mode. Combining both
                    // def modes falsely marked surface-only floaters as ASW.
                    contact.antiSub=(flags&4)!=0;
                    contact.antiSubRange=contact.antiSub && d !is null
                        ? d.GetMaxRange(2) : 0;
                    contact.body=SeaOperations::contactSnapshot[i].body;
                    const AIFloat3 p=SeaOperations::contactSnapshot[i].position;
                    contact.position=p;
                    contact.urgent=false;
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
            if ((flags&16)==0 || (basin>=0 && SeaOperations::contactSnapshot[i].body!=basin)) continue;
            const float radius=Global::RoleSettings::Sea::ThreatResponseRadius;
            if (MapHelpers::SqDist(origin,SeaOperations::contactSnapshot[i].position)<=radius*radius)
                nextSub+=Global::RoleSettings::Sea::UnknownSubContactMetal;
        }
        RecordInboundBlips(origin,basin);
        // One second, O(R) over remembered naval IDs. Expired records are
        // removed, so dead/vanished contacts can affect admission for at most
        // SquadEnemyMemorySeconds instead of forever or only for one frame.
        // The published "seen now" totals deliberately exclude this memory:
        // stale or destroyed hulls must not look like the fleet's current enemy.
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
            if (contact.seen==ai.frame) {
                enemySeenMetal+=contact.metal;
                if (contact.submarine) ++enemySeenSubmarines;
            }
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
        if (Global::AISettings::Role==AiRole::SEA) {
            aiMilitaryMgr.quota.attack=Global::RoleSettings::Sea::MilitaryAttackThreshold;
            aiMilitaryMgr.quota.attackWait=Global::RoleSettings::Sea::RR04Combat
                ? Global::RoleSettings::Sea::MilitaryAttackWaitSeconds : Global::RoleSettings::Sea::FleetAssemblySeconds;
        }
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
                || SeaOperations::PatrolScout(unit)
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
                && aiTerrainMgr.GetLayoutInt("sea.scout.released",0)==0
                && scout !is null && scouts<desired && !SmallBoatFull(scout)
                && scout.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(scout)) return NoteSmallBoat(scout);
            CCircuitDef@ rez=ResurrectionSubPriority(yard);
            if (rez !is null) return rez;
            if (T1CombatRetired(side)) {
                CCircuitDef@ sub=ai.GetCircuitDef(side=="armada" ? "armsub"
                    : side=="cortex" ? "corsub" : "legnavysub");
                if (sub !is null && T1HomeDefenseSubmarineNeeded(
                        aiBattle.WaterBody(yard.GetPos(ai.frame),false),sub)
                    && sub.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(sub))
                    return sub;
                return null;
            }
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
        if (yard !is null && UnitHelpers::IsT1Shipyard(yard.circuitDef.GetName())
            && T1CombatRetired(UnitHelpers::GetSideForUnitName(
                yard.circuitDef.GetName())))
            return T1Priority(yard);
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
            const int contacts=SeaOperations::CaptureContacts();
            for (int i=0;i<contacts;++i) {
                const int flags=SeaOperations::contactSnapshot[i].flags;
                if ((flags&(1|8|128))==0 && (flags&2)!=0
                    && SeaOperations::contactSnapshot[i].body==body) ++enemySubmarines;
            }
            const int target=SeaMath::AssaultSubResponseTarget(true,enemySubmarines,
                Global::RoleSettings::Sea::AssaultSubResponseMinimum,
                Global::RoleSettings::Sea::AssaultSubResponseRatio);
            const string side=UnitHelpers::GetSideForUnitName(yard.circuitDef.GetName());
            const int frontline=CompletedTierTwoFrontline(side);
            const int allowed=SeaMath::AssaultSubResponseAllowed(target,
                Global::RoleSettings::Sea::AssaultSubResponseMinimum,frontline,
                Global::RoleSettings::Sea::AssaultSubFrontlinePerShip);
            CCircuitDef@ hunter=ai.GetCircuitDef(AssaultSubName(side));
            const int ownHunter=hunter is null ? 0 : DictIntOr(localCounts,""+hunter.id)
                +aiFactoryMgr.GetPendingRecruitCount(hunter);
            if (allowed>0 && ownHunter<allowed && hunter !is null
                && hunter.IsAvailable(ai.frame) && yard.circuitDef.CanBuild(hunter)) {
                GenericHelpers::LogUtil("[SEA][SubResponse] enemy="+enemySubmarines
                    +" target="+target+" allowed="+allowed+" have="+ownHunter
                    +" frontline="+frontline+" recruit="+hunter.GetName(),1);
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
            if (MissileShip(d) && !MissileShipReady(Global::AISettings::Side)) continue;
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
