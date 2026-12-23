#ifndef CIRCUIT_RANGED_OBSERVATION_H
#define CIRCUIT_RANGED_OBSERVATION_H

#include "terrain/RangedGeometry.h"
#include "AIFloat3.h"
#include <cstdint>
#include <deque>
#include <map>
#include <memory>
#include <unordered_map>
#include <vector>

namespace circuit {
class CAllyTeam;
class CCircuitAI;
class CCircuitDef;
class CEnemyUnit;

// D-462: the part of the ranged combat picture that is identical for every AI
// of one ally team within a simulation frame, built once and shared by them.
//
// Contacts come from the ally team's shared enemy records and are rebuilt when
// the frame, the ally team's enemy revision or the authority epoch changes, so
// an AI that runs before the authority's enemy update in a frame still sees
// the pre-update records, as it did with a private snapshot. Friends come from
// the engine's allied units: positions and types do not change while the AIs
// of a frame run, so a cell is read on first use in the frame (engine area
// query around the cell) and every reader sees what a full read at Refresh
// would have put there. Engaged needs every allied screen and calls
// LoadAllFriends, one full read per side per frame at most.
//
// Ownership: one per CAllyTeam, created lazily, held by each CRangedWorld.
// Main (callback) thread only. Readers keep contact and friend indices only
// within their own AI turn; every ranged world read follows that AI's Refresh
// in the same turn (INV-247). Authority change or release calls Invalidate:
// friend prototypes hold the authority's CCircuitDef pointers.
//
// Costs per side and frame: contacts O(E) once per enemy revision instead of
// once per AI; friends O(engine area query + units near the queried cells)
// per loaded cell, or O(N + F) for a full read (N world units walked by the
// engine, F allies), against O(A*(N+F)) for A AIs before. Retained memory:
// per-unit observation cache O(MAX_UNITS) per side.
//
// Owner 2026-12-20 (follow-up to the artillery enemy grid): a contact rebuild walks the enemy map once instead of
// three times, fetches the records ahead of use, and keeps its per-type, per-unit and per-cell tables in flat
// arrays instead of hash maps. Same contacts in the same order and the same side effects; see the note above
// BuildContacts in the source file and the CIRCUIT_VERIFY_RANGED_FOLD oracle (Legacy) that proves it per build.
class CRangedObservation final {
public:
	struct Contact {
		int id = -1;
		int armor = 0;
		CCircuitDef* def = nullptr;
		springai::AIFloat3 pos, velocity;
		float health = 1.f, radius = 16.f, cost = 1.f, groundRange = 0.f;
		float explosionRadius = 0.f, hazardRadius = 0.f;
		float tech = 1.f; // BAR customparams.techlevel, 1 when absent
		float dps = 0.f;  // D-433: raw surface DPS of the type (CCircuitDef::GetSurfaceDps), per-type cached
		bool los = false, armed = false, mobile = false;
		// Owner 2026-11-02: an armed structure known only as a ghost image
		// (out of radar and LOS, its spot not seen empty). Ghosts live in
		// their own list/index (Ghosts, GhostHazards): a hazard for shooters
		// that opt in (RangedPolicy::ghostPorcRange), never a target.
		bool ghost = false;
		// Owner 2026-11-06: an unidentified radar dot well above the ground
		// (an aircraft). Only meaningful when def is null.
		bool airDot = false;
		// Owner 2026-11-06: for an unidentified dot, what this side last saw
		// it as in LOS (within SEEN_DEF_FRAMES), else null. Used only by the
		// spam rule; targeting still treats the dot as unidentified.
		CCircuitDef* seenDef = nullptr;
		// Owner 2026-11-23 (radar-only arena): an unidentified ground dot that has not
		// moved for STILL_DOT_FRAMES. Treated as a structure for target priority by
		// porc_hazards hulls (they hunt it instead of wandering). Only when def is null.
		bool stillDot = false;
		// Owner 2026-11-23: identity taken from a structure seen at this spot (live or
		// ghost) for a still, never-identified dot; def is then set and los false.
		bool inherited = false;
	};
	struct Friend {
		int id; springai::AIFloat3 pos; float radius;
		bool screen; float radar, jammer, los;
		CCircuitDef* def=nullptr;
		float combatHealth=-1.f; // lazy, valid for this frame's observation only
		float range=0.f;    // D-295: LAND weapon range of a screen definition
		bool assist=false;  // D-295: definition itself assists (excluded as engager)
	};
	struct Metadata { float radar=0.f, jammer=0.f, los=0.f; int armor=0; float explosionRadius=0.f; float tech=1.f; float maxSplash=0.f; float dps=0.f; };
	struct ContactBounds {
		float largestRange=0.f, largestStaticRange=0.f, largestCohortHazard=0.f;
		bool nonnegativeHazardCosts=true, finiteStaticHazards=true;
	};
	// SpatialIndex-compatible friend queries; cells load on first touch.
	class Allies {
	public:
		explicit Allies(CRangedObservation* owner): owner(owner) {}
		template<class F> void Query(ranged::Point p,float radius,F&& visit) const {
			owner->friendCells.Query(p,radius,[this](int x,int z) { owner->LoadCell(x,z); },visit);
		}
		template<class F> bool Any(ranged::Point p,float radius,F&& predicate) const {
			return owner->friendCells.Any(p,radius,[this](int x,int z) { owner->LoadCell(x,z); },predicate);
		}
	private:
		CRangedObservation* owner;
	};

	// Owner 2026-11-23 (22:56Z): heavy porc assaults shared by every AI of the ally team, so
	// all our artillery within 2000 of the same porc waits for and goes in with each other.
	// Key porc id; waiting = unit id -> last frame. Pruned in CRangedWorld::AssaultJoin.
	struct Assault { std::map<int,int> waiting; int first=-1, go=-1, last=-1; };
	std::map<int,Assault> assaults;

	CRangedObservation(CAllyTeam* allyTeam, CCircuitAI* reader);
	~CRangedObservation();
	CRangedObservation(const CRangedObservation&) = delete;
	CRangedObservation& operator=(const CRangedObservation&) = delete;

	// Contacts, objectives, enemy indexes and bounds for the reader's frame.
	void AcquireContacts(CCircuitAI* reader);
	// Makes reader the AI whose callbacks load friend cells, and starts a new
	// friend generation when the frame or authority epoch changed.
	void BindFriends(CCircuitAI* reader);
	// Completes the friend picture with one full read (Engaged, or a busy
	// frame). adoptX/adoptZ: the cell whose load started it, if any.
	void LoadAllFriends(int adoptX=-1,int adoptZ=-1);
	// Called by CAllyTeam on authority change and on each AI release.
	void Invalidate();

	const std::vector<Contact>& Contacts() const { return contacts; }
	const std::vector<int>& Objectives() const { return objectives; }
	const ranged::SpatialIndex& Enemies() const { return enemies; }
	const ranged::SpatialIndex& StaticHazards() const { return staticHazards; }
	const ranged::CellStore<float>& ClusterValues() const { return clusterValues; }
	const ContactBounds& Bounds() const { return bounds; }
	// Owner 2026-11-02 ghost porc, rebuilt with the contacts.
	const std::vector<Contact>& Ghosts() const { return ghosts; }
	const ranged::SpatialIndex& GhostHazards() const { return ghostHazards; }
	float LargestGhostHazard() const { return largestGhostHazard; }
	unsigned ContactGeneration() const { return contactGeneration; }
	std::deque<Friend>& Friends() { return friends; }
	const Allies& AlliesIndex() const { return allies; }
	// Radius that bounds every friend: exact (largest loaded radius) once the
	// side is complete, else the largest non-flying definition radius. It
	// only sizes broad phases of exact predicates: same results either way.
	float FriendRadius();
	float FriendRadiusBound();
	// Largest screen range of all friends; valid after LoadAllFriends.
	float ScreenRange() const { return screenRange; }
	const Metadata& MetadataFor(CCircuitDef* def);

	// INV-247/248 oracle (CIRCUIT_VERIFY_RANGED_SHARED): builds the private
	// legacy contact view and full friend read and compares. Never in timing.
	static const bool verify;
	void VerifyContacts(CCircuitAI* reader);

private:
	void BuildContacts(CCircuitAI* reader, std::vector<Contact>& out, std::vector<int>& outObjectives,
	                   ranged::SpatialIndex& outEnemies, ranged::SpatialIndex& outStatic,
	                   ranged::CellStore<float>& outClusters, ContactBounds& outBounds, bool scan);
	// Owner 2026-11-02: the ghost porc pass. Since 2026-12-20 it only finishes the candidates BuildContacts(scan)
	// noted, O(candidates * jammers), instead of walking every enemy twice more.
	void BuildGhosts(CCircuitAI* reader);
	// Called for every enemy of the one walk: notes it as a jammer and/or a ghost candidate.
	void NoteGhostInputs(int id, CEnemyUnit* enemy);
	// CIRCUIT_VERIFY_RANGED_FOLD: builds with this implementation and the previous one, compares, times both.
	void FoldVerify(CCircuitAI* reader);
	void LoadCell(int x,int z);
	// Reads (once per frame per unit) whether an allied unit is a ground
	// friend and, if so, its corrected position. Returns null when it is not.
	const Friend* Observe(int id);
	const Friend* ObserveDirect(int id);
	const Friend* PrototypeFor(int definitionId);
	int AppendFriend(const Friend& friendly);
	void ResetFriends(int frame);
	void CaptureLegacyFriends();
	void CompareLegacyFriends();

	CAllyTeam* allyTeam;
	CCircuitAI* reader = nullptr;
	unsigned epoch = 1;

	// Contacts: shared, rebuilt per (frame, enemy revision, epoch).
	int contactFrame = -1;
	unsigned contactRevision = 0, contactEpoch = 0, contactGeneration = 0;
	std::vector<Contact> contacts;
	std::vector<int> objectives;
	ranged::SpatialIndex enemies, staticHazards;
	ranged::CellStore<float> clusterValues;
	ContactBounds bounds;
	// Per-type facts by definition id (flat, sized once: references stay valid); the map only holds an id
	// outside the array, which no game has shown.
	std::vector<Metadata> metaByDef;
	std::vector<char> metaKnown;
	std::unordered_map<int,Metadata> metadata;
	std::vector<float> jamByDef;  // jammer radius by definition id; below zero: not read yet
	std::vector<Contact> ghosts;
	ranged::SpatialIndex ghostHazards;
	float largestGhostHazard = 0.f;
	// Owner 2026-11-06: last LOS identity per enemy id (def, frame), for
	// Contact::seenDef; entries older than SEEN_DEF_FRAMES are pruned once
	// per SEEN_DEF_FRAMES, so the map holds only the enemies seen lately.
	struct SeenDef { CCircuitDef* def=nullptr; int frame=-1; };
	std::unordered_map<int,SeenDef> seenDefs;
	int seenDefsPruned = 0;
	// Owner 2026-11-23: still radar dots (id -> first pos, frame it was first seen there)
	// and identified structures by 64-elmo cell (def, pos, last frame seen as live or ghost).
	struct StillDot { springai::AIFloat3 pos; int since=-1; int seen=-1; };
	std::unordered_map<int,StillDot> stillDots;
	struct StaticSeen { CCircuitDef* def=nullptr; springai::AIFloat3 pos; int frame=-1; };
	std::unordered_map<long long,StaticSeen> staticSeen;
	int stillPruned = 0;
	// Flat forms of seenDefs (by unit id) and staticSeen (by 64-elmo cell, def null = no entry). The maps above
	// keep the same keys for an id or a cell outside the arrays. O(1) per read and write without hashing; the
	// cell array is swept once per ten seconds where the map was pruned (O(cells), about 65,000 on a 16x16 map).
	std::vector<SeenDef> seenById;
	std::vector<StaticSeen> staticGrid;
	int staticColumns = 0, staticRows = 0;
	const SeenDef* SeenFind(int id) const {
		if (id >= 0 && size_t(id) < seenById.size()) { const SeenDef& s = seenById[size_t(id)]; return s.def != nullptr ? &s : nullptr; }
		const auto it = seenDefs.find(id); return it == seenDefs.end() ? nullptr : &it->second;
	}
	SeenDef& SeenSlot(int id) { return (id >= 0 && size_t(id) < seenById.size()) ? seenById[size_t(id)] : seenDefs[id]; }
	bool StaticInGrid(int cx, int cz) const { return cx >= 0 && cz >= 0 && cx < staticColumns && cz < staticRows; }
	const StaticSeen* StaticFind(int cx, int cz) const {
		if (StaticInGrid(cx, cz)) { const StaticSeen& s = staticGrid[size_t(cz) * size_t(staticColumns) + size_t(cx)]; return s.def != nullptr ? &s : nullptr; }
		const auto it = staticSeen.find((long long)cx * 100000 + cz); return it == staticSeen.end() ? nullptr : &it->second;
	}
	StaticSeen& StaticSlot(int cx, int cz) {
		return StaticInGrid(cx, cz) ? staticGrid[size_t(cz) * size_t(staticColumns) + size_t(cx)] : staticSeen[(long long)cx * 100000 + cz];
	}
	// Scratch of one contact rebuild (pointers valid only inside it): the enemy map in its own order, the
	// jammers and the ghost candidates the walk noted.
	struct WalkItem { int id; CEnemyUnit* enemy; };
	std::vector<WalkItem> walk, ghostCandidates;
	std::vector<std::pair<springai::AIFloat3,float>> jammers;
	// The previous implementation with its own state, only with CIRCUIT_VERIFY_RANGED_FOLD (else null).
	struct Legacy;
	std::unique_ptr<Legacy> legacy;

	// Friends: shared per (frame, epoch), cells filled lazily.
	int friendFrame = -1;
	unsigned friendEpoch = 0;
	std::deque<Friend> friends; // stable references while cells append
	ranged::LazySpatialIndex friendCells;
	Allies allies{this};
	float screenRange = 0.f, loadedRadius = 0.f;
	bool cellsLoaded = false;              // a cell load ran in this generation
	bool preferFull = false;               // the previous frame's cells cost more than a full read
	double cellCost = -1.0, fullCost = -1.0; // running mean wall seconds per cell load / full read
	double cellSpend = 0.0;                // this frame's cell-load seconds
	bool FullReadCheaper(int cells) const;
	float radiusBound = -1.f;
	unsigned radiusEpoch = 0;
	std::vector<Friend> prototypes;          // per definition id, stamped per frame
	std::vector<int> prototypeFrames;
	struct Seen { int frame=-1; int index=-1; springai::AIFloat3 pos; bool ground=false; };
	std::vector<Seen> seen;                  // per unit id, stamped per frame
	std::vector<int> ids, local;
	Friend observed{};                       // Observe result, copied by the caller
	ranged::OrderedIds order;

	// Oracle state (verify only).
	int legacyFrame = -1;
	std::vector<Friend> legacyFriends;
	ranged::SpatialIndex legacyCells;
	float legacyScreenRange = 0.f, legacyRadius = 0.f;
	std::vector<Contact> verifyContacts;
	std::vector<int> verifyObjectives;
	ranged::SpatialIndex verifyEnemies, verifyStatic;
	ranged::CellStore<float> verifyClusters;
};
}
#endif
