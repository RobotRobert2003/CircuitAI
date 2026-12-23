/*
 * AttackTask.h
 *
 *  Created on: Jan 28, 2015
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TASK_FIGHTER_ATTACKTASK_H_
#define SRC_CIRCUIT_TASK_FIGHTER_ATTACKTASK_H_

#include "task/fighter/SquadTask.h"

namespace circuit {

class CAttackTask final: public ISquadTask {
public:
	CAttackTask(ITaskModule* mgr, float minPower, float powerMod);
	virtual ~CAttackTask();

	virtual bool CanAssignTo(CCircuitUnit* unit) const override;
	virtual void AssignTo(CCircuitUnit* unit) override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;

	virtual void Start(CCircuitUnit* unit) override;
	virtual void Update() override;

	virtual void OnUnitIdle(CCircuitUnit* unit) override;
    void SetAttackFocus(const springai::AIFloat3& pos, float radius);
	void SetNavalCombat(const SNavalCombat& value) override;

private:
	void FindTarget();
	void ApplyTargetPath(const CQueryPathSingle* query);
	void FallbackFrontPos();
	void ApplyFrontPos(const CQueryPathMulti* query);
	void FallbackBasePos();
	void ApplyBasePos(const CQueryPathSingle* query);
    void FallbackFocusPos();
    void ApplyFocusPos(const CQueryPathSingle* query, unsigned revision);
    void AdvanceNavalLane();
    bool HoldForStaticDefence();
    bool HoldForAttackPack();
	bool ContinueNavalTransit() override;
	void Fallback();

	float minPower;
    springai::AIFloat3 attackFocus = springai::AIFloat3(-1.f, 0.f, -1.f);
    float attackFocusRadius = 0.f;
	springai::AIFloat3 navalLaneGoal = springai::AIFloat3(-1.f, 0.f, -1.f);
	int navalLaneFrame = -1;
	size_t navalLaneIndex = 0;
	unsigned navalRevision = 0;
    bool staticDefenceWait = false;
    bool staticDefenceOrder = false;
    int staticDefenceNextFrame = -1;
    int attackPackNextFrame = -1;
    float staticDefenceRange = 0.f;
    springai::AIFloat3 staticDefenceTarget = springai::AIFloat3(-1.f, 0.f, -1.f);
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_FIGHTER_ATTACKTASK_H_
