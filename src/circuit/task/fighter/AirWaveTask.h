/*
 * AirWaveTask.h
 *
 * A script-planned bomber wave: the wave forms a line abreast at a stand-off
 * point, holds if told to, then attack-moves along parallel lanes through the
 * aim point (carpet) or dives on one chosen unit (strike). Script picks the
 * method and the numbers (AirWaves:: in manager/air_waves.as); this task owns
 * the geometry, the threat-sampled bearing, the formation check and the
 * orders. When the run is over the task aborts itself and the survivors fall
 * to the native CBombTask for the mop-up. See doc/air-wave-attacks.md.
 */
#ifndef SRC_CIRCUIT_TASK_FIGHTER_AIRWAVETASK_H_
#define SRC_CIRCUIT_TASK_FIGHTER_AIRWAVETASK_H_

#include "task/fighter/FighterTask.h"

#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <unordered_map>
#include <vector>

namespace circuit {
class CCircuitDef;

class CAirWaveTask final: public IFighterTask {
public:
	// Numbers are the script's contract (Task::WaveMode in task.as).
	enum class EMode: char {CARPET = 0, FLANK, PINCER, STRIKE, DEEP, FEINT};
	// PLANNED until SetPlan; DONE is terminal and the task aborts itself.
	enum class EState: char {PLANNED = 0, FORMING, HOLDING, ATTACKING, DONE, RETURNING};
	// bearingDeg value meaning "sample the threat map and take the quietest".
	static constexpr float SMART_BEARING = 999.f;

	CAirWaveTask(ITaskModule* mgr);
	virtual ~CAirWaveTask();

	virtual bool CanAssignTo(CCircuitUnit* unit) const override;
	virtual void AssignTo(CCircuitUnit* unit) override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;

	virtual void Start(CCircuitUnit* unit) override;
	virtual void Update() override;

	virtual void OnUnitIdle(CCircuitUnit* unit) override;
	virtual void OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker) override;
    void OnWeaponFired(CCircuitUnit* unit, int weaponDefId);
    void OnDamageDealt(CCircuitUnit* unit, int weaponDefId);

	// Script hooks
	/*
	 * mode          EMode
	 * aim           the point the lanes run through (STRIKE/DEEP: the target's position)
	 * formDistance  stand-off from the aim to the line, elmos
	 * spacing       between lanes, elmos
	 * overrun       how far past the aim the lanes run, elmos
	 * formTimeout   frames to wait for the line before going anyway
	 * holdFrames    frames to hold the formed line before attacking (FEINT)
	 * bearingDeg    approach bearing relative to base->aim; SMART_BEARING samples the threat map
	 * groups        1, or 2 for a pincer (bearings +/- bearingDeg)
	 */
	void SetPlan(int mode, const springai::AIFloat3& aim, float formDistance, float spacing, float overrun,
			int formTimeout, int holdFrames, float bearingDeg, int groups);
	/*
	 * Choose a strike target from the known hostiles and make it the aim.
	 * preference 0: highest value (cost) nearest the front; 1: deepest - the
	 * qualifying target farthest from our base. Qualifying: an immobile unit
	 * costing at least minStaticCost, or (includeHeavy) a mobile "heavy" (T3).
	 * False when nothing qualifies; the plan is untouched.
	 */
	bool PickStrikeTarget(const springai::AIFloat3& from, int preference, float minStaticCost, bool includeHeavy);
    void SetFlightPolicy(float width, float rankSpacing, float lossAbort, const springai::AIFloat3& home);
    void SetStrikePolicy(CCircuitDef* bomber, int count, float passFraction, float margin, float threatWeight, float maxThreat);
    void ConsiderStrikeAircraft(CCircuitDef* bomber);
    void SetAssemblyPolicy(float radius, float fraction, int joinFrames);
    // Owner 2026-11-12: phase-0 assembly gives up waiting for escorts after this (0 = never)
    void SetAssemblyTimeout(int seconds);
    void SetMissionPolicy(float padding, float inset, float unknown, float riskScale, float armyReserve, float localAAReserve, bool synchronize);
    void ExcludeStrikeRegion(const springai::AIFloat3& centre, float radius);
    void SetOperationPolicy(bool offensive, int preference, const springai::AIFloat3& assembly, float lead, float routeCeiling, float localRadius);
    void SetAttackHandoffPolicy(bool earlyApproach, float immediatePriority, float immediateRadius);
    // Owner 2026-11-24: an in-flight handoff only to a target the living bombers
    // can kill in one pass (health * margin <= bombers * pass damage).
    void SetImmediateKillGate(bool gate) { immediateKillPasses = gate ? 1.f : 0.f; }
    // Owner 2026-11-25: the same gate in passes (0 = off): a handoff target the pack kills within this many passes.
    void SetImmediateKillPasses(float passes);
    // Owner 2026-11-25 (fix D): a committed re-pick prefers what the surviving bombers kill. A target needing
    // up to maxPasses passes keeps its score divided by 1 + passPenalty * (passes - 1); one needing more is
    // multiplied by overScale. A preference, never a filter. maxPasses <= 0 turns it off.
    void SetRepickPolicy(float maxPasses, float passPenalty, float overScale);
    // Owner 2026-11-28 (All That Glitters: one run, then bombers flew straight at each new target):
    // a committed offensive wave regroups before it attacks again. After its target dies, and once
    // the pass is over when betweenPasses is set, the bombers gather at a rally standoff elmos from
    // the target towards home (or where they are, when already that far out), escorts screening
    // towards the target; the next attack or route starts from there once the assembly fraction of
    // bombers has arrived or timeoutSeconds pass. No in-flight handoff once a bomb has dropped until
    // the wave has regrouped. timeoutSeconds <= 0 turns it off (old behaviour).
    void SetRegroupPolicy(float standoff, int timeoutSeconds, bool betweenPasses);
    /*
     * Wind grids: minimum touching winds (0 disables), minimum depth in winds
     * both ways, link distance between neighbours, and the strike priority a
     * visible grid holds in flight (compared with AllowStrikeDef priorities).
     * A grid wind also outranks every non-grid target when a target is picked.
     */
    void SetWindGridPolicy(int minimum, int depth, float link, float priority);
    // Owner 2026-12-02: a grid also needs this many winds the long way (>= depth; 0 = depth),
    // and tidal generators (not IsWind) count as grid winds once listed here.
    void SetWindGridLength(int length);
    void AddWindGridDef(CCircuitDef* def);
    /*
     * Chained attacks (owner 2026-12-02). Once an offensive wave has made its first attack, each
     * time its target dies or a pass on it is over the wave attacks the best target within
     * radius elmos of the bombers (no minimum distance), one attack after another, and only falls
     * back to the regroup/route pattern when nothing in range qualifies. A target is passed over
     * after passLimit passes. Ranking: priority, then the current target, distance, id.
     *  - AddChainDef: a def's own priority and its cluster group (-1 none).
     *  - AddChainCluster: members of `group` linked within linkScale * footprint form a cluster;
     *    one with >= minCount members spanning >= minLong x minShort footprints (distinct
     *    columns/rows) holds `priority`, aimed at its member nearest the centroid.
     *  - SetChainDefaultStatic: priority of any other finished enemy structure (0 = none).
     *  - SetChainFromStrikeDefs: rank the AllowStrikeDef structures by weight * metal cost
     *    (the wave's ordinary strike ranking) instead of chain defs.
     * radius <= 0 turns it off.
     */
    void SetChainPolicy(float radius, int passLimit, float linkScale);
    void AddChainDef(CCircuitDef* def, float priority, int group);
    void AddChainCluster(int group, float priority, int minCount, int minLong, int minShort);
    void SetChainDefaultStatic(float priority) { chainDefaultStatic = std::isfinite(priority) ? std::max(0.f, priority) : 0.f; }
    void SetChainFromStrikeDefs(bool value) { chainFromStrikeDefs = value; }
    int GetChainStrikes() const { return chainStrikes; }
    void AddTargetFallback(int preference);
    bool PickOperationTarget(const springai::AIFloat3& from, float minStaticCost, bool includePrimary = true);
    void AllowStrikeDef(CCircuitDef* def, float priority);
    // Owner 2026-12-04: when any are given, the in-flight handoff (TryImmediateStrike) considers only
    // these defs, at these priorities, instead of the AllowStrikeDef weights; the wind block goes first.
    void AllowImmediateDef(CCircuitDef* def, float priority);
    // Owner 2026-12-16: a ghost (out of LOS) of one of these defs, last seen finished, within the radius of
    // the nearest bomber counts as in sight for the in-flight handoff; every other gate is unchanged. 0 = off.
    void SetGhostImmediateRadius(float radius);
    void AllowGhostImmediateDef(CCircuitDef* def);
    void AddSearchPoint(const springai::AIFloat3& point);
    int GetBomberCount() const;
    int GetTargetsDestroyed() const { return targetsDestroyed; }
    float GetDamageDealt() const { return operationDamage; }
    // Bomb releases by operation bombers over the task's life (one per bomber per target attack).
    int GetReleasedCount() const { return releasedTotal; }
    int GetRequiredBombers() const { return requiredBombers; }
	int GetState() const { return int(state_); }
	int GetMode() const { return int(mode); }
	const springai::AIFloat3& GetAim() const { return aim; }
	int GetStrikeTargetId() const { return strikeTargetId; }
	float GetBearingDeg() const { return usedBearingDeg; }
	int GetFormedCount() const { return formedCount; }

private:
    void UpdateOperation();
    void IssueOperationLeg();
    bool BeginOperationAttack(const char* reason);
    bool RegroupEnabled() const { return regroupTimeoutFrames > 0 && committed && offensive; }
    void BeginRegroup(const char* reason, bool repass);
    void FinishRegroup(int arrived, int total, bool timedOut);
    bool TryImmediateStrike();
    bool TryWindGridStrike(CEnemyInfo* current);
    bool ChainEnabled() const { return chainRadius > 0.f && operationPolicy && committed && offensive; }
    bool TryChainStrike(CEnemyInfo* current, const char* reason);
    float ChainPriority(const CCircuitDef* def, int& group) const;
    float ChainPitch(CCircuitDef* def);
    struct SWindGrid {
        int count = 0;
        int centreId = -1;               // the member nearest the centroid: the bombing aim
        springai::AIFloat3 centre;
        bool visible = false;            // any member in LOS now
    };
    void RefreshWindGrids();
    const SWindGrid* WindGridOf(int enemyId) const;
    bool NextOperationTarget();
    bool IsOperationBomber(CCircuitUnit* unit) const;
    springai::AIFloat3 OperationCentre() const;
	void EnterState(EState next);
	void ComputeLines();
	float PickSmartBearingDeg(const springai::AIFloat3& baseDir) const;
	int GroupOf(int slot) const { return (groups <= 1) ? 0 : (slot % 2); }
	int LaneOf(int slot) const;
	springai::AIFloat3 SlotPos(CCircuitUnit* unit) const;
	springai::AIFloat3 EndPos(CCircuitUnit* unit) const;
	void IssueForm(CCircuitUnit* unit);
	void IssueAttack(CCircuitUnit* unit);
	bool IsPastAim(CCircuitUnit* unit, int frame) const;
    float RouteExposure(const springai::AIFloat3& from, const springai::AIFloat3& to) const;
    void ReturnHome(const char* reason);
    bool AdvanceReturn(CCircuitUnit* unit, int frame, bool force = false);
    float StrikeAlpha(CCircuitDef* bomber);
    std::vector<springai::AIFloat3> PlanIngress(const springai::AIFloat3& from, const springai::AIFloat3& target, float& risk) const;
    float RouteLength(const springai::AIFloat3& from, const springai::AIFloat3& target) const;
	CEnemyInfo* GetStrikeTarget() const;

	EMode mode;
	EState state_;
	springai::AIFloat3 aim;
	float formDistance;
	float spacing;
	float overrun;
	int formTimeout;
	int holdFrames;
	float bearingDeg;
	float usedBearingDeg;
	int groups;
	std::vector<springai::AIFloat3> groupDir;     // direction of travel per group
	std::vector<springai::AIFloat3> groupCentre;  // middle of each group's line
	std::map<CCircuitUnit*, int> slots;           // unit -> slot index
	int dealt;
	int stateFrame;
	int strikeTargetId;
	int formedCount;
	bool linesReady;
    bool safeFlight = false;
    float maxWidth = 1320.f;
    float rankSpacing = 240.f;
    float abortFraction = .35f;
    float damageBudget = 0.f;
    float passDamage = 0.f;
    int requiredBombers = 0;
    float damageMargin = 1.f;
    float threatWeight = 0.f;
    float maxThreat = 0.f;
    int launchCount = 0;
    int expectedCount = 0;
    int joinFrames = 0;
    int assemblyTravelFrames = 0;
    float assemblyRadius = WAVE_DEFAULT_ASSEMBLY_RADIUS;
    float assemblyFraction = .8f;
    float passFraction = 0.f;
    static constexpr float WAVE_DEFAULT_ASSEMBLY_RADIUS = 400.f;
    springai::AIFloat3 returnPos;
    std::map<CCircuitUnit*, int> releasedAt;
    std::set<CCircuitUnit*> outbound;
    std::set<CCircuitUnit*> assembled;
    std::map<int, float> strikeAlpha;
    bool missionPolicy = false;
    bool synchronize = false;
    bool staticAssault = false;
    float corridorPadding = 0.f;
    float edgeInset = 480.f;
    float unknownReserve = 0.f;
    float riskScale = 0.f;
    float armyReserve = 0.f;
    float localAAReserve = 0.f;
    float bomberMetal = 1.f;
    std::vector<std::pair<springai::AIFloat3, float>> excludedStrikeRegions;
    std::vector<springai::AIFloat3> ingress;
    std::set<CCircuitUnit*> routed;
    std::map<CCircuitUnit*, int> attackAt;
    std::set<CCircuitUnit*> attackIssued;
    std::map<CCircuitUnit*, std::vector<springai::AIFloat3>> returnRoutes;
    std::map<CCircuitUnit*, size_t> returnSteps;
    int returnFrames = 0;
    bool operationPolicy = false;
    bool offensive = false;
    bool committed = false;
    int operationPreference = 5;
    std::vector<int> targetFallbacks;
    int operationPhase = 0;
    int operationLeg = 0;
    int operationIssuedFrame = -1;
    int operationScanFrame = -100000;
    int targetsDestroyed = 0;
    float operationDamage = 0.f;
    float operationTargetHealth = 0.f;
    float escortLead = 480.f;
    float routeCeiling = 500.f;
    float localRadius = 1600.f;
    bool earlyAttackApproach = false;
    float immediateStrikePriority = 0.f;
    float immediateStrikeRadius = 0.f;
    float immediateKillPasses = 0.f;
    float ghostImmediateRadius = 0.f;
    float repickMaxPasses = 0.f;
    float repickPassPenalty = 0.f;
    float repickOverScale = 1.f;
    int releasedTotal = 0;
    // Regroup (owner 2026-11-28). Bomber releases since the current attack began, for the pass check.
    float regroupStandoff = 0.f;
    int regroupTimeoutFrames = 0;
    bool regroupBetweenPasses = false;
    bool regroupRepass = false;        // the regroup follows a pass on a live target: attack it again
    bool regroupedPick = false;        // FinishRegroup's own handoff scan, allowed through the regroup guard
    int regroupStartFrame = -1;
    int regroupCount = 0;
    int attackBomberReleases = 0;
    int attackFirstRelease = -1;
    int attackLastRelease = -1;
    int windGridMinimum = 0;
    int windGridDepth = 3;
    float windGridLink = 72.f;
    float windGridPriority = 0.f;
    int windGridLength = 0;
    std::set<int> windGridDefs;                // extra grid members (tidal generators)
    int windGridFrame = -100000;
    // Chained attacks (owner 2026-12-02); see SetChainPolicy.
    struct SChainDef { float priority = 0.f; int group = -1; };
    struct SChainCluster { int group = 0; float priority = 0.f; int minCount = 2; int minLong = 1; int minShort = 1; };
    float chainRadius = 0.f;
    int chainPassLimit = 2;
    float chainLinkScale = 1.5f;
    float chainDefaultStatic = 0.f;
    bool chainFromStrikeDefs = false;
    std::unordered_map<int, SChainDef> chainDefs;        // def id
    std::vector<SChainCluster> chainClusters;
    std::unordered_map<int, int> chainPasses;            // enemy id -> passes flown at it
    std::unordered_map<int, float> chainPitch;           // def id -> footprint elmos (cached engine read)
    int chainStrikes = 0;
    bool chainStarted = false;     // a chain pick has been made: T1 handoffs give way to the list
    int chainFrame = -1;
    int chainCountedRelease = -2;  // attackFirstRelease of the pass already counted
    std::vector<SWindGrid> windGrids;          // rebuilt at most twice a second
    std::unordered_map<int, int> windGridIndex; // enemy id -> windGrids index
    springai::AIFloat3 assemblyPos;
    std::map<int, float> allowedStrikeDefs;
    std::map<int, float> immediateDefs;
    std::set<int> ghostImmediateDefs;
    std::set<int> ghostHandedOff;  // ghosts the handoff took once; never again this wave
    int ghostTargetId = -1;        // the ghost handoff victim, while it stays unseen
    int ghostHandoffFrame = -1;
    std::set<int> operationBomberDefs;
    std::vector<springai::AIFloat3> operationRoute;
    std::set<int> completedTargets;
    std::set<CCircuitUnit*> operationIdle;
    std::map<CCircuitUnit*, springai::AIFloat3> operationDestinations;
    std::set<CCircuitUnit*> operationArrived;
    // 2026-11-12 (ATG 11-11): next frame an un-arrived member may be re-asked its leg MOVE.
    // Another owner can replace a cohort MOVE moments after it was sent; the idle-only
    // re-ask never saw a patrolling fighter again.
    std::map<CCircuitUnit*, int> operationReask;
    int assemblyTimeoutFrames = 0;
    int operationReasks = 0;  // non-idle re-asks this leg (logged at assembly end)
    static constexpr int OPERATION_REASK_FRAMES = 3 * 30;  // FRAMES_PER_SEC
    std::vector<springai::AIFloat3> searchPoints;
    unsigned int searchIndex = 0;
    void PrepareOperationRoute();
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_FIGHTER_AIRWAVETASK_H_
