#include "../define.as"
#include "../unit.as"
#include "../helpers/common/generic_helpers.as"
#include "../systems/combat/porc_policy.as"
#include "../systems/combat/spam.as"
#include "../systems/combat/scout_raid.as"
#include "../systems/combat/stealth_scout.as"
#include "../systems/combat/t3_unstick.as"
#include "../systems/combat/gremlin_eco_fire.as"
#include "../systems/combat/thug_fire_at_will.as"
#include "../systems/combat/commander_keepout.as"   // 2026-12-20: army units stay out of an enemy commander's bubble (off by default)
#include "../systems/team/ferry.as"
#include "../systems/amphibious/amphibious_ops.as"
#include "../systems/world/coverage_lanes.as"
#include "../systems/construction/commander_group.as"
#include "../systems/production/heavy_wave.as"
#include "../systems/combat/battle_squads.as"
#include "../systems/production/tech_rush_squad.as"
#include "../systems/production/squad_utility.as"
#include "../systems/combat/lane_air.as"   // owner 2026-12-18: T2/T3 squad flak from recent enemy air in their lane
#include "../systems/production/t1_veh_arty_group.as"
#include "../systems/production/rocket_arty_escort.as"
#include "../systems/production/fatboy_group.as"
#include "../systems/combat/lane_reserve.as"
#include "../systems/combat/heavy_lane_group.as"   // owner 2026-12-18: TECH heavy rush gifts walk down the nearest lane
#include "../systems/production/t3_shift.as"   // owner 2026-12-06: T2 -> T3 once Brush Guard / lane reserve is stocked

namespace Military {

    // Surface roles summed into the "ground" layer of the enemy threat and
    // cost caches below (UpdateEnemyThreatCache / UpdateEnemyCostCache).
    const array<string> SURFACE_ROLES = {
        "assault", "skirmish", "riot", "artillery", "heavy",
        "super", "raider", "support", "builder"
    };

    // Role name -> role *index* (Unit::Role::X.type), not mask. The two are
    // not interchangeable and the difference is not visible at a call site: a
    // mask is 1 << index, so passing one where the other is wanted compiles,
    // runs, and reads far out of bounds. CEnemyManager::GetEnemyThreat /
    // GetEnemyCost index a 64-entry array by index; the caches below query
    // them, and did so with masks until an access violation at f=180 on Eight
    // Horses made it obvious (D-002). Built once by BuildRoleCaches from
    // Setup::setupMap; nothing else writes it.
    dictionary roleTypeCache;

    void BuildRoleCaches() {
        roleTypeCache.deleteAll();
        roleTypeCache.set("builder", int(Unit::Role::BUILDER.type));
        roleTypeCache.set("scout", int(Unit::Role::SCOUT.type));
        roleTypeCache.set("raider", int(Unit::Role::RAIDER.type));
        roleTypeCache.set("riot", int(Unit::Role::RIOT.type));
        roleTypeCache.set("assault", int(Unit::Role::ASSAULT.type));
        roleTypeCache.set("skirmish", int(Unit::Role::SKIRM.type));
        roleTypeCache.set("artillery", int(Unit::Role::ARTY.type));
        roleTypeCache.set("anti_air", int(Unit::Role::AA.type));
        roleTypeCache.set("anti_sub", int(Unit::Role::AS.type));
        roleTypeCache.set("anti_heavy", int(Unit::Role::AH.type));
        roleTypeCache.set("bomber", int(Unit::Role::BOMBER.type));
        roleTypeCache.set("support", int(Unit::Role::SUPPORT.type));
        roleTypeCache.set("mine", int(Unit::Role::MINE.type));
        roleTypeCache.set("transport", int(Unit::Role::TRANS.type));
        roleTypeCache.set("air", int(Unit::Role::AIR.type));
        roleTypeCache.set("sub", int(Unit::Role::SUB.type));
        roleTypeCache.set("static", int(Unit::Role::STATIC.type));
        roleTypeCache.set("heavy", int(Unit::Role::HEAVY.type));
        roleTypeCache.set("super", int(Unit::Role::SUPER.type));
        roleTypeCache.set("commander", int(Unit::Role::COMM.type));
        GenericHelpers::LogUtil("[Military] BuildRoleCaches: cached " + roleTypeCache.getSize() + " role indices", 2);
    }

    // Cohort travel policy; native targeting/terrain/safety may stop the move.
    // Called only after a contact/objective is cleared, not per member/frame.
    AIFloat3 AiGroundObjective(CCircuitUnit@ u, const AIFloat3& in previous)
    {
        if (u is null) return previous;
        const AIFloat3 pos = u.GetPos(ai.frame);
        // D-354/D-356: the corridor goal; coverage/advance is read once by
        // CoverageLanes::Load, not per objective query.
        if(Global::AISettings::Role==AiRole::FRONT && aiBattle.ArmyFrontLanesEnabled() && aiBattle.GetFrontLaneLength()>0.f) {
            CoverageLanes::Load();
            const float progress=aiBattle.GetFrontLaneProgress(pos);
            float goal=progress+CoverageLanes::advance;
            // D-502: the army walks its lane ahead of the commander, never behind
            // it: at least BattleGroupLeadDistance past the commander's progress.
            // The lane's own advance limit (enemy defences) still bounds the goal.
            CCircuitUnit@ commander=Builder::GetCommander();
            if(commander !is null && Global::Military::BattleGroupLeadDistance>0.f) {
                const float lead=aiBattle.GetFrontLaneProgress(commander.GetPos(ai.frame))+Global::Military::BattleGroupLeadDistance;
                if(lead>goal) goal=lead;
            }
            // D-505: a battle group pushes the front: its goal is not capped where
            // the enemy's defences start. What it meets (a static, a wave) is the
            // cohort's own fight assessment's to take or stand off from.
            if(!Global::Military::BattleGroupPushPastLimit) goal=aiBattle.LimitLaneAdvance(progress,goal);
            return aiBattle.GetFrontLaneGoal(pos,goal-progress);
        }
        const bool tactical=Global::AISettings::Role==AiRole::TACTICAL;
        const AIFloat3 tacticalTarget=tactical
            ? Lanes::EnemyStartForRole(AiRole::TACTICAL)
            : AIFloat3(-1.0f,0.0f,-1.0f);
        if (tactical && UnitHelpers::IsTacticalHoverUnit(u.circuitDef.GetName())) {
            AIFloat3 waterGoal(-1,0,-1);
            if (CoverageLanes::TacticalWaterGoal(pos,Lanes::HOVER,waterGoal))
                return waterGoal;
        }
        const int lane=tactical
            ? Lanes::BestLaneTo(
                UnitHelpers::IsTacticalAmphibiousUnit(u.circuitDef.GetName())
                    ? Lanes::AMPH : Lanes::HOVER,
                tacticalTarget)
            : Lanes::BestLane(Lanes::BOT);
        if (lane >= 0) {
            float nearest = 1e30f;
            int step = 0;
            // Bounded samples follow lane bends instead of a map-wide search.
            for (int i = 0; i <= 20; ++i) {
                const float distance = pos.SqDistance2D(aiBattle.GetLanePoint(lane, float(i) / 20.0f));
                if (distance < nearest) { nearest = distance; step = i; }
            }
            return aiBattle.GetLanePoint(lane, float(AiMin(20, step + 2)) / 20.0f);
        }
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        AIFloat3 goal = previous;
        float nearest = 1e30f;
        for (uint i = 0; i < starts.length(); ++i) {
            const float distance = pos.SqDistance2D(starts[i]);
            if (distance > 256.0f * 256.0f && distance < nearest) { nearest = distance; goal = starts[i]; }
        }
        return goal;
    }

	// ==================== Hooks (config / role-driven) ====================

	IUnitTask@ AiMakeTask(CCircuitUnit@ u)
	{
        if(Global::AISettings::Role==AiRole::TACTICAL) {
            IUnitTask@ tacticalMuster=TacticalMuster::MilitaryTask(u);
            if(tacticalMuster !is null) return tacticalMuster;
        }
        IUnitTask@ reservedDefense=DefensiveGroups::RecruitTask(u);
        if (reservedDefense !is null) return reservedDefense;
        if(u !is null && CommanderGroup::Owns(u.id)) return CommanderGroup::Work(u);
        IUnitTask@ defensive = DefensiveGroups::MilitaryTask(u);
        if (defensive !is null) return defensive;
        IUnitTask@ mabm = MobileAntiNuke::MilitaryMakeTask(u);   // owner, 2026-11-24: FRONT mobile antinukes cover our artillery behind our porc
        if (mabm !is null) return mabm;
        IUnitTask@ emergency = AirEmergencyDefense::MilitaryMakeTask(u);   // owner, 2026-11-12: FRONT air-emergency squads
        if (emergency !is null) return emergency;
		// A transport is never spam and never subject to a role's military
		// policy: it exists to carry, and the only task that carries is the
		// native CFerryTask that DefaultMakeTask hands a TRANS-role unit.
		// TECH's handler returns null for every military unit below +50 metal
		// income - right for its army, fatal here: the ferry transport arrives
		// at +20, sat task-less for thousands of frames, and every donation
		// walked because TryCarry refuses a transport with no task. Decided
		// here, role-independently, before any policy sees the unit.
		if (u !is null && Team::Ferry::IsFerryTransport(u.circuitDef)) {
			return aiMilitaryMgr.DefaultMakeTask(u);
		}

		// Super statics - nuke and EMP silos, Juno, Perdition, Catalyst - are
		// commandfire weapons: they fire ONLY on an explicit order, and the only
		// thing that orders them is the native CSuperTask. A role's military
		// policy is about its army; TECH's returns null for every unit below
		// +50 metal income, which left its Juno and Catalyst with no task and
		// no target selection until the economy caught up. Same shape as the
		// transport guard above: decided here, before any policy sees the unit.
		if (u !is null && u.circuitDef !is null && !u.circuitDef.IsMobile()
			&& u.circuitDef.IsRoleAny(Unit::Role::SUPER.mask)) {
			GenericHelpers::LogUtil("[Military] super static " + u.circuitDef.GetName() + "(" + u.id
				+ ") -> native CSuperTask", 1);
			IUnitTask@ st = aiMilitaryMgr.DefaultMakeTask(u);
			LolCannon::FireControl(u, st);   // owner, 2026-10-26: a lolcannon fires at its tiered roster only
			return st;
		}

        // Owner 2026-11-24: a battle squad member keeps its squad's route: before TECH's home
        // response and the native ranged task, so no other owner pulls it away each second
        // owner 2026-11-29: a T3 squad's radar, jammer or flak (ours or given by an ally) joins its squad first
        IUnitTask@ squadTask = SquadUtility::MilitaryTask(u);
        if (squadTask !is null) return squadTask;
        @squadTask = BattleSquads::MilitaryTask(u);
        if (squadTask !is null) return squadTask;
        IUnitTask@ home = TechBaseResponse::TaskFor(u);
        if (home !is null) return home;
		IUnitTask@ t = HeavyWave::MilitaryTask(u);   // owner 2026-11-16: a held heavy wave waits at its gantry
		if (t !is null) return t;
		@t = LolCannonScouts::MilitaryTask(u);   // TECH with no AIR: its lolcannon scouts fly to the strike area
		if (t !is null) return t;
		@t = TechCapitalRush::MilitaryTask(u);   // a capital bomber waits at home for its wave
		if (t !is null) return t;
		@t = TechHeavyDelivery::MilitaryTask(u);   // owner 2026-11-06: our heavy delivery to a FRONT kept over D-457
        if (t !is null) return t;
        @t = AmphibiousOps::MilitaryTask(u);
        if (t !is null) return t;
        @t = TechFlank::MilitaryTask(u);
		if (t !is null) return t;
		@t = Spam::MilitaryMakeTask(u);   // spam units join their factory's route
		if (t !is null) return t;
		@t = StealthScout::MilitaryMakeTask(u);   // owner 2026-11-16: spy bots and Gremlins scout stale enemy-side sectors
		if (t !is null) return t;
		@t = ScoutRaid::MilitaryMakeTask(u);   // D-296: non-spam land scouts raid the backline
		if (t !is null) return t;
		// Preserve specialist owners above; production is unaffected.
		@t = aiMilitaryMgr.TryMakeRangedTask(u);
		if (t !is null) return t;

		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.MilitaryAiMakeTaskHandler !is null) {
			@t = cfg.MilitaryAiMakeTaskHandler(u);
		}
		else {
			@t = aiMilitaryMgr.DefaultMakeTask(u);
		}

		return t;
	}

	void AiTaskAdded(IUnitTask@ task)
	{
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.MilitaryAiTaskAddedHandler !is null) {
			cfg.MilitaryAiTaskAddedHandler(task);
		}
	}

	void AiTaskRemoved(IUnitTask@ task, bool done)
	{
		Spam::OnTaskRemoved(task);
		HeavyLaneGroup::TaskRemoved(task);
		HeavyWave::TaskRemoved(task, done);
		ScoutRaid::TaskRemoved(task);
		StealthScout::TaskRemoved(task);
		TechFlank::TaskRemoved(task);
        AmphibiousOps::TaskRemoved(task);
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.MilitaryAiTaskRemovedHandler !is null) {
			cfg.MilitaryAiTaskRemovedHandler(task, done);
		}
	}

	void AiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage)
	{
        CommanderKeepOut::UnitAdded(unit);   // 2026-12-20: index only, before any group takes the unit
        if (HeavyLaneGroup::UnitAdded(unit)) return;   // owner 2026-12-18: announced TECH heavy gift, before any other owner
        if (DefensiveGroups::RecruitTask(unit) !is null) return;
        // an artillery group's own radar/jammer recruit stays with that group (owner 2026-12-07)
        if(!FatboyGroup::Wants(unit) && !RocketArtyEscort::Wants(unit) && CommanderGroup::OnAdded(unit)) return;
		Team::Ferry::OnUnitAdded(unit);   // claim a transport, ours or a gift
		T3Unstick::UnitAdded(unit);       // watch T3 units for getting penned in (owner 2026-10-20)
		GremlinEcoFire::UnitAdded(unit);  // Gremlins fire only at enemy economy
		ThugFireAtWill::UnitAdded(unit);  // Thugs and Maces always fire at will (owner 2026-10-19)
		HeavyWave::UnitAdded(unit);       // owner 2026-11-16: counts our gantry heavies, admits held wave members
		T1VehArtyGroup::UnitAdded(unit);  // owner 2026-12-02: T1 vehicle artillery index + group recruits
		RocketArtyEscort::UnitAdded(unit);   // owner 2026-12-05: Ambassador/Negotiator/Boreas index + escort tanks
		FatboyGroup::UnitAdded(unit);        // owner 2026-12-07: Fatboy index + group recruits
		TechRushSquad::UnitAdded(unit);   // owner 2026-11-24: the t3rush opening's battle squad
		SquadUtility::UnitAdded(unit);    // owner 2026-11-29: T3 squad radar / jammer / flak (and the ones we build for an ally)
		AirEmergencyDefense::UnitAdded(unit);   // owner 2026-11-24: TECH heavy T3s an air emergency can send
        DefensiveGroups::UnitAdded(unit);
        LaneReserve::UnitAdded(unit);     // owner 2026-12-06: judged a few seconds later for the lane reserve
        if (DefensiveGroups::Owns(unit.id)) return; // later production owners cannot consume this recruit
		HeavyAirEscort::UnitAdded(unit);        // owner 2026-11-30: T3 heavies that can call AIR fighters
		MobileAntiNuke::UnitAdded(unit);        // owner 2026-11-24: the FRONT mobile antinuke we ordered (ours or an ally's)

		// Delegate to role-specific handler if registered
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.MilitaryAiUnitAdded !is null) {
			cfg.MilitaryAiUnitAdded(unit, usage);
		}
	}

	void AiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage)
	{
        TechBaseResponse::Removed(unit);
        CommanderGroup::OnRemoved(unit);
        TechHeavyDelivery::Removed(unit);
        HeavyLaneGroup::UnitRemoved(unit);
        HeavyWave::UnitRemoved(unit);
        T1VehArtyGroup::UnitRemoved(unit);
        RocketArtyEscort::UnitRemoved(unit);
        FatboyGroup::UnitRemoved(unit);
        TechRushSquad::UnitRemoved(unit);
        TechCapitalRush::Removed(unit);
		Team::Ferry::OnUnitRemoved(unit);
		IdleReclaim::UnitRemoved(unit); // a lost unit marks a wreck site
		TechFlank::UnitRemoved(unit);
        AmphibiousOps::UnitRemoved(unit);
        ScoutRaid::UnitRemoved(unit);
        StealthScout::UnitRemoved(unit);
        AirEmergencyDefense::UnitRemoved(unit);
        DefensiveGroups::UnitRemoved(unit);
        LaneReserve::UnitRemoved(unit);
        HeavyAirEscort::UnitRemoved(unit);

		// Delegate to role-specific handler if registered
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.MilitaryAiUnitRemoved !is null) {
			cfg.MilitaryAiUnitRemoved(unit, usage);
		}
	}

	void AiLoad(IStream& istream)
	{
        DefensiveGroups::Load();
        TechBaseResponse::Reset();
        AmphibiousOps::Reset(); // ephemeral routes are rebuilt through Military::AiMakeTask
        AmphibiousOps::lastTick = -100000; // a loaded frame may precede the last live update
        FrontOpener::Load(); // retire ephemeral opener task ownership after reload
        HeavyWave::Load(); // held heavies back to ordinary military policy
        BattleSquads::Load(); // owner 2026-11-24: native squads keep their last lane goal
        T1VehArtyGroup::Load();
        RocketArtyEscort::Load();
        FatboyGroup::Load();
        LaneReserve::Load();   // owner 2026-12-06: a new reserve opens with the next recruit
        HeavyLaneGroup::Load();
        T3Shift::Load();
        TechRushSquad::Load();
        SquadUtility::Load();
        LaneAir::Load();
        FrontWaveEscort::Load(); // T2 wave escorts back to ordinary military policy
        FrontArtySquad::Load(); // T2 artillery squads too
        ScoutRaid::Reset(); // raid routes are rebuilt through Military::AiMakeTask
        ScoutRaid::lastTick = -100000;
        StealthScout::Reset();
        StealthScout::lastTick = -100000;
	}

	void AiSave(OStream& ostream)
	{
	}

	void AiMakeDefence(int cluster, const AIFloat3& in pos)
	{
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if(cfg !is null && cfg.AiMakeDefenceHandler !is null) {
			cfg.AiMakeDefenceHandler(cluster, pos);
		} else {
			if ((ai.frame > 10 * MINUTE)
			|| (aiEconomyMgr.metal.income > 10.f)
			|| (aiEnemyMgr.mobileThreat > 0.f))
			{
				GenericHelpers::LogUtil("Military::AiMakeDefence", 4);
				Porc::MakeDefence(cluster, pos);   // shared policy, then native placement
			}
		}
		//AiLog("SMRT: Frame - " + ai.frame);
		// if ((ai.frame > 10 * MINUTE)
		// 	|| (aiEconomyMgr.metal.income > 10.f)
		// 	|| (aiEnemyMgr.mobileThreat > 0.f))
		// {
		// 	GenericHelpers::LogUtil("Military::AiMakeDefence", 4);
		// 	aiMilitaryMgr.DefaultMakeDefence(cluster, pos);
		// }
	}

	// ==================== Enemy Threat Layer Cache & Helpers ====================

	// Cached per-layer threats and weights, updated periodically from Main::AiUpdate.
	float g_cachedTotalAirThreat    = 0.f;
	float g_cachedTotalSurfaceThreat = 0.f;
	float g_cachedTotalWaterThreat  = 0.f;
	float g_cachedAirWeight         = 0.f;
	float g_cachedSurfaceWeight     = 0.f;
	float g_cachedWaterWeight       = 0.f;

	// Cached per-role threats used by higher-level logic (optional, but prepared here for reuse).
	dictionary g_cachedRoleThreats; // key: string roleName, value: float threat

	// ==================== Enemy Cost Cache ====================

	// Cached per-role enemy costs and aggregated layer costs.
	dictionary g_cachedRoleCosts;    // key: string roleName, value: float cost
	float g_cachedTotalAirCost      = 0.f;
	float g_cachedTotalSurfaceCost  = 0.f;
	float g_cachedTotalWaterCost    = 0.f;

	// Derived, cached enemy surface metrics for use by roles (to avoid recomputing in each role).
	float g_cachedEnemySurfaceCostPerPlayer = 0.f;
	float g_cachedEnemyAirCostPerPlayer     = 0.f;
	float g_cachedEnemyWaterCostPerPlayer   = 0.f;
	int   g_cachedEnemyPlayerCount          = 1;
	int   g_enemyThreatCacheFrame            = -100000;
	int   g_enemyCostCacheFrame              = -100000;
	const int EnemyCacheFrames = 10 * SECOND;

	// Update the cached enemy threat information for roles and layers.
	// Intended to be called every ~10 seconds from Main::AiUpdate to amortize expensive queries.
	void UpdateEnemyThreatCache()
	{
		if (ai.frame - g_enemyThreatCacheFrame < EnemyCacheFrames) return;
		g_enemyThreatCacheFrame = ai.frame;
		g_cachedRoleThreats.deleteAll();

		float mobileThreat = aiEnemyMgr.mobileThreat;
		if (!(mobileThreat == mobileThreat) || mobileThreat < 0.f) {
			mobileThreat = 0.f;
		} else if (mobileThreat > 1e12f) {
			// Clamp garbage large values
			mobileThreat = 0.f;
		} else if (mobileThreat > 0.f && mobileThreat < 1e-38f) {
			// Clamp denormals to zero
			mobileThreat = 0.f;
		}
		GenericHelpers::LogUtil("[Military] UpdateEnemyThreatCache: start (frame=" + ai.frame + " mobileThreat=" + mobileThreat + ")", 3);

		// Helper lambda-like local function via manual loop for each known role in behaviour.
		array<string> roles;
		roles.insertLast("anti_air");
		roles.insertLast("air");
		roles.insertLast("bomber");
		// Surface roles as defined in SURFACE_ROLES above
		for (uint i = 0; i < SURFACE_ROLES.length(); ++i) {
			roles.insertLast(SURFACE_ROLES[i]);
		}
		roles.insertLast("sub");
		roles.insertLast("anti_sub");

		// GetEnemyThreat takes a role *index*, not a role mask: it indexes a
		// 64-entry array directly. This read roleMaskCache and passed the mask
		// (1 << index), which for "super" is 262144 - a read two megabytes past
		// the array that faulted at f=180 on Eight Horses. roleTypeCache holds
		// the same roles in indexed form; native now bounds-checks as well.
		int roleType = 0;
		for (uint i = 0; i < roles.length(); ++i) {
			const string roleName = roles[i];
			float threat = 0.f;
			if (roleTypeCache.get(roleName, roleType)) {
				GenericHelpers::LogUtil("[Military] UpdateEnemyThreatCache: querying role '" + roleName + "' type=" + roleType, 4);
				threat = aiEnemyMgr.GetEnemyThreat(roleType);
				GenericHelpers::LogUtil("[Military] UpdateEnemyThreatCache: threat retrieved=" + threat, 4);
			} else {
				GenericHelpers::LogUtil("[Military] UpdateEnemyThreatCache: no role index for '" + roleName + "'", 2);
			}
			// Sanitize threat from enemy manager
			if (!(threat == threat) || threat < 0.f) {
				threat = 0.f;
			} else if (threat > 1e12f) {
				// Clamp garbage large values
				threat = 0.f;
			} else if (threat > 0.f && threat < 1e-38f) {
				// Clamp denormals to zero to avoid pathological floats
				threat = 0.f;
			}
			
			GenericHelpers::LogUtil("[Military] UpdateEnemyThreatCache: setting dictionary for " + roleName, 4);
			g_cachedRoleThreats.set(roleName, threat);
			GenericHelpers::LogUtil("[Military] Threat cache role '" + roleName + "' = " + threat, 4);
		}

		// Aggregate into layers using the cached role threats
		g_cachedTotalAirThreat     = 0.f;
		g_cachedTotalSurfaceThreat = 0.f;
		g_cachedTotalWaterThreat   = 0.f;

		// Air: anti-air + air + bomber
		g_cachedTotalAirThreat += GetCachedRoleThreat("anti_air");
		g_cachedTotalAirThreat += GetCachedRoleThreat("air");
		g_cachedTotalAirThreat += GetCachedRoleThreat("bomber");

		// Surface: assault/skirm/riot/artillery/heavy/super/raider/support/builder
		for (uint i = 0; i < SURFACE_ROLES.length(); ++i) {
			g_cachedTotalSurfaceThreat += GetCachedRoleThreat(SURFACE_ROLES[i]);
		}

		// Water: submarines + anti-submarines
		g_cachedTotalWaterThreat += GetCachedRoleThreat("sub");
		g_cachedTotalWaterThreat += GetCachedRoleThreat("anti_sub");

		// Sanitize aggregates
		if (!(g_cachedTotalAirThreat == g_cachedTotalAirThreat) || g_cachedTotalAirThreat < 0.f) {
			g_cachedTotalAirThreat = 0.f;
		}
		if (!(g_cachedTotalSurfaceThreat == g_cachedTotalSurfaceThreat) || g_cachedTotalSurfaceThreat < 0.f) {
			g_cachedTotalSurfaceThreat = 0.f;
		}
		if (!(g_cachedTotalWaterThreat == g_cachedTotalWaterThreat) || g_cachedTotalWaterThreat < 0.f) {
			g_cachedTotalWaterThreat = 0.f;
		}

		float totalLayerThreat = g_cachedTotalAirThreat + g_cachedTotalSurfaceThreat + g_cachedTotalWaterThreat;
		if (!(totalLayerThreat == totalLayerThreat) || totalLayerThreat <= 0.f) {
			totalLayerThreat = 1.f;
		}
		g_cachedAirWeight     = g_cachedTotalAirThreat     / totalLayerThreat;
		g_cachedSurfaceWeight = g_cachedTotalSurfaceThreat / totalLayerThreat;
		g_cachedWaterWeight   = g_cachedTotalWaterThreat   / totalLayerThreat;

		GenericHelpers::LogUtil(
			"[Military] Threat cache aggregates | air=" + g_cachedTotalAirThreat +
			" surface=" + g_cachedTotalSurfaceThreat +
			" water=" + g_cachedTotalWaterThreat +
			" | weights air=" + g_cachedAirWeight +
			" surface=" + g_cachedSurfaceWeight +
			" water=" + g_cachedWaterWeight,
			3
		);
	}

	// Update the cached enemy cost information for roles and layers.
	// Intended to be called every ~10 seconds from Main::AiUpdate to amortize expensive queries.
	void UpdateEnemyCostCache()
	{
		if (ai.frame - g_enemyCostCacheFrame < EnemyCacheFrames) return;
		g_enemyCostCacheFrame = ai.frame;
		g_cachedRoleCosts.deleteAll();
		GenericHelpers::LogUtil("[Military] UpdateEnemyCostCache: start (frame=" + ai.frame + ")", 3);

		array<string> roles;
		roles.insertLast("anti_air");
		roles.insertLast("air");
		roles.insertLast("bomber");
		// Surface roles as defined in SURFACE_ROLES above
		for (uint i = 0; i < SURFACE_ROLES.length(); ++i) {
			roles.insertLast(SURFACE_ROLES[i]);
		}
		roles.insertLast("sub");
		roles.insertLast("anti_sub");

		// Role *index*, not mask - see UpdateEnemyThreatCache above.
		int roleType = 0;
		for (uint i = 0; i < roles.length(); ++i) {
			const string roleName = roles[i];
			float cost = 0.f;
			if (roleTypeCache.get(roleName, roleType)) {
				GenericHelpers::LogUtil("[Military] UpdateEnemyCostCache: querying role '" + roleName + "' type=" + roleType, 4);
				cost = aiEnemyMgr.GetEnemyCost(roleType);
			} else {
				GenericHelpers::LogUtil("[Military] UpdateEnemyCostCache: no role index for '" + roleName + "'", 2);
			}
			// Sanitize cost from enemy manager
			if (!(cost == cost) || cost < 0.f) {
				cost = 0.f;
			} else if (cost > 1e12f) {
				// Clamp garbage large values
				cost = 0.f;
			} else if (cost > 0.f && cost < 1e-38f) {
				// Clamp denormals to zero to avoid pathological floats
				cost = 0.f;
			}
			g_cachedRoleCosts.set(roleName, cost);
			GenericHelpers::LogUtil("[Military] Cost cache role '" + roleName + "' = " + cost, 4);
		}

		// Aggregate into layers using the cached role costs
		g_cachedTotalAirCost     = 0.f;
		g_cachedTotalSurfaceCost = 0.f;
		g_cachedTotalWaterCost   = 0.f;

		// Air: anti-air + air + bomber
		g_cachedTotalAirCost += GetCachedRoleCost("anti_air");
		g_cachedTotalAirCost += GetCachedRoleCost("air");
		g_cachedTotalAirCost += GetCachedRoleCost("bomber");

		// Surface: assault/skirm/riot/artillery/heavy/super/raider/support/builder
		for (uint i = 0; i < SURFACE_ROLES.length(); ++i) {
			g_cachedTotalSurfaceCost += GetCachedRoleCost(SURFACE_ROLES[i]);
		}

		// Water: submarines + anti-submarines
		g_cachedTotalWaterCost += GetCachedRoleCost("sub");
		g_cachedTotalWaterCost += GetCachedRoleCost("anti_sub");

		g_cachedEnemyPlayerCount = ai.GetEnemyTeamSize();
		if (g_cachedEnemyPlayerCount < 1) {
			g_cachedEnemyPlayerCount = 1;
		}
		g_cachedEnemySurfaceCostPerPlayer = g_cachedTotalSurfaceCost / float(g_cachedEnemyPlayerCount);
		g_cachedEnemyAirCostPerPlayer     = g_cachedTotalAirCost / float(g_cachedEnemyPlayerCount);
		g_cachedEnemyWaterCostPerPlayer   = g_cachedTotalWaterCost / float(g_cachedEnemyPlayerCount);

		GenericHelpers::LogUtil(
			"[Military] Cost cache aggregates | air=" + g_cachedTotalAirCost +
			" surface=" + g_cachedTotalSurfaceCost +
			" water=" + g_cachedTotalWaterCost +
			" | enemyPlayerCount=" + g_cachedEnemyPlayerCount +
			" surfacePerPlayer=" + g_cachedEnemySurfaceCostPerPlayer +
			" airPerPlayer=" + g_cachedEnemyAirCostPerPlayer +
			" waterPerPlayer=" + g_cachedEnemyWaterCostPerPlayer,
			3
		);
	}

	// Helper to safely read a cached role threat; returns 0 if missing.
	float GetCachedRoleThreat(const string &in roleName)
	{
		float threat = 0.f;
		if (g_cachedRoleThreats.get(roleName, threat)) {
			// Centralized NaN/negative/denormal guards for all threat consumers
			if (!(threat == threat) || threat < 0.f) {
				threat = 0.f;
			} else if (threat > 1e12f) {
				threat = 0.f;
			} else if (threat > 0.f && threat < 1e-38f) {
				threat = 0.f;
			}
			return threat;
		}
		return 0.f;
	}

	// Helper to safely read a cached role cost; returns 0 if missing.
	float GetCachedRoleCost(const string &in roleName)
	{
		float cost = 0.f;
		if (g_cachedRoleCosts.get(roleName, cost)) {
			// Centralized NaN/negative/denormal guards for all cost consumers
			if (!(cost == cost) || cost < 0.f) {
				cost = 0.f;
			} else if (cost > 1e12f) {
				cost = 0.f;
			} else if (cost > 0.f && cost < 1e-38f) {
				cost = 0.f;
			}
			return cost;
		}
		return 0.f;
	}

	// Convenience accessors for derived enemy surface metrics.
	float GetEnemySurfaceCostPerPlayer()
	{
		return g_cachedEnemySurfaceCostPerPlayer;
	}

	float GetEnemyAirCostPerPlayer()
	{
		return g_cachedEnemyAirCostPerPlayer;
	}

	float GetEnemyWaterCostPerPlayer()
	{
		return g_cachedEnemyWaterCostPerPlayer;
	}

	int GetEnemyPlayerCount()
	{
		return g_cachedEnemyPlayerCount;
	}

	// Convenience accessor to retrieve current cached layer weights and totals, without recomputing.
	void GetEnemyLayerWeights(float &out airWeight, float &out surfaceWeight, float &out waterWeight,
							  float &out totalAirThreat, float &out totalSurfaceThreat, float &out totalWaterThreat)
	{
		airWeight           = g_cachedAirWeight;
		surfaceWeight       = g_cachedSurfaceWeight;
		waterWeight         = g_cachedWaterWeight;
		totalAirThreat      = g_cachedTotalAirThreat;
		totalSurfaceThreat  = g_cachedTotalSurfaceThreat;
		totalWaterThreat    = g_cachedTotalWaterThreat;
	}

}  // namespace Military
