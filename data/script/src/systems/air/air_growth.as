#include "../construction/eco_planner.as"

// Shared economic choices; every task and reservation remains AIR-owned.
namespace AirGrowth {
    int lastLog = -100000;
    int lastBlockedLog = -100000;
    int lastAfusWhyLog = -100000;
    int afusGateLogged = -1;   // D-366: -1 unknown, else the last logged allowAdvancedFusion; one line per transition
    IUnitTask@ AssistReactor(CCircuitUnit@ u)
    {
        // A flying worker can cross the home disc; the target still has to be
        // inside that disc. Ground gifts retain the ordinary travel limit.
        return AirBuild::Assist(u, true, null, false, UnitHelpers::IsAirConstructor(u.circuitDef)
            ? Global::RoleSettings::Air::HomeEconomyRadius * 2.0f : 1800.0f);
    }
    // Owner 2026-11-30 (half pad): TECH's eco scaling on the pad. After the first fusion
    // (FirstFusion's timing) the second pad fusion, then one advanced fusion after
    // another, each on the pad's next bay, one reactor at a time (TECH AfusAtOnce 1):
    // the next is ordered once bank + EcoPadReactorFundSeconds of income share covers
    // it; while one rises, idle T2 constructors assist it. Converters are not ordered
    // here: they follow the reactors' energy (AirEcoLayout::PadConverterCap).
    int padLog = -100000;
    int firstLog = -100000;
    // Owner 2026-12-02 (Glitters live: no fusion by minute 22 while TECH had 6 AFUS): the
    // pad's first fusion is ordered as soon as a T2 constructor exists, ahead of the mex
    // upgrades (rule pad.fusion.first), without the old gates: every owned mex upgraded
    // (new T1 mexes kept it false) and the 8-minute preparation window of the 20-minute
    // target. Funding: bank + EcoPadFirstFusionFundSeconds of the income share covers it.
    // Ordering only; assisting the frame stays with pad.reactor after the mex upgrades.
    IUnitTask@ PadFirstFusion(CCircuitUnit@ u)
    {
        if (!Global::RoleSettings::Air::EcoPadFirstFusionEarly || u is null || u.circuitDef is null
            || !AirEcoLayout::PadActive() || AirEconomy::HasReactor() || UnitHelpers::GetConstructorTier(u.circuitDef) < 2) return null;
        CCircuitDef@ fusion = ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(Global::AISettings::Side));
        if (fusion is null || !AirBuild::Can(u, fusion) || AirBuild::Busy(fusion, Task::BuildType::ENERGY) || AirBuild::ReactorPending()) {
            if (fusion !is null && ai.frame - firstLog >= 30 * SECOND && !AirBuild::Busy(fusion, Task::BuildType::ENERGY) && !AirBuild::ReactorPending()) {
                firstLog = ai.frame;
                GenericHelpers::LogUtil("[AIR][Pad] first fusion blocked: available=" + fusion.IsAvailable(ai.frame) + " canBuild="
                    + u.circuitDef.CanBuild(fusion) + " by=" + u.circuitDef.GetName(), 1);
            }
            return null;
        }
        const float share = Global::RoleSettings::Air::EcoPadFirstFusionIncomeShare;
        const float horizon = Global::RoleSettings::Air::EcoPadFirstFusionFundSeconds;
        if (!ProductionMath::Funded(AirEconomy::bankM, AirEconomy::metal * share, 150.0f, AirBuild::Committed(false), fusion.costM, horizon)
            || !ProductionMath::Funded(AirEconomy::bankE, AirEconomy::energy * share, 500.0f, AirBuild::Committed(true), fusion.costE, horizon)) {
            if (ai.frame - firstLog >= 30 * SECOND) {
                firstLog = ai.frame;
                GenericHelpers::LogUtil("[AIR][Pad] first fusion waits for funding: bank " + int(AirEconomy::bankM) + " M " + int(AirEconomy::bankE)
                    + " E, income " + int(AirEconomy::metal) + " M " + int(AirEconomy::energy) + " E", 1);
            }
            return null;
        }
        IUnitTask@ t = AirLayout::Place(u, fusion, Task::BuildType::ENERGY, Task::Priority::HIGH, true);
        if (t !is null)
            GenericHelpers::LogUtil("[AIR][Pad] first fusion ordered early: M=" + int(AirEconomy::metal) + " E=" + int(AirEconomy::energy)
                + " bank " + int(AirEconomy::bankM) + " mexesReady=" + AirEconomy::MexesReady(), 1);
        return t;
    }
    // Owner 2026-12-16: "build another AFUS after its normal fusions step is complete if its
    // half funded in metal and metal income minima 10 seconds is sufficient to reach half the
    // particular faction's afus cost in 2 minutes". Past the pad's fusion step, with an
    // advanced fusion already framed, one more is ordered when the metal bank holds
    // EcoPadParallelAfusBankShare of its cost and the 10 s minimum metal income
    // (AirEconomy::metal) earns that share within EcoPadParallelAfusSeconds (Armada/Cortex
    // 9,700 M: bank 4,850 and 40.4 M/s; Legion 10,500 M: 5,250 and 43.75 M/s). One unframed
    // order at a time, so a full bank does not order several at once. O(P) over AIR's projects.
    IUnitTask@ ParallelAfus(CCircuitUnit@ u, CCircuitDef@ af)
    {
        const float share = Global::RoleSettings::Air::EcoPadParallelAfusBankShare;
        if (share <= 0.0f || af is null || !AirBuild::Can(u, af) || !af.IsBuildAllowed() || AirEconomy::PlantUnbanked()
            || AirBuild::UnframedReactorOrder()) return null;
        const float half = af.costM * share;
        const float seconds = AiMax(1.0f, Global::RoleSettings::Air::EcoPadParallelAfusSeconds);
        if (AirEconomy::bankM < half || AirEconomy::metal * seconds < half) return null;
        const int building = aiBuilderMgr.GetUnfinishedCount(af);
        if (af.maxThisUnit <= af.count + building) af.maxThisUnit = af.count + building + 1;
        AirBuild::parallelReactor = true;
        IUnitTask@ t = AirLayout::Place(u, af, Task::BuildType::ENERGY, Task::Priority::HIGH, true);
        AirBuild::parallelReactor = false;
        @AirBuild::parallelReactorTask = t;
        if (t !is null)
            GenericHelpers::LogUtil("[AIR][Pad] another " + af.GetName() + " beside the one under way: bank " + int(AirEconomy::bankM)
                + " M >= " + int(half) + ", 10 s min income " + int(AirEconomy::metal) + " M/s x " + int(seconds) + " s, building "
                + building + ", AFUS " + AirEconomy::CompletedAfus(), 1);
        return t;
    }
    IUnitTask@ PadReactor(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null || !AirEcoLayout::PadActive() || AirEconomy::recovery
            || UnitHelpers::GetConstructorTier(u.circuitDef) < 2) return null;
        // Without a completed reactor this rule only helps a frame under way (the order is
        // pad.fusion.first's); the old flow (FirstFusion) keeps its gates when that is off.
        if (!AirEconomy::HasReactor() && (!Global::RoleSettings::Air::EcoPadFirstFusionEarly
            || !AirBuild::ReactorPending())) return null;
        const string side = Global::AISettings::Side;
        CCircuitDef@ fusion = ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(side));
        CCircuitDef@ af = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side));
        const int fusions = AirEconomy::CompletedFusions(), afus = AirEconomy::CompletedAfus();
        // Owner 2026-12-16 (Rock Jungle AI 8): with FusionsBeforeAfus fusions standing and every
        // free fusion bay of the pad failing (AirEcoLayout::PadFusionBaysBlocked), the advanced
        // fusions come next instead of one more ordinary fusion on a bay nobody can serve.
        const bool fusionNext = afus == 0 && fusions < Global::RoleSettings::Air::EcoPadFusions
            && !(fusions >= AiMax(1, Global::RoleSettings::Air::FusionsBeforeAfus) && AirEcoLayout::PadFusionBaysBlocked());
        CCircuitDef@ d = fusionNext ? fusion : af;
        if (d is null || !AirBuild::Can(u, d)) return null;
        // One reactor at a time: help the one under way.
        CCircuitUnit@ frame = null;
        for (uint i = 0; i < 2 && frame is null; ++i) {
            CCircuitDef@ kind = i == 0 ? af : fusion;
            if (kind !is null) @frame = aiBuilderMgr.FindUnfinishedNear(Global::Map::StartPos, Global::RoleSettings::Air::HomeEconomyRadius, kind);
        }
        if (frame !is null) {
            IUnitTask@ more = fusionNext ? null : ParallelAfus(u, af);
            return more !is null ? more : AssistReactor(u);
        }
        // Played (Rock Jungle 12-16 AI 8): an unstarted pad reactor order lost its builder and
        // sat unassigned until its 180 s timeout while the crew held and the other T2
        // constructors took production support; then it was ordered again, for about 11 minutes.
        // A builder asking here takes the order up (AirBuild::ResumeReactor); an order nobody
        // takes is cancelled by AirBuild::CancelOrphanReactors.
        if (AirBuild::ReactorPending()) return AirBuild::ResumeReactor(u);
        // Played (Glitters 11-30 v1): MexesReady stayed false (new T1 mexes kept coming), so
        // the second pad fusion never came; TECH's chain has no such gate. Mex upgrades run
        // earlier in the rule order. A wanted advanced plant still goes first.
        if (AirEconomy::PlantUnbanked()) return null;
        if (!fusionNext) {
            // AIR's advanced fusion cap stands at 0 until lifted (as in MakeTask below).
            if (!d.IsBuildAllowed()) return null;
            if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        }
        const float share = Global::RoleSettings::Air::EcoPadReactorIncomeShare;
        const float horizon = Global::RoleSettings::Air::EcoPadReactorFundSeconds;
        if (!ProductionMath::Funded(AirEconomy::bankM, AirEconomy::metal * share, 150.0f, AirBuild::Committed(false), d.costM, horizon)
            || !ProductionMath::Funded(AirEconomy::bankE, AirEconomy::energy * share, 500.0f, AirBuild::Committed(true), d.costE, horizon)) {
            if (ai.frame - padLog >= 30 * SECOND) {
                padLog = ai.frame;
                GenericHelpers::LogUtil("[AIR][Pad] next " + d.GetName() + " waits for funding: bank " + int(AirEconomy::bankM)
                    + " M " + int(AirEconomy::bankE) + " E, income " + int(AirEconomy::metal) + " M " + int(AirEconomy::energy)
                    + " E, cost " + int(d.costM) + " M " + int(d.costE) + " E", 1);
            }
            return null;
        }
        IUnitTask@ t = AirLayout::Place(u, d, Task::BuildType::ENERGY, Task::Priority::HIGH, true);
        if (t !is null)
            GenericHelpers::LogUtil("[AIR][Pad] " + d.GetName() + " ordered: fusions " + fusions + " AFUS " + afus
                + " M=" + int(AirEconomy::metal) + " E=" + int(AirEconomy::energy) + " bank " + int(AirEconomy::bankM), 1);
        return t;
    }
    IUnitTask@ MakeTask(CCircuitUnit@ u)
    {
        if (!AirEconomy::TechGrowth()) return null;
        CCircuitDef@ firstLab = ai.GetCircuitDef(UnitHelpers::GetT2AirPlantForSide(Global::AISettings::Side));
        // Completed counts can change between the once-per-second snapshots.
        if (AirEconomy::t2 == 0 && AirEconomy::Planned(firstLab, Task::BuildType::FACTORY) == 0
            && AirBuild::Can(u, firstLab) && !AirBuild::Busy(firstLab, Task::BuildType::FACTORY)
            && AirEconomy::Transition(firstLab)) {
            if (AirBuild::firstLabAttemptFrame != ai.frame || AirBuild::firstLabAttemptBuilder != u.id)
                Invariants::Violation("INV-120", "AIR", "shared growth considered before eligible first-lab placement");
        }
        EcoPlanner::State@ s = EcoPlanner::Read(u, AirEconomy::metal, AirEconomy::energy, true);
        // AIR admitted its funded support request before this chooser. It must
        // not ask TECH's independent 8-BP/M rule to make a second decision.
        s.buildPowerNear = 0.0f;
        // The next reactor is an objective, even at a temporarily full bank.
        // Keep one reactor frame and focus mobile build power on it.
        CCircuitUnit@ reactor = null;
        const string side = Global::AISettings::Side;
        const array<string> reactors = {UnitHelpers::GetAdvFusionNameForSide(side), UnitHelpers::GetFusionNameForSide(side)};
        for (uint i = 0; i < reactors.length(); ++i) {
            @reactor = aiBuilderMgr.FindUnfinishedNear(Global::Map::StartPos,
                Global::RoleSettings::Air::HomeEconomyRadius, ai.GetCircuitDef(reactors[i]));
            if (reactor !is null) break;
        }
        s.energyGoal = AiMax(EcoPlanner::TargetEnergy(s.mIncome), AirEconomy::demandE * 1.3f);
        if (!AirEconomy::GrowthComplete()) s.energyGoal = AiMax(s.energyGoal, s.eIncome + 1.0f);
        // Bootstrap orders already under construction may finish. Generic
        // ENERGY queues must not lock out reactor scaling; new low-tier power
        // is excluded by the shared chooser and final AIR placement guard.
        s.energyBuilding = AirBuild::ReactorPending() || reactor !is null;
        s.energyAssistable = reactor !is null;
        s.turretSlot = false;
        // D-366 (owner): AIR scales like SUPPORT (D-359): ordinary fusions, converters
        // alongside, until the energy-income gate; the advanced fusion only after it.
        const float afusGate = Global::RoleSettings::Air::AdvancedFusionEnergyIncome;
        // Owner 2026-11-24: or FusionsBeforeAfus ordinary fusions stand (TECH-like scaling).
        const int fusionsFirst = Global::RoleSettings::Air::FusionsBeforeAfus;
        s.allowAdvancedFusion = afusGate <= 0.0f || s.eIncome >= afusGate
            || (fusionsFirst > 0 && AirEconomy::CompletedFusions() >= fusionsFirst);
        // Played (Hera / Starwatcher 11-24): the advanced fusion's cap stood at 0 for AIR
        // (maxThisUnit=0, count=0), so the chooser never offered it once the gate opened and
        // no AIR built one in 41 minutes. Open the next one, as TECH's LiftCapForRole does.
        if (s.allowAdvancedFusion && s.builderIsT2) {
            CCircuitDef@ af = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side));
            if (af !is null && af.IsBuildAllowed() && af.maxThisUnit <= af.count) {
                af.maxThisUnit = af.count + 1;
                GenericHelpers::LogUtil("[AIR][Eco] advanced fusion cap lifted to " + af.maxThisUnit, 1);
            }
        }
        if (s.builderIsT2 && (s.allowAdvancedFusion ? 1 : 0) != afusGateLogged) {
            afusGateLogged = s.allowAdvancedFusion ? 1 : 0;
            GenericHelpers::LogUtil("[AIR][Eco] advanced fusion " + (s.allowAdvancedFusion ? "allowed" : "withheld")
                + ": energy income " + int(s.eIncome) + " against gate " + int(afusGate)
                + ", fusions " + AirEconomy::CompletedFusions() + "/" + fusionsFirst, 1);
        }
        string why;
        string key = EcoPlanner::Decide(s, why);
        if (s.builderIsT2 && s.allowAdvancedFusion && key != "afus" && ai.frame - lastAfusWhyLog >= 30 * SECOND) {
            lastAfusWhyLog = ai.frame;
            CCircuitDef@ af = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side));
            if (af !is null)
                GenericHelpers::LogUtil("[AIR][Eco] advanced fusion not chosen: key=" + key + " by=" + u.circuitDef.GetName()
                    + " canBuild=" + u.circuitDef.CanBuild(af) + " available=" + af.IsAvailable(ai.frame) + " count=" + af.count
                    + " max=" + af.maxThisUnit + " since=" + af.sinceFrame + " M=" + int(s.mIncome) + " reactors=" + s.allowReactors, 1);
        }
        if (key == "afus" && !s.allowAdvancedFusion)
            Invariants::Violation("INV-241", "afus-gate", "AIR chose an advanced fusion under its energy-income gate");
        // The growth goal outranks a full bank's ordinary 'no more energy' answer,
        // after surplus conversion/build power have had their shared decisions.
        if (key.length() == 0 && s.builderIsT2 && !AirEconomy::GrowthComplete() && !s.energyBuilding)
            key = EcoPlanner::PickEnergy(s, why, "growth objective");   // ordinary fusions under the D-366 gate
        IUnitTask@ task = null;
        // Owner 2026-12-02: an advanced solar asked while the first fusion rises helps the fusion instead.
        if (key == "advsolar" && Global::RoleSettings::Air::FirstFusionHoldsAdvSolar && AirBuild::FirstFusionUnderway()) {
            @task = AirBuild::AssistFirstFusion(u);
            key = task is null ? "" : "assist.firstfusion";
        }
        if (task !is null) {}
        else if (key == "nano") @task = AirBuild::Nano(u);
        else if (key == "assistnano") @task = AirBuild::Assist(u, false, ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(side)));
        else if (key == "assistenergy") @task = AssistReactor(u);
        else if (key.length() > 0) {
            CCircuitDef@ d = EcoPlanner::DefOf(key);
            const bool big = key == "fusion" || key == "afus";
            const Task::BuildType kind = EcoPlanner::TypeOf(key);
            const bool converter = key == "t1conv" || key == "advconv";
            // D-368: converters go ConverterParallel at a time (ordered or framed); one at a
            // time left 12,000 of 16,000 energy floating at +3,800 for ten minutes while
            // twenty builders idled (played). Reactors stay one at a time.
            const bool open = converter
                ? aiBuilderMgr.GetQueuedBuildCount(int(kind), d) + aiBuilderMgr.GetUnfinishedCount(d) < AirThinHome::ConverterParallel()
                : !AirBuild::Busy(d, kind);
            // D-368: a reactor waits while the income wants a plant the bank does not yet
            // hold (production.ladder runs first and needs PlantBankFraction of the cost;
            // played: a fusion affordable on projected income took the bank every time
            // and the second plant came ten minutes late). Converters and turrets go on.
            if (big && AirEconomy::PlantUnbanked()) { why = "advanced plant wanted first, bank " + int(s.mCur) + " of " + int(AirEconomy::PlantBankWanted()); key = ""; }
            else if (AirBuild::Can(u, d) && (!big || AirEconomy::MexesReady())
                && open && (!big || !s.energyBuilding)
                && (!converter || !AirEconomy::MetalFloating()))
                @task = AirLayout::Place(u, d, kind, big ? Task::Priority::HIGH : Task::Priority::NORMAL, big);
        }
        if (task is null && reactor !is null) @task = AssistReactor(u);
        // A shared chooser answer may be temporarily unexecutable (for example
        // support already claimed by another worker). A full bank after the
        // bomber milestone must still permit funded, serial economic growth.
        if (task is null && s.builderIsT2 && AirEconomy::GrowthComplete() && AirEconomy::MexesReady()) {
            // D-366: the overflow reactor is an ordinary fusion under the gate
            CCircuitDef@ d = ai.GetCircuitDef(s.allowAdvancedFusion ? UnitHelpers::GetAdvFusionNameForSide(side) : UnitHelpers::GetFusionNameForSide(side));
            if (AirBuild::Can(u, d) && AirMath::OverflowGrowth(AirEconomy::MetalFloating(), AirEconomy::recovery,
                s.energyBuilding || AirBuild::Busy(d, Task::BuildType::ENERGY), s.mCur, s.eCur, s.mIncome, s.eIncome,
                AirBuild::Committed(false), AirBuild::Committed(true), d.costM, d.costE,
                Global::RoleSettings::Air::ProductionIncomeShare, Global::RoleSettings::Air::OverflowGrowthSeconds)) {
                @task = AirLayout::Place(u, d, Task::BuildType::ENERGY, Task::Priority::NORMAL, true);
                if (task !is null) { key = s.allowAdvancedFusion ? "afus" : "fusion"; why = "funded surplus after production share and existing commitments"; }
            }
        }
        if (task !is null) {
            if (ai.frame - lastLog >= 10 * SECOND) {
                lastLog = ai.frame;
                GenericHelpers::LogUtil("[AIR][Growth] " + key + " reason=" + why + " AFUS="
                    + AirEconomy::CompletedAfus() + " M=" + int(s.mIncome) + " E=" + int(s.eIncome), 1);
            }
            return AirBuild::Record(task, "economy.shared." + key, u);
        }
        if (s.builderIsT2 && ai.frame - lastBlockedLog >= 30 * SECOND) {
            lastBlockedLog = ai.frame;
            CCircuitDef@ selected = EcoPlanner::DefOf(key);
            GenericHelpers::LogUtil("[AIR][Growth] deferred=" + key + " by=" + u.circuitDef.GetName()
                + " reason=" + why + " energyBuilding=" + s.energyBuilding + " reactor=" + (reactor !is null)
                + " can=" + AirBuild::Can(u, selected) + " busy=" + AirBuild::Busy(selected, EcoPlanner::TypeOf(key))
                + " mexReady=" + AirEconomy::MexesReady() + " M=" + int(s.mIncome) + " bank=" + int(s.mCur), 1);
        }
        return null;
    }
}
