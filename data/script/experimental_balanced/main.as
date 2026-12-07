#include "../src/setup.as"
#include "../src/helpers/common/generic_helpers.as"
#include "../src/global.as"
#include "../src/maps.as"
#include "../src/types/strategy.as" // for StrategyUtil names when logging

namespace Main {

	// Weighted strategy configuration for HARD difficulty.
	// Values are likelihoods in [0.0, 1.0] for enabling a given strategy.
	// Adjust these to tune how often a strategy is chosen at game start.
	namespace StrategyWeights {
		float Tech_Spam_Rush = 0.85f;   // 85% chance
		float Tech_T3_RUSH = 0.35f;   // 35% chance
		float Tech_NUKE_RUSH = 0.25f; // 25% chance
		float Tech_T2_RUSH = 0.25f; // Independent finite heavy rush; TECH keeps the heavies (D-449)
	}

	// Decide a boolean from a probability using AiDice with two weights: off vs on.
	bool DecideEnabled(float probability) {
		// Clamp to [0,1]
		float p = AiMax(0.0f, AiMin(probability, 1.0f));
		// Build weights {off, on}
		array<float>@ w = array<float>(2);
		w[0] = 1.0f - p;
		w[1] = p;
		int idx = AiDice(w);
		return (idx == 1);
	}

	void ApplyTechStrategyWeights() {
		// Start fresh (no strategies), then enable per dice outcome
		Global::RoleSettings::Tech::StrategyMask = 0;

		if (DecideEnabled(StrategyWeights::Tech_Spam_Rush)) {
			Global::RoleSettings::Tech::EnableStrategy(Strategy::SPAM_RUSH);
		}
		if (DecideEnabled(StrategyWeights::Tech_T3_RUSH)) {
			Global::RoleSettings::Tech::EnableStrategy(Strategy::T3_RUSH);
		}
		if (DecideEnabled(StrategyWeights::Tech_NUKE_RUSH)) {
			Global::RoleSettings::Tech::EnableStrategy(Strategy::NUKE_RUSH);
		}

		// Append the new draw: preserve the order of the three established rolls.
		if (DecideEnabled(StrategyWeights::Tech_T2_RUSH)) {
			Global::RoleSettings::Tech::EnableStrategy(Strategy::T2_RUSH);
		}

		GenericHelpers::LogUtil(
			"[Strategy] (EXPERIMENTAL BALANCED) Decided: Tech mask=" + Global::RoleSettings::Tech::StrategyMask +
			" (" + StrategyUtil::NamesFromMask(Global::RoleSettings::Tech::StrategyMask) + ")",
			2);
	}

	void AiMain()
	{
		Global::RoleSettings::MexOwnershipEnabled = true;
		// Also initialize before setupMap (and when reconstructing a saved game).
		aiEconomyMgr.SetMexOwnership(true, Global::RoleSettings::MexOwnershipSeconds);
		// D-352: mex ownership by theatre (home, sea, lanes, the race); the claim
		// numbers go out with the roster once the role and start are known.
		Global::RoleSettings::MexClaim::TheatresEnabled = true;
		Team::MexClaim::Setup();
		Global::RoleSettings::Air::FundFirstLab = true;
        Global::Commander::AfusDefenceRadius = Global::Commander::BaseRadius;
        Global::Commander::FrontRecovery = true;
        Global::Commander::FrontMexSeconds = 1.f;
        Global::RoleSettings::Tech::EcoFlakEnabled = true;
        Global::LolCannon::Enabled = true; // Ragnarok/Calamity/Starfall only via the gated FRONT/TECH program (owner 2026-10-21)
		GenericHelpers::LogUtil("Running AiMain()", 1);

        // The opening Tick must search for gaps and raid just like later scouts.
        Global::ScoutRaid::KeepNativeScouts = 0;

		// Air-factory gate. Native CEnemyManager::IsAirValid() tests
		//     GetEnemyThreat(AA) <= maxAAThreat
		// and CFactoryManager/CFactoryData use it to suspend air production.
		// Raise the ceiling far above any reachable AA threat so air is always
		// buildable. This is the supported replacement for the removed
		// Military::AiIsAirValid hook (upstream a78e0f6c, 2025-11-02).
		// Runs after CEnemyManager::ReadConfig() (AllyTeam.cpp:81), so it wins
		// over the quota.aa_threat value derived from map size.
		aiEnemyMgr.maxAAThreat = 1.0e30f;

		GenericHelpers::LogUtil("registerMaps", 1);
		Maps::registerMaps();
		// Start pick (2026-11-11): send our own start point, a map StartSpot inside our box
		// (systems/world/start_pick.as; needs BAR PR #9749)
		Global::StartPick::Enabled = true;
		StartPick::Run();
		// Map + profile setup deferred until first factory selection in AiGetFactoryToBuild

		// HARD difficulty strategy selection: decide per-weight which strategies to enable for the TECH role
		ApplyTechStrategyWeights();

		
		// for (Id defId = 1, count = ai.GetDefCount(); defId <= count; ++defId) {
		// 	CCircuitDef@ cdef = ai.GetCircuitDef(defId);
		// 	if (cdef.costM >= 200.f && !cdef.IsMobile() && aiEconomyMgr.GetEnergyMake(cdef) > 1.f)
		// 		cdef.AddAttribute(Unit::Attr::BASE.type);  // Build heavy energy at base
		// }

		// Example of user-assigned custom attributes
		array<string> names = {Factory::armalab, Factory::coralab, Factory::armavp, Factory::coravp,
			Factory::armaap, Factory::coraap, Factory::armasy, Factory::corasy};
		for (uint i = 0; i < names.length(); ++i)
			Factory::userData[ai.GetCircuitDef(names[i]).id].attr |= Factory::Attr::T2;
		names = {Factory::armshltx, Factory::corgant, Factory::leggant};
		for (uint i = 0; i < names.length(); ++i)
			Factory::userData[ai.GetCircuitDef(names[i]).id].attr |= Factory::Attr::T3;

		ApplyProfileSettings();
        SeaDebug::supported=true;
	}

    void AiSuperWeaponFired(CCircuitUnit@ unit, const AIFloat3& in aim)
    {
        ArtilleryPolicy::Fired(unit, aim);
        LolCannon::Fired(unit, aim);   // owner 2026-10-27: the first strike's area is scouted
    }
    void AiUnitDestroyed(CCircuitUnit@ unit)
    {
        ArtilleryPolicy::Removed(unit);
        SeaNativeWaves::Destroyed(unit);
    }

	void AiUpdate()  // SlowUpdate, every 30 frames with initial offset of skirmishAIId
	{
		ArtilleryPolicy::Check(Global::AISettings::Role == AiRole::FRONT);  // D-495
        Lanes::Poll(); // complete async surveys for every role before consumers run
        AmphibiousOps::Tick();
        ScoutRaid::Tick(); // D-296: no-op unless the profile JSON enables scout raids
		Commands::DrawTick();   // the widget's map drawing, paced under the server's flood guard
		// Update cached enemy threat information roughly every 10 seconds (300 frames).
		//if ((ai.frame % (10 * SECOND)) == 0) {
		Military::UpdateEnemyThreatCache();
		Military::UpdateEnemyCostCache();
        Aggression::Update();
        CommanderCombat::Update();
        BattleGroupSize::Update();  // D-501: battle group size target from the army

		if (Global::profileController !is null) {
			Global::profileController.MainUpdate();
		}
		Team::Roster::Update();  // announce ourselves to allied BARb instances until the roster is complete
		Spam::Update();          // economy-gated spam: activation, focus rotation
		Team::Ferry::Update();   // transport ferry: hand-over on arrival, run polling
		Team::SeaAssist::Update();  // SEA seeds a TACTICAL ally with a construction ship
		Team::Donation::Update();   // a teammate without T2 asks TECH for a constructor
		RezReplenish::Update();     // rez bot stat lines; replenishment state and sharing (owner, 2026-10-26)
		Team::CheckOrphaned();   // recover lost mobile constructors through TECH
	}

	void AiMessage(const string& in msg, int fromTeamId)  // AiSendMessage from an allied BARb instance
	{
		if (SeaCombat::HandleMessage(msg, fromTeamId)) return;
		if (SeaSquads::HandleMessage(msg, fromTeamId)) return;
		Team::HandleMessage(msg, fromTeamId);
	}

	void AiLuaMessage(const string& in data)  // Spring.SendSkirmishAIMessage(teamID, msg) from the local LuaUI
	{
		if (!Team::Recovery::HandleLua(data) && !Commands::Handle(data)) {
			GenericHelpers::LogUtil("[AI][LuaMessage] ignored: " + data, 3);
		}
	}

	//Use this to modify global.as and apply difficulty/profile settings
	void ApplyProfileSettings()
	{
        // Native RR04 owns surface combat; scripted operations retain the
        // submarine cohorts that native surface tasks cannot represent.
        Global::RoleSettings::Sea::NativeSurfaceCombat = true;
        Global::RoleSettings::Sea::RR04Combat = true;
        Global::RoleSettings::Sea::RR04ScoutAvoidStaticDefences = true;
        Global::RoleSettings::Sea::ScoutStaticDefenceMargin = 256.0f;
        Global::RoleSettings::Sea::StaticDefenceMinimumShips = 7;
        Global::RoleSettings::Sea::MinimumAttackShips = 1;
        Global::RoleSettings::Sea::StaticDefenceRangeMargin = 128.0f;
        Global::RoleSettings::Sea::FleetFormationColumns = 5;
        Global::RoleSettings::Sea::FleetFormationLeash = 600.0f;
        Global::RoleSettings::Sea::FleetLaneSpacing = 56.0f;
        Global::RoleSettings::Sea::FleetRowSpacing = 64.0f;
        Global::RoleSettings::Sea::MilitaryAttackThreshold = 150.0f;
        Global::RoleSettings::Sea::MilitaryAttackScale = 1.0f;
        Global::RoleSettings::Sea::MilitaryAttackWaitSeconds = 0.0f;
        Global::RoleSettings::Sea::FleetOperations = false;
        Global::RoleSettings::Sea::AssaultSubResponse = true;
        Global::RoleSettings::Sea::AssaultSubResponseMinimum = 3;
        Global::RoleSettings::Sea::AssaultSubResponseRatio = 2.0f;
        Global::RoleSettings::Sea::NativeSurfaceMetalWaves = false;
        Global::RoleSettings::Sea::NativeSurfaceReinforcements = false;
        Global::RoleSettings::Sea::SmallBoatBase = 1;
        Global::RoleSettings::Sea::SmallBoatAirMax = 3;
        Global::RoleSettings::Sea::SmallBoatAirFleetMetal = 1500.0f;
        Global::RoleSettings::Sea::ScoutSteadyTarget = 1;
        Global::RoleSettings::Sea::ScoutReplacementSeconds = 0.0f;
        Global::RoleSettings::Sea::NativeSurfaceRallyFraction = 0.25f;
        Global::RoleSettings::Sea::NativeSurfaceWaveMinShips = 1;
        Global::RoleSettings::Sea::NativeSurfaceWaveMaximumShips = 30;
        Global::RoleSettings::Sea::NativeSurfaceWaveStagingMinimumSeconds = 30;
        Global::RoleSettings::Sea::NativeSurfaceWaveStagingMaximumSeconds = 45;
        Global::RoleSettings::Sea::NativeSurfaceWaveMinPower = 150.0f;
        Global::RoleSettings::Sea::NativeSurfaceFailureGrowthShips = 2;
        Global::RoleSettings::Sea::NativeSurfaceFailureMaximumShips = 16;
        Global::RoleSettings::Sea::NativeSurfaceFailureResetSeconds = 60;
        Global::RoleSettings::Sea::NativeSurfaceFailureStrengthRatio = 1.05f;
        Global::RoleSettings::Sea::NativeSurfaceLocalThreats = true;
        Global::RoleSettings::Sea::TidalParallelProjects = 1;
        Global::RoleSettings::Sea::ConverterParallelProjects = 1;
        Global::RoleSettings::Sea::T1ConverterPatchSize = 6;
        Global::RoleSettings::Sea::AssistEconomyProjects = true;
        Global::RoleSettings::Sea::NativeSurfaceEnemyMetalRatio = 1.05f;
        Global::RoleSettings::Sea::NativePacketAlliedCoordination = true;
        Global::RoleSettings::Sea::NativePacketSummarySeconds = 2;
        Global::RoleSettings::Sea::NativePacketSummaryExpirySeconds = 8;
        Global::RoleSettings::Sea::NativePacketAllyWaitSeconds = 45;
        Global::RoleSettings::Sea::NativePacketResumeQuietSeconds = 45;
        Global::RoleSettings::Sea::NativePacketLowContactSeconds = 30;
        Global::RoleSettings::Sea::T1YardMinimumSupport = 2;
        Global::RoleSettings::Sea::NativePacketResumeShipShare = 0.60f;
        Global::RoleSettings::Sea::NativePacketCombinedEnemyRatio = 1.10f;
        Global::RoleSettings::Sea::NativePacketRallyLaneFraction = 0.15f;
        Global::RoleSettings::Sea::NativePacketFallbackLaneStep = 0.15f;
        Global::RoleSettings::Sea::FleetThreatRangeMargin = 500.0f;
        Global::RoleSettings::Sea::AirNavalSupportExpirySeconds = 20;
        Global::RoleSettings::Sea::VictoryQuietSeconds = 180;
        Global::RoleSettings::Sea::VictorySurfaceReserve = 36;
        Global::RoleSettings::Sea::InvasionSecureCoverage = 0.985f;
        Global::RoleSettings::Sea::TechSaveTrickle = 1;
        Global::RoleSettings::Sea::TechSaveContestedTrickle = 1;
        Global::RoleSettings::Sea::TechSaveContestedScreenMetal = 1400.0f;
        Global::RoleSettings::Sea::TechMinimumMetalIncome = 30.0f;
        Global::RoleSettings::Sea::TechMinimumScreenShips = 5;
        Global::RoleSettings::Sea::TechContestedYardTargetSeconds = 240.0f;
        Global::RoleSettings::Sea::TechContestedMinimumTurrets = 0;
        Global::RoleSettings::Sea::TechYardTargetSeconds = 240.0f;
        Global::RoleSettings::Sea::TechMinimumTurrets = 0;
        Global::RoleSettings::Sea::TechSaveMaxSeconds = 360.0f;
        Global::RoleSettings::Sea::NativeSurfaceSmallContactMetal = 1200.0f;
        Global::RoleSettings::Sea::NativeSurfaceSmallContactMinShips = 1;
        Global::RoleSettings::Sea::NativeSurfaceWaveTimeoutSeconds = 120;
        Global::RoleSettings::Sea::NativeSurfaceUrgentMinShips = 1;
        Global::RoleSettings::Sea::NativeSurfaceUrgentHomeMetal = 1.0f;
        Global::RoleSettings::Sea::SquadControl = true;
        Global::RoleSettings::Sea::SquadOpposingStarts = true;
        Global::RoleSettings::Sea::SquadMinShips = 1;
        Global::RoleSettings::Sea::SquadBreakoutShips = 20;
        Global::RoleSettings::Sea::SquadBreakoutStartSeconds = 900;
        Global::RoleSettings::Sea::SquadBreakoutStep = 5;
        Global::RoleSettings::Sea::SquadBreakoutSeconds = 30;
        Global::RoleSettings::Sea::SquadWaveGrowth = 0;
        Global::RoleSettings::Sea::SquadSharedWaypoint = true;
        Global::RoleSettings::Sea::SquadAttackWaypointMaximum = 4;
        Global::RoleSettings::Sea::SquadLossShare = 0.4f;
        Global::RoleSettings::Sea::SquadCasualtyLossShare = 0.75f;
        Global::RoleSettings::Sea::SquadLargeFleetShips = 30;
        Global::RoleSettings::Sea::SquadLargeFleetLossShare = 0.50f;
        Global::RoleSettings::Sea::SquadCasualtyOverfillShare = 0.10f;
        Global::RoleSettings::Sea::SquadCasualtyRegroupRadius = 100.0f;
        Global::RoleSettings::Sea::SquadReleaseCohesionRadius = 100.0f;
        Global::RoleSettings::Sea::SquadCasualtyMoveSeconds = 12;
        Global::RoleSettings::Sea::ForwardRepairHealth = 0.50f;
        Global::RoleSettings::Sea::SquadronPushHealth = 0.50f;
        Global::RoleSettings::Sea::SquadRegroupArrivalRadius = 100.0f;
        Global::RoleSettings::Sea::SquadLegReleaseShare = .85f;
        Global::RoleSettings::Sea::SquadPressureSeconds = 3;
        Global::RoleSettings::Sea::SquadPressureHoldSeconds = 15;
        Global::RoleSettings::Sea::SquadPressureCooldownSeconds = 20;
        Global::RoleSettings::Sea::SquadPressureStep = 0.05f;
        Global::RoleSettings::Sea::SquadPressureMinimumStep = 500.0f;
        Global::RoleSettings::Sea::SquadPressureMaximumStep = 800.0f;
        Global::RoleSettings::Sea::SquadPressureResumeShare = 90;
        Global::RoleSettings::Sea::SquadGatherRouteRefreshSeconds = 15;
        Global::RoleSettings::Sea::SquadMinPower = 150.0f;
        Global::RoleSettings::Sea::ScoutOpeningChance = 1.0f;
        Global::RoleSettings::Sea::ScoutOpeningCount = 3;
        Global::RoleSettings::Sea::RezSubShipsPerUnit = 5;
        Global::RoleSettings::Sea::RezSubFleetShipCap = 0;
        Global::RoleSettings::Sea::RezSubMaximum = 50;
        Global::RoleSettings::Sea::PreferStrongestInRange = true;
        Global::RoleSettings::Sea::SquadAttackScale = 1.0f;
        Global::RoleSettings::Sea::SquadFightWorthShare = 1.05f;
        Global::RoleSettings::Sea::FleetStrafeStep = 384.0f;
        Global::RoleSettings::Sea::SeaLaneShoreClearance = 300.0f;
        Global::RoleSettings::Sea::SquadRallyMinimum = 0.05f;
        Global::RoleSettings::Sea::SquadRallyThreatStep = 0.05f;
        Global::RoleSettings::Sea::SquadGatherFallbackStep = 0.10f;
        Global::RoleSettings::Sea::AlliedHarborDefenseRadius = 2400.0f;
        Global::RoleSettings::Sea::AlliedHarborDefenseShare = 0.5f;
        Global::RoleSettings::Sea::FleetLegLength = 500.0f;
        // Stable local squads decide their own launches. Joint allied fleet
        // coordination remains opt-in outside this profile.
        Global::RoleSettings::Sea::JointFleet = false;
        Global::RoleSettings::Sea::MilitaryAttackThreshold = 150.0f;
        Global::RoleSettings::Sea::MilitaryAttackScale = 1.0f;
        Global::RoleSettings::Sea::MilitaryAttackWaitSeconds = 0.0f;
        Global::RoleSettings::Sea::FleetAssemblySeconds = 0.0f;
        Global::RoleSettings::Sea::MilitaryRaidMinPower = 40.0f;
        Global::RoleSettings::Sea::MilitaryRaidAvgPower = 150.0f;
        // RR04 targets two T1 frigates per destroyer; keep the existing
        // submarine share, emergency counters and recovery-sub production.
        Global::RoleSettings::Sea::CortexTierOneRatios = array<float> = {0.25f, 2.0f, 1.0f};
        Global::RoleSettings::Sea::LegionTierOneRatios = array<float> = {0.25f, 2.0f, 1.0f};
        // Owner 2026-12-02: T1 two assault frigates per destroyer; T2 one battleship per three cruisers.
        Global::RoleSettings::Sea::ArmadaTierOneRatios = array<float> = {0.25f, 2.0f, 1.0f};
        Global::RoleSettings::Sea::PreT2SurfaceShipsBeforeSubmarine = 6;
        Global::RoleSettings::Sea::CruisersPerBattleship = 3;
        Global::RoleSettings::Sea::CapitalAfterCruisers = 3;
        Global::RoleSettings::Sea::MaxBattleships = 5;
        Global::RoleSettings::Sea::FlagshipRequiredCruisers = 15;
        Global::RoleSettings::Sea::FlagshipRequiredBattleships = 5;
        Global::RoleSettings::Sea::T2PacketRequiredCruisers = 3;
        Global::RoleSettings::Sea::T2PacketRequiredBattleships = 1;
        Global::RoleSettings::Sea::FrigateDestroyerScreen = true;
        Global::RoleSettings::Sea::PreferStrongestInRange = true;
        Global::RoleSettings::Sea::T1SubmarinesAfterT2Fusions = 2;
        Global::RoleSettings::Sea::T2ConstructionShips = 3;
        Global::RoleSettings::Sea::T2EconomyTemplate = true;
        // Keep the 2x2 grid for compact fallback sites.
        Global::RoleSettings::Sea::EconomyTurretSide = 2;
        Global::RoleSettings::Sea::T2EconomyCaretakerTarget = 9;
        Global::RoleSettings::Sea::T2EconomyArmadaFusionTarget = 4;
        Global::RoleSettings::Sea::T2EconomyOtherFusionTarget = 6;
        Global::RoleSettings::Sea::MaxFlagships = 10;
        Global::RoleSettings::Sea::FlagshipJammerEscort = 1;
        Global::RoleSettings::Sea::FlagshipAAEscort = 5;
        Global::RoleSettings::Sea::ReclaimTidalsForT2 = true;
        Global::RoleSettings::Sea::ReclaimT1ConvertersForT2 = true;
        Global::RoleSettings::Sea::ContinuousEconomy = true;
        Global::RoleSettings::Sea::OpeningTidals = 3;
        Global::RoleSettings::Sea::OpeningMexes = 3;
        Global::RoleSettings::Sea::OpeningMexRadius = 1400.0f;
        Global::RoleSettings::Sea::RecoverySplitRoles = true;
        Global::RoleSettings::Sea::RecoveryScanSeconds = 5;
        Global::RoleSettings::Sea::RepairRequireRecovery = true;
        Global::RoleSettings::Sea::RecoveryMetalLowFraction = 0.25f;
        Global::RoleSettings::Sea::RecoveryMetalResumeFraction = 0.25f;
        Global::RoleSettings::Sea::TidalEnergyIncomeMinimum = 2400.0f;
        Global::RoleSettings::Tech::EarlyGantryEnabled = true;
        // Gantry turrets (owner, 2026-10-26; tested 2026-10-27 in 69 headless 8v8 games): every builder and
        // turret builds the gantry block's turret frames first, the block opens at 80% of the gantry's income gate, and
        // the T1 air plant keeps 4 more T1 air constructors for it (src/settings/roles/tech.as GantryNano*, off there)
        Global::RoleSettings::Tech::GantryNanoFirst = true;
        Global::RoleSettings::Tech::GantryNanoPrebuildShare = 0.8f;
        Global::RoleSettings::Tech::GantryNanoExtraAirCons = 4;
        Global::RoleSettings::Tech::HeavyAlternate = true; // owner 2026-10-22: late heavy batches alternate Thor / Titan (land and amphibious)
        // owner 2026-10-26: after the t3rush units, every TECH gantry alternates these pairs, first unit first, on every map
        Global::RoleSettings::Tech::HeavyPairArmada = array<string> = {"armbanth", "armthor"};         // Titan, Thor
        Global::RoleSettings::Tech::HeavyPairCortex = array<string> = {"corkorg", "corcat"};           // Juggernaut, Catapult
        Global::RoleSettings::Tech::HeavyPairLegion = array<string> = {"legeheatraymech", "legelrpcmech"}; // Sol Invictus, Astraeus
        // TECH t3rush gantry turrets (owner, 2026-10-18): a random 14-20 construction turrets while the gantry goes up,
        // then a slower climb to 40 over the 5 minutes after it stands (src/settings/roles/tech.as T3RushTurrets*, off there)
        Global::RoleSettings::Tech::T3RushTurretsMin = 14;
        Global::RoleSettings::Tech::T3RushTurretsMax = 20;
        Global::RoleSettings::Tech::T3RushTurretsRampSeconds = 300;
        Global::RoleSettings::Tech::T3RushTurretsRampTo = 40;
        Global::RoleSettings::Front::VehicleTankOpenerChance = 0.0f;
        // D-471 (owner, 2026-11-04): Cortex vehicles open Rascal scout, then ten Incisors.
        Global::RoleSettings::Front::VehicleTankOpenerChanceCortex = 1.0f;
		// FRONT (owner, 2026-10-17): two FRONTs each build a spam lab for an edge lane, left and right
		// (src/settings/shared/spam.as EdgeLanesEnabled, off there; systems/combat/edge_lanes.as)
		Global::Spam::EdgeLanesEnabled = true;
		// Rez bots (owner, 2026-10-26; src/settings/shared/rez_replenish.as, off there): a FRONT T1 bot lab keeps
		// rez bots at the army-metal table (3 above 1200; from 2500 to 10000 floor(25% of army / 130) per 500, 4 ... 19),
		// taking a Spam pump lab back while short; vehicle-plant allies below 3 ask a bot-lab ally for some
		Global::RezReplenish::Enabled = true;
		Global::RezReplenish::Scale = true;
		Global::RezReplenish::ShareEnabled = true;
		// owner, 2026-10-28 ("install second rez lab"): once Spam pumps the first bot lab a second T1 bot lab
		// keeps the rez bots and the gifts; it spams on the first lab's lane from 1.5x the spam-start income
		Global::RezReplenish::SecondLab = true;
	}

}  // namespace Main
