#ifndef CIRCUIT_RANGED_ENGAGEMENT_H
#define CIRCUIT_RANGED_ENGAGEMENT_H
#include "task/fighter/RangedWorld.h"
#include "unit/RangedPolicy.h"
#include "task/fighter/ArtilleryTask.h"
#include <memory>

namespace springai { class Weapon; }
namespace circuit {
class IUnitTask;
class IPathQuery;
class CRangedEngagement {
public:
    CRangedEngagement(CCircuitAI* ai, IUnitTask* owner, CCircuitUnit* unit);
    ~CRangedEngagement();
    void Update(CCircuitUnit* unit);
    void Idle() { nextFrame=0; }
    void BlindHit(CCircuitUnit* unit); // owner 2026-11-07
    void MoveFailed() { query.reset(); moving=false; completedMove=false; orientUntil=0; nextFrame=0; ++failures; ++rejections; }
    void Release(CCircuitUnit* unit, bool commands=true);
    int Target() const { return target; }
    bool IsSustainedRush() const { return world.IsSustainedRush(id); }
    // Owner 2026-10-19/27, 2026-11-06: spam for this policy (roster, cost class,
    // and with spam_radar_dots an unidentified ground radar dot). Public so the
    // military manager's spam hold uses the same rule outside the controller.
    static bool Spam(const RangedPolicy& policy,const CRangedWorld::Contact& c);
    // D-432: read by the support controller to build its directive.
    CRangedWorld& World() { return world; }
    const CRangedWorld& World() const { return world; }  // D-513: the disengage rule reads the rush hold
    const CRangedWorld::Capabilities& Caps() const { return caps; }
    // D-433: the hazard the last cohort decision escaped from, for the
    // retreat rule's escape test (control/unit/DisengageRule.cpp).
    struct Danger { bool present=false, mobile=false; float speed=0.f, range=0.f; int frame=-1; };
    const Danger& LastDanger() const { return lastDanger; }
    float MaxRange() const;
private:
    void SelectTarget(CCircuitUnit* unit,int id,int weapon,float damage,float score=-1.f);
    // D-511: an identified structure out of sight and radar, and its last known position.
    bool RememberedStructure(int enemyId,springai::AIFloat3& pos) const;
    bool Move(CCircuitUnit* unit,const springai::AIFloat3& destination,bool escape,bool urgent=false);
    // Owner 2026-12-03: walk to the true, height-adjusted firing range of a ghost out of reach.
    bool GhostApproach(CCircuitUnit* unit,const springai::AIFloat3& pos,int frame,const SGhostApproach& ghost);
    void Hold(CCircuitUnit* unit,bool unsafe=false);
    void UpdateFireState(CCircuitUnit* unit,bool open);
    void Disperse(CCircuitUnit* unit);
    void UpdateCohort(CCircuitUnit* unit);
    bool LegalPath(CCircuitUnit* unit,const std::vector<springai::AIFloat3>& route,bool escape);
    bool SafeMove(CCircuitUnit* unit,const springai::AIFloat3& from,const springai::AIFloat3& to,float margin,bool escape);
    void UpdateAssault(CCircuitUnit* unit,const springai::AIFloat3& pos,int frame);
    bool GhostStructure(const springai::AIFloat3& pos,springai::AIFloat3& goal,const std::unordered_set<int>* topDefs=nullptr,bool onlyTop=false,const std::unordered_set<int>* alsoDefs=nullptr) const;
    bool UnknownStaticBlocks(CCircuitUnit* unit,const springai::AIFloat3& from,const springai::AIFloat3& to);
    // Owner 2026-11-24: march_heavy_army. True when a heavy army (or a live commander's reach) covers `at`.
    bool HeavyArmyAt(const springai::AIFloat3& at,const RangedPolicy& p,const char** why);
    std::vector<int> armyProbe;
    // Owner 2026-11-24 (Centurion D-gunned by a commander that cloaked): commander_reach_margin hulls
    // remember each commander they saw for LOST_COMMANDER_SECONDS (60 s) after it leaves radar and LOS. Its last
    // position stays danger (its range + margin, growing with the time it has been unseen): escape, and no
    // move or march into it. Never a target.
    struct LostCommander { int id; springai::AIFloat3 pos; float range; int seen; };
    std::vector<LostCommander> lostCommanders;
    CRangedWorld::Contact lostContact;   // the one escaped from this decision (closing points at it)
    void UpdateLostCommanders(CCircuitUnit* unit,const std::vector<int>& close,int frame);
    float LostCommanderReach(const LostCommander& l,int frame) const;
    bool LostCommanderBlocks(CCircuitUnit* unit,const springai::AIFloat3& from,const springai::AIFloat3& to,bool escape) const;
    // Owner 2026-11-16 (Catapults, Daedalus, Myrmidons idle at the gantry): with no
    // shot, no danger and no usable firing site, walk a threat-aware path towards
    // the objective (or the nearest known enemy) and stop where the walk would
    // enter live or ghost static coverage: the front. False when nothing to do.
    bool SiteDanger(const RangedPolicy& p,const springai::AIFloat3& at) const;   // owner 2026-12-19 (press_shot)
    bool March(CCircuitUnit* unit,const springai::AIFloat3& pos,const springai::AIFloat3* objective,float maxRange);
    // Owner 2026-12-06 ("97-100% weapon range calculations in all ranged and artillery units use the true range"):
    // the longest height-aware 2-D reach of our main weapons (range >= 0.9 x the longest) from `from` to the ground
    // under `to` (util/WeaponReach.h: shorter uphill, longer downhill); the flat longest range if none. O(W).
    float TrueReach(const springai::AIFloat3& from,const springai::AIFloat3& to) const;
    bool MarchGoal(const springai::AIFloat3& pos,springai::AIFloat3& goal);
    // Owner 2026-11-16: RANGEDTIME log lines, once per unit: born (first
    // assignment), front, engage (first shot or drone launch target).
    void TimingTick(CCircuitUnit* unit,const springai::AIFloat3& pos,float maxRange,bool drones);
    void TimingFront(CCircuitUnit* unit,const char* reason);
    CCircuitAI* ai;
    IUnitTask* owner;
    // Tasks may outlive the derived manager destructor during shutdown.
    std::shared_ptr<CRangedWorld> worldOwner;
    CRangedWorld& world;
    const CRangedWorld::Capabilities& caps;
    int id, target=-1, weaponIndex=-1, nextFrame=0, targetFrame=0;
    int lastReload=-1, burstUntil=0, withdrawalUntil=0, failures=0;
    int lastProgressFrame=0, lastMoveFrame=-10000;
    int lastShotFrame=0, orientUntil=0;
    SGhostFire ghostFire;
    std::unordered_map<int, bool> ghostSupport;
    int traceFrame=-150;
    int homeHoldLogFrame=-150;
    int blindLogFrame=-90;
    bool fireOpen=false; int fireStateFrame=-10000; // individual fire_at_will: last state sent
    size_t pathCursor=0;
    springai::AIFloat3 lastPos, destination;
    std::unique_ptr<springai::Weapon> liveWeapon;
    std::unique_ptr<springai::Weapon> pokeWeapon; // primary mount, owned for this engagement
    bool pressLoaded=true; // press_shot: gun loaded (or within press_lead s), so mobiles of our reach are pressed
    int pokeReload=-1,pokeShotFrame=-100000;
    std::shared_ptr<IPathQuery> query;
    // Callback cancellation must not depend on allocator reuse of this/owner.
    std::shared_ptr<int> lifetime=std::make_shared<int>(0);
    unsigned generation=0;
    bool urgentMove=false;
    bool completedMove=false;
    int moveObjective=-1, moveMode=-1;
    int pokePhase=-1; // owner 2026-10-17: -1 not poking, 1 stepping in, 0 stepping out
    int lineOrderFrame=-1; // D-430: the line order this hull last moved under
    bool tucking=false;    // D-432: moving to the support tuck point
    int siegeTower=-1;     // D-507: the tower this rear hull besieges (SafeMove), -1: none
    bool groundTarget=false; // D-511: `target` is held as a ground target at its last known position
    Danger lastDanger;     // D-433
    int noScreenOrderFrame=-1; // D-433: the fallback station this hull last moved under
    bool moving=false, issuing=false, released=false, cloakWanted=false, reorient=false;
    float reservedDamage=0.f;
    float heldScore=0.f; int heldScoreFrame=-1; // current target's score, the tick it last passed the candidate filters
    std::vector<int> nearby;
    // D-295 assist state: reused query buffer (capacity retained), the
    // current assisted contact id (log once per change), and the INV-206
    // one-decision follow-up of an accepted assist Move.
    std::vector<int> assistNearby;
    std::vector<int> ghostNearby; // owner 2026-11-02: ghost porc around this hull, reused storage
    std::vector<int> coverageProbe; // trace only: contacts near a rejected firing site
    int assistTarget=-1, assistCheckFrame=-1, assistIdleStreak=0;
    // Monotonic count of rejected worker paths and engine move failures;
    // unlike `failures` it is never reset by progress (INV-206 baseline).
    unsigned rejections=0, assistCheckRejections=0;
    bool assistInvariantLogged=false;
    std::vector<springai::AIFloat3> path;
    bool marching=false; int marchRetryFrame=0;
    int spamIdleSince=0; bool spamIdleLogged=false;   // owner 2026-11-21: spam_fire_idle_seconds
    int ghostShotFrame=0, ghostShotLog=-1;   // owner 2026-11-23: ghost structure fire
    int fullLogged=-1;   // owner 2026-11-24: last full-reach target logged
    int haltStreak=0; springai::AIFloat3 haltPos;   // owner 2026-11-23: no-freeze guard
    int assaultPorc=-1; bool assaultGo=false, assaultGhostTarget=false, assaultLogged=false; springai::AIFloat3 assaultPos;   // owner 2026-11-23: heavy porc assault
    int pokePorc=-1, pokeLogged=-1; springai::AIFloat3 pokePos; std::vector<int> pokeNearby;   // owner 2026-11-24: screen_poke
    int ExemptPorc() const { return assaultGo?assaultPorc:pokePorc; }
    const springai::AIFloat3& ExemptPos() const { return assaultGo?assaultPos:pokePos; }
    void UpdateScreenPoke(CCircuitUnit* unit,const springai::AIFloat3& pos,int frame);
    // Owner 2026-12-04: outrange_assault (see RangedPolicy). Sets assaultPorc/assaultGo like the heavy assault.
    void UpdateOutrangeAssault(CCircuitUnit* unit,const springai::AIFloat3& pos,int frame);
    bool outrangeAssault=false;   // the current assault is an outrange assault
    std::vector<springai::AIFloat3> unknownStill; int unknownStillFrame=-1;   // owner 2026-11-21: unknown_static_reach
    springai::AIFloat3 marchGoal;
    // Owner 2026-11-23 (Salt Reef): shun_seconds. Contacts left alone until a
    // frame: engine-refused shots and objectives with no firing site or path.
    std::vector<std::pair<int,int>> shunned;   // contact id, until frame
    int refusedTarget=-1, refusedCount=0;      // stalls on the current target
    // Owner 2026-12-05 (Darkside, Catapult): stalls on any target in one pocket (within
    // REFUSED_POCKET of the last refused one) from one stand count together; a shunned pocket
    // is skipped as a shot from that stand until pocketUntil (moving off it lifts it).
    springai::AIFloat3 refusedPos, refusedFrom, pocketPos, pocketFrom;
    int pocketUntil=0;
    int marchObjective=-1, marchObjectiveHalts=0;   // objective of the march, its no-progress halts
    bool Shunned(int contact) const;
    void SetMarchObjective(int contact) { if(contact!=marchObjective) { marchObjective=contact; marchObjectiveHalts=0; } }
    void Shun(int contact,const char* why);
    // Owner 2026-11-24 (Swirly Rock: Daedalus kept going for a cliff-top Persecutor): predictive
    // reachability before a contact becomes the objective or the assault target
    // (CBattleAnalysis::CanEverHit), unless the hull has a shot at it from where it stands.
    bool CannotEverHit(CCircuitUnit* unit,const springai::AIFloat3& pos,const CRangedWorld::Contact& c);
    std::vector<int> unhittableLogged;   // contacts already logged as unhittable for this hull
};
}
#endif
