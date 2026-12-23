/*
 * DefendTask.h
 *
 *  Created on: Feb 12, 2016
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TASK_FIGHTER_DEFENDTASK_H_
#define SRC_CIRCUIT_TASK_FIGHTER_DEFENDTASK_H_

#include "task/fighter/SquadTask.h"

namespace circuit {

class CDefendTask final: public ISquadTask {
public:
	CDefendTask(ITaskModule* mgr, const springai::AIFloat3& position,
				FightType check, FightType promote, float maxPower, float powerMod, int gatherDeadline = -1);
	virtual ~CDefendTask();

	virtual bool CanAssignTo(CCircuitUnit* unit) const override;
	virtual void AssignTo(CCircuitUnit* unit) override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;
	virtual void SetNavalCombat(const SNavalCombat& value) override;

	virtual void Start(CCircuitUnit* unit) override;
	virtual void Update() override;

	void SetPosition(const springai::AIFloat3& pos);
	bool HoldsNavalDefence() const override { return true; }
	void SetMaxPower(float power) { maxPower = power * powerMod; }
	void SetAttackPermission(bool value) { attackPermissionSet = true; attackPermission = value; }
    void SetAttackFocus(const springai::AIFloat3& pos, float radius);
//	void SetWantedTarget(CEnemyInfo* enemy) { SetTarget(enemy); }

	bool IsGather() const { return gatherDeadline >= 0; }
	FightType GetPromote() const { return promote; }
	int GetCreatedFrame() const { return createdFrame; }
	const springai::AIFloat3& GetAttackFocus() const { return attackFocus; }
	float GetAttackFocusRadius() const { return attackFocusRadius; }

protected:
	float GetMaxPower() const { return maxPower; }

private:
	virtual void Merge(ISquadTask* task) override;
	bool FindTarget();
	void ApplyTargetPath(const CQueryPathMulti* query);
	void FallbackFrontPos();
	void ApplyFrontPos(const CQueryPathMulti* query);
	void FallbackBasePos();
	void ApplyBasePos(const CQueryPathSingle* query);
	void Fallback();

	FightType check;
	FightType promote;
	float maxPower;
	bool attackPermissionSet = false;
	bool attackPermission = false;
	int createdFrame;   // for the wait cap; see Update()
	int gatherDeadline; // opt-in isolated rally; script owns threshold and deadline
    springai::AIFloat3 attackFocus = springai::AIFloat3(-1.f, 0.f, -1.f);
    float attackFocusRadius = 0.f;
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_FIGHTER_DEFENDTASK_H_
