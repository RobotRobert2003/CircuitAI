#include "task/builder/CommanderGroupFollowTask.h"
/*
 * BuilderManager.cpp
 *
 *  Created on: Dec 1, 2014
 *      Author: rlcevg
 */

#include "module/BuilderManager.h"
#include "module/EconomyManager.h"
#include "module/MilitaryManager.h"
#include "module/FactoryManager.h"
#include "map/InfluenceMap.h"
#include "map/ThreatMap.h"
#include "resource/MetalManager.h"
#include "scheduler/Scheduler.h"
#include "script/BuilderScript.h"
#include "setup/SetupManager.h"
#include "terrain/TerrainManager.h"
#include "terrain/path/PathFinder.h"
#include "terrain/path/QueryCostMap.h"
#include "task/NilTask.h"
#include "task/IdleTask.h"
#include "task/RetreatTask.h"
#include "task/builder/GenericTask.h"
#include "task/builder/WaitTask.h"
#include "task/builder/FactoryTask.h"
#include "task/builder/NanoTask.h"
#include "task/builder/StoreTask.h"
#include "task/builder/PylonTask.h"
#include "task/builder/EnergyTask.h"
#include "task/builder/GeoTask.h"
#include "task/builder/DefenceTask.h"
#include "task/builder/BunkerTask.h"
#include "task/builder/BigGunTask.h"
#include "task/builder/RadarTask.h"
#include "task/builder/SonarTask.h"
#include "task/builder/ConvertTask.h"
#include "task/builder/MexTask.h"
#include "task/builder/MexUpTask.h"
#include "task/builder/TerraformTask.h"
#include "task/builder/RestoreTask.h"
#include "task/builder/RepairTask.h"
#include "task/builder/ReclaimTask.h"
#include "task/builder/ResurrectTask.h"
#include "control/unit/rezzer/RezzerController.h"
#include "task/fighter/RangedWorld.h"
#include "unit/enemy/EnemyManager.h"
#include "task/builder/PatrolTask.h"
#include "task/builder/GuardTask.h"
#include "Resource.h"
#include "task/builder/CombatTask.h"
#include "task/builder/BraceTask.h"
#include "control/kernel/ConstructorBrace.h"
#include "control/core/LeaseTask.h"
#include "control/core/ControllerRegistry.h"
#include "control/unit/commander/CommanderController.h"
#include "module/RestoreControl.h"
#include "task/builder/BuildChain.h"
#include "CircuitAI.h"
#include "unit/ally/AllyTeam.h"
#include "util/Utils.h"
#include "util/Profiler.h"
#include "util/GameAttribute.h"
#include "json/json.h"

#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"
#include "spring/ResurrectionClaim.h"

#include "Log.h"
#include "Feature.h"
#include "FeatureDef.h"

#include <algorithm>
#include <chrono>
#include <limits>
#include <cmath>
#include <sstream>
#include <cstring>

namespace circuit {

using namespace springai;

CBuilderManager::CBuilderManager(CCircuitAI* circuit)
		: ITaskModule(circuit, new CBuilderScript(circuit->GetScriptManager(), this))
		, assistCount(0)
		, guardCount(0)
		, buildTasksCount(0)
		, buildPower(.0f)
		, dangerHysteresis(MAX_TRAVEL_SEC * FRAMES_PER_SEC)
{
	circuit->GetScheduler()->RunOnInit(CScheduler::GameJob(&CBuilderManager::InitBuilder, this));
	restoreControl = std::make_unique<CRestoreControl>(circuit);

	buildTasks.resize(static_cast<IBuilderTask::BT>(IBuilderTask::BuildType::_SIZE_));

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	for (auto mtId : workerMobileTypes) {
		for (auto& area : terrainMgr->GetMobileTypeById(mtId)->area) {
			buildAreas[&area] = std::map<CCircuitDef*, int>();
		}
	}
	buildAreas[nullptr] = std::map<CCircuitDef*, int>();  // air
}

CBuilderManager::~CBuilderManager()
{
	for (auto& kv1 : buildChains) {
		for (auto& kv2 : kv1.second) {
			delete kv2.second;
		}
	}
}

void CBuilderManager::InitHandlers()
{
	/*
	 * worker handlers
	 */
	auto workerCreatedHandler = [this](CCircuitUnit* unit, CCircuitUnit* builder) {
		if (unit->GetTask() == nullptr) {
			unit->SetManager(this);
			nilTask->AssignTo(unit);
			this->circuit->AddActionUnit(unit);
		}
		CEconomyManager* economyMgr = this->circuit->GetEconomyManager();
		if (unit->GetUnit()->IsBeingBuilt() && !economyMgr->IsEnergyStalling() && !economyMgr->IsMetalEmpty()) {
			Enqueue(TaskB::Repair(IBuilderTask::Priority::NORMAL, unit));
		}
	};
	auto workerFinishedHandler = [this](CCircuitUnit* unit) {
		if (unit->GetTask() == nullptr) {
			unit->SetManager(this);
			this->circuit->AddActionUnit(unit);
		}
		nilTask->RemoveAssignee(unit);
		idleTask->AssignTo(unit);

		++buildAreas[unit->GetArea()][unit->GetCircuitDef()];

		AddBuildPower(unit);
		CMilitaryManager* militaryMgr = this->circuit->GetMilitaryManager();
		militaryMgr->AddResponse(unit);
		workers.insert(unit);
		if (unit->GetCircuitDef()->IsAbleToAssist()) {
			++assistCount;
		}

		AddBuildList(unit, 0);

		UnitAdded(unit, UseAs::BUILDER);

		if (!unit->GetCircuitDef()->IsAttacker()
			&& !unit->GetCircuitDef()->IsAbleToFly()
			&& (militaryMgr->GetTasks(IFighterTask::FightType::GUARD).size() < militaryMgr->GetGuardTaskNum()))
		{
			militaryMgr->Enqueue(TaskF::Guard(unit));
		}
	};
	auto workerIdleHandler = [this](CCircuitUnit* unit) {
		// FIXME: Avoid instant task reassignment, its only valid on build order fail.
		//        Can cause idle builder, but Watchdog should catch it eventually.
		//        Unfortunately can't use EVENT_COMMAND_FINISHED because there is no unique commandId like unitId
		if (this->circuit->GetLastFrame() > unit->GetTaskFrame()/* + FRAMES_PER_SEC*/) {
			IUnitTask* task = unit->GetTask();  // 2026-10-22: no handler or expired task -> skip
			// A fallback patrol or a wait is not a finished job: no fast re-task after it
			// (a bot with nothing to do would otherwise be re-offered nothing every idle).
			const bool realJob = (task != nullptr) && !task->IsDead() && (task->GetType() == IUnitTask::Type::BUILDER)
				&& (static_cast<IBuilderTask*>(task)->GetBuildType() != IBuilderTask::BuildType::PATROL)
				&& (static_cast<IBuilderTask*>(task)->GetBuildType() != IBuilderTask::BuildType::WAIT);
			if (task != nullptr) task->OnUnitIdle(unit);
			// Owner 2026-12-12 (King's Assault min 12, AI 14 + 15 rez bots idle for seconds):
			// a finished repair / reclaim / move ends the task and the bot joins the idle
			// task, which re-tasks one builder every 8 frames (slice = idle count / 30, at
			// least 1), so with ~20 idle builders a rez bot stood 2-5 s per job (headless:
			// 46% of rez idle after a repair, 24% after a reclaim, 21% after a move).
			// A rez bot asks for its next job at once. Cost: one MakeTask per finished job.
			const auto id = unit->GetId();
			if (rezFastRetask && realJob && !unit->IsDead() && unit->GetCircuitDef()->IsAbleToResurrect()
				&& (unit->GetLiveTask() == GetIdleTask()))
			{
				AssignTask(unit);
				CCircuitUnit* again = this->circuit->GetTeamUnit(id);
				if ((again == unit) && !unit->IsDead()) {
					IUnitTask* now = unit->GetLiveTask();
					if ((now != nullptr) && (now != GetIdleTask()) && !now->IsDead()) {
						++rezFastRetasks;
						now->Start(unit);
					}
				}
			}
		}
	};
	auto workerDamagedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		// D-474: before the task's own handler. Above the retreat threshold
		// the builder may switch to a brace (whose handler then ignores the
		// hit); at or below it nothing starts and the task retreats as before.
		if (brace.enabled) {
			const AIFloat3 at = (attacker != nullptr) ? attacker->GetPos() : AIFloat3();
			BraceTrigger(unit, (attacker != nullptr) ? &at : nullptr, "damaged");
		}
		IUnitTask* task = unit->GetTask();  // 2026-10-22: no handler or expired task -> skip
		if (task != nullptr) task->OnUnitDamaged(unit, attacker);
	};
	auto workerDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		IUnitTask* task = unit->GetTask();
		if (task != nullptr) {  // 2026-10-22: a missing/expired task still gets the bookkeeping below
			task->OnUnitDestroyed(unit, attacker);  // can change task
			IUnitTask* live = unit->GetTask();
			if (live != nullptr) live->RemoveAssignee(unit);  // Remove unit from IdleTask
		}

		if ((task != nullptr) && (task->GetType() == IUnitTask::Type::NIL)) {
			return;
		}
		--buildAreas[unit->GetArea()][unit->GetCircuitDef()];

		DelBuildPower(unit);
		CMilitaryManager* militaryMgr = this->circuit->GetMilitaryManager();
		militaryMgr->DelResponse(unit);

		workers.erase(unit);
		costQueries.erase(unit);
		dangerTime.erase(unit);
		braceUnits.erase(unit->GetId());
		if (unit->GetCircuitDef()->IsAbleToAssist()) {
			--assistCount;
		}

		RemoveBuildList(unit, 0);

		UnitRemoved(unit, UseAs::BUILDER);
	};

	/*
	 * resurrect-bots
	 */
	auto rezzFinishedHandler = [this](CCircuitUnit* unit) {
		if (unit->GetTask() == nullptr) {
			unit->SetManager(this);
			this->circuit->AddActionUnit(unit);
		}
		nilTask->RemoveAssignee(unit);
		idleTask->AssignTo(unit);

		CMilitaryManager* militaryMgr = this->circuit->GetMilitaryManager();
		militaryMgr->AddResponse(unit);

		workers.insert(unit);

		UnitAdded(unit, UseAs::REZZER);
	};
	auto rezzDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		IUnitTask* task = unit->GetTask();
		if (task != nullptr) {
			task->OnUnitDestroyed(unit, attacker);  // can change task
			IUnitTask* live = unit->GetTask();
			if (live != nullptr) live->RemoveAssignee(unit);  // Remove unit from IdleTask
		}

		if ((task != nullptr) && (task->GetType() == IUnitTask::Type::NIL)) {
			return;
		}
		CMilitaryManager* militaryMgr = this->circuit->GetMilitaryManager();
		militaryMgr->DelResponse(unit);

		workers.erase(unit);
		costQueries.erase(unit);
		dangerTime.erase(unit);

		UnitRemoved(unit, UseAs::REZZER);
	};

	/*
	 * building handlers
	 */
	auto buildingDamagedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		if (!unit->IsAttrNoRepair() && !IsReclaimUnit(unit)) {
			Enqueue(TaskB::Repair(IBuilderTask::Priority::HIGH, unit));
		}
	};
	auto buildingDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		int frame = this->circuit->GetLastFrame();
		int facing = unit->GetUnit()->GetBuildingFacing();
		this->circuit->GetTerrainManager()->DelBlocker(unit->GetCircuitDef(), unit->GetPos(frame), facing, true);
		// owner 2026-11-12: a big death blast (an advanced fusion) opens a crater zone
		restoreControl->StructureLost(unit->GetCircuitDef(), unit->GetPos(frame));
	};

	/*
	 * mex handlers;
	 */
	auto mexDestroyedHandler = [this](CCircuitUnit* unit, CEnemyInfo* attacker) {
		const AIFloat3& pos = unit->GetPos(this->circuit->GetLastFrame());
		CCircuitDef* mexDef = unit->GetCircuitDef();
		const int facing = unit->GetUnit()->GetBuildingFacing();
		this->circuit->GetTerrainManager()->DelBlocker(mexDef, pos, facing, true);
		if (this->circuit->GetEconomyManager()->IsMetalMap()) return;
		int index = this->circuit->GetMetalManager()->FindNearestSpot(pos);
		if ((index < 0) || (reclaimUnits.find(unit) != reclaimUnits.end())) {
			return;
		}

		// check stacked mexes
		const auto& unitIds = this->circuit->GetCallback()->GetFriendlyUnitIdsIn(pos, SQUARE_SIZE, false);
		for (ICoreUnit::Id unitId : unitIds) {
			CCircuitUnit* mex = this->circuit->GetTeamUnit(unitId);
			// FIXME: How to check !unit->IsDead? health can be 0.999 for unit being built and dissipated when this event hits
			if ((mex != nullptr) && mex->GetCircuitDef()->IsMex()
				&& (mex->GetUnit()->GetHealth() > 0.f) && !mex->GetUnit()->IsBeingBuilt())
			{
				return;
			}
		}
		this->circuit->GetMetalManager()->SetOpenSpot(index, true);
		this->circuit->GetEconomyManager()->SetOpenMexSpot(index, true);
	};

	/*
	 * heavy handlers
	 */
//	auto heavyCreatedHandler = [this](CCircuitUnit* unit, CCircuitUnit* builder) {
//		CEconomyManager* economyMgr = this->circuit->GetEconomyManager();
//		if (economyMgr->GetAvgMetalIncome() * economyMgr->GetEcoFactor() > 32.0f) {
//			TRY_UNIT(this->circuit, unit,
//				unit->CmdPriority(2);
//			)
////			EnqueueRepair(IBuilderTask::Priority::LOW, unit);
//		}
//	};

	const Json::Value& root = circuit->GetSetupManager()->GetConfig();
	const Json::Value& retreat = root["retreat"]["builder"];
	const float minRet = retreat.get((unsigned)0, 0.8f).asFloat();
	const float maxRet = retreat.get((unsigned)1, 0.8f).asFloat();
	const float builderRet = (float)rand() / RAND_MAX * (maxRet - minRet) + minRet;
	const float retMod = retreat.get((unsigned)2, 1.0f).asFloat();
	const float goalBuildMod = root["economy"].get("build_mod", 320.f).asFloat();
	rezPorcRange = root["economy"].get("rez_porc_range", 1000.f).asFloat();
	rezPorcMargin = root["economy"].get("rez_porc_margin", 64.f).asFloat();
	rezWallRadius = root["economy"].get("rez_wall_radius", 1500.f).asFloat();
	commanderReclaimWalls = root["economy"].get("commander_reclaim_walls", true).asBool();
	rezMapMetal = root["economy"].get("rez_map_metal", true).asBool();
	rezFastRetask = root["economy"].get("rez_fast_retask", true).asBool();
	rezMapMetalMin = std::max(1.f, root["economy"].get("rez_map_metal_min", 1.f).asFloat());
	{
		const Json::Value& walls = root["economy"]["rez_reclaim_walls"];
		std::vector<std::string> names;
		if (walls.isArray()) {
			for (const Json::Value& w : walls) names.push_back(w.asString());
		} else {
			names = {"armdrag", "cordrag", "legdrag", "armfort", "corfort", "legforti",
					 "armfdrag", "corfdrag", "legfdrag"};
		}
		for (const std::string& name : names) {
			CCircuitDef* wallDef = circuit->GetCircuitDef(name.c_str());
			if (wallDef != nullptr) rezWallDefs.insert(wallDef);
		}
	}

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	for (CCircuitDef& cdef : circuit->GetCircuitDefs()) {
		CCircuitDef::Id unitDefId = cdef.GetId();
		if (cdef.IsMobile()) {
			if (cdef.GetDef()->IsBuilder()) {
				if (cdef.IsBuilder()) {
					createdHandler[unitDefId]   = workerCreatedHandler;
					finishedHandler[unitDefId]  = workerFinishedHandler;
					idleHandler[unitDefId]      = workerIdleHandler;
					damagedHandler[unitDefId]   = workerDamagedHandler;
					destroyedHandler[unitDefId] = workerDestroyedHandler;

					int mtId = terrainMgr->GetMobileTypeId(unitDefId);
					if (mtId >= 0) {  // not air
						workerMobileTypes.insert(mtId);
					}
					workerDefs[&cdef] = SWorkExt{false, false};
				} else if (cdef.IsAbleToResurrect()) {
					createdHandler[unitDefId]   = workerCreatedHandler;
					finishedHandler[unitDefId]  = rezzFinishedHandler;
					idleHandler[unitDefId]      = workerIdleHandler;
					damagedHandler[unitDefId]   = workerDamagedHandler;
					destroyedHandler[unitDefId] = rezzDestroyedHandler;
				}

				cdef.SetRetreat((cdef.GetRetreat() < 0.f) ? builderRet : cdef.GetRetreat() * retMod);
//			} else if (cdef->GetCostM() >= 1000.f) {
//				createdHandler[unitDefId] = heavyCreatedHandler;
			}
		} else {
			damagedHandler[unitDefId] = buildingDamagedHandler;
			if (cdef.IsMex()) {
				destroyedHandler[unitDefId] = mexDestroyedHandler;
			} else {
				destroyedHandler[unitDefId] = buildingDestroyedHandler;
			}
		}

		if (cdef.GetGoalBuildMod() < 0.f) {
			cdef.SetGoalBuildMod(goalBuildMod);
		}
	}

	ReadConfig();
}

void CBuilderManager::ReadConfig()
{
	const Json::Value& root = circuit->GetSetupManager()->GetConfig();
	const std::string& cfgName = circuit->GetSetupManager()->GetConfigName();

	ReadBraceConfig(root);

	const Json::Value& econ = root["economy"];
	terraDef = circuit->GetCircuitDef(econ.get("terra", "").asCString());
	if (terraDef == nullptr) {
		terraDef = circuit->GetEconomyManager()->GetSideInfo().defaultDef;
	}
	goalExecTime = econ.get("goal_exec", 16.f).asFloat();
	restoreControl->ReadConfig(root);

	const Json::Value& cond = root["porcupine"]["superweapon"]["condition"];
	super.minIncome = cond.get((unsigned)0, 50.f).asFloat();
	super.maxTime = cond.get((unsigned)1, 300.f).asFloat();

	SBuildInfo::DirName& dirNames = SBuildInfo::GetDirNames();
	SBuildInfo::CondName& condNames = SBuildInfo::GetCondNames();
	SBuildInfo::PrioName& prioNames = SBuildInfo::GetPrioNames();
	IBuilderTask::BuildName& buildNames = IBuilderTask::GetBuildNames();
	const Json::Value& build = root["build_chain"];
	for (const std::string& catName : build.getMemberNames()) {
		auto it = buildNames.find(catName);
		if (it == buildNames.end()) {
			circuit->LOG("CONFIG %s: has unknown category '%s'", cfgName.c_str(), catName.c_str());
			continue;
		}

		std::unordered_map<CCircuitDef*, SBuildChain*>& defMap = buildChains[static_cast<IBuilderTask::BT>(it->second)];
		const Json::Value& catChain = build[catName];
		for (const std::string& defName : catChain.getMemberNames()) {
			CCircuitDef* cdef = circuit->GetCircuitDef(defName.c_str());
			if (cdef == nullptr) {
				circuit->LOG("CONFIG %s: has unknown UnitDef '%s'", cfgName.c_str(), defName.c_str());
				continue;
			}

			SBuildChain bc;
			const Json::Value& buildQueue = catChain[defName];
			bc.isPylon = buildQueue.get("pylon", false).asBool();
			bc.isPorc = buildQueue.get("porc", false).asBool();
			bc.isTerra = buildQueue.get("terra", false).asBool();

			const Json::Value& engy = buildQueue["energy"];
			bc.energy = engy.get(unsigned(0), -1.f).asFloat();
			bc.isMexEngy = engy[1].isString();

			const Json::Value& hub = buildQueue["hub"];
			bc.hub.reserve(hub.size());
			for (const Json::Value& que : hub) {
				std::vector<SBuildInfo> queue;
				queue.reserve(que.size());
				for (const Json::Value& part : que) {
					SBuildInfo bi;

					const std::string& partName = part.get("unit", "").asString();
					bi.cdef = circuit->GetCircuitDef(partName.c_str());
					if (bi.cdef == nullptr) {
						circuit->LOG("CONFIG %s: has unknown UnitDef '%s'", cfgName.c_str(), partName.c_str());
						continue;
					}

					const std::string& cat = part.get("category", "").asString();
					auto it = buildNames.find(cat);
					if (it == buildNames.end()) {
						circuit->LOG("CONFIG %s: has unknown category '%s'", cfgName.c_str(), cat.c_str());
						continue;
					}
					bi.buildType = it->second;

					UnitDef* unitDef = cdef->GetDef();
					bi.offset = ZeroVector;
					bi.direction = SBuildInfo::Direction::NONE;
					const Json::Value& off = part["offset"];
					if (off.isArray()) {
						bi.offset = AIFloat3(off.get((unsigned)0, 0.f).asFloat(), 0.f, off.get((unsigned)1, 0.f).asFloat());
						if (bi.offset.x < -1e-3f) {
							bi.offset.x -= unitDef->GetXSize() * SQUARE_SIZE / 2;
						} else if (bi.offset.x > 1e-3f) {
							bi.offset.x += unitDef->GetXSize() * SQUARE_SIZE / 2;
						}
						if (bi.offset.z < -1e-3f) {
							bi.offset.z -= unitDef->GetZSize() * SQUARE_SIZE / 2;
						} else if (bi.offset.z > 1e-3f) {
							bi.offset.z += unitDef->GetZSize() * SQUARE_SIZE / 2;
						}
					} else if (off.isObject() && !off.empty()) {
						float delta = 0.f;
						std::string dir = off.getMemberNames().front();
						auto it = dirNames.find(dir);
						if (it != dirNames.end()) {
							bi.direction = it->second;
							delta = off[dir].asFloat();
						}
						switch (bi.direction) {
							case DIRECTION(LEFT): {
								bi.offset.x = delta + unitDef->GetXSize() * SQUARE_SIZE / 2;
							} break;
							case DIRECTION(RIGHT): {
								bi.offset.x = -(delta + unitDef->GetXSize() * SQUARE_SIZE / 2);
							} break;
							case DIRECTION(FRONT): {
								bi.offset.z = delta + unitDef->GetZSize() * SQUARE_SIZE / 2;
							} break;
							case DIRECTION(BACK): {
								bi.offset.z = -(delta + unitDef->GetZSize() * SQUARE_SIZE / 2);
							} break;
							default: break;
						}
					}

					bi.condition = SBuildInfo::Condition::ALWAYS;
					const Json::Value& condition = part["condition"];
					if (!condition.isNull()) {
						std::string cond = condition.getMemberNames().front();
						auto it = condNames.find(cond);
						if (it != condNames.end()) {
							bi.condition = it->second;
							const Json::Value& value = condition[cond];
							if (value.isBool()) {
								bi.value = value.asBool() ? 1.f : -1.f;
							} else {
								bi.value = condition.get(cond, 1.f).asFloat();
							}
						}
					}

					{
						const std::string& prio = part.get("priority", "").asString();
						auto it = prioNames.find(prio);
						bi.priority = (it != prioNames.end()) ? it->second : IBuilderTask::Priority::NORMAL;
					}

					queue.push_back(bi);
				}
				bc.hub.push_back(queue);
			}

			defMap[cdef] = new SBuildChain(bc);
		}
	}
}

void CBuilderManager::InitBuilder()
{
	CSetupManager::StartFunc subinit = [this](const AIFloat3& pos) {
		CScheduler* scheduler = circuit->GetScheduler().get();
		const int interval = 8;
		const int offset = circuit->GetSkirmishAIId() % interval;
		scheduler->RunJobEvery(CScheduler::GameJob(&CBuilderManager::UpdateIdle, this), interval, offset + 0);
		scheduler->RunJobEvery(CScheduler::GameJob(&CBuilderManager::Update, this), 1/*interval*/, offset + 1);

		scheduler->RunJobEvery(CScheduler::GameJob(&CBuilderManager::Watchdog, this),
								FRAMES_PER_SEC * 5,
								circuit->GetSkirmishAIId() * WATCHDOG_COUNT + 10);
		// Terrain restore: one scan per interval, a no-op when restore.enable is off
		scheduler->RunJobEvery(CScheduler::GameJob(&CRestoreControl::Scan, restoreControl.get()),
								restoreControl->GetScanInterval(), offset + 5);
	};

	circuit->GetSetupManager()->ExecOnFindStart(subinit);
}

int CBuilderManager::UnitCreated(CCircuitUnit* unit, CCircuitUnit* builder)
{
	// D-108 crash: a new unit may be allocated where a freed one's stale
	// unfinishedUnits key points; that entry (and its dead task) is not this unit's
	EraseUnfinishedUnit(unit);

	auto search = createdHandler.find(unit->GetCircuitDef()->GetId());
	if (search != createdHandler.end()) {
		search->second(unit, builder);
	}

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	if (builder == nullptr) {
		if (!unit->GetCircuitDef()->IsMobile() && !terrainMgr->ResignAllyBuilding(unit)) {
			// enemy unit captured
			const AIFloat3& pos = unit->GetPos(circuit->GetLastFrame());
			terrainMgr->AddBlocker(unit->GetCircuitDef(), pos, unit->GetUnit()->GetBuildingFacing(), true);
		}
		return 0; //signaling: OK
	}

	IUnitTask* task = builder->GetTask();
	if (task == nullptr) {
		return 0; //signaling: OK
	} else if (task->GetType() != IUnitTask::Type::BUILDER) {
		if ((task->GetType() == IUnitTask::Type::PLAYER) && !unit->GetCircuitDef()->IsMobile()) {
			// payer resurrected building
			const AIFloat3& pos = unit->GetPos(circuit->GetLastFrame());
			terrainMgr->AddBlocker(unit->GetCircuitDef(), pos, unit->GetUnit()->GetBuildingFacing(), true);
		}
		return 0; //signaling: OK
	}

	IBuilderTask* taskB = static_cast<IBuilderTask*>(task);
	if (unit->GetUnit()->IsBeingBuilt()) {
		// NOTE: Try to cope with wrong event order, when different units created within same task.
		//       Real example: unit starts building, but hlt kills structure right away. UnitDestroyed invoked and new task assigned to unit.
		//       But for some engine-bugged reason unit is not idle and retries same building. UnitCreated invoked for new task with wrong target.
		//       Next workaround unfortunately doesn't mark bugged building on blocking map.
		if ((taskB->GetTarget() == nullptr) && (taskB->GetBuildDef() != nullptr) &&
			(*taskB->GetBuildDef() == *unit->GetCircuitDef()) && taskB->IsEqualBuildPos(unit))
		{
#if 0
			AIFloat3 bp = taskB->GetBuildPos();
			circuit->GetDrawer()->AddPoint(bp, "bp");
			AIFloat3 up = unit->GetPos(circuit->GetLastFrame());
			circuit->GetDrawer()->AddPoint(up, "up");
			circuit->LOG("%s | bp = %f, %f | up = %f, %f", unit->GetCircuitDef()->GetDef()->GetName(), bp.x, bp.z, up.x, up.z);
#endif
			taskB->UpdateTarget(unit);
			MarkUnfinishedUnit(unit, taskB);
		} else if (IsExperimentalBuild()) {
			// D-074: the builder's task was swapped between the order and the
			// frame; the frame belongs to the task that ordered it (same def,
			// same site), never to a reclaim (played: the commander reclaimed
			// the lab it had just started).
			IBuilderTask* owner = nullptr;
			for (const auto& byType : buildTasks) {
				for (IBuilderTask* t : byType) {
					if ((t != nullptr) && !t->IsDead() && (t->GetTarget() == nullptr) && (t->GetBuildDef() != nullptr)
						&& (*t->GetBuildDef() == *unit->GetCircuitDef()) && t->IsEqualBuildPos(unit))
					{
						owner = t;
						break;
					}
				}
				if (owner != nullptr) {
					break;
				}
			}
			if (owner != nullptr) {
				owner->UpdateTarget(unit);
				MarkUnfinishedUnit(unit, owner);
				circuit->LOG("EXP: frame: %s(%i) adopted by the task that ordered it", unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId());
			} else {
				circuit->LOG("EXP: frame: %s(%i) has no task of its own; left standing for the sequence to assist",
						unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId());
			}
		} else {
			// reclaim lost unit; D-290: a reclaim-protected frame is finished instead
			IBuilderTask* recover = Enqueue(TaskB::Reclaim(IBuilderTask::Priority::HIGH, unit));
			if (recover == nullptr) {
				recover = Enqueue(TaskB::Repair(IBuilderTask::Priority::HIGH, unit));
			}
			if (recover != nullptr) {
				AssignTask(builder, recover);
			}
		}
	} else {
		if ((taskB->GetBuildType() == IBuilderTask::BuildType::RESURRECT) && !unit->GetCircuitDef()->IsMobile()) {
			// FIXME: Ideally this would go into CBResurrectTask::Finish,
			//        but it has no idea about unit being resurrected.
			const AIFloat3& pos = unit->GetPos(circuit->GetLastFrame());
			terrainMgr->AddBlocker(unit->GetCircuitDef(), pos, unit->GetUnit()->GetBuildingFacing(), true);
		}
		DoneTask(taskB);
	}

	return 0; //signaling: OK
}

int CBuilderManager::UnitFinished(CCircuitUnit* unit)
{
	// Experimental AIR can have a second construction task adopt the same
	// standing frame. Only one is in unfinishedUnits; the other must not keep
	// recruiting workers to repair an already completed structure. Snapshot
	// before dequeuing, and finish the registered owner exactly once below.
	std::vector<IBuilderTask*> staleOwners;
	if (IsExperimentalAirDirect()) {
		for (const auto& byType : buildTasks) for (IBuilderTask* task : byType) {
			if (!task->IsDead() && task->GetBuildType() <= IBuilderTask::BuildType::MEXUP
				&& task->GetTarget() == unit) staleOwners.push_back(task);
		}
	}
	auto iter = unfinishedUnits.find(unit);
	if (iter != unfinishedUnits.end()) {
        // Completion event, before DoneTask releases/reassigns the builders.
        // O(assigned builders), no new world scan or recurring callback.
        if (iter->second->GetBuildType()==IBuilderTask::BuildType::MEX) {
            for (auto* worker : iter->second->GetAssignees())
                circuit->GetCommanderController()->MexFinished(worker,unit);
            // D-387: a new extractor on an ally's spot goes to that ally
            // (deferred a frame; upgrades are BuildType::MEXUP, never given).
            circuit->GetEconomyManager()->MexBuilt(unit);
        }
		DoneTask(iter->second);
	}
	for (IBuilderTask* task : staleOwners) {
		if (!task->IsDead()) {
			circuit->LOG("EXP: retire duplicate construction owner for completed frame %i", unit->GetId());
			AbortTask(task);
		}
	}
	// D-108 crash: the entry goes with the frame even when its task was already
	// dequeued (DequeueTask erases by the task's current target only)
	EraseUnfinishedUnit(unit);
	auto itre = repairUnits.find(unit->GetId());
	if (itre != repairUnits.end()) {
		DoneTask(itre->second);
	}
	auto itcl = reclaimUnits.find(unit);
	if ((itcl != reclaimUnits.end()) && (itcl->second != nullptr)) {
		AbortTask(itcl->second);
	}

	auto search = finishedHandler.find(unit->GetCircuitDef()->GetId());
	if (search != finishedHandler.end()) {
		search->second(unit);
	}

	return 0; //signaling: OK
}

int CBuilderManager::UnitIdle(CCircuitUnit* unit)
{
	auto search = idleHandler.find(unit->GetCircuitDef()->GetId());
	if (search != idleHandler.end()) {
		search->second(unit);
	}

	return 0; //signaling: OK
}

int CBuilderManager::UnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
    if(circuit->GetControllers()) circuit->GetControllers()->Damaged(unit, attacker);  // D-388
	auto search = damagedHandler.find(unit->GetCircuitDef()->GetId());
	if (search != damagedHandler.end()) {
		search->second(unit, attacker);
	}

	return 0; //signaling: OK
}

int CBuilderManager::UnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	// D-474: a structure under construction was destroyed; every builder on
	// it braces toward the killer. Not when we reclaimed it ourselves. The
	// builders are copied now and braced after the frame's task is aborted:
	// that task's site claim covers the same ground, and a brace started
	// before it was released had its BUILD refused (played, b06). O(builders).
	std::vector<CCircuitUnit*> braceBuilders;
	const bool braceKnown = (attacker != nullptr);
	const AIFloat3 braceAt = braceKnown ? attacker->GetPos() : AIFloat3();
	// Carrot 12-02: a frame handed to an ally (GantryFront, team donation) is
	// not lost; its five builders each built a Beamer on the spot.
	if (brace.enabled && !circuit->IsGivingUnit() && (braceKnown || !IsReclaimUnit(unit))) {
		auto lost = unfinishedUnits.find(unit);
		if (lost != unfinishedUnits.end()) {
			braceBuilders.assign(lost->second->GetAssignees().begin(), lost->second->GetAssignees().end());
		}
	}
	auto iter = unfinishedUnits.find(unit);
	if (iter != unfinishedUnits.end()) {
		AbortTask(iter->second);
	}
	// D-108 crash: a dead unit never stays a key; the scans over unfinishedUnits
	// (FindUnfinishedFor, FindUnfinishedNear, CountUnfinishedNear,
	// GetUnfinishedCount) dereference it, and the unit is freed after this event
	EraseUnfinishedUnit(unit);
	approachMemo.erase(unit->GetId());
	auto itre = repairUnits.find(unit->GetId());
	if (itre != repairUnits.end()) {
		AbortTask(itre->second);
	}
	auto itcl = reclaimUnits.find(unit);
	if ((itcl != reclaimUnits.end()) && (itcl->second != nullptr)) {
		DoneTask(itcl->second);
	}

	auto search = destroyedHandler.find(unit->GetCircuitDef()->GetId());
	if (search != destroyedHandler.end()) {
		search->second(unit, attacker);
	}
	// One defence per lost frame (Carrot 12-02: 5 assisting builders, 5 Beamers):
	// the first builder that braces with a defence builds it, the rest step back.
	bool braceDefended = false;
	for (CCircuitUnit* builder : braceBuilders) {
		// Still ours and alive: the frame's death cannot free its builders.
		if ((builder != nullptr) && !builder->IsDead()) {
			if (BraceTrigger(builder, braceKnown ? &braceAt : nullptr, "frame_lost", !braceDefended)) {
				braceDefended = true;
			}
		}
	}

	return 0; //signaling: OK
}

// D-108 crash (the owner's team game, build78): a unit that leaves our team
// (captured, or given to a teammate) never reaches UnitDestroyed here, and
// CCircuitAI frees it once it is marked dead; its unfinishedUnits key dangled
int CBuilderManager::UnitCaptured(CCircuitUnit* unit, int oldTeamId, int newTeamId)
{
	auto iter = unfinishedUnits.find(unit);
	if (iter != unfinishedUnits.end()) {
		AbortTask(iter->second);
	}
	EraseUnfinishedUnit(unit);
	braceUnits.erase(unit->GetId());
	// Owner 2026-11-24 (lolcannon site clearing): a structure we hand to an ally (AllyClear, GeoRelease)
	// is not lost to us: its layout slot is freed, not restored as a lost slot to rebuild (which shared
	// it again as a planned slot over the very ground the ally clears), and its allied structure record
	// goes (UnitDestroyed's ForgetBuildStructure never ran for a given unit: the stale record kept the
	// ground blocked for every teammate after the new owner reclaimed it). IModule::UnitCaptured then
	// runs UnitDestroyed, whose DelBlocker erases the recycled slot.
	if (!unit->GetCircuitDef()->IsMobile() && (circuit->GetTeamId() == oldTeamId)) {
		CTerrainManager* terrainMgr = circuit->GetTerrainManager();
		terrainMgr->MarkSlotRecycled(unit->GetCircuitDef(), unit->GetPos(circuit->GetLastFrame()));
		terrainMgr->ForgetBuildStructure(unit->GetId());
	}
	return IModule::UnitCaptured(unit, oldTeamId, newTeamId);
}

/*
 * D-474: the constructor brace. See task/builder/BraceTask.h for the task and
 * control/kernel/ConstructorBrace.h for the rules. Cost: one trigger per
 * damage event of a builder (while bracing, retreating or within the cooldown
 * it returns after one map lookup), at most five reachability tests and one
 * site search per brace started.
 */
namespace {
// A retreat point counts as reachable when the builder can get this close (elmos).
constexpr float BRACE_REACH_RANGE = 32.f;
// Owner 2026-11-18: how far past a known enemy porc's reach (range +
// porc_margin) a builder hit inside it walks, and how close it must get.
constexpr float BRACE_PORC_EXTRA = 150.f;
constexpr float BRACE_PORC_REACH = 96.f;
// How long an ordered brace site counts for the area cap before its frame exists.
constexpr int BRACE_SITE_MEMORY = 30 * FRAMES_PER_SEC;
}

// Mobile, ground: not an aircraft, a ship or a submarine. Hovercraft and
// amphibious constructors count (they work on land). Resurrection-only bots
// do not (they cannot build the defence).
bool CBuilderManager::IsBraceBuilder(const CCircuitDef* cdef)
{
	return (cdef != nullptr) && cdef->IsMobile() && cdef->IsBuilder() && !cdef->IsAbleToFly()
		&& !cdef->IsFloater() && !cdef->IsSubmarine();
}

void CBuilderManager::ReadBraceConfig(const Json::Value& root)
{
	// "brace": {"enabled", "retreat", "offset" (elmos), "cooldown", "timeout",
	//           "commander_window" (seconds), "t2": [defs], "t1": [defs]}
	const Json::Value& cfg = root["brace"];
	brace.enabled = cfg.get("enabled", false).asBool();
	brace.retreatDistance = cfg.get("retreat", brace.retreatDistance).asFloat();
	brace.siteOffset = cfg.get("offset", brace.siteOffset).asFloat();
	brace.cooldown = int(cfg.get("cooldown", 0.f).asFloat() * FRAMES_PER_SEC);
	brace.timeout = int(cfg.get("timeout", 0.f).asFloat() * FRAMES_PER_SEC);
	brace.commanderWindow = int(cfg.get("commander_window", 0.f).asFloat() * FRAMES_PER_SEC);
	brace.holdAbove = std::clamp(cfg.get("hold_above", 0.f).asFloat(), 0.f, 1.f);
	auto readDefs = [this](const Json::Value& names, std::vector<CCircuitDef*>& defs) {
		defs.clear();
		for (const Json::Value& name : names) {
			// A faction not in this game (Legion off) has no def: skipped quietly.
			CCircuitDef* cdef = circuit->GetCircuitDef(name.asCString());
			if (cdef != nullptr) {
				defs.push_back(cdef);
			}
		}
	};
	readDefs(cfg["t2"], brace.t2);
	readDefs(cfg["t1"], brace.t1);
	brace.areaCap = std::max(0, cfg.get("area_cap", 0).asInt());
	brace.areaRadius = std::max(0.f, cfg.get("area_radius", brace.areaRadius).asFloat());
	if (brace.enabled && (brace.timeout <= 0)) {
		circuit->LOG("CONFIG brace: enabled without a timeout; disabled");
		brace.enabled = false;
	}
}

float CBuilderManager::BraceHold(CCircuitDef* cdef) const
{
	// The owner's rule (2026-11-06): the brace holds down to its own threshold
	// (balanced 0.5); the ordinary builder retreat (0.8) stays for other work.
	// Never above the unit's own retreat: a lower retreat is kept.
	const float retreat = cdef->GetRetreat();
	return (brace.holdAbove > 0.f) ? std::min(retreat, brace.holdAbove) : retreat;
}

CCircuitDef* CBuilderManager::BraceDefence(CCircuitUnit* unit) const
{
	// T2 first: a T2 constructor builds the T2 defence; a T1 one cannot and
	// falls through to the T1 list. Allowed and available only.
	const int frame = circuit->GetLastFrame();
	CCircuitDef* cdef = unit->GetCircuitDef();
	for (const std::vector<CCircuitDef*>* list : {&brace.t2, &brace.t1}) {
		for (CCircuitDef* def : *list) {
			if (cdef->CanBuild(def) && def->IsBuildAllowed() && def->IsAvailable(frame)) {
				return def;
			}
		}
	}
	return nullptr;
}

int CBuilderManager::CountBraceGuns(const AIFloat3& site, int frame)
{
	const float sqR = brace.areaRadius * brace.areaRadius;
	int count = 0;
	for (auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* u = kv.second;
		if ((u == nullptr) || u->IsDead()) {
			continue;
		}
		CCircuitDef* d = u->GetCircuitDef();
		if ((std::find(brace.t1.begin(), brace.t1.end(), d) == brace.t1.end())
			&& (std::find(brace.t2.begin(), brace.t2.end(), d) == brace.t2.end()))
		{
			continue;
		}
		if (site.SqDistance2D(u->GetPos(frame)) <= sqR) {
			++count;
		}
	}
	braceSites.erase(std::remove_if(braceSites.begin(), braceSites.end(),
			[frame](const std::pair<AIFloat3, int>& s) { return frame - s.second > BRACE_SITE_MEMORY; }),
			braceSites.end());
	for (const auto& s : braceSites) {
		if (site.SqDistance2D(s.first) <= sqR) {
			++count;
		}
	}
	return count;
}

bool CBuilderManager::BraceTrigger(CCircuitUnit* unit, const AIFloat3* threat, const char* reason, bool allowDefence)
{
	if (!brace.enabled || (unit == nullptr) || unit->IsDead() || !IsBraceBuilder(unit->GetCircuitDef())) {
		return false;
	}
	IUnitTask* task = unit->GetTask();
	// Never taken from: a player order, Lua or external control, an enemy
	// reclaim, a unit still being built (NIL), a morph.
	if ((task == nullptr) || (task->GetType() == IUnitTask::Type::PLAYER) || (task->GetType() == IUnitTask::Type::NIL)
		|| task->IsExternalControlled() || task->IsEnemyReclaim() || unit->IsMorphing()
		// Owner 2026-12-02: a drone AA tower is already the answer to the drones;
		// ground threats on it are UpdateDroneAA's retreat. Round 6 fixture: a brace
		// took the commander 3 frames after its tower order and the tower died unbuilt.
		|| circuit->GetMilitaryManager()->IsDroneAATask(task))
	{
		return false;
	}
	const int frame = circuit->GetLastFrame();
	SBraceUnit& state = braceUnits[unit->GetId()];
	brace::Gate gate;
	gate.enabled = true;
	gate.land = true;
	gate.retreating = (task->GetType() == IUnitTask::Type::RETREAT);
	gate.bracing = (dynamic_cast<CBBraceTask*>(task) != nullptr);
	gate.health = unit->GetHealthPercent();
	gate.retreat = BraceHold(unit->GetCircuitDef());
	gate.frame = frame;
	gate.lastStart = state.lastStart;
	gate.cooldown = brace.cooldown;
	if (!brace::Starts(gate)) {
		return false;
	}
	CCommanderController* commander = circuit->GetCommanderController();
	if ((commander != nullptr) && commander->Handles(unit)) {
		// The commander's own rules come first (energy and health retreat,
		// jamming, T3 intercept, fallback, combat); its controller starts the
		// brace from Deploy, where none of them holds the commander.
		state.pendingFrame = frame;
		state.hasThreat = (threat != nullptr);
		state.threat = (threat != nullptr) ? *threat : AIFloat3();
		return false;
	}
	if (dynamic_cast<CLeaseTask*>(task) != nullptr) {
		return false;  // another unit controller owns it (D-388)
	}
	bool defended = false;
	StartBrace(unit, threat != nullptr, (threat != nullptr) ? *threat : AIFloat3(), reason, allowDefence, &defended);
	return defended;
}

bool CBuilderManager::TakeCommanderBrace(CCircuitUnit* unit)
{
	if (!brace.enabled || (unit == nullptr)) {
		return false;
	}
	IUnitTask* task = unit->GetTask();
	if ((task != nullptr) && !task->IsDead() && (dynamic_cast<CBBraceTask*>(task) != nullptr)) {
		return true;  // bracing: the brace holds the commander
	}
	auto it = braceUnits.find(unit->GetId());
	if ((it == braceUnits.end()) || (it->second.pendingFrame < 0)) {
		return false;
	}
	SBraceUnit& state = it->second;
	const int frame = circuit->GetLastFrame();
	const bool fresh = (frame - state.pendingFrame <= brace.commanderWindow);
	state.pendingFrame = -1;
	if (!fresh || (task == nullptr) || task->IsEnemyReclaim() || unit->IsMorphing()
		|| circuit->GetMilitaryManager()->IsDroneAATask(task)  // owner 2026-12-02, as BraceTrigger
		|| (unit->GetHealthPercent() <= BraceHold(unit->GetCircuitDef())))
	{
		return false;  // stale, or the retreat threshold was crossed meanwhile
	}
	return StartBrace(unit, state.hasThreat, state.threat, "commander") != nullptr;
}

IBuilderTask* CBuilderManager::StartBrace(CCircuitUnit* unit, bool hasThreat, const AIFloat3& threat, const char* reason,
		bool allowDefence, bool* defended)
{
	const int frame = circuit->GetLastFrame();
	const AIFloat3 pos = unit->GetPos(frame);
	const AIFloat3& base = circuit->GetSetupManager()->GetBasePos();
	const brace::Point toward = brace::ThreatDirection({pos.x, pos.z}, hasThreat, {threat.x, threat.z}, {base.x, base.z});
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	const bool porcAware = !unit->GetCircuitDef()->IsRoleComm();  // commanders: their controller's keep-out

	// Owner 2026-11-18 (Stronghold, T2 cons 11379 30978 17443 of AI 14): a
	// builder hit inside the reach of a known enemy armed structure (seen, or a
	// ghost not seen empty) was stepped back 100 and built a turret there,
	// still in a Beamer's and an Annihilator's reach, and died: its wreck fed
	// the enemy. It now walks out past every such reach and builds nothing.
	AIFloat3 escape;
	bool porcEscape = false;
	if (porcAware && economyMgr->PorcEscapePoint(nullptr, pos, BRACE_PORC_EXTRA, escape)) {
		escape.y = circuit->GetMap()->GetElevationAt(escape.x, escape.z);
		porcEscape = terrainMgr->CanReachAt(unit, escape, BRACE_PORC_REACH);
	}

	// Step back; when straight back is blocked, 45 then 90 degrees to a side.
	// None reachable: brace where it stands.
	AIFloat3 retreat = pos;
	if (porcEscape) {
		retreat = escape;
	} else {
		for (int i = 0; i < brace::RETREAT_CANDIDATES; ++i) {
			const brace::Point p = brace::RetreatPoint({pos.x, pos.z}, toward, brace.retreatDistance, i);
			AIFloat3 at(p.x, 0.f, p.z);
			CTerrainManager::CorrectPosition(at);
			at.y = circuit->GetMap()->GetElevationAt(at.x, at.z);
			if (terrainMgr->CanReachAt(unit, at, BRACE_REACH_RANGE)) {
				retreat = at;
				break;
			}
		}
	}

	CCircuitDef* def = (porcEscape || !allowDefence) ? nullptr : BraceDefence(unit);
	const char* skip = !allowDefence ? " shared_frame=1" : "";
	AIFloat3 site = retreat;
	if (def != nullptr) {
		CCircuitDef* cdef = unit->GetCircuitDef();
		const float offset = brace::SiteOffset(brace.siteOffset, def->GetRadius() + cdef->GetRadius(),
				cdef->GetBuildDistance() + def->GetRadius());
		const brace::Point s = brace::SitePoint({retreat.x, retreat.z}, toward, offset);
		site = AIFloat3(s.x, 0.f, s.z);
		CTerrainManager::CorrectPosition(site);
		site.y = circuit->GetMap()->GetElevationAt(site.x, site.z);
		// Never a turret inside known enemy porc reach: it dies unbuilt and the
		// builder stays in range to build it (retreat only then).
		if (porcAware && (economyMgr->EnemyPorcClearance(site) < 0.f)) {
			def = nullptr;
			site = retreat;
		}
	}
	int areaGuns = -1;
	if ((def != nullptr) && (brace.areaCap > 0)) {
		areaGuns = CountBraceGuns(site, frame);
		if (areaGuns >= brace.areaCap) {
			def = nullptr;
			site = retreat;
			skip = " area_full=1";
		}
	}

	CBBraceTask* task = new CBBraceTask(this, def, retreat, site, BraceHold(unit->GetCircuitDef()), brace.timeout);
	updateTasks.push_back(task);
	TaskAdded(task);
	AssignTask(unit, task);
	if (unit->GetTask() != task) {
		AbortTask(task);
		return nullptr;
	}
	braceUnits[unit->GetId()].lastStart = frame;
	if (def != nullptr) {
		braceSites.emplace_back(site, frame);
	}
	if (defended != nullptr) {
		*defended = (def != nullptr);
	}
	circuit->LOG("[Brace] team=%i unit=%i %s reason=%s threat=%i at=%.0f,%.0f back=%.0f,%.0f site=%.0f,%.0f defence=%s%s%s area=%i",
			circuit->GetTeamId(), unit->GetId(), unit->GetCircuitDef()->GetDef()->GetName(), reason, hasThreat ? 1 : 0,
			pos.x, pos.z, retreat.x, retreat.z, site.x, site.z, (def != nullptr) ? def->GetDef()->GetName() : "none",
			porcEscape ? " porc_escape=1" : "", skip, areaGuns);
	return task;
}

void CBuilderManager::AddBuildPower(CCircuitUnit* unit)
{
	buildPower += unit->GetBuildSpeed();
}

void CBuilderManager::DelBuildPower(CCircuitUnit* unit)
{
	buildPower -= unit->GetBuildSpeed();
}

const std::set<IBuilderTask*>& CBuilderManager::GetTasks(IBuilderTask::BuildType type) const
{
	assert(type < IBuilderTask::BuildType::_SIZE_);
	return buildTasks[static_cast<IBuilderTask::BT>(type)];
}

float CBuilderManager::GetBuildPowerNear(const AIFloat3& position, float radius) const
{
	const float sqRadius = SQUARE(std::max(0.f, radius));
	const int frame = circuit->GetLastFrame();
	float power = 0.f;
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || unit->IsDead() || unit->GetUnit()->IsBeingBuilt()) {
			continue;
		}
		CCircuitDef* cdef = unit->GetCircuitDef();
		if ((cdef == nullptr) || !cdef->IsAbleToAssist()) {
			continue;
		}
		if (unit->GetPos(frame).SqDistance2D(position) <= sqRadius) {
			// The def's build speed is per frame (commander 10, turret 6.7);
			// the game and the planner talk in workertime per second.
			power += cdef->GetBuildSpeed() * FRAMES_PER_SEC;
		}
	}
	return power;
}

float CBuilderManager::GetStaticBuildPowerNear(const AIFloat3& position, float radius) const
{
	const float sqRadius = SQUARE(std::max(0.f, radius));
	const int frame = circuit->GetLastFrame();
	float power = 0.f;
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || unit->IsDead() || unit->GetUnit()->IsBeingBuilt()) {
			continue;
		}
		CCircuitDef* cdef = unit->GetCircuitDef();
		if ((cdef == nullptr) || cdef->IsMobile() || !cdef->IsAbleToAssist()) {
			continue;
		}
		if (unit->GetPos(frame).SqDistance2D(position) <= sqRadius) {
			power += cdef->GetBuildSpeed() * FRAMES_PER_SEC;
		}
	}
	return power;
}

int CBuilderManager::GetUnfinishedCount(const CCircuitDef* def) const
{
    const int indexed = def == nullptr ? 0 : unfinishedCounts.Count(def->GetId());
    // Debug oracle deliberately retains the old O(N) scan. Never enable it
    // for timing; it checks ownership, duplicate adoption and load callbacks.
    static const bool verify = std::getenv("CIRCUIT_VERIFY_ECONOMY_INDEX") != nullptr;
    if (!verify) return indexed;
	// D-108 crash: the keys of unfinishedUnits are never dereferenced (one can
	// outlive its unit); our live units are walked and looked up by pointer
	int count = 0;
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if ((unit != nullptr) && !unit->IsDead() && (unit->GetCircuitDef() == def)
			&& (unfinishedUnits.find(unit) != unfinishedUnits.end()))
		{
			++count;
		}
	}
    if (indexed != count) circuit->LOG("[INVARIANT] INV-175 unfinished index=%i scan=%i def=%i", indexed, count, def == nullptr ? -1 : def->GetId());
	return indexed;
}

void CBuilderManager::MarkUnfinishedUnit(CAllyUnit* target, IBuilderTask* task)
{
    unfinishedUnits[target] = task;
    CCircuitUnit* own = circuit->GetTeamUnit(target->GetId());
    if (own == target && !own->IsDead()) unfinishedCounts.Set(target, own->GetCircuitDef()->GetId());
    else unfinishedCounts.Erase(target);
}

void CBuilderManager::EraseUnfinishedUnit(CAllyUnit* target)
{
    // The saved definition in the index permits removal of stale pointer keys
    // without dereferencing them (D-108). Every map erase must use this path.
    unfinishedCounts.Erase(target);
    unfinishedUnits.erase(target);
}

CCircuitUnit* CBuilderManager::FindOwnNear(const AIFloat3& pos, float radius, const CCircuitDef* def)
{
	const int frame = circuit->GetLastFrame();
	const float radiusSq = radius * radius;
	CCircuitUnit* best = nullptr;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || unit->IsDead() || ((def != nullptr) && (unit->GetCircuitDef() != def))) {
			continue;
		}
		if (unit->GetUnit()->IsBeingBuilt()) {
			continue;
		}
		const float sq = pos.SqDistance2D(unit->GetPos(frame));
		if ((sq <= radiusSq) && (sq < bestSq)) {
			bestSq = sq;
			best = unit;
		}
	}
	return best;
}

CCircuitUnit* CBuilderManager::FindUnfinishedNear(const AIFloat3& pos, float radius, const CCircuitDef* def)
{
	// def == nullptr: any structure of ours under construction (D-066).
	const int frame = circuit->GetLastFrame();
	const float radiusSq = SQUARE(radius);
	CCircuitUnit* best = nullptr;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : circuit->GetTeamUnits()) {  // D-108 crash: never the map's keys
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || unit->IsDead() || ((def != nullptr) && (unit->GetCircuitDef() != def))
			|| (unfinishedUnits.find(unit) == unfinishedUnits.end()) || !unit->GetUnit()->IsBeingBuilt())
		{
			continue;
		}
		const float sq = unit->GetPos(frame).SqDistance2D(pos);
		if ((sq <= radiusSq) && (sq < bestSq)) {
			bestSq = sq;
			best = unit;
		}
	}
	return best;
}

CCircuitUnit* CBuilderManager::FindProducedNear(const AIFloat3& pos, float radius)
{
	// D-119: FindUnfinishedNear sees only the structures our builder tasks raise;
	// a unit in a factory's production is none of those. The nearest mobile unit
	// of ours still being built within radius.
	const int frame = circuit->GetLastFrame();
	const float radiusSq = SQUARE(radius);
	CCircuitUnit* best = nullptr;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || unit->IsDead() || (unit->GetCircuitDef() == nullptr) || !unit->GetCircuitDef()->IsMobile()) {
			continue;
		}
		const float sq = unit->GetPos(frame).SqDistance2D(pos);
		if ((sq > radiusSq) || (sq >= bestSq) || !unit->GetUnit()->IsBeingBuilt()) {
			continue;
		}
		bestSq = sq;
		best = unit;
	}
	return best;
}

float CBuilderManager::GetBuildPowerNearExcept(const AIFloat3& position, float radius, const CCircuitDef* ex1, const CCircuitDef* ex2,
		const CCircuitUnit* exUnit) const
{
	const float sqRadius = SQUARE(std::max(0.f, radius));
	const int frame = circuit->GetLastFrame();
	float power = 0.f;
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || (unit == exUnit) || unit->IsDead() || unit->GetUnit()->IsBeingBuilt()) {
			continue;
		}
		CCircuitDef* cdef = unit->GetCircuitDef();
		if ((cdef == nullptr) || !cdef->IsAbleToAssist() || (cdef == ex1) || (cdef == ex2)) {
			continue;
		}
		if (unit->GetPos(frame).SqDistance2D(position) <= sqRadius) {
			power += cdef->GetBuildSpeed() * FRAMES_PER_SEC;
		}
	}
	return power;
}

int CBuilderManager::CountUnfinishedNear(const AIFloat3& pos, float radius, float minCostM, const CCircuitDef* except)
{
	const int frame = circuit->GetLastFrame();
	const float radiusSq = SQUARE(radius);
	int n = 0;
	for (const auto& kv : circuit->GetTeamUnits()) {  // D-108 crash: never the map's keys
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || unit->IsDead()) {
			continue;
		}
		CCircuitDef* cdef = unit->GetCircuitDef();
		if ((cdef == nullptr) || (cdef == except) || cdef->IsMobile() || (cdef->GetCostM() < minCostM)
			|| (unfinishedUnits.find(unit) == unfinishedUnits.end()) || !unit->GetUnit()->IsBeingBuilt())
		{
			continue;
		}
		if (unit->GetPos(frame).SqDistance2D(pos) <= radiusSq) {
			++n;
		}
	}
	return n;
}

// D-065: reach of a builder to a structure, the engine's rule (build distance
// plus the buildee's model radius).
static bool InReachOf(CCircuitUnit* builder, CCircuitUnit* unit, int frame)
{
	const float reach = builder->GetCircuitDef()->GetBuildDistance() + unit->GetCircuitDef()->GetRadius();
	return builder->GetPos(frame).SqDistance2D(unit->GetPos(frame)) <= SQUARE(reach);
}

CCircuitUnit* CBuilderManager::FindReclaimTargetFor(CCircuitUnit* builder)
{
	if ((builder == nullptr) || builder->IsDead()) {
		return nullptr;
	}
	const int frame = circuit->GetLastFrame();
	CCircuitUnit* best = nullptr;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : reclaimIds) {
		CCircuitUnit* unit = circuit->GetTeamUnit(kv.second);
		if ((unit == nullptr) || unit->IsDead() || (unit == builder) || !InReachOf(builder, unit, frame)) {
			continue;
		}
		const float sq = builder->GetPos(frame).SqDistance2D(unit->GetPos(frame));
		if (sq < bestSq) {
			bestSq = sq;
			best = unit;
		}
	}
	return best;
}

CCircuitUnit* CBuilderManager::FindUnfinishedFor(CCircuitUnit* builder, const CCircuitDef* def)
{
	if ((builder == nullptr) || builder->IsDead() || (def == nullptr)) {
		return nullptr;
	}
	const int frame = circuit->GetLastFrame();
	CCircuitUnit* best = nullptr;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : circuit->GetTeamUnits()) {  // D-108 crash: never the map's keys
		CCircuitUnit* unit = kv.second;
		if ((unit == nullptr) || unit->IsDead() || (unit->GetCircuitDef() != def)
			|| (unfinishedUnits.find(unit) == unfinishedUnits.end()) || !unit->GetUnit()->IsBeingBuilt() || !InReachOf(builder, unit, frame))
		{
			continue;
		}
		const float sq = builder->GetPos(frame).SqDistance2D(unit->GetPos(frame));
		if (sq < bestSq) {
			bestSq = sq;
			best = unit;
		}
	}
	return best;
}

IUnitTask* CBuilderManager::FindQueuedTask(CCircuitUnit* builder, IBuilderTask::BuildType type)
{
	if ((builder == nullptr) || (type < IBuilderTask::BuildType::FACTORY) || (type >= IBuilderTask::BuildType::_SIZE_)) {
		return nullptr;
	}
	const int frame = circuit->GetLastFrame();
	const AIFloat3& from = builder->GetPos(frame);
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	IBuilderTask* best = nullptr;
	float bestSq = std::numeric_limits<float>::max();
	for (IBuilderTask* task : GetTasks(type)) {
		if ((task == nullptr) || task->IsDead() || !task->GetAssignees().empty() || !task->CanAssignTo(builder)) {
			continue;
		}
		// D-093: with the layout on, an economy order the layout did not place is
		// never adopted (played: the chain's take-over walked the commander to a
		// turbine 467 elmos outside the layout)
		if (experimentalBuild && !task->IsLayoutOwned() && IsLayoutEconomy(type))
		{
			continue;
		}
		const AIFloat3& pos = task->GetPosition();
		if (geom::is_valid(pos) && !terrainMgr->CanReachAtSafe(builder, pos, builder->GetCircuitDef()->GetBuildDistance())) {
			continue;
		}
		const float sq = geom::is_valid(pos) ? from.SqDistance2D(pos) : 0.f;
		if (sq < bestSq) {
			bestSq = sq;
			best = task;
		}
	}
	return best;
}

int CBuilderManager::GetQueuedBuildCount(IBuilderTask::BuildType type, const CCircuitDef* buildDef) const
{
	if ((type < IBuilderTask::BuildType::FACTORY) || (type >= IBuilderTask::BuildType::_SIZE_)) {
		return 0;
	}
	int count = 0;
	for (const IBuilderTask* task : GetTasks(type)) {
		if ((task != nullptr) && !task->IsDead() && (task->GetTarget() == nullptr)
				&& ((buildDef == nullptr) || (task->GetBuildDef() == buildDef))) {
			++count;
		}
	}
	return count;
}

void CBuilderManager::ActivateTask(IBuilderTask* task)
{
	if ((task->GetType() == IUnitTask::Type::BUILDER) && (task->GetBuildType() < IBuilderTask::BuildType::_SIZE_)) {
		buildTasks[static_cast<IBuilderTask::BT>(task->GetBuildType())].insert(task);
		buildTasksCount++;
	}
	updateTasks.push_back(task);
	task->Activate();
}

IBuilderTask* CBuilderManager::EnqueueVetoed(const TaskB::SBuildTask& ti)
{
	// Scoped: the flag is cleared on every exit, so no other caller inherits it.
	struct Guard { bool& flag; explicit Guard(bool& f) : flag(f) { flag = true; } ~Guard() { flag = false; } } guard(vetoOverride);
	return Enqueue(ti);
}

IBuilderTask* CBuilderManager::Enqueue(const TaskB::SBuildTask& ti)
{
    return EnqueueBuild(ti, -1);
}

IBuilderTask* CBuilderManager::EnqueueReserved(const TaskB::SBuildTask& ti, int facing, int& rejection)
{
    // Only direct positional construction: factory/geo/mex constructors may
    // choose a different site. No shared last-error or pending-slot state can
    // leak into a synchronous TaskAdded callback's nested enqueue.
    using BT = IBuilderTask::BuildType;
    rejection = 1; // unsupported request
    if (ti.type != BT::NANO && ti.type != BT::STORE && ti.type != BT::DEFENCE && ti.type != BT::BUNKER
        && ti.type != BT::BIG_GUN && ti.type != BT::RADAR && ti.type != BT::SONAR) return nullptr;
    rejection = 2; // definition veto; checked before reserving any ground
    if (!ti.buildDef || !ti.buildDef->IsBuildAllowed()
        || circuit->GetEconomyManager()->IsMetalConverter(ti.buildDef)) return nullptr;
    auto* terrain = circuit->GetTerrainManager();
    rejection = 3; // live placement admission
    const int slot = terrain->ReserveBuilding(ti.buildDef, ti.position, facing);
    if (slot < 0) return nullptr;
    terrain->SetLayoutInt("native.transient." + std::to_string(slot), 1);
    auto request = ti;
    request.position = terrain->GetReservationPos(slot);
    IBuilderTask* task = EnqueueBuild(request, slot);
    if (!task) {
        // This call created this exact ID. Never release an existing/foreign
        // slot; AbortTask has already returned any temporary claim.
        terrain->ReleaseReservation(slot);
        rejection = 4; // pin failed or synchronous callback cancelled task
        return nullptr;
    }
    rejection = 0;
    return task;
}

IBuilderTask* CBuilderManager::EnqueueBuild(const TaskB::SBuildTask& ti, int reservation)
{
	if (ti.type == IBuilderTask::BuildType::RECLAIM && ti.ref.target != nullptr
		&& !circuit->IsOwnedUnit(ti.ref.target)) return nullptr;
	// Positional requests from older role helpers still enter the field claim
	// lifecycle. They may never fall back to nearest synthetic spot ownership.
	if (circuit->GetEconomyManager()->IsMetalMap()
		&& (ti.type == IBuilderTask::BuildType::MEX || ti.type == IBuilderTask::BuildType::MEXUP)
		&& ti.i.spotId != metal_field::SiteTagV1) {
		auto field = ti;
		field.i.spotId = metal_field::SiteTagV1;
		return Enqueue(field);
	}
	// Only construction types (the contiguous range before REPAIR) initialize
	// buildDef. Service tasks such as Repair/Reclaim leave that field unset.
	// A profile's construction veto survives scripts lifting temporary caps;
	// only EnqueueVetoed passes it (D-495).
	if ((ti.type < IBuilderTask::BuildType::REPAIR)
			&& (ti.buildDef != nullptr) && ((!ti.buildDef->IsBuildAllowed() && !vetoOverride)
				|| circuit->GetEconomyManager()->IsMetalConverter(ti.buildDef))) {
		return nullptr;
	}
	// D-484: a front-line vent gets the fortified geo, whoever builds it.
	if ((ti.type == IBuilderTask::BuildType::GEO) && (ti.buildDef != nullptr)) {
		int facing = UNIT_NO_FACING;
		AIFloat3 site = ti.position;
		CCircuitDef* front = circuit->GetCommanderController()->FrontGeoDef(ti.buildDef, site, facing);
		if (front == nullptr) {
			return nullptr;  // D-488: a forward vent takes only its fortified geo
		}
		if (front != ti.buildDef) {
			auto swapped = ti;
			swapped.buildDef = front;
			swapped.position = site;  // D-488: the stack position over the plant below
			IBuilderTask* task = Enqueue(swapped);
			if (task != nullptr) {
				task->SetFacing(facing);  // the facing the fortified geo fits at
			}
			return task;
		}
	}
	IBuilderTask* task;

	switch (ti.type) {
		case IBuilderTask::BuildType::FACTORY: {
			const SResource cost = ti.b.isPlop ? SResource{1.f, 0.f} : SResource{ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBFactoryTask(this, ti.priority, ti.buildDef, ti.ref.reprDef, ti.position, cost, ti.f.shake, ti.b.isPlop, ti.timeout);
			if (ti.isActive) {
				task->Activate();  // circuit->GetFactoryManager()->ApplySwitchFrame();
			}
		} break;
		case IBuilderTask::BuildType::NANO: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBNanoTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::STORE: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBStoreTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::PYLON: {
			task = new CBPylonTask(this, ti.priority, ti.buildDef, ti.position, ti.ref.link, ti.cost, ti.timeout);
		} break;
		case IBuilderTask::BuildType::ENERGY: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBEnergyTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::GEO: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBGeoTask(this, ti.priority, ti.buildDef, ti.i.spotId, ti.position, cost, ti.timeout);
		} break;
//		case IBuilderTask::BuildType::GEOUP: {
//		} break;
		case IBuilderTask::BuildType::DEFENCE: {  // lotus, defender, stardust, stinger
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBDefenceTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::BUNKER: {  // ddm, anni
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBBunkerTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::BIG_GUN: {  // super weapons
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBBigGunTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::RADAR: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBRadarTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::SONAR: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBSonarTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::CONVERT: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBConvertTask(this, ti.priority, ti.buildDef, ti.position, cost, ti.f.shake, ti.timeout);
		} break;
		case IBuilderTask::BuildType::MEX: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBMexTask(this, ti.priority, ti.buildDef, ti.i.spotId, ti.position, cost, ti.timeout);
		} break;
		case IBuilderTask::BuildType::MEXUP: {
			const SResource cost = {ti.buildDef->GetCostM(), ti.buildDef->GetCostE()};
			task = new CBMexUpTask(this, ti.priority, ti.buildDef, ti.i.spotId, ti.position, cost, ti.timeout);
		} break;
		case IBuilderTask::BuildType::REPAIR: {
			if (ti.ref.target == nullptr) {
				return nullptr;
			}
			auto it = repairUnits.find(ti.ref.target->GetId());
			if ((it != repairUnits.end()) && (it->second != nullptr)) {
				return it->second;
			}
			task = new CBRepairTask(this, ti.priority, ti.ref.target, ti.timeout);
		} break;
		case IBuilderTask::BuildType::RECLAIM: {
			if (ti.ref.target != nullptr) {
				auto it = reclaimUnits.find(ti.ref.target);
				if ((it != reclaimUnits.end()) && (IUnitTask::LiveGeneration(it->second) != 0) && !it->second->IsDead()) {  // TODO: Rework RegisterReclaim() that puts nullptr into reclaimUnits
					return it->second;
				}
				CCircuitUnit* own = circuit->GetTeamUnit(ti.ref.target->GetId());
				// D-290: a script-protected definition of ours is never reclaimed.
				// Refused before MarkSlotRecycled so its layout ground stays held.
				// Every caller handles nullptr (the frame-adoption path repairs).
				if ((own != nullptr) && IsReclaimProtected(own->GetCircuitDef())) {
					circuit->LOG("RECLAIM: refused protected %s(%i)", own->GetCircuitDef()->GetDef()->GetName(), own->GetId());
					return nullptr;
				}
				task = new CBReclaimTask(this, ti.priority, ti.ref.target, ti.timeout);
				// D-101: our own structure reclaimed on purpose: its layout ground is freed when it goes
				if ((own != nullptr) && (own->GetCircuitDef() != nullptr) && !own->GetCircuitDef()->IsMobile()) {
					circuit->GetTerrainManager()->MarkSlotRecycled(own->GetCircuitDef(), own->GetPos(circuit->GetLastFrame()));
				}
			} else {
				task = new CBReclaimTask(this, ti.priority, ti.position, ti.cost, ti.timeout, ti.f.radius, ti.b.isMetal);
			}
		} break;
		case IBuilderTask::BuildType::RESURRECT: {
			task = new CBResurrectTask(this, ti.priority, ti.position, ti.cost, ti.timeout, ti.f.radius);
		} break;
        case IBuilderTask::BuildType::RECRUIT: {
            // Mobile combat engineers use builder-owned production. A factory
            // recruit would violate task-manager ownership (D-420 follow-up).
            if(!ti.buildDef || !ti.buildDef->IsMobile()) return nullptr;
            const SResource cost={ti.buildDef->GetCostM(),ti.buildDef->GetCostE()};
            task=new CBGenericTask(this,ti.type,ti.priority,ti.buildDef,ti.position,cost,ti.f.shake,ti.timeout);
        } break;
		case IBuilderTask::BuildType::TERRAFORM: {
			if (ti.ref.target != nullptr) {
				task = new CBTerraformTask(this, ti.priority, ti.ref.target, ti.cost, ti.timeout);
			} else {
				task = new CBTerraformTask(this, ti.priority, ti.position, ti.cost, ti.timeout);
			}
		} break;
		default: {
			// FIXME: CBGenericTask is a workaround and should be fixed to remain as crash handler.
			//        Currently used by build_chain->hub config.
			//        There's no way for AS to distinguish generic from real BuildType task. Save/Load gets confused.
			task = new CBGenericTask(this, ti.type, ti.priority, ti.buildDef, ti.position, ti.cost, ti.f.shake, ti.timeout);
		} break;
	}

    // A failed pin has never been published: do not send TaskRemoved without
    // a matching TaskAdded (script pending counters depend on paired events).
    if (reservation >= 0 && !task->PinReservation(reservation)) {
        task->Dead();
        task->Stop(false);
        task->ClearRelease();
        return nullptr;
    }
	if (ti.isActive) {
		buildTasks[static_cast<IBuilderTask::BT>(ti.type)].insert(task);
		buildTasksCount++;
		updateTasks.push_back(task);
	} else {
		task->Deactivate();
	}
	lastEnqueued = task;
	// Pin before exposing the task to script. Retain through callbacks: they may
	// synchronously abort it and release the manager's owning reference.
    task->AddRef();
    struct Retain { IBuilderTask* task; ~Retain() { task->Release(); } } retain{task};
	TaskAdded(task);
    if (task->IsDead()) return nullptr;
	if ((ti.type == IBuilderTask::BuildType::MEX && ti.i.spotId == metal_field::SiteTagV1 && !static_cast<CBMexTask*>(task)->HasFieldClaim())
		|| (ti.type == IBuilderTask::BuildType::MEXUP && ti.i.spotId == metal_field::SiteTagV1 && !static_cast<CBMexUpTask*>(task)->HasFieldClaim())) {
		AbortTask(task);
		return nullptr;
	}
	return task;
}

IBuilderTask* CBuilderManager::EnqueueLayout(
		const TaskB::SBuildTask& ti, const std::string& groupName, CCircuitUnit* builder)
{
	IBuilderTask* task = Enqueue(ti);
	if ((task == nullptr) || !circuit->GetTerrainManager()->PinLayoutTask(task, groupName, builder)) {
		if (task != nullptr) {
			AbortTask(task);
		}
		return nullptr;
	}
	return task;
}

IBuilderTask* CBuilderManager::EnqueueFactoryNano(const TaskB::SBuildTask& ti, CCircuitUnit* builder)
{
	if ((builder == nullptr) || (circuit->GetTerrainManager()->GetFactoryNanoAvailable() <= 0)) {
		return nullptr;
	}
	IBuilderTask* task = Enqueue(ti);
	if ((task == nullptr) || !circuit->GetTerrainManager()->PinFactoryNanoTask(task, builder)) {
		if (task != nullptr) {
			AbortTask(task);
		}
		return nullptr;
	}
	return task;
}

IUnitTask* CBuilderManager::FindMatchingGuard(CCircuitUnit* unit, const TaskB::SServBTask& ti)
{
	if (unit == nullptr || ti.target == nullptr || ti.type != IBuilderTask::BuildType::GUARD
		|| unit->IsDead() || ti.target->IsDead()) return nullptr;
	auto* current = dynamic_cast<CBGuardTask*>(unit->GetTask());
	// Reevaluate hides an assignee from accounting while calling policy, but
	// retains task ownership. Compare that owner, not a global guard inventory.
	return current && current->GetManager() == this
		&& current->MatchesGuard(unit->GetId(), ti.target->GetId(), ti.priority, ti.isInterrupt, ti.timeout, circuit->GetLastFrame())
		? current : nullptr;
}

IUnitTask* CBuilderManager::EnqueueCommanderGroupFollow(CCircuitUnit* leader,float radius) {
    auto* task=new CCommanderGroupFollowTask(this,leader->GetId(),radius);
    updateTasks.push_back(task); lastEnqueued=task; TaskAdded(task); return task;
}
CLeaseTask* CBuilderManager::EnqueueLease(IUnitController* controller,IUnitTask* previous) {
    auto* task=new CLeaseTask(this,controller,previous);
    updateTasks.push_back(task); lastEnqueued=task; TaskAdded(task); return task;
}
bool CBuilderManager::SetCommanderCombatOption(const std::string& name,float value) {
    return circuit->GetCommanderController()->SetOption(name,value);
}
bool CBuilderManager::SetDefenseRule(int slot,const std::string& key,float value) {
    return circuit->GetCommanderController()->SetDefenseRule(slot,key,value);
}
IUnitTask* CBuilderManager::SupportDefenseWork(CCircuitUnit* unit,int anchor,int first,int second,int third) {
    return circuit->GetCommanderController()->SupportDefenseWork(unit,anchor,first,second,third);
}
IUnitTask* CBuilderManager::SupportConstruction(CCircuitUnit* unit) {
    return circuit->GetCommanderController()->SupportConstruction(unit);
}
IUnitTask* CBuilderManager::SupportAssist(CCircuitUnit* unit,CCircuitUnit* worker,float radius) {
    if(!unit || !worker || unit==worker || !std::isfinite(radius) || radius<=0) return nullptr;
    auto* task=worker->GetTask();
    auto* build=dynamic_cast<IBuilderTask*>(task);
    if(!build || task->IsDead() || task->IsExternalControlled() || task->IsEnemyReclaim() || !build->GetBuildDef()) return nullptr;
    const int frame=circuit->GetLastFrame();
    const auto at=worker->GetPos(frame);
    if(unit->GetPos(frame).SqDistance2D(at)>SQUARE(radius)
        || circuit->GetThreatMap()->GetThreatAt(unit,at)>0.f) return nullptr;
    if(task->GetType()!=IUnitTask::Type::FACTORY
        && (unit->GetTask()==task || task->CanAssignTo(unit))) return task;
    // An existing frame can use local assistance even when the original
    // construction task's economic build-power target is already satisfied.
    auto* target=build->GetTarget();
    if(!target || target->IsFinished()) return nullptr;
    auto* repair=EnqueueRepairFor(target,60*FRAMES_PER_SEC,unit);
    if(repair && (unit->GetTask()==repair || repair->CanAssignTo(unit))) return repair;
    if(repair) DiscardUnusedTask(repair);
    return nullptr;
}
std::string CBuilderManager::DescribeDefense() const { return circuit->GetCommanderController()->DescribeDefense(); }
bool CBuilderManager::PendingProtection(CCircuitDef* def,const AIFloat3& at) { return circuit->GetCommanderController()->PendingProtection(def,at); }
float CBuilderManager::GetCommanderEnergyReserve() const { return circuit->GetCommanderController()->GetReserve(); }
float CBuilderManager::GetCommanderEnergyDeficit() const { return circuit->GetCommanderController()->GetDeficit(); }
int CBuilderManager::GetCommanderOperation() const { return circuit->GetCommanderController()->GetOperation(); }
std::string CBuilderManager::DescribeCommanderFront(int id) const { return circuit->GetCommanderController()->DescribeFront(id); }
IUnitTask* CBuilderManager::CommanderFrontWork(CCircuitUnit* unit,int kind,CCircuitDef* def,float radius) {
    auto* commander=circuit->GetCommanderController();
    IUnitTask* task=commander->FrontWork(unit,kind,def,radius);
    // Owner 2026-11-25: the script's front ladder gets no site outside jammer cover (jam_leash).
    if(auto* build=dynamic_cast<IBuilderTask*>(task); build && commander->JamLeashBlocks(unit,build->GetPosition())) return nullptr;
    return task;
}
bool CBuilderManager::CommanderFrontAdopt(CCircuitUnit* unit,IUnitTask* task,float reach) {
    return circuit->GetCommanderController()->AdoptFrontWork(unit,task,reach);
}
bool CBuilderManager::CommanderKeepOutWalk(CCircuitUnit* unit,const AIFloat3& site) const {
    return circuit->GetCommanderController()->KeepOutWalkBlocks(unit,site);
}

IUnitTask* CBuilderManager::Enqueue(const TaskB::SServBTask& ti)
{
	IUnitTask* task;

	switch (ti.type) {
		case IBuilderTask::BuildType::PATROL: {
			task = new CBPatrolTask(this, ti.priority, ti.position, ti.timeout);
		} break;
		case IBuilderTask::BuildType::GUARD: {
			task = new CBGuardTask(this, ti.priority, ti.target, ti.isInterrupt, ti.timeout);
		} break;
		case IBuilderTask::BuildType::COMBAT: {
			task = new CCombatTask(this, ti.powerMod);
		} break;
		default:
		case IBuilderTask::BuildType::WAIT: {
			task = new CBWaitTask(this, ti.timeout);
		} break;
	}

	updateTasks.push_back(task);
	lastEnqueued = task;
	TaskAdded(task);
	return task;
}

CBRestoreTask* CBuilderManager::EnqueueRestore(const AIFloat3& position, float radius, int reason, int maxFrames)
{
	CBRestoreTask* task = new CBRestoreTask(this, IBuilderTask::Priority::HIGH, position, radius, reason, maxFrames);
	updateTasks.push_back(task);
	lastEnqueued = task;
	TaskAdded(task);
	return task;
}

bool CBuilderManager::RequestRestore(const AIFloat3& position, float radius)
{
	return restoreControl->RequestSite(position, radius, CRestoreControl::SCRIPT);
}

CRetreatTask* CBuilderManager::EnqueueRetreat()
{
	CRetreatTask* task = new CRetreatTask(this);
	updateTasks.push_back(task);
	lastEnqueued = task;
	TaskAdded(task);
	return task;
}

void CBuilderManager::AssignTask(CCircuitUnit* unit, IUnitTask* task)
{
	// INV-262 (D-490): a FRONT commander's own construction is never replaced by
	// another construction, assist or guard (a brace is a safety reaction; so is a
	// drone AA tower, owner 2026-12-02: the commander drops light AA under drones).
	// Cost: commanders only; two casts, the controller's and the drone AA O(1) tests.
	if ((unit != nullptr) && (task != nullptr) && unit->GetCircuitDef()->IsRoleComm()) {
		IUnitTask* old = unit->GetTask();
		auto* next = dynamic_cast<IBuilderTask*>(task);
		auto* controller = circuit->GetCommanderController();
		if ((old != nullptr) && (old != task) && (next != nullptr) && (dynamic_cast<CBBraceTask*>(task) == nullptr)
			&& ((next->GetBuildType() <= IBuilderTask::BuildType::REPAIR) || (next->GetBuildType() == IBuilderTask::BuildType::GUARD))
			&& (controller != nullptr) && controller->KeepsOwnConstruction(unit, old)
			&& !circuit->GetMilitaryManager()->IsDroneAATask(task))
		{
			auto* oldBuild = static_cast<IBuilderTask*>(old);
			circuit->LOG("[INVARIANT] INV-262 commander %i own construction %s swapped for build type %i",
				unit->GetId(), oldBuild->GetBuildDef() ? oldBuild->GetBuildDef()->GetDef()->GetName() : "?", int(next->GetBuildType()));
		}
	}
	ITaskModule::AssignTask(unit, task);
	static_cast<CBuilderScript*>(script)->TaskAssigned(unit);
}

void CBuilderManager::AssignTask(CCircuitUnit* unit)
{
	ITaskModule::AssignTask(unit);
	static_cast<CBuilderScript*>(script)->TaskAssigned(unit);
}

void CBuilderManager::DequeueTask(IUnitTask* task, bool done)
{
    circuit->GetCommanderController()->TaskFinished(task,done);
	if (circuit->GetMilitaryManager() != nullptr) circuit->GetMilitaryManager()->DroneAATaskGone(task);  // drone AA keeps no pointer past dequeue
	switch (task->GetType()) {
		case IUnitTask::Type::BUILDER: {
			IBuilderTask* taskB = static_cast<IBuilderTask*>(task);
			// D-108/D-477: every frame mapped to this task goes, queued or
			// detached (D-474's brace is never in buildTasks), including an old
			// frame of a retargeted task. Only construction tasks (before REPAIR)
			// are ever mapped (MarkUnfinishedUnit), so service tasks skip the
			// scan. One O(unfinished frames) pass per construction dequeue.
			if (taskB->GetBuildType() < IBuilderTask::BuildType::REPAIR) {
				for (auto itu = unfinishedUnits.begin(); itu != unfinishedUnits.end();) {
					if (itu->second == taskB) { unfinishedCounts.Erase(itu->first); itu = unfinishedUnits.erase(itu); }
					else ++itu;
				}
			}
			if (taskB->GetBuildType() >= IBuilderTask::BuildType::_SIZE_) {
				break;
			}
			std::set<IBuilderTask*>& tasks = buildTasks[static_cast<IBuilderTask::BT>(taskB->GetBuildType())];
			auto it = tasks.find(taskB);
			if (it == tasks.end()) {
				break;
			}
			switch (taskB->GetBuildType()) {
				case IBuilderTask::BuildType::REPAIR: {
					repairUnits.erase(static_cast<CBRepairTask*>(taskB)->GetTargetId());
				} break;
				case IBuilderTask::BuildType::RECLAIM: {
					if (taskB->GetTarget() != nullptr) {
						UnregisterReclaim(taskB->GetTarget());
					}
				} break;
				case IBuilderTask::BuildType::RESURRECT: {
				} break;
				default: {
					// The target's entry, whichever task it names now; every entry
					// naming this task went in the scan above (D-108).
					EraseUnfinishedUnit(taskB->GetTarget());
				} break;
			}
			tasks.erase(it);
			buildTasksCount--;
		} break;
		default: break;
	}
	ITaskModule::DequeueTask(task, done);
}

void CBuilderManager::MarkReclaimUnit(CAllyUnit* target, CBReclaimTask* task)
{
	if ((reclaimUnits.find(target) == reclaimUnits.end()) && (circuit->GetAllyTeam() != nullptr)) {
		circuit->GetAllyTeam()->MarkReclaim(target->GetId());
	}
	reclaimUnits[target] = task;
	reclaimIds[target] = target->GetId();
}

void CBuilderManager::RegisterReclaim(CAllyUnit* unit)
{
	if ((reclaimUnits.find(unit) == reclaimUnits.end()) && (circuit->GetAllyTeam() != nullptr)) {
		circuit->GetAllyTeam()->MarkReclaim(unit->GetId());
	}
	reclaimUnits[unit] = nullptr;
	reclaimIds[unit] = unit->GetId();
}

void CBuilderManager::UnregisterReclaim(CAllyUnit* unit)
{
	// `unit` is only a key here, never dereferenced: the mex-upgrade task calls
	// this for the extractor it reclaimed, which may already be freed (CR-001).
	auto it = reclaimIds.find(unit);
	const bool known = (it != reclaimIds.end());
	const ICoreUnit::Id id = known ? it->second : -1;
	if (known) {
		reclaimIds.erase(it);
	}
	if ((reclaimUnits.erase(unit) > 0) && known && (circuit->GetAllyTeam() != nullptr)) {
		circuit->GetAllyTeam()->UnmarkReclaim(id);
	}
}

bool CBuilderManager::IsReclaimUnit(CAllyUnit* unit) const
{
	if (reclaimUnits.find(unit) != reclaimUnits.end()) {
		return true;
	}
	const CAllyTeam* allyTeam = circuit->GetAllyTeam();
	return (allyTeam != nullptr) && allyTeam->IsReclaimMarked(unit->GetId());
}

int CBuilderManager::TurretsOnReclaim(int targetId, float margin, bool apply, bool preserveReclaimPriority)
{
	const auto t0 = std::chrono::steady_clock::now();
	struct SAtExit { CCircuitAI* c; std::chrono::steady_clock::time_point t0; ~SAtExit() { const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count(); if (ms > 20.0) c->LOG("SLOW: TurretsOnReclaim took %.0f ms", ms); } } atExit{circuit, t0};
	CCircuitUnit* target = circuit->GetTeamUnit(targetId);
	if (!circuit->IsOwnedUnit(target)) {
		return -1;
	}
	if (IsReclaimProtected(target->GetCircuitDef())) {
		return 0;  // D-290: never reclaimed, so no turret is pulled onto it
	}
	const int frame = circuit->GetLastFrame();
	const AIFloat3 tpos = target->GetPos(frame);
	const auto requested = reclaimUnits.find(target);
	const auto requestedPriority = (requested != reclaimUnits.end() && IUnitTask::LiveGeneration(requested->second) != 0 && !requested->second->IsDead())
		? requested->second->GetPriority() : IUnitTask::Priority::HIGH;
	IBuilderTask* join = nullptr;
	auto retainedJoin = RetainReference(join);
	// Script callbacks during task handoff can mutate teamUnits. Snapshot in
	// existing traversal order; O(U) scratch only for this explicit local query.
	std::vector<CCircuitUnit*> candidates;
	candidates.reserve(circuit->GetTeamUnits().size());
	for (const auto& kv : circuit->GetTeamUnits()) candidates.push_back(kv.second);
	int off = 0;
	for (CCircuitUnit* u : candidates) {
		if (!circuit->IsOwnedUnit(target)) break;
		if (!circuit->IsOwnedUnit(u) || (u == target)) {
			continue;
		}
		CCircuitDef* cdef = u->GetCircuitDef();
		if (cdef->IsMobile() || !cdef->IsAbleToAssist() ||  // a turret has no build options: IsBuilder is false for it (played)
				 u->GetUnit()->IsBeingBuilt()) {
			continue;
		}
		const float reach = cdef->GetBuildDistance() + margin;
		if (u->GetPos(frame).SqDistance2D(tpos) > reach * reach) {
			continue;
		}
		auto retainedTask = RetainReference(u->GetLiveTask());
		IUnitTask* t = retainedTask.get();
		if (t == nullptr || t->IsDead()) continue;
		if ((t != nullptr) && (t->GetType() == IUnitTask::Type::PLAYER)) {
			continue;
		}
		if (t != nullptr && t->IsEnemyReclaim()) continue; // enemy denial precedes friendly recycling (D-184)
		if (u->IsAttrNoDisrupt()) {
			continue;  // D-117: bound to its duty (a spam lab's turret assists that lab only)
		}
		if ((t != nullptr) && (t->GetType() == IUnitTask::Type::BUILDER)) {
			IBuilderTask* bt = static_cast<IBuilderTask*>(t);
			if ((bt->GetBuildType() == IBuilderTask::BuildType::RECLAIM) && (bt->GetTarget() == target)) {
				continue;  // already on it
			}
			// TECH supplies the task priorities (lab HIGH, obsolete energy NORMAL).
			// Keep an equally urgent live reclaim stable instead of pulling the same
			// turret between overlapping targets. Apply and inspection use identical
			// eligibility; one turret cannot serve two simultaneous reclaim jobs.
			// This adds no scan or command and leaves legacy callers unchanged.
			if (preserveReclaimPriority && !bt->IsDead()
					&& bt->GetBuildType() == IBuilderTask::BuildType::RECLAIM
					&& circuit->IsOwnedUnit(bt->GetTarget())
					&& bt->GetPriority() >= requestedPriority) continue;
		}
		++off;
		if (!apply) {
			continue;
		}
		if (join == nullptr) {
			// Enqueue before detaching the turret: a refused reclaim (D-290)
			// must leave it on its current task, not stranded with none.
			join = Enqueue(TaskB::Reclaim(IBuilderTask::Priority::HIGH, target, FRAMES_PER_SEC * 300));
			if (join == nullptr || IUnitTask::LiveGeneration(join) == 0 || join->IsDead()) {
				--off;
				break;
			}
			retainedJoin = RetainReference(join);
		}
		if (!circuit->IsOwnedUnit(target) || !circuit->IsOwnedUnit(u)
			|| u->GetLiveTask() != t || join->IsDead()) { --off; continue; }
		if (t != nullptr) {
			ITaskModule* previousManager = t->GetManager();
			t->RemoveAssignee(u);
			// Factory-owned nanos can temporarily join Builder's explicit reclaim.
			// RemoveAssignee puts them in the OLD manager's idle set; AssignTo only
			// clears the NEW manager's idle set. Leaving the old membership lets its
			// next update overwrite this assignment and retain stale unit pointers.
			// Match the existing enemy-reclaim ownership handoff, with O(1) owners
			// and no extra engine commands.
			if (!circuit->IsOwnedUnit(u) || !circuit->IsOwnedUnit(target) || join->IsDead()) { --off; continue; }
			if (previousManager != this) previousManager->GetIdleTask()->RemoveAssignee(u);
		}
		join->AssignTo(u);
		if (!circuit->IsOwnedUnit(u) || !circuit->IsOwnedUnit(target)
			|| u->GetLiveTask() != join || join->IsDead()) { --off; continue; }
		join->Start(u);
		if (circuit->IsOwnedUnit(u) && u->GetLiveTask() == join && !join->IsDead())
			static_cast<CBuilderScript*>(script)->TaskAssigned(u);
	}
	if (apply && (off > 0) && circuit->IsOwnedUnit(target)) {
		circuit->LOG("EXP: turrets: %i join the reclaim of %s(%i)", off, target->GetCircuitDef()->GetDef()->GetName(), targetId);
	}
	return off;
}

void CBuilderManager::FallbackTask(CCircuitUnit* unit)
{
	DequeueTask(unit->GetTask());

	const int frame = circuit->GetLastFrame();
	const AIFloat3& pos = unit->GetPos(frame);
	IUnitTask* task = Enqueue(TaskB::Patrol(IBuilderTask::Priority::LOW, pos, FRAMES_PER_SEC * 5));
	task->AssignTo(unit);
	task->Start(unit);
	static_cast<CBuilderScript*>(script)->TaskAssigned(unit);
}

void CBuilderManager::LeaveTask(CCircuitUnit* unit)
{
	if (!circuit->IsOwnedUnit(unit) || (unit->GetTask() == nullptr) || unit->GetTask()->IsDead()) return;
	const int frame = circuit->GetLastFrame();
	IUnitTask* task = Enqueue(TaskB::Patrol(IBuilderTask::Priority::LOW, unit->GetPos(frame), FRAMES_PER_SEC * 5));
	if (task == nullptr) return;
	AssignTask(unit, task);  // ITaskModule::AssignTask: removes it from the old task, guards dead tasks
	if ((unit->GetTask() != task) && !task->IsDead() && task->GetAssignees().empty()) AbortTask(task);
}

bool CBuilderManager::TakeApproachMove(CCircuitUnit* unit, const AIFloat3& point, bool& keepWalk)
{
	keepWalk = false;
	const int frame = circuit->GetLastFrame();
	auto memo = approachMemo.find(unit->GetId());
	if ((approachRepeatSeconds > 0) && (memo != approachMemo.end())
		&& (frame - memo->second.frame < approachRepeatSeconds * FRAMES_PER_SEC)
		&& (memo->second.point.SqDistance2D(point) < SQUARE(approachRepeatRadius))
		&& circuit->GetCallback()->Unit_HasCommands(unit->GetId()))
	{
		keepWalk = true;  // already walking there: no new MOVE
		++approachKept;
		return false;
	}
	while (!approachFrames.empty() && (frame - approachFrames.front() >= FRAMES_PER_SEC * 10)) {
		approachFrames.pop_front();
	}
	if ((approachBudgetPer10s > 0) && (int(approachFrames.size()) >= approachBudgetPer10s)) {
		++approachOverBudget;
		if (frame - approachThrottleLogFrame >= FRAMES_PER_SEC * 10) {
			circuit->LOG("EXP: approach throttle: %i MOVEs in the last 10 s (budget %i); kept %i walks, %i over budget since the last line",
					int(approachFrames.size()), approachBudgetPer10s, approachKept, approachOverBudget);
			approachThrottleLogFrame = frame;
			approachKept = approachOverBudget = 0;
		}
		return false;
	}
	approachFrames.push_back(frame);
	approachMemo[unit->GetId()] = SApproachMemo{frame, point};
	return true;
}

bool CBuilderManager::IsBuilderInArea(CCircuitDef* buildDef, const AIFloat3& position) const
{
	if (!geom::is_valid(position)) {  // any-area task
		return true;
	}
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	for (auto& kv : buildAreas) {
		for (auto& kvw : kv.second) {
			if ((kvw.second > 0) && kvw.first->CanBuild(buildDef) &&
				terrainMgr->CanMobileReachAt(kv.first, position, kvw.first->GetBuildDistance()))
			{
				return true;
			}
		}
	}
	return false;
}

// A geo order outside every 128-elmo area stays while one of its own builders
// passes the fine walk test to the vent (TerrainManager::CanReachBuildSpotFineSafe).
bool CBuilderManager::KeepsGeoBuilder(IBuilderTask* task) const
{
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	for (CCircuitUnit* unit : task->GetAssignees()) {
		if ((unit != nullptr) && !unit->IsDead() && terrainMgr->CanReachBuildSpotFineSafe(unit, task->GetPosition(),
				unit->GetCircuitDef()->GetBuildDistance(), unit->GetCircuitDef()->GetPower())) {
			return true;
		}
	}
	return false;
}

bool CBuilderManager::HasFreeAssists(CCircuitUnit* builder) const
{
	CCircuitDef* conDef = builder->GetCircuitDef();
	const auto conTaskCnt = GetTasks(IBuilderTask::BuildType::FACTORY).size() + GetTasks(IBuilderTask::BuildType::NANO).size();
	return (guardCount <= (conTaskCnt == 0 ? assistCount / 2 : 2))
			&& conDef->IsAbleToAssist() && !builder->IsAttrSolo()
			&& (!conDef->IsRoleComm() || ((int)assistCount <= circuit->GetSetupManager()->GetAssistFac()));
}

SBuildChain* CBuilderManager::GetBuildChain(IBuilderTask::BuildType buildType, CCircuitDef* cdef) const
{
	auto it1 = buildChains.find(static_cast<IBuilderTask::BT>(buildType));
	if (it1 == buildChains.end()) {
		return nullptr;
	}
	auto it2 = it1->second.find(cdef);
	if (it2 == it1->second.end()) {
		return nullptr;
	}
	return it2->second;
}

IBuilderTask* CBuilderManager::GetRepairTask(ICoreUnit::Id unitId) const
{
	auto it = repairUnits.find(unitId);
	if (it != repairUnits.end()) {
		return it->second;
	}
	return nullptr;
}

IBuilderTask* CBuilderManager::GetReclaimFeatureTask(const AIFloat3& pos, float radius) const
{
	for (IBuilderTask* t : GetTasks(IBuilderTask::BuildType::RECLAIM)) {
		CBReclaimTask* rt = static_cast<CBReclaimTask*>(t);
		if ((rt->GetTarget() == nullptr) && rt->IsInRange(pos, radius)) {
			return rt;
		}
	}
	return nullptr;
}

IBuilderTask* CBuilderManager::GetResurrectTask(const AIFloat3& pos, float radius) const
{
	for (IBuilderTask* t : GetTasks(IBuilderTask::BuildType::RESURRECT)) {
		CBResurrectTask* rt = static_cast<CBResurrectTask*>(t);
		if (rt->IsInRange(pos, radius)) {
			return rt;
		}
	}
	return nullptr;
}

void CBuilderManager::SetCanUpMex(CCircuitDef* cdef, bool value)
{
	auto it = workerDefs.find(cdef);
	if (it != workerDefs.end()) {
		it->second.canUpMex = value;
	}
}

bool CBuilderManager::CanUpMex(CCircuitDef* cdef) const
{
	auto it = workerDefs.find(cdef);
	return (it != workerDefs.end()) && it->second.canUpMex;
}

void CBuilderManager::SetCanUpGeo(CCircuitDef* cdef, bool value)
{
	auto it = workerDefs.find(cdef);
	if (it != workerDefs.end()) {
		it->second.canUpGeo = value;
	}
}

bool CBuilderManager::CanUpGeo(CCircuitDef* cdef) const
{
	auto it = workerDefs.find(cdef);
	return (it != workerDefs.end()) && it->second.canUpGeo;
}

IUnitTask* CBuilderManager::MakeTask(CCircuitUnit* unit)
{
	freshDefaults.clear();
	freshMade = nullptr;
	// D-514: a battle group short of its repair crew leases a bound
	// resurrection bot before any script policy; O(1) when none is short.
	if (CRezzerController* crew = circuit->GetRezzerController()) {
		if (IUnitTask* lease = crew->MakeLease(unit)) return lease;
	}
	IUnitTask* task = ITaskModule::MakeTask(unit);  // script policy, DefaultMakeTask inside
	for (IUnitTask* def : freshDefaults) {
		if (def == task) {
			freshMade = task;
		} else if (!def->IsDead() && def->GetAssignees().empty()) {
			AbortTask(def);
			++discardCount;
		}
	}
	freshDefaults.clear();
	const int frame = circuit->GetLastFrame();
	if ((discardCount > 0) && (frame - discardLogFrame >= FRAMES_PER_SEC * 60)) {
		circuit->LOG("BUILDER: discarded %i unused default task(s) in the last minute", discardCount);
		discardCount = 0;
		discardLogFrame = frame;
	}
	return task;
}

void CBuilderManager::DiscardUnusedTask(IUnitTask* task)
{
	if ((task != nullptr) && (task == freshMade) && !task->IsDead() && task->GetAssignees().empty()) {
		AbortTask(task);
		++discardCount;
	}
	freshMade = nullptr;
}

void CBuilderManager::AbortLayoutTasks()
{
	std::vector<IBuilderTask*> tasks;
	for (const auto& byType : buildTasks) {
		for (IBuilderTask* task : byType) {
			if ((task != nullptr) && task->IsLayoutOwned() && !task->IsDead()) {
				tasks.push_back(task);
			}
		}
	}
	for (IBuilderTask* task : tasks) {
		AbortTask(task);
	}
}

IUnitTask* CBuilderManager::DefaultMakeTask(CCircuitUnit* unit)
{
	if (experimentalBuild) {
		return nullptr;  // D-066: the script's sequence is the only source of work
	}
	IUnitTask* const before = lastEnqueued;
	IUnitTask* task = DefaultMakeTaskImpl(unit);
	// Fresh: this call created the task it returns. Not fresh: it returned a
	// task already in the queue, which belongs to whoever queued it.
	if ((task != nullptr) && (task == lastEnqueued) && (task != before)) {
		freshDefaults.push_back(task);
	}
	return task;
}

IUnitTask* CBuilderManager::DefaultMakeTaskImpl(CCircuitUnit* unit)
{
	const int frame = circuit->GetLastFrame();
	const AIFloat3& pos = unit->GetPos(frame);

	const CCircuitDef* cdef = unit->GetCircuitDef();
	constexpr float POWER_MOD = 1.5f;
	if ((cdef->GetPower() > THREAT_MIN)
        && !(circuit->GetCommanderController() && circuit->GetCommanderController()->Handles(unit))
		&& (circuit->GetMilitaryManager()->FindBCombatTarget(unit, pos, POWER_MOD, true) != nullptr))
	{
		return Enqueue(TaskB::Combat(POWER_MOD));
	}

	const auto it = costQueries.find(unit);
	std::shared_ptr<IPathQuery> query = (it == costQueries.end()) ? nullptr : it->second;
	if ((query != nullptr) && (query->GetState() != IPathQuery::State::READY)) {  // not ready
		return nullptr;
	}

	CPathFinder* pathfinder = circuit->GetPathfinder();
	std::shared_ptr<IPathQuery> q = pathfinder->CreateCostMapQuery(unit, circuit->GetThreatMap(),
			/*unit->IsAttrBase() ? circuit->GetSetupManager()->GetBasePos() : */pos, cdef->GetPower());
	costQueries[unit] = q;
	pathfinder->RunQuery(circuit->GetScheduler().get(), q);

	if (query == nullptr) {
		return Enqueue(TaskB::Wait(FRAMES_PER_SEC));  // 1st run
	}

	std::shared_ptr<CQueryCostMap> pQuery = std::static_pointer_cast<CQueryCostMap>(query);

	if (cdef->IsRoleComm() && (circuit->GetFactoryManager()->GetFactoryCount() > 0)) {  // hide commander?
		CEnemyManager* enemyMgr = circuit->GetEnemyManager();
		const CSetupManager::SCommInfo::SHide* hide = circuit->GetSetupManager()->GetHide(cdef);
		if (hide != nullptr) {
			if ((frame < hide->frame) || (GetWorkerCount() <= 2)) {
				return (hide->sqPeaceTaskRad < 0.f)
						? MakeBuilderTask(unit, pQuery.get())
						: MakeCommTask(unit, pQuery.get(), hide->sqPeaceTaskRad);
			}
			if (circuit->GetInflMap()->GetEnemyInflAt(pos) >= hide->threat) {
				dangerTime[unit] = frame;
			}
//			if ((enemyMgr->GetMobileThreat() / circuit->GetAllyTeam()->GetAliveSize() >= hide->threat)
			if ((dangerTime[unit] + dangerHysteresis >= frame)
				|| ((hide->isAir) && (enemyMgr->GetEnemyCost(ROLE_TYPE(AIR)) > 1.f)))
			{
				return MakeCommTask(unit, pQuery.get(), hide->sqDangerTaskRad);
			}
			return (hide->sqPeaceTaskRad < 0.f)
					? MakeBuilderTask(unit, pQuery.get())
					: MakeCommTask(unit, pQuery.get(), hide->sqPeaceTaskRad);
		}
	}

	return unit->IsAttrBase()
			? MakeEnergizerTask(unit, pQuery.get())
			: MakeBuilderTask(unit, pQuery.get());
}

IBuilderTask* CBuilderManager::MakeEnergizerTask(CCircuitUnit* unit, const CQueryCostMap* query)
{
	CThreatMap* threatMap = circuit->GetThreatMap();
	threatMap->SetThreatType(unit);
	const IBuilderTask* task = nullptr;
	const int frame = circuit->GetLastFrame();
	const AIFloat3& pos = unit->GetPos(frame);
//	CTerrainManager::CorrectPosition(pos);

	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	economyMgr->MakeEconomyTasks(pos, unit);
	// TODO: Add excess mechanics for lower difficulties, @see MakeBuilderTask

	CMetalManager* metalMgr = circuit->GetMetalManager();
	const CMetalData::Clusters& clusters = metalMgr->GetClusters();

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CInfluenceMap* inflMap = circuit->GetInflMap();
	CPathFinder* pathfinder = circuit->GetPathfinder();

	CCircuitDef* cdef = unit->GetCircuitDef();
	const float maxSpeed = cdef->GetSpeed() / pathfinder->GetSquareSize() * COST_BASE;
	const int buildDistance = std::max<int>(cdef->GetBuildDistance(), pathfinder->GetSquareSize());
	const float buildSqDistance = SQUARE(buildDistance);
	const AIFloat3& basePos = circuit->GetSetupManager()->GetBasePos();
	const float maxSqBaseDist = pos.SqDistance2D(basePos);
	float metric = std::numeric_limits<float>::max();

	constexpr std::array<std::pair<IBuilderTask::BuildType, float>, (int)IBuilderTask::BuildType::_SIZE_> prioTasks = {
		std::make_pair(IBuilderTask::BuildType::ENERGY, SQUARE(10000.f)),
		std::make_pair(IBuilderTask::BuildType::STORE, SQUARE(10000.f)),
		std::make_pair(IBuilderTask::BuildType::FACTORY, SQUARE(10000.f)),
		std::make_pair(IBuilderTask::BuildType::NANO, SQUARE(10000.f)),
		std::make_pair(IBuilderTask::BuildType::MEXUP, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::MEX, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::GEO, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::GEOUP, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::CONVERT, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::PYLON, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::RADAR, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::SONAR, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::BUNKER, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::BIG_GUN, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::DEFENCE, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::REPAIR, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::RECLAIM, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::RESURRECT, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::RECRUIT, SQUARE(2000.f)),
		std::make_pair(IBuilderTask::BuildType::TERRAFORM, SQUARE(2000.f)),
	};

	for (const std::pair<IBuilderTask::BuildType, float>& pair : prioTasks) {
		const float maxSqTaskDist = std::max(maxSqBaseDist, pair.second);
		for (const IBuilderTask* candidate : GetTasks(pair.first)) {
			if (!candidate->CanAssignTo(unit) || candidate->IsPorcBlocked(unit)) {
				continue;
			}

			// Check time-distance to target
			const AIFloat3& bp = candidate->GetPosition();
			AIFloat3 buildPos = geom::is_valid(bp) ? bp : pos;

			if (candidate->GetPriority() == IBuilderTask::Priority::NOW) {
				// Disregard safety
				if (!terrainMgr->CanReachAt(unit, buildPos, cdef->GetBuildDistance())) {  // ensure that path always exists
					continue;
				}

			} else {

				int index = metalMgr->FindNearestCluster(buildPos);
				const AIFloat3& testPos = (index < 0) ? buildPos : clusters[index].position;
				if ((pos.SqDistance2D(testPos) > pair.second)
					|| (basePos.SqDistance2D(testPos) > maxSqTaskDist)  // take task closer to base, related to con created out of base. TODO: use query->GetCostAt()?
					|| !terrainMgr->CanReachAt(unit, buildPos, cdef->GetBuildDistance())  // ensure that path always exists
					|| (inflMap->GetInfluenceAt(testPos) < -INFL_EPS))  // safety check
				{
					continue;
				}
			}

			float distCost;
			const float rawSqDist = pos.SqDistance2D(buildPos);
			const bool isClose = rawSqDist < buildSqDistance;
			if (isClose) {
				distCost = sqrtf(rawSqDist) / pathfinder->GetSquareSize() * COST_BASE * 0.5f;
			} else {
				distCost = query->GetCostAt(buildPos, buildDistance);
				if (distCost < 0.f) {  // path blocked by buildings or threat too high
					continue;
				}
			}

			distCost = std::max(distCost, COST_BASE);

			float weight = (static_cast<float>(candidate->GetPriority()) + 1.0f);
			weight = 1.0f / SQUARE(weight);
			bool valid = distCost * weight < metric;

			if (valid && !isClose) {
				CCircuitUnit* target = candidate->GetTarget();
				if (target != nullptr) {
					Unit* tu = target->GetUnit();
					const float maxHealth = tu->GetMaxHealth();
					const float health = tu->GetHealth() - maxHealth * 0.005f;
					const float healthSpeed = maxHealth * candidate->GetBuildPowerM() / candidate->GetCostM();
					valid = ((maxHealth - health) * 0.6f) * maxSpeed > healthSpeed * distCost;
				} else {
					valid = distCost < MAX_TRAVEL_SEC * maxSpeed;
				}
			}

			if (valid) {
				task = candidate;
				metric = distCost * weight;
			}
		}

		if (task != nullptr) {
			break;
		}
	}

	if ((task == nullptr) &&
		((unit->GetTask() == nullptr) || (unit->GetTask()->GetType() != IUnitTask::Type::BUILDER) || (static_cast<IBuilderTask*>(unit->GetTask())->GetBuildType() != IBuilderTask::BuildType::GUARD)))
	{
		CCircuitUnit* vip = circuit->GetFactoryManager()->GetClosestFactory(pos);
		if (vip != nullptr) {
			task = EnqueueB(TaskB::Guard(IBuilderTask::Priority::NORMAL, vip, true, FRAMES_PER_SEC * 10));
		} else {
			task = EnqueueB(TaskB::Patrol(IBuilderTask::Priority::LOW, pos, FRAMES_PER_SEC * 5));
		}
	}

	return const_cast<IBuilderTask*>(task);
}

// D-211: query mechanism, opt-in from role script. Modes do not impose an
// order: SEA chooses reclaim/flagship/resurrection/repair in its own policy.
// One feature snapshot per simulation second per AI avoids engine wrapper
// creation per sub. Feature selection is O(F * (1 + R)) in the worst case:
// eligible improving candidates query the existing R reclaim/rez task claims.
// Repair selection scans U friendly units. Reach tests run only for improving
// candidates or the current job. Cache holds values/IDs, never borrowed wrappers.
void CBuilderManager::RefreshRecoveryFeatures()
{
    const int frame = circuit->GetLastFrame();
    auto* clb = circuit->GetCallback();
    if (frame - recoveryFrame >= FRAMES_PER_SEC || frame < recoveryFrame) {
        recoveryFrame = frame;
        recoveryFeatures.clear(); // capacity retained across snapshots
        auto features = clb->GetFeatures();
        for (Feature* f : features) {
            FeatureDef* def = f->GetDef();
            const float metal = def->GetContainedResource(circuit->GetEconomyManager()->GetMetalRes()) * f->GetReclaimLeft();
            const int rezId = clb->Feature_ResurrectDef(f->GetFeatureId());
            CCircuitDef* rez = rezId > 0 ? circuit->GetCircuitDef(rezId) : nullptr;
            if (def->IsReclaimable() && metal > 0) {
                const bool ship = rez != nullptr && rez->IsMobile() && !rez->IsAbleToFly()
                    && rez->GetDef()->GetMinWaterDepth() > 0;
                recoveryFeatures.push_back({f->GetFeatureId(), f->GetPosition(), metal, ship, ship ? rez->GetCostM() : 0.f});
            }
            delete def;
        }
        utils::free_clear(features);
    }
}

// Owner 2026-12-14 (Rock Jungle, Syracusia): a submarine's recovery pick
// ignores surface weapons. The influence map (and the amph threat layer in
// shallow water) draws every enemy at its surface range, so a heatray that
// cannot hit a submerged hull kept rez subs off wrecks while torpedo-only
// ships drew nothing. Subs skip that gate here; the SEA script admits each
// pick with its anti-sub contact check (torpedoes/depth charges only).
static bool RecoveryReach(CTerrainManager* terrain, CCircuitUnit* unit, const AIFloat3& at, float reach)
{
    return unit->GetCircuitDef()->IsSubmarine() ? terrain->CanReachAt(unit, at, reach)
        : terrain->CanReachAtSafe2(unit, at, reach);
}

float CBuilderManager::GetRecoveryMetal(CCircuitUnit* worker, float radius)
{
    if (worker == nullptr || !std::isfinite(radius) || radius <= 0) return 0.f;
    RefreshRecoveryFeatures();
    circuit->GetThreatMap()->SetThreatType(worker);
    const auto& origin=worker->GetPos(circuit->GetLastFrame());
    float value=0;
    for (const auto& feature : recoveryFeatures) {
        if (!feature.resurrect || origin.SqDistance2D(feature.pos)>radius*radius) continue;
        if (RecoveryReach(circuit->GetTerrainManager(),worker,feature.pos,worker->GetCircuitDef()->GetBuildDistance()))
            value+=feature.metal;
    }
    return value;
}

bool CBuilderManager::SetRepairArea(IUnitTask* task, const AIFloat3& centre, float radius)
{
	auto* repair=dynamic_cast<CBRepairTask*>(task);
	if (repair == nullptr || repair->IsDead() || repair->GetManager()!=this
		|| !geom::is_valid(centre) || !std::isfinite(radius) || radius<=0.f) {
		return false;
	}
	repair->SetRepairArea(centre,radius);
	return true;
}

bool CBuilderManager::ReceiveResurrectionClaim(const char* message)
{
    constexpr const char* prefix = "barb-resurrection ";
    if (std::strncmp(message, prefix, std::strlen(prefix)) != 0) return false;
    // Host-local observation only, not permission to command an allied unit.
    // Bounded payload and live team/capability checks prevent stale ID reuse.
    if (std::strlen(message) > 256) return true;
    std::istringstream input(message + std::strlen(prefix));
    int unitId, count;
    if (!(input >> unitId >> count) || unitId < 0 || count < 0 || count > 5) return true;
    auto* callback = circuit->GetCallback();
    const int team = callback->Unit_Team(unitId);
    const auto* definition = circuit->GetCircuitDef(callback->Unit_GetDefId(unitId));
    if (!circuit->GetAllyTeam()->GetTeamIds().count(team) || definition == nullptr
        || !definition->IsAbleToResurrect()) return true;
    const int frame = circuit->GetLastFrame();
    for (auto entry = relayedResurrections.begin(); entry != relayedResurrections.end();) {
        if (entry->second.expires < frame) entry = relayedResurrections.erase(entry);
        else ++entry;
    }
    if (count == 0) { relayedResurrections.erase(unitId); return true; }
    float parameters[5]{};
    for (int index = 0; index < count; ++index) if (!(input >> parameters[index])) return true;
    ResurrectionClaim claim;
    if (claim.Decode(parameters, count, callback->Unit_Maximum()))
        relayedResurrections[unitId] = {claim, team, frame + 3 * FRAMES_PER_SEC};
    return true;
}

bool CBuilderManager::IsUnderEnemyShortPorc(const AIFloat3& pos) const
{
    if (rezPorcRange <= 0.f || !geom::is_valid(pos)) return false;
    // Ghosts count: an enemy structure stays in the enemy infos at its last
    // seen spot until that spot is seen empty (then it is hidden/dead).
    for (const auto& kv : circuit->GetEnemyInfos()) {
        const CEnemyInfo* enemy = kv.second;
        const CCircuitDef* edef = enemy->GetCircuitDef();
        if (edef == nullptr || edef->IsMobile() || enemy->IsHidden() || enemy->IsBeingBuilt()) continue;
        const float range = edef->GetMaxRange(CCircuitDef::RangeType::LAND);
        if (range <= 0.f || range > rezPorcRange) continue;
        if (pos.SqDistance2D(enemy->GetPos()) <= SQUARE(range + rezPorcMargin)) return true;
    }
    return false;
}

IBuilderTask* CBuilderManager::FindEnemyWallReclaim(CCircuitUnit* unit)
{
    if (unit == nullptr || rezWallRadius <= 0.f || rezWallDefs.empty()
        || !unit->GetCircuitDef()->IsAbleToReclaim()) return nullptr;
    const int frame = circuit->GetLastFrame();
    const AIFloat3 pos = unit->GetPos(frame);
    CThreatMap* threatMap = circuit->GetThreatMap();
    threatMap->SetThreatType(unit);
    CTerrainManager* terrain = circuit->GetTerrainManager();
    const float reach = unit->GetCircuitDef()->GetBuildDistance();
    // Nearest first; threat and porc checks before the reach test (a path query).
    std::vector<std::pair<float, CEnemyInfo*>> candidates;
    for (const auto& kv : circuit->GetEnemyInfos()) {
        CEnemyInfo* enemy = kv.second;
        CCircuitDef* edef = enemy->GetCircuitDef();
        if (edef == nullptr || enemy->IsHidden() || rezWallDefs.count(edef) == 0) continue;
        const float d = pos.SqDistance2D(enemy->GetPos());
        if (d > SQUARE(rezWallRadius)) continue;
        candidates.emplace_back(d, enemy);
    }
    std::sort(candidates.begin(), candidates.end(),
        [](const std::pair<float, CEnemyInfo*>& a, const std::pair<float, CEnemyInfo*>& b) {
            return a.first < b.first || (a.first == b.first && a.second->GetId() < b.second->GetId());
        });
    int pathTests = 0;
    for (const auto& c : candidates) {
        CEnemyInfo* enemy = c.second;
        AIFloat3 at = enemy->GetPos();
        CTerrainManager::CorrectPosition(at);
        if (threatMap->GetThreatAt(at) > THREAT_MIN) continue;
        if (++pathTests > 6) break;  // bound porc scans and path queries per call
        if (IsUnderEnemyShortPorc(at)) continue;
        // Already claimed by a reclaim task: join it.
        for (IBuilderTask* t : GetTasks(IBuilderTask::BuildType::RECLAIM)) {
            CBReclaimTask* rt = static_cast<CBReclaimTask*>(t);
            if (!rt->IsDead() && rt->GetEnemyWallId() == enemy->GetId()) return rt;
        }
        if (!terrain->CanReachAtSafe2(unit, at, reach)) continue;
        IBuilderTask* task = Enqueue(TaskB::Reclaim(IBuilderTask::Priority::HIGH, at, enemy->GetCost(),
                                                    FRAMES_PER_SEC * 120, 8.f, false));
        if (task == nullptr) return nullptr;
        static_cast<CBReclaimTask*>(task)->SetEnemyWall(enemy->GetId());
        circuit->LOG("REZ: %s(%i) offers enemy wall %s(%i) at (%.0f, %.0f)",
                unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(),
                enemy->GetCircuitDef()->GetDef()->GetName(), enemy->GetId(), at.x, at.z);
        return task;
    }
    return nullptr;
}

// Wrecks other friendly resurrection workers hold now (FindRecoveryTask, FindSalvageTask).
void CBuilderManager::CollectAlliedResurrections(CCircuitUnit* unit, std::unordered_set<int>& features,
                                                 std::vector<ResurrectionClaim>& areas)
{
    auto* clb = circuit->GetCallback();
    const int frame = circuit->GetLastFrame();
    for (Unit* friendly : clb->GetFriendlyUnits()) {
        const int id = friendly->GetUnitId();
        if (id == unit->GetId()) continue;
        const CCircuitDef* definition = circuit->GetCircuitDef(clb->Unit_GetDefId(id));
        if (definition == nullptr || !definition->IsAbleToResurrect()) continue;
        ResurrectionClaim claim;
        COOAICallback* ownerCallback = nullptr;
        const int team = clb->Unit_Team(id);
        // Recoil restricts command queues to the requesting AI's own team.
        // Same-DLL allies can read through their owning callback on this
        // simulation thread. Human/remote/different-DLL allies use the
        // optional host LuaUI relay, with short-lived observations.
        for (auto* ally : circuit->GetGameAttribute()->GetCircuits()) {
            if (ally->GetTeamId() == team && ally->GetAllyTeamId() == circuit->GetAllyTeamId()) {
                ownerCallback = ally->GetCallback(); break;
            }
        }
        if (ownerCallback != nullptr) {
            if (!ownerCallback->Unit_ResurrectionClaim(id, frame, claim)) continue;
        } else {
            const auto observation = relayedResurrections.find(id);
            if (observation == relayedResurrections.end() || observation->second.team != team
                || observation->second.expires < frame) continue;
            claim = observation->second.claim;
        }
        if (claim.featureId >= 0) features.insert(claim.featureId);
        else areas.push_back(claim);
    }
}

IBuilderTask* CBuilderManager::FindRecoveryTask(CCircuitUnit* unit, int mode, float radius, const CCircuitDef* preferred,
        int groupLimit, bool highestValue, float combatClearance)
{
    if (unit == nullptr || !unit->GetCircuitDef()->IsAbleToResurrect()
        || !std::isfinite(radius) || radius <= 0 || mode < 0 || mode > 2
        || groupLimit < 1 || !std::isfinite(combatClearance) || combatClearance < 0) return nullptr;
    IUnitTask* current = unit->GetTask();
    if (current != nullptr && (current->GetType() == IUnitTask::Type::PLAYER
        || current->GetType() == IUnitTask::Type::RETREAT || current->IsEnemyReclaim())) return nullptr;
    const int frame = circuit->GetLastFrame();
    const AIFloat3 pos = unit->GetPos(frame);
    const float reach = unit->GetCircuitDef()->GetBuildDistance();
    auto* terrain = circuit->GetTerrainManager();
    circuit->GetThreatMap()->SetThreatType(unit);
    auto* clb = circuit->GetCallback();
    IBuilderTask* old = (current != nullptr && current->GetType() == IUnitTask::Type::BUILDER)
        ? static_cast<IBuilderTask*>(current) : nullptr;
    const auto type = mode == 0 ? IBuilderTask::BuildType::RECLAIM
        : mode == 1 ? IBuilderTask::BuildType::REPAIR : IBuilderTask::BuildType::RESURRECT;
    float best = radius * radius;
    if (mode == 1) {
        CAllyUnit* selected = nullptr;
        // Callback wrapper storage is borrowed for this loop only. Reuse the
        // existing repair task for a target; never abort another worker's job.
        for (Unit* candidate : clb->GetFriendlyUnits()) {
            const int id = candidate->GetUnitId();
            CCircuitDef* def = circuit->GetCircuitDef(clb->Unit_GetDefId(id));
            if (id == unit->GetId() || def == nullptr || !def->IsMobile() || def->IsAbleToFly()
                || def->GetDef()->GetMinWaterDepth() <= 0 || (preferred != nullptr && def != preferred)
                || candidate->IsBeingBuilt() || candidate->GetHealth() >= candidate->GetMaxHealth() * .995f) continue;
            CAllyUnit* ally = circuit->GetFriendlyUnit(candidate);
            if (ally == nullptr || IsReclaimUnit(ally)) continue;
            const AIFloat3 at = candidate->GetPos();
            const float distance = pos.SqDistance2D(at);
            // Opt-in rear repair: use current legal sensor contacts, not global
            // omniscient state. Safe reach also rejects weapon coverage farther
            // away than this script-selected combat buffer. Never cache safety.
            if (combatClearance > 0.f && !clb->GetEnemyUnitIdsIn(at, combatClearance).empty()) continue;
            const bool continuing = old != nullptr && old->GetBuildType() == type
                && static_cast<CBRepairTask*>(old)->GetTargetId() == id;
            if (distance > radius * radius || (!continuing && distance > best)
                || !RecoveryReach(terrain, unit, at, reach)) continue;
            // A still-valid selected repair is sticky within its priority.
            if (old != nullptr && old->GetBuildType() == type
                && static_cast<CBRepairTask*>(old)->GetTargetId() == id) return old;
            best = distance;
            selected = ally;
        }
        if (selected == nullptr) return nullptr;
        IBuilderTask* task = GetRepairTask(selected->GetId());
        if (task == nullptr) {
            task = new CBRepairTask(this, IBuilderTask::Priority::HIGH, selected, FRAMES_PER_SEC * 300);
            ActivateTask(task);
            lastEnqueued = task;
            TaskAdded(task);
        }
        return task;
    }
    RefreshRecoveryFeatures();
    // Observe every friendly resurrection-capable worker, including human
    // allies and different AI binaries. Local task claims alone cannot see
    // them. Read once per selection, never once per wreck; no stale cross-frame
    // claims survive STOP, death, transfer or a changed target. Existing reclaim
    // tasks also pass this admission check on each SEA recovery update.
    std::unordered_set<int> alliedResurrectionFeatures;
    std::vector<ResurrectionClaim> alliedResurrectionAreas;
    if (mode == 0) CollectAlliedResurrections(unit, alliedResurrectionFeatures, alliedResurrectionAreas);
    const SRecoveryFeature* selected = nullptr;
    IBuilderTask* selectedTask = nullptr;
    float bestVesselMetal = -1.f;
    for (const auto& f : recoveryFeatures) {
        // Expected O(1) for active feature claims. Unresolved area orders are
        // uncommon and become direct feature commands on the engine update.
        if (mode == 0 && (alliedResurrectionFeatures.count(f.id) != 0
            || std::any_of(alliedResurrectionAreas.begin(), alliedResurrectionAreas.end(),
                [&](const ResurrectionClaim& claim) { return claim.Contains(f.id, f.pos.x, f.pos.z); }))) continue;
        if (mode == 2 && (!f.resurrect || clb->Feature_ResurrectDef(f.id) <= 0)) continue;
        const float distance = pos.SqDistance2D(f.pos);
        const bool continuing = old != nullptr && old->GetBuildType() == type
            && old->GetPosition().SqDistance2D(f.pos) < 64.f;
        const bool valuePriority = mode == 2 && highestValue;
        if (distance > radius * radius || (!continuing && (valuePriority
            ? (f.vesselMetal < bestVesselMetal || (f.vesselMetal == bestVesselMetal && distance > best))
            : distance > best))) continue;
        // Don't fight a different reclaim/resurrection order over one wreck.
        IBuilderTask* reclaim = GetReclaimFeatureTask(f.pos, 8.f);
        IBuilderTask* resurrect = GetResurrectTask(f.pos, 8.f);
        IBuilderTask* matching = mode == 0 ? reclaim : resurrect;
        IBuilderTask* conflicting = mode == 0 ? resurrect : reclaim;
        // Shared native task owns the wreck and completion for the entire
        // group. Default limit one preserves legacy exclusive claims. Only
        // recovery-controlled tasks may be joined; never steal another policy.
        if (conflicting != nullptr && (conflicting != old || conflicting->GetAssignees().size() > 1)) continue;
        if (matching != nullptr && matching != old
            && (groupLimit == 1 || !matching->recoveryControlled || matching->IsDead()
                || matching->GetAssignees().size() >= static_cast<size_t>(groupLimit))) continue;
        if (!RecoveryReach(terrain, unit, f.pos, reach)) continue;
        {   // Owner 2026-11-15: rez bot keep-out (no-op for other units)
            CEconomyManager* economyMgr = circuit->GetEconomyManager();
            if (economyMgr->IsPorcGuarded(unit) && ((economyMgr->EnemyPorcClearance(unit, f.pos) < 0.f)
                || economyMgr->IsPorcPathBlocked(unit, pos, f.pos))) continue;
        }
        if (continuing) {
            old->recoveryControlled = true; // re-adopt a restored native task after load
            return old;
        }
        best = distance;
        bestVesselMetal = f.vesselMetal;
        selected = &f;
        selectedTask = matching;
    }
    if (selected == nullptr) return nullptr;
    // Guard the admission invariant as this selector evolves; this is one
    // final membership check, not a second engine scan or a new command.
    if (mode == 0 && (alliedResurrectionFeatures.count(selected->id) != 0
        || std::any_of(alliedResurrectionAreas.begin(), alliedResurrectionAreas.end(),
            [&](const ResurrectionClaim& claim) { return claim.Contains(selected->id, selected->pos.x, selected->pos.z); }))) {
        circuit->LOG("[INVARIANT] INV-183 recovery selected allied resurrection feature=%i", selected->id);
        return nullptr;
    }
    if (selectedTask != nullptr) return selectedTask;
    IBuilderTask* task = mode == 0
        ? Enqueue(TaskB::Reclaim(IBuilderTask::Priority::HIGH, selected->pos, selected->metal, FRAMES_PER_SEC * 300, 8.f))
        : Enqueue(TaskB::Resurrect(IBuilderTask::Priority::HIGH, selected->pos, selected->metal, FRAMES_PER_SEC * 300, 8.f));
    task->recoveryControlled = true;
    return task;
}

// Owner 2026-12-16: "These commander intercept and brush guard defends battlegroups leave a lot
// of metal. Let's have a special battlegroup of rezbots follow after them reclaiming or rezzing all
// the metal" (script systems/combat/defend_salvage.as). The crew keeps out of every known enemy
// weapon's true reach: the complement of the 98% firing rule (a hull fires from 98% of its true
// range, so anything inside 100% of it can be hit).
void CBuilderManager::RefreshSalvageThreats()
{
    const int frame = circuit->GetLastFrame();
    if ((frame - salvageThreatFrame < FRAMES_PER_SEC) && (frame >= salvageThreatFrame)) return;
    salvageThreatFrame = frame;
    salvageThreats.clear();
    const auto* area = circuit->GetTerrainManager()->GetAreaData();
    for (const auto& kv : circuit->GetEnemyManager()->GetEnemyUnits()) {
        const CEnemyUnit* e = kv.second;
        if (e == nullptr) continue;
        CCircuitDef* edef = e->GetCircuitDef();
        if (edef == nullptr || edef->IsAbleToFly() || !edef->HasSurfToLand()) continue;
        const auto& g = e->GetData();
        if (g.losStatus & (SEnemyData::DEAD | SEnemyData::DYING | SEnemyData::NEUTRAL | SEnemyData::HIDDEN)) continue;
        if (edef->IsMobile()) {
            if (!g.IsInLOS() && !g.IsInRadar()) continue;
        } else if (e->IsIgnore() && !edef->IsIgnore()) continue;
        if (e->IsBeingBuilt()) continue;
        AIFloat3 p = e->GetPos();
        if (!std::isfinite(p.x) || !std::isfinite(p.z)) continue;
        const float range = edef->GetMaxRange(CCircuitDef::RangeType::LAND);
        if (!(range > 0.f) || range > 1800.f) continue;  // LRPCs and super weapons: as the rez keep-out
        if (p.y == 0.f) p.y = area->GetElevationAt(p.x, p.z);  // a ghost with no height read
        salvageThreats.push_back({p, edef, range});
    }
}

float CBuilderManager::SalvageReach(const SSalvageThreat& threat, const AIFloat3& to) const
{
    CRangedWorld* world = circuit->GetMilitaryManager()->GetRangedWorld().get();
    const auto& caps = world->CapabilitiesFor(threat.def);
    // The longest ground-capable weapon, else the longest (BattleSquads GroundWeapon).
    const CRangedWorld::Weapon* best = nullptr;
    const CRangedWorld::Weapon* any = nullptr;
    const int land = circuit->GetLandCategory();
    for (const auto& w : caps.weapons) {
        if (w.range <= 0.f || w.fake) continue;
        if (any == nullptr || w.range > any->range) any = &w;
        if ((w.category & land) != 0 && (best == nullptr || w.range > best->range)) best = &w;
    }
    if (best == nullptr) best = any;
    if (best == nullptr) return threat.range;
    AIFloat3 at = to;
    at.y = circuit->GetTerrainManager()->GetAreaData()->GetElevationAt(at.x, at.z);
    return std::max(threat.range * .5f, world->Range(*best, threat.pos, at));
}

float CBuilderManager::SalvageClearance(CCircuitUnit* unit, const AIFloat3& pos, float reachMargin)
{
    float best = std::numeric_limits<float>::infinity();
    if (unit == nullptr || !std::isfinite(pos.x) || !std::isfinite(pos.z)) return best;
    if (!std::isfinite(reachMargin)) reachMargin = 0.f;
    best = circuit->GetEconomyManager()->EnemyPorcClearance(unit, pos);
    RefreshSalvageThreats();
    for (const SSalvageThreat& t : salvageThreats) {
        const float d = std::sqrt(t.pos.SqDistance2D(pos));
        // Cheap reject: no cannon reaches 1.6 x its flat range downhill.
        if (d - (t.range * 1.6f + reachMargin) >= best) continue;
        best = std::min(best, d - (SalvageReach(t, pos) + reachMargin));
    }
    return best;
}

IBuilderTask* CBuilderManager::FindSalvageTask(CCircuitUnit* unit, const AIFloat3& centre, float radius,
        float rezMinMetal, float reachMargin, int mode, int timeoutSeconds)
{
    if (unit == nullptr || unit->IsDead() || !unit->GetCircuitDef()->IsAbleToResurrect()
        || !std::isfinite(radius) || radius <= 0.f || !std::isfinite(centre.x) || !std::isfinite(centre.z)
        || mode < 0 || mode > 2) return nullptr;
    if (!std::isfinite(reachMargin)) reachMargin = 0.f;
    if (!std::isfinite(rezMinMetal)) rezMinMetal = 0.f;
    IUnitTask* current = unit->GetTask();
    if (current != nullptr && (current->GetType() == IUnitTask::Type::PLAYER
        || current->GetType() == IUnitTask::Type::RETREAT)) return nullptr;
    const int frame = circuit->GetLastFrame();
    const AIFloat3 pos = unit->GetPos(frame);
    auto* clb = circuit->GetCallback();
    CEconomyManager* economyMgr = circuit->GetEconomyManager();
    RefreshRecoveryFeatures();
    RefreshSalvageThreats();
    // The threats that can reach into the circle at all (T' << T): O(T).
    std::vector<const SSalvageThreat*> nearby;
    for (const SSalvageThreat& t : salvageThreats) {
        const float r = radius + t.range * 1.6f + reachMargin;
        if (t.pos.SqDistance2D(centre) < r * r) nearby.push_back(&t);
    }
    std::unordered_set<int> alliedFeatures;
    std::vector<ResurrectionClaim> alliedAreas;
    CollectAlliedResurrections(unit, alliedFeatures, alliedAreas);
    struct SPick { const SRecoveryFeature* f; float score; float value; bool rez; };
    std::vector<SPick> picks;
    for (const auto& f : recoveryFeatures) {
        if (f.pos.SqDistance2D(centre) > radius * radius) continue;
        if (alliedFeatures.count(f.id) != 0 || std::any_of(alliedAreas.begin(), alliedAreas.end(),
            [&](const ResurrectionClaim& claim) { return claim.Contains(f.id, f.pos.x, f.pos.z); })) continue;
        if (GetReclaimFeatureTask(f.pos, 8.f) != nullptr || GetResurrectTask(f.pos, 8.f) != nullptr) continue;
        float rezCost = 0.f;
        if (mode >= 1) {
            const int rezId = clb->Feature_ResurrectDef(f.id);
            CCircuitDef* rez = rezId > 0 ? circuit->GetCircuitDef(rezId) : nullptr;
            if (rez != nullptr) rezCost = rez->GetCostM();
        }
        // Inside short enemy porc reach a wreck is reclaimed (ResurrectTask's own rule), never left half-raised.
        const bool rez = mode >= 1 && rezCost >= rezMinMetal && rezCost > 0.f && !IsUnderEnemyShortPorc(f.pos);
        if (mode == 2 && !rez) continue;
        const float value = rez ? rezCost : f.metal;
        if (!(value > 0.f)) continue;
        bool reached = false;
        for (const SSalvageThreat* t : nearby) {
            const float d = std::sqrt(t->pos.SqDistance2D(f.pos));
            if (d >= t->range * 1.6f + reachMargin) continue;
            if (d < SalvageReach(*t, f.pos) + reachMargin) { reached = true; break; }
        }
        if (reached) continue;
        picks.push_back({&f, value / (std::sqrt(pos.SqDistance2D(f.pos)) + 300.f), value, rez});
    }
    if (picks.empty()) return nullptr;
    std::sort(picks.begin(), picks.end(), [](const SPick& a, const SPick& b) {
        return a.score > b.score || (a.score == b.score && a.f->id < b.f->id);
    });
    // Path and keep-out tests on the best few only (each walks the keep list or the path cache).
    auto* terrain = circuit->GetTerrainManager();
    const float reach = unit->GetCircuitDef()->GetBuildDistance();
    const SPick* chosen = nullptr;
    int tested = 0;
    for (const SPick& p : picks) {
        if (++tested > 8) break;
        if (economyMgr->IsPorcPickBlocked(unit, pos, p.f->pos)) continue;
        if (!RecoveryReach(terrain, unit, p.f->pos, reach)) continue;
        chosen = &p;
        break;
    }
    if (chosen == nullptr) return nullptr;
    const int timeout = FRAMES_PER_SEC * std::max(10, timeoutSeconds);
    IBuilderTask* task = chosen->rez
        ? Enqueue(TaskB::Resurrect(IBuilderTask::Priority::HIGH, chosen->f->pos, chosen->value, timeout, 8.f))
        : Enqueue(TaskB::Reclaim(IBuilderTask::Priority::HIGH, chosen->f->pos, chosen->f->metal, timeout, 8.f));
    if (task == nullptr) return nullptr;
    task->recoveryControlled = true;
    return task;
}

// Owner 2026-12-17: "when rezbots of an AI number 3 or more, give them more bulk rez & reclaim orders
// IE the same order given to 3-10 at once and with an emphasis that we never have an idle rezbot for
// more than 2 seconds" (script systems/construction/rez_bulk.as gathers the idle bots). One area order
// on the richest safe wreck cluster; the engine walks each bot wreck to wreck inside the circle, so a
// bot does not stop to ask between wrecks. Same safety as FindSalvageTask: the rez keep-out, every
// known armed enemy's true reach + reachMargin (the circle shrinks to the centre's clearance), the
// short-porc reclaim rule and allied resurrection claims.
IBuilderTask* CBuilderManager::FindBulkRecoveryTask(CCircuitUnit* unit, const AIFloat3& centreIn, float searchRadius,
        float area, float rezMinMetal, float reachMargin, int mode, int timeoutSeconds, int groupLimit, int pool)
{
    if (unit == nullptr || unit->IsDead() || !unit->GetCircuitDef()->IsAbleToResurrect()
        || !std::isfinite(centreIn.x) || !std::isfinite(centreIn.z) || !std::isfinite(searchRadius) || searchRadius <= 0.f || !std::isfinite(area) || area < 8.f
        || mode < 0 || mode > 2 || groupLimit < 1) return nullptr;
    if (!std::isfinite(reachMargin)) reachMargin = 0.f;
    if (!std::isfinite(rezMinMetal)) rezMinMetal = 0.f;
    IUnitTask* current = unit->GetTask();
    if (current != nullptr && (current->GetType() == IUnitTask::Type::PLAYER
        || current->GetType() == IUnitTask::Type::RETREAT)) return nullptr;
    const int frame = circuit->GetLastFrame();
    const AIFloat3 pos = unit->GetPos(frame);
    auto* clb = circuit->GetCallback();
    auto* terrain = circuit->GetTerrainManager();
    CEconomyManager* economyMgr = circuit->GetEconomyManager();
    const float reach = unit->GetCircuitDef()->GetBuildDistance();
    // The general pool searches round the bot; a crew round its own centre.
    const AIFloat3 centre = pool == 0 ? pos : centreIn;

    // 1. Join: a live order of the same pool that still has a worker and room: the general pool within
    // 4 x area of the bot, a crew within searchRadius of its centre. The map holds task pointers only
    // for membership tests against live tasks (never dereferenced from the map); entries no longer
    // live are dropped here. O(tasks).
    {
        std::unordered_map<IBuilderTask*, SBulkOrder> live;
        IBuilderTask* join = nullptr;
        const float joinRadius = pool == 0 ? std::min(searchRadius, 4.f * area) : searchRadius;
        float best = joinRadius * joinRadius;
        for (auto type : {IBuilderTask::BuildType::RESURRECT, IBuilderTask::BuildType::RECLAIM}) {
            for (IBuilderTask* t : GetTasks(type)) {
                auto it = bulkTasks.find(t);
                if (it == bulkTasks.end()) continue;
                const SBulkOrder& order = live.emplace(t, std::move(it->second)).first->second;
                if (order.pool != pool) continue;
                // Its part done (the engine found nothing more for it in the circle): not sent back.
                if (order.given.count(unit->GetId()) != 0 && current != t) continue;
                if (mode == 2 && type == IBuilderTask::BuildType::RECLAIM) continue;
                if (t->IsDead() || !t->recoveryControlled) continue;
                const size_t n = t->GetAssignees().size();
                if (n == 0 || n >= static_cast<size_t>(groupLimit)) continue;
                const float d2 = (pool == 0 ? pos : centre).SqDistance2D(t->GetPosition());
                if (d2 >= best) continue;
                if (SalvageClearance(unit, t->GetPosition(), reachMargin) < 0.f) continue;
                if (economyMgr->IsPorcPickBlocked(unit, pos, t->GetPosition())) continue;
                if (!RecoveryReach(terrain, unit, t->GetPosition(), reach)) continue;
                best = d2;
                join = t;
            }
        }
        bulkTasks.swap(live);
        if (join != nullptr) {
            bulkTasks[join].given.insert(unit->GetId());
            return join;
        }
    }

    // 2. A new order on the richest cluster.
    RefreshRecoveryFeatures();
    RefreshSalvageThreats();
    std::vector<const SSalvageThreat*> nearby;
    for (const SSalvageThreat& t : salvageThreats) {
        const float r = searchRadius + t.range * 1.6f + reachMargin;
        if (t.pos.SqDistance2D(centre) < r * r) nearby.push_back(&t);
    }
    std::unordered_set<int> alliedFeatures;
    std::vector<ResurrectionClaim> alliedAreas;
    CollectAlliedResurrections(unit, alliedFeatures, alliedAreas);
    struct SPick { const SRecoveryFeature* f; float dist; float value; bool rez; float score; };
    std::vector<SPick> picks;
    for (const auto& f : recoveryFeatures) {
        if (f.pos.SqDistance2D(centre) > searchRadius * searchRadius) continue;
        const float d2 = f.pos.SqDistance2D(pos);
        if (alliedFeatures.count(f.id) != 0 || std::any_of(alliedAreas.begin(), alliedAreas.end(),
            [&](const ResurrectionClaim& claim) { return claim.Contains(f.id, f.pos.x, f.pos.z); })) continue;
        // Area orders count: a wreck inside any live order's circle is taken.
        if (GetReclaimFeatureTask(f.pos, 8.f) != nullptr || GetResurrectTask(f.pos, 8.f) != nullptr) continue;
        float rezCost = 0.f;
        if (mode >= 1) {
            const int rezId = clb->Feature_ResurrectDef(f.id);
            CCircuitDef* rez = rezId > 0 ? circuit->GetCircuitDef(rezId) : nullptr;
            if (rez != nullptr) rezCost = rez->GetCostM();
        }
        const bool rez = mode >= 1 && rezCost >= rezMinMetal && rezCost > 0.f && !IsUnderEnemyShortPorc(f.pos);
        if (mode == 2 && !rez) continue;
        const float value = rez ? rezCost : f.metal;
        if (!(value > 0.f)) continue;
        bool reached = false;
        for (const SSalvageThreat* t : nearby) {
            const float d = std::sqrt(t->pos.SqDistance2D(f.pos));
            if (d >= t->range * 1.6f + reachMargin) continue;
            if (d < SalvageReach(*t, f.pos) + reachMargin) { reached = true; break; }
        }
        if (reached) continue;
        const float dist = std::sqrt(d2);
        picks.push_back({&f, dist, value, rez, value / (dist + 300.f)});
    }
    if (picks.empty()) return nullptr;
    auto byScore = [](const SPick& a, const SPick& b) {
        return a.score > b.score || (a.score == b.score && a.f->id < b.f->id);
    };
    std::sort(picks.begin(), picks.end(), byScore);
    if (picks.size() > 256) picks.resize(256);
    // Cluster value round the 32 best single wrecks: a resurrect circle counts the wrecks it will
    // raise, a reclaim circle every wreck in it.
    const size_t heads = std::min<size_t>(picks.size(), 32);
    std::vector<SPick> centres(picks.begin(), picks.begin() + heads);
    for (SPick& c : centres) {
        float sum = 0.f;
        for (const SPick& p : picks) {
            if ((c.rez && !p.rez) || p.f->pos.SqDistance2D(c.f->pos) > area * area) continue;
            sum += p.value;
        }
        c.value = sum;
        c.score = sum / (c.dist + 300.f);
    }
    std::sort(centres.begin(), centres.end(), byScore);
    int tested = 0;
    for (const SPick& c : centres) {
        if (++tested > 8) break;
        if (economyMgr->IsPorcPickBlocked(unit, pos, c.f->pos)) continue;
        if (!RecoveryReach(terrain, unit, c.f->pos, reach)) continue;
        const float clearance = SalvageClearance(unit, c.f->pos, reachMargin);
        const float r = std::max(8.f, std::min(area, std::isfinite(clearance) ? clearance : area));
        const int timeout = FRAMES_PER_SEC * std::max(10, timeoutSeconds);
        IBuilderTask* task = c.rez
            ? Enqueue(TaskB::Resurrect(IBuilderTask::Priority::HIGH, c.f->pos, c.value, timeout, r))
            : Enqueue(TaskB::Reclaim(IBuilderTask::Priority::HIGH, c.f->pos, c.value, timeout, r));
        if (task == nullptr) return nullptr;
        task->recoveryControlled = true;
        SBulkOrder& order = bulkTasks[task];
        order.pool = pool;
        order.given.insert(unit->GetId());
        return task;
    }
    return nullptr;
}

// Owner 2026-12-06: TECH rez bot sweep (map metal, then trees). One snapshot of
// every visible feature at most every 3 s per AI, read through the raw C
// callback (ids, def id, position, reclaim left; def resources cached per def),
// so no wrapper objects are made per feature. O(F) per refresh.
void CBuilderManager::RefreshSweepFeatures()
{
	const int frame = circuit->GetLastFrame();
	if ((frame - sweepFrame < FRAMES_PER_SEC * 3) && (frame >= sweepFrame)) {
		return;
	}
	sweepFrame = frame;
	sweepFeatures.clear();
	COOAICallback* clb = circuit->GetCallback();
	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	const int metalId = economyMgr->GetMetalRes()->GetResourceId();
	const int energyId = economyMgr->GetEnergyRes()->GetResourceId();
	clb->GetFeatureIds(sweepIds);
	for (int id : sweepIds) {
		const int defId = clb->Feature_GetDefId(id);
		if (defId < 0) {
			continue;
		}
		auto it = sweepDefs.find(defId);
		if (it == sweepDefs.end()) {
			SSweepDef def;
			def.reclaimable = clb->FeatureDef_IsReclaimable(defId);
			def.metal = clb->FeatureDef_GetContainedResource(defId, metalId);
			def.energy = clb->FeatureDef_GetContainedResource(defId, energyId);
			it = sweepDefs.emplace(defId, def).first;
		}
		const SSweepDef& def = it->second;
		if (!def.reclaimable || ((def.metal <= 0.f) && (def.energy <= 0.f))) {
			continue;
		}
		const float left = clb->Feature_GetReclaimLeft(id);
		AIFloat3 pos = clb->Feature_GetPosition(id);
		CTerrainManager::CorrectPosition(pos);  // impulsed flying feature
		sweepFeatures.push_back({id, pos, def.metal * left, def.energy * left});
	}
}

float CBuilderManager::GetSweepValue(const AIFloat3& pos, float radius, bool energy)
{
	if (!std::isfinite(radius) || (radius <= 0.f)) {
		return 0.f;
	}
	RefreshSweepFeatures();
	CThreatMap* threatMap = circuit->GetThreatMap();
	const float sqRadius = SQUARE(radius);
	float value = 0.f;
	for (const SSweepFeature& f : sweepFeatures) {
		const float v = energy ? f.energy : f.metal;
		if ((v <= 0.f) || (pos.SqDistance2D(f.pos) > sqRadius)) {
			continue;
		}
		if (threatMap->GetThreatAt(f.pos) > THREAT_MIN) {
			continue;
		}
		value += v;
	}
	return value;
}

IBuilderTask* CBuilderManager::FindSweepTask(CCircuitUnit* unit, const AIFloat3& centre, float radius,
		float metalArea, float energyArea, float minMetal, float minEnergy)
{
	if ((unit == nullptr) || !unit->GetCircuitDef()->IsAbleToReclaim()
		|| !std::isfinite(radius) || (radius <= 0.f) || !geom::is_valid(centre))
	{
		return nullptr;
	}
	const int frame = circuit->GetLastFrame();
	IUnitTask* current = unit->GetTask();
	if ((current != nullptr) && ((current->GetType() == IUnitTask::Type::PLAYER)
		|| (current->GetType() == IUnitTask::Type::RETREAT) || current->IsEnemyReclaim()))
	{
		return nullptr;
	}
	auto site = sweepSites.find(unit->GetId());
	// Still on a rez-only feature circle (a sweep, or native map metal): keep it.
	if ((current != nullptr) && (current->GetType() == IUnitTask::Type::BUILDER)) {
		IBuilderTask* cur = static_cast<IBuilderTask*>(current);
		if ((cur->GetBuildType() == IBuilderTask::BuildType::RECLAIM) && !cur->IsDead()
			&& (cur->GetTarget() == nullptr) && static_cast<CBReclaimTask*>(cur)->IsRezOnly())
		{
			return cur;
		}
	}
	// The circle it was given is gone already: a quick end means the engine
	// found nothing there it could take (or it is unsafe): skip it for 2 min.
	if (site != sweepSites.end()) {
		if (frame - site->second.frame < FRAMES_PER_SEC * 6) {
			sweepBlocked.push_back({site->second.pos, site->second.area, frame + FRAMES_PER_SEC * 120});
			circuit->LOG("REZ: sweep %s(%i) circle at (%.0f, %.0f) ended after %i s: skipped 2 min",
					unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), site->second.pos.x, site->second.pos.z,
					(frame - site->second.frame) / FRAMES_PER_SEC);
		}
		sweepSites.erase(site);
	}
	sweepBlocked.erase(std::remove_if(sweepBlocked.begin(), sweepBlocked.end(),
		[frame](const SSweepBlock& b) { return b.until < frame; }), sweepBlocked.end());

	RefreshSweepFeatures();
	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CThreatMap* threatMap = circuit->GetThreatMap();
	threatMap->SetThreatType(unit);
	const AIFloat3 pos = unit->GetPos(frame);
	const float reach = unit->GetCircuitDef()->GetBuildDistance();
	const bool porcGuarded = economyMgr->IsPorcGuarded(unit);
	const bool submarine = unit->GetCircuitDef()->IsSubmarine();  // see RecoveryReach
	const float sqRadius = SQUARE(radius);
	int nIn[3] = {0, 0, 0}, nBlocked = 0, nCovered = 0, nThreat = 0, nPorc = 0, nPath = 0;

	for (int phase = 1; phase <= 2; ++phase) {
		const bool energy = (phase == 2);
		if (energy ? economyMgr->IsEnergyFull() : economyMgr->IsMetalFull()) {
			continue;  // area reclaim takes it regardless of storage: nothing wasted
		}
		const float minValue = energy ? minEnergy : minMetal;
		const float area = std::max(16.f, energy ? energyArea : metalArea);
		// Nearest first; the threat and porc tests before the path test.
		std::vector<std::pair<float, const SSweepFeature*>> candidates;
		for (const SSweepFeature& f : sweepFeatures) {
			if ((energy ? f.energy : f.metal) < minValue) {
				continue;
			}
			if (centre.SqDistance2D(f.pos) > sqRadius) {
				continue;
			}
			candidates.emplace_back(pos.SqDistance2D(f.pos), &f);
		}
		nIn[phase] = (int)candidates.size();
		std::sort(candidates.begin(), candidates.end(),
			[](const std::pair<float, const SSweepFeature*>& a, const std::pair<float, const SSweepFeature*>& b) {
				return (a.first < b.first) || ((a.first == b.first) && (a.second->id < b.second->id));
			});
		int pathTests = 0;
		for (const auto& c : candidates) {
			const SSweepFeature& f = *c.second;
			bool blocked = false;
			for (const SSweepBlock& b : sweepBlocked) {
				if (b.pos.SqDistance2D(f.pos) <= SQUARE(b.area)) {
					blocked = true;
					break;
				}
			}
			if (blocked) {
				++nBlocked;
				continue;
			}
			// Another rez bot's circle covers it: that bot sweeps it.
			if (GetReclaimFeatureTask(f.pos, 8.f) != nullptr) {
				++nCovered;
				continue;
			}
			if (!submarine && threatMap->GetThreatAt(f.pos) > THREAT_MIN) {
				++nThreat;
				continue;
			}
			if (porcGuarded && ((economyMgr->EnemyPorcClearance(unit, f.pos) < area)
				|| economyMgr->IsPorcPathBlocked(unit, pos, f.pos)))
			{
				++nPorc;
				continue;  // the whole circle stays outside the keep-out
			}
			if (++pathTests > 12) {
				break;  // bound path queries per ask; nearer ones come next time
			}
			if (!RecoveryReach(terrainMgr, unit, f.pos, reach)) {
				++nPath;
				continue;
			}
			const float value = energy ? f.energy : f.metal;
			IBuilderTask* task = Enqueue(TaskB::Reclaim(IBuilderTask::Priority::HIGH, f.pos, energy ? 0.f : value,
														FRAMES_PER_SEC * 120, area, !energy));
			if (task == nullptr) {
				return nullptr;
			}
			static_cast<CBReclaimTask*>(task)->SetRezOnly(true);
			sweepSites[unit->GetId()] = {f.pos, area, frame};
			sweepPhase = phase;
			circuit->LOG("REZ: sweep %s(%i) %s %.0f at (%.0f, %.0f) r=%.0f dist=%.0f",
					unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), energy ? "energy" : "metal",
					value, f.pos.x, f.pos.z, area, sqrtf(c.first));
			return task;
		}
	}
	if (frame >= sweepNoneLogAt) {  // one diagnostic line per 30 s per AI
		sweepNoneLogAt = frame + FRAMES_PER_SEC * 30;
		circuit->LOG("REZ: sweep none for %s(%i): features %i in radius %.0f metal %i energy %i; blocked %i covered %i threat %i porc %i path %i; full M%i E%i",
				unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), (int)sweepFeatures.size(), radius, nIn[1], nIn[2],
				nBlocked, nCovered, nThreat, nPorc, nPath, (int)economyMgr->IsMetalFull(), (int)economyMgr->IsEnergyFull());
	}
	return nullptr;
}

IBuilderTask* CBuilderManager::EnqueueRepairFor(CAllyUnit* target, int timeout, CCircuitUnit* commander)
{
    if (target == nullptr) return nullptr;
    IBuilderTask* task = GetRepairTask(target->GetId());
    if (task == nullptr) {
        // Same construction as FindRecoveryTask's repair branch.
        task = new CBRepairTask(this, IBuilderTask::Priority::HIGH, target, timeout);
        ActivateTask(task);
        lastEnqueued = task;
        TaskAdded(task);
    }
    if (commander != nullptr) {
        if (auto* repair = dynamic_cast<CBRepairTask*>(task)) repair->InviteCommander(commander->GetId());
    }
    return task;
}

IBuilderTask* CBuilderManager::MakeCommTask(CCircuitUnit* unit, const CQueryCostMap* query, float sqMaxBaseRange)
{
	CThreatMap* threatMap = circuit->GetThreatMap();
	threatMap->SetThreatType(unit);
	const IBuilderTask* task = nullptr;
	const int frame = circuit->GetLastFrame();
	const AIFloat3& pos = unit->GetPos(frame);
//	CTerrainManager::CorrectPosition(pos);

	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	task = economyMgr->CheckMobileAssistRequired(pos, unit);
	if (task != nullptr) {
		return const_cast<IBuilderTask*>(task);
	}

	economyMgr->MakeEconomyTasks(pos, unit);
	const bool isNotReady = !economyMgr->IsExcessed();

	CMetalManager* metalMgr = circuit->GetMetalManager();
	const CMetalData::Clusters& clusters = metalMgr->GetClusters();

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CInfluenceMap* inflMap = circuit->GetInflMap();
	CPathFinder* pathfinder = circuit->GetPathfinder();

	CCircuitDef* cdef = unit->GetCircuitDef();
	const float maxSpeed = cdef->GetSpeed() / pathfinder->GetSquareSize() * COST_BASE;
	const int buildDistance = std::max<int>(cdef->GetBuildDistance(), pathfinder->GetSquareSize());
	const float buildSqDistance = SQUARE(buildDistance);
	const AIFloat3& basePos = circuit->GetSetupManager()->GetBasePos();
	float metric = std::numeric_limits<float>::max();

	// Help early economy by weights
	const float toBaseDist = pos.distance2D(circuit->GetSetupManager()->GetBasePos());
	const float toCenterDist = pos.distance2D(terrainMgr->GetTerrainCenter());  // circuit->GetEnemyManager()->GetEnemyPos()
	const float baseDivEnemy = toBaseDist / toCenterDist;
	const float enemyDivBase = 1.f / baseDivEnemy;
	const float energyDivMetal = economyMgr->GetAvgEnergyIncome() * economyMgr->GetEcoEM() / economyMgr->GetAvgMetalIncome();
	const float metalDivEnergy = 1.f / energyDivMetal;
	std::array<float, (int)IBuilderTask::BuildType::_SIZE_> taskWeights;
	taskWeights.fill(1.f);
	taskWeights[(int)IBuilderTask::BuildType::ENERGY]  = baseDivEnemy * energyDivMetal * 8.f;
	taskWeights[(int)IBuilderTask::BuildType::DEFENCE] = (inflMap->GetEnemyInflAt(pos) < INFL_EPS) ? enemyDivBase : (baseDivEnemy * 2.f);
	taskWeights[(int)IBuilderTask::BuildType::RADAR]   = enemyDivBase;
	taskWeights[(int)IBuilderTask::BuildType::SONAR]   = enemyDivBase;
	taskWeights[(int)IBuilderTask::BuildType::MEX]     = baseDivEnemy * metalDivEnergy;

	for (const std::set<IBuilderTask*>& tasks : buildTasks) {
		for (const IBuilderTask* candidate : tasks) {
			if (!candidate->CanAssignTo(unit) || candidate->IsPorcBlocked(unit)
				|| (isNotReady
					&& (candidate->GetBuildDef() != nullptr)
					&& (candidate->GetPriority() != IBuilderTask::Priority::NOW)))
			{
				continue;
			}

			// Check time-distance to target
			const AIFloat3& bp = candidate->GetPosition();
			AIFloat3 buildPos = geom::is_valid(bp) ? bp : pos;

			if (candidate->GetPriority() == IBuilderTask::Priority::NOW) {
				// Disregard safety
				if (!terrainMgr->CanReachAt(unit, buildPos, cdef->GetBuildDistance())) {  // ensure that path always exists
					continue;
				}

			} else {

				int index = metalMgr->FindNearestCluster(buildPos);
				const AIFloat3& testPos = (index < 0) ? buildPos : clusters[index].position;
				if ((basePos.SqDistance2D(testPos) > sqMaxBaseRange)
					|| !terrainMgr->CanReachAt(unit, buildPos, cdef->GetBuildDistance())  // ensure that path always exists
					|| (inflMap->GetInfluenceAt(testPos) < -INFL_EPS))  // safety check
				{
					continue;
				}
				/*
				 * Essence of MakeCommDangerTask
				 */
//				if ((basePos.SqDistance2D(buildPos) > sqMaxBaseRange)
//					|| !terrainMgr->CanReachAtSafe(unit, buildPos, cdef->GetBuildDistance())  // ensure that path always exists
//					|| (inflMap->GetEnemyInflAt(buildPos) > INFL_EPS))  // safety check
//				{
//					continue;
//				}
			}

			float distCost;
			const float rawSqDist = pos.SqDistance2D(buildPos);
			const bool isClose = rawSqDist < buildSqDistance;
			if (isClose) {
				distCost = sqrtf(rawSqDist) / pathfinder->GetSquareSize() * COST_BASE * 0.5f;
			} else {
				distCost = query->GetCostAt(buildPos, buildDistance);
				if (distCost < 0.f) {  // path blocked by buildings or threat too high
					continue;
				}
			}

			distCost = std::max(distCost, COST_BASE);

			float weight = (static_cast<float>(candidate->GetPriority()) + 1.0f);
			weight = 1.0f / SQUARE(weight) * taskWeights[(int)candidate->GetBuildType()];
			bool valid = distCost * weight < metric;

			if (valid && !isClose) {
				CCircuitUnit* target = candidate->GetTarget();
				if (target != nullptr) {
					Unit* tu = target->GetUnit();
					const float maxHealth = tu->GetMaxHealth();
					const float health = tu->GetHealth() - maxHealth * 0.005f;
					const float healthSpeed = maxHealth * candidate->GetBuildPowerM() / candidate->GetCostM();
					valid = ((maxHealth - health) * 0.6f) * maxSpeed > healthSpeed * distCost;
				} else {
					valid = distCost < MAX_TRAVEL_SEC * maxSpeed;
				}
			}

			if (valid) {
				task = candidate;
				metric = distCost * weight;
			}
		}
	}

	if ((task == nullptr) &&
		((unit->GetTask() == nullptr) || (unit->GetTask()->GetType() != IUnitTask::Type::BUILDER) || (static_cast<IBuilderTask*>(unit->GetTask())->GetBuildType() != IBuilderTask::BuildType::GUARD)))
	{
		CCircuitUnit* vip = circuit->GetFactoryManager()->GetClosestFactory(pos);
		if (vip != nullptr) {
			task = EnqueueB(TaskB::Guard(IBuilderTask::Priority::NORMAL, vip, true, FRAMES_PER_SEC * 60));
		} else {
			task = EnqueueB(TaskB::Patrol(IBuilderTask::Priority::LOW, pos, FRAMES_PER_SEC * 5));
		}
	}

	return const_cast<IBuilderTask*>(task);
}

IBuilderTask* CBuilderManager::MakeBuilderTask(CCircuitUnit* unit, const CQueryCostMap* query)
{
	CThreatMap* threatMap = circuit->GetThreatMap();
	threatMap->SetThreatType(unit);
	const IBuilderTask* task = nullptr;
	const int frame = circuit->GetLastFrame();
	const AIFloat3& pos = unit->GetPos(frame);
//	CTerrainManager::CorrectPosition(pos);

	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	task = economyMgr->CheckMobileAssistRequired(pos, unit);
	if (task != nullptr) {
		return const_cast<IBuilderTask*>(task);
	}
	// Owner rule: enemy dragon's teeth are one more rez bot job of equal rank
	// with wrecks (resurrect or reclaim). The nearest safe wall is offered as a
	// HIGH task - the same priority as wreck tasks - and the pick below chooses
	// among all of them by threat-aware path cost.
	if (unit->GetCircuitDef()->IsAbleToResurrect()) {
		FindEnemyWallReclaim(unit);
		// Owner 2026-11-20: the nearest safe wreck or map metal (rock) is offered
		// the same way, as a HIGH task, every time a rez bot looks for work.
		// Before, the offer came only from the end of MakeEconomyTasks (cut off
		// by any mex/energy task first) and from the idle fallback below, which
		// runs only while metal is in excess - so early rez bots got none.
		economyMgr->UpdateReclaimTasks(pos, unit, true);
	}

	// FIXME: MakeEconomyTasks doesn't check CanAssignTo() and may create task irrelevant for unit
	/*task = */economyMgr->MakeEconomyTasks(pos, unit);
//	if (task != nullptr) {
//		return const_cast<IBuilderTask*>(task);
//	}

	const bool isStalling = economyMgr->IsMetalEmpty() &&
							(economyMgr->GetAvgMetalIncome() * 1.2f < economyMgr->GetMetalPull()) &&
							(metalPull > economyMgr->GetPullMtoS() * circuit->GetFactoryManager()->GetMetalPull());
	const bool isNotReady = !economyMgr->IsExcessed() || isStalling/* || economyMgr->IsEnergyStalling()*/;

	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	CInfluenceMap* inflMap = circuit->GetInflMap();
	CPathFinder* pathfinder = circuit->GetPathfinder();

	CCircuitDef* cdef = unit->GetCircuitDef();
	const float maxThreat = threatMap->GetUnitPower(unit);
	std::function<bool (const AIFloat3&)> checkThreat;
	if (cdef->IsAbleToFly()) {
		checkThreat = [threatMap, maxThreat](const AIFloat3& pos) {
			return threatMap->GetThreatAt(pos) > maxThreat;
		};
	} else {
		checkThreat = [threatMap, maxThreat](const AIFloat3& pos) {
			return threatMap->GetThreatAt(pos) > maxThreat || threatMap->GetBuilderThreatAt(pos) > maxThreat;
		};
	}
	const float maxSpeed = cdef->GetSpeed() / pathfinder->GetSquareSize() * COST_BASE;
	const int buildDistance = std::max<int>(cdef->GetBuildDistance(), pathfinder->GetSquareSize());
	const float buildSqDistance = SQUARE(buildDistance);
	float metric = std::numeric_limits<float>::max();
	for (const std::set<IBuilderTask*>& tasks : buildTasks) {
		for (const IBuilderTask* candidate : tasks) {
			if (!candidate->CanAssignTo(unit) || candidate->IsPorcBlocked(unit)
				|| (isNotReady
					&& (candidate->GetPriority() != IBuilderTask::Priority::NOW)
					&& (candidate->GetBuildDef() != nullptr)
					&& !economyMgr->IsIgnoreStallingPull(candidate)))
			{
				continue;
			}

			// Check time-distance to target
			const AIFloat3& bp = candidate->GetPosition();
			AIFloat3 buildPos = geom::is_valid(bp) ? bp : pos;

			if (candidate->GetPriority() == IBuilderTask::Priority::NOW) {
				// Disregard safety
				if (!terrainMgr->CanReachAt(unit, buildPos, cdef->GetBuildDistance())) {  // ensure that path always exists
					continue;
				}

			} else {

				CCircuitDef* buildDef = candidate->GetBuildDef();
				const float buildThreat = (buildDef != nullptr) ? buildDef->GetPower() : 0.f;
				if (!terrainMgr->CanReachAt(unit, buildPos, cdef->GetBuildDistance())  // ensure that path always exists
					|| ((buildThreat < THREAT_MIN) && checkThreat(buildPos) && (inflMap->GetInfluenceAt(buildPos) < -INFL_EPS)))  // safety check
				{
					continue;
				}
			}

			float distCost;
			const float rawSqDist = pos.SqDistance2D(buildPos);  // TODO: add target's radius to rawSqDist
			const bool isClose = rawSqDist < buildSqDistance;
			if (rawSqDist < buildSqDistance) {
				distCost = sqrtf(rawSqDist) / pathfinder->GetSquareSize() * COST_BASE * 0.5f;
			} else {
				distCost = query->GetCostAt(buildPos, buildDistance);
				if (distCost < 0.f) {  // path blocked by buildings or threat too high
					continue;
				}
			}

			distCost = std::max(distCost, COST_BASE);

			float weight = (static_cast<float>(candidate->GetPriority()) + 1.0f);
			weight = 1.0f / SQUARE(weight);
			bool valid = distCost * weight < metric;

			if (valid && !isClose) {
				CCircuitUnit* target = candidate->GetTarget();
				if (target != nullptr) {
					// BA: float time_to_build = targetDef->GetBuildTime() / workerDef->GetBuildSpeed();
					Unit* tu = target->GetUnit();
					const float maxHealth = tu->GetMaxHealth();
					const float health = tu->GetHealth() - maxHealth * 0.005f;
					const float healthSpeed = maxHealth * candidate->GetBuildPowerM() / candidate->GetCostM();
					valid = ((maxHealth - health) * 0.6f) * maxSpeed > healthSpeed * distCost;
				} else {
					// valid = distCost < MAX_TRAVEL_SEC * maxSpeed;  // NOTE: distCost was too high in sectors occupied by structure
				}
			}

			if (valid) {
				task = candidate;
				metric = distCost * weight;
			}
		}
	}

	if (task == nullptr) {
		if ((unit->GetTask() != idleTask) || isNotReady) {
			// Owner 2026-11-20: an idle rez bot with nothing near looks map-wide
			// for a safe wreck or map metal even while metal is not in excess.
			if ((unit->GetTask() == idleTask) && cdef->IsAbleToResurrect()) {
				IBuilderTask* wide = economyMgr->UpdateReclaimTasks(pos, unit, false);
				if ((wide != nullptr) && wide->CanAssignTo(unit)) {
					return wide;
				}
			}
			return nullptr;  // current task is in danger or unreachable
		}
		task = CreateBuilderTask(pos, unit);
	}

	return const_cast<IBuilderTask*>(task);
}

IBuilderTask* CBuilderManager::CreateBuilderTask(const AIFloat3& position, CCircuitUnit* unit)
{
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	if (terrainMgr->IsZoneAlly(position)) {
		return EnqueueB(TaskB::Patrol(IBuilderTask::Priority::LOW, position, FRAMES_PER_SEC * 10));
	}

	CEconomyManager* ecoMgr = circuit->GetEconomyManager();
	IBuilderTask* task = ecoMgr->UpdateEnergyTasks(position, unit);
	if (task != nullptr) {
		return task;
	}
	task = ecoMgr->UpdateReclaimTasks(position, unit, false);
//	if (task != nullptr) {
//		return task;
//	}

	// FIXME: Eco rules. It should never get here
	CMilitaryManager* militaryMgr = circuit->GetMilitaryManager();
	const float energyIncome = ecoMgr->GetAvgEnergyIncome() * ecoMgr->GetEcoFactor();
	const float metalIncome = std::min(ecoMgr->GetAvgMetalIncome() * ecoMgr->GetEcoFactor(), energyIncome);
	if ((metalIncome >= super.minIncome) && (energyIncome * ecoMgr->GetEcoEM() >= super.minIncome)) {
		CCircuitDef* buildDef = militaryMgr->GetBigGunDef();
		if ((buildDef != nullptr) && (buildDef->GetCostM() < super.maxTime * metalIncome)
			&& ((buildDef->GetWeaponDef() == nullptr) || (energyIncome > buildDef->GetWeaponDef()->GetCostE() * 2)))
		{
			const std::set<IBuilderTask*>& tasks = GetTasks(IBuilderTask::BuildType::BIG_GUN);
			if (tasks.empty()) {
				if (buildDef->IsAvailable(circuit->GetLastFrame())
					&& militaryMgr->IsNeedBigGun(buildDef)
					&& unit->GetCircuitDef()->CanBuild(buildDef))
				{
					AIFloat3 pos = militaryMgr->GetBigGunPos(buildDef);
					return Enqueue(TaskB::Common(IBuilderTask::BuildType::BIG_GUN,
								   IBuilderTask::Priority::NORMAL, buildDef, pos));
				}
			} else if (unit->GetCircuitDef()->CanBuild(buildDef)) {
				return *tasks.begin();
			}
		}
	}

	CCircuitUnit* vip = unit->GetCircuitDef()->IsAbleToAssist()
			? circuit->GetFactoryManager()->GetClosestFactory(position)
			: militaryMgr->GetClosestLeader({IFighterTask::FightType::ATTACK, IFighterTask::FightType::DEFEND}, position);
	if (vip != nullptr) {
		return EnqueueB(TaskB::Guard(IBuilderTask::Priority::NORMAL, vip, true, FRAMES_PER_SEC * 60));
	}

	CSetupManager* setupMgr = circuit->GetSetupManager();
	if (setupMgr->GetCommander() != nullptr) {
		return EnqueueB(TaskB::Guard(IBuilderTask::Priority::LOW, setupMgr->GetCommander(), true, FRAMES_PER_SEC * 20));
	}
	return EnqueueB(TaskB::Patrol(IBuilderTask::Priority::LOW, position, FRAMES_PER_SEC * 20));
}

void CBuilderManager::AddBuildList(CCircuitUnit* unit, int hiddenDefs)
{
	CCircuitDef* cDef = unit->GetCircuitDef();
	if (cDef->GetCount() - hiddenDefs > 1) {
		return;
	}

	const std::unordered_set<CCircuitDef::Id>& buildOptions = cDef->GetBuildOptions();
	std::set<CCircuitDef*> buildDefs;
	for (CCircuitDef::Id build : buildOptions) {
		CCircuitDef* cdef = circuit->GetCircuitDef(build);
		if (cdef->GetBuildCount() == 0) {
			buildDefs.insert(cdef);
		}
		cdef->IncBuild();
	}

	if (!buildDefs.empty()) {
		circuit->GetEconomyManager()->AddEconomyDefs(buildDefs);
		circuit->GetMilitaryManager()->AddSensorDefs(buildDefs);
	}
}

void CBuilderManager::RemoveBuildList(CCircuitUnit* unit, int hiddenDefs)
{
	CCircuitDef* cDef = unit->GetCircuitDef();
	if (cDef->GetCount() - hiddenDefs > 1) {
		return;
	}

	const std::unordered_set<CCircuitDef::Id>& buildOptions = cDef->GetBuildOptions();
	std::set<CCircuitDef*> buildDefs;
	for (CCircuitDef::Id build : buildOptions) {
		CCircuitDef* cdef = circuit->GetCircuitDef(build);
		cdef->DecBuild();
		if (cdef->GetBuildCount() == 0) {
			buildDefs.insert(cdef);
		}
	}

	if (!buildDefs.empty()) {  // throws exception on set::erase otherwise
		circuit->GetEconomyManager()->RemoveEconomyDefs(buildDefs);
		circuit->GetMilitaryManager()->RemoveSensorDefs(buildDefs);
	}
}

void CBuilderManager::Watchdog()
{
	ZoneScopedN(__PRETTY_FUNCTION__);

	const int frame = circuit->GetLastFrame();
    const bool legacyDue = frame >= nextLegacyWatchdog;
    if (legacyDue) nextLegacyWatchdog = frame + 60 * FRAMES_PER_SEC;
    if (!recoverConstruction && !legacyDue) return;
    if (recoverConstruction && experimentalBuild) {
        // Recovery of old queued chains after load/role adoption. These exact
        // task kinds are refused by FindQueuedTask: counting one forever can
        // block a layout prerequisite (played: 4 nanos + one timeout=0 ghost).
        // Do not cancel a frame or detach productive owners. Enqueue/pin is
        // atomic within a callback, so no new layout order is half-pinned here.
        std::vector<IBuilderTask*> abandoned;
        for (const auto& byType : buildTasks) for (auto* task : byType) {
            if (!task->IsDead() && IsLayoutEconomy(task->GetBuildType()) && !task->IsLayoutOwned()
                && !task->GetTarget() && task->GetAssignees().empty()) abandoned.push_back(task);
        }
        for (auto* task : abandoned) {
            circuit->LOG("BUILD_RECOVERY: team=%d action=discard-unowned-chain def=%s",circuit->GetTeamId(),task->GetBuildDef()->GetDef()->GetName());
            AbortTask(task);
        }
    }
    // Opt-in fixture diagnostics: a queued task can block a script prerequisite
    // even without a worker owning it. No callbacks/logging in normal games.
    static const bool traceConstruction = std::getenv("CIRCUIT_BUILD_TRACE") != nullptr;
    if (recoverConstruction && legacyDue && traceConstruction) {
        for (const auto& byType : buildTasks) for (const auto* task : byType) {
            if (task->IsDead() || task->GetTarget() || !task->GetBuildDef()) continue;
            const auto& p = task->GetPosition();
            circuit->LOG("BUILD_QUEUE: def=%s kind=%d owners=%u touched=%d timeout=%d layout=%d slot=%d power=%.2f pos=%.0f,%.0f",
                task->GetBuildDef()->GetDef()->GetName(), int(task->GetBuildType()), unsigned(task->GetAssignees().size()),
                task->GetLastTouched(), task->GetTimeout(), int(task->IsLayoutOwned()), task->GetReservationId(),
                task->GetBuildPowerM(), p.x, p.z);
            for (auto* owner : task->GetAssignees()) circuit->LOG("BUILD_QUEUE: owner=%d current=%d matches=%d commands=%d",
                owner->GetId(), int(owner->GetTask() != nullptr ? owner->GetTask()->GetType() : IUnitTask::Type::NIL), int(owner->GetTask()==task), int(circuit->GetCallback()->Unit_HasCommands(owner->GetId())));
            for (auto* worker : workers) if (worker->GetCircuitDef()->CanBuild(task->GetBuildDef())) {
                circuit->LOG("BUILD_QUEUE: candidate=%d can=%d reachable=%d", worker->GetId(), int(task->CanAssignTo(worker)),
                    int(!geom::is_valid(p) || circuit->GetTerrainManager()->CanReachAtSafe(worker,p,worker->GetCircuitDef()->GetBuildDistance())));
            }
        }
    }
	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	Resource* metalRes = economyMgr->GetMetalRes();
	// somehow workers get stuck
	for (CCircuitUnit* worker : workers) {
        IUnitTask* current = worker->GetTask();
        if (recoverConstruction && current == idleTask) {
            const bool listed = idleTask->GetAssignees().count(worker) != 0;
            if (legacyDue && traceConstruction) circuit->LOG("BUILD_IDLE: team=%d worker=%d listed=%d taskFrame=%d state=%d commands=%d",
                circuit->GetTeamId(),worker->GetId(),int(listed),worker->GetTaskFrame(),int(worker->GetTaskState()),
                int(circuit->GetCallback()->Unit_HasCommands(worker->GetId())));
            if (!listed) {
                // Restore the exact idle owner's scheduling membership. This
                // does not choose a build or interrupt a command; without it
                // the normal idle slice can never ask this worker for a job.
                circuit->LOG("BUILD_RECOVERY: team=%d builder=%d action=restore-idle-membership",circuit->GetTeamId(),worker->GetId());
                idleTask->AssignTo(worker);
            }
        }
        if (recoverConstruction && current && current->GetType() == IUnitTask::Type::BUILDER) {
            auto* build = static_cast<IBuilderTask*>(current);
            if (build->GetBuildDef() && build->GetBuildType() < IBuilderTask::BuildType::REPAIR) {
                build->RecoverConstruction(worker, std::max(5, constructionRetrySeconds) * FRAMES_PER_SEC,
                    std::max(constructionRetrySeconds + 5, constructionReleaseSeconds) * FRAMES_PER_SEC);
                continue; // one recovery owner; no random radial move from legacy watchdog
            }
        }
        if (!legacyDue) continue;
		if (CCircuitUnit::ETaskState::EXECUTE != worker->GetTaskState()) {  // FIXME: Doesn't deal with Reclaim and Resurrect of Features
			continue;
		}
		IUnitTask* task = worker->GetTask();
		if (task == nullptr) {  // 2026-10-22: no handler or expired task: skip
			continue;
		}
		bool isLost = !circuit->GetCallback()->Unit_HasCommands(worker->GetId());
		if (!isLost && (task->GetType() == IUnitTask::Type::BUILDER)) {
			IBuilderTask* taskB = static_cast<IBuilderTask*>(task);
			Unit* u = worker->GetUnit();
			if (u->GetVel().SqLength2D() < 1e-3f) {  // FIXME: turn in-place may produce false-positive
				if ((taskB->GetBuildType() == IBuilderTask::BuildType::RECLAIM) && (taskB->GetTarget() != nullptr)) {
					const AIFloat3& pos = worker->GetPos(circuit->GetLastFrame());
					const float objRadius = taskB->GetTarget()->GetCircuitDef()->GetRadius();
					isLost = taskB->GetPosition().SqDistance2D(pos) > SQUARE(worker->GetCircuitDef()->GetBuildDistance() + objRadius);
				} else if (!worker->IsWaiting() && (taskB->GetBuildDef() != nullptr) && (u->GetResourceUse(metalRes) < 1e-3f)) {
					const AIFloat3& pos = worker->GetPos(circuit->GetLastFrame());
					const float objRadius = taskB->GetBuildDef()->GetRadius();
					isLost = taskB->GetPosition().SqDistance2D(pos) > SQUARE(worker->GetCircuitDef()->GetBuildDistance() + objRadius);
				}
			}
		}
		if (isLost) {
			if (experimentalBuild) {
				// D-066 diagnostics: a builder standing still with no resource
				// use outside its range - or with its command queue empty.
				const AIFloat3& wpos = worker->GetPos(circuit->GetLastFrame());
				const IBuilderTask* taskB = (task->GetType() == IUnitTask::Type::BUILDER) ? static_cast<const IBuilderTask*>(task) : nullptr;
				const AIFloat3 tpos = (taskB != nullptr) ? taskB->GetPosition() : AIFloat3(-RgtVector);
				circuit->LOG("EXP: watchdog: %s(%i) lost on %s at (%.0f, %.0f), site (%.0f, %.0f), dist %.0f, reach %.0f, commands %s, waiting %s",
						worker->GetCircuitDef()->GetDef()->GetName(), worker->GetId(),
						((taskB != nullptr) && (taskB->GetBuildDef() != nullptr)) ? taskB->GetBuildDef()->GetDef()->GetName() : "task",
						wpos.x, wpos.z, tpos.x, tpos.z, std::sqrt(wpos.SqDistance2D(tpos)),
						worker->GetCircuitDef()->GetBuildDistance() + (((taskB != nullptr) && (taskB->GetBuildDef() != nullptr)) ? taskB->GetBuildDef()->GetRadius() : 0.f),
						circuit->GetCallback()->Unit_HasCommands(worker->GetId()) ? "yes" : "no", worker->IsWaiting() ? "yes" : "no");
			}
			task->OnUnitMoveFailed(worker);
		}
	}

	if (!legacyDue) return;

	// find unfinished abandoned buildings
	float maxCost = MAX_BUILD_SEC * std::min(economyMgr->GetAvgMetalIncome(), buildPower) * economyMgr->GetEcoFactor();
	// TODO: Include special units
	for (auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if (!unit->GetCircuitDef()->IsMobile()
			&& (unfinishedUnits.find(unit) == unfinishedUnits.end())
			&& (repairUnits.find(unit->GetId()) == repairUnits.end())
			&& !IsReclaimUnit(unit))
		{
			Unit* u = unit->GetUnit();
			if (!unit->IsFinished()) {  // u->IsBeingBuilt()
				float maxHealth = u->GetMaxHealth();
				float buildPercent = (maxHealth - u->GetHealth()) / maxHealth;
				CCircuitDef* cdef = unit->GetCircuitDef();
				// D-290: a reclaim-protected frame (TECH: energy storage) is finished, never torn down
				if ((cdef->GetBuildTime() * buildPercent < maxCost) || cdef->IsMex() || (*cdef == *terraDef)
					|| IsReclaimProtected(cdef))
				{
					Enqueue(TaskB::Repair(IBuilderTask::Priority::NORMAL, unit));
				} else {
					Enqueue(TaskB::Reclaim(IBuilderTask::Priority::NORMAL, unit));
				}
//			} else if (u->GetHealth() < u->GetMaxHealth()) {
//				Enqueue(TaskB::Repair(IBuilderTask::Priority::NORMAL, unit));
			}
		}
	}
}

void CBuilderManager::UpdateAreaUsers()
{
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	buildAreas.clear();
	for (auto mtId : workerMobileTypes) {
		for (auto& area : terrainMgr->GetMobileTypeById(mtId)->area) {
			buildAreas[&area] = std::map<CCircuitDef*, int>();
		}
	}
	buildAreas[nullptr] = std::map<CCircuitDef*, int>();  // air

	for (auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;
		if (workerDefs.find(unit->GetCircuitDef()) != workerDefs.end()) {
			++buildAreas[unit->GetArea()][unit->GetCircuitDef()];
		}
	}

	std::set<IBuilderTask*> removeTasks;
	for (auto& tasks : buildTasks) {
		for (IBuilderTask* task : tasks) {
			CCircuitDef* cdef = task->GetBuildDef();
			if ((cdef != nullptr) && (task->GetTarget() == nullptr) && !IsBuilderInArea(cdef, task->GetPosition())) {
				// Played (All That Simmers 12-17): a geo vent beside lava lies in no
				// 128-elmo area, so every vent order was aborted here at the next
				// area update, ~10 s after it was given, its builder left idle.
				// A vent one of its own builders reaches on the fine 16-elmo walk
				// test (as EnqueueGeo checked) is kept. Geo tasks with builders
				// only: a few per AI per area update.
				if (cdef->GetDef()->IsNeedGeo() && KeepsGeoBuilder(task)) {
					continue;
				}
				if (cdef->GetDef()->IsNeedGeo() && !task->GetAssignees().empty()) {  // an order a builder held
					circuit->LOG("[GeoDrop] area abort site=%.0f,%.0f builders=%i", task->GetPosition().x, task->GetPosition().z,
							int(task->GetAssignees().size()));
				}
				removeTasks.insert(task);
			}
		}
	}
	for (IBuilderTask* task : removeTasks) {
		AbortTask(task);
	}
}

void CBuilderManager::Load(std::istream& is)
{
	/*
	 * Restore data
	 */
	circuit->GetTerrainManager()->LoadLayout(is);  // before the tasks: they hold reservation ids (CR-003)
	for (size_t i = 0; i < buildTasks.size(); ++i) {
		uint32_t size;
		utils::binary_read(is, size);
#ifdef DEBUG_SAVELOAD
		circuit->LOG("%s | buildType=%i | size=%i", __PRETTY_FUNCTION__, i, size);
#endif
		for (unsigned j = 0; j < size; ++j) {
			IBuilderTask* task = nullptr;
			bool isGeneric = false;
			utils::binary_read(is, isGeneric);
			if (isGeneric) {
				task = new CBGenericTask(this, IBuilderTask::BuildType(i));
			} else switch (IBuilderTask::BuildType(i)) {
				case IBuilderTask::BuildType::FACTORY: {
					task = new CBFactoryTask(this);
				} break;
				case IBuilderTask::BuildType::NANO: {
					task = new CBNanoTask(this);
				} break;
				case IBuilderTask::BuildType::STORE: {
					task = new CBStoreTask(this);
				} break;
				case IBuilderTask::BuildType::PYLON: {
					task = new CBPylonTask(this);
				} break;
				case IBuilderTask::BuildType::ENERGY: {
					task = new CBEnergyTask(this);
				} break;
				case IBuilderTask::BuildType::GEO: {
					task = new CBGeoTask(this);
				} break;
//				case IBuilderTask::BuildType::GEOUP: {
//				} break;
				case IBuilderTask::BuildType::DEFENCE: {
					task = new CBDefenceTask(this);
				} break;
				case IBuilderTask::BuildType::BUNKER: {
					task = new CBBunkerTask(this);
				} break;
				case IBuilderTask::BuildType::BIG_GUN: {
					task = new CBBigGunTask(this);
				} break;
				case IBuilderTask::BuildType::RADAR: {
					task = new CBRadarTask(this);
				} break;
				case IBuilderTask::BuildType::SONAR: {
					task = new CBSonarTask(this);
				} break;
				case IBuilderTask::BuildType::CONVERT: {
					task = new CBConvertTask(this);
				} break;
				case IBuilderTask::BuildType::MEX: {
					task = new CBMexTask(this);
				} break;
				case IBuilderTask::BuildType::MEXUP: {
					task = new CBMexUpTask(this);
				} break;
				case IBuilderTask::BuildType::REPAIR: {
					task = new CBRepairTask(this);
				} break;
				case IBuilderTask::BuildType::RECLAIM: {
					task = new CBReclaimTask(this);
				} break;
				case IBuilderTask::BuildType::RESURRECT: {
					task = new CBResurrectTask(this);
				} break;
				case IBuilderTask::BuildType::TERRAFORM: {
					task = new CBTerraformTask(this);
				} break;
				default: break;
			}
			if (task != nullptr) {
				bool isValid = is >> *task;
				if (circuit->GetEconomyManager()->IsMetalConverter(task->GetBuildDef())
					&& task->GetBuildType() < IBuilderTask::BuildType::REPAIR) isValid = false;
				buildTasks[i].insert(task);
				buildTasksCount++;
				updateTasks.push_back(task);
				if (!isValid) {
#ifdef DEBUG_SAVELOAD
					circuit->LOG("Invalid task");
#endif
					AbortTask(task);
				}
			}
		}
	}
}

void CBuilderManager::Save(std::ostream& os) const
{
	/*
	 * Save tasks
	 */
	circuit->GetTerrainManager()->SaveLayout(os);
	for (size_t i = 0; i < buildTasks.size(); ++i) {
		const std::set<IBuilderTask*>& tasks = buildTasks[i];
		uint32_t size = tasks.size();
		if ((size > 0) && ((*tasks.begin())->GetBuildType() == IBuilderTask::BuildType::PYLON)) {
			// FIXME: Get pylon's link
			size = 0;
			utils::binary_write(os, size);
#ifdef DEBUG_SAVELOAD
			circuit->LOG("%s | buildType=%i | size=%i", __PRETTY_FUNCTION__, i, size);
#endif
			continue;
		}

		utils::binary_write(os, size);
#ifdef DEBUG_SAVELOAD
		circuit->LOG("%s | buildType=%i | size=%i", __PRETTY_FUNCTION__, i, size);
#endif
		for (const IBuilderTask* task : tasks) {
			utils::binary_write(os, task->IsGeneric());
			os << *task;
		}
	}
}

#ifdef DEBUG_VIS
void CBuilderManager::Log()
{
	for (const std::set<IBuilderTask*>& tasks : buildTasks) {
		for (const IBuilderTask* task : tasks) {
			std::string desc = (task->GetBuildDef() != nullptr) ? task->GetBuildDef()->GetDef()->GetName() : "?";
			desc += utils::int_to_string(static_cast<int>(task->GetBuildType()), "|%i");
			circuit->GetDrawer()->AddPoint(task->GetPosition(), desc.c_str());
		}
	}
}
#endif

} // namespace circuit

int circuit::CBuilderManager::FrontCommanderId() const { return circuit->GetCommanderController()->FrontCommanderId(); }
int circuit::CBuilderManager::CommanderMoveFailSeconds(int id) const { return circuit->GetCommanderController()->MoveFailSeconds(id); }
void circuit::CBuilderManager::CommanderLiftHold(int id, int frames) { circuit->GetCommanderController()->LiftHold(id, frames); }
// Owner 2026-12-02: commander group air-only high-ground asks, drained by script (AirBuildRequest)
int circuit::CBuilderManager::CommanderAirAskCount() const { return circuit->GetCommanderController()->CommanderAirAskCount(); }
int circuit::CBuilderManager::CommanderAirAskKey(int i) const { return circuit->GetCommanderController()->CommanderAirAskKey(i); }
int circuit::CBuilderManager::CommanderAirAskTier(int i) const { return circuit->GetCommanderController()->CommanderAirAskTier(i); }
springai::AIFloat3 circuit::CBuilderManager::CommanderAirAskSite(int i) const { return circuit->GetCommanderController()->CommanderAirAskSite(i); }
void circuit::CBuilderManager::CommanderAirAsksClear() { circuit->GetCommanderController()->CommanderAirAsksClear(); }
void circuit::CBuilderManager::CommanderAirResult(int key,bool built) { circuit->GetCommanderController()->CommanderAirResult(key,built); }
// Owner 2026-12-19 (frame finish): a builder paused off an unfinished frame (retreat, enemy near)
// returns to it. One record per builder; at most 256 records (cleared past that), each a few bytes.
void circuit::CBuilderManager::RememberPausedFrame(CCircuitUnit* builder, CCircuitUnit* frame)
{
	if ((builder == nullptr) || (frame == nullptr) || frame->IsFinished()) return;
	if (pausedFrames.size() >= 256) pausedFrames.clear();
	pausedFrames[builder->GetId()] = SPausedFrame{frame->GetId(), circuit->GetLastFrame()};
	circuit->LOG("[FrameKeep] paused builder=%i %s frame=%i %s", builder->GetId(), builder->GetCircuitDef()->GetDef()->GetName(),
			frame->GetId(), frame->GetCircuitDef()->GetDef()->GetName());
}

circuit::CCircuitUnit* circuit::CBuilderManager::TakePausedFrame(CCircuitUnit* builder)
{
	if ((builder == nullptr) || pausedFrames.empty()) return nullptr;
	auto it = pausedFrames.find(builder->GetId());
	if (it == pausedFrames.end()) return nullptr;
	const int frameNow = circuit->GetLastFrame();
	CCircuitUnit* frame = circuit->GetTeamUnit(it->second.frameId);
	if ((frame == nullptr) || frame->IsFinished() || (frameNow - it->second.since > FRAMES_PER_SEC * 300)) {
		pausedFrames.erase(it);
		return nullptr;
	}
	// still unsafe: keep the record and let policy give other work for now
	if (circuit->GetInflMap()->GetInfluenceAt(frame->GetPos(frameNow)) < -INFL_EPS) return nullptr;
	pausedFrames.erase(it);
	circuit->LOG("[FrameKeep] resume builder=%i frame=%i %s", builder->GetId(), frame->GetId(), frame->GetCircuitDef()->GetDef()->GetName());
	return frame;
}