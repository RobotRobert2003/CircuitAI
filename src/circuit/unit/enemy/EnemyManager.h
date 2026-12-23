/*
 * EnemyManager.h
 *
 *  Created on: Dec 25, 2019
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_UNIT_ENEMY_ENEMYMANAGER_H_
#define SRC_CIRCUIT_UNIT_ENEMY_ENEMYMANAGER_H_

#include <unordered_map>
#include <unordered_set>
#include <string>
#include "unit/CoreUnit.h"
#include "unit/CircuitDef.h"
#include "unit/enemy/EnemyUnit.h"
#include "task/fighter/SeaDecision.h"
#include "util/MaskHandler.h"

#include <limits>

namespace terrain {
	struct SArea;
}

namespace circuit {

class CCircuitAI;
class CQuadField;

class CEnemyManager final {
public:
	friend class CInitScript;

	using EnemyUnits = std::unordered_map<ICoreUnit::Id, CEnemyUnit*>;
	using EnemyFakes = std::set<CEnemyFake*>;
	struct SEnemyGroup {
		explicit SEnemyGroup(const springai::AIFloat3& p)
			: pos(p), cost(0.f), influence(0.f), vagueMetric(1.f)
		{
			roleCosts.fill(0.f);
		}
		std::vector<ICoreUnit::Id> units;
		springai::AIFloat3 pos;
		std::array<float, CMaskHandler::GetMaxMasks()> roleCosts;
		float cost;
		float influence;  // thr_mod applied
		float vagueMetric;
		int inputFrame = -1;
		std::vector<SSeaGroupInput> debugInputs;
	};

	CEnemyManager(CCircuitAI* circuit);
	~CEnemyManager();

	void ApplyAuthority(CCircuitAI* authority);

	CEnemyUnit* GetEnemyUnit(ICoreUnit::Id unitId) const;
	const EnemyUnits& GetEnemyUnits() const { return enemyUnits; }  // D-126

	const std::set<CEnemyUnit*>& GetDyingEnemies() const { return enemyDying; }

	const std::vector<SEnemyData>& GetHostileDatas() const { return hostileDatas; }
	const std::vector<SEnemyData>& GetPeaceDatas() const { return peaceDatas; }

	void UpdateEnemyDatas(CQuadField& quadField);

	void PrepareUpdate();
	void RequestSeaDebug(int team, int untilFrame);
	void EnqueueUpdate();
	bool IsUpdating() const { return isUpdating; }

	bool UnitInLOS(CEnemyUnit* data);
	bool UnitInLOS(CEnemyUnit* data, CCircuitDef::Id unitDefId);
	std::pair<CEnemyUnit*, bool> RegisterEnemyUnit(ICoreUnit::Id unitId, bool isInLOS);
	CEnemyUnit* RegisterEnemyUnit(springai::Unit* e);

	CEnemyFake* RegisterEnemyFake(CCircuitDef::Id unitDefId, const springai::AIFloat3& pos, int timeout);
	void UnregisterEnemyFake(CEnemyFake* data);

	void UnregisterEnemyUnit(CEnemyUnit* data);
	void DyingEnemy(CEnemyUnit* enemy, int frame);

	// Owner 2026-12-19 (artyfield): ids registered or identified since the last CArtyField rebuild; every
	// field query adds them, so the snapshot never hides a new arrival. Append-only between rebuilds, capped
	// (the overflow flag forces the next query to rebuild). O(1) per event.
	void NoteArtyFresh(ICoreUnit::Id unitId) {
		if (artyFresh.size() >= 2048) { artyFreshOverflow = true; return; }
		artyFresh.push_back(unitId);
	}
	const std::vector<int>& GetArtyFresh() const { return artyFresh; }
	bool ArtyFreshOverflow() const { return artyFreshOverflow; }
	void ClearArtyFresh() { artyFresh.clear(); artyFreshOverflow = false; }
	// artyfield: per layer (0 static, 1 ground, 2 air) the largest squared distance any enemy unit's stored position
	// has moved from its place in the artillery snapshot (CEnemyUnit::UpdateInRadarData writes it; the snapshot's
	// rebuild clears it). O(1) per position update, no loop.
	float GetArtyMovedSq(int layer) const { return artyMovedSq[layer]; }
	void ClearArtyMoved() { artyMovedSq[0] = artyMovedSq[1] = artyMovedSq[2] = 0.f; }
private:
	std::vector<int> artyFresh;
	bool artyFreshOverflow = false;
	float artyMovedSq[3] = {0.f, 0.f, 0.f};
	void DyingEnemy(CEnemyUnit* enemy);
	void DeleteEnemyUnit(CEnemyUnit* data);
	// Owner 2026-11-04 18:32Z: a ghost structure whose own wreck now lies at its
	// spot, or whose spot was seen empty, died: nullptr, or why it is gone.
	const char* GhostStructureGone(CEnemyUnit* enemy, int frame);
	std::unordered_map<int, int> ghostCheckFrame;          // enemy id -> next check frame
	std::unordered_map<int, std::string> wreckNames;        // def id -> corpse feature name
	std::unordered_map<int, bool> cloakDefs;                // def id -> can cloak (an empty spot proves nothing)
	// Owner 2026-12-12 (All That Glitters): heavy porc a player switched off closes and
	// takes 0.25x damage (Bulwark cordoom, Devastator corfdoom, Pulsar armanni, Bastion
	// legbastion). Seen closed in LOS it is no target and no threat; seen open again it is
	// both at once (21:19Z: kill things further away while off, switch to it when on).
	void UpdateArmorClosed(CEnemyUnit* enemy, int frame);
	void WatchClosed(int frame);
	std::unordered_set<int> closedEnemies;                  // ids seen closed, polled each update
	std::unordered_map<int, bool> armorCloseDefs;           // def id -> closes armored when off

public:
	/*
	 * NOTE: `type` is a role *index*, not a role *mask*. Both accessors are
	 *       registered to AngelScript, where script's Unit::Role::X carries a
	 *       `.type` and a `.mask` side by side and the two are trivially
	 *       confused - passing a mask indexes megabytes past this fixed array
	 *       and faults (Eight Horses, f=180, access violation). An out-of-range
	 *       index is always a caller bug, so report it and answer 0 rather than
	 *       return whatever happens to be in memory.
	 */
	float GetEnemyCost(CCircuitDef::RoleT type) const {
		return IsRoleIndex(type, "GetEnemyCost") ? enemyInfos[type].cost : 0.f;
	}
	float GetEnemyThreat(CCircuitDef::RoleT type) const {
		return IsRoleIndex(type, "GetEnemyThreat") ? enemyInfos[type].threat : 0.f;
	}
	void AddEnemyCost(const CEnemyUnit* e);
	void DelEnemyCost(const CEnemyUnit* e);
	float GetMobileThreat() const { return mobileThreat; }
	float GetStaticThreat() const { return staticThreat; }
	float GetEnemyThreat() const { return mobileThreat + staticThreat; }
	bool IsAirValid() const { return GetEnemyThreat(ROLE_TYPE(AA)) <= maxAAThreat; }

	const std::vector<SEnemyGroup>& GetEnemyGroups() const { return enemyGroups; }
	// D-096: the known enemy group nearest `from` whose cost is at least minCost;
	// (-1, 0, -1) when none is known
	springai::AIFloat3 GetNearestGroupPos(const springai::AIFloat3& from, float minCost) const {
		springai::AIFloat3 best(-1.f, 0.f, -1.f);
		float bestSq = std::numeric_limits<float>::max();
		for (const SEnemyGroup& g : enemyGroups) {
			if (g.units.empty() || (g.cost < minCost)) {
				continue;
			}
			const float sq = from.SqDistance2D(g.pos);
			if (sq < bestSq) {
				bestSq = sq;
				best = g.pos;
			}
		}
		return best;
	}
	const springai::AIFloat3& GetEnemyPos() const { return enemyPos; }
	float GetMinGroupThreat() const { return enemyGroups[minThreatGroupIdx].influence; }
	float GetPreMaxGroupThreat() const { return enemyGroups[preMaxThreatGroupIdx].influence; }
	float GetMaxGroupThreat() const { return enemyGroups[maxThreatGroupIdx].influence; }
	float GetEnemyMobileCost() const { return enemyMobileCost; }

	void UpdateAreaUsers(CCircuitAI* ai);
	void SetAreaUpdated(bool value) { isAreaUpdated = value; }
	const std::unordered_set<const terrain::SArea*>& GetEnemyAreas() const { return enemyAreas; }

	void ReadConfig();
private:
	void KMeansIteration();

	struct SGroupData {
		std::vector<SEnemyGroup> enemyGroups;
		springai::AIFloat3 enemyPos;
		int minThreatGroupIdx;
		int preMaxThreatGroupIdx;
		int maxThreatGroupIdx;
	};

	void Prepare();
	std::shared_ptr<IMainJob> Update();
	void Apply();
	void SwapBuffers();
	SGroupData* GetNextGroupData() {
		return (pGroupData.load() == &groupData0) ? &groupData1 : &groupData0;
	}

	// Bounds check for the two role-indexed accessors above; logs the first
	// few offenders so a mask-for-index mix-up is visible instead of silent.
	bool IsRoleIndex(CCircuitDef::RoleT type, const char* who) const;
	mutable int badRoleLogs = 0;

	CCircuitAI* circuit;

	EnemyUnits enemyUnits;  // owner
	EnemyFakes enemyFakes;  // owner

	std::vector<CEnemyUnit*> enemyUpdates;
	unsigned int enemyIterator;

	int dyingFrame;
	std::set<CEnemyUnit*> enemyDying;

	std::vector<SEnemyData> hostileDatas;  // immutable during threaded processing
	std::vector<SEnemyData> peaceDatas;  // immutable during threaded processing

	SGroupData groupData0, groupData1;  // Double-buffer for threading
	std::atomic<SGroupData*> pGroupData;
	std::vector<SEnemyGroup>& enemyGroups;
	springai::AIFloat3 enemyPos;
	int minThreatGroupIdx;
	int preMaxThreatGroupIdx;
	int maxThreatGroupIdx;
	bool isUpdating;
	std::unordered_map<int, int> seaDebugHolders;
	bool captureSeaGroups = false;
	int seaDebugInputFrame = -1;

	float enemyMobileCost;
	float mobileThreat;  // thr_mod.mobile applied
	float staticThreat;  // thr_mod.static applied
	struct SInitThreatMod {
		float inMobile;
		float inStatic;
	} initThrMod;
	float maxAAThreat = 0.f;
	struct SEnemyInfo {
		float cost;
		float threat;
	};
	std::array<SEnemyInfo, CMaskHandler::GetMaxMasks()> enemyInfos;

	bool isAreaUpdated;
	std::unordered_set<const terrain::SArea*> enemyAreas;
};

} // namespace circuit

#endif // SRC_CIRCUIT_UNIT_ENEMY_ENEMYMANAGER_H_
