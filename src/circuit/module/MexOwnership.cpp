#include "module/EconomyManager.h"
#include <algorithm>
#include <functional>
#include <iterator>
#include "resource/MexNavigation.h"
#include "resource/MetalManager.h"
#include "terrain/TerrainManager.h"
#include "setup/SetupManager.h"
#include "unit/ally/AllyUnit.h"
#include "spring/SpringCallback.h"
#include "map/ThreatMap.h"
#include "unit/CircuitUnit.h"
#include "unit/enemy/EnemyManager.h"
#include "util/Defines.h"
#include "util/Utils.h"
#include "CircuitAI.h"

#include "Log.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <functional>
#include <cstdio>

namespace circuit {
using springai::AIFloat3;
namespace {
bool ValidMexPosition(const AIFloat3& p) {
    return std::isfinite(p.x) && std::isfinite(p.y) && std::isfinite(p.z)
        && p.x >= 0 && p.z >= 0 && p.x < CTerrainManager::GetTerrainWidth()
        && p.z < CTerrainManager::GetTerrainHeight();
}
}

void CEconomyManager::SetMexOwnership(bool enabled, float seconds) {
    mexNavigationEnabled = enabled;
    mexOwnershipUntil = std::isfinite(seconds) ? int(std::clamp(seconds, 0.f, 86400.f) * FRAMES_PER_SEC) : 0;
    mexOwnersDirty = true;
}

bool CEconomyManager::IsMexOwnershipActive() const {
    return mexNavigationEnabled && mex_navigation::Protected(circuit->GetLastFrame(), mexOwnershipUntil);
}

void CEconomyManager::SetMexAllyStart(int team, const AIFloat3& pos, int commander) {
    if (team == circuit->GetTeamId() || !ValidMexPosition(pos)) return;
    auto* unit = circuit->GetFriendlyUnit(commander);
    auto* def = unit ? unit->GetCircuitDef() : nullptr;
    auto it = mexStarts.find(team);
    if (it == mexStarts.end()) {
        SMexStart start;
        start.pos = pos;
        if (def) start.definition = def->GetId();
        mexStarts.emplace(team, std::move(start));
        mexOwnersDirty = true;
    } else if (def && it->second.definition < 0) {
        it->second.definition = def->GetId();
        it->second.distance.clear();
        mexOwnersDirty = true;
    }
}

// Range checks use actual terrain elevation, even for script positions with y=0.
// Search only the local build-radius square: O((range / 64)^2), no full area scan.
// A null movement area is not proof of flight (stranded ground units also have it).
bool CEconomyManager::CanReachMex(CCircuitUnit* builder, const AIFloat3& pos) {
    auto* terrain = circuit->GetTerrainManager();
    if (!builder || !ValidMexPosition(pos)) return false;
    if (!IsMexSpotSafe(builder, pos)) return false;  // owner 2026-11-02: every mex selector asks this
    const auto* def = builder->GetCircuitDef();
    const float range = def->GetBuildDistance();
    if (!mexNavigationEnabled) return terrain->CanReachAtSafe(builder, pos, range);
    if (circuit->GetThreatMap()->GetThreatAt(builder, pos) > THREAT_MIN) return false;  // own layer, not the last one set
    if (def->IsAbleToFly()) return true;
    const auto* data = terrain->GetAreaData();
    const AIFloat3 target(pos.x, data->GetElevationAt(pos.x, pos.z), pos.z);
    const auto from = builder->GetPos(circuit->GetLastFrame());
    if (mex_navigation::InBuildRange(from.x-target.x, from.y-target.y, from.z-target.z, range)) return true;
    if (!def->IsMobile() || !builder->GetArea()) return false;
    const auto* area = builder->GetArea();
    const int pitch = terrain->GetConvertStoP(), width = terrain->GetSectorXSize(), height = terrain->GetSectorZSize();
    // TerrainManager may snap a stranded unit to a distant component. That
    // component cannot prove an exit from an isolated mountain or island.
    if (!ValidMexPosition(from)) return false;
    const int origin = terrain->GetSectorIndex(from);
    if (area->sector.find(origin) == area->sector.end()) {
        bool connected = false;
        const int sx=origin%width, sz=origin/width;
        for (int z=std::max(0,sz-1); z<=std::min(height-1,sz+1); ++z)
            for (int x=std::max(0,sx-1); x<=std::min(width-1,sx+1); ++x) {
                const auto& p=data->sector[z*width+x].position;
                if (area->sector.find(z*width+x)!=area->sector.end()
                    && mex_navigation::InBuildRange(p.x-from.x,p.y-from.y,p.z-from.z,float(pitch))) connected=true;
            }
        if (!connected) return false;
    }
    for (int z = std::max(0, int((pos.z-range)/pitch)); z <= std::min(height-1, int((pos.z+range)/pitch)); ++z)
        for (int x = std::max(0, int((pos.x-range)/pitch)); x <= std::min(width-1, int((pos.x+range)/pitch)); ++x) {
            if (area->sector.find(z*width+x) == area->sector.end()) continue;
            const auto& point = data->sector[z*width+x].position;
            if (mex_navigation::InBuildRange(point.x-target.x, point.y-target.y, point.z-target.z, range)) return true;
        }
    return false;
}

// Mex safety (owner 2026-11-02): "t1 and t2 cons that are building t1 and t2
// mexes should validate with the threat map whether the planned mex is safe".
// Played: constructors walked onto spots under idle enemy armies and scouted
// porc. Two holes: CanReachMex / CanReachAtSafe read whichever threat layer the
// last SetThreatType left (script policy runs first, often after an aircraft,
// whose air layer has no LLT/HLT in it), and script MEXUP orders are NOW
// priority, which MakeBuilderTask's safety check skips. This check reads the
// builder's own layer and, independently of the threat map's gradient, every
// known armed enemy structure: in LOS or radar, or a ghost whose spot has not
// been seen empty (the map manager sets HIDDEN then).
void CEconomyManager::RefreshMexPorc() {
    const int frame = circuit->GetLastFrame();
    if (frame - mexPorcFrame < FRAMES_PER_SEC) return;
    mexPorcFrame = frame;
    mexPorc.clear();
    for (const auto& kv : circuit->GetEnemyManager()->GetEnemyUnits()) {
        const CEnemyUnit* e = kv.second;
        if (e == nullptr) continue;
        CCircuitDef* edef = e->GetCircuitDef();
        if (edef == nullptr || edef->IsMobile() || edef->IsAbleToFly() || !edef->HasSurfToLand()) continue;
        const auto& g = e->GetData();
        if ((g.losStatus & (SEnemyData::DEAD | SEnemyData::DYING | SEnemyData::NEUTRAL | SEnemyData::HIDDEN))
            || (e->IsIgnore() && !edef->IsIgnore()) || e->IsBeingBuilt()) continue;
        const AIFloat3& p = e->GetPos();
        if (!std::isfinite(p.x) || !std::isfinite(p.z)) continue;
        const float range = edef->GetMaxRange(CCircuitDef::RangeType::LAND);
        if (!(range > 0.f) || range > mexSafety.porcMaxRange) continue;
        const float reach = range + mexSafety.porcMargin;
        mexPorc.push_back({p, reach * reach, reach, edef, range});
    }
}

// Owner 2026-12-11: "rezbots should not wander into the visual range of enemy
// units to reclaim. They should retreat beyond their range and wait until they
// are killed or leave." A rez bot's keep-out list = the porc discs plus, for
// every armed enemy ground/sea unit in LOS (or radar, type known), a disc of
// max(sight, weapon range) + margin. Aircraft are left out (they cross the map
// in seconds; a rez bot cannot outrun them).
const std::vector<CEconomyManager::SMexPorc>& CEconomyManager::KeepList(const CCircuitUnit* unit) {
    RefreshMexPorc();
    if (!rezPorcKeepout.sight || !IsRezPorcGuarded(unit)) return mexPorc;
    const int frame = circuit->GetLastFrame();
    if (frame - rezKeepFrame < FRAMES_PER_SEC) return rezKeep;
    rezKeepFrame = frame;
    rezKeep = mexPorc;
    for (const auto& kv : circuit->GetEnemyManager()->GetEnemyUnits()) {
        const CEnemyUnit* e = kv.second;
        if (e == nullptr) continue;
        CCircuitDef* edef = e->GetCircuitDef();
        if (edef == nullptr || !edef->IsMobile() || edef->IsAbleToFly() || !edef->HasSurfToLand()) continue;
        const auto& g = e->GetData();
        if (g.losStatus & (SEnemyData::DEAD | SEnemyData::DYING | SEnemyData::NEUTRAL | SEnemyData::HIDDEN)) continue;
        if (!g.IsInLOS() && !(rezPorcKeepout.sightRadar && g.IsInRadar())) continue;
        if (e->IsBeingBuilt()) continue;
        const AIFloat3& p = e->GetPos();
        if (!std::isfinite(p.x) || !std::isfinite(p.z)) continue;
        const float range = edef->GetMaxRange(CCircuitDef::RangeType::LAND);
        const float keep = std::max(edef->GetLosRadius(), std::min(range, mexSafety.porcMaxRange)) + rezPorcKeepout.sightMargin;
        if (!(keep > 0.f)) continue;
        SMexPorc m{p, keep * keep, keep, edef, range};
        m.keep = keep;
        rezKeep.push_back(m);
    }
    return rezKeep;
}

bool CEconomyManager::IsMexSpotSafe(CCircuitUnit* builder, const AIFloat3& pos, int* why) {
    if (why) *why = 0;
    if (!mexSafety.enabled || builder == nullptr || !ValidMexPosition(pos)) return true;
    const CCircuitDef* def = builder->GetCircuitDef();
    if (def->IsRoleComm()) return true;  // commanders fight; their controllers own their safety
    if (circuit->GetThreatMap()->GetThreatAt(builder, pos) > mexSafety.threat) {
        if (why) *why = 1;
        return false;
    }
    if (def->IsAbleToFly()) return true;  // ground porc: the air layer above already holds AA
    RefreshMexPorc();
    for (const SMexPorc& porc : mexPorc) {
        if (porc.pos.SqDistance2D(pos) < porc.reachSq) {
            if (why) *why = 2;
            return false;
        }
    }
    return true;
}

void CEconomyManager::LogMexUnsafe(CCircuitUnit* builder, const AIFloat3& pos, int why, const char* where, const char* kind) {
    ++mexUnsafeCount;
    const int frame = circuit->GetLastFrame();
    if (frame - mexUnsafeLogFrame < FRAMES_PER_SEC * 10) return;
    mexUnsafeLogFrame = frame;
    circuit->LOG("%s SAFETY: %s %i %s at (%.0f,%.0f): %s (%i refusals so far)", kind ? kind : "MEX",
        builder ? builder->GetCircuitDef()->GetDef()->GetName() : "?", builder ? builder->GetId() : -1, where,
        pos.x, pos.z, why == 2 ? "enemy porc in range" : "threat map", mexUnsafeCount);
}

bool CEconomyManager::IsConPorcGuarded(const CCircuitUnit* unit) {
    if (!conPorcSafety.enabled || (unit == nullptr) || unit->IsDead()) return false;
    const CCircuitDef* def = unit->GetCircuitDef();
    if ((def == nullptr) || def->IsRoleComm() || def->IsAbleToFly()) return false;
    auto it = conPorcSafety.byDef.find(def->GetId());
    if (it == conPorcSafety.byDef.end()) {
        const bool listed = conPorcSafety.units.count(def->GetDef()->GetName()) > 0;
        it = conPorcSafety.byDef.emplace(def->GetId(), listed).first;
    }
    return it->second;
}

float CEconomyManager::EnemyPorcClearance(const AIFloat3& pos) {
    float best = std::numeric_limits<float>::infinity();
    if (!std::isfinite(pos.x) || !std::isfinite(pos.z)) return best;
    RefreshMexPorc();
    for (const SMexPorc& porc : mexPorc) {
        best = std::min(best, std::sqrt(porc.pos.SqDistance2D(pos)) - porc.reach);
    }
    return best;
}

float CEconomyManager::EnemyPorcClearance(const AIFloat3& pos, const std::function<bool (CCircuitDef*)>& skip) {
    float best = std::numeric_limits<float>::infinity();
    if (!std::isfinite(pos.x) || !std::isfinite(pos.z)) return best;
    RefreshMexPorc();
    for (const SMexPorc& porc : mexPorc) {
        if (skip && skip(porc.def)) continue;
        best = std::min(best, std::sqrt(porc.pos.SqDistance2D(pos)) - porc.reach);
    }
    return best;
}

bool CEconomyManager::IsRezPorcGuarded(const CCircuitUnit* unit) {
    if (!rezPorcKeepout.enabled || (unit == nullptr) || unit->IsDead()) return false;
    const CCircuitDef* def = unit->GetCircuitDef();
    if ((def == nullptr) || def->IsRoleComm() || def->IsAbleToFly()) return false;
    auto it = rezPorcKeepout.byDef.find(def->GetId());
    if (it == rezPorcKeepout.byDef.end()) {
        const bool listed = rezPorcKeepout.units.count(def->GetDef()->GetName()) > 0;
        it = rezPorcKeepout.byDef.emplace(def->GetId(), listed).first;
    }
    return it->second;
}

bool CEconomyManager::IsPorcGuarded(const CCircuitUnit* unit) {
    return IsConPorcGuarded(unit) || IsRezPorcGuarded(unit);
}

float CEconomyManager::EnemyPorcClearance(const CCircuitUnit* unit, const AIFloat3& pos) {
    if (IsRezPorcGuarded(unit)) {
        // Owner 2026-11-15: rez bots keep out of 90% of the weapon range.
        float best = std::numeric_limits<float>::infinity();
        if (!std::isfinite(pos.x) || !std::isfinite(pos.z)) return best;
        for (const SMexPorc& porc : KeepList(unit)) {
            best = std::min(best, std::sqrt(porc.pos.SqDistance2D(pos)) - PorcKeepRadius(unit, porc));
        }
        return best;
    }
    if (IsConPorcGuarded(unit)) return EnemyPorcClearance(pos);
    return std::numeric_limits<float>::infinity();
}

// The keep-out radius of one porc for this unit: 90% of the weapon range for a
// rez bot, reach (range + porc_margin) for a construction vehicle or T2 con.
float CEconomyManager::PorcKeepRadius(const CCircuitUnit* unit, const SMexPorc& porc) {
    if (porc.keep > 0.f) return porc.keep;  // an enemy unit's sight disc (rez bots, owner 2026-12-11)
    return IsRezPorcGuarded(unit) ? porc.range * rezPorcKeepout.fraction : porc.reach;
}

bool CEconomyManager::IsPorcPathBlocked(const CCircuitUnit* unit, const AIFloat3& from, const AIFloat3& to, float extra) {
    // Rez bots (owner 2026-11-15); listed construction vehicles and T2 cons too
    // (owner 2026-11-18, Stronghold: T2 cons walked into Beamer/Annihilator
    // reach and their wrecks fed the enemy's reclaim and resurrection).
    if (!IsPorcGuarded(unit)) return false;
    if (!std::isfinite(from.x) || !std::isfinite(from.z) || !std::isfinite(to.x) || !std::isfinite(to.z)) return false;
    const float dx = to.x - from.x, dz = to.z - from.z;
    const float lenSq = dx * dx + dz * dz;
    for (const SMexPorc& porc : KeepList(unit)) {
        const float keep = PorcKeepRadius(unit, porc) + extra;
        const float keepSq = keep * keep;
        if (porc.pos.SqDistance2D(from) < keepSq) continue;  // already inside: walking out is allowed
        // Nearest point of the leg to the porc
        float t = (lenSq > 1.f) ? ((porc.pos.x - from.x) * dx + (porc.pos.z - from.z) * dz) / lenSq : 0.f;
        t = std::max(0.f, std::min(1.f, t));
        const float px = from.x + dx * t - porc.pos.x, pz = from.z + dz * t - porc.pos.z;
        if (px * px + pz * pz < keepSq) return true;
    }
    return false;
}

// Owner 2026-12-12 (King's Assault min 12, AI 14 + 15): rez bots flip-flopped between a job
// just outside a moving enemy's sight disc and the patrol fallback when the disc drifted over it
// (assign, refuse on the next update, assign again; up to 3 fallbacks in 0.3 s in the replay).
// A new job for a rez bot needs pick_margin clearance along its leg and at its spot, and none
// within refuse_radius of a spot it was pulled off in the last refuse_seconds. The keep check
// on a job already held stays at the edge (no margin), so the margin is the hysteresis band.
// Cost: O(keep list) like EnemyPorcClearance, plus O(refused spots of this unit) (a handful).
bool CEconomyManager::IsPorcPickBlocked(const CCircuitUnit* unit, const AIFloat3& from, const AIFloat3& at) {
    if (!IsPorcGuarded(unit)) return false;
    const float margin = IsRezPorcGuarded(unit) ? rezPorcKeepout.pickMargin : 0.f;
    if (EnemyPorcClearance(unit, at) < margin) return true;
    if (IsPorcPathBlocked(unit, from, at, margin)) return true;
    return IsPorcRefused(unit, at);
}

void CEconomyManager::NotePorcRefused(const CCircuitUnit* unit, const AIFloat3& spot) {
    if ((unit == nullptr) || !IsRezPorcGuarded(unit) || (rezPorcKeepout.refuseFrames <= 0)) return;
    if (!std::isfinite(spot.x) || !std::isfinite(spot.z) || (spot.x < 0.f)) return;
    const int frame = circuit->GetLastFrame();
    std::vector<SPorcRefused>& v = porcRefused[unit->GetId()];
    v.erase(std::remove_if(v.begin(), v.end(), [frame](const SPorcRefused& r) { return r.until <= frame; }), v.end());
    if (v.size() >= 8) v.erase(v.begin());  // bounded: the oldest goes
    v.push_back({spot, frame + rezPorcKeepout.refuseFrames});
    if (porcRefused.size() > 256) {  // dead units: sweep the expired
        for (auto it = porcRefused.begin(); it != porcRefused.end();) {
            auto& w = it->second;
            w.erase(std::remove_if(w.begin(), w.end(), [frame](const SPorcRefused& r) { return r.until <= frame; }), w.end());
            it = w.empty() ? porcRefused.erase(it) : std::next(it);
        }
    }
}

bool CEconomyManager::IsPorcRefused(const CCircuitUnit* unit, const AIFloat3& spot) {
    if ((unit == nullptr) || porcRefused.empty()) return false;
    auto it = porcRefused.find(unit->GetId());
    if (it == porcRefused.end()) return false;
    const int frame = circuit->GetLastFrame();
    const float rSq = rezPorcKeepout.refuseRadius * rezPorcKeepout.refuseRadius;
    for (const SPorcRefused& r : it->second) {
        if ((r.until > frame) && (r.pos.SqDistance2D(spot) < rSq)) return true;
    }
    return false;
}

bool CEconomyManager::PorcEscapePoint(const CCircuitUnit* unit, const AIFloat3& pos, float extra, AIFloat3& out) {
    if (!std::isfinite(pos.x) || !std::isfinite(pos.z)) return false;
    const std::vector<SMexPorc>& keepList = (unit != nullptr) ? KeepList(unit) : (RefreshMexPorc(), mexPorc);
    const AIFloat3 home = circuit->GetSetupManager()->GetBasePos();
    AIFloat3 p = pos;
    bool moved = false;
    // Overlapping discs: step out of the deepest, then out of any the new point
    // lands in (a few rounds; deeper porc lines than that are rare).
    for (int round = 0; round < 4; ++round) {
        const SMexPorc* deepest = nullptr;
        float worst = 0.f;
        for (const SMexPorc& porc : keepList) {
            const float keep = (unit != nullptr) ? PorcKeepRadius(unit, porc) : porc.reach;
            const float c = std::sqrt(porc.pos.SqDistance2D(p)) - keep;
            if (c < worst) { worst = c; deepest = &porc; }
        }
        if (deepest == nullptr) break;
        float dx = p.x - deepest->pos.x, dz = p.z - deepest->pos.z;
        float len = std::sqrt(dx * dx + dz * dz);
        if (len < 1.f) {  // on top of it: head for our start
            dx = home.x - deepest->pos.x; dz = home.z - deepest->pos.z;
            len = std::max(1.f, std::sqrt(dx * dx + dz * dz));
        }
        const float keep = ((unit != nullptr) ? PorcKeepRadius(unit, *deepest) : deepest->reach) + extra;
        p = AIFloat3(deepest->pos.x + dx / len * keep, pos.y, deepest->pos.z + dz / len * keep);
        CTerrainManager::CorrectPosition(p);
        moved = true;
    }
    if (moved) out = p;
    return moved;
}

bool CEconomyManager::MoveOutOfPorc(CCircuitUnit* unit) {
    // Rez bots (owner 2026-11-15); construction vehicles and T2 cons (owner 2026-11-18)
    if (!IsPorcGuarded(unit)) return false;
    const AIFloat3 pos = unit->GetPos(circuit->GetLastFrame());
    AIFloat3 to;
    if (!PorcEscapePoint(unit, pos, 150.f, to)) return false;
    TRY_UNIT(circuit, unit,
        unit->CmdMoveTo(to, UNIT_CMD_OPTION, circuit->GetLastFrame() + FRAMES_PER_SEC * 30);
    )
    LogConPorc(unit, pos, "move out", IsRezPorcGuarded(unit) ? "rez keep-out (porc reach or enemy sight)" : "porc reach");
    return true;
}

void CEconomyManager::LogConPorc(const CCircuitUnit* unit, const AIFloat3& pos, const char* where, const char* what) {
    ++conPorcCount;
    const int frame = circuit->GetLastFrame();
    if (frame - conPorcLogFrame < FRAMES_PER_SEC * 10) return;
    conPorcLogFrame = frame;
    const CCircuitDef* def = (unit != nullptr) ? unit->GetCircuitDef() : nullptr;
    circuit->LOG("CON SAFETY: %s %i %s %s at (%.0f,%.0f): enemy porc in range (%i refusals so far)",
        (def != nullptr) ? def->GetDef()->GetName() : "?", (unit != nullptr) ? unit->GetId() : -1,
        where, what ? what : "task", pos.x, pos.z, conPorcCount);
}

// The own start, added lazily: it is not announced through SetMexAllyStart.
void CEconomyManager::EnsureOwnMexStart() {
    const int ownTeam = circuit->GetTeamId();
    if (mexStarts.find(ownTeam) != mexStarts.end()) return;
    SMexStart own;
    own.pos = circuit->GetSetupManager()->GetStartPos();
    const auto* def = circuit->GetSetupManager()->GetCommChoice();
    if (def) own.definition = def->GetId();
    mexStarts.emplace(ownTeam, std::move(own));
    mexOwnersDirty = true;
}

// D-465: a geothermal vent only aircraft can serve, the RACE_AIR test of the
// mex race applied to a vent: no claimant start (own, and allies announced
// through SetMexAllyStart) reaches a legal ground construction stance within
// build range, in 3D. Without allied starts (mex navigation off) it judges by
// the own start only. Cost: each start's sector field is built once per
// height revision; a query is O(starts * (range / pitch)^2).
bool CEconomyManager::IsGeoAirOnly(const AIFloat3& pos) {
    if (!ValidMexPosition(pos)) return false;
    EnsureOwnMexStart();
    for (auto& entry : mexStarts) {
        if (std::isfinite(MexStartDistance(entry.second, pos))) return false;
    }
    return !mexStarts.empty();
}

float CEconomyManager::MexStartDistance(SMexStart& start, const AIFloat3& pos) {
    auto* terrain = circuit->GetTerrainManager();
    const auto* data = terrain->GetAreaData();
    auto* def = circuit->GetCircuitDefSafe(start.definition);
    if (!def) def = circuit->GetSetupManager()->GetCommChoice();
    const int mobile = def ? def->GetMobileId() : -1;
    if (mobile < 0 || std::size_t(mobile) >= data->mobileType.size()) return mex_navigation::Unreachable;
    const auto& sectors = data->mobileType[mobile].sector;
    const int width = terrain->GetSectorXSize(), height = terrain->GetSectorZSize();
    const int pitch = terrain->GetConvertStoP();
    if (start.distance.empty() || start.revision != data->heightRevision) {
        int source = terrain->GetSectorIndex(start.pos);
        const float sy = data->GetElevationAt(start.pos.x, start.pos.z);
        // The starting point may lie on a conservative sector boundary. Permit
        // only a local, height-compatible connector, never a remote island snap.
        float nearest = mex_navigation::Unreachable;
        int chosen = -1;
        const int sx = source%width, sz = source/width;
        for (int z=std::max(0,sz-1); z<=std::min(height-1,sz+1); ++z)
            for (int x=std::max(0,sx-1); x<=std::min(width-1,sx+1); ++x) {
                const int index=z*width+x;
                const auto& p=data->sector[index].position;
                if (!sectors[index].area || std::abs(p.y-sy)>pitch) continue;
                const float distance=std::hypot(p.x-start.pos.x,p.z-start.pos.z);
                if (distance<nearest) { nearest=distance; chosen=index; }
            }
        const auto* component = chosen < 0 ? nullptr : sectors[chosen].area;
        start.distance = mex_navigation::Distances(width,height,chosen,nearest,
            [&](int i) { return component && sectors[i].area==component; },
            [&](int a,int b) { const auto& p=data->sector[a].position; const auto& q=data->sector[b].position;
                return std::sqrt(p.SqDistance(q)); });
        start.revision=data->heightRevision;
    }
    // Walk to a legal construction stance, not through an unwalkable mex cell.
    const float range=def->GetBuildDistance();
    const float y=data->GetElevationAt(pos.x,pos.z);
    float best=mex_navigation::Unreachable;
    for (int z=std::max(0,int((pos.z-range)/pitch)); z<=std::min(height-1,int((pos.z+range)/pitch)); ++z)
        for (int x=std::max(0,int((pos.x-range)/pitch)); x<=std::min(width-1,int((pos.x+range)/pitch)); ++x) {
            const int i=z*width+x; const auto& p=data->sector[i].position;
            if (mex_navigation::InBuildRange(p.x-pos.x,p.y-y,p.z-pos.z,range)) best=std::min(best,start.distance[i]);
        }
    return best;
}

bool CEconomyManager::IsMexExpansionAllowed(const AIFloat3& pos, bool allyAware) {
    // While the opening window runs, start allocation is the only territorial
    // veto. Real occupied mexes and allied structure footprints are still
    // protected by their existing owners. After the window IsOwnSpot releases
    // every open spot (owner 2026-10-20, was the D-072 Voronoi split again,
    // D-327) and the ally-zone veto is gone too (owner 2026-10-30): a 900-elmo
    // zone round any ally building kept an unbuilt spot beside a TECH base
    // shut to every other ally.
    const bool owned = IsMexOwnershipActive() ? IsOwnSpot(pos) : (!allyAware || IsOwnSpot(pos));
    // D-387 (Cent): an ally's spot is built for that ally instead of skipped.
    // Asked only after a refusal, so admitted spots cost nothing extra.
    return owned || MexCaptureOwner(pos) >= 0;
}
}

/******************************************************************************
 D-352: mex ownership by theatre. Fields per announced class, the enemy sources
 from the start boxes (or the mirror of our starts), the lane partition and one
 resolved record per spot. Everything the rules read is roster data every ally
 holds, so allies agree on every owner (resource/MexTerritory.h).
******************************************************************************/
#include "module/BuilderManager.h"
#include "task/builder/BuilderTask.h"
#include "resource/MetalManager.h"
#include "util/Utils.h"
#include "terrain/FieldService.h"
#include "util/GameAttribute.h"

#include <limits>
#include <sstream>
#include <string>

namespace circuit {
using mex_territory::Entrant;
using mex_territory::Rule;

void CEconomyManager::SetMexTheatres(bool enabled, float theatreSeconds, float homeRadius) {
    mexTheatresEnabled = enabled;
    if (enabled) mexNavigationEnabled = true;
    mexTheatreUntil = !std::isfinite(theatreSeconds) || theatreSeconds < 0.f ? -1
        : int(std::clamp(theatreSeconds, 0.f, 86400.f) * FRAMES_PER_SEC);
    mexHomeRadius = std::isfinite(homeRadius) ? std::clamp(homeRadius, 0.f, 8192.f) : 900.f;
    mexTerritoryDirty = true;
}

// D-358: the partition is the field's corridor table, so the merge radius and
// share that shaped the old proximity merge are retired (accepted and ignored,
// the registered signature kept); the band radius still bounds a lane cluster.
void CEconomyManager::SetMexLaneSettings(float mergeRadius, float mergeShare, float bandRadius) {
    (void)mergeRadius; (void)mergeShare;
    if (std::isfinite(bandRadius)) mexLaneBandRadius = std::clamp(bandRadius, 0.f, 8192.f);
    mexTerritoryDirty = true;
}

// The field class a constructor definition moves in: hovers, ships (water
// under them), amphibious (dives), all-terrain, bots, vehicles; -1 aircraft.
static int FieldClassOfDef(CCircuitAI* circuit, int definition) {
    auto* def = circuit->GetCircuitDefSafe(definition);
    if (def == nullptr || def->IsAbleToFly()) return -1;
    auto* mt = circuit->GetTerrainManager()->GetMobileTypeById(def->GetMobileId());
    if (mt == nullptr) return -1;
    if (mt->canHover) return field::C_HOVER;
    if (mt->maxElevation < 0.f) return field::C_SHIP;
    if (mt->minElevation < -1000.f) return field::C_AMPH;
    if (mt->maxSlope > 0.8f) return field::C_ALLT;
    if (mt->maxSlope > 0.2f) return field::C_BOT;
    return field::C_VEH;
}

bool CEconomyManager::IsMexTheatreWindow() const {
    if (mexTheatreUntil < 0) return mex_navigation::Protected(circuit->GetLastFrame(), mexOwnershipUntil);
    if (mexTheatreUntil == 0) return true;
    return mex_navigation::Protected(circuit->GetLastFrame(), mexTheatreUntil);
}

static int DefinitionId(CCircuitAI* circuit, const char* name) {
    if (name == nullptr || *name == '\0') return -1;
    auto* def = circuit->GetCircuitDef(name);
    return def ? def->GetId() : -1;
}

void CEconomyManager::SetMexAllyClaim(int team, const AIFloat3& start, const AIFloat3& anchor,
        const char* groundDef, const char* classDef, int readyFrame, float secureSeconds,
        const char* combatDef, int combatReadyFrame, bool laneSpots) {
    if (!ValidMexPosition(start)) return;
    SMexClaim claim;
    claim.start = start;
    claim.anchor = ValidMexPosition(anchor) ? anchor : start;
    claim.groundDef = DefinitionId(circuit, groundDef);
    claim.classDef = DefinitionId(circuit, classDef);
    if (claim.classDef < 0) claim.classDef = claim.groundDef;
    if (claim.groundDef < 0) claim.groundDef = claim.classDef;
    claim.combatDef = DefinitionId(circuit, combatDef);
    claim.readyFrame = std::max(0, readyFrame);
    claim.combatReadyFrame = std::max(0, combatReadyFrame);
    claim.secureSeconds = std::isfinite(secureSeconds) ? std::clamp(secureSeconds, 0.f, 3600.f) : 0.f;
    claim.laneSpots = laneSpots;
    auto it = mexClaims.find(team);
    if (it != mexClaims.end()) {
        // A moved anchor or changed class drops the fields; a timing change only
        // invalidates the cached owners.
        SMexClaim& old = it->second;
        const bool same = old.start.SqDistance2D(claim.start) < 1.f && old.anchor.SqDistance2D(claim.anchor) < 1.f
            && old.groundDef == claim.groundDef && old.classDef == claim.classDef && old.combatDef == claim.combatDef;
        if (same) { claim.ground = std::move(old.ground); claim.cls = std::move(old.cls); claim.combat = std::move(old.combat); }
        old = std::move(claim);
    } else {
        mexClaims.emplace(team, std::move(claim));
    }
    mexTerritoryDirty = true;
}

void CEconomyManager::RemoveMexAllyClaim(int team) {
    if (mexClaims.erase(team) > 0) mexTerritoryDirty = true;
    if (mexCorridors.erase(team) > 0) mexTerritoryDirty = true;
}

// D-357: a FRONT ally's coverage corridor, as the roster broadcast it. The
// polyline is copied once per publication (a seat or endpoint change, rare);
// RebuildMexTerritory resolves clusters against it. An empty polyline clears.
void CEconomyManager::SetMexCorridor(int team, const std::vector<AIFloat3>& points, float halfWidth) {
    if (points.size() < 2 || !std::isfinite(halfWidth) || halfWidth <= 0.f) {
        if (mexCorridors.erase(team) > 0) mexTerritoryDirty = true;
        return;
    }
    SMexCorridor corridor;
    corridor.points.reserve(points.size());
    for (const auto& q : points) {
        if (!ValidMexPosition(q)) return;
        corridor.points.push_back(q);
    }
    corridor.halfWidth = std::clamp(halfWidth, 64.f, 2048.f);
    for (std::size_t i = 1; i < corridor.points.size(); ++i) corridor.length += std::sqrt(corridor.points[i].SqDistance2D(corridor.points[i - 1]));
    mexCorridors[team] = std::move(corridor);
    mexTerritoryDirty = true;
}

void CEconomyManager::SetMexSeaLane(const std::vector<AIFloat3>& seaSpots, float laneDistance, float slack, float homeRadius, float maxIsland, int maxSpots, bool archipelago, int mirror) {
    std::vector<AIFloat3> spots;
    for (const auto& q : seaSpots) if (ValidMexPosition(q)) spots.push_back(q);
    const float distance = std::isfinite(laneDistance) ? std::clamp(laneDistance, 0.f, 4096.f) : 0.f;
    const float margin = std::isfinite(slack) ? std::clamp(slack, 0.f, 2.f) : 0.15f;
    const float home = std::isfinite(homeRadius) ? std::clamp(homeRadius, 0.f, 8192.f) : 900.f;
    const float island = std::isfinite(maxIsland) ? std::max(0.f, maxIsland) : 0.f;
    const bool same = distance == mexSeaLaneDistance && margin == mexSeaLaneSlack && home == mexSeaLaneHome && island == mexSeaLaneMaxIsland && maxSpots == mexSeaLaneMaxSpots
        && archipelago == mexSeaLaneArchipelago && std::clamp(mirror, -1, 2) == mexSeaLaneMirror
        && spots.size() == mexSeaSpots.size()
        && std::equal(spots.begin(), spots.end(), mexSeaSpots.begin(), [](const AIFloat3& a, const AIFloat3& b) { return a.SqDistance2D(b) < 1.f; });
    if (same) return;
    mexSeaSpots = std::move(spots);
    mexSeaLaneDistance = distance;
    mexSeaLaneSlack = margin;
    mexSeaLaneHome = home;
    mexSeaLaneMaxIsland = island;
    mexSeaLaneMaxSpots = std::max(0, maxSpots);
    mexSeaLaneArchipelago = archipelago;
    mexSeaLaneMirror = std::clamp(mirror, -1, 2);
    mexSeaEnemyFields.clear();
    mexTerritoryDirty = true;
}

void CEconomyManager::SetMexSeaLaneKeep(const std::vector<AIFloat3>& points, float radius) {
    std::vector<AIFloat3> keep;
    for (const auto& q : points) if (ValidMexPosition(q)) keep.push_back(q);
    const float r = std::isfinite(radius) ? std::clamp(radius, 0.f, 8192.f) : 0.f;
    if (r == mexSeaLaneKeepRadius && keep.size() == mexSeaLaneKeep.size()
        && std::equal(keep.begin(), keep.end(), mexSeaLaneKeep.begin(), [](const AIFloat3& a, const AIFloat3& b) { return a.SqDistance2D(b) < 1.f; })) return;
    mexSeaLaneKeep = std::move(keep);
    mexSeaLaneKeepRadius = r;
    mexTerritoryDirty = true;
}

// Owner 2026-12-16 (The Rock Jungle M42/M50/M51/M59): the sea-lane island spots.
// O(naval claimants x sectors + spots x lane-radius sectors), with the territory.
//   enemy harbours: the configured SEA spots on the enemy side (nearest script
//     start within 1024 is an enemy's; else the enemy start box);
//   lane: for each allied naval claimant, the water sectors whose sailing
//     distance from its harbour plus to an enemy harbour is within (1 + slack)
//     of the shortest route, so both channels round an island count;
//   island: a dry spot no sector of the walking constructor class (BOT3, the
//     20-elmo wading depth of every land unit) within build range shares an
//     area with any start, beyond the home radius of every start;
//   owner: the claimant whose lane passes within laneDistance, nearest harbour first.
void CEconomyManager::ComputeMexSeaLanes(std::vector<int>& owner) {
    mexSeaLaneSpots = 0;
    // Stage counts, logged once per change: sea spots, enemy harbours, lanes,
    // band sectors, dry spots, beyond home, cut off, beside a lane.
    int nHarbour = 0, nLane = 0, nBand = 0, nDry = 0, nAway = 0, nCut = 0;
    std::string stage = "off", claimsText;
    const auto report = [&]() {
        char text[512];
        std::snprintf(text, sizeof(text), "stage=%s sea=%i harbours=%i lanes=%i band=%i dry=%i away=%i cut=%i lane=%i claims=%s",
            stage.c_str(), int(mexSeaSpots.size()), nHarbour, nLane, nBand, nDry, nAway, nCut, mexSeaLaneSpots, claimsText.c_str());
        if (mexSeaLaneDiag != text) { mexSeaLaneDiag = text; circuit->LOG("[SEA] lane islands check team=%i %s", circuit->GetTeamId(), text); }
    };
    struct SReport { std::function<void()> f; ~SReport() { f(); } } atExit{report};
    if (!(mexSeaLaneDistance > 0.f) || mexSeaSpots.empty()) return;
    stage = "harbours";
    auto* terrain = circuit->GetTerrainManager();
    const auto* data = terrain->GetAreaData();
    const int width = terrain->GetSectorXSize(), height = terrain->GetSectorZSize();
    const std::size_t cells = std::size_t(width) * height;
    const float pitch = float(terrain->GetConvertStoP());
    auto* setup = circuit->GetSetupManager();
    const auto& spots = circuit->GetMetalManager()->GetSpots();
    // Enemy SEA spots.
    std::vector<AIFloat3> harbours;
    for (const auto& p : mexSeaSpots) {
        int side = -1; float best = SQUARE(1024.f);
        for (int i = 0; i < setup->GetScriptStartCount(); ++i) {
            const float d = setup->GetScriptStart(i).SqDistance2D(p);
            if (d < best) { best = d; side = setup->IsScriptStartEnemy(i) ? 1 : 0; }
        }
        if (side < 0 && setup->HasStartBoxes()) side = setup->EnemyStartBoxAt(p) == 1 ? 1 : 0;
        if (side == 1) harbours.push_back(p);
    }
    nHarbour = int(harbours.size());
    if (harbours.empty()) return;
    // Owner 2026-12-17: a SEA's lane runs to its mirror, the enemy SEA spot
    // nearest its start reflected the way the map's starts mirror (z flip,
    // x flip or through the centre: the one that matches the starts best).
    const float mapW = float(terrain->GetSectorXSize()) * float(terrain->GetConvertStoP());
    const float mapH = float(terrain->GetSectorZSize()) * float(terrain->GetConvertStoP());
    int symmetry = mexSeaLaneMirror;
    if (symmetry < 0) {
        std::vector<AIFloat3> all;
        for (int i = 0; i < setup->GetScriptStartCount(); ++i) all.push_back(setup->GetScriptStart(i));
        float bestError = std::numeric_limits<float>::max();
        for (int sym = 0; sym < 3; ++sym) {
            float error = 0.f;
            for (const auto& p : all) {
                const AIFloat3 r(sym == 1 ? mapW - p.x : sym == 2 ? mapW - p.x : p.x, 0.f, sym == 0 ? mapH - p.z : sym == 2 ? mapH - p.z : p.z);
                float nearest = std::numeric_limits<float>::max();
                for (const auto& q : all) nearest = std::min(nearest, r.SqDistance2D(q));
                error += std::sqrt(nearest);
            }
            if (error < bestError) { bestError = error; symmetry = sym; }
        }
    }
    const auto mirrorHarbour = [&](const AIFloat3& p) {
        const AIFloat3 r(symmetry == 0 ? p.x : mapW - p.x, 0.f, symmetry == 1 ? p.z : mapH - p.z);
        int chosen = 0; float nearest = std::numeric_limits<float>::max();
        for (std::size_t h = 0; h < harbours.size(); ++h) {
            const float d = r.SqDistance2D(harbours[h]);
            if (d < nearest) { nearest = d; chosen = int(h); }
        }
        return chosen;
    };
    stage = "walker";
    // Every start: home exclusion and the walking areas that are not islands.
    std::vector<AIFloat3> starts;
    for (int i = 0; i < setup->GetScriptStartCount(); ++i) starts.push_back(setup->GetScriptStart(i));
    for (const auto& [team, claim] : mexClaims) starts.push_back(claim.start);
    for (const auto& p : mexSeaSpots) starts.push_back(p);
    CCircuitDef* walker = nullptr;
    for (const char* name : {"armck", "corck", "legck"}) if ((walker = circuit->GetCircuitDef(name)) != nullptr) break;
    const int walkMobile = walker ? walker->GetMobileId() : -1;
    if (walkMobile < 0 || std::size_t(walkMobile) >= data->mobileType.size()) return;
    stage = "lanes";
    const auto& walkSectors = data->mobileType[walkMobile].sector;
    std::set<const void*> startAreas;
    for (const auto& p : starts) {
        if (!ValidMexPosition(p)) continue;
        const int c = terrain->GetSectorIndex(p), cx = c % width, cz = c / width;
        for (int z = std::max(0, cz - 1); z <= std::min(height - 1, cz + 1); ++z)
            for (int x = std::max(0, cx - 1); x <= std::min(width - 1, cx + 1); ++x)
                if (walkSectors[z * width + x].area != nullptr) startAreas.insert(walkSectors[z * width + x].area);
    }
    const float walkRange = std::max(pitch, walker->GetBuildDistance()) + pitch;
    // One lane band per allied naval claimant, over the map's water: a sector
    // with any water 10 deep is open (The Rock Jungle 2026-12-16: the ship
    // class's areas split the river at sector size, 146 and 429 sectors apart,
    // though the ships sail it). Both ends seed from the water nearest the map's
    // SEA spot (within 2048 elmos: a SEA spot may stand ashore), the own end from
    // the claimant's start.
    struct SLane { int team; std::vector<float> own; std::vector<char> band; std::vector<float> reach; };
    std::vector<SLane> lanes;
    const auto wet = [&](int i) { const auto& q = data->sector[i]; return q.isWater || q.minElevation < -10.f; };
    // Owner 2026-12-17: a lane is sailable by every ship, so it runs through
    // sectors that are deep all over (15 = BAR's submarine and huge-ship
    // minimum), banking round islands instead of over their shallows. Where
    // no such route joins the two ends, it takes sectors 8 deep all over (every
    // surface ship's minimum; The Rock Jungle's river bottoms out at 14.8), and
    // only then any sector with water 10 deep somewhere. A deep route may step
    // diagonally past two wet shore sectors (The Rock Jungle's river narrows to
    // one diagonal sector at a pinch).
    const auto deep = [&](int i) { return data->sector[i].maxElevation <= -15.f; };
    const auto ships = [&](int i) { return data->sector[i].maxElevation <= -8.f; };
    const auto cost = [&](int a, int b) { return std::sqrt(data->sector[a].position.SqDistance2D(data->sector[b].position)); };
    const auto seedsNear = [&](const std::vector<AIFloat3>& points, const std::function<bool(int)>& open) {
        std::vector<std::pair<int, float>> seeds;
        const int r = int(2048.f / pitch) + 1;
        for (const auto& h : points) {
            if (!ValidMexPosition(h)) continue;
            int chosen = -1; float nearest = 2048.f;
            const int c = terrain->GetSectorIndex(h), cx = c % width, cz = c / width;
            for (int z = std::max(0, cz - r); z <= std::min(height - 1, cz + r); ++z)
                for (int x = std::max(0, cx - r); x <= std::min(width - 1, cx + r); ++x) {
                    const int i = z * width + x;
                    if (!open(i)) continue;
                    const auto& q = data->sector[i].position;
                    const float d = std::hypot(q.x - h.x, q.z - h.z);
                    if (d < nearest) { nearest = d; chosen = i; }
                }
            if (chosen >= 0) seeds.emplace_back(chosen, 0.f);
        }
        return seeds;
    };
    std::string routes;
    for (const auto& [team, claim] : mexClaims) {
        auto* cdefLog = circuit->GetCircuitDefSafe(claim.classDef);
        claimsText += utils::int_to_string(team) + ":" + (cdefLog ? cdefLog->GetDef()->GetName() : std::string("?"));
        const auto note = [&](const std::string& why) { claimsText += ":" + why + " "; };
        if (MexTheatreKind(claim.classDef) != mex_territory::NAVAL) { note("kind"); continue; }
        const int mirror = mirrorHarbour(claim.start);
        std::vector<float> ownDistance;
        const std::vector<float>* enemyDistance = nullptr;
        float shortest = mex_navigation::Unreachable;
        std::string why;
        for (int pass = 0; pass < 3 && !std::isfinite(shortest); ++pass) {
            const std::function<bool(int)> open = pass == 0 ? std::function<bool(int)>(deep)
                : pass == 1 ? std::function<bool(int)>(ships) : std::function<bool(int)>(wet);
            SMexField& enemy = mexSeaEnemyFields[mirror + pass * 1000];
            if (enemy.revision != data->heightRevision || enemy.distance.size() != cells) {
                const auto seeds = seedsNear({harbours[mirror]}, open);
                enemy.revision = data->heightRevision; enemy.definition = -1;
                if (seeds.empty()) enemy.distance.assign(cells, mex_navigation::Unreachable);
                else enemy.distance = mex_navigation::DistancesMulti(width, height, seeds, open, cost, wet);
            }
            const auto ownSeeds = seedsNear({claim.start}, open);
            if (ownSeeds.empty()) { why = "noOwnWater"; continue; }
            ownDistance = mex_navigation::DistancesMulti(width, height, ownSeeds, open, cost, wet);
            if (ownDistance.size() != cells || enemy.distance.size() != cells) { why = "size"; continue; }
            for (std::size_t i = 0; i < cells; ++i) {
                const float sum = ownDistance[i] + enemy.distance[i];
                if (std::isfinite(sum)) shortest = std::min(shortest, sum);
            }
            if (std::isfinite(shortest)) { enemyDistance = &enemy.distance; why = pass == 0 ? "deep" : pass == 1 ? "ships" : "shallow"; break; }
            int ownFinite = 0, enemyFinite = 0;
            for (std::size_t i = 0; i < cells; ++i) { ownFinite += std::isfinite(ownDistance[i]); enemyFinite += std::isfinite(enemy.distance[i]); }
            why = "apart:" + utils::int_to_string(ownFinite) + "/" + utils::int_to_string(enemyFinite);
        }
        if (enemyDistance == nullptr) { note(why); continue; }
        note("ok:" + why + ":" + utils::int_to_string(int(shortest)) + ">" + utils::int_to_string(int(harbours[mirror].x)) + "," + utils::int_to_string(int(harbours[mirror].z)));
        SLane lane{team, std::move(ownDistance), std::vector<char>(cells, 0), {}};
        const float limit = shortest * (1.f + mexSeaLaneSlack);
        std::vector<std::pair<float, int>> path;
        for (std::size_t i = 0; i < cells; ++i) {
            const float sum = lane.own[i] + (*enemyDistance)[i];
            if (!std::isfinite(sum)) continue;
            if (sum <= limit) { lane.band[i] = 1; ++nBand; }
            if (sum <= shortest * 1.0005f) path.emplace_back(lane.own[i], int(i));
        }
        // The route itself, for the plot: every ~256 elmos along it.
        std::sort(path.begin(), path.end());
        routes += " " + utils::int_to_string(team) + ":";
        float last = -1e9f;
        for (const auto& [d, i] : path) {
            if (d - last < 256.f) continue;
            last = d;
            const auto& q = data->sector[i].position;
            routes += utils::int_to_string(int(q.x)) + "," + utils::int_to_string(int(q.z)) + ";";
        }
        if (mexSeaLaneArchipelago) {
            // Distance over the whole map (land and sea) to the band: the
            // nearest lane takes every island, however far.
            std::vector<std::pair<int, float>> bandSeeds;
            for (std::size_t i = 0; i < cells; ++i) if (lane.band[i]) bandSeeds.emplace_back(int(i), 0.f);
            lane.reach = mex_navigation::DistancesMulti(width, height, bandSeeds, [](int) { return true; }, cost);
        }
        lanes.push_back(std::move(lane));
    }
    if (routes != mexSeaLaneRoutesLogged) {
        mexSeaLaneRoutesLogged = routes;
        circuit->LOG("[SEA] lane routes team=%i%s", circuit->GetTeamId(), routes.c_str());
    }
    nLane = int(lanes.size());
    if (lanes.empty()) return;
    stage = "spots";
    std::string logged;
    // Pass 1: each cut-off spot, its island (the largest walking area round it;
    // none for an islet too small for one) and the lane beside it, if any.
    // Pass 2 (owner 2026-12-17, Erebos Lakes): an island with a lane spot is the
    // lane seat's whole: its other spots go with it (the centre island's 9 mexes,
    // only M66 within the lane distance). An island is the dry land joined to
    // the spot round the deep water (walk areas split Erebos' centre island in
    // four at its ridge).
    std::vector<int> landOf(std::size_t(width) * height, -1);
    int lands = 0;
    const auto landAt = [&](int c) {
        const int cx = c % width, cz = c / width;
        int start = -1;
        for (int dz = -1; dz <= 1 && start < 0; ++dz)
            for (int dx = -1; dx <= 1; ++dx) {
                const int x = cx + dx, z = cz + dz;
                if (x < 0 || z < 0 || x >= width || z >= height) continue;
                const int i = z * width + x;
                if (!wet(i)) { start = i; if (dx == 0 && dz == 0) break; }
            }
        if (start < 0) return -1;
        if (landOf[start] >= 0) return landOf[start];
        const int id = lands++;
        std::vector<int> open{start};
        landOf[start] = id;
        while (!open.empty()) {
            const int i = open.back(); open.pop_back();
            const int x = i % width, z = i / width;
            const int next[4][2] = {{x - 1, z}, {x + 1, z}, {x, z - 1}, {x, z + 1}};
            for (const auto& n : next) {
                if (n[0] < 0 || n[1] < 0 || n[0] >= width || n[1] >= height) continue;
                const int j = n[1] * width + n[0];
                if (landOf[j] >= 0 || wet(j)) continue;
                landOf[j] = id;
                open.push_back(j);
            }
        }
        return id;
    };
    // Serene Caldera 2026-12-17: the start islets hold no walking area of the
    // builder's class and no sector clear of deep water (128-elmo sectors on
    // 1000-elmo islets), so all 78 land spots came out cut off. A spot a land
    // unit can wade to straight from a start (no point deeper than 20 on the
    // line, past the first 256 elmos for a start afloat; within 2500) is reached.
    const auto wadeFromStart = [&](const AIFloat3& pos) {
        for (const auto& p : starts) {
            const float d = std::hypot(pos.x - p.x, pos.z - p.z);
            if (d > 2500.f) continue;
            bool dry = true;
            for (float t = std::min(256.f, d); t < d && dry; t += 32.f) {
                const float x = p.x + (pos.x - p.x) * t / d, z = p.z + (pos.z - p.z) * t / d;
                if (data->GetElevationAt(x, z) < -20.f) dry = false;
            }
            if (dry) return true;
        }
        return false;
    };
    std::vector<int> spotIsland(spots.size(), -1);
    std::vector<char> spotCut(spots.size(), 0);
    std::map<int, int> islandOwner;
    for (std::size_t s = 0; s < spots.size() && s < owner.size(); ++s) {
        const AIFloat3& pos = spots[s].position;
        if (!(data->GetElevationAt(pos.x, pos.z) > 0.f)) continue;
        ++nDry;
        bool home = false;
        for (const auto& p : starts) if (p.SqDistance2D(pos) <= SQUARE(mexSeaLaneHome)) { home = true; break; }
        for (const auto& p : mexSeaLaneKeep) if (p.SqDistance2D(pos) <= SQUARE(mexSeaLaneKeepRadius)) { home = true; break; }
        if (home) continue;
        ++nAway;
        const int c = terrain->GetSectorIndex(pos), cx = c % width, cz = c / width;
        bool reached = false;
        float islandShare = 0.f;   // percent of the map: the largest walking area on the spot's island
        const int wr = int(walkRange / pitch) + 1;
        for (int z = std::max(0, cz - wr); z <= std::min(height - 1, cz + wr) && !reached; ++z)
            for (int x = std::max(0, cx - wr); x <= std::min(width - 1, cx + wr) && !reached; ++x) {
                const int i = z * width + x;
                const auto* area = walkSectors[i].area;
                if (area == nullptr) continue;
                const auto& q = data->sector[i].position;
                if (std::hypot(q.x - pos.x, q.z - pos.z) > walkRange) continue;
                if (startAreas.find(area) != startAreas.end()) reached = true;
                else islandShare = std::max(islandShare, area->percentOfMap);
            }
        const int island = landAt(c);
        if (reached || wadeFromStart(pos)) continue;
        if (mexSeaLaneMaxIsland > 0.f && islandShare * 0.01f * float(cells) * pitch * pitch > mexSeaLaneMaxIsland) continue;
        ++nCut;
        spotCut[s] = 1;
        spotIsland[s] = island;
        int chosen = -1; float bestHarbour = mex_navigation::Unreachable;
        if (mexSeaLaneArchipelago) {
            float nearest = mex_navigation::Unreachable;
            for (const auto& lane : lanes) {
                if (lane.reach.size() != cells) continue;
                const float d = lane.reach[c];
                if (mex_navigation::Better(d, lane.team, nearest, chosen)) { nearest = d; chosen = lane.team; }
            }
        }
        const int lr = mexSeaLaneArchipelago ? -1 : int(mexSeaLaneDistance / pitch) + 1;
        if (lr >= 0) for (const auto& lane : lanes) {
            float laneBest = mex_navigation::Unreachable;
            for (int z = std::max(0, cz - lr); z <= std::min(height - 1, cz + lr); ++z)
                for (int x = std::max(0, cx - lr); x <= std::min(width - 1, cx + lr); ++x) {
                    const int i = z * width + x;
                    if (!lane.band[i]) continue;
                    const auto& q = data->sector[i].position;
                    if (std::hypot(q.x - pos.x, q.z - pos.z) <= mexSeaLaneDistance) laneBest = std::min(laneBest, lane.own[i]);
                }
            if (mex_navigation::Better(laneBest, lane.team, bestHarbour, chosen)) { bestHarbour = laneBest; chosen = lane.team; }
        }
        if (chosen < 0) continue;
        owner[s] = chosen;
        if (island >= 0) islandOwner.emplace(island, chosen);  // the first (lowest spot index) lane spot names it
    }
    int islands = 0;
    for (std::size_t s = 0; s < spots.size() && s < owner.size(); ++s) {
        if (!spotCut[s]) continue;
        if (owner[s] < 0 && spotIsland[s] >= 0) {
            const auto it = islandOwner.find(spotIsland[s]);
            if (it != islandOwner.end()) owner[s] = it->second;
        }
        if (owner[s] < 0) continue;
        if (spotIsland[s] < 0) ++islands;   // an islet without an area counts alone
        ++mexSeaLaneSpots;
        const AIFloat3& pos = spots[s].position;
        logged += utils::int_to_string(int(pos.x)) + "," + utils::int_to_string(int(pos.z)) + ">" + utils::int_to_string(owner[s]) + " ";
    }
    islands += int(islandOwner.size());
    stage = "done";
    // Archipelago guard (Serene Caldera 2026-12-16: 65 of 78 land spots qualified,
    // every start stands on its own islet): more lane islands than the cap means
    // the map is islands throughout, not a river with islets; the rule stays off.
    if (!mexSeaLaneArchipelago && mexSeaLaneMaxSpots > 0 && islands > mexSeaLaneMaxSpots) {
        stage = "archipelago";
        for (auto& o : owner) o = -1;
        logged = "archipelago " + utils::int_to_string(islands) + " islands, " + utils::int_to_string(mexSeaLaneSpots) + " spots";
        mexSeaLaneSpots = 0;
    }
    if (logged != mexSeaLaneLogged) {
        mexSeaLaneLogged = logged;
        circuit->LOG("[SEA] lane islands team=%i harbours=%i lanes=%i spots=%i: %s", circuit->GetTeamId(),
            int(harbours.size()), int(lanes.size()), mexSeaLaneSpots, logged.c_str());
    }
}

// Nearest corridor holding the point (distance to the polyline within its
// half-width); ties to the lower team id. Progress along it decides forward.
static int CorridorOwner(const std::map<int, CEconomyManager::SMexCorridor>& corridors, const AIFloat3& pos, bool& forward) {
    int owner = -1; float best = std::numeric_limits<float>::max(); forward = false;
    for (const auto& [team, c] : corridors) {
        float distance = std::numeric_limits<float>::max(), progress = 0.f, walked = 0.f;
        for (std::size_t i = 1; i < c.points.size(); ++i) {
            const AIFloat3& a = c.points[i - 1]; const AIFloat3& b = c.points[i];
            const float dx = b.x - a.x, dz = b.z - a.z, len2 = dx * dx + dz * dz;
            const float u = len2 > 0.f ? std::clamp(((pos.x - a.x) * dx + (pos.z - a.z) * dz) / len2, 0.f, 1.f) : 0.f;
            const float px = a.x + dx * u - pos.x, pz = a.z + dz * u - pos.z;
            const float d = std::sqrt(px * px + pz * pz);
            if (d < distance) { distance = d; progress = walked + std::sqrt(len2) * u; }
            walked += std::sqrt(len2);
        }
        if (distance <= c.halfWidth && (owner < 0 || distance < best || (distance == best && team < owner))) {
            best = distance; owner = team; forward = c.length > 0.f && progress > c.length * .5f;
        }
    }
    return owner;
}

void CEconomyManager::SetMexEnemyClass(const char* classDef, float readySeconds) {
    const int id = DefinitionId(circuit, classDef);
    if (id < 0) return;
    const float ready = std::isfinite(readySeconds) ? std::max(0.f, readySeconds) : 0.f;
    for (auto& enemy : mexEnemies) {
        if (enemy.definition == id) { enemy.readySeconds = ready; mexTerritoryDirty = true; return; }
    }
    SMexEnemy enemy;
    enemy.definition = id;
    enemy.readySeconds = ready;
    mexEnemies.push_back(std::move(enemy));
    mexTerritoryDirty = true;
}

// The theatre bit a constructor class stands for: aircraft, hovercraft, a class
// that needs water under it (ships), else ground.
int CEconomyManager::MexTheatreKind(int definition) const {
    auto* def = circuit->GetCircuitDefSafe(definition);
    if (def == nullptr) return mex_territory::LAND;
    if (def->IsAbleToFly()) return mex_territory::AIR;
    auto* mobile = circuit->GetTerrainManager()->GetMobileTypeById(def->GetMobileId());
    if (mobile == nullptr) return mex_territory::LAND;
    if (mobile->canHover) return mex_territory::HOVER;
    if (mobile->maxElevation < 0.f) return mex_territory::NAVAL;
    return mex_territory::LAND;
}

// One field per (class, seeds): the class's own terrain areas, eight edges per
// cell, Euclidean sector distance. Aircraft pass everywhere. Rebuilt when the
// terrain publication changes; the caller keeps the seeds stable.
void CEconomyManager::BuildMexField(SMexField& field, int definition, const std::vector<std::pair<int, float>>& seeds) {
    auto* terrain = circuit->GetTerrainManager();
    const auto* data = terrain->GetAreaData();
    const int width = terrain->GetSectorXSize(), height = terrain->GetSectorZSize();
    field.definition = definition;
    field.revision = data->heightRevision;
    const auto cost = [&](int a, int b) {
        const auto& p = data->sector[a].position; const auto& q = data->sector[b].position;
        return std::sqrt(p.SqDistance(q)); };
    auto* def = circuit->GetCircuitDefSafe(definition);
    if (def != nullptr && def->IsAbleToFly()) {
        field.distance = mex_navigation::DistancesMulti(width, height, seeds, [](int) { return true; }, cost);
        return;
    }
    const int mobile = def ? def->GetMobileId() : -1;
    if (mobile < 0 || std::size_t(mobile) >= data->mobileType.size()) {
        field.distance.assign(std::size_t(width) * height, mex_navigation::Unreachable);
        return;
    }
    const auto& sectors = data->mobileType[mobile].sector;
    field.distance = mex_navigation::DistancesMulti(width, height, seeds,
        [&](int i) { return sectors[i].area != nullptr; }, cost);
}

// The sector a class leaves from. Ground: a local height-compatible 3x3
// connector as D-322. Ships and hovers whose anchor is not on their terrain
// (a SEA seat with a land start before its berth is planned): the class's
// sector nearest by the claimant's own ground walk within walkLimit, so the
// sailing distance includes the overland leg and no radius constant is needed.
int CEconomyManager::MexConnector(int definition, const AIFloat3& pos, const SMexField* walk, float walkLimit, float& initial) {
    auto* terrain = circuit->GetTerrainManager();
    const auto* data = terrain->GetAreaData();
    const int width = terrain->GetSectorXSize(), height = terrain->GetSectorZSize();
    const int pitch = terrain->GetConvertStoP();
    initial = 0.f;
    if (!ValidMexPosition(pos)) return -1;
    auto* def = circuit->GetCircuitDefSafe(definition);
    const int source = terrain->GetSectorIndex(pos);
    if (def != nullptr && def->IsAbleToFly()) return source;
    const int mobile = def ? def->GetMobileId() : -1;
    if (mobile < 0 || std::size_t(mobile) >= data->mobileType.size()) return -1;
    const auto& sectors = data->mobileType[mobile].sector;
    const float sy = data->GetElevationAt(pos.x, pos.z);
    float nearest = mex_navigation::Unreachable;
    int chosen = -1;
    const int sx = source % width, sz = source / width;
    for (int z = std::max(0, sz - 1); z <= std::min(height - 1, sz + 1); ++z)
        for (int x = std::max(0, sx - 1); x <= std::min(width - 1, sx + 1); ++x) {
            const int index = z * width + x;
            const auto& p = data->sector[index].position;
            if (!sectors[index].area || std::abs(p.y - sy) > pitch) continue;
            const float distance = std::hypot(p.x - pos.x, p.z - pos.z);
            if (distance < nearest || (distance == nearest && index < chosen)) { nearest = distance; chosen = index; }
        }
    if (chosen >= 0) { initial = nearest; return chosen; }
    if (walk == nullptr || walk->distance.size() != sectors.size()) return -1;
    // The ship's sectors (deep enough) and the bot's (shallow enough) do not
    // overlap at a shore, so a class sector connects through any of its eight
    // neighbours the ground walk reaches, one sector step added.
    const float step = float(pitch) * 1.4142f;
    for (std::size_t i = 0; i < sectors.size(); ++i) {
        if (!sectors[i].area) continue;
        const int ix = int(i) % width, iz = int(i) / width;
        float d = walk->distance[i];
        for (int dz = -1; dz <= 1; ++dz) for (int dx = -1; dx <= 1; ++dx) {
            const int nx = ix + dx, nz = iz + dz;
            if ((!dx && !dz) || nx < 0 || nz < 0 || nx >= width || nz >= height) continue;
            const float via = walk->distance[nz * width + nx];
            if (std::isfinite(via)) d = std::min(d, via + ((dx && dz) ? step : float(pitch)));
        }
        if (!std::isfinite(d) || d > walkLimit) continue;
        if (d < nearest || (d == nearest && int(i) < chosen)) { nearest = d; chosen = int(i); }
    }
    if (chosen >= 0) initial = nearest;
    return chosen;
}

// Field distance to the nearest legal construction stance of the class
// around the spot (its build range, 3D), as MexStartDistance.
float CEconomyManager::MexStance(const SMexField& field, int definition, const AIFloat3& pos, float range) {
    auto* terrain = circuit->GetTerrainManager();
    const auto* data = terrain->GetAreaData();
    const int width = terrain->GetSectorXSize(), height = terrain->GetSectorZSize();
    const int pitch = terrain->GetConvertStoP();
    if (field.distance.size() != std::size_t(width) * height) return mex_navigation::Unreachable;
    auto* def = circuit->GetCircuitDefSafe(definition);
    if (def != nullptr && def->IsAbleToFly()) {
        const int index = terrain->GetSectorIndex(pos);
        return index >= 0 && index < width * height ? field.distance[index] : mex_navigation::Unreachable;
    }
    const float y = data->GetElevationAt(pos.x, pos.z);
    float best = mex_navigation::Unreachable;
    for (int z = std::max(0, int((pos.z - range) / pitch)); z <= std::min(height - 1, int((pos.z + range) / pitch)); ++z)
        for (int x = std::max(0, int((pos.x - range) / pitch)); x <= std::min(width - 1, int((pos.x + range) / pitch)); ++x) {
            const int i = z * width + x; const auto& p = data->sector[i].position;
            if (mex_navigation::InBuildRange(p.x - pos.x, p.y - y, p.z - pos.z, range)) best = std::min(best, field.distance[i]);
        }
    return best;
}

// Enemy sources, in order of what the setup reveals, each identical on every
// ally (observed enemy positions are deliberately not used):
//   1. the enemy teams' start positions when the start script carries them;
//   2. the metal spots inside the enemy start boxes (players start on metal;
//      every cell of a half-map box would put the enemy next to everything);
//   3. the point mirror of every claimant start through the map centre.
// Each source seeds its 3x3 sectors so a point on a wall still seeds.
void CEconomyManager::EnsureMexEnemySeeds() {
    auto* terrain = circuit->GetTerrainManager();
    const auto* data = terrain->GetAreaData();
    if (!mexEnemySeeds.empty() && mexEnemySeedRevision == data->heightRevision && mexEnemySeedClaims == mexClaims.size()) return;
    mexEnemySeeds.clear();
    mexEnemySeedRevision = data->heightRevision;
    mexEnemySeedClaims = mexClaims.size();
    const int width = terrain->GetSectorXSize(), height = terrain->GetSectorZSize();
    auto* setup = circuit->GetSetupManager();
    const auto seedAround = [&](const AIFloat3& p) {
        if (!ValidMexPosition(p)) return;
        const int c = terrain->GetSectorIndex(p);
        const int cx = c % width, cz = c / width;
        for (int z = std::max(0, cz - 1); z <= std::min(height - 1, cz + 1); ++z)
            for (int x = std::max(0, cx - 1); x <= std::min(width - 1, cx + 1); ++x)
                mexEnemySeeds.emplace_back(z * width + x, 0.f);
    };
    for (int i = 0; i < setup->GetScriptStartCount(); ++i) {
        if (setup->IsScriptStartEnemy(i)) seedAround(setup->GetScriptStart(i));
    }
    if (mexEnemySeeds.empty() && setup->HasStartBoxes()) {
        for (const auto& spot : circuit->GetMetalManager()->GetSpots()) {
            if (setup->EnemyStartBoxAt(spot.position) == 1) seedAround(spot.position);
        }
    }
    if (mexEnemySeeds.empty()) {
        const float w = float(CTerrainManager::GetTerrainWidth()), h = float(CTerrainManager::GetTerrainHeight());
        for (const auto& [team, claim] : mexClaims) {
            seedAround(AIFloat3(std::clamp(w - claim.start.x, 0.f, w - 1.f), 0.f, std::clamp(h - claim.start.z, 0.f, h - 1.f)));
        }
    }
    std::sort(mexEnemySeeds.begin(), mexEnemySeeds.end());
    mexEnemySeeds.erase(std::unique(mexEnemySeeds.begin(), mexEnemySeeds.end()), mexEnemySeeds.end());
    for (auto& enemy : mexEnemies) enemy.field.revision = 0;  // reseed
}

int CEconomyManager::MexSpotIndex(const AIFloat3& pos) const {
    if (metalMap || !ValidMexPosition(pos)) return -1;
    auto* metalMgr = circuit->GetMetalManager();
    const auto& spots = metalMgr->GetSpots();
    const int index = metalMgr->FindNearestSpot(pos);
    return index >= 0 && std::size_t(index) < spots.size() && spots[index].position.SqDistance2D(pos) < SQUARE(64.f) ? index : -1;
}

// Everything at once: fields, enemy sources, the lane partition and one
// resolved record per spot. Rebuilt on a claim or enemy change, a terrain
// publication, a cluster publication, or a window boundary. O(fields x G log G
// + spots x claimants x stance cells), a few times per game.
void CEconomyManager::RebuildMexTerritory() {
    auto* terrain = circuit->GetTerrainManager();
    auto* metalMgr = circuit->GetMetalManager();
    const auto* data = terrain->GetAreaData();
    const auto& spots = metalMgr->GetSpots();
    const auto& clusters = metalMgr->GetClusters();
    const bool landWindow = IsMexOwnershipActive();
    const bool theatreWindow = IsMexTheatreWindow();
    // D-358: the corridor table arrives from the field job a few seconds into
    // the game; a new table rebuilds the partition once.
    std::shared_ptr<const field::SModel> fieldModel = circuit->GetGameAttribute()->GetFieldService().GetModel();
    if (!mexTerritoryDirty && mexResolvedRevision == data->heightRevision && mexResolved.size() == spots.size()
        && mexResolvedClusters == clusters.size() && mexResolvedLandWindow == landWindow && mexResolvedTheatreWindow == theatreWindow
        && mexField == fieldModel) return;
    mexTerritoryDirty = false;
    ++mexRebuildCount;  // D-485: orphan lane cache
    mexResolvedRevision = data->heightRevision;
    mexResolvedClusters = clusters.size();
    mexResolvedLandWindow = landWindow;
    mexResolvedTheatreWindow = theatreWindow;
    const float pitch = float(terrain->GetConvertStoP());
    // Own claim: the roster announces it like any ally's; until then the commander walks.
    const int ownTeam = circuit->GetTeamId();
    if (mexClaims.find(ownTeam) == mexClaims.end()) {
        SMexClaim own;
        own.start = own.anchor = circuit->GetSetupManager()->GetStartPos();
        const auto* def = circuit->GetSetupManager()->GetCommChoice();
        if (def) own.groundDef = own.classDef = def->GetId();
        mexClaims.emplace(ownTeam, std::move(own));
    }
    // Fields per claimant: ground from the start, the own class from the
    // anchor (connected over the ground walk when the anchor is on land), the
    // combat class from the anchor; a class equal to the ground class reuses it.
    for (auto& [team, claim] : mexClaims) {
        const auto build = [&](SMexField& f, int def, const AIFloat3& at, const SMexField* walk, float limit) {
            if (def < 0) { f.distance.clear(); return; }
            if (f.definition == def && f.revision == data->heightRevision && !f.distance.empty()) return;
            float initial = 0.f;
            const int seed = MexConnector(def, at, walk, limit, initial);
            f.seed = seed; f.initial = initial;
            BuildMexField(f, def, {{seed, initial}});
        };
        build(claim.ground, claim.groundDef, claim.start, nullptr, 0.f);
        auto* groundDef = circuit->GetCircuitDefSafe(claim.groundDef);
        const float walkLimit = groundDef ? float(mexOwnershipUntil) / FRAMES_PER_SEC * groundDef->GetSpeed() : 0.f;
        if (claim.classDef == claim.groundDef) claim.cls.distance.clear();
        else build(claim.cls, claim.classDef, claim.anchor, &claim.ground, walkLimit);
        if (claim.combatDef < 0 || claim.combatDef == claim.classDef || claim.combatDef == claim.groundDef) claim.combat.distance.clear();
        else build(claim.combat, claim.combatDef, claim.anchor, &claim.ground, walkLimit);
    }
    EnsureMexEnemySeeds();
    for (auto& enemy : mexEnemies) {
        if (enemy.field.revision != data->heightRevision || enemy.field.distance.empty()) BuildMexField(enemy.field, enemy.definition, mexEnemySeeds);
    }
    // D-358: the lane partition is the field's corridor table of our own ground
    // class (every ally announces the same T1 constructor class, so the table is
    // the same); until the table exists no spot is a lane cluster and rule 2
    // falls back to the walk. O(starts + clusters x corridor vertices).
    mexLanes = mex_lanes::Partition();
    mexLaneTeams.clear();
    mexField = fieldModel;
    mexLaneClass = -1;
    mexLaneSide = -1;
    mexSpotCluster.assign(spots.size(), -1);
    for (std::size_t c = 0; c < clusters.size(); ++c) for (int i : clusters[c].idxSpots) if (i >= 0 && std::size_t(i) < spots.size()) mexSpotCluster[i] = int(c);
    {
        const auto& own = mexClaims.at(ownTeam);
        mexLaneClass = FieldClassOfDef(circuit, own.groundDef);
        if (mexField != nullptr && mexLaneClass >= 0 && !clusters.empty()) {
            mexLaneSide = field::SideOfAllyTeam(*mexField, circuit->GetAllyTeamId());
            if (mexLaneSide < 0 && mexField->sides.size() >= 2) {
                // synthetic sides (no start boxes): ours is the one nearer our start
                const auto& l0 = mexField->sides[0].label; const auto& l1 = mexField->sides[1].label;
                const float d0 = std::hypot(own.start.x - l0.x, own.start.z - l0.z), d1 = std::hypot(own.start.x - l1.x, own.start.z - l1.z);
                mexLaneSide = d1 < d0 ? 1 : 0;
            }
            std::vector<std::pair<float, float>> starts, centres;
            for (auto& [team, claim] : mexClaims) {
                mexLaneTeams.push_back(team);
                starts.emplace_back(claim.start.x, claim.start.z);
            }
            for (const auto& cluster : clusters) centres.emplace_back(cluster.weightCentr.x, cluster.weightCentr.z);
            mexLanes = mex_lanes::FromCorridors(*mexField, mexLaneClass, std::max(0, mexLaneSide), starts, centres, mexLaneBandRadius);
            for (std::size_t s = 0; s < mexLaneTeams.size(); ++s) mexClaims[mexLaneTeams[s]].lane = mexLanes.startLane[s];
        } else {
            for (auto& [team, claim] : mexClaims) claim.lane = -1;
        }
    }
    // Resolve every spot. Sea-rule spots are dealt out among the SEA seats
    // that reach them after the pass (mex_territory::BalanceSea).
    mexResolved.assign(spots.size(), SMexResolved());
    std::vector<int> seaSpots;
    std::vector<std::vector<std::pair<int, float>>> seaCandidates;
    std::vector<int> seaLaneOwner(spots.size(), -1);
    ComputeMexSeaLanes(seaLaneOwner);
    mex_territory::Inputs in;
    in.homeRadius = mexHomeRadius;
    in.window = landWindow;
    in.theatreWindow = theatreWindow;
    in.framesPerSecond = float(FRAMES_PER_SEC);
    in.entrants.reserve(mexClaims.size());
    for (std::size_t i = 0; i < spots.size(); ++i) {
        const AIFloat3& pos = spots[i].position;
        in.entrants.clear();
        for (auto& [team, claim] : mexClaims) {
            Entrant e;
            e.team = team;
            e.kind = MexTheatreKind(claim.classDef);
            auto* gdef = circuit->GetCircuitDefSafe(claim.groundDef);
            auto* cdef = circuit->GetCircuitDefSafe(claim.classDef);
            auto* fdef = circuit->GetCircuitDefSafe(claim.combatDef);
            if (gdef && !claim.ground.distance.empty() && MexTheatreKind(claim.groundDef) == mex_territory::LAND)
                e.groundDistance = MexStance(claim.ground, claim.groundDef, pos, gdef->GetBuildDistance());
            e.startDistance2D = std::sqrt(claim.start.SqDistance2D(pos));
            if (cdef) {
                e.classSpeed = cdef->GetSpeed();
                if (e.kind == mex_territory::LAND) e.classDistance = e.groundDistance;
                else if (claim.classDef == claim.groundDef) e.classDistance = MexStance(claim.ground, claim.classDef, pos, cdef->GetBuildDistance());
                else if (!claim.cls.distance.empty()) e.classDistance = MexStance(claim.cls, claim.classDef, pos, cdef->GetBuildDistance());
                if (e.kind == mex_territory::AIR) e.classDistance = std::sqrt(claim.anchor.SqDistance2D(pos));
            }
            e.readyFrame = claim.readyFrame;
            e.secureSeconds = claim.secureSeconds;
            if (fdef) {
                e.combatSpeed = fdef->GetSpeed();
                e.combatReadyFrame = claim.combatReadyFrame;
                const SMexField& f = !claim.combat.distance.empty() ? claim.combat : (claim.combatDef == claim.classDef && !claim.cls.distance.empty() ? claim.cls : claim.ground);
                e.combatDistance = MexStance(f, claim.combatDef, pos, std::max(pitch, fdef->GetBuildDistance()));
            }
            e.laneSpots = claim.laneSpots;
            e.groundWalker = gdef != nullptr && MexTheatreKind(claim.groundDef) == mex_territory::LAND;
            e.lane = claim.lane;
            in.entrants.push_back(e);
        }
        in.enemySeconds = mex_navigation::Unreachable;
        in.enemyCombatSeconds = mex_navigation::Unreachable;
        for (const auto& enemy : mexEnemies) {
            auto* edef = circuit->GetCircuitDefSafe(enemy.definition);
            if (!edef || !(edef->GetSpeed() > 0.f) || enemy.field.distance.empty()) continue;
            const float d = MexStance(enemy.field, enemy.definition, pos, std::max(pitch, edef->GetBuildDistance()));
            if (!std::isfinite(d)) continue;
            const float at = enemy.readySeconds + d / edef->GetSpeed();
            in.enemySeconds = std::min(in.enemySeconds, at);
            // A class without build power is a combat class: it can hold the ground.
            if (!(edef->GetWorkerTime() > 0.f)) in.enemyCombatSeconds = std::min(in.enemyCombatSeconds, at);
        }
        in.dryLand = data->GetElevationAt(pos.x, pos.z) > 0.f;
        in.seaLane = seaLaneOwner[i];
        const int cluster = mexSpotCluster[i];
        in.lane = cluster >= 0 && std::size_t(cluster) < mexLanes.clusterLane.size() ? mexLanes.clusterLane[cluster] : -1;
        in.forward = in.lane >= 0 && mexLanes.clusterForward[cluster] != 0;
        in.corridor = mexCorridors.empty() ? -1 : CorridorOwner(mexCorridors, pos, in.corridorForward);
        const auto r = mex_territory::Resolve(in);
        SMexResolved& out = mexResolved[i];
        out.mask = r.mask; out.rule = int(r.rule); out.owner = r.owner; out.lane = in.lane;
        out.arrive = r.arriveSeconds; out.secure = r.secureSeconds; out.enemy = r.enemySeconds;
        if (r.rule == Rule::SEA) {
            seaSpots.push_back(int(i));
            seaCandidates.emplace_back();
            for (const auto& e : in.entrants) if (e.kind == mex_territory::NAVAL && std::isfinite(e.classDistance)) seaCandidates.back().emplace_back(e.team, e.classDistance);
        }
    }
    const auto dealt = mex_territory::BalanceSea(seaCandidates);
    for (std::size_t k = 0; k < seaSpots.size(); ++k) if (dealt[k] >= 0) mexResolved[seaSpots[k]].owner = dealt[k];
}

const CEconomyManager::SMexResolved* CEconomyManager::MexResolvedAt(const AIFloat3& pos) {
    if (!mexTheatresEnabled) return nullptr;
    const int index = MexSpotIndex(pos);
    if (index < 0) return nullptr;
    RebuildMexTerritory();
    return std::size_t(index) < mexResolved.size() ? &mexResolved[index] : nullptr;
}

int CEconomyManager::MexTheatre(const AIFloat3& pos) { const auto* r = MexResolvedAt(pos); return r ? r->mask : mex_territory::AIR; }
int CEconomyManager::MexSpotOwner(const AIFloat3& pos) { const auto* r = MexResolvedAt(pos); return r ? r->owner : -1; }
int CEconomyManager::MexSpotRule(const AIFloat3& pos) { const auto* r = MexResolvedAt(pos); return r ? r->rule : 0; }
float CEconomyManager::MexSpotEnemySeconds(const AIFloat3& pos) { const auto* r = MexResolvedAt(pos); return r ? r->enemy : mex_navigation::Unreachable; }

int CEconomyManager::MexSpotAdmission(CCircuitUnit* builder, const AIFloat3& pos) {
    int flags = 0;
    if (builder == nullptr || builder->GetCircuitDef() == nullptr || !ValidMexPosition(pos)) return flags;
    const int index = MexSpotIndex(pos);
    if (index < 0) return flags;
    flags |= 1;
    if (circuit->GetMetalManager()->IsOpenSpot(index)) flags |= 2;
    if (IsOpenMexSpot(index)) flags |= 4;
    if (CanReachMex(builder, pos)) flags |= 8;
    if (IsMexExpansionAllowed(pos, true)) flags |= 16;
    auto* terrainMgr = circuit->GetTerrainManager();
    const int frame = circuit->GetLastFrame();
    for (CCircuitDef* mexDef : metalDefs.GetBuildDefs(builder->GetCircuitDef())) {
        if (mexDef != nullptr && mexDef->IsAvailable(frame) && terrainMgr->CanBeBuiltAt(mexDef, pos)) { flags |= 32; break; }
    }
    for (IBuilderTask* task : circuit->GetBuilderManager()->GetTasks(IBuilderTask::BuildType::MEX)) {
        if (task == nullptr || task->IsDead() || task->GetPosition().SqDistance2D(pos) > SQUARE(64.f)) continue;
        flags |= 64;
        if (!task->GetAssignees().empty()) flags |= 128;
        if (task->GetTarget() != nullptr) flags |= 256;
        for (CCircuitUnit* u : task->GetAssignees()) {
            if (u != nullptr && u->GetCircuitDef() != nullptr && u->GetCircuitDef()->IsAbleToFly()) flags |= 512;
        }
        break;
    }
    return flags;
}

// Income per second of waiting for this team's own class (proposal 3.2.2).
float CEconomyManager::MexSpotValue(const AIFloat3& pos, int team) {
    const int index = MexSpotIndex(pos);
    if (index < 0 || !mexTheatresEnabled) return 0.f;
    RebuildMexTerritory();
    auto it = mexClaims.find(team);
    if (it == mexClaims.end()) return 0.f;
    const SMexClaim& claim = it->second;
    auto* cdef = circuit->GetCircuitDefSafe(claim.classDef);
    if (cdef == nullptr) return 0.f;
    const float pitch = float(circuit->GetTerrainManager()->GetConvertStoP());
    float distance;
    if (cdef->IsAbleToFly()) distance = std::sqrt(claim.anchor.SqDistance2D(pos));
    else if (claim.classDef == claim.groundDef || claim.cls.distance.empty()) distance = MexStance(claim.ground, claim.classDef, pos, std::max(pitch, cdef->GetBuildDistance()));
    else distance = MexStance(claim.cls, claim.classDef, pos, std::max(pitch, cdef->GetBuildDistance()));
    const CCircuitDef* mexDef = GetSideInfo().mexDef;
    const float power = cdef->GetWorkerTime();
    const float build = (mexDef != nullptr && power > 0.f) ? mexDef->GetBuildTime() / power : 0.f;
    const float income = circuit->GetMetalManager()->GetSpots()[index].income;
    return mex_territory::Value(income, float(claim.readyFrame), distance, cdef->GetSpeed(), build, float(FRAMES_PER_SEC));
}

int CEconomyManager::MexLaneCount() { if (!mexTheatresEnabled) return 0; RebuildMexTerritory(); return int(mexLanes.lanes.size()); }
int CEconomyManager::MexLane(const AIFloat3& pos) { const auto* r = MexResolvedAt(pos); return r ? r->lane : -1; }
float CEconomyManager::MexLaneWidth(int lane) {
    if (!mexTheatresEnabled) return 0.f;
    RebuildMexTerritory();
    return lane >= 0 && std::size_t(lane) < mexLanes.lanes.size() && std::isfinite(mexLanes.lanes[lane].width) ? mexLanes.lanes[lane].width : 0.f;
}
// D-485: the orphan lanes and our adopted spot count, once per territory
// rebuild. A lane is orphan when some start joined it and none of those is a
// FRONT/SUPPORT seat; a lane no start joined keeps the walking rule.
void CEconomyManager::RefreshOrphanLanes() {
    RebuildMexTerritory();
    if (mexOrphanRevision == mexRebuildCount) return;
    mexOrphanRevision = mexRebuildCount;
    std::vector<char> seated(mexLanes.lanes.size(), 0);
    mexOrphanLanes.assign(mexLanes.lanes.size(), 0);
    for (const auto& [team, claim] : mexClaims) {
        if (claim.lane < 0 || std::size_t(claim.lane) >= seated.size()) continue;
        if (claim.laneSpots) seated[claim.lane] = 2;
        else if (seated[claim.lane] == 0) seated[claim.lane] = 1;
    }
    for (std::size_t l = 0; l < seated.size(); ++l) mexOrphanLanes[l] = (seated[l] == 1);
    mexAdoptedSpots = 0;
    const int own = circuit->GetTeamId();
    for (const auto& r : mexResolved)
        if (r.owner == own && r.lane >= 0 && std::size_t(r.lane) < mexOrphanLanes.size() && mexOrphanLanes[r.lane]) ++mexAdoptedSpots;
}
bool CEconomyManager::MexLaneOrphan(int lane) {
    if (!mexTheatresEnabled || lane < 0) return false;
    RefreshOrphanLanes();
    return std::size_t(lane) < mexOrphanLanes.size() && mexOrphanLanes[lane];
}
// O(1) after the per-rebuild refresh; the resolved table is shared.
bool CEconomyManager::IsAdoptedLaneSpot(const AIFloat3& pos) {
    const auto* r = MexResolvedAt(pos);
    return (r != nullptr) && (r->owner == circuit->GetTeamId()) && (r->lane >= 0) && MexLaneOrphan(r->lane);
}
bool CEconomyManager::HasAdoptedLaneSpots() {
    if (!mexTheatresEnabled) return false;
    RefreshOrphanLanes();
    return mexAdoptedSpots > 0;
}
bool CEconomyManager::MexLaneMember(int lane, int team) {
    if (!mexTheatresEnabled) return false;
    RebuildMexTerritory();
    auto it = mexClaims.find(team);
    return it != mexClaims.end() && it->second.lane == lane && lane >= 0;
}
// D-358: lane geometry comes from the corridor the lane is; heights from the terrain.
static AIFloat3 FieldPos(CCircuitAI* circuit, field::SPoint p) {
    const auto* data = circuit->GetTerrainManager()->GetAreaData();
    return AIFloat3(p.x, data->GetElevationAt(p.x, p.z), p.z);
}
const field::SCorridor* CEconomyManager::MexLaneCorridor(int lane) const {
    if (mexField == nullptr || lane < 0 || std::size_t(lane) >= mexLanes.lanes.size()) return nullptr;
    const int c = mexLanes.lanes[lane].corridor;
    return c >= 0 && std::size_t(c) < mexField->corridors.size() ? &mexField->corridors[c] : nullptr;
}
AIFloat3 CEconomyManager::MexLaneChoke(int lane) {
    if (!mexTheatresEnabled) return AIFloat3(-1.f, 0.f, -1.f);
    RebuildMexTerritory();
    const auto* c = MexLaneCorridor(lane);
    return c != nullptr ? FieldPos(circuit, c->choke) : AIFloat3(-1.f, 0.f, -1.f);
}
AIFloat3 CEconomyManager::MexLaneMidpoint(int lane) {
    if (!mexTheatresEnabled) return AIFloat3(-1.f, 0.f, -1.f);
    RebuildMexTerritory();
    const auto* c = MexLaneCorridor(lane);
    return c != nullptr ? FieldPos(circuit, field::CorridorPoint(*c, 0.5f)) : AIFloat3(-1.f, 0.f, -1.f);
}
// The centre line from our side's end to the enemy's, every `step` vertices.
std::vector<AIFloat3> CEconomyManager::MexLaneSpine(int lane, int step) {
    std::vector<AIFloat3> out;
    if (!mexTheatresEnabled) return out;
    RebuildMexTerritory();
    const auto* c = MexLaneCorridor(lane);
    if (c == nullptr || c->centre.empty()) return out;
    const std::size_t stride = std::size_t(std::max(1, step));
    const std::size_t n = c->centre.size();
    for (std::size_t i = 0; i < n; i += stride) out.push_back(FieldPos(circuit, c->centre[mexLaneSide == 1 ? n - 1 - i : i]));
    if ((n - 1) % stride != 0) out.push_back(FieldPos(circuit, c->centre[mexLaneSide == 1 ? 0 : n - 1]));
    return out;
}

// Compact payload for the team-link widget (state key "territory"):
//   1;<frame>;<landWindow><theatreWindow>;<homeRadius>
//   ;S,<x>,<z>,<mask>,<rule>,<owner>,<lane>           one per spot
//   ;L,<id>,<midX>,<midZ>,<chokeX>,<chokeZ>,<width>,<members:t+t>,<spine x:z ...>
//   ;H,<team>,<x>,<z>                                  one per claim
std::string CEconomyManager::DescribeMexTerritory() {
    if (!mexTheatresEnabled) return "";
    RebuildMexTerritory();
    const auto& spots = circuit->GetMetalManager()->GetSpots();
    std::ostringstream text;
    text << "1;" << circuit->GetLastFrame() << ';' << (mexResolvedLandWindow ? 1 : 0) << (mexResolvedTheatreWindow ? 1 : 0) << ';' << int(mexHomeRadius);
    for (std::size_t i = 0; i < spots.size() && i < mexResolved.size(); ++i) {
        const auto& r = mexResolved[i];
        text << ";S," << int(spots[i].position.x) << ',' << int(spots[i].position.z) << ',' << r.mask << ',' << r.rule << ',' << r.owner << ',' << r.lane;
    }
    for (std::size_t l = 0; l < mexLanes.lanes.size(); ++l) {
        const auto& lane = mexLanes.lanes[l];
        const AIFloat3 mid = MexLaneMidpoint(int(l)), choke = MexLaneChoke(int(l));
        text << ";L," << l << ',' << int(mid.x) << ',' << int(mid.z) << ',' << int(choke.x) << ',' << int(choke.z) << ',' << int(std::isfinite(lane.width) ? lane.width : -1.f) << ',';
        for (std::size_t m = 0; m < lane.members.size(); ++m) {
            if (m) text << '+';
            text << (lane.members[m] < int(mexLaneTeams.size()) ? mexLaneTeams[lane.members[m]] : -1);
        }
        const auto spine = MexLaneSpine(int(l), 4);
        for (const auto& p : spine) text << ',' << int(p.x) << ':' << int(p.z);
    }
    for (const auto& [team, claim] : mexClaims) text << ";H," << team << ',' << int(claim.start.x) << ',' << int(claim.start.z);
    return text.str();
}

void CEconomyManager::DumpMexTerritory(const char* why) {
    if (!mexTheatresEnabled) return;
    RebuildMexTerritory();
    const auto& spots = circuit->GetMetalManager()->GetSpots();
    circuit->LOG("[MexTerritory] team=%i frame=%i why=%s spots=%i lanes=%i claims=%i enemies=%i window=%i theatre=%i home=%.0f",
        circuit->GetTeamId(), circuit->GetLastFrame(), why ? why : "", int(spots.size()), int(mexLanes.lanes.size()),
        int(mexClaims.size()), int(mexEnemies.size()), mexResolvedLandWindow ? 1 : 0, mexResolvedTheatreWindow ? 1 : 0, mexHomeRadius);
    for (std::size_t i = 0; i < spots.size() && i < mexResolved.size(); ++i) {
        const auto& r = mexResolved[i];
        circuit->LOG("[MexTerritory] team=%i frame=%i spot=%i x=%.0f z=%.0f mask=%i rule=%s owner=%i arrive=%.0f secure=%.0f enemy=%.0f lane=%i",  // enemy: any class; see the claim lines for the combat classes
            circuit->GetTeamId(), circuit->GetLastFrame(), int(i), spots[i].position.x, spots[i].position.z, r.mask,
            mex_territory::RuleName(Rule(r.rule)), r.owner, std::isfinite(r.arrive) ? r.arrive : -1.f,
            std::isfinite(r.secure) ? r.secure : -1.f, std::isfinite(r.enemy) ? r.enemy : -1.f, r.lane);
    }
    for (const auto& [team, claim] : mexClaims) {
        const auto finite = [](const SMexField& f) { std::size_t n = 0; for (float d : f.distance) if (std::isfinite(d)) ++n; return int(n); };
        auto* gdef = circuit->GetCircuitDefSafe(claim.groundDef);
        auto* cdef = circuit->GetCircuitDefSafe(claim.classDef);
        auto* fdef = circuit->GetCircuitDefSafe(claim.combatDef);
        circuit->LOG("[MexTerritory] team=%i frame=%i claim=%i ground=%s groundCells=%i class=%s kind=%i seed=%i initial=%.0f classCells=%i combat=%s combatCells=%i ready=%i secure=%.0f lane=%i anchor=%.0f:%.0f",
            circuit->GetTeamId(), circuit->GetLastFrame(), team, gdef ? gdef->GetDef()->GetName() : "-", finite(claim.ground),
            cdef ? cdef->GetDef()->GetName() : "-", MexTheatreKind(claim.classDef), claim.cls.seed, claim.cls.initial, finite(claim.cls),
            fdef ? fdef->GetDef()->GetName() : "-", finite(claim.combat), claim.readyFrame, claim.secureSeconds, claim.lane, claim.anchor.x, claim.anchor.z);
    }
    circuit->LOG("[MexTerritory] team=%i frame=%i enemySeeds=%i", circuit->GetTeamId(), circuit->GetLastFrame(), int(mexEnemySeeds.size()));
    circuit->LOG("[MexTerritory] team=%i frame=%i corridorTable=%s class=%i side=%i corridors=%i band=%.0f",
        circuit->GetTeamId(), circuit->GetLastFrame(), mexField ? "ready" : "none", mexLaneClass, mexLaneSide,
        mexField ? int(mexField->corridors.size()) : 0, mexLaneBandRadius);
    for (std::size_t l = 0; l < mexLanes.lanes.size(); ++l) {
        const auto& lane = mexLanes.lanes[l];
        const auto* c = MexLaneCorridor(int(l));
        const AIFloat3 mid = MexLaneMidpoint(int(l)), choke = MexLaneChoke(int(l));
        std::string members;
        for (int m : lane.members) members += (members.empty() ? "" : "+") + std::to_string(m < int(mexLaneTeams.size()) ? mexLaneTeams[m] : -1);
        circuit->LOG("[MexTerritory] team=%i frame=%i lane=%i corridor=%i name=%s members=%s vertices=%i length=%.0f midpoint=%.0f:%.0f choke=%.0f:%.0f width=%.0f",
            circuit->GetTeamId(), circuit->GetLastFrame(), int(l), lane.corridor, c ? c->name.c_str() : "-", members.c_str(),
            c ? int(c->centre.size()) : 0, c ? c->length : 0.f, mid.x, mid.z, choke.x, choke.z, std::isfinite(lane.width) ? lane.width : -1.f);
    }
}
}  // namespace circuit
