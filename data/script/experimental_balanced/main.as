#include "../src/setup.as"
#include "../src/helpers/common/generic_helpers.as"
#include "../src/global.as"
#include "../src/maps.as"
#include "../src/types/strategy.as" // for StrategyUtil names when logging

namespace Main {

	// One roll (owner, 2026-10-30): exactly one rush, T3 35%, heavy T2 25%, nuke 25%, capital 10%; the 5% left is "none".
	// Roll 2, on its own, adds the spam rush at Tech_Spam_Rush (85%); SingleRoll true would skip it.
	// History: two rolls from 2026-10-17 (nuke 25%, T3 35%, heavy 25%, none 15%; spam 85%), T3 100% from 2026-10-26,
	// T3 35% / heavy 25% / nuke 25% / capital 10% / none 5% from 2026-10-27 evening, T3 80% / nuke 10% / heavy 5% / capital 5% from 2026-10-28.
	namespace StrategyWeights {
		bool SingleRoll = false;      // owner, 2026-10-27: the separate spam roll stays on
		float Tech_NUKE_RUSH = 0.25f; // owner, 2026-10-30 (was 0.10)
		float Tech_T3_RUSH = 0.35f;   // owner, 2026-10-30 (was 0.80)
		float Tech_T2_RUSH = 0.25f;   // owner, 2026-10-30 (was 0.05): the finite heavy-delivery rush (TechHeavyRush)
		float Tech_CAPITAL_RUSH = 0.10f; // owner, 2026-10-30 (was 0.05): T2-plant capital ships with fighter escorts (TechCapitalRush)
		float Tech_Spam_Rush = 0.85f; // roll 2
		// roll 3, on its own (owner, 2026-11-02): the heavy LRPC block at 500 metal/s
		// (settings/shared/lrpc_block.as, systems/construction/lrpc_block.as)
		float Tech_LRPC_BLOCK = 0.60f;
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

		// Roll 1: one main rush, mutually exclusive (any weight left below 1.0 is "none")
		const float wNuke = AiMax(0.0f, StrategyWeights::Tech_NUKE_RUSH);
		const float wT3 = AiMax(0.0f, StrategyWeights::Tech_T3_RUSH);
		const float wT2 = AiMax(0.0f, StrategyWeights::Tech_T2_RUSH);
		const float wCapital = AiMax(0.0f, StrategyWeights::Tech_CAPITAL_RUSH);
		array<float>@ w = array<float>(5);
		w[0] = wNuke;
		w[1] = wT3;
		w[2] = wT2;
		w[3] = wCapital;
		w[4] = AiMax(0.0f, 1.0f - wNuke - wT3 - wT2 - wCapital);
		const int pick = AiDice(w);
		if (pick == 0) Global::RoleSettings::Tech::EnableStrategy(Strategy::NUKE_RUSH);
		else if (pick == 1) Global::RoleSettings::Tech::EnableStrategy(Strategy::T3_RUSH);
		else if (pick == 2) Global::RoleSettings::Tech::EnableStrategy(Strategy::T2_RUSH);
		else if (pick == 3) Global::RoleSettings::Tech::EnableStrategy(Strategy::CAPITAL_RUSH);

		// Roll 2: the spam rush, on its own (none with the single roll)
		const bool spam = !StrategyWeights::SingleRoll && DecideEnabled(StrategyWeights::Tech_Spam_Rush);
		if (spam) {
			Global::RoleSettings::Tech::EnableStrategy(Strategy::SPAM_RUSH);
		}

		// Roll 3: the heavy LRPC block, on its own (owner, 2026-11-02); drawn last so
		// rolls 1 and 2 keep their draws. Only a TECH builds it.
		Global::LrpcBlock::Enabled = DecideEnabled(StrategyWeights::Tech_LRPC_BLOCK);

		GenericHelpers::LogUtil(
			"[Strategy] (EXPERIMENTAL BALANCED) Decided: Tech mask=" + Global::RoleSettings::Tech::StrategyMask +
			" (" + StrategyUtil::NamesFromMask(Global::RoleSettings::Tech::StrategyMask) + "); roll 1: "
			+ (pick == 0 ? "NUKE_RUSH" : pick == 1 ? "T3_RUSH" : pick == 2 ? "T2_RUSH (heavy rush)" : pick == 3 ? "CAPITAL_RUSH" : "none")
			+ (StrategyWeights::SingleRoll ? " (single roll)" : ", roll 2: spam rush " + (spam ? "on" : "off"))
			+ ", roll 3: heavy LRPC block " + (Global::LrpcBlock::Enabled ? "on" : "off"),
			1);
	}

	void AiMain()
	{
        ThugFireAtWill::Enabled = true;
        // Missing working-copy policy. Existing pending-all overrides retain precedence.
        Global::RoleSettings::Air::BankFunding = true; // AIR: bank funds energy/cons/T2 turrets; far mexes past a small home (owner 2026-10-17)
        Global::RoleSettings::Air::FirstLabBankAssist = false; // off 2026-11-01 (@Barscrewl): Cent's floating support runs alone for the A/B; true brings ours back
        Global::GremlinEcoFire::Enabled = true; // Gremlins scout, firing only at enemy economy (owner 2026-10-19)
        Global::StealthScout::Enabled = true;   // owner 2026-11-16: spy bots + Gremlins scout stale enemy-side sectors, hold fire
        Global::RoleSettings::Tech::LayoutNoRoomRetrySeconds = 1.0f; // owner 2026-10-19: no-room sweep backoff 1-3 s
        Global::RoleSettings::Air::EcoSlotRetrySeconds = 2.0f;      // owner 2026-10-19: one AIR reactor order per slot per 2 s
        Global::RoleSettings::Air::T2HeavyAirIncomeThreshold = 175.0f;
        // owner 2026-11-08: a nuke rush TECH builds 1 silo - no second call (was 18 min, up to 8) and
        // no silo per AFUS (was 1 + AFUS, up to NukeLimit); the FRONT silo grid was removed 2026-11-18 (restore from 040a722e7)
        Global::RoleSettings::Tech::NukeRushSecondCallSeconds = -1;
        Global::RoleSettings::Tech::NukeRushSiloPerAfus = false;
        Global::RoleSettings::Tech::NukeLimit = 15;
        Global::RoleSettings::Tech::HeavyAlternate = true; // owner 2026-10-22: late heavy batches alternate Thor / Titan (land and amphibious)
        // owner 2026-10-26: after the t3rush units, every TECH gantry alternates these pairs, first unit first, on every map
        Global::RoleSettings::Tech::HeavyPairArmada = array<string> = {"armbanth", "armthor", "armbanth", "armvang"}; // owner 2026-11-07: Titan, Thor, Titan, Vanguard on repeat
        Global::RoleSettings::Tech::HeavyMoatedArmada = array<string> = {"armbanth"};                 // owner 2026-10-27: moated: only Titans (Thors cannot cross the water)
        Global::RoleSettings::Tech::HeavyPairCortex = array<string> = {"corkorg", "corcat"};           // Juggernaut, Catapult
        Global::RoleSettings::Tech::HeavyPairLegion = array<string> = {"legeheatraymech", "legelrpcmech"}; // Sol Invictus, Astraeus
        Global::RoleSettings::Tech::NukeRushAfusSiloMetalIncome = 50.0f;
        Global::RoleSettings::Tech::NukeRushAfusSiloEnergyIncome = 2000.0f;
        Global::Military::NoTelchines = true;
        // owner 2026-11-27 (Glitters, AI 14's T1 eco boxed AI 13's T3 in): once the first fusion stands FRONT
        // reclaims its winds, solars, advanced solars and T1 converters (those on an ally's factory path first)
        // and orders no more; the eco ladder stays off (was off 2026-11-08: smrt-test's eco scaling)
        Global::RoleSettings::Front::ReclaimT1EnergyAfterFusion = true;
        Global::RoleSettings::Front::NoT1EcoAfterFusion = true;
        Global::RoleSettings::Front::ReclaimT1EnergyMargin = 1.0f;
        Global::RoleSettings::Front::ReclaimAdvSolarMargin = 1.0f;
        Global::RoleSettings::Front::ReclaimEnergyConcurrent = 6;
        Global::RoleSettings::Front::AllyPaths = true;
        Global::RoleSettings::Front::EcoLadder = false;          // owner 2026-11-08: our FRONT eco ladder off, smrt-test's eco scaling
        Global::RoleSettings::Front::EcoPad = true;              // owner 2026-11-30: mini TECH eco pad after the second fusion (front_eco_pad.as)
        Global::RoleSettings::Front::MexUpgradeFirst = false;    // owner 2026-11-08: our FRONT mex-upgrade pull off
        Global::RoleSettings::Front::DirectGantry = true;        // owner 2026-11-09: T2 constructors order the gantry at 125 M / 5000 E for 10 s (native picker never chose one on smrt-test's eco)
        Global::RoleSettings::Front::EcoLadderGantryMetalIncome = 225.0f;   // owner, 2026-10-25 (175 from 2026-10-18)
        Global::RoleSettings::Front::EcoLadderGantryAfterAdvFusions = 1;
        Global::RoleSettings::Front::EcoLadderLaterAdvFusionAtStart = true;
        Global::RoleSettings::Front::EcoLadderFusionEquivalents = true; // owner 2026-10-31: geos and rezzed fusions of any faction count as fusions
        Global::RoleSettings::Front::OverflowConverters = false; // owner 2026-11-08: off (was 2026-10-31 converter blocks); the per-minute [FRONT][Overflow] log stays on // owner 2026-10-31: energy overflow into T2 converter blocks (front_overflow.as)
        Global::RoleSettings::Front::OverflowSeconds = 10;          // 2026-10-31 arm C: headless A/B (20 s, 3 at once) left 1,000-7,000 E/s over
        Global::RoleSettings::Front::OverflowParallel = 6;
        Global::RoleSettings::Front::OverflowFullBankParallel = 2;
        Global::RoleSettings::Front::OverflowPullSeconds = 5;
        Global::RoleSettings::Front::OverflowExtraT2Seconds = 20;
        Global::RoleSettings::Front::T2FactoryNanos = 6; // owner 2026-10-25: a T2 lab's turrets from its frame (front_factory_nanos.as)
        Global::RoleSettings::Front::T2FactoryNanosMax = 14; // owner 2026-10-25: up to 14 as the metal bank nears overflow
    Global::RoleSettings::Front::GantryCaretakersMin = 10; // owner 2026-11-12: 10-14 turrets on a gantry, T1 constructors requisitioned (front_gantry_nanos.as)
    Global::RoleSettings::Front::GantryCaretakersMax = 14;
        Global::RoleSettings::Front::LabCorridor = true; // owner 2026-10-30: every T2 lab keeps a corridor to the enemy base, mexes only (front_lab_porc.as)
        Global::RoleSettings::Front::LabPorc = true;     // owner 2026-10-30: T2 labs beyond 900 from our start get 2 pop-ups, a heavy plasma and a T2 flak
        Global::RoleSettings::Front::Agitator = true;    // owner 2026-11-01: forward agitator at a front mex / porc 40%+ toward the enemy after the bank hit 50% (front_agitator.as)
        Global::RoleSettings::Front::SpecialPorc = true; // owner 2026-11-01: Rattlesnake / Persecutor / Eviscerator there too while bank > 50%, 10 s min income > 100, a T2 lab stands
        Global::RoleSettings::Front::Tactical = true;    // owner 2026-11-02: Paralyzer / Catalyst / Perdition just inside range of clustered enemy Pulsars / Bulwarks / Bastions near our mexes / porc (front_tactical.as)
        Global::RoleSettings::Front::Recovery = true; // owner 2026-10-19: after losing the base, T1 eco and retake the mexes first (front_recovery.as)
        Global::RoleSettings::Front::TimeTriggerForFirstT2LabMinMetalIncome = 20.0f; // 22-min T2 lab/plant trigger needs +20 metal (AI 11 ordered legavp at +3 after losing its base)
        Global::Team::PinpointerPoolSize = 3;
        Global::Spam::EdgePorcEnabled = true;
        Global::AntiSpam::Enabled = true;  // owner 2026-10-27: hold enemy spam lanes (systems/combat/anti_spam.as)
        Global::FrontRadar::Enabled = true; // owner 2026-10-27: long-range radars just behind the front (systems/combat/front_radar.as)
        Global::FrontRadar::GhostEnabled = true; // owner 2026-10-27: the FRONT commander radars scouted enemy structures out of radar
        Global::Spam::LaneReleaseAtEnd = true;
		Global::RoleSettings::MexOwnershipEnabled = true;
		// Also initialize before setupMap (and when reconstructing a saved game).
		aiEconomyMgr.SetMexOwnership(true, Global::RoleSettings::MexOwnershipSeconds);
		// D-352: mex ownership by theatre (home, sea, lanes, the race); the claim
		// numbers go out with the roster once the role and start are known.
		Global::RoleSettings::MexClaim::TheatresEnabled = true;
		Global::RoleSettings::MexClaim::SeaLaneIslands = true;  // owner 2026-12-16: sea-lane island mexes go to SEA
		Team::MexClaim::Setup();
		Global::RoleSettings::Air::FundFirstLab = true;
		// AIR Armada (owner, 2026-10-17): Liches from 150 metal/s (10 s minimum), launched with each bomber wave,
		// own tiered targets: shields, Pulsar class, anti-nukes/silos, geo, gantries, T2 factories
		// (src/settings/roles/air.as LichesEnabled, off there; systems/air/air_liches.as)
		Global::RoleSettings::Air::LichesEnabled = true;
		// AIR (owner, 2026-10-21): T2 bombers pick tiered economy targets the Liche way (advanced fusion, fusion,
		// T2 converter, advanced geo, factory); the Liches guard the raid's bombers (owner, 2026-10-24)
		// (src/settings/roles/air.as BomberTiersEnabled, off there; systems/air/air_strike_tiers.as)
		Global::RoleSettings::Air::BomberTiersEnabled = true;
        Global::Commander::AfusDefenceRadius = Global::Commander::BaseRadius;
        Global::Commander::FrontRecovery = true;
        Global::Commander::FrontMexSeconds = 1.f;
        Global::RoleSettings::Tech::EcoFlakEnabled = true;
        Global::LolCannon::Enabled = true; // Ragnarok/Calamity/Starfall only via the gated FRONT/TECH program (owner 2026-10-21)
        Global::RoleSettings::Tech::LayoutForwardTurretsEarly = true; // owner 2026-10-19: the forward turret block fills once the economy moves into it
        Global::RoleSettings::Tech::LayoutForwardTurretDemand = true; // owner 2026-10-20: the forward cluster's advanced fusions and converters order its turrets (second round)
        Global::RoleSettings::Tech::AfusAtOnce = 1;                   // owner 2026-10-20: one advanced fusion at a time, whoever orders it
        Global::RoleSettings::Tech::LayoutGrowAnywhere = true;        // owner 2026-10-31: no AFUS/converter stop while buildable ground is left
        Global::RoleSettings::Tech::LayoutGrowRings = 8;
        Global::RoleSettings::Tech::LayoutGrowAheadRings = 4;
        Global::RoleSettings::Tech::LayoutGrowMinScore = 0.6f;
        Global::RoleSettings::Tech::LayoutGrowMaxBoxes = 36;
        // owner 2026-11-01: 16+ turrets in reach of every advanced fusion and
        // converter, 10-20 AFUS on cramped maps, no energy overflow past 10 AFUS
        Global::RoleSettings::Tech::LayoutOverflowSupportColumns = 4;
        Global::RoleSettings::Tech::LayoutOverflowSupportRows = 4;
        Global::RoleSettings::Tech::CompactEcoModuleColumns = 4;
        Global::RoleSettings::Tech::CompactEcoModuleRows = 4;
        Global::RoleSettings::Tech::ConvertPastMetalFullAfus = 10;
        Global::RoleSettings::Tech::CompactEcoModuleTightHaloElmos = 160.0f; // round 2: Coastlines Dry fit one module with a 288 halo
        Global::RoleSettings::Tech::CompactEcoModuleBudget = 400;
        Global::RoleSettings::Tech::LayoutOverflowRings = 12;               // round 2: Carrot Mountains' 8-ring sweep blocked after 3 blocks
        Global::RoleSettings::Tech::LayoutForwardTurretMinimum = 12;  // owner 2026-10-20: T1 constructors put 12 turrets in the forward cluster before helping its economy
		GenericHelpers::LogUtil("Running AiMain()", 1);

        // The opening Tick must search for gaps and raid just like later scouts.
        Global::ScoutRaid::KeepNativeScouts = 0;
        Global::RoleSettings::Tech::HeavyDeliveryFrontEnabled = true;
        Global::RoleSettings::Tech::HeavyDeliveryBlockedSeconds = 5.0f;
        Global::RoleSettings::Tech::HeavyDeliveryFrontProbes = 40;        // owner 2026-11-01: Carrot Incinerators held ~2 min with no front drop
        Global::RoleSettings::Tech::HeavyDeliveryWalkWithoutFront = true; // walk toward the recipient meanwhile, never hold at the factory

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
		// A def is null when its faction is not loaded (Legion off: leggant), so skip it;
		// one null here used to abort AiMain before ApplyProfileSettings (owner 2026-11-12).
		for (uint i = 0; i < names.length(); ++i) {
			CCircuitDef@ fdef = ai.GetCircuitDef(names[i]);
			if (fdef !is null)
				Factory::userData[fdef.id].attr |= Factory::Attr::T2;
		}
		names = {Factory::armshltx, Factory::corgant, Factory::leggant};
		for (uint i = 0; i < names.length(); ++i) {
			CCircuitDef@ fdef = ai.GetCircuitDef(names[i]);
			if (fdef !is null)
				Factory::userData[fdef.id].attr |= Factory::Attr::T3;
		}

		ApplyProfileSettings();
        // owner 2026-12-16: naval static rule (settings/roles/sea.as NavalStatic*).
        if (!aiMilitaryMgr.SetNavalStaticPolicy(Global::RoleSettings::Sea::NavalStaticRule,
            Global::RoleSettings::Sea::NavalStaticSeaOnly,
            Global::RoleSettings::Sea::NavalStaticStandoff,
            Global::RoleSettings::Sea::NavalStaticKeepOut,
            Global::RoleSettings::Sea::NavalStaticPackShips,
            Global::RoleSettings::Sea::NavalStaticGhostVolleys,
            Global::RoleSettings::Sea::NavalStaticEngageBand))
            GenericHelpers::LogUtil("[SEA][StaticRule] policy rejected",1);
        // owner 2026-12-17: the pack's synced attack (settings/roles/sea.as NavalPack*).
        if (!aiMilitaryMgr.SetNavalPackWave(Global::RoleSettings::Sea::NavalPackHoldBand,
            Global::RoleSettings::Sea::NavalPackWaveBand,
            Global::RoleSettings::Sea::NavalPackWaitSeconds,
            Global::RoleSettings::Sea::NavalPackJoinEngaged,
            Global::RoleSettings::Sea::NavalPackAttackSeconds))
            GenericHelpers::LogUtil("[SEA][StaticRule] pack wave rejected",1);
        if (Global::RoleSettings::Sea::SurfaceSkirmish
            && !aiMilitaryMgr.SetSurfacePolicy(Global::RoleSettings::Sea::SurfaceRange,
                Global::RoleSettings::Sea::SurfaceMoveArrival,
                Global::RoleSettings::Sea::UnseenDamageShare,
                Global::RoleSettings::Sea::TaskForceRadius,
                Global::RoleSettings::Sea::UnseenDamageSeconds,
                Global::RoleSettings::Sea::SquadRegroupSeconds,
                Global::RoleSettings::Sea::FleetUnseenDamageShare))
            GenericHelpers::LogUtil("[SEA][Surface] invalid policy",1);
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
        LolCannon::Destroyed(unit);   // owner 2026-11-15: losses round a lolcannon site abandon it
        Economy::MexTracker::UnitDestroyed(unit);   // owner 2026-12-07: lost mexes leave the upgrade list
        EcoRecovery::Destroyed(unit);   // owner 2026-12-10: base wipe recovery (eco_recovery.as), off by default
        DefensiveGroups::UnitLost(unit);   // owner 2026-12-18: losses mounting curtail T1 constructors
    }

	void AiUpdate()  // SlowUpdate, every 30 frames with initial offset of skirmishAIId
	{
		ArtilleryPolicy::VetoLifted = Global::RoleSettings::Front::Agitator;
		ArtilleryPolicy::Check(Global::AISettings::Role == AiRole::FRONT);  // D-495; returns at once while VetoLifted
        Lanes::Poll(); // complete async surveys for every role before consumers run
        AmphibiousOps::Tick();
        ScoutRaid::Tick(); // D-296: no-op unless the profile JSON enables scout raids
        StealthScout::Tick(); // owner 2026-11-16: stealth land scouts + the ally last-seen map
        GremlinEcoFire::Tick(); // Gremlins scout, firing only at enemy economy in reach
        ThugFireAtWill::Tick(); // preserve the working-copy fire-state fallback after task changes
        CommanderKeepOut::Tick(); // 2026-12-20: army units stay out of an enemy commander's bubble (off by default)
		Commands::DrawTick();   // the widget's map drawing, paced under the server's flood guard
		// Update cached enemy threat information roughly every 10 seconds (300 frames).
		//if ((ai.frame % (10 * SECOND)) == 0) {
		Military::UpdateEnemyThreatCache();
		Military::UpdateEnemyCostCache();
        Aggression::Update();
        CommanderCombat::Update();
        FrontWaveEscort::Update();   // T2 tank wave escorts follow their wave (no-op without a wave)
        FrontArtySquad::Update();   // T2 artillery squads follow their lead (no-op without a squad)
        HeavyWave::Update();        // owner 2026-11-24: a held T3 wave launches as a battle squad (no-op otherwise)
        T1VehArtyGroup::Update();   // owner 2026-12-02: a gathered T1 vehicle artillery group moves out
        RocketArtyEscort::Update(); // owner 2026-12-05: a gathered rocket artillery escort moves out to its launchers
        FatboyGroup::Update();      // owner 2026-12-07: a gathered Fatboy group moves out down its lane
        TechRushSquad::Update();    // owner 2026-11-24: the t3rush opening's squad moves out once full
        BattleSquads::Update();     // owner 2026-11-24: lane goals of the launched battle squads
        DefensiveGroups::Tick();
        HeavyLaneGroup::Tick();     // owner 2026-12-18: delivered TECH heavies attack-move down the nearest lane
        LaneReserve::Tick();        // owner 2026-12-06: lane reserve behind the furthest front porc (systems/combat/lane_reserve.as)
        T3Shift::Tick();            // owner 2026-12-06: stocked Brush Guard / lane reserve -> cheap T2 + gantry at +100 (systems/production/t3_shift.as)
        SquadUtility::Update();     // owner 2026-11-29: T3 squad radar / jammer / flak orders and ally gifts
        LaneAir::Update();          // owner 2026-12-18: recent enemy air per lane; T2/T3 squad flak top-ups (systems/combat/lane_air.as)
        PorcFrontLine::Tick();  // owner 2026-11-18: our porc front line for site clearing (systems/world/porc_front_line.as)
        Team::AllyPaths::Tick(); // owner 2026-11-27: publish our T2 lab / gantry exit paths to the allies (systems/team/ally_paths.as)
        T3Unstick::Tick();      // free T3 units penned in by our T1 porc, eco and construction turrets
        SeaConSafety::Tick();   // owner 2026-12-12: naval constructors withdraw from seen enemy ships' reach (systems/sea/sea_con_safety.as)
        AirSightAA::Update();   // owner 2026-11-24: builders that see enemy air drop one AA turret (systems/construction/air_sight_aa.as)
        BattleGroupSize::Update();  // D-501: battle group size target from the army

		if (Global::profileController !is null) {
			Global::profileController.MainUpdate();
		}
		Team::Roster::Update();  // announce ourselves to allied BARb instances until the roster is complete
		OvernukeRecon::Tick();      // owner, 2026-10-28: AIR scouts the overnuke target every 10 launches
		NukeLaunchRecon::Tick();    // owner, 2026-10-31: AIR learns each nuke spot, scouts every 3rd below overnuke
		Spam::Update();          // economy-gated spam: activation, focus rotation
		FrontRadar::Update();    // owner, 2026-10-27: long-range radars at the front (census, allies' list)
		AntiSpam::Update();      // owner, 2026-10-27: spot enemy spam lanes and hold them
		Team::Ferry::Update();   // transport ferry: hand-over on arrival, run polling
		Team::SeaAssist::Update();  // SEA seeds a TACTICAL ally with a construction ship
		Team::Donation::Update();   // a teammate without T2 asks TECH for a constructor
		EcoRecovery::Tick();        // owner 2026-12-10: base wipe recovery; returns at once when off
        RezReplenish::Update();     // rez bot stat lines; replenishment state and sharing (owner, 2026-10-26)
		T1FactoryLock::Update();    // owner, 2026-12-01: T1 labs after the T2 timer (on/off and stat lines)
		Team::CheckOrphaned();   // recover lost mobile constructors through TECH
	}

	void AiMessage(const string& in msg, int fromTeamId)  // AiSendMessage from an allied BARb instance
	{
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
        // Advanced/T2 metal storage is not the normal T1 metal-store quota.
        UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllAdvancedMetalStorages(),3);
        CoverageLanes::previewEnabled = true;
        Global::RoleSettings::Tactical::T3HoversPerSignature = 20;
        Global::RoleSettings::Tactical::T3HoverBatchMinimum = 5;
        Global::RoleSettings::Tactical::T3HoverBatchMaximum = 10;
        Global::RoleSettings::Tech::HarbourSeaEconomy = false;
        Global::RoleSettings::Tech::HarbourT1SeaConstructors = 1;
        Global::RoleSettings::Tech::HarbourT2SeaConstructors = 1;
        Global::RoleSettings::Tech::HarbourSupportNanos = 24;
        Global::RoleSettings::Tech::HarbourMaxFlagships = 10;
        Global::RoleSettings::Tech::HarbourFlagshipJammers = 1;
        Global::RoleSettings::Tech::HarbourFlagshipAntiNukes = 1;
        Global::RoleSettings::Tech::HarbourFlagshipAA = 4;
        Global::RoleSettings::Tech::HarbourFlagshipBattleSubs = 5;
        Global::SeaAssist::DonateToTactical = false;
        // Native RR04 owns surface combat; scripted operations retain the
        // submarine cohorts that native surface tasks cannot represent.
        Global::RoleSettings::Sea::NativeSurfaceCombat = true;
        Global::RoleSettings::Sea::RR04Combat = true;
        Global::RoleSettings::Sea::RR04ScoutAvoidStaticDefences = true;
        Global::RoleSettings::Sea::ScoutStaticDefenceMargin = 256.0f;
        Global::RoleSettings::Sea::StaticDefenceMinimumShips = 5;
        Global::RoleSettings::Sea::MinimumAttackShips = 3;
        Global::RoleSettings::Sea::DefendAttackRatio = 1.08f;
        Global::RoleSettings::Sea::DefendVictorySeconds = 5;
        Global::RoleSettings::Sea::StaticDefenceRangeMargin = 128.0f;
        Global::RoleSettings::Sea::FleetFormationColumns = 5;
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
        Global::RoleSettings::Sea::SmallBoatBase = 3;
        Global::RoleSettings::Sea::ScoutReplacementSeconds = 0.0f;
        Global::RoleSettings::Sea::NativeSurfaceRallyFraction = 0.25f;
        Global::RoleSettings::Sea::NativeSurfaceWaveMinShips = 5;
        Global::RoleSettings::Sea::NativeSurfaceWaveMaximumShips = 30;
        Global::RoleSettings::Sea::PacketGatherReadyShare = 0.90f;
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
        Global::RoleSettings::Sea::T1YardMinimumSupport = 2;
        Global::RoleSettings::Sea::TechSaveTrickle = 1;
        Global::RoleSettings::Sea::TechSaveContestedTrickle = 1;
        Global::RoleSettings::Sea::TechSaveContestedScreenMetal = 1400.0f;
        Global::RoleSettings::Sea::TechMinimumMetalIncome = 20.0f;
        Global::RoleSettings::Sea::TechMinimumScreenShips = 5;
        Global::RoleSettings::Sea::TechContestedYardTargetSeconds = 240.0f;
        Global::RoleSettings::Sea::TechContestedMinimumTurrets = 0;
        Global::RoleSettings::Sea::TechYardTargetSeconds = 240.0f;
        Global::RoleSettings::Sea::TechMinimumTurrets = 0;
        Global::RoleSettings::Sea::TechSaveMaxSeconds = 360.0f;
        Global::RoleSettings::Sea::NativeSurfaceEnemyMetalRatio = 1.05f;
        Global::RoleSettings::Sea::NativeSurfaceSmallContactMetal = 1200.0f;
        Global::RoleSettings::Sea::NativeSurfaceSmallContactMinShips = 5;
        Global::RoleSettings::Sea::NativeSurfaceWaveTimeoutSeconds = 120;
        Global::RoleSettings::Sea::NativeSurfaceUrgentMinShips = 3;
        Global::RoleSettings::Sea::NativeSurfaceUrgentHomeMetal = 1.0f;
        Global::RoleSettings::Sea::SquadControl = true;
        Global::RoleSettings::Sea::SquadOpposingStarts = true;
        Global::RoleSettings::Sea::SquadMinShips = 5;
        Global::RoleSettings::Sea::ActiveFleetRegroupRatio = 1.5f;
        // Owner 2026-12-14: no fleet-health fallback (it parked fleets at the rally); waves are
        // held only by the fleet-strength rule below.
        Global::RoleSettings::Sea::FleetAverageHealthFallback = 0.0f;
        Global::RoleSettings::Sea::FleetAverageHealthResume = 0.0f;
        Global::RoleSettings::Sea::FleetStrengthAttackShare = 0.90f;
        Global::RoleSettings::Sea::FleetHarborReleaseSeconds = 1;
        Global::RoleSettings::Sea::LightAssaultNoRetreat = true;
        Global::RoleSettings::Sea::SquadBreakoutShips = 20;
        Global::RoleSettings::Sea::SquadBreakoutStartSeconds = 900;
        Global::RoleSettings::Sea::SquadBreakoutStep = 5;
        Global::RoleSettings::Sea::SquadBreakoutSeconds = 30;
        Global::RoleSettings::Sea::SquadWaveGrowth = 0;   // owner 2026-12-14: no growing waves
        Global::RoleSettings::Sea::SquadSharedWaypoint = true;
        Global::RoleSettings::Sea::SquadAttackWaypointMaximum = 4;
        Global::RoleSettings::Sea::SquadLossShare = 0.4f;
        Global::RoleSettings::Sea::SquadCasualtyLossShare = 0.75f;
        Global::RoleSettings::Sea::SquadLargeFleetShips = 30;
        Global::RoleSettings::Sea::SquadLargeFleetLossShare = 0.50f;
        Global::RoleSettings::Sea::SquadCasualtyOverfillShare = 0.0f;
        Global::RoleSettings::Sea::SquadCasualtyRegroupRadius = 100.0f;
        Global::RoleSettings::Sea::SquadReleaseCohesionRadius = 160.0f;
        Global::RoleSettings::Sea::SquadCasualtyMoveSeconds = 12;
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
        Global::RoleSettings::Sea::ScoutOpeningChance = 0.5f;
        Global::RoleSettings::Sea::ScoutOpeningCount = 5;
        Global::RoleSettings::Sea::PreferStrongestInRange = true;
        Global::RoleSettings::Sea::SquadAttackScale = 1.0f;
        Global::RoleSettings::Sea::SquadFightWorthShare = 1.05f;
        Global::RoleSettings::Sea::FleetStrafeStep = 384.0f;
        Global::RoleSettings::Sea::SeaLaneShoreClearance = 300.0f;
        Global::RoleSettings::Sea::SeaLaneSpacingWeight = 32.0f;
        Global::RoleSettings::Sea::SeaLaneResourceWeight = 1.5f;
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
        // After the opening 3 cruisers + 1 missile ship, repeat
        // C C C B M: one battleship per three cruisers, with artillery cover.
        Global::RoleSettings::Sea::FleetBattleshipPhaseShips = 4;
        Global::RoleSettings::Sea::FleetPhaseTwoCruisers = 3;
        Global::RoleSettings::Sea::FleetPhaseTwoBattleships = 1;
        Global::RoleSettings::Sea::FleetPhaseTwoMissileShips = 1;
        // A flagship supports the push after either the 10-cruiser/2-battleship
        // screen or three completed naval fusions, retaining AA/sub/home-water gates.
        Global::RoleSettings::Sea::FlagshipRequiredCruisers = 10;
        Global::RoleSettings::Sea::FlagshipRequiredBattleships = 2;
        Global::RoleSettings::Sea::FlagshipRequiredFusions = 3;
        Global::RoleSettings::Sea::FlagshipFleetMetal = 8000.0f;
        Global::RoleSettings::Sea::T2PacketInitialFrontline = 2;
        Global::RoleSettings::Sea::T2PacketFrontlineGrowth = 0;   // owner 2026-12-14: fixed 2, no ratchet
        Global::RoleSettings::Sea::MissileShipMinimumFrontlineT2 = 0;  // owner 12-13 fleet plan: 3 cruisers per missile ship from the first packet (PR #93 had 10)
        Global::RoleSettings::Sea::FrigateDestroyerScreen = true;
        Global::RoleSettings::Sea::LegionFrigateHoverScoutsPerShip = 2;
        Global::RoleSettings::Sea::HoverHoldAdvantage = 1.25f; // gun hulls stand at local parity plus a modest margin
        Global::RoleSettings::Sea::PreferStrongestInRange = true;
        Global::RoleSettings::Sea::T1SubmarinesAfterT2Fusions = 2;
        Global::RoleSettings::Sea::AssaultSubResponse = true;
        Global::RoleSettings::Sea::AssaultSubResponseMinimum = 3;
        Global::RoleSettings::Sea::AssaultSubResponseRatio = 2.0f;
        Global::RoleSettings::Sea::AssaultSubFrontlinePerShip = 2;
        Global::RoleSettings::Sea::SubmarineBattleGroups = true;
        Global::RoleSettings::Sea::SubmarineAdvanceWithoutTarget = true;
        Global::RoleSettings::Sea::SubmarineTargetCommitSeconds = 8;
        Global::RoleSettings::Sea::SubmarineTargetSignalGraceSeconds = 2;
        Global::RoleSettings::Sea::T1SubmarineHomeDefenseMaximum = 15;
        Global::RoleSettings::Sea::T1AttackSubMaximum = 50;
        Global::RoleSettings::Sea::SubmarineBattleFastShips = 4;
        Global::RoleSettings::Sea::SubmarineBattleJoinRadius = 2400.0f;
        Global::RoleSettings::Sea::SubmarineBattleRearGap = 480.0f;
        Global::RoleSettings::Sea::SubmarineBattleRangeFraction = 0.98f;
        Global::RoleSettings::Sea::FirelineSubmarineDefinitions = {
            "armsub","corsub","legnavysub","armserp","corssub","leganavyheavysub"
        };
        Global::RoleSettings::Sea::RR04MinimumAA = 1;
        Global::RoleSettings::Sea::RR04MaximumAA = 8;
        Global::RoleSettings::Sea::FrigatesPerAntiAirShip = 2;
        Global::RoleSettings::Sea::T2ConstructionShips = 3;
        Global::RoleSettings::Sea::T1ConstructionShips = 3;
        Global::RoleSettings::Sea::SeaplaneBranchChance = .45f;
        Global::RoleSettings::Sea::T2EconomyTemplate = true;
        Global::RoleSettings::Sea::EcoPad = true;   // FRONT-style final fallback after the main and compact SEA pads fail
        // Keep the compact 2x2 / one fusion / converter pad between the main template and the final fallback.
        Global::RoleSettings::Sea::EconomyTurretSide = 2;
        Global::RoleSettings::Sea::T2EconomyCaretakerTarget = 9;
        Global::RoleSettings::Sea::T2EconomyArmadaFusionTarget = 4;
        Global::RoleSettings::Sea::T2EconomyOtherFusionTarget = 6;
        Global::RoleSettings::Sea::T2HomeSearchQueries = 16;
        Global::RoleSettings::Sea::T2MaxSupportPerBerth = 24; // cap T2 shipyard-local naval nanos
        Global::RoleSettings::Sea::T1CaretakerTarget = 10;
        Global::RoleSettings::Sea::MaxFlagships = 10;
        Global::RoleSettings::Sea::FlagshipJammerEscort = 1;
        Global::RoleSettings::Sea::FlagshipAAEscort = 4;
        Global::RoleSettings::Sea::ReclaimTidalsForT2 = true;
        Global::RoleSettings::Sea::ReclaimT1ConvertersForT2 = true;
        Global::RoleSettings::Sea::ContinuousEconomy = true;
        Global::RoleSettings::Sea::OpeningTidals = 3;
        Global::RoleSettings::Sea::OpeningMexes = 3;
        Global::RoleSettings::Sea::OpeningMexRadius = 1400.0f;
        Global::RoleSettings::Sea::RecoverySplitRoles = true;
        Global::RoleSettings::Sea::RecoveryScanSeconds = 5;
        Global::RoleSettings::Sea::RecoveryDynamicRoleAssist = true;
        Global::RoleSettings::Sea::RecoveryRepairAreaRadius = 500.0f;
        Global::RoleSettings::Sea::CommanderEnergyStore = true;
        Global::RoleSettings::Sea::CommanderEnergyIncome = 500.0f;
        Global::RoleSettings::Sea::RepairRequireRecovery = true;
        Global::RoleSettings::Sea::RecoveryMetalLowFraction = 0.25f;
        Global::RoleSettings::Sea::RecoveryMetalResumeFraction = 0.25f;
        Global::RoleSettings::Sea::TidalEnergyIncomeMinimum = 2400.0f;
        // Owner 2026-12-16 (Glacial Gap 12-15 replay): SEA grabs and holds water mexes early with T1
        // construction ships and pushes with its fleet (src/settings/roles/sea.as explains each).
        Global::RoleSettings::Sea::KeepOwnMexes = true;            // A
        Global::RoleSettings::Sea::ExpansionFirstWorkers = 2;        // B
        Global::RoleSettings::Sea::ExpansionSpotsPerWorker = 3;
        Global::RoleSettings::Sea::ExpansionWorkforceSeconds = 540;
        Global::RoleSettings::Sea::ExpansionWorkerCap = 5;
        Global::RoleSettings::Sea::EnergyPerMetalT1 = 10.0f;         // C
        Global::RoleSettings::Sea::TidalEnergyIncomeMinimumT1 = 600.0f;
        Global::RoleSettings::Sea::T1MetalStarvedEnergyGate = true;
        Global::RoleSettings::Sea::FleetRallyForwardMex = true;      // D
        Global::RoleSettings::Sea::JointSeaPacket = true;            // E
        Global::RoleSettings::Sea::SurfaceSkirmish = true;
        Global::RoleSettings::Sea::SurfaceProbeRatio = 1.25f;
        // Ally clear message protocol (owner, 2026-10-17; src/systems/team/ally_clear.as), used here by T3 unstick
        Global::Team::AllyClearEnabled = true;
        // T3 unstick (owner, 2026-10-20): a T3 that stops moving while ordered out is freed by reclaiming the T1 porc,
        // T1 eco, T1 construction turrets, T2 flak and T2 pop-up artillery around it (src/settings/shared/t3_unstick.as, off there)
        Global::T3Unstick::Enabled = true;
        // Gantry front clear (owner, 2026-11-27): TECH clears the reserved ground in front of an activated gantry of our own and
        // allied SMRTBARbs' structures before its T3s need T3 unstick (src/roles/tech/tech_gantry_front.as, off there)
        Global::GantryFrontClear::Enabled = true;
        Global::RoleSettings::Tech::EarlyGantryEnabled = true;
        // Gantry turrets (owner, 2026-10-26; tested 2026-10-27 in 69 headless 8v8 games): every builder and
        // turret builds the gantry block's turret frames first, the block opens at 80% of the gantry's income gate, and
        // the T1 air plant keeps 4 more T1 air constructors for it (src/settings/roles/tech.as GantryNano*, off there)
        Global::RoleSettings::Tech::GantryNanoFirst = true;
        Global::RoleSettings::Tech::GantryNanoPrebuildShare = 0.8f;
        Global::RoleSettings::Tech::GantryNanoExtraAirCons = 4;
        Global::RoleSettings::Front::EcoLadderGantryNanoFirst = true;
        // TECH t3rush gantry turrets (owner, 2026-10-18): a random 14-20 construction turrets while the gantry goes up,
        // then a slower climb to 40 over the 5 minutes after it stands (src/settings/roles/tech.as T3RushTurrets*, off there)
        Global::RoleSettings::Tech::T3RushTurretsMin = 14;
        Global::RoleSettings::Tech::T3RushTurretsMax = 20;
        Global::RoleSettings::Tech::T3RushTurretsRampSeconds = 300;
        Global::RoleSettings::Tech::T3RushTurretsRampTo = 40;
        // TECH gantry (owner, 2026-10-17): the nearest spot up to 40% toward the front first, cramped allowed,
        // 24+ turrets, exit clear 480 ahead and leading to the front (src/settings/roles/tech.as GantryNearMaxShare, 0 there)
        Global::RoleSettings::Tech::GantryNearMaxShare = 0.4f;
        // Cent's six-raider opener finished by a constructor (smrt-test f443620e) replaces the tank opener; ours was 0.5f
        Global::RoleSettings::Front::VehicleTankOpenerChance = 0.0f;
        // FRONT vehicles (owner, 2026-10-19): every 3 min from the opener to the first T2 factory, 50% for 5-8
        // medium tanks held at the plant until the last is out (src/settings/roles/front.as VehicleTankMass*, off there)
        Global::RoleSettings::Front::VehicleTankMassChance = 0.4f;
        // owner, 2026-11-12: 40% for 5-8, 10% for 9-12 (was 50% for 5-8)
        Global::RoleSettings::Front::VehicleTankMassBigChance = 0.1f;
        // ... and a T2 vehicle plant all game: every 3 min, 35% for 5-8 Bull/Tiger/Prometheus sent as one attack squad
        // with a jammer, radar and flak vehicle built first, kept at the wave's safe centre (owner, 2026-10-19/20)
        Global::RoleSettings::Front::VehicleT2TankMassChance = 0.3f;
        // owner, 2026-11-12: 30% for 5-8, 5% for 9-12 (was 35% for 5-8); the 15% artillery squad is unchanged
        Global::RoleSettings::Front::VehicleT2TankMassBigChance = 0.05f;
        Global::RoleSettings::Front::VehicleT2WaveEscorts = true;
        // ... and 15% for a faction artillery squad instead (owner, 2026-10-20; systems/production/front_arty_squad.as)
        Global::RoleSettings::Front::VehicleT2ArtySquadChance = 0.15f;
        // ... and a T2 bot lab all game: every 3 min, 50% for a heavy or (half the time) artillery bot squad with a
        // radar, two jammer and a flak bot, moving together behind its longest-ranged unit (owner, 2026-10-31)
        Global::RoleSettings::Front::T2BotSquadChance = 0.5f;
        // owner, 2026-11-12: Armada and Legion heavy 25% -> 20% heavy + 5% superheavy (5-6 Fatboys / 5 Incinerators);
        // a fifth of their heavy rolls. Cortex keeps 25% heavy (5 Mammoths)
        Global::RoleSettings::Front::T2BotSquadSuperShare = 0.2f;
        // FRONT bot labs (owner, 2026-10-19): every 3 min from the opener wave to the first T2 factory, 50% for 10-15
        // Pawns/Grunts or 15-20 Goblins held at the lab until the last is out, then one attack wave (BotWave*, off in src)
        Global::RoleSettings::Front::BotWaveChance = 0.4f;
        // owner, 2026-11-12: 40% for 10-15, 10% for 16-21 (was 50% for 10-15)
        Global::RoleSettings::Front::BotWaveBigChance = 0.1f;
        // ... and T1 vehicle plants the same: every 3 min, 50% for 10-15 Blitz/Incisor/Alaris as one attack wave; Legion bot
        // waves are 10-15 Phobos, no Goblins (owner, 2026-11-07; VehicleRaiderWave*, off in src)
        Global::RoleSettings::Front::VehicleRaiderWaveChance = 0.4f;
        // owner, 2026-11-12: 40% for 10-15, 10% for 16-21 (was 50% for 10-15)
        Global::RoleSettings::Front::VehicleRaiderWaveBigChance = 0.1f;
        // D-471 (owner, 2026-11-04): Cortex vehicles open Rascal scout, then ten Incisors.
        Global::RoleSettings::Front::VehicleTankOpenerChanceCortex = 1.0f;
        // Owner (2026-11-08): Armada vehicle plants hold the ten opener Blitzes at the plant and send them as one
        // raid (11-01 lobby games did this by chance; native raid squads now trickle out). src/settings/roles/front.as
        Global::RoleSettings::Front::VehicleOpenerHoldArmada = true;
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
