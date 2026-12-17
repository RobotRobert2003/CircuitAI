#include "air_waves.as"
// T1 reusable bombers have a separate pool; Legion gunships use native raiding.
namespace AirRaids {
    dictionary held;
    dictionary joining;
    dictionary cohort;
    CAirWaveTask@ wave = null;
    int lastTry = -100000;
    int lastLaunch = -100000;
    bool OpeningPending() { return Global::RoleSettings::Air::T1OpeningRaidEnabled && aiTerrainMgr.GetLayoutInt("air.t1.openingDone", 0) == 0; }
    int OpeningSize()
    {
        int size = aiTerrainMgr.GetLayoutInt("air.t1.openingSize", 0);
        if (size <= 0) {
            const int low = AirMath::OpeningWave(Global::RoleSettings::Air::T1OpeningBomberMin, Global::RoleSettings::Air::T1OpeningBomberMax, 0);
            const int high = AirMath::OpeningWave(Global::RoleSettings::Air::T1OpeningBomberMin, Global::RoleSettings::Air::T1OpeningBomberMax, 300);
            size = AiRandom(low, high);
            aiTerrainMgr.SetLayoutInt("air.t1.openingSize", size);
            GenericHelpers::LogUtil("[AIR][Raid] opening size drawn=" + size, 1);
        }
        return size;
    }
    void _ChainDefs(CAirWaveTask@ wave, const array<string> &in names, float priority, int group = -1)
    {
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null) wave.AddChainDef(d, priority, group);
        }
    }
    // Geothermal Powerplant, Offshore Geothermal Powerplant, Advanced Geothermal Powerplant, Prude,
    // Advanced Underwater Geothermal Powerplant (units.json, 12-02/12-04).
    array<string> Geothermals()
    {
        return array<string> = {"armgeo", "corgeo", "leggeo", "armuwgeo", "coruwgeo", "leguwgeo",
            "armageo", "corageo", "legageo", "armgmm", "armuwageo", "coruwageo", "leganavaladvgeo"};
    }
    // Fusion Reactor, Cloakable Fusion Reactor, Naval Fusion Reactor (not the advanced ones).
    array<string> Fusions()
    {
        array<string> ids = UnitHelpers::GetAllFusionReactors();
        ids.insertLast("armckfus");
        const array<string> sides = {"armada", "cortex", "legion"};
        for (uint i = 0; i < sides.length(); ++i) ids.insertLast(UnitHelpers::GetNavalFusionNameForSide(sides[i]));
        return ids;
    }
    // Owner 2026-12-02: T1 bomber chain priorities, 11 (first) .. 1 (last). Groups form clusters:
    // 0 winds + tidal generators, 1 T1 energy converters, 2 construction turrets, 3 solar collectors,
    // 4 advanced solar collectors. Unit names checked against BAR language/en/units.json.
    void ConfigureChain(CAirWaveTask@ wave)
    {
        if (wave is null) return;
        wave.SetChainPolicy(Global::RoleSettings::Air::StrikeChainRadius, Global::RoleSettings::Air::StrikeChainPassLimit,
            Global::RoleSettings::Air::StrikeChainLinkScale);
        const array<string> sides = {"armada", "cortex", "legion"};
        array<string> winds, converters, nanos, storages;
        for (uint i = 0; i < sides.length(); ++i) {
            winds.insertLast(UnitHelpers::GetWindNameForSide(sides[i]));          // Wind Turbine
            winds.insertLast(UnitHelpers::GetTidalNameForSide(sides[i]));         // Tidal Generator
            converters.insertLast(UnitHelpers::GetEnergyConverterNameForSide(sides[i]));       // Energy Converter
            converters.insertLast(UnitHelpers::GetNavalEnergyConverterNameForSide(sides[i]));  // Naval Energy Converter
            storages.insertLast(UnitHelpers::GetMetalStorageNameForSide(sides[i]));            // Metal Storage
        }
        nanos = UnitHelpers::GetT1NanoUnitNames();  // Construction Turret, Naval Construction Turret
        nanos.insertLast("armnanotct2"); nanos.insertLast("cornanotct2"); nanos.insertLast("legnanotct2"); // Advanced Construction Turret
        {
            const array<string> energy = UnitHelpers::GetAllEnergyStorages();  // Energy / Naval / Hardened Energy Storage
            for (uint i = 0; i < energy.length(); ++i) storages.insertLast(energy[i]);
            storages.insertLast("armuwms"); storages.insertLast("coruwms"); storages.insertLast("leguwmstore"); // Naval Metal Storage
            const array<string> hardened = UnitHelpers::GetAllAdvancedMetalStorages();  // Hardened Metal Storage
            for (uint i = 0; i < hardened.length(); ++i) storages.insertLast(hardened[i]);
        }
        // 1 and 2: wind/tidal blocks 3x2 or larger, then pairs and rows of 2+; a lone one is 11 (priority 1).
        _ChainDefs(wave, winds, 1.0f, 0);
        wave.AddChainCluster(0, 11.0f, 6, 3, 2);
        wave.AddChainCluster(0, 10.0f, 2, 2, 1);
        // Owner 2026-12-04: the overrides (wind blocks, geothermals, fusions) lead the chain too, so the
        // in-flight override and the chain agree: geothermals 10.8, fusions 10.6, ahead of wind pairs (10).
        _ChainDefs(wave, Geothermals(), 10.8f);
        _ChainDefs(wave, Fusions(), 10.6f);
        // 4: at least 6 T1 energy converters together; a smaller group is 11.
        _ChainDefs(wave, converters, 1.0f, 1);
        wave.AddChainCluster(1, 8.0f, 6, 1, 1);
        // 5: 2+ construction turrets in a line or box.
        _ChainDefs(wave, nanos, 1.0f, 2);
        wave.AddChainCluster(2, 7.0f, 2, 2, 1);
        // 6: solar collectors 1x2 or larger.
        _ChainDefs(wave, UnitHelpers::GetAllT1Solar(), 1.0f, 3);
        wave.AddChainCluster(3, 6.0f, 2, 2, 1);
        // 7: advanced solar collectors 2x2 or larger.
        _ChainDefs(wave, UnitHelpers::GetAllT2Solar(), 1.0f, 4);
        wave.AddChainCluster(4, 5.0f, 4, 2, 2);
        // 8: energy and metal storages.
        _ChainDefs(wave, storages, 4.0f);
        // 9: T1/T2 bot labs, vehicle plants, aircraft plants; T1 shipyards, hovercraft platforms,
        // naval hovercraft platforms, seaplane platforms.
        _ChainDefs(wave, UnitHelpers::GetAllT1T2LandLabsAndAircraftPlants(), 3.0f);
        _ChainDefs(wave, UnitHelpers::GetAllT1Shipyards(), 3.0f);
        _ChainDefs(wave, UnitHelpers::GetAllT1HoverPlants(), 3.0f);
        _ChainDefs(wave, UnitHelpers::GetAllFloatingHoverPlants(), 3.0f);
        _ChainDefs(wave, UnitHelpers::GetAllSeaplanePlatforms(), 3.0f);
        // 10: commanders.
        for (int id = 1; id <= ai.GetDefCount(); ++id) {
            CCircuitDef@ d = ai.GetCircuitDef(id);
            if (d !is null && d.IsMobile() && UnitHelpers::IsCommander(d)) wave.AddChainDef(d, 2.0f, -1);
        }
        // 11: single winds, solars, mexes, T1/T1.5 static AA and defences, every other structure.
        wave.SetChainDefaultStatic(1.0f);
    }
    bool IsBomber(const CCircuitDef@ d)
    {
        return d !is null && (d.GetName() == "armthund" || d.GetName() == "corshad");
    }
    IUnitTask@ MakeTask(CCircuitUnit@ u)
    {
        if (!AirEconomy::Active() || u is null) return null;
        // Generic DEFEND waits for armed enemy groups and misses exposed eco.
        // Reuse the threat-aware raider's full enemy scan for this light gunship.
        if (u.circuitDef.GetName() == "legmos") return aiMilitaryMgr.Enqueue(TaskF::Common(Task::FightType::RAID));
        if (!IsBomber(u.circuitDef)) return null;
        const string key = "" + u.id;
        if (joining.exists(key)) {
            joining.delete(key);
            if (wave !is null && !wave.IsDead()) return wave;
        }
        IUnitTask@ stage = AirWaves::StagingTask(u, true);
        if (stage !is null) held.set(key, true);
        return stage;
    }
    void Update()
    {
        if (!AirEconomy::Active() || ai.frame - lastTry < 10 * SECOND) return;
        lastTry = ai.frame;
        // Actual defensive ownership removes members from held. Do not veto
        // unrelated reserves merely because another unit is defending land.
        if (wave !is null && !wave.IsDead()
            && ai.frame-lastLaunch < AiMax(1, Global::RoleSettings::Air::StrikeCadenceSeconds)*SECOND) return;
        if (wave !is null) {
            int survivors = 0;
            array<string>@ ids = cohort.getKeys();
            for (uint i = 0; i < ids.length(); ++i) if (ai.GetTeamUnit(parseInt(ids[i])) !is null) ++survivors;
            GenericHelpers::LogUtil("[AIR][Raid] previous cohort=" + cohort.getSize() + " survivors=" + survivors
                + " committed=" + !wave.IsDead(), 1);
            cohort.deleteAll(); joining.deleteAll(); @wave = null;
        }
        if (OpeningPending() && aiTerrainMgr.GetLayoutInt("air.t1.openingReady", 0) == 0) return;
        array<string>@ candidates = held.getKeys();
        for (uint i = 0; i < candidates.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(candidates[i]));
            if (u is null || (u.task !is null && u.task.GetType() == int(Task::Type::PLAYER))) held.delete(candidates[i]);
        }
        const int minimum = OpeningPending() ? OpeningSize() : Global::RoleSettings::Air::T1RaidMinimum;
        if (int(held.getSize()) < minimum
            || AirOperations::AvailableFighters(true, true) < AirEconomy::EnemyAir()) return;
        array<string>@ ids = held.getKeys();
        CCircuitUnit@ first = ai.GetTeamUnit(parseInt(ids[0]));
        if (first is null) { held.delete(ids[0]); return; }
        @wave = cast<CAirWaveTask>(aiMilitaryMgr.Enqueue(TaskF::Wave()));
        if (wave is null) return;
        AirWaves::ConfigureStrike(wave, ai.GetCircuitDef(first.circuitDef.GetName()), held);
        wave.SetMissionPolicy(Global::RoleSettings::Air::StrikeCorridorPadding,
            Global::RoleSettings::Air::StrikeEdgeInset, Global::RoleSettings::Air::StrikeUnknownReserve,
            Global::RoleSettings::Air::StrikeRiskScale, Global::RoleSettings::Air::StrikeArmyReserve,
            Global::RoleSettings::Air::StrikeLocalAaReserve, false);
        AirOperations::Configure(wave, true, 2);
        // Owner 2026-12-04: a T1 raid drops its moves for an immediate attack only on a 3x2 / 2x3 wind or
        // tidal block (SetWindGridPolicy below, first), a geothermal (2) or a fusion (1). Every other
        // target (AFUS, converters, factories ...) waits for the chain's priority list (ConfigureChain).
        {
            const array<string> geos = Geothermals(), fusions = Fusions();
            for (uint i = 0; i < geos.length(); ++i) {
                CCircuitDef@ d = ai.GetCircuitDef(geos[i]);
                if (d !is null) wave.AllowImmediateDef(d, 2.0f);
            }
            for (uint i = 0; i < fusions.length(); ++i) {
                CCircuitDef@ d = ai.GetCircuitDef(fusions[i]);
                if (d !is null) wave.AllowImmediateDef(d, 1.0f);
            }
        }
        wave.SetAttackHandoffPolicy(Global::RoleSettings::Air::StrikeEarlyAttack, Global::RoleSettings::Air::T1ImmediatePriority,
            Global::RoleSettings::Air::StrikeImmediateRadius);
        wave.SetImmediateKillGate(true);
        AirOperations::ExcludeFailed(wave); // aims of recent operations that released no bomb
        // T1 raids only (owner 2026-11-02): T2 waves never treat wind grids as override targets.
        wave.SetWindGridPolicy(Global::RoleSettings::Air::WindGridMinimum, Global::RoleSettings::Air::WindGridDepth,
            Global::RoleSettings::Air::WindGridLink, Global::RoleSettings::Air::WindGridPriority);
        // Owner 2026-12-02: 3 long x 2 deep blocks of winds or tidal generators are the override.
        wave.SetWindGridLength(Global::RoleSettings::Air::WindGridLength);
        {
            const array<string> sides = {"armada", "cortex", "legion"};
            for (uint i = 0; i < sides.length(); ++i) wave.AddWindGridDef(ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(sides[i])));
        }
        if (Global::RoleSettings::Air::T1StrikeChain) ConfigureChain(wave);
        if (!wave.PickOperationTarget(Global::Map::StartPos, 0.0f)) {
            wave.Abort(); @wave = null; return;
        }
        wave.SetPlan(Task::WaveMode::STRIKE, wave.GetAim(), Global::RoleSettings::Air::WaveFormDistance,
            Global::RoleSettings::Air::StrikeLaneSpacing, Global::RoleSettings::Air::WaveOverrun,
            Global::RoleSettings::Air::WaveFormTimeoutSeconds * SECOND, 0, Task::WAVE_SMART_BEARING, 1);
        array<IUnitTask@> tasks;
        for (uint i = 0; i < ids.length() && (!OpeningPending() || int(cohort.getSize()) < minimum); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(ids[i]));
            if (u is null) continue;
            if (aiMilitaryMgr.TransferUnit(u, wave)) { cohort.set(ids[i], true); held.delete(ids[i]); }
        }
        if (cohort.isEmpty()) { wave.Abort(); @wave = null; return; }
        if (OpeningPending()) {
            if (int(cohort.getSize()) != minimum) Invariants::Violation("INV-122", "T1 opening", "opening raid did not transfer its drawn cohort");
            aiTerrainMgr.SetLayoutInt("air.t1.openingDone", 1);
        }
        // owner 2026-12-16: built fighters only, the escort share; fresh ones stay home
        const int escorts = AirOperations::AttachFighters(wave, true, AirWaves::FightersFor(int(cohort.getSize())), true);
        AirOperations::TrackBombers(wave, cohort); lastLaunch = ai.frame;
        GenericHelpers::LogUtil("[AIR][Raid] launched bombers=" + cohort.getSize() + " escorts=" + escorts + " target=" + wave.GetStrikeTargetId(), 1);
    }
    void Removed(int id) { held.delete("" + id); joining.delete("" + id); }
    void Reset()
    {
        array<string>@ ids = held.getKeys();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(ids[i]));
            if (u !is null) {
                u.SetFireState(u.circuitDef.GetFireState()); u.SetIdleMode(1);
                if (u.task !is null) u.task.Abort();
            }
        }
        if (wave !is null && !wave.IsDead()) wave.Abort();
        @wave = null; held.deleteAll(); joining.deleteAll(); cohort.deleteAll(); lastTry = -100000; lastLaunch = -100000;
    }
}
