#include "../../helpers/units/unit_helpers.as"

// FRONT mini TECH eco pad (owner 2026-11-30; Front::EcoPad, on in experimental_balanced). "Change FRONTs to
// drop a mini-TECH eco pad after their second fusion, where it reserves a 4x4 compact nano pad and places AFUS
// and t2 extractors in a compact arrangement identical to how TECH does their t2 eco."
//   - The pad's ground is reserved at Front::EcoPadPlanSeconds (the base is still empty; headless 11-30: planned
//     mid-game it found no room), and it is used once Front::EcoPadAfterFusions fusions of ours are finished (any
//     faction's fusion or AFUS; geos are not fusions). It is planned by the same native transaction TECH's spine uses
//     (aiTerrainMgr.PlanEconomySpine): a 4 x 4 construction turret square (EcoPadRows < 6 keeps four columns),
//     one AFUS row of three and one T2 converter row of four on each wing, service bays at both ends, all in one
//     native zone. "T2 extractors" are read as T2 energy converters (metal makers): TECH's T2 eco pad has no
//     mex, and extractors stand only on metal spots. The plan never touches an ally's reserved ground (the native
//     plan refuses it), stays EcoPadNeighbourClearance off every ally start, grows away from allied starts
//     (expansion preferences) and is dropped when a T2 lab / gantry path of ours or an ally's crosses it
//     (Team::AllyPaths). One origin per call, every 10 s, cycling behind the start, its flanks, deeper and the
//     start itself, up to EcoPadPlanTries calls.
//   - AFUS: native and ladder AFUS orders are moved onto the pad's AFUS bays (nearest the turrets first),
//     pinned, at most EcoPadAfusInFlight open; a native order past that is aborted and its builder joins an
//     open pad order. With no free bay the native order stands (placed as before).
//   - T2 converters: every T2 converter order FrontOverflow places (native fill-in tidied, overflow cells, the
//     ladder) takes a free pad converter bay first, then the old gap-free blocks.
//   - Turrets: EcoPadFirstNanos once the pad has reactor or converter work, EcoPadNanosPerAfus more per AFUS
//     standing on the pad, EcoPadNanosInFlight at a time, the slot nearest the work under way; by a free FRONT
//     constructor asking for work (T2 constructors through the FRONT handler, the base / energy / released
//     converter seats after their fill work).
// Null guards: units are resolved per call and checked; task handles are checked for null / IsDead before use,
// pruned on every ask; casts to IBuilderTask are checked.
// Cost: planning is at most EcoPadPlanTries native calls of <= EcoPadCandidates memoised templates (about 30
// sites each), 10 s apart, once per game. Asks read one bay group (<= 16 ids) and test reach for at most 3 bays.
// Native AFUS orders are noted on TaskAdded (one cast) and swapped on the 1 s tick. Log [FRONT][Pad].
namespace FrontEcoPad {
    const string PAD = "front.pad";
    bool On() { return Global::RoleSettings::Front::EcoPad && Global::AISettings::Role == AiRole::FRONT; }

    int zone = 0, supportGroup = 0, reactorGroup = 0, converterGroup = 0, facing = 0;
    AIFloat3 centre = AIFloat3(-1.0f, 0.0f, -1.0f);
    bool loaded = false;
    bool givenUp = false;
    int tries = 0;
    int retryAfter = 0;
    bool ordering = false;      // our own Enqueue in progress (TaskAdded must not note it as native)

    array<IUnitTask@> afusTasks, convTasks, nanoTasks;
    array<int> afusSlots, convSlots, nanoSlots;
    array<IUnitTask@> natives;  // native AFUS orders noted on TaskAdded
    array<int> nativeSeen;

    string Side() { return Global::AISettings::Side; }
    CCircuitDef@ NanoDef() { return ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Side())); }
    CCircuitDef@ AfusDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Side())); }
    CCircuitDef@ ConvDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Side())); }

    void Load()
    {
        if (loaded) return;
        loaded = true;
        zone = aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0);
        supportGroup = aiTerrainMgr.GetLayoutInt(PAD + ".support", 0);
        reactorGroup = aiTerrainMgr.GetLayoutInt(PAD + ".reactor", 0);
        converterGroup = aiTerrainMgr.GetLayoutInt(PAD + ".converter", 0);
        facing = aiTerrainMgr.GetLayoutInt(PAD + ".facing", 0);
        centre = AIFloat3(float(aiTerrainMgr.GetLayoutInt(PAD + ".x", -1)), 0.0f, float(aiTerrainMgr.GetLayoutInt(PAD + ".z", -1)));
        givenUp = aiTerrainMgr.GetLayoutInt(PAD + ".given_up", 0) != 0;
        tries = aiTerrainMgr.GetLayoutInt(PAD + ".tries", 0);
    }
    bool Active() { if (!On()) return false; Load(); return zone > 0; }
    // Headless g1 (All That Glitters 11-30, 12 FRONTs): planned only after the second fusion, 3 of 4 FRONTs
    // found no room (their bases were full by 20-38 min) and the fourth got 10 of 30 slots. The ground is
    // now reserved early (EcoPadPlanSeconds, base still empty) and the pad is used from the second fusion.
    bool opened = false;
    bool InUse() { return Active() && opened; }
    int nativeSeenCount = 0, nativeMoved = 0, nativeKept = 0;
    int keptLog = -100000;

    // ---- trigger --------------------------------------------------------------------------------------
    // Fusions and AFUS of any faction (rezzed ones included), finished; geothermals are not fusions here.
    const array<string> Reactors = {"armfus", "corfus", "legfus", "armckfus", "armuwfus", "coruwfus", "armafus", "corafus", "legafus"};
    int FinishedFusions()
    {
        int n = 0;
        for (uint i = 0; i < Reactors.length(); ++i) n += FrontEcoLadder::Done(Reactors[i]);
        return n;
    }

    // ---- planning -------------------------------------------------------------------------------------
    AIFloat3 Clamp(const AIFloat3 &in p)
    {
        const float w = float(aiTerrainMgr.GetTerrainWidth()), h = float(aiTerrainMgr.GetTerrainHeight());
        const float m = AiMin(256.0f, AiMin(w, h) * 0.25f);
        return AIFloat3(AiMax(m, AiMin(w - m, p.x)), 0.0f, AiMax(m, AiMin(h - m, p.z)));
    }
    // Behind the start (away from the front), its two flanks, deeper, then the start itself.
    AIFloat3 Origin(int k, int f)
    {
        const AIFloat3 start = Global::Map::StartPos;
        const AIFloat3 fwd = FrontEcoBlocks::Forward(f), side = FrontEcoBlocks::Side(f);
        const int i = k % 5;
        if (i == 0) return Clamp(start - fwd * 400.0f);
        if (i == 1) return Clamp(start - fwd * 300.0f + side * 640.0f);
        if (i == 2) return Clamp(start - fwd * 300.0f - side * 640.0f);
        if (i == 3) return Clamp(start - fwd * 900.0f);
        return Clamp(start);
    }
    // Allied starts (not ours), at most 16: the pad grows away from them. Startup-style value snapshot.
    array<AIFloat3> AllyStarts()
    {
        array<AIFloat3> result;
        if (Global::RoleSettings::Front::EcoPadAllyRadius <= 0.0f) return result;
        for (int i = 0; i < aiSetupMgr.GetScriptStartCount() && result.length() < 16; ++i) {
            if (aiSetupMgr.IsScriptStartEnemy(i)) continue;
            const AIFloat3 pos = aiSetupMgr.GetScriptStart(i);
            if (MapHelpers::SqDist(pos, Global::Map::StartPos) < 64.0f * 64.0f) continue;
            result.insertLast(pos);
        }
        return result;
    }
    void ForgetPlan()
    {
        aiTerrainMgr.SetLayoutInt(PAD + ".zone", 0);
        zone = 0; supportGroup = 0; reactorGroup = 0; converterGroup = 0;
    }
    bool Plan()
    {
        if (givenUp || ai.frame < retryAfter) return false;
        retryAfter = ai.frame + 10 * SECOND;
        CCircuitDef@ nano = NanoDef();
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ conv = ConvDef();
        if (nano is null || afus is null || conv is null) {
            givenUp = true; aiTerrainMgr.SetLayoutInt(PAD + ".given_up", 1);
            GenericHelpers::LogUtil("[FRONT][Pad] no turret / AFUS / T2 converter for " + Side() + ": no pad", 1);
            return false;
        }
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) {
            givenUp = true; aiTerrainMgr.SetLayoutInt(PAD + ".given_up", 1);
            GenericHelpers::LogUtil("[FRONT][Pad] native layout refused: no pad", 1);
            return false;
        }
        int f = FrontLayout::ForwardFacing();
        if (f < 0 || f > 3) f = 0;
        const AIFloat3 origin = Origin(tries, f);
        tries++;
        aiTerrainMgr.SetLayoutInt(PAD + ".tries", tries);
        const array<AIFloat3> prefs = AllyStarts();
        bool planned = aiTerrainMgr.PlanEconomySpine(PAD, nano, afus, conv, origin, f,
            Global::RoleSettings::Front::EcoPadRows, Global::RoleSettings::Front::EcoPadServiceDepth,
            Global::RoleSettings::Front::EcoPadCandidates, Global::RoleSettings::Front::EcoPadSearchRadius,
            Global::RoleSettings::Front::EcoPadNeighbourClearance, Global::RoleSettings::Front::EcoPadReactors,
            prefs, prefs.length() > 0 ? Global::RoleSettings::Front::EcoPadAllyRadius : 0.0f);
        if (planned) {
            loaded = false; Load();
            // owner 2026-11-27: never over a T2 lab / gantry path, ours or an ally's (systems/team/ally_paths.as)
            const AIFloat3 lo = aiTerrainMgr.GetZoneCorner(zone, false), hi = aiTerrainMgr.GetZoneCorner(zone, true);
            const AIFloat3 mid((lo.x + hi.x) * 0.5f, 0.0f, (lo.z + hi.z) * 0.5f);
            const float half = sqrt(MapHelpers::SqDist(lo, hi)) * 0.5f;
            if (zone <= 0 || Team::AllyPaths::OnPath(mid, half + Global::RoleSettings::Front::AllyPathBlockPad)) {
                if (zone > 0) aiTerrainMgr.ReleaseZone(zone);
                ForgetPlan();
                planned = false;
                GenericHelpers::LogUtil("[FRONT][Pad] site " + int(mid.x) + "," + int(mid.z) + " dropped: a T2 lab / gantry path crosses it", 1);
            }
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (planned) {
            GenericHelpers::LogUtil("[FRONT][Pad] pad at " + int(centre.x) + "," + int(centre.z) + " facing " + facing
                + " columns=" + aiTerrainMgr.GetLayoutInt(PAD + ".columns", 0) + " rows=" + aiTerrainMgr.GetLayoutInt(PAD + ".rows", 0)
                + " turrets=" + aiTerrainMgr.GetGroupCount(supportGroup, false) + " afusBays=" + aiTerrainMgr.GetGroupCount(reactorGroup, false)
                + " converterBays=" + aiTerrainMgr.GetGroupCount(converterGroup, false) + " zone=" + zone
                + " | origin " + ((tries - 1) % 5 + 1) + " of 5, try " + tries + ", allies " + prefs.length()
                + ", fusions " + FinishedFusions() + " at " + FrontEcoLadder::Clock(ai.frame), 1);
            return true;
        }
        GenericHelpers::LogUtil("[FRONT][Pad] no pad site at origin " + int(origin.x) + "," + int(origin.z) + " (try " + tries
            + " of " + Global::RoleSettings::Front::EcoPadPlanTries + ")", 1);
        if (tries >= Global::RoleSettings::Front::EcoPadPlanTries) {
            givenUp = true; aiTerrainMgr.SetLayoutInt(PAD + ".given_up", 1);
            GenericHelpers::LogUtil("[FRONT][Pad] no pad after " + tries + " tries: AFUS and converters placed as before", 1);
        }
        return false;
    }

    // ---- bays -----------------------------------------------------------------------------------------
    void Prune(array<IUnitTask@>@ tasks, array<int>@ slots)
    {
        for (int i = int(tasks.length()) - 1; i >= 0; --i)
            if (tasks[i] is null || tasks[i].IsDead()) { tasks.removeAt(uint(i)); slots.removeAt(uint(i)); }
    }
    bool Holds(array<IUnitTask@>@ tasks, IUnitTask@ t)
    {
        if (t is null || t.IsDead()) return false;
        for (uint i = 0; i < tasks.length(); ++i) if (tasks[i] is t) return true;
        return false;
    }
    bool IsPadTask(IUnitTask@ t) { return t !is null && !t.IsDead() && (Holds(afusTasks, t) || Holds(convTasks, t) || Holds(nanoTasks, t)); }
    // Native's re-ask keeps a builder on its pad order (manager/builder.as, after the ladder's Keep)
    bool Keep(CCircuitUnit@ u) { return Active() && u !is null && IsPadTask(u.task); }

    // Slots of group (def d) in state; -1 state = any
    int Count(int group, CCircuitDef@ d, int state)
    {
        if (group <= 0 || d is null) return 0;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(zone, group, d, ids);
        if (state < 0) return int(ids.length());
        int n = 0;
        for (uint i = 0; i < ids.length(); ++i) if (aiTerrainMgr.GetReservationState(ids[i]) == state) ++n;
        return n;
    }
    // The free bay of group nearest anchor that u can reach (u null: any free bay); -1 if none.
    // At most 3 reach tests; held bays are never released (they are the pad's own plan).
    int Bay(int group, CCircuitDef@ d, CCircuitUnit@ u, const AIFloat3 &in anchor)
    {
        if (group <= 0 || d is null) return -1;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(zone, group, d, ids);
        const float reach = u is null ? 0.0f : u.circuitDef.GetBuildDistance();
        for (int attempt = 0; attempt < 3; ++attempt) {
            int best = -1, bestIndex = -1;
            float bestSq = 1.0e30f;
            for (uint i = 0; i < ids.length(); ++i) {
                if (ids[i] < 0 || aiTerrainMgr.GetReservationState(ids[i]) != 0 || !aiTerrainMgr.IsReservationBuildable(ids[i])) continue;
                const float sq = MapHelpers::SqDist(aiTerrainMgr.GetReservationPos(ids[i]), anchor);
                if (sq < bestSq) { bestSq = sq; best = ids[i]; bestIndex = int(i); }
            }
            if (best < 0) return -1;
            if (u is null || aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(best), reach)) return best;
            ids[bestIndex] = -1;
        }
        return -1;
    }
    IUnitTask@ Order(Task::BuildType type, CCircuitDef@ d, int slot)
    {
        if (d is null || slot < 0 || aiTerrainMgr.GetReservationState(slot) != 0) return null;
        ordering = true;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(type, Task::Priority::HIGH, d, aiTerrainMgr.GetReservationPos(slot), 0.0f, true, 180 * SECOND));
        ordering = false;
        if (t is null) return null;
        if (!AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); return null; }
        IBuilderTask@ bt = cast<IBuilderTask>(t);
        // native's unlogged auto-aborts (the reach/threat check on the walk, the converter bank rule) end pad
        // orders 0-3 s after they are given (front_overflow.as, arm D); the 180 s timeout still ends them
        if (bt !is null) bt.canAutoAbort = false;
        return t;
    }
    string Where(int slot) { const AIFloat3 p = aiTerrainMgr.GetReservationPos(slot); return int(p.x) + "," + int(p.z); }

    // ---- AFUS -----------------------------------------------------------------------------------------
    // A pad AFUS order for u: a new one on the nearest free bay while fewer than EcoPadAfusInFlight are open,
    // else an open one (u joins it); null when the pad has no free bay (native placement stands).
    IUnitTask@ Reactor(CCircuitUnit@ u, const string &in why)
    {
        if (!InUse() || u is null || u.circuitDef is null) return null;
        CCircuitDef@ afus = AfusDef();
        if (afus is null || !u.circuitDef.CanBuild(afus)) return null;
        Prune(afusTasks, afusSlots);
        if (int(afusTasks.length()) >= AiMax(1, Global::RoleSettings::Front::EcoPadAfusInFlight)) {
            // the open order with the fewest builders
            IUnitTask@ best = null;
            uint fewest = 1000;
            for (uint i = 0; i < afusTasks.length(); ++i) {
                const uint n = afusTasks[i].GetUnits().length();
                if (n < fewest) { fewest = n; @best = afusTasks[i]; }
            }
            return best;
        }
        const int slot = Bay(reactorGroup, afus, u, centre);
        if (slot < 0) return null;
        IUnitTask@ t = Order(Task::BuildType::ENERGY, afus, slot);
        if (t is null) return null;
        afusTasks.insertLast(t); afusSlots.insertLast(slot);
        GenericHelpers::LogUtil("[FRONT][Pad] AFUS " + (Count(reactorGroup, afus, -1) - Count(reactorGroup, afus, 0)) + "/" + Count(reactorGroup, afus, -1)
            + " slot=" + slot + " at " + Where(slot) + " by " + u.circuitDef.GetName() + " " + u.id + " (" + why + ")"
            + " | M +" + int(Economy::GetMinMetalIncomeLast10s()) + " bank " + int(aiEconomyMgr.metal.current)
            + " E +" + int(aiEconomyMgr.energy.income), 1);
        return t;
    }
    // Front_BuilderAiMakeTask: native's default task is an AFUS order: the pad's instead (null keeps native's)
    IUnitTask@ TidyReactor(CCircuitUnit@ u, IBuilderTask@ nat)
    {
        if (!InUse() || u is null || nat is null || nat.IsDead() || IsPadTask(nat) || nat.target !is null) return null;
        CCircuitDef@ afus = AfusDef();
        if (afus is null || !(nat.buildDef is afus)) return null;
        nativeSeenCount++;
        IUnitTask@ t = Reactor(u, "native default task moved to the pad");
        if (t is null) { Kept(u, "default task"); return null; }
        nativeMoved++;
        aiBuilderMgr.AbortTask(nat);
        return t;
    }
    // Front_BuilderAiTaskAdded: native AFUS orders reach builders without our AiMakeTask too (build chain,
    // native economy); noted here and moved on the next tick while nobody has framed them
    void NoteNative(IUnitTask@ task)
    {
        if (ordering || task is null || !InUse()) return;
        IBuilderTask@ b = cast<IBuilderTask>(task);
        if (b is null || b.GetBuildType() != int(Task::BuildType::ENERGY)) return;
        CCircuitDef@ afus = AfusDef();
        if (afus is null || !(b.buildDef is afus)) return;
        natives.insertLast(task); nativeSeen.insertLast(ai.frame);
        nativeSeenCount++;
    }
    // Why a native AFUS order stayed where native put it (throttled diagnostic)
    void Kept(CCircuitUnit@ u, const string &in from)
    {
        nativeKept++;
        if (ai.frame - keptLog < 30 * SECOND) return;
        keptLog = ai.frame;
        CCircuitDef@ afus = AfusDef();
        const int free = Count(reactorGroup, afus, 0);
        string why = free == 0 ? "no free AFUS bay" : (u is null ? "no builder" : "no free bay in reach of " + u.circuitDef.GetName() + " " + u.id);
        if (u !is null && afus !is null && !u.circuitDef.CanBuild(afus)) why = u.circuitDef.GetName() + " cannot build " + afus.GetName();
        GenericHelpers::LogUtil("[FRONT][Pad] native AFUS order (" + from + ") kept: " + why + " | bays free " + free + "/" + Count(reactorGroup, afus, -1)
            + ", open pad AFUS " + afusTasks.length(), 1);
    }
    void SwapNatives()
    {
        for (int i = int(natives.length()) - 1; i >= 0; --i) {
            IBuilderTask@ b = cast<IBuilderTask>(natives[i]);
            const int seen = nativeSeen[i];
            if (b is null || b.IsDead() || b.target !is null || IsPadTask(b)) { natives.removeAt(uint(i)); nativeSeen.removeAt(uint(i)); continue; }
            array<CCircuitUnit@>@ on = b.GetUnits();
            CCircuitUnit@ u = (on is null || on.length() == 0) ? null : on[0];
            if (u is null || ai.GetTeamUnit(u.id) is null) {
                // no builder yet: wait for native's assignment up to 20 s (an unstaffed AFUS order is never picked
                // up while the energy bank is full, front_eco_ladder.as)
                if (ai.frame - seen >= 20 * SECOND) { natives.removeAt(uint(i)); nativeSeen.removeAt(uint(i)); }
                continue;
            }
            natives.removeAt(uint(i)); nativeSeen.removeAt(uint(i));
            IUnitTask@ t = Reactor(u, "native order moved to the pad");
            if (t is null) { Kept(u, "task added"); continue; }   // no free bay: native's order stands
            nativeMoved++;
            aiBuilderMgr.AbortTask(b);
            if (ai.GetTeamUnit(u.id) !is null) aiBuilderMgr.AssignTask(u, t);
        }
    }

    // ---- T2 converters --------------------------------------------------------------------------------
    // FrontOverflow::OrderCell: the pad's free converter bay first (u may be null: native assigns a builder)
    IUnitTask@ Converter(CCircuitUnit@ u, CCircuitDef@ d, const string &in why)
    {
        if (!InUse() || d is null || !(d is ConvDef())) return null;
        if (u !is null && (u.circuitDef is null || !u.circuitDef.CanBuild(d))) return null;
        Prune(convTasks, convSlots);
        const int slot = Bay(converterGroup, d, u, centre);
        if (slot < 0) return null;
        IUnitTask@ t = Order(Task::BuildType::CONVERT, d, slot);
        if (t is null) return null;
        convTasks.insertLast(t); convSlots.insertLast(slot);
        GenericHelpers::LogUtil("[FRONT][Pad] T2 converter " + (Count(converterGroup, d, -1) - Count(converterGroup, d, 0)) + "/" + Count(converterGroup, d, -1)
            + " slot=" + slot + " at " + Where(slot) + (u is null ? "" : " by " + u.circuitDef.GetName() + " " + u.id) + " (" + why + ")"
            + " | E +" + int(aiEconomyMgr.energy.income) + " pull " + int(aiEconomyMgr.energy.pull)
            + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage), 1);
        return t;
    }

    // ---- turrets --------------------------------------------------------------------------------------
    int nanoLog = -100000;
    // Where the pad's work is: the nearest open AFUS / converter order's bay, else the pad centre
    AIFloat3 WorkAnchor()
    {
        for (uint i = 0; i < afusTasks.length(); ++i) if (afusTasks[i] !is null && !afusTasks[i].IsDead()) return aiTerrainMgr.GetReservationPos(afusSlots[i]);
        for (uint i = 0; i < convTasks.length(); ++i) if (convTasks[i] !is null && !convTasks[i].IsDead()) return aiTerrainMgr.GetReservationPos(convSlots[i]);
        return centre;
    }
    IUnitTask@ Turret(CCircuitUnit@ u)
    {
        if (!InUse() || u is null || u.circuitDef is null || UnitHelpers::IsCommander(u.circuitDef)) return null;
        if (Holds(nanoTasks, u.task)) return u.task;
        CCircuitDef@ nano = NanoDef();
        if (nano is null || !u.circuitDef.CanBuild(nano) || !FrontFactoryNanos::Free(u)) return null;
        if (aiEconomyMgr.isEnergyStalling || aiEconomyMgr.metal.current < nano.costM) return null;
        Prune(nanoTasks, nanoSlots);
        Prune(afusTasks, afusSlots);
        Prune(convTasks, convSlots);
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ conv = ConvDef();
        const int reactorsUsed = Count(reactorGroup, afus, -1) - Count(reactorGroup, afus, 0);
        const int convertersUsed = Count(converterGroup, conv, -1) - Count(converterGroup, conv, 0);
        if (reactorsUsed + convertersUsed == 0) return null;   // nothing on the pad to help yet
        const int slots = Count(supportGroup, nano, -1);
        const int target = AiMin(slots, Global::RoleSettings::Front::EcoPadFirstNanos
            + Global::RoleSettings::Front::EcoPadNanosPerAfus * Count(reactorGroup, afus, 3));
        const int used = slots - Count(supportGroup, nano, 0);   // ordered, framed or standing
        if (used >= target) return null;
        if (int(nanoTasks.length()) >= AiMax(1, Global::RoleSettings::Front::EcoPadNanosInFlight)) {
            for (uint i = 0; i < nanoTasks.length(); ++i)
                if (nanoTasks[i].GetUnits().length() == 0 && aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(nanoSlots[i]), u.circuitDef.GetBuildDistance()))
                    return nanoTasks[i];   // an open turret order nobody is on
            return null;
        }
        const int slot = Bay(supportGroup, nano, u, WorkAnchor());
        if (slot < 0) return null;
        // the energy-based turret cap is lifted by one for it, as for a gantry caretaker
        if (nano.maxThisUnit >= 0 && nano.count >= nano.maxThisUnit) nano.maxThisUnit = nano.count + 1;
        IUnitTask@ t = Order(Task::BuildType::NANO, nano, slot);
        if (t is null) return null;
        nanoTasks.insertLast(t); nanoSlots.insertLast(slot);
        if (ai.frame - nanoLog >= 10 * SECOND) {
            nanoLog = ai.frame;
            GenericHelpers::LogUtil("[FRONT][Pad] turret " + (used + 1) + "/" + target + " (of " + slots + ") slot=" + slot + " at " + Where(slot)
                + " by " + u.circuitDef.GetName() + " " + u.id + " | pad AFUS " + reactorsUsed + " converters " + convertersUsed, 1);
        }
        return t;
    }
    // manager/builder.as, the seated T1 constructors: not the commander or expansion seat, the converter seat
    // only once released (as FrontConstructors::FillWork)
    IUnitTask@ SeatTurret(CCircuitUnit@ u)
    {
        if (!Active() || u is null) return null;
        const int seat = FrontConstructors::Seat(u.id);
        if (seat == FrontConstructors::COMMANDER || seat == FrontConstructors::EXPANSION) return null;
        if (seat == FrontConstructors::CONVERTER && !FrontConstructors::ConverterReleased()) return null;
        return Turret(u);
    }

    // ---- tick (Front_MainUpdate, every second) --------------------------------------------------------
    int statusLog = -100000;
    void Tick()
    {
        if (!On()) return;
        Load();
        if (zone <= 0) {
            if (givenUp || ai.frame < retryAfter || ai.frame < Global::RoleSettings::Front::EcoPadPlanSeconds * SECOND) return;
            Plan();
            return;
        }
        if (!opened) {
            if (FinishedFusions() < AiMax(1, Global::RoleSettings::Front::EcoPadAfterFusions)) return;
            opened = true;
            CCircuitDef@ n0 = NanoDef();
            CCircuitDef@ a0 = AfusDef();
            CCircuitDef@ c0 = ConvDef();
            GenericHelpers::LogUtil("[FRONT][Pad] pad opens at " + FrontEcoLadder::Clock(ai.frame) + ": " + FinishedFusions() + " fusions finished"
                + " | free turret " + Count(supportGroup, n0, 0) + "/" + Count(supportGroup, n0, -1)
                + " AFUS " + Count(reactorGroup, a0, 0) + "/" + Count(reactorGroup, a0, -1)
                + " converter " + Count(converterGroup, c0, 0) + "/" + Count(converterGroup, c0, -1), 1);
        }
        SwapNatives();
        if (ai.frame - statusLog < 60 * SECOND) return;
        statusLog = ai.frame;
        CCircuitDef@ nano = NanoDef();
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ conv = ConvDef();
        GenericHelpers::LogUtil("[FRONT][Pad] status at " + FrontEcoLadder::Clock(ai.frame)
            + " | turrets " + Count(supportGroup, nano, 3) + " standing, " + Count(supportGroup, nano, 2) + " framed of " + Count(supportGroup, nano, -1)
            + " | AFUS " + Count(reactorGroup, afus, 3) + " standing, " + Count(reactorGroup, afus, 2) + " framed, " + Count(reactorGroup, afus, 1) + " ordered of " + Count(reactorGroup, afus, -1)
            + " | converters " + Count(converterGroup, conv, 3) + " standing, " + Count(converterGroup, conv, 2) + " framed of " + Count(converterGroup, conv, -1)
            + " | open orders AFUS " + afusTasks.length() + " conv " + convTasks.length() + " turret " + nanoTasks.length()
            + " | native AFUS seen " + nativeSeenCount + " moved " + nativeMoved + " kept " + nativeKept
            + " | E +" + int(aiEconomyMgr.energy.income) + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage)
            + " M +" + int(Economy::GetMinMetalIncomeLast10s()), 1);
    }

    // Front_BuilderAiTaskRemoved: how a pad order ended
    void TaskRemoved(IUnitTask@ task, bool done)
    {
        if (task is null || !InUse()) return;
        string what = "";
        int slot = -1;
        for (uint i = 0; i < afusTasks.length() && slot < 0; ++i) if (afusTasks[i] is task) { what = "AFUS"; slot = afusSlots[i]; }
        for (uint i = 0; i < convTasks.length() && slot < 0; ++i) if (convTasks[i] is task) { what = "T2 converter"; slot = convSlots[i]; }
        for (uint i = 0; i < nanoTasks.length() && slot < 0; ++i) if (nanoTasks[i] is task) { what = "turret"; slot = nanoSlots[i]; }
        if (slot < 0) return;
        IBuilderTask@ bt = cast<IBuilderTask>(task);
        const bool framed = bt !is null && bt.target !is null;
        if (done && what == "turret") return;   // turrets are counted in the status line
        GenericHelpers::LogUtil("[FRONT][Pad] " + what + " slot=" + slot + " order ended " + (done ? "done" : "unbuilt")
            + (framed ? ", frame stands" : ", no frame") + ", builders " + task.GetUnits().length(), 1);
    }
}
