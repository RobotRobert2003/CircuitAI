#include "task/fighter/RangedObservation.h"
#include "CircuitAI.h"
#include "terrain/TerrainManager.h"
#include "unit/ally/AllyTeam.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/enemy/EnemyManager.h"
#include "map/MapManager.h"
#include "UnitDef.h"
#include <unordered_map>
#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"
#include "spring/SpringUnit.h"
#include "util/Performance.h"
#include "util/ArtySampler.h"
#include "Damage.h"
#include "WeaponMount.h"
#include "Log.h"
#include "unit/CircuitWDef.h"
#include "unit/RangedPolicy.h"
#include "unit/CircuitUnit.h"
#include "util/Utils.h"
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <chrono>
#include <memory>

namespace circuit {
using springai::AIFloat3;
static ranged::Point P(const AIFloat3& p) { return {p.x,p.z}; }

// A cell is read with one engine area query: a circle around the cell centre
// that covers the whole square. The engine registers a unit in its quadfield
// at most every unitQuadPositionUpdateRate frames (Recoil default 3, BAR does
// not change it), so a moving unit can be up to a few frames' travel from its
// registered quads; the drift margin covers that for ground units. Positions
// are clamped onto the map, so a border cell also covers a margin beyond the
// map edge. The INV-248 oracle compares every loaded cell with a full read.
static constexpr float FRIEND_QUAD_DRIFT_MARGIN = 64.f;   // elmos
static constexpr float FRIEND_EDGE_MARGIN = 512.f;        // elmos beyond the map edge
static constexpr float HALF_DIAGONAL = 0.70710678f;       // per cell side
// Loading path choice. Both paths give identical cells, so the choice affects
// cost only, never behaviour. Cell loads pay while few cells are read; a full
// read pays when queries spread (16-AI Glitters, D-462) or when the side is
// small (one 120-Thug AI). The observation keeps running means of the measured
// wall time of one cell load and one full read; a frame starts with a full
// read when the previous frame's visited cells would have cost more as cell
// loads, and switches to one mid-frame once its cell loads exceed a full read.
// Until both costs are measured, FRIEND_FULL_READ_CELLS visited cells decide.
static constexpr int FRIEND_FULL_READ_CELLS = 16;
static constexpr double FRIEND_COST_SMOOTHING = 0.05;   // weight of the newest sample
using CostClock = std::chrono::steady_clock;
static double Elapsed(CostClock::time_point start) {
	return std::chrono::duration<double>(CostClock::now()-start).count();
}
// Contact shortlist size and value-grid cell, as before D-462.
static constexpr size_t OBJECTIVE_COUNT = 16;
static constexpr float CLUSTER_CELL = 128.f;
// Owner 2026-11-06: a radar dot keeps the identity it had in LOS this long
// (the pre-D-462 history entry's lifetime).
static constexpr int SEEN_DEF_FRAMES = 60 * FRAMES_PER_SEC;
static constexpr int STILL_DOT_FRAMES = 20 * FRAMES_PER_SEC;     // owner 2026-11-23
static constexpr int INHERIT_DOT_FRAMES = 3 * FRAMES_PER_SEC;
static constexpr int STATIC_SEEN_FRAMES = 15 * 60 * FRAMES_PER_SEC;

const bool CRangedObservation::verify = std::getenv("CIRCUIT_VERIFY_RANGED_SHARED") != nullptr;

static bool Same(float a,float b) { return a==b || (std::isnan(a) && std::isnan(b)); }
static bool Same(const AIFloat3& a,const AIFloat3& b) { return Same(a.x,b.x) && Same(a.y,b.y) && Same(a.z,b.z); }

CRangedObservation::CRangedObservation(CAllyTeam* allyTeam, CCircuitAI* reader)
	: allyTeam(allyTeam), reader(reader), order(MAX_UNITS)
{
	const float width=float(reader->GetMap()->GetWidth()*SQUARE_SIZE);
	const float height=float(reader->GetMap()->GetHeight()*SQUARE_SIZE);
	enemies.Configure(width,height); staticHazards.Configure(width,height); ghostHazards.Configure(width,height);
	clusterValues.Configure(int(width/CLUSTER_CELL)+1,int(height/CLUSTER_CELL)+1);
	friendCells.Configure(width,height);
	seen.resize(MAX_UNITS);
	// 2026-12-20 flat tables (see BuildContacts). Sized once, never resized: MetadataFor hands out references.
	const size_t definitionCount=size_t(reader->GetDefCount())+1;
	metaByDef.resize(definitionCount); metaKnown.assign(definitionCount,0); jamByDef.assign(definitionCount,-1.f);
	seenById.resize(MAX_UNITS);
	staticColumns=int(width/64.f)+1; staticRows=int(height/64.f)+1;
	staticGrid.resize(size_t(staticColumns)*size_t(staticRows));
	if(std::getenv("CIRCUIT_VERIFY_RANGED_FOLD")!=nullptr) legacy=std::make_unique<Legacy>(width,height);
	if(verify) {
		verifyEnemies.Configure(width,height); verifyStatic.Configure(width,height);
		verifyClusters.Configure(int(width/CLUSTER_CELL)+1,int(height/CLUSTER_CELL)+1);
		legacyCells.Configure(width,height);
	}
}

void CRangedObservation::Invalidate()
{
	++epoch; reader=nullptr;
	contactFrame=friendFrame=-1;
	std::fill(prototypeFrames.begin(),prototypeFrames.end(),-1);
	for(auto& s:seen) s.frame=-1;
}

// The facts of one unit type, read from the engine once per type and game load.
static void FillMetadata(CCircuitDef* def, CRangedObservation::Metadata& m)
{
	auto* ud = def->GetDef();
	m = {float(ud->GetRadarRadius()), float(ud->GetJammerRadius()), def->GetLosRadius(), ud->GetArmorType()};
	const auto& params = ud->GetCustomParams();
	const auto level = params.find("techlevel");
	if (level != params.end()) m.tech = float(std::atof(level->second.c_str()));
	m.dps = def->GetSurfaceDps();  // D-433
	// D-430: the largest splash of any mount, for the line's spacing.
	for (auto* raw : ud->GetWeaponMounts()) {
		const std::unique_ptr<springai::WeaponMount> mount(raw);
		const std::unique_ptr<springai::WeaponDef> wd(mount->GetWeaponDef());
		if (wd && !wd->IsShield()) m.maxSplash = std::max(m.maxSplash, wd->GetAreaOfEffect());
	}
	const std::unique_ptr<springai::WeaponDef> explosion(ud->GetDeathExplosion());
	if(explosion) {
		const std::unique_ptr<springai::Damage> damage(explosion->GetDamage());
		const auto types=damage ? damage->GetTypes() : std::vector<float>{};
		if(std::any_of(types.begin(),types.end(),[](float value){return value>0.f;}))
			m.explosionRadius=explosion->GetAreaOfEffect();
	}
}

const CRangedObservation::Metadata& CRangedObservation::MetadataFor(CCircuitDef* def)
{
	// 2026-12-20: an array slot per definition id (was a hash lookup per contact per rebuild).
	const int id = def->GetId();
	if (id >= 0 && size_t(id) < metaByDef.size()) {
		Metadata& m = metaByDef[size_t(id)];
		if (!metaKnown[size_t(id)]) { metaKnown[size_t(id)] = 1; FillMetadata(def, m); }
		return m;
	}
	auto [it, fresh] = metadata.try_emplace(id);
	if (fresh) FillMetadata(def, it->second);
	return it->second;
}

void CRangedObservation::AcquireContacts(CCircuitAI* ai)
{
	reader=ai;
	const int now=ai->GetLastFrame();
	const unsigned revision=allyTeam->GetEnemyRevision();
	if(contactFrame==now && contactRevision==revision && contactEpoch==epoch) {
		if(verify) VerifyContacts(ai);
		return;
	}
	performance::Scope measured(ai,performance::RANGED_ENEMIES);
	if(legacy) FoldVerify(ai);
	else {
		BuildContacts(ai,contacts,objectives,enemies,staticHazards,clusterValues,bounds,true);
		BuildGhosts(ai);
	}
	contactFrame=now; contactRevision=revision; contactEpoch=epoch; ++contactGeneration;
}

// The loop below is bound by memory: one scattered enemy record (about 190 bytes, three cache lines) per
// iteration. Asking for the record a few iterations ahead lets those misses overlap instead of queueing.
// A hint only: no effect on results, and none at all on a compiler without it.
static constexpr size_t WALK_AHEAD = 8;
static inline void FetchAhead(const CEnemyUnit* e)
{
#if defined(__GNUC__) || defined(__clang__)
	const char* p=reinterpret_cast<const char*>(e);  // address arithmetic for the hint only, never read through
	__builtin_prefetch(p); __builtin_prefetch(p+64); __builtin_prefetch(p+128);
#else
	(void)e;
#endif
}

// The jammer and ghost parts of the one walk (the first halves of the two walks BuildGhosts used to make):
// an identified, living enemy with a jammer radius is a jammer wherever it was last known; an identified armed
// structure out of radar and LOS is a ghost candidate. Reads the enemy record only, so noting it here, before
// the contact code runs, gives what the later walks read. BuildGhosts finishes the candidates.
void CRangedObservation::NoteGhostInputs(int id, CEnemyUnit* e)
{
	CCircuitDef* d=e->GetCircuitDef();
	if(d==nullptr) return;
	const auto& g=e->GetData();
	if(!(g.losStatus & (SEnemyData::DEAD|SEnemyData::DYING))) {
		// Jammer radius per definition is read once and cached (an array slot; a map before 2026-12-20).
		const int defId=d->GetId();
		float radius;
		if(defId>=0 && size_t(defId)<jamByDef.size()) {
			float& slot=jamByDef[size_t(defId)];
			if(slot<0.f) slot=float(d->GetDef()->GetJammerRadius());
			radius=slot;
		} else radius=float(d->GetDef()->GetJammerRadius());
		if(radius>0.f && std::isfinite(e->GetPos().x)) jammers.emplace_back(e->GetPos(),radius);
	}
	if(e->IsInRadarOrLOS()) return;
	if (d->IsMobile() || d->IsAbleToFly() || d->IsRoleSuper() || !d->HasSurfToLand()
		|| (g.losStatus & (SEnemyData::DEAD|SEnemyData::DYING|SEnemyData::NEUTRAL|SEnemyData::HIDDEN))
		|| (e->IsIgnore() && !d->IsIgnore()) || e->IsBeingBuilt()
		|| !std::isfinite(e->GetPos().x) || !std::isfinite(e->GetPos().z)) return;
	ghostCandidates.push_back({id,e});
}

// The pre-D-462 CRangedWorld::Refresh enemy pass, minus the per-AI history
// writes (CRangedWorld::ObserveHistory). Same filters, fields and order.
//
// Owner 2026-12-20 (follow-up to the artillery enemy grid: stop the ranged path walking every enemy several
// times a frame). Per rebuild this used to be three walks over the ally team's whole enemy map (contacts here,
// then jammers and ghosts in BuildGhosts), each paying the memory miss on every record again, plus a hash
// lookup per enemy for the type facts, the last LOS identity and the structure memory. Now, with E enemies:
//  - one walk: the map's nodes are copied once into `walk` (same order, O(E), reused buffer); with `scan` the
//    loop also notes each jammer and ghost candidate (NoteGhostInputs), and BuildGhosts finishes the candidates
//    after the loop against the complete jammer list: same order, same writes, at the same point as before;
//  - the records are fetched ahead of use (FetchAhead);
//  - type facts, LOS identities and the structure memory are array slots (see the header), O(1) without hashing.
// Nothing about what is read or decided changes: same contacts in the same order, same side effects, same
// engine calls. Proof per build: CIRCUIT_VERIFY_RANGED_FOLD=1 runs the previous code (Legacy, below) on its own
// copy of the state and compares everything ("[RangedFold]" once a game minute with both CPU costs,
// "[RangedDiff]" on a mismatch). scan=false (the INV-247 oracle's private build) leaves the ghost scratch alone.
void CRangedObservation::BuildContacts(CCircuitAI* ai, std::vector<Contact>& out, std::vector<int>& outObjectives,
                                       ranged::SpatialIndex& outEnemies, ranged::SpatialIndex& outStatic,
                                       ranged::CellStore<float>& outClusters, ContactBounds& outBounds, bool scan)
{
	out.clear(); outObjectives.clear(); outClusters.Clear(); outEnemies.Clear(); outStatic.Clear();
	outBounds=ContactBounds{};
	const int now=ai->GetLastFrame();
	if(now-seenDefsPruned>=SEEN_DEF_FRAMES) {
		seenDefsPruned=now;
		// seenById needs no pruning: its reader checks the entry's age, which is all the erase decided.
		for(auto it=seenDefs.begin();it!=seenDefs.end();) it=(now-it->second.frame>SEEN_DEF_FRAMES) ? seenDefs.erase(it) : std::next(it);
	}
	if(now-stillPruned>=FRAMES_PER_SEC*10) {
		stillPruned=now;
		for(auto it=stillDots.begin();it!=stillDots.end();) it=(now-it->second.seen>FRAMES_PER_SEC*5) ? stillDots.erase(it) : std::next(it);
		// Same moment and rule as the map's erase: an emptied slot is a missing entry.
		for(StaticSeen& slot:staticGrid) if(slot.def!=nullptr && now-slot.frame>STATIC_SEEN_FRAMES) slot=StaticSeen{};
		for(auto it=staticSeen.begin();it!=staticSeen.end();) it=(now-it->second.frame>STATIC_SEEN_FRAMES) ? staticSeen.erase(it) : std::next(it);
	}
	// The one walk over the enemy map: its nodes in their own order.
	walk.clear();
	{
		const auto& all=ai->GetEnemyManager()->GetEnemyUnits();
		walk.reserve(all.size());
		for (const auto& [unitId,enemy]:all) walk.push_back({unitId,enemy});
	}
	if(scan) { jammers.clear(); ghostCandidates.clear(); }
	const size_t walkCount=walk.size();
	// Profile threat suppression must not erase an actual weapon's coverage.
	// Respect true fog, neutral/dying contacts and BAR's explicit ignoredByAI.
	for (size_t walkIndex=0;walkIndex<walkCount;++walkIndex) {
		if(walkIndex+WALK_AHEAD<walkCount && walk[walkIndex+WALK_AHEAD].enemy!=nullptr) FetchAhead(walk[walkIndex+WALK_AHEAD].enemy);
		const int id=walk[walkIndex].id; CEnemyUnit* const e=walk[walkIndex].enemy;
		if(scan && e!=nullptr) NoteGhostInputs(id,e);
		// D-507: an identified structure seen before stays a contact out of
		// sight (it cannot move; a player remembers its ghost): its reach keeps
		// guarding moves and assessments. Shots still need sight or radar.
		const bool remembered=e && !e->IsInRadarOrLOS() && e->GetCircuitDef() && !e->GetCircuitDef()->IsMobile();
		if (!e || (!e->IsInRadarOrLOS() && !remembered)) continue;
		const auto& data=e->GetData();
		if (data.losStatus & (SEnemyData::DEAD|SEnemyData::DYING|SEnemyData::NEUTRAL|SEnemyData::HIDDEN)) continue;
		// Owner 2026-12-12: a closed (switched off, armored) Bulwark/Pulsar/Bastion cannot fire: no
		// hazard and no target until it is seen open again (CEnemyManager::WatchClosed).
		if (e->IsClosedIgnored()) continue;
		if (e->IsIgnore() && (!e->GetCircuitDef() || !e->GetCircuitDef()->IsIgnore()
			|| e->GetUnit()->GetRulesParamFloat("ignoredByAI",0.f)>0.f)) continue;
		Contact c; c.id=id; c.def=e->GetCircuitDef(); c.pos=e->GetPos();
		if(!c.def) {
			// Unidentified radar contacts can support low-priority blind fire,
			// but never invented precision identities, HP or threat estimates.
			c.pos.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(c.pos.x,c.pos.z);
			c.airDot=e->GetPos().y>c.pos.y+60.f; // radar height error is small; aircraft fly higher
			{ const SeenDef* known=SeenFind(id); if(known!=nullptr && now-known->frame<=SEEN_DEF_FRAMES) c.seenDef=known->def; }
			c.mobile=true;
			// D-294: the engine reports a radar dot's velocity (UpdateInRadarData);
			// a shooter uses it to tell a slow or stationary dot (blind shot
			// allowed) from one too fast for its shell. Zero until sampled.
			c.velocity=e->GetVel()*30.f;
			// Owner 2026-11-23 (radar-only arena: the Bertha was never identified and
			// survivors wandered). A ground dot within 24 of where it was first seen,
			// for STILL_DOT_FRAMES, is a still dot. A still dot standing where a
			// structure was seen (live or ghost, within 48) takes that structure's
			// identity: hazard, heavy porc and top target rules then apply to it.
			if(!c.airDot) {
				auto& s=stillDots[id];
				if(s.since<0 || s.pos.SqDistance2D(c.pos)>24.f*24.f) { s.pos=c.pos; s.since=now; }
				s.seen=now;
				if(now-s.since>=STILL_DOT_FRAMES) c.stillDot=true;
				if(now-s.since>=INHERIT_DOT_FRAMES) {
					const int cx=int(c.pos.x/64.f), cz=int(c.pos.z/64.f);
					CCircuitDef* inherit=nullptr; float best=48.f*48.f;
					for(int dx=-1;dx<=1;++dx) for(int dz=-1;dz<=1;++dz) {
						const StaticSeen* known=StaticFind(cx+dx,cz+dz);
						if(known==nullptr) continue;
						const float d2=known->pos.SqDistance2D(c.pos);
						if(d2<best) { best=d2; inherit=known->def; }
					}
					if(inherit!=nullptr) { c.def=inherit; c.inherited=true; c.stillDot=false; }
				}
			}
			if(!c.def) {
				outEnemies.Add(P(c.pos),int(out.size())); outObjectives.push_back(int(out.size()));
				out.push_back(c); continue;
			}
		}
		c.velocity=e->GetVel()*30.f;
		if(c.inherited) {
			// No LOS data: the definition's full health and cost, the dot's own radius.
			c.health=std::max(1.f,c.def->GetHealth()); c.radius=std::max(16.f,e->GetRadius()); c.cost=c.def->GetCostM(); c.los=false;
		} else {
			c.health=std::max(1.f,e->GetHealth());
			c.radius=e->GetRadius(); c.cost=e->GetCost(); c.los=e->IsInLOS();
		}
		if(c.los) SeenSlot(id)={c.def,now};
		if(!c.inherited && !c.def->IsMobile() && !c.def->IsAbleToFly()) {
			auto& s=StaticSlot(int(c.pos.x/64.f),int(c.pos.z/64.f));
			s.def=c.def; s.pos=c.pos; s.frame=now;
		}
		c.mobile=c.def->IsMobile();
		c.armed=c.def->HasSurfToLand() && (c.inherited || (!e->IsBeingBuilt() && !e->IsDisarmed() && !e->IsParalyzed()));
		if(e->IsIgnore() && !c.inherited) {
			// The legacy enemy cache intentionally stops health/velocity
			// updates for profile-ignored contacts. Refresh only observable
			// fields here, without changing the global cache or other roles.
			c.velocity=e->GetUnit()->GetVel()*30.f;
			if(c.los) {
				c.health=std::max(1.f,e->GetUnit()->GetHealth());
				c.armed=c.def->HasSurfToLand() && !e->GetUnit()->IsBeingBuilt()
					&& !e->GetUnit()->IsParalyzed() && e->GetUnit()->GetRulesParamFloat("disarmed",0.f)<=0.f;
			}
		}
		c.groundRange=c.armed ? c.def->GetMaxRange(CCircuitDef::RangeType::LAND) : 0.f;
		// Definition facts are immutable for this game load. Resolve once
		// per type, not once per candidate mount in every shooter's hot loop.
		const auto& meta=MetadataFor(c.def);
		c.armor=meta.armor; c.explosionRadius=meta.explosionRadius; c.tech=meta.tech; c.dps=meta.dps;
		c.hazardRadius=std::max(c.armed ? c.groundRange+c.radius : 0.f,c.explosionRadius);
		outBounds.largestRange=std::max(outBounds.largestRange,c.hazardRadius);
		// Reclaimers can be unarmed and exceed 600 elmos (including the
		// advanced Legion construction turret). Keep this separate from the
		// legacy weapon bound so existing ranged-query semantics stay exact.
		outBounds.largestCohortHazard=std::max(outBounds.largestCohortHazard,std::max(c.hazardRadius,
			c.def->IsAbleToReclaim()?c.def->GetBuildDistance()+c.radius:0.f));
		if(!(c.hazardRadius<=0.f)) {
			outBounds.nonnegativeHazardCosts=outBounds.nonnegativeHazardCosts && std::isfinite(c.cost) && c.cost>=0.f;
			if(!c.mobile) {
				outStatic.Add(P(c.pos),int(out.size()));
				outBounds.largestStaticRange=std::max(outBounds.largestStaticRange,c.hazardRadius);
				outBounds.finiteStaticHazards=outBounds.finiteStaticHazards && std::isfinite(c.hazardRadius);
			}
		}
		outEnemies.Add(P(c.pos),int(out.size()));
		if (!c.def->IsAbleToFly()) outObjectives.push_back(int(out.size()));
		out.push_back(c);
		outClusters.Get(int(c.pos.x/CLUSTER_CELL),int(c.pos.z/CLUSTER_CELL))+=c.cost;
	}
	// A small shared strategic shortlist bounds distant selection per shooter.
	// Local contacts are never truncated; nearby emergencies retain response.
	const auto rank = [&out](int a,int b) {
		const auto& x=out[a]; const auto& y=out[b];
		const float vx=x.cost*(x.mobile?1.f:2.f), vy=y.cost*(y.mobile?1.f:2.f);
		return vx==vy ? x.id<y.id : vx>vy;
	};
	// Fixed shortlist: O(E log 16), rather than sorting every enemy per frame.
	std::partial_sort(outObjectives.begin(),outObjectives.begin()+std::min(OBJECTIVE_COUNT,outObjectives.size()),outObjectives.end(),rank);
	if (outObjectives.size()>OBJECTIVE_COUNT) outObjectives.resize(OBJECTIVE_COUNT);
}

// Owner 2026-11-02: ghost porc. An identified armed structure out of radar
// and LOS whose spot has not been seen empty (the map manager sets HIDDEN
// then; same rule as BattleAnalysis' ghost images). Last-known state only:
// no engine reads. Moved here from CRangedWorld::Refresh at the D-462 merge.
void CRangedObservation::BuildGhosts(CCircuitAI* ai)
{
	ghosts.clear(); ghostHazards.Clear(); largestGhostHazard=0.f;
	// Owner 2026-11-21 (Swirly Rock Daedalus idle): a structure cannot move, so a
	// ghost whose spot lies inside our radar coverage with no blip there is gone
	// (killed out of LOS: artillery, nuke, lolcannon). It stood ~1,300 from AI 13's
	// gantry and halted every march leg there for minutes. Kept when the spot is
	// within a known enemy jammer's radius + 128 (a jammed live tower) or the
	// definition is stealthy.
	// 2026-12-20: the jammers and the candidates (every filter that reads only the enemy record) were noted by
	// the contact walk (NoteGhostInputs), in the enemy map's order; this finishes them the way the walk here did.
	CMapManager* mapMgr=ai->GetMapManager();
	int staleRadar=0;
	for (const WalkItem& item:ghostCandidates) {
		const int id=item.id; CEnemyUnit* const e=item.enemy;
		CCircuitDef* gd=e->GetCircuitDef();
		if (mapMgr!=nullptr && !gd->IsStealth() && mapMgr->IsInRadar(e->GetPos())
			&& std::none_of(jammers.begin(),jammers.end(),[&](const auto& j){ return j.first.SqDistance2D(e->GetPos())<SQUARE(j.second+128.f); })) {
			++staleRadar; continue;
		}
		Contact c; c.id=id; c.def=gd; c.pos=e->GetPos(); c.ghost=true;
		c.health=std::max(1.f,e->GetHealth()); c.radius=e->GetRadius(); c.cost=e->GetCost();
		c.armed=true; c.groundRange=gd->GetMaxRange(CCircuitDef::RangeType::LAND);
		// Ghosts past the longest configurable ghost reach are never read.
		if (!(c.groundRange>0.f) || c.groundRange>ranged_policy_defaults::GHOST_PORC_MAX_RANGE) continue;
		const auto& meta=MetadataFor(gd);
		c.armor=meta.armor; c.explosionRadius=meta.explosionRadius; c.tech=meta.tech;
		c.hazardRadius=std::max(c.groundRange+c.radius,c.explosionRadius);
		if (!std::isfinite(c.hazardRadius) || !std::isfinite(c.cost) || c.cost<0.f) continue;
		largestGhostHazard=std::max(largestGhostHazard,c.hazardRadius);
		ghostHazards.Add(P(c.pos),int(ghosts.size()));
		ghosts.push_back(c);
		{ auto& s=StaticSlot(int(c.pos.x/64.f),int(c.pos.z/64.f)); s.def=gd; s.pos=c.pos; s.frame=ai->GetLastFrame(); }   // owner 2026-11-23
	}
	static const bool trace=std::getenv("CIRCUIT_RANGED_TRACE")!=nullptr;
	static int lastStaleLog=-100000;
	if (trace && staleRadar>0 && ai->GetLastFrame()>=lastStaleLog+300) {
		lastStaleLog=ai->GetLastFrame();
		ai->LOG("RANGEDTRACE: ghosts kept=%u dropped_in_radar=%d jammers=%u",unsigned(ghosts.size()),staleRadar,unsigned(jammers.size()));
	}
	ghostCandidates.clear();  // its pointers are only good for this rebuild
}


// ---- CIRCUIT_VERIFY_RANGED_FOLD oracle ---------------------------------------------------------------------------
// The contact and ghost code as it was before 2026-12-20, unchanged (three walks, hash maps), on its own copy of
// the state it keeps between builds, so both implementations see the same enemy records and engine answers in a
// frame and must give the same contacts, shortlist, bounds and ghosts every build. Never in a normal game.
struct CRangedObservation::Legacy {
	Legacy(float width,float height) {
		enemies.Configure(width,height); staticHazards.Configure(width,height); ghostHazards.Configure(width,height);
		clusterValues.Configure(int(width/CLUSTER_CELL)+1,int(height/CLUSTER_CELL)+1);
	}
	void BuildContacts(CCircuitAI* ai);
	void BuildGhosts(CCircuitAI* ai);
	const Metadata& MetadataFor(CCircuitDef* def) {
		auto [it, fresh] = metadata.try_emplace(def->GetId());
		if (fresh) FillMetadata(def, it->second);
		return it->second;
	}
	std::vector<Contact> contacts, ghosts;
	std::vector<int> objectives;
	ranged::SpatialIndex enemies, staticHazards, ghostHazards;
	ranged::CellStore<float> clusterValues;
	ContactBounds bounds;
	float largestGhostHazard = 0.f;
	std::unordered_map<int,Metadata> metadata;
	std::unordered_map<int,float> jamRadius;
	std::unordered_map<int,SeenDef> seenDefs;
	int seenDefsPruned = 0;
	std::unordered_map<int,StillDot> stillDots;
	std::unordered_map<long long,StaticSeen> staticSeen;
	int stillPruned = 0;
	// Totals. A build that runs first in a frame meets the enemy records cold, the second one warm; the order
	// alternates, so "first" compares like with like. Cycles: CPU the thread really ran (artyprof::ThreadCycles).
	uint64_t builds = 0, differ = 0, enemyCount = 0, contactCount = 0, ghostCount = 0;
	uint64_t newFirst = 0, newSecond = 0, oldFirst = 0, oldSecond = 0;
	int minute = -1;
};

void CRangedObservation::Legacy::BuildContacts(CCircuitAI* ai)
{
	std::vector<Contact>& out=contacts; std::vector<int>& outObjectives=objectives;
	ranged::SpatialIndex& outEnemies=enemies; ranged::SpatialIndex& outStatic=staticHazards;
	ranged::CellStore<float>& outClusters=clusterValues; ContactBounds& outBounds=bounds;
	out.clear(); outObjectives.clear(); outClusters.Clear(); outEnemies.Clear(); outStatic.Clear();
	outBounds=ContactBounds{};
	const int now=ai->GetLastFrame();
	if(now-seenDefsPruned>=SEEN_DEF_FRAMES) {
		seenDefsPruned=now;
		for(auto it=seenDefs.begin();it!=seenDefs.end();) it=(now-it->second.frame>SEEN_DEF_FRAMES) ? seenDefs.erase(it) : std::next(it);
	}
	if(now-stillPruned>=FRAMES_PER_SEC*10) {
		stillPruned=now;
		for(auto it=stillDots.begin();it!=stillDots.end();) it=(now-it->second.seen>FRAMES_PER_SEC*5) ? stillDots.erase(it) : std::next(it);
		for(auto it=staticSeen.begin();it!=staticSeen.end();) it=(now-it->second.frame>STATIC_SEEN_FRAMES) ? staticSeen.erase(it) : std::next(it);
	}
	// Profile threat suppression must not erase an actual weapon's coverage.
	// Respect true fog, neutral/dying contacts and BAR's explicit ignoredByAI.
	for (const auto& [id,e]:ai->GetEnemyManager()->GetEnemyUnits()) {
		// D-507: an identified structure seen before stays a contact out of
		// sight (it cannot move; a player remembers its ghost): its reach keeps
		// guarding moves and assessments. Shots still need sight or radar.
		const bool remembered=e && !e->IsInRadarOrLOS() && e->GetCircuitDef() && !e->GetCircuitDef()->IsMobile();
		if (!e || (!e->IsInRadarOrLOS() && !remembered)) continue;
		const auto& data=e->GetData();
		if (data.losStatus & (SEnemyData::DEAD|SEnemyData::DYING|SEnemyData::NEUTRAL|SEnemyData::HIDDEN)) continue;
		// Owner 2026-12-12: a closed (switched off, armored) Bulwark/Pulsar/Bastion cannot fire: no
		// hazard and no target until it is seen open again (CEnemyManager::WatchClosed).
		if (e->IsClosedIgnored()) continue;
		if (e->IsIgnore() && (!e->GetCircuitDef() || !e->GetCircuitDef()->IsIgnore()
			|| e->GetUnit()->GetRulesParamFloat("ignoredByAI",0.f)>0.f)) continue;
		Contact c; c.id=id; c.def=e->GetCircuitDef(); c.pos=e->GetPos();
		if(!c.def) {
			// Unidentified radar contacts can support low-priority blind fire,
			// but never invented precision identities, HP or threat estimates.
			c.pos.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(c.pos.x,c.pos.z);
			c.airDot=e->GetPos().y>c.pos.y+60.f; // radar height error is small; aircraft fly higher
			{ const auto seenIt=seenDefs.find(id); if(seenIt!=seenDefs.end() && now-seenIt->second.frame<=SEEN_DEF_FRAMES) c.seenDef=seenIt->second.def; }
			c.mobile=true;
			// D-294: the engine reports a radar dot's velocity (UpdateInRadarData);
			// a shooter uses it to tell a slow or stationary dot (blind shot
			// allowed) from one too fast for its shell. Zero until sampled.
			c.velocity=e->GetVel()*30.f;
			// Owner 2026-11-23 (radar-only arena: the Bertha was never identified and
			// survivors wandered). A ground dot within 24 of where it was first seen,
			// for STILL_DOT_FRAMES, is a still dot. A still dot standing where a
			// structure was seen (live or ghost, within 48) takes that structure's
			// identity: hazard, heavy porc and top target rules then apply to it.
			if(!c.airDot) {
				auto& s=stillDots[id];
				if(s.since<0 || s.pos.SqDistance2D(c.pos)>24.f*24.f) { s.pos=c.pos; s.since=now; }
				s.seen=now;
				if(now-s.since>=STILL_DOT_FRAMES) c.stillDot=true;
				if(now-s.since>=INHERIT_DOT_FRAMES) {
					const int cx=int(c.pos.x/64.f), cz=int(c.pos.z/64.f);
					CCircuitDef* inherit=nullptr; float best=48.f*48.f;
					for(int dx=-1;dx<=1;++dx) for(int dz=-1;dz<=1;++dz) {
						const auto it=staticSeen.find((long long)(cx+dx)*100000+(cz+dz));
						if(it==staticSeen.end()) continue;
						const float d2=it->second.pos.SqDistance2D(c.pos);
						if(d2<best) { best=d2; inherit=it->second.def; }
					}
					if(inherit!=nullptr) { c.def=inherit; c.inherited=true; c.stillDot=false; }
				}
			}
			if(!c.def) {
				outEnemies.Add(P(c.pos),int(out.size())); outObjectives.push_back(int(out.size()));
				out.push_back(c); continue;
			}
		}
		c.velocity=e->GetVel()*30.f;
		if(c.inherited) {
			// No LOS data: the definition's full health and cost, the dot's own radius.
			c.health=std::max(1.f,c.def->GetHealth()); c.radius=std::max(16.f,e->GetRadius()); c.cost=c.def->GetCostM(); c.los=false;
		} else {
			c.health=std::max(1.f,e->GetHealth());
			c.radius=e->GetRadius(); c.cost=e->GetCost(); c.los=e->IsInLOS();
		}
		if(c.los) seenDefs[id]={c.def,now};
		if(!c.inherited && !c.def->IsMobile() && !c.def->IsAbleToFly()) {
			auto& s=staticSeen[(long long)int(c.pos.x/64.f)*100000+int(c.pos.z/64.f)];
			s.def=c.def; s.pos=c.pos; s.frame=now;
		}
		c.mobile=c.def->IsMobile();
		c.armed=c.def->HasSurfToLand() && (c.inherited || (!e->IsBeingBuilt() && !e->IsDisarmed() && !e->IsParalyzed()));
		if(e->IsIgnore() && !c.inherited) {
			// The legacy enemy cache intentionally stops health/velocity
			// updates for profile-ignored contacts. Refresh only observable
			// fields here, without changing the global cache or other roles.
			c.velocity=e->GetUnit()->GetVel()*30.f;
			if(c.los) {
				c.health=std::max(1.f,e->GetUnit()->GetHealth());
				c.armed=c.def->HasSurfToLand() && !e->GetUnit()->IsBeingBuilt()
					&& !e->GetUnit()->IsParalyzed() && e->GetUnit()->GetRulesParamFloat("disarmed",0.f)<=0.f;
			}
		}
		c.groundRange=c.armed ? c.def->GetMaxRange(CCircuitDef::RangeType::LAND) : 0.f;
		// Definition facts are immutable for this game load. Resolve once
		// per type, not once per candidate mount in every shooter's hot loop.
		const auto& meta=MetadataFor(c.def);
		c.armor=meta.armor; c.explosionRadius=meta.explosionRadius; c.tech=meta.tech; c.dps=meta.dps;
		c.hazardRadius=std::max(c.armed ? c.groundRange+c.radius : 0.f,c.explosionRadius);
		outBounds.largestRange=std::max(outBounds.largestRange,c.hazardRadius);
		// Reclaimers can be unarmed and exceed 600 elmos (including the
		// advanced Legion construction turret). Keep this separate from the
		// legacy weapon bound so existing ranged-query semantics stay exact.
		outBounds.largestCohortHazard=std::max(outBounds.largestCohortHazard,std::max(c.hazardRadius,
			c.def->IsAbleToReclaim()?c.def->GetBuildDistance()+c.radius:0.f));
		if(!(c.hazardRadius<=0.f)) {
			outBounds.nonnegativeHazardCosts=outBounds.nonnegativeHazardCosts && std::isfinite(c.cost) && c.cost>=0.f;
			if(!c.mobile) {
				outStatic.Add(P(c.pos),int(out.size()));
				outBounds.largestStaticRange=std::max(outBounds.largestStaticRange,c.hazardRadius);
				outBounds.finiteStaticHazards=outBounds.finiteStaticHazards && std::isfinite(c.hazardRadius);
			}
		}
		outEnemies.Add(P(c.pos),int(out.size()));
		if (!c.def->IsAbleToFly()) outObjectives.push_back(int(out.size()));
		out.push_back(c);
		outClusters.Get(int(c.pos.x/CLUSTER_CELL),int(c.pos.z/CLUSTER_CELL))+=c.cost;
	}
	// A small shared strategic shortlist bounds distant selection per shooter.
	// Local contacts are never truncated; nearby emergencies retain response.
	const auto rank = [&out](int a,int b) {
		const auto& x=out[a]; const auto& y=out[b];
		const float vx=x.cost*(x.mobile?1.f:2.f), vy=y.cost*(y.mobile?1.f:2.f);
		return vx==vy ? x.id<y.id : vx>vy;
	};
	// Fixed shortlist: O(E log 16), rather than sorting every enemy per frame.
	std::partial_sort(outObjectives.begin(),outObjectives.begin()+std::min(OBJECTIVE_COUNT,outObjectives.size()),outObjectives.end(),rank);
	if (outObjectives.size()>OBJECTIVE_COUNT) outObjectives.resize(OBJECTIVE_COUNT);
}

void CRangedObservation::Legacy::BuildGhosts(CCircuitAI* ai)
{
	ghosts.clear(); ghostHazards.Clear(); largestGhostHazard=0.f;
	// Owner 2026-11-21 (Swirly Rock Daedalus idle): a structure cannot move, so a
	// ghost whose spot lies inside our radar coverage with no blip there is gone
	// (killed out of LOS: artillery, nuke, lolcannon). It stood ~1,300 from AI 13's
	// gantry and halted every march leg there for minutes. Kept when the spot is
	// within a known enemy jammer's radius + 128 (a jammed live tower) or the
	// definition is stealthy. Jammer radius per def is read once and cached.
	std::vector<std::pair<AIFloat3,float>> jammers;
	for (const auto& [jid,je]:ai->GetEnemyManager()->GetEnemyUnits()) {
		if (!je) continue;
		CCircuitDef* jd=je->GetCircuitDef();
		if (!jd || (je->GetData().losStatus & (SEnemyData::DEAD|SEnemyData::DYING))) continue;
		auto it=jamRadius.find(jd->GetId());
		if (it==jamRadius.end()) it=jamRadius.emplace(jd->GetId(),float(jd->GetDef()->GetJammerRadius())).first;
		if (it->second>0.f && std::isfinite(je->GetPos().x)) jammers.emplace_back(je->GetPos(),it->second);
	}
	CMapManager* mapMgr=ai->GetMapManager();
	int staleRadar=0;
	for (const auto& [id,e]:ai->GetEnemyManager()->GetEnemyUnits()) {
		if (!e || e->IsInRadarOrLOS()) continue;
		const auto& g=e->GetData();
		CCircuitDef* gd=e->GetCircuitDef();
		if (!gd || gd->IsMobile() || gd->IsAbleToFly() || gd->IsRoleSuper() || !gd->HasSurfToLand()
			|| (g.losStatus & (SEnemyData::DEAD|SEnemyData::DYING|SEnemyData::NEUTRAL|SEnemyData::HIDDEN))
			|| (e->IsIgnore() && !gd->IsIgnore()) || e->IsBeingBuilt()
			|| !std::isfinite(e->GetPos().x) || !std::isfinite(e->GetPos().z)) continue;
		if (mapMgr!=nullptr && !gd->IsStealth() && mapMgr->IsInRadar(e->GetPos())
			&& std::none_of(jammers.begin(),jammers.end(),[&](const auto& j){ return j.first.SqDistance2D(e->GetPos())<SQUARE(j.second+128.f); })) {
			++staleRadar; continue;
		}
		Contact c; c.id=id; c.def=gd; c.pos=e->GetPos(); c.ghost=true;
		c.health=std::max(1.f,e->GetHealth()); c.radius=e->GetRadius(); c.cost=e->GetCost();
		c.armed=true; c.groundRange=gd->GetMaxRange(CCircuitDef::RangeType::LAND);
		// Ghosts past the longest configurable ghost reach are never read.
		if (!(c.groundRange>0.f) || c.groundRange>ranged_policy_defaults::GHOST_PORC_MAX_RANGE) continue;
		const auto& meta=MetadataFor(gd);
		c.armor=meta.armor; c.explosionRadius=meta.explosionRadius; c.tech=meta.tech;
		c.hazardRadius=std::max(c.groundRange+c.radius,c.explosionRadius);
		if (!std::isfinite(c.hazardRadius) || !std::isfinite(c.cost) || c.cost<0.f) continue;
		largestGhostHazard=std::max(largestGhostHazard,c.hazardRadius);
		ghostHazards.Add(P(c.pos),int(ghosts.size()));
		ghosts.push_back(c);
		{ auto& s=staticSeen[(long long)int(c.pos.x/64.f)*100000+int(c.pos.z/64.f)]; s.def=gd; s.pos=c.pos; s.frame=ai->GetLastFrame(); }   // owner 2026-11-23
	}
	(void)staleRadar;
}

CRangedObservation::~CRangedObservation() = default;

void CRangedObservation::FoldVerify(CCircuitAI* ai)
{
	Legacy& old=*legacy;
	const bool newRunsFirst=(old.builds & 1)==0;
	const uint64_t t0=artyprof::ThreadCycles();
	if(newRunsFirst) { BuildContacts(ai,contacts,objectives,enemies,staticHazards,clusterValues,bounds,true); BuildGhosts(ai); }
	else { old.BuildContacts(ai); old.BuildGhosts(ai); }
	const uint64_t t1=artyprof::ThreadCycles();
	if(newRunsFirst) { old.BuildContacts(ai); old.BuildGhosts(ai); }
	else { BuildContacts(ai,contacts,objectives,enemies,staticHazards,clusterValues,bounds,true); BuildGhosts(ai); }
	const uint64_t t2=artyprof::ThreadCycles();
	if(newRunsFirst) { old.newFirst+=t1-t0; old.oldSecond+=t2-t1; } else { old.oldFirst+=t1-t0; old.newSecond+=t2-t1; }
	++old.builds; old.enemyCount+=walk.size(); old.contactCount+=contacts.size(); old.ghostCount+=ghosts.size();

	const auto same=[](const Contact& a,const Contact& b) {
		return a.id==b.id && a.armor==b.armor && a.def==b.def && Same(a.pos,b.pos) && Same(a.velocity,b.velocity)
			&& Same(a.health,b.health) && Same(a.radius,b.radius) && Same(a.cost,b.cost) && Same(a.groundRange,b.groundRange)
			&& Same(a.explosionRadius,b.explosionRadius) && Same(a.hazardRadius,b.hazardRadius) && Same(a.tech,b.tech)
			&& Same(a.dps,b.dps) && a.los==b.los && a.armed==b.armed && a.mobile==b.mobile && a.ghost==b.ghost
			&& a.airDot==b.airDot && a.seenDef==b.seenDef && a.stillDot==b.stillDot && a.inherited==b.inherited;
	};
	const char* what=nullptr; size_t at=0;
	if(contacts.size()!=old.contacts.size()) what="contact count";
	else if(ghosts.size()!=old.ghosts.size()) what="ghost count";
	else if(objectives!=old.objectives) what="shortlist";
	else if(!(Same(bounds.largestRange,old.bounds.largestRange) && Same(bounds.largestStaticRange,old.bounds.largestStaticRange)
		&& Same(bounds.largestCohortHazard,old.bounds.largestCohortHazard)
		&& bounds.nonnegativeHazardCosts==old.bounds.nonnegativeHazardCosts && bounds.finiteStaticHazards==old.bounds.finiteStaticHazards)) what="bounds";
	else if(!Same(largestGhostHazard,old.largestGhostHazard)) what="ghost bound";
	for(size_t i=0;what==nullptr && i<contacts.size();++i) if(!same(contacts[i],old.contacts[i])) { what="contact"; at=i; }
	for(size_t i=0;what==nullptr && i<ghosts.size();++i) if(!same(ghosts[i],old.ghosts[i])) { what="ghost"; at=i; }
	if(what==nullptr) {
		// The value grid adds costs in contact order: equal contacts give equal sums, checked all the same.
		for(size_t i=0;what==nullptr && i<contacts.size();++i) {
			const int x=int(contacts[i].pos.x/CLUSTER_CELL), z=int(contacts[i].pos.z/CLUSTER_CELL);
			const float* a=clusterValues.Find(x,z); const float* b=old.clusterValues.Find(x,z);
			if((a==nullptr)!=(b==nullptr) || (a!=nullptr && !Same(*a,*b))) { what="value grid"; at=i; }
		}
	}
	if(what!=nullptr && ++old.differ<=20)
		ai->LOG("[RangedDiff] team %d frame %d: %s differs at %u (new %u contacts %u ghosts, old %u contacts %u ghosts)",
			ai->GetTeamId(),ai->GetLastFrame(),what,unsigned(at),unsigned(contacts.size()),unsigned(ghosts.size()),
			unsigned(old.contacts.size()),unsigned(old.ghosts.size()));
	const int minute=ai->GetLastFrame()/(FRAMES_PER_SEC*60);
	if(minute!=old.minute) {
		old.minute=minute;
		const double perMs=artyprof::CyclesPerMs();
		const double k=perMs>0.0 ? 1.0/perMs : 0.0;
		ai->LOG("[RangedFold] min=%i ally=%i builds=%llu differ=%llu enemies=%llu contacts=%llu ghosts=%llu newFirstMs=%.1f oldFirstMs=%.1f newSecondMs=%.1f oldSecondMs=%.1f",
			minute,ai->GetAllyTeamId(),(unsigned long long)old.builds,(unsigned long long)old.differ,(unsigned long long)old.enemyCount,
			(unsigned long long)old.contactCount,(unsigned long long)old.ghostCount,
			double(old.newFirst)*k,double(old.oldFirst)*k,double(old.newSecond)*k,double(old.oldSecond)*k);
	}
}

void CRangedObservation::VerifyContacts(CCircuitAI* ai)
{
	ContactBounds fresh;
	BuildContacts(ai,verifyContacts,verifyObjectives,verifyEnemies,verifyStatic,verifyClusters,fresh,false);
	bool equal=verifyContacts.size()==contacts.size() && verifyObjectives==objectives
		&& Same(fresh.largestRange,bounds.largestRange) && Same(fresh.largestStaticRange,bounds.largestStaticRange)
		&& Same(fresh.largestCohortHazard,bounds.largestCohortHazard)
		&& fresh.nonnegativeHazardCosts==bounds.nonnegativeHazardCosts && fresh.finiteStaticHazards==bounds.finiteStaticHazards;
	for(size_t i=0;equal && i<contacts.size();++i) {
		const auto& a=contacts[i]; const auto& b=verifyContacts[i];
		equal=a.id==b.id && a.armor==b.armor && a.def==b.def && Same(a.pos,b.pos) && Same(a.velocity,b.velocity)
			&& Same(a.health,b.health) && Same(a.radius,b.radius) && Same(a.cost,b.cost) && Same(a.groundRange,b.groundRange)
			&& Same(a.explosionRadius,b.explosionRadius) && Same(a.hazardRadius,b.hazardRadius) && Same(a.tech,b.tech)
			&& a.los==b.los && a.armed==b.armed && a.mobile==b.mobile;
		if(equal) {
			const int x=int(a.pos.x/CLUSTER_CELL), z=int(a.pos.z/CLUSTER_CELL);
			const float* shared=clusterValues.Find(x,z); const float* own=verifyClusters.Find(x,z);
			equal=(shared==nullptr)==(own==nullptr) && (!shared || Same(*shared,*own));
		}
	}
	if(!equal) ai->LOG("[INVARIANT] INV-247 shared ranged contacts differ from a private build (team %d frame %d)",ai->GetTeamId(),ai->GetLastFrame());
}

const CRangedObservation::Friend* CRangedObservation::PrototypeFor(int definitionId)
{
	// Definitions and their (mutable) ranged policy are read from the ally
	// team's authority, as the private snapshot did; restamped every frame.
	CCircuitAI* authority=allyTeam->GetAuthority();
	const size_t definitionCount=size_t(authority->GetDefCount())+1;
	if(prototypes.size()!=definitionCount) {
		prototypes.resize(definitionCount);
		prototypeFrames.assign(definitionCount,-1);
	}
	if(definitionId<=0 || size_t(definitionId)>=definitionCount) return nullptr;
	auto& prototype=prototypes[definitionId];
	if(prototypeFrames[definitionId]!=friendFrame) {
		prototypeFrames[definitionId]=friendFrame;
		auto* definition=authority->GetCircuitDef(definitionId);
		prototype.def=definition->IsAbleToFly() ? nullptr : definition;
		if(prototype.def) {
			const auto& meta=MetadataFor(definition);
			prototype.radius=definition->GetRadius();
			prototype.screen=definition->IsAttacker() && (!definition->HasEngagementPolicy() || definition->GetRangedPolicy().coordinated);
			prototype.radar=meta.radar; prototype.jammer=meta.jammer; prototype.los=meta.los;
			// D-295: O(D) per frame with the existing prototype; never per unit.
			prototype.range=prototype.screen ? definition->GetMaxRange(CCircuitDef::RangeType::LAND) : 0.f;
			prototype.assist=definition->HasEngagementPolicy() && definition->GetRangedPolicy().assistRadius>0.f;
		}
	}
	return prototype.def ? &prototype : nullptr;
}

const CRangedObservation::Friend* CRangedObservation::Observe(int id)
{
	// Each allied unit's definition id and position are read once per frame,
	// whichever cell query (or the full read) meets it first.
	Seen scratch; Seen& s=(id>=0 && size_t(id)<seen.size()) ? seen[size_t(id)] : scratch;
	if(s.frame!=friendFrame) {
		s.frame=friendFrame; s.ground=false;
		s.index=reader->GetCallback()->Unit_GetDefId(id);
		const Friend* prototype=PrototypeFor(s.index);
		if(prototype) {
			float raw[3]; reader->GetUnitAPI()->GetPosition(id,raw);
			s.pos=AIFloat3(raw[0],raw[1],raw[2]); terrain::CTerrainData::CorrectPosition(s.pos);
			s.ground=true;
		}
	}
	if(!s.ground) return nullptr;
	observed=prototypes[size_t(s.index)]; observed.id=id; observed.pos=s.pos; observed.combatHealth=-1.f;
	return &observed;
}

const CRangedObservation::Friend* CRangedObservation::ObserveDirect(int id)
{
	// Same reads as Observe, in the same order, without caching.
	const int definitionId=reader->GetCallback()->Unit_GetDefId(id);
	const Friend* prototype=PrototypeFor(definitionId);
	if(!prototype) return nullptr;
	float raw[3]; reader->GetUnitAPI()->GetPosition(id,raw);
	observed=*prototype; observed.id=id; observed.combatHealth=-1.f;
	observed.pos=AIFloat3(raw[0],raw[1],raw[2]); terrain::CTerrainData::CorrectPosition(observed.pos);
	return &observed;
}

int CRangedObservation::AppendFriend(const Friend& friendly)
{
	friends.push_back(friendly);
	loadedRadius=std::max(loadedRadius,friendly.radius);
	if(friendly.screen && !friendly.assist) screenRange=std::max(screenRange,friendly.range);
	return int(friends.size())-1;
}

void CRangedObservation::ResetFriends(int frame)
{
	if(verify && friendFrame>=0) CompareLegacyFriends();
	preferFull=friendFrame>=0 && FullReadCheaper(friendCells.Touched());
	cellSpend=0.0;
	friends.clear(); friendCells.Reset(); screenRange=loadedRadius=0.f; cellsLoaded=false;
	friendFrame=frame; friendEpoch=epoch;
	if(verify) CaptureLegacyFriends();
	// A frame expected to need the whole side reads it now, so every query
	// of the frame can use the exact largest friend radius (FriendRadius).
	if(preferFull) LoadAllFriends();
}

void CRangedObservation::BindFriends(CCircuitAI* ai)
{
	reader=ai;
	if(friendFrame!=ai->GetLastFrame() || friendEpoch!=epoch) ResetFriends(ai->GetLastFrame());
}

float CRangedObservation::FriendRadius()
{
	// Complete: the largest radius of all friends, the pre-D-462 value.
	// Partial: an upper bound, which widens exact broad phases only.
	return friendCells.Complete() ? loadedRadius : FriendRadiusBound();
}

float CRangedObservation::FriendRadiusBound()
{
	if(radiusEpoch!=epoch || radiusBound<0.f) {
		radiusBound=0.f; radiusEpoch=epoch;
		for(auto& definition:allyTeam->GetAuthority()->GetCircuitDefs())
			if(!definition.IsAbleToFly()) radiusBound=std::max(radiusBound,definition.GetRadius());
	}
	return radiusBound;
}

void CRangedObservation::LoadCell(int x,int z)
{
	const bool measuredCosts=cellCost>=0.0 && fullCost>=0.0;
	if(preferFull || (measuredCosts ? cellSpend+cellCost>fullCost : friendCells.Touched()>=FRIEND_FULL_READ_CELLS)) {
		LoadAllFriends(x,z);
		return;
	}
	performance::Scope measured(reader,performance::RANGED_FRIENDS);
	const auto start=CostClock::now();
	cellsLoaded=true;
	const float size=friendCells.CellSize();
	const bool border=x==0 || z==0 || x==friendCells.Columns()-1 || z==friendCells.Rows()-1;
	const float radius=size*HALF_DIAGONAL+FRIEND_QUAD_DRIFT_MARGIN+(border?FRIEND_EDGE_MARGIN:0.f);
	const AIFloat3 center((float(x)+.5f)*size,0.f,(float(z)+.5f)*size);
	// The callback wrapper reuses its result vector; copy before further reads.
	const auto& found=reader->GetCallback()->GetFriendlyUnitIdsIn(center,radius,false);
	local.assign(found.begin(),found.end());
	// Ascending IDs inside a cell: the order a full sorted read inserts them.
	std::sort(local.begin(),local.end());
	for(const int id:local) {
		const Friend* observed=Observe(id);
		if(!observed || friendCells.Coord(observed->pos.x)!=x || friendCells.Coord(observed->pos.z)!=z) continue;
		friendCells.Append(x,z,AppendFriend(*observed));
	}
	const double spent=Elapsed(start);
	cellSpend+=spent;
	cellCost=cellCost<0.0 ? spent : cellCost+FRIEND_COST_SMOOTHING*(spent-cellCost);
}

bool CRangedObservation::FullReadCheaper(int cells) const
{
	if(cellCost<0.0 || fullCost<0.0) return cells>=FRIEND_FULL_READ_CELLS;
	return double(cells)*cellCost>fullCost;
}

void CRangedObservation::LoadAllFriends(int adoptX,int adoptZ)
{
	if(friendCells.Complete()) return;
	performance::Scope measured(reader,performance::RANGED_FRIENDS);
	const auto start=CostClock::now();
	const int count=reader->GetUnitAPI()->GetFriendlyUnitIds(ids);
	order.Sort(ids,count);
	const int pass=friendCells.BeginPass();
	// Called from inside a cell load: that cell is marked loaded but empty.
	if(adoptX>=0) friendCells.Adopt(adoptX,adoptZ,pass);
	// Before any cell load, no unit was observed this frame and none will be
	// after this read: skip the per-unit cache (one random write per unit).
	const bool fresh=!cellsLoaded;
	for(int i=0;i<count;++i) {
		const int id=ids[i];
		const Friend* observed=fresh ? ObserveDirect(id) : Observe(id);
		if(!observed) continue;
		const int x=friendCells.Coord(observed->pos.x), z=friendCells.Coord(observed->pos.z);
		if(!friendCells.Admit(x,z,pass)) continue;
		friendCells.Append(x,z,AppendFriend(*observed));
	}
	friendCells.MarkComplete();
	const double spent=Elapsed(start);
	fullCost=fullCost<0.0 ? spent : fullCost+FRIEND_COST_SMOOTHING*(spent-fullCost);
}

void CRangedObservation::CaptureLegacyFriends()
{
	// The pre-D-462 full read, with its own engine calls and no shared cache.
	legacyFriends.clear(); legacyCells.Clear(); legacyScreenRange=legacyRadius=0.f;
	legacyFrame=friendFrame;
	std::vector<int> all;
	const int count=reader->GetUnitAPI()->GetFriendlyUnitIds(all);
	std::sort(all.begin(),all.begin()+count);
	CCircuitAI* authority=allyTeam->GetAuthority();
	for(int i=0;i<count;++i) {
		const int id=all[i];
		const int definitionId=reader->GetCallback()->Unit_GetDefId(id);
		if(definitionId<=0 || definitionId>authority->GetDefCount()) continue;
		auto* definition=authority->GetCircuitDef(definitionId);
		if(definition->IsAbleToFly()) continue;
		float raw[3]; reader->GetUnitAPI()->GetPosition(id,raw);
		AIFloat3 position(raw[0],raw[1],raw[2]); terrain::CTerrainData::CorrectPosition(position);
		Friend f; f.id=id; f.pos=position; f.def=definition; f.radius=definition->GetRadius();
		f.screen=definition->IsAttacker() && (!definition->HasEngagementPolicy() || definition->GetRangedPolicy().coordinated);
		const auto& meta=MetadataFor(definition);
		f.radar=meta.radar; f.jammer=meta.jammer; f.los=meta.los;
		f.range=f.screen ? definition->GetMaxRange(CCircuitDef::RangeType::LAND) : 0.f;
		f.assist=definition->HasEngagementPolicy() && definition->GetRangedPolicy().assistRadius>0.f;
		legacyRadius=std::max(legacyRadius,f.radius);
		if(f.screen && !f.assist) legacyScreenRange=std::max(legacyScreenRange,f.range);
		legacyCells.Add(P(f.pos),int(legacyFriends.size()));
		legacyFriends.push_back(f);
	}
}

void CRangedObservation::CompareLegacyFriends()
{
	if(legacyFrame!=friendFrame || reader==nullptr) return;
	bool equal=true;
	size_t loaded=0;
	const float size=friendCells.CellSize();
	for(int z=0;equal && z<friendCells.Rows();++z) for(int x=0;equal && x<friendCells.Columns();++x) {
		const auto* values=friendCells.Values(x,z);
		if(!values) continue;
		std::vector<int> expected;
		legacyCells.Query({(float(x)+.5f)*size,(float(z)+.5f)*size},0.f,[&](int i) { expected.push_back(i); });
		equal=expected.size()==values->size();
		for(size_t k=0;equal && k<expected.size();++k) {
			const auto& a=friends[size_t((*values)[k])]; const auto& b=legacyFriends[size_t(expected[k])];
			equal=a.id==b.id && Same(a.pos,b.pos) && a.def==b.def && Same(a.radius,b.radius) && a.screen==b.screen
				&& Same(a.radar,b.radar) && Same(a.jammer,b.jammer) && Same(a.los,b.los) && Same(a.range,b.range) && a.assist==b.assist;
		}
		loaded+=values->size();
	}
	// INV-148: every loaded friend (ID, position, definition, radius, sensors,
	// screen and range) equals the legacy sorted full read, cell by cell.
	if(!equal) reader->LOG("[INVARIANT] INV-148 ranged friends differ from the legacy full read (team %d frame %d)",reader->GetTeamId(),friendFrame);
	// INV-248: the bounds and completeness that size every friend query.
	bool bounds=FriendRadiusBound()>=legacyRadius;
	if(friendCells.Complete()) bounds=bounds && loaded==legacyFriends.size()
		&& Same(screenRange,legacyScreenRange) && Same(loadedRadius,legacyRadius);
	if(!bounds) reader->LOG("[INVARIANT] INV-248 ranged friend bounds or completeness differ from a full read (team %d frame %d)",reader->GetTeamId(),friendFrame);
}
}
