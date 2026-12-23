// TECH's experimental build system: the whole builder sequence (D-066).
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/units/unitdef_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../helpers/construction/guard_helpers.as"
#include "../../manager/builder.as"
#include "../../systems/team/team_economy.as"
#include "../../manager/factory.as"
#include "../../systems/construction/layout.as"
#include "../../systems/construction/eco_planner.as"
#include "../../systems/construction/reclaim_policy.as"
#include "../../systems/construction/tech_growth.as"
#include "../../systems/construction/economy_cluster.as"
#include "../../systems/construction/tech_surplus_seats.as"
#include "../../systems/construction/tech_pinpointers.as"
#include "../../systems/construction/rush_bootstrap.as"

/******************************************************************************

TECH BUILD (experimental build system, D-066)

When Global::RoleSettings::Tech::ExperimentalBuild is on, this namespace is
the only source of work for TECH's builders. Native's own chooser
(DefaultMakeTask) returns nothing for this AI instance, its start-factory and
storage jobs are silent, and its site search never spirals: a task's site is
a planned slot (the factory pair, the turret box), an exact spot (a mex, a
geo) or the free footprint nearest the anchor the script asked for
(PackNearPoint). Every other role, and TECH with the flag off, runs the
stock ladder and the stock placement untouched.

MakeTask never returns null: a builder with nothing to build assists,
guards the factory or waits, and is asked again.

The sequence, per asking builder:

  turret        reclaim in reach, then the economy under construction by the
                owner's order, then any structure under construction in
                reach, then wait
  any builder   keeps the construction it is on (native re-asks while it walks)
  commander     the opening (the nearest OpeningMexCap mexes), then the start
                factory on its reserved slot, then the planner
  constructor   the start factory if it is still missing, mex expansion while
                metal income is under EcoMexExpandUntilIncome, the T2 lab
                gate, the planner, the role's strategic rungs (nukes,
                anti-nuke, gantry, water factories, donations - their sites
                are packed near the anchor they name), native's queued orders
                (defence, sensors, repairs) when the script reaches them,
                then assist the nearest structure under construction, then
                guard the primary factory, then wait

******************************************************************************/
namespace TechBuild {

    IUnitTask@ Wait(int frames)
    {
        return aiBuilderMgr.Enqueue(TaskB::Wait(frames));
    }

    // The construction the builder is on, when native re-asks (D-063 follow-up 3).
    dictionary keepTrace;
    IUnitTask@ KeepCurrent(CCircuitUnit@ u)
    {
        IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
        CCircuitUnit@ target = cur is null ? null : cur.target;
        const bool keep = TechEconomyMath::KeepConstruction(cur !is null && !cur.IsDead(),
            cur !is null && Task::BuildType(cur.GetBuildType()) < Task::BuildType::REPAIR,
            target !is null, target is null ? 0.0f : target.GetBuildProgress());
        // diagnostic (D-070 benchmarks): what a re-asked builder holds, on change
        {
            const string sig = (u.task is null) ? "nothing" : (cur is null ? "a non-builder task" : ("build type " + int(cur.GetBuildType())
                + (cur.buildDef is null ? "" : " " + cur.buildDef.GetName()) + (keep ? " (kept)" : " (not kept)")));
            const string id = "" + u.id;
            string last; keepTrace.get(id, last);
            if (last != sig) { keepTrace.set(id, sig); GenericHelpers::LogUtil("[TECH][Keep] " + u.circuitDef.GetName() + " " + u.id + " asked holding " + sig, 3); }
        }
        if (keep) return u.task;
        return null;
    }

    // The first T1 bot lab is a throwaway (owner's rule: it is always
    // reclaimed once the advanced lab begins), so it goes where the commander
    // stands - the nearest buildable footprint within its build range -
    // rather than on the pair's planned slot, and no time is spent walking.
    // The footprint is reserved and the task pinned to it; once the lab
    // stands, an exit cone in front of it is held (Tick) until it is gone,
    // so nothing is packed where its units come out. A constructor building
    // the first lab (commander lost) takes the pair's reserved slot instead.
    int firstLabExitZone = 0;
    int t2LabExitZone = 0;        // D-074: the advanced lab's exit is held the same way

    // Progressing into T2: the advanced lab is ordered, framed or standing.
    // No T1 lab is ordered from then on - the first one is being reclaimed
    // to pay for it (played: the commander rebuilt the T1 lab beside the
    // advanced lab's frame the moment the reclaim emptied the count).
    // D-078: an advanced fusion exists as a frame or stands.
    bool IntoAfus()
    {
        CCircuitDef@ d = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
        return d !is null && (d.count > 0 || aiBuilderMgr.GetUnfinishedCount(d) > 0);
    }
    // ... is under construction now.
    bool AfusUnderWay()
    {
        CCircuitDef@ d = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
        return d !is null && aiBuilderMgr.GetUnfinishedCount(d) > 0;
    }
    // D-077: the one owner of "may this energy def still be ordered": no wind
    // or solar once a fusion stands (they are being reclaimed), no advanced
    // solar once an advanced fusion is under way. Registered as
    // Global::energyAllowed for the shared builder helpers and the planner.
    // D-077: an energy def whose era is over: wind and solar once a fusion
    // stands, advanced solar once an advanced fusion is under way. The chain
    // counts such a step as met (its structures were reclaimed on purpose).
    bool EnergyRetired(const string &in name)
    {
        // The nuke chain retains and completes its modest T1 production buffer
        // until the silo stands, even though its first fusion is already up.
        if (TechChain::NukeRush()) return false;
        const string side = Global::AISettings::Side;
        const bool t1 = (name == UnitHelpers::GetWindNameForSide(side)) || (name == UnitHelpers::GetSolarNameForSide(side));
        const bool adv = (name == UnitHelpers::GetAdvSolarNameForSide(side));
        if (name == UnitHelpers::GetFusionNameForSide(side)) {
            CCircuitDef@ advanced = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side));
            CCircuitDef@ fusion = ai.GetCircuitDef(name);
            const bool complete = advanced !is null && advanced.count > aiBuilderMgr.GetUnfinishedCount(advanced);
            const int pending = fusion is null ? 0 : aiBuilderMgr.GetUnfinishedCount(fusion)
                + aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY), fusion);
            return TechEconomyMath::FusionSuperseded(complete,
                TechChain::NukeRush() || TechHeavyRush::RequiresFusion(), pending);
        }
        if (!t1 && !adv) return false;
        CCircuitDef@ fus = ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(side));
        const bool fusionUp = (fus !is null && fus.count - aiBuilderMgr.GetUnfinishedCount(fus) > 0) || IntoAfus();
        return (t1 && fusionUp) || (adv && IntoAfus());
    }
    bool EnergyAllowed(const string &in name)
    {
        const string side = Global::AISettings::Side;
        const bool t1 = (name == UnitHelpers::GetWindNameForSide(side)) || (name == UnitHelpers::GetSolarNameForSide(side));
        const bool adv = (name == UnitHelpers::GetAdvSolarNameForSide(side));
        const bool big = (name == UnitHelpers::GetFusionNameForSide(side)) || (name == UnitHelpers::GetAdvFusionNameForSide(side));
        if (!t1 && !adv && !big) return true;
        // D-079: no energy structure of any tier while energy floats; the
        // surplus is converted and the AI chases metal. Not for the AFUS with
        // the metal bank full: converters add nothing then (Bismuth 12-04
        // headless: the AFUS seat waited "energy not allowed" for 12 min
        // with metal 90-100 %; same spirit as the chain's D-105)
        const bool afusName = name == UnitHelpers::GetAdvFusionNameForSide(side);
        if (afusName && TechHeavyRush::HoldsAfus()) return false;   // owner 2026-12-15: the heavy batch first
        if (TechChain::EnergyFloats() && !(afusName
            && TechEconomyMath::MetalBankFull(aiEconomyMgr.metal.current, aiEconomyMgr.metal.storage))) return false;
        if (big) return true;
        CCircuitDef@ fus = ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(side));
        const bool fusionUp = (fus !is null && fus.count - aiBuilderMgr.GetUnfinishedCount(fus) > 0) || IntoAfus();
        if (t1 && fusionUp) return false;
        if (adv && IntoAfus()) return false;
        return true;
    }
    // D-075 (owner's rule, read from the bank): metal income is above spending
    // when the bank has sat at InvariantFloatPercent of storage for
    // PowerAheadSeconds or risen by PowerAheadRise over that window. The
    // engine's pull is inflated by the build in progress (played: a full bank
    // with income under the pull for a minute), so it is not read.
    array<float> metalBank;   // one sample a second, the last PowerAheadSeconds
    int metalFullSince = -1;
    void TrackMetal()
    {
        const float stor = aiEconomyMgr.metal.storage;
        const float cur = aiEconomyMgr.metal.current;
        const bool full = (stor > 0.0f) && (cur >= Global::RoleSettings::Tech::InvariantFloatPercent * stor);
        if (!full) metalFullSince = -1; else if (metalFullSince < 0) metalFullSince = ai.frame;
        metalBank.insertLast(cur);
        const uint keep = uint(Global::RoleSettings::Tech::PowerAheadSeconds) + 1;
        while (metalBank.length() > keep) metalBank.removeAt(0);
        // Owner 2026-12-12: the AFUS "funded" test reads the lowest metal income of the last
        // GrowthIncomeWindowSeconds. One sample per economy tick, a handful of floats.
        metalIncome.insertLast(aiEconomyMgr.metal.income);
        metalIncomeFrame.insertLast(ai.frame);
        const int window = Global::RoleSettings::Tech::GrowthIncomeWindowSeconds * SECOND;
        while (metalIncomeFrame.length() > 1 && ai.frame - metalIncomeFrame[0] > window) { metalIncome.removeAt(0); metalIncomeFrame.removeAt(0); }
    }
    array<float> metalIncome;
    array<int> metalIncomeFrame;
    float MetalIncomeMin()
    {
        if (metalIncome.length() == 0) return aiEconomyMgr.metal.income;
        float m = metalIncome[0];
        for (uint i = 1; i < metalIncome.length(); ++i) if (metalIncome[i] < m) m = metalIncome[i];
        return m;
    }
    bool MetalFullLong() { return metalFullSince >= 0 && ai.frame - metalFullSince >= int(Global::RoleSettings::Tech::PowerAheadSeconds) * SECOND; }
    bool MetalRising() { return metalBank.length() >= 2 && metalBank[metalBank.length() - 1] - metalBank[0] >= Global::RoleSettings::Tech::PowerAheadRise; }
    bool MetalAhead() { return MetalFullLong() || MetalRising(); }
    // D-527: reuse the once-a-second bank history, with no new scans, samples or orders.
    // Constant-time admission; unlike MetalRising, require the complete configured window.
    bool ReactorMetalSurplus() {
        return TechEconomyMath::SustainedMetalSurplus(MetalFullLong(), metalBank.length(),
            uint(Global::RoleSettings::Tech::PowerAheadSeconds) + 1,
            metalBank.length() > 0 ? metalBank[0] : 0.f, aiEconomyMgr.metal.current,
            Global::RoleSettings::Tech::PowerAheadRise);
    }
    string MetalAheadWhy()
    {
        if (MetalFullLong()) return "bank full for " + int((ai.frame - metalFullSince) / SECOND) + " s";
        if (MetalRising()) return "bank up " + int(metalBank[metalBank.length() - 1] - metalBank[0]) + " in " + int(metalBank.length() - 1) + " s";
        return "bank steady";
    }
    bool BankHasRoomFor(CCircuitUnit@ unit, float fallback)
    {
        const float metal = (unit is null || unit.circuitDef is null) ? fallback : unit.circuitDef.costM;
        return aiEconomyMgr.metal.current + metal <= aiEconomyMgr.metal.storage;
    }

    bool IntoT2()
    {
        CCircuitDef@ t2 = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(Global::AISettings::Side));
        if (t2 is null) return false;
        return t2.count > 0 || aiBuilderMgr.GetUnfinishedCount(t2) > 0
            || aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), t2) > 0;
    }

    // D-116: the advanced lab has begun: a frame or a finished lab, not only an
    // order (played on All That Glitters, build99: the order's footprint was dead,
    // every order aborted, yet the throwaway T1 lab was retired and reclaimed for
    // an advanced lab that never had a frame, and TECH was left with no lab)
    bool T2Begun()
    {
        CCircuitDef@ t2 = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(Global::AISettings::Side));
        if (t2 is null) return false;
        return t2.count > 0 || aiBuilderMgr.GetUnfinishedCount(t2) > 0;
    }

    IUnitTask@ EnqueueOpeningFactory(CCircuitDef@ lab, int slot)
    {
        if (slot < 0 || aiTerrainMgr.GetReservationState(slot) != 0
            || !aiTerrainMgr.IsReservationBuildable(slot)) return null;
        const AIFloat3 position = aiTerrainMgr.GetReservationPos(slot);
        IUnitTask@ task = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, lab,
            position, null, 0.0f, false, true, 300 * SECOND));
        if (task is null) return null;
        if (!AiPinReservation(task, slot)) {
            aiBuilderMgr.AbortTask(task);
            return null;
        }
        return task;
    }

    IUnitTask@ StartFactory(CCircuitUnit@ u)
    {
        if (!RoleTech::Opening::complete) return null;
        // D-102b: the rebuild after a raid is not held by a stale advanced-lab order nobody can take
        const bool recover = RecoverT1Lab();
        if (!recover) {
            if (IntoT2()) return null;
            if (!T1LabAllowed()) return null;   // D-102 (played: the chain's lab step reordered the T1 lab once the advanced lab was reclaimed)
        }
        const string side = Global::AISettings::Side;
        CCircuitDef@ lab = ai.GetCircuitDef(UnitHelpers::GetT1BotLabForSide(side));
        if (lab is null || !u.circuitDef.CanBuild(lab)) return null;
        if (lab.count > 0) return null;
        if (aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), lab) > 0) {
            if (!recover) return null;
            // D-102b: native's replacement-lab order (ResetFactory) is queued but unstaffed
            // (headless 11-23: it sat 300 s while the commander did chain work): take it,
            // when it is at home; a queued spam lab far forward is not the rebuild
            // (headless 11-23: the commander took one five times and it never stood)
            IBuilderTask@ q = cast<IBuilderTask>(aiBuilderMgr.FindQueuedTask(u, int(Task::BuildType::FACTORY)));
            const float home = 2.0f * Global::RoleSettings::Tech::ExpCommanderHomeRadius;   // the base and its lab clusters
            if (q !is null && q.buildDef !is null && q.buildDef.GetName() == lab.GetName()
                && MapHelpers::SqDist(q.GetBuildPos(), Global::Map::StartPos) <= home * home) {
                GenericHelpers::LogUtil("[TECH][Build] recover: the commander takes the queued T1 lab order at home (D-102b)", 1);
                return q;
            }
            if (aiBuilderMgr.GetUnfinishedCount(lab) > 0) return null;
        }
        // D-102b: a raided base's opening slot can hold the old lab's wreck or the raiders;
        // the layout (or the commander's ring) places the replacement
        if (Layout::HasSpine() && !recover) {
            // The opening site predates the campus. Pin it explicitly: the
            // generic fallback may select a different, distant lab reservation.
            IUnitTask@ opening = EnqueueOpeningFactory(lab, Layout::spineOpeningSlot);
            if (opening !is null) return opening;
        }
        // D-101 (owner's rule): only with no construction turret standing may the
        // lab go anywhere; with one, the layout places it
        if (Layout::TurretsStand() || recover) {
            const int id = Layout::ReserveFactorySite(lab);
            if (id >= 0) {
                const AIFloat3 p = aiTerrainMgr.GetReservationPos(id);
                IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, lab, p, null, 0.0f, false, true, 300 * SECOND));
                if (t is null) { aiTerrainMgr.ReleaseReservation(id); return null; }
                if (!AiPinReservation(t, id)) {
                    GenericHelpers::LogUtil("[TECH][Build] could not pin the T1 lab to slot " + id, 1);
                    // Abort only this task; a failed claim may be owned by another task.
                    aiBuilderMgr.AbortTask(t);
                    return null;
                }
                if (recover) GenericHelpers::LogUtil("[TECH][Build] recover: T1 lab ordered at (" + int(p.x) + ", " + int(p.z) + ") by "
                    + u.circuitDef.GetName() + " " + u.id + " (D-102b)", 1);
                return t;
            }
        }
        // D-120: with no planned pair (Layout::fallback: cramped ground) the lab
        // goes here too: the slot path below needs a planned slot and failed on
        // every try (played: Tundra Continents, no lab in 30 minutes)
        if (UnitHelpers::IsCommander(u.circuitDef) && (Layout::HasComplex() || Layout::fallback || recover)) {
            const AIFloat3 at = u.GetPos(ai.frame);
            const float step = SQUARE_SIZE * 2;
            // D-120: cramped ground: the nearest footprint may be further out
            const int rings = int((Layout::fallback ? Global::RoleSettings::Tech::CrampedFirstLabRadius : Global::RoleSettings::Tech::ExpFirstLabRadius) / step);
            // Never under the commander itself: a factory ordered on top of its
            // builder has its command dropped by the engine on every try (the
            // builder is in the way), which looked like a glitching commander.
            // The footprint's half-extent plus the commander's body, so the
            // nearest ring keeps the whole footprint clear of it.
            const float clear = float(lab.GetFootprintX() > lab.GetFootprintZ() ? lab.GetFootprintX() : lab.GetFootprintZ()) * 0.5f * step
                + Global::RoleSettings::Tech::ExpFirstLabClearance;
            const int firstRing = int(clear / step) + 1;
            const int tries = Layout::fallback ? 4 : 1;   // D-120: no planned facing: any
            for (int r = firstRing; r <= rings; ++r) {
                const int n = 8 * r;
                for (int k = 0; k < n; ++k) for (int fi = 0; fi < tries; ++fi) {
                    const int facing = Layout::fallback ? (Layout::facing + fi) % 4 : Layout::facing;
                    const float a = 6.2831853f * float(k) / float(n);
                    AIFloat3 p = AIFloat3(at.x + cos(a) * float(r) * step, 0.0f, at.z + sin(a) * float(r) * step);
                    if (!aiTerrainMgr.CanReserveBuilding(lab, p, facing)) continue;
                    if (!aiTerrainMgr.IsExitClear(lab, p, facing, 320.0f, 32.0f)) continue;   // D-074: nothing stands or will stand in its exit
                    const int id = aiTerrainMgr.ReserveBuilding(lab, p, facing, 0);
                    if (id < 0) continue;
                    p = aiTerrainMgr.GetReservationPos(id);
                    IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, lab, p, null, 0.0f, false, true, 300 * SECOND));
                    if (t is null) { aiTerrainMgr.ReleaseReservation(id); return null; }
                    if (!AiPinReservation(t, id)) {
                        GenericHelpers::LogUtil("[TECH][Build] could not pin the first lab to slot " + id, 1);
                        // Abort only this task; a failed claim may be owned by another task.
                        aiBuilderMgr.AbortTask(t);
                        return null;
                    }
                    if (Layout::fallback) Layout::ReserveCrampedLabSlot(p, u);   // D-121
                    GenericHelpers::LogUtil("[TECH][Build] first lab at the commander: (" + int(p.x) + ", " + int(p.z) + "), "
                        + int(sqrt(MapHelpers::SqDist(p, at))) + " from it, facing " + facing + (Layout::fallback ? " (no planned pair, D-120)" : "; the pair's slot stays planned"), 1);
                    return t;
                }
            }
            GenericHelpers::LogUtil("[TECH][Build] no footprint for the first lab within " + int(Global::RoleSettings::Tech::ExpFirstLabRadius)
                + " of the commander; the pair's slot is used", 1);
        }
        IUnitTask@ t = Builder::EnqueueT1BotLab(side, Global::Map::StartPos, 0.0f, 300 * SECOND, Task::Priority::NOW);
        if (t !is null) GenericHelpers::LogUtil("[TECH][Build] start factory ordered on the reserved slot", 1);
        return t;
    }

    // D-102 (owner's rule): the economy is online at LabEcoOnlineMetalIncome;
    // from then on labs are not reclaimed for metal and T1 labs are for spam
    // D-105: latched: once the economy has been online it stays so (played: the
    // 10-second minimum dipped under 200 at +309 and the rebuilt advanced lab was
    // reclaimed; the owner: above +200 there is no economic reason to reclaim a factory)
    bool ecoOnlineLatched = false;
    int ecoOnlineFrame = -1;          // the frame it latched (INV-039 measures from it)
    bool EcoOnline()
    {
        if (!ecoOnlineLatched && Economy::GetMinMetalIncomeLast10s() >= Global::RoleSettings::Tech::LabEcoOnlineMetalIncome) {
            ecoOnlineLatched = true;
            ecoOnlineFrame = ai.frame;
            GenericHelpers::LogUtil("[TECH][Build] the economy is online (+" + int(Economy::GetMinMetalIncomeLast10s()) + " metal): no lab is reclaimed for metal from now on (D-102, D-105)", 1);
        }
        return ecoOnlineLatched;
    }

    // D-105 (owner's rule): the advanced lab is not reclaimed when the metal the
    // advanced fusion needs will be there anyway: bank + income x its remaining
    // build time (build power within AfusProjectionRadius) covers AfusFundedShare
    // of its cost
    bool AfusFunded(string &out why)
    {
        CCircuitDef@ ad = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
        if (ad is null) { why = "no def"; return false; }
        CCircuitUnit@ fr = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ChainAssistRadius, ad);
        if (fr is null) { why = "no frame"; return false; }
        const float progress = fr.GetBuildProgress();
        const float bp = aiBuilderMgr.GetBuildPowerNear(fr.GetPos(ai.frame), Global::RoleSettings::Tech::AfusProjectionRadius);
        const float secs = (1.0f - progress) * Global::RoleSettings::Tech::AfusBuildTime / ((bp > 1.0f) ? bp : 1.0f);
        const float bank = aiEconomyMgr.metal.current;
        const float income = aiEconomyMgr.metal.income;
        const float earned = bank + income * secs;
        const float need = Global::RoleSettings::Tech::AfusFundedShare * ad.costM;
        why = "bank " + int(bank) + " + " + int(income) + "/s x " + int(secs) + " s (" + int(progress * 100.0f) + "% built, build power "
            + int(bp) + ") = " + int(earned) + " against " + int(need) + " (" + int(Global::RoleSettings::Tech::AfusFundedShare * 100.0f) + "% of " + int(ad.costM) + ")";
        return earned >= need;
    }

    // D-105 (owner's rule): a T2 constructor reclaims only as a last resort, when
    // no other build power (turrets, T1 constructors, the commander) is within
    // ReclaimOtherPowerRadius of the target; otherwise it keeps to its build orders
    bool T2MayReclaim(CCircuitUnit@ u, CCircuitUnit@ target)
    {
        if (u is null || u.circuitDef is null || UnitHelpers::GetConstructorTier(u.circuitDef) < 2) return true;
        if (target is null) return false;
        const string side = Global::AISettings::Side;
        CCircuitDef@ t2b = ai.GetCircuitDef(UnitHelpers::GetT2BotConstructors(side)[0]);
        CCircuitDef@ t2a = ai.GetCircuitDef(UnitHelpers::GetT2AirConstructorNameForSide(side));
        const float other = aiBuilderMgr.GetBuildPowerNearExcept(target.GetPos(ai.frame), Global::RoleSettings::Tech::ReclaimOtherPowerRadius, t2b, t2a, target);
        return other <= 0.0f;
    }
    int T1Cons()
    {
        return UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1BotConstructors());
    }
    // D-102: the T2 phase has begun at least once (the advanced lab reclaimed later
    // does not reopen the opening)
    bool everIntoT2 = false;
    int fundedLoggedFor = -1;   // D-105
    // Only the AFUS-refund transition is governed by this funding promise.
    // Forward relocation and the nuke recipe retire labs for other reasons.
    // Keep the admission snapshot: reclaim itself changes the live bank/pull.
    dictionary fusionRetirementFunded;
    bool WasIntoT2() { if (!everIntoT2 && IntoT2()) everIntoT2 = true; return everIntoT2; }
    // D-102 (owner's rule): a T1 lab after the first: always for a restart (no
    // constructor of any tier left); else only with an advanced lab standing, and
    // with fewer than LabRebuildMinT1Cons T1 constructors or the economy online
    // D-102b (owner 2026-11-23, Proving Grounds: a commander drop killed the advanced
    // lab and every T1 constructor; the only T2 constructor was the mex upgrader's, the
    // commander cannot build an advanced lab, and the base idled 25 minutes on a full
    // bank): T2 bot constructors not dedicated to mex upgrades
    int FreeT2BotCons()
    {
        const array<string> names = UnitHelpers::GetAllT2BotConstructors();
        int n = UnitDefHelpers::SumUnitDefCounts(names);
        for (uint i = 0; i < EarlyMexUpgraders::claimed.length(); ++i) {
            CCircuitUnit@ c = ai.GetTeamUnit(EarlyMexUpgraders::claimed[i]);
            if (c !is null && c.circuitDef !is null && names.find(c.circuitDef.GetName()) >= 0) --n;
        }
        // owner 2026-11-23: the antinuke/Pinpointer crew never takes the advanced lab either
        CCircuitUnit@ crew = ai.GetTeamUnit(TechDefenceCrew::crewId);
        if (crew !is null && crew.circuitDef !is null && names.find(crew.circuitDef.GetName()) >= 0) --n;
        return AiMax(0, n);
    }
    // D-102b: no lab of any tier stands or is going up, and nobody free can build the
    // advanced lab (no T1 constructor, no free T2 constructor): the commander builds a
    // T1 bot lab and the eco ladder starts again from there
    // D-102b: with no T1 constructor left, T2 constructors held by other jobs (the
    // nuke chain, crews, a gift) may never take the advanced lab (headless 11-23: two
    // armacks, no lab for 10 minutes): after RecoverAdvancedLabWaitSeconds without an
    // advanced lab frame the T1 lab is built anyway
    int recoverWaitSince = -1;
    // D-102b-1 (owner 2026-11-23, Hera Planum): the game start looks like a raided base
    // (commander only, no lab, no constructor), so the opening took the recovery path:
    // the planned opening slot was skipped and no lab stood for 12 minutes. Recovery
    // only counts once this AI has had a lab (standing or a frame) at least once.
    bool hadLab = false;
    bool RecoverT1Lab()
    {
        const string side = Global::AISettings::Side;
        CCircuitDef@ t1 = ai.GetCircuitDef(UnitHelpers::GetT1BotLabForSide(side));
        CCircuitDef@ t2 = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(side));
        if ((t1 !is null && (t1.count > 0 || aiBuilderMgr.GetUnfinishedCount(t1) > 0))
            || (t2 !is null && (t2.count > 0 || aiBuilderMgr.GetUnfinishedCount(t2) > 0))) {
            hadLab = true;
            recoverWaitSince = -1;
            return false;
        }
        if (!hadLab || T1Cons() > 0) {
            recoverWaitSince = -1;
            return false;
        }
        if (FreeT2BotCons() == 0) return true;
        if (recoverWaitSince < 0) recoverWaitSince = ai.frame;
        return ai.frame - recoverWaitSince >= Global::RoleSettings::Tech::RecoverAdvancedLabWaitSeconds * SECOND;
    }
    bool T1LabAllowed()
    {
        if (RecoverT1Lab()) return true;   // D-102b
        if (!WasIntoT2()) return true;
        const int cons = T1Cons() + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors());
        if (cons == 0) return true;
        if (TechFlank::NormalLabCount() == 0) return false;
        return T1Cons() < Global::RoleSettings::Tech::LabRebuildMinT1Cons || EcoOnline();
    }
    // D-102 (owner's rule): the lab native asks for when our last factory is gone
    // (isReset). Below the online income with LabRebuildMinT1Cons T1 constructors,
    // none: the constructors build, and the labs were torn down to feed the
    // economy. Otherwise the advanced lab first; a T1 lab only once one stands.
    // "" = none.
    string ResetFactory()
    {
        const string side = Global::AISettings::Side;
        if (T1Cons() >= Global::RoleSettings::Tech::LabRebuildMinT1Cons && !EcoOnline()) {
            GenericHelpers::LogUtil("[TECH][Build] last factory gone: no lab rebuilt (" + T1Cons() + " T1 constructors, +"
                + int(Economy::GetMinMetalIncomeLast10s()) + " metal under " + int(Global::RoleSettings::Tech::LabEcoOnlineMetalIncome) + ") (D-102)", 1);
            return "";
        }
        if (RecoverT1Lab()) {
            GenericHelpers::LogUtil("[TECH][Build] last factory gone: no T1 constructor, " + FreeT2BotCons()
                + " T2 constructors outside the mex upgraders and no advanced lab begun: a T1 bot lab, then the eco ladder again (D-102b)", 1);
            return UnitHelpers::GetT1BotLabForSide(side);
        }
        CCircuitDef@ t2 = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(side));
        if (t2 !is null && t2.IsAvailable(ai.frame) && TechFlank::NormalLabCount() == 0) {
            GenericHelpers::LogUtil("[TECH][Build] last factory gone: the advanced lab first (D-102)", 1);
            return t2.GetName();
        }
        return UnitHelpers::GetT1BotLabForSide(side);
    }

    // D-107 (owner's rule): the first two T2 air constructors are dedicated: one
    // only ever builds advanced energy converters, the other only advanced
    // fusions. A role freed by a death goes to the next air constructor that asks.
    int airConvId = -1;
    int airAfusId = -1;
    bool IsT2AirCon(CCircuitUnit@ u)
    {
        return u !is null && u.circuitDef !is null && u.circuitDef.GetName() == UnitHelpers::GetT2AirConstructorNameForSide(Global::AISettings::Side);
    }
    // D-108: every T2 air constructor seen, so a freed role is handed on at once
    dictionary airConsSeen;
    // D-108: a role whose builder is gone goes at once to another T2 air
    // constructor of ours that holds no role
    // D-108: a builder handed a role drops a job of another kind at once
    // (keep.current would otherwise finish it first; played: the new advanced
    // fusion builder was still on a converter)
    void DropOtherJob(int id, int role)
    {
        CCircuitUnit@ u = ai.GetTeamUnit(id);
        if (u is null || u.task is null) return;
        // Economy-role handover after retirement preserves paid construction.
        if (TechGrowth::active && KeepCurrent(u) !is null) return;
        IBuilderTask@ bt = cast<IBuilderTask>(u.task);
        if (bt is null || bt.buildDef is null) return;
        const string side = Global::AISettings::Side;
        const string own = (role == 1) ? UnitHelpers::GetAdvEnergyConverterNameForSide(side) : UnitHelpers::GetAdvFusionNameForSide(side);
        if (bt.buildDef.GetName() == own) return;
        GenericHelpers::LogUtil("[TECH][Air] " + id + " drops " + bt.buildDef.GetName() + " for its role (D-108)", 1);
        aiBuilderMgr.AbortTask(u.task);
    }
    // Held by another program that steers it outright (owner 2026-11-24: a dedicated builder taken away
    // leaves its role vacant, so the T2 air plant makes a new one at once, as many times as needed;
    // Bismuth Valley 11-24 team 8: the lolcannon storage crew took both and no AFUS followed for minutes)
    bool TakenAway(int id)
    {
        return LolCannon::IsCrew(id) || LrpcBlock::IsCrew(id) || TechGantryCrew::crewId == id || TechAirSquads::Owns(id)
            || TechDefenceCrew::Owns(id) || EarlyMexUpgraders::IsClaimed(id);
    }
    int airRoleReplaced = 0;
    void RefillAirRoles()
    {
        if (airConvId >= 0 && ai.GetTeamUnit(airConvId) is null) { airConvId = -1; GenericHelpers::LogUtil("[TECH][Air] the converter builder is gone (D-108)", 1); }
        if (airAfusId >= 0 && ai.GetTeamUnit(airAfusId) is null) { airAfusId = -1; GenericHelpers::LogUtil("[TECH][Air] the advanced fusion builder is gone (D-108)", 1); }
        if (airConvId >= 0 && TakenAway(airConvId)) {
            GenericHelpers::LogUtil("[TECH][Air] the converter builder " + airConvId + " was taken by another program: role vacant, replacement #" + (++airRoleReplaced) + " (D-108)", 1);
            airConvId = -1;
        }
        if (airAfusId >= 0 && TakenAway(airAfusId)) {
            GenericHelpers::LogUtil("[TECH][Air] the advanced fusion builder " + airAfusId + " was taken by another program: role vacant, replacement #" + (++airRoleReplaced) + " (D-108)", 1);
            airAfusId = -1;
        }
        if (airConvId >= 0 && airAfusId >= 0) return;
        array<string>@ keys = airConsSeen.getKeys();
        for (uint i = 0; keys !is null && i < keys.length(); ++i) {
            const int id = parseInt(keys[i]);
            CCircuitUnit@ cand = ai.GetTeamUnit(id);
            if (cand is null) { airConsSeen.delete(keys[i]); continue; }
            if (id == airConvId || id == airAfusId) continue;
            if (TakenAway(id)) continue;   // Bismuth 11-24: role went to a storage-crew legaca
            // the advanced fusions first: the role that stalled the economy (D-108)
            if (airAfusId < 0) { airAfusId = id; GenericHelpers::LogUtil("[TECH][Air] " + id + " takes over the advanced fusions (D-108)", 1); DropOtherJob(id, 2); }
            else if (airConvId < 0) { airConvId = id; GenericHelpers::LogUtil("[TECH][Air] " + id + " takes over the converters (D-108)", 1); DropOtherJob(id, 1); }
            if (airConvId >= 0 && airAfusId >= 0) return;
        }
    }
    bool AirRoleVacant() { RefillAirRoles(); return airConvId < 0 || airAfusId < 0; }
    bool IsDedicatedAirCon(CCircuitUnit@ u) { return u !is null && (u.id == airConvId || u.id == airAfusId); }
    // D-108: a newly finished air constructor fills a vacant role before anything
    // else (the donation) can take it
    bool ClaimOnBuilt(CCircuitUnit@ u)
    {
        if (!IsT2AirCon(u)) return false;
        return AirConRole(u) != 0;
    }

    // 1: converters, 2: advanced fusions, 0: not dedicated (the role is claimed here)
    int AirConRole(CCircuitUnit@ u)
    {
        if (!IsT2AirCon(u)) return 0;
        airConsSeen.set("" + u.id, ai.frame);
        RefillAirRoles();
        if (u.id == airConvId) return 1;
        if (u.id == airAfusId) return 2;
        if (TakenAway(u.id)) return 0;
        if (airConvId < 0) {
            airConvId = u.id;
            GenericHelpers::LogUtil("[TECH][Air] " + u.circuitDef.GetName() + " " + u.id + " is dedicated to advanced energy converters (D-107)", 1);
            return 1;
        }
        if (airAfusId < 0) {
            airAfusId = u.id;
            GenericHelpers::LogUtil("[TECH][Air] " + u.circuitDef.GetName() + " " + u.id + " is dedicated to advanced fusions (D-107)", 1);
            return 2;
        }
        return 0;
    }
    // D-107: the converters cannot stay on (the bank under
    // ConverterStarveEnergyShare of storage, or stalling)
    bool ConvertersStarve()
    {
        const float s = aiEconomyMgr.energy.storage;
        const float threshold=Global::AISettings::Role==AiRole::TECH
            ? AiMax(Global::RoleSettings::Tech::ConverterStarveEnergyShare,ai.GetTeamRulesParam("mmLevel",.75f))
            : Global::RoleSettings::Tech::ConverterStarveEnergyShare;
        return aiEconomyMgr.isEnergyStalling || (s > 0.0f && aiEconomyMgr.energy.current < threshold * s);
    }
    IUnitTask@ AssistNearestOf(CCircuitUnit@ u, const string &in defName)
    {
        CCircuitDef@ d = ai.GetCircuitDef(defName);
        if (d is null) return null;
        CCircuitUnit@ fr = aiBuilderMgr.FindUnfinishedNear(u.GetPos(ai.frame), Global::RoleSettings::Tech::ChainAssistRadius, d);
        if (fr is null) return null;
        return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, fr, 60 * SECOND));
    }
    // Native task counts intentionally forget cancelled frames. Retain only IDs
    // from removal callbacks, pruning on completion, destruction or transfer.
    // O(A) for orphan AFUS frames (normally zero); no recurring army census.
    array<int> orphanAfus;
    void ReactorTaskRemoved(IUnitTask@ task) {
        if(Global::AISettings::Role!=AiRole::TECH) return;
        IBuilderTask@ build=cast<IBuilderTask>(task);
        if(build is null) return;
        CCircuitUnit@ frame=build.target;
        if(frame is null || frame.GetBuildProgress()>=1.0f
            || frame.circuitDef.GetName()!=UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side)) return;
        if(orphanAfus.find(frame.id)<0) orphanAfus.insertLast(frame.id);
    }
    CCircuitUnit@ OrphanAfus() {
        CCircuitUnit@ first=null;
        for(int i=int(orphanAfus.length())-1;i>=0;--i) {
            CCircuitUnit@ frame=ai.GetTeamUnit(orphanAfus[i]);
            if(frame is null || frame.GetBuildProgress()>=1.0f) orphanAfus.removeAt(i);
            else @first=frame;
        }
        return first;
    }
    bool CanStartAfus(CCircuitDef@ def) {
        if(Global::AISettings::Role!=AiRole::TECH || def is null
            || def.GetName()!=UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side)) return true;
        if(TechHeavyRush::HoldsAfus()) return false;   // owner 2026-12-15: the heavy batch first
        // Queue covers travel; indexed count covers managed frames; removal
        // callbacks preserve physical frames after task cancellation.
        return OrphanAfus() is null && TechEconomyMath::SingleProjectAvailable(
            aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY),def),
            aiBuilderMgr.GetUnfinishedCount(def));
    }
    int focusAfusId=-1,focusAfusCount=-1,focusAfusRetry=0;
    IUnitTask@ AssistAfus(CCircuitUnit@ u) {
        CCircuitDef@ def=ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
        if(def is null) return null;
        const int count=aiBuilderMgr.GetUnfinishedCount(def);
        CCircuitUnit@ orphan=OrphanAfus();
        if(count==0 && orphan is null) {focusAfusId=-1;focusAfusCount=0;return null;}
        CCircuitUnit@ frame=ai.GetTeamUnit(focusAfusId);
        // Cache a stable ID, never a borrowed wrapper. Creation/count change,
        // completion and ownership loss invalidate it. Only a missing target
        // retries the existing O(N) native lookup at most once per second.
        if(frame is null || frame.GetBuildProgress()>=1.0f || frame.circuitDef !is def) {
            if(focusAfusId<0 && count==focusAfusCount && ai.frame<focusAfusRetry) return null;
            @frame=orphan;
            if(frame is null) @frame=aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(),Global::RoleSettings::Tech::ChainAssistRadius,def);
            focusAfusId=frame is null?-1:frame.id;
            focusAfusCount=count;focusAfusRetry=ai.frame+SECOND;
        }
        if(frame is null) return null;
        return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH,frame,60*SECOND));
    }
    // Restore actual layout losses before discretionary expansion. Fixed roster,
    // live pending counts and bounded native candidate traversal; no unit scan.
    const array<string> recoveryKeys = {"nano", "advconv", "t1conv", "afus", "fusion", "advsolar", "solar", "wind", "estor", "mstor"};
    IUnitTask@ RecoverEconomy(CCircuitUnit@ u)
    {
        if (!Global::RoleSettings::Tech::EconomyRecoveryEnabled || MetalEconomy::Active()) return null;
        for (uint i = 0; i < recoveryKeys.length(); ++i) {
            const string key = recoveryKeys[i];
            CCircuitDef@ def = EcoPlanner::DefOf(key);
            if (def is null || aiTerrainMgr.GetLostReservationCount(def) == 0 || !u.circuitDef.CanBuild(def)) continue;
            const Task::BuildType type = EcoPlanner::TypeOf(key);
            const int pending = aiBuilderMgr.GetQueuedBuildCount(int(type), def) + aiBuilderMgr.GetUnfinishedCount(def);
            if (type == Task::BuildType::CONVERT) {
                if (EcoPlanner::TechConversionAdmission(def, u) != EcoPlanner::READY) continue;
            } else {
                if (pending >= 2) continue;
                if (type == Task::BuildType::NANO && Layout::TurretsCapped()) continue;
                if (type == Task::BuildType::ENERGY && !EnergyAllowed(def.GetName())) continue;
                if (type == Task::BuildType::ENERGY && Builder::EnergyBuildTask !is null && !Builder::EnergyBuildTask.IsDead()) continue;
            }
            IUnitTask@ task = Layout::ReplaceLost(type, def, u);
            if (task is null) continue;
            if (type == Task::BuildType::ENERGY) Builder::_SetEnergyBuildTask(task);
            if (type == Task::BuildType::CONVERT && EcoPlanner::conversionDecision !is null) EcoPlanner::conversionDecision.read = false;
            return task;
        }
        return null;
    }

    IUnitTask@ BuildByLayout(CCircuitUnit@ u, const string &in defName, Task::BuildType type, bool fundedGrowthEnergy = false)
    {
        CCircuitDef@ d = ai.GetCircuitDef(defName);
        if (d is null || !d.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(d)) return null;
        if (type == Task::BuildType::ENERGY && Global::AISettings::Role == AiRole::TECH) {
            // Retirement's fully funded AFUS breaks the both-banks-full
            // deadlock. Single-project and reservation admission still apply.
            if (!EnergyAllowed(defName) && !fundedGrowthEnergy) return null;
            if (Builder::EnergyBuildTask !is null && !Builder::EnergyBuildTask.IsDead())
                return Builder::EnqueueAssistEnergy(Task::Priority::HIGH, 60 * SECOND, Global::RoleSettings::Tech::EnergyFocusMaxAssists);
        }
        const bool converter = type==Task::BuildType::CONVERT && Global::AISettings::Role==AiRole::TECH;
        if (converter) {
            const EcoPlanner::ConversionReason reason = EcoPlanner::TechConversionAdmission(d, u);
            if (reason != EcoPlanner::READY) { EcoPlanner::TraceConversion(u, reason); return null; }
        }
        IUnitTask@ task = Layout::Place(type, Task::Priority::HIGH, d, 300 * SECOND, u);
        if (task !is null && type == Task::BuildType::ENERGY) Builder::_SetEnergyBuildTask(task);
        if (converter) {
            if (EcoPlanner::conversionDecision !is null) {
                EcoPlanner::conversionDecision.read = false;
                EcoPlanner::conversionDecision.placementRejected = task is null;
                EcoPlanner::conversionDecision.placementRejectedDef = task is null ? d.id : -1;
            }
            EcoPlanner::TraceConversion(u, task is null ? EcoPlanner::PLACEMENT : EcoPlanner::PENDING);
        }
        return task;
    }
    // the dedicated two: always their own structure (assist their own kind's
    // frame when the layout has no site). D-108: never anything else: with no
    // site and no frame they wait, and say why (played: the advanced fusion
    // builder fell through to converters and turrets, and the advanced fusions
    // stopped at six)
    int airWaitLog = -100000;
    // D-108 (played: the advanced fusions stopped at six): TECH's start caps
    // (StartCapAdvancedFusionReactors 0) and the rush chain's step target (1)
    // pin maxThisUnit, so the dedicated builder's structure read "not available
    // (2 of 1)" while other paths, which do not check it, built a few more. A
    // held role's structure is always one short of its cap.
    void LiftCapForRole(const string &in name)
    {
        CCircuitDef@ d = ai.GetCircuitDef(name);
        if (d is null || d.maxThisUnit > d.count) return;
        d.maxThisUnit = d.count + 1;
        GenericHelpers::LogUtil("[TECH][Air] " + name + " cap lifted to " + d.maxThisUnit + " for its dedicated builder (D-108)", 2);
    }
    IUnitTask@ AirDedicated(CCircuitUnit@ u)
    {
        const string side = Global::AISettings::Side;
        const int role = AirConRole(u);
        if (role == 0) return null;
        // Owner 2026-12-15: while the heavy rush holds the AFUS, its air builder takes ordinary work
        if (role == 2 && TechHeavyRush::HoldsAfus()) return null;
        // A new reactor cannot bypass converter admission. KeepCurrent retains
        // productive construction; an idle reactor worker can restore/assist
        // conversion while surplus energy can support it. Failed placement
        // releases the shared gate, avoiding a permanent converter/AFUS wait.
        // Owner 2026-12-04: not with a full metal bank (it already funds the next AFUS)
        if (role == 2 && Global::AISettings::Role == AiRole::TECH && TechChain::EnergyBankFloats()
            && !TechEconomyMath::MetalBankFull(aiEconomyMgr.metal.current, aiEconomyMgr.metal.storage)) {
            const string converterName = UnitHelpers::GetAdvEnergyConverterNameForSide(side);
            LiftCapForRole(converterName);
            IUnitTask@ conversion = BuildByLayout(u, converterName, Task::BuildType::CONVERT);
            if (conversion is null && EcoPlanner::TechConversionAdmission(ai.GetCircuitDef(converterName), u) == EcoPlanner::PENDING)
                @conversion = AssistNearestOf(u, converterName);
            if (conversion !is null) return conversion;
        }
        const string name = (role == 1) ? UnitHelpers::GetAdvEnergyConverterNameForSide(side) : UnitHelpers::GetAdvFusionNameForSide(side);
        if (role==1 && Global::AISettings::Role==AiRole::TECH) {
            CCircuitDef@ converter=ai.GetCircuitDef(name);
            if (converter !is null && EcoPlanner::TechConversionHeadroom()<aiEconomyMgr.GetEnergyUse(converter)) {
                IUnitTask@ reactor=AssistNearestOf(u,UnitHelpers::GetAdvFusionNameForSide(side));
                return reactor is null ? Wait(SECOND) : reactor;
            }
        }
        LiftCapForRole(name);
        IUnitTask@ t = BuildByLayout(u, name, (role == 1) ? Task::BuildType::CONVERT : Task::BuildType::ENERGY);
        if (t is null) @t = AssistNearestOf(u, name);
        if (t !is null) return t;
        if (ai.frame - airWaitLog > 30 * SECOND) {
            airWaitLog = ai.frame;
            CCircuitDef@ d = ai.GetCircuitDef(name);
            string why = (d is null) ? "no def" : (!d.IsAvailable(ai.frame) ? ("not available (" + d.count + " of " + d.maxThisUnit + ")")
                : (!u.circuitDef.CanBuild(d) ? "cannot build it" : "no site in the layout"));
            if(Layout::economySupportTask !is null && !Layout::economySupportTask.IsDead()) why="construction-turret support pending";
            else if(role==1) why="converter admission: "+EcoPlanner::ConversionReasonName(EcoPlanner::TechConversionAdmission(d,u));
            else if(!CanStartAfus(d)) why="existing reactor commitment";
            GenericHelpers::LogUtil("[TECH][Air] dedicated " + u.id + " waits for " + name + ": " + why + " (D-108)", 1);
        }
        // D-267: TECH's economy roles retry their layout rather than escape into
        // a long defense job. Preserve D-123's fallback for other role callers.
        {
            CCircuitDef@ d = ai.GetCircuitDef(name);
            if (Global::AISettings::Role != AiRole::TECH && d !is null && d.IsAvailable(ai.frame) && u.circuitDef.CanBuild(d)) {
                IUnitTask@ dt = AirDefence(u);
                if (dt !is null) return dt;
            }
        }
        return Wait(3 * SECOND);
    }

    // D-152: idle air builders share the reserved wall/weapon plans. The old
    // expanding spiral consumed future economy and factory ground.
    IUnitTask@ AirDefence(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null || !UnitHelpers::IsAirConstructor(u.circuitDef)) return null;
        IUnitTask@ t = TechFortifications::Work(u);
        return t !is null ? t : TechWeapons::Work(u);
    }
    // the rest of the T2 air constructors: converters while energy overflows; the
    // advanced fusion going up the moment the converters cannot stay on
    IUnitTask@ AirFlexible(CCircuitUnit@ u)
    {
        if (!IsT2AirCon(u) || AirConRole(u) != 0) return null;
        const string side = Global::AISettings::Side;
        if (ConvertersStarve()) return AssistNearestOf(u, UnitHelpers::GetAdvFusionNameForSide(side));
        if (TechChain::EnergyFloats()) return BuildByLayout(u, UnitHelpers::GetAdvEnergyConverterNameForSide(side), Task::BuildType::CONVERT);
        return null;
    }

    // From Tech_EconomyUpdate: the first lab's exit cone, held while it stands.
    void Tick()
    {
        TrackMetal();   // D-075
        TechReclaim::Tick();   // D-290: pause a script reclaim whose refund stopped fitting the bank
        RefillAirRoles();                                  // D-108
        TechGrowth::Tick();
        TechConverterAssist::PaceTick();   // owner 2026-11-23: converter frame hand-off (off unless ConverterHandoffProgress > 0)
        if (airConvId >= 0) LiftCapForRole(UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side));   // D-108
        if (airAfusId >= 0) LiftCapForRole(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));           // D-108
        if (airAfusId >= 0) Layout::HoldAfusSetAhead();    // D-108
        TechForward::Tick();   // D-109
        // owner 2026-11-28: Frontline Engineering off for TECH (FrontlineEngineeringEnabled)
        FrontlineEngineering::Tick(Global::RoleSettings::Tech::FrontlineEngineeringEnabled && TechForward::T2Released());
        // D-076: the T1 lab retires the moment the advanced lab is under way.
        // One state, read by every actor: production stops (Lifecycle::Retire
        // stops the unit, the factory rows return nothing), guards and the
        // commander's help end, only the reclaim touches it (lab.t1.reclaim).
        if (T2Begun() && !throwawayDecided) {   // D-116: a frame, not an order
            // the throwaway is the lab standing when the advanced lab begins;
            // any T1 lab built later (lab.t1.spam) is a keeper (played: spam
            // labs were retired the moment they became the primary lab)
            throwawayDecided = true;
            throwawayLabId = (Factory::primaryT1BotLab is null) ? -2 : Factory::primaryT1BotLab.id;
        }
        CCircuitUnit@ tlab = Factory::primaryT1BotLab;
        // D-102: not once the economy is online (reclaiming a lab for metal is pointless late)
        if (tlab !is null && tlab.id == throwawayLabId && !Lifecycle::IsRetiring(tlab) && !EcoOnline() && !TechBaseResponse::Emergency()) {
            if (tlab.task !is null && (tlab.task.GetType() == int(Task::Type::FACTORY)
                || tlab.task.GetType() == int(Task::Type::WAIT))) aiFactoryMgr.AbortTask(tlab.task); // never abort a shared idle state
            Lifecycle::Retire(tlab, "the advanced lab is under way; the throwaway T1 lab is reclaimed (D-066)");
        }
        // D-078 (owner's rule): the advanced lab retires the moment an advanced
        // fusion is under construction and the bank has room for its metal
        {
            CCircuitUnit@ t2 = Factory::primaryT2BotLab;
            string fundedWhy;
            const bool funded = (t2 !is null) && AfusUnderWay() && AfusFunded(fundedWhy);   // D-105
            if (funded && t2 !is null && t2.id != fundedLoggedFor) {
                fundedLoggedFor = t2.id;
                GenericHelpers::LogUtil("[TECH][Build] the advanced lab is kept: the advanced fusion is funded without it: " + fundedWhy + " (D-105)", 1);
            }
            // D-229: a nuke opening cashes in the technology lab after its
            // required constructors finish. The shared lifecycle stops all
            // production/guards before the existing reclaim actors take over.
            // The opening prepares storage before reclaim so its lump-sum
            // refund can fund mex upgrades and fusion without overflowing.
            CCircuitDef@ rushStore = TechChain::NukeRush() ? ai.GetCircuitDef(TechChain::DefFor("mstor")) : null;
            const bool rushRelease = rushStore !is null && rushStore.count - aiBuilderMgr.GetUnfinishedCount(rushStore) > 0
                && t2 !is null && !Lifecycle::IsRetiring(t2) && TechChain::NukeConstructorsReady();
            // D-290 (owner): the heavy-rush batch keeps its lab on every path, the
            // nuke opening's included (it used to override ProtectLab), and a lab
            // retires only when its refund fits the bank (TechReclaim::Fits; it
            // replaces BankHasRoomFor and the nuke path's "bank under 50 %").
            string fitsWhy;
            const bool protectedLab = (t2 !is null) && TechHeavyRush::ProtectLab(t2.id);
            if (protectedLab && rushRelease && t2.id != heavyKeptLoggedFor) {
                heavyKeptLoggedFor = t2.id;
                GenericHelpers::LogUtil("[TECH][Build] nuke opening keeps the advanced lab " + t2.id + ": the heavy-rush batch is pending (D-290)", 1);
            }
            const bool dueNow = (t2 !is null) && !EcoOnline() && !protectedLab && !TechBaseResponse::Emergency()
                && ((AfusUnderWay() && !funded) || rushRelease)
                && TechReclaim::FitsToStart(t2, fitsWhy);
            const bool due = dueNow && (rushRelease || Lifecycle::IsRetiring(t2) || !LabOwesConstructors(t2));
            if (due && !Lifecycle::IsRetiring(t2)) {
                if (!rushRelease) fusionRetirementFunded.set("" + t2.id, funded);
                if (t2.task !is null && (t2.task.GetType() == int(Task::Type::FACTORY)
                    || t2.task.GetType() == int(Task::Type::WAIT))) aiFactoryMgr.AbortTask(t2.task);
                Lifecycle::Retire(t2, rushRelease ? "nuke opening: constructors complete; refund the lab into the fusion (D-229)"
                    : "an advanced fusion is under construction and the bank has room for the lab's metal (D-078)");
                if (rushRelease) {
                    TechChain::nukeLabReleased = true;
                    TechChain::nukeRetiredLabId = t2.id;
                }
            }
            // INV-007: it never stays active while that holds
            if (due && !Lifecycle::IsRetiring(t2)) {
                if (t2DueSince < 0) t2DueSince = ai.frame;
                else if (ai.frame - t2DueSince >= int(Global::RoleSettings::Tech::InvariantT2ReclaimSeconds) * SECOND)
                    Invariants::Violation("INV-007", "" + t2.id, "advanced lab " + t2.id + " is active while an advanced fusion is under construction and the bank has room");
            } else t2DueSince = -1;
        }
        // INV-005: only the throwaway T1 lab is ever retired
        if (tlab !is null && tlab.id != throwawayLabId && Lifecycle::IsRetiring(tlab))
            Invariants::Violation("INV-005", "" + tlab.id, "T1 lab " + tlab.id + " is retiring but the throwaway is " + throwawayLabId);
        if (!Global::RoleSettings::Tech::ExperimentalBuild) return;
        CCircuitUnit@ lab = Factory::primaryT1BotLab;
        if (firstLabExitZone == 0 && lab !is null && (Layout::HasComplex() || Layout::fallback)) {
            firstLabExitZone = aiTerrainMgr.ReserveExitCone(lab, 320.0f, 32.0f);
            if (firstLabExitZone > 0) GenericHelpers::LogUtil("[TECH][Build] first lab's exit held (zone " + firstLabExitZone + ") until it is reclaimed", 1);
        } else if (firstLabExitZone > 0 && lab is null) {
            aiTerrainMgr.ReleaseZone(firstLabExitZone);
            GenericHelpers::LogUtil("[TECH][Build] first lab gone: its exit (zone " + firstLabExitZone + ") released", 1);
            firstLabExitZone = 0;
        }
        CCircuitUnit@ t2lab = Factory::primaryT2BotLab;
        if (t2LabExitZone == 0 && t2lab !is null && (Layout::HasComplex() || Layout::fallback)) {
            t2LabExitZone = aiTerrainMgr.ReserveExitCone(t2lab, 320.0f, 32.0f);
            if (t2LabExitZone > 0) GenericHelpers::LogUtil("[TECH][Build] advanced lab's exit held (zone " + t2LabExitZone + ")", 1);
        } else if (t2LabExitZone > 0 && t2lab is null) {
            aiTerrainMgr.ReleaseZone(t2LabExitZone);
            t2LabExitZone = 0;
        }
    }

    // Owner 2026-12-04 (Bismuth Valley, team 8 Legion): D-078 retired the advanced lab at 14:08, six
    // seconds after it began TECH's third T2 constructor (the antinuke/Pinpointer crew); no lab came
    // back, TECH stayed on two (both mex upgraders, then growth seats) and the Pinpointers waited from
    // 18:10 to 22:38. The lab now retires once TECH has its kept T2 constructors finished
    // (MinimumT2ConstructorBots), or LabKeptConstructorHoldSeconds after it first fell due.
    // One owned-unit pass per tick, only while the lab is otherwise due (bounded by the hold).
    int labHoldFor = -1;
    int labHoldSince = -1;
    bool labHoldLogged = false;
    int FinishedT2BotConstructors()
    {
        array<string> names = UnitHelpers::GetAllT2BotConstructors();
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int n = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ x = ai.GetTeamUnit(ids[i]);
            if (x is null || x.circuitDef is null || x.GetBuildProgress() < 1.0f) continue;
            if (names.find(x.circuitDef.GetName()) >= 0) ++n;
        }
        return n;
    }
    bool LabOwesConstructors(CCircuitUnit@ lab)
    {
        if (lab is null || Global::AISettings::Role != AiRole::TECH || !TechDefenceCrew::On()) return false;
        if (labHoldFor != lab.id) { labHoldFor = lab.id; labHoldSince = ai.frame; labHoldLogged = false; }
        const int want = Global::RoleSettings::Tech::MinimumT2ConstructorBots;
        const int have = FinishedT2BotConstructors();
        if (have >= want) return false;
        if (ai.frame - labHoldSince >= int(Global::RoleSettings::Tech::LabKeptConstructorHoldSeconds * SECOND)) {
            if (labHoldLogged) {
                labHoldLogged = false;
                GenericHelpers::LogUtil("[TECH][Build] advanced lab " + lab.id + ": the kept-constructor hold is over at "
                    + have + " of " + want + " T2 constructors (D-078)", 1);
            }
            return false;
        }
        if (!labHoldLogged) {
            labHoldLogged = true;
            GenericHelpers::LogUtil("[TECH][Build] advanced lab " + lab.id + " stays until TECH has its T2 constructors: "
                + have + " of " + want + " (D-078)", 1);
        }
        return true;
    }

    // The T1 bot lab is reclaimed the moment the advanced lab's frame exists
    // (owner's rule): every idle builder within `radius` of it joins the one
    // native reclaim task, turrets in reach put it before anything else
    // (Tech_TurretAssist), and the metal pays for the T2 lab.
    // D-078 (owner's rule): whenever a reclaim is ordered, every construction
    // turret in range stops what it does and joins it now (native
    // TurretsOnReclaim). Targets are remembered for INV-008.
    dictionary reclaimTargets;    // unit id -> frame of the order
    dictionary turretsPulledAt;   // unit id -> frame the turrets were pulled
    void PullTurrets(CCircuitUnit@ target)
    {
        if (target is null || target.circuitDef is null) return;
        // D-290: turrets join only a reclaim the gate allows now (the nuke
        // opening re-pulls every 2 s; a paused reclaim must stay paused)
        if (!TechReclaim::Allowed(target, "pull")) return;
        const string key = "" + target.id;
        reclaimTargets.set(key, int64(ai.frame));
        int64 last = -100000; turretsPulledAt.get(key, last);
        const int joinInterval = TechChain::NukeRush() ? 2 * SECOND : 30 * SECOND;
        if (ai.frame - int(last) < joinInterval) return;
        turretsPulledAt.set(key, int64(ai.frame));
        const int n = aiBuilderMgr.TurretsOnReclaim(target.id, Global::RoleSettings::Tech::ReclaimTurretMargin, true, true);
        GenericHelpers::LogUtil("[TECH][Reclaim] " + n + " turret(s) pulled onto " + target.circuitDef.GetName() + " " + target.id, (n > 0) ? 1 : 3);
    }

    int t1LabReclaimId = -1;
    int reclaimDeferLog = -100000;
    int throwawayLabId = -1;      // D-076: the T1 lab standing when the advanced lab began; -2 = none
    int t2DueSince = -1;          // D-078: INV-007 clock
    int heavyKeptLoggedFor = -1;  // D-290: the nuke opening's lab kept for the heavy rush, logged once per lab
    bool throwawayDecided = false;

    IUnitTask@ ReclaimT1Lab(CCircuitUnit@ u, float radius)
    {
        if (TechChain::NukeRush() && UnitHelpers::IsCommander(u.circuitDef)) return null;
        CCircuitUnit@ lab = Factory::primaryT1BotLab;
        if (lab is null || lab is u) return null;
        if (lab.id != throwawayLabId) return null;   // D-076: only the throwaway lab; a later spam lab is a keeper
        if (!T2MayReclaim(u, lab)) return null;   // D-105: T2 constructors only as a last resort
        CCircuitDef@ t2 = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(Global::AISettings::Side));
        if (t2 is null) return null;
        if (!T2Begun()) return null;   // not begun yet (D-116: a frame, not an order)
        if (TechRezSweep::HoldLab(lab)) return null;   // owner 2026-12-06: the sweep rez bots first
        if (MapHelpers::SqDist(u.GetPos(ai.frame), lab.GetPos(ai.frame)) > radius * radius) return null;
        // D-072, D-290: reclaimed metal past the storage cap is lost, so the
        // reclaim waits until the refund fits the bank (the advanced lab's
        // build makes that room; it is part-built by then, as intended)
        if (!TechReclaim::Allowed(lab, "lab.t1")) return null;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH, lab, 180 * SECOND));
        if (t !is null) { TechReclaim::Track(lab, t, "lab.t1"); PullTurrets(lab); }   // D-078
        if (t !is null && t1LabReclaimId != lab.id) {
            t1LabReclaimId = lab.id;
            GenericHelpers::LogUtil("[TECH][Build] the advanced lab is under way: reclaiming the T1 bot lab " + lab.id
                + "; idle build power in range joins", 1);
        }
        return t;
    }

    // Mex expansion for constructors: the nearest open spot the builder can
    // reach within EcoMexExpandRadius, outside allied ground, while metal
    // income is the bottleneck. The commander never expands after the opening.
    int lastNoSpotLog = -100000;
    // Spots whose mex order was stale (an ally's mex stands there), skipped
    // for a minute. Played (owner's game 2026-10-23, team 9): an ally upgraded
    // its mex to T2, native kept reopening the spot, and every builder took
    // the same unbuildable order in turn for 2.5 minutes, the T2 constructor
    // dropping its moho upgrade for it.
    array<AIFloat3> staleMexSpots;
    array<int> staleMexUntil;

    IUnitTask@ ExpandMex(CCircuitUnit@ u, float metalIncome)
    {
        if (metalIncome >= Global::RoleSettings::Tech::EcoMexExpandUntilIncome) return null;
        for (int i = int(staleMexSpots.length()) - 1; i >= 0; --i) {
            if (ai.frame < staleMexUntil[i]) continue;
            staleMexSpots.removeAt(i);
            staleMexUntil.removeAt(i);
        }
        // Cap 0: every spot inside the radius is considered, nearest the
        // builder first, until an open one is found. Played with cap 1 the
        // call looked at the single nearest spot, found it taken, and the base
        // sat on two mexes all game.
        array<AIFloat3> excluded = staleMexSpots;
        IUnitTask@ t = null;
        for (int attempt = 0; attempt < 4; ++attempt) {
            @t = aiEconomyMgr.EnqueueMexAvoiding(u, u.GetPos(ai.frame),
                Global::RoleSettings::Tech::EcoMexExpandRadius, true, excluded);
            if (t is null) break;
            {   // owner 2026-12-01: never an ally's claimed spot
                IBuilderTask@ order = cast<IBuilderTask>(t);
                if (order !is null && OwnedEconomy::AllyClaimedSpot(order.GetBuildPos())) {
                    excluded.insertLast(order.GetBuildPos());
                    if (order.target is null && order.GetUnits().length() == 0) aiBuilderMgr.AbortTask(t);
                    @t = null;
                    continue;
                }
            }
            if (aiEconomyMgr.IsMexTaskUsable(t)) break;
            IBuilderTask@ stale = cast<IBuilderTask>(t);
            if (stale is null) break;
            const AIFloat3 at = stale.GetBuildPos();
            GenericHelpers::LogUtil("[TECH][Build] stale mex order at (" + int(at.x) + ", " + int(at.z)
                + ") skipped for 60 s (a mex already stands there)", 1);
            excluded.insertLast(at);
            staleMexSpots.insertLast(at);
            staleMexUntil.insertLast(ai.frame + 60 * SECOND);
            if (stale.target is null && stale.GetUnits().length() == 0) aiBuilderMgr.AbortTask(t);
            @t = null;
        }
        if (t !is null) {
            IBuilderTask@ order = cast<IBuilderTask>(t);
            AIFloat3 at = u.GetPos(ai.frame);
            if (order !is null) at = order.GetBuildPos();
            GenericHelpers::LogUtil("[TECH][Build] " + u.circuitDef.GetName() + " " + u.id + " expands to a mex at ("
                + int(at.x) + ", " + int(at.z) + ") at +" + int(metalIncome) + " metal", 1);
        } else if (ai.frame - lastNoSpotLog > 60 * SECOND) {
            lastNoSpotLog = ai.frame;
            GenericHelpers::LogUtil("[TECH][Build] no open mex spot within " + int(Global::RoleSettings::Tech::EcoMexExpandRadius)
                + " of " + u.circuitDef.GetName() + " " + u.id + " at +" + int(metalIncome) + " metal", 1);
        }
        return t;
    }

    // Native's queued orders the script chooses to honour: only the watchdog's
    // repairs of our own unfinished structures, nearest first and within
    // ExpOrderRadius of the base. Defence, radar and sonar orders native
    // queues on its own schedule are left alone (played: three junos, radars
    // 4,000 elmos out); TECH's base defence is the Defence rung below.
    IUnitTask@ QueuedOrder(CCircuitUnit@ u)
    {
        array<int> types = { int(Task::BuildType::REPAIR) };
        const AIFloat3 home = Layout::BaseCentre();
        const float radius = Global::RoleSettings::Tech::ExpOrderRadius;
        for (uint i = 0; i < types.length(); ++i) {
            IUnitTask@ t = aiBuilderMgr.FindQueuedTask(u, types[i]);
            if (t is null) continue;
            IBuilderTask@ bt = cast<IBuilderTask>(t);
            if (bt !is null) {
                CCircuitUnit@ target=bt.target;
                if(target !is null && (!TechEconomyMath::StructureAssistAllowed(target.circuitDef.IsMobile())
                    || !EcoFlak::AssistanceAllowed(u, target))) continue;
                const AIFloat3 at = bt.GetBuildPos();
                if (at.x >= 0.0f && MapHelpers::SqDist(at, home) > radius * radius) continue;
            }
            return t;
        }
        return null;
    }

    // Base defence (D-066 follow-up 9): once the first construction turret
    // stands, one light laser turret and one light AA turret near the
    // factories, packed by native nearest that anchor outside the planned
    // zones. Nothing more: TECH is a back-line role and the rest is the
    // team's.
    IUnitTask@ Defence(CCircuitUnit@ u)
    {
        return TechFortifications::Work(u);
    }

    // D-434: winds wait for a completed AFUS. D-077 solar retirement starts once a fusion
    // stands and energy income without them still covers the pull by
    // ReclaimT1EnergyMargin; advanced solars once income without every T1 and
    // advanced-solar source covers it by ReclaimAdvSolarMargin; an advanced
    // fusion reclaims all of them. Nearest the base centre first, so the
    // middle of the layout is freed for the fusion era. Per-unit output:
    // solar 20, advanced solar 75, turbine the map's expected wind.
    dictionary reclaimInFlight;   // unit id -> frame ordered
    int ReclaimsInFlight()
    {
        array<string>@ keys = reclaimInFlight.getKeys();
        int n = 0;
        for (uint i = 0; keys !is null && i < keys.length(); ++i) {
            int64 at = 0; reclaimInFlight.get(keys[i], at);
            // gone (reclaimed) or stale: no longer in flight (played: 28 turbines took
            // twenty minutes with two slots held 90 s each)
            if (ai.frame - int(at) > 90 * SECOND || ai.GetTeamUnit(int(parseInt(keys[i]))) is null) reclaimInFlight.delete(keys[i]); else ++n;
        }
        return n;
    }
    // D-101: the reactors that stand finished (a def's count includes its frames;
    // played: an advanced fusion frame counted as standing, 29 turbines were
    // reclaimed with no reactor finished, energy fell to +123 and the frame never
    // finished)
    int FinishedOf(const string &in name)
    {
        CCircuitDef@ d = ai.GetCircuitDef(name);
        return (d is null) ? 0 : (d.count - aiBuilderMgr.GetUnfinishedCount(d));
    }
    bool ReactorStands()
    {
        const string side = Global::AISettings::Side;
        return FinishedOf(UnitHelpers::GetFusionNameForSide(side)) + FinishedOf(UnitHelpers::GetAdvFusionNameForSide(side)) > 0;
    }
    IUnitTask@ ReclaimEnergy(CCircuitUnit@ u, const EcoPlanner::State@ s)
    {
        if (u is null || s is null) return null;
        const bool afusUp = FinishedOf(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side)) > 0;
        if (!ReactorStands()) return null;
        const float wind = TechChain::WindExpected();
        const float t1Make = s.winds * wind + s.solars * 20.0f;
        const float advMake = s.advSolars * 75.0f;
        const float pull = s.ePull;
        const bool t1Ok = ProductionMath::LowTierEnergyReclaim(afusUp, s.eIncome, t1Make, pull, Global::RoleSettings::Tech::ReclaimT1EnergyMargin);
        const bool advOk = ProductionMath::LowTierEnergyReclaim(afusUp, s.eIncome - t1Make, advMake, pull, Global::RoleSettings::Tech::ReclaimAdvSolarMargin);
        if (ReclaimsInFlight() >= Global::RoleSettings::Tech::ReclaimEnergyConcurrent) return null;
        const string side = Global::AISettings::Side;
        array<string> names;
        if (TechEconomyMath::WindReclaimAllowed(afusUp) && t1Ok && s.winds > 0) names.insertLast(UnitHelpers::GetWindNameForSide(side));
        if (t1Ok && s.solars > 0) names.insertLast(UnitHelpers::GetSolarNameForSide(side));
        if (advOk && s.advSolars > 0) names.insertLast(UnitHelpers::GetAdvSolarNameForSide(side));
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null) continue;
            CCircuitUnit@ target = aiBuilderMgr.FindOwnNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ReclaimEnergyRadius, d);
            if (target is null) continue;
            if (!T2MayReclaim(u, target)) continue;   // D-105: T2 constructors only as a last resort
            // INV-024 (D-101): T1 energy is reclaimed only while a reactor stands finished
            if (!ReactorStands())
                Invariants::Violation("INV-024", target.circuitDef.GetName(), target.circuitDef.GetName() + " " + target.id + " reclaimed with no finished fusion or advanced fusion");
            if (!TechReclaim::Allowed(target, "energy.reclaim")) continue;   // D-290
            IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::NORMAL, target, 120 * SECOND));
            if (t is null) continue;
            TechReclaim::Track(target, t, "energy.reclaim");
            TechGrowth::MarkEnergyReclaim();
            PullTurrets(target);   // D-078
            const string key = "" + target.id;
            if (!reclaimInFlight.exists(key)) {
                reclaimInFlight.set(key, int64(ai.frame));
                GenericHelpers::LogUtil("[TECH][Reclaim] " + names[i] + " " + target.id + ": energy +" + int(s.eIncome) + " without " + int(t1Make)
                    + " T1 and " + int(advMake) + " adv-solar covers a pull of " + int(pull) + (afusUp ? " (advanced fusion stands)" : " (fusion stands)") + "; by " + u.circuitDef.GetName() + " " + u.id, 1);
            }
            return t;
        }
        return null;
    }

    // D-078 (owner's rule): the advanced lab is reclaimed whenever an advanced
    // fusion is under construction and the bank has room for its metal
    // (Tick retires it; this is the order). Every turret in range joins.
    IUnitTask@ ReclaimT2Lab(CCircuitUnit@ u)
    {
        CCircuitUnit@ lab = Factory::primaryT2BotLab;
        if (lab is null || lab is u || !Lifecycle::IsRetiring(lab)) return null;
        // D-229: storage is completed before retiring this lab. BAR pays the
        // refund at completion, not during reclaim. The commander can reclaim
        // it immediately; waiting for nanos delays the mex/fusion funding while
        // the advanced constructors are occupied upgrading income.
        // D-290: every path, the nuke opening's included (its "bank under 90 %"
        // ignored the 2,600 metal paid at completion), orders only when the
        // refund fits; TechReclaim::Tick pauses it while it would overflow.
        if (!T2MayReclaim(u, lab)) return null;   // D-105: T2 constructors only as a last resort
        if (!TechReclaim::Allowed(lab, "lab.t2")) return null;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH, lab, 180 * SECOND));
        if (t !is null) { TechReclaim::Track(lab, t, "lab.t2"); PullTurrets(lab); }
        return t;
    }

    IUnitTask@ AssistAny(CCircuitUnit@ u, float radius)
    {
        CCircuitUnit@ target = aiBuilderMgr.FindUnfinishedNear(u.GetPos(ai.frame), radius, null);
        if (target is null || !TechEconomyMath::StructureAssistAllowed(target.circuitDef.IsMobile())
            || !EcoFlak::AssistanceAllowed(u, target)) return null;
        return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::NORMAL, target, 60 * SECOND));
    }

    IUnitTask@ GuardFactory(CCircuitUnit@ u)
    {
        CCircuitUnit@ fac = Factory::primaryT1BotLab;
        if (fac is null || fac is u || Lifecycle::IsRetiring(fac)) return null;   // D-076: nobody guards a retiring lab
        if (TechFactories::IsSpamLab(fac)) return null;   // D-119: a spam lab is never assisted (its two turrets only)
        return GuardHelpers::AssignWorkerGuard(u, fac, Task::Priority::LOW, true, 20 * SECOND);
    }

    // The role's strategic rungs (nukes, anti-nuke, gantry, water factories,
    // T2 constructor policy) as they stand; with no default task to fall
    // back to they return null when they have nothing.
    IUnitTask@ Strategic(CCircuitUnit@ u, float metalIncome, float energyIncome)
    {
        const CCircuitDef@ d = u.circuitDef;
        const int tier = UnitHelpers::GetConstructorTier(d);
        if (tier == 1) {
            if (UnitHelpers::IsAirConstructor(d))
                return RoleTech::Tech_T1AirConstructor_AiMakeTask(u, metalIncome, energyIncome, null);
            if (UnitHelpers::IsT1BotConstructor(d.GetName()))
                return RoleTech::Tech_T1BotConstructor_AiMakeTask(u, metalIncome, energyIncome, null);
            return null;
        }
        if (tier == 2) {
            const bool isEnergyFull = aiEconomyMgr.isEnergyFull;
            const bool energyLow = aiEconomyMgr.energy.current < aiEconomyMgr.energy.storage * Global::RoleSettings::Tech::EnergyStorageLowPercent;
            const float metalCurrent = aiEconomyMgr.metal.current;
            if (UnitHelpers::IsAirConstructor(d))
                return RoleTech::Tech_T2AirConstructor_AiMakeTask(u, isEnergyFull, metalIncome, energyIncome, metalCurrent, energyLow, null);
            if (UnitHelpers::IsT2BotConstructor(d.GetName()))
                return RoleTech::Tech_T2BotConstructor_AiMakeTask(u, isEnergyFull, metalIncome, energyIncome, metalCurrent, energyLow, null);
            if (UnitHelpers::IsFastAssistBot(d.GetName()))
                return RoleTech::Tech_T2FastAssistBotConstructor_AiMakeTask(u, isEnergyFull, metalIncome, energyIncome, metalCurrent, energyLow, null);
        }
        return null;
    }

    // ---------------------------------------------------------------- the sequence

    // The sequence is the rule table (roles/tech_rules.as, D-067); the
    // functions above are its acts. Never null: the table ends in "wait".
    IUnitTask@ MakeTask(CCircuitUnit@ u)
    {
        IUnitTask@ t = TechRules::Evaluate(u);
        if (t !is null) return t;
        return Wait(3 * SECOND);
    }
}
