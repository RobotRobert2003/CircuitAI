// role: FRONT
#include "../../types/role_config.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/construction/factory_helpers.as"
#include "../../helpers/construction/economy_helpers.as"
#include "../../helpers/construction/guard_helpers.as"
#include "../../helpers/units/unitdef_helpers.as"
// Shared helpers
#include "../../helpers/objectives/objective_helpers.as"
#include "../../helpers/roles/role_limit_helpers.as"
#include "../../global.as"
#include "../../types/terrain.as"
#include "../../systems/production/front_opener.as"
#include "../../systems/production/front_tank_mass.as"
#include "../../systems/production/front_wave_escort.as"
#include "../../systems/production/front_arty_squad.as"
#include "../../systems/production/front_gantry.as"
#include "../../systems/combat/land_siege.as"
#include "../../systems/construction/front_geothermal.as"
#include "../../systems/construction/front_reclaim.as"
#include "../../systems/construction/front_eco_ladder.as"
#include "../../systems/construction/front_recovery.as"
#include "../../systems/construction/front_mex_upgrade.as"
#include "../../systems/construction/front_overflow.as"
#include "../../systems/construction/front_eco_pad.as"
#include "../../systems/construction/front_factory_nanos.as"
#include "../../systems/construction/front_gantry_nanos.as"
#include "../../systems/construction/front_gantry_clear.as"
#include "../../systems/construction/front_lab_porc.as"
#include "../../systems/construction/front_agitator.as"
#include "../../systems/construction/front_tactical.as"
#include "../../systems/construction/front_agitator_counter.as"
#include "../../systems/construction/front_porc_cluster_counter.as"
// FRONT silo grid (mass nukes) removed 2026-11-18, to be refactored into another situation; restore front_silo_grid.as from 040a722e7
#include "../../systems/construction/silo_antinukes.as"
#include "../../systems/construction/front_long_aa.as"
#include "../../systems/construction/front_edge_aa.as"
#include "../../systems/construction/front_layout.as"
#include "../../systems/production/front_factory_support.as"
#include "../../systems/construction/commander_front.as"
// Builder state and helpers for enqueueing structures like nanos
#include "../../manager/builder.as"
#include "../../manager/economy.as"

namespace RoleFront {
    const float MapCenterFraction = 0.5f;
    const float NanoSearchAdvanceStep = 600.0f;
    const float NanoSearchAngleStep = 0.7854f;
    const float NanoSearchRingSpacing = 96.0f;
    const float GantryFailedSiteRadius = 500.0f;
    const float GantrySearchAngleStep = 0.5236f;
    const float GantrySearchRingSpacing = 128.0f;


    /******************************************************************************

    INITIALIZATION

    ******************************************************************************/

    void Front_Init() {
        FrontGeothermal::Reset();
        FrontFactoryNanos::Reset();
        FrontGantryNanos::Reset();
        FrontLabPorc::Reset();
        FrontAgitator::Reset();
        FrontTactical::Reset();
        FrontAgitatorCounter::Reset();
        FrontPorcClusterCounter::Reset();
        AirBuildRequest::Reset();   // owner 2026-12-02: air-built high-ground artillery requests
        FrontLongAA::Reset();
        FrontEdgeAA::Reset();
        // owner 2026-11-27: no wind / solar / advanced solar / T1 converter while a fusion stands, whoever orders it
        if (Global::RoleSettings::Front::NoT1EcoAfterFusion) @Global::energyAllowed = @FrontReclaim::EnergyAllowed;
        GenericHelpers::LogUtil("Front role initialization logic executed", 2);

        // Apply FRONT role settings
        aiTerrainMgr.SetAllyZoneRange(Global::RoleSettings::Front::AllyRange);

        // FRONT-only: Set default fire state for all T1 combat units to 3 (fire at everything)
        // Note: 2 = fire at will, 3 = fire at everything
        array<string> t1Combat = UnitHelpers::GetAllT1CombatUnits();
        for (uint i = 0; i < t1Combat.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(t1Combat[i]);
            if (d is null) continue;
            // Best-effort: if engine exposes fire-state setter, apply it
            // TODO: If SetFireState is not available, consider moving this to behaviour config for this profile only.
            d.SetFireState(Global::RoleSettings::Front::DefaultT1CombatFireState);
        }

        // Default to bot thresholds in Front init
        aiMilitaryMgr.quota.scout = Global::RoleSettings::Front::MilitaryScoutCapBots;
        aiMilitaryMgr.quota.attack = Global::RoleSettings::Front::MilitaryAttackThresholdBots;
        aiMilitaryMgr.quota.raid.min = Global::RoleSettings::Front::MilitaryRaidMinPowerBots; 
        aiMilitaryMgr.quota.raid.avg = Global::RoleSettings::Front::MilitaryRaidAvgPowerBots; 
        g_frontVehicleThresholdsApplied = false;

        Front_ApplyStartLimits();
        FrontEnergy::Update();

        // Log all strategic objectives with distance from start
        ObjectiveHelpers::LogAllObjectivesFromStart(AiRole::FRONT, "FRONT");
    }

    void Front_ApplyStartLimits() {
        dictionary startLimits; 

        startLimits.set("armrectr", Global::RoleSettings::Front::StartCapRezBots);
        startLimits.set("cornecro", Global::RoleSettings::Front::StartCapRezBots);

        startLimits.set("armap", Global::RoleSettings::Front::StartCapT1AircraftPlants);
        startLimits.set("corap", Global::RoleSettings::Front::StartCapT1AircraftPlants);
        startLimits.set("legap", Global::RoleSettings::Front::StartCapT1AircraftPlants);

        startLimits.set("armsilo", Global::RoleSettings::Front::StartCapNukeSilos);
        startLimits.set("corsilo", Global::RoleSettings::Front::StartCapNukeSilos);
        startLimits.set("legsilo", Global::RoleSettings::Front::StartCapNukeSilos);

        UnitHelpers::ApplyUnitLimits(startLimits);

        GenericHelpers::LogUtil("Front start limits applied", 3);
    }

    /******************************************************************************

    MAIN HOOKS

    ******************************************************************************/

    // Compute the total metal "power" of all FRONT army units using the military manager's armyCost.
    // This is an approximate metal-equivalent value including both mobile and static forces so that
    // base fortifications contribute when comparing against enemy surface investment.
    float Front_GetArmyMetalCostEstimate()
    {
        // NOTE: aiMilitaryMgr.armyCost is used elsewhere (e.g. factory switch logic) as a
        // metal-equivalent measure of our army. We reuse that here so FRONT compares its
        // strength against cached enemy metal costs on a consistent scale.

        float armyCost = aiMilitaryMgr.armyCost;
        if (!(armyCost == armyCost) || armyCost < 0.f) {
            armyCost = 0.f;
        }
        return armyCost;
    }

    // Adjust FRONT military quotas based on comparison of our army metal cost vs cached enemy surface cost.
    void Front_UpdateDynamicMilitaryQuotas()
    {
        // Estimate our army metal cost
        float ourArmyCost = Front_GetArmyMetalCostEstimate();

        // Enemy surface metrics (cost per player) are cached centrally in Military when
        // the enemy cost cache is updated; we just read the derived values here.
        float enemySurfaceCostPerPlayer = Military::GetEnemySurfaceCostPerPlayer();
        float enemySurfaceCostTotal     = Military::g_cachedTotalSurfaceCost; // for logging only

        // Defensive sanity checks
        if (!(enemySurfaceCostPerPlayer == enemySurfaceCostPerPlayer) || enemySurfaceCostPerPlayer < 0.f) {
            enemySurfaceCostPerPlayer = 0.f;
        }

        float attackThreshold = enemySurfaceCostPerPlayer * Global::RoleSettings::Front::DynamicQuotaEnemyCostAttackThresholdMultiplier;
        float withdrawThreshold = enemySurfaceCostPerPlayer * Global::RoleSettings::Front::DynamicQuotaEnemyCostWithdrawThresholdMultiplier;

        // Hysteresis logic:
        // - If currently underpowered (defensive), we only switch to aggressive if we exceed the ATTACK threshold.
        // - If currently aggressive (attacking), we only switch to underpowered if we drop below the WITHDRAW threshold.
        if (g_frontIsUnderpowered) {
            if (ourArmyCost >= attackThreshold) {
                g_frontIsUnderpowered = false;
            }
        } else {
            if (ourArmyCost < withdrawThreshold) {
                g_frontIsUnderpowered = true;
            }
        }

        // When underpowered vs enemy surface cost, push quotas high to encourage more army production.
        if (g_frontIsUnderpowered) {
            // Use a high cap and low attack threshold to trigger more frequent waves.
            //aiMilitaryMgr.quota.scout = 10;
            aiMilitaryMgr.quota.attack = Global::RoleSettings::Front::UnderpoweredAttackQuota;
            aiMilitaryMgr.quota.raid.min = Global::RoleSettings::Front::UnderpoweredRaidMinQuota;
            aiMilitaryMgr.quota.raid.avg = Global::RoleSettings::Front::UnderpoweredRaidAvgQuota;

            GenericHelpers::LogUtil(
                "[FRONT][Quota] Underpowered vs enemy surface (ourArmyCost=" + ourArmyCost +
                " enemySurfaceCostTotal=" + enemySurfaceCostTotal +
                " enemySurfacePerPlayer=" + enemySurfaceCostPerPlayer +
                " attackThr=" + attackThreshold +
                " withdrawThr=" + withdrawThreshold +
                ") => HIGH quotas: scout=" + aiMilitaryMgr.quota.scout +
                " attack=" + aiMilitaryMgr.quota.attack +
                " raid.min=" + aiMilitaryMgr.quota.raid.min +
                " raid.avg=" + aiMilitaryMgr.quota.raid.avg,
                3
            );
        } else {
            // When not underpowered, keep quotas near their front-role defaults (bots/vehicles split).
            int baseScout = g_frontVehicleThresholdsApplied
                ? Global::RoleSettings::Front::MilitaryScoutCapVehicles
                : Global::RoleSettings::Front::MilitaryScoutCapBots;
            float baseAttack = g_frontVehicleThresholdsApplied
                ? Global::RoleSettings::Front::MilitaryAttackThresholdVehicles
                : Global::RoleSettings::Front::MilitaryAttackThresholdBots;
            float baseRaidMin = g_frontVehicleThresholdsApplied
                ? Global::RoleSettings::Front::MilitaryRaidMinPowerVehicles
                : Global::RoleSettings::Front::MilitaryRaidMinPowerBots;
            float baseRaidAvg = g_frontVehicleThresholdsApplied
                ? Global::RoleSettings::Front::MilitaryRaidAvgPowerVehicles
                : Global::RoleSettings::Front::MilitaryRaidAvgPowerBots;

            aiMilitaryMgr.quota.scout = baseScout;
            aiMilitaryMgr.quota.attack = baseAttack;
            aiMilitaryMgr.quota.raid.min = baseRaidMin;
            aiMilitaryMgr.quota.raid.avg = baseRaidAvg;

            GenericHelpers::LogUtil(
                "[FRONT][Quota] Competitive vs enemy surface (ourArmyCost=" + ourArmyCost +
                " enemySurfaceCostTotal=" + enemySurfaceCostTotal +
                " enemySurfacePerPlayer=" + enemySurfaceCostPerPlayer +
                " attackThr=" + attackThreshold +
                " withdrawThr=" + withdrawThreshold +
                ") => BASE quotas: scout=" + aiMilitaryMgr.quota.scout +
                " attack=" + aiMilitaryMgr.quota.attack +
                " raid.min=" + aiMilitaryMgr.quota.raid.min +
                " raid.avg=" + aiMilitaryMgr.quota.raid.avg,
                4
            );
        }
    }

    // Delay for dynamic quota adjustments: 5 minutes in frames
    const int FRONT_DYNAMIC_QUOTA_DELAY_FRAMES = Global::RoleSettings::Front::DynamicQuotaDelaySeconds * SECOND;

    void Front_MainUpdate() {
        FrontConstructors::Watch();   // D-465: stale geothermal orders of the energy seat, every second
        FrontGantryNanos::Tick();     // owner 2026-11-12: gantry caretakers, T1 constructors requisitioned (front_gantry_nanos.as)
        FrontGantryClear::Tick();     // owner 2026-11-18: a gantry site cleared of our rear porc / eco (front_gantry_clear.as)
        FrontT2LabCrew::Tick();       // owner 2026-11-23: first T2 factory crew release + [FRONT][T2Lab] gate line
        FrontEcoPad::Tick();          // owner 2026-11-30: mini TECH eco pad after the second fusion; native AFUS orders moved onto it
        FrontReclaim::HelpTurrets();  // owner 2026-12-07: construction turrets in reach help reclaim retired T1 eco (front_reclaim.as)
        FrontEdgeAA::Tick();          // owner 2026-12-09: 2 T1 AA turrets at each map edge we are nearest (front_edge_aa.as)
        LanePorcArty::Tick();         // owner 2026-12-14: enemy porc in our lane -> one T2 artillery squad (lane_porc_arty.as)
        // Delay dynamic quota adjustments until 5 minutes into the game to avoid
        // early-game oscillations while armies and caches are still forming.
        if (ai.frame < FRONT_DYNAMIC_QUOTA_DELAY_FRAMES) {
            return;
        }

        // Dynamically adjust FRONT military quotas based on army vs enemy surface metal costs
        Front_UpdateDynamicMilitaryQuotas();
    }

    /******************************************************************************

    ECONOMY HOOKS

    ******************************************************************************/

    void Front_EconomyUpdate() {
        float metalIncome = Economy::GetMinMetalIncomeLast10s();
        float energyIncome = Economy::GetMinEnergyIncomeLast10s();
        Front_IncomeLimits(metalIncome, energyIncome);
        FrontRecovery::Update(metalIncome);
        FrontMexUp::Update(); // owner, 2026-10-22: T2 helpers move to open mex upgrades
        FrontAgitator::Sample(); // owner, 2026-11-01: bank at 50% in the last 2 min gates forward agitators
        FrontTactical::Update(); // owner, 2026-11-02: T1 constructors pulled to help an open tactical launcher order (front_tactical.as)
        MobileAntiNuke::Update(); // owner, 2026-11-24: mobile antinukes cover our artillery, never past our furthest porc (mobile_antinuke.as)
        Team::CatalystTrade::Update(); // owner, 2026-11-13: Legion FRONT trades for a Cortex T2 constructor to build Catalysts (catalyst_trade.as)
        FrontOverflow::Update(); // owner, 2026-10-31: energy overflow into T2 converter blocks; per-minute overflow log
        FrontLayout::CheckFirstFactory();   // D-494: INV-267

        // One-time switch for T1 combat units to 'raider' role when metal income > 250
        if (!g_frontT1CombatRoleSwitchDone && metalIncome > 250.0f) {
            g_frontT1CombatRoleSwitchDone = true;
            int raiderType = aiRoleMasker.GetTypeMask("raider").type;
            if (raiderType >= 0) {
                array<string> t1Combat = UnitHelpers::GetAllT1CombatUnits();
                for (uint i = 0; i < t1Combat.length(); ++i) {
                    CCircuitDef@ d = ai.GetCircuitDef(t1Combat[i]);
                    if (d !is null) {
                        d.SetMainRole(raiderType);
                        GenericHelpers::LogUtil("[FRONT] Switched " + t1Combat[i] + " to raider role (income > 250)", 2);
                    }
                }
            }
        }
    }

    /******************************************************************************

    FACTORY HOOKS

    ******************************************************************************/

    // Track if vehicle thresholds have been applied (to avoid reapplying repeatedly)
    bool g_frontVehicleThresholdsApplied = false;

    // Track if T1 combat units have been switched to raider role
    bool g_frontT1CombatRoleSwitchDone = false;

    // Track if we are currently in "underpowered" mode (hysteresis state)
    bool g_frontIsUnderpowered = true; 

    // One-time T1 raider opener state for the first suitable T1 land factory
    bool g_frontRaiderOpenerDone = false;
    array<IUnitTask@> g_frontOpeningRaiders;
    int g_frontRaiderFactoryId = -1;
    bool g_frontPostRaidConstructorQueued = false;

    // One-time scout rush state for the very first T1 land factory (bot or vehicle)
    bool g_frontScoutRushFinished = false;
    int g_frontScoutRushFactoryId = -1;

    // Attempt to enqueue a scout for the one-time scout rush from the first T1 land factory.
    // Returns a task if a scout was enqueued, otherwise null.
    IUnitTask@ Front_TryScoutRush(CCircuitUnit@ u, const string &in factoryName, const string &in side)
    {
        if (u is null) return null;
        if (g_frontScoutRushFinished || FrontOpener::WasQueued("scout")) return null;
        if (!UnitHelpers::IsT1BotLab(factoryName) && !UnitHelpers::IsT1VehicleLab(factoryName)) return null;

        // Lock to the first T1 land factory encountered
        if (g_frontScoutRushFactoryId == -1) {
            g_frontScoutRushFactoryId = u.id;
            FrontTankMass::SetMain(factoryName);   // owner: tank masses / bot waves only from this factory type
            GenericHelpers::LogUtil("[FRONT] ScoutRush locked to factory id=" + g_frontScoutRushFactoryId + " (" + factoryName + ")", 2);
        }
        if (u.id != g_frontScoutRushFactoryId) return null; // only the locked factory performs the rush

        int target = Global::RoleSettings::Front::ScoutRushCount;
        if (target <= 0) { g_frontScoutRushFinished = true; return null; }

        string scoutName = UnitHelpers::GetFrontT1ScoutForFactory(factoryName, side);
        if (scoutName == "") { g_frontScoutRushFinished = true; return null; }

        CCircuitDef@ sdef = ai.GetCircuitDef(scoutName);
        if (sdef is null || !sdef.IsAvailable(ai.frame)) {
            // If unavailable, complete rush to avoid perpetual attempts
            g_frontScoutRushFinished = true;
            return null;
        }

        const AIFloat3 pos = u.GetPos(ai.frame);
        IUnitTask@ last = null;
        for (int i = 0; i < target; ++i) {
            @last = aiFactoryMgr.Enqueue(
                TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, sdef, pos, 64.f)
            );
        }
        g_frontScoutRushFinished = true;
        FrontOpener::MarkQueued("scout");
        GenericHelpers::LogUtil("[FRONT] ScoutRush enqueued count=" + target, 2);
        return last;
    }

    // One-time T1 raider-style opener: enqueue a batch of cheap land raider units
    // from the first suitable T1 land factory after constructor enforcement.
    IUnitTask@ Front_TryT1RaiderOpener(CCircuitUnit@ u, const string &in factoryName, const string &in side)
    {
        if (u is null) return null;
        if (g_frontRaiderOpenerDone || FrontOpener::WasQueued("batch")) return null;
        if (!UnitHelpers::IsT1BotLab(factoryName) && !UnitHelpers::IsT1VehicleLab(factoryName)) return null;

        string raiderName = UnitHelpers::GetFrontT1RaiderForFactory(factoryName, side);
        if (raiderName == "") {
            g_frontRaiderOpenerDone = true;
            return null;
        }

        CCircuitDef@ pdef = ai.GetCircuitDef(raiderName);
        CCircuitDef@ tank = FrontOpener::ChooseTank(u, factoryName, side);
        if (tank !is null) { @pdef = tank; raiderName = tank.GetName(); }
        if (pdef is null || !pdef.IsAvailable(ai.frame)) {
            g_frontRaiderOpenerDone = true;
            return null;
        }
        const AIFloat3 pos = u.GetPos(ai.frame);
        IUnitTask@ last = null;
        const int count = Global::RoleSettings::Front::RaiderOpenerCount;
        g_frontRaiderFactoryId = u.id;
        if (tank !is null && count > 0) FrontOpener::Begin(u, tank, count);
        for (int i = 0; i < count; ++i) {
            @last = aiFactoryMgr.Enqueue(
                TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::NORMAL, pdef, pos, 64.f)
            );
            if (tank !is null) FrontOpener::Recruit(last);
            if (last !is null) g_frontOpeningRaiders.insertLast(last);
        }
        g_frontRaiderOpenerDone = true;
        FrontOpener::MarkQueued("batch");
        GenericHelpers::LogUtil("[FRONT] T1 raider opener enqueued count=" + count + " unit=" + raiderName, 2);
        return last;
    }

    // D-376: one extra constructor AFTER the finite raid queue drains. Keeping
    // handles tests this batch, not surviving raiders or unrelated production.
    // R status checks and at most R^2 array shifts, R=RaiderOpenerCount (ten
    // by default), only while opening; release each retired handle.
    // A cancelled recruit is settled too, so factory loss cannot deadlock this
    // one-time follow-up. The existing minimum-constructor rule stays first.
    IUnitTask@ Front_TryPostRaidConstructor(CCircuitUnit@ factory, const array<string>& in names)
    {
        if (!g_frontRaiderOpenerDone || g_frontRaiderFactoryId < 0 || g_frontPostRaidConstructorQueued
            || FrontOpener::WasQueued("constructor")) return null;
        for (int i = int(g_frontOpeningRaiders.length()) - 1; i >= 0; --i) {
            if (g_frontOpeningRaiders[i].IsDead()) g_frontOpeningRaiders.removeAt(i);
        }
        if (g_frontOpeningRaiders.length() > 0) return null;
        // Keep the fourth step at the original producer while it survives;
        // another suitable land factory may recover it after producer loss.
        if (factory.id != g_frontRaiderFactoryId && ai.GetTeamUnit(g_frontRaiderFactoryId) !is null) return null;
        if (names.length() == 0) return null;
        CCircuitDef@ constructor = ai.GetCircuitDef(names[0]);
        if (constructor is null || !factory.circuitDef.CanBuild(constructor) || !constructor.IsAvailable(ai.frame)) return null;
        IUnitTask@ task = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER,
            Task::Priority::HIGH, constructor, factory.GetPos(ai.frame), 64.f));
        if (task !is null) {
            @FrontConstructors::recruit = task;
            g_frontPostRaidConstructorQueued = true;
            FrontOpener::MarkQueued("constructor");
            GenericHelpers::LogUtil("[FRONT] Post-raider constructor enqueued unit=" + constructor.GetName(), 2);
        }
        return task;
    }

    // Ensure labs recruit a minimum number of constructors
    // - T1 Bot Lab: at least MinT1BotConstructorCount T1 bot constructors (ck)
    // - T1 Vehicle Plant: at least MinT1VehicleConstructorCount T1 vehicle constructors (cv)
    // - T2 Bot Lab: maintain at least MinT2BotConstructorCount T2 bot constructors
    // - T2 Vehicle Plant: maintain at least MinT2VehicleConstructorCount T2 vehicle constructors
    IUnitTask@ Front_FactoryAiMakeTask(CCircuitUnit@ u)
    {
        return Front_FactoryTask(u,false);
    }
    IUnitTask@ Front_ConstructionTask(CCircuitUnit@ u)
    {
        return Front_FactoryTask(u,true);
    }
    IUnitTask@ Front_FactoryTask(CCircuitUnit@ u,bool constructorsOnly)
    {
        if (u is null) return constructorsOnly ? null : aiFactoryMgr.DefaultMakeTask(u);
        const CCircuitDef@ facDef = u.circuitDef;
        if (facDef is null) return constructorsOnly ? null : aiFactoryMgr.DefaultMakeTask(u);

        string factoryName = facDef.GetName();
        string side = UnitHelpers::GetSideForUnitName(factoryName);

        // T1 Bot Lab enforcement
        if (UnitHelpers::IsT1BotLab(factoryName)) {
            array<string> botConstructorNames = UnitHelpers::GetT1BotConstructors(side);
            // Merge 2026-11-01: Cent's FrontConstructors seats replace the minimum-constructor rule;
            // only our base-loss recovery (FrontRecovery) still asks for T1 constructors here.
            if (botConstructorNames.length() > 0) {
                string botConstructorName = botConstructorNames[0];
                int existingBotConstructors = UnitDefHelpers::GetUnitDefCount(botConstructorName);
                if (existingBotConstructors < FrontRecovery::MinT1Constructors()) {
                    CCircuitDef@ ctorDef = ai.GetCircuitDef(botConstructorName);
                    if (ctorDef !is null && ctorDef.IsAvailable(ai.frame)) {
                        const AIFloat3 pos = u.GetPos(ai.frame);
                        return aiFactoryMgr.Enqueue(
                            TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, ctorDef, pos, 64.f)
                        );
                    }
                }
            }

            // After constructor enforcement, try one-time scout rush for T1 bot lab
            if (!constructorsOnly) {
                IUnitTask@ rushTask = Front_TryScoutRush(u, factoryName, side);
                if (rushTask !is null) return rushTask;

            // After scout rush, try one-time T1 raider opener for T1 bot lab
                IUnitTask@ raiderTask = Front_TryT1RaiderOpener(u, factoryName, side);
                if (raiderTask !is null) return raiderTask;
            }
            IUnitTask@ postRaidConstructor = Front_TryPostRaidConstructor(u, botConstructorNames);
            if (postRaidConstructor !is null) return postRaidConstructor;

            // Owner (2026-10-19): until a T2 factory stands, a roll every few minutes for a held bot wave
            if (!constructorsOnly) {
                IUnitTask@ botWave = FrontTankMass::Try(u, factoryName, side, g_frontRaiderOpenerDone || FrontOpener::WasQueued("batch"));
                if (botWave !is null) return botWave;
            }
        }

        // T1 Vehicle Plant enforcement
        if (UnitHelpers::IsT1VehicleLab(factoryName)) {
            array<string> vehicleConstructorNames = UnitHelpers::GetT1VehicleConstructors(side);
            // Merge 2026-11-01: Cent's FrontConstructors seats replace the minimum-constructor rule;
            // only our base-loss recovery (FrontRecovery) still asks for T1 constructors here.
            if (vehicleConstructorNames.length() > 0) {
                string vehicleConstructorName = vehicleConstructorNames[0];
                int existingVehicleConstructors = UnitDefHelpers::GetUnitDefCount(vehicleConstructorName);
                if (existingVehicleConstructors < FrontRecovery::MinT1Constructors()) {
                    CCircuitDef@ vdef = ai.GetCircuitDef(vehicleConstructorName);
                    if (vdef !is null && vdef.IsAvailable(ai.frame)) {
                        const AIFloat3 pos2 = u.GetPos(ai.frame);
                        return aiFactoryMgr.Enqueue(
                            TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, vdef, pos2, 64.f)
                        );
                    }
                }
            }

            // After constructor enforcement, try one-time scout rush for T1 vehicle plant
            if (!constructorsOnly) {
                IUnitTask@ rushTask2 = Front_TryScoutRush(u, factoryName, side);
                if (rushTask2 !is null) return rushTask2;

            // After scout rush, try one-time T1 raider opener for T1 vehicle plant
                IUnitTask@ raiderTask2 = Front_TryT1RaiderOpener(u, factoryName, side);
                if (raiderTask2 !is null) return raiderTask2;
            }
            IUnitTask@ postRaidConstructor2 = Front_TryPostRaidConstructor(u, vehicleConstructorNames);
            if (postRaidConstructor2 !is null) return postRaidConstructor2;

            // Owner (2026-10-19): until a T2 factory stands, a roll every few minutes for a held medium tank mass
            if (!constructorsOnly) {
                IUnitTask@ massTask = FrontTankMass::Try(u, factoryName, side, g_frontRaiderOpenerDone || FrontOpener::WasQueued("batch"));
                if (massTask !is null) return massTask;
            }
        }

        // Owner (2026-11-01): a FRONT gantry builds TECH's late heavies, one per ask (native gave it only waits)
        if (!constructorsOnly) {
            IUnitTask@ heavy = FrontGantry::Produce(u, side);
            if (heavy !is null) return heavy;
        }

        // Owner (2026-10-31): extra T2 constructors (and assist bots) for converter blocks and mex upgrades
        IUnitTask@ extraBuilder = FrontOverflow::Recruit(u, factoryName, side);
        if (extraBuilder !is null) return extraBuilder;

        // T2 Bot Lab enforcement (Front-specific minimum T2 bot constructors)
        if (UnitHelpers::IsT2BotLab(factoryName)) {
            int t2CtorCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors());
            if (t2CtorCount < Global::RoleSettings::Front::MinT2BotConstructorCount) {
                array<string> t2BotCtors = UnitHelpers::GetT2BotConstructors(side);
                if (t2BotCtors.length() > 0) {
                    CCircuitDef@ t2Ctor = ai.GetCircuitDef(t2BotCtors[0]);
                    if (t2Ctor !is null && t2Ctor.IsAvailable(ai.frame)) {
                        const AIFloat3 pos3 = u.GetPos(ai.frame);
                        GenericHelpers::LogUtil("[FRONT][Factory] T2 bot ctor below target (" + t2CtorCount + "), enqueue '" + t2BotCtors[0] + "'", 3);
                        return aiFactoryMgr.Enqueue(
                            TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, t2Ctor, pos3, 64.f)
                        );
                    }
                }
            }
        }

        // Owner (2026-10-31): while a T2 bot lab stands, a roll every few minutes for a held heavy or artillery bot squad
        if (!constructorsOnly && UnitHelpers::IsT2BotLab(factoryName) && !EdgeLanes::IsEdgeLab(u) && !Spam::routeByFactory.exists("" + u.id)) {
            // Owner 2026-12-19: the lab's heavy battlegroup, after its artillery battlegroup or at once
            IUnitTask@ heavyFollow = FrontArtySquad::HeavyFollow(u, side);
            if (heavyFollow !is null) return heavyFollow;
            IUnitTask@ botSquad = FrontArtySquad::BotRoll(u, side);
            if (botSquad !is null) return botSquad;
        }

        // T2 Vehicle Plant enforcement (Front-specific minimum T2 vehicle constructors)
        if (UnitHelpers::IsT2VehicleLab(factoryName) && Global::RoleSettings::Front::MinT2VehicleConstructorCount > 0) {
            int t2VehCtorCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2VehicleConstructors());
            if (t2VehCtorCount < Global::RoleSettings::Front::MinT2VehicleConstructorCount) {
                array<string> t2VehCtors = UnitHelpers::GetT2VehicleConstructors(side);
                if (t2VehCtors.length() > 0) {
                    CCircuitDef@ t2Veh = ai.GetCircuitDef(t2VehCtors[0]);
                    if (t2Veh !is null && t2Veh.IsAvailable(ai.frame)) {
                        const AIFloat3 pos4 = u.GetPos(ai.frame);
                        GenericHelpers::LogUtil("[FRONT][Factory] T2 vehicle ctor below target (" + t2VehCtorCount + "), enqueue '" + t2VehCtors[0] + "'", 3);
                        return aiFactoryMgr.Enqueue(
                            TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, t2Veh, pos4, 64.f)
                        );
                    }
                }
            }
        }

        // Owner 2026-12-18: the native "build AA" rule (response.json anti_air) ahead of the T2 mass wave and
        // the land siege; the wave's queued tanks wait while it holds (settings/shared/lane_flak.as FactoryAA)
        if (!constructorsOnly && (UnitHelpers::IsT2VehicleLab(factoryName) || UnitHelpers::IsT2BotLab(factoryName))) {
            IUnitTask@ aa = LaneAir::FactoryAA(u, side, UnitHelpers::IsT2VehicleLab(factoryName));
            if (aa !is null) return aa;
        }

        // Owner (2026-10-19): a T2 vehicle plant rolls every few minutes for a held Bull/Tiger/Prometheus mass
        if (!constructorsOnly && UnitHelpers::IsT2VehicleLab(factoryName)) {
            // Owner 2026-12-19: the plant's heavy battlegroup, after its artillery battlegroup or at once
            if (!EdgeLanes::IsEdgeLab(u) && !Spam::routeByFactory.exists("" + u.id)) {
                IUnitTask@ heavyFollow = FrontArtySquad::HeavyFollow(u, side);
                if (heavyFollow !is null) return heavyFollow;
            }
            IUnitTask@ massT2 = FrontTankMass::Try(u, factoryName, side, true);
            if (massT2 !is null) return massT2;
        }

        if (!constructorsOnly) {
            IUnitTask@ siege = LandSiege::Produce(u);
            if (siege !is null) return siege;
        }

        // Fall back to default when no rule triggers
        return constructorsOnly ? null : aiFactoryMgr.DefaultMakeTask(u);
    }

    // Owner 2026-11-30 (Hades Ponds, team 11): an unfinished legavp frame went away, native's
    // ReplaceLostFactory found no factory with an available builder (legcv at its cap) and asked
    // isStart+isReset; the opening re-roll named legvp (limit 1, standing, so unavailable) and native's
    // fallback, sorted by ally-team factory count first, picked leghp (0 of that kind on the team).
    // While one of our ground labs stands nothing is replaced here: the T2 crew (front_t2_lab_crew.as)
    // rebuilds the lost T2 lab as the same kind, at FRONT's own site. With no ground lab left, the
    // opening factory comes back if it can.
    string Front_ResetFactory() {
        const int ground = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1BotLabs())
            + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1VehicleLabs())
            + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotLabs())
            + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2VehicleLabs());
        if (ground > 0) {
            GenericHelpers::LogUtil("[FRONT][Reset] " + ground + " ground lab(s) stand: no replacement factory (T2 crew rebuilds "
                + (FrontT2LabCrew::lastLab.length() > 0 ? FrontT2LabCrew::lastLab : "nothing") + ")", 1);
            return "none";
        }
        const string opening = Global::AISettings::StartFactory;
        CCircuitDef@ def = opening.length() > 0 ? ai.GetCircuitDef(opening) : null;
        if (def !is null && def.IsAvailable(ai.frame)) {
            GenericHelpers::LogUtil("[FRONT][Reset] no ground lab left: rebuild opening " + opening, 1);
            return opening;
        }
        return "";   // the weighted re-roll below
    }

    string Front_SelectFactoryHandler(const AIFloat3& in pos, bool isStart, bool isReset) {
        if (isStart && isReset) {
            const string reset = Front_ResetFactory();
            if (reset == "none") return reset;
            if (reset.length() > 0) {
                FrontLayout::Plan(reset, Global::AISettings::Side);
                return reset;
            }
        }
        if(isStart) {
            if(Global::Map::NearestMapStartPosition !is null) {
                const string selected=FactoryHelpers::SelectStartFactoryForRole(Global::AISettings::Role, Global::AISettings::Side);
                FrontLayout::Plan(selected,Global::AISettings::Side);
                return selected;
            } else {
                GenericHelpers::LogUtil("[Front_SelectFactoryHandler] nearestMapPosition is null", 2);
                const string selected=FactoryHelpers::GetFallbackStartFactoryForRole(Global::AISettings::Role, Global::AISettings::Side);
                FrontLayout::Plan(selected,Global::AISettings::Side);
                return selected;
            }
        }
   
        return "";
    }

    // Factory unit lifecycle hooks (Front role)
    void Front_FactoryAiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage)
    {
        FrontFactorySupport::Added(unit);
        if (unit is null) {
            GenericHelpers::LogUtil("[FRONT] FactoryAiUnitAdded: unit=<null>", 2);
            return;
        }

        if (usage != Unit::UseAs::FACTORY)
		return;

        FrontLayout::Adopt(unit);

        const CCircuitDef@ facDef = unit.circuitDef;
        string factoryName = (facDef is null ? "" : facDef.GetName());

        // If we build a vehicle lab at any point, switch to vehicle thresholds
        if (!g_frontVehicleThresholdsApplied && factoryName != "" && UnitHelpers::IsT1VehicleLab(factoryName)) {
            aiMilitaryMgr.quota.scout = Global::RoleSettings::Front::MilitaryScoutCapVehicles;
            aiMilitaryMgr.quota.attack = Global::RoleSettings::Front::MilitaryAttackThresholdVehicles;
            aiMilitaryMgr.quota.raid.min = Global::RoleSettings::Front::MilitaryRaidMinPowerVehicles;
            aiMilitaryMgr.quota.raid.avg = Global::RoleSettings::Front::MilitaryRaidAvgPowerVehicles;
            g_frontVehicleThresholdsApplied = true;
            GenericHelpers::LogUtil("[FRONT] Vehicle lab built; applied vehicle raid/attack thresholds", 2);
        }
        if (Factory::userData[facDef.id].attr & Factory::Attr::T3 != 0) {
            array<string> spam = {"armpw", "corak", "armflea", "armfav", "corfav"};
            for (uint i = 0; i < spam.length(); ++i)
                ai.GetCircuitDef(spam[i]).SetIgnore(true);
        }

        GenericHelpers::LogUtil("[FRONT] FactoryAiUnitAdded id=" + unit.id + " usage=" + usage, 3);
        // Note: Factory registration and preferred anchors are centralized in Factory manager.
        // Front role currently has no additional per-factory behavior here.
    }

    void Front_FactoryAiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage)
    {
        FrontFactorySupport::Removed(unit);
        //GenericHelpers::LogUtil("[FRONT] FactoryAiUnitRemoved id=" + (unit is null ? -1 : unit.id) + " usage=" + usage, 3);
        FrontOpener::FactoryRemoved(unit);
    }

    bool Front_AiIsSwitchTime(int lastSwitchFrame) {
        int interval = (30 * SECOND);
        return (lastSwitchFrame + interval) <= ai.frame;
    }

    bool Front_AiIsSwitchAllowed(const CCircuitDef@ facDef, float armyCost, int factoryCount, float metalCurrent, bool &out assistRequired) {
        if (facDef !is null && (Factory::userData[facDef.id].attr & Factory::Attr::T2) != 0
            && !Team::Donation::FrontFactoryAllowed()) {
            assistRequired = false;
            return false;
        }
        // Owner 2026-11-24 (Baryon: teams 10/11 built a second T1 vehicle plant
        // at ~6 min): native's factory switch skips the income check, so it
        // re-picked the same T1 plant once the army passed 1.2 x its cost. A
        // FRONT keeps one T1 ground factory; the rez lab has its own rule, and
        // a lost lab (count 0) can still be replaced here.
        if (facDef !is null) {
            const string n = facDef.GetName();
            const bool isGroundT1 = UnitHelpers::GetAllT1BotLabs().find(n) >= 0
                || UnitHelpers::GetAllT1VehicleLabs().find(n) >= 0;
            if (isGroundT1
                && UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1BotLabs())
                 + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1VehicleLabs()) > 0) {
                assistRequired = false;
                return false;
            }
        }
        const bool isOK = (armyCost > Global::RoleSettings::Front::SwitchFactoryCostMultiplier * facDef.costM * float(factoryCount)) || (metalCurrent > facDef.costM);
        assistRequired = !isOK;
        return isOK;
    }

    int Front_MakeSwitchInterval() {
        return AiRandom(Global::RoleSettings::Front::MinAiSwitchTime, Global::RoleSettings::Front::MaxAiSwitchTime) * SECOND;
    }

    /******************************************************************************

    MILITARY HOOKS

    ******************************************************************************/
    
    IUnitTask@ Front_MilitaryAiMakeTask(CCircuitUnit@ unit) {
        IUnitTask@ task = FrontArtySquad::MilitaryTask(unit);   // owner: T2 artillery squads move with their lead
        if (task is null) @task = FrontWaveEscort::MilitaryTask(unit);   // owner: T2 wave escorts follow their wave
        if (task is null) @task = FrontOpener::MilitaryTask(unit);
        return task is null ? aiMilitaryMgr.DefaultMakeTask(unit) : task;
    }

    // Counter for scout assignment
    int g_frontScoutAssignmentCount = 0;

    void Front_MilitaryAiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage) {
        if (unit is null) return;
        FrontOpener::Admit(unit);
        if (!FrontArtySquad::UnitAdded(unit)) FrontWaveEscort::UnitAdded(unit);
        
        // Only apply to the first N units
        if (g_frontScoutAssignmentCount >= Global::RoleSettings::Front::ScoutAssignmentLimit) return;

        string name = unit.circuitDef.GetName();
        if (name == "armpw" || name == "corak" || name == "leggob") {
            // Assign SCOUT attribute (workaround as AddRole is not available on instances)
            // We use the attribute masker to get/create a "scout" attribute ID.
            unit.AddAttribute(aiAttrMasker.GetTypeMask("scout").type);
            g_frontScoutAssignmentCount++;
            GenericHelpers::LogUtil("[FRONT] Assigned SCOUT attribute to " + name + " (" + g_frontScoutAssignmentCount + "/" + Global::RoleSettings::Front::ScoutAssignmentLimit + ")", 2);
        }
    }

    void Front_MilitaryAiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage) {
        FrontOpener::UnitRemoved(unit, usage);
        FrontWaveEscort::UnitRemoved(unit);
        FrontArtySquad::UnitRemoved(unit);
    }

    void Front_FactoryAiTaskRemoved(IUnitTask@ task, bool done) {
        FrontOpener::RecruitRemoved(task, done);
        FrontWaveEscort::RecruitRemoved(task, done);
    }

    void Front_MilitaryAiTaskRemoved(IUnitTask@ task, bool done) {
        FrontOpener::TaskRemoved(task, done);
        FrontWaveEscort::TaskRemoved(task);
        FrontArtySquad::TaskRemoved(task);
    }

    /******************************************************************************

    BUILDER HOOKS

    ******************************************************************************/ 

    IUnitTask@ Front_BuilderAiMakeTask(CCircuitUnit@ builder) {
        GenericHelpers::LogUtil("[Front_BuilderAiMakeTask] called for builder", 3);
        if (builder is null) return null; // Defensive check
        // Owner 2026-11-09: native re-asks a busy builder and swaps it onto whatever a rung returns; the gantry
        // order's constructor was swapped off within 0.1-30 s and the order died unframed (front-gantry125-runs g2)
        if (g_frontLadderGantryTask !is null && !g_frontLadderGantryTask.IsDead() && builder.task is g_frontLadderGantryTask)
            return g_frontLadderGantryTask;

        if(UnitHelpers::IsCommander(builder.circuitDef)) {
            IUnitTask@ startFactory=Front_StartFactoryTakeover(builder);
            if(startFactory !is null) return startFactory;
            IUnitTask@ frontWork=CommanderFront::Work(builder);
            if(frontWork !is null) return frontWork;
        }

        // Owner (2026-11-14): T1.5 AA by a free T1 constructor when the commander group did not start one after a bomber raid (urgent: ahead of every other rung)
        IUnitTask@ raidAA=CommanderGroupAirAA::Work(builder);
        if (raidAA !is null) return raidAA;

        // Owner (2026-10-19): after losing the base, retake the mexes first (Front::Recovery)
        IUnitTask@ recovery=FrontRecovery::Work(builder);
        if (recovery !is null) return recovery;
        // Owner (2026-12-09): a constructor native re-asks on our edge AA order keeps it (front_edge_aa.as)
        IUnitTask@ edgeAA=FrontEdgeAA::Work(builder);
        if (edgeAA !is null) return edgeAA;
        // Owner (2026-10-16, 2026-11-27): after the first fusion, winds, solars, advanced solars and T1 converters
        // come down, those on an ally's factory path first, then those round our factories (front_reclaim.as)
        IUnitTask@ reclaim=FrontReclaim::Work(builder);
        if (reclaim !is null) return reclaim;
        // Owner (2026-10-25): a T2 lab's turrets from the moment it is framed (front_factory_nanos.as)
        IUnitTask@ labNano=FrontFactoryNanos::Work(builder);
        if (labNano !is null) return labNano;
        // Owner (2026-12-03): until a fusion stands, the pad's fusion order comes before the porc, agitator,
        // tactical and long-range AA rungs below (front_eco_pad.as FirstFusion)
        IUnitTask@ padFusion=FrontEcoPad::FirstFusion(builder);
        if (padFusion !is null) return padFusion;
        // Owner (2026-10-30): T2 lab corridors to the enemy base; forward labs' own porc (front_lab_porc.as)
        IUnitTask@ labPorc=FrontLabPorc::Work(builder);
        if (labPorc !is null) return labPorc;
        // Owner (2026-11-01): forward agitators and T2 pop-up artillery at our front mex / porc (front_agitator.as)
        IUnitTask@ agitator=FrontAgitator::Work(builder);
        if (agitator !is null) return agitator;
        // Owner (2026-11-02): Paralyzer / Catalyst / Perdition just inside range of clustered enemy heavy turrets (front_tactical.as)
        IUnitTask@ tactical=FrontTactical::Work(builder);
        if (tactical !is null) return tactical;
        // Owner (2026-11-12): Mercury / Screamer / Xyston once the 10 s minimum metal income reaches 100 (front_long_aa.as)
        IUnitTask@ longAA=FrontLongAA::Work(builder);
        if (longAA !is null) return longAA;
        // Select explicit geo work before asking native to enqueue another
        // energy task. Overriding an already-created task would leak work.
        IUnitTask@ geothermal=FrontGeothermal::Work(builder);
        if (geothermal !is null) return geothermal;
        // Owner (2026-11-30): the mini eco pad's turrets beside its AFUS / converters (front_eco_pad.as)
        IUnitTask@ padTurret=FrontEcoPad::Turret(builder);
        if (padTurret !is null) return padTurret;
        // Owner (2026-12-02): the pad orders its own fusions and four AFUS (front_eco_pad.as Drive)
        IUnitTask@ padDrive=FrontEcoPad::Drive(builder);
        if (padDrive !is null) return padDrive;
        // Owner (2026-10-16): fusion, second fusion, advanced fusion, second advanced fusion, gantry
        // Owner (2026-10-31): an overflowing energy bank goes into T2 converter blocks (mexes first)
        IUnitTask@ overflow=FrontOverflow::Work(builder);
        if (overflow !is null) return overflow;
        IUnitTask@ ladderGantry=Front_TryLadderGantry(builder);
        if (ladderGantry !is null) return ladderGantry;
        IUnitTask@ ladder=FrontEcoLadder::Work(builder);
        if (ladder !is null) return ladder;
        // FRONT silo grid (35 min, up to 8 silos) removed (owner 2026-11-18); restore FrontSiloGrid::Work here from 040a722e7
        // Owner (2026-10-22): T2 constructors upgrade our T1 mexes before native assist/help work
        IUnitTask@ mexUp=FrontMexUp::Work(builder);
        if (mexUp !is null) return mexUp;
        // Pre-create and cache a single default task instance; never recreate.
        IUnitTask@ defaultTask = Builder::MakeDefaultTaskWithLog(builder.id, "FRONT");

        const CCircuitDef@ udef = builder.circuitDef;
        if (udef is null) return defaultTask;

        // Early return: if the default task represents a resource expansion (MEX/GEO variants), keep it.
        IBuilderTask@ defaultBuilderTask = cast<IBuilderTask>(defaultTask);
        if (defaultBuilderTask !is null) {
            Task::BuildType dbt = Task::BuildType(defaultBuilderTask.GetBuildType());
            // D-494: before its first factory the commander does not walk to a mex
            // farther than StartFactoryMexRadius from the start: it builds the
            // factory (queued, else the planned one) instead.
            if (UnitHelpers::IsCommander(udef) && (dbt == Task::BuildType::MEX || dbt == Task::BuildType::MEXUP)) {
                IUnitTask@ factory = Front_StartFactoryBeforeFarMex(builder, defaultBuilderTask);
                if (factory !is null) { aiBuilderMgr.AbortTask(defaultTask); return factory; }
            }
            // Owner (2026-11-30): native's AFUS goes on the mini eco pad's AFUS bays (front_eco_pad.as)
            if (dbt == Task::BuildType::ENERGY) {
                IUnitTask@ padReactor = FrontEcoPad::TidyReactor(builder, defaultBuilderTask);
                if (padReactor !is null) return padReactor;
            }
            if (dbt == Task::BuildType::MEX || dbt == Task::BuildType::MEXUP ||
                dbt == Task::BuildType::GEO || dbt == Task::BuildType::GEOUP ||
                dbt == Task::BuildType::ENERGY) {
                GenericHelpers::LogUtil("[FRONT] defaultTask is MEX/MEXUP/GEO/GEOUP/ENERGY; returning early", 3);
                return defaultTask;
            }
            // Owner (2026-11-13): native's T2 converter fill-in goes into tidy gap-free blocks (front_overflow.as)
            if (dbt == Task::BuildType::CONVERT) {
                IUnitTask@ tidy = FrontOverflow::TidyNative(builder, defaultBuilderTask);
                if (tidy !is null) return tidy;
            }

            // If the default task is a radar but we're low on stored energy (<90% of storage)
            // and recent energy income is also low (<200 over last 10 seconds), prefer building
            // a solar collector instead to stabilize the grid.
            if (dbt == Task::BuildType::RADAR) {
                float energyCurrent = aiEconomyMgr.energy.current;
                float energyStorage = aiEconomyMgr.energy.storage;
                float energyIncomeMin10s = Economy::GetMinEnergyIncomeLast10s();
                if (energyStorage > 0.0f
                    && energyCurrent < energyStorage * 0.9f
                    && energyIncomeMin10s < 200.0f) {
                    string unitSide = Global::AISettings::Side;
                    IUnitTask@ solarTask = Builder::EnqueueT1Solar(
                        builder.id,
                        unitSide,
                        builder.GetPos(ai.frame),
                        /*shake*/ SQUARE_SIZE * 16,
                        /*timeout*/ 60 * SECOND
                    );
                    if (solarTask !is null) {
                        GenericHelpers::LogUtil("[FRONT] Overriding RADAR defaultTask with T1 solar (energy < 90% storage and income < 200)", 3);
                        return solarTask;
                    }
                }
            }
        }

        // Commander-specific logic: delegate to commander builder logic when applicable.
        bool isCommander = UnitHelpers::IsCommander(udef);
        if (isCommander) {
            return Front_Commander_AiMakeTask(builder, defaultTask);
        }

        // Route T1 land constructors (bot or vehicle) to FRONT logic; others fallback
        int ctorTier = UnitHelpers::GetConstructorTier(udef);
        if (ctorTier == 1) {
            if (builder is Builder::primaryT1BotConstructor || builder is Builder::secondaryT1BotConstructor
             || builder is Builder::primaryT1VehConstructor || builder is Builder::secondaryT1VehConstructor) {
                // Use same economy snapshot style as T2: min over last 10s for incomes
                bool isEnergyFull = aiEconomyMgr.isEnergyFull;
                bool isEnergyStalling = aiEconomyMgr.isEnergyStalling;
                float metalIncome = Economy::GetMinMetalIncomeLast10s();
                float energyIncome = Economy::GetMinEnergyIncomeLast10s();
                return Front_T1Constructor_AiMakeTask(builder, defaultTask, metalIncome, energyIncome, isEnergyStalling, isEnergyFull);
            }
        } else if (ctorTier == 2) {
            // Mirror TECH role routing: handle primary/secondary T2 bot constructors explicitly
            bool isEnergyFull = aiEconomyMgr.isEnergyFull;
            float metalIncome = Economy::GetMinMetalIncomeLast10s();
            float energyIncome = Economy::GetMinEnergyIncomeLast10s();
            float metalCurrent = aiEconomyMgr.metal.current;
            bool isEnergyLessThan90Percent = aiEconomyMgr.energy.current < aiEconomyMgr.energy.storage * Global::RoleSettings::Front::EnergyStorageLowPercent;
            // Owner (2026-11-19): vehicle T2 constructors follow the same fusion rule as bots (All That Glitters:
            // an Armada vehicle FRONT built 1 fusion in 30 min on a 22k metal bank; armacv never reached this rule)
            if (builder is Builder::primaryT2BotConstructor || builder is Builder::secondaryT2BotConstructor || builder is Builder::freelanceT2BotConstructor
             || builder is Builder::primaryT2VehConstructor || builder is Builder::secondaryT2VehConstructor || builder is Builder::freelanceT2VehConstructor) {
                return Front_T2Constructor_AiMakeTask(builder, defaultTask, isEnergyFull, metalIncome, energyIncome, metalCurrent, isEnergyLessThan90Percent);
            }
        }
        // Fallback to cached default task
        return defaultTask;
    }

    // D-461: native creates the start factory only once energy income covers
    // it; short of that it queues an energy task and holds the factory until
    // an energy task finishes. The commander, the only builder, kept taking
    // CommanderFront mex work, so nobody built the energy and no factory was
    // queued for six minutes (played: Tartar Steppe team 3, Glitters team 7,
    // Smolders teams 3 and 12). After StartFactoryTakeoverSeconds with no
    // factory standing, the commander takes the queued start factory, else the
    // queued energy that gates it. FindQueuedTask keeps native's safe-reach
    // test. O(factory + energy tasks), only until the first factory stands.
    string g_frontStartFactoryTakeoverLogged = "";

    // D-494: the commander's next mex lies beyond StartFactoryMexRadius of the
    // start and no factory stands: the start factory comes first. O(1) plus one
    // queued-task lookup, only until the first factory stands.
    IUnitTask@ Front_StartFactoryBeforeFarMex(CCircuitUnit@ comm, IBuilderTask@ mex)
    {
        const float radius = Global::RoleSettings::Front::StartFactoryMexRadius;
        if (radius <= 0.f || comm is null || mex is null || aiFactoryMgr.GetFactoryCount() > 0) return null;
        if (MapHelpers::SqDist(mex.GetBuildPos(), Global::Map::StartPos) <= radius * radius) return null;
        IUnitTask@ task = aiBuilderMgr.FindQueuedTask(comm, int(Task::BuildType::FACTORY));
        if (task is null) @task = FrontLayout::OrderFirstFactory();
        if (task !is null)
            GenericHelpers::LogUtil("[FRONT] commander " + comm.id + " builds the start factory before a mex "
                + int(sqrt(MapHelpers::SqDist(mex.GetBuildPos(), Global::Map::StartPos))) + " from the start (D-494)", 1);
        return task;
    }
    IUnitTask@ Front_StartFactoryTakeover(CCircuitUnit@ comm)
    {
        const float after = Global::RoleSettings::Front::StartFactoryTakeoverSeconds;
        if (after <= 0.f || ai.frame < int(after * SECOND) || aiFactoryMgr.GetFactoryCount() > 0) return null;
        string what = "start factory";
        IUnitTask@ task = aiBuilderMgr.FindQueuedTask(comm, int(Task::BuildType::FACTORY));
        // D-494: native has not queued it (its metal gate holds): order the planned one.
        if (task is null) { what = "planned start factory"; @task = FrontLayout::OrderFirstFactory(); }
        if (task is null) {
            what = "energy holding the start factory";
            @task = aiBuilderMgr.FindQueuedTask(comm, int(Task::BuildType::ENERGY));
        }
        if (task is null) return null;
        if (g_frontStartFactoryTakeoverLogged != what) {
            g_frontStartFactoryTakeoverLogged = what;
            GenericHelpers::LogUtil("[FRONT] commander " + comm.id + " takes the queued " + what + " after " + int(after) + " s with no factory standing", 1);
        }
        return task;
    }

    /******************************************************************************

    BUILDER LOGIC (COMMANDER)

    ******************************************************************************/ 

    // For the first 2 minutes of the game, keep the commander assigned to guard
    // the primary T1 bot lab or primary T1 vehicle plant (if present).
    IUnitTask@ Front_Commander_AiMakeTask(CCircuitUnit@ comm, IUnitTask@ defaultTask)
    {
        if (comm is null) return defaultTask;

        // 2 minutes in frames: 2 * 60 * SECOND
        const int FRONT_COMMANDER_GUARD_DEADLINE = 2 * 60 * SECOND;
        if (ai.frame > FRONT_COMMANDER_GUARD_DEADLINE) {
            // After the early window, fall back to default behavior
            return defaultTask;
        }

        // Prefer guarding the primary T1 bot lab; otherwise guard the primary T1 vehicle plant.
        CCircuitUnit@ target = null;
        if (Factory::primaryT1BotLab !is null) {
            @target = Factory::primaryT1BotLab;
        } else if (Factory::primaryT1VehPlant !is null) {
            @target = Factory::primaryT1VehPlant;
        }

        if (target is null) {
            // No suitable factory yet; let normal builder/commander logic handle this frame
            return defaultTask;
        }

        // Assign a high-priority guard task so the commander sticks near the frontline factory
        IUnitTask@ guardTask = GuardHelpers::AssignWorkerGuard(
            comm,
            target,
            Task::Priority::HIGH,
            true,
            10 * SECOND // guard duration; can be renewed while within deadline
        );

        return (guardTask !is null ? guardTask : defaultTask);
    }

    CCircuitUnit@ energizer1 = null;
	CCircuitUnit@ energizer2 = null;

    void Front_BuilderAiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage)
	{
        FrontFactorySupport::Added(unit);
		//LogUtil("BUILDER::AiUnitAdded:" + unit.circuitDef, 2);
		const CCircuitDef@ cdef = unit.circuitDef;
		if (usage != Unit::UseAs::BUILDER || cdef.IsRoleAny(Unit::Role::COMM.mask))
			return;

		// constructor with BASE attribute is assigned to tasks near base
		if (cdef.costM < Global::RoleSettings::Front::BuilderCostThresholdForBase) {
			if (energizer1 is null
				&& (uint(cdef.count) > aiMilitaryMgr.GetGuardTaskNum() || cdef.IsAbleToFly()))
			{
				@energizer1 = unit;
				unit.AddAttribute(Unit::Attr::BASE.type);
			}
		} else {
			if (energizer2 is null) {
				@energizer2 = unit;
				unit.AddAttribute(Unit::Attr::BASE.type);
			}
		}

	}

    void Front_BuilderAiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage)
	{
        FrontFactorySupport::Removed(unit);
		if (energizer1 is unit)
			@energizer1 = null;
		else if (energizer2 is unit)
			@energizer2 = null;
	}

    void Front_BuilderAiTaskAdded(IUnitTask@ task) {
        GenericHelpers::LogUtil("[Front_BuilderAiTaskAdded] called for task", 3);
        FrontOverflow::NoteNative(task);   // owner 2026-11-13: native T2 converters into tidy blocks
        FrontEcoPad::NoteNative(task);     // owner 2026-11-30: native AFUS orders onto the mini eco pad
    }

    void Front_BuilderAiTaskRemoved(IUnitTask@ task, bool done) {
        FrontFactoryNanos::TaskRemoved(task, done);
        FrontGantryNanos::TaskRemoved(task, done);
        FrontLabPorc::TaskRemoved(task, done);
        FrontAgitator::TaskRemoved(task, done);
        FrontTactical::TaskRemoved(task, done);
        FrontAgitatorCounter::TaskRemoved(task, done);
        FrontPorcClusterCounter::TaskRemoved(task, done);
        FrontLongAA::TaskRemoved(task, done);
        FrontEdgeAA::TaskRemoved(task, done);
        CommanderGroupAirAA::TaskRemoved(task, done);
        FrontOverflow::TaskRemoved(task, done);
        FrontEcoPad::TaskRemoved(task, done);
        FrontReclaim::TaskRemoved(task, done);   // owner 2026-12-07: turrets take over a reclaim its constructor left
        Front_GantryTaskRemoved(task);
    }

    /******************************************************************************

    ECONOMY LOGIC

    ******************************************************************************/ 

    void Front_IncomeLimits(float metalIncome, float energyIncome) {
        // Determine cap: 35 metal income per lab (e.g., 70 -> 2 labs)
        int cap = int(metalIncome / Global::RoleSettings::Front::MetalIncomePerLab);

        // Scale Tier 2 bot/vehicle lab caps by economy: 35 metal income per lab
        Front_IncomeLabLimits(metalIncome);
        Front_IncomeBuilderLimits(metalIncome);
        Front_IncomeNanoLimits(energyIncome);
        FrontEcoLadder::ApplyCaps();   // Front::EcoLadder: the native eco follows the ladder's stage

        //Always apply map limits, regardless of how eco changes labs limits
        dictionary mapLimits = Global::Map::Config.UnitLimits;
        UnitHelpers::ApplyUnitLimits(mapLimits);
        FrontEnergy::Update(true); // map caps must not reopen an unaffordable AFUS
        FrontReclaim::ApplyCaps(); // owner 2026-11-27: after the map caps: no T1 eco while a fusion stands
    }

    void Front_IncomeLabLimits(float metalIncome) {
        // Apply hard caps for T2 labs from global settings
        int maxT2Bot = Global::RoleSettings::Front::MaxT2BotLabs;
        int maxT2Veh = Global::RoleSettings::Front::MaxT2VehicleLabs;

        string side = Global::AISettings::Side;
        
        // T2 Bot Labs
        array<string> t2BotLabs = UnitHelpers::GetT2BotLabs(side);
        UnitHelpers::BatchApplyUnitCaps(t2BotLabs, maxT2Bot);

        // T2 Vehicle Labs
        array<string> t2VehLabs = UnitHelpers::GetT2VehicleLabs(side);
        UnitHelpers::BatchApplyUnitCaps(t2VehLabs, maxT2Veh);

        // Gantries
        array<string> gantries = UnitHelpers::GetAllGantries();
        // Front::EcoLadder: no native gantry; the ladder raises the allowance. Played (h25):
        // native gantries at stage 3, and a native order that never framed blocking the ladder's
        // Front::DirectGantry: Front_TryLadderGantry orders it, so no native gantry either
        int gantryCap = (!FrontEcoLadder::On() && !Global::RoleSettings::Front::DirectGantry && metalIncome >= Global::RoleSettings::Front::MetalIncomeForGantry) ? 1 : 0;
        if (g_frontGantryAllowance > gantryCap) gantryCap = g_frontGantryAllowance;   // never below what the ladder raised
        UnitHelpers::BatchApplyUnitCaps(gantries, gantryCap);
    }

    /******************************************************************************

    ECO LADDER GANTRY (Global::RoleSettings::Front::EcoLadder*)

    ******************************************************************************/

    int g_frontGantryAllowance = 0;
    // Our T2 factories and gantries that stand finished, with their turret counts
    void Front_SpendFactories(array<CCircuitUnit@>@ found, array<int>@ nanos) {
        array<string>@ keys = Factory::allFactories.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = null;
            if (!Factory::allFactories.get(keys[i], @f) || f is null || f.circuitDef is null || f.GetBuildProgress() < 1.0f) continue;
            const string n = f.circuitDef.GetName();
            if (!UnitHelpers::IsT2BotLab(n) && !UnitHelpers::IsT2VehicleLab(n) && !UnitHelpers::IsLandGantry(n)) continue;
            found.insertLast(f); nanos.insertLast(Factory::_GetNanoCount(f));
        }
    }

    // A site the engine accepts for a gantry: around each finished T2 factory of ours, then at
    // 600/1200/1800 from the start toward the map centre, spiralling out 96 a ring.
    // (played: the native EnqueueLandGantry tried only near the preferred factory spot: "no site at all")
    bool Front_GantrySite(CCircuitDef@ gantry, AIFloat3 &out site) {
        array<AIFloat3> anchors;
        array<CCircuitUnit@> facs; array<int> nanos;
        Front_SpendFactories(facs, nanos);
        for (uint i = 0; i < facs.length(); ++i) anchors.insertLast(facs[i].GetPos(ai.frame));
        const AIFloat3 start = Global::Map::StartPos;
        const AIFloat3 centre(float(aiTerrainMgr.GetTerrainWidth()) * MapCenterFraction, 0.0f, float(aiTerrainMgr.GetTerrainHeight()) * MapCenterFraction);
        const float d = sqrt(MapHelpers::SqDist(start, centre));
        for (int k = 1; k <= 3 && d > 1.0f; ++k) {
            const float f = AiMin(float(k) * NanoSearchAdvanceStep, d) / d;
            anchors.insertLast(AIFloat3(start.x + (centre.x - start.x) * f, 0.0f, start.z + (centre.z - start.z) * f));
        }
        const int facing = LayoutHelpers::FacingToward(start, centre);
        for (uint a = 0; a < anchors.length(); ++a) {
            for (int ring = 1; ring <= 8; ++ring) {
                for (int k = 0; k < 8; ++k) {
                    const float ang = NanoSearchAngleStep * float(k);
                    AIFloat3 p(anchors[a].x + cos(ang) * NanoSearchRingSpacing * float(ring), 0.0f, anchors[a].z + sin(ang) * NanoSearchRingSpacing * float(ring));
                    if (p.x < 200.0f || p.z < 200.0f || p.x > float(aiTerrainMgr.GetTerrainWidth()) - 200.0f || p.z > float(aiTerrainMgr.GetTerrainHeight()) - 200.0f) continue;
                    if (!aiTerrainMgr.CanReserveBuilding(gantry, p, facing)) continue;
                    site = p;
                    return true;
                }
            }
        }
        return false;
    }

    // Owner (2026-10-16): the eco ladder's last step (FrontEcoLadder::S_GANTRY, two advanced fusions
    // standing): one land gantry, held until metal income reaches Front::EcoLadderGantryMetalIncome
    // (150). Sited round our T2 factories, then round the eco anchor and the
    // start, then engine-sited round the eco anchor. Played (h25, All That Glitters +75): "no gantry
    // site", then a native gantry order that never framed held it silently for 10 minutes; every hold
    // is logged now, and another order without a frame is waited on for 90 s only.
    IUnitTask@ g_frontLadderGantryTask = null;
    bool g_frontGantryCorridorOff = false;
    void Front_GantryTaskRemoved(IUnitTask@ task) {
        if (!g_frontGantryCorridorOff || task !is g_frontLadderGantryTask) return;
        g_frontGantryCorridorOff = false;
        aiTerrainMgr.SetFactoryCorridorPolicy(LayoutHelpers::CorridorsForRole(Global::AISettings::Role), Global::AISettings::Role == AiRole::FRONT);
        GenericHelpers::LogUtil("[FRONT][Eco] gantry order ended (" + (task.GetUnits().length() > 0 ? "staffed" : "no builder") + "); factory corridors restored", 1);
    }
    int g_frontLadderGantryRetry = -1;
    int g_frontLadderGantryLog = -100000;
    int g_frontStaleGantrySince = -1;   // first frame Builder counted a land gantry order with no frame of it
    int g_frontLadderGantryTry = 0;     // engine-sited orders so far; each retry takes the next anchor
    AIFloat3 g_frontLadderGantrySite;   // where the open order was placed
    array<AIFloat3> g_frontFailedGantrySites;   // orders that died there with no frame
    // Played (h27, Scylla +75, corner start): five engine-sited orders round the corner died, and the next
    // one went back to the same spots; a spot within 500 of a dead order is skipped now
    bool Front_GantrySiteFailed(const AIFloat3 &in p) {
        for (uint i = 0; i < g_frontFailedGantrySites.length(); ++i)
            if (MapHelpers::SqDist(p, g_frontFailedGantrySites[i]) < GantryFailedSiteRadius * GantryFailedSiteRadius) return true;
        return false;
    }
    // Engine-sited anchors, one per retry: the start, then 600, 1200, 1800 and 2400 toward the centre, skipping
    // any near a dead order. Played (h26, All That Glitters +75): the eco anchor alone sat on the map edge and
    // every order died there within 7 s, four times; (h27, Scylla +75) the preferred factory spot in a corner
    // start died too, so it is no longer tried.
    // Owner (2026-10-17): FrontEcoLadder::GantryAnchors (behind and beside the start) instead of steps toward
    // the centre; played (p17c, All That Glitters +75) the steps toward the centre were on the front line.
    AIFloat3 Front_LadderGantryFallback(int k) {
        array<AIFloat3>@ a = FrontEcoLadder::GantryAnchors();
        const int n = int(a.length());
        for (int j = 0; j < n; ++j) {
            const AIFloat3 p = a[(k + j) % n];
            if (!Front_GantrySiteFailed(p)) return p;
        }
        return a[k % n];   // all dead: go round again
    }
    // Logged at most once a minute: why the ladder's gantry is not ordered (played h25: silent for 10 min)
    IUnitTask@ Front_LadderGantryHeld(const string &in why) {
        if (ai.frame - g_frontLadderGantryLog >= 60 * SECOND) {
            g_frontLadderGantryLog = ai.frame;
            GenericHelpers::LogUtil("[FRONT][Eco] gantry held: " + why, 1);
        }
        return null;
    }
    // A site for the ladder's gantry: rings of 128 out to 2048 round FrontEcoLadder::GantryAnchors (behind
    // and beside the start; owner, 2026-10-17: no longer round the T2 factories first, which stand forward).
    // Played (h25, All That Glitters): "no gantry site" near the T2 factories.
    bool Front_LadderGantrySite(CCircuitDef@ gantry, AIFloat3 &out site) {
        const AIFloat3 start = Global::Map::StartPos;
        const AIFloat3 centre(float(aiTerrainMgr.GetTerrainWidth()) * MapCenterFraction, 0.0f, float(aiTerrainMgr.GetTerrainHeight()) * MapCenterFraction);
        const int facing = LayoutHelpers::FacingToward(start, centre);
        array<AIFloat3>@ anchors = FrontEcoLadder::GantryAnchors();
        for (uint a = 0; a < anchors.length(); ++a) {
            for (int ring = 1; ring <= 16; ++ring) {
                for (int k = 0; k < 12; ++k) {
                    const float ang = GantrySearchAngleStep * float(k);
                    AIFloat3 p(anchors[a].x + cos(ang) * GantrySearchRingSpacing * float(ring), 0.0f, anchors[a].z + sin(ang) * GantrySearchRingSpacing * float(ring));
                    if (p.x < 200.0f || p.z < 200.0f || p.x > float(aiTerrainMgr.GetTerrainWidth()) - 200.0f || p.z > float(aiTerrainMgr.GetTerrainHeight()) - 200.0f) continue;
                    if (Front_GantrySiteFailed(p) || !aiTerrainMgr.CanReserveBuilding(gantry, p, facing)) continue;
                    site = p;
                    return true;
                }
            }
        }
        return false;
    }
    // The gantry's metal income: the ladder's (Front::EcoLadderGantryMetalIncome) or, without the ladder,
    // Front::MetalIncomeForGantry (owner, 2026-10-25: 225 in every profile)
    float Front_GantryMetalIncome() {
        // owner 2026-12-06: with Brush Guard / the lane reserve well stocked the gantry goes up at +100 (t3_shift.as)
        return T3Shift::GantryMetalIncome(FrontEcoLadder::On() ? Global::RoleSettings::Front::EcoLadderGantryMetalIncome : Global::RoleSettings::Front::MetalIncomeForGantry);
    }
    // Owner (2026-10-25): every FRONT orders its gantry once metal income passes the gate. With the ladder,
    // at its gantry step, or before it once income is there (a FRONT at +225 whose advanced fusion never
    // stood waited for good); without it (Front::DirectGantry), the same order by our T2 constructors in place
    // of the native factory switch, which wanted the gantry's cost in the bank or 1.2x it per factory in army
    // Owner 2026-11-24: a bank that already pays for the gantry waives the income gate (Tartar: team 13
    // sat on 9-10k metal and a full energy bank for 7 min while "metal income +73..133 of 125")
    bool Front_GantryBankPaid(CCircuitDef@ gantry) {
        const float k = Global::RoleSettings::Front::GantryBankMetalCosts;
        if (k <= 0.0f || gantry is null) return false;
        const float es = aiEconomyMgr.energy.storage;
        return aiEconomyMgr.metal.current >= k * gantry.costM
            && es > 0.0f && aiEconomyMgr.energy.current >= Global::RoleSettings::Front::GantryBankEnergyFill * es;
    }
    IUnitTask@ Front_TryLadderGantry(CCircuitUnit@ u) {
        if (!FrontEcoLadder::IsLadderT2(u)) return null;
        const string side = Global::AISettings::Side;
        CCircuitDef@ gantry = ai.GetCircuitDef(UnitHelpers::GetLandGantryForSide(side));
        if (gantry is null || !u.circuitDef.CanBuild(gantry)) return null;
        const bool bankPaid = Front_GantryBankPaid(gantry);
        if (FrontEcoLadder::On()) {
            const int stage = FrontEcoLadder::Stage();
            if (stage > FrontEcoLadder::S_GANTRY) return null;
            if (stage < FrontEcoLadder::S_GANTRY && !bankPaid && Economy::GetMinMetalIncomeLast10s() < Front_GantryMetalIncome()) return null;
        } else if (!Global::RoleSettings::Front::DirectGantry) return null;
        const int ours = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllGantries());   // standing and framed
        if (ours > 0) return null;
        if (g_frontLadderGantryTask !is null) {
            if (!g_frontLadderGantryTask.IsDead()) return null;
            // the order died with no frame: that spot is not tried again
            @g_frontLadderGantryTask = null;
            g_frontFailedGantrySites.insertLast(g_frontLadderGantrySite);
            // native gantries are off while the ladder is on, so a queued gantry with nothing framed is our dead
            // order. Played (h27, Scylla +75): the counter stayed up after the order died and the ladder then held
            // on "another gantry order is queued with no frame" for the rest of the game
            if (aiBuilderMgr.GetUnfinishedCount(gantry) == 0) { Builder::LandGantryQueuedCount = 0; g_frontStaleGantrySince = -1; }
            g_frontLadderGantryRetry = ai.frame + 30 * SECOND;
            GenericHelpers::LogUtil("[FRONT][Eco] gantry order died with no frame at " + int(g_frontLadderGantrySite.x) + "," + int(g_frontLadderGantrySite.z)
                + " (" + g_frontFailedGantrySites.length() + " dead spots); retry in 30 s at the next site", 1);
            return null;
        }
        // Another order (native or a stale counter) with no frame: wait 90 s for it, then order our own
        if ((Builder::LandGantryQueuedCount + Builder::WaterGantryQueuedCount) > 0) {
            if (g_frontStaleGantrySince < 0) g_frontStaleGantrySince = ai.frame;
            if (ai.frame - g_frontStaleGantrySince < 90 * SECOND)
                return Front_LadderGantryHeld("another gantry order is queued with no frame (" + ((ai.frame - g_frontStaleGantrySince) / SECOND) + " of 90 s)");
        } else g_frontStaleGantrySince = -1;
        if (ai.frame < g_frontLadderGantryRetry) return null;
        const float mi = Economy::GetMinMetalIncomeLast10s();
        const float ei = Economy::GetMinEnergyIncomeLast10s();   // owner 2026-11-09: energy held for 10 s too
        if (!bankPaid && (mi < Front_GantryMetalIncome() || ei < Global::RoleSettings::Front::EnergyIncomeForGantry))
            return Front_LadderGantryHeld("metal income +" + int(mi) + " of " + int(Front_GantryMetalIncome())
                + ", energy income +" + int(ei) + " of " + int(Global::RoleSettings::Front::EnergyIncomeForGantry) + " (10 s min)"
                + " | advanced fusions " + FrontEcoLadder::AdvFusions() + "/" + FrontEcoLadder::AdvFusionsTotal());
        if (g_frontGantryAllowance < 1) g_frontGantryAllowance = 1;
        UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllGantries(), g_frontGantryAllowance);
        dictionary mapLimits = Global::Map::Config.UnitLimits;   // map limits win
        UnitHelpers::ApplyUnitLimits(mapLimits);
        if (!gantry.IsAvailable(ai.frame))
            return Front_LadderGantryHeld(gantry.GetName() + " unavailable (count " + gantry.count + ", cap " + gantry.maxThisUnit + ")");
        AIFloat3 site;
        // owner 2026-11-18: a site cleared of our rear porc / eco (front_gantry_clear.as) comes first once ready
        int clearFacing = 0;
        const int clearing = FrontGantryClear::Pending(gantry, site, clearFacing);
        if (clearing == 1) {
            IUnitTask@ rt = FrontGantryClear::BuilderTask(u);
            if (rt !is null) return rt;
            return Front_LadderGantryHeld("clearing a gantry site at " + int(site.x) + "," + int(site.z));
        }
        const bool cleared = clearing == 2;
        bool sited = cleared || Front_LadderGantrySite(gantry, site);
        if (!sited && Global::Map::HasStart) {
            // no reservable footprint round the anchors: the nearest site only our rear porc / eco blocks is cleared first
            const AIFloat3 centre(float(aiTerrainMgr.GetTerrainWidth()) * MapCenterFraction, 0.0f, float(aiTerrainMgr.GetTerrainHeight()) * MapCenterFraction);
            if (FrontGantryClear::Try(gantry, LayoutHelpers::FacingToward(Global::Map::StartPos, centre))) {
                IUnitTask@ rt = FrontGantryClear::BuilderTask(u);
                if (rt !is null) return rt;
                return Front_LadderGantryHeld("clearing a gantry site");
            }
        }
        float shake = SQUARE_SIZE * 4;
        if (!sited) {
            // no reservable footprint found: the engine places it itself, round the next fallback anchor
            site = Front_LadderGantryFallback(g_frontLadderGantryTry++);
            shake = SQUARE_SIZE * 48;
        }
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, gantry, site, gantry, shake, false, true, 600 * SECOND));
        if (t is null) {
            if (cleared) FrontGantryClear::OrderFailed();
            g_frontLadderGantryRetry = ai.frame + 60 * SECOND;
            GenericHelpers::LogUtil("[FRONT][Eco] gantry could not be ordered at " + int(site.x) + "," + int(site.z) + (sited ? "" : " (engine-sited, try " + g_frontLadderGantryTry + ")") + "; retry in 60 s", 1);
            return null;
        }
        // Owner 2026-11-09: native's unlogged auto-aborts (Reevaluate's income-drop abort of a >1000-metal build
        // with the bank empty, the safe-reach check on the walk) killed every order 0.1-3 s after it was given
        // (headless front-gantry125-runs, Carrot Mountains); the order's 600 s timeout still ends it
        IBuilderTask@ gbt = cast<IBuilderTask>(t);
        if (gbt !is null) gbt.canAutoAbort = false;
        // Owner 2026-11-09: every unframed death was native "CBFactoryTask: no site for <gantry> at all" (radius
        // 1600, canBuildHere=1) after [FactoryCorridor] probes (front-gantry125-runs g2/g3: 9 of 11 orders); the
        // factory corridor is lifted while our gantry order is open and restored when the order ends
        aiTerrainMgr.SetFactoryCorridorPolicy(false, true);
        g_frontGantryCorridorOff = true;
        Builder::MarkGantryEnqueued();
        @g_frontLadderGantryTask = t; g_frontLadderGantrySite = site;
        if (cleared) FrontGantryClear::Ordered(t);
        GenericHelpers::LogUtil("[FRONT][Eco] gantry " + gantry.GetName() + " ordered at " + int(site.x) + "," + int(site.z) + (cleared ? " (cleared site)" : sited ? " (reserved site)" : " (engine-sited, try " + g_frontLadderGantryTry + ")")
            + " | M +" + int(mi) + " E +" + int(ei) + " bank " + int(aiEconomyMgr.metal.current) + " by " + u.circuitDef.GetName() + " " + u.id, 1);
        return t;
    }

    void Front_IncomeBuilderLimits(float metalIncome) {
        // Determine cap: 35 metal income per lab (e.g., 70 -> 2 labs)
        int t1BuilderCap = 5 * int(metalIncome / Global::RoleSettings::Front::MetalIncomePerT1Builder);
        if (t1BuilderCap < Global::RoleSettings::Front::MinBuilderCap) t1BuilderCap = Global::RoleSettings::Front::MinBuilderCap;
        t1BuilderCap += FrontT2LabCrew::ExtraCap();   // owner 2026-11-23: room for the T2 factory crew

        string side = Global::AISettings::Side;
        
        // T1 Builders
        array<string> t1Builders = UnitHelpers::GetT1LandBuilders(side);
        UnitHelpers::BatchApplyUnitCaps(t1Builders, t1BuilderCap);

        // T2 Builder Cap Logic
        int t2BuilderCap = 5 * int(metalIncome / Global::RoleSettings::Front::MetalIncomePerT2Builder);
        if (t2BuilderCap < Global::RoleSettings::Front::MinBuilderCap) t2BuilderCap = Global::RoleSettings::Front::MinBuilderCap;

        // T2 Builders
        array<string> t2Builders = UnitHelpers::GetT2LandBuilders(side);
        UnitHelpers::BatchApplyUnitCaps(t2Builders, t2BuilderCap);
    }

    void Front_IncomeNanoLimits(float energyIncome) {
        int nanoCap = int(energyIncome / Global::RoleSettings::Front::NanoEnergyPerUnit);
        
        if (nanoCap < Global::RoleSettings::Front::NanoMinCount) {
            nanoCap = Global::RoleSettings::Front::NanoMinCount;
        }

        if (energyIncome > Global::RoleSettings::Front::NanoEnergyIncomeThresholdForMax) {
            nanoCap = Global::RoleSettings::Front::NanoMaxCount;
        }
        nanoCap = FrontFactoryNanos::Cap(nanoCap);   // the T2 labs' turrets still to be framed
        nanoCap = FrontGantryNanos::Cap(nanoCap);    // ... and the gantries' caretakers
        // D-486: while metal floats, fill mode may add FillWorkers turrets past
        // the energy cap (played: the cap, energy income / 150, held a FRONT AI
        // at +58 metal/s to its turrets, and every fill ask was refused).
        nanoCap = AiMax(nanoCap, FrontFactorySupport::FillCapFloor());
        array<string> nanos = UnitHelpers::GetT1NanoUnitNames();
        UnitHelpers::BatchApplyUnitCaps(nanos, nanoCap);
    }

    /******************************************************************************

    BUILDER LOGIC

    ******************************************************************************/ 

    // Helper to attempt building a T1 nano caretaker
    IUnitTask@ Front_TryBuildNano(float metalIncome, bool baseOnly = false) {
        float energyPercent = (aiEconomyMgr.energy.storage > 0.0f)
            ? (aiEconomyMgr.energy.current / aiEconomyMgr.energy.storage)
            : 0.0f;

        // Primary condition: reserves-based gate (legacy behavior).
        bool allowByReserves = EconomyHelpers::ShouldBuildT1Nano_ByReserves(
            /*metalCurrent*/ aiEconomyMgr.metal.current,
            /*buildWhenOverMetal*/ Global::RoleSettings::Front::NanoBuildWhenOverMetal,
            /*energyPercent*/ energyPercent
        );

        // Secondary condition: early construction turret allowance when
        // income is above a small threshold but we have no nanos yet.
        // This lets us get the first nano online without needing a big
        // metal stockpile, while still preventing early over-spam.
        int existingNanos = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetT1NanoUnitNames());
        bool allowFirstNanoByIncome = (metalIncome > Global::RoleSettings::Front::NanoMinIncomeForFirst && existingNanos < 1);

        if (allowByReserves || allowFirstNanoByIncome) {
            CCircuitUnit@ targetFactory = FrontFactorySupport::Active()
                ? FrontFactorySupport::FactoryNeedingSupport() : Factory::SelectFactoryNeedingNano();
            if (targetFactory !is null && (!baseOnly || MapHelpers::SqDist(targetFactory.GetPos(ai.frame), Global::Map::StartPos)
                <= Global::RoleSettings::Front::BaseSupportRadius * Global::RoleSettings::Front::BaseSupportRadius)) {
                // FRONT uses completed reachable power and live queued tasks,
                // not the legacy lifetime enqueue counter (which survives loss).
                IUnitTask@ tNano = FrontFactorySupport::Active() && FrontFactorySupport::OwnsFactory(targetFactory)
                    ? Builder::EnqueueT1Nano(UnitHelpers::GetSideForUnitName(targetFactory.circuitDef.GetName()),
                        targetFactory.GetPos(ai.frame),SQUARE_SIZE*24,300*SECOND,Task::Priority::HIGH)
                    : Factory::EnqueueNanoForFactory(targetFactory, Task::Priority::HIGH);
                if (tNano !is null) return tNano;
            }
        }
        return null;
    }

    IUnitTask@ Front_T1Constructor_AiMakeTask(CCircuitUnit@ u, IUnitTask@ defaultTask, float metalIncome, float energyIncome, bool isEnergyStalling, bool isEnergyFull) {
        // Econ snapshot is passed by caller (min over last 10s for incomes)

        // Recovering (Front::Recovery): no T2 lab/plant, second T1 factory or nano until income is back
        if (FrontRecovery::Active()) return defaultTask;

        AIFloat3 conLocation = u.GetPos(ai.frame);
        string unitSide = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());

        // Primary constructor branch (Bots)
        if (FrontConstructors::IsBase(u.id) && (u.circuitDef.GetName() == "armck" || u.circuitDef.GetName() == "corck" || u.circuitDef.GetName() == "legck")) {
            int t2ConstructionBotCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors());
            int t2LabCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotLabs());

            // Fast-track: if we have zero T2 bot labs and ANY trigger is met, build a T2 Bot Lab now.
            // Triggers (OR):
            //  1) metal income >= configured threshold
            //  2) game time >= 22 minutes
            //  3) stored metal >= T2 bot lab cost
            if (t2LabCount < 1) {
                const float incomeTrigger = Global::RoleSettings::Front::MinimumMetalIncomeForFirstT2Lab;
                const bool timeTriggerMet = (ai.frame >= (Global::RoleSettings::Front::TimeTriggerForFirstT2LabSeconds * SECOND))
                    && (metalIncome >= Global::RoleSettings::Front::TimeTriggerForFirstT2LabMinMetalIncome);
                const bool incomeTriggerMet = (metalIncome >= incomeTrigger);
                // Resolve T2 lab cost for stored-metal trigger
                bool storedMetalTriggerMet = false;
                string t2LabName = UnitHelpers::GetT2BotLabForSide(unitSide);
                CCircuitDef@ t2LabDef = ai.GetCircuitDef(t2LabName);
                if (t2LabDef !is null) {
                    storedMetalTriggerMet = (aiEconomyMgr.metal.current >= (t2LabDef.costM * Global::RoleSettings::Front::T2LabStoredMetalThresholdRatio));
                }
                if (incomeTriggerMet || timeTriggerMet || storedMetalTriggerMet) {
                    AIFloat3 anchor2 = Global::Map::StartPos;
                    IUnitTask@ t2b = Builder::EnqueueT2BotLabIfNeeded(unitSide, anchor2, SQUARE_SIZE * 30, SECOND * 300);
                    if (t2b !is null) return t2b;
                }
            }

            // Transition to vehicles if metal income > threshold and no vehicle plant
            int t1VehLabCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1VehicleLabs());
            if (metalIncome > Global::RoleSettings::Front::MinimumMetalIncomeForT1FactoryTransition && t1VehLabCount < 1) {
                AIFloat3 pos = Global::Map::StartPos;
                IUnitTask@ tVeh = Builder::EnqueueT1VehiclePlant(unitSide, pos, SQUARE_SIZE * 24, 600 * SECOND);
                if (tVeh !is null) return tVeh;
            }

            // Try T2 lab if eco allows
            bool shouldT2Lab = EconomyHelpers::ShouldBuildT2BotLab(
                /*mi*/ metalIncome,
                /*ei*/ energyIncome,
                /*metalCurrent*/ aiEconomyMgr.metal.current,
                /*requiredMetalIncome*/ Global::RoleSettings::Front::MinimumMetalIncomeForT2Lab,
                /*requiredMetalCurrent*/ Global::RoleSettings::Front::RequiredMetalCurrentForT2Lab,
                /*requiredEnergyIncome*/ Global::RoleSettings::Front::MinimumEnergyIncomeForT2Lab,
                /*constructorDef*/ u.circuitDef,
                /*t2BotLabCount*/ t2LabCount,
                /*maxAllowed*/ Global::RoleSettings::Front::MaxT2BotLabs,
                /*hasPrimaryFactory*/ (Factory::primaryT1BotLab !is null)
            );

            if (shouldT2Lab) {
                // Place near our T1 Bot Lab (or commander fallback via Factory)
                AIFloat3 anchor = Global::Map::StartPos;
                IUnitTask@ tLab = Builder::EnqueueT2BotLabIfNeeded(unitSide, anchor, SQUARE_SIZE * 30, SECOND * 300);
                if (tLab !is null) return tLab;
            }

            // After T2 lab attempt: build a T1 nano caretaker when either reserves allow
            // it or we're early-game with sufficient income and zero existing nanos.
            // Route through centralized per-factory nano selection and enqueue helpers.
            IUnitTask@ tNano = Front_TryBuildNano(metalIncome, true);
            if (tNano !is null) return tNano;

        }

        // Primary constructor branch (Vehicles)
        if (FrontConstructors::IsBase(u.id) && (u.circuitDef.GetName() == "armcv" || u.circuitDef.GetName() == "corcv" || u.circuitDef.GetName() == "legcv")) {
            int t2VehLabCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2VehicleLabs());
            
            // Fast-track: if we have zero T2 vehicle labs and ANY trigger is met, build a T2 Vehicle Plant now.
            if (t2VehLabCount < 1) {
                const float incomeTrigger = Global::RoleSettings::Front::MinimumMetalIncomeForFirstT2VehiclePlant;
                const bool timeTriggerMet = (ai.frame >= (Global::RoleSettings::Front::TimeTriggerForFirstT2LabSeconds * SECOND))
                    && (metalIncome >= Global::RoleSettings::Front::TimeTriggerForFirstT2LabMinMetalIncome);
                const bool incomeTriggerMet = (metalIncome >= incomeTrigger);
                
                // Resolve T2 vehicle lab cost for stored-metal trigger
                bool storedMetalTriggerMet = false;
                string t2VehName = "";
                if (unitSide == "armada") t2VehName = "armavp";
                else if (unitSide == "cortex") t2VehName = "coravp";
                else if (unitSide == "legion") t2VehName = "legavp";
                
                if (t2VehName != "") {
                    CCircuitDef@ t2VehDef = ai.GetCircuitDef(t2VehName);
                    if (t2VehDef !is null) {
                        storedMetalTriggerMet = (aiEconomyMgr.metal.current >= (t2VehDef.costM * Global::RoleSettings::Front::T2LabStoredMetalThresholdRatio));
                    }
                }

                if (incomeTriggerMet || timeTriggerMet || storedMetalTriggerMet) {
                    IUnitTask@ tVeh2 = Builder::EnqueueT2VehiclePlant(unitSide, Global::Map::StartPos, SQUARE_SIZE * 24, 600 * SECOND);
                    if (tVeh2 !is null) return tVeh2;
                }
            }

            // Transition to bots if metal income > threshold and no bot lab
            int t1BotLabCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1BotLabs());
            if (metalIncome > Global::RoleSettings::Front::MinimumMetalIncomeForT1FactoryTransition && t1BotLabCount < 1) {
                AIFloat3 pos = Global::Map::StartPos;
                IUnitTask@ tBot = Builder::EnqueueT1BotLab(unitSide, pos, SQUARE_SIZE * 24, 600 * SECOND);
                if (tBot !is null) return tBot;
            }
            
            // Try building nano
            IUnitTask@ tNano = Front_TryBuildNano(metalIncome, true);
            if (tNano !is null) return tNano;

            // No special vehicle-only eco tasks for now; default
            return defaultTask;
        }

        IUnitTask@ support = Front_TryBuildNano(metalIncome, true);
        return support is null ? defaultTask : support;
    }

    int g_frontPrimaryT2Asked = -100000;          // last frame the primary T2 constructor reached the fusion rule
    const int FrontFusionWorkerWaitSeconds = 30;   // after that, another T2 constructor runs the rule
    int g_frontFusionTookId = -1;                  // last builder put on a queued fusion, and when
    int g_frontFusionTookFrame = -100000;
    dictionary g_frontFusionRest;                  // builder id -> frame its takeover rest ends

    IUnitTask@ Front_T2Constructor_AiMakeTask(CCircuitUnit@ u, IUnitTask@ defaultTask, bool isEnergyFull, float metalIncome, float energyIncome, float metalCurrent, bool isEnergyLessThan90Percent) {
        // Normal fusion stays eligible until both FRONT AFUS income floors clear.
        // Native default energy selection observes the same availability gate.

        string unitSide = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());

        const bool isPrimary = (u is Builder::primaryT2BotConstructor || u is Builder::primaryT2VehConstructor);
        // Owner 2026-11-20: the primary may never come here (All That Smolders: AI 15's primary was its dedicated
        // mex upgrader and the secondary sat in the commander group, so no fusion all game on a 10k metal bank).
        // Once the primary has not asked for 30 s, any other T2 constructor that does ask runs the same rule.
        if (isPrimary) g_frontPrimaryT2Asked = ai.frame;
        const bool fusionWorker = isPrimary || ai.frame - g_frontPrimaryT2Asked > FrontFusionWorkerWaitSeconds * SECOND;
        // Owner 2026-11-20: native re-asks a busy builder; a constructor already on a fusion stays on it
        // (headless: answering with the default task swapped it off every second, and the next ask took the
        // same unstaffed order again, 100+ takeovers per game, the fusion never finished)
        if (!FrontEcoLadder::On() && Builder::IsOnFusion(u)) return u.task;
        const bool freelance = (u is Builder::freelanceT2BotConstructor || u is Builder::freelanceT2VehConstructor);
        // Freelance T2 constructors just do default tasks (unless standing in for the primary)
        if (freelance && !fusionWorker) {
            return defaultTask;
        }

        AIFloat3 anchor = Global::Map::StartPos;

        if (fusionWorker && !FrontEcoLadder::On()) {   // Front::EcoLadder owns the reactors when on
            // Fusion Reactor
            if (FrontEnergyMath::NormalAllowed(
                /*mi*/ metalIncome,
                /*ei*/ energyIncome,
                /*energy<90%*/ isEnergyLessThan90Percent,
                /*reqMi*/ Global::RoleSettings::Front::MinimumMetalIncomeForFUS,
                /*reqEi*/ Global::RoleSettings::Front::MinimumEnergyIncomeForFUS,
                /*maxEi*/ Global::RoleSettings::Front::MaxEnergyIncomeForFUS,
                /*advancedAllowed*/ FrontEnergy::AdvancedAllowed(metalIncome, energyIncome)
            )) {
                IUnitTask@ tFus2 = Builder::EnqueueFUS(unitSide, anchor, SQUARE_SIZE * 32, SECOND * 300);
                if (tFus2 !is null) {
                    GenericHelpers::LogUtil("[FRONT][Fusion] ordered by " + u.circuitDef.GetName() + " " + u.id + (isPrimary ? " (primary)" : " (stand-in, primary away)")
                        + " | M +" + int(metalIncome) + " E +" + int(energyIncome) + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage), 1);
                    return tFus2;
                }
                // Owner 2026-11-19: a fusion already queued (native, build chain) that nobody builds blocked
                // EnqueueFUS all game; the constructor running the rule takes that order instead
                // Owner 2026-11-20: a takeover that does not hold (the builder is back asking within 10 s, off the
                // fusion: dropped by porc reach, an unreachable site, another program) rests that builder 60 s
                // (headless: one legack re-took the same order 21 times in a minute)
                int64 restUntil = -1;
                const string uk = "" + u.id;
                if (g_frontFusionRest.exists(uk)) g_frontFusionRest.get(uk, restUntil);
                IUnitTask@ queuedFus = (ai.frame < restUntil) ? null : Builder::UnstaffedFusionTask(u);
                if (queuedFus !is null) {
                    if (g_frontFusionTookId == u.id && ai.frame - g_frontFusionTookFrame < 10 * SECOND) {
                        g_frontFusionRest.set(uk, int64(ai.frame + 60 * SECOND));
                        GenericHelpers::LogUtil("[FRONT][Fusion] " + u.circuitDef.GetName() + " " + u.id + " did not stay on the queued fusion; rests 60 s", 1);
                        return defaultTask;
                    }
                    g_frontFusionTookId = u.id; g_frontFusionTookFrame = ai.frame;
                    GenericHelpers::LogUtil("[FRONT][Fusion] queued fusion had nobody on it: " + u.circuitDef.GetName() + " " + u.id + " takes it | M +" + int(metalIncome) + " E +" + int(energyIncome), 1);
                    return queuedFus;
                }
            }
        } 

        return defaultTask;
    }

    /******************************************************************************

    ROLE CONFIGURATION

    ******************************************************************************/

    bool Front_RoleMatch(AiRole preferredMapRole, const string &in side, const AIFloat3& in pos, const string &in defaultStartFactory) {
        bool match = false;

        if (preferredMapRole == AiRole::FRONT) match = true;
       
        if (match) { 
            GenericHelpers::LogUtil("[RoleMatch] FRONT", 2); 
        }

        return match;
    }

    void Register() {
        if (RoleConfigs::Get(AiRole::FRONT) !is null) return; // already
        RoleConfig@ cfg = RoleConfig(AiRole::FRONT, cast<MainUpdateDelegate@>(@Front_MainUpdate));

        @cfg.InitHandler = cast<InitDelegate@>(@Front_Init);
       
        @cfg.AiIsSwitchTimeHandler = cast<AiIsSwitchTimeDelegate@>(@Front_AiIsSwitchTime);
        @cfg.AiIsSwitchAllowedHandler = cast<AiIsSwitchAllowedDelegate@>(@Front_AiIsSwitchAllowed);
        @cfg.MakeSwitchIntervalHandler = cast<MakeSwitchIntervalDelegate@>(@Front_MakeSwitchInterval);

        @cfg.BuilderAiMakeTaskHandler = cast<AiMakeTaskDelegate@>(@Front_BuilderAiMakeTask);
        @cfg.FactoryAiMakeTaskHandler = cast<AiMakeTaskDelegate@>(@Front_FactoryAiMakeTask);

        @cfg.BuilderAiUnitAdded = cast<AiUnitAddedDelegate@>(@Front_BuilderAiUnitAdded);
        @cfg.BuilderAiUnitRemoved = cast<AiUnitRemovedDelegate@>(@Front_BuilderAiUnitRemoved);

        @cfg.BuilderAiTaskAddedHandler = cast<AiTaskAddedDelegate@>(@Front_BuilderAiTaskAdded);
        @cfg.BuilderAiTaskRemovedHandler = cast<AiTaskRemovedDelegate@>(@Front_BuilderAiTaskRemoved);

        @cfg.EconomyUpdateHandler = cast<EconomyUpdateDelegate@>(@Front_EconomyUpdate);
       
        @cfg.SelectFactoryHandler = cast<SelectFactoryDelegate@>(@Front_SelectFactoryHandler);
        @cfg.FactoryAiUnitAdded = cast<AiUnitAddedDelegate@>(@Front_FactoryAiUnitAdded);
        @cfg.FactoryAiUnitRemoved = cast<AiUnitRemovedDelegate@>(@Front_FactoryAiUnitRemoved);
        @cfg.FactoryAiTaskRemovedHandler = cast<AiTaskRemovedDelegate@>(@Front_FactoryAiTaskRemoved);
        @cfg.MilitaryAiMakeTaskHandler = cast<AiMakeTaskDelegate@>(@Front_MilitaryAiMakeTask);
        @cfg.MilitaryAiUnitRemoved = cast<AiUnitRemovedDelegate@>(@Front_MilitaryAiUnitRemoved);
        @cfg.MilitaryAiTaskRemovedHandler = cast<AiTaskRemovedDelegate@>(@Front_MilitaryAiTaskRemoved);

        @cfg.MilitaryAiUnitAdded = cast<AiUnitAddedDelegate@>(@Front_MilitaryAiUnitAdded);

        @cfg.RoleMatchHandler = cast<RoleMatchDelegate@>(@Front_RoleMatch);

        RoleConfigs::Register(cfg);
    }
}
