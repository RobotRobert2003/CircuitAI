/*
 * SquadTask.h
 *
 *  Created on: Jan 23, 2016
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TASK_FIGHTER_SQUADTASK_H_
#define SRC_CIRCUIT_TASK_FIGHTER_SQUADTASK_H_

#include "task/fighter/FighterTask.h"
#include "task/fighter/SquadRecovery.h"
#include "terrain/path/MicroPather.h"

#include <memory>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace circuit {

class CCircuitDef;

struct SNavalCombat {
	springai::AIFloat3 home = springai::AIFloat3(-1.f, 0.f, -1.f);
	float localRadius = 0.f;
	float homeRadius = 0.f;
	bool defend = false;
};

class ISquadTask: public IFighterTask {
protected:
	ISquadTask(ITaskModule* mgr, FightType type, float powerMod);
public:
	virtual ~ISquadTask();

	virtual void AssignTo(CCircuitUnit* unit) override;
	virtual void OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker) override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;
	virtual void OnUnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker) override;
	// Hellas 2026-12-13 crash: a unit freed while still listed by this squad
	// (D-108) stayed its leader; IsMergeSafe then read the freed unit.
	virtual bool ForgetUnit(CCircuitUnit* unit) override;

	virtual void Merge(ISquadTask* task);
	void SetCasualtyRecovery(
		const std::shared_ptr<squad_recovery::SState>& recovery);
	void CopyCasualtyRecoveryFrom(const ISquadTask& other);
	void CopyNavalCombatPolicyFrom(const ISquadTask& other);
	void SetStaticDefencePolicy(int minimumShips, float rangeMargin);
	void SetMinimumAttackShips(int minimumShips);
	void SetNavalFormation(int columns, float laneSpacing, float rowSpacing, float legLength);
	void SetNavalTransit(bool value) { navalTransit = value; }
	bool GetNavalTransit() const { return navalTransit; }

	const std::map<float, std::set<CCircuitUnit*>>& GetRangeUnits() const { return rangeUnits; }

	CCircuitUnit* GetLeader() const { return leader; }
	const springai::AIFloat3& GetLeaderPos(int frame) const;
	const SNavalCombat& GetNavalCombat() const { return navalCombat; }
	virtual void SetNavalCombat(const SNavalCombat& value) { navalCombat = value; }
	virtual bool HoldsNavalDefence() const { return false; }
	bool TreatSupportAsCombat() const { return supportAsCombat; }
	void SetSupportAsCombat(bool value) { supportAsCombat = value; }
	bool GetCombatRetreat() const { return combatRetreat; }
	bool WithdrawSurface(const springai::AIFloat3& centre, const springai::AIFloat3& danger);
	void SetCombatRetreat(bool value) { combatRetreat = value; }
	const std::shared_ptr<squad_recovery::SState>& GetCasualtyRecovery() const
	{
		return casualtyRecovery;
	}
	bool IsCasualtyRecoveryActive() const
	{
		return casualtyRecovery != nullptr && casualtyRecovery->active;
	}
	bool RequiresStaticDefencePack(float staticRange) const;
	bool RequiresStaticDefencePack(float staticRange, int liveShips) const;
	bool StaticDefencePackReady(float staticRange) const;
	int GetStaticDefenceMinimumShips() const { return staticDefenceMinimumShips; }
	bool AttackPackReady() const;
	int GetMinimumAttackShips() const { return minimumAttackShips; }

private:
	void FindLeader(decltype(units)::iterator itBegin, decltype(units)::iterator itEnd);

	bool IsMergeSafe() const;
	ISquadTask* CheckMergeTask();

protected:
	bool IsSupportFollower(const CCircuitDef* def) const;
	ISquadTask* GetMergeTask();
	bool IsMustRegroup();
	bool CanMergeCasualtyRecovery(const ISquadTask& other) const;
	bool UpdateCasualtyRecovery();
	// a live straggler leaves the squad and gets a new task (never Garbage'd)
	void ReleaseStragglers(const std::vector<CCircuitUnit*>& stragglers, const char* why);
	float FormationMoveSpeed() const {
		return navalFormationColumns>0 ? lowestSpeed : NO_SPEED_LIMIT;
	}
	void ActivePath(float speed = NO_SPEED_LIMIT);
	NSMicroPather::HitFunc GetHitTest() const;
	virtual bool ContinueNavalTransit() { return false; }
	void Attack(const int frame);
	void Attack(const int frame, const bool isGround);

	float lowestRange;
	float highestRange;
	float lowestSpeed;
	float highestSpeed;
	// NOTE: Using unit instead of area directly may save from processing UpdateAreaUsers
	CCircuitUnit* leader;  // slowest, weakest unit, true leader
	springai::AIFloat3 groupPos;
	springai::AIFloat3 prevGroupPos;
	std::shared_ptr<CPathInfo> pPath;

	std::map<float, std::set<CCircuitUnit*>> rangeUnits;

	int groupFrame;
	int noRegroupLogFrame = -100000;  // owner 2026-11-18: T3 squads skip regroup (log throttle)
	// Squad attack cadence is separate from IFighterTask's individual orders.
	// cppcheck-suppress duplInheritedMember
	int attackFrame;
	SNavalCombat navalCombat;
	bool supportAsCombat = false;
	bool combatRetreat = true;
	std::shared_ptr<squad_recovery::SState> casualtyRecovery;
	int staticDefenceMinimumShips = 0;
	float staticDefenceRangeMargin = 0.f;
	int navalPackStatic = -1;  // owner 2026-12-16: the static this task attacks as an outranged pack (log on change)
	// Owner 2026-12-17: the pack's synced wave on navalPackStatic (ArtySnipeStep stage 2): gather at the
	// ring, release all at the ring in one frame, later arrivals join a fight under way. Reset when the
	// pack target changes. fired/lastHp hold member ids only (pruned with the member list).
	struct SNavalWave {
		int threat = -1;
		int firstHold = -1;  // first frame a hull stood at the ring
		bool hit = false;    // a hull at the ring lost health while the wave gathered
		int released = -1;   // frame of the release (or of the last renewed order); -1 gathering
		std::unordered_set<int> fired;           // hulls given the wave's attack command
		std::unordered_map<int, float> lastHp;   // hull health at the last call
	};
	SNavalWave navalWave;
	struct SPackHull { CCircuitUnit* unit; float own; float reach; };
	// The outranged hulls this call (filled by Attack, reused). True: the wave owns them this call.
	bool NavalPackWave(int frame, const std::vector<SPackHull>& hulls, CEnemyInfo* threat);
	int minimumAttackShips = 0;
	bool navalTransit = false;
	int navalFormationColumns = 0;
	float navalFormationLaneSpacing = 0.f;
	float navalFormationRowSpacing = 0.f;
	float navalFormationLegLength = 0.f;
	int recoveryNextMoveFrame = -1;
	int recoveryPatrolStep = 0;
	bool handlingDestroyedUnit = false;

#ifdef DEBUG_VIS
public:
	virtual void Log() override;
#endif
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_FIGHTER_SQUADTASK_H_
