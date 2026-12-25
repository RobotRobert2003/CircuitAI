/*
 * BattleAnalysis.h
 *
 * D-126: the battlefield analysis TECH's weapon clusters are placed by
 * (doc/roles/tech-weapon-clusters.md). Pure queries: nothing here orders a
 * unit, so no other role changes. The script (roles/tech_weapons.as) is the
 * only caller.
 *
 * - Effective range with height: the engine's own formulas (Weapon.cpp
 *   TestRange, Cannon.cpp GetStaticRange2D).
 * - Approach routes: a 64-elmo grid, Dijkstra from our base, one path to each
 *   enemy source, repeated with the used cells penalised for alternatives;
 *   path density is the route heat. Chokes are route cells whose clearance
 *   (distance to impassable ground) is a local minimum.
 * - Combat and air heat: decaying grids fed by our losses and damage and by
 *   the enemy units we know of.
 * - Enemy composition by movement class and role.
 * - Water: seabed depth, bodies of water 8 and 15 deep, which are hostile,
 *   beach segments and their classes, and the torpedo site rule.
 */

#ifndef SRC_CIRCUIT_TERRAIN_BATTLEANALYSIS_H_
#define SRC_CIRCUIT_TERRAIN_BATTLEANALYSIS_H_

#include "AIFloat3.h"
#include "terrain/LaneSolver.h"
#include "terrain/LanePath.h"
#include "terrain/LaneFront.h"
#include "util/WeaponReach.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>
#include <unordered_map>
#include <string>
#include <chrono>
#include <memory>
#include "terrain/RangedGeometry.h"

namespace terrain { struct SArea; }

namespace circuit {

class CCircuitAI;
class CCircuitDef;
class CEnemyUnit;
class CWeaponDef;

class CBattleAnalysis final : public std::enable_shared_from_this<CBattleAnalysis> {
public:
	friend class CInitScript;

	// Enemy composition classes (EnemyCost(kind)); tech_weapons.as mirrors them.
	enum Kind: int {LAND = 0, AIR, SHIP, SUB, HOVER, AMPH, ARTY, STATIC_DEF, HEAVY, NUKE, LRPC, _KIND_SIZE_};
	// Beach class flags (GetBeachClass)
	enum Beach: int {CLIFF = 1, WADING = 2, SHIP_WATER = 4, DEEP_WATER = 8, HOVER_BEACH = 16};
	// Lane classes (D-127), least capable first: a lane is kept under the first class that finds it.
	enum LaneClass: int {L_LAND = 0, L_BOT, L_AMPH, L_HOVER, L_ALLTERRAIN, L_NAVAL, L_AIR, _LANE_CLASSES_};

	CBattleAnalysis(CCircuitAI* circuit);
	~CBattleAnalysis();

	void Update(int frame);   // every second from CCircuitAI::Update
	void OnOwnDamaged(const springai::AIFloat3& pos);
	void OnOwnLost(const springai::AIFloat3& pos, float cost);
	void OnEnemyLost(const springai::AIFloat3& pos, float cost);
	void SetHeatHalfLife(float combatSec, float airSec) { combatHalfLife = combatSec; airHalfLife = airSec; }

	// --- terrain and range
	float Height(const springai::AIFloat3& pos) const;
	float Depth(const springai::AIFloat3& pos) const { return -Height(pos); }
	float EffectiveRange(const CCircuitDef* cdef, const springai::AIFloat3& from, const springai::AIFloat3& to) const;
	// Owner 2026-11-15: the main weapon's height-aware 2-D reach between two heights
	// (callers that already know the heights: assault micro, porc checks).
	float ReachAt(const CCircuitDef* cdef, float fromY, float toY) const;
	// Owner 2026-11-24 (Starfall shot past its reach): the engine's own test, CWeapon::TestRange,
	// measures from the weapon's aim-from piece (aimFromPos) to the target's aim point. ReachFrom
	// takes the ground under each end plus aimHeight (the aim-from piece above the shooter's base)
	// and targetLift (the target's aim point above its ground): a gun built higher reaches further,
	// one below reaches less. MaxReach: the furthest it can reach from that height at all
	// (a target at sea level), a cheap bound before the exact test.
	float ReachFrom(const CCircuitDef* cdef, const springai::AIFloat3& from, float aimHeight,
			const springai::AIFloat3& to, float targetLift) const;
	float MaxReach(const CCircuitDef* cdef, const springai::AIFloat3& from, float aimHeight) const;
	const weapon_reach::Ballistics& MainBallistics(const CCircuitDef* cdef) const;
	// Owner 2026-11-15: the id of a seen or ghost enemy armed structure (flat range
	// at most maxRange) whose height-aware reach plus margin covers pos, else -1.
	// O(enemy infos); for rare site searches, not per-frame loops.
	int EnemyStaticCovering(const springai::AIFloat3& pos, float margin, float maxRange) const;
	std::string DescribeEnemy(int enemyId) const;   // "corpun at (x, z)", for logs
	float MainRange(const CCircuitDef* cdef) const;   // the longest-range weapon's range
	float InterceptorCoverage(const CCircuitDef* cdef) const;
	float ShotEnergy(const CCircuitDef* cdef) const;   // energy one shot (salvo) takes from storage
	float ShotReload(const CCircuitDef* cdef) const;
	bool LineOfFire(const springai::AIFloat3& from, const springai::AIFloat3& to, float muzzle) const;
	// Owner 2026-11-19 (lolcannon terrain blockers): the main weapon's low cannon arc from a
	// muzzle `muzzle` elmos over the ground at `from` to the ground at `to` (the engine's
	// low-trajectory solution from the def's projectile speed and gravity, map gravity when
	// it has none). The whole flight is tested since 2026-12-14 (before: only the rising half,
	// muzzle to apex), every `step` elmos (>= 8, the heightmap's own square). Returns 0 clear,
	// > 0 the 2-D distance from `from` of the first sample whose ground stands above the
	// shell, -1 no low solution (out of reach for that height), -2 not a cannon.
	float CannonArcBlock(const CCircuitDef* cdef, const springai::AIFloat3& from, const springai::AIFloat3& to,
		float muzzle, float step) const;
	// Owner 2026-12-14: the whole flight, rising and falling half (gun to 32 elmos before the target), with
	// `clearance` elmos kept between the shell and the ground (16), except on the last 96 elmos before the
	// target, where the shell comes down onto the target's ground. CannonArcBlock calls it with clearance 0.
	// O(dist / step) heightmap reads, early exit on the first block.
	float CannonArcBlockClear(const CCircuitDef* cdef, const springai::AIFloat3& from, const springai::AIFloat3& to,
		float muzzle, float step, float clearance) const;
	float HeightAbove(const springai::AIFloat3& pos, float radius) const;  // height minus the ring's mean at radius
	// Owner 2026-11-24 (Swirly Rock: AI 8 Tzars and Daedalus kept going for a Persecutor on a
	// high cliff their shots can't reach): predictive reachability, asked BEFORE a target is
	// picked. OK when some stand the def can stand on (its move type on the 16-elmo slope map;
	// in `area` when given) within `fraction` of its main weapon's height-aware reach has a clear
	// shot to the target's aim point (target ground + targetAim): a low Cannon arc against the
	// ground over its first 15/16 (CCannon::HaveFreeLineOfFire), a straight weapon's ray from its
	// aim point (CWeapon::HaveFreeLineOfFire: a ground hit within the AoE of the target counts).
	// HEIGHT = no stand reaches at that height (a shell that can't climb the cliff), TERRAIN =
	// stands reach but every shot hits the ground (cliff lip), NOSTAND = the reaching stands are
	// all ground it can't stand on / get to. A fixed high-trajectory main cannon (highTrajectory 1)
	// gets the same test on its high root. Switchable cannons, another high mount, missiles,
	// starbursts, aircraft, carriers: range only. UNKNOWN = no data or the per-frame budget is spent: treat as reachable.
	// Owner 2026-11-24 (Swirly Rock probe: the cliff top is walkable, but only by a 6,000-elmo
	// drive round through the enemy side): a stand counts only when the shooter's local ground
	// reaches it, a flood fill from `from` (or the window edge on its side) inside the rings'
	// window (CTerrainManager::GroundFlood). Cached per def, area, 32-elmo target cell and
	// 512-elmo approach cell for 30 s; at most 3 fresh tests a frame.
	enum class ShotReach : int { OK = 0, HEIGHT, TERRAIN, NOSTAND, UNKNOWN };
	static const char* ShotReachName(ShotReach r);
	ShotReach CanEverHit(CCircuitDef* cdef, terrain::SArea* area, const springai::AIFloat3& from,
		const springai::AIFloat3& target, float targetAim, float fraction = 0.98f);
	bool CannotEverHit(CCircuitDef* cdef, terrain::SArea* area, const springai::AIFloat3& from,
		const springai::AIFloat3& target, float targetAim) {
		const ShotReach r = CanEverHit(cdef, area, from, target, targetAim);
		return (r != ShotReach::OK) && (r != ShotReach::UNKNOWN);
	}
	// The straight / low-arc shot test used above, from a stand's aim point to the target's
	// aim point (absolute heights). True when clear. O(distance / 8) heightmap reads.
	bool ShotClear(CCircuitDef* cdef, const springai::AIFloat3& from, float fromY,
		const springai::AIFloat3& to, float toY);
	// The same test from one stand on the ground (its height-aware reach x fraction, then the shot).
	bool CanHitFrom(CCircuitDef* cdef, const springai::AIFloat3& from, const springai::AIFloat3& target,
		float targetAim, float fraction = 1.f);
	// Owner 2026-12-16 (Rock Jungle, AI 11 Arquebus 2810 at 21-22 min: held on a Nano Turret and an LLT
	// 814-835 elmos out, range 850, with no terrain test): flat-trajectory main weapons (railguns,
	// lasers, beams, lightning, rifles; ShotMode LINE) get the engine's straight-ray test before a
	// battlegroup or a range-keeping route holds them on a target.
	bool IsFlatShot(CCircuitDef* cdef) { return MainShotModel(cdef).mode == ShotMode::LINE; }
	// Only the shot (no range test): the ray from the shooter's aim point at `from` to the target's aim point.
	bool ShotClearFrom(CCircuitDef* cdef, const springai::AIFloat3& from, const springai::AIFloat3& target, float targetAim);
	// A ground stand from which `cdef` hits `target`: rings at fraction x its height-aware reach and
	// in to 40% of it, the stand nearest `from` within maxMove that the hull can stand on and get to
	// (CanStandAt + CanMoveToPos of `area`) with a clear shot. False: none, or this frame's budget
	// (4 fresh searches) is spent. Cached per def, 32-elmo target cell and 128-elmo shooter cell for 10 s.
	// O(rings x bearings) candidates, at most 40 shot tests of distance/8 heightmap reads each.
	bool FindShotStand(CCircuitDef* cdef, terrain::SArea* area, const springai::AIFloat3& from,
		const springai::AIFloat3& target, float targetAim, float fraction, float maxMove, springai::AIFloat3& out);

	// --- routes and chokes
	void ClearSources() { sources.clear(); }
	void AddSource(const springai::AIFloat3& pos) { sources.push_back(pos); }
	int Analyse(const springai::AIFloat3& base, int alternatives, float chokeMaxHalfWidth, float chokeMerge);
	bool IsAnalysed() const { return analysed; }
	float RouteHeat(const springai::AIFloat3& pos) const;
	float RouteShare(const springai::AIFloat3& pos) const;   // 0 at our base, 1 at the enemy source
	bool IsFriendlyLane(const springai::AIFloat3& pos) const;
	int GetChokeCount() const { return (int)chokes.size(); }
	springai::AIFloat3 GetChokePos(int i) const;
	springai::AIFloat3 GetChokeDir(int i) const;   // unit vector toward the enemy
	float GetChokeWidth(int i) const;
	float GetChokeHeat(int i) const;
	float GetChokeShare(int i) const;
	int GetRouteCount() const { return (int)routes.size(); }
	springai::AIFloat3 GetRoutePoint(int route, float share) const;   // a point along a route, by share

	// --- combat, air, composition
	float CombatHeat(const springai::AIFloat3& pos, float radius) const;
	springai::AIFloat3 CombatNear(const springai::AIFloat3& from, float minHeat) const;   // -1 x when none
	float AirHeat(const springai::AIFloat3& pos, float radius) const;
	springai::AIFloat3 AirCentre(const springai::AIFloat3& pos, float radius) const;   // -1 x when none
	float EnemyCost(int kind) const;
	// Explicitly requested local, visible naval composition. No role policy here.
	void SampleNavalThreat(const springai::AIFloat3& origin, float radius);
	float GetNavalThreatCost(int kind) const { return kind >= 0 && kind < 4 ? navalThreatCost[kind] : 0.f; }
	int EnemyCount(int kind) const;
	float SurfThreat(const springai::AIFloat3& pos) const;
	float AirThreat(const springai::AIFloat3& pos) const;
    float AirThreatAlong(const springai::AIFloat3& from, const springai::AIFloat3& to, float padding) const;
    bool InLos(const springai::AIFloat3& pos) const;
    std::vector<springai::AIFloat3> SafeAirRoute(const springai::AIFloat3& from,
        const springai::AIFloat3& to, float maxThreat, float padding);
    // Opt-in completed combat navy/factory snapshot. Flags: allied=1,
    // submerged=2, anti-sub weapon=4, factory=8. No role decisions here.
    int GetNavalForceCount();
    int GetNavalForceId(int index) const;
    int GetNavalForceDefId(int index) const;
    int GetNavalForceFlags(int index) const;
    int GetNavalForceBody(int index) const;
    float GetNavalForceCost(int index) const;
    springai::AIFloat3 GetNavalForcePos(int index) const;
    // SEA-only extension: legal unidentified sonar contacts (flags 16|2) and
    // visible water statics. AIR retains its original snapshot and cadence.
    int GetSeaForceCount();
    bool OutsideStaticWaterWeapons(const springai::AIFloat3& position, float padding, float formationRadius);
    int GetSeaForceId(int i) const { return i>=0 && i<int(seaForces.size()) ? seaForces[i].id : -1; }
    int GetSeaForceDefId(int i) const { return i>=0 && i<int(seaForces.size()) ? seaForces[i].defId : -1; }
    int GetSeaForceFlags(int i) const { return i>=0 && i<int(seaForces.size()) ? seaForces[i].flags : 0; }
    int GetSeaForceBody(int i) const { return i>=0 && i<int(seaForces.size()) ? seaForces[i].body : -1; }
    float GetSeaForceCost(int i) const { return i>=0 && i<int(seaForces.size()) ? seaForces[i].cost : 0.f; }
    springai::AIFloat3 GetSeaForcePos(int i) const { return i>=0 && i<int(seaForces.size()) ? seaForces[i].pos : springai::AIFloat3(-1.f,0.f,-1.f); }
    // Owning team of an enemy contact while it is in LOS, else -1 (allied
    // contacts and radar-only blips). Read once per snapshot; no extra scan.
    int GetSeaForceTeam(int i) const { return i>=0 && i<int(seaForces.size()) ? seaForces[i].team : -1; }
    // Unidentified surface radar blips on water (no UnitDef known yet), filled by
    // GetSeaForceCount() on the same frame. Kept apart from seaForces so no
    // existing consumer changes. Velocity in elmos per frame (engine units).
    int GetSeaBlipCount() const { return int(seaBlips.size()); }
    int GetSeaBlipId(int i) const { return i>=0 && i<int(seaBlips.size()) ? seaBlips[i].id : -1; }
    int GetSeaBlipBody(int i) const { return i>=0 && i<int(seaBlips.size()) ? seaBlips[i].body : -1; }
    springai::AIFloat3 GetSeaBlipPos(int i) const { return i>=0 && i<int(seaBlips.size()) ? seaBlips[i].pos : springai::AIFloat3(-1.f,0.f,-1.f); }
    springai::AIFloat3 GetSeaBlipVel(int i) const { return i>=0 && i<int(seaBlips.size()) ? seaBlips[i].vel : springai::AIFloat3(0.f,0.f,0.f); }
	int GetAirContactCount() const { return static_cast<int>(airContacts.size()); }
    int GetAirContactId(int index) const { return index >= 0 && static_cast<size_t>(index) < airContacts.size() ? airContacts[index].id : -1; }
	springai::AIFloat3 GetAirContactPos(int index) const;
	float GetAirContactCost(int index) const;
    bool IsAirContactArmed(int index) const;
    float GetArmedAirCost() const;
    // Owner 2026-12-04 (commander drops by heavy transport): deterministic
    // suspicious-radar-dot classifier. Each Update samples every observed
    // unidentified dot (engine error position, exact velocity): altitude above
    // terrain/water, horizontal speed, terrain under it. A dot that is airborne
    // (or over water/cliffs no ground unit stands on), holds a constant speed
    // and matches a registered heavy transport's speed is a suspect; an
    // identified enemy of a registered transport def in flight is one too.
    // Dots seen on the ground are released; dots seen steadily faster than
    // every registered transport are never suspects again.
    void ClearSuspectAirDefs();
    void AddSuspectAirDef(CCircuitDef* def);
    void SetSuspectAirParams(bool enabled, float minAltitude, float speedTolerance,
        float steadyTolerance, int minSamples);
    int GetSuspectAirCount() const { return static_cast<int>(suspectAir.size()); }
    int GetSuspectAirId(int i) const { return i >= 0 && i < int(suspectAir.size()) ? suspectAir[i].id : -1; }
    springai::AIFloat3 GetSuspectAirPos(int i) const;
    springai::AIFloat3 GetSuspectAirVel(int i) const;   // elmos per second
    int GetSuspectAirDefId(int i) const;   // the matched (or identified) transport def
    float GetSuspectAirHealth(int i) const;
    float GetSuspectAirCost(int i) const;
    bool IsSuspectAirIdentified(int i) const { return i >= 0 && i < int(suspectAir.size()) && suspectAir[i].identified; }
    // 0 unknown, 1 ground (released), 2 other air, 3 suspect, 4 too fast (permanent)
    int GetRadarDotState(int enemyId) const;
    float AmphThreat(const springai::AIFloat3& pos) const;
    void AddAirSpotterDef(CCircuitDef* def);
    void ClearAirSpotterDefs();
    bool InAirSpotterSight(const springai::AIFloat3& pos) const;
    int GetGroundContactCount() const { return static_cast<int>(groundContacts.size()); }
    int GetGroundContactId(int index) const;
    int GetGroundContactDefId(int index) const;
    springai::AIFloat3 GetGroundContactPos(int index) const;
    float GetGroundContactCost(int index) const;
    bool IsGroundContactEconomy(int index) const;
    bool IsGroundContactInLos(int index) const;
    // D-296: economy kind flags of a ground contact (static only), O(1).
    enum ContactKind: int {K_MEX = 1, K_WIND = 2, K_NANO = 4, K_OTHER_ECO = 8};
    int GetGroundContactKind(int index) const;
    // Owner 2026-10-27: last-known images of identified enemy structures that
    // neither our ally team's radar nor LOS covers now (not hidden, not dead),
    // per Update. The front radar step covers them with a commander radar.
    int GetGhostCount() const { return static_cast<int>(ghosts.size()); }
    springai::AIFloat3 GetGhostPos(int index) const;
    int GetGhostDefId(int index) const;
    // D-296: observed armed-ground-weapon coverage dilated by margin, from the
    // current ground snapshot; independent of profile threat multipliers.
    // Lazily rebuilt at most once per Update publication (and per margin).
    float GroundHazard(const springai::AIFloat3& pos, float margin);
    // D-296: a route for the unit's movement class on the shared lane grid
    // (bots L_BOT, vehicles L_LAND, hovers L_HOVER) with that hazard layer as an
    // cell penalty floor (hazardWeight per covered cell). Optional hard
    // avoidance blocks covered cells; callers use soft escape from a covered
    // starting region. The per-definition fine grid was rejected: it found no connection
    // across glitters for a Tick the engine walks, and cost ~255 ms per build.
    std::vector<springai::AIFloat3> GetUnitRaidRoute(const CCircuitDef* def,
        const springai::AIFloat3& from, const springai::AIFloat3& to, float hazardMargin, float hazardWeight,
        bool avoidHazards = false);
    int GetNavalContactCount() const { return static_cast<int>(navalContacts.size()); }
    springai::AIFloat3 GetNavalContactPos(int index) const;
    // Completed allied extractors, geothermal plants and factories. Lazy value
    // snapshot: no borrowed unit/definition escapes and no enemy omniscience.
    int GetAllyAssetCount();
    springai::AIFloat3 GetAllyAssetPos(int index) const;
    float GetAllyAssetCost(int index) const;
    std::vector<springai::AIFloat3> GetPreviewRoute(const springai::AIFloat3& from,
        const springai::AIFloat3& to, int cls, int radius, int snap) const;
    std::vector<springai::AIFloat3> GetTerrainRoute(const springai::AIFloat3& from,
        const springai::AIFloat3& to, int cls, float landCost, float waterCost,
        float threatWeight, float maxWaterThreat);
    std::vector<springai::AIFloat3> GetDistributedRoute(const springai::AIFloat3& from,
        const springai::AIFloat3& to,const springai::AIFloat3& axisFrom,const springai::AIFloat3& axisTo,
        int cls,float share,int seats,float tolerance,float spacingWeight,float resourceWeight,
        float depthWeight);
    // D-358: the field's corridor table for the front corridors (coverage_lanes.as).
    // CorridorRevision is 0 until the table exists and changes when it arrives;
    // CorridorsForClass lists a lane class's corridors at least minWidth wide in
    // lateral order along the given axis; CorridorCentre is a corridor's centre
    // line clipped between the projections of from and to, from first; the
    // scalars read the record. All O(corridors) or O(centre vertices).
    int CorridorRevision() const;
    std::vector<int> CorridorsForClass(int cls,const springai::AIFloat3& axisFrom,const springai::AIFloat3& axisTo,float minWidth) const;
    std::vector<springai::AIFloat3> CorridorCentre(int corridor,const springai::AIFloat3& from,const springai::AIFloat3& to) const;
    float CorridorWidth(int corridor) const;
    float CorridorLength(int corridor) const;
    springai::AIFloat3 CorridorChoke(int corridor) const;
    int CorridorAtPoint(int cls,const springai::AIFloat3& p) const;
    // D-359: the routed approach from a point to a corridor's centre (the fork of
    // an assisting seat: from, the field-grid leg, the centre vertex reached), and
    // whether the exact field cell under p is open and connected for the class
    // (INV-237 samples lane segments with it; no snapping). CorridorCentre's two
    // legs are routed the same way, so no published lane crosses a mesa.
    std::vector<springai::AIFloat3> CorridorLink(int corridor,const springai::AIFloat3& from) const;
    bool CorridorOpen(int cls,const springai::AIFloat3& p) const;
    // D-361: the point at a progress (0..1 from side 0) along a corridor's centre; (-1, 0, -1) when none.
    springai::AIFloat3 CorridorPoint(int corridor,float progress) const;
    bool SetFrontLane(const std::vector<springai::AIFloat3>& points,float halfWidth);
    float GetFrontLaneLength() const {return frontLanePath.Length();}
    unsigned GetFrontLaneRevision() const {return frontLaneRevision;}
    float GetFrontLaneWidth() const {return frontLaneWidth;}
    float GetFrontLaneProgress(const springai::AIFloat3& p) const {return frontLanePath.Project({p.x,p.y,p.z}).progress;}
    float GetFrontLaneDistance(const springai::AIFloat3& p) const;
    springai::AIFloat3 GetFrontLanePoint(float distance) const;
    springai::AIFloat3 GetFrontLaneGoal(const springai::AIFloat3& from,float advance) const;
    void SetLaneFrontOptions(float horizon,float memory,float ratio,float margin,float minimumCost);
    void UpdateLaneFront();
    void RecordLaneCombat(const springai::AIFloat3& pos);
    float LimitLaneAdvance(float from,float goal) { return AssessLaneAdvance(from,goal,nullptr); }
    float AssessLaneAdvance(float from,float goal,bool* stale);
    bool LaneWorkAllowed(const springai::AIFloat3& site);
    float LaneCombatDistance(const springai::AIFloat3& from,float memorySeconds);
    int LocalGroundContact(const springai::AIFloat3& from, float radius, float memorySeconds, springai::AIFloat3& position);
    bool KnownEnemyNear(const springai::AIFloat3& from,float radius,float memorySeconds);
    std::string DescribeLaneFront();
    float GetLaneHeldProgress();
    // D-356: coverage.json levers the corridor consumers read (advance per
    // objective query, range slack and base radius of the attack filter, and
    // whether defend groups follow the lane); set once by CoverageLanes::Load.
    void SetFrontLaneOptions(float advance,float rangeSlack,float baseRadius,bool defendFollows) {
        if(std::isfinite(advance)) frontLaneAdvance=std::clamp(advance,0.f,4000.f);
        if(std::isfinite(rangeSlack)) frontLaneRangeSlack=std::clamp(rangeSlack,0.f,4000.f);
        if(std::isfinite(baseRadius)) frontLaneBaseRadius=std::clamp(baseRadius,0.f,10000.f);
        frontLaneDefendFollows=defendFollows;
    }
    float GetFrontLaneAdvance() const {return frontLaneAdvance;}
    float GetFrontLaneRangeSlack() const {return frontLaneRangeSlack;}
    float GetFrontLaneBaseRadius() const {return frontLaneBaseRadius;}
    bool FrontLaneDefendFollows() const {return frontLaneDefendFollows;}
    // Inspection rollout: commanders alone consume the new front corridor.
    // Future army adoption is an explicit script opt-in, independent of data publication.
    bool ArmyFrontLanesEnabled() const {return armyFrontLanesEnabled;}
    void SetArmyFrontLanesEnabled(bool enabled) {armyFrontLanesEnabled=enabled;}
    // D-357: 2D distance from p to the nearest enemy lane end (an enemy start);
    // +inf when none is known. O(enemy starts), used per candidate mex spot.
    float EnemyEndDistance(const springai::AIFloat3& p) const {
        float best=std::numeric_limits<float>::infinity();
        for(const auto& e:enemyEnds) best=std::min(best,p.distance2D(e));
        return best;
    }
    std::vector<springai::AIFloat3> GetUnitTerrainRoute(const CCircuitDef* def,
        const springai::AIFloat3& from, const springai::AIFloat3& to, bool dry,
        float landCost, float waterCost, float threatWeight, float maxWaterThreat, float exitRadius=0.f);

	// --- water
	void PrepareWater() { BuildWater(); }  // idempotent, without lane/beach policy side effects
	float GetWaterSurveyCoverage(int body, int maxAgeFrames);
	springai::AIFloat3 GetWaterScoutGoal(int body, int maxAgeFrames, const springai::AIFloat3& from, int seed);
	int GetWaterEnemyCount(int body);
	int WaterBody(const springai::AIFloat3& pos, bool subDepth) const;   // -1 when none
	bool IsHostileWater(int body, bool subDepth) const;
	void MarkHostileWater(const springai::AIFloat3& pos, float radius);
	bool TorpedoSiteOK(const CCircuitDef* cdef, const springai::AIFloat3& pos, float range, bool onLand) const;
	int AnalyseBeaches(const springai::AIFloat3& centre, float radius);
	int GetBeachCount() const { return (int)beaches.size(); }
	springai::AIFloat3 GetBeachPos(int i) const;
	springai::AIFloat3 GetBeachSeaward(int i) const;
	int GetBeachClass(int i) const;
	float GetBeachHeat(int i) const;
	float GetBeachDepth(int i, float out) const;   // seabed depth this far out along the normal

	// --- lanes (D-127): between both teams' start positions, per movement class
	void ClearLaneEnds() { allyEnds.clear(); enemyEnds.clear(); }
	void AddAllyEnd(const springai::AIFloat3& pos) { allyEnds.push_back(pos); }
	void AddEnemyEnd(const springai::AIFloat3& pos) { enemyEnds.push_back(pos); }
	int AnalyseLanes(int alternatives, float mergeRadius, float threatWeight, float specialistBias = 1.f,
		float highGroundRise = 128.f, float highGroundDetour = 3.f, int highGroundRoutes = 3);
    bool RequestLanes(int alternatives, float mergeRadius, float threatWeight, float specialistBias = 1.f,
        float highGroundRise = 128.f, float highGroundDetour = 3.f, int highGroundRoutes = 3);
    bool IsLanePending() const { return laneJobs.Pending(); }
    int GetLaneRevision() const { return laneRevision; }
    void CancelLaneRequest();
    void BeginLanePostprocess() { lanePostStart = std::chrono::steady_clock::now(); }
    void EndLanePostprocess();
	int GetLaneCount() const { return (int)lanes.size(); }
	int GetLaneClass(int i) const;
	int GetLaneMask(int i) const;      // classes capable of the complete representative path
	void SetCliffDescentParams(int approachClass, float minDrop, float maxRun, float minProgress);
	void SetMountainPathParams(float gradeWeight, float peakTolerance);
    bool IsLaneSpecialist(int i) const;
    void SetSpecialistSpan(float minimum, float fraction);
	void SetMountainShelfParams(float surfaceWeight, float heightWeight);
	void SetCliffPreference(float weight, float qualityTolerance, float heightFraction);
	springai::AIFloat3 GetLaneAscent(int i) const;
	float GetLaneCliffQuality(int i, int end) const;
	springai::AIFloat3 GetLaneDescent(int i) const; // start of a verified access-then-descent route, or -1
	springai::AIFloat3 GetLanePoint(int i, float share) const;   // 0 at our end, 1 at the enemy's
	float GetLaneLength(int i) const;
	float GetLaneWidth(int i) const;   // the narrowest point, for ground lanes
	springai::AIFloat3 GetLaneChoke(int i) const;
	float GetLaneThreat(int i) const;   // mean threat along it (air lanes: enemy AA)
	float GetLaneFront(int i) const;    // share where enemy threat begins, -1 when none
	int GetLaneHeat(int i) const;       // paths merged into it
	bool IsPassable(const springai::AIFloat3& pos, int cls) const;
	// Owner 2026-12-16 (Rock Jungle AI 13: a battlegroup aimed across a lake reachable only by a long bypass):
	// land travel distance in elmos on the lane grid from the nearest of `from`, for lane class cls (8 neighbours,
	// no diagonal corner slip, flat cost per elmo; a start on a closed cell is moved to the nearest open cell
	// within 2 cells). Unreached cells hold FLT_MAX; empty when the grid or class is missing. O(N log N), N cells.
	void LandDistance(const std::vector<springai::AIFloat3>& from, int cls, std::vector<float>& dist) const;
	// The distance field's value at `pos`: its own cell, else the nearest open reached cell within 2 cells plus the
	// step to it. -1 when nothing near it was reached. O(25).
	float LandDistanceAt(const std::vector<float>& dist, const springai::AIFloat3& pos) const;
	// Owner 2026-12-16 (retreat by land): from `from`, `length` elmos down the field (each step to the neighbour
	// nearest its source, no diagonal corner slip), the centre of the cell reached; at the source when it is
	// nearer than `length`. Invalid (x -1) when nothing near `from` was reached. O(length / cell).
	springai::AIFloat3 LandDescend(const std::vector<float>& dist, const springai::AIFloat3& from, float length) const;
	std::vector<springai::AIFloat3> GetLaneRoute(int lane, const springai::AIFloat3& from, int cls) const;

private:
	float navalThreatCost[4] = {}; // surface mobile, submerged, strike aircraft, water static
    struct NavalForce { springai::AIFloat3 pos; float cost; int id, defId, flags, body; int team = -1; };
    std::vector<NavalForce> navalForces;
    std::vector<NavalForce> seaForces;
    struct SeaBlip { springai::AIFloat3 pos, vel; int id, body; };
    std::vector<SeaBlip> seaBlips;
    int seaForceFrame = -100000;
    unsigned int groundPublication = 0, waterWeaponPublication = ~0u;
    int waterWeaponFrame = -100000;
    struct WaterWeapon { springai::AIFloat3 position; float range; };
    std::vector<WaterWeapon> staticWaterWeapons;
    ranged::SpatialIndex staticWaterWeaponIndex;
    bool staticWaterWeaponIndexValid = true;
    float maximumWaterWeaponRange = 0.f;
    int navalForceFrame = -100000;
    // Lazily requested by the AIR safety query only. Real weapon envelopes
    // remain hazardous when a role profile intentionally assigns zero threat.
    struct AirWeapon { springai::AIFloat3 pos; float range; };
    mutable std::vector<AirWeapon> airWeapons;
    mutable int airWeaponFrame = -100000;
    void RefreshAirWeapons() const;
	// Value snapshots, refreshed each second from current ally-visible contacts.
	struct AirContact {
		springai::AIFloat3 pos;
		float cost;
		bool armed = false;
        int id = -1;
	};
	std::vector<AirContact> airContacts;
    struct GroundContact { springai::AIFloat3 pos; float cost; bool economy; int id; int defId;
        int kind = 0; float hazardRange = 0.f; bool inLos = false; }; // D-296: ContactKind flags; LAND reach when armed
    std::vector<GroundContact> groundContacts;
    struct Ghost { springai::AIFloat3 pos; int defId; };
    std::vector<Ghost> ghosts;
    std::unordered_map<int, float> airSpotterSight;
    float maxAirSpotterSight = 0.f;

    std::vector<springai::AIFloat3> navalContacts;
    std::vector<AirContact> allyAssets;
    int allyAssetFrame = -100000;
	struct SChoke {
		springai::AIFloat3 pos, dir;
		float width, heat, share;
	};
	using SLane = lane::Route;
	struct SBeach {
		springai::AIFloat3 pos, seaward;
		int cls;
		float heat;
	};
	using Grid = std::vector<float>;
    Grid observedWaterWeapons; // current weapon coverage, independent of profile threat multipliers
    // D-296 lazy observed ground-weapon coverage (callback thread only).
    // Owner: EnsureGroundHazard; invalidated by groundPublication or margin.
    Grid observedGroundHazard;
    unsigned int groundHazardPublication = ~0u;
    float groundHazardMargin = -1.f;
    void EnsureGroundHazard(float margin);
    std::vector<springai::AIFloat3> UnitTerrainRoute(const CCircuitDef* def,
        const springai::AIFloat3& from, const springai::AIFloat3& to, bool dry,
        float landCost, float waterCost, float threatWeight, float maxWaterThreat,
        const Grid* hazard, float hazardValue, float exitRadius=0.f);
    // D-296: unidentified radar dots are painted into the ground hazard with
    // this conservative radius (default 700, about a T1 turret's range).
    void SetUnknownHazardRange(float range);
    std::vector<springai::AIFloat3> radarDots; // observed unidentified land contacts, per Update
    // Suspicious radar dots (see GetSuspectAirCount).
    struct SuspectAirDef { int defId; float speed, health, cost; };
    struct DotSample { int frame; float x, z, alt, speed, ground, relief; };
    struct DotTrack {
        static constexpr int N = 8;
        DotSample s[N];
        int count = 0, head = 0, seen = -1, state = 0, def = -1;
    };
    struct SuspectAir { springai::AIFloat3 pos, vel; int id, def; bool identified; };
    std::vector<SuspectAirDef> suspectDefs;
    std::unordered_map<int, DotTrack> dotTracks;
    std::unordered_map<int, int> fastDots;   // enemy id -> frame last seen
    std::vector<SuspectAir> suspectAir;
    bool suspectEnabled = false;
    float suspectMinAlt = 45.f, suspectSpeedTol = 0.05f, suspectSteadyTol = 0.08f;
    int suspectMinSamples = 4;
    int TrackRadarDot(const CEnemyUnit* e, int frame);   // returns the dot's state
    int MatchSuspectDef(float speed) const;
    void PruneRadarDots(int frame);
    float unknownHazardRange = 700.f;
    // Raid routes solve on the shared per-class lane grid (no per-definition
    // terrain build). Base surface threat is cached by ThreatMap publication;
    // the hazard overlay is applied per solve, so a new dot is seen at once.
    Grid raidBaseThreat, raidRouteThreat;
    std::vector<char> raidRouteBlocked; // rebuilt with the hazard overlay, retained per AI
    Grid ferryAirThreat;
    std::vector<char> ferryAirBlocked;
    lane::PointWorkspace ferryAirWorkspace;
    std::uint64_t raidBaseVersion = 0;
    lane::PointWorkspace raidRouteWorkspace;
    lane::Settings laneSettings;
    std::shared_ptr<const lane::Terrain> laneTerrain;
    // Synchronous callback-only scratch, never shared with lane workers.
    // Keep terrain alive to prevent pointer ABA; threat publication versions
    // prevent double-buffer ABA. Amphibious observed-weapon overlays remain
    // uncached until all of their mutations have a separate version.
    std::shared_ptr<const lane::Terrain> routeSnapshotTerrain;
    struct RouteSnapshot { Grid threat; std::uint64_t version = 0; lane::PointWorkspace workspace; };
    std::array<RouteSnapshot, 2> routeSnapshots; // surface and air
    Grid amphRouteThreat;
    lane::PointWorkspace amphRouteWorkspace;
    // Const lane joining is owner-thread-only; uniform costs need no threat
    // version. Retain scratch but never cache the mutable route result.
    mutable lane::PointWorkspace laneJoinWorkspace;
    lane::JobGate laneJobs;
    std::shared_ptr<std::atomic<bool>> laneCancel;
    int laneRevision = 0;
    std::chrono::steady_clock::time_point lanePostStart;
    lane::Request CaptureLaneRequest(int alternatives, float mergeRadius, float threatWeight, float specialistBias,
        float highGroundRise, float highGroundDetour, int highGroundRoutes);
    bool StartLaneAnalysis(bool background, int alternatives, float mergeRadius, float threatWeight, float specialistBias,
        float highGroundRise, float highGroundDetour, int highGroundRoutes);
	CWeaponDef* MainWeapon(const CCircuitDef* cdef) const;
	mutable std::unordered_map<int, CWeaponDef*> mainWeapon;   // def id -> its longest-range weapon
	// Owner 2026-11-24: CanEverHit's per-def shot model and its result cache
	// HIGH_ARC: a fixed high-trajectory main cannon; PURSUIT: a trajectoryHeight missile (owner 2026-12-05)
	enum class ShotMode : int { RANGE_ONLY = 0, ARC, HIGH_ARC, LINE, PURSUIT };
	struct ShotModel { ShotMode mode = ShotMode::RANGE_ONLY; float aimFrom = 16.f; float aoe = 0.f; weapon_reach::Ballistics b; weapon_reach::Pursuit p; };
	const ShotModel& MainShotModel(CCircuitDef* cdef);
	std::unordered_map<int, ShotModel> shotModels;
	std::unordered_map<std::uint64_t, std::pair<int, ShotReach>> shotReachCache;   // key -> (until frame, result)
	int shotReachFrame = -1, shotReachFresh = 0, shotReachPurge = 0;
	struct ShotStand { int until = 0; bool found = false; springai::AIFloat3 pos; };
	std::unordered_map<std::uint64_t, ShotStand> shotStandCache;   // owner 2026-12-16 FindShotStand
	int shotStandFrame = -1, shotStandFresh = 0, shotStandPurge = 0;
	mutable std::unordered_map<int, weapon_reach::Ballistics> mainBallistics;   // def id -> its main weapon's range constants (immutable defs)

	void EnsureGrid();
	void BuildWater();
	int Cell(const springai::AIFloat3& pos) const;
	springai::AIFloat3 CellPos(int c) const;
	float CellHeight(int c) const;
	float CellMaxHeight(int c) const;   // the shallowest point: water bodies are conservative
	bool Passable(int from, int to, bool amph) const;
	void BuildPass();
	void Clearance(std::vector<int>& clr, int cls = L_BOT) const;
	void Dijkstra(int start, const Grid& penalty, bool amph, Grid& dist, std::vector<int>& prev) const;
	void Decay(Grid& g, float factor);
	void AddHeat(Grid& g, const springai::AIFloat3& pos, float v);
	float SumHeat(const Grid& g, const springai::AIFloat3& pos, float radius) const;
	void Label(std::vector<int>& body, float minDepth);

	CCircuitAI* circuit;
	int cellSize;
	int gw, gh;
	Grid height, maxHeight;   // per cell: mean and highest point
	Grid surfaceSlope;   // mean engine slope: catches sideways travel along a cliff
    struct UnitTerrain {
        lane::Terrain grid;
        Grid slope;
        std::uint64_t heightRevision = 0;
        int frame = -100000;
    };
    std::unordered_map<int, UnitTerrain> unitTerrain;
    // One callback-thread scratch set per AI, shared across definition/dry keys.
    // Retain allocations, never route results or live obstacle observations.
    Grid unitRouteSlope, unitRouteThreat;
    std::vector<char> unitRouteObstacles;
    lane::PointWorkspace unitRouteWorkspace;
	std::vector<springai::AIFloat3> sources;
	Grid routeHeat, routeShare;
	std::vector<char> lane;
	std::vector<std::vector<int>> routes;   // cells, base first
	std::vector<SChoke> chokes;
	bool analysed;

	int heatCell, hw, hh;
	Grid combat, air;
	int lastDecay;
	float combatHalfLife, airHalfLife;
	float cost[_KIND_SIZE_];
	int count[_KIND_SIZE_];

	std::vector<int> body8, body15;
	std::vector<char> hostile8, hostile15;
	bool waterBuilt;
	// Lazily sampled legal ally sensor maps. Reset on load/reconstruction: a
	// saved claim of control must never substitute for renewed reconnaissance.
	void UpdateWaterSurvey(int body);
	std::vector<std::vector<int>> surveyCells;
	std::vector<int> surveySeen, surveyFrame;
	std::vector<SBeach> beaches;

	std::vector<char> pass[_LANE_CLASSES_];
	std::vector<springai::AIFloat3> allyEnds, enemyEnds;
	std::vector<SLane> lanes;
    lane::Path frontLanePath;
    unsigned frontLaneRevision=0;
    lane::Front laneFront;
    std::vector<int> frontCombatBin; // heat-grid cell -> nearest lane bin; route-owned
    int laneFrontFrame=-1;
    float laneFrontHorizon=0.f,laneFrontMemory=20.f,laneFrontRatio=1.5f,laneFrontMargin=128.f,laneFrontMinimumCost=100.f;
    Grid frontLaneDistance;
    float frontLaneWidth=0.f;
    float frontLaneAdvance=512.f,frontLaneRangeSlack=256.f,frontLaneBaseRadius=1200.f;
    bool frontLaneDefendFollows=false, armyFrontLanesEnabled=false;
};

} // namespace circuit

#endif // SRC_CIRCUIT_TERRAIN_BATTLEANALYSIS_H_
