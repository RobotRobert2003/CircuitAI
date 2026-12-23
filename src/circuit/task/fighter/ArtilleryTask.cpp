/*
 * ArtilleryTask.cpp
 *
 *  Created on: Jan 6, 2016
 *      Author: rlcevg
 */

#include <climits>
#include "task/fighter/ArtilleryTask.h"
#include "task/fighter/RouteTask.h"
#include "task/RetreatTask.h"
#include "map/ThreatMap.h"
#include "module/MilitaryManager.h"
#include "setup/SetupManager.h"
#include "terrain/TerrainManager.h"
#include "terrain/BattleAnalysis.h"
#include "terrain/path/PathFinder.h"
#include "terrain/path/QueryPathMulti.h"
#include "unit/action/FightAction.h"
#include "unit/action/MoveAction.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/enemy/EnemyManager.h"
#include "unit/enemy/ArtyField.h"
#include "map/MapManager.h"
#include "unit/CircuitUnit.h"
#include "unit/ally/AllyTeam.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include "spring/SpringMap.h"
#include "spring/SpringCallback.h"

#include "AISCommands.h"
#include <map>
#include <set>
#include "Log.h"
#include "Weapon.h"
#include "WeaponDef.h"
#include "WeaponMount.h"
#include "Damage.h"
#include "util/WeaponReach.h"
#include <vector>
#include "Feature.h"
#include "FeatureDef.h"

#include "task/fighter/MissileTargetPolicy.h"
#include <algorithm>
#include <cstring>
#include <string>

namespace circuit {

using namespace springai;

/*
 * 2026-11-06: Ambassador, Negotiator, Boreas and Arbiter do not shoot an
 * IDENTIFIED (def known) MOBILE enemy of tech level 1 (customParams.techlevel,
 * 1 when absent) that is idle or slow (SlowMissileSpeedAllowed: stationary, or
 * below min(top speed x 0.25, 12) elmos/s). Unidentified radar dots stay
 * targets. Commanders (no techlevel in BAR, so 1) are not exempt: the
 * commander priority stands.
 */
bool ArtyT1Exempt(const CCircuitDef* launcher, const CEnemyInfo* enemy)
{
    if ((launcher == nullptr) || (enemy == nullptr) || !IsT1ExemptLauncher(launcher->GetDef()->GetName())) return false;
    const CCircuitDef* d = enemy->GetCircuitDef();
    if ((d == nullptr) || !d->IsMobile() || d->IsRoleComm() || (d->GetTechLevel() > 1.5f)) return false;
    return SlowMissileSpeedAllowed(enemy->GetVel().SqLength2D(), d->GetSpeed(), true, FRAMES_PER_SEC);
}

static void T1ExemptDrop(CCircuitAI* circuit, CCircuitUnit* unit, const CEnemyInfo* e, const char* path)
{
    circuit->LOG("T1EXEMPT: %s %i drops %s %i identified T1 (%s)", unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(),
            (e && e->GetCircuitDef()) ? e->GetCircuitDef()->GetDef()->GetName() : "?", e ? e->GetId() : -1, path);
    TRY_UNIT(circuit, unit,
        unit->ClearPriorityTarget();
        unit->CmdStop();
    )
}

bool MissileTargetAllowed(const CCircuitDef* launcher, const CEnemyInfo* enemy)
{
    if (ArtyT1Exempt(launcher, enemy)) return false;
    if (!IsSlowTargetLauncher(launcher->GetDef()->GetName())) {  // 2026-11-07: + Arbiter
        // Thanatos: an unidentified radar dot only while stationary (same dot rule).
        if ((enemy != nullptr) && (enemy->GetCircuitDef() == nullptr) && IsDotPickLauncher(launcher->GetDef()->GetName())) {
            return SlowMissileSpeedAllowed(enemy->GetVel().SqLength2D(), 0.f, false, FRAMES_PER_SEC);
        }
        return true;
    }
    if (enemy == nullptr) return false;
    const CCircuitDef* def = enemy->GetCircuitDef();
    return SlowMissileSpeedAllowed(enemy->GetVel().SqLength2D(), def ? def->GetSpeed() : 0.f, def != nullptr, FRAMES_PER_SEC);
}
static bool LockPriority(const CMilitaryManager::SArtyCommInfo& info, const CEnemyInfo* e);
static bool GhostGone(CCircuitAI* circuit, int enemyId);
static bool ArtyUnsafeHere(CCircuitAI* circuit, CCircuitUnit* unit, const AIFloat3& pos, int frame);
static bool ArtyHoldBeforeMove(CCircuitAI* circuit, CCircuitUnit* unit, int frame, const AIFloat3& pos);
// Owner 2026-11-04 20:08Z: one ghost volley count per unit and ghost dark period.
// 2026-11-07: per launcher. Vanguard 5 volleys at heavy porc (1 other); Tremor is
// timed, so its need is in frames (105 s heavy, 45 s other).
static int GhostNeedFor(const CMilitaryManager::SArtySnipeInfo& si, const CCircuitDef* d, const CCircuitDef* launcher = nullptr)
{
	const bool heavy = (d != nullptr) && ((si.threats.count(d->GetId()) > 0) || (si.directThreats.count(d->GetId()) > 0));
	const std::string ln = (launcher != nullptr) ? launcher->GetDef()->GetName() : std::string();
	if (IsTimedGhostLauncher(ln)) return FRAMES_PER_SEC * (heavy ? 105 : 45);
	if (ln == "armvang") return heavy ? 5 : 1;
	// Owner 2026-11-25: Gauntlet / Agitator / Amputator ghosts get ghost_volleys_mid from the snipe launchers.
	if (!heavy && (d != nullptr) && (launcher != nullptr) && (si.defs.count(launcher->GetId()) > 0)
		&& (si.ghostMid.count(d->GetId()) > 0)) return si.ghostVolleysMid;
	return heavy ? si.volleys : si.ghostVolleysOther;
}
// 2026-11-07: a unit that gives ghost structures blind fire in its default pick:
// the close-in snipe units, plus Arbiter, Tremor and Vanguard by name.
static bool ArtyGhostPicker(const CMilitaryManager::SArtySnipeInfo& si, const CCircuitDef* cdef)
{
	if (!si.isEnabled || (cdef == nullptr)) return false;
	if (IsGhostPickLauncher(cdef->GetDef()->GetName())) return true;
	return (si.defs.count(cdef->GetId()) > 0) && (cdef->GetMaxRange(CCircuitDef::RangeType::LAND) >= si.closeMinRange);
}
static bool GhostDoneHas(const CMilitaryManager::SArtySnipeState& st, const CEnemyUnit* e)
{
	if (e == nullptr) return false;
	auto it = st.ghostDone.find(e->GetId());
	return (it != st.ghostDone.end()) && (it->second == e->GetDarkSince());
}
static void GhostDoneSet(CMilitaryManager::SArtySnipeState& st, const CEnemyUnit* e)
{
	if (e != nullptr) st.ghostDone[e->GetId()] = e->GetDarkSince();
}
static int& GhostCountRef(CMilitaryManager::SArtySnipeState& st, const CEnemyUnit* e)
{
	auto& c = st.ghostCount[e->GetId()];
	if (c.first != e->GetDarkSince()) c = std::make_pair(e->GetDarkSince(), 0);
	return c.second;
}
// A re-sighting (radar or LOS): its ghost counts start over.
static void GhostSeen(CMilitaryManager::SArtySnipeState& st, int id)
{
	st.ghostDone.erase(id);
	st.ghostCount.erase(id);
}
// Owner 2026-12-19 (artyfield): the ledger entries of enemies now in radar or LOS, or gone, are dropped every 10 s
// (the old FindTarget erased them on every call by a full loop). O(ledger size) per 10 s per launcher.
static void GhostPrune(CCircuitAI* circuit, CMilitaryManager::SArtySnipeState& st, int frame)
{
	if ((st.ghostPruneFrame >= 0) && (frame - st.ghostPruneFrame < FRAMES_PER_SEC * 10)) return;
	st.ghostPruneFrame = frame;
	CEnemyManager* mgr = circuit->GetEnemyManager();
	auto stale = [mgr](int id) {
		const CEnemyUnit* e = mgr->GetEnemyUnit(id);
		return (e == nullptr) || e->IsInRadarOrLOS();
	};
	for (auto it = st.ghostDone.begin(); it != st.ghostDone.end();) it = stale(it->first) ? st.ghostDone.erase(it) : std::next(it);
	for (auto it = st.ghostCount.begin(); it != st.ghostCount.end();) it = stale(it->first) ? st.ghostCount.erase(it) : std::next(it);
}

CArtilleryTask::CArtilleryTask(ITaskModule* mgr)
		: IFighterTask(mgr, FightType::ARTY, 1.f)
{
	position = manager->GetCircuit()->GetSetupManager()->GetBasePos();
}

CArtilleryTask::~CArtilleryTask()
{
}

bool CArtilleryTask::CanAssignTo(CCircuitUnit* unit) const
{
	// D-440: a definition with an engagement policy takes CEngagementTask
	// (TryMakeRangedTask); this task is the structure-bombarding artillery.
	return units.empty() && unit->GetCircuitDef()->IsRoleArty();
}

void CArtilleryTask::AssignTo(CCircuitUnit* unit)
{
	IFighterTask::AssignTo(unit);
	unit->CmdSetMoveState(CCircuitDef::MoveType::HOLD_POS);
	/*
	 * This task only ever ORDERS a structure (FindTarget skips IsMobile), but a
	 * unit holding position on fire-at-will shoots whatever wanders into range,
	 * so a Longbow parked at a porc line spent its salvos on passing boats. For
	 * `siege`-tagged artillery, return fire: it engages its ordered target and
	 * anything that attacks it, and nothing else. Restored to fire-at-will when
	 * the unit leaves the task, so a retreat or a squad reassignment behaves
	 * as before. Config-driven: the attribute is the switch.
	 */
	if (unit->GetCircuitDef()->IsAttrSiege()) {
		unit->CmdSetFireState(CCircuitDef::FireType::RETURN);
	}

	int squareSize = manager->GetCircuit()->GetPathfinder()->GetSquareSize();
	CCircuitDef* cdef = unit->GetCircuitDef();
	ITravelAction* travelAction;
	if (cdef->IsAttrSiege()) {
		travelAction = new CFightAction(unit, squareSize);
	} else {
		travelAction = new CMoveAction(unit, squareSize);
	}
	unit->PushTravelAct(travelAction);
	travelAction->StateWait();
	unit->SetAllowedToJump(cdef->IsAbleToJump() && cdef->IsAttrJump());
}

void CArtilleryTask::RemoveAssignee(CCircuitUnit* unit)
{
	if (unit->GetCircuitDef()->IsAttrSiege()) {
		unit->CmdSetFireState(CCircuitDef::FireType::OPEN);
	}
	ghostFire.erase(unit->GetId());
	IFighterTask::RemoveAssignee(unit);
	if (units.empty()) {
		manager->AbortTask(this);
	}

	unit->CmdSetMoveState(unit->GetCircuitDef()->GetMoveState());  // default: CCircuitDef::MoveType::MANEUVRE
}

void CArtilleryTask::Start(CCircuitUnit* unit)
{
	Execute(unit);
}

bool CArtilleryTask::ForgetUnit(CCircuitUnit* unit)
{
	return IFighterTask::ForgetUnit(unit);
}

void CArtilleryTask::Stop(bool done)
{
	IFighterTask::Stop(done);
}

void CArtilleryTask::Update()
{
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();

	if (++updCount % 4 == 0) {
		for (CCircuitUnit* unit : units) {
			Execute(unit);
		}
	} else {
		for (CCircuitUnit* unit : units) {
			if (unit->IsForceUpdate(frame)) {
				Execute(unit);
			}
		}
	}
}

void CArtilleryTask::Execute(CCircuitUnit* unit)
{
	artyprof::Tick(manager->GetCircuit(), manager->GetCircuit()->GetLastFrame());  // artyfield profiler: minute lines
	artyprof::Scope profTotal(artyprof::TOTAL_EXECUTE);  // artyfield profiler: the whole Execute
	if (unit->Blocker() != nullptr) {
		return;  // Do not interrupt current action
	}

	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	if (ArtySpamRetreatStep(circuit, unit, frame)) {
		return;  // 2026-11-06: backing off from spam
	}
	if (ArtySnipeStep(circuit, unit, frame)) {
		return;  // owner 2026-11-03: sniping an outranging artillery structure
	}
	const AIFloat3& pos = unit->GetPos(frame);
	CEnemyInfo* bestTarget = FindTarget(unit, pos);
	// 2026-11-06: the previous default pick became identified T1: stop at once.
	{
		CMilitaryManager::SArtySnipeState& ps = circuit->GetMilitaryManager()->GetArtySnipeState(unit->GetId(), frame);
		if ((ps.pickTarget >= 0) && ((bestTarget == nullptr) || (bestTarget->GetId() != ps.pickTarget))) {
			CEnemyInfo* old = circuit->GetEnemyInfo(ps.pickTarget);
			if ((old != nullptr) && ArtyT1Exempt(unit->GetCircuitDef(), old)) T1ExemptDrop(circuit, unit, old, "pick");
		}
		ps.pickTarget = ((bestTarget != nullptr) && bestTarget->IsInRadarOrLOS()) ? bestTarget->GetId() : -1;
	}

	// Owner 2026-11-04 16:58Z: target lock. A commander / heavy pick breaks it
	// for now (it resumes after); else the locked target is kept until dead.
	{
		float lockDist = 0.f;
		CEnemyInfo* locked = ArtyLockGet(circuit, unit, frame, lockDist);
		const CMilitaryManager::SArtyCommInfo& lockInfo = circuit->GetMilitaryManager()->GetArtyCommInfo();
		// Owner 2026-11-24 23:38Z: a called snipe threat (FindTarget) breaks the lock too.
		const bool pickPriority = (bestTarget != nullptr) && bestTarget->IsInRadarOrLOS()
				&& (LockPriority(lockInfo, bestTarget) || (bestTarget->GetId() == callPick));
		const bool safeHere = !ArtyUnsafeHere(circuit, unit, pos, frame);
		if ((locked != nullptr) && safeHere && !(pickPriority && (bestTarget != locked) && !LockPriority(lockInfo, locked))) {
			if (ArtyLockDrive(circuit, unit, frame, locked, lockDist)) return;
		}
		if ((locked == nullptr) && (bestTarget != nullptr) && bestTarget->IsInRadarOrLOS()) {  // a priority pick leaves the lock to resume
			ArtyLockSet(circuit, unit, frame, bestTarget);
		}
	}

	{
		CMilitaryManager* gm = circuit->GetMilitaryManager();
		const CMilitaryManager::SArtySnipeInfo& gsi = gm->GetArtySnipeInfo();
		if (ArtyGhostPicker(gsi, unit->GetCircuitDef())) {
			CMilitaryManager::SArtySnipeState& g = gm->GetArtySnipeState(unit->GetId(), frame);
			if (bestTarget == nullptr) {
				g.ghostAim = -1;  // its volleys are not counted against an old aim
			} else if (!bestTarget->IsInRadarOrLOS() && (g.ghostAim >= 0) && (g.ghostAim != bestTarget->GetId())) {
				// Owner 2026-11-04 20:08Z: a ghost's volleys are not cut short by a
				// re-pick of another ghost; it keeps the unfinished one while it
				// stands, in range (a live pick still comes first).
				CEnemyInfo* ga = circuit->GetEnemyInfo(g.ghostAim);
				const float r = unit->GetCircuitDef()->GetMaxRange();
				if ((ga != nullptr) && !ga->IsInRadarOrLOS() && !GhostGone(circuit, ga->GetId())
					&& !GhostDoneHas(g, ga->GetData()) && (pos.SqDistance2D(ga->GetPos()) <= SQUARE(r)))
				{
					bestTarget = ga;
				}
			}
		}
	}

	// 2026-11-07: Arbiter/Thanatos take the radar-dot pick like the slow launchers:
	// known targets, then unidentified (stationary) dots, then ghosts.
	if ((bestTarget != nullptr) && !bestTarget->IsInRadarOrLOS()
		&& IsDotPickLauncher(unit->GetCircuitDef()->GetDef()->GetName())
		&& ArtyRadarDotStep(circuit, unit, frame, pos))
	{
		return;
	}
	if (bestTarget != nullptr) {
		if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();  // audit 11-04: never null here, guarded anyway

		// A commander can walk off: a short order so ATTACK never chases it out
		// of the firing spot; the next Execute re-picks (a structure if it left).
		const CCircuitDef* edef = bestTarget->GetCircuitDef();
		// Owner 00:29Z: a ghost pick gets a short order (re-issued each
		// Execute while the ghost lasts), so it cannot outlive the image.
		const int timeout = frame + FRAMES_PER_SEC * ((!bestTarget->IsInRadarOrLOS()) ? 8
				: ((edef != nullptr && edef->IsMobile()) ? 5 : 60));
		// Owner 21:36Z: a ghost pick is ground fire on its image; ArtySnipeStep
		// counts the volleys against it.
		const bool ghost = !bestTarget->IsInRadarOrLOS();
		CMilitaryManager* military = circuit->GetMilitaryManager();
		if (ArtyGhostPicker(military->GetArtySnipeInfo(), unit->GetCircuitDef())) {
			CMilitaryManager::SArtySnipeState& gst = military->GetArtySnipeState(unit->GetId(), frame);
			if (!ghost) {
				gst.ghostAim = -1;
				gst.ghostShots = 0;
			} else if (gst.ghostAim != bestTarget->GetId()) {
				gst.ghostAim = bestTarget->GetId();
				// Owner 05:45Z: a heavy ghost gets `volleys`, any other ghost structure
				// ghost_volleys_other (then waits for a fresh sighting, radar or LOS).
				// Owner 20:08Z: counted per dark period, kept across re-picks.
				const CMilitaryManager::SArtySnipeInfo& si = military->GetArtySnipeInfo();
				gst.ghostHeavy = (edef != nullptr) && ((si.threats.count(edef->GetId()) > 0) || (si.directThreats.count(edef->GetId()) > 0));
				gst.ghostNeed = GhostNeedFor(si, edef, unit->GetCircuitDef());
				gst.ghostShots = GhostCountRef(gst, bestTarget->GetData());
				circuit->LOG("ARTYPICK: %s %i tier ghost target %i", unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), bestTarget->GetId());
				circuit->LOG("SNIPE: %s %i fires blind on ghost %s %i at (%.0f, %.0f), volleys %i/%i", unit->GetCircuitDef()->GetDef()->GetName(),
						unit->GetId(), (edef != nullptr) ? edef->GetDef()->GetName() : "?", bestTarget->GetId(),
						bestTarget->GetPos().x, bestTarget->GetPos().z, gst.ghostShots, gst.ghostNeed);
			}
			// 2026-11-07: Tremor's ghost fire is timed: the frames it holds this ghost
			// order count (at most 1 s per call, per dark period, kept across re-picks).
			if (ghost && IsTimedGhostLauncher(unit->GetCircuitDef()->GetDef()->GetName())) {
				int& n = GhostCountRef(gst, bestTarget->GetData());
				if ((gst.ghostTickAim == bestTarget->GetId()) && (gst.ghostTick >= 0)) n += std::min(frame - gst.ghostTick, FRAMES_PER_SEC);
				gst.ghostTick = frame;
				gst.ghostTickAim = bestTarget->GetId();
				gst.ghostShots = n;
				if (n >= gst.ghostNeed) {
					GhostDoneSet(gst, bestTarget->GetData());
					circuit->LOG("SNIPE: %s %i fired %.0f s (%s) at ghost %i, leaves it until seen", unit->GetCircuitDef()->GetDef()->GetName(),
							unit->GetId(), float(n) / FRAMES_PER_SEC, gst.ghostHeavy ? "heavy" : "other", bestTarget->GetId());
					gst.ghostAim = -1;
					gst.ghostShots = 0;
					gst.ghostTickAim = -1;
					TRY_UNIT(circuit, unit,
						unit->CmdStop();
					)
					return;
				}
			} else {
				gst.ghostTickAim = -1;
			}
		}
		TRY_UNIT(circuit, unit,
			if (ghost) {
				unit->CmdAttackGround(bestTarget->GetPos(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
			} else if (bestTarget->GetUnit() != nullptr) {  // owner 16:57Z: the engine drops it on death, also when cheating
				unit->GetUnit()->Attack(bestTarget->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
			} else {  // no unit handle: a short ground-fire order, re-issued while it lives
				unit->CmdAttackGround(bestTarget->GetPos(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, std::min(timeout, frame + FRAMES_PER_SEC * 4));
			}
			if (!ghost) unit->CmdSetTarget(bestTarget);
		)
		return;
	}

	// Owner 2026-11-04 20:03Z: unidentified radar dots in range, after the
	// normal pick and before the idle ghost volley.
	if (ArtyRadarDotStep(circuit, unit, frame, pos)) {
		return;
	}

	if (FireAtGhost(unit, pos, frame)) {
		return;
	}

	// Owner 2026-11-08: the movers below (APPROACH99, the old path query / FIGHT)
	// only when nothing is in range to shoot and no ghost in range is owed a volley.
	if (ArtyHoldBeforeMove(circuit, unit, frame, pos)) {
		return;
	}

	// 2026-11-06 Task C: to 0.99 x range of the nearest reachable porc, outside real porc reach.
	if (ArtyApproach99(circuit, unit, frame, pos)) {
		return;
	}

	if (!IsQueryReady(unit)) {
		return;
	}

	if (pathTargets.pending) {  // artyfield: FindTarget left the far path targets for here
		artyprof::Scope s(artyprof::PATH_TARGETS);
		BuildPathTargets(unit, pos, enemyPositions);
	}
	if (enemyPositions.empty()) {
		FallbackSafePos(unit);
		return;
	}

	CCircuitDef* cdef = unit->GetCircuitDef();
	CThreatMap* threatMap = circuit->GetThreatMap();
	const float range = std::max(cdef->GetMaxRange()/* - threatMap->GetSquareSize()*/, (float)threatMap->GetSquareSize());

	CPathFinder* pathfinder = circuit->GetPathfinder();
	std::shared_ptr<IPathQuery> query = pathfinder->CreatePathMultiQuery(
			unit, threatMap,
			pos, range, enemyPositions);
	pathQueries[unit] = query;

	pathfinder->RunQuery(circuit->GetScheduler().get(), query, [this](const IPathQuery* query) {
		this->ApplyTargetPath(static_cast<const CQueryPathMulti*>(query));
	});
}

void CArtilleryTask::OnUnitIdle(CCircuitUnit* unit)
{
	IFighterTask::OnUnitIdle(unit);
	if (units.find(unit) != units.end()) {
		RemoveAssignee(unit);
	}
}

void CArtilleryTask::OnUnitMoveFailed(CCircuitUnit* unit)
{
	IFighterTask::OnUnitMoveFailed(unit);
}

void CArtilleryTask::OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	ArtySpamRetreatDamaged(manager->GetCircuit(), unit, attacker);
	IFighterTask::OnUnitDamaged(unit, attacker);
}

/*
 * Owner 2026-11-04 00:29Z: AI 10 kept blind-firing at a ghost image after it
 * was scouted dead and the image disappeared. A blind-fire target is gone when
 * the enemy manager no longer has it, it is hidden (its spot was seen empty),
 * dead or dying, or its spot is in our LOS now with nothing seen there. O(1).
 */
/*
 * Owner 2026-11-04 16:57Z: "If a wreck appears after firing, do not send
 * another salvo." A ghost's own wreck (feature "<def>_dead" / "<def>_heap")
 * within 64 of its spot, visible to us now: the engine returns only features
 * our ally team sees, so this is the live view, not the AI LOS map, which is
 * refreshed with the threat map every few seconds and let ground fire go on
 * at a seen wreck. One feature query per enemy at most every 0.5 s.
 */
static bool WreckSeen(CCircuitAI* circuit, const CEnemyUnit* e)
{
	if ((e == nullptr) || (e->GetCircuitDef() == nullptr)) return false;
	const int frame = circuit->GetLastFrame();
	auto& cache = circuit->GetMilitaryManager()->GetWreckCache();
	auto it = cache.find(e->GetId());
	if ((it != cache.end()) && (frame - it->second.first < FRAMES_PER_SEC / 2)) return it->second.second;
	if (cache.size() > 4096) cache.clear();
	const std::string name = e->GetCircuitDef()->GetDef()->GetName();
	bool seen = false;
	auto features = circuit->GetCallback()->GetFeaturesIn(e->GetPos(), 64.f);
	for (springai::Feature* f : features) {
		if (seen || (f == nullptr)) continue;
		springai::FeatureDef* fd = f->GetDef();
		if (fd != nullptr) {
			const std::string fn = fd->GetName();
			seen = (fn.size() > name.size()) && (fn.compare(0, name.size(), name) == 0)
				&& ((fn.compare(name.size(), std::string::npos, "_dead") == 0) || (fn.compare(name.size(), std::string::npos, "_heap") == 0));
			delete fd;
		}
	}
	utils::free_clear(features);
	cache[e->GetId()] = std::make_pair(frame, seen);
	return seen;
}

// nullptr: the ghost image still stands; else why it is gone.
static const char* GhostGoneWhy(CCircuitAI* circuit, int enemyId, bool wreck = true)
{
	const CEnemyUnit* e = circuit->GetEnemyManager()->GetEnemyUnit(enemyId);
	if ((e == nullptr) || e->IsDead() || ((e->GetData().losStatus & SEnemyData::LosMask::DYING) != 0)) return "dead";
	if (e->IsHidden()) return "seen empty";
	if (e->IsInLOS()) return nullptr;
	if (circuit->GetMapManager()->IsInLOS(e->GetPos())) return "seen empty";
	if (wreck && !e->IsInRadar() && WreckSeen(circuit, e)) return "wreck";
	return nullptr;
}

static bool GhostGone(CCircuitAI* circuit, int enemyId)
{
	return GhostGoneWhy(circuit, enemyId) != nullptr;
}

const char* GhostTargetGone(CCircuitAI* circuit, int enemyId)
{
	return (circuit != nullptr) ? GhostGoneWhy(circuit, enemyId) : "dead";
}

/*
 * Owner 2026-11-30 (Mescaline, AI 11 Ambassadors 27838/29986, 25:21-26:12): an
 * Amputator on identified radar stood 1050-1300 away (in range) while the
 * double-heavy group took both launchers past it to a Persecutor 1315-1550 away,
 * holding fire on the way. Rule (owner 2026-12-03: the six static artillery only, IsStaticArtyDef): a slow launcher (Ambassador, Negotiator,
 * Boreas) does not move forward while an enemy static is in range in LOS or on
 * identified radar: it fires until that static is dead; a static that went dark
 * in range first gets its ghost volleys (ghost rules, GhostNeedFor). Returns the
 * nearest such static (known before ghost), `ghost` says which; `exclude` is the
 * group's own threat. O(known enemies).
 */
// Owner 2026-12-03: the six static artillery this rule covers: Amputator, Gauntlet,
// Agitator (static arti) and Persecutor, Eviscerator, Rattlesnake (heavy static arti).
static bool IsStaticArtyDef(const CCircuitDef* d)
{
	if (d == nullptr) return false;
	const std::string n = d->GetDef()->GetName();
	return (n == "legcluster") || (n == "armguard") || (n == "corpun")
		|| (n == "cortoast") || (n == "legacluster") || (n == "armamb");
}

// Owner 2026-12-03: "in range" is actual weapon reach from where the launcher stands to the
// target's ground (engine reach: uphill shorter, downhill longer); flat range when unknown.
static float ArtyReachTo(CCircuitAI* circuit, const CCircuitDef* cdef, const AIFloat3& from, const AIFloat3& to, float range)
{
	const float standY = circuit->GetMap()->GetElevationAt(from.x, from.z);
	const float tgY = circuit->GetMap()->GetElevationAt(to.x, to.z);
	const float real = circuit->GetBattle()->ReachAt(cdef, standY, tgY);
	return (real > 0.f) ? real : range;
}

/*
 * Owner 2026-12-19 (artyfield): every full loop over the enemies below is now a scan of candidates from the ally
 * team's shared enemy grid (unit/enemy/ArtyField.h). Each scan keeps its old loop body unchanged and only gets its
 * records from an "each" visitor: the old one walks every enemy, the field one walks the grid's candidates in id
 * order. ArtyRun picks one (CIRCUIT_ARTY_FIELD=0: the old loops), times it (CIRCUIT_ARTY_PROFILE) and, with
 * CIRCUIT_ARTY_VERIFY, also runs the old loop on the same inputs and counts the calls whose answers differ.
 * A visitor's callback returns false to stop the walk (the old `break`); true is the old `continue`.
 */
namespace {
struct EachInfoAll {  // the old loop: this AI's enemy infos, ascending id
	CCircuitAI* circuit;
	template <class F> void operator()(F&& f) const {
		for (const auto& kv : circuit->GetEnemyInfos()) if (!f(kv.second)) return;
	}
};
struct EachInfoIds {  // field candidates, ascending id, resolved to this AI's infos
	CCircuitAI* circuit;
	const std::vector<int>& ids;
	template <class F> void operator()(F&& f) const {
		for (int id : ids) {
			CEnemyInfo* e = circuit->GetEnemyInfo(id);
			if ((e != nullptr) && !f(e)) return;
		}
	}
};
struct EachUnitAll {  // the old loop: the ally team's enemy units (unordered map order)
	CEnemyManager* mgr;
	template <class F> void operator()(F&& f) const {
		for (const auto& kv : mgr->GetEnemyUnits()) if (!f(kv.second)) return;
	}
};
struct EachUnitIds {  // field candidates, ascending id, resolved to the ally team's enemy units
	CEnemyManager* mgr;
	const std::vector<int>& ids;
	template <class F> void operator()(F&& f) const {
		for (int id : ids) {
			CEnemyUnit* e = mgr->GetEnemyUnit(id);
			if ((e != nullptr) && !f(e)) return;
		}
	}
};

// One candidate buffer per call site (no allocation after warm-up; sites do not nest into themselves).
std::vector<int>& FieldIds(int site)
{
	static std::array<std::vector<int>, artyprof::SITE_COUNT> buffers;
	return buffers[site];
}

template <class Legacy, class Fielded, class Same>
auto ArtyRun(int site, Legacy&& legacy, Fielded&& fielded, Same&& same) -> decltype(legacy())
{
	using R = decltype(legacy());
	if (!artyprof::UseField()) {
		artyprof::Scope s(site);
		return legacy();
	}
	R r{};
	{
		artyprof::Scope s(site);
		r = fielded();
	}
	if (artyprof::Verify()) {
		R o{};
		{
			artyprof::Scope s(site, true);
			o = legacy();
		}
		artyprof::Compare(site, same(r, o));
	}
	return r;
}
}  // namespace

// The ally team's shared enemy grid, current for this frame.
static CArtyField& ArtyFieldNow(CCircuitAI* circuit)
{
	CArtyField& f = circuit->GetAllyTeam()->GetArtyField();
	f.Refresh(circuit, circuit->GetLastFrame(), circuit->GetMilitaryManager()->GetArtySnipeInfo().fieldFrames);
	return f;
}

// The largest true reach (ArtyReachTo) of `cdef` anywhere on this map: the engine reach depends only on the height
// difference, so every difference within the map's height span is sampled 2 elmos apart (+16 between samples).
// Cached per def until the span grows (terrain deformed). O(span / 2) once per def. (From pa-perf1.)
static float ArtyReachBound(CCircuitAI* circuit, const CCircuitDef* cdef, float range)
{
	static std::unordered_map<int, std::pair<float, float>> bounds;  // def id -> (bound, span)
	const float span = std::max(0.f, circuit->GetMap()->GetMaxHeight() - circuit->GetMap()->GetMinHeight());
	auto it = bounds.find(cdef->GetId());
	if ((it != bounds.end()) && (it->second.second >= span)) return std::max(it->second.first, range);
	CBattleAnalysis* battle = circuit->GetBattle();
	float best = range;
	const float s = span + 2.f;
	for (float d = -s; d <= s; d += 2.f) best = std::max(best, battle->ReachAt(cdef, 0.f, d));
	best += 16.f;
	bounds[cdef->GetId()] = std::make_pair(best, span);
	return std::max(best, range);
}

// True when a def list the rules name holds a mobile def (then a scan of it also asks the mobile layers).
template <class Set> static bool DefsHaveMobile(CCircuitAI* circuit, const Set& defs)
{
	for (int id : defs) {
		const CCircuitDef* d = circuit->GetCircuitDefSafe(id);
		if ((d != nullptr) && d->IsMobile()) return true;
	}
	return false;
}

static bool SameIds(std::vector<int> a, std::vector<int> b)
{
	std::sort(a.begin(), a.end());
	std::sort(b.begin(), b.end());
	return a == b;
}

// Owner 2026-12-08 (fix 4, Tartar 12-07): the engine gives the AI a never-seen radar contact's
// position plus the radar error of our ally team (CUnit::GetErrorVector), which drifts smoothly
// up to 96 elmos and is halved by each active targeting facility (Pinpointer) of the ally team;
// speed comes without error. Finished allied targeting facilities, refreshed every 10 s. O(defs).
static float OwnRadarError(CCircuitAI* circuit, const CMilitaryManager::SArtySnipeInfo& si, int frame)
{
	if ((frame - si.radarErrorFrame >= FRAMES_PER_SEC * 10) || (frame < si.radarErrorFrame)) {
		si.radarErrorFrame = frame;
		int n = 0;
		for (int id : si.targetingFacilityDefs) n += circuit->GetAllyTeam()->FinishedCount(id);
		si.radarError = 96.f / float(1 << std::min(n, 6));
	}
	return si.radarError;
}

// Owner 2026-12-06 ("97-100% weapon range calculations in all ranged and artillery units use the true range, so
// units perched at their actual weapon range aren't just out of range"): the stand at `fraction` of the true reach
// from `aim`, along base + off (radians from the aim). The flat guess is moved to fraction x the reach from its own
// ground and checked once more (the reach changes slowly with the radius); never farther than the last test. O(1).
static AIFloat3 ArtyTrueStand(CCircuitAI* circuit, const CCircuitDef* cdef, const AIFloat3& aim, float angle, float fraction,
		float range, float scale = 1.f)
{
	const float cx = std::cos(angle), cz = std::sin(angle);
	auto at = [&](float r) { AIFloat3 c(aim.x + cx * r, 0.f, aim.z + cz * r); CTerrainManager::CorrectPosition(c); return c; };
	float r = range * fraction * scale;
	AIFloat3 c = at(r);
	for (int i = 0; i < 2; ++i) {
		const float next = ArtyReachTo(circuit, cdef, c, aim, range) * fraction * scale;
		if (!(next > 0.f) || (std::fabs(next - r) < 8.f)) break;
		r = (i == 1) ? std::min(r, next) : next;
		c = at(r);
	}
	return c;
}

static CEnemyInfo* ArtyStaticInRange(CCircuitAI* circuit, const CCircuitDef* cdef, const CMilitaryManager::SArtySnipeState& st,
		const AIFloat3& pos, float range, int exclude, bool& ghost)
{
	ghost = false;
	if ((cdef == nullptr) || !IsSlowMissileLauncher(cdef->GetDef()->GetName())) return nullptr;
	struct R { CEnemyInfo* e; bool ghost; };
	auto scan = [&](const auto& each) {
		const int canTargetCat = cdef->GetTargetCategory();
		CEnemyInfo* known = nullptr;
		CEnemyInfo* dark = nullptr;
		float knownSq = 1e30f, darkSq = 1e30f;
		each([&](CEnemyInfo* e) {
			const CCircuitDef* d = (e != nullptr) ? e->GetCircuitDef() : nullptr;
			if ((d == nullptr) || !IsStaticArtyDef(d) || d->IsIgnore() || (e->GetId() == exclude) || e->IsHidden()
				|| e->GetData()->IsDead() || e->GetData()->IsDying() || ((d->GetCategory() & canTargetCat) == 0)) return true;
			const AIFloat3& ep = e->GetPos();
			if (!cdef->HasSurfToWater() && (ep.y < -SQUARE_SIZE * 5)) return true;
			const float sq = pos.SqDistance2D(ep);
			if (sq > SQUARE(ArtyReachTo(circuit, cdef, pos, ep, range))) return true;  // not in actual weapon reach
			if (e->IsInRadarOrLOS()) {
				if ((sq < knownSq) && (e->GetUnit() != nullptr) && MissileTargetAllowed(cdef, e)) { known = e; knownSq = sq; }
			} else if ((sq < darkSq) && !GhostDoneHas(st, e->GetData()) && !GhostGone(circuit, e->GetId())) {
				dark = e;
				darkSq = sq;
			}
			return true;
		});
		if (known != nullptr) return R{known, false};
		return R{dark, dark != nullptr};
	};
	// artyfield: the six static artillery are structures: the STATIC layer within the true reach bound.
	const R r = ArtyRun(artyprof::STATIC_IN_RANGE,
		[&]() { return scan(EachInfoAll{circuit}); },
		[&]() {
			std::vector<int>& ids = FieldIds(artyprof::STATIC_IN_RANGE);
			ArtyFieldNow(circuit).Near(pos.x, pos.z, ArtyReachBound(circuit, cdef, range), CArtyField::STATIC, ids);
			return scan(EachInfoIds{circuit, ids});
		},
		[](const R& a, const R& b) { return (a.e == b.e) && (a.ghost == b.ghost); });
	ghost = r.ghost;
	return r.e;
}

// Owner 2026-12-04 (Stronghold ~26 min): Pulsar, Bulwark and Bastion are one equal tier,
// nearest first. The nearest finished porc_first structure in LOS or on identified radar
// within this slow launcher's actual weapon reach, other than `exclude`; nullptr when none.
// O(known enemies).
static CEnemyInfo* ArtyPorcFirstInRange(CCircuitAI* circuit, const CCircuitDef* cdef, const AIFloat3& pos, float range,
		int exclude, float& outSq)
{
	outSq = 1e30f;
	if ((cdef == nullptr) || !IsSlowMissileLauncher(cdef->GetDef()->GetName())) return nullptr;
	const auto& porcFirst = circuit->GetMilitaryManager()->GetArtyCommInfo().porcFirstDefs;
	if (porcFirst.empty()) return nullptr;
	struct R { CEnemyInfo* e; float sq; };
	auto scan = [&](const auto& each) {
		const int canTargetCat = cdef->GetTargetCategory();
		CEnemyInfo* best = nullptr;
		float bestSq = 1e30f;
		each([&](CEnemyInfo* e) {
			const CCircuitDef* d = (e != nullptr) ? e->GetCircuitDef() : nullptr;
			if ((d == nullptr) || (porcFirst.count(d->GetId()) == 0) || (e->GetId() == exclude) || e->IsHidden()
				|| !e->IsInRadarOrLOS() || e->IsBeingBuilt() || (e->GetUnit() == nullptr)
				|| e->GetData()->IsDead() || e->GetData()->IsDying() || ((d->GetCategory() & canTargetCat) == 0)
				|| !MissileTargetAllowed(cdef, e)) return true;
			const AIFloat3& ep = e->GetPos();
			if (!cdef->HasSurfToWater() && (ep.y < -SQUARE_SIZE * 5)) return true;
			const float sq = pos.SqDistance2D(ep);
			if ((sq >= bestSq) || (sq > SQUARE(ArtyReachTo(circuit, cdef, pos, ep, range)))) return true;
			best = e;
			bestSq = sq;
			return true;
		});
		return R{best, bestSq};
	};
	// artyfield: porc_first (Pulsar, Bulwark, Bastion) are structures; a mobile def in the list adds the mobile layers.
	const R r = ArtyRun(artyprof::PORC_FIRST,
		[&]() { return scan(EachInfoAll{circuit}); },
		[&]() {
			std::vector<int>& ids = FieldIds(artyprof::PORC_FIRST);
			const uint8_t layers = DefsHaveMobile(circuit, porcFirst) ? CArtyField::ALL : CArtyField::STATIC;
			ArtyFieldNow(circuit).Near(pos.x, pos.z, ArtyReachBound(circuit, cdef, range), layers, ids);
			return scan(EachInfoIds{circuit, ids});
		},
		[](const R& a, const R& b) { return a.e == b.e; });
	outSq = r.sq;
	return r.e;
}

/*
 * Owner 2026-11-04 15:23Z: recruitment for the overlap sequence. Every
 * Boreas/Negotiator/Ambassador of this AI (artillery_snipe units of at least
 * close_in_min_range) within recruit_radius of an anchor (the gather/hold
 * point, at go-in also every gathered member) joins threat `threatId`: stage
 * 2, gathering (go false) or going in with the synced volley (go true). Only
 * finished, living units in a task that runs ArtySnipeStep (CArtilleryTask, or
 * a CRouteTask: FRONT squads, spam lanes) and not on a snipe already; a squad
 * unit stays in its route task, whose route orders wait while the snipe owns
 * it (ArtySnipeOwns), so the squad script keeps a valid handle. O(team units x
 * anchors) per call: every 0.5 s per gathering unit, and once per go-in.
 */
static int RecruitArtillery(CCircuitAI* circuit, const std::vector<AIFloat3>& anchors, int threatId, bool direct,
		bool go, int goFrame, int frame, int& squad, bool apply = true, int exclude = -1)
{
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtySnipeInfo& info = military->GetArtySnipeInfo();
	squad = 0;
	std::vector<int> ids;
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* r = kv.second;
		if ((r == nullptr) || r->IsDead() || r->IsDestroying() || !r->IsFinished() || (r->GetId() == exclude)) continue;  // exclude: the counting unit itself
		const CCircuitDef* rdef = r->GetCircuitDef();
		// owner 2026-12-07: join_units (Vanguard, Catapult) are recruited like the launchers
		if ((rdef == nullptr) || ((info.defs.count(rdef->GetId()) == 0) && (info.joinDefs.count(rdef->GetId()) == 0))
			|| (rdef->GetMaxRange(CCircuitDef::RangeType::LAND) < info.closeMinRange)) continue;
		const AIFloat3 rp = r->GetPos(frame);
		bool close = false;
		for (const AIFloat3& a : anchors) {
			if (rp.SqDistance2D(a) <= SQUARE(info.recruitRadius)) { close = true; break; }
		}
		if (!close) continue;
		// Owner 2026-11-23 (Smolders, Ambassador 8801 left out 1526 from the Pulsar):
		// a launcher in the area that is not taken says why (only when recruiting).
		IUnitTask* task = r->GetTask();
		const bool inRoute = (task != nullptr) && (dynamic_cast<CRouteTask*>(task) != nullptr);
		const char* why = nullptr;
		int whyThreat = -1, whyStage = 0;
		if (task == nullptr) {
			why = "no task";
		} else if (!inRoute && (dynamic_cast<CArtilleryTask*>(task) == nullptr)) {
			why = (task->GetType() == IUnitTask::Type::RETREAT) ? "retreat task" : "another task";  // builder, defend, ...: not ours
		} else {
			auto sit = military->GetArtySnipeStates().find(r->GetId());
			if ((sit != military->GetArtySnipeStates().end()) && (sit->second.stage != 0)
				&& (frame - sit->second.lastCall <= FRAMES_PER_SEC * 10))
			{
				why = "on a snipe already";
				whyThreat = sit->second.threat;
				whyStage = sit->second.stage;
			}
		}
		if (why == nullptr) {  // owner 2026-11-30: a static in range is shot (or given its ghost volleys) first
			bool sg = false;
			if (ArtyStaticInRange(circuit, rdef, military->GetArtySnipeState(r->GetId(), frame), rp,
					rdef->GetMaxRange(CCircuitDef::RangeType::LAND), threatId, sg) != nullptr)
			{
				why = sg ? "ghost static in range" : "static in range";
			}
		}
		if (why != nullptr) {
			if (apply && (whyThreat != threatId)) {  // already on this threat: no news
				circuit->LOG("SNIPE: recruit for %i skips %s %i at %.0f from it: %s (task type %i, snipe %i stage %i)", threatId,
						rdef->GetDef()->GetName(), r->GetId(), std::sqrt(rp.SqDistance2D(anchors.back())), why,
						(task != nullptr) ? int(task->GetType()) : -1, whyThreat, whyStage);
			}
			continue;
		}
		ids.push_back(r->GetId());
		if (inRoute) ++squad;
	}
	if (!apply) return int(ids.size());  // 2026-11-19: count only (stage 0 area check)
	for (const int id : ids) {
		CMilitaryManager::SArtySnipeState& rs = military->GetArtySnipeState(id, frame);
		rs.stage = 2;
		rs.threat = threatId;
		rs.direct = direct;
		rs.target = -1;
		rs.volleys = 0;
		rs.stageFrame = frame;
		rs.lastCall = frame;
		rs.orderKey = -1;
		rs.go = go;
		rs.goFrame = go ? goFrame : -1;
		rs.syncWait = go;
		rs.atSpot = false;  // 2026-11-30: a stale "at the ring" from an earlier snipe would count it in a wave
		rs.atHold = false;
		rs.holdSince = -1;
		rs.gatherStart = -1;
		rs.hitFrame = -1;
		rs.lastHp = -1.f;
		rs.hasSnipeSpot = false;
		rs.spotFor = -1;
		rs.holding = false;
		rs.ghostAim = -1;
		rs.ghostShots = 0;
		rs.recruited = true;
	}
	return int(ids.size());
}

/*
 * Owner 2026-11-23 (Smolders: AI 12's Ambassador 14739 idle 1540 from a Pulsar
 * while AI 10's group of 6 went in on it): every allied BARb's artillery snipe
 * launchers, from the ally-team registry (CAllyTeam::GetAllySnipes, written
 * by ArtySnipeStep). Other teams only, alive, called within 10 s: free ones
 * (stage 0) within `radius` of an anchor, ones on `threatId`, of those the
 * ones going in, and the goFrame of a group still holding fire. O(allied
 * launchers).
 */
struct SAllySnipeCount {
	int freeNear = 0;
	int onIt = 0;
	int going = 0;
	int syncGo = -1;
};
static SAllySnipeCount AllySnipeCount(CCircuitAI* circuit, int threatId, const std::vector<AIFloat3>& anchors, float radius, int frame)
{
	SAllySnipeCount c;
	const int me = circuit->GetTeamId();
	CAllyTeam* allyTeam = circuit->GetAllyTeam();
	for (const auto& kv : allyTeam->GetAllySnipes()) {
		const CAllyTeam::SAllySnipe& a = kv.second;
		if ((a.team == me) || (frame - a.lastCall > FRAMES_PER_SEC * 10) || (allyTeam->GetFriendlyUnit(kv.first) == nullptr)) continue;
		if (a.stage != 0) {
			if (a.threat != threatId) continue;
			++c.onIt;
			if ((a.stage >= 2) && a.go) {
				++c.going;
				if ((a.stage == 2) && a.syncWait) c.syncGo = std::max(c.syncGo, a.goFrame);
			}
			continue;
		}
		auto sk = a.skip.find(threatId);
		if ((sk != a.skip.end()) && (frame < sk->second)) continue;  // it gave this threat up: it will not join
		const AIFloat3 p(a.x, 0.f, a.z);
		for (const AIFloat3& an : anchors) {
			if (p.SqDistance2D(an) <= SQUARE(radius)) { ++c.freeNear; break; }
		}
	}
	return c;
}

// The unit's snipe state into the ally-team registry; stale entries (30 s) and
// releases (60 s) pruned every 10 s.
static void AllySnipePublish(CCircuitAI* circuit, const CCircuitUnit* unit, const CMilitaryManager::SArtySnipeState& st,
		const AIFloat3& pos, int frame)
{
	CAllyTeam* allyTeam = circuit->GetAllyTeam();
	auto& reg = allyTeam->GetAllySnipes();
	CAllyTeam::SAllySnipe& a = reg[unit->GetId()];
	a.team = circuit->GetTeamId();
	a.threat = st.threat;
	a.stage = st.stage;
	a.go = st.go;
	a.syncWait = st.syncWait;
	a.atSpot = st.atSpot;
	a.goFrame = st.goFrame;
	a.hitFrame = st.hitFrame;
	a.holdSince = st.holdSince;
	a.first = (st.stage >= 2) && !st.recruited;  // owner 2026-11-30: started it itself (call_first_radius)
	a.lastCall = frame;
	a.x = pos.x;
	a.z = pos.z;
	a.skip.clear();
	a.skip.insert(st.skipUntil.begin(), st.skipUntil.end());
	int& pruned = allyTeam->AllySnipePruneFrame();
	if (frame - pruned >= FRAMES_PER_SEC * 10) {
		pruned = frame;
		for (auto it = reg.begin(); it != reg.end(); ) {
			if (frame - it->second.lastCall > FRAMES_PER_SEC * 30) it = reg.erase(it); else ++it;
		}
		auto& rel = allyTeam->GetAllySnipeReleases();
		for (auto it = rel.begin(); it != rel.end(); ) {
			if (frame - it->second.first > FRAMES_PER_SEC * 60) it = rel.erase(it); else ++it;
		}
	}
}

/*
 * Owner 2026-11-04 16:58Z: target lock (artillery_commander lock*). Returns
 * the unit's locked enemy while it is alive and identified (LOS or radar) and
 * worth keeping, else drops the lock (logged) and returns nullptr. `dist`: 2D
 * distance to it. A mobile lock farther than range + margin drops (no chase).
 * O(1).
 */
static bool LockPriority(const CMilitaryManager::SArtyCommInfo& info, const CEnemyInfo* e)
{
	const CCircuitDef* edef = (e != nullptr) ? e->GetCircuitDef() : nullptr;
	return (edef != nullptr) && (edef->IsRoleComm() || (info.porcFirstDefs.count(edef->GetId()) > 0)
		|| (info.heavyMaxSqSpeed.count(edef->GetId()) > 0));
}

CEnemyInfo* ArtyLockGet(CCircuitAI* circuit, CCircuitUnit* unit, int frame, float& dist)
{
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtyCommInfo& info = military->GetArtyCommInfo();
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if (!info.isEnabled || !info.lockEnabled || (info.defs.count(cdef->GetId()) == 0)) return nullptr;
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	if (st.lockId < 0) return nullptr;
	CEnemyInfo* e = circuit->GetEnemyInfo(st.lockId);
	const float range = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
	const char* why = nullptr;
	bool stop = false;
	if ((e == nullptr) || e->GetData()->IsDead() || e->GetData()->IsDying()) {
		why = "dead";
		stop = true;
	} else if (e->IsHidden()) {
		why = "seen empty";
		stop = true;
	} else if (!e->IsInRadarOrLOS()) {
		if (WreckSeen(circuit, e->GetData())) {
			why = "wreck";
			stop = true;
		} else {
			why = "lost from radar and LOS (ghost rules)";
		}
	} else if (ArtyT1Exempt(cdef, e)) {
		T1ExemptDrop(circuit, unit, e, "lock");
		why = "identified T1 (exempt)";
		stop = false;  // stopped above
	} else if (!MissileTargetAllowed(cdef, e)) {
        why = "moving too fast"; stop = true;
	} else if (e->GetCircuitDef() == nullptr) {
		why = "unidentified";
	} else {
		dist = unit->GetPos(frame).distance2D(e->GetPos());
		if (e->GetCircuitDef()->IsMobile() && (dist > range + info.lockMargin)) why = "moved out of range";
		// a step in is only for a target just out of reach; after a retreat or a
		// long pause (another task) the lock is stale: never walk back to it
		else if (dist > range * 1.5f) why = "far away";
		else if ((st.lockSeen >= 0) && (frame - st.lockSeen > FRAMES_PER_SEC * 30)) why = "away for 30 s (retreat or another task)";
	}
	st.lockSeen = frame;
	if (why == nullptr) return e;
	circuit->LOG("ARTY: %s %i target %s %i %s, lock drops", cdef->GetDef()->GetName(), unit->GetId(),
			(e != nullptr && e->GetCircuitDef() != nullptr) ? e->GetCircuitDef()->GetDef()->GetName() : "?", st.lockId, why);
	if (stop) {
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
		)
	}
	st.lockId = -1;
	st.lockOrderUntil = -1;
	st.lockStepping = false;
	return nullptr;
}

// Locks `e` (picked to shoot: identified, LOS or radar) when it qualifies.
void ArtyLockSet(CCircuitAI* circuit, CCircuitUnit* unit, int frame, CEnemyInfo* e)
{
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtyCommInfo& info = military->GetArtyCommInfo();
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if (!info.isEnabled || !info.lockEnabled || (info.defs.count(cdef->GetId()) == 0)) return;
	if ((e == nullptr) || !e->IsInRadarOrLOS() || (e->GetCircuitDef() == nullptr) || (e->GetUnit() == nullptr)) return;
	if (e->GetCircuitDef()->IsMobile() && !info.lockMobiles && !LockPriority(info, e)) return;
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	if (st.lockId == e->GetId()) return;
	if ((st.lockId >= 0) && !LockPriority(info, e)) return;  // only a commander / heavy replaces a lock
	st.lockId = e->GetId();
	st.lockOrderUntil = -1;
	st.lockLastHold = frame;
	st.lockSeen = frame;
	st.lockStepping = false;
	circuit->LOG("ARTY: %s %i locks on %s %i (%s) at %.0f", cdef->GetDef()->GetName(), unit->GetId(),
			e->GetCircuitDef()->GetDef()->GetName(), e->GetId(), e->IsInLOS() ? "LOS" : "radar",
			unit->GetPos(frame).distance2D(e->GetPos()));
}

/*
 * Drives the unit on its lock: within range + margin an attack on the unit
 * handle, re-issued every 4 s (5 s orders); a structure farther out: a move to
 * range - step_in on the line to it, then the attack. True when it gave the
 * order (the caller issues nothing else: no forward path, no route resume).
 */
bool ArtyLockDrive(CCircuitAI* circuit, CCircuitUnit* unit, int frame, CEnemyInfo* e, float dist)
{
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtyCommInfo& info = military->GetArtyCommInfo();
	const CCircuitDef* cdef = unit->GetCircuitDef();
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	const float range = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
	const bool hold = dist <= range + info.lockMargin;
	if (frame - st.lockLastHold > FRAMES_PER_SEC * 2) {
		circuit->LOG("ARTY: %s %i lock resumes on %s %i at %.0f", cdef->GetDef()->GetName(), unit->GetId(),
				e->GetCircuitDef()->GetDef()->GetName(), e->GetId(), dist);
		st.lockOrderUntil = -1;
	}
	st.lockLastHold = frame;
	if (hold == st.lockStepping) st.lockOrderUntil = -1;  // hold <-> step-in changed
	if (frame < st.lockOrderUntil) return true;
	st.lockOrderUntil = frame + FRAMES_PER_SEC * 4;
	const int timeout = frame + FRAMES_PER_SEC * 5;
	if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
	// Owner 2026-12-16 (every flat-trajectory gun, as the Arquebus): a straight-shot gun holds its lock only
	// with a clear ray from here; else it walks to the nearest stand within 400 that has one (98% of true
	// reach, CBattleAnalysis::FindShotStand) and fires from there; with none the lock drops.
	CBattleAnalysis* battle = circuit->GetBattle();
	CCircuitDef* ndef = unit->GetCircuitDef();
	if (hold && (battle != nullptr) && !ndef->IsAbleToFly() && battle->IsFlatShot(ndef)) {
		const AIFloat3 here = unit->GetPos(frame);
		CCircuitDef* edef = e->GetCircuitDef();
		const float aim = (edef != nullptr) ? edef->GetHeight() * 0.5f : 16.f;
		if (!battle->ShotClearFrom(ndef, here, e->GetPos(), aim)) {
			AIFloat3 stand;
			if (battle->FindShotStand(ndef, unit->GetArea(), here, e->GetPos(), aim, 0.98f, 400.f, stand)) {
				circuit->LOG("ARTY: %s %i lock on %s %i blocked at %.0f: to clear stand %.0f,%.0f", cdef->GetDef()->GetName(),
						unit->GetId(), (edef != nullptr) ? edef->GetDef()->GetName() : "?", e->GetId(), dist, stand.x, stand.z);
				st.lockStepping = true;
				TRY_UNIT(circuit, unit,
					unit->CmdMoveTo(stand, 0, frame + FRAMES_PER_SEC * 8);
					unit->GetUnit()->Attack(e->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, frame + FRAMES_PER_SEC * 8);
				)
				return true;
			}
			circuit->LOG("ARTY: %s %i target %s %i no clear shot from here or a stand within 400, lock drops", cdef->GetDef()->GetName(),
					unit->GetId(), (edef != nullptr) ? edef->GetDef()->GetName() : "?", e->GetId());
			st.lockId = -1;
			st.lockOrderUntil = -1;
			st.lockStepping = false;
			return false;
		}
	}
	if (hold) {
		if (st.lockStepping) {
			circuit->LOG("ARTY: %s %i lock holds on %s %i at %.0f (range %.0f + %.0f)", cdef->GetDef()->GetName(), unit->GetId(),
					e->GetCircuitDef()->GetDef()->GetName(), e->GetId(), dist, range, info.lockMargin);
		}
		st.lockStepping = false;
		TRY_UNIT(circuit, unit,
			unit->GetUnit()->Attack(e->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
			unit->CmdSetTarget(e);
		)
		return true;
	}
	AIFloat3 here = unit->GetPos(frame);
	AIFloat3 dir = here - e->GetPos();
	dir.y = 0.f;
	const float len = std::max(1.f, dir.Length2D());
	const float want = std::max(100.f, range - info.lockStepIn);
	AIFloat3 to = e->GetPos() + dir * (want / len);
	CTerrainManager::CorrectPosition(to);
	if (!st.lockStepping) {
		circuit->LOG("ARTY: %s %i lock steps in on %s %i: %.0f away, to %.0f (no advance)", cdef->GetDef()->GetName(),
				unit->GetId(), e->GetCircuitDef()->GetDef()->GetName(), e->GetId(), dist, want);
	}
	st.lockStepping = true;
	TRY_UNIT(circuit, unit,
		unit->CmdMoveTo(to, 0, frame + FRAMES_PER_SEC * 8);
		unit->GetUnit()->Attack(e->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY | UNIT_COMMAND_OPTION_SHIFT_KEY, frame + FRAMES_PER_SEC * 8);
	)
	return true;
}

/*
 * Owner 2026-11-04 20:03Z: unidentified radar dots. After the normal pick (and
 * the lock), before the idle ghost volley: the nearest enemy in radar, not in
 * LOS, with no def, within weapon range, is attacked by its unit handle (5 s
 * orders, re-issued every 4 s) until it dies. Dropped (and the order stopped)
 * when it dies, gets identified (the normal rules take it on the next pick),
 * leaves radar, or leaves range + lock_margin; never a move toward it.
 * Skipped: dots more than 100 above the ground (aircraft), underwater dots for
 * a non-water weapon, a unit under threat. A dot has no def: nothing here reads
 * one. O(known enemies) at most once a second while no dot is in range.
 */
bool ArtyRadarDotStep(CCircuitAI* circuit, CCircuitUnit* unit, int frame, const AIFloat3& pos)
{
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtyCommInfo& info = military->GetArtyCommInfo();
	CCircuitDef* cdef = unit->GetCircuitDef();
	// 2026-11-07: Vanguard by name (not an artillery_commander unit).
	if (!info.isEnabled || !info.radarDots || ((info.defs.count(cdef->GetId()) == 0) && !IsDotPickLauncher(cdef->GetDef()->GetName()))) return false;
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	const float range = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
	CEnemyInfo* dot = (st.dotId >= 0) ? circuit->GetEnemyInfo(st.dotId) : nullptr;
	if (st.dotId >= 0) {
		const char* why = nullptr;
		if ((dot == nullptr) || dot->GetData()->IsDead() || dot->GetData()->IsDying()) why = "dead";
		else if (dot->GetCircuitDef() != nullptr) {
			why = "identified (normal rules)";
			if (ArtyT1Exempt(cdef, dot)) {
				circuit->LOG("T1EXEMPT: %s %i drops %s %i identified T1 (radar dot)", cdef->GetDef()->GetName(), unit->GetId(),
						dot->GetCircuitDef()->GetDef()->GetName(), dot->GetId());
				why = "identified T1 (exempt)";
			}
		}
		else if (!MissileTargetAllowed(cdef, dot)) why = "moving too fast";
		else if (dot->IsInLOS()) why = "in LOS";
		else if (!dot->GetData()->IsInRadar() || dot->IsHidden()) why = "lost from radar";
		else if (pos.distance2D(dot->GetPos()) > range + info.lockMargin) why = "out of range";
		if (why != nullptr) {
			circuit->LOG("ARTY: %s %i radar dot %i %s, stops", cdef->GetDef()->GetName(), unit->GetId(), st.dotId, why);
			TRY_UNIT(circuit, unit,
				unit->CmdStop();
			)
			st.dotId = -1;
			st.dotOrderUntil = -1;
			dot = nullptr;
		}
	}
	if (dot == nullptr) {
		if (frame < st.dotScan) return false;
		st.dotScan = frame + FRAMES_PER_SEC;
		if (ArtyUnsafeHere(circuit, unit, pos, frame)) return false;  // retreat comes first (Task C: real reach for the 3 launchers)
		const bool notAW = !cdef->HasSurfToWater();
		struct R { CEnemyInfo* e; float sq; };
		auto scan = [&](const auto& each) {
			CEnemyInfo* best = nullptr;
			float bestSq = SQUARE(range * 1.5f);
			each([&](CEnemyInfo* e) {
				if ((e == nullptr) || (e->GetCircuitDef() != nullptr) || e->IsInLOS() || e->IsHidden()
					|| !e->GetData()->IsInRadar() || e->GetData()->IsDead() || e->GetData()->IsDying()
					|| (e->GetUnit() == nullptr) || !MissileTargetAllowed(cdef, e)) return true;
				const AIFloat3& ep = e->GetPos();
				if (notAW && (ep.y < -SQUARE_SIZE * 5)) return true;
				if (ep.y > std::max(0.f, circuit->GetMap()->GetElevationAt(ep.x, ep.z)) + 100.f) return true;  // airborne
				const float sq = pos.SqDistance2D(ep);
				// owner 2026-12-06: in range by the true (height-aware) reach from here
				if ((sq < bestSq) && (sq <= SQUARE(ArtyReachTo(circuit, cdef, pos, ep, range)))) {
					bestSq = sq;
					best = e;
				}
				return true;
			});
			return R{best, bestSq};
		};
		// artyfield: unidentified dots are on the mobile layers (GROUND / AIR by height at the rebuild).
		const R r = ArtyRun(artyprof::RADAR_DOT,
			[&]() { return scan(EachInfoAll{circuit}); },
			[&]() {
				std::vector<int>& ids = FieldIds(artyprof::RADAR_DOT);
				ArtyFieldNow(circuit).Near(pos.x, pos.z, std::min(range * 1.5f, ArtyReachBound(circuit, cdef, range)), CArtyField::MOBILE, ids);
				return scan(EachInfoIds{circuit, ids});
			},
			[](const R& a, const R& b) { return a.e == b.e; });
		dot = r.e;
		const float bestSq = r.sq;
		if (dot == nullptr) return false;
		st.dotId = dot->GetId();
		st.dotOrderUntil = -1;
		circuit->LOG("ARTY: %s %i fires on radar dot %i at %.0f (unidentified)", cdef->GetDef()->GetName(), unit->GetId(),
				st.dotId, std::sqrt(bestSq));
	}
	if (frame < st.dotOrderUntil) return true;
	st.dotOrderUntil = frame + FRAMES_PER_SEC * 4;
	if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
	TRY_UNIT(circuit, unit,
		unit->GetUnit()->Attack(dot->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, frame + FRAMES_PER_SEC * 5);
	)
	return true;
}

// A route task holding its lock through the range micro (KeepWeaponRange).
void ArtyLockHeld(CCircuitAI* circuit, CCircuitUnit* unit, int frame)
{
	circuit->GetMilitaryManager()->GetArtySnipeState(unit->GetId(), frame).lockLastHold = frame;
}

/*
 * 2026-11-06 Task C (Ambassador, Negotiator, Boreas): the real weapon reach of
 * known armed enemies, not the padded threat map (which reaches ~110% of porc
 * range and left them idle at its edge). True when `at` is within ground range
 * + 16 of an identified armed structure (live, radar or a ghost that still
 * stands) or of a live (LOS/radar) identified armed mobile. O(known enemies).
 */
// Owner 2026-11-23 (All That Smolders freeze): the profile's ranged_defaults.porc_hazards allowlist for the
// native artillery path too. A static not on it (LRPC, tactical launcher, nuke, antinuke) is never porc to wait
// outside; it is a target to approach. Built once per AI from the config; an empty list keeps the old rule.
static bool IsListedPorc(CCircuitAI* circuit, const CCircuitDef* d)
{
	// The config is read once at load (CMilitaryManager::ReadConfig); reading it here crashed (freed after setup).
	return circuit->GetMilitaryManager()->IsListedPorc(d);
}

bool ArtyRealUnsafeAt(CCircuitAI* circuit, const AIFloat3& at, float margin)
{
	// True when e (live data) is a hazard whose real reach + margin holds `at`.
	auto unsafeBy = [&](const CEnemyInfo* e) {
		const CCircuitDef* d = (e != nullptr) ? e->GetCircuitDef() : nullptr;
		if ((d == nullptr) || e->IsHidden() || e->GetData()->IsDead() || e->GetData()->IsDying() || !d->HasSurfToLand()) return false;
		const bool live = e->IsInRadarOrLOS();
		if (d->IsMobile() ? !live : (!live && GhostGone(circuit, e->GetId()))) return false;
		if (e->IsBeingBuilt()) return false;   // owner 2026-12-04: unfinished (20 s build grace, CEnemyUnit::BuildGraceOver)
		if (!d->IsMobile() && !IsListedPorc(circuit, d)) return false;   // owner 2026-11-23: LRPC/launchers are no porc
		const float r = d->GetMaxRange(CCircuitDef::RangeType::LAND);
		return (r > 0.f) && (at.SqDistance2D(e->GetPos()) < SQUARE(r + margin));
	};
	// artyfield: only the hazards whose stored disc (reach + margin + staleness pad) holds `at`; ArtyApproach99 asks
	// this up to 39 times per call, each was a full loop.
	return ArtyRun(artyprof::REAL_UNSAFE,
		[&]() {
			for (const auto& kv : circuit->GetEnemyInfos()) {
				if (unsafeBy(kv.second)) return true;
			}
			return false;
		},
		[&]() {
			return ArtyFieldNow(circuit).AnyHazard(at.x, at.z, margin, [&](int id) { return unsafeBy(circuit->GetEnemyInfo(id)); });
		},
		[](bool a, bool b) { return a == b; });
}

static bool ArtyUnsafeHere(CCircuitAI* circuit, CCircuitUnit* unit, const AIFloat3& pos, int frame)
{
	// Owner 2026-11-12: a ranged hull with static_exact_reach (Barrage) uses the
	// Ambassador real-reach test: weapon range of known armed enemies plus its
	// static_margin (the hull's own edge: BAR weapons aim at the near edge of
	// the target's collision volume, targetborder 1), not the padded threat map.
	const RangedPolicy& rp = unit->GetCircuitDef()->GetRangedPolicy();
	const bool exactReach = rp.staticExactReach;
	if (!exactReach && !IsSlowMissileLauncher(unit->GetCircuitDef()->GetDef()->GetName())) {
		CThreatMap* tm = circuit->GetThreatMap();
		tm->SetThreatType(unit);
		return tm->GetThreatAt(pos) > THREAT_MIN;
	}
	CMilitaryManager::SArtySnipeState& st = circuit->GetMilitaryManager()->GetArtySnipeState(unit->GetId(), frame);
	if (st.unsafeFrame != frame) {
		st.unsafeFrame = frame;
		st.unsafeHere = ArtyRealUnsafeAt(circuit, pos, exactReach ? std::max(0.f, rp.staticMargin) : 16.f);
	}
	return st.unsafeHere;
}

/*
 * Owner 2026-11-08 (Mescaline: Bastion 644 killed 20 Boreas). The two movers at
 * the end of CArtilleryTask::Execute (ArtyApproach99 and the old CircuitAI path
 * query, whose travel act issues FIGHT legs) come last: they run only when this
 * returns false, i.e. nothing below is within the unit's weapon range:
 *  1) a target in LOS or an identified radar contact that the default pick may
 *     shoot (MissileTargetAllowed: structures, slow / stationary mobiles at most
 *     min(12, 25% of top speed) elmos/s for the slow launchers);
 *  2) an unidentified radar contact moving at most 12 elmos/s;
 *  3) a ghost structure that has not had its blind volleys this dark period
 *     (1, or `volleys` for heavy porc; GhostDoneHas is false).
 * Holding stops a move or FIGHT already under way. For 3) the unit also fires
 * its blind volley here (ground fire on the image; ArtySnipeStep counts it as a
 * default-pick ghost volley), so a ghost the pick skipped is not left unfired.
 * Ghost structures in range that are skipped as hidden ("seen empty") or gone
 * are logged (GHOSTSKIP, one line per unit per 10 s) to find why the pick
 * skipped them. Lever: artillery_snipe.hold_before_move. Units: ArtyGhostPicker.
 * Cost: O(known enemies) per call, and only on the path that would otherwise
 * run a pathfinder query, so it adds no work to units that already shoot.
 */
static bool ArtyHoldBeforeMove(CCircuitAI* circuit, CCircuitUnit* unit, int frame, const AIFloat3& pos)
{
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtySnipeInfo& si = military->GetArtySnipeInfo();
	CCircuitDef* cdef = unit->GetCircuitDef();
	if (!si.holdBeforeMove || !ArtyGhostPicker(si, cdef)) return false;
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	const std::string lname = cdef->GetDef()->GetName();
	const float range = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
	const float sqRange = SQUARE(range);
	const bool notAW = !cdef->HasSurfToWater();
	const int canTargetCat = cdef->GetTargetCategory();
	const float dotMaxSq = SQUARE(12.f / FRAMES_PER_SEC);  // elmos/frame
	const bool timed = IsTimedGhostLauncher(lname);

	struct R { CEnemyInfo* known; CEnemyInfo* ghost; const CEnemyInfo* skipped; const char* skipWhy; };
	auto scan = [&](const auto& each) {
		R r{nullptr, nullptr, nullptr, nullptr};
		float knownSq = sqRange * 2.25f;   // owner 2026-12-06: true reach below (downhill up to 1.5 x)
		float ghostSq = sqRange * 2.25f;
		each([&](CEnemyInfo* e) {
			if ((e == nullptr) || e->GetData()->IsDead() || e->GetData()->IsDying()) return true;
			const AIFloat3& ep = e->GetPos();
			const float sq = pos.SqDistance2D(ep);
			// owner 2026-12-06: in range by the true (height-aware) reach from here to its ground
			if ((sq >= sqRange * 2.25f) || (sq >= SQUARE(ArtyReachTo(circuit, cdef, pos, ep, range)))) return true;
			if (notAW && (ep.y < -SQUARE_SIZE * 5)) return true;
			const CCircuitDef* edef = e->GetCircuitDef();
			if ((edef != nullptr) && (((edef->GetCategory() & canTargetCat) == 0) || edef->IsIgnore())) return true;
			if (e->IsInRadarOrLOS()) {
				if (e->IsHidden()) return true;
				if (edef == nullptr) {
					if (ep.y > std::max(0.f, circuit->GetMap()->GetElevationAt(ep.x, ep.z)) + 100.f) return true;  // air dot
					if (e->GetVel().SqLength2D() > dotMaxSq) return true;
				} else if (!MissileTargetAllowed(cdef, e)) {
					return true;
				}
				if (sq < knownSq) { knownSq = sq; r.known = e; }
				return true;
			}
			// a ghost image
			if ((edef == nullptr) || edef->IsMobile() || edef->IsAbleToFly() || timed) return true;
			if (e->IsHidden() || GhostGone(circuit, e->GetId())) {
				if (r.skipWhy == nullptr) { r.skipped = e; r.skipWhy = e->IsHidden() ? "hidden (seen empty)" : GhostGoneWhy(circuit, e->GetId()); }
				return true;
			}
			if (GhostDoneHas(st, e->GetData())) return true;  // its blind volleys are fired this dark period
			if (sq < ghostSq) { ghostSq = sq; r.ghost = e; }
			return true;
		});
		return r;
	};
	// artyfield: every layer within min(1.5 x range, the true reach bound).
	const R hr = ArtyRun(artyprof::HOLD_MOVE,
		[&]() { return scan(EachInfoAll{circuit}); },
		[&]() {
			std::vector<int>& ids = FieldIds(artyprof::HOLD_MOVE);
			ArtyFieldNow(circuit).Near(pos.x, pos.z, std::min(range * 1.5f, ArtyReachBound(circuit, cdef, range)), CArtyField::ALL, ids);
			return scan(EachInfoIds{circuit, ids});
		},
		[](const R& a, const R& b) { return (a.known == b.known) && (a.ghost == b.ghost); });
	CEnemyInfo* known = hr.known;
	CEnemyInfo* ghost = hr.ghost;
	const CEnemyInfo* skipped = hr.skipped;
	const char* skipWhy = hr.skipWhy;

	if ((skipWhy != nullptr) && (frame - st.skipLogFrame >= FRAMES_PER_SEC * 10)) {
		st.skipLogFrame = frame;
		circuit->LOG("GHOSTSKIP: %s %i skips ghost %s %i at %.0f: %s", lname.c_str(), unit->GetId(),
				skipped->GetCircuitDef()->GetDef()->GetName(), skipped->GetId(),
				std::sqrt(pos.SqDistance2D(skipped->GetPos())), skipWhy);
	}
	CEnemyInfo* why = (known != nullptr) ? known : ghost;
	if (why == nullptr) {
		st.holdLogKey = -1;
		st.moveHeld = false;
		return false;  // nothing in range: the movers may run
	}

	const bool newReason = (st.holdLogKey != why->GetId());
	if (newReason || (frame - st.holdLogFrame >= FRAMES_PER_SEC * 10)) {
		st.holdLogKey = why->GetId();
		st.holdLogFrame = frame;
		circuit->LOG("HOLDMOVE: %s %i holds for %s %s %i at %.0f%s", lname.c_str(), unit->GetId(),
				(known != nullptr) ? (why->IsInLOS() ? "LOS" : "radar") : "ghost",
				(why->GetCircuitDef() != nullptr) ? why->GetCircuitDef()->GetDef()->GetName() : "dot", why->GetId(),
				std::sqrt(pos.SqDistance2D(why->GetPos())), (known == nullptr) ? ", fires its blind volley" : "");
	}
	if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
	const bool holdStarts = !st.moveHeld;
	st.moveHeld = true;
	if (known != nullptr) {
		// The pick or the engine shoots it; here only no move: a move / FIGHT under
		// way is stopped once when the hold starts (no new one is issued while it lasts).
		if (holdStarts) {
			TRY_UNIT(circuit, unit,
				unit->CmdStop();
			)
		}
		return true;
	}
	// 3) the blind volley: the same bookkeeping as the default ghost pick in Execute
	// (Execute clears ghostAim when its pick is empty; the count lives in ghostCount
	// per dark period, so re-setting the aim here every call loses nothing).
	const CCircuitDef* edef = ghost->GetCircuitDef();
	st.ghostAim = ghost->GetId();
	st.ghostHeavy = (si.threats.count(edef->GetId()) > 0) || (si.directThreats.count(edef->GetId()) > 0);
	st.ghostNeed = GhostNeedFor(si, edef, cdef);
	st.ghostShots = GhostCountRef(st, ghost->GetData());
	if (newReason) {
		circuit->LOG("SNIPE: %s %i fires blind on ghost %s %i at (%.0f, %.0f), volleys %i/%i (hold before move)", lname.c_str(),
				unit->GetId(), edef->GetDef()->GetName(), ghost->GetId(), ghost->GetPos().x, ghost->GetPos().z, st.ghostShots, st.ghostNeed);
	}
	TRY_UNIT(circuit, unit,
		unit->CmdAttackGround(ghost->GetPos(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, frame + FRAMES_PER_SEC * 8);
	)
	return true;
}

/*
 * 2026-11-06 Task C: approach. Nothing in range to shoot: the nearest enemy
 * structure beyond own range (live, radar, or a ghost not yet given its
 * volleys) is approached to 0.99 x own range on the line from it, if that spot
 * is outside the real reach (+16) of every known armed structure and live
 * armed mobile; else the line is turned in 15 degree steps up to +-90. Porc
 * whose reach is beyond 0.99 x own range is left to the snipe routine; none
 * found: false (the old path). Re-issued every 3 s. O(known enemies x 13).
 */
bool ArtyApproach99(CCircuitAI* circuit, CCircuitUnit* unit, int frame, const AIFloat3& pos)
{
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if (!IsSlowMissileLauncher(cdef->GetDef()->GetName())) return false;
	CMilitaryManager* military = circuit->GetMilitaryManager();
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	const float range = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
	const float want = range * 0.99f;
	const int canTargetCat = cdef->GetTargetCategory();
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	// Owner 2026-11-23 (Pawn Retreat): a target whose every approach spot was out of
	// ground reach is skipped for a while; expired entries dropped here.
	st.approachSkip.erase(std::remove_if(st.approachSkip.begin(), st.approachSkip.end(),
			[frame](const std::pair<int, int>& e) { return e.second < frame; }), st.approachSkip.end());
	auto skipped = [&st](int id) {
		for (const auto& e : st.approachSkip) if (e.first == id) return true;
		return false;
	};
	using Cand = std::pair<float, CEnemyInfo*>;
	auto candOf = [&](CEnemyInfo* e, Cand& out) {
		const CCircuitDef* d = (e != nullptr) ? e->GetCircuitDef() : nullptr;
		if ((d == nullptr) || d->IsMobile() || d->IsIgnore() || e->IsHidden() || e->GetData()->IsDead() || e->GetData()->IsDying()
			|| ((d->GetCategory() & canTargetCat) == 0)) return false;
		if (!cdef->HasSurfToWater() && (e->GetPos().y < -SQUARE_SIZE * 5)) return false;
		const bool ghost = !e->IsInRadarOrLOS();
		if (ghost && (GhostDoneHas(st, e->GetData()) || GhostGone(circuit, e->GetId()))) return false;
		// outranges: snipe routine; owner 2026-11-23: only listed porc, an LRPC or tactical launcher is approached
		// owner 2026-12-04: unfinished porc does not outrange us yet: approach and kill it
		if (d->HasSurfToLand() && !e->IsBeingBuilt() && IsListedPorc(circuit, d) && (d->GetMaxRange(CCircuitDef::RangeType::LAND) + 16.f > want)) return false;
		const float sq = pos.SqDistance2D(e->GetPos());
		if (sq <= SQUARE(ArtyReachTo(circuit, cdef, pos, e->GetPos(), range))) return false;  // in (true) range: the pick's job
		if (skipped(e->GetId())) return false;
		out = Cand(sq, e);
		return true;
	};
	// nearest first (ties: lower id); at most 3 targets tried per call (13 spots each)
	auto nearer = [](const Cand& x, const Cand& y) { return (x.first < y.first) || ((x.first == y.first) && (x.second->GetId() < y.second->GetId())); };
	std::vector<Cand> cands = ArtyRun(artyprof::APPROACH,
		[&]() {
			std::vector<Cand> c;
			Cand one;
			for (const auto& kv : circuit->GetEnemyInfos()) if (candOf(kv.second, one)) c.push_back(one);
			const size_t n = std::min<size_t>(3, c.size());
			std::partial_sort(c.begin(), c.begin() + n, c.end(), nearer);
			c.resize(n);
			return c;
		},
		[&]() {
			// artyfield: structures only, nearest first by rings of grid cells; stop once 3 are known and the next
			// ring cannot hold a nearer one. Ring order is not id order, so the 3 nearest are re-sorted (sq, id).
			std::vector<Cand> c;
			Cand one;
			ArtyFieldNow(circuit).Rings(pos.x, pos.z, CArtyField::STATIC, [&](const std::vector<int>& ring, float lb) {
				if (c.size() >= 3) {
					std::partial_sort(c.begin(), c.begin() + 3, c.end(), nearer);
					c.resize(3);
					if (SQUARE(lb) > c[2].first) return false;
				}
				for (int id : ring) if (candOf(circuit->GetEnemyInfo(id), one)) c.push_back(one);
				return true;
			});
			const size_t n = std::min<size_t>(3, c.size());
			std::partial_sort(c.begin(), c.begin() + n, c.end(), nearer);
			c.resize(n);
			return c;
		},
		[](const std::vector<Cand>& a, const std::vector<Cand>& b) {
			if (a.size() != b.size()) return false;
			for (size_t i = 0; i < a.size(); ++i) if (a[i].second != b[i].second) return false;
			return true;
		});
	const size_t tryN = cands.size();
	CEnemyInfo* best = nullptr;
	bool found = false;
	AIFloat3 spot;
	for (size_t ci = 0; (ci < tryN) && !found; ++ci) {
		CEnemyInfo* e = cands[ci].second;
		const AIFloat3 tp = e->GetPos();
		AIFloat3 dir = pos - tp;
		dir.y = 0.f;
		if (dir.Length2D() < 1.f) dir = AIFloat3(1.f, 0.f, 0.f);
		dir.Normalize2D();
		int nUnsafe = 0, nSteep = 0, nPocket = 0, nCut = 0, nArea = 0;
		for (int k = 0; (k <= 12) && !found; ++k) {
			const int step = (k + 1) / 2 * ((k % 2) ? 1 : -1);  // 0, +1, -1, +2, -2, ... (x 15 deg)
			const float a = step * 0.261799f;
			const float c = std::cos(a), s = std::sin(a);
			AIFloat3 p(tp.x + (dir.x * c - dir.z * s) * want, tp.y, tp.z + (dir.x * s + dir.z * c) * want);
			CTerrainManager::CorrectPosition(p);
			// owner 2026-11-23: 99% of the real reach from that stand to the target's ground (engine reach: uphill shorter)
			{
				const float standY = terrainMgr->GetAreaData()->GetElevationAt(p.x, p.z);
				const float tgY = terrainMgr->GetAreaData()->GetElevationAt(tp.x, tp.z);
				const float real = circuit->GetBattle()->ReachAt(cdef, standY, tgY) * 0.99f;
				// owner 2026-12-06: the true reach either way (downhill longer too), not only cut uphill
				if ((real > 0.f) && (std::fabs(real - want) >= 8.f)) {
					p = AIFloat3(tp.x + (dir.x * c - dir.z * s) * real, tp.y, tp.z + (dir.x * s + dir.z * c) * real);
					CTerrainManager::CorrectPosition(p);
				}
			}
			if (ArtyRealUnsafeAt(circuit, p)) { ++nUnsafe; continue; }
			// Owner 2026-11-23: the spot must be ground this unit can stand on and get to
			// (a cliff face passed the 128-elmo area map; 4 Boreas pushed into it 1+ min).
			const CTerrainManager::GroundReach gr = terrainMgr->CheckGroundReach(unit, pos, p);
			if (gr != CTerrainManager::GroundReach::OK) {
				// a cliff face beside a flat spot still in range: try the nearest flat cell within 96
				AIFloat3 q = p;
				if ((gr == CTerrainManager::GroundReach::STEEP) && terrainMgr->SnapGroundGoal(unit, pos, q, 96.f)
					&& (q.SqDistance2D(tp) <= SQUARE(ArtyReachTo(circuit, cdef, q, tp, range) * 0.995f)) && !ArtyRealUnsafeAt(circuit, q)) {
					spot = q; found = true; best = e;
					break;
				}
				switch (gr) {
					case CTerrainManager::GroundReach::STEEP:  ++nSteep; break;
					case CTerrainManager::GroundReach::POCKET: ++nPocket; break;
					case CTerrainManager::GroundReach::CUT:    ++nCut; break;
					default:                                   ++nArea; break;
				}
				continue;
			}
			spot = p; found = true; best = e;
		}
		if (!found && (nSteep + nPocket + nCut + nArea > 0)) {
			st.approachSkip.emplace_back(e->GetId(), frame + FRAMES_PER_SEC * 45);
			circuit->LOG("APPROACHSKIP: %s %i skips %s %i 45 s: no reachable spot (unsafe %i steep %i pocket %i cut %i area %i)",
					cdef->GetDef()->GetName(), unit->GetId(), e->GetCircuitDef()->GetDef()->GetName(), e->GetId(),
					nUnsafe, nSteep, nPocket, nCut, nArea);
		}
	}
	if (!found) {
		st.approachTarget = -1;
		return false;
	}
	// Owner 2026-12-05 (Forge, AI 12, 3 Ambassadors idle ~20 s at 22:46): the spot is at 0.99 x
	// range, but "arrived" was "within 48 of the spot", so they stopped 1,316-1,362 from a Scorpion
	// with range 1,300: out of the pick's range, no order, no shot. Arrived now also means inside
	// the pick's range of the target; short of it, step in along the line to 0.97 x that range.
	const AIFloat3 tgt = best->GetPos();
	// owner 2026-12-06: every target by the true (height-aware) reach, not only static artillery
	const float pickReach = ArtyReachTo(circuit, cdef, pos, tgt, range);
	const bool nearSpot = pos.SqDistance2D(spot) <= SQUARE(48.f);
	const bool shortOfReach = pos.SqDistance2D(tgt) > SQUARE(std::max(0.f, pickReach - 8.f));
	AIFloat3 goal = spot;
	if (nearSpot && shortOfReach) {
		AIFloat3 d = tgt - pos;
		d.y = 0.f;
		const float len = d.Length2D();
		if (len > 1.f) {
			const float step = std::max(32.f, len - pickReach * 0.97f);
			goal = AIFloat3(pos.x + d.x / len * step, pos.y, pos.z + d.z / len * step);
			CTerrainManager::CorrectPosition(goal);
		}
	}
	const bool needMove = !nearSpot || shortOfReach;
	// Stall guard: the order is live but the unit has not moved 24 elmo in 8 s while
	// still short of the spot: mark the spot bad for this move type, drop the target.
	if ((st.approachTarget == best->GetId()) && needMove) {
		if ((st.approachStallFrame < 0) || (pos.SqDistance2D(st.approachStallPos) > SQUARE(24.f))) {
			st.approachStallPos = pos;
			st.approachStallFrame = frame;
		} else if (frame - st.approachStallFrame >= FRAMES_PER_SEC * 8) {
			terrainMgr->MarkGroundGoalBad(unit, spot);
			st.approachSkip.emplace_back(best->GetId(), frame + FRAMES_PER_SEC * 45);
			circuit->LOG("APPROACHSTALL: %s %i stalled 8 s at %.0f from (%.0f, %.0f) for %s %i: spot marked bad, target skipped 45 s",
					cdef->GetDef()->GetName(), unit->GetId(), std::sqrt(pos.SqDistance2D(spot)), spot.x, spot.z,
					best->GetCircuitDef()->GetDef()->GetName(), best->GetId());
			st.approachTarget = -1;
			st.approachStallFrame = -1;
			return false;
		}
	} else {
		st.approachStallFrame = -1;
	}
	const bool changed = (st.approachTarget != best->GetId()) || (spot.SqDistance2D(st.approachSpot) > SQUARE(100.f));
	if (changed) {
		circuit->LOG("APPROACH99: %s %i to (%.0f, %.0f) for %s %i %s", cdef->GetDef()->GetName(), unit->GetId(), spot.x, spot.z,
				best->GetCircuitDef()->GetDef()->GetName(), best->GetId(), best->IsInLOS() ? "live" : (best->IsInRadarOrLOS() ? "radar" : "ghost"));
	}
	if (changed || (frame >= st.approachOrderUntil)) {
		st.approachTarget = best->GetId();
		st.approachSpot = spot;
		st.approachOrderUntil = frame + FRAMES_PER_SEC * 3;
		if (needMove) {
			if (nearSpot) {
				circuit->LOG("APPROACHIN: %s %i at the spot but %.0f from %s %i (reach %.0f): steps in to (%.0f, %.0f)",
						cdef->GetDef()->GetName(), unit->GetId(), std::sqrt(pos.SqDistance2D(tgt)),
						best->GetCircuitDef()->GetDef()->GetName(), best->GetId(), pickReach, goal.x, goal.z);
			}
			if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
			TRY_UNIT(circuit, unit,
				unit->CmdMoveTo(goal, 0, frame + FRAMES_PER_SEC * 8);
			)
		}
	}
	return true;
}

void ArtyRangeTargetCheck(CCircuitAI* circuit, CCircuitUnit* unit, CEnemyInfo* nearest)
{
	if ((circuit == nullptr) || (unit == nullptr) || !IsT1ExemptLauncher(unit->GetCircuitDef()->GetDef()->GetName())) return;
	CMilitaryManager::SArtySnipeState& st = circuit->GetMilitaryManager()->GetArtySnipeState(unit->GetId(), circuit->GetLastFrame());
	if ((st.rangeTarget >= 0) && ((nearest == nullptr) || (nearest->GetId() != st.rangeTarget))) {
		CEnemyInfo* old = circuit->GetEnemyInfo(st.rangeTarget);
		if ((old != nullptr) && ArtyT1Exempt(unit->GetCircuitDef(), old)) T1ExemptDrop(circuit, unit, old, "route range");
	}
	st.rangeTarget = (nearest != nullptr) ? nearest->GetId() : -1;
}

/*
 * 2026-11-06: spam retreat. An Ambassador, Negotiator or Boreas damaged by a
 * T1/T2 mobile that is not a listed heavy unit, or by an unknown attacker
 * (none, or no def), moves spam_retreat_distance away: of three points (away
 * from the attacker, the same turned +-45 degrees) plus one toward our base,
 * the one with the least threat; clamped to the map. More damage re-aims it
 * (at most once a second). Ends (logged) once the unit is at the point and has
 * taken no damage for spam_retreat_quiet_seconds; then the normal steps take
 * it again. Porc and heavies do not trigger it (the snipe/lock rules handle
 * those). O(1) per call.
 */
void ArtySpamRetreatDamaged(CCircuitAI* circuit, CCircuitUnit* unit, CEnemyInfo* attacker)
{
	if ((circuit == nullptr) || (unit == nullptr) || unit->IsDead()) return;
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtySnipeInfo& info = military->GetArtySnipeInfo();
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if (!info.spamRetreat || (cdef == nullptr) || !IsSpamRetreatLauncher(cdef->GetDef()->GetName())) return;  // 2026-11-07: + Arbiter, Thanatos
	const CCircuitDef* adef = (attacker != nullptr) ? attacker->GetCircuitDef() : nullptr;
	if (adef != nullptr) {
		if (!adef->IsMobile()) return;  // porc: snipe rules
		if (adef->GetTechLevel() >= 3.f) return;
		if (military->GetArtyCommInfo().heavyMaxSqSpeed.count(adef->GetId()) > 0) return;  // heavy unit
	}
	const int frame = circuit->GetLastFrame();
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	st.retreatDamage = frame;
	if (st.retreating && (frame - st.retreatAimed < FRAMES_PER_SEC)) return;
	const AIFloat3 pos = unit->GetPos(frame);
	AIFloat3 from = (attacker != nullptr) ? attacker->GetPos() : pos;
	const AIFloat3 base = circuit->GetSetupManager()->GetBasePos();
	AIFloat3 away = pos - from;
	away.y = 0.f;
	if (away.Length2D() < 1.f) {
		away = base - pos;
		away.y = 0.f;
	}
	if (away.Length2D() < 1.f) away = AIFloat3(1.f, 0.f, 0.f);
	away.Normalize2D();
	const float d = info.spamRetreatDistance;
	CThreatMap* threatMap = circuit->GetThreatMap();
	threatMap->SetThreatType(unit);
	AIFloat3 best;
	float bestThreat = std::numeric_limits<float>::max();
	const float angles[3] = {0.f, 0.785398f, -0.785398f};
	for (float a : angles) {
		const float c = std::cos(a), s = std::sin(a);
		AIFloat3 p(pos.x + (away.x * c - away.z * s) * d, pos.y, pos.z + (away.x * s + away.z * c) * d);
		CTerrainManager::CorrectPosition(p);
		const float t = threatMap->GetThreatAt(p);
		if (t < bestThreat) { bestThreat = t; best = p; }
	}
	{
		AIFloat3 home = base - pos;
		home.y = 0.f;
		if (home.Length2D() > 1.f) {
			home.Normalize2D();
			AIFloat3 p(pos.x + home.x * d, pos.y, pos.z + home.z * d);
			CTerrainManager::CorrectPosition(p);
			const float t = threatMap->GetThreatAt(p);
			if (t < bestThreat) { bestThreat = t; best = p; }
		}
	}
	// Owner 2026-11-19 22:18Z: hit while going in on a double heavy and not yet
	// fired (walking in with fire held, or released but no volley since): the
	// group's synced volley fires at once (hitFrame releases every member on
	// the next snipe call) and this unit retreats right after its own volley,
	// at most spam_retreat volley wait later (ArtySnipeStep). Headless 11-19
	// (ghost Persecutor): all 4 launchers were hit walking in and retreated
	// without one shot.
	if (!st.retreating && (st.stage == 2) && st.go && (st.syncWait || (st.lastVolley < st.goFrame))) {
		if (!st.retreatPending) {
			circuit->LOG("SPAMRETREAT: %s %i hit going in on %i, fires the group's volley first", cdef->GetDef()->GetName(),
					unit->GetId(), st.threat);
			st.retreatPending = true;
			st.retreatPendingFrame = frame;
			st.hitFrame = frame;
		}
		st.retreatPoint = best;
		return;
	}
	if (!st.retreating) {
		circuit->LOG("SPAMRETREAT: start %s %i from %s %i, to (%.0f, %.0f)", cdef->GetDef()->GetName(), unit->GetId(),
				(adef != nullptr) ? adef->GetDef()->GetName() : "unknown", (attacker != nullptr) ? attacker->GetId() : -1, best.x, best.z);
	}
	st.retreating = true;
	st.retreatPoint = best;
	st.retreatAimed = frame;
	st.retreatOrderUntil = -1;  // re-issued on the next step
}

bool ArtySpamRetreatStep(CCircuitAI* circuit, CCircuitUnit* unit, int frame)
{
	if ((circuit == nullptr) || (unit == nullptr)) return false;
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const auto& states = military->GetArtySnipeStates();
	auto it = states.find(unit->GetId());
	if ((it == states.end()) || !it->second.retreating) return false;
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	const CMilitaryManager::SArtySnipeInfo& info = military->GetArtySnipeInfo();
	const AIFloat3 pos = unit->GetPos(frame);
	const bool there = pos.SqDistance2D(st.retreatPoint) < SQUARE(120.f);
	if ((frame - st.retreatDamage > info.spamRetreatQuietFrames) && (there || (frame - st.retreatDamage > info.spamRetreatQuietFrames * 4))) {
		st.retreating = false;
		circuit->LOG("SPAMRETREAT: end %s %i at (%.0f, %.0f), %.1f s quiet", unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(),
				pos.x, pos.z, float(frame - st.retreatDamage) / FRAMES_PER_SEC);
		st.orderKey = -1;
		st.lockOrderUntil = -1;
		return false;
	}
	if (!there && (frame >= st.retreatOrderUntil)) {
		st.retreatOrderUntil = frame + FRAMES_PER_SEC * 2;
		if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
		TRY_UNIT(circuit, unit,
			unit->CmdMoveTo(st.retreatPoint, 0, frame + FRAMES_PER_SEC * 6);
		)
	}
	return true;
}

bool ArtySnipeOwns(CCircuitAI* circuit, const CCircuitUnit* unit)
{
	if ((circuit == nullptr) || (unit == nullptr)) return false;
	const auto& states = circuit->GetMilitaryManager()->GetArtySnipeStates();
	auto it = states.find(unit->GetId());
	if ((it != states.end()) && it->second.retreating) return true;  // 2026-11-06: spam retreat holds the unit
	return (it != states.end()) && (it->second.stage != 0)
		&& (circuit->GetLastFrame() - it->second.lastCall <= FRAMES_PER_SEC * 10);
}

float GhostReach2D(CCircuitAI* circuit, const CCircuitDef* cdef, const CCircuitDef* edef, float fromY, float toY)
{
	// Owner 2026-12-03 (Ascendancy, AI 11 Myrmidons stuck re-aiming at a ghost Guard): the
	// flat GetMaxRange(LAND) counts zero-damage helper weapons (Myrmidon: smart_trajectory_dummy
	// 1380, drone_controller 1300; its plasma reaches 1100) and ignores height. Only weapons that
	// deal damage count here, each at its engine reach for this height difference.
	// Cache: per unit def id, built once from engine defs on the main thread (every caller runs
	// there); def ids are fixed for the process, so it is never invalidated. O(weapons) per call.
	struct SReachWeapon { int category; weapon_reach::Ballistics b; };
	static std::unordered_map<int, std::vector<SReachWeapon>> cache;
	if ((circuit == nullptr) || (cdef == nullptr) || (cdef->GetDef() == nullptr)) return 0.f;
	auto it = cache.find(cdef->GetId());
	if (it == cache.end()) {
		std::vector<SReachWeapon> list;
		for (WeaponMount* mount : cdef->GetDef()->GetWeaponMounts()) {
			WeaponDef* wd = mount->GetWeaponDef();
			const auto& params = wd->GetCustomParams();
			bool real = !wd->IsShield() && !wd->IsManualFire() && !wd->IsParalyzer()
				&& (params.find("fake_weapon") == params.end());
			if (real) {
				Damage* damage = wd->GetDamage();
				const std::vector<float> types = (damage != nullptr) ? damage->GetTypes() : std::vector<float>();
				delete damage;
				real = std::any_of(types.begin(), types.end(), [](float d) { return d > 1.f; });
			}
			if (real) {
				SReachWeapon w;
				w.category = mount->GetOnlyTargetCategory();
				w.b.range = wd->GetRange();
				w.b.heightMod = wd->GetHeightMod();
				w.b.cylinder = wd->GetCylinderTargetting();
				const std::string type = wd->GetType();
				if (type == "Cannon") {
					w.b.kind = weapon_reach::Kind::CANNON;
					w.b.speed = wd->GetProjectileSpeed();
					const float g = wd->GetMyGravity();
					w.b.gravity = (g > 0.f) ? g : -circuit->GetMap()->GetGravity();
					w.b.heightBoost = wd->GetHeightBoostFactor();
				} else if (type == "StarburstLauncher") {
					w.b.kind = weapon_reach::Kind::STARBURST;
				}
				list.push_back(w);
			}
			delete wd;
			delete mount;
		}
		it = cache.emplace(cdef->GetId(), std::move(list)).first;
	}
	const int ecat = (edef != nullptr) ? edef->GetCategory() : ~0;
	float reach = 0.f;
	for (const SReachWeapon& w : it->second) {
		if ((w.category & ecat) == 0) continue;
		reach = std::max(reach, weapon_reach::Reach2D(w.b, fromY, toY));
	}
	return reach;
}

void GhostRallyCall(CCircuitAI* circuit, const CCircuitUnit* unit, int threat, const AIFloat3& pos, int frame)
{
	// Owner 2026-12-04 ("rally others to help it get into range and fire at nearest known porc"):
	// the hull publishes a call on the porc that keeps it out of range into the ally-team snipe
	// registry (the "join me" call of 11-24): Ambassador/Negotiator/Boreas within call_first_radius
	// join that snipe, and join_calls hulls and artillery in range put it first. stage 2, first,
	// never `go` (the joiners' own sync and timeouts decide). Refreshed each decision while held;
	// stale after 10 s, pruned by AllySnipePublish. O(log registry).
	if ((circuit == nullptr) || (unit == nullptr) || (threat < 0)) return;
	CAllyTeam::SAllySnipe& a = circuit->GetAllyTeam()->GetAllySnipes()[unit->GetId()];
	if ((a.threat != threat) || (frame - a.lastCall > FRAMES_PER_SEC * 10)) {
		circuit->LOG("ARTY: %s %i calls allies on porc %i (blocks its firing stand)", unit->GetCircuitDef()->GetDef()->GetName(),
				unit->GetId(), threat);
	}
	a = CAllyTeam::SAllySnipe();
	a.team = circuit->GetTeamId();
	a.threat = threat;
	a.stage = 2;
	a.first = true;
	a.lastCall = frame;
	a.x = pos.x;
	a.z = pos.z;
}

bool GhostApproachExpired(CCircuitAI* circuit, CCircuitUnit* unit, SGhostFire& track, int enemyId, int frame)
{
	// Owner 2026-12-03: closing on one ghost is allowed GHOST_APPROACH_SECONDS, then the unit
	// leaves it until seen (a ghost behind a cliff, or one the path never reaches). O(1).
	static constexpr int GHOST_APPROACH_SECONDS = 30;
	if (track.approachTarget != enemyId) {
		track.approachTarget = enemyId;
		track.approachSince = frame;
		return false;
	}
	if (frame - track.approachSince < FRAMES_PER_SEC * GHOST_APPROACH_SECONDS) return false;
	track.approachTarget = -1;
	GhostFireGiveUp(circuit, unit, enemyId, "not in reach after 30 s closing");
	return true;
}

void GhostFireGiveUp(CCircuitAI* circuit, CCircuitUnit* unit, int enemyId, const char* why)
{
	if ((circuit == nullptr) || (unit == nullptr)) return;
	const CEnemyUnit* e = circuit->GetEnemyManager()->GetEnemyUnit(enemyId);
	if (e == nullptr) return;
	CMilitaryManager::SArtySnipeState& st = circuit->GetMilitaryManager()->GetArtySnipeState(unit->GetId(), circuit->GetLastFrame());
	GhostDoneSet(st, e);
	circuit->LOG("ARTY: %s %i leaves ghost %s %i until seen: %s", unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(),
			(e->GetCircuitDef() != nullptr) ? e->GetCircuitDef()->GetDef()->GetName() : "?", enemyId, why);
}

bool GhostFireStep(CCircuitAI* circuit, CCircuitUnit* unit, const AIFloat3& pos, int frame,
		SGhostFire& track, std::unordered_map<int, bool>& ghostSupport, int volleyLimit, bool allowFire, int heavyVolleyLimit,
		SGhostApproach* approach)
{
	artyprof::Scope profTotal(artyprof::TOTAL_GHOST_STEP);  // artyfield profiler: the whole ghost-fire step
	if (approach != nullptr) approach->id = -1;
	// Owner 2026-11-02: listed rocket artillery (Arbiter, Negotiator, Thanatos,
	// Ambassador, Boreas) with nothing seen to shoot fires on a ghost image of
	// enemy porc already in weapon range, once it has not fired for
	// ghost_idle_seconds. One ATTACK_GROUND volley; never a move toward it.
	// Owner 2026-11-02: porc here includes building radars, building jammers
	// and shields, besides armed structures.
	const CMilitaryManager::SArtyCommInfo& info = circuit->GetMilitaryManager()->GetArtyCommInfo();
	CCircuitDef* cdef = unit->GetCircuitDef();
	if (volleyLimit <= 0 && (!info.isEnabled || info.ghostDefs.count(cdef->GetId()) == 0)) {
		return false;
	}
	springai::Weapon* weapon = unit->GetMainWeapon();
	if (weapon == nullptr) {
		return false;
	}
	// A shot is the engine's weapon-fired event for this unit, or a rising
	// main-weapon reload frame (sampled per call, so it can lag). Test g1: the
	// reload sample alone missed an Ambassador's ghost volley and re-fired 21 s
	// later as if idle. O(1) per call.
	const int reload = weapon->GetReloadFrame();
	const int prevShot = track.shot;
	if (track.reload < 0) {
		track.shot = (reload > frame) ? frame : -1;
	} else if (reload > track.reload) {
		track.shot = frame;
		track.orderUntil = -1;
	}
	track.reload = reload;
	if (unit->GetFireFrame() > track.shot) {
		track.shot = unit->GetFireFrame();
		if (track.shot >= track.orderUntil - FRAMES_PER_SEC * 5) track.orderUntil = -1;
	}
	// Owner 2026-11-04 20:08Z: each ghost volley counts (per dark period); a heavy
	// ghost is done after 3, any other after 1, until it is seen again.
	CMilitaryManager* gfm = circuit->GetMilitaryManager();
	CMilitaryManager::SArtySnipeState& gfs = gfm->GetArtySnipeState(unit->GetId(), frame);
    // Ranged ghost users do not enter ArtySnipeStep, so keep their volley ledger alive.
    if (volleyLimit > 0) gfs.lastCall = frame;
	if ((track.shot != prevShot) && (track.shot >= 0) && (track.target >= 0) && !track.counted
		&& (track.orderFrame >= 0) && (track.shot >= track.orderFrame) && (track.shot - track.orderFrame <= FRAMES_PER_SEC * 6))
	{
		track.counted = true;
		const CEnemyUnit* ge = circuit->GetEnemyManager()->GetEnemyUnit(track.target);
		if ((ge != nullptr) && ge->NotInRadarAndLOS()) {
			int& n = GhostCountRef(gfs, ge);
			++n;
            // End this ground-fire order after one detected volley, so a fast
            // reload cannot silently repeat it beyond the configured budget.
            if (volleyLimit > 0) { TRY_UNIT(circuit, unit, unit->CmdStop();) }
			// Owner 2026-11-13 (Inferno): ghost_volleys_heavy for a heavy ghost, i.e. the
			// artillery_snipe threats + direct_threats (Persecutor, Rattlesnake, Eviscerator,
			// Pulsar, Bulwark, Bastion); ghost_volleys for any other. O(1) set lookups.
			const CMilitaryManager::SArtySnipeInfo& gsi = gfm->GetArtySnipeInfo();
			const CCircuitDef* gd = ge->GetCircuitDef();
			// owner 2026-11-24: plus heavy static artillery, ranged_defaults.top_targets (LRPC, tactical launchers)
			const bool heavyGhost = (gd != nullptr) && ((gsi.threats.count(gd->GetId()) > 0) || (gsi.directThreats.count(gd->GetId()) > 0)
				|| gfm->IsTopTarget(gd)
				|| ((volleyLimit > 0) && cdef->GetRangedPolicy().ghostHeavyDefs.count(gd->GetId()) > 0));   // owner 2026-11-24: ghost_heavy
			const int need = volleyLimit > 0 ? ((heavyGhost && heavyVolleyLimit > 0) ? heavyVolleyLimit : volleyLimit)
				: GhostNeedFor(gsi, gd, cdef);
			circuit->LOG("ARTY: %s %i ghost volley %i/%i at %i", cdef->GetDef()->GetName(), unit->GetId(), n, need, track.target);
			if (n >= need) {
				GhostDoneSet(gfs, ge);

				circuit->LOG("ARTY: %s %i fired %i ghost volleys at %i, leaves it until seen", cdef->GetDef()->GetName(),
						unit->GetId(), n, track.target);
			}
		}
	}
	const char* goneWhy = (((volleyLimit > 0) || (frame < track.orderUntil)) && (track.target >= 0)) ? GhostGoneWhy(circuit, track.target) : nullptr;
	if (goneWhy != nullptr) {
		circuit->LOG("ARTY: %s %i target %i %s, stops", cdef->GetDef()->GetName(), unit->GetId(), track.target, goneWhy);
		track.orderUntil = -1;
		track.target = -1;
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
		)
		return false;
	}
    if (!allowFire) {
        if (track.target >= 0) { TRY_UNIT(circuit, unit, unit->CmdStop();) }
        track.target = -1; track.orderUntil = -1;
        return false;
    }
	if (frame < track.orderUntil) {
		return true;  // the volley is on its way; do not replace the order
	}
	if ((frame - track.shot < (volleyLimit > 0 ? 0 : info.ghostIdleFrames)) || (reload > frame)) {
		return false;
	}
	if (ArtyUnsafeHere(circuit, unit, pos, frame)) {
		return false;  // retreat comes first (Task C: real reach for the 3 launchers)
	}
	const bool notAW = !cdef->HasSurfToWater();
	const int canTargetCat = cdef->GetTargetCategory();
	// Owner 2026-12-03: pick by the real, height-adjusted reach (GhostReach2D), not the flat max
	// range. outSq: the old flat band, kept for ghosts the unit must close on (the engine's attack
	// ground walks in; a ranged hull's stationary aim does not, so its caller approaches).
	// scanSq: 1.25x for a cannon's downhill boost. GhostReach2D runs only inside scanSq.
	const float flatMax = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
	const float outSq = SQUARE(flatMax);
	const float scanSq = SQUARE(flatMax * 1.25f);
	struct R { const CEnemyUnit* best; const CEnemyUnit* bestOut; };
	auto scan = [&](const auto& each) {
		float bestSqDist = scanSq;
		float bestOutSqDist = outSq;
		R r{nullptr, nullptr};
		each([&](const CEnemyUnit* e) {
			const CCircuitDef* edef = (e != nullptr) ? e->GetCircuitDef() : nullptr;
			if ((edef == nullptr) || !e->NotInRadarAndLOS() || e->IsIgnore() || e->IsBeingBuilt() || GhostDoneHas(gfs, e)
				|| (e->GetData().losStatus & (SEnemyData::LosMask::HIDDEN | SEnemyData::LosMask::DYING | SEnemyData::LosMask::DEAD))
				|| edef->IsMobile() || edef->IsAbleToFly()
				|| ((edef->GetCategory() & canTargetCat) == 0)
				|| (notAW && (e->GetPos().y < -SQUARE_SIZE * 5)))
			{
				return true;
			}
			if (!edef->HasSurfToLand()) {
				// Engine def reads once per type per task, then O(1).
				auto it = ghostSupport.find(edef->GetId());
				if (it == ghostSupport.end()) {
					springai::UnitDef* ud = edef->GetDef();
					const bool support = (edef->GetShieldMount() != nullptr)
						|| (ud->GetRadarRadius() > 0) || (ud->GetJammerRadius() > 0);
					it = ghostSupport.emplace(edef->GetId(), support).first;
				}
				if (!it->second) {
					return true;
				}
			}
			const float sqDist = pos.SqDistance2D(e->GetPos());
			if ((sqDist >= bestSqDist) && (sqDist >= bestOutSqDist)) return true;
			const float reach = GhostReach2D(circuit, cdef, edef, pos.y, e->GetPos().y);
			if (reach <= 0.f) return true;  // no damaging weapon can hit it at this height difference
			const bool inReach = sqDist <= SQUARE(reach);
			if (inReach ? (sqDist >= bestSqDist) : (sqDist >= bestOutSqDist)) return true;
			if (GhostGone(circuit, e->GetId())) return true;  // owner 16:57Z: no salvo at a seen wreck
			if (inReach) {
				bestSqDist = sqDist;
				r.best = e;
			} else {
				bestOutSqDist = sqDist;
				r.bestOut = e;
			}
			return true;
		});
		return r;
	};
	// Was O(known enemies) per idle call. artyfield: ghost structures are on the STATIC layer, all within 1.25 x the
	// flat range (scanSq; the out-of-reach band is the flat range).
	const R gr = ArtyRun(artyprof::GHOST_FIRE,
		[&]() { return scan(EachUnitAll{circuit->GetEnemyManager()}); },
		[&]() {
			std::vector<int>& ids = FieldIds(artyprof::GHOST_FIRE);
			ArtyFieldNow(circuit).Near(pos.x, pos.z, flatMax * 1.25f, CArtyField::STATIC, ids);
			return scan(EachUnitIds{circuit->GetEnemyManager(), ids});
		},
		[](const R& a, const R& b) { return (a.best == b.best) && (a.bestOut == b.bestOut); });
	const CEnemyUnit* best = gr.best;
	const CEnemyUnit* bestOut = gr.bestOut;
	if (best == nullptr) {
		if (bestOut == nullptr) return false;
		if (volleyLimit > 0) {
			// A stationary aim never closes in: hand the ghost to the caller to walk to its true
			// reach (CRangedEngagement), or leave it.
			if (approach != nullptr) { approach->id = bestOut->GetId(); approach->pos = bestOut->GetPos(); }
			return false;
		}
		// Attack ground: the engine closes to the weapon's own height-aware range. Bounded by
		// GhostApproachExpired so a ghost it cannot walk to is not chased for ever.
		if (GhostApproachExpired(circuit, unit, track, bestOut->GetId(), frame)) return false;
		best = bestOut;
	} else {
		track.approachTarget = -1;
	}
	const bool inReachOrder = (best != bestOut);
	// Owner 2026-12-03: a ghost that took 2 in-reach orders without a shot is left until seen
	// again; before, the same unreachable ghost was re-aimed every 5 s for minutes and froze the hull.
	if (inReachOrder && track.lastInReach && (track.lastTarget == best->GetId()) && (track.orderFrame >= 0)
		&& (track.shot < track.orderFrame))
	{
		if (++track.misses >= 2) {
			track.misses = 0;
			track.lastTarget = -1;
			track.target = -1;
			GhostFireGiveUp(circuit, unit, best->GetId(), "2 orders, no shot");
			return false;
		}
	} else {
		track.misses = 0;
	}
	track.lastTarget = best->GetId();
	track.lastInReach = inReachOrder;
	if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();  // route-task units (FRONT squads, spam lanes) have none
	const int timeout = frame + FRAMES_PER_SEC * 5;
	track.orderUntil = timeout;
	track.target = best->GetId();
	track.orderFrame = frame;
	track.counted = false;
	TRY_UNIT(circuit, unit,
		if (volleyLimit > 0) unit->CmdStationaryGroundTarget(best->GetPos());
        else unit->CmdAttackGround(best->GetPos(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
	)
	circuit->LOG("ARTY: %s %i fires on ghost %s at (%.0f, %.0f), last shot %s %.0f s ago",
			cdef->GetDef()->GetName(), unit->GetId(), best->GetCircuitDef()->GetDef()->GetName(),
			best->GetPos().x, best->GetPos().z, (track.shot < 0) ? "never seen, game time" : "",
			float(frame - std::max(0, track.shot)) / FRAMES_PER_SEC);
	return true;
}

/*
 * Owner 2026-11-03: Thanatos, Arbiter, Boreas, Negotiator and Ambassador were
 * lost to Persecutors (1390), Rattlesnakes and Eviscerators (1380), which
 * outrange them (1200-1310). Before walking into the reach of such a structure
 * (seen, radar dot or ghost image) the unit:
 *  1) shoots seen / radar non-light porc ("porc" list, near the threat) that it
 *     can hit from a spot outside every known threat's reach, from
 *     prep_range_fraction (0.99) of its range, until dead;
 *  2) fires `volleys` at ghost images of that porc, same rule;
 *  3) closes to snipe_range_fraction of its own range of the threat and fires
 *     `volleys` at it (ghost: at its last seen spot);
 *  4) if it is then live (radar or LOS now), attacks it until dead; if it
 *     turns back into a ghost, `volleys` more (owner 02:06Z).
 * Then the ordinary controller has the unit back; that threat is left alone
 * by this unit for repeat_seconds. Returns true while it owns the unit.
 * Owner 2026-11-03 01:36Z: Pulsar, Bulwark and Bastion ("direct_threats") are
 * attacked from snipe_range_fraction before the unit goes into their reach,
 * with no prep step: seen ones until dead (visible_max_volleys at most), ghost
 * images `volleys`, then `volleys` more if seen alive. The outranging threats
 * above are taken first when both are near.
 * Owner 01:43Z: seen porc is shot until dead (visible_max_volleys 0), unless
 * a higher value target meeting the artillery_commander rules (slow commander,
 * then slow heavy unit) is in current weapon range: that is shot first and the
 * sequence waits (those volleys do not count). Give-up timers count from the
 * last volley (stage_max_seconds without one).
 * Cost: O(known enemies) per call while a threat is near, else one pass over
 * known enemies looking only at the threat defs.
 */
namespace {
struct SSnipeHazard { AIFloat3 pos; float sqReach; int id; bool threat; };

bool SnipeAlive(const CEnemyUnit* e)
{
	if ((e == nullptr) || (e->GetCircuitDef() == nullptr) || e->IsHidden() || e->IsDead()) return false;
	return (e->GetData().losStatus & SEnemyData::LosMask::DYING) == 0;
}

// Owner 2026-11-03 20:53Z: share of two weapon-range half-discs, each centred
// on its porc with the flat edge through the porc, perpendicular to the line
// from the porc to `face` (our group's hold point): area of the intersection
// over the smaller half-disc's area. 20 x 24 = 480 area-uniform polar samples
// over the smaller half-disc; O(480).
float HalfDiscShare(const AIFloat3& pA, float rA, const AIFloat3& pB, float rB, const AIFloat3& face)
{
	const bool aSmall = rA <= rB;
	const AIFloat3& pS = aSmall ? pA : pB;
	const AIFloat3& pL = aSmall ? pB : pA;
	const float rS = aSmall ? rA : rB;
	const float rL = aSmall ? rB : rA;
	if ((rS <= 0.f) || (pS.SqDistance2D(pL) > SQUARE(rS + rL))) return 0.f;
	auto axis = [&face](const AIFloat3& p, float& ax, float& az) {
		ax = face.x - p.x; az = face.z - p.z;
		const float len = std::sqrt(ax * ax + az * az);
		if (len < 1.f) { ax = 1.f; az = 0.f; } else { ax /= len; az /= len; }
	};
	float sx, sz, lx, lz;
	axis(pS, sx, sz);
	axis(pL, lx, lz);
	const float base = std::atan2(sz, sx);
	constexpr int NR = 20, NA = 24;
	int inside = 0;
	for (int i = 0; i < NR; ++i) {
		const float r = rS * std::sqrt((i + 0.5f) / NR);
		for (int j = 0; j < NA; ++j) {
			const float a = base - 1.5707963f + 3.14159265f * (j + 0.5f) / NA;
			const float px = pS.x + r * std::cos(a), pz = pS.z + r * std::sin(a);
			const float dx = px - pL.x, dz = pz - pL.z;
			if ((dx * dx + dz * dz <= rL * rL) && (dx * lx + dz * lz >= 0.f)) ++inside;
		}
	}
	return float(inside) / float(NR * NA);
}

// The highest weapon-range half-disc share of aimed heavy `t` with any other
// live or ghost heavy (threats + direct threats) within both ranges; `with`
// gets that heavy. Shares cached per pair for 10 s. O(known enemies + 480 per
// new pair).
float DoubleHeavyShare(CMilitaryManager* military, CEnemyManager* enemyMgr, const CEnemyUnit* t,
		const AIFloat3& face, int frame, const CEnemyUnit*& with)
{
	const CMilitaryManager::SArtySnipeInfo& info = military->GetArtySnipeInfo();
	// Owner 2026-11-03 21:58Z: any two heavies, live or ghost, count.
	const float rT = t->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND);
	auto& cache = military->GetArtySnipeOverlaps();
	struct R { float best; const CEnemyUnit* with; };
	auto scan = [&](const auto& each) {
		R r{0.f, nullptr};
		each([&](const CEnemyUnit* e) {
			if ((e == t) || (e->GetCircuitDef() == nullptr) || e->IsHidden() || e->IsDead()) return true;
			const CCircuitDef::Id hid = e->GetCircuitDef()->GetId();
			if ((info.threats.count(hid) == 0) && (info.directThreats.count(hid) == 0)) return true;
			const float rH = e->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND);
			if (e->GetPos().SqDistance2D(t->GetPos()) > SQUARE(rT + rH)) return true;
			const uint64_t key = (uint64_t(uint32_t(t->GetId())) << 32) | uint32_t(e->GetId());
			auto it = cache.find(key);
			float share;
			if ((it != cache.end()) && (frame - it->second.second < FRAMES_PER_SEC * 10)) {
				share = it->second.first;
			} else {
				share = HalfDiscShare(t->GetPos(), rT, e->GetPos(), rH, face);
				cache[key] = {share, frame};
			}
			if (share > r.best) { r.best = share; r.with = e; }
			return true;
		});
		return r;
	};
	// artyfield: the heavies within rT + the longest heavy reach of t (the per-pair test above still decides).
	const R r = ArtyRun(artyprof::DOUBLE_HEAVY,
		[&]() { return scan(EachUnitAll{enemyMgr}); },
		[&]() {
			CCircuitAI* circuit = military->GetCircuit();
			float rMax = 0.f;
			bool mobile = false;
			for (const std::unordered_set<CCircuitDef::Id>* s : {&info.threats, &info.directThreats}) {
				for (int id : *s) {
					const CCircuitDef* d = circuit->GetCircuitDefSafe(id);
					if (d == nullptr) continue;
					rMax = std::max(rMax, d->GetMaxRange(CCircuitDef::RangeType::LAND));
					mobile |= d->IsMobile();
				}
			}
			std::vector<int>& ids = FieldIds(artyprof::DOUBLE_HEAVY);
			ArtyFieldNow(circuit).Near(t->GetPos().x, t->GetPos().z, rT + rMax, mobile ? CArtyField::ALL : CArtyField::STATIC, ids);
			return scan(EachUnitIds{enemyMgr, ids});
		},
		[](const R& a, const R& b) { return (a.with == b.with) && (a.best == b.best); });
	with = r.with;
	return r.best;
}

const char* SnipeName(const CEnemyUnit* e)
{
	return (e != nullptr && e->GetCircuitDef() != nullptr) ? e->GetCircuitDef()->GetDef()->GetName() : "?";
}
}  // namespace

namespace {
/*
 * Owner 2026-11-01 / 2026-11-03: artillery_commander units shoot a slow enemy
 * commander, then a slow heavy unit (heavy_units, now with Tremor) in current
 * weapon range before anything else, wherever they are: the native artillery
 * task, a FRONT squad route (owner 02:33Z: Arbiters in squads never got this),
 * or a snipe sequence (which waits; those volleys do not count). O(known
 * enemies) at most every 0.5 s per unit while nothing qualifies.
 */
bool ArtyPriorityStep(CCircuitAI* circuit, CCircuitUnit* unit, int frame, CMilitaryManager::SArtySnipeState& st,
		const AIFloat3& pos, float range)
{
	CMilitaryManager* military = circuit->GetMilitaryManager();
	CCircuitDef* cdef = unit->GetCircuitDef();
	if ((frame < st.nextHvScan) && (frame >= st.hvUntil)) {
		return false;
	}
	st.nextHvScan = frame + FRAMES_PER_SEC / 2;
	const CMilitaryManager::SArtyCommInfo& comm = military->GetArtyCommInfo();
	CEnemyInfo* hv = nullptr;
	bool hvComm = false;
	int hvTier = 3;  // owner 2026-11-24: 0 commander, 1 porc_first (Pulsar/Bulwark/Bastion), 2 heavy unit
	if (comm.isEnabled && (comm.defs.count(cdef->GetId()) > 0)) {
		const int canTargetCat = cdef->GetTargetCategory();
		const float sqRange = SQUARE(range);
		struct R { CEnemyInfo* hv; float hvSq; bool hvComm; int hvTier; };
		auto scan = [&](const auto& each) {
			R r{nullptr, std::numeric_limits<float>::max(), false, 3};
			each([&](CEnemyInfo* e) {
				if (e->IsHidden() || !e->IsInRadarOrLOS() || !MissileTargetAllowed(cdef, e)) return true;
				const CCircuitDef* edef = e->GetCircuitDef();
				if ((edef == nullptr) || ((edef->GetCategory() & canTargetCat) == 0)) return true;
				const float sq = pos.SqDistance2D(e->GetPos());
				// owner 2026-12-06: in range by the true (height-aware) reach from here
				if ((sq > sqRange * 2.25f) || (sq > SQUARE(ArtyReachTo(circuit, cdef, pos, e->GetPos(), range)))) return true;
				const float v = e->GetVel().SqLength2D();
				const bool isComm = edef->IsRoleComm() && (v <= comm.maxSqSpeed);
				const bool isPorc = !isComm && (comm.porcFirstDefs.count(edef->GetId()) > 0) && !e->IsBeingBuilt();
				bool isHeavy = false;
				if (!isComm && !isPorc) {
					auto it = comm.heavyMaxSqSpeed.find(edef->GetId());
					isHeavy = (it != comm.heavyMaxSqSpeed.end()) && (v <= it->second);
				}
				const int tier = isComm ? 0 : (isPorc ? 1 : (isHeavy ? 2 : 3));
				if ((tier == 3) || (tier > r.hvTier)) return true;
				if ((tier < r.hvTier) || (sq < r.hvSq)) {
					r.hv = e;
					r.hvSq = sq;
					r.hvComm = isComm;
					r.hvTier = tier;
				}
				return true;
			});
			return r;
		};
		// artyfield: every layer within min(1.5 x range, the true reach bound).
		const R r = ArtyRun(artyprof::PRIORITY,
			[&]() { return scan(EachInfoAll{circuit}); },
			[&]() {
				std::vector<int>& ids = FieldIds(artyprof::PRIORITY);
				ArtyFieldNow(circuit).Near(pos.x, pos.z, std::min(range * 1.5f, ArtyReachBound(circuit, cdef, range)), CArtyField::ALL, ids);
				return scan(EachInfoIds{circuit, ids});
			},
			[](const R& a, const R& b) { return (a.hv == b.hv) && (a.hvTier == b.hvTier); });
		hv = r.hv;
		hvComm = r.hvComm;
		hvTier = r.hvTier;
	}
	if ((hv == nullptr) && (st.orderKey <= -1000000)) {
		CEnemyInfo* cur = circuit->GetEnemyInfo(-1000000 - st.orderKey);
		if ((cur != nullptr) && ArtyT1Exempt(cdef, cur)) {
			T1ExemptDrop(circuit, unit, cur, "priority");
			st.orderKey = -1;
		}
	}
	if (hv != nullptr) {
		st.hvUntil = frame + FRAMES_PER_SEC * 3;
		const int key = -1000000 - hv->GetId();
		if ((st.orderKey != key) || (frame >= st.orderUntil)) {
			if (st.orderKey != key) {
				circuit->LOG("PRIORITY: %s %i shoots %s %s %i in range%s", cdef->GetDef()->GetName(), unit->GetId(),
						hvComm ? "commander" : ((hvTier == 1) ? "porc" : "heavy unit"), hv->GetCircuitDef()->GetDef()->GetName(), hv->GetId(),
						(st.stage != 0) ? " (snipe waits)" : "");
			}
			st.orderKey = key;
			st.orderUntil = frame + FRAMES_PER_SEC * 4;
			const int timeout = frame + FRAMES_PER_SEC * 5;
			if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
			TRY_UNIT(circuit, unit,
				if (hv->GetUnit() != nullptr) {
					unit->GetUnit()->Attack(hv->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
				} else {
					unit->CmdAttackGround(hv->GetPos(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, timeout);
				}
			)
		}
		return true;
	}
	return false;
}
}  // namespace

bool ArtySnipeStep(CCircuitAI* circuit, CCircuitUnit* unit, int frame)
{
	artyprof::Scope profTotal(artyprof::TOTAL_SNIPE_STEP);  // artyfield profiler: the whole snipe step
	CMilitaryManager* military = circuit->GetMilitaryManager();
	const CMilitaryManager::SArtySnipeInfo& info = military->GetArtySnipeInfo();
	CCircuitDef* cdef = unit->GetCircuitDef();
	// Owner 2026-12-07: "can Ambassadors engaging heavy porc or heavy static artillery rally nearby
	// Catapults or Vanguards, of any faction, onto the same priority targets, as they do other
	// Ambassadors, Negotiators and Boreas?" join_units are snipe members that never start a snipe
	// of their own: own-team recruitment (RecruitArtillery) and allied "join me" calls (the ally
	// registry below) take them; then the group's rules (sync volley, same target) apply.
	const bool isJoiner = info.isEnabled && (info.joinDefs.count(cdef->GetId()) > 0);
	const bool isSnipe = info.isEnabled && ((info.defs.count(cdef->GetId()) > 0) || isJoiner);
	const CMilitaryManager::SArtyCommInfo& commInfo = military->GetArtyCommInfo();
	const bool isPriority = commInfo.isEnabled && (commInfo.defs.count(cdef->GetId()) > 0);
	// 2026-11-07: ghost pickers (Arbiter, Tremor, Vanguard) need the volley count and
	// the slow launchers (Tremor) the live pick, even outside both unit lists.
	if (!isSnipe && !isPriority && !ArtyGhostPicker(info, cdef) && !IsSlowMissileLauncher(cdef->GetDef()->GetName())) {
		return false;
	}
	const float range = cdef->GetMaxRange(CCircuitDef::RangeType::LAND);
	springai::Weapon* weapon = unit->GetMainWeapon();
	if ((range < 100.f) || (weapon == nullptr)) {
		return false;
	}
	CMilitaryManager::SArtySnipeState& st = military->GetArtySnipeState(unit->GetId(), frame);
	if ((st.stage != 0) && (frame - st.lastCall > FRAMES_PER_SEC * 10)) {
		st.stage = 0;  // away (retreat, another task) too long: start over
	}
	if (st.fireHeld && ((st.stage != 2) || !st.syncWait)) {
		st.fireHeld = false;  // a synced volley no longer waits: the unit's own fire state back
		unit->TrySetFireState(cdef->GetFireState());
	}
	// Owner 2026-11-04 16:58Z: a lock goes stale only while the unit is out of
	// artillery control (retreat, another task): every artillery update lands here.
	if ((st.lockId >= 0) && (st.lockSeen >= 0) && (frame - st.lockSeen <= FRAMES_PER_SEC * 30)) st.lockSeen = frame;
	st.lastCall = frame;
	const bool allyListed = isSnipe && (range >= info.closeMinRange);  // owner 2026-11-23: in the ally-team registry
	if (allyListed) AllySnipePublish(circuit, unit, st, unit->GetPos(frame), frame);

	// Volleys: a rising main-weapon reload frame or the engine's weapon-fired
	// event; anything within half a reload of the last counted one is the same
	// salvo (Thanatos fires 6 rockets over 1.5 s).
	{
		const int gap = std::max(FRAMES_PER_SEC, cdef->GetReloadTime() / 2);
		const int reload = weapon->GetReloadFrame();
		int shotAt = -1;
		if ((st.reload >= 0) && (reload > st.reload)) shotAt = frame;
		st.reload = reload;
		const int fired = unit->GetFireFrame();
		if (st.fireSeen == -2) {
			st.fireSeen = fired;  // first call: older shots are not ours
		} else if (fired > st.fireSeen) {
			st.fireSeen = fired;
			shotAt = std::max(shotAt, fired);
		}
		if ((shotAt >= 0) && ((st.lastVolley < 0) || (shotAt - st.lastVolley >= gap))) {
			st.lastVolley = shotAt;
			if ((st.stage != 0) && (frame >= st.hvUntil)) ++st.volleys;
			// Owner 2026-11-03 21:36Z: a ghost picked by the default target
			// choice gets `volleys` blind volleys, then is left until a fresh
			// LOS sighting (CArtilleryTask::FindTarget / Execute).
			const CEnemyUnit* ga = ((st.stage == 0) && (st.ghostAim >= 0) && (frame >= st.hvUntil)
					&& !IsTimedGhostLauncher(cdef->GetDef()->GetName()))  // 2026-11-07: Tremor counts time, in Execute
					? circuit->GetEnemyManager()->GetEnemyUnit(st.ghostAim) : nullptr;
			if ((ga != nullptr) && ga->NotInRadarAndLOS()) {
				int& n = GhostCountRef(st, ga);
				st.ghostShots = ++n;
				circuit->LOG("SNIPE: %s %i ghost volley %i/%i at %i", cdef->GetDef()->GetName(), unit->GetId(), n, st.ghostNeed, st.ghostAim);
				if (n >= st.ghostNeed) {
					GhostDoneSet(st, ga);
					circuit->LOG("SNIPE: %s %i fired %i blind volleys (%s) at ghost %i, leaves it until seen", cdef->GetDef()->GetName(),
							unit->GetId(), n, st.ghostHeavy ? "heavy" : "other", st.ghostAim);
					st.ghostAim = -1;
					st.ghostShots = 0;
				}
			}
		}
	}

	// Owner 2026-11-19 22:18Z: a deferred spam retreat starts once this unit has
	// fired (a volley after the hit), or spam_retreat_volley_wait_seconds after the hit without one.
	if (st.retreatPending && ((st.lastVolley >= st.retreatPendingFrame) || (frame - st.retreatPendingFrame >= info.volleyRetreatWaitFrames)
			|| (st.stage != 2)))
	{
		st.retreatPending = false;
		st.retreating = true;
		st.retreatAimed = frame;
		st.retreatOrderUntil = -1;
		circuit->LOG("SPAMRETREAT: start %s %i %s, to (%.0f, %.0f)", cdef->GetDef()->GetName(), unit->GetId(),
				(st.lastVolley >= st.retreatPendingFrame) ? "after its volley" : "(no volley in time)", st.retreatPoint.x, st.retreatPoint.z);
		if (st.fireHeld) {
			st.fireHeld = false;
			unit->TrySetFireState(cdef->GetFireState());
		}
		return true;  // ArtySpamRetreatStep takes it from the next call (false let a ghost pick re-aim it for a call)
	}
	CEnemyManager* enemyMgr = circuit->GetEnemyManager();
	const AIFloat3 pos = unit->GetPos(frame);
	// Owner 2026-11-04 00:29Z: the default ghost pick's image is gone (scouted
	// dead, seen empty): stop the ground fire, drop it, clear its counts.
	const char* aimGone = ((st.stage == 0) && (st.ghostAim >= 0)) ? GhostGoneWhy(circuit, st.ghostAim) : nullptr;
	if (aimGone != nullptr) {
		circuit->LOG("ARTY: %s %i target %i %s, stops (ghost pick)", cdef->GetDef()->GetName(), unit->GetId(), st.ghostAim, aimGone);
		st.ghostDone.erase(st.ghostAim);
		st.ghostAim = -1;
		st.ghostShots = 0;
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
		)
	}
	// Owner 2026-11-19: a launcher in a double-heavy group (stage 2+) keeps the
	// group's target: no slow-launcher live pick, no commander / heavy priority.
	// Owner 2026-11-23 (headless two-BARb test): a free launcher of another team
	// stood on the slow-launcher live pick (a Bulwark in range) while the allied
	// group went in, so it never reached the stage 0 scan. An allied group going
	// in on a threat within recruit_radius takes it, as own-team recruitment does.
	// Every 0.5 s (recruitScan is unused in stage 0); O(allied launchers).
	// Owner 2026-11-24 23:38Z: "join me in attacking this target". Any launcher on a
	// snipe (stage 2+, this AI's or an ally's) calls the free launchers within
	// call_radius of it, and gathering ones (stage 2, not going in yet) on another
	// threat when the call's threat ranks better (fallback_tiers) or, same rank, its
	// group is bigger (no ping-pong between equal groups). An enemy commander in
	// range keeps a free launcher (commanders first). O(registry) per 0.5 s.
	const bool callable = (st.stage == 0) || ((st.stage == 2) && !st.go && !st.syncWait);
	if (allyListed && callable && (frame >= st.callScan)) {
		st.callScan = frame + FRAMES_PER_SEC / 2;
		CAllyTeam* allyTeam = circuit->GetAllyTeam();
		auto& reg = allyTeam->GetAllySnipes();
		auto rankOf = [&](const CEnemyUnit* t) {
			if ((t == nullptr) || (t->GetCircuitDef() == nullptr)) return INT_MAX;
			auto r = info.threatRank.find(t->GetCircuitDef()->GetId());
			return (r != info.threatRank.end()) ? r->second : INT_MAX;
		};
		auto groupOf = [&](int threat) {  // launchers on it, all teams
			int n = 0;
			for (const auto& g : reg) {
				if ((g.second.threat == threat) && (g.second.stage >= 2) && (frame - g.second.lastCall <= FRAMES_PER_SEC * 10)) ++n;
			}
			return n;
		};
		const CEnemyUnit* mine = (st.stage == 2) ? enemyMgr->GetEnemyUnit(st.threat) : nullptr;
		const int myRank = rankOf(mine);
		const int myGroup = (st.stage == 2) ? groupOf(st.threat) : 0;
		int join = -1, joinTeam = -1, joinCaller = -1;
		float joinCallDist = 0.f;
		int joinRank = INT_MAX, joinGroup = 0;
		for (const auto& kv : reg) {
			const CAllyTeam::SAllySnipe& a = kv.second;
			if ((kv.first == unit->GetId()) || (a.stage < 2) || (a.threat < 0) || ((st.stage == 2) && (a.threat == st.threat))
				|| (frame - a.lastCall > FRAMES_PER_SEC * 10) || (allyTeam->GetFriendlyUnit(kv.first) == nullptr)) continue;
			auto sk = st.skipUntil.find(a.threat);
			if ((sk != st.skipUntil.end()) && (frame < sk->second)) continue;
			const float callSq = SQUARE(a.x - pos.x) + SQUARE(a.z - pos.z);
			const CEnemyUnit* t = enemyMgr->GetEnemyUnit(a.threat);
			if (!SnipeAlive(t)) continue;
			// the old rule (an ally going in within recruit_radius of its threat) or the call radius
			// owner 2026-11-30: 750 from the launcher that started it, 400 from one that joined
			const bool inCall = (callSq <= SQUARE(a.first ? info.callFirstRadius : info.callRadius))
					|| (a.go && (a.team != circuit->GetTeamId()) && (pos.SqDistance2D(t->GetPos()) <= SQUARE(info.recruitRadius)));
			if (!inCall) continue;
			const int rank = rankOf(t);
			if (join >= 0) {
				if ((rank > joinRank) || ((rank == joinRank) && (callSq >= SQUARE(joinCallDist)))) continue;  // best rank, nearest caller
			}
			int grp = 0;
			if (st.stage == 2) {
				grp = groupOf(a.threat);
				if (!((rank < myRank) || ((rank == myRank) && (grp > myGroup)))) continue;  // stays with its own group
			}
			join = a.threat;
			joinTeam = a.team;
			joinCaller = kv.first;
			joinCallDist = std::sqrt(callSq);
			joinRank = rank;
			joinGroup = grp;
		}
		if ((join >= 0) && (st.stage == 0)) {
			// commanders first: an identified enemy commander in this launcher's range keeps it
			auto scan = [&](const auto& each) {
				bool found = false;
				each([&](const CEnemyInfo* e) {
					const CCircuitDef* ed = (e != nullptr) ? e->GetCircuitDef() : nullptr;
					if ((ed != nullptr) && ed->IsRoleComm() && e->IsInRadarOrLOS() && !e->IsHidden()
						&& (pos.SqDistance2D(e->GetPos()) <= SQUARE(ArtyReachTo(circuit, cdef, pos, e->GetPos(), range))))
					{
						found = true;
						return false;
					}
					return true;
				});
				return found;
			};
			// artyfield: commanders are mobile: the mobile layers within the true reach bound.
			const bool commHere = ArtyRun(artyprof::CALL_COMM,
				[&]() { return scan(EachInfoAll{circuit}); },
				[&]() {
					std::vector<int>& ids = FieldIds(artyprof::CALL_COMM);
					ArtyFieldNow(circuit).Near(pos.x, pos.z, ArtyReachBound(circuit, cdef, range), CArtyField::MOBILE, ids);
					return scan(EachInfoIds{circuit, ids});
				},
				[](bool a, bool b) { return a == b; });
			if (commHere) join = -1;
		}
		if ((join >= 0) && (st.stage == 0)) {
			// owner 2026-12-04 (Stronghold): then Pulsar/Bulwark/Bastion, one tier, nearest first: one in
			// range nearer than the call's threat keeps the launcher (was pulled past a Bastion to a Pulsar)
			float pfSq = 0.f;
			const CEnemyUnit* jt = enemyMgr->GetEnemyUnit(join);
			if ((ArtyPorcFirstInRange(circuit, cdef, pos, range, join, pfSq) != nullptr)
				&& ((jt == nullptr) || (pfSq < pos.SqDistance2D(jt->GetPos()))))
			{
				join = -1;
			}
		}
		if (join >= 0) {
			// owner 2026-11-30: a static in range (known, or a ghost owed volleys) keeps it too
			bool sg = false;
			if (ArtyStaticInRange(circuit, cdef, st, pos, range, join, sg) != nullptr) join = -1;
		}
		if (join >= 0) {
			if (st.stage == 2) {
				circuit->LOG("CALL: %s %i leaves its group on %i (rank %i, %i launchers) for the call on %i (rank %i, %i launchers)",
						cdef->GetDef()->GetName(), unit->GetId(), st.threat, (myRank == INT_MAX) ? -1 : myRank, myGroup,
						join, (joinRank == INT_MAX) ? -1 : joinRank, joinGroup);
				if (st.fireHeld) {
					st.fireHeld = false;
					unit->TrySetFireState(cdef->GetFireState());
				}
			}
			circuit->LOG("CALL: %s %i answers %i's call (team %i, %.0f away) on %i", cdef->GetDef()->GetName(), unit->GetId(),
					joinCaller, joinTeam, joinCallDist, join);
			const CEnemyUnit* t = enemyMgr->GetEnemyUnit(join);
			st.stage = 2;
			st.threat = join;
			st.direct = (info.threats.count(t->GetCircuitDef()->GetId()) == 0);
			st.target = -1;
			st.volleys = 0;
			st.stageFrame = frame;
			st.orderKey = -1;
			st.go = false;
			st.goFrame = -1;
			st.syncWait = false;
			st.atHold = false;
			st.holdSince = -1;
			st.gatherStart = -1;
			st.hitFrame = -1;
			st.lastHp = -1.f;
			st.hasSnipeSpot = false;
			st.spotFor = -1;
			st.holding = false;
			st.ghostAim = -1;
			st.ghostShots = 0;
			st.recruited = true;
			if (st.missileTarget >= 0) {
				st.missileTarget = -1;
				st.missileOrderUntil = -1;
			}
			circuit->LOG("SNIPE: %s %i joins team %i's group on %s %i, %.0f away", cdef->GetDef()->GetName(), unit->GetId(),
					joinTeam, SnipeName(t), join, std::sqrt(pos.SqDistance2D(t->GetPos())));
			AllySnipePublish(circuit, unit, st, pos, frame);
		}
	}
	// Owner 2026-11-30 (Mescaline AI 11): no group step past a static in range. A launcher
	// on a snipe (any stage) with one of the six enemy static artillery in range other than its threat, in LOS or
	// on identified radar (or dark there and owed ghost volleys), leaves the snipe: the live
	// pick below fires at it until it is dead, a ghost gets its volleys from the default pick
	// (Execute / ArtyHoldBeforeMove); recruitment and calls skip it until the area is clear.
	bool staticGhost = false;
	CEnemyInfo* staticHere = ArtyStaticInRange(circuit, cdef, st, pos, range, (st.stage != 0) ? st.threat : -1, staticGhost);
	if ((staticHere != nullptr) && (st.stage != 0)) {
		// Owner 2026-12-03: only one that comes into reach BEFORE the snipe target does; with the
		// snipe target itself already in reach the launcher stays on the snipe.
		const CEnemyInfo* th = circuit->GetEnemyInfo(st.threat);
		if ((th != nullptr) && (pos.SqDistance2D(th->GetPos()) <= SQUARE(ArtyReachTo(circuit, cdef, pos, th->GetPos(), range)))) {
			staticHere = nullptr;
		}
	}
	// Owner 2026-12-04 (Stronghold ~26 min): a group on a Pulsar walked past a much nearer
	// Bastion. Pulsar/Bulwark/Bastion are one tier, nearest first: one of them in reach and
	// nearer than the snipe target takes the launcher off the snipe the same way; the live
	// pick below then fires at the nearest of the tier.
	CEnemyInfo* leaveFor = ((staticHere != nullptr) && (st.stage != 0)) ? staticHere : nullptr;
	bool leavePorc = false;
	if ((leaveFor == nullptr) && (st.stage != 0)) {
		float pfSq = 0.f;
		CEnemyInfo* pf = ArtyPorcFirstInRange(circuit, cdef, pos, range, st.threat, pfSq);
		const CEnemyInfo* th = (pf != nullptr) ? circuit->GetEnemyInfo(st.threat) : nullptr;
		if ((pf != nullptr) && ((th == nullptr) || (pfSq < pos.SqDistance2D(th->GetPos())))) {
			leaveFor = pf;
			leavePorc = true;
		}
	}
	if (leaveFor != nullptr) {
		circuit->LOG("SNIPE: %s %i leaves its snipe on %i (stage %i%s): %s %s %i in range %.0f, fires at it first%s",
				cdef->GetDef()->GetName(), unit->GetId(), st.threat, st.stage, st.go ? ", going in" : "",
				(!leavePorc && staticGhost) ? "ghost" : (leaveFor->IsInLOS() ? "LOS" : "radar"), leaveFor->GetCircuitDef()->GetDef()->GetName(),
				leaveFor->GetId(), std::sqrt(pos.SqDistance2D(leaveFor->GetPos())), leavePorc ? " (porc_first, nearer)" : "");
		if (st.fireHeld) {
			st.fireHeld = false;
			unit->TrySetFireState(cdef->GetFireState());
		}
		st.stage = 0;
		st.go = false;
		st.goFrame = -1;
		st.syncWait = false;
		st.atHold = false;
		st.holding = false;
		st.holdSince = -1;
		st.gatherStart = -1;
		st.hasSnipeSpot = false;
		st.spotFor = -1;
		st.recruited = false;
		st.orderKey = -1;
		if (allyListed) AllySnipePublish(circuit, unit, st, pos, frame);
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
		)
	}
	const bool groupOwns = isSnipe && (st.stage >= 2);
    if (IsSlowMissileLauncher(cdef->GetDef()->GetName()) && !groupOwns) {
        unit->TrySetFireState(CCircuitDef::FireType::HOLD);
        if (st.missileTarget >= 0) {
            CEnemyInfo* cur = circuit->GetEnemyInfo(st.missileTarget);
            if ((cur != nullptr) && ArtyT1Exempt(cdef, cur)) {
                T1ExemptDrop(circuit, unit, cur, "missile");
                st.missileTarget = -1;
                st.missileOrderUntil = -1;
            }
        }
        // 2026-11-07 (@Barscrewl): known (LOS or identified radar contact, nearest
        // first), then an unidentified radar dot. Was LOS > radar > dot.
        // Owner 2026-11-24: among known ones, commanders first, then porc_first
        // (Pulsar, Bulwark, Bastion), then heavy units, then the rest; nearest
        // inside a tier.
        const CMilitaryManager::SArtyCommInfo& pickInfo = military->GetArtyCommInfo();
        // Owner 2026-12-03: one of the six static artillery in range comes after porc_first and
        // is shot until dead (Amputator, Gauntlet, Agitator, Persecutor, Eviscerator, Rattlesnake).
        // Owner 2026-12-08 (fix 4): a radar-only contact standing still (true speed <= 1 elmo/s) is
        // in range when its drifting position is within reach + our radar error, so the drift does
        // not flip it in and out of range. Moving contacts (patrol, repeat, queued orders) keep the
        // plain test and the speed gate.
        const float driftPad = info.radarDriftPad ? OwnRadarError(circuit, info, frame) : 0.f;
        const float stillSq = SQUARE(1.f / FRAMES_PER_SEC);  // elmos/frame
        struct R { CEnemyInfo* best; float bestSq; int bestTier; };
        auto scan = [&](const auto& each) {
            R r{nullptr, SQUARE(range), 6};
            each([&](CEnemyInfo* e) {
                if (e->IsHidden() || !e->IsInRadarOrLOS() || e->GetData()->IsDead() || e->GetData()->IsDying()
                        || e->GetUnit() == nullptr || !MissileTargetAllowed(cdef, e)) return true;
                const CCircuitDef* edef = e->GetCircuitDef();
                if (edef && ((edef->GetCategory() & cdef->GetTargetCategory()) == 0 || edef->IsIgnore())) return true;
                const AIFloat3& ep = e->GetPos();
                if (!cdef->HasSurfToWater() && ep.y < -SQUARE_SIZE * 5) return true;
                if (!edef && ep.y > std::max(0.f, circuit->GetMap()->GetElevationAt(ep.x, ep.z)) + 100.f) return true;
                const float sq = pos.SqDistance2D(ep);
                // owner 2026-12-03: static artillery by actual weapon reach (height); owner 2026-12-06: every target
                const float pickReach = ArtyReachTo(circuit, cdef, pos, ep, range)
                        + ((!e->IsInLOS() && (e->GetVel().SqLength2D() <= stillSq)) ? driftPad : 0.f);
                if (sq >= SQUARE(pickReach)) return true;
                int tier = 5;  // unidentified dot
                if (e->IsInLOS() || (edef != nullptr)) {
                    tier = 4;
                    if (edef != nullptr) {
                        if (edef->IsRoleComm()) tier = 0;
                        else if ((pickInfo.porcFirstDefs.count(edef->GetId()) > 0) && !e->IsBeingBuilt()) tier = 1;
                        else if (IsStaticArtyDef(edef)) tier = 2;
                        else if (pickInfo.heavyMaxSqSpeed.count(edef->GetId()) > 0) tier = 3;
                    }
                }
                if ((tier < r.bestTier) || ((tier == r.bestTier) && (sq < r.bestSq))) { r.best = e; r.bestSq = sq; r.bestTier = tier; }
                return true;
            });
            return r;
        };
        // artyfield: every layer within the true reach bound + the radar drift pad. A unit that moved since the
        // rebuild is still found (staleness pad); its live speed at this call decides whether it may be shot.
        const R pr = ArtyRun(artyprof::SLOW_PICK,
            [&]() { return scan(EachInfoAll{circuit}); },
            [&]() {
                std::vector<int>& ids = FieldIds(artyprof::SLOW_PICK);
                ArtyFieldNow(circuit).Near(pos.x, pos.z, ArtyReachBound(circuit, cdef, range) + driftPad, CArtyField::ALL, ids);
                return scan(EachInfoIds{circuit, ids});
            },
            [](const R& a, const R& b) { return (a.best == b.best) && (a.bestTier == b.bestTier); });
        CEnemyInfo* best = pr.best;
        const int bestTier = pr.bestTier;
        if (best && (st.missileTarget != best->GetId())) {
            circuit->LOG("ARTYPICK: %s %i tier %s target %i (%s)", cdef->GetDef()->GetName(), unit->GetId(),
                    (bestTier == 0) ? "commander" : ((bestTier == 1) ? "porc" : ((bestTier == 2) ? "static arti" : ((bestTier == 3) ? "heavy" : ((bestTier == 4) ? "known" : "dot")))),
                    best->GetId(), best->IsInLOS() ? "LOS" : "radar");
        }
        if (best) {
            st.missileLastOk = frame;
            st.missileGraceFrom = -1;
            if (st.missileTarget != best->GetId() || frame >= st.missileOrderUntil) {
                if (st.missileTarget != best->GetId()) circuit->LOG("MISSILE: %s %i selects slow %s target %i speed %.2f elmos/s", cdef->GetDef()->GetName(), unit->GetId(), best->IsInLOS() ? "LOS" : "radar", best->GetId(), std::sqrt(best->GetVel().SqLength2D()) * FRAMES_PER_SEC);
                st.missileTarget = best->GetId();
                st.missileOrderUntil = frame + FRAMES_PER_SEC;
                if (unit->GetTravelAct()) unit->GetTravelAct()->StateWait();
                TRY_UNIT(circuit, unit,
                    unit->ClearPriorityTarget();
                    unit->GetUnit()->Attack(best->GetUnit(), UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, frame + FRAMES_PER_SEC * 2);
                )
            }
            return true;
        }
        if (st.missileTarget >= 0) {
            // Owner 2026-12-08 (fix 4): a picked target that drops out (drift past the padded reach,
            // a radar flicker) is kept radar_keep_seconds with no stop order and no ghost rules, while
            // it still stands (not dead / hidden); its last attack order runs out on its own.
            CEnemyInfo* cur = circuit->GetEnemyInfo(st.missileTarget);
            if ((cur != nullptr) && !cur->IsHidden() && !cur->GetData()->IsDead() && !cur->GetData()->IsDying()
                    && (st.missileLastOk >= 0) && (frame - st.missileLastOk < info.radarKeepFrames)) {
                if (st.missileGraceFrom < 0) {
                    st.missileGraceFrom = frame;
                    circuit->LOG("MISSILE: %s %i keeps target %i (%s, %.0f from here), up to %.0f s", cdef->GetDef()->GetName(), unit->GetId(),
                            st.missileTarget, cur->IsInLOS() ? "LOS" : (cur->IsInRadarOrLOS() ? "radar" : "dark"),
                            std::sqrt(pos.SqDistance2D(cur->GetPos())), float(info.radarKeepFrames) / FRAMES_PER_SEC);
                }
                return true;
            }
            circuit->LOG("MISSILE: %s %i drops live target %i (no eligible slow target), resumes ghost rules", cdef->GetDef()->GetName(), unit->GetId(), st.missileTarget);
            st.missileGraceFrom = -1;
            st.missileTarget = -1;
            st.missileOrderUntil = -1;
            TRY_UNIT(circuit, unit,
                unit->ClearPriorityTarget();
                unit->CmdStop();
            )
        }
    }
	if (isPriority && !groupOwns && ArtyPriorityStep(circuit, unit, frame, st, pos, range)) {
		return true;
	}
	if ((staticHere != nullptr) && staticGhost && (st.stage == 0)) {
		return false;  // owner 2026-11-30: a dark static in range gets its ghost volleys (default pick) before any snipe starts
	}
	if (!isSnipe || (range < info.closeMinRange)) {
		return false;  // owner 21:36Z: Thanatos/Arbiter: default target choice + GhostFireStep only
	}
	if (isJoiner && (st.stage == 0)) {
		return false;  // owner 2026-12-07: a joiner never starts a snipe; its own controller keeps it until called
	}
	auto skipped = [&st, frame](int id) {
		auto it = st.skipUntil.find(id);
		if (it == st.skipUntil.end()) return false;
		if (frame < it->second) return true;
		st.skipUntil.erase(it);
		return false;
	};
	auto reachOf = [&info](const CCircuitDef* edef) {
		return edef->GetMaxRange(CCircuitDef::RangeType::LAND) + info.threatMargin;
	};

	if (st.stage == 0) {
		if (frame < st.nextScan) {
			return false;
		}
		st.nextScan = frame + FRAMES_PER_SEC / 2;
		// Test round 3: the nearest threat (a Pulsar 370 from a Persecutor) was
		// sniped first from a spot inside the other's reach. A threat whose snipe
		// spot can sit outside every other threat's reach goes first; else the
		// earliest in "threats" (Persecutor before Pulsar); then nearest.
		// O(threats^2 x 13) once per 0.5 s, only with a threat in range.
		std::vector<std::pair<AIFloat3, float>> allThreats;  // pos, reach^2
		std::vector<int> allIds;
		{
			auto scan = [&](const auto& each) {
				std::vector<int> found;
				each([&](const CEnemyUnit* e) {
					if (!SnipeAlive(e) || e->IsBeingBuilt()) return true;   // owner 2026-12-04: 20 s build grace
					if (info.threats.count(e->GetCircuitDef()->GetId()) == 0) return true;
					found.push_back(e->GetId());
					return true;
				});
				return found;
			};
			// artyfield: the threat defs' own id-ordered lists (map-wide: a far threat still blocks a walk),
			// not every enemy unit. The walk check is any-of, so order does not matter.
			allIds = ArtyRun(artyprof::STAGE0_THREATS,
				[&]() { return scan(EachUnitAll{enemyMgr}); },
				[&]() {
					std::vector<int>& ids = FieldIds(artyprof::STAGE0_THREATS);
					ArtyFieldNow(circuit).ByDefSets(info.threats, (const decltype(info.threats)*)nullptr, ids);
					return scan(EachUnitIds{enemyMgr, ids});
				},
				[](const std::vector<int>& a, const std::vector<int>& b) { return SameIds(a, b); });
			allThreats.reserve(allIds.size());
			for (int id : allIds) {
				const CEnemyUnit* e = enemyMgr->GetEnemyUnit(id);
				allThreats.push_back({e->GetPos(), SQUARE(reachOf(e->GetCircuitDef()))});
			}
		}
		// Round 5: coming in from one side, a unit entered the Pulsar's trigger
		// before the Persecutor's, so the Persecutor was never compared. Once one
		// threat triggers, every threat within porc_radius of it is a candidate.
		std::vector<AIFloat3> triggered;
		for (size_t i = 0; i < allThreats.size(); ++i) {
			const CEnemyUnit* e = enemyMgr->GetEnemyUnit(allIds[i]);
			if ((e == nullptr) || (!e->IsInRadarOrLOS() && GhostDoneHas(st, e))) continue;
			const float trigger = reachOf(e->GetCircuitDef()) + info.triggerDistance;
			if (pos.SqDistance2D(allThreats[i].first) < SQUARE(trigger)) triggered.push_back(allThreats[i].first);
		}
		auto nearTriggered = [&](const AIFloat3& p) {
			for (const AIFloat3& t : triggered) {
				if (p.SqDistance2D(t) <= SQUARE(info.porcRadius)) return true;
			}
			return false;
		};
		const float snipeR = range * info.snipeFraction;
		auto clearSpot = [&](const CEnemyUnit* t) {
			const AIFloat3& tp = t->GetPos();
			const float base = std::atan2(pos.z - tp.z, pos.x - tp.x);
			for (int k = 0; k < 24; ++k) {
				const float off = ((k + 1) / 2) * (3.14159265f / 12.f) * ((k % 2 == 0) ? 1.f : -1.f);
				// owner 2026-12-06: snipe_range_fraction of the true reach from that spot (uphill shorter, downhill longer)
				const AIFloat3 c = ArtyTrueStand(circuit, cdef, tp, base + off, info.snipeFraction, range);
				const float cap = std::max(0.f, pos.distance2D(tp) - snipeR)
					+ t->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND) * 1.5707963f;  // owner 02:50Z detour cap
				if (pos.SqDistance2D(c) > SQUARE(cap)) continue;
				// The spot and the straight walk to it (test round 4: a Pulsar spot
				// existed only behind it, reached through the Persecutor's reach).
				bool ok = true;
				const float len = pos.distance2D(c);
				const int n = std::max(1, int(len / 100.f));
				for (int w = n; ok && (w >= 1); --w) {
					const float f = float(w) / n;
					const AIFloat3 p(pos.x + (c.x - pos.x) * f, 0.f, pos.z + (c.z - pos.z) * f);
					for (size_t i = 0; ok && (i < allThreats.size()); ++i) {
						if ((allIds[i] != t->GetId()) && (p.SqDistance2D(allThreats[i].first) < allThreats[i].second)) ok = false;
					}
				}
				if (ok) return true;
			}
			return false;
		};
		struct S0 { const CEnemyUnit* best; bool bestDirect; bool bestClear; bool bestInRange; int bestRank; float bestSq; };
		auto scan = [&](const auto& each) {
			const CEnemyUnit* best = nullptr;
			bool bestDirect = true;
			bool bestClear = false;
			bool bestInRange = false;
			int bestRank = std::numeric_limits<int>::max();
			float bestSq = std::numeric_limits<float>::max();
			each([&](const CEnemyUnit* e) {
				if (!SnipeAlive(e) || e->IsBeingBuilt()) return true;   // owner 2026-12-04: 20 s build grace
				const CCircuitDef::Id eid = e->GetCircuitDef()->GetId();
				const bool direct = info.threats.count(eid) == 0;
				if (direct && (info.directThreats.count(eid) == 0)) return true;
				// Owner 2026-11-04 20:08Z: a re-sighting by radar or LOS resets a
				// ghost's volleys (was LOS only).
				if (e->IsInRadarOrLOS()) GhostSeen(st, e->GetId());
				// Owner 2026-11-03 21:58Z: live or ghost, a heavy only starts a sequence
				// through a pair above double_heavy_overlap (checked below); a single
				// one is left to the default target choice.
				if (!e->IsInRadarOrLOS() && GhostDoneHas(st, e)) return true;  // its ghost already had the volleys
				// Owner 2026-11-24 (Bismuth): direct threats compete in the fallback tiers
				// (Pulsar = Bulwark = Bastion before Persecutor = Rattlesnake = Eviscerator).
				float sq = pos.SqDistance2D(e->GetPos());
				const float trigger = reachOf(e->GetCircuitDef()) + info.triggerDistance;
				// Owner 2026-12-04 (Stronghold ~26 min): a Bastion nearer than a Pulsar was no
				// candidate outside its own reach (direct threats started only inside it) while the
				// Pulsar started from start_radius. A direct threat in fallback_tiers (Bulwark,
				// Bastion) now starts like a threat, so the nearest of the tier wins.
				const bool tieredDirect = direct && (info.threatRank.count(eid) > 0);
				const bool gateDirect = direct && !tieredDirect;
				if ((sq >= SQUARE(trigger)) && (gateDirect || !nearTriggered(e->GetPos()))) {
					// Owner 2026-11-23 (Smolders): 6 Ambassadors stood idle 1640-1730 from a
					// Pulsar + Rattlesnake for 3 min, outside the 1500 trigger (reach + 0).
					// A double heavy, or a threat an allied group is going in on, now
					// starts from recruit_radius (2000); a single heavy still does not.
					if (gateDirect || (sq >= SQUARE(std::max(trigger, info.startRadius)))) return true;  // 2026-11-30: start_radius (was recruit_radius)
				}
				// Only a threat that can start (a double heavy, or one an allied group is
				// going in on) is a candidate, so a nearer single heavy cannot block it.
				if (AllySnipeCount(circuit, e->GetId(), {}, 0.f, frame).going == 0) {
					const CEnemyUnit* w = nullptr;
					const float sh = DoubleHeavyShare(military, enemyMgr, e, pos, frame, w);
					if ((w == nullptr) || (sh <= info.doubleHeavyOverlap)) return true;
				}
				if (skipped(e->GetId())) return true;
				// Owner 2026-11-30 (Hades Ponds 37-44 min, Ambassadors sent to a deep ghost
				// Persecutor): a high-priority target already in this launcher's range comes
				// first, then the nearest one to it; the fallback tier (owner 2026-11-24:
				// Pulsar/Bulwark/Bastion, then Persecutor/Rattlesnake/Eviscerator) and a clear
				// firing spot only break ties. The old "a threat others already work on counts
				// at half distance" bonus is gone: with the 750/400 call it pulled launchers
				// past nearer targets to a far group's threat.
				const bool inRange = sq <= SQUARE(ArtyReachTo(circuit, cdef, pos, e->GetPos(), range));   // owner 2026-12-06: true reach
				const bool clear = clearSpot(e);
				int rank = std::numeric_limits<int>::max();
				auto rit = info.threatRank.find(e->GetCircuitDef()->GetId());
				if (rit != info.threatRank.end()) rank = rit->second;
				const bool better = (best == nullptr)
					|| (inRange && !bestInRange)
					|| ((inRange == bestInRange) && ((sq < bestSq - 1.f)
						|| ((std::abs(sq - bestSq) <= 1.f) && ((rank < bestRank) || ((rank == bestRank) && clear && !bestClear)))));
				if (better) {
					bestSq = sq;
					best = e;
					bestDirect = direct;
					bestClear = clear;
					bestRank = rank;
					bestInRange = inRange;
				}
				return true;
			});
			return S0{best, bestDirect, bestClear, bestInRange, bestRank, bestSq};
		};
		// artyfield: the threat and direct-threat defs' own id-ordered lists, not every enemy unit (map-wide as before:
		// start_radius and the triggered porc_radius decide, not the distance from here). Same order as the old loop
		// would give only in id order; ties between equal candidates (same sq, rank, clear) go to the lower id.
		const S0 s0 = ArtyRun(artyprof::STAGE0_CANDS,
			[&]() { return scan(EachUnitAll{enemyMgr}); },
			[&]() {
				std::vector<int>& ids = FieldIds(artyprof::STAGE0_CANDS);
				ArtyFieldNow(circuit).ByDefSets(info.threats, &info.directThreats, ids);
				return scan(EachUnitIds{enemyMgr, ids});
			},
			[](const S0& a, const S0& b) { return a.best == b.best; });
		const CEnemyUnit* best = s0.best;
		const bool bestDirect = s0.bestDirect;
		if (best == nullptr) {
			return false;
		}
		// Owner 2026-11-03 21:36Z / 21:58Z: the default target choice is the
		// baseline (a single ghost is one of its targets); only a heavy, live or
		// ghost, sharing more than double_heavy_overlap with another live or
		// ghost heavy starts a sequence, straight to the gather (no prep porc).
		// Owner 2026-11-23: allied BARb launchers (other teams) count too; a threat
		// an allied group is already going in on is joined without the checks.
		const SAllySnipeCount ally = AllySnipeCount(circuit, best->GetId(), {pos}, info.recruitRadius, frame);
		if (ally.going == 0) {
			const CEnemyUnit* with = nullptr;
			const float share = DoubleHeavyShare(military, enemyMgr, best, pos, frame, with);
			if ((with == nullptr) || (share <= info.doubleHeavyOverlap)) {
				return false;
			}
		}
		// Owner 2026-11-19: no gather point; a double heavy starts only with 3
		// launchers in the area: this one, free ones within recruit_radius of it or
		// of the threat, and those already on it. Fewer: the default target choice
		// keeps the unit (one log line per threat or per 10 s). O(team units +
		// snipe states) per 0.5 s scan, only with a double heavy near.
		{
			int squad = 0;
			int area = 1 + RecruitArtillery(circuit, {pos}, best->GetId(), bestDirect, false, -1, frame, squad, false, unit->GetId());
			for (const auto& kv : military->GetArtySnipeStates()) {
				const CMilitaryManager::SArtySnipeState& o = kv.second;
				if ((kv.first != unit->GetId()) && (o.threat == best->GetId()) && (o.stage != 0)
					&& (frame - o.lastCall <= FRAMES_PER_SEC * 10)) ++area;
			}
			const int allyArea = ally.freeNear + ally.onIt;
			if ((ally.going == 0) && (area + allyArea < 3)) {
				if ((st.areaWaitFor != best->GetId()) || (frame - st.areaWaitLog >= FRAMES_PER_SEC * 10)) {
					st.areaWaitFor = best->GetId();
					st.areaWaitLog = frame;
					circuit->LOG("SNIPE: %s %i waits on double heavy %s %i: %i of 3 launchers in the area (%i allied), %.0f away",
							cdef->GetDef()->GetName(), unit->GetId(), SnipeName(best), best->GetId(), area + allyArea, allyArea,
							std::sqrt(pos.SqDistance2D(best->GetPos())));
				}
				return false;
			}
			if (ally.going > 0) {
				circuit->LOG("SNIPE: %s %i joins the allied group on %s %i: %i allied going in, %i of ours in the area",
						cdef->GetDef()->GetName(), unit->GetId(), SnipeName(best), best->GetId(), ally.going, area);
			} else if (allyArea > 0) {
				circuit->LOG("SNIPE: %s %i counts %i allied launchers on %s %i (%i of ours)",
						cdef->GetDef()->GetName(), unit->GetId(), allyArea, SnipeName(best), best->GetId(), area);
			}
		}
		st.stage = 2;
		st.recruited = false;  // triggered itself
		st.recruitScan = -1;   // 2026-11-23: the stage 0 ally scan reuses it; recruit on this call
		st.direct = bestDirect;
		st.go = false;
		st.atHold = false;
		st.holdSince = -1;
		st.gatherStart = -1;
		st.hasSnipeSpot = false;
		st.spotFor = -1;
		st.holding = false;
		st.threat = best->GetId();
		st.target = -1;
		st.volleys = 0;
		st.stageFrame = frame;
		st.orderKey = -1;
		circuit->LOG("SNIPE: %s %i starts on %s%s %i (%s) at (%.0f, %.0f), %.0f away, its reach %.0f, own range %.0f",
				cdef->GetDef()->GetName(), unit->GetId(), bestDirect ? "porc " : "", SnipeName(best), best->GetId(),
				best->IsInRadarOrLOS() ? "visible" : "ghost", best->GetPos().x, best->GetPos().z,
				std::sqrt(pos.SqDistance2D(best->GetPos())), reachOf(best->GetCircuitDef()), range);
		if (allyListed) AllySnipePublish(circuit, unit, st, pos, frame);
	}

	const CEnemyUnit* threat = enemyMgr->GetEnemyUnit(st.threat);
	auto finish = [&](const char* why) {
		circuit->LOG("SNIPE: %s %i done with %s %i: %s", cdef->GetDef()->GetName(), unit->GetId(),
				SnipeName(threat), st.threat, why);
		st.skipUntil[st.threat] = frame + info.repeatFrames;
		st.stage = 0;
		st.threat = -1;
		st.target = -1;
		st.orderKey = -1;
		st.syncWait = false;
		if (st.fireHeld) {
			st.fireHeld = false;
			unit->TrySetFireState(cdef->GetFireState());
		}
		if (allyListed) AllySnipePublish(circuit, unit, st, pos, frame);  // allies see the give-up at once
		return false;  // the ordinary controller takes over on this same call
	};
	const char* threatGone = !SnipeAlive(threat) ? "dead"
			: (!threat->IsInRadarOrLOS() ? GhostGoneWhy(circuit, st.threat) : nullptr);
	if (threatGone != nullptr) {
		// Owner 00:29Z: stop the queued ground fire / attack on a gone target.
		// Owner 16:58Z: "target dead" and "ghost gone" (seen empty / wreck) apart.
		const int gone = st.threat;
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
		)
		st.ghostDone.erase(gone);
		return finish((std::strcmp(threatGone, "dead") == 0) ? "target dead, stops"
				: (std::strcmp(threatGone, "wreck") == 0) ? "ghost gone (wreck seen), stops" : "ghost gone (seen empty), stops");
	}

	// Hazards: every known threat structure, plus (avoid_other_porc) other armed
	// ground-hitting porc with a reach up to 2000. O(known enemies).
	auto hazardScan = [&](const auto& each) {
		std::vector<SSnipeHazard> found;
		each([&](const CEnemyUnit* e) {
			if (!SnipeAlive(e) || e->IsBeingBuilt()) return true;   // owner 2026-12-04: 20 s build grace
			const CCircuitDef* edef = e->GetCircuitDef();
			if (edef->IsMobile()) return true;
			const bool isThreat = info.threats.count(edef->GetId()) > 0;
			if (!isThreat && (!info.avoidOtherPorc || !edef->HasSurfToLand())) return true;
			const float r = edef->GetMaxRange(CCircuitDef::RangeType::LAND);
			if ((r <= 0.f) || (!isThreat && (r > 2000.f))) return true;
			found.push_back({e->GetPos(), SQUARE(r + info.threatMargin), e->GetId(), isThreat});
			return true;
		});
		return found;
	};
	// artyfield: structures only (the STATIC layer's id list), not every enemy unit. Every use of the list is any-of
	// or a count, so its order does not matter.
	const std::vector<SSnipeHazard> hazards = ArtyRun(artyprof::SNIPE_HAZARDS,
		[&]() { return hazardScan(EachUnitAll{enemyMgr}); },
		[&]() {
			std::vector<int>& ids = FieldIds(artyprof::SNIPE_HAZARDS);
			ArtyFieldNow(circuit).All(CArtyField::STATIC, ids);
			return hazardScan(EachUnitIds{enemyMgr, ids});
		},
		[](const std::vector<SSnipeHazard>& a, const std::vector<SSnipeHazard>& b) {
			std::vector<int> x, y;
			for (const SSnipeHazard& h : a) x.push_back(h.id);
			for (const SSnipeHazard& h : b) y.push_back(h.id);
			return SameIds(std::move(x), std::move(y));
		});
	// Outside every hazard but `except`; threatsOnly for walk checks.
	auto safeAt = [&hazards](const AIFloat3& p, int except, bool threatsOnly) {
		for (const SSnipeHazard& h : hazards) {
			if ((h.id == except) || (threatsOnly && !h.threat)) continue;
			if (p.SqDistance2D(h.pos) < h.sqReach) return false;
		}
		return true;
	};
	// Owner 02:47Z: the walk to a firing spot must stay out of every hazard's
	// reach (threats and other armed porc, ghost images included), the target
	// excepted; no safe walk means no spot, and the prep porc step comes first.
	auto walkSafe = [&](const AIFloat3& a, const AIFloat3& b, int except) {
		if (!safeAt(a, except, false)) return true;  // already inside: any way out will do
		const float len = a.distance2D(b);
		const int n = std::max(1, int(len / 100.f));
		for (int i = 1; i <= n; ++i) {
			const float t = float(i) / n;
			if (!safeAt(AIFloat3(a.x + (b.x - a.x) * t, 0.f, a.z + (b.z - a.z) * t), except, false)) return false;
		}
		return true;
	};
	CTerrainManager* terrain = circuit->GetTerrainManager();
	// A firing spot `radius` from `aim`, nearest the unit: angles out to 90
	// degrees either side of the line to the unit, two rings. strict: every
	// spot and the walk to it must be safe (except `except`); otherwise the
	// safest-first fallback is the straight approach.
	// Owner 02:49Z/02:50Z: no detour longer than pi/2 x the aimed porc's weapon
	// range (a quarter circle around it): a spot counts only within (straight
	// distance to firing range) + that.
	auto rangeOf = [](const CEnemyUnit* e, float fallback) {
		const float r = e->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND);
		return (r > 0.f) ? r : fallback;
	};
	auto findSpot = [&](const AIFloat3& aim, float radius, int except, bool strict, AIFloat3& out, float porcRange) {
		float base = std::atan2(pos.z - aim.z, pos.x - aim.x);
		const float maxWalk = std::max(0.f, pos.distance2D(aim) - radius) + porcRange * 1.5707963f;
		bool found = false;
		float bestSq = std::numeric_limits<float>::max();
		// Owner 2026-11-03 16:30Z: with significant overlap, attack from the side
		// with the least shared overlap: the fallback (no fully safe spot) is the
		// candidate covered by the fewest other hazards, then the least exposed
		// walk, then the nearest. O(26 candidates x hazards x walk samples).
		bool haveLeast = false;
		AIFloat3 least;
		int leastExp = std::numeric_limits<int>::max(), leastWalk = std::numeric_limits<int>::max();
		float leastSq = std::numeric_limits<float>::max();
		auto exposure = [&hazards, except](const AIFloat3& p) {
			int n = 0;
			for (const SSnipeHazard& h : hazards) {
				if ((h.id != except) && (p.SqDistance2D(h.pos) < h.sqReach)) ++n;
			}
			return n;
		};
		for (float ring : {1.f, 0.85f}) {
			for (int k = 0; k <= 12; ++k) {
				const float off = ((k + 1) / 2) * (3.14159265f / 12.f) * ((k % 2 == 0) ? 1.f : -1.f);
				// owner 2026-12-06: radius / range of the true reach from that spot (uphill shorter, downhill longer)
				const AIFloat3 c = (range > 0.f) ? ArtyTrueStand(circuit, cdef, aim, base + off, radius / range, range, ring)
					: AIFloat3(aim.x + std::cos(base + off) * radius * ring, 0.f, aim.z + std::sin(base + off) * radius * ring);
				if (!terrain->CanMoveToPos(unit->GetArea(), c)) continue;
				const float sq = pos.SqDistance2D(c);
				if (sq > SQUARE(maxWalk)) continue;
				if (safeAt(c, except, false) && walkSafe(pos, c, except)) {
					if (sq < bestSq) { bestSq = sq; out = c; found = true; }
					continue;
				}
				if (strict || found) continue;
				const int e = exposure(c);
				int w = 0;
				const int n = std::max(1, int(std::sqrt(sq) / 100.f));
				for (int i = 1; i <= n; ++i) {
					const float t = float(i) / n;
					if (exposure(AIFloat3(pos.x + (c.x - pos.x) * t, 0.f, pos.z + (c.z - pos.z) * t)) > 0) ++w;
				}
				if ((e < leastExp) || ((e == leastExp) && ((w < leastWalk) || ((w == leastWalk) && (sq < leastSq))))) {
					least = c; leastExp = e; leastWalk = w; leastSq = sq; haveLeast = true;
				}
			}
		}
		if (!found && !strict && haveLeast) {
			out = least;
			found = true;
		}
		if (!found && !strict) {
			out = AIFloat3(aim.x + std::cos(base) * radius, 0.f, aim.z + std::sin(base) * radius);
			CTerrainManager::CorrectPosition(out);
			found = true;
		}
		return found;
	};
	// Orders: move to the spot (when needed), then the attack queued behind it.
	// Re-sent every 8 s or when the aim changes; a seen target is attacked
	// (it is followed by the engine), a ghost gets ground fire on its spot.
	auto issue = [&](const CEnemyUnit* aim, bool ghost, bool move, int key) {
		if ((key == st.orderKey) && (frame < st.orderUntil)) return;
		st.orderKey = key;
		st.orderUntil = frame + FRAMES_PER_SEC * 8;
		const int timeout = frame + FRAMES_PER_SEC * 12;
		if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
		TRY_UNIT(circuit, unit,
			short opts = UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY;
			if (move) {
				unit->CmdMoveTo(st.spot, 0, timeout);
				opts |= UNIT_COMMAND_OPTION_SHIFT_KEY;
			}
			if (!ghost && (aim->GetUnit() != nullptr)) {
				unit->GetUnit()->Attack(aim->GetUnit(), opts, timeout);
			} else {
				unit->CmdAttackGround(aim->GetPos(), opts, timeout);
			}
		)
	};
	auto stop = [&]() {
		st.orderKey = -1;
		TRY_UNIT(circuit, unit,
			unit->CmdStop();
		)
	};

	if (st.stage == 1) {
		// Already inside a threat's reach and within snipe range of it (it was
		// revealed late): exposed anyway, so snipe now. Inside but farther out:
		// the prep spots below lead it back out first (test: 4 of 8 units that
		// sniped alone from inside died).
		if (!safeAt(pos, -1, true)
			&& (pos.SqDistance2D(threat->GetPos()) <= SQUARE(ArtyReachTo(circuit, cdef, pos, threat->GetPos(), range) * info.snipeFraction + 16.f)))
		{
			circuit->LOG("SNIPE: %s %i already within range of %s %i inside its reach, snipes now",
					cdef->GetDef()->GetName(), unit->GetId(), SnipeName(threat), st.threat);
			st.stage = 2;
			st.go = true;
			st.volleys = 0;
			st.stageFrame = frame;
			st.target = -1;
		}
	}
	while (st.stage == 1) {
		const CEnemyUnit* target = (st.target >= 0) ? enemyMgr->GetEnemyUnit(st.target) : nullptr;
		if (target != nullptr) {
			const bool seen = target->IsInRadarOrLOS();
			const char* why = nullptr;
			if (!SnipeAlive(target)) {
				why = "destroyed";
			} else if (!seen && (GhostGoneWhy(circuit, st.target) != nullptr)) {
				why = "ghost gone (seen empty or wreck)";  // owner 16:57Z: no salvo at a wreck
				st.targetGhost = false;  // gone: not kept as a done ghost
				TRY_UNIT(circuit, unit,
					unit->CmdStop();
				)
			} else {
				if (!st.targetGhost && !seen) {
					st.targetGhost = true;  // lost from radar and LOS: the ghost rule from here
					st.volleys = 0;
				} else if (st.targetGhost && seen) {
					st.targetGhost = false;  // shown again: shoot until dead
				}
				// owner 20:08Z: a ghost prep target gets 3 if heavy, else 1
				const int cap = st.targetGhost ? GhostNeedFor(info, target->GetCircuitDef(), cdef) : info.visibleMaxVolleys;  // 0: until dead
				if ((cap > 0) && (st.volleys >= cap)) why = st.targetGhost ? "ghost volleys fired" : "volley cap";
				else if (st.drifts >= 2) why = "cannot be hit from outside the threats' reach";
				else if (frame - std::max(st.targetFrame, st.lastVolley) > info.stageFrames) why = "no volley, gives up";
			}
			if (why != nullptr) {
				circuit->LOG("SNIPE: %s %i prep %s %i %s (%i volleys)", cdef->GetDef()->GetName(), unit->GetId(),
						SnipeName(target), st.target, why, st.volleys);
				st.skipUntil[st.target] = frame + info.repeatFrames;
				if (st.targetGhost) GhostDoneSet(st, target);  // a dead one stays a ghost: once is enough
				st.target = -1;
				target = nullptr;
			}
		}
		if (target == nullptr) {
			// Next prep target: seen / radar first, then ghosts; nearest spot.
			const float prepRadius = range * info.prepFraction;
			struct P { const CEnemyUnit* best; AIFloat3 bestSpot; bool bestSeen; float bestSq; };
			auto scan = [&](const auto& each) {
				P r{nullptr, AIFloat3(), false, std::numeric_limits<float>::max()};
				each([&](const CEnemyUnit* e) {
					if (!SnipeAlive(e) || (info.porc.count(e->GetCircuitDef()->GetId()) == 0)
						|| (info.threats.count(e->GetCircuitDef()->GetId()) > 0)  // a threat gets its own snipe
						|| (e->IsInRadarOrLOS() && e->IsBeingBuilt())
						|| (e->GetPos().SqDistance2D(threat->GetPos()) > SQUARE(info.porcRadius))
						|| skipped(e->GetId()))
					{
						return true;
					}
					const bool seen = e->IsInRadarOrLOS();
					if (seen) GhostSeen(st, e->GetId());  // owner 2026-11-04 20:08Z: radar or LOS resets
					else if (GhostDoneHas(st, e)) return true;
					if (r.bestSeen && !seen) return true;
					AIFloat3 spot;
					if ((pos.SqDistance2D(e->GetPos()) <= SQUARE(prepRadius)) && safeAt(pos, e->GetId(), false)) {
						spot = pos;  // already a safe firing spot
					} else if (!findSpot(e->GetPos(), prepRadius, e->GetId(), true, spot, rangeOf(e, prepRadius))) {
						return true;  // cannot be shot from outside the threats' reach
					}
					const float sq = pos.SqDistance2D(spot);
					if ((seen && !r.bestSeen) || (sq < r.bestSq)) {
						r.best = e;
						r.bestSpot = spot;
						r.bestSq = sq;
						r.bestSeen = seen;
					}
					return true;
				});
				return r;
			};
			// artyfield: the porc within porc_radius of the threat (STATIC layer; mobile layers too if a prep def moves).
			const P pr = ArtyRun(artyprof::PREP_PORC,
				[&]() { return scan(EachUnitAll{enemyMgr}); },
				[&]() {
					std::vector<int>& ids = FieldIds(artyprof::PREP_PORC);
					const uint8_t layers = DefsHaveMobile(circuit, info.porc) ? CArtyField::ALL : CArtyField::STATIC;
					ArtyFieldNow(circuit).Near(threat->GetPos().x, threat->GetPos().z, info.porcRadius, layers, ids);
					return scan(EachUnitIds{enemyMgr, ids});
				},
				[](const P& a, const P& b) { return a.best == b.best; });
			const CEnemyUnit* best = pr.best;
			const AIFloat3 bestSpot = pr.bestSpot;
			const bool bestSeen = pr.bestSeen;
			const float bestSq = pr.bestSq;
			if (best == nullptr) {
				circuit->LOG("SNIPE: %s %i no safe prep porc left, closes on %s %i", cdef->GetDef()->GetName(),
						unit->GetId(), SnipeName(threat), st.threat);
				st.stage = 2;
				st.volleys = 0;
				st.stageFrame = frame;
				break;
			}
			st.target = best->GetId();
			st.targetGhost = !bestSeen;
			st.targetFrame = frame;
			st.volleys = 0;
			st.spot = bestSpot;
			st.orderKey = -1;
			st.drifts = 0;
			st.drifting = false;
			circuit->LOG("SNIPE: %s %i prep %s %s %i at (%.0f, %.0f) from (%.0f, %.0f), %.0f to walk",
					cdef->GetDef()->GetName(), unit->GetId(), bestSeen ? "attacks" : "fires on ghost",
					SnipeName(best), best->GetId(), best->GetPos().x, best->GetPos().z,
					bestSpot.x, bestSpot.z, std::sqrt(bestSq));
			target = best;
		}
		// owner 2026-12-06: prep_range_fraction of the true reach from here
		const bool inRange = pos.SqDistance2D(target->GetPos()) <= SQUARE(ArtyReachTo(circuit, cdef, pos, target->GetPos(), range) * info.prepFraction + 16.f);
		// Slid into a threat's reach (the engine walks a unit closer when 3D
		// range falls short): back to the spot; the second time, give it up.
		const bool drift = !safeAt(pos, -1, true) && safeAt(st.spot, target->GetId(), false);
		if (drift && !st.drifting) {
			++st.drifts;
			circuit->LOG("SNIPE: %s %i slid into a threat's reach on prep %s %i, backs out (%i)",
					cdef->GetDef()->GetName(), unit->GetId(), SnipeName(target), st.target, st.drifts);
		}
		st.drifting = drift;
		const bool move = !inRange || !safeAt(pos, target->GetId(), false);
		issue(target, st.targetGhost, move, target->GetId() * 4 + (st.targetGhost ? 2 : 0) + (move ? 1 : 0));
		return true;
	}

	const bool threatSeen = threat->IsInRadarOrLOS();
	if ((st.stage == 2) && !st.go) {
		// Gather just outside the threat's reach and go in together, when its
		// reach is beyond the snipe spot. O(snipe states).
		const float reach = reachOf(threat->GetCircuitDef());
		// Owner 2026-11-03 20:53Z: double heavy. Every other live or ghost heavy
		// (threats + direct threats) within both weapon ranges of the aimed one:
		// weapon-range half-discs facing the hold point; a share above
		// double_heavy_overlap is double heavy. Shares cached per pair ~10 s.
		// O(known enemies + 480 per new pair).
		const CEnemyUnit* dhWith = nullptr;
		const float dhShare = DoubleHeavyShare(military, enemyMgr, threat,
				(st.spotFor == st.threat) ? st.spot : pos, frame, dhWith);
		const bool doubleHeavy = (dhWith != nullptr) && (dhShare > info.doubleHeavyOverlap);
		if ((dhWith != nullptr) && (st.dhLoggedFor != st.threat)) {
			st.dhLoggedFor = st.threat;
			circuit->LOG("SNIPE: %s %i on %s %i: %s %.2f with %s %i", cdef->GetDef()->GetName(), unit->GetId(),
					SnipeName(threat), st.threat, doubleHeavy ? "double heavy" : "single heavy, overlap",
					dhShare, SnipeName(dhWith), dhWith->GetId());
		}
		// Owner 2026-11-03 21:12Z: a single ghost is fired on by each unit on its
		// own (no gather, no minimum); only double-heavy ghosts gather, hold the
		// Thanatos/Arbiters outside and go in together with a synced volley.
		if ((range * info.snipeFraction >= reach) || !doubleHeavy) {
			st.go = true;  // shoots from outside its reach, or a single heavy: no need to gather
			st.syncWait = false;
		} else if (range < info.closeMinRange) {
			// Test round 8: released to the ordinary controller, these walked into
			// the threat anyway (4 of 4 lost). Hold outside its reach, on the side
			// with the least shared overlap, while a longer-ranged unit is on the
			// same threat; then let go. O(snipe states).
			bool others = false;
			for (const auto& kv : military->GetArtySnipeStates()) {
				const CMilitaryManager::SArtySnipeState& o = kv.second;
				if ((kv.first != unit->GetId()) && (o.threat == st.threat) && (o.stage != 0) && !o.holding
					&& (frame - o.lastCall <= FRAMES_PER_SEC * 10))
				{
					others = true;
					break;
				}
			}
			if (!others) {
				st.holding = false;
				return finish("outranged, no longer-ranged artillery on it");
			}
			const float holdRadius = reach + info.holdMargin;
			if (!st.holding || (st.spotFor != st.threat)) {
				st.holding = true;
				st.spotFor = st.threat;
				findSpot(threat->GetPos(), holdRadius, -1, false, st.spot, rangeOf(threat, holdRadius));
				st.orderKey = -1;
				circuit->LOG("SNIPE: %s %i outranged by %s %i, holds at (%.0f, %.0f) while longer-ranged artillery snipes it",
						cdef->GetDef()->GetName(), unit->GetId(), SnipeName(threat), st.threat, st.spot.x, st.spot.z);
			}
			if ((pos.SqDistance2D(st.spot) > SQUARE(100.f)) && ((st.orderKey != -7 - st.threat) || (frame >= st.orderUntil))) {
				st.orderKey = -7 - st.threat;
				st.orderUntil = frame + FRAMES_PER_SEC * 8;
				if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
				TRY_UNIT(circuit, unit,
					unit->CmdMoveTo(st.spot, 0, frame + FRAMES_PER_SEC * 12);
				)
			}
			return true;
		} else {
			// Owner 2026-11-19 (Stronghold, AI 10): the gather step is gone. Boreas
			// stood at hold points 1500-1800 from an Eviscerator (own range 1300) for
			// 10-195 s each, waiting for a settled quorum; one that arrived 8 s after
			// its group left waited 195 s for a new group of 3. Now: stage 0 starts a
			// double heavy only with 3 launchers in the area (see ArtySnipeStep stage
			// 0), every one of them is ordered in at once (no hold point), and the
			// synced volley below fires them together. A launcher that joins later
			// (recruited, or triggering itself) goes in at once and, while the group
			// still holds fire, syncs with its volley; after the release it fires
			// on arrival. O(snipe states) per call while not yet going.
			const bool fresh = (st.spotFor != st.threat);
			if (fresh) {
				// The firing spot, once: the least-overlap side (as at the old go-in).
				st.spotFor = st.threat;
				const float snipeR2 = range * info.snipeFraction;
				st.hasSnipeSpot = findSpot(threat->GetPos(), snipeR2, threat->GetId(), false, st.snipeSpot,
						rangeOf(threat, snipeR2));
			}
			// Owner 2026-11-04 15:23Z recruitment, every 0.5 s by a unit that
			// triggered itself: free launchers within recruit_radius of it or of the
			// threat join (and go in on their next call).
			if (!st.recruited && (frame >= st.recruitScan)) {
				st.recruitScan = frame + FRAMES_PER_SEC / 2;
				int squad = 0;
				const int n = RecruitArtillery(circuit, {pos}, st.threat, st.direct, false, -1, frame, squad);
				if (n > 0) {
					circuit->LOG("SNIPE: %s %i recruits %i within %.0f for %s %i (squad %i)", cdef->GetDef()->GetName(),
							unit->GetId(), n, info.recruitRadius, SnipeName(threat), st.threat, squad);
				}
			}
			int members = 0, going = 0;
			int syncGo = -1;  // goFrame of the group still walking in with fire held
			for (const auto& kv : military->GetArtySnipeStates()) {
				const CMilitaryManager::SArtySnipeState& o = kv.second;
				if ((o.threat != st.threat) || (o.stage == 0) || (frame - o.lastCall > FRAMES_PER_SEC * 10)) continue;
				++members;
				if ((o.stage >= 2) && o.go) {
					++going;
					if ((o.stage == 2) && o.syncWait) syncGo = std::max(syncGo, o.goFrame);
				}
			}
			// Owner 2026-11-23: allied BARb launchers on it (and, for the first in,
			// free allied ones in the area, which start themselves) count too.
			const SAllySnipeCount ally = AllySnipeCount(circuit, st.threat, {pos}, info.recruitRadius, frame);
			members += ally.onIt;
			going += ally.going;
			syncGo = std::max(syncGo, ally.syncGo);
			const int doubleMin = 3;
			if ((going == 0) && (members + ally.freeNear < doubleMin)) {
				// Recruits not yet called count as members; fewer than 3 left (deaths,
				// spam retreat): the threat is given up for repeat_seconds.
				return finish("double heavy, fewer than 3 in the area");
			}
			if (going == 0) {
				// First in: every free launcher in the area joins this volley group.
				int squad = 0;
				const int n = RecruitArtillery(circuit, {pos}, st.threat, st.direct, true, frame, frame, squad);
				if (n > 0) {
					circuit->LOG("SNIPE: %s %i recruits %i within %.0f for %s %i (squad %i)", cdef->GetDef()->GetName(),
							unit->GetId(), n, info.recruitRadius, SnipeName(threat), st.threat, squad);
				}
			}
			st.go = true;
			st.goFrame = (syncGo >= 0) ? syncGo : frame;  // a late one joins the waiting group's volley
			// Owner 2026-11-30 (Project SD-129, 2 Pulsars): every launcher on an outranging
			// double heavy waits for its wave at the hold ring outside the threat's reach;
			// "fires on arrival" sent 14 Ambassadors/Negotiators in one by one, all lost.
			// A late one still joins a fight under way at the ring (see the wave below).
			st.syncWait = true;
			st.atSpot = false;
			st.holdSince = -1;
			st.hitFrame = -1;
			st.lastHp = -1.f;  // headless 11-19: a stale health from minutes ago read as "hit" and released a lone volley at once
			st.stageFrame = frame;
			st.volleys = 0;
			st.orderKey = -1;
			circuit->LOG("SNIPE: %s %i goes in on %s %i: %i on it, %i going%s (double heavy)", cdef->GetDef()->GetName(),
					unit->GetId(), SnipeName(threat), st.threat, members, going,
					(going == 0) ? ", first" : ((syncGo >= 0) ? ", joins the wave" : ", starts a new wave"));
		}
	}
	if (st.stage == 2) {
		// A seen direct threat (Pulsar, Bulwark, Bastion) is attacked until dead
		// (visible_max_volleys 0); "gone" ends it.
		const bool untilDead = st.direct && threatSeen;
		if (untilDead && (info.visibleMaxVolleys > 0) && (st.volleys >= info.visibleMaxVolleys)) {
			stop();
			return finish("volley cap on a seen porc");
		}
		if (!untilDead && (st.volleys >= info.volleys)) {
			stop();
			st.stage = 3;
			st.stageFrame = frame;
			circuit->LOG("SNIPE: %s %i fired %i volleys at %s %i (%s), checks it",
					cdef->GetDef()->GetName(), unit->GetId(), st.volleys, SnipeName(threat), st.threat,
					threatSeen ? "visible" : "ghost");
			return true;
		}
		// 2026-11-30: a launcher waiting for its wave is timed from its arrival at
		// the hold ring (stage_max_seconds there), and walking to it at most 4x that;
		// SD-129 launchers called from 3,000-7,800 away gave up after 60 s of walking.
		if (st.syncWait ? ((st.holdSince >= 0) ? (frame - st.holdSince > info.stageFrames)
		                                       : (frame - st.stageFrame > info.stageFrames * 4))
		                : (frame - std::max(st.stageFrame, st.lastVolley) > info.stageFrames))
		{
			return finish(st.syncWait ? "no wave in time, gives up" : "no volley, gives up");
		}
		const float snipeRange = range * info.snipeFraction;
		if (st.orderKey != -2 - st.threat) {
			// Firing spot once per stage: the checked one from gathering, else
			// outside other threats if possible.
			if (st.hasSnipeSpot) st.spot = st.snipeSpot;
			else findSpot(threat->GetPos(), snipeRange, threat->GetId(), false, st.spot, rangeOf(threat, snipeRange));
		}
		const bool move = pos.SqDistance2D(threat->GetPos()) > SQUARE(snipeRange + 16.f);
		if (st.syncWait) {
			// Owner 2026-11-03 21:04Z: the gathered group walks in with fire held and
			// opens fire in one frame, so the shells land together.
			// Owner 2026-11-30 (Project SD-129 ~28:00, two Pulsars 64 apart, reach 1400
			// against 1300-1310): the first launcher counted only itself and released a
			// 1-unit "volley"; every later one then saw that release and walked in alone
			// from 1,300-7,800 away, so 14+ were lost one by one and no volley landed.
			// Waves now: a launcher waits with fire held at the hold ring (outside the
			// threat's reach + threat_margin, and sync_hold_band outside its own range),
			// backing out if it stands inside the threat's weapon range. A wave fires
			// when sync_wave_min (at most the whole group, at least 3) are at the ring
			// and nobody else is within sync_wave_band of it, or with 3+ at the ring
			// after sync_wave_wait_seconds or a hit. Only launchers at the ring fire;
			// the rest form the next wave. At the ring a launcher also joins a fight
			// under way (sync_join_engaged released launchers within range of it).
			// Fewer than 3 on the threat for sync_wave_wait_seconds: given up.
			// O(own snipe states + allied launchers) per waiting unit per call.
			// Height-aware reaches (SD-129: the Pulsar on higher ground killed launchers at
			// 1,310-1,390 and they only fired from ~1,050): the threat's reach down to this
			// unit and this unit's reach up to it, never below the flat ranges' ring.
			const AIFloat3& tpos = threat->GetPos();
			CBattleAnalysis* battle = circuit->GetBattle();
			const float flatThreat = rangeOf(threat, range);
			const float hillThreat = (battle != nullptr) ? battle->EffectiveRange(threat->GetCircuitDef(), tpos, pos) : 0.f;
			const float threatRange = std::max(flatThreat, hillThreat);
			const float ownReach = (battle != nullptr) ? battle->EffectiveRange(cdef, pos, tpos) : 0.f;
			const float holdR = std::max((ownReach > 0.f) ? std::max(range, ownReach) + info.syncHoldBand : range + info.syncHoldBand,
					threatRange + info.threatMargin);
			const float sqThreat = pos.SqDistance2D(tpos);
			const bool nearHold = sqThreat <= SQUARE(holdR + 50.f);
			const bool inside = sqThreat < SQUARE(threatRange + 50.f);
			st.atSpot = nearHold;
			if (!nearHold) {
				st.holdSince = -1;
			} else if (st.holdSince < 0) {
				st.holdSince = frame;
			}
			const float hp = unit->GetHealthPercent();
			if ((st.lastHp >= 0.f) && (hp < st.lastHp - 0.001f)) st.hitFrame = frame;
			st.lastHp = hp;
			const float sqClose = SQUARE(holdR + info.syncWaveBand);
			const float sqEngaged = SQUARE(range + 100.f);
			int atHold = 0, nClose = 0, nFar = 0, engaged = 0;
			int firstHold = std::numeric_limits<int>::max();
			bool hit = false;
			auto tally = [&](float sqD, bool going, bool wait, int goF, bool at, int holdS, int hitF) {
				if (going && !wait) {  // released earlier: fighting if within range of it
					if (sqD <= sqEngaged) ++engaged;
					return;
				}
				if (wait && (std::abs(goF - st.goFrame) > FRAMES_PER_SEC * 10)) return;  // another wave
				if (wait && at) {
					++atHold;
					if (holdS >= 0) firstHold = std::min(firstHold, holdS);
					hit = hit || (hitF >= goF);
				} else if (sqD <= sqClose) {
					++nClose;  // walking in (or recruited, not yet going): this wave waits for it
				} else {
					++nFar;    // next wave
				}
			};
			tally(sqThreat, true, true, st.goFrame, nearHold, st.holdSince, st.hitFrame);
			for (const auto& kv : military->GetArtySnipeStates()) {
				const CMilitaryManager::SArtySnipeState& o = kv.second;
				if ((kv.first == unit->GetId()) || (o.threat != st.threat) || (o.stage < 2)
					|| (frame - o.lastCall > FRAMES_PER_SEC * 10)) continue;
				CCircuitUnit* u = circuit->GetTeamUnit(kv.first);
				if ((u == nullptr) || u->IsDead()) continue;
				tally(u->GetPos(frame).SqDistance2D(tpos), o.go || (o.stage > 2), o.syncWait && (o.stage == 2), o.goFrame, o.atSpot, o.holdSince, o.hitFrame);  // stage 3-4: still firing on it
			}
			// Owner 2026-11-23: allied BARb launchers on this threat count the same way.
			if (allyListed) {
				AllySnipePublish(circuit, unit, st, pos, frame);
				const int me = circuit->GetTeamId();
				CAllyTeam* allyTeam = circuit->GetAllyTeam();
				for (const auto& kv : allyTeam->GetAllySnipes()) {
					const CAllyTeam::SAllySnipe& a = kv.second;
					if ((a.team == me) || (a.threat != st.threat) || (a.stage < 2)
						|| (frame - a.lastCall > FRAMES_PER_SEC * 10) || (allyTeam->GetFriendlyUnit(kv.first) == nullptr)) continue;
					tally(AIFloat3(a.x, 0.f, a.z).SqDistance2D(tpos), a.go || (a.stage > 2), a.syncWait && (a.stage == 2), a.goFrame, a.atSpot, a.holdSince, a.hitFrame);
				}
			}
			int allyReleaseFrame = -1;
			{
				const auto& rel = circuit->GetAllyTeam()->GetAllySnipeReleases();
				auto rit = rel.find(st.threat);
				if ((rit != rel.end()) && (rit->second.first >= st.goFrame)
					&& (std::abs(rit->second.second - st.goFrame) <= FRAMES_PER_SEC * 10)) allyReleaseFrame = rit->second.first;
			}
			if ((allyReleaseFrame >= 0) && (!nearHold || (frame - allyReleaseFrame > FRAMES_PER_SEC * 2))) {
				// Its wave fired without it (not at the ring then): it waits for the next one,
				// or joins the fight under way below; it never walks in alone on an old release.
				st.goFrame = allyReleaseFrame + 1;
				allyReleaseFrame = -1;
			}
			const int total = atHold + nClose + nFar;
			const int need = std::max(3, std::min(info.syncWaveMin, total));
			const bool waited = nearHold && (firstHold != std::numeric_limits<int>::max())
					&& (frame - firstHold >= info.syncWaveWaitFrames);
			const char* why = nullptr;
			if (nearHold) {
				if (allyReleaseFrame >= 0) why = " (an ally released)";
				else if ((info.syncJoinEngaged > 0) && (engaged >= info.syncJoinEngaged)) why = " (joins the fight under way)";
				else if ((atHold >= need) && (nClose == 0)) why = "";
				else if ((atHold >= 3) && hit) why = " (one was hit)";
				else if ((atHold >= 3) && waited) why = " (wave wait)";
			}
			if ((why == nullptr) && waited && (total < 3) && (engaged == 0)) {
				stop();
				return finish("double heavy, fewer than 3 for a wave");
			}
			if (why == nullptr) {
				if (!st.fireHeld) {
					st.fireHeld = true;
					unit->TrySetFireState(CCircuitDef::FireType::HOLD);
				}
				// Walk to (or back out to) the hold ring on the line from the threat; stop there.
				const bool moveOut = !nearHold || inside;
				const int key = moveOut ? (inside ? (-10 - st.threat) : (-8 - st.threat)) : (-9 - st.threat);
				if ((st.orderKey != key) || (moveOut && (frame >= st.orderUntil))) {
					st.orderKey = key;
					st.orderUntil = frame + FRAMES_PER_SEC * 8;
					AIFloat3 hold = pos;
					if (moveOut) {
						AIFloat3 dir = pos - tpos;
						dir.y = 0.f;
						if (dir.Length2D() > 1.f) {
							dir.Normalize2D();
							hold = AIFloat3(tpos.x + dir.x * (holdR - 25.f), 0.f, tpos.z + dir.z * (holdR - 25.f));
							CTerrainManager::CorrectPosition(hold);
						}
					}
					if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->StateWait();
					TRY_UNIT(circuit, unit,
						if (moveOut) unit->CmdMoveTo(hold, 0, frame + FRAMES_PER_SEC * 12);
						else unit->CmdStop();
					)
				}
				return true;
			}
			// Release: every launcher of this wave at the ring fires in this frame.
			circuit->LOG("SNIPE: %s %i synced volley on %s %i: %i at the ring, %i walking in, %i farther, %i fighting%s",
					cdef->GetDef()->GetName(), unit->GetId(), SnipeName(threat), st.threat, atHold, nClose, nFar, engaged, why);
			const int goGroup = st.goFrame;
			circuit->GetAllyTeam()->GetAllySnipeReleases()[st.threat] = {frame, goGroup};
			// Ids first: GetArtySnipeState may prune the map being iterated.
			std::vector<int> members;
			for (const auto& kv : military->GetArtySnipeStates()) {
				const CMilitaryManager::SArtySnipeState& o = kv.second;
				if ((o.threat != st.threat) || (o.stage != 2) || !o.syncWait || (frame - o.lastCall > FRAMES_PER_SEC * 10)
					|| (std::abs(o.goFrame - goGroup) > FRAMES_PER_SEC * 10) || (kv.first == unit->GetId())) continue;
				members.push_back(kv.first);
			}
			for (const int id : members) {
				CCircuitUnit* u = circuit->GetTeamUnit(id);
				if (u == nullptr) continue;
				CMilitaryManager::SArtySnipeState& os = military->GetArtySnipeState(id, frame);
				if (!os.atSpot) {
					os.goFrame = frame + 1;  // not at the ring: the next wave
					continue;
				}
				os.syncWait = false;
				os.stageFrame = frame;
				os.orderKey = -2 - st.threat;
				os.orderUntil = frame + FRAMES_PER_SEC * 8;
				if (os.fireHeld) {
					os.fireHeld = false;
					u->TrySetFireState(u->GetCircuitDef()->GetFireState());
				}
				const int timeout = frame + FRAMES_PER_SEC * 12;
				if (u->GetTravelAct() != nullptr) u->GetTravelAct()->StateWait();
				TRY_UNIT(circuit, u,
					const short opts = UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY;  // owner 2026-11-24: attack only
					if (threatSeen && (threat->GetUnit() != nullptr)) {
						u->GetUnit()->Attack(threat->GetUnit(), opts, timeout);
					} else {
						u->CmdAttackGround(threat->GetPos(), opts, timeout);
					}
				)
			}
			st.syncWait = false;
			st.stageFrame = frame;
			st.orderKey = -1;
			if (st.fireHeld) {
				st.fireHeld = false;
				unit->TrySetFireState(cdef->GetFireState());
			}
			if (allyListed) AllySnipePublish(circuit, unit, st, pos, frame);  // allies see the release at once
		}
		issue(threat, !threatSeen, false, -2 - st.threat);  // owner 2026-11-24: one attack command, engine walks to max range
		return true;
	}
	if (st.stage == 3) {
		if ((frame - std::max(st.stageFrame, st.lastVolley) < info.confirmFrames) && !threatSeen) {
			return true;  // shells still landing
		}
		if (!threatSeen) {
			GhostDoneSet(st, threat);  // not again while it stays a ghost
			return finish("not seen alive after the volleys");
		}
		circuit->LOG("SNIPE: %s %i sees %s %i live, attacks it until dead", cdef->GetDef()->GetName(), unit->GetId(),
				SnipeName(threat), st.threat);
		st.stage = 4;
		st.volleys = 0;
		st.targetGhost = false;
		st.stageFrame = frame;
		st.orderKey = -1;
	}
	if (st.stage == 4) {
		// Owner 02:06Z: live (radar or LOS now) after the ghost volleys: attacked
		// until dead ("gone" ends it). Back to a ghost: `volleys` more, then done
		// and not again while it stays a ghost.
		if (!threatSeen && !st.targetGhost) {
			st.targetGhost = true;
			st.volleys = 0;
			circuit->LOG("SNIPE: %s %i lost %s %i to a ghost again, fires %i more", cdef->GetDef()->GetName(),
					unit->GetId(), SnipeName(threat), st.threat, info.volleys);
		} else if (threatSeen && st.targetGhost) {
			st.targetGhost = false;  // live again: until dead
		}
		if (st.targetGhost && (st.volleys >= info.volleys)) {
			stop();
			GhostDoneSet(st, threat);
			return finish("ghost volleys fired after it went dark again");
		}
		if (frame - std::max(st.stageFrame, st.lastVolley) > info.stageFrames) {
			return finish("confirm: no volley, gives up");
		}
		const float snipeRange = range * info.snipeFraction;
		// owner 2026-12-06: in range = snipe_range_fraction of the true reach from here
		const float trueSnipe = ArtyReachTo(circuit, cdef, pos, threat->GetPos(), range) * info.snipeFraction;
		const bool move = pos.SqDistance2D(threat->GetPos()) > SQUARE(trueSnipe + 16.f);
		const int key = -3 - st.threat * 2 - (threatSeen ? 0 : 1);  // re-aims at once on live <-> ghost
		if (move && (st.orderKey != key)) {
			if (st.hasSnipeSpot) st.spot = st.snipeSpot;
			else findSpot(threat->GetPos(), snipeRange, threat->GetId(), false, st.spot, rangeOf(threat, snipeRange));
		}
		issue(threat, !threatSeen, false, key);  // owner 2026-11-24: one attack command
		return true;
	}
	return false;
}

bool CArtilleryTask::FireAtGhost(CCircuitUnit* unit, const AIFloat3& pos, int frame)
{
	return GhostFireStep(manager->GetCircuit(), unit, pos, frame, ghostFire[unit->GetId()], ghostSupport);
}

CEnemyInfo* CArtilleryTask::FindTarget(CCircuitUnit* unit, const AIFloat3& pos)
{
	pathTargets.pending = false;
	if (!artyprof::UseField()) {
		artyprof::Scope s(artyprof::FIND_TARGET);
		return FindTargetImpl(unit, pos, false);
	}
	CEnemyInfo* r;
	{
		artyprof::Scope s(artyprof::FIND_TARGET);
		r = FindTargetImpl(unit, pos, true);
	}
	if (artyprof::Verify()) {
		// The old FindTarget on the same inputs: its pick and its full path-target list against the field's pick and
		// BuildPathTargets (built here untimed; the timed build is the one Execute makes when it reaches the query).
		F3Vec built;
		const SPathTargets keep = pathTargets;
		BuildPathTargets(unit, pos, built);
		pathTargets = keep;
		const AIFloat3 keepPos = position;
		const int keepCall = callPick;
		CEnemyInfo* o;
		{
			artyprof::Scope s(artyprof::FIND_TARGET, true);
			o = FindTargetImpl(unit, pos, false);
		}
		artyprof::Compare(artyprof::FIND_TARGET, r == o);
		bool same = (built.size() == enemyPositions.size());
		for (size_t i = 0; same && (i < built.size()); ++i) {
			same = (built[i].x == enemyPositions[i].x) && (built[i].z == enemyPositions[i].z);
		}
		artyprof::Compare(artyprof::PATH_TARGETS, same);
		enemyPositions.clear();
		position = keepPos;
		callPick = keepCall;
	}
	return r;
}

CEnemyInfo* CArtilleryTask::FindTargetImpl(CCircuitUnit* unit, const AIFloat3& pos, bool field)
{
	CCircuitAI* circuit = manager->GetCircuit();
	CThreatMap* threatMap = circuit->GetThreatMap();
	CCircuitDef* cdef = unit->GetCircuitDef();
	const bool notAW = !cdef->HasSurfToWater();
	const int canTargetCat = cdef->GetTargetCategory();
	const int noChaseCat = cdef->GetNoChaseCategory();
	float range = cdef->GetMaxRange();
	// Owner 2026-12-06 ("97-100% weapon range calculations in all ranged and artillery units use the true range"):
	// an enemy is in range by the true (height-aware) reach from here to its ground (ArtyReachTo: uphill shorter,
	// downhill longer), so the nearest-pick bounds open to 1.5 x the flat range and each pick asks inReach. O(1).
	// Owner 2026-12-16: a flat-trajectory gun also needs a clear straight ray from here (CBattleAnalysis::ShotClearFrom,
	// O(d/8) height reads, only for enemies already inside the true reach); a blocked one is left to the approach.
	CBattleAnalysis* lineBattle = circuit->GetBattle();
	const bool flatGun = (lineBattle != nullptr) && !cdef->IsAbleToFly() && lineBattle->IsFlatShot(cdef);
	auto inReach = [&](const CEnemyInfo* e, float sq) {
		if (!((sq <= SQUARE(range * 1.5f)) && (sq <= SQUARE(ArtyReachTo(circuit, cdef, pos, e->GetPos(), range))))) return false;
		if (!flatGun) return true;
		CCircuitDef* edef = e->GetCircuitDef();
		return lineBattle->ShotClearFrom(cdef, pos, e->GetPos(), (edef != nullptr) ? edef->GetHeight() * 0.5f : 16.f);
	};
	float minSqDist = SQUARE(range * 1.5f);

	enemyPositions.clear();
	threatMap->SetThreatType(unit);
	// 2026-11-06 Task C: Ambassador/Negotiator/Boreas use the real reach of known
	// armed enemies, not the padded threat map (which parked them idle at ~110%).
	bool isPosSafe = IsSlowMissileLauncher(cdef->GetDef()->GetName())
			? !ArtyUnsafeHere(circuit, unit, pos, circuit->GetLastFrame())
			: ((threatMap->GetThreatAt(pos) <= THREAT_MIN) || cdef->IsPlane());

	const CCircuitAI::EnemyInfos& enemies = circuit->GetEnemyInfos();
	if (field) {
		pathTargets.pending = true;
		pathTargets.safe = isPosSafe;
		pathTargets.pass1 = false;
		pathTargets.called.clear();
		pathTargets.nearIds.clear();
		pathTargets.nearPush.clear();
	}
	auto pushPos = [&](int pass, CEnemyInfo* enemy) {
		if (field) {
			pathTargets.nearPush.push_back({pass, enemy->GetId(), enemy->GetPos()});
		} else {
			enemyPositions.push_back(enemy->GetPos());
		}
	};
	if (isPosSafe) {
		// Ð¢Ñ€ÑƒÐ±ÐºÐ° 15, Ð¿Ñ€Ð¸Ñ†ÐµÐ» 120, Ð±Ð°Ñ†, Ð±Ð°Ñ† â€¦Ð¸ Ð¼Ð¸Ð¼Ð¾!
		float maxThreat = .0f;
		CEnemyInfo* bestTarget = nullptr;
		CEnemyInfo* mediumTarget = nullptr;
		CEnemyInfo* worstTarget = nullptr;
		// Owner 2026-11-01: a stationary or slow enemy commander in range is shot
		// before any structure (see SArtyCommInfo). Same O(enemies) loop.
		const CMilitaryManager::SArtyCommInfo& artyComm = circuit->GetMilitaryManager()->GetArtyCommInfo();
		const bool commTargets = artyComm.isEnabled && (artyComm.defs.count(cdef->GetId()) > 0);
		CEnemyInfo* commTarget = nullptr;
		float commSqDist = SQUARE(range * 1.5f);
		// Then a heavy unit (Fatboy, Tzar, ...) moving at most a fraction of its
		// own top speed, still ahead of every structure.
		CEnemyInfo* heavyTarget = nullptr;
		float heavySqDist = SQUARE(range * 1.5f);
		// Owner 2026-11-24: Pulsar, Bulwark, Bastion ("porc_first") in range come
		// between the commanders and the heavy units, nearest first.
		CEnemyInfo* porcTarget = nullptr;
		float porcSqDist = SQUARE(range * 1.5f);
		// Owner 2026-11-24 23:38Z: "join me in attacking this target". A threat an
		// Ambassador/Negotiator/Boreas of the ally team is sniping (stage 2+, within
		// 10 s) from within call_radius of this unit, in range: after the commanders,
		// before everything else, nearest first. O(registry) once, then a set lookup.
		callPick = -1;
		CEnemyInfo* callTarget = nullptr;
		float callSqDist = SQUARE(range * 1.5f);
		std::vector<int> called;
		{
			const int cframe = circuit->GetLastFrame();
			const CMilitaryManager::SArtySnipeInfo& ci = circuit->GetMilitaryManager()->GetArtySnipeInfo();
			for (const auto& kv : circuit->GetAllyTeam()->GetAllySnipes()) {
				const CAllyTeam::SAllySnipe& a = kv.second;
				if ((kv.first == unit->GetId()) || (a.stage < 2) || (a.threat < 0) || (cframe - a.lastCall > FRAMES_PER_SEC * 10)) continue;
				const float cr = a.first ? ci.callFirstRadius : ci.callRadius;  // owner 2026-11-30: 750 first, 400 joined
				if (SQUARE(a.x - pos.x) + SQUARE(a.z - pos.z) > SQUARE(cr)) continue;
				if (std::find(called.begin(), called.end(), a.threat) == called.end()) called.push_back(a.threat);
			}
		}
		// Owner 2026-11-03 21:36Z: for the artillery_snipe units of at least
		// close_in_min_range (Boreas, Negotiator, Ambassador) ghost images of
		// structures are targets too, in the same order as everything else; each
		// gets `volleys` blind volleys (counted in ArtySnipeStep), then waits for
		// a fresh LOS sighting. Same O(enemies) loop.
		CMilitaryManager* military = circuit->GetMilitaryManager();
		const CMilitaryManager::SArtySnipeInfo& snipeInfo = military->GetArtySnipeInfo();
		// 2026-11-07: Arbiter too (IsGhostPickLauncher), same 3/1 volley rule.
		CMilitaryManager::SArtySnipeState* ghostSt = ArtyGhostPicker(snipeInfo, cdef)
				? &military->GetArtySnipeState(unit->GetId(), circuit->GetLastFrame()) : nullptr;
		if (field) {
			pathTargets.called = called;
			ArtyFieldNow(circuit).Near(pos.x, pos.z, range * 1.5f, CArtyField::ALL, pathTargets.nearIds);
			// The old pass 0 erased the ghost ledgers of every enemy in radar or LOS, map-wide. The ledgers are keyed on
			// the dark period (GhostDoneHas, GhostCountRef), so that erase only pruned; the scan below still erases
			// the ones it visits and GhostPrune drops the rest every 10 s.
			if (ghostSt != nullptr) GhostPrune(circuit, *ghostSt, circuit->GetLastFrame());
		}
		// 2026-11-07 (@Barscrewl): known (LOS / radar) targets first; ghosts only in a
		// second pass when no known target is in range (Arbiter, Vanguard: a ghost
		// never beats a known target by builder role or power). O(2 x enemies).
		for (int pass = 0; pass < 2; ++pass) {
		if ((pass == 1) && ((ghostSt == nullptr) || (bestTarget != nullptr) || (commTarget != nullptr)
			|| (porcTarget != nullptr) || (heavyTarget != nullptr) || (mediumTarget != nullptr) || (worstTarget != nullptr)
			|| (callTarget != nullptr))) break;
		if (field && (pass == 1)) pathTargets.pass1 = true;
		auto visit = [&](CEnemyInfo* enemy) {
				if ((pass == 0) && (ghostSt != nullptr) && enemy->IsInRadarOrLOS()) {
					GhostSeen(*ghostSt, enemy->GetId());  // a fresh sighting (radar or LOS) resets its blind volleys
				}
				const bool ghost = !enemy->IsInRadarOrLOS();
				if (ghost != (pass == 1)) return;
				if (enemy->IsHidden()
	                || (enemy->IsInRadarOrLOS() && !MissileTargetAllowed(cdef, enemy))
					|| (ghost && ((ghostSt == nullptr) || (enemy->GetCircuitDef() == nullptr) || enemy->GetCircuitDef()->IsMobile()
						|| enemy->GetData()->IsDying() || enemy->GetData()->IsDead()
						|| GhostDoneHas(*ghostSt, enemy->GetData())))
					|| (notAW && (enemy->GetPos().y < -SQUARE_SIZE * 5)))
				{
					return;
				}
	
				CCircuitDef* edef = enemy->GetCircuitDef();
				if (!ghost && !called.empty() && (edef != nullptr) && ((edef->GetCategory() & canTargetCat) != 0)
					&& !(commTargets && edef->IsRoleComm())
					&& (std::find(called.begin(), called.end(), enemy->GetId()) != called.end()))
				{
					const float sqDist = pos.SqDistance2D(enemy->GetPos());
					if ((sqDist < callSqDist) && inReach(enemy, sqDist)) {
						callTarget = enemy;
						callSqDist = sqDist;
					}
					return;
				}
				if (commTargets && (edef != nullptr) && edef->IsRoleComm()
					&& ((edef->GetCategory() & canTargetCat) != 0)
					&& (enemy->GetVel().SqLength2D() <= artyComm.maxSqSpeed))
				{
					const float sqDist = pos.SqDistance2D(enemy->GetPos());
					if ((sqDist < commSqDist) && inReach(enemy, sqDist)) {
						commTarget = enemy;
						commSqDist = sqDist;
					}
					return;
				}
				if (commTargets && (edef != nullptr) && ((edef->GetCategory() & canTargetCat) != 0)
					&& (artyComm.porcFirstDefs.count(edef->GetId()) > 0) && !enemy->GetData()->IsBeingBuilt()
					&& !(ghost && GhostGone(circuit, enemy->GetId())))
				{
					const float sqDist = pos.SqDistance2D(enemy->GetPos());
					if ((sqDist < porcSqDist) && inReach(enemy, sqDist)) {
						porcTarget = enemy;
						porcSqDist = sqDist;
					}
					return;
				}
				if (commTargets && (edef != nullptr) && ((edef->GetCategory() & canTargetCat) != 0)) {
					auto it = artyComm.heavyMaxSqSpeed.find(edef->GetId());
					if ((it != artyComm.heavyMaxSqSpeed.end()) && (enemy->GetVel().SqLength2D() <= it->second)) {
						const float sqDist = pos.SqDistance2D(enemy->GetPos());
						if ((sqDist < heavySqDist) && inReach(enemy, sqDist)) {
							heavyTarget = enemy;
							heavySqDist = sqDist;
						}
						return;
					}
				}
				// Owner 2026-11-07 (priority_min_tech, Thanatos/Vanguard): an identified
				// T2/T3 mobile in radar or LOS joins the structures in the same pick
				// (siege hulls included); T1 mobiles stay engine auto-fire only.
				const bool prioMobile = (edef != nullptr) && edef->IsMobile() && !ghost && cdef->IsPriorityTarget(edef);
				if ((edef == nullptr) || (edef->IsMobile() && !prioMobile) || (edef->IsAttrSiege() && !prioMobile)
					|| circuit->GetCircuitDef(edef->GetId())->IsIgnore())
				{
					return;
				}
				int targetCat = edef->GetCategory();
				if ((targetCat & canTargetCat) == 0) {
					return;
				}
	
				const float sqDist = pos.SqDistance2D(enemy->GetPos());
				const bool nearer = (sqDist < minSqDist) && inReach(enemy, sqDist);
				if (nearer && ghost && GhostGone(circuit, enemy->GetId())) {
					return;  // owner 16:57Z: its wreck (or empty spot) is seen: no salvo
				}
				if (nearer) {
					if (edef->IsEnemyRoleAny(CCircuitDef::RoleMask::BUILDER)) {
						bestTarget = enemy;
						minSqDist = sqDist;
						maxThreat = std::numeric_limits<float>::max();
					} else if (edef->GetPower() > maxThreat) {
						bestTarget = enemy;
						minSqDist = sqDist;
						maxThreat = edef->GetPower();
					} else if (bestTarget == nullptr) {
						if ((targetCat & noChaseCat) == 0) {
							mediumTarget = enemy;
						} else if (mediumTarget == nullptr) {
							worstTarget = enemy;
						}
					}
					return;
				}
	
				if ((targetCat & noChaseCat) != 0) {
					return;
				}
	//			if (sqDist < SQUARE(2000.f)) {  // maxSqDist
					pushPos(pass, enemy);
	//			}
		};
		if (field) {
			// artyfield: only the enemies within 1.5 x range (+ staleness pad), id order like the old loop; the far
			// ones can only be path targets, left to BuildPathTargets.
			for (int id : pathTargets.nearIds) {
				CEnemyInfo* enemy = circuit->GetEnemyInfo(id);
				if (enemy != nullptr) visit(enemy);
			}
		} else {
			for (auto& kv : enemies) visit(kv.second);
		}
		}  // pass
		if (commTarget != nullptr) {
			bestTarget = commTarget;
		} else if (callTarget != nullptr) {
			bestTarget = callTarget;
			callPick = callTarget->GetId();
			if (unit->GetTask() == this) {
				CMilitaryManager::SArtySnipeState& cs = circuit->GetMilitaryManager()->GetArtySnipeState(unit->GetId(), circuit->GetLastFrame());
				if (cs.callLogged != callPick) {
					cs.callLogged = callPick;
					circuit->LOG("CALL: %s %i joins the call on %s %i, %.0f away", cdef->GetDef()->GetName(), unit->GetId(),
							(callTarget->GetCircuitDef() != nullptr) ? callTarget->GetCircuitDef()->GetDef()->GetName() : "?",
							callPick, std::sqrt(callSqDist));
				}
			}
		} else if (porcTarget != nullptr) {
			bestTarget = porcTarget;
		} else if (heavyTarget != nullptr) {
			bestTarget = heavyTarget;
		} else if (bestTarget == nullptr) {
			bestTarget = (mediumTarget != nullptr) ? mediumTarget : worstTarget;
		}
		if (bestTarget != nullptr) {
			position = bestTarget->GetPos();
			return bestTarget;
		}
	} else if (!field) {  // artyfield: the field leaves this whole list to BuildPathTargets
		// Avoid closest units and choose safe position
		for (auto& kv : enemies) {
			CEnemyInfo* enemy = kv.second;
			if (enemy->IsHidden()
                || (enemy->IsInRadarOrLOS() && !MissileTargetAllowed(cdef, enemy))
				|| !enemy->IsInRadarOrLOS()
				|| (notAW && (enemy->GetPos().y < -SQUARE_SIZE * 5)))
			{
				continue;
			}

			CCircuitDef* edef = enemy->GetCircuitDef();
			if ((edef == nullptr) || edef->IsMobile()
				|| circuit->GetCircuitDef(edef->GetId())->IsIgnore())
			{
				continue;
			}
			int targetCat = edef->GetCategory();
			if (((targetCat & canTargetCat) == 0)
				|| ((targetCat & noChaseCat) != 0))
			{
				continue;
			}

			const float sqDist = pos.SqDistance2D(enemy->GetPos());
			if (inReach(enemy, sqDist)) {
				continue;
			}

//			if (sqDist < SQUARE(2000.f)) {  // maxSqDist
				enemyPositions.push_back(enemy->GetPos());
//			}
		}
	}

	if (enemyPositions.empty()) {
		return nullptr;
	}

	return nullptr;
	// Return: <target>, startPos=pos, enemyPositions
}

/*
 * Owner 2026-12-19 (artyfield): the rest of FindTarget's path-target list, built only when Execute reaches the path
 * query. An enemy FindTarget did not judge is farther than 1.5 x range (the near window holds every enemy that can
 * be within it now), so it is in no one's reach and can only be pushed: the rules below are FindTarget's, read for
 * an enemy out of reach (each target branch then ends in `continue`, the general one pushes). Candidates are the
 * grid's structures and the identified mobiles of priority defs (IsPriorityTarget), the only mobiles FindTarget
 * pushes. Same order as the old list: pass 0 then pass 1, ascending id in each. Checked by CIRCUIT_ARTY_VERIFY
 * (site path_targets). O(structures + priority mobiles + defs) per path query, not per Execute.
 */
void CArtilleryTask::BuildPathTargets(CCircuitUnit* unit, const AIFloat3& pos, F3Vec& out)
{
	out.clear();
	if (!pathTargets.pending) return;
	pathTargets.pending = false;
	CCircuitAI* circuit = manager->GetCircuit();
	CCircuitDef* cdef = unit->GetCircuitDef();
	const bool notAW = !cdef->HasSurfToWater();
	const int canTargetCat = cdef->GetTargetCategory();
	const int noChaseCat = cdef->GetNoChaseCategory();
	const float range = cdef->GetMaxRange();
	CArtyField& field = ArtyFieldNow(circuit);
	std::vector<int>& ids = FieldIds(artyprof::PATH_TARGETS);
	field.All(CArtyField::STATIC, ids);

	if (!pathTargets.safe) {
		// FindTarget's unsafe branch: known structures out of (true) reach, whole map. Structures only.
		CBattleAnalysis* lineBattle = circuit->GetBattle();
		const bool flatGun = (lineBattle != nullptr) && !cdef->IsAbleToFly() && lineBattle->IsFlatShot(cdef);
		for (int id : ids) {
			CEnemyInfo* enemy = circuit->GetEnemyInfo(id);
			if ((enemy == nullptr) || enemy->IsHidden() || !enemy->IsInRadarOrLOS() || !MissileTargetAllowed(cdef, enemy)
				|| (notAW && (enemy->GetPos().y < -SQUARE_SIZE * 5))) continue;
			CCircuitDef* edef = enemy->GetCircuitDef();
			if ((edef == nullptr) || edef->IsMobile() || circuit->GetCircuitDef(edef->GetId())->IsIgnore()) continue;
			const int targetCat = edef->GetCategory();
			if (((targetCat & canTargetCat) == 0) || ((targetCat & noChaseCat) != 0)) continue;
			const float sq = pos.SqDistance2D(enemy->GetPos());
			bool reach = (sq <= SQUARE(range * 1.5f)) && (sq <= SQUARE(ArtyReachTo(circuit, cdef, pos, enemy->GetPos(), range)));
			if (reach && flatGun) reach = lineBattle->ShotClearFrom(cdef, pos, enemy->GetPos(), edef->GetHeight() * 0.5f);
			if (reach) continue;
			out.push_back(enemy->GetPos());
		}
		return;
	}

	// The far candidates: structures + priority mobiles, minus the ones FindTarget judged.
	field.DefsIf([&](int defId) {
		const CCircuitDef* d = circuit->GetCircuitDefSafe(defId);
		return (d != nullptr) && d->IsMobile() && cdef->IsPriorityTarget(d);
	}, ids);
	std::sort(ids.begin(), ids.end());
	ids.erase(std::unique(ids.begin(), ids.end()), ids.end());
	const std::vector<int>& nearIds = pathTargets.nearIds;
	ids.erase(std::remove_if(ids.begin(), ids.end(), [&nearIds](int id) {
		return std::binary_search(nearIds.begin(), nearIds.end(), id);
	}), ids.end());

	const CMilitaryManager::SArtyCommInfo& artyComm = circuit->GetMilitaryManager()->GetArtyCommInfo();
	const bool commTargets = artyComm.isEnabled && (artyComm.defs.count(cdef->GetId()) > 0);
	CMilitaryManager* military = circuit->GetMilitaryManager();
	CMilitaryManager::SArtySnipeState* ghostSt = ArtyGhostPicker(military->GetArtySnipeInfo(), cdef)
			? &military->GetArtySnipeState(unit->GetId(), circuit->GetLastFrame()) : nullptr;
	const std::vector<int>& called = pathTargets.called;
	// FindTarget's rules for an enemy out of reach in pass `pass`: true when it is pushed.
	auto farPush = [&](CEnemyInfo* enemy, int pass) {
		const bool ghost = !enemy->IsInRadarOrLOS();
		if (ghost != (pass == 1)) return false;
		if (enemy->IsHidden()
			|| (enemy->IsInRadarOrLOS() && !MissileTargetAllowed(cdef, enemy))
			|| (ghost && ((ghostSt == nullptr) || (enemy->GetCircuitDef() == nullptr) || enemy->GetCircuitDef()->IsMobile()
				|| enemy->GetData()->IsDying() || enemy->GetData()->IsDead()
				|| GhostDoneHas(*ghostSt, enemy->GetData())))
			|| (notAW && (enemy->GetPos().y < -SQUARE_SIZE * 5))) return false;
		CCircuitDef* edef = enemy->GetCircuitDef();
		if (!ghost && !called.empty() && (edef != nullptr) && ((edef->GetCategory() & canTargetCat) != 0)
			&& !(commTargets && edef->IsRoleComm())
			&& (std::find(called.begin(), called.end(), enemy->GetId()) != called.end())) return false;
		if (commTargets && (edef != nullptr) && edef->IsRoleComm() && ((edef->GetCategory() & canTargetCat) != 0)
			&& (enemy->GetVel().SqLength2D() <= artyComm.maxSqSpeed)) return false;
		if (commTargets && (edef != nullptr) && ((edef->GetCategory() & canTargetCat) != 0)
			&& (artyComm.porcFirstDefs.count(edef->GetId()) > 0) && !enemy->GetData()->IsBeingBuilt()
			&& !(ghost && GhostGone(circuit, enemy->GetId()))) return false;
		if (commTargets && (edef != nullptr) && ((edef->GetCategory() & canTargetCat) != 0)) {
			auto it = artyComm.heavyMaxSqSpeed.find(edef->GetId());
			if ((it != artyComm.heavyMaxSqSpeed.end()) && (enemy->GetVel().SqLength2D() <= it->second)) return false;
		}
		const bool prioMobile = (edef != nullptr) && edef->IsMobile() && !ghost && cdef->IsPriorityTarget(edef);
		if ((edef == nullptr) || (edef->IsMobile() && !prioMobile) || (edef->IsAttrSiege() && !prioMobile)
			|| circuit->GetCircuitDef(edef->GetId())->IsIgnore()) return false;
		const int targetCat = edef->GetCategory();
		if ((targetCat & canTargetCat) == 0) return false;
		return (targetCat & noChaseCat) == 0;
	};
	std::vector<std::pair<int, AIFloat3>> merged;
	for (int pass = 0; pass < (pathTargets.pass1 ? 2 : 1); ++pass) {
		merged.clear();
		for (const SPathTargets::Push& p : pathTargets.nearPush) {
			if (p.pass == pass) merged.emplace_back(p.id, p.pos);
		}
		for (int id : ids) {
			CEnemyInfo* enemy = circuit->GetEnemyInfo(id);
			if ((enemy != nullptr) && farPush(enemy, pass)) merged.emplace_back(id, enemy->GetPos());
		}
		std::sort(merged.begin(), merged.end(), [](const std::pair<int, AIFloat3>& a, const std::pair<int, AIFloat3>& b) { return a.first < b.first; });
		for (const auto& m : merged) out.push_back(m.second);
	}
}

void CArtilleryTask::ApplyTargetPath(const CQueryPathMulti* query)
{
	const std::shared_ptr<CPathInfo>& pPath = query->GetPathInfo();
	CCircuitUnit* unit = query->GetUnit();

	if (!pPath->posPath.empty()) {
		if (manager->GetCircuit()->GetThreatMap()->GetThreatAt(pPath->posPath.back()) > THREAT_MIN) {
			FallbackSafePos(unit);
		} else {
			position = pPath->posPath.back();
			if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->SetPath(pPath);
		}
	} else {
		FallbackSafePos(unit);
	}
}

void CArtilleryTask::FallbackSafePos(CCircuitUnit* unit)
{
	CCircuitAI* circuit = manager->GetCircuit();
	circuit->GetMilitaryManager()->FillSafePos(unit, urgentPositions);
	if (urgentPositions.empty()) {
		Fallback(unit, false);
		return;
	}

	const AIFloat3& startPos = unit->GetPos(circuit->GetLastFrame());
	const float pathRange = DEFAULT_SLACK * 4;

	CPathFinder* pathfinder = circuit->GetPathfinder();
	std::shared_ptr<IPathQuery> query = pathfinder->CreatePathMultiQuery(
			unit, circuit->GetThreatMap(),
			startPos, pathRange, urgentPositions);
	pathQueries[unit] = query;

	pathfinder->RunQuery(circuit->GetScheduler().get(), query, [this](const IPathQuery* query) {
		this->ApplySafePos(static_cast<const CQueryPathMulti*>(query));
	});
}

void CArtilleryTask::ApplySafePos(const CQueryPathMulti* query)
{
	const std::shared_ptr<CPathInfo>& pPath = query->GetPathInfo();
	CCircuitUnit* unit = query->GetUnit();

	const bool proceed = pPath->path.size() > 2;
	if (proceed) {
		if (unit->GetTravelAct() != nullptr) unit->GetTravelAct()->SetPath(pPath);
	} else {
		Fallback(unit, proceed);
	}
}

void CArtilleryTask::Fallback(CCircuitUnit* unit, bool proceed)
{
	if (proceed) {
		return;
	}

	if ((unit->GetTravelAct() == nullptr) || (unit->GetTravelAct()->GetState() == IAction::State::WAIT)) {
		return;
	}
	unit->GetTravelAct()->StateWait();
	TRY_UNIT(manager->GetCircuit(), unit,
		unit->CmdStop();
	)
}

} // namespace circuit
