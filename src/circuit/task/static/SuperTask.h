/*
 * SuperTask.h
 *
 *  Created on: Aug 12, 2016
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TASK_STATIC_SUPERTASK_H_
#define SRC_CIRCUIT_TASK_STATIC_SUPERTASK_H_

#include "task/fighter/FighterTask.h"
#include "task/static/DebugStrike.h"
#include "task/static/TierTargeting.h"
#include "unit/CollisionVolumes.h"
#include "unit/CoreUnit.h"

#include <algorithm>
#include <functional>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace circuit {

class CWeaponDef;

class CCircuitDef;
struct SEnemyData;

class CSuperTask final: public IFighterTask {
public:
	CSuperTask(ITaskModule* mgr);
	virtual ~CSuperTask();

	virtual bool CanAssignTo(CCircuitUnit* unit) const override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;

	virtual void Start(CCircuitUnit* unit) override;
	virtual void Update() override;

	// Script hooks
	void SetTargetPos(const springai::AIFloat3& pos);
	// Tiered fire (lolcannons, owner 2026-10-26): once any def has a tier the
	// task fires only at roster defs in range, best tier first (TierTargeting.h),
	// and otherwise stops; the script holds the unit's fire so the engine never
	// picks a target of its own. tier <= 0 takes a def off the roster.
	void SetTargetTier(const CCircuitDef* edef, int tier);
	void SetTierRetarget(int frames) { tierRetargetFrames = std::max(1, frames); }
	int GetTierTargetId() const { return tierTargetId; }
	int GetTierCount() const { return int(tierByDef.size()); }
	// Area rotation (owner 2026-10-27): the roster targets in range are grouped
	// into areas of `radius` (TierTargeting.h BuildAreas) and the gun works down
	// the top `areas` of them: dwellShots > 0 shots on each (Starfall), else
	// dwellFrames (Ragnarok, Calamity), then back to the top. Fresh scouting
	// that changes the top area sends it back to the top at once. areas <= 1:
	// best target first, as before.
	void SetTierRotation(int areas, int dwellFrames, int dwellShots, float radius);
	// The ranked areas at the last scan, for any script to read: index 0 is the
	// highest rated. Out of range: an invalid position, -1, 0.
	int GetTierAreaCount() const { return int(tierAreas.size()); }
	int GetTierAreaIndex() const { return tierAreas.empty() ? -1 : tierRotation.index; }
	springai::AIFloat3 GetTierAreaPos(int i) const;
	int GetTierAreaTier(int i) const { return ValidArea(i) ? tierAreas[i].tier : -1; }
	float GetTierAreaMetal(int i) const { return ValidArea(i) ? tierAreas[i].metal : 0.f; }
	int GetTierAreaTargetId(int i) const { return ValidArea(i) ? tierAreaTargets[i] : -1; }
	// Likely killed (owner 2026-11-12, TierTargeting.h BlastRingRadius): a
	// roster structure out of sight whose ground shows a big death blast (death
	// blast radius >= minRadius; ring points sunk >= drop, at least minPoints of
	// 8), and every roster structure that blast would kill, falls `penalty`
	// tiers until radar or LOS shows it again. minRadius <= 0: off.
	void SetTierBlastWatch(float minRadius, float drop, int minPoints, int penalty);
	// The drop line per def (TierTargeting.h ExpectedRingDepth): `share` of the depth its
	// ring should sink by the engine's crater formula over the map's hardness, times
	// `scale`; never below SetTierBlastWatch's drop. scale <= 0: the flat drop only.
	void SetTierBlastDepth(float scale, float share);
	// Each new blast found bumps the serial; the script scouts its position.
	int GetTierBlastSerial() const { return tierBlastSerial; }
	springai::AIFloat3 GetTierBlastPos() const { return tierBlastPos; }
	int GetTierLikelyKilledCount() const { return int(tierDeadNow.size()); }  // in range at the last scan
	// Shields (owner 2026-11-20, TierTargeting.h ArcSpheres): every enemy shield
	// known (seen, in radar or a remembered image) is a sphere; a roster target
	// counts the live spheres its shot's arc enters (from the muzzle, muzzle
	// elmos over the gun's ground; the high arc for the Starfall). maxShields > 0:
	// a target behind that many or more falls `penalty` tiers. dwellAreas: the
	// top areas whose dwell follows SetTierDwell. maxShields <= 0: off.
	void SetTierShields(int maxShields, int penalty, int dwellAreas, float muzzle, bool high);
	// The dwell on an area aimed at this def: base + perShield x its shields, in
	// frames (Ragnarok, Calamity) or shots (Starfall: SetTierRotation dwellShots > 0).
	void SetTierDwell(const CCircuitDef* edef, float base, float perShield);
	// Chain (owner 2026-11-20): a target the shields downranked is worth firing
	// at through a lesser-protected roster target whose death blasts reach it
	// (the nuke ChainKill rule): that target takes the protected one's tier.
	void SetTierChain(bool on) { tierChain = on; }
	// Clusters (owner 2026-11-30: "dense nano fields, where the splash will kill more than 8
	// nanos"): a roster def marked here counts as a target only where at least `minCount`
	// known enemy units of the marked defs (itself included) stand within `radius` of it;
	// such a target ranks by its own metal times that count, so the densest spot of a
	// field is struck first. O(marked x marked) per retarget, only while some are marked.
	void SetTierCluster(const CCircuitDef* edef, float radius, int minCount);
	// Terrain on the fire arc (owner 2026-11-23, Baryon: a Calamity opened on an AFUS behind a ridge):
	// each candidate's low arc is tested with CBattleAnalysis::CannonArcBlock, the same test the
	// script's site search (LolCannon::ArcOk) uses; a blocked one falls `penalty` tiers and adds no
	// metal to its area. penalty 0: off (the Starfall's high arc is not tested).
	void SetTierArc(int penalty, float muzzle, float step);
	// owner 2026-12-14 (RobotRobert: lolcannons fired at underwater metal extractors, the splash barely reaches
	// them): a roster target that extracts metal on ground deeper than `depth` under water is skipped; < 0 off
	void SetTierUnderwaterMex(float depth) { tierUwMexDepth = depth; }
	// owner 2026-12-14: the shell must pass this many elmos over the ground (CannonArcBlockClear)
	void SetTierArcClearance(float clearance) { tierArcClearance = std::max(0.f, clearance); }
	// Owner 2026-11-24 (Starfall held a target 6020 away that its shells could not reach):
	// roster targets count only within the engine's height-aware reach (CBattleAnalysis::ReachFrom)
	// from the gun's aim-from piece, aimHeight above its base, less `margin` elmos; a gun on
	// high ground reaches past its flat range, one below falls short. noFireSeconds > 0: a
	// target ordered that long with no shot while the gun has the energy for one is struck
	// off for skipSeconds (anything the reach model still gets wrong never stalls the gun).
	void SetTierReach(float aimHeight, float margin, int noFireSeconds, int skipSeconds);
	int GetTierAreaShields(int i) const { return ValidArea(i) ? tierAreaShields[i] : -1; }

private:
	void ExecuteAttack(CCircuitUnit* unit);
	/*
	 * Area-effect target selection shared by the weapons whose worth is not the
	 * metal of the enemy group they hit: Juno deletes only flagged defs, EMP only
	 * paralyses what it can hold. The classifier decides whether an enemy is a
	 * candidate at all and at what rank; everything else - last known positions,
	 * range, aim-point scoring, the hold-fire path - is common.
	 *
	 * Classifier: returns true for a candidate, and fills rank (lower fires
	 * first) and value (tie-break inside a rank).
	 */
	using TClassify = std::function<bool (const SEnemyData&, CCircuitDef*, int&, float&)>;
	// minValue: the best aim point must sum to at least this, else no target.
	// avoidFriendly: an aim point whose blast holds one of our own units is
	// rejected (damaging weapons: Perdition, Catalyst). EMP and Juno do no damage.
	// aimScale: optional, multiplies an aim point's summed value (nukes: antinuke cover).
	using TAimScale = std::function<float (const springai::AIFloat3&)>;
	// extraAims: optional, extra aim points from the candidates' positions (nukes: antinuke edges).
	using TExtraAims = std::function<std::vector<springai::AIFloat3> (const std::vector<springai::AIFloat3>&)>;
	bool SelectAreaTarget(CCircuitUnit* unit, CCircuitDef* cdef, const char* tag,
			float sqAoe, int minTargets, int mobileMaxAge, const TClassify& classify,
			float minValue = 0.f, bool avoidFriendly = false, bool allEnemies = false,
			bool pulseClaims = false, bool nuclearHistory = false, const TAimScale& aimScale = nullptr,
			const TExtraAims& extraAims = nullptr, const CWeaponDef* blastWeapon = nullptr, int centerRanks = 0);
	// Launcher priority (owner 2026-11-03, SLauncherPrioInfo): 0 primary,
	// 1 slow commander, 2 tertiary / stationary T3, -1 none. Ranks below
	// LAUNCHER_PRIO_RANKS are passed as centerRanks: an aim point holds such a
	// rank only on the target itself, and the stockpile floor does not apply.
	int LauncherPriorityRank(const SEnemyData& e, CCircuitDef* edef, CCircuitDef* cdef) const;
	// Synchronised volley on a primary target (sync_units): true when the
	// caller must not ExecuteAttack (holding, or the volley already fired).
	bool SyncLaunch(CCircuitUnit* unit, CCircuitDef* cdef, int frame);
public:
	// Same-impact volleys (CMilitaryManager::UpdateSyncOrders): the timed order, or its drop.
	void FireSync(CCircuitUnit* unit, const springai::AIFloat3& pos, float predDelay = -1.f);
	void CancelSyncPending();
private:
	bool syncPending = false;     // a timed volley order is waiting: Update leaves the unit alone
	int syncAnchorVolley = -1;    // this shot opens that volley: its launch re-times the rest
	int syncAnchorFlight = 0;     // its predicted flight, frames
	int syncAnchorUntil = -1;
	int syncOrderFrame = -1;      // when the last volley order was given, and the delay predicted for it
	float syncPredDelay = -1.f;
	int lastAttackOrder = -1000000;  // last attack order: the launcher stays open (aimed) for a while after it
	// The predicted order-to-impact time of a sync launcher at `pos`: delay +
	// flight (frames), flight alone in *flight. False with no timing for the def.
	bool SyncPredict(CCircuitUnit* unit, const springai::AIFloat3& pos, int frame, float& delay, float& flight) const;
	int areaRank = -1;            // the rank SelectAreaTarget picked at the last scan, -1 none
	// Owner 2026-11-24 (Hera Planum Perdition fired at empty ground): a regional
	// stockpiled launcher (Perdition, Catalyst) re-checks its open order this
	// often while stocked, and drops it when the aim point no longer holds a target.
	bool IsAreaLauncher(CCircuitDef* cdef) const;
	float LauncherImpactFrames(CCircuitUnit* unit, CCircuitDef* cdef, const springai::AIFloat3& pos) const;
	int launcherCheckFrame = -1;
	bool areaNano = false;        // the last launcher pick is a construction turret beside heavy porc (no sync volley)
	bool areaPeacePool = false;   // SelectAreaTarget is scanning the peace (unarmed) pool
	int syncHoldSince = -1;       // first frame of the current sync hold, -1 none
	springai::AIFloat3 syncLogPos = springai::AIFloat3(-1.f, 0.f, -1.f);  // the hold logged last
	// Blast + chain kills of a nuke (SuperTask.cpp, ChainKill).
	// volume: the def's collision volume (CollisionVolumes.h), nullptr = def radius x blast_volume_factor
	struct SDeathBlast { float damage = 0.f, radius = 0.f, edge = 0.f, volume = 0.f; const CV::SVolume* cv = nullptr; };
	struct SChainUnit { springai::AIFloat3 pos; float value; float health; const CCircuitDef* cdef; int facing; };
	static float AreaDamage(float damage, float radius, float edge, float dist);
	SDeathBlast DeathBlastOf(const CCircuitDef* cdef);
	// Planar distance from p to the unit's collision volume surface (the engine's area damage distance).
	static float SurfaceDistance(const SDeathBlast& b, float volumeFactor, const springai::AIFloat3& unitPos, int facing, const springai::AIFloat3& p);
	int FacingOf(ICoreUnit::Id id, const SDeathBlast& b);
	float ChainKill(const CWeaponDef* wd, float radius, const springai::AIFloat3& aim, const std::vector<SChainUnit>& units);
	std::vector<bool> ChainFrom(unsigned seed, const std::vector<SChainUnit>& units);
	std::unordered_map<const CCircuitDef*, SDeathBlast> deathBlasts;
	std::unordered_map<ICoreUnit::Id, int> facings;  // enemy building facing, read once in LOS (buildings never turn)
	// Known enemy interceptors (position, squared coverage + margin, unit id; remembered:
	// a mobile one's spot from CAllyTeam::GetMobileAntis), and how many units hold pos
	// (one unit's several spots count once).
	struct SInterceptor { springai::AIFloat3 pos; float sq; int id; bool remembered; };
	std::vector<SInterceptor> KnownInterceptors();
	static std::vector<springai::AIFloat3> CoverEdgeAims(const std::vector<SInterceptor>& interceptors,
			const std::vector<springai::AIFloat3>& targets);
	static int CountInterceptorCover(const std::vector<SInterceptor>& interceptors,
			const springai::AIFloat3& pos, int* remembered = nullptr);
	bool IsPulse(CCircuitDef* cdef) const;
	bool SelectNuclearTarget(CCircuitUnit* unit, CCircuitDef* cdef);
	int CountNukeSilos() const;  // finished nuke silos of every allied BARb (one super task each)
	// Salvo (owner 2026-10-30): true once the stocking overnuke may open fire;
	// scan is SelectNuclearTarget's aim-point scan (it moves targetPos).
	bool ReleaseSalvo(int frame, const std::function<bool ()>& scan);
	void StopNukeSilos();  // every allied BARb nuke silo: stop and drop the target
	void StopStraySilos(const char* why);  // every other allied silo aiming off the overnuke: stop, re-aim at once
	bool SelectFogTarget(CCircuitUnit* unit, CCircuitDef* cdef);
	bool CanAimStrategic(CCircuitUnit* unit, const springai::AIFloat3& pos) const;
	// Tactical launchers (Perdition, Catalyst): the richest blast in range.
	bool SelectLauncherTarget(CCircuitUnit* unit, CCircuitDef* cdef, float minValue);
	// The metal a target must be worth for a stockpiled shot; decays while the
	// shot waits (CMilitaryManager::SStockInfo).
	float StockedShotFloor(CCircuitUnit* unit, CCircuitDef* cdef, int frame, float shotCost);
	// Juno: the highest-priority sensor/EW target in range.
	bool SelectPulseTarget(CCircuitUnit* unit, CCircuitDef* cdef);
	// Juno probing shot (owner 2026-11-03): the centre of a cluster of ghost
	// images our radar covers but reads no signature from (CMilitaryManager::GetProbeClusters).
	bool SelectProbeTarget(CCircuitUnit* unit, CCircuitDef* cdef);
	bool probeAim = false;           // the current aim is a probe (noted in the probe history at launch)
	bool probeOrderChecked = false;  // a commander-group probe order was looked up for this Juno
	// Juno fallback: ground we cover with radar but read nothing from, which
	// is where a jammer that hides itself from radar has to be.
	bool SelectSuspectedJammer(CCircuitUnit* unit, CCircuitDef* cdef);
	// EMP: the most valuable target the shot can actually hold, structures first.
	bool SelectEmpTarget(CCircuitUnit* unit, CCircuitDef* cdef);
	// Tiered fire: the roster scan and the order; see SetTargetTier.
	void UpdateTiered(CCircuitUnit* unit);
	// Area rotation: which candidate to fire at, -1 none; see SetTierRotation.
	int PickTierArea(CCircuitUnit* unit, const std::vector<tier::Candidate>& candidates);
	bool ValidArea(int i) const { return (i >= 0) && (i < int(tierAreas.size())); }
	// A shot from a tiered gun (the weapon-fired event): one per burst.
	void CountTierShot(CCircuitUnit* unit, int frame);
	// Debug strikes (owner 2026-10-31, DebugStrike.h): true while the widget's
	// strike owns this unit, and Update must not run the normal targeting.
	bool UpdateDebug(CCircuitUnit* unit);
	void DebugScan(CCircuitUnit* unit, debug::Strike& s);
	void DebugOrder(CCircuitUnit* unit);
	void EndDebug(CCircuitUnit* unit, const char* why);

	int targetFrame;
	std::unordered_map<const CCircuitDef*, float> interceptorCoverage;  // def -> coverage radius, 0 none
	springai::AIFloat3 coverLogPos = springai::AIFloat3(-1.f, 0.f, -1.f);  // last aim point logged with its antinuke cover
	int lastStock = -1;  // D-124: a nuke silo's stockpile at the last update: a drop is a launch
	float areaReach = 0.f;  // SelectAreaTarget's blast plus chain reach at the last aim (StrikeLedger mark radius)
	int strikeChecked = -1;  // last frame this silo's pending launches were resolved
	void ResolveStrikes(CCircuitUnit* unit, int frame);
public:
	// D-124: where the silo aims: the attacked unit, else the aimed ground
	springai::AIFloat3 GetAimPos() const;
	static bool IsNukeSilo(CCircuitDef* cdef);
	// Ragnarok, Calamity, Starfall (systems/construction/lolcannon.as CANNONS)
	static bool IsLolCannon(CCircuitDef* cdef);
	// Debug strikes (DebugStrike.h): this silo or cannon is acting on one now
	bool IsDebugEngaged(int weapon) const { return debugEngaged && (debugKind == weapon); }
	// D-124: a launch seen (the weapon-fired event, or a stockpile drop): the
	// smiley over the aim, once per launch
	void OnLaunch(CCircuitUnit* unit, const char* how);
	int lastSmileyFrame = -1000000;
private:
	springai::AIFloat3 targetPos;
	bool isTargetOverride;
	int stockSinceFrame;  // first frame a shot has been waiting; -1 while the tube is empty
	int lastStrategicLaunch = -1000000;
	// Tiered fire. tierByDef: def id -> tier, set once per weapon by the script.
	std::unordered_map<int, int> tierByDef;
	int tierRetargetFrames = 60;      // a roster scan at most this often while a target lives
	int tierTargetId = -1;            // the enemy under fire, -1 none
	int tierOrderFrame = -1000000;    // the last attack order, re-issued before its timeout
	bool tierOrderOnUnit = false;     // that order was on the unit (else on its ground)
	int tierAreaMax = 1;              // the areas the rotation works through; 1 = off
	int tierDwellFrames = 0;
	int tierDwellShots = 0;
	float tierAreaRadius = 300.f;
	tier::Rotation tierRotation;
	std::vector<tier::Area> tierAreas;      // ranked, at the last scan
	std::vector<int> tierAreaTargets;       // each area's aim, as an enemy id
	std::unordered_set<int> tierSeenNow;            // candidate ids of this scan
	std::unordered_map<int, int> tierLastSeen;      // candidate id -> the last scan that had it, kept TIER_SEEN_FRAMES
	// Likely killed: see SetTierBlastWatch. Rings and marks live in the ally team's
	// ledger (CAllyTeam::GetLolBlasts), shared by every allied lolcannon.
	tier::BlastLedger& Blasts() const;
	bool IsMarked(const SEnemyData& e) const;  // a mark on this id, same def at the same spot
	std::unordered_set<int> tierDeadNow;       // candidate ids marked likely killed at the last scan
	std::unordered_map<const CCircuitDef*, std::pair<float, float>> tierRingRadius;  // def -> ring radius (0 not watched), drop line
	void SampleRing(tier::GroundRing& r) const;
	// The pre-pass of a roster scan: rings refreshed or checked, marks set and
	// cleared, the blast's neighbours marked. True when a new mark was set.
	bool WatchBlasts(CCircuitUnit* unit, float maxSqRange);
	float tierBlastMinRadius = 0.f;   // off until the script sets it
	float tierBlastDrop = 2.f;        // the drop line's floor
	float tierBlastRefDepth = 1.f;    // depth scale: 1 = the engine's crater formula over the map's hardness
	float tierBlastShare = 0.35f;     // the drop line: this share of the expected ring depth
	int tierBlastPoints = 4;
	int tierBlastPenalty = 10;
	int tierBlastSerial = 0;
	springai::AIFloat3 tierBlastPos = springai::AIFloat3(-1.f, 0.f, -1.f);
	// Shields: see SetTierShields.
	int tierShieldMax = 0;            // off until the script sets it
	int tierShieldPenalty = 7;
	int tierShieldAreas = 3;
	float tierShieldMuzzle = 120.f;
	bool tierShieldHigh = false;
	bool tierChain = false;
	// Clusters: see SetTierCluster.
	std::unordered_set<int> tierClusterDefs;
	float tierClusterRadius = 0.f;
	int tierClusterMin = 0;
	// Terrain on the fire arc: see SetTierArc.
	int tierArcPenalty = 0;            // off until the script sets it
	float tierArcMuzzle = 120.f;
	float tierArcStep = 48.f;
	float tierArcClearance = 0.f;
	float tierUwMexDepth = -1.f;      // off until the script sets it (SetTierUnderwaterMex)
	std::unordered_map<int, int> tierArcLogged;           // candidate id -> blocked distance last logged (0 clear)
	std::unordered_set<long long> tierArcChainLogged;    // (blocked id, chain seed id) pairs already logged
	std::vector<int> tierArcBase;                         // this scan, per candidate: its tier before the arc penalty, -1 arc clear
	void ArcScan(CCircuitUnit* unit, std::vector<tier::Candidate>& cands, const std::vector<const SEnemyData*>& datas);
	std::unordered_map<int, tier::Dwell> tierDwellByDef;   // def id -> dwell line
	std::vector<tier::Sphere> tierSpheres;                 // this scan's shields (reused)
	std::unordered_map<int, int> tierShieldsOf;            // candidate id -> shields its shot passes, this scan
	std::vector<int> tierAreaShields;                      // each area's aim's shields
	std::unordered_map<int, int> tierAimDef;               // candidate id -> def id, this scan
	std::unordered_map<int, int> tierShieldLogged;         // candidate id -> the shield count last logged
	std::unordered_set<int> tierSkipLogged;                // tier-1 enemies logged as not targetable
	int tierCurDwellFrames = 0;       // the dwell of the area under fire now
	int tierCurDwellShots = 0;
	int AreaDwell(int index, bool shots) const;            // the dwell of area `index` (frames or shots)
	// Shields and chains on this scan's candidates: tiers raised, chain tiers lowered.
	void ShieldScan(CCircuitUnit* unit, std::vector<tier::Candidate>& cands, const std::vector<const SEnemyData*>& datas);
	int tierShotFrame = -1000000;     // the last shot counted
	float tierAimHeight = 0.f;        // SetTierReach
	float tierReachMargin = 0.f;
	int tierNoFireFrames = 0;
	int tierSkipFrames = 0;
	bool tierReachSet = false;
	int tierFireFrame = -1000000;     // the last fire event of the gun
	int tierTargetSince = -1;         // the frame the target under fire was picked
	float tierShotEnergy = -1.f;      // the main weapon's energy per shot; -1 not read yet
	std::unordered_map<int, int> tierNoFire;   // enemy id -> frame its strike-off ends
	int tierShotGap = -1;             // frames between two shots of the main weapon's salvos; -1 not yet known
	// Debug strikes
	int debugKind = -2;               // debug::NUKE, LOL, -1 neither; -2 not yet read
	int debugSerial = -1;             // the strike serial last acted on
	int debugCheckFrame = -1000000;   // the last scan
	bool debugEngaged = false;        // under the strike: orders given, normal targeting off
	bool debugApplies = false;        // the last scan: the strike covers this unit
	bool debugHasAim = false;         // the last scan found an aim
	springai::AIFloat3 debugAim;
	int debugTargetId = -1;           // a team strike's unit under fire, -1 ground
	int debugOrderFrame = -1000000;   // the last order, renewed before its 60 s timeout
	springai::AIFloat3 debugOrderAim;
	int debugOrderTargetId = -1;
	bool debugOrderOnUnit = false;
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_STATIC_SUPERTASK_H_
