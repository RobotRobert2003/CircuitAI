// TECH's build rules as one ordered table (D-067).
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/units/unitdef_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../manager/builder.as"
#include "../../manager/factory.as"
#include "../../systems/construction/silo_antinukes.as"
#include "../../systems/construction/tech_defence_crew.as"
#include "../../systems/construction/tech_converter_assist.as"
#include "../../systems/construction/layout.as"
#include "../../systems/construction/eco_planner.as"
#include "../../systems/combat/spam.as"
#include "tech_forward.as"
#include "tech_factories.as"
#include "tech_harbour.as"
#include "tech_weapons.as"
#include "tech_fortifications.as"
#include "tech_flank.as"
#include "tech_island_hover.as"
#include "../../systems/world/lanes.as"
#include "../../systems/construction/frontline_engineering.as"

/******************************************************************************

TECH RULES (D-067)

Every decision TECH's experimental build system makes for a builder is one
row of the table below, evaluated top to bottom for the asking builder. A
row is: a key, who it applies to, a list of named predicates over a context
read once per ask, and an act that returns a task. The first row whose
predicates hold and whose act returns a task wins; the choice is logged.

Why a table: a rule that lives inside one rung's `if` is invisible to the
next rung, and that is how "no T1 lab once the advanced lab is under way"
was lost when the lab logic moved (D-066 follow-up 16). A predicate has one
name and one definition, referenced by every row it applies to; the order
of rows is the sequencing policy and nothing else is.

The T1 bot lab, as an example of the reasoning the table has to carry
(researched in doc/tech-eco-meta.md and the knowledge base's
70-strategy/75-team-roles.md, 50-economy/52-scaling-curves.md):

  lab.t1.opening   at game start, a throwaway at the commander, to be
                   reclaimed the moment the advanced lab begins
  lab.t1.recover   no lab of any tier standing and nobody free to build the
                   advanced lab (D-102b): the commander rebuilds one to get
                   builders
  fwd.t1           D-109: the spam labs go forward (the spam cluster), built
                   by the released T1 land constructors, one per +100 metal
  never            for a T1 front - TECH does not fight T1 lane battles -
                   and never a second T1 lab early ("one factory with
                   turrets beats two without", the official economy guide)

Placement is not decided here. An act names a def and asks Layout
(the turret box, a factory slot, an exact spot, a packed anchor).

******************************************************************************/
namespace TechRules {

    const int COMMANDER = 1;
    const int CON_T1 = 2;
    const int CON_T2 = 4;
    const int TURRET = 8;
    const int SEA_CON = 16;        // D-121: construction ships and subs (the harbour's; no land rule reaches them)
    const int MOBILE = COMMANDER | CON_T1 | CON_T2;
    const int CONSTRUCTORS = CON_T1 | CON_T2;
    const int ANY = MOBILE | TURRET;

    // ---------------------------------------------------------------- context

    class Ctx {
        CCircuitUnit@ u;
        const CCircuitDef@ d;
        int who;
        float mi;                   // 10-second minimum metal income
        float ei;                   // 10-second minimum energy income
        EcoPlanner::State@ eco;     // banks, counts, build power, options (read once)
        bool openingDone;
        bool intoT2;                // the advanced lab is ordered, framed or standing
        int t1Labs;                 // standing
        int t2Labs;
        int constructors;           // mobile constructors alive, commander excluded
        bool spamGate;              // the spam economy thresholds are met
        // derived economy flags, the same definitions the planner uses
        float energyTarget;
        bool draining;
        bool floatingE;
        bool floatingM;
        float surplus;
        bool fusionEra;
        // D-075: build-power scaling (the owner's rule)
        float mPull;                // metal demand this frame
        bool aheadM;                // the metal bank full or rising (TechBuild::MetalAhead) with a bank of PowerTurretBankFactor turrets
        CCircuitUnit@ building;     // the nearest structure of ours under construction within ChainAssistRadius, or null
    }

    Ctx@ Build(CCircuitUnit@ u)
    {
        if (AiPerfEnabled) AiPerfBegin(1);
        Ctx@ result = BuildMeasured(u);
        if (AiPerfEnabled) AiPerfEnd(1);
        return result;
    }

    Ctx@ BuildMeasured(CCircuitUnit@ u)
    {
        Ctx@ c = Ctx();
        @c.u = u;
        @c.d = u.circuitDef;
        if (!c.d.IsMobile()) c.who = TURRET;
        else if (SeaConstructor::IsT1(c.d) || SeaConstructor::IsT2(c.d) || TechHarbour::IsHoverConstructor(c.d)) c.who = SEA_CON;   // D-121
        else if (UnitHelpers::IsCommander(c.d)) c.who = COMMANDER;
        else c.who = (UnitHelpers::GetConstructorTier(c.d) >= 2) ? CON_T2 : CON_T1;
        c.mi = Economy::GetMinMetalIncomeLast10s();
        c.ei = Economy::GetMinEnergyIncomeLast10s();
        // D-289: no turret row reads the planner state, the counts or the
        // building/ahead flags; skip EcoPlanner::Read and the aheadM scan for
        // turrets (one O(N) read and one FindUnfinishedNear per turret ask). The
        // trace reads only mi, ei and the energy target.
        if (c.who == TURRET) {
            @c.eco = null;
            c.openingDone = RoleTech::Opening::complete;
            c.intoT2 = TechBuild::IntoT2();   // the trace's T1/T2 tag
            c.energyTarget = EcoPlanner::TargetEnergy(c.mi);
            @c.building = null;
            return c;
        }
        @c.eco = EcoPlanner::Read(u, c.mi, c.ei);
        c.openingDone = RoleTech::Opening::complete;
        c.intoT2 = TechBuild::IntoT2();
        c.t1Labs = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1BotLabs());
        c.t2Labs = TechFlank::NormalLabCount();
        // Read already by EcoPlanner above; only read-only getters intervened.
        c.constructors = c.eco.t1Cons + c.eco.t2Cons;
        c.spamGate = Global::Spam::Enabled && c.mi >= Global::Spam::MinMetalIncome && c.ei >= Global::Spam::MinEnergyIncome;
        const EcoPlanner::State@ s = c.eco;
        c.energyTarget = EcoPlanner::TargetEnergy(s.mIncome);
        c.draining = (s.eStor > 0.0f) && (s.eCur < Global::RoleSettings::Tech::EcoEnergyLowPercent * s.eStor) && (s.ePull > s.eIncome);
        c.floatingE = (s.eStor > 0.0f) && (s.eCur >= Global::RoleSettings::Tech::EcoConvertEnergyPercent * s.eStor);
        c.floatingM = aiEconomyMgr.isMetalFull
            || ((s.mStor > 0.0f) && (s.mCur >= Global::RoleSettings::Tech::EcoFloatMetalPercent * s.mStor) && (s.mIncome >= 5.0f));
        c.surplus = s.eIncome - s.ePull;
        c.fusionEra = (s.t2Cons > 0) && (s.eIncome >= Global::RoleSettings::Tech::EcoFusionEnergyIncome);
        c.mPull = aiEconomyMgr.metal.pull;
        {
            CCircuitDef@ nano = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Global::AISettings::Side));
            const float bank = (nano is null) ? 1.0e9f : nano.costM * Global::RoleSettings::Tech::PowerTurretBankFactor;
            c.aheadM = TechBuild::MetalAhead() && (s.mCur >= bank);   // read from the bank, not the pull (D-075 played)
        }
        @c.building = null;
        if (c.aheadM) {
            CCircuitUnit@ f = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ChainAssistRadius, null);
            if (f !is null && f.circuitDef !is null && !f.circuitDef.IsMobile()) @c.building = f;
        }
        return c;
    }

    // ---------------------------------------------------------------- predicates (named once)

    funcdef bool When(Ctx@ c);

    // Read live, not from the context: the opening act itself marks the
    // opening complete when no spot is left, and the lab row is next in the
    // same pass (played: the first lab was traced as lab.t1.recover).
    bool OpeningDone(Ctx@ c)      { return RoleTech::Opening::complete; }
    bool OpeningPending(Ctx@ c)   { return !RoleTech::Opening::complete; }
    bool IntoT2(Ctx@ c)           { return c.intoT2; }
    bool NotIntoT2(Ctx@ c)        { return !c.intoT2; }
    bool NoT1Lab(Ctx@ c)          { return c.t1Labs == 0 && aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), ai.GetCircuitDef(UnitHelpers::GetT1BotLabForSide(Global::AISettings::Side))) == 0; }
    bool NoLabAtAll(Ctx@ c)       { return c.t1Labs == 0 && c.t2Labs == 0 && !c.intoT2; }
    bool NoConstructors(Ctx@ c)   { return c.constructors == 0; }
    bool RecoverT1Lab(Ctx@ c)     { return TechBuild::RecoverT1Lab(); }   // D-102b

    bool EcoOnline(Ctx@ c)        { return TechBuild::EcoOnline(); }   // D-102

    bool NotMetalFull(Ctx@ c)     { return !TechBuild::MetalFullLong() || EcoPlanner::ConvertPastMetalFull(); }   // D-105: converters make metal; a full bank wastes it
    bool DearFrameUp(Ctx@ c)      { return aiBuilderMgr.CountUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::EcoBuildPowerRadius, Global::RoleSettings::Tech::ChainParallelCostM, null) > 0
                                           || (Layout::ForwardDemandOpen() && Layout::ForwardDearFrames() > 0); }   // D-105; owner 2026-10-20: the forward cluster's too
    bool TurretRoom(Ctx@ c)       { return !Layout::TurretsCapped() && Layout::CanPlaceTurret(); }   // D-105
    bool MetalFloodedLong(Ctx@ c) { return TechBuild::MetalFullLong(); }   // D-105
   // D-102: the advanced lab again once the economy is online
    bool NoAfusYetOrAgain(Ctx@ c) { return !TechBuild::IntoAfus() || (c.t2Labs == 0 && TechBuild::EcoOnline()); }   // D-078, D-102

    bool ChainActive(Ctx@ c)      { return TechChain::Active(); }
    bool ChainInactive(Ctx@ c)    { return !TechChain::Active(); }
    // D-105 (played: income +300 to +600 with the bank full and one spam lab):
    // the spam labs scale with income, ExpSpamLabs at the online income, one more
    // per SpamLabMetalStep above it, up to SpamLabsMax
    int SpamLabsFor(float mi)
    {
        int n = Global::RoleSettings::Tech::ExpSpamLabs;
        if (mi > Global::RoleSettings::Tech::LabEcoOnlineMetalIncome)
            n += int((mi - Global::RoleSettings::Tech::LabEcoOnlineMetalIncome) / Global::RoleSettings::Tech::SpamLabMetalStep);
        return (n > Global::RoleSettings::Tech::SpamLabsMax) ? Global::RoleSettings::Tech::SpamLabsMax : n;
    }
    bool SpamLabsWanted(Ctx@ c)   { return c.t1Labs < SpamLabsFor(c.mi) && aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), null) == 0; }
    bool MetalBottleneck(Ctx@ c)  { return c.mi < Global::RoleSettings::Tech::EcoMexExpandUntilIncome; }
    bool Draining(Ctx@ c)         { return c.draining; }

    bool EnergyShort(Ctx@ c)      { return c.energyTarget > c.ei && !c.floatingE; }

    bool EnergyIdle(Ctx@ c)       { return !c.eco.energyBuilding; }
    bool EnergyBusy(Ctx@ c)       { return c.eco.energyBuilding; }
    bool EnergyAssistable(Ctx@ c) { return c.eco.energyAssistable; }
    bool NotStalling(Ctx@ c)      { return !aiEconomyMgr.isEnergyStalling; }
    bool T2LabRetiring(Ctx@ c)    { return Factory::primaryT2BotLab !is null && Lifecycle::IsRetiring(Factory::primaryT2BotLab); }   // D-078
   // D-078: no advanced lab is ordered once the advanced fusion is under way
    bool NoDearOrderPending(Ctx@ c) { return !TechChain::DearOrderPending(); }   // D-084
    bool EnergyFloatsBank(Ctx@ c) { return TechChain::EnergyFloats(); }   // D-079: the bank-based float, the chain's definition
    bool EnergyReclaimable(Ctx@ c){ const EcoPlanner::State@ s = c.eco; return TechBuild::ReactorStands() && (s.winds + s.solars + s.advSolars) > 0; }   // D-077; D-101: a finished reactor, not a frame
    bool MetalAhead(Ctx@ c)       { return c.aheadM; }                 // D-075: income above spending, the bank rising
    bool StructureBuilding(Ctx@ c){ return c.building !is null; }      // D-075: a structure of ours is under construction
    bool ConverterSurplus(Ctx@ c) { return c.floatingE || c.surplus >= 2.0f * Global::RoleSettings::Tech::EcoConverterUse; }
    // Energy income past EcoEnergyRatioHigh times the metal income and metal not
    // floating: the energy is worth more as metal (played: ten solars, no converter)
    bool EnergyOutscalesMetal(Ctx@ c) { return c.mi > 0.0f && c.ei >= Global::RoleSettings::Tech::EcoEnergyRatioHigh * c.mi && !c.floatingM; }
    bool ConverterWanted(Ctx@ c)  { return ConverterSurplus(c) || EnergyOutscalesMetal(c); }
    bool MetalFloating(Ctx@ c)    { return c.floatingM; }
    bool EnergyAhead(Ctx@ c)      { return c.ei < 2.0f * c.energyTarget; }
    bool EnergyForMe(Ctx@ c)      { return c.eco.builderIsT2 || !c.fusionEra; }   // in the fusion era T1 builders leave energy to T2
    bool FirstTurretStands(Ctx@ c){ return aiBuilderMgr.GetStaticBuildPowerNear(Layout::BaseCentre(), Global::RoleSettings::Tech::EcoBuildPowerRadius) > 0.0f; }

    bool BaseFactoryToGo(Ctx@ c)  { return TechFactories::BaseLandFactory() !is null; }   // D-114
    bool SpamLabToGo(Ctx@ c)      { return Spam::RetiredPump() !is null; }             // owner, 2026-10-25
    bool FrontClusterOpen(Ctx@ c) { return TechFactories::OpenAbove(2) || TechFactories::RefillWanted(1, 3); }   // D-114
    bool LandCon(Ctx@ c)          { return TechForward::IsLand(c.u); }        // D-109: a bot, not an air constructor
    bool T1LandReleased(Ctx@ c)   { return TechForward::T1Released(); }       // D-109
    bool T2LandReleased(Ctx@ c)   { return TechForward::T2Released(); }       // D-109

    // ---------------------------------------------------------------- acts

    funcdef IUnitTask@ Act(Ctx@ c);

    IUnitTask@ ByKey(Ctx@ c, const string &in key) { return EcoPlanner::Enqueue(key, c.u); }

    // D-289: the turret ladder, steps 1-2, 3 and 4 (RoleTech::Tech_TurretWork)
    IUnitTask@ DoTurretAssist(Ctx@ c)
    {
        IUnitTask@ t = RoleTech::Tech_TurretAssist(c.u);
        if (t !is null) RoleTech::Tech_TurretWaited(c.u, false);
        return t;
    }
    IUnitTask@ DoTurretAny(Ctx@ c)
    {
        IUnitTask@ t = RoleTech::Tech_TurretAnyFrame(c.u, false);
        if (t !is null) RoleTech::Tech_TurretWaited(c.u, false);
        return t;
    }
    IUnitTask@ DoTurretWait(Ctx@ c)
    {
        RoleTech::Tech_TurretWaited(c.u, true);   // INV-200
        // D-229: the nuke opening re-asks its turrets every 2 s (its projects start often)
        return TechBuild::Wait((TechChain::NukeRush() ? 2 : 5) * SECOND);
    }
    IUnitTask@ DoWaitShort(Ctx@ c)      { return TechBuild::Wait(5 * SECOND); }
    IUnitTask@ DoAirDedicated(Ctx@ c)   { return TechBuild::AirDedicated(c.u); }   // D-107
    IUnitTask@ DoAirDefend(Ctx@ c)                                                  // D-123
    {
        IUnitTask@ t = TechWeapons::Work(c.u);   // D-126: a weapon cluster's slot before the old defence ring
        return (t !is null) ? t : TechBuild::AirDefence(c.u);
    }
    IUnitTask@ DoWeaponsSuper(Ctx@ c)   { return TechWeapons::SuperTask(c.u); }    // D-126
    IUnitTask@ DoWeaponsCluster(Ctx@ c) { return TechWeapons::Work(c.u); }         // D-126
    IUnitTask@ DoFlankFactory(Ctx@ c) { return TechFlank::Work(c.u); }
    IUnitTask@ DoAirFlexible(Ctx@ c)    { return TechBuild::AirFlexible(c.u); }    // D-107
    IUnitTask@ DoBaseFactoryReclaim(Ctx@ c) { return TechFactories::ReclaimBaseFactory(c.u); }   // D-114
    IUnitTask@ DoSpamLabReclaim(Ctx@ c)     { return TechFactories::ReclaimSpamLab(c.u); }       // owner, 2026-10-25
    IUnitTask@ DoFrontCluster(Ctx@ c)       { return TechFactories::OpenWork(c.u); }            // D-114
    IUnitTask@ DoIslandHover(Ctx@ c)                                                // owner 2026-12-08
    {
        if (TechBuild::IsDedicatedAirCon(c.u) || TechGrowth::Dedicated(c.u)) return null;
        return TechIslandHover::Work(c.u);
    }
    IUnitTask@ DoHarbourSea(Ctx@ c)     { return TechHarbour::SeaTask(c.u); }       // D-121
    IUnitTask@ DoHarbourYard(Ctx@ c)    { return TechHarbour::LandTask(c.u); }      // D-121
    IUnitTask@ DoHarbourFloat(Ctx@ c)   { return TechHarbour::CommanderFloat(c.u); } // D-121
    IUnitTask@ DoTurretSpam(Ctx@ c)     { return TechFactories::TurretFocus(c.u); }    // D-109, D-114: every front cluster's turrets
    IUnitTask@ DoFerryCargo(Ctx@ c)                                                 // D-110
    {
        if (!Team::Ferry::IsGift(c.u.id)) return null;
        return Team::Ferry::GiftTask(c.u);
    }
    IUnitTask@ DoLandRecall(Ctx@ c)     { return TechForward::Recall(c.u); }       // D-109
    IUnitTask@ DoDefendMexes(Ctx@ c)    { return TechForward::DefendMexes(c.u); }  // D-109
    IUnitTask@ DoEngineering(Ctx@ c) { return FrontlineEngineering::Work(c.u); }
    IUnitTask@ DoForwardT1(Ctx@ c)      { return TechForward::ForwardT1(c.u, c.mi); }   // D-109
    bool NeedsProjectPower(Ctx@ c) {
        const EcoPlanner::State@ s = c.eco;
        if (s is null || c.draining || aiEconomyMgr.isEnergyStalling) return false;
        // Reuse the context's existing project snapshot. Without metal pressure
        // there is no extra project allowance and no additional spatial scan.
        const float ceiling = s.mIncome * Global::RoleSettings::Tech::PowerBuildPowerPerMetal;
        if (!TechEconomyMath::CapacityNeeded(ceiling, s.buildPowerNear, s.arrivingBuildPower, false)) return false;
        const CCircuitDef@ project = c.building is null ? null : c.building.circuitDef;
        const float target = TechEconomyMath::CapacityTarget(s.mIncome,
            Global::RoleSettings::Tech::EcoBuildPowerPerMetal,
            Global::RoleSettings::Tech::PowerBuildPowerPerMetal, s.eIncome, s.eCur,
            Global::RoleSettings::Tech::PowerCapacityBankSeconds,
            project is null ? 0.0f : project.GetBuildTime(), project is null ? 0.0f : project.costE);
        return TechEconomyMath::CapacityNeeded(target, s.buildPowerNear, s.arrivingBuildPower, false);
    }
    IUnitTask@ DoT1Turret(Ctx@ c) {
        return NeedsProjectPower(c) ? Layout::NanoTask(c.u, Task::Priority::HIGH) : null;
    }
    bool ForwardTurretsShort(Ctx@ c)    { return Layout::ForwardTurretsShort(); }   // owner 2026-10-20
    IUnitTask@ DoForwardTurrets(Ctx@ c) { return Layout::ForwardNanoTask(c.u); }   // owner 2026-10-20
    // D-105, D-289: a turret with nothing high-priority in reach assists the
    // nearest producing factory in reach (the fallback, no longer only a metal sink)
    IUnitTask@ DoTurretFactory(Ctx@ c)
    {
        IUnitTask@ t = RoleTech::Tech_TurretFactoryAssist(c.u, false);
        if (t !is null) RoleTech::Tech_TurretWaited(c.u, false);
        return t;
    }
    IUnitTask@ DoWait(Ctx@ c)           { return TechBuild::Wait(3 * SECOND); }
    IUnitTask@ DoGantrySupport(Ctx@ c) { return TechGantry::SupportWork(c.u); }
    bool GantryScaleDue(Ctx@ c)        { return TechGantryScale::Due() || TechGantryScale::PrebuildDue(); }   // D-288: O(1), set at 1 Hz
    IUnitTask@ DoGantryNanos(Ctx@ c)   { return TechGantry::NanoFirstWork(c.u); }   // GantryNanoFirst (owner, 2026-10-26)
    IUnitTask@ DoGantryScale(Ctx@ c)   { return TechGantryScale::Work(c.u); }    // D-288
    IUnitTask@ DoKeepCurrent(Ctx@ c)    { return TechBuild::KeepCurrent(c.u); }
    IUnitTask@ DoEconomySupport(Ctx@ c) { return Layout::EconomySupport(c.u); }
    IUnitTask@ DoAirReactor(Ctx@ c) {
        if (!UnitHelpers::IsAirConstructor(c.u.circuitDef)) return null;
        // Do not preempt dedicated conversion or power.t1 with another AFUS
        // repair when energy already floats. Later rules retain AFUS assistance
        // if no useful balancing task exists; keep.current still owns live builds.
        // Fixed scalar admission, no new scan/cache or command cadence.
        if (!TechEconomyMath::ReactorAssistFirst(TechChain::EnergyBankFloats(),
            aiEconomyMgr.isEnergyStalling)) return null;
        return TechBuild::AssistAfus(c.u);
    }
    IUnitTask@ DoRecovery(Ctx@ c)       { return TechBuild::RecoverEconomy(c.u); }
    IUnitTask@ DoAirConvertAssist(Ctx@ c) { return TechConverterAssist::Work(c.u); }
    IUnitTask@ DoEcoFlak(Ctx@ c)        { return EcoFlak::Work(c.u); }
    // Owner 2026-11-24 (Baryon Tar Lake): the AFUS and converter seats never leave for Pinpointers or
    // antinukes, and while the defence crew lives it alone builds them (one T2 constructor each job)
    bool DefenceWorkBarred(CCircuitUnit@ u)
    {
        if ((TechGrowth::Dedicated(u) || TechBuild::IsDedicatedAirCon(u)) && !TechGrowth::AntiNukeOwed()) return true;
        if (!Global::RoleSettings::Tech::DefenceWorkCrewOnly || TechDefenceCrew::crewId < 0 || TechDefenceCrew::Owns(u.id)) return false;
        return ai.GetTeamUnit(TechDefenceCrew::crewId) !is null;
    }
    IUnitTask@ DoAntiNuke(Ctx@ c) { return DefenceWorkBarred(c.u) ? null : FirstAntiNuke(c.u, c.mi, c.ei, false); }
    // The first antinuke for constructor u: assist its frame, else order it. anyDistance (the defence crew,
    // owner 2026-11-23) skips the first-minute AntiNukeOrderRadius gate.
    IUnitTask@ FirstAntiNuke(CCircuitUnit@ u, float mi, float ei, bool anyDistance)
    {
        // Its unfinished frame takes every free T2 constructor that can reach
        // it, ahead of new growth: the bigger build-power share wins the metal
        // or energy it stalls on, so the interceptor is stocked by fourteen.
        CCircuitUnit@ frame = Layout::AntiNukeFrame();
        if (frame !is null) {
            if (!aiTerrainMgr.CanReachAt(u, frame.GetPos(ai.frame), u.circuitDef.GetBuildDistance())) return null;
            return RoleTech::Tech_TurretRepair(frame, false, Task::Priority::HIGH);
        }
        if (ai.frame < Global::RoleSettings::Tech::AntiNukeAfterSeconds * SECOND
            || mi < Global::RoleSettings::Tech::FirstAntiNukeMetalIncome
            || ei < Global::RoleSettings::Tech::FirstAntiNukeEnergyIncome) return null;
        CCircuitDef@ d = ai.GetCircuitDef(UnitHelpers::GetAntiNukeNameForSide(Global::AISettings::Side));
        if (d is null || !u.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame)
            || EconomyHelpers::GetAntiNukeCount() > 0
            || aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::DEFENCE), d) > 0) return null;
        const int slot = Layout::ReserveAntiNuke();
        if (slot < 0 || aiTerrainMgr.GetReservationState(slot) != 0) return null;
        const AIFloat3 p = aiTerrainMgr.GetReservationPos(slot);
        if (!aiTerrainMgr.CanReachAt(u, p, u.circuitDef.GetBuildDistance())) return null;
        // A far constructor walks for a minute: for the first minute only one
        // within AntiNukeOrderRadius of the pad takes the order.
        const float near = Global::RoleSettings::Tech::AntiNukeOrderRadius;
        if (!anyDistance && ai.frame < (Global::RoleSettings::Tech::AntiNukeAfterSeconds + 60) * SECOND
            && MapHelpers::SqDist(u.GetPos(ai.frame), p) > near * near) return null;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH,
            d, p, 0.0f, true, 300 * SECOND));
        if (t !is null && !AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); return null; }
        if (t !is null) GenericHelpers::LogUtil("[TECH][AntiNuke] ordered income=" + mi + "/" + ei + " slot=" + slot, 1);
        return t;
    }
    // Owner 2026-11-15: after the first antinuke, one more per scouted enemy silo at the base periphery.
    IUnitTask@ DoAntiNukeExtra(Ctx@ c)
    {
        if (DefenceWorkBarred(c.u)) return null;
        return SiloAntiNukes::PeripheryWork(c.u, c.mi, c.ei, Global::RoleSettings::Tech::FirstAntiNukeMetalIncome,
            Global::RoleSettings::Tech::FirstAntiNukeEnergyIncome, Global::SiloAntiNukes::TechPeripheryMaxRadius,
            Global::SiloAntiNukes::TechCoreRadius);
    }
    IUnitTask@ DoCompactSupport(Ctx@ c) { return c.draining ? null : CompactEco::SupportTask(c.u); }
    IUnitTask@ DoLocalGeo(Ctx@ c) {
        // Keep the committed silo/first-stockpile budget intact. Geothermal
        // remains available before the silo phase and after the first missile.
        if (TechChain::nukeLabReleased || TechChain::nukeFundingSilo >= 0) {
            if (TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0) return null;
        }
        return LocalGeothermal::Work(c.u);
    }
    IUnitTask@ DoChain(Ctx@ c)
    {
        IUnitTask@ t = TechChain::Next(c.u);
        // A rush placement waiting on its turret frames must not fall through
        // to an economy row that starts the same fusion at an unsupported site.
        return (t is null && TechChain::NukeRush()) ? TechBuild::Wait(SECOND) : t;
    }
    IUnitTask@ DoOpening(Ctx@ c)        { return RoleTech::Opening::MakeTask(c.u); }
    IUnitTask@ DoReclaimT1Lab(Ctx@ c)
    {
        return TechBuild::ReclaimT1Lab(c.u, (c.who == COMMANDER) ? Global::RoleSettings::Tech::ExpCommanderHomeRadius
                                                                  : Global::RoleSettings::Tech::ExpAssistRadius);
    }
    IUnitTask@ DoStartFactory(Ctx@ c)   { return TechBuild::StartFactory(c.u); }

    IUnitTask@ DoExpandMex(Ctx@ c)      { return TechBuild::ExpandMex(c.u, c.mi); }
    IUnitTask@ DoEnergy(Ctx@ c)
    {
        string why;
        const string key = EcoPlanner::PickEnergy(c.eco, why, c.draining ? "energy draining" : "energy below target " + int(c.energyTarget));
        if (key.length() == 0) return null;
        IUnitTask@ redirect = RoleTech::Tech_RedirectEnergyToReactor("rule energy: " + key, c.u);
        if (redirect !is null) return redirect;
        return ByKey(c, key);
    }
    bool ReactorRelief(Ctx@ c) {
        if (TechChain::NukeRush() || !c.eco.builderIsT2 || c.eco.energyBuilding) return false;
        return !TechEconomyMath::MexesBlockReactor(true, false,
            c.eco.ePull > c.ei || c.ei < c.energyTarget, TechBuild::ReactorMetalSurplus(), c.mi,
            Global::RoleSettings::Tech::MinimumMetalIncomeForFUS, c.ei,
            Global::RoleSettings::Tech::EcoFusionEnergyIncome)
            && TechChain::MohosPending();
    }
    IUnitTask@ DoAssistEnergy(Ctx@ c)   { return ByKey(c, "assistenergy"); }
    IUnitTask@ DoT2Lab(Ctx@ c)
    {
        string why;
        if (EcoPlanner::PickT2Lab(c.eco, why).length() == 0) return null;
        return ByKey(c, "t2lab");
    }
    IUnitTask@ DoMexUpgrade(Ctx@ c)
    {
        if (Global::AISettings::Role == AiRole::TECH && !MetalEconomy::Active()) {
            if (FrontlineEngineering::members.exists(""+c.u.id)
                || c.eco.mexUpsQueued >= Global::RoleSettings::MexUpgradeMaxConcurrent) return null;
            CCircuitDef@ upgrade=ai.GetCircuitDef(UnitHelpers::GetT2MexNameForSide(Global::AISettings::Side));
            if(upgrade is null || !c.d.CanBuild(upgrade)) return null;
            // Revision-maintained extractor subset, live reach checks. Zero
            // radius permits reachable owned mexes beyond the old home circle.
            CCircuitUnit@ target=OwnedEconomy::NearestUpgradeTarget(c.u,upgrade,Global::Map::StartPos,0.f,true);
            return target is null?null:aiEconomyMgr.EnqueueMexUpgrade(c.u,target);
        }
        string why;
        if (EcoPlanner::PickMexUpgrade(c.eco, why).length() == 0) return null;
        return ByKey(c, "mexup");
    }
    IUnitTask@ DoGrowth(Ctx@ c) { return TechGrowth::Work(c.u,c.eco,c.building); }
    IUnitTask@ DoRushBootstrap(Ctx@ c) { return RushBootstrap::TravelTask(c.u); }
    IUnitTask@ DoClusterBatch(Ctx@ c) { return EconomyCluster::BatchWork(c.u); }
    IUnitTask@ DoSeatTurret(Ctx@ c) { return TechSurplusSeats::TurretWork(c.u); }        // D-489
    IUnitTask@ DoPinpointer(Ctx@ c) { return DefenceWorkBarred(c.u) ? null : TechPinpointers::Work(c.u); }               // D-492
    IUnitTask@ DoSeatConverter(Ctx@ c) { return TechSurplusSeats::ConverterWork(c.u); }  // D-489
    IUnitTask@ DoConverter(Ctx@ c)
    {
        string why;
        // when energy outscales metal a T1 converter's draw is granted even without a measured surplus
        float surplus = c.surplus;
        if (EnergyOutscalesMetal(c) && surplus < Global::RoleSettings::Tech::EcoConverterUse) surplus = Global::RoleSettings::Tech::EcoConverterUse;
        const string key = EcoPlanner::PickConverter(c.eco, surplus, why);
        if (key.length() == 0) {
            // An abstract supply gate is insufficient when the real chooser
            // cannot offer work. Release the hold for this decision only.
            if (EcoPlanner::conversionDecision !is null) EcoPlanner::conversionDecision.selectionRejected = true;
            EcoPlanner::TraceConversion(c.u, EcoPlanner::conversionDecision !is null
                && EcoPlanner::conversionDecision.placementRejected ? EcoPlanner::PLACEMENT : EcoPlanner::NO_OPTION);
            return null;
        }
        return ByKey(c, key);
    }
    // D-075, the owner's rule: metal income above spending while a structure
    // is under construction means build power is short: a construction
    // turret (the box slot nearest a lab), Layout::TurretsAllowed at a time (D-097);
    // the rest assist the turret going up. When nothing is under
    // construction the rows below order the next structure by priority.
    int powerTurretNoSlotLog = -100000;
    IUnitTask@ DoReclaimT2Lab(Ctx@ c) { return TechBuild::ReclaimT2Lab(c.u); }   // D-078
    IUnitTask@ DoEnergyReclaim(Ctx@ c) { return TechBuild::ReclaimEnergy(c.u, c.eco); }   // D-077
    IUnitTask@ DoPowerTurret(Ctx@ c)
    {
        const EcoPlanner::State@ s = c.eco;
        CCircuitDef@ nano = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Global::AISettings::Side));
        if (nano is null || !nano.IsAvailable(ai.frame)) return null;
        // before the advanced lab the rush owns the builders: only a bank that
        // has sat full for PowerAheadSeconds counts (played: a rising bank of 800
        // sent the commander to a turret at 4:00 and the advanced lab came at 7:13)
        if (!TechBuild::IntoT2() && !TechBuild::MetalFullLong()) return null;
        // D-429: full metal is pressure, not permission to grow power without
        // bound. T1, generic power and planner paths credit committed capacity.
        if (!NeedsProjectPower(c)) return null;
        const bool onNano = (c.building.circuitDef is nano);
        if (!onNano && !Layout::TurretsCapped() && c.d.CanBuild(nano)) {   // D-097: queued orders count too
            IUnitTask@ t = Layout::NanoTask(c.u, Task::Priority::HIGH);
            if (t !is null) {
                GenericHelpers::LogUtil("[TECH][Power] +" + int(s.mIncome) + " metal, " + TechBuild::MetalAheadWhy() + " (" + int(s.mCur) + " of " + int(s.mStor)
                    + ") while " + c.building.circuitDef.GetName() + " is under construction: turret by " + c.d.GetName() + " " + c.u.id, 1);
                return t;
            }
            if (ai.frame - powerTurretNoSlotLog > 30 * SECOND) {
                powerTurretNoSlotLog = ai.frame;
                GenericHelpers::LogUtil("[TECH][Power] no turret slot for " + c.d.GetName() + " (" + (s.turretSlot ? "slot yes" : "slot no") + ")", 1);
            }
        }
        if (s.nanosBuilding > 0) return ByKey(c, "assistnano");
        // D-098 (owner's rule): metal high while a structure is going up and no
        // turret may start: this builder's power goes on that structure
        if (c.building !is null && c.d.IsMobile() && EcoFlak::AssistanceAllowed(c.u, c.building))
            return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, c.building, 60 * SECOND));
        return null;
    }
    IUnitTask@ DoRefillTurret(Ctx@ c)
    {
        Layout::RefreshSpineSupport();
        CCircuitDef@ nano = Layout::nano;
        if (!Layout::HasSpine() || nano is null || !c.d.CanBuild(nano)
            || aiEconomyMgr.metal.current < nano.costM) return null;
        const int slot = aiTerrainMgr.NextRefilledSupportSlot(c.u,nano,Layout::nanoGroup,8);
        return slot < 0 ? null : Layout::NanoTask(c.u,Task::Priority::HIGH,-1,slot);
    }

    IUnitTask@ DoTurret(Ctx@ c)
    {
        string why;
        const string key = EcoPlanner::PickTurret(c.eco, c.floatingM, why);   // "nano", "assistnano" or ""
        if (key.length() == 0) return null;
        return ByKey(c, key);
    }
    IUnitTask@ DoEnergyStorage(Ctx@ c)
    {
        const EcoPlanner::State@ s = c.eco;
        const string name = UnitHelpers::GetEnergyStorageNameForSide(Global::AISettings::Side);
        const bool lulls = s.winds >= Global::RoleSettings::Tech::EcoStorageWinds && s.estors + s.estorsQueued < 1 && s.mIncome >= 4.0f;
        const bool small = s.estors + s.estorsQueued < Global::RoleSettings::Tech::EcoMaxEnergyStorages
            && s.eStor < s.eIncome * Global::RoleSettings::Tech::EcoStorageSeconds && s.mIncome >= 15.0f
            && s.mCur >= Global::RoleSettings::Tech::EcoStorageMinMetalBank;
        if (!(lulls || small) || !EcoPlanner::Buildable(name, s)) return null;
        return ByKey(c, "estor");
    }
    IUnitTask@ DoMetalStorage(Ctx@ c)
    {
        const EcoPlanner::State@ s = c.eco;
        const string name = UnitHelpers::GetMetalStorageNameForSide(Global::AISettings::Side);
        if (!(aiEconomyMgr.isMetalFull && s.mstors + s.mstorsQueued < Global::RoleSettings::Tech::EcoMaxMetalStorages && s.mIncome >= 20.0f)) return null;
        if (!EcoPlanner::Buildable(name, s)) return null;
        return ByKey(c, "mstor");
    }
    IUnitTask@ DoBestPayback(Ctx@ c)
    {
        const array<EcoPlanner::Option@>@ opts = EcoPlanner::EnergyOptions(c.eco);
        for (uint i = 0; i < opts.length(); ++i)
            if (EcoPlanner::Affordable(opts[i], c.eco)) return ByKey(c, opts[i].key);
        return null;
    }
    IUnitTask@ DoNukeAfus(Ctx@ c)       { return RoleTech::Tech_AfusSilo(c.u, c.mi, c.ei); }
    IUnitTask@ DoLegacy(Ctx@ c)
    {
        if (c.who == COMMANDER) return RoleTech::Tech_Commander_AiMakeTask(c.u, null, c.mi);
        return TechBuild::Strategic(c.u, c.mi, c.ei);
    }
    IUnitTask@ DoDefence(Ctx@ c)        { return TechBuild::Defence(c.u); }
    IUnitTask@ DoQueuedRepair(Ctx@ c)   { return TechBuild::QueuedOrder(c.u); }
    IUnitTask@ DoAssistAny(Ctx@ c)
    {
        return TechBuild::AssistAny(c.u, (c.who == COMMANDER) ? Global::RoleSettings::Tech::ExpCommanderHomeRadius
                                                               : Global::RoleSettings::Tech::ExpAssistRadius);
    }
    IUnitTask@ DoGuardFactory(Ctx@ c)   { return TechBuild::GuardFactory(c.u); }

    array<When@> W0() { array<When@> a; return a; }
    array<When@> W1(When@ a1) { array<When@> a = {a1}; return a; }
    array<When@> W2(When@ a1, When@ a2) { array<When@> a = {a1, a2}; return a; }
    array<When@> W3(When@ a1, When@ a2, When@ a3) { array<When@> a = {a1, a2, a3}; return a; }
    array<When@> W4(When@ a1, When@ a2, When@ a3, When@ a4) { array<When@> a = {a1, a2, a3, a4}; return a; }
    array<When@> W5(When@ a1, When@ a2, When@ a3, When@ a4, When@ a5) { array<When@> a = {a1, a2, a3, a4, a5}; return a; }

    // ---------------------------------------------------------------- the table

    class Rule {
        string key;
        int who;
        array<When@> when;
        Act@ act;
        string note;
        Rule(const string &in k, int w, array<When@> ws, Act@ a, const string &in n)
        {
            key = k; who = w; when = ws; @act = a; note = n;
        }
    }

    array<Rule@> table;
    Rule@ airDefendRule = Rule("air.defend", CONSTRUCTORS, W0(), @DoAirDefend, "D-123: in place of a wait");   // D-123: the trace of a wait replaced

    void Init()
    {
        if (table.length() > 0) return;
        table.insertLast(Rule("ferry.cargo",       MOBILE,       W0(), @DoFerryCargo,   "D-110/D-112/D-160: a gift belongs to the ferry before discretionary harbour or economy work"));
        table.insertLast(Rule("harbour.sea",       SEA_CON,      W0(), @DoHarbourSea,   "D-121: construction ships and subs: the advanced shipyard, floating turrets, then the sea economy"));
        table.insertLast(Rule("harbour.yard",      MOBILE,       W0(), @DoHarbourYard,  "D-121: an island TECH with its advanced fusions: the T1 shipyard offshore, once"));
        table.insertLast(Rule("turret.spam",       TURRET,       W0(), @DoTurretSpam,   "D-109: the two turrets directly behind a spam lab always work for that lab"));
        table.insertLast(Rule("turret.assist",     TURRET,       W0(), @DoTurretAssist, "D-289 steps 1-2: a reclaim in reach the D-290 gate allows, then high-priority frames in reach (nuke projects; the advanced fusion when converters starve; the chain's dear frame; the labs; the D-065 economy order)"));
        table.insertLast(Rule("turret.any",        TURRET,       W0(), @DoTurretAny,    "D-289 step 3: any structure of ours under construction in exact reach (build distance + model radius)"));
        table.insertLast(Rule("turret.factory",    TURRET,       W0(), @DoTurretFactory, "D-289 step 4 (owner): nothing high-priority in reach: guard a producing, non-spam, non-retiring factory in reach (not while energy stalls, the bank is nearly empty under a dear frame, or the nuke silo is funded)"));
        table.insertLast(Rule("turret.wait",       TURRET,       W0(), @DoTurretWait,   "5 s (2 s in the nuke opening); INV-200 watches the wait"));
        table.insertLast(Rule("land.recall",       CONSTRUCTORS, W0(), @DoLandRecall,   "D-109: a tier whose air constructors went down: its land constructors drop a forward job for the eco rows"));
        table.insertLast(Rule("weapons.super",     CONSTRUCTORS, W0(), @DoWeaponsSuper, "D-126 (owner): a super cannon framed or startable: every air constructor builds it"));
        table.insertLast(Rule("keep.current",      MOBILE,       W0(), @DoKeepCurrent,  "the construction the builder is on, when native re-asks"));
        table.insertLast(Rule("lab.island.hover",  CON_T1,       W0(), @DoIslandHover,  "owner 2026-12-08: spam is on and a front cluster spot is on an island our land constructors cannot reach: a T1 air constructor builds a hovercraft plant there (IslandHoverLabs), which repeats scout hovercraft down its spam lane"));
        table.insertLast(Rule("lab.t1.recover",    COMMANDER,    W2(@OpeningDone, @RecoverT1Lab), @DoStartFactory, "every lab lost and nobody free can build the advanced lab (no T1 constructor, no T2 constructor outside the mex upgraders): the commander rebuilds a T1 lab before any other job (D-102b)"));
        table.insertLast(Rule("rush.bootstrap", CON_T1, W0(), @DoRushBootstrap, "retain one safe support-bootstrap journey without claiming a building"));
        table.insertLast(Rule("seat.turret",       CON_T1,       W0(), @DoSeatTurret,   "D-489 (owner): metal floats past the T2 lab: one T1 constructor at base builds only construction turrets on free economy slots"));
        table.insertLast(Rule("defence.antinuke", CON_T2, W0(), @DoAntiNuke, "first antinuke from 9:00 at sustained +20 metal/+300 energy, on its reserved pad on the economy box periphery (2026-11-02); free T2 constructors assist its frame; armed by fourteen minutes; ahead of Pinpointers, the converter seat and growth (owner 2026-11-23, Smolders: the growth AFUS seat kept the only T2 constructor)"));
        table.insertLast(Rule("pinpointer",        CON_T2,       W0(), @DoPinpointer,   "D-492 (owner): the team has artillery and no Pinpointer: three on the layout"));
        table.insertLast(Rule("seat.converter",    CON_T2,       W0(), @DoSeatConverter, "D-489 (owner): energy floats: one T2 constructor at base builds only advanced energy converters, metal-full admission waived"));
        table.insertLast(Rule("eco.cluster.batch", CON_T1, W0(), @DoClusterBatch, "funded local economy cluster: up to ten distinct turret projects, nearby T1 aircraft only"));
        table.insertLast(Rule("eco.growth", CONSTRUCTORS, W0(), @DoGrowth, "T1 energy retirement: one turret, AFUS and converter worker; air takes over without aborting construction"));
        table.insertLast(Rule("defence.antinuke.extra", CON_T2, W0(), @DoAntiNukeExtra, "owner 2026-11-15: one more antinuke per scouted enemy silo beyond the first, on a base periphery pad (never off the map, still covering the core)"));
        table.insertLast(Rule("mex.upgrade", CON_T2, W0(), @DoMexUpgrade, "reachable owned mex upgrades before discretionary assistance"));
        table.insertLast(Rule("eco.support", CONSTRUCTORS, W0(), @DoEconomySupport, "build support for an admitted economy site before its reactor or converter"));
        table.insertLast(Rule("air.convert.assist", CONSTRUCTORS, W0(), @DoAirConvertAssist, "owner 2026-11-23: while energy floats, air constructors without a dedicated role help the nearest advanced converter frame (at most AirConverterAssistPerFrame each)"));
        table.insertLast(Rule("air.reactor", CONSTRUCTORS, W0(), @DoAirReactor, "idle air constructors prioritize the shared advanced fusion while energy is short; a floating bank yields to conversion and bounded build power"));
        // owner 2026-11-28: Frontline Engineering off for TECH (FrontlineEngineeringEnabled); the row stays out
        // so released T2 bots keep their AFUS/converter/antinuke/Pinpointer work
        if (Global::RoleSettings::Tech::FrontlineEngineeringEnabled)
        table.insertLast(Rule("engineering.front", MOBILE, W1(@T2LandReleased), @DoEngineering, "Released T2 bots and fast assistants reinforce the least-progressed reachable FRONT lane"));
        table.insertLast(Rule("eco.recover",       MOBILE,       W0(), @DoRecovery, "D-306: restore safe lost layout capacity before discretionary growth"));
        table.insertLast(Rule("eco.flak", CON_T2, W0(), @DoEcoFlak, "D-321: perimeter flak minimum, air response and replacement; shared cooldown and per-cluster cap"));
        table.insertLast(Rule("nuke.afus",         CON_T2,       W0(), @DoNukeAfus,     "owner 2026-10-17: a nuke rush adds a silo after each completed advanced fusion (1 + AFUS, NukeLimit), one at a time, on the regular silo gates, packed on the base layout"));
        if (Global::Map::Config.TechCompactEconomy)
            table.insertLast(Rule("eco.compact.support", CON_T1, W0(), @DoCompactSupport, "D-307: one local turret for an active compact economy bank"));
        table.insertLast(Rule("gantry.nanos", MOBILE, W0(), @DoGantryNanos, "owner 2026-10-26 (GantryNanoFirst, off unless the profile sets it): the open gantry cluster is short of its planned turrets: help its turret frame furthest along, or order the next turret"));
        table.insertLast(Rule("gantry.support", CON_T1, W0(), @DoGantrySupport, "D-281: capable constructors carry an admitted gantry turret assignment before discretionary forward work"));
        table.insertLast(Rule("fwd.turrets",       CON_T1,       W1(@ForwardTurretsShort), @DoForwardTurrets, "owner 2026-10-20: the forward cluster's economy stands with fewer than LayoutForwardTurretMinimum turrets: T1 constructors (bots and aircraft) build its next turret before helping the economy"));
        table.insertLast(Rule("air.dedicated",     CON_T2,       W0(), @DoAirDedicated, "D-107: the first two T2 air constructors: one only advanced energy converters, the other only advanced fusions, always"));
        table.insertLast(Rule("gantry.scale",      CON_T2,       W1(@GantryScaleDue), @DoGantryScale, "owner 2026-11-19: the next gantry at 400 + 150 x gantries we have (10 s minimum metal income), at most 4: opens and feeds the front T3 cluster; lab.front and gantry.support also finish it"));
        table.insertLast(Rule("flank.factory",     CONSTRUCTORS, W0(), @DoFlankFactory, "D-136: from +200 metal a separate T2 lab feeds an accessible specialist land flank"));
        table.insertLast(Rule("air.flex",          CON_T2,       W0(), @DoAirFlexible,  "D-107: the other T2 air constructors: advanced converters while energy overflows, the advanced fusion going up when the converters cannot stay on"));
        table.insertLast(Rule("defence.fortify", CONSTRUCTORS, W0(), @DoDefence, "D-152: lane walls after base build power, or T2 resource protection, within the fortification budget"));
        table.insertLast(Rule("weapons.cluster",   CONSTRUCTORS, W0(), @DoWeaponsCluster, "D-126: from +200 metal, within the weapon budget: the highest-priority weapon cluster's next slot (air defence, artillery, long range, the super cannon's escort; kill zone and coast TEMPORARILY OFF 2026-11-18: they denied land build spots)"));
        table.insertLast(Rule("fwd.t1",            CON_T1,       W2(@LandCon, @T1LandReleased), @DoForwardT1,   "D-109: more than 5 T1 air constructors: T1 land constructors build the spam cluster forward (labs, their turrets, AA, pads)"));
        table.insertLast(Rule("opening.mex",       COMMANDER,    W1(@OpeningPending), @DoOpening,      "the nearest OpeningMexCap mexes within OpeningMexRadius"));
        table.insertLast(Rule("lab.t1.reclaim",    MOBILE,       W1(@IntoT2), @DoReclaimT1Lab, "the advanced lab is under way: every builder in range reclaims the T1 lab"));
        table.insertLast(Rule("lab.t2.reclaim",     MOBILE,       W1(@T2LabRetiring), @DoReclaimT2Lab, "D-078: the advanced lab is retiring (an advanced fusion is under construction, the bank has room): every builder reclaims it, turrets in range join"));
        table.insertLast(Rule("lab.base.reclaim",   MOBILE,       W1(@BaseFactoryToGo), @DoBaseFactoryReclaim, "D-114: with 3 land factories on the map the base's land factories are retired and reclaimed; their ground goes back to the economy"));
        table.insertLast(Rule("lab.spam.reclaim",   MOBILE,       W1(@SpamLabToGo), @DoSpamLabReclaim, "owner, 2026-10-25: spam is paused and a spam lab stood idle PausedIdleRetireSeconds: builders within PausedReclaimRadius reclaim it"));
        table.insertLast(Rule("lab.front",          CONSTRUCTORS, W1(@FrontClusterOpen), @DoFrontCluster, "D-114: a front cluster's lost turret; an open T2 or T3 front factory cluster: its turrets, help on one going up, then its factory"));
        table.insertLast(Rule("energy.reclaim",     MOBILE,       W2(@EnergyReclaimable, @NotStalling), @DoEnergyReclaim, "D-077: a fusion stands and energy income without the T1 sources covers the pull by ReclaimT1EnergyMargin: reclaim solars nearest the base centre; winds wait for a completed AFUS; advanced solars at ReclaimAdvSolarMargin; an advanced fusion permits all tiers"));
        // D-105 (owner's rule): T1 constructors add build power before assisting a
        // T2 construction; the reclaim rows above stay first
        table.insertLast(Rule("power.t1",          CON_T1,       W2(@DearFrameUp, @TurretRoom), @DoT1Turret,     "D-105: a dear frame is up and the turret calculation has room: a T1 constructor adds a construction turret rather than assist"));
        table.insertLast(Rule("energy.convert.float", MOBILE,     W4(@EnergyFloatsBank, @NotStalling, @NoDearOrderPending, @NotMetalFull), @DoConverter,    "D-079: before the chain - energy floats (TechChain::EnergyFloats): a converter, whatever the chain is doing"));
        table.insertLast(Rule("power.turret",      MOBILE,       W4(@MetalAhead, @StructureBuilding, @NotStalling, @NoDearOrderPending), @DoPowerTurret, "D-075: metal income above spending while a structure is under construction: a turret, Layout::TurretsAllowed at a time (D-097), else assist the turret going up"));
        table.insertLast(Rule("energy.geo",        MOBILE,       W0(), @DoLocalGeo, "safe local geothermal before discretionary reactors"));
        table.insertLast(Rule("energy.reactor.relief", MOBILE, W1(@ReactorRelief), @DoEnergy, "D-527: reactor relief requires sustained metal surplus during mex upgrades"));
        table.insertLast(Rule("chain.next",        MOBILE,       W1(@ChainActive), @DoChain,      "the rush chain (D-070): the first unmet target - assist its frame, wait for its order, or order it"));
        table.insertLast(Rule("lab.t1.opening",    MOBILE,       W3(@OpeningDone, @NotIntoT2, @NoT1Lab), @DoStartFactory, "the throwaway first lab at the commander; a constructor uses the pair's slot"));
        table.insertLast(Rule("mex.expand",        CONSTRUCTORS, W2(@OpeningDone, @MetalBottleneck), @DoExpandMex,    "the nearest open spot within EcoMexExpandRadius while metal is the bottleneck"));
        table.insertLast(Rule("energy.draining",   MOBILE,       W2(@Draining, @EnergyIdle), @DoEnergy,       "the base is stalling: cheapest energy per E/s, a fusion in the fusion era"));
        table.insertLast(Rule("energy.assist",     MOBILE,       W3(@Draining, @EnergyBusy, @EnergyAssistable), @DoAssistEnergy, "stalling and one is going up within EcoAssistRadius: assist it"));
        table.insertLast(Rule("lab.t2",            CONSTRUCTORS, W2(@OpeningDone, @NoAfusYetOrAgain), @DoT2Lab,        "the advanced lab the moment +18 metal / 250 energy clear (PickT2Lab); again once the economy is online and none stands (D-102)"));
        table.insertLast(Rule("energy.convert",    MOBILE,       W3(@ConverterWanted, @NotStalling, @NotMetalFull), @DoConverter,    "energy floating, a surplus of twice a converter's draw, or energy income past EcoEnergyRatioHigh x metal: a converter"));
        table.insertLast(Rule("turret.refill", MOBILE, W3(@IntoT2, @NotStalling, @NoDearOrderPending), @DoRefillTurret, "restore affordable missing spine nanos before growing build power"));
        table.insertLast(Rule("turret.build",      MOBILE,       W0(), @DoTurret,       "static build power under EcoBuildPowerPerMetal x metal, or metal floating: a turret on its slot; else assist the one going up"));
        table.insertLast(Rule("energy.short",      MOBILE,       W3(@EnergyShort, @EnergyIdle, @EnergyForMe), @DoEnergy,       "below the energy target and nothing going up: cheapest energy per E/s"));
        table.insertLast(Rule("energy.assist2",    MOBILE,       W3(@EnergyShort, @EnergyBusy, @EnergyAssistable), @DoAssistEnergy, "below target and one is going up within EcoAssistRadius: assist it"));
        table.insertLast(Rule("storage.energy",    MOBILE,       W0(), @DoEnergyStorage, "one energy storage once winds carry the base, or the bank holds under EcoStorageSeconds"));
        table.insertLast(Rule("storage.metal",     MOBILE,       W0(), @DoMetalStorage, "metal storage when the bank is full"));
        table.insertLast(Rule("energy.float",      MOBILE,       W3(@MetalFloating, @EnergyAhead, @EnergyIdle), @DoBestPayback,  "metal floating with energy ahead: the best-payback source anyway"));
        table.insertLast(Rule("legacy.strategic",  MOBILE,       W1(@ChainInactive), @DoLegacy,       "the role's strategic rungs as they stand (nukes, anti-nuke, gantry, water factories, T2 constructor policy)"));
        table.insertLast(Rule("defence.base",      CONSTRUCTORS, W1(@FirstTurretStands), @DoDefence,      "one light laser and one light AA near the factories"));
        table.insertLast(Rule("order.repair",      CONSTRUCTORS, W0(), @DoQueuedRepair, "native's queued repairs of our own unfinished structures within ExpOrderRadius"));
        table.insertLast(Rule("assist.any",        MOBILE,       W0(), @DoAssistAny,    "the nearest structure under construction within the builder's assist radius"));
        table.insertLast(Rule("harbour.float",     COMMANDER,    W0(), @DoHarbourFloat, "home economy first; convert genuine surplus at the home shore"));
        table.insertLast(Rule("guard.factory",     CONSTRUCTORS, W0(), @DoGuardFactory, "guard the primary T1 lab"));
        table.insertLast(Rule("air.defend",        CONSTRUCTORS, W0(), @DoAirDefend,    "D-123 (owner): an air constructor with nothing else to do builds defences: the mex clusters' AA, then a ring round the base toward the front"));
        table.insertLast(Rule("wait",              MOBILE,       W0(), @DoWait,         "3 s, then ask again"));
        GenericHelpers::LogUtil("[Rule] table of " + table.length() + " rules loaded", 1);
    }

    // ---------------------------------------------------------------- evaluation and trace

    dictionary lastKeyByUnit;   // unit id -> last key, for the level-1 change trace
    dictionary lastIdleAsks;    // D-123: air constructor -> asks in a row while idle

    IUnitTask@ Evaluate(CCircuitUnit@ u)
    {
        if (AiPerfEnabled) AiPerfBegin(3);
        EcoPlanner::ConversionDecision@ previous = EcoPlanner::conversionDecision;
        EcoPlanner::BeginConversionDecision(u);
        IUnitTask@ result = EvaluateMeasured(u);
        EcoPlanner::EndConversionDecision(previous);
        if (AiPerfEnabled) AiPerfEnd(3);
        return result;
    }

    IUnitTask@ EvaluateMeasured(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null) return null;
        // Preserve ownership even when a caller invokes the role directly.
        // In particular D-123 must not turn a ferry wait into air defence.
        if (Team::Ferry::IsGift(u.id)) return Team::Ferry::GiftTask(u);
        Init();
        Ctx@ c = Build(u);
        {   // diagnostic (D-070 benchmarks): what the unit holds when it is asked
            IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
            const string sig = (u.task is null) ? "no task" : ((cur is null) ? "non-builder task" : ("builder task type " + int(cur.GetBuildType())
                + (cur.buildDef is null ? "" : " " + cur.buildDef.GetName())));
            const string id = "ask" + u.id;
            string last; lastKeyByUnit.get(id, last);
            if (last != sig) { lastKeyByUnit.set(id, sig); GenericHelpers::LogUtil("[Rule][ask] " + c.d.GetName() + " " + u.id + " holds " + sig, 3); }
        }
        // D-123: an air constructor asked again and again while idle is being handed
        // a job it never takes up (played: chain.next and power.turret, 60 s and
        // more idle): after AirIdleAsks such asks, defences
        // Dedicated economy workers must retry their own layout, not accumulate
        // idle asks and escape into defensive work. Two ID comparisons; no scan.
        TechGrowth::Claim(u);
        const bool dedicatedEconomy = Global::AISettings::Role == AiRole::TECH && (TechBuild::IsDedicatedAirCon(u) || TechGrowth::Dedicated(u));
        if (UnitHelpers::IsAirConstructor(c.d) && !dedicatedEconomy) {
            const string ik = "idle" + u.id;
            int64 asks = 0;
            if (!lastIdleAsks.get(ik, asks)) asks = 0;
            const bool idleNow = (u.task is null) || int(u.task.GetType()) == int(Task::Type::IDLE);
            asks = idleNow ? asks + 1 : 0;
            lastIdleAsks.set(ik, asks);
            if (asks >= Global::RoleSettings::Tech::AirIdleAsks) {
                if (AiPerfEnabled) AiPerfBeginLabel("idle-air-defense");
                IUnitTask@ dt = TechBuild::AirDefence(u);
                if (AiPerfEnabled) AiPerfEndLabel();
                if (dt !is null) { lastIdleAsks.set(ik, int64(0)); Trace(c, airDefendRule); return dt; }
            }
        }
        bool openingWorker = MetalEconomy::Active() && MetalEconomy::OpeningWorker(u);
        const bool nukeRush = TechChain::NukeRush();
        // owner 2026-11-30: a dedicated eco builder takes only its own rows (and the nuke rush's chain)
        const bool ecoExclusive = TechGrowth::Exclusive(u);
        for (uint i = 0; i < table.length(); ++i) {
            Rule@ r = table[i];
            if (dedicatedEconomy && r.key == "weapons.super") continue;
            if (ecoExclusive && !TechGrowth::SeatRow(r.key, nukeRush)) continue;
            // D-229: a first-shot investment has a fixed upgrade/build-power
            // budget. Once its silo stands this gate disappears; the shared
            // economic policy and its placement sequence are unchanged.
            if (nukeRush) {
                if (r.key == "eco.growth") continue;
                if (r.key == "eco.recover" || r.key == "eco.compact.support") continue;
                if (r.key == "defence.fortify" || r.key == "mex.upgrade" || r.key == "mex.expand"
                    || r.key == "energy.reclaim" || r.key == "lab.t2" || r.key == "defence.base"
                    || r.key == "power.t1" || r.key == "fwd.turrets" || r.key == "power.turret" || r.key == "turret.build" || r.key == "turret.refill"
                    || r.key == "weapons.super" || r.key == "weapons.cluster" || r.key == "flank.factory"
                    || r.key == "air.dedicated" || r.key == "air.flex" || r.key == "fwd.t1" || r.key == "fwd.t2.defend" || r.key == "lab.island.hover"
                    || r.key == "energy.convert.float" || r.key == "energy.float" || r.key == "storage.metal") continue;
                // D-489's surplus seats and D-492's Pinpointers came after this list (11-07):
                // until the silo stands the chain's NukeRushTurrets are the turrets, and the
                // T2 constructors and energy go to the fusion and silo
                if (r.key == "seat.turret" || r.key == "seat.converter" || r.key == "pinpointer") continue;
            }
            if (MetalEconomy::Active()) {
                // Keep lab reclaim/rebuild precedence, then protect the two
                // dedicated opening workers before discretionary investment.
                if (r.key == "power.t1") {
                    openingWorker = false;
                    IUnitTask@ dedicated = MetalEconomy::DedicatedTask(u);
                    if (dedicated !is null) return dedicated;
                    if (u.id == MetalEconomy::workers[2] && aiTerrainMgr.GetLayoutInt("metal.techTransition", 0) == 0
                        && !c.eco.t2Lab && c.eco.t2LabQueued == 0) {
                        IUnitTask@ transition = DoT2Lab(c);
                        if (transition !is null) {
                            aiTerrainMgr.SetLayoutInt("metal.techTransition", 1);
                            return transition;
                        }
                    }
                }
                if (openingWorker && r.key != "ferry.cargo" && r.key != "keep.current"
                    && r.key != "lab.t1.reclaim" && r.key != "lab.t2.reclaim" && r.key != "lab.base.reclaim") continue;
                if (r.key == "mex.expand" && c.openingDone && (c.who & MOBILE) != 0) {
                    IUnitTask@ field = MetalEconomy::EconomyTask(u);
                    if (field !is null) return field;
                }
                if (MetalEconomy::SkipTechRule(r.key)) continue;
            }
            if ((r.who & c.who) == 0) continue;
            if (AiPerfEnabled) AiPerfBeginLabel(r.key);
            bool ok = true;
            for (uint k = 0; k < r.when.length() && ok; ++k) ok = r.when[k](c);
            if (!ok) {
                if (AiPerfEnabled) AiPerfEndLabel();
                continue;
            }
            const string previousAdmissionRule = Invariants::constructionAdmissionRule;
            Invariants::constructionAdmissionRule = r.key;
            IUnitTask@ t = r.act(c);
            Invariants::constructionAdmissionRule = previousAdmissionRule;
            if (AiPerfEnabled) AiPerfEndLabel();
            if (t is null) continue;
            // D-123 (owner: an air constructor never does nothing): whichever row
            // answered with a wait (played: the rush chain's "order out", 60 s
            // idle), defences come first; the wait is dropped
            if (UnitHelpers::IsAirConstructor(c.d) && !dedicatedEconomy) {
                IBuilderTask@ bt = cast<IBuilderTask>(t);
                if (bt !is null && Task::BuildType(bt.GetBuildType()) == Task::BuildType::WAIT) {
                    if (AiPerfEnabled) AiPerfBeginLabel("wait-air-defense");
                    IUnitTask@ dt = TechBuild::AirDefence(c.u);
                    // A blocked front/layout request is not a reason to leave a
                    // mobile air builder idle while reachable home frames exist.
                    // Ferry cargo and dedicated economy ownership retain their
                    // exclusive contracts; no shared task is aborted here.
                    if (dt is null && r.key != "ferry.cargo" && r.key != "air.dedicated"
                        && r.key != "keep.current" && !nukeRush)
                        @dt = TechBuild::AssistAny(c.u, Global::RoleSettings::Tech::EcoAssistRadius);
                    if (AiPerfEnabled) AiPerfEndLabel();
                    if (dt !is null) {
                        aiBuilderMgr.AbortTask(t);
                        Trace(c, airDefendRule);
                        return dt;
                    }
                }
            }
            Trace(c, r);
            return t;
        }
        return null;
    }

    void Trace(Ctx@ c, const Rule@ r)
    {
        if (MetalEconomy::Active() && MetalEconomy::OpeningWorker(c.u)
            && (r.key == "weapons.cluster" || r.key == "weapons.super" || r.key == "defence.fortify"
                || r.key == "flank.factory" || r.key == "fwd.t1" || r.key == "lab.front"))
            Invariants::Violation("INV-113", "" + c.u.id, "dedicated metal opening worker diverted to " + r.key);
        const string id = "" + c.u.id;
        string last;
        lastKeyByUnit.get(id, last);
        const int level = (last == r.key || r.key == "keep.current" || r.key == "wait" || r.key == "turret.wait") ? 3 : 1;
        lastKeyByUnit.set(id, r.key);
        GenericHelpers::LogUtil("[Rule] " + r.key + " for " + c.d.GetName() + " " + c.u.id + " | M +" + int(c.mi) + " E " + int(c.ei)
            + "/" + int(c.energyTarget) + (c.intoT2 ? " T2" : " T1") + (c.draining ? " draining" : "") + (c.floatingE ? " E-float" : "")
            + (c.floatingM ? " M-float" : ""), level);
    }
}
