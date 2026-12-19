#ifndef CIRCUIT_RANGED_POLICY_H
#define CIRCUIT_RANGED_POLICY_H

#include <string>
#include <unordered_set>

namespace circuit {
namespace ranged_policy_defaults {
inline constexpr float POKE_DISABLED = 0.f;
inline constexpr float POKE_PRESS_RANGE = .90f;
inline constexpr float POKE_OUT_RANGE = 1.05f;
inline constexpr float POKE_METAL_RATIO = 2.f;
inline constexpr float POKE_HEALTH = .8f;
inline constexpr float POKE_PRESS_HEALTH = .5f;
inline constexpr float POKE_PAUSE_SECONDS = 5.f;
// Owner 2026-11-02: ghost porc. Default reach for individual hulls, and the
// longest one a profile may set (LRPCs, tactical launchers and super weapons
// beyond it are not porc a hull can wait out).
inline constexpr float GHOST_PORC_RANGE = 2000.f;
inline constexpr float GHOST_PORC_MAX_RANGE = 3000.f;
}
// JSON owns policy. The RANGED attribute is the only admission switch; these
// values do not change legacy siege, squad, naval, air or specialist owners.
struct RangedPolicy {
    enum class Mode { PRECISION, SKIRMISH, BOMBARDMENT, CARRIER };
    // Empty family preserves every existing controller. Formation roles are
    // policy, not unit names: same-family homogeneous cohorts may pair.
    enum class FormationPosition { NONE, FRONT, REAR };
    std::string formationFamily;
    FormationPosition formationPosition = FormationPosition::NONE;
    float formationSeparationMinimum = 64.f, formationSeparationMaximum = 96.f;
    float withdrawalLeadSeconds = 0.f;
    Mode mode = Mode::SKIRMISH;
    float rangeFraction = .95f;
    int ghostVolleys = 0; // 0 disables idle ghost ground fire; per-unit, per dark period
    int ghostVolleysHeavy = 0; // owner 2026-11-13: volleys at a heavy ghost (artillery_snipe threats/direct_threats); 0 = ghostVolleys
    float spacing = 96.f;
    float safetyMargin = 48.f;
    float hysteresis = 48.f;
    float reactionSeconds = 1.f;
    float targetHysteresis = 1.2f;
    // Order throttles (owner 2026-10-19): least seconds between non-urgent
    // MOVE replacements, and least seconds a live priority target is kept.
    float moveMinSeconds = 0.f;   // 0: off
    float targetMinSeconds = 0.f; // 0: off
    // Owner 2026-10-24: a hard floor between any two MOVE re-issues, urgent
    // and escape moves included, and the most queued waypoints one re-path
    // may send (the rest of the route is left to the engine). 0: off.
    float moveFloorSeconds = 0.f;
    int maxWaypoints = 0;
    // A pick scoring this many times the held target's score breaks the
    // target_min_seconds hold at once. Above target_hysteresis (1.2), so only
    // a clearly better target switches during the hold.
    float targetSwitchRatio = 1.5f;
    float sensorOffset = 160.f;
    float cloakReserve = 3.f;
    float repairedTargetPenalty = .25f;
    float splashWeight = .5f;
    bool cloakOnReload = false;
    bool allowMobile = true;
    bool allowStatic = true;
    bool preferHeavy = false;
    float commanderPriority = 1.f; // multiplier after shot geometry/admission, never a second owner
    float structuresOverSlow = 0.f; // owner 2026-11-15: >0 = structures before units moving <= min(25% top speed, this) elmos/s
    bool preferScreen = true;
    bool allowRadar = true;
    bool advanceUnknownRadar = true;
    // Owner 2026-10-27: "low_trajectory". A Cannon without highTrajectory in
    // its def gets the engine default 2 (player-switchable), which CWeaponDef
    // counts as high, so Trajectory() skipped the terrain check. The AI never
    // toggles a mobile unit's trajectory, so such a gun fires low: opt-in hulls
    // get the low-arc terrain check. Off by default (the other ranged cannons
    // keep their current targeting until tested).
    bool lowTrajectory = false;
    bool holdFireline = false; // opt-in forward-fire policy: hold under pressure, never kite
    bool stageWhenBlocked = false; // opt-in: deploy outside coverage if no firing band fits
    bool coordinated = false; // local same-type firing cohorts, not legacy siege
    float cohortSize = 12.f;
    float cohortRadius = 900.f;
    float regroupSeconds = 8.f;
    float rushRatio = 1.75f;
    float catchSeconds = 6.f;
    // Zero preserves the original coordinated controller for profiles which
    // do not explicitly opt into outcome-based engagement.
    float engagementSeconds = 0.f;
    bool sustainedRush = false;
    float sustainedRushRatio = 2.f, sustainedRushRadius = 900.f;
    float sustainedRushMinFront = 8.f, sustainedRushRemaining = .25f;
    float sustainedRushCooldown = 20.f, sustainedRushRange = .80f;
    float advantageEnter = 1.4f, advantageExit = 1.1f;
    float lossFraction = .35f, staticLossFraction = 0.f;
    bool supportAllies = false; // opt-in frontline screening; never waives hard hazards
    float supportLossFraction = 0.f; // explicit HP budget when joining an allied mobile engagement
    // D-499: a screen cohort with its rear support beside it may spend this
    // HP fraction against static coverage (0: the static_loss_fraction alone).
    float staticSupportLossFraction = 0.f;
    // D-499: a rear cohort pairs with a screen this far away and walks to it
    // (0: cohort_radius, as before).
    float pairSeekRadius = 0.f;
    // D-501 (control/kernel/GroupLayout.h): the group's layout. row_width wraps the
    // line into rows (0: one row, D-430); row_depth spaces the rows (0: the spacing);
    // direct_slots pulls in a slot the member cannot walk to directly from the
    // group's centre (0: off).
    float rowWidth = 0.f, rowDepth = 0.f, directSlots = 0.f;
    // D-502: a screen paired with support holds this long after its cohort turns
    // to withdraw, so the support leads the retreat (0: off); with
    // retreat_behind_support a screen never withdraws past its support cohort
    // from a mobile threat (0: off). A static, commander or reclaimer hazard escape
    // always wins.
    float screenRetreatDelay = 0.f, retreatBehindSupport = 0.f;
    // D-503: with support_members a damaged formation member (this cohort's or
    // another's) draws the cohort's objective like any engaged ally (0: off,
    // only units outside formations count). slot_hold_distance: a member of a
    // laid-out group farther than this from its slot walks to the slot instead
    // of shooting from where it stands, and its poke stays on the slot's line
    // (0: off, any shooter holds where it is).
    float supportMembers = 0.f, slotHoldDistance = 0.f;
    // D-505: inside an allied jammer's radius the cohort never withdraws or
    // kites, and a member escapes only a commander or a reclaimer (0: off).
    float jammerHold = 0.f;
    // D-507: a front cohort whose paired support outranges every armed static
    // it would face, with no armed mobile among them, stands off outside the
    // statics' reach while the support besieges them, and starts no rush (0: off).
    float siegeStandoff = 0.f;
    // D-507: a sustained rush counts an armed static's metal this many times
    // (a tower trades far above its cost); 1 keeps the plain cost.
    float sustainedRushStaticWeight = 1.f;
    // D-510 (control/kernel/RushResponse.h): rush_kite: a cohort rushed by
    // shorter-ranged raiders kites them at its firing band (0: off); a rusher's
    // reach is short of ours by rush_range_margin, it closes at rush_closing_speed
    // within rush_detect_radius, at least rush_min_count holding rush_value_share
    // of our metal; the kite holds rush_hold_seconds past the last such sighting.
    float rushKite = 0.f, rushRangeMargin = 60.f, rushClosingSpeed = 15.f, rushDetectRadius = 800.f;
    float rushMinCount = 2.f, rushValueShare = .3f, rushHoldSeconds = 4.f;
    // D-510: a kite from faster raiders runs only when help is reached before they
    // close, with this factor on their closing time (rush_response::KiteWorthwhile).
    float rushHelpSlack = 1.f;
    // D-510: retreat_to_help: a withdraw or kite heads for the nearest help within
    // help_radius and help_cone degrees of away-from-the-threat (allied statics x
    // help_static_weight, allied mobiles; enough to face help_ratio x the threat),
    // else help_lane_step back down the lane, else the base (0: straight away);
    // a member's escape leans escape_help_weight toward that axis.
    float retreatToHelp = 0.f, helpRadius = 2500.f, helpRatio = 1.f, helpStaticWeight = 3.f;
    float helpCone = 70.f, helpLaneStep = 800.f, escapeHelpWeight = .5f;
    // D-512 (control/kernel/TradeMomentum.h): the battle group's trade momentum m
    // in (-1, 1). momentum_press: winning lowers the advantage a commitment needs
    // and raises its loss limit by press x m; momentum_caution: losing does the
    // opposite by caution x |m|; momentum_push: at m >= push a group with nothing
    // in sight keeps advancing push_step down the lane; momentum_fall_back: at
    // m <= -fall_back it falls back fall_back_distance past the enemy's reach,
    // toward help, and holds there to heal. 0 switches each off.
    float momentumPress = 0.f, momentumCaution = 0.f, momentumPush = 0.f, momentumFallBack = 0.f;
    float pushStep = 800.f, fallBackDistance = 600.f;
    // D-513 (control/kernel/RushHold.h): rush_hold_loss: once a cohort commits it
    // stays committed (and its members skip their own retreat and repair trips)
    // until the members it committed with have lost this share of their health
    // then (the dead count as 0), the target is gone, or a hard hazard vetoes it
    // (0: off, the commitment is re-judged every plan). rush_gather: a rushing
    // member farther than this from its slot walks to it instead of holding
    // where it has a shot (0: off).
    float rushHoldLoss = 0.f, rushGather = 0.f;
    float intentGain = 0.f; // required relative endpoint improvement; zero preserves old micro
    // D-294: per-shooter target exclusion, resolved once from JSON
    // "avoid_categories" (BAR category names, e.g. "GROUNDSCOUT"). Zero = none.
    // Excluded contacts are never targeted, approached or escaped from; they
    // remain hazards in CRangedWorld::Safe/DangerSign. O(1) AND per candidate.
    int avoidCategory = 0;
    // D-294: 0 = off. Penalise a mobile target whose drift during projectile
    // flight exceeds evasionLimit*(splash+target radius); see ranged::Evasive.
    float evasionLimit = 0.f;
    // Owner 2026-10-17: 0 = off. Coordinated firing cadence against the
    // closest mobile enemy of about our range. With a ready weapon a hull steps
    // in to pokeIn*range (pokeInDominant*range once the local metal ratio
    // reaches pokeRatio), and out to pokeOut*range while reloading. Shorter-
    // ranged enemies keep the kite; longer-ranged ones, static coverage,
    // commanders and reclaimers keep the full escape. Sustained rushes, rush
    // fallback, regrouping and the rear line are unchanged.
    float pokeIn = ranged_policy_defaults::POKE_DISABLED;
    float pokeInDominant = ranged_policy_defaults::POKE_PRESS_RANGE;
    float pokeOut = ranged_policy_defaults::POKE_OUT_RANGE;
    float pokeRatio = ranged_policy_defaults::POKE_METAL_RATIO;
    // Owner 2026-10-19 regimes (see cohort::PokeRegime): EVEN and OUTMATCHED
    // hulls step in only above pokeHealth of max HP; a PRESS hull holds the
    // deep band through its reload down to pokePressHealth; OUTMATCHED steps
    // in again only pokePauseSeconds after its last shot.
    float pokeHealth = ranged_policy_defaults::POKE_HEALTH;
    float pokePressHealth = ranged_policy_defaults::POKE_PRESS_HEALTH;
    float pokePauseSeconds = ranged_policy_defaults::POKE_PAUSE_SECONDS;
    // Owner 2026-10-19: 0 = off. Armed static defences of this tech level or
    // lower (BAR customparams.techlevel, 1 when absent) are not coverage this
    // hull avoids: it picks firing sites, paths and stays inside their reach
    // and favours them as targets. Their death blast still counts.
    // Individual (non-coordinated) controller only.
    float pressStatic = 0.f;
    // D-295: 0 = off. With no legal shot, seek the nearest LOS contact within
    // this radius that an allied screen is already fighting (CRangedWorld::Engaged).
    // Individual (non-coordinated) controller only.
    float assistRadius = 0.f;
    // Owner 2026-10-19: fire at will except at spam. Engine auto-fire is
    // allowed while no spam contact (mobile, not a commander, metal cost at
    // most spamMaxCost) is in weapon reach and a non-spam target is; otherwise
    // fire is held (our priority target still fires). Spam is never our
    // priority target.
    // Individual controller: as above (0 = no spam class). Coordinated cohort:
    // fire at will always, spamMaxCost unused (owner 2026-10-19, Thug/Mace).
    bool fireAtWill = false;
    // Owner 2026-11-21 (Swirly Rock Daedalus idle): with fireAtWill, a hull that
    // has had nothing but spam in reach (no target, no objective move, no
    // threat) for this many seconds opens fire, so engine autofire takes the
    // spam instead of standing on HOLD forever. 0 = off (spam always held).
    float spamFireIdleSeconds = 0.f;
    // Owner 2026-11-21 (Daedalus arena, radar mode): a never-identified ground
    // radar dot that is not moving may be porc that outranges us. March legs
    // (and their samples) never come within this distance of one. 0 = off.
    float unknownStaticReach = 0.f;
    // Owner 2026-11-23 (Salt Reef: Fatboys under a 200-elmo plateau): a target
    // the engine never fires at (cliff lip; our trajectory model says clear)
    // after shun_refusals stalls, or an objective with no firing site and no
    // path towards it, is left alone for shun_seconds and the next one taken.
    // 0 = off.
    float shunSeconds = 45.f;
    int shunRefusals = 2;
    // Owner 2026-11-23: spam of this hull's roster is no hazard (no escape, no blocked site/move); see CRangedWorld::SetSpamFilter.
    bool spamNoHazard = false;
    // Owner 2026-11-23 (Daedalus/Myrmidon froze inside a Bertha's reach): with porc_hazards set, only
    // structures of these defs are static hazards (live and ghost); long-range artillery, tactical
    // launchers, nukes and other statics are not. Mobile hazards are unchanged.
    bool porcHazardList = false;
    std::unordered_set<int> porcHazardDefs;
    // Owner 2026-11-23: heavy porc group assault. Hulls blocked by one of these (live or ghost) wait for
    // assault_min_group of the same kind of hull (or assault_max_wait seconds), then all treat it as no
    // hazard, close to range_fraction of their range and fire on it (attack ground if a ghost).
    std::unordered_set<int> heavyPorcDefs;
    // Owner 2026-11-23: top_targets: these come before any other target or objective (ghosts: ghost fire).
    std::unordered_set<int> topTargetDefs;
    int assaultMinGroup = 3;
    float assaultMaxWait = 45.f;
    // Owner 2026-12-04 (Bismuth: Sheldons and Sharpshooters sat 2 min outside a finished Persecutor):
    // outrange_assault. A live porc_hazards structure that outranges our firing ring and blocks us is
    // assaulted (no hazard for us, we close to our range and fire on it) while the enemy metal guarding it
    // (armed mobiles and other porc within outrange_assault_radius of it, health-scaled) is below
    // outrange_assault_ratio x the metal of our own outrange_assault hulls near us; the assault is called
    // off above 1.25 x that. Off for Sharpshooter and Starlight (config). Individual controller only.
    bool outrangeAssault = true;
    float outrangeAssaultRadius = 1000.f;
    float outrangeAssaultRatio = 1.f;
    // Owner 2026-11-24: ghost_heavy. Ghost images of these defs also take ghost_volleys_heavy
    // (Lance: 3 per Sentinel/Warden/Cacophony ghost), besides the profile-wide heavy list.
    std::unordered_set<int> ghostHeavyDefs;
    // Owner 2026-11-24 (T1 artillery): screen_poke. A live porc_hazards structure that outranges our firing
    // ring, with an allied combat unit between us and it, is no hazard while our main gun is loaded: the hull
    // steps in for a shot and, once reloading, the normal escape takes it back out. Individual controller only.
    bool screenPoke = false;
    // Owner 2026-10-28: permanent fire at will. The controller opens fire when
    // it takes the unit and never sets hold fire (no poke, cohort-hold or spam
    // gating); priority targets still steer the guns. Overrides fireAtWill.
    bool alwaysFireAtWill = false;
    // Cent (smrt-test 4a6ef45b): fire_in_range keeps the engine's automatic response
    // without changing coordinated movement; commander_focus gives a peer-spotted
    // commander strict shot priority.
    bool fireInRange = false;
    bool commanderFocus = false;
    // Owner 2026-11-03: Thugs pulled back well behind their base by the danger
    // kite. Inside home_hold_radius of our base, or on the far side of it from
    // the threat, a hull never withdraws from danger: it holds and fights.
    // 0 = off. commander_no_retreat: an enemy commander is not a reason to
    // withdraw (it still is inside its death blast).
    float homeHoldRadius = 0.f;
    bool commanderNoRetreat = false;
    // Owner 2026-11-07 (Sector 318C): Thugs/Aggravators sat inside a heavy laser
    // tower's 620 reach while their own sight is 380, so the tower was a ghost
    // or never seen and the cohort had no danger. cohort_ghost_porc: a
    // coordinated cohort treats ghost porc (ghost_porc_range) as danger and as
    // uncertain coverage that blocks commitment, like the individual
    // controller. blind_hit_seconds > 0: a hit from an attacker we cannot see
    // leaves a blind hazard at the shot's estimated origin (UnitDamaged dir x
    // the weapon's range) for that long; hulls of this AI inside its reach back
    // out and the cohort does not commit through it. 0 = off.
    bool cohortGhostPorc = false;
    float blindHitSeconds = 0.f;
    float spamMaxCost = 0.f;
    // Owner 2026-10-27: named spam ("spam_units", def ids resolved at load),
    // in addition to spamMaxCost. Same rules: mobile, never a commander.
    std::unordered_set<int> spamDefs;
    // Owner 2026-11-24: target tiers above every score: commanders in range first (commander_first),
    // then porc_first defs in range (Pulsar, Bulwark, Bastion), then the normal order.
    bool commanderFirst = false;
    bool joinCalls = false;  // owner 2026-11-24: a called snipe threat in range (Ambassador/Negotiator/Boreas call) goes first after commanders
    std::unordered_set<int> porcFirstDefs;
    // Owner 2026-11-06 (Astraeus): an unidentified ground radar dot counts as
    // spam too: never our priority target, and fire is held while one is in
    // reach (engine autofire took dots, which were mostly fast T1 swarms).
    bool spamRadarDots = false;
    // Owner 2026-11-06 21:23Z: only a never-identified dot MOVING beyond radar
    // jiggle is spam; a still dot stays a (blind) target. Elmos per second.
    float spamDotSpeed = 15.f;
    // Owner 2026-11-18 (Astraeus): 0 = off. A mobile contact (not a commander)
    // below this tech level (BAR customparams.techlevel, 1 when absent) is no
    // hazard: the hull never backs off it, and it does not block firing sites
    // or paths, so the hull pushes forward to max range on its targets. T2/T3
    // mobiles, structures, porc (live and ghost) and blind hits keep the kite.
    // kite_ignore_fast_dots: a never-identified ground radar dot moving faster
    // than spam_dot_speed is no hazard either. Individual controller only.
    float kiteMinTech = 0.f;
    bool kiteIgnoreFastDots = false;
    // Owner 2026-11-23 (Centurion): -1 = off. An identified enemy commander's
    // hazard is its own ground weapon range + this margin, not its 350 death
    // blast + safety_margin, so a hull that outranges a commander's laser by
    // a little (Centurion 325 vs 300) can fire on it from range_fraction, backs
    // off while it closes (closing-speed escape) and re-sites onto it while it
    // retreats. Its blast no longer blocks the shot (own or friendly splash).
    // Individual controller only.
    float commanderReachMargin = -1.f;
    // Owner 2026-11-24 (Flats and Forests: ~31 Centurions idle with nothing opposing them): 0 = off. With
    // nothing to shoot, a march leg is refused only by listed porc (live), a live commander's reach, a lost
    // commander, or a heavy army: at least this much metal of armed, identified enemy mobiles within
    // march_army_radius of the leg's end. Lone mobiles, scouts and radar dots no longer stop the march (the
    // normal target pick and kite take them on). Individual controller only.
    float marchHeavyArmy = 0.f;
    float marchArmyRadius = 800.f;
    bool HasSpam() const { return spamMaxCost>0.f || !spamDefs.empty() || spamRadarDots; }
    // Owner 2026-11-02: "stay out of weapon range of ghost images that are
    // porc and wait for other units to give LOS". 0 = off. An armed structure
    // known only as a ghost (out of radar and LOS, spot not seen empty) with a
    // ground range up to this many elmos is coverage this hull does not path,
    // stage or fire from inside of, and escapes like observed coverage; it is
    // never a target, so the hull waits until someone's radar or LOS shows it.
    // press_static still applies (a pressed ghost counts only its death blast).
    // Individual (non-coordinated) controller only: cohorts ignore it.
    float ghostPorcRange = ranged_policy_defaults::GHOST_PORC_RANGE;
    // Owner 2026-11-04 (Barrage vs Sentry): -1 = off (safety_margin everywhere).
    // Otherwise the margin added to STATIC coverage (live porc and ghost porc)
    // in site, path, staging, danger and escape tests of the individual
    // controller. Mobile contacts keep safety_margin and the closing-speed
    // escape. With static_margin set, a hull that drifts into static reach
    // steps out just past it (16 elmos) instead of backing off 160+.
    float staticMargin = -1.f;
    // Owner 2026-12-18 (Fatboy micro retreated too far, few shots per reload):
    // escape_min/escape_max bound one escape step from a threat (defaults keep
    // the old 160..600). threat_in_reach: a mobile threat triggers the escape
    // only once we stand inside its own reach (its range + radius), with no
    // safety margin and no closing-speed lead. Individual controller only.
    float escapeMin = 160.f, escapeMax = 600.f;
    bool threatInReach = false;
    // Owner 2026-12-19 (Fatboy: shoot every reload, press forward for shots):
    // press_shot. Mobile enemies never veto a firing site or a march leg (static
    // and ghost porc still do), and a mobile threat is escaped only when we
    // outrange it: its ground range below kite_below x our max range.
    // Individual controller only.
    bool pressShot = false;
    float kiteBelow = 0.85f;
    float pressLead = 1.5f;   // s before the reload ends that the press resumes (step back while reloading)
    // Owner 2026-11-12 (Barrage vs Beamer/Twin Guard, both 490): static porc
    // and ghost porc reach is the bare weapon range, without the structure's
    // radius (range + radius was 490 + ~40, past a 535 Barrage's 0.99 ring).
    // Individual controller only; mobiles keep range + radius + safety_margin.
    bool staticExactReach = false;
    // 0 = off. A firing-site move no longer than this, whose straight line is
    // walkable and outside static coverage, is one direct MOVE instead of a
    // grid path (grid nodes sit up to 45 elmos off the line and fail the
    // coverage test when the site is a few elmos outside porc reach).
    float directMoveRadius = 0.f;
    float assistMargin = 150.f; // ally counts as engaged within its ground range + margin + contact radius
    bool assistScreen = true;   // assist firing sites require an allied screen toward the target
    // D-433 (thug-micro-fixes-proposal.md). Every default reproduces the
    // D-432 behaviour; the balanced skirmisher and support presets opt in.
    float splashVetoHealth = 0.f;    // splash_veto_health: 0 = any friend in the splash vetoes the shot; else only a friend
                                     // below factor x the weapon's hit on it (or a commander) does (CRangedWorld::FriendlySplash)
    float threatWeight = 0.f;        // threat_weight: target score x (1 + weight x target DPS / own DPS) (ranged::ThreatFactor)
    bool overkillSkip = false;       // overkill_skip: a target whose reservations cover its health is skipped when another admitted one exists
    float retreatHealth = 0.f;       // retreat_health: retreat at this health fraction when the hull can escape (disengage::ShouldRetreat); 0 = floor only
    float retreatVeteranBonus = 0.f; // retreat_veteran_bonus: added to retreat_health x experience
    float repairHealth = 0.f;        // repair_health: a repair trip under this fraction when a builder is near; 0 = off
    float repairRadius = 600.f;      // repair_radius: elmos a builder must be within
    float repairCooldownSeconds = 20.f; // repair_cooldown_seconds: least seconds between two trips of one hull
    float heightWeight = 0.f;        // height_weight: lateral slot candidates ranked by height over the enemy point (cohort::HeightScore); 0 = first fit
    float rampHeight = 40.f;         // ramp_height: elmos the enemy must stand above the cohort to count as a ramp
    float rampPenalty = 0.f;         // ramp_penalty: added to advantage_enter below a ramp (cohort::RampEntry); 0 = off
};
}
#endif
