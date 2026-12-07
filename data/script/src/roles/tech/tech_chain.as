/******************************************************************************

TECH rush chain (D-070): one objective, one computed build chain, every
builder on it, then the ordinary economy.

`Tech::RushObjective` names the goal: t2, fusion, afus, nuke, gantry, titan,
eco (no chain) or auto (the role's own choice). `Init` turns the objective
and the map (effective wind, the home mex cluster) into an ordered list of
cumulative targets - "6 mex, 2 solars, the lab, 4 solars, the advanced lab,
2 T2 mex upgrades, 12 solars, a T2 turret, the advanced fusion" - the lines
the rush simulator found fastest (rjm.bar.docs tools/knowledge/rush_sim.py,
the rush table in 70-strategy/77-eco-tech-player.md). `Next(u)` is the
`chain.next` row of the rule table: the first target not yet met is the
current step; a builder assists it when its frame exists, waits briefly when
an order for it is out, orders it when it can build it, and otherwise hands
back null so the economy rows keep it useful. Constructor counts go through
the factory rules (`MinimumT1ConstructorBots`, `MinimumT2ConstructorBots`),
caps through `Tick`. When every target is met the chain is done, once, and
the table continues as if there had been no chain.

Trace: `[TECH][Chain] objective ...: <steps>` at init; `[TECH][Chain] step
k/n <key> <have>/<target>: ordered|assist|waiting by <def> <id>` on change;
`[TECH][Chain] complete at <s> s`.

******************************************************************************/
#include "../../helpers/math/nuke_math.as"
namespace TechChain
{
    class Step
    {
        string key;          // mex solar wind advsolar lab alab moho nano nanot2 fusion afus silo gantry
        string defName;
        int target;          // cumulative count of this def that must stand
        int base;            // D-100: the recipe's count; the moho step's target never drops under it
        float radius;        // mex steps: the spots within this of the start; 0 = the default
        bool exhausted;      // mex steps: no open spot left in the radius
        Step(const string &in k, const string &in d, int t, float r = 0.0f) { key = k; defName = d; target = t; base = t; radius = r; exhausted = false; }
    }

    string objective = "eco";
    array<Step@> steps;
    float bonus = 1.0f;        // D-072: the income multiplier this AI plays with (1 = zero bonus, the benchmark baseline)

    // The engine's per-team income multiplier (the lobby's handicap) times
    // the ai_incomemultiplier modoption. Deterministic, read once.
    float IncomeBonus()
    {
        float b = ai.GetIncomeMultiplier();
        if (b <= 0.0f) b = 1.0f;
        dictionary@ mo = aiSetupMgr.GetModOptions();
        if (mo !is null && mo.exists("ai_incomemultiplier")) {
            string v; mo.get("ai_incomemultiplier", v);
            const float m = parseFloat(v);
            if (m > 0.0f) b *= m;
        }
        return b;
    }
    int wantCk = 2;
    int wantAck = 1;
    bool active = false;
    bool done = false;
    int startFrame = 0;
    string lastTrace = "";
    int stallStep = -1;        // the step last seen as current ...
    int stallHave = -1;        // ... with this count ...
    int stallFrame = 0;        // ... since this frame; no progress for ChainStepStallSeconds skips it
    array<bool> skipped;
    int mohoBlockedUntil = 0;  // no T1 mex left in range could be upgraded (terrain, approach, native refusal) until this frame
    int pendingStep = -1;      // an order for this step went out ...
    int pendingFrame = 0;      // ... at this frame; invisible to the queued and unfinished counts until its frame exists
    int pendingHave = -1;      // ... when the step's count was this; a higher count means it stood (played: a met order blocked the next for 120 s)
    array<int> staleSince;     // D-461: per step, since when a queued order nobody can take has held its count ...
    array<int> staleHave;      // ... at this count

    bool Active() { return active && !done; }
    bool AirLabFunded(float threshold) {
        CCircuitDef@ lab = ai.GetCircuitDef(DefFor("aap"));
        if (lab is null) return false;
        // Existing units and funded offers are scalar checks. Only an unfunded
        // offer scans Q active factory tasks to retain a committed order after
        // spending. No army query, cache, extra polling or commands (air-lab-policy).
        if (TechEconomyMath::AirLabFunded(Economy::GetMinMetalIncomeLast10s(),
            aiEconomyMgr.metal.current, lab.costM, threshold, lab.count > 0)) return true;
        return aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), lab) > 0;
    }

    // D-489: the active chain holds a step with this key that is not yet met
    // or skipped. O(steps), a dozen; called once per economy update.
    bool WantsStep(const string &in key)
    {
        if (!Active()) return false;
        for (uint i = 0; i < steps.length(); ++i) {
            if (steps[i].key != key || (i < skipped.length() && skipped[i])) continue;
            CCircuitDef@ d = ai.GetCircuitDef(steps[i].defName);
            if (d !is null && d.count - aiBuilderMgr.GetUnfinishedCount(d) < steps[i].target) return true;
        }
        return false;
    }
    // D-289: the def of the chain's current dear step (the step Next last
    // worked on, stallStep), for the turret ladder; null when the chain is
    // inactive or the step is not dear. O(1): no scan, one def lookup.
    CCircuitDef@ CurrentFrameDef()
    {
        if (!Active() || stallStep < 0 || uint(stallStep) >= steps.length()) return null;
        CCircuitDef@ d = ai.GetCircuitDef(steps[stallStep].defName);
        return (d is null || d.costM < Global::RoleSettings::Tech::ChainParallelCostM) ? null : d;
    }
    bool NukeRush() { return Active() && objective == "nuke"; }
    bool nukeLabReleased = false;
    int nukeRetiredLabId = -1;
    bool nukeBayReleased = false;
    float nukePreviousReclaim = 0.0f;
    int nukePreviousT1Minimum = 0;
    int nukePreviousT2Minimum = 0;
    bool nukeOpening = false;
    int nukeRefundWorker = -1;
    bool nukeStorageReleased = false;
    int nukeStorageCheckFrame = 0;
    int nukeStorageTraceFrame = 0;
    string nukeEnergyDef;
    int nukeSiloEnergyCount = 0;
    int nukeFundingSilo = -1;
    int nukeFundingUntil = 0;
    array<Id> nukeLowPriority;

    void ReleaseStockpileBudget()
    {
        for (uint i = 0; i < nukeLowPriority.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(nukeLowPriority[i]);
            if (u !is null) u.SetBuildPriorityOverride(-1);
        }
        nukeLowPriority.resize(0);
        nukeFundingSilo = -1;
    }

    void LeaveNukeOpening()
    {
        if (!nukeOpening) return;
        ReleaseStockpileBudget();
        Global::RoleSettings::Tech::MinimumT1ConstructorBots = nukePreviousT1Minimum;
        Global::RoleSettings::Tech::MinimumT2ConstructorBots = nukePreviousT2Minimum;
        nukeOpening = false;
        active = false;
        done = true;
        GenericHelpers::LogUtil("[TECH][NukeRush] role exit released resource priorities", 1);
        // Commands restores native economy settings immediately afterward.
        // No per-unit resource priority may leak into the incoming role.
    }

    void FirstStockpileBudget()
    {
        if (nukeFundingSilo < 0) return;
        CCircuitUnit@ silo = ai.GetTeamUnit(nukeFundingSilo);
        if (!NukeMath::KeepFirstStockpileBudget(silo !is null, silo is null ? 0 : silo.GetStockpile(), ai.frame, nukeFundingUntil)) {
            ReleaseStockpileBudget();
            GenericHelpers::LogUtil("[TECH][NukeRush] first-stockpile resource priority released", 1);
            return;
        }
        // Economic decisions/layout already resumed. BAR's low build priority
        // lets those tasks consume the surplus after the stockpile rather than
        // starving the first missile. Generation and reconnaissance stay high.
        // One O(N) pass per existing TECH tick, for this short opening only.
        // The native effective-priority cache suppresses unchanged commands.
        array<Id>@ ids = ai.GetOwnedUnitIds();
        nukeLowPriority.resize(0);
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef.GetBuildSpeed() <= 0.0f) continue;
            IUnitTask@ task = u.task;
            int priority = -1;
            if (task !is null && !task.IsExternalControlled() && !task.IsEnemyReclaim()
                && task.GetType() != int(Task::Type::PLAYER) && task.GetType() != int(Task::Type::RETREAT)) {
                IBuilderTask@ work = cast<IBuilderTask>(task);
                if (work !is null) {
                    priority = 0;
                    if (work.GetBuildType() == int(Task::BuildType::RECLAIM)) priority = 1;
                    CCircuitDef@ d = work.buildDef;
                    if (d !is null && (d.GetName() == DefFor("wind") || d.GetName() == DefFor("solar")
                        || d.GetName() == DefFor("advsolar")
                        || d.GetName() == DefFor("ap")
                        || d.GetName() == UnitHelpers::GetT1AirScoutForSide(Global::AISettings::Side))) priority = 1;
                }
            }
            u.SetBuildPriorityOverride(priority);
            if (priority >= 0) nukeLowPriority.insertLast(u.id);
        }
    }

    // First antinuke still without an interceptor at AntiNukeHoldFromSeconds:
    // from then until one is stocked (at most until AntiNukeBudgetUntilSeconds),
    // every other build task, factory
    // production included, drops to BAR's low build priority and uses what the
    // antinuke leaves, as the first nuke stockpile does above. Its own builders,
    // reclaim and repairs stay high; the stockpile is not a builder and stays
    // high. Energy builds wait too: a metal stall made them outbid the frame.
    // A nuke stockpile budget takes over.
    array<Id> antiLowPriority;
    int antiBudgetFrame = 0;
    bool antiBudgetDone = false;
    void ReleaseAntiNukeBudget()
    {
        for (uint i = 0; i < antiLowPriority.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(antiLowPriority[i]);
            if (u !is null) u.SetBuildPriorityOverride(-1);
        }
        antiLowPriority.resize(0);
    }
    void AntiNukeBudget()
    {
        if (antiBudgetDone || !Global::RoleSettings::Tech::ExperimentalBuild || ai.frame < antiBudgetFrame) return;
        antiBudgetFrame = ai.frame + SECOND;
        CCircuitUnit@ anti = aiTerrainMgr.GetReservationUnit(aiTerrainMgr.GetLayoutInt("tech.antinuke.slot", -1));
        if (antiLowPriority.length() == 0 && (anti is null || ai.frame < Global::RoleSettings::Tech::AntiNukeHoldFromSeconds * SECOND)) {
            if (anti !is null && anti.GetBuildProgress() >= 1.0f && anti.GetStockpile() > 0) antiBudgetDone = true;   // armed in time: no hold
            return;
        }
        if (anti !is null && anti.GetBuildProgress() >= 1.0f && anti.GetStockpile() > 0) antiBudgetDone = true;
        if (anti is null || antiBudgetDone || nukeFundingSilo >= 0
            || ai.frame >= Global::RoleSettings::Tech::AntiNukeBudgetUntilSeconds * SECOND) {
            if (antiLowPriority.length() > 0) GenericHelpers::LogUtil("[TECH][AntiNuke] resource priority released"
                + (antiBudgetDone ? " (interceptor stocked)" : ""), 1);
            ReleaseAntiNukeBudget();
            if (ai.frame >= Global::RoleSettings::Tech::AntiNukeBudgetUntilSeconds * SECOND) antiBudgetDone = true;
            return;
        }
        const string antiName = anti.circuitDef.GetName();
        if (antiLowPriority.length() == 0) GenericHelpers::LogUtil("[TECH][AntiNuke] other builders to low resource priority", 1);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        antiLowPriority.resize(0);
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef.GetBuildSpeed() <= 0.0f) continue;
            IUnitTask@ task = u.task;
            int priority = -1;
            if (task !is null && !task.IsExternalControlled() && !task.IsEnemyReclaim()
                && task.GetType() != int(Task::Type::PLAYER) && task.GetType() != int(Task::Type::RETREAT)) {
                priority = 0;
                IBuilderTask@ work = cast<IBuilderTask>(task);
                if (work !is null) {
                    const int type = work.GetBuildType();
                    CCircuitDef@ d = work.buildDef;
                    // An assist names its frame; a repair of a standing unit names none.
                    if (type == int(Task::BuildType::RECLAIM) || (type == int(Task::BuildType::REPAIR) && d is null)
                        || (d !is null && d.GetName() == antiName)) priority = 1;
                }
            }
            u.SetBuildPriorityOverride(priority);
            if (priority >= 0) antiLowPriority.insertLast(u.id);
        }
    }

    void RefundEmptyStorage(CCircuitDef@ siloDef)
    {
        if (nukeStorageReleased || siloDef is null || !nukeBayReleased
            // Start before stalling: the engine retains a small resource margin
            // even at zero effective income surplus. Never require literal zero.
            || aiEconomyMgr.metal.current > AiMax(50.0f, aiEconomyMgr.metal.storage
                * AiMax(0.0f, AiMin(0.25f, Global::RoleSettings::Tech::NukeRushStorageLowPercent)))
            || ai.frame < nukeStorageCheckFrame) return;
        nukeStorageCheckFrame = ai.frame + 5 * SECOND;
        CCircuitUnit@ silo = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(),
            Global::RoleSettings::Tech::ChainAssistRadius, siloDef);
        if (silo is null) return;
        CCircuitDef@ storeDef = ai.GetCircuitDef(DefFor("mstor"));
        if (storeDef is null || aiEconomyMgr.metal.current + storeDef.costM >= 1000.0f) return;
        // One bounded early-game scan, only during a low-bank silo build.
        // Count actual in-range assistants, not reserved future build power.
        array<Id>@ ids = ai.GetOwnedUnitIds();
        CCircuitUnit@ store = null;
        float power = 0.0f;
        const AIFloat3 siloPos = silo.GetPos(ai.frame);
        const float siloRadius = siloDef.GetModelRadius();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.GetBuildProgress() < 1.0f) continue;
            if (u.circuitDef is storeDef && !Lifecycle::IsRetiring(u)) @store = u;
            IBuilderTask@ task = u.task is null ? null : cast<IBuilderTask>(u.task);
            const float reach = u.circuitDef.GetBuildDistance() + siloRadius;
            const AIFloat3 pos = u.GetPos(ai.frame);
            const float dy = pos.y - siloPos.y;
            if (task !is null && task.target is silo && reach > 0.0f
                && MapHelpers::SqDist(pos, siloPos) + dy * dy <= reach * reach)
                power += u.circuitDef.GetBuildSpeed();
        }
        const bool trace = ai.frame >= nukeStorageTraceFrame;
        if (trace) {
            nukeStorageTraceFrame = ai.frame + 30 * SECOND;
            GenericHelpers::LogUtil("[TECH][NukeRush] storage refund check: bank=" + int(aiEconomyMgr.metal.current)
                + " store=" + (store is null ? -1 : store.id) + " assignedBP=" + int(power)
                + " income=" + aiEconomyMgr.metal.income + " buildTime=" + siloDef.GetBuildTime(), 1);
        }
        if (store is null) return;
        // Retain enough active assistance to spend incoming metal on the silo.
        // Never divert its construction owner, a mex worker or a distant
        // worker. Ordinary TECH never enters this exception to storage policy.
        const float storeRadius = storeDef.GetModelRadius();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || !(UnitHelpers::IsCommander(u.circuitDef)
                || UnitHelpers::IsT1BotConstructor(u.circuitDef.GetName()))) continue;
            IBuilderTask@ task = u.task is null ? null : cast<IBuilderTask>(u.task);
            const float reach = u.circuitDef.GetBuildDistance() + storeRadius;
            const float dy = u.GetPos(ai.frame).y - store.GetPos(ai.frame).y;
            if (trace) GenericHelpers::LogUtil("[TECH][NukeRush] storage assistant: unit=" + u.id
                + " target=" + (task is null || task.target is null ? -1 : task.target.id)
                + " reach=" + reach + " distanceSq=" + MapHelpers::SqDist(u.GetPos(ai.frame), store.GetPos(ai.frame))
                + " BP=" + u.circuitDef.GetBuildSpeed() + " siloOwner=" + u.circuitDef.CanBuild(siloDef), 3);
            // Assistants may join the original BIG_GUN construction task as
            // well as a separate REPAIR task. T1 workers cannot build this silo,
            // so the CanBuild exclusion protects its original owner either way.
            if (task is null || task.target !is silo || u.circuitDef.CanBuild(siloDef)
                || task.IsExternalControlled() || task.IsEnemyReclaim()
                || !NukeMath::RefundHasSparePower(aiEconomyMgr.metal.income, siloDef.costM, siloDef.GetBuildTime(), power, u.circuitDef.GetBuildSpeed())
                || !NukeMath::LocalRefundWorker(MapHelpers::SqDist(u.GetPos(ai.frame), store.GetPos(ai.frame)) + dy * dy,
                    reach, Global::RoleSettings::Tech::NukeRushStorageReclaimMove)) continue;
            // A T1 bot needs more than 30 s to reclaim a full store. Use its
            // actual build time and worker power, with room for the short walk;
            // truncating this task leaves a partly reclaimed store and no refund.
            const int refundSeconds = AiMax(60, int(storeDef.GetBuildTime() / u.circuitDef.GetBuildSpeed()) + 30);
            // D-290: the refund must fit the bank once the store's own 3,000 is gone
            if (!TechReclaim::Allowed(store, "nuke.storage")) return;
            IUnitTask@ reclaim = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH, store, refundSeconds * SECOND));
            if (reclaim is null) return;
            TechReclaim::Track(store, reclaim, "nuke.storage");
            nukeStorageReleased = true;
            Lifecycle::Retire(store, "nuke opening: low bank; surplus assistance refunds storage (D-229)");
            aiBuilderMgr.AssignTask(u, reclaim);
            GenericHelpers::LogUtil("[TECH][NukeRush] refund storage " + store.id + " using surplus assistant " + u.id
                + " bank=" + int(aiEconomyMgr.metal.current) + " assignedBP=" + int(power), 1);
            return;
        }
    }

    void StaffOpeningRefund()
    {
        if (!NukeRush() || nukeRefundWorker >= 0 || !TechBuild::T2Begun()) return;
        CCircuitUnit@ lab = Factory::primaryT1BotLab;
        if (lab is null || !Lifecycle::IsRetiring(lab)) return;
        // Reassign one local assistant, never the owner of the advanced-lab
        // build task. Waiting for all repairs to finish delays this refund
        // until the T2 lab is already complete, missing its useful window.
        array<Id>@ ids = ai.GetOwnedUnitIds();
        CCircuitUnit@ worker = null;
        float best = 800.0f * 800.0f;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || !UnitHelpers::IsT1BotConstructor(u.circuitDef.GetName()) || u.GetBuildProgress() < 1.0f) continue;
            IBuilderTask@ task = u.task is null ? null : cast<IBuilderTask>(u.task);
            if (task is null || task.GetBuildType() != int(Task::BuildType::REPAIR)) continue;
            const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), lab.GetPos(ai.frame));
            if (sq < best) { best = sq; @worker = u; }
        }
        if (worker is null) return;
        IUnitTask@ reclaim = TechBuild::ReclaimT1Lab(worker, 800.0f);
        if (reclaim is null) return;
        nukeRefundWorker = worker.id;
        aiBuilderMgr.AssignTask(worker, reclaim);
        GenericHelpers::LogUtil("[TECH][NukeRush] local assistant " + worker.id + " refunds the first lab during T2 construction", 1);
    }

    bool NukeConstructorsReady(int wanted = -1)
    {
        if (!NukeRush()) return false;
        // Only while considering one lab retirement. Counts include factory
        // frames; never reclaim a lab with the required constructor unfinished.
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int ready = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && UnitHelpers::IsT2BotConstructor(u.circuitDef.GetName()) && u.GetBuildProgress() >= 1.0f) ++ready;
        }
        return ready >= (wanted < 0 ? wantAck : wanted);
    }

    // D-084: a dear step (fusion, advanced lab, advanced fusion, silo, gantry)
    // has an order out and no frame yet: every builder belongs to it until
    // its frame exists (played: the advanced lab's order waited 95 s while
    // the builders converted and built turrets on a full bank).
    int dearPendingSince = -1;
    bool DearOrderPending()
    {
        if (!Active()) return false;
        for (uint i = 0; i < steps.length(); ++i) {
            Step@ s = steps[i];
            if (s.key == "income" || s.key == "airfunding" || (i < skipped.length() && skipped[i])) continue;
            if (NukeRush() && s.key == "lab" && TechBuild::WasIntoT2()) continue;
            if (NukeRush() && s.key == "alab" && nukeLabReleased) continue;
            if (NukeRush() && s.key == "mstor" && nukeStorageReleased) continue;
            // D-101 (played: with the metal floating the builders went past the
            // upgrades (D-100), the last upgrade order waited with no frame, this
            // blocked the converters, energy floated 600 s and the chain held the
            // advanced fusion for the converters: none by 28 min): an upgrade is not
            // a dear order worth waiting on while the metal floats
            if (s.key == "moho" && FusionBeforeMohos()) continue;
            CCircuitDef@ d = ai.GetCircuitDef(s.defName);
            if (d is null || d.costM < Global::RoleSettings::Tech::ChainParallelCostM) continue;
            if (Standing(s, d) >= s.target) continue;
            if (aiBuilderMgr.GetUnfinishedCount(d) > 0) return false;   // the frame exists: assists, turrets and converters as usual
            int queued = aiBuilderMgr.GetQueuedBuildCount(int(TypeFor(s.key)), d);
            if (s.key == "silo") queued += aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::BIG_GUN), d);
            const bool pending = (pendingStep == int(i)) && (ai.frame - pendingFrame < 120 * SECOND);
            return queued > 0 || pending;
        }
        return false;
    }
    float DearOrderPendingSeconds()
    {
        if (!DearOrderPending()) { dearPendingSince = -1; return 0.0f; }
        if (dearPendingSince < 0) dearPendingSince = ai.frame;
        return float(ai.frame - dearPendingSince) / float(SECOND);
    }

    // D-461: true once a step has had a queued order no asking builder could
    // take, no frame and no count change for ChainStaleQueuedSeconds. O(1).
    bool StaleQueue(int step, int have, int unfinished)
    {
        while (int(staleSince.length()) <= step) { staleSince.insertLast(-1); staleHave.insertLast(-1); }
        if (unfinished > 0 || staleSince[step] < 0 || staleHave[step] != have) {
            staleSince[step] = unfinished > 0 ? -1 : ai.frame;
            staleHave[step] = have;
            return false;
        }
        const float seconds = Global::RoleSettings::Tech::ChainStaleQueuedSeconds;
        return seconds > 0.f && ai.frame - staleSince[step] > int(seconds * SECOND);
    }

    string DefFor(const string &in key)
    {
        const string side = Global::AISettings::Side;
        if (key == "mex") return RoleTech::Tech_T1MexName(side);
        if (key == "moho") return UnitHelpers::GetT2MexNameForSide(side);
        if (key == "solar") return UnitHelpers::GetSolarNameForSide(side);
        if (key == "wind") return UnitHelpers::GetWindNameForSide(side);
        if (key == "advsolar") return UnitHelpers::GetAdvSolarNameForSide(side);
        if (key == "lab") return UnitHelpers::GetT1BotLabForSide(side);
        if (key == "alab") return UnitHelpers::GetT2BotLabForSide(side);
        if (key == "nano") return UnitHelpers::GetT1NanoNameForSide(side);
        if (key == "mstor") return UnitHelpers::GetMetalStorageNameForSide(side);
        if (key == "estor") return UnitHelpers::GetEnergyStorageNameForSide(side);
        if (key == "nanot2") { if (side == "cortex") return "cornanotct2"; if (side == "legion") return "legnanotct2"; return "armnanotct2"; }
        if (key == "fusion") return UnitHelpers::GetFusionNameForSide(side);
        if (key == "afus") return UnitHelpers::GetAdvFusionNameForSide(side);
        if (key == "silo") { if (side == "cortex") return "corsilo"; if (side == "legion") return "legsilo"; return "armsilo"; }
        if (key == "gantry") return UnitHelpers::GetLandGantryForSide(side);
        if (key == "aap") return UnitHelpers::GetT2AirPlantForSide(side);      // D-080
        if (key == "ap") return UnitHelpers::GetT1AirPlantForSide(side);       // D-103: its air constructor builds the advanced aircraft plant
        if (key == "lrpc") return UnitHelpers::GetLRPCNameForSide(side);       // D-080
        if (key == "geo") return LocalGeothermal::Name(false);                   // D-367: SUPPORT's vent before the advanced lab
        if (key == "t1conv") return UnitHelpers::GetEnergyConverterNameForSide(side);   // D-367
        return "";
    }

    bool IsEnergyKey(const string &in key)
    {
        return key == "wind" || key == "solar" || key == "advsolar" || key == "fusion" || key == "afus";
    }

    // D-079 (owner's rule): energy is sufficient when the bank sits at
    // EcoConvertEnergyPercent of storage for ChainEnergyFloatSeconds (the pull is
    // not read); then no energy structure is ordered, whoever
    // asks: the surplus goes to converters and the AI chases metal. Played:
    // the advanced fusion was ordered at +1,450 energy over a full 10k bank.
    // The engine's pull is inflated by the build in progress (played: +1,159
    // over the pull a second after an order made at a full bank), so the bank
    // is read: full for ChainEnergyFloatSeconds means nothing can spend it.
    int energyFullSince = -1;
    array<float> energyBank;   // one sample a second, the last ChainEnergyFloatSeconds
    void TrackEnergy()
    {
        const float stor = aiEconomyMgr.energy.storage;
        const bool full = (stor > 0.0f) && (aiEconomyMgr.energy.current >= Global::RoleSettings::Tech::EcoConvertEnergyPercent * stor);
        if (!full) energyFullSince = -1;
        else if (energyFullSince < 0) energyFullSince = ai.frame;
        energyBank.insertLast(aiEconomyMgr.energy.current);
        const uint keep = uint(Global::RoleSettings::Tech::ChainEnergyFloatSeconds) + 1;
        while (energyBank.length() > keep) energyBank.removeAt(0);
    }
    bool EnergyRising() { return energyBank.length() >= 2 && energyBank[energyBank.length() - 1] - energyBank[0] >= Global::RoleSettings::Tech::ChainEnergyFloatRise; }
    float EnergyFullSeconds() { return (energyFullSince < 0) ? 0.0f : float(ai.frame - energyFullSince) / float(SECOND); }
    bool EnergyFloats()
    {
        return EnergyBankFloats() && (Global::AISettings::Role != AiRole::TECH
            || EcoPlanner::TechConversionCanDefer());
    }
    bool EnergyBankFloats()
    {
        if (EnergyFullSeconds() >= Global::RoleSettings::Tech::ChainEnergyFloatSeconds) return true;
        // a full bank with income clearly over the pull is floating now, however new
        // (played: the advanced fusion ordered 15 s after the fusion at +1,291)
        const float surplus = aiEconomyMgr.energy.income - aiEconomyMgr.energy.pull;
        if (energyFullSince >= 0 && surplus > Global::RoleSettings::Tech::ChainEnergyFloatMax) return true;
        // the bank rising with the surplus: floating within seconds, whatever
        // the level (played: the advanced fusion ordered the second the fusion
        // finished, bank 30 % and climbing at +700; a positive surplus reading
        // is honest, the build in progress can only make it smaller)
        return EnergyRising() && surplus > Global::RoleSettings::Tech::ChainEnergyFloatMax;
    }
    string FloatWhy()
    {
        return "energy floats (bank " + int(aiEconomyMgr.energy.current) + " of " + int(aiEconomyMgr.energy.storage) + " full for " + int(EnergyFullSeconds())
            + " s, +" + int(aiEconomyMgr.energy.income - aiEconomyMgr.energy.pull) + " over the pull): converters first";
    }

    Task::BuildType TypeFor(const string &in key)
    {
        if (key == "mex") return Task::BuildType::MEX;
        if (key == "moho") return Task::BuildType::MEXUP;
        if (key == "lab" || key == "alab" || key == "gantry" || key == "silo" || key == "aap" || key == "ap") return Task::BuildType::FACTORY;
        if (key == "lrpc") return Task::BuildType::BIG_GUN;   // D-080
        if (key == "nano" || key == "nanot2") return Task::BuildType::NANO;
        if (key == "mstor" || key == "estor") return Task::BuildType::STORE;
        if (key == "geo") return Task::BuildType::GEO;         // D-367
        if (key == "t1conv") return Task::BuildType::CONVERT;  // D-367
        return Task::BuildType::ENERGY;
    }

    // D-103: air constructors of ours, T1 and T2
    int AirConstructors()
    {
        const string side = Global::AISettings::Side;
        int n = 0;
        CCircuitDef@ a1 = ai.GetCircuitDef(UnitHelpers::GetT1AirConstructorNameForSide(side));
        CCircuitDef@ a2 = ai.GetCircuitDef(UnitHelpers::GetT2AirConstructorNameForSide(side));
        if (a1 !is null) n += a1.count;
        if (a2 !is null) n += a2.count;
        return AiMax(0, n - TechAirFoundry::Count());
    }

    void Add(const string &in key, int target, float radius = 0.0f)
    {
        steps.insertLast(Step(key, DefFor(key), target, radius));
    }

    // Expected turbine output: the average of the map's min and max wind,
    // capped at a turbine's 25 (the wind walks between the bounds; the
    // storage the economy rows add rides out the lulls).
    float WindExpected()
    {
        float avg = (ai.GetWindMin() + ai.GetWindMax()) * 0.5f;
        if (avg > 25.0f) avg = 25.0f;
        if (avg < 0.0f) avg = 0.0f;
        return avg;
    }

    // Turbines or solars, from the numbers: metal per E/s of a turbine at the
    // expected wind against the solar's, with a margin, and a max wind worth
    // riding the lulls for (Supreme Isthmus: min 1, max 19 -> 4.3 metal per
    // E/s against the solar's 7.8: turbines).
    string EnergyChoice(string &out why)
    {
        const string side = Global::AISettings::Side;
        CCircuitDef@ wind = ai.GetCircuitDef(UnitHelpers::GetWindNameForSide(side));
        CCircuitDef@ solar = ai.GetCircuitDef(UnitHelpers::GetSolarNameForSide(side));
        const float avg = WindExpected();
        if (wind is null || solar is null || avg < 1.0f) { why = "no turbine def or no wind"; return "solar"; }
        const float windMetalPerE = wind.costM / avg;
        const float solarMetalPerE = solar.costM / 20.0f;
        const bool useWind = (windMetalPerE * Global::RoleSettings::Tech::ChainWindMargin < solarMetalPerE)
            && (ai.GetWindMax() >= Global::RoleSettings::Tech::ChainWindMaxMin);
        why = "wind " + int(ai.GetWindMin()) + " to " + int(ai.GetWindMax()) + ", expected " + int(avg) + ", now " + int(ai.GetWindCur())
            + ": " + int(windMetalPerE * 10.0f) / 10.0f + " metal per E/s a turbine, " + int(solarMetalPerE * 10.0f) / 10.0f + " a solar";
        return useWind ? "wind" : "solar";
    }

    // The role's own pick when the setting says auto: the advanced fusion,
    // the eco player's core structure; the benchmarks set the others.
    string Choose()
    {
        if (TechPlan::Choose() == "nuke") return "nuke";
        return TechHeavyRush::Pending() ? "heavy-foundation" : "afus";
    }

    void Init(const string& in requestedObjective = "")
    {
        steps.resize(0);
        active = false; done = false;
        nukeLabReleased = false;
        nukeRetiredLabId = -1;
        nukeBayReleased = false;
        nukeOpening = false;
        nukeRefundWorker = -1;
        nukeStorageReleased = false;
        nukeStorageCheckFrame = 0;
        nukeStorageTraceFrame = 0;
        nukeEnergyDef = "";
        nukeSiloEnergyCount = 0;
        ReleaseStockpileBudget();
        ReleaseAntiNukeBudget();
        powerSiteRetry = 0;
        if (MetalEconomy::Active()) return; // field growth has no finite mex/converter recipe
        stallStep = -1; stallHave = -1; stallFrame = 0; pendingStep = -1; staleSince.resize(0); staleHave.resize(0);
        objective = requestedObjective.length() > 0 ? requestedObjective : Global::RoleSettings::Tech::RushObjective;
        if (objective == "auto") objective = Choose();
        if ((requestedObjective.length() == 0 && !Global::RoleSettings::Tech::ExperimentalBuild) || objective == "eco" || objective.length() == 0) {
            GenericHelpers::LogUtil("[TECH][Chain] no rush objective: the economy rules run from the start", 1);
            return;
        }
        string windWhy;
        const string energy = EnergyChoice(windWhy);
        const bool useWind = (energy == "wind");
        // solar counts from the simulator; turbines scaled to the same energy;
        // an income bonus (D-072: the engine's multiplier from the lobby's
        // handicap, times the ai_incomemultiplier modoption) makes every
        // generator and mex give more, so the counts shrink by it
        bonus = IncomeBonus();
        float scale = 1.0f / bonus;
        if (useWind) scale *= 20.0f / WindExpected();
        // played: the advanced lab starves on four solars (constructors and mexes drain what the simulator did not model) and floats energy on eight: six before it
        int e1 = int(2.0f * scale + 0.5f), e2 = int(6.0f * scale + 0.5f), e3 = int(14.0f * scale + 0.5f), e4 = int(10.0f * scale + 0.5f);
        // A nearby vent is an opportunity, never an extra prerequisite for T2.
        // Only completed geo output credits Standing(); denied/unsafe vents
        // leave the original recipe intact.
        const int mexes = Global::RoleSettings::Tech::ChainMaxMexes;
        wantCk = 2; wantAck = 1;

        // The commander claims the opening's home mexes (the spots within
        // OpeningMexRadius, at most OpeningMexCap: three on Supreme Isthmus,
        // one or none on other maps) and drops the lab at once; the far spots
        // are the constructors' (played: a commander sent 1,500 elmos out for
        // a fourth mex before the lab).
        Add("mex", Global::RoleSettings::Tech::OpeningMexCap, Global::RoleSettings::Tech::OpeningMexRadius);
        if (objective == "nuke") {
            // A third T1 worker keeps local energy/recycling work available
            // while one expands and another opens the technology lab.
            wantCk = AiMax(2, Global::RoleSettings::Tech::NukeRushT1Constructors);
        }
        Add("lab", 1);
        Add(energy, e1);
        Add("mex", mexes, Global::RoleSettings::Tech::ChainMexFarRadius);
        Add(energy, e2);
        // D-367 (owner): SUPPORT with a vent within LocalGeothermalRadius takes one
        // basic geothermal and the converters for its energy before the advanced
        // lab (Supreme Isthmus, Forge); without a vent the recipe is unchanged.
        // TECH keeps D-257's rule: a vent is an opportunity, never a T2 prerequisite.
        // A vent nobody can place is skipped by the chain's ChainStepStallSeconds.
        if (requestedObjective == "t2" && Global::AISettings::Role == AiRole::SUPPORT && LocalGeothermal::HasLocal()) {
            Add("geo", 1);
            Add("t1conv", AiMax(0, Global::RoleSettings::Support::GeothermalConverters));
            GenericHelpers::LogUtil("[TECH][Chain] SUPPORT has a vent within " + int(Global::RoleSettings::Tech::LocalGeothermalRadius)
                + ": one geothermal and " + AiMax(0, Global::RoleSettings::Support::GeothermalConverters) + " converters before the advanced lab (D-367)", 1);
        }
        if (objective == "nuke") Add("estor", 1);
        Add("alab", 1);
        if (objective == "fusion") {
            Add("fusion", 1);
        } else if (objective == "heavy-foundation") {
            wantAck = 2;
            Add(energy, e3); Add("moho", 2); Add("fusion", 1); Add("nano", 2);
        } else if (objective == "afus") {
            // owner's rule (D-072): the T2 mex upgrades before the fusion; the energy
            // block ahead of both because the upgrades drain 7,700 each and, in the
            // game, energy is the constraint after the advanced lab.
            // The T2 turret needs the extra-units pack (not in play): two T1
            // turrets carry the build power.
            wantAck = 2;
            Add(energy, e3); Add("moho", 2); Add("fusion", 1); Add("nano", 2); Add("afus", 1);
        } else if (objective == "nuke") {
            wantAck = AiMax(1, Global::RoleSettings::Tech::NukeRushT2Constructors);
            const int rushEnergy = int(Global::RoleSettings::Tech::NukeRushBootstrapEnergy / 20.0f * scale + 0.5f);
            nukeEnergyDef = DefFor(energy);
            nukeSiloEnergyCount = AiMax(rushEnergy, int(Global::RoleSettings::Tech::NukeRushSiloEnergy / 20.0f * scale + 0.5f));
            Add("mstor", 1);
            Add(energy, rushEnergy);
            Add("moho", 1);
            // BAR refunds an owned building's metal at reclaim completion.
            // One store preserves the technology-lab refund instead of losing
            // it against the small early bank before the fusion can spend it.
            Add("nano", Global::RoleSettings::Tech::NukeRushTurrets);
            Add("fusion", 1);
            Add(energy, nukeSiloEnergyCount);
            // A second T2 constructor owns the remaining bounded upgrades in
            // Next(). Do not hold the silo behind that worker's travel time.
            // With only one T2 constructor the upgrades remain sequential.
            if (wantAck < 2) Add("moho", Global::RoleSettings::Tech::NukeRushMexUpgrades);
            Add("estor", Global::RoleSettings::Tech::NukeRushEnergyStores);
            Add("silo", 1); // reconnaissance lab is funded after silo completion
            nukeOpening = true;
            nukePreviousReclaim = aiEconomyMgr.reclEnergyEff;
            nukePreviousT1Minimum = Global::RoleSettings::Tech::MinimumT1ConstructorBots;
            nukePreviousT2Minimum = Global::RoleSettings::Tech::MinimumT2ConstructorBots;
            aiEconomyMgr.reclEnergyEff = 0.0f; // keep bootstrap energy until the silo stands
        } else if (objective == "gantry") {
            wantAck = 2;
            Add(energy, e3); Add("moho", 2); Add("fusion", 1); Add("nano", 2); Add("gantry", 1);
        } else if (objective == "titan") {
            wantAck = 2;
            Add(energy, e3); Add("moho", 4); Add("fusion", 1); Add("nano", 2); Add("gantry", 1);
        } else if (objective != "t2") {
            GenericHelpers::LogUtil("[TECH][Chain] unknown objective '" + objective + "': treated as t2", 1);
            objective = "t2";
        }
        active = true;
        startFrame = ai.frame;
        skipped.resize(steps.length());
        for (uint i = 0; i < skipped.length(); ++i) skipped[i] = false;
        // An explicit caller owns its production settings (SUPPORT). Preserve
        // TECH's defaults so a later role switch cannot inherit its opening.
        if (requestedObjective.length() == 0) {
            Global::RoleSettings::Tech::MinimumT1ConstructorBots = wantCk;
            // Owner 2026-11-23: TECH keeps 4 T2 constructors (2 mex upgraders, the antinuke/Pinpointer
            // crew, the general T2 work). The recipe's 2 used to replace that minimum for the whole game:
            // Bismuth Valley 12-04 (team 8 Legion, metal bank never half full so D-103 never added one)
            // the advanced lab made 2, no defence crew existed, Pinpointers waited from 18:10 to 22:38.
            // The nuke opening keeps its own count (it restores the saved minimum when it ends).
            Global::RoleSettings::Tech::MinimumT2ConstructorBots = (objective == "nuke") ? wantAck
                : AiMax(wantAck, Global::RoleSettings::Tech::MinimumT2ConstructorBots);
        }
        // The chain owns the mexes: the opening's rows stay quiet.
        RoleTech::Opening::Finish("the rush chain owns the opening");
        string line = "";
        for (uint i = 0; i < steps.length(); ++i) line += (i > 0 ? ", " : "") + steps[i].key + " " + steps[i].target;
        GenericHelpers::LogUtil("[TECH][Chain] objective " + objective + " (" + energy + ": " + windWhy + "; income bonus x"
            + int(bonus * 100.0f) / 100.0f + "; " + wantCk + " T1 cons, " + wantAck + " T2 cons): " + line, 1);
        Tick();
    }

    // Caps re-asserted every economy update: the start caps and the merged
    // map limits would otherwise hide a solar past the fourth, a fusion, a
    // gantry or a silo from IsAvailable.
    // D-100: the moho step is not met and a mex within ChainMexFarRadius is
    // still T1 with no upgrade under way: the fusion waits for the upgrades
    // Owner 2026-12-02 (Scylla and Charybdis, TECH team 8): six upgrades one at a time held the
    // fusion from 5:27 to 9:48 with the energy bank at 39-524 of 7,900 while the metal bank rose
    // 2,000 -> 3,000 (never 90 % full, so the MetalFullLong escape never fired). The upgrades also
    // yield when the energy bank is under ChainFusionFirstEnergyPercent and the metal bank is rising
    // over the full PowerAheadSeconds window (ReactorMetalSurplus). O(1): reads the existing samples.
    bool FusionBeforeMohos()
    {
        if (TechBuild::MetalFullLong()) return true;
        const float stor = aiEconomyMgr.energy.storage;
        return stor > 0.0f && aiEconomyMgr.energy.current < stor * Global::RoleSettings::Tech::ChainFusionFirstEnergyPercent
            && TechBuild::ReactorMetalSurplus();
    }
    // Owner 2026-12-02: the chain's first fusion comes before any advanced fusion. True while the
    // chain is running (not the nuke rush, whose fusion has its own supported site) and its fusion
    // step is neither skipped nor standing. A frame of it counts as owed (it is assisted).
    bool FusionOwed()
    {
        if (!Active() || NukeRush()) return false;
        for (uint i = 0; i < steps.length(); ++i) {
            Step@ s = steps[i];
            if (s.key != "fusion" || (i < skipped.length() && skipped[i])) continue;
            CCircuitDef@ d = ai.GetCircuitDef(s.defName);
            if (d is null) return false;
            CCircuitDef@ afus = ai.GetCircuitDef(DefFor("afus"));
            if (afus !is null && afus.count - aiBuilderMgr.GetUnfinishedCount(afus) > 0) return false;
            return Standing(s, d) < s.target;
        }
        return false;
    }

    bool MohosPending()
    {
        if (!Active() || FusionBeforeMohos() || Global::RoleSettings::Tech::ChainMohoRadius <= 0.0f) return false;   // metal floating (or energy empty with metal rising): the upgrades are not what it waits on
        // played (Thermal Shock 2026-11-01): a mex no constructor could upgrade
        // kept the fusion and advanced fusion out of the eco planner for good
        if (ai.frame < mohoBlockedUntil) return false;
        for (uint i = 0; i < steps.length(); ++i) {
            Step@ s = steps[i];
            if (s.key != "moho" || (i < skipped.length() && skipped[i])) continue;
            CCircuitDef@ d = ai.GetCircuitDef(s.defName);
            if (d is null || Standing(s, d) >= s.target) return false;
            const AIFloat3 t1 = Economy::MexTracker::GetNearestNonUpgradedMexInRange(Global::Map::StartPos, Global::Map::StartPos,
                Global::RoleSettings::Tech::ChainMohoRadius);
            return t1.x >= 0.0f;
        }
        return false;
    }

    void Tick()
    {
        FirstStockpileBudget();
        StaffOpeningRefund();
        TrackEnergy();   // D-079
        Layout::TickSets();   // D-101
        if (!Active()) return;
        if (NukeRush()) {
            CCircuitDef@ silo = ai.GetCircuitDef(DefFor("silo"));
            if (silo !is null && silo.count - aiBuilderMgr.GetUnfinishedCount(silo) > 0) { Complete(); return; }
            RefundEmptyStorage(silo);
            CCircuitUnit@ retired = ai.GetTeamUnit(nukeRetiredLabId);
            // Completed turrets can join after retirement. The native join
            // predicate sends nothing to turrets already reclaiming this lab;
            // PullTurrets bounds this early-game O(N) scan to once per 2 s.
            if (retired !is null) TechBuild::PullTurrets(retired);
        }
        if (NukeRush() && nukeLabReleased && !nukeBayReleased && Lifecycle::goneAt.exists("" + nukeRetiredLabId)) {
            // The retired lab's bay is available to the rush project. Later
            // T2 recovery uses Layout::T2LabTask's normal re-planning path.
            if (Layout::labSlot >= 0) aiTerrainMgr.ReleaseReservation(Layout::labSlot);
            Layout::labSlot = -1;
            aiTerrainMgr.SetLayoutInt(Layout::BOX + ".lab_slot", -1);
            if (TechBuild::t2LabExitZone > 0) aiTerrainMgr.ReleaseZone(TechBuild::t2LabExitZone);
            TechBuild::t2LabExitZone = 0;
            if (Factory::primaryT2BotLab !is null && Factory::primaryT2BotLab.id == nukeRetiredLabId)
                @Factory::primaryT2BotLab = null;
            nukeBayReleased = true;
            GenericHelpers::LogUtil("[TECH][NukeRush] retired lab bay and exit released", 1);
        }
        for (uint i = 0; i < steps.length(); ++i) {
            // D-100 (owner: the fusion started with the mexes near it still T1; it
            // would have come sooner upgraded): the moho step upgrades every mex of
            // ours within ChainMexFarRadius, the ground the mex steps took, the
            // recipe's count at least
            if (!NukeRush() && steps[i].key == "moho" && Global::RoleSettings::Tech::ChainMohoRadius > 0.0f) {
                const int near = Economy::MexTracker::GetOwnedMexCountInRange(Global::Map::StartPos, Global::RoleSettings::Tech::ChainMohoRadius);
                // The tracker keeps a mex after it is destroyed, so cap the target
                // at the extractors standing (played: Koom Valley, 6 tracked, 3
                // standing, the step waited 120 s twice before its skip).
                CCircuitDef@ t1Mex = ai.GetCircuitDef(DefFor("mex"));
                CCircuitDef@ t2Mex = ai.GetCircuitDef(DefFor("moho"));
                const int standing = (t1Mex is null ? 0 : t1Mex.count) + (t2Mex is null ? 0 : t2Mex.count);
                const int want = AiMin((near > steps[i].base) ? near : steps[i].base, AiMax(1, standing));
                if (want != steps[i].target) {
                    GenericHelpers::LogUtil("[TECH][Chain] moho step: " + want + " (every mex within " + int(Global::RoleSettings::Tech::ChainMohoRadius)
                        + " of the start, " + near + " tracked, " + standing + " standing; the recipe's " + steps[i].base + " at least)", 1);
                    steps[i].target = want;
                }
            }
            CCircuitDef@ d = ai.GetCircuitDef(steps[i].defName);
            if (d is null) continue;
            if (d.maxThisUnit < steps[i].target) d.maxThisUnit = steps[i].target;
        }
    }

    int EnergyStanding(CCircuitDef@ d)
    {
        if (d is null) return 0;
        const float output = d.GetName() == DefFor("wind") ? WindExpected() : aiEconomyMgr.GetEnergyMake(d);
        return TechEconomyMath::EnergyEquivalentCount(d.count - aiBuilderMgr.GetUnfinishedCount(d),
            LocalGeothermal::Output(), output);
    }

    int Standing(const Step@ s, CCircuitDef@ d)
    {
        int have = d.count - aiBuilderMgr.GetUnfinishedCount(d);
        if (s.key == "wind" || s.key == "solar" || s.key == "advsolar") {
            have = EnergyStanding(d);
        }
        if (s.key == "mex") {
            CCircuitDef@ m = ai.GetCircuitDef(DefFor("moho"));
            if (m !is null) have += m.count;
        }
        return have;
    }

    void Trace(const string &in what, int i, const Step@ s, int have, CCircuitUnit@ u)
    {
        const string key = s.key + "|" + i + "|" + what + "|" + have;
        const bool changed = (key != lastTrace);
        lastTrace = key;
        GenericHelpers::LogUtil("[TECH][Chain] step " + (i + 1) + "/" + steps.length() + " " + s.key + " " + have + "/" + s.target + ": " + what
            + " by " + u.circuitDef.GetName() + " " + u.id, changed ? 1 : 3);
    }

    string projectBlocker = "";
    int projectBlockerLog = 0;
    void ProjectBlocked(const string& in reason, CCircuitDef@ d, int completed, int required, int queued=0) {
        const string key=d.GetName()+":"+reason+":"+completed+":"+required+":"+queued;
        if (key==projectBlocker && ai.frame<projectBlockerLog) return;
        projectBlocker=key; projectBlockerLog=ai.frame+30*SECOND;
        GenericHelpers::LogUtil("[TECH][ProjectBlocked] def="+d.GetName()+" reason="+reason
            +" completed="+completed+" required="+required+" queued="+queued+" siteRetryUntil="+powerSiteRetry,1);
    }
    int powerSiteRetry = 0;
    // The silo's generator count stands for production: the income those
    // generators and the fusion would give, already reached (rezzed or shared
    // power, a geo, a lost turbine site), satisfies it too.
    int siloPowerLog = 0;
    bool SiloPowerMet(CCircuitDef@ fusion, CCircuitDef@ buffer)
    {
        if (buffer is null || fusion is null) return false;
        const float each = buffer.GetName() == DefFor("wind") ? WindExpected() : aiEconomyMgr.GetEnergyMake(buffer);
        const float need = float(nukeSiloEnergyCount) * each + aiEconomyMgr.GetEnergyMake(fusion);
        if (each <= 0.0f || aiEconomyMgr.energy.income < need) return false;
        if (ai.frame >= siloPowerLog) {
            siloPowerLog = ai.frame + 60 * SECOND;
            GenericHelpers::LogUtil("[TECH][NukeRush] silo power met by income " + int(aiEconomyMgr.energy.income) + " >= " + int(need)
                + " (" + (buffer.count - aiBuilderMgr.GetUnfinishedCount(buffer)) + "/" + nukeSiloEnergyCount + " " + buffer.GetName() + ")", 1);
        }
        return true;
    }
    IUnitTask@ SupportedProject(CCircuitDef@ d, Task::BuildType type)
    {
        if (d.GetName() == DefFor("silo")) {
            CCircuitDef@ fusion = ai.GetCircuitDef(DefFor("fusion"));
            if (fusion is null || fusion.count - aiBuilderMgr.GetUnfinishedCount(fusion) == 0) {
                ProjectBlocked("completed-fusion",d,0,1,
                    fusion is null ? 0 : aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY),fusion));
                Invariants::Violation("INV-169", "nuke-power", "nuke opening attempted a silo before its required fusion completed");
                return null;
            }
            // T2 workers skip T1 energy steps; enforce the completed production
            // buffer at admission too, rather than counting planned generators.
            CCircuitDef@ buffer = ai.GetCircuitDef(nukeEnergyDef);
            // D-523: the chain already credits completed local geothermal.
            // Counting turbines alone here deadlocked Hera at 21/24 forever.
            const int energyStanding = EnergyStanding(buffer);
            if ((buffer is null || energyStanding < nukeSiloEnergyCount) && !SiloPowerMet(fusion, buffer)) {
                ProjectBlocked("energy-buffer",d,energyStanding,nukeSiloEnergyCount);
                return null;
            }
        }
        // D-229: planned turret slots are not usable build power. This opt-in
        // query ranks legal layout sites by completed assistants in range.
        // A failed site search is shared by all builders for five seconds.
        if (ai.frame < powerSiteRetry) return null;
        CCircuitDef@ nd = ai.GetCircuitDef(DefFor("nano"));
        const int required = d.GetName() == DefFor("fusion")
            ? AiMin(Global::RoleSettings::Tech::NukeRushTurrets, Global::RoleSettings::Tech::NukeRushFusionTurrets)
            : Global::RoleSettings::Tech::NukeRushTurrets;
        if (nd is null || nd.count - aiBuilderMgr.GetUnfinishedCount(nd) < required) {
            ProjectBlocked("completed-turrets",d,nd is null ? 0 : nd.count-aiBuilderMgr.GetUnfinishedCount(nd),required,
                nd is null ? 0 : aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::NANO),nd));
            return null;
        }
        powerSiteRetry = ai.frame + 5 * SECOND;
        // Compact maps have independent banks instead of the large box zones.
        // Keep the completed-power query, resource gates and five-second retry.
        const bool compact = CompactEco::Active();
        const int zoneCount = compact ? int(CompactEco::groups.length()) : Layout::ZoneCount();
        for (int z = 0; z < zoneCount; ++z) {
            const int slot = aiTerrainMgr.PackNearBuiltPower(compact ? CompactEco::zones[z] : Layout::ZoneAt(z), d,
                compact ? CompactEco::groups[z] : Layout::nanoGroup,
                compact ? Layout::LabFacing() : Layout::facing, Layout::TurretSeed(), 16.0f);
            if (slot < 0) continue;
            IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(type, Task::Priority::HIGH, d,
                aiTerrainMgr.GetReservationPos(slot), 0.0f, true, 300 * SECOND));
            if (t is null) {
                ProjectBlocked("enqueue-rejected",d,nd.count-aiBuilderMgr.GetUnfinishedCount(nd),required);
                aiTerrainMgr.ReleaseReservation(slot); return null;
            }
            if (!AiPinReservation(t, slot)) {
                ProjectBlocked("pin-rejected-slot-"+slot,d,nd.count-aiBuilderMgr.GetUnfinishedCount(nd),required);
                aiBuilderMgr.AbortTask(t);
                aiTerrainMgr.ReleaseReservation(slot);
                return null;
            }
            projectBlocker="";
            powerSiteRetry = 0;
            if (d.GetName() == DefFor("silo")) siloSiteFails = 0;
            return t;
        }
        ProjectBlocked("no-supported-site",d,nd.count-aiBuilderMgr.GetUnfinishedCount(nd),required);
        if (d.GetName() == DefFor("silo")) return SiloSiteFallback(d, nd);
        return null;
    }

    // Live Proving Grounds 12-05 AI 8 (TECH nuke rush): the packed search found no silo
    // site within the completed turrets' reach for 8+ minutes; the chain held at the silo
    // step and every constructor idled with the metal bank full. After a few failed
    // searches, native placement puts the silo as near the turrets as the ground allows.
    int siloSiteFails = 0;
    IUnitTask@ SiloSiteFallback(CCircuitDef@ d, CCircuitDef@ nd)
    {
        if (++siloSiteFails < Global::RoleSettings::Tech::NukeRushSiloSiteFallbackTries) return null;
        // the completed turrets' centre: one owned-unit pass per failed search (5 s apart)
        float sx = 0.0f, sz = 0.0f; int n = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ t = ai.GetTeamUnit(ids[i]);
            if (t is null || t.circuitDef !is nd || t.GetBuildProgress() < 1.0f) continue;
            const AIFloat3 p = t.GetPos(ai.frame);
            sx += p.x; sz += p.z; ++n;
        }
        AIFloat3 anchor = Layout::BaseCentre();
        if (n > 0) { anchor.x = sx / float(n); anchor.z = sz / float(n); }
        IUnitTask@ t = Builder::EnqueueNukeSilo(Global::AISettings::Side, anchor, SQUARE_SIZE * 32, 300 * SECOND);
        GenericHelpers::LogUtil("[TECH][NukeRush] no packed silo site after " + siloSiteFails + " searches: native site near "
            + n + " turrets at (" + int(anchor.x) + ", " + int(anchor.z) + ") " + (t is null ? "refused" : "ordered"), 1);
        if (t !is null) { siloSiteFails = 0; projectBlocker = ""; powerSiteRetry = 0; }
        return t;
    }

    // Later nuke-rush silos (owner, 2026-10-17): packed in the base layout's zones next to the
    // completed turrets, like the opening silo, without the opening's fusion/turret prerequisites.
    // Returns null when no zone has room; one failed search is shared for five seconds.
    int packedSiloRetry = 0;
    IUnitTask@ PackedSilo()
    {
        if (ai.frame < packedSiloRetry) return null;
        CCircuitDef@ d = ai.GetCircuitDef(DefFor("silo"));
        if (d is null || !d.IsAvailable(ai.frame)) return null;
        packedSiloRetry = ai.frame + 5 * SECOND;
        const bool compact = CompactEco::Active();
        const int zoneCount = compact ? int(CompactEco::groups.length()) : Layout::ZoneCount();
        for (int z = 0; z < zoneCount; ++z) {
            const int slot = aiTerrainMgr.PackNearBuiltPower(compact ? CompactEco::zones[z] : Layout::ZoneAt(z), d,
                compact ? CompactEco::groups[z] : Layout::nanoGroup,
                compact ? Layout::LabFacing() : Layout::facing, Layout::TurretSeed(), 16.0f);
            if (slot < 0) continue;
            IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::BIG_GUN, Task::Priority::HIGH, d,
                aiTerrainMgr.GetReservationPos(slot), 0.0f, true, 300 * SECOND));
            if (t is null) { aiTerrainMgr.ReleaseReservation(slot); return null; }
            if (!AiPinReservation(t, slot)) {
                aiBuilderMgr.AbortTask(t);
                aiTerrainMgr.ReleaseReservation(slot);
                return null;
            }
            packedSiloRetry = 0;
            GenericHelpers::LogUtil("[TECH][NukeRush] silo packed in layout zone " + z, 1);
            return t;
        }
        GenericHelpers::LogUtil("[TECH][NukeRush] no packed silo site in " + zoneCount + " layout zones", 1);
        return null;
    }

    IUnitTask@ Order(int i, Step@ s, CCircuitDef@ d, CCircuitUnit@ u)
    {
        const string key = s.key;
        if (key == "mex") {
            const float radius = (s.radius > 0.0f) ? s.radius : Global::RoleSettings::Tech::OpeningMexRadius;
            // ally-aware (D-072): the allies' ground and the spots nearer their starts are theirs
            IUnitTask@ t = aiEconomyMgr.EnqueueMexWithin(u, Global::Map::StartPos, radius, 0, true);
            // Owner 2026-12-01: never an ally's claimed spot (live AI 8 built on team 9's home spots).
            // At most 4 re-asks, each excluding the refused spots; native picks the next nearest.
            array<AIFloat3> allySpots;
            for (int attempt = 0; attempt < 4 && t !is null; ++attempt) {
                IBuilderTask@ order = cast<IBuilderTask>(t);
                if (order is null || !OwnedEconomy::AllyClaimedSpot(order.GetBuildPos())) break;
                const AIFloat3 at = order.GetBuildPos();
                GenericHelpers::LogUtil("[TECH][Chain] mex at (" + int(at.x) + ", " + int(at.z) + ") is ally team "
                    + aiEconomyMgr.MexSpotOwner(at) + "'s: skipped", 1);
                allySpots.insertLast(at);
                if (order.target is null && order.GetUnits().length() == 0) aiBuilderMgr.AbortTask(t);
                @t = aiEconomyMgr.EnqueueMexAvoiding(u, Global::Map::StartPos, radius, true, allySpots);
            }
            if (t is null && aiEconomyMgr.GetMexTaskCountWithin(Global::Map::StartPos, radius) == 0) {
                s.exhausted = true;
                GenericHelpers::LogUtil("[TECH][Chain] no open mex spot within " + int(radius) + ": mex step " + (i + 1) + " ends at " + Standing(s, d), 1);
            }
            return t;
        }
        if (key == "lab") return TechBuild::StartFactory(u);
        if (key == "alab") {
            // INV-242 (D-367): SUPPORT's advanced lab never precedes its local geothermal
            // while the geo step stands unskipped in the recipe
            for (uint k = 0; k < steps.length(); ++k) {
                if (steps[k].key != "geo" || (k < skipped.length() && skipped[k])) continue;
                CCircuitDef@ geo = ai.GetCircuitDef(steps[k].defName);
                if (geo !is null && geo.count == 0)
                    Invariants::Violation("INV-242", "support-geo", "SUPPORT ordered the advanced lab with no geothermal standing or framed and a vent within reach");
            }
            return Layout::T2LabTask(300 * SECOND,u);
        }
        if (key == "geo") {
            // D-367: native validates the vent and places on it; the engine's build-over
            // upgrade is LocalGeothermal's later (advanced) business
            if (d.maxThisUnit < 1) d.maxThisUnit = 1;
            IUnitTask@ gt = aiEconomyMgr.EnqueueLocalGeo(u, d, Global::Map::StartPos, Global::RoleSettings::Tech::LocalGeothermalRadius);
            if (gt !is null) GenericHelpers::LogUtil("[Geo] ordered " + d.GetName() + " by the chain (D-367)", 1);
            return gt;
        }
        if (key == "moho") {
            AIFloat3 at = Economy::MexTracker::GetNearestNonUpgradedMexInRange(u.GetPos(ai.frame), Global::Map::StartPos, Global::RoleSettings::MexUpgradeRadius);
            if (at.x < 0.0f) {
                if (NukeRush() && aiBuilderMgr.GetUnfinishedCount(d) == 0
                    && aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::MEXUP), d) == 0) s.exhausted = true;
                return null;
            }
            CCircuitUnit@ target = OwnedEconomy::NearestUpgradeTarget(u, d,
                Global::Map::StartPos, Global::RoleSettings::MexUpgradeRadius, true);
            // Never manufacture a position-only task: native admission checks
            // ownership, tier, live reachability and concurrent spot claims.
            // Rejection must let the income ladder consider energy instead.
            IUnitTask@ up = (target is null) ? null : aiEconomyMgr.EnqueueMexUpgrade(u, target);
            mohoBlockedUntil = (up is null) ? ai.frame + 30 * SECOND : 0;
            return up;
        }
        if (key == "nano") {
            if (NukeRush()) return RushBootstrap::Work(u);
            return Layout::NanoTask(u, Task::Priority::HIGH);
        }
        if (NukeRush() && (key == "fusion" || key == "silo"))
            return SupportedProject(d, key == "silo" ? Task::BuildType::BIG_GUN : Task::BuildType::ENERGY);
        if (key == "silo") {
            return Builder::EnqueueNukeSilo(Global::AISettings::Side, Layout::BaseCentre(), SQUARE_SIZE * 32, 300 * SECOND);
        }
        if (key == "gantry") {
            bool routed;   // D-114: a front factory cluster from +200 metal
            IUnitTask@ ft = TechFactories::Route(UnitHelpers::GetLandGantryForSide(Global::AISettings::Side), u, routed);
            if (routed) return ft;
            return Builder::EnqueueLandGantry(Global::AISettings::Side);
        }
        // D-103: both air plants placed by the layout (a turret stands); the old
        // spiral only when the layout has no site
        if (key == "ap" || key == "aap") {
            if (CompactEco::Active()) {
                IUnitTask@ ct = CompactEco::OrderFactory(d, u, 300 * SECOND);
                if (ct !is null) return ct;
            }
            IUnitTask@ lt = Layout::OrderFactory(d, 300 * SECOND);
            if (lt !is null) return lt;
            if (key == "ap") return Builder::EnqueueT1AirFactory(Global::AISettings::Side, Layout::BaseCentre(), SQUARE_SIZE * 32, 300 * SECOND);
        }
        if (key == "aap") return Builder::EnqueueT2AirPlant(Global::AISettings::Side, Layout::BaseCentre(), SQUARE_SIZE * 32, 300 * SECOND);   // D-080
        // D-080 phase 1: the cannon at the start position, native's site search;
        // high ground with sight beyond the front is KI-418
        if (key == "lrpc") return Builder::EnqueueLRPC(Global::AISettings::Side, Global::Map::StartPos, 400.0f, 300 * SECOND, Task::Priority::HIGH);
        // energy, the T2 turret: the turret box first, then the nearest free
        // footprint to the base centre (native packs it, D-066)
        if (key == "wind" && ai.GetWindCur() < Global::RoleSettings::Tech::ChainWindBootstrap) {
            // the first generator while the wind is down is a solar: a turbine
            // costs 175 energy the bank must lend and gives nothing back yet
            CCircuitDef@ solar = ai.GetCircuitDef(DefFor("solar"));
            CCircuitDef@ w = d;
            if (solar !is null && (w.count + solar.count) == 0) {
                GenericHelpers::LogUtil("[TECH][Chain] wind is " + int(ai.GetWindCur()) + " now and nothing generates: the first energy is a solar", 1);
                @d = solar;
            }
        }
        const Task::BuildType type = TypeFor(key);
        // short timeouts: an order nobody reaches is released in two minutes,
        // and the chain simply orders again
        IUnitTask@ t = Layout::Place(type, Task::Priority::HIGH, d, 120 * SECOND, u);
        // owner 2026-10-20: the chain's reactor is the one reactor commitment the
        // economy rows and the dedicated air constructor see (they assist it)
        if (t !is null && type == Task::BuildType::ENERGY && key == "afus") Builder::_SetEnergyBuildTask(t);
        if (t is null) {
            // Layout owns supported expansion and its bounded retry. An
            // unrestricted native fallback bypasses that ownership and corridors.
            GenericHelpers::LogUtil("[TECH][Chain] blocked layout for " + d.GetName() + "; support expansion retry pending", 2);
        }
        return t;
    }

    // D-074 (owner's rule, deterministic): while the T1 lab stands and no T1
    // constructor is alive, the commander's 300 build power goes on the lab -
    // the first constructor out is the early game's build power.
    int firstConLog = -100000;
    IUnitTask@ CommanderOnFirstConstructor(CCircuitUnit@ u)
    {
        if (!UnitHelpers::IsCommander(u.circuitDef)) return null;
        CCircuitUnit@ lab = Factory::primaryT1BotLab;
        if (lab is null || lab is u || Lifecycle::IsRetiring(lab)) return null;   // D-076
        if (TechFactories::IsSpamLab(lab)) return null;   // D-119
        if (NukeRush()) {
            // The first lab can consume the starting energy before a turbine
            // exists. Extra assistance cannot accelerate an energy-starved
            // constructor: let the commander execute the energy step instead.
            if (aiEconomyMgr.energy.current < 300.0f && aiEconomyMgr.energy.income < 90.0f) return null;
            // Definition counts include unfinished factory products. Keep the
            // commander assisting the first real constructor frame until it
            // completes; a frame at 1% is not replacement build power yet.
            array<Id>@ ids = ai.GetOwnedUnitIds();
            CCircuitUnit@ frame = null;
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ con = ai.GetTeamUnit(ids[i]);
                if (con is null || !UnitHelpers::IsT1BotConstructor(con.circuitDef.GetName())) continue;
                if (con.GetBuildProgress() >= 1.0f) return null;
                @frame = con;
            }
            if (frame !is null) return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 10 * SECOND));
        } else if (UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1BotConstructors()) > 0) return null;
        IUnitTask@ g = GuardHelpers::AssignWorkerGuard(u, lab, Task::Priority::HIGH, true, 20 * SECOND);
        if (g !is null && ai.frame - firstConLog > 30 * SECOND) {
            firstConLog = ai.frame;
            GenericHelpers::LogUtil("[TECH][Chain] the commander assists the T1 lab until the first constructor is out", 1);
        }
        return g;
    }

    bool RushExpansionWorker(CCircuitUnit@ u)
    {
        return (Builder::primaryT1BotConstructor !is null && u.id == Builder::primaryT1BotConstructor.id)
            || (wantCk >= 3 && Builder::secondaryT1BotConstructor !is null && u.id == Builder::secondaryT1BotConstructor.id);
    }

    IUnitTask@ Next(CCircuitUnit@ u)
    {
        if (!Active() || u is null || u.circuitDef is null) return null;
        if (NukeRush() && UnitHelpers::IsT2BotConstructor(u.circuitDef.GetName())) {
            // The second technology builder grows income while the first
            // opens the fusion. Do not serialize both workers behind the
            // turret/energy preparation steps; that loses the mex payback.
            CCircuitDef@ fusion = ai.GetCircuitDef(DefFor("fusion"));
            CCircuitDef@ nano = ai.GetCircuitDef(DefFor("nano"));
            CCircuitDef@ moho = ai.GetCircuitDef(DefFor("moho"));
            const int beforeFusion = AiMin(Global::RoleSettings::Tech::NukeRushMexUpgrades,
                Global::RoleSettings::Tech::NukeRushMexBeforeFusion);
            const bool incomeReady = moho !is null && moho.count - aiBuilderMgr.GetUnfinishedCount(moho) >= beforeFusion;
            const bool powerReady = nano !is null && nano.count - aiBuilderMgr.GetUnfinishedCount(nano)
                >= AiMin(Global::RoleSettings::Tech::NukeRushTurrets, Global::RoleSettings::Tech::NukeRushFusionTurrets);
            // The first available T2 worker starts fusion. Waiting for a
            // designated primary stranded the base while that unit finished a
            // distant fourth upgrade. The shared queued/frame checks below
            // already prevent duplicate fusion orders.
            const bool openProject = powerReady && incomeReady && fusion !is null && fusion.count == 0;
            if (!openProject && moho !is null && moho.count - aiBuilderMgr.GetUnfinishedCount(moho)
                < Global::RoleSettings::Tech::NukeRushMexUpgrades) {
                Step upgrade("moho", moho.GetName(), Global::RoleSettings::Tech::NukeRushMexUpgrades);
                IUnitTask@ task = moho.count + aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::MEXUP), moho)
                    < upgrade.target ? Order(-1, @upgrade, moho, u) : null;
                if (task !is null) return task;
                CCircuitUnit@ frame = aiBuilderMgr.FindUnfinishedNear(u.GetPos(ai.frame),
                    Global::RoleSettings::Tech::ChainAssistRadius, moho);
                if (frame !is null) return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 30 * SECOND));
            }
        }
        {
            IUnitTask@ g = CommanderOnFirstConstructor(u);
            if (g !is null) return g;
        }
        if (NukeRush() && !NukeConstructorsReady(1)
            && UnitHelpers::IsCommander(u.circuitDef)) {
            CCircuitUnit@ lab = Factory::primaryT2BotLab;
            if (lab !is null && lab.GetBuildProgress() >= 1.0f && !Lifecycle::IsRetiring(lab)) {
                // Do not divide a small metal income among new turret frames
                // and the technology constructor. Assist the actual unit frame
                // rather than walking a guard task into the factory footprint.
                array<Id>@ ids = ai.GetOwnedUnitIds();
                for (uint j = 0; j < ids.length(); ++j) {
                    CCircuitUnit@ con = ai.GetTeamUnit(ids[j]);
                    if (con !is null && UnitHelpers::IsT2BotConstructor(con.circuitDef.GetName())
                        && con.GetBuildProgress() < 1.0f
                        && MapHelpers::SqDist(u.GetPos(ai.frame), con.GetPos(ai.frame)) < 600.0f * 600.0f)
                        return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, con, 10 * SECOND));
                }
                return TechBuild::Wait(SECOND);
            }
        }
        // D-075: a cheap step's frame beside the builder is finished before
        // anything else (played: two turret frames were left to decay while
        // every builder walked to the fusion, which comes first in the chain)
        {
            const AIFloat3 here = u.GetPos(ai.frame);
            for (uint i = 0; i < steps.length(); ++i) {
                Step@ s = steps[i];
                if (NukeRush() && nukeStorageReleased && s.key == "mstor") continue;
                if (NukeRush() && s.key == "mex" && s.radius > Global::RoleSettings::Tech::OpeningMexRadius
                    && !RushExpansionWorker(u)) continue;
                if (NukeRush() && UnitHelpers::GetConstructorTier(u.circuitDef) >= 2
                    && (s.key == "mex" || s.key == "wind" || s.key == "solar" || s.key == "mstor" || s.key == "nano")) continue;
                CCircuitDef@ d = ai.GetCircuitDef(s.defName);
                if (d is null || (i < skipped.length() && skipped[i])) continue;
                if (d.costM >= Global::RoleSettings::Tech::ChainParallelCostM) continue;
                if (IsEnergyKey(s.key) && TechBuild::EnergyRetired(s.defName)) continue;   // D-077
                const int have = Standing(s, d);
                if (have >= s.target || aiBuilderMgr.GetUnfinishedCount(d) == 0) continue;
                CCircuitUnit@ frame = aiBuilderMgr.FindUnfinishedNear(here, Global::RoleSettings::Tech::ChainNearFrameRadius, d);
                if (frame is null) continue;
                Trace("finishes the frame beside it", int(i), s, have, u);
                return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND));
            }
        }
        bool unmet = false;   // some step is not met, whether or not this builder could help
        for (uint i = 0; i < steps.length(); ++i) {
            Step@ s = steps[i];
            const bool unmetBefore = unmet;
            if (NukeRush() && nukeStorageReleased && s.key == "mstor") continue;
            // Disallow both starting AND assisting distant expansion with the
            // slow commander / local technology worker. Merely setting can=false
            // below still falls through into the generic unfinished-frame assist.
            if (NukeRush() && s.key == "mex" && s.radius > Global::RoleSettings::Tech::OpeningMexRadius
                && !RushExpansionWorker(u)) continue;
            // D-080: an income step is climbed, not built: converters while energy
            // floats, T2 mex upgrades, the next advanced fusion, until metal income
            // reaches the target (the economy rows get the builder when the ladder
            // has nothing for it)
            if (s.key == "heavy") {
                if (!TechHeavyRush::Pending()) continue;
                unmet = true;
                return null; // ordinary economy rules remain available during production
            }
            if (s.key == "earlygantry") {
                if (TechGantry::EarlyComplete()) continue;
                unmet = true;
                // owner, 2026-10-19: a gantry still waiting (income, funding)
                // lets this builder on to the later steps, so the economy keeps
                // climbing (played: Hera Planum, no AFUS for 6.5 min, bank full)
                IUnitTask@ early = TechGantry::EarlyWork(u);
                if (early !is null) return early;
                continue;
            }
            if (s.key == "income" || s.key == "airfunding") {
                if (s.key == "airfunding" ? AirLabFunded(float(s.target))
                    : Economy::GetMinMetalIncomeLast10s() >= float(s.target)) continue;
                unmet = true;
                return Ladder(u, int(i), s);
            }
            CCircuitDef@ d = ai.GetCircuitDef(s.defName);
            if (d is null) continue;
            // T1 workers fund bootstrap energy in parallel. The sole scarce
            // technology builder must start mex upgrades as soon as it exits
            // the lab, rather than spending minutes building T1 turbines.
            if (NukeRush() && (s.key == "mex" || s.key == "wind" || s.key == "solar" || s.key == "mstor" || s.key == "nano")
                && UnitHelpers::GetConstructorTier(u.circuitDef) >= 2) continue;
            if ((s.key == "mex" || (NukeRush() && s.key == "moho")) && s.exhausted) continue;
            // an energy step the veto refuses (a fusion stands, D-077) is met from
            // then on: its turbines were reclaimed on purpose (played: the chain
            // rebuilt them and never completed)
            if (IsEnergyKey(s.key) && TechBuild::EnergyRetired(s.defName)) continue;
            // the first lab is reclaimed once the advanced lab begins (D-066): its step is met from then on
            if (s.key == "lab" && TechBuild::WasIntoT2()) continue;   // D-102: met for good once the T2 phase has begun
            // the advanced lab is reclaimed once the advanced fusion is under way (D-078): its step is met from then on
            if (s.key == "alab" && ((!TechHeavyRush::Pending() && TechBuild::IntoAfus()) || (NukeRush() && nukeLabReleased))) continue;
            // A local upgraded geo can supply the heavy foundation. Preserve
            // the dedicated nuke power recipe and every other strategy.
            if (s.key == "fusion" && TechHeavyRush::Pending() && !NukeRush()
                && LocalGeothermal::Output() >= Global::RoleSettings::Tech::HeavyRushStableEnergy) continue;
            if (i < skipped.length() && skipped[i]) continue;
            const int have = Standing(s, d);
            if (have >= s.target) continue;
            unmet = true;
            const int unfinished = aiBuilderMgr.GetUnfinishedCount(d);
            if (s.key == "gantry" && TechGantry::RecoveryEnabled() && TechBuild::EcoOnline()) {
                bool routed;
                IUnitTask@ work = TechFactories::Route(s.defName, u, routed);
                if (routed) return work;
            }
            // the current step: no progress for ChainStepStallSeconds skips it;
            // a frame under construction is progress (D-075; played: the
            // fusion was skipped at 11:21 while it was being built)
            // D-103: the advanced aircraft plant waits for the T1 air plant's air
            // constructor (only air constructors build it): not a stall
            // D-104: nor while the air constructor lives and the plant is not yet
            // framed (played: skipped while the constructor walked to the site)
            const bool waitsForAirCon = (s.key == "aap") && (AirConstructors() == 0 || unfinished == 0);
            // A selected heavy batch cannot consume floating energy until its
            // stable-power prerequisite exists. Keep this dependency even when
            // donations prevent the ordinary full-metal exception. Query only
            // on the fusion row; other TECH energy ordering remains unchanged.
            const bool requiredFusion = s.key == "fusion" && (NukeRush() || TechHeavyRush::RequiresFusion());
            // A builder that cannot build this step only passes it on the way to
            // a later one: it must not restart another step's clock (played:
            // Thermal Shock 2026-11-01, the commander and T1 constructors went on
            // to the advanced fusion step and reset the stuck mex-upgrade step's
            // clock every few seconds; never skipped, no advanced fusion by 13 min)
            if (stallStep != int(i) && !u.circuitDef.CanBuild(d)) {}
            else if (stallStep != int(i) || stallHave != have || unfinished > 0 || waitsForAirCon) { stallStep = int(i); stallHave = have; stallFrame = ai.frame; }
            // Required nuke prerequisites are never skipped. A queued project
            // may inherit time spent waiting for its supporting turret bank;
            // that old clock must not skip fusion while its builder approaches.
            else if (!NukeRush() && !requiredFusion && s.key != "ap" && s.key != "aap" && i + 1 < steps.length() && ai.frame - stallFrame > int(Global::RoleSettings::Tech::ChainStepStallSeconds) * SECOND) {
                // never the objective itself (played: an advanced fusion whose site
                // the engine refused was skipped and the chain declared itself done)
                skipped[i] = true;
                Invariants::ChainStepSkipped(s.key, unfinished);   // D-076: INV-003
                GenericHelpers::LogUtil("[TECH][Chain] step " + (i + 1) + "/" + steps.length() + " " + s.key + " " + have + "/" + s.target
                    + " made no progress for " + int(Global::RoleSettings::Tech::ChainStepStallSeconds) + " s: skipped", 1);
                continue;
            }
            int queued = aiBuilderMgr.GetQueuedBuildCount(int(TypeFor(s.key)), d);
            if (s.key == "silo") queued += aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::BIG_GUN), d);
            bool can = u.circuitDef.CanBuild(d);
            // The bounded upgrade assignment above owns parallel T2 income
            // work. Do not skip an unfinished fusion here: the next step is
            // the silo, whose energy draw would delay both projects.
            // Technology builders handle upgrades while T1 builders prepare
            // the local turret bank. Do not march the slow commander across
            // the mex triangle to assist every upgrade in sequence.
            if (NukeRush() && s.key == "moho" && !can) {
                // The commander can halve a nearby upgrade's construction
                // time. Distant expansion remains the constructor's job.
                if (UnitHelpers::IsCommander(u.circuitDef) && unfinished > 0) {
                    CCircuitUnit@ upgrade = aiBuilderMgr.FindUnfinishedNear(u.GetPos(ai.frame), 600.0f, d);
                    if (upgrade !is null) return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, upgrade, 30 * SECOND));
                }
                continue;
            }
            // the far mex step belongs to the constructors: the commander stays home
            if (s.key == "mex" && s.radius > Global::RoleSettings::Tech::OpeningMexRadius && UnitHelpers::IsCommander(u.circuitDef)) can = false;
            const bool cheap = (d.costM < Global::RoleSettings::Tech::ChainParallelCostM);
            // An order of this step that lost its builder (played: the engine drops
            // a builder off a fresh order without any event) is taken over by the
            // next builder that can build it, before anything else is ordered.
            bool staleQueue = false;
            if (queued > 0 && can) {
                IUnitTask@ q = aiBuilderMgr.FindQueuedTask(u, int(TypeFor(s.key)));
                IBuilderTask@ qb = (q is null) ? null : cast<IBuilderTask>(q);
                if (qb !is null && qb.buildDef is d) { Trace("takes the queued order", int(i), s, have, u); return q; }
                staleQueue = StaleQueue(int(i), have, unfinished);
            } else if (queued == 0 && int(i) < int(staleSince.length())) {
                staleSince[i] = -1;
            }
            // an order of ours that has no frame yet is invisible to both counts
            const bool pending = (pendingStep == int(i)) && (have == pendingHave) && (unfinished == 0) && (ai.frame - pendingFrame < 120 * SECOND);
            // D-461: a queued order nobody can take (its pinned slot failed, or it
            // is out of every builder's safe reach) stops counting after
            // ChainStaleQueuedSeconds. Played: Bismuth nuke silo waited 4 min
            // for one queued wind at 42 of 43 standing. pending bounds the
            // replacements to one per pending window.
            const int inFlight = unfinished + (staleQueue ? 0 : queued) + (pending ? 1 : 0);
            if (cheap) {
                // one per builder, in parallel: a solar is not worth a walk to assist
                if (!NukeRush() && !requiredFusion && can && have + inFlight < s.target && IsEnergyKey(s.key) && EnergyFloats() && !TechBuild::MetalFullLong()) {   // D-105: no converter hold with the metal bank full
                    Invariants::HeavyFusionDeferred(s.key);
                    stallFrame = ai.frame;   // waiting for need is not a stall (D-079)
                    Trace(FloatWhy(), int(i), s, have, u);
                    continue;
                }
                if (can && have + inFlight < s.target) {
                    IUnitTask@ t = Order(int(i), s, d, u);
                    if (t !is null) { pendingStep = int(i); pendingFrame = ai.frame; pendingHave = have; Trace("ordered", int(i), s, have + inFlight, u); return t; }
                }
                if (unfinished > 0) {
                    // near first; when nothing else is left to order, anywhere
                    CCircuitUnit@ frame = aiBuilderMgr.FindUnfinishedNear(u.GetPos(ai.frame), 600.0f, d);
                    // D-097: a turret step at its parallel limit assists the turret going up, wherever it is
                    if (frame is null && (have + inFlight >= s.target || (s.key == "nano" && Layout::TurretsCapped())))
                        @frame = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ChainAssistRadius, d);
                    if (frame !is null) { Trace("assist", int(i), s, have, u); return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND)); }
                }
                if (s.key == "mex" && s.exhausted) continue;
                // a builder that cannot build this step goes on to the next it can
                // (played: the commander idled two minutes while the constructors
                // fetched the far mexes); one that can, but has nothing to add,
                // is the economy rows' until the step stands
                // nothing to add to a cheap step in flight: on to the next step
                // (played: the advanced lab waited 84 s for the last turbine);
                // said at level 1 when the counts change (D-075: a turret step
                // went silent for four minutes)
                if (can) Trace("nothing to add (unfinished " + unfinished + ", queued " + queued + (pending ? ", pending" : "") + ")", int(i), s, have, u);
                continue;
            }
            // D-100: with the metal bank full for PowerAheadSeconds the upgrades are
            // not what the metal waits on (played: 9 upgrades one at a time, the
            // fusion 3 min later, 12,747 metal banked): an upgrade in flight keeps its
            // builder and the next builder goes on to the next step
            if (s.key == "moho" && (unfinished > 0 || queued > 0 || pending) && FusionBeforeMohos()) {
                Trace(TechBuild::MetalFullLong() ? "metal floats: an upgrade is in flight, on to the next step"
                    : "energy empty, metal rising: an upgrade is in flight, on to the fusion", int(i), s, have, u);
                continue;
            }
            if (unfinished > 0) {
                CCircuitUnit@ frame = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ChainAssistRadius, d);
                if (frame !is null) {
                    Trace("assist", int(i), s, have, u);
                    return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND));
                }
            }
            if (!can && !NukeRush()) continue;   // the next step this builder can build
            if (queued > 0 || pending) {
                // an order is out and no frame exists yet: the economy rows keep
                // this builder useful (played: waiting here stalled the base for
                // the five minutes an abandoned solar order took to time out)
                Trace(NukeRush() ? "order out; rendezvous" : "order out; economy meanwhile", int(i), s, have, u);
                return NukeRush() ? TechBuild::Wait(SECOND) : null;
            }
            if (!can) return TechBuild::Wait(SECOND);
            if (IsEnergyKey(s.key) && !requiredFusion && EnergyFloats() && !TechBuild::MetalFullLong()) {   // D-105
                Invariants::HeavyFusionDeferred(s.key);
                stallFrame = ai.frame;   // waiting for need is not a stall (D-079)
                Trace(FloatWhy(), int(i), s, have, u);
                return null;   // the economy rows: energy.convert eats the surplus
            }
            // D-098 (owner's rule): a dear frame and a turret at once stall the
            // early economy; with a turret going up and no build-power slot free
            // for this step (Layout::TurretSlots), every hand finishes the turret
            // first, then the step is ordered with that power
            if (!Layout::BuildSlotFree()) {
                CCircuitUnit@ tf = Layout::TurretFrame();
                if (tf !is null) {
                    Trace("finishes the turret first (no build-power slot)", int(i), s, have, u);
                    return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, tf, 60 * SECOND));
                }
            }
            IUnitTask@ t = Order(int(i), s, d, u);
            if (t !is null) { pendingStep = int(i); pendingFrame = ai.frame; pendingHave = have; Trace("ordered", int(i), s, have, u); return t; }
            if (s.key == "mex" && s.exhausted) continue;
            // no mex this builder can upgrade: on to the fusion and advanced
            // fusion rather than hold every T2 constructor here
            if (s.key == "moho" && !NukeRush() && ai.frame < mohoBlockedUntil) {
                // a blocked upgrade is waiting, not stalled: the step is never
                // skipped for it, and every ask tries it again first, so the
                // upgrades resume once the threat near the mex is gone
                stallFrame = ai.frame;
                // nor does it hold the chain open: with every other step met the
                // chain completes (the strategic rows wait on that) and the
                // economy rows take the remaining upgrades when they free up
                unmet = unmetBefore;
                Trace("no upgradable mex: on to the next step", int(i), s, have, u);
                continue;
            }
            // Live Proving Grounds 12-05 AI 8: both T2 constructors waited at the silo step
            // for 8+ min while 2 own T1 mexes stayed unupgraded (the rush's own upgrades stop at
            // NukeRushMexUpgrades and its chain keeps the dedicated upgraders away). While the
            // silo cannot be ordered, a T2 constructor upgrades an open mex instead.
            if (NukeRush() && s.key == "silo" && ai.frame >= mohoBlockedUntil
                && UnitHelpers::GetConstructorTier(u.circuitDef) == 2) {
                CCircuitDef@ moho = ai.GetCircuitDef(DefFor("moho"));
                if (moho !is null && u.circuitDef.CanBuild(moho)) {
                    Step upgrade("moho", moho.GetName(), 1);
                    IUnitTask@ up = Order(-1, @upgrade, moho, u);
                    if (up !is null) { Trace("silo waits: upgrades an open mex", int(i), s, have, u); return up; }
                }
            }
            Trace("cannot order yet", int(i), s, have, u);
            return null;
        }
        if (unmet) return null;   // this builder skipped what it cannot build; the chain goes on
        Complete();
        return null;
    }

    void Complete()
    {
        if (!done) {
            if (NukeRush()) {
                CCircuitDef@ siloDef = ai.GetCircuitDef(DefFor("silo"));
                array<Id>@ ids = ai.GetOwnedUnitIds();
                for (uint i = 0; i < ids.length(); ++i) {
                    CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                    if (u !is null && u.circuitDef is siloDef && u.GetBuildProgress() >= 1.0f) { nukeFundingSilo = u.id; break; }
                }
                nukeFundingUntil = ai.frame + Global::RoleSettings::Tech::NukeRushStockpileBudgetSeconds * SECOND;
                aiEconomyMgr.reclEnergyEff = RoleTech::economySwitched ? 0.0f : nukePreviousReclaim;
                Global::RoleSettings::Tech::MinimumT1ConstructorBots = nukePreviousT1Minimum;
                Global::RoleSettings::Tech::MinimumT2ConstructorBots = nukePreviousT2Minimum;
                GenericHelpers::LogUtil("[TECH][NukeRush] silo complete; normal economy resumes", 1);
            }
            done = true;
            GenericHelpers::LogUtil("[TECH][Chain] complete: objective " + objective + " reached at " + int((ai.frame - startFrame) / SECOND)
                + " s; the economy rules continue", 1);
            // D-080: the plan's next phase, if it has one
            array<Step@>@ next = TechPlan::NextPhase(objective);
            if (next !is null && next.length() > 0) {
                steps = next;
                skipped.resize(0); skipped.resize(steps.length());
                stallStep = -1; stallHave = -1; stallFrame = 0; pendingStep = -1; staleSince.resize(0); staleHave.resize(0);
                done = false; startFrame = ai.frame;
                objective = TechPlan::PhaseName();
                string line = "";
                for (uint i = 0; i < steps.length(); ++i) line += (i > 0 ? ", " : "") + steps[i].key + " " + steps[i].target;
                GenericHelpers::LogUtil("[TECH][Chain] plan " + objective + ": " + line, 1);
            }
        }
    }

    // D-080: one rung of the metal ladder for this builder.
    IUnitTask@ Ladder(CCircuitUnit@ u, int i, Step@ s)
    {
        const int have = int(Economy::GetMinMetalIncomeLast10s());
        if (EnergyFloats() && !TechBuild::MetalFullLong()) { Trace(FloatWhy(), i, s, have, u); return null; }   // energy.convert.float; D-105
        // T2 mex upgrades first: the cheapest metal there is
        CCircuitDef@ moho = ai.GetCircuitDef(DefFor("moho"));
        if (moho !is null && u.circuitDef.CanBuild(moho)) {
            // Income steps are not concrete definitions in Tick's cap lift.
            if (moho.maxThisUnit <= moho.count) moho.maxThisUnit = moho.count + 1;
            Step tmp("moho", DefFor("moho"), 99);
            IUnitTask@ t = Order(i, @tmp, moho, u);
            if (t !is null) { Trace("mex upgrade", i, s, have, u); return t; }
        }
        // then the next advanced fusion, every builder on one frame
        CCircuitDef@ afus = ai.GetCircuitDef(DefFor("afus"));
        if (afus is null) return null;
        const int building = aiBuilderMgr.GetUnfinishedCount(afus);
        // Complete one reactor before spending on another, even at full metal.
        if (building > 0) {
            CCircuitUnit@ frame = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ChainAssistRadius, afus);
            if (frame !is null) { Trace("assist the advanced fusion", i, s, have, u); return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND)); }
            return null;
        }
        if (!u.circuitDef.CanBuild(afus)) return null;
        if (aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY), afus) > 0) { Trace("advanced fusion order out", i, s, have, u); return null; }
        Step tmp2("afus", DefFor("afus"), 99);
        IUnitTask@ t2 = Order(i, @tmp2, afus, u);
        if (t2 !is null) Trace("advanced fusion ordered", i, s, have, u);
        return t2;
    }

    // D-080: an income step of the current phase is unmet (INV-011).
    bool LadderUnmet()
    {
        if (!Active()) return false;
        for (uint i = 0; i < steps.length(); ++i)
            if ((steps[i].key == "income" && Economy::GetMinMetalIncomeLast10s() < float(steps[i].target))
                || (steps[i].key == "airfunding" && !AirLabFunded(float(steps[i].target)))) return true;
        return false;
    }
}
