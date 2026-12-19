#include "control/group/BattleSquads.h"
#include "module/MilitaryManager.h"
#include "setup/SetupManager.h"
#include "spring/SpringUnit.h"
#include "task/fighter/RangedWorld.h"
#include "task/fighter/RouteTask.h"
#include "terrain/BattleAnalysis.h"
#include "terrain/TerrainManager.h"
#include "terrain/BattleAnalysis.h"
#include "unit/CircuitDef.h"
#include "unit/CircuitUnit.h"
#include "unit/enemy/EnemyUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "util/math/Geometry.h"
#include "json/json.h"
#include "Log.h"

#include <algorithm>
#include <limits>
#include <cmath>
#include <cstdlib>
#include <cstring>

namespace circuit {

using namespace springai;
using battle_group::Order;
using battle_group::Stance;

namespace {
constexpr float MAX_ASSAULT_REACH = 3000.f;           // owner 2026-12-04 outrange assault: map-wide specials excluded
constexpr int ASSAULT_HOLD = 10 * FRAMES_PER_SEC;     // a started outrange assault is held at least 10 s
ranged::Point P(const AIFloat3& p) { return {p.x, p.z}; }
bool Valid(const AIFloat3& p) { return p.x >= 0.f; }
const AIFloat3 NONE_POS(-1.f, 0.f, -1.f);

// One float lever: JSON key -> member, clamped to [lo, hi].
struct Lever { const char* key; float BattleSquadTemplate::* field; float lo, hi; };
const Lever LEVERS[] = {
    {"utility_ahead", &BattleSquadTemplate::utilityAhead, 0.f, 600.f},
    {"screen_ahead", &BattleSquadTemplate::screenAhead, 0.f, 600.f},
    {"spacing", &BattleSquadTemplate::spacing, 16.f, 300.f},
    {"row_width", &BattleSquadTemplate::rowWidth, 0.f, 2000.f},
    {"row_depth", &BattleSquadTemplate::rowDepth, 16.f, 300.f},
    {"range_fraction", &BattleSquadTemplate::rangeFraction, 0.3f, 1.f},
    {"screen_range_fraction", &BattleSquadTemplate::screenRangeFraction, 0.3f, 1.f},
    {"min_screen_distance", &BattleSquadTemplate::minScreenDistance, 0.f, 1000.f},
    {"porc_hold_margin", &BattleSquadTemplate::porcHoldMargin, -1.f, 500.f},
    {"collapse_rate", &BattleSquadTemplate::collapseRate, 0.f, 1.f},
    {"collapse_seconds", &BattleSquadTemplate::collapseSeconds, 0.f, 120.f},
    {"collapse_ahead", &BattleSquadTemplate::collapseAhead, 0.f, 400.f},
    {"follow_radius", &BattleSquadTemplate::followRadius, 100.f, 6000.f},
    {"escort_radius", &BattleSquadTemplate::escortRadius, 0.f, 4000.f},
    {"escort_leash", &BattleSquadTemplate::escortLeash, 0.f, 2000.f},
    {"threat_radius", &BattleSquadTemplate::threatRadius, 200.f, 5000.f},
    {"engage_radius", &BattleSquadTemplate::engageRadius, 200.f, 6000.f},
    {"static_weight", &BattleSquadTemplate::staticWeight, 0.f, 10.f},
    {"outrange_assault_ratio", &BattleSquadTemplate::outrangeAssaultRatio, 0.f, 10.f},
    {"outrange_assault_radius", &BattleSquadTemplate::outrangeAssaultRadius, 200.f, 3000.f},
    {"advantage_enter", &BattleSquadTemplate::advantageEnter, 0.1f, 10.f},
    {"advantage_exit", &BattleSquadTemplate::advantageExit, 0.f, 10.f},
    {"pace_step", &BattleSquadTemplate::paceStep, 32.f, 3000.f},
    {"pace_tolerance", &BattleSquadTemplate::paceTolerance, 32.f, 3000.f},
    {"wait_seconds", &BattleSquadTemplate::waitSeconds, 0.f, 600.f},
    {"repath", &BattleSquadTemplate::repath, 8.f, 1000.f},
    {"withdraw_step", &BattleSquadTemplate::withdrawStep, 64.f, 4000.f},
    {"withdraw_screen_delay", &BattleSquadTemplate::withdrawScreenDelay, 0.f, 20.f},
    {"withdraw_rear_delay", &BattleSquadTemplate::withdrawRearDelay, -1.f, 20.f},
    {"advance_rear_delay", &BattleSquadTemplate::advanceRearDelay, -1.f, 20.f},
    {"attack_rear_delay", &BattleSquadTemplate::attackRearDelay, -1.f, 20.f},
    {"order_min_seconds", &BattleSquadTemplate::orderMinSeconds, 0.f, 60.f},
    {"withdraw_confirm", &BattleSquadTemplate::withdrawConfirm, 1.f, 10.f},
    {"withdraw_hold_seconds", &BattleSquadTemplate::withdrawHoldSeconds, 0.f, 120.f},
    {"reenter_factor", &BattleSquadTemplate::reenterFactor, 1.f, 3.f},
    {"momentum_prior", &BattleSquadTemplate::momentumPrior, 1.f, 20000.f},
    {"momentum_half_life", &BattleSquadTemplate::momentumHalfLife, 1.f, 1800.f},
    {"momentum_press", &BattleSquadTemplate::momentumPress, 0.f, 2.f},
    {"momentum_caution", &BattleSquadTemplate::momentumCaution, 0.f, 2.f},
    {"momentum_fall_back", &BattleSquadTemplate::momentumFallBack, 0.f, 1.f},
    {"merge_radius", &BattleSquadTemplate::mergeRadius, 0.f, 6000.f},
    {"home_radius", &BattleSquadTemplate::homeRadius, 100.f, 6000.f},
    {"ghost_margin", &BattleSquadTemplate::ghostMargin, 0.f, 500.f},
    {"ghost_max_range", &BattleSquadTemplate::ghostMaxRange, 0.f, 5000.f},
    {"dive_chance", &BattleSquadTemplate::diveChance, 0.f, 1.f},
    {"utility_trail", &BattleSquadTemplate::utilityTrail, -1.f, 2000.f},
    {"artillery_trail", &BattleSquadTemplate::artilleryTrail, -1.f, 2000.f},
    {"leash_trail_guns", &BattleSquadTemplate::leashTrailGuns, 0.f, 1.f},  // owner 2026-12-12
    {"overwhelm_ratio", &BattleSquadTemplate::overwhelmRatio, 0.f, 20.f},
    {"static_reach_margin", &BattleSquadTemplate::staticReachMargin, -1.f, 1000.f},
    {"screen_leash", &BattleSquadTemplate::screenLeash, -1.f, 2000.f},
    {"withdraw_min", &BattleSquadTemplate::withdrawMin, -1.f, 4000.f},
    {"withdraw_max", &BattleSquadTemplate::withdrawMax, -1.f, 4000.f},
    {"seek_radius", &BattleSquadTemplate::seekRadius, 0.f, 6000.f},
    {"target_memory_seconds", &BattleSquadTemplate::targetMemorySeconds, 0.f, 120.f},
    {"ghost_target_seconds", &BattleSquadTemplate::ghostTargetSeconds, 0.f, 600.f},
    {"ghost_ignore_seconds", &BattleSquadTemplate::ghostIgnoreSeconds, 0.f, 1800.f},
    {"ghost_fire", &BattleSquadTemplate::ghostFire, 0.f, 1.f},
    {"mobile_reach_margin", &BattleSquadTemplate::mobileReachMargin, -1.f, 2000.f},
    {"stall_seconds", &BattleSquadTemplate::stallSeconds, 0.f, 600.f},
    {"sight_standoff", &BattleSquadTemplate::sightStandoff, 0.f, 400.f},
    {"true_reach", &BattleSquadTemplate::trueReach, 0.f, 1.f},
    {"fire_first", &BattleSquadTemplate::fireFirst, 0.f, 1.f},
    {"fire_approach", &BattleSquadTemplate::fireApproach, 0.f, 1000.f},
    {"fire_hold_seconds", &BattleSquadTemplate::fireHoldSeconds, 2.f, 120.f},
    {"fire_line_check", &BattleSquadTemplate::fireLineCheck, 0.f, 1.f},
    {"fire_stand_move", &BattleSquadTemplate::fireStandMove, 0.f, 1500.f},
    {"fire_stand_mobile", &BattleSquadTemplate::fireStandMobile, 0.f, 1.f},
    {"correction_seconds", &BattleSquadTemplate::correctionSeconds, 0.f, 120.f},
    {"move_lead", &BattleSquadTemplate::moveLead, 0.f, 3000.f},
    {"group_step", &BattleSquadTemplate::groupStep, 0.f, 2000.f},
    // owner 2026-12-16 artillery battlegroups (Salt Reef AI 14 churn)
    {"squad_guns", &BattleSquadTemplate::squadGuns, 0.f, 1.f},
    {"aim_lock_seconds", &BattleSquadTemplate::aimLockSeconds, 0.f, 120.f},
    {"facing_deadband", &BattleSquadTemplate::facingDeadband, 0.f, 90.f},
    {"fire_lock", &BattleSquadTemplate::fireLock, 0.f, 1.f},
    {"fire_hold_ground", &BattleSquadTemplate::fireHoldGround, 0.f, 1.f},
    {"fire_state_seconds", &BattleSquadTemplate::fireStateSeconds, 0.f, 600.f},
    {"reachable_slots", &BattleSquadTemplate::reachableSlots, 0.f, 1.f},
    {"max_detour", &BattleSquadTemplate::maxDetour, 0.f, 10.f},              // owner 2026-12-16 circuitous routes
    {"detour_min_distance", &BattleSquadTemplate::detourMinDistance, 0.f, 6000.f},
    {"detour_refresh", &BattleSquadTemplate::detourRefresh, 64.f, 2000.f},
    {"retreat_route", &BattleSquadTemplate::retreatRoute, 0.f, 1.f},          // owner 2026-12-16 retreat by land
    // owner 2026-12-16 TECH t3 rush (Tartar Steppe AI 8)
    {"hunt", &BattleSquadTemplate::hunt, 0.f, 1.f},
    {"hunt_spam_cost", &BattleSquadTemplate::huntSpamCost, 0.f, 5000.f},
    {"hunt_hold_seconds", &BattleSquadTemplate::huntHoldSeconds, 5.f, 600.f},
    {"engage_reach", &BattleSquadTemplate::engageReach, -1.f, 3000.f},
    {"no_retreat", &BattleSquadTemplate::noRetreat, 0.f, 1.f},
    {"guns_hurt_seconds", &BattleSquadTemplate::gunsHurtSeconds, 0.f, 60.f},
    {"guns_hurt_tanky_health", &BattleSquadTemplate::gunsHurtTankyHealth, 0.f, 100000.f},
    {"guns_hurt_fraction", &BattleSquadTemplate::gunsHurtFraction, 0.f, 1.f},
    {"guns_hurt_leg", &BattleSquadTemplate::gunsHurtLeg, 0.f, 4000.f},
    {"brush_angle", &BattleSquadTemplate::brushAngle, .1f, 1.4f},
    {"brush_seconds", &BattleSquadTemplate::brushSeconds, 2.f, 60.f},
    {"brush_loss", &BattleSquadTemplate::brushLoss, .01f, .2f},
    {"brush_hurt", &BattleSquadTemplate::brushHurt, .3f, .95f},
    {"repair_done", &BattleSquadTemplate::repairDone, .9f, 1.f},
    {"repair_behind", &BattleSquadTemplate::repairBehind, 200.f, 2000.f},
    {"cut_hold_ratio", &BattleSquadTemplate::cutHoldRatio, 0.f, 100.f},
    {"repair_skip_ratio", &BattleSquadTemplate::repairSkipRatio, 0.f, 100.f},
    {"repair_skip_health", &BattleSquadTemplate::repairSkipHealth, .3f, 1.f},
    {"heavy_margin", &BattleSquadTemplate::heavyMargin, 0.f, 1000.f},
    {"guard_radius", &BattleSquadTemplate::guardRadius, 100.f, 1000.f},
    {"breakthrough_ratio", &BattleSquadTemplate::breakthroughRatio, 1.f, 100.f},
    {"commander_priority", &BattleSquadTemplate::commanderPriority, .01f, 1.f},
    {"brush_any_tier", &BattleSquadTemplate::brushAnyTier, 0.f, 1.f},
    {"brush_min_metal", &BattleSquadTemplate::brushMinMetal, 0.f, 100000.f},        // owner 2026-12-18
    {"brush_min_metal_count", &BattleSquadTemplate::brushMinMetalCount, 1.f, 100.f},
    {"brush_exchange", &BattleSquadTemplate::brushExchange, 0.f, 1.f},
    {"move_cap_seconds", &BattleSquadTemplate::moveCapSeconds, 0.f, 60.f},
    {"engage_move_seconds", &BattleSquadTemplate::engageMoveSeconds, 0.f, 30.f},
    {"intercept_move_cap_seconds", &BattleSquadTemplate::interceptMoveCapSeconds, 0.f, 60.f},
    {"retreat_porc_behind", &BattleSquadTemplate::retreatPorcBehind, -1.f, 3000.f},
    {"porc_lane_width", &BattleSquadTemplate::porcLaneWidth, 200.f, 5000.f},
    {"enemy_porc_margin", &BattleSquadTemplate::enemyPorcMargin, -1.f, 1000.f},
    {"intercept_patrol_seconds", &BattleSquadTemplate::interceptPatrolSeconds, 1.f, 3600.f},
    {"intercept_patrol_radius", &BattleSquadTemplate::interceptPatrolRadius, 16.f, 500.f},
    {"intercept_reach_radius", &BattleSquadTemplate::interceptReachRadius, 0.f, 600.f},
    {"intercept_contact_radius", &BattleSquadTemplate::interceptContactRadius, 0.f, 3000.f},
    {"intercept_fan", &BattleSquadTemplate::interceptFan, .1f, 2.6f},
    {"intercept_dodge", &BattleSquadTemplate::interceptDodge, 0.f, 300.f},
    {"intercept_dodge_seconds", &BattleSquadTemplate::interceptDodgeSeconds, .5f, 30.f},
    {"intercept_attack_cycle", &BattleSquadTemplate::interceptAttackCycle, 0.f, 60.f},
    {"intercept_attack_seconds", &BattleSquadTemplate::interceptAttackSeconds, .5f, 30.f},
    {"intercept_spotters", &BattleSquadTemplate::interceptSpotters, 0.f, 32.f},          // owner 2026-12-15
    {"intercept_spotter_sight", &BattleSquadTemplate::interceptSpotterSight, .2f, 1.f},
    {"sea_depth", &BattleSquadTemplate::seaDepth, 0.f, 500.f},  // owner 2026-12-09 sea rule
    // owner 2026-12-14 shelled_* (Rock Jungle: squads sat under outranging artillery)
    {"shelled_seconds", &BattleSquadTemplate::shelledSeconds, 0.f, 120.f},
    {"shelled_window", &BattleSquadTemplate::shelledWindow, 2.f, 60.f},
    {"shelled_pull_seconds", &BattleSquadTemplate::shelledPullSeconds, 1.f, 300.f},
    {"shelled_step_seconds", &BattleSquadTemplate::shelledStepSeconds, 1.f, 120.f},
    {"shelled_charge_ratio", &BattleSquadTemplate::shelledChargeRatio, 0.f, 20.f},
    {"shelled_margin", &BattleSquadTemplate::shelledMargin, 0.f, 1500.f},
    {"shelled_unarmed_reach", &BattleSquadTemplate::shelledUnarmedReach, 0.f, 3000.f},
    // owner 2026-12-18 (Forge AI 15 Artillery Screen dithered): judged by the guns, strategic shooters ignored,
    // the gun line held while the aim is in reach, recruits walking in not counted (BattleSquads.h)
    {"shelled_by_guns", &BattleSquadTemplate::shelledByGuns, 0.f, 1.f},
    {"shelled_max_reach", &BattleSquadTemplate::shelledMaxReach, 0.f, 40000.f},
    {"gun_line_hold", &BattleSquadTemplate::gunLineHold, 0.f, 1.f},
    {"join_radius", &BattleSquadTemplate::joinRadius, 0.f, 6000.f},
    // owner 2026-12-06 lane reserve (ReserveSquads.cpp)
    {"listed_artillery_only", &BattleSquadTemplate::listedArtilleryOnly, 0.f, 1.f},
    {"reserve_alert", &BattleSquadTemplate::reserveAlert, 100.f, 4000.f},
    {"reserve_leash", &BattleSquadTemplate::reserveLeash, 100.f, 5000.f},
    {"reserve_calm_seconds", &BattleSquadTemplate::reserveCalmSeconds, 0.f, 60.f},
    {"snipe_radius", &BattleSquadTemplate::snipeRadius, 0.f, 5000.f},
    {"snipe_leash", &BattleSquadTemplate::snipeLeash, 0.f, 4000.f},
    {"snipe_min_range", &BattleSquadTemplate::snipeMinRange, 0.f, 3000.f},
    {"collapse_size", &BattleSquadTemplate::collapseSize, 0.f, 200.f},
    {"collapse_band", &BattleSquadTemplate::collapseBand, 100.f, 5000.f},
    {"collapse_check_seconds", &BattleSquadTemplate::collapseCheckSeconds, 1.f, 60.f},
    {"collapse_resist", &BattleSquadTemplate::collapseResist, .05f, 10.f},
    {"collapse_scan", &BattleSquadTemplate::collapseScan, 200.f, 5000.f},
    {"collapse_step", &BattleSquadTemplate::collapseStep, 100.f, 3000.f},
    {"collapse_cooldown_seconds", &BattleSquadTemplate::collapseCooldownSeconds, 0.f, 900.f},
    {"collapse_base_skip", &BattleSquadTemplate::collapseBaseSkip, 0.f, 6000.f},
    {"period", &BattleSquadTemplate::period, 0.5f, 30.f},
    {"log", &BattleSquadTemplate::log, 0.f, 1.f},
};
}

CBattleSquads::CBattleSquads(CCircuitAI* ai, CMilitaryManager* military) : ai(ai), military(military) {}

void CBattleSquads::ReadConfig(const Json::Value& root)
{
    templates.clear();
    const Json::Value& all = root["squad_formations"];
    if (!all.isObject()) return;
    for (const std::string& name : all.getMemberNames()) {
        const Json::Value& j = all[name];
        if (!j.isObject()) { ai->LOG("SQUAD: template %s is not an object", name.c_str()); continue; }
        BattleSquadTemplate t;
        t.name = name;
        for (const std::string& key : j.getMemberNames()) {
            const Json::Value& v = j[key];
            if (key == "screen" || key == "utility" || key == "artillery" || key == "heavy_porc" || key == "ignored_cover") {
                std::vector<int>& list = key == "screen" ? t.screen : (key == "utility" ? t.utility :
                    (key == "heavy_porc" ? t.heavyPorc : (key == "ignored_cover" ? t.ignoredCover : t.artillery)));
                if (!v.isArray()) { ai->LOG("SQUAD: %s.%s: not an array", name.c_str(), key.c_str()); continue; }
                for (const auto& unit : v) {
                    // Another faction's file may list types this game lacks: skipped quietly.
                    const CCircuitDef* def = unit.isString() ? ai->GetCircuitDef(unit.asCString()) : nullptr;
                    if (def != nullptr) list.push_back(def->GetId());
                }
                std::sort(list.begin(), list.end());
                list.erase(std::unique(list.begin(), list.end()), list.end());
                continue;
            }
            if (key == "break_size" && v.isNumeric()) { t.breakSize = std::clamp(v.asInt(), 0, 32); continue; }
            if (key == "size_max" && v.isNumeric()) { t.sizeMax = std::clamp(v.asInt(), 1, 64); continue; }
            bool known = false;
            for (const Lever& l : LEVERS) {
                if (key != l.key) continue;
                known = true;
                if (v.isNumeric()) t.*(l.field) = std::clamp(v.asFloat(), l.lo, l.hi);
                else ai->LOG("SQUAD: %s.%s: not a number", name.c_str(), key.c_str());
            }
            if (!known) ai->LOG("SQUAD: %s.%s: unknown key", name.c_str(), key.c_str());
        }
        ai->LOG("SQUAD: template %s screen=%u utility=%u artillery=%u break=%i max=%i",
            name.c_str(), unsigned(t.screen.size()), unsigned(t.utility.size()), unsigned(t.artillery.size()), t.breakSize, t.sizeMax);
        templates.push_back(std::move(t));
    }
}

int CBattleSquads::TemplateIndex(const std::string& name) const
{
    for (std::size_t i = 0; i < templates.size(); ++i) if (templates[i].name == name) return int(i);
    return -1;
}

// A listed type takes its list's rank; an unlisted one falls back by role:
// artillery to the back, support and anti-air in the middle, the rest in front.
CBattleSquads::Rank CBattleSquads::RankOf(const BattleSquadTemplate& t, const CCircuitDef* def) const
{
    const int id = def->GetId();
    if (std::binary_search(t.artillery.begin(), t.artillery.end(), id)) return Rank::ARTILLERY;
    if (std::binary_search(t.utility.begin(), t.utility.end(), id)) return Rank::UTILITY;
    if (std::binary_search(t.screen.begin(), t.screen.end(), id)) return Rank::SCREEN;
    // owner 2026-12-06 lane reserve: listed_artillery_only keeps unlisted guns out of the back row
    if (def->IsRoleArty() && t.listedArtilleryOnly <= 0.f) return Rank::ARTILLERY;
    if (def->IsRoleSupport() || def->IsRoleAA()) return Rank::UTILITY;
    return Rank::SCREEN;
}

int CBattleSquads::Create(const std::string& tmpl, const std::string& label, const AIFloat3& rally)
{
    const int index = TemplateIndex(tmpl);
    if (index < 0) return -1;
    Squad s;
    s.id = nextId++; s.tmpl = index; s.label = label; s.rally = rally; s.anchor = rally;
    s.created = ai->GetLastFrame();
    const AIFloat3& base = ai->GetSetupManager()->GetBasePos();
    s.forward = squad_formation::Toward(P(base), P(rally), {1.f, 0.f});
    ai->LOG("SQUAD: create squad=%i template=%s label=%s rally=%.0f,%.0f frame=%i",
        s.id, tmpl.c_str(), label.c_str(), rally.x, rally.z, s.created);
    squads.emplace(s.id, std::move(s));
    return nextId - 1;
}

bool CBattleSquads::Add(int squad, CCircuitUnit* unit)
{
    const auto it = squads.find(squad);
    if (it == squads.end() || unit == nullptr || unit->IsDead()) return false;
    Squad& s = it->second;
    const int id = unit->GetId();
    const auto old = squadOf.find(id);
    if (old != squadOf.end()) return old->second == squad;
    Member m;
    m.id = id; m.rank = RankOf(templates[s.tmpl], unit->GetCircuitDef()); m.joined = ai->GetLastFrame();
    s.members.push_back(m);
    squadOf[id] = squad;
    if(s.defense) {
        unit->ClearPriorityTarget();
        unit->SetMicroUntil(-1);
        unit->SetCommanderTarget(-1,ai->GetLastFrame());
    }
    return true;
}

bool CBattleSquads::ControlsDefensiveFire(const CCircuitUnit* unit) const
{
    if(!unit) return false;
    const auto member=squadOf.find(unit->GetId());
    if(member==squadOf.end()) return false;
    const auto squad=squads.find(member->second);
    return squad!=squads.end() && squad->second.defense!=0 && unit->GetTask()==squad->second.route;
}

bool CBattleSquads::Owns(const CCircuitUnit* unit) const
{
    if (unit == nullptr) return false;
    const auto member = squadOf.find(unit->GetId());
    if (member == squadOf.end()) return false;
    const auto squad = squads.find(member->second);
    return squad != squads.end() && squad->second.route != nullptr && unit->GetTask() == squad->second.route;
}

bool CBattleSquads::Launch(int squad)
{
    const auto it = squads.find(squad);
    if (it == squads.end()) return false;
    Squad& s = it->second;
    if (s.launched) return true;
    s.launched = true;
    const float chance = templates[s.tmpl].diveChance;
    s.dive = chance > 0.f && float(rand()) / float(RAND_MAX) < chance;
    s.nextFrame = 0;
    s.waitSince = -1;
    ai->LOG("SQUAD: launch squad=%i label=%s members=%u mode=%s frame=%i", s.id, s.label.c_str(), unsigned(s.members.size()),
        s.dive ? "dive" : "battle", ai->GetLastFrame());
    return true;
}

bool CBattleSquads::SetGoal(int squad, const AIFloat3& goal)
{
    const auto it = squads.find(squad);
    if (it == squads.end() || !std::isfinite(goal.x) || !std::isfinite(goal.z)) return false;
    it->second.goal = goal;
    return true;
}

bool CBattleSquads::SetRally(int squad, const AIFloat3& rally)
{
    const auto it = squads.find(squad);
    if (it == squads.end() || it->second.launched || !std::isfinite(rally.x) || !std::isfinite(rally.z)) return false;
    AIFloat3 p = rally;
    CTerrainManager::CorrectPosition(p);
    it->second.rally = p;
    it->second.anchor = p;   // an unlaunched squad holds at its rally (Update sets anchor = rally)
    return true;
}

bool CBattleSquads::Follow(int squad, CCircuitUnit* unit)
{
    const auto it = squads.find(squad);
    if (it == squads.end() || unit == nullptr || unit->IsDead()) return false;
    Squad& s = it->second;
    s.escort = true;
    const int id = unit->GetId();
    if (std::find(s.follow.begin(), s.follow.end(), id) == s.follow.end()) s.follow.push_back(id);
    return true;
}

int CBattleSquads::Following(int squad) const
{
    const auto it = squads.find(squad);
    if (it == squads.end()) return -1;
    int alive = 0;
    for (int id : it->second.follow) {
        CCircuitUnit* unit = ai->GetTeamUnit(id);
        if (unit != nullptr && !unit->IsDead()) ++alive;
    }
    return alive;
}

bool CBattleSquads::Follows(int squad, int unitId) const
{
    const auto it = squads.find(squad);
    if (it == squads.end()) return false;
    const auto& f = it->second.follow;
    return std::find(f.begin(), f.end(), unitId) != f.end();
}

bool CBattleSquads::Release(int squad, const char* why)
{
    if (squads.count(squad) == 0) return false;
    Drop(squad, why);
    return true;
}

bool CBattleSquads::Remove(int squad, int unitId)
{
    const auto owner = squadOf.find(unitId);
    if (owner == squadOf.end() || owner->second != squad) return false;
    squadOf.erase(owner);
    const auto it = squads.find(squad);
    if (it == squads.end()) return true;
    Squad& s = it->second;
    for (auto m = s.members.begin(); m != s.members.end(); ++m) {
        if (m->id != unitId) continue;
        if (s.defense != 0) {
            CCircuitUnit* unit = ai->GetTeamUnit(unitId);
            if (unit != nullptr && unit->GetTask() == s.route) unit->ClearPriorityTarget();
        }
        if (updating) m->id = -1;   // pruned by the next decision (GetTeamUnit(-1) is null)
        else s.members.erase(m);
        break;
    }
    if (templates[s.tmpl].log > 0.f)
        ai->LOG("SQUAD: remove squad=%i unit=%i members=%u frame=%i", squad, unitId, unsigned(s.members.size()), ai->GetLastFrame());
    return true;
}

// The squad's members go back to their ordinary tasks: the route ends, its
// units go idle and MakeTask finds them in no squad.
void CBattleSquads::Drop(int squadId, const char* why)
{
    const auto it = squads.find(squadId);
    if (it == squads.end()) return;
    CRouteTask* route = it->second.route;
    if (it->second.defense) for (const Member& m : it->second.members) {
        auto u = ai->GetTeamUnit(m.id);
        if (u && u->GetTask() == route) u->ClearPriorityTarget();
    }
    for (const Member& m : it->second.members) squadOf.erase(m.id);
    ai->LOG("SQUAD: release squad=%i label=%s members=%u why=%s killed=%.0f lost=%.0f frame=%i",
        squadId, it->second.label.c_str(), unsigned(it->second.members.size()), why,
        it->second.trades.killed, it->second.trades.lost, ai->GetLastFrame());
    squads.erase(it);
    if (route != nullptr && !route->IsDead()) military->AbortTask(route);
}

IUnitTask* CBattleSquads::TaskFor(CCircuitUnit* unit)
{
    if (unit == nullptr) return nullptr;
    const auto it = squadOf.find(unit->GetId());
    if (it == squadOf.end()) return nullptr;
    const auto s = squads.find(it->second);
    if (s == squads.end()) return nullptr;
    for (Member& m : s->second.members) if (m.id == unit->GetId()) m.sent = NONE_POS;  // re-sent on the next decision
    unit->TrySetFireState(CCircuitDef::FireType::OPEN);
    return EnsureRoute(s->second);
}

int CBattleSquads::SquadOf(int unitId) const
{
    const auto it = squadOf.find(unitId);
    return it == squadOf.end() ? -1 : it->second;
}

// Owner 2026-12-14 shelled_* (Rock Jungle AI 14): see BattleSquadTemplate. O(H) for the squad's H shells (<= SHELL_MAX).
void CBattleSquads::ShellHit(CCircuitUnit* victim, int attackerId, const AIFloat3& from)
{
    if (victim == nullptr || !Valid(from)) return;
    const auto it = squadOf.find(victim->GetId());
    if (it == squadOf.end()) return;
    const auto sq = squads.find(it->second);
    if (sq == squads.end()) return;
    Squad& s = sq->second;
    if (s.tmpl < 0 || size_t(s.tmpl) >= templates.size() || templates[s.tmpl].shelledSeconds <= 0.f) return;
    const BattleSquadTemplate& t = templates[s.tmpl];
    const int frame = ai->GetLastFrame();
    const AIFloat3 at = victim->GetPos(frame);
    const float d = std::sqrt(at.SqDistance2D(from));
    CCircuitDef* def = victim->GetCircuitDef();
    const float own = def != nullptr && def->IsAttacker() ? def->GetMaxRange(CCircuitDef::RangeType::LAND) : 0.f;
    // In reach of the victim (or near an unarmed one): an ordinary fight, not shelling.
    if (d <= (own > 0.f ? own + 16.f : t.shelledUnarmedReach)) return;
    // Owner 2026-12-18 shelled_max_reach (Forge AI 15: a hit from ~5,400 with no seen shooter was placed at the map
    // edge and the whole group charged it): strategic artillery, or an unseen spot past seek_radius, is no shell.
    if (t.shelledMaxReach > 0.f) {
        if (d > t.shelledMaxReach) return;
        if (attackerId < 0 && t.seekRadius > 0.f && Valid(s.gunCentre)
            && s.gunCentre.SqDistance2D(from) > t.seekRadius * t.seekRadius) return;
    }
    // Owner 2026-12-18 shelled_by_guns (Forge AI 15: a screen tank hit by a Rocketeer from 712 pulled the group back
    // though our Ambassadors reach 1,300): a shooter within the true reach of the squad's longest gun is a target
    // (hit back, Decide), not a shell. The current hit-back shooter is kept while it keeps hitting. O(1).
    if (t.shelledByGuns > 0.f && s.gunDef != nullptr && Valid(s.gunCentre)) {
        const float r = TrueReach(s.gunDef, s.gunCentre, from, true);
        if (r > 0.f && s.gunCentre.SqDistance2D(from) <= r * r) {
            if (attackerId >= 0 && (s.hitBackId < 0 || s.hitBackId == attackerId || frame - s.hitBackFrame > 3 * FRAMES_PER_SEC)) {
                s.hitBackId = attackerId; s.hitBackFrame = frame;
            }
            return;
        }
    }
    constexpr size_t SHELL_MAX = 24;
    for (auto& h : s.shells) if (attackerId >= 0 && h.attacker == attackerId) {
        h.frame = frame; h.from = from; h.at = at; h.reach = std::max(h.reach, d);
        return;
    }
    if (s.shells.size() >= SHELL_MAX) {
        auto oldest = std::min_element(s.shells.begin(), s.shells.end(),
            [](const Squad::Shell& a, const Squad::Shell& b) { return a.frame < b.frame; });
        *oldest = {attackerId, frame, from, at, d};
    } else {
        s.shells.push_back({attackerId, frame, from, at, d});
    }
    if (s.shelledSince < 0) s.shelledSince = frame;
}

int CBattleSquads::Shelled(int squad)
{
    const auto it = squads.find(squad);
    if (it == squads.end()) return -1;
    Squad& s = it->second;
    if (s.tmpl < 0 || size_t(s.tmpl) >= templates.size()) return 0;
    int shooter = -1; AIFloat3 pos; float reach = 0.f;
    const int frame = ai->GetLastFrame();
    ShelledFor(s, templates[s.tmpl], 0.f, s.rally, frame, shooter, pos, reach);
    return s.shelledSince < 0 ? 0 : std::max(1, (frame - s.shelledSince) / FRAMES_PER_SEC);
}

bool CBattleSquads::ShelledFor(Squad& s, const BattleSquadTemplate& t, float seconds, const AIFloat3& centre, int frame,
    int& shooter, AIFloat3& shooterPos, float& reach)
{
    shooter = -1; shooterPos = NONE_POS; reach = 0.f;
    if (t.shelledSeconds <= 0.f) { s.shells.clear(); s.shelledSince = -1; return false; }
    const int window = int(t.shelledWindow * FRAMES_PER_SEC);
    s.shells.erase(std::remove_if(s.shells.begin(), s.shells.end(),
        [&](const Squad::Shell& h) { return frame - h.frame > window; }), s.shells.end());
    if (s.shells.empty()) { s.shelledSince = -1; return false; }
    float best = 0.f;
    for (const auto& h : s.shells) {
        reach = std::max(reach, h.reach);
        const float d = h.from.SqDistance2D(centre);
        if (!Valid(shooterPos) || d < best) { best = d; shooterPos = h.from; shooter = h.attacker; }
    }
    return s.shelledSince >= 0 && frame - s.shelledSince >= int(seconds * FRAMES_PER_SEC);
}

AIFloat3 CBattleSquads::OutOfShelling(Squad& s, const BattleSquadTemplate& t, const AIFloat3& from)
{
    if (s.shells.empty()) return NONE_POS;
    // Owner 2026-12-16 retreat_route: a pull-out point the squad reaches by land without a long bypass.
    const int frame = ai->GetLastFrame();
    CBattleAnalysis* battle = ai->GetBattle();
    const bool own = t.retreatRoute > 0.f && battle != nullptr && EnsureLandField(s, t, from, frame);
    const float detour = t.maxDetour > 0.f ? t.maxDetour : 1.75f;
    const auto byLand = [&](const AIFloat3& p) {
        if (!own) return true;
        const float route = battle->LandDistanceAt(s.landDist, p);
        return route >= 0.f && route <= detour * std::max(NearestMember(s, p), 1.f) + 128.f;
    };
    const auto clear = [&](const AIFloat3& p) {
        for (const auto& h : s.shells) {
            const float r = h.reach + t.shelledMargin;
            if (h.from.SqDistance2D(p) < r * r) return false;
        }
        return true;
    };
    // Away from the nearest shooter first, then toward base; 8 steps of a quarter of the needed distance.
    const auto* closest = &s.shells.front();
    for (const auto& h : s.shells) if (h.from.SqDistance2D(from) < closest->from.SqDistance2D(from)) closest = &h;
    const AIFloat3& base = ai->GetSetupManager()->GetBasePos();
    const ranged::Point dirs[2] = {
        squad_formation::Toward(P(closest->from), P(from), {0.f, 1.f}),
        squad_formation::Toward(P(from), P(base), {0.f, 1.f})};
    const float need = std::max(200.f, closest->reach + t.shelledMargin - std::sqrt(closest->from.SqDistance2D(from)));
    for (int i = 0; i < 2; ++i) {
        const auto& dir = dirs[i];
        for (int k = 1; k <= 8; ++k) {
            const float len = need * .25f * float(k + 3);
            AIFloat3 p;
            if (i == 1) {
                p = RetreatPoint(s, t, from, dir, len, frame);   // toward base: by land when the straight way is closed
            } else {
                p = AIFloat3(from.x + dir.x * len, 0.f, from.z + dir.z * len);
                CTerrainManager::CorrectPosition(p);
                if (!byLand(p)) continue;
            }
            if (clear(p) && GroundReachable(s, p)) return p;
        }
    }
    return NONE_POS;
}

int CBattleSquads::Size(int squad) const
{
    const auto it = squads.find(squad);
    return it == squads.end() ? -1 : int(it->second.members.size());
}

int CBattleSquads::Armed(int squad) const
{
    const auto it = squads.find(squad);
    if (it == squads.end()) return -1;
    int armed = 0;
    for (const Member& m : it->second.members) if (m.rank != Rank::UTILITY) ++armed;
    return armed;
}

int CBattleSquads::AnyMember(int squad) const
{
    const auto it = squads.find(squad);
    if (it == squads.end()) return -1;
    int any = -1;
    for (const Member& m : it->second.members) {
        CCircuitUnit* unit = ai->GetTeamUnit(m.id);
        if (unit == nullptr || unit->IsDead()) continue;
        if (m.rank != Rank::UTILITY) return m.id;
        if (any < 0) any = m.id;
    }
    return any;
}

int CBattleSquads::OrderOf(int squad) const
{
    const auto it = squads.find(squad);
    return it == squads.end() ? -1 : int(it->second.order);
}

int CBattleSquads::DiveOf(int squad) const
{
    const auto it = squads.find(squad);
    return it == squads.end() ? -1 : int(it->second.dive);
}

float CBattleSquads::Value(int squad) const
{
    const auto it = squads.find(squad);
    return it == squads.end() ? -1.f : it->second.own;
}

bool CBattleSquads::GroundReachable(const Squad& squad, const AIFloat3& target, float range) const
{
    auto* terrain = ai->GetTerrainManager();
    for (const Member& member : squad.members) {
        CCircuitUnit* unit = ai->GetTeamUnit(member.id);
        if (unit != nullptr && !unit->IsDead()
            && terrain->CanReachAt(unit, target, range)) return true;
    }
    return false;
}

int CBattleSquads::LandClass(const Squad& s) const
{
    int rank = 3;   // 0 vehicle, 1 bot, 2 all-terrain
    auto* terrain = ai->GetTerrainManager();
    for (const Member& m : s.members) {
        CCircuitUnit* unit = m.id >= 0 ? ai->GetTeamUnit(m.id) : nullptr;
        if (unit == nullptr || unit->IsDead()) continue;
        const CCircuitDef* def = unit->GetCircuitDef();
        if (def == nullptr || def->IsAbleToFly()) continue;
        const auto* mt = terrain->GetMobileTypeById(def->GetMobileId());
        if (mt == nullptr || mt->canHover || mt->maxElevation < 0.f || mt->minElevation < -1000.f) continue;
        rank = std::min(rank, mt->maxSlope > 0.8f ? 2 : (mt->maxSlope > 0.2f ? 1 : 0));
        if (rank == 0) break;
    }
    // owner 2026-12-16: all-terrain walkers need no route check; bots reach ground vehicles cannot (own classes)
    return rank == 0 ? CBattleAnalysis::L_LAND : rank == 1 ? CBattleAnalysis::L_BOT : -1;
}

const std::vector<float>* CBattleSquads::HomeField(int cls, int frame)
{
    CBattleAnalysis* battle = ai->GetBattle();
    if (battle == nullptr || cls < 0) return nullptr;
    const AIFloat3& base = ai->GetSetupManager()->GetBasePos();
    HomeDistances& h = homeFields[cls];
    if (h.dist.empty() || !Valid(h.base) || h.base.SqDistance2D(base) > 128.f * 128.f
            || frame - h.frame >= 60 * FRAMES_PER_SEC) {
        battle->LandDistance({base}, cls, h.dist);
        h.base = base; h.frame = frame;
    }
    return h.dist.empty() ? nullptr : &h.dist;
}

AIFloat3 CBattleSquads::RetreatPoint(Squad& s, const BattleSquadTemplate& t, const AIFloat3& from, ranged::Point dir,
    float length, int frame, const char** why)
{
    const auto straightAt = [&](ranged::Point d) {
        AIFloat3 p(from.x + d.x * length, 0.f, from.z + d.z * length);
        CTerrainManager::CorrectPosition(p);
        return p;
    };
    const AIFloat3 straight = straightAt(dir);
    if (why != nullptr) *why = "straight";
    if (t.retreatRoute <= 0.f || length <= 0.f) return straight;
    const int cls = LandClass(s);
    CBattleAnalysis* battle = ai->GetBattle();
    if (cls < 0 || battle == nullptr) return straight;   // all-terrain, hover, amphibious or air: as before
    const bool own = EnsureLandField(s, t, from, frame);
    const float detour = t.maxDetour > 0.f ? t.maxDetour : 1.75f;
    // reached from the squad without a long bypass (no field: trusted)
    const auto reached = [&](const AIFloat3& p) {
        if (!own) return true;
        const float route = battle->LandDistanceAt(s.landDist, p);
        const float line = NearestMember(s, p);
        return route >= 0.f && route <= detour * std::max(line, 1.f) + 128.f;
    };
    const std::vector<float>* home = HomeField(cls, frame);
    const float fromHome = home != nullptr ? battle->LandDistanceAt(*home, from) : -1.f;
    if (fromHome >= 0.f) {
        const float straightHome = battle->LandDistanceAt(*home, straight);
        if (battle->IsPassable(straight, cls) && straightHome >= 0.f && fromHome - straightHome >= .5f * length
                && reached(straight)) return straight;
        const AIFloat3 p = battle->LandDescend(*home, from, length);
        if (Valid(p)) {
            if (why != nullptr) *why = "land route home";
            return p;
        }
    }
    // no land route home (an island, a sea between): the straight point when the squad reaches it, else turned
    if (battle->IsPassable(straight, cls) && reached(straight)) return straight;
    static const float turns[] = {.5236f, -.5236f, 1.0472f, -1.0472f, 1.5708f, -1.5708f, 2.0944f, -2.0944f};
    for (float a : turns) {
        const float c = std::cos(a), sn = std::sin(a);
        const AIFloat3 p = straightAt({dir.x * c - dir.z * sn, dir.x * sn + dir.z * c});
        if (battle->IsPassable(p, cls) && reached(p)) {
            if (why != nullptr) *why = "turned (no land route home)";
            return p;
        }
    }
    if (why != nullptr) *why = "holds (no open ground reached)";
    return from;
}

bool CBattleSquads::EnsureLandField(Squad& s, const BattleSquadTemplate& t, const AIFloat3& centre, int frame)
{
    CBattleAnalysis* battle = ai->GetBattle();
    if (battle == nullptr) return false;
    const int cls = LandClass(s);
    if (cls < 0) { s.landDist.clear(); s.landCls = -1; return false; }
    if (cls == s.landCls && !s.landDist.empty() && Valid(s.landFrom)
            && s.landFrom.SqDistance2D(centre) < t.detourRefresh * t.detourRefresh
            && frame - s.landFrame < 20 * FRAMES_PER_SEC) return true;
    std::vector<AIFloat3> from;
    from.reserve(s.members.size());
    for (const Member& m : s.members) {
        CCircuitUnit* unit = m.id >= 0 ? ai->GetTeamUnit(m.id) : nullptr;
        if (unit != nullptr && !unit->IsDead()) from.push_back(unit->GetPos(frame));
    }
    battle->LandDistance(from, cls, s.landDist);
    s.landFrom = centre; s.landFrame = frame; s.landCls = cls;
    return !s.landDist.empty();
}

float CBattleSquads::NearestMember(const Squad& s, const AIFloat3& p) const
{
    const int frame = ai->GetLastFrame();
    float best = -1.f;
    for (const Member& m : s.members) {
        CCircuitUnit* unit = m.id >= 0 ? ai->GetTeamUnit(m.id) : nullptr;
        if (unit == nullptr || unit->IsDead()) continue;
        const float d = unit->GetPos(frame).SqDistance2D(p);
        if (best < 0.f || d < best) best = d;
    }
    return best < 0.f ? -1.f : std::sqrt(best);
}

bool CBattleSquads::Circuitous(Squad& s, const BattleSquadTemplate& t, const AIFloat3& p, float* routeOut, float* straightOut)
{
    if (t.maxDetour <= 0.f || s.landDist.empty()) return false;
    const float straight = NearestMember(s, p);
    // within the longest ground reach of the squad, the guns fire from where they stand: no route needed
    if (straight < 0.f || straight <= std::max(t.detourMinDistance, s.reachMax)) return false;
    const float route = ai->GetBattle()->LandDistanceAt(s.landDist, p);
    if (routeOut != nullptr) *routeOut = route;
    if (straightOut != nullptr) *straightOut = straight;
    return route >= 0.f && route > t.maxDetour * straight;
}

float CBattleSquads::RouteLength(int squad, const AIFloat3& point)
{
    const auto it = squads.find(squad);
    if (it == squads.end() || it->second.tmpl < 0) return -2.f;
    Squad& s = it->second;
    const int frame = ai->GetLastFrame();
    AIFloat3 centre; int n = 0;
    for (const Member& m : s.members) {
        CCircuitUnit* unit = m.id >= 0 ? ai->GetTeamUnit(m.id) : nullptr;
        if (unit != nullptr && !unit->IsDead()) { centre += unit->GetPos(frame); ++n; }
    }
    if (n == 0) return -2.f;
    centre *= 1.f / float(n);
    if (!EnsureLandField(s, templates[s.tmpl], centre, frame)) return -2.f;
    return ai->GetBattle()->LandDistanceAt(s.landDist, point);
}

float CBattleSquads::Detour(int squad, const AIFloat3& point)
{
    const float route = RouteLength(squad, point);
    if (route == -2.f) return 0.f;
    if (route < 0.f) return -1.f;
    const auto it = squads.find(squad);
    const float straight = it == squads.end() ? -1.f : NearestMember(it->second, point);
    return straight <= 1.f ? 1.f : std::max(1.f, route / straight);
}

// Owner 2026-12-16 (Tartar Steppe, AI 8 TECH t3 rush: "doesn't have a lane, so it should proceed forward to the
// nearest valid enemy (non-spam, non-naval) without rapidly changing targets until its artillery is in range of
// valid targets"). The hunted enemy: the nearest to the guns among the enemies this AI knows (seen, on radar, or a
// remembered structure), not air, not under water or in the sea, not a mobile costing hunt_spam_cost metal or
// less, not an unarmed mobile, reachable on the ground by a member. Held until it is gone, a mobile leaves radar
// and sight, the guns stand on it, or hunt_hold_seconds pass. limit: the guns' engage reach, for the log only.
void CBattleSquads::Hunt(Squad& s, const BattleSquadTemplate& t, const AIFloat3& guns, float limit, int frame)
{
    if (t.hunt <= 0.f || s.homeward || s.dive) {
        s.huntId = -1; s.huntPos = NONE_POS;
        return;
    }
    const int hold = int(t.huntHoldSeconds * FRAMES_PER_SEC);
    if (s.huntId >= 0) {
        const CEnemyInfo* e = ai->GetEnemyInfo(s.huntId);
        const CCircuitDef* def = e != nullptr ? e->GetCircuitDef() : nullptr;
        bool keep = e != nullptr && !e->IsHidden() && def != nullptr && frame - s.huntFrame < hold;
        if (keep && def->IsMobile() && !e->IsInRadarOrLOS()) keep = false;
        if (keep) {
            s.huntPos = e->GetPos();
            // the guns stand on it and nothing there to shoot: given up, so the next pick is another enemy
            if (guns.SqDistance2D(s.huntPos) < 200.f * 200.f) { s.huntSkip = s.huntId; keep = false; }
        } else if (e != nullptr && !e->IsInRadarOrLOS() && frame - s.huntFrame >= hold) {
            s.huntSkip = s.huntId;   // a remembered structure not found in hunt_hold_seconds: not re-picked at once
        }
        if (keep) return;
    } else if (s.huntFrame >= 0 && frame - s.huntFrame < 5 * FRAMES_PER_SEC) {
        return;   // nothing found at the last pick: the full scan at most every 5 s
    }
    const float depth = std::max(t.seaDepth, 10.f);
    int bestId = -1; AIFloat3 bestPos = NONE_POS; float bestD = 0.f; const CCircuitDef* bestDef = nullptr;
    for (const auto& [id, e] : ai->GetEnemyInfos()) {
        if (e == nullptr || id == s.huntSkip || e->IsHidden()) continue;
        const CCircuitDef* def = e->GetCircuitDef();
        if (def == nullptr || def->IsAbleToFly()) continue;
        const AIFloat3& p = e->GetPos();
        if (!std::isfinite(p.x) || !std::isfinite(p.z) || p.y < -20.f) continue;
        const bool mobile = def->IsMobile();
        if (mobile && (!e->IsInRadarOrLOS() || e->GetCost() <= t.huntSpamCost || def->GetMaxRange(CCircuitDef::RangeType::LAND) <= 0.f)) continue;
        const float d = p.SqDistance2D(guns);
        if (bestId >= 0 && d >= bestD) continue;
        if (InSea(p, depth) || !GroundReachable(s, p)) continue;   // nearer candidates only: few reach checks
        bestId = id; bestPos = p; bestD = d; bestDef = def;
    }
    if (bestId != s.huntId && t.log > 0.f) {
        if (bestId >= 0)
            ai->LOG("SQUAD: hunt squad=%i team=%i label=%s target=%i (%s) at=%.0f,%.0f dist=%.0f reach=%.0f frame=%i",
                s.id, ai->GetTeamId(), s.label.c_str(), bestId, bestDef->GetDef()->GetName(), bestPos.x, bestPos.z,
                std::sqrt(bestD), limit, frame);
        else
            ai->LOG("SQUAD: hunt squad=%i team=%i label=%s none (script goal) frame=%i", s.id, ai->GetTeamId(), s.label.c_str(), frame);
    }
    s.huntId = bestId; s.huntPos = bestPos; s.huntFrame = frame;
}

AIFloat3 CBattleSquads::GoalOf(const Squad& s) const
{
    if (s.huntId >= 0 && Valid(s.huntPos)) return s.huntPos;
    return Valid(s.goal) ? s.goal : s.anchor;
}

float CBattleSquads::PathEnemy(const std::vector<AIFloat3>& path, float width, float staticWeight)
{
    if (path.empty() || width <= 0.f) return 0.f;
    auto world = military->GetRangedWorld();
    world->Refresh();  // idempotent per frame
    const auto& contacts = world->Contacts();
    counted.clear();
    float total = 0.f;
    const float w2 = width * width;
    for (const AIFloat3& p : path) {
        world->Nearby(p, width, nearby);
        for (int i : nearby) {
            const auto& c = contacts[i];
            if (c.def == nullptr || !c.armed || c.def->IsAbleToFly() || c.pos.y < -20.f) continue;
            if (c.pos.SqDistance2D(p) > w2) continue;
            if (std::find(counted.begin(), counted.end(), c.id) != counted.end()) continue;
            counted.push_back(c.id);
            const float health = c.def->GetHealth() > 0.f ? std::clamp(c.health / c.def->GetHealth(), 0.f, 1.f) : 1.f;
            total += c.cost * health * (c.mobile ? 1.f : staticWeight);
        }
    }
    // Ghost porc (structures out of sight, their spot not seen empty) counts at full health.
    for (const auto& g : world->Ghosts()) {
        if (g.def == nullptr || !g.armed) continue;
        for (const AIFloat3& p : path) {
            if (g.pos.SqDistance2D(p) <= w2) { total += g.cost * staticWeight; break; }
        }
    }
    return total;
}

float CBattleSquads::PathFriends(const std::vector<AIFloat3>& path, float width, int exceptSquad) const
{
    float total = 0.f;
    const float w2 = width * width;
    for (const auto& [id, s] : squads) {
        if (id == exceptSquad || !s.launched || s.homeward || s.reserve || !Valid(s.anchor)) continue;   // a reserve stays home
        for (const AIFloat3& p : path) {
            if (s.anchor.SqDistance2D(p) <= w2) { total += s.own; break; }
        }
    }
    return total;
}

CRouteTask* CBattleSquads::EnsureRoute(Squad& s)
{
    if (s.route != nullptr && !s.route->IsDead()) return s.route;
    IFighterTask* task = military->Enqueue(TaskF::Common(IFighterTask::FightType::ROUTE));
    s.route = static_cast<CRouteTask*>(task);
    s.route->SetTraversal(false, 96.f, false);
    s.route->SetHoldPosition(true);   // they stand on their slots and fire at will; no chasing
    s.route->SetFormationControl(s.defense != 0);
    // Owner 2026-12-07 move cap: a hull idle short of its slot is recovered by the squad's own capped orders.
    if (s.defense > 1 && templates[s.tmpl].moveCapSeconds > 0.f)
        s.route->SetFormationRetryFrames(int(templates[s.tmpl].moveCapSeconds * FRAMES_PER_SEC));
    else if (s.defense == 1 && templates[s.tmpl].interceptMoveCapSeconds > 0.f)   // owner 2026-12-11
        s.route->SetFormationRetryFrames(int(templates[s.tmpl].interceptMoveCapSeconds * FRAMES_PER_SEC));
    s.route->SetGhostVolleys(templates[s.tmpl].ghostFire > 0.f);   // owner 2026-12-06: squad guns fire on ghost porc
    s.route->SetSquadGuns(s.defense == 0 && templates[s.tmpl].squadGuns > 0.f);   // owner 2026-12-16: one mover
    // Headless 12-16 (All That Simmers): an idle member short of its slot got the same MOVE again every second from
    // the route's idle retry; with squad_guns it waits correction_seconds like any other correction.
    if (s.defense == 0 && templates[s.tmpl].squadGuns > 0.f && templates[s.tmpl].correctionSeconds > 0.f)
        s.route->SetFormationRetryFrames(int(templates[s.tmpl].correctionSeconds * FRAMES_PER_SEC));
    s.route->SetRoute({Valid(s.anchor) ? s.anchor : s.rally});
    for (Member& m : s.members) m.sent = NONE_POS;
    return s.route;
}

void CBattleSquads::TaskRemoved(IUnitTask* task)
{
    for (auto& [id, s] : squads) if (s.route == task) s.route = nullptr;
}

void CBattleSquads::UnitDestroyed(CCircuitUnit* unit, int frame)
{
    if (unit == nullptr) return;
    const auto it = squadOf.find(unit->GetId());
    if (it == squadOf.end()) return;
    const auto s = squads.find(it->second);
    squadOf.erase(it);
    if (s == squads.end()) return;
    Squad& q = s->second;
    const BattleSquadTemplate& t = templates[q.tmpl];
    trade::Loss(q.trades, unit->GetCircuitDef()->GetCostM(), frame, int(t.momentumHalfLife * FRAMES_PER_SEC));
    const auto gone = std::find_if(q.members.begin(), q.members.end(), [&](const Member& m) { return m.id == unit->GetId(); });
    if (gone == q.members.end()) return;
    if (gone->rank != Rank::ARTILLERY) q.frontDeaths += unit->GetCircuitDef()->GetHealth();  // the collapse rate counts deaths
    // Sensors and flak count as losses too. Keep the combat cohort as the
    // denominator: utility deaths then make the retreat budget conservative,
    // while non-ground weapons never inflate the required firing majority.
    if (q.defense > 1 && gone->enteredPass==q.passFrame
        && (q.phase == defensive::Phase::APPROACH || q.phase == defensive::Phase::SWEEP || q.phase == defensive::Phase::PEEL)) ++q.passLost;
    // The field life per rank is the A/B measure: does the screen soak for the guns?
    if (t.log > 0.f) ai->LOG("SQUAD: lost squad=%i unit=%s %i rank=%s life=%i launched=%i left=%u frame=%i", q.id,
        unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(), squad_formation::Name(gone->rank),
        (frame - gone->joined) / FRAMES_PER_SEC, int(q.launched), unsigned(q.members.size() - 1), frame);
    q.members.erase(gone);
}

void CBattleSquads::EnemyKilled(int attackerId, float metal, int frame)
{
    const auto it = squadOf.find(attackerId);
    if (it == squadOf.end()) return;
    const auto s = squads.find(it->second);
    if (s == squads.end()) return;
    trade::Kill(s->second.trades, metal, frame, int(templates[s->second.tmpl].momentumHalfLife * FRAMES_PER_SEC));
}

// Puts a member that a native default task took (the ranged engagement, an
// attack or defend squad, idle) back on the squad's route. Retreat, player
// orders and external control keep it for now; another script route (an air
// emergency, a spam lane) took it on purpose: it leaves the squad (false).
bool CBattleSquads::Claim(Squad& s, CCircuitUnit* unit)
{
    IUnitTask* task = unit->GetTask();
    if (task == nullptr || task->GetManager() != military) return true;
    const auto type = task->GetType();
    if (type == IUnitTask::Type::PLAYER || type == IUnitTask::Type::RETREAT || type == IUnitTask::Type::NIL
        || task->IsExternalControlled()) return true;
    CRouteTask* route = EnsureRoute(s);
    if (task == route) return true;
    if (type == IUnitTask::Type::FIGHTER
        && static_cast<IFighterTask*>(task)->GetFightType() == IFighterTask::FightType::ROUTE) {
        // Owner 2026-12-19 (Swirly Rock live): a unit script moved here from another battle squad (BattleSquadRemove
        // then BattleSquadAdd: the radar-dot probe, a Brush Guard outliving its intercept) still runs its old squad's
        // route, which no longer lists it; it is ours. Any other script route (air emergency, spam lane) keeps it.
        // O(S), only for such a unit, once (the route is reassigned below).
        const auto own = squadOf.find(unit->GetId());
        if (own == squadOf.end() || own->second != s.id) return false;
        bool squadRoute = false;
        for (const auto& [id, o] : squads) if (id != s.id && o.route == task) { squadRoute = true; break; }
        if (!squadRoute) return false;
    }
    if(s.defense) unit->SetMicroUntil(-1);
    military->AssignTask(unit, route);
    unit->TrySetFireState(CCircuitDef::FireType::OPEN);
    return true;
}

float CBattleSquads::GhostDepth(const AIFloat3& p, float margin, float maxRange) const
{
    if (maxRange <= 0.f) return 0.f;
    float worst = 0.f;
    for (const auto& g : military->GetRangedWorld()->Ghosts()) {
        if (g.def == nullptr || !g.armed || g.groundRange <= 0.f || g.groundRange > maxRange) continue;
        const float depth = g.groundRange + margin - std::sqrt(p.SqDistance2D(g.pos));
        worst = std::max(worst, depth);
    }
    return worst;
}

// A def's longest ground-capable weapon, else its longest; nullptr if unarmed. O(W).
static const CRangedWorld::Weapon* GroundWeapon(CRangedWorld* world, int land, CCircuitDef* def)
{
    const auto& caps = world->CapabilitiesFor(def);
    // Owner 2026-12-02: only weapons that can hit a ground target count. Lance (legrail) and the
    // missile trucks carry a longer air-only weapon; standing at its reach left Lance's 650 ground
    // laser out of range. A unit with no ground-capable weapon keeps the longest one.
    const CRangedWorld::Weapon* best = nullptr;
    const CRangedWorld::Weapon* any = nullptr;
    for (const auto& w : caps.weapons) {
        if (w.range <= 0.f || w.fake) continue;
        if (any == nullptr || w.range > any->range) any = &w;
        if ((w.category & land) != 0 && (best == nullptr || w.range > best->range)) best = &w;
    }
    return best != nullptr ? best : any;
}

float CBattleSquads::TrueReach(CCircuitDef* def, const AIFloat3& from, const AIFloat3& to, bool groundOnly)
{
    const CRangedWorld::Weapon* w = def != nullptr ? GroundWeapon(military->GetRangedWorld().get(), ai->GetLandCategory(), def) : nullptr;
    if (w == nullptr || (groundOnly && (w->category & ai->GetLandCategory()) == 0)) return 0.f;   // an AA-only enemy is no threat to guns
    return military->GetRangedWorld()->Range(*w, from, to);
}

// Owner 2026-12-09 sea rule (Glacial Gap: FRONT battlegroups ordered into the sea band and toward the far shore
// they could not reach stood in the water for 10 minutes). Hulls that float, hover, dive or fly keep the sea.
bool CBattleSquads::SeaCapable(const CCircuitDef* def)
{
    return def == nullptr || def->IsAbleToFly() || def->IsFloater() || def->IsSurfer() || def->IsAbleToDive()
        || def->IsAmphibious() || def->IsSubmarine();
}

bool CBattleSquads::InSea(const AIFloat3& p, float depth) const
{
    return depth > 0.f && ai->GetTerrainManager()->GetAreaData()->GetElevationAt(p.x, p.z) < -depth;
}

// The deepest sea_depth any template asks for, for checks with no template (Pressure, CommanderState). O(T).
float CBattleSquads::SeaDepthAny() const
{
    float depth = 0.f;
    for (const auto& t : templates) depth = std::max(depth, t.seaDepth);
    return depth;
}

// Most armed hulls are land-only (ties count as land). O(M).
bool CBattleSquads::LandBound(const Squad& s) const
{
    int land = 0, sea = 0;
    for (const auto& m : s.members) {
        if (m.rank == Rank::UTILITY) continue;
        CCircuitUnit* u = ai->GetTeamUnit(m.id);
        if (u == nullptr) continue;
        if (SeaCapable(u->GetCircuitDef())) ++sea; else ++land;
    }
    return land > 0 && land >= sea;
}

// A land-only hull's slot in the sea moves to the nearest dry ground its own area reaches around the slot (owner
// 2026-12-18), else the first walking from the slot toward the hull; false: none (keep the last order). O(1) when
// dry, else up to ~1,900 lookups.
bool CBattleSquads::DryPoint(CCircuitUnit* unit, AIFloat3& point, float depth)
{
    if (depth <= 0.f || unit == nullptr || SeaCapable(unit->GetCircuitDef()) || !InSea(point, depth)) return true;
    auto terrain = ai->GetTerrainManager();
    const AIFloat3 here = unit->GetPos(ai->GetLastFrame());
    auto dry = [&](AIFloat3 q, AIFloat3& out) {
        CTerrainManager::CorrectPosition(q);
        if (InSea(q, depth) || !terrain->CanMoveToPos(unit->GetArea(), q)) return false;
        q.y = terrain->GetAreaData()->GetElevationAt(q.x, q.z);
        out = q;
        return true;
    };
    // Owner 2026-12-18 (Thermal Shock AI 11: the Artillery Screen's gun line stood in a lake ~2,800 elmos across;
    // the straight walk from each wet slot toward the hull, then toward base, crossed the lake and stopped on the
    // home shore, so ~35 members were sent back to the backline and stood there, recruits never left it): the
    // nearest dry ground the hull's own area reaches AROUND the slot, ring by ring every 64 elmos out to
    // DRY_RING_MAX; on the first ring with one, the spot nearest the hull. O(rings x 2 pi r / 64), only when wet.
    constexpr float DRY_RING_STEP = 64.f, DRY_RING_MAX = 1536.f, TWO_PI = 6.2831853f;
    for (float r = DRY_RING_STEP; r <= DRY_RING_MAX; r += DRY_RING_STEP) {
        const int n = std::clamp(int(TWO_PI * r / DRY_RING_STEP), 8, 160);
        AIFloat3 best; float bestSq = -1.f;
        for (int k = 0; k < n; ++k) {
            const float a = TWO_PI * float(k) / float(n);
            AIFloat3 q;
            if (!dry(AIFloat3(point.x + r * std::cos(a), 0.f, point.z + r * std::sin(a)), q)) continue;
            const float sq = q.SqDistance2D(here);
            if (bestSq < 0.f || sq < bestSq) { best = q; bestSq = sq; }
        }
        if (bestSq >= 0.f) { point = best; return true; }
    }
    // A slot deep in open sea: the first dry ground walking from it toward the hull. Never toward base: that
    // walk ends on the home shore (the backline), not at the fight.
    const float dist = std::sqrt(point.SqDistance2D(here));
    const int steps = std::clamp(int(dist / 64.f) + 1, 1, 128);
    for (int k = 1; k <= steps; ++k) {
        const float f = float(k) / float(steps);
        AIFloat3 q;
        if (dry(AIFloat3(point.x + (here.x - point.x) * f, 0.f, point.z + (here.z - point.z) * f), q)) { point = q; return true; }
    }
    return false;
}

// The height-aware distance from `target` at which `unit`'s longest ground
// weapon still reaches, standing along `dir` (target -> squad). O(weapons x 3).
float CBattleSquads::StandoffFor(CCircuitUnit* unit, const AIFloat3& target, ranged::Point dir, float fraction)
{
    if (unit == nullptr || unit->GetCircuitDef() == nullptr) return 0.f;
    // Owner 2026-12-07 (Juggernaut/Titan "engage_weapon"): the engage weapon (their beam laser) at its
    // own fraction (98%) of its true reach, not the longer rockets at the template's fraction.
    if (const CRangedWorld::Weapon* engage = military->GetRangedWorld()->EngageWeapon(unit->GetCircuitDef(), ai->GetLandCategory())) {
        const float f = unit->GetCircuitDef()->GetEngageFraction();
        const float r = military->GetRangedWorld()->StandoffRange(*engage, target, AIFloat3(dir.x, 0.f, dir.z), f);
        return r > 0.f ? r : engage->range * f * .5f;
    }
    const CRangedWorld::Weapon* best = GroundWeapon(military->GetRangedWorld().get(), ai->GetLandCategory(), unit->GetCircuitDef());
    if (best == nullptr) return unit->GetCircuitDef()->GetMaxRange() * fraction;
    // Height-aware (CRangedWorld::StandoffRange): fraction x the true reach from the stand itself.
    const float r = military->GetRangedWorld()->StandoffRange(*best, target, AIFloat3(dir.x, 0.f, dir.z), fraction);
    return r > 0.f ? r : best->range * fraction * .5f;
}

void CBattleSquads::MoveMembers(Squad& from, Squad& into, int frame)
{
    const BattleSquadTemplate& t = templates[into.tmpl];
    for (Member m : from.members) {
        CCircuitUnit* unit = ai->GetTeamUnit(m.id);
        if (unit == nullptr || unit->IsDead()) continue;
        m.rank = RankOf(t, unit->GetCircuitDef());
        m.sent = NONE_POS;
        into.members.push_back(m);
        squadOf[m.id] = into.id;
        // Owner 2026-12-02: a member still on the merged squad's own route moves to ours. Claim
        // treats any other route as a deliberate owner, so these were dropped as "taken by
        // another route" one update after every merge (headless g1: a whole Legion group lost).
        if (from.route != nullptr && unit->GetTask() == from.route) {
            military->AssignTask(unit, EnsureRoute(into));
            unit->TrySetFireState(CCircuitDef::FireType::OPEN);
        } else {
            Claim(into, unit);
        }
    }
    from.members.clear();
    // The ledgers add up: the merged squad keeps both records.
    const int half = int(t.momentumHalfLife * FRAMES_PER_SEC);
    trade::Decay(from.trades, frame, half); trade::Decay(into.trades, frame, half);
    into.trades.killed += from.trades.killed; into.trades.lost += from.trades.lost;
}

// One merge per squad update: a broken squad joins the nearest squad of its
// template that takes it; two healthy squads out of a fight merge, the larger
// keeps its id (the lower id on a tie). O(S).
bool CBattleSquads::TryMerge(Squad& s, int frame)
{
    const BattleSquadTemplate& t = templates[s.tmpl];
    if (t.mergeRadius <= 0.f || !s.launched) return false;
    const AIFloat3 here = Valid(s.anchor) ? s.anchor : s.rally;
    int armed = 0;
    for (const Member& m : s.members) if (m.rank != Rank::UTILITY) ++armed;
    const bool broken = squad_formation::Broken(armed, t.breakSize);
    const bool fighting = s.order == Order::ATTACK;
    Squad* best = nullptr; float bestDistance = 0.f;
    for (auto& [id, o] : squads) {
        if (id == s.id || o.tmpl != s.tmpl || !o.launched || o.homeward || o.members.empty()) continue;
        const float d = here.SqDistance2D(Valid(o.anchor) ? o.anchor : o.rally);
        const float radius = broken ? t.mergeRadius * 2.f : t.mergeRadius;
        const bool oFighting = o.order == Order::ATTACK;
        if (!squad_formation::CanMerge(int(s.members.size()), int(o.members.size()), d, radius, t.sizeMax,
                broken ? false : fighting, broken ? false : oFighting)) continue;
        // A healthy pair merges into the larger squad only (so each pair merges once).
        if (!broken && (o.members.size() < s.members.size() || (o.members.size() == s.members.size() && o.id > s.id))) continue;
        if (best == nullptr || d < bestDistance) { best = &o; bestDistance = d; }
    }
    if (best == nullptr) return false;
    if (t.log > 0.f) ai->LOG("SQUAD: merge squad=%i into=%i members=%u+%u broken=%i frame=%i",
        s.id, best->id, unsigned(s.members.size()), unsigned(best->members.size()), int(broken), frame);
    MoveMembers(s, *best, frame);
    releases.emplace_back(s.id, "merged");
    return true;
}

void CBattleSquads::Update()
{
    if (squads.empty()) return;
    const int frame = ai->GetLastFrame();
    updating = true;
    for (auto& [id, s] : squads) {
        if (frame < s.nextFrame) continue;
        s.nextFrame = frame + std::max(1, int(templates[s.tmpl].period * FRAMES_PER_SEC));
        Decide(s, frame);
    }
    updating = false;
    // Releases change the squad map: applied once the loop is over.
    std::vector<std::pair<int, std::string>> done;
    done.swap(releases);
    for (const auto& [id, why] : done) Drop(id, why.c_str());
}

void CBattleSquads::Decide(Squad& s, int frame)
{
    const BattleSquadTemplate& t = templates[s.tmpl];
    // Prune members that are gone or no longer ours; claim strays back.
    AIFloat3 centre, gunCentre; int counted = 0, armed = 0, guns = 0;
    float own = 0.f, frontHp = 0.f, frontMax = 0.f, reachMax = 0.f;
    bool hasUtility = false, hasArtillery = false;
    int gunHitFrame = -1;   // owner 2026-12-16 guns_hurt_seconds: the last frame a gun took damage
    float gunLossNow = 0.f, lightGunMax = 0.f;   // owner 2026-12-18 guns_hurt_fraction
    gunSpots.clear();
    // Owner 2026-12-18 join_radius: members still walking in from their factory are not the squad's body yet.
    const bool joinOn = t.joinRadius > 0.f && s.launched && s.defense == 0 && !s.reserve && Valid(s.lastCentre);
    int joiningCount = 0; CCircuitDef* gunDef = nullptr; float gunDefRange = 0.f;
    for (auto it = s.members.begin(); it != s.members.end();) {
        CCircuitUnit* unit = ai->GetTeamUnit(it->id);
        if (unit == nullptr || unit->IsDead()) {
            if (it->gunHp > 0.f) gunLossNow += it->gunHp;   // a light gun lost: its last health counts as damage
            squadOf.erase(it->id); it = s.members.erase(it); continue;
        }
        if (!Claim(s, unit)) {
            if (templates[s.tmpl].log > 0.f) ai->LOG("SQUAD: taken squad=%i unit=%i by another route frame=%i", s.id, it->id, frame);
            squadOf.erase(it->id); it = s.members.erase(it); continue;
        }
        if (s.defense && unit->GetTask()!=s.route) {
            static const bool traceMotion=std::getenv("CIRCUIT_TRACE_DEFENSE")!=nullptr;
            if(traceMotion) ai->LOG("DEFENSE: delegated squad=%i id=%i task=%i frame=%i",s.id,it->id,
                unit->GetTask() ? int(unit->GetTask()->GetType()) : -1,frame);
            ++it; continue;
        }
        // owner 2026-12-16 fire_state_seconds (0: once per member; Salt Reef: ~58 fire-state orders per gun in 10 min)
        if (t.fireStateSeconds > 0.f ? frame - it->fireFrame >= int(t.fireStateSeconds * FRAMES_PER_SEC) : it->fireFrame < 0) {
            unit->TrySetFireState(CCircuitDef::FireType::OPEN); it->fireFrame = frame;
        }
        it->joining = joinOn && unit->GetPos(frame).SqDistance2D(s.lastCentre) > t.joinRadius * t.joinRadius;
        if (it->joining) { ++joiningCount; ++it; continue; }
        centre += unit->GetPos(frame); ++counted;
        if (it->rank != Rank::ARTILLERY) {
            const float maxHp = unit->GetCircuitDef()->GetHealth();
            frontMax += maxHp; frontHp += maxHp * std::clamp(unit->GetHealthPercent(), 0.f, 1.f);
        }
        if (it->rank == Rank::UTILITY) hasUtility = true;
        else {
            ++armed;
            reachMax = std::max(reachMax, unit->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND));
            own += unit->GetCircuitDef()->GetCostM() * std::clamp(unit->GetHealthPercent(), 0.f, 1.f);
            if (it->rank == Rank::ARTILLERY) {
                hasArtillery = true; gunCentre += unit->GetPos(frame); ++guns;
                const float r = unit->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND);
                if (gunDef == nullptr || r > gunDefRange) { gunDef = unit->GetCircuitDef(); gunDefRange = r; }
                // owner 2026-12-16: tanky artillery (Daedalus, Myrmidon: max health >= guns_hurt_tanky_health) never pulls back
                if (t.gunsHurtTankyHealth <= 0.f || unit->GetCircuitDef()->GetHealth() < t.gunsHurtTankyHealth) {
                    gunHitFrame = std::max(gunHitFrame, unit->GetDamagedFrame());
                    const float gunMax = unit->GetCircuitDef()->GetHealth();
                    const float hp = gunMax * std::clamp(unit->GetHealthPercent(), 0.f, 1.f);
                    if (it->gunHp >= 0.f && hp < it->gunHp) gunLossNow += it->gunHp - hp;
                    it->gunHp = hp; lightGunMax += gunMax;
                }
                if (t.mobileReachMargin >= 0.f) gunSpots.push_back(unit->GetPos(frame));   // owner 2026-12-06: who can fire on the guns
            }
        }
        ++it;
    }
    if (counted == 0 && joiningCount > 0) {
        // Owner 2026-12-18 join_radius: nobody stands near the last centre: every member is the body again.
        for (Member& m : s.members) m.joining = false;
        s.lastCentre = NONE_POS;
        return;
    }
    if (counted == 0) {
        // A held squad waits for its first member; a launched one is gone.
        if (s.launched) releases.emplace_back(s.id, "destroyed");
        return;
    }
    centre *= 1.f / float(counted);
    gunCentre = guns > 0 ? gunCentre * (1.f / float(guns)) : centre;
    s.reachMax = reachMax;   // owner 2026-12-16 max_detour: a target in reach is fought wherever the road goes
    s.gunDef = gunDef; s.gunCentre = guns > 0 ? gunCentre : NONE_POS;   // owner 2026-12-18 shelled_by_guns
    if (t.joinRadius > 0.f) s.lastCentre = centre;   // owner 2026-12-18 join_radius
    if (s.defense != 0) { DecideDefense(s, t, centre, frame); return; }
    // Owner 2026-12-06: a lane reserve holds behind the front porc (ReserveSquads.cpp), never merges or walks home.
    if (s.reserve) { DecideReserve(s, t, centre, own, hasUtility, hasArtillery, frame); return; }
    s.rows = squad_formation::Stack(hasUtility, hasArtillery, t.utilityAhead, t.screenAhead);
    // Owner 2026-12-03: heavy attack on the front -> it collapses onto the guns (Place). O(1).
    if (s.frontFrame >= 0 && frame > s.frontFrame && frontMax > 0.f) {
        const float seconds = float(frame - s.frontFrame) / FRAMES_PER_SEC;
        const float lost = std::max(0.f, s.frontHp - frontHp) + s.frontDeaths;
        s.lossRate = .6f * s.lossRate + .4f * (lost / frontMax / seconds);
        if (s.launched && hasArtillery && t.collapseRate > 0.f && s.lossRate >= t.collapseRate) {
            if (frame >= s.collapseUntil && t.log > 0.f)
                ai->LOG("SQUAD: collapse squad=%i label=%s loss=%.3f/s front=%.0f/%.0f frame=%i",
                    s.id, s.label.c_str(), s.lossRate, frontHp, frontMax, frame);
            s.collapseUntil = frame + int(t.collapseSeconds * FRAMES_PER_SEC);
        }
    }
    s.frontHp = frontHp; s.frontDeaths = 0.f; s.frontFrame = frame;

    // Held at the rally until script launches it (the gather deadline).
    if (!s.launched) {
        s.order = Order::HOLD;
        s.anchor = s.rally;
        Place(s, t, nullptr, 0.f, frame);
        return;
    }
    // Owner 2026-12-05: an escort squad goes where its escorted units go (DecideEscort).
    if (s.escort) { DecideEscort(s, t, centre, frame); return; }
    if (TryMerge(s, frame)) return;
    const AIFloat3& base = ai->GetSetupManager()->GetBasePos();
    if (!s.homeward && squad_formation::Broken(armed, t.breakSize)) {
        s.homeward = true;
        if (t.log > 0.f) ai->LOG("SQUAD: broken squad=%i armed=%i walks home frame=%i", s.id, armed, frame);
    }
    if (s.homeward && centre.SqDistance2D(base) < t.homeRadius * t.homeRadius) {
        releases.emplace_back(s.id, "home");
        return;
    }

    // The enemy near: armed ground contacts within threat_radius (metal x
    // health, structures weighted by static_weight), the target the nearest
    // armed one within engage_radius, else the nearest structure there.
    auto world = military->GetRangedWorld();
    world->Refresh();  // idempotent per frame
    // Owner 2026-12-06: seek_radius searches around the guns; the query covers it from the centre.
    const bool seeking = t.seekRadius > 0.f && hasArtillery && !s.dive && !s.homeward;
    const float query = std::max({t.threatRadius, t.engageRadius,
        seeking ? t.seekRadius + std::sqrt(centre.SqDistance2D(gunCentre)) : 0.f});
    world->Nearby(centre, query, nearby);
    const auto& contacts = world->Contacts();
    float hostile = 0.f, nearestArmed = 0.f, nearestOther = 0.f;
    int armedTarget = -1, otherTarget = -1;
    // Owner 2026-12-06 (seek_radius): the nearest armed / unarmed-structure contact to the guns.
    int seekArmed = -1, seekOther = -1; float seekArmedD = 0.f, seekOtherD = 0.f;
    // Owner 2026-12-06 (headless A/B, Carrot Mountains: a seeking squad chased targets 5,000 elmos into
    // the enemy base past a 22-unit enemy squad that could not reach the guns yet, and died): the
    // seek area's pressure = every armed mobile within seek_radius of the guns plus the structures that
    // reach them. While it is at least overwhelm_ratio x our value the squad does not seek (no seek,
    // ghost or remembered aim; contacts within engage_radius still apply).
    float pressure = 0.f;
    // Owner 2026-12-09 sea rule: a land-bound squad neither targets nor counts contacts standing in the sea.
    const bool landBound = t.seaDepth > 0.f && LandBound(s);
    // Owner 2026-12-16 circuitous routes (max_detour; Rock Jungle AI 13): a contact reached only by a long land
    // bypass is no aim (it still counts as a threat while it reaches the guns). One field per squad, rebuilt
    // after detour_refresh elmos; each test O(M), only for contacts that would be picked.
    const bool detourOn = t.maxDetour > 0.f && !s.homeward && EnsureLandField(s, t, centre, frame);
    int detourSkipped = 0, detourExample = -1; float detourRoute = 0.f, detourStraight = 0.f;
    AIFloat3 detourAt;
    const auto roundabout = [&](int id, const AIFloat3& p) {
        if (!detourOn) return false;
        float route = 0.f, straight = 0.f;
        if (!Circuitous(s, t, p, &route, &straight)) return false;
        if (detourSkipped++ == 0) { detourExample = id; detourRoute = route; detourStraight = straight; detourAt = p; }
        return true;
    };
    // Owner 2026-12-16 engage_reach (Tartar Steppe AI 8: with engage_radius 2,800 the t3 rush "attacked" contacts
    // twice the Myrmidons' reach away and stood for minutes): with artillery, only contacts within the guns' longest
    // ground reach x range_fraction + engage_reach of the guns are targets; beyond it the squad advances. O(M).
    float engageLimit = t.engageRadius;
    bool engageFromGuns = false;
    if (t.engageReach >= 0.f && hasArtillery) {
        float gunReach = 0.f;
        for (const Member& m : s.members) {
            if (m.rank != Rank::ARTILLERY) continue;
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit != nullptr) gunReach = std::max(gunReach, unit->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND));
        }
        if (gunReach > 0.f) {
            engageLimit = std::min(t.engageRadius, gunReach * t.rangeFraction + t.engageReach);
            engageFromGuns = true;
        }
    }
    const float engage2 = engageLimit * engageLimit;
    for (int i : nearby) {
        const auto& c = contacts[i];
        if (c.def == nullptr || c.def->IsAbleToFly() || c.pos.y < -20.f
            || !GroundReachable(s, c.pos) || (landBound && InSea(c.pos, t.seaDepth))) continue;
        const float d = c.pos.SqDistance2D(centre);
        // -1 unknown, 0 direct, 1 circuitous: asked only for a contact that would be picked.
        int detourState = -1;
        const auto detoured = [&]() {
            if (detourState < 0) detourState = roundabout(c.id, c.pos) ? 1 : 0;
            return detourState == 1;
        };
        const float eng = engageFromGuns ? c.pos.SqDistance2D(gunCentre) : d;   // engage_reach: measured from the guns
        // Owner 2026-12-05: with static_reach_margin, a structure counts only while it reaches the guns.
        // Owner 2026-12-06 (true_reach, "do not count an enemy unit as a threat unless their guns are within that
        // unit's range exactly"): its height-aware reach to each gun where it stands, + margin (0 in the template).
        bool reaches = c.mobile || t.staticReachMargin < 0.f;
        if (!reaches && t.trueReach > 0.f && !gunSpots.empty()) {
            for (const AIFloat3& g : gunSpots) {
                const float r = TrueReach(c.def, c.pos, g, true) + t.staticReachMargin;
                if (r > 0.f && c.pos.SqDistance2D(g) <= r * r) { reaches = true; break; }
            }
        } else if (!reaches) {
            reaches = c.pos.SqDistance2D(gunCentre) <= (c.groundRange + t.staticReachMargin) * (c.groundRange + t.staticReachMargin);
        }
        // Owner 2026-12-06: porc still in its 20 s build grace cannot fire yet (a target, not a threat).
        if (reaches && !c.mobile && t.staticReachMargin >= 0.f) {
            const CEnemyInfo* e = ai->GetEnemyInfo(c.id);
            if (e != nullptr && e->IsBeingBuilt()) reaches = false;
        }
        // Owner 2026-12-06 (mobile_reach_margin): a mobile counts only while a gun stands in its reach + margin.
        if (reaches && c.mobile && c.armed && !gunSpots.empty()) {
            reaches = false;
            for (const AIFloat3& g : gunSpots) {
                const float r = (t.trueReach > 0.f ? TrueReach(c.def, c.pos, g, true) : c.groundRange) + t.mobileReachMargin;
                if (r > 0.f && c.pos.SqDistance2D(g) <= r * r) { reaches = true; break; }
            }
        }
        if (seeking) {
            const float g = c.pos.SqDistance2D(gunCentre);
            if (c.armed && g <= t.seekRadius * t.seekRadius && (c.mobile || reaches)) {
                const float health = c.def->GetHealth() > 0.f ? std::clamp(c.health / c.def->GetHealth(), 0.f, 1.f) : 1.f;
                pressure += c.cost * health * (c.mobile ? 1.f : t.staticWeight);
            }
            if (g <= t.seekRadius * t.seekRadius) {
                if (c.armed) { if ((seekArmed < 0 || g < seekArmedD) && !detoured()) { seekArmed = i; seekArmedD = g; } }
                else if (!c.mobile) { if ((seekOther < 0 || g < seekOtherD) && !detoured()) { seekOther = i; seekOtherD = g; } }
            }
        }
        if (c.armed && (d <= t.threatRadius * t.threatRadius || (seeking && t.mobileReachMargin >= 0.f)) && reaches) {
            const float health = c.def->GetHealth() > 0.f ? std::clamp(c.health / c.def->GetHealth(), 0.f, 1.f) : 1.f;
            hostile += c.cost * health * (c.mobile ? 1.f : t.staticWeight);
        }
        if (eng > engage2) continue;
        if (c.armed) { if ((armedTarget < 0 || d < nearestArmed) && !detoured()) { armedTarget = i; nearestArmed = d; } }
        else if (!c.mobile) { if ((otherTarget < 0 || d < nearestOther) && !detoured()) { otherTarget = i; nearestOther = d; } }
    }
    // A diving squad goes for the economy first and fights armed units only on its way.
    int targetIndex = s.dive ? otherTarget : (armedTarget >= 0 ? armedTarget : otherTarget);
    // Owner 2026-12-04 (Bismuth): an unguarded structure that outranges our guns is attacked.
    // Guns = the artillery rank's longest ground range, Sharpshooter/Starlight excepted (they keep
    // their own rules); nearest such structure within engage_radius. O(M + nearby + ghosts).
    int assaultIndex = -1;
    if (t.outrangeAssaultRatio > 0.f && !s.homeward && !s.dive) {
        float guns = 0.f; CCircuitDef* gunDef = nullptr;
        for (const Member& m : s.members) {
            if (m.rank != Rank::ARTILLERY) continue;
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit == nullptr || !unit->GetCircuitDef()->GetRangedPolicy().outrangeAssault) continue;
            const float r = unit->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND);
            if (r > guns) { guns = r; gunDef = unit->GetCircuitDef(); }
        }
        float nearestPorc = 0.f;
        if (guns > 0.f) for (int i : nearby) {
            const auto& c = contacts[i];
            // Map-wide specials (Juno, reach 32000) are not porc to walk into.
            if (c.def == nullptr || c.mobile || c.ghost || !c.armed || c.def->IsAbleToFly() || c.groundRange > MAX_ASSAULT_REACH) continue;
            if (landBound && InSea(c.pos, t.seaDepth)) continue;   // owner 2026-12-09 sea rule
            if (roundabout(c.id, c.pos)) continue;   // owner 2026-12-16 max_detour
            // owner 2026-12-06 true_reach: it outranges us when its reach beats range_fraction of our true reach to it
            const float ours = (t.trueReach > 0.f && gunDef != nullptr) ? TrueReach(gunDef, gunCentre, c.pos) : guns;
            if (c.groundRange < ours * t.rangeFraction) continue;
            const float d = c.pos.SqDistance2D(centre);
            if (d > t.engageRadius * t.engageRadius || (assaultIndex >= 0 && d >= nearestPorc)) continue;
            assaultIndex = i; nearestPorc = d;
        }
        if (assaultIndex >= 0) {
            const auto& c = contacts[assaultIndex];
            const float guard = world->GuardMetal(c.id, c.pos, t.outrangeAssaultRadius);
            const float limit = own * t.outrangeAssaultRatio * (s.assaultPorc == c.id ? 1.25f : 1.f);
            if (guard < limit) {
                if (s.assaultPorc != c.id && t.log > 0.f)
                    ai->LOG("SQUAD: outrange assault squad=%i label=%s porc=%i (%s) reach=%.0f guns=%.0f guard=%.0f own=%.0f frame=%i",
                        s.id, s.label.c_str(), c.id, c.def->GetDef()->GetName(), c.groundRange, guns, guard, own, frame);
                if (s.assaultPorc != c.id) s.assaultSince = frame;
                s.assaultPorc = c.id;
                targetIndex = assaultIndex;
                hostile = guard;
            } else assaultIndex = -1;
        }
        // Hold a started assault at least ASSAULT_HOLD frames while its structure is still seen and not
        // heavily guarded (1.5 x), so a squad does not turn back after a step (cand runs flapped 1-5 s).
        if (assaultIndex < 0 && s.assaultPorc >= 0 && frame - s.assaultSince < ASSAULT_HOLD) {
            for (int i : nearby) {
                const auto& c = contacts[i];
                if (c.id != s.assaultPorc || c.ghost) continue;
                if (world->GuardMetal(c.id, c.pos, t.outrangeAssaultRadius) < own * t.outrangeAssaultRatio * 1.5f) {
                    assaultIndex = i; targetIndex = i;
                }
                break;
            }
        }
    }
    if (assaultIndex < 0 && s.assaultPorc >= 0) {
        if (t.log > 0.f) ai->LOG("SQUAD: outrange assault end squad=%i porc=%i after=%.0fs frame=%i", s.id, s.assaultPorc,
            float(frame - s.assaultSince) / FRAMES_PER_SEC, frame);
        s.assaultPorc = -1; s.assaultSince = -1;
    }
    // Owner 2026-12-06: the aim is a place: the contact picked above, the seek pick around the guns
    // (seek_radius, a ghost structure with ghost_target_seconds) or the remembered target
    // (target_memory_seconds). aimReach: an armed structure's ground reach (the screen holds outside it).
    bool aim = targetIndex >= 0;
    AIFloat3 aimPos = aim ? contacts[targetIndex].pos : NONE_POS;
    int aimId = aim ? contacts[targetIndex].id : -1;
    float aimReach = (aim && targetIndex != assaultIndex && !contacts[targetIndex].mobile && contacts[targetIndex].armed)
        ? contacts[targetIndex].groundRange : 0.f;
    const char* aimFrom = aim ? "contact" : "none";
    const bool pressed = seeking && t.overwhelmRatio > 0.f && pressure > 0.f && pressure >= own * t.overwhelmRatio;
    if (seeking && assaultIndex < 0 && !pressed) {
        const int pick = seekArmed >= 0 ? seekArmed : seekOther;
        // A ghost armed structure nearer than any seen armed contact. O(G) for G ghosts of this side,
        // plus O(A) per ghost in range for the A ghosts this squad aimed at (a handful).
        const CRangedWorld::Contact* ghost = nullptr; float ghostD = 0.f;
        if (t.ghostTargetSeconds > 0.f) {
            const int window = int(t.ghostTargetSeconds * FRAMES_PER_SEC), ignore = int(t.ghostIgnoreSeconds * FRAMES_PER_SEC);
            s.ghostAims.erase(std::remove_if(s.ghostAims.begin(), s.ghostAims.end(), [&](const Squad::GhostAim& a) {
                return a.until >= 0 ? frame > a.until : frame - a.since > window + ignore; }), s.ghostAims.end());
            for (const auto& g : world->Ghosts()) {
                if (g.def == nullptr || !g.armed || g.mobile || g.def->IsAbleToFly()) continue;
                if (landBound && InSea(g.pos, t.seaDepth)) continue;   // owner 2026-12-09 sea rule
                const float d = g.pos.SqDistance2D(gunCentre);
                if (d > t.seekRadius * t.seekRadius || (seekArmed >= 0 && d >= seekArmedD) || (ghost != nullptr && d >= ghostD)) continue;
                if (roundabout(g.id, g.pos)) continue;   // owner 2026-12-16 max_detour
                auto a = std::find_if(s.ghostAims.begin(), s.ghostAims.end(), [&](const Squad::GhostAim& x) { return x.id == g.id; });
                if (a != s.ghostAims.end()) {
                    if (a->until >= 0) continue;   // left for ghost_ignore_seconds
                    if (frame - a->since > window) {
                        a->until = frame + ignore;
                        if (t.log > 0.f) ai->LOG("SQUAD: ghost aim over squad=%i label=%s ghost=%i (%s) after=%is frame=%i",
                            s.id, s.label.c_str(), g.id, g.def->GetDef()->GetName(), (frame - a->since) / FRAMES_PER_SEC, frame);
                        continue;
                    }
                }
                ghost = &g; ghostD = d;
            }
        }
        if (ghost != nullptr) {
            aim = true; aimPos = ghost->pos; aimId = ghost->id; aimReach = ghost->groundRange; aimFrom = "ghost";
            if (std::none_of(s.ghostAims.begin(), s.ghostAims.end(), [&](const Squad::GhostAim& x) { return x.id == ghost->id; }))
                s.ghostAims.push_back({ghost->id, frame, -1});
        } else if (pick >= 0) {
            const auto& c = contacts[pick];
            aim = true; aimPos = c.pos; aimId = c.id; aimReach = (!c.mobile && c.armed) ? c.groundRange : 0.f; aimFrom = "seek";
        }
    }
    // Owner 2026-12-16 (aim_lock_seconds; Salt Reef AI 14: the aim was re-picked every second, so the formation
    // turned in place for 10 minutes): a seen or radar contact we aimed at stays the aim for aim_lock_seconds
    // while it is still within the search area of the guns. An outrange assault wins; a shelled charge (below)
    // overrides it anyway. O(nearby) per decision.
    if (t.aimLockSeconds > 0.f && assaultIndex < 0 && !s.dive && !s.homeward) {
        const int lockFrames = int(t.aimLockSeconds * FRAMES_PER_SEC);
        // owner 2026-12-16 engage_reach: a locked aim holds only within the guns' engage reach
        const float area = engageFromGuns ? engageLimit : std::max(t.seekRadius, t.engageRadius);
        const CRangedWorld::Contact* locked = nullptr;
        if (s.lockId >= 0 && frame - s.lockFrame < lockFrames) {
            for (int i : nearby) {
                const auto& c = contacts[i];
                if (c.id != s.lockId || c.ghost || c.def == nullptr) continue;
                if (c.pos.SqDistance2D(gunCentre) <= area * area && !roundabout(c.id, c.pos)) locked = &c;
                break;
            }
        }
        if (locked != nullptr) {
            if (aimId != locked->id) {
                aim = true; aimPos = locked->pos; aimId = locked->id;
                aimReach = (!locked->mobile && locked->armed) ? locked->groundRange : 0.f; aimFrom = "lock";
            } else {
                aimPos = locked->pos;
            }
        } else if (aim && aimId >= 0 && std::strcmp(aimFrom, "ghost") != 0) {
            s.lockId = aimId; s.lockFrame = frame;
        } else {
            s.lockId = -1;
        }
    }
    // Owner 2026-12-18 shelled_by_guns: a seen shooter inside the guns' reach that hit a member is the aim for
    // shelled_window seconds after its last hit while it stays seen within the search area (not during an outrange
    // assault or a dive); the guns fire on it from range_fraction of their reach. O(nearby).
    if (t.shelledByGuns > 0.f && s.hitBackId >= 0) {
        if (frame - s.hitBackFrame > int(t.shelledWindow * FRAMES_PER_SEC)) s.hitBackId = -1;
        else if (assaultIndex < 0 && !s.dive && !s.homeward) {
            const float area = std::max(t.seekRadius, t.engageRadius);
            for (int i : nearby) {
                const auto& c = contacts[i];
                if (c.id != s.hitBackId) continue;
                if (!c.ghost && c.def != nullptr && c.pos.SqDistance2D(gunCentre) <= area * area
                    && GroundReachable(s, c.pos) && !(landBound && InSea(c.pos, t.seaDepth)) && !roundabout(c.id, c.pos)) {
                    if (aimId != c.id && t.log > 0.f && frame >= s.hitBackLog) {
                        s.hitBackLog = frame + 10 * FRAMES_PER_SEC;
                        ai->LOG("SQUAD: hit back squad=%i team=%i label=%s shooter=%i (%s) at=%.0f,%.0f was=%i (%s) frame=%i",
                            s.id, ai->GetTeamId(), s.label.c_str(), c.id, c.def->GetDef()->GetName(), c.pos.x, c.pos.z, aimId, aimFrom, frame);
                    }
                    aim = true; aimPos = c.pos; aimId = c.id; aimFrom = "hitback";
                    aimReach = (!c.mobile && c.armed) ? c.groundRange : 0.f;
                    if (t.aimLockSeconds > 0.f) { s.lockId = c.id; s.lockFrame = frame; }
                }
                break;
            }
        }
    }
    if (aim) {
        s.memPos = aimPos; s.memReach = aimReach; s.memId = aimId; s.memFrame = frame;
    } else if (t.targetMemorySeconds > 0.f && Valid(s.memPos) && !s.homeward && !s.dive && !pressed
            && frame - s.memFrame <= int(t.targetMemorySeconds * FRAMES_PER_SEC) && ai->GetEnemyInfo(s.memId) != nullptr
            && !roundabout(s.memId, s.memPos)) {
        aim = true; aimPos = s.memPos; aimReach = s.memReach; aimId = s.memId; aimFrom = "memory";
    } else {
        s.memPos = NONE_POS; s.memId = -1;
    }
    s.target = aimId;
    if (detourSkipped > 0 && t.log > 0.f && frame >= s.detourLog) {
        s.detourLog = frame + 30 * FRAMES_PER_SEC;
        ai->LOG("SQUAD: circuitous aims skipped squad=%i label=%s n=%i first=%i at=%.0f,%.0f route=%.0f straight=%.0f cls=%i aim=%s frame=%i",
            s.id, s.label.c_str(), detourSkipped, detourExample, detourAt.x, detourAt.z, detourRoute, detourStraight,
            s.landCls, aimFrom, frame);
    }
    s.own = own; s.hostile = hostile;
    // Owner 2026-12-16 hunt: a squad with no lane marches on the nearest valid enemy (GoalOf), held.
    Hunt(s, t, gunCentre, engageLimit, frame);

    // Momentum and the order.
    const int half = int(t.momentumHalfLife * FRAMES_PER_SEC);
    trade::Decay(s.trades, frame, half);
    // Owner 2026-12-08 (Swirly Rock, AI 8: the t3 rush's 5 Myrmidons lost their screen at 30:00, fell back on
    // momentum and walked the backline for 14+ min with nothing in sight: both ledger sums halve together, so
    // m stayed near -0.6 for ~6 half-lives). A momentum fall-back is over once the squad has stood within
    // home_radius of base, with no hostile near, for withdraw_hold_seconds: the ledger is forgiven and the
    // squad advances again as one group. O(1).
    const bool homeHeal = s.order == Order::WITHDRAW && !s.homeward && hostile <= 0.f
        && trade::FallsBack(trade::Momentum(s.trades, t.momentumPrior), t.momentumFallBack)
        && centre.SqDistance2D(base) < t.homeRadius * t.homeRadius;
    if (!homeHeal) {
        s.homeSince = -1;
    } else if (s.homeSince < 0) {
        s.homeSince = frame;
    } else if (frame - s.homeSince >= int(t.withdrawHoldSeconds * FRAMES_PER_SEC)) {
        if (t.log > 0.f) ai->LOG("SQUAD: fall-back over squad=%i team=%i label=%s home %is, ledger killed=%.0f lost=%.0f forgiven frame=%i",
            s.id, ai->GetTeamId(), s.label.c_str(), (frame - s.homeSince) / FRAMES_PER_SEC, s.trades.killed, s.trades.lost, frame);
        s.trades.killed = 0.f; s.trades.lost = 0.f;
        s.homeSince = -1;
    }
    s.momentum = trade::Momentum(s.trades, t.momentumPrior);
    const float entryScale = trade::EntryScale(s.momentum, t.momentumPress, t.momentumCaution);
    const bool fallBack = trade::FallsBack(s.momentum, t.momentumFallBack);
    squad_formation::Balance balance{own, hostile, hostile > 0.f};
    // Owner 2026-12-05: an artillery squad with overwhelm_ratio bombards whatever is in reach and
    // withdraws only from an overwhelming force (squad_formation::Overwhelm); no momentum fall-back.
    const bool overwhelmMode = t.overwhelmRatio > 0.f && hasArtillery;
    Order wanted = overwhelmMode ? squad_formation::Overwhelm(own, hostile, aim, t.overwhelmRatio)
        : squad_formation::Decide(balance, s.order, t.advantageEnter, t.advantageExit, entryScale, fallBack);
    if (wanted == Order::ADVANCE && aim) wanted = Order::ATTACK;  // an unarmed structure in reach
    // A dive walks through: it attacks economy in reach and otherwise advances, whatever the balance.
    if (s.dive && !s.homeward) wanted = aim ? Order::ATTACK : Order::ADVANCE;
    // Owner 2026-12-05: a bounded withdrawal leg is over once the guns reach its end (or the hold runs out).
    const bool bounded = t.withdrawMax > 0.f && !s.homeward;
    const int holdFrames = int(t.withdrawHoldSeconds * FRAMES_PER_SEC);
    bool legDone = false;
    if (bounded && s.order == Order::WITHDRAW) {
        // no leg on record (a withdrawal begun before this lever applied): treated as finished, so it re-decides
        const AIFloat3 end = Valid(s.legEnd) ? s.legEnd
            : AIFloat3(s.legFrom.x + s.legDir.x * s.legDist, 0.f, s.legFrom.z + s.legDir.z * s.legDist);
        legDone = !Valid(s.legFrom) || gunCentre.SqDistance2D(end) < 96.f * 96.f || frame - s.orderFrame >= holdFrames;
    }
    if (!s.homeward && s.order != Order::NONE) {
        // overwhelm mode: back in once the ratio clears 1 / overwhelm_ratio (x reenter_factor without legs:
        // a bounded leg is the hysteresis, and the guns go straight back into range after it)
        const squad_formation::Hysteresis h{int(t.withdrawConfirm), holdFrames, bounded ? 1.f : t.reenterFactor};
        const float ratio = hostile > 0.f ? own / hostile : 1e6f;
        const int held = !bounded || s.order != Order::WITHDRAW ? frame - s.orderFrame : (legDone ? holdFrames : 0);
        wanted = overwhelmMode
            ? squad_formation::Settle(s.order, wanted, held, ratio, 1.f / t.overwhelmRatio, 1.f, h, s.withdrawStreak)
            : squad_formation::Settle(s.order, wanted, held, ratio, t.advantageEnter, entryScale, h, s.withdrawStreak);
    }
    if (s.homeward) wanted = Order::WITHDRAW;
    // Owner 2026-12-18: "if all lighter guns lose about 5% of their combined health within 3 seconds it's ok to
    // pull back, but only a short distance": the light guns' losses over the window against their combined max.
    const int hurtWindow = int(t.gunsHurtSeconds * FRAMES_PER_SEC);
    if (gunLossNow > 0.f) s.gunLoss.emplace_back(frame, gunLossNow);
    while (!s.gunLoss.empty() && frame - s.gunLoss.front().first > hurtWindow) s.gunLoss.erase(s.gunLoss.begin());
    float gunLossWindow = 0.f;
    for (const auto& l : s.gunLoss) gunLossWindow += l.second;
    const bool gunsHurt = t.gunsHurtSeconds > 0.f && (t.gunsHurtFraction > 0.f
        ? lightGunMax > 0.f && gunLossWindow >= t.gunsHurtFraction * lightGunMax
        : gunHitFrame >= 0 && frame - gunHitFrame <= hurtWindow);
    if (gunsHurt && t.log > 0.f && t.gunsHurtFraction > 0.f && (s.order != Order::WITHDRAW))
        ai->LOG("SQUAD: guns hurt squad=%i label=%s lost=%.0f of %.0f in %.0f s frame=%i", s.id, s.label.c_str(),
            gunLossWindow, lightGunMax, t.gunsHurtSeconds, frame);
    if (assaultIndex >= 0) wanted = Order::ATTACK;   // owner 2026-12-04: outrange assault, whatever the balance
    // Owner 2026-12-14 (Rock Jungle AI 14 Artillery Screen: withdrew to a home anchor still inside Sheldon reach and
    // stood there for minutes): shelled by shooters beyond our reach, never sit in it. Charge the nearest shooter
    // while the metal round it is below shelled_charge_ratio x ours, else stand outside every shooter's shown reach.
    // A charge or pull stands shelled_step_seconds before it is re-decided. O(H + guard query).
    {
        int shooter = -1; AIFloat3 shooterPos; float shellReach = 0.f;
        const bool shelled = !s.homeward && !s.dive
            && ShelledFor(s, t, t.shelledSeconds, centre, frame, shooter, shooterPos, shellReach);
        const bool hold = s.shellMode != 0 && frame - s.shellFrame < int(t.shelledStepSeconds * FRAMES_PER_SEC);
        if (!hold) {
            int mode = 0; int chargeId = -1; float guard = 0.f;
            if (shelled) {
                guard = std::numeric_limits<float>::max();
                const CRangedWorld::Contact* c = nullptr;
                if (shooter >= 0) for (int i : nearby) if (contacts[i].id == shooter) { c = &contacts[i]; break; }
                if (c != nullptr && !c->ghost && GroundReachable(s, c->pos) && !roundabout(c->id, c->pos)) {
                    guard = world->GuardMetal(c->id, c->pos, t.outrangeAssaultRadius) + c->cost;
                    shooterPos = c->pos;
                } else if (Valid(shooterPos) && GroundReachable(s, shooterPos) && !roundabout(shooter, shooterPos)) {
                    // An unseen shooter: the armed enemy metal we know of round where it fired from.
                    guard = 0.f;
                    for (int i : nearby) {
                        const auto& k = contacts[i];
                        if (k.armed && !k.ghost && k.def != nullptr && !k.def->IsAbleToFly()
                            && k.pos.SqDistance2D(shooterPos) < t.outrangeAssaultRadius * t.outrangeAssaultRadius) guard += k.cost;
                    }
                }
                if (own > 0.f && guard < own * t.shelledChargeRatio) { mode = 1; chargeId = shooter; }
                else { mode = 2; }
            }
            if (mode == 2 && t.noRetreat > 0.f && (!gunsHurt || t.gunsHurtLeg > 0.f)) mode = 0;   // 12-18: short step only   // owner 2026-12-16: pull out of shelling only while a gun is hit
            if (mode == 2) {
                const AIFloat3 out = OutOfShelling(s, t, centre);
                if (Valid(out)) s.shellAnchor = out; else mode = 0;
            }
            if (mode != s.shellMode || (mode == 1 && chargeId != s.shellTarget)) {
                if (t.log > 0.f) ai->LOG("SQUAD: shelled squad=%i team=%i label=%s %s shooter=%i at=%.0f,%.0f reach=%.0f guard=%.0f own=%.0f shells=%u for=%is frame=%i",
                    s.id, ai->GetTeamId(), s.label.c_str(), mode == 1 ? "charge" : mode == 2 ? "pull" : "over", shooter,
                    shooterPos.x, shooterPos.z, shellReach, guard < 1e30f ? guard : -1.f, own, unsigned(s.shells.size()),
                    s.shelledSince >= 0 ? (frame - s.shelledSince) / FRAMES_PER_SEC : 0, frame);
            }
            if (mode != s.shellMode || mode == 0) s.shellFrame = frame;
            s.shellMode = mode; s.shellTarget = mode == 1 ? chargeId : -1;
            if (mode == 1) s.shellAnchor = shooterPos;
        } else if (s.shellMode == 1) {
            // Follow the charged shooter while it is seen.
            for (int i : nearby) if (contacts[i].id == s.shellTarget && !contacts[i].ghost) { s.shellAnchor = contacts[i].pos; break; }
        }
        if (s.shellMode == 1 && Valid(s.shellAnchor)) {
            wanted = Order::ATTACK;
            aim = true; aimPos = s.shellAnchor; aimId = s.shellTarget; aimReach = 0.f; aimFrom = "shelled";
            s.target = aimId;
        } else if (s.shellMode == 2 && Valid(s.shellAnchor)) {
            wanted = Order::WITHDRAW;
        }
    }
    // Owner 2026-12-16 later: "Do not retreat artillery battlegroups no matter what forces are found opposing it."
    // Owner 2026-12-16 later still: "if artillery is currently taking damage, that is a valid reason to retreat. Just
    // the outnumbered and most of squad destroyed is not": with guns_hurt_seconds, a gun hit within that window
    // starts a bounded withdrawal leg (withdraw_min..withdraw_max), walked to its end; else no withdraw at all.
    if (t.noRetreat > 0.f && !s.homeward && s.shellMode != 2) {
        const bool walking = bounded && s.order == Order::WITHDRAW && !legDone;
        if (gunsHurt || walking) wanted = Order::WITHDRAW;
        else if (wanted == Order::WITHDRAW) wanted = aim ? Order::ATTACK : Order::ADVANCE;
    }
    bool newLeg = bounded && legDone && s.order == Order::WITHDRAW && wanted == Order::WITHDRAW;  // still outmatched: another leg
    if (s.shellMode == 2) newLeg = false;
    if (s.order == Order::NONE || battle_group::Replace(s.order, wanted, frame - s.orderFrame, int(t.orderMinSeconds * FRAMES_PER_SEC))) {
        if (wanted != s.order) {
            if (wanted == Order::WITHDRAW && bounded) newLeg = true;
            if (t.log > 0.f) ai->LOG("SQUAD: order squad=%i label=%s %s->%s own=%.0f hostile=%.0f momentum=%.2f armed=%i members=%u target=%i aim=%s frame=%i",
                s.id, s.label.c_str(), battle_group::Name(s.order), battle_group::Name(wanted), own, hostile, s.momentum, armed,
                unsigned(s.members.size()), s.target, aimFrom, frame);
            s.order = wanted; s.orderFrame = frame;
        }
    }
    if (s.order != Order::WITHDRAW) { s.legFrom = NONE_POS; s.legEnd = NONE_POS; }
    // Owner 2026-12-16 retreat_route: a retreat point not on the straight line is logged once per 30 s per squad.
    const auto logRetreat = [&](const char* kind, const char* why, const AIFloat3& from, const AIFloat3& to, float len) {
        if (t.log <= 0.f || why == nullptr || std::string(why) == "straight" || frame < s.retreatLog) return;
        s.retreatLog = frame + 30 * FRAMES_PER_SEC;
        ai->LOG("SQUAD: retreat by land squad=%i team=%i label=%s %s: %s from=%.0f,%.0f to=%.0f,%.0f len=%.0f cls=%i frame=%i",
            s.id, ai->GetTeamId(), s.label.c_str(), kind, why, from.x, from.z, to.x, to.z, len, LandClass(s), frame);
    };
    if (newLeg && s.order == Order::WITHDRAW) {
        // From where the guns stand, toward base; min..max elmos, longer the heavier the threat
        // (at the withdraw line: min; at twice it: max).
        const float line = overwhelmMode ? t.overwhelmRatio : (t.advantageExit > 0.f ? 1.f / t.advantageExit : 1.f);
        const float pressure = std::clamp(hostile / std::max(1.f, own) / std::max(.01f, line) - 1.f, 0.f, 1.f);
        const float lo = std::max(0.f, std::min(t.withdrawMin, t.withdrawMax));
        s.legFrom = gunCentre;
        s.legDir = squad_formation::Toward(P(gunCentre), P(base), {-s.forward.x, -s.forward.z});
        s.legDist = lo + (t.withdrawMax - lo) * pressure;
        if (t.noRetreat > 0.f && t.gunsHurtLeg > 0.f) s.legDist = t.gunsHurtLeg;   // owner 2026-12-18: only a short distance
        const char* why = nullptr;
        s.legEnd = RetreatPoint(s, t, gunCentre, s.legDir, s.legDist, frame, &why);
        logRetreat("leg", why, gunCentre, s.legEnd, s.legDist);
        s.orderFrame = frame;
        if (t.log > 0.f) ai->LOG("SQUAD: withdraw leg squad=%i label=%s dist=%.0f own=%.0f hostile=%.0f from=%.0f,%.0f frame=%i",
            s.id, s.label.c_str(), s.legDist, own, hostile, gunCentre.x, gunCentre.z, frame);
    }
    const AIFloat3* target = (s.order == Order::ATTACK && aim) ? &aimPos : nullptr;
    // Owner 2026-12-03: an armed structure's reach, so the screen holds outside it while the guns outrange it.
    // Owner 2026-12-04: not while assaulting it (the screen and utility keep their places ahead of the guns).
    const float targetReach = target != nullptr ? aimReach : 0.f;

    // The anchor: the artillery row (or the row of the rank behind the screen).
    const ranged::Point c2 = P(centre);
    // Owner 2026-12-16 facing_deadband: the formation turns only when the bearing moved more than this many
    // degrees (Salt Reef AI 14: every aim change re-rotated every slot, guns swung side to side).
    const float turnCos = t.facingDeadband > 0.f ? std::cos(t.facingDeadband * 3.14159265f / 180.f) : 2.f;
    auto face = [&](ranged::Point dir) {
        if (s.forward.x * dir.x + s.forward.z * dir.z < turnCos) s.forward = dir;
    };
    if (target != nullptr) {
        face(squad_formation::Toward(c2, P(*target), s.forward));
    } else if (s.order == Order::WITHDRAW && s.shellMode == 2 && Valid(s.shellAnchor)) {
        // Owner 2026-12-14 shelled_*: out of the shooters' reach, wherever home is.
        s.anchor = s.shellAnchor;
    } else if (s.order == Order::WITHDRAW && bounded && Valid(s.legFrom)) {
        // Owner 2026-12-05: a bounded leg: the guns' row stands legDist back from where they stood.
        // Owner 2026-12-16 retreat_route: the leg's end by land when the straight end was closed or a bypass.
        s.anchor = Valid(s.legEnd) ? s.legEnd
            : AIFloat3(s.legFrom.x + s.legDir.x * s.legDist, 0.f, s.legFrom.z + s.legDir.z * s.legDist);
        CTerrainManager::CorrectPosition(s.anchor);
    } else if (s.order == Order::WITHDRAW && !s.homeward && Valid(s.anchor)
            && centre.SqDistance2D(base) < t.homeRadius * t.homeRadius
            && s.anchor.SqDistance2D(base) < t.homeRadius * t.homeRadius) {
        // Owner 2026-12-08: home reached: the anchor stays put (live 12-08: re-aimed at base from a centre
        // beside it, it swung 400-900 elmos round the base every decision and re-sent every member).
    } else if (s.order == Order::WITHDRAW) {
        // Facing stays toward the threat; the anchor walks back toward base.
        const ranged::Point home = squad_formation::Toward(c2, P(base), {-s.forward.x, -s.forward.z});
        const float step = s.homeward ? std::sqrt(centre.SqDistance2D(base)) : t.withdrawStep;
        // Owner 2026-12-16 retreat_route: the step goes down the land route home when the straight one is closed
        // (Rock Jungle 12-16: a broken pair walked home into a cliff for 4.7 min).
        const char* why = nullptr;
        const float len = std::min(step, t.withdrawStep * 2.f);
        s.anchor = RetreatPoint(s, t, centre, home, len, frame, &why);
        logRetreat(s.homeward ? "home" : "step", why, centre, s.anchor, len);
    } else if (s.order == Order::ADVANCE) {
        const AIFloat3 goal = GoalOf(s);   // owner 2026-12-16: the hunted enemy first
        if (!Valid(s.anchor)) s.anchor = centre;
        face(squad_formation::Toward(P(s.anchor), P(goal), s.forward));
        // The slowest member's lag behind its place along the advance.
        float lag = 0.f;
        for (const Member& m : s.members) {
            if (!Valid(m.sent) || m.joining) continue;   // owner 2026-12-18 join_radius: a recruit does not hold the advance
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit == nullptr) continue;
            const AIFloat3& p = unit->GetPos(frame);
            lag = std::max(lag, (m.sent.x - p.x) * s.forward.x + (m.sent.z - p.z) * s.forward.z - m.sentLead);
        }
        const bool lagging = lag > t.paceTolerance;
        if (!lagging) s.waitSince = -1; else if (s.waitSince < 0) s.waitSince = frame;
        const bool waitOver = lagging && frame - s.waitSince >= int(t.waitSeconds * FRAMES_PER_SEC);
        const float toGoal = std::sqrt(s.anchor.SqDistance2D(goal));
        const float step = squad_formation::AdvanceStep(toGoal, lag, t.paceTolerance, t.paceStep, waitOver);
        AIFloat3 next(s.anchor.x + s.forward.x * step, 0.f, s.anchor.z + s.forward.z * step);
        CTerrainManager::CorrectPosition(next);
        // Never step the utility or artillery rows into armed ghost reach; wait for sight there.
        const AIFloat3 rear(next.x + s.forward.x * s.rows.utility, 0.f, next.z + s.forward.z * s.rows.utility);
        const bool ghost = step > 0.f && std::max(GhostDepth(next, t.ghostMargin, t.ghostMaxRange),
            GhostDepth(rear, t.ghostMargin, t.ghostMaxRange)) > 0.f;
        if (ghost != s.ghostHeld && t.log > 0.f)
            ai->LOG("SQUAD: squad=%i %s ghost porc reach frame=%i", s.id, ghost ? "holds at" : "clear of", frame);
        s.ghostHeld = ghost;
        if (!ghost || s.dive) s.anchor = next;   // a dive walks through porc reach
        // Owner 2026-11-29: a step taken because the wait ran out restarts the wait, so a lagging
        // member costs one pace_step per wait_seconds instead of letting the anchor run to the goal
        // (headless 11-29: the anchor reached the far start 4,800 elmos ahead of its Myrmidons in 20 s).
        if (step > 0.f && waitOver) s.waitSince = frame;
    }
    // Owner 2026-12-06 (stall_seconds; live 12-05: squads stood 550-620 elmos short of their anchor for
    // minutes, zero movement, nothing in range): the guns barely moved for stall_seconds while a member
    // stands farther than pace_tolerance from its slot. Logs each lagging member's state (the cause is
    // not known yet) and clears every member's sent slot, so Place sends them all again. O(M) per
    // decision, the log O(M) once per stall_seconds at most.
    if (t.stallSeconds > 0.f && guns > 0 && !s.homeward && (s.order == Order::ADVANCE || s.order == Order::ATTACK)) {
        if (!Valid(s.stallPos) || gunCentre.SqDistance2D(s.stallPos) > 96.f * 96.f) {
            s.stallPos = gunCentre; s.stallFrame = frame;
        } else if (frame - s.stallFrame >= int(t.stallSeconds * FRAMES_PER_SEC)) {
            float worst = 0.f; int lagging = 0;
            for (const Member& m : s.members) {
                CCircuitUnit* unit = ai->GetTeamUnit(m.id);
                if (unit == nullptr || !Valid(m.sent) || m.fireHeld || m.joining) continue;  // a held gun is firing, not stalled
                const float d = std::sqrt(unit->GetPos(frame).SqDistance2D(m.sent));
                worst = std::max(worst, d);
                if (d > t.paceTolerance) ++lagging;
            }
            if (worst > t.paceTolerance) {
                if (t.log > 0.f) {
                    ai->LOG("SQUAD: stall squad=%i team=%i label=%s order=%s guns=%.0f,%.0f anchor=%.0f,%.0f worst=%.0f lagging=%i/%u still=%is frame=%i",
                        s.id, ai->GetTeamId(), s.label.c_str(), battle_group::Name(s.order), gunCentre.x, gunCentre.z, s.anchor.x, s.anchor.z,
                        worst, lagging, unsigned(s.members.size()), (frame - s.stallFrame) / FRAMES_PER_SEC, frame);
                    int shown = 0;
                    for (const Member& m : s.members) {
                        CCircuitUnit* unit = ai->GetTeamUnit(m.id);
                        if (unit == nullptr || !Valid(m.sent) || shown >= 8) continue;
                        const AIFloat3& p = unit->GetPos(frame);
                        const float d = std::sqrt(p.SqDistance2D(m.sent));
                        if (d <= t.paceTolerance) continue;
                        ++shown;
                        IUnitTask* task = unit->GetTask();
                        const bool onRoute = s.route != nullptr && task == s.route;
                        ai->LOG("SQUAD: stall member squad=%i unit=%s %i rank=%s task=%i onRoute=%i engaging=%i sniping=%i moves=%i micro=%i d=%.0f pos=%.0f,%.0f sent=%.0f,%.0f age=%is",
                            s.id, unit->GetCircuitDef()->GetDef()->GetName(), m.id, squad_formation::Name(m.rank),
                            task != nullptr ? int(task->GetType()) : -1, int(onRoute),
                            int(onRoute && s.route->IsEngaging(unit)), int(onRoute && s.route->IsSniping(unit)),
                            ai->GetUnitAPI()->CountMoveOrders(m.id), int(unit->IsMicroBlocked()), d, p.x, p.z, m.sent.x, m.sent.z,
                            (frame - m.sentFrame) / FRAMES_PER_SEC);
                    }
                }
                for (Member& m : s.members) m.sent = NONE_POS;
            }
            s.stallPos = gunCentre; s.stallFrame = frame;
        }
    } else {
        s.stallPos = NONE_POS;
    }
    Place(s, t, target, targetReach, frame);

    if (t.log > 0.f && frame >= s.nextLog) {
        s.nextLog = frame + 20 * FRAMES_PER_SEC;
        // Each rank's mean place along the axis to the enemy, from the centre: the
        // wanted order is screen > utility > artillery (O(M), once per 20 s).
        int ranks[3] = {}; float along[3] = {};
        for (const Member& m : s.members) {
            ++ranks[int(m.rank)];
            if (CCircuitUnit* u = ai->GetTeamUnit(m.id)) {
                const AIFloat3& p = u->GetPos(frame);
                along[int(m.rank)] += (p.x - centre.x) * s.forward.x + (p.z - centre.z) * s.forward.z;
            }
        }
        for (int r = 0; r < 3; ++r) if (ranks[r] > 0) along[r] /= float(ranks[r]);
        ai->LOG("SQUAD: status squad=%i team=%i label=%s order=%s screen=%i utility=%i artillery=%i along=%.0f/%.0f/%.0f own=%.0f hostile=%.0f momentum=%.2f killed=%.0f lost=%.0f anchor=%.0f,%.0f centre=%.0f,%.0f target=%i aim=%s pressure=%.0f guns=%.0f,%.0f frame=%i",
            s.id, ai->GetTeamId(), s.label.c_str(), battle_group::Name(s.order), ranks[0], ranks[1], ranks[2], along[0], along[1], along[2],
            own, hostile, s.momentum, s.trades.killed, s.trades.lost, s.anchor.x, s.anchor.z, centre.x, centre.z, s.target, aimFrom,
            pressure, gunCentre.x, gunCentre.z, frame);
    }
}

// Every member's slot: ranks in rows across the axis (sorted across it so
// nobody crosses the squad), the artillery each at its own reach when it
// attacks. A rank whose stance holds keeps its last slot (a withdrawal moves
// the rear first, the screen covers). O(M log M + M x W).
void CBattleSquads::Place(Squad& s, const BattleSquadTemplate& t, const AIFloat3* target, float targetReach, int frame)
{
    if (frame - footprintLogFrame >= FRAMES_PER_SEC * 60) {
        if (footprintSnaps > 0) ai->LOG("SQUAD: footprint snaps %i in the last minute frame=%i", footprintSnaps, frame);
        footprintSnaps = 0; footprintLogFrame = frame;
    }
    CRouteTask* route = EnsureRoute(s);
    const ranged::Point fwd = s.forward;
    const ranged::Point dir{-fwd.x, -fwd.z};  // target -> squad
    battle_group::Routing routing;
    switch (s.order) {
        case Order::WITHDRAW: routing = {t.withdrawScreenDelay, t.withdrawRearDelay, true}; break;
        case Order::ADVANCE: routing = {0.f, t.advanceRearDelay, false}; break;
        case Order::ATTACK: routing = {0.f, t.attackRearDelay, false}; break;
        default: break;
    }
    const int elapsed = s.orderFrame >= 0 ? frame - s.orderFrame : 0;
    const float speed = 60.f;  // the rear delay "-1" opens the separation at a T2 walking pace
    const int screenDelay = battle_group::DelayFrames(routing.screenDelay, t.screenAhead, speed);
    const int rearDelay = battle_group::DelayFrames(routing.rearDelay, t.screenAhead, speed);
    const Stance screenStance = battle_group::StanceFor(s.order, battle_group::Slot::SCREEN, routing, elapsed, screenDelay);
    const Stance rearStance = battle_group::StanceFor(s.order, battle_group::Slot::REAR, routing, elapsed, rearDelay);

    // Distances from the target of each row while attacking.
    float artilleryNearest = 0.f, screenReach = 0.f;
    std::unordered_map<int, float> reach;
    if (target != nullptr) {
        float nearest = -1.f, screen = -1.f;
        for (const Member& m : s.members) {
            if (m.rank == Rank::UTILITY) continue;
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit == nullptr) continue;
            const float fraction = m.rank == Rank::ARTILLERY ? t.rangeFraction : t.screenRangeFraction;
            const float r = StandoffFor(unit, *target, dir, fraction);
            reach[m.id] = r;
            if (m.rank == Rank::ARTILLERY) nearest = nearest < 0.f ? r : std::min(nearest, r);
            else screen = screen < 0.f ? r : std::min(screen, r);
        }
        artilleryNearest = std::max(0.f, nearest);
        screenReach = std::max(0.f, screen);
        // The rows in front of the guns, never closer than min_screen_distance.
        if (nearest >= 0.f) {
            // Owner 2026-12-18 gun_line_hold (Forge AI 15: every 15 s re-aim moved the gun line 300-500 elmos sideways or
            // back): attacking, the line stays while the aim is within the nearest gun's stand-off of it (the rows are
            // then laid from the line's actual distance), and moves to a new aim at most once per correction_seconds.
            float line = artilleryNearest;
            bool hold = false;
            if (t.gunLineHold > 0.f && s.order == Order::ATTACK && Valid(s.anchor)) {
                const float now = std::sqrt(s.anchor.SqDistance2D(*target));
                const int wait = int((t.correctionSeconds > 0.f ? t.correctionSeconds : 15.f) * FRAMES_PER_SEC);
                if (now <= artilleryNearest + 16.f) { hold = true; line = std::max(t.minScreenDistance, now); }
                else if (frame - s.lineFrame < wait) {
                    // a move forward (toward the aim, along the facing) is never held back; sideways or back waits
                    const float gain = (target->x + dir.x * line - s.anchor.x) * fwd.x + (target->z + dir.z * line - s.anchor.z) * fwd.z;
                    hold = gain < t.repath;
                }
            }
            const float utility = std::max(t.minScreenDistance, line - s.rows.utility);
            float front = std::max(t.minScreenDistance * .5f, line - s.rows.screen);
            // Owner 2026-12-03 (A/B: screens lived 320 s against 395 s for the old squads' heavies):
            // against a tower the guns outrange, the screen holds just outside the tower's reach
            // instead of walking into it; the utility never stands in front of the screen.
            const float porcHold = targetReach + t.porcHoldMargin;
            if (targetReach > 0.f && t.porcHoldMargin >= 0.f && line > porcHold) front = std::max(front, std::min(porcHold, line));
            const float utilityAt = std::max(utility, front);
            if (!hold) {
                const AIFloat3 next(target->x + dir.x * line, 0.f, target->z + dir.z * line);
                if (!Valid(s.anchor) || s.anchor.SqDistance2D(next) > t.repath * t.repath) s.lineFrame = frame;
                s.anchor = next;
            }
            s.rows.utility = line - utilityAt;
            s.rows.screen = line - front;
            if (hold && t.log > 0.f && frame >= s.lineLog) {
                s.lineLog = frame + 15 * FRAMES_PER_SEC;
                ai->LOG("SQUAD: line held squad=%i team=%i label=%s anchor=%.0f,%.0f target=%.0f,%.0f line=%.0f nearest=%.0f since=%is frame=%i",
                    s.id, ai->GetTeamId(), s.label.c_str(), s.anchor.x, s.anchor.z, target->x, target->z, line, artilleryNearest,
                    (frame - s.lineFrame) / FRAMES_PER_SEC, frame);
            }
        } else {
            // No artillery: the screen fights at its own reach, the utility behind it.
            float front = std::max(t.minScreenDistance * .5f, screenReach);
            // Owner 2026-12-12 (sight_standoff; Tartar Steppe AI 9: a dive's Mammoths, reach 650, sight 510, stood
            // 585 from a radar-only wind turbine for 96 s and never fired: the screen only gets moves, so the
            // engine's own targeting needs sight). An aim not in our LOS: the screen stands within the shortest
            // screen sight minus sight_standoff, and steps back to its reach once the target is seen. O(M).
            bool pulled = false;
            if (t.sightStandoff > 0.f) {
                const CEnemyInfo* e = ai->GetEnemyInfo(s.target);
                if (e == nullptr || !e->IsInLOS()) {
                    float sight = -1.f;
                    for (const Member& m : s.members) {
                        if (m.rank != Rank::SCREEN) continue;
                        CCircuitUnit* unit = ai->GetTeamUnit(m.id);
                        if (unit == nullptr || unit->GetCircuitDef() == nullptr) continue;
                        const float los = unit->GetCircuitDef()->GetLosRadius();
                        if (los > 0.f) sight = sight < 0.f ? los : std::min(sight, los);
                    }
                    const float within = std::max(t.minScreenDistance * .5f, sight - t.sightStandoff);
                    if (sight > 0.f && within < front) {
                        if (!s.sightPulled && t.log > 0.f)
                            ai->LOG("SQUAD: sight pull squad=%i team=%i label=%s target=%i seen=%i reach=%.0f sight=%.0f front=%.0f frame=%i",
                                s.id, ai->GetTeamId(), s.label.c_str(), s.target, e != nullptr && e->IsInRadarOrLOS() ? 1 : 0,
                                front, sight, within, frame);
                        front = within; pulled = true;
                    }
                }
            }
            if (s.sightPulled && !pulled && t.log > 0.f)
                ai->LOG("SQUAD: sight pull over squad=%i target=%i seen=%i frame=%i", s.id, s.target,
                    ai->GetEnemyInfo(s.target) != nullptr && ai->GetEnemyInfo(s.target)->IsInLOS() ? 1 : 0, frame);
            s.sightPulled = pulled;
            const float back = front + (s.rows.screen - s.rows.utility);
            s.anchor = AIFloat3(target->x + dir.x * back, 0.f, target->z + dir.z * back);
        }
        CTerrainManager::CorrectPosition(s.anchor);
    } else {
        s.sightPulled = false;
    }
    // Owner 2026-12-03: under heavy attack the screen and utility fall back onto the artillery row.
    const bool collapsed = s.launched && frame < s.collapseUntil;
    if (collapsed) {
        s.rows.screen = std::min(s.rows.screen, t.collapseAhead);
        s.rows.utility = std::min(s.rows.utility, t.collapseAhead * .5f);
    }
    if (!Valid(s.anchor)) s.anchor = s.rally;

    const int perRow = squad_formation::PerRow(t.rowWidth, t.spacing);
    const auto* area = ai->GetTerrainManager()->GetAreaData();
    // Owner 2026-12-06 (fire_first): firing beats spacing, except while withdrawing or walking home,
    // when every held member is handed back to its slot. O(M) per decision for the release pass.
    const bool fireMode = t.fireFirst > 0.f && s.launched && !s.homeward && s.order != Order::WITHDRAW;
    if (t.fireFirst > 0.f && !fireMode) {
        for (Member& m : s.members) if (m.fireHeld) FireRelease(s, m, ai->GetTeamUnit(m.id));
    }
    // Owner 2026-11-29: where the screen actually stands along the axis (its members' mean, O(M)),
    // so the utility and artillery rows trail it (squad_formation::Trail). Every live screen
    // member counts, on the squad route or not (headless 11-29, isolated Glitters: with the
    // screen off the route this second the utility had no sample and ran 3,400 elmos ahead).
    float screenAlong = 0.f; int screenCount = 0;
    // Owner 2026-12-05: the guns' actual mean place along the axis, for the screen leash. O(M).
    float gunAlong = 0.f; int gunCount = 0;
    if (t.screenLeash >= 0.f && s.launched && !collapsed) {
        for (const Member& m : s.members) {
            if (m.rank != Rank::ARTILLERY || m.joining) continue;
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit == nullptr || unit->IsDead()) continue;
            const AIFloat3& p = unit->GetPos(frame);
            gunAlong += (p.x - s.anchor.x) * fwd.x + (p.z - s.anchor.z) * fwd.z;
            ++gunCount;
        }
        if (gunCount > 0) gunAlong /= float(gunCount);
    }
    if (t.utilityTrail >= 0.f || t.artilleryTrail >= 0.f) {
        for (const Member& m : s.members) {
            if (m.rank != Rank::SCREEN || m.joining) continue;   // owner 2026-12-18 join_radius: a recruit does not pull the rows back
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit == nullptr || unit->IsDead()) continue;
            const AIFloat3& p = unit->GetPos(frame);
            screenAlong += (p.x - s.anchor.x) * fwd.x + (p.z - s.anchor.z) * fwd.z;
            ++screenCount;
        }
        if (screenCount > 0) screenAlong /= float(screenCount);
    }
    // Owner 2026-12-06 (move_lead): advancing with nothing to fight, each order reaches move_lead past the slot,
    // short of the goal and of armed ghost reach, so members walk on between pace steps. O(1) per decision.
    float lead = 0.f;
    if (t.moveLead > 0.f && s.launched && !s.homeward && s.order == Order::ADVANCE && target == nullptr && !collapsed && !s.ghostHeld) {
        const AIFloat3 goal = GoalOf(s);
        lead = std::min(t.moveLead, std::sqrt(s.anchor.SqDistance2D(goal)));
        const AIFloat3 front(s.anchor.x + fwd.x * (lead + std::max(0.f, s.rows.screen)), 0.f, s.anchor.z + fwd.z * (lead + std::max(0.f, s.rows.screen)));
        if (lead > 0.f && GhostDepth(front, t.ghostMargin, t.ghostMaxRange) > 0.f) lead = 0.f;
    }
    const float forwardStep = std::max(t.repath, lead * .5f);
    auto* terrain = ai->GetTerrainManager();
    bool screenLeashed = false;   // owner 2026-12-16: the screen was held back to the guns this decision
    for (int r = 0; r < int(Rank::COUNT); ++r) {
        const Rank rank = Rank(r);
        const Stance stance = rank == Rank::SCREEN ? screenStance : rearStance;
        float ahead = rank == Rank::SCREEN ? s.rows.screen : (rank == Rank::UTILITY ? s.rows.utility : s.rows.artillery);
        // Owner 2026-12-05: the screen keeps within screen_leash of the guns' actual place (a held screen
        // too: it covers a withdrawal from just in front of the guns, not from where the fight was).
        bool leashed = false;
        if (rank == Rank::SCREEN && gunCount > 0 && ahead > gunAlong + t.screenLeash) {
            ahead = squad_formation::Leash(ahead, gunAlong, t.screenLeash);
            leashed = true;
            screenLeashed = true;
        }
        const bool moves = collapsed || leashed || !(stance == Stance::HOLD || stance == Stance::COVER) || s.order == Order::HOLD || !s.launched;
        // Members of this rank, across the axis (left to right), ties by id.
        struct Item { Member* m; float lateral; CCircuitUnit* unit; };
        std::vector<Item> items;
        for (Member& m : s.members) {
            if (m.rank != rank) continue;
            CCircuitUnit* unit = ai->GetTeamUnit(m.id);
            if (unit == nullptr || unit->GetTask() != route) continue;
            const AIFloat3& p = unit->GetPos(frame);
            items.push_back({&m, -(p.x - s.anchor.x) * fwd.z + (p.z - s.anchor.z) * fwd.x, unit});
        }
        if (items.empty()) continue;
        std::sort(items.begin(), items.end(), [](const Item& a, const Item& b) {
            return a.lateral != b.lateral ? a.lateral < b.lateral : a.m->id < b.m->id;
        });
        // Owner 2026-12-06 (live 12-05: screen_leash pins the screen to guns + leash while
        // artillery_trail pins the guns to screen - trail, so each decision moved the guns ~60 elmos,
        // under repath, and no new slot was sent): with the leash on, the guns keep their planned row
        // and the leash alone keeps the screen near them.
        // Owner 2026-12-12: leash_trail_guns keeps the trail as well (Myrmidons walked level with the Daedalus without it).
        // Owner 2026-12-16 (Tartar Steppe AI 8: with both, the Daedalus were leashed to where the Myrmidons stood and
        // the Myrmidons trailed where the Daedalus stood, so each decision moved the pair ~90 elmos and the group crept
        // ~100 elmos per 30 s): while the leash holds the screen back this decision, the guns keep their planned row.
        const bool leashGuns = rank == Rank::ARTILLERY && t.screenLeash >= 0.f && gunCount > 0
            && (t.leashTrailGuns <= 0.f || screenLeashed);
        if (screenCount > 0 && rank != Rank::SCREEN && !collapsed && !leashGuns)   // a collapse: the guns hold, the front comes to them
            ahead = squad_formation::Trail(ahead, screenAlong, rank == Rank::UTILITY ? t.utilityTrail : t.artilleryTrail);
        ranged::Point rowCentre{s.anchor.x + fwd.x * ahead, s.anchor.z + fwd.z * ahead};
        const ranged::Point plannedCentre = rowCentre;   // all-terrain members keep the planned row (owner 12-16)
        // Owner 2026-12-16 ("the whole movement array should be changed so all units avoid" unreachable ground;
        // headless Rock Jungle / Salt Reef: 5-14% of battlegroup slots hung a unit's footprint over a cliff edge):
        // the row whose slots put the fewest members off their own ground island (shared island map) wins among
        // the planned row and the row moved back up to 128 elmos and/or sideways up to 128 elmos; ties keep the
        // smaller move. O(15 x members x footprint cells), only while some planned slot is off.
        auto slotOf = [&](const ranged::Point& centre, int i) {
            ranged::Point slot = squad_formation::RowSlot(centre, fwd, i, int(items.size()), t.spacing, perRow, t.rowDepth);
            if (target != nullptr && rank == Rank::ARTILLERY) {
                const auto it = reach.find(items[i].m->id);
                const float extra = it != reach.end() ? it->second - artilleryNearest : 0.f;
                slot.x -= fwd.x * extra; slot.z -= fwd.z * extra;
            }
            return slot;
        };
        // Owner 2026-12-16: all-terrain members (movedef maxSlope > 0.8: spiders and the like) climb cliffs; they get
        // neither the row shift nor the single-unit snaps below, and do not count toward the row shift.
        auto allTerrain = [&](CCircuitUnit* u) {
            const auto* mt = terrain->GetMobileTypeById(u->GetCircuitDef()->GetMobileId());
            return mt != nullptr && !mt->canHover && mt->maxSlope > 0.8f;
        };
        if (t.reachableSlots > 0.f) {
            auto offCount = [&](const ranged::Point& centre) {
                int off = 0;
                for (int i = 0; i < int(items.size()); ++i) {
                    if (allTerrain(items[i].unit)) continue;
                    const ranged::Point slot = slotOf(centre, i);
                    if (!terrain->FootprintClear(items[i].unit, AIFloat3(slot.x, 0.f, slot.z))) ++off;
                }
                return off;
            };
            int bestOff = offCount(rowCentre);
            if (bestOff > 0) {
                const ranged::Point planned = rowCentre;
                // the 14 moved rows, nearest first; a row wins only with strictly fewer members off
                static const float moves[][2] = {{0.f, -64.f}, {0.f, 64.f}, {64.f, 0.f}, {64.f, -64.f}, {64.f, 64.f},
                    {0.f, -128.f}, {0.f, 128.f}, {128.f, 0.f}, {64.f, -128.f}, {64.f, 128.f}, {128.f, -64.f}, {128.f, 64.f},
                    {128.f, -128.f}, {128.f, 128.f}};
                float bestMove = 0.f;
                for (const auto& mv : moves) {
                    const float b = mv[0], l = mv[1];
                    const ranged::Point c{planned.x - fwd.x * b - fwd.z * l, planned.z - fwd.z * b + fwd.x * l};
                    if (!geom::is_in_map(AIFloat3(c.x, 0.f, c.z))) continue;
                    const int off = offCount(c);
                    if (off < bestOff) { bestOff = off; bestMove = b * b + l * l; rowCentre = c; }
                    if (bestOff == 0) break;
                }
                if (t.log > 0.f && bestMove > 0.f && frame >= s.rowShiftLog) {
                    s.rowShiftLog = frame + FRAMES_PER_SEC * 15;
                    ai->LOG("SQUAD: row shift squad=%i rank=%i by=%.0f,%.0f off=%i of %i frame=%i",
                        s.id, int(rank), rowCentre.x - planned.x, rowCentre.z - planned.z, bestOff, int(items.size()), frame);
                }
            }
        }
        for (int i = 0; i < int(items.size()); ++i) {
            Member& m = *items[i].m;
            if (fireMode && rank != Rank::UTILITY && FireStep(s, t, m, items[i].unit, frame)) continue;
            if (!moves && Valid(m.sent)) continue;
            // Each gun at its own reach along the axis, its lateral place kept (slotOf).
            const ranged::Point slot = slotOf(allTerrain(items[i].unit) ? plannedCentre : rowCentre, i);
            AIFloat3 point(slot.x, 0.f, slot.z);
            float memberLead = 0.f;
            if (lead > 0.f && !(rank == Rank::SCREEN && leashed)) {   // owner 2026-12-16: a leashed screen gets no lead
                AIFloat3 led(slot.x + fwd.x * lead, 0.f, slot.z + fwd.z * lead);
                CTerrainManager::CorrectPosition(led);
                if (terrain->CanMoveToPos(items[i].unit->GetArea(), led)) { point = led; memberLead = lead; }
            }
            CTerrainManager::CorrectPosition(point);
            if (!DryPoint(items[i].unit, point, t.seaDepth)) continue;   // owner 2026-12-09 sea rule
            point.y = area->GetElevationAt(point.x, point.z);
            if (!MaySend(s, t, m, items[i].unit, point, forwardStep, frame)) continue;
            // Owner 2026-12-16 reachable_slots (Salt Reef AI 14: 24% of the guns' goals were on ridges the tanks
            // could not climb): a slot the member's own move type cannot reach moves to the nearest reachable
            // ground within 320 elmos, toward the member; none found: the planned slot is sent as before (headless
            // 12-16: a member whose own coarse area was cut off got no order at all and stood). m.sent keeps the
            // planned slot, so a snapped order is not re-sent every decision. Cached/budgeted terrain checks, only
            // for orders sent.
            AIFloat3 order = point;
            if (t.reachableSlots > 0.f && !allTerrain(items[i].unit)) {
                const AIFloat3& from = items[i].unit->GetPos(frame);
                // Owner 2026-12-16: a member whose footprint still hangs off its ground island steps to the
                // nearest clear spot within 128 elmos (shared island map), before the path reach check below.
                if (terrain->SnapFootprintGoal(items[i].unit, from, order, 128.f)) {
                    order.y = area->GetElevationAt(order.x, order.z);
                    ++footprintSnaps;
                }
                const auto why = terrain->CheckGroundReach(items[i].unit, from, order, false);
                if (why != CTerrainManager::GroundReach::OK) {
                    if (terrain->SnapGroundGoal(items[i].unit, from, order, 320.f, false)) {
                        order.y = area->GetElevationAt(order.x, order.z);
                        if (t.log > 0.f) ai->LOG("SQUAD: slot snapped squad=%i unit=%s %i why=%s at=%.0f,%.0f to=%.0f,%.0f frame=%i",
                            s.id, items[i].unit->GetCircuitDef()->GetDef()->GetName(), m.id, CTerrainManager::GroundReachName(why),
                            point.x, point.z, order.x, order.z, frame);
                    } else {
                        order = point;
                        if (t.log > 0.f) ai->LOG("SQUAD: slot unreachable squad=%i unit=%s %i why=%s at=%.0f,%.0f frame=%i (sent as planned)",
                            s.id, items[i].unit->GetCircuitDef()->GetDef()->GetName(), m.id, CTerrainManager::GroundReachName(why),
                            point.x, point.z, frame);
                    }
                }
            }
            if (route->SetUnitRoute(items[i].unit, {order}, rank == Rank::SCREEN ? 32.f : 48.f)) {
                m.sent = point; m.sentFrame = frame; m.sentOrder = s.order; m.sentLead = memberLead;
            }
        }
    }
}

// Owner 2026-12-06 (Entrenched Plains: "it is more important for artillery battlegroups to fire at things
// in range (through set target & attack orders) than to constantly readjust their relative placement in close
// quarters"; three Wolverines stalled just short of a Twin Guard and a Warden). A member with an identified
// ground enemy inside its weapon reach is held: the squad's aim if in reach, else the nearest armed structure,
// armed mobile, other structure, other mobile (commanders last: our guns are no commander killers). A structure
// gets an engine ATTACK (it stays in range and fires; nothing to chase), a mobile only priority fire (SET_TARGET)
// and a STOP, so no member chases a raider out of the group. Artillery with nothing in reach whose aim is a seen
// structure it outranges within reach + fire_approach gets an ATTACK on it: the engine walks it into range.
// Held members get no formation slot; the route leaves them alone (CRouteTask::SetHeld). Re-ordered only when
// the target changes or fire_hold_seconds passed. O(K) for K contacts within reach + approach of the member.
// Owner 2026-12-06: battlegroups move forward or back as a group; minor corrections at most every correction_seconds.
// A slot is sent when the member has none, the squad's order changed since its last one, the new place is at
// least forwardStep further along the squad's facing or group_step back, or (any other change of at least
// repath, or the member pushed 2 x repath off its place by another system) correction_seconds have passed.
// correction_seconds 0 keeps the old rule (any change of repath; a displaced member after 10 s). O(1).
bool CBattleSquads::MaySend(const Squad& s, const BattleSquadTemplate& t, const Member& m, CCircuitUnit* unit, const AIFloat3& point, float forwardStep, int frame) const
{
    if (!Valid(m.sent)) return true;
    const float dx = point.x - m.sent.x, dz = point.z - m.sent.z;
    const bool moved = dx * dx + dz * dz >= t.repath * t.repath;
    const int wait = int((t.correctionSeconds > 0.f ? t.correctionSeconds : 10.f) * FRAMES_PER_SEC);
    const bool due = frame - m.sentFrame >= wait;
    if (!moved)   // an unchanged place: only a member pushed off it, once per wait
        return due && unit->GetPos(frame).SqDistance2D(m.sent) > 4.f * t.repath * t.repath;
    if (t.correctionSeconds <= 0.f || m.sentOrder != s.order) return true;
    const float along = dx * s.forward.x + dz * s.forward.z;
    // Owner 2026-12-16 (aim_lock_seconds on): in a fight the firing slots creep forward with a moving aim;
    // only a step of pace_step is sent at once, smaller ones wait correction_seconds.
    // Headless 12-16: advancing with no lead (ghost-held, goal reached) the slots crept 64 elmos and were re-sent
    // every ~3 s; with squad_guns any order's forward creep waits for pace_step.
    // Owner 2026-12-16 hunt: a hunting squad's forward creep also waits for pace_step (broad orders, Tartar Steppe AI 8).
    const bool bigSteps = (t.aimLockSeconds > 0.f && s.order == Order::ATTACK) || t.squadGuns > 0.f || t.hunt > 0.f;
    const float stepNeed = bigSteps ? std::max(forwardStep, t.paceStep) : forwardStep;
    if (along >= stepNeed || -along >= std::max(t.repath, t.groupStep)) return true;
    return due;
}

bool CBattleSquads::FireStep(Squad& s, const BattleSquadTemplate& t, Member& m, CCircuitUnit* unit, int frame)
{
    if (s.route == nullptr || unit == nullptr) return false;
    CCircuitDef* def = unit->GetCircuitDef();
    if (def == nullptr) return false;
    // Owner 2026-12-07 (Juggernaut/Titan): a hull with an engage weapon is held only once that weapon
    // (the beam laser) reaches, at engage_fraction of its true reach; until then it keeps walking to
    // its slot (StandoffFor places it at the laser) instead of stopping at rocket range.
    const CRangedWorld::Weapon* engage = military->GetRangedWorld()->EngageWeapon(def, ai->GetLandCategory());
    const float range = engage != nullptr ? engage->range : def->GetMaxRange(CCircuitDef::RangeType::LAND);
    if (range <= 0.f) { if (m.fireHeld) FireRelease(s, m, unit); return false; }
    const bool gun = m.rank == Rank::ARTILLERY;
    const float approach = gun ? t.fireApproach : 0.f;
    const AIFloat3& here = unit->GetPos(frame);
    auto world = military->GetRangedWorld();
    const auto& contacts = world->Contacts();
    // true_reach: a cannon reaches past its flat range downhill (WeaponReach.h), so the query is widened.
    world->Nearby(here, range * (t.trueReach > 0.f ? 1.4f : 1.f) + approach + 64.f, fireNearby);
    int best = -1, bestTier = 99; float bestD = 0.f;
    int walk = -1, walkTier = 99; float walkD = 0.f;
    // Owner 2026-12-06 (Delta Siege Dry, AI 11: five Barrages stood 20 s with no order 540-620 elmos from
    // idle radar-dot Thugs, reach 524): a gun with nothing in reach walks to the nearest enemy it outranges
    // within reach + fire_approach, structure or mobile, seen or radar, unless an armed structure we can see
    // covers the spot it would fire from. The squad's own target first.
    auto coveredByPorc = [&](const AIFloat3& stand) {
        for (int j : fireNearby) {
            const auto& p = contacts[j];
            if (p.mobile || !p.armed || p.def == nullptr) continue;
            const float r = p.groundRange + 32.f;
            if (stand.SqDistance2D(p.pos) <= r * r) return true;
        }
        return false;
    };
    // Owner 2026-12-16 fire_line_check (Rock Jungle AI 11 Arquebus 2810): a flat gun's in-reach targets are
    // ranked first and then tested for a clear straight shot from where it stands (below), not held on reach alone.
    CBattleAnalysis* battle = ai->GetBattle();
    const bool lineCheck = t.fireLineCheck > 0.f && engage == nullptr && battle != nullptr && battle->IsFlatShot(def);
    struct InReach { int tier; float d; int i; };
    InReach inReach[16]; int inReachCount = 0;
    const bool holdGround = t.fireHoldGround > 0.f && gun && !lineCheck;
    int full = -1; float fullD = 0.f;
    auto fullReachOf = [&](const CRangedWorld::Contact& c) {
        return (t.trueReach > 0.f ? TrueReach(def, here, c.pos) : range) + c.radius * .5f;
    };
    auto aimOf = [](const CRangedWorld::Contact& c) { return c.def != nullptr ? c.def->GetHeight() * .5f : 16.f; };
    for (int i : fireNearby) {
        const auto& c = contacts[i];
        // Owner 2026-12-13 (D1): fire at anything in true range, walkable or not (across water, onto
        // unreachable high ground). GroundReachable only filters where squads walk and what they chase.
        if (c.def == nullptr || c.ghost || c.def->IsAbleToFly() || c.pos.y < -20.f) continue;
        if ((def->GetTargetCategory() & c.def->GetCategory()) == 0) continue;
        const float d = std::sqrt(here.SqDistance2D(c.pos));
        // the engine measures to the target's edge; a small inner margin keeps the order from sliding out of range
        // owner 2026-12-06 true_reach: range_fraction x the true reach from where it stands to the target, not the flat range
        const float reach = engage != nullptr
            ? world->Range(*engage, here, c.pos) * def->GetEngageFraction() + c.radius * .5f
            : (t.trueReach > 0.f ? TrueReach(def, here, c.pos) : range) * t.rangeFraction + c.radius * .5f;
        // owner 2026-12-18 fire_hold_ground: a seen target between range_fraction and the full true reach also holds
        // the gun where it stands (the nearest one, used only when nothing is inside range_fraction).
        if (holdGround && engage == nullptr && d > reach && d <= fullReachOf(c) && (full < 0 || d < fullD)) { full = i; fullD = d; }
        if (d <= reach) {
            int tier = c.id == s.target ? 0 : CRangedWorld::CommanderContact(c) ? 5
                : (c.armed ? (c.mobile ? 2 : 1) : (c.mobile ? 4 : 3));
            // Owner 2026-12-16 fire_lock: after the squad's aim, the member keeps what it already fires on.
            if (t.fireLock > 0.f && tier > 0) tier = (c.id == m.fireTarget && !m.fireApproach) ? 1 : tier * 2;
            if (lineCheck) {   // kept: the 16 best by tier then distance
                InReach r{tier, d, i};
                const bool full = inReachCount == 16;
                if (full && (tier > inReach[15].tier || (tier == inReach[15].tier && d >= inReach[15].d))) continue;
                int at = full ? 15 : inReachCount++;
                while (at > 0 && (tier < inReach[at - 1].tier || (tier == inReach[at - 1].tier && d < inReach[at - 1].d))) {
                    inReach[at] = inReach[at - 1]; --at;
                }
                inReach[at] = r;
                continue;
            }
            if (tier < bestTier || (tier == bestTier && d < bestD)) { best = i; bestTier = tier; bestD = d; }
        } else if (gun && approach > 0.f && d <= reach + approach && (c.armed ? c.groundRange + 64.f : 0.f) < reach
                && !(t.fireLock > 0.f && c.mobile)) {   // owner 2026-12-16 fire_lock: never walk after a mobile
            const int tier = c.id == s.target ? 0 : (c.armed ? 1 : 2);
            if (tier > walkTier || (tier == walkTier && d >= walkD)) continue;
            const float k = std::max(0.f, reach - 24.f) / std::max(1.f, d);
            const AIFloat3 stand(c.pos.x + (here.x - c.pos.x) * k, 0.f, c.pos.z + (here.z - c.pos.z) * k);
            if (coveredByPorc(stand)) continue;
            // owner 2026-12-16 fire_line_check: no walk to a stand whose straight shot the ground stops
            if (lineCheck && !battle->ShotClearFrom(def, stand, c.pos, aimOf(c))) continue;
            walk = i; walkD = d; walkTier = tier;
        }
    }
    // Owner 2026-12-16 fire_line_check: the first in-reach target (tier, then distance) with a clear shot from
    // here is held; if every one is blocked, the gun walks to the nearest stand within fire_stand_move that
    // has a clear shot inside range_fraction of its true reach (CBattleAnalysis::FindShotStand), for the best
    // two blocked targets; else it takes the walk candidate or its formation slot. O(16) ray tests of d/8 reads.
    int standPick = -1; AIFloat3 standPos;
    if (lineCheck && inReachCount > 0) {
        for (int k = 0; k < inReachCount && k < 8; ++k) {
            const auto& c = contacts[inReach[k].i];
            if (battle->ShotClearFrom(def, here, c.pos, aimOf(c))) { best = inReach[k].i; bestD = inReach[k].d; break; }
        }
        if (best < 0) {
            for (int k = 0; k < inReachCount && k < 2 && standPick < 0; ++k) {
                const auto& c = contacts[inReach[k].i];
                if (c.mobile && (t.fireLock > 0.f || t.fireStandMobile <= 0.f)) continue;   // stands for structures only by default
                AIFloat3 st;
                if (battle->FindShotStand(def, unit->GetArea(), here, c.pos, aimOf(c), t.rangeFraction, t.fireStandMove, st)
                        && !coveredByPorc(st)) {
                    standPick = inReach[k].i; standPos = st; walkD = inReach[k].d;
                }
            }
            if (t.log > 0.f && frame - m.fireBlockLog >= FRAMES_PER_SEC * 10) {
                m.fireBlockLog = frame;
                const auto& c = contacts[inReach[0].i];
                ai->LOG("SQUAD: fire blocked squad=%i unit=%s %i target=%i (%s) d=%.0f in_reach=%i stand=%s%.0f,%.0f frame=%i",
                    s.id, def->GetDef()->GetName(), m.id, c.id, c.def->GetDef()->GetName(), inReach[0].d, inReachCount,
                    standPick >= 0 ? "" : "none ", standPick >= 0 ? standPos.x : here.x, standPick >= 0 ? standPos.z : here.z, frame);
            }
        }
    }
    if (best < 0 && standPick < 0 && full >= 0) { best = full; bestD = fullD; }   // owner 2026-12-18 fire_hold_ground
    const int pick = best >= 0 ? best : (standPick >= 0 ? standPick : walk);
    if (pick < 0) { if (m.fireHeld) FireRelease(s, m, unit); return false; }
    const auto& c = contacts[pick];
    CEnemyInfo* enemy = ai->GetEnemyInfo(c.id);
    if (enemy == nullptr || enemy->IsHidden() || !enemy->IsInRadarOrLOS()) { if (m.fireHeld) FireRelease(s, m, unit); return false; }
    const bool standing = best < 0 && standPick >= 0;
    const bool walking = best < 0 && !standing;
    const int standTarget = standing ? c.id : -1;
    const bool standMoved = standing && m.fireStand.SqDistance2D(standPos) > 64.f * 64.f;
    const bool renew = m.fireTarget != c.id || m.fireApproach != walking || m.fireStandTarget != standTarget || standMoved
        || frame - m.fireOrder >= int(t.fireHoldSeconds * FRAMES_PER_SEC);
    if (renew) {
        const int timeout = frame + int(t.fireHoldSeconds * FRAMES_PER_SEC) + FRAMES_PER_SEC;
        if (standing) {
            // a MOVE to the clear stand, the target as priority fire so it shoots the moment the ray clears
            AIFloat3 goal = standPos;
            goal.y = ai->GetTerrainManager()->GetAreaData()->GetElevationAt(goal.x, goal.z);
            TRY_UNIT(ai, unit, unit->CmdMoveTo(goal, 0, timeout); unit->CmdSetTarget(enemy);)
        } else if (c.mobile && !walking) {
            // Owner 2026-12-16 fire_lock: priority fire without a STOP (the gun keeps its last move order).
            // Owner 2026-12-18 fire_hold_ground: a gun with a seen target in reach stops where it stands and fires.
            if (t.fireLock > 0.f && !holdGround) { TRY_UNIT(ai, unit, unit->CmdSetTarget(enemy);) }
            else { TRY_UNIT(ai, unit, unit->CmdStop(); unit->CmdSetTarget(enemy);) }
        } else {   // a structure, or any target walked to: the engine's ATTACK closes the last elmos
            unit->Attack(enemy, false, timeout, false);
        }
        if (t.log > 0.f && (m.fireTarget != c.id || m.fireApproach != walking || m.fireStandTarget != standTarget || standMoved)) {
            if (standing)
                ai->LOG("SQUAD: fire squad=%i unit=%s %i rank=%s target=%i (%s) d=%.0f range=%.0f mode=stand at=%.0f,%.0f to=%.0f,%.0f frame=%i",
                    s.id, def->GetDef()->GetName(), m.id, squad_formation::Name(m.rank), c.id, c.def->GetDef()->GetName(),
                    walkD, range, here.x, here.z, standPos.x, standPos.z, frame);
            else
                ai->LOG("SQUAD: fire squad=%i unit=%s %i rank=%s target=%i (%s) d=%.0f range=%.0f mode=%s frame=%i",
                    s.id, def->GetDef()->GetName(), m.id, squad_formation::Name(m.rank), c.id, c.def->GetDef()->GetName(),
                    walking ? walkD : bestD, range, walking ? "approach" : (c.mobile ? "settarget" : "attack"), frame);
        }
        m.fireTarget = c.id; m.fireOrder = frame; m.fireApproach = walking;
        m.fireStandTarget = standTarget; if (standing) m.fireStand = standPos;
    }
    if (!m.fireHeld) { s.route->SetHeld(unit, true); m.fireHeld = true; }
    m.sent = NONE_POS;   // on release its slot is sent afresh
    return true;
}

void CBattleSquads::FireRelease(Squad& s, Member& m, CCircuitUnit* unit)
{
    m.fireHeld = false; m.fireTarget = -1; m.fireApproach = false; m.sent = NONE_POS; m.fireStandTarget = -1;
    if (s.route != nullptr && unit != nullptr) {
        s.route->SetHeld(unit, false);
        TRY_UNIT(ai, unit, unit->CmdSetTarget(nullptr);)
    }
}

// Owner 2026-12-05 ("3+ Boreas/Ambassador/Negotiator: 3 Prometheus/Bull/Tiger in a battle group that
// moves with the artillery"): an escort squad guards units outside it, whose own controller keeps
// moving, firing and syncing them. The anchor is the centroid of the escorted units within
// follow_radius of the squad (else of all of them); the screen stands screen_ahead in front of it,
// facing the nearest armed enemy within threat_radius of the guns (else the goal, else away from
// our base). An armed mobile enemy within escort_radius of the guns draws the screen out toward
// it, never more than escort_leash ahead of the guns. No balance orders, merges or withdrawals of
// its own: it moves when the guns move. Released once every escorted unit is gone.
// O(F + K + M log M) for F escorted units, K contacts near the guns, M members.
void CBattleSquads::DecideEscort(Squad& s, const BattleSquadTemplate& t, const AIFloat3& centre, int frame)
{
    AIFloat3 allSum, nearSum; int allCount = 0, nearCount = 0;
    const float follow2 = t.followRadius * t.followRadius;
    for (auto it = s.follow.begin(); it != s.follow.end();) {
        CCircuitUnit* unit = ai->GetTeamUnit(*it);
        if (unit == nullptr || unit->IsDead()) { it = s.follow.erase(it); continue; }
        const AIFloat3& p = unit->GetPos(frame);
        allSum += p; ++allCount;
        if (p.SqDistance2D(centre) <= follow2) { nearSum += p; ++nearCount; }
        ++it;
    }
    if (allCount == 0) {
        releases.emplace_back(s.id, "escort over");
        return;
    }
    AIFloat3 guns = nearCount > 0 ? nearSum * (1.f / float(nearCount)) : allSum * (1.f / float(allCount));
    CTerrainManager::CorrectPosition(guns);

    // The nearest armed ground enemy (facing) and the nearest armed mobile one close to the guns (intercept).
    auto world = military->GetRangedWorld();
    world->Refresh();  // idempotent per frame
    world->Nearby(guns, std::max(t.threatRadius, t.escortRadius), nearby);
    const auto& contacts = world->Contacts();
    int facing = -1, raider = -1; float facingD = 0.f, raiderD = 0.f;
    const float threat2 = t.threatRadius * t.threatRadius, escort2 = t.escortRadius * t.escortRadius;
    const bool landBound = t.seaDepth > 0.f && LandBound(s);   // owner 2026-12-09 sea rule
    for (int i : nearby) {
        const auto& c = contacts[i];
        if (c.def == nullptr || !c.armed || c.def->IsAbleToFly() || c.pos.y < -20.f
            || !GroundReachable(s, c.pos) || (landBound && InSea(c.pos, t.seaDepth))) continue;
        const float d = c.pos.SqDistance2D(guns);
        if (d <= threat2 && (facing < 0 || d < facingD)) { facing = i; facingD = d; }
        if (c.mobile && !c.ghost && d <= escort2 && (raider < 0 || d < raiderD)) { raider = i; raiderD = d; }
    }
    const ranged::Point g2 = P(guns);
    if (raider >= 0) s.forward = squad_formation::Toward(g2, P(contacts[raider].pos), s.forward);
    else if (facing >= 0) s.forward = squad_formation::Toward(g2, P(contacts[facing].pos), s.forward);
    else if (Valid(s.goal)) s.forward = squad_formation::Toward(g2, P(s.goal), s.forward);
    else s.forward = squad_formation::Toward(P(ai->GetSetupManager()->GetBasePos()), g2, s.forward);

    float ahead = t.screenAhead;
    if (raider >= 0) {
        // Out to meet it: its distance less the screen's reach, within the leash.
        float reach = 0.f;
        for (const Member& m : s.members) {
            if (m.rank == Rank::UTILITY) continue;
            if (CCircuitUnit* unit = ai->GetTeamUnit(m.id))
                reach = std::max(reach, unit->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND));
        }
        const float out = std::sqrt(raiderD) - reach * t.screenRangeFraction;
        ahead = std::clamp(out, t.screenAhead, std::max(t.screenAhead, t.escortLeash));
    }
    const Order wanted = raider >= 0 ? Order::ATTACK : Order::ADVANCE;
    if (wanted != s.order) {
        if (t.log > 0.f) ai->LOG("SQUAD: escort squad=%i label=%s %s->%s guns=%i raider=%i ahead=%.0f frame=%i",
            s.id, s.label.c_str(), battle_group::Name(s.order), battle_group::Name(wanted), allCount,
            raider >= 0 ? contacts[raider].id : -1, ahead, frame);
        s.order = wanted; s.orderFrame = frame;
    }
    s.target = raider >= 0 ? contacts[raider].id : -1;
    s.anchor = guns;
    s.rows.screen = ahead;
    s.rows.utility = ahead * .5f;
    s.rows.artillery = 0.f;
    Place(s, t, nullptr, 0.f, frame);

    if (t.log > 0.f && frame >= s.nextLog) {
        s.nextLog = frame + 20 * FRAMES_PER_SEC;
        ai->LOG("SQUAD: escort status squad=%i label=%s members=%u guns=%i near=%i gap=%.0f ahead=%.0f anchor=%.0f,%.0f centre=%.0f,%.0f frame=%i",
            s.id, s.label.c_str(), unsigned(s.members.size()), allCount, nearCount, std::sqrt(centre.SqDistance2D(guns)), ahead,
            guns.x, guns.z, centre.x, centre.z, frame);
    }
}

} // namespace circuit
