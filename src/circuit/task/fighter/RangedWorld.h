#ifndef CIRCUIT_RANGED_WORLD_H
#define CIRCUIT_RANGED_WORLD_H

#include "task/fighter/RangedObservation.h"
#include "terrain/RangedGeometry.h"
#include "terrain/GroundCohort.h"
#include "terrain/LocalRush.h"
#include "util/WeaponReach.h"
#include "AIFloat3.h"
#include <algorithm>
#include <map>
#include <string>
#include <deque>
#include <memory>
#include <unordered_map>
#include <vector>

namespace springai { class WeaponMount; }
namespace circuit {
struct RangedPolicy;
class CCircuitAI;
class CCircuitDef;
class CCircuitUnit;
class CWeaponDef;

// Per-AI callback-thread service. D-462: the observed contacts and friends are
// the ally team's shared CRangedObservation (identical data, order and ties,
// rebuilt per frame / enemy revision / authority epoch); this class keeps only
// what one AI is doing: formation slots, cohorts, reserved shots, the per-contact
// history (dense, expired on read) and escorts. Every read follows Refresh in
// the same AI turn (INV-247). No cross-frame observation cache.
class CRangedWorld {
public:
    struct Weapon {
        std::unique_ptr<springai::WeaponMount> mount;
        CWeaponDef* def = nullptr; // owned by CircuitAI
        std::vector<float> damage;
        int category = 0, index = 0;
        float range = 0.f, arc = -1.f, reload = 1.f, burst = 0.f;
        float heightMod = 1.f, cylinder = 0.f, speed = 0.f, gravity = 0.f;
        float heightBoost = -1.f;  // heightBoostFactor (cannon downhill reach; < 0 engine formula)
        float leadScale = 1.f, targetMoveError = 0.f; // immutable engine prediction bounds
        bool starburst = false;
        float splash = 0.f, alphaScale = 1.f;
        float beamMinIntensity = 1.f, beamTargetBorder = 0.f;
        bool ballistic = false, high = false, forward = false, fake = false, guided = false, instant = false, continuous = false;
        // Owner 2026-12-05: a trajectoryHeight missile (pursuit.height > 0) and a fixed high-arc
        // cannon (highFixed) are tested on their own arcs, not passed as "high, always clear".
        weapon_reach::Pursuit pursuit;
        bool highFixed = false;
        Weapon(); ~Weapon();
        Weapon(Weapon&&) noexcept; Weapon& operator=(Weapon&&) noexcept;
    };
    struct Capabilities {
        std::vector<Weapon> weapons;
        float turnRate = 1.f, acceleration = 0.f, speed = 0.f, blastRadius = 0.f;
        float radius = 16.f, cloakCost = 0.f, cloakMoving = 0.f;
        bool cloak = false;
        // Owner 2026-11-15: a BAR carrier weapon (customparams carried_unit, e.g. the
        // Myrmidon's drone_controller, damage 0) launches its drones on the unit's
        // weapon target; its range opens fire and picks drone-only targets.
        float droneRange = 0.f;
    };
    using Contact = CRangedObservation::Contact;
    using Friend = CRangedObservation::Friend;
    struct Slot { springai::AIFloat3 pos; float spacing, value; float radius=0.f; bool coordinated=false; };

    explicit CRangedWorld(CCircuitAI* circuit);
    ~CRangedWorld();
    const Capabilities& CapabilitiesFor(CCircuitDef* def);
    // Owner 2026-12-07 (Juggernaut/Titan): the weapon a hull with behaviour "engage_weapon" engages
    // with: its rank-th longest distinct range among ground-capable (landCategory), damaging, non-fake
    // weapons (rank 2 = the beam laser, not the rockets). nullptr when the def has no engage rank or
    // too few such weapons. O(W log W) once per def, then a cache lookup.
    const Weapon* EngageWeapon(CCircuitDef* def, int landCategory);
    void Refresh();
    void Join(CCircuitUnit* unit);
    void Leave(int id);
    void SetSlot(int id, const springai::AIFloat3& pos, float spacing, float value);
    bool FreeSlot(int id, const springai::AIFloat3& pos, float spacing) const;
    void Nearby(const springai::AIFloat3& pos, float radius, std::vector<int>& result) const;
    const std::vector<Contact>& Contacts() const { return contacts; }
    bool PeerSeesCommander(const Contact& contact,CCircuitDef* def,const springai::AIFloat3& shooter,float peerRadius) const;
    // Owner 2026-11-24 23:38Z: an Ambassador/Negotiator/Boreas of the ally team on a snipe
    // of this contact stands within call_radius of the shooter ("join me"). O(snipe registry).
    bool Called(int contact,const springai::AIFloat3& shooter) const;
    const std::vector<int>& Objectives() const { return objectives; }
    // press (owner 2026-10-19, RangedPolicy::pressStatic): armed static
    // contacts of that tech level or lower count only with their death blast.
    // ghostRange (owner 2026-11-02): >0 also counts ghost porc whose ground
    // range is at most ghostRange; 0 keeps the observed-only predicate.
    bool Safe(const springai::AIFloat3& from, const springai::AIFloat3& to, float margin, bool escaping=false, float press=0.f, float ghostRange=0.f) const;
    // staticMargin < 0: margin for every contact (unchanged). Otherwise static
    // contacts and ghosts use staticMargin, mobiles keep margin.
    float Danger(const springai::AIFloat3& pos, float margin, float press=0.f, float ghostRange=0.f, float staticMargin=-1.f) const;
    int DangerSign(const springai::AIFloat3& pos, float margin, float press=0.f, float ghostRange=0.f, float staticMargin=-1.f) const;
    // Trace only (CIRCUIT_RANGED_TRACE, 2026-11-21 Daedalus idle): which contacts make a march leg
    // unsafe. Linear scan; never called outside trace logging.
    std::string ExplainLeg(const springai::AIFloat3& from, const springai::AIFloat3& to, float margin, float press,
        float ghostRange, float staticMargin) const;
    const std::vector<Contact>& Ghosts() const { return ghosts; }
    // Ghost porc (indices into Ghosts()) whose hazard (+margin) reaches pos.
    void NearbyGhosts(const springai::AIFloat3& pos, float margin, float ghostRange, float press, std::vector<int>& result) const;
    static bool Pressed(const Contact& c, float press) {
        return press>0.f && c.def && c.armed && !c.mobile && c.tech<=press;
    }
    static float HazardFor(const Contact& c, float press) {
        return Pressed(c,press) ? c.explosionRadius : c.hazardRadius;
    }
    // Owner 2026-11-12 (Barrage vs Beamer/Twin Guard): static_exact_reach.
    // While set (by the engagement of a hull with that policy key), static
    // contacts and ghost porc count their bare weapon range: no structure
    // radius on top (hazardRadius is range + radius). Mobiles and blind hits
    // are unchanged. Bounds stay conservative (exact <= hazardRadius).
    void SetExactStatic(bool on) const { exactStatic=on; }
    bool ExactStatic() const { return exactStatic; }
    // Owner 2026-11-18 (Astraeus): kite_min_tech / kite_ignore_fast_dots, set
    // like exactStatic by the engagement of a hull with those policy keys.
    // Ignored contacts have no hazard (no kite, no blocked site or path).
    void SetKiteFilter(float minTech, float dotSpeed) const { kiteMinTech=minTech; kiteDotSpeed=dotSpeed; }
    float KiteMinTech() const { return kiteMinTech; }
    float KiteDotSpeed() const { return kiteDotSpeed; }
    // Owner 2026-11-23 ("Daedalus stay out of range of valuable targets"): spam_no_hazard. While set (by the
    // engagement of a hull with that key), a spam contact of that hull's roster has no hazard: no escape from
    // it, no blocked firing site, path or move. Spam stays excluded as a target by the controller.
    void SetSpamFilter(const RangedPolicy* p) const { spamFilter=p; }
    const RangedPolicy* SpamFilter() const { return spamFilter; }
    bool SpamHazardIgnored(const Contact& c) const;
    // Owner 2026-11-23: porc_hazards allowlist (see RangedPolicy::porcHazardDefs)
    void SetPorcFilter(const RangedPolicy* p) const { porcFilter=p; }
    const RangedPolicy* PorcFilter() const { return porcFilter; }
    bool PorcHazardIgnored(const Contact& c) const;
    // Owner 2026-11-23: the heavy porc this hull's group is assaulting is no hazard for it (set per decision).
    void SetPorcExempt(int id,const springai::AIFloat3& at=springai::AIFloat3(-1.f,0.f,-1.f)) const { porcExempt=id; porcExemptPos=at; }
    const springai::AIFloat3& PorcExemptPos() const { return porcExemptPos; }
    int PorcExempt() const { return porcExempt; }
    // Heavy porc assault registry: units waiting on a porc id; true once the group goes in (kept while any member calls).
    bool AssaultJoin(int porc,int unit,int frame,int minGroup,int maxWaitFrames,int& waiting);
    // Owner 2026-12-04: outrange assault. Enemy metal guarding a structure: armed ground contacts
    // (mobiles and other porc, live, health-scaled) and armed ghost porc within radius of it, the
    // structure itself excluded. O(contacts in radius + ghosts).
    float GuardMetal(int porc, const springai::AIFloat3& at, float radius) const;
    // Metal of this AI's ranged hulls with outrange_assault within radius of at (slots). O(slots).
    float AssaultMetal(const springai::AIFloat3& at, float radius) const;
    bool KiteIgnored(const Contact& c) const;
    // Owner 2026-11-23 (Centurion): commander_reach_margin, set like exactStatic by the engagement of a hull
    // with that key. An identified mobile enemy commander's Hz is its ground range + adjust (adjust = the
    // margin - safety_margin, since callers add safety_margin to mobiles), ignoring its death blast.
    void SetCommanderReach(bool on, float adjust) const { commanderReach=on; commanderAdjust=adjust; }
    bool CommanderReach() const { return commanderReach; }
    float CommanderAdjust() const { return commanderAdjust; }
    static bool CommanderContact(const Contact& c);
    float Hz(const Contact& c, float press) const {
        if((kiteMinTech>0.f || kiteDotSpeed>0.f) && KiteIgnored(c)) return 0.f;
        if(spamFilter!=nullptr && SpamHazardIgnored(c)) return 0.f;
        if(porcFilter!=nullptr && PorcHazardIgnored(c)) return 0.f;
        if(porcFilter==nullptr && porcExempt>=0 && c.id==porcExempt) return 0.f;   // owner 2026-12-04: outrange assault target
        if(commanderReach && CommanderContact(c)) return c.armed ? std::max(1.f,c.groundRange+commanderAdjust) : 0.f;
        const float h=HazardFor(c,press);
        if(!exactStatic || !c.def || (c.mobile && !c.ghost) || Pressed(c,press)) return h;
        return std::min(h,std::max(c.armed ? c.groundRange : 0.f,c.explosionRadius));
    }
    bool FriendlySplash(int id, const springai::AIFloat3& target, float radius) const;
    bool FriendlyLine(const Weapon& weapon, int id, const springai::AIFloat3& from, const springai::AIFloat3& target) const;
    bool HasScreen(int id, const springai::AIFloat3& from, const springai::AIFloat3& target) const;
    // D-295: is an allied screen (any team of our allyteam, from the friendly
    // snapshot) already within its ground range + margin of this LOS ground
    // contact? Memoised per contact per frame (and per margin); one local
    // allies.Any per first call. Ally receives the engaging friend's unit id.
    bool Engaged(int contact, float margin, int* ally=nullptr) const;
    float Range(const Weapon& weapon, const springai::AIFloat3& from, const springai::AIFloat3& to) const;
    // Owner 2026-11-15: the 2-D radius r from `to`, along the 2-D unit vector `dir`, at
    // which the stand point to+dir*r on the ground keeps r <= Range(point, to) * fraction:
    // a stand on lower ground is pulled in, one on a hilltop may stand further out.
    // At most 4 elevation lookups.
    float StandoffRange(const Weapon& w, const springai::AIFloat3& to, const springai::AIFloat3& dir, float fraction) const;
    bool Trajectory(const Weapon& weapon, const springai::AIFloat3& from, const springai::AIFloat3& to) const;
    void ReserveShot(int owner, int target, float damage, int until);
    float Reserved(int target, int owner) const;
    void ReleaseShot(int owner);
    float Progress(int target, float penalty) const;
    float ClusterValue(const springai::AIFloat3& target, float radius) const;
    bool Escort(CCircuitUnit* sensor, springai::AIFloat3& position);
    bool HasMembers() const { return !slots.empty(); }
    struct CohortPlan {
        int formationFrame=-1, formationPartner=-1;
        bool formationRear=false;
        float formationScreenOffset=0.f;
        int frame=-1, target=-1, regroupUntil=0, nextRegroup=0, nextMerge=0;
        springai::AIFloat3 center, back, focus;
        float radius=0.f;
        cohort::Mode mode=cohort::Mode::ADVANCE;
        std::vector<int> members;
        std::vector<int> candidates; // reused local enemy-query storage
        // Permissions live only for this observed plan. IDs, never contact
        // indices, survive a snapshot refresh. Every route revalidates them.
        std::vector<int> assault;
        cohort::Reason reason=cohort::Reason::TRAVEL;
        float loss=1.f, advantage=0.f;
        float ownValue=0.f, hostileValue=0.f; // local metal (cost x HP) from AssessCohort
        int assemblyTarget=-1, objectiveFrame=-1;
        int protectedTarget=-1; // last legally seen commander/reclaimer; losing LOS is not a kill
        springai::AIFloat3 strategic;
        bool committed=false, supporting=false;
        bool sustainedRush=false, rushFallback=false;
        int rushFrame=-1;
        float screenDepth=0.f;
    };
    const CohortPlan& PlanCohort(CCircuitUnit* unit);
    bool IsSustainedRush(int id) const { return rushes.Active(id); }
    // Owner 2026-11-07: blind hazards of this AI (RangedPolicy::blindHitSeconds).
    // A hit from an unseen shooter at the estimated origin, reach = that
    // weapon's range; no def (never a target), static, expires at `until`.
    void AddBlindHit(const springai::AIFloat3& origin, float reach, int until);
    // Deepest live blind hazard whose reach (+margin) covers pos, or null;
    // penetration receives reach+margin-distance for it.
    const Contact* BlindDanger(const springai::AIFloat3& pos, float margin, float& penetration);
    // True when a live blind hazard (+margin) blocks the segment from-to
    // (escaping: same SafeSegment rule as static coverage, so a way out passes).
    bool BlindCovers(const springai::AIFloat3& from, const springai::AIFloat3& to, float margin, bool escaping);
    bool CohortSafe(CCircuitUnit* unit,const springai::AIFloat3& from,
                    const springai::AIFloat3& to,float margin,bool escaping);
    void ReleaseEscort(int id) { escorts.erase(id); }

private:
    CCircuitAI* circuit;
    // D-462: shared per ally team; the references below bind to its
    // persistent containers, which are rebuilt in place, never replaced.
    std::shared_ptr<CRangedObservation> observation;
    const std::vector<Contact>& contacts;
    const std::vector<int>& objectives;
    const ranged::SpatialIndex& enemies;
    const ranged::SpatialIndex& staticHazards;
    const ranged::CellStore<float>& clusterValues;
    std::deque<Friend>& friends;
    const CRangedObservation::Allies& allies;
    int frame = -1;
    float largestRange = 0.f, largestStaticRange = 0.f, largestSpacing = 0.f;
    mutable bool exactStatic = false;
    mutable float kiteMinTech = 0.f, kiteDotSpeed = 0.f;
    mutable const RangedPolicy* spamFilter = nullptr;
    mutable const RangedPolicy* porcFilter = nullptr;
    mutable int porcExempt = -1;
    mutable springai::AIFloat3 porcExemptPos = springai::AIFloat3(-1.f,0.f,-1.f);
    mutable bool commanderReach = false;
    mutable float commanderAdjust = 0.f;
    // Largest slot radius since Refresh (FreeSlot also bounds by the
    // observation's friend radius); only widens exact broad phases.
    float largestFriendRadius = 0.f;
    // D-295 memo: -1 unknown, 0 not engaged, k>0 engaged by friends[k-1].
    // Owned by the callback thread; invalidated lazily when frame or margin
    // differs. Assign is O(E) at most once per frame, only if an assister asks.
    mutable std::vector<int> engagedMemo;
    mutable int engagedFrame = -1;
    mutable float engagedMargin = -1.f;
    mutable unsigned engagedGeneration = 0;
    float largestCohortHazard = 0.f;
    bool nonnegativeHazardCosts = true;
    bool finiteStaticHazards = true;
    const CRangedObservation::Metadata& MetadataFor(CCircuitDef* def) { return observation->MetadataFor(def); }
    std::unordered_map<int,Capabilities> capabilities;
    std::unordered_map<int, int> engageIndex;  // def id -> index into its Capabilities::weapons, -1 none
    ranged::SpatialIndex formations;
    // Owner 2026-11-02 ghost porc (hazard only), shared in the observation
    // since the D-462 merge: built once per side per contact rebuild.
    const std::vector<Contact>& ghosts;
    std::vector<Contact> blindHits; std::vector<int> blindUntil; // owner 2026-11-07
    const ranged::SpatialIndex& ghostHazards;
    float largestGhostHazard = 0.f;
    bool GhostBlocks(const springai::AIFloat3& from, const springai::AIFloat3& to, float margin, bool escaping, float press, float ghostRange) const;
    // Binds this AI as the reader of the shared friend cells for its turn.
    void EnsureAllies() const;
    std::map<int,Slot> slots;
    struct Shot { int target, until; float damage; };
    std::unordered_map<int,Shot> shots;
    std::unordered_map<int,float> reserved;
    // Per-contact repair/stall observation. D-462: an ExpiringTable keeps the
    // old erase-after-60-s semantics without a full scan per Refresh.
    struct History { float health=0.f; int stalled=0, frame=0, engaged=-1; };
    ranged::ExpiringTable<History> history;
    void ObserveHistory(int now);
    // INV-249 oracle (CIRCUIT_VERIFY_RANGED_SHARED): the pre-D-462 map.
    struct LegacyHistory { float health=0.f; int stalled=0, frame=0, seen=0, engaged=-1; };
    std::unordered_map<int,LegacyHistory> legacyHistory;
    struct EscortLease { int anchor=-1; bool jammer=false; };
    std::map<int,EscortLease> escorts;
    // Callback-thread IDs only. Rebuilt on task recreation, removed on Leave.
    // Formation buckets bound local recruitment; at most cohortSize members
    // are sampled per plan, once per decision frame, not once per shooter.
    std::map<int,CohortPlan> cohorts;
    std::unordered_map<int,int> membership;
    int nextCohort=0;
    rush::Registry rushes;
    std::vector<rush::Registry::Member> rushCandidates;
    void ApplyRush(CCircuitUnit* unit, CohortPlan& group);
    void JoinCohort(CCircuitUnit* unit);
    const CohortPlan& PlanIndependentCohort(CCircuitUnit* unit);
    void InvalidateCohortPlans(CohortPlan& group);
    float EffectiveDps(CCircuitDef* def,int armor,int category,
                       const springai::AIFloat3& from,const springai::AIFloat3& to,
                       float horizon,bool advancing);
    void AssessCohort(CCircuitUnit* unit,CohortPlan& group,const Contact& target,float range);
};
}
#endif
