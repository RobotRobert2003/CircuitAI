/*
 * AirWaveTask.cpp
 *
 * See AirWaveTask.h and doc/air-wave-attacks.md.
 */

#include "task/fighter/AirWaveTask.h"
#include "task/fighter/AirGeometry.h"
#include "task/RetreatTask.h"
#include "unit/CircuitWDef.h"
#include "module/MilitaryManager.h"
#include "module/BuilderManager.h"
#include "map/ThreatMap.h"
#include "terrain/TerrainManager.h"
#include "setup/SetupManager.h"
#include "unit/CircuitUnit.h"
#include "unit/CircuitDef.h"
#include "unit/enemy/EnemyManager.h"
#include "unit/enemy/EnemyUnit.h"
#include "CircuitAI.h"
#include "spring/SpringCallback.h"
#include "spring/SpringUnit.h"
#include "util/Utils.h"
#include "util/Performance.h"

#include "AISCommands.h"
#include "Log.h"
#include "UnitDef.h"
#include "Unit.h"
#include "WeaponDef.h"
#include "WeaponMount.h"

#include <algorithm>
#include <cmath>
#include <limits>

namespace circuit {

using namespace springai;

// A unit is "in its slot" within this radius; the line is formed when this
// fraction of the living wave is.
#define WAVE_SLOT_RADIUS		(SQUARE_SIZE * 16)
#define WAVE_FORMED_FRACTION	0.75f
// Attack phase deadline: long enough for the slowest bomber to cross the map.
#define WAVE_ATTACK_TIMEOUT		(FRAMES_PER_SEC * 150)
// Smart bearing: probes on a ring at the stand-off distance.
#define WAVE_BEARING_SAMPLES	12
// Regroup between passes (owner 2026-11-28): the pass is over once the assembly fraction of
// bombers has released and none has for WAVE_REGROUP_SETTLE, or WAVE_REGROUP_PASS_WINDOW after
// the first release (bombers that never drop do not hold the wave over the target).
#define WAVE_REGROUP_SETTLE		(FRAMES_PER_SEC * 2)
#define WAVE_REGROUP_PASS_WINDOW	(FRAMES_PER_SEC * 12)

CAirWaveTask::CAirWaveTask(ITaskModule* mgr)
		: IFighterTask(mgr, FightType::WAVE, 1.f)
		, mode(EMode::CARPET)
		, state_(EState::PLANNED)
		, aim(-RgtVector)
		, formDistance(1200.f)
		, spacing(96.f)
		, overrun(900.f)
		, formTimeout(FRAMES_PER_SEC * 45)
		, holdFrames(0)
		, bearingDeg(0.f)
		, usedBearingDeg(0.f)
		, groups(1)
		, dealt(0)
		, stateFrame(0)
		, strikeTargetId(-1)
		, formedCount(0)
		, linesReady(false)
{
}

CAirWaveTask::~CAirWaveTask()
{
}

bool CAirWaveTask::CanAssignTo(CCircuitUnit* unit) const
{
	return unit->GetCircuitDef()->IsAbleToFly();  // script decides membership beyond that
}

void CAirWaveTask::AssignTo(CCircuitUnit* unit)
{
	IFighterTask::AssignTo(unit);
	slots[unit] = dealt++;
}

void CAirWaveTask::RemoveAssignee(CCircuitUnit* unit)
{
	IFighterTask::RemoveAssignee(unit);
	slots.erase(unit);
    releasedAt.erase(unit);
    outbound.erase(unit);
    assembled.erase(unit);
    routed.erase(unit); attackAt.erase(unit); attackIssued.erase(unit);
    returnRoutes.erase(unit); returnSteps.erase(unit);
    operationIdle.erase(unit); operationDestinations.erase(unit); operationArrived.erase(unit); operationReask.erase(unit);
    if (safeFlight) {
        unit->TrySetFireState(unit->GetCircuitDef()->GetFireState());
        unit->TrySetMoveState(unit->GetCircuitDef()->GetMoveState());
        unit->TrySetIdleMode(1);
    }
	if (units.empty()) {
		manager->AbortTask(this);  // the wave is gone; do not stay in the task sets forever (CR-011)
	}
}

void CAirWaveTask::Start(CCircuitUnit* unit)
{
    if (safeFlight) {
        unit->TrySetIdleMode(0);
        unit->TrySetFireState(operationPolicy && !IsOperationBomber(unit)
            ? CCircuitDef::FireType::OPEN : CCircuitDef::FireType::HOLD);
    }
    if (operationPolicy) return; // cohort dispatch, never a per-member refresh
	if (state_ == EState::FORMING && linesReady) {
		IssueForm(unit);
	} else if (state_ == EState::ATTACKING) {
		IssueAttack(unit);
	}
}

void CAirWaveTask::OnUnitIdle(CCircuitUnit* unit)
{
    if (operationPolicy) {
        operationIdle.insert(unit);
        // Owner 2026-12-02: a bomber goes idle the moment its target dies. Chain to the next
        // target in range now, not at the next task update; once per frame for the wave.
        const int frame = manager->GetCircuit()->GetLastFrame();
        if (ChainEnabled() && operationPhase == 2 && chainFrame != frame && IsOperationBomber(unit)) {
            CEnemyInfo* target = GetStrikeTarget();
            if (target == nullptr || target->GetUnit() == nullptr || target->IsHidden()) {
                if (target == nullptr && strikeTargetId >= 0 && completedTargets.insert(strikeTargetId).second) ++targetsDestroyed;
                TryChainStrike(nullptr, target == nullptr ? "target destroyed" : "target lost");
            }
        }
        return;
    }
	const int frame = manager->GetCircuit()->GetLastFrame();
	switch (state_) {
		case EState::FORMING:
		case EState::HOLDING: {
			if (!linesReady) break;
			if (unit->GetPos(frame).SqDistance2D(SlotPos(unit)) > SQUARE(WAVE_SLOT_RADIUS)) {
				IssueForm(unit);
			}
		} break;
		case EState::ATTACKING: {
			if (!IsPastAim(unit, frame)) {
				IssueAttack(unit);  // the fight order was eaten by a retarget; go again
			}
		} break;

        case EState::RETURNING: {
            if (missionPolicy) AdvanceReturn(unit, frame, true);
        } break;
		default: break;
	}
}

void CAirWaveTask::OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	// Hold the line. Scattering under fire is what the native squad does and
	// what a formation exists not to do.
}

void CAirWaveTask::OnWeaponFired(CCircuitUnit* unit, int weaponDefId)
{
    if (!safeFlight || state_ != EState::ATTACKING || releasedAt.count(unit)) return;
    CWeaponDef* weapon = manager->GetCircuit()->GetWeaponDef(weaponDefId);
    if (weapon == nullptr || weapon->IsParalyzer() || weapon->GetDamage() <= 0.f) return;
    const int frame = manager->GetCircuit()->GetLastFrame();
    releasedAt[unit] = frame;
    // Escorts fire too; only a bomber's release counts as a bombing run.
    if (!operationPolicy || IsOperationBomber(unit)) ++releasedTotal;
    if (operationPolicy && IsOperationBomber(unit)) {
        // O(1) pass bookkeeping for the regroup check; reset by BeginOperationAttack.
        if (attackBomberReleases++ == 0) attackFirstRelease = frame;
        attackLastRelease = frame;
    }
    manager->GetCircuit()->LOG("WAVE: released unit=%i weapon=%i", unit->GetId(), weaponDefId);
}

void CAirWaveTask::OnDamageDealt(CCircuitUnit* unit, int weaponDefId)
{
    // Preserve the earlier fired timestamp if the engine provided one.
    // This fallback also observes scripted Phoenix heat-ray emissions.
    OnWeaponFired(unit, weaponDefId);
}

void CAirWaveTask::SetFlightPolicy(float width, float depth, float loss, const AIFloat3& home)
{
    if (!std::isfinite(width) || !std::isfinite(depth) || !std::isfinite(loss)
        || !std::isfinite(home.x) || !std::isfinite(home.z)) return;
    safeFlight = true;
    maxWidth = std::clamp(width, 0.f, 4000.f);
    rankSpacing = std::clamp(depth, 64.f, 600.f);
    abortFraction = std::clamp(loss, .05f, 1.f);
    returnPos = home;
    CTerrainManager::CorrectPosition(returnPos);
}

void CAirWaveTask::SetStrikePolicy(CCircuitDef* bomber, int count, float fraction, float margin, float weight, float ceiling)
{
    damageBudget = 0.f;
    passDamage = 0.f;
    if (bomber == nullptr || count <= 0 || !std::isfinite(fraction) || !std::isfinite(margin)
        || !std::isfinite(weight) || !std::isfinite(ceiling)) return;
    operationBomberDefs.insert(bomber->GetId());
    passDamage = StrikeAlpha(bomber) * std::clamp(fraction, 0.f, 1.f);
    bomberMetal = std::max(1.f, bomber->GetCostM());
    damageBudget = passDamage * count;
    expectedCount = count;
    passFraction = std::clamp(fraction, 0.f, 1.f);
    damageMargin = std::max(1.f, margin);
    threatWeight = std::max(0.f, weight);
    maxThreat = std::max(0.f, ceiling);
}

void CAirWaveTask::ConsiderStrikeAircraft(CCircuitDef* bomber)
{
    if (bomber != nullptr) operationBomberDefs.insert(bomber->GetId());
    const float damage = StrikeAlpha(bomber) * passFraction;
    if (bomber != nullptr) bomberMetal = std::min(bomberMetal, std::max(1.f, bomber->GetCostM()));
    passDamage = std::min(passDamage, damage);
    damageBudget = passDamage * expectedCount;
}

float CAirWaveTask::StrikeAlpha(CCircuitDef* bomber)
{
    if (bomber == nullptr) return 0.f;
    const auto found = strikeAlpha.find(bomber->GetId());
    if (found != strikeAlpha.end()) return found->second;
    float alpha = 0.f;
    // Representative weapons can be zero-damage targeting/sound mounts.
    // Inspect loaded mounts locally; do not change shared/static classification.
    for (WeaponMount* mount : bomber->GetDef()->GetWeaponMounts()) {
        WeaponDef* wd = mount->GetWeaponDef();
        CWeaponDef* weapon = manager->GetCircuit()->GetWeaponDef(wd->GetWeaponDefId());
        const auto& params = wd->GetCustomParams();
        if (weapon != nullptr && !weapon->IsParalyzer() && weapon->GetDamage() > 0.f
            && !params.count("bogus") && !params.count("fake_weapon")) {
            float loadedAlpha = weapon->GetAlpha();
            const auto sweep = params.find("sweepfire_firetime");
            if (sweep != params.end()) {
                // BAR sweep scripts emit once per simulation frame. This is an
                // upper bound; script passFraction accounts for time on target.
                const float seconds = utils::string_to_float(sweep->second);
                if (std::isfinite(seconds) && seconds > 0.f)
                    loadedAlpha = weapon->GetDamage() * std::clamp(seconds * FRAMES_PER_SEC, 1.f, 900.f);
            }
            alpha = std::max(alpha, loadedAlpha);
        }
        delete wd;
        delete mount;
    }
    strikeAlpha[bomber->GetId()] = alpha;
    return alpha;
}

void CAirWaveTask::SetAssemblyPolicy(float radius, float fraction, int frames)
{
    if (!std::isfinite(radius) || !std::isfinite(fraction)) return;
    assemblyRadius = std::clamp(radius, 64.f, 800.f);
    assemblyFraction = std::clamp(fraction, .5f, 1.f);
    joinFrames = std::clamp(frames, 0, FRAMES_PER_SEC * 60);
}

void CAirWaveTask::SetAssemblyTimeout(int seconds)
{
    assemblyTimeoutFrames = std::clamp(seconds, 0, 600) * FRAMES_PER_SEC;
}

void CAirWaveTask::SetMissionPolicy(float padding, float inset, float unknown, float scale, float army, float localAA, bool sync)
{
    if (!std::isfinite(padding) || !std::isfinite(inset) || !std::isfinite(unknown)
        || !std::isfinite(scale) || !std::isfinite(army) || !std::isfinite(localAA)) return;
    missionPolicy = true;
    corridorPadding = std::clamp(padding, 0.f, 2000.f);
    edgeInset = std::clamp(inset, 128.f, 2000.f);
    unknownReserve = std::clamp(unknown, 0.f, 2.f);
    riskScale = std::clamp(scale, 0.f, 1.f);
    armyReserve = std::clamp(army, 0.f, 2.f);
    localAAReserve = std::clamp(localAA, 0.f, 2.f);
    synchronize = sync;
}

std::vector<AIFloat3> CAirWaveTask::PlanIngress(const AIFloat3& from, const AIFloat3& target, float& risk) const
{
    auto* terrain = manager->GetCircuit()->GetTerrainManager();
    const float left = std::min(edgeInset, terrain->GetTerrainWidth() * .25f);
    const float bottom = std::min(edgeInset, terrain->GetTerrainHeight() * .25f);
    const float right = terrain->GetTerrainWidth() - left;
    const float top = terrain->GetTerrainHeight() - bottom;
    std::vector<std::vector<AIFloat3>> routes = {{},
        {{left,0.f,from.z},{left,0.f,target.z}}, {{right,0.f,from.z},{right,0.f,target.z}},
        {{from.x,0.f,bottom},{target.x,0.f,bottom}}, {{from.x,0.f,top},{target.x,0.f,top}}};
    float best = std::numeric_limits<float>::max();
    std::vector<AIFloat3> chosen;
    risk = 0.f;
    for (auto& route : routes) {
        AIFloat3 at = from;
        float distance = 0.f, exposure = 0.f;
        for (const auto& point : route) {
            distance += std::sqrt(at.SqDistance2D(point));
            exposure += RouteExposure(at, point);
            at = point;
        }
        distance += std::sqrt(at.SqDistance2D(target));
        exposure += RouteExposure(at, target);
        const float terminal = std::max(1.f, std::sqrt(at.SqDistance2D(target)));
        AIFloat3 exit(target.x + (target.x-at.x) * overrun / terminal, 0.f,
            target.z + (target.z-at.z) * overrun / terminal);
        CTerrainManager::CorrectPosition(exit);
        const float exitDistance = std::sqrt(target.SqDistance2D(exit));
        const float exitExposure = RouteExposure(target, exit);
        // Include the reverse corridor and charge unknown distance too. Edges
        // are candidates, never assumed safe or preferred merely for being edges.
        const float cost = 2.f * ((distance + exitDistance) * (1.f + unknownReserve) + threatWeight * (exposure + exitExposure));
        if (cost < best) { best = cost; chosen = route; risk = (exposure + exitExposure) / std::max(1.f, distance + exitDistance); }
    }
    return chosen;
}

float CAirWaveTask::RouteLength(const AIFloat3& from, const AIFloat3& target) const
{
    float distance = 0.f;
    AIFloat3 at = from;
    for (const auto& point : ingress) { distance += std::sqrt(at.SqDistance2D(point)); at = point; }
    return distance + std::sqrt(at.SqDistance2D(target));
}

float CAirWaveTask::RouteExposure(const AIFloat3& from, const AIFloat3& to) const
{
    const float distance = std::sqrt(from.SqDistance2D(to));
    const int samples = std::clamp(int(distance / 256.f) + 1, 1, 128);
    float total = 0.f;
    const CThreatMap* threat = manager->GetCircuit()->GetThreatMap();
    for (int i = 0; i <= samples; ++i) {
        const float f = float(i) / samples;
        const AIFloat3 p(from.x + (to.x-from.x)*f, 0.f, from.z + (to.z-from.z)*f);
        float value = threat->GetAirThreatAtPos(p);
        if (missionPolicy && corridorPadding > 0.f && distance > 1.f) {
            const float dx = (to.x-from.x) / distance, dz = (to.z-from.z) / distance;
            AIFloat3 a(p.x-dz*corridorPadding,0.f,p.z+dx*corridorPadding);
            AIFloat3 b(p.x+dz*corridorPadding,0.f,p.z-dx*corridorPadding);
            CTerrainManager::CorrectPosition(a); CTerrainManager::CorrectPosition(b);
            value = std::max(value, std::max(threat->GetAirThreatAtPos(a), threat->GetAirThreatAtPos(b)));
        }
        total += value;
    }
    return total * distance / float(samples + 1);
}

void CAirWaveTask::ReturnHome(const char* reason)
{
    CCircuitAI* circuit = manager->GetCircuit();
    circuit->LOG("WAVE: returning reason=%s alive=%zu released=%zu initial=%i", reason, units.size(), releasedAt.size(), launchCount);
    EnterState(EState::RETURNING);
    attackAt.clear(); attackIssued.clear();
    returnFrames = WAVE_ATTACK_TIMEOUT;
    float exitRisk = 0.f;
    const auto exitRoute = missionPolicy && linesReady && !units.empty()
        ? PlanIngress(EndPos(*units.begin()), returnPos, exitRisk) : std::vector<AIFloat3>{};
    for (CCircuitUnit* unit : units) {
        unit->TrySetFireState(CCircuitDef::FireType::HOLD);
        // A released aircraft completes the planned straight egress before
        // turning home. Target disappearance must not force a U-turn over AA.
        const bool finishPass = linesReady && releasedAt.count(unit) != 0;
        // A loss abort during ingress must not send survivors onwards to the
        // far edge waypoint. Rejoin the nearest point of the travelled corridor.
        int returnIndex = int(ingress.size()) - 1;
        if (!finishPass && !ingress.empty()) {
            const AIFloat3 here = unit->GetPos(circuit->GetLastFrame());
            float nearest = here.SqDistance2D(returnPos);
            returnIndex = -1;
            for (size_t i = 0; i < ingress.size(); ++i) {
                const float d = here.SqDistance2D(ingress[i]);
                if (d < nearest) { nearest = d; returnIndex = int(i); }
            }
        }
        if (missionPolicy) {
            auto& route = returnRoutes[unit];
            route.clear();
            if (finishPass) {
                route.push_back(EndPos(unit));
                route.insert(route.end(), exitRoute.begin(), exitRoute.end());
            } else for (int i = returnIndex; i >= 0; --i) route.push_back(ingress[i]);
            route.push_back(returnPos);
            AIFloat3 at = unit->GetPos(circuit->GetLastFrame());
            float distance = 0.f;
            for (const auto& point : route) { distance += std::sqrt(at.SqDistance2D(point)); at = point; }
            returnFrames = std::max(returnFrames, int(FRAMES_PER_SEC * (45.f + air_geometry::TransitSeconds(distance, unit->GetCircuitDef()->GetSpeed()))));
            returnSteps[unit] = 0;
            AdvanceReturn(unit, circuit->GetLastFrame(), true);
            continue;
        }
        TRY_UNIT(circuit, unit,
            if (finishPass) unit->CmdMoveTo(EndPos(unit), 0, circuit->GetLastFrame() + WAVE_ATTACK_TIMEOUT);
            bool queued = finishPass;
            if (finishPass && missionPolicy) {
                for (const auto& point : exitRoute) {
                    unit->CmdMoveTo(point, UNIT_COMMAND_OPTION_SHIFT_KEY, circuit->GetLastFrame() + WAVE_ATTACK_TIMEOUT);
                }
            } else for (int i = returnIndex; i >= 0; --i) {
                    unit->CmdMoveTo(ingress[i], queued ? UNIT_COMMAND_OPTION_SHIFT_KEY : 0, circuit->GetLastFrame() + WAVE_ATTACK_TIMEOUT);
                    queued = true;
                }
            unit->CmdMoveTo(returnPos, queued ? UNIT_COMMAND_OPTION_SHIFT_KEY : 0,
                circuit->GetLastFrame() + WAVE_ATTACK_TIMEOUT);
        )
    }
}

bool CAirWaveTask::AdvanceReturn(CCircuitUnit* unit, int frame, bool force)
{
    auto route = returnRoutes.find(unit);
    if (route == returnRoutes.end()) return false;
    size_t& step = returnSteps[unit];
    const size_t before = step;
    while (step < route->second.size() && unit->GetPos(frame).SqDistance2D(route->second[step]) <= SQUARE(assemblyRadius)) ++step;
    if (step >= route->second.size()) return true;
    if (force || before != step) {
        CCircuitAI* circuit = manager->GetCircuit();
        TRY_UNIT(circuit, unit, unit->CmdMoveTo(route->second[step], 0, frame + returnFrames);)
    }
    return false;
}

void CAirWaveTask::EnterState(EState next)
{
	state_ = next;
	stateFrame = manager->GetCircuit()->GetLastFrame();
    if (next == EState::ATTACKING && missionPolicy && synchronize && staticAssault) {
        float longest = 0.f;
        for (auto* unit : units) longest = std::max(longest, air_geometry::TransitSeconds(
            std::sqrt(unit->GetPos(stateFrame).SqDistance2D(aim)), unit->GetCircuitDef()->GetSpeed()));
        for (auto* unit : units) attackAt[unit] = stateFrame + int(FRAMES_PER_SEC * air_geometry::AttackDelay(longest,
            std::sqrt(unit->GetPos(stateFrame).SqDistance2D(aim)), unit->GetCircuitDef()->GetSpeed()));
        manager->GetCircuit()->LOG("WAVE: synchronized terminal pass nominalImpact=%i aircraft=%zu", stateFrame + int(longest * FRAMES_PER_SEC), units.size());
    }
}

/*
 * Script hooks
 */
void CAirWaveTask::SetPlan(int m, const AIFloat3& a, float fd, float sp, float ov, int ft, int hf, float bd, int gr)
{
	mode = static_cast<EMode>(std::max(0, std::min(int(EMode::FEINT), m)));
	aim = a;
	CTerrainManager::CorrectPosition(aim);
	position = aim;
	formDistance = std::max(200.f, fd);
	spacing = std::max(32.f, sp);
	overrun = std::max(0.f, ov);
	formTimeout = std::max(0, ft);
	holdFrames = std::max(0, hf);
	bearingDeg = bd;
	groups = (gr >= 2) ? 2 : 1;
	linesReady = false;
	formedCount = 0;
	assembled.clear();
	EnterState(EState::FORMING);
}

CEnemyInfo* CAirWaveTask::GetStrikeTarget() const
{
	return (strikeTargetId < 0) ? nullptr : manager->GetCircuit()->GetEnemyInfo(strikeTargetId);
}

void CAirWaveTask::ExcludeStrikeRegion(const AIFloat3& centre, float radius)
{
    if (!std::isfinite(centre.x) || !std::isfinite(centre.z) || !std::isfinite(radius)
        || radius <= 0.f || excludedStrikeRegions.size() >= 8) return;
    excludedStrikeRegions.emplace_back(centre, std::min(radius, 10000.f));
}

bool CAirWaveTask::PickStrikeTarget(const AIFloat3& from, int preference, float minStaticCost, bool includeHeavy)
{
	CCircuitAI* circuit = manager->GetCircuit();
    performance::Scope measured(circuit, performance::AIR_STRIKE_TARGET);
	const AIFloat3 base = circuit->GetSetupManager()->GetBasePos();
	const SEnemyData* best = nullptr;
	float bestScore = -1.f;
    bool bestLocal = false;
    // Grid winds outrank every other candidate of this pick (owner 2026-11-01:
    // other winds stay valid targets but never ahead of a grid). Not for the
    // "deepest" preference, which ranks by distance alone.
    const bool gridRank = windGridMinimum > 0 && preference != 1;
    if (gridRank) RefreshWindGrids();
    bool bestGrid = false;
    requiredBombers = 0;
    int bestRequired = 0;
    float bestLocalAA = 0.f, bestRisk = 0.f;
    float blockedScore = -1.f;  // best finished static this wave is too small for
    int blockedRequired = 0;
    float enemyArmy = 0.f;
    for (const auto& e : circuit->GetEnemyManager()->GetHostileDatas())
        if (!e.IsDead() && !e.IsFake() && e.cdef != nullptr && e.cdef->IsMobile()) enemyArmy += e.cost;
    std::vector<AIFloat3> bestIngress;
    // The ordinary hostile set excludes peaceful economic structures. A
    // strategic strike must also consider the known peace-unit snapshot.
    const auto& hostile = circuit->GetEnemyManager()->GetHostileDatas();
    const auto& peaceful = circuit->GetEnemyManager()->GetPeaceDatas();
    const std::vector<const std::vector<SEnemyData>*> sets = safeFlight
        ? std::vector<const std::vector<SEnemyData>*>{&hostile, &peaceful}
        : std::vector<const std::vector<SEnemyData>*>{&hostile};
	for (const auto* candidates : sets) for (const SEnemyData& e : *candidates) {
		if (e.IsFake() || e.IsDead() || e.IsDying() || e.IsIgnore() || (e.cdef == nullptr)) {
			continue;
		}
		const bool isStatic = !e.cdef->IsMobile();
        if (operationPolicy && completedTargets.count(e.id)) continue;
        if (operationPolicy) {
            if (!air_geometry::OperationTargetClass(preference, !isStatic, e.cdef->IsAbleToFly(),
                e.cdef->IsAttacker(), e.cdef->GetExtractsM() > 0.f || e.cdef->IsWind(),
                allowedStrikeDefs.count(e.cdef->GetId()) != 0, operationPreference, e.cdef->IsRoleComm()) || e.pos.y < -SQUARE_SIZE * 5) continue;
            // Remembered contacts can guide reconnaissance, but cannot hold a
            // committed wave in an attack/search cycle against a hidden unit.
            CEnemyInfo* known = circuit->GetEnemyInfo(e.id);
            if (known == nullptr || known->IsHidden()) continue;
            if (preference == 6 && e.pos.SqDistance2D(returnPos) > SQUARE(localRadius)) continue;
        }
        if (std::any_of(excludedStrikeRegions.begin(), excludedStrikeRegions.end(), [&e](const auto& region) {
            return e.pos.SqDistance2D(region.first) <= region.second * region.second;
        })) continue;
		if (isStatic) {
			if (e.cost < minStaticCost) {
				continue;
			}
		} else if (!includeHeavy || (!(operationPolicy && preference >= 6) && !e.cdef->IsRoleHeavy()) || e.cdef->IsAbleToFly()) {
			continue;
		}
		float score;
        const bool earlyEco = e.cdef->GetExtractsM() > 0.f || e.cdef->IsWind();
        const bool economic = !e.cdef->IsAttacker() && isStatic;
        if (missionPolicy && ((preference == 2 && !earlyEco)
            || (preference == 3 && (!isStatic || !e.cdef->IsAttacker()))
            || (preference == 4 && !economic))) continue;
        float routeRisk = 0.f;
        float localAA = 0.f;
        bool forceShort = false;
        std::vector<AIFloat3> candidateRoute;
        int required = 0;
        if (safeFlight) {
            if (e.health <= 0.f || passDamage <= 0.f || (!committed && circuit->GetThreatMap()->GetAirThreatAtPos(e.pos) > maxThreat)) continue;
            if (missionPolicy) candidateRoute = PlanIngress(from, e.pos, routeRisk);
            if (operationPolicy && preference == 5 && !committed && routeRisk > routeCeiling) continue;
            required = missionPolicy ? air_geometry::RequiredForce(e.health, passDamage, damageMargin,
                routeRisk * riskScale, unknownReserve, armyReserve * std::min(2.f, enemyArmy / 10000.f))
                : static_cast<int>(std::ceil(e.health * damageMargin / passDamage));
            if (missionPolicy) {
                for (const auto& threat : hostile) {
                    if (threat.IsDead() || threat.IsFake() || threat.IsDying() || threat.cdef == nullptr || !threat.cdef->IsRoleAA()) continue;
                    const float radius = threat.cdef->GetMaxRange() + corridorPadding + assemblyRadius;
                    if (threat.pos.SqDistance2D(e.pos) <= radius * radius) localAA += threat.cost;
                }
                required += air_geometry::AttritionReserve(localAA, bomberMetal, localAAReserve);
            }
            if (requiredBombers == 0 || required < requiredBombers) requiredBombers = required;
            forceShort = !committed && (missionPolicy ? expectedCount < required : damageBudget < e.health * damageMargin);
        }
		if (preference == 1) {
			score = e.pos.SqDistance2D(base);                                   // deepest
		} else {
			score = e.cost / (1.f + std::sqrt(e.pos.SqDistance2D(from)) / 1000.f);  // value, discounted by distance
		}
        if (safeFlight) {
            const float length = std::max(1.f, std::sqrt(from.SqDistance2D(e.pos)));
            score /= 1.f + threatWeight * (missionPolicy ? routeRisk : RouteExposure(from, e.pos) / length);
            if (missionPolicy && preference == 3)
                score /= 1.f + std::sqrt(aim.SqDistance2D(e.pos)) / 1000.f;
            if (missionPolicy && earlyEco) {
                float nearby = 0.f;
                for (const auto& other : peaceful) if (!other.IsDead() && !other.IsFake() && other.cdef != nullptr
                    && (other.cdef->IsWind() || other.cdef->GetExtractsM() > 0.f)
                    && other.pos.SqDistance2D(e.pos) < SQUARE(240.f)) nearby += other.cost;
                score += nearby / (1.f + length / 1000.f) / (1.f + threatWeight * routeRisk);
            }
        }
        const bool district = operationPolicy && preference == 5 && committed;
        const bool local = district && e.pos.SqDistance2D(aim) <= SQUARE(localRadius);
        if (operationPolicy && preference == 5) {
            score *= allowedStrikeDefs.at(e.cdef->GetId());
            if (local) score *= 8.f;
        }
        if (preference != 1) score *= air_geometry::UnfinishedStrikeScale(e.isBeingBuilt, isStatic);
        if (committed && repickMaxPasses > 0.f && passDamage > 0.f && preference != 1)
            score *= air_geometry::RepickPassScale(e.health * damageMargin / (passDamage * float(std::max(1, expectedCount))),
                repickMaxPasses, repickPassPenalty, repickOverScale);
        if (forceShort) {
            // Too strong for this wave. A finished structure here still keeps
            // every lower-scored unfinished frame from being picked instead
            // (owner 2026-11-23): its small health is what made the frame
            // "killable" while the finished fusions and AFUS were not.
            if (preference != 1 && isStatic && !e.isBeingBuilt && score > blockedScore) {
                blockedScore = score; blockedRequired = required;
            }
            continue;
        }
        const bool grid = gridRank && e.cdef->IsWind() && WindGridOf(e.id) != nullptr;
		if ((grid != bestGrid && best != nullptr) ? grid
            : air_geometry::PreferDistrictTarget(district, local, bestLocal, score, bestScore)) {
			bestScore = score;
            bestLocal = local;
            bestGrid = grid;
			best = &e;
            bestRequired = required; bestIngress = candidateRoute;
            bestLocalAA = localAA; bestRisk = routeRisk;
		}
	}
	if (best == nullptr) {
		return false;
	}
    if (best->isBeingBuilt && !best->cdef->IsMobile() && blockedScore > bestScore && !bestGrid) {
        // Wait for the force the finished target needs rather than bomb a frame.
        requiredBombers = blockedRequired;
        circuit->LOG("WAVE: unfinished %s(%i) skipped: a finished target needs %i bombers, available %i",
            best->cdef->GetDef()->GetName(), best->id, blockedRequired, expectedCount);
        return false;
    }
    if (missionPolicy) {
        requiredBombers = bestRequired; ingress = bestIngress;
        staticAssault = best->cdef->IsAttacker() && !best->cdef->IsMobile();
        circuit->LOG("WAVE: mission target=%i required=%i available=%i route=%s unknown=%.2f army=%.0f localAA=%.0f risk=%.1f synchronized=%i",
            best->id, requiredBombers, expectedCount, ingress.empty() ? "direct" : "edge", unknownReserve, enemyArmy, bestLocalAA, bestRisk, synchronize && staticAssault);
    }
	strikeTargetId = best->id;
	aim = best->pos;
    int gridWinds = 0;
    if (const SWindGrid* grid = bestGrid ? WindGridOf(best->id) : nullptr) {
        // Aim at the grid's central wind so the bombs chain both ways.
        gridWinds = grid->count;
        CEnemyInfo* centre = circuit->GetEnemyInfo(grid->centreId);
        if (centre != nullptr && centre->GetUnit() != nullptr && !centre->IsHidden()
            && !completedTargets.count(grid->centreId)) {
            strikeTargetId = grid->centreId;
            aim = centre->GetPos();
        }
    }
	position = aim;
	circuit->LOG("WAVE: strike target %s(%i) cost %.0f at (%.0f, %.0f), preference %i, grid winds %i of %zu grids, unfinished %i",
			best->cdef->GetDef()->GetName(), strikeTargetId, best->cost, aim.x, aim.z, preference, gridWinds, windGrids.size(),
			int(best->isBeingBuilt));
	return true;
}

/*
 * Geometry
 */
float CAirWaveTask::PickSmartBearingDeg(const AIFloat3& baseDir) const
{
	CCircuitAI* circuit = manager->GetCircuit();
	CThreatMap* threatMap = circuit->GetThreatMap();
	if (units.empty() && !safeFlight) {
		return 0.f;
	}
	if (!units.empty()) threatMap->SetThreatType(*units.begin());
	const float baseAngle = std::atan2(baseDir.z, baseDir.x);
	float bestDeg = 0.f;
	float bestThreat = std::numeric_limits<float>::max();
	for (int i = 0; i < WAVE_BEARING_SAMPLES; ++i) {
		const float deg = (360.f * float(i)) / float(WAVE_BEARING_SAMPLES) - 180.f;
		const float angle = baseAngle + deg * float(M_PI) / 180.f;
		// The line stands at -dir * formDistance from the aim and flies dir.
		const AIFloat3 dir(std::cos(angle), 0.f, std::sin(angle));
		AIFloat3 stand(aim.x - dir.x * formDistance, aim.y, aim.z - dir.z * formDistance);
		AIFloat3 mid(aim.x - dir.x * formDistance * 0.5f, aim.y, aim.z - dir.z * formDistance * 0.5f);
		CTerrainManager::CorrectPosition(stand);
		CTerrainManager::CorrectPosition(mid);
		// Frontal is the cheapest flight; break ties toward it.
		float threat = threatMap->GetThreatAt(stand) + threatMap->GetThreatAt(mid) + std::fabs(deg) * 1e-4f;
        if (safeFlight) {
            AIFloat3 exit(aim.x + dir.x * overrun, 0.f, aim.z + dir.z * overrun);
            CTerrainManager::CorrectPosition(exit);
            const float distance = std::sqrt(returnPos.SqDistance2D(stand)) + formDistance
                + overrun + std::sqrt(exit.SqDistance2D(returnPos));
            threat = threatWeight * (RouteExposure(returnPos, stand) + RouteExposure(stand, exit)
                + RouteExposure(exit, returnPos)) + distance;
        }
		if (threat < bestThreat) {
			bestThreat = threat;
			bestDeg = deg;
		}
	}
	return bestDeg;
}

void CAirWaveTask::ComputeLines()
{
	CCircuitAI* circuit = manager->GetCircuit();
	const AIFloat3 base = missionPolicy && !ingress.empty() ? ingress.back() : circuit->GetSetupManager()->GetBasePos();
	AIFloat3 baseDir(aim.x - base.x, 0.f, aim.z - base.z);
	const float len = std::sqrt(baseDir.x * baseDir.x + baseDir.z * baseDir.z);
	if (len < 1.f) {
		baseDir = AIFloat3(1.f, 0.f, 0.f);
	} else {
		baseDir.x /= len;
		baseDir.z /= len;
	}
	float deg = bearingDeg;
	if (deg >= SMART_BEARING - 1.f) {
		deg = missionPolicy ? 0.f : PickSmartBearingDeg(baseDir);
	}
	usedBearingDeg = deg;
	const float baseAngle = std::atan2(baseDir.z, baseDir.x);
	groupDir.clear();
	groupCentre.clear();
	for (int g = 0; g < groups; ++g) {
		const float sign = (g == 0) ? 1.f : -1.f;
		const float angle = baseAngle + sign * deg * float(M_PI) / 180.f;
		const AIFloat3 dir(std::cos(angle), 0.f, std::sin(angle));
		AIFloat3 centre(aim.x - dir.x * formDistance, aim.y, aim.z - dir.z * formDistance);
		CTerrainManager::CorrectPosition(centre);
		groupDir.push_back(dir);
		groupCentre.push_back(centre);
	}
	linesReady = true;
    if (safeFlight) {
        // Assign nearby slots once, after the asynchronous release window.
        // ID order makes equal-distance ties independent of pointer addresses.
        std::vector<CCircuitUnit*> ordered(units.begin(), units.end());
        std::sort(ordered.begin(), ordered.end(), [](CCircuitUnit* a, CCircuitUnit* b) { return a->GetId() < b->GetId(); });
        std::vector<bool> used(ordered.size(), false);
        assemblyTravelFrames = 0;
        for (CCircuitUnit* unit : ordered) {
            int best = 0;
            float distance = std::numeric_limits<float>::max();
            for (size_t i = 0; i < ordered.size(); ++i) {
                if (used[i]) continue;
                slots[unit] = int(i);
                const float candidate = unit->GetPos(circuit->GetLastFrame()).SqDistance2D(SlotPos(unit));
                if (candidate < distance) { distance = candidate; best = int(i); }
            }
            slots[unit] = best;
            used[best] = true;
            assemblyTravelFrames = std::max(assemblyTravelFrames, int(std::ceil(FRAMES_PER_SEC *
                air_geometry::TransitSeconds(missionPolicy ? RouteLength(unit->GetPos(circuit->GetLastFrame()), SlotPos(unit)) : std::sqrt(distance), unit->GetCircuitDef()->GetSpeed()))));
        }
        stateFrame = circuit->GetLastFrame();
    }
    launchCount = safeFlight ? std::max(expectedCount, int(units.size())) : int(units.size());
	circuit->LOG("WAVE: %s lines ready: aim (%.0f, %.0f) bearing %+.0f deg, %i group(s), stand-off %.0f, spacing %.0f, %zu units",
			(mode == EMode::STRIKE) ? "strike" : "carpet", aim.x, aim.z, usedBearingDeg, groups, formDistance, spacing, units.size());
    if (safeFlight) circuit->LOG("WAVE: assembly travel=%i settle=%i seconds", assemblyTravelFrames / FRAMES_PER_SEC, formTimeout / FRAMES_PER_SEC);
}

int CAirWaveTask::LaneOf(int slot) const
{
	const int k = (groups <= 1) ? slot : (slot / 2);  // index within the group
	return (k == 0) ? 0 : (((k % 2) == 1) ? int((k + 1) / 2) : -int(k / 2));
}

AIFloat3 CAirWaveTask::SlotPos(CCircuitUnit* unit) const
{
	auto it = slots.find(unit);
	const int slot = (it == slots.end()) ? 0 : it->second;
	const int g = GroupOf(slot);
	if (!linesReady || (g >= int(groupDir.size()))) {
		return aim;
	}
	const AIFloat3& dir = groupDir[g];
	const AIFloat3& centre = groupCentre[g];
	const auto bounded = air_geometry::FormationSlot(groups <= 1 ? slot : slot / 2, maxWidth, spacing, rankSpacing);
    const float off = safeFlight ? bounded.lateral : spacing * float(LaneOf(slot));
    const float behind = safeFlight ? bounded.behind : 0.f;
	AIFloat3 p(centre.x - dir.z * off - dir.x * behind, centre.y, centre.z + dir.x * off - dir.z * behind);
	CTerrainManager::CorrectPosition(p);
	return p;
}

AIFloat3 CAirWaveTask::EndPos(CCircuitUnit* unit) const
{
	auto it = slots.find(unit);
	const int slot = (it == slots.end()) ? 0 : it->second;
	const int g = GroupOf(slot);
	if (!linesReady || (g >= int(groupDir.size()))) {
		return aim;
	}
	const AIFloat3& dir = groupDir[g];
	const AIFloat3 s = SlotPos(unit);
	const float run = formDistance + overrun;
    const auto bounded = air_geometry::FormationSlot(groups <= 1 ? slot : slot / 2, maxWidth, spacing, rankSpacing);
    const float extra = safeFlight ? bounded.behind : 0.f;
	AIFloat3 p(s.x + dir.x * (run + extra), s.y, s.z + dir.z * (run + extra));
	CTerrainManager::CorrectPosition(p);
	return p;
}

bool CAirWaveTask::IsPastAim(CCircuitUnit* unit, int frame) const
{
	auto it = slots.find(unit);
	const int g = GroupOf((it == slots.end()) ? 0 : it->second);
	if (!linesReady || (g >= int(groupDir.size()))) {
		return true;
	}
	const AIFloat3& dir = groupDir[g];
	const AIFloat3& p = unit->GetPos(frame);
	return ((p.x - aim.x) * dir.x + (p.z - aim.z) * dir.z) > 0.f;
}

/*
 * Orders
 */
void CAirWaveTask::IssueForm(CCircuitUnit* unit)
{
	CCircuitAI* circuit = manager->GetCircuit();
	TRY_UNIT(circuit, unit,
		unit->CmdWantedSpeed(NO_SPEED_LIMIT);
        bool queued = false;
        if (missionPolicy && !operationPolicy && routed.insert(unit).second) for (const auto& point : ingress) {
            unit->CmdMoveTo(point, queued ? UNIT_COMMAND_OPTION_SHIFT_KEY : 0, circuit->GetLastFrame() + formTimeout + assemblyTravelFrames + FRAMES_PER_SEC * 30);
            queued = true;
        }
		unit->CmdMoveTo(SlotPos(unit), queued ? UNIT_COMMAND_OPTION_SHIFT_KEY : 0, circuit->GetLastFrame() + formTimeout + assemblyTravelFrames + FRAMES_PER_SEC * 30);
	)
}

void CAirWaveTask::IssueAttack(CCircuitUnit* unit)
{
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
    if (safeFlight && (outbound.count(unit) || releasedAt.count(unit))) return;
    if (missionPolicy && synchronize && staticAssault && attackAt.count(unit) && frame < attackAt[unit]) return;
    attackIssued.insert(unit);
    if (safeFlight) unit->TrySetFireState(CCircuitDef::FireType::OPEN);
	CEnemyInfo* target = ((mode == EMode::STRIKE) || (mode == EMode::DEEP)) ? GetStrikeTarget() : nullptr;
	TRY_UNIT(circuit, unit,
		unit->CmdWantedSpeed(NO_SPEED_LIMIT);
		if (target != nullptr) {
            if (safeFlight && !target->GetCircuitDef()->IsMobile()) unit->CmdAttackGround(target->GetPos(), 0, frame + WAVE_ATTACK_TIMEOUT);
			else unit->Attack(target, false, frame + WAVE_ATTACK_TIMEOUT);
		} else {
			// Attack-move down the lane: the bombers release on what they cross
			// and keep going, so the wave carpets the strip instead of stacking
			// on the first target.
			unit->CmdFightTo(EndPos(unit), 0, frame + WAVE_ATTACK_TIMEOUT);
		}
	)
}

/*
 * State machine
 */
void CAirWaveTask::Update()
{
    if (operationPolicy) { UpdateOperation(); return; }
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	if ((state_ == EState::PLANNED) || (state_ == EState::DONE)) {
		return;
	}
	if (units.empty()) {
		return;  // the wave died or was never handed units; script aborts it
	}
	if (!linesReady) {
        if (safeFlight && int(units.size()) < expectedCount && frame - stateFrame < joinFrames) return;
		ComputeLines();
		for (CCircuitUnit* unit : units) {
			IssueForm(unit);
		}
		return;
	}
    launchCount = std::max(launchCount, static_cast<int>(units.size()));
    if (safeFlight && state_ != EState::RETURNING
        && air_geometry::LossAbort(launchCount, static_cast<int>(units.size()), abortFraction)) {
        ReturnHome("loss threshold");
        return;
    }

	switch (state_) {
		case EState::FORMING: {
			int formed = 0;
			for (CCircuitUnit* unit : units) {
                const float distance = unit->GetPos(frame).SqDistance2D(SlotPos(unit));
                if (safeFlight && distance < SQUARE(assemblyRadius)) assembled.insert(unit);
                if (safeFlight && distance > SQUARE(assemblyRadius * 2.f)) assembled.erase(unit);
				if (safeFlight ? assembled.count(unit) != 0 : distance < SQUARE(WAVE_SLOT_RADIUS)) {
					++formed;
				} else if (!circuit->GetCallback()->Unit_HasCommands(unit->GetId())) {
					IssueForm(unit);
				}
			}
			formedCount = formed;
			const bool timedOut = (frame - stateFrame) > formTimeout + assemblyTravelFrames;
            const bool ready = float(formed) >= (safeFlight ? assemblyFraction : WAVE_FORMED_FRACTION) * float(units.size());
            if (safeFlight && timedOut && !ready) {
                circuit->LOG("WAVE: assembly incomplete formed=%i total=%zu radius=%.0f", formed, units.size(), assemblyRadius);
                ReturnHome("assembly incomplete"); return;
            }
			if (ready || timedOut) {
				circuit->LOG("WAVE: line %s with %i of %zu after %i s; %s",
						timedOut ? "timed out" : "formed", formed, units.size(), (frame - stateFrame) / FRAMES_PER_SEC,
						(holdFrames > 0) ? "holding" : "attacking");
				if (holdFrames > 0) {
					EnterState(EState::HOLDING);
				} else {
					EnterState(EState::ATTACKING);
					for (CCircuitUnit* unit : units) {
						IssueAttack(unit);
					}
				}
			}
		} break;

		case EState::HOLDING: {
			if ((frame - stateFrame) > holdFrames) {
				circuit->LOG("WAVE: hold over after %i s; attacking", (frame - stateFrame) / FRAMES_PER_SEC);
				EnterState(EState::ATTACKING);
				for (CCircuitUnit* unit : units) {
					IssueAttack(unit);
				}
			}
		} break;

		case EState::ATTACKING: {

            if (safeFlight) {
                for (CCircuitUnit* unit : units) {
                    if (missionPolicy && !attackIssued.count(unit)) IssueAttack(unit);
                    auto shot = releasedAt.find(unit);
                    if (shot != releasedAt.end() && frame - shot->second >= FRAMES_PER_SEC * 3 && !outbound.count(unit)) {
                        outbound.insert(unit);
                        unit->TrySetFireState(CCircuitDef::FireType::HOLD);
                        TRY_UNIT(circuit, unit, unit->CmdMoveTo(EndPos(unit), 0, frame + WAVE_ATTACK_TIMEOUT);)
                    }
                }
                if (outbound.size() == units.size()) {
                    bool past = true;
                    for (CCircuitUnit* unit : units) if (!IsPastAim(unit, frame)) { past = false; break; }
                    if (past) { ReturnHome("pass complete"); return; }
                }
            }
			bool over = false;
			const char* why = "";
			if ((mode == EMode::STRIKE) || (mode == EMode::DEEP)) {
				CEnemyInfo* target = GetStrikeTarget();
				if ((target == nullptr) || (target->GetUnit() == nullptr)) {
					over = true;
					why = "strike target gone";
				}
			} else {
				int past = 0;
				for (CCircuitUnit* unit : units) {
					if (IsPastAim(unit, frame)) {
						++past;
					}
				}
				if (past * 2 >= int(units.size())) {
					over = true;
					why = "half the wave is past the aim";
				}
			}
			if (!over && ((frame - stateFrame) > WAVE_ATTACK_TIMEOUT)) {
				over = true;
				why = "attack timed out";
			}
			if (over) {
                if (safeFlight) { ReturnHome(why); return; }
				circuit->LOG("WAVE: run over (%s) with %zu survivors; releasing to native bombing", why, units.size());
				EnterState(EState::DONE);
				manager->AbortTask(this);
				return;
			}
		} break;

        case EState::RETURNING: {
            bool home = true;
            for (CCircuitUnit* unit : units) {
                const bool arrived = missionPolicy ? AdvanceReturn(unit, frame) : unit->GetPos(frame).SqDistance2D(returnPos) <= SQUARE(600.f);
                if (!arrived) home = false;
            }
            if (home || frame - stateFrame > returnFrames) {
                circuit->LOG("WAVE: returned alive=%zu reachedHome=%i", units.size(), home);
                EnterState(EState::DONE);
                manager->AbortTask(this);
                return;
            }
        } break;

		default: break;
	}
}

void CAirWaveTask::SetOperationPolicy(bool attack, int preference, const AIFloat3& assembly, float lead, float ceiling, float radius)
{
    if (!std::isfinite(assembly.x) || !std::isfinite(assembly.z) || !std::isfinite(lead)
        || !std::isfinite(ceiling) || !std::isfinite(radius)) return;
    operationPolicy = true;
    offensive = attack;
    operationPreference = preference;
    targetFallbacks.clear();
    assemblyPos = assembly;
    CTerrainManager::CorrectPosition(assemblyPos);
    escortLead = std::clamp(lead, 128.f, 1200.f);
    routeCeiling = std::max(0.f, ceiling);
    localRadius = std::clamp(radius, 256.f, 10000.f);
}

void CAirWaveTask::AddTargetFallback(int preference)
{
    if (!operationPolicy || !offensive || preference == operationPreference
        || (preference != 0 && preference != 2 && preference != 3 && preference != 4
            && preference != 5 && preference != 7 && preference != 8 && preference != 9)) return;
    if (std::find(targetFallbacks.begin(), targetFallbacks.end(), preference) == targetFallbacks.end())
        targetFallbacks.push_back(preference);
}

void CAirWaveTask::SetAttackHandoffPolicy(bool earlyApproach, float priority, float radius)
{
    if (!std::isfinite(priority) || !std::isfinite(radius)) return;
    earlyAttackApproach = earlyApproach;
    immediateStrikePriority = std::max(0.f, priority);
    immediateStrikeRadius = std::clamp(radius, 0.f, 10000.f);
}

void CAirWaveTask::SetImmediateKillPasses(float passes)
{
    immediateKillPasses = std::isfinite(passes) ? std::clamp(passes, 0.f, 100.f) : 0.f;
}

void CAirWaveTask::SetGhostImmediateRadius(float radius)
{
    ghostImmediateRadius = std::isfinite(radius) ? std::clamp(radius, 0.f, 10000.f) : 0.f;
}

void CAirWaveTask::AllowGhostImmediateDef(CCircuitDef* def)
{
    if (def != nullptr) ghostImmediateDefs.insert(def->GetId());
}

void CAirWaveTask::SetRepickPolicy(float maxPasses, float passPenalty, float overScale)
{
    if (!std::isfinite(maxPasses) || !std::isfinite(passPenalty) || !std::isfinite(overScale)) return;
    repickMaxPasses = std::clamp(maxPasses, 0.f, 100.f);
    repickPassPenalty = std::clamp(passPenalty, 0.f, 10.f);
    repickOverScale = std::clamp(overScale, 0.f, 1.f);
}

void CAirWaveTask::SetRegroupPolicy(float standoff, int timeoutSeconds, bool betweenPasses)
{
    if (!std::isfinite(standoff)) return;
    regroupStandoff = std::clamp(standoff, 0.f, 6000.f);
    regroupTimeoutFrames = std::clamp(timeoutSeconds, 0, 120) * FRAMES_PER_SEC;
    regroupBetweenPasses = betweenPasses;
}

void CAirWaveTask::SetWindGridPolicy(int minimum, int depth, float link, float priority)
{
    if (!std::isfinite(link) || !std::isfinite(priority)) return;
    windGridMinimum = std::clamp(minimum, 0, 1000);
    windGridDepth = std::clamp(depth, 1, 50);
    windGridLink = std::clamp(link, 16.f, 400.f);
    windGridPriority = std::max(0.f, priority);
    windGridFrame = -100000;
    windGrids.clear(); windGridIndex.clear();
}

void CAirWaveTask::SetWindGridLength(int length)
{
    windGridLength = std::clamp(length, 0, 50);
    windGridFrame = -100000;
}

void CAirWaveTask::AddWindGridDef(CCircuitDef* def)
{
    if (def != nullptr && !def->IsMobile()) windGridDefs.insert(def->GetId());
    windGridFrame = -100000;
}

void CAirWaveTask::SetChainPolicy(float radius, int passLimit, float linkScale)
{
    if (!std::isfinite(radius) || !std::isfinite(linkScale)) return;
    chainRadius = std::clamp(radius, 0.f, 10000.f);
    chainPassLimit = std::clamp(passLimit, 1, 100);
    chainLinkScale = std::clamp(linkScale, 1.f, 4.f);
}

void CAirWaveTask::AddChainDef(CCircuitDef* def, float priority, int group)
{
    if (def == nullptr || !std::isfinite(priority) || priority <= 0.f) return;
    chainDefs[def->GetId()] = SChainDef{priority, std::clamp(group, -1, 63)};
}

void CAirWaveTask::AddChainCluster(int group, float priority, int minCount, int minLong, int minShort)
{
    if (group < 0 || group > 63 || !std::isfinite(priority) || priority <= 0.f || chainClusters.size() >= 32) return;
    SChainCluster rule;
    rule.group = group; rule.priority = priority;
    rule.minCount = std::clamp(minCount, 1, 1000);
    rule.minLong = std::clamp(minLong, 1, 100);
    rule.minShort = std::clamp(minShort, 1, rule.minLong);
    chainClusters.push_back(rule);
    // Best rule first: a cluster takes the first rule it meets.
    std::stable_sort(chainClusters.begin(), chainClusters.end(),
        [](const SChainCluster& a, const SChainCluster& b) { return a.priority > b.priority; });
}

// Own (single-unit) chain priority of a def, 0 when it is not a chain target.
float CAirWaveTask::ChainPriority(const CCircuitDef* def, int& group) const
{
    group = -1;
    if (def == nullptr || def->IsAbleToFly()) return 0.f;
    const bool stationary = !def->IsMobile();
    if (chainFromStrikeDefs) {
        // Owner 2026-12-04: an explicit chain def (T2: enemy commanders) ranks too, mobile or not.
        const auto own = chainDefs.find(def->GetId());
        if (own != chainDefs.end()) return own->second.priority;
        if (!stationary) return 0.f;
        const auto found = allowedStrikeDefs.find(def->GetId());
        return found == allowedStrikeDefs.end() ? 0.f : found->second * std::max(1.f, def->GetCostM());
    }
    const auto found = chainDefs.find(def->GetId());
    if (found != chainDefs.end()) { group = found->second.group; return found->second.priority; }
    if (!stationary || chainDefaultStatic <= 0.f) return 0.f;
    // BAR objectifies walls (neutral); never spend a pass on one.
    if (manager->GetCircuit()->GetBuilderManager()->IsReclaimWallDef(def)) return 0.f;
    return chainDefaultStatic;
}

float CAirWaveTask::ChainPitch(CCircuitDef* def)
{
    const auto found = chainPitch.find(def->GetId());
    if (found != chainPitch.end()) return found->second;
    const float pitch = std::max(16.f, float(std::max(def->GetDef()->GetXSize(), def->GetDef()->GetZSize())) * SQUARE_SIZE);
    chainPitch[def->GetId()] = pitch;
    return pitch;
}

/*
 * The next target of a chained attack (owner 2026-12-02). Runs only at chain
 * events: a target's death (once per frame at most, from OnUnitIdle or
 * Update) or the end of a pass, never per frame. One pass over this AI's
 * enemy contacts; cluster members within radius + margin are flood-filled
 * through link-sized buckets per group, O(contacts + members * local density).
 * Engine reads: one footprint read per def, cached for the task's life.
 */
bool CAirWaveTask::TryChainStrike(CEnemyInfo* current, const char* reason)
{
    if (!ChainEnabled() || GetBomberCount() == 0) return false;
    auto* circuit = manager->GetCircuit();
    const int frame = circuit->GetLastFrame();
    chainFrame = frame;
    const AIFloat3 centre = OperationCentre();
    const float radiusSq = SQUARE(chainRadius);
    const float margin = 480.f;  // cluster members just outside the range still count towards its size
    const float gatherSq = SQUARE(chainRadius + margin);
    const bool clusters = !chainFromStrikeDefs && !chainClusters.empty();
    struct SCandidate { CEnemyInfo* enemy; float priority; float distanceSq; int group; float pitch; };
    std::vector<SCandidate> members;     // grouped defs, for clusters
    CEnemyInfo* best = nullptr;
    float bestPriority = 0.f, bestDistance = 0.f;
    int bestCluster = 0;
    const auto eligible = [&](CEnemyInfo* enemy, float distanceSq) {
        if (distanceSq > radiusSq) return false;
        const auto passes = chainPasses.find(enemy->GetId());
        if (passes != chainPasses.end() && passes->second >= chainPassLimit) return false;
        const AIFloat3& pos = enemy->GetPos();
        return !std::any_of(excludedStrikeRegions.begin(), excludedStrikeRegions.end(), [&pos](const auto& region) {
            return pos.SqDistance2D(region.first) <= SQUARE(region.second);
        });
    };
    const auto consider = [&](CEnemyInfo* enemy, float priority, float distanceSq, int cluster) {
        const bool isCurrent = enemy == current;
        const bool bestCurrent = best == current;
        if (best == nullptr || priority > bestPriority
            || (priority == bestPriority && (isCurrent != bestCurrent ? isCurrent
                : (distanceSq < bestDistance || (distanceSq == bestDistance && enemy->GetId() < best->GetId()))))) {
            best = enemy; bestPriority = priority; bestDistance = distanceSq; bestCluster = cluster;
        }
    };
    for (const auto& entry : circuit->GetEnemyInfos()) {
        CEnemyInfo* enemy = entry.second;
        const auto* data = enemy->GetData();
        CCircuitDef* def = enemy->GetCircuitDef();
        if (def == nullptr || enemy->GetUnit() == nullptr || data->IsFake() || data->IsDead() || data->IsDying()
            || enemy->IsHidden() || completedTargets.count(enemy->GetId())) continue;
        const bool stationary = !def->IsMobile();
        if (!stationary && !enemy->IsInLOS()) continue;  // a mobile target only while seen
        const AIFloat3& pos = enemy->GetPos();
        if (pos.y < -SQUARE_SIZE * 5) continue;
        const float distanceSq = centre.SqDistance2D(pos);
        if (distanceSq > gatherSq) continue;
        int group = -1;
        float priority = ChainPriority(def, group);
        if (priority <= 0.f) continue;
        if (clusters && group >= 0 && stationary) members.push_back({enemy, priority, distanceSq, group, ChainPitch(def)});
        priority *= air_geometry::UnfinishedStrikeScale(enemy->IsBeingBuilt(), stationary);
        if (eligible(enemy, distanceSq)) consider(enemy, priority, distanceSq, 0);
    }
    if (clusters && !members.empty()) {
        // Components per group: neighbours within linkScale * the larger footprint.
        float maxLink = 0.f;
        for (const auto& m : members) maxLink = std::max(maxLink, m.pitch * chainLinkScale);
        const auto cellKey = [maxLink](const AIFloat3& p, int dx, int dz) {
            return (static_cast<long long>(int(p.x / maxLink) + dx) << 32)
                ^ static_cast<long long>(static_cast<unsigned int>(int(p.z / maxLink) + dz));
        };
        std::unordered_map<long long, std::vector<int>> cells;
        for (int i = 0; i < int(members.size()); ++i) cells[cellKey(members[i].enemy->GetPos(), 0, 0)].push_back(i);
        std::vector<int> component(members.size(), -1), open, group;
        std::vector<float> xs, zs;
        for (int seed = 0; seed < int(members.size()); ++seed) {
            if (component[seed] >= 0) continue;
            group.clear(); open.assign(1, seed); component[seed] = seed;
            while (!open.empty()) {
                const int i = open.back(); open.pop_back();
                group.push_back(i);
                const AIFloat3& p = members[i].enemy->GetPos();
                for (int dx = -1; dx <= 1; ++dx) for (int dz = -1; dz <= 1; ++dz) {
                    const auto cell = cells.find(cellKey(p, dx, dz));
                    if (cell == cells.end()) continue;
                    for (int j : cell->second) {
                        if (component[j] >= 0 || members[j].group != members[i].group) continue;
                        const float link = std::max(members[i].pitch, members[j].pitch) * chainLinkScale;
                        if (p.SqDistance2D(members[j].enemy->GetPos()) <= SQUARE(link)) { component[j] = seed; open.push_back(j); }
                    }
                }
            }
            if (group.size() < 2) continue;
            xs.clear(); zs.clear();
            AIFloat3 sum;
            float pitch = 0.f;
            for (int i : group) {
                const AIFloat3& p = members[i].enemy->GetPos();
                xs.push_back(p.x); zs.push_back(p.z); sum += p;
                pitch = std::max(pitch, members[i].pitch);
            }
            const int columns = air_geometry::DistinctLines(xs, pitch);
            const int rows = air_geometry::DistinctLines(zs, pitch);
            const int count = int(group.size());
            float clusterPriority = 0.f;
            for (const auto& rule : chainClusters) {
                if (rule.group != members[seed].group) continue;
                if (air_geometry::ChainClusterQualifies(count, columns, rows, rule.minCount, rule.minLong, rule.minShort)) {
                    clusterPriority = rule.priority; break;
                }
            }
            if (clusterPriority <= 0.f) continue;
            // Aim at the eligible member nearest the centroid: the bombs chain both ways.
            const AIFloat3 centroid = sum / float(count);
            CEnemyInfo* aimAt = nullptr;
            float aimDistance = 0.f, aimRange = 0.f;
            for (int i : group) {
                CEnemyInfo* enemy = members[i].enemy;
                if (!eligible(enemy, members[i].distanceSq)) continue;
                const float d = centroid.SqDistance2D(enemy->GetPos());
                if (aimAt == nullptr || d < aimDistance || (d == aimDistance && enemy->GetId() < aimAt->GetId())) {
                    aimAt = enemy; aimDistance = d; aimRange = members[i].distanceSq;
                }
            }
            if (aimAt != nullptr) consider(aimAt, clusterPriority, aimRange, count);
        }
    }
    if (best == nullptr) return false;
    chainStarted = true;
    if (best == current) {
        // The victim still ranks first: the attack order stands, the next pass counts afresh.
        releasedAt.clear(); attackBomberReleases = 0; attackFirstRelease = -1; attackLastRelease = -1;
        circuit->LOG("WAVE: chain keep target=%i priority=%.1f passes=%i reason=%s", best->GetId(), bestPriority,
            chainPasses[best->GetId()], reason);
        return true;
    }
    const int previous = strikeTargetId;
    strikeTargetId = best->GetId(); aim = best->GetPos();
    operationTargetHealth = 0.f;
    if (!BeginOperationAttack("chain")) { strikeTargetId = previous; return false; }
    ++chainStrikes;
    circuit->LOG("WAVE: chain strike target=%s(%i) previous=%i priority=%.1f cluster=%i distance=%.0f n=%i reason=%s",
        best->GetCircuitDef()->GetDef()->GetName(), strikeTargetId, previous, bestPriority, bestCluster,
        std::sqrt(bestDistance), chainStrikes, reason);
    return true;
}

/*
 * Connected components of the known enemy winds, neighbours within
 * windGridLink. Cost: one pass over the AI's enemy contacts, then a flood fill
 * over winds only through link-sized buckets (each wind checks 9 buckets), so
 * O(contacts + winds * local density). Rebuilt at most twice a second per
 * wave; nothing is kept across frames but ids, resolved again at use.
 */
void CAirWaveTask::RefreshWindGrids()
{
    if (windGridMinimum <= 0) return;
    auto* circuit = manager->GetCircuit();
    const int frame = circuit->GetLastFrame();
    if (frame - windGridFrame < FRAMES_PER_SEC / 2) return;
    windGridFrame = frame;
    windGrids.clear(); windGridIndex.clear();
    std::vector<CEnemyInfo*> winds;
    for (const auto& entry : circuit->GetEnemyInfos()) {
        CEnemyInfo* enemy = entry.second;
        const auto* data = enemy->GetData();
        const CCircuitDef* def = enemy->GetCircuitDef();
        if (def == nullptr || !(def->IsWind() || windGridDefs.count(def->GetId())) || def->IsMobile() || data->IsFake() || data->IsDead()
            || data->IsDying() || enemy->IsHidden()) continue;
        winds.push_back(enemy);
    }
    if (int(winds.size()) < windGridMinimum) return;
    const auto cellKey = [this](const AIFloat3& p, int dx, int dz) {
        return (static_cast<long long>(int(p.x / windGridLink) + dx) << 32)
            ^ static_cast<long long>(static_cast<unsigned int>(int(p.z / windGridLink) + dz));
    };
    std::unordered_map<long long, std::vector<int>> cells;
    for (int i = 0; i < int(winds.size()); ++i) cells[cellKey(winds[i]->GetPos(), 0, 0)].push_back(i);
    const float linkSq = SQUARE(windGridLink);
    std::vector<int> component(winds.size(), -1);
    std::vector<int> members, open;
    for (int seed = 0; seed < int(winds.size()); ++seed) {
        if (component[seed] >= 0) continue;
        members.clear(); open.assign(1, seed); component[seed] = seed;
        while (!open.empty()) {
            const int i = open.back(); open.pop_back();
            members.push_back(i);
            const AIFloat3& p = winds[i]->GetPos();
            for (int dx = -1; dx <= 1; ++dx) for (int dz = -1; dz <= 1; ++dz) {
                const auto cell = cells.find(cellKey(p, dx, dz));
                if (cell == cells.end()) continue;
                for (int j : cell->second) if (component[j] < 0 && p.SqDistance2D(winds[j]->GetPos()) <= linkSq) {
                    component[j] = seed; open.push_back(j);
                }
            }
        }
        if (int(members.size()) < windGridMinimum) continue;
        float minX = std::numeric_limits<float>::max(), minZ = minX, maxX = -minX, maxZ = -minX;
        AIFloat3 sum;
        bool visible = false;
        for (int i : members) {
            const AIFloat3& p = winds[i]->GetPos();
            minX = std::min(minX, p.x); maxX = std::max(maxX, p.x);
            minZ = std::min(minZ, p.z); maxZ = std::max(maxZ, p.z);
            sum += p;
            visible = visible || winds[i]->IsInLOS();
        }
        if (!air_geometry::WindGridQualifies(int(members.size()), maxX - minX, maxZ - minZ, windGridMinimum, windGridDepth, windGridLength)) continue;
        SWindGrid grid;
        grid.count = int(members.size());
        grid.centre = sum / float(members.size());
        grid.visible = visible;
        float nearest = std::numeric_limits<float>::max();
        for (int i : members) {
            const float d = grid.centre.SqDistance2D(winds[i]->GetPos());
            if (d < nearest || (d == nearest && winds[i]->GetId() < grid.centreId)) { nearest = d; grid.centreId = winds[i]->GetId(); }
        }
        const int index = int(windGrids.size());
        windGrids.push_back(grid);
        for (int i : members) windGridIndex[winds[i]->GetId()] = index;
    }
}

const CAirWaveTask::SWindGrid* CAirWaveTask::WindGridOf(int enemyId) const
{
    const auto it = windGridIndex.find(enemyId);
    return it == windGridIndex.end() ? nullptr : &windGrids[it->second];
}

// A visible wind grid within reach interrupts any target ranked below
// windGridPriority. Bombs on its central wind chain through the packed rows.
bool CAirWaveTask::TryWindGridStrike(CEnemyInfo* current)
{
    if (windGridMinimum <= 0 || windGridPriority <= 0.f) return false;
    RefreshWindGrids();
    if (windGrids.empty()) return false;
    if (current != nullptr && !current->IsHidden()) {
        // Already on a grid: never reset the passes between its winds.
        if (WindGridOf(current->GetId()) != nullptr) return false;
        const CCircuitDef* def = current->GetCircuitDef();
        const auto priority = def == nullptr ? allowedStrikeDefs.end() : allowedStrikeDefs.find(def->GetId());
        if (priority != allowedStrikeDefs.end() && priority->second >= windGridPriority
            && !def->IsMobile() && !def->IsAbleToFly()) return false;
        // An override victim from the explicit list (owner 2026-12-04) is kept as well.
        if (def != nullptr && immediateDefs.count(def->GetId()) && !def->IsMobile() && !def->IsAbleToFly()) return false;
    }
    auto* circuit = manager->GetCircuit();
    const AIFloat3 centre = OperationCentre();
    int bestIndex = -1;
    float bestDistance = 0.f;
    for (int i = 0; i < int(windGrids.size()); ++i) {
        const SWindGrid& grid = windGrids[i];
        if (!grid.visible || completedTargets.count(grid.centreId)) continue;
        const float distance = centre.SqDistance2D(grid.centre);
        if (distance > SQUARE(immediateStrikeRadius)) continue;
        if (std::any_of(excludedStrikeRegions.begin(), excludedStrikeRegions.end(), [&grid](const auto& region) {
            return grid.centre.SqDistance2D(region.first) <= SQUARE(region.second);
        })) continue;
        const SWindGrid* best = bestIndex < 0 ? nullptr : &windGrids[bestIndex];
        if (best == nullptr || grid.count > best->count || (grid.count == best->count
            && (distance < bestDistance || (distance == bestDistance && grid.centreId < best->centreId)))) {
            bestIndex = i; bestDistance = distance;
        }
    }
    if (bestIndex < 0) return false;
    const SWindGrid grid = windGrids[bestIndex];
    CEnemyInfo* target = circuit->GetEnemyInfo(grid.centreId);
    if (target == nullptr || target->GetUnit() == nullptr || target->IsHidden()) return false;
    const int previous = strikeTargetId;
    if (operationPhase == 2 && current == nullptr && previous >= 0
        && completedTargets.insert(previous).second) ++targetsDestroyed;
    strikeTargetId = grid.centreId; aim = target->GetPos();
    operationTargetHealth = 0.f;
    if (!BeginOperationAttack("wind-grid")) return false;
    circuit->LOG("WAVE: wind grid strike target=%i previous=%i winds=%i centre=(%.0f, %.0f) distance=%.0f",
        strikeTargetId, previous, grid.count, grid.centre.x, grid.centre.z, std::sqrt(bestDistance));
    return true;
}

bool CAirWaveTask::TryImmediateStrike()
{
    if (!committed || !offensive || operationPhase == 0 || immediateStrikeRadius <= 0.f) return false;
    auto* circuit = manager->GetCircuit();
    CEnemyInfo* current = GetStrikeTarget();
    if (RegroupEnabled() && !regroupedPick) {
        // Owner 2026-11-28: no straight dash at a new target from a scattered pass. While
        // regrouping, after the victim is gone, or once a bomb has dropped, the next target
        // is chosen by FinishRegroup from the rally.
        if (operationPhase == 4) return false;
        if (operationPhase == 2 && (current == nullptr || current->GetUnit() == nullptr || current->IsHidden()
            || attackBomberReleases > 0)) return false;
    }
    if (immediateStrikePriority <= 0.f) return TryWindGridStrike(current);
    // Owner 2026-12-02: once a T1 wave is chaining, its priority list decides; only the wind grid
    // stays an override (Hera 12-02: the converter handoff and the chain swapped targets each pass).
    // T2 chains keep the handoff, which there is the AFUS override.
    if (immediateDefs.empty() && ChainEnabled() && !chainFromStrikeDefs && chainStarted) return TryWindGridStrike(current);
    // Owner 2026-12-04: with an explicit override list (T1: geothermals, fusions) the wind block comes
    // first, and an override victim (block wind or listed def) is kept until it dies; the chain ranks
    // the same targets on top, so the two never swap targets pass after pass.
    const auto& handoff = immediateDefs.empty() ? allowedStrikeDefs : immediateDefs;
    if (!immediateDefs.empty()) {
        if (operationPhase == 2 && current != nullptr && !current->IsHidden()) {
            RefreshWindGrids();
            if (WindGridOf(current->GetId()) != nullptr) return false;
        }
        if (TryWindGridStrike(current)) return true;
    }
    // Owner 2026-12-16: a ghost handoff victim is kept while it stays unseen, the way a seen priority
    // victim is kept below (nearby AFUS must not swap). Once seen, the ordinary rules take it over.
    if (ghostTargetId >= 0 && (current == nullptr || current->GetId() != ghostTargetId || current->IsInLOS()))
        ghostTargetId = -1;
    if (ghostTargetId >= 0 && operationPhase == 2 && current->GetUnit() != nullptr && !current->IsHidden()) return false;
    bool finishedOnly = false;
    float finishedFloor = 0.f;
    if (operationPhase == 2 && current != nullptr && current->IsInLOS() && !current->IsHidden()) {
        auto* def = current->GetCircuitDef();
        const auto priority = def == nullptr ? handoff.end() : handoff.find(def->GetId());
        // Keep the current priority victim: nearby AFUS must not reset each
        // other's bombing passes. No scan or repeated order while it survives.
        if (priority != handoff.end() && priority->second >= immediateStrikePriority
            && !def->IsMobile() && !def->IsAbleToFly()) {
            // An unfinished victim is kept only until a finished priority
            // structure is in reach (owner 2026-11-23): the scan below then
            // looks at finished ones alone and keeps the victim when none is.
            if (!current->IsBeingBuilt()) return false;
            finishedOnly = true;
            // Weights are tier * 1000 / cost: times cost, the tier value.
            finishedFloor = priority->second * def->GetCostM() * air_geometry::UNFINISHED_STRIKE_SCALE;
        }
    }
    const AIFloat3 centre = OperationCentre();
    CEnemyInfo* best = nullptr;
    float bestPriority = 0.f, bestDistance = 0.f;
    // Kill gate: the whole pack's pass damage, computed once per scan.
    const float packDamage = immediateKillPasses > 0.f ? passDamage * float(GetBomberCount()) * immediateKillPasses : 0.f;
    // Owner 2026-12-16: a ghost of a listed def (the AFUS), last seen finished, counts as seen when it is
    // within ghostImmediateRadius of the nearest bomber. Bomber positions are read once, and only when
    // such a ghost is met (a handful of AFUS a game): O(ghosts * bombers) on top of the one contact scan.
    std::vector<AIFloat3> bomberPositions;
    const auto ghostInReach = [&](CEnemyInfo* enemy, CCircuitDef* def, bool stationary, const AIFloat3& pos) {
        // The ghost the wave already flies at (mission or chain pick) is not re-picked: no repeat order.
        if (ghostImmediateRadius <= 0.f || enemy == current || enemy->IsInLOS() || !stationary || enemy->IsBeingBuilt()
            || !ghostImmediateDefs.count(def->GetId()) || ghostHandedOff.count(enemy->GetId())) return false;
        if (bomberPositions.empty()) {
            const int frame = circuit->GetLastFrame();
            for (auto* unit : units) if (IsOperationBomber(unit)) bomberPositions.push_back(unit->GetPos(frame));
        }
        const float reachSq = SQUARE(ghostImmediateRadius);
        return std::any_of(bomberPositions.begin(), bomberPositions.end(), [&pos, reachSq](const AIFloat3& p) {
            return p.SqDistance2D(pos) <= reachSq;
        });
    };
    // The live per-AI contact set includes peaceful economy, without the
    // asynchronous threat snapshot's visibility delay. One scan; no route/AA
    // planner or aircraft-by-enemy loop on this reactive path.
    for (const auto& entry : circuit->GetEnemyInfos()) {
        auto* enemy = entry.second;
        const auto* data = enemy->GetData();
        auto* def = enemy->GetCircuitDef();
        if (def == nullptr || enemy->GetUnit() == nullptr || data->IsFake() || data->IsDead() || data->IsDying()
            || enemy->IsHidden() || completedTargets.count(enemy->GetId())) continue;
        const auto found = handoff.find(def->GetId());
        if (found == handoff.end()) continue;
        const bool stationary = !def->IsMobile() && !def->IsAbleToFly();
        if (finishedOnly && enemy->IsBeingBuilt()) continue;
        // Finished before unfinished (UnfinishedStrikeScale): same order as the launch pick.
        const std::pair<int, float> scaled(found->first,
            found->second * air_geometry::UnfinishedStrikeScale(enemy->IsBeingBuilt(), stationary));
        const auto* priority = &scaled;
        const auto& pos = enemy->GetPos();
        const float distance = centre.SqDistance2D(pos);
        // A ghost in reach passes the sight and range tests (its range is to the nearest bomber);
        // the priority, kill, depth and excluded-region gates stay those of a seen target.
        const bool ghost = ghostInReach(enemy, def, stationary, pos);
        // Off an unfinished victim, any finished structure whose tier value
        // beats the victim's scaled one takes over (a finished fusion leads
        // an unfinished AFUS; converters do not).
        if (!air_geometry::ImmediateStrikeCandidate(priority->second,
            finishedOnly ? std::min(immediateStrikePriority, priority->second) : immediateStrikePriority,
            enemy->IsInLOS() || ghost, stationary, ghost ? 0.f : distance, immediateStrikeRadius)
            || (finishedOnly && priority->second * def->GetCostM() < finishedFloor)
            || pos.y < -SQUARE_SIZE * 5) continue;
        if (immediateKillPasses > 0.f && (data->GetHealth() <= 0.f || packDamage < data->GetHealth() * damageMargin)) continue;
        if (std::any_of(excludedStrikeRegions.begin(), excludedStrikeRegions.end(), [&pos](const auto& region) {
            return pos.SqDistance2D(region.first) <= SQUARE(region.second);
        })) continue;
        if (best == nullptr || priority->second > bestPriority
            || (priority->second == bestPriority && (distance < bestDistance
                || (distance == bestDistance && enemy->GetId() < best->GetId())))) {
            best = enemy; bestPriority = priority->second; bestDistance = distance;
        }
    }
    if (best == nullptr) return finishedOnly ? false : TryWindGridStrike(current);
    const int previous = strikeTargetId;
    // Preserve the ordinary disappeared-target accounting when acquisition
    // interrupts the dead-target branch, before replacing its identity.
    if (operationPhase == 2 && current == nullptr && previous >= 0
        && completedTargets.insert(previous).second) ++targetsDestroyed;
    strikeTargetId = best->GetId(); aim = best->GetPos();
    operationTargetHealth = 0.f;
    const bool ghost = !best->IsInLOS();  // only a ghost in reach gets this far unseen
    if (!BeginOperationAttack(ghost ? "ghost-priority" : "visible-priority")) return false;
    if (ghost) { ghostHandedOff.insert(best->GetId()); ghostTargetId = best->GetId(); ghostHandoffFrame = circuit->GetLastFrame(); }
    circuit->LOG("WAVE: immediate strike target=%s(%i) previous=%i distance=%.0f priority=%.1f unfinished=%i ghost=%i",
        best->GetCircuitDef()->GetDef()->GetName(), strikeTargetId, previous, std::sqrt(bestDistance), bestPriority,
        int(best->IsBeingBuilt()), int(ghost));
    return true;
}

bool CAirWaveTask::BeginOperationAttack(const char* reason)
{
    CEnemyInfo* target = GetStrikeTarget();
    if (target == nullptr || target->GetUnit() == nullptr || target->IsHidden()) return false;
    auto* circuit = manager->GetCircuit();
    const int frame = circuit->GetLastFrame();
    aim = target->GetPos();
    AIFloat3 dir = aim - OperationCentre(); dir.y = 0.f;
    const float length = std::sqrt(dir.SqLength2D());
    dir = length > 1.f ? dir / length : AIFloat3(0.f, 0.f, 1.f);
    operationPhase = 2;
    operationIdle.clear(); operationArrived.clear(); operationDestinations.clear(); releasedAt.clear();
    attackBomberReleases = 0; attackFirstRelease = -1; attackLastRelease = -1;
    for (auto* unit : units) {
        if (IsOperationBomber(unit)) {
            // HOLD prevents incidental T1 attacks; explicit target attacks fire.
            // Issue once, before overflight; the engine owns aim/reload/passes.
            TRY_UNIT(circuit, unit, unit->Attack(target, false, frame + FRAMES_PER_SEC * 3600, false);)
        } else {
            const auto slot = air_geometry::FormationSlot(slots[unit], maxWidth, spacing, rankSpacing);
            const float forward = escortLead - std::min(slot.behind, escortLead * .5f);
            AIFloat3 p(aim.x-dir.z*slot.lateral+dir.x*forward, 0.f, aim.z+dir.x*slot.lateral+dir.z*forward);
            CTerrainManager::CorrectPosition(p);
            TRY_UNIT(circuit, unit, unit->CmdFightTo(p, 0, frame + FRAMES_PER_SEC * 3600);)
        }
    }
    circuit->LOG("WAVE: committed attack target=%i bombers=%i escorts=%zu offensive=%i handoff=%s distance=%.0f",
        strikeTargetId, GetBomberCount(), units.size()-GetBomberCount(), offensive, reason, length);
    return true;
}

void CAirWaveTask::BeginRegroup(const char* reason, bool repass)
{
    auto* circuit = manager->GetCircuit();
    const int frame = circuit->GetLastFrame();
    CEnemyInfo* target = GetStrikeTarget();
    const AIFloat3 victim = (target != nullptr && target->GetUnit() != nullptr) ? target->GetPos() : aim;
    const AIFloat3 centre = OperationCentre();
    AIFloat3 toHome(assemblyPos.x-victim.x, 0.f, assemblyPos.z-victim.z);
    const float homeLength = std::sqrt(toHome.SqLength2D());
    AIFloat3 rally;
    if (centre.SqDistance2D(victim) >= SQUARE(regroupStandoff) || homeLength <= 1.f) {
        rally = centre;  // already clear of the target: close up where they are
    } else {
        rally = victim + toHome * (std::min(regroupStandoff, homeLength) / homeLength);
    }
    rally.y = 0.f;
    CTerrainManager::CorrectPosition(rally);
    // Bombers form up on the home side of the rally, escorts screen towards the target.
    AIFloat3 facing(victim.x-rally.x, 0.f, victim.z-rally.z);
    const float facingLength = std::sqrt(facing.SqLength2D());
    if (facingLength > 1.f) facing = facing / facingLength;
    else if (homeLength > 1.f) facing = toHome / -homeLength;
    else facing = AIFloat3(0.f, 0.f, 1.f);
    operationPhase = 4;
    regroupRepass = repass;
    regroupStartFrame = frame;
    operationIssuedFrame = frame;
    ++regroupCount;
    operationDestinations.clear(); operationArrived.clear(); operationIdle.clear(); operationReask.clear();
    // One MOVE per member per regroup: the same command volume as one cohort leg.
    for (auto* unit : units) {
        const bool bomber = IsOperationBomber(unit);
        const auto slot = air_geometry::FormationSlot(slots[unit], maxWidth, spacing, rankSpacing);
        const float forward = bomber ? -std::min(slot.behind, 600.f) : escortLead - std::min(slot.behind, escortLead * .5f);
        AIFloat3 p(rally.x-facing.z*slot.lateral+facing.x*forward, 0.f, rally.z+facing.x*slot.lateral+facing.z*forward);
        CTerrainManager::CorrectPosition(p);
        operationDestinations[unit] = p;
        TRY_UNIT(circuit, unit, unit->CmdMoveTo(p, 0, frame + FRAMES_PER_SEC * 3600);)
    }
    circuit->LOG("WAVE: regroup reason=%s target=%i rally=(%.0f, %.0f) from=%.0f bombers=%i aircraft=%zu repass=%i n=%i",
        reason, strikeTargetId, rally.x, rally.z, std::sqrt(rally.SqDistance2D(victim)), GetBomberCount(), units.size(),
        int(repass), regroupCount);
}

void CAirWaveTask::FinishRegroup(int arrived, int total, bool timedOut)
{
    auto* circuit = manager->GetCircuit();
    const int frame = circuit->GetLastFrame();
    circuit->LOG("WAVE: regrouped bombers=%i/%i after %is%s", arrived, total,
        (frame - regroupStartFrame) / FRAMES_PER_SEC, timedOut ? " (timeout)" : "");
    // From the rally the wave is cohesive again: the in-flight handoff scan runs once from here,
    // then a re-pass on a live target, then an ordinary staged route to the next pick.
    operationPhase = 2;
    releasedAt.clear(); attackBomberReleases = 0; attackFirstRelease = -1; attackLastRelease = -1;
    regroupedPick = true;
    const bool handed = TryImmediateStrike();
    regroupedPick = false;
    if (handed) return;
    CEnemyInfo* target = GetStrikeTarget();
    if (regroupRepass && target != nullptr && target->GetUnit() != nullptr && !target->IsHidden()
        && BeginOperationAttack("regrouped")) return;
    if (target == nullptr && strikeTargetId >= 0 && completedTargets.insert(strikeTargetId).second) ++targetsDestroyed;
    operationScanFrame = frame;
    if (NextOperationTarget()) return;
    operationPhase = 3;
    operationRoute = {searchPoints.empty() ? aim : searchPoints[searchIndex++ % searchPoints.size()]};
    operationLeg = 0;
    IssueOperationLeg();
}

bool CAirWaveTask::PickOperationTarget(const AIFloat3& from, float minStaticCost, bool includePrimary)
{
    if (!operationPolicy) return false;
    if (includePrimary && PickStrikeTarget(from, operationPreference, minStaticCost, operationPreference >= 6)) return true;
    int minimum = includePrimary ? requiredBombers : 0;
    for (int preference : targetFallbacks) {
        if (PickStrikeTarget(from, preference, minStaticCost, preference >= 6)) return true;
        if (requiredBombers > 0 && (minimum == 0 || requiredBombers < minimum)) minimum = requiredBombers;
    }
    requiredBombers = minimum;
    return false;
}

void CAirWaveTask::AllowImmediateDef(CCircuitDef* def, float priority)
{
    if (def != nullptr && std::isfinite(priority) && priority > 0.f)
        immediateDefs[def->GetId()] = priority;
}

void CAirWaveTask::AllowStrikeDef(CCircuitDef* def, float priority)
{
    if (def != nullptr && std::isfinite(priority) && priority > 0.f)
        allowedStrikeDefs[def->GetId()] = priority;
}

void CAirWaveTask::AddSearchPoint(const AIFloat3& point)
{
    if (!std::isfinite(point.x) || !std::isfinite(point.z) || searchPoints.size() >= 64) return;
    AIFloat3 p = point;
    CTerrainManager::CorrectPosition(p);
    searchPoints.push_back(p);
}

bool CAirWaveTask::IsOperationBomber(CCircuitUnit* unit) const
{
    return operationBomberDefs.count(unit->GetCircuitDef()->GetId()) != 0;
}

int CAirWaveTask::GetBomberCount() const
{
    int count = 0;
    for (auto* unit : units) if (IsOperationBomber(unit)) ++count;
    return count;
}

AIFloat3 CAirWaveTask::OperationCentre() const
{
    AIFloat3 centre;
    int count = 0;
    for (auto* unit : units) if (IsOperationBomber(unit)) {
        centre += unit->GetPos(manager->GetCircuit()->GetLastFrame());
        ++count;
    }
    if (count > 0) return centre / float(count);
    return assemblyPos;
}

void CAirWaveTask::PrepareOperationRoute()
{
    operationRoute.clear();
    AIFloat3 from = OperationCentre();
    auto points = ingress;
    points.push_back(aim);
    for (const auto& goal : points) {
        const int legs = air_geometry::CohortLegCount(std::sqrt(from.SqDistance2D(goal)), assemblyRadius);
        for (int i = 1; i <= legs; ++i) operationRoute.push_back(from + (goal-from)*(float(i)/legs));
        from = goal;
    }
}

void CAirWaveTask::IssueOperationLeg()
{
    if (operationLeg >= int(operationRoute.size())) return;
    auto* circuit = manager->GetCircuit();
    if (operationPhase == 2) {
        circuit->LOG("[INVARIANT] INV-121 AIR: stale formation MOVE after attack handoff target=%i", strikeTargetId);
        return;
    }
    if (air_geometry::FinalAttackLeg(earlyAttackApproach, operationPhase, operationLeg, int(operationRoute.size()))
        && BeginOperationAttack("final-approach")) return;
    const int frame = circuit->GetLastFrame();
    const AIFloat3 from = OperationCentre();
    const AIFloat3 goal = operationRoute[operationLeg];
    AIFloat3 dir(goal.x-from.x, 0.f, goal.z-from.z);
    const float length = std::sqrt(dir.SqLength2D());
    dir = length > 1.f ? dir / length : AIFloat3(0.f,0.f,1.f);
    operationDestinations.clear(); operationArrived.clear(); operationIdle.clear(); operationReask.clear();
    for (auto* unit : units) {
        const bool bomber = IsOperationBomber(unit);
        const auto slot = air_geometry::FormationSlot(slots[unit], maxWidth, spacing, rankSpacing);
        const float forward = bomber ? -std::min(slot.behind, 600.f) : escortLead - std::min(slot.behind, escortLead * .5f);
        AIFloat3 p(goal.x-dir.z*slot.lateral+dir.x*forward, 0.f, goal.z+dir.x*slot.lateral+dir.z*forward);
        CTerrainManager::CorrectPosition(p);
        operationDestinations[unit] = p;
        // Flight/fire state was set at task entry. TrySet* emits real engine
        // commands; repeating it here would triple every cohort movement burst.
        // One persistent leg per member, emitted only at a cohort transition.
        // Faster escorts reach the forward screen first and circle there.
        TRY_UNIT(circuit, unit, unit->CmdMoveTo(p, 0, frame + FRAMES_PER_SEC * 3600);)
    }
    operationIssuedFrame = frame;
    circuit->LOG("WAVE: operation leg=%i/%zu bombers=%i aircraft=%zu offensive=%i", operationLeg,
        operationRoute.size(), GetBomberCount(), units.size(), offensive);
}

bool CAirWaveTask::NextOperationTarget()
{
    const AIFloat3 centre = OperationCentre();
    expectedCount = std::max(1, GetBomberCount());
    damageBudget = passDamage * expectedCount;
    if (!PickOperationTarget(centre, 0.f)) return false;
    PrepareOperationRoute();
    operationLeg = 0;
    operationPhase = 1;
    operationTargetHealth = 0.f;
    EnterState(EState::ATTACKING);
    IssueOperationLeg();
    return true;
}

void CAirWaveTask::UpdateOperation()
{
    auto* circuit = manager->GetCircuit();
    const int frame = circuit->GetLastFrame();
    if (state_ == EState::PLANNED || state_ == EState::DONE || units.empty()) return;
    if (GetBomberCount() == 0) {
        if (frame-stateFrame < joinFrames && !committed) return;
        circuit->LOG("WAVE: operation exhausted targets=%i damage=%.0f escorts=%zu", targetsDestroyed, operationDamage, units.size());
        EnterState(EState::DONE);
        manager->AbortTask(this);
        return;
    }
    if (state_ == EState::RETURNING) {
        bool arrived = true;
        for (auto* unit : units) if (!AdvanceReturn(unit, frame)) arrived = false;
        if (arrived || frame-stateFrame > returnFrames) {
            circuit->LOG("WAVE: defensive return complete alive=%zu reachedHome=%i", units.size(), arrived);
            std::vector<CCircuitUnit*> damaged;
            for (auto* unit : units) if (unit->GetHealthPercent() < .95f) damaged.push_back(unit);
            EnterState(EState::DONE); manager->AbortTask(this);
            // A completed defensive mission may use normal repair/retreat
            // services. Offensive operations never reach this branch.
            for (auto* unit : damaged) manager->AssignTask(unit, manager->EnqueueRetreat());
        }
        return;
    }
    if (!linesReady) {
        if (GetBomberCount() < expectedCount && frame-stateFrame < joinFrames) return;
        // Stable ID ordering is O(n log n); no all-pairs nearest-slot assignment.
        std::vector<CCircuitUnit*> ordered(units.begin(), units.end());
        std::sort(ordered.begin(), ordered.end(), [](auto* a, auto* b) { return a->GetId() < b->GetId(); });
        int bombers = 0, fighters = 0;
        for (auto* unit : ordered) slots[unit] = IsOperationBomber(unit) ? bombers++ : fighters++;
        linesReady = true;
        operationRoute = {assemblyPos}; operationLeg = 0; operationPhase = 0;
        IssueOperationLeg();
        return;
    }
    if (TryImmediateStrike()) return;
    if (operationPhase == 0 || operationPhase == 1 || operationPhase == 3 || operationPhase == 4) {
        int arrived = 0, total = 0, escortArrived = 0, escortTotal = 0;
        for (auto* unit : units) {
            const auto dest = operationDestinations.find(unit);
            if (dest != operationDestinations.end() && unit->GetPos(frame).SqDistance2D(dest->second) <= SQUARE(assemblyRadius))
                operationArrived.insert(unit);
            if (IsOperationBomber(unit)) { ++total; if (operationArrived.count(unit)) ++arrived; }
            else { ++escortTotal; if (operationArrived.count(unit)) ++escortArrived; }
            if (dest != operationDestinations.end() && !operationArrived.count(unit)) {
                // Owner 2026-11-12 (ATG 11-11 waves 9/10/17 never left home): re-ask an
                // un-arrived member whose live queue does not end at its point, idle or
                // not, at most once per OPERATION_REASK_FRAMES. Two engine reads per
                // un-arrived member per re-ask; arrived members cost nothing.
                const bool idle = operationIdle.erase(unit) > 0;
                auto reask = operationReask.find(unit);
                if (idle || reask == operationReask.end() || frame >= reask->second) {
                    operationReask[unit] = frame + OPERATION_REASK_FRAMES;
                    auto* api = circuit->GetUnitAPI();
                    const int count = api->GetCMDQueueSize(unit->GetId());
                    if (count <= 0 || !api->LastMoveAt(unit->GetId(), count, dest->second.x, dest->second.z, 16.f)) {
                        TRY_UNIT(circuit, unit, unit->CmdMoveTo(dest->second, 0, frame + FRAMES_PER_SEC * 3600);)
                        if (!idle) ++operationReasks;
                    }
                }
            }
        }
        formedCount = arrived;
        if (operationPhase == 4) {
            const bool timedOut = frame - regroupStartFrame >= regroupTimeoutFrames;
            const bool ready = arrived >= std::max(1, int(std::ceil(total*assemblyFraction)));
            if (ready || timedOut) FinishRegroup(arrived, total, timedOut && !ready);
            return;
        }
        // Owner 2026-11-12: phase 0 never waits on escorts past assemblyTimeoutFrames.
        const int escortNeed = int(std::ceil(escortTotal*assemblyFraction));
        const bool assemblyTimedOut = operationPhase == 0 && assemblyTimeoutFrames > 0
            && operationIssuedFrame >= 0 && frame - operationIssuedFrame >= assemblyTimeoutFrames;
        // Actual arrivals latch. Never require fast fixed-wing units to arrive simultaneously.
        if (arrived < std::max(1, int(std::ceil(total*assemblyFraction)))
            || (operationPhase == 0 && !assemblyTimedOut && escortArrived < escortNeed)) return;
        if (operationPhase == 0 && (escortArrived < escortNeed || operationReasks > 0)) {
            circuit->LOG("WAVE: assembly %s bombers=%i/%i escorts=%i/%i reasks=%i after %is", assemblyTimedOut && escortArrived < escortNeed
                ? "timeout" : "done", arrived, total, escortArrived, escortTotal, operationReasks, (frame - operationIssuedFrame) / FRAMES_PER_SEC);
        }
        operationReasks = 0;
        if (operationPhase == 0) {
            committed = offensive;
            PrepareOperationRoute();
            operationLeg = 0; operationPhase = 1;
            EnterState(EState::ATTACKING); IssueOperationLeg(); return;
        }
        if (++operationLeg < int(operationRoute.size())) { IssueOperationLeg(); return; }
        if (operationPhase == 3) {
            if (frame-operationScanFrame < FRAMES_PER_SEC * 5) return;
            operationScanFrame = frame;
            if (NextOperationTarget()) return;
            if (!searchPoints.empty()) {
                operationRoute = {searchPoints[searchIndex++ % searchPoints.size()]}; operationLeg = 0;
                IssueOperationLeg();
            }
            return;
        }
        // A vanished/hidden target falls through to the existing retarget path.
        if (!BeginOperationAttack("arrived")) operationPhase = 2;
    }
    if (operationPhase != 2) return;
    CEnemyInfo* target = GetStrikeTarget();
    // Owner 2026-12-16: a ghost handoff victim that died unseen refuses the attack order. Once every
    // bomber's queue is empty (after a grace for the order to arrive) it is dropped like a lost target
    // (chain, then regroup). While unseen: one engine queue read, more only while queues are empty.
    if (target != nullptr && ghostTargetId == target->GetId() && !target->IsInLOS()
        && frame - ghostHandoffFrame >= FRAMES_PER_SEC * 2) {
        bool stalled = false;
        for (auto* unit : units) if (IsOperationBomber(unit)) {
            stalled = !circuit->GetCallback()->Unit_HasCommands(unit->GetId());
            if (!stalled) break;
        }
        if (stalled) {
            completedTargets.insert(ghostTargetId);
            circuit->LOG("WAVE: ghost target=%i dropped: every bomber idle", ghostTargetId);
            ghostTargetId = -1;
        }
    }
    if (target != nullptr && target->GetUnit() != nullptr && !target->IsHidden() && !completedTargets.count(target->GetId())) {
        const float health = target->GetUnit()->GetHealth();
        if (operationTargetHealth > health) operationDamage += operationTargetHealth-health;
        operationTargetHealth = health;
        if (ChainEnabled() && attackBomberReleases > 0) {
            // Owner 2026-12-02: when the pass is over (the regroup rule's test), attack the best
            // target in range at once, this one included while under its pass limit.
            const int need = std::max(1, int(std::ceil(GetBomberCount()*assemblyFraction)));
            if (((attackBomberReleases >= need && frame - attackLastRelease >= WAVE_REGROUP_SETTLE)
                || frame - attackFirstRelease >= WAVE_REGROUP_PASS_WINDOW)
                && chainCountedRelease != attackFirstRelease) {
                chainCountedRelease = attackFirstRelease;  // one count and one chain scan per pass
                ++chainPasses[target->GetId()];
                if (TryChainStrike(target, "pass complete")) return;
            }
        }
        if (RegroupEnabled() && regroupBetweenPasses && attackBomberReleases > 0) {
            // Owner 2026-11-28: the pass is over; gather and come back together instead of
            // each bomber looping over the target's AA on its own.
            const int need = std::max(1, int(std::ceil(GetBomberCount()*assemblyFraction)));
            if ((attackBomberReleases >= need && frame - attackLastRelease >= WAVE_REGROUP_SETTLE)
                || frame - attackFirstRelease >= WAVE_REGROUP_PASS_WINDOW) {
                BeginRegroup("pass complete", true);
                return;
            }
        }
        // A target order persists across reloads/passes. Only repair a genuinely empty queue.
        for (auto* unit : units) if (IsOperationBomber(unit) && operationIdle.erase(unit)
            && !circuit->GetCallback()->Unit_HasCommands(unit->GetId())) {
            TRY_UNIT(circuit, unit, unit->Attack(target, false, frame + FRAMES_PER_SEC * 3600, false);)
        }
        return;
    }
    // Owner 2026-12-02: the victim is gone; chain to the next target in range at once
    // (OnUnitIdle usually got here first). Only when nothing qualifies does the regroup run.
    if (target == nullptr && strikeTargetId >= 0 && completedTargets.insert(strikeTargetId).second) ++targetsDestroyed;
    if (ChainEnabled() && chainFrame != frame
        && TryChainStrike(nullptr, target == nullptr ? "target destroyed" : "target lost")) return;
    if (frame-operationScanFrame < FRAMES_PER_SEC) return;
    operationScanFrame = frame;
    if (RegroupEnabled()) { BeginRegroup(target == nullptr ? "target destroyed" : "target lost", false); return; }
    if (NextOperationTarget()) return;
    if (!offensive) { ReturnHome("defensive threats cleared"); return; }
    operationPhase = 3;
    operationRoute = {searchPoints.empty() ? aim : searchPoints[searchIndex++ % searchPoints.size()]};
    operationLeg = 0;
    IssueOperationLeg();
}

} // namespace circuit
