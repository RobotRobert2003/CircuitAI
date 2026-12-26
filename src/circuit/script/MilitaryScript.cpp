/*
 * MilitaryScript.cpp
 *
 *  Created on: Apr 4, 2019
 *      Author: rlcevg
 */

#include "script/MilitaryScript.h"
#include "script/ScriptManager.h"
#include "module/MilitaryManager.h"
#include "task/fighter/SquadTask.h"
#include "control/group/BattleSquads.h"
#include "CircuitAI.h"
#include "unit/CircuitUnit.h"
#include "unit/CircuitDef.h"
#include "unit/enemy/EnemyManager.h"
#include "unit/enemy/EnemyUnit.h"
#include "task/fighter/FighterTask.h"
#include "util/Utils.h"
#include "util/ExtAS.h"
#include "angelscript/include/angelscript.h"
#include "angelscript/add_on/scriptarray/scriptarray.h"

#include <string>
#include <vector>

namespace circuit {

using namespace springai;

static std::string CMilitaryManager_GetDebugStrikeState(const CMilitaryManager* mgr, int weapon) { return mgr->GetDebugStrikeState(weapon); }

/*
 * Porcupine chain marshalling. The chain is the ordered list of defences a
 * cluster works through, seeded per side from build_chain.json. Exposing it as
 * unit names lets a role read the default, splice mod-conditional tiers into it
 * (Legion, the Extra Units Pack) and write it back, so the ordering is policy
 * in script rather than frozen in JSON. See doc/porc-chain.md.
 *
 * The array type is looked up by declaration rather than cached: this runs once
 * per game, at role setup.
 */
static CScriptArray* CMilitaryManager_GetPorcChain(CMilitaryManager* militaryMgr,
		const std::string& sideName, bool isWater)
{
	asIScriptEngine* engine = asGetActiveContext()->GetEngine();
	asITypeInfo* strArray = engine->GetTypeInfoByDecl("array<string>");
	const std::vector<std::string> names = militaryMgr->GetPorcChain(sideName, isWater);
	CScriptArray* arr = CScriptArray::Create(strArray, asUINT(names.size()));
	for (asUINT i = 0; i < asUINT(names.size()); ++i) {
		*static_cast<std::string*>(arr->At(i)) = names[i];
	}
	return arr;
}

static bool CMilitaryManager_SetPorcChain(CMilitaryManager* militaryMgr,
		const std::string& sideName, bool isWater, const CScriptArray* array)
{
	if (array == nullptr) {
		return false;
	}
	std::vector<std::string> names;
	names.reserve(array->GetSize());
	for (asUINT i = 0; i < array->GetSize(); ++i) {
		names.push_back(*static_cast<const std::string*>(array->At(i)));
	}
	return militaryMgr->SetPorcChain(sideName, isWater, names);
}

// Explicit regrouping between this manager's live fighter tasks. Refuse the
// cross-manager ownership error guarded by ITaskModule::AssignTask(unit).
static bool CMilitaryManager_TransferUnit(CMilitaryManager* mgr, CCircuitUnit* unit, IUnitTask* task)
{
    if (unit == nullptr || task == nullptr || mgr->GetCircuit()->GetTeamUnit(unit->GetId()) != unit
        || task->IsDead() || task->GetManager() != mgr || unit->GetTask() == nullptr
        || unit->GetTask()->GetManager() != mgr
        || (dynamic_cast<IFighterTask*>(task) == nullptr && !task->IsExternalControlled())) return false;
    if (unit->GetTask() != task) mgr->AssignTask(unit, task);
    return true;
}

static bool CMilitaryManager_IsSquadCasualtyRecoveryActive(
        CMilitaryManager* mgr, IUnitTask* task)
{
    auto* squad = dynamic_cast<ISquadTask*>(task);
    return squad != nullptr && !squad->IsDead() && squad->GetManager() == mgr
        && squad->IsCasualtyRecoveryActive();
}

static bool CMilitaryManager_ReleaseGather(CMilitaryManager* mgr, IUnitTask* task,
        const CScriptArray* unitIds)
{
    if (unitIds == nullptr) return false;
    std::vector<int> ids;
    ids.reserve(unitIds->GetSize());
    for (asUINT i=0; i<unitIds->GetSize(); ++i) {
        ids.push_back(*static_cast<const int*>(unitIds->At(i)));
    }
    return mgr->ReleaseGather(task, ids);
}


// Owner 2026-11-24: battle squads (control/group/BattleSquads.h). Every call is
// a no-op answer (-1, false, null) before InitMilitary or without the template.
static bool CMilitaryManager_BattleSquadTemplate(CMilitaryManager* mgr, const std::string& tmpl)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->HasTemplate(tmpl);
}
static std::string CMilitaryManager_DefensivePressure(CMilitaryManager* mgr,const AIFloat3& home,const AIFloat3& enemy,float boundary,float radius,int sustain,int minimum) {
    auto s=mgr->GetBattleSquads(); return s?s->Pressure(home,enemy,boundary,radius,sustain,minimum):"";
}
static int CMilitaryManager_CommanderState(CMilitaryManager* mgr,int target,const AIFloat3& home,const AIFloat3& enemy,float boundary,float radius) {
    auto s=mgr->GetBattleSquads(); return s?s->CommanderState(target,home,enemy,boundary,radius):0;
}
static bool CMilitaryManager_BattleSquadDefense(CMilitaryManager* mgr,int id,int mode,int target,const AIFloat3& site) {
    auto s=mgr->GetBattleSquads(); return s && s->Defense(id,mode,target,site);
}
static int CMilitaryManager_BattleSquadDefenseState(CMilitaryManager* mgr,int id) {
    auto s=mgr->GetBattleSquads(); return s?s->DefenseState(id):-1;
}
static int CMilitaryManager_BattleSquadRepairTarget(CMilitaryManager* mgr,int id) {
    auto s=mgr->GetBattleSquads(); return s?s->RepairTarget(id):-1;
}
static int CMilitaryManager_BattleSquadArtilleryNear(CMilitaryManager* mgr,const AIFloat3& site) {
    auto s=mgr->GetBattleSquads(); return s?s->ArtilleryNear(site):-1;
}
// Owner 2026-12-16 circuitous routes: the squad's land route / detour ratio to a point (BattleSquads.h).
static float CMilitaryManager_BattleSquadRoute(CMilitaryManager* mgr,int id,const AIFloat3& p) {
    auto s=mgr->GetBattleSquads(); return s?s->RouteLength(id,p):-2.f;
}
static float CMilitaryManager_BattleSquadDetour(CMilitaryManager* mgr,int id,const AIFloat3& p) {
    auto s=mgr->GetBattleSquads(); return s?s->Detour(id,p):0.f;
}
static AIFloat3 CMilitaryManager_BattleSquadPosition(CMilitaryManager* mgr,int id) {
    auto s=mgr->GetBattleSquads(); return s?s->Position(id):AIFloat3(-1.f,0.f,-1.f);
}
static bool CMilitaryManager_BattleSquadHeavyPorc(CMilitaryManager* mgr,const AIFloat3& site,float margin) {
    auto s=mgr->GetBattleSquads(); return s && s->HeavyPorc(site,margin);
}
// Owner 2026-12-14 (lane porc artillery, lane_porc_arty.as): every enemy land defence our ally team
// knows of (seen or ghost), with its owner. Flat floats, 6 per structure: owner team, def id, x, z,
// metal cost, counted (1 = finished, or first seen under construction at least 20 s ago; owner rule:
// porc seen being built counts as completed 20 s after it was first seen). A defence is a static,
// surface-to-land armed, non-super structure with 0 < max range <= maxRange. Skipped: owner team
// unknown (never in LOS), hidden (dead, dying, gone from its ghost spot, neutral, decoy). O(enemy units).
static CScriptArray* CMilitaryManager_EnemyLandPorc(CMilitaryManager* mgr,float maxRange) {
    auto* engine=asGetActiveContext()->GetEngine();
    CCircuitAI* circuit=mgr->GetCircuit();
    const int frame=circuit->GetLastFrame();
    std::vector<float> out;
    for(const auto& kv:circuit->GetEnemyManager()->GetEnemyUnits()) {
        const CEnemyUnit* e=kv.second;
        if(e==nullptr || e->IsHidden()) continue;
        const CCircuitDef* d=e->GetCircuitDef();
        if(d==nullptr || d->IsMobile() || !d->HasSurfToLand() || d->IsRoleSuper()) continue;
        const float range=d->GetMaxRange();
        if(range<=0.f || range>maxRange) continue;
        const int team=e->GetData().team;
        if(team<0) continue;
        const int seen=e->GetBuildSeenFrame();
        const bool counted=!e->IsBeingBuilt() || (seen>=0 && frame-seen>=CEnemyUnit::BUILD_GRACE_FRAMES);
        const AIFloat3& p=e->GetPos();
        out.insert(out.end(),{float(team),float(d->GetId()),p.x,p.z,d->GetCostM(),counted?1.f:0.f});
    }
    auto* array=CScriptArray::Create(engine->GetTypeInfoByDecl("array<float>"),static_cast<asUINT>(out.size()));
    for(asUINT i=0;i<array->GetSize();++i)*static_cast<float*>(array->At(i))=out[i];
    return array;
}
// Owner 2026-12-06 (Entrenched Plains: 25 Brutes sat with no order at AI 10's plant exit for 8-12 minutes):
// own land fighters with a fighter task of the base kinds (rally/guard/defend/raid/attack), no battle squad,
// no engine command and within radius of centre. Ids joined with ",". O(team units), one queue read each.
static std::string CMilitaryManager_IdleArmy(CMilitaryManager* mgr,const AIFloat3& centre,float radius)
{
	CCircuitAI* circuit=mgr->GetCircuit();
	CBattleSquads* squads=mgr->GetBattleSquads();
	const int frame=circuit->GetLastFrame();
	std::string out;
	for(const auto& kv:circuit->GetTeamUnits()) {
		CCircuitUnit* u=kv.second;
		if(u==nullptr || u->GetCircuitDef()==nullptr) continue;
		const CCircuitDef* d=u->GetCircuitDef();
		if(!d->IsMobile() || d->IsAbleToFly() || d->IsBuilder() || !d->IsAttacker() || d->IsRoleComm() || d->IsRoleScout()) continue;
		IUnitTask* task=u->GetTask();
		if(task==nullptr || task->GetType()!=IUnitTask::Type::FIGHTER) continue;
		const auto ft=static_cast<IFighterTask*>(task)->GetFightType();
		using FT=IFighterTask::FightType;
		if(ft!=FT::RALLY && ft!=FT::GUARD && ft!=FT::DEFEND && ft!=FT::RAID && ft!=FT::ATTACK) continue;
		if(squads!=nullptr && squads->SquadOf(u->GetId())>=0) continue;
		if(u->GetPos(frame).SqDistance2D(centre)>radius*radius) continue;
		auto commands=u->GetUnit()->GetCurrentCommands();
		const bool idle=commands.empty();
		utils::free_clear(commands);
		if(!idle) continue;
		if(!out.empty()) out+=",";
		out+=std::to_string(u->GetId());
	}
	return out;
}
static int CMilitaryManager_BattleSquadCreate(CMilitaryManager* mgr, const std::string& tmpl, const std::string& label, const AIFloat3& rally)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->Create(tmpl, label, rally) : -1;
}
static bool CMilitaryManager_BattleSquadAdd(CMilitaryManager* mgr, int squad, CCircuitUnit* unit)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && unit != nullptr && mgr->GetCircuit()->GetTeamUnit(unit->GetId()) == unit && squads->Add(squad, unit);
}
static bool CMilitaryManager_BattleSquadLaunch(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->Launch(squad);
}
static bool CMilitaryManager_BattleSquadGoal(CMilitaryManager* mgr, int squad, const AIFloat3& goal)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->SetGoal(squad, goal);
}
// Owner 2026-12-19 (Moonshine replay-copy arena): script re-pins a squad's rally while it gathers.
static bool CMilitaryManager_BattleSquadRally(CMilitaryManager* mgr, int squad, const AIFloat3& rally)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->SetRally(squad, rally);
}
static bool CMilitaryManager_BattleSquadFollow(CMilitaryManager* mgr, int squad, CCircuitUnit* unit)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->Follow(squad, unit);
}
static int CMilitaryManager_BattleSquadFollowing(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->Following(squad) : -1;
}
static bool CMilitaryManager_BattleSquadFollows(CMilitaryManager* mgr, int squad, int unitId)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->Follows(squad, unitId);
}
static bool CMilitaryManager_BattleSquadRelease(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->Release(squad, "script");
}
static bool CMilitaryManager_BattleSquadRemove(CMilitaryManager* mgr, int squad, CCircuitUnit* unit)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && unit != nullptr && squads->Remove(squad, unit->GetId());
}
static IUnitTask* CMilitaryManager_BattleSquadTask(CMilitaryManager* mgr, CCircuitUnit* unit)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->TaskFor(unit) : nullptr;
}
static int CMilitaryManager_BattleSquadOf(CMilitaryManager* mgr, int unitId)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->SquadOf(unitId) : -1;
}
static int CMilitaryManager_BattleSquadSize(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->Size(squad) : -1;
}
// Owner 2026-12-14 shelled_*: seconds the squad has been shelled (0 not, -1 gone).
static int CMilitaryManager_BattleSquadShelled(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->Shelled(squad) : -1;
}
static int CMilitaryManager_BattleSquadArmed(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->Armed(squad) : -1;
}
static std::vector<AIFloat3> BattleSquadPath(const CScriptArray* array)
{
	std::vector<AIFloat3> path;
	if (array == nullptr) return path;
	path.reserve(array->GetSize());
	for (asUINT i = 0; i < array->GetSize(); ++i) path.push_back(*static_cast<const AIFloat3*>(array->At(i)));
	return path;
}
static int CMilitaryManager_BattleSquadDive(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->DiveOf(squad) : -1;
}
static float CMilitaryManager_BattleSquadValue(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->Value(squad) : -1.f;
}
static float CMilitaryManager_BattleSquadPathEnemy(CMilitaryManager* mgr, const CScriptArray* path, float width, float staticWeight)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->PathEnemy(BattleSquadPath(path), width, staticWeight) : 0.f;
}
static float CMilitaryManager_BattleSquadPathFriends(CMilitaryManager* mgr, const CScriptArray* path, float width, int exceptSquad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->PathFriends(BattleSquadPath(path), width, exceptSquad) : 0.f;
}
static int CMilitaryManager_BattleSquadMember(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->AnyMember(squad) : -1;
}
static int CMilitaryManager_BattleSquadOrder(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->OrderOf(squad) : -1;
}
// Owner 2026-12-06: the lane reserve (control/group/ReserveSquads.cpp, script systems/combat/lane_reserve.as).
static bool CMilitaryManager_BattleSquadReserve(CMilitaryManager* mgr, int squad, const AIFloat3& post, const CScriptArray* porc, float porcValue)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->Reserve(squad, post, BattleSquadPath(porc), porcValue);
}
// Owner 2026-12-06: the lane the reserve may advance down once it collapses (collapse_* levers).
static bool CMilitaryManager_BattleSquadReserveLane(CMilitaryManager* mgr, int squad, const CScriptArray* lane)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr && squads->ReserveLane(squad, BattleSquadPath(lane));
}
static int CMilitaryManager_BattleSquadReserveMode(CMilitaryManager* mgr, int squad)
{
	CBattleSquads* squads = mgr->GetBattleSquads();
	return squads != nullptr ? squads->ReserveMode(squad) : -1;
}
// A def's jammer radius (0: none); script has no other way to read it.
static float CMilitaryManager_JammerRadius(CMilitaryManager*, const CCircuitDef* def)
{
	return def != nullptr ? def->GetDef()->GetJammerRadius() : 0.f;
}

CMilitaryScript::CMilitaryScript(CScriptManager* scr, CMilitaryManager* mgr)
		: ITaskModuleScript(scr, mgr)
{
	asIScriptEngine* engine = script->GetEngine();

	int r = engine->RegisterObjectType("SFightTask", sizeof(TaskF::SFightTask), asOBJ_VALUE | asOBJ_POD); ASSERT(r >= 0);
	static_assert(sizeof(TaskF::SFightTask::type) == sizeof(char), "IFighterTask::FightType is not uint8!");
	r = engine->RegisterObjectProperty("SFightTask", "uint8 type", asOFFSET(TaskF::SFightTask, type)); ASSERT(r >= 0);  // Task::FightType
	static_assert(sizeof(TaskF::SFightTask::check) == sizeof(char), "IFighterTask::FightType is not uint8!");
	r = engine->RegisterObjectProperty("SFightTask", "uint8 check", asOFFSET(TaskF::SFightTask, check)); ASSERT(r >= 0);  // Task::FightType
	static_assert(sizeof(TaskF::SFightTask::promote) == sizeof(char), "IFighterTask::FightType is not uint8!");
	r = engine->RegisterObjectProperty("SFightTask", "uint8 promote", asOFFSET(TaskF::SFightTask, promote)); ASSERT(r >= 0);  // Task::FightType
	r = engine->RegisterObjectProperty("SFightTask", "float power", asOFFSET(TaskF::SFightTask, power)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SFightTask", "CCircuitUnit@ vip", asOFFSET(TaskF::SFightTask, vip)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SFightTask", "bool persistent", asOFFSET(TaskF::SFightTask, persistent)); ASSERT(r >= 0);

	r = engine->RegisterObjectType("CMilitaryManager", 0, asOBJ_REF | asOBJ_NOHANDLE); ASSERT(r >= 0);
	r = engine->RegisterGlobalProperty("CMilitaryManager aiMilitaryMgr", manager); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ DefaultMakeTask(CCircuitUnit@)", asMETHOD(CMilitaryManager, DefaultMakeTask), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ TryMakeRangedTask(CCircuitUnit@)", asMETHOD(CMilitaryManager, TryMakeRangedTask), asCALL_THISCALL); ASSERT(r >= 0);
	// Owner 2026-11-23: native dodge for cloaked stealth scouts (systems/combat/stealth_scout.as)
	r = engine->RegisterObjectMethod("CMilitaryManager", "void SetStealthDodge(CCircuitUnit@, float)", asMETHOD(CMilitaryManager, SetStealthDodge), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int GetStealthDodgeUntil(CCircuitUnit@) const", asMETHOD(CMilitaryManager, GetStealthDodgeUntil), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "void SetStealthDodgeParams(float, int, float)", asMETHOD(CMilitaryManager, SetStealthDodgeParams), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int GetStealthDodgeCount() const", asMETHOD(CMilitaryManager, GetStealthDodgeCount), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "AIFloat3 GetStealthDodgeFrom(CCircuitUnit@) const", asMETHOD(CMilitaryManager, GetStealthDodgeFrom), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ Enqueue(const SFightTask& in)", asMETHODPR(CMilitaryManager, Enqueue, (const TaskF::SFightTask&), IFighterTask*), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ EnqueueGather(const SFightTask& in, const AIFloat3& in, int)", asMETHOD(CMilitaryManager, EnqueueGather), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetGatherPower(IUnitTask@, float)", asMETHOD(CMilitaryManager, SetGatherPower), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetGatherPosition(IUnitTask@, const AIFloat3& in)", asMETHOD(CMilitaryManager, SetGatherPosition), asCALL_THISCALL); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetGatherFocus(IUnitTask@, const AIFloat3& in, float)", asMETHOD(CMilitaryManager, SetGatherFocus), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSurfacePolicy(float, float, float, float, int, int, float)", asMETHOD(CMilitaryManager, SetSurfacePolicy), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool WithdrawSurface(IUnitTask@, const AIFloat3& in)", asMETHOD(CMilitaryManager, WithdrawSurface), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetNavalCombat(IUnitTask@, const AIFloat3& in, float, float, bool)", asMETHOD(CMilitaryManager, SetNavalCombat), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadNavalTransit(IUnitTask@, bool)", asMETHOD(CMilitaryManager, SetSquadNavalTransit), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadSupportAsCombat(IUnitTask@, bool)", asMETHOD(CMilitaryManager, SetSquadSupportAsCombat), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool IsSquadSupportAsCombat(const IUnitTask@) const", asMETHOD(CMilitaryManager, IsSquadSupportAsCombat), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadCombatRetreat(IUnitTask@, bool)", asMETHOD(CMilitaryManager, SetSquadCombatRetreat), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool IsSquadCombatRetreat(const IUnitTask@) const", asMETHOD(CMilitaryManager, IsSquadCombatRetreat), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadCasualtyRecovery(IUnitTask@, const AIFloat3& in, float, float, float, int, int)", asMETHOD(CMilitaryManager, SetSquadCasualtyRecovery), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadLargeFleetRecovery(IUnitTask@, int, float)", asMETHOD(CMilitaryManager, SetSquadLargeFleetRecovery), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadStaticDefencePolicy(IUnitTask@, int, float)", asMETHOD(CMilitaryManager, SetSquadStaticDefencePolicy), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetNavalStaticPolicy(bool, bool, float, float, int, int, float)", asMETHOD(CMilitaryManager, SetNavalStaticPolicy), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetNavalPackWave(float, float, int, int, int)", asMETHOD(CMilitaryManager, SetNavalPackWave), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadMinimumAttackShips(IUnitTask@, int)", asMETHOD(CMilitaryManager, SetSquadMinimumAttackShips), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadAttackPermission(IUnitTask@, bool)", asMETHOD(CMilitaryManager, SetSquadAttackPermission), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetSquadNavalFormation(IUnitTask@, int, float, float, float)", asMETHOD(CMilitaryManager, SetSquadNavalFormation), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool IsSquadCasualtyRecoveryActive(IUnitTask@)", asFUNCTION(CMilitaryManager_IsSquadCasualtyRecoveryActive), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetScoutStaticAvoidance(IUnitTask@, bool, float)", asMETHOD(CMilitaryManager, SetScoutStaticAvoidance), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool ReleaseGather(IUnitTask@, const array<int>@+)",
		asFUNCTION(CMilitaryManager_ReleaseGather), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	// Unit monitor widget feed (control/group/GroupMonitor.h), diagnostics only.
	r = engine->RegisterObjectMethod("CMilitaryManager", "string DescribeGroups(int) const", asMETHOD(CMilitaryManager, DescribeGroups), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "string DescribeUnitGroups(int) const", asMETHOD(CMilitaryManager, DescribeUnitGroups), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "string DescribeMonitorCodes() const", asMETHOD(CMilitaryManager, DescribeMonitorCodes), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "void SetSeaDebug(bool, int)", asMETHOD(CMilitaryManager, SetSeaDebug), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "string DescribeSeaDebug() const", asMETHOD(CMilitaryManager, DescribeSeaDebug), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "CCircuitDef@ BattleGroupAirRequest(CCircuitUnit@) const", asMETHOD(CMilitaryManager, BattleGroupAirRequest), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "CCircuitDef@ BattleGroupCrewRequest(CCircuitUnit@) const", asMETHOD(CMilitaryManager, BattleGroupCrewRequest), asCALL_THISCALL); ASSERT(r >= 0);  // D-514
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ EnqueueRetreat()", asMETHOD(CMilitaryManager, EnqueueRetreat), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ EnqueueExternalControl(const string& in)", asMETHOD(CMilitaryManager, EnqueueExternalControl), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ EnqueueEscortStrike()", asMETHOD(CMilitaryManager, EnqueueEscortStrike), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool TransferUnit(CCircuitUnit@, IUnitTask@)", asFUNCTION(CMilitaryManager_TransferUnit), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	// Owner 2026-11-30: air attacker ledger (T3 heavy fighter escort)
	r = engine->RegisterObjectMethod("CMilitaryManager", "void AirAttackWatch(CCircuitDef@, CCircuitDef@)", asMETHOD(CMilitaryManager, AirAttackWatch), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int AirAttackers(int, int) const", asMETHOD(CMilitaryManager, AirAttackers), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int AirAttackLast(int) const", asMETHOD(CMilitaryManager, AirAttackLast), asCALL_THISCALL); ASSERT(r >= 0);
	// Owner 2026-11-24: battle squads (control/group/BattleSquads.h)
    r = engine->RegisterObjectMethod("CMilitaryManager", "string DefensivePressure(const AIFloat3& in, const AIFloat3& in, float, float, int, int)", asFUNCTION(CMilitaryManager_DefensivePressure), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "int CommanderInterceptState(int, const AIFloat3& in, const AIFloat3& in, float, float)", asFUNCTION(CMilitaryManager_CommanderState), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadDefense(int, int, int, const AIFloat3& in)", asFUNCTION(CMilitaryManager_BattleSquadDefense), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadDefenseState(int)", asFUNCTION(CMilitaryManager_BattleSquadDefenseState), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadRepairTarget(int)", asFUNCTION(CMilitaryManager_BattleSquadRepairTarget), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadArtilleryNear(const AIFloat3& in)", asFUNCTION(CMilitaryManager_BattleSquadArtilleryNear), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "AIFloat3 BattleSquadPosition(int)", asFUNCTION(CMilitaryManager_BattleSquadPosition), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "float BattleSquadRoute(int, const AIFloat3& in)", asFUNCTION(CMilitaryManager_BattleSquadRoute), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "float BattleSquadDetour(int, const AIFloat3& in)", asFUNCTION(CMilitaryManager_BattleSquadDetour), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadHeavyPorc(const AIFloat3& in, float)", asFUNCTION(CMilitaryManager_BattleSquadHeavyPorc), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "array<float>@ EnemyLandPorc(float)", asFUNCTION(CMilitaryManager_EnemyLandPorc), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadTemplate(const string& in)", asFUNCTION(CMilitaryManager_BattleSquadTemplate), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "string IdleArmy(const AIFloat3& in, float)", asFUNCTION(CMilitaryManager_IdleArmy), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadCreate(const string& in, const string& in, const AIFloat3& in)", asFUNCTION(CMilitaryManager_BattleSquadCreate), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadAdd(int, CCircuitUnit@)", asFUNCTION(CMilitaryManager_BattleSquadAdd), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadLaunch(int)", asFUNCTION(CMilitaryManager_BattleSquadLaunch), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadGoal(int, const AIFloat3& in)", asFUNCTION(CMilitaryManager_BattleSquadGoal), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadRally(int, const AIFloat3& in)", asFUNCTION(CMilitaryManager_BattleSquadRally), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	// owner 2026-12-05: escort squads (the heavy rocket artillery's tank screen)
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadFollow(int, CCircuitUnit@)", asFUNCTION(CMilitaryManager_BattleSquadFollow), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadFollowing(int)", asFUNCTION(CMilitaryManager_BattleSquadFollowing), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadFollows(int, int)", asFUNCTION(CMilitaryManager_BattleSquadFollows), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadRelease(int)", asFUNCTION(CMilitaryManager_BattleSquadRelease), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadRemove(int, CCircuitUnit@)", asFUNCTION(CMilitaryManager_BattleSquadRemove), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "IUnitTask@+ BattleSquadTask(CCircuitUnit@)", asFUNCTION(CMilitaryManager_BattleSquadTask), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadOf(int)", asFUNCTION(CMilitaryManager_BattleSquadOf), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadSize(int)", asFUNCTION(CMilitaryManager_BattleSquadSize), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadShelled(int)", asFUNCTION(CMilitaryManager_BattleSquadShelled), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadArmed(int)", asFUNCTION(CMilitaryManager_BattleSquadArmed), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadMember(int)", asFUNCTION(CMilitaryManager_BattleSquadMember), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadDive(int)", asFUNCTION(CMilitaryManager_BattleSquadDive), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "float BattleSquadValue(int)", asFUNCTION(CMilitaryManager_BattleSquadValue), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "float BattleSquadPathEnemy(const array<AIFloat3>& in, float, float)", asFUNCTION(CMilitaryManager_BattleSquadPathEnemy), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "float BattleSquadPathFriends(const array<AIFloat3>& in, float, int)", asFUNCTION(CMilitaryManager_BattleSquadPathFriends), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadOrder(int)", asFUNCTION(CMilitaryManager_BattleSquadOrder), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadReserve(int, const AIFloat3& in, const array<AIFloat3>& in, float)", asFUNCTION(CMilitaryManager_BattleSquadReserve), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool BattleSquadReserveLane(int, const array<AIFloat3>& in)", asFUNCTION(CMilitaryManager_BattleSquadReserveLane), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "int BattleSquadReserveMode(int)", asFUNCTION(CMilitaryManager_BattleSquadReserveMode), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "float JammerRadius(const CCircuitDef@)", asFUNCTION(CMilitaryManager_JammerRadius), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "void DefaultMakeDefence(int, const AIFloat3& in)", asMETHOD(CMilitaryManager, DefaultMakeDefence), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "AIFloat3 GetCombatFocusPos() const", asMETHOD(CMilitaryManager, GetCombatFocusPos), asCALL_THISCALL); ASSERT(r >= 0);
	// SEA squads gate on the same reachable-group bar as native DEFEND promotion.
	r = engine->RegisterObjectMethod("CMilitaryManager", "float GetReachableGroupThreat(CCircuitUnit@) const", asMETHOD(CMilitaryManager, GetReachableGroupThreat), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "array<string>@ GetPorcChain(const string& in, bool) const", asFUNCTION(CMilitaryManager_GetPorcChain), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetPorcChain(const string& in, bool, const array<string>@+)", asFUNCTION(CMilitaryManager_SetPorcChain), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "uint GetGuardTaskNum() const", asMETHOD(CMilitaryManager, GetGuardTaskNum), asCALL_THISCALL); ASSERT(r >= 0);
	// Overnuke (owner 2026-10-28): a rise in the scout count is a request to scout the target
	r = engine->RegisterObjectMethod("CMilitaryManager", "int GetOvernukeScouts() const", asMETHOD(CMilitaryManager, GetOvernukeScouts), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "AIFloat3 GetOvernukePos() const", asMETHOD(CMilitaryManager, GetOvernukePos), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "float GetOvernukeRadius() const", asMETHOD(CMilitaryManager, GetOvernukeRadius), asCALL_THISCALL); ASSERT(r >= 0);
	// Front nukerush (owner 2026-11-03): overnuke targets begun by our silos; one team-wide draw per key
	r = engine->RegisterObjectMethod("CMilitaryManager", "int GetOvernukeRounds() const", asMETHOD(CMilitaryManager, GetOvernukeRounds), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool AllyTeamRoll(const string& in, float)", asMETHOD(CMilitaryManager, AllyTeamRoll), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "void SetOvernukeFirstRoll(int, int)", asMETHOD(CMilitaryManager, SetOvernukeFirstRoll), asCALL_THISCALL); ASSERT(r >= 0);
	// Nuke rush scouting (owner 2026-10-28): where the first silo aims, for TECH's scout request
	r = engine->RegisterObjectMethod("CMilitaryManager", "AIFloat3 GetNuclearAim() const", asMETHOD(CMilitaryManager, GetNuclearAim), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "float GetNuclearAimRadius() const", asMETHOD(CMilitaryManager, GetNuclearAimRadius), asCALL_THISCALL); ASSERT(r >= 0);
	// Debug strikes (owner 2026-10-31, debug-widget-test): barb|debug from the widget (presentation/commands.as)
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetDebugStrike(int, int, float, float, int)", asMETHOD(CMilitaryManager, SetDebugStrike), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "bool SetDebugStrikePlayer(int, int)", asMETHOD(CMilitaryManager, SetDebugStrikePlayer), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "string GetDebugStrikeState(int) const", asFUNCTION(CMilitaryManager_GetDebugStrikeState), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	// Nuke launch scouting (owner 2026-10-31): a rise in the launch count is a new launch
	r = engine->RegisterObjectMethod("CMilitaryManager", "int GetNuclearLaunches() const", asMETHOD(CMilitaryManager, GetNuclearLaunches), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "AIFloat3 GetNuclearLaunchPos() const", asMETHOD(CMilitaryManager, GetNuclearLaunchPos), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "float GetNuclearLaunchRadius() const", asMETHOD(CMilitaryManager, GetNuclearLaunchRadius), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CMilitaryManager", "const float armyCost", asOFFSET(CMilitaryManager, armyCost)); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "void SetAggressionDelta(float)", asMETHOD(CMilitaryManager, SetAggressionDelta), asCALL_THISCALL); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "float GetAggressionDelta() const", asMETHOD(CMilitaryManager, GetAggressionDelta), asCALL_THISCALL); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "void SetAutomaticAggression(float)", asMETHOD(CMilitaryManager, SetAutomaticAggression), asCALL_THISCALL); ASSERT(r >= 0);
    r = engine->RegisterObjectMethod("CMilitaryManager", "float GetAutomaticAggression() const", asMETHOD(CMilitaryManager, GetAutomaticAggression), asCALL_THISCALL); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CMilitaryManager", "int porcMode", asOFFSET(CMilitaryManager, porcMode)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CMilitaryManager", "float porcBudgetMod", asOFFSET(CMilitaryManager, porcBudgetMod)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CMilitaryManager", "int porcAllyAA", asOFFSET(CMilitaryManager, porcAllyAA)); ASSERT(r >= 0);

	// NOTE: Config's "quota" scattered across CMilitaryManager, CEnemyManager, CThreatMap, CFactoryManager, CSetupManager
	r = engine->RegisterObjectType("SQuotaMilitary", 0, asOBJ_REF | asOBJ_NOCOUNT); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("CMilitaryManager", "SQuotaMilitary quota", 0); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "uint scout", asOFFSET(CMilitaryManager, maxScouts)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "float attack", asOFFSET(CMilitaryManager, minAttackers)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "float navalAttack", asOFFSET(CMilitaryManager, navalAttack)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "float navalAttackWait", asOFFSET(CMilitaryManager, navalAttackWait)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "float navalAttackScale", asOFFSET(CMilitaryManager, navalAttackScale)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "float attackWait", asOFFSET(CMilitaryManager, attackWaitSeconds)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "float attackScale", asOFFSET(CMilitaryManager, attackScale)); ASSERT(r >= 0);
	r = engine->RegisterObjectType("SRaidQuota", 0, asOBJ_REF | asOBJ_NOCOUNT); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SQuotaMilitary", "SRaidQuota raid", 0); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SRaidQuota", "float min", asOFFSET(CMilitaryManager::SRaidQuota, min), asOFFSET(CMilitaryManager, raid), false); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SRaidQuota", "float avg", asOFFSET(CMilitaryManager::SRaidQuota, avg), asOFFSET(CMilitaryManager, raid), false); ASSERT(r >= 0);
	// Alternative "quota" accessors:
//	r = engine->RegisterObjectProperty("CMilitaryManager", "uint quotaScout", asOFFSET(CMilitaryManager, maxScouts)); ASSERT(r >= 0);
//	r = engine->RegisterObjectProperty("CMilitaryManager", "float quotaAttack", asOFFSET(CMilitaryManager, minAttackers)); ASSERT(r >= 0);
//	r = engine->RegisterObjectProperty("CMilitaryManager", "float quotaRaidMin", asOFFSET(CMilitaryManager::SRaidQuota, min), asOFFSET(CMilitaryManager, raid), false); ASSERT(r >= 0);
//	r = engine->RegisterObjectProperty("CMilitaryManager", "float quotaRaidAvg", asOFFSET(CMilitaryManager::SRaidQuota, avg), asOFFSET(CMilitaryManager, raid), false); ASSERT(r >= 0);

	r = engine->RegisterObjectType("SResponseInfo", 0, asOBJ_REF | asOBJ_NOCOUNT); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SResponseInfo", "float maxPercent", asOFFSET(CMilitaryManager::SRoleInfo, maxPerc)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SResponseInfo", "float factor", asOFFSET(CMilitaryManager::SRoleInfo, factor)); ASSERT(r >= 0);
	r = engine->RegisterObjectType("SVsInfo", 0, asOBJ_REF | asOBJ_NOCOUNT); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SVsInfo", "Type role", asOFFSET(CMilitaryManager::SRoleInfo::SVsInfo, role)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SVsInfo", "float ratio", asOFFSET(CMilitaryManager::SRoleInfo::SVsInfo, ratio)); ASSERT(r >= 0);
	r = engine->RegisterObjectProperty("SVsInfo", "float importance", asOFFSET(CMilitaryManager::SRoleInfo::SVsInfo, importance)); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("SResponseInfo", "SVsInfo@ GetVsInfo(Type) const", asFUNCTION(CMilitaryScript::GetVsInfo), asCALL_CDECL_OBJFIRST); ASSERT(r >= 0);
	r = engine->RegisterObjectMethod("CMilitaryManager", "SResponseInfo@ GetResponseInfo(Type) const", asMETHOD(CMilitaryManager, GetRoleInfo), asCALL_THISCALL); ASSERT(r >= 0);
}

CMilitaryScript::~CMilitaryScript()
{
}

bool CMilitaryScript::Init()
{
	asIScriptModule* mod = script->GetEngine()->GetModule(CScriptManager::mainName.c_str());
	int r = mod->SetDefaultNamespace("Military"); ASSERT(r >= 0);
	InitModule(mod);
	militaryInfo.makeDefence = script->GetFunc(mod, "void AiMakeDefence(int, const AIFloat3& in)");
	militaryInfo.groundObjective = script->GetFunc(mod, "AIFloat3 AiGroundObjective(CCircuitUnit@, const AIFloat3& in)");
	return true;
}

AIFloat3 CMilitaryScript::GroundObjective(CCircuitUnit* unit, const AIFloat3& previous)
{
	// Optional, called on cohort objective completion, never per shooter.
	// Copy the value before returning the borrowed context to its pool.
	auto result=previous;
	if (!militaryInfo.groundObjective) return result;
	asIScriptContext* ctx=script->PrepareContext(militaryInfo.groundObjective);
	ctx->SetArgObject(0,unit);
	ctx->SetArgAddress(1,const_cast<AIFloat3*>(&previous));
	if (script->Exec(ctx)) result=*static_cast<AIFloat3*>(ctx->GetReturnObject());
	script->ReturnContext(ctx);
	return result;
}

void CMilitaryScript::MakeDefence(int cluster, const AIFloat3& pos)
{
	if (militaryInfo.makeDefence == nullptr) {
		static_cast<CMilitaryManager*>(manager)->DefaultMakeDefence(cluster, pos);
		return;
	}
	asIScriptContext* ctx = script->PrepareContext(militaryInfo.makeDefence);
	ctx->SetArgDWord(0, cluster);
	ctx->SetArgAddress(1, &const_cast<AIFloat3&>(pos));
	script->Exec(ctx);
	script->ReturnContext(ctx);
}

CMilitaryManager::SRoleInfo::SVsInfo* CMilitaryScript::GetVsInfo(CMilitaryManager::SRoleInfo* info, CCircuitDef::RoleT vsType)
{
	for (CMilitaryManager::SRoleInfo::SVsInfo& vs : info->vs) {
		if (vsType == vs.role) {
			return &vs;
		}
	}
	return &info->vs.emplace_back(vsType, 0.f, 0.f);
}

} // namespace circuit
