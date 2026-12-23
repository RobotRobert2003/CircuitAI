#pragma once
// Owner 2026-11-24: battle squads. The battle group's rules (D-430, Cent's
// control/group/BattleGroupController on smrt-test) for squads that script
// builds: the FRONT T2 artillery and bot squads (systems/production/
// front_arty_squad.as) and the T3 heavy wave (systems/production/heavy_wave.as).
// Script keeps what to build and when (rolls, compositions, gather deadlines,
// the lane goal); this controller owns the members once they are out:
//
//   ranks      screen (heavy soak) in front, utility (radar, jammer, flak) in
//              the middle, artillery at the back (kernel/SquadFormation.h)
//   orders     advance down the lane, attack, hold, withdraw, decided from the
//              local metal balance scaled by trade momentum (kernel/TradeMomentum.h)
//              and routed per rank with the battle group's delays and damping
//              (kernel/BattleGroup.h): a withdrawal moves the rear first while the
//              screen covers
//   artillery  each gun stands at its own height-aware reach from the target
//              (CRangedWorld::StandoffRange, util/WeaponReach.h)
//   membership a squad below break_size armed members joins a squad of its
//              template nearby or walks home and is released; two squads out of
//              a fight within merge_radius merge while they fit size_max
//   ghosts     an advance never steps the utility or artillery rows into the
//              reach of an armed ghost structure (as FrontArtySquad did)
//
// Units: one CRouteTask per squad (hold position, per-member routes); the
// member's task is claimed before the native ranged task (Military::AiMakeTask).
// Retreat, player orders and external control keep their owner.
//
// Cost: Update runs every UPDATE_FRAMES; each squad decides once per `period`.
// One decision is O(M log M + K + M x W + G) for M members, K contacts within
// threat_radius (one spatial query), W the StandoffRange steps per artillery
// member (3 at most) and G ghosts within ghost reach; merges are O(S) per squad
// for S squads. No engine query beyond unit positions, health and route orders.
// Templates: behaviour.json "squad_formations" (opt-in: no template, no squad).
#include "control/kernel/BattleGroup.h"
#include "control/kernel/SquadFormation.h"
#include "control/kernel/TradeMomentum.h"
#include "control/kernel/DefensiveGroup.h"
#include "AIFloat3.h"

#include <map>
#include <string>
#include <unordered_map>
#include <vector>

namespace Json { class Value; }

namespace circuit {
class CCircuitAI;
class CCircuitDef;
class CCircuitUnit;
class CMilitaryManager;
class CRouteTask;
class IUnitTask;
class CEnemyInfo;

struct BattleSquadTemplate {
    std::string name;
    std::vector<int> screen, utility, artillery;  // sorted def ids; unlisted types fall back by role
    std::vector<int> heavyPorc, ignoredCover;
    // Layout (elmos)
    float utilityAhead = 120.f, screenAhead = 140.f, spacing = 80.f, rowWidth = 480.f, rowDepth = 72.f;
    float rangeFraction = 0.95f, screenRangeFraction = 0.9f, minScreenDistance = 96.f;
    // Owner 2026-12-03: the screen holds this far outside an armed structure's reach while the
    // artillery outranges it (-1: off, the screen walks to its row).
    float porcHoldMargin = 64.f;
    // Owner 2026-12-03 ("pull back to the artillery when under heavy attack"): when the screen and
    // utility lose collapse_rate of their total HP per second (smoothed, deaths included), they
    // fall back onto the artillery row for collapse_seconds: the screen collapse_ahead in front of
    // the guns, the utility half that; the guns hold. Squads without artillery do not collapse.
    float collapseRate = 0.02f, collapseSeconds = 12.f, collapseAhead = 64.f;
    // Engagement
    float threatRadius = 1600.f, engageRadius = 2200.f, staticWeight = 1.5f;
    // Owner 2026-12-04 (Bismuth): an armed structure that outranges the squad's guns (not counting
    // Sharpshooter/Starlight) within engage_radius is attacked, whatever the balance, while the enemy
    // metal guarding it (armed units and other porc within outrange_assault_radius) is below
    // outrange_assault_ratio x the squad's armed metal (called off above 1.25 x). The screen and
    // utility keep their places ahead of the guns (no hold outside its reach). 0: off.
    float outrangeAssaultRatio = 1.f, outrangeAssaultRadius = 1000.f;
    float advantageEnter = 1.2f, advantageExit = 0.7f;
    // Movement
    float paceStep = 300.f, paceTolerance = 220.f, waitSeconds = 20.f, repath = 64.f, withdrawStep = 500.f;
    // Routing (seconds), as the battle group template
    float withdrawScreenDelay = 2.f, withdrawRearDelay = 0.f, advanceRearDelay = 0.f, attackRearDelay = 0.f;
    float orderMinSeconds = 4.f;
    // Owner 2026-11-25: order hysteresis (kernel/SquadFormation.h Settle)
    float withdrawConfirm = 2.f, withdrawHoldSeconds = 10.f, reenterFactor = 1.25f;
    // Trade momentum
    float momentumPrior = 600.f, momentumHalfLife = 120.f, momentumPress = 0.5f, momentumCaution = 0.5f, momentumFallBack = 0.4f;
    // Membership
    int breakSize = 2, sizeMax = 32;
    float mergeRadius = 1500.f, homeRadius = 1200.f;
    // Ghost porc
    float ghostMargin = 50.f, ghostMaxRange = 1500.f;
    float period = 1.f, log = 1.f;
    // Owner 2026-11-25: the chance a launched squad dives: it walks through the frontline toward
    // the enemy backline (script sets that goal), attacks economy first, ignores the balance
    // (no withdraw short of break-up) and the ghost hold. 0: never (the ordinary battle).
    float diveChance = 0.f;
    // Owner 2026-12-05: escort squads (Follow): the guarded units within follow_radius of the
    // squad are the anchor (else all of them); the screen steps toward an armed mobile enemy within
    // escort_radius of the guarded units, at most escort_leash ahead of them.
    float followRadius = 1500.f, escortRadius = 900.f, escortLeash = 400.f;
    // Owner 2026-11-29: the utility (radar, jammer, flak) and the artillery trail the screen's
    // actual place: a row never stands more than screen centre - trail along the axis, so fast
    // utility does not run past slow heavies to its target-relative slot (headless 11-29: vehicle
    // utility 800 elmos ahead of the Juggernauts in a fight). Negative: off (the planned slot).
    float utilityTrail = -1.f, artilleryTrail = -1.f;
    // Owner 2026-12-05 (T1 artillery: "bombard from 98% of their true max range with the screening
    // force close by; only retreat if a very large force is approaching which will overwhelm them"):
    //   overwhelm_ratio   > 0, squads with artillery: the order ignores advantage_enter/exit and trade
    //                     momentum: it withdraws only while the hostile value is at least this many times
    //                     its own, attacks (bombards) whenever a target is within engage_radius, else
    //                     advances; a withdrawal turns back below overwhelm_ratio / reenter_factor. 0: off.
    //   static_reach_margin >= 0: an armed structure adds to the hostile value only while its ground
    //                     reach + margin covers the artillery row (porc the guns outrange is a target,
    //                     not a threat). -1: off (every armed structure within threat_radius counts).
    //   screen_leash      >= 0, squads with artillery: the screen row never stands more than this far
    //                     ahead of where the guns actually are along the axis, so the fast screen does not
    //                     run to the fight slot while the guns are still driving up. -1: off.
    float overwhelmRatio = 0.f, staticReachMargin = -1.f, screenLeash = -1.f;
    // Owner 2026-12-12 (Daedalus ran ahead of the Myrmidons): 1 keeps artillery_trail on the guns while
    // screen_leash holds the screen (0: the leash alone, the guns keep their planned row; 12-06 rule).
    float leashTrailGuns = 0.f;
    // Owner 2026-12-05 ("when they retreat backwards for the potshots routine, it should only be 450-700
    // elmos backwards, and then return to in range of their targets"): withdraw_max > 0 makes a withdrawal
    // a bounded leg: the guns walk withdraw_min..withdraw_max elmos back from where they stood (the
    // heavier the threat, the longer), and once there (or after withdraw_hold_seconds) the squad decides
    // again: back into range of its target, or another leg while it is still outmatched. -1: off (the
    // anchor keeps stepping withdraw_step back for the whole hold).
    float withdrawMin = -1.f, withdrawMax = -1.f;
    // Owner 2026-12-06 (T1 artillery rework: "close to range, fire a salvo, withdraw 300-500 only if
    // overmatched; retreat only when enemies close in and can fire on them"). Squads with artillery:
    //   seek_radius        > 0: the target is the nearest armed enemy (seen, radar-identified or, with
    //                      ghost_target_seconds, a ghost structure) within this of the guns' centre, else
    //                      the nearest unarmed structure there; replaces the engage_radius pick around the
    //                      squad centre (the guns go looking for work instead of waiting for it). 0: off.
    //   target_memory_seconds > 0: a target that left radar and LOS keeps its last place this long, so the
    //                      squad finishes the approach and salvo instead of flipping attack/advance. 0: off.
    //   ghost_target_seconds > 0: ghost armed structures (last seen, out of radar and LOS) are targets, each
    //                      at most this long per squad, then left for ghost_ignore_seconds. 0: off.
    //   ghost_fire         1: the guns fire their RangedPolicy ghost_volleys at ghost porc in reach from the
    //                      squad route (CRouteTask::SetGhostVolleys). 0: off.
    //   mobile_reach_margin >= 0: an armed mobile adds to the hostile value only while a gun stands within its
    //                      ground reach + margin (enemies that can fire on the guns). -1: off (threat_radius).
    //   unfinished porc (CEnemyInfo::IsBeingBuilt, the 20 s build grace) never adds to the hostile value
    //                      while static_reach_margin is on: it cannot fire yet.
    //   stall_seconds      > 0: a launched squad whose guns moved under 96 elmos in this long while their
    //                      slots are farther than pace_tolerance re-sends every slot and logs "SQUAD: stall"
    //                      with each lagging member's state. 0: off.
    float seekRadius = 0.f, targetMemorySeconds = 0.f, ghostTargetSeconds = 0.f, ghostIgnoreSeconds = 120.f;
    float ghostFire = 0.f, mobileReachMargin = -1.f, stallSeconds = 0.f;
    //   sight_standoff     > 0: (owner 2026-12-12, Tartar Steppe AI 9: a dive's 4 Mammoths stood 585 elmos from a
    //                      wind turbine they could not see, sight 510, and never fired for 96 s) a squad with no
    //                      artillery whose aim is not in our LOS holds its screen no farther than the shortest
    //                      screen sight minus this many elmos, so it walks in until it sees and fires. 0: off.
    float sightStandoff = 0.f;
    //   true_reach         1: (owner 2026-12-06, Entrenched Plains: 4 Shellshockers hung just outside reach)
    //                      every reach test of the squad is the engine's height-aware reach between the two
    //                      actual positions (util/WeaponReach.h: longer downhill, shorter uphill), not the
    //                      def's flat range: an enemy adds to the hostile value only while a gun stands in its
    //                      true reach + mobile/static_reach_margin (0: exactly in range to fire), and a fire_first
    //                      member is in reach of a target by its own true reach x range_fraction. 0: flat ranges.
    float trueReach = 0.f;
    //   fire_first         1: (owner 2026-12-06, Entrenched Plains: guns re-spaced under fire instead of
    //                      shooting) a screen or artillery member with an identified ground enemy inside its
    //                      weapon reach is held where it stands and fires: an ATTACK order on a structure
    //                      (the squad's aim first), priority fire (SET_TARGET) on a mobile, and no formation
    //                      slot until nothing is in reach. Not while withdrawing or walking home. 0: off.
    //   fire_approach      > 0: an artillery member with nothing in reach walks (one engine ATTACK) to the nearest
    //                      enemy it outranges within reach + fire_approach, structure or mobile, seen or on radar,
    //                      the squad's target first, unless a seen armed structure covers the spot it would fire
    //                      from ("stalled almost in range"; Delta Siege Dry 12-06: Barrages idle by radar Thugs).
    //   fire_hold_seconds  the ATTACK order's timeout; a held member's order is renewed after this long.
    float fireFirst = 0.f, fireApproach = 0.f, fireHoldSeconds = 20.f;
    // Owner 2026-12-16 (Rock Jungle AI 11 Arquebus 2810: held 21-22 min on targets terrain blocked):
    //   fire_line_check  a flat-trajectory gun (CBattleAnalysis::IsFlatShot) is held only on a target its straight
    //                    shot clears from where it stands; a blocked target in reach gets a walk to the nearest stand
    //                    within fire_stand_move with a clear shot inside range_fraction of its true reach, else the next
    //                    target. 0 = old rule (reach only).
    //                    fire_stand_mobile (0/1, default 0): also walk to a stand for a blocked mobile target; off, a
    //                    blocked mobile is skipped (its block is usually brief and the walk runs the gun forward).
    float fireLineCheck = 1.f, fireStandMove = 400.f, fireStandMobile = 0.f;
    // Owner 2026-12-06 (AI 13 Thanatos/Arquebus and AI 8 Daedalus/Myrmidon groups spent their walk to the front
    // re-taking formation slots): every battlegroup moves forward or back as a group with long orders, and
    // minor corrections are rare.
    //   correction_seconds  a member's slot is re-sent only for a change of the group's order, a step forward of
    //                       at least repath (move_lead / 2 while it leads), or a step back of at least group_step;
    //                       any other change (sideways, a few elmos) waits this long after its last order. 0: off.
    //   move_lead           while advancing with no target, each member's order is this far ahead of its slot
    //                       (never past the goal, never into armed ghost reach), so it walks on between steps.
    //   group_step          the smallest step back that is sent at once.
    float correctionSeconds = 15.f, moveLead = 600.f, groupStep = 150.f;
    // Owner 2026-12-16 (Salt Reef 12-15, AI 14 Artillery Screen: each gun got a MOVE every 2-3 s from three
    // movers, drove ~10 km and gained under 1.1 km in 10 minutes, a quarter of its goals on ridges tanks
    // cannot climb). Artillery battlegroup levers, all 0 = the old behaviour:
    //   squad_guns        1: the squad alone moves its members: the route task's solo artillery micro (spam
    //                     retreat, snipe, lock, keep-weapon-range kiting) is off for them; it still fires on
    //                     unidentified radar dots and ghost porc in reach (no moves), and its "resume" never
    //                     re-sends a slot (the squad does).
    //   aim_lock_seconds  > 0: the squad's aim is kept this long while that contact is still near the guns
    //                     (not re-picked every decision); an outrange assault or a shelled charge still wins.
    //   facing_deadband   degrees: the formation turns toward its aim only when the bearing moved more than this.
    //   fire_lock         1: fire_first keeps a member's target while it stays in reach (the squad's own aim
    //                     still takes over), priority fire on a mobile without a STOP, and walk-in ATTACKs only
    //                     toward structures, never after mobiles.
    //   fire_state_seconds the fire-at-will order is repeated this often per member (0: once).
    //   reachable_slots   1: a slot the member's own move type cannot reach (steep cell, closed pocket, other
    //                     area) is moved to the nearest reachable ground within 320 elmos, else not sent.
    float squadGuns = 0.f, aimLockSeconds = 0.f, facingDeadband = 0.f, fireLock = 0.f, fireStateSeconds = 15.f, reachableSlots = 1.f;  // reachable_slots: on for every battlegroup (owner 12-16)
    // Owner 2026-12-18 fire_hold_ground (headless Forge: Artillery Screen guns spent 4-11% of their time moving or
    // standing with a seen enemy inside their weapon range and not firing; most had priority fire on it while they
    // kept walking to their slot under fire_lock): 1 = a gun with a seen (LOS or radar) ground enemy inside its full
    // true reach is not moved. It stops where it stands and fires (priority fire on a mobile, ATTACK on a structure),
    // also on a target between range_fraction and 100% of its reach; its slot is sent again only once nothing is in
    // reach. Pull-backs (withdraw) and walking home still move it.
    float fireHoldGround = 0.f;
    // Owner 2026-12-16 (Rock Jungle AI 13: an Artillery Screen of 9 Blitz and 13 more aimed for 9 minutes at
    // targets across a lake reachable only by a bypass twice as long, and stood on its own shore):
    //   max_detour        a target, seek pick, ghost or remembered aim whose land route from the squad (its least
    //                     capable ground move type, lane grid) is over max_detour x the straight line is not aimed
    //                     at (it still counts as a threat while it reaches the guns). 0: off.
    //   detour_min_distance  ...only when the straight line is over this and over the squad's longest ground reach
    //                     (a target that near is fought anyway).
    //   detour_refresh    the squad's land distance field is rebuilt once its members moved this far (elmos), or
    //                     after 20 s. One Dijkstra on the 64-elmo lane grid per rebuild.
    float maxDetour = 1.75f, detourMinDistance = 600.f, detourRefresh = 256.f;  // on for every battlegroup (owner 12-16)
    // Owner 2026-12-16 retreat by land (Rock Jungle: a broken pair walked home at a cliff for 4.7 min):
    //   retreat_route     1: a withdrawal step, leg, walk home or pull out of shelling goes where the land route
    //                     home goes (the lane grid, least capable ground class; all-terrain squads skip it) when the
    //                     straight point is closed, gains under half its length home by land, or is reached from
    //                     the squad only by a route over max_detour x its length. 0: straight, as before.
    float retreatRoute = 1.f;
    // Owner 2026-12-16 (Tartar Steppe, AI 8 TECH t3 rush: 5 Daedalus + 5 Myrmidons sat 4+ minutes in mid lane
    // in "attack" on contacts up to engage_radius 2,800 away, beyond the Myrmidons' reach, the formation turning
    // on each re-pick, and inched ~90 elmos per order as the screen leash and the gun trail pinned each other).
    // All off by default:
    //   hunt              1: the squad has no lane: its goal is the nearest valid enemy to its guns (seen, radar
    //                     identified or ghost structure; not air, not in the sea, not a mobile costing
    //                     hunt_spam_cost metal or less), held until it is gone or hunt_hold_seconds passed; with
    //                     none known, the script goal. O(contacts + ghosts) only when a new one is picked.
    //   engage_reach      >= 0: with artillery, a contact makes the squad attack only within the guns' longest
    //                     ground reach x range_fraction + engage_reach (else it advances to its goal); the aim
    //                     lock holds an aim only inside that reach too. -1: engage_radius as before.
    float hunt = 0.f, huntSpamCost = 150.f, huntHoldSeconds = 60.f, engageReach = -1.f;
    // Owner 2026-12-16 later: no_retreat 1 = the squad never withdraws, whatever it meets (balance, momentum,
    // overwhelm or shelling by guns beyond its reach): a withdraw becomes attack (a target in reach) or advance.
    // A broken squad (break_size) still walks home.
    // guns_hurt_seconds > 0 (with no_retreat): an artillery member damaged within this many seconds is the one
    // reason to withdraw: a bounded leg (withdraw_min..max) walked to its end, then the squad presses on again.
    // guns_hurt_tanky_health > 0: a gun with at least this max health (tanky artillery: Daedalus, Myrmidon) is not
    // counted, so a squad of only such guns never pulls back. 0: every gun counts.
    // Owner 2026-12-18: guns_hurt_fraction > 0: the light guns (below guns_hurt_tanky_health) must lose this share
    // of their combined max health within guns_hurt_seconds (damage, deaths counted at their last health; repair
    // does not offset) before the squad pulls back; 0: any hit on a light gun. guns_hurt_leg > 0: that pull-back
    // is this many elmos (a short step, not withdraw_min..max), and no_retreat squads skip the shelled pull-out.
    float noRetreat = 0.f, gunsHurtSeconds = 0.f, gunsHurtTankyHealth = 0.f, gunsHurtFraction = 0.f, gunsHurtLeg = 0.f;
    // Opt-in defensive movement; all tuning remains in behaviour.json.
    float brushAngle = 0.65f, brushSeconds = 14.f, brushLoss = .2f, brushHurt = .65f;
    float repairDone = .995f, repairBehind = 500.f, heavyMargin = 100.f, guardRadius = 500.f;
    // Owner 2026-12-18 (All That Simmers: AI 0's 9 Demons peeled at 38.8k vs 10.2k metal after one death, then
    // walked home at 34k vs 2.6k until nanos had them back at 90%): own = cost x health of the armed members,
    // enemy = armed ground metal (mobile and static) near the site.
    //   cut_hold_ratio > 0: own >= ratio x enemy, a pass does not peel for brush_loss, only for brush_hurt.
    //   repair_skip_ratio > 0: own >= ratio x enemy and median health >= repair_skip_health, repair ends at
    //       once (no wait for repair_done) and the repair rally is not pushed home by enemy guns.
    // 0: off (the old pass and repair rules).
    float cutHoldRatio = 0.f, repairSkipRatio = 0.f, repairSkipHealth = .75f;
    float breakthroughRatio = 1.8f, commanderPriority = .25f;
    // Owner 2026-12-06 (two defense battlegroups: with commander = intercept, without = brush guard):
    // brush_any_tier 1 on the brush_guard template admits a growing no-commander push of any tier
    // (T2/T3 included). 0: the old pure-T1 admission. A commander in the force never makes it a brush push.
    float brushAnyTier = 0.f;
    // Owner 2026-12-18 (White Fire Remake: AI 15 was overrun by a T2 push): brush_min_metal > 0 also admits a
    // no-commander push of at least brush_min_metal_count units whose metal reaches brush_min_metal, so a few
    // T2 tanks count as a push before there are minimum (BrushMinEnemies) of them. 0: count only.
    float brushMinMetal = 0.f, brushMinMetalCount = 3.f;
    // Owner 2026-12-06 (Swirly Rock: AI 15's brush guard peeled before a single shot, then sat in repair):
    // brush_exchange 1 = a brush pass trades fire: the sweep runs its whole arc (brush_angle) or brush_seconds
    // with the majority's 98% true-range anchor, rather than peeling at the first majority volley; it still
    // peels on brush_loss/brush_hurt. Targets standing under heavy porc (heavy_porc list, height-aware true
    // reach) are skipped so the arc is not blocked before it starts. 0: the old behaviour.
    float brushExchange = 0.f;
    // Owner 2026-12-07 (Tartar Steppe: 290- and 86-unit Brush Guards re-sent the same MOVE to every unit every
    // ~0.5 s, ~45,000 AI orders/min; "a full redesign of the brush guard movement orders to seek out enemies and
    // cap non-engagement moves at 1 per 10 seconds. Engagement moves are orders issued to all brush guard armies
    // that bring it in range of enemy units or enemy static, a solid block of movement commands directed towards
    // such enemy positions"). move_cap_seconds > 0 switches Brush Guard / Frontline Assault / Idle Sweep squads
    // (defense 2-4) to that model (DefensiveSquads.cpp SeekDefense):
    //   - the target is the nearest known enemy (seen, radar-identified, or a ghost structure) within
    //     seek_radius of the group (or engage_radius of its pressure site), heavy-porc-covered ones skipped;
    //   - engaging, every hull gets one MOVE to its own firing slot at range_fraction of its reach on our side
    //     of the target, all in the same decision (the block). A hull's engagement order is re-sent only for a
    //     new target, a target that moved, or a hull knocked off its slot, at most every engage_move_seconds;
    //   - every other move (gather, travel to the site or down the lane, retreat after losses, repair rally,
    //     guard) is one long MOVE per hull at most every move_cap_seconds; the route task's idle retry waits
    //     as long. 0: the old paced brush pass.
    float moveCapSeconds = 0.f, engageMoveSeconds = 2.f;
    // Owner 2026-12-11: "the micro movements to space battlegroups should be limited to 1 per 10 seconds,
    // although the attacking movement orders should go at normal rate". A Commander Intercept (defense 1) hull's
    // non-engagement order waits intercept_move_cap_seconds after its last one; its engagement orders (fan slots
    // within reach of the commander, dodges) keep the normal rate. 0: uncapped (the old intercept).
    float interceptMoveCapSeconds = 0.f;
    // Owner 2026-12-07 (same thread): "make sure their retreat is no further than 300 elmos behind that lane's
    // frontline porc so that they can respond, and continue to seek trading engagements to enemy units that
    // step beyond the enemy's frontline porc protection". With move_cap_seconds:
    //   retreat_porc_behind >= 0: a retreat/repair rally never lies more than this behind our most forward
    //       armed structure in the lane (own finished armed statics within porc_lane_width of the home->site
    //       line), measured along that line. -1: off.
    //   enemy_porc_margin >= 0: Brush Guard (not Frontline Assault) targets only enemies standing, with their
    //       firing slot, outside the ground reach + this margin of every known heavy porc (the template's
    //       heavy_porc list, live or ghost; owner 2026-12-07: Pulsar, Bulwark, Bastion, Persecutor, Rattlesnake,
    //       Eviscerator). Heavy porc itself is not a target; other porc and units under it are. -1: off.
    float retreatPorcBehind = -1.f, porcLaneWidth = 1200.f, enemyPorcMargin = -1.f;
    float interceptPatrolSeconds = 600.f, interceptPatrolRadius = 120.f;
    // Owner 2026-12-18 (Moonshine arena: a vehicle FRONT's whole intercept ended "patrol over" one second after
    // launch because no Stout could stand exactly on the hill where the commander stopped, the spot the human's
    // commander reached at 15%): the intercept keeps its commander target while a member can reach a point
    // within this many elmos of it. 0 = the exact spot (the old rule). Lever intercept_reach_radius.
    float interceptReachRadius = 0.f;
    // Owner 2026-12-19 (Moonshine replay-copy arena: the human's commander held its hill about 1,200 elmos behind
    // its Centurions, so no attacker stood within the contact radius of it and no Commander Intercept ever
    // opened): the escorts that make a commander an intercept target are counted within this radius of it.
    // 0 = the script's contact radius (the old rule). Read from the commander_intercept template. Lever
    // intercept_contact_radius.
    float interceptContactRadius = 0.f;
    float interceptFan = 1.55f;
    // Owner 2026-12-06 (Forge: intercept hulls stood still in the commander's D-gun line): in range of the
    // commander each hull strafes sideways by intercept_dodge elmos, switching side every
    // intercept_dodge_seconds (staggered per hull), keeping SET_TARGET on the commander; every
    // intercept_attack_cycle seconds it also gets a real ATTACK on the commander for intercept_attack_seconds,
    // then its MOVE slot is re-sent. 0: off.
    float interceptDodge = 0.f, interceptDodgeSeconds = 3.f;
    float interceptAttackCycle = 0.f, interceptAttackSeconds = 2.5f;
    // Owner 2026-12-15 (All That Simmers: the intercept lost sight of the commander and nobody went to look):
    // while the intercept's commander is out of our LOS, the intercept_spotters scout/raider members nearest his
    // last sighting each move to intercept_spotter_sight x their own sight radius of it, at once (no move cap).
    // 0: off.
    float interceptSpotters = 0.f, interceptSpotterSight = .8f;
    // Owner 2026-12-09 (Glacial Gap: FRONT battlegroups stood in the sea band for 10 minutes, ~230 hulls died in
    // the water): sea_depth > 0 makes ground deeper than this (elmos below sea level) "the sea" for land-only hulls.
    // Land-bound groups (most armed hulls neither amphibious, hover nor ship) ignore contacts standing in the sea
    // (targets, threat counts, Brush Guard openings) and never get a slot there: a slot in the sea walks back
    // toward the hull, then toward base, to the first dry reachable ground, else the hull keeps its last order.
    // Any group's Commander Intercept treats a commander in the sea like an underwater one. A defensive site no
    // land member can reach becomes a hold where the group stands. 0: off.
    float seaDepth = 10.f;
    // Owner 2026-12-14 (Rock Jungle AI 14: a gathering Commander Intercept and the Artillery Screen sat for
    // minutes while Sheldons outside their reach shelled them; "artillery under fire should be engaged/charged,
    // not sat in"). A hit on a member from an enemy beyond that member's reach (an unarmed member: beyond
    // shelled_unarmed_reach; an unseen shooter: where its weapon range puts it) is a shell. Shells within the last
    // shelled_window seconds, the first of them shelled_seconds ago or more, make the squad shelled:
    //   a launched ordinary squad charges the nearest shooter while the enemy metal round it (GuardMetal within
    //     outrange_assault_radius, the shooter included) is below shelled_charge_ratio x its armed metal, else it
    //     withdraws to shelled_margin outside the shooters' shown reach (not "home reached, stay put");
    //   a squad still held at its rally (Commander Intercept / Brush Guard before the go) moves its rally to
    //     shelled_margin outside the shooters' reach once shelled for shelled_pull_seconds (script launches it
    //     earlier when its strength allows: BattleSquadShelled).
    // A charge or pull stands at least shelled_step_seconds before the squad re-decides. 0 shelled_seconds: off.
    float shelledSeconds = 0.f, shelledWindow = 10.f, shelledPullSeconds = 12.f, shelledStepSeconds = 15.f;
    float shelledChargeRatio = 1.5f, shelledMargin = 150.f, shelledUnarmedReach = 600.f;
    // Owner 2026-12-18 (Forge AI 15 Artillery Screen: 4 Starlight + 4 Ambassador dithered ~6 min; a screen tank hit by
    // a Rocketeer from 712 counted as outranging fire though our Ambassadors reach 1,300, and a hit from ~5,400 with no
    // seen shooter sent the whole group 4,800 elmos to the map edge). All 0 = off (the old rules):
    //   shelled_by_guns    1: a hit is a shell only when the shooter stands beyond the true (height-aware) reach of the
    //                      squad's longest gun from the guns' centre; a seen shooter inside it becomes the guns' aim
    //                      (fired on from range_fraction of their reach) for shelled_window seconds.
    //   shelled_max_reach  a hit from farther than this (strategic artillery: LRPC class), or from an unseen spot
    //                      farther than seek_radius from the guns, is neither a shell nor a charge target.
    //   gun_line_hold      1: attacking, the gun line (anchor) stays where it is while the aim is within the nearest
    //                      gun's stand-off of it; it moves to a new aim at most once per correction_seconds.
    //   join_radius        a member farther than this from the squad's last centre is still joining (a recruit
    //                      walking from its factory): it gets its slot and walks there, but does not count in the
    //                      centre, the guns' spots, own value, the advance pace, the stall check or the rows' trail.
    float shelledByGuns = 0.f, shelledMaxReach = 0.f, gunLineHold = 0.f, joinRadius = 0.f;
    // Owner 2026-12-06 lane reserve (control/group/ReserveSquads.cpp; script systems/combat/lane_reserve.as):
    //   listed_artillery_only 1: only the template's "artillery" list is the artillery rank (the role-arty fallback
    //                      puts other guns in the screen), so only those guns go to the back on a snipe.
    //   reserve_alert      an armed mobile ground enemy within this of the post or a front porc is a threat to it.
    //   reserve_leash      a threat farther than this from the post is counted but not chased.
    //   reserve_calm_seconds a lost threat (out of radar and LOS) is pushed at its last place this long.
    //   snipe_radius       enemy static artillery within this of the post can be sniped...
    //   snipe_leash        ...when a listed gun's 98% true-reach stand is within this of the post...
    //   snipe_min_range    ...and it is role artillery or its ground reach is at least this.
    float listedArtilleryOnly = 0.f;
    float reserveAlert = 1000.f, reserveLeash = 1800.f, reserveCalmSeconds = 4.f;
    float snipeRadius = 2600.f, snipeLeash = 1200.f, snipeMinRange = 700.f;
    // Owner 2026-12-06 lane reserve advance: "If the opposing enemies in the lane are in a state of full collapse (all
    // porc destroyed, enemy units destroyed) and the lane reserve has grown to at least 20 units, then the lane reserve
    // can push down the lane until it meets resistance of 80% of its metal value, then withdraw."
    //   collapse_size      at least this many members (0: no advance).
    //   collapse_band      the lane is clear when no armed enemy static (seen or ghost) and no armed mobile ground enemy
    //                      (seen or radar) lies within this of the lane line (script's BattleSquadReserveLane).
    //   collapse_check_seconds the clear-lane scan runs this often while the reserve holds.
    //   collapse_resist    advancing, it withdraws once armed enemy metal x health within collapse_scan of its centre
    //                      (statics x static_weight) reaches this share of its own metal.
    //   collapse_scan      that resistance radius around the reserve's centre.
    //   collapse_step      the advance anchor runs this far ahead of the reserve's progress along the lane.
    //   collapse_cooldown_seconds after a withdrawal (or a call home) it does not advance again for this long.
    float collapseSize = 20.f, collapseBand = 1500.f, collapseCheckSeconds = 5.f;
    //   collapse_base_skip the clear-lane scan leaves out the last this-many elmos of the lane (the enemy's base core):
    //                      its defences are the resistance the advance stops at, not a reason never to start.
    float collapseResist = .8f, collapseScan = 1800.f, collapseStep = 700.f, collapseCooldownSeconds = 90.f;
    float collapseBaseSkip = 1500.f;
};

class CBattleSquads {
public:
    CBattleSquads(CCircuitAI* ai, CMilitaryManager* military);

    // Load time: behaviour.json "squad_formations". O(T x U) for T templates, U listed units.
    void ReadConfig(const Json::Value& root);
    bool HasTemplate(const std::string& name) const { return TemplateIndex(name) >= 0; }

    // Script API. A squad holds at `rally` until Launch.
    int Create(const std::string& tmpl, const std::string& label, const springai::AIFloat3& rally);
    bool Add(int squad, CCircuitUnit* unit);
    bool Launch(int squad);
    bool SetGoal(int squad, const springai::AIFloat3& goal);
    // Owner 2026-12-19: script owns the rally of a squad that has not launched (false once launched).
    bool SetRally(int squad, const springai::AIFloat3& rally);
    // Owner 2026-12-05: the squad escorts `unit`, which stays outside the squad (its own task keeps
    // moving and firing it); the squad stands in front of its escorted units and goes where they go,
    // released once every one of them is gone. Followed units of one squad are a set. O(F).
    bool Follow(int squad, CCircuitUnit* unit);
    // Live followed units, -1 when the squad no longer exists. O(F).
    int Following(int squad) const;
    bool Follows(int squad, int unitId) const;
    bool Release(int squad, const char* why);
    // Owner 2026-12-07 (air emergency battlegroup): one member leaves the squad; its task is left as it
    // is for the caller to replace. During Update (a script callback from a decision) the member is only
    // tombstoned (id -1) and pruned by the next decision, so the decision loop never sees an erase. O(M).
    bool Remove(int squad, int unitId);
    // The squad's route for a member (null when the unit is in no squad). O(1) expected.
    IUnitTask* TaskFor(CCircuitUnit* unit);
    int SquadOf(int unitId) const;
    // Live members, -1 when the squad no longer exists.
    int Size(int squad) const;
    int Armed(int squad) const;
    // A live armed member's id (the screen or artillery first joined), else any member, -1 none:
    // script reads the lane goal from it.
    int AnyMember(int squad) const;
    // The order (battle_group::Order as int), -1 when the squad no longer exists.
    int OrderOf(int squad) const;
    // Owner 2026-11-25: 1 diving, 0 ordinary battle, -1 gone.
    int DiveOf(int squad) const;
    // Owner 2026-11-25: lane choice (script systems/combat/battle_squads.as). The squad's armed
    // metal x health at its last decision (-1: gone); the armed enemy metal x health within
    // `width` of a lane path (seen mobiles x1, seen and ghost structures x staticWeight: the
    // land porc plus the army on it); our other launched squads' value within `width` of it.
    // O(P x K_p) for P path points and K_p contacts near each, deduplicated; O(P x S) for squads.
    float Value(int squad) const;
    float PathEnemy(const std::vector<springai::AIFloat3>& path, float width, float staticWeight);
    float PathFriends(const std::vector<springai::AIFloat3>& path, float width, int exceptSquad) const;

    // Manager hooks.
    void Update();
    void TaskRemoved(IUnitTask* task);
    void UnitDestroyed(CCircuitUnit* unit, int frame);
    void EnemyKilled(int attackerId, float metal, int frame);
    void PressureHit(CCircuitUnit* victim, CEnemyInfo* attacker, bool killed);
    // Owner 2026-12-14: a hit on a squad member (shelled_*). `from` is the shooter's known or estimated
    // position (-1 x when unknown). O(1) expected, the squad's shell list bounded by SHELL_MAX.
    void ShellHit(CCircuitUnit* victim, int attackerId, const springai::AIFloat3& from);
    // Seconds the squad has been shelled (0 not shelled, -1 gone). O(H) for H recent shells.
    int Shelled(int squad);
    void PressureDead(int enemyId);
    std::string Pressure(const springai::AIFloat3& home, const springai::AIFloat3& enemy,
        float boundary, float radius, int sustain, int minimum);
    int CommanderState(int target, const springai::AIFloat3& home, const springai::AIFloat3& enemy,
        float boundary, float radius);
    bool Defense(int squad, int mode, int target, const springai::AIFloat3& site);
    int DefenseState(int squad) const;
    bool ControlsDefensiveFire(const CCircuitUnit* unit) const;
    // Owner 2026-12-07: the unit is a member of a squad and still on that squad's route (the squad
    // places and holds it; CEngageMicro leaves it alone). O(1).
    bool Owns(const CCircuitUnit* unit) const;
    int ArtilleryNear(const springai::AIFloat3& site) const;
    springai::AIFloat3 Position(int squad) const;
    int RepairTarget(int squad) const;
    bool HeavyPorc(const springai::AIFloat3& point, float margin);
    // Owner 2026-12-09 sea rule (sea_depth). O(1) except DryPoint, up to ~1,900 elevation lookups when the point is wet.
    static bool SeaCapable(const CCircuitDef* def);
    bool InSea(const springai::AIFloat3& point, float depth) const;
    float SeaDepthAny() const;
    bool DryPoint(CCircuitUnit* unit, springai::AIFloat3& point, float depth);
    // Owner 2026-12-06 lane reserve (ReserveSquads.cpp): the squad parks at `post` (behind the furthest front porc,
    // inside our jammer), guards the `porc` positions (furthest first) and the post, pushes armed mobiles that come
    // within reserve_alert of them back from 98% of each member's true reach, then returns; with no such threat its
    // listed guns snipe enemy static artillery that reaches a front porc, the rest screening in front of them.
    // porcValue: the metal of the guarded porc (it fights beside the reserve). O(P) for P porc (at most 32).
    bool Reserve(int squad, const springai::AIFloat3& post, std::vector<springai::AIFloat3>&& porc, float porcValue);
    // The lane the reserve may advance down once it is clear (collapse_*): from the front porc toward the enemy, at
    // most 32 points. Empty: no advance. O(L).
    bool ReserveLane(int squad, std::vector<springai::AIFloat3>&& lane);
    // 0 hold at the post, 1 push, 2 snipe, 3 outnumbered (holds at the post and fires), 4 advance down a clear lane,
    // 5 withdraw to the post, -1 gone or not a reserve.
    int ReserveMode(int squad) const;
    // Owner 2026-12-16 circuitous routes (max_detour): the squad's land route length to `point` from its nearest
    // member (its least capable ground move type on the lane grid), -1 no land route, -2 cannot tell (gone, flying
    // or water squad, no grid). Detour: that route over the straight line from the same nearest member, -1 no
    // route, 0 cannot tell. O(N log N) when the squad's field is stale, else O(M).
    float RouteLength(int squad, const springai::AIFloat3& point);
    float Detour(int squad, const springai::AIFloat3& point);

    static constexpr int UPDATE_FRAMES = 15;

private:
    using Rank = squad_formation::Rank;
    struct Member {
        int id = -1;
        Rank rank = Rank::SCREEN;
        springai::AIFloat3 sent = springai::AIFloat3(-1.f, 0.f, -1.f);
        springai::AIFloat3 sentNext = springai::AIFloat3(-1.f, 0.f, -1.f); // paired Brush MOVE continuation
        int fireFrame = -100000;
        int sentFrame = -100000;  // owner 2026-11-29: when its slot was last sent (displaced-member resend)
        int joined = 0;  // frame it joined (the loss log's field life)
        int countedPass = -1; // fired census epoch, no per-member set search
        int enteredPass = -1; // starting cohort; reinforcements cannot dilute losses
        std::vector<std::pair<int,int>> reloads; // ground weapon index -> last own reload frame
        int passSlot = -1; // fixed while brushing; recruitment/deaths do not reflow survivors
        int attackUntil = -1; // commander intercept: end frame of its current real ATTACK window
        // owner 2026-12-06 fire_first: what the squad holds this member to fire on, and since when
        int fireTarget = -1, fireOrder = -100000;
        bool fireHeld = false, fireApproach = false;
        int fireStandTarget = -1, fireBlockLog = -100000;   // owner 2026-12-16 fire_line_check
        springai::AIFloat3 fireStand = springai::AIFloat3(-1.f, 0.f, -1.f);
        // owner 2026-12-06 group moves: the squad order and the lead its slot was last sent with
        battle_group::Order sentOrder = battle_group::Order::NONE;
        float sentLead = 0.f;
        // owner 2026-12-07 move cap (move_cap_seconds): last non-engagement / engagement order of this member
        int lastIdleMove = -100000, lastEngageMove = -100000, sentTarget = -1;
        bool sentEngage = false;
        bool joining = false;   // owner 2026-12-18 join_radius: still walking in from its factory
        float gunHp = -1.f;     // owner 2026-12-18 guns_hurt_fraction: a light gun's health at the last decision
    };
    struct Squad {
        int id = -1, tmpl = -1;
        std::string label;
        std::vector<Member> members;
        CRouteTask* route = nullptr;
        bool launched = false, homeward = false, reforming = false, entryPlanned = false, entryComplete = false, passSwept = false;
        int ordersEngage = 0, ordersMove = 0;   // move cap: orders sent since the last brush log line
        int porcFrontFrame = -100000; float frontProgress = -1.f;  // move cap: own lane porc front (cached 10 s)
        springai::AIFloat3 rally, goal = springai::AIFloat3(-1.f, 0.f, -1.f);
        springai::AIFloat3 anchor = springai::AIFloat3(-1.f, 0.f, -1.f);
        springai::AIFloat3 reformGoal = springai::AIFloat3(-1.f, 0.f, -1.f);
        squad_formation::Rows rows;
        ranged::Point forward{1.f, 0.f};
        battle_group::Order order = battle_group::Order::NONE;
        int orderFrame = -1, nextFrame = 0, nextLog = 0, waitSince = -1, target = -1;
        bool ghostHeld = false;
        bool dive = false;       // owner 2026-11-25: rolled at launch (dive_chance)
        bool sightPulled = false;   // owner 2026-12-12: the screen is held inside its sight (sight_standoff); log edge only
        bool escort = false;     // owner 2026-12-05: Follow made it an escort squad
        std::vector<int> follow; // owner 2026-12-05: the units it escorts (not members)
        trade::Ledger trades;
        float momentum = 0.f, own = 0.f, hostile = 0.f;
        int created = 0;
        int withdrawStreak = 0;  // consecutive withdraw wishes (Settle)
        int homeSince = -1;      // owner 2026-12-08: a momentum fall-back reached home_radius at this frame
        // Owner 2026-12-05: the current bounded withdrawal leg (withdraw_max): where the guns stood, the
        // way home and how far.
        springai::AIFloat3 legFrom = springai::AIFloat3(-1.f, 0.f, -1.f);
        ranged::Point legDir{0.f, 0.f};
        float legDist = 0.f;
        std::vector<std::pair<int, float>> gunLoss;   // owner 2026-12-18 guns_hurt_fraction: (frame, light-gun health lost)
        springai::AIFloat3 legEnd = springai::AIFloat3(-1.f, 0.f, -1.f);  // owner 2026-12-16: the leg's end by land
        int retreatLog = -1;   // owner 2026-12-16: the next frame a land retreat may be logged
        // Owner 2026-12-06: the remembered target (target_memory_seconds): place, armed structure reach, id, frame seen.
        springai::AIFloat3 memPos = springai::AIFloat3(-1.f, 0.f, -1.f);
        float memReach = 0.f; int memId = -1, memFrame = -1;
        // Owner 2026-12-06: ghost targets taken (ghost id, first frame aimed, frame it is left until), bounded by
        // the ghosts near the squad; pruned once left past their ignore window.
        struct GhostAim { int id, since, until; };
        std::vector<GhostAim> ghostAims;
        // Owner 2026-12-06: stall check (stall_seconds): where the guns stood and since when.
        springai::AIFloat3 stallPos = springai::AIFloat3(-1.f, 0.f, -1.f);
        int stallFrame = -1;
        int lockId = -1, lockFrame = -1;   // owner 2026-12-16 aim_lock_seconds: the locked aim and since when
        int huntId = -1, huntFrame = -1;   // owner 2026-12-16 hunt: the enemy the squad marches on and since when
        int huntSkip = -1;                 // the last hunted enemy given up (reached, or a ghost never found), not re-picked next
        springai::AIFloat3 huntPos = springai::AIFloat3(-1.f, 0.f, -1.f);
        int rowShiftLog = -1;              // owner 2026-12-16: next frame a row shift may be logged
        int assaultPorc = -1;    // owner 2026-12-04: the outranging structure this squad is assaulting
        int assaultSince = -1;   // frame the assault began (held at least 10 s unless the structure dies or is heavily guarded)
        // Owner 2026-12-03: the front's (screen + utility) HP at the last decision, HP of front members
        // lost since, the smoothed loss rate (share of front HP per second) and the collapse end frame.
        float frontHp = -1.f, frontDeaths = 0.f, lossRate = 0.f; int frontFrame = -1, collapseUntil = -1;
        int defense=0, focus=-1, guarding=-1, phaseFrame=-1, passSize=0, passLost=0;
        int defenseState=0; // 1 heavy porc blocks, 2 repairing, 3 guarding, 4 assault fighting, 5 assault seeking
        int unreachableSince=-1; // Intercept: 6 patrols inaccessible target, 7 timed out
        bool focusUnderwater=false; // Intercept: the commander is under water (no target, shore patrol)
        defensive::Phase phase=defensive::Phase::GATHER;
        ranged::Point arcBack{1.f,0.f};
        float arcAngle=0.f, arcSign=1.f;
        float swipeStartAngle=0.f;
        springai::AIFloat3 peelTarget;
        float peelRadius=0.f;
        float peelDistance=0.f;
        ranged::Point travelDirection{};
        float slowestSpeed=0.f;
        int firedCount = 0;
        int passFrame = -1;
        int passFormation = 0; // includes utilities, frozen at pass entry
        // Owner 2026-12-06 lane reserve (Reserve): the post, the guarded porc (furthest first), their metal, the mode.
        bool reserve = false;
        springai::AIFloat3 post = springai::AIFloat3(-1.f, 0.f, -1.f);
        std::vector<springai::AIFloat3> porc;
        float porcValue = 0.f;
        int reserveMode = 0, reserveFrame = -1;
        // Advance down a collapsed lane (collapse_*): lane line, progress along it, cooldown, next clear-lane scan.
        std::vector<springai::AIFloat3> lane;
        bool advancing = false, withdrawing = false;
        float laneProgress = 0.f, resistance = 0.f;
        int advanceFrame = -1, advanceCooldown = -1, collapseCheck = -1;
        int pushTarget = -1;   // the enemy the last push placed against (-1: not pushing)
        // Owner 2026-12-14 shelled_*: recent outranged hits on members (one per shooter, latest), the first frame
        // of the current shelling (-1 none), the charge/pull in force (0 none, 1 charge, 2 pull) since shellFrame,
        // the shooter charged and the pulled anchor/rally.
        struct Shell { int attacker, frame; springai::AIFloat3 from, at; float reach; };
        std::vector<Shell> shells;
        int shelledSince = -1, shellMode = 0, shellFrame = -100000, shellTarget = -1;
        springai::AIFloat3 shellAnchor = springai::AIFloat3(-1.f, 0.f, -1.f);
        // Owner 2026-12-16 max_detour: land distance field from the members (lane grid), where it was built from,
        // when and for which lane class (-1: none), and the next frame a rejected aim may be logged.
        std::vector<float> landDist;
        springai::AIFloat3 landFrom = springai::AIFloat3(-1.f, 0.f, -1.f);
        int landFrame = -100000, landCls = -1, detourLog = -1;
        float reachMax = 0.f;   // the longest ground reach among armed members at the last decision
        // Owner 2026-12-18 shelled_by_guns / gun_line_hold / join_radius: the longest gun and the guns' centre at the
        // last decision, a seen shooter inside the guns' reach to hit back at (and when), when the gun line last
        // moved, and the centre of the members present (not joining).
        CCircuitDef* gunDef = nullptr;
        springai::AIFloat3 gunCentre = springai::AIFloat3(-1.f, 0.f, -1.f);
        springai::AIFloat3 lastCentre = springai::AIFloat3(-1.f, 0.f, -1.f);
        int hitBackId = -1, hitBackFrame = -100000, hitBackLog = -1, lineFrame = -100000, lineLog = -1;
    };

    // Owner 2026-12-14 shelled_*: prunes old shells, updates shelledSince; true once shelled for `seconds`.
    // Out: the nearest live shell's shooter (id, position) to `centre`, and the farthest shown reach. O(H).
    bool ShelledFor(Squad& s, const BattleSquadTemplate& t, float seconds, const springai::AIFloat3& centre, int frame,
        int& shooter, springai::AIFloat3& shooterPos, float& reach);
    // A point shelled_margin outside every live shooter's shown reach, from `from` away from the nearest shooter
    // (toward base when that is blocked). Invalid (x -1) when none is found. O(H x 8).
    springai::AIFloat3 OutOfShelling(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& from);

    int TemplateIndex(const std::string& name) const;
    Rank RankOf(const BattleSquadTemplate& t, const CCircuitDef* def) const;
    bool LandBound(const Squad& s) const;  // owner 2026-12-09 sea rule, O(M)
    CRouteTask* EnsureRoute(Squad& s);
    void Decide(Squad& s, int frame);
    void DecideEscort(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& centre, int frame);
    // Owner 2026-12-06 lane reserve (ReserveSquads.cpp). O(M log M + K x P + K_s x G) per decision for M members,
    // K contacts near the post and porc, P porc, K_s static contacts and G guns (a handful each).
    void DecideReserve(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& centre, float own, bool hasUtility, bool hasArtillery, int frame);
    bool GroundReachable(const Squad& squad, const springai::AIFloat3& target, float range = 0.f) const;
    // Owner 2026-12-16 max_detour: the least capable ground lane class among the members (vehicle < bot;
    // hovers, amphibians, ships and aircraft cross water and are left out), -1 none. A squad of all-terrain
    // walkers only is -1 too (owner 12-16: they need no route check). O(M).
    int LandClass(const Squad& s) const;
    // Rebuilds the squad's land distance field when stale (detour_refresh, 20 s, class change). False: no field.
    bool EnsureLandField(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& centre, int frame);
    // Straight distance from the member nearest `p`. O(M).
    float NearestMember(const Squad& s, const springai::AIFloat3& p) const;
    // True when `p` is reached only by a land route over max_detour x the straight line (straight over
    // detour_min_distance and over the squad's longest ground reach). A point the lane grid does not reach at all
    // is left to GroundReachable (false). O(M).
    // Owner 2026-12-16 retreat_route: the land distance field to base for a lane class, rebuilt when base moves
    // 128+ elmos or after 60 s. Null: no grid. O(N log N) per rebuild, shared by every squad of the class.
    const std::vector<float>* HomeField(int cls, int frame);
    // A retreat point `length` elmos from `from`: the straight point along `dir` when it is open, gains half its
    // length home by land and is reached from the squad within max_detour x length; else `length` elmos down the
    // land route home; with no land route home, the first of 8 turned directions the squad reaches, else `from`.
    // `why` names the choice for the log. O(M + length / cell) plus the field rebuilds.
    springai::AIFloat3 RetreatPoint(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& from,
        ranged::Point dir, float length, int frame, const char** why = nullptr);
    bool Circuitous(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& p, float* routeOut = nullptr,
        float* straightOut = nullptr);
    // Owner 2026-12-16 hunt: keeps or re-picks the squad's hunted enemy (s.huntId/huntPos). O(1) while held;
    // O(E) over the known enemies plus one reach check per nearer candidate when it picks.
    void Hunt(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& guns, float limit, int frame);
    // The place an advance walks to: the hunted enemy, else the script's goal, else the anchor.
    springai::AIFloat3 GoalOf(const Squad& s) const;
    // retarget: a new push target, sent at once past the correction_seconds gate (MaySend).
    void PlaceReservePush(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& target, bool retarget, int frame);
    // Collapse advance helpers: the lane is clear of armed enemies (O(K x L) over every contact and ghost, every
    // collapse_check_seconds), a lane point at a distance along it, a position's distance along it (O(L)).
    bool LaneClear(const Squad& s, const BattleSquadTemplate& t);
    springai::AIFloat3 LanePoint(const Squad& s, float along) const;
    float LaneAlong(const Squad& s, const springai::AIFloat3& p) const;
    void Place(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3* target, float targetReach, int frame);
    // owner 2026-12-06 fire_first: true while the member is held to fire (or walked in by ATTACK); O(K) for the
    // K contacts within its reach + fire_approach. FireRelease hands a held member back to its slot.
    bool FireStep(Squad& s, const BattleSquadTemplate& t, Member& m, CCircuitUnit* unit, int frame);
    bool MaySend(const Squad& s, const BattleSquadTemplate& t, const Member& m, CCircuitUnit* unit, const springai::AIFloat3& point, float forwardStep, int frame) const;
    void FireRelease(Squad& s, Member& m, CCircuitUnit* unit);
    float GhostDepth(const springai::AIFloat3& p, float margin, float maxRange) const;
    float StandoffFor(CCircuitUnit* unit, const springai::AIFloat3& target, ranged::Point dir, float fraction);
    // owner 2026-12-06 true_reach: the height-aware 2-D reach from `from` to `to` of a def's longest ground-capable
    // weapon (else its longest; groundOnly: 0 then), 0 if unarmed. O(W) for its W weapons.
    float TrueReach(CCircuitDef* def, const springai::AIFloat3& from, const springai::AIFloat3& to, bool groundOnly = false);
    bool TryMerge(Squad& s, int frame);
    void MoveMembers(Squad& from, Squad& into, int frame);
    bool Claim(Squad& s, CCircuitUnit* unit);
    void Drop(int squadId, const char* why);
    void DecideDefense(Squad& s, const BattleSquadTemplate& t, const springai::AIFloat3& centre, int frame);
    bool ReformPoint(const Squad& s,const BattleSquadTemplate& t,const springai::AIFloat3& centre,
        const springai::AIFloat3& goal,int frame,springai::AIFloat3& point);
    void PlaceDefense(Squad& s, const BattleSquadTemplate& t, int frame,
        const springai::AIFloat3* target, bool focus);

    CCircuitAI* ai;
    CMilitaryManager* military;
    std::vector<BattleSquadTemplate> templates;
    std::map<int, Squad> squads;              // id order: deterministic
    struct HomeDistances { std::vector<float> dist; springai::AIFloat3 base = springai::AIFloat3(-1.f, 0.f, -1.f); int frame = -100000; };
    std::map<int, HomeDistances> homeFields;  // owner 2026-12-16 retreat_route: per lane class
    std::unordered_map<int, int> squadOf;     // member id -> squad id
    std::vector<int> nearby;                  // reused contact buffer
    std::vector<int> seekBuffer;              // move cap: reused seek query buffer
    std::vector<int> fireNearby;              // reused: FireStep's contacts in one member's reach
    std::vector<springai::AIFloat3> gunSpots; // reused: this decision's gun positions (mobile_reach_margin)
    std::vector<CCircuitUnit*> reserveGuns;   // reused: a reserve's listed guns on its route (snipe)
    std::vector<int> pressureIndex;           // id -> current snapshot slot, rebuilt on each pressure query
    std::vector<int> counted;                 // reused: contact ids already summed by PathEnemy
    std::vector<std::pair<int, std::string>> releases;  // applied after the update loop
    bool updating = false;                    // inside Update: Remove tombstones instead of erasing
    int nextId = 1;
    int footprintSnaps = 0, footprintLogFrame = 0;   // owner 2026-12-16: slots stepped off cliff edges, logged per minute
    std::map<std::pair<int,int>, defensive::Growth> growing;
    defensive::ForceMemory brushForce;
};

} // namespace circuit
