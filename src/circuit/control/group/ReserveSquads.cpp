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
enum ReserveModeId { MODE_HOLD = 0, MODE_PUSH = 1, MODE_SNIPE = 2, MODE_OUTNUMBERED = 3 };
const char* ModeName(int m)
{
    switch (m) {
        case MODE_PUSH: return "push";
        case MODE_SNIPE: return "snipe";
        case MODE_OUTNUMBERED: return "outnumbered";
        default: return "hold";
    }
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

int CBattleSquads::ReserveMode(int squad) const
{
    const auto it = squads.find(squad);
    return it == squads.end() || !it->second.reserve ? -1 : it->second.reserveMode;
}

void CBattleSquads::DecideReserve(Squad& s, const BattleSquadTemplate& t, float own, bool hasUtility, bool hasArtillery, int frame)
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
    int armedPick = -1, otherPick = -1; float armedD = 0.f, otherD = 0.f;
    for (int i : nearby) {
        const auto& c = contacts[i];
        if (c.def == nullptr || c.ghost || !c.mobile || c.def->IsAbleToFly() || c.pos.y < -20.f) continue;
        const float d = guarded(c.pos);
        if (d > alert2) continue;
        if (c.armed) hostile += c.cost * HealthShare(c);
        if (c.pos.SqDistance2D(s.post) > leash2) continue;
        if (c.armed) { if (armedPick < 0 || d < armedD) { armedPick = i; armedD = d; } }
        else if (otherPick < 0 || d < otherD) { otherPick = i; otherD = d; }
    }
    const int pushPick = armedPick >= 0 ? armedPick : otherPick;
    const float defence = own + s.porcValue * t.staticWeight;
    const bool outnumbered = t.overwhelmRatio > 0.f && hostile > 0.f && hostile >= t.overwhelmRatio * std::max(1.f, defence);

    int mode = MODE_HOLD;
    AIFloat3 aim = RNONE; int aimId = -1; float aimReach = 0.f;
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
            if (c.def == nullptr || c.ghost || c.mobile || !c.armed || c.def->IsAbleToFly() || c.pos.y < -20.f) continue;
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

    const Order wanted = (mode == MODE_PUSH || mode == MODE_SNIPE) ? Order::ATTACK : Order::HOLD;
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

    if (mode == MODE_PUSH) {
        PlaceReservePush(s, t, aim, frame);
    } else if (mode == MODE_SNIPE) {
        // The ordinary formation against the target: the guns at their own standoff, the screen and utility in
        // front of them toward it.
        s.forward = squad_formation::Toward(RP(s.post), RP(aim), facing);
        s.rows = squad_formation::Stack(hasUtility, hasArtillery, t.utilityAhead, t.screenAhead);
        Place(s, t, &aim, aimReach, frame);
    } else {
        // At the post: the screen on it facing the front porc, utility and guns one and two rows behind.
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
        ai->LOG("SQUAD: reserve status squad=%i team=%i mode=%s screen=%i utility=%i artillery=%i own=%.0f porc=%u/%.0f hostile=%.0f post=%.0f,%.0f front=%.0f,%.0f target=%i killed=%.0f lost=%.0f frame=%i",
            s.id, ai->GetTeamId(), ModeName(mode), ranks[0], ranks[1], ranks[2], own, unsigned(s.porc.size()), s.porcValue, hostile,
            s.post.x, s.post.z, s.porc.empty() ? -1.f : s.porc.front().x, s.porc.empty() ? -1.f : s.porc.front().z, aimId,
            s.trades.killed, s.trades.lost, frame);
    }
}

// The push: each armed member at range_fraction (98%) of its own true reach from the target, fanned round it on the
// post side (its lateral order kept, spacing apart along the arc), the utility one row behind the farthest gun.
// A member that already has an enemy in reach holds and fires (fire_first). O(M log M + M x 3).
void CBattleSquads::PlaceReservePush(Squad& s, const BattleSquadTemplate& t, const AIFloat3& target, int frame)
{
    CRouteTask* route = EnsureRoute(s);
    const ranged::Point back = squad_formation::Toward(RP(target), RP(s.post), {-s.forward.x, -s.forward.z});  // target -> post
    s.forward = {-back.x, -back.z};
    s.anchor = s.post;   // PathFriends and Position keep reading the reserve at home
    const ranged::Point fwd = s.forward;
    const auto* area = ai->GetTerrainManager()->GetAreaData();
    auto send = [&](Member& m, CCircuitUnit* unit, AIFloat3 point, float radius) {
        CTerrainManager::CorrectPosition(point);
        point.y = area->GetElevationAt(point.x, point.z);
        const bool displaced = RValid(m.sent) && frame - m.sentFrame >= 10 * FRAMES_PER_SEC
            && unit->GetPos(frame).SqDistance2D(m.sent) > 4.f * t.repath * t.repath;
        if (RValid(m.sent) && m.sent.SqDistance2D(point) < t.repath * t.repath && !displaced) return;
        if (route->SetUnitRoute(unit, {point}, radius)) { m.sent = point; m.sentFrame = frame; }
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
