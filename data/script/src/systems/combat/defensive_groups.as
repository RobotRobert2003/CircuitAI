// Commander Intercept and Brush Guard. Native mechanisms live in
// control/group/DefensiveSquads.cpp; this file owns admission, responders,
// production, muster, lane choice, repair crews and lifetime. One tick/second,
// scans restricted to the lifecycle army index and active operations.
#include "../../global.as"
#include "../../unit.as"
#include "../../settings/shared/defensive_groups.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../world/lanes.as"
#include "../team/roster.as"
#include "air_emergency_defense.as"

namespace DefensiveGroups {
    const string MSG = "defgrp";
    class Ready { int frame = -1, count = 0; float metal = 0.0f; }
    class Crew { int id = -1, target = -1; IUnitTask@ task; AIFloat3 sent(-1.0f,0.0f,-1.0f); }
    class Operation {
        string key;
        int kind = 0, target = -1, squad = -1, started = -1, seen = -1, leader = -1;
        int launchAt = -1, lastReady = -100000, lastArty = -100000, lane = -1;
        int lastCall = -100000;
        int guard = -1, artyFactory = -1;
        array<int> triedLanes;
        bool relocating = false, relocationSent = false, needsArtillery = false;
        AIFloat3 laneSite(-1.0f,0.0f,-1.0f);
        bool launched = false, front = false;
        bool assault = false;
        int lastGantryLog = -100000;
        int recruited = 0;          // kind 2: members this AI ever admitted (standing + produced)
        bool filled = false;        // kind 2: reached BrushMaxMembers once; never recruits again
        int lostSince = -1;   // kind 1, launched: first frame the commander was not in sight (-1 seen)
        AIFloat3 site, home, enemy;
        float enemyMetal = 0.0f;
        int enemyCount = 0, lastStatus = -100000;
        array<int> fronts, members;
        array<Crew@> crew;
        dictionary ready;
        dictionary openingAdded;
    }
    class Ticket { string key, name; int factory = -1, frame = -1, stale = -1; IUnitTask@ task; }
    array<Operation@> operations;
    array<Ticket@> tickets;
    array<int> army;
    dictionary factoryTurn;
    int nextTick = 0, nextDetect = 0;

    void Log(const string &in s) { GenericHelpers::LogUtil("[DefensiveGroups] " + s, 1); }
    bool Enabled() { return Global::DefensiveGroups::Enabled; }
    Operation@ Find(const string &in key) {
        for (uint i=0; i<operations.length(); ++i) if (operations[i].key==key) return operations[i];
        return null;
    }
    string Side(CCircuitUnit@ f) {
        const string n=f.circuitDef.GetName();
        return n.substr(0,3)=="arm" ? "armada" : (n.substr(0,3)=="cor" ? "cortex" : "legion");
    }
    bool Vehicle(const string &in n) { return UnitHelpers::IsT1VehicleLab(n) || UnitHelpers::IsT2VehicleLab(n); }
    bool HasGantry() {
        array<string>@ keys=Factory::allFactories.getKeys();
        for (uint i=0; i<keys.length(); ++i) {
            CCircuitUnit@ f=null;
            if (Factory::allFactories.get(keys[i],@f) && f !is null && f.GetBuildProgress()>=1.0f
                && UnitHelpers::IsGantryLab(f.circuitDef.GetName()) && !Lifecycle::IsRetiring(f)) return true;
        }
        return false;
    }
    bool T2Stands() {
        array<string>@ keys=Factory::allFactories.getKeys();
        for (uint i=0; i<keys.length(); ++i) {
            CCircuitUnit@ f=null;
            if (Factory::allFactories.get(keys[i],@f) && f !is null && f.GetBuildProgress()>=1.0f
                && UnitHelpers::IsT2VehicleLab(f.circuitDef.GetName()) && !Lifecycle::IsRetiring(f)) return true;
        }
        return false;
    }
    // Owner 2026-12-06: a FRONT the edge lanes judged dead, or with no economy,
    // never takes a response slot (Darkside 12-05: dead team 14 kept one).
    // TeamEconomy tracks allies only (our own team is never in it, so Alive(own) is false), and an
    // ally never refreshed yet (Frame -1) is not known dead.
    bool DeadFront(int team) {
        if (EdgeLanes::deadFrame.exists(""+team)) return true;
        return team!=ai.teamId && TeamEconomy::Frame(team)>=0 && !TeamEconomy::Alive(team);
    }
    // One responder group per AI. Roster start seats are the persistent FRONT
    // lanes; the impacted seat and its nearest living neighbour answer.
    // `vehicle` keeps the old vehicle-only Brush Guard when BrushVehicleOnly.
    array<int> Responders(const AIFloat3 &in site, bool vehicle) {
        array<int> ids; array<float> distances;
        vehicle=vehicle && Global::DefensiveGroups::BrushVehicleOnly;
        if (Global::AISettings::Role==AiRole::FRONT && !DeadFront(ai.teamId) && (!vehicle || Vehicle(Global::AISettings::StartFactory))) {
            ids.insertLast(ai.teamId); distances.insertLast(Global::Map::StartPos.SqDistance2D(site));
        }
        array<Team::Roster::Entry@>@ entries=Team::Roster::All();
        for (uint i=0; i<entries.length(); ++i) {
            Team::Roster::Entry@ e=entries[i];
            if (e is null || e.teamId==ai.teamId || e.role!=AiRole::FRONT || (vehicle && !Vehicle(e.startFactory))) continue;
            if (DeadFront(e.teamId)) continue;
            const float d=e.startPos.SqDistance2D(site);
            uint at=0;
            while (at<distances.length() && (distances[at]<d || (distances[at]==d && ids[at]<e.teamId))) ++at;
            distances.insertAt(at,d); ids.insertAt(at,e.teamId);
        }
        const uint cap=uint(AiMax(1,vehicle ? Global::DefensiveGroups::BrushLanes : Global::DefensiveGroups::InterceptFronts));
        if (ids.length()>cap) ids.resize(cap);
        return ids;
    }
    void Axes(AIFloat3 &out home,AIFloat3 &out enemy) {
        home=Global::Map::StartPos; int count=1;
        array<Team::Roster::Entry@>@ entries=Team::Roster::All();
        for (uint i=0; i<entries.length(); ++i) if (entries[i].teamId!=ai.teamId && entries[i].startPos.x>=0.0f) {
            home.x+=entries[i].startPos.x; home.z+=entries[i].startPos.z; ++count;
        }
        home.x/=float(count); home.z/=float(count);
        const array<AIFloat3> starts=Lanes::EnemyStarts();
        enemy=AIFloat3(-1.0f,0.0f,-1.0f);
        if (starts.length()==0) return;
        enemy=AIFloat3();
        for (uint i=0; i<starts.length(); ++i) { enemy.x+=starts[i].x; enemy.z+=starts[i].z; }
        enemy.x/=float(starts.length()); enemy.z/=float(starts.length());
    }
    AIFloat3 Behind(const AIFloat3 &in site,const AIFloat3 &in home,float amount) {
        const float distance=sqrt(site.SqDistance2D(home));
        const float step=AiMin(amount,distance*0.6f);
        if (distance<1.0f) return home;
        AIFloat3 p(site.x+(home.x-site.x)*step/distance,0.0f,site.z+(home.z-site.z)*step/distance);
        p.x=AiMax(64.0f,AiMin(float(AiTerrainWidth())-64.0f,p.x));
        p.z=AiMax(64.0f,AiMin(float(AiTerrainHeight())-64.0f,p.z));
        return p;
    }
    bool Eligible(CCircuitUnit@ u,bool allowAir) {
        if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.circuitDef.IsAbleToFly()
            || u.circuitDef.GetBuildSpeed()>0.0f || u.GetBuildProgress()<1.0f) return false;
        // owner 2026-12-07: air emergency squads are battlegroups; Intercept may still take their members
        const bool air=AirEmergencyDefense::Owns(u);
        if ((aiMilitaryMgr.BattleSquadOf(u.id)>=0 && !(allowAir && air)) || CommanderGroup::Owns(u.id)
            || FrontArtySquad::SquadOf(u.id) !is null || FrontWaveEscort::EscortWave(u.id) !is null) return false;
        if (!allowAir && air) return false;
        IUnitTask@ task=u.task;
        if (task is null) return true;
        const int type=task.GetType();
        if (type==int(Task::Type::PLAYER) || type==int(Task::Type::RETREAT) || task.IsExternalControlled()) return false;
        // An ordinary spam/army route is not a battle group. The explicit
        // squad/commander/player/retreat guards above retain those owners;
        // Add deliberately transfers this otherwise ungrouped responder.
        return true;
    }
    // Leaves its air emergency battlegroup for good (AirEmergencyDefense::Detach removes it natively).
    void DetachAir(CCircuitUnit@ u) { AirEmergencyDefense::Detach(u); }
    bool Add(Operation@ op,CCircuitUnit@ u,bool factoryRecruit=false) {
        if (!Eligible(u,op.kind==1)) return false;
        const AIFloat3 at=u.GetPos(ai.frame);
        if (!aiTerrainMgr.CanReachAt(u,op.site,250.0f)) return false;
        // Owner 2026-12-08: no unit type over MixMaxShare of the group. A factory recruit was
        // counted as pending when it was queued, so only standing/gifted units are checked here.
        if (!factoryRecruit && !MixAllows(op,u.circuitDef.GetName())) return false;
        // Mix test 2026-12-08 (Forge, team 11: brush-9 filled at 45 at 17:31, then 80 more units joined by
        // 32:00 through MilitaryTask): a filled Brush Guard takes no standing unit on any path. A factory
        // recruit's ticket was already counted against the cap, so it still joins.
        if (!factoryRecruit && op.kind==2 && BrushFull(op)) return false;
        // an air emergency member leaves its battlegroup first, or the add is refused (one squad per unit)
        if (op.kind==1 && AirEmergencyDefense::Owns(u)) {
            if (aiMilitaryMgr.BattleSquadSize(op.squad)<0) return false;
            DetachAir(u);
        }
        if (!aiMilitaryMgr.BattleSquadAdd(op.squad,u)) return false;
        op.members.insertLast(u.id);
        if (op.kind==2) ++op.recruited;
        if (factoryRecruit && op.kind==2 && Global::DefensiveGroups::T2Opening.find(u.circuitDef.GetName())>=0) {
            const string name=u.circuitDef.GetName();
            // Numeric dictionary storage is int64; int out-arguments can read
            // garbage. Commit completion before TransferUnit can ask for work.
            int64 completed=0; if (!op.openingAdded.get(name,completed)) completed=0;
            op.openingAdded.set(name,completed+1);
            Log(op.key+" completed opening "+name+" count="+(completed+1));
        }
        Log("member squad="+op.squad+" id="+u.id+" unit="+u.circuitDef.GetName());
        IUnitTask@ task=aiMilitaryMgr.BattleSquadTask(u);
        if (task !is null) aiMilitaryMgr.TransferUnit(u,task);
        return true;
    }
    bool BrushUnit(const string &in n) {
        return Global::DefensiveGroups::Medium.find(n)>=0 || Global::DefensiveGroups::T1Ranged.find(n)>=0
            || Global::DefensiveGroups::T1Riot.find(n)>=0 || Global::DefensiveGroups::Heavy.find(n)>=0
            || Global::DefensiveGroups::T2Opening.find(n)>=0
            || Global::DefensiveGroups::T2Support.find(n)>=0 || Global::DefensiveGroups::Radar.find(n)>=0
            || Global::DefensiveGroups::Jammer.find(n)>=0 || Global::DefensiveGroups::Flak.find(n)>=0
            // Owner 2026-12-06: bot FRONTs answer pushes without a commander too.
            || (!Global::DefensiveGroups::BrushVehicleOnly && Global::RoleSettings::Front::AirEmergencyDefenseUnits.find(n)>=0);
    }
    Operation@ Open(int kind,int target,const AIFloat3 &in site,float metal,int count,int started,int leader,const string &in key) {
        Operation@ op=Find(key);
        if (op !is null) { op.site=site; op.enemyMetal=metal; op.enemyCount=count; op.seen=ai.frame; return op; }
        const array<int> fronts=Responders(site,kind==2);
        const bool mine=fronts.find(ai.teamId)>=0;
        if (!mine && (kind!=1 || !HasGantry())) return null;
        if (kind==1) {
            bool reachable=false;
            for (uint i=0;i<army.length() && !reachable;++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
                if (u !is null && Eligible(u,true) && u.circuitDef !is null
                    && aiTerrainMgr.CanReachAt(u,site,250.0f)) reachable=true;
            }
            if (!reachable) {
                Log("ignored unreachable commander intercept target="+target
                    +" at "+int(site.x)+","+int(site.z));
                return null;
            }
        }
        const string tmpl=kind==1 ? Global::DefensiveGroups::InterceptTemplate : Global::DefensiveGroups::BrushTemplate;
        if (!BattleSquads::Has(tmpl)) return null;
        @op=Operation(); op.kind=kind; op.target=target; op.key=key; op.site=site;
        op.enemyMetal=metal; op.enemyCount=count; op.started=started; op.seen=ai.frame; op.leader=leader; op.front=mine; op.fronts=fronts;
        Axes(op.home,op.enemy);
        const AIFloat3 rally=Behind(site,Global::Map::StartPos,Global::DefensiveGroups::RallyBehind);
        op.squad=aiMilitaryMgr.BattleSquadCreate(tmpl,kind==1 ? "Commander Intercept" : "Brush Guard",rally);
        if (op.squad<0) return null;
        aiMilitaryMgr.BattleSquadDefense(op.squad,kind,target,site);
        operations.insertLast(op);
        // Two passes (owner 2026-12-08 mix share): a unit refused on the first pass because its type was
        // over MixMaxShare can join once other types have come in. O(2 x army x members).
        for (int pass=0; pass<2; ++pass) for (uint i=0; i<army.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
            if (u is null || (kind==2 && !BrushUnit(u.circuitDef.GetName()))) continue;
            if (aiMilitaryMgr.BattleSquadOf(u.id)==op.squad) continue;
            // Standing units near the threatened front; production can reinforce from farther away.
            if (u.GetPos(ai.frame).SqDistance2D(site)>5000.0f*5000.0f) continue;
            if (BrushFull(op)) break;
            Add(op,u);
        }
        Log("opened "+key+" squad="+op.squad+" members="+op.members.length()+" target="+target);
        return op;
    }
    void Call(int kind,int target,const AIFloat3 &in site,float metal,int count) {
        const array<int> fronts=Responders(site,kind==2);
        if (fronts.length()==0 || fronts[0]!=ai.teamId) return;
        // A lane-wide Brush Guard remains one operation even as the pressure anchor moves.
        const string key=kind==1 ? "comm-"+target : "brush-"+fronts[0];
        Operation@ op=Open(kind,target,site,metal,count,ai.frame,ai.teamId,key);
        if (op is null) return;
        AiSendMessage(MSG+"|call|"+key+"|"+kind+"|"+target+"|"+site.x+"|"+site.z+"|"+metal+"|"+op.started+"|"+count);
    }
    bool Handle(const string &in msg,int from) {
        if (msg.findFirst(MSG+"|")!=0) return false;
        const array<string>@ p=msg.split("|");
        if (p.length()<3) return true;
        if (BotMessage(p,from)) return true;
        // p[9], the attacking escort count, was added 2026-12-06; a 9-field call is an older build.
        if (p[1]=="call" && (p.length()==9 || p.length()==10)) {
            const int kind=parseInt(p[3]);
            const AIFloat3 at(parseFloat(p[5]),0.0f,parseFloat(p[6]));
            const array<int> fronts=Responders(at,kind==2);
            Team::Roster::Entry@ sender=Team::Roster::Get(from);
            if ((kind!=1 && kind!=2) || fronts.length()==0 || sender is null || sender.role!=AiRole::FRONT) return true;
            Operation@ existing=Find(p[2]);
            if (existing !is null && existing.leader!=from) return true;
            Open(kind,parseInt(p[4]),at,parseFloat(p[7]),p.length()==10 ? parseInt(p[9]) : 0,parseInt(p[8]),from,p[2]);
        } else {
            Operation@ op=Find(p[2]);
            if (op is null) return true;
            if (p[1]=="ready" && p.length()==5) {
                Ready@ ready=Ready(); ready.frame=ai.frame; ready.count=parseInt(p[3]); ready.metal=parseFloat(p[4]);
                op.ready.set(""+from,@ready);
            } else if (p[1]=="go" && p.length()==4 && from==op.leader && !op.launched) {
                op.launchAt=AiMax(ai.frame,parseInt(p[3]));
            } else if (p[1]=="end" && from==op.leader) op.seen=-1000000;
        }
        return true;
    }
    int Count(Operation@ op,const string &in n,bool pending=true) {
        int count=0;
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u !is null && aiMilitaryMgr.BattleSquadOf(u.id)==op.squad && u.circuitDef.GetName()==n) ++count;
        }
        if (pending) for (uint i=0; i<tickets.length(); ++i)
            // Factory completion can ask for the next task before military
            // UnitAdded consumes this ticket. Keep that handoff counted.
            if (tickets[i].key==op.key && tickets[i].name==n && tickets[i].task !is null) ++count;
        return count;
    }
    int Pending(Operation@ op,const string &in n) {
        int count=0;
        for (uint i=0; i<tickets.length(); ++i)
            if (tickets[i].key==op.key && tickets[i].name==n && tickets[i].task !is null) ++count;
        return count;
    }
    // Owner 2026-12-07 (AI 14, 33 min: one Brush Guard grew to 62 members, 67 Hoplites one every 4.5 s from a
    // single Advanced Bot Lab; the other FRONTs' groups reached 39-65): "the true cap should be the production of
    // 30+ of the same unit to fill the battlegroup. It should return to normal battlegroup and unit production
    // after the brush guard group has filled up instead of hijacking all future production." A Brush Guard is
    // filled once this AI has admitted BrushMaxMembers units to it over its whole life (standing units at open
    // plus factory recruits; pending recruits count against the cap). Filled is permanent for the operation:
    // losses are not replaced, no recruit path builds for it again, and its factories go back to normal
    // production while the group fights on. 0 = no cap. O(tickets).
    int PendingAll(Operation@ op) {
        int count=0;
        for (uint i=0; i<tickets.length(); ++i)
            if (tickets[i].key==op.key && tickets[i].task !is null && !tickets[i].task.IsDead()) ++count;
        return count;
    }
    bool BrushFull(Operation@ op) {
        const int cap=Global::DefensiveGroups::BrushMaxMembers;
        if (op.kind!=2 || cap<=0) return false;
        if (!op.filled && op.recruited>=cap) {
            op.filled=true;
            Log(op.key+" filled: "+op.recruited+" units admitted (max "+cap+"); its factories return to normal production");
        }
        return op.filled || op.recruited+PendingAll(op)>=cap;
    }
    bool Reachable(CCircuitDef@ d,const AIFloat3 &in from,const AIFloat3 &in site) {
        if (aiTerrainMgr.CanTraverse(d,from,site)) return true;
        // The same bounded ring as air-emergency recruitment: a shooter may
        // reach the foot of a shelf without being able to stand on its target.
        for (int k=0; k<8; ++k) {
            const float angle=float(k)*0.785398f;
            AIFloat3 point(site.x+cos(angle)*250.0f,0.0f,site.z+sin(angle)*250.0f);
            point.x=AiMax(16.0f,AiMin(float(AiTerrainWidth())-16.0f,point.x));
            point.z=AiMax(16.0f,AiMin(float(AiTerrainHeight())-16.0f,point.z));
            if (aiTerrainMgr.CanTraverse(d,from,point)) return true;
        }
        return false;
    }
    // Owner 2026-12-08 unit mix: living members still in the squad plus pending recruits. O(members + tickets).
    int MixTotal(Operation@ op) {
        int count=PendingAll(op);
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u !is null && aiMilitaryMgr.BattleSquadOf(u.id)==op.squad) ++count;
        }
        return count;
    }
    // True when one more n keeps n at or under MixMaxShare of the group (with the new unit counted),
    // or the group would still be under MixMinGroup. O(members + tickets).
    bool MixAllows(Operation@ op,const string &in n) {
        const float share=Global::DefensiveGroups::MixMaxShare;
        if (share<=0.0f || share>=1.0f) return true;
        const int total=MixTotal(op)+1;
        if (total<Global::DefensiveGroups::MixMinGroup) return true;
        return float(Count(op,n)+1)<=share*float(total)+0.001f;
    }
    // Recruit the least-represented unit this factory can build from `names` then MixFill (ties keep that
    // order), skipping types over the share. O((names + fill) x (members + tickets)) per factory ask.
    IUnitTask@ RecruitDiverse(Operation@ op,CCircuitUnit@ f,const array<string> &in names,const string &in skip="") {
        array<string> pool; array<int> have;
        const uint own=names.length(), all=own+Global::DefensiveGroups::MixFill.length();
        for (uint i=0; i<all; ++i) {
            const string n=i<own ? names[i] : Global::DefensiveGroups::MixFill[i-own];
            if (n==skip || pool.find(n)>=0) continue;
            CCircuitDef@ d=ai.GetCircuitDef(n);
            if (d is null || !f.circuitDef.CanBuild(d) || !MixAllows(op,n)) continue;
            pool.insertLast(n); have.insertLast(Count(op,n));
        }
        while (pool.length()>0) {
            uint best=0;
            for (uint i=1; i<pool.length(); ++i) if (have[i]<have[best]) best=i;
            IUnitTask@ task=Recruit(op,f,pool[best]);
            if (task !is null) return task;
            pool.removeAt(best); have.removeAt(best);
        }
        return null;
    }
    IUnitTask@ Recruit(Operation@ op,CCircuitUnit@ f,const string &in n) {
        CCircuitDef@ d=ai.GetCircuitDef(n);
        if (d is null || !f.circuitDef.CanBuild(d) || (op.kind!=1 && !Reachable(d,f.GetPos(ai.frame),op.site))) return null;
        if (BrushFull(op)) return null;
        if (!MixAllows(op,n)) {
            // Owner 2026-12-08: over the share, build the least-represented other fighter instead.
            // RecruitDiverse only calls back with types under the share, so this does not recurse twice.
            const array<string> none;
            return RecruitDiverse(op,f,none,n);
        }
        SquadUtility::Hold(d,1);
        if (!d.IsAvailable(ai.frame)) { SquadUtility::Unhold(n); return null; }
        IUnitTask@ task=aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER,Task::Priority::HIGH,d,f.GetPos(ai.frame),64.0f),true);
        if (task is null) { SquadUtility::Unhold(n); return null; }
        Ticket@ ticket=Ticket(); ticket.key=op.key; ticket.name=n; ticket.factory=f.id; ticket.frame=ai.frame; @ticket.task=task;
        tickets.insertLast(ticket);
        Log(op.key+" factory="+f.id+" builds "+n+" mix="+Count(op,n)+"/"+MixTotal(op));
        return task;
    }
    int CountKinds(Operation@ op,const array<string> &in names) {
        int total=0;
        for (uint i=0; i<names.length(); ++i) total+=Count(op,names[i]);
        return total;
    }
    string Buildable(CCircuitUnit@ f,const array<string> &in names) {
        for (uint i=0; i<names.length(); ++i) {
            CCircuitDef@ d=ai.GetCircuitDef(names[i]);
            if (d !is null && f.circuitDef.CanBuild(d)) return names[i];
        }
        return "";
    }
    // Owner 2026-12-06: a T1 vehicle plant answering a Commander Intercept keeps
    // its faction's fast/slow pair level (Blitz = Stout, Incisor = Brute,
    // Helios + Alaris = Decurion). Counts are this operation's living members
    // plus pending tickets, so losses are replaced on the side that lost them.
    // O(pairs x members) once per factory ask; pairs <= 3, no allocation beyond the split.
    IUnitTask@ InterceptVehicleMix(Operation@ op,CCircuitUnit@ f) {
        const uint fastLists=Global::DefensiveGroups::InterceptVehicleFast.length();
        const uint slowLists=Global::DefensiveGroups::InterceptVehicleSlow.length();
        const uint pairs=fastLists<slowLists ? fastLists : slowLists;
        for (uint k=0; k<pairs; ++k) {
            const string slow=Global::DefensiveGroups::InterceptVehicleSlow[k];
            CCircuitDef@ d=ai.GetCircuitDef(slow);
            if (d is null || !f.circuitDef.CanBuild(d)) continue;
            const array<string>@ fast=Global::DefensiveGroups::InterceptVehicleFast[k].split("|");
            int fastCount=0; string fastPick=""; int fewest=0x7fffffff;
            for (uint i=0; i<fast.length(); ++i) {
                CCircuitDef@ fd=ai.GetCircuitDef(fast[i]);
                if (fd is null || !f.circuitDef.CanBuild(fd)) continue;
                const int have=Count(op,fast[i]);
                fastCount+=have;
                if (have<fewest) { fewest=have; fastPick=fast[i]; }
            }
            const int slowCount=Count(op,slow);
            const bool fastFirst=fastPick!="" && fastCount<=slowCount;
            IUnitTask@ task=Recruit(op,f,fastFirst ? fastPick : slow);
            if (task is null && fastPick!="") @task=Recruit(op,f,fastFirst ? slow : fastPick);
            if (task !is null) return task;
        }
        return null;
    }
    bool ControlsGroundFactory(CCircuitUnit@ f) {
        if (!Enabled() || f is null || f.circuitDef is null || Lifecycle::IsRetiring(f)) return false;
        const string n=f.circuitDef.GetName();
        const bool ground=Vehicle(n) || UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT2BotLab(n);
        if (!ground) return false;
        if (BotControls(f)) return true;
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            if (op.kind==2 && !op.launched && ai.frame-op.seen>Global::DefensiveGroups::QuietSeconds*SECOND) continue;
            if (op.kind==2 && op.filled) continue;
            if ((op.kind==1 && op.front) || (op.kind==2 && (Vehicle(n) || (!Global::DefensiveGroups::BrushVehicleOnly
                && (UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT2BotLab(n)))))) return true;
        }
        return false;
    }
    IUnitTask@ ConstructorTask(CCircuitUnit@ f) {
        if (!ControlsGroundFactory(f)) return null;
        // Preserve all existing constructor providers before taking over combat.
        // Select a queued order without probing/aborting an ordinary army task.
        IUnitTask@ t=aiFactoryMgr.MakeConstructorTask(f,true);
        if (t !is null) return t;
        @t=EarlyMexUpgraders::FactoryMakeTask(f); if (t !is null) return t;
        @t=Team::CatalystTrade::FactoryMakeTask(f); if (t !is null) return t;
        @t=CommanderGroup::RecruitConstructors(f); if (t !is null) return t;
        @t=FrontT2LabCrew::FactoryMakeTask(f); if (t !is null) return t;
        @t=Team::Recovery::FactoryMakeTask(f); if (t !is null) return t;
        @t=RezReplenish::FactoryMakeTask(f); if (t !is null) return t;
        @t=SeaCoast::Produce(f,true); if (t !is null) return t;
        @t=Team::Donation::FactoryMakeTask(f); if (t !is null) return t;
        if (Global::AISettings::Role==AiRole::FRONT) {
            @t=RoleFront::Front_ConstructionTask(f); if (t !is null) return t;
        }
        return aiFactoryMgr.MakeConstructorTask(f);
    }
    IUnitTask@ FactoryTask(CCircuitUnit@ f) {
        if (!Enabled() || f is null || f.circuitDef is null || Lifecycle::IsRetiring(f)) return null;
        IUnitTask@ donation=BotFactoryTask(f); if (donation !is null) return donation;
        if (operations.length()==0) return null;
        const string n=f.circuitDef.GetName();
        // Commander protection outranks Brush Guard. All roles can answer with T3.
        for (int kind=1; kind<=2; ++kind) for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            if (op.kind!=kind || kind==2 && !op.launched && ai.frame-op.seen>Global::DefensiveGroups::QuietSeconds*SECOND) continue;
            if (kind==2 && BrushFull(op)) continue; // filled: the plant goes back to normal production
            if (kind==2 && Vehicle(n)) {
                // ConstructorTask has already served constructor providers.
                // The commander's bounded support seats keep their priority
                // over Brush Guard's opener, combat and utility recruitment.
                IUnitTask@ commandNeeds=CommanderGroup::RecruitSupport(f);
                if (commandNeeds !is null) return commandNeeds;
            }
            if (kind==2 && (Vehicle(n) || UnitHelpers::IsT2BotLab(n))) {
                // Keep the current bounded artillery-escort request ahead of
                // continuous Brush production, after constructors/commander needs
                // (owner 2026-12-06: T2 bot labs escort Arbiters/Thanatos too).
                IUnitTask@ rocketEscort=RocketArtyEscort::FactoryMakeTask(f);
                if (rocketEscort !is null) return rocketEscort;
                IUnitTask@ fatboyGroup=FatboyGroup::FactoryMakeTask(f);   // owner 2026-12-07 (armalab only)
                if (fatboyGroup !is null) return fatboyGroup;
            }
            if (kind==1) {
                const bool gantry=UnitHelpers::IsGantryLab(n);
                const bool ground=UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT2BotLab(n) || Vehicle(n);
                if (!gantry && !(op.front && ground)) continue;
                if (UnitHelpers::IsT1VehicleLab(n)) {
                    IUnitTask@ mixed=InterceptVehicleMix(op,f);
                    if (mixed !is null) return mixed;
                }
                const array<string>@ names=gantry ? @Global::RoleSettings::Front::AirEmergencyDefenseT3Units : @Global::RoleSettings::Front::AirEmergencyDefenseUnits;
                // Owner 2026-12-06 (Entrenched Plains: AI 8's only gantry built 26 Praetorians for one intercept from
                // 18:31 to past 26:00, one after another, while 13+ of them stood alive at the last sighting): a gantry
                // feeds an intercept only until it launches and only while this operation's living T3 members plus
                // pending ones are under InterceptGantryMax. Then the gantry goes back to its normal production
                // (heavy pair or t3 rush pair, and their T3 squads). O(members x names) per gantry ask.
                if (gantry && (op.launched || CountKinds(op,names)>=Global::DefensiveGroups::InterceptGantryMax)) {
                    if (ai.frame-op.lastGantryLog>=30*SECOND) {
                        op.lastGantryLog=ai.frame;
                        Log(op.key+" gantry "+f.id+" back to normal production: "+(op.launched ? "launched" : "enough T3")
                            +" with "+CountKinds(op,names)+" T3 alive or pending (max "+Global::DefensiveGroups::InterceptGantryMax+")");
                    }
                    continue;
                }
                if (!gantry) {
                    // Owner 2026-12-08: ground labs mix the response list with MixFill, least-represented first.
                    IUnitTask@ task=RecruitDiverse(op,f,names);
                    if (task !is null) return task;
                    continue;
                }
                int64 turn=0; if (!factoryTurn.get(""+f.id,turn)) turn=0;
                for (uint k=0; k<names.length(); ++k) {
                    const uint slot=(uint(turn)+k)%names.length();
                    IUnitTask@ task=Recruit(op,f,names[slot]);
                    if (task !is null) { factoryTurn.set(""+f.id,int64(slot+1)); return task; }
                }
            } else if (!Global::DefensiveGroups::BrushVehicleOnly && (UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT2BotLab(n))) {
                // Owner 2026-12-06: a bot FRONT answering a push without a commander
                // builds the same fast-defense rotation as a Commander Intercept.
                // Owner 2026-12-08: mixed with MixFill (Thug, Karkinos, ...), least-represented first.
                IUnitTask@ task=RecruitDiverse(op,f,Global::RoleSettings::Front::AirEmergencyDefenseUnits);
                if (task !is null) return task;
            } else if (Vehicle(n)) {
                if (op.artyFactory==f.id) {
                    op.artyFactory=-1;
                    return FrontArtySquad::Begin(f,Side(f),Global::RoleSettings::Front::VehicleT2TankMassGatherSeconds);
                }
                if (FrontArtySquad::Gathering(f.id)) return null;
                const bool advanced=UnitHelpers::IsT2VehicleLab(n);
                // Immediate T1 combat stop when a finished T2 vehicle plant stands.
                if (!advanced && T2Stands()) return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
                const string main=Buildable(f,advanced ? Global::DefensiveGroups::Heavy : Global::DefensiveGroups::Medium);
                if (main=="") continue;
                const int tanks=Count(op,main,false);
                if (advanced) {
                    const array<string> utility=SquadUtility::KindsFor(n);
                    for (uint k=0; k<utility.length(); ++k) {
                        const int have=CountKinds(op,k==0 ? Global::DefensiveGroups::Radar
                            : (k==1 ? Global::DefensiveGroups::Jammer : Global::DefensiveGroups::Flak));
                        if (have<1) {
                            IUnitTask@ task=Recruit(op,f,utility[k]);
                            return task is null ? aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND)) : task;
                        }
                    }
                    // Owner 2026-12-06 (T3 shift, systems/production/t3_shift.as): once Brush Guard or the lane
                    // reserve is well stocked, the T2 plant builds only Jaguar/Salamander/Gladiator for the group
                    // after its utility; no more heavies, opening batch or heavy support. The gantry takes over.
                    if (T3Shift::On()) {
                        CCircuitDef@ cheap=T3Shift::Cheap(f);
                        if (cheap !is null) {
                            IUnitTask@ task=Recruit(op,f,cheap.GetName());
                            return task is null ? aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND)) : task;
                        }
                    }
                    const int faction=Global::DefensiveGroups::Heavy.find(main);
                    if (faction<0 || uint(faction)>=Global::DefensiveGroups::T2Opening.length()
                        || uint(faction)>=Global::DefensiveGroups::T2OpeningCount.length()) return null;
                    const string opening=Global::DefensiveGroups::T2Opening[uint(faction)];
                    const int required=Global::DefensiveGroups::T2OpeningCount[uint(faction)];
                    int64 completed=0; if (!op.openingAdded.get(opening,completed)) completed=0;
                    if (completed<required) {
                        // Completion, not queue admission, unlocks heavies. The
                        // lifetime count is not reset by later combat losses.
                        if (completed+Pending(op,opening)<required) {
                            IUnitTask@ task=Recruit(op,f,opening); if (task !is null) return task;
                        }
                        return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
                    }
                    array<string> support; array<int> percent;
                    if (main=="correap") { support=array<string>={"corgol"}; percent=array<int>={20}; }
                    else if (main=="armbull") { support=array<string>={"armlatnk","armmart"}; percent=array<int>={50,20}; }
                    else { support=array<string>={"legmed","legamcluster"}; percent=array<int>={20,20}; }
                    for (uint k=0; k<support.length(); ++k) if (Count(op,support[k])<tanks*percent[k]/100) {
                        IUnitTask@ task=Recruit(op,f,support[k]); if (task !is null) return task;
                    }
                } else {
                    const string riot=Buildable(f,Global::DefensiveGroups::T1Riot);
                    if (riot!="" && Count(op,riot)<tanks/5) { IUnitTask@ task=Recruit(op,f,riot); if (task !is null) return task; }
                    int ranged=0;
                    for (uint k=0; k<Global::DefensiveGroups::T1Ranged.length(); ++k) ranged+=Count(op,Global::DefensiveGroups::T1Ranged[k]);
                    if (ranged<tanks/5) {
                        const string support=Buildable(f,Global::DefensiveGroups::T1Ranged);
                        IUnitTask@ task=Recruit(op,f,support); if (task !is null) return task;
                    }
                }
                IUnitTask@ task=Recruit(op,f,main);
                return task is null ? aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND)) : task;
            }
        }
        return null;
    }
    // T3 shift (owner 2026-12-06, systems/production/t3_shift.as): a launched Brush Guard this AI
    // answers with at least minMembers living members of ours. "" = none, else a short description.
    // O(operations x members).
    string BrushStocked(int minMembers) {
        if (!Enabled()) return "";
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            if (op.kind!=2 || !op.launched || op.squad<0) continue;
            int alive=0;
            for (uint k=0; k<op.members.length(); ++k) {
                CCircuitUnit@ u=ai.GetTeamUnit(op.members[k]);
                if (u !is null && ai.IsOwnedUnit(u) && aiMilitaryMgr.BattleSquadOf(u.id)==op.squad) ++alive;
            }
            if (alive>=minMembers) return op.key+" launched, "+alive+" members";
        }
        return "";
    }
    void UnitAdded(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null || u.GetBuildProgress()<1.0f) return;
        if (army.find(u.id)<0) army.insertLast(u.id);
        if (BotCompleted(u)) return;
        for (uint i=0; i<tickets.length(); ++i) {
            Ticket@ ticket=tickets[i];
            if (ticket.factory!=u.GetProducerId() || ticket.name!=u.circuitDef.GetName() || u.GetProductionFrame()<ticket.frame) continue;
            // Consume ownership before transfer callbacks can re-enter admission.
            tickets.removeAt(i);
            Operation@ op=Find(ticket.key);
            if (op !is null) Add(op,u,true);
            SquadUtility::Unhold(ticket.name); return;
        }
        // Air-emergency recruits that arrive after Intercept opened are eligible too.
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==1 && AirEmergencyDefense::memberOf.exists(""+u.id)) {
            if (Add(operations[i],u)) return;
        }
    }
    bool Owns(int id) {
        const int squad=aiMilitaryMgr.BattleSquadOf(id);
        if (squad<0) return false;
        for (uint i=0; i<operations.length(); ++i) if (operations[i].squad==squad) return true;
        return false;
    }
    IUnitTask@ RecruitTask(CCircuitUnit@ u) {
        if (!Enabled() || u is null || u.circuitDef is null || u.GetBuildProgress()<1.0f) return null;
        IUnitTask@ bot=BotHold(u); if (bot !is null) return bot;
        // Native completion can ask MakeTask before UnitAdded: consume the
        // matching production ticket here as well, exactly once.
        for (uint k=0; k<tickets.length(); ++k) if (tickets[k].factory==u.GetProducerId()
            && tickets[k].name==u.circuitDef.GetName() && u.GetProductionFrame()>=tickets[k].frame) {
            UnitAdded(u); break;
        }
        if (Owns(u.id)) return aiMilitaryMgr.BattleSquadTask(u);
        return null;
    }
    IUnitTask@ MilitaryTask(CCircuitUnit@ u) {
        IUnitTask@ reserved=RecruitTask(u); if (reserved !is null) return reserved;
        if (!Enabled() || u is null) return null;
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==1) {
            const bool response=Global::RoleSettings::Front::AirEmergencyDefenseUnits.find(u.circuitDef.GetName())>=0
                || Global::RoleSettings::Front::AirEmergencyDefenseT3Units.find(u.circuitDef.GetName())>=0;
            if (!response) continue;
            IUnitTask@ air=AirEmergencyDefense::MilitaryMakeTask(u);
            if (air !is null && Add(operations[i],u)) return aiMilitaryMgr.BattleSquadTask(u);
        }
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==2
            && BrushUnit(u.circuitDef.GetName()) && Add(operations[i],u)) return aiMilitaryMgr.BattleSquadTask(u);
        return null;
    }
    void UnitRemoved(CCircuitUnit@ u) {
        if (u is null) return;
        const int slot=army.find(u.id); if (slot>=0) army.removeAt(uint(slot));
        for (uint i=0; i<operations.length(); ++i) {
            const int member=operations[i].members.find(u.id);
            if (member>=0) operations[i].members.removeAt(uint(member));
        }
    }
    Operation@ CrewOwner(int id) {
        for (uint i=0; i<operations.length(); ++i) for (uint k=0; k<operations[i].crew.length(); ++k)
            if (operations[i].crew[k].id==id) return operations[i];
        return null;
    }
    IUnitTask@ BuilderTask(CCircuitUnit@ u) {
        if (u is null) return null;
        Operation@ op=CrewOwner(u.id); if (op is null) return null;
        for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].id==u.id) return op.crew[k].task;
        return null;
    }
    void RepairCrew(Operation@ op) {
        const AIFloat3 centre=aiMilitaryMgr.BattleSquadPosition(op.squad);
        if (centre.x<0.0f) return;
        const AIFloat3 rear=Behind(centre,Global::Map::StartPos,Global::DefensiveGroups::CrewBehind);
        const int per=AiMax(1,Global::DefensiveGroups::CrewPerUnits);
        const int wanted=AiMin(Global::DefensiveGroups::CrewMax,AiMax(Global::DefensiveGroups::CrewMin,(int(op.members.length())+per-1)/per));
        for (int k=int(op.crew.length())-1; k>=0; --k) if (ai.GetTeamUnit(op.crew[k].id) is null) op.crew.removeAt(uint(k));
        if (int(op.crew.length())<wanted) {
            const array<string> names=UnitHelpers::GetAllRezBots();
            for (uint n=0; n<names.length() && int(op.crew.length())<wanted; ++n) {
                CCircuitDef@ d=ai.GetCircuitDef(names[n]); if (d is null) continue;
                array<Id> ids; ai.GetOwnedUnitIdsForDef(d,ids);
                for (uint k=0; k<ids.length() && int(op.crew.length())<wanted; ++k) {
                    CCircuitUnit@ u=ai.GetTeamUnit(ids[k]);
                    if (u is null || u.GetBuildProgress()<1.0f || CrewOwner(u.id) !is null || CommanderGroup::Owns(u.id)) continue;
                    IUnitTask@ task=u.task;
                    if (task !is null && (task.GetType()==int(Task::Type::PLAYER) || task.GetType()==int(Task::Type::RETREAT) || task.IsExternalControlled())) continue;
                    if (!aiTerrainMgr.CanReachAt(u,rear,200.0f)) continue;
                    Crew@ c=Crew(); c.id=u.id; op.crew.insertLast(c);
                }
            }
            // Use the existing allied rez-bot sharing transport for vehicle seats.
            if (int(op.crew.length())<wanted && ai.frame-RezReplenish::lastRequestFrame>=15*SECOND) {
                const int donor=RezReplenish::_PickDonor();
                if (donor>=0) {
                    RezReplenish::askLevel=wanted; RezReplenish::lastRequestFrame=ai.frame;
                    AiSendMessage(RezReplenish::MSG+"|req|"+op.crew.length()+"|"+(wanted-int(op.crew.length()))+"|5000|"+wanted,donor);
                }
            }
        }
        const int worst=aiMilitaryMgr.BattleSquadRepairTarget(op.squad);
        // Owner 2026-12-06: while the group repairs (worst>=0), spread the crew over the most damaged members
        // near the group, worst first, instead of every rez bot on one unit. O(M log M + C) per second.
        array<int> damaged; array<float> hp;
        if (worst>=0) {
            const float near=600.0f+64.0f*sqrt(float(op.members.length()));
            for (uint i=0; i<op.members.length(); ++i) {
                CCircuitUnit@ m=ai.GetTeamUnit(op.members[i]);
                if (m is null || m.GetHealthPercent()>=0.99f || m.GetPos(ai.frame).SqDistance2D(centre)>near*near) continue;
                const float h=m.GetHealthPercent();
                uint at=0; while (at<hp.length() && hp[at]<=h) ++at;
                damaged.insertAt(at,m.id); hp.insertAt(at,h);
            }
            if (damaged.find(worst)<0) { damaged.insertAt(0,worst); hp.insertAt(0,0.0f); }
        }
        // A rez bot keeps a member it is still repairing (no task churn); free ones take the most damaged
        // member nobody repairs yet, else share the list from the top.
        array<int> taken;
        for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].target>=0 && damaged.find(op.crew[k].target)>=0) taken.insertLast(op.crew[k].target);
        uint spare=0;
        for (uint k=0; k<op.crew.length(); ++k) {
            Crew@ c=op.crew[k]; CCircuitUnit@ u=ai.GetTeamUnit(c.id); if (u is null) continue;
            int repair=-1;
            if (damaged.length()>0) {
                if (c.target>=0 && damaged.find(c.target)>=0) repair=c.target;
                else {
                    for (uint i=0; i<damaged.length() && repair<0; ++i) if (taken.find(damaged[i])<0) repair=damaged[i];
                    if (repair<0) repair=damaged[(spare++)%damaged.length()];
                    taken.insertLast(repair);
                }
            }
            if (u.task !is null && (u.task.GetType()==int(Task::Type::PLAYER) || u.task.GetType()==int(Task::Type::RETREAT) || u.task.IsExternalControlled())) continue;
            const bool changed=c.task is null || c.task.IsDead() || c.target!=repair || (repair<0 && c.sent.SqDistance2D(rear)>128.0f*128.0f);
            if (changed) {
                IUnitTask@ old=c.task; @c.task=null;
                if (old !is null && !old.IsDead()) old.Abort();
                CCircuitUnit@ target=ai.GetTeamUnit(repair);
                if (target !is null) @c.task=aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH,target,10*SECOND));
                else @c.task=aiBuilderMgr.EnqueueGroupFollow(u.id,96.0f,false,rear);
                c.target=repair; c.sent=rear;
            }
            if (c.task !is null && u.task !is c.task) aiBuilderMgr.AssignTask(u,c.task);
        }
    }
    void Muster(Operation@ op) {
        int count=0; float metal=0.0f;
        const AIFloat3 rally=aiMilitaryMgr.BattleSquadPosition(op.squad);
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=op.squad) continue;
            if (u.GetPos(ai.frame).SqDistance2D(rally)>350.0f*350.0f) continue;
            ++count; metal+=u.circuitDef.costM;
        }
        if (ai.frame-op.lastReady>=3*SECOND) {
            op.lastReady=ai.frame;
            Ready@ ready=Ready(); ready.frame=ai.frame; ready.count=count; ready.metal=metal;
            op.ready.set(""+ai.teamId,@ready);
            AiSendMessage(MSG+"|ready|"+op.key+"|"+count+"|"+metal);
        }
        if (op.leader==ai.teamId && op.launchAt<0) {
            bool enough=false, timeout=false; float total=0.0f; int units=0;
            int need=0; float needMetal=0.0f;
            {
                // Owner 2026-12-06: both defense groups (with and without a commander) launch on
                // one rule: every AI answering the push counts, gantry responders included,
                // not only the FRONT seats. O(responders) per second.
                const array<string>@ keys=op.ready.getKeys();
                for (uint i=0; i<keys.length(); ++i) {
                    Ready@ ready=null;
                    if (!op.ready.get(keys[i],@ready) || ready is null || ai.frame-ready.frame>10*SECOND) continue;
                    units+=ready.count; total+=ready.metal;
                }
                // 75% of the escort's count and metal, commander excluded; the floor
                // only matters for a nearly unescorted commander.
                need=AiMax(Global::DefensiveGroups::InterceptMinGroup,
                    int(float(op.enemyCount)*Global::DefensiveGroups::InterceptCountRatio+0.999f));
                needMetal=op.enemyMetal*Global::DefensiveGroups::InterceptCostRatio;
                enough=units>=need && total>=needMetal;
                timeout=Global::DefensiveGroups::InterceptGatherSeconds>0
                    && ai.frame-op.started>=Global::DefensiveGroups::InterceptGatherSeconds*SECOND
                    && units>=Global::DefensiveGroups::InterceptTimeoutMinGroup;
                if (op.kind==2) timeout=false; // Brush Guard has never had a gather timeout
                if (!enough && !timeout && ai.frame-op.lastStatus>=15*SECOND) {
                    op.lastStatus=ai.frame;
                    Log(op.key+" gathering "+units+"/"+need+" units, "+int(total)+"/"+int(needMetal)
                        +" metal vs escort "+op.enemyCount+" units "+int(op.enemyMetal)+" metal");
                }
            }
            if (enough || timeout) {
                Log(op.key+" musters "+units+" units, "+int(total)+" metal"
                    +" vs escort "+op.enemyCount+" units "+int(op.enemyMetal)+" metal"
                    +(timeout ? " (gather timeout)" : ""));
                op.launchAt=((ai.frame+3*SECOND-1)/SECOND)*SECOND;
                AiSendMessage(MSG+"|go|"+op.key+"|"+op.launchAt);
            }
        }
        const bool crewReady=op.kind!=2 || int(op.crew.length())>=Global::DefensiveGroups::CrewMin;
        if (op.launchAt>=0 && ai.frame>=op.launchAt && aiMilitaryMgr.BattleSquadSize(op.squad)>0 && crewReady) {
            aiMilitaryMgr.BattleSquadLaunch(op.squad); op.launched=true;
            Log(op.key+" launched together at "+op.launchAt+" team="+ai.teamId);
        }
    }
    bool AlternateLane(Operation@ op) {
        // Candidate ground lanes sorted by distance to the impacted lane. Only
        // the next two physical lanes may replace it, never arbitrary lane ids.
        array<int> candidates; array<float> distances;
        for (int lane=0; lane<aiBattle.GetLaneCount(); ++lane) {
            if (aiBattle.GetLaneClass(lane)!=Lanes::LAND) continue;
            float distance=1e30f;
            for (int k=0; k<=10; ++k) distance=AiMin(distance,op.site.SqDistance2D(aiBattle.GetLanePoint(lane,float(k)/10.0f)));
            uint at=0; while (at<distances.length() && distances[at]<=distance) ++at;
            distances.insertAt(at,distance); candidates.insertAt(at,lane);
        }
        for (uint k=1; k<candidates.length() && int(k)<=Global::DefensiveGroups::LaneSearchSteps; ++k) {
            if (op.triedLanes.find(candidates[k])>=0) continue;
            op.triedLanes.insertLast(candidates[k]);
            AIFloat3 site; float nearest=1e30f;
            for (int sample=0; sample<=20; ++sample) {
                const AIFloat3 point=aiBattle.GetLanePoint(candidates[k],float(sample)/20.0f);
                const float distance=point.SqDistance2D(op.site);
                if (distance<nearest) { nearest=distance; site=point; }
            }
            if (aiMilitaryMgr.BattleSquadHeavyPorc(site,300.0f)) { Log(op.key+" blocked nearby lane="+candidates[k]); continue; }
            CCircuitUnit@ m=ai.GetTeamUnit(aiMilitaryMgr.BattleSquadMember(op.squad));
            if (m is null || !aiTerrainMgr.CanReachAt(m,site,200.0f)) continue;
            op.lane=candidates[k]; op.laneSite=site;
            op.relocating=true; op.relocationSent=false;
            Log(op.key+" moving to nearby lane="+op.lane);
            return true;
        }
        // Maps without explicit FRONT lanes still have field corridors. Only
        // the two nearest alternatives to the impacted corridor are eligible.
        if (candidates.length()==0 && aiBattle.CorridorRevision()>0) {
            array<int>@ corridors=aiBattle.CorridorsForClass(Lanes::LAND,Global::Map::StartPos,op.enemy,Global::BattleSquads::ChainCorridorMinWidth);
            array<int> ordered; array<float> costs; array<AIFloat3> sites;
            if (corridors !is null) for (uint k=0; k<corridors.length(); ++k) {
                float nearest=1e30f; AIFloat3 site;
                for (int sample=0; sample<=20; ++sample) {
                    const AIFloat3 point=aiBattle.CorridorPoint(corridors[k],float(sample)/20.0f);
                    const float distance=point.SqDistance2D(op.site);
                    if (point.x>=0.0f && distance<nearest) { nearest=distance; site=point; }
                }
                uint at=0; while (at<costs.length() && costs[at]<=nearest) ++at;
                ordered.insertAt(at,corridors[k]); costs.insertAt(at,nearest); sites.insertAt(at,site);
            }
            for (uint k=1; k<ordered.length() && int(k)<=Global::DefensiveGroups::LaneSearchSteps; ++k) {
                const int key=-2-ordered[k];
                if (op.triedLanes.find(key)>=0) continue;
                op.triedLanes.insertLast(key);
                if (aiMilitaryMgr.BattleSquadHeavyPorc(sites[k],300.0f)) { Log(op.key+" blocked nearby corridor="+ordered[k]); continue; }
                CCircuitUnit@ m=ai.GetTeamUnit(aiMilitaryMgr.BattleSquadMember(op.squad));
                if (m is null || !aiTerrainMgr.CanReachAt(m,sites[k],200.0f)) continue;
                op.lane=-1; op.laneSite=sites[k]; op.relocating=true; op.relocationSent=false;
                Log(op.key+" moving to nearby corridor="+ordered[k]); return true;
            }
        }
        return false;
    }
    void Close(uint index) {
        Operation@ op=operations[index];
        // Remove policy ownership before Abort can synchronously ask for a task.
        operations.removeAt(index);
        if (op.kind==1) AiSendMessage(MSG+"|botend|"+op.key);
        for (int k=int(tickets.length())-1; k>=0; --k) if (tickets[k].key==op.key) {
            Ticket@ ticket=tickets[k]; tickets.removeAt(uint(k));
            if (ticket.task !is null && !ticket.task.IsDead()) ticket.task.Abort();
            SquadUtility::Unhold(ticket.name);
        }
        for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].task !is null && !op.crew[k].task.IsDead()) op.crew[k].task.Abort();
        aiMilitaryMgr.BattleSquadRelease(op.squad);
        Log("released "+op.key);
    }
    // Owner 2026-12-06 (Entrenched Plains: AI 8/11/12 intercept squads parked 5+ minutes at the last
    // sighting of a commander that had left sight): a launched intercept whose commander stays out of sight
    // InterceptLostSeconds, or whose native patrol ran out, ends. Owner 2026-12-06 later: its survivors are
    // not released idle. InterceptReserveShare of them (by metal, rounded down) go to the lane reserve of the
    // lane they stand nearest (DonateToReserve); the rest form a new battlegroup on InterceptLaneTemplate, a
    // caution attack in which every unit fires from its max range (fire_first) and the group moves as one
    // down the lane it stands nearest (BattleSquads::TrackNearestLane). A fresh sighting can open a new
    // intercept. O(members + tickets + crew).
    void Detach(uint index,const string &in why) {
        Operation@ op=operations[index];
        operations.removeAt(index);
        if (op.kind==1) AiSendMessage(MSG+"|botend|"+op.key);
        for (int k=int(tickets.length())-1; k>=0; --k) if (tickets[k].key==op.key) {
            Ticket@ ticket=tickets[k]; tickets.removeAt(uint(k));
            if (ticket.task !is null && !ticket.task.IsDead()) ticket.task.Abort();
            SquadUtility::Unhold(ticket.name);
        }
        for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].task !is null && !op.crew[k].task.IsDead()) op.crew[k].task.Abort();
        // The survivors, before the squad goes. Most expensive first, so the reserve share is whole units.
        array<CCircuitUnit@> units;
        for (uint k=0; k<op.members.length(); ++k) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[k]);
            if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=op.squad) continue;
            uint at=0;
            while (at<units.length() && units[at].circuitDef.costM>=u.circuitDef.costM) ++at;
            units.insertAt(at,u);
        }
        const AIFloat3 centre=aiMilitaryMgr.BattleSquadPosition(op.squad);
        aiMilitaryMgr.BattleSquadRelease(op.squad);
        if (units.length()==0) { Log(op.key+" ended ("+why+"): no survivors"); return; }
        const AIFloat3 at=centre.x>=0.0f ? centre : units[0].GetPos(ai.frame);
        float total=0.0f; for (uint k=0; k<units.length(); ++k) total+=units[k].circuitDef.costM;
        const float share=total*Global::DefensiveGroups::InterceptReserveShare;
        const int lane=BattleSquads::LaneAt(at);
        array<CCircuitUnit@> keep;
        float given=0.0f; int donated=0;
        // Walk from the cheapest up so the reserve gets whole units without passing its share.
        for (int k=int(units.length())-1; k>=0; --k) {
            CCircuitUnit@ u=units[uint(k)];
            if (given+u.circuitDef.costM<=share && DonateToReserve(u,lane,op.key)) { given+=u.circuitDef.costM; ++donated; }
            else keep.insertLast(u);
        }
        if (keep.length()==0) { Log(op.key+" ended ("+why+"): all "+donated+" survivor(s) to the lane reserve"); return; }
        const string tmpl=BattleSquads::Has(Global::DefensiveGroups::InterceptLaneTemplate) ? Global::DefensiveGroups::InterceptLaneTemplate : Global::DefensiveGroups::BrushTemplate;
        const int squad=aiMilitaryMgr.BattleSquadCreate(tmpl,"Intercept Lane Attack",at);
        if (squad<0) { Log(op.key+" ended ("+why+"): no lane battlegroup could be made"); return; }
        int added=0;
        for (uint k=0; k<keep.length(); ++k) {
            CCircuitUnit@ u=keep[k];
            if (!aiMilitaryMgr.BattleSquadAdd(squad,u)) continue;
            IUnitTask@ route=aiMilitaryMgr.BattleSquadTask(u);
            if (route !is null && u.task !is route) aiMilitaryMgr.TransferUnit(u,route);
            ++added;
        }
        if (added==0) { aiMilitaryMgr.BattleSquadRelease(squad); Log(op.key+" ended ("+why+"): survivors refused the lane battlegroup"); return; }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        BattleSquads::TrackNearestLane(squad,at);
        Log(op.key+" ended ("+why+"): "+added+" unit(s) form lane battlegroup squad="+squad+" ("+tmpl+"), "
            +donated+" unit(s) ("+int(given)+" of "+int(total)+" metal) to the lane reserve of lane "+lane);
    }
    // The lane reserve's intake (systems/combat/lane_reserve.as). It refuses (false, we keep the unit) when this
    // AI has no reserve, the reserve is on another lane or full, or the unit is not one it takes.
    bool DonateToReserve(CCircuitUnit@ u,int lane,const string &in source) {
        return LaneReserve::Donate(u,lane,source);
    }
    // Owner 2026-12-06 (Entrenched Plains: 25 AI 10 Brutes stood with no order at the plant exit for 8-12
    // minutes): "their current orders should have timed out, a new rally point set, and a battlegroup made
    // that attacks down their lane". Every 5 s, FRONT reads its land fighters that hold a base-kind native task
    // (rally/guard/defend/raid/attack), no battle squad and no engine command within IdleSweepRadius of its
    // start (IdleArmy). Those still idle there after IdleSweepSeconds, at least IdleSweepMin of them, become
    // one Frontline Assault battlegroup on the Brush Guard template that attacks down our lane. O(team units).
    dictionary idleSince;
    int nextSweep = 0;
    void IdleSweep() {
        if (!Global::DefensiveGroups::IdleSweep || Global::AISettings::Role!=AiRole::FRONT || ai.frame<nextSweep) return;
        nextSweep=ai.frame+5*SECOND;
        const array<string>@ ids=aiMilitaryMgr.IdleArmy(Global::Map::StartPos,Global::DefensiveGroups::IdleSweepRadius).split(",");
        dictionary now;
        array<CCircuitUnit@> due;
        for (uint i=0; i<ids.length(); ++i) {
            if (ids[i]=="") continue;
            int since=ai.frame;
            if (idleSince.exists(ids[i])) since=int(idleSince[ids[i]]);
            now.set(ids[i],since);
            if (ai.frame-since<Global::DefensiveGroups::IdleSweepSeconds*SECOND) continue;
            CCircuitUnit@ u=ai.GetTeamUnit(parseInt(ids[i]));
            if (u !is null) due.insertLast(u);
        }
        idleSince=now;
        if (int(due.length())<Global::DefensiveGroups::IdleSweepMin) return;
        // Brush Guard thread 12-06 (arena: the sweep took a 20-tank reserve at 90 s before Brush Guard could
        // admit it): while a Brush Guard or intercept response is still mustering, it recruits first. The idle
        // clocks keep running, so whatever it leaves is swept on the first tick after it launches or ends.
        for (uint k=0; k<operations.length(); ++k) if (!operations[k].launched) return;
        AIFloat3 home,enemy; Axes(home,enemy);
        if (enemy.x<0.0f || !BattleSquads::Has(Global::DefensiveGroups::BrushTemplate)) return;
        const int squad=aiMilitaryMgr.BattleSquadCreate(Global::DefensiveGroups::BrushTemplate,"Idle Sweep",due[0].GetPos(ai.frame));
        if (squad<0) return;
        string names="";
        int added=0;
        for (uint i=0; i<due.length(); ++i) {
            CCircuitUnit@ u=due[i];
            if (!aiMilitaryMgr.BattleSquadAdd(squad,u)) continue;
            IUnitTask@ route=aiMilitaryMgr.BattleSquadTask(u);
            if (route !is null && u.task !is route) aiMilitaryMgr.TransferUnit(u,route);
            idleSince.delete(""+u.id);
            ++added;
            if (added<=12) names+=(names=="" ? "" : ", ")+u.circuitDef.GetName()+" "+u.id;
        }
        if (added==0) { aiMilitaryMgr.BattleSquadRelease(squad); return; }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        aiMilitaryMgr.BattleSquadDefense(squad,4,-1,enemy);
        const int lane=BattleSquads::HomeLane(Global::Map::StartPos);
        BattleSquads::TrackAssault(squad,enemy,lane);
        Log("idle sweep: "+added+" unit(s) idle "+Global::DefensiveGroups::IdleSweepSeconds+"+ s near our start become lane battlegroup squad="
            +squad+" lane="+lane+": "+names+(added>12 ? ", ..." : ""));
    }
    void Tick() {
        if (ai.frame<nextTick) return;
        nextTick=ai.frame+SECOND;
        BotTick();
        IdleSweep();
        if (!Enabled()) { while (operations.length()>0) Close(operations.length()-1); return; }
        for (int k=int(tickets.length())-1; k>=0; --k) if (tickets[k].task is null || tickets[k].task.IsDead()) {
            if (tickets[k].stale<0) tickets[k].stale=ai.frame;
            // Bounded completion grace; UnitAdded normally consumes it in the
            // same callback turn. Failed/aborted jobs cannot hold caps forever.
            if (ai.frame-tickets[k].stale>=2*SECOND) {
                SquadUtility::Unhold(tickets[k].name); tickets.removeAt(uint(k));
            }
        }
        if (operations.length()>0 && T2Stands()) {
            for (int k=int(tickets.length())-1; k>=0; --k) {
                Ticket@ ticket=tickets[k]; Operation@ op=Find(ticket.key);
                CCircuitUnit@ f=ai.GetTeamUnit(ticket.factory);
                if (op is null || op.kind!=2 || f is null || !UnitHelpers::IsT1VehicleLab(f.circuitDef.GetName())) continue;
                // A plant can be midway through its previous recruit when T2
                // finishes. Remove ownership before synchronous task callbacks.
                tickets.removeAt(uint(k)); SquadUtility::Unhold(ticket.name);
                if (ticket.task !is null && !ticket.task.IsDead()) ticket.task.Abort();
                Log(op.key+" stopped T1 recruit because T2 stands");
            }
        }
        if (ai.frame>=nextDetect) {
            nextDetect=ai.frame+3*SECOND;
            AIFloat3 home,enemy; Axes(home,enemy);
            if (enemy.x>=0.0f) {
                const string observations=aiMilitaryMgr.DefensivePressure(home,enemy,Global::DefensiveGroups::Boundary,
                    Global::DefensiveGroups::ContactRadius,Global::DefensiveGroups::BrushSustainSeconds,Global::DefensiveGroups::BrushMinEnemies);
                const array<string>@ rows=observations.split(";");
                for (uint i=0; i<rows.length(); ++i) {
                    const array<string>@ p=rows[i].split("|"); if (p.length()!=6) continue;
                    Call(parseInt(p[0]),parseInt(p[1]),AIFloat3(parseFloat(p[2]),0.0f,parseFloat(p[3])),parseFloat(p[4]),parseInt(p[5]));
                }
            }
        }
        for (int i=int(operations.length())-1; i>=0; --i) {
            Operation@ op=operations[i];
            const int nativeState=aiMilitaryMgr.BattleSquadDefenseState(op.squad);
            if (op.kind==2 && nativeState>=4 && !op.assault) {
                op.assault=true; op.guard=-1; op.needsArtillery=false; op.artyFactory=-1; op.relocating=false;
                BattleSquads::TrackAssault(op.squad,op.enemy,op.lane>=0 ? op.lane : BattleSquads::LaneAt(op.site));
                Log(op.key+" converted to Frontline Assault");
            }
            if (op.guard>=0 && aiMilitaryMgr.BattleSquadSize(op.guard)<0) op.guard=-1;
            if (op.guard<=-2 && ai.GetTeamUnit(-2-op.guard) is null) op.guard=-1;
            const int commander=op.kind==1 ? aiMilitaryMgr.CommanderInterceptState(op.target,op.home,op.enemy,
                Global::DefensiveGroups::Boundary,Global::DefensiveGroups::ContactRadius) : 0;
            const bool ended=op.kind==1 && commander<0;
            // 2 = the commander is not in sight (older DLLs never return it: no timeout there).
            if (op.kind==1 && op.launched && !ended && aiMilitaryMgr.BattleSquadSize(op.squad)>=0) {
                if (commander==2) { if (op.lostSince<0) op.lostSince=ai.frame; }
                else op.lostSince=-1;
                const int lostFor=op.lostSince>=0 ? ai.frame-op.lostSince : 0;
                if (Global::DefensiveGroups::InterceptLostSeconds>0 && lostFor>=Global::DefensiveGroups::InterceptLostSeconds*SECOND) {
                    Detach(uint(i),"commander "+op.target+" out of sight "+(lostFor/SECOND)+" s"); continue;
                }
                if (nativeState==7) { Detach(uint(i),"patrol over"); continue; }
            }
            // A commander lost from sight is not dead: retain the response,
            // while ordinary pressure uses a bounded quiet expiry.
            if (ended || op.kind==1 && nativeState==7 || op.kind==2 && !op.launched && ai.frame-op.seen>Global::DefensiveGroups::QuietSeconds*SECOND || op.seen<0
                || aiMilitaryMgr.BattleSquadSize(op.squad)<0) {
                if (op.leader==ai.teamId) AiSendMessage(MSG+"|end|"+op.key);
                Close(uint(i)); continue;
            }
            if (op.kind==1 && op.leader==ai.teamId && ai.frame-op.lastCall>=3*SECOND) {
                op.lastCall=ai.frame;
                AiSendMessage(MSG+"|call|"+op.key+"|1|"+op.target+"|"+op.site.x+"|"+op.site.z+"|"+op.enemyMetal+"|"+op.started+"|"+op.enemyCount);
                // A gantry may have completed since the initial muster. Late
                // responders get the original common launch clock as well.
                if (op.launchAt>=0) AiSendMessage(MSG+"|go|"+op.key+"|"+op.launchAt);
            }
            if (op.kind==1) RequestBots(op);
            if (op.assault) {
                RepairCrew(op);
                continue;
            }
            aiMilitaryMgr.BattleSquadDefense(op.squad,op.guard!=-1 ? 3 : op.kind,op.guard!=-1 ? op.guard : op.target,
                op.laneSite.x>=0.0f ? op.laneSite : op.site);
            if (op.kind==2) {
                RepairCrew(op);
                const int state=aiMilitaryMgr.BattleSquadDefenseState(op.squad);
                if (op.relocating) {
                    // First complete the outward peel. Then move the repair
                    // rally itself, so a safe alternate lane is actually used.
                    if (!op.relocationSent && state==2) {
                        aiMilitaryMgr.BattleSquadDefense(op.squad,2,-2,op.laneSite);
                        op.relocationSent=true;
                    } else if (op.relocationSent && state==1) op.relocating=false;
                    else if (op.relocationSent && aiMilitaryMgr.BattleSquadPosition(op.squad).SqDistance2D(op.laneSite)<200.0f*200.0f)
                        op.relocating=false;
                }
                if (state==1 && !op.relocating && op.guard==-1 && !op.needsArtillery && !AlternateLane(op)) op.needsArtillery=true;
                if (op.needsArtillery && op.guard==-1) {
                    int arty=aiMilitaryMgr.BattleSquadArtilleryNear(op.site);
                    if (arty<0) for (uint k=0; k<FrontArtySquad::squads.length(); ++k) {
                        FrontArtySquad::Squad@ s=FrontArtySquad::squads[k];
                        int lead=s.leader;
                        // Protect the real lead gun while the rest assembles,
                        // using the same unit when the artillery group departs.
                        if (!s.released) for (uint member=0; member<s.members.length(); ++member) {
                            CCircuitUnit@ u=ai.GetTeamUnit(s.members[member]);
                            if (u !is null && u.circuitDef.id==s.leadDefId) { lead=u.id; break; }
                        }
                        if (lead>=0 && ai.GetTeamUnit(lead) !is null) { arty=-2-lead; break; }
                    }
                    if (arty!=-1) {
                        op.guard=arty; aiMilitaryMgr.BattleSquadDefense(op.squad,3,arty,op.site);
                        Log(op.key+" guarding artillery="+arty);
                    }
                    else if (ai.frame-op.lastArty>=Global::DefensiveGroups::ArtilleryRetrySeconds*SECOND) {
                        op.lastArty=ai.frame;
                        array<string>@ keys=Factory::allFactories.getKeys();
                        for (uint k=0; k<keys.length(); ++k) {
                            CCircuitUnit@ f=null;
                            if (!Factory::allFactories.get(keys[k],@f) || f is null || !UnitHelpers::IsT2VehicleLab(f.circuitDef.GetName())
                                || f.GetBuildProgress()<1.0f || FrontArtySquad::Gathering(f.id)) continue;
                            op.artyFactory=f.id; Log(op.key+" requested front artillery"); break;
                        }
                    }
                }
            }
            if (!op.launched) Muster(op);
        }
    }
    void Load() {
        BotClear();
        while (operations.length()>0) Close(operations.length()-1);
        army.resize(0); nextTick=0; nextDetect=0;
        const array<Id>@ ids=ai.GetOwnedUnitIds();
        for (uint i=0; i<ids.length(); ++i) { CCircuitUnit@ u=ai.GetTeamUnit(ids[i]); if (u !is null) UnitAdded(u); }
    }
}
#include "commander_bot_support.as"
