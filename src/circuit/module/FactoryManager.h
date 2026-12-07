/*
 * FactoryManager.h
 *
 *  Created on: Dec 1, 2014
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_MODULE_FACTORYMANAGER_H_
#define SRC_CIRCUIT_MODULE_FACTORYMANAGER_H_

#include "module/TaskModule.h"
#include "task/static/RecruitTask.h"
#include "unit/CircuitUnit.h"
#include "util/DefinitionCounts.h"

#include <map>
#include <unordered_map>

namespace circuit {

class CEconomyManager;
class CFactoryData;
class CSRepairTask;

namespace TaskS {
	struct SRecruitTask {
		CRecruitTask::RecruitType type;
		CRecruitTask::Priority priority;
		CCircuitDef* buildDef;
		springai::AIFloat3 position;
		float radius;
		bool repeat = false;  // opt-in persistent factory recruitment, owned by script
	};

	struct SServSTask {
		IBuilderTask::BuildType type;
		IBuilderTask::Priority priority;
		springai::AIFloat3 position;
		CAllyUnit* target;
		float radius;
		bool stop;
		int timeout;
	};

	static inline SRecruitTask Recruit(CRecruitTask::RecruitType type,
			CRecruitTask::Priority priority, CCircuitDef* buildDef,
			const springai::AIFloat3& position, float radius)
	{
		SRecruitTask ti;
		ti.type = type;
		ti.priority = priority;
		ti.buildDef = buildDef;
		ti.position = position;
		ti.radius = radius;
		return ti;
	}

	static inline SServSTask Repair(IBuilderTask::Priority priority, CAllyUnit* target)
	{
		SServSTask ti{};
		ti.type = IBuilderTask::BuildType::REPAIR;
		ti.priority = priority;
		ti.target = target;
		return ti;
	}
	static inline SServSTask Reclaim(IBuilderTask::Priority priority,
			const springai::AIFloat3& position, float radius, int timeout = 0)
	{
		SServSTask ti{};
		ti.type = IBuilderTask::BuildType::RECLAIM;
		ti.priority = priority;
		ti.position = position;
		ti.radius = radius;
		ti.timeout = timeout;
		return ti;
	}
	static inline SServSTask Patrol(IBuilderTask::Priority priority,
			const springai::AIFloat3& position, int timeout)
	{
		SServSTask ti{};
		ti.type = IBuilderTask::BuildType::PATROL;
		ti.priority = priority;
		ti.position = position;
		ti.timeout = timeout;
		return ti;
	}
	static inline SServSTask Wait(bool stop, int timeout)
	{
		SServSTask ti{};
		ti.type = IBuilderTask::BuildType::WAIT;
		ti.stop = stop;
		ti.timeout = timeout;
		return ti;
	}
} // namespace TaskS

class CFactoryManager final: public ITaskModule {
public:
	friend class CFactoryScript;

	struct SSideInfo {
		CCircuitDef* assistDef;
	};
	struct SFactoryDef {
		using Tiers = std::map<unsigned, std::vector<float>>;  // tier: probs
		enum ESurfType {AIR = 0, LAND = 1, WATER = 2, _SIZE_};

		SFactoryDef()
			: startImp(0.f)
			, switchImp(0.f)
			, mapSpeedPerc(0.f)
			, isT1(false)
			, landDef(nullptr)
			, waterDef(nullptr)
			, isRequireEnergy(false)
			, nanoCount(0)
		{}

		// >>> FactoryData ---- BEGIN
		float startImp;  // importance[0]
		float switchImp;  // importance[1]
		float mapSpeedPerc;
		bool isT1;  // FIXME: DEBUG Silly t1 detection
		// <<< FactoryData ---- END

		std::vector<CCircuitDef*> buildDefs;
		Tiers airTiers;
		Tiers landTiers;
		Tiers waterTiers;
		CCircuitDef* landDef;
		CCircuitDef* waterDef;
		std::vector<float> incomes;
		bool isRequireEnergy;
		unsigned int nanoCount;
	};
	using FactoryDefs = std::unordered_map<CCircuitDef::Id, SFactoryDef>;

	CFactoryManager(CCircuitAI* circuit);
	virtual ~CFactoryManager();

	void InitHandlers();
	IUnitTask* ValidateTask(CCircuitUnit* unit, const char* event);
	void DispatchIdle(CCircuitUnit* unit);
	bool RegisterScriptFactory(CCircuitDef* def, const CCircuitDef* prototype);
private:
	void ReadConfig();
	void InitFactory();
	void RefillCompletedFactory(CCircuitUnit::Id id, unsigned long long ticket);
	std::unordered_map<CCircuitUnit::Id, unsigned long long> completionRefills;
	unsigned long long nextRefillTicket = 0;

public:
	virtual int UnitCreated(CCircuitUnit* unit, CCircuitUnit* builder) override;
	virtual int UnitFinished(CCircuitUnit* unit) override;
	virtual int UnitIdle(CCircuitUnit* unit) override;
	virtual int UnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker) override;

	CRecruitTask* Enqueue(const TaskS::SRecruitTask& ti);
	IUnitTask* Enqueue(const TaskS::SServSTask& ti);
private:
	virtual void DequeueTask(IUnitTask* task, bool done = false) override;

public:
	void MarkRepairUnit(ICoreUnit::Id targetId, CSRepairTask* task) {
		repairUnits[targetId] = task;
	}

	int GetFactoryCount() const { return factories.size(); }
	int GetNoT1FacCount() const { return noT1FacCount; }
	float GetMetalRequire() const { return metalRequire; }
	float GetEnergyRequire() const { return energyRequire; }
	float GetNewFacModM() const { return newFacModM; }
	float GetNewFacModE() const { return newFacModE; }
	float GetFacModM() const { return facModM; }
	float GetFacModE() const { return facModE; }
	// Owner (2026-10-25): spam and edge-lane labs hold one repeat recruit each; those
	// standing orders don't count against the 2-per-factory cap, so a gantry is not
	// held idle by them. O(1): the repeat count is kept at Enqueue/DequeueTask.
	// Owner (2026-11-02): the cap binds only T2 factories, as a group. A T1 lab or plant
	// and a T3 gantry always enqueue; the T2 group may hold 2 pending recruits per T2
	// factory, counting only recruits a standing T2 factory can build (a T1 bot wave
	// behind rez orders no longer idles the T2 lab). O(tasks x factories), both small,
	// on a factory's ask only; tech levels are cached per def (FactoryTechLevel).
	bool CanEnqueueTask(const CCircuitUnit* factory) const;
	float FactoryTechLevel(const CCircuitDef* cdef) const;  // BAR customparams.techlevel, 1 when absent
	bool IsGantry(const CCircuitDef* cdef) const { return FactoryTechLevel(cdef) >= 3.f; }
	const std::vector<CRecruitTask*>& GetTasks() const { return factoryTasks; }
    int GetPendingRecruitCount(const CCircuitDef* def) const;
    void RefreshPendingRecruit(CRecruitTask* task);
	// Owner, 2026-10-26: T3 gantry lag fallback. A lag-repeat factory with no
	// recruit task (its last task done, the AI's next order not yet in) keeps
	// building its last product on engine repeat; that unfinished unit is the
	// factory's "stray", which the next recruit of the same def adopts.
	CCircuitUnit* TakeLagStray(CCircuitUnit* factory);
	void AdoptUnfinished(CCircuitUnit* unit, CRecruitTask* task) { unfinishedUnits[unit] = task; }
	// D-477 (KI-762): drop unit's mapping only if it still names this task; a
	// recruit task retargeted to another frame must not leave the old one mapped.
	void ForgetUnfinished(CAllyUnit* unit, const IBuilderTask* task) {
		const auto it = unfinishedUnits.find(unit);
		if ((it != unfinishedUnits.end()) && (it->second == task)) unfinishedUnits.erase(it);
	}
	bool IsAssistRequired() const { return isAssistRequired; }
	void ApplySwitchFrame();
	bool IsSwitchTime();
	void RaiseSwitchTime() { isSwitchTime = true; }
	bool IsSwitchAllowed(CCircuitDef* facDef) const;
	CCircuitUnit* NeedUpgrade(unsigned int nanoQueued);
	CCircuitUnit* GetClosestFactory(const springai::AIFloat3& position);
//	CCircuitDef* GetClosestDef(springai::AIFloat3& position, CCircuitDef::RoleT role);

	springai::AIFloat3 GetClosestHaven(CCircuitUnit* unit) const;
	springai::AIFloat3 GetClosestHaven(const springai::AIFloat3& position) const;

	const SSideInfo& GetSideInfo() const;
	const std::vector<SSideInfo>& GetSideInfos() const { return sideInfos; }

	CRecruitTask* UpdateBuildPower(CCircuitUnit* builder, bool isActive);
	CRecruitTask* UpdateFirePower(CCircuitUnit* builder, bool isActive);
	bool IsHighPriority(CAllyUnit* unit) const;

	CCircuitDef* GetFactoryToBuild(springai::AIFloat3 position = -RgtVector,
								   bool isStart = false, bool isReset = false);
	void AddFactory(const CCircuitDef* cdef);
	void DelFactory(const CCircuitDef* cdef);
	bool IsT1Factory(const CCircuitDef* cdef);
	CCircuitDef* GetRoleDef(const CCircuitDef* facDef, CCircuitDef::RoleT role) const;
	CCircuitDef* GetLandDef(const CCircuitDef* facDef) const;
	CCircuitDef* GetWaterDef(const CCircuitDef* facDef) const;
	CCircuitDef* GetRepresenter(const CCircuitDef* facDef) const;
	CCircuitDef* GetLargestDef(const CCircuitDef* facDef) const;

	float GetAssistSpeed() const { return GetSideInfo().assistDef->GetBuildSpeed(); }
	float GetAssistRange() const { return GetSideInfo().assistDef->GetBuildDistance(); }

	const FactoryDefs& GetFactoryDefs() const { return factoryDefs; }
	unsigned int GetNoAirNum() const { return noAirNum; }
	float GetAirMapPerc() const { return airMapPerc; }
	float GetMinOffset() const { return minOffset; }
	float GetLenOffset() const { return lenOffset; }
	// Shared emergency policy, independent of role, economy and no_disrupt bindings.
	CEnemyInfo* GetReclaimEnemy(CCircuitUnit* turret, int enemyId) const;
	int GetEnemyReclaimMisses() const { return enemyReclaimMisses; }

	// Script-hooks
	const SFactoryDef* GetFactoryDef(CCircuitDef* facDef) const;
	const std::vector<float>* GetTierWeights(CCircuitDef* facDef, int surfType, int tier) const;

private:
	CCircuitDef* DefaultGetFactoryToBuild(const springai::AIFloat3& position, bool isStart, bool isReset);
	void EnableFactory(CCircuitUnit* unit);
	void DisableFactory(CCircuitUnit* unit);
	virtual IUnitTask* DefaultMakeTask(CCircuitUnit* unit) override;
	IUnitTask* MakeFactoryTask(CCircuitUnit* unit, bool keepActive, bool keepQueued = false);
    IUnitTask* GetPendingFactoryTask(CCircuitUnit* unit) const;
	IUnitTask* CreateFactoryTask(CCircuitUnit* unit, bool keepActive = false, bool keepQueued = false);
	IUnitTask* CreateAssistTask(CCircuitUnit* unit);

	void Watchdog();
	// D-472: zero-factory recovery (factory_recovery_seconds; INV-256).
	bool ReplaceLostFactory(const int frame);
	void RecoverFactory();
	float factoryRecoverySeconds = 0.f;
	bool factoryLost = false;
	int factoryRecoveryLogNext = 0;
	void UpdateEnemyReclaim();
	// Owner 2026-12-01: one of our ground units standing still on a finished
	// factory's yard (its footprint, or the lane in front of its door) blocks
	// that factory's next unit. Every yardClearSeconds each factory's yard is
	// checked; a unit seen there, not moving, for two periods (about 6 s, so a fresh unit gets its first order first) is walked
	// off to the side of the door. Log "YARD:". 0 disables
	// (economy.factory_yard_clear_seconds).
	void ClearYards();
	float yardClearSeconds = 3.f;
	struct SYardSeen {
		int factoryId;
		int frame;
		springai::AIFloat3 pos;
		int kickFrame;
		int kicks;
		bool noExitLogged = false;  // 12-02: "no exit spot" said once per unit
	};
	std::unordered_map<int, SYardSeen> yardSeen;  // unit id -> last sighting on a yard
	int yardKicks = 0;
	int yardLogFrame = 0;
	bool enemyReclaimEnabled = true;
	int enemyReclaimMisses = 0;
	std::vector<int> enemyReclaimUnits; // reused ID snapshot; callbacks may change assists

	Handlers2 createdHandler;
	Handlers1 finishedHandler;
	Handlers1 idleHandler;
	EHandlers destroyedHandler;

	std::map<CAllyUnit*, IBuilderTask*> unfinishedUnits;
	std::vector<CRecruitTask*> factoryTasks;  // order matters
	size_t repeatTaskCount = 0;  // repeat recruits in factoryTasks (spam labs)
	mutable std::unordered_map<CCircuitDef::Id, float> techLevels;  // factory def -> techlevel (CanEnqueueTask)
	std::unordered_map<CCircuitUnit::Id, CCircuitUnit::Id> lagStrays;  // factory -> its repeat-built unit
    DefinitionCounts<CRecruitTask*> pendingRecruits;
	float metalRequire;
	float energyRequire;
	float newFacModM = 0.f;
	float newFacModE = 0.f;
	float facModM = 0.f;
	float facModE = 0.f;

	std::vector<SSideInfo> sideInfos;

	struct SAssistToFactory {
		std::set<CCircuitUnit*> factories;
		float metalRequire = 0.f;
		float energyRequire = 0.f;
	};
	std::map<CCircuitUnit*, SAssistToFactory> assists;  // nano 1:n factory
	std::vector<springai::AIFloat3> havens;  // position behind factory
	std::map<ICoreUnit::Id, CSRepairTask*> repairUnits;
	// D-477 (KI-762): every unfinishedUnits/repairUnits entry naming task goes,
	// not only its current target's; logs INV-258 for each stale one found.
	void EraseTaskMappings(const IUnitTask* task);
	// D-477: a mapping that names a task already dequeued (dead, not yet freed)
	// is dropped instead of dequeued again; logs INV-258. True when dropped.
	template<class Map, class Iter> bool DropDeadMapping(Map& map, Iter it, const char* which);

	CFactoryData* factoryData;
	struct SAssistant {
		std::set<CCircuitUnit*> units;
		float incomeMod;
	};
	struct SFactory {
		SFactory(CCircuitUnit* u, const std::map<CCircuitDef*, SAssistant>& n, unsigned int ns, unsigned int w, CCircuitDef* b,
				 float mi, float ei, float mit, float eit)
			: unit(u), nanos(n), nanoSize(ns), weight(w), builder(b)
			, miRequire(mi), eiRequire(ei), miRequireTotal(mit), eiRequireTotal(eit)
		{}
		CCircuitUnit* unit;
		std::map<CCircuitDef*, SAssistant> nanos;
		unsigned int nanoSize;
		unsigned int weight;
		CCircuitDef* builder;
		float miRequire;
		float eiRequire;
		float miRequireTotal;
		float eiRequireTotal;
	};
	std::vector<SFactory> factories;  // factory 1:n nano
	std::set<CCircuitUnit*> validAir;
	bool isAssistRequired;
	bool isSwitchTime;
	int lastSwitchFrame;
	int noT1FacCount;

	FactoryDefs factoryDefs;
	// >>> FactoryData ---- BEGIN
	unsigned int noAirNum = 0;
	float airMapPerc = 0.f;
	float minOffset = 0.f;
	float lenOffset = 0.f;
	// <<< FactoryData ---- END
	float bpRatio;
	float reWeight;

	struct SFireDef {
		CCircuitDef* cdef;
		const std::vector<float>* probs;
		bool isResponse;
		int buildCount;
	};
	int numBatch = 0;
	std::map<CCircuitDef::Id, SFireDef> lastFireDef;  // factory: SFireDef
	void SetLastRequiredDef(CCircuitDef::Id facId, CCircuitDef* cdef,
							const std::vector<float>& probs, bool isResp);
	std::pair<CCircuitDef*, bool> GetLastRequiredDef(CCircuitDef::Id facId,
			const std::vector<float>& probs, const std::function<bool (CCircuitDef*)>& isAvailable);

	struct SRecruitDef {
		CCircuitDef::Id id;
		CRecruitTask::Priority priority;
	};
	SRecruitDef RequiredFireDef(CCircuitUnit* builder, bool isActive);

	const std::vector<float>& GetFacTierProbs(const SFactoryDef& facDef) const;
	CCircuitDef* GetFacRoleDef(CCircuitDef::RoleT role, const SFactoryDef& facDef) const;
};

} // namespace circuit

#endif // SRC_CIRCUIT_MODULE_FACTORYMANAGER_H_
