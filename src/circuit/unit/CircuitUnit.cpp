/*
 * CircuitUnit.cpp
 *
 *  Created on: Sep 2, 2014
 *      Author: rlcevg
 */

#include "unit/CircuitUnit.h"
#include "terrain/BattleAnalysis.h"
#include "spring/SpringCallback.h"
#include "task/fighter/SeaDecision.h"
#include "task/fighter/MissileTargetPolicy.h"
#include "unit/action/DGunAction.h"
#include "unit/action/TravelAction.h"
#include "unit/enemy/EnemyUnit.h"
#include "module/TaskModule.h"
#include "setup/SetupManager.h"
#include "terrain/TerrainManager.h"  // Only for CorrectPosition
#include "spring/SpringMap.h"
#include "spring/SpringUnit.h"
#include "task/fighter/NavalFormation.h"
#include "task/fighter/SquadTask.h"
#include "map/ThreatMap.h"
#include "spring/CustomCommand.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "unit/RouteLimit.h"
#include "task/UnitTask.h"
#include "task/fighter/FighterTask.h"
#include "task/fighter/ArtilleryTask.h"  // GhostReach2D: true reach of damaging weapons
#include "module/MilitaryManager.h"
#include "control/kernel/NavalStaticRule.h"
#include <cstdlib>
#include <vector>

#include "AISCommands.h"
#include "Sim/Units/CommandAI/Command.h"
#include "WrappCurrentCommand.h"
#include "Weapon.h"
#include "Log.h"
#include "WrappWeaponMount.h"

namespace circuit {

using namespace springai;

CCircuitUnit::CCircuitUnit(CCircuitAI* circuit, Id unitId, Unit* unit, CCircuitDef* cdef)
		: CAllyUnit(unitId, unit, cdef)
		, taskFrame(-1)
		, taskState(ETaskState::NONE)
		, manager(nullptr)
		, area(nullptr)
		, dgunAct(nullptr)
		, travelAct(nullptr)
		, moveFails(0)
		, failFrame(-1)
		, damagedFrame(-1)
		, fireFrame(-1)
		, execFrame(-1)
		, disarmFrame(-1)
		, ammoFrame(-1)
		, priority(-1.f)
		, isDead(false)
		, isStuck(false)
		, isFinished(false)
		, isDisarmed(false)
		, isWeaponReady(true)
		, isMorphing(false)
		, isSelfD(false)
		, isAllowedToJump(false)
		, dgunDef(nullptr)
		, dgun(nullptr)
		, target(nullptr)
		, targetTile(-1)
		, attr(cdef->GetAttributes())
{
	command = springai::WrappCurrentCommand::GetInstance(unit->GetSkirmishAIId(), id, 0);

	WeaponMount* wpMnt;
	if (!circuitDef->IsAttrNoDGun()) {
//		if (cdef->IsRoleComm()) {
//			for (int num = 1; num < 3; ++num) {
//				std::string str = utils::int_to_string(num, "comm_weapon_manual_%i");
//				if (unit->GetRulesParamFloat(str.c_str(), -1) <= 0.f) {
//					continue;
//				}
//				str = utils::int_to_string(num, "comm_weapon_num_%i");
//				int mntId = CWeaponDef::WeaponIdFromLua(int(unit->GetRulesParamFloat(str.c_str(), -1)));
//				if (mntId < 0) {
//					continue;
//				}
//				wpMnt = WrappWeaponMount::GetInstance(unit->GetSkirmishAIId(), cdef->GetId(), mntId);
//				if (wpMnt == nullptr) {
//					continue;
//				}
//				dgun = unit->GetWeapon(wpMnt);
//				WeaponDef* wd = dgun->GetDef();
//				dgunDef = circuit->GetWeaponDef(wd->GetWeaponDefId());
//				delete wd;
//				delete wpMnt;
//				break;
//			}
//		} else {
			wpMnt = cdef->GetDGunMount();
			dgun = (wpMnt == nullptr) ? nullptr : unit->GetWeapon(wpMnt);
			dgunDef = cdef->GetDGunDef();
//		}
	}
	wpMnt = cdef->GetWeaponMount();
	weapon = (wpMnt == nullptr) ? nullptr : unit->GetWeapon(wpMnt);
	wpMnt = cdef->GetShieldMount();
	shield = (wpMnt == nullptr) ? nullptr : unit->GetWeapon(wpMnt);
}

CCircuitUnit::~CCircuitUnit()
{
	// The script-visible task property must remain valid for the full unit
	// lifetime, including after its manager removes a dead task from its list.
	SetOwnedTask(nullptr);
	delete command;
	delete dgun;
	delete weapon;
	delete shield;
}

void CCircuitUnit::SetTask(IUnitTask* task)
{
	IUnitTask* previous=GetTask();
	// Acquire before releasing: assignment to the same task is legal. Task
	// assignee sets borrow units, so this strong edge introduces no cycle.
	if (!SetOwnedTask(task)) {
		manager->GetCircuit()->LOG("[TaskLifetime] unit=%i refused unregistered task=%p", id, static_cast<void*>(task));
		return;
	}
	SetTaskFrame(manager->GetCircuit()->GetLastFrame());
	taskState = ETaskState::NONE;
	if (task != previous) builderRecoveryFrame=-100000;
	if (!task || task->GetType() != IUnitTask::Type::FIGHTER) {
		surfaceEscapeUntil = surfaceProgressFrame = -1;
		surfaceHits.clear();
		surfaceContactFrame = -100000;
		surfaceKiting = false;
	}
	// Retreat, player control, idle or a script task: the assault micro lets go
	// so the new owner's first orders go through (it re-takes fighters only).
	if (task == nullptr || task->GetType() != IUnitTask::Type::FIGHTER) microUntil = -1;
}

void CCircuitUnit::ClearAct()
{
	ClearPriorityTarget(); // ClearAct covers reassignment, retreat, player control and task stop.
	CActionList::Clear();
	dgunAct = nullptr;
	travelAct = nullptr;
}

void CCircuitUnit::PushDGunAct(CDGunAction* action)
{
	PushBack(action);
	dgunAct = action;
}

void CCircuitUnit::PushTravelAct(ITravelAction* action)
{
	PushBack(action);
	travelAct = action;
}

bool CCircuitUnit::IsMoveFailed(int frame)
{
	if (frame - failFrame >= FRAMES_PER_SEC * 3) {
		moveFails = 0;
	}
	failFrame = frame;
	isStuck = ++moveFails > TASK_RETRIES * 2;
	return isStuck;
}

void CCircuitUnit::ForceUpdate(int frame)
{
	if (execFrame < 0) {
		execFrame = frame;
	}
}

bool CCircuitUnit::IsMicroBlocked() const
{
	if (microUntil < 0 || microIssuing || manager == nullptr) return false;
	return manager->GetCircuit()->GetLastFrame() < microUntil;
}

bool CCircuitUnit::IsForceUpdate(int frame)
{
	if (execFrame > 0) {
		if (execFrame <= frame) {
			execFrame = -1;
			return true;
		}
	}
	return false;
}

void CCircuitUnit::ManualFire(CEnemyInfo* target, int timeout)
{
	TRY_UNIT(manager->GetCircuit(), this,
		if (circuitDef->HasDGun()) {
			if (target->GetUnit()->IsCloaked()) {  // los-cheat related
				unit->DGunPosition(target->GetPos(), UNIT_COMMAND_OPTION_ALT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY, timeout);
			} else {
				unit->DGun(target->GetUnit(), UNIT_COMMAND_OPTION_ALT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY, timeout);
			}
		} else {
			if (circuitDef->IsPlane()) {
				CmdAirManualFire(target->GetPos(), 0, timeout);
			} else {
				AIFloat3 leadPos = target->GetPos() + target->GetVel() * FRAMES_PER_SEC * 2;
				CTerrainManager::CorrectPosition(leadPos);
				CmdMoveTo(leadPos, UNIT_COMMAND_OPTION_ALT_KEY, timeout);
				CmdManualFire(UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);  // Krow
			}
		}
	)
}

bool CCircuitUnit::IsDGunHigh() const
{
	return dgunDef->IsHighTrajectory();
}

bool CCircuitUnit::IsDisarmed(int frame)
{
	if (disarmFrame != frame) {
		disarmFrame = frame;
		isDisarmed = unit->GetRulesParamFloat("disarmed", 0) > 0.f;
	}
	return isDisarmed;
}

bool CCircuitUnit::IsWeaponReady(int frame)
{
	if (ammoFrame != frame) {
		ammoFrame = frame;
		if (circuitDef->IsPlane()) {
			isWeaponReady = unit->GetRulesParamFloat("noammo", 0) < 1.f;
		} else {
			isWeaponReady = (weapon == nullptr) ? false : weapon->GetReloadFrame() <= frame;
		}
	}
	return isWeaponReady;
}

int CCircuitUnit::GetDGunReloadFrame() const { return dgun ? dgun->GetReloadFrame() : INT_MAX; }

bool CCircuitUnit::IsDGunReady(int frame, float energy)
{
	return dgun && (dgun->GetReloadFrame() <= frame) && (dgunDef->GetCostE() <= energy)
		&& (!dgunDef->IsStockpile() || (unit->GetStockpile() > 0));
}

bool CCircuitUnit::IsShieldCharged(float percent)
{
	return shield->GetShieldPower() > circuitDef->GetMaxShield() * percent;
}

bool CCircuitUnit::IsJumpReady()
{
	return circuitDef->IsAbleToJump() && !(unit->GetRulesParamFloat("jumpReload", 1) < 1.f);
}

bool CCircuitUnit::IsJumping()
{
	return isAllowedToJump && (unit->GetRulesParamFloat("is_jumping", 0) > 0.f);
}

bool CCircuitUnit::IsInvisible()
{
	// FIXME: lua can Spring.SetUnitStealth()
	return circuitDef->IsStealth() && unit->IsCloaked();
}

float CCircuitUnit::GetDamage()
{
	float dmg = circuitDef->GetPwrDamage();
	if (dmg < 1e-3f) {
		return 0.f;
	}
	if (unit->IsParalyzed() || IsDisarmed(manager->GetCircuit()->GetLastFrame())) {
		return 0.01f;
	}
	// TODO: Mind the slow down: dps * WeaponDef->GetReload / Weapon->GetReloadTime;
	return dmg;
}

float CCircuitUnit::GetShieldPower()
{
	if (shield != nullptr) {
		return shield->GetShieldPower();
	}
	return 0.f;
}

float CCircuitUnit::GetBuildSpeed()
{
	return circuitDef->GetBuildSpeed() * unit->GetRulesParamFloat("buildpower_mult", 1.f);
}

float CCircuitUnit::GetWorkerTime()
{
	return circuitDef->GetWorkerTime() * unit->GetRulesParamFloat("buildpower_mult", 1.f);
}

float CCircuitUnit::GetDGunRange()
{
	return dgun->GetRange() * unit->GetRulesParamFloat("comm_range_mult", 1.f);
}

float CCircuitUnit::GetHealthPercent()
{
	return unit->GetHealth() / unit->GetMaxHealth() - unit->GetCaptureProgress() * 16.f;
}

/*
 * UNIT_COMMAND_OPTION_ALT_KEY - remove by commandId, otherwise - by tag
 * UNIT_COMMAND_OPTION_CONTROL_KEY - remove from factory queue
 */
void CCircuitUnit::CmdRemove(std::vector<float>&& params, short options)
{
	if (params.size()==1 && params[0]==float(CMD_WAIT) && manager != nullptr) {
		const int frame=manager->GetCircuit()->GetLastFrame();
		if (frame==waitRemovalFrame) return;
		waitRemovalFrame=frame;
	}
	SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_REMOVE, params, options);
}

// Owner 2026-11-23 (Pawn Retreat): a ground MOVE / FIGHT / PATROL goal on a cell the
// unit cannot stand on (cliff face, steep slope, too deep) moves to the nearest cell
// it can, within 160 elmo. O(1) when the goal is fine. One log line per AI per 10 s.
static AIFloat3 GroundGoal(CCircuitUnit* u, ITaskModule* manager, const AIFloat3& pos)
{
	if ((manager == nullptr) || u->GetCircuitDef()->IsAbleToFly()) return pos;
	CCircuitAI* circuit = manager->GetCircuit();
	AIFloat3 goal = pos;
	const int frame = circuit->GetLastFrame();
	const AIFloat3 here = u->GetPos(frame);
	// Owner 2026-11-27 (All That Glitters): the steep-only snap put Fatboys and Thugs on
	// standable ledges in cliff faces and on cliff-locked plateaus they could never walk
	// to; they stopped at the foot and idled. The goal now has to be on the unit's own
	// ground island (TerrainManager::SnapIslandGoal); the steep-only snap stays as the
	// fallback when the islands are unknown.
	const char* why = "";
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	if (!terrainMgr->SnapIslandGoal(u, here, goal, 480.f, why)) {
		if (why[0] != 0) return pos;  // off the unit's island and no cell of it found: unchanged
		goal = pos;
		why = "steep";
		if (!terrainMgr->SnapSteepGoal(u, here, goal, 160.f)) return pos;
	}
	static std::map<int, int> logged;
	int& last = logged[circuit->GetSkirmishAIId()];
	if (frame - last >= FRAMES_PER_SEC * 10) {
		last = frame;
		circuit->LOG("[ReachSnap] %s %i goal (%.0f, %.0f) %s, sent to (%.0f, %.0f)",
				u->GetCircuitDef()->GetDef()->GetName(), u->GetId(), pos.x, pos.z,
				(why[0] == 'i') ? "on another ground island" : "not standable", goal.x, goal.z);
	}
	return goal;
}

// Owner 2026-11-30: never queue a 3rd movement order (MAX_MOVE_WAYPOINTS). A
// non-queued order replaces the list; a SHIFT one is dropped when the unit
// already holds 2 of its own MOVE/FIGHT/PATROL (engine-internal legs aside).
bool CCircuitUnit::IsMoveCapExempt() const
{
	if (circuitDef == nullptr) return false;
	if (circuitDef->IsAbleToFly()) return true;
	if (manager == nullptr) return false;
	const auto* mt = manager->GetCircuit()->GetTerrainManager()->GetMobileTypeById(circuitDef->GetMobileId());
	return mt != nullptr && !mt->canHover && mt->maxElevation >= 0.f && mt->maxSlope > 0.8f;
}

bool CCircuitUnit::MoveQueueFull(short options) const
{
	if (!(options & UNIT_COMMAND_OPTION_SHIFT_KEY) || manager == nullptr) return false;
	if (moveCapBypass || IsMoveCapExempt()) return false;
	// Owner 2026-12-02: after a replace in this frame the engine still shows the
	// old queue (orders come back from the server later), so count what was sent.
	if (manager->GetCircuit()->GetLastFrame() == moveReplaceFrame) return movesSinceReplace >= int(MAX_MOVE_WAYPOINTS);
	return manager->GetCircuit()->GetUnitAPI()->CountMoveOrders(id) >= int(MAX_MOVE_WAYPOINTS);
}

void CCircuitUnit::NoteMoveOrder(short options)
{
	if (manager == nullptr) return;
	const int now = manager->GetCircuit()->GetLastFrame();
	if (!(options & UNIT_COMMAND_OPTION_SHIFT_KEY)) {
		moveReplaceFrame = now;
		movesSinceReplace = 1;
	} else if (now == moveReplaceFrame) {
		++movesSinceReplace;
	}
}

bool CCircuitUnit::TryBuilderRecoveryMove(int cooldown)
{
    const int frame=manager != nullptr ? manager->GetCircuit()->GetLastFrame() : -1;
    if (frame<0 || frame-builderRecoveryFrame<cooldown) return false;
    builderRecoveryFrame=frame;
    return true;
}

bool CCircuitUnit::SurfaceEscaping() const
{
	return surfaceEscapeUntil >= 0 && manager && manager->GetCircuit()->GetLastFrame() < surfaceEscapeUntil;
}

bool CCircuitUnit::SurfaceMicro() const
{
	if (!manager || !circuitDef->IsFloater() || circuitDef->IsSubmarine()) return false;
	const auto* squad = dynamic_cast<const ISquadTask*>(GetTask());
	return squad && !squad->IsDead() && squad->GetNavalCombat().localRadius > 0.f
		&& !squad->GetNavalTransit() && squad->GetCombatRetreat()
		&& manager->GetCircuit()->GetMilitaryManager()->GetSurfacePolicy().range > 0.f;
}

void CCircuitUnit::SurfaceHit(float damage, const AIFloat3& direction)
{
	if (!SurfaceMicro()) return;
	auto* circuit = manager->GetCircuit();
	const auto& policy = circuit->GetMilitaryManager()->GetSurfacePolicy();
	const int now = circuit->GetLastFrame();
	// Damage events only. Coalesce same-frame salvos; at most window+1 samples per hit hull.
	std::erase_if(surfaceHits, [now, &policy](const SurfaceHitSample& s) { return now - s.frame > policy.window; });
	if (surfaceHits.empty() || surfaceHits.back().frame != now) surfaceHits.push_back({now, 0.f});
	surfaceHits.back().damage += damage;
	float total = 0.f;
	for (const auto& s : surfaceHits) total += s.damage;
	const AIFloat3 here = GetPos(now);
	const int body = circuit->GetBattle()->WaterBody(here, false);
	// Borrow the engine's local query only while collecting IDs. Command
	// callbacks may reuse its buffer. Never count a neighbouring lake or rush.
	std::vector<int> members;
	float fleetHP = 0.f, fleetLoss = 0.f;
	for (auto* friendly : circuit->GetCallback()->GetFriendlyUnitsIn(here, policy.radius, false)) {
		auto* hull = circuit->GetTeamUnit(friendly->GetUnitId());
		if (!hull || hull->IsDead() || !hull->SurfaceMicro() || hull->Blocker()) continue;
		const auto pos = hull->GetPos(now);
		if (pos.SqDistance2D(here) > SQUARE(policy.radius)
				|| circuit->GetBattle()->WaterBody(pos, false) != body) continue;
		members.push_back(hull->GetId());
		fleetHP += hull->GetUnit()->GetMaxHealth();
		for (const auto& sample : hull->surfaceHits)
			if (now - sample.frame <= policy.window) fleetLoss += sample.damage;
	}
	if (total < unit->GetMaxHealth() * policy.damage
			&& (members.size() < 2 || fleetLoss < fleetHP * policy.fleetDamage)) return;
	float projection = policy.radius;
	const AIFloat3 danger = direction.Length2D() > 0.f
		? CTerrainManager::CorrectPosition(here, direction, projection) : here;
	bool moved = false;
	for (int member : members) {
		auto* hull = circuit->GetTeamUnit(member);
		if (!hull || hull->IsDead() || !hull->SurfaceMicro()) continue;
		const auto* squad = dynamic_cast<const ISquadTask*>(hull->GetTask());
		if (squad && hull->WithdrawSurface(danger, squad->GetNavalCombat().home)) {
			hull->surfaceHits.clear();
			moved = true;
		}
	}
	if (moved) circuit->LOG("[SEA][Surface] unseen burst hull=%i damage=%.1f fleet=%.1f/%.1f", id, total, fleetLoss, fleetHP);
}

bool CCircuitUnit::WithdrawSurface(const AIFloat3& danger, const AIFloat3& home)
{
	if (!SurfaceMicro()) return false;
	auto* circuit = manager->GetCircuit();
	const auto& policy = circuit->GetMilitaryManager()->GetSurfacePolicy();
	const int now = circuit->GetLastFrame();
	if (now < surfaceEscapeUntil) {
		if (now - plainMoveFrame < FRAMES_PER_SEC || (plainMoveGoal.SqDistance2D(danger)
				> GetPos(now).SqDistance2D(danger) && unit->GetVel().SqLength2D() > .01f)) return true;
	}
	if (IsMicroBlocked()) return false;
	const AIFloat3 here = GetPos(now);
	AIFloat3 away = here - danger;
	if (away.Length2D() < 1.f) away = home - here;
	if (away.Length2D() < 1.f) away = AIFloat3(1.f, 0.f, 0.f);
	away.Normalize2D();
	AIFloat3 best = home;
	float score = -std::numeric_limits<float>::infinity();
	// Bounded fan, only on withdrawal entry. Prefer lower threat, then distance and home.
	for (float step : {policy.radius * .5f, policy.radius * .25f}) {
		for (int k = 0; k < 8; ++k) {
			const float angle = k * .785398163f;
			const AIFloat3 dir(away.x * std::cos(angle) - away.z * std::sin(angle), 0.f,
				away.z * std::cos(angle) + away.x * std::sin(angle));
			float length = step;
			const auto p = CTerrainManager::CorrectPosition(here, dir, length);
			if (length < policy.arrival) continue;
			if (!circuit->GetTerrainManager()->CanMoveToPos(GetArea(), p)
					|| !circuit->GetTerrainManager()->IsDirectPassable(GetArea(), here, p)) continue;
			const float value = (p - danger).Length2D() - .25f * (p - home).Length2D()
				- policy.radius * circuit->GetThreatMap()->GetThreatAt(this, p);
			if (value > score) { best = p; score = value; }
		}
	}
	// Surface escapes retain the fighter seat, so RetreatTask cannot apply
	// the submarine screen hint for us. Revalidate the live anchor here too.
	if (retreatAnchor >= 0 && now < retreatWaypointUntil && geom::is_in_map(retreatWaypoint)) {
		auto* anchor = circuit->GetTeamUnit(retreatAnchor);
		if (anchor && !anchor->IsDead() && anchor->GetPos(now).SqDistance2D(retreatWaypoint) <= SQUARE(512.f)
				&& here.SqDistance2D(retreatWaypoint) > SQUARE(128.f)
				&& retreatWaypoint.SqDistance2D(danger) > here.SqDistance2D(danger)
				&& circuit->GetTerrainManager()->CanMoveToPos(GetArea(), retreatWaypoint)
				&& circuit->GetTerrainManager()->IsDirectPassable(GetArea(), here, retreatWaypoint)
				&& circuit->GetThreatMap()->GetThreatAt(this, retreatWaypoint)
					<= circuit->GetThreatMap()->GetThreatAt(this, here)) {
			best = retreatWaypoint;
		}
	}
	if (!geom::is_in_map(best) || !circuit->GetTerrainManager()->CanMoveToPos(GetArea(), best)) return false;
	if (now < surfaceEscapeUntil && best.SqDistance2D(plainMoveGoal) <= SQUARE(policy.arrival)) return true;
	CmdSetTarget(nullptr);
	plainMoveFrame = -100000;
	surfaceProgressFrame = -1;
	surfaceEscapeUntil = now + policy.regroup;
	TRY_UNIT(circuit, this,
		NoteMoveOrder(0);
		unit->MoveTo(GroundGoal(this, manager, best), 0, surfaceEscapeUntil);
		plainMoveGoal = best;
		plainMoveFrame = now;
	)
	if (plainMoveFrame != now) { surfaceEscapeUntil = -1; return false; }
	return true;
}

void CCircuitUnit::CmdMoveTo(const AIFloat3& pos, short options, int timeout)
{
	SurfaceMove(pos, options, timeout, false);
}

void CCircuitUnit::SurfaceMove(const AIFloat3& pos, short options, int timeout, bool transition)
{
	if (IsMicroBlocked()) return;
	if (SurfaceMicro()) {
		auto* circuit = manager->GetCircuit();
		const int now = circuit->GetLastFrame();
		if (now < surfaceEscapeUntil || now == plainMoveFrame) return;
		const auto& policy = circuit->GetMilitaryManager()->GetSurfacePolicy();
		const AIFloat3 here = GetPos(now);
		float x, z;
		// A promoted fleet must not finish its old DEFEND trip to the yard.
		// Only the current owner can have a valid committed leg.
		if (!transition && plainMoveFrame >= GetTaskFrame() && circuit->GetUnitAPI()->HeadMove(id, x, z)) {
			const AIFloat3 head(x, here.y, z);
			const float distance = here.SqDistance2D(head);
			if (surfaceProgressFrame < 0 || head.SqDistance2D(surfaceHead) > 1.f || distance + 1.f < surfaceDistance) {
				surfaceHead = head;
				surfaceDistance = distance;
				surfaceProgressFrame = now;
			}
			if (geom::is_in_map(head) && circuit->GetTerrainManager()->CanMoveToPos(GetArea(), head)) {
				if (pos.SqDistance2D(head) < 1.f) return;
				if (distance > SQUARE(policy.arrival) && (now - surfaceProgressFrame < 5 * FRAMES_PER_SEC
						|| unit->GetVel().SqLength2D() > 0.01f)) return;
			}
		}
		if (!transition && here.SqDistance2D(pos) < 1.f) return;
		options &= ~UNIT_COMMAND_OPTION_SHIFT_KEY;
		surfaceProgressFrame = -1;
	}
	if (MoveQueueFull(options)) return;
	assert(geom::is_in_map(pos));
    // Optional provenance for command storms outside RouteTask too. IDs only,
    // bounded by AI/unit IDs for this process; no allocation/query in normal
    // play. Sampling limits logs, never commands or threat response.
    static const bool trace=std::getenv("CIRCUIT_TRACE_MOVE")!=nullptr;
    if(trace && manager && task) {
        struct Sample { int frame=-1, count=0, logged=-30; };
        static std::map<std::pair<int,int>,Sample> samples;
        auto* circuit=manager->GetCircuit(); const int now=circuit->GetLastFrame();
        auto& sample=samples[{unit->GetSkirmishAIId(),id}];
        if(sample.frame<0 || now-sample.frame>=FRAMES_PER_SEC) {sample.frame=now;sample.count=0;}
        if(++sample.count>=6 && now-sample.logged>=FRAMES_PER_SEC) {
            sample.logged=now;
            const auto here=GetPos(now);
            const int fighter=task->GetType()==IUnitTask::Type::FIGHTER ? int(static_cast<IFighterTask*>(task)->GetFightType()) : -1;
            circuit->LOG("[MoveBurst] frame=%d unit=%d def=%s type=%d fighter=%d count=%d pos=%.1f,%.1f goal=%.1f,%.1f options=%d timeout=%d",
                now,id,circuitDef->GetDef()->GetName(),int(task->GetType()),fighter,sample.count,here.x,here.z,pos.x,pos.z,int(options),timeout);
        }
    }
	// Owner 2026-10-24: a commander gets at most one new (non-queued) MOVE per
	// second from any owner, idle or not (a STOP before the MOVE empties the
	// queue, so an idle exemption let 11-28 frame gaps through). The owner
	// re-asks on its next tick; a dropped order sends nothing.
	if (circuitDef->IsRoleComm() && !(options & UNIT_COMMAND_OPTION_SHIFT_KEY) && manager != nullptr) {
		const int now = manager->GetCircuit()->GetLastFrame();
		// +6 frames: the server records orders up to ~3 frames late, and the
		// replay showed 27-frame gaps with a bare 30-frame floor.
		if (now - commMoveFrame < FRAMES_PER_SEC + 6) return;
		commMoveFrame = now;
	} else if (!(options & UNIT_COMMAND_OPTION_SHIFT_KEY) && manager != nullptr) {
		// Owner 2026-12-12 (Supreme Isthmus lag, throttle C): 12 rez bots got ~4.5 MOVEs per frame each to one
		// point and squad members two MOVEs a second ~60 elmos apart (860 orders/s, owner 3.9 s behind). A plain
		// MOVE to within MOVE_FLOOR_RADIUS of the last one sent less than MOVE_FLOOR_FRAMES ago is dropped while
		// that order is still live (a move in the queue) or the unit went idle on it (empty queue). Another
		// order in between (an ATTACK while kiting) lets it through. Owners re-ask on their next tick.
		constexpr int MOVE_FLOOR_FRAMES = FRAMES_PER_SEC;
		constexpr float MOVE_FLOOR_RADIUS = 64.f;
		auto* circuit = manager->GetCircuit();
		const int now = circuit->GetLastFrame();
		if (now - plainMoveFrame < MOVE_FLOOR_FRAMES && pos.SqDistance2D(plainMoveGoal) < SQUARE(MOVE_FLOOR_RADIUS)) {
			auto* api = circuit->GetUnitAPI();
			if (now == plainMoveFrame || api->CountMoveOrders(id) > 0 || api->GetCMDQueueSize(id) == 0) {
				struct Dropped { int count = 0, logged = -100000; };
				static std::map<int, Dropped> dropped;  // by skirmish AI id
				Dropped& d = dropped[circuit->GetSkirmishAIId()];
				++d.count;
				if (now - d.logged >= 60 * FRAMES_PER_SEC) {
					circuit->LOG("[MoveFloor] frame=%d dropped %d repeat MOVE(s) since the last report (last: unit=%d def=%s)",
						now, d.count, id, circuitDef->GetDef()->GetName());
					d.count = 0; d.logged = now;
				}
				return;
			}
		}
		plainMoveFrame = now;
		plainMoveGoal = pos;
	}
	NoteMoveOrder(options);
	unit->MoveTo(GroundGoal(this, manager, pos), options, timeout);
//	unit->ExecuteCustomCommand(CMD_RAW_MOVE, {pos.x, pos.y, pos.z}, options, timeout);
}

void CCircuitUnit::CmdJumpTo(const AIFloat3& pos, short options, int timeout)
{
//	assert(geom::is_in_map(pos));
//	unit->ExecuteCustomCommand(CMD_JUMP, {pos.x, pos.y, pos.z}, options, timeout);
}

void CCircuitUnit::CmdFightTo(const AIFloat3& pos, short options, int timeout)
{
	if (SurfaceMicro()) { CmdMoveTo(pos, options, timeout); return; }
	if (IsMicroBlocked()) return;
	if (MoveQueueFull(options)) return;
	assert(geom::is_in_map(pos));
	NoteMoveOrder(options);
	unit->Fight(GroundGoal(this, manager, pos), options, timeout);
}

void CCircuitUnit::CmdPatrolTo(const AIFloat3& pos, short options, int timeout)
{
	if (IsMicroBlocked()) return;
	if (MoveQueueFull(options)) return;
	assert(geom::is_in_map(pos));
	NoteMoveOrder(options);
	unit->PatrolTo(GroundGoal(this, manager, pos), options, timeout);
}

void CCircuitUnit::CmdStationaryGroundTarget(const AIFloat3& pos)
{
    assert(geom::is_in_map(pos));
    float params[] = {pos.x, pos.y, pos.z};
    // BAR's coordinate priority target aims the weapon without an ATTACK move.
    SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_SET_TARGET, params);
}

void CCircuitUnit::CmdAttackGround(const AIFloat3& pos, short options, int timeout)
{
	if (SurfaceMicro()) return;
	if (IsMicroBlocked()) return;
	assert(geom::is_in_map(pos));
	float params[] = {pos.x, pos.y, pos.z};
	SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_ATTACK_GROUND, params, options, timeout);
}

void CCircuitUnit::CmdWantedSpeed(float speed)
{
//	unit->SetWantedMaxSpeed(speed / FRAMES_PER_SEC, true);
//	unit->SetWantedMaxSpeed(0.5f, true);
//	unit->ExecuteCustomCommand(CMD_WANTED_SPEED, {speed});
}

void CCircuitUnit::CmdStop(short options, int timeout)
{
	if (SurfaceEscaping()) return;
	if (IsMicroBlocked()) return;
	unit->Stop(options, timeout);
	priorityTarget = -1; // BAR STOP cancels the priority list; allow a new intent.
	taskTarget = -1;
	taskGround = false;  // D-511: so is a ground target
	if (commanderTarget >= 0) {  // D-352: STOP must not end a commander lock
		float params[] = {float(commanderTarget)};
		SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_SET_TARGET, params);
	}
}

void CCircuitUnit::CmdPriorityTarget(int enemyId)
{
    if (enemyId == priorityTarget || enemyId < 0) return;
    ClearPriorityTarget();
    SendTaskTarget(enemyId);
    priorityTarget = enemyId;
}

namespace {
bool IsNavalCombatUnit(const CCircuitDef* def);
}

void CCircuitUnit::CmdSetTarget(CEnemyInfo* enemy)
{
	if (enemy && SurfaceEscaping()) return;
    // Standoff-capable units opt into BAR SET_TARGET as their firing order.
    // Their movement remains independently steerable, unlike a queued ATTACK.
    if (circuitDef->GetTargetMinCost() <= 0.f && circuitDef->GetStandoff() <= 0.f
            && !IsNavalCombatUnit(circuitDef)) return;
    const int next = enemy != nullptr && !enemy->IsHidden() && enemy->IsInRadarOrLOS() ? enemy->GetId() : -1;
    if (next == priorityTarget) return;
    ClearPriorityTarget();
    if (next < 0) return;
    // Unlike queued ATTACK, BAR priority fire also applies during the preceding
    // MOVE. OPEN fire is retained so incompatible mounts (dedicated AA) keep
    // choosing their own targets. Never enable the old global stub for all units.
    SendTaskTarget(next);
    priorityTarget = next;
    static const bool trace=std::getenv("CIRCUIT_TRACE_SEA_TARGET")!=nullptr;
    if (trace && IsNavalCombatUnit(circuitDef) && manager != nullptr) {
        manager->GetCircuit()->LOG("[SEA][Target] unit=%i def=%s target=%i range=%.0f standoff=%.2f",
            id, circuitDef->GetDef()->GetName(), next, circuitDef->GetMaxRange(),
            circuitDef->GetStandoff());
    }
}

void CCircuitUnit::ClearPriorityTarget()
{
    if (priorityTarget < 0) return;
    if (!isDead && manager != nullptr) {
        TRY_UNIT(manager->GetCircuit(), this,
            CancelTaskTarget(priorityTarget);
        )
    }
    priorityTarget = -1;
}

void CCircuitUnit::SendTaskTarget(int targetId)
{
    taskTarget = targetId;
    if (commanderTarget >= 0) return;  // restored when the commander lock ends
    float params[] = {float(targetId)};
    SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_SET_TARGET, params);
}

void CCircuitUnit::SendTaskGroundTarget(const AIFloat3& pos)
{
    taskGround = true; taskGroundPos = pos;
    if (commanderTarget >= 0) return;  // restored when the commander lock ends
    float params[] = {pos.x, pos.y, pos.z};
    SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_SET_TARGET, params);
}

void CCircuitUnit::CancelTaskGroundTarget()
{
    if (!taskGround) return;
    taskGround = false;
    if (commanderTarget >= 0) return;
    // BAR cancels a ground target by its position (within its cancel distance).
    float params[] = {taskGroundPos.x, taskGroundPos.y, taskGroundPos.z};
    SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_CANCEL_TARGET, params);
}

void CCircuitUnit::CancelTaskTarget(int targetId)
{
    if (taskTarget == targetId) taskTarget = -1;
    if (commanderTarget >= 0) return;  // BAR's list holds only the commander
    float params[] = {float(targetId)};
    SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_CANCEL_TARGET, params);
}

bool CCircuitUnit::IsCommanderLocked(const CEnemyInfo* enemy) const
{
    return commanderTarget >= 0 && (enemy == nullptr || enemy->GetId() != commanderTarget);
}

void CCircuitUnit::SetCommanderTarget(int commId, int frame)
{
    if (commId < 0) {
        if (commanderTarget < 0) return;
        float params[] = {float(commanderTarget)};
        SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_CANCEL_TARGET, params);
        commanderTarget = -1;
        if (taskTarget >= 0) SendTaskTarget(taskTarget);
        else if (taskGround) SendTaskGroundTarget(taskGroundPos);  // D-511
        return;
    }
    // BAR keeps the list across MOVE/FIGHT; STOP is repaired in CmdStop. The
    // slow resend covers orders from elsewhere (player, gadgets).
    if (commId == commanderTarget && frame < commanderFrame + FRAMES_PER_SEC * 3) return;
    const bool acquired = commId != commanderTarget;
    commanderTarget = commId;
    commanderFrame = frame;
    // Without SHIFT this replaces the list, so the commander is the first entry.
    float params[] = {float(commId)};
    SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_UNIT_SET_TARGET, params);
    // An explicit ATTACK on another unit outranks SET_TARGET in BAR's gadget.
    // Drop it: the move/fight that follows it in the queue carries on.
    if (acquired && command != nullptr && command->GetId() == CMD_ATTACK_GROUND) {
        CmdRemove({CMD_ATTACK_GROUND}, UNIT_COMMAND_OPTION_ALT_KEY);
    }
}

void CCircuitUnit::CmdCloak(bool state, bool force)
{
	if (RepeatState(sentCloak, sentCloakFrame, state ? 1 : 0) && !force) return;
	float params[] = {state ? 1.f : 0.f};
	SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_WANT_CLOAK, params);  // personal
//	unit->ExecuteCustomCommand(CMD_CLOAK_SHIELD, {state ? 1.f : 0.f});  // area
//	unit->Cloak(state);
}

void CCircuitUnit::CmdFireAtRadar(bool state)
{
//	unit->ExecuteCustomCommand(CMD_DONT_FIRE_AT_RADAR, {state ? 0.f : 1.f});
}

void CCircuitUnit::CmdFindPad(int timeout)
{
//	unit->ExecuteCustomCommand(CMD_FIND_PAD, {}, 0, timeout);
	SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_LAND_AT_AIRBASE, {}, 0, timeout);
}

void CCircuitUnit::CmdManualFire(short options, int timeout)
{
//	unit->ExecuteCustomCommand(CMD_ONECLICK_WEAPON, {}, options, timeout);
}

void CCircuitUnit::CmdAirManualFire(const AIFloat3& pos, short options, int timeout)
{
//	unit->ExecuteCustomCommand(CMD_AIR_MANUALFIRE, {pos.x, pos.y, pos.z}, options, timeout);
}

void CCircuitUnit::CmdPriority(float value)
{
//	unit->ExecuteCustomCommand(CMD_PRIORITY, {value});
}

void CCircuitUnit::CmdMiscPriority(float value)
{
//	unit->ExecuteCustomCommand(CMD_MISC_PRIORITY, {value});
}

void CCircuitUnit::CmdAirStrafe(float value)
{
//	unit->ExecuteCustomCommand(CMD_AIR_STRAFE, {value});
}

void CCircuitUnit::CmdBARPriority(float value)
{
	requestedPriority = value;
	if (buildPriorityOverride >= 0) value = float(buildPriorityOverride);
	if (priority == value) {
		return;
	}
	priority = value;
	float params[] = {value};
	SendCustomCommand(unit->GetSkirmishAIId(), id, CMD_BAR_PRIORITY, params);
}

void CCircuitUnit::SetBuildPriorityOverride(int value)
{
	// Opt-in script policy, -1 restores native task decisions. Keep the last
	// native request so ending an override restores it immediately. The existing
	// effective-value cache suppresses duplicate synchronized commands, including
	// native re-evaluation while an override holds. Default units are unchanged.
	if (value < -1 || value > 1 || value == buildPriorityOverride) return;
	buildPriorityOverride = value;
	IUnitTask* currentTask = GetTask();
	if (value < 0 && currentTask != nullptr && (currentTask->IsExternalControlled()
	    || currentTask->GetType() == IUnitTask::Type::PLAYER)) {
		// Manual ownership may already have changed the game's priority. Drop
		// our cached belief without overwriting the player's setting on release.
		priority = -1.f;
		return;
	}
	CmdBARPriority(requestedPriority >= 0 ? requestedPriority : 1.f);
}

void CCircuitUnit::CmdTerraform(std::vector<float>&& params)
{
//	unit->ExecuteCustomCommand(CMD_TERRAFORM_INTERNAL, params);
}

void CCircuitUnit::CmdSelfD(bool state)
{
	if (isSelfD != state) {
		unit->SelfDestruct();
		isSelfD = state;
	}
}

void CCircuitUnit::CmdWait(bool state)
{
	// WAIT is a toggle. The engine command echo can arrive after the next AI
	// caller in this frame, so consult the last intent only within that frame.
	// Later frames continue to reconcile against the live command queue.
	const int frame=manager != nullptr ? manager->GetCircuit()->GetLastFrame() : -1;
	if (frame>=0 && frame==waitCommandFrame && state==waitCommandState) return;
	waitCommandFrame=frame;
	waitCommandState=state;
	if (state != (command->GetId() == CMD_WAIT)) {
		if (state) waitRemovalFrame=-100000;
		unit->Wait();
	}
}

void CCircuitUnit::RemoveWait()
{
    CCircuitAI* circuit=manager != nullptr ? manager->GetCircuit() : nullptr;
    if (circuit==nullptr) return;
    if (circuit->GetUnitAPI()->HasQueuedCommand(id, CMD_WAIT))
        CmdRemove({CMD_WAIT}, UNIT_COMMAND_OPTION_ALT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
}

bool CCircuitUnit::IsWaiting() const
{
	return command->GetId() == CMD_WAIT;
}

void CCircuitUnit::CmdLoadUnits(const std::vector<CCircuitUnit*>& cargo, short options, int timeout)
{
	std::vector<springai::Unit*> ids;
	ids.reserve(cargo.size());
	for (CCircuitUnit* u : cargo) {
		if (u != nullptr) {
			ids.push_back(u->GetUnit());
		}
	}
	if (ids.empty()) {
		return;
	}
	unit->LoadUnits(ids, options, timeout);
	taskState = ETaskState::EXECUTE;
}

void CCircuitUnit::CmdLoadUnitsInArea(const AIFloat3& pos, float radius, short options, int timeout)
{
	unit->LoadUnitsInArea(pos, radius, options, timeout);
	taskState = ETaskState::EXECUTE;
}

void CCircuitUnit::CmdUnloadUnit(const AIFloat3& pos, CCircuitUnit* cargo, short options, int timeout)
{
	if (cargo == nullptr) {
		return;
	}
	unit->Unload(pos, cargo->GetUnit(), options, timeout);
	taskState = ETaskState::EXECUTE;
}

void CCircuitUnit::CmdUnloadUnitsInArea(const AIFloat3& pos, float radius, short options, int timeout)
{
	unit->UnloadUnitsInArea(pos, radius, options, timeout);
	taskState = ETaskState::EXECUTE;
}

void CCircuitUnit::CmdRepair(CAllyUnit* target, short options, int timeout)
{
	unit->Repair(target->GetUnit(), options, timeout);
	taskState = ETaskState::EXECUTE;
}

void CCircuitUnit::CmdBuild(CCircuitDef* buildDef, const AIFloat3& buildPos, int facing, short options, int timeout)
{
	// Role policy closes this gate before stopping a retired factory. A task
	// selected before that transition must not restart it on a later idle event.
	if (!productionEnabled) return;
	unit->Build(buildDef->GetDef(), buildPos, facing, options, timeout);
	taskState = ETaskState::EXECUTE;
}

void CCircuitUnit::CmdReclaimEnemy(CEnemyInfo* enemy, short options, int timeout)
{
	unit->ReclaimUnit(enemy->GetUnit(), options, timeout);
}

void CCircuitUnit::CmdReclaimUnit(CAllyUnit* toReclaim, short options, int timeout)
{
	unit->ReclaimUnit(toReclaim->GetUnit(), options, timeout);
	taskState = ETaskState::EXECUTE;
}

void CCircuitUnit::CmdReclaimInArea(const AIFloat3& pos, float radius, short options, int timeout)
{
	unit->ReclaimInArea(pos, radius, options, timeout);
}

void CCircuitUnit::CmdResurrectInArea(const AIFloat3& pos, float radius, short options, int timeout)
{
	unit->ResurrectInArea(pos, radius, options, timeout);
}

void CCircuitUnit::CmdRestoreArea(const AIFloat3& pos, float radius, short options, int timeout)
{
	unit->RestoreArea(pos, radius, options, timeout);
}

bool CCircuitUnit::RepeatState(int& sent, int& sentFrame, int value)
{
	// True when this exact value was sent within the last 10 s: skip it. A
	// value we never sent (including the engine's default) always goes out.
	static constexpr int STATE_RESEND_FRAMES = FRAMES_PER_SEC * 10;
	if (manager == nullptr) return false;
	const int frame = manager->GetCircuit()->GetLastFrame();
	if (sent == value && frame - sentFrame < STATE_RESEND_FRAMES) return true;
	sent = value; sentFrame = frame;
	return false;
}

void CCircuitUnit::CmdSetFireState(CCircuitDef::FireT state)
{
    if (IsSlowMissileLauncher(circuitDef->GetDef()->GetName())) state = CCircuitDef::FireType::HOLD;
    // Owner 2026-11-23: an always-open-fire def is never put on hold or return fire by any task
    // (spam hold, retreat, artillery/anti-heavy tasks, mass mode, scripts): it stays at fire at will.
    if (circuitDef->IsAlwaysOpenFire() && state < CCircuitDef::FireType::OPEN) state = CCircuitDef::FireType::OPEN;
    requestedFire=state;
	// A def whose profile fire state is fire-at-neutral (3: FRONT T1, T2 direct
	// fire, SEA/TACTICAL T1) keeps it whenever a task opens fire, so walls stay
	// a lowest-priority engine target during micro; requestedFire stays OPEN.
	if ((state == CCircuitDef::FireType::OPEN) && (circuitDef->GetFireState() == CCircuitDef::FireType::NEUTRAL)) {
		state = CCircuitDef::FireType::NEUTRAL;
	}
	if (RepeatState(sentFire, sentFireFrame, state)) return;
	unit->SetFireState(state);
}

void CCircuitUnit::TrySetFireState(CCircuitDef::FireT state)
{
	assert(manager != nullptr);
	TRY_UNIT(manager->GetCircuit(), this,
		CmdSetFireState(state);
	)
}

void CCircuitUnit::CmdSetMoveState(CCircuitDef::MoveT state)
{
    requestedMove=state;
	if (RepeatState(sentMove, sentMoveFrame, state)) return;
	unit->SetMoveState(state);
}

void CCircuitUnit::TrySetMoveState(CCircuitDef::MoveT state)
{
	assert(manager != nullptr);
	TRY_UNIT(manager->GetCircuit(), this,
		CmdSetMoveState(state);
	)
}

namespace {

bool IsNavalCombatUnit(const CCircuitDef* def)
{
	return def != nullptr && (def->IsFloater() || def->IsSurfer() || def->IsSubmarine());
}

bool IsNavalStandoffUnit(const CCircuitDef* def)
{
	return def != nullptr && def->GetStandoff() > 0.f
			&& (def->IsFloater() || def->IsSurfer());
}

struct SNavalTargetCheck {
	const char* rejection = "eligible";
	bool rangeEvaluated = false;
};

bool CanSetNavalTarget(const CCircuitAI* circuit, const CCircuitDef* own,
		const CEnemyInfo* enemy, float& range, SNavalTargetCheck* diagnostic = nullptr)
{
	const auto reject = [diagnostic](const char* reason) {
		if (diagnostic != nullptr) diagnostic->rejection = reason;
		return false;
	};
	if (enemy == nullptr) return reject("missing contact");
	if (enemy->IsHidden()) return reject("hidden contact");
	if (!enemy->IsInRadarOrLOS()) return reject("not in legal radar or LOS");
	CCircuitDef* targetDef = enemy->GetCircuitDef();
	if (targetDef == nullptr) return reject("unidentified target definition");
	const AIFloat3& pos = enemy->GetPos();
	const float elevation = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
	if (targetDef->IsAbleToFly()) {
		if (!own->HasSurfToAir()) return reject("hull has no surface-to-air weapon");
		range = own->GetMaxRange(CCircuitDef::RangeType::AIR);
	} else if (targetDef->IsInWater(elevation, pos.y)) {
		if (!own->HasSurfToWater()) return reject("hull has no surface-to-water weapon");
		range = own->GetMaxRange(CCircuitDef::RangeType::WATER);
	} else {
		if (!own->HasSurfToLand()) return reject("hull has no surface-to-land weapon");
		range = own->GetMaxRange(CCircuitDef::RangeType::LAND);
	}
	if (diagnostic != nullptr) diagnostic->rangeEvaluated = true;
	if (!(range > 0.f)) return reject("non-positive or invalid weapon range");
	if ((targetDef->GetCategory() & own->GetTargetCategory()) == 0) return reject("excluded by weapon target category");
	if ((targetDef->GetCategory() & own->GetNoChaseCategory()) != 0) return reject("excluded by no-chase category");
	return true;
}

// Owner 2026-12-16 naval static rule: one armed enemy static near this hull, its true reach at the
// hull and the hull's true reach at it. Built per DriveNavalStandoff call into a reused buffer.
struct SNavalStaticSeen {
	CEnemyInfo* enemy = nullptr;
	float own = 0.f;     // the hull's true reach at it (0: cannot hit it)
	float reach = 0.f;   // its true reach at the hull
	bool outranges = false;
};

} // namespace

bool IsNavalStandoffDef(const CCircuitDef* def)
{
	return IsNavalStandoffUnit(def);
}

bool NavalStaticReaches(CCircuitAI* circuit, const CCircuitDef* own, const AIFloat3& from,
	const CEnemyInfo* enemy, bool seaOnly, float& ownReach, float& staticReach)
{
	ownReach = 0.f;
	staticReach = 0.f;
	if ((circuit == nullptr) || (own == nullptr) || (enemy == nullptr) || enemy->IsHidden()) return false;
	const CCircuitDef* edef = enemy->GetCircuitDef();
	// A frame cannot shoot yet: it is a target like any other until it is finished.
	if ((edef == nullptr) || edef->IsMobile() || !enemy->IsAttacker() || enemy->IsBeingBuilt()) return false;
	const AIFloat3& at = enemy->GetPos();
	const float elevation = circuit->GetMap()->GetElevationAt(at.x, at.z);
	const bool inWater = elevation < 0.f;
	if (seaOnly && !inWater) return false;
	const CBattleAnalysis* battle = circuit->GetBattle();
	// on or over water a weapon stands, and aims, at the surface (CBattleAnalysis::EffectiveRange)
	const float fromY = (battle != nullptr) ? std::max(0.f, battle->Height(from)) : 0.f;
	const float atY = std::max(0.f, elevation);
	// GhostReach2D: only damaging weapons whose target category takes the other def, each at its
	// engine reach for this height difference (cached per def; util/WeaponReach.h).
	staticReach = GhostReach2D(circuit, edef, own, atY, fromY);
	if (!(staticReach > 0.f)) return false;   // it cannot hit this hull (anti-air, anti-sub only)
	// A torpedo (not a land weapon) still hits a static floating in water; on land only a
	// surface-to-land weapon does.
	if (inWater || own->HasSurfToLand()) {
		ownReach = GhostReach2D(circuit, own, edef, fromY, atY);
	}
	return true;
}

// Every armed enemy static that can hit a hull of `def` at `here`, and the keep-out circles
// (reach + margin) of all but exceptId. One O(enemy infos) pass; GhostReach2D is cached per def.
static void CollectNavalStatics(CCircuitAI* circuit, const CCircuitDef* def, const AIFloat3& here,
	const naval_static::SPolicy& policy, int exceptId,
	std::vector<SNavalStaticSeen>& statics, std::vector<naval_static::SCircle>& circles)
{
	statics.clear();
	circles.clear();
	if (!policy.enabled) return;
	for (const auto& kv : circuit->GetEnemyInfos()) {
		CEnemyInfo* enemy = kv.second;
		SNavalStaticSeen seen;
		if (!NavalStaticReaches(circuit, def, here, enemy, policy.seaOnly, seen.own, seen.reach)) continue;
		seen.enemy = enemy;
		seen.outranges = naval_static::Outranges(seen.own, seen.reach, policy);
		statics.push_back(seen);
		if (enemy->GetId() == exceptId) continue;
		naval_static::SCircle circle;
		circle.x = enemy->GetPos().x; circle.z = enemy->GetPos().z;
		circle.r = seen.reach + policy.keepOutMargin;
		circles.push_back(circle);
	}
}

void CCircuitUnit::NavalPackGather(CEnemyInfo* threat, float ring, int timeout)
{
	// ArtySnipeStep's hold ring: on the line from the threat to the hull, `ring` out; the leg bends
	// round every static's reach (the threat's too). The MOVE is given again only when the spot moves
	// more than 64 elmos or after 8 s (the artillery's orderUntil), so a held wave sends no churn.
	if ((threat == nullptr) || (manager == nullptr) || IsMicroBlocked()) return;
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	const AIFloat3 here = GetPos(frame);
	const AIFloat3& at = threat->GetPos();
	AIFloat3 dir = here - at;
	dir.y = 0.f;
	if (dir.Length2D() > 1.f) dir.Normalize2D(); else dir = AIFloat3(1.f, 0.f, 0.f);
	AIFloat3 goal(at.x + dir.x * ring, here.y, at.z + dir.z * ring);
	CTerrainManager::CorrectPosition(goal);
	static std::vector<SNavalStaticSeen> statics;   // main thread only
	static std::vector<naval_static::SCircle> circles;
	const naval_static::SPolicy& policy = circuit->GetMilitaryManager()->GetNavalStaticPolicy();
	CollectNavalStatics(circuit, circuitDef, here, policy, -1, statics, circles);
	if (!circles.empty() && naval_static::KeepOut(here.x, here.z, goal.x, goal.z, circles.data(), circles.size())) {
		CTerrainManager::CorrectPosition(goal);
	}
	if (here.SqDistance2D(goal) <= SQUARE(32.f)) goal = here;
	if ((frame < navalGatherUntil) && (navalGatherGoal.SqDistance2D(goal) <= SQUARE(64.f))) return;
	navalGatherGoal = goal;
	navalGatherUntil = frame + FRAMES_PER_SEC * 8;
	TRY_UNIT(circuit, this,
		CmdSetMoveState(CCircuitDef::MoveType::HOLD_POS);
		CmdSetFireState(CCircuitDef::FireType::OPEN);
		if ((goal.SqDistance2D(here) > 1.f) && circuit->GetTerrainManager()->CanMoveToPos(GetArea(), goal)) {
			CmdMoveTo(goal, 0, timeout);
		} else {
			CmdMoveTo(here, 0, timeout);   // holds without STOP clearing SET_TARGET
		}
	)
}

void CCircuitUnit::NavalPackAttack(CEnemyInfo* threat, int timeout)
{
	if (SurfaceMicro()) {
		if (threat && !IsMicroBlocked()) {
			CmdSetTarget(threat);
			if (!KeepWeaponRange(threat, timeout)) CmdMoveTo(threat->GetPos(), 0, timeout);
		}
		return;
	}
	// The synced release (ArtySnipeStep): one attack command, attack only (right mouse key), the engine
	// sails to its own range; a ghost gets ground fire on its last seen spot.
	if ((threat == nullptr) || (manager == nullptr) || IsMicroBlocked()) return;
	CCircuitAI* circuit = manager->GetCircuit();
	navalGatherUntil = -1;
	TRY_UNIT(circuit, this,
		CmdSetFireState(CCircuitDef::FireType::OPEN);
		const short opts = UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY;
		if (threat->IsInRadarOrLOS() && (threat->GetUnit() != nullptr)) {
			unit->Attack(threat->GetUnit(), opts, timeout);
		} else {
			CmdAttackGround(threat->GetPos(), opts, timeout);
		}
	)
}

bool CCircuitUnit::KeepWeaponRange(CEnemyInfo* enemy, int timeout, bool setTarget,
	const AIFloat3* formationAnchor, float formationAcross, float formationBehind,
	float formationLegLength, float rangeOverride, float standoffOverride,
	const naval_static::SCircle* keepOut, std::size_t keepOutCount)
{
	if (IsMicroBlocked()) return true;
	if (circuitDef->GetStandoff() <= 0.f || enemy == nullptr || enemy->IsHidden()
			|| !enemy->IsInRadarOrLOS()) return false;
	CCircuitAI* circuit = manager->GetCircuit();
	const AIFloat3 here = GetPos(circuit->GetLastFrame());
	const AIFloat3 there = enemy->GetPos();
	AIFloat3 away = here - there;
	const float distance = away.Length2D();
	float weaponRange = circuitDef->GetMaxRange();
	if (IsNavalStandoffUnit(circuitDef)) {
		float navalRange = 0.f;
		if (CanSetNavalTarget(circuit, circuitDef, enemy, navalRange)) weaponRange = navalRange;
	}
	// Owner 2026-12-16: a static this hull outranges is engaged from standoffOverride x its true reach.
	if (rangeOverride > 0.f) weaponRange = rangeOverride;
	const float maximumRange = weaponRange;
	if (SurfaceMicro()) {
		formationAnchor = nullptr;
		weaponRange *= circuit->GetMilitaryManager()->GetSurfacePolicy().range;
	} else weaponRange *= (standoffOverride > 0.f) ? standoffOverride : circuitDef->GetStandoff();
	// Conservative 3D range for direct-fire weapons on cliffs; never replace
	// the weapon's reach with this unit's (possibly shorter) sight radius.
	const float desired = std::sqrt(std::max(0.f, weaponRange * weaponRange - away.y * away.y));
	if (desired < SQUARE_SIZE * 4) return false;
	if (distance > 1.f) away.Normalize2D();
	else away = AIFloat3(1.f, 0.f, 0.f);
	const float tolerance = std::max(16.f, desired * 0.05f);
	AIFloat3 direction = away;
	if (formationAnchor != nullptr) {
		direction = *formationAnchor - there;
		const float anchorLength = direction.Length2D();
		if (anchorLength > 1.f) direction.Normalize2D();
		else direction = away;
	}
	AIFloat3 goal(there.x + direction.x * desired, here.y,
		there.z + direction.z * desired);
	if (formationAnchor != nullptr) {
		goal.x += -direction.z * formationAcross + direction.x * formationBehind;
		goal.z += direction.x * formationAcross + direction.z * formationBehind;
		const AIFloat3 fromTarget = goal - there;
		const float formationDistance = fromTarget.Length2D();
		const float rangeLimit = maximumRange * 0.98f;
		if (formationDistance > rangeLimit && rangeLimit > 1.f) {
			AIFloat3 radial = fromTarget;
			radial.Normalize2D();
			goal.x = there.x + radial.x * rangeLimit;
			goal.z = there.z + radial.z * rangeLimit;
		}
	}
	if (formationAnchor != nullptr && formationLegLength > 0.f) {
		const AIFloat3 remaining = goal - here;
		const float step = naval_formation::AdvanceFraction(
			remaining.Length2D(), formationLegLength);
		if (step < 1.f) goal = here + remaining * step;
	}
	CTerrainManager::CorrectPosition(goal);
	// Owner 2026-12-16 naval static rule: the leg never enters the reach of an enemy static this hull
	// may not engage there (outranged, no pack); inside one, it steps straight out. O(passes x circles).
	if ((keepOut != nullptr) && (keepOutCount > 0)
		&& naval_static::KeepOut(here.x, here.z, goal.x, goal.z, keepOut, keepOutCount)) {
		CTerrainManager::CorrectPosition(goal);
	}
	// Owner 2026-12-16 (Rock Jungle AI 11 Arquebus 2810 perched at max range on targets terrain blocked):
	// a flat-trajectory gun's range ring spot must have a clear straight shot within 98% of its true,
	// height-aware reach; else the nearest such stand within 600 elmos (CBattleAnalysis::FindShotStand),
	// else no range keeping on this target (the caller resumes its route or picks another).
	if ((formationAnchor == nullptr) && !IsNavalStandoffUnit(circuitDef)) {
		CBattleAnalysis* battle = circuit->GetBattle();
		if ((battle != nullptr) && battle->IsFlatShot(circuitDef)) {
			CCircuitDef* edef = enemy->GetCircuitDef();
			const float aim = (edef != nullptr) ? edef->GetHeight() * .5f : 16.f;
			const bool hereClear = battle->CanHitFrom(circuitDef, here, there, aim, 0.98f);
			if (!hereClear && !battle->CanHitFrom(circuitDef, goal, there, aim, 0.98f)) {
				AIFloat3 stand;
				if (!battle->FindShotStand(circuitDef, GetArea(), here, there, aim, 0.98f, 600.f, stand)) {
					if (lineBlockLog + FRAMES_PER_SEC * 10 <= circuit->GetLastFrame()) {
						lineBlockLog = circuit->GetLastFrame();
						circuit->LOG("RANGE: %s(%i) no clear shot at %i from %.0f,%.0f or a stand within 600: not held",
							circuitDef->GetDef()->GetName(), GetId(), enemy->GetId(), here.x, here.z);
					}
					return false;
				}
				goal = stand;
			} else if (hereClear && here.SqDistance2D(goal) > SQUARE(tolerance)
					&& !battle->CanHitFrom(circuitDef, goal, there, aim, 0.98f)) {
				goal = here;   // it can shoot from where it stands, the ring spot cannot: stay
			}
		}
	}
	goal.y = circuit->GetMap()->GetElevationAt(goal.x, goal.z);
	bool transition = false;
	if (SurfaceMicro() && !SurfaceEscaping()) {
		const int now = circuit->GetLastFrame();
		const bool close = distance < desired - tolerance;
		transition = now - surfaceContactFrame > 3 * FRAMES_PER_SEC || (close && !surfaceKiting);
		if (close || distance >= desired) surfaceKiting = close;
		surfaceContactFrame = now;
	}
	TRY_UNIT(circuit, this,
		CmdSetMoveState(CCircuitDef::MoveType::HOLD_POS);
		CmdSetFireState(CCircuitDef::FireType::OPEN);
		if (here.SqDistance2D(goal) > tolerance * tolerance) {
			CTerrainManager* terrainMgr=circuit->GetTerrainManager();
			if (terrainMgr->CanMoveToPos(GetArea(), goal)
				&& (formationAnchor == nullptr
					|| terrainMgr->IsDirectPassable(GetArea(),here,goal))) {
				SurfaceMove(goal, 0, timeout, transition);
			} else {
				// MOVE to the current position holds a naval hull without
				// STOP clearing its persistent SET_TARGET list.
				if (IsNavalStandoffUnit(circuitDef)) CmdMoveTo(here, 0, timeout);
				else CmdStop();
			}
		} else if (command->GetId() != CMD_STOP) {
			if (IsNavalStandoffUnit(circuitDef)) SurfaceMove(here, 0, timeout, transition);
			else CmdStop();
		}
	)
	// CmdStop clears BAR's priority list. Reassert the task target after the
	// movement decision so firing continues while moving or holding the ring.
	if (setTarget) CmdSetTarget(enemy);
	// Fire-at-will while holding/moving backwards. No queued fight or attack
	// order may chase a departing enemy and erase the range advantage.
	return true;
}

bool CCircuitUnit::DriveNavalStandoff(CEnemyInfo* fallback, int timeout, SSeaDecision* diagnostic,
	const AIFloat3* formationAnchor, float formationAcross, float formationBehind,
	float formationLegLength, int packStatic)
{
	if (!IsNavalStandoffUnit(circuitDef) || manager == nullptr) {
		if (diagnostic != nullptr) {
			diagnostic->microCandidates.emplace_back();
			SSeaCandidate& row = diagnostic->microCandidates.back();
			row.ownHull = GetId(); row.phase = "hull outcome";
			row.x = -1.f; row.z = -1.f;
			row.reason = "hull has no naval standoff mechanism or manager";
		}
		return false;
	}
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	const AIFloat3 here = GetPos(frame);
	CEnemyInfo* selected = nullptr;
	float selectedRange = 0.f;
	auto record = [this, diagnostic](CEnemyInfo* enemy, float range, bool rangeEvaluated, const char* phase, const char* reason) {
		if (diagnostic == nullptr) return;
		diagnostic->microCandidates.emplace_back();
		SSeaCandidate& row = diagnostic->microCandidates.back();
		row.ownHull = GetId(); row.phase = phase; row.reason = reason;
		row.weaponRange = range; row.rangeEvaluated = rangeEvaluated;
		row.x = -1.f; row.z = -1.f;
		if (enemy != nullptr) {
			row.id = enemy->GetId();
			const CCircuitDef* targetDef = enemy->GetCircuitDef();
			row.cost = targetDef != nullptr ? targetDef->GetCostM() : enemy->GetCost();
			row.x = enemy->GetPos().x; row.z = enemy->GetPos().z;
			row.observedFrame = enemy->GetData()->GetLastSeen();
		}
	};

	// Owner 2026-12-16 (Deeploria Fields, AI 11 Argonauts sailed into Urchin reach): every armed enemy
	// static that can hit this hull (in water unless seaOnly is off), seen or a ghost. One that this
	// hull does not outrange is never its target and its reach + margin is a keep-out circle, unless
	// it is the task's pack target (packStatic: >= packShips outranged hulls attack it at once).
	// One that it outranges is engaged from standoff x the hull's true reach, and its ghost gets
	// ghostVolleys volleys. Cost: one O(enemy infos) pass per call, like the scans below, with
	// GhostReach2D cached per def; the buffers are reused, no allocation once grown.
	const naval_static::SPolicy& policy = circuit->GetMilitaryManager()->GetNavalStaticPolicy();
	static std::vector<SNavalStaticSeen> statics;   // main thread only (every AI's callbacks run there)
	static std::vector<naval_static::SCircle> circles;
	CollectNavalStatics(circuit, circuitDef, here, policy, packStatic, statics, circles);
	const naval_static::SCircle* keepOut = circles.empty() ? nullptr : circles.data();
	const std::size_t keepOutCount = circles.size();
	auto staticOf = [](const CEnemyInfo* enemy) -> const SNavalStaticSeen* {
		for (const SNavalStaticSeen& s : statics) if (s.enemy == enemy) return &s;
		return nullptr;
	};
	auto blocked = [&staticOf, packStatic](const CEnemyInfo* enemy) {
		const SNavalStaticSeen* s = (enemy != nullptr) ? staticOf(enemy) : nullptr;
		return (s != nullptr) && !s->outranges && (enemy->GetId() != packStatic);
	};
	auto logRule = [this, circuit, frame](const CEnemyInfo* enemy, const SNavalStaticSeen* s, const char* action) {
		if (frame - navalStaticLog < FRAMES_PER_SEC * 10) return;
		navalStaticLog = frame;
		const CCircuitDef* edef = (enemy != nullptr) ? enemy->GetCircuitDef() : nullptr;
		circuit->LOG("[SEA][StaticRule] hull=%i def=%s static=%i(%s) own=%.0f reach=%.0f outranges=%i %s",
			GetId(), circuitDef->GetDef()->GetName(), (enemy != nullptr) ? enemy->GetId() : -1,
			(edef != nullptr) ? edef->GetDef()->GetName() : "?", (s != nullptr) ? s->own : 0.f,
			(s != nullptr) ? s->reach : 0.f, (s != nullptr) ? int(s->outranges) : -1, action);
	};
	// The ring for a selected target: a static this hull outranges at standoff x true reach.
	auto keepRange = [&](CEnemyInfo* enemy, bool setTarget) {
		const SNavalStaticSeen* s = staticOf(enemy);
		const bool ring = (s != nullptr) && s->outranges;
		return KeepWeaponRange(enemy, timeout, setTarget,
			formationAnchor, formationAcross, formationBehind, formationLegLength,
			ring ? s->own : 0.f, ring ? policy.standoff : 0.f, keepOut, keepOutCount);
	};

	auto valid = [circuit, this, diagnostic, &here, &record, &blocked](CEnemyInfo* enemy, float& range, const char* phase) {
		SNavalTargetCheck check;
		const bool legal = CanSetNavalTarget(circuit, circuitDef, enemy, range, diagnostic ? &check : nullptr);
		if (legal && blocked(enemy)) {
			record(enemy, range, check.rangeEvaluated, phase, "static outranges this hull; no attack pack");
			return false;
		}
		const bool inRange = legal && here.SqDistance2D(enemy->GetPos()) <= SQUARE(range);
		record(enemy, range, check.rangeEvaluated, phase, !legal ? check.rejection
			: inRange ? "eligible in-range target" : "outside hull firing range");
		return inRange;
	};
	// A target remains latched while it can still be shot. A higher-value unit
	// entering range does not churn a ship's SET_TARGET list every update.
	if (priorityTarget >= 0) {
		CEnemyInfo* current = circuit->GetEnemyInfo(priorityTarget);
		if (valid(current, selectedRange, "latched target validity")) selected = current;
		else CmdSetTarget(nullptr);
	}
	const bool retained = selected != nullptr;
	if (selected == nullptr) {
		float bestCost = -1.f;
		float bestSqDist = std::numeric_limits<float>::max();
		for (const auto& kv : circuit->GetEnemyInfos()) {
			CEnemyInfo* enemy = kv.second;
			float range = 0.f;
			if (!valid(enemy, range, "in-range scan")) continue;
			const CCircuitDef* enemyDef = enemy->GetCircuitDef();
			const float cost = enemyDef != nullptr ? enemyDef->GetCostM() : enemy->GetCost();
			const float sqDist = here.SqDistance2D(enemy->GetPos());
			if (cost > bestCost || (cost == bestCost && sqDist < bestSqDist)) {
				selected = enemy;
				selectedRange = range;
				bestCost = cost;
				bestSqDist = sqDist;
			}
		}
	}
	const bool inReach = selected != nullptr;
	if (selected == nullptr) {
		// Gather-only defense may close on a radar contact without emitting
		// SET_TARGET before the ship can fire it. This keeps the finite wave
		// staged while making the fleet react instead of parking inertly.
		float bestCost = -1.f;
		float bestSqDist = std::numeric_limits<float>::max();
		for (const auto& kv : circuit->GetEnemyInfos()) {
			CEnemyInfo* enemy = kv.second;
			float range = 0.f;
			SNavalTargetCheck check;
			const bool legal = CanSetNavalTarget(circuit, circuitDef, enemy, range, diagnostic ? &check : nullptr);
			if (legal && blocked(enemy)) {
				record(enemy, range, check.rangeEvaluated, "approach scan", "static outranges this hull; no attack pack");
				continue;
			}
			record(enemy, range, check.rangeEvaluated, "approach scan", legal ? "eligible approach target" : check.rejection);
			if (!legal) continue;
			const CCircuitDef* enemyDef = enemy->GetCircuitDef();
			const float cost = enemyDef != nullptr ? enemyDef->GetCostM() : enemy->GetCost();
			const float sqDist = here.SqDistance2D(enemy->GetPos());
			if (cost > bestCost || (cost == bestCost && sqDist < bestSqDist)) {
				selected = enemy;
				selectedRange = range;
				bestCost = cost;
				bestSqDist = sqDist;
			}
		}
	}
	// Owner 2026-12-16: a ghost image of a static this hull outranges gets ghostVolleys volleys, like
	// artillery: ATTACK_GROUND its last seen spot, done after the volleys (counted from fire events),
	// until it is seen again. Owner 2026-12-17: only a ghost within the hull's true reach + engageBand
	// is taken, and only ahead of targets farther away (a seen target in reach, or a nearer approach or
	// task target, comes first). The hull sails to standoff x true reach (never past 99.5%), at most
	// 30 s, then has 30 s from arriving to fire. Never inside another static's keep-out circle.
	if (!inReach && !SurfaceMicro() && policy.enabled && (policy.ghostVolleys > 0) && !IsMicroBlocked()) {
		if (navalGhostDone.size() > 64) {
			for (auto it = navalGhostDone.begin(); it != navalGhostDone.end();) {
				const CEnemyInfo* e = circuit->GetEnemyInfo(it->first);
				if ((e == nullptr) || e->IsInRadarOrLOS()) it = navalGhostDone.erase(it); else ++it;
			}
		}
		const SNavalStaticSeen* ghost = nullptr;
		float ghostSq = std::numeric_limits<float>::max();
		for (const SNavalStaticSeen& s : statics) {
			if (!s.outranges || s.enemy->IsInRadarOrLOS()) continue;
			auto done = navalGhostDone.find(s.enemy->GetId());
			if ((done != navalGhostDone.end()) && (done->second == s.enemy->GetData()->GetLastSeen())) continue;
			// GhostFireStep: no volley at a ghost known dead, seen empty or seen as a wreck.
			if (GhostTargetGone(circuit, s.enemy->GetId()) != nullptr) continue;
			const float sq = here.SqDistance2D(s.enemy->GetPos());
			if ((sq > SQUARE(s.own + policy.engageBand)) || (sq >= ghostSq)) continue;
			ghost = &s;
			ghostSq = sq;
		}
		// Ahead of more distant targets only.
		if ((ghost != nullptr) && (selected != nullptr) && (here.SqDistance2D(selected->GetPos()) < ghostSq)) ghost = nullptr;
		if ((ghost != nullptr) && (fallback != nullptr) && (fallback != ghost->enemy)
			&& (here.SqDistance2D(fallback->GetPos()) < ghostSq)) ghost = nullptr;
		if (ghost == nullptr) {
			navalGhost = SNavalGhost();
		} else {
			CEnemyInfo* enemy = ghost->enemy;
			const AIFloat3 at = enemy->GetPos();
			if (navalGhost.target != enemy->GetId()) {
				navalGhost = SNavalGhost();
				navalGhost.target = enemy->GetId();
				navalGhost.since = frame;
			}
			// GhostFireStep's count: a fire event within reload + 2 s (at least 6 s) of the order is one
			// volley. The order ends there, so a fast reload adds no volley nobody asked for, and is given
			// again for the next one. No shot in that window: the order is given again. O(1).
			const CBattleAnalysis* battle = circuit->GetBattle();
			const int reloadFrames = (battle != nullptr) ? int(battle->ShotReload(circuitDef) * FRAMES_PER_SEC) : FRAMES_PER_SEC;
			const int window = std::max(FRAMES_PER_SEC * 6, reloadFrames + FRAMES_PER_SEC * 2);
			if (navalGhost.orderFrame >= 0) {
				if ((GetFireFrame() >= navalGhost.orderFrame) && (GetFireFrame() - navalGhost.orderFrame <= window)) {
					++navalGhost.volleys;
					navalGhost.orderFrame = -1;
					circuit->LOG("[SEA][StaticRule] hull=%i def=%s ghost=%i volley %i/%i",
						GetId(), circuitDef->GetDef()->GetName(), enemy->GetId(), navalGhost.volleys, policy.ghostVolleys);
					TRY_UNIT(circuit, this, CmdMoveTo(here, 0, timeout);)   // ends the ground fire
				} else if (frame - navalGhost.orderFrame > window) {
					navalGhost.orderFrame = -1;   // no shot: order again
				}
			}
			const float ring = ghost->own * policy.standoff;
			const float distance = std::sqrt(ghostSq);
			// Within 16 elmos of the ring is close enough, but never past 99.5% of true reach
			// (test 1, 12-16: Corsairs at 696-697 of a 700 reach timed out without a volley).
			const bool inPosition = distance <= std::min(ring + 16.f, ghost->own * 0.995f);
			if (inPosition && (navalGhost.arrived < 0)) navalGhost.arrived = frame;
			const bool fired = navalGhost.volleys >= policy.ghostVolleys;
			const bool noSpot = (navalGhost.arrived < 0) && (frame - navalGhost.since > FRAMES_PER_SEC * 30);
			const bool noShot = (navalGhost.arrived >= 0) && (frame - navalGhost.arrived > FRAMES_PER_SEC * 30);
			if (fired || noSpot || noShot) {
				navalGhostDone[enemy->GetId()] = enemy->GetData()->GetLastSeen();
				circuit->LOG("[SEA][StaticRule] hull=%i def=%s ghost=%i(%s) %s",
					GetId(), circuitDef->GetDef()->GetName(), enemy->GetId(), enemy->GetCircuitDef()->GetDef()->GetName(),
					fired ? "volleys fired, left until seen"
					: noSpot ? "no firing spot reached in 30 s, left until seen"
					: "no volleys in 30 s at the firing spot, left until seen");
				navalGhost = SNavalGhost();
				TRY_UNIT(circuit, this, CmdMoveTo(here, 0, timeout);)
			} else {
				if (!inPosition) {
					AIFloat3 goal = here;
					if (distance > 1.f) goal = at + (here - at) * (ring / distance);
					goal.y = here.y;
					naval_static::KeepOut(here.x, here.z, goal.x, goal.z, keepOut, keepOutCount);
					CTerrainManager::CorrectPosition(goal);
					navalGhost.orderFrame = -1;
					TRY_UNIT(circuit, this,
						CmdSetMoveState(CCircuitDef::MoveType::HOLD_POS);
						CmdSetFireState(CCircuitDef::FireType::OPEN);
						if (circuit->GetTerrainManager()->CanMoveToPos(GetArea(), goal)) CmdMoveTo(goal, 0, timeout);
						else CmdMoveTo(here, 0, timeout);
					)
					logRule(enemy, ghost, "ghost: to its firing ring");
				} else if (navalGhost.orderFrame < 0) {
					navalGhost.orderFrame = frame;
					TRY_UNIT(circuit, this,
						CmdSetMoveState(CCircuitDef::MoveType::HOLD_POS);
						CmdSetFireState(CCircuitDef::FireType::OPEN);
						CmdAttackGround(at, 0, timeout);
					)
					if (navalGhost.volleys == 0) {
						circuit->LOG("[SEA][StaticRule] hull=%i def=%s ghost=%i(%s) fires %i volleys from %.0f (own %.0f, its %.0f)",
							GetId(), circuitDef->GetDef()->GetName(), enemy->GetId(), enemy->GetCircuitDef()->GetDef()->GetName(),
							policy.ghostVolleys, distance, ghost->own, ghost->reach);
					}
				}
				record(enemy, ghost->own, true, "hull outcome", "ghost static: volleys from true reach");
				return true;
			}
		}
	}
	if (selected != nullptr) {
		if (inReach) navalGhost = SNavalGhost();   // a seen target in reach comes before any ghost
		const bool inRange = here.SqDistance2D(selected->GetPos()) <= SQUARE(selectedRange);
		keepRange(selected, inRange);
		const SNavalStaticSeen* s = staticOf(selected);
		if (s != nullptr) logRule(selected, s, "engages an outranged static from true reach");
		record(selected, selectedRange, true, "hull outcome", retained
			? "selected: latched target retained; new-target scans not evaluated"
			: inRange
			? "selected: firing-ring movement and SET_TARGET requested"
			: "selected: approach movement only; not yet in range");
		return true;
	}
	// Outside firing range the fleet advances with MOVE only. SET_TARGET is not
	// issued until the selected unit is physically inside this hull's weapon.
	bool result = (fallback != nullptr) && keepRange(fallback, false);
	if (result && blocked(fallback)) logRule(fallback, staticOf(fallback), "holds outside the reach of a static that outranges it");
	// Inside a keep-out circle with no order of ours this call (a ghost or hidden fallback): step out.
	if (!result && (keepOut != nullptr) && !IsMicroBlocked()) {
		AIFloat3 goal = here;
		if (naval_static::KeepOut(here.x, here.z, goal.x, goal.z, keepOut, keepOutCount)) {
			CTerrainManager::CorrectPosition(goal);
			TRY_UNIT(circuit, this,
				CmdSetMoveState(CCircuitDef::MoveType::HOLD_POS);
				if (circuit->GetTerrainManager()->CanMoveToPos(GetArea(), goal)) CmdMoveTo(goal, 0, timeout);
			)
			logRule(nullptr, nullptr, "steps out of a static's reach");
			result = true;
		}
	}
	record(fallback, 0.f, false, "hull outcome", result ? "task fallback approach requested"
		: "no legal target or usable fallback");
	return result;
}

void CCircuitUnit::TrySetIdleMode(int mode)
{
    if (!circuitDef->IsAbleToFly() || (mode != 0 && mode != 1) || manager == nullptr) return;
    TRY_UNIT(manager->GetCircuit(), this, unit->SetIdleMode(mode);)
}

void CCircuitUnit::Attack(CEnemyInfo* enemy, bool isGround, int timeout, bool queueFight)
{
	if (IsMicroBlocked()) return;
	if (KeepWeaponRange(enemy, timeout)) return;
	target = enemy;
	const bool naval = IsNavalCombatUnit(circuitDef);
	TRY_UNIT(manager->GetCircuit(), this,
		const AIFloat3& pos = enemy->GetPos();
		if (naval) {
			CmdMoveTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
		} else if (circuitDef->IsAttrMelee()) {
			if (IsJumpReady()) {
				CmdJumpTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
				if (isGround) {  // los-cheat related
					CmdAttackGround(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
				} else {
					unit->Attack(enemy->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
				}
			} else {
				CmdMoveTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
				if (isGround) {  // los-cheat related
					CmdAttackGround(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
				} else {
					unit->Attack(enemy->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
				}
			}
		} else if (IsCommanderLocked(enemy)) {
			// D-352: an ATTACK would outrank the commander's SET_TARGET;
			// FIGHT keeps the advance and lets the priority target win.
			CmdFightTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
		} else {
			if (isGround) {  // los-cheat related
				CmdAttackGround(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
			} else {
				unit->Attack(enemy->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
			}
		}
		// Route/operation owners can handle contact loss themselves. Avoid a
		// redundant follow-up order when they request a persistent target only.
		if (queueFight && !naval) CmdFightTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
		CmdWantedSpeed(NO_SPEED_LIMIT);
		CmdSetTarget(enemy);
	)
}

void CCircuitUnit::Attack(const AIFloat3& pos, CEnemyInfo* enemy, bool isGround, bool isStatic, int timeout)
{
	if (IsMicroBlocked()) return;
	if (KeepWeaponRange(enemy, timeout)) return;
	const bool naval = IsNavalCombatUnit(circuitDef);
	TRY_UNIT(manager->GetCircuit(), this,
		if (naval) {
			CmdMoveTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
		} else if (circuitDef->IsAttrMelee()) {
			if (IsJumpReady()) {
				CmdJumpTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
				CmdFightTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
			} else {
				CmdMoveTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
			}
		} else {
			CmdMoveTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
		}
		if (naval) {
			// A naval target is persistent firing intent, not a queued ATTACK.
		} else if (IsCommanderLocked(enemy)) {
			// D-352: keep the move and fight legs, leave the shot to SET_TARGET
		} else if (isGround) {  // los-cheat related
			CmdAttackGround(enemy->GetPos(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
		} else {
			unit->Attack(enemy->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
		}
		if (!naval) CmdFightTo(enemy->GetPos(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);  // los-cheat related
		CmdWantedSpeed(NO_SPEED_LIMIT);
		CmdSetTarget(enemy);
		if (circuitDef->IsAttrOnOff()) {
			unit->SetOn(isStatic == circuitDef->IsOnSlow());
		}
	)
}

void CCircuitUnit::Attack(const AIFloat3& position, CEnemyInfo* enemy, int tile, bool isGround, bool isStatic, int timeout)
{
	if (IsMicroBlocked()) return;
	target = enemy;
	targetTile = tile;
	Attack(position, enemy, isGround, isStatic, timeout);
}

void CCircuitUnit::Guard(CCircuitUnit* target, int timeout)
{
	if (IsMicroBlocked()) return;
	if (SurfaceMicro()) {
		if (target && !target->IsDead()) Gather(target->GetPos(manager->GetCircuit()->GetLastFrame()), timeout);
		return;
	}
	TRY_UNIT(manager->GetCircuit(), this,
//		unit->ExecuteCustomCommand(CMD_ORBIT, {(float)target->GetId(), 300.0f}, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
		unit->Guard(target->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
//		CmdWantedSpeed(NO_SPEED_LIMIT);
	)
}

void CCircuitUnit::Gather(const AIFloat3& groupPos, int timeout)
{
	if (IsMicroBlocked()) return;
//	const AIFloat3& pos = geom::get_radial_pos(groupPos, SQUARE_SIZE * 8);
	TRY_UNIT(manager->GetCircuit(), this,
		CmdMoveTo(groupPos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
		CmdWantedSpeed(NO_SPEED_LIMIT);
//		CmdPatrolTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, timeout);
	)
}

void CCircuitUnit::Morph()
{
	isMorphing = true;
	TRY_UNIT(manager->GetCircuit(), this,
		unit->ExecuteCustomCommand(CMD_MORPH, {});
		CmdMiscPriority(1);
	)
}

void CCircuitUnit::StopMorph()
{
	isMorphing = false;
	TRY_UNIT(manager->GetCircuit(), this,
		unit->ExecuteCustomCommand(CMD_MORPH_STOP, {});
		CmdMiscPriority(1);
	)
}

bool CCircuitUnit::IsUpgradable()
{
	unsigned level = unit->GetRulesParamFloat("comm_level", 0.f);
	assert(manager != nullptr);
	return manager->GetCircuit()->GetSetupManager()->HasModules(circuitDef, level);
}

void CCircuitUnit::Upgrade()
{
	isMorphing = true;
	/*
	 * @see
	 * gui_chili_commander_upgrade.lua
	 * unit_morph.lua
	 * unit_commander_upgrade.lua
	 * dynamic_comm_defs.lua
	 *
	 * Level = params[1]
	 * Chassis = params[2]
	 * AlreadyCount = params[3]
	 * NewCount = params[4]
	 * OwnedModules = params[5..N]
	 * NewModules = params[N+1..M]
	 */

	float level = unit->GetRulesParamFloat("comm_level", 0.f);
	float chassis = unit->GetRulesParamFloat("comm_chassis", 0.f);
	float alreadyCount = unit->GetRulesParamFloat("comm_module_count", 0.f);

	assert(manager != nullptr);
	const std::vector<float>& newModules = manager->GetCircuit()->GetSetupManager()->GetModules(circuitDef, level);

	std::vector<float> upgrade;
	upgrade.push_back(level);
	upgrade.push_back(chassis);
	upgrade.push_back(alreadyCount);
	upgrade.push_back(newModules.size());

	for (int i = 1; i <= alreadyCount; ++i) {
		std::string modId = utils::int_to_string(i, "comm_module_%i");
		float value = unit->GetRulesParamFloat(modId.c_str(), -1.f);
		if (value != -1.f) {
			upgrade.push_back(value);
		}
	}

	upgrade.insert(upgrade.end(), newModules.begin(), newModules.end());

	TRY_UNIT(manager->GetCircuit(), this,
		unit->ExecuteCustomCommand(CMD_MORPH_UPGRADE_INTERNAL, upgrade);
		CmdMiscPriority(1);
	)
}

void CCircuitUnit::StopUpgrade()
{
	isMorphing = false;
	TRY_UNIT(manager->GetCircuit(), this,
		unit->ExecuteCustomCommand(CMD_UPGRADE_STOP, {});
		CmdMiscPriority(1);
	)
}

ICoreUnit::Id CCircuitUnit::GetUnitIdReclaim() const
{
	if (command->GetId() != CMD_RECLAIM) {
		return -1;
	}
	auto params = command->GetParams();
	return (params.size() == 1) ? params[0] : -1;
}

#ifdef DEBUG_VIS
void CCircuitUnit::Log()
{
	if (task != nullptr) {
		task->Log();
	}
	CCircuitAI* circuit = manager->GetCircuit();
	if (travelAct != nullptr) {
		travelAct->Log(circuit);
	}
	GetPos(circuit->GetLastFrame());
	circuit->LOG("unit: %lx | id: %i | %f, %f, %f | %s", this, id, position.x, position.y, position.z, circuitDef->GetDef()->GetName());
	auto commands = unit->GetCurrentCommands();
	for (springai::Command* c : commands) {
		circuit->LOG("command: %i | type: %i | id: %i", c->GetCommandId(), c->GetType(), c->GetId());
	}
	utils::free_clear(commands);
}
#endif

} // namespace circuit
