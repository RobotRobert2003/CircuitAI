// Owner 2026-12-06: the lane reserve, a passive battle group behind the furthest front porc.
//
// "It caps out at about 30% of the AI's total army value (mobile units) on the map, hangs out near the furthest
// front porc, and defends if anything comes near it. [...] sets them within jammer range 100 elmos behind the
// furthest forward porc. Its job is to defend and grow in size to defeat t1 pushes, and reinforce building porc
// until it finishes. If front porc is under attack by non-static units, the lane reserve will push back at it to
// 98% true weapon range to defeat it, then retreat back to the porc. High range artillery units in the lane reserve
// like Thanatos and Arbiter and Sheldons and Hounds are allowed to fire at enemy static artillery that's in range of
// front porc, and when that is the case then the other units should form a screening line in front of them."
//
// Script (systems/combat/lane_reserve.as) owns who joins (25% of the eligible production, the 30% cap), the post
// (100 elmos behind the furthest front porc, finished or being built, pulled inside our jammer's radius) and the
// front porc list; it calls CBattleSquads::Reserve every few seconds. This file decides, once per template period:
//
//   threat   armed mobile ground enemies (seen or radar-identified, not ghosts) within reserve_alert of the post or
//            of a front porc. Their metal x health is the hostile value; the target is the one nearest the porc,
//            within reserve_leash of the post (unarmed mobiles only when no armed one is there).
//   push     a target: every armed member walks to 98% (range_fraction) of its own true, height-aware reach from
//            the target (StandoffFor), fanned round it on the post side; utility trails one row behind the guns.
//            With fire_first a member that already has an enemy in true reach x range_fraction holds and fires.
//            A target that left radar and LOS is pushed at its last place for reserve_calm_seconds.
//   outnumbered  hostile >= overwhelm_ratio x (own + porc metal x static_weight): it holds at the post and fires
//            from there, under the porc, instead of walking out into the push.
//   snipe    no threat, listed guns (template "artillery" + listed_artillery_only): the nearest enemy static
//            artillery (role arty or ground reach >= snipe_min_range) within snipe_radius of the post whose true
//            reach covers a front porc, where a gun's 98% true-reach stand is within snipe_leash of the post. The
//            ordinary Place: guns at their own standoff, the screen and utility in rows in front of them (and held
//            outside the target's reach while the guns outrange it, porc_hold_margin).
//   hold     otherwise: rows at the post facing the front porc, screen on the post, utility and guns behind.
//
// No merges, withdrawals or walking home: a reserve that loses every member is released ("destroyed") and script
// opens a new one. Cost: one RangedWorld query per decision around the post (radius alert + porc spread, or
// snipe_radius), O(K x P) porc tests, O(K_s x G) standoff tests for the static contacts that reach a porc, and the
// push placement O(M log M + M x 3) (StandoffFor). Commands only when a slot moves more than repath.
#include "control/group/BattleSquads.h"
#include "module/MilitaryManager.h"
#include "setup/SetupManager.h"
#include "task/fighter/RangedWorld.h"
#include "task/fighter/RouteTask.h"
#include "terrain/TerrainManager.h"
#include "unit/CircuitDef.h"
#include "unit/CircuitUnit.h"
#include "unit/enemy/EnemyUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Log.h"

#include <algorithm>
#include <cmath>

namespace circuit {

using namespace springai;
using battle_group::Order;

namespace {
ranged::Point RP(const AIFloat3& p) { return {p.x, p.z}; }
bool RValid(const AIFloat3& p) { return p.x >= 0.f; }
const AIFloat3 RNONE(-1.f, 0.f, -1.f);
enum ReserveModeId { MODE_HOLD = 0, MODE_PUSH = 1, MODE_SNIPE = 2, MODE_OUTNUMBERED = 3, MODE_ADVANCE = 4, MODE_WITHDRAW = 5 };
const char* ModeName(int m)
{
    switch (m) {
        case MODE_PUSH: return "push";
        case MODE_SNIPE: return "snipe";
        case MODE_OUTNUMBERED: return "outnumbered";
        case MODE_ADVANCE: return "advance";
        case MODE_WITHDRAW: return "withdraw";
        default: return "hold";
    }
}
// Squared 2D distance from p to the segment a-b.
float SegmentSq(const AIFloat3& p, const AIFloat3& a, const AIFloat3& b)
{
    const float dx = b.x - a.x, dz = b.z - a.z, len2 = dx * dx + dz * dz;
    const float u = len2 > 1.f ? std::clamp(((p.x - a.x) * dx + (p.z - a.z) * dz) / len2, 0.f, 1.f) : 0.f;
    const float ex = a.x + dx * u - p.x, ez = a.z + dz * u - p.z;
    return ex * ex + ez * ez;
}
float HealthShare(const CRangedWorld::Contact& c)
{
    return c.def != nullptr && c.def->GetHealth() > 0.f ? std::clamp(c.health / c.def->GetHealth(), 0.f, 1.f) : 1.f;
}
}  // namespace

bool CBattleSquads::Reserve(int squad, const AIFloat3& post, std::vector<AIFloat3>&& porc, float porcValue)
{
    const auto it = squads.find(squad);
    if (it == squads.end() || !std::isfinite(post.x) || !std::isfinite(post.z)) return false;
    Squad& s = it->second;
    AIFloat3 p = post;
    CTerrainManager::CorrectPosition(p);
    s.reserve = true;
    s.post = p;
    s.porc = std::move(porc);
    s.porc.erase(std::remove_if(s.porc.begin(), s.porc.end(),
        [](const AIFloat3& q) { return !std::isfinite(q.x) || !std::isfinite(q.z) || q.x < 0.f; }), s.porc.end());
    if (s.porc.size() > 32) s.porc.resize(32);
    s.porcValue = std::isfinite(porcValue) ? std::max(0.f, porcValue) : 0.f;
    return true;
}

bool CBattleSquads::ReserveLane(int squad, std::vector<AIFloat3>&& lane)
{
    const auto it = squads.find(squad);
    if (it == squads.end()) return false;
    Squad& s = it->second;
    s.lane = std::move(lane);
    s.lane.erase(std::remove_if(s.lane.begin(), s.lane.end(),
        [](const AIFloat3& q) { return !std::isfinite(q.x) || !std::isfinite(q.z) || q.x < 0.f; }), s.lane.end());
    if (s.lane.size() > 32) s.lane.resize(32);
    for (AIFloat3& q : s.lane) CTerrainManager::CorrectPosition(q);
    if (s.lane.size() < 2) s.lane.clear();
    return true;
}

float CBattleSquads::LaneAlong(const Squad& s, const AIFloat3& p) const
{
    // The distance along the lane of p's nearest lane point. O(L).
    float best = -1.f, bestAlong = 0.f, along = 0.f;
    for (size_t i = 1; i < s.lane.size(); ++i) {
        const AIFloat3& a = s.lane[i - 1]; const AIFloat3& b = s.lane[i];
        const float dx = b.x - a.x, dz = b.z - a.z, len = std::sqrt(dx * dx + dz * dz);
        const float u = len > 1.f ? std::clamp(((p.x - a.x) * dx + (p.z - a.z) * dz) / (len * len), 0.f, 1.f) : 0.f;
        const float d = SegmentSq(p, a, b);
        if (best < 0.f || d < best) { best = d; bestAlong = along + u * len; }
        along += len;
    }
    return bestAlong;
}

AIFloat3 CBattleSquads::LanePoint(const Squad& s, float along) const
{
    if (s.lane.empty()) return s.post;
    for (size_t i = 1; i < s.lane.size(); ++i) {
        const AIFloat3& a = s.lane[i - 1]; const AIFloat3& b = s.lane[i];
        const float len = std::sqrt(a.SqDistance2D(b));
        if (along <= len || i + 1 == s.lane.size()) {
            const float u = len > 1.f ? std::clamp(along / len, 0.f, 1.f) : 1.f;
            AIFloat3 p(a.x + (b.x - a.x) * u, 0.f, a.z + (b.z - a.z) * u);
            CTerrainManager::CorrectPosition(p);
            return p;
        }
        along -= len;
    }
    return s.lane.back();
}

// The lane is clear (collapse): no armed enemy static (seen or ghost porc) and no enemy ground mobile (seen or radar,
// an unidentified blip counts) within collapse_band of the lane, its last collapse_base_skip elmos left out.
// O((K + G) x L) over every contact and ghost, run once per collapse_check_seconds while the reserve holds.
bool CBattleSquads::LaneClear(const Squad& s, const BattleSquadTemplate& t)
{
    if (s.lane.size() < 2) return false;
    float total = 0.f;
    for (size_t i = 1; i < s.lane.size(); ++i) total += std::sqrt(s.lane[i - 1].SqDistance2D(s.lane[i]));
    const float checkLen = total - t.collapseBaseSkip;
    if (checkLen <= 0.f) return false;
    // The checked part of the lane as a polyline (shortened at its end).
    std::vector<AIFloat3> line{s.lane.front()};
    float left = checkLen;
    for (size_t i = 1; i < s.lane.size() && left > 0.f; ++i) {
        const AIFloat3& a = s.lane[i - 1]; const AIFloat3& b = s.lane[i];
        const float len = std::sqrt(a.SqDistance2D(b));
        if (len <= left) { line.push_back(b); left -= len; continue; }
        const float u = len > 1.f ? left / len : 1.f;
        line.push_back(AIFloat3(a.x + (b.x - a.x) * u, 0.f, a.z + (b.z - a.z) * u));
        left = 0.f;
    }
    const float band2 = t.collapseBand * t.collapseBand;
    auto inLane = [&](const AIFloat3& p) {
        for (size_t i = 1; i < line.size(); ++i) if (SegmentSq(p, line[i - 1], line[i]) <= band2) return true;
        return false;
    };
    auto world = military->GetRangedWorld();
    world->Refresh();  // idempotent per frame
    for (const auto& c : world->Contacts()) {
        if (c.pos.y < -20.f || !GroundReachable(s, c.pos)) continue;
        if (c.def != nullptr) {
            if (c.def->IsAbleToFly()) continue;
            if (!c.mobile && !c.armed) continue;          // eco and walls do not hold a lane
            if (c.mobile && c.ghost) continue;            // a mobile's last sighting is not a unit there
        } else if (c.ghost) continue;
        if (inLane(c.pos)) return false;
    }
    for (const auto& g : world->Ghosts()) {
        if (g.def == nullptr || g.mobile || !g.armed || g.def->IsAbleToFly()) continue;
        if (inLane(g.pos)) return false;
    }
    return true;
}

int CBattleSquads::ReserveMode(int squad) const
{
    const auto it = squads.find(squad);
    return it == squads.end() || !it->second.reserve ? -1 : it->second.reserveMode;
}

void CBattleSquads::DecideReserve(Squad& s, const BattleSquadTemplate& t, const AIFloat3& centre, float own, bool hasUtility, bool hasArtillery, int frame)
{
    s.own = own;
    const AIFloat3& base = ai->GetSetupManager()->GetBasePos();
    if (!RValid(s.post)) {
        // Script has not given a post yet: hold at the rally.
        s.order = Order::HOLD; s.anchor = s.rally;
        s.rows = squad_formation::Stack(hasUtility, hasArtillery, t.utilityAhead, t.screenAhead);
        Place(s, t, nullptr, 0.f, frame);
        return;
    }
    // Facing: from the post toward the furthest front porc (script sends it first), else away from our base.
    const ranged::Point away = squad_formation::Toward(RP(base), RP(s.post), s.forward);
    const ranged::Point facing = s.porc.empty() ? away : squad_formation::Toward(RP(s.post), RP(s.porc.front()), away);

    float spread = 0.f;
    for (const AIFloat3& q : s.porc) spread = std::max(spread, q.SqDistance2D(s.post));
    spread = std::sqrt(spread);
    const float zone = std::min(5000.f, std::max(spread + t.reserveAlert, hasArtillery ? t.snipeRadius : 0.f));
    auto world = military->GetRangedWorld();
    world->Refresh();  // idempotent per frame
    world->Nearby(s.post, zone, nearby);
    const auto& contacts = world->Contacts();

    // The threat: mobile ground enemies within reserve_alert of the post or a front porc. O(K x P).
    const float alert2 = t.reserveAlert * t.reserveAlert, leash2 = t.reserveLeash * t.reserveLeash;
    auto guarded = [&](const AIFloat3& p) {
        float best = p.SqDistance2D(s.post);
        for (const AIFloat3& q : s.porc) best = std::min(best, p.SqDistance2D(q));
        return best;
    };
    float hostile = 0.f;
    int armedPick = -1, otherPick = -1, stickyPick = -1; float armedD = 0.f, otherD = 0.f;
    // Owner 2026-12-09 sea rule (Glacial Gap headless: a Thug/Aggravator reserve pushed onto Alligators and
    // hovercraft in the sea band): a land-bound reserve neither counts nor chases contacts standing in the sea.
    const bool landBound = t.seaDepth > 0.f && LandBound(s);
    auto wet = [&](const AIFloat3& p) { return landBound && InSea(p, t.seaDepth); };
    for (int i : nearby) {
        const auto& c = contacts[i];
        if (c.def == nullptr || c.ghost || !c.mobile || c.def->IsAbleToFly() || c.pos.y < -20.f
            || !GroundReachable(s, c.pos) || wet(c.pos)) continue;
        const float d = guarded(c.pos);
        if (d > alert2) continue;
        if (c.armed) hostile += c.cost * HealthShare(c);
        if (c.pos.SqDistance2D(s.post) > leash2) continue;
        if (c.id == s.memId) stickyPick = i;
        if (c.armed) { if (armedPick < 0 || d < armedD) { armedPick = i; armedD = d; } }
        else if (otherPick < 0 || d < otherD) { otherPick = i; otherD = d; }
    }
    // The current target stays while it is still a threat (armed, or nothing armed is there): no flip-flopping
    // between two near-equal enemies, so a retarget (sent past the 15 s correction gate) is a real one.
    const int pushPick = stickyPick >= 0 && (contacts[stickyPick].armed || armedPick < 0) ? stickyPick
        : armedPick >= 0 ? armedPick : otherPick;
    const float defence = own + s.porcValue * t.staticWeight;
    const bool outnumbered = t.overwhelmRatio > 0.f && hostile > 0.f && hostile >= t.overwhelmRatio * std::max(1.f, defence);

    int mode = MODE_HOLD;
    AIFloat3 aim = RNONE; int aimId = -1; float aimReach = 0.f;
    // Owner 2026-12-06 collapse advance. Our porc or post threatened: home first, the advance ends.
    const int cooldown = int(t.collapseCooldownSeconds * FRAMES_PER_SEC);
    if ((s.advancing || s.withdrawing) && (outnumbered || pushPick >= 0)) {
        if (t.log > 0.f) ai->LOG("SQUAD: reserve squad=%i team=%i advance ended: called home hostile=%.0f frame=%i",
            s.id, ai->GetTeamId(), hostile, frame);
        s.advancing = s.withdrawing = false; s.advanceCooldown = frame + cooldown;
    }
    AIFloat3 advanceAt = RNONE; int advanceAim = -1;
    if (s.advancing && s.lane.size() < 2) { s.advancing = false; s.withdrawing = true; s.advanceFrame = frame; }
    if (s.advancing) {
        // Resistance round the reserve's centre: armed enemy metal x health, statics (and ghost porc) x static_weight.
        // O(K + G) for K contacts within collapse_scan and G ghosts.
        world->Nearby(centre, t.collapseScan, nearby);
        float resist = 0.f, nearD = 0.f; int sticky = -1;
        for (int i : nearby) {
            const auto& c = contacts[i];
            if (c.def == nullptr || !c.armed || c.def->IsAbleToFly() || c.pos.y < -20.f
                || (c.mobile && c.ghost) || !GroundReachable(s, c.pos) || wet(c.pos)) continue;
            resist += c.cost * HealthShare(c) * (c.mobile ? 1.f : t.staticWeight);
            const float d = c.pos.SqDistance2D(centre);
            if (c.mobile && (advanceAim < 0 || d < nearD)) { advanceAim = i; nearD = d; }
            if (c.mobile && c.id == s.pushTarget) sticky = i;
        }
        if (sticky >= 0) advanceAim = sticky;   // the enemy it is already fighting stays its target
        const float scan2 = t.collapseScan * t.collapseScan;
        for (const auto& g : world->Ghosts()) {
            if (g.def == nullptr || g.mobile || !g.armed || g.def->IsAbleToFly() || g.pos.SqDistance2D(centre) > scan2) continue;
            resist += g.cost * t.staticWeight;
        }
        s.resistance = resist;
        if (resist >= t.collapseResist * std::max(1.f, own)) {
            if (t.log > 0.f) ai->LOG("SQUAD: reserve squad=%i team=%i advance met resistance %.0f >= %.0f%% of own=%.0f at %.0f/%.0f along, withdraw frame=%i",
                s.id, ai->GetTeamId(), resist, t.collapseResist * 100.f, own, s.laneProgress, LaneAlong(s, s.lane.back()), frame);
            s.advancing = false; s.withdrawing = true; s.advanceFrame = frame; s.advanceCooldown = frame + cooldown;
        } else {
            s.laneProgress = std::max(s.laneProgress, LaneAlong(s, centre));
            advanceAt = LanePoint(s, s.laneProgress + t.collapseStep);
        }
    }
    if (s.withdrawing && (centre.SqDistance2D(s.post) <= 600.f * 600.f || frame - s.advanceFrame > 150 * FRAMES_PER_SEC)) {
        if (t.log > 0.f) ai->LOG("SQUAD: reserve squad=%i team=%i back at the post frame=%i", s.id, ai->GetTeamId(), frame);
        s.withdrawing = false;
    }
    if (outnumbered) {
        mode = MODE_OUTNUMBERED;
    } else if (pushPick >= 0) {
        mode = MODE_PUSH; aim = contacts[pushPick].pos; aimId = contacts[pushPick].id;
        s.memPos = aim; s.memId = aimId; s.memFrame = frame;
    } else if (RValid(s.memPos) && frame - s.memFrame <= int(t.reserveCalmSeconds * FRAMES_PER_SEC)
            && ai->GetEnemyInfo(s.memId) != nullptr) {
        mode = MODE_PUSH; aim = s.memPos; aimId = s.memId;   // a threat that just left radar and LOS
    }
    if (mode != MODE_PUSH) { s.memPos = RNONE; s.memId = -1; }
    if (mode == MODE_HOLD && s.advancing) {
        // Down the lane; an armed mobile met on the way is pushed at 98% true reach (still advancing).
        if (advanceAim >= 0) { aim = contacts[advanceAim].pos; aimId = contacts[advanceAim].id; }
        mode = MODE_ADVANCE;
    } else if (mode == MODE_HOLD && s.withdrawing) {
        mode = MODE_WITHDRAW;
    }

    // The snipe: enemy static artillery that reaches a front porc, for a listed gun standing near the post.
    if (mode == MODE_HOLD && hasArtillery && !s.porc.empty() && t.snipeRadius > 0.f) {
        reserveGuns.clear();
        for (const Member& m : s.members) {
            if (m.rank != Rank::ARTILLERY) continue;
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit != nullptr && !unit->IsDead() && unit->GetTask() == s.route) reserveGuns.push_back(unit);
        }
        const float snipe2 = t.snipeRadius * t.snipeRadius, stand2 = t.snipeLeash * t.snipeLeash;
        int pick = -1; float pickD = 0.f;
        if (!reserveGuns.empty()) for (int i : nearby) {
            const auto& c = contacts[i];
            // Owner 2026-12-13 (D1): a snipe is fire from range; the gun's stand spot must be in reach, not the target.
            if (c.def == nullptr || c.ghost || c.mobile || !c.armed || c.def->IsAbleToFly() || c.pos.y < -20.f
                || wet(c.pos)) continue;
            if (!c.def->IsRoleArty() && c.groundRange < t.snipeMinRange) continue;
            const float d = c.pos.SqDistance2D(s.post);
            if (d > snipe2 || (pick >= 0 && d >= pickD)) continue;
            // In range of a front porc: its true (height-aware) reach from where it stands to that porc.
            bool covers = false;
            for (const AIFloat3& q : s.porc) {
                const float r = TrueReach(c.def, c.pos, q, true);
                if (r > 0.f && c.pos.SqDistance2D(q) <= (r + 32.f) * (r + 32.f)) { covers = true; break; }
            }
            if (!covers) continue;
            // A gun can fire on it from 98% of its true reach, standing within snipe_leash of the post.
            const ranged::Point dir = squad_formation::Toward(RP(c.pos), RP(s.post), {-facing.x, -facing.z});
            bool stands = false;
            for (CCircuitUnit* gun : reserveGuns) {
                const float r = StandoffFor(gun, c.pos, dir, t.rangeFraction);
                const AIFloat3 stand(c.pos.x + dir.x * r, 0.f, c.pos.z + dir.z * r);
                if (stand.SqDistance2D(s.post) <= stand2) { stands = true; break; }
            }
            if (!stands) continue;
            pick = i; pickD = d;
        }
        if (pick >= 0) {
            mode = MODE_SNIPE; aim = contacts[pick].pos; aimId = contacts[pick].id; aimReach = contacts[pick].groundRange;
        }
    }

    // A clear lane and at least collapse_size members: advance down it. The scan every collapse_check_seconds.
    if (mode == MODE_HOLD && t.collapseSize > 0.f && float(s.members.size()) >= t.collapseSize && s.lane.size() >= 2
            && frame >= s.advanceCooldown && frame >= s.collapseCheck) {
        s.collapseCheck = frame + int(t.collapseCheckSeconds * FRAMES_PER_SEC);
        if (LaneClear(s, t)) {
            s.advancing = true; s.withdrawing = false; s.advanceFrame = frame;
            s.laneProgress = LaneAlong(s, centre); s.resistance = 0.f;
            advanceAt = LanePoint(s, s.laneProgress + t.collapseStep);
            mode = MODE_ADVANCE;
            if (t.log > 0.f) ai->LOG("SQUAD: reserve squad=%i team=%i lane clear, advance members=%u own=%.0f lane=%.0f frame=%i",
                s.id, ai->GetTeamId(), unsigned(s.members.size()), own, LaneAlong(s, s.lane.back()), frame);
        }
    }

    const Order wanted = (mode == MODE_PUSH || mode == MODE_SNIPE) ? Order::ATTACK
        : mode == MODE_ADVANCE ? Order::ADVANCE : mode == MODE_WITHDRAW ? Order::WITHDRAW : Order::HOLD;
    if (mode != s.reserveMode || wanted != s.order) {
        if (t.log > 0.f) ai->LOG("SQUAD: reserve squad=%i team=%i %s->%s own=%.0f porc=%.0f hostile=%.0f target=%i (%s) members=%u frame=%i",
            s.id, ai->GetTeamId(), ModeName(s.reserveMode), ModeName(mode), own, s.porcValue, hostile, aimId,
            aimId >= 0 && ai->GetEnemyInfo(aimId) != nullptr && ai->GetEnemyInfo(aimId)->GetCircuitDef() != nullptr
                ? ai->GetEnemyInfo(aimId)->GetCircuitDef()->GetDef()->GetName() : "-",
            unsigned(s.members.size()), frame);
        if (wanted != s.order) s.orderFrame = frame;
        s.reserveMode = mode; s.reserveFrame = frame; s.order = wanted;
    }
    s.target = aimId; s.hostile = hostile;

    if (!(mode == MODE_PUSH || (mode == MODE_ADVANCE && aimId >= 0))) s.pushTarget = -1;
    if (mode == MODE_PUSH || (mode == MODE_ADVANCE && aimId >= 0)) {
        const bool retarget = aimId != s.pushTarget;
        s.pushTarget = aimId;
        PlaceReservePush(s, t, aim, retarget, frame);
    } else if (mode == MODE_ADVANCE) {
        // The ordinary formation marching down the lane: its anchor collapse_step ahead of the reserve's progress.
        const AIFloat3 ahead = LanePoint(s, s.laneProgress + t.collapseStep + 200.f);
        s.forward = squad_formation::Toward(RP(advanceAt), RP(ahead), s.forward);
        s.anchor = advanceAt;
        s.rows = squad_formation::Stack(hasUtility, hasArtillery, t.utilityAhead, t.screenAhead);
        Place(s, t, nullptr, 0.f, frame);
    } else if (mode == MODE_SNIPE) {
        // The ordinary formation against the target: the guns at their own standoff, the screen and utility in
        // front of them toward it.
        s.forward = squad_formation::Toward(RP(s.post), RP(aim), facing);
        s.rows = squad_formation::Stack(hasUtility, hasArtillery, t.utilityAhead, t.screenAhead);
        Place(s, t, &aim, aimReach, frame);
    } else {
        // At the post: the screen on it facing the front porc, utility and guns one and two rows behind.
        // (withdrawing: the same rows at the post, routed with the withdrawal's delays)
        s.forward = facing;
        s.anchor = s.post;
        s.rows.screen = 0.f;
        s.rows.utility = -t.rowDepth * 1.5f;
        s.rows.artillery = -t.rowDepth * 3.f;
        Place(s, t, nullptr, 0.f, frame);
    }

    if (t.log > 0.f && frame >= s.nextLog) {
        s.nextLog = frame + 20 * FRAMES_PER_SEC;
        int ranks[3] = {};
        for (const Member& m : s.members) ++ranks[int(m.rank)];
        ai->LOG("SQUAD: reserve status squad=%i team=%i mode=%s screen=%i utility=%i artillery=%i own=%.0f porc=%u/%.0f hostile=%.0f post=%.0f,%.0f front=%.0f,%.0f target=%i lane=%u along=%.0f resist=%.0f killed=%.0f lost=%.0f frame=%i",
            s.id, ai->GetTeamId(), ModeName(mode), ranks[0], ranks[1], ranks[2], own, unsigned(s.porc.size()), s.porcValue, hostile,
            s.post.x, s.post.z, s.porc.empty() ? -1.f : s.porc.front().x, s.porc.empty() ? -1.f : s.porc.front().z, aimId,
            unsigned(s.lane.size()), s.laneProgress, s.resistance, s.trades.killed, s.trades.lost, frame);
    }
}

// The push: each armed member at range_fraction (98%) of its own true reach from the target, fanned round it on the
// post side (its lateral order kept, spacing apart along the arc), the utility one row behind the farthest gun.
// A member that already has an enemy in reach holds and fires (fire_first). O(M log M + M x 3).
void CBattleSquads::PlaceReservePush(Squad& s, const BattleSquadTemplate& t, const AIFloat3& target, bool retarget, int frame)
{
    CRouteTask* route = EnsureRoute(s);
    const ranged::Point back = squad_formation::Toward(RP(target), RP(s.post), {-s.forward.x, -s.forward.z});  // target -> post
    s.forward = {-back.x, -back.z};
    s.anchor = s.post;   // PathFriends and Position keep reading the reserve at home
    const ranged::Point fwd = s.forward;
    const auto* area = ai->GetTerrainManager()->GetAreaData();
    auto send = [&](Member& m, CCircuitUnit* unit, AIFloat3 point, float radius) {
        CTerrainManager::CorrectPosition(point);
        if (!DryPoint(unit, point, t.seaDepth)) return;   // owner 2026-12-09 sea rule
        point.y = area->GetElevationAt(point.x, point.z);
        // owner 2026-12-06: forward or back as a group, minor corrections at most every correction_seconds
        // (a new target is a new order: sent at once)
        if (!(retarget && RValid(point)) && !MaySend(s, t, m, unit, point, t.repath, frame)) return;
        if (route->SetUnitRoute(unit, {point}, radius)) { m.sent = point; m.sentFrame = frame; m.sentOrder = s.order; m.sentLead = 0.f; }
    };
    struct Item { Member* m; CCircuitUnit* unit; float lateral; };
    std::vector<Item> armed, support;
    armed.reserve(s.members.size());
    for (Member& m : s.members) {
        CCircuitUnit* unit = ai->GetTeamUnit(m.id);
        if (unit == nullptr || unit->IsDead() || unit->GetTask() != route) continue;
        const AIFloat3& p = unit->GetPos(frame);
        // across the axis, left of the facing positive (as Place)
        const Item item{&m, unit, -(p.x - target.x) * fwd.z + (p.z - target.z) * fwd.x};
        (m.rank == Rank::UTILITY ? support : armed).push_back(item);
    }
    auto byLateral = [](const Item& a, const Item& b) { return a.lateral != b.lateral ? a.lateral < b.lateral : a.m->id < b.m->id; };
    std::sort(armed.begin(), armed.end(), byLateral);
    std::sort(support.begin(), support.end(), byLateral);
    const bool fireMode = t.fireFirst > 0.f && s.launched;
    float farthest = 0.f;
    const int n = int(armed.size());
    for (int i = 0; i < n; ++i) {
        Member& m = *armed[i].m;
        CCircuitUnit* unit = armed[i].unit;
        const float flat = std::max(96.f, unit->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND) * t.rangeFraction);
        if (fireMode && FireStep(s, t, m, unit, frame)) { farthest = std::max(farthest, flat); continue; }
        // Fanned on the arc of its own reach: index order is left to right across the facing.
        const float theta = -std::clamp((float(i) - float(n - 1) * .5f) * t.spacing / flat, -.9f, .9f);
        const float cs = std::cos(theta), sn = std::sin(theta);
        const ranged::Point dir{back.x * cs - back.z * sn, back.x * sn + back.z * cs};
        const float r = StandoffFor(unit, target, dir, t.rangeFraction);   // height-aware: 98% of the true reach
        farthest = std::max(farthest, r);
        send(m, unit, AIFloat3(target.x + dir.x * r, 0.f, target.z + dir.z * r), 32.f);
    }
    if (support.empty()) return;
    // Utility: a row one row_depth behind the farthest gun's stand, centred on the axis.
    const float behind = std::max(farthest, 200.f) + t.rowDepth;
    const ranged::Point centre{target.x + back.x * behind, target.z + back.z * behind};
    const int perRow = squad_formation::PerRow(t.rowWidth, t.spacing);
    const int count = int(support.size());
    for (int i = 0; i < count; ++i) {
        const ranged::Point slot = squad_formation::RowSlot(centre, fwd, i, count, t.spacing, perRow, t.rowDepth);
        send(*support[i].m, support[i].unit, AIFloat3(slot.x, 0.f, slot.z), 48.f);
    }
}

}  // namespace circuit
