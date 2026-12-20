/*
 * ArtilleryTask.h
 *
 *  Created on: Jan 6, 2016
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TASK_FIGHTER_ARTILLERYTASK_H_
#define SRC_CIRCUIT_TASK_FIGHTER_ARTILLERYTASK_H_

#include "task/fighter/FighterTask.h"

#include <unordered_map>

namespace circuit {
class CCircuitAI;
class CCircuitDef;
class CEnemyInfo;

// Owner 2026-11-02: ghost porc fire (SArtyCommInfo::ghostDefs), shared by
// the native artillery task and specialist routes (FRONT squads). Last shot is
// read off the main weapon's reload frame, sampled on every call. True while
// a ghost volley order is issued or in flight (the caller leaves the unit be).
// target: the ghost being fired on. Owner 2026-12-03 (Ascendancy, AI 11 Myrmidons): lastTarget/misses
// count orders on one ghost that produced no shot; approachTarget/approachSince bound a ranged
// hull's walk to its true firing range.
struct SGhostFire { int reload = -1, shot = -1, orderUntil = -1, target = -1, orderFrame = -1; bool counted = false;
	int lastTarget = -1, misses = 0, approachTarget = -1, approachSince = -1, porcLogged = -1; bool lastInReach = false; };
// A ghost the unit could only hit after closing in (beyond its height-adjusted reach from here).
struct SGhostApproach { int id = -1; springai::AIFloat3 pos; };
bool GhostFireStep(CCircuitAI* circuit, CCircuitUnit* unit, const springai::AIFloat3& pos, int frame,
		SGhostFire& track, std::unordered_map<int, bool>& ghostSupport, int volleyLimit = 0, bool allowFire = true, int heavyVolleyLimit = 0,
		SGhostApproach* approach = nullptr);
// The unit leaves this ghost until it is seen again (GhostDone for its dark period).
void GhostFireGiveUp(CCircuitAI* circuit, CCircuitUnit* unit, int enemyId, const char* why);
// Why a ghost image is no target any more ("dead", "seen empty", "wreck"), else nullptr (GhostGoneWhy).
const char* GhostTargetGone(CCircuitAI* circuit, int enemyId);
// Owner 2026-12-04: call allies (ally-team snipe registry) on the porc blocking a firing stand.
void GhostRallyCall(CCircuitAI* circuit, const CCircuitUnit* unit, int threat, const springai::AIFloat3& pos, int frame);
// True (and the ghost given up) once the unit has been closing on enemyId for 30 s.
bool GhostApproachExpired(CCircuitAI* circuit, CCircuitUnit* unit, SGhostFire& track, int enemyId, int frame);
// Owner 2026-12-03: the real 2-D reach of the unit's damaging weapons that can hit edef, from fromY at
// a target at toY (engine TestRange / Cannon GetStaticRange2D, util/WeaponReach.h). 0 = cannot reach.
float GhostReach2D(CCircuitAI* circuit, const CCircuitDef* cdef, const CCircuitDef* edef, float fromY, float toY);

// Owner 2026-11-03: sequenced snipe of outranging artillery structures
// (SArtySnipeInfo). True while it owns the unit; state lives in the military
// manager so a task change keeps the sequence.
bool MissileTargetAllowed(const CCircuitDef* launcher, const CEnemyInfo* enemy);
bool ArtyT1Exempt(const CCircuitDef* launcher, const CEnemyInfo* enemy);
// 2026-11-06: spam retreat (artillery_snipe spam_retreat*): Ambassador, Negotiator and
// Boreas hit by spam (T1/T2 mobiles, unknown attackers) back off; true while retreating.
void ArtySpamRetreatDamaged(CCircuitAI* circuit, CCircuitUnit* unit, CEnemyInfo* attacker);
bool ArtySpamRetreatStep(CCircuitAI* circuit, CCircuitUnit* unit, int frame);
// The FRONT squad range micro target: dropped (logged) when it becomes identified T1.
void ArtyRangeTargetCheck(CCircuitAI* circuit, CCircuitUnit* unit, CEnemyInfo* nearest);
// 2026-11-06 Task C: real weapon reach of known armed enemies (not the padded threat map).
bool ArtyRealUnsafeAt(CCircuitAI* circuit, const springai::AIFloat3& at, float margin = 16.f);
bool ArtyApproach99(CCircuitAI* circuit, CCircuitUnit* unit, int frame, const springai::AIFloat3& pos);
bool ArtySnipeStep(CCircuitAI* circuit, CCircuitUnit* unit, int frame);
// Owner 2026-11-04: true while an artillery snipe sequence owns the unit (route
// tasks hold their orders for it, the squad keeps it).
bool ArtySnipeOwns(CCircuitAI* circuit, const CCircuitUnit* unit);
// Owner 2026-11-04 16:58Z: artillery target lock (native task and route range micro).
CEnemyInfo* ArtyLockGet(CCircuitAI* circuit, CCircuitUnit* unit, int frame, float& dist);
void ArtyLockSet(CCircuitAI* circuit, CCircuitUnit* unit, int frame, CEnemyInfo* e);
bool ArtyLockDrive(CCircuitAI* circuit, CCircuitUnit* unit, int frame, CEnemyInfo* e, float dist);
void ArtyLockHeld(CCircuitAI* circuit, CCircuitUnit* unit, int frame);
bool ArtyRadarDotStep(CCircuitAI* circuit, CCircuitUnit* unit, int frame, const springai::AIFloat3& pos);

class CArtilleryTask final: public IFighterTask {
public:
	CArtilleryTask(ITaskModule* mgr);
	virtual ~CArtilleryTask();

	virtual bool CanAssignTo(CCircuitUnit* unit) const override;
	virtual void AssignTo(CCircuitUnit* unit) override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;
	virtual bool ForgetUnit(CCircuitUnit* unit) override;
	virtual void Stop(bool done) override;

	virtual void Start(CCircuitUnit* unit) override;
	virtual void Update() override;

	virtual void OnUnitIdle(CCircuitUnit* unit) override;
	virtual void OnUnitMoveFailed(CCircuitUnit* unit) override;
	virtual void OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker) override;

private:
	void Execute(CCircuitUnit* unit);
	CEnemyInfo* FindTarget(CCircuitUnit* unit, const springai::AIFloat3& pos);
	CEnemyInfo* FindTargetImpl(CCircuitUnit* unit, const springai::AIFloat3& pos, bool field);
	// Owner 2026-12-19 (artyfield): FindTarget's map-wide list of enemies to walk to (enemyPositions) is used only
	// by the path query in Execute, after every other step declined. The field FindTarget scans only the
	// enemies within 1.5 x range and leaves the rest of that list to BuildPathTargets, run only when the path
	// query is reached: the statics and priority mobiles of the shared enemy grid, judged by the same rules.
	struct SPathTargets {
		struct Push { int pass; int id; springai::AIFloat3 pos; };
		bool pending = false;     // the field FindTarget left the list to BuildPathTargets
		bool safe = true;         // FindTarget's isPosSafe branch (else: known structures out of reach)
		bool pass1 = false;       // its ghost pass ran
		std::vector<int> called;  // the called snipe threats it saw
		std::vector<int> nearIds; // the candidates it judged itself (ascending)
		std::vector<Push> nearPush;
	} pathTargets;
	void BuildPathTargets(CCircuitUnit* unit, const springai::AIFloat3& pos, F3Vec& out);
	void ApplyTargetPath(const CQueryPathMulti* query);
	void FallbackSafePos(CCircuitUnit* unit);
	void ApplySafePos(const CQueryPathMulti* query);
	void Fallback(CCircuitUnit* unit, bool proceed);
	std::unordered_map<int, SGhostFire> ghostFire;  // see GhostFireStep
	int callPick = -1;  // owner 2026-11-24 23:38Z: FindTarget's last pick was a called snipe threat (enemy id)
	// Unit def id -> radar/jammer/shield structure (owner: counts as porc).
	std::unordered_map<int, bool> ghostSupport;
	bool FireAtGhost(CCircuitUnit* unit, const springai::AIFloat3& pos, int frame);
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_FIGHTER_ARTILLERYTASK_H_
