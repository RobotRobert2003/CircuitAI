#pragma once
#include <array>
#include "util/IdMembership.h"
// D-388: the commander controller, the first unit controller
// (unit-controller-architecture.md). Formerly CCommanderControl; behaviour is
// unchanged except the D-389 cloak posture (commander-cloak-policy.md).
//
// Every faction commander type (armcom, corcom, legcom, their evolving
// levels and decoys) is bound to a preset by the controller registry from
// behaviour.json. State and Config are grouped by ability (conceal, retreat,
// fallback, T3, front, work); CommanderRole holds the per-AI script policy.
#include "control/core/CommandWriter.h"
#include "control/core/UnitController.h"
#include "control/kernel/ArtilleryT1Gate.h"
#include "control/kernel/CommanderCombat.h"
#include "control/kernel/CommanderFortification.h"
#include "control/kernel/CommanderGroupWork.h"
#include "control/kernel/CommanderIdleWork.h"
#include "control/kernel/CommanderJammerCoverage.h"
#include "control/kernel/CommanderJammerPlan.h"
#include "control/kernel/CommanderPosture.h"
#include "control/kernel/CommanderTaskOrigin.h"
#include "control/kernel/DefensePlanner.h"
#include "spring/RouteCommand.h"
#include "AIFloat3.h"
#include <cmath>
#include <limits>
#include <map>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

namespace circuit {
class CCircuitAI; class CCircuitUnit; class CCircuitDef; class IUnitTask; class IBuilderTask;

// Values are logged as integers; append new modes only.
enum class CommanderMode { SUPPORT,ASSESS,APPROACH,ALIGN,PENDING,ESCAPE,RECOVER,FALLBACK };

// ---- per-commander state, grouped by ability -------------------------------
struct CommanderConcealState {
    bool requested=false;   // last cloak request sent through the writer by the engagement code
    int unseenUntil=0;      // D-294: withdrawing cloaked from fire it cannot see
    // D-389 posture, re-chosen once a second and on damage.
    int posture=0;          // commander::posture::Posture as int
    bool postureCloak=false;
    bool threatNear=false;  // the posture picture sees a threat in reach now or within the horizon
    int postureNext=0;
    const char* postureReason="";
    int postureChanges=0;   // cloak decision toggles this minute (each one an order)
    bool budgetHold=false;  // over the cloak budget until spend falls to half of it
    bool known=false;       // INV-246: the request flag has been read since the last pause
    int invariantNext=0;
    // Cloak energy, per game minute and as a decaying one-minute window.
    int accountFrame=-1, minute=-1;
    float stillSeconds=0,movingSeconds=0,energy=0,window=0;
};
struct CommanderRetreatState {
    bool energy=false; int energyPlan=-10000,energyCalm=-1; springai::AIFloat3 energyGoal{-1,0,-1};
    int energyThreat=-1,energyLogNext=0; // D-472: last threatened frame while latched; INV-255 log limit
    bool health=false; int healthPlan=-10000,healthShotUntil=-1; springai::AIFloat3 healthGoal{-1,0,-1};
    int lastTaskType=-1;    // D-389: detects the end of a retreat lease
};
// Owner 2026-11-01: withdrawal from scouted enemy laser towers (keep-out) and
// from shelling detected by the commander's own health-loss rate.
struct CommanderKeepOutState {
    bool active=false;            // a keep-out/shelling withdrawal owns the commander
    const char* reason="";
    int goalPlan=-10000,shelledUntil=-1,logNext=0;
    springai::AIFloat3 goal{-1,0,-1};
    int diveTarget=-1,diveStart=-1,diveUntil=-1; // a rare D-gun dive on one tower
    float lastHp=-1; int lastHpFrame=-10000;
    std::vector<std::pair<int,float>> losses; // (frame, health lost) inside the loss window
    // Owner 2026-11-02: drone fire. droneHit: last frame a known drone damaged
    // the commander; droneUntil: the withdrawal holds until this frame.
    int droneHit=-10000,droneUntil=-1;
};
// Owner 2026-11-06 retreat doctrine (CommanderSafety.cpp, Doctrine): fire it
// cannot answer, outranging T2/T3, spam after the opening and the T3 2-second
// rule. Frames are -10000 when never set.
struct CommanderDoctrineState {
    int unseenHit=-10000;   // damaged by a shooter out of LOS (or no attacker id)
    int rangedHit=-10000;   // damaged by a visible shooter beyond our laser reach
    int airHit=-10000;      // damaged by an aircraft
    bool airDrone=false;    // owner 2026-12-02: that aircraft was a drone
    springai::AIFloat3 hitFrom{-1,0,-1}; // last known position of such a shooter
    bool active=false;      // the doctrine owns the commander (retreat or hold)
    const char* reason="";
    int goalPlan=-10000; springai::AIFloat3 goal{-1,0,-1};
    bool holding=false;     // standing still cloaked (spam at a jammer, T3 ambush)
    int spamUntil=-1;       // spam retreat held until this frame
    int recloakUntil=-1;    // after a T3 shot: no new T3 approach until cloaked again
    int shot=-1,shotTarget=-1; // pending doctrine D-gun (frame ordered, target)
    bool cloak=false;       // last doctrine cloak decision (hysteresis)
    int since=-10000;       // frame the current retreat reason started (minimum hold)
    int approachTarget=-1,approachUntil=-1; // a started T3 approach is kept to its shot (bounded)
    int shotCloakUntil=-1;  // after any doctrine D-gun: no new funded T3 approach until cloaked again (bounded)
    const char* lastReason=""; // reason held through the minimum retreat time
    int logNext=0;
};
struct CommanderFallbackState {
    // D-293 fallback: held until `until`, porc line replanned once/second.
    bool active=false;
    int until=-1,planned=-10000,porc=-1,moveUntil=-1;
    int heldPorc=-1,heldPorcUntil=-1; // KI-609: last chosen porc, kept 5 s past its last choice
    int goalSince=-10000;
    float metal=0,reach=0;
    commander::FallbackBoundary boundary;
    springai::AIFloat3 goal,threat;
};
struct CommanderT3State {
    // D-294 T3 engagement: target, resolved plan, shot accounting, juke.
    int target=-1,approach=0,commit=0,shots=0,lastShot=-1,jukeUntil=-1,jukeSide=1;
    int progress=0,ended=-1,started=-1,seen=-1,declined=-1,declinedSeen=-1,reconsider=0;
    int declineFails=0,positionUntil=0,positionTarget=-1;
    bool cornered=false,artillery=false,afus=false;
    int screens=0,screenUntil=0; // bait turrets ordered this engagement
    int screenDef=-1,screenUnit=-1,screenCheck=0;
    float screenProgress=0;
    springai::AIFloat3 screenPos;
    float closest=0,juke=0,standoff=0,minHealth=0,radius=0,splash=0,cost=0,advance=0,reach=0;
    springai::AIFloat3 anchor,lastPos,heading; // heading: last direction of travel
    std::vector<int> distant; int distantFrame=-10000; // artillery beyond scan
};
struct CommanderFrontState {
    springai::AIFloat3 point{-1,0,-1};
    int frame=-10000,yield=0,mexFrame=-10000,progressFrame=0,arrived=-1;
    commander::AdvanceReason reason=commander::AdvanceReason::NO_GOAL;
    int solarNext=0; // failed local placement retry, no recurring timer
    springai::AIFloat3 progressPos;
    // D-356 lane push census of the last FrontPosition: corridor combat
    // screens within scan, the furthest one's lane progress, the anchor
    // bound actually applied (INV-234 re-derives it in Deploy), and the
    // "then home" latch (never released: the meta's "then home").
    int pushScreens=0; float pushScreenProgress=-1,pushBound=-1;
    // The lane progress the recorded front was built at. INV-234 compares
    // this, not a re-projection of the point: on a folded polyline the
    // exact lane point can project onto a later segment (b06 Glacial,
    // +194 elmos), which is geometry, not a goal beyond the bound.
    float pushGoalProgress=-1;
    bool pushHome=false;
    // D-357 corridor mex sweep: distinct spots offered, the last one, and
    // whether the next lane offer is the turret that follows them.
    int laneMexCount=0; bool laneMexTurret=false;
    int expansionMexNext=0;
    springai::AIFloat3 laneMexLast{-1,0,-1};
    // D-482: lane mex spots the engine refused (a structure stands there), and
    // the frame each skip ends; cleared as they expire, at most a few entries.
    std::vector<std::pair<springai::AIFloat3,int>> laneMexSkip;
    // Completion-owned IDs, never borrowed unit pointers. Released with the
    // commander; destroyed/transferred mexes are removed on a work offer.
    std::vector<int> unfortifiedMexes;
    struct TerritoryPlan {
        std::vector<springai::AIFloat3> sites;
        float progress=0;
        bool pending=true;
        int reviewFrame=0;
    };
    std::vector<TerritoryPlan> territoryPlans;
    float territoryProgress=-1;
    float fortifyNextProgress=0;
    int territoryCorridor=-1, territoryClass=-1, fortifyRetry=0, mexFortifyRetry=0;
    bool territoryPending=false;
};
struct CommanderWorkState : commander::WorkIdentity<IUnitTask> {
    int stationaryAssistNext=0; // transient polling deadline, no target ownership
    IUnitTask* stationaryAssistOwner=nullptr; // identity only, never dereferenced
    springai::AIFloat3 stationaryAssistPosition;
    // D-299 work ladder. lineUntil keeps the last fallback line's turret
    // quota open after the fallback ends; task is the last ladder task
    // (address compared only, never dereferenced) that Deploy must not
    // interrupt. timedNext: definition id -> next due frame.
    int lineUntil=-1,lineRetry=0,lineYield=-10000,radarFrame=-10000,lineOutside=-1;
    int reclaimNext=0,idleLogNext=0,idleReason=-1;
    int assistBreakNext=0; // D-490: next frame the energy assist break may run
    int assistClosedUntil=0; // D-493: assist offers stay closed until this frame after a break
    // D-493: where the commander's recent tasks came from (CommanderTaskOrigin.h),
    // a small ring of task addresses (compared, never dereferenced), retired in
    // TaskFinished. Eight entries: the commander holds one task at a time.
    static constexpr int ORIGIN_SLOTS=8;
    std::array<std::pair<const IUnitTask*,commander::TaskOrigin>,ORIGIN_SLOTS> origins{};
    int originNext=0;
    void NoteOrigin(const IUnitTask* t,commander::TaskOrigin o) {
        if(!t) return;
        for(auto& e:origins) if(e.first==t) { e.second=o; return; }
        origins[originNext]={t,o}; originNext=(originNext+1)%ORIGIN_SLOTS;
    }
    commander::TaskOrigin OriginOf(const IUnitTask* t) const {
        for(const auto& e:origins) if(e.first==t) return e.second;
        return commander::TaskOrigin::None;
    }
    void RetireOrigin(const IUnitTask* t) { for(auto& e:origins) if(e.first==t) e={nullptr,commander::TaskOrigin::None}; }
    int assistLowSince=-1,assistLowLog=0; // D-490: INV-263, assisting with energy low since; next log frame
    float reclaimMetalRoom=0,reclaimEnergyRoom=0;
    const char* reclaimReason="not_offered"; // static labels, no allocation/feature ownership
    bool lineDone=false,radarCovered=false,held=false; // held: offered under a fallback
    float reach=0; // AdoptFrontWork: how far task may be kept, else front radius
    springai::AIFloat3 lineAnchor{-1,0,-1},lineThreat,radarPos{-1,0,-1};
    commander::FallbackBoundary boundary; // perimeter when task was offered
    std::map<int,int> timedNext;
};
struct CommanderState : control::ControlledState {
    CommanderMode mode=CommanderMode::SUPPORT;
    int generation=0,seen=-10000,started=0,pending=-1,fired=-1,failed=0;
    int retry=0,target=-1,leaseUntil=0,next=0,lastLog=0,lastDamage=-1;
    // Throttles (owner 2026-10-19): a failed detour or a declined T3 waits
    // 1 s, +1 s per failure in a row, at most 3 s; success resets.
    int detourNext=0,detourFails=0;
    // Owner 2026-12-07 (trapped commander airlift, script TrappedCommander):
    // the movement-failure clock. trapSince is the frame the commander's moves
    // began failing within TrapRadius of trapPos (an engine move failure, a
    // deploy stall or a detour that gave up); trapLast the latest such failure.
    // Cleared once it leaves TrapRadius or no failure came for TrapQuietSeconds.
    // liftHoldUntil: the script's airlift owns the commander until this frame
    // (no controller orders, no stationary assist). Not serialized: a reload
    // starts a fresh clock and the script re-asserts its hold each second.
    springai::AIFloat3 trapPos{-1,0,-1};
    int trapSince=-1,trapLast=-1,trapEvents=0,liftHoldUntil=-1;
    bool immediatePending=false;
    float detourDist=0.f; // distance to the front at the last detour MOVE
    // Same-goal MOVE resend backoff (owner 2026-10-19); anyMoveSent: the last
    // MOVE of any goal (owner 2026-10-24: at most one commander MOVE per second).
    int moveSent=-10000,moveResends=0,anyMoveSent=-10000;
    // Priority D-gun (owner 2026-10-20): frame of the pending override shot,
    // its target, and when that target first stood in reach.
    int priorityShot=-1,priorityTarget=-1,priorityInReach=-1;
    springai::AIFloat3 moveGoal{-1,0,-1};
    float budget=0;
    bool deployed=false,invalidated=false;
    springai::AIFloat3 exit,goal;
    float fundingBudget=0;
    int fundingUntil=-1,fundingTarget=-1;
    std::vector<routecommand::Command> route;
    CommanderConcealState conceal;
    CommanderRetreatState retreat;
    CommanderKeepOutState keep;
    CommanderDoctrineState doctrine;
    CommanderFallbackState fallback;
    CommanderT3State t3;
    CommanderFrontState front;
    CommanderWorkState work;
};

// ---- per-preset settings, grouped by ability ---------------------------------
// Defaults equal the pre-D-388 native defaults; behaviour.json presets and the
// script levers (SetCommanderCombatOption) override them through kConfigTable.
struct CommanderCombatConfig {
    float scan=1000,leash=700,step=96,support=600,minValue=180,killReward=45;
    float hpReserve=.35f,retreat=.45f,recover=.8f,aggression=.25f;
    float shots=2,margin=150,escapeSeconds=4.3f,alignSeconds=.6f;
    float maxApproach=180,maxSeconds=12,cloakSeconds=1.5f,donorReserve=1200;
    float friendlyMargin=12,normalRange=.85f;
    float detectionMargin=32;
    float moveResendSeconds=0;   // 0: a swallowed/failed MOVE is resent every tick
    float afusDefenceRadius=0;   // opt-in script policy; zero preserves ordinary combat
    // Owner 2026-10-20: a Juggernaut, Titan, Behemoth or Sol Invictus in D-gun
    // reach is shot ahead of everything else (script priority_dgun 0 = off).
    float priorityDGun=1;
    float sensorMemory=10;       // seconds a lost mobile sensor still counts (D-293)
};
struct CommanderSafetyConfig {
    float healthRetreat=0,healthShotSeconds=2;
    // Owner 2026-11-01: a health retreat lasts until healthRecover (0: combat.recover).
    float healthRecover=0;
    float decoyHealthRetreat=.9f,decoyHealthRecover=.95f;
    float decoyBait=1; // reuse safety/lane work, never plan a real-commander D-gun attack
    float jamSafe=0,jamHeavyCost=900;
    // Owner 2026-11-25 (Swirly Rock, AI 14 armcom 573): a FRONT commander's front
    // goal and work sites stay inside live friendly jammer cover (jammer radius
    // minus jamLeashMargin; a mobile jammer adds jamLeashMobileLead, it follows).
    // Off while no active jammer stands within jamLeashSearch (early game).
    float jamLeash=0,jamLeashMargin=64,jamLeashSearch=3000,jamLeashMobileLead=128;
    // Owner 2026-11-25: once the leash was on and the last jammer is gone, the
    // commander holds jamLeashHoldBehind behind the furthest forward friendly
    // porc on its lane (no goal or work site ahead of that) until a new jammer
    // is live (jamLeashHold 1).
    float jamLeashHold=0,jamLeashHoldBehind=300;
    float cloakEnergyRetreat=0,cloakRetreatDistance=600;
    // D-472: seconds without threat after which an energy retreat whose
    // reserve the team cannot store ends anyway. 0 keeps the D-373 latch.
    float cloakEnergyRelease=0;
    // Owner 2026-11-01 tower keep-out: stay towerMargin outside the weapon range
    // of scouted enemy LLTs, Beamers, Twin Guards and Cacophonies; dive one alone
    // rarely (towerDiveChance per tower per towerDiveCooldown seconds).
    float towerKeepOut=1,towerMargin=100,towerDiveChance=0,towerDiveCooldown=180,towerDiveHealth=.85f;
    // Owner 2026-11-03 porc keep-out: every commander also stays towerMargin
    // outside the reach of (a) any ghost porc, an armed enemy structure image out
    // of radar and LOS whose spot was not seen empty, and (b) seen heavy porc,
    // armed structures of techlevel >= porcHeavyTech. Super/long-range statics
    // (land reach > porcMaxRange: LRPC, nukes) are left out. Only a D-gun on a
    // nearby T3 (T3Exempt) may enter. 0 = off.
    float porcKeepOut=1,porcMaxRange=2000,porcHeavyTech=2;
    // Owner 2026-11-07 (Baryon Tar Lake: AI 15's commander stood 875 inside a
    // seen row of Amputators for a ghost radar): seen or radar porc below
    // porcHeavyTech is a disc too when its reach beats the commander's laser by
    // doctrine rangedMargin. 0 = off.
    float porcOutrange=1;
    // Shelling: health lost per second over shellWindow, mostly unexplained by
    // visible enemies in reach, with no radar dot closer than shellDotRange.
    // The commander steps shellStep back, keeps out of a shellZone disc there
    // for shellZoneSeconds and holds the withdrawal shellHold seconds. 0 rate = off.
    float shellLossRate=35,shellWindow=5,shellUnexplained=.5f,shellDotRange=500;
    float shellStep=600,shellZone=450,shellZoneSeconds=45,shellHold=8;
    // Owner 2026-11-02: under drone fire (carrier/hive drones) the commander
    // withdraws droneStep toward its rear and holds droneHold seconds after the
    // last drone hit. A nearby T3 it can D-gun still comes first. 0 = off.
    float droneRetreat=1,droneHold=6,droneStep=600;
    // Owner 2026-11-04: commanders never pursue a group of enemy T1/T2
    // combatants worth at least heavyMetal together (members within
    // heavyGroupRadius of each other). A member at most heavyLeash beyond D-gun
    // reach may be stepped toward and shot (PriorityDGun), never farther. Each
    // member's weapon range plus heavyMargin is a keep-out zone held heavyHold
    // seconds after it was last seen there, so the keep-out withdrawal walks
    // the commander away and the front goal and work sites stay outside. A T3
    // nearly in D-gun reach (T3Exempt) still comes first. Not at home. 0 = off.
    float heavyNoChase=1,heavyMetal=600,heavyGroupRadius=400,heavyLeash=50,heavyHold=6,heavyMargin=100;
};
// Owner 2026-11-06 retreat doctrine levers (doctrine 0 = the old behaviour).
struct CommanderDoctrineConfig {
    float doctrine=1;
    float cloakRunway=5;     // seconds the bank must fund a moving cloak to switch it on
    float cloakKeep=1;       // ...and to keep an active doctrine cloak on
    float hitHold=3;         // retreat held this long after the last hit it cannot answer
    float rangedMargin=50;   // a visible shooter this far beyond our laser reach is "from range"
    float t3Close=2;         // a T3 is approached only when D-gun reach is this many seconds away
    float t3Margin=100;      // elmos past a T3's weapon reach that still count as danger
    float recloakSeconds=8;  // bound on the after-shot wait for the cloak to come back
    // Owner 2026-11-23 (Smolders, unit 14540 vs Titan): with a T3 approached or
    // near and the cloak funded, the doctrine D-gun takes T3s only (1; 0 = any
    // enemy in reach, the old rule). After any doctrine D-gun a funded commander
    // starts no new T3 approach until cloaked again, for at most t3CloakWait s (0 = off).
    float t3OnlyShots=1;
    float t3CloakWait=5;
    float outrangeTier=2;    // mobile tier from which an outranging shooter forces a retreat
    float spamMinutes=10,spamCount=5,spamCost=150,spamRange=2,spamHold=5;
    float jammerSearch=3000; // spam retreat looks for an active friendly jammer this far
    float step=600;          // retreat step
    float supportHoldFire=1; // a support/posture cloak holds fire (no decloak on air or spam)
    // A T3 inside baseRadius of our base (and not walking out) may be closed on
    // cloaked from up to baseApproach, the old priority D-gun reach (0 = off).
    float baseRadius=1500,baseApproach=1000;
};
// D-389 cloak posture levers (commander-cloak-policy.md section 4.4).
struct CommanderCloakConfig {
    float posture=1;            // 0: never cloak preventively (no posture cloak)
    float threatRadius=1500;    // remembered and visible enemies considered
    float horizon=4;            // seconds ahead an approaching threat counts
    float outrangeMargin=50;    // elmos beyond the laser that count as outranging
    float outrangeDps=120;      // outranging dps that forces a withdrawal
    float artilleryDps=60;      // artillery dps that forces a withdrawal
    float artilleryRange=600;   // a ballistic weapon at least this long is artillery
    float retreatSeconds=6;     // time to die below which the commander withdraws
    float escapeSeconds=3;      // time to die below which it escapes cloaked
    float brawlMargin=1.5f;     // clear time x margin must stay below time to die
    float dgunKills=2;          // short-range units one D-gun line is credited with
    float ambushSeconds=20;     // ambush only when the approaching enemies would kill it this fast
    float withdrawCloakSeconds=10; // a withdrawal cloaks only below this time to die
    float memorySeconds=60;     // remembered enemies older than this are dropped...
    float memoryCap=600;        // ...and their position uncertainty is capped here
    float budget=.15f;          // cloak energy per minute as a share of income (0: no cap)
    float frontIncome=0;        // 0 disables FRONT economy cloak; enabled by active JSON
    float decoyFrontIncome=0;   // decoys are visible bait unless explicitly opted in
    float stillSeconds=10;      // bank seconds a stationary cloak must be funded for
    float period=30;            // frames between posture choices
    float log=1;                // per-minute cloak energy log line
    float blipDps=60;           // assumed dps of a radar blip of unknown type
    float blipRange=450;        // assumed range of a radar blip of unknown type
};
struct CommanderGroupConfig {
    float defenceMetal=50,defenceEnergy=1000,budgetSeconds=30,budgetFraction=.25f,mexUpgrade=1;
    float jammerEdge=0,jammerIncome=25;
    float jammerGain=.25f,jammerSpacing=.6f,jammerHold=10,jammerOutage=60;
    float mexPriority=3,radarPriority=2,linePriority=1;
    float sensorDefenseBand=3; // weapons at/above this band precede sensor work
    float lightFloor=2; // owner 2026-11-02: light towers kept within radius, ahead of sensors and nanos (0 off)
    // Owner 2026-12-16 (All That Glitters, AI 10: 13 Radar Towers in one patch): at most radarCap
    // radars (own or allied, finished, frames or queued) within radarCapRadius of the anchor; one
    // order per radarSeconds and none while another is unfinished; the 2nd and 3rd stand radarSpread
    // to either side, across the lane to the enemy, where the terrain line to the probe is clearest
    // (radar emitted radarEmitHeight above the ground). radarCap 0: no cap (old behaviour).
    float radarCap=3,radarCapRadius=1000,radarSeconds=60,radarSpread=420,radarEmitHeight=50;
    // Owner 2026-12-02: droneMin+ distinct enemy drones hitting our units within droneRadius of the
    // group anchor in the last droneSeconds: the nearest free seat or the commander (within
    // droneReach) builds one light T1 AA (drone_aa units: Nettle/Thistle/Bramble) by the drone AA
    // site rules, until droneMax static AA cover the anchor; one order per droneCooldown. 0: off.
    float droneAA=0,droneMin=3,droneRadius=900,droneSeconds=8,droneMax=2,droneCooldown=20,droneReach=1200;
    float combatDistance=1000,combatMemory=30,radius=600;
    float maintenance=1,lineReviewSeconds=5,projectHoldSeconds=30;
    // Owner 2026-11-03: probe Juno. 3+ jammed ghost images (in our radar, no
    // signature) within junoPorcRange of our forward-most porc, and the
    // junoSeconds minimum income above junoMetal / junoEnergy: the group's T1
    // constructor builds a Juno junoBehind behind the porc nearest them.
    float junoProbe=0,junoMetal=45,junoEnergy=1200,junoSeconds=10,junoPorcRange=1200;
    float junoBehind=250,junoHoldSeconds=180,junoMax=2;
    // Owner 2026-12-11 (King's Assault): a FRONT with metal and energy banked
    // (junoBankMetal / junoBankEnergy) may build the probe Juno on junoBankScale
    // of the income gate; team 15 sat at ~1000-1150 E/s with 3800 M banked for
    // 90 s while a jammed cluster blocked its lane.
    float junoBankMetal=1500,junoBankEnergy=6000,junoBankScale=0.75f;
    float rebaseGap=0,rebaseBehind=300,rebaseSeconds=10;
    // D-475 tactical queue: launchers in a reserved block, once the group has
    // tacticalT2 T2 members (0: off), more than tacticalMetal stored metal and
    // energy above tacticalEnergy of storage without a stall.
    float tacticalT2=0,tacticalMetal=4000,tacticalEnergy=.25f;
    float tacticalCols=3,tacticalRows=3,tacticalMinFill=.5f,tacticalRear=300;
    float tacticalRetrySeconds=10,tacticalOrderSeconds=300;
    // D-479: static artillery in the tactical queue. T2 (Rattlesnake class)
    // from artilleryT2Income metal/s; the T1 fallback (Gauntlet class) from
    // artilleryT1Income, below the T2 income or with no T2 seat. Both need the
    // metal floating (bank >= artilleryBank of storage, or spare income >=
    // artillerySpare), the energy bank >= artilleryEnergy of storage without a
    // stall and, with artilleryEnergyCover, spare energy income covering the
    // turret's build draw. Incomes 0: off.
    float artilleryT2Income=0,artilleryT1Income=0,artilleryBank=.75f,artillerySpare=15;
    float artilleryEnergy=.5f,artilleryEnergyCover=1;
    // D-495: the T1 gun's gate (control/kernel/ArtilleryT1Gate.h). A target:
    // an enemy T1 gun within t1Counter of one of our structures, or armed enemy
    // structures worth t1Value x the gun's metal within t1Cluster round a
    // defence whose height-adjusted range reaches t1MobileRange. The site
    // reaches it (range +/- t1HeightGain per elmo of height, less t1Margin)
    // outside every known enemy weapon (+ t1Margin). Targets seen within
    // t1VisionSeconds; at most t1Max T1 guns per AI; replanned at most once
    // per t1EvalSeconds.
    float artilleryT1Counter=1400,artilleryT1Value=1,artilleryT1Cluster=400,artilleryT1MobileRange=820;
    float artilleryT1HeightGain=.6f,artilleryT1Margin=64,artilleryT1VisionSeconds=30,artilleryT1Max=2;
    float artilleryT1EvalSeconds=10;
    // D-480: the FRONT seat's T1 constructor in the group takes every open mex
    // it owns in its base (seatBaseRadius of the start), then every one along
    // its lane up to the commander (seatApproachAhead past it), before any
    // other group work. seatMex 0: off.
    float seatMex=0,seatBaseRadius=1200,seatApproachAhead=0;
    // A blocked spot: features within seatClearRadius are reclaimed first; any
    // other blocker skips the spot for seatSkipSeconds.
    float seatClearRadius=64,seatSkipSeconds=30;
    // D-483: construction turrets a finished group job owes: a T1 defence
    // nanoT1, a T2 defence (BAR techlevel 2+) nanoT2, any other job nanoOther.
    float nanoT1=1,nanoT2=1,nanoOther=1;
    // D-481: a T2 group constructor upgrades our own front-line T1 geo to the
    // fortified one (Prude, Cerberus, Rampart). Front line: in the group lane band
    // and within group radius plus build reach of the commander (where it places
    // porc) to start; kept while within geoFrontRadius. geoFortify 0: off.
    float geoFortify=0,geoIncome=20,geoFrontRadius=1800;
    // D-488: 1 reclaims our plant on a forward vent when the fortified geo does not stack on it.
    float geoReclaim=1;
    // After a guard geo (Cerberus) finishes: geoGuardFront light lasers
    // geoGuardFrontOffset ahead along the lane, geoGuardSpacing apart, and
    // one flak geoGuardSideOffset to each side; plan dropped after geoGuardSeconds.
    float geoGuardFront=2,geoGuardFrontOffset=192,geoGuardSpacing=128,geoGuardSideOffset=192,geoGuardSeconds=240;
    // D-476: expansion jobs the group runs at once (one per constructor); 1
    // keeps the single shared job of D-470 and earlier.
    float expansionJobs=1;
    // Owner 2026-11-30 (CommanderPad.cpp): a "pad" is the ground within padRadius of a group
    // build site. At most padArtilleryMax T2 pop-up artillery (artilleryT2Defs) and padHltMax
    // T1.5 heavy laser towers (padHltDefs) of ours stand or are queued in one pad (0: no cap).
    // Further forward is a new pad; porc_front_line.as reclaims the ones left behind.
    float padRadius=500,padArtilleryMax=0,padHltMax=0;
    // Owner 2026-11-30 (Mescaline, AI 15: 9 Twin Guard nanos within ~550 elmos): at most padNanoMax construction
    // turrets (padNanoDefs) of ours per pad; the nano debt (D-483) owed past that is dropped, not kept. 0: no cap.
    float padNanoMax=0;
    // Owner 2026-11-30 (terrain/HighGround.h): group static artillery goes to the highest reachable buildable
    // ground at least highGroundGain above its site within highGroundRadius, no more than highGroundForward
    // further towards the enemy; else the site stands. highGround 0: off.
    float highGround=0,highGroundRadius=300,highGroundGain=24,highGroundForward=64;
    // Owner 2026-12-02: higher ground no seat can stand within build distance of is asked of an AIR ally's air
    // constructors (script AirBuildRequest, CommanderAirAsk*); that gun is not built on the ground site while the
    // ask is pending (highGroundAirPendingSeconds) or after an AIR built it (highGroundAirServeSeconds); a failed
    // ask builds on the ground site and asks nothing for that spot for highGroundAirRetrySeconds. 0: off.
    float highGroundAir=0,highGroundAirPendingSeconds=290,highGroundAirServeSeconds=1200,highGroundAirRetrySeconds=600;
    // Owner 2026-12-04 (Glitters AI 10 Rattlesnake on a slope below a plateau 280 elmos ahead): air-only high ground
    // may lie up to highGroundAirForward ahead of the site, and beats a reachable ground spot when it stands at least
    // highGroundAirPrefer higher. highGroundAirPrefer < 0: a reachable ground spot always wins (old behaviour).
    float highGroundAirForward=300,highGroundAirPrefer=64;
    // Owner 2026-12-07 (AI 12 Persecutor built below the asked high ground at (4961,6774)): while an air ask of the
    // gun's tier is pending within highGroundAirBlockRadius of a candidate site, that candidate orders no ground gun
    // either (another seat's site in the same pass is the same gun). 0: off (old behaviour).
    float highGroundAirBlockRadius=400;
    // Owner 2026-12-04 (Stronghold AI 14 Gauntlet, ~455 plateau 430 elmos to the side): high ground out to
    // highGroundFarRadius counts when it stands highGroundFarGain more above the site than highGroundGain asks.
    float highGroundFarRadius=480,highGroundFarGain=64;
    // Owner 2026-11-30: a finished T2 special launcher (launcherDefs) of ours within
    // launcherHeavySearch of the anchor gets one T2 heavy porc (launcherHeavyDefs)
    // launcherHeavyAhead elmos ahead of it towards the enemy, by a T2 seat; a heavy of
    // any team within launcherHeavyRadius of that point covers it. Metal: bank at least
    // launcherHeavyBank of the heavy's cost, or spare income >= artillerySpare. 0: off.
    float launcherHeavy=0,launcherHeavyAhead=260,launcherHeavyRadius=350,launcherHeavySearch=1400;
    float launcherHeavyBank=.5f;
    // Owner 2026-11-30: T2 seats rebuild T2 static jammers (groupJammer2) until at least
    // jammerRebuildTarget of the lane samples from jammerRebuildBehind behind to
    // jammerRebuildAhead ahead of the anchor are jammed; checked every
    // jammerRebuildSeconds, from jammerIncome metal/s and jammerRebuildEnergy energy/s. 0: off.
    float jammerRebuild=0,jammerRebuildTarget=.6f,jammerRebuildBehind=1000,jammerRebuildAhead=300;
    float jammerRebuildSeconds=5,jammerRebuildEnergy=500;
};
struct CommanderFrontConfig {
    float workers=2;
    float distance=1600,standoff=650,radius=500,threat=3;
    float repairCombat=0;
    float solarIncome=0,solarStorage=.2f,solarRadius=300,solarDef=-1;
    float solarMaxIncome=0; // hard ceiling for new solar offers; 0 disables the ceiling
    // D-490: solarStall>0 also offers the emergency solar while energy stalls
    // above solarIncome; keepOwnBuild>0 keeps the commander on its own
    // construction through a re-evaluation; assistBreakEnergy is the bank share
    // under which (or stalling) an assisting commander breaks off (0: off).
    float solarStall=0,keepOwnBuild=0,assistBreakEnergy=0;
    // Owner 2026-11-20: once a fusion of ours is finished the commander orders no
    // front solar (solarFusionStop) and reclaims the front solars it ordered
    // (solarReclaim) within solarReclaimRadius of the commander; others are
    // queued as plain reclaim jobs for any builder.
    float solarFusionStop=1,solarReclaim=1,solarReclaimRadius=1200;
    float assistCloseSeconds=0;  // D-493: assist offers stay closed this long after a break
    float mexSeconds=0,stallSeconds=10,detourSeconds=0; // 0: no detour backoff
    float mexAA=-1,mexLos=0,radarSpacing=500;
    float persistent=0,mexDefence=0,lineEnabled=0;
    float mexMinIncome=0,mexBaseRadius=900; // 0 income disables expansion LLT policy
    float lineFog=1000,lineSpacing=1.5f;
    float defenceSpacing=.5f;
    float lineDepth=800,mexOffset=160,workBehind=400;
    float fortifyBank=.5f,fortifyPriority=1;
    float fortifyAdvance=0; // 0: complete the line before advancing
    float corridor=-1,corridorClass=-1,lineDef=-1;
    float pushAhead=0; // 0: old screen-led anchor; positive: continuous lane advance
    // D-356: the push is screen-led (corridor combat units required before
    // the anchor leaves the commander's own progress; 0 = unscreened), ends
    // after pushUntilSeconds or once observed enemy riot metal reaches
    // pushHomeRiot ("then home"; 0 = never), and FRONT offers beyond lane
    // half-width + laneMargin are declined (0 = the commander's build distance).
    float pushScreen=0,pushUntilSeconds=0,pushHomeRiot=0,laneMargin=0;
    // D-357: corridor mex sweep. Spots within half-width + mexReach (0 = build
    // distance) of the lane, from mexBehind behind the commander to mexAhead
    // ahead of it; enemy extractors on those spots are captured when
    // mexCaptureEnemy; one line turret per mexTurretEvery corridor mexes.
    float mexReach=0,mexBehind=400,mexAhead=600,mexCaptureEnemy=0,mexTurretEvery=0;
    // D-478: radius (elmos) within which the FRONT commander also takes the
    // spots of an orphan lane (no FRONT/SUPPORT seat on it) that it owns, when
    // its own lane sweep finds nothing. 0 keeps the sweep to its own lane.
    float mexAdoptRadius=0;
    float mexEnemyHome=0; // spots this close to an enemy start are never swept (0 = off)
};
struct CommanderT3Config {
    float immediateShot=0,positionSeconds=0; // opt-in balanced combat policy
    float intercept=1,health=.2f,distance=1000;
    // D-294: engagement leash around the anchor, seconds a HOLD target may stop
    // closing before the commander flanks, and the post-kill dodge.
    float leash=900,holdSeconds=4,dodgeSeconds=1.2f;
    float huntLeash=1800; // artillery sits beyond the line; hunting it goes further
    float screen=300; // friendly combat metal in the T3's reach before a 3+ shot kill
    float hunt=0,artilleryApproach=180,trade=0,retrySeconds=2,declineGate=0;
    float cloakedVolleyRisk=1; // script tunes uncertain new targeting; in-flight damage stays full
    float baitDef=-1,baitCount=0,baitMargin=150,baitDistance=120,baitSpacing=80,baitTimeout=5;
};
struct CommanderFallbackConfig {
    // D-293: fall back to the backline porc line before a capable group.
    float metal=400,rangeScale=2,groupRadius=400;
    float offset=120,search=2000,holdSeconds=3,porcRange=1500;
    float prepareSeconds=4; // safe station arrival/preparation buffer; script/JSON lever
    float goalHoldSeconds=0; // 0: the fallback goal may change every replan
    // Owner 2026-12-18: before duel_seconds of game time, a healthy commander (health share at least
    // duel_health) does not fall back from enemy commanders: their metal is left out of the fallback group,
    // so the commander stands and fights a lone or lightly escorted early commander. Escorts still count.
    float duelSeconds=0,duelHealth=.5f;
};
struct CommanderWorkConfig {
    float stationaryAssist=1; // assist/repair in reach while the current owner holds
    // D-299 FRONT work ladder. radius 0 = the commander's own LOS.
    float radius=0,clearance=400,repairHealth=.98f,reclaimStorage=.95f,reclaimMetal=1;
    float reclaimEnergy=25,reclaimEnergyStorage=.9f,reclaimEnergyPerMetal=60,reclaimRetry=3;
    float lineIncome=20,lineMin=1,lineMax=6,lineRadius=400,lineSpacing=80,lineHoldSeconds=60,lineRetrySeconds=5;
    float timedInterval=30,timedUntil=300,radarCoverage=.8f,baseRadius=1500;
};
struct CommanderConfig {
    CommanderCombatConfig combat;
    CommanderSafetyConfig safety;
    CommanderCloakConfig cloak;
    CommanderDoctrineConfig doctrine;
    CommanderGroupConfig group;
    CommanderFrontConfig front;
    CommanderT3Config t3;
    CommanderFallbackConfig fallback;
    CommanderWorkConfig work;
};
// Per-AI policy the role script sets (not per unit type).
struct CommanderRole {
    bool enabled=false,advance=false,decoys=false,frontDuty=false,frontReady=false;
    bool work=true; // D-299 ladder and fallback hand-over (script Global::Commander::Work)
    float peakEnergyIncome=0; // FRONT-role income high-water mark; reset when duty ends
    bool frontRecovery=false;
    bool fallback=true;
};

class CCommanderController final : public CUnitControllerBase<CommanderConfig,CommanderState> {
public:
    using State=CommanderState;
    using Mode=CommanderMode;
    explicit CCommanderController(CCircuitAI* ai);

    // IUnitController
    const char* Name() const override { return "commander"; }
    void Attach(CCircuitUnit* unit) override;
    void Detach(int id) override;
    void TeamUnitRemoved(int id) override;
    bool Owns(CCircuitUnit* unit) const override;
    void Update() override;
    void Damaged(CCircuitUnit* unit) override;
    void DamagedBy(CCircuitUnit* unit,CEnemyInfo* attacker) override;
    void MoveFailed(int id) override;
    // Owner 2026-12-07: trapped commander airlift levers (script TrappedCommander).
    int MoveFailSeconds(int id) const;
    void NoteMoveFailed(CCircuitUnit* unit);   // any task's engine move failure
    void LiftHold(int id,int frames);
    void WeaponFired(int id,int weapon) override;
    bool ReceiveMessage(const char* message) override { return ReceiveProjectiles(message); }
    bool SetOption(const std::string& name,float value) override;
    void RestoreAfterLease(CCircuitUnit* unit,int fireState,int moveState) override;
    bool CanResumeTask(CCircuitUnit* unit,IUnitTask* task) const override { return CanResumeFrontTask(unit,task); }

    bool Handles(CCircuitUnit* unit) const;
    bool Jammed(CCircuitUnit* unit);
    bool RetreatCloakFunded(CCircuitUnit* unit) const;
    bool EnergyRetreatFunded(CCircuitUnit* unit) const;
    // D-472: energy the moving-cloak escape needs, and whether the team's
    // storage can hold it (false: the D-373 latch could never release).
    float RetreatCloakReserve(CCircuitUnit* unit) const;
    bool RetreatCloakStorable(CCircuitUnit* unit) const;
    bool EnergyRetreat(CCircuitUnit* unit) const;
    bool HealthRetreat(CCircuitUnit* unit) const;
    int FrontCommanderId() const;
    void TaskFinished(IUnitTask* task,bool done);
    // D-484: the geo definition to build at pos: a T2 geo outside the fortified
    // list on a front-line vent becomes its faction's fortified geo.
    // facing: set to the engine facing the fortified geo fits at (unchanged when def is kept).
    // D-488: only on a forward vent; pos moves to the stack site; nullptr: order nothing there.
    CCircuitDef* FrontGeoDef(CCircuitDef* def,springai::AIFloat3& pos,int& facing) const;
    bool OwnsGroupProject(const IUnitTask* task) const { return IsExpansionJob(task); }
    // Owner 2026-11-02: a committed defense (admitted against seen enemies, or an owner floor)
    bool CommittedGroupProject(const IUnitTask* task) const { const auto* j=ExpansionSlot(task); return j && j->committed; }
    bool IsGroupMember(int id) const;
    bool SetDefenseRule(int slot,const std::string& key,float value);
    IUnitTask* SupportDefenseWork(CCircuitUnit* unit,int anchor,int first,int second,int third);
    IUnitTask* SupportConstruction(CCircuitUnit* unit);
    // Callers may retain diagnostic text across controller state changes.
    // cppcheck-suppress returnByReference
    std::string DescribeDefense() const { return defenseReason; }
    void SyncDefenseClaim(IBuilderTask* task,int& token);
    bool PendingProtection(CCircuitDef* def,const springai::AIFloat3& at);
    bool GroupSiteAllowed(CCircuitUnit* unit,const springai::AIFloat3& site) const;
    bool GroupBuildSiteAllowed(CCircuitUnit* unit,const CCircuitDef* def,const springai::AIFloat3& site) const;
    commander::JammerPlan GroupJammerCoverage(CCircuitUnit* unit,CCircuitDef* def,
        const springai::AIFloat3& center,float searchRadius,const IUnitTask* ignore=nullptr);
    bool RetreatStation(CCircuitUnit* unit,springai::AIFloat3& goal) const;
    float GetReserve() const { return reserve; }
    float GetDeficit() const;
    int GetOperation() const { return operation; }
    // Read-only cached decision state. No callbacks, census or replanning;
    // O(log commanders), called only by the strategic snapshot publisher.
    std::string DescribeFront(int id) const;

    bool ReceiveProjectiles(const char* message);
    IUnitTask* FrontWork(CCircuitUnit* unit,int kind,CCircuitDef* buildDef,float radius);
    // A script-placed task the FRONT commander walks to (the ghost radar, owner
    // 2026-10-28): ladder work up to reach from the commander, so Deploy keeps it.
    bool AdoptFrontWork(CCircuitUnit* unit,IUnitTask* task,float reach);
    bool CanStartRadar(CCircuitUnit* unit);
    void MexFinished(CCircuitUnit* commander, CCircuitUnit* mex);
    bool GroupMayBuild(CCircuitUnit* unit,CCircuitDef* def,const springai::AIFloat3& site) const;
    // A commander or commander group member never takes work at a site inside a
    // keep-out zone (scouted laser tower range, recent shelling).
    bool KeepOutBlocks(CCircuitUnit* unit,const springai::AIFloat3& site) const;
    bool KeepOutWalkBlocks(CCircuitUnit* unit,const springai::AIFloat3& site) const;
    // Owner 2026-11-25 jammer leash: true when the leash is active for this
    // commander and the site lies outside every allowed jammer disc.
    bool JamLeashBlocks(CCircuitUnit* unit,const springai::AIFloat3& site) const;
    bool CanResumeFrontTask(CCircuitUnit* unit, IUnitTask* task) const;
    // D-490: true when IBuilderTask::Reevaluate must not re-ask the policy for
    // this FRONT commander, because the task is its own construction.
    bool KeepsOwnConstruction(CCircuitUnit* unit,IUnitTask* task) const;
    std::vector<commander::DefenceExclusion> DefenceExclusions(CCircuitUnit* unit,CCircuitDef* def,
        const springai::AIFloat3& center,float searchRadius,const IUnitTask* ignore=nullptr) const;

protected:
    void OnPresetAssigned(int defId,int preset) override;

private:
    CCommanderController(const CCommanderController&)=delete;
    CCommanderController& operator=(const CCommanderController&)=delete;
    CommanderRole role;
    CCommandWriter writer;
    std::vector<int> frontDefenceDefs;
    bool IsFrontDefence(const CCircuitDef* def) const;
    // Script owns the one-member roster and faction definitions. IDs are
    // reacquired on every ask and cleared on ownership loss, never wrappers.
    int groupUnit=-1, groupDef=-1, groupNano=-1, groupRadar=-1, groupJammer=-1,groupAA=-1;
    int supportAnchor=-1; // script-owned non-commander group; never enabled for FRONT
    std::array<int,3> supportMaintenanceNext{};
    // Fixed roster: three T2 workers, radar, jammer, decoy. Script owns desired
    // seats; the native shell reacquires IDs and never ties lifetime to an anchor.
    std::array<int,6> groupMembers{{-1,-1,-1,-1,-1,-1}};
    int groupDef2=-1,groupRadar2=-1,groupJammer2=-1,groupAA2=-1;
    State groupState;
    // D-476: the expansion queue, up to commander_group_expansion_jobs jobs at
    // once (formerly the single groupJob). Each slot borrows its task until
    // TaskFinished and carries that job's nano debt and hold lease. Fixed
    // array: every lookup is at most MAX_EXPANSION_JOBS pointer compares.
    static constexpr int MAX_EXPANSION_JOBS=6;
    // committed (owner 2026-11-02): see GroupProjectAllowed; reset when a new task takes the slot.
    struct ExpansionJob { IUnitTask* task=nullptr; bool earnsNano=true,nano=false,committed=false; int until=-1; };
    const ExpansionJob* ExpansionSlot(const IUnitTask* task) const {
        if(!task) return nullptr;
        for(const auto& job:expansionJobs) if(job.task==task) return &job;
        return nullptr;
    }
    void CommitExpansionJob(const IUnitTask* task,bool value) {
        for(auto& job:expansionJobs) if(task && job.task==task) job.committed=value;
    }
    std::array<ExpansionJob,MAX_EXPANSION_JOBS> expansionJobs{};
    int ExpansionCap() const;
    int ExpansionJobCount() const;
    int NanoJobCount() const;
    // Owed nanos no expansion job is building yet (the nano debt that blocks).
    bool NanoUnassigned() const { return groupNanoOwed>unsigned(NanoJobCount()); }
    bool IsExpansionJob(const IUnitTask* task) const;
    IUnitTask* FirstExpansionJob() const;
    IUnitTask* JoinExpansionJob(CCircuitUnit* unit,bool nearby);
    // D-475/D-476: the second group queue. expansionJobs is the expansion
    // queue (every job the group had before); tacticalJob is the tactical
    // queue: one constructor above tactical_metal, any constructor with no
    // expansion work below it. Borrowed like an expansion job, cleared in
    // TaskFinished. The block is the layout group its slots come from; not
    // serialized (after a load a new block is reserved).
    IUnitTask* tacticalJob=nullptr;
    std::vector<int> tacticalDefs;          // launchers, script-owned, first buildable wins
    std::vector<int> artilleryT2Defs,artilleryT1Defs;  // D-479: static artillery, script-owned
    // D-492 / D-493 (CommanderArtillery.cpp): the tactical queue's crowding
    // rule; fire control is the artillery controller's. Script levers
    // (SetOption): the crowding count and radius (0 off).
    mutable int artilleryCrowdLog=0;
    float artilleryLocalMax=0,artilleryLocalRadius=0;
    bool IsArtilleryDef(const CCircuitDef* def) const;
    bool ArtilleryCrowded(const CCircuitDef* def) const;
    // D-479: one reserved block per definition (T1 and T2 footprints differ).
    // Owner 2026-11-13 (CommanderTactical.cpp BlockLauncherWork): once 2 T2 artillery stand in a block, the
    // faction's tactical launcher goes flush against its side or back before any more artillery there.
    // launcher: 0 not yet, 1 ordered (launcherSite), 2 standing or given up.
    struct TacticalBlock {
        int group=0; springai::AIFloat3 centre{-1,0,-1}; float radius=0;
        float axisX=0,axisZ=1,across=0,along=0;
        int launcher=0,launcherTries=0; springai::AIFloat3 launcherSite{-1,0,-1};
        bool launcherStood=false; int abandonUntil=0;  // owner 2026-11-19: stood once / abandoned block cooldown
        mutable int standFrame=-1; mutable bool standValue=false;  // BlockLauncherStanding, cached per frame
        const IUnitTask* launcherTask=nullptr;  // the block's live launcher order; done=1 marks it standing
    };
    std::map<int,TacticalBlock> tacticalBlocks;
    // Owner 2026-11-30 (CommanderPad.cpp): pad caps, the heavy porc ahead of a standing T2
    // launcher and the front jammer rebuild. Definition lists are script-owned. Jobs are
    // borrowed like tacticalJob and cleared in TaskFinished; nothing here is serialized.
    std::vector<int> padHltDefs,padNanoDefs,launcherDefs,launcherHeavyDefs;
    IUnitTask* launcherHeavyJob=nullptr;
    IUnitTask* jammerRebuildJob=nullptr;
    int launcherHeavyNext=0,jammerRebuildNext=0,launcherHeavyFor=-1;
    mutable int padCapLog=-100000;
    struct LauncherHeavy { int tries=0,next=0; };
    std::map<int,LauncherHeavy> launcherHeavies;  // by launcher unit id; pruned when the launcher is gone
    // The cap that applies to def (artillery or HLT), and the list it counts; 0 when none.
    int PadCapFor(const CCircuitDef* def,const std::vector<int>** defs) const;
    // Our units of defs (finished or not) plus our queued group jobs of defs within padRadius of at.
    int PadCount(const springai::AIFloat3& at,const std::vector<int>& defs) const;
    bool PadCapReached(const CCircuitDef* def,const springai::AIFloat3& at) const;
    IUnitTask* GroupLauncherHeavyWork(CCircuitUnit* unit,CCircuitUnit* anchor,int frame);
    IUnitTask* GroupJammerRebuildWork(CCircuitUnit* unit,CCircuitUnit* anchor,int frame);
    bool T2Seat(const CCircuitUnit* unit) const;
    springai::AIFloat3 ForwardAt(const springai::AIFloat3& at) const;
    // Owner 2026-11-30: `site`, or nearby higher ground for a group artillery def (cfg highGround*).
    // Owner 2026-12-02: `air` (optional) is set when that gun is left to an AIR's air constructors (pending or
    // built): the caller orders nothing; `site` is then returned unchanged.
    springai::AIFloat3 ArtilleryHighGround(CCircuitDef* def,const springai::AIFloat3& site,CCircuitUnit* builder,bool* air=nullptr) const;
    // Owner 2026-12-02: air-only high ground asked of an AIR by script. Keyed by the 64-elmo cell of the air site;
    // state 1 = pending, 3 = served (no ground gun; owner 2026-12-07 split from 1), 2 = failed (ground site);
    // `until` its end frame; `tier` the gun's (1 or 2). Asks made
    // since script last drained them wait in airAsksNew. Bounded: one entry per distinct site, expired entries
    // erased when met; nothing here is serialized (a reload asks again).
    struct AirAsk { int key=0; int tier=1; springai::AIFloat3 site; };
    struct AirAskState { int state=0; int until=0; int tier=0; float fromX=-1.f,fromZ=-1.f; };   // from: the asking site
    mutable std::vector<AirAsk> airAsksNew;
    mutable std::unordered_map<int,AirAskState> airAskStates;
public:
    int CommanderAirAskCount() const { return int(airAsksNew.size()); }
    int CommanderAirAskKey(int i) const { return (i>=0 && i<int(airAsksNew.size()))?airAsksNew[i].key:-1; }
    int CommanderAirAskTier(int i) const { return (i>=0 && i<int(airAsksNew.size()))?airAsksNew[i].tier:0; }
    springai::AIFloat3 CommanderAirAskSite(int i) const;
    void CommanderAirAsksClear() { airAsksNew.clear(); }
    void CommanderAirResult(int key,bool built);
private:
    // Owner 2026-12-07: a pending (state 1, unexpired) air ask of `tier` whose air cell centre or asking site lies
    // within highGroundAirBlockRadius of `at`; its key in *key. O(airAskStates), a handful of entries.
    bool AirAskPendingNear(const springai::AIFloat3& at,int tier,int frame,int* key) const;
    mutable int airBlockLog=0;
    int BlockArtilleryBuilt(const TacticalBlock& block,bool frames=false) const;
    // Owner 2026-11-19: no block gun unless this team has a finished EMP launcher
    // (armemp, cortron, legperdition) standing anywhere; answer cached per frame.
    bool TeamEmpLauncherStanding() const;
    bool BlockLauncherStanding(const TacticalBlock& block) const;  // owner 2026-11-20: launcher at this block
    void BlockAbandon(CCircuitDef* def,TacticalBlock& block,int frame);
    mutable int empStandFrame=-1,empGateLog=-100000; mutable bool empStand=false;
    bool BlockLauncherNear(const springai::AIFloat3& site,const CCircuitDef* def) const;
    CCircuitDef* BlockLauncherDef(CCircuitUnit* unit) const;
    // Owner 2026-11-19: the def id of a reserved T2 artillery block near `pos` whose launcher is due
    // (2 guns finished, none ordered or standing), or -1; asked before TacticalChoice so other gates can't skip it.
    int DueBlockLauncher(const springai::AIFloat3& pos) const;
    bool FrameInPorc(CCircuitUnit* frameUnit,int frame) const;  // owner 2026-11-20: frame in enemy porc reach
    IUnitTask* BlockLauncherWork(CCircuitUnit* unit,CCircuitUnit* anchor,CCircuitDef* def,TacticalBlock& block,int frame,bool first=false);
    // D-495 (CommanderArtilleryT1.cpp): the T1 gun's plan, a justified target
    // and a site in its reach outside every known enemy weapon. Built from the
    // side's combat snapshot at most once per artilleryT1EvalSeconds; mutable
    // because TacticalChoice (const) asks for it. Not serialized.
    struct T1Plan {
        int defId=-1;
        artillery_t1::Case why=artillery_t1::Case::None;
        artillery_t1::Contact target;
        springai::AIFloat3 site{-1,0,-1};
        int facing=0;
    };
    std::vector<int> artilleryT1CounterDefs;  // may take counter-battery work, script-owned
    mutable T1Plan t1Plan;
    mutable int t1PlanFrame=std::numeric_limits<int>::min()/2;
    mutable std::vector<artillery_t1::Contact> t1Enemies;  // reused per plan
    // The live T1 job: its target, checked once against the frame (INV-268).
    IUnitTask* t1Job=nullptr;
    artillery_t1::Contact t1JobTarget;
    float t1JobRange=0;
    bool t1JobChecked=false;
    bool IsArtilleryT1Def(const CCircuitDef* def) const;
    bool T2LabStarted() const;
    const T1Plan* ArtilleryT1Plan(CCircuitUnit* unit) const;
    bool ArtilleryT1Site(CCircuitUnit* anchor,CCircuitDef* def,const artillery_t1::Contact& target,T1Plan& plan) const;
    bool ReserveArtilleryT1Site(CCircuitDef* def,TacticalBlock& block);
    void CheckArtilleryT1Job(int frame);
    // D-480: seat mex spots blocked by a unit or structure, and the frame each skip ends.
    std::vector<std::pair<springai::AIFloat3,int>> seatMexSkip;
    // D-485: next frame the seat sweep searches after one that found nothing;
    // a reused spot-exclusion buffer for the seat and lane sweeps; BAR
    // techlevel per definition id (-1 unknown), read once per definition.
    int seatMexNext=0;
    std::vector<springai::AIFloat3> mexSkipScratch;
    mutable std::vector<signed char> defTier;
    int DefTier(const CCircuitDef* def) const;
    // D-481: the one fortified-geo job, its definitions (script-owned) and the
    // guard plans of finished guard geos. Task pointers clear in TaskFinished.
    IUnitTask* geoJob=nullptr;
    springai::AIFloat3 geoJobPos;  // D-488: the vent of geoJob (a build or a reclaim)
    int geoNext=0;
    // D-481: per vent, the frame until which a vent the engine or an ally plan refused is not ordered again.
    std::vector<int> geoVentSkip;
    // D-484: vents FrontGeoDef swapped to a fortified geo (front line when ordered);
    // a guard geo finished on one is guarded. Mutable: recorded from a const query.
    // fails: swapped orders there that ended unbuilt; at FRONT_GEO_FAILS the vent keeps its geo.
    static constexpr int FRONT_GEO_FAILS=2;
    struct FrontGeoSite { springai::AIFloat3 pos; int fails=0; };
    mutable std::vector<FrontGeoSite> frontGeoSites;
    // Owner 2026-11-20: sites of the front solars WORK_SOLAR ordered, and the
    // reclaim jobs for them after a fusion stands (task cleared in TaskFinished).
    static constexpr int FRONT_SOLAR_SITES_MAX=64,FRONT_SOLAR_RECLAIMS_MAX=4;
    struct FrontSolarSite { springai::AIFloat3 pos; int defId=-1; };
    std::vector<FrontSolarSite> frontSolarSites;
    struct FrontSolarReclaimJob { int target=-1; IBuilderTask* task=nullptr; };
    std::vector<FrontSolarReclaimJob> frontSolarReclaims;
    static constexpr int FRONT_SOLAR_RETRY_SECONDS=20;
    std::vector<std::pair<int,int>> frontSolarRetry;  // solar unit id, frame its next order may come
    static constexpr int FRONT_SOLAR_COMMANDER_TRIES=3,FRONT_SOLAR_MAX_TRIES=6;
    std::vector<std::pair<int,int>> frontSolarTries;  // solar unit id, reclaim orders made
    int frontSolarFusionCheck=-1000000,frontSolarScanNext=0,frontSolarLogNext=0;
    bool frontSolarFusion=false;
    bool FrontSolarFusionStands(int frame);
    void NoteFrontSolarSite(const springai::AIFloat3& pos,int defId);
    IUnitTask* FrontSolarReclaim(CCircuitUnit* unit,int frame);
    std::vector<int> geoDefs,geoGuardDefs,geoGuardFrontDefs,geoGuardSideDefs;
    // D-481: one plan per guarded geo; each item (front light lasers, then the
    // two side flak) has its own task, so builders work items in parallel.
    // state: 0 to order, 1 ordered, 2 done or given up; retries per item.
    static constexpr int MAX_GEO_GUARD_ITEMS=6;
    struct GeoGuard { springai::AIFloat3 pos; float fx=0,fz=1; int until=0;
        std::array<IUnitTask*,MAX_GEO_GUARD_ITEMS> tasks{}; std::array<char,MAX_GEO_GUARD_ITEMS> state{},retries{}; };
    std::vector<GeoGuard> geoGuards;
    int tacticalNext=0;                     // next block search (frame)
    bool IsTacticalDef(const CCircuitDef* def) const;
    float TacticalBlockRadius(const CCircuitDef* def) const;
    bool OnTacticalBlock(const CCircuitDef* def,const springai::AIFloat3& site) const;
    int GroupT2Count() const;
    bool TacticalEconomy() const;           // the launcher gate (D-475)
    bool ArtilleryEconomy(CCircuitUnit* unit,CCircuitDef* def) const;
    CCircuitDef* TacticalChoice(CCircuitUnit* unit) const;
    bool TacticalJobAllowed(CCircuitUnit* unit,IUnitTask* task,CCircuitUnit* anchor) const;
    bool ReserveTacticalBlock(CCircuitUnit* unit,CCircuitUnit* anchor,CCircuitDef* def,int frame);
    IUnitTask* GroupTacticalWork(CCircuitUnit* unit,CCircuitUnit* anchor,bool nearby);
    IUnitTask* GroupSeatMexWork(CCircuitUnit* unit,CCircuitUnit* anchor);
    bool GeoFrontLine(CCircuitUnit* anchor,const springai::AIFloat3& pos,float radius) const;
    bool GeoJobAllowed(CCircuitUnit* unit,CCircuitUnit* anchor) const;
    IUnitTask* GroupGeoWork(CCircuitUnit* unit,CCircuitUnit* anchor);
    IUnitTask* GroupGeoGuardWork(CCircuitUnit* unit,CCircuitUnit* anchor);
    void PlanGeoGuard(const CCircuitDef* def,const springai::AIFloat3& pos);
    bool TacticalSplit(CCircuitUnit* unit) const;
    springai::AIFloat3 groupNanoSite{-1,0,-1};
    bool groupNanoDue=false;
    // Owner 2026-11-02: a planned defense admitted while enemies were seen in
    // the planner radius is committed; later threat/contact/anchor drift must
    // not release its workers or retire it as an orphan (GroupProjectAllowed).
    int groupLightNext=0,groupLightCount=0; // light-floor census, once per group/second
    int groupRadarNext=0,groupRadarLogNext=0; // owner 2026-12-16: radar order cooldown, skip-log throttle
    IUnitTask* GroupRadar(CCircuitUnit* unit,CCircuitDef* radar,const springai::AIFloat3& center,
        const springai::AIFloat3& probe,int frame);
    float RadarSightMargin(const springai::AIFloat3& from,const springai::AIFloat3& to) const;
    int groupDroneNext=0; // owner 2026-12-02: next group drone AA check (cooldown after an order)
    void GroupDroneAA(CCircuitUnit* anchor,int frame);
    IUnitTask* GroupLightFloor(CCircuitUnit* unit,CCircuitUnit* anchor,int frame);
    // Probe Juno (owner 2026-11-03): one order at a time, outside the shared group job slot.
    IUnitTask* GroupJunoProbe(CCircuitUnit* unit,int frame);
    IUnitTask* junoJob=nullptr; // borrowed until TaskFinished
    int junoNext=0,junoHoldUntil=0,junoOrderFrame=0,junoIdleSince=-1,junoUnit=-1,junoSkipNext=0;
    void WatchJunoJob(int frame); // retires a probe Juno order that is built, stuck or abandoned
    std::array<float,60> junoMetalHist{},junoEnergyHist{}; // per-second income samples, ring
    int junoHistCount=0,junoHistIdx=0;
    unsigned groupNanoOwed=0;
    int groupNext=0,groupAnchorId=-1,groupMaintenanceNext=0,groupUpgradeNext=0;
    commander::FrontRebase groupRebase;
    int groupRebaseNext=0,groupRebaseAnchor=-1;
    unsigned groupRebaseLane=0;
    bool GroupRebaseNeeded(CCircuitUnit* anchor,int frame);
    bool GroupCanBuild(CCircuitDef* def,CCircuitUnit* anchor) const;
    bool GroupCanFund(CCircuitDef* def) const;
    std::array<defense::Rule,defense::MAX_RULES> defenseRules;
    defense::Settings defenseSettings;
    struct DefenseFacts {
        float alpha=0,reload=1,range=0,shotEnergy=0,operatingEnergy=0,warmup=0,coverage=0,shieldRegen=0;
        float ammunitionMetal=0,ammunitionEnergy=0;
        int shieldWeapon=-1,shieldMask=0,interceptMask=0;
        bool nuclear=false,plasma=false,onOff=false;
        struct Weapon { float alphaScale=1,reload=1; };
        std::vector<Weapon> weapons;
    };
    std::map<int,DefenseFacts> defenseFacts; // immutable UnitDef facts, this AI lifetime
    defense::Demands defenseDemand;
    std::array<bool,defense::COUNT> defenseUrgent{};
    bool defenseLocalDanger=true;
    springai::AIFloat3 defenseShieldCenter{-1,0,-1};
    float defenseShieldRadius=0,defensePlasmaAlpha=0;
    std::array<springai::AIFloat3,defense::COUNT> defenseTargets;
    springai::AIFloat3 defenseStation{-1,0,-1};
    int defenseStableSince=0;
    std::array<float,defense::COUNT> defenseActive{},defensePending{};
    std::array<int,defense::MAX_RULES> defenseCounts{};
    std::array<int,defense::MAX_RULES> defensePlacementRetry{};
    IdMembership defenseRepresented;
    int defenseNext=0,defenseOfferNext=0,defenseChoice=-1;
    int defenseDecisionNext=0;
    int defenseCoverageLogNext=0; // D-469: INV-253 log limit
    void CheckOwnGroundDefense(CCircuitUnit* anchor,int frame);
    defense::Evaluation defenseEvaluation;
    // D-470: the anchor's own best rule while the shared choice is seat-only,
    // and the frame that choice became seat-only (grace before the anchor acts).
    defense::Evaluation defenseOwnEvaluation;
    int defenseOwnChoice=-1,defenseSeatWaitSince=-1;
    int defenseSeatLogNext=0; // D-470: INV-254 log limit
    void CheckSeatWait(CCircuitUnit* anchor,int frame);
    void CheckEnergyRelease(CCircuitUnit* unit,State& s,int frame); // D-472: INV-255
    float defenseReservedMetal=0,defenseReservedEnergy=0;
    std::string defenseReason="not_assessed";
    const DefenseFacts& DefenseFactsFor(CCircuitDef* def);
    void AssessGroupDefense(CCircuitUnit* anchor,int frame);
    void AssessDefenseCoverage(CCircuitUnit* anchor,int frame);
    std::array<float,defense::COUNT> DefenseCapacity(CCircuitDef* def,const defense::Rule& rule,const springai::AIFloat3* site=nullptr);
    struct DefenseBuilder { CCircuitDef* def=nullptr; float travel=0; };
    using DefenseBuilders=std::array<DefenseBuilder,6>;
    DefenseBuilders GatherDefenseBuilders(CCircuitUnit* anchor);
    defense::Project DefenseProject(CCircuitDef* def,const DefenseFacts& facts,const DefenseBuilders& builders);
    // allowSurplus false: a surplus pick is not offered (D-476: the group asks
    // for it only after mex upgrades and maintenance).
    IUnitTask* GroupPlannedDefense(CCircuitUnit* unit,CCircuitUnit* anchor,int frame,int minimumBand=0,bool allowSurplus=true);
    bool IsGroupStructure(int defId) const;
    bool GroupLaneWorkAllowed(CCircuitUnit* unit,CCircuitDef* def,const springai::AIFloat3& at) const;
    IUnitTask* GroupUpgradeMex(CCircuitUnit* unit,CCircuitUnit* anchor);
    bool GroupNearCombat(CCircuitUnit* anchor);
    IUnitTask* TrackGroupJob(IUnitTask* task,bool earnsNano=true);
    bool GroupProjectAllowed(CCircuitUnit* unit,IUnitTask* task) const;
    IUnitTask* GroupLocalMaintenance(CCircuitUnit* unit,CCircuitUnit* anchor);
    IUnitTask* GroupConstruction(CCircuitUnit* unit,CCircuitUnit* anchor,int frame);
    IUnitTask* GroupFollow(CCircuitUnit* unit,CCircuitUnit* anchor);

    bool groupArrived=false;
    CCircuitUnit* GroupCommander() const;
    bool GroupActive(CCircuitUnit* commander);
    IUnitTask* GroupWork(CCircuitUnit* unit);
    IUnitTask* GroupAssist(CCircuitUnit* commander);
    IUnitTask* StartedCommanderConstruction(CCircuitUnit* unit) const;
    bool GroupTaskFunded(IUnitTask* task) const;
    IUnitTask* GroupBuild(CCircuitUnit* unit, CCircuitDef* def, const springai::AIFloat3& site, bool nano=false, int defenseSlot=-1, bool surplus=false);
    void UpdateCommanderGroup();
    struct Threat {
        commander::Point pos,velocity;
        float range=0,damage=0,reload=1,delay=0,splash=0,speed=0,arc=-1,heightMod=0,height=0;
        bool projectile=false,guided=false,ballistic=false;
        float beamRange=0,beamMinIntensity=1,beamClearance=0;
    };
    struct Projectile { commander::Point pos,velocity; float radius=0; int frame=0; };
public:
    // D-294 per-T3 strategy. Negative fields resolve automatically from the
    // target's stats; JSON commander.combat.t3_profiles and the script option
    // "t3.<unit>.<field>" override them per unit definition.
    enum T3Approach { T3_AUTO=0,T3_HOLD=1,T3_FLANK=2,T3_HUNT=3,T3_REAR=4 };
    struct T3Profile { float approach=-1,commit=-1,juke=-1,standoff=-1,health=-1,advance=-1; };
private:
    std::map<std::string,T3Profile> t3Profiles;
    std::map<std::string,T3Profile> configuredT3Profiles;
    void ReadProfiles();
    bool SetProfileOption(const std::string& name,float value,bool reset=false);
    CCircuitAI* ai;
    // IsDecoy() is the legacy *impersonated-definition* hint. Cache the actual
    // UnitDef decoy relationship separately; definitions live for this AI/game.
    mutable std::map<int,bool> actualDecoys;
    bool ActualDecoy(CCircuitDef* definition) const;
    std::vector<commander::Contact> contacts;
    std::set<int> afusDefs; // script-selected immutable definition IDs, per AI
    int protectedAfus=-1; // fresh local observation, never retained across Tick
    std::vector<Threat> threats;
    std::vector<int> seeds;
    std::vector<Projectile> projectiles;
    // Enemies whose known weapons can hit this commander; rebuilt by Observe.
    std::vector<commander::Attacker> attackers;
    bool submergedContact=false; // D-294: a sonar-only contact under water within t3_distance
    struct PorcCandidate { springai::AIFloat3 pos; float edge=0,distance=0; int id=-1; };
    std::vector<PorcCandidate> porcs;
    struct Definition {
        float radar=0,jammer=0,seismic=0,decloak=0,blastRadius=0,blastEdge=0;
        bool t3=false,stealth=false;
        float tech=1; // BAR customparams.techlevel (1, 1.5, 2, 3); D-299 repair order
        std::vector<float> blastDamage; // immutable death-weapon data for mobile attackers
    };
    std::map<int,Definition> definitions;
    const Definition& DefinitionFor(CCircuitDef* def);
    float T3Leash(const State& s) const {
        return s.t3.artillery && cfg->t3.hunt<=0 ? cfg->t3.artilleryApproach
            : s.t3.approach==T3_HUNT ? cfg->t3.huntLeash : cfg->t3.leash;
    }
    struct Sensor { commander::Point pos; float radar=0,seismic=0; };
    std::vector<Sensor> sensors;
    int sensorFrame=-10000;
    int projectileFrame=-1,sequence=0,operation=0;
    float reserve=0;
    float maxJammerRadius=-1;
    std::vector<int> jammerIds;
    std::vector<float> jammerRadii;
    void InitJammerRadii();
    // Jammer leash cache, refreshed once a second per handled commander
    // (one bounded friendly query of jam_leash_search, jammer defs only kept).
    struct JamLeashDisc { commander::Point center; float allow=0; int id=-1; bool mobile=false; };
    struct JamLeashState {
        std::vector<JamLeashDisc> discs; int frame=-10000,logFrame=-10000; bool active=false;
        // Hold: latched when cover was active and every jammer vanished.
        bool hold=false; float holdProgress=-1; int holdPorc=-1;
    };
    std::map<int,JamLeashState> jamLeashCache;
    void RefreshJamLeash(CCircuitUnit* unit,int frame);
    springai::AIFloat3 JamLeashGoal(CCircuitUnit* unit,const springai::AIFloat3& goal);
    commander::JammerDemandMemory jammerDemand;
    std::map<int,commander::JammerOutage> jammerOutages;
    bool HealthControl(CCircuitUnit* unit,State& s,int frame);
    // Owner 2026-11-01: the only work a low-health commander keeps is a D-gun on a
    // nearby T3 (an engaged T3 plan, or a T3 in D-gun reach with the D-gun ready).
    bool T3Exempt(CCircuitUnit* unit,const State& s,int frame) const;
    // ---- keep-out and shelling withdrawal (CommanderKeepOut.cpp) ----
    struct KeepOutZone { commander::Point center; float radius=0; int id=-1,until=-1; bool tower=false,porc=false,ghost=false,heavy=false; };
    std::vector<KeepOutZone> keepOut; // towers rebuilt once a second; shell zones until expiry
    // A keep-out disc on the site or the straight walk to it, ignoring discs the
    // commander already stands in (its withdrawal handles those). Adopted front work.
    const KeepOutZone* KeepOutOnWalk(CCircuitUnit* unit,const springai::AIFloat3& site) const;
    int keepOutFrame=-10000,nextDiveFrame=0;
    std::set<int> towerDefs; bool towerDefsResolved=false;
    std::map<int,float> porcTech; // static armed def id -> customparams techlevel (cache)
    struct HeavyCandidate { commander::Point pos; float cost=0,range=0; int id=-1; };
    std::vector<HeavyCandidate> heavyScratch; // RefreshKeepOut buffer, reused
    std::map<int,int> diveRolled; // tower id -> frame a new dive roll is allowed
    float nearestDot=-1; springai::AIFloat3 nearestDotPos; // radar-only contact, from Observe
    float visibleReachDps=0; // in-LOS weapons whose range reaches the commander, from Observe
    int dronesInReach=0; springai::AIFloat3 nearestDronePos{-1,0,-1}; // in-LOS enemy drones in weapon reach, from Observe
    void RefreshKeepOut(CCircuitUnit* unit,int frame);
    float PorcTech(CCircuitDef* def);
    const KeepOutZone* KeepOutAt(commander::Point p,float margin=0,bool heavy=true) const;
    // Owner 2026-11-04: an enemy T1/T2 combatant (no commander, no T3) ...
    static bool GroupMember(const commander::Contact& c) {
        return !c.friendly && !c.blocker && !c.t3 && c.combatTier>=1 && c.combatTier<=2;
    }
    // ...whose group (members within heavy_group_radius of it) is worth
    // heavy_metal or more: never walked toward beyond D-gun reach + heavy_leash.
    // Lazy per observation: O(E) per asked contact, at most once each.
    bool HeavyGroup(int index);
    bool HeavyChaseBlocked(int index,float distance,float reach) {
        return distance>reach+cfg->safety.heavyLeash && HeavyGroup(index);
    }
    std::vector<float> groupMetal; int observeSerial=0,groupMetalSerial=-1;
    springai::AIFloat3 KeepOutGoal(CCircuitUnit* unit,const springai::AIFloat3& goal) const;
    springai::AIFloat3 WithdrawGoal(CCircuitUnit* unit,State& s,const springai::AIFloat3& pos,bool shelled,int frame,bool droned=false);
    bool TowerDive(CCircuitUnit* unit,State& s,const KeepOutZone& zone,int frame);
    bool SafetyWithdraw(CCircuitUnit* unit,State& s,int frame);
    // ---- owner 2026-11-06 retreat doctrine (CommanderSafety.cpp) ----
    bool DoctrineOn(CCircuitUnit* unit) const;
    bool Doctrine(CCircuitUnit* unit,State& s,int frame);
    // Seconds the bank keeps a cloak (moving or still) running at present income.
    float CloakRunway(CCircuitUnit* unit,bool moving) const;
    // The doctrine cloak: on at cloak_runway seconds, kept down to cloak_keep.
    bool DoctrineCloak(CCircuitUnit* unit,State& s,bool moving);
    float LaserRange(CCircuitDef* def);
    std::map<int,float> laserRanges;
    std::set<int> spamDefs; bool spamResolved=false;
    bool IsSpam(CCircuitDef* def,const commander::Contact& c);
    bool DoctrineShot(CCircuitUnit* unit,State& s,int frame,bool t3Only,const springai::AIFloat3* after);
    springai::AIFloat3 DoctrineGoal(CCircuitUnit* unit,State& s,const springai::AIFloat3& pos,commander::Point threat,bool spam,int frame);
    // KI-756: the engine's cell coverage decides jamming; radius is the
    // nominal disc, only the outer bound of a firing-point search.
    struct JamZone { commander::Point center; float radius; commander::JamCell cell; int cells=0; bool mobile=false; };
    commander::JamCells jamCells;
    std::vector<JamZone> jamZones;
    bool JamControl(CCircuitUnit* unit,State& state,int frame);
    void Tick(CCircuitUnit* unit,State& state,int frame);
    void Observe(CCircuitUnit* unit,int frame);
    // moving: unguided ballistic shells mostly miss a moving commander (D-294).
    float Exposure(commander::Point from,commander::Point to,float seconds,float height,bool moving=false,float newVolleyRisk=1.f) const;
    bool Route(CCircuitUnit* unit,const springai::AIFloat3& from,const springai::AIFloat3& to) const;
    void Move(CCircuitUnit* unit,State& state,const springai::AIFloat3& goal,int frame,bool transit=false);
    void Conceal(CCircuitUnit* unit,State& state,bool value);
    void Transition(CCircuitUnit* unit,State& state,Mode mode,int frame);
    bool Deploy(CCircuitUnit* unit,State& state,int frame);
    springai::AIFloat3 FrontPosition(CCircuitUnit* unit,State& state,int frame);
    bool CloakSafe(CCircuitUnit* unit,commander::Point from,commander::Point to,float seconds);
    bool Intercept(CCircuitUnit* unit,State& state,int frame);
    void EndT3(CCircuitUnit* unit,State& state,int frame,const char* reason);
    void Decline(CCircuitUnit* unit,State& state,const commander::Contact& target,int frame,const char* reason);
    // forced (owner 2026-11-06 doctrine): skip the T3 survival veto, the shot is always taken.
    bool Fire(CCircuitUnit* unit,State& state,const commander::Line& line,int frame,bool acceptT3Risk=false,bool acceptJamRisk=false,bool forced=false);
    // Priority D-gun override (CommanderIntercept.cpp, owner 2026-10-20).
    std::set<int> priorityDefs; bool priorityResolved=false;
    bool PriorityDGun(CCircuitUnit* unit,State& state,int frame);
    bool PriorityApproach(CCircuitUnit* unit,State& state,const commander::Contact& target,float distance,int frame,bool shortLeash=false);
    bool FallbackActive(const State& state,int frame) const { return state.fallback.active && frame<state.fallback.until; }
    // Engine reachability indexes sectors by position without bounds checks
    // (KI register, GetClosestSector). Reject garbage/off-map points first.
    static bool OnMap(const springai::AIFloat3& p) {
        return std::isfinite(p.x) && std::isfinite(p.z) && p.x>=0 && p.z>=0
            && p.x<springai::AIFloat3::maxxpos && p.z<springai::AIFloat3::maxzpos;
    }
    void PlanFallback(CCircuitUnit* unit,State& state,int frame);
    bool Fallback(CCircuitUnit* unit,State& state,IUnitTask* current,int frame);
    void CheckPerimeter(CCircuitUnit* unit,const State& state,const springai::AIFloat3& goal,int frame,const char* source) const;
    // D-299 work ladder (CommanderWork.cpp). Kinds 5..16; see FrontWork. The
    // script names them in commander.json front_ladder (CommanderFront::Work).
    enum WorkKind { WORK_ASSIST=0,WORK_LINE=5,WORK_REPAIR_DEFENCE=6,WORK_REPAIR_UNITS=7,WORK_RECLAIM=8,
        WORK_TIMED=9,WORK_RADAR=10,WORK_FACTORY=11,WORK_BASE=12,WORK_MEX=13,WORK_ADVANCE=14,WORK_HOLD=15,
        WORK_MEX_LANE=16, WORK_TERRITORY_LINE=17, WORK_MEX_DEFENCE=18, WORK_GROUP_ASSIST=20, WORK_REPAIR_COMBAT=21, WORK_SOLAR=22,
        WORK_ADOPTED=23 }; // 23: pending-all AdoptFrontWork (ghost radar), never offered by the ladder
    // D-490 (CommanderAssist.cpp): own construction against assisting, and the low-energy break.
    bool IsOwnConstruction(CCircuitUnit* unit,IUnitTask* task) const;
    bool IsAssisting(CCircuitUnit* unit,IUnitTask* task) const;
    bool AssistEnergyLow() const;
    bool AssistClosed(CCircuitUnit* unit) const;
    bool AssistEnergyBreak(CCircuitUnit* unit,State& state,int frame);
    // D-493: records the origin of a task handed to a controlled commander.
    // Group tasks: own when nobody else works it, else an assist.
    IUnitTask* Handed(CCircuitUnit* unit,IUnitTask* task,commander::TaskOrigin origin);
    IUnitTask* HandedGroup(CCircuitUnit* unit,IUnitTask* task);
    IUnitTask* LadderWork(CCircuitUnit* unit,State& state,int kind,CCircuitDef* buildDef,float radius,int frame);
    // D-357: the corridor mex sweep (WORK_MEX_LANE) and its dry probe (INV-235).
    IUnitTask* LaneMexWork(CCircuitUnit* unit,State& state,CCircuitDef* turretDef,int frame);
    bool LaneMexAvailable(CCircuitUnit* unit,State& state,int frame);
    bool LaneMexSiteAllowed(CCircuitUnit* unit,const springai::AIFloat3& site) const;
    float LaneMexAheadLimit(CCircuitUnit* unit,State& state,int frame,float own);
    // D-356: the "then home" latch of the lane push.
    bool PushHome(CCircuitUnit* unit,State& state,int frame);
    IUnitTask* ExpansionMexWork(CCircuitUnit* unit,State& state,CCircuitDef* def,int frame);
    IUnitTask* MexDefenceWork(CCircuitUnit* unit,State& state,CCircuitDef* def,int frame);
    IUnitTask* TerritoryLineWork(CCircuitUnit* unit,State& state,CCircuitDef* def,int frame);
    IUnitTask* FortifySite(CCircuitUnit* unit,CCircuitDef* def,const springai::AIFloat3& site,int frame,
        const springai::AIFloat3* coveragePoint=nullptr);

    IUnitTask* RepairWork(CCircuitUnit* unit,const State& state,bool defence,float radius,int frame,bool stationary=false);
    void StationaryAssist(CCircuitUnit* unit,State& state,int frame);
    IUnitTask* ReclaimWork(CCircuitUnit* unit,State& state,float radius,int frame);
    IUnitTask* LineWork(CCircuitUnit* unit,State& state,CCircuitDef* buildDef,int frame);
    IUnitTask* RadarWork(CCircuitUnit* unit,State& state,CCircuitDef* buildDef,int frame);
    bool RadarCovered(CCircuitUnit* unit,State& state,int frame);
    IUnitTask* AssistWork(CCircuitUnit* unit,const State& state,const springai::AIFloat3& center,float radius,bool factories,int frame);
    float WorkRadius(CCircuitUnit* unit) const;
    // A ladder target is legal while a fallback holds only inside its perimeter.
    bool InsideLine(const State& state,const springai::AIFloat3& p,int frame,float slack) const {
        return !FallbackActive(state,frame) || state.fallback.boundary.Contains({p.x,p.z},slack);
    }
    bool LineWorking(CCircuitUnit* unit,const State& state,IUnitTask* current,int frame) const;
    // The hand-over exists only where the script ladder will offer work.
    bool LadderActive() const { return role.work && role.frontDuty && role.frontReady; }
    std::vector<int> workIds; // copy of a shared callback buffer; reused

    // ---- D-389 cloak posture (CommanderPosture.cpp) ----
    using Matchup = commander::posture::WeaponMatchup;
    // Own definition also determines category and collision radius, not just armour.
    std::map<std::pair<int,int>,Matchup> matchups; // (enemy type, own type), immutable weapon facts
    const Matchup& MatchupFor(CCircuitDef* enemy,CCircuitDef* self);
    std::vector<commander::posture::ThreatEntry> postureThreats; // reused buffer
    commander::posture::Concealment ConcealmentOf(CCircuitUnit* unit,const State& state);
    // Re-chooses the posture when due (or forced, after damage).
    void UpdatePosture(CCircuitUnit* unit,State& state,int frame,bool force);
    void AccountCloak(CCircuitUnit* unit,State& state,int frame);
    // The cloak this commander should hold when no engagement owns it.
    bool SupportCloak(CCircuitUnit* unit,const State& state) const;
    // verify: compare with BAR's request flag (once a second) and check INV-246.
    void SyncSupportCloak(CCircuitUnit* unit,State& state,int frame,bool verify);
    // A retreat's fire state and cloak: hidden only when it conceals from a threat.
    void RetreatConceal(CCircuitUnit* unit,State& state,int frame,bool threatened);
};
}
