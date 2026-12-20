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
#include "../world/land_route.as"
#include "../world/porc_front_line.as"
#include "../team/roster.as"
#include "air_emergency_defense.as"

namespace DefensiveGroups {
    const string MSG = "defgrp";
    // committed/committedMetal: every living member of the reporting AI's battlegroup, wherever it stands
    // (owner 2026-12-11 coalition); -1 from an older build (its count at the rally is used instead).
    class Ready { int frame = -1, count = 0, committed = -1; float metal = 0.0f, committedMetal = -1.0f; }
    class Crew { int id = -1, target = -1; IUnitTask@ task; AIFloat3 sent(-1.0f,0.0f,-1.0f); }
    class Operation {
        string key;
        int kind = 0, target = -1, squad = -1, started = -1, seen = -1, leader = -1;
        int launchAt = -1, lastReady = -100000, lastArty = -100000, lane = -1;
        int lastCall = -100000;
        int areaRepairs = 0;   // repair-with-area orders the crew opened (log only)
        int lastCrewLog = -100000;
        int guard = -1, artyFactory = -1;
        array<int> triedLanes;
        bool relocating = false, relocationSent = false, needsArtillery = false;
        AIFloat3 laneSite(-1.0f,0.0f,-1.0f);
        bool launched = false, front = false;
        bool assault = false;
        int lastGantryLog = -100000;
        int recruited = 0;          // kind 2: members this AI ever admitted (standing + produced)
        bool filled = false;        // kind 2: reached BrushMaxMembers once; never recruits again
        int retreatSince = -1;      // kind 2, launched: first frame an enemy commander near it stood past BrushRetreatProgress
        int lostSince = -1;   // kind 1, launched: first frame the commander was not in sight (-1 seen)
        // Owner 2026-12-11 coalition: FRONT lanes answering (0 = the default cap; the leader widens it), the
        // frame of the last widening (or the open), the last standing-unit pull.
        int lanes = 0, widenAt = -1, lastPull = -100000, peakAt = -100000, lastLateGo = -100000, enoughAt = -1;
        int underSince = -1;  // kind 1: first frame the native read the commander as under water (state 3)
        int lastHunt = -100000, lastHuntLog = -100000, hunted = 0;  // owner 2026-12-18 Hunt: last pull, last idle log, units taken
        bool hunter = false;  // owner 2026-12-18: takes only raider groups (no lane squads, standing units or bot requests)
        bool dive = false;    // owner 2026-12-18 Commander Dive (key dive-<commander>): early or lightly escorted commander
        bool releaseAsk = false;  // owner 2026-12-20: a waiting dive lost a member (UnitRemoved); the tick releases it
        AIFloat3 site, home, enemy;
        float enemyMetal = 0.0f;
        int enemyCount = 0, lastStatus = -100000;
        bool antiSpam = false;      // owner 2026-12-11: the push is heavy in Centurion + Pounder (AntiSpamHeavy)
        int antiSpamAt = -100000, antiSpamLog = -100000;
        // Owner 2026-12-18 Deep Push (DeepScan): how far past the boundary toward our start the push stands
        // (0..1, and the deepest seen), and the enemy armed structures standing at it.
        float depth = 0.0f, deepest = 0.0f, porcMetal = 0.0f;
        int porcCount = 0, deepAt = -100000, deepLog = -100000;
        // Owner 2026-12-18 (Moonshine replay): recruits for a launched intercept wait in this gather task until a
        // batch stands at reinforceAt (Hold, ReinforceTick).
        IUnitTask@ reinforce;
        AIFloat3 reinforceAt(-1.0f,0.0f,-1.0f);
        array<int> held;
        int heldLog = -100000;
        // Owner 2026-12-19 (Moonshine replay-copy arena): members lost before launch, rally fall-back steps taken,
        // the rally script last pinned and when (RepinRally).
        int gatherLost = 0, fallSteps = 0, repinAt = -100000;
        AIFloat3 basis(-1.0f,0.0f,-1.0f), pinned(-1.0f,0.0f,-1.0f);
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
    dictionary unreachableInterceptLog;  // commander id -> frame of the last "ignored unreachable" log
    dictionary longPathLog;  // owner 2026-12-16: op key -> frame of the last "skips unit ... long land path" log (int64)
    int nextTick = 0, nextDetect = 0;
    int lastPruneLog = -100000;
    // Owner 2026-12-11 coalition: lane battlegroups this AI made (Intercept Lane Attack, Idle Sweep); a gathering
    // defense operation near one takes it over whole. Pruned when the squad is gone. O(lane squads).
    array<int> laneSquads;
    // Owner 2026-12-12 (Supreme Isthmus lag): this AI's one artillery screen battlegroup (-1 none) and the key
    // its production tickets carry (Global::DefensiveGroups::Screen*).
    int screenSquad = -1;
    const string SCREEN = "artillery-screen";
    // Owner 2026-12-18 artillery halt (Global::DefensiveGroups::ArtyHaltOnDefense): the frame the halt ends (-1 off),
    // the reason it holds, and the frame/answer of the last evaluation (asked by many factories in one frame).
    int artyHaltUntil = -1, artyHaltAsked = -1;
    bool artyHaltCached = false, artyHaltLogged = false;
    string artyHaltWhy = "";
    // Owner 2026-12-19 (Moonshine replay-copy arena): one probe battlegroup (-1 none) sent to identify the
    // unidentified radar dot standing behind a brush push (native row kind 4), its unit, the dot, when it left,
    // when native last reported the dot, and when the next probe may go.
    int probeSquad = -1, probeUnit = -1, probeDot = -1, probeStart = -1, probeSeen = -1, probeNext = 0;
    AIFloat3 probeAt(-1.0f,0.0f,-1.0f);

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
    // A finished T2 vehicle plant (bots=false) or T2 bot lab (bots=true) of ours stands. O(factories).
    bool T2Stands(bool bots=false) {
        array<string>@ keys=Factory::allFactories.getKeys();
        for (uint i=0; i<keys.length(); ++i) {
            CCircuitUnit@ f=null;
            if (Factory::allFactories.get(keys[i],@f) && f !is null && f.GetBuildProgress()>=1.0f
                && (bots ? UnitHelpers::IsT2BotLab(f.circuitDef.GetName()) : UnitHelpers::IsT2VehicleLab(f.circuitDef.GetName()))
                && !Lifecycle::IsRetiring(f)) return true;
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
    // Owner 2026-12-08 (water/mountain reach): seats rank by land route length from their start (LandRoute,
    // their start lab's movement class), and a seat cut off by water or cliffs, or whose route takes over
    // ResponseMaxTravelSeconds, never takes a slot, so the next reachable seat answers instead of a slot that
    // can never send a unit (Brush Guard refused every recruit from it and waited on its 75% muster for ever).
    // Every AI computes the same list: starts are whole elmos (the roster's), sites are whole elmos (Call).
    // `pruned` lists the skipped seats for the log. O(FRONT seats) cached route lookups.
    array<int> Responders(const AIFloat3 &in site, bool vehicle, int lanes=0) { string pruned; return Responders(site,vehicle,pruned,lanes); }
    // lanes > 0 (owner 2026-12-11 coalition): the leader widened the response to this many FRONT lanes.
    array<int> Responders(const AIFloat3 &in site, bool vehicle, string &out pruned, int lanes=0) {
        array<int> ids; array<float> distances;
        pruned="";
        vehicle=vehicle && Global::DefensiveGroups::BrushVehicleOnly;
        const array<string>@ names=@Global::RoleSettings::Front::AirEmergencyDefenseUnits;
        const int maxSeconds=Global::DefensiveGroups::ResponseMaxTravelSeconds;
        const float fallback=Global::DefensiveGroups::ResponseFallbackSpeed;
        float d=0.0f; string why;
        if (Global::AISettings::Role==AiRole::FRONT && !DeadFront(ai.teamId) && (!vehicle || Vehicle(Global::AISettings::StartFactory))) {
            if (LandRoute::Seat(Global::Map::StartPos,Global::AISettings::StartFactory,site,names,maxSeconds,fallback,d,why)
                && !LongPath(Global::Map::StartPos,site,d,why)) {
                ids.insertLast(ai.teamId); distances.insertLast(d);
            } else pruned+=(pruned=="" ? "" : ", ")+ai.teamId+" ("+why+")";
        }
        array<Team::Roster::Entry@>@ entries=Team::Roster::All();
        for (uint i=0; i<entries.length(); ++i) {
            Team::Roster::Entry@ e=entries[i];
            if (e is null || e.teamId==ai.teamId || e.role!=AiRole::FRONT || (vehicle && !Vehicle(e.startFactory))) continue;
            if (DeadFront(e.teamId)) continue;
            if (!LandRoute::Seat(e.startPos,e.startFactory,site,names,maxSeconds,fallback,d,why) || LongPath(e.startPos,site,d,why)) {
                pruned+=(pruned=="" ? "" : ", ")+e.teamId+" ("+why+")";
                continue;
            }
            uint at=0;
            while (at<distances.length() && (distances[at]<d || (distances[at]==d && ids[at]<e.teamId))) ++at;
            distances.insertAt(at,d); ids.insertAt(at,e.teamId);
        }
        const uint cap=uint(AiMax(1,lanes>0 ? lanes : (vehicle ? Global::DefensiveGroups::BrushLanes : Global::DefensiveGroups::InterceptFronts)));
        if (ids.length()>cap) ids.resize(cap);
        return ids;
    }
    // Owner 2026-12-11: a seat whose land route to the site is a long detour (over ResponseMaxDetour x the
    // straight line) does not answer it. Deterministic on every AI: whole-elmo starts and sites. O(1).
    bool LongPath(const AIFloat3 &in start,const AIFloat3 &in site,float route,string &out why) {
        const float ratio=Global::DefensiveGroups::ResponseMaxDetour;
        const float straight=sqrt(LandRoute::Whole(start).SqDistance2D(site));
        if (ratio<=0.0f || straight<Global::DefensiveGroups::ResponseDetourMinDistance || route<=ratio*straight) return false;
        why="long land path "+int(route)+" vs straight "+int(straight);
        return true;
    }
    // A gantry AI (any role) answering an Intercept without a FRONT slot: its start needs a land route to the site.
    bool GantryReaches(const AIFloat3 &in site) {
        return LandRoute::Length(Global::Map::StartPos,site,Lanes::BOT)!=LandRoute::NONE;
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
    // Owner 2026-12-09: the rally RallyBehind behind the site, stepped back toward home while a known enemy
    // armed structure (seen or ghost) reaches it. O(steps x enemy infos), once per operation.
    AIFloat3 SafeRally(const AIFloat3 &in site,const AIFloat3 &in home,const string &in key) {
        return OutOfThreat(NearFront(RallyOutOfPorc(site,home,key),site,key),home,key);
    }
    // Owner 2026-12-18 (Moonshine replay: Commander Intercept rallies 57-544 elmos from 13-22 Centurions, the Brush
    // Guard's 324-400): step toward our start while the threat map shows more than RallyThreatMax surface threat
    // (enemy units and turrets in reach). O(RallyThreatSteps) threat map reads, once per rally.
    AIFloat3 OutOfThreat(const AIFloat3 &in rally,const AIFloat3 &in home,const string &in key) {
        const float maxThreat=Global::DefensiveGroups::RallyThreatMax;
        if (maxThreat<0.0f) return rally;
        const float threat=aiBattle.SurfThreat(rally);
        const float distance=sqrt(rally.SqDistance2D(home));
        if (threat<=maxThreat || distance<1.0f) return rally;
        AIFloat3 p=rally; float back=0.0f, left=threat; int steps=0;
        while (left>maxThreat && steps<Global::DefensiveGroups::RallyThreatSteps && back<distance) {
            back=AiMin(distance,back+Global::DefensiveGroups::RallyPorcStep); ++steps;
            p=AIFloat3(rally.x+(home.x-rally.x)*back/distance,0.0f,rally.z+(home.z-rally.z)*back/distance);
            left=aiBattle.SurfThreat(p);
        }
        Log(key+" rally pulled back "+int(back)+" elmos out of enemy threat ("+int(threat)+" -> "+int(left)+") to ("
            +int(p.x)+","+int(p.z)+")");
        return p;
    }
    // Owner 2026-12-11: at most RallyMaxBehindFront behind our porc front line. Steps of 100 elmos toward the
    // site, stopping RallyMinFromSite short of it and before any step into known enemy porc reach. O(40 x porc).
    AIFloat3 NearFront(const AIFloat3 &in rally,const AIFloat3 &in site,const string &in key) {
        const float maxBehind=Global::DefensiveGroups::RallyMaxBehindFront;
        if (maxBehind<0.0f) return rally;
        bool known=false;
        const float behind=PorcFrontLine::Behind(rally,known);
        if (!known || behind<=maxBehind) return rally;
        const float margin=Global::DefensiveGroups::RallyPorcMargin, maxRange=Global::DefensiveGroups::RallyPorcMaxRange;
        const float distance=sqrt(site.SqDistance2D(rally));
        AIFloat3 p=rally; float moved=0.0f, left=behind;
        while (moved+100.0f<=distance-Global::DefensiveGroups::RallyMinFromSite && moved<4000.0f) {
            const float t=(moved+100.0f)/AiMax(1.0f,distance);
            const AIFloat3 next(rally.x+(site.x-rally.x)*t,0.0f,rally.z+(site.z-rally.z)*t);
            if (aiBattle.EnemyStaticCovering(next,margin,maxRange)>=0) break;
            // owner 2026-12-18: nor into enemy units' reach (OutOfThreat would only pull it back again)
            if (Global::DefensiveGroups::RallyThreatMax>=0.0f && aiBattle.SurfThreat(next)>Global::DefensiveGroups::RallyThreatMax) break;
            p=next; moved+=100.0f;
            bool k=false; left=PorcFrontLine::Behind(p,k);
            if (!k || left<=maxBehind) break;
        }
        if (moved>0.0f) Log(key+" rally moved "+int(moved)+" elmos forward to ("+int(p.x)+","+int(p.z)+"): was "+int(behind)
            +" behind our porc front line, now "+int(left)+" (max "+int(maxBehind)+")");
        return p;
    }
    AIFloat3 RallyOutOfPorc(const AIFloat3 &in site,const AIFloat3 &in home,const string &in key) {
        AIFloat3 p=Behind(site,home,Global::DefensiveGroups::RallyBehind);
        const float margin=Global::DefensiveGroups::RallyPorcMargin, maxRange=Global::DefensiveGroups::RallyPorcMaxRange;
        int porc=aiBattle.EnemyStaticCovering(p,margin,maxRange);
        if (porc<0) return p;
        const string first=aiBattle.DescribeEnemy(porc);
        const float distance=sqrt(site.SqDistance2D(home));
        float back=sqrt(site.SqDistance2D(p));
        int steps=0;
        while (porc>=0 && steps<Global::DefensiveGroups::RallyPorcSteps && back<distance) {
            back=AiMin(distance,back+Global::DefensiveGroups::RallyPorcStep); ++steps;
            // straight along the site-home line (Behind caps at 60% of the way)
            p=AIFloat3(site.x+(home.x-site.x)*back/distance,0.0f,site.z+(home.z-site.z)*back/distance);
            p.x=AiMax(64.0f,AiMin(float(AiTerrainWidth())-64.0f,p.x));
            p.z=AiMax(64.0f,AiMin(float(AiTerrainHeight())-64.0f,p.z));
            porc=aiBattle.EnemyStaticCovering(p,margin,maxRange);
        }
        Log(key+" rally pulled back "+steps+" step(s) to ("+int(p.x)+","+int(p.z)+") out of "+first
            +(porc>=0 ? "; still covered by "+aiBattle.DescribeEnemy(porc) : ""));
        return p;
    }
    bool Eligible(CCircuitUnit@ u,bool allowAir) {
        if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.circuitDef.IsAbleToFly()
            || u.circuitDef.GetBuildSpeed()>0.0f || u.GetBuildProgress()<1.0f) return false;
        // owner 2026-12-07: air emergency squads are battlegroups; Intercept may still take their members
        const bool air=AirEmergencyDefense::Owns(u);
        if ((aiMilitaryMgr.BattleSquadOf(u.id)>=0 && !(allowAir && air)) || CommanderGroup::Owns(u.id) || HeavyLaneGroup::Owns(u.id)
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
    // whole (owner 2026-12-11 coalition): a lane battlegroup taken over whole; the caller checked the fill cap for
    // the whole squad, so neither the mix share nor the fill refuses one of its units.
    bool Add(Operation@ op,CCircuitUnit@ u,bool factoryRecruit=false,bool whole=false) {
        if (!Eligible(u,op.kind==1)) return false;
        // Owner 2026-12-09: long-range launchers stay on their siege job (Swirly Rock 12-08 Ambassadors).
        if (op.kind==1 && !factoryRecruit && Global::DefensiveGroups::InterceptSkip.find(u.circuitDef.GetName())>=0) return false;
        const AIFloat3 at=u.GetPos(ai.frame);
        if (!aiTerrainMgr.CanReachAt(u,op.site,250.0f)) return false;
        // Owner 2026-12-16 circuitous routes: a standing unit whose own land route to the site is a long bypass
        // (LongPath) stays where it is. Routed from the site to the unit's 256-elmo bucket (cached 120 s), in
        // our start lab's movement class.
        if (!factoryRecruit) {
            const float route=LandRoute::Length(op.site,at,LandRoute::ClassOfFactory(Global::AISettings::StartFactory));
            string why;
            if (route>=0.0f && LongPath(at,op.site,route,why)) {
                int64 lastLog=-1000000;
                if (!longPathLog.get(op.key,lastLog) || ai.frame-int(lastLog)>=30*SECOND) {
                    longPathLog.set(op.key,int64(ai.frame));
                    Log(op.key+" skips unit="+u.id+" ("+u.circuitDef.GetName()+") at "+int(at.x)+","+int(at.z)+": "+why);
                }
                return false;
            }
        }
        // Owner 2026-12-08: no unit type over MixMaxShare of the group. A factory recruit was
        // counted as pending when it was queued, so only standing/gifted units are checked here.
        if (!factoryRecruit && !whole && !MixAllows(op,u.circuitDef.GetName())) return false;
        // Mix test 2026-12-08 (Forge, team 11: brush-9 filled at 45 at 17:31, then 80 more units joined by
        // 32:00 through MilitaryTask): a filled Brush Guard takes no standing unit on any path. A factory
        // recruit's ticket was already counted against the cap, so it still joins.
        if (!factoryRecruit && !whole && op.kind==2 && BrushFull(op)) return false;
        // an air emergency member leaves its battlegroup first, or the add is refused (one squad per unit)
        if (op.kind==1 && AirEmergencyDefense::Owns(u)) {
            if (aiMilitaryMgr.BattleSquadSize(op.squad)<0) return false;
            DetachAir(u);
        }
        if (!aiMilitaryMgr.BattleSquadAdd(op.squad,u)) return false;
        op.members.insertLast(u.id);
        if (op.kind==2 && !Light(u.circuitDef.GetName())) ++op.recruited;   // owner 2026-12-11: light units are free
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
    // A standing unit a Brush Guard takes: the response lists, and with Coalition (owner 2026-12-11, "combined
    // armies ... with their full units") the MixFill fighters too (Mace, Centurion, Thug, ...).
    bool StandingType(const string &in n) {
        return BrushUnit(n) || (Global::DefensiveGroups::Coalition && Global::DefensiveGroups::MixFill.find(n)>=0);
    }
    // ---- Coalition (owner 2026-12-11). Every helper is O(operations) or O(operations x members). ----
    // FRONT lanes the operation answers with: the leader's widened count, else the default cap.
    int LanesOf(Operation@ op) {
        return op.lanes>0 ? op.lanes : AiMax(1,op.kind==2 && Global::DefensiveGroups::BrushVehicleOnly
            ? Global::DefensiveGroups::BrushLanes : Global::DefensiveGroups::InterceptFronts);
    }
    // Another operation of ours shares this squad.
    bool Shared(Operation@ op) {
        for (uint i=0; i<operations.length(); ++i) if (operations[i] !is op && operations[i].squad==op.squad) return true;
        return false;
    }
    // The operation that drives a squad's defense mode, crew and relocation: a Commander Intercept first
    // (commander protection outranks Brush Guard), else the earliest opened. null: none.
    // The first Brush Guard sharing a squad: the one whose repair crew serves it.
    Operation@ SquadCrewOwner(int squad) {
        for (uint i=0; i<operations.length(); ++i) if (operations[i].squad==squad && operations[i].kind==2) return operations[i];
        return null;
    }
    Operation@ Host(int squad) {
        Operation@ best=null;
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ o=operations[i];
            if (o.squad!=squad) continue;
            if (best is null || (o.kind==1 && best.kind!=1)) @best=o;
        }
        return best;
    }
    // Our operation nearest `site` within CoalitionRadius whose squad still stands and that has not become a
    // Frontline Assault; null with Coalition off.
    Operation@ Nearby(const AIFloat3 &in site,bool dive=false) {
        if (!Global::DefensiveGroups::Coalition) return null;
        const float r=Global::DefensiveGroups::CoalitionRadius;
        Operation@ best=null; float nearest=r*r;
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ o=operations[i];
            if (o.assault || o.dive!=dive || o.squad<0 || aiMilitaryMgr.BattleSquadSize(o.squad)<0) continue;   // a Commander Dive keeps its own battlegroup
            const float d=o.site.SqDistance2D(site);
            if (d<=nearest) { nearest=d; @best=o; }
        }
        return best;
    }
    // Owner 2026-12-11: "The brush guard should be merged into a commander intercept battle group if a commander
    // is detected among the attackers, so that the enemy commander is engaged appropriately." A new squad from
    // the intercept template takes every member of the Brush Guard squad, every operation sharing the old squad
    // moves to it, and a launched squad stays launched. -1: nothing moved (the caller shares the old squad).
    // O(operations x members).
    int ToIntercept(int old,int target,const AIFloat3 &in site,const string &in key,bool &out launched) {
        launched=false;
        if (!BattleSquads::Has(Global::DefensiveGroups::InterceptTemplate)) return -1;
        for (uint k=0; k<operations.length(); ++k) if (operations[k].squad==old && operations[k].launched) launched=true;
        const AIFloat3 at=aiMilitaryMgr.BattleSquadPosition(old);
        const int squad=aiMilitaryMgr.BattleSquadCreate(Global::DefensiveGroups::InterceptTemplate,"Commander Intercept",
            at.x>=0.0f ? at : SafeRally(site,Global::Map::StartPos,key));
        if (squad<0) return -1;
        aiMilitaryMgr.BattleSquadDefense(squad,1,target,site);
        array<CCircuitUnit@> units; array<int> ids;
        for (uint k=0; k<operations.length(); ++k) {
            Operation@ o=operations[k];
            if (o.squad!=old) continue;
            for (uint i=0; i<o.members.length(); ++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(o.members[i]);
                if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=old || ids.find(u.id)>=0) continue;
                units.insertLast(u); ids.insertLast(u.id);
            }
        }
        int moved=0;
        for (uint i=0; i<units.length(); ++i) {
            CCircuitUnit@ u=units[i];
            if (!aiMilitaryMgr.BattleSquadRemove(old,u)) continue;
            const bool ok=aiMilitaryMgr.BattleSquadAdd(squad,u) || aiMilitaryMgr.BattleSquadAdd(old,u);
            if (!ok) continue;
            IUnitTask@ route=aiMilitaryMgr.BattleSquadTask(u);
            if (route !is null && u.task !is route) aiMilitaryMgr.TransferUnit(u,route);
            if (aiMilitaryMgr.BattleSquadOf(u.id)==squad) ++moved;
        }
        if (moved==0 && units.length()>0) { aiMilitaryMgr.BattleSquadRelease(squad); return -1; }
        string keys;
        for (uint k=0; k<operations.length(); ++k) if (operations[k].squad==old) {
            operations[k].squad=squad; keys+=(keys=="" ? "" : ",")+operations[k].key;
        }
        if (launched) aiMilitaryMgr.BattleSquadLaunch(squad);
        if (aiMilitaryMgr.BattleSquadSize(old)<=0) aiMilitaryMgr.BattleSquadRelease(old);
        Log("coalition: commander "+target+" among the attackers; "+keys+" battlegroup squad="+old+" merged into Commander Intercept squad="
            +squad+" for "+key+" ("+moved+" of "+units.length()+" unit(s)"+(launched ? ", launched" : "")+")");
        return squad;
    }
    // The squad's living members of every operation sharing it: at the rally (count, metal) and anywhere
    // (committed). O(operations x members).
    void Strength(int squad,const AIFloat3 &in rally,int &out count,float &out metal,int &out committed,float &out committedMetal) {
        count=0; metal=0.0f; committed=0; committedMetal=0.0f;
        for (uint k=0; k<operations.length(); ++k) {
            Operation@ o=operations[k];
            if (o.squad!=squad) continue;
            for (uint i=0; i<o.members.length(); ++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(o.members[i]);
                if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=squad) continue;
                ++committed; committedMetal+=u.circuitDef.costM;
                if (u.GetPos(ai.frame).SqDistance2D(rally)>350.0f*350.0f) continue;
                ++count; metal+=u.circuitDef.costM;
            }
        }
    }
    // After `op` left `operations`: the members it admitted go to the operation still sharing its squad, which
    // then drives it. False: no operation shares it (the caller releases or converts the squad).
    bool HandOver(Operation@ op,const string &in why) {
        Operation@ heir=Host(op.squad);
        if (heir is null) return false;
        int moved=0;
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=op.squad || heir.members.find(u.id)>=0) continue;
            heir.members.insertLast(u.id); ++moved;
        }
        Log(op.key+" ended ("+why+"): squad="+op.squad+" stays with "+heir.key+", "+moved+" of its unit(s) with it");
        return true;
    }
    // Standing recruitment near the site (two passes: a type refused over MixMaxShare on the first pass can
    // join once other types came in). O(2 x army x members).
    int Standing(Operation@ op) {
        const float radius=Global::DefensiveGroups::Coalition ? Global::DefensiveGroups::CoalitionPullRadius : 5000.0f;
        int added=0;
        for (int pass=0; pass<2; ++pass) for (uint i=0; i<army.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
            if (u is null || (op.kind==2 && !StandingType(u.circuitDef.GetName()))) continue;
            if (aiMilitaryMgr.BattleSquadOf(u.id)==op.squad) continue;
            // Standing units near the threatened front; production can reinforce from farther away.
            if (u.GetPos(ai.frame).SqDistance2D(op.site)>radius*radius) continue;
            if (BrushFull(op)) return added;
            if (Add(op,u)) ++added;
        }
        return added;
    }
    // Lane battlegroups of ours standing within CoalitionRadius of the site join whole, or not at all (a Brush
    // Guard with no room left for the whole squad leaves it). O(lane squads x army).
    void Absorb(Operation@ op) {
        const float radius=Global::DefensiveGroups::CoalitionRadius;
        const int cap=Global::DefensiveGroups::BrushMaxMembers;
        for (int k=int(laneSquads.length())-1; k>=0; --k) {
            const int squad=laneSquads[uint(k)];
            const int size=aiMilitaryMgr.BattleSquadSize(squad);
            if (size<0) { laneSquads.removeAt(uint(k)); continue; }
            if (size==0 || squad==op.squad) continue;
            const AIFloat3 at=aiMilitaryMgr.BattleSquadPosition(squad);
            if (at.x<0.0f || at.SqDistance2D(op.site)>radius*radius) continue;
            if (op.kind==2 && cap>0 && (op.filled || op.recruited+PendingAll(op,true)+size>cap)) continue;
            array<CCircuitUnit@> units;
            for (uint i=0; i<army.length(); ++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
                if (u !is null && aiMilitaryMgr.BattleSquadOf(u.id)==squad) units.insertLast(u);
            }
            int moved=0;
            for (uint i=0; i<units.length(); ++i) {
                CCircuitUnit@ u=units[i];
                if (!aiMilitaryMgr.BattleSquadRemove(squad,u)) continue;
                if (Add(op,u,false,true)) { ++moved; continue; }
                // refused (out of reach, a skipped launcher): back to its lane battlegroup
                if (aiMilitaryMgr.BattleSquadAdd(squad,u)) {
                    IUnitTask@ route=aiMilitaryMgr.BattleSquadTask(u);
                    if (route !is null && u.task !is route) aiMilitaryMgr.TransferUnit(u,route);
                }
            }
            Log(op.key+" coalition takes lane battlegroup squad="+squad+": "+moved+" of "+units.length()+" unit(s)");
            if (aiMilitaryMgr.BattleSquadSize(squad)==0) { aiMilitaryMgr.BattleSquadRelease(squad); laneSquads.removeAt(uint(k)); }
        }
    }
    // While gathering, every CoalitionPullSeconds: whole lane battlegroups, then standing fighters. The squad's
    // driving operation only. O(lane squads x army + 2 x army x members).
    void Pull(Operation@ op) {
        if (!Global::DefensiveGroups::Coalition || ai.frame-op.lastPull<Global::DefensiveGroups::CoalitionPullSeconds*SECOND) return;
        op.lastPull=ai.frame;
        Absorb(op);
        const int added=Standing(op);
        if (added>0) Log(op.key+" coalition pulls "+added+" standing unit(s) within "+int(Global::DefensiveGroups::CoalitionPullRadius)+" of the site");
    }
    // ---- Commander Dive (owner 2026-12-18, Global::DefensiveGroups::CommanderDive). ----
    // Raider groups are this AI's native RAID / ATTACK fighter tasks (FrontTankMass and FrontOpener waves after
    // their gather, native raid squads) and the open FrontOpener mass batch still gathering at its lab. A group
    // whose centre is within HuntRadius of an open Commander Dive's commander joins that battlegroup whole.
    // Cost: O(army + groups x army-in-group) per DivePullSeconds per Commander Dive; no allocation outside the
    // scan's local arrays (bounded by the army index).
    bool HuntOn() { return Enabled() && Global::DefensiveGroups::CommanderDive && Global::DefensiveGroups::DiveMapShare>0.0f; }
    float HuntRadius() { return Global::DefensiveGroups::DiveMapShare*float(AiMax(AiTerrainWidth(),AiTerrainHeight())); }
    // 1 RAID, 2 ATTACK, 3 a gathering FrontOpener mass batch; 0 not a raider group.
    int RaidKind(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null) return 0;
        IUnitTask@ t=u.task;
        if (t is null || t.IsExternalControlled() || t.GetType()!=int(Task::Type::FIGHTER)) return 0;
        if (!FrontOpener::closed && FrontOpener::mass && FrontOpener::gather is t) return 3;
        IFighterTask@ ft=cast<IFighterTask>(t);
        if (ft is null) return 0;
        const Task::FightType f=Task::FightType(ft.GetFightType());
        if (f==Task::FightType::RAID) return 1;
        if (f==Task::FightType::ATTACK) return 2;
        return 0;
    }
    // This AI's raider groups, one entry per task: kind, centre and member ids (flattened: ids[first[g]..]). O(army x groups).
    void RaidGroups(array<IUnitTask@> &out tasks,array<int> &out kinds,array<AIFloat3> &out centres,array<int> &out first,array<int> &out ids) {
        tasks.resize(0); kinds.resize(0); centres.resize(0); first.resize(0); ids.resize(0);
        array<int> owner; array<float> sx,sz; array<int> n;
        for (uint i=0; i<army.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
            const int kind=RaidKind(u);
            if (kind==0 || !Eligible(u,false)) continue;
            IUnitTask@ t=u.task;
            int g=-1;
            for (uint k=0; k<tasks.length(); ++k) if (tasks[k] is t) { g=int(k); break; }
            if (g<0) { g=int(tasks.length()); tasks.insertLast(t); kinds.insertLast(kind); sx.insertLast(0.0f); sz.insertLast(0.0f); n.insertLast(0); }
            const AIFloat3 at=u.GetPos(ai.frame);
            sx[uint(g)]+=at.x; sz[uint(g)]+=at.z; ++n[uint(g)];
            owner.insertLast(g); ids.insertLast(u.id);
        }
        // regroup ids by group so a caller walks one group's members contiguously
        array<int> sorted; sorted.reserve(ids.length());
        for (uint g=0; g<tasks.length(); ++g) {
            first.insertLast(int(sorted.length()));
            centres.insertLast(AIFloat3(sx[g]/float(AiMax(1,n[g])),0.0f,sz[g]/float(AiMax(1,n[g]))));
            for (uint i=0; i<ids.length(); ++i) if (owner[i]==int(g)) sorted.insertLast(ids[i]);
        }
        first.insertLast(int(sorted.length()));
        ids=sorted;
    }
    // Has this AI a raider group within HuntRadius of `site`? (a non-responder then opens its share). O(army x groups).
    bool HuntInRange(const AIFloat3 &in site) {
        if (!HuntOn()) return false;
        array<IUnitTask@> tasks; array<int> kinds,first,ids; array<AIFloat3> centres;
        RaidGroups(tasks,kinds,centres,first,ids);
        const float r=HuntRadius();
        for (uint g=0; g<centres.length(); ++g) if (centres[g].SqDistance2D(site)<=r*r) return true;
        return false;
    }
    string RaidKindName(int kind) { return kind==1 ? "raid" : (kind==2 ? "attack" : "gathering batch"); }
    // Every DivePullSeconds, the Commander Dive driving its squad takes this AI's raider groups within HuntRadius
    // of the commander, whole, before and after launch. A gathering FrontOpener mass batch closes (FrontOpener::
    // HandOver cancels its unstarted recruits) once its gathered units joined, as AirEmergencyDefense::TakeBatch.
    void Hunt(Operation@ op) {
        if (!HuntOn() || !op.dive || op.squad<0 || ai.frame-op.lastHunt<Global::DefensiveGroups::DivePullSeconds*SECOND) return;
        op.lastHunt=ai.frame;
        if (aiMilitaryMgr.BattleSquadSize(op.squad)<0) return;
        array<IUnitTask@> tasks; array<int> kinds,first,ids; array<AIFloat3> centres;
        RaidGroups(tasks,kinds,centres,first,ids);
        const float r=HuntRadius();
        for (uint g=0; g<tasks.length(); ++g) {
            const float d=sqrt(centres[g].SqDistance2D(op.site));
            if (d>r) continue;
            int moved=0, size=first[g+1]-first[g]; string names;
            for (int k=first[g]; k<first[g+1]; ++k) {
                CCircuitUnit@ u=ai.GetTeamUnit(ids[uint(k)]);
                if (u is null) continue;
                if (Add(op,u,false,true)) {
                    ++moved; ++op.hunted;
                    if (moved<=4) names+=(names=="" ? "" : ", ")+u.circuitDef.GetName();
                }
            }
            if (kinds[g]==3 && moved>0) {
                const int cancelled=FrontOpener::HandOver();
                if (cancelled>0) Log(op.key+" hunt: gathering batch closed, "+cancelled+" unstarted recruit(s) cancelled");
            }
            if (moved>0 || ai.frame-op.lastHuntLog>=30*SECOND) {
                if (moved==0) op.lastHuntLog=ai.frame;
                Log(op.key+" hunt: "+RaidKindName(kinds[g])+" group of "+size+" at ("+int(centres[g].x)+","+int(centres[g].z)+") "
                    +int(d)+" elmos from commander "+op.target+" (radius "+int(r)+"): "+moved+" join squad="+op.squad
                    +(names!="" ? " ("+names+(moved>4 ? ", ..." : "")+")" : "")+(op.launched ? " after launch" : "")
                    +"; hunted so far "+op.hunted);
            }
        }
    }
    string CallMessage(Operation@ op) {
        return MSG+"|call|"+op.key+"|"+op.kind+"|"+op.target+"|"+op.site.x+"|"+op.site.z+"|"+op.enemyMetal+"|"+op.started+"|"+op.enemyCount
            +(Global::DefensiveGroups::Coalition ? "|"+op.lanes : "");
    }
    // Owner 2026-12-18: a Commander Dive is called alongside an intercept before DiveEarlySeconds or on a commander
    // escorted by at most DiveMaxEscort armed ground units.
    bool DiveWanted(int count) {
        return HuntOn() && (ai.frame<Global::DefensiveGroups::DiveEarlySeconds*SECOND || count<=Global::DefensiveGroups::DiveMaxEscort);
    }
    // ---- Dive restock (owner 2026-12-20, settings DiveKillRaiders/DiveKillCounts/DiveRestock). Each helper is
    // O(kinds x (members + tickets)) or O(members), asked once per factory ask and once a second per dive. ----
    // Index in DiveKillRaiders of the dive's raider: the kind most of our living members are, else the first that
    // factory `f` builds (f null: none). -1: no such raider.
    int DiveKind(Operation@ op,CCircuitUnit@ f) {
        const array<string>@ kinds=@Global::DefensiveGroups::DiveKillRaiders;
        int best=-1, most=0;
        for (uint k=0; k<kinds.length(); ++k) {
            const int have=Count(op,kinds[k],false);
            if (have>most) { most=have; best=int(k); }
        }
        if (best>=0 || f is null || f.circuitDef is null) return best;
        for (uint k=0; k<kinds.length(); ++k) {
            CCircuitDef@ d=ai.GetCircuitDef(kinds[k]);
            if (d !is null && f.circuitDef.CanBuild(d)) return int(k);
        }
        return -1;
    }
    // The raiders that kill the dive's commander (DiveKillCounts of its kind; with no member yet, the kind our
    // factories build). 0: restock off or no kill raider (the escort gate then applies).
    int DiveNeed(Operation@ op) {
        if (!Global::DefensiveGroups::DiveRestock) return 0;
        int kind=DiveKind(op,null);
        if (kind<0) {
            const array<string>@ keys=Factory::allFactories.getKeys();
            for (uint k=0; k<keys.length() && kind<0; ++k) {
                CCircuitUnit@ f=null;
                if (Factory::allFactories.get(keys[k],@f) && f !is null) kind=DiveKind(op,f);
            }
        }
        const array<int>@ counts=@Global::DefensiveGroups::DiveKillCounts;
        return kind<0 || uint(kind)>=counts.length() ? 0 : AiMax(0,counts[uint(kind)]);
    }
    // Raiders committed to the dive: our living members plus orders, and each ally's last report (within 10 s).
    int DiveCommitted(Operation@ op) {
        int total=MixTotal(op);
        const array<string>@ keys=op.ready.getKeys();
        const string mine=""+ai.teamId;
        for (uint i=0; i<keys.length(); ++i) {
            Ready@ ready=null;
            if (keys[i]==mine || !op.ready.get(keys[i],@ready) || ready is null || ai.frame-ready.frame>10*SECOND) continue;
            total+=ready.committed>=0 ? ready.committed : ready.count;
        }
        return total;
    }
    // The factory of ours that built most of the dive's living `n` raiders (CCircuitUnit::GetProducerId); -1: none left.
    int DiveOrigin(Operation@ op,const string &in n) {
        array<int> ids, built;
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=op.squad || u.circuitDef.GetName()!=n) continue;
            const int producer=u.GetProducerId();
            if (producer<0) continue;
            const int at=ids.find(producer);
            if (at<0) { ids.insertLast(producer); built.insertLast(1); } else ++built[uint(at)];
        }
        int best=-1, most=0;
        for (uint k=0; k<ids.length(); ++k) {
            CCircuitUnit@ f=ai.GetTeamUnit(ids[k]);
            if (f !is null && ai.IsOwnedUnit(f) && built[k]>most) { most=built[k]; best=ids[k]; }
        }
        return best;
    }
    // The raider factory `f` builds for a waiting dive short of its kill count, "" none. Only the originating
    // factory restocks; any of our factories that builds the raider when that one is gone.
    string DiveRestockName(Operation@ op,CCircuitUnit@ f) {
        if (!op.dive || op.launched || !Global::DefensiveGroups::DiveRestock || op.squad<0 || f is null || f.circuitDef is null
            || aiMilitaryMgr.BattleSquadSize(op.squad)<0 || Host(op.squad) !is op) return "";
        const int kind=DiveKind(op,f);
        if (kind<0) return "";
        const string n=Global::DefensiveGroups::DiveKillRaiders[uint(kind)];
        CCircuitDef@ d=ai.GetCircuitDef(n);
        if (d is null || !f.circuitDef.CanBuild(d)) return "";
        const int origin=DiveOrigin(op,n);
        if (origin>=0 && origin!=f.id) return "";
        const int need=DiveNeed(op);
        return need>0 && DiveCommitted(op)<need ? n : "";
    }
    // Owner 2026-12-20: `op` (new, not yet in operations) replaces the old dive `old` on its squad.
    void TakeOverDive(Operation@ op,Operation@ old) {
        const int index=operations.findByRef(old);
        if (index>=0) operations.removeAt(uint(index));
        op.squad=old.squad; op.launched=old.launched; op.launchAt=old.launchAt; op.lostSince=old.lostSince;
        op.basis=old.basis; op.pinned=old.pinned; op.fallSteps=old.fallSteps; op.gatherLost=old.gatherLost;
        op.hunted=old.hunted; op.lastHunt=old.lastHunt;
        for (uint i=0; i<old.members.length(); ++i) if (op.members.find(old.members[i])<0) op.members.insertLast(old.members[i]);
        for (uint i=0; i<tickets.length(); ++i) if (tickets[i].key==old.key) tickets[i].key=op.key;
        @op.reinforce=old.reinforce; op.reinforceAt=old.reinforceAt; op.held=old.held;
        for (uint i=0; i<old.crew.length(); ++i) op.crew.insertLast(old.crew[i]);
        operations.insertLast(op);
        aiMilitaryMgr.BattleSquadDefense(op.squad,1,op.target,op.site);
    }
    Operation@ Open(int kind,int target,const AIFloat3 &in site,float metal,int count,int started,int leader,const string &in key,int lanes=0,bool dive=false) {
        Operation@ op=Find(key);
        if (op !is null) {
            op.site=site; op.seen=ai.frame;
            // Coalition: an escort that steps out of sight for a moment is still there. Before launch keep the
            // biggest estimate seen in the last CoalitionEnemyHoldSeconds, so 5 units never go at 21 that vanished.
            const bool hold=Global::DefensiveGroups::Coalition && !op.launched
                && ai.frame-op.peakAt<Global::DefensiveGroups::CoalitionEnemyHoldSeconds*30;
            if (!hold || (count>=op.enemyCount && metal>=op.enemyMetal)) op.peakAt=ai.frame;
            if (!hold) { op.enemyMetal=metal; op.enemyCount=count; }
            else { op.enemyMetal=AiMax(op.enemyMetal,metal); op.enemyCount=AiMax(op.enemyCount,count); }
            if (lanes>op.lanes) op.lanes=lanes;
            return op;
        }
        string prunedSeats;
        const array<int> fronts=Responders(site,kind==2,prunedSeats,lanes);
        const bool mine=fronts.find(ai.teamId)>=0;
        // owner 2026-12-16: say why our own seat does not answer (a long land path, no route, too slow)
        if (!mine && prunedSeats.findFirst(""+ai.teamId+" (")>=0 && ai.frame-lastPruneLog>=30*SECOND) {
            lastPruneLog=ai.frame;
            Log((kind==1 ? "intercept" : "brush")+" "+key+" at ("+int(site.x)+","+int(site.z)+"): our seat does not answer; seats skipped: "+prunedSeats);
        }
        // Owner 2026-12-18 Commander Dive: any seat opens its share when one of its raider groups stands within
        // HuntRadius of the commander (the caller checked HuntInRange, or leads the call); it brings only those groups.
        const bool hunter=dive && kind==1;
        if (!mine && !hunter && (kind!=1 || !HasGantry() || !GantryReaches(site))) return null;
        if (kind==1) {
            bool reachable=false, tested=false;
            for (uint i=0;i<army.length() && !reachable;++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
                if (u is null || !Eligible(u,true) || u.circuitDef is null) continue;
                tested=true;
                if (aiTerrainMgr.CanReachAt(u,site,Global::DefensiveGroups::InterceptReachRadius)) reachable=true;
            }
            // 2026-12-18 Moonshine arena: a push that kills our whole lane army first left nothing to test the path
            // with, so the intercept never opened and the factories (held for it) never built: no answer at all. With
            // no eligible unit, our own ground commander tests the path (the factories build ground units for it).
            if (!tested && Global::DefensiveGroups::InterceptReachByCommander) {
                CCircuitUnit@ c=Builder::GetCommander();
                if (c !is null && c.circuitDef !is null && !c.circuitDef.IsAbleToFly()
                    && aiTerrainMgr.CanReachAt(c,site,Global::DefensiveGroups::InterceptReachRadius)) {
                    reachable=true;
                    Log("intercept target="+target+" reach tested by our commander (no eligible unit left)");
                }
            }
            if (!reachable) {
                // 2026-12-13: Salt Reef headless logged the same commander ~100 times; once per target per 30 s.
                int64 lastLog=-1000000;
                if (!unreachableInterceptLog.get(""+target,lastLog) || ai.frame-int(lastLog)>=30*30) {
                    unreachableInterceptLog.set(""+target,int64(ai.frame));
                    Log("ignored unreachable commander intercept target="+target
                        +" at "+int(site.x)+","+int(site.z));
                }
                return null;
            }
        }
        const string tmpl=kind==1 ? Global::DefensiveGroups::InterceptTemplate : Global::DefensiveGroups::BrushTemplate;
        if (!BattleSquads::Has(tmpl)) return null;
        @op=Operation(); op.kind=kind; op.target=target; op.key=key; op.site=site;
        op.enemyMetal=metal; op.enemyCount=count; op.started=started; op.seen=ai.frame; op.leader=leader; op.front=mine; op.fronts=fronts;
        op.lanes=lanes; op.widenAt=ai.frame; op.lastPull=ai.frame; op.peakAt=ai.frame; op.hunter=hunter; op.dive=hunter;
        Axes(op.home,op.enemy);
        // Owner 2026-12-11 coalition: one battlegroup per AI per front. Near an operation we already answer, the
        // new one shares that squad (its own key, leader and ready reports; Host decides who drives it).
        Operation@ near=Nearby(site,dive);
        if (near !is null && hunter && near.dive) {
            // Owner 2026-12-20: "Only a new dive can take over an old dive" (Nearby never gives a dive to anything
            // else, nor anything else to a dive). The new dive takes the old one's battlegroup, members, orders,
            // rally and launch state and drives it at its own commander; the old dive ends without an end message
            // (each ally takes over its own copy when the new call reaches it). O(operations + members + tickets).
            TakeOverDive(op,near);
            Log("dive takeover: "+key+" takes the battlegroup of "+near.key+" squad="+op.squad+" ("+op.members.length()+" member(s), "
                +(op.launched ? "launched" : "waiting")+", "+int(sqrt(near.site.SqDistance2D(site)))+" elmos apart)");
        } else if (near !is null) {
            op.squad=near.squad;
            // Owner 2026-12-11: a commander among the attackers turns the Brush Guard battlegroup into a
            // Commander Intercept battlegroup.
            Operation@ host=Host(near.squad);
            if (kind==1 && host !is null && host.kind==2 && Global::DefensiveGroups::InterceptMergesBrush) {
                bool launched=false;
                const int merged=ToIntercept(near.squad,target,site,key,launched);
                if (merged>=0) { op.squad=merged; op.launched=launched; }
            }
            operations.insertLast(op);
            // Owner 2026-12-19: the operation that now drives an unlaunched shared squad keeps its pinned rally.
            if (!op.launched && near.basis.x>=0.0f && Host(op.squad) is op) {
                op.basis=near.basis; op.pinned=near.pinned; op.fallSteps=near.fallSteps; op.gatherLost=near.gatherLost;
            }
            Log("coalition: "+key+" shares the battlegroup of "+near.key+" squad="+op.squad+" ("+int(sqrt(near.site.SqDistance2D(site)))
                +" elmos apart; driven by "+Host(op.squad).key+")");
        } else {
            const AIFloat3 rally=SafeRally(site,Global::Map::StartPos,key);
            op.squad=aiMilitaryMgr.BattleSquadCreate(tmpl,hunter ? "Commander Dive" : (kind==1 ? "Commander Intercept" : "Brush Guard"),rally);
            if (op.squad<0) return null;
            op.basis=rally; op.pinned=rally;
            aiMilitaryMgr.BattleSquadDefense(op.squad,kind,target,site);
            operations.insertLast(op);
        }
        if (!hunter) { Absorb(op); Standing(op); }   // a hunter brings only its raider groups
        Hunt(op);
        Log("opened "+key+" squad="+op.squad+" members="+op.members.length()+" target="+target
            +(Global::DefensiveGroups::Coalition ? " lanes="+LanesOf(op) : "")+(hunter ? " (Commander Dive: raider groups only)" : ""));
        return op;
    }
    void Call(int kind,int target,const AIFloat3 &in siteIn,float metal,int count) {
        // Whole elmos: the call message carries the same site every AI ranks the responders on.
        const AIFloat3 site=LandRoute::Whole(siteIn);
        string pruned;
        const array<int> fronts=Responders(site,kind==2,pruned);
        if (pruned!="" && ai.frame-lastPruneLog>=30*SECOND) {
            lastPruneLog=ai.frame;
            Log((kind==1 ? "intercept" : "brush")+" at ("+int(site.x)+","+int(site.z)+"): seats skipped: "+pruned
                +"; responders "+(fronts.length()==0 ? "none" : ""+fronts[0]+(fronts.length()>1 ? ","+fronts[1] : "")));
        }
        if (fronts.length()==0 || fronts[0]!=ai.teamId) return;
        // A lane-wide Brush Guard remains one operation even as the pressure anchor moves.
        const string key=kind==1 ? "comm-"+target : "brush-"+fronts[0];
        Operation@ op=Open(kind,target,site,metal,count,ai.frame,ai.teamId,key);
        if (op is null) return;
        AiSendMessage(CallMessage(op));
        // Owner 2026-12-18 Commander Dive: the first responder also leads the dive on an early or lightly escorted
        // commander (or one already open); its raider groups and every other AI's in range join it.
        if (kind==1 && (Find("dive-"+target) !is null || DiveWanted(count))) {
            Operation@ dive=Open(kind,target,site,metal,count,ai.frame,ai.teamId,"dive-"+target,0,true);
            if (dive !is null) AiSendMessage(CallMessage(dive));
        }
    }
    bool Handle(const string &in msg,int from) {
        if (msg.findFirst(MSG+"|")!=0) return false;
        const array<string>@ p=msg.split("|");
        if (p.length()<3) return true;
        if (BotMessage(p,from)) return true;
        // p[9], the attacking escort count, was added 2026-12-06; a 9-field call is an older build.
        // p[10], the leader's coalition lane count, was added 2026-12-11.
        if (p[1]=="call" && (p.length()==9 || p.length()==10 || p.length()==11)) {
            const int kind=parseInt(p[3]);
            const AIFloat3 at(parseFloat(p[5]),0.0f,parseFloat(p[6]));
            const int lanes=p.length()==11 ? parseInt(p[10]) : 0;
            const array<int> fronts=Responders(at,kind==2,lanes);
            Team::Roster::Entry@ sender=Team::Roster::Get(from);
            if ((kind!=1 && kind!=2) || fronts.length()==0 || sender is null || sender.role!=AiRole::FRONT) return true;
            Operation@ existing=Find(p[2]);
            if (existing !is null && existing.leader!=from) return true;
            // Owner 2026-12-18 Commander Dive: any AI with a raider group within HuntRadius opens its share.
            const bool dive=kind==1 && p[2].findFirst("dive-")==0;
            // Owner 2026-12-20: or an old dive of ours stands near it, which the new dive takes over.
            if (dive && existing is null && !HuntInRange(at) && Nearby(at,true) is null) return true;
            Open(kind,parseInt(p[4]),at,parseFloat(p[7]),p.length()>=10 ? parseInt(p[9]) : 0,parseInt(p[8]),from,p[2],lanes,dive);
        } else {
            Operation@ op=Find(p[2]);
            if (op is null) return true;
            if (p[1]=="ready" && (p.length()==5 || p.length()==7)) {
                Ready@ ready=Ready(); ready.frame=ai.frame; ready.count=parseInt(p[3]); ready.metal=parseFloat(p[4]);
                if (p.length()==7) { ready.committed=parseInt(p[5]); ready.committedMetal=parseFloat(p[6]); }
                op.ready.set(""+from,@ready);
                // Owner 2026-12-11 (Hera headless: a FRONT opened brush-1 after it had launched, grew it to 45 units
                // and held them 20 min waiting for a go that had already gone). A responder still mustering after
                // we launched missed the go: repeat it so it joins the fight now.
                if (Global::DefensiveGroups::Coalition && op.leader==ai.teamId && op.launched && from!=ai.teamId
                    && ready.committed!=0 && ai.frame-op.lastLateGo>=3*SECOND   // an empty squad has nothing to send
                    // Owner 2026-12-18 (Thermal Shock): a late responder goes in a batch, not one unit at a time.
                    && (Global::DefensiveGroups::LateBatchMin<=0
                        || ready.count>=AiMin(Global::DefensiveGroups::LateBatchMin,ready.committed>=0 ? ready.committed : ready.count))) {
                    op.lastLateGo=ai.frame;
                    AiSendMessage(MSG+"|go|"+op.key+"|"+AiMax(ai.frame,op.launchAt));
                    Log(op.key+" coalition: team "+from+" still musters after the go; sends it in now");
                }
            } else if (p[1]=="go" && p.length()==4 && from==op.leader && !op.launched) {
                // Repeated gos (late-joiner repeats, the intercept heartbeat) never push a set clock later: a
                // Brush Guard waiting CoalitionCrewWaitSeconds past it would otherwise wait for ever.
                const int at=AiMax(ai.frame,parseInt(p[3]));
                if (op.launchAt<0 || at<op.launchAt) op.launchAt=at;
            } else if (p[1]=="launched" && p.length()==3 && Global::DefensiveGroups::Coalition
                && op.leader==ai.teamId && op.launchAt<0 && from!=ai.teamId) {
                // Owner 2026-12-11: a coalition partner committed its battlegroup (another leader's go reached the
                // squad it shares with this operation). Every responder of ours commits now, not later.
                op.launchAt=((ai.frame+SECOND-1)/SECOND)*SECOND;
                Log(op.key+" coalition: team "+from+" committed its battlegroup; every responder goes at "+op.launchAt);
                AiSendMessage(MSG+"|go|"+op.key+"|"+op.launchAt);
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
    int PendingAll(Operation@ op,bool skipLight=false) {
        int count=0;
        for (uint i=0; i<tickets.length(); ++i)
            if (tickets[i].key==op.key && tickets[i].task !is null && !tickets[i].task.IsDead()
                && !(skipLight && Light(tickets[i].name))) ++count;
        return count;
    }
    bool BrushFull(Operation@ op) {
        const int cap=Global::DefensiveGroups::BrushMaxMembers;
        if (op.kind!=2 || cap<=0) return false;
        if (!op.filled && op.recruited>=cap) {
            op.filled=true;
            Log(op.key+" filled: "+op.recruited+" units admitted (max "+cap+"); its factories return to normal production");
        }
        return op.filled || op.recruited+PendingAll(op,true)>=cap;
    }
    bool Light(const string &in n) { return Global::DefensiveGroups::LightUnits.find(n)>=0; }
    // Owner 2026-12-11: this AI's light units in all its battlegroups, living members plus pending recruits,
    // each counted once (operations can share a squad). O(operations x members + tickets).
    int LightTotal() {
        array<int> seen; int count=0;
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            for (uint k=0; k<op.members.length(); ++k) {
                const int id=op.members[k];
                if (seen.find(id)>=0) continue;
                CCircuitUnit@ u=ai.GetTeamUnit(id);
                if (u is null || u.circuitDef is null || !ai.IsOwnedUnit(u) || aiMilitaryMgr.BattleSquadOf(id)!=op.squad
                    || !Light(u.circuitDef.GetName())) continue;
                seen.insertLast(id); ++count;
            }
        }
        for (uint i=0; i<tickets.length(); ++i)
            if (tickets[i].task !is null && !tickets[i].task.IsDead() && Light(tickets[i].name)) ++count;
        return count;
    }
    int lastLightLog=-100000;
    bool LightAllowed(const string &in n) {
        const int cap=Global::DefensiveGroups::LightMaxPerAI;
        if (cap<=0 || !Light(n)) return true;
        const int have=LightTotal();
        if (have<cap) return true;
        if (ai.frame-lastLightLog>=60*SECOND) {
            lastLightLog=ai.frame;
            Log("light units at "+have+" (max "+cap+" per AI): battlegroup factories build other units");
        }
        return false;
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
    // Owner 2026-12-11: true while more than AntiSpamEnemyShare of the mobile ground enemies near the push
    // are Centurions/Pounders. O(ground contacts) once per AntiSpamSampleSeconds per operation, else O(1).
    bool AntiSpamHeavy(Operation@ op) {
        if (ai.frame-op.antiSpamAt<Global::DefensiveGroups::AntiSpamSampleSeconds*SECOND) return op.antiSpam;
        const bool first=op.antiSpamAt<0;
        op.antiSpamAt=ai.frame;
        const AIFloat3 at=op.site;   // the live push position (op.enemy is the enemy start centroid)
        const float r=Global::DefensiveGroups::AntiSpamEnemyRadius, r2=r*r;
        int all=0, anti=0;
        const int contacts=aiBattle.GetGroundContactCount();
        for (int i=0; i<contacts; ++i) {
            if (MapHelpers::SqDist(at,aiBattle.GetGroundContactPos(i))>r2) continue;
            CCircuitDef@ d=ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || !d.IsMobile() || d.IsAbleToFly() || d.IsRoleAny(Unit::Role::BUILDER.mask)) continue;
            ++all;
            if (Global::DefensiveGroups::AntiSpamUnits.find(d.GetName())>=0) ++anti;
        }
        // Too few in sight to judge (ghost Hera 12-11: 1 Centurion of 2 units switched the cap on): keep the last reading.
        if (all<Global::DefensiveGroups::AntiSpamMinEnemies) return op.antiSpam;
        const bool heavy=float(anti)>Global::DefensiveGroups::AntiSpamEnemyShare*float(all);
        if (heavy!=op.antiSpam || first || ai.frame-op.antiSpamLog>=60*SECOND) {
            op.antiSpamLog=ai.frame;
            Log(op.key+" enemy Centurion+Pounder "+anti+" of "+all+" mobile ground unit(s): prey cap "
                +(heavy ? "ON (Grunt/Pawn/Goblin/Blitz/Incisor at most "
                    +int(Global::DefensiveGroups::AntiSpamPreyMaxShare*100.0f+0.5f)+"%)" : "off"));
        }
        op.antiSpam=heavy;
        return heavy;
    }
    // Owner 2026-12-18 (Moonshine Run: human 0 struck deep with the commander, Beamers and Centurions; "AI is
    // responding with a high bonus and multiple AI, so it should be able to overwhelm"). Once per
    // DeepSampleSeconds per operation: the push's depth past Boundary (0 at the boundary, 1 at our start) and the
    // enemy armed structures within DeepPorcRadius of it. O(ground contacts), else O(1).
    void DeepScan(Operation@ op) {
        if (!Global::DefensiveGroups::DeepPush || !DeepOp(op)
            || ai.frame-op.deepAt<Global::DefensiveGroups::DeepSampleSeconds*SECOND) return;
        op.deepAt=ai.frame;
        const float b=Global::DefensiveGroups::Boundary;
        const float ex=op.enemy.x-op.home.x, ez=op.enemy.z-op.home.z, len2=ex*ex+ez*ez;
        if (op.home.x>=0.0f && op.enemy.x>=0.0f && len2>1.0f && b>0.0f) {
            const float progress=((op.site.x-op.home.x)*ex+(op.site.z-op.home.z)*ez)/len2;
            op.depth=AiMax(0.0f,AiMin(1.0f,(b-progress)/b));
            op.deepest=AiMax(op.deepest,op.depth);
        }
        const float r=Global::DefensiveGroups::DeepPorcRadius, r2=r*r;
        float metal=0.0f; int count=0;
        const int contacts=aiBattle.GetGroundContactCount();
        for (int i=0; i<contacts; ++i) {
            if (aiBattle.GetGroundContactKind(i)!=0 || MapHelpers::SqDist(op.site,aiBattle.GetGroundContactPos(i))>r2) continue;
            CCircuitDef@ d=ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || d.IsMobile() || d.IsAbleToFly() || d.GetMaxRange()<=0.0f) continue;
            ++count; metal+=d.costM;
        }
        const bool changed=count!=op.porcCount;
        op.porcCount=count; op.porcMetal=metal;
        if (changed || ai.frame-op.deepLog>=30*SECOND) {
            op.deepLog=ai.frame;
            Log(op.key+" deep push: depth "+int(op.depth*100.0f+0.5f)+"% (deepest "+int(op.deepest*100.0f+0.5f)+"%), "
                +count+" enemy structure(s) "+int(metal)+" metal within "+int(r)+" of the push");
        }
    }
    // Owner 2026-12-18 Lane Curtail (Moonshine Run: the edge lane FRONT kept growing its economy with T1
    // constructors while human 0's commander, Beamers and Centurions stood deep in its lane; "curtail constructor
    // production when the lane is pushed in that far"). Every CurtailSampleSeconds: the enemy armed ground units
    // and structures in our lane (within CurtailLaneWidth sideways of our start, on the team's home -> enemy axis)
    // at or behind CurtailProgress; at CurtailMinMetal of them the lane is pushed in. A decaying ledger of our own
    // losses (half-life CurtailLossSeconds) at CurtailLossMetal also curtails. While curtailed (and CurtailHold
    // Seconds after) T1 constructor recruits are refused, except FRONT's commander-group replacement and while the
    // metal bank is full (T1FactoryLock::CapReleaseMetalShare). O(ground contacts) per sample, O(1) per ask.
    int curtailAt = -100000, curtailUntil = -1, curtailLog = -100000, curtailRefused = 0;
    float curtailDepth = 1.0f, curtailMetal = 0.0f, lossLedger = 0.0f;
    int lossAt = 0;
    bool curtailPush = false, curtailLoss = false;
    void UnitLost(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null || !Global::DefensiveGroups::Curtail) return;
        LossDecay(); lossLedger+=u.circuitDef.costM;
    }
    void LossDecay() {
        const float half=float(AiMax(1,Global::DefensiveGroups::CurtailLossSeconds)*SECOND);
        if (ai.frame>lossAt) { lossLedger*=pow(0.5f,float(ai.frame-lossAt)/half); lossAt=ai.frame; }
    }
    void CurtailScan() {
        if (!Global::DefensiveGroups::Curtail
            || ai.frame-curtailAt<Global::DefensiveGroups::CurtailSampleSeconds*SECOND) return;
        curtailAt=ai.frame;
        AIFloat3 home, enemy; Axes(home,enemy);
        const AIFloat3 me=Global::Map::StartPos;
        const float ex=enemy.x-home.x, ez=enemy.z-home.z, len2=ex*ex+ez*ez;
        float metal=0.0f, deepest=1.0f;
        if (enemy.x>=0.0f && len2>1.0f) {
            const float len=sqrt(len2), w=Global::DefensiveGroups::CurtailLaneWidth;
            const float meSide=((me.x-home.x)*ez-(me.z-home.z)*ex)/len;
            const int contacts=aiBattle.GetGroundContactCount();
            for (int i=0; i<contacts; ++i) {
                if (aiBattle.GetGroundContactKind(i)!=0) continue;
                const AIFloat3 p=aiBattle.GetGroundContactPos(i);
                const float progress=((p.x-home.x)*ex+(p.z-home.z)*ez)/len2;
                if (progress>Global::DefensiveGroups::CurtailProgress) continue;
                if (abs(((p.x-home.x)*ez-(p.z-home.z)*ex)/len-meSide)>w) continue;
                CCircuitDef@ d=ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
                if (d is null || d.IsAbleToFly() || d.GetMaxRange()<=0.0f) continue;
                metal+=d.costM; deepest=AiMin(deepest,progress);
            }
        }
        LossDecay();
        const bool push=metal>=Global::DefensiveGroups::CurtailMinMetal;
        const bool loss=Global::DefensiveGroups::CurtailLossMetal>0.0f && lossLedger>=Global::DefensiveGroups::CurtailLossMetal;
        const bool was=Curtailed();
        curtailPush=push; curtailLoss=loss; curtailMetal=metal; curtailDepth=deepest;
        if (push || loss) curtailUntil=ai.frame+Global::DefensiveGroups::CurtailHoldSeconds*SECOND;
        const bool now=Curtailed();
        if (now!=was || (now && ai.frame-curtailLog>=30*SECOND)) {
            curtailLog=ai.frame;
            Log("T1 constructor curtail "+(now ? "on" : "off")+": lane pushed in "+int(metal)+" metal at "
                +int(deepest*100.0f+0.5f)+"% (curtails at "+int(Global::DefensiveGroups::CurtailMinMetal)+" metal behind "
                +int(Global::DefensiveGroups::CurtailProgress*100.0f+0.5f)+"%), losses "+int(lossLedger)+" metal (curtails at "
                +int(Global::DefensiveGroups::CurtailLossMetal)+"), "+curtailRefused+" refused");
        }
    }
    bool Curtailed() { return Global::DefensiveGroups::Curtail && ai.frame<curtailUntil; }
    // Factory::AiMakeTask and FrontConstructors: t unchanged unless it is a T1 constructor recruit for a T1 ground
    // lab while curtailed; then it is aborted (nobody holds it yet) and null comes back. O(1).
    IUnitTask@ CurtailConstructor(CCircuitUnit@ u,IUnitTask@ t,const string &in src) {
        if (t is null || !Curtailed() || u is null || u.circuitDef is null) return t;
        if (!T1FactoryLock::IsT1GroundLab(u.circuitDef.GetName())) return t;
        const CCircuitDef@ d=T1FactoryLock::_RecruitDef(t);
        if (!T1FactoryLock::IsT1Constructor(d) || t.IsDead() || t.GetUnits().length()>0) return t;
        if (Global::AISettings::Role==AiRole::FRONT && FrontConstructors::IsCommanderSeatRecruit(t)) return t;
        const float storage=aiEconomyMgr.metal.storage;
        if (storage>0.0f && aiEconomyMgr.metal.current>=storage*Global::T1FactoryLock::CapReleaseMetalShare) return t;
        ++curtailRefused;
        if (curtailRefused<=3 || curtailRefused%20==0)
            Log("T1 constructor curtail refuses "+d.GetName()+" lab="+u.id+" from "+src+" ("+curtailRefused+" refused)");
        aiFactoryMgr.AbortTask(t);
        return null;
    }
    // Owner 2026-12-19 (Esker Creek: 14-16 Centurions walked from AI 14's lane into TECH's base killing nothing on
    // the way, so native never admitted the push; TECH's Brush Guard opened when its base started dying). Native
    // admits a brush push only on advancing kills. When it reports none, a seen mass on our side of Boundary of
    // MassMinCount+ armed mobile ground units and MassMinMetal+ metal within ContactRadius of its deepest unit,
    // more than AntiSpamEnemyShare of them Centurions/Pounders (AntiSpamUnits), is called as a brush push.
    // O(ground contacts) every 3 s; MassMinCount 0 = off.
    int massLog = -100000;
    void HeavyMass(const AIFloat3 &in home,const AIFloat3 &in enemy,bool callIt) {
        const int minCount=Global::DefensiveGroups::MassMinCount;
        if (minCount<=0) return;
        const float ex=enemy.x-home.x, ez=enemy.z-home.z, len2=ex*ex+ez*ez;
        if (len2<1.0f) return;
        const float b=Global::DefensiveGroups::Boundary;
        const int contacts=aiBattle.GetGroundContactCount();
        int seed=-1; float deepest=b;
        for (int i=0; i<contacts; ++i) {
            CCircuitDef@ d=ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || Global::DefensiveGroups::AntiSpamUnits.find(d.GetName())<0) continue;   // seed: the deepest Centurion/Pounder
            const AIFloat3 p=aiBattle.GetGroundContactPos(i);
            const float progress=((p.x-home.x)*ex+(p.z-home.z)*ez)/len2;
            if (progress<=deepest) { deepest=progress; seed=i; }
        }
        if (seed<0) return;
        const AIFloat3 at=aiBattle.GetGroundContactPos(seed);
        const float r=Global::DefensiveGroups::ContactRadius, r2=r*r;
        int count=0, heavy=0; float metal=0.0f;
        for (int i=0; i<contacts; ++i) {
            const AIFloat3 p=aiBattle.GetGroundContactPos(i);
            if (MapHelpers::SqDist(at,p)>r2) continue;
            CCircuitDef@ d=ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || !d.IsMobile() || d.IsAbleToFly() || d.GetMaxRange()<=0.0f || d.IsRoleAny(Unit::Role::COMM.mask)) continue;
            ++count; metal+=d.costM;
            if (Global::DefensiveGroups::AntiSpamUnits.find(d.GetName())>=0) ++heavy;
        }
        if (count<minCount || metal<Global::DefensiveGroups::MassMinMetal
            || float(heavy)<=Global::DefensiveGroups::AntiSpamEnemyShare*float(count)) return;
        if (callIt && ai.frame-massLog>=30*SECOND) {
            massLog=ai.frame;
            Log("heavy mass at ("+int(at.x)+","+int(at.z)+"), progress "+int(deepest*100.0f+0.5f)+"%: "+count+" armed unit(s), "
                +heavy+" Centurion/Pounder, "+int(metal)+" metal, no kills yet: called as a brush push");
        }
        if (callIt) Call(2,-1,at,metal,count);
        MassAhead(at);
    }
    // Round 10 (Esker arena, round 9: the Brush Guard rallied by its FRONT start, 1,600 elmos off the Centurions'
    // walk, and caught them only at TECH's Advanced Bot Lab). Every MassAheadSeconds the mass's deepest Centurion is
    // compared with its last sample; moving MassAheadMinMove or more toward an ally's start (within
    // MassAheadRange, cosine at least MassAheadCos), the unlaunched Brush Guard near the mass that we drive re-pins
    // its rally on the line from the mass to that start (SafeRally toward it), so it gathers ahead of the push.
    // O(allies + operations) per sample.
    AIFloat3 massPrev(-1.0f,0.0f,-1.0f);
    int massPrevAt = -1;
    void MassAhead(const AIFloat3 &in at) {
        const int every=Global::DefensiveGroups::MassAheadSeconds;
        if (every<=0) return;
        if (massPrevAt>=0 && ai.frame-massPrevAt<every*SECOND) return;
        const AIFloat3 prev=massPrev; const int prevAt=massPrevAt;
        massPrev=at; massPrevAt=ai.frame;
        if (prevAt<0 || ai.frame-prevAt>3*every*SECOND) return;
        const float dx=at.x-prev.x, dz=at.z-prev.z, moved=sqrt(dx*dx+dz*dz);
        if (moved<Global::DefensiveGroups::MassAheadMinMove) return;
        const float range=Global::DefensiveGroups::MassAheadRange;
        float bestCos=Global::DefensiveGroups::MassAheadCos; AIFloat3 toward(-1.0f,0.0f,-1.0f); int towardTeam=-1;
        array<Team::Roster::Entry@>@ allies=Team::Roster::All();
        for (uint i=0; i<allies.length(); ++i) {
            const AIFloat3 s=allies[i].startPos;
            const float vx=s.x-at.x, vz=s.z-at.z, d=sqrt(vx*vx+vz*vz);
            if (d<1.0f || d>range) continue;
            const float c=(vx*dx+vz*dz)/(d*moved);
            if (c>=bestCos) { bestCos=c; toward=s; towardTeam=allies[i].teamId; }
        }
        if (towardTeam<0) return;
        const float near2=4.0f*Global::DefensiveGroups::ContactRadius*Global::DefensiveGroups::ContactRadius;
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            if (op.kind!=2 || op.launched || Host(op.squad) !is op || op.site.SqDistance2D(at)>near2) continue;
            // Round 11 (round 10 rallied RallyBehind off the mass, on its walk, and lost 10-12k metal there): rally
            // at the threatened base, MassAheadBaseOffset from its start toward the mass, stepped back out of threat.
            const float dist=sqrt(toward.SqDistance2D(at)), off=AiMin(dist,Global::DefensiveGroups::MassAheadBaseOffset);
            const AIFloat3 rally=OutOfThreat(AIFloat3(toward.x+(at.x-toward.x)*off/dist,0.0f,toward.z+(at.z-toward.z)*off/dist),toward,op.key);
            if (op.pinned.x>=0.0f && rally.SqDistance2D(op.pinned)<300.0f*300.0f) continue;
            op.basis=rally; op.pinned=rally; op.fallSteps=0;
            aiMilitaryMgr.BattleSquadRally(op.squad,rally);
            Log(op.key+" rally ahead of the push: the mass moved "+int(moved)+" toward team "+towardTeam+"'s start (cos "
                +int(bestCos*100.0f+0.5f)+"%), rally at ("+int(rally.x)+","+int(rally.z)+")");
        }
    }
    // Owner 2026-12-18 Deep Push and full metal gate: every Commander Intercept; owner 2026-12-19 (Esker Creek,
    // BrushAntiCenturion) also a Brush Guard against a Centurion + Pounder push (AntiSpamHeavy). O(1).
    bool DeepOp(Operation@ op) {
        return op.kind==1 || op.kind==2 && op.antiSpam && Global::DefensiveGroups::BrushAntiCenturion;
    }
    // The commander boundary this operation ends at: farther once the push was deep or brought porc.
    float DeepBoundary(Operation@ op) {
        const bool hold=Global::DefensiveGroups::DeepPush && op.kind==1
            && (op.porcCount>0 || op.deepest>=Global::DefensiveGroups::DeepHoldDepth);
        return Global::DefensiveGroups::Boundary+(hold ? Global::DefensiveGroups::DeepChase : 0.0f);
    }
    // With enemy porc at the push, ground labs keep DeepAntiPorcShare of the group in units that outrange it.
    // O(A x (members + tickets)) per ground lab ask.
    IUnitTask@ DeepAntiPorcTask(Operation@ op,CCircuitUnit@ f) {
        if (!Global::DefensiveGroups::DeepPush || op.porcCount<=0) return null;
        const array<string>@ kinds=@Global::DefensiveGroups::DeepAntiPorc;
        if (float(CountKinds(op,kinds)+1)>Global::DefensiveGroups::DeepAntiPorcShare*float(MixTotal(op)+1)+0.001f) return null;
        string best=""; int fewest=0x7fffffff;
        for (uint k=0; k<kinds.length(); ++k) {
            CCircuitDef@ d=ai.GetCircuitDef(kinds[k]);
            if (d is null || !f.circuitDef.CanBuild(d) || !MixAllows(op,kinds[k])) continue;
            const int have=Count(op,kinds[k]);
            if (have<fewest) { fewest=have; best=kinds[k]; }
        }
        return best=="" ? null : Recruit(op,f,best);
    }
    int AntiSpamPreyCount(Operation@ op) {
        int prey=0;
        for (uint k=0; k<Global::DefensiveGroups::AntiSpamPrey.length(); ++k) prey+=Count(op,Global::DefensiveGroups::AntiSpamPrey[k]);
        return prey;
    }
    bool MixAllows(Operation@ op,const string &in n) {
        if (Global::DefensiveGroups::AntiSpamPrey.find(n)>=0 && AntiSpamHeavy(op)
            && float(AntiSpamPreyCount(op)+1)>Global::DefensiveGroups::AntiSpamPreyMaxShare*float(MixTotal(op)+1)+0.001f)
            return false;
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
            if (d is null || !f.circuitDef.CanBuild(d) || !MixAllows(op,n) || !LightAllowed(n)) continue;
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
    // Owner 2026-12-11 (RangedT2Bots): a T2 bot lab keeps the group's ranged T2 bots at RangedT2Share.
    // O(R x (members + tickets)) per T2 bot lab ask.
    IUnitTask@ RangedVariety(Operation@ op,CCircuitUnit@ f) {
        if (!UnitHelpers::IsT2BotLab(f.circuitDef.GetName())) return null;
        const array<string>@ kinds=@Global::DefensiveGroups::RangedT2Bots;
        if (float(CountKinds(op,kinds)+1)>Global::DefensiveGroups::RangedT2Share*float(MixTotal(op)+1)+0.001f) return null;
        string best=""; int fewest=0x7fffffff;
        for (uint k=0; k<kinds.length(); ++k) {
            CCircuitDef@ d=ai.GetCircuitDef(kinds[k]);
            if (d is null || !f.circuitDef.CanBuild(d) || !MixAllows(op,kinds[k])) continue;
            const int have=Count(op,kinds[k]);
            if (have<fewest) { fewest=have; best=kinds[k]; }
        }
        return best=="" ? null : Recruit(op,f,best);
    }
    // Owner 2026-12-19 (All That Glitters, AI 13: "do build the 1. pick. Those should only be capped at whatever the
    // total is"): pair=true for the Brush Guard T2 vehicle plant's fast/heavy pair. The pair skips MixMaxShare (with
    // 1 fast + 1 heavy every third tank was over 60% and the plant waited 400 of 595 s); BrushMaxMembers still caps it.
    IUnitTask@ Recruit(Operation@ op,CCircuitUnit@ f,const string &in n,bool pair=false) {
        CCircuitDef@ d=ai.GetCircuitDef(n);
        if (d is null || !f.circuitDef.CanBuild(d) || (op.kind!=1 && !Reachable(d,f.GetPos(ai.frame),op.site))) return null;
        if (BrushFull(op)) return null;
        if ((!pair && !MixAllows(op,n)) || (!op.dive && !LightAllowed(n))) {   // owner 2026-12-20: a dive is raiders
            // Owner 2026-12-08: over the share, build the least-represented other fighter instead.
            // Owner 2026-12-11: likewise once this AI has LightMaxPerAI light units in its battlegroups.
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
            if (op.kind==1 && op.dive && DiveRestockName(op,f)!="") return true;   // owner 2026-12-20: dive restock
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
        IUnitTask@ salvage=DefendSalvage::FactoryTask(f); if (salvage !is null) return salvage;   // owner 2026-12-16
        IUnitTask@ screen=ScreenFactoryTask(f); if (screen !is null) return screen;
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
                IUnitTask@ lanePorc=LanePorcArty::Produce(f);   // owner 2026-12-14 (lane_porc_arty.as)
                if (lanePorc !is null) return lanePorc;
                IUnitTask@ fatboyGroup=FatboyGroup::FactoryMakeTask(f);   // owner 2026-12-07 (armalab only)
                if (fatboyGroup !is null) return fatboyGroup;
            }
            if (kind==1 && op.dive) {
                // Owner 2026-12-18: a Commander Dive takes raider groups, no other production. Owner 2026-12-20: its
                // originating factory restocks it to the kill count (DiveRestockName), and only with that raider.
                const string restock=DiveRestockName(op,f);
                if (restock=="") continue;
                IUnitTask@ task=Recruit(op,f,restock,true);
                if (task !is null) Log(op.key+" restock: factory="+f.id+" builds "+restock+", "+DiveCommitted(op)+"/"+DiveNeed(op)
                    +" raiders committed (kill count)");
                if (task !is null) return task;
                continue;
            }
            if (kind==1) {
                const bool gantry=UnitHelpers::IsGantryLab(n);
                const bool ground=UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT2BotLab(n) || Vehicle(n);
                if (!gantry && !(op.front && ground)) continue;
                if (!gantry) {   // owner 2026-12-18 Deep Push: outrange the porc at the push first
                    IUnitTask@ antiPorc=DeepAntiPorcTask(op,f); if (antiPorc !is null) return antiPorc;
                }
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
                    // Owner 2026-12-11: "The bot labs for both commander intercept and brush guard should switch to
                    // that production just like vehicle labs do": once a T2 bot lab stands, the T1 bot labs stop
                    // battlegroup combat production and the T2 bot lab (RangedVariety first) feeds the group.
                    if (UnitHelpers::IsT1BotLab(n) && T2Stands(true)) return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
                    IUnitTask@ ranged=RangedVariety(op,f); if (ranged !is null) return ranged;   // owner 2026-12-11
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
                // Owner 2026-12-11: T1 bot labs stop once a T2 bot lab stands, as T1 vehicle plants do for T2 plants.
                if (UnitHelpers::IsT1BotLab(n) && T2Stands(true)) return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
                IUnitTask@ ranged=RangedVariety(op,f); if (ranged !is null) return ranged;   // owner 2026-12-11
                // Owner 2026-12-08: mixed with MixFill (Thug, Karkinos, ...), least-represented first.
                IUnitTask@ task=RecruitDiverse(op,f,Global::RoleSettings::Front::AirEmergencyDefenseUnits);
                if (task !is null) return task;
            } else if (Vehicle(n)) {
                if (op.artyFactory==f.id) {
                    op.artyFactory=-1;
                    IUnitTask@ arty=FrontArtySquad::Begin(f,Side(f),Global::RoleSettings::Front::VehicleT2TankMassGatherSeconds);
                    // owner 2026-12-18: the Brush Guard's own artillery (asked for at porc) is never paused by the halt
                    if (arty !is null) FrontArtySquad::DefenseLast();
                    return arty;
                }
                if (FrontArtySquad::Gathering(f.id)) return null;
                const bool advanced=UnitHelpers::IsT2VehicleLab(n);
                // Immediate T1 combat stop when a finished T2 vehicle plant stands.
                if (!advanced && T2Stands()) return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
                const string main=Buildable(f,advanced ? Global::DefensiveGroups::Heavy : Global::DefensiveGroups::Medium);
                if (main=="") continue;
                const int tanks=Count(op,main,false);
                if (advanced) {
                    // Owner 2026-12-18 (White Fire Remake: "the proper course was to make a brush guard against t2
                    // and immediately hammer out bulls and jaguars"; 12-19: "3 jaguars for every 2 bulls"): the
                    // faction's fast T2 tank (Jaguar/Salamander/Gladiator, T2Opening) and heavy (Bull/Tiger/
                    // Prometheus) from the first unit, BrushFastPerHeavy fast : 1 heavy (living + ordered, so losses
                    // are replaced on the side that lost them), also after the T3 shift. Radar, jammer and flak only
                    // once BrushUtilityAfter of these tanks are living or ordered for this group; no artillery.
                    const int faction=Global::DefensiveGroups::Heavy.find(main);
                    string fastName="";
                    if (faction>=0 && uint(faction)<Global::DefensiveGroups::T2Opening.length()) {
                        array<string> one={Global::DefensiveGroups::T2Opening[uint(faction)]};
                        fastName=Buildable(f,one);
                    }
                    const int heavies=Count(op,main), fast=fastName=="" ? 0 : Count(op,fastName);
                    if (heavies+fast>=Global::DefensiveGroups::BrushUtilityAfter) {
                        const array<string> utility=SquadUtility::KindsFor(n);
                        for (uint k=0; k<utility.length(); ++k) {
                            const int have=CountKinds(op,k==0 ? Global::DefensiveGroups::Radar
                                : (k==1 ? Global::DefensiveGroups::Jammer : Global::DefensiveGroups::Flak));
                            if (have<1) {
                                IUnitTask@ task=Recruit(op,f,utility[k]);
                                if (task !is null) return task;
                            }
                        }
                    }
                    // fast while fast < ratio x heavies + 1: J, B, J, J, B, J, B, J, J, B ... (3 : 2 at 1.5)
                    const bool wantFast=fastName!="" && float(fast)<Global::DefensiveGroups::BrushFastPerHeavy*float(heavies)+1.0f;
                    const string first=wantFast ? fastName : main, second=wantFast ? main : fastName;
                    IUnitTask@ pick=Recruit(op,f,first,true); if (pick !is null) return pick;
                    if (second!="") { @pick=Recruit(op,f,second,true); if (pick !is null) return pick; }
                    return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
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
            if (op !is null && !Hold(op,u)) Add(op,u,true);
            else if (ticket.key==SCREEN && ScreenOn()) {
                array<CCircuitUnit@> one = {u};
                ToScreen(one,u.GetPos(ai.frame),"artillery screen recruit "+u.circuitDef.GetName()+" "+u.id);
            }
            SquadUtility::Unhold(ticket.name); return;
        }
        // Air-emergency recruits that arrive after Intercept opened are eligible too.
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==1 && !operations[i].dive && AirEmergencyDefense::memberOf.exists(""+u.id)) {
            if (Add(operations[i],u)) return;
        }
    }
    bool Owns(int id) {
        const int squad=aiMilitaryMgr.BattleSquadOf(id);
        if (squad<0) return false;
        if (squad==screenSquad) return true;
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
        IUnitTask@ held=HeldTask(u.id); if (held !is null) return held;
        if (Owns(u.id)) return aiMilitaryMgr.BattleSquadTask(u);
        return null;
    }
    // Owner 2026-12-18 (Moonshine replay, AI 14: 201 recruits joined two launched Commander Intercepts one at a
    // time and walked alone into 15-22 Centurions): a recruit for a launched intercept waits in a gather task at a
    // point behind the squad, out of enemy threat, until ReinforceBatchMin stand there (ReinforceTick). O(1) plus
    // one rally search when the gather task is made.
    bool Hold(Operation@ op,CCircuitUnit@ u) {
        if (op.kind!=1 || !op.launched || Global::DefensiveGroups::ReinforceBatchMin<=0) return false;
        if (aiMilitaryMgr.BattleSquadSize(op.squad)<0) return false;
        if (op.reinforce is null || op.reinforce.IsDead()) {
            AIFloat3 from=aiMilitaryMgr.BattleSquadPosition(op.squad);
            if (from.x<0.0f) from=op.site;
            op.reinforceAt=OutOfThreat(RallyOutOfPorc(from,Global::Map::StartPos,op.key),Global::Map::StartPos,op.key);
            // The power threshold never trips: ReinforceTick hands the batch over, and an ending operation aborts it.
            @op.reinforce=aiMilitaryMgr.EnqueueGather(TaskF::Defend(Task::FightType::ATTACK,1000000.0f),op.reinforceAt,ai.frame+20*MINUTE);
            if (op.reinforce is null) return false;
            op.held.resize(0);
            Log(op.key+" reinforcements gather at ("+int(op.reinforceAt.x)+","+int(op.reinforceAt.z)+"), "
                +int(sqrt(op.reinforceAt.SqDistance2D(from)))+" elmos behind the squad; batches of "+Global::DefensiveGroups::ReinforceBatchMin);
        }
        if (!aiMilitaryMgr.TransferUnit(u,op.reinforce)) return false;
        op.held.insertLast(u.id);
        return true;
    }
    IUnitTask@ HeldTask(int id) {
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            if (op.reinforce !is null && !op.reinforce.IsDead() && op.held.find(id)>=0) return op.reinforce;
        }
        return null;
    }
    // Once a second: a batch of ReinforceBatchMin recruits standing at the gather point joins the launched squad;
    // recruits still walking there wait for the next batch. O(operations x held).
    void ReinforceTick() {
        const int batch=Global::DefensiveGroups::ReinforceBatchMin;
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            if (op.held.length()==0) continue;
            array<int> arrived;
            for (int k=int(op.held.length())-1; k>=0; --k) {
                CCircuitUnit@ u=ai.GetTeamUnit(op.held[k]);
                if (u is null || op.reinforce is null || op.reinforce.IsDead() || u.task !is op.reinforce) { op.held.removeAt(uint(k)); continue; }
                if (u.GetPos(ai.frame).SqDistance2D(op.reinforceAt)<=Global::DefensiveGroups::ReinforceArrive*Global::DefensiveGroups::ReinforceArrive)
                    arrived.insertLast(u.id);
            }
            if (int(arrived.length())<batch || aiMilitaryMgr.BattleSquadSize(op.squad)<0) {
                if (op.held.length()>0 && ai.frame-op.heldLog>=15*SECOND) {
                    op.heldLog=ai.frame;
                    Log(op.key+" reinforcements wait: "+arrived.length()+"/"+batch+" at the gather point, "+op.held.length()+" held");
                }
                continue;
            }
            int sent=0;
            for (uint k=0; k<arrived.length(); ++k) {
                const int at=op.held.find(arrived[k]); if (at>=0) op.held.removeAt(uint(at));
                CCircuitUnit@ u=ai.GetTeamUnit(arrived[k]);
                if (u is null || !aiMilitaryMgr.BattleSquadAdd(op.squad,u)) continue;
                op.members.insertLast(u.id);
                IUnitTask@ route=aiMilitaryMgr.BattleSquadTask(u);
                if (route !is null && u.task !is route) aiMilitaryMgr.TransferUnit(u,route);
                ++sent;
            }
            Log(op.key+" reinforcements go in: "+sent+" units together, "+op.held.length()+" still held");
        }
    }
    // An ending operation lets its held recruits go back to normal work. Ownership is cleared before Abort can
    // ask for their next task.
    // Owner 2026-12-20: "when a waiting dive loses members, release them to any existing commander-intercept or brush
    // guard". The dive at `index` ends (no end message: each ally releases its own share on its own losses); its
    // living members join our Commander Intercept (not a dive) nearest the dive's rally, else our nearest Brush
    // Guard; one the heir refuses (Add: reach, long path) goes back to normal work. False, and the dive keeps
    // waiting, when neither is open. O(operations + members + tickets).
    bool ReleaseDive(uint index) {
        Operation@ op=operations[index];
        if (aiMilitaryMgr.BattleSquadSize(op.squad)<0) return false;
        const AIFloat3 rally=aiMilitaryMgr.BattleSquadPosition(op.squad);
        const AIFloat3 from=rally.x>=0.0f ? rally : op.site;
        Operation@ heir=null;
        for (int kind=1; kind<=2 && heir is null; ++kind) {
            float nearest=1e30f;
            for (uint i=0; i<operations.length(); ++i) {
                Operation@ o=operations[i];
                if (o is op || o.kind!=kind || o.dive || o.assault || o.squad<0 || o.squad==op.squad
                    || aiMilitaryMgr.BattleSquadSize(o.squad)<0) continue;
                const float d=o.site.SqDistance2D(from);
                if (d<nearest) { nearest=d; @heir=o; }
            }
        }
        if (heir is null) {
            if (ai.frame-op.lastStatus>=15*SECOND) {
                op.lastStatus=ai.frame;
                Log(op.key+" lost a member before launch; no commander intercept or brush guard to release to, keeps waiting");
            }
            return false;
        }
        operations.removeAt(index);
        for (int k=int(tickets.length())-1; k>=0; --k) if (tickets[k].key==op.key) {
            Ticket@ ticket=tickets[k]; tickets.removeAt(uint(k));
            if (ticket.task !is null && !ticket.task.IsDead()) ticket.task.Abort();
            SquadUtility::Unhold(ticket.name);
        }
        DropHeld(op);
        array<CCircuitUnit@> units;
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u !is null && aiMilitaryMgr.BattleSquadOf(u.id)==op.squad) units.insertLast(u);
        }
        for (uint i=0; i<units.length(); ++i) aiMilitaryMgr.BattleSquadRemove(op.squad,units[i]);
        aiMilitaryMgr.BattleSquadRelease(op.squad);
        int moved=0;
        for (uint i=0; i<units.length(); ++i) if (Add(heir,units[i],false,true)) ++moved;
        Log(op.key+" lost a member before launch: released, "+moved+" of "+units.length()+" unit(s) join "+heir.key+" squad="+heir.squad
            +(heir.launched ? " (launched)" : ""));
        return true;
    }
    void DropHeld(Operation@ op) {
        IUnitTask@ gather=op.reinforce; @op.reinforce=null;
        const uint n=op.held.length(); op.held.resize(0);
        if (gather !is null && !gather.IsDead()) gather.Abort();
        if (n>0) Log(op.key+" ended with "+n+" reinforcement(s) held: back to normal work");
    }
    IUnitTask@ MilitaryTask(CCircuitUnit@ u) {
        IUnitTask@ reserved=RecruitTask(u); if (reserved !is null) return reserved;
        if (!Enabled() || u is null) return null;
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==1 && !operations[i].dive) {
            const bool response=Global::RoleSettings::Front::AirEmergencyDefenseUnits.find(u.circuitDef.GetName())>=0
                || Global::RoleSettings::Front::AirEmergencyDefenseT3Units.find(u.circuitDef.GetName())>=0;
            if (!response) continue;
            IUnitTask@ air=AirEmergencyDefense::MilitaryMakeTask(u);
            if (air !is null && Add(operations[i],u)) return aiMilitaryMgr.BattleSquadTask(u);
        }
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==2
            && StandingType(u.circuitDef.GetName()) && Add(operations[i],u)) return aiMilitaryMgr.BattleSquadTask(u);
        return null;
    }
    void UnitRemoved(CCircuitUnit@ u) {
        if (u is null) return;
        const int slot=army.find(u.id); if (slot>=0) army.removeAt(uint(slot));
        for (uint i=0; i<operations.length(); ++i) {
            const int member=operations[i].members.find(u.id);
            if (member<0) continue;
            operations[i].members.removeAt(uint(member));
            Operation@ op=operations[i];
            // Owner 2026-12-20: a waiting dive does not fall back; the tick releases it (ReleaseDive).
            if (op.dive && !op.launched && Global::DefensiveGroups::DiveReleaseOnLoss) { op.releaseAsk=true; continue; }
            // Owner 2026-12-19: every GatherLossBack members lost before launch move the rally GatherFallBack back.
            if (op.launched || Global::DefensiveGroups::GatherLossBack<=0) continue;
            ++op.gatherLost;
            if (op.gatherLost%Global::DefensiveGroups::GatherLossBack==0 && op.fallSteps<Global::DefensiveGroups::GatherFallSteps) {
                ++op.fallSteps; op.repinAt=-100000;
                Log(op.key+" lost "+op.gatherLost+" member(s) before launch: rally falls back "
                    +int(op.fallSteps*Global::DefensiveGroups::GatherFallBack)+" elmos toward our start");
            }
        }
    }
    // Owner 2026-12-19 (Moonshine replay-copy arena: the commander stood ~1,200 behind its Centurions as an
    // unidentified radar dot; no intercept opened until our units happened to see it at 8:45). Native reports the
    // nearest such dot behind a brush push (row kind 4); one fast unit goes to look, so an identified commander
    // opens the normal Commander Intercept (which then takes over the Brush Guard). The unit is a free army unit
    // (ProbeMaxCost or cheaper, fastest) or, failing that, the fastest member of a Brush Guard that keeps
    // ProbeMinMembers. O(army + brush members) per probe start, at most once per ProbeCooldownSeconds.
    bool HasIntercept() {
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==1) return true;
        return false;
    }
    void ProbeDot(int dot,const AIFloat3 &in at,float behind) {
        if (Global::DefensiveGroups::ProbeSeconds<=0 || HasIntercept()) return;
        probeSeen=ai.frame;
        if (probeSquad>=0) {
            if (dot!=probeDot || probeAt.SqDistance2D(at)>100.0f*100.0f) {
                probeDot=dot; probeAt=at; aiMilitaryMgr.BattleSquadGoal(probeSquad,at);
            }
            return;
        }
        if (ai.frame<probeNext) return;
        probeNext=ai.frame+Global::DefensiveGroups::ProbeCooldownSeconds*SECOND;
        CCircuitUnit@ best=null; Operation@ from=null; float speed=0.0f;
        for (uint i=0; i<army.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
            if (u is null || !Eligible(u,false) || u.circuitDef.costM>Global::DefensiveGroups::ProbeMaxCost) continue;
            if (Global::DefensiveGroups::InterceptSkip.find(u.circuitDef.GetName())>=0) continue;
            if (u.circuitDef.GetSpeed()<=speed || !aiTerrainMgr.CanReachAt(u,at,250.0f)) continue;
            @best=u; speed=u.circuitDef.GetSpeed();
        }
        if (best is null) for (uint i=0; i<operations.length(); ++i) {
            Operation@ op=operations[i];
            if (op.kind!=2 || int(op.members.length())<Global::DefensiveGroups::ProbeMinMembers) continue;
            for (uint k=0; k<op.members.length(); ++k) {
                CCircuitUnit@ u=ai.GetTeamUnit(op.members[k]);
                if (u is null || u.circuitDef.costM>Global::DefensiveGroups::ProbeMaxCost || u.circuitDef.GetSpeed()<=speed) continue;
                if (aiMilitaryMgr.BattleSquadOf(u.id)!=op.squad || !aiTerrainMgr.CanReachAt(u,at,250.0f)) continue;
                @best=u; @from=op; speed=u.circuitDef.GetSpeed();
            }
        }
        if (best is null) { Log("probe: no unit to look at the dot "+dot+" at ("+int(at.x)+","+int(at.z)+"), "+int(behind)+" behind the push"); return; }
        string tmpl=Global::DefensiveGroups::InterceptLaneTemplate;
        if (!BattleSquads::Has(tmpl)) tmpl=Global::DefensiveGroups::BrushTemplate;
        const int squad=aiMilitaryMgr.BattleSquadCreate(tmpl,"Probe",best.GetPos(ai.frame));
        if (squad<0) return;
        if (from !is null) {
            if (!aiMilitaryMgr.BattleSquadRemove(from.squad,best)) { aiMilitaryMgr.BattleSquadRelease(squad); return; }
            const int k=from.members.find(best.id); if (k>=0) from.members.removeAt(uint(k));
        }
        if (!aiMilitaryMgr.BattleSquadAdd(squad,best)) { aiMilitaryMgr.BattleSquadRelease(squad); return; }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        aiMilitaryMgr.BattleSquadGoal(squad,at);
        probeSquad=squad; probeUnit=best.id; probeDot=dot; probeAt=at; probeStart=ai.frame;
        Log("probe: "+best.circuitDef.GetName()+" "+best.id+(from !is null ? " from "+from.key : "")+" goes to look at the dot "
            +dot+" at ("+int(at.x)+","+int(at.z)+"), "+int(behind)+" behind the push");
    }
    // Once a second: the probe ends when its unit dies, an intercept opens, native stops reporting the dot for
    // ProbeLostSeconds, or after ProbeSeconds. O(1).
    void ProbeTick() {
        if (probeSquad<0) return;
        string why="";
        if (ai.GetTeamUnit(probeUnit) is null || aiMilitaryMgr.BattleSquadSize(probeSquad)<=0) why="its unit is gone";
        else if (HasIntercept()) why="a Commander Intercept opened";
        else if (ai.frame-probeSeen>Global::DefensiveGroups::ProbeLostSeconds*SECOND) why="the dot is no longer reported";
        else if (ai.frame-probeStart>Global::DefensiveGroups::ProbeSeconds*SECOND) why="time is up";
        if (why=="") return;
        if (aiMilitaryMgr.BattleSquadSize(probeSquad)>=0) aiMilitaryMgr.BattleSquadRelease(probeSquad);
        Log("probe of dot "+probeDot+" ended after "+((ai.frame-probeStart)/SECOND)+" s: "+why);
        probeSquad=-1; probeUnit=-1; probeDot=-1;
    }
    // Owner 2026-12-19 (Moonshine replay-copy arena): until launch, script owns the rally. The rally made at open
    // (SafeRally) stays put however the site moves, fallSteps x GatherFallBack further toward our start, then out of
    // enemy threat. Every RallyRepinSeconds per unlaunched operation that created its squad: O(RallyThreatSteps)
    // threat map reads.
    void RepinRally(Operation@ op) {
        const int every=Global::DefensiveGroups::RallyRepinSeconds;
        if (every<=0 || op.launched || op.basis.x<0.0f || ai.frame-op.repinAt<every*SECOND) return;
        op.repinAt=ai.frame;
        const AIFloat3 home=Global::Map::StartPos;
        const AIFloat3 site=op.site;
        AIFloat3 p=op.basis;
        const float back=op.fallSteps*Global::DefensiveGroups::GatherFallBack;
        const float distance=sqrt(p.SqDistance2D(home));
        if (back>0.0f && distance>1.0f) {
            const float t=AiMin(1.0f,back/distance);
            p=AIFloat3(p.x+(home.x-p.x)*t,0.0f,p.z+(home.z-p.z)*t);
        }
        // quiet threat step (OutOfThreat logs; this runs every few seconds)
        const float maxThreat=Global::DefensiveGroups::RallyThreatMax;
        if (maxThreat>=0.0f) {
            const float d=sqrt(p.SqDistance2D(home));
            float moved=0.0f; int steps=0;
            const AIFloat3 from=p;
            while (d>1.0f && moved<d && steps<Global::DefensiveGroups::RallyThreatSteps && aiBattle.SurfThreat(p)>maxThreat) {
                moved=AiMin(d,moved+Global::DefensiveGroups::RallyPorcStep); ++steps;
                p=AIFloat3(from.x+(home.x-from.x)*moved/d,0.0f,from.z+(home.z-from.z)*moved/d);
            }
        }
        const bool changed=op.pinned.x<0.0f || op.pinned.SqDistance2D(p)>150.0f*150.0f;
        if (!aiMilitaryMgr.BattleSquadRally(op.squad,p)) return;
        if (changed) Log(op.key+" rally pinned at ("+int(p.x)+","+int(p.z)+"), "+int(sqrt(p.SqDistance2D(site)))
            +" from the site, fall-back "+int(back)+", lost before launch "+op.gatherLost);
        op.pinned=p;
    }
    Operation@ CrewOwner(int id) {
        for (uint i=0; i<operations.length(); ++i) for (uint k=0; k<operations[i].crew.length(); ++k)
            if (operations[i].crew[k].id==id) return operations[i];
        return null;
    }
    IUnitTask@ BuilderTask(CCircuitUnit@ u) {
        if (u is null) return null;
        IUnitTask@ salvage=DefendSalvage::BuilderTask(u); if (salvage !is null) return salvage;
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
                    if (u is null || u.GetBuildProgress()<1.0f || CrewOwner(u.id) !is null || CommanderGroup::Owns(u.id)
                        || DefendSalvage::Owns(u.id)) continue;   // owner 2026-12-16: the salvage crew keeps its bots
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
        if (ai.frame-op.lastCrewLog>=30*SECOND) {
            op.lastCrewLog=ai.frame;
            Log(op.key+" repair crew "+op.crew.length()+"/"+wanted+" worst="+worst+" area repairs="+op.areaRepairs);
        }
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
        // Owner 2026-12-17: "area-repair for 3+ rezbots at the same time": a crew of RepairAreaMin+ bots works in
        // teams of at least RepairAreaMin, each team on one shared repair-with-area order that starts on its own
        // damaged member and then repairs whatever else is damaged in the area (engine area repair). Smaller
        // crews keep one member per bot. A bot stays on its team target while that target still needs it.
        int teams=0; AIFloat3 areaAt=centre; float areaRadius=0.0f;
        if (damaged.length()>0 && int(op.crew.length())>=Global::DefensiveGroups::RepairAreaMin) {
            teams=AiMax(1,AiMin(int(damaged.length()),int(op.crew.length())/AiMax(1,Global::DefensiveGroups::RepairAreaMin)));
            for (uint i=0; i<damaged.length(); ++i) {
                CCircuitUnit@ m=ai.GetTeamUnit(damaged[i]);
                if (m !is null) areaRadius=AiMax(areaRadius,sqrt(m.GetPos(ai.frame).SqDistance2D(centre)));
            }
            areaRadius+=Global::DefensiveGroups::RepairAreaPad;
        }
        array<int> teamTarget, teamCount;
        for (int t=0; t<teams; ++t) { teamTarget.insertLast(damaged[uint(t)]); teamCount.insertLast(0); }
        const int perTeam=teams>0 ? (int(op.crew.length())+teams-1)/teams : 0;
        if (teams>0) for (uint k=0; k<op.crew.length(); ++k) {
            const int t=teamTarget.find(op.crew[k].target);
            if (t>=0 && teamCount[uint(t)]<perTeam) ++teamCount[uint(t)];
            else op.crew[k].target=-2;   // re-seated below (-2: not -1, so the change is seen)
        }
        // A rez bot keeps a member it is still repairing (no task churn); free ones take the most damaged
        // member nobody repairs yet, else share the list from the top.
        array<int> taken;
        for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].target>=0 && damaged.find(op.crew[k].target)>=0) taken.insertLast(op.crew[k].target);
        uint spare=0;
        for (uint k=0; k<op.crew.length(); ++k) {
            Crew@ c=op.crew[k]; CCircuitUnit@ u=ai.GetTeamUnit(c.id); if (u is null) continue;
            int repair=-1;
            if (teams>0) {
                if (teamTarget.find(c.target)>=0) repair=c.target;
                else {
                    uint best=0; for (uint t=1; t<teamCount.length(); ++t) if (teamCount[t]<teamCount[best]) best=t;
                    repair=teamTarget[best]; ++teamCount[best];
                }
            }
            else if (damaged.length()>0) {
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
                // Owner 2026-12-17: "They should get their own special bulk orders": crew bots on one member share
                // one repair order (one task, several workers) instead of one order each, and an order another crew
                // bot still holds is never aborted under it. O(crew).
                bool held=false;
                for (uint j=0; j<op.crew.length() && !held; ++j) held=j!=k && op.crew[j].task is old;
                if (old !is null && !old.IsDead() && !held) old.Abort();
                CCircuitUnit@ target=ai.GetTeamUnit(repair);
                if (target !is null) {
                    for (uint j=0; j<op.crew.length() && c.task is null; ++j)
                        if (j!=k && op.crew[j].target==repair && op.crew[j].task !is null && !op.crew[j].task.IsDead()
                            && op.crew[j].task.GetType()==int(Task::Type::BUILDER)) @c.task=op.crew[j].task;
                    if (c.task is null) {
                        @c.task=aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH,target,10*SECOND));
                        if (c.task !is null && teams>0) {
                            // The engine refuses a first target outside the disc: centre it on the target when the
                            // squad's damaged spread does not reach it.
                            const AIFloat3 at=target.GetPos(ai.frame);
                            const bool inside=sqrt(at.SqDistance2D(areaAt))+48.0f<=AiMin(areaRadius,1000.0f);
                            aiBuilderMgr.SetRepairArea(c.task,inside ? areaAt : at,inside ? areaRadius : AiMax(areaRadius,300.0f));
                            ++op.areaRepairs;
                            Log(op.key+" crew area repair #"+op.areaRepairs+" on "+repair+" r="+int(inside ? areaRadius : AiMax(areaRadius,300.0f))
                                +" teams="+teams+" crew="+op.crew.length()+" damaged="+damaged.length());
                        }
                    }
                }
                else @c.task=aiBuilderMgr.EnqueueGroupFollow(u.id,96.0f,false,rear);
                c.target=repair; c.sent=rear;
            }
            if (c.task !is null && u.task !is c.task) aiBuilderMgr.AssignTask(u,c.task);
        }
    }
    // Commit the squad: every operation sharing it is launched, and (coalition) each one's leader hears it, so
    // its other responders get their go at once. O(operations).
    void Launch(Operation@ op) {
        aiMilitaryMgr.BattleSquadLaunch(op.squad);
        string with="";
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ o=operations[i];
            if (o.squad!=op.squad || o.launched) continue;
            o.launched=true;
            if (o !is op) with+=(with=="" ? "" : ",")+o.key;
            if (Global::DefensiveGroups::Coalition) AiSendMessage(MSG+"|launched|"+o.key);
        }
        Log(op.key+" launched together at "+op.launchAt+" team="+ai.teamId+(with!="" ? " (coalition: also "+with+")" : ""));
    }
    void Muster(Operation@ op) {
        int count=0, committed=0; float metal=0.0f, committedMetal=0.0f;
        const AIFloat3 rally=aiMilitaryMgr.BattleSquadPosition(op.squad);
        // Owner 2026-12-11 coalition: the whole squad, whichever of our operations admitted its units.
        Strength(op.squad,rally,count,metal,committed,committedMetal);
        const bool coalition=Global::DefensiveGroups::Coalition;
        if (ai.frame-op.lastReady>=3*SECOND) {
            op.lastReady=ai.frame;
            Ready@ ready=Ready(); ready.frame=ai.frame; ready.count=count; ready.metal=metal;
            ready.committed=committed; ready.committedMetal=committedMetal;
            op.ready.set(""+ai.teamId,@ready);
            AiSendMessage(MSG+"|ready|"+op.key+"|"+count+"|"+metal+(coalition ? "|"+committed+"|"+committedMetal : ""));
        }
        if (op.leader==ai.teamId && op.launchAt<0) {
            bool enough=false, timeout=false, shelled=false; float total=0.0f, committedTotal=0.0f; int units=0, committedUnits=0;
            int need=0; float needMetal=0.0f;
            int teams=0;
            {
                // Owner 2026-12-06: both defense groups (with and without a commander) launch on
                // one rule: every AI answering the push counts, gantry responders included,
                // not only the FRONT seats. O(responders) per second.
                const array<string>@ keys=op.ready.getKeys();
                for (uint i=0; i<keys.length(); ++i) {
                    Ready@ ready=null;
                    if (!op.ready.get(keys[i],@ready) || ready is null || ai.frame-ready.frame>10*SECOND) continue;
                    units+=ready.count; total+=ready.metal; ++teams;
                    committedUnits+=ready.committed>=0 ? ready.committed : ready.count;
                    committedTotal+=ready.committedMetal>=0.0f ? ready.committedMetal : ready.metal;
                }
                // Owner 2026-12-11: InterceptCountRatio (0.60) of the local enemy's count and InterceptCostRatio
                // (0.75) of its metal, commander excluded; the floor only matters for a nearly unescorted
                // commander. With Coalition the local enemy is the largest any operation sharing our squad saw.
                int enemyCount=op.enemyCount; float enemyMetal=op.enemyMetal;
                if (coalition) for (uint i=0; i<operations.length(); ++i) if (operations[i].squad==op.squad) {
                    enemyCount=AiMax(enemyCount,operations[i].enemyCount);
                    enemyMetal=AiMax(enemyMetal,operations[i].enemyMetal);
                }
                // Owner 2026-12-18 Deep Push: the porc standing at the push joins the escort (each structure
                // DeepPorcCount units, its metal x DeepPorcWeight), and the whole need grows with the depth.
                float boost=1.0f;
                if (Global::DefensiveGroups::DeepPush && DeepOp(op)) {
                    enemyCount+=op.porcCount*Global::DefensiveGroups::DeepPorcCount;
                    enemyMetal+=op.porcMetal*Global::DefensiveGroups::DeepPorcWeight;
                    // Owner 2026-12-19 (Esker arena round 7: the boost raised a Brush Guard's need from 3,240 to
                    // 6,480 metal while the Centurions ate TECH's base): a Brush Guard grows its need only with
                    // BrushDeepBoost; it still calls the extra lanes.
                    if (op.kind==1 || Global::DefensiveGroups::BrushDeepBoost) boost=1.0f+Global::DefensiveGroups::DeepBoost*op.deepest;
                    // the deeper the push, the more FRONT lanes answer it (CallMessage carries the lanes)
                    const int lanesWanted=Global::DefensiveGroups::InterceptFronts
                        +int(float(Global::DefensiveGroups::DeepExtraLanes)*op.deepest+0.5f);
                    if (lanesWanted>LanesOf(op)) {
                        op.lanes=lanesWanted; op.widenAt=ai.frame;
                        Log(op.key+" deep push "+int(op.deepest*100.0f+0.5f)+"%: calls "+op.lanes+" FRONT lanes");
                        AiSendMessage(CallMessage(op));
                    }
                }
                need=AiMax(Global::DefensiveGroups::InterceptMinGroup,
                    int(float(enemyCount)*Global::DefensiveGroups::InterceptCountRatio*boost+0.999f));
                // Owner 2026-12-18 ("it should be able to overwhelm"): a Centurion + Pounder push needs full metal.
                bool antiSpam=false;
                if (DeepOp(op)) for (uint i=0; i<operations.length(); ++i) if (operations[i].squad==op.squad && operations[i].antiSpam) antiSpam=true;
                const bool heavyGate=antiSpam && Global::DefensiveGroups::InterceptAntiSpamCostRatio>0.0f;
                needMetal=enemyMetal*(heavyGate ? Global::DefensiveGroups::InterceptAntiSpamCostRatio : Global::DefensiveGroups::InterceptCostRatio)*boost;
                // Owner 2026-12-20: a Commander Dive launches on the raiders that kill its commander (DiveNeed), not
                // on the escort gate; its factory restocks it up to that count (DiveRestockName).
                const int diveNeed=op.dive ? DiveNeed(op) : 0;
                if (diveNeed>0) { need=diveNeed; needMetal=0.0f; }
                enough=units>=need && total>=needMetal;
                // Owner 2026-12-18 (Thermal Shock): the paths that do not wait for the full gate at the rally still
                // need LaunchRallyShare of the unit need standing there, or the committed units walk in one by one.
                const bool rallyUnits=Global::DefensiveGroups::LaunchRallyShare<=0.0f
                    || float(units)>=Global::DefensiveGroups::LaunchRallyShare*float(need);
                // Owner 2026-12-11: "The entirety of the forces should be counted against the minimum 60% units
                // and 75% enemy metal gates to attack". The coalition gate counts every committed member; it
                // then waits for CoalitionGatherShare of them at the rally, at most CoalitionGatherSeconds.
                if (coalition) {
                    const bool gate=committedUnits>=need && committedTotal>=needMetal;
                    if (!gate) op.enoughAt=-1;
                    else if (op.enoughAt<0) op.enoughAt=ai.frame;
                    // Owner 2026-12-19 (Esker Creek 11:18: 38 committed against a need of 8 waited for 29 at the
                    // rally): the share counts against at most CoalitionGatherNeedCap x the unit need.
                    const float gatherOf=Global::DefensiveGroups::CoalitionGatherNeedCap>0.0f
                        ? AiMin(float(committedUnits),Global::DefensiveGroups::CoalitionGatherNeedCap*float(need)) : float(committedUnits);
                    const bool gathered=float(units)>=Global::DefensiveGroups::CoalitionGatherShare*gatherOf;
                    enough=gate && (gathered || ai.frame-op.enoughAt>=Global::DefensiveGroups::CoalitionGatherSeconds*SECOND && rallyUnits);
                }
                // Owner 2026-12-14 (Rock Jungle): the timeout needs the unit gate too (committed units in a coalition).
                const int gateUnits=coalition ? committedUnits : units;
                timeout=Global::DefensiveGroups::InterceptGatherSeconds>0
                    && ai.frame-op.started>=Global::DefensiveGroups::InterceptGatherSeconds*SECOND
                    && units>=Global::DefensiveGroups::InterceptTimeoutMinGroup && gateUnits>=need && rallyUnits
                    && (!heavyGate || (coalition ? committedTotal : total)>=needMetal);
                if (op.kind==2) timeout=false; // Brush Guard has never had a gather timeout
                // Owner 2026-12-14 ("artillery under fire should be engaged/charged, not sat in"): shelled at the
                // rally, go with the unit gate and ShelledMetalShare of the metal gate. O(1) native query.
                if (!enough && !timeout && Global::DefensiveGroups::ShelledLaunchSeconds>0) {
                    const int shelledFor=aiMilitaryMgr.BattleSquadShelled(op.squad);
                    // Owner 2026-12-18: with LaunchRallyShare on, only metal standing at the rally counts.
                    const float gateMetal=coalition && Global::DefensiveGroups::LaunchRallyShare<=0.0f ? committedTotal : total;
                    if (shelledFor>=Global::DefensiveGroups::ShelledLaunchSeconds && gateUnits>=need && rallyUnits
                        && gateMetal>=Global::DefensiveGroups::ShelledMetalShare*needMetal) {
                        shelled=true;
                        Log(op.key+" shelled at the rally "+shelledFor+" s: goes with "+units+" at the rally, "+gateUnits+"/"+need+" units, "
                            +int(gateMetal)+"/"+int(needMetal)+" metal");
                    }
                }
                // Owner 2026-12-11: "count their combined strength to determine whether or not they need more
                // units": the coalition's committed strength (every member, at the rally or on its way) still
                // short of the ratios after CoalitionWidenSeconds calls one more FRONT lane.
                if (coalition && !enough && !timeout && !shelled && (committedUnits<need || committedTotal<needMetal)) {
                    const int lanes=LanesOf(op);
                    if (lanes<Global::DefensiveGroups::CoalitionMaxLanes
                        && ai.frame-op.widenAt>=Global::DefensiveGroups::CoalitionWidenSeconds*SECOND) {
                        op.lanes=lanes+1; op.widenAt=ai.frame;
                        Log(op.key+" coalition short: committed "+committedUnits+"/"+need+" units, "+int(committedTotal)+"/"+int(needMetal)
                            +" metal from "+teams+" team(s); calls one more FRONT lane ("+op.lanes+" lanes)");
                        AiSendMessage(CallMessage(op));
                    }
                }
                if (!enough && !timeout && !shelled && ai.frame-op.lastStatus>=15*SECOND) {
                    op.lastStatus=ai.frame;
                    Log(op.key+" gathering "+units+"/"+need+" units, "+int(total)+"/"+int(needMetal)
                        +" metal vs escort "+enemyCount+" units "+int(enemyMetal)+" metal"
                        +(coalition ? "; committed "+committedUnits+" units "+int(committedTotal)+" metal from "+teams+" team(s), "+LanesOf(op)+" lanes" : ""));
                }
            }
            if (enough || timeout || shelled) {
                Log(op.key+" musters "+units+" units, "+int(total)+" metal"
                    +" vs escort "+op.enemyCount+" units "+int(op.enemyMetal)+" metal"
                    +(coalition ? " from "+teams+" team(s); committed "+committedUnits+"/"+need+" units, "+int(committedTotal)+"/"+int(needMetal)+" metal" : "")
                    +(timeout ? " (gather timeout)" : "")+(shelled ? " (shelled)" : ""));
                op.launchAt=((ai.frame+3*SECOND-1)/SECOND)*SECOND;
                AiSendMessage(MSG+"|go|"+op.key+"|"+op.launchAt);
            }
        }
        // Owner 2026-12-11 coalition: a Brush Guard short of its repair crew still commits with the others,
        // CoalitionCrewWaitSeconds after the go (the crew follows).
        const bool crewReady=op.kind!=2 || int(op.crew.length())>=Global::DefensiveGroups::CrewMin
            || (coalition && op.launchAt>=0 && ai.frame>=op.launchAt+Global::DefensiveGroups::CoalitionCrewWaitSeconds*SECOND);
        if (op.launchAt>=0 && ai.frame>=op.launchAt && aiMilitaryMgr.BattleSquadSize(op.squad)>0 && crewReady) Launch(op);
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
    bool ScreenOn() { return Enabled() && Global::DefensiveGroups::Screen; }
    // Owner 2026-12-18 (White Fire Remake: AI 15's T2 plant built artillery screen guns while a human push walked
    // into its base): "Have the artillery battlegroup production halted and remembered when an attack comes close
    // (the kind that summons a defensive squad, like brush guard)". True while this AI answers a Commander
    // Intercept, a Brush Guard that still defends (not converted to a Frontline Assault, not gone quiet) or, as a
    // FRONT, an allied AIR's base emergency; and for ArtyHaltResumeSeconds after the last one ends. why: the cause
    // (the last one seen while the resume clock runs). O(operations + emergencies), once per frame.
    bool ArtyHalted(string &out why) {
        why=artyHaltWhy;
        if (artyHaltAsked==ai.frame) return artyHaltCached;
        artyHaltAsked=ai.frame;
        string cause="";
        if (Enabled() && Global::DefensiveGroups::ArtyHaltOnDefense) {
            for (uint i=0; i<operations.length() && cause==""; ++i) {
                Operation@ op=operations[i];
                if (op.kind==1) cause=op.key+" (commander intercept)";
                else if (op.kind==2 && !op.assault && (op.launched || ai.frame-op.seen<=Global::DefensiveGroups::QuietSeconds*SECOND))
                    cause=op.key+" (brush guard)";
            }
            if (cause=="" && Global::AISettings::Role==AiRole::FRONT && AirEmergencyDefense::Enabled()) {
                AirEmergencyDefense::Emergency@ e=AirEmergencyDefense::ActiveFor(Global::Map::StartPos);
                if (e !is null) cause="AIR team "+e.airTeam+" emergency "+e.serial;
            }
        }
        if (cause!="") { artyHaltWhy=cause; artyHaltUntil=ai.frame+AiMax(0,Global::DefensiveGroups::ArtyHaltResumeSeconds)*SECOND; }
        artyHaltCached=cause!="" || (artyHaltUntil>=0 && ai.frame<artyHaltUntil);
        why=artyHaltWhy;
        return artyHaltCached;
    }
    bool ArtyHalted() { string why; return ArtyHalted(why); }
    // A factory order whose unit is not begun yet (no nanoframe): cancelling it loses nothing.
    bool Unstarted(IUnitTask@ t) {
        IBuilderTask@ b=cast<IBuilderTask>(t);
        return b !is null && b.target is null;
    }
    // Once a second from Tick: logs the halt's start and end, and cancels the artillery screen's unstarted orders
    // (an order a factory already builds finishes). The screen re-orders what it lacks once the halt ends: its
    // orders follow what the battlegroup misses, so nothing is lost. O(tickets).
    void ArtyHaltTick() {
        string why;
        const bool halted=ArtyHalted(why);
        if (halted!=artyHaltLogged) {
            artyHaltLogged=halted;
            Log(halted ? "artillery production halted: "+why+" (screen, artillery squads and their rolls wait)"
                : "artillery production resumed: "+why+" quiet "+Global::DefensiveGroups::ArtyHaltResumeSeconds+" s");
        }
        if (!halted) return;
        int cancelled=0; string names="";
        // An order whose unit is already on the pad finishes (a cancelled nanoframe would be lost).
        for (int k=int(tickets.length())-1; k>=0; --k) {
            Ticket@ ticket=tickets[uint(k)];
            if (ticket.key!=SCREEN || ticket.task is null || ticket.task.IsDead() || !Unstarted(ticket.task)) continue;
            // Remove ownership before Abort can synchronously ask the factory for a task.
            tickets.removeAt(uint(k)); SquadUtility::Unhold(ticket.name);
            ticket.task.Abort();
            ++cancelled; names+=(names=="" ? "" : ", ")+ticket.name;
        }
        if (cancelled>0) Log("artillery screen squad="+screenSquad+": "+cancelled+" unstarted order(s) cancelled while halted ("+names+")");
    }
    bool ScreenAlive() {
        if (screenSquad>=0 && aiMilitaryMgr.BattleSquadSize(screenSquad)<0) screenSquad=-1;
        return screenSquad>=0;
    }
    // Owner 2026-12-12 (Supreme Isthmus lag): units join this AI's one artillery screen battlegroup, made (and
    // launched down the land lane nearest `at`) when none stands. The caller has taken them out of their old
    // squad. Returns the units added, -1 when no battlegroup could be made. O(units).
    int ToScreen(const array<CCircuitUnit@> &in units,const AIFloat3 &in at,const string &in why) {
        if (units.length()==0) return 0;
        bool made=false;
        if (!ScreenAlive()) {
            string tmpl=Global::DefensiveGroups::ScreenTemplate;
            if (!BattleSquads::Has(tmpl)) tmpl=BattleSquads::Has(Global::DefensiveGroups::InterceptLaneTemplate) ? Global::DefensiveGroups::InterceptLaneTemplate : Global::DefensiveGroups::BrushTemplate;
            screenSquad=aiMilitaryMgr.BattleSquadCreate(tmpl,"Artillery Screen",at);
            if (screenSquad<0) { Log(why+": no artillery screen battlegroup could be made"); return -1; }
            made=true;
        }
        int added=0;
        for (uint k=0; k<units.length(); ++k) {
            CCircuitUnit@ u=units[k];
            if (u is null || ai.GetTeamUnit(u.id) is null || !aiMilitaryMgr.BattleSquadAdd(screenSquad,u)) continue;
            IUnitTask@ route=aiMilitaryMgr.BattleSquadTask(u);
            if (route !is null && u.task !is route) aiMilitaryMgr.TransferUnit(u,route);
            ++added;
        }
        if (made) {
            if (added==0) { aiMilitaryMgr.BattleSquadRelease(screenSquad); screenSquad=-1; Log(why+": the units refused the artillery screen"); return -1; }
            aiMilitaryMgr.BattleSquadLaunch(screenSquad);
            BattleSquads::TrackNearestLane(screenSquad,at);
            BattleSquads::PressOn(screenSquad);   // owner 2026-12-16: never park at a dead lane end
        }
        Log(why+": "+added+" of "+units.length()+" unit(s) join "+(made ? "the new " : "")+"artillery screen squad="+screenSquad);
        return added;
    }
    // An operation that shared an ending intercept's squad ends with it: no hand-over, its tickets and crew stop.
    void EndShared(uint index,const string &in why) {
        Operation@ op=operations[index];
        operations.removeAt(index);
        if (op.leader==ai.teamId) AiSendMessage(MSG+"|end|"+op.key);
        if (op.kind==1) AiSendMessage(MSG+"|botend|"+op.key);
        for (int k=int(tickets.length())-1; k>=0; --k) if (tickets[k].key==op.key) {
            Ticket@ ticket=tickets[k]; tickets.removeAt(uint(k));
            if (ticket.task !is null && !ticket.task.IsDead()) ticket.task.Abort();
            SquadUtility::Unhold(ticket.name);
        }
        for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].task !is null && !op.crew[k].task.IsDead()) op.crew[k].task.Abort();
        DropHeld(op);
        Log(op.key+" ends with the squad ("+why+"): no hand-over");
    }
    // Owner 2026-12-19 BrushOutlivesIntercept (Esker Creek 11:21: comm-6427 ended when quejour's commander fell
    // behind its Centurions, which ended brush-14 sharing its squad with 39 units committed; brush-14 reopened
    // empty and launched after TECH's Fusion died). Before an ending intercept's squad goes to the artillery
    // screen, every Brush Guard sharing it moves the members it admitted into one new Brush Guard squad, launched
    // if the old one was, rallying at its pinned rally; the intercept's own members still go to the screen (owner
    // 2026-12-12). O(operations x members).
    void KeepBrushes(int squad,const string &in why) {
        int fresh=-1;
        for (uint k=0; k<operations.length(); ++k) {
            Operation@ b=operations[k];
            if (b.squad!=squad || b.kind!=2) continue;
            if (fresh<0) {
                const AIFloat3 at=b.pinned.x>=0.0f ? b.pinned : aiMilitaryMgr.BattleSquadPosition(squad);
                fresh=aiMilitaryMgr.BattleSquadCreate(Global::DefensiveGroups::BrushTemplate,"Brush Guard",at);
                if (fresh<0) return;
                aiMilitaryMgr.BattleSquadDefense(fresh,2,-1,b.site);
            }
            int moved=0;
            for (uint i=0; i<b.members.length(); ++i) {
                CCircuitUnit@ u=ai.GetTeamUnit(b.members[i]);
                if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=squad) continue;
                aiMilitaryMgr.BattleSquadRemove(squad,u);
                if (aiMilitaryMgr.BattleSquadAdd(fresh,u)) ++moved;
            }
            b.squad=fresh;
            if (b.launched) aiMilitaryMgr.BattleSquadLaunch(fresh);
            else if (b.pinned.x>=0.0f) aiMilitaryMgr.BattleSquadRally(fresh,b.pinned);
            Log(b.key+" outlives "+why+": keeps "+moved+" unit(s) in its own squad="+fresh+(b.launched ? " (launched)" : ""));
        }
    }
    // Owner 2026-12-12 (Supreme Isthmus 12-12: comm-10242 ended 6 s after brush-14/brush-15 merged into it, the
    // squad went back to brush-14 and its repair crew and members flooded 860 orders/s for 8 minutes): an ended
    // Commander Intercept (already out of `operations`) is never handed to a Brush Guard. Every Brush Guard
    // sharing its squad ends too; InterceptReserveShare of the survivors (by metal, whole units, cheapest first)
    // go to the lane reserve, the rest join the artillery screen. False: the screen is off. O(army + members).
    bool InterceptToScreen(Operation@ op,const string &in why) {
        if (!ScreenOn() || op.squad<0 || aiMilitaryMgr.BattleSquadSize(op.squad)<0) return false;
        const int squad=op.squad;
        if (Global::DefensiveGroups::BrushOutlivesIntercept) KeepBrushes(squad,op.key+" "+why);
        for (int k=int(operations.length())-1; k>=0; --k) if (operations[uint(k)].squad==squad) EndShared(uint(k),op.key+" "+why);
        array<CCircuitUnit@> units;
        for (uint i=0; i<army.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
            if (u is null || aiMilitaryMgr.BattleSquadOf(u.id)!=squad) continue;
            uint at=0;
            while (at<units.length() && units[at].circuitDef.costM>=u.circuitDef.costM) ++at;
            units.insertAt(at,u);
        }
        const AIFloat3 centre=aiMilitaryMgr.BattleSquadPosition(squad);
        for (uint k=0; k<units.length(); ++k) aiMilitaryMgr.BattleSquadRemove(squad,units[k]);
        aiMilitaryMgr.BattleSquadRelease(squad);
        if (units.length()==0) { Log(op.key+" ended ("+why+"): no survivors"); return true; }
        const AIFloat3 at=centre.x>=0.0f ? centre : units[0].GetPos(ai.frame);
        float total=0.0f; for (uint k=0; k<units.length(); ++k) total+=units[k].circuitDef.costM;
        const float share=total*Global::DefensiveGroups::InterceptReserveShare;
        const int lane=BattleSquads::LaneAt(at);
        array<CCircuitUnit@> keep;
        float given=0.0f; int donated=0;
        for (int k=int(units.length())-1; k>=0; --k) {
            CCircuitUnit@ u=units[uint(k)];
            if (given+u.circuitDef.costM<=share && DonateToReserve(u,lane,op.key)) { given+=u.circuitDef.costM; ++donated; }
            else keep.insertLast(u);
        }
        ToScreen(keep,at,op.key+" ended ("+why+"), "+donated+" unit(s) to the lane reserve of lane "+lane);
        return true;
    }
    // Owner 2026-12-19 (Swirly Rock live, AI 10 brush-10 launched 14:48 and refilled to 24:00: MickeyTheQ's
    // commander sat at (5600,600), 56% of the way to the enemy, behind its Beamer porc at 47-52%; AI 10 fed
    // Prometheus, Gladiators and Phobos into it one by one, to Beamers, Hounds and Sharpshooters, and kept building more): "The
    // commander had retreated from our base. What should happen in that case is to order the t2 factory to produce an
    // artillery group to attack down the lane, and add the remaining commander intercept heavies and lights to that
    // artillery group." A launched Brush Guard of ours that has had a seen enemy commander within BrushRetreatRadius
    // of its battlegroup standing past BrushRetreatProgress (home -> enemy, Axes) for BrushRetreatSeconds ends: no
    // more refills, and its units join the artillery screen down the nearest lane (InterceptToScreen, whose
    // factories then build ScreenArtillery guns and hulls). Every second: O(operations x ground contacts).
    void BrushRetreatTick() {
        const float minProgress=Global::DefensiveGroups::BrushRetreatProgress;
        if (minProgress<=0.0f || !ScreenOn() || operations.length()==0) return;
        AIFloat3 home,enemy; Axes(home,enemy);
        const float ex=enemy.x-home.x, ez=enemy.z-home.z, len2=ex*ex+ez*ez;
        if (enemy.x<0.0f || len2<1.0f) return;
        const float r=Global::DefensiveGroups::BrushRetreatRadius, r2=r*r;
        const int contacts=aiBattle.GetGroundContactCount();
        for (int i=int(operations.length())-1; i>=0; --i) {
            if (uint(i)>=operations.length()) continue;
            Operation@ op=operations[uint(i)];
            if (op.kind!=2 || !op.launched || Host(op.squad) !is op) { if (op.kind==2) op.retreatSince=-1; continue; }
            const AIFloat3 at=aiMilitaryMgr.BattleSquadPosition(op.squad);
            if (at.x<0.0f) continue;
            float deepest=-1.0f; int commander=-1; AIFloat3 seen;
            for (int c=0; c<contacts; ++c) {
                CCircuitDef@ d=ai.GetCircuitDef(aiBattle.GetGroundContactDefId(c));
                if (d is null || !d.IsRoleAny(Unit::Role::COMM.mask)) continue;
                const AIFloat3 p=aiBattle.GetGroundContactPos(c);
                if (MapHelpers::SqDist(at,p)>r2) continue;
                const float progress=((p.x-home.x)*ex+(p.z-home.z)*ez)/len2;
                if (progress>deepest) { deepest=progress; commander=c; seen=p; }
            }
            if (commander<0 || deepest<minProgress) { op.retreatSince=-1; continue; }
            if (op.retreatSince<0) {
                op.retreatSince=ai.frame;
                Log(op.key+" faces a commander back at "+int(deepest*100.0f+0.5f)+"% ("+int(seen.x)+","+int(seen.z)+"), "
                    +int(sqrt(MapHelpers::SqDist(at,seen)))+" from its battlegroup; ends in "+Global::DefensiveGroups::BrushRetreatSeconds+" s if it stays");
            }
            if (ai.frame-op.retreatSince<Global::DefensiveGroups::BrushRetreatSeconds*SECOND) continue;
            const string why="commander back at "+int(deepest*100.0f+0.5f)+"% for "+((ai.frame-op.retreatSince)/SECOND)+" s";
            operations.removeAt(uint(i));
            // No end message: each coalition AI ends its own copy here, so its units go to its own screen.
            for (int k=int(tickets.length())-1; k>=0; --k) if (tickets[k].key==op.key) {
                Ticket@ ticket=tickets[k]; tickets.removeAt(uint(k));
                if (ticket.task !is null && !ticket.task.IsDead()) ticket.task.Abort();
                SquadUtility::Unhold(ticket.name);
            }
            for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].task !is null && !op.crew[k].task.IsDead()) op.crew[k].task.Abort();
            DropHeld(op);
            Log(op.key+" ends: "+why+"; no more refills, its units go to the artillery screen");
            if (!InterceptToScreen(op,why)) { aiMilitaryMgr.BattleSquadRelease(op.squad); Log("released "+op.key); }
        }
    }
    // While the artillery screen stands, our existing factories add Screen units up to ScreenArtilleryMax living +
    // ordered (ScreenPendingMax orders at a time). Owner 2026-12-16 screen first: while the squad's screen (any armed
    // ground member that is not a ScreenArtillery gun, plus ordered ScreenHulls) is under ScreenPerGun x its guns,
    // the order is a ScreenHulls hull; else a ScreenArtillery gun. Least represented first, ties in list order.
    // Owner 2026-12-18 (Forge AI 15: 15 guns took 15 of the 16 places, so a screen that died was rebuilt one hull at
    // a time): ScreenArtilleryMax caps the guns only; the screen is refilled to ScreenPerGun x the guns whatever the
    // guns' count, ordered from our T2 production while the battlegroup stays forward (the hulls walk to it).
    // Commander Intercept production comes first. O(army + tickets x list).
    IUnitTask@ ScreenFactoryTask(CCircuitUnit@ f) {
        if (!ScreenOn() || !ScreenAlive()) return null;
        for (uint i=0; i<operations.length(); ++i) if (operations[i].kind==1) return null;
        if (ArtyHalted()) return null;   // owner 2026-12-18: halted while an attack is close (ArtyHaltTick)
        const array<string>@ guns=@Global::DefensiveGroups::ScreenArtillery;
        const array<string>@ hulls=@Global::DefensiveGroups::ScreenHulls;
        array<int> haveGun(guns.length(),0), haveHull(hulls.length(),0);
        int pending=0, total=0, gunCount=0, hullCount=0;
        for (uint k=0; k<tickets.length(); ++k) if (tickets[k].key==SCREEN) {
            ++pending; ++total;
            int n=guns.find(tickets[k].name); if (n>=0) { ++haveGun[uint(n)]; ++gunCount; continue; }
            n=hulls.find(tickets[k].name); if (n>=0) { ++haveHull[uint(n)]; ++hullCount; }
        }
        if (pending>=Global::DefensiveGroups::ScreenPendingMax) return null;
        for (uint i=0; i<army.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
            if (u is null || u.circuitDef is null || aiMilitaryMgr.BattleSquadOf(u.id)!=screenSquad) continue;
            int n=guns.find(u.circuitDef.GetName());
            if (n>=0) { ++haveGun[uint(n)]; ++gunCount; ++total; continue; }
            if (!u.circuitDef.IsMobile() || u.circuitDef.IsAbleToFly()) continue;
            n=hulls.find(u.circuitDef.GetName());
            if (n>=0) { ++haveHull[uint(n)]; ++total; }
            ++hullCount;   // a donated armed hull screens too
        }
        const bool gunsFull=gunCount>=Global::DefensiveGroups::ScreenArtilleryMax;
        const bool wantHull=float(hullCount)<Global::DefensiveGroups::ScreenPerGun*float(gunCount);
        // a hull ordered only because this factory builds no gun: up to the screen a full gun line would want
        const bool hullRoom=float(hullCount)<Global::DefensiveGroups::ScreenPerGun*float(Global::DefensiveGroups::ScreenArtilleryMax);
        if (gunsFull && !wantHull) return null;
        const AIFloat3 at=aiMilitaryMgr.BattleSquadPosition(screenSquad);
        string n="";
        int had=0;
        for (int pass=0; pass<2 && n==""; ++pass) {
            // the wanted kind first; the other kind when this factory cannot build any of the wanted one
            const bool hull=(pass==0)==wantHull;
            if (hull ? !wantHull && !hullRoom : gunsFull) continue;
            const array<string>@ names=hull ? hulls : guns;
            int best=-1, bestHave=0;
            for (uint k=0; k<names.length(); ++k) {
                const int h=hull ? haveHull[k] : haveGun[k];
                CCircuitDef@ d=ai.GetCircuitDef(names[k]);
                if (d is null || !f.circuitDef.CanBuild(d) || (best>=0 && h>=bestHave)) continue;
                if (at.x>=0.0f && !Reachable(d,f.GetPos(ai.frame),at)) continue;
                best=int(k); bestHave=h;
            }
            if (best>=0) { n=names[uint(best)]; had=bestHave; }
        }
        if (n=="") return null;
        CCircuitDef@ d=ai.GetCircuitDef(n);
        SquadUtility::Hold(d,1);
        if (!d.IsAvailable(ai.frame)) { SquadUtility::Unhold(n); return null; }
        IUnitTask@ task=aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER,Task::Priority::HIGH,d,f.GetPos(ai.frame),64.0f),true);
        if (task is null) { SquadUtility::Unhold(n); return null; }
        Ticket@ ticket=Ticket(); ticket.key=SCREEN; ticket.name=n; ticket.factory=f.id; ticket.frame=ai.frame; @ticket.task=task;
        tickets.insertLast(ticket);
        Log("artillery screen squad="+screenSquad+" factory="+f.id+" builds "+n+" ("+had+" of it; guns "+gunCount+", screen "+hullCount
            +(wantHull ? ", screen first" : "")+"; "+total+" in all, gun cap "+Global::DefensiveGroups::ScreenArtilleryMax+")");
        return task;
    }
    void Close(uint index) {
        Operation@ op=operations[index];
        // Remove policy ownership before Abort can synchronously ask for a task.
        operations.removeAt(index);
        const bool shared=Host(op.squad) !is null;
        if (op.kind==1) AiSendMessage(MSG+"|botend|"+op.key);
        for (int k=int(tickets.length())-1; k>=0; --k) if (tickets[k].key==op.key) {
            Ticket@ ticket=tickets[k]; tickets.removeAt(uint(k));
            if (ticket.task !is null && !ticket.task.IsDead()) ticket.task.Abort();
            SquadUtility::Unhold(ticket.name);
        }
        for (uint k=0; k<op.crew.length(); ++k) if (op.crew[k].task !is null && !op.crew[k].task.IsDead()) op.crew[k].task.Abort();
        DropHeld(op);
        // Owner 2026-12-12: an ended Commander Intercept's squad becomes the artillery screen, never a Brush Guard's.
        if (op.kind==1 && InterceptToScreen(op,"released")) return;
        // Owner 2026-12-11 coalition: a squad another operation of ours shares stays with it.
        if (shared && HandOver(op,"released")) return;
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
        DropHeld(op);
        // Owner 2026-12-12: an ended Commander Intercept's squad becomes the artillery screen, never a Brush Guard's.
        if (op.kind==1 && InterceptToScreen(op,why)) return;
        // Owner 2026-12-11 coalition: survivors in a squad another operation of ours shares keep fighting there.
        if (HandOver(op,why)) return;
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
        laneSquads.insertLast(squad);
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
        laneSquads.insertLast(squad);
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
        DefendSalvage::Tick();   // owner 2026-12-16: rez bot salvage crews behind the defend squads
        CurtailScan();           // owner 2026-12-18: T1 constructor curtail while the lane is pushed in
        if (!Enabled()) { while (operations.length()>0) Close(operations.length()-1); return; }
        ArtyHaltTick();   // owner 2026-12-18
        ReinforceTick();         // owner 2026-12-18: recruits for a launched intercept go in batches
        BrushRetreatTick();      // owner 2026-12-19: a Brush Guard facing a commander back past 50% becomes the screen
        if (ScreenAlive() && aiMilitaryMgr.BattleSquadSize(screenSquad)==0) {
            bool waiting=false;
            for (uint k=0; k<tickets.length(); ++k) if (tickets[k].key==SCREEN) waiting=true;
            if (!waiting) { aiMilitaryMgr.BattleSquadRelease(screenSquad); Log("artillery screen squad="+screenSquad+" released: no members"); screenSquad=-1; }
        }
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
                bool brushRow=false;
                for (uint i=0; i<rows.length(); ++i) {
                    const array<string>@ p=rows[i].split("|"); if (p.length()!=6) continue;
                    if (parseInt(p[0])==4) { ProbeDot(parseInt(p[1]),AIFloat3(parseFloat(p[2]),0.0f,parseFloat(p[3])),parseFloat(p[4])); continue; }
                    if (parseInt(p[0])==2) brushRow=true;
                    Call(parseInt(p[0]),parseInt(p[1]),AIFloat3(parseFloat(p[2]),0.0f,parseFloat(p[3])),parseFloat(p[4]),parseInt(p[5]));
                }
                HeavyMass(home,enemy,!brushRow);
            }
        }
        ProbeTick();
        for (int i=int(operations.length())-1; i>=0; --i) {
            if (uint(i)>=operations.length()) continue; // an ended intercept took its sharers with it (EndShared)
            Operation@ op=operations[i];
            const int nativeState=aiMilitaryMgr.BattleSquadDefenseState(op.squad);
            // Owner 2026-12-11 coalition: one operation drives a shared squad (mode, crew, relocation, pulls);
            // the others keep their own call, ready reports and go. Always true with Coalition off.
            const bool drives=Host(op.squad) is op;
            if (op.releaseAsk) {   // owner 2026-12-20: off the destroy callback, so the moves run here
                op.releaseAsk=false;
                if (op.dive && !op.launched && ReleaseDive(uint(i))) continue;
            }
            if (op.kind==2 && drives && nativeState>=4 && !op.assault) {
                op.assault=true; op.guard=-1; op.needsArtillery=false; op.artyFactory=-1; op.relocating=false;
                BattleSquads::TrackAssault(op.squad,op.enemy,op.lane>=0 ? op.lane : BattleSquads::LaneAt(op.site));
                Log(op.key+" converted to Frontline Assault");
            }
            if (op.guard>=0 && aiMilitaryMgr.BattleSquadSize(op.guard)<0) op.guard=-1;
            if (op.guard<=-2 && ai.GetTeamUnit(-2-op.guard) is null) op.guard=-1;
            DeepScan(op);   // owner 2026-12-18
            const int commander=op.kind==1 ? aiMilitaryMgr.CommanderInterceptState(op.target,op.home,op.enemy,
                op.dive ? Global::DefensiveGroups::DiveBoundary : DeepBoundary(op),Global::DefensiveGroups::ContactRadius) : 0;
            const bool ended=op.kind==1 && commander<0;
            if (ended) Log(op.key+" ends: commander "+op.target+" dead or past "+(op.dive ? "DiveBoundary" : "Boundary"));
            // 3 = under water (DLL 2026-12-08): no land weapon can target it, so the intercept, launched or still
            // gathering, ends after InterceptUnderwaterSeconds instead of idling at the shore or the rally.
            if (op.kind==1 && !ended && aiMilitaryMgr.BattleSquadSize(op.squad)>=0) {
                if (commander==3) { if (op.underSince<0) op.underSince=ai.frame; }
                else op.underSince=-1;
                const int underFor=op.underSince>=0 ? ai.frame-op.underSince : 0;
                if (Global::DefensiveGroups::InterceptUnderwaterSeconds>0 && underFor>=Global::DefensiveGroups::InterceptUnderwaterSeconds*SECOND) {
                    Detach(uint(i),"commander "+op.target+" under water "+(underFor/SECOND)+" s"); continue;
                }
            }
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
                // Owner 2026-12-19 (Moonshine arena seed 13): the leader's own dive squad died at 1:47 and its "end"
                // pulled two allies' launched squads (6 units each) off a living commander. A launched intercept or
                // dive whose commander is still there ends only for the leader: the others fight on and end on
                // their own commander check.
                const bool alone=op.kind==1 && op.launched && !ended && aiMilitaryMgr.BattleSquadSize(op.squad)<0;
                if (op.leader==ai.teamId && !alone) AiSendMessage(MSG+"|end|"+op.key);
                if (alone) Log(op.key+" leader squad gone; the commander lives, so the allies' launched squads keep on");
                // Owner 2026-12-18: the commander is dead (or left): the first responder's rez bots go to where the
                // fight ended, launched or not, to recover its wrecks. Dives share the intercept's crew key.
                if (ended && op.leader==ai.teamId && Global::DefensiveGroups::SalvageWreck) DefendSalvage::Wreck("wreck-"+op.target,op.site,op.target);
                Close(uint(i)); continue;
            }
            if (op.kind==1 && op.leader==ai.teamId && ai.frame-op.lastCall>=3*SECOND) {
                op.lastCall=ai.frame;
                AiSendMessage(CallMessage(op));
                // A gantry may have completed since the initial muster. Late
                // responders get the original common launch clock as well.
                if (op.launchAt>=0) AiSendMessage(MSG+"|go|"+op.key+"|"+op.launchAt);
            }
            if (op.kind==1 && !op.dive) RequestBots(op);
            if (op.dive && drives) Hunt(op);   // owner 2026-12-18 Commander Dive: raider groups in range join, before and after launch
            // A Brush Guard merged into a Commander Intercept keeps its repair crew on the shared squad
            // (the first such Brush Guard only; the intercept has no crew of its own).
            const bool crews=drives || (op.kind==2 && Host(op.squad).kind==1 && SquadCrewOwner(op.squad) is op);
            if (op.assault) {
                if (crews) RepairCrew(op);
                continue;
            }
            if (!drives) { if (crews) RepairCrew(op); if (!op.launched) Muster(op); continue; }
            aiMilitaryMgr.BattleSquadDefense(op.squad,op.guard!=-1 ? 3 : op.kind,op.guard!=-1 ? op.guard : op.target,
                op.laneSite.x>=0.0f ? op.laneSite : op.site);
            if (!op.launched) { if (op.pinned.x>=0.0f) aiMilitaryMgr.BattleSquadRally(op.squad,op.pinned); RepinRally(op); }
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
            if (!op.launched) { if (!op.hunter) Pull(op); Muster(op); }
        }
    }
    void Load() {
        BotClear();
        DefendSalvage::Load();
        while (operations.length()>0) Close(operations.length()-1);
        army.resize(0); nextTick=0; nextDetect=0; laneSquads.resize(0); screenSquad=-1;
        artyHaltUntil=-1; artyHaltAsked=-1; artyHaltCached=false; artyHaltLogged=false; artyHaltWhy="";
        const array<Id>@ ids=ai.GetOwnedUnitIds();
        for (uint i=0; i<ids.length(); ++i) { CCircuitUnit@ u=ai.GetTeamUnit(ids[i]); if (u !is null) UnitAdded(u); }
    }
}
#include "commander_bot_support.as"
#include "defend_salvage.as"
