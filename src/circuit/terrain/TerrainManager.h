/*
 * TerrainManager.h
 *
 *  Created on: Dec 6, 2014
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TERRAIN_TERRAINMANAGER_H_
#define SRC_CIRCUIT_TERRAIN_TERRAINMANAGER_H_

#include "terrain/BlockingMap.h"
#include "terrain/LocalReservations.h"
#include "terrain/AlliedReservations.h"
#include "terrain/BaseLayoutGeometry.h"
#include "terrain/FactoryCorridors.h"
#include "terrain/LayoutRanking.h"
#include "util/BoundedVectorCache.h"
#include "unit/CoreUnit.h"
#include "unit/CircuitDef.h"

#include "AIFloat3.h"

#include <unordered_map>
#include <set>
#include <string>
#include <deque>
#include <functional>
#include <vector>
#include <tuple>
#include <cstdint>
#include <cmath>

namespace terrain {
	struct SArea;
	struct SMobileType;
	struct SImmobileType;
	struct SAreaSector;
	struct SSector;
	struct SAreaData;
}

namespace circuit {

class CCircuitAI;
class IBlockMask;
class IPathQuery;
class IBuilderTask;
class CPathInfo;
class CCircuitUnit;

class CTerrainManager final {  // <=> RAI's cBuilderPlacement
	friend class CFactoryCorridors;  // D-451: owns the corridor state, reads layout internals
public:
	using TerrainPredicate = std::function<bool (const springai::AIFloat3& p)>;

	CTerrainManager(CCircuitAI* circuit, terrain::CTerrainData* terrainData);
	~CTerrainManager();

	void InitAnalyzer();
private:
	CCircuitAI* circuit;
	void ReadConfig();

public:
	static inline int GetTerrainWidth() { return springai::AIFloat3::maxxpos; }
	static inline int GetTerrainHeight() { return springai::AIFloat3::maxzpos; }
	static inline float GetTerrainDiagonal() {
		return sqrtf(SQUARE(springai::AIFloat3::maxxpos) + SQUARE(springai::AIFloat3::maxzpos));
	}
	static inline springai::AIFloat3 GetTerrainCenter() {
		return springai::AIFloat3(GetTerrainWidth() / 2, 0, GetTerrainHeight() / 2);
	}

	void Init();
	void AddBlocker(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, bool isOffset = false);
	void DelBlocker(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, bool isOffset = false);
	bool IsObstruct(const springai::AIFloat3& pos) const;
//	springai::AIFloat3 CheckObstruct(CCircuitUnit* unit) const;
	void AddBusPath(CCircuitUnit* unit, const springai::AIFloat3& toPos, CCircuitDef* mobileDef);
	void DelBusPath(CCircuitUnit* unit);
	springai::AIFloat3 GetBusPos(CCircuitDef* facDef, const springai::AIFloat3& pos, int& outFacing);
	void ResetBuildFrame() { markFrame = -FRAMES_PER_SEC; }
	// TODO: Use IsInBounds test and Bound operation only if mask or search offsets (endr) are out of bounds
	// TODO: Based on map complexity use BFS or circle to calculate build offset
	// TODO: Consider abstract task position (any area with builder) and task for certain unit-pos-area
	springai::AIFloat3 FindBuildSite(CCircuitDef* cdef,
									 const springai::AIFloat3& pos,
									 float searchRadius,
									 int facing,
									 bool isIgnore = false,
									 bool isHighRes = false);
	springai::AIFloat3 FindBuildSite(CCircuitDef* cdef,
									 const springai::AIFloat3& pos,
									 float searchRadius,
									 int facing,
									 TerrainPredicate& predicate,
									 bool isIgnore = false,
									 bool isHighRes = false);
//	springai::AIFloat3 FindSpringBuildSite(CCircuitDef* cdef, const springai::AIFloat3& pos, float searchRadius, int facing);
	void DoLineOfDef(const springai::AIFloat3& start, const springai::AIFloat3& end, CCircuitDef* buildDef,
			std::function<void (const springai::AIFloat3& pos, CCircuitDef* buildDef)> exec) const;  // FillRowOfBuildPos
	springai::AIFloat3 GetRandomMovePosition(CCircuitUnit* unit);

	const SBlockingMap& GetBlockingMap();
	bool IsZoneAlly(const springai::AIFloat3& pos) const;
	void AddZoneOwn(const springai::AIFloat3& pos) { MarkZoneOwn(pos, true); }
	void DelZoneOwn(const springai::AIFloat3& pos) { MarkZoneOwn(pos, false); }
	float SetAllyZoneRange(float range);  // range/radius in elmos

	/*
	 * Reservations (doc/base-layout.md, D-043). A reservation is a footprint the
	 * placement search treats as occupied by everyone except the construction
	 * it was reserved for. TECH asks the native planner for atomic factory
	 * clusters and a rear economy module. FindBuildSite serves a matching
	 * reserved site before it runs the nearest-free spiral, and every other
	 * search flows around the reserved ground. A served reservation is
	 * consumed (its cells unmarked, the pending build's own blocker takes
	 * over); the task hands it back with RestoreReservation if it is
	 * cancelled before construction starts, and forgets it with
	 * FinishReservation once the structure exists.
	 */
	struct SReservation {
		int id;
		CCircuitDef* def;
		springai::AIFloat3 pos;  // snapped build position
		int facing;
		int group;       // 0 = none; ReserveGrid gives every slot of a grid one group
		int untilFrame;  // 0 = until released
		bool consumed;   // served to a task; cells are unmarked (kept marked inside a zone)
		bool armed;      // servable; a held slot is planned but not yet offered (layout phases)
		bool anyReach;   // a static builder def is served regardless of the search anchor
		bool tenant;     // an early def on a successor's ground: forgotten when its structure goes
		int zone;        // 0 = a plain reservation; else the zone it was laid in
		int unitId;      // the structure built on it (zone slots only), 0 = none
		int order;       // deterministic order inside a named group
		bool claimed;    // an exact pinned task owns the slot, before/while it is served
		int serveFails = 0;  // D-108: the engine refused to build on it this often (runtime only); dead at kDeadSlotFails
	};
	static constexpr int kDeadSlotFails = 3;  // D-108: a slot the engine refuses this often is never served again; its ground stays held
	// One footprint. Refuses (-1, logged) off-map, unbuildable, or overlapping ground.
	int ReserveBuilding(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, int ttlFrames = 0, int group = 0);
	// A single reusable slot. Its private zone preserves frame/unit identity after completion.
	int ReservePersistentBuilding(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing);
	int ReservePackedBuilding(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing);
	// Opt-in finite support geometry. Stores slot IDs under key + ".slot.N";
	// rolls back every new slot if the minimum useful footprint cannot fit.
	int PlanNavalSupport(const std::string& key, CCircuitDef* nano, CCircuitDef* factory,
		const springai::AIFloat3& pos, int facing, int maximum, int minimum, float margin);
	bool IsAreaVisible(const springai::AIFloat3& pos, float radius) const;
	bool PlanNavalBerth(const std::string& key, CCircuitDef* cdef, const springai::AIFloat3& pos,
	                    int facing, float length, float margin);
	// Owner 2026-12-15: a berth whose exit lane is sized by the biggest hull the
	// yard builds (hull half-width + clearance each side, `length` straight),
	// and, when escape > 0, whose biggest hull can still sail from the lane end
	// to `escape` elmos from the yard past every structure and reservation.
	bool PlanNavalBerthLane(const std::string& key, CCircuitDef* cdef, const springai::AIFloat3& pos,
	                        int facing, float length, float clearance, float escape);
	bool CanNavalRoute(CCircuitDef* cdef, const springai::AIFloat3& from, const springai::AIFloat3& to);
	void ReleasePersistentBuilding(int id);
	int GetReservationState(int id) const; // -1 absent, 0 free, 1 claimed, 2 framed, 3 complete, 4 dead
	bool IsReservationBuildable(int id) const;
	int GetGroupActivationState(int group) const; // -1 missing, 0 ready, 1 blocked, 2 started
	int GetGroupZone(int group) const;
	int GetZoneActivationState(int zone) const;
	int ReserveClusterEnvelope(int slot, int group);
	bool IsAllyLayoutBlocked(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing) const;
	bool CanReserveArea(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong) const;
	bool IsResourceAreaBlocked(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong) const;
	bool IsAllyLayoutRectBlocked(const int2& c1, const int2& c2) const;
	void ShareSlot(int id);
	void ShareZone(int id);
	// cols x rows footprints of cdef behind frontCentre (the middle of the grid's
	// front edge), rows receding away from `facing`, `gap` cells between them.
	// Slots the terrain refuses are skipped. Returns the group id, 0 if nothing fit.
	int ReserveGrid(CCircuitDef* cdef, const springai::AIFloat3& frontCentre, int facing, int cols, int rows, int gap, int ttlFrames = 0);
	bool PlanMexCluster(const std::string& name, CCircuitDef* def, const springai::AIFloat3& origin, int facing, int cols, int rows);
	// A nano block tight against the back of a factory footprint (built or reserved).
	int ReserveNanoBlockAt(CCircuitDef* nanoDef, CCircuitDef* facDef, const springai::AIFloat3& facPos, int facing, int cols, int rows, int gap);
	bool CanReserveNanoBlockAt(CCircuitDef* nanoDef, CCircuitDef* facDef, const springai::AIFloat3& facPos, int facing, int cols, int rows, int gap);
	// The same behind a standing factory: position and facing read from the unit.
	int ReserveNanoBlock(CCircuitUnit* factory, CCircuitDef* nanoDef, int cols, int rows, int gap);
	// Dry run of ReserveBuilding: would it be accepted? No marks, no log.
	bool CanReserveBuilding(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing);
	// Lolcannon site clearing (owner 2026-11-24): what keeps cdef's footprint at pos from being
	// reserved once our structures ownIds are reclaimed and (allyStructuresGo) every allied structure
	// on it is gone; "" = nothing (the engine's own ground test is left to the real reserve, since the
	// structures still stand). allyDefs gets "name:id" of each allied structure over it (comma list).
	// Reclaim never frees reserved ground: layout zones, reservations and lanes are reported.
	std::string ClearedReserveBlock(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing,
		const std::vector<int>& ownIds, bool allyStructuresGo, std::string& allyDefs);
    springai::AIFloat3 CanonicalBuildPosition(const CCircuitDef* cdef, const springai::AIFloat3& pos, int facing) const;
    bool IsAlliedSpaceFree(const CCircuitDef* cdef, const springai::AIFloat3& pos, int facing) const;
    bool StrictReservationAllowed(int id) const;
    int NextSupportSlot(CCircuitUnit* builder, const CCircuitDef* def, int group, const springai::AIFloat3& seed, int budget);
    int PackReachable(CCircuitUnit* builder, const CCircuitDef* def, int zone, int supportGroup,
        int facing, const springai::AIFloat3& seed, int budget);
    int ReserveCoastalSupport(CCircuitUnit* builder, const CCircuitDef* support, int zone, int group,
        const springai::AIFloat3& anchor, float radius, int budget, int maximum);
	// Fraction of a rectangle - centred at `centre`, halfAcross to each side of
	// `facing`, halfAlong forward and back - on which cdef could be placed now:
	// in the map, not blocked or reserved, terrain-typed for it and accepted
	// by the engine. Probed every 32 elmos. A plan is laid where this is
	// highest, so the nano block keeps open ground on both sides.
	float BuildableFraction(CCircuitDef* cdef, const springai::AIFloat3& centre, float halfAcross, float halfAlong, int facing);
	void ReleaseReservation(int id);
	void ReleaseGroup(int group);
	bool IsReserved(const springai::AIFloat3& pos) const;
	int GetReservationCount(CCircuitDef* cdef) const;  // unconsumed
    // Callback-local view, invalidated by reservation mutation. Script copies
    // IDs and rechecks live state; no iterator may escape the callback.
    const std::set<int>& GetScopedReservationIds(int zone, int group, const CCircuitDef* def) const;
	// Handshake with IBuilderTask: a FindBuildSite that served a reserved site
	// leaves the reservation's id and facing here for the caller to take.
	int TakeReservedId() { const int id = lastReservedId; lastReservedId = -1; return id; }
	int TakeReservedFacing() { const int f = lastReservedFacing; lastReservedFacing = -1; return f; }
	void RestoreReservation(int id);  // task cancelled before construction: hold the ground again
	void FinishReservation(int id, int unitId = 0);   // construction started: forget a plain slot, remember a zone slot's unit
	bool ClaimReservation(int id);
	void UnclaimReservation(int id);
	// Serve a reservation only within this distance of the search anchor;
	// 0 = any distance, so a planned site wins wherever the builder stands.
	float reservationMatchRadius = 0.f;

	/*
	 * Layout (doc/layout-design.md, D-060). Zones and corridors are rectangles
	 * of cells held RESERVED for the life of the plan. A zone is laid with
	 * bands (grids of one def, LayBand) whose slots are served like any
	 * reservation while armed; a corridor is never laid, so nothing of ours is
	 * placed on it. A slot served inside a zone keeps its cells marked (the
	 * structure's own blocker takes over on top), and when the structure goes
	 * the cells are marked again (DelBlocker), so zone ground never leaks to
	 * the spiral. A final def's slot is restored when its structure dies; a
	 * tenant's slot is forgotten, the ground going to the successor band.
	 * High-level factory/module plans add named groups and exact slot order.
	 * All of it is inert unless JSON permits it and TECH opts in.
	 */
	bool layoutEnabled = false;
	bool SetLayoutEnabled(bool enabled);
	bool IsLayoutEnabled() const { return layoutEnabled; }
	bool IsLayoutConfigured() const { return layoutConfigured; }
    // Ordinary-placement participation, independent of planned-layout policy.
    void SetBuildSiteReservations(bool enabled);
    bool ReserveBuildSite(int& claim, CCircuitDef* def, const springai::AIFloat3& pos, int facing);
    void ReleaseBuildSite(int& claim);
    void ObserveBuildStructure(CCircuitUnit* unit);
    void ForgetBuildStructure(int unitId);
    bool buildSiteReservations = false;
	// Script policy: own FRONT lane, otherwise nearest reachable published FRONT lane.
	// The mechanism lives in CFactoryCorridors (D-451); these forward to it.
	void SetFactoryCorridorPolicy(bool enabled, bool ownLane) { factoryCorridors.SetPolicy(enabled, ownLane); }
	void SetFactoryCorridorExempt(int def) { factoryCorridors.SetExemptDef(def); }
	void SetFactoryCorridorRequired(int def, float laneFraction) { factoryCorridors.SetRequiredDef(def, laneFraction); }
	void SetFactoryCorridorOptions(int liveProbes, int backgroundProbes, int visits,
			float goalStart, float goalEnd, float laneWaitSeconds) {
		factoryCorridors.SetOptions({liveProbes, backgroundProbes, visits, goalStart, goalEnd, laneWaitSeconds});
	}
	void SetFactoryLane(int team, const std::vector<springai::AIFloat3>& points) { factoryCorridors.SetLane(team, points); }
	bool EnsureFactoryCorridor(CCircuitDef* def, const springai::AIFloat3& pos, int facing, bool planning = false) {
		return factoryCorridors.Ensure(def, pos, facing, planning);
	}
	struct SZone {
		int id;
		int2 c1, c2;   // cell rectangle [c1, c2)
		bool corridor;
		int cells;     // cells it holds (the free ones at reserve time)
	};
	// A rectangle centred at `centre`, halfAcross to each side of `facing`,
	// halfAlong forward and back. Free cells are marked, blocked ones are
	// holes. Returns the zone id, 0 when nothing could be marked.
	int ReserveZone(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong, bool corridor);
    void SetLayoutPriority(int priority);
    bool PlanEconomySpine(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor,
        CCircuitDef* converter, const springai::AIFloat3& origin, int facing,
        int maximumRows, int serviceDepth, int candidateLimit, float searchRadius, float neighbourClearance, int reactorLimit,
        const std::vector<springai::AIFloat3>& preferences, float preferenceRadius);
    int RestoreSpineSupport(const std::string& name, const CCircuitDef* nano, int budget, int retryFrames);
    // FRONT mini eco pad (owner 2026-12-02): blueprint search, restore of blocked blueprint slots,
    // and a scoped reservation inside a zone (a fusion in a reactor bay).
    bool PlanEconomyPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor, CCircuitDef* converter,
        const springai::AIFloat3& origin, int facing, int shapes, int converters, int convLayers, int minReactors,
        int minSupport, int candidateLimit, float searchRadius, float neighbourClearance,
        const std::vector<springai::AIFloat3>& preferences, float preferenceRadius);
    int RestoreEconomyPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor, CCircuitDef* converter, int budget);
    int ReserveInZone(CCircuitDef* def, const springai::AIFloat3& pos, int facing, int zone, int group);
    // AIR eco pad v13 (owner 2026-12-04): partial-fit pad search, its stored blueprint, restore of sites
    // whose ground came free, and the reclaim rule for transitory or allied structures on a site.
    bool PlanAirEcoPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor, CCircuitDef* converter,
        const springai::AIFloat3& origin, int facing, int minRows, int maxRows, int reactors, int converters,
        int candidateLimit, float searchRadius, float neighbourClearance, float clearCost, int reactorLead, int converterLead);
    int AirEcoPadSite(const std::string& name, int index, springai::AIFloat3& pos, int& slot, int& zone, CCircuitDef* def);
    int RestoreAirEcoPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor, CCircuitDef* converter, int budget,
        int reactorLead, int converterLead);
    bool IsAirPadClearableKind(CCircuitDef* def, float clearCost) const;
    bool IsAirPadSiteClearable(CCircuitDef* def, const springai::AIFloat3& pos, int facing, float clearCost);
    int NextRefilledSupportSlot(CCircuitUnit* builder, const CCircuitDef* def, int group, int budget);
	// D-343 (SEA): as ReserveZone, but a rectangle touching a teammate's
	// reservation is shrunk until it touches none instead of being refused.
	// The zone never covers allied ground (INV-088).
    int ReserveClearingZone(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong);
    int ReserveClearingBuilding(CCircuitDef* def, const springai::AIFloat3& pos, int facing, int zone);
	int ReserveZoneAroundAllies(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong);
    // Read-only world-space bounds; upper corner is exclusive, -1 if absent.
    springai::AIFloat3 GetZoneCorner(int id, bool upper) const;
	// D-072: would this footprint cut the zone's free cells into a pocket no unit could leave?
	bool LeavesPocket(int zone, CCircuitDef* cdef, const springai::AIFloat3& pos, int facing) const;
	// D-343: can `hull` still sail between two points past every structure and
	// every reserved footprint (own slots, allied slots)? Zone envelopes and
	// exit corridors are open water. Bounded local window; planning-time only.
	bool IsNavalPathClear(CCircuitDef* hull, const springai::AIFloat3& from, const springai::AIFloat3& to) const;
	// D-343: true when terrain lets `hull` through but reservations do not.
	bool IsNavalPathReservationBlocked(CCircuitDef* hull, const springai::AIFloat3& from, const springai::AIFloat3& to) const;
	// D-343: two bits per finished own/allied naval yard near `centre` (forward
	// lane, rear) set when reservations, not terrain, cut the flagship's path
	// from its exit mouth. Compare before/after a new reservation.
	int NavalYardBlockMask(CCircuitDef* hull, const springai::AIFloat3& centre, float radius,
		float exitLength, float lane, float rear);
	bool NavalPath(CCircuitDef* hull, const springai::AIFloat3& from, const springai::AIFloat3& to, bool withReservations) const;
	// Owner 2026-12-15: can `hull` sail from `mouth` to `radius` elmos from
	// `centre` (out of the base)? IsNavalEscapeBlocked: terrain lets it out but
	// structures or reservations do not. One bounded window; planning-time only.
	bool NavalEscape(CCircuitDef* hull, const springai::AIFloat3& mouth, const springai::AIFloat3& centre,
		float radius, bool withReservations) const;
	bool IsNavalEscapeBlocked(CCircuitDef* hull, const springai::AIFloat3& mouth, const springai::AIFloat3& centre,
		float radius) const;
	// Owner 2026-12-15 (8 Horses arena): NavalEscape(withReservations) and the
	// route it found, as cell centres from the mouth out to `radius`.
	bool NavalEscapeRoute(CCircuitDef* hull, const springai::AIFloat3& mouth, const springai::AIFloat3& centre,
		float radius, std::vector<springai::AIFloat3>& route) const;
	// Zones along `route` (squares of half-size `half` every 64 elmos), owned
	// by zone `exit`: ReleaseZone(exit) releases them too. Returns the count.
	int ReserveEscapeRoute(int exit, const std::vector<springai::AIFloat3>& route, float half);
	void ReleaseEscapeRoute(int exit);
	int HoldNavalEscapeRoute(const std::string& key, float clearance, float escape);
	// Lets SEA's own escape-checked eco planning see through the route for one
	// search. Returns the zones released.
	int ReleaseNavalEscapeRoute(const std::string& key);
	// D-343: the nearest finished naval factory (own or allied) within radius,
	// or (-1, 0, -1).
	springai::AIFloat3 NearestFriendlyNavalYard(const springai::AIFloat3& pos, float radius);
	bool IsNavalFactoryDef(CCircuitDef* def) const;
	// A corridor in front of a standing factory: its width plus `margin` each
	// side, `length` forward from its front edge (the engine sends new units
	// out through the front). Returns the corridor's zone id, 0 if none.
	int ReserveExitCone(CCircuitUnit* factory, float length, float margin);
	void ReleaseZone(int id);
	bool IsZoneClear(int id) const;  // no structure on any of its cells
	// A grid of cdef inside a zone: every slot on the zone's cells, none on a
	// structure or another slot. Idempotent - a slot that already exists (same
	// def, same position) is not duplicated, so a successor band may be laid
	// again as its tenants' ground clears. group 0 = a new group, else the
	// slots join that group. Returns the group, 0 when nothing was placed and
	// no group was given.
	int LayBand(int zone, CCircuitDef* cdef, const springai::AIFloat3& frontCentre, int facing, int cols, int rows, int gap,
			bool armed, bool anyReach, bool tenant, int group = 0);
	void ArmGroup(int group, bool armed);
	void ReleaseUnconsumed(int group);  // tenants no longer wanted: unserved slots go, built ones stay
	int GetGroupCount(int group, bool unconsumedOnly) const;
	int NextSlot(int group, const springai::AIFloat3& anchor) const;   // nearest armed unconsumed slot, -1 = none
	int NextBuilt(int group, const springai::AIFloat3& anchor) const;  // nearest slot whose structure stands, -1 = none
	springai::AIFloat3 GetReservationPos(int id) const;
	int GetReservationFacing(int id) const;
	// D-116: the engine refused this slot kDeadSlotFails times; it is never served
	// again (its ground stays held), so a plan pinned to it must choose new ground
	bool IsSlotDead(int id) const;
	// D-116: the engine's own build test for a snapped build position (the
	// reservation checks ask it, so no plan holds ground the engine refuses)
	bool IsEngineBuildable(CCircuitDef* cdef, const springai::AIFloat3& buildPos, int facing) const;
	CCircuitUnit* GetReservationUnit(int id) const;
	// Share of the rectangle whose slope is at most maxSlope (engine units, 1 - cos).
	float FlatFraction(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong, float maxSlope) const;
	// A builder task calls this right before its FindBuildSite: only then may a
	// search serve a reservation (CR-002: a movement, pylon or terraform search
	// must never consume a planned slot it cannot own). id >= 0 pins the search
	// to that slot (a routed builder's task).
	void BeginReservedSearch(int pinnedId, bool required, int facingFilter = -1) {
		reservationSearch = true;
		pinnedReservation = pinnedId;
		pinnedReservationRequired = required;
		reservationFacingFilter = facingFilter;
	}
	// D-459: the walking budget is a district-planning test only
	// (PlanFactoryDistrict's travelSeconds); serving a reserved slot does not walk-test.
	bool WithinBuildTravel(CCircuitUnit* builder, const springai::AIFloat3& site, float seconds);
	// C3 (D-453): the three factory placement paths a role may turn off.
	// Activation: a lander factory task takes a layout reservation up front.
	void SetFactoryReservationOnActivate(bool value) { SetLayoutPolicy(kFactoryActivateKey, factoryReservationOnActivate, value); }
	// Flush packing: a factory stands flush against the construction turrets.
	void SetFactoryFlushPacking(bool value) { SetLayoutPolicy(kFactoryFlushKey, factoryFlushPacking, value); }
	void SetProtectSupportRows(bool value) {
		if (protectSupportRows != value) ++packingRevision;
		SetLayoutPolicy(kProtectSupportRowsKey, protectSupportRows, value);
	}
	// Direct site: an explicit request position is used as-is when buildable.
	void SetFactoryDirectSite(bool value) { SetLayoutPolicy(kFactoryDirectKey, factoryDirectSite, value); }
	bool IsFactoryReservationOnActivate() const { return factoryReservationOnActivate; }
	bool IsFactoryFlushPacking() const { return factoryFlushPacking; }
	bool IsFactoryDirectSite() const { return factoryDirectSite; }
	// D-460 (KI-743): the point a FRONT or TACTICAL factory faces toward (its
	// lane, or the nearest enemy start before the lane exists). An invalid
	// point (x < 0) leaves the native facing search unchanged for other roles.
	void SetFactoryFacingGoal(const springai::AIFloat3& goal);
	void SetFactoryFacingAdvance(float value);
	springai::AIFloat3 GetFactoryFacingGoalAt(const springai::AIFloat3& site) const;
	const springai::AIFloat3& GetFactoryFacingGoal() const { return factoryFacingGoal; }
	// D-460: serve a planned slot for this def with its own facing, before a
	// facing-filtered search can pass it over. Sets the reserved id/facing.
	springai::AIFloat3 FindPlannedSite(CCircuitDef* cdef, const springai::AIFloat3& pos, TerrainPredicate& predicate);
	// D-460 (KI-744): metal and geothermal ground kept clear of roads: the
	// extractor footprint plus a margin, marked once in Init.
	bool IsResourceKeepOut(int x, int z) const {
		return !resourceKeepOut.empty() && resourceKeepOut[std::size_t(z) * blockingMap.columns + x] != 0;
	}
	// D-460 (KI-744): the FRONT seat's lane road (empty clears it).
	void SetFactoryLaneRoad(const std::vector<springai::AIFloat3>& points, CCircuitDef* widthDef) {
		factoryCorridors.SetRoad(points, widthDef);
	}
	bool PlanFactoryPair(const std::string& name, CCircuitDef* firstFactory, CCircuitDef* secondFactory,
			CCircuitDef* nanoDef, const springai::AIFloat3& base, int facing, int sideOffsetCells, int forwardOffsetCells);
	int AcquireFactoryReservation(CCircuitDef* factoryDef);
	// Returns 0 on failure, 1 for a T1 core, 2 for a reserved T1/T2 district.
	// B6: tries support rows maxRows..1 internally; the chosen count is saved
	// as <name>.rows. Exit and travel are tested once per site.
	int PlanFactoryDistrict(const std::string& name, CCircuitDef* firstFactory, CCircuitDef* secondFactory,
			CCircuitDef* nanoDef, const springai::AIFloat3& rear, int facing,
			int maxRows, bool allowCompact, CCircuitUnit* builder, float travelSeconds);
	bool PlanAirFactoryCluster(const std::string& name, CCircuitDef* firstFactory, CCircuitDef* repeatedFactory,
			CCircuitDef* nanoDef, const springai::AIFloat3& origin, int facing, int count, int columns, int firstNanos,
			bool centerFirst = false, bool centerRepeated = false);
	bool PinLayoutTask(IBuilderTask* task, const std::string& groupName, CCircuitUnit* builder);
	bool PinFactoryNanoTask(IBuilderTask* task, CCircuitUnit* builder);
	int GetFactoryNanoAvailable() const;
	int GetFactoryNanoActive() const;
	bool HasLayoutGroup(const std::string& name) const;
    int GetNamedLayoutGroup(const std::string& name) const { return GetLayoutGroupId(name); }
    float GetBuildingBlastRadius(const CCircuitDef* def) const;
    int ReserveIsolatedBuilding(const std::string& name, CCircuitDef* def,
            const springai::AIFloat3& pos, int facing, const std::string& protectedPrefix, float margin);
    bool ReleaseUnusedLayout(const std::string& name);
    int PlanFactoryCluster(const std::string& name, CCircuitDef* factory, CCircuitDef* nano,
        const springai::AIFloat3& centre, int facing, int columns, int rows);
	int GetLayoutGroupTotal(const std::string& name) const;
	int GetLayoutGroupBuilt(const std::string& name) const;
	int GetLayoutGroupStarted(const std::string& name) const;
	int GetLayoutGroupAvailable(const std::string& name) const;
	int GetLayoutInt(const std::string& name, int fallback = 0) const;
	springai::AIFloat3 GetLayoutGroupCenter(const std::string& name) const;
	void SetLayoutInt(const std::string& name, int value) { layoutInts[name] = value; }
	// Turret box (D-063): one footprint of cdef packed inside a zone, on the
	// cells nearest to any slot of nanoGroup (the invisible turrets, built or
	// not), no farther than maxReach from the nearest one (0 = that def's own
	// build distance) and no nearer than minNanoDist to any; ties go to the
	// candidate nearest `anchor` (the factory line). Returns the reservation
	// id, armed and any-reach, in `group`; -1 when nothing fits.
	int PackNearGroup(int zone, CCircuitDef* cdef, int nanoGroup, int facing, const springai::AIFloat3& anchor,
			float maxReach, float minNanoDist, int group);
	// D-073: the free footprint of cdef inside the zone that the most slots
	// of nanoGroup (standing or planned) reach within `reach`, front first
	// among equals (the zone's forward side along `facing`), then nearest a
	// slot. PickMost is the dry run (score, position); PackNearGroupMost
	// reserves it like PackNearGroup and returns the id, -1 when none.
	// D-085: served slots (a turret stands or is being built) count SERVED_SLOT_WEIGHT
	// times a planned one; among equals the candidate nearest `seed` (where the
	// block grows from) wins, so the lab stands where the turrets are or will be first.
	int PickMost(int zone, CCircuitDef* cdef, int nanoGroup, int facing, float reach, float flush, const springai::AIFloat3& seed, springai::AIFloat3& outPos) const;  // D-095: flush = LayoutLabFlushElmos
	// D-074: is the ground in front of a factory placed at pos (its exit,
	// `length` deep, the footprint's width plus `margin` each side) free of
	// standing structures and of planned slots? A factory is never placed
	// where anything stands or will stand in its exit.
	bool IsExitClear(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, float length, float margin) const;
	// Owner 2026-12-08 (Swirly Rock, TECH AI 8's gantry 9593 faced down a cliff): for a gantry
	// (techlevel >= 3), can its largest ground units (every move type at the biggest footprint
	// among its build options) walk from the door to `length` ahead on the 16-elmo slope map,
	// a ramp at least the unit's width, without going round behind it? Other factories: true.
	// IsExitClear calls it. O(lane cells) when the lane is all walkable, else one bounded flood
	// per move type over the lane plus `length` to each side (~1,000 cells for 320 elmos).
	bool IsExitWalkable(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, float length) const;
	// D-096: the cells a factory's exit lane covers (IsExitClear's rectangle)
	bool ExitLaneCells(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, float length, float margin, int2& c1, int2& c2) const;
	// IsExitClear's cell test over any lane rectangle: no standing structure,
	// resource spot or planned footprint inside.
	bool IsLaneCellsClear(const int2& c1, const int2& c2) const;
	bool PlanNavalBerthEx(const std::string& key, CCircuitDef* cdef, const springai::AIFloat3& pos,
		int facing, float length, float margin, float clearance, float escape);
	// The local water window NavalPath and NavalEscape flood (D-343).
	bool NavalWindow(CCircuitDef* hull, int x1, int z1, int x2, int z2, bool withReservations,
		std::vector<char>& open, int& clearance) const;
	// D-096: the exit lanes of every planned and standing factory of the layout;
	// nothing is packed into one
	std::vector<layout_rank::CellRect> FactoryExitLanes() const;
	// D-096: INV-018 - own structures (not mobile) whose footprint stands in the factory's exit lane
	int CountStructuresInExit(CCircuitUnit* factory) const;
	int GetBuildingFacing(CCircuitUnit* unit) const;
	int PackNearGroupMost(int zone, CCircuitDef* cdef, int nanoGroup, int facing, float reach, float flush, int group, const springai::AIFloat3& seed);
	// slots of a group (standing or planned) within radius of pos
	int CountGroupSlotsWithin(int group, const springai::AIFloat3& pos, float radius) const;
	// slots of a group that reach every slot of two other groups (Owner 2026-12-15)
	int CountGroupSlotsReachingGroups(int group, int targetA, int targetB, float reach) const;
	bool IsNavalEscapeClear(CCircuitDef* hull, const springai::AIFloat3& mouth, const springai::AIFloat3& centre, float radius) const;
	// The dry run of PackNearGroup: would a footprint fit? Nothing is marked.
	bool CanPackNearGroup(int zone, CCircuitDef* cdef, int nanoGroup, int facing, float maxReach, float minNanoDist);
	int PackNearBuiltPower(int zone, CCircuitDef* cdef, int nanoGroup, int facing,
			const springai::AIFloat3& anchor, float margin);
	// D-066: the experimental system's placement when no planned slot was
	// served: the free footprint of cdef nearest to `pos` within `radius`
	// (cell-exact, deterministic, the def's block mask respected), reserved
	// and served to the asking task like a planned slot. -RgtVector when none.
	springai::AIFloat3 PackNearPoint(CCircuitDef* cdef, const springai::AIFloat3& pos, float radius, int facing, TerrainPredicate& predicate);
	// D-064: a point on the circle of `radius` around `site`, nearest the
	// unit's side, on cells no structure holds (planned ground is walkable)
	// and inside the unit's movement area; -RgtVector when none of sixteen.
	springai::AIFloat3 FindApproachPoint(CCircuitUnit* unit, const springai::AIFloat3& site, float radius);
	// D-091: the nearest point to `around` within maxRadius where `cargo` can stand:
	// its own move type reaches it (no water for a bot), no structure or reserved
	// footprint covers it, and it is at least `avoidRadius` from every point in
	// `avoid` (spots the engine already refused). -RgtVector when none.
	springai::AIFloat3 FindDropSpot(CCircuitUnit* cargo, const springai::AIFloat3& around, float maxRadius,
			const std::vector<springai::AIFloat3>& avoid, float avoidRadius, float maxSurfaceThreat = -1.f, float maxAirThreat = -1.f,
			bool walkOnly = false);
	// 12-02 (constructor 21584 never left its lab pad: every spot near a TECH lab
	// was planned ground, so the strict search found none and nothing moved it):
	// where a ground unit on factory `factory`'s yard walks to, out the door and
	// to the side of the exit lane. Strict first (no structure or planned ground),
	// then walkOnly (planned ground is walkable), then the bare lane-side point
	// when the unit's move area reaches it. -RgtVector when none.
	springai::AIFloat3 FindYardExit(CCircuitUnit* unit, CCircuitUnit* factory, int frame);
	// The factory whose yard (footprint plus the 6-square lane in front of the
	// door) holds `unit`, or nullptr. Our own finished factories only.
	CCircuitUnit* FactoryYardOf(CCircuitUnit* unit, int frame);
	// Nearest unconsumed, unclaimed slot of a group, armed or held (a pinned
	// task may take a held slot; NextSlot serves the armed ones only).
	int NextSlotAny(int group, const springai::AIFloat3& anchor) const;
	// D-077: the next unconsumed, unclaimed slot of a group growing outward from
	// centre: the first is the one nearest centre; every later one is the slot
	// nearest a consumed slot of the group, ties broken towards centre, so the
	// turrets form one connected cluster around the layout's middle.
	int NextSlotConnected(int group, const springai::AIFloat3& centre) const;
	// "kind:def:x:z:facing:w:d:state;..." for the widget overlay (cells of 16 elmos).
	std::string DescribeLayout() const;
	// Overlay only: queued build jobs that hold no reservation (state i), so the Blueprints tab
	// shows every site a role is trying to take, not only its registry slots. Capped at maxEntries.
	std::string DescribeBuildIntents(int maxEntries) const;
	// Everything of the layout goes: reservations, zones, marks, the flag (a role switch).
	void ResetLayout();
	// Save/load of the whole layout state (CR-003); called by CBuilderManager
	// before its tasks so their reservation ids resolve.
	void SaveLayout(std::ostream& os) const;
	void LoadLayout(std::istream& is);

	bool ResignAllyBuilding(CCircuitUnit* unit);

	void ApplyAuthority();

private:
	int markFrame;
	struct SStructure {
		ICoreUnit::Id unitId;
		CCircuitDef* cdef;
		springai::AIFloat3 pos;
		int facing;
	};
	std::deque<SStructure> markedAllies;  // sorted by insertion
	void MarkAllyBuildings();

	struct SSearchOffset {
		int dx, dy;
		int qdist;  // dx*dx + dy*dy
	};
	using SearchOffsets = std::vector<SSearchOffset>;
	struct SSearchOffsetLow {
		SearchOffsets ofs;
		int dx, dy;
		int qdist;  // dx*dx + dy*dy
	};
	using SearchOffsetsLow = std::vector<SSearchOffsetLow>;
	static const SearchOffsets& GetSearchOffsetTable(int radius);
	static const SearchOffsetsLow& GetSearchOffsetTableLow(int radius);
	springai::AIFloat3 FindBuildSiteLow(CCircuitDef* cdef,
										const springai::AIFloat3& pos,
										float searchRadius,
										int facing,
										TerrainPredicate& predicate);
	springai::AIFloat3 FindBuildSiteByMask(CCircuitDef* cdef,
										   const springai::AIFloat3& pos,
										   float searchRadius,
										   int facing,
										   IBlockMask* mask,
										   TerrainPredicate& predicate);
	// NOTE: Low-resolution build site is 40-80% faster on fail and 20-50% faster on success (with large objects). But has lower precision.
	springai::AIFloat3 FindBuildSiteByMaskLow(CCircuitDef* cdef,
											  const springai::AIFloat3& pos,
											  float searchRadius,
											  int facing,
											  IBlockMask* mask,
											  TerrainPredicate& predicate);

	int allyZoneCells;  // side of a square
	SBlockingMap blockingMap;
	std::string resourceLayout; // immutable resource footprints, local blueprint export only
	std::map<int, SReservation> reservations;
	local_layout::Reservations localReservations;
	mutable uint64_t localOracleQueries = 0;
	mutable uint64_t localOracleMismatches = 0;
	void IndexLocalSlot(int id);
	std::map<std::string, int> layoutGroups;
	std::vector<layout_rank::CellRect> coreRects;  // D-493: the TECH core's footprints
	struct ExitMovementFacts { int mobile; float halfWidth, slope, depth; bool hover; };
	// Immutable definition facts only. Ownership is this terrain manager;
	// terrain connectivity/height/slope are always read from current buffers.
	std::unordered_map<int, std::vector<ExitMovementFacts>> factoryExitFacts;
	const std::vector<ExitMovementFacts>& FactoryMovementFacts(CCircuitDef* factory);
	bool FactoryExitTerrainUsable(const std::vector<ExitMovementFacts>& facts, const springai::AIFloat3& from, const springai::AIFloat3& to);
	CFactoryCorridors factoryCorridors{*this};  // D-451: stores only this reference at construction
	bool FactoryCorridorBlocked(const int2& a, const int2& b) const { return factoryCorridors.Blocked(a, b); }
	mutable std::unordered_map<int, float> buildingBlastRadii;
	bool FactoryExitUsable(const base_layout::FactoryCluster& cluster, CCircuitDef* factory);
	static constexpr const char* kFactoryActivateKey = "policy.layout.factory_activate";
	static constexpr const char* kFactoryFlushKey = "policy.layout.factory_flush";
	static constexpr const char* kProtectSupportRowsKey = "policy.layout.protect_support_rows";
	bool protectSupportRows = false;
	static constexpr const char* kFactoryDirectKey = "policy.layout.factory_direct";
	static constexpr const char* kFacingGoalXKey = "policy.layout.facing_goal_x";
	static constexpr const char* kFacingAdvanceKey = "policy.layout.facing_advance";
	float factoryFacingAdvance = 0.f;
	static constexpr const char* kFacingGoalZKey = "policy.layout.facing_goal_z";
	springai::AIFloat3 factoryFacingGoal{-1.f, 0.f, -1.f};  // x < 0: none
	std::vector<std::uint8_t> resourceKeepOut;  // blocking cells, 1 = keep roads off
	void MarkResourceKeepOut(const springai::AIFloat3& centre, int xSquares, int zSquares);
	void SetLayoutPolicy(const char* key, bool& field, bool value) { field = value; layoutInts[key] = value ? 1 : 0; }
	void SavePlacementPolicy();  // after the named-state map is cleared
	void LoadPlacementPolicy();  // after load; reads the PR #51 keys as aliases
	std::map<std::string, int> layoutZones;
	std::map<std::string, int> layoutInts;
	int nextReservationId = 1;
	int nextGroupId = 1;
	int lastReservedId = -1;
	int lastReservedFacing = -1;
	bool ReservationCells(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, int2& c1, int2& c2) const;
	bool IsReservationFree(const int2& c1, const int2& c2) const;
	bool IsResourceFootprintBlocked(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing) const;
	bool IsResourceBuildingSite(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing) const;
	void MarkReservation(const int2& c1, const int2& c2, bool mark);
	void ExpireReservations();
	std::map<int, SZone> zones;
	int nextZoneId = 1;
	std::vector<unsigned short> zoneMap;  // cell -> zone id, 0 = none
	int pinnedReservation = -1;
	bool pinnedReservationRequired = false;
	bool reservationSearch = false;   // set by BeginReservedSearch, consumed by the next FindBuildSite
	int reservationFacingFilter = -1; // one-shot; opening SEA search must test the actual exit facing
	bool factoryReservationOnActivate = true, factoryFlushPacking = true, factoryDirectSite = true;
	std::vector<std::pair<float, SReservation*>> reservedCandidates;  // FindReservedSite scratch
	bool layoutRefusalLogged = false;
	bool layoutConfigured = false;
	bool factoryLineReady = false;
	int factoryLineFacing = 0;
	base_layout::Point factoryRearCentre;
	int factoryLineLeft2 = 0;
	int factoryLineRight2 = 0;
	CCircuitDef::Id layoutNanoDefId = -1;
	int nextFactoryCluster = 1;
	bool RectCells(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong, int2& c1, int2& c2) const;
	bool IsRectFree(const base_layout::Rect& rect) const;
	int ReserveExactZone(const std::string& name, const base_layout::Rect& rect, bool corridor);
	int EnsureLayoutGroup(const std::string& name);
	int GetLayoutGroupId(const std::string& name) const;
	int GetNextLayoutSlot(const std::string& name, CCircuitUnit* builder, CCircuitDef* buildDef);
	int GetNextLayoutSlot(int group, CCircuitUnit* builder, CCircuitDef* buildDef);
	std::vector<int> GetCompletedFactoryNanoGroups() const;
	bool CanReserveFactoryCluster(const base_layout::FactoryCluster& cluster,
			CCircuitDef* factoryDef, CCircuitDef* nanoDef);
	bool ReserveFactoryCluster(const std::string& name, const base_layout::FactoryCluster& cluster,
			CCircuitDef* factoryDef, CCircuitDef* nanoDef, int& factoryReservation);
	void ReleaseLayoutPrefix(const std::string& prefix);
	int ZoneAt(int x, int z) const;
	// Cells free for a slot: unblocked, or held by `zone` itself (its marks and
	// its other structures' yards), and not under another unconsumed slot.
	bool IsSlotFree(const int2& c1, const int2& c2, int zone, int ignoreId) const;
	bool IsSlotFreeLegacy(const int2& c1, const int2& c2, int zone, int ignoreId) const;
	bool IsSlotFreeIndexed(const int2& c1, const int2& c2, int zone, int ignoreId) const;
	struct SPackCandidate {
		springai::AIFloat3 pos;
		float nanoSq;    // squared distance to the nearest slot of the nano group
		float anchorSq;  // squared distance to the tie-break anchor
		float sameSq;    // squared distance to the nearest standing or planned structure of the same def (max when none)
        bool operator==(const SPackCandidate& other) const {
            return pos.x == other.pos.x && pos.y == other.pos.y && pos.z == other.pos.z
                && nanoSq == other.nanoSq && anchorSq == other.anchorSq && sameSq == other.sameSq;
        }
	};
    using PackLease = VectorLease<SPackCandidate>;
	PackLease PackCandidates(int zone, CCircuitDef* cdef, int nanoGroup, int facing,
			const springai::AIFloat3& anchor, float maxReach, float minNanoDist, bool alwaysRing = false) const;  // D-104: alwaysRing scans the ring round the zone too
	std::vector<SPackCandidate> ComputePackCandidates(int zone, CCircuitDef* cdef, int nanoGroup, int facing,
			const springai::AIFloat3& anchor, float maxReach, float minNanoDist, bool alwaysRing, bool indexed = true) const;
	using EmptyPackKey = std::tuple<int,int,int,int,float,float,bool,bool>;
	mutable std::set<EmptyPackKey> emptyPackQueries;
    using PackKey = std::tuple<EmptyPackKey, float, float, bool>;
    mutable BoundedVectorCache<PackKey, SPackCandidate, 32, 65536> packQueries;
    bool RefreshPackFacings() const;
    mutable bool packFacingDefsReady = false;
    mutable std::vector<CCircuitDef*> packFacingDefs;
    mutable std::vector<std::pair<int, int>> packFacings, packFacingScratch;
	uint64_t packingRevision = 0;
	mutable uint64_t emptyPackRevision = 0, emptyPackAllyRevision = 0;
	mutable unsigned int emptyPackOwnedRevision = 0;
	mutable int emptyPackFrame = -1;
	void UnmarkSlot(const int2& c1, const int2& c2);  // served: cells go, except a zone's own marks
	int FindSlotAt(CCircuitDef* cdef, const springai::AIFloat3& pos) const;
public:
	// D-101: our own structure is being reclaimed: when it goes, its layout slot
	// is freed, not restored (the ground returns to the pool)
	void MarkSlotRecycled(CCircuitDef* cdef, const springai::AIFloat3& pos);
	// D-101: a set of up to `count` footprints of cdef, the first flush against a
	// turret slot of nanoGroup, the rest lined up away from it; the first id, -1
	int PackSet(int zone, CCircuitDef* cdef, int nanoGroup, int facing, const springai::AIFloat3& anchor, int count, bool ring = false, int maximumGapCells = -1);
	// D-104: the footprint of cdef nearest flush against a turret slot of nanoGroup
	// (EdgeGap first, then the packer's order); needExit: a factory's exit clear
	bool PickFlushSite(int zone, CCircuitDef* cdef, int nanoGroup, int facing, const springai::AIFloat3& anchor, bool needExit,
			springai::AIFloat3& outPos, int& outGap, springai::AIFloat3& outTouch, int* outServedGap = nullptr, bool ring = false, int maximumGapCells = -1);
	// D-104: the clusters factories are packed against (the script registers them)
	void ClearFactoryZones() { factoryZones.clear(); }
	void AddFactoryZone(int zone, int group) { factoryZones.push_back(std::make_pair(zone, group)); }
	void SetFactoryFront(int facing) { factoryFront = facing; }
	// D-104: any factory, flush against a registered cluster's turrets: a ground
	// factory facing the front (else a side, never away), exit clear; an air
	// factory any facing, no exit test. -1 when no turret stands or no site
	int PackFactoryFlush(CCircuitDef* cdef, const springai::AIFloat3& anchor);
	// D-491 / D-493: the TECH core, a list of footprints (definition, position,
	// facing) captured when each member is placed. It does not depend on the
	// reservations: the advanced lab's footprint stays after the lab is
	// reclaimed (D-078). Script persists it as named layout ints and re-adds it
	// after a load. Any number of members; a few in practice.
	void AddCoreFootprint(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing);
	int CoreCount() const { return int(coreRects.size()); }
	// The smallest edge gap (cells) from cdef at pos/facing to the other core
	// members (footprints it overlaps, itself, are skipped); facing -1 takes the
	// smaller of the two orientations. -1 when no other member exists.
	int CoreEdgeGap(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing) const;
	// cdef inside a turret's reach of nanoGroup (zone and its ring), touching
	// the core when the ground allows, else the smallest edge gap up to
	// maxGapCells (layout_rank::CoreBefore). A ground factory keeps its exit
	// clear; an air factory takes any facing (anyFacing). Exit lanes and pockets
	// are refused as by PackNearGroup. -1 when the core is empty or nothing fits.
	int PackBesideCore(int zone, CCircuitDef* cdef, int nanoGroup, int facing, bool anyFacing,
			int maxGapCells, float minNanoDist);
	static bool MakesAircraft(CCircuitAI* circuit, CCircuitDef* cdef);
	// D-101: the next unserved slot of cdef in a set, nearest its turret first; -1
	int NextSetSlot(CCircuitDef* cdef) const;
    // Scoped, bounded round-robin traversal. A rejected slot remains free for
    // other movement classes. -2 means budget exhausted, -1 no free candidates.
    int NextReachableSlot(CCircuitUnit* builder, const CCircuitDef* cdef, int zone, int group, int budget);
    // Physical losses only; queued replacement claims remain losses until a frame exists.
    int GetLostReservationCount(const CCircuitDef* cdef) const;
    int NextLostReservation(CCircuitUnit* builder, const CCircuitDef* cdef, int budget);
private:
    using SlotScope = std::pair<int, int>; // positive zone / negative group, def ID
    struct SlotCandidates { std::set<int> ids; int after = -1, visited = 0; bool sawFree = false; };
    std::map<SlotScope, SlotCandidates> scopedSlots;
    // All definitions, ordered by reservation ID, including group zero.
    std::map<int, std::set<int>> groupSlots;
    std::map<int, SlotCandidates> lostSlots;
    std::map<int, SlotCandidates> refilledSlots; // group -> recovered intent, derived from persisted slot markers
    void ClearLostReservation(int id);
    void IndexReservation(int id);
    void EraseReservation(int id);
    bool CanActivateZone(int id) const;
    std::set<int> activeLayoutZones;
    std::set<int> clearingZones; // derived from named ints on load; no strings on slot queries
public:
	// D-101: the unserved slots of cdef's sets released; how many
	int ReleaseSetSlots(CCircuitDef* cdef);
	// D-101: cells between the footprint at pos and the nearest turret slot of the group
	int EdgeGapToGroup(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, int group) const;
	// D-101: the role's slot for native's replacement factory (the last factory gone); -1 = none
	void SetResetFactorySlot(int id) { resetFactorySlot = id; }
	int TakeResetFactorySlot() { const int id = resetFactorySlot; resetFactorySlot = -1; return id; }
	int resetFactorySlot = -1;
private:
	std::set<int> recycledSlots;   // D-101: reservation ids freed, not restored, when their structure goes
	std::set<int> setGroups;       // D-101: groups laid by PackSet
	std::vector<std::pair<int, int>> factoryZones;   // D-104: (zone, turret group), the main cluster first
	int factoryFront = -1;                            // D-104: the facing the labs face (Layout::LabFacing)
	void RemarkZoneCells(int2 c1, int2 c2);
	int ReserveZoneMasked(const springai::AIFloat3& centre, int facing, float halfAcross, float halfAlong,
		bool corridor, SBlockingMap::SM blockingMask, bool allyHoles = false, bool clearing = false);
	void OnStructureGone(CCircuitDef* cdef, const springai::AIFloat3& pos);
	int ReserveBuildingEx(CCircuitDef* cdef, const springai::AIFloat3& pos, int facing, int ttlFrames, int group,
			bool armed, bool anyReach, bool tenant, int zone, bool quiet, bool exitsPreflighted = false);
	int ReserveGridEx(CCircuitDef* cdef, const springai::AIFloat3& frontCentre, int facing, int cols, int rows, int gap,
			int ttlFrames, bool armed, bool anyReach, bool tenant, int zone, int group);
	bool FindReservedSite(CCircuitDef* cdef, const springai::AIFloat3& pos, TerrainPredicate& predicate,
			springai::AIFloat3& outPos, int& outFacing, int& outId, int facingFilter);
	std::unordered_map<CCircuitDef::Id, IBlockMask*> blockInfos;  // owner
	void MarkBlockerByMask(const SStructure& building, bool block, IBlockMask* mask);
	void MarkBlocker(const SStructure& building, bool block);
	void MarkZoneAlly(const springai::AIFloat3& pos, bool block);
	void MarkZoneOwn(const springai::AIFloat3& pos, bool block);

	struct FactoryPathQuery {
		std::shared_ptr<IPathQuery> query;
		const CCircuitDef* mobileDef;
		springai::AIFloat3 startPos;
		springai::AIFloat3 endPos;
		IndexVec targets;
	};
	struct WidePathInfo {
		std::shared_ptr<CPathInfo> pPath;
		int howWide;
	};
	std::map<CCircuitUnit*, WidePathInfo> busPath;
	std::map<CCircuitUnit*, FactoryPathQuery> busQueries;
	void MarkBusPath();
	void FillParentBusNodes(CPathInfo* pathInfo);

public:
	int GetConvertStoP() const { return terrainData->convertStoP; }
	int GetSectorXSize() const { return terrainData->sectorXSize; }
	int GetSectorZSize() const { return terrainData->sectorZSize; }
	static void CorrectPosition(springai::AIFloat3& position) { terrain::CTerrainData::CorrectPosition(position); }
	static springai::AIFloat3 CorrectPosition(const springai::AIFloat3& pos, const springai::AIFloat3& dir, float& len) {
		return terrain::CTerrainData::CorrectPosition(pos, dir, len);
	}
	static void SnapPosition(springai::AIFloat3& position);
	static springai::AIFloat3 Pos2BuildPos(CCircuitDef* cdef, const springai::AIFloat3& position, int facing);

	std::pair<terrain::SArea*, bool> GetCurrentMapArea(CCircuitDef* cdef, const springai::AIFloat3& position);
	std::pair<terrain::SArea*, bool> GetCurrentMapArea(CCircuitDef* cdef, const int indexSector);
	int GetSectorIndex(const springai::AIFloat3& position) const { return terrainData->GetSectorIndex(position); }
	bool CanMoveToPos(terrain::SArea* area, const springai::AIFloat3& destination);
	// Owner 2026-11-23 (Pawn Retreat, AI 13 Boreas pushing into a cliff face): fine
	// ground reach on the engine's 16-elmo slope map with the unit's own move type
	// (the area map above is 128-elmo coarse). STEEP = the goal cell is too steep / deep
	// for it; POCKET = a closed patch (cliff-locked plateau or pit) the unit is not in;
	// CUT = the unit's own ground is closed off near it and the goal is outside; COARSE =
	// another area (CanMoveToPos). Air / no move type: always OK. Cached, budgeted.
	enum class GroundReach : int { OK = 0, STEEP, POCKET, CUT, COARSE };
	static const char* GroundReachName(GroundReach r);
	// coarse false (owner 2026-12-16, battle squad reachable_slots): skip the 128-elmo area test, which headless runs
	// showed failing for whole squads at once (stale unit area), and judge the fine slope map alone.
	GroundReach CheckGroundReach(CCircuitUnit* unit, const springai::AIFloat3& from, const springai::AIFloat3& to, bool coarse = true);
	// The goal moved to the nearest cell within radius that passes CheckGroundReach,
	// preferring the side toward `from`; false (to unchanged) when none is found.
	bool SnapGroundGoal(CCircuitUnit* unit, const springai::AIFloat3& from, springai::AIFloat3& to, float radius, bool coarse = true);
	// A goal a unit stalled at (order live, no progress): treated as unreachable for
	// that move type for 60 s (96-elmo cells).
	// Cheap guard for any ground MOVE / FIGHT / PATROL goal: only when the goal cell
	// itself is too steep or deep for the unit, move it to the nearest cell it can
	// stand on within radius (toward `from` on ties). No flood fill. True if moved.
	bool SnapSteepGoal(CCircuitUnit* unit, const springai::AIFloat3& from, springai::AIFloat3& to, float radius);
	void MarkGroundGoalBad(CCircuitUnit* unit, const springai::AIFloat3& to);
	// Owner 2026-11-27 (All That Glitters: Fatboys and Thugs sent onto cliff islands and
	// plateau tops, then idle at the foot): every 16-elmo cell labelled with its connected
	// "ground island" for the unit's own move type (slope / depth / height, 4-neighbour),
	// built once per move type and refreshed every 180 s. A ground goal on another island
	// than the unit's (cliff-locked plateau, mountain top, standable ledge in a cliff face,
	// steep cell) moves to the nearest cell of the unit's island within radius, else to the
	// last cell of the unit's island on the straight line toward the goal. Air / no move
	// type / unknown: unchanged. why = "steep" or "island" when the goal is off the unit's
	// island ("" when it is fine). O(1) when the goal is fine.
	bool SnapIslandGoal(CCircuitUnit* unit, const springai::AIFloat3& from, springai::AIFloat3& to,
			float radius, const char*& why);
	// Owner 2026-12-16 (headless Rock Jungle / Salt Reef: 5-14% of battlegroup slots had a standable
	// centre cell but the unit's footprint hung over a cliff edge, so the engine refused the spot and the
	// unit pressed against the cliff): the whole footprint (unitdef xsize/zsize, every 16-elmo cell it
	// touches) is on the unit's own ground island (shared island map; steep cells are island 0). Air,
	// ships, no move type, unknown islands: true. O(footprint cells).
	bool FootprintClear(CCircuitUnit* unit, const springai::AIFloat3& pos);
	// The goal moved to the nearest point within radius whose footprint is clear (toward `from` on
	// ties); false (to unchanged) when it already is clear or none is found. O(radius^2 / 256 x footprint).
	bool SnapFootprintGoal(CCircuitUnit* unit, const springai::AIFloat3& from, springai::AIFloat3& to, float radius);
	// 0 = not standable, 65535 = unknown (air, too many islands), else the island id.
	std::uint16_t GroundIslandAt(const CCircuitDef* cdef, const springai::AIFloat3& pos);
	// Owner 2026-11-24: one 16-elmo slope-map cell test with the def's own move type (steep,
	// too deep, too high). Air / no move type / no slope map: true. O(1).
	bool CanStandAt(const CCircuitDef* cdef, const springai::AIFloat3& pos) const;
	// Owner 2026-11-24 (Swirly Rock: the cliff-top Persecutor's plateau is walkable, but only by a
	// ~6,000-elmo drive round through the enemy side): flood fill on the 16-elmo slope map with the
	// def's move type, inside the square window centre +- radius only, from `from` (or, when it is
	// outside, from the window edge on its side). FloodReached(pos) then says whether that local
	// ground reaches pos. False when no walkable seed is found (caller falls back). O(window cells).
	bool GroundFlood(const CCircuitDef* cdef, const springai::AIFloat3& from, const springai::AIFloat3& centre, float radius);
	bool FloodReached(const springai::AIFloat3& pos) const;
	bool IsGroundGoalBad(CCircuitUnit* unit, const springai::AIFloat3& to);
private:
	bool GroundCellOk(const terrain::SMobileType* mt, int cx, int cz) const;
	// BFS on 16-elmo cells inside [x0,x1]x[z0,z1] from (sx,sz): 1 = (gx,gz) reached,
	// 0 = not; touchedBorder = the search reached the window edge (ground goes on).
	int GroundBfs(const terrain::SMobileType* mt, int sx, int sz, int x0, int z0, int x1, int z1,
			int gx, int gz, bool& touchedBorder);
	bool GroundReachBudget();
	struct SGroundIslands { std::vector<std::uint16_t> label; std::vector<int> size; int builtFrame = -1; };
	const SGroundIslands* GetGroundIslands(int mobileId);
	// FootprintClear's parts: the unit's island (own cell or a standable neighbour; 0 = none, 65535 = unknown)
	// and whether every cell within `half` elmos of pos carries it.
	std::uint16_t HomeIsland(CCircuitUnit* unit, const SGroundIslands*& gi);
	bool FootprintOnIsland(const SGroundIslands* gi, std::uint16_t home, float x, float z, float half) const;
	static float FootprintHalf(const CCircuitDef* cdef);
	std::unordered_map<int, SGroundIslands> groundIslands;
	std::vector<int> groundIslandQueue;
	std::unordered_map<std::uint64_t, std::pair<int, std::int8_t>> groundPocketCache;  // key -> (expire, enclosed)
	std::unordered_map<std::uint64_t, std::pair<int, std::int8_t>> groundPairCache;    // key -> (expire, verdict)
	std::unordered_map<std::uint64_t, int> groundBadGoals;  // key -> expire frame
	std::vector<std::uint32_t> groundBfsMark;  // visit stamps, window-sized
	std::vector<int> groundBfsQueue;
	std::vector<int> floodMark, floodQueue; int floodStamp = 0, floodX0 = 0, floodZ0 = 0, floodW = 0, floodH = 0;
	std::uint32_t groundBfsStamp = 0;
	int groundBudgetFrame = -1;
	int groundBudgetUsed = 0;
	int groundPurgeFrame = -1;
	// IsExitWalkable: flood buffers (reused, window-sized) and the rejection log's rate limit
	mutable std::vector<std::uint8_t> exitWalkRaw;    // the move type's own cell test, window plus the erosion rim
	mutable std::vector<std::uint8_t> exitWalkCell;   // 0 outside, 1 walkable (eroded), 2 not, 3 reached
	mutable std::vector<int> exitWalkQueue;
	mutable int exitWalkLogFrame = -1;
	mutable int exitWalkRejects = 0;
public:
	// D-501: every sector on the straight line from `from` to `to` belongs to
	// `area` (no obstacle on the way, so a unit walks there directly rather than
	// round a mountain). Half-sector steps, O(length / 32) sector reads.
	bool IsDirectPassable(terrain::SArea* area, const springai::AIFloat3& from, const springai::AIFloat3& to);
	bool IsMovementDestinationFree(CCircuitDef* def, const springai::AIFloat3& destination) const;
	springai::AIFloat3 GetBuildPosition(CCircuitDef* cdef, const springai::AIFloat3& position);
	springai::AIFloat3 GetMovePosition(terrain::SArea* sourceArea, const springai::AIFloat3& position);
	springai::AIFloat3 ShiftPos(CCircuitDef* cdef, const springai::AIFloat3& position, float range, bool isOrtho = false);
	springai::AIFloat3 ShiftPos(CCircuitDef* cdef, const springai::AIFloat3& position, int clusterId, float range, bool isOrtho = false);
private:
	std::vector<terrain::SAreaSector>& GetSectorList(terrain::SArea* sourceArea = nullptr);
	terrain::SAreaSector* GetClosestSectorWithAltitude(terrain::SArea* sourceArea, const int destinationSIndex, const int altitude);
	terrain::SAreaSector* GetClosestSector(terrain::SArea* sourceArea, const int destinationSIndex);
	terrain::SSector* GetClosestSector(terrain::SImmobileType* sourceIT, const int destinationSIndex);
	// TODO: Refine brute-force algorithms
	terrain::SAreaSector* GetAlternativeSector(terrain::SArea* sourceArea, const int sourceSIndex, terrain::SMobileType* destinationMT);
	terrain::SSector* GetAlternativeSector(terrain::SArea* destinationArea, const int sourceSIndex, terrain::SImmobileType* destinationIT); // can return 0
	const terrain::SSector& GetSector(int sIndex) const { return areaData->sector[sIndex]; }
public:
	const std::vector<terrain::SMobileType>& GetMobileTypes() const {
		return areaData->mobileType;
	}
	terrain::SMobileType* GetMobileType(CCircuitDef::Id unitDefId) const {
		return GetMobileTypeById(terrainData->udMobileType[unitDefId]);
	}
	terrain::SMobileType::Id GetMobileTypeId(CCircuitDef::Id unitDefId) const {
		return terrainData->udMobileType[unitDefId];
	}
	terrain::SMobileType* GetMobileTypeById(terrain::SMobileType::Id id) const {
		return (id < 0) ? nullptr : &areaData->mobileType[id];
	}
	const std::vector<terrain::SImmobileType>& GetImmobileTypes() const {
		return areaData->immobileType;
	}
	terrain::SImmobileType* GetImmobileType(CCircuitDef::Id unitDefId) const {
		return GetImmobileTypeById(terrainData->udImmobileType[unitDefId]);
	}
	terrain::SImmobileType::Id GetImmobileTypeId(CCircuitDef::Id unitDefId) const {
		return terrainData->udMobileType[unitDefId];
	}
	terrain::SImmobileType* GetImmobileTypeById(terrain::SImmobileType::Id id) const {
		return (id < 0) ? nullptr : &areaData->immobileType[id];
	}

	// position must be valid
	bool CanBeBuiltAt(CCircuitDef* cdef, const springai::AIFloat3& position, const float range);  // NOTE: returns false if the area was too small to be recorded
	bool CanBeBuiltAt(CCircuitDef* cdef, const springai::AIFloat3& position);
	bool CanBeBuiltAtSafe(CCircuitDef* cdef, const springai::AIFloat3& position);
	bool IsFootprintInElevation(CCircuitDef* cdef, const terrain::SImmobileType* immobileType, const springai::AIFloat3& position) const;  // Geo-footprint
	bool CanReachAt(CCircuitUnit* unit, const springai::AIFloat3& destination, const float range);
	bool CanReachAtSafe(CCircuitUnit* unit, const springai::AIFloat3& destination, const float range, const float threat = THREAT_MIN);
	bool CanReachAtSafe2(CCircuitUnit* unit, const springai::AIFloat3& destination, const float range);
	// Fine build-spot reach on the 16-elmo slope map (geo vents beside lava): see the .cpp.
	bool CanReachBuildSpotFineSafe(CCircuitUnit* unit, const springai::AIFloat3& position, const float range, const float threat = THREAT_MIN);
	// A dry (elevation >= 0) cell within 3D range of position that the unit walks to over dry
	// cells, nearest the position (then the unit), none within 32 of avoid; invalid (-RgtVector)
	// when there is none. See the .cpp.
	springai::AIFloat3 FindDryBuildStand(CCircuitUnit* unit, const springai::AIFloat3& position, const float range,
			const std::vector<springai::AIFloat3>* avoid = nullptr);
	bool CanMobileReachAt(terrain::SArea* area, const springai::AIFloat3& destination, const float range);
	bool CanMobileReachAtSafe(terrain::SArea* area, const springai::AIFloat3& destination, const float range, const float threat = THREAT_MIN);

	// Terrain restore (owner 2026-10-31): ground against the heightmap read at
	// game start (CTerrainData::GetOriginalHeightMap). One cell is one 8x8-elmo
	// heightmap square. The cached heightmap is refreshed every 10 s; `live`
	// reads the engine instead, one callback per sampled cell (completion
	// checks only). `skip` drops cells (structure footprints) by world x, z.
	struct SDamageQuery {
		float threshold = 12.f;     // |current - original| that counts, elmos
		float lavaLevel = -1e9f;    // cells below it whose original stood above it + lavaMargin count too
		float lavaMargin = 4.f;
		bool live = false;
		int step = 1;               // sample every step-th cell
		std::function<bool (float, float)> skip;
	};
	struct STerrainDamage {
		float dug = 0.f;     // deepest point below the original
		float raised = 0.f;  // highest point above the original
		int cells = 0;       // sampled cells that count (threshold or lava)
		int lavaCells = 0;   // of those, cells under fixable lava
		float minX = 0.f, minZ = 0.f, maxX = 0.f, maxZ = 0.f;  // their bounding box, cell centres
	};
	float GetOriginalElevationAt(float x, float z) const;
	STerrainDamage GetTerrainDamage(const springai::AIFloat3& pos, float radius, const SDamageQuery& query) const;
	// Sector indices within radius whose worker-computed damage reaches the
	// threshold, or that dip under the lava after being dug.
	void FindDamagedSectors(const springai::AIFloat3& center, float radius, float threshold, float lavaLevel,
			std::vector<int>& out) const;
	springai::AIFloat3 GetSectorCenter(int sIndex) const { return areaData->sector[sIndex].position; }

	float GetLandPercent() const { return areaData->percentLand; }
	float GetMinLandPercent() const { return minLandPercent; }
	bool IsWaterAVoid() const { return terrainData->waterIsAVoid; }
	bool IsWaterMap() const { return !IsWaterAVoid() && GetLandPercent() < GetMinLandPercent(); }
	bool IsWaterSector(const springai::AIFloat3& position) const { return IsWaterSector(GetSectorIndex(position)); }
	bool IsWaterSector(const int sIndex) const { return areaData->sector[sIndex].isWater; }

	const bwem::CArea* GetTAArea(const springai::AIFloat3& pos) const;
	const std::vector<bwem::CChokePoint*>& GetTAChokePoints() const { return terrainData->GetChokePoints(); }
	const int GetTAMinAltitude(const springai::AIFloat3& pos) const {
		return terrainData->GetTASector(terrainData->GetSectorIndex(pos)).GetMinAltitude();
	}

	terrain::SAreaData* GetAreaData() const { return areaData; }
	void UpdateAreaUsers(int interval);
	void OnAreaUsersUpdated() { terrainData->OnAreaUsersUpdated(); }

	bool IsEnemyInArea(terrain::SArea* area) const {
		return enemyAreas.find(area) != enemyAreas.end();
	}

private:
	terrain::SAreaData* areaData;
	terrain::CTerrainData* terrainData;

	float minLandPercent;

	std::unordered_set<const terrain::SArea*> enemyAreas;

#ifdef DEBUG_VIS
private:
	int dbgTextureId;
	uint32_t sdlWindowId;
	float* dbgMap;
	bool isWidgetDrawing = false;
	void UpdateVis();
public:
	void ToggleVis();
	void ToggleWidgetDraw();

	void LogTerrainAt(CCircuitDef* cdef, const springai::AIFloat3& position);
#endif
};

} // namespace circuit

#endif // SRC_CIRCUIT_TERRAIN_TERRAINMANAGER_H_
