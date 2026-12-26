/*
 * MilitaryManager.cpp
 *
 *  Created on: Sep 5, 2014
 *      Author: rlcevg
 */

#include "control/group/BattleSquads.h"
#include "module/MilitaryManager.h"
#include "control/group/GroupMonitor.h"
#include "terrain/BattleAnalysis.h"
#include "module/BuilderManager.h"
#include "module/EconomyManager.h"
#include "module/FactoryManager.h"
#include "map/InfluenceMap.h"
#include "map/ThreatMap.h"
#include "resource/MetalManager.h"
#include "scheduler/Scheduler.h"
#include "script/MilitaryScript.h"
#include "setup/SetupManager.h"
#include "setup/DefenceData.h"
#include "task/NilTask.h"
#include "task/IdleTask.h"
#include "task/common/ExternalControlTask.h"
#include "task/common/WaitTask.h"
#include "task/RetreatTask.h"
#include "task/builder/DefenceTask.h"
#include "task/fighter/RallyTask.h"
#include "task/fighter/GuardTask.h"
#include "task/fighter/RouteTask.h"
#include "task/fighter/FerryTask.h"
#include "task/fighter/AirWaveTask.h"
#include "task/fighter/EscortStrikeTask.h"
#include "task/fighter/DebugGoalTask.h"
#include "script/RefCounter.h"
#include "task/fighter/DefendTask.h"
#include "task/fighter/ScoutTask.h"
#include "task/fighter/RaidTask.h"
#include "task/fighter/AttackTask.h"
#include "task/fighter/BombTask.h"
#include "task/fighter/ArtilleryTask.h"
#include "task/fighter/EngagementTask.h"
#include "task/fighter/RangedWorld.h"
#include "task/fighter/RangedEngagement.h"
#include "task/fighter/AssaultMicro.h"
#include "task/fighter/EngageMicro.h"
#include "control/core/LeaseTask.h"
#include "control/unit/skirmisher/SkirmisherController.h"
#include "control/unit/support/SupportController.h"
#include "control/unit/escort/EscortController.h"
#include "control/group/BattleGroupController.h"
#include "task/fighter/AntiAirTask.h"
#include "task/fighter/AntiHeavyTask.h"
#include "task/fighter/SupportTask.h"
#include "task/fighter/SquadTask.h"
#include "task/static/SuperTask.h"
#include "terrain/TerrainManager.h"
#include "terrain/path/PathFinder.h"
#include "terrain/path/QueryPathMulti.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/enemy/EnemyManager.h"
#include "map/MapManager.h"
#include "CircuitAI.h"
#include "util/GameAttribute.h"
#include "util/Utils.h"
#include "util/Profiler.h"
#include "json/json.h"

#include "spring/SpringCallback.h"
#include "Game.h"
#include "spring/SpringMap.h"

#include "AISCommands.h"
#include "Log.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <map>

namespace circuit {

bool CMilitaryManager::IsSeaDebugEnabled() const
{
	return seaDebugUntil >= 0 && seaDebugUntil >= circuit->GetLastFrame();
}

void CMilitaryManager::SetSeaDebug(bool enabled, int leaseFrames)
{
	const bool starting = enabled && !IsSeaDebugEnabled();
	seaDebugUntil = enabled ? circuit->GetLastFrame() + std::max(0, leaseFrames) : -1;
	circuit->GetEnemyManager()->RequestSeaDebug(circuit->GetTeamId(), seaDebugUntil);
	for (const auto& tasks : fightTasks) {
		for (IFighterTask* task : tasks) {
			if (!enabled || starting) task->ClearSeaDecision();
			if (enabled && task->GetSeaDebugId() == 0) task->SetSeaDebugId(++seaDebugSerial);
		}
	}
}

std::string CMilitaryManager::DescribeSeaDebug() const
{
	if (!IsSeaDebugEnabled()) return "";
	std::string result;
	for (const auto& tasks : fightTasks) {
		for (const IFighterTask* task : tasks) {
			if (task->CapturesSeaDecision()) result += task->DescribeSeaTask();
		}
	}
	return result;
}

void CMilitaryManager::SetAggressionDelta(float value)
{
    if(std::isfinite(value)) aggressionDelta=std::clamp(value,-1.f,1.f);
}
void CMilitaryManager::SetAutomaticAggression(float value)
{
    if(std::isfinite(value)) automaticAggression=std::clamp(value,-1.f,1.f);
}

using namespace springai;
using namespace terrain;

CMilitaryManager::CMilitaryManager(CCircuitAI* circuit)
		: ITaskModule(circuit, new CMilitaryScript(circuit->GetScriptManager(), this))
		, defenceIdx(0)
		, isEnemyFound(false)
		, armyCost(0.f)
		, bigGunDef(nullptr)
{
	circuit->GetScheduler()->RunOnInit(CScheduler::GameJob(&CMilitaryManager::InitMilitary, this));

	defence = circuit->GetAllyTeam()->GetDefenceData().get();

	fightTasks.resize(static_cast<IFighterTask::FT>(IFighterTask::FightType::_SIZE_));
}

CMilitaryManager::~CMilitaryManager()
{
	if (debugGoalTask != nullptr) {
		debugGoalTask->Release();  // our reference; the task list let go of its own
	}
}

void CMilitaryManager::InitHandlers()
{
	/*
	 * Attacker handlers
	 */
	auto attackerCreatedHandler = [this](CCircuitUnit* unit, CCircuitUnit* builder) {
		if (unit->GetTask() == nullptr) {
			unit->SetManager(this);
			nilTask->AssignTo(unit);
			this->circuit->AddActionUnit(unit);
		}
	};
	auto attackerFinishedHandler = [this](CCircuitUnit* unit) {
		if (unit->GetTask() == nullptr) {
			unit->SetManager(this);
			this->circuit->AddActionUnit(unit);
		}
		nilTask->RemoveAssignee(unit);
		idleTask->AssignTo(unit);

		army.insert(unit);
        if (externalOwnerDefinitions.count(unit->GetCircuitDef()->GetId())) externalOwnerCandidates.insert(unit->GetId());
		AddArmyCost(unit);

		TRY_UNIT(this->circuit, unit,
			if (unit->GetCircuitDef()->IsAbleToFly()) {
				if (unit->GetCircuitDef()->IsAttrNoStrafe()) {
					unit->CmdAirStrafe(0);
				}
				if (unit->GetCircuitDef()->IsRoleMine()) {
					unit->GetUnit()->SetIdleMode(1);
				}
			}
			if (unit->GetCircuitDef()->IsAttrStock()) {
				unit->GetUnit()->Stockpile(UNIT_COMMAND_OPTION_SHIFT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
				unit->CmdMiscPriority(2);
				stockpilers.insert(unit);
			}
		)

		UnitAdded(unit, UseAs::COMBAT);
	};
	auto attackerIdleHandler = [this](CCircuitUnit* unit) {
		// NOTE: Avoid instant task reassignment, though it may be not relevant for attackers
		if (this->circuit->GetLastFrame() > unit->GetTaskFrame()/* + FRAMES_PER_SEC*/) {
			IUnitTask* task = unit->GetTask();  // 2026-10-22: no handler or expired task -> skip
			if (task != nullptr) task->OnUnitIdle(unit);
		}
	};
	auto attackerDamagedHandler = [](CCircuitUnit* unit, CEnemyInfo* attacker) {
		IUnitTask* task = unit->GetTask();
		if (task != nullptr) task->OnUnitDamaged(unit, attacker);
	};
	auto attackerDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		IUnitTask* task = unit->GetTask();
		if (task != nullptr) {  // 2026-10-22: a missing/expired task still gets the bookkeeping below
			task->OnUnitDestroyed(unit, attacker);  // can change task
			IUnitTask* live = unit->GetTask();
			if (live != nullptr) live->RemoveAssignee(unit);  // Remove unit from IdleTask
		}

		if ((task != nullptr) && (task->GetType() == IUnitTask::Type::NIL)) {
			return;
		}

		DelArmyCost(unit);
		army.erase(unit);
        externalOwnerCandidates.erase(unit->GetId());

		if (unit->GetCircuitDef()->IsAttrStock()) {
			stockpilers.erase(unit);
		}

		UnitRemoved(unit, UseAs::COMBAT);
	};

	/*
	 * Regular defence handlers: for units not in STOCK or SUPER but with FENCE attribute
	 */
	auto fenceFinishedHandler = [this](CCircuitUnit* unit) {
		UnitAdded(unit, UseAs::FENCE);
	};
	auto fenceDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		UnitRemoved(unit, UseAs::FENCE);
	};

	/*
	 * Stockpile handlers: for units with STOCK attribute but not SUPER
	 */
	auto stockFinishedHandler = [this](CCircuitUnit* unit) {
		TRY_UNIT(this->circuit, unit,
			unit->GetUnit()->Stockpile(UNIT_COMMAND_OPTION_SHIFT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
			stockpilers.insert(unit);
		)

		UnitAdded(unit, UseAs::STOCK);
	};
	auto stockDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		stockpilers.erase(unit);

		UnitRemoved(unit, UseAs::STOCK);
	};

	/*
	 * Superweapon handlers
	 */
	auto superCreatedHandler = [this](CCircuitUnit* unit, CCircuitUnit* builder) {
		if (unit->GetTask() == nullptr) {
			unit->SetManager(this);
			nilTask->AssignTo(unit);
			this->circuit->AddActionUnit(unit);
		}
	};
	auto superFinishedHandler = [this](CCircuitUnit* unit) {
		if (unit->GetTask() == nullptr) {
			unit->SetManager(this);
			this->circuit->AddActionUnit(unit);
		}
		nilTask->RemoveAssignee(unit);
		idleTask->AssignTo(unit);

		TRY_UNIT(this->circuit, unit,
			unit->GetUnit()->SetTrajectory(1);
			if (unit->GetCircuitDef()->IsAttrStock()) {
				unit->GetUnit()->Stockpile(UNIT_COMMAND_OPTION_SHIFT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
				unit->CmdMiscPriority(2);
				stockpilers.insert(unit);
			}
		)

		UnitAdded(unit, UseAs::SUPER);
	};
	auto superDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		IUnitTask* task = unit->GetTask();
		if (task != nullptr) {
			task->OnUnitDestroyed(unit, attacker);  // can change task
			IUnitTask* live = unit->GetTask();
			if (live != nullptr) live->RemoveAssignee(unit);  // Remove unit from IdleTask
		}

		if (unit->GetCircuitDef()->IsAttrStock()) {
			stockpilers.erase(unit);
		}

		UnitRemoved(unit, UseAs::SUPER);
	};

	/*
	 * Defend buildings handler
	 */
//	auto structDamagedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
//		const std::set<IFighterTask*>& tasks = GetTasks(IFighterTask::FightType::DEFEND);
//		if (tasks.empty()) {
//			return;
//		}
//		int frame = this->circuit->GetLastFrame();
//		const AIFloat3& pos = unit->GetPos(frame);
//		CTerrainManager* terrainMgr = this->circuit->GetTerrainManager();
//		CDefendTask* defendTask = nullptr;
//		float minSqDist = std::numeric_limits<float>::max();
//		for (IFighterTask* task : tasks) {
//			CDefendTask* dt = static_cast<CDefendTask*>(task);
//			const float sqDist = pos.SqDistance2D(dt->GetPosition());
//			if ((minSqDist <= sqDist) || !terrainMgr->CanMoveToPos(dt->GetLeader()->GetArea(), pos)) {
//				continue;
//			}
//			if ((dt->GetTarget() == nullptr) ||
//				(dt->GetTarget()->GetPos().SqDistance2D(dt->GetLeader()->GetPos(frame)) > sqDist))
//			{
//				minSqDist = sqDist;
//				defendTask = dt;
//			}
//		}
//		if (defendTask != nullptr) {
//			defendTask->SetPosition(pos);
//			defendTask->SetWantedTarget(attacker);
//		}
//	};

	// NOTE: IsRole used below
	ReadConfig();

	const Json::Value& root = circuit->GetSetupManager()->GetConfig();
	const Json::Value& retreat = root["retreat"]["fighter"];
	const float minRet = retreat.get((unsigned)0, 0.5f).asFloat();
	const float maxRet = retreat.get((unsigned)1, 0.5f).asFloat();
	const float fighterRet = (float)rand() / RAND_MAX * (maxRet - minRet) + minRet;
	const float retMod = retreat.get((unsigned)2, 1.0f).asFloat();
	const float commMod = root["quota"]["thr_mod"].get("comm", 1.f).asFloat();
	std::vector<CCircuitDef*> builders;

	for (CCircuitDef& cdef : circuit->GetCircuitDefs()) {
		if (cdef.IsBuilder()) {
			builders.push_back(&cdef);
		}

		CCircuitDef::Id unitDefId = cdef.GetId();
		if (cdef.IsRoleComm()) {
			cdef.ModDefThreat(commMod);
			for (CCircuitDef::RoleT role = 0; role < CMaskHandler::GetMaxMasks(); ++role) {
				cdef.ModThreatMod(role, commMod);
			}
			cdef.ModPower(commMod);
		}
		if (cdef.GetDef()->IsBuilder() && (cdef.IsBuilder() || cdef.IsAbleToResurrect())) {
//			damagedHandler[unitDefId] = structDamagedHandler;
			continue;
		}
		const std::map<std::string, std::string>& customParams = cdef.GetDef()->GetCustomParams();
		auto it = customParams.find("is_drone");
		if ((it != customParams.end()) && (utils::string_to_int(it->second) == 1)) {
			continue;
		}
		if (cdef.IsMobile()) {
			createdHandler[unitDefId] = attackerCreatedHandler;
			finishedHandler[unitDefId] = attackerFinishedHandler;
			idleHandler[unitDefId] = attackerIdleHandler;
			damagedHandler[unitDefId] = attackerDamagedHandler;
			destroyedHandler[unitDefId] = attackerDestroyedHandler;

			cdef.SetRetreat((cdef.GetRetreat() < 0.f) ? fighterRet : cdef.GetRetreat() * retMod);
		} else {
//			damagedHandler[unitDefId] = structDamagedHandler;
			if (cdef.IsRoleSuper()) {
				if (cdef.IsAttacker() || cdef.IsAttrStock()) {
					createdHandler[unitDefId] = superCreatedHandler;
					finishedHandler[unitDefId] = superFinishedHandler;
					destroyedHandler[unitDefId] = superDestroyedHandler;
				}
			} else if (cdef.IsAttrStock()) {
				finishedHandler[unitDefId] = stockFinishedHandler;
				destroyedHandler[unitDefId] = stockDestroyedHandler;
			} else if (cdef.IsAttrFence()) {
				finishedHandler[unitDefId] = fenceFinishedHandler;
				destroyedHandler[unitDefId] = fenceDestroyedHandler;
			}
			if (cdef.GetDef()->GetRadarRadius() > 1.f) {
				radarDefs.AddDef(&cdef);
				cdef.SetIsRadar(true);
			}
			if (cdef.GetDef()->GetSonarRadius() > 1.f) {
				sonarDefs.AddDef(&cdef);
				cdef.SetIsSonar(true);
			}
		}
	}

	InitEconomyScores(std::move(builders));
}

void CMilitaryManager::ReadConfig()
{
	const Json::Value& root = circuit->GetSetupManager()->GetConfig();
	const std::string& cfgName = circuit->GetSetupManager()->GetConfigName();
	CCircuitDef::RoleName& roleNames = CCircuitDef::GetRoleNames();

	ReadDroneAAConfig();
	{   // owner 2026-11-23: ranged_defaults.porc_hazards, also for the native artillery path (ArtyRealUnsafeAt, ArtyApproach99)
		rangedPorcDefs.clear();
		const Json::Value& porc = root["ranged_defaults"]["porc_hazards"];
		if (porc.isArray()) for (const auto& name : porc) {
			if (!name.isString()) continue;
			CCircuitDef* pd = circuit->GetCircuitDef(name.asCString());
			if (pd != nullptr) rangedPorcDefs.insert(pd->GetId());
		}
		// owner 2026-11-24: ranged_defaults.top_targets (LRPC, tactical launchers, heavy porc) also
		// count as heavy ghosts for ghost_volleys_heavy (GhostFireStep)
		rangedTopDefs.clear();
		const Json::Value& top = root["ranged_defaults"]["top_targets"];
		if (top.isArray()) for (const auto& name : top) {
			if (!name.isString()) continue;
			CCircuitDef* td = circuit->GetCircuitDef(name.asCString());
			if (td != nullptr) rangedTopDefs.insert(td->GetId());
		}
	}

	const Json::Value& responses = root["response"];
    // Content policy is explicit JSON, not a faction/unit-name fork. The tag
    // narrows recurring work to possible gadget children; the live rule is
    // still the authority, so an independent drone remains AI-controlled.
    externalOwnerRule = responses.get("_external_owner_rule", "").asString();
    const std::string externalTag = responses.get("_external_owner_tag", "").asString();
    if (!externalOwnerRule.empty() && !externalTag.empty()) {
        for (auto& definition : circuit->GetCircuitDefs()) {
            if (!definition.IsMobile() || definition.GetBuildSpeed() > 0.f) continue;
            const auto& parameters = definition.GetDef()->GetCustomParams();
            const auto found = parameters.find(externalTag);
            if (found != parameters.end() && utils::string_to_int(found->second) == 1)
                externalOwnerDefinitions.insert(definition.GetId());
        }
    }
	const float reImpMod = responses.get("_importance_mod_", 1.f).asFloat();
	const float teamSize = circuit->GetAllyTeam()->GetSize();
	roleInfos.resize(roleNames.size(), {.0f});
	for (const auto& pair : roleNames) {
		SRoleInfo& info = roleInfos[pair.second.type];
		const Json::Value& response = responses[pair.first];

		if (response.isNull()) {
			info.maxPerc = 1.0f;
			info.factor  = teamSize;
			continue;
		}

		info.maxPerc = response.get("max_percent", 1.0f).asFloat();
		const float step = response.get("eps_step", 1.0f).asFloat();
		info.factor  = (teamSize - 1.0f) * step + 1.0f;

		const Json::Value& vs = response["vs"];
		const Json::Value& ratio = response["ratio"];
		const Json::Value& importance = response["importance"];
		for (unsigned i = 0; i < vs.size(); ++i) {
			const std::string& roleName = vs[i].asString();
			auto it = roleNames.find(roleName);
			if (it == roleNames.end()) {
				circuit->LOG("CONFIG %s: response %s vs unknown role '%s'", cfgName.c_str(), pair.first.c_str(), roleName.c_str());
				continue;
			}
			float rat = ratio.get(i, 1.0f).asFloat();
			float imp = importance.get(i, 1.0f).asFloat() * reImpMod;
			info.vs.emplace_back(it->second.type, rat, imp);
		}
	}

	const Json::Value& quotas = root["quota"];
	maxScouts = quotas.get("scout", 3).asUInt();
	const Json::Value& qraid = quotas["raid"];
	raid.min = qraid.get((unsigned)0, 3.f).asFloat();
	raid.avg = qraid.get((unsigned)1, 5.f).asFloat();
	minAttackers = quotas.get("attack", 8.f).asFloat();
	// owner 2026-11-18: squads with more T3 ground members than this never regroup
	t3NoRegroup = quotas.get("t3_no_regroup", 3).asInt();
	const Json::Value& qthrMod = quotas["thr_mod"];
	const Json::Value& qthrAtk = qthrMod["attack"];
	attackMod.min = qthrAtk.get((unsigned)0, 1.f).asFloat();
	attackMod.len = qthrAtk.get((unsigned)1, 1.f).asFloat() - attackMod.min;
	const Json::Value& qthrDef = qthrMod["defence"];
	defenceMod.min = qthrDef.get((unsigned)0, 1.f).asFloat();
	defenceMod.len = qthrDef.get((unsigned)1, 1.f).asFloat() - defenceMod.min;

	const Json::Value& adaptive_threat_range = root["adaptive_threat_range"];
	threatRangeScaling.enemyCountPerEnemyTeamToStartScaling = adaptive_threat_range.get("enemy_count_per_team_to_start_scaling", 50).asInt();
	threatRangeScaling.enemyCountPerEnemyTeamToEndScaling = adaptive_threat_range.get("enemy_count_per_team_to_end_scaling", 300).asInt();
	threatRangeScaling.endScaleValue = adaptive_threat_range.get("end_scale_value", -1.0f).asFloat();

	/*
	 * Pulse weapons (Juno). "role" names the def role that marks a pulse
	 * weapon, "jammer"/"radar" the roles that mark its worthwhile targets, and
	 * "priority" orders the four target classes; a class left out of the list
	 * is never targeted. Unknown role names disable the policy rather than
	 * silently targeting nothing.
	 */
	const Json::Value& pulse = root["pulse"];
	pulseInfo.rank.fill(-1);
	pulseInfo.isEnabled = false;
	if (pulse.get("enabled", true).asBool()) {
		auto findRole = [&roleNames, &cfgName, this](const std::string& name, CCircuitDef::RoleM& out) {
			auto it = roleNames.find(name);
			if (it == roleNames.end()) {
				circuit->LOG("CONFIG %s: pulse unknown role '%s'", cfgName.c_str(), name.c_str());
				return false;
			}
			out = CCircuitDef::GetMask(it->second.type);
			return true;
		};
		static const std::map<std::string, PulseClass> classNames = {
			{"jammer_advanced", PulseClass::JAMMER_ADVANCED}, {"radar_advanced", PulseClass::RADAR_ADVANCED},
			{"jammer_static", PulseClass::JAMMER_STATIC}, {"radar_static", PulseClass::RADAR_STATIC},
			{"jammer_mobile", PulseClass::JAMMER_MOBILE}, {"radar_mobile", PulseClass::RADAR_MOBILE},
		};
		const bool isRoles = findRole(pulse.get("role", "juno").asString(), pulseInfo.pulseRole)
				&& findRole(pulse.get("jammer", "jammer").asString(), pulseInfo.jammerRole)
				&& findRole(pulse.get("radar", "radar").asString(), pulseInfo.radarRole);
		const Json::Value& prio = pulse["priority"];
		int rank = 0;
		for (unsigned i = 0; i < prio.size(); ++i) {
			auto it = classNames.find(prio[i].asString());
			if (it == classNames.end()) {
				circuit->LOG("CONFIG %s: pulse unknown priority class '%s'", cfgName.c_str(), prio[i].asString().c_str());
				continue;
			}
			pulseInfo.rank[static_cast<PulseC>(it->second)] = rank++;
		}
		if (rank == 0) {  // no list given: the documented default order
			for (int i = 0; i < static_cast<PulseC>(PulseClass::_SIZE_); ++i) pulseInfo.rank[i] = i;
			rank = static_cast<PulseC>(PulseClass::_SIZE_);
		}
		pulseInfo.mobileMaxAge = pulse.get("mobile_max_age", 60).asInt() * FRAMES_PER_SEC;
		pulseInfo.minTargets = std::max(1, pulse.get("min_targets", 1).asInt());
		pulseInfo.suspectJammer = pulse.get("suspect_jammer", true).asBool();
		pulseInfo.holeProbeRadius = pulse.get("hole_probe_radius", 760.f).asFloat();
		pulseInfo.holeRadius = pulse.get("hole_radius", 500.f).asFloat();
		pulseInfo.holeMinEnemyInfl = pulse.get("hole_min_enemy_infl", 0.05f).asFloat();
		pulseInfo.holeProbes = std::max(1, pulse.get("hole_probes", 8).asInt());
		pulseInfo.pendingFrames = std::max(1, pulse.get("pending_seconds", 45).asInt()) * FRAMES_PER_SEC;
		pulseInfo.coverageFrames = std::max(1, pulse.get("coverage_seconds", 90).asInt()) * FRAMES_PER_SEC;
		pulseInfo.scatter = pulse.get("scatter", true).asBool();
		pulseInfo.scatterStep = std::max(128.f, pulse.get("scatter_step", 384.f).asFloat());
		pulseInfo.scatterDepth = std::max(0.f, pulse.get("scatter_depth", 192.f).asFloat());
		pulseInfo.probe = pulse.get("probe", true).asBool();
		pulseInfo.probeMinGhosts = std::max(1, pulse.get("probe_min_ghosts", 3).asInt());
		pulseInfo.probeRadius = std::max(64.f, pulse.get("probe_radius", 700.f).asFloat());
		pulseInfo.probeClearRadius = std::max(0.f, pulse.get("probe_clear_radius", 400.f).asFloat());
		pulseInfo.probeRepeatFrames = std::max(0, pulse.get("probe_repeat_seconds", 600).asInt()) * FRAMES_PER_SEC;
		pulseInfo.probeRefreshFrames = std::max(1, pulse.get("probe_refresh_seconds", 5).asInt()) * FRAMES_PER_SEC;
		pulseInfo.probeJammerImages = pulse.get("probe_jammer_images", true).asBool();
		pulseInfo.probeJammerMargin = std::max(0.f, pulse.get("probe_jammer_margin", 100.f).asFloat());
		pulseInfo.staticJammerRadius.clear();
		pulseInfo.targetClasses.clear();
		pulseInfo.unitDefs.clear();
		Json::Value names = pulse["units"];
		if (names.isNull()) for (const char* name : {"armjuno", "corjuno", "legjuno"}) names.append(name);
		for (CCircuitDef& d : circuit->GetCircuitDefs()) {
			for (const auto& name : names) if (name.asString() == d.GetDef()->GetName()) pulseInfo.unitDefs.insert(d.GetId());
			const auto& cp = d.GetDef()->GetCustomParams();
			const auto kill = cp.find("juno_kill");
			const bool vulnerable = kill != cp.end() && (kill->second == "1" || kill->second == "true");
			const bool jammer = d.IsRespRoleAny(pulseInfo.jammerRole) || (vulnerable && d.GetDef()->GetJammerRadius() > 0);
			const bool radar = d.IsRespRoleAny(pulseInfo.radarRole) || (vulnerable && d.GetDef()->GetRadarRadius() > 0);
			const auto level = cp.find("techlevel");
			const bool advanced = level != cp.end() && std::atoi(level->second.c_str()) >= 2;
			const int cls = strategic::SensorClass(jammer, radar, d.IsMobile(), advanced);
			if (cls >= 0) pulseInfo.targetClasses[d.GetId()] = cls;
			if (!d.IsMobile() && !d.IsAbleToFly()) {
				const float jam = d.GetDef()->GetJammerRadius();
				if (jam > 0.f) pulseInfo.staticJammerRadius[d.GetId()] = jam;
			}
		}
		pulseInfo.isEnabled = isRoles;
		circuit->LOG("CONFIG %s: pulse %s | classes=%i mobileMaxAge=%is minTargets=%i",
				cfgName.c_str(), pulseInfo.isEnabled ? "enabled" : "disabled",
				rank, pulseInfo.mobileMaxAge / FRAMES_PER_SEC, pulseInfo.minTargets);
	}

	/*
	 * EMP weapons. Target worth is not metal cost but whether the shot lands a
	 * useful stun, which depends on the target's max health and its
	 * paralyzemultiplier. "role" marks the def carrying the weapon,
	 * "anti_nuke" the one class ranked above raw value; everything else
	 * EMPABLE and stunnable is ranked structures-first, then by metal, so a
	 * Ragnarok, AFUS, gantry or silo is picked up without being tagged.
	 */
	const Json::Value& empCfg = root["emp"];
	empInfo.isEnabled = false;
	if (!empCfg.isNull() && empCfg.get("enabled", true).asBool()) {
		auto findRole = [&roleNames, &cfgName, this](const std::string& name, CCircuitDef::RoleM& out) {
			auto it = roleNames.find(name);
			if (it == roleNames.end()) {
				circuit->LOG("CONFIG %s: emp unknown role '%s'", cfgName.c_str(), name.c_str());
				return false;
			}
			out = CCircuitDef::GetMask(it->second.type);
			return true;
		};
		const bool isRoles = findRole(empCfg.get("role", "emp").asString(), empInfo.empRole)
				&& findRole(empCfg.get("anti_nuke", "anti_nuke").asString(), empInfo.antiNukeRole);
		empInfo.empableFlag = circuit->GetGame()->GetCategoriesFlag(
				empCfg.get("category", "EMPABLE").asString().c_str());
		empInfo.declineRate = empCfg.get("decline_rate", 40.f).asFloat();
		if (empInfo.declineRate < 1.f) {
			empInfo.declineRate = 40.f;
		}
		empInfo.minStunSeconds = empCfg.get("min_stun", 5.f).asFloat();
		empInfo.mobileMaxAge = empCfg.get("mobile_max_age", 30).asInt() * FRAMES_PER_SEC;
		empInfo.minTargets = std::max(1, empCfg.get("min_targets", 1).asInt());
		empInfo.structuresFirst = empCfg.get("structures_first", true).asBool();
		empInfo.shieldsSecond = empCfg.get("shields_second", true).asBool();
		empInfo.structuresFirstMinCost = empCfg.get("structures_first_min_cost", 1500.f).asFloat();
		empInfo.isEnabled = isRoles && (empInfo.empableFlag != 0);
		circuit->LOG("CONFIG %s: emp %s | empable=0x%x declineRate=%.0f minStun=%.1fs mobileMaxAge=%is",
				cfgName.c_str(), empInfo.isEnabled ? "enabled" : "disabled",
				empInfo.empableFlag, empInfo.declineRate, empInfo.minStunSeconds,
				empInfo.mobileMaxAge / FRAMES_PER_SEC);
	}

	/*
	 * Bomber policy. Defaults keep the pre-policy behaviour recognisable:
	 * value ranking and the kill-feasibility filter always apply, the line
	 * formation only engages when a real cluster is present.
	 */
	const Json::Value& bomberCfg = root["bomber"];
	bomberInfo.isEnabled = bomberCfg.isNull() || bomberCfg.get("enabled", true).asBool();
	if (!bomberCfg.isNull()) {
		bomberInfo.killMargin = bomberCfg.get("kill_margin", 1.15f).asFloat();
		bomberInfo.focusCost = bomberCfg.get("focus_cost", 1500.f).asFloat();
		bomberInfo.areaMinTargets = std::max(2, bomberCfg.get("area_min_targets", 3).asInt());
		bomberInfo.areaRadius = bomberCfg.get("area_radius", 900.f).asFloat();
		bomberInfo.minSpacing = std::max(1.f, bomberCfg.get("min_spacing", 96.f).asFloat());
		bomberInfo.cleanupDistance = bomberCfg.get("cleanup_distance", 900.f).asFloat();
		bomberInfo.approachSamples = std::max(1, bomberCfg.get("approach_samples", 8).asInt());
		bomberInfo.approachRing = std::max(1.f, bomberCfg.get("approach_ring", 1200.f).asFloat());
		bomberInfo.groupMixedDefs = bomberCfg.get("group_mixed_defs", true).asBool();
	}
	circuit->LOG("CONFIG %s: bomber %s | killMargin=%.2f focusCost=%.0f areaMin=%i areaRadius=%.0f mixedDefs=%i",
			cfgName.c_str(), bomberInfo.isEnabled ? "enabled" : "disabled",
			bomberInfo.killMargin, bomberInfo.focusCost, bomberInfo.areaMinTargets,
			bomberInfo.areaRadius, int(bomberInfo.groupMixedDefs));

	const Json::Value& stockCfg = root["stockpile"];
	const Json::Value& nuclear = root["nuclear"];
	nuclearInfo.structuresOnly = nuclear.get("structures_only", true).asBool();
	nuclearInfo.repeatFrames = std::max(0, nuclear.get("repeat_seconds", 300).asInt()) * FRAMES_PER_SEC;
	nuclearInfo.repeatRadius = std::max(0.f, nuclear.get("repeat_radius", 0.f).asFloat());
	nuclearInfo.overnukeSilos = std::max(0, nuclear.get("overnuke_silos", 3).asInt());
	nuclearInfo.overnukeMin = std::max(1, nuclear.get("overnuke_min", 10).asInt());
	nuclearInfo.overnukeMax = std::max(nuclearInfo.overnukeMin, nuclear.get("overnuke_max", 25).asInt());
	nuclearInfo.overnukeScoutEvery = std::max(0, nuclear.get("overnuke_scout_every", 10).asInt());
	nuclearInfo.overnukeStock = nuclear.get("overnuke_stock", true).asBool();
	nuclearInfo.overnukeStockCap = std::max(1, nuclear.get("overnuke_stock_cap", 10).asInt());
	nuclearInfo.overnukeStockFrames = std::max(0, nuclear.get("overnuke_stock_seconds", 900).asInt()) * FRAMES_PER_SEC;
	nuclearInfo.overnukeFireBelowHealth = std::min(1.f, std::max(0.f, nuclear.get("overnuke_fire_below_health", 0.5f).asFloat()));
	nuclearInfo.overnukeTeamSilos = std::max(0, nuclear.get("overnuke_team_silos", 8).asInt());
	nuclearInfo.overnukeTeamMin = std::max(1, nuclear.get("overnuke_team_min", 15).asInt());
	nuclearInfo.overnukeTeamMax = std::max(nuclearInfo.overnukeTeamMin, nuclear.get("overnuke_team_max", 30).asInt());
	nuclearInfo.overnukeTier3Silos = std::max(0, nuclear.get("overnuke_tier3_silos", 0).asInt());
	nuclearInfo.overnukeTier3Min = std::max(1, nuclear.get("overnuke_tier3_min", 19).asInt());
	nuclearInfo.overnukeTier3Max = std::max(nuclearInfo.overnukeTier3Min, nuclear.get("overnuke_tier3_max", 25).asInt());
	nuclearInfo.overnukeFireAll = nuclear.get("overnuke_fire_all", false).asBool();
	nuclearInfo.antinukeFactorOrdinary = std::min(1.f, std::max(0.f, nuclear.get("antinuke_factor", 0.70f).asFloat()));
	nuclearInfo.antinukeFactorOvernuke = std::min(1.f, std::max(0.f, nuclear.get("antinuke_factor_overnuke", 0.85f).asFloat()));
	nuclearInfo.antinukeFloor = std::min(1.f, std::max(0.f, nuclear.get("antinuke_floor", 0.05f).asFloat()));
	nuclearInfo.coveredMargin = std::max(0.f, nuclear.get("antinuke_margin", 64.f).asFloat());
	nuclearInfo.blastKill = nuclear.get("blast_kill", true).asBool();
	nuclearInfo.strikeFactor = std::min(1.f, std::max(0.f, nuclear.get("strike_factor", 0.33f).asFloat()));
	nuclearInfo.strikeWindowFrames = std::max(1, nuclear.get("strike_window_seconds", 60).asInt()) * FRAMES_PER_SEC;
	nuclearInfo.interceptPresumeRadius = std::max(0.f, nuclear.get("intercept_presume_radius", 2000.f).asFloat());
	nuclearInfo.interceptPresumeFrames = std::max(0, nuclear.get("intercept_presume_seconds", 600).asInt()) * FRAMES_PER_SEC;
	nuclearInfo.volumeFactor = std::max(0.f, nuclear.get("blast_volume_factor", 0.86f).asFloat());
	nuclearInfo.mobileAntiMemoryFrames = std::max(0, nuclear.get("mobile_antinuke_memory_seconds", 360).asInt()) * FRAMES_PER_SEC;
	nuclearInfo.mobileAntiPatrolFrames = std::max(0, nuclear.get("mobile_antinuke_patrol_seconds", 120).asInt()) * FRAMES_PER_SEC;
	nuclearInfo.mobileAntiMerge = std::min(1.f, std::max(0.05f, nuclear.get("mobile_antinuke_merge", 0.30f).asFloat()));
	circuit->LOG("CONFIG %s: nuclear mobile antinuke memory=%is patrol=%is merge=%.2f",
			cfgName.c_str(), nuclearInfo.mobileAntiMemoryFrames / FRAMES_PER_SEC,
			nuclearInfo.mobileAntiPatrolFrames / FRAMES_PER_SEC, nuclearInfo.mobileAntiMerge);
	circuit->LOG("CONFIG %s: nuclear antinuke factor=%.2f overnuke factor=%.2f (per covering antinuke) floor=%.2f margin=%.0f",
			cfgName.c_str(), nuclearInfo.antinukeFactorOrdinary, nuclearInfo.antinukeFactorOvernuke,
			nuclearInfo.antinukeFloor, nuclearInfo.coveredMargin);
	circuit->LOG("CONFIG %s: overnuke silos=%i roll=%i..%i team(silos=%i roll=%i..%i) tier3(silos=%i roll=%i..%i) fireAll=%i scoutEvery=%i stock=%i cap=%i timeout=%is fireBelowHealth=%.2f",
			cfgName.c_str(), nuclearInfo.overnukeSilos, nuclearInfo.overnukeMin, nuclearInfo.overnukeMax,
			nuclearInfo.overnukeTeamSilos, nuclearInfo.overnukeTeamMin, nuclearInfo.overnukeTeamMax,
			nuclearInfo.overnukeTier3Silos, nuclearInfo.overnukeTier3Min, nuclearInfo.overnukeTier3Max, int(nuclearInfo.overnukeFireAll),
			nuclearInfo.overnukeScoutEvery, int(nuclearInfo.overnukeStock), nuclearInfo.overnukeStockCap,
			nuclearInfo.overnukeStockFrames / FRAMES_PER_SEC, nuclearInfo.overnukeFireBelowHealth);
	if (!stockCfg.isNull()) {
		stockInfo.patienceSeconds = std::max(0.f, stockCfg.get("patience_seconds", 240.f).asFloat());
		stockInfo.minFraction = std::min(1.f, std::max(0.f, stockCfg.get("min_fraction", 0.25f).asFloat()));
		stockInfo.fullFireCount = std::max(0, stockCfg.get("full_fire_count", 2).asInt());
		stockInfo.launcherMobileMaxAge = std::max(0, stockCfg.get("launcher_mobile_max_age", 0).asInt()) * FRAMES_PER_SEC;
		stockInfo.launcherMaxDrift = std::max(0.f, stockCfg.get("launcher_max_drift", 0.5f).asFloat());
		stockInfo.launcherRecheckFrames = std::max(1, int(stockCfg.get("launcher_recheck_seconds", 1.f).asFloat() * FRAMES_PER_SEC));
		stockInfo.launcherMinTargets = std::max(1, stockCfg.get("launcher_min_targets", 1).asInt());
		stockInfo.launcherStructuresFirst = stockCfg.get("launcher_structures_first", false).asBool();
	}
	circuit->LOG("CONFIG %s: stockpile patience=%.0fs minFraction=%.2f fullFireCount=%i launcher(maxAge=%is minTargets=%i structuresFirst=%i maxDrift=%.2f recheck=%if)",
			cfgName.c_str(), stockInfo.patienceSeconds, stockInfo.minFraction, stockInfo.fullFireCount,
			stockInfo.launcherMobileMaxAge / FRAMES_PER_SEC, stockInfo.launcherMinTargets, int(stockInfo.launcherStructuresFirst),
			stockInfo.launcherMaxDrift, stockInfo.launcherRecheckFrames);

	/*
	 * Mobile sensor escort. Reuses the same "jammer" and "radar" role tags the
	 * pulse policy uses to find its targets: a def worth pulsing on the enemy
	 * side is a def worth rationing on ours.
	 */
	const Json::Value& sensorCfg = root["sensor"];
	sensorInfo.isEnabled = false;
	if (sensorCfg.isNull() || sensorCfg.get("enabled", true).asBool()) {
		auto orRole = [&roleNames, &cfgName, this](const std::string& name, CCircuitDef::RoleM& out) {
			auto it = roleNames.find(name);
			if (it == roleNames.end()) {
				circuit->LOG("CONFIG %s: sensor unknown role '%s'", cfgName.c_str(), name.c_str());
				return false;
			}
			out |= CCircuitDef::GetMask(it->second.type);
			return true;
		};
		sensorInfo.sensorRole = 0;
		bool isRoles = orRole(sensorCfg.get("jammer", "jammer").asString(), sensorInfo.sensorRole);
		isRoles &= orRole(sensorCfg.get("radar", "radar").asString(), sensorInfo.sensorRole);
		sensorInfo.maxPerSquad = std::max(1, sensorCfg.get("max_per_squad", 1).asInt());
		sensorInfo.topCandidates = std::max(1, sensorCfg.get("top_candidates", 3).asInt());
		sensorInfo.rebalance = sensorCfg.get("rebalance", true).asBool();
		sensorInfo.isEnabled = isRoles;
	}
	circuit->LOG("CONFIG %s: sensor escort %s | maxPerSquad=%i topCandidates=%i rebalance=%i",
			cfgName.c_str(), sensorInfo.isEnabled ? "enabled" : "disabled",
			sensorInfo.maxPerSquad, sensorInfo.topCandidates, int(sensorInfo.rebalance));

	/*
	 * D-352 commander snipe: see SCommSnipeInfo. "units" are def names that
	 * always take part; "min_tech" adds every armed, mobile, non-builder def
	 * at that BAR techlevel or above (0 adds none). Aircraft only with "air".
	 */
	const Json::Value& snipeCfg = root["commander_snipe"];
	commSnipeInfo.isEnabled = false;
	commSnipeInfo.defs.clear();
	if (!snipeCfg.isNull() && snipeCfg.get("enabled", true).asBool()) {
		const float minTech = snipeCfg.get("min_tech", 3.f).asFloat();
		const bool withAir = snipeCfg.get("air", false).asBool();
		std::set<std::string> names;
		for (const auto& name : snipeCfg["units"]) names.insert(name.asString());
		for (CCircuitDef& d : circuit->GetCircuitDefs()) {
			if (names.count(d.GetDef()->GetName()) > 0) {
				commSnipeInfo.defs.insert(d.GetId());
				continue;
			}
			if (minTech <= 0.f || !d.IsMobile() || d.IsRoleComm() || d.IsBuilder()
				|| !(d.HasSurfToLand() || d.HasSubToLand()) || (d.IsAbleToFly() && !withAir)) continue;
			const auto& cp = d.GetDef()->GetCustomParams();
			const auto level = cp.find("techlevel");
			if (level != cp.end() && std::atof(level->second.c_str()) >= minTech) commSnipeInfo.defs.insert(d.GetId());
		}
		commSnipeInfo.interval = std::max(1, snipeCfg.get("interval", 15).asInt());
		commSnipeInfo.acquireMargin = snipeCfg.get("acquire_margin", 64.f).asFloat();
		commSnipeInfo.releaseMargin = std::max(commSnipeInfo.acquireMargin, snipeCfg.get("release_margin", 200.f).asFloat());
		commSnipeInfo.isEnabled = !commSnipeInfo.defs.empty();
	}
	circuit->LOG("CONFIG %s: commander snipe %s | defs=%u interval=%i acquire=+%.0f release=+%.0f",
			cfgName.c_str(), commSnipeInfo.isEnabled ? "enabled" : "disabled", unsigned(commSnipeInfo.defs.size()),
			commSnipeInfo.interval, commSnipeInfo.acquireMargin, commSnipeInfo.releaseMargin);

	/*
	 * Artillery commander targets: see SArtyCommInfo. "units" are def names;
	 * "max_speed" is in elmos per second (a walking commander is ~37).
	 */
	const Json::Value& artyCommCfg = root["artillery_commander"];
	artyCommInfo.isEnabled = false;
	artyCommInfo.defs.clear();
	artyCommInfo.heavyMaxSqSpeed.clear();
	artyCommInfo.porcFirstDefs.clear();
	artyCommInfo.ghostDefs.clear();
	if (!artyCommCfg.isNull() && artyCommCfg.get("enabled", true).asBool()) {
		std::set<std::string> names;
		for (const auto& name : artyCommCfg["units"]) names.insert(name.asString());
		for (CCircuitDef& d : circuit->GetCircuitDefs()) {
			if (names.count(d.GetDef()->GetName()) > 0) artyCommInfo.defs.insert(d.GetId());
		}
		const float maxSpeed = std::max(0.f, artyCommCfg.get("max_speed", 12.f).asFloat()) / FRAMES_PER_SEC;
		artyCommInfo.maxSqSpeed = SQUARE(maxSpeed);
		// "heavy_units": enemy defs shot after commanders and before structures,
		// when moving at most "heavy_speed_fraction" of their own top speed.
		{
			std::set<std::string> porcNames;
			for (const auto& name : artyCommCfg["porc_first"]) porcNames.insert(name.asString());
			for (CCircuitDef& d : circuit->GetCircuitDefs()) {
				if (porcNames.count(d.GetDef()->GetName()) > 0) artyCommInfo.porcFirstDefs.insert(d.GetId());
			}
		}
		std::set<std::string> heavyNames;
		for (const auto& name : artyCommCfg["heavy_units"]) heavyNames.insert(name.asString());
		const float heavyFrac = utils::clamp(artyCommCfg.get("heavy_speed_fraction", 0.25f).asFloat(), 0.f, 1.f);
		// "heavy_min_speed" / "heavy_max_speed" (elmos/s) clamp each unit's limit;
		// max 0 means no cap.
		const float heavyMin = std::max(0.f, artyCommCfg.get("heavy_min_speed", 0.f).asFloat());
		const float heavyMax = std::max(0.f, artyCommCfg.get("heavy_max_speed", 0.f).asFloat());
		for (CCircuitDef& d : circuit->GetCircuitDefs()) {
			if (heavyNames.count(d.GetDef()->GetName()) > 0) {
				float limit = std::max(heavyMin, d.GetSpeed() * heavyFrac);
				if (heavyMax > 0.f) limit = std::min(limit, heavyMax);
				artyCommInfo.heavyMaxSqSpeed[d.GetId()] = SQUARE(limit / FRAMES_PER_SEC);
			}
		}
		std::set<std::string> ghostNames;
		for (const auto& name : artyCommCfg["ghost_units"]) ghostNames.insert(name.asString());
		for (CCircuitDef& d : circuit->GetCircuitDefs()) {
			if (ghostNames.count(d.GetDef()->GetName()) > 0) artyCommInfo.ghostDefs.insert(d.GetId());
		}
		artyCommInfo.ghostIdleFrames = int(std::max(0.f, artyCommCfg.get("ghost_idle_seconds", 10.f).asFloat()) * FRAMES_PER_SEC);
		artyCommInfo.lockEnabled = artyCommCfg.get("lock", true).asBool();
		artyCommInfo.lockMobiles = artyCommCfg.get("lock_mobiles", false).asBool();
		artyCommInfo.lockMargin = std::max(0.f, artyCommCfg.get("lock_margin", 150.f).asFloat());
		artyCommInfo.lockStepIn = std::max(0.f, artyCommCfg.get("lock_step_in", 100.f).asFloat());
		artyCommInfo.radarDots = artyCommCfg.get("radar_dots", true).asBool();
		artyCommInfo.isEnabled = !artyCommInfo.defs.empty() || !artyCommInfo.ghostDefs.empty();
	}
	circuit->LOG("CONFIG %s: artillery commander %s | defs=%u max_speed=%.1f heavy=%u ghost=%u idle=%i lock=%i mobiles=%i margin=%.0f step_in=%.0f radar_dots=%i",
			cfgName.c_str(), artyCommInfo.isEnabled ? "enabled" : "disabled", unsigned(artyCommInfo.defs.size()),
			std::sqrt(artyCommInfo.maxSqSpeed) * FRAMES_PER_SEC, unsigned(artyCommInfo.heavyMaxSqSpeed.size()),
			unsigned(artyCommInfo.ghostDefs.size()), artyCommInfo.ghostIdleFrames, int(artyCommInfo.lockEnabled),
			int(artyCommInfo.lockMobiles), artyCommInfo.lockMargin, artyCommInfo.lockStepIn, int(artyCommInfo.radarDots));

	/*
	 * Tactical launcher priority: see SLauncherPrioInfo. Def names; speeds in
	 * elmos per second.
	 */
	{
		const Json::Value& lpCfg = root["launcher_priority"];
		SLauncherPrioInfo& lp = launcherPrioInfo;
		lp = SLauncherPrioInfo();
		if (!lpCfg.isNull() && lpCfg.get("enabled", true).asBool()) {
			auto readDefs = [ai = circuit](const Json::Value& list, std::unordered_set<CCircuitDef::Id>& out) {
				std::set<std::string> names;
				for (const auto& name : list) names.insert(name.asString());
				for (CCircuitDef& d : ai->GetCircuitDefs()) {
					if (names.count(d.GetDef()->GetName()) > 0) out.insert(d.GetId());
				}
			};
			readDefs(lpCfg["units"], lp.defs);
			readDefs(lpCfg["primary"], lp.primary);
			lp.primaryShields = lpCfg.get("primary_shields", true).asBool();
			const float commSpeed = lpCfg.get("commander_max_speed", 12.f).asFloat();
			lp.commMaxSqSpeed = (commSpeed < 0.f) ? -1.f : SQUARE(commSpeed / FRAMES_PER_SEC);
			readDefs(lpCfg["tertiary"], lp.tertiary);
			if (lpCfg.get("tertiary_t3", true).asBool()) {
				for (CCircuitDef& d : circuit->GetCircuitDefs()) {
					const auto& params = d.GetDef()->GetCustomParams();
					auto it = params.find("techlevel");
					if ((it != params.end()) && (utils::string_to_int(it->second) >= 3)) lp.t3Defs.insert(d.GetId());
				}
			}
			lp.t3MaxSqSpeed = SQUARE(std::max(0.f, lpCfg.get("t3_max_speed", 3.f).asFloat()) / FRAMES_PER_SEC);
			readDefs(lpCfg["sync_units"], lp.syncDefs);
			readDefs(lpCfg["nano_first_units"], lp.nanoFirstDefs);
			lp.nanoPorcMargin = std::max(0.f, lpCfg.get("nano_porc_margin", 64.f).asFloat());
			readDefs(lpCfg["shield_first_units"], lp.shieldFirstDefs);
			readDefs(lpCfg["commander_first_units"], lp.commFirstDefs);
			lp.syncMaxWaitFrames = int(std::max(0.f, lpCfg.get("sync_max_wait_seconds", 150.f).asFloat()) * FRAMES_PER_SEC);
			lp.syncRecheckFrames = std::max(1, int(lpCfg.get("sync_recheck_seconds", 1.f).asFloat() * FRAMES_PER_SEC));
			// "sync_timing": {def: {"delay": [[dist, frames], ...], "flight": [[dist, frames], ...],
			//                       "delay_ready": frames, "ready_seconds": s}}
			const Json::Value& timingCfg = lpCfg["sync_timing"];
			if (timingCfg.isObject()) {
				auto readTable = [](const Json::Value& list) {
					std::vector<std::pair<float, float>> t;
					for (const auto& row : list) {
						if (row.isArray() && (row.size() >= 2)) t.push_back({row[0].asFloat(), row[1].asFloat()});
					}
					std::sort(t.begin(), t.end());
					return t;
				};
				for (const std::string& name : timingCfg.getMemberNames()) {
					CCircuitDef* d = circuit->GetCircuitDef(name.c_str());
					if (d == nullptr) continue;
					const Json::Value& tc = timingCfg[name];
					SLauncherPrioInfo::STiming tm;
					tm.delay = readTable(tc["delay"]);
					tm.flight = readTable(tc["flight"]);
					tm.delayReady = tc.get("delay_ready", -1.f).asFloat();
					tm.readyFrames = int(std::max(0.f, tc.get("ready_seconds", 0.f).asFloat()) * FRAMES_PER_SEC);
					if (!tm.delay.empty() && !tm.flight.empty()) lp.timing[d->GetId()] = tm;
				}
			}
			lp.syncSettleFrames = int(std::max(0.f, lpCfg.get("sync_settle_seconds", 9.f).asFloat()) * FRAMES_PER_SEC);
			lp.syncPendingMaxFrames = int(std::max(1.f, lpCfg.get("sync_pending_max_seconds", 20.f).asFloat()) * FRAMES_PER_SEC);
			lp.isEnabled = !lp.defs.empty();
		}
		circuit->LOG("CONFIG %s: launcher priority %s | defs=%u primary=%u shields=%i comm_speed=%.1f tertiary=%u t3=%u t3_speed=%.1f sync=%u wait=%is",
				cfgName.c_str(), lp.isEnabled ? "enabled" : "disabled", unsigned(lp.defs.size()), unsigned(lp.primary.size()),
				int(lp.primaryShields), (lp.commMaxSqSpeed < 0.f) ? -1.f : std::sqrt(lp.commMaxSqSpeed) * FRAMES_PER_SEC,
				unsigned(lp.tertiary.size()), unsigned(lp.t3Defs.size()), std::sqrt(lp.t3MaxSqSpeed) * FRAMES_PER_SEC,
				unsigned(lp.syncDefs.size()), lp.syncMaxWaitFrames / FRAMES_PER_SEC);
		circuit->LOG("CONFIG %s: launcher sync timing defs=%u", cfgName.c_str(), unsigned(lp.timing.size()));
	}

	/*
	 * Artillery snipe: see SArtySnipeInfo. Def names; distances in elmos,
	 * times in seconds.
	 */
	const Json::Value& snipeArtyCfg = root["artillery_snipe"];
	artySnipeInfo = SArtySnipeInfo();
	if (!snipeArtyCfg.isNull() && snipeArtyCfg.get("enabled", true).asBool()) {
		auto readDefs = [&](const char* key, std::unordered_set<CCircuitDef::Id>& out) {
			std::set<std::string> names;
			for (const auto& name : snipeArtyCfg[key]) names.insert(name.asString());
			for (CCircuitDef& d : circuit->GetCircuitDefs()) {
				if (names.count(d.GetDef()->GetName()) > 0) out.insert(d.GetId());
			}
		};
		readDefs("units", artySnipeInfo.defs);
		// Owner 2026-12-07: rally-only members (never start a snipe; recruited and called like the launchers)
		readDefs("join_units", artySnipeInfo.joinDefs);
		for (const CCircuitDef::Id id : artySnipeInfo.defs) artySnipeInfo.joinDefs.erase(id);  // a launcher is never only a joiner
		readDefs("threats", artySnipeInfo.threats);
		{
			int rank = 0;
			for (const auto& name : snipeArtyCfg["threats"]) {
				CCircuitDef* d = circuit->GetCircuitDef(name.asCString());
				if ((d != nullptr) && (artySnipeInfo.threatRank.count(d->GetId()) == 0)) {
					artySnipeInfo.threatRank[d->GetId()] = rank;
				}
				++rank;
			}
		}
		// Owner 2026-11-24: equal tiers, nearest first inside a tier
		// (Pulsar = Bulwark = Bastion, then Persecutor = Rattlesnake = Eviscerator).
		if (snipeArtyCfg["fallback_tiers"].isArray()) {
			artySnipeInfo.threatRank.clear();
			int tier = 0;
			for (const auto& names : snipeArtyCfg["fallback_tiers"]) {
				for (const auto& name : names) {
					CCircuitDef* d = circuit->GetCircuitDef(name.asCString());
					if (d != nullptr) artySnipeInfo.threatRank[d->GetId()] = tier;
				}
				++tier;
			}
		}
		artySnipeInfo.syncHoldBand = std::max(0.f, snipeArtyCfg.get("sync_hold_band", 150.f).asFloat());
		// 2026-11-30 (SD-129 Pulsars): synced-volley waves at the hold ring.
		artySnipeInfo.syncWaveMin = std::max(3, snipeArtyCfg.get("sync_wave_min", 6).asInt());
		artySnipeInfo.syncWaveBand = std::max(0.f, snipeArtyCfg.get("sync_wave_band", 500.f).asFloat());
		artySnipeInfo.syncWaveWaitFrames = std::max(0, int(snipeArtyCfg.get("sync_wave_wait_seconds", 20.f).asFloat() * FRAMES_PER_SEC));
		artySnipeInfo.syncJoinEngaged = std::max(0, snipeArtyCfg.get("sync_join_engaged", 2).asInt());
		artySnipeInfo.callRadius = std::max(0.f, snipeArtyCfg.get("call_radius", 400.f).asFloat());
		// Owner 2026-11-30: the launcher that starts a snipe calls within call_first_radius,
		// every launcher that joined it within call_radius.
		artySnipeInfo.callFirstRadius = std::max(0.f, snipeArtyCfg.get("call_first_radius", 750.f).asFloat());
		artySnipeInfo.startRadius = std::max(0.f, snipeArtyCfg.get("start_radius", 2000.f).asFloat());
		readDefs("direct_threats", artySnipeInfo.directThreats);
		readDefs("ghost_mid", artySnipeInfo.ghostMid);  // owner 2026-11-25
		artySnipeInfo.ghostVolleysMid = std::max(1, snipeArtyCfg.get("ghost_volleys_mid", 2).asInt());
		readDefs("porc", artySnipeInfo.porc);
		artySnipeInfo.avoidOtherPorc = snipeArtyCfg.get("avoid_other_porc", true).asBool();
		artySnipeInfo.threatMargin = std::max(0.f, snipeArtyCfg.get("threat_margin", 100.f).asFloat());
		artySnipeInfo.triggerDistance = std::max(0.f, snipeArtyCfg.get("trigger_distance", 700.f).asFloat());
		artySnipeInfo.porcRadius = std::max(0.f, snipeArtyCfg.get("porc_radius", 1600.f).asFloat());
		artySnipeInfo.prepFraction = utils::clamp(snipeArtyCfg.get("prep_range_fraction", 0.99f).asFloat(), 0.5f, 1.f);
		artySnipeInfo.snipeFraction = utils::clamp(snipeArtyCfg.get("snipe_range_fraction", 0.99f).asFloat(), 0.5f, 1.f);
		artySnipeInfo.volleys = std::max(1, snipeArtyCfg.get("volleys", 3).asInt());
		artySnipeInfo.ghostVolleysOther = std::max(1, snipeArtyCfg.get("ghost_volleys_other", 1).asInt());
		artySnipeInfo.spamRetreat = snipeArtyCfg.get("spam_retreat", true).asBool();
		artySnipeInfo.spamRetreatDistance = std::max(100.f, snipeArtyCfg.get("spam_retreat_distance", 500.f).asFloat());
		artySnipeInfo.spamRetreatQuietFrames = int(std::max(1.f, snipeArtyCfg.get("spam_retreat_quiet_seconds", 4.f).asFloat()) * FRAMES_PER_SEC);
		artySnipeInfo.volleyRetreatWaitFrames = int(std::max(0.f, snipeArtyCfg.get("spam_retreat_volley_wait_seconds", 6.f).asFloat()) * FRAMES_PER_SEC);
		artySnipeInfo.holdBeforeMove = snipeArtyCfg.get("hold_before_move", true).asBool();
		artySnipeInfo.radarDriftPad = snipeArtyCfg.get("radar_drift_pad", true).asBool();
		artySnipeInfo.radarKeepFrames = int(std::max(0.f, snipeArtyCfg.get("radar_keep_seconds", 3.f).asFloat()) * FRAMES_PER_SEC);
		artySnipeInfo.fieldFrames = std::max(1, snipeArtyCfg.get("field_rebuild_frames", 15).asInt());
		artySnipeInfo.targetingFacilityDefs.clear();
		for (CCircuitDef& tdef : circuit->GetCircuitDefs()) {
			if (tdef.GetDef()->IsTargetingFacility()) artySnipeInfo.targetingFacilityDefs.push_back(tdef.GetId());
		}
		artySnipeInfo.visibleMaxVolleys = std::max(0, snipeArtyCfg.get("visible_max_volleys", 0).asInt());
		auto seconds = [&](const char* key, float def) {
			return int(std::max(0.f, snipeArtyCfg.get(key, def).asFloat()) * FRAMES_PER_SEC);
		};
		artySnipeInfo.confirmFrames = seconds("confirm_delay_seconds", 3.f);
		artySnipeInfo.repeatFrames = seconds("repeat_seconds", 60.f);
		artySnipeInfo.stageFrames = std::max(FRAMES_PER_SEC * 10, seconds("stage_max_seconds", 60.f));
		artySnipeInfo.holdMargin = std::max(0.f, snipeArtyCfg.get("hold_margin", 150.f).asFloat());
		artySnipeInfo.groupWaitFrames = seconds("group_wait_seconds", 240.f);
		artySnipeInfo.minGroup = std::max(1, snipeArtyCfg.get("min_group", 3).asInt());
		artySnipeInfo.closeMinRange = std::max(0.f, snipeArtyCfg.get("close_in_min_range", 1290.f).asFloat());
		artySnipeInfo.groupSettleFrames = seconds("group_settle_seconds", 10.f);
		artySnipeInfo.groupGoFrames = seconds("group_go_seconds", 30.f);
		artySnipeInfo.doubleHeavyOverlap = utils::clamp(snipeArtyCfg.get("double_heavy_overlap", 0.5f).asFloat(), 0.f, 1.f);
		artySnipeInfo.recruitRadius = std::max(0.f, snipeArtyCfg.get("recruit_radius", 500.f).asFloat());
		artySnipeInfo.isEnabled = !artySnipeInfo.defs.empty()
				&& (!artySnipeInfo.threats.empty() || !artySnipeInfo.directThreats.empty());
	}
	circuit->LOG("CONFIG %s: artillery snipe %s | defs=%u join=%u threats=%u direct=%u porc=%u margin=%.0f trigger=%.0f volleys=%i",
			cfgName.c_str(), artySnipeInfo.isEnabled ? "enabled" : "disabled", unsigned(artySnipeInfo.defs.size()),
			unsigned(artySnipeInfo.joinDefs.size()),
			unsigned(artySnipeInfo.threats.size()), unsigned(artySnipeInfo.directThreats.size()),
			unsigned(artySnipeInfo.porc.size()),
			artySnipeInfo.threatMargin, artySnipeInfo.triggerDistance, artySnipeInfo.volleys);

	const Json::Value& porc = root["porcupine"];
	preventCount = porc.get("prevent", 1).asUInt();
	const Json::Value& amount = porc["amount"];
	const Json::Value& amOff = amount["offset"];
	const Json::Value& amFac = amount["factor"];
	const Json::Value& amMap = amount["map"];
	const float minOffset = amOff.get((unsigned)0, -0.2f).asFloat();
	const float maxOffset = amOff.get((unsigned)1, 0.2f).asFloat();
	const float offset = (float)rand() / RAND_MAX * (maxOffset - minOffset) + minOffset;
	const float minFactor = amFac.get((unsigned)0, 2.0f).asFloat();
	const float maxFactor = amFac.get((unsigned)1, 1.0f).asFloat();
	const float minMap = amMap.get((unsigned)0, 8.0f).asFloat();
	const float maxMap = amMap.get((unsigned)1, 24.0f).asFloat();
	const float mapSize = (circuit->GetMap()->GetWidth() / 64) * (circuit->GetMap()->GetHeight() / 64);
	amountFactor = (maxFactor - minFactor) / (SQUARE(maxMap) - SQUARE(minMap)) * (mapSize - SQUARE(minMap)) + minFactor + offset;
//	amountFactor = std::max(amountFactor, 0.f);

	CMaskHandler& sideMasker = circuit->GetGameAttribute()->GetSideMasker();
	sideInfos.resize(sideMasker.GetMasks().size());
	for (const auto& kv : sideMasker.GetMasks()) {
		SSideInfo& sideInfo = sideInfos[kv.second.type];
		const Json::Value& defs = porc["unit"][kv.first];
		std::vector<CCircuitDef*> defenderDefs;
		defenderDefs.reserve(defs.size());
		for (const Json::Value& def : defs) {
			CCircuitDef* cdef = circuit->GetCircuitDef(def.asCString());
			if (cdef == nullptr) {
				circuit->LOG("CONFIG %s: has unknown UnitDef '%s'", cfgName.c_str(), def.asCString());
			} else {
				cdef->AddAttribute(ATTR_TYPE(FENCE));
				defenderDefs.push_back(cdef);
			}
		}
		const Json::Value& land = porc["land"];
		sideInfo.landDefenders.reserve(land.size());
		for (const Json::Value& idx : land) {
			unsigned index = idx.asUInt();
			if (index < defenderDefs.size()) {
				sideInfo.landDefenders.push_back(defenderDefs[index]);
			}
		}
		const Json::Value& watr = porc["water"];
		sideInfo.waterDefenders.reserve(watr.size());
		for (const Json::Value& idx : watr) {
			unsigned index = idx.asUInt();
			if (index < defenderDefs.size()) {
				sideInfo.waterDefenders.push_back(defenderDefs[index]);
			}
		}

		const Json::Value& base = porc["base"];
		sideInfo.baseDefence.reserve(base.size());
		for (const Json::Value& pair : base) {
			unsigned index = pair.get((unsigned)0, -1).asUInt();
			if (index >= defenderDefs.size()) {
				continue;
			}
			int frame = pair.get((unsigned)1, 0).asInt() * FRAMES_PER_SEC;
			sideInfo.baseDefence.emplace_back(defenderDefs[index], frame);
		}
		auto compare = [](const std::pair<CCircuitDef*, int>& d1, const std::pair<CCircuitDef*, int>& d2) {
			return d1.second > d2.second;
		};
		std::sort(sideInfo.baseDefence.begin(), sideInfo.baseDefence.end(), compare);

		const Json::Value& super = porc["superweapon"];
		const Json::Value& items = super["unit"][kv.first];
		const Json::Value& probs = super["weight"];
		sideInfo.superInfos.reserve(items.size());
		for (unsigned i = 0; i < items.size(); ++i) {
			CCircuitDef* cdef = circuit->GetCircuitDef(items[i].asCString());
			if (cdef == nullptr) {
				circuit->LOG("CONFIG %s: has unknown UnitDef '%s'", cfgName.c_str(), items[i].asCString());
				continue;
			}
			cdef->SetMainRole(ROLE_TYPE(SUPER));  // override mainRole
			cdef->AddEnemyRole(ROLE_TYPE(SUPER));
			cdef->AddRole(ROLE_TYPE(SUPER));
			const float weight = probs.get(i, 1.f).asFloat();
			sideInfo.superInfos.emplace_back(cdef, weight);
		}

		const Json::Value& walls = porc["wall"][kv.first];
		sideInfo.wallDefs.reserve(walls.size());
		for (unsigned i = 0; i < walls.size(); ++i) {
			CCircuitDef* cdef = circuit->GetCircuitDef(walls[i].asCString());
			if (cdef == nullptr) {
				circuit->LOG("CONFIG %s: has unknown UnitDef '%s'", cfgName.c_str(), walls[i].asCString());
				continue;
			}
			sideInfo.wallDefs.push_back(cdef);
		}
		const Json::Value& chokes = porc["choke"][kv.first];
		sideInfo.chokeDefs.reserve(chokes.size());
		for (unsigned i = 0; i < chokes.size(); ++i) {
			CCircuitDef* cdef = circuit->GetCircuitDef(chokes[i].asCString());
			if (cdef == nullptr) {
				circuit->LOG("CONFIG %s: has unknown UnitDef '%s'", cfgName.c_str(), chokes[i].asCString());
				continue;
			}
			sideInfo.chokeDefs.push_back(cdef);
		}

		const std::string& defName = porc["default"].get(kv.first, "").asString();
		sideInfo.defaultPorc = circuit->GetCircuitDef(defName.c_str());
		if (sideInfo.defaultPorc == nullptr) {
			sideInfo.defaultPorc = circuit->GetEconomyManager()->GetSideInfos()[kv.second.type].defaultDef;
		}
	}
}

void CMilitaryManager::InitEconomyScores(const std::vector<CCircuitDef*>&& builders)
{
	auto scoreFunc = [](CCircuitDef* cdef, const SSensorExt& data) {
		return M_PI * SQUARE(data.radius) / cdef->GetCostM();  // area / cost
//		return data.radius - cdef->GetCostM() * 0.1f;  // absolutely no physical meaning
	};
	radarDefs.Init(builders, [scoreFunc](CCircuitDef* cdef, SSensorExt& data) {
		data.radius = cdef->GetDef()->GetRadarRadius();
		return scoreFunc(cdef, data);
	});
	sonarDefs.Init(builders, [scoreFunc](CCircuitDef* cdef, SSensorExt& data) {
		data.radius = cdef->GetDef()->GetSonarRadius();
		return scoreFunc(cdef, data);
	});
}

void CMilitaryManager::InitMilitary()
{
	// Owner 2026-11-24: battle squads, opt-in by behaviour.json "squad_formations".
	battleSquads = std::make_unique<CBattleSquads>(circuit, this);
	battleSquads->ReadConfig(circuit->GetSetupManager()->GetConfig());

	CMetalManager* metalMgr = circuit->GetMetalManager();
	const CMetalData::Clusters& clusters = metalMgr->GetClusters();

	scoutPoints.resize(clusters.size(), SScoutPoint{0, 0, 0, 0, nullptr});

	CSetupManager::StartFunc subinit = [this, &clusters](const AIFloat3& pos) {
		std::vector<int> sortedIdxs;
		sortedIdxs.reserve(scoutPoints.size());
		for (unsigned int i = 0; i < scoutPoints.size(); ++i) {
			sortedIdxs.push_back(i);
		}
		std::sort(sortedIdxs.begin(), sortedIdxs.end(), [&pos, &clusters](int a, int b) {
			return pos.SqDistance2D(clusters[a].position) > pos.SqDistance2D(clusters[b].position);
		});
		for (unsigned int i = 0; i < scoutPoints.size(); ++i) {
			scoutPoints[sortedIdxs[i]].scouted = i;  // enforce scouting distant areas first
		}

		DiceBigGun();

		CScheduler* scheduler = circuit->GetScheduler().get();
		const int interval = 4;
		const int offset = circuit->GetSkirmishAIId() % interval;
        scheduler->RunJobEvery(CScheduler::GameJob([this]() {
            UpdateExternalControl();
            UpdateIdle();
        }), interval, offset + 0);
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::Update, this), 1/*interval / 2*/, offset + 1);
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateDefenceTasks, this), FRAMES_PER_SEC * 5, offset + 2);
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateSensorGuards, this), FRAMES_PER_SEC * 5, offset + 3);
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateDebugGoal, this), FRAMES_PER_SEC * 2, offset + 1);
		if (launcherPrioInfo.isEnabled && !launcherPrioInfo.timing.empty()) {
			// same-impact volleys: timed orders are given on their exact frame
			scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateSyncOrders, this), 1, 0);
		}
		if (commSnipeInfo.isEnabled) {
			scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateCommanderSnipe, this),
					commSnipeInfo.interval, offset + 2);
		}
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateDroneAA, this), FRAMES_PER_SEC, offset + 3);  // owner 2026-11-08: T1.5 re-order, retreat
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateSpamFireHold, this),
				FRAMES_PER_SEC / 2, offset + 4);
		// Owner 2026-11-08: shared Mace/Thug/Satyr/Aggravator/Rocketeer/Ballista micro.
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateAssaultMicro, this),
				FRAMES_PER_SEC / 2, offset + 5);
		// Owner 2026-12-07: Juggernaut/Titan engage at their beam laser (behaviour "engage_weapon").
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateEngageMicro, this),
				FRAMES_PER_SEC / 2, offset + 7);
		// Owner 2026-11-23: stealth dodge, every 3 frames (a 60-100 elmo/s raider
		// closes ~8 elmos between checks; the script's 1 Hz tick let it close ~100).
		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::UpdateStealthDodge, this), 3, offset % 3);

		// Owner 2026-11-24: battle squads; each squad decides once per its template's period.
		scheduler->RunJobEvery(CScheduler::GameJob([this]() { if (battleSquads) battleSquads->Update(); }),
				CBattleSquads::UPDATE_FRAMES, offset + 6);

		scheduler->RunJobEvery(CScheduler::GameJob(&CMilitaryManager::Watchdog, this),
								FRAMES_PER_SEC * 60,
								circuit->GetSkirmishAIId() * WATCHDOG_COUNT + 12);
	};

	circuit->GetSetupManager()->ExecOnFindStart(subinit);
}

int CMilitaryManager::UnitCreated(CCircuitUnit* unit, CCircuitUnit* builder)
{
	auto search = createdHandler.find(unit->GetCircuitDef()->GetId());
	if (search != createdHandler.end()) {
		search->second(unit, builder);
	}

	return 0; //signaling: OK
}

int CMilitaryManager::UnitFinished(CCircuitUnit* unit)
{
	auto search = finishedHandler.find(unit->GetCircuitDef()->GetId());
	if (search != finishedHandler.end()) {
		search->second(unit);
	}

	return 0; //signaling: OK
}

int CMilitaryManager::UnitIdle(CCircuitUnit* unit)
{
	auto search = idleHandler.find(unit->GetCircuitDef()->GetId());
	if (search != idleHandler.end()) {
		search->second(unit);
	}

	return 0; //signaling: OK
}

int CMilitaryManager::UnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	for (const auto& recovery : seaCasualtyRecoveries) {
		if (recovery->members.find(unit->GetId()) != recovery->members.end()) {
			recovery->NoteContact(circuit->GetLastFrame());
		}
	}
	DroneAAStrike(unit, attacker);  // owner 2026-11-04: light AA against drones hitting structures
	AirAttackHit(unit, attacker);   // owner 2026-11-30: capital-air hits on T3 heavies (fighter escort)
	auto search = damagedHandler.find(unit->GetCircuitDef()->GetId());
	if (search != damagedHandler.end()) {
		search->second(unit, attacker);
	}

	return 0; //signaling: OK
}

int CMilitaryManager::UnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	if (battleSquads) battleSquads->UnitDestroyed(unit, circuit->GetLastFrame());  // owner 2026-11-24: the trade ledger
	DroneAAUnitDestroyed(unit, attacker);  // owner 2026-11-08: dead T1.5 site memory + re-order
	if (!airAtkHits.empty()) airAtkHits.erase(unit->GetId());  // owner 2026-11-30: air attacker ledger
	if (unit->GetCircuitDef()->IsAttrFence()) {
		UnmarkPorc(unit);
	}
	for (const auto& recovery : seaCasualtyRecoveries) {
		if (recovery->Destroy(unit->GetId())) {
			recovery->NoteContact(circuit->GetLastFrame());
		}
	}

	auto itgt = guardTasks.find(unit);
	if (itgt != guardTasks.end()) {
		CFGuardTask* guard = itgt->second;
		guardTasks.erase(itgt);  // D-089: the entry goes first; AbortTask cannot find this unit by id any more
		AbortTask(guard);
	}

	auto search = destroyedHandler.find(unit->GetCircuitDef()->GetId());
	if (search != destroyedHandler.end()) {
		search->second(unit, attacker);
	}

	return 0; //signaling: OK
}

// Owner 2026-11-30: air attacker ledger for the T3 heavy fighter escort (see header).
void CMilitaryManager::AirAttackWatch(CCircuitDef* victim, CCircuitDef* attacker)
{
	if ((victim == nullptr) || (attacker == nullptr)) return;
	airAtkVictimDefs.insert(victim->GetId());
	airAtkAttackerDefs.insert(attacker->GetId());
}

void CMilitaryManager::AirAttackHit(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	if ((unit == nullptr) || (attacker == nullptr) || airAtkVictimDefs.empty()) return;
	const CCircuitDef* udef = unit->GetCircuitDef();
	const CCircuitDef* adef = attacker->GetCircuitDef();
	if ((udef == nullptr) || (adef == nullptr)
		|| (airAtkVictimDefs.count(udef->GetId()) == 0) || (airAtkAttackerDefs.count(adef->GetId()) == 0)) return;
	const int frame = circuit->GetLastFrame();
	auto& hits = airAtkHits[unit->GetId()];
	for (auto it = hits.begin(); it != hits.end();) {
		it = (frame - it->second > 60 * FRAMES_PER_SEC) ? hits.erase(it) : std::next(it);
	}
	if ((hits.size() >= 32) && (hits.find(attacker->GetId()) == hits.end())) return;
	hits[attacker->GetId()] = frame;
}

int CMilitaryManager::AirAttackers(ICoreUnit::Id unitId, int sinceFrame) const
{
	auto it = airAtkHits.find(unitId);
	if (it == airAtkHits.end()) return 0;
	int count = 0;
	for (const auto& kv : it->second) {
		if (kv.second >= sinceFrame) ++count;
	}
	return count;
}

int CMilitaryManager::AirAttackLast(ICoreUnit::Id unitId) const
{
	auto it = airAtkHits.find(unitId);
	if (it == airAtkHits.end()) return -1;
	int last = -1;
	for (const auto& kv : it->second) {
		last = std::max(last, kv.second);
	}
	return last;
}

IFighterTask* CMilitaryManager::Enqueue(const TaskF::SFightTask& ti)
{
	IFighterTask* task;

	switch (ti.type) {
		default:
		case IFighterTask::FightType::RALLY: {
//			CEconomyManager* economyMgr = circuit->GetEconomyManager();
//			float power = economyMgr->GetAvgMetalIncome() * economyMgr->GetEcoFactor() * 32.0f;
			task = new CRallyTask(this, /*power*/1);  // TODO: pass enemy's threat
		} break;
		case IFighterTask::FightType::GUARD: {
			auto it = guardTasks.find(ti.vip);
			if (it != guardTasks.end()) {
				if (ti.persistent) static_cast<CFGuardTask*>(it->second)->SetPersistent(true);
				return it->second;
			}
			task = new CFGuardTask(this, ti.vip, 1.0f, ti.persistent);
		} break;
		case IFighterTask::FightType::DEFEND: {
			const AIFloat3& pos = circuit->GetSetupManager()->GetBasePos();
			if (ti.check == IFighterTask::FightType::_SIZE_) {
				const float mod = (float)rand() / RAND_MAX * defenceMod.len + defenceMod.min;
				task = new CDefendTask(this, pos, ti.promote, ti.promote, ti.power, 1.0f / mod);
			} else {
				task = new CDefendTask(this, pos, ti.check, ti.promote, ti.power, 1.0f);
			}
		} break;
		case IFighterTask::FightType::SCOUT: {
			const float mod = (float)rand() / RAND_MAX * attackMod.len + attackMod.min;
			task = new CScoutTask(this, 0.75f / mod);
		} break;
		case IFighterTask::FightType::RAID: {
			const float mod = (float)rand() / RAND_MAX * attackMod.len + attackMod.min;
			task = new CRaidTask(this, raid.avg, 0.75f / mod);
		} break;
		case IFighterTask::FightType::ATTACK: {
			const float mod = (float)rand() / RAND_MAX * attackMod.len + attackMod.min;
			task = new CAttackTask(this, minAttackers, 0.8f / mod);
		} break;
		case IFighterTask::FightType::BOMB: {
			const float mod = (float)rand() / RAND_MAX * attackMod.len + attackMod.min;
			task = new CBombTask(this, 2.0f / mod);
		} break;
		case IFighterTask::FightType::ARTY: {
			task = new CArtilleryTask(this);
		} break;
		case IFighterTask::FightType::ENGAGE: {
			task = new CEngagementTask(this);
		} break;
		case IFighterTask::FightType::AA: {
			const float mod = (float)rand() / RAND_MAX * attackMod.len + attackMod.min;
			task = new CAntiAirTask(this, 1.0f / mod);
		} break;
		case IFighterTask::FightType::AH: {
			const float mod = (float)rand() / RAND_MAX * attackMod.len + attackMod.min;
			task = new CAntiHeavyTask(this, 2.0f / mod);
		} break;
		case IFighterTask::FightType::SUPPORT: {
			task = new CSupportTask(this);
		} break;
		case IFighterTask::FightType::SUPER: {
			task = new CSuperTask(this);
		} break;
		case IFighterTask::FightType::ROUTE: {
			task = new CRouteTask(this);  // script-owned waypoint route (Spam::)
		} break;
		case IFighterTask::FightType::FERRY: {
			task = new CFerryTask(this);  // script-owned transport ferry (Team::Ferry)
		} break;
		case IFighterTask::FightType::WAVE: {
			task = new CAirWaveTask(this);  // script-planned bomber wave (AirWaves::)
		} break;
	}

	fightTasks[static_cast<IFighterTask::FT>(ti.type)].insert(task);
	updateTasks.push_back(task);
	TaskAdded(task);
	return task;
}

// Opt-in mechanism: precise power, no merging or unrelated-squad promotion.
// Policy owns admission, rally, deadline and cancellation. Ordinary Enqueue is
// unchanged, including its random draws. One cohort task uses the existing
// scheduler; no per-unit polling or new world scans (D-309).
IFighterTask* CMilitaryManager::EnqueueGather(const TaskF::SFightTask& ti, const AIFloat3& pos, int deadline)
{
    using FT = IFighterTask::FightType;
    if (ti.type != FT::DEFEND || (ti.promote != FT::RAID && ti.promote != FT::ATTACK)
        || !std::isfinite(ti.power) || ti.power <= 0.f || deadline < circuit->GetLastFrame()
        || !geom::is_valid(pos)) return nullptr;
    auto* task = new CDefendTask(this, pos, ti.promote, ti.promote, ti.power, 1.f, deadline);
    fightTasks[static_cast<IFighterTask::FT>(FT::DEFEND)].insert(task);
    updateTasks.push_back(task);
    TaskAdded(task);
    return task;
}

bool CMilitaryManager::SetGatherPower(IUnitTask* task, float power)
{
    auto* gather = dynamic_cast<CDefendTask*>(task);
    if (gather == nullptr || gather->IsDead() || gather->GetManager() != this
        || !gather->IsGather() || !std::isfinite(power) || power < 0.f) return false;
    gather->SetMaxPower(power); // zero releases survivors on their next promotion check
    return true;
}

bool CMilitaryManager::SetGatherFocus(IUnitTask* task, const AIFloat3& focus, float radius)
{
    auto* gather = dynamic_cast<CDefendTask*>(task);
    if (gather != nullptr && !gather->IsDead() && gather->GetManager() == this
        && gather->IsGather() && geom::is_valid(focus)
        && std::isfinite(radius) && radius >= 0.f) {
        gather->SetAttackFocus(focus, radius);
        return true;
    }
    // The SEA endpoint can move after the packet promotes. Refresh the
    // already-running ATTACK squad in place instead of rebuilding the fleet.
    auto* attack = dynamic_cast<CAttackTask*>(task);
    if (attack == nullptr || attack->IsDead() || attack->GetManager() != this
        || !geom::is_valid(focus)
        || !std::isfinite(radius) || radius < 0.f) return false;
    attack->SetAttackFocus(focus, radius);
    return true;
}

bool CMilitaryManager::SetGatherPosition(IUnitTask* task, const AIFloat3& pos)
{
	auto* gather = dynamic_cast<CDefendTask*>(task);
	if (gather == nullptr || gather->IsDead() || gather->GetManager() != this
		|| !gather->IsGather() || !geom::is_valid(pos)
		|| pos.x >= CTerrainManager::GetTerrainWidth() || pos.z >= CTerrainManager::GetTerrainHeight()) {
		return false;
	}
	gather->SetPosition(pos);
	return true;
}

bool CMilitaryManager::SetSquadSupportAsCombat(IUnitTask* task, bool enabled)
{
	auto* squad = dynamic_cast<CDefendTask*>(task);
	if (squad == nullptr || squad->IsGather() || squad->IsDead() || squad->GetManager() != this
		|| !squad->GetAssignees().empty()) return false;
	squad->SetSupportAsCombat(enabled);
	return true;
}

bool CMilitaryManager::IsSquadSupportAsCombat(const IUnitTask* task) const
{
	const auto* squad = dynamic_cast<const ISquadTask*>(task);
	return squad != nullptr && !squad->IsDead() && squad->GetManager() == this
		&& squad->TreatSupportAsCombat();
}

bool CMilitaryManager::SetSquadCasualtyRecovery(IUnitTask* task, const AIFloat3& home,
	float lossShare, float overfillShare, float regroupRadius, int moveSeconds,
	int quietSeconds)
{
	auto* squad = dynamic_cast<ISquadTask*>(task);
	if (squad == nullptr || squad->IsDead() || squad->GetManager() != this
		|| !squad->GetAssignees().empty()
		|| !geom::is_valid(home) || home.x >= CTerrainManager::GetTerrainWidth()
		|| home.z >= CTerrainManager::GetTerrainHeight()
		|| !std::isfinite(lossShare) || lossShare <= 0.f || lossShare > 1.f
		|| !std::isfinite(overfillShare) || overfillShare < 0.f
		|| !std::isfinite(regroupRadius) || regroupRadius <= 0.f
		|| moveSeconds <= 0 || quietSeconds <= 0) {
		return false;
	}
	const squad_recovery::SPolicy policy{true, lossShare, overfillShare,
		regroupRadius, moveSeconds, quietSeconds};
	std::shared_ptr<squad_recovery::SState> recovery;
	for (const auto& existing : seaCasualtyRecoveries) {
		// Active recovery may admit only its missing replacements. Once full,
		// late production gets a new inactive ledger and keeps its own mission.
		if ((!existing->active || existing->target<=0
				|| int(existing->members.size())<existing->target)
			&& existing->policy.SameAs(policy)
			&& geom::is_equal_pos(AIFloat3(existing->homeX, 0.f, existing->homeZ),
				home, SQUARE_SIZE * 8)) {
			recovery = existing;
			break;
		}
	}
	if (recovery == nullptr) {
		recovery = std::make_shared<squad_recovery::SState>();
		recovery->policy = policy;
		recovery->homeX = home.x;
		recovery->homeZ = home.z;
		seaCasualtyRecoveries.push_back(recovery);
	}
	squad->SetCasualtyRecovery(recovery);
	return true;
}

bool CMilitaryManager::SetSquadLargeFleetRecovery(IUnitTask* task,
	int fleetShips, float lossShare)
{
	auto* squad=dynamic_cast<ISquadTask*>(task);
	if (squad==nullptr || squad->IsDead() || squad->GetManager()!=this
		|| squad->IsCasualtyRecoveryActive() || fleetShips<=0
		|| !std::isfinite(lossShare) || lossShare<=0.f || lossShare>1.f) return false;
	const auto& recovery=squad->GetCasualtyRecovery();
	if (recovery==nullptr || !recovery->policy.enabled) return false;
	recovery->policy.largeFleetShips=fleetShips;
	recovery->policy.largeFleetLossShare=lossShare;
	return true;
}

int CMilitaryManager::ClaimSquadCasualtyRecovery(ISquadTask* caller)
{
	if (caller == nullptr || caller->IsDead() || caller->GetManager() != this) return 0;
	const auto recovery = caller->GetCasualtyRecovery();
	if (recovery == nullptr || !recovery->active) return 0;

	int claimed = 0;
	const std::vector<int> memberIds(recovery->members.begin(), recovery->members.end());
	for (const int id : memberIds) {
		CCircuitUnit* unit = circuit->GetTeamUnit(id);
		if (unit == nullptr || unit->GetTask() == caller || !unit->GetCircuitDef()->IsMobile()
			|| unit->GetTask() == nullptr) continue;
		IUnitTask* current = unit->GetTask();
		const bool idle = current->GetType() == IUnitTask::Type::NIL
			|| current->GetType() == IUnitTask::Type::IDLE;
		ISquadTask* owner = dynamic_cast<ISquadTask*>(current);
		if (!idle && (owner == nullptr || owner->IsDead()
			|| owner->GetCasualtyRecovery() != recovery)) continue;
		AssignTask(unit, caller);
		++claimed;
	}
	return claimed;
}

bool CMilitaryManager::ReleaseSquadCasualtyRecovery(ISquadTask* caller,
	bool allowDispersed)
{
	if (caller == nullptr || caller->IsDead() || caller->GetManager() != this) return false;
	const auto recovery = caller->GetCasualtyRecovery();
	if (recovery == nullptr || !recovery->active
		|| (!allowDispersed && int(recovery->members.size()) < recovery->target)) return false;

	std::vector<CCircuitUnit*> units;
	std::vector<int> foreignMembers;
	units.reserve(recovery->members.size());
	CAttackTask* attack = dynamic_cast<CAttackTask*>(caller);
	const float releaseTarget = recovery->target;
	const float releaseCommitment = recovery->committed;
	float furthest = 0.f;
	const AIFloat3 home(recovery->rallyX >= 0.f ? recovery->rallyX : recovery->homeX,
		0.f, recovery->rallyZ >= 0.f ? recovery->rallyZ : recovery->homeZ);
	std::vector<std::pair<float,float>> positions;
	positions.reserve(recovery->members.size());
	for (const int id : recovery->members) {
		CCircuitUnit* unit = circuit->GetTeamUnit(id);
		auto* unitTask = unit == nullptr ? nullptr : unit->GetTask();
		auto* squad = dynamic_cast<ISquadTask*>(unitTask);
		const bool taskless = unitTask == nullptr
			|| unitTask->GetType() == IUnitTask::Type::NIL
			|| unitTask->GetType() == IUnitTask::Type::IDLE;
		const auto ownerRecovery = squad == nullptr ? std::shared_ptr<squad_recovery::SState>()
			: squad->GetCasualtyRecovery();
		const bool ownerMatches = squad != nullptr && !squad->IsDead()
			&& ownerRecovery != nullptr
			&& recovery->policy.SameAs(ownerRecovery->policy)
			&& std::abs(recovery->homeX-ownerRecovery->homeX)<=SQUARE_SIZE*8
			&& std::abs(recovery->homeZ-ownerRecovery->homeZ)<=SQUARE_SIZE*8;
		if (unit == nullptr || (!taskless && !ownerMatches)
			|| (!unit->GetCircuitDef()->IsMobile())) {
			if (!allowDispersed) return false;
			foreignMembers.push_back(id);
			continue;
		}
		const AIFloat3 pos=unit->GetPos(circuit->GetLastFrame());
		positions.emplace_back(pos.x,pos.z);
		furthest = std::max(furthest,
			std::sqrt(pos.SqDistance2D(home)));
		if (attack == nullptr && squad != nullptr) attack = dynamic_cast<CAttackTask*>(squad);
		units.push_back(unit);
	}
	const bool compact =
		squad_recovery::ChainConnected(positions,recovery->policy.regroupRadius);
	if (!compact && !allowDispersed) return false;
	if (units.empty()) return false;
	// The quiet fallback releases the surviving frozen squad even if a member
	// has since moved to another owner (sub patrol, transport, or player task).
	for (const int id : foreignMembers) recovery->Remove(id);
	if (attack == nullptr) {
		attack = dynamic_cast<CAttackTask*>(
			Enqueue(TaskF::Common(IFighterTask::FightType::ATTACK)));
		if (attack == nullptr || attack->IsDead()) return false;
		attack->SetSupportAsCombat(true);
		attack->CopyCasualtyRecoveryFrom(*caller);
	}
	if (attack == nullptr || attack->IsDead()) return false;
	auto mission = caller->GetNavalCombat();
	mission.defend = false;
	attack->SetNavalCombat(mission);

	// Transfer the complete validated fleet before clearing the latch. Every
	// replacement therefore joins the surviving attack task in one callback;
	// its next shared target query emits one coordinated advance, not a line
	// of independently promoted DEFEND tasks.
	const float target = releaseTarget;
	const float commitment = releaseCommitment;
	for (CCircuitUnit* unit : units) {
		if (unit->GetTask() != attack) AssignTask(unit, attack);
	}
	recovery->TryResume(true, allowDispersed);
	circuit->LOG(
		"SEA_RECOVERY: fleet resume live=%i target=%.0f committed=%.0f compact=%i furthest=%.0f attack=%i",
		int(recovery->members.size()), target, commitment, int(compact),
		furthest, attack->GetSeaDebugId());
	return true;
}

bool CMilitaryManager::GroupSquadStaticDefence(ISquadTask* caller)
{
	auto* attack=dynamic_cast<CAttackTask*>(caller);
	if (attack == nullptr || attack->IsDead() || attack->GetManager()!=this) return false;
	const auto recovery=attack->GetCasualtyRecovery();
	if (recovery == nullptr) return false;
	std::vector<CCircuitUnit*> units;
	units.reserve(CountSquadStaticDefenceShips(caller));
	const auto sameHarbor=[&recovery](const ISquadTask* squad) {
		const auto other=squad == nullptr ? std::shared_ptr<squad_recovery::SState>()
			: squad->GetCasualtyRecovery();
		return other != nullptr && other->policy.SameAs(recovery->policy)
			&& std::abs(other->homeX-recovery->homeX)<=SQUARE_SIZE*8
			&& std::abs(other->homeZ-recovery->homeZ)<=SQUARE_SIZE*8;
	};
	for (int type=int(IFighterTask::FightType::DEFEND);
		type<=int(IFighterTask::FightType::ATTACK);++type) {
		const auto& tasks=fightTasks[type];
		for (IFighterTask* task : tasks) {
			auto* squad=dynamic_cast<ISquadTask*>(task);
			if (squad == nullptr || squad->IsDead()
				|| !sameHarbor(squad)) continue;
			for (CCircuitUnit* unit : squad->GetAssignees()) {
				if (unit != nullptr) units.push_back(unit);
			}
		}
	}
	if (int(units.size())<attack->GetStaticDefenceMinimumShips()) return false;
	for (CCircuitUnit* unit : units) {
		if (unit->GetTask()!=attack) AssignTask(unit,attack);
	}
	circuit->LOG("[SEA][StaticDefence] grouped ships=%i attack=%i",
		int(units.size()),attack->GetSeaDebugId());
	return true;
}

int CMilitaryManager::CountSquadStaticDefenceShips(const ISquadTask* caller) const
{
	if (caller == nullptr || caller->IsDead()) return 0;
	const auto recovery=caller->GetCasualtyRecovery();
	if (recovery == nullptr) return 0;
	const auto sameHarbor=[&recovery](const ISquadTask* squad) {
		const auto other=squad == nullptr ? std::shared_ptr<squad_recovery::SState>()
			: squad->GetCasualtyRecovery();
		return other != nullptr && other->policy.SameAs(recovery->policy)
			&& std::abs(other->homeX-recovery->homeX)<=SQUARE_SIZE*8
			&& std::abs(other->homeZ-recovery->homeZ)<=SQUARE_SIZE*8;
	};
	int count=0;
	for (int type=int(IFighterTask::FightType::DEFEND);
		type<=int(IFighterTask::FightType::ATTACK);++type) {
		for (const IFighterTask* task : fightTasks[type]) {
			const auto* squad=dynamic_cast<const ISquadTask*>(task);
			if (squad != nullptr && !squad->IsDead()
				&& sameHarbor(squad)) count+=int(squad->GetAssignees().size());
		}
	}
	return count;
}

bool CMilitaryManager::SetSquadStaticDefencePolicy(IUnitTask* task,
	int minimumShips, float rangeMargin)
{
	auto* squad=dynamic_cast<ISquadTask*>(task);
	if (squad == nullptr || squad->IsDead() || squad->GetManager()!=this
		|| !squad->GetAssignees().empty() || minimumShips<=0
		|| !std::isfinite(rangeMargin) || rangeMargin<0.f) return false;
	squad->SetStaticDefencePolicy(minimumShips,rangeMargin);
	return true;
}

bool CMilitaryManager::SetSurfacePolicy(float range, float arrival, float damage, float radius,
		int window, int regroup, float fleetDamage)
{
	if (!(range > 0.f && range <= 1.f && arrival > 0.f && arrival < radius
			&& damage > 0.f && damage <= 1.f && std::isfinite(radius)
			&& window > 0 && window <= 60 && regroup > 0 && regroup <= 120)) return false;
	if (!(fleetDamage > 0.f && fleetDamage <= 1.f)) return false;
	surfacePolicy = {fleetDamage, range, arrival, damage, radius, window * FRAMES_PER_SEC, regroup * FRAMES_PER_SEC};
	return true;
}

bool CMilitaryManager::WithdrawSurface(IUnitTask* task, const AIFloat3& danger)
{
	auto* squad = dynamic_cast<ISquadTask*>(task);
	if (!squad || squad->IsDead() || squad->GetManager() != this || !geom::is_in_map(danger)) return false;
	return squad->WithdrawSurface(danger, danger);
}

bool CMilitaryManager::SetNavalStaticPolicy(bool enabled, bool seaOnly, float standoff,
	float keepOutMargin, int packShips, int ghostVolleys, float engageBand)
{
	// Owner 2026-12-16: one policy for every naval stand-off hull of this AI. Rejects values
	// that would make the rule meaningless rather than clamping them silently.
	if (!std::isfinite(standoff) || standoff <= 0.f || standoff > 1.f
		|| !std::isfinite(keepOutMargin) || keepOutMargin < 0.f
		|| !std::isfinite(engageBand) || engageBand < 0.f
		|| packShips < 0 || ghostVolleys < 0) return false;
	navalStaticPolicy.enabled = enabled;
	navalStaticPolicy.seaOnly = seaOnly;
	navalStaticPolicy.standoff = standoff;
	navalStaticPolicy.keepOutMargin = keepOutMargin;
	navalStaticPolicy.packShips = packShips;
	navalStaticPolicy.ghostVolleys = ghostVolleys;
	navalStaticPolicy.engageBand = engageBand;
	circuit->LOG("[SEA][StaticRule] policy enabled=%i seaOnly=%i standoff=%.2f keepOut=%.0f pack=%i ghostVolleys=%i engageBand=%.0f",
		int(enabled), int(seaOnly), standoff, keepOutMargin, packShips, ghostVolleys, engageBand);
	return true;
}

bool CMilitaryManager::SetNavalPackWave(float holdBand, float waveBand, int waitSeconds, int joinEngaged, int attackSeconds)
{
	// Owner 2026-12-17: the outranged pack's synced attack (control/kernel/NavalStaticRule.h,
	// ISquadTask::NavalPackWave), like the rocket artillery's synced volley on a heavy.
	if (!std::isfinite(holdBand) || holdBand < 0.f || !std::isfinite(waveBand) || waveBand < 0.f
		|| waitSeconds < 0 || joinEngaged < 0 || attackSeconds <= 0) return false;
	navalStaticPolicy.packHoldBand = holdBand;
	navalStaticPolicy.packWaveBand = waveBand;
	navalStaticPolicy.packWaitSeconds = waitSeconds;
	navalStaticPolicy.packJoinEngaged = joinEngaged;
	navalStaticPolicy.packAttackSeconds = attackSeconds;
	circuit->LOG("[SEA][StaticRule] pack wave hold=%.0f band=%.0f wait=%i join=%i attack=%i",
		holdBand, waveBand, waitSeconds, joinEngaged, attackSeconds);
	return true;
}

bool CMilitaryManager::SetSquadMinimumAttackShips(IUnitTask* task, int minimumShips)
{
	auto* squad=dynamic_cast<ISquadTask*>(task);
	if (squad == nullptr || squad->IsDead() || squad->GetManager()!=this
		|| !squad->GetAssignees().empty() || minimumShips<=0) return false;
	squad->SetMinimumAttackShips(minimumShips);
	return true;
}

bool CMilitaryManager::SetSquadAttackPermission(IUnitTask* task, bool enabled)
{
	auto* squad=dynamic_cast<CDefendTask*>(task);
	if (squad == nullptr || squad->IsDead() || squad->IsGather()
		|| squad->GetManager()!=this) return false;
	squad->SetAttackPermission(enabled);
	return true;
}

bool CMilitaryManager::SetSquadCombatRetreat(IUnitTask* task, bool enabled)
{
	auto* squad=dynamic_cast<ISquadTask*>(task);
	if (squad == nullptr || squad->IsDead() || squad->GetManager()!=this
		|| !squad->GetAssignees().empty()) return false;
	squad->SetCombatRetreat(enabled);
	return true;
}

bool CMilitaryManager::IsSquadCombatRetreat(const IUnitTask* task) const
{
	const auto* squad=dynamic_cast<const ISquadTask*>(task);
	return squad == nullptr || squad->IsDead() || squad->GetManager()!=this
		? true : squad->GetCombatRetreat();
}

bool CMilitaryManager::SetSquadNavalFormation(IUnitTask* task, int columns,
	float laneSpacing, float rowSpacing, float legLength)
{
	auto* squad=dynamic_cast<ISquadTask*>(task);
	if (squad == nullptr || squad->IsDead() || squad->GetManager()!=this
		|| !squad->GetAssignees().empty() || columns<=0 || columns>12
		|| !std::isfinite(laneSpacing) || laneSpacing<=0.f
		|| !std::isfinite(rowSpacing) || rowSpacing<=0.f
		|| !std::isfinite(legLength) || legLength<0.f) return false;
	squad->SetNavalFormation(columns,laneSpacing,rowSpacing,legLength);
	return true;
}

bool CMilitaryManager::SetScoutStaticAvoidance(IUnitTask* task, bool enabled,
	float margin)
{
	auto* scout=dynamic_cast<CScoutTask*>(task);
	if (scout == nullptr || scout->IsDead() || scout->GetManager()!=this
		|| !scout->GetAssignees().empty() || !std::isfinite(margin)
		|| margin<0.f) return false;
	scout->SetAvoidStaticDefences(enabled,margin);
	return true;
}

bool CMilitaryManager::SetNavalCombat(IUnitTask* task, const AIFloat3& home,
		float localRadius, float homeRadius, bool defend)
{
	if (task == nullptr || task->IsDead() || task->GetManager() != this
		|| !geom::is_valid(home) || home.x >= CTerrainManager::GetTerrainWidth()
		|| home.z >= CTerrainManager::GetTerrainHeight()
		|| !std::isfinite(localRadius) || localRadius <= 0.f
		|| !std::isfinite(homeRadius) || homeRadius <= 0.f) return false;
	auto* attack = dynamic_cast<CAttackTask*>(task);
	auto* gather = dynamic_cast<CDefendTask*>(task);
	if (attack == nullptr && gather == nullptr) return false;
	const SNavalCombat context{home, localRadius, homeRadius, defend};
	if (attack != nullptr) attack->SetNavalCombat(context);
	else gather->SetNavalCombat(context);
	return true;
}

bool CMilitaryManager::SetSquadNavalTransit(IUnitTask* task, bool enabled)
{
	auto* squad=dynamic_cast<ISquadTask*>(task);
	if (squad == nullptr || squad->IsDead() || squad->GetManager()!=this) return false;
	squad->SetNavalTransit(enabled);
	return true;
}

bool CMilitaryManager::ReleaseGather(IUnitTask* task, const std::vector<int>& unitIds)
{
	auto* gather = dynamic_cast<CDefendTask*>(task);
	const bool packetTakeover = gather != nullptr && !gather->GetCombatRetreat();
	if (gather == nullptr || gather->IsDead() || gather->GetManager() != this
		|| !gather->IsGather() || unitIds.empty()
		|| (!packetTakeover && unitIds.size() > gather->GetAssignees().size())) {
		return false;
	}

	// Validate the complete selection before moving its first unit. A stale,
	// duplicate or foreign ID must not leave a half-released native squad.
	std::vector<CCircuitUnit*> selected;
	selected.reserve(unitIds.size());
	for (const int id : unitIds) {
		CCircuitUnit* unit = circuit->GetTeamUnit(id);
		IUnitTask* current = unit == nullptr ? nullptr : unit->GetTask();
		const bool ownedByGather = unit != nullptr && current == gather
			&& gather->GetAssignees().find(unit) != gather->GetAssignees().end();
		const bool takeover = packetTakeover && current != nullptr
			&& current->GetType() != IUnitTask::Type::PLAYER
			&& !current->IsExternalControlled();
		if (unit == nullptr || (!ownedByGather && !takeover)
			|| std::find(selected.begin(), selected.end(), unit) != selected.end()) {
			return false;
		}
		selected.push_back(unit);
	}

	IFighterTask* attack = Enqueue(TaskF::Common(gather->GetPromote()));
	if (attack == nullptr) {
		return false;
	}
	const AIFloat3& focus = gather->GetAttackFocus();
	auto* squad = dynamic_cast<ISquadTask*>(attack);
	if (squad != nullptr) {
		squad->CopyCasualtyRecoveryFrom(*gather);
			squad->CopyNavalCombatPolicyFrom(*gather);
	}
	if (auto* focusedAttack = dynamic_cast<CAttackTask*>(attack);
		focusedAttack != nullptr && geom::is_valid(focus)) {
		focusedAttack->SetAttackFocus(focus, gather->GetAttackFocusRadius());
	}
	for (CCircuitUnit* unit : selected) {
		AssignTask(unit, attack);
	}
	return true;
}

// A transport owns this hold, not a builder manager or a combat squad. One
// constant-time owner lookup per existing task update; no repeated STOP orders.
// Carrier destruction, transfer and Reset all release the hold on that update.
class CTransportCargoHold final : public IWaitTask {
public:
    CTransportCargoHold(ITaskModule* owner, int carrier)
        : IWaitTask(owner, false, 0), transportId(carrier) {}
    void OnUnitDamaged(CCircuitUnit*, CEnemyInfo*) override {}
    void OnUnitMoveFailed(CCircuitUnit*) override {}
    void Update() override {
        auto* transport = manager->GetCircuit()->GetTeamUnit(transportId);
        auto* ferry = transport == nullptr ? nullptr : dynamic_cast<CFerryTask*>(transport->GetTask());
        if (units.empty() || ferry == nullptr || ferry->IsDead()
            || ferry->GetCargoId() != (*units.begin())->GetId()) manager->AbortTask(this);
    }
private:
    int transportId;
};

IUnitTask* CMilitaryManager::EnqueueCargoHold(int transportId)
{
    IUnitTask* task = new CTransportCargoHold(this, transportId);
    updateTasks.push_back(task);
    TaskAdded(task);
    return task;
}

IUnitTask* CMilitaryManager::EnqueueExternalControl(const std::string& ownerRule)
{
    if (ownerRule.empty()) return nullptr;
    IUnitTask* task = new CExternalControlTask(this, ownerRule);
    updateTasks.push_back(task);
    TaskAdded(task);
    return task;
}

IUnitTask* CMilitaryManager::EnqueueEscortStrike()
{
    // Script-owned like the external control task: not in fightTasks, so no
    // native guard census or CFGuardTask lookup ever counts or casts it.
    IUnitTask* task = new CEscortStrikeTask(this);
    updateTasks.push_back(task);
    TaskAdded(task);
    return task;
}

CRetreatTask* CMilitaryManager::EnqueueRetreat()
{
	CRetreatTask* task = new CRetreatTask(this);
	updateTasks.push_back(task);
	TaskAdded(task);
	return task;
}

void CMilitaryManager::DequeueTask(IUnitTask* task, bool done)
{
	if (battleSquads) battleSquads->TaskRemoved(task);  // owner 2026-11-24: a squad's route is gone
	switch (task->GetType()) {
		case IUnitTask::Type::FIGHTER: {
			IFighterTask* taskF = static_cast<IFighterTask*>(task);
			fightTasks[static_cast<IFighterTask::FT>(taskF->GetFightType())].erase(taskF);
			if (taskF->GetFightType() == IFighterTask::FightType::GUARD) {
				// D-089: erase by the task, not by looking the VIP up: a VIP already gone
				// from the team (dead, given away) returned null, the entry stayed keyed
				// by the freed unit pointer, and a later unit allocated at that address
				// found it in UnitDestroyed and aborted the freed task (played: access
				// violation in DequeueTask at 1:39:24)
				for (auto it = guardTasks.begin(); it != guardTasks.end(); ) {
					it = (it->second == taskF) ? guardTasks.erase(it) : std::next(it);
				}
			}
		} break;
		default: break;
	}
	ITaskModule::DequeueTask(task, done);
}

void CMilitaryManager::MakeDefence(const AIFloat3& pos)
{
	int index = circuit->GetMetalManager()->FindNearestCluster(pos);
	if (index >= 0) {
		MakeDefence(index, pos);
	}
}

void CMilitaryManager::MakeDefence(int cluster)
{
	MakeDefence(cluster, circuit->GetMetalManager()->GetClusters()[cluster].position);
}

void CMilitaryManager::MakeDefence(int cluster, const AIFloat3& pos)
{
	static_cast<CMilitaryScript*>(script)->MakeDefence(cluster, pos);  // DefaultMakeDefence
}

void CMilitaryManager::DefaultMakeDefence(int cluster, const AIFloat3& pos)
{
	// TODO: Rework, depends on mex cluster
	assert(cluster >= 0);

	const int frame = circuit->GetLastFrame();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CBuilderManager* builderMgr = circuit->GetBuilderManager();

	// Inside an ally's zone this AI builds nothing - unless porcAllyAA is set,
	// in which case it builds only the chain's anti-air there and leaves the
	// ground defence to the ally.
	const bool allyAAOnly = terrainMgr->IsZoneAlly(pos);
	if (allyAAOnly && (porcAllyAA == 0)) {
		return;
	}

	// FIXME: New choke defences
//	const CArea* area = terrainMgr->GetTAArea(pos);
//	if (area == nullptr) {
//		return;
//	}
//	const std::vector<const CChokePoint*>& chokes = area->GetChokePoints();
//	constexpr float TEST_SIZE = 64;
//	for (const CChokePoint* ch : chokes) {
//		const CArea* opArea = (ch->GetAreas().first == area) ? ch->GetAreas().second : ch->GetAreas().first;
//		if (((int)opArea->GetChokePoints().size() == opArea->GetNumSmallChokes()) || (opArea->GetAccessibleNeighbours().size() < 2)) {
//			continue;
//		}
//		const AIFloat3& middle = ch->GetCenter();
//		bool isDefIn = false;
//		for (auto task : builderMgr->GetTasks(IBuilderTask::BuildType::DEFENCE)) {
//			if (static_cast<CBDefenceTask*>(task)->GetPosition().SqDistance2D(middle) < SQUARE(TEST_SIZE)) {
//				isDefIn = true;
//				break;
//			}
//		}
//		if (!isDefIn
//			&& !circuit->GetCallback()->IsFriendlyUnitsIn(middle, TEST_SIZE, false)
//			&& !circuit->GetCallback()->IsNeutralUnitsIn(middle, TEST_SIZE, false))
//		{
//			auto selectDef = [terrainMgr, frame, &middle](const std::vector<CCircuitDef*>& defs) -> CCircuitDef* {
//				for (CCircuitDef* cdef : defs) {
//					if (cdef->IsAvailable(frame) && terrainMgr->CanBeBuiltAt(cdef, middle)) {
//						return cdef;
//					}
//				}
//				return nullptr;
//			};
//			if (ch->IsSmall()) {
//				CCircuitDef* bd = selectDef(GetSideInfo().wallDefs);
//				if (bd != nullptr) {
//					terrainMgr->DoLineOfDef(ch->GetEnd1(), ch->GetEnd2(), bd, [builderMgr](const AIFloat3& pos, CCircuitDef* buildDef) {
//						builderMgr->EnqueueTask(IBuilderTask::Priority::NORMAL, buildDef, pos,
//								IBuilderTask::BuildType::DEFENCE, buildDef->GetCostM(), 0.f, true);
//					});
//				}
//			} else {
//				CCircuitDef* bd = selectDef(GetSideInfo().chokeDefs);
//				if (bd != nullptr) {
//					builderMgr->EnqueueTask(IBuilderTask::Priority::NORMAL, bd, middle,
//							IBuilderTask::BuildType::DEFENCE, bd->GetCostM(), 0.f, true);
//				}
//			}
//		}
//	}

	CEconomyManager* em = circuit->GetEconomyManager();
	const float metalIncome = std::min(em->GetAvgMetalIncome(), em->GetAvgEnergyIncome()) * em->GetEcoFactor();
	float maxCost = amountFactor * metalIncome * porcBudgetMod;
	CDefenceData::SDefPoint* closestPoint = FindClosestDefPoint(cluster, pos, [maxCost](const CDefenceData::SDefPoint& pnt) {
		return pnt.cost < maxCost;
	});
	if (closestPoint == nullptr) {
		return;
	}
	float totalCost = .0f;
	IBuilderTask* parentTask = nullptr;

	// Front-line porc
	CMetalManager* mm = circuit->GetMetalManager();
	const CMetalData::Clusters& clusters = mm->GetClusters();
	bool isPorc = mm->GetClusterStdDeviation() > 0.3f * mm->GetClusterAvgIncome();
	if (isPorc) {
		const float income = (mm->GetClusterAvgIncome() + mm->GetClusterMaxIncome()) * 0.5f;
		isPorc = (clusters[cluster].position.SqDistance2D(circuit->GetSetupManager()->GetBasePos()) > SQUARE(1000.f))
			&& clusters[cluster].income > income;
	}
	if (!isPorc) {
		unsigned threatCount = 0;
		CThreatMap* threatMap = circuit->GetThreatMap();
		const CMetalData::Metals& spots = mm->GetSpots();
		const CMetalData::ClusterGraph& clusterGraph = mm->GetClusterGraph();
		CMetalData::ClusterGraph::Node node = clusterGraph.nodeFromId(cluster);
		CMetalData::ClusterGraph::IncEdgeIt edgeIt(clusterGraph, node);
		for (; edgeIt != lemon::INVALID; ++edgeIt) {
			int idx0 = clusterGraph.id(clusterGraph.oppositeNode(node, edgeIt));
			if (mm->IsClusterFinished(idx0)) {
				continue;
			}
			// check if there is enemy neighbor
			for (int idx : clusters[idx0].idxSpots) {
				if (threatMap->GetBuilderThreatAt(spots[idx].position) > THREAT_MIN * 4) {
					threatCount++;
					break;
				}
			}
			if (threatCount >= 2) {  // if 2 nearby clusters are a threat
				isPorc = true;
				break;
			}
		}
	}
	isPorc |= circuit->GetInflMap()->GetInfluenceAt(pos) < INFL_EPS;
	// Script policy override (Military::Porc): the heuristic above only fills
	// front-line clusters, which starves the interior late in the game.
	if (porcMode == 2) {
		isPorc = true;
	} else if (porcMode == 1) {
		isPorc = false;
	}
	if (!isPorc) {
		const float sqPtRange = SQUARE(defence->GetPointRange());
		for (IBuilderTask* t : builderMgr->GetTasks(IBuilderTask::BuildType::DEFENCE)) {
			if ((t->GetTarget() == nullptr) && (t->GetNextTask() != nullptr) &&
				(closestPoint->position.SqDistance2D(t->GetTaskPos()) < sqPtRange))
			{
				builderMgr->AbortTask(t);
				break;
			}
		}
	}
	// NOTE: circuit->GetTerrainManager()->IsWaterSector(pos) checks whole sector
	//       but water recognized as height < 0
	bool isWater = !terrainMgr->IsWaterAVoid() && (circuit->GetMap()->GetElevationAt(pos.x, pos.z) < -SQUARE_SIZE * 2);
	const std::vector<CCircuitDef*>& defenders = isWater ? GetSideInfo().waterDefenders : GetSideInfo().landDefenders;
	unsigned num = std::min<unsigned>(isPorc ? defenders.size() : preventCount, defenders.size());
	std::function<bool (CCircuitDef*)> skip;
//	if (isPorc) {
//		skip = [&totalCost, closestPoint, maxCost](CCircuitDef* cdef) -> bool {
//			return (totalCost <= closestPoint->cost) || (!cdef->IsRoleAA() && (totalCost + cdef->GetCostM() < maxCost));
//		};
//	} else {
		skip = [&totalCost, closestPoint](CCircuitDef* cdef) -> bool {
			return (totalCost <= closestPoint->cost);
		};
//	}

//	CSetupManager* setupMgr = circuit->GetSetupManager();
	// TODO: use footprint size instead of const (SQUARE_SIZE * 16)
//	AIFloat3 frontDir = (setupMgr->GetLanePos() - setupMgr->GetBasePos()).Normalize2D() * (SQUARE_SIZE * 16);
	AIFloat3 frontDir = (circuit->GetEnemyManager()->GetEnemyPos() - pos).Normalize2D() * (SQUARE_SIZE * 10);
	AIFloat3 sideDir(-frontDir.z, 0.f, frontDir.x);  // counter-clockwise
	AIFloat3 backPos = closestPoint->position - frontDir;
	AIFloat3 frontPoses[2] = {closestPoint->position + frontDir, closestPoint->position + frontDir - sideDir};
	AIFloat3 middlePoses[2] = {closestPoint->position, closestPoint->position - sideDir};
	AIFloat3 backPoses[2] = {backPos, backPos - sideDir};
	for (AIFloat3* pos : {&backPos, &frontPoses[0], &frontPoses[1], &middlePoses[0], &middlePoses[1], &backPoses[0], &backPoses[1]}) {
		CTerrainManager::CorrectPosition(*pos);
	}
	std::pair<AIFloat3*, int> poses[3] = {std::make_pair(frontPoses, 0), std::make_pair(middlePoses, 0), std::make_pair(backPoses, 0)};

	CEnemyManager* enemyMgr = circuit->GetEnemyManager();
	for (unsigned i = 0; i < num; ++i) {
		CCircuitDef* defDef = defenders[i];
		if (!builderMgr->IsBuildPositionAllowed(defDef, pos)) continue;
		if (!defDef->IsAvailable(frame) || (defDef->IsRoleAA() && (enemyMgr->GetEnemyCost(ROLE_TYPE(AIR)) < 1.f))) {
			continue;
		}
		if (allyAAOnly && !defDef->IsRoleAA()) {
			continue;  // an ally's cluster: AA only, and its cost does not count against the walk
		}
		totalCost += defDef->GetCostM();
		if (skip(defDef)) {
			continue;
		}
		if (totalCost < maxCost) {
			closestPoint->cost += defDef->GetCostM();
			bool isFirst = (parentTask == nullptr);
			std::pair<AIFloat3*, int>& pose = poses[defDef->IsAttacker() ? ((defDef->GetMaxRange() < 500.f) ? 0 : 1) : 2];
			const int ind = pose.second++ % 2;
			IBuilderTask* task = builderMgr->Enqueue(TaskB::Common(IBuilderTask::BuildType::DEFENCE,
					IBuilderTask::Priority::NORMAL, defDef, pose.first[ind], SQUARE_SIZE * 2, isFirst));
			static_cast<CBDefenceTask*>(task)->SetDefPointId(closestPoint->id);
			pose.first[ind] += (ind == 0) ? sideDir : -sideDir;
			CTerrainManager::CorrectPosition(pose.first[ind]);
			if (parentTask != nullptr) {
				parentTask->SetNextTask(task);
			}
			parentTask = task;
		} else {
			// TODO: Auto-sort defenders by cost OR remove break?
			break;
		}
	}

	// Build sensors
	auto checkSensor = [this, frame, maxCost, &backPos, builderMgr, terrainMgr](IBuilderTask::BuildType type,
			CCircuitDef* cdef, float range, std::function<bool (CCircuitDef*)> isSensor)
	{
		if (!cdef->IsAvailable(frame) || (cdef->GetCostM() > maxCost) || !terrainMgr->CanBeBuiltAt(cdef, backPos)) {
			return false;
		}
		COOAICallback* clb = circuit->GetCallback();
		const auto& friendlies = clb->GetFriendlyUnitIdsIn(backPos, range);
		for (int auId : friendlies) {
			CCircuitDef::Id defId = clb->Unit_GetDefId(auId);
			if (isSensor(circuit->GetCircuitDef(defId))) {
				return true;
			}
		}
		const float qdist = SQUARE(range);
		for (const IBuilderTask* t : builderMgr->GetTasks(type)) {
			if (backPos.SqDistance2D(t->GetTaskPos()) < qdist) {
				return true;
			}
		}
		builderMgr->Enqueue(TaskB::Common(type, IBuilderTask::Priority::NORMAL, cdef, backPos));
		return true;
	};
	// radar
	if (radarDefs.HasAvail()) {
		const float radiusMod = isPorc ? 1 / 4.f : 1 / SQRT_2;
		radarDefs.GetBestDef([&checkSensor, radiusMod](CCircuitDef* cdef, const SSensorExt& data) {
			return checkSensor(IBuilderTask::BuildType::RADAR, cdef, data.radius * radiusMod,
					[](CCircuitDef* cdef) { return cdef->IsRadar(); });
		});
	}
	// sonar
	if (isWater && sonarDefs.HasAvail()) {
		sonarDefs.GetBestDef([&checkSensor](CCircuitDef* cdef, const SSensorExt& data) {
			return checkSensor(IBuilderTask::BuildType::SONAR, cdef, data.radius,
					[](CCircuitDef* cdef) { return cdef->IsSonar(); });
		});
	}
}

void CMilitaryManager::MarkPorc(CCircuitUnit* unit, int defPointId)
{
	porcToPoint[unit] = defPointId;
}

void CMilitaryManager::UnmarkPorc(CCircuitUnit* unit)
{
	auto it = porcToPoint.find(unit);
	if (it == porcToPoint.end()) {
		return;
	}
	defence->GetDefPoint(it->second)->cost -= unit->GetCircuitDef()->GetCostM();
	porcToPoint.erase(it);
}

void CMilitaryManager::AbortDefence(const CBDefenceTask* task, int defPointId)
{
	float defCost = task->GetBuildDef()->GetCostM();
	CDefenceData::SDefPoint* point = (defPointId < 0)
			? defence->GetDefPoint(task->GetPosition(), defCost)
			: defence->GetDefPoint(defPointId);
	if (point == nullptr) {
		return;
	}
	if ((task->GetTarget() == nullptr) && (point->cost >= defCost)) {
		point->cost -= defCost;
	}
	IBuilderTask* next = task->GetNextTask();
	while (next != nullptr) {
		defCost = (next->GetBuildDef() != nullptr) ? next->GetBuildDef()->GetCostM() : next->GetCostM();
		if (point->cost >= defCost) {
			point->cost -= defCost;
		}
		next = next->GetNextTask();
	}
}

bool CMilitaryManager::HasDefence(int cluster)
{
	const CDefenceData::DefPoints& points = defence->GetDefPoints();
	const CDefenceData::DefIndices& indices = defence->GetDefIndices(cluster);
	for (int idx : indices) {
		if (points[idx].cost > .5f) {
			return true;
		}
	}
	return false;
}

void CMilitaryManager::ProcessHubDefence(CBDefenceTask* task)
{
	const AIFloat3& pos = task->GetPosition();
	CDefenceData::SDefPoint* closestPoint = FindClosestDefPoint(pos);
	if ((closestPoint == nullptr) || (closestPoint->position.SqDistance2D(pos) > SQUARE(300.f))) {
		return;
	}
	closestPoint->cost += task->GetCostM();
	task->SetDefPointId(closestPoint->id);
}

AIFloat3 CMilitaryManager::GroundObjective(CCircuitUnit* unit, const AIFloat3& previous)
{
	return static_cast<CMilitaryScript*>(script)->GroundObjective(unit, previous);
}

AIFloat3 CMilitaryManager::GetScoutPosition(CCircuitUnit* unit)
{
	ClearScoutPosition(unit->GetTask());
	CMetalManager* metalMgr = circuit->GetMetalManager();
	const CMetalData::Clusters& clusters = metalMgr->GetClusters();
	const CMetalData::Metals& spots = metalMgr->GetSpots();
	const AIFloat3& pos = unit->GetPos(circuit->GetLastFrame());
	SArea* area = unit->GetArea();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CThreatMap* threatMap = circuit->GetThreatMap();
	threatMap->SetThreatType(unit);
	auto canMoveTo = [&](const CMetalData::SCluster& cluster) {
		for (size_t idx : cluster.idxSpots) {
			if (terrainMgr->CanMoveToPos(area, spots[idx].position)
				&& threatMap->GetThreatAt(spots[idx].position) < THREAT_MIN)
			{
				return true;
			}
		}
		return false;
	};
	int bestScore = -1;
	int bestScouted = 0;
	int bestIndex = -1;
	int numToScout = 0;
	for (size_t index = 0; index < scoutPoints.size(); ++index) {
		const SScoutPoint& sp = scoutPoints[index];
		if ((sp.task != nullptr) || metalMgr->IsClusterQueued(index) || metalMgr->IsClusterFinished(index) || !canMoveTo(clusters[index])) {
			continue;
		}
		numToScout++;
		if ((bestScore < sp.score) || ((sp.score == bestScore) && (bestScouted > sp.scouted))) {
			bestScore = sp.score;
			bestIndex = index;
			bestScouted = sp.scouted;
		}
	}
	if ((numToScout <= 1) || (bestIndex == -1)) {
		return -RgtVector;
	}

	SScoutPoint& sp = scoutPoints[bestIndex];
	const CMetalData::SCluster& cluster = clusters[bestIndex];
	while (sp.spotNum < (int)cluster.idxSpots.size()) {
		const CMetalData::SMetal& spot = spots[cluster.idxSpots[sp.spotNum]];
		if (terrainMgr->CanMoveToPos(area, spot.position)
			&& threatMap->GetThreatAt(spot.position) < THREAT_MIN)
		{
			break;
		}
		++sp.spotNum;
	}
	if (sp.spotNum >= (int)cluster.idxSpots.size()) {
		sp.spotNum = 0;
		sp.scouted++;
		return -RgtVector;
	}
	const AIFloat3& spotPos = spots[cluster.idxSpots[sp.spotNum]].position;
	if (pos.SqDistance2D(spotPos) < SQUARE(threatMap->GetSquareSize() * 2)) {  // arrival condition
		++sp.spotNum %= cluster.idxSpots.size();
		if (sp.spotNum == 0) {
			sp.scouted++;
		}
	}
	sp.task = unit->GetTask();
	scoutTasks[unit->GetTask()] = bestIndex;
	return spotPos;
}

void CMilitaryManager::ClearScoutPosition(IUnitTask* task)
{
	auto it = scoutTasks.find(task);
	if (it == scoutTasks.end()) {
		return;
	}
	scoutPoints[it->second].task = nullptr;
	scoutTasks.erase(it);
}

void CMilitaryManager::FillFrontPos(CCircuitUnit* unit, F3Vec& outPositions, bool defend)
{
	outPositions.clear();
    // D-354/D-356: on a published corridor the lane goal is the front for
    // attack leaders; the advance and the defend opt-in come from coverage.json.
    auto* battle=circuit->GetBattle();
    if(!unit->GetCircuitDef()->IsAbleToFly() && battle->ArmyFrontLanesEnabled() && battle->GetFrontLaneLength()>0.f && (!defend || battle->FrontLaneDefendFollows())) {
        const auto pos=unit->GetPos(circuit->GetLastFrame());
        const float from=battle->GetFrontLaneProgress(pos);
        const float goalProgress=battle->LimitLaneAdvance(from,from+battle->GetFrontLaneAdvance());
        const auto goal=battle->GetFrontLaneGoal(pos,goalProgress-from);
        if(circuit->GetTerrainManager()->CanReachAt(unit,goal,64)) {outPositions.push_back(goal);return;}
    }

	CInfluenceMap* inflMap = circuit->GetInflMap();
	CMetalManager* metalMgr = circuit->GetMetalManager();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	SArea* area = unit->GetArea();
	const CMetalData::Clusters& clusters = metalMgr->GetClusters();

	CMetalData::PointPredicate predicate = [inflMap, metalMgr, terrainMgr, area, clusters](const int index) {
		return ((inflMap->GetInfluenceAt(clusters[index].position) > -INFL_EPS)
			&& (metalMgr->IsClusterQueued(index) || metalMgr->IsClusterFinished(index))
			&& terrainMgr->CanMoveToPos(area, clusters[index].position));
	};

	CSetupManager* setupMgr = circuit->GetSetupManager();
	int index = metalMgr->FindNearestCluster(setupMgr->GetLanePos(), predicate);

	if (index >= 0) {
		const CDefenceData::DefPoints& points = defence->GetDefPoints();
		const CDefenceData::DefIndices& indices = defence->GetDefIndices(index);
		for (int idx : indices) {
			outPositions.push_back(points[idx].position);
		}
	}
}

void CMilitaryManager::FillAttackSafePos(CCircuitUnit* unit, F3Vec& outPositions)
{
	outPositions.clear();

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const int frame = circuit->GetLastFrame();

	SArea* area = unit->GetArea();

	const std::array<IFighterTask::FightType, 2> types = {IFighterTask::FightType::ATTACK, IFighterTask::FightType::DEFEND};
	for (IFighterTask::FightType type : types) {
		const std::set<IFighterTask*>& atkTasks = GetTasks(type);
		for (IFighterTask* task : atkTasks) {
			const AIFloat3& ourPos = static_cast<ISquadTask*>(task)->GetLeaderPos(frame);
			if (terrainMgr->CanMoveToPos(area, ourPos)) {
				outPositions.push_back(ourPos);
			}
		}
	}
}

void CMilitaryManager::FillStaticSafePos(CCircuitUnit* unit, F3Vec& outPositions)
{
	outPositions.clear();

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const int frame = circuit->GetLastFrame();

	const AIFloat3& startPos = unit->GetPos(frame);
	SArea* area = unit->GetArea();

	CDefenceData* defDat = defence;
	const CDefenceData::DefPoints& points = defence->GetDefPoints();
	CMetalData::PointPredicate predicate = [defDat, terrainMgr, area, &points](const int index) {
		const CDefenceData::DefIndices& indices = defDat->GetDefIndices(index);
		for (int idx : indices) {
			if ((points[idx].cost > 100.0f) && terrainMgr->CanMoveToPos(area, points[idx].position)) {
				return true;
			}
		}
		return false;
	};

	CMetalManager* metalMgr = circuit->GetMetalManager();
	int index = metalMgr->FindNearestCluster(startPos, predicate);

	if (index >= 0) {
		const CDefenceData::DefIndices& indices = defence->GetDefIndices(index);
		for (int idx : indices) {
			outPositions.push_back(points[idx].position);
		}
	}
}

void CMilitaryManager::FillSafePos(CCircuitUnit* unit, F3Vec& outPositions)
{
	outPositions.clear();

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const int frame = circuit->GetLastFrame();

	const springai::AIFloat3& pos = unit->GetPos(frame);
	SArea* area = unit->GetArea();

	const std::array<IFighterTask::FightType, 2> types = {IFighterTask::FightType::ATTACK, IFighterTask::FightType::DEFEND};
	for (IFighterTask::FightType type : types) {
		const std::set<IFighterTask*>& atkTasks = GetTasks(type);
		for (IFighterTask* task : atkTasks) {
			const AIFloat3& ourPos = static_cast<ISquadTask*>(task)->GetLeaderPos(frame);
			if (terrainMgr->CanMoveToPos(area, ourPos)) {
				outPositions.push_back(ourPos);
			}
		}
		if (!outPositions.empty()) {
			return;
		}
	}

	CDefenceData* defDat = defence;
	const CDefenceData::DefPoints& points = defence->GetDefPoints();
	CMetalData::PointPredicate predicate = [defDat, terrainMgr, area, &points](const int index) {
		const CDefenceData::DefIndices& indices = defDat->GetDefIndices(index);
		for (int idx : indices) {
			if ((points[idx].cost > 100.0f) && terrainMgr->CanMoveToPos(area, points[idx].position)) {
				return true;
			}
		}
		return false;
	};
	CMetalManager* metalMgr = circuit->GetMetalManager();
	int index = metalMgr->FindNearestCluster(pos, predicate);
	if (index >= 0) {
		const CDefenceData::DefIndices& indices = defence->GetDefIndices(index);
		for (int idx : indices) {
			outPositions.push_back(points[idx].position);
		}
	}

	if (outPositions.empty()) {
		outPositions.push_back(circuit->GetSetupManager()->GetBasePos());
	}
}

CCircuitUnit* CMilitaryManager::GetClosestLeader(const std::vector<IFighterTask::FightType>& types, const AIFloat3& position)
{
	IFighterTask* task = nullptr;
	float sqMinDist = std::numeric_limits<float>::max();
	for (IFighterTask::FightType type : types) {
		const std::set<IFighterTask*>& tasks = GetTasks(type);
		for (IFighterTask* t : tasks) {
			const float sqDist = t->GetPosition().SqDistance2D(position);
			if (sqMinDist > sqDist) {
				sqMinDist = sqDist;
				task = t;
			}
		}
		if (task != nullptr) {
			break;
		}
	}
	if ((task == nullptr) || task->GetAssignees().empty()) {
		return nullptr;
	}
	return (task->GetAssignees().size() > 1)
			? static_cast<ISquadTask*>(task)->GetLeader()
			: *task->GetAssignees().begin();
}

IFighterTask* CMilitaryManager::GetGuardTask(CCircuitUnit* unit) const
{
	auto it = guardTasks.find(unit);
	return (it != guardTasks.end()) ? it->second : nullptr;
}

void CMilitaryManager::AddResponse(CCircuitUnit* unit)
{
	const CCircuitDef* cdef = unit->GetCircuitDef();
	const float cost = cdef->GetCostM();
	const CCircuitDef::RoleT roleSize = CCircuitDef::GetRoleNames().size();
	assert(roleInfos.size() == (size_t)roleSize);
	for (CCircuitDef::RoleT type = 0; type < roleSize; ++type) {
		if (cdef->IsRespRoleAny(CCircuitDef::GetMask(type))) {
			roleInfos[type].cost += cost;
			roleInfos[type].units.insert(unit);
		}
	}
}

void CMilitaryManager::DelResponse(CCircuitUnit* unit)
{
	const CCircuitDef* cdef = unit->GetCircuitDef();
	const float cost = cdef->GetCostM();
	const CCircuitDef::RoleT roleSize = CCircuitDef::GetRoleNames().size();
	assert(roleInfos.size() == (size_t)roleSize);
	for (CCircuitDef::RoleT type = 0; type < roleSize; ++type) {
		if (cdef->IsRespRoleAny(CCircuitDef::GetMask(type))) {
			float& metal = roleInfos[type].cost;
			metal = std::max(metal - cost, .0f);
			roleInfos[type].units.erase(unit);
		}
	}
}

float CMilitaryManager::RoleProbability(const CCircuitDef* cdef) const
{
	CEnemyManager* enemyMgr = circuit->GetEnemyManager();
	const SRoleInfo& info = roleInfos[cdef->GetMainRole()];
	float maxProb = 0.f;
	for (const SRoleInfo::SVsInfo& vs : info.vs) {
		const float enemyMetal = enemyMgr->GetEnemyCost(vs.role);
		const float prob = enemyMetal / (info.cost + 1.f) * vs.importance;
		if ((prob > maxProb) &&
			(enemyMetal * vs.ratio >= info.cost * info.factor) &&
			(info.cost + cdef->GetCostM() <= (armyCost + cdef->GetCostM()) * info.maxPerc))
		{
			maxProb = prob;
		}
	}
	return maxProb;
}

bool CMilitaryManager::IsNeedBigGun(const CCircuitDef* cdef) const
{
	return armyCost * circuit->GetEconomyManager()->GetEcoFactor() > cdef->GetCostM();
}

AIFloat3 CMilitaryManager::GetBigGunPos(CCircuitDef* bigDef) const
{
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	AIFloat3 pos = circuit->GetSetupManager()->GetBasePos();
	if (bigDef->GetMaxRange() < std::max(terrainMgr->GetTerrainWidth(), terrainMgr->GetTerrainHeight())) {
		CMetalManager* metalMgr = circuit->GetMetalManager();
		const CMetalData::Clusters& clusters = metalMgr->GetClusters();
		unsigned size = 1;
		for (unsigned i = 0; i < clusters.size(); ++i) {
			if (metalMgr->IsClusterFinished(i)) {
				pos += clusters[i].position;
				++size;
			}
		}
		pos /= size;
	}
	return pos;
}

void CMilitaryManager::DiceBigGun()
{
	const SuperInfos& superInfos = GetSideInfo().superInfos;
	if (superInfos.empty()) {
		return;
	}

	SuperInfos candidates;
	candidates.reserve(superInfos.size());
	float magnitude = 0.f;
	for (auto& info : superInfos) {
		if (info.first->IsAvailable(circuit->GetLastFrame())) {
			candidates.push_back(info);
			magnitude += info.second;
		}
	}
	if ((magnitude == 0.f) || candidates.empty()) {
		bigGunDef = superInfos[0].first;
		return;
	}

	unsigned choice = 0;
	float dice = (float)rand() / RAND_MAX * magnitude;
	for (unsigned i = 0; i < candidates.size(); ++i) {
		dice -= candidates[i].second;
		if (dice < 0.f) {
			choice = i;
			break;
		}
	}
	bigGunDef = candidates[choice].first;
}

float CMilitaryManager::ClampMobileCostRatio() const
{
	const float enemyMobileCost = circuit->GetEnemyManager()->GetEnemyMobileCost();
	return (enemyMobileCost > armyCost) ? (armyCost / enemyMobileCost) : 1.f;
}

/*
 * How many EMP shots could land on one point at once. Paralysis accumulates,
 * so a target too healthy for one shot can still be held by a salvo. This
 * counts every stocked EMP silo we own rather than only those whose range
 * covers a specific point: an over-estimate when silos are spread out, but
 * the firing silo always covers its own candidates, so the first shot is
 * never wasted on a target the salvo cannot finish.
 */
/*
 * Porcupine chain accessors. The chain is the ordered list of defence defs a
 * cluster works through; build_chain.json seeds it per side and these let the
 * active role rewrite it at setup. Reading returns unit names so script can
 * splice the list; writing resolves them back, warns on anything unknown, and
 * applies the FENCE attribute the JSON path applies, so a def added by script
 * counts toward cluster defence cost like any other.
 */
std::vector<std::string> CMilitaryManager::GetPorcChain(const std::string& sideName, bool isWater) const
{
	std::vector<std::string> names;
	CMaskHandler& sideMasker = circuit->GetGameAttribute()->GetSideMasker();
	if (!sideMasker.HasType(sideName)) {
		circuit->LOG("PORC: GetPorcChain unknown side '%s'", sideName.c_str());
		return names;
	}
	const CMaskHandler::Type type = sideMasker.GetTypeMask(sideName).type;
	if ((type < 0) || (type >= int(sideInfos.size()))) {
		return names;
	}
	const std::vector<CCircuitDef*>& chain = isWater
			? sideInfos[type].waterDefenders : sideInfos[type].landDefenders;
	names.reserve(chain.size());
	for (CCircuitDef* cdef : chain) {
		if (cdef != nullptr) {
			names.push_back(cdef->GetDef()->GetName());
		}
	}
	return names;
}

bool CMilitaryManager::SetPorcChain(const std::string& sideName, bool isWater, const std::vector<std::string>& names)
{
	CMaskHandler& sideMasker = circuit->GetGameAttribute()->GetSideMasker();
	if (!sideMasker.HasType(sideName)) {
		circuit->LOG("PORC: SetPorcChain unknown side '%s'", sideName.c_str());
		return false;
	}
	const CMaskHandler::Type type = sideMasker.GetTypeMask(sideName).type;
	if ((type < 0) || (type >= int(sideInfos.size()))) {
		return false;
	}
	std::vector<CCircuitDef*> chain;
	chain.reserve(names.size());
	int unknown = 0;
	for (const std::string& name : names) {
		CCircuitDef* cdef = circuit->GetCircuitDef(name.c_str());
		if (cdef == nullptr) {
			++unknown;
			circuit->LOG("PORC: SetPorcChain unknown UnitDef '%s'", name.c_str());
			continue;
		}
		cdef->AddAttribute(ATTR_TYPE(FENCE));
		chain.push_back(cdef);
	}
	if (chain.empty()) {
		circuit->LOG("PORC: SetPorcChain for '%s' %s resolved to nothing; keeping the existing chain",
				sideName.c_str(), isWater ? "water" : "land");
		return false;
	}
	if (isWater) {
		sideInfos[type].waterDefenders = std::move(chain);
	} else {
		sideInfos[type].landDefenders = std::move(chain);
	}
	circuit->LOG("PORC: %s %s chain set to %zu defs (%i unknown skipped)",
			sideName.c_str(), isWater ? "water" : "land",
			isWater ? sideInfos[type].waterDefenders.size() : sideInfos[type].landDefenders.size(), unknown);
	return true;
}

int CMilitaryManager::GetEmpSalvoSize() const
{
	if (!empInfo.isEnabled) {
		return 1;
	}
	int count = 0;
	for (CCircuitUnit* unit : stockpilers) {
		CCircuitDef* cdef = unit->GetCircuitDef();
		if ((cdef == nullptr) || !cdef->IsRespRoleAny(empInfo.empRole)) {
			continue;
		}
		if (unit->GetUnit()->GetStockpile() > 0) {
			++count;
		}
	}
	return std::max(1, count);
}

/*
 * Same-impact volleys (owner 2026-11-03), see CSuperTask::SyncLaunch: each
 * frame, give the timed orders that are due.
 */
void CMilitaryManager::UpdateSyncOrders()
{
	if (syncOrders.empty()) {
		return;
	}
	const int frame = circuit->GetLastFrame();
	for (auto it = syncOrders.begin(); it != syncOrders.end();) {
		CCircuitUnit* unit = circuit->GetTeamUnit(it->unitId);
		CSuperTask* task = (unit == nullptr) ? nullptr : dynamic_cast<CSuperTask*>(unit->GetTask());
		if (task == nullptr) {
			it = syncOrders.erase(it);
			continue;
		}
		if (frame - it->created > launcherPrioInfo.syncPendingMaxFrames) {
			circuit->LOG("SYNC %s(%i): timed order of volley %i dropped (waited %is)",
					unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), it->volley, (frame - it->created) / FRAMES_PER_SEC);
			task->CancelSyncPending();
			it = syncOrders.erase(it);
			continue;
		}
		if (frame >= it->frame) {
			circuit->LOG("SYNC %s(%i): timed order of volley %i (+%i frames)",
					unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), it->volley, frame - it->created);
			task->FireSync(unit, it->pos, it->delay);
			it = syncOrders.erase(it);
			continue;
		}
		++it;
	}
}

void CMilitaryManager::SyncAnchorLaunched(int volley, int impactFrame)
{
	const int frame = circuit->GetLastFrame();
	for (SSyncOrder& o : syncOrders) {
		if (o.volley != volley) continue;
		const int moved = impactFrame - int(std::lround(o.total));
		circuit->LOG("SYNC: volley %i first shot left, predicted impact frame %i: order of %i moves %i -> %i%s",
				volley, impactFrame, o.unitId, o.frame, moved, (moved <= frame) ? " (now)" : "");
		o.frame = moved;
	}
}

void CMilitaryManager::NoteSyncDelay(CCircuitDef::Id id, float residual)
{
	// a slow running mean, clamped so one odd shot cannot throw the timing
	residual = utils::clamp(residual, -90.f, 90.f);
	auto it = syncDelayBias.find(id);
	if (it == syncDelayBias.end()) {
		syncDelayBias[id] = residual * 0.3f;
	} else {
		it->second = it->second * 0.7f + (it->second + residual) * 0.3f;
	}
}

void CMilitaryManager::UpdateDefenceTasks()
{
	/*
	 * Stockpile
	 */
	for (CCircuitUnit* unit : stockpilers) {
		TRY_UNIT(circuit, unit,
			unit->GetUnit()->Stockpile(UNIT_COMMAND_OPTION_SHIFT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
		)
	}

	/*
	 * Defend expansion
	 */
	const std::set<IFighterTask*>& tasks = GetTasks(IFighterTask::FightType::DEFEND);
	CMetalManager* mm = circuit->GetMetalManager();
//	CEconomyManager* em = circuit->GetEconomyManager();
//	CTerrainManager* tm = circuit->GetTerrainManager();
//	const CMetalData::Metals& spots = mm->GetSpots();
	const CMetalData::Clusters& clusters = mm->GetClusters();
//	const std::vector<CEnemyManager::SEnemyGroup>& enemyGroups = circuit->GetEnemyManager()->GetEnemyGroups();
	for (IFighterTask* task : tasks) {
		CDefendTask* dt = static_cast<CDefendTask*>(task);
//		if (dt->GetTarget() != nullptr) {
//			continue;
//		}
//		STerrainMapArea* area = dt->GetLeader()->GetArea();
//		CMetalData::PointPredicate predicate = [em, tm, area, &spots, &clusters](const int index) {
//			const CMetalData::MetalIndices& idcs = clusters[index].idxSpots;
//			for (int idx : idcs) {
//				if (!em->IsOpenSpot(idx) && tm->CanMoveToPos(area, spots[idx].position)) {
//					return true;
//				}
//			}
//			return false;
//		};
//		AIFloat3 center = tm->GetTerrainCenter();
//		int index = mm->FindNearestCluster(center, predicate);
//		if (index >= 0) {
//			dt->SetPosition(clusters[index].position);
//		}

		if (dt->IsGather() || dt->GetPromote() != IFighterTask::FightType::ATTACK) {
			continue;
		}
//		int groupIdx = -1;
//		float minSqDist = std::numeric_limits<float>::max();
//		const AIFloat3& position = dt->GetPosition();
//		for (unsigned i = 0; i < enemyGroups.size(); ++i) {
//			const CEnemyManager::SEnemyGroup& group = enemyGroups[i];
//			const float sqDist = position.SqDistance2D(group.pos);
//			if (sqDist < minSqDist) {
//				minSqDist = sqDist;
//				groupIdx = i;
//			}
//		}
//		if (groupIdx >= 0) {
//			dt->SetMaxPower(std::max(minAttackers, enemyGroups[groupIdx].threat));
//		}
		const bool naval = dt->GetNavalCombat().localRadius > 0.f;
		const float minimum = GetMinAttackers(naval);
		const float scale = GetAttackScale(naval);
		if (scale <= 0.f) {
			// Legacy: the map-wide second-strongest enemy group, whatever domain it is in.
			dt->SetMaxPower(std::max(minimum, circuit->GetEnemyManager()->GetPreMaxGroupThreat()));
			continue;
		}
		// Reachable rule: the strongest enemy group the squad's leader can path
		// to. A cruiser squad is measured against what it can fight, not the
		// enemy's land army; a land squad likewise ignores the enemy navy.
		const float threat = GetReachableGroupThreat(dt->GetLeader());
		dt->SetMaxPower(std::max(minimum, threat * scale));
	}

	/*
	 * Porc update. Our own clusters, plus - with porcAllyAA - every cluster
	 * that sits in an ally's zone, which DefaultMakeDefence then treats as
	 * AA-only.
	 */
	CTerrainManager* porcTerrain = circuit->GetTerrainManager();
	auto wantsPorc = [this, mm, porcTerrain, &clusters](int index) {
		if (mm->IsClusterQueued(index) || mm->IsClusterFinished(index)) {
			return true;
		}
		return (porcAllyAA != 0) && porcTerrain->IsZoneAlly(clusters[index].position);
	};
	decltype(defenceIdx) prevIdx = defenceIdx;
	while (defenceIdx < clusters.size()) {
		int index = defenceIdx++;
		if (wantsPorc(index)) {
			MakeDefence(index);
			return;
		}
	}
	defenceIdx = 0;
	while (defenceIdx < prevIdx) {
		int index = defenceIdx++;
		if (wantsPorc(index)) {
			MakeDefence(index);
			return;
		}
	}
}

/*
 * Mobile sensor escort. See SSensorInfo in the header for why the escort is
 * rationed at all; these are the shared predicates CSupportTask picks with and
 * the sweep that undoes a surplus created behind its back.
 */
bool CMilitaryManager::IsSensorUnit(const CCircuitDef* cdef) const
{
	// The parser puts secondary role labels in enemyRole, not respRole.
	// Radar/jammer vehicles commonly carry these labels after assault/support.
	// Include that classification only while the opt-in ranged owner exists;
	// leave legacy squad rationing unchanged when no ranged cohort is present.
	return sensorInfo.isEnabled && (cdef != nullptr)
			&& cdef->IsMobile() && (cdef->IsRespRoleAny(sensorInfo.sensorRole)
				|| (HasRangedUnits() && cdef->IsEnemyRoleAny(sensorInfo.sensorRole)));
}

int CMilitaryManager::CountSensors(const IFighterTask* task) const
{
	if (task == nullptr) {
		return 0;
	}
	int count = 0;
	for (const CCircuitUnit* unit : task->GetAssignees()) {
		if (IsSensorUnit(unit->GetCircuitDef())) {
			++count;
		}
	}
	return count;
}

bool CMilitaryManager::NeedsSensor(const IFighterTask* task) const
{
	return CountSensors(task) < sensorInfo.maxPerSquad;
}

float CMilitaryManager::GetSquadValue(const IFighterTask* task) const
{
	// The leader is the squad's most capable unit, so its cost is the tier
	// ranking asked for without having to walk the whole squad.
	const CCircuitUnit* leader = static_cast<const ISquadTask*>(task)->GetLeader();
	return ((leader == nullptr) || (leader->GetCircuitDef() == nullptr))
			? 0.f : leader->GetCircuitDef()->GetCostM();
}

/*
 * CSupportTask caps sensors at the moment one joins, but two squads that each
 * hold their one sensor can still merge into a squad holding two. Rather than
 * reach into ISquadTask::Merge - which runs mid-iteration over the absorbed
 * squad - the surplus is swept up afterwards: the extra sensors are dropped
 * back to no task, and MakeTask gives each a fresh CSupportTask that re-picks
 * an uncovered squad on its next update.
 */
void CMilitaryManager::UpdateCommanderSnipe()
{
	struct SComm { int id; AIFloat3 pos; };
	std::vector<SComm> comms;
	for (const auto& kv : circuit->GetEnemyInfos()) {
		const CEnemyInfo* e = kv.second;
		// Scouted: identified once in LOS. A cloaked commander keeps its
		// def and is tracked by its radar dot; BAR keeps radar targets.
		if (e->IsHidden() || !e->IsInRadarOrLOS()) continue;
		const CCircuitDef* edef = e->GetCircuitDef();
		if (edef == nullptr || !edef->IsRoleComm()) continue;
		comms.push_back({e->GetId(), e->GetPos()});
	}

	const int frame = circuit->GetLastFrame();
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if (commSnipeInfo.defs.count(unit->GetCircuitDef()->GetId()) == 0) continue;
		const int locked = unit->GetCommanderTarget();
		IUnitTask* task = unit->GetTask();
		// Owner 2026-11-04: every listed unit and every T3 locks a commander in
		// range, `ranged` hulls included (Fatboy, Catapult, Myrmidon). Only a
		// flat gun (ranged + low_trajectory: Astraeus, Daedalus) must also pass
		// the ranged controller's terrain test to the commander; a blocked shot
		// is no lock, so its controller keeps shooting what it can hit.
		// (2026-10-27 skipped every `ranged` hull, which cost Fatboys the lock.)
		if (unit->IsDead() || task == nullptr || task->GetType() == IUnitTask::Type::NIL
            || task->GetType() == IUnitTask::Type::PLAYER || task->IsExternalControlled()
            || (battleSquads && battleSquads->ControlsDefensiveFire(unit)))
		{
			if (locked >= 0) unit->SetCommanderTarget(-1, frame);
			continue;
		}
		CCircuitDef* cdef = unit->GetCircuitDef();
		const AIFloat3& pos = unit->GetPos(frame);
		const bool flatGun = cdef->HasEngagementPolicy() && cdef->GetRangedPolicy().lowTrajectory;
		// One terrain walk (distance/32 samples) per weapon, only for a flat
		// gun and only for a commander already inside reach.
		const auto clearShot = [&](const AIFloat3& target) {
			const auto& weapons = GetRangedWorld()->CapabilitiesFor(cdef).weapons;
			return std::any_of(weapons.begin(), weapons.end(), [&](const auto& w) {
				return rangedWorld->Trajectory(w, pos, target);
			});
		};
		int best = -1;
		float bestSq = std::numeric_limits<float>::max();
		for (const SComm& c : comms) {
			const bool submerged = c.pos.y < -8.f;
			const float range = cdef->GetMaxRange(submerged ? CCircuitDef::RangeType::WATER : CCircuitDef::RangeType::LAND);
			if (range <= 0.f) continue;
			const float reach = range + (c.id == locked ? commSnipeInfo.releaseMargin : commSnipeInfo.acquireMargin);
			const float sq = pos.SqDistance2D(c.pos);
			if (sq > SQUARE(reach)) continue;
			if (flatGun && !clearShot(c.pos)) continue;
			// Hysteresis: the current lock wins while it stays in reach.
			if (c.id == locked) { best = locked; break; }
			if (sq < bestSq) { bestSq = sq; best = c.id; }
		}
		if (best != locked) {
			circuit->LOG("SNIPE: unit=%d (%s) commander %d -> %d", unit->GetId(), cdef->GetDef()->GetName(), locked, best);
		}
		TRY_UNIT(circuit, unit,
			unit->SetCommanderTarget(best, frame);
		)
	}
}

float CMilitaryManager::HighValueScore(const CCircuitDef* shooter, const CCircuitDef* e, float cost, bool mobile) const
{
	if (e == nullptr) return 0.f;
	float tier = 0.f;
	if (e->IsRoleComm() || e->IsEnemyRoleAny(CCircuitDef::COMM)) tier = 8.f;
	else if (artyCommInfo.heavyMaxSqSpeed.count(e->GetId()) > 0) tier = 7.f;
	else if (mobile && (e->IsRoleHeavy() || e->GetTechLevel() >= 3.f)) tier = 6.f;
	else if (artySnipeInfo.threats.count(e->GetId()) > 0 || artySnipeInfo.directThreats.count(e->GetId()) > 0) tier = 5.f;
	else if (IsTopTarget(e)) tier = 4.f;
	else if (shooter != nullptr && shooter->IsPriorityTarget(e)) tier = 3.f;
	else if (!mobile) tier = 1.f;
	return tier * 1.e6f + std::max(0.f, std::min(cost, 999999.f));
}

void CMilitaryManager::UpdateSpamFireHold()
{
	// Every 15 frames: O(team units) def filter; the ranged snapshot is read
	// only when such a hull is outside its controller (usually none).
	const int frame = circuit->GetLastFrame();
	std::vector<int> nearby;
	bool refreshed = false;
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		IUnitTask* task = unit->GetTask();
		CCircuitDef* cdef = unit->GetCircuitDef();
		if (cdef->IsSurfaceFireOnly() && !unit->IsDead()
			&& task != nullptr && task->GetType() != IUnitTask::Type::PLAYER
			&& !task->IsExternalControlled()) {
			const AIFloat3& pos = unit->GetPos(frame);
			const bool submerged = cdef->IsInWater(
				circuit->GetMap()->GetElevationAt(pos.x, pos.z), pos.y);
			const CCircuitDef::FireT want = submerged
				? CCircuitDef::FireType::HOLD : cdef->GetFireState();
			unit->TrySetFireState(want);
			if (submerged && unit->GetTarget() != nullptr)
				unit->CmdSetTarget(nullptr);
		}
		if (!cdef->IsAttrRanged()) continue;
		const RangedPolicy& p = cdef->GetRangedPolicy();
		if (!p.fireAtWill || p.alwaysFireAtWill || p.coordinated || !p.HasSpam()) continue;
		if (unit->IsDead() || task == nullptr || task->GetType() == IUnitTask::Type::NIL
			|| task->GetType() == IUnitTask::Type::PLAYER || task->IsExternalControlled()) continue;
		// The ranged controller (the ENGAGE task or a controller lease of a ranged hull,
		// D-440; ARTY before the merge) owns its fire state.
		if (task->GetType() == IUnitTask::Type::FIGHTER
			&& (static_cast<IFighterTask*>(task)->GetFightType() == IFighterTask::FightType::ARTY
				|| static_cast<IFighterTask*>(task)->GetFightType() == IFighterTask::FightType::ENGAGE)) continue;
		if (dynamic_cast<CLeaseTask*>(task) != nullptr) continue;
		auto world = GetRangedWorld();
		if (!refreshed) { world->Refresh(); refreshed = true; }
		const AIFloat3& pos = unit->GetPos(frame);
		const float range = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
		world->Nearby(pos, range + 64.f, nearby);
		// Owner 2026-11-24 (Baryon AI 8 Catapults retreating past Titans): hold only when
		// everything in weapon range is spam. With any non-spam ground enemy in range, keep
		// the def fire state and make the best one the priority target (BAR priority fire
		// also applies during the retreat MOVE): heavy porc / LRPC / TML / priority defs
		// (Titan) first, then structures, then cost. Same rule while idle.
		bool spam = false;
		int best = -1; float bestScore = -1.f;
		for (int i : nearby) {
			const auto& c = world->Contacts()[i];
			if (c.pos.y < -20.f || (c.def != nullptr && c.def->IsAbleToFly()) || c.airDot) continue;
			if (pos.SqDistance2D(c.pos) > SQUARE(range + c.radius)) continue;
			if (CRangedEngagement::Spam(p, c)) { spam = true; continue; }
			if (c.def == nullptr || !(c.def->GetCategory() & cdef->GetTargetCategory())) continue;
			const float score = HighValueScore(cdef, c.def, c.cost, c.mobile);
			if (score > bestScore) { bestScore = score; best = c.id; }
		}
		const bool hold = spam && best < 0;
		const CCircuitDef::FireT want = hold ? CCircuitDef::HOLD : cdef->GetFireState();
		if (unit->GetRequestedFireState() != want) {
			circuit->LOG("SPAMHOLD: %s %d %s (task type %d)", cdef->GetDef()->GetName(), unit->GetId(),
				hold ? "holds: only spam in range" : "default fire state", int(task->GetType()));
		}
		unit->TrySetFireState(want);  // repeats are dropped by CmdSetFireState
		if (best >= 0 && unit->GetPriorityTarget() != best) {
			circuit->LOG("SPAMHOLD: %s %d targets %d (task type %d)", cdef->GetDef()->GetName(), unit->GetId(), best, int(task->GetType()));
			TRY_UNIT(circuit, unit, unit->CmdPriorityTarget(best); )
		}
	}
}

void CMilitaryManager::SetStealthDodge(CCircuitUnit* unit, float radius)
{
	if (unit == nullptr) return;
	if (radius <= 0.f) { stealthDodge.erase(unit->GetId()); return; }
	stealthDodge[unit->GetId()].radius = radius;
}

int CMilitaryManager::GetStealthDodgeUntil(CCircuitUnit* unit) const
{
	if (unit == nullptr) return 0;
	auto it = stealthDodge.find(unit->GetId());
	return it == stealthDodge.end() ? 0 : it->second.until;
}

AIFloat3 CMilitaryManager::GetStealthDodgeFrom(CCircuitUnit* unit) const
{
	if (unit == nullptr) return AIFloat3(-1.f, 0.f, -1.f);
	auto it = stealthDodge.find(unit->GetId());
	return it == stealthDodge.end() ? AIFloat3(-1.f, 0.f, -1.f) : it->second.from;
}

void CMilitaryManager::SetStealthDodgeParams(float step, int holdFrames, float staticRadius)
{
	stealthDodgeStep = std::max(64.f, step);
	stealthDodgeHold = std::max(6, holdFrames);
	stealthDodgeStatic = std::max(0.f, staticRadius);
}

void CMilitaryManager::UpdateStealthDodge()
{
	// Cost: every 3 frames, per registered unit (script keeps at most a dozen
	// per AI) one engine radius query returning K visible enemy ids, O(K) enemy
	// lookups; a MOVE only while a contact is inside the radius, re-sent at
	// most every 15 frames unless the escape direction turns by > 45 degrees.
	if (stealthDodge.empty()) return;
	const int frame = circuit->GetLastFrame();
	CEnemyManager* enemyMgr = circuit->GetEnemyManager();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	for (auto it = stealthDodge.begin(); it != stealthDodge.end();) {
		CCircuitUnit* unit = circuit->GetTeamUnit(it->first);
		if (unit == nullptr || unit->IsDead()) { it = stealthDodge.erase(it); continue; }
		SStealthDodge& d = it->second;
		const AIFloat3 pos = unit->GetPos(frame);
		const std::vector<int>& ids = circuit->GetCallback()->GetEnemyUnitIdsIn(pos, d.radius, false);
		AIFloat3 push(0.f, 0.f, 0.f);
		float nearest = d.radius, strongest = 0.f;
		const float mySpeed = unit->GetCircuitDef()->GetSpeed();  // elmos/s
		for (int id : ids) {
			const CEnemyUnit* e = enemyMgr->GetEnemyUnit(id);
			if (e == nullptr) continue;
			const CCircuitDef* edef = e->GetCircuitDef();
			// planes count too (owner 2026-11-24): a low pass decloaks like any unit
			AIFloat3 away = pos - e->GetPos();
			away.y = 0.f;
			const float dist = std::max(1.f, away.Length2D());
			// a structure cannot walk into a cloaked unit: only very close ones count
			if (edef != nullptr && !edef->IsMobile() && dist > stealthDodgeStatic) continue;
			nearest = std::min(nearest, dist);
			const float w = (d.radius - dist) / d.radius + 0.05f;
			AIFloat3 step = away / dist;
			// Sidestep (owner 2026-11-24): a contact faster than us that heads our
			// way cannot be outrun; step off its line of travel instead.
			AIFloat3 vel = e->GetVel();
			vel.y = 0.f;
			const float vlen = vel.Length2D();
			if (vlen * FRAMES_PER_SEC > mySpeed * 1.1f && vel.x * away.x + vel.z * away.z > 0.5f * vlen * dist) {
				const AIFloat3 v = vel / vlen;
				AIFloat3 side(-v.z, 0.f, v.x);
				if (side.x * away.x + side.z * away.z < 0.f) side = side * -1.f;  // the side we already are on
				step = side;
			}
			push += step * w;
			if (w > strongest) { strongest = w; d.from = e->GetPos(); }
		}
		const float plen = push.Length2D();
		if (plen < 1e-4f) { ++it; continue; }
		AIFloat3 dir = push / plen;
		dir.y = 0.f;
		const bool turned = d.dir.x * dir.x + d.dir.z * dir.z < 0.707f;
		d.until = frame + stealthDodgeHold;
		if (!turned && frame - d.lastCmd < 15) { ++it; continue; }
		// away first, then 45 and 90 degrees either side; a point the unit can reach
		static const float angles[] = {0.f, 0.785f, -0.785f, 1.571f, -1.571f};
		for (float a : angles) {
			const float c = std::cos(a), s = std::sin(a);
			const AIFloat3 v(dir.x * c - dir.z * s, 0.f, dir.x * s + dir.z * c);
			AIFloat3 to = pos + v * stealthDodgeStep;
			CTerrainManager::CorrectPosition(to);
			if (!terrainMgr->CanMoveToPos(unit->GetArea(), to)) continue;
			TRY_UNIT(circuit, unit,
				unit->CmdMoveTo(to, UNIT_CMD_OPTION, frame + FRAMES_PER_SEC * 3);
			)
			if (frame - d.lastCmd > FRAMES_PER_SEC * 10) {
				circuit->LOG("STEALTHDODGE: %s %d contact %.0f away, moving %.0f toward (%.0f,%.0f)",
					unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), nearest, stealthDodgeStep, to.x, to.z);
			}
			d.lastCmd = frame;
			d.dir = v;
			++stealthDodgeCount;
			break;
		}
		++it;
	}
}

void CMilitaryManager::UpdateAssaultMicro()
{
	if (!assaultMicro) assaultMicro = std::make_shared<CAssaultMicro>(circuit);
	assaultMicro->Update();
}

void CMilitaryManager::UpdateEngageMicro()
{
	if (!engageMicro) engageMicro = std::make_shared<CEngageMicro>(circuit);
	engageMicro->Update();
}

void CMilitaryManager::UpdateSensorGuards()
{
	if (!sensorInfo.isEnabled || !sensorInfo.rebalance) {
		return;
	}
	ZoneScoped;

	std::vector<CCircuitUnit*> surplus;
	static const bool rangedTrace=std::getenv("CIRCUIT_RANGED_TRACE")!=nullptr;
	for (IFighterTask::FightType type : {IFighterTask::FightType::ATTACK, IFighterTask::FightType::DEFEND,
			IFighterTask::FightType::GUARD}) {
		if (type==IFighterTask::FightType::GUARD && !HasRangedUnits()) continue;
		for (IFighterTask* task : GetTasks(type)) {
			if(rangedTrace && HasRangedUnits()) circuit->LOG("RANGED: sensor group type=%d sensors=%d members=%u",int(type),CountSensors(task),unsigned(task->GetAssignees().size()));
			if (HasRangedUnits() && CountSensors(task)==int(task->GetAssignees().size())) {
				// A sensor built before the first ranged gun may already own a
				// sensor-only staging squad. Let it join an uncovered ranged cohort
				// without stripping a fighting squad of its existing escort.
				for (CCircuitUnit* unit : task->GetAssignees()) {
					AIFloat3 destination;
					if (rangedWorld->Escort(unit,destination)) surplus.push_back(unit);
				}
				continue;
			}
			// Guard groups can contain real defensive combat units. Only an
			// entirely sensor-only guard is eligible for the ranged reassignment.
			if (type==IFighterTask::FightType::GUARD) continue;
			int slack = CountSensors(task) - sensorInfo.maxPerSquad;
			if (slack <= 0) {
				continue;
			}
			for (CCircuitUnit* unit : task->GetAssignees()) {
				if (slack <= 0) {
					break;
				}
				if (IsSensorUnit(unit->GetCircuitDef())) {
					surplus.push_back(unit);
					--slack;
				}
			}
		}
	}
	for (CCircuitUnit* unit : surplus) {
		if (unit->GetTask() == nullptr) {  // an earlier release may have retasked it
			continue;
		}
		// Ranged staging releases need the explicit handover overload: the
		// one-argument AssignTask only removes idle membership, not a live squad.
		// Preserve the legacy rebalancer path outside this opt-in cohort.
		if (HasRangedUnits()) AssignTask(unit, Enqueue(TaskF::Common(IFighterTask::FightType::SUPPORT)));
		else AssignTask(unit);
	}
	if (!surplus.empty()) {
		circuit->LOG("SENSOR: released %i surplus escort(s)", int(surplus.size()));
	}
}

float CMilitaryManager::GetReachableGroupThreat(CCircuitUnit* leader) const
{
	float threat = -1.f;
	if (leader != nullptr && circuit->GetTeamUnit(leader->GetId()) == leader) {
		CTerrainManager* terrainMgr = circuit->GetTerrainManager();
		for (const CEnemyManager::SEnemyGroup& g : circuit->GetEnemyManager()->GetEnemyGroups()) {
			if (g.units.empty() || !terrainMgr->CanMoveToPos(leader->GetArea(), g.pos)) {
				continue;
			}
			threat = std::max(threat, g.influence);
		}
	}
	if (threat < 0.f) {  // nothing reachable is known: fall back to the legacy bar
		threat = circuit->GetEnemyManager()->GetPreMaxGroupThreat();
	}
	return threat;
}

bool CMilitaryManager::SetDebugStrike(int weapon, int mode, float x, float z, int team)
{
	if (!debug::ValidWeapon(weapon)) return false;
	debug::Strike& s = GetDebugStrike(weapon);
	const bool ok = debug::Set(s, debug::Mode(mode), x, z, team,
			CTerrainManager::GetTerrainWidth(), CTerrainManager::GetTerrainHeight(), circuit->GetTeamId());
	if (ok) {
		circuit->LOG("DEBUG: %s strike set: %s", debug::WeaponName(weapon), debug::Describe(s, 0).c_str());
	} else {
		circuit->LOG("DEBUG: %s strike refused: mode=%i x=%.0f z=%.0f team=%i", debug::WeaponName(weapon), mode, x, z, team);
	}
	return ok;
}

bool CMilitaryManager::SetDebugStrikePlayer(int weapon, int player)
{
	if (!debug::ValidWeapon(weapon)) return false;
	debug::Strike& s = GetDebugStrike(weapon);
	const int team = (player >= 0) ? circuit->GetGame()->GetPlayerTeam(player) : -1;  // -1: unknown or spectator
	const bool ok = debug::SetPlayer(s, player, team, circuit->GetTeamId());
	if (ok) {
		circuit->LOG("DEBUG: %s strike set: %s (player %i plays team %i)", debug::WeaponName(weapon), debug::Describe(s, 0).c_str(), player, team);
	} else {
		circuit->LOG("DEBUG: %s strike refused: player=%i team=%i", debug::WeaponName(weapon), player, team);
	}
	return ok;
}

std::string CMilitaryManager::GetDebugStrikeState(int weapon) const
{
	const debug::Strike& s = debugStrikes[debug::ValidWeapon(weapon) ? weapon : debug::NUKE];
	int units = 0;
	if (weapon == debug::GOAL) {
		if (s.Active() && (debugGoalTask != nullptr) && !debugGoalTask->IsDead()) {
			units = int(debugGoalTask->GetAssignees().size());
		}
	} else if (s.Active()) {  // the handful of SUPER tasks, only while a strike is on
		for (const IFighterTask* task : GetTasks(IFighterTask::FightType::SUPER)) {
			const CSuperTask* st = static_cast<const CSuperTask*>(task);
			if (st->IsDebugEngaged(weapon)) ++units;
		}
	}
	return debug::Describe(s, units);
}

/*
 * Debug goal (owner 2026-11-01): a military unit of ours, mobile and armed,
 * not a constructor or commander, held by this manager's normal tasks - any
 * fighter task but a spam route, a super static's or a transport ferry, or
 * idle or retreating - not by a player, a gadget or the goal itself.
 */
bool CMilitaryManager::IsDebugGoalCandidate(CCircuitUnit* unit) const
{
	if ((unit == nullptr) || unit->IsDead()) return false;
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if ((cdef == nullptr) || !cdef->IsMobile() || !cdef->IsAttacker() || cdef->IsBuilder() || cdef->IsRoleComm()) return false;
	const IUnitTask* task = unit->GetTask();
	if ((task == nullptr) || (task->GetManager() != this) || task->IsDead() || (task == debugGoalTask)
		|| task->IsExternalControlled()) return false;
	switch (task->GetType()) {
		case IUnitTask::Type::IDLE:
		case IUnitTask::Type::RETREAT: return true;
		case IUnitTask::Type::FIGHTER: break;
		default: return false;
	}
	const IFighterTask* ft = static_cast<const IFighterTask*>(task);
	switch (ft->GetFightType()) {
		case IFighterTask::FightType::SUPER:
		case IFighterTask::FightType::FERRY:
		case IFighterTask::FightType::GOAL: return false;
		case IFighterTask::FightType::ROUTE: {
			const CRouteTask* route = dynamic_cast<const CRouteTask*>(ft);
			return (route == nullptr) || !route->IsSpam();
		}
		default: return true;
	}
}

/*
 * Every 2 s: while the goal is on, every candidate in reach joins the one goal
 * task (units finished later and units back from elsewhere too); a new goal
 * (serial) or off ends that task, and its members go back to the idle task,
 * where the normal assignment takes them. O(army) per call, plus O(army x
 * targets) for a player goal.
 */
void CMilitaryManager::UpdateDebugGoal()
{
	debug::Strike& s = debugStrikes[debug::GOAL];
	CDebugGoalTask* task = static_cast<CDebugGoalTask*>(debugGoalTask);
	if ((task != nullptr) && (task->IsDead() || !s.Active() || (task->GetSerial() != s.serial))) {
		const int members = int(task->GetAssignees().size());
		const char* why = !s.Active() ? "off" : (task->IsDead() ? "task gone" : "new goal");
		if (!task->IsDead()) AbortTask(task);  // members to the idle task: normal behaviour
		circuit->LOG("DEBUG: goal ended (%s): %i unit(s) back to normal behaviour", why, members);
		AssignOwnedReference<IUnitTask>(debugGoalTask, nullptr);
		task = nullptr;
	}
	if (!s.Active()) return;
	if (task == nullptr) {
		task = new CDebugGoalTask(this, s.serial);
		updateTasks.push_back(task);
		TaskAdded(task);
		AssignOwnedReference<IUnitTask>(debugGoalTask, task);  // updateTasks holds the first reference, we the second
		circuit->LOG("DEBUG: goal started: %s", debug::Describe(s, 0).c_str());
	}

	const int frame = circuit->GetLastFrame();
	const bool pos = (s.mode == debug::Mode::POS);
	const float reach = debug::GoalReach(s.mode, CTerrainManager::GetTerrainWidth(), CTerrainManager::GetTerrainHeight());
	const AIFloat3 goal(s.x, 0.f, s.z);
	if (!pos) task->RefreshTargets();
	// AssignTask runs script hooks that may destroy units: ids, resolved one by one
	std::vector<int> ids;
	ids.reserve(army.size());
	for (CCircuitUnit* unit : army) ids.push_back(unit->GetId());
	int joined = 0;
	for (const int id : ids) {
		CCircuitUnit* unit = circuit->GetTeamUnit(id);
		if (!IsDebugGoalCandidate(unit) || task->IsDead()) continue;
		const AIFloat3 at = unit->GetPos(frame);
		if (pos ? (at.SqDistance2D(goal) > SQUARE(reach)) : (task->NearestTarget(at) < 0)) continue;
		AssignTask(unit, task);
		if (unit->GetTask() == task) ++joined;
	}
	if (joined > 0) {
		circuit->LOG("DEBUG: goal took %i unit(s), %i in the goal: %s", joined, int(task->GetAssignees().size()),
				debug::Describe(s, int(task->GetAssignees().size())).c_str());
	}
}

strategic::Overnuke& CMilitaryManager::GetOvernuke()
{
	return circuit->GetAllyTeam()->GetOvernuke();
}

const std::vector<strategic::ProbeCluster>& CMilitaryManager::GetProbeClusters()
{
	const int frame = circuit->GetLastFrame();
	if (!pulseInfo.isEnabled || !pulseInfo.probe) {
		probeClusters.clear();
		return probeClusters;
	}
	if (frame < probeNextFrame) {
		return probeClusters;
	}
	probeNextFrame = frame + pulseInfo.probeRefreshFrames;
	// One pass over the enemy units: observed contacts (any, identified or a
	// bare dot) are the signatures; identified structure images out of radar
	// and LOS whose spot our radar covers and our LOS does not are the ghosts.
	CMapManager* mapMgr = circuit->GetMapManager();
	std::vector<strategic::Ghost> ghosts;
	std::vector<strategic::Point> contacts;
	int imagesOut = 0, jammedOut = 0;
	// Owner 2026-12-11: known static jammer images (identified, alive as far as
	// we know), the evidence for jammed images out of our radar coverage. One
	// extra pass over the enemy units every probeRefreshFrames; the list is a
	// handful of jammers, so the per-image test below is a short scan.
	probeJammers.clear();
	if (pulseInfo.probeJammerImages && !pulseInfo.staticJammerRadius.empty()) {
		for (const auto& kv : circuit->GetEnemyManager()->GetEnemyUnits()) {
			const CEnemyUnit* e = kv.second;
			const CCircuitDef* d = e->GetCircuitDef();
			if ((d == nullptr) || (e->GetData().losStatus & (SEnemyData::LosMask::DYING | SEnemyData::LosMask::DEAD))) continue;
			const auto it = pulseInfo.staticJammerRadius.find(d->GetId());
			if (it == pulseInfo.staticJammerRadius.end()) continue;
			const AIFloat3& p = e->GetPos();
			if (!std::isfinite(p.x) || !std::isfinite(p.z) || (p.x < 0.f) || (p.z < 0.f)) continue;
			const float r = it->second + pulseInfo.probeJammerMargin;
			probeJammers.push_back({p.x, p.z, r * r});
		}
	}
	auto jammed = [this](const AIFloat3& p) {
		for (const auto& j : probeJammers) {
			const float dx = p.x - j.x, dz = p.z - j.z;
			if (dx * dx + dz * dz <= j.sqRadius) return true;
		}
		return false;
	};
	for (const auto& kv : circuit->GetEnemyManager()->GetEnemyUnits()) {
		const CEnemyUnit* e = kv.second;
		const auto status = e->GetData().losStatus;
		if (status & (SEnemyData::LosMask::DYING | SEnemyData::LosMask::DEAD)) continue;
		const AIFloat3& p = e->GetPos();
		if (!std::isfinite(p.x) || !std::isfinite(p.z) || (p.x < 0.f) || (p.z < 0.f)) continue;
		if (e->IsInRadarOrLOS()) {
			contacts.push_back({p.x, p.z});
			continue;
		}
		const CCircuitDef* d = e->GetCircuitDef();
		if ((d == nullptr) || d->IsMobile() || d->IsAbleToFly() || e->IsIgnore()
			|| (status & (SEnemyData::LosMask::HIDDEN | SEnemyData::LosMask::NEUTRAL))) continue;
		if (mapMgr->IsInLOS(p)) {
			++imagesOut;
			continue;
		}
		if (!mapMgr->IsInRadar(p)) {
			if (probeJammers.empty() || !jammed(p)) {
				++imagesOut;
				continue;
			}
			++jammedOut;  // under a known jammer's bubble, out of our radar: counted as jammed
		}
		ghosts.push_back({{p.x, p.z}, d->GetCostM()});
	}
	const auto quiet = strategic::UnsignedGhosts(ghosts, contacts, pulseInfo.probeClearRadius);
	const size_t before = probeClusters.size();
	probeClusters = strategic::ProbeClusters(quiet, pulseInfo.probeRadius, pulseInfo.probeMinGhosts);
	if ((probeClusters.size() != before) || (!probeClusters.empty() && (frame / pulseInfo.probeRefreshFrames) % 12 == 0)) {
		circuit->LOG("PROBE: clusters=%zu ghostsInRadar=%zu unsigned=%zu imagesOutOfRadar=%i jammedOutOfRadar=%i jammers=%zu contacts=%zu best=%i at (%.0f,%.0f)",
				probeClusters.size(), ghosts.size(), quiet.size(), imagesOut, jammedOut, probeJammers.size(), contacts.size(),
				probeClusters.empty() ? 0 : probeClusters[0].count,
				probeClusters.empty() ? -1.f : probeClusters[0].center.x, probeClusters.empty() ? -1.f : probeClusters[0].center.z);
	}
	return probeClusters;
}

void CMilitaryManager::AddProbeOrder(const AIFloat3& site, const AIFloat3& aim, int expires)
{
	const int frame = circuit->GetLastFrame();
	probeOrders.erase(std::remove_if(probeOrders.begin(), probeOrders.end(),
			[frame](const SProbeOrder& o) { return o.expires <= frame; }), probeOrders.end());
	probeOrders.push_back({site, aim, expires});
}

bool CMilitaryManager::TakeProbeOrder(const AIFloat3& junoPos, AIFloat3& aim)
{
	const int frame = circuit->GetLastFrame();
	for (auto it = probeOrders.begin(); it != probeOrders.end(); ++it) {
		if ((it->expires <= frame) || (it->site.SqDistance2D(junoPos) > SQUARE(400.f))) continue;
		aim = it->aim;
		// The images may have shifted while the Juno was built: the nearest
		// current cluster within a blast radius of the old aim wins.
		float bestSq = SQUARE(pulseInfo.probeRadius);
		for (const strategic::ProbeCluster& c : GetProbeClusters()) {
			const AIFloat3 p(c.center.x, 0.f, c.center.z);
			const float sq = p.SqDistance2D(it->aim);
			if (sq <= bestSq) { bestSq = sq; aim = p; }
		}
		aim.y = circuit->GetMap()->GetElevationAt(aim.x, aim.z);
		probeOrders.erase(it);
		return true;
	}
	return false;
}

springai::AIFloat3 CMilitaryManager::GetOvernukePos() const
{
	const strategic::Overnuke& overnuke = circuit->GetAllyTeam()->GetOvernuke();
	return springai::AIFloat3(overnuke.Pos().x, 0.f, overnuke.Pos().z);
}

bool CMilitaryManager::AllyTeamRoll(const std::string& key, float chance)
{
	bool first = false;
	const bool on = circuit->GetAllyTeam()->TeamRoll(key, chance, first);
	if (first) {
		circuit->LOG("TEAM ROLL: %s %s (chance %.0f%%, drawn by this AI for ally team %i)", key.c_str(),
				on ? "ON" : "off", chance * 100.f, circuit->GetAllyTeamId());
	}
	return on;
}

void CMilitaryManager::SetOvernukeFirstRoll(int lo, int hi)
{
	circuit->GetAllyTeam()->GetOvernuke().SetFirstRoll(lo, hi);
}

float CMilitaryManager::GetOvernukeRadius() const
{
	return circuit->GetAllyTeam()->GetOvernuke().Radius();
}

springai::AIFloat3 CMilitaryManager::GetCombatFocusPos() const
{
	const int frame = circuit->GetLastFrame();
	const IFighterTask* best = nullptr;
	float bestPower = 0.f;
	for (const IFighterTask* task : GetTasks(IFighterTask::FightType::ATTACK)) {
		if ((best == nullptr) || (task->GetAttackPower() > bestPower)) {
			bestPower = task->GetAttackPower();
			best = task;
		}
	}
	if (best != nullptr) {
		const CCircuitUnit* leader = static_cast<const ISquadTask*>(best)->GetLeader();
		if (leader != nullptr) {
			return static_cast<const ISquadTask*>(best)->GetLeaderPos(frame);
		}
	}
	// No army out: the enemy centroid is the best available guess at where the
	// fighting is about to be.
	const springai::AIFloat3& ePos = circuit->GetEnemyManager()->GetEnemyPos();
	if (geom::is_valid(ePos)) {
		return ePos;
	}
	return springai::AIFloat3(-RgtVector);
}

void CMilitaryManager::UpdateDefence()
{
	ZoneScoped;

	const int frame = circuit->GetLastFrame();
	decltype(buildDefence)::iterator ibd = buildDefence.begin();
	while (ibd != buildDefence.end()) {
		const auto& defElem = ibd->second.back();
		if (frame >= defElem.second) {
			CCircuitDef* buildDef = defElem.first;
			if (buildDef->IsAvailable(frame)) {
				circuit->GetBuilderManager()->Enqueue(TaskB::Common(IBuilderTask::BuildType::DEFENCE,
						IBuilderTask::Priority::NORMAL, buildDef, ibd->first, 0.f, true, 0));
			}
			ibd->second.pop_back();
		}
		if (ibd->second.empty()) {
			ibd = buildDefence.erase(ibd);
		} else {
			++ibd;
		}
	}
	if (buildDefence.empty()) {
		circuit->GetScheduler()->RemoveJob(defend);
		defend = nullptr;
	}
}

void CMilitaryManager::MakeBaseDefence(const AIFloat3& pos)
{
	if (circuit->IsLoadSave()) {
		return;
	}
	const BuildVector& baseDefence = GetSideInfo().baseDefence;
	if (baseDefence.empty()) {
		return;
	}
	buildDefence.emplace_back(pos, baseDefence);
	if (defend == nullptr) {
		defend = CScheduler::GameJob(&CMilitaryManager::UpdateDefence, this);
		circuit->GetScheduler()->RunJobEvery(defend, FRAMES_PER_SEC);
	}
}

void CMilitaryManager::AddSensorDefs(const std::set<CCircuitDef*>& buildDefs)
{
	radarDefs.AddDefs(buildDefs);
	sonarDefs.AddDefs(buildDefs);

	// DEBUG
//	std::vector<std::pair<std::string, CAvailList<SSensorExt>*>> vec = {{"Radar", &radarDefs}, {"Sonar", &sonarDefs}};
//	for (const auto& kv : vec) {
//		circuit->LOG("----%s Sensor----", kv.first.c_str());
//		for (const auto& si : kv.second->GetInfos()) {
//			circuit->LOG("%s | costM=%f | costE=%f | radius=%f | efficiency=%f", si.cdef->GetDef()->GetName(),
//					si.cdef->GetCostM(), si.cdef->GetCostE(), si.data.radius, si.score);
//		}
//	}
}

void CMilitaryManager::RemoveSensorDefs(const std::set<CCircuitDef*>& buildDefs)
{
	radarDefs.RemoveDefs(buildDefs);
	sonarDefs.RemoveDefs(buildDefs);

	// DEBUG
//	std::vector<std::pair<std::string, CAvailList<SSensorExt>*>> vec = {{"Radar", &radarDefs}, {"Sonar", &sonarDefs}};
//	for (const auto& kv : vec) {
//		circuit->LOG("----Remove %s Sensor----", kv.first.c_str());
//		for (const auto& si : kv.second->GetInfos()) {
//			circuit->LOG("%s | costM=%f | costE=%f | radius=%f | efficiency=%f", si.cdef->GetDef()->GetName(),
//					si.cdef->GetCostM(), si.cdef->GetCostE(), si.data.radius, si.score);
//		}
//	}
}

const CMilitaryManager::SSideInfo& CMilitaryManager::GetSideInfo() const
{
	return sideInfos[circuit->GetSideId()];
}

CCircuitDef* CMilitaryManager::GetLowSonar(const CCircuitUnit* builder) const
{
	const int frame = circuit->GetLastFrame();
	return sonarDefs.GetWorstDef([frame, builder](CCircuitDef* cdef, const SSensorExt& data) {
		return cdef->IsAvailable(frame) && ((builder == nullptr) || builder->GetCircuitDef()->CanBuild(cdef));
	});
}

CEnemyInfo* CMilitaryManager::FindBCombatTarget(CCircuitUnit* unit, const AIFloat3& pos,
		float powerMod, bool isTest)
{
	const AIFloat3& basePos = circuit->GetSetupManager()->GetBasePos();
	if (pos.SqDistance2D(basePos) > SQUARE(GetBaseDefRange())) {
		return nullptr;
	}

	CMap* map = circuit->GetMap();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CThreatMap* threatMap = circuit->GetThreatMap();
	CInfluenceMap* inflMap = circuit->GetInflMap();
	SArea* area = unit->GetArea();
	CCircuitDef* cdef = unit->GetCircuitDef();
	const float maxSpeed = SQUARE(cdef->GetSpeed() / FRAMES_PER_SEC);
	const float maxPower = threatMap->GetUnitPower(unit) * powerMod;
	const float weaponRange = cdef->GetMaxRange() * 0.9f;
	const int canTargetCat = cdef->GetTargetCategory();
	const int noChaseCat = cdef->GetNoChaseCategory();
	const float sqCommRadBegin = SQUARE(GetCommDefRadBegin());
	float minSqDist = SQUARE(GetCommDefRad(pos.distance2D(basePos)));

	CEnemyInfo* bestTarget = nullptr;
	CEnemyInfo* worstTarget = nullptr;
	threatMap->SetThreatType(unit);
	const CCircuitAI::EnemyInfos& enemies = circuit->GetEnemyInfos();
	for (auto& kv : enemies) {
		CEnemyInfo* enemy = kv.second;
		// TODO: check how close is another task, and its movement vector
		if (enemy->IsHidden() || (enemy->GetTasks().size() > 1)) {
			continue;
		}

		const AIFloat3& ePos = enemy->GetPos();
		const float sqDist = pos.SqDistance2D(ePos);
		if ((basePos.SqDistance2D(ePos) > sqCommRadBegin) && (sqDist > minSqDist)) {
			continue;
		}

		const float power = threatMap->GetThreatAt(ePos);
		if ((maxPower <= power)
			|| (inflMap->GetAllyDefendInflAt(ePos) < INFL_EPS)
			|| !terrainMgr->CanMoveToPos(area, ePos))
		{
			continue;
		}

		const AIFloat3& eVel = enemy->GetVel();
		if (eVel.SqLength2D() >= maxSpeed) {  // speed
			const AIFloat3 uVec = pos - ePos;
			const float dotProduct = eVel.dot2D(uVec);
//			if (dotProduct < 0) {  // direction (angle > 90 deg)
//				continue;
//			}
			if (dotProduct < SQRT_3_2 * sqrtf(eVel.SqLength2D() * uVec.SqLength2D())) {  // direction (angle > 30 deg)
				continue;
			}
		}

		int targetCat;
		const float elevation = map->GetElevationAt(ePos.x, ePos.z);
		const bool IsInWater = cdef->IsPredictInWater(elevation);
		CCircuitDef* edef = enemy->GetCircuitDef();
		if (edef != nullptr) {
			targetCat = edef->GetCategory();
			if (((targetCat & canTargetCat) == 0)
				|| circuit->GetCircuitDef(edef->GetId())->IsIgnore()
				|| (edef->IsAbleToFly() && !(IsInWater ? cdef->HasSubToAir() : cdef->HasSurfToAir())))  // notAA
			{
				continue;
			}
			float elevation = map->GetElevationAt(ePos.x, ePos.z);
			if (edef->IsInWater(elevation, ePos.y)) {
				if (!(IsInWater ? cdef->HasSubToWater() : cdef->HasSurfToWater())) {  // notAW
					continue;
				}
			} else {
				if (!(IsInWater ? cdef->HasSubToLand() : cdef->HasSurfToLand())) {  // notAL
					continue;
				}
			}
			if (ePos.y - elevation > weaponRange) {
				continue;
			}
		} else {
			if (!(IsInWater ? cdef->HasSubToWater() : cdef->HasSurfToWater()) && (ePos.y < -SQUARE_SIZE * 5)) {  // notAW
				continue;
			}
			targetCat = UNKNOWN_CATEGORY;
		}

		if (enemy->IsInRadarOrLOS()) {
			if (isTest) {
				return enemy;
			}
			if ((targetCat & noChaseCat) == 0) {
				bestTarget = enemy;
				minSqDist = sqDist;
			} else if (bestTarget == nullptr) {
				worstTarget = enemy;
			}
		}
	}
	if (bestTarget == nullptr) {
		bestTarget = worstTarget;
	}

	return bestTarget;
}

float CMilitaryManager::GetRangeUnitCountCompensatorScale()
{
	if (threatRangeScaling.frame < circuit->GetLastFrame()) {
		threatRangeScaling.frame = circuit->GetLastFrame() + TEAM_SLOWUPDATE_RATE - 1;
		const int enemyTeamSize = circuit->GetEnemyTeamSize();
		const int totalEnemies = circuit->GetEnemyInfos().size();
		const int enemyCountMinToStartScaling = threatRangeScaling.enemyCountPerEnemyTeamToStartScaling * enemyTeamSize;
		const int enemyCountForMaxScale = threatRangeScaling.enemyCountPerEnemyTeamToEndScaling * enemyTeamSize;
		const float rateAdjPerUnit = 1.0f / (float)(enemyCountForMaxScale - enemyCountMinToStartScaling);
		threatRangeScaling.scale = std::min(1.0f, std::max(threatRangeScaling.endScaleValue, 1.0f - (totalEnemies - enemyCountMinToStartScaling) * rateAdjPerUnit));
//		circuit->LOG("getRangeUnitCountCompensatorScale: %f, totalEnemies %i, minEnemyCountBeforeScaling %i, rateAdjPerUnit %f",
//				threatRangeScaling.scale, totalEnemies, enemyCountMinToStartScaling, rateAdjPerUnit);
	}
	return threatRangeScaling.scale;
}

std::shared_ptr<CRangedWorld> CMilitaryManager::GetRangedWorld()
{
	if (!rangedWorld) rangedWorld = std::make_shared<CRangedWorld>(circuit);
	return rangedWorld;
}

std::string CMilitaryManager::DescribeGroups(int minTaskMembers) const
{
	return monitor::DescribeGroups(circuit, minTaskMembers);
}

std::string CMilitaryManager::DescribeUnitGroups(int unitId) const
{
	return monitor::DescribeUnit(circuit, unitId);
}

std::string CMilitaryManager::DescribeMonitorCodes() const
{
	return monitor::Dictionary();
}

CCircuitDef* CMilitaryManager::BattleGroupAirRequest(CCircuitUnit* factory) const
{
	const CBattleGroupController* groups = circuit->GetBattleGroupController();
	return (groups != nullptr && factory != nullptr) ? groups->AirRequest(factory->GetCircuitDef()) : nullptr;
}

CCircuitDef* CMilitaryManager::BattleGroupCrewRequest(CCircuitUnit* factory) const
{
	const CBattleGroupController* groups = circuit->GetBattleGroupController();
	return (groups != nullptr && factory != nullptr) ? groups->CrewRequest(factory->GetCircuitDef()) : nullptr;
}

bool CMilitaryManager::HasRangedUnits() const
{
	return rangedWorld && rangedWorld->HasMembers();
}

IUnitTask* CMilitaryManager::TryMakeRangedTask(CCircuitUnit* unit)
{
	if (unit == nullptr) return nullptr;
	CCircuitDef* def = unit->GetCircuitDef();
	// D-509: a type bound to an escort preset (the T1 anti-air bots) rides
	// with a battle group under the escort controller's lease. Here, not in
	// DefaultMakeTask, because script asks this before any role's policy.
	if (CEscortController* escort = circuit->GetEscortController(); escort != nullptr
			&& def->IsMobile() && !def->IsAbleToFly()) {
		if (IUnitTask* lease = escort->MakeLease(unit)) return lease;
	}
	// Ordinary assignment only: specialist missions and player control keep
	// their owner. No polling loop steals already assigned units.
	if (!def->HasEngagementPolicy() || !def->IsMobile() || !def->IsLander()
			|| def->IsAbleToFly() || def->IsRoleTrans()) return nullptr;
	// D-430, D-432: a type bound to a skirmisher or backline preset holds
	// that controller's lease instead of an engagement task; the engagement is
	// the same.
	if (CSkirmisherController* controller = circuit->GetSkirmisherController()) {
		if (IUnitTask* lease = controller->MakeLease(unit)) return lease;
	}
	if (CSupportController* controller = circuit->GetSupportController()) {
		if (IUnitTask* lease = controller->MakeLease(unit)) return lease;
	}
	return Enqueue(TaskF::Common(IFighterTask::FightType::ENGAGE));
}

IUnitTask* CMilitaryManager::MakeTask(CCircuitUnit* unit)
{
    if (!externalOwnerRule.empty() && externalOwnerCandidates.count(unit->GetId())
        && unit->GetUnit()->GetRulesParamFloat(externalOwnerRule.c_str(),-1.f) >= 0.f)
        return EnqueueExternalControl(externalOwnerRule);
    return ITaskModule::MakeTask(unit);
}

void CMilitaryManager::UpdateExternalControl()
{
    if (externalOwnerRule.empty()) return;
    // Lifecycle membership avoids an army census. Creation can precede BAR's
    // attachment RulesParam, so inspect these few candidates at the EXISTING
    // idle-dispatch cadence. O(candidate drones), no per-army wrappers/orders.
    // Reacquire IDs; capture/destruction clears membership. External tasks
    // release themselves when the gadget clears its owner, including death.
    // AssignTask invokes script hooks; those may destroy another candidate.
    // Retain an ID snapshot (capacity reused), never a set iterator across it.
    externalOwnerSnapshot.assign(externalOwnerCandidates.begin(),externalOwnerCandidates.end());
    for (const int id : externalOwnerSnapshot) {
        auto* unit=circuit->GetTeamUnit(id);
        if (!unit || unit->IsDead()) { externalOwnerCandidates.erase(id); continue; }
        auto* task=unit->GetTask();
        if (!task || task->GetManager()!=this || task->IsExternalControlled()
            || task->GetType()==IUnitTask::Type::PLAYER) continue;
        if (unit->GetUnit()->GetRulesParamFloat(externalOwnerRule.c_str(),-1.f) < 0.f) continue;
        auto* external=EnqueueExternalControl(externalOwnerRule);
        AssignTask(unit,external); // external AssignTo/Start never alter gadget commands
    }
}

CLeaseTask* CMilitaryManager::EnqueueLease(IUnitController* controller, IUnitTask* previous)
{
	auto* task = new CLeaseTask(this, controller, previous);
	updateTasks.push_back(task);
	TaskAdded(task);
	return task;
}

IUnitTask* CMilitaryManager::DefaultMakeTask(CCircuitUnit* unit)
{
	if (IUnitTask* ranged = TryMakeRangedTask(unit)) return ranged;
	// FIXME: Make central task assignment system.
	//        MilitaryManager should decide what tasks to merge.
	static const std::map<CCircuitDef::RoleT, IFighterTask::FightType> types = {
		{ROLE_TYPE(SCOUT),   IFighterTask::FightType::SCOUT},
		{ROLE_TYPE(RAIDER),  IFighterTask::FightType::RAID},
		{ROLE_TYPE(RIOT),    IFighterTask::FightType::DEFEND},
		{ROLE_TYPE(ARTY),    IFighterTask::FightType::ARTY},
		{ROLE_TYPE(AA),      IFighterTask::FightType::AA},
		{ROLE_TYPE(AH),      IFighterTask::FightType::AH},
		{ROLE_TYPE(BOMBER),  IFighterTask::FightType::BOMB},
		{ROLE_TYPE(SUPPORT), IFighterTask::FightType::SUPPORT},
		{ROLE_TYPE(MINE),    IFighterTask::FightType::SCOUT},  // FIXME
		{ROLE_TYPE(SUPER),   IFighterTask::FightType::SUPER},
		// NOTE: no TRANS entry here on purpose - this map is keyed on the main
		//       role, and a flying transport's main role is forced to AIR. The
		//       transport case is handled by IsRoleTrans() above.
	};
	CEnemyManager* enemyMgr = circuit->GetEnemyManager();
	IFighterTask* task = nullptr;
	CCircuitDef* cdef = unit->GetCircuitDef();
	/*
	 * Transports first, and by role *mask* rather than main role. A flying unit
	 * has its main role overwritten with AIR in the CFactoryManager constructor
	 * (`if (cdef.IsAbleToFly()) setRoles(ROLE_TYPE(AIR))`), so the
	 * {ROLE_TYPE(TRANS), FERRY} entry in the map below can never match an air
	 * transport - the mask keeps TRANS, the main role does not. Without this a
	 * transport fell through to Defend/ATTACK and was flown at the enemy, and a
	 * Legion transport tagged "support" went to CSupportTask and trailed the
	 * nearest squad instead.
	 */
	if (cdef->IsRoleTrans()) {
		task = Enqueue(TaskF::Common(IFighterTask::FightType::FERRY));
	} else if (cdef->IsRoleScout() && (GetTasks(IFighterTask::FightType::SCOUT).size() < maxScouts)) {

		task = Enqueue(TaskF::Common(IFighterTask::FightType::SCOUT));

	} else if (cdef->IsRoleSupport()) {
		if (!HasRangedUnits() && /*cdef->IsAttacker() && */GetTasks(IFighterTask::FightType::ATTACK).empty() && GetTasks(IFighterTask::FightType::DEFEND).empty()) {
			task = Enqueue(TaskF::Defend(IFighterTask::FightType::ATTACK, IFighterTask::FightType::SUPPORT, minAttackers));
		} else {
			task = Enqueue(TaskF::Common(IFighterTask::FightType::SUPPORT));
		}
	} else {
		auto it = types.find(circuit->GetBindedRole(cdef->GetMainRole()));
		if (it != types.end()) {
			switch (it->second) {
				case IFighterTask::FightType::RAID: {
					const std::set<IFighterTask*>& guards = GetTasks(IFighterTask::FightType::GUARD);
					for (IFighterTask* t : guards) {
						if (t->CanAssignTo(unit)) {
							task = t;
							break;
						}
					}
					if (task == nullptr) {
//						if (GetTasks(IFighterTask::FightType::RAID).empty()
//							|| enemyMgr->IsEnemyNear(unit->GetPos(circuit->GetLastFrame())))
//						{
							task = Enqueue(TaskF::Defend(IFighterTask::FightType::RAID, raid.min));
//						}
					}
				} break;
				case IFighterTask::FightType::AH: {
					if (!cdef->IsRoleMine() && (enemyMgr->GetEnemyCost(ROLE_TYPE(HEAVY)) < 1.f)) {
						task = Enqueue(TaskF::Common(IFighterTask::FightType::ATTACK));
					}
				} break;
				case IFighterTask::FightType::DEFEND: {
					const std::set<IFighterTask*>& guards = GetTasks(IFighterTask::FightType::GUARD);
					for (IFighterTask* t : guards) {
						if (t->CanAssignTo(unit)) {
							task = t;
							break;
						}
					}
					if (task == nullptr) {
						const float power = std::max(minAttackers, enemyMgr->GetPreMaxGroupThreat());
						task = Enqueue(TaskF::Defend(IFighterTask::FightType::ATTACK, power));
					}
				} break;
				case IFighterTask::FightType::SUPER: {
					task = Enqueue(TaskF::Common(cdef->IsMobile() ? IFighterTask::FightType::ATTACK : it->second));
				} break;
				default: break;
			}
			if (task == nullptr) {
				task = Enqueue(TaskF::Common(it->second));
			}
		} else {
//			const bool isDefend = GetTasks(IFighterTask::FightType::ATTACK).empty() || enemyMgr->IsEnemyNear(unit->GetPos(circuit->GetLastFrame()));
			const float power = std::max(minAttackers, enemyMgr->GetPreMaxGroupThreat());
			task = /*isDefend ? */Enqueue(TaskF::Defend(IFighterTask::FightType::ATTACK, power))
							/*: EnqueueTask(IFighterTask::FightType::ATTACK)*/;
		}
	}

	return task;
}

void CMilitaryManager::Watchdog()
{
	ZoneScopedN(__PRETTY_FUNCTION__);

	for (CCircuitUnit* unit : army) {
		IUnitTask* task = unit->GetTask();
		if ((task != nullptr) && (task->GetType() == IUnitTask::Type::PLAYER)) {
			continue;
		}
		if (!circuit->GetCallback()->Unit_HasCommands(unit->GetId())) {
			UnitIdle(unit);
		}
	}
}

void CMilitaryManager::AddArmyCost(CCircuitUnit* unit)
{
	AddResponse(unit);
	armyCost += unit->GetCircuitDef()->GetCostM();
}

void CMilitaryManager::DelArmyCost(CCircuitUnit* unit)
{
	DelResponse(unit);
	armyCost = std::max(armyCost - unit->GetCircuitDef()->GetCostM(), .0f);
}

void CMilitaryManager::PointOfInterest(CEnemyInfo* enemy, int start, int step)
{
	if ((enemy->GetCircuitDef() == nullptr)
		|| (!enemy->GetCircuitDef()->IsMex() && (isEnemyFound || enemy->GetCircuitDef()->IsMobile())))
	{
		return;
	}

	CMetalManager* metalMgr = circuit->GetMetalManager();
	int clusterId = metalMgr->FindNearestCluster(enemy->GetPos());
	if (clusterId < 0) {
		return;
	}

	SScoutPoint& sp = scoutPoints[clusterId];
	sp.scouted = 0;
	if (!isEnemyFound) {
		isEnemyFound = true;
		sp.score++;
		if (!enemy->GetCircuitDef()->IsMex()) {
			return;
		}
	}
	sp.enemyNum += (start > 0) ? 1 : -1;
	if ((sp.enemyNum != ((start > 0) ? 1 : 0))) {
		return;
	}

	std::set<int> visited{clusterId};
	std::vector<std::pair<int, int>> toVisit{std::make_pair(clusterId, start)};  // clusterId, level
	const CMetalData::ClusterGraph& clusterGraph = metalMgr->GetClusterGraph();

	while (!toVisit.empty()) {
		std::pair<int, int> q = toVisit.back();
		toVisit.pop_back();

		SScoutPoint& sp = scoutPoints[q.first];
		sp.scouted = 0;
		sp.score += q.second;

		if (q.second + step == 0) {
			continue;
		}
		CMetalData::ClusterGraph::Node node = clusterGraph.nodeFromId(q.first);
		CMetalData::ClusterGraph::IncEdgeIt edgeIt(clusterGraph, node);
		for (; edgeIt != lemon::INVALID; ++edgeIt) {
			const int childId = clusterGraph.id(clusterGraph.oppositeNode(node, edgeIt));
			if (visited.insert(childId).second) {
				toVisit.emplace_back(childId, q.second + step);
			}
		}
	}
#if 0
	if (circuit->GetTeamId() == 0) {
		for (size_t index = 0; index < scoutPoints.size(); ++index) {
			circuit->GetDrawer()->DeletePointsAndLines(metalMgr->GetClusters()[index].position);
		}
		circuit->GetScheduler()->RunJobAfter(CScheduler::GameJob([this]() {
			for (size_t index = 0; index < scoutPoints.size(); ++index) {
				const SScoutPoint& sp = scoutPoints[index];
				if (sp.score > 0) {
					circuit->GetDrawer()->AddPoint(circuit->GetMetalManager()->GetClusters()[index].position, utils::int_to_string(sp.score).c_str());
				}
			}
		}), FRAMES_PER_SEC);
	}
#endif
}

CDefenceData::SDefPoint* CMilitaryManager::FindClosestDefPoint(const AIFloat3& pos)
{
	int cluster = circuit->GetMetalManager()->FindNearestCluster(pos);
	return (cluster < 0) ? nullptr : FindClosestDefPoint(cluster, pos);
}

CDefenceData::SDefPoint* CMilitaryManager::FindClosestDefPoint(int cluster, const AIFloat3& pos,
		std::function<bool (const CDefenceData::SDefPoint& pnt)> predicate)
{
	if (predicate == nullptr) {
		predicate = [](const CDefenceData::SDefPoint&) { return true; };
	}
	CDefenceData::SDefPoint* closestPoint = nullptr;
	float minDist = std::numeric_limits<float>::max();
	const CDefenceData::DefPoints& points = defence->GetDefPoints();
	const CDefenceData::DefIndices& indices = defence->GetDefIndices(cluster);
	for (int idx : indices) {
		if (!predicate(points[idx])) {
			continue;
		}
		float dist = points[idx].position.SqDistance2D(pos);
		if ((closestPoint == nullptr) || (dist < minDist)) {
			closestPoint = const_cast<CDefenceData::SDefPoint*>(&points[idx]);
			minDist = dist;
		}
	}
	return closestPoint;
}

CMilitaryManager::SArtySnipeState& CMilitaryManager::GetArtySnipeState(int unitId, int frame)
{
	// O(states) once every 30 s: forget units not seen by the snipe step for a minute.
	if (frame >= artySnipePrune) {
		artySnipePrune = frame + FRAMES_PER_SEC * 30;
		for (auto it = artySnipeStates.begin(); it != artySnipeStates.end();) {
			if (frame - it->second.lastCall > FRAMES_PER_SEC * 60) it = artySnipeStates.erase(it);
			else ++it;
		}
		for (auto it = artySnipeOverlaps.begin(); it != artySnipeOverlaps.end();) {
			if (frame - it->second.second > FRAMES_PER_SEC * 30) it = artySnipeOverlaps.erase(it);
			else ++it;
		}
	}
	return artySnipeStates[unitId];
}

} // namespace circuit
