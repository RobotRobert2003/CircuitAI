#include "../../helpers/math/gantry_math.as"
#include "../../helpers/math/heavy_rush_math.as"

// TECH-only policy over the existing factory reservations and native recovery.
// No private factory registry, army scan, command loop or random draw.
namespace TechGantry {
    GantryMath::IncomeWindow metalWindow;
    int earlyStartFrame = -1;
    bool earlyDeferred = false;
    int nextLogFrame = 0;

    bool RecoveryEnabled() {
        return Global::AISettings::Role == AiRole::TECH
            && Global::RoleSettings::Tech::ExperimentalBuild
            && Global::RoleSettings::Tech::LayoutEnabled
            && Global::RoleSettings::Tech::GantryClusterRecoveryEnabled;
    }
    bool EarlyEnabled() {
        return RecoveryEnabled() && Global::RoleSettings::Tech::EarlyGantryEnabled
            && TechPlan::plan == "t3rush";
    }
    void SampleIncome() {
        if (!EarlyEnabled() || EarlyComplete()) return;
        metalWindow.Push(ai.frame, aiEconomyMgr.metal.income,
            Global::RoleSettings::Tech::EarlyGantryIncomeWindowSeconds * SECOND,
            Global::RoleSettings::Tech::EarlyGantryMaximumSampleGapSeconds * SECOND);
    }
    CCircuitDef@ OpeningUnit() {
        // Preserve the current signature production choice. Do not introduce
        // the other branch's ten-unit composition or override amphibious policy.
        return ai.GetCircuitDef(UnitHelpers::GetGantrySignatureUnitForSide(Global::AISettings::Side));
    }
    // D-364: `grossIncome` funds on the 10-second minimum metal income itself. The
    // default subtracts the current usage, which a TECH spending its income never
    // clears (at +1,000 metal and +1,000 usage the net is 0), so the gantry the
    // income step made due could only be funded by a bank above its whole cost.
    bool Funded(CCircuitDef@ factory, bool includeOpeningUnit, bool grossIncome = false) {
        if (factory is null) return false;
        float metalCost = factory.costM, energyCost = factory.costE;
        if (includeOpeningUnit) {
            CCircuitDef@ opening = OpeningUnit();
            if (opening is null || !factory.CanBuild(opening)) return false;
            metalCost += opening.costM; energyCost += opening.costE;
        }
        const float metalIncome = grossIncome ? Economy::GetMinMetalIncomeLast10s()
            : AiMax(0.0f, Economy::GetMinMetalIncomeLast10s() - TeamEconomy::OwnMetal(TeamEconomy::USAGE));
        const float availableEnergy = HeavyRushMath::AvailableEnergy(
            Economy::GetMinEnergyIncomeLast10s(), TeamEconomy::OwnEnergy(TeamEconomy::USAGE),
            ai.GetTeamRulesParam("mmUse", 0.0f), Global::RoleSettings::Tech::GantryEnergyReserve);
        return HeavyRushMath::CanFund(metalCost, energyCost, metalIncome, availableEnergy,
            aiEconomyMgr.metal.current, aiEconomyMgr.energy.current,
            Global::RoleSettings::Tech::GantryFundingSeconds,
            Global::RoleSettings::Tech::GantryFundingShare, 0.0f);
    }
    // owner, 2026-10-26: the early checks fund on gross income like D-364 (net income is ~0
    // for a TECH spending what it earns, so the 175 gantry needed its whole cost banked)
    // owner, 2026-10-25: the t3rush early check funds the gantry alone, not the gantry
    // plus its first T3 unit (played: "bank 4156/37400 metal" held the order 2-3 min past 175)
    bool FundsOpeningUnit() { return TechPlan::plan != "t3rush"; }
    bool Ready(CCircuitDef@ factory, CCircuitUnit@ builder) {
        if (builder is null || factory is null || !builder.circuitDef.CanBuild(factory)) return false;
        CCircuitDef@ reactor = ai.GetCircuitDef(TechChain::DefFor("afus"));
        const bool economy = reactor !is null && reactor.count > aiBuilderMgr.GetUnfinishedCount(reactor);
        const float power = builder is null ? 0.0f : builder.circuitDef.GetBuildSpeed();
        // owner, 2026-10-26: the window's mean of raw income also has to clear the 10 s minimum.
        // Played (Glitters, Proving Grounds): an advanced lab's 2,600 metal reclaim refund
        // landed in the window at +80 and the gantry was ordered at +85 and +94.
        return GantryMath::CanStart(economy,
            metalWindow.Ready(ai.frame, Global::RoleSettings::Tech::EarlyGantryMaximumSampleGapSeconds * SECOND),
            AiMin(metalWindow.Mean(), Economy::GetMinMetalIncomeLast10s()), Global::RoleSettings::Tech::EarlyGantryMetalIncome,
            TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0,
            TechHeavyRush::Pending(), Funded(factory, FundsOpeningUnit(), true), power,
            Global::RoleSettings::Tech::GantryMinimumBuilderPower);
    }
    // What Funded() weighed, for a waiting line
    string FundingNote(CCircuitDef@ factory, bool includeOpeningUnit, bool grossIncome = false) {
        CCircuitDef@ opening = includeOpeningUnit ? OpeningUnit() : null;
        const float cost = factory.costM + (opening is null ? 0.0f : opening.costM);
        return "bank " + int(aiEconomyMgr.metal.current) + "/" + int(cost) + " metal, 10 s income "
            + int(Economy::GetMinMetalIncomeLast10s())
            + (grossIncome ? " (gross)" : " - usage " + int(TeamEconomy::OwnMetal(TeamEconomy::USAGE)))
            + ", energy " + int(Economy::GetMinEnergyIncomeLast10s()) + " - usage " + int(TeamEconomy::OwnEnergy(TeamEconomy::USAGE))
            + " + converters " + int(ai.GetTeamRulesParam("mmUse", 0.0f));
    }
    // The first of Ready()'s checks that fails, in its order (owner, 2026-10-24:
    // the early wait named no reason). Only for logging: Ready() decides.
    string ReadyWhy(CCircuitDef@ factory, CCircuitUnit@ builder) {
        if (builder is null || factory is null) return "no builder or gantry definition";
        if (!builder.circuitDef.CanBuild(factory)) return builder.circuitDef.GetName() + " cannot build " + factory.GetName();
        CCircuitDef@ reactor = ai.GetCircuitDef(TechChain::DefFor("afus"));
        if (reactor is null || reactor.count <= aiBuilderMgr.GetUnfinishedCount(reactor)) return "no finished advanced fusion";
        if (!metalWindow.Ready(ai.frame, Global::RoleSettings::Tech::EarlyGantryMaximumSampleGapSeconds * SECOND))
            return "income window not ready";
        const float income = AiMin(metalWindow.Mean(), Economy::GetMinMetalIncomeLast10s());
        if (income < Global::RoleSettings::Tech::EarlyGantryMetalIncome)
            return "income " + int(income) + " of " + int(Global::RoleSettings::Tech::EarlyGantryMetalIncome);
        if (TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0) return "a nuke commitment";
        if (TechHeavyRush::Pending()) return "a heavy rush pending";
        if (!Funded(factory, FundsOpeningUnit(), true)) return "funding (" + FundingNote(factory, FundsOpeningUnit(), true) + ")";
        if (builder.circuitDef.GetBuildSpeed() < Global::RoleSettings::Tech::GantryMinimumBuilderPower)
            return builder.circuitDef.GetName() + " build power " + int(builder.circuitDef.GetBuildSpeed())
                + " under " + int(Global::RoleSettings::Tech::GantryMinimumBuilderPower);
        return "ready";
    }
    bool ReachableBattlefield(const AIFloat3& in position, int facing) {
        CCircuitDef@ opening = OpeningUnit();
        if (opening is null) return false;
        const AIFloat3 exit = position + Layout::Fwd(facing) * Global::RoleSettings::Tech::GantryExitProbeDistance;
        // Connected movement-area lookup, not Dijkstra per placement candidate.
        // Existing Fits/IsExitClear still validate factory footprint and exit.
        return aiTerrainMgr.CanTraverse(opening, exit, Lanes::Front());
    }
    bool SafeWorker(CCircuitUnit@ builder, const AIFloat3& in position) {
        return builder !is null && aiBattle.SurfThreat(position) <= Global::RoleSettings::Tech::GantryMaximumSurfaceThreat
            && aiTerrainMgr.CanReachAtSafe(builder, position, builder.circuitDef.GetBuildDistance());
    }
    void Waiting(const string& in reason) {
        if (ai.frame < nextLogFrame) return;
        nextLogFrame = ai.frame + Global::RoleSettings::Tech::GantryLogIntervalSeconds * SECOND;
        GenericHelpers::LogUtil("[TECH][Gantry] " + reason, 1);
    }
    // The single reason the last Work() returned null (D-288 evidence: a
    // 35-minute run stalled on "no site/cap/cooldown/safe worker" without
    // saying which). Written only on a null path, read by TechGantryScale's
    // waiting line and INV-199; never per frame.
    string why = "none";
    IUnitTask@ Null(const string& in reason) { why = reason; return null; }

    // GantryNanoFirst / GantryNanoPrebuildShare (owner, 2026-10-26: fill the gantry's planned
    // turrets quickly). The open gantry cluster short of the turrets it plans, once per frame:
    // ExistingGantry O(clusters) + FinishedTurrets O(block slots), cached for the frame's asks.
    bool prebuildOpen = false;   // set by TechGantryScale::Work around a cluster opened ahead of its income gate
    int shortAt = -1;
    TechFactories::Cluster@ shortCluster;
    int NanoWant(TechFactories::Cluster@ cluster) {
        const int want = AiMax(TechFactories::TurretsBeforeLab(cluster), T3RushTurretTarget(cluster, TechFactories::LabAt(cluster)));
        return AiMin(want, cluster.slots);
    }
    TechFactories::Cluster@ ShortCluster() {
        return Global::RoleSettings::Tech::GantryNanoFirst ? BlockShort() : null;
    }
    // GantryNanoExtraAirCons: the T1 air plant keeps this many more T1 air constructors (the only
    // aircraft that build the T1 turret) while a gantry block is short, and from
    // GantryNanoExtraAirConsShare of the t3rush gate before its gantry drops
    int ExtraAirCons() {
        const int extra = Global::RoleSettings::Tech::GantryNanoExtraAirCons;
        if (extra <= 0 || !RecoveryEnabled()) return 0;
        if (BlockShort() !is null) return extra;
        if (EarlyEnabled() && !EarlyComplete() && Economy::GetMinMetalIncomeLast10s()
            >= Global::RoleSettings::Tech::GantryNanoExtraAirConsShare * Global::RoleSettings::Tech::EarlyGantryMetalIncome) return extra;
        return TechGantryScale::PrebuildDue() || TechGantryScale::Due() ? extra : 0;
    }
    TechFactories::Cluster@ BlockShort() {
        if (!RecoveryEnabled()) return null;
        if (shortAt == ai.frame) return shortCluster;
        shortAt = ai.frame;
        @shortCluster = null;
        TechFactories::Cluster@ cluster = TechFactories::ExistingGantry();
        if (cluster is null) return null;
        const int want = NanoWant(cluster);
        const int done = TechFactories::FinishedTurrets(cluster);
        if (want != cluster.nanoWant) {
            cluster.nanoWant = want;
            GenericHelpers::LogUtil("[TECH][GantryNano] cluster slot=" + cluster.labRes + " plans " + want + " turrets ("
                + done + " stand, block " + cluster.slots + (cluster.prebuild ? ", prebuild" : "") + ")", 1);
        }
        if (done >= want) {
            if (!cluster.nanoFull) {
                cluster.nanoFull = true;
                CCircuitUnit@ factory = TechFactories::LabAt(cluster);
                GenericHelpers::LogUtil("[TECH][GantryNano] cluster slot=" + cluster.labRes + ": all " + want + " turrets stand (gantry "
                    + (factory is null ? "not framed" : "" + int(factory.GetBuildProgress() * 100.0f) + "%") + ")", 1);
            }
            return null;
        }
        @shortCluster = cluster;
        return cluster;
    }
    // A turret frame of the short block `builder` can safely work on: the one furthest along
    CCircuitUnit@ BlockFrame(TechFactories::Cluster@ cluster, CCircuitUnit@ builder) {
        CCircuitUnit@ best = null;
        float bestProgress = -1.0f;
        for (uint index = 0; index < cluster.turretPos.length(); ++index) {
            CCircuitUnit@ frame = TechFactories::TurretAt(cluster.turretPos[index]);
            if (frame is null) continue;
            const float progress = frame.GetBuildProgress();
            if (progress >= 1.0f || progress <= bestProgress || !SafeWorker(builder, frame.GetPos(ai.frame))) continue;
            @best = frame; bestProgress = progress;
        }
        return best;
    }
    // For a static turret: a turret frame within its exact reach while the block is short
    CCircuitUnit@ BlockFrameInReach(TechFactories::Cluster@ cluster, CCircuitUnit@ turret) {
        if (cluster is null || turret is null || ShortCluster() !is cluster) return null;
        return aiBuilderMgr.FindUnfinishedFor(turret, TechFactories::Nano());
    }
    // Rule gantry.nanos: any builder near enough (an air constructor from anywhere) helps the block's
    // turret frame furthest along, else a builder that can build the turret orders the next one
    IUnitTask@ NanoFirstWork(CCircuitUnit@ builder) {
        if (builder is null || TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0) return null;
        TechFactories::Cluster@ cluster = ShortCluster();
        if (cluster is null) return null;
        if (UnitHelpers::IsCommander(builder.circuitDef) || !UnitHelpers::IsAirConstructor(builder.circuitDef)) {
            const float radius = Global::RoleSettings::Tech::GantryNanoFirstLandRadius;
            if (MapHelpers::SqDist(builder.GetPos(ai.frame), cluster.pos) > radius * radius) return null;
        }
        CCircuitUnit@ frame = BlockFrame(cluster, builder);
        if (frame !is null)
            return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, Global::RoleSettings::Tech::GantryNanoFirstAssistSeconds * SECOND));
        string reason;
        return SupportOrder(cluster, builder, TechFactories::Nano(), cluster.nanoWant, "gantry turret first (of " + cluster.nanoWant + ")", reason,
            Global::RoleSettings::Tech::GantryNanoFirstParallel);
    }
    // The t3rush cluster may open for its turrets alone from GantryNanoPrebuildShare of the income gate
    bool PrebuildReady() {
        const float share = Global::RoleSettings::Tech::GantryNanoPrebuildShare;
        if (share <= 0.0f || TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0 || TechHeavyRush::Pending()) return false;
        CCircuitDef@ reactor = ai.GetCircuitDef(TechChain::DefFor("afus"));
        if (reactor is null || reactor.count <= aiBuilderMgr.GetUnfinishedCount(reactor)) return false;
        if (!metalWindow.Ready(ai.frame, Global::RoleSettings::Tech::EarlyGantryMaximumSampleGapSeconds * SECOND)) return false;
        return AiMin(metalWindow.Mean(), Economy::GetMinMetalIncomeLast10s()) >= share * Global::RoleSettings::Tech::EarlyGantryMetalIncome;
    }
    string Threat(const AIFloat3& in position) {
        return "threat " + aiBattle.SurfThreat(position) + " of " + Global::RoleSettings::Tech::GantryMaximumSurfaceThreat;
    }
    string Unsafe(CCircuitUnit@ builder, const AIFloat3& in position, const string& in what) {
        return what + " unsafe for " + builder.circuitDef.GetName() + " " + builder.id + " (" + Threat(position)
            + (aiTerrainMgr.CanReachAtSafe(builder, position, builder.circuitDef.GetBuildDistance()) ? ", reachable)" : ", unreachable)");
    }
    bool EarlyComplete() {
        if (!EarlyEnabled() || earlyDeferred) return true;
        CCircuitDef@ definition = ai.GetCircuitDef(TechChain::DefFor("gantry"));
        return definition !is null && definition.count > aiBuilderMgr.GetUnfinishedCount(definition);
    }
    IUnitTask@ EarlyWork(CCircuitUnit@ builder) {
        if (EarlyComplete()) return null;
        CCircuitDef@ definition = ai.GetCircuitDef(TechChain::DefFor("gantry"));
        if (definition is null) return null;
        // Once the cluster is committed, its own progress/recovery owns the
        // task. Funding fluctuations never abandon a real construction frame.
        TechFactories::Cluster@ cluster = TechFactories::ExistingGantry(definition.GetName());
        // The attempt clock starts once the gantry is admissible (a cluster, or
        // Ready), not at the advanced fusion (played 2026-10-24: income reached
        // 175 at 12:38 and the window opened at 10:55 had expired by 14:23)
        if (earlyStartFrame < 0 && (cluster !is null || Ready(definition, builder))) earlyStartFrame = ai.frame;
        bool committed = false;
        int progressFrame = earlyStartFrame;
        if (cluster !is null) {
            CCircuitUnit@ factory = TechFactories::LabAt(cluster);
            committed = factory !is null || (cluster.labTask !is null && !cluster.labTask.IsDead());
            bool supportFrame = false, supportWorker = false;
            SupportHolds(cluster, supportFrame, supportWorker);
            committed = committed || supportFrame || supportWorker || cluster.prebuild;
            progressFrame = AiMax(progressFrame, cluster.gantryProgressFrame);
        }
        if (!committed && progressFrame >= 0
            && ai.frame - progressFrame >= Global::RoleSettings::Tech::EarlyGantryAttemptSeconds * SECOND) {
            earlyDeferred = true;
            Waiting("early admission expired; continuing normal air/economy sequence");
            return null;
        }
        if (cluster !is null) return Work(TechFactories::ReadyCluster(cluster), definition, builder);
        // owner, 2026-10-26: only a builder that can build the gantry opens it or names the wait
        // (played: the commander and T1 constructors ask most often, so the 30 s line only ever
        // said "corcom cannot build corgant" and hid the real reason)
        if (!builder.circuitDef.CanBuild(definition)) return null;
        const bool ready = Ready(definition, builder);
        if (!ready && !PrebuildReady()) { Waiting("waiting: " + ReadyWhy(definition, builder)); return null; }
        // a prebuild opens under the gantry's cap; the order itself stays behind Ready() in Work
        if (!ready && definition.maxThisUnit >= 0 && definition.maxThisUnit <= definition.count) definition.maxThisUnit = definition.count + 1;
        @cluster = TechFactories::ReadyCluster(TechFactories::OpenCluster(definition, TechFactories::MayPlan(definition), true));
        if (cluster is null) { Waiting("waiting for a safe reachable cluster/cap/cooldown"); return null; }
        if (!ready && !cluster.prebuild) {
            cluster.prebuild = true;
            GenericHelpers::LogUtil("[TECH][GantryNano] prebuild: the t3rush cluster slot=" + cluster.labRes + " opens for its turrets at +"
                + int(Economy::GetMinMetalIncomeLast10s()) + " (gate +" + int(Global::RoleSettings::Tech::EarlyGantryMetalIncome) + ")", 1);
        }
        return Work(cluster, definition, builder);
    }

    // Owner (2026-10-11, back on 2026-10-18): the t3rush gantry's cluster, the
    // first gantry cluster TECH plans on that plan, gets a random
    // T3RushTurretsMin..T3RushTurretsMax turrets while its gantry goes up (the
    // first TurretsBeforeLab before the order, the rest beside the frame), then
    // from the frame the gantry stands climbs evenly over T3RushTurretsRampSeconds
    // to T3RushTurretsRampTo. Several turret orders at once (SupportOrder).
    TechFactories::Cluster@ t3Cluster;
    int t3Turrets = -1;
    int t3RampStart = -1;
    int T3RushTurretTarget(TechFactories::Cluster@ cluster, CCircuitUnit@ factory) {
        if (TechPlan::plan != "t3rush" || Global::RoleSettings::Tech::T3RushTurretsMax <= 0
            || cluster is null || cluster.ahead || cluster.tier < 3) return 0;
        // a given-up cluster (ahead again, ground released) hands the roll to its replacement
        if (t3Cluster is null || (t3Cluster !is cluster && (t3Cluster.ahead || t3Cluster.labRes < 0))) {
            @t3Cluster = cluster; t3RampStart = -1;
        }
        if (cluster !is t3Cluster) return 0;
        if (t3Turrets < 0) {
            const int lo = AiMax(1, Global::RoleSettings::Tech::T3RushTurretsMin);
            const int hi = AiMax(lo, Global::RoleSettings::Tech::T3RushTurretsMax);
            t3Turrets = AiMax(lo, AiMin(hi, AiRandom(lo, hi)));
            GenericHelpers::LogUtil("[TECH][T3Rush] the gantry cluster gets " + t3Turrets + " turrets while the gantry goes up (block "
                + cluster.slots + ")", 1);
        }
        int cap = AiMin(t3Turrets, cluster.slots);
        const int ramp = Global::RoleSettings::Tech::T3RushTurretsRampSeconds;
        const int top = AiMin(Global::RoleSettings::Tech::T3RushTurretsRampTo, cluster.slots);
        // owner 2026-11-19: with the gantry fill on (tech_gantry_fill.as) the standing gantry's climb to 40 is its job
        if (ramp > 0 && top > cap && factory !is null && factory.GetBuildProgress() >= 1.0f && !TechGantryFill::On()) {
            if (t3RampStart < 0) {
                t3RampStart = ai.frame;
                GenericHelpers::LogUtil("[TECH][T3Rush] the gantry stands: its turrets climb from " + cap + " to " + top
                    + " over " + ramp + " s", 1);
            }
            const float k = AiMin(1.0f, float(ai.frame - t3RampStart) / float(ramp * SECOND));
            cap += int(float(top - cap) * k);
        }
        return cap;
    }
    IUnitTask@ T3RushTurret(TechFactories::Cluster@ cluster, CCircuitUnit@ builder, CCircuitUnit@ factory) {
        const int want = T3RushTurretTarget(cluster, factory);
        if (want <= 0 || builder is null) return null;
        string why;
        return SupportOrder(cluster, builder, TechFactories::Nano(), want, "t3rush gantry turret (of " + want + ")", why);
    }

    // The gantry block's turret orders (owner, 2026-10-24). The construction
    // aircraft (corca and the like) are the block's builders: there are many of
    // them, so up to GantrySupportParallel orders go out at once, each pinned to
    // its own slot. Nothing here keeps a unit handle across frames: a worker
    // killed on its way leaves its task with no units, and the next capable
    // builder that asks takes the task over. Dead tasks are pruned on every ask.
    void SupportForget(TechFactories::Cluster@ cluster, uint index) {
        cluster.supportTasks.removeAt(index);
        cluster.supportSlots.removeAt(index);
        cluster.supportFrames.removeAt(index);
    }
    // Drops dead orders and returns the live ones. An order that died with no
    // turret on its slot rests the slot GantrySupportSlotRestSeconds, and after
    // GantrySupportSlotMaxFails such deaths the slot is released (played
    // 2026-10-24: 157 orders on one slot that never framed, one every 8 frames).
    int PruneSupport(TechFactories::Cluster@ cluster) {
        int live = 0;
        for (int index = int(cluster.supportTasks.length()) - 1; index >= 0; --index) {
            IUnitTask@ task = cluster.supportTasks[index];
            if (task !is null && !task.IsDead()) { ++live; continue; }
            const int slot = cluster.supportSlots[index];
            SupportForget(cluster, uint(index));
            if (slot < 0 || aiTerrainMgr.GetReservationState(slot) != 0) continue;   // consumed (built) or held by another order
            const string key = "" + slot;
            int64 fails = 0;   // dictionary integers are int64: an int out never matches (played: a slot released on its first death)
            cluster.supportSlotFails.get(key, fails);
            ++fails;
            cluster.supportSlotFails.set(key, fails);
            cluster.supportSlotRest.set(key, int64(ai.frame + Global::RoleSettings::Tech::GantrySupportSlotRestSeconds * SECOND));
            if (fails >= Global::RoleSettings::Tech::GantrySupportSlotMaxFails) {
                aiTerrainMgr.ReleaseReservation(slot);
                GenericHelpers::LogUtil("[TECH][Gantry] turret slot " + slot + " given up: " + fails + " orders died there with no frame", 1);
            }
        }
        return live;
    }
    // What holds the missing-turret fallback: a turret frame of the block, or an
    // order whose worker is on its way for under GantrySupportNoFrameSeconds
    void SupportHolds(TechFactories::Cluster@ cluster, bool &out frame, bool &out worker) {
        frame = false; worker = false;
        for (uint index = 0; index < cluster.supportTasks.length(); ++index) {
            IBuilderTask@ task = cast<IBuilderTask>(cluster.supportTasks[index]);
            if (task is null || task.IsDead()) continue;
            if (task.target !is null) { frame = true; continue; }
            if (task.GetUnits().length() > 0
                && ai.frame - cluster.supportFrames[index] < Global::RoleSettings::Tech::GantrySupportNoFrameSeconds * SECOND) worker = true;
        }
        // Only this cluster's recorded slots count: a neighbour's progressing
        // turret must not hold our zero-turret recovery indefinitely.
        for (uint index = 0; index < cluster.turretPos.length() && !frame; ++index) {
            CCircuitUnit@ candidate = TechFactories::TurretAt(cluster.turretPos[index]);
            if (candidate !is null && candidate.GetBuildProgress() < 1.0f) frame = true;
        }
    }
    bool OwnsSupport(TechFactories::Cluster@ cluster, IBuilderTask@ task) {
        for (uint index = 0; index < cluster.supportTasks.length(); ++index)
            if (task is cluster.supportTasks[index]) return true;
        return false;
    }
    // The next turret work for `builder` on the block, `want` turrets in all
    // (standing or ordered): an order left without a worker, a turret frame, or
    // a new order. `why` says why there is none.
    IUnitTask@ SupportOrder(TechFactories::Cluster@ cluster, CCircuitUnit@ builder, CCircuitDef@ turret, int want,
        const string& in what, string &out why, int parallel = -1) {
        why = "";
        if (cluster is null || builder is null || turret is null) { why = "no cluster, builder or turret definition"; return null; }
        if (!builder.circuitDef.CanBuild(turret)) { why = builder.circuitDef.GetName() + " cannot build the turret"; return null; }
        const int live = PruneSupport(cluster);
        // 1. an order whose worker is gone (killed or moved on): this builder takes it over
        for (uint index = 0; index < cluster.supportTasks.length(); ++index) {
            IBuilderTask@ task = cast<IBuilderTask>(cluster.supportTasks[index]);
            if (task is null || task.IsDead() || task.GetUnits().length() > 0) continue;
            if (SafeWorker(builder, task.GetBuildPos())) return cluster.supportTasks[index];
        }
        // 2. a turret frame of the block; an unsafe/unreachable one belongs to
        // recovery, never a duplicate turret
        for (uint index = 0; index < cluster.turretPos.length(); ++index) {
            CCircuitUnit@ frame = TechFactories::TurretAt(cluster.turretPos[index]);
            if (frame is null || frame.GetBuildProgress() >= 1.0f) continue;
            if (!SafeWorker(builder, frame.GetPos(ai.frame))) { why = Unsafe(builder, frame.GetPos(ai.frame), "turret frame " + frame.id); continue; }
            return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame,
                Global::RoleSettings::Tech::GantryAssistSeconds * SECOND));
        }
        // 3. a new order
        if (live >= AiMax(1, parallel > 0 ? parallel : Global::RoleSettings::Tech::GantrySupportParallel)) { why = "" + live + " turret orders in flight"; return null; }
        if (TechFactories::TurretsOf(cluster) + live >= want) { why = "the block's " + want + " turrets stand or are ordered"; return null; }
        if (Layout::TurretsCapped()) { why = "turret cap: " + Layout::TurretsInFlight() + " in flight"; return null; }
        const int slot = aiTerrainMgr.NextSlotAny(cluster.nanoGroup, builder.GetPos(ai.frame));
        if (slot < 0) { why = "no free turret slot in group " + cluster.nanoGroup; return null; }
        int64 rest = 0;
        if (cluster.supportSlotRest.get("" + slot, rest) && ai.frame < rest) {
            why = "turret slot " + slot + " rests " + int((rest - ai.frame) / SECOND + 1) + " s after a lost order";
            return null;
        }
        const AIFloat3 position = aiTerrainMgr.GetReservationPos(slot);
        if (!SafeWorker(builder, position)) { why = Unsafe(builder, position, "turret slot " + slot); return null; }
        IUnitTask@ task = TechFactories::OrderPinned(builder, Task::BuildType::NANO, turret, slot, what + ", " + (live + 1) + " in flight");
        if (task is null) { why = "turret slot " + slot + " refused (state " + aiTerrainMgr.GetReservationState(slot) + ")"; return null; }
        bool known = false;
        for (uint index = 0; index < cluster.turretPos.length(); ++index)
            if (MapHelpers::SqDist(position, cluster.turretPos[index]) < SQUARE_SIZE * SQUARE_SIZE) known = true;
        if (!known) cluster.turretPos.insertLast(position);
        cluster.turretFrame = ai.frame; cluster.started = true;
        aiTerrainMgr.SetLayoutInt("tech.cluster." + cluster.labRes + ".started", 1);
        cluster.supportTasks.insertLast(task);
        cluster.supportSlots.insertLast(slot);
        cluster.supportFrames.insertLast(ai.frame);
        return task;
    }
    // owner, 2026-10-24: on the t3rush plan the first gantry is ordered once
    // funded, without its FrontT3TurretsFirst block standing first
    bool RushWithoutBlock(TechFactories::Cluster@ cluster, CCircuitDef@ definition) {
        return Global::RoleSettings::Tech::T3RushGantryWithoutTurrets && TechPlan::plan == "t3rush"
            && cluster !is null && cluster.tier >= 3 && definition !is null
            && definition.count <= aiBuilderMgr.GetUnfinishedCount(definition)   // no gantry of this kind stands yet
            && Funded(definition, false);
    }

    IUnitTask@ Work(TechFactories::Cluster@ cluster, CCircuitDef@ definition, CCircuitUnit@ builder) {
        if (cluster is null || definition is null || builder is null) return Null("no cluster, definition or builder");
        CCircuitUnit@ factory = TechFactories::LabAt(cluster);
        // Adopt a late frame before inspecting timeouts or pending task state.
        if (factory !is null) {
            IUnitTask@ extra = T3RushTurret(cluster, builder, factory);
            if (extra !is null) return extra;
            if (factory.GetBuildProgress() < 1.0f) {
                // GantryNanoFirst: while the block is short a gantry helper re-asks soon, for the next turret frame
                const int assist = ShortCluster() is cluster ? Global::RoleSettings::Tech::GantryNanoFirstAssistSeconds
                    : Global::RoleSettings::Tech::GantryAssistSeconds;
                if (SafeWorker(builder, cluster.pos))
                    return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, factory, assist * SECOND));
                return Null(Unsafe(builder, cluster.pos, "gantry frame " + factory.id));
            }
            return Null("gantry " + factory.id + " stands: nothing to do");
        }
        if (!SafeWorker(builder, cluster.pos)) return Null(Unsafe(builder, cluster.pos, "cluster site"));
        if (prebuildOpen && !cluster.prebuild && (cluster.labTask is null || cluster.labTask.IsDead())) {
            cluster.prebuild = true;
            GenericHelpers::LogUtil("[TECH][GantryNano] prebuild: gantry cluster slot=" + cluster.labRes + " opens for its turrets at +"
                + int(Economy::GetMinMetalIncomeLast10s()) + " (GantryScale step not due yet)", 1);
        }
        if (cluster.gantryProgressFrame < 0) cluster.gantryProgressFrame = ai.frame;
        const int completed = TechFactories::FinishedTurrets(cluster);
        if (completed > cluster.gantryCompletedTurrets) {
            cluster.gantryCompletedTurrets = completed; cluster.gantryProgressFrame = ai.frame;
        }
        CCircuitDef@ turret = TechFactories::Nano();
        if (turret is null) return Null("no construction turret definition");
        const int block = TechFactories::TurretsBeforeLab(cluster);
        const bool rush = RushWithoutBlock(cluster, definition);
        const int required = rush ? 0 : block;
        const string progress = "turrets " + completed + "/" + block + " of " + cluster.slots + (rush ? " (t3rush: not waited for)" : "");
        const bool able = builder.circuitDef.CanBuild(definition)
            && builder.circuitDef.GetBuildSpeed() >= Global::RoleSettings::Tech::GantryMinimumBuilderPower;
        // D-364 (owner): a gantry the income step made due (one per
        // GantryScale gate, 400 + 150 x n since 2026-11-19) is ordered as soon as it is funded on that income and
        // this builder can build it; its turret block keeps filling behind it
        // (gantry.support, lab.front) and the turrets assist the frame. Played: the
        // T2 constructors that run gantry.scale cannot build the T1 turret, so the
        // ten-turret prerequisite fell to one T1 worker, and D-281's 90 s fallback
        // was held by that worker's order for eight minutes while the bank sat full
        // at +1,100 metal (3 of 10 turrets). The early D-281 cluster keeps its
        // turrets-first budget rule.
        const bool stepFunded = completed < required && !cluster.earlyGantry && able
            && Funded(definition, false, true);
        // The block's turrets: every builder that can build one (the construction
        // aircraft above all) drops them, several orders at once, until `block`
        // stand or are ordered. On a rush or a funded step a gantry builder goes to the gantry.
        string turretWhy = "";
        if (completed < block && !((rush || stepFunded) && able)) {
            IUnitTask@ task = SupportOrder(cluster, builder, turret, block, "gantry support turret", turretWhy);
            if (task !is null) return task;
        } else {
            PruneSupport(cluster);
        }
        bool fallback = false;
        if (completed < required && !stepFunded) {
            // D-281's funded fallback: GantryTurretWaitSeconds without turret
            // progress, no frame or worker on its way (under
            // GantrySupportNoFrameSeconds) holding the block, the gantry funded
            // and this builder able to build it
            bool supportFrame = false, supportWorker = false;
            SupportHolds(cluster, supportFrame, supportWorker);
            const bool funded = Funded(definition, false);
            const int waited = (ai.frame - cluster.gantryProgressFrame) / SECOND;
            fallback = GantryMath::CanFallback(ai.frame, cluster.gantryProgressFrame,
                Global::RoleSettings::Tech::GantryTurretWaitSeconds * SECOND, supportFrame, supportWorker, funded, able);
            if (!fallback) {
                string hold = waited < Global::RoleSettings::Tech::GantryTurretWaitSeconds
                    ? "fallback in " + (Global::RoleSettings::Tech::GantryTurretWaitSeconds - waited) + " s"
                    : (supportFrame ? "fallback held by a turret frame" : supportWorker ? "fallback held by a support worker on its way"
                        : !funded ? "fallback not funded (" + FundingNote(definition, false) + ")"
                        : "fallback: " + builder.circuitDef.GetName() + " cannot build the gantry or is under " + int(Global::RoleSettings::Tech::GantryMinimumBuilderPower) + " build power");
                return Null(progress + ": " + turretWhy + "; " + hold);
            }
        }
        if (!builder.circuitDef.CanBuild(definition)) return Null(progress + " stand: " + builder.circuitDef.GetName() + " cannot build " + definition.GetName());
        if (cluster.labTask !is null && !cluster.labTask.IsDead()) {
            if (cluster.labTask.GetUnits().length() < uint(AiMax(1, Global::RoleSettings::Tech::GantryMaximumTaskBuilders))) return cluster.labTask;
            return Null("gantry order has its " + Global::RoleSettings::Tech::GantryMaximumTaskBuilders + " builders (ordered " + (ai.frame - cluster.orderedFrame) / SECOND + " s ago, no frame)");
        }
        @cluster.labTask = null;
        if (cluster.built) {
            cluster.labRes = aiTerrainMgr.ReserveBuilding(definition, cluster.pos, cluster.facing);
            if (cluster.labRes < 0) return Null("rebuild: the gantry's ground could not be re-reserved");
            cluster.built = false; cluster.labSeen = false;
        }
        if (cluster.prebuild) {
            // GantryNanoPrebuildShare: the turrets went up first; the gantry still waits for its own gate
            if (cluster.earlyGantry ? !Ready(definition, builder) : !TechGantryScale::Due())
                return Null("prebuild: " + completed + " turrets stand; the gantry waits for its income gate");
            cluster.prebuild = false;
            GenericHelpers::LogUtil("[TECH][GantryNano] prebuild ends: cluster slot=" + cluster.labRes + " orders its gantry with "
                + completed + " turrets standing at +" + int(Economy::GetMinMetalIncomeLast10s()), 1);
        }
        if (!definition.IsAvailable(ai.frame)) return Null("gantry cap " + definition.maxThisUnit + " reached (count " + definition.count + ")");
        // The early phase rechecks funding at the actual order; support work
        // can have consumed the initial budget since cluster activation.
        if (cluster.earlyGantry && (!Funded(definition, FundsOpeningUnit(), true)
            || !ReachableBattlefield(cluster.pos, cluster.facing)
            || TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0 || TechHeavyRush::Pending())) return Null("early admission: funding, battlefield path or a rush commitment");
        IUnitTask@ task = TechFactories::OrderPinned(builder, Task::BuildType::FACTORY, definition,
            cluster.labRes, stepFunded ? "gantry (funded by the income step, " + completed + " of " + block + " turrets stand; D-364)"
                : fallback ? "gantry (funded missing-turret-builder fallback)"
                : completed < block ? "gantry (t3rush: its turrets go up beside the frame)" : "gantry (supported cluster)");
        if (task !is null) {
            @cluster.labTask = task; cluster.orderedFrame = ai.frame;
            cluster.gantryFallback = fallback || stepFunded || completed < block;   // INV-045: ordered short of its block on purpose
            return task;
        }
        return Null("gantry slot " + cluster.labRes + " refused (state " + aiTerrainMgr.GetReservationState(cluster.labRes) + ")");
    }
    // A budgeted gantry bootstrap is an explicit exception to discretionary
    // forward-builder recall. Match the live task/target, never a unit type or
    // an entire region. Used by both periodic and callback recall paths.
    bool OwnsWork(CCircuitUnit@ builder) {
        if (!RecoveryEnabled() || builder is null || builder.task is null) return false;
        IBuilderTask@ task = cast<IBuilderTask>(builder.task);
        if (task is null || task.IsDead()) return false;
        for (uint index = 0; index < TechFactories::clusters.length(); ++index) {
            TechFactories::Cluster@ cluster = TechFactories::clusters[index];
            if (cluster.ahead || cluster.tier < 3 || cluster.labRes < 0) continue;
            if (task is cluster.labTask || OwnsSupport(cluster, task)) return true;
            if (task.target !is null && task.target.GetBuildProgress() < 1.0f) {
                if (task.target.id == cluster.labId) return true;
                for (uint slot = 0; slot < cluster.turretPos.length(); ++slot)
                    if (MapHelpers::SqDist(task.target.GetPos(ai.frame), cluster.turretPos[slot])
                        < SQUARE_SIZE * SQUARE_SIZE) return true;
            }
        }
        return false;
    }
    // Event-time diagnostic provenance, O(clusters), no per-frame census.
    // The early phase deliberately permits this factory's existing production
    // before the ordinary +500 gate. Gifts and unrelated/rebuilt producers
    // cannot inherit its admission just by sharing a unit definition.
    bool IsAdmittedProduction(CCircuitUnit@ product) {
        if (!EarlyEnabled() || product is null || product.GetProducerId() < 0) return false;
        for (uint index = 0; index < TechFactories::clusters.length(); ++index) {
            TechFactories::Cluster@ cluster = TechFactories::clusters[index];
            if (GantryMath::AdmittedProduct(true, cluster.earlyGantry && cluster.tier >= 3,
                product.GetProducerId(), cluster.labId, product.GetProductionFrame(), cluster.orderedFrame)) return true;
        }
        return false;
    }
    IUnitTask@ SupportWork(CCircuitUnit@ builder) {
        // D-364: the heavy rush no longer holds the open gantry cluster's turrets either
        if (!RecoveryEnabled() || TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0) return null;
        TechFactories::Cluster@ cluster = TechFactories::ExistingGantry();
        if (cluster is null) {
            // the t3rush gantry stands: its turrets keep climbing (owner, 2026-10-18)
            if (t3Cluster is null || t3Cluster.labRes < 0) return null;
            return T3RushTurret(t3Cluster, builder, TechFactories::LabAt(t3Cluster));
        }
        return Work(cluster, ai.GetCircuitDef(cluster.defName), builder);
    }
}

// D-287 (owner): Marauder-class units (armmar, corshiva, legjav) belong to the
// early T3 window - rushes and amphibious ambushes. After a latched "late"
// point the gantries build the terrain's heavy instead: the land heavy (Thor)
// on a land map, the amphibious heavy (Titan) when the start is land-locked or
// the survey found an assault beach front. TECH only; every gate is O(1) and
// reads cached state (no unit scan, no per-ask allocation).
namespace TechHeavyChoice {
    const string LateKey = "tech.heavy.late";
    const string MassOpenKey = "tech.heavy.mass.open";
    const string MassBaseKey = "tech.heavy.mass.base";
    const string MassClosedKey = "tech.heavy.mass.closed";
    int lateFrame = -1;          // persisted: the frame the late latch closed the Marauder window
    int rushAdmitUntil = -1;     // the t3rush opening (RoleTech::Tech_T3RushProduce) ordered a Marauder-class unit until this frame
    int massOpen = -1, massBase = 0, massClosed = -1;   // persisted: the optional single late mass batch
    bool loaded = false;
    array<string> cached;        // reused candidate list; rebuilt only when side or terrain changes
    string cachedSide;
    int cachedTerrain = -1;      // 0 land, 1 amphibious
    bool cachedRotates = true;   // false for a HeavyMoated<Side> list: always its first buildable unit

    bool Enabled() {
        return Global::AISettings::Role == AiRole::TECH && Global::RoleSettings::Tech::HeavyChoiceEnabled;
    }
    void Load() {
        if (loaded) return;
        loaded = true;
        lateFrame = aiTerrainMgr.GetLayoutInt(LateKey, -1);
        massOpen = aiTerrainMgr.GetLayoutInt(MassOpenKey, -1);
        massBase = aiTerrainMgr.GetLayoutInt(MassBaseKey, 0);
        massClosed = aiTerrainMgr.GetLayoutInt(MassClosedKey, -1);
    }
    bool Late() {
        if (!Enabled()) return false;
        Load();
        return lateFrame >= 0;
    }
    // StrategicSites recomputes assaultBeaches only on a lane recalculation.
    bool Amphibious() {
        return Global::Map::LandLocked
            || StrategicSites::assaultBeaches >= Global::RoleSettings::Tech::HeavyAmphibiousMinBeaches;
    }
    string Terrain() { return (StrategicSites::Moated() ? "moated " : "") + (Amphibious() ? "amphibious" : "land"); }
    bool IsMarauderClass(const string& in name) {
        return name == "armmar" || name == "corshiva" || name == "legjav";
    }
    // False only for a late TECH: AIR (which shares AmphibiousOps) is unchanged.
    bool MarauderAllowed() { return !Late() && !HasPair(Global::AISettings::Side); }   // owner, 2026-10-26: a set pair from the first unit

    // 1 Hz from Tech_EconomyUpdate. O(1): one ring-buffer minimum read; does
    // nothing once latched (the latch never re-opens).
    void Tick() {
        if (!Enabled() || Late()) return;
        const bool byTime = ai.frame >= Global::RoleSettings::Tech::HeavyLateMinutes * MINUTE;
        const float mi = Economy::GetMinMetalIncomeLast10s();
        const bool byIncome = Economy::IncomeWindowReady() && mi >= Global::RoleSettings::Tech::HeavyLateMetalIncome;
        if (!byTime && !byIncome) return;
        lateFrame = ai.frame;
        aiTerrainMgr.SetLayoutInt(LateKey, lateFrame);
        GenericHelpers::LogUtil("[TECH][Heavy] late latched frame=" + ai.frame + " mi=" + int(mi)
            + " reason=" + (byTime ? "time" : "income") + " terrain=" + Terrain()
            + " assaultBeaches=" + StrategicSites::assaultBeaches + "; Marauder-class production closed", 1);
    }

    // HeavyPair<Side> (owner, 2026-10-26): a fixed pair is set for this side
    bool HasPair(const string& in side) {
        if (!Enabled()) return false;
        if (side == "cortex") return Global::RoleSettings::Tech::HeavyPairCortex.length() > 0;
        if (side == "legion") return Global::RoleSettings::Tech::HeavyPairLegion.length() > 0;
        return Global::RoleSettings::Tech::HeavyPairArmada.length() > 0;
    }
    // Ordered candidates for this side and terrain: the preferred heavy, then
    // the other. Each must still pass the gantry's CanBuild and the cap (a map
    // cap such as armthor = 0 falls through to the next) in EnqueueGantryBatchFrom.
    array<string>@ Candidates(const string& in side) {
        // a set HeavyPair<Side> splits on the moat (no land route to the enemy), the
        // terrain pair on the amphibious test
        const int terrain = HasPair(side) ? (StrategicSites::Moated() ? 1 : 0) : (Amphibious() ? 1 : 0);
        if (terrain != cachedTerrain || side != cachedSide) {
            cachedTerrain = terrain; cachedSide = side;
            string land = Global::RoleSettings::Tech::HeavyLandArmada, amph = Global::RoleSettings::Tech::HeavyAmphArmada;
            if (side == "cortex") { land = Global::RoleSettings::Tech::HeavyLandCortex; amph = Global::RoleSettings::Tech::HeavyAmphCortex; }
            else if (side == "legion") { land = Global::RoleSettings::Tech::HeavyLandLegion; amph = Global::RoleSettings::Tech::HeavyAmphLegion; }
            array<string> pair = Global::RoleSettings::Tech::HeavyPairArmada;
            array<string> moatedList = Global::RoleSettings::Tech::HeavyMoatedArmada;
            if (side == "cortex") { pair = Global::RoleSettings::Tech::HeavyPairCortex; moatedList = Global::RoleSettings::Tech::HeavyMoatedCortex; }
            else if (side == "legion") { pair = Global::RoleSettings::Tech::HeavyPairLegion; moatedList = Global::RoleSettings::Tech::HeavyMoatedLegion; }
            cached.resize(0);
            cachedRotates = true;
            if (pair.length() > 0 && terrain == 1 && moatedList.length() > 0) {
                // HeavyMoated<Side> (owner, 2026-10-27): a moated start, in priority order (Armada: Thor)
                cachedRotates = false;
                for (uint i = 0; i < moatedList.length(); ++i)
                    if (moatedList[i].length() > 0 && cached.find(moatedList[i]) < 0) cached.insertLast(moatedList[i]);
            } else if (pair.length() > 0) {
                // HeavyPair<Side> (owner, 2026-10-26): the pair on a map with a land route; a
                // moated start without HeavyMoated<Side> builds only the pair's first unit.
                // owner, 2026-11-07: a unit may repeat in the rotation (Titan, Thor, Titan, Vanguard)
                for (uint i = 0; i < pair.length(); ++i) {
                    if (pair[i].length() == 0) continue;
                    cached.insertLast(pair[i]);
                    if (terrain == 1) break;
                }
            } else {
                const string first = terrain == 1 ? amph : land, second = terrain == 1 ? land : amph;
                if (first.length() > 0) cached.insertLast(first);
                if (second.length() > 0 && second != first) cached.insertLast(second);
            }
        }
        return @cached;
    }
    // HeavyAlternate (owner, 2026-10-22): each batch starts with the unit after the one the
    // gantry built last, wrapping round (Thor, Titan, Vanguard, Thor ...; a pair alternates),
    // land and amphibious alike. The units after it are still the fallback when it cannot be
    // built. A HeavyMoated<Side> list never rotates. Candidates() itself stays unchanged: the
    // transport check reads it.
    array<string> alternated;    // reused ordering for LateBatch
    // owner, 2026-10-26: per gantry, so each gantry starts with the pair's first unit and
    // rotates on its own (one AI-wide memory left one gantry on Titans and the next on Thors)
    // owner, 2026-11-07: the rotation may repeat a unit (Titan, Thor, Titan, Vanguard), so the
    // gantry's place is kept as a list position, not a unit name
    dictionary lastBatchPos;     // gantry id -> list position its last successful late batch built
    int batchStart = 0;          // list position of BatchOrder()'s first entry, read by LateBatch
    bool batchRotated = false;   // BatchOrder() returned a rotation (positions are tracked)
    array<string>@ BatchOrder(const string& in side, int gantryId) {
        array<string>@ c = Candidates(side);
        batchStart = 0;
        batchRotated = Global::RoleSettings::Tech::HeavyAlternate && cachedRotates && c.length() >= 2;
        if (!batchRotated) return @c;
        int at = -1;
        if (!lastBatchPos.get("" + gantryId, at) || at < 0 || uint(at) >= c.length()) at = -1;   // a new gantry: the first
        batchStart = int((uint(at + 1)) % c.length());
        if (batchStart == 0) return @c;
        alternated.resize(0);
        for (uint i = 0; i < c.length(); ++i) alternated.insertLast(c[(uint(batchStart) + i) % c.length()]);
        return @alternated;
    }
    // One level-1 line per batch (one batch per gantry ask, five units each).
    IUnitTask@ LateBatch(CCircuitUnit@ gantry, const string& in side, int count) {
        IUnitTask@ task = Factory::EnqueueGantryBatchFrom(gantry, BatchOrder(side, gantry.id), count, Task::Priority::HIGH);
        if (task !is null && batchRotated && Factory::lastGantryBatchIndex >= 0)
            lastBatchPos.set("" + gantry.id, int((uint(batchStart + Factory::lastGantryBatchIndex)) % Candidates(side).length()));
        if (task !is null)
            GenericHelpers::LogUtil("[TECH][Heavy] batch side=" + side + " terrain=" + Terrain()
                + " unit=" + Factory::lastGantryBatchUnit + " gantry=" + gantry.circuitDef.GetName() + " " + gantry.id + " x" + count, 1);
        return task;
    }

    // The owner's "very large numbers" exception, off by default
    // (LateMarauderMassBatch = 0): once, on an amphibious map, a late batch of N
    // Marauders. Returns the recruit limit for AmphibiousOps::Produce, 0 = none.
    // Losses before the batch completes are refilled (the base is the count at
    // opening); the window closes for good once the count reaches the limit.
    int MassBatchLimit(CCircuitDef@ marauder) {
        const int mass = Global::RoleSettings::Tech::LateMarauderMassBatch;
        if (marauder is null || mass <= 0) return 0;
        Load();
        if (massClosed >= 0 || !Amphibious()) return 0;
        if (massOpen < 0) {
            massOpen = ai.frame; massBase = marauder.count;
            aiTerrainMgr.SetLayoutInt(MassOpenKey, massOpen);
            aiTerrainMgr.SetLayoutInt(MassBaseKey, massBase);
            GenericHelpers::LogUtil("[TECH][Heavy] late Marauder mass batch opened n=" + mass + " base=" + massBase, 1);
        }
        const int limit = massBase + mass;
        if (marauder.count >= limit) {
            massClosed = ai.frame;
            aiTerrainMgr.SetLayoutInt(MassClosedKey, massClosed);
            GenericHelpers::LogUtil("[TECH][Heavy] late Marauder mass batch closed count=" + marauder.count, 1);
            return 0;
        }
        return limit;
    }
    bool MassAdmitted(int created) {
        return massOpen >= 0 && created >= massOpen && (massClosed < 0 || created <= massClosed);
    }

    // INV-198, event time from Invariants::OnUnitAdded: O(1) per unit added,
    // the gantry lookup only for a Marauder-class unit after the latch.
    void CheckProduct(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null || !Late()) return;
        const string name = unit.circuitDef.GetName();
        if (!IsMarauderClass(name) || unit.GetProducerId() < 0) return;   // gifts have no local producer
        CCircuitUnit@ producer = ai.GetTeamUnit(unit.GetProducerId());
        if (producer is null || producer.circuitDef is null || !UnitHelpers::IsGantryLab(producer.circuitDef.GetName())) return;
        const int created = unit.GetProductionFrame();
        // Started inside the early window, or a recruit enqueued before the
        // latch that the factory picked up just after it (no recruit is
        // cancelled at the latch; one factory pass is well under 30 s).
        if (created >= 0 && created < lateFrame + 30 * SECOND) return;
        if (MassAdmitted(created)) return;
        if (created >= 0 && created <= rushAdmitUntil) return;   // owner, 2026-10-25: the t3rush opening goes first, latch or not
        Invariants::Violation("INV-198", name, "late TECH gantry " + producer.circuitDef.GetName() + " produced Marauder-class "
            + name + " " + unit.id + " created=" + created + " late=" + lateFrame);
    }
}

// D-288 (owner): the first gantry at GantryScaleFirstMetal (t3rush:
// GantryScaleFirstMetalT3Rush); owner 2026-11-19: with n gantries had, the next at
// GantryScaleBaseMetal + GantryScaleExtraMetal x n (550, 700, 850), at most GantryScaleMax (4).
// The single owner of TECH's gantry target, cap and due flag; rule
// gantry.scale and the legacy T2 rung only read Due(). Every other gantry path
// (D-281 early gantry, chain steps, cluster recovery) counts toward Have().
namespace TechGantryScale {
    const string TargetKey = "tech.gantry.target";
    int highWater = 0;           // persisted target: gantries the best income so far allowed, capped, never lowered
    bool loaded = false, due = false, capRaised = false;
    bool prebuild = false;       // GantryNanoPrebuildShare: the next gantry's block may go up ahead of its step
    int have = 0, mapCeiling = -1;
    int dueSince = -1, progressFrame = -1, lastHave = -1, lastOpen = -1, lastTurretProgress = -1;
    int lastLogTarget = -1, lastLogHave = -1;
    bool lastLogDue = false;
    string lastReason = "none";
    CCircuitDef@ landDef;
    CCircuitDef@ waterDef;

    bool Enabled() {
        return Global::AISettings::Role == AiRole::TECH && Global::RoleSettings::Tech::GantryScaleEnabled;
    }
    void Load() {
        if (loaded) return;
        loaded = true;
        highWater = AiMax(0, aiTerrainMgr.GetLayoutInt(TargetKey, 0));
        const string side = Global::AISettings::Side;
        @landDef = ai.GetCircuitDef(UnitHelpers::GetLandGantryForSide(side));
        @waterDef = ai.GetCircuitDef(side == "cortex" ? "corgantuw" : (side == "legion" ? "leggantuw" : "armshltxuw"));
        // A map limit on the gantry is a ceiling this policy never raises past.
        int cap = -1;
        if (landDef !is null && Global::Map::MergedUnitLimits.get(landDef.GetName(), cap)) mapCeiling = cap;
    }
    bool Due() { return Enabled() && due; }
    bool PrebuildDue() { return Enabled() && prebuild && !due; }

    // The first gantry's income: GantryScaleFirstMetal, or on the t3rush plan
    // GantryScaleFirstMetalT3Rush (owner, 2026-10-22) (0 = the base), never
    // above the base.
    float FirstMetal(float base) {
        const float first = TechPlan::plan == "t3rush" ? Global::RoleSettings::Tech::GantryScaleFirstMetalT3Rush
            : Global::RoleSettings::Tech::GantryScaleFirstMetal;
        if (first <= 0.0f) return base;
        return AiMin(first, base);
    }
    // Owner 2026-11-19: the income that orders the next gantry with `n` already had:
    // the first at FirstMetal(), then GantryScaleBaseMetal + GantryScaleExtraMetal x n
    // (second 550, third 700, fourth 850).
    float GateFor(int n) {
        const float base = AiMax(1.0f, Global::RoleSettings::Tech::GantryScaleBaseMetal);
        if (n <= 0) return FirstMetal(base);
        return base + AiMax(0.0f, Global::RoleSettings::Tech::GantryScaleExtraMetal) * float(n);
    }
    // The per-AI ceiling: GantryScaleMax (owner 2026-11-19: 4), and a map limit under it.
    int Ceiling() {
        const int top = AiMax(0, Global::RoleSettings::Tech::GantryScaleMax);
        return mapCeiling >= 0 ? AiMin(top, mapCeiling) : top;
    }

    // Standing gantries and frames (def.count counts frames), plus land orders
    // not framed yet. O(clusters); the cluster list is a few tiers x a few
    // clusters (well under 20), script reads only.
    int Have(int &out openClusters, int &out turretProgress) {
        int n = (landDef is null ? 0 : landDef.count) + (waterDef is null ? 0 : waterDef.count);
        int ordered = 0;
        openClusters = 0; turretProgress = -1;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i) {
            TechFactories::Cluster@ c = TechFactories::clusters[i];
            if (c.ahead || c.tier < 3 || c.labRes < 0) continue;
            ++openClusters;
            turretProgress = AiMax(turretProgress, c.gantryProgressFrame);
            if (c.labTask is null || c.labTask.IsDead()) continue;
            IBuilderTask@ order = cast<IBuilderTask>(c.labTask);
            if (order !is null && order.target is null) ++ordered;
        }
        // A legacy (layout off) order: Builder's flag, with no frame of it yet
        if (ordered == 0 && Builder::LandGantryQueuedCount > 0 && landDef !is null
            && aiBuilderMgr.GetUnfinishedCount(landDef) == 0) ordered = 1;
        return n + ordered;
    }
    // Event-driven in effect: writes only when the wanted cap is above the
    // current one (the target rose, or a load restored it). Water gantries
    // stay TechHarbour's (D-121): counted in Have(), their cap untouched.
    void RaiseCaps() {
        int wanted = highWater;
        if (prebuild && !due) wanted = AiMax(wanted, have + 1);   // the prebuild's cluster plans under the cap; its order waits for Due()
        wanted = AiMin(wanted, Ceiling());
        if (landDef is null || landDef.maxThisUnit >= wanted) return;
        if (capRaised)
            Invariants::Violation("INV-199", "cap", landDef.GetName() + " cap " + landDef.maxThisUnit
                + " fell below the gantry target " + wanted + " (another writer lowered it)");
        landDef.maxThisUnit = wanted;
        capRaised = true;
    }

    // 1 Hz from Tech_EconomyUpdate. O(clusters) + O(1) economy reads.
    void Tick() {
        if (!Enabled()) { due = false; return; }
        Load();
        if (landDef is null || !Economy::IncomeWindowReady()) { due = false; return; }
        const float mi = Economy::GetMinMetalIncomeLast10s();   // 10 s minimum: a spike never raises the target
        // Owner 2026-11-19: gantry k+1 at GateFor(k) (first at FirstMetal(), then 400 + 150 x k), at most Ceiling()
        const int ceiling = Ceiling();
        int raw = 0;
        while (raw < ceiling && mi >= GateFor(raw)) ++raw;
        if (raw > highWater) {
            highWater = raw;
            aiTerrainMgr.SetLayoutInt(TargetKey, highWater);
        }
        RaiseCaps();
        int openClusters = 0, turretProgress = -1;
        have = Have(openClusters, turretProgress);
        // Progress for INV-199: a gantry framed/lost, a cluster opened, a turret finished
        if (have != lastHave || openClusters != lastOpen || turretProgress > lastTurretProgress) progressFrame = ai.frame;
        lastHave = have; lastOpen = openClusters; lastTurretProgress = AiMax(lastTurretProgress, turretProgress);
        const bool energyOk = Global::RoleSettings::Tech::GantryScaleEnergyFloor <= 0.0f
            || Economy::GetMinEnergyIncomeLast10s() >= Global::RoleSettings::Tech::GantryScaleEnergyFloor;
        // D-364: only the nuke commitment blocks the step gantry (the chain on its
        // silo, then the bounded first-stockpile window). The heavy rush used to
        // block it too, and its finite batch waits for FRONT recipients it may never
        // get: played, a T3-plan TECH with the heavy strategy rolled sat at a full
        // bank from +560 to +600 metal for twenty minutes, `blocked=rush`, no gantry.
        const bool blocked = TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0;
        // Owner 2026-11-19: the next order needs its gate right now (no drop share); the
        // high-water target only keeps the cap from falling, it never cancels work.
        const bool newDue = have < ceiling && energyOk && !blocked && mi >= GateFor(have);
        if (newDue && !due) { dueSince = ai.frame; progressFrame = ai.frame; }
        due = newDue;
        // GantryNanoPrebuildShare: the next step's turret block opens from this share of its income
        const float share = Global::RoleSettings::Tech::GantryNanoPrebuildShare;
        // (the t3rush plan's first gantry at GantryScaleFirstMetalT3Rush too: played, its order comes from
        // gantry.scale at +175 before the chain's earlygantry step asks)
        const bool newPrebuild = share > 0.0f && !due && !blocked && energyOk && have < ceiling;
        const float prebuildAt = share * GateFor(have);
        if (newPrebuild && mi >= prebuildAt && !prebuild)
            GenericHelpers::LogUtil("[TECH][GantryScale] prebuild due: mi=" + int(mi) + " >= " + int(prebuildAt) + " (have=" + have + ")", 1);
        prebuild = newPrebuild && mi >= prebuildAt;
        if (prebuild) RaiseCaps();
        if (highWater != lastLogTarget || have != lastLogHave || due != lastLogDue) {
            lastLogTarget = highWater; lastLogHave = have; lastLogDue = due;
            GenericHelpers::LogUtil("[TECH][GantryScale] target=" + highWater + " have=" + have + " mi=" + int(mi)
                + " cap=" + landDef.maxThisUnit + " due=" + (due ? 1 : 0)
                + (blocked ? " blocked=rush" : "") + (energyOk ? "" : " blocked=energy"), 1);
        }
    }

    // The act of rule gantry.scale (and the legacy T2 rung): the front T3
    // cluster through TechFactories::Route (MayPlan: cap + 120 s gantry
    // cooldown, failed-search memo), else the legacy placement with the layout
    // off. The cluster's turrets and order are TechGantry::Work's.
    int nextLogFrame = 0;   // own limiter: must not starve TechGantry::Waiting's early-gantry lines
    // The team's unit count against its engine limit. Only on a null path about
    // to be logged (30 s) or reported (INV-199): GetOwnedUnitIds allocates an
    // array of N ids, never per ask or per frame. Played evidence (D-288): a
    // fixture-economy run sat at 1838 of its limit from 27 min, no structure
    // of ours finished after that, and the gantry cluster could not frame.
    string UnitBudget() {
        const int limit = aiEconomyMgr.GetEffectiveUnitLimit();
        const int units = ai.GetOwnedUnitIds().length();
        return "units " + units + "/" + limit + (limit > 0 && units >= limit - 2 ? " UNIT LIMIT" : "");
    }
    // Owner 2026-11-29: TECH gantry site clearing (FrontGantryClear, shared with FRONT). A round running: this
    // builder reclaims a blocker near it (or holds); a cleared site ready: the gantry is ordered there, as FRONT's
    // ladder orders it; the order out: builders join it. noSite: TechFactories::Plan found no cluster site, so a
    // round may start. Every unit is read again by id after an Enqueue.
    IUnitTask@ ClearedSite(CCircuitUnit@ builder, bool noSite) {
        if (!FrontGantryClear::On() || builder is null || landDef is null) return null;
        const int id = builder.id;
        IUnitTask@ live = FrontGantryClear::LiveOrder();
        if (live !is null) {
            if (live is builder.task) return live;
            return (live.GetUnits().length() < uint(AiMax(1, Global::RoleSettings::Tech::GantryMaximumTaskBuilders))) ? live : null;
        }
        AIFloat3 site;
        int f = 0;
        const int st = FrontGantryClear::Pending(landDef, site, f);
        if (st == 1) {
            lastReason = "clearing a gantry site at (" + int(site.x) + "," + int(site.z) + ")";
            return FrontGantryClear::BuilderTask(builder);
        }
        if (st == 2) {
            if (!landDef.IsAvailable(ai.frame)) { lastReason = "cleared site ready, gantry cap " + landDef.maxThisUnit; return null; }
            IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, landDef, site, landDef, SQUARE_SIZE * 4, false, true, 600 * SECOND));
            if (t is null || t.IsDead()) {
                FrontGantryClear::OrderFailed();
                lastReason = "cleared site " + int(site.x) + "," + int(site.z) + ": order refused";
                return null;
            }
            IBuilderTask@ gbt = cast<IBuilderTask>(t);
            if (gbt !is null) gbt.canAutoAbort = false;   // as FRONT's: native's unlogged auto-aborts killed such orders
            Builder::MarkGantryEnqueued();
            FrontGantryClear::Ordered(t);
            GenericHelpers::LogUtil("[TECH][GantryScale] gantry " + landDef.GetName() + " ordered at cleared site ("
                + int(site.x) + "," + int(site.z) + ") facing " + f + " (have=" + have + " target=" + highWater + ")", 1);
            @builder = ai.GetTeamUnit(id);   // Enqueue may dispatch callbacks
            return ai.IsOwnedUnit(builder) ? t : null;
        }
        if (!noSite || !Global::Map::HasStart) return null;
        const AIFloat3 centre(float(aiTerrainMgr.GetTerrainWidth()) * 0.5f, 0.0f, float(aiTerrainMgr.GetTerrainHeight()) * 0.5f);
        if (!FrontGantryClear::Try(landDef, LayoutHelpers::FacingToward(Global::Map::StartPos, centre))) return null;
        lastReason = "clearing a gantry site";
        @builder = ai.GetTeamUnit(id);
        return ai.IsOwnedUnit(builder) ? FrontGantryClear::BuilderTask(builder) : null;
    }

    IUnitTask@ Work(CCircuitUnit@ builder) {
        if ((!Due() && !PrebuildDue()) || builder is null || landDef is null) return null;
        if (Due()) {
            // a clearing round or its order first (owner 2026-11-29)
            const int bid = builder.id;
            IUnitTask@ cleared = ClearedSite(builder, false);
            if (cleared !is null) return cleared;
            @builder = ai.GetTeamUnit(bid);
            if (!ai.IsOwnedUnit(builder)) return null;
        }
        bool routed = false;
        TechGantry::why = "none";
        TechGantry::prebuildOpen = !Due();
        IUnitTask@ task = TechFactories::Route(landDef.GetName(), builder, routed);
        TechGantry::prebuildOpen = false;
        if (!Due()) return task;   // a prebuild never falls to the legacy placement or the waiting line
        if (task !is null) return task;
        if (routed) {
            // Route found or opened a cluster and TechGantry::Work refused:
            // its reason. No cluster at all: the cap, the 120 s gantry
            // cooldown (MayPlan) or no site between the front shares.
            if (TechGantry::why != "none") lastReason = TechGantry::why;
            else if (TechFactories::ExistingGantry(landDef.GetName()) !is null) lastReason = "cluster not ready (relocating a blocked slot)";
            else if (!landDef.IsAvailable(ai.frame)) lastReason = "gantry cap " + landDef.maxThisUnit + " reached (count " + landDef.count + ")";
            else if (!Builder::IsGantryOffCooldown()) lastReason = "gantry cooldown";
            else {
                lastReason = "no cluster site (TechFactories::Plan found no spot)";
                // owner 2026-11-29: the nearest site only our own and allied clearable structures block is cleared
                const int bid = builder.id;
                IUnitTask@ cleared = ClearedSite(builder, true);
                if (cleared !is null) return cleared;
                @builder = ai.GetTeamUnit(bid);
                if (!ai.IsOwnedUnit(builder)) return null;
            }
        } else {
            @task = Builder::EnqueueLandGantry(Global::AISettings::Side);
            if (task !is null) return task;
            lastReason = !Builder::IsGantryOffCooldown() ? "legacy placement: gantry cooldown"
                : !landDef.IsAvailable(ai.frame) ? "legacy placement: gantry cap " + landDef.maxThisUnit + " reached" : "legacy placement refused";
        }
        if (ai.frame >= nextLogFrame) {
            nextLogFrame = ai.frame + Global::RoleSettings::Tech::GantryLogIntervalSeconds * SECOND;
            GenericHelpers::LogUtil("[TECH][GantryScale] waiting: " + lastReason + " (have=" + have + " target=" + highWater
                + " builder=" + builder.circuitDef.GetName() + " " + builder.id + ", " + UnitBudget() + ")", 1);
        }
        return null;
    }

    // INV-199 from Invariants::Tick (1 Hz), O(1) until the grace expires;
    // the violation line names the single blocking reason and the unit budget.
    void Check() {
        if (!Due()) return;
        const int since = AiMax(dueSince, progressFrame);
        // "none": Work never ran, so no T2 constructor reached gantry.scale (played 11-17, every one was
        // held by a row above it); the gantry crew's state says why
        const string last = lastReason == "none" ? "no T2 constructor reached gantry.scale (" + TechGantryCrew::Status() + ")" : lastReason;
        if (ai.frame - since > Global::RoleSettings::Tech::GantryScaleGraceSeconds * SECOND)
            Invariants::Violation("INV-199", "due", "gantry due " + ((ai.frame - since) / SECOND) + " s without progress: have="
                + have + " target=" + highWater + " cap=" + landDef.maxThisUnit + " " + UnitBudget() + " last=" + last);
    }
}

// Gantry crew (owner, 2026-11-17). Played Plains and Passes 11-17 (team 8, Armada TECH): the gantry was
// due from +421 metal for 7+ minutes with two T3 clusters held since minute 1, and no order ever went out:
// rule gantry.scale is CON_T2 and every T2 constructor was held by something asked first (the converter
// seat, mex upgraders, engineering.front, the lolcannon crew, the D-107 air constructors); the rest had
// been donated to FRONTs. While a gantry is due, one T2 constructor that can build it is the
// gantry's: a free one is claimed at its next ask once the gantry has been due GantryCrewClaimSeconds,
// and if none came by GantryCrewRecruitSeconds a T2 bot/vehicle lab builds one (kept from donation).
// The crew runs TechGantryScale::Work first at every ask, helps our gantry frame until it stands, and is
// released when no gantry is due and none is going up. One unit id, O(1) per builder ask; the cluster
// lookups are TechGantryScale's own (O(clusters), a handful).
// Air first (owner, 2026-11-29; played Scylla laptop 11-29, team 8: due from 24:56, the one corack built for it
// at 43:19 was taken 15 s later by the lolcannon; a T2 bot walking to the site is the slow part):
//   - a T2 air constructor that asks while the gantry is due is claimed at once (no GantryCrewClaimSeconds wait);
//   - a land crew still more than GantryCrewAirSwapElmos from the site gives way to an asking air constructor;
//   - up to GantryAirHelpers more free T2 air constructors join the gantry order or its frame (repair);
//   - the lab's recruit is built over the T2 constructor cap (GantryCrewOverCap), and the crew, its helpers and
//     the recruit in flight are never taken by the lolcannon crews (Holds).
// Every unit is read again by id after an Enqueue; the helper list is ids only, pruned at each ask.
namespace TechGantryCrew {
    int crewId = -1;
    array<int> airHelpers;       // T2 air constructors helping the gantry order / frame (owner 2026-11-29)
    IUnitTask@ recruit = null;
    int recruitFrame = -1;       // frame our lab order went out (-1: none)
    string recruitName = "";     // what it builds: only that kind joins as "built for it"
    int lastLog = -100000;

    bool On() {
        return Global::AISettings::Role == AiRole::TECH && Global::RoleSettings::Tech::GantryCrewEnabled
            && TechGantryScale::Enabled();
    }
    // The gantry has been due at least `seconds`
    bool DueFor(int seconds) {
        return TechGantryScale::Due() && TechGantryScale::dueSince >= 0
            && ai.frame - TechGantryScale::dueSince >= seconds * SECOND;
    }
    // A T2 constructor (land or air) that can build our land gantry. Air ones count too (played s2 11-17: a
    // TECH with 60 armaca and no free armack); the two D-107 dedicated air constructors never.
    bool IsT2Builder(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || UnitHelpers::IsCommander(u.circuitDef)) return false;
        if (UnitHelpers::GetConstructorTier(u.circuitDef) != 2 || TechBuild::IsDedicatedAirCon(u)) return false;
        // Bismuth Valley 11-24 team 8: the growth AFUS worker (the only T2 constructor on it) was taken at
        // 32:13 on its way to the frame; no AFUS for 8 min. The growth seats stay on the energy.
        if (TechGrowth::Dedicated(u)) return false;
        if ((Builder::primaryT2AirConstructor !is null && Builder::primaryT2AirConstructor.id == u.id)
            || (Builder::secondaryT2AirConstructor !is null && Builder::secondaryT2AirConstructor.id == u.id)) return false;
        CCircuitDef@ gantry = TechGantryScale::landDef;
        return gantry !is null && u.circuitDef.CanBuild(gantry)
            && u.circuitDef.GetBuildSpeed() >= Global::RoleSettings::Tech::GantryMinimumBuilderPower;
    }
    // Held by a program that owns it outright (another crew, a gift, a dedicated job)
    bool OwnedElsewhere(CCircuitUnit@ u) {
        const int id = u.id;
        return EarlyMexUpgraders::IsClaimed(id) || TechAirSquads::Owns(id) || LolCannon::IsCrew(id) || LrpcBlock::IsCrew(id)
            || TechAirFoundry::Owns(id) || TechFlank::Owns(u) || CommanderGroup::Owns(id)
            || Team::Ferry::IsGift(id) || Team::Recovery::IsGift(id);
    }
    bool Steered(IUnitTask@ t) {
        return t !is null && !t.IsDead() && (t.IsExternalControlled() || t.GetType() == int(Task::Type::PLAYER)
            || t.GetType() == int(Task::Type::RETREAT));
    }
    // On a frame going up (any structure): never pulled off it, the next ask after it decides
    bool OnFrame(CCircuitUnit@ u) {
        IBuilderTask@ b = (u.task is null) ? null : cast<IBuilderTask>(u.task);
        return b !is null && !b.IsDead() && b.target !is null && b.target.GetBuildProgress() < 1.0f;
    }
    bool IsAirBuilder(CCircuitUnit@ u) {
        return u !is null && u.circuitDef !is null && TechBuild::IsT2AirCon(u) && IsT2Builder(u);
    }
    // The crew, a helper, or the recruit our lab is building for it: never another program's crew (lolcannon.as)
    bool Holds(CCircuitUnit@ u) {
        if (!On() || u is null || u.circuitDef is null) return false;
        if (u.id == crewId || airHelpers.find(u.id) >= 0) return true;
        return recruitFrame >= 0 && TechGantryScale::Due() && u.circuitDef.GetName() == recruitName
            && (crewId < 0 || ai.GetTeamUnit(crewId) is null);
    }
    // Where the due gantry goes: its frame, else the activated T3 cluster's site, else the nearest held one.
    // O(clusters).
    bool SitePos(AIFloat3 &out p) {
        CCircuitUnit@ frame = Frame();
        if (frame !is null) { p = frame.GetPos(ai.frame); return true; }
        bool any = false;
        float best = 1.0e30f;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i) {
            TechFactories::Cluster@ c = TechFactories::clusters[i];
            if (c.tier < 3 || c.labRes < 0 || TechFactories::LabAt(c) !is null) continue;
            if (!c.ahead) { p = c.pos; return true; }
            const float d = c.pos.SqDistance2D(Global::Map::StartPos);
            if (d < best) { best = d; p = c.pos; any = true; }
        }
        return any;
    }
    void DropHelper(int id) {
        const int k = airHelpers.find(id);
        if (k >= 0) airHelpers.removeAt(uint(k));
    }
    // A free T2 air constructor (not the crew) helps the gantry order or frame, up to GantryAirHelpers of them
    IUnitTask@ AirHelp(CCircuitUnit@ u) {
        const int want = Global::RoleSettings::Tech::GantryAirHelpers;
        if (want <= 0 || u is null || u.id == crewId || !IsAirBuilder(u)) return null;
        for (int i = int(airHelpers.length()) - 1; i >= 0; --i) {
            CCircuitUnit@ h = ai.GetTeamUnit(airHelpers[i]);
            if (!ai.IsOwnedUnit(h) || OwnedElsewhere(h)) airHelpers.removeAt(uint(i));
        }
        const int id = u.id;
        if (OwnedElsewhere(u) || Steered(u.task)) { DropHelper(id); return null; }
        CCircuitUnit@ frame = Frame();
        IUnitTask@ order = (frame is null) ? Order() : null;
        if (frame is null && (order is null || order.IsDead())) { DropHelper(id); return null; }
        if (airHelpers.find(id) < 0) {
            if (int(airHelpers.length()) >= want || OnFrame(u)) return null;
            airHelpers.insertLast(id);
            GenericHelpers::LogUtil("[TECH][GantryCrew] air helper " + airHelpers.length() + " of " + want + ": "
                + u.circuitDef.GetName() + " " + id + (frame !is null ? " on frame " + frame.id : " on the order"), 1);
        }
        if (frame !is null) {
            IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
            if (cur !is null && !cur.IsDead() && cur.target !is null && cur.target.id == frame.id) return u.task;
            IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, Global::RoleSettings::Tech::GantryAssistSeconds * SECOND));
            @u = ai.GetTeamUnit(id);   // Enqueue may dispatch callbacks: read the unit again by id
            if (!ai.IsOwnedUnit(u)) { DropHelper(id); return null; }
            return (t is null || t.IsDead()) ? null : t;
        }
        if (order is u.task) return u.task;
        return order;   // the order has no frame yet: more build power on it from the start
    }
    string Status() {
        if (!On()) return "crew off";
        if (crewId >= 0) return "crew " + crewId;
        if (recruit !is null && !recruit.IsDead()) return "crew: lab building one";
        return "crew: none claimed yet";
    }
    void Release(const string &in why) {
        if (crewId < 0) return;
        GenericHelpers::LogUtil("[TECH][GantryCrew] constructor " + crewId + " back to normal duty: " + why, 1);
        crewId = -1;
    }
    void Claim(CCircuitUnit@ u, const string &in how) {
        crewId = u.id;
        @recruit = null; recruitFrame = -1;
        GenericHelpers::LogUtil("[TECH][GantryCrew] " + u.circuitDef.GetName() + " " + u.id + " is the gantry's constructor ("
            + how + ", due " + ((ai.frame - TechGantryScale::dueSince) / SECOND) + " s, have=" + TechGantryScale::have
            + " target=" + TechGantryScale::highWater + ")", 1);
    }
    // Our gantry frame going up, if any. Every T3 cluster, not ExistingGantry's first one (played t2 11-17:
    // with the first gantry standing, the second's crew was released while its order was out).
    // O(clusters), a handful, as TechGantryScale::Have.
    CCircuitUnit@ Frame() {
        CCircuitUnit@ cleared = FrontGantryClear::Frame();   // owner 2026-11-29: the gantry at a cleared site
        if (cleared !is null) return cleared;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i) {
            TechFactories::Cluster@ c = TechFactories::clusters[i];
            if (c.ahead || c.tier < 3 || c.labRes < 0) continue;
            CCircuitUnit@ lab = TechFactories::LabAt(c);
            if (lab !is null && lab.GetBuildProgress() < 1.0f) return lab;
        }
        return null;
    }
    // Our gantry order out with no frame yet (Have() counts it, so the gantry is no longer due).
    // Played s2 11-17: the crew ordered the gantry and was released the same second, before the frame.
    IUnitTask@ Order() {
        IUnitTask@ cleared = FrontGantryClear::LiveOrder();   // owner 2026-11-29: the order at a cleared site
        if (cleared !is null) return cleared;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i) {
            TechFactories::Cluster@ c = TechFactories::clusters[i];
            if (c.ahead || c.tier < 3 || c.labRes < 0 || c.labTask is null || c.labTask.IsDead()) continue;
            IBuilderTask@ order = cast<IBuilderTask>(c.labTask);
            if (order !is null && order.target is null) return c.labTask;
        }
        return null;
    }

    // manager/builder.as AiMakeTask (TECH), after the mex upgraders: the crew's gantry work, or a claim
    IUnitTask@ Work(CCircuitUnit@ u) {
        if (!On() || u is null || u.circuitDef is null) return null;
        if (crewId >= 0 && ai.GetTeamUnit(crewId) is null) Release("lost");
        // owner 2026-11-29: an air constructor takes over from a land crew still far from the site
        const bool airNow = Global::RoleSettings::Tech::GantryCrewPreferAir && TechGantryScale::Due() && IsAirBuilder(u)
            && airHelpers.find(u.id) < 0 && !OwnedElsewhere(u) && !Steered(u.task) && !OnFrame(u);
        if (crewId >= 0 && u.id != crewId && airNow) {
            CCircuitUnit@ crew = ai.GetTeamUnit(crewId);
            AIFloat3 site;
            if (ai.IsOwnedUnit(crew) && !TechBuild::IsT2AirCon(crew) && Frame() is null && SitePos(site)) {
                const float d = sqrt(crew.GetPos(ai.frame).SqDistance2D(site));
                if (d > Global::RoleSettings::Tech::GantryCrewAirSwapElmos)
                    Release("an air constructor takes over (" + crew.circuitDef.GetName() + " " + int(d) + " from the site)");
            }
        }
        if (crewId < 0) {
            // our recruit (the kind the lab builds for us, while the order is pending) joins at its first ask;
            // a T2 air constructor never passes donation.as OnConstructorBuilt, where ClaimOnBuilt sits
            const bool ours = recruitFrame >= 0 && TechGantryScale::Due() && u.circuitDef.GetName() == recruitName;
            if (!(ours || airNow || DueFor(Global::RoleSettings::Tech::GantryCrewClaimSeconds)) || !IsT2Builder(u) || OwnedElsewhere(u)
                || Steered(u.task) || OnFrame(u)) return null;
            Claim(u, ours ? "built for it" : airNow ? "a free T2 air constructor at its ask" : "a free T2 constructor at its ask");
        }
        if (u.id != crewId) return AirHelp(u);
        if (OwnedElsewhere(u)) { Release("taken by another program"); return null; }
        if (Steered(u.task)) return null;
        CCircuitUnit@ frame = Frame();
        // already helping our gantry frame: stay on it
        IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
        if (frame !is null && cur !is null && !cur.IsDead() && cur.target !is null && cur.target.id == frame.id) return u.task;
        if (TechGantryScale::Due()) {
            const int id = u.id;
            IUnitTask@ t = TechGantryScale::Work(u);
            if (t !is null) return t;
            @u = ai.GetTeamUnit(id);   // Route may dispatch callbacks: read the unit again by id
            if (u is null) { Release("lost"); return null; }
        }
        if (frame !is null) {
            if (TechGantry::SafeWorker(u, frame.GetPos(ai.frame)))
                return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, Global::RoleSettings::Tech::GantryAssistSeconds * SECOND));
            return null;
        }
        IUnitTask@ order = Order();
        if (order !is null) {
            if (order is u.task) return u.task;
            if (order.GetUnits().length() < uint(AiMax(1, Global::RoleSettings::Tech::GantryMaximumTaskBuilders))) return order;
            return null;   // the order has its builders: normal duty meanwhile, still the crew until the frame stands
        }
        if (!TechGantryScale::Due()) { Release("no gantry due or going up"); airHelpers.resize(0); }
        return null;   // due but not orderable yet (funding, cooldown): normal duty meanwhile, still the crew
    }

    // donation.as OnConstructorBuilt: our recruit joins the crew instead of being donated
    bool ClaimOnBuilt(CCircuitUnit@ u) {
        if (!On() || crewId >= 0 || recruitFrame < 0 || !TechGantryScale::Due() || !IsT2Builder(u)) return false;
        if (u.circuitDef.GetName() != recruitName) return false;   // a teammate's ordered donation is never taken
        Claim(u, "built for it");
        return true;
    }

    // manager/factory.as AiMakeTask (TECH): a T2 bot/vehicle lab builds the crew when no free one came
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ factory) {
        if (!On() || crewId >= 0 || factory is null || factory.circuitDef is null) return null;
        if (!DueFor(Global::RoleSettings::Tech::GantryCrewRecruitSeconds)) return null;
        const string facName = factory.circuitDef.GetName();
        const bool air = UnitHelpers::IsT2AircraftPlant(facName);
        if (!air && !UnitHelpers::IsT2BotLab(facName) && !UnitHelpers::IsT2VehicleLab(facName)) return null;
        if (recruit !is null && !recruit.IsDead()) return null;
        if (recruitFrame >= 0 && ai.frame - recruitFrame < Global::RoleSettings::Tech::GantryCrewRecruitRetrySeconds * SECOND) return null;
        // land labs: EarlyMexUpgraders' pick (bots, vehicles); the T2 air plant: its air constructor
        CCircuitDef@ d = air ? ai.GetCircuitDef(UnitHelpers::GetT2AirConstructorNameForSide(UnitHelpers::GetSideForUnitName(facName)))
            : EarlyMexUpgraders::ConstructorFor(factory);
        // owner 2026-11-29 (Scylla laptop: "cannot build a gantry constructor (capped)" for 18 min): the crew's one
        // recruit goes over the T2 constructor cap, as D-108's vacant air role does
        if (d !is null && Global::RoleSettings::Tech::GantryCrewOverCap && factory.circuitDef.CanBuild(d)
            && d.maxThisUnit >= 0 && d.count >= d.maxThisUnit) d.maxThisUnit = d.count + 1;
        if (d !is null && (!factory.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame) || (d.maxThisUnit >= 0 && d.count >= d.maxThisUnit))) @d = null;
        CCircuitDef@ gantry = TechGantryScale::landDef;
        if (d is null || gantry is null || !d.CanBuild(gantry)) {
            if (ai.frame - lastLog >= 60 * SECOND) {
                lastLog = ai.frame;
                GenericHelpers::LogUtil("[TECH][GantryCrew] " + facName + " cannot build a gantry constructor ("
                    + (d is null ? "none available or capped" : d.GetName() + " cannot build " + gantry.GetName()) + ")", 1);
            }
            return null;
        }
        @recruit = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, d,
            factory.GetPos(ai.frame), 64.f));
        if (recruit !is null && recruit.IsDead()) @recruit = null;
        if (recruit is null) return null;
        recruitFrame = ai.frame;
        recruitName = d.GetName();
        GenericHelpers::LogUtil("[TECH][GantryCrew] " + facName + " builds " + d.GetName() + " for the gantry (due "
            + ((ai.frame - TechGantryScale::dueSince) / SECOND) + " s, no free T2 constructor came)", 1);
        return recruit;
    }
}
