/*
 * BuilderManager.h
 *
 *  Created on: Dec 1, 2014
 *      Author: rlcevg
 */
#ifndef SRC_CIRCUIT_MODULE_BUILDERMANAGER_H_
#define SRC_CIRCUIT_MODULE_BUILDERMANAGER_H_

#include "module/TaskModule.h"
#include "task/builder/BuilderTask.h"
#include "terrain/TerrainData.h"
#include "unit/CircuitUnit.h"
#include "util/DefinitionCounts.h"
#include "spring/ResurrectionClaim.h"

#include <algorithm>
#include <map>
#include <set>
#include <deque>
#include <unordered_map>
#include <memory>
#include <string>
#include <vector>
#include <unordered_set>

namespace springai {
	class AIFloat3;
}
namespace Json {
	class Value;
}

namespace circuit {

class IGridLink;
class CQueryCostMap;
class CBRepairTask;
class CBReclaimTask;
class CCombatTask;
class CLeaseTask;
class IUnitController;
class CBRestoreTask;
class CRestoreControl;

struct SBuildChain;

namespace TaskB {
	struct SBuildTask {
		IBuilderTask::BuildType type;
		IBuilderTask::Priority priority;
		CCircuitDef* buildDef;
		springai::AIFloat3 position;
		SResource cost;
		union {
			CCircuitDef* reprDef;
			CCircuitUnit* target;
			IGridLink* link;
		} ref;
		union {
			int pointId;
			int spotId;
		} i;
		union {
			float shake;
			float radius;
		} f;
		union {
			bool isPlop;
			bool isMetal;
		} b;
		bool isActive;
		int timeout;
	};

	struct SServBTask {
		IBuilderTask::BuildType type;
		IBuilderTask::Priority priority;
		springai::AIFloat3 position;
		CCircuitUnit* target;
		float powerMod;
		bool isInterrupt;
		int timeout;
	};

	static inline SBuildTask Common(IBuilderTask::BuildType type, IBuilderTask::Priority priority,
			CCircuitDef* buildDef, const springai::AIFloat3& position,
			float shake = SQUARE_SIZE * 32,  // Alter/randomize position by offset
			bool isActive = true,  // Should task go to general queue or remain detached?
			int timeout = ASSIGN_TIMEOUT)
	{
		SBuildTask ti;
		ti.type = type;
		ti.priority = priority;
		ti.buildDef = buildDef;
		ti.position = position;
		ti.f.shake = shake;
		ti.isActive = isActive;
		ti.timeout = timeout;

		ti.cost = {0.f, 0.f};
		ti.ref.reprDef = nullptr;
		ti.i.pointId = -1;
		ti.b.isPlop = false;
		return ti;
	}
	static inline SBuildTask Spot(IBuilderTask::BuildType type, IBuilderTask::Priority priority,
			CCircuitDef* buildDef, const springai::AIFloat3& position, int spotId,
			bool isActive = true, int timeout = ASSIGN_TIMEOUT)
	{
		SBuildTask ti;
		ti.type = type;
		ti.priority = priority;
		ti.buildDef = buildDef;
		ti.position = position;
		ti.i.spotId = spotId;
		ti.isActive = isActive;
		ti.timeout = timeout;
		return ti;
	}
	static inline SBuildTask Factory(IBuilderTask::Priority priority, CCircuitDef* buildDef,
			const springai::AIFloat3& position, CCircuitDef* reprDef,
			float shake = SQUARE_SIZE * 32, bool isPlop = false,
			bool isActive = true, int timeout = ASSIGN_TIMEOUT)
	{
		SBuildTask ti;
		ti.type = IBuilderTask::BuildType::FACTORY;
		ti.priority = priority;
		ti.buildDef = buildDef;
		ti.position = position;
		ti.ref.reprDef = reprDef;
		ti.f.shake = shake;
		ti.b.isPlop = isPlop;
		ti.isActive = isActive;
		ti.timeout = timeout;
		return ti;
	}
	static inline SBuildTask Pylon(IBuilderTask::Priority priority, CCircuitDef* buildDef,
			const springai::AIFloat3& position, IGridLink* link, float cost,
			bool isActive = true, int timeout = ASSIGN_TIMEOUT)
	{
		SBuildTask ti;
		ti.type = IBuilderTask::BuildType::PYLON;
		ti.priority = priority;
		ti.buildDef = buildDef;
		ti.position = position;
		ti.cost = {cost, 0.f};
		ti.ref.link = link;
		ti.isActive = isActive;
		ti.timeout = timeout;
		return ti;
	}
	static inline SBuildTask Repair(IBuilderTask::Priority priority,
			CCircuitUnit* target, int timeout = ASSIGN_TIMEOUT)
	{
		SBuildTask ti;
		ti.type = IBuilderTask::BuildType::REPAIR;
		ti.priority = priority;
		ti.ref.target = target;
		ti.isActive = true;
		ti.timeout = timeout;
		return ti;
	}
	static inline SBuildTask Reclaim(IBuilderTask::Priority priority,
			const springai::AIFloat3& position, float cost,
			int timeout, float radius = .0f, bool isMetal = true)
	{
		SBuildTask ti;
		ti.type = IBuilderTask::BuildType::RECLAIM;
		ti.priority = priority;
		ti.position = position;
		ti.cost = {cost, 0.f};
		ti.ref.target = nullptr;
		ti.f.radius = radius;
		ti.b.isMetal = isMetal;
		ti.isActive = true;
		ti.timeout = timeout;
		return ti;
	}
	static inline SBuildTask Reclaim(IBuilderTask::Priority priority,
			CCircuitUnit* target, int timeout = ASSIGN_TIMEOUT)
	{
		SBuildTask ti;
		ti.type = IBuilderTask::BuildType::RECLAIM;
		ti.priority = priority;
		ti.ref.target = target;
		ti.isActive = true;
		ti.timeout = timeout;
		return ti;
	}
	static inline SBuildTask Resurrect(IBuilderTask::Priority priority,
			const springai::AIFloat3& position, float cost,
			int timeout, float radius = .0f)
	{
		SBuildTask ti;
		ti.type = IBuilderTask::BuildType::RESURRECT;
		ti.priority = priority;
		ti.position = position;
		ti.cost = {cost, 0.f};
		ti.f.radius = radius;
		ti.isActive = true;
		ti.timeout = timeout;
		return ti;
	}
	static inline SBuildTask Terraform(IBuilderTask::Priority priority,
			CCircuitUnit* target, const springai::AIFloat3& position = -RgtVector,
			float cost = 1.0f, bool isActive = true, int timeout = ASSIGN_TIMEOUT)
	{
		SBuildTask ti;
		ti.type = IBuilderTask::BuildType::TERRAFORM;
		ti.priority = priority;
		ti.position = position;
		ti.cost = {cost, 0.f};
		ti.ref.target = target;
		ti.isActive = isActive;
		ti.timeout = timeout;
		return ti;
	}

	static inline SServBTask Patrol(IBuilderTask::Priority priority,
			const springai::AIFloat3& position, int timeout)
	{
		SServBTask ti{};
		ti.type = IBuilderTask::BuildType::PATROL;
		ti.priority = priority;
		ti.position = position;
		ti.timeout = timeout;
		return ti;
	}
	static inline SServBTask Guard(IBuilderTask::Priority priority,
			CCircuitUnit* target, bool isInterrupt, int timeout = ASSIGN_TIMEOUT)
	{
		SServBTask ti{};
		ti.type = IBuilderTask::BuildType::GUARD;
		ti.priority = priority;
		ti.target = target;
		ti.isInterrupt = isInterrupt;
		ti.timeout = timeout;
		return ti;
	}
	static inline SServBTask Combat(float powerMod)
	{
		SServBTask ti{};
		ti.type = IBuilderTask::BuildType::COMBAT;
		ti.powerMod = powerMod;
		return ti;
	}
	static inline SServBTask Wait(int timeout)
	{
		SServBTask ti{};
		ti.type = IBuilderTask::BuildType::WAIT;
		ti.timeout = timeout;
		return ti;
	}
} // namespace TaskB

class CBuilderManager final: public ITaskModule {
public:
    void ClearBuildRadii() { buildRadii.clear(); }
    // Optional script-owned placement limits, independent of role names.
    // Empty for legacy callers. Definition lookup is logarithmic in the small
    // configured set; final sites are checked as well as requested anchors.
    void SetBuildRadius(const CCircuitDef* definition, const springai::AIFloat3& center, float radius) {
        if (!definition) return;
        if (radius < 0.f) buildRadii.erase(definition->GetId());
        else buildRadii[definition->GetId()] = {center, radius * radius};
    }
    bool IsBuildPositionAllowed(const CCircuitDef* definition, const springai::AIFloat3& position) const {
        const auto found = buildRadii.find(definition->GetId());
        return found == buildRadii.end() || position.SqDistance2D(found->second.first) <= found->second.second;
    }
    // D-290: script-owned set of definitions our builders never reclaim (TECH:
    // energy storage). Mechanism only; empty unless a script fills it, so other
    // roles and the legacy profiles are unchanged. Indexed by definition id:
    // O(1) test per reclaim enqueue, one bit per definition. Not serialized:
    // the role's InitHandler rebuilds it after load; a role switch clears it.
    void SetReclaimProtected(const CCircuitDef* definition, bool isProtected) {
        if ((definition == nullptr) || (definition->GetId() < 0)) return;
        const auto index = static_cast<std::size_t>(definition->GetId());
        if (index >= reclaimProtected.size()) {
            if (!isProtected) return;
            reclaimProtected.resize(index + 1, false);
        }
        reclaimProtected[index] = isProtected;
    }
    bool IsReclaimProtected(const CCircuitDef* definition) const {
        if ((definition == nullptr) || (definition->GetId() < 0)) return false;
        const auto index = static_cast<std::size_t>(definition->GetId());
        return (index < reclaimProtected.size()) && reclaimProtected[index];
    }
    void ClearReclaimProtected() { reclaimProtected.clear(); }
private:
    std::map<int, std::pair<springai::AIFloat3, float>> buildRadii;
    std::vector<bool> reclaimProtected;  // D-290: by CCircuitDef::Id
public:
	friend class CBuilderScript;

	CBuilderManager(CCircuitAI* circuit);
	virtual ~CBuilderManager();

	void InitHandlers();
private:
	void ReadConfig();
	void InitBuilder();

public:
	virtual int UnitCreated(CCircuitUnit* unit, CCircuitUnit* builder) override;
	virtual int UnitFinished(CCircuitUnit* unit) override;
	virtual int UnitIdle(CCircuitUnit* unit) override;
	virtual int UnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker) override;
	virtual int UnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker) override;
	virtual int UnitCaptured(CCircuitUnit* unit, int oldTeamId, int newTeamId) override;  // D-108 crash

	CCircuitDef* GetTerraDef() const { return terraDef; }

	// D-474: the constructor brace (task/builder/BraceTask.h). A land
	// constructor that is damaged, or whose structure under construction is
	// destroyed, steps back from the threat and builds one defence toward it.
	// threat: the attacker's (or killer's) position, null when unknown. The
	// health retreat supersedes it. A commander that the commander controller
	// owns only records the trigger; the controller starts it with
	// TakeCommanderBrace once none of its own rules holds the commander.
	// Returns true when a brace with a defence started. allowDefence false: the
	// builder only steps back (another builder of the same lost frame builds it).
	bool BraceTrigger(CCircuitUnit* unit, const springai::AIFloat3* threat, const char* reason,
			bool allowDefence = true);
	bool TakeCommanderBrace(CCircuitUnit* unit);
	bool IsBraceEnabled() const { return brace.enabled; }

	float GetGoalExecTime() const { return goalExecTime; }
	unsigned int GetWorkerCount() const { return workers.size(); }
    IUnitTask* EnqueueCommanderGroupFollow(CCircuitUnit* leader,float radius);
    // D-388: the task a unit controller holds its unit with (formerly EnqueueCommander).
    CLeaseTask* EnqueueLease(IUnitController* controller,IUnitTask* previous);
	// Terrain restore (owner 2026-10-31): a detached task (not in buildTasks,
	// not saved) created and assigned by CRestoreControl only.
	CBRestoreTask* EnqueueRestore(const springai::AIFloat3& position, float radius, int reason, int maxFrames);
	CRestoreControl* GetRestoreControl() const { return restoreControl.get(); }
	bool RequestRestore(const springai::AIFloat3& position, float radius);  // script: restore this site if damaged
    bool SetCommanderCombatOption(const std::string& name,float value);
    bool SetDefenseRule(int slot,const std::string& key,float value);
    IUnitTask* SupportDefenseWork(CCircuitUnit* unit,int anchor,int first,int second,int third);
    IUnitTask* SupportConstruction(CCircuitUnit* unit);
    IUnitTask* SupportAssist(CCircuitUnit* unit,CCircuitUnit* worker,float radius);
    std::string DescribeDefense() const;
    bool PendingProtection(CCircuitDef* def,const springai::AIFloat3& at);
    float GetCommanderEnergyReserve() const;
    float GetCommanderEnergyDeficit() const;
    int GetCommanderOperation() const;
    std::string DescribeCommanderFront(int id) const;
    int FrontCommanderId() const;
    // Owner 2026-12-07: trapped commander airlift (script TrappedCommander)
    int CommanderMoveFailSeconds(int id) const;
    void CommanderLiftHold(int id, int frames);
    // Owner 2026-12-02: the commander group's air-only high-ground asks (CCommanderController::airAsksNew)
    int CommanderAirAskCount() const;
    int CommanderAirAskKey(int i) const;
    int CommanderAirAskTier(int i) const;
    springai::AIFloat3 CommanderAirAskSite(int i) const;
    void CommanderAirAsksClear();
    void CommanderAirResult(int key,bool built);
    IUnitTask* CommanderFrontWork(CCircuitUnit* unit,int kind,CCircuitDef* def,float radius);
    bool CommanderFrontAdopt(CCircuitUnit* unit,IUnitTask* task,float reach);
    bool CommanderKeepOutWalk(CCircuitUnit* unit,const springai::AIFloat3& site) const;
	void AddBuildPower(CCircuitUnit* unit);
	void DelBuildPower(CCircuitUnit* unit);
	float GetBuildPower() const { return buildPower; }
	float GetBuildPowerNear(const springai::AIFloat3& position, float radius) const;
	// Only the immobile assist power (construction turrets) within radius, in
	// workertime units: the planner's turret target ignores the commander and
	// constructors passing through (D-066 follow-up).
	float GetStaticBuildPowerNear(const springai::AIFloat3& position, float radius) const;
	// Experimental build mode (D-064, doc/experimental-build.md): a builder
	// stops at the engine's own build range (reach + buildee radius, x0.9),
	// gets one construction command with no command timeout, and inside
	// experimentalDirectRange the engine walks the last leg itself. Off by
	// default; a role's script turns it on for its own AI instance only.
	const std::set<CCircuitUnit*>& GetWorkers() const { return workers; }
	bool IsExperimentalBuild() const { return experimentalBuild; }
	bool IsConstructionRecoveryEnabled() const { return recoverConstruction; }
	static bool IsLayoutEconomy(IBuilderTask::BuildType type) {
		return type == IBuilderTask::BuildType::ENERGY || type == IBuilderTask::BuildType::CONVERT
			|| type == IBuilderTask::BuildType::STORE || type == IBuilderTask::BuildType::NANO;
	}
	bool SuppressEconomyChain(IBuilderTask::BuildType type) const {
		return recoverConstruction && experimentalBuild && IsLayoutEconomy(type);
	}
	// Owner 2026-11-30: a finished defence's build chain orders no nano turret while defenceChainNanoMax
	// of that nano def of ours (or queued) stand within defenceChainNanoRadius of it (0: no cap; script lever).
	void SetDefenceChainNanoCap(int max, float radius) { defenceChainNanoMax = std::max(0, max); defenceChainNanoRadius = std::max(0.f, radius); }
	int GetDefenceChainNanoMax() const { return defenceChainNanoMax; }
	float GetDefenceChainNanoRadius() const { return defenceChainNanoRadius; }
	// Owner 2026-12-19 (frame finish): a started frame is completed by default. While on, native
	// re-evaluation never hands a builder on an unfinished frame back to policy unless an enemy is
	// near (negative influence); the obstruct step-away spares a builder in reach of its frame.
	// Script lever (default on).
	void SetFrameKeep(bool value) { frameKeep = value; }
	bool IsFrameKeep() const { return frameKeep; }
	// A builder that left an unfinished frame for a pause (retreat, enemy near) returns to it:
	// RememberPausedFrame records it; TakePausedFrame returns the frame once it is safe and
	// unfinished (null otherwise; the record goes when the frame is finished, gone or 5 min old).
	void RememberPausedFrame(CCircuitUnit* builder, CCircuitUnit* frame);
	CCircuitUnit* TakePausedFrame(CCircuitUnit* builder);
	bool IsExperimentalAirDirect() const { return experimentalAirDirect; }
	float GetExperimentalDirectRange() const { return experimentalDirectRange; }
	float GetExperimentalSearchRadius() const { return experimentalSearchRadius; }
	// Approach MOVE throttle (owner 2026-10-21, SD-129 command flood): a builder
	// re-sent to about the same approach point within approachRepeatSeconds
	// keeps the walk it already has; at most approachBudgetPer10s approach
	// MOVEs per AI in any 10 s (over budget the build command goes straight
	// out and the engine walks into range itself). <= 0 disables either.
	bool TakeApproachMove(CCircuitUnit* unit, const springai::AIFloat3& point, bool& keepWalk);
	// D-066: the nearest live, untaken order of `type` in native's queue that
	// this builder may take (defence, sensors, the watchdog's repairs). The
	// script pulls them when its sequence says so; nothing else assigns them
	// in the experimental system.
	IUnitTask* FindQueuedTask(CCircuitUnit* builder, IBuilderTask::BuildType type);
	// mode 0: metal features, 1: completed naval repair (optional def filter),
	// 2: naval wreck resurrection. Script orders the independent queries.
	IBuilderTask* FindRecoveryTask(CCircuitUnit* unit, int mode, float radius, const CCircuitDef* preferred, int groupLimit = 1, bool highestValue = false, float combatClearance = 0.f);
	bool SetRepairArea(IUnitTask* task, const springai::AIFloat3& centre, float radius);
    float GetRecoveryMetal(CCircuitUnit* worker, float radius);
    bool ReceiveResurrectionClaim(const char* message);
    // Rez bots only reclaim (never resurrect) inside the weapon reach of
    // enemy short-ranged porc, seen or ghost (last-known). Porc = built,
    // armed static defence whose ground range is at most rezPorcRange.
    bool IsUnderEnemyShortPorc(const springai::AIFloat3& pos) const;
    // Rez bots reclaim enemy dragon's teeth / fortification walls within
    // rezWallRadius whose spot is safe on the threat map and reachable safely.
    IBuilderTask* FindEnemyWallReclaim(CCircuitUnit* unit);
    // Owner 2026-11-03: a capture-capable builder (the commander) reclaims an
    // enemy wall (rezWallDefs) instead of capturing it. JSON economy
    // commander_reclaim_walls (default true; false restores the capture).
    bool IsReclaimWallDef(const CCircuitDef* def) const {
        return commanderReclaimWalls && (def != nullptr) && (rezWallDefs.count(const_cast<CCircuitDef*>(def)) != 0);
    }
    // Owner 2026-11-20: rez bots also reclaim map metal (rocks, heaps: any
    // reclaimable metal feature that cannot be resurrected) on threat-free
    // ground, ranked like wrecks. JSON economy rez_map_metal (default true),
    // rez_map_metal_min (least metal per feature, default 1).
    bool IsRezMapMetal() const { return rezMapMetal; }
    float GetRezMapMetalMin() const { return rezMapMetalMin; }
    // Owner 2026-12-06: TECH rez bot sweep. The nearest safe map feature within
    // `radius` of `centre` for this rez bot: metal (rocks, heaps, wrecks) of at
    // least minMetal while metal has room; only when none is left, energy
    // (trees) of at least minEnergy while energy has room. Safe = threat-free
    // spot, outside the 90% keep-out of seen/ghost enemy porc and off its
    // straight leg, safely reachable. One area reclaim (CONTROL: the engine
    // takes metal first) of metalArea / energyArea round it, rez bots only;
    // other sweep circles are left to their bots. Sticky while the bot holds
    // its circle; a circle given up within a few seconds is skipped for 2 min.
    // Null: nothing to sweep (or the unit cannot reclaim).
    IBuilderTask* FindSweepTask(CCircuitUnit* unit, const springai::AIFloat3& centre, float radius,
                                float metalArea, float energyArea, float minMetal, float minEnergy);
    // Metal (energy = false) or energy left in reclaimable map features within
    // `radius` of `pos` on threat-free ground (no reach test): the factory gate.
    float GetSweepValue(const springai::AIFloat3& pos, float radius, bool energy);
    // 1 metal, 2 energy: the phase of the last task FindSweepTask returned.
    int GetSweepPhase() const { return sweepPhase; }
    // Owner 2026-12-16: the salvage crew that follows the defend battlegroups (Commander Intercept,
    // Brush Guard; script DefendSalvage). The best wreck within `radius` of `centre` (not of the bot)
    // for this rez bot: value / (distance from the bot + 300), value = the unit's metal cost for a
    // resurrection, else the metal left to reclaim. mode 0 reclaims only; 1 resurrects a wreck whose
    // unit costs at least rezMinMetal (else reclaims it); 2 resurrects only (such wrecks). Skipped: a
    // wreck an ally or another task of ours already works, one inside the rez keep-out
    // (IsPorcPickBlocked: porc, enemy sight discs, path) and one within reachMargin of the true
    // (height-aware) ground reach of any known armed enemy, unit or structure (SalvageClearance).
    // One recovery-controlled area task of 8 elmos round the wreck. Null: nothing to salvage.
    // Cost: O(F) over the 1 s feature snapshot + O(T) threats once, O(C x T') for the C wrecks in
    // the circle against the T' threats near it, a reach test for the best few.
    IBuilderTask* FindSalvageTask(CCircuitUnit* unit, const springai::AIFloat3& centre, float radius,
                                  float rezMinMetal, float reachMargin, int mode, int timeoutSeconds);
    // Distance from pos to the nearest enemy reach for this rez bot: the rez keep-out
    // (EnemyPorcClearance) and every known armed enemy's true ground reach + reachMargin.
    // Negative: inside. +inf: nothing known. O(T).
    float SalvageClearance(CCircuitUnit* unit, const springai::AIFloat3& pos, float reachMargin);
    // FindBulkRecoveryTask orders (keys for membership tests only): the pool and every bot given the order.
    // A bot that was given an order and is no longer on it (its part is done) is not sent back to it.
    struct SBulkOrder { int pool = 0; std::unordered_set<int> given; };
    std::unordered_map<IBuilderTask*, SBulkOrder> bulkTasks;
    // Owner 2026-12-17: bulk rez bot orders (script systems/construction/rez_bulk.as). One area order
    // (resurrect or reclaim, radius area) on the richest safe wreck cluster within searchRadius of the
    // bot, which 3-10 bots share. A bulk task near the bot with room (assignees < groupLimit) is joined
    // first. Same safety as FindSalvageTask. O(F + P log P + 32 x P) for F wrecks, P picks (<= 256).
    // pool 0: the general bulk orders (search and join round the bot, join within 4 x area); a crew
    // passes its own pool and centre (owner 2026-12-17: "respect the special rezbots ... They should get
    // their own special bulk orders"), so a crew only joins its own orders and nobody joins a crew's.
    IBuilderTask* FindBulkRecoveryTask(CCircuitUnit* unit, const springai::AIFloat3& centre, float searchRadius,
                                       float area, float rezMinMetal, float reachMargin, int mode, int timeoutSeconds,
                                       int groupLimit, int pool);
private:
    // Armed enemies for the salvage crew: structures seen or ghost, mobile units in LOS or radar
    // (type known), no aircraft, ground range <= 1800. Rebuilt at most once a second.
    struct SSalvageThreat { springai::AIFloat3 pos; CCircuitDef* def; float range; };
    std::vector<SSalvageThreat> salvageThreats;
    int salvageThreatFrame = -100000;
    void RefreshSalvageThreats();
    // The true ground reach of `threat` at `to` + margin, or -1 when unarmed for ground.
    float SalvageReach(const SSalvageThreat& threat, const springai::AIFloat3& to) const;
    // Wrecks other friendly resurrection workers (allies, other binaries) hold now.
    void CollectAlliedResurrections(CCircuitUnit* unit, std::unordered_set<int>& features,
                                    std::vector<ResurrectionClaim>& areas);
    struct SSweepFeature { int id; springai::AIFloat3 pos; float metal; float energy; };
    struct SSweepDef { bool reclaimable; float metal; float energy; };
    struct SSweepSite { springai::AIFloat3 pos; float area; int frame; };
    struct SSweepBlock { springai::AIFloat3 pos; float area; int until; };
    std::vector<SSweepFeature> sweepFeatures;
    std::unordered_map<int, SSweepDef> sweepDefs;
    std::unordered_map<int, SSweepSite> sweepSites;  // rez bot id -> circle it was given
    std::vector<SSweepBlock> sweepBlocked;
    std::vector<int> sweepIds;
    int sweepFrame = -100000;
    int sweepPhase = 0;
    int sweepNoneLogAt = 0;
    void RefreshSweepFeatures();
    bool commanderReclaimWalls = true;
    bool rezMapMetal = true;
    bool rezFastRetask = true;  // owner 2026-12-12: a rez bot asks for its next job when one ends (economy.rez_fast_retask)
    int rezFastRetasks = 0;
    float rezMapMetalMin = 1.f;
    float rezPorcRange = 1000.f;
    float rezPorcMargin = 64.f;
    float rezWallRadius = 1500.f;
    std::set<CCircuitDef*> rezWallDefs;
    struct SRelayedResurrection { ResurrectionClaim claim; int team; int expires; };
    std::map<int, SRelayedResurrection> relayedResurrections;
    void RefreshRecoveryFeatures();
	struct SRecoveryFeature { int id; springai::AIFloat3 pos; float metal; bool resurrect; float vesselMetal; };
	std::vector<SRecoveryFeature> recoveryFeatures;
	int recoveryFrame = -100000;
public:
	// Turret assist (D-065): the own unit being reclaimed that this builder
	// can reach without moving (nearest), and the unfinished structure of
	// `def` it can reach (nearest); null when none.
	CCircuitUnit* FindReclaimTargetFor(CCircuitUnit* builder);
	CCircuitUnit* FindUnfinishedFor(CCircuitUnit* builder, const CCircuitDef* def);
	// Structures of `def` under construction (ours), and the nearest one to a
	// point within radius; for the planner's turret focus (D-063 follow-up 5).
	int GetUnfinishedCount(const CCircuitDef* def) const;
	CCircuitUnit* FindUnfinishedNear(const springai::AIFloat3& pos, float radius, const CCircuitDef* def);
	// D-119: a mobile unit of ours still being built near pos: what a factory there is producing
	CCircuitUnit* FindProducedNear(const springai::AIFloat3& pos, float radius);
	// D-098: structures of ours under construction within radius costing at least minCostM, `except` not counted
	int CountUnfinishedNear(const springai::AIFloat3& pos, float radius, float minCostM, const CCircuitDef* except);
	// D-105: the build power (workertime) within radius, the two defs and one unit not counted
	float GetBuildPowerNearExcept(const springai::AIFloat3& pos, float radius, const CCircuitDef* ex1, const CCircuitDef* ex2, const CCircuitUnit* exUnit) const;
	// D-077: the nearest finished unit of ours of def within radius of pos (null def: any).
	CCircuitUnit* FindOwnNear(const springai::AIFloat3& pos, float radius, const CCircuitDef* def);
	// D-078 (owner's rule): every construction turret within its build distance
	// (+ margin) of the unit targetId that is not already reclaiming it. With
	// apply, each is taken off its task and put on one shared reclaim of the
	// target now. Returns how many were off it (before applying); -1 if the
	// target is gone.
	int TurretsOnReclaim(int targetId, float margin, bool apply, bool preserveReclaimPriority = false);
	int GetQueuedBuildCount(IBuilderTask::BuildType type, const CCircuitDef* buildDef) const;
	bool CanEnqueueTask(const unsigned mod = 8) const { return buildTasksCount < workers.size() * mod; }
	const std::set<IBuilderTask*>& GetTasks(IBuilderTask::BuildType type) const;
	void ActivateTask(IBuilderTask* task);

	IBuilderTask* Enqueue(const TaskB::SBuildTask& ti);
    // Atomic ownership of a new positional reservation; rejection is call-local.
    IBuilderTask* EnqueueReserved(const TaskB::SBuildTask& ti, int facing, int& rejection);
	// D-495: Enqueue past the profile's construction veto. Only the FRONT
	// commander group's gated T1 artillery (CommanderArtilleryT1.cpp) calls it.
	IBuilderTask* EnqueueVetoed(const TaskB::SBuildTask& ti);
	IBuilderTask* EnqueueLayout(const TaskB::SBuildTask& ti, const std::string& groupName, CCircuitUnit* builder);
	IBuilderTask* EnqueueFactoryNano(const TaskB::SBuildTask& ti, CCircuitUnit* builder);
	IUnitTask* Enqueue(const TaskB::SServBTask& ti);
	IUnitTask* FindMatchingGuard(CCircuitUnit* unit, const TaskB::SServBTask& ti);
	virtual CRetreatTask* EnqueueRetreat() override;
	inline IBuilderTask* EnqueueB(const TaskB::SServBTask& ti) {
		assert((ti.type == IBuilderTask::BuildType::PATROL) || (ti.type == IBuilderTask::BuildType::GUARD));
		return static_cast<IBuilderTask*>(Enqueue(ti));
	}

	virtual void AssignTask(CCircuitUnit* unit, IUnitTask* task) override;
	virtual void AssignTask(CCircuitUnit* unit) override;
private:
	virtual void DequeueTask(IUnitTask* task, bool done = false) override;
    IBuilderTask* EnqueueBuild(const TaskB::SBuildTask& ti, int reservation);

public:
	virtual void FallbackTask(CCircuitUnit* unit) override;
	// Owner 2026-11-04: the unit alone leaves its task (others keep it) and
	// patrols where it stands; nothing when the unit is gone or has no task.
	void LeaveTask(CCircuitUnit* unit);

    void MarkUnfinishedUnit(CAllyUnit* target, IBuilderTask* task);
    // Called at unregister, before any later script can observe a dead unit.
    void ForgetUnfinishedCount(CAllyUnit* target) { unfinishedCounts.Erase(target); }
	void MarkRepairUnit(ICoreUnit::Id targetId, CBRepairTask* task) {
		repairUnits[targetId] = task;
	}
	// Reclaim bookkeeping is mirrored into CAllyTeam so every AI on the team
	// stops repairing the unit; see CAllyTeam::MarkReclaim.
	void MarkReclaimUnit(CAllyUnit* target, CBReclaimTask* task);

	bool IsBuilderInArea(CCircuitDef* buildDef, const springai::AIFloat3& position) const;  // Check if build-area has proper builder
	bool KeepsGeoBuilder(IBuilderTask* task) const;  // geo vent beside lava: an own builder fine-reaches it
	bool HasFreeAssists(CCircuitUnit* builder) const;
	SBuildChain* GetBuildChain(IBuilderTask::BuildType buildType, CCircuitDef* cdef) const;

	IBuilderTask* GetRepairTask(ICoreUnit::Id unitId) const;
	// D-299: the repair task for target (own or allied), reused if one exists.
	IBuilderTask* EnqueueRepairFor(CAllyUnit* target, int timeout, CCircuitUnit* commander = nullptr);
	IBuilderTask* GetReclaimFeatureTask(const springai::AIFloat3& pos, float radius) const;
	IBuilderTask* GetResurrectTask(const springai::AIFloat3& pos, float radius) const;
	void RegisterReclaim(CAllyUnit* unit);
	void UnregisterReclaim(CAllyUnit* unit);
	// True when this AI or ANY teammate is reclaiming the unit.
	bool IsReclaimUnit(CAllyUnit* unit) const;
	bool IsReclaimFeature(const springai::AIFloat3& pos, float radius) const {
		return GetReclaimFeatureTask(pos, radius) != nullptr;
	}
	bool IsResurrect(const springai::AIFloat3& pos, float radius) const {
		return GetResurrectTask(pos, radius) != nullptr;
	}

	void SetCanUpMex(CCircuitDef* cdef, bool value);
	bool CanUpMex(CCircuitDef* cdef) const;
	void SetCanUpGeo(CCircuitDef* cdef, bool value);
	bool CanUpGeo(CCircuitDef* cdef) const;

	void IncGuardCount() { ++guardCount; }
	void DecGuardCount() { --guardCount; }

	/*
	 * Unused default tasks. Every role's builder policy calls DefaultMakeTask
	 * before its own ladder so that a native mex/geo task can win, and then
	 * usually returns something else. DefaultMakeTask ENQUEUES what it
	 * returns - an energy structure, a nano, a Wait - so the abandoned task
	 * stayed in buildTasks for ASSIGN_TIMEOUT and the next idle builder took
	 * it: with three constructors that was a native solar, a script solar and
	 * a script advanced solar under construction at once. MakeTask now
	 * remembers the tasks DefaultMakeTask created for THIS call and aborts the
	 * ones the caller did not take. Tasks DefaultMakeTask merely found in the
	 * queue, and the mex tasks MakeEconomyTasks leaves for pickup on purpose,
	 * are untouched.
	 */
	virtual IUnitTask* MakeTask(CCircuitUnit* unit) override;
	virtual void DiscardUnusedTask(IUnitTask* task) override;
	void AbortLayoutTasks();

private:
	virtual IUnitTask* DefaultMakeTask(CCircuitUnit* unit) override;
	IUnitTask* DefaultMakeTaskImpl(CCircuitUnit* unit);
	IUnitTask* lastEnqueued = nullptr;        // most recent task any Enqueue created
	std::vector<IUnitTask*> freshDefaults;    // created by DefaultMakeTask during the current MakeTask
	IUnitTask* freshMade = nullptr;           // MakeTask's return value, if it was one of freshDefaults
	int discardCount = 0;
	int discardLogFrame = 0;
	IBuilderTask* MakeEnergizerTask(CCircuitUnit* unit, const CQueryCostMap* query);
	IBuilderTask* MakeCommTask(CCircuitUnit* unit, const CQueryCostMap* query, float sqMaxBaseRange);
	IBuilderTask* MakeBuilderTask(CCircuitUnit* unit, const CQueryCostMap* query);
	IBuilderTask* CreateBuilderTask(const springai::AIFloat3& position, CCircuitUnit* unit);

	void AddBuildList(CCircuitUnit* unit, int hiddenDefs);
	void RemoveBuildList(CCircuitUnit* unit, int hiddenDefs);

	void Watchdog();

	Handlers2 createdHandler;
	Handlers1 finishedHandler;
	Handlers1 idleHandler;
	EHandlers damagedHandler;
	EHandlers destroyedHandler;

	std::map<CAllyUnit*, IBuilderTask*> unfinishedUnits;
    DefinitionCounts<CAllyUnit*> unfinishedCounts;
    void EraseUnfinishedUnit(CAllyUnit* target);
	std::map<ICoreUnit::Id, CBRepairTask*> repairUnits;
	std::map<CAllyUnit*, CBReclaimTask*> reclaimUnits;
	std::map<CAllyUnit*, ICoreUnit::Id> reclaimIds;  // the id behind each key: UnregisterReclaim may get a freed pointer (CR-001)
	std::vector<std::set<IBuilderTask*>> buildTasks;  // UnitDef based tasks
	unsigned int assistCount;  // builders that can assist
	unsigned int guardCount;  // assist guards
	unsigned int buildTasksCount;
	float buildPower;

	float goalExecTime = 0.f;  // seconds
	std::set<CCircuitUnit*> workers;
	std::map<CCircuitUnit*, std::shared_ptr<IPathQuery>> costQueries;  // IPathQuery owner
	std::map<CCircuitUnit*, int> dangerTime;  // unit: frame
	int dangerHysteresis;  // frames

	// D-474: brace settings, from the profile's "brace" block (ReadConfig).
	// Off unless the profile enables it, so the legacy profiles are unchanged.
	struct SBraceConfig {
		bool enabled = false;
		float retreatDistance = 100.f;   // elmos stepped back from the threat
		float siteOffset = 80.f;         // elmos from the retreat point toward the threat
		int cooldown = 0;                // frames between two braces of one builder
		int timeout = 0;                 // frames; the task's whole lifetime
		int commanderWindow = 0;         // frames a commander's trigger waits for the controller
		float holdAbove = 0.f;           // brace threshold (fraction); 0: the unit's retreat fraction
		std::vector<CCircuitDef*> t2;    // first one the builder can build wins; T2 first
		std::vector<CCircuitDef*> t1;
		// Carrot 12-02 (AI 13, ~15 Beamers): no brace defence when this many of our
		// brace-list guns (built, under construction or just ordered by a brace)
		// stand within areaRadius of the site. 0: no cap.
		int areaCap = 0;
		float areaRadius = 700.f;
	} brace;
	// Sites of brace defences ordered recently (frame), counted by the area cap
	// until their frames exist. Pruned after BRACE_SITE_MEMORY.
	std::vector<std::pair<springai::AIFloat3, int>> braceSites;
	int CountBraceGuns(const springai::AIFloat3& site, int frame);
	// Per builder, by id (a stable key; erased when the builder dies or leaves).
	struct SBraceUnit {
		int lastStart = -1;
		int pendingFrame = -1;           // commander only: trigger not yet taken
		bool hasThreat = false;
		springai::AIFloat3 threat;
	};
	std::map<ICoreUnit::Id, SBraceUnit> braceUnits;
	void ReadBraceConfig(const Json::Value& root);
	IBuilderTask* StartBrace(CCircuitUnit* unit, bool hasThreat, const springai::AIFloat3& threat, const char* reason,
			bool allowDefence = true, bool* defended = nullptr);
	// The health fraction at or below which a brace gives way to the retreat:
	// brace.holdAbove when set (and lower than the unit's retreat), else the
	// unit's retreat fraction.
	float BraceHold(CCircuitDef* cdef) const;
	CCircuitDef* BraceDefence(CCircuitUnit* unit) const;
	static bool IsBraceBuilder(const CCircuitDef* cdef);
	bool experimentalBuild = false;          // script property (D-064, D-066: the whole experimental build system)
	bool recoverConstruction = false;        // opt-in TECH/SEA; independent of placement mode
	int constructionRetrySeconds = 10;
	int constructionReleaseSeconds = 30;
	int nextLegacyWatchdog = 0;
	bool experimentalAirDirect = false;     // opt-in: engine controls flying constructors' last approach
	float experimentalDirectRange = 1600.f;  // elmos
	float experimentalSearchRadius = 512.f;  // elmos: how far from the asked anchor a site may be packed (D-066)
public:
	int approachRepeatSeconds = 10;          // script property: same-point approach re-sends kept this long
	float approachRepeatRadius = 96.f;       // elmos: "about the same" approach point
	int approachBudgetPer10s = 20;           // script property: approach MOVEs per AI per 10 s
private:
	struct SApproachMemo { int frame; springai::AIFloat3 point; };
	std::unordered_map<int, SApproachMemo> approachMemo;  // unit id -> last approach MOVE
	std::deque<int> approachFrames;                        // frames of the approach MOVEs in the last 10 s
	int approachThrottleLogFrame = -100000;
	int approachKept = 0, approachOverBudget = 0;

	CCircuitDef* terraDef = nullptr;
	std::unique_ptr<CRestoreControl> restoreControl;
	std::unordered_map<IBuilderTask::BT, std::unordered_map<CCircuitDef*, SBuildChain*>> buildChains;
	int defenceChainNanoMax = 0;  // owner 2026-11-30, SetDefenceChainNanoCap
	float defenceChainNanoRadius = 500.f;  // owner
	bool frameKeep = true;  // owner 2026-12-19, SetFrameKeep
	struct SPausedFrame { int frameId; int since; };
	std::unordered_map<int, SPausedFrame> pausedFrames;  // builder unit id -> the frame it paused (bounded: 256)
	struct SSuper {
		float minIncome;  // metal per second
		float maxTime;  // seconds
	} super;

	struct SWorkExt {
		bool canUpMex : 1;
		bool canUpGeo : 1;
	};
	std::unordered_map<CCircuitDef*, SWorkExt> workerDefs;

public:
	void UpdateAreaUsers();
private:
	bool vetoOverride = false;  // D-495: true only inside EnqueueVetoed
	std::unordered_set<terrain::SMobileType::Id> workerMobileTypes;
	std::map<terrain::SArea*, std::map<CCircuitDef*, int>> buildAreas;  // area <=> worker types

	virtual void Load(std::istream& is) override;
	virtual void Save(std::ostream& os) const override;

#ifdef DEBUG_VIS
public:
	void Log();
#endif
};

} // namespace circuit

#endif // SRC_CIRCUIT_MODULE_BUILDERMANAGER_H_
