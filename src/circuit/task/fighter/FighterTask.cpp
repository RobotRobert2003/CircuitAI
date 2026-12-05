/*
 * FighterTask.cpp
 *
 *  Created on: Aug 31, 2015
 *      Author: rlcevg
 */

#include "task/fighter/FighterTask.h"
#include "task/RetreatTask.h"
#include "map/InfluenceMap.h"
#include "map/ThreatMap.h"
#include "module/BuilderManager.h"
#include "module/MilitaryManager.h"
#include "setup/SetupManager.h"
#include "terrain/TerrainManager.h"
#include "unit/action/RearmAction.h"
#include "unit/action/DGunAction.h"
#include "unit/action/TravelAction.h"
#include "unit/enemy/EnemyUnit.h"
#include "CircuitAI.h"
#include "control/unit/commander/CommanderController.h"
#include "util/Utils.h"

#include <iomanip>
#include <locale>
#include <sstream>

namespace circuit {

using namespace springai;

F3Vec IFighterTask::urgentPositions;  // NOTE: micro-opt
F3Vec IFighterTask::enemyPositions;  // NOTE: micro-opt

IFighterTask::IFighterTask(ITaskModule* mgr, FightType type, float powerMod, int timeout)
		: IUnitTask(mgr, Priority::NORMAL, Type::FIGHTER, timeout)
		, fightType(type)
		, position(-RgtVector)
		, attackPower(.0f)
		, powerMod(powerMod)
		, attackFrame(-1)
		, target(nullptr)
{
	if (auto* military = dynamic_cast<CMilitaryManager*>(mgr)) {
		seaDebugId = military->AllocateSeaDebugId();
	}
}

IFighterTask::~IFighterTask()
{
	if (target != nullptr) {
		target->UnbindTask(this);
	}
}

bool IFighterTask::CapturesSeaDecision() const
{
	const auto* military = dynamic_cast<const CMilitaryManager*>(manager);
	if (military == nullptr || !military->IsSeaDebugEnabled()) return false;
	for (const CCircuitUnit* unit : units) {
		const CCircuitDef* def = unit->GetCircuitDef();
		if (def->IsFloater() || def->IsSurfer() || def->IsSubmarine()) return true;
	}
	return false;
}

std::string IFighterTask::DescribeSeaTask() const
{
	std::ostringstream out;
	out.imbue(std::locale::classic());
	out << std::setprecision(std::numeric_limits<float>::max_digits10);
	const auto metric = [&out](const char* key, float value, bool evaluated) {
		out << key << '=';
		if (evaluated) out << value;
		else out << "not_evaluated";
		out << ';';
	};
	const std::string key = "native-" + std::to_string(seaDebugId);
	out << "F|" << key << "|native task " << int(fightType) << '|'
		<< seaDecision.frame << '|' << seaDecision.status << '|'
		<< position.x << '|' << position.z << '|'
		<< (target == nullptr ? -1 : target->GetId()) << '|';
	for (const CCircuitUnit* unit : units) out << unit->GetId() << ',';
	out << "|state=" << int(state) << ";live_power=" << attackPower
		<< ";live_modifier=" << powerMod << ";target_gate=" << seaDecision.gate << ';';
	metric("decision_power", seaDecision.power, seaDecision.frame >= 0);
	metric("decision_modifier", seaDecision.modifier, seaDecision.frame >= 0);
	metric("ally_influence_safe", seaDecision.allyInfluenceSafe, seaDecision.allySafeEvaluated);
	metric("base_distance_sq", seaDecision.baseDistanceSq, seaDecision.baseDistanceEvaluated);
	out << "hull_decision_frame=" << seaDecision.microFrame
		<< ";activity=" << seaDecision.activity << ";activity_frame=" << seaDecision.activityFrame << '~';
	const auto writeCandidate = [&](const SSeaCandidate& candidate, int frame) {
		out << "C|" << key << '|' << (candidate.ownHull >= 0 ? "hull target" : candidate.id < 0 ? "group" : "unit")
			<< '|' << candidate.id << '|' << candidate.group << "|-1|"
			<< frame << '|' << candidate.reason
			<< '|' << candidate.x << '|' << candidate.z << '|'
			<< candidate.cost << '|';
		if (candidate.influenceEvaluated) out << candidate.influence;
		else out << "not_evaluated";
		out << '|';
		metric("scale", candidate.scale, candidate.scaleEvaluated);
		metric("ally_influence", candidate.allyInfluence, candidate.allyInfluenceEvaluated);
		metric("metric", candidate.metric, candidate.metricEvaluated);
		metric("check_power", candidate.checkPower, candidate.checkPowerEvaluated);
		metric("weapon_range", candidate.weaponRange, candidate.rangeEvaluated);
		metric("enemy_base_distance", candidate.enemyBaseDistance, candidate.enemyBaseDistanceEvaluated);
		out << "own_hull=" << candidate.ownHull << ";phase=" << candidate.phase
			<< ";observed_frame=" << candidate.observedFrame << '|';
		for (int member : candidate.members) out << member << ',';
		out << '~';
	};
	for (const SSeaCandidate& candidate : seaDecision.candidates) {
		writeCandidate(candidate, seaDecision.frame);
		for (const SSeaGroupInput& input : candidate.groupInputs) {
			out << "C|" << key << "|group contribution|" << input.id << '|'
				<< candidate.group << "|-1|" << candidate.groupInputFrame << '|'
				<< (input.id < 0 ? "inferred contact contribution; not a unit target"
					: "group input contribution; individual target gate not evaluated here")
				<< '|' << input.x << '|' << input.z << '|' << input.cost << '|' << input.influence
				<< "|los_flags=" << input.flags << ";input_frame=" << candidate.groupInputFrame
				<< ";position_observation_frame=not_exposed|~";
		}
	}
	for (const SSeaCandidate& candidate : seaDecision.microCandidates) writeCandidate(candidate, seaDecision.microFrame);
	return out.str();
}

void IFighterTask::AssignTo(CCircuitUnit* unit)
{
	IUnitTask::AssignTo(unit);

	CCircuitDef* cdef = unit->GetCircuitDef();
	attackPower += cdef->GetPower();
	if (unit->HasShield()) {
		shields.insert(unit);
	}

	if (cdef->IsAttrRearm()) {
		unit->PushBack(new CRearmAction(unit));
	}

	if (unit->HasDGun()) {
		const float range = std::max(unit->GetDGunRange() * 1.1f, cdef->GetLosRadius());
		unit->PushDGunAct(new CDGunAction(unit, range));
	}
}

void IFighterTask::RemoveAssignee(CCircuitUnit* unit)
{
	IUnitTask::RemoveAssignee(unit);

	attackPower -= unit->GetCircuitDef()->GetPower();
	cowards.erase(unit);
	if (unit->HasShield()) {
		shields.erase(unit);
	}
}

void IFighterTask::Update()
{
	CCircuitAI* circuit = manager->GetCircuit();
	const float minShield = circuit->GetSetupManager()->GetEmptyShield();
	decltype(units) tmpUnits = shields;
	for (CCircuitUnit* unit : tmpUnits) {
		if (!unit->IsShieldCharged(minShield)) {
			CRetreatTask* task = manager->EnqueueRetreat();
			manager->AssignTask(unit, task);
		}
	}
}

void IFighterTask::OnUnitIdle(CCircuitUnit* unit)
{
	auto it = cowards.find(unit);
	if (it != cowards.end()) {
		cowards.erase(it);
		CRetreatTask* task = manager->EnqueueRetreat();
		manager->AssignTask(unit, task);
		return;
	}
	unit->SetTaskFrame(manager->GetCircuit()->GetLastFrame());

	// NOTE: CCombatTask, CRallyTask, CSupportTask and CSuperTask drive units with raw
	// commands and never PushTravelAct(), so travelAct is null for them (and after any
	// CCircuitUnit::ClearAct()). Guard before dereferencing.
	ITravelAction* travelAct = unit->GetTravelAct();
	if ((travelAct != nullptr) && !travelAct->IsFinished()) {
		travelAct->InvalidateLastSector();
	}
}

void IFighterTask::OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
    if(manager->GetCircuit()->GetCommanderController()->Jammed(unit)) return;
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	CCircuitDef* cdef = unit->GetCircuitDef();
	unit->ForceUpdate(frame + THREAT_UPDATE_RATE);

	// FIXME: comm kamikaze
	if (cdef->IsRoleComm() && (target != nullptr) && target->IsInLOS() && target->GetCircuitDef()->IsRoleComm()) {
		return;
	}

	const float healthPerc = unit->GetHealthPercent();

	if (unit->HasShield()) {
		const float minShield = circuit->GetSetupManager()->GetEmptyShield();
		if ((healthPerc > cdef->GetRetreat()) && unit->IsShieldCharged(minShield)) {
			if (cdef->IsRoleHeavy() && (healthPerc < 0.9f) && !unit->IsAttrNoRepair()) {
				circuit->GetBuilderManager()->Enqueue(TaskB::Repair(IBuilderTask::Priority::NOW, unit));
			}
			return;
		}
	} else if ((healthPerc > cdef->GetRetreat()) && !unit->IsDisarmed(frame)) {
		if (cdef->IsRoleHeavy() && (healthPerc < 0.9f) && !unit->IsAttrNoRepair()) {
			circuit->GetBuilderManager()->Enqueue(TaskB::Repair(IBuilderTask::Priority::NOW, unit));
		}
		if (healthPerc < cdef->GetSelfDHP()) {
			unit->CmdSelfD(true);
		}
		return;
	} else if (healthPerc < 0.2f) {  // stuck units workaround: they don't shoot and don't see distant threat
		CRetreatTask* task = manager->EnqueueRetreat();
		manager->AssignTask(unit, task);
		return;
	}

	CThreatMap* threatMap = circuit->GetThreatMap();
	const float range = cdef->GetMaxRange();
	if ((target == nullptr) || !target->IsInLOS()) {
		CRetreatTask* task = manager->EnqueueRetreat();
		manager->AssignTask(unit, task);
		return;
	}
	const AIFloat3& pos = unit->GetPos(frame);
	if ((target->GetPos().SqDistance2D(pos) > SQUARE(range)) ||
		(threatMap->GetThreatAt(unit, pos) * 2 > threatMap->GetUnitPower(unit)))
	{
		CRetreatTask* task = manager->EnqueueRetreat();
		manager->AssignTask(unit, task);
		return;
	}
	cowards.insert(unit);
}

void IFighterTask::OnUnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	RemoveAssignee(unit);
}

void IFighterTask::SetTarget(CEnemyInfo* enemy)
{
	if (target != nullptr) {
		target->UnbindTask(this);
	}
	if (enemy != nullptr) {
		enemy->BindTask(this);
	}
	target = enemy;
}

void IFighterTask::Attack(CCircuitUnit* unit, const int frame)
{
	assert((unit->GetTravelAct() != nullptr) && (GetTarget() != nullptr));

	if (unit->Blocker() != nullptr) {
		return;  // Do not interrupt current action
	}
	unit->GetTravelAct()->StateWait();

	CCircuitAI* circuit = manager->GetCircuit();
	const AIFloat3& tPos = GetTarget()->GetPos();
	const int targetTile = circuit->GetInflMap()->Pos2Index(tPos);
	const bool isRepeatAttack = (frame >= attackFrame + FRAMES_PER_SEC * 3);
	attackFrame = isRepeatAttack ? frame : attackFrame;

	if (!isRepeatAttack
		&& (unit->GetTarget() == GetTarget())
		&& (unit->GetTargetTile() == targetTile))
	{
		return;
	}

	CCircuitDef* cdef = unit->GetCircuitDef();
	AIFloat3 dir = unit->GetPos(frame) - tPos;
	if (cdef->IsPlane() || (std::fabs(dir.y) > cdef->GetMaxRange() * 0.5f)) {
		unit->Attack(GetTarget(), GetTarget()->GetUnit()->IsCloaked(), frame + FRAMES_PER_SEC * 60);
		return;
	}
	dir.Normalize2D();

	CCircuitDef* edef = GetTarget()->GetCircuitDef();
	const bool isStatic = (edef != nullptr) && !edef->IsMobile();

	const float range = std::min(cdef->GetMinRange(), cdef->GetLosRadius()) * RANGE_MOD;
	AIFloat3 newPos(tPos.x + range * dir.x, tPos.y, tPos.z + range * dir.z);
	CTerrainManager::CorrectPosition(newPos);
	unit->Attack(newPos, GetTarget(), targetTile, GetTarget()->GetUnit()->IsCloaked(), isStatic, frame + FRAMES_PER_SEC * 60);
}

#ifdef DEBUG_VIS
void IFighterTask::Log()
{
	IUnitTask::Log();

	CCircuitAI* circuit = manager->GetCircuit();
	circuit->GetDrawer()->AddPoint(position, "position");
	circuit->LOG("fightType: %i | attackPower: %f | powerMod: %f", fightType, attackPower, powerMod);
	if (target != nullptr) {
		circuit->GetDrawer()->AddPoint(target->GetPos(), "target");
	}
}
#endif

} // namespace circuit
