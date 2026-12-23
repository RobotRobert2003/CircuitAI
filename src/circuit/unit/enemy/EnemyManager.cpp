/*
 * EnemyManager.cpp
 *
 *  Created on: Dec 25, 2019
 *      Author: rlcevg
 */

#include "unit/enemy/EnemyManager.h"
#include "unit/enemy/EnemyUnit.h"
#include "map/MapManager.h"
#include "map/InfluenceMap.h"
#include "map/ThreatMap.h"
#include "module/MilitaryManager.h"
#include "scheduler/Scheduler.h"
#include "setup/SetupManager.h"
#include "terrain/TerrainManager.h"
#include "CircuitAI.h"

#include "Log.h"  // circuit->LOG in IsRoleIndex
#include "util/Utils.h"
#include "util/Profiler.h"
#include "json/json.h"

#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"

#include "WrappUnit.h"
#include "Feature.h"
#include "FeatureDef.h"
#include "UnitDef.h"
#include "Cheats.h"

#include <limits>

namespace circuit {

using namespace springai;
using namespace terrain;

CEnemyManager::CEnemyManager(CCircuitAI* circuit)
		: circuit(circuit)
		, enemyIterator(0)
		, dyingFrame(-1)
		, pGroupData(&groupData0)
		, enemyGroups(groupData0.enemyGroups)
		, minThreatGroupIdx(0)
		, preMaxThreatGroupIdx(0)
		, maxThreatGroupIdx(0)
		, isUpdating(false)
		, enemyMobileCost(0.f)
		, mobileThreat(0.f)
		, staticThreat(0.f)
		, isAreaUpdated(true)
{
	enemyInfos.fill({0.f, 0.f});

	enemyPos = circuit->GetTerrainManager()->GetTerrainCenter();
	enemyGroups.push_back(SEnemyGroup(enemyPos));
}

CEnemyManager::~CEnemyManager()
{
//	for (CEnemyUnit* enemy : enemyDying) {
//		enemy->SetDead();
//	}
//	enemyDying.clear();
	for (CEnemyUnit* enemy : enemyUpdates) {
		if (enemy->IsDead() || enemy->IsDying()) {  // instance is not in enemyUnits
			delete enemy;
		}
	}
//	enemyUpdates.clear();
	for (auto& kv : enemyUnits) {
		delete kv.second;
	}
//	enemyUnits.clear();
	for (CEnemyFake* enemy : enemyFakes) {
		delete enemy;
	}
//	enemyFakes.clear();
}

void CEnemyManager::ApplyAuthority(CCircuitAI* authority)
{
	circuit = authority;

	for (auto& kv : enemyUnits) {
		CEnemyUnit* enemy = kv.second;
		delete enemy->GetUnit();
		enemy->unit = WrappUnit::GetInstance(authority->GetSkirmishAIId(), enemy->GetId());
		if (enemy->GetCircuitDef() != nullptr) {
			enemy->SetCircuitDef(authority->GetCircuitDef(enemy->GetCircuitDef()->GetId()));
		}
	}
	for (CEnemyUnit* enemy : enemyDying) {
		delete enemy->GetUnit();
		enemy->unit = WrappUnit::GetInstance(authority->GetSkirmishAIId(), enemy->GetId());
		if (enemy->GetCircuitDef() != nullptr) {
			enemy->SetCircuitDef(authority->GetCircuitDef(enemy->GetCircuitDef()->GetId()));
		}
	}
	for (CEnemyFake* ef : enemyFakes) {
		if (ef->GetCircuitDef() != nullptr) {
			// NOTE: Can't use CEnemyUnit::SetCircuitDef: unit==nullptr
			ef->data.cdef = authority->GetCircuitDef(ef->GetCircuitDef()->GetId());
		}
	}
}

CEnemyUnit* CEnemyManager::GetEnemyUnit(ICoreUnit::Id unitId) const
{
	auto it = enemyUnits.find(unitId);
	return (it != enemyUnits.end()) ? it->second : nullptr;
}

void CEnemyManager::UpdateEnemyDatas(CQuadField& quadField)
{
//	static std::vector<CEnemyUnit*> batchUpdate;

	if (enemyIterator >= enemyUpdates.size()) {
		enemyIterator = 0;
	}
	WatchClosed(circuit->GetLastFrame());
	if (dyingFrame < circuit->GetLastFrame() - 1) {
		for (CEnemyUnit* enemy : enemyDying) {
			enemy->SetDead();
		}
		enemyDying.clear();
	}

	// stagger the Update's
	// -1 is for threat-draw and k-means frame
	unsigned int n = (enemyUpdates.size() / (THREAT_UPDATE_RATE - 1)) + 1;

	const int maxFrame = circuit->GetLastFrame() - FRAMES_PER_SEC * 60 * 20;
	while ((enemyIterator < enemyUpdates.size()) && (n != 0)) {
		CEnemyUnit* enemy = enemyUpdates[enemyIterator];
		if (enemy->IsDying()) {
			++enemyIterator;
			continue;
		}

		if (enemy->IsDead()) {
			DeleteEnemyUnit(enemy);
			continue;
		}

		int frame = enemy->GetLastSeen();
		if ((frame != -1) && (maxFrame >= frame)) {
			DyingEnemy(enemy);
			++enemyIterator;
			continue;
		}

		// Owner 2026-11-04 18:32Z: ghosts turn into wreckage when they die. A ghost
		// structure whose own wreck lies at its spot, or whose spot was seen empty,
		// is handled as a real death (EnemyDestroyed for every AI of the ally team:
		// threat map, enemy infos, ghost lists, tasks), so every consumer drops it.
		if (enemy->NotInRadarAndLOS()) {
			const char* why = GhostStructureGone(enemy, circuit->GetLastFrame());
			if (why != nullptr) {
				circuit->LOG("ENEMY: ghost %s %i %s, removed", enemy->GetCircuitDef()->GetDef()->GetName(), enemy->GetId(), why);
				ghostCheckFrame.erase(enemy->GetId());
				DyingEnemy(enemy, circuit->GetLastFrame());
				++enemyIterator;
				continue;
			}
		}

		// Owner 2026-12-04 (Bismuth Persecutor): a structure seen being built is unfinished for
		// 20 s from that sighting; out of LOS after that it is assumed finished (armed, full
		// health, threat restored) for every routine. O(1) per staggered update.
		if (enemy->BuildGraceOver(circuit->GetLastFrame())) {
			const int seen = enemy->GetBuildSeenFrame();
			enemy->AssumeBuilt();
			circuit->GetThreatMap()->SetEnemyUnitThreat(enemy);
			if (enemy->GetCircuitDef() != nullptr) {
				circuit->LOG("ENEMY: build grace over %s %i seen building %.0f s ago, assumed finished",
					enemy->GetCircuitDef()->GetDef()->GetName(), enemy->GetId(),
					float(circuit->GetLastFrame() - seen) / FRAMES_PER_SEC);
			}
		}

		if (enemy->IsInRadarOrLOS()) {
			const AIFloat3& pos = enemy->GetUnit()->GetPos();
			if (CTerrainData::IsNotInBounds(pos)) {  // NOTE: Unit id validation. No EnemyDestroyed sometimes apparently
				DyingEnemy(enemy);
				++enemyIterator;
				continue;
			}

			enemy->UpdateInRadarData(pos);
			quadField.MovedEnemyUnit(enemy);

			if (enemy->IsInLOS()) {
				// NOTE: batch-reading hack
//				batchUpdate.push_back(enemy);
				enemy->UpdateInLosData(circuit->GetLastFrame());  // heavy on engine calls
				UpdateArmorClosed(enemy, circuit->GetLastFrame());
			}
		}
		enemy->RefreshClosed(circuit->GetLastFrame());

		++enemyIterator;
		--n;
	}

//	if (!circuit->IsCheating()) {
//		// AI knows what units are in los, hence reduce the amount of useless
//		// engine InLos checks for each single param of the enemy unit
//		circuit->GetCheats()->SetEnabled(true);
//	}
//
//	for (CEnemyUnit* enemy : batchUpdate) {
//		enemy->UpdateInLosData(circuit->GetLastFrame());  // heavy on engine calls
//	}
//	batchUpdate.clear();
//
//	if (!circuit->IsCheating()) {
//		circuit->GetCheats()->SetEnabled(false);
//	}
}

void CEnemyManager::UpdateArmorClosed(CEnemyUnit* enemy, int frame)
{
	// Owner 2026-12-12 (All That Glitters, [Grump]GlorpChud at 40:00: "its only holding cuz
	// the ai doesent know that you can close bulwarks"): switched off, these popups close and
	// set ARMORED (damagemodifier 0.25, 4x the damage to kill). Unit_isActivated reads an enemy
	// in LOS (CAICallback::IsUnitActivated -> GetInLosUnit), so a finished one seen off is
	// closed. Owner 21:19Z: while closed it is no target and no threat, so units kill things further
	// away past it; seen open again (WatchClosed, 1/3 s) it is both again at once.
	CCircuitDef* cdef = enemy->GetCircuitDef();
	if ((cdef == nullptr) || enemy->IsFake() || enemy->IsBeingBuilt()) return;
	auto it = armorCloseDefs.find(cdef->GetId());
	if (it == armorCloseDefs.end()) {
		static const char* const ARMOR_CLOSE[] = {"cordoom", "corfdoom", "armanni", "legbastion"};
		const std::string name = cdef->GetDef()->GetName();
		bool closes = false;
		for (const char* n : ARMOR_CLOSE) closes |= (name == n);
		// only when this game's def still takes reduced damage closed and can be switched off
		closes = closes && cdef->GetDef()->IsOnOffable() && (cdef->GetDef()->GetArmoredMultiple() < 0.99f);
		it = armorCloseDefs.emplace(cdef->GetId(), closes).first;
	}
	if (!it->second) return;
	const AIFloat3& p = enemy->GetPos();
	if (enemy->GetUnit()->IsActivated()) {
		// Owner 2026-12-12 21:19Z: "switches to them if they turn on": a reopened one is a
		// target (and a threat) again at once, not after the rest of its 10 s.
		if (enemy->IsClosedIgnored()) {
			circuit->LOG("ENEMY: reopened %s %i team %i at %.0f,%.0f, a target again",
				cdef->GetDef()->GetName(), enemy->GetId(), enemy->GetData().team, p.x, p.z);
		}
		enemy->SetClosedUntil(-1);
		enemy->RefreshClosed(frame);
		closedEnemies.erase(enemy->GetId());
		return;
	}
	if (!enemy->IsClosedIgnored()) {
		circuit->LOG("ENEMY: closed %s %i team %i at %.0f,%.0f (armored), not a target or threat while closed",
			cdef->GetDef()->GetName(), enemy->GetId(), enemy->GetData().team, p.x, p.z);
	}
	// Out of LOS its state is unknown: the ignore lapses 10 s after the last closed sighting.
	enemy->SetClosedUntil(frame + CEnemyUnit::CLOSED_IGNORE_FRAMES);
	enemy->RefreshClosed(frame);
	closedEnemies.insert(enemy->GetId());
}

void CEnemyManager::WatchClosed(int frame)
{
	// Only the few enemies seen closed are polled every update call (THREAT_UPDATE_RATE, 1/3 s),
	// so a reopening is caught well inside the 1-2 s open animation. O(closed) engine calls.
	for (auto it = closedEnemies.begin(); it != closedEnemies.end();) {
		CEnemyUnit* e = GetEnemyUnit(*it);
		if ((e == nullptr) || e->IsDead() || e->IsDying()) { it = closedEnemies.erase(it); continue; }
		const int id = *it;
		++it;  // UpdateArmorClosed may erase this id
		if (e->IsInLOS()) UpdateArmorClosed(e, frame);
		else e->RefreshClosed(frame);
		if (!e->IsClosedIgnored()) closedEnemies.erase(id);
	}
}
void CEnemyManager::RequestSeaDebug(int team, int untilFrame)
{
	if (untilFrame < 0) seaDebugHolders.erase(team);
	else seaDebugHolders.insert_or_assign(team, untilFrame);
}

void CEnemyManager::PrepareUpdate()
{
	// PrepareUpdate runs only without an in-flight ally job. Workers read this
	// owned capture flag/frame, never the main-thread lease map or engine state.
	seaDebugInputFrame = circuit->GetLastFrame();
	for (auto it = seaDebugHolders.begin(); it != seaDebugHolders.end();) {
		if (it->second < seaDebugInputFrame) it = seaDebugHolders.erase(it);
		else ++it;
	}
	captureSeaGroups = !seaDebugHolders.empty();
	CMapManager* mapMgr = circuit->GetMapManager();

	hostileDatas.clear();
	hostileDatas.reserve(mapMgr->GetHostileUnits().size() + mapMgr->GetEnemyFakes().size());
	for (auto& kv : mapMgr->GetHostileUnits()) {
		CEnemyUnit* e = kv.second;

		if (!mapMgr->HostileInLOS(e)) {
			continue;
		}
		// Owner 2026-12-12: a closed (switched off) Bulwark cannot fire: no threat until it reopens.
		if (e->IsClosedIgnored()) {
			continue;
		}

		hostileDatas.push_back(e->GetData());
	}

	const int frame = circuit->GetLastFrame();
	std::vector<CEnemyFake*> deadFakes;
	for (CEnemyFake* e : mapMgr->GetEnemyFakes()) {
		if (/*mapMgr->IsInRadar(e->GetPos()) || */mapMgr->IsInLOS(e->GetPos()) || (frame >= e->GetTimeout())) {
			deadFakes.push_back(e);
		} else {
			hostileDatas.push_back(e->GetData());
		}
	}
	for (CEnemyFake* e : deadFakes) {
		circuit->GetAllyTeam()->UnregisterEnemyFake(e);
	}

	peaceDatas.clear();
	peaceDatas.reserve(mapMgr->GetPeaceUnits().size());
	for (auto& kv : mapMgr->GetPeaceUnits()) {
		CEnemyUnit* e = kv.second;

		if (!mapMgr->PeaceInLOS(e)) {
			continue;
		}

		peaceDatas.push_back(e->GetData());
	}
}

void CEnemyManager::EnqueueUpdate()
{
//	if (isUpdating) {
//		return;
//	}
	isUpdating = true;

	circuit->GetScheduler()->RunPriorityJob(CScheduler::WorkJob(&CEnemyManager::Update, this), "enemy", jobs::Key("enemy"));  // D-431: coalesced
}

bool CEnemyManager::UnitInLOS(CEnemyUnit* data)
{
	CCircuitDef::Id unitDefId = circuit->GetCallback()->Unit_GetDefId(data->GetId());
	if (unitDefId == -1) {  // doesn't work with globalLOS
		return false;
	}
	if ((data->GetCircuitDef() == nullptr) || data->GetCircuitDef()->GetId() != unitDefId) {
		return UnitInLOS(data, unitDefId);
	}
	return true;
}

bool CEnemyManager::UnitInLOS(CEnemyUnit* data, CCircuitDef::Id unitDefId)
{
	CCircuitDef* cdef = circuit->GetCircuitDef(unitDefId);
	data->SetCircuitDef(cdef);
	NoteArtyFresh(data->GetId());  // artyfield: identified since the snapshot
	data->SetCost(data->GetUnit()->GetRulesParamFloat("comm_cost", data->GetCost()));
	(cdef->IsIgnore() || (data->GetUnit()->GetRulesParamFloat("ignoredByAI", 0.f) > 0.f)) ? data->SetIgnore() : data->ClearIgnore();
	return !data->IsIgnore();
}

std::pair<CEnemyUnit*, bool> CEnemyManager::RegisterEnemyUnit(ICoreUnit::Id unitId, bool isInLOS)
{
	// NOTE: Authority change issue: EnemyUnit already registered by oldOwner,
	//       may result in consecutive RegisterEnemyUnit call
	CEnemyUnit* data = GetEnemyUnit(unitId);
	if (data != nullptr) {
		if (!isInLOS || UnitInLOS(data)) {
			return std::make_pair(data, true);
		}
		return std::make_pair(nullptr, true);  // error, maybe globalLOS
	}

	Unit* e = WrappUnit::GetInstance(circuit->GetSkirmishAIId(), unitId);
	if (e == nullptr) {
		return std::make_pair(nullptr, true);  // true error
	}
	bool isIgnore = e->GetRulesParamFloat("ignoredByAI", 0.f) > 0.f;

	CCircuitDef* cdef = nullptr;
	if (isInLOS) {
		CCircuitDef::Id unitDefId = circuit->GetCallback()->Unit_GetDefId(unitId);
		if (unitDefId == -1) {  // doesn't work with globalLOS
			delete e;
			return std::make_pair(nullptr, false);
		}
		cdef = circuit->GetCircuitDef(unitDefId);
		isIgnore |= cdef->IsIgnore();
	}
	data = new CEnemyUnit(unitId, e, cdef);  // TODO: Use std::shared_ptr

	enemyUnits[unitId] = data;
	NoteArtyFresh(unitId);  // artyfield
	data->SetArtyMoved(artyMovedSq);
	enemyUpdates.push_back(data);

	if (isIgnore) {
		data->SetIgnore();
	}

	return std::make_pair(data, true);
}

CEnemyUnit* CEnemyManager::RegisterEnemyUnit(Unit* e)
{
	const ICoreUnit::Id unitId = e->GetUnitId();
	CEnemyUnit* data = GetEnemyUnit(unitId);
	CCircuitDef::Id unitDefId = circuit->GetCallback()->Unit_GetDefId(unitId);
	bool isIgnore = e->GetRulesParamFloat("ignoredByAI", 0.f) > 0.f;

	if (data != nullptr) {
		if ((data->GetCircuitDef() == nullptr) || data->GetCircuitDef()->GetId() != unitDefId) {
			CCircuitDef* cdef = circuit->GetCircuitDef(unitDefId);
			data->SetCircuitDef(cdef);
			NoteArtyFresh(unitId);  // artyfield
			data->SetCost(data->GetUnit()->GetRulesParamFloat("comm_cost", data->GetCost()));
			isIgnore |= cdef->IsIgnore();
		}
		if (isIgnore) {
			data->SetIgnore();
		}
		delete e;
		return data;
	}

	CCircuitDef* cdef = circuit->GetCircuitDefSafe(unitDefId);
	if (cdef != nullptr) {
		isIgnore |= cdef->IsIgnore();
	}
	data = new CEnemyUnit(unitId, e, cdef);

	enemyUnits[unitId] = data;
	NoteArtyFresh(unitId);  // artyfield
	data->SetArtyMoved(artyMovedSq);
	enemyUpdates.push_back(data);

	if (isIgnore) {
		data->SetIgnore();
	}

	return data;
}

CEnemyFake* CEnemyManager::RegisterEnemyFake(CCircuitDef::Id unitDefId, const AIFloat3& pos, int timeout)
{
	CEnemyFake* data = new CEnemyFake(circuit->GetCircuitDef(unitDefId), pos, timeout);
	enemyFakes.insert(data);
	return data;
}

void CEnemyManager::UnregisterEnemyFake(CEnemyFake* data)
{
	enemyFakes.erase(data);
	delete data;
}

bool CEnemyManager::IsRoleIndex(CCircuitDef::RoleT type, const char* who) const
{
	if ((type >= 0) && (type < CCircuitDef::RoleT(enemyInfos.size()))) {
		return true;
	}
	if (badRoleLogs < 8) {  // enough to identify the caller, not enough to flood
		++badRoleLogs;
		circuit->LOG("%s: role index %i out of range [0, %i) - a role mask was probably"
				" passed where a role index was expected; answering 0",
				who, int(type), int(enemyInfos.size()));
	}
	return false;
}

void CEnemyManager::UnregisterEnemyUnit(CEnemyUnit* data)
{
	enemyUnits.erase(data->GetId());
	data->SetDying();
}

void CEnemyManager::DyingEnemy(CEnemyUnit* enemy, int frame)
{
	dyingFrame = frame;
	DyingEnemy(enemy);
}

void CEnemyManager::DyingEnemy(CEnemyUnit* enemy)
{
	enemyDying.insert(enemy);
	UnregisterEnemyUnit(enemy);
}

/*
 * Owner 2026-11-04 18:32Z. At most one check per ghost per second, only for
 * identified ghost structures (no mobiles, no aircraft): one engine feature
 * query of radius 48 at the image. Its wreck: the def's corpse feature
 * (UnitDef wreckName) or "<def>_dead" / "<def>_heap". The engine's feature
 * list is not limited to our LOS, so a wreck counts as soon as it exists (a
 * live structure cannot stand on its own wreck). Seen empty: the map manager
 * marked the image hidden (its spot in our LOS without it); not for
 * cloak-capable defs, which may only be invisible.
 */
const char* CEnemyManager::GhostStructureGone(CEnemyUnit* enemy, int frame)
{
	CCircuitDef* cdef = enemy->GetCircuitDef();
	if ((cdef == nullptr) || cdef->IsMobile() || cdef->IsAbleToFly()) return nullptr;
	if (ghostCheckFrame.size() > 50000) ghostCheckFrame.clear();
	int& next = ghostCheckFrame[enemy->GetId()];
	if (frame < next) return nullptr;
	next = frame + FRAMES_PER_SEC;
	springai::UnitDef* ud = cdef->GetDef();
	if (enemy->IsHidden()) {
		auto it = cloakDefs.find(cdef->GetId());
		if (it == cloakDefs.end()) it = cloakDefs.emplace(cdef->GetId(), ud->IsAbleToCloak()).first;
		if (!it->second) return "seen empty";
	}
	auto wit = wreckNames.find(cdef->GetId());
	if (wit == wreckNames.end()) {
		const char* wn = ud->GetWreckName();
		wit = wreckNames.emplace(cdef->GetId(), std::string((wn != nullptr) ? wn : "")).first;
	}
	const std::string name = ud->GetName();
	bool wreck = false;
	auto features = circuit->GetCallback()->GetFeaturesIn(enemy->GetPos(), 48.f);
	for (springai::Feature* f : features) {
		if (wreck || (f == nullptr)) continue;
		springai::FeatureDef* fd = f->GetDef();
		if (fd == nullptr) continue;
		const std::string fn = fd->GetName();
		delete fd;
		wreck = (!wit->second.empty() && (fn == wit->second))
			|| ((fn.size() > name.size()) && (fn.compare(0, name.size(), name) == 0)
				&& ((fn.compare(name.size(), std::string::npos, "_dead") == 0) || (fn.compare(name.size(), std::string::npos, "_heap") == 0)));
	}
	utils::free_clear(features);
	return wreck ? "wreck seen" : nullptr;
}

void CEnemyManager::DeleteEnemyUnit(CEnemyUnit* data)
{
	enemyUpdates[enemyIterator] = enemyUpdates.back();
	enemyUpdates.pop_back();

	delete data;
}

void CEnemyManager::AddEnemyCost(const CEnemyUnit* e)
{
	if (e->IsIgnore()) {
		return;
	}

	CCircuitDef* cdef = e->GetCircuitDef();
	assert(cdef != nullptr);

	const CCircuitDef::RoleT roleSize = CCircuitDef::GetRoleNames().size();
	for (CCircuitDef::RoleT type = 0; type < roleSize; ++type) {
		if (cdef->IsEnemyRoleAny(CCircuitDef::GetMask(type))) {
			SEnemyInfo& info = enemyInfos[type];
			info.cost   += e->GetCost();
			info.threat += cdef->GetDefThreat();
		}
	}
	if (cdef->IsMobile()) {
		mobileThreat += cdef->GetDefThreat() * initThrMod.inMobile;
		enemyMobileCost += e->GetCost();
	} else {
		staticThreat += cdef->GetDefThreat() * initThrMod.inStatic;
	}
}

void CEnemyManager::DelEnemyCost(const CEnemyUnit* e)
{
	if (e->IsIgnore()) {
		return;
	}

	CCircuitDef* cdef = e->GetCircuitDef();
	assert(cdef != nullptr);

	const CCircuitDef::RoleT roleSize = CCircuitDef::GetRoleNames().size();
	for (CCircuitDef::RoleT type = 0; type < roleSize; ++type) {
		if (cdef->IsEnemyRoleAny(CCircuitDef::GetMask(type))) {
			SEnemyInfo& info = enemyInfos[type];
			info.cost   = std::max(info.cost   - e->GetCost(),      0.f);
			info.threat = std::max(info.threat - cdef->GetDefThreat(), 0.f);
		}
	}
	if (cdef->IsMobile()) {
		mobileThreat = std::max(mobileThreat - cdef->GetDefThreat() * initThrMod.inMobile, 0.f);
		enemyMobileCost = std::max(enemyMobileCost - e->GetCost(), 0.f);
	} else {
		staticThreat = std::max(staticThreat - cdef->GetDefThreat() * initThrMod.inStatic, 0.f);
	}
}

void CEnemyManager::UpdateAreaUsers(CCircuitAI* ai)
{
	if (isAreaUpdated) {
		return;
	}
	isAreaUpdated = true;

	enemyAreas.clear();
	CTerrainManager* terrainMgr = ai->GetTerrainManager();
	const std::vector<SMobileType>& mobileTypes = terrainMgr->GetMobileTypes();
	for (const CEnemyManager::SEnemyGroup& group : enemyGroups) {
		const int iS = terrainMgr->GetSectorIndex(group.pos);
		for (const SMobileType& mt : mobileTypes) {
			const SArea* area = mt.sector[iS].area;
			if (area != nullptr) {
				enemyAreas.insert(area);
			}
		}
	}
}

void CEnemyManager::ReadConfig()
{
	const Json::Value& root = circuit->GetSetupManager()->GetConfig();
	const Json::Value& quotas = root["quota"];
	const Json::Value& qthrMod = quotas["thr_mod"];

	initThrMod.inMobile = qthrMod.get("mobile", 1.f).asFloat();
	initThrMod.inStatic = qthrMod.get("static", 0.f).asFloat();

	const Json::Value& aathr = quotas["aa_threat"];
	const float size0 = aathr[0].get((unsigned)0, 8.f).asFloat();
	const float size1 = aathr[1].get((unsigned)0, 24.f).asFloat();
	const float thr0 = aathr[0].get((unsigned)1, 42.f).asFloat();
	const float thr1 = aathr[1].get((unsigned)1, 420.f).asFloat();
	// NOTE: instead of map-area consider min(width, height)
	const float mapSize = (circuit->GetMap()->GetWidth() / 64) * (circuit->GetMap()->GetHeight() / 64);
	maxAAThreat = (thr1 - thr0) / (SQUARE(size1) - SQUARE(size0)) * (mapSize - SQUARE(size0)) + thr0;
}

/*
 * 2d only, ignores y component.
 * @see KAIK/AttackHandler::KMeansIteration for general reference
 */
void CEnemyManager::KMeansIteration()
{
	SGroupData& groupData = *GetNextGroupData();

	// calculate a new K. change the formula to adjust max K, needs to be 1 minimum.
	constexpr int KMEANS_BASE_MAX_K = 32;
	const auto enemySize = hostileDatas.size() + peaceDatas.size();
	int newK = std::min(KMEANS_BASE_MAX_K, 1 + (int)sqrtf(enemySize));

	// change the number of means according to newK
	assert(newK > 0/* && enemyGoups.size() > 0*/);
	// add a new means, just use one of the positions
	AIFloat3 newMeansPosition = hostileDatas.empty()
			? (peaceDatas.empty() ? enemyPos : peaceDatas.begin()->pos)
			: hostileDatas.begin()->pos;
//	newMeansPosition.y = circuit->GetMap()->GetElevationAt(newMeansPosition.x, newMeansPosition.z) + K_MEANS_ELEVATION;
	groupData1.enemyGroups.resize(newK, SEnemyGroup(newMeansPosition));

	// check all positions and assign them to means, complexity n*k for one iteration
	std::vector<int> unitsClosestMeanID(enemySize, -1);
	std::vector<int> numUnitsAssignedToMean(newK, 0);

	{
		int i = 0;
		for (const std::vector<SEnemyData>& datas : {hostileDatas, peaceDatas}) {
			for (const SEnemyData& enemy : datas) {
				float closestDistance = std::numeric_limits<float>::max();
				// newK > 0, so mean 0 always exists; a NaN or infinite distance
				// must not leave the index at -1 (cppcheck: out of bounds).
				int closestIndex = 0;

				for (int m = 0; m < newK; m++) {
					const AIFloat3& mean = groupData1.enemyGroups[m].pos;
					float distance = enemy.pos.SqDistance2D(mean);

					if (distance < closestDistance) {
						closestDistance = distance;
						closestIndex = m;
					}
				}

				// position i is closest to the mean at closestIndex; with no
				// means (newK == 0) there is nothing to count against.
				unitsClosestMeanID[i++] = closestIndex;
				if (closestIndex >= 0) numUnitsAssignedToMean[closestIndex]++;
			}
		}
	}

	// change the means according to which positions are assigned to them
	// use meanAverage for indexes with 0 pos'es assigned
	// make a new means list
//	std::vector<AIFloat3> newMeans(newK, ZeroVector);
	std::vector<SEnemyGroup>& newMeans = groupData1.enemyGroups;
	for (unsigned i = 0; i < newMeans.size(); i++) {
		SEnemyGroup& eg = newMeans[i];
		eg.units.clear();
		eg.units.reserve(numUnitsAssignedToMean[i]);
		eg.pos = ZeroVector;
		std::fill(eg.roleCosts.begin(), eg.roleCosts.end(), 0.f);
		eg.cost = 0.f;
		eg.influence = 0.f;
		eg.debugInputs.clear();
		eg.inputFrame = captureSeaGroups ? seaDebugInputFrame : -1;
		if (captureSeaGroups) eg.debugInputs.reserve(numUnitsAssignedToMean[i]);
	}

	{
		int i = 0;
		for (const std::vector<SEnemyData>& datas : {hostileDatas, peaceDatas}) {
			for (const SEnemyData& enemy : datas) {
				int meanIndex = unitsClosestMeanID[i++];
				SEnemyGroup& eg = newMeans[meanIndex];

				// don't divide by 0
				float num = std::max(1, numUnitsAssignedToMean[meanIndex]);
				eg.pos += enemy.pos / num;

				if (!enemy.IsFake()) {
					eg.units.push_back(enemy.id);
				}

				if (enemy.cdef != nullptr) {
					eg.roleCosts[enemy.cdef->GetMainRole()] += enemy.cost;
					if (!enemy.cdef->IsMobile() || enemy.IsInRadarOrLOS()) {
						eg.cost += enemy.cost;
					}
					eg.influence += enemy.influence * (enemy.cdef->IsMobile() ? initThrMod.inMobile : initThrMod.inStatic);
				} else {
					eg.influence += enemy.influence;
				}
				if (captureSeaGroups) {
					SSeaGroupInput input;
					input.id = enemy.id; input.flags = enemy.losStatus;
					input.x = enemy.pos.x; input.z = enemy.pos.z;
					input.cost = enemy.cdef != nullptr && (!enemy.cdef->IsMobile() || enemy.IsInRadarOrLOS())
						? enemy.cost : 0.f;
					input.influence = enemy.cdef == nullptr ? enemy.influence
						: enemy.influence * (enemy.cdef->IsMobile() ? initThrMod.inMobile : initThrMod.inStatic);
					eg.debugInputs.push_back(input);
				}
			}
		}
	}

	// do a check and see if there are any empty means and set the height
	groupData.enemyPos = ZeroVector;
	std::vector<int> indices(newK);
	for (int i = 0; i < newK; i++) {
		indices[i] = i;
		// if a newmean is unchanged, set it to the new means pos instead of (0, 0, 0)
		if (newMeans[i].pos == ZeroVector) {
			newMeans[i] = SEnemyGroup(newMeansPosition);
		} else {
			// get the proper elevation for the y-coord
//			newMeans[i].pos.y = circuit->GetMap()->GetElevationAt(newMeans[i].pos.x, newMeans[i].pos.z) + K_MEANS_ELEVATION;
		}
		groupData.enemyPos += newMeans[i].pos;
		newMeans[i].vagueMetric = (newMeans[i].influence + 1.f) / (newMeans[i].cost + DIV0_SLACK);
	}
	groupData.enemyPos /= newK;

	std::sort(indices.begin(), indices.end(), [&newMeans](int idxA, int idxB) {
		return newMeans[idxA].influence < newMeans[idxB].influence;
	});
	groupData.minThreatGroupIdx = indices.front();
	groupData.preMaxThreatGroupIdx = indices[std::max(0, newK - 2)];
	groupData.maxThreatGroupIdx = indices.back();

//	return newMeans;
}

void CEnemyManager::Prepare()
{
	groupData1.enemyGroups = groupData0.enemyGroups;
}

std::shared_ptr<IMainJob> CEnemyManager::Update()
{
	ZoneScopedN(__PRETTY_FUNCTION__);

	Prepare();

	KMeansIteration();

	return CScheduler::GameJob(&CEnemyManager::Apply, this);
}

void CEnemyManager::Apply()
{
	SwapBuffers();
	isUpdating = false;
}

void CEnemyManager::SwapBuffers()
{
	pGroupData = GetNextGroupData();
	SGroupData& groupData = *pGroupData.load();
	enemyGroups.swap(groupData1.enemyGroups);  // groupData0.enemyGroups.swap(groupData1.enemyGroups);
	enemyPos = groupData.enemyPos;
	minThreatGroupIdx = groupData.minThreatGroupIdx;
	preMaxThreatGroupIdx = groupData.preMaxThreatGroupIdx;
	maxThreatGroupIdx = groupData.maxThreatGroupIdx;
}

} // namespace circuit
