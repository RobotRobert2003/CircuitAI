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
//   - Owner 2026-12-02 ("small-as-possible eco pad"): once the pad is open and its free AFUS bays drop to
//     EcoPadExtraFreeBays or fewer, the next pad of the same 4 x 4 layout is reserved beside the pads already held
//     (up to EcoPadMaxPads), so the tight AFUS ground is held before the base fills. Bays fill pad by pad.
//   - Owner 2026-12-02: "once the tightly-packed AFUS sites no longer have room, accept other sites that are close
//     enough that half the built turrets can aid in construction". With no free AFUS bay on any pad, an AFUS goes
//     on an overflow site near a pad, only where at least half of that pad's standing turrets (all its turret slots
//     while none stands) are within a turret's build distance of the site centre; nearest the pad first.
//   - AFUS: native and ladder AFUS orders are moved onto pad bays or overflow sites, pinned, at most
//     EcoPadAfusInFlight open; a native order past that is aborted and its builder joins an open pad order. With
//     no bay and no overflow site the native order stands (placed as before).
//   - T2 converters: every T2 converter order FrontOverflow places (native fill-in tidied, overflow cells, the
//     ladder) takes a free pad converter bay first, then the old gap-free blocks.
//   - Turrets: per pad, EcoPadFirstNanos once it has reactor or converter work, EcoPadNanosPerAfus more per AFUS
//     standing on it or on its overflow sites, EcoPadNanosInFlight at a time, the slot nearest the work under
//     way; by a free FRONT constructor asking for work (T2 constructors through the FRONT handler, the base /
//     energy / released converter seats after their fill work).
// Null guards: units are resolved per call and checked; task handles are checked for null / IsDead before use,
// pruned on every ask; casts to IBuilderTask are checked.
// Cost: planning is at most EcoPadPlanTries native calls of <= EcoPadCandidates memoised templates (about 30
// sites each), 10 s apart, once per pad. Asks read the pads' bay groups (<= 16 ids each) and test reach for at
// most 3 bays. An overflow search is at most EcoPadOverflowCandidates CanReserveBuilding probes per pad, each with
// one distance test per turret slot (<= 16), and is retried no sooner than 20 s after it found nothing. Native
// AFUS orders are noted on TaskAdded (one cast) and swapped on the 1 s tick. Log [FRONT][Pad].
namespace FrontEcoPad {
    const string PAD = "front.pad";
    bool On() { return Global::RoleSettings::Front::EcoPad && Global::AISettings::Role == AiRole::FRONT; }

    class Pad {
        string key;
        int zone = 0, support = 0, reactor = 0, converter = 0, facing = 0;
        AIFloat3 centre = AIFloat3(-1.0f, 0.0f, -1.0f);
    }
    array<Pad@> pads;
    bool loaded = false;
    bool givenUp = false;       // the first pad
    int tries = 0;
    int retryAfter = 0;
    int extraTries = 0;         // planning calls for the next extra pad
    bool extraGivenUp = false;
    int extraRetry = 0;
    bool ordering = false;      // our own Enqueue in progress (TaskAdded must not note it as native)

    array<IUnitTask@> afusTasks, convTasks, nanoTasks;
    array<int> afusSlots, convSlots, nanoSlots;
    array<int> overflowSlots, overflowPads;   // overflow AFUS reservations and the pad each one serves
    int overflowRetry = 0;
    array<IUnitTask@> natives;  // native AFUS orders noted on TaskAdded
    array<int> nativeSeen;

    string Side() { return Global::AISettings::Side; }
    CCircuitDef@ NanoDef() { return ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Side())); }
    CCircuitDef@ AfusDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Side())); }
    CCircuitDef@ ConvDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Side())); }
    string Key(int i) { return i == 0 ? PAD : PAD + "." + i; }

    Pad@ ReadPad(const string &in key)
    {
        Pad@ p = Pad();
        p.key = key;
        p.zone = aiTerrainMgr.GetLayoutInt(key + ".zone", 0);
        p.support = aiTerrainMgr.GetLayoutInt(key + ".support", 0);
        p.reactor = aiTerrainMgr.GetLayoutInt(key + ".reactor", 0);
        p.converter = aiTerrainMgr.GetLayoutInt(key + ".converter", 0);
        p.facing = aiTerrainMgr.GetLayoutInt(key + ".facing", 0);
        p.centre = AIFloat3(float(aiTerrainMgr.GetLayoutInt(key + ".x", -1)), 0.0f, float(aiTerrainMgr.GetLayoutInt(key + ".z", -1)));
        return p;
    }
    void Load()
    {
        if (loaded) return;
        loaded = true;
        pads.resize(0);
        const int count = AiMax(1, aiTerrainMgr.GetLayoutInt(PAD + ".count", 1));
        for (int i = 0; i < count && i < 8; ++i) {
            Pad@ p = ReadPad(Key(i));
            if (p.zone > 0) pads.insertLast(p);
        }
        givenUp = aiTerrainMgr.GetLayoutInt(PAD + ".given_up", 0) != 0;
        tries = aiTerrainMgr.GetLayoutInt(PAD + ".tries", 0);
    }
    bool Active() { if (!On()) return false; Load(); return pads.length() > 0; }
    // Headless g1 (All That Glitters 11-30, 12 FRONTs): planned only after the second fusion, 3 of 4 FRONTs
    // found no room (their bases were full by 20-38 min) and the fourth got 10 of 30 slots. The ground is
    // now reserved early (EcoPadPlanSeconds, base still empty) and the pad is used from the second fusion.
    bool opened = false;
    bool InUse() { return Active() && opened; }
    int nativeSeenCount = 0, nativeMoved = 0, nativeKept = 0, overflowOrders = 0;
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

    // ---- counting -------------------------------------------------------------------------------------
    // Slots of group (def d) on pad p in state; -1 state = any
    int Count(Pad@ p, int group, CCircuitDef@ d, int state)
    {
        if (p is null || group <= 0 || d is null) return 0;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(p.zone, group, d, ids);
        if (state < 0) return int(ids.length());
        int n = 0;
        for (uint i = 0; i < ids.length(); ++i) if (aiTerrainMgr.GetReservationState(ids[i]) == state) ++n;
        return n;
    }
    // kind 0 turrets, 1 AFUS bays, 2 converter bays, over every pad
    int Total(int kind, int state)
    {
        CCircuitDef@ d = kind == 0 ? NanoDef() : (kind == 1 ? AfusDef() : ConvDef());
        int n = 0;
        for (uint i = 0; i < pads.length(); ++i) {
            Pad@ p = pads[i];
            n += Count(p, kind == 0 ? p.support : (kind == 1 ? p.reactor : p.converter), d, state);
        }
        return n;
    }
    int OverflowOn(int pad, int state)
    {
        int n = 0;
        for (uint i = 0; i < overflowSlots.length(); ++i)
            if (overflowPads[i] == pad && (state < 0 || aiTerrainMgr.GetReservationState(overflowSlots[i]) == state)) ++n;
        return n;
    }

    // ---- planning -------------------------------------------------------------------------------------
    AIFloat3 Clamp(const AIFloat3 &in p)
    {
        const float w = float(aiTerrainMgr.GetTerrainWidth()), h = float(aiTerrainMgr.GetTerrainHeight());
        const float m = AiMin(256.0f, AiMin(w, h) * 0.25f);
        return AIFloat3(AiMax(m, AiMin(w - m, p.x)), 0.0f, AiMax(m, AiMin(h - m, p.z)));
    }
    // The first pad: behind the start (away from the front), its two flanks, deeper, then the start itself.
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
    // An extra pad: beside the first pad on either flank, behind it, then the diagonals behind it.
    AIFloat3 ExtraOrigin(int k, int f)
    {
        const AIFloat3 c = pads[0].centre;
        const AIFloat3 fwd = FrontEcoBlocks::Forward(f), side = FrontEcoBlocks::Side(f);
        const int i = k % 5;
        if (i == 0) return Clamp(c + side * 800.0f);
        if (i == 1) return Clamp(c - side * 800.0f);
        if (i == 2) return Clamp(c - fwd * 450.0f);
        if (i == 3) return Clamp(c - fwd * 450.0f + side * 800.0f);
        return Clamp(c - fwd * 450.0f - side * 800.0f);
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
    // One native planning call for pad index n at origin; the new pad, or null (nothing held).
    Pad@ PlanAt(int n, const AIFloat3 &in origin, int f)
    {
        CCircuitDef@ nano = NanoDef();
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ conv = ConvDef();
        if (nano is null || afus is null || conv is null) return null;
        const string key = Key(n);
        if (aiTerrainMgr.GetLayoutInt(key + ".zone", 0) > 0) aiTerrainMgr.SetLayoutInt(key + ".zone", 0);   // a dropped earlier try
        const array<AIFloat3> prefs = AllyStarts();
        if (!aiTerrainMgr.PlanEconomySpine(key, nano, afus, conv, origin, f,
            Global::RoleSettings::Front::EcoPadRows, Global::RoleSettings::Front::EcoPadServiceDepth,
            Global::RoleSettings::Front::EcoPadCandidates, Global::RoleSettings::Front::EcoPadSearchRadius,
            Global::RoleSettings::Front::EcoPadNeighbourClearance, Global::RoleSettings::Front::EcoPadReactors,
            prefs, prefs.length() > 0 ? Global::RoleSettings::Front::EcoPadAllyRadius : 0.0f)) return null;
        Pad@ p = ReadPad(key);
        // owner 2026-11-27: never over a T2 lab / gantry path, ours or an ally's (systems/team/ally_paths.as)
        const AIFloat3 lo = aiTerrainMgr.GetZoneCorner(p.zone, false), hi = aiTerrainMgr.GetZoneCorner(p.zone, true);
        const AIFloat3 mid((lo.x + hi.x) * 0.5f, 0.0f, (lo.z + hi.z) * 0.5f);
        const float half = sqrt(MapHelpers::SqDist(lo, hi)) * 0.5f;
        if (p.zone <= 0 || Team::AllyPaths::OnPath(mid, half + Global::RoleSettings::Front::AllyPathBlockPad)) {
            if (p.zone > 0) aiTerrainMgr.ReleaseZone(p.zone);
            aiTerrainMgr.SetLayoutInt(key + ".zone", 0);
            GenericHelpers::LogUtil("[FRONT][Pad] pad " + n + " site " + int(mid.x) + "," + int(mid.z) + " dropped: a T2 lab / gantry path crosses it", 1);
            return null;
        }
        return p;
    }
    bool LayoutOpen(bool &out wasOn)
    {
        wasOn = aiTerrainMgr.IsLayoutEnabled();
        return wasOn || aiTerrainMgr.SetLayoutEnabled(true);
    }
    void AddPad(Pad@ p, const string &in why)
    {
        pads.insertLast(p);
        aiTerrainMgr.SetLayoutInt(PAD + ".count", int(pads.length()));
        GenericHelpers::LogUtil("[FRONT][Pad] pad " + (pads.length() - 1) + " at " + int(p.centre.x) + "," + int(p.centre.z) + " facing " + p.facing
            + " columns=" + aiTerrainMgr.GetLayoutInt(p.key + ".columns", 0) + " rows=" + aiTerrainMgr.GetLayoutInt(p.key + ".rows", 0)
            + " turrets=" + aiTerrainMgr.GetGroupCount(p.support, false) + " afusBays=" + aiTerrainMgr.GetGroupCount(p.reactor, false)
            + " converterBays=" + aiTerrainMgr.GetGroupCount(p.converter, false) + " zone=" + p.zone
            + " | " + why + ", fusions " + FinishedFusions() + " at " + FrontEcoLadder::Clock(ai.frame), 1);
    }
    bool Plan()
    {
        if (givenUp || ai.frame < retryAfter) return false;
        retryAfter = ai.frame + 10 * SECOND;
        if (NanoDef() is null || AfusDef() is null || ConvDef() is null) {
            givenUp = true; aiTerrainMgr.SetLayoutInt(PAD + ".given_up", 1);
            GenericHelpers::LogUtil("[FRONT][Pad] no turret / AFUS / T2 converter for " + Side() + ": no pad", 1);
            return false;
        }
        bool wasOn;
        if (!LayoutOpen(wasOn)) {
            givenUp = true; aiTerrainMgr.SetLayoutInt(PAD + ".given_up", 1);
            GenericHelpers::LogUtil("[FRONT][Pad] native layout refused: no pad", 1);
            return false;
        }
        int f = FrontLayout::ForwardFacing();
        if (f < 0 || f > 3) f = 0;
        const AIFloat3 origin = Origin(tries, f);
        tries++;
        aiTerrainMgr.SetLayoutInt(PAD + ".tries", tries);
        Pad@ p = PlanAt(0, origin, f);
        if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (p !is null) {
            AddPad(p, "origin " + ((tries - 1) % 5 + 1) + " of 5, try " + tries);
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
    // The next pad of the same layout, reserved ahead while the pads still have EcoPadExtraFreeBays free AFUS bays
    void PlanExtra()
    {
        if (extraGivenUp || ai.frame < extraRetry || int(pads.length()) >= AiMax(1, Global::RoleSettings::Front::EcoPadMaxPads)) return;
        if (Total(1, 0) > Global::RoleSettings::Front::EcoPadExtraFreeBays) return;
        extraRetry = ai.frame + 15 * SECOND;
        bool wasOn;
        if (!LayoutOpen(wasOn)) return;
        int f = FrontLayout::ForwardFacing();
        if (f < 0 || f > 3) f = 0;
        const AIFloat3 origin = ExtraOrigin(extraTries, f);
        extraTries++;
        Pad@ p = PlanAt(int(pads.length()), origin, f);
        if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (p !is null) {
            AddPad(p, "extra pad reserved ahead (free AFUS bays " + Total(1, 0) + "), try " + extraTries);
            extraTries = 0;
            return;
        }
        GenericHelpers::LogUtil("[FRONT][Pad] no extra pad site at " + int(origin.x) + "," + int(origin.z) + " (try " + extraTries
            + " of " + Global::RoleSettings::Front::EcoPadPlanTries + ")", 1);
        if (extraTries >= Global::RoleSettings::Front::EcoPadPlanTries) {
            extraGivenUp = true;
            GenericHelpers::LogUtil("[FRONT][Pad] no extra pad after " + extraTries + " tries: overflow AFUS sites only", 1);
        }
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

    // The free bay of group on pad p nearest anchor that u can reach (u null: any free bay); -1 if none.
    // At most 3 reach tests; held bays are never released (they are the pad's own plan).
    int Bay(Pad@ p, int group, CCircuitDef@ d, CCircuitUnit@ u, const AIFloat3 &in anchor)
    {
        if (p is null || group <= 0 || d is null) return -1;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(p.zone, group, d, ids);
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

    // ---- overflow AFUS sites --------------------------------------------------------------------------
    // Owner 2026-12-02: an AFUS site outside the pads is accepted only where at least half of pad p's standing
    // turrets (all its turret slots while none stands) are within a turret's build distance of the site centre.
    // Centre to centre, so a turret counted is in reach of the whole footprint's near edge.
    bool HalfTurretsReach(Pad@ p, CCircuitDef@ nano, const AIFloat3 &in site, const array<AIFloat3> &in turrets)
    {
        if (turrets.length() == 0) return false;
        const float reach = nano.GetBuildDistance();
        int inReach = 0;
        for (uint i = 0; i < turrets.length(); ++i) if (MapHelpers::SqDist(turrets[i], site) <= reach * reach) ++inReach;
        return inReach * 2 >= int(turrets.length());
    }
    // Free overflow site for an AFUS next to pad index pi that u can reach; reserved (slot id) or -1.
    int OverflowSite(int pi, CCircuitDef@ afus, CCircuitUnit@ u)
    {
        Pad@ p = pads[pi];
        CCircuitDef@ nano = NanoDef();
        if (p is null || nano is null || afus is null) return -1;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(p.zone, p.support, nano, ids);
        array<AIFloat3> standing, all;
        for (uint i = 0; i < ids.length(); ++i) {
            const AIFloat3 pos = aiTerrainMgr.GetReservationPos(ids[i]);
            all.insertLast(pos);
            if (aiTerrainMgr.GetReservationState(ids[i]) == 3) standing.insertLast(pos);
        }
        array<AIFloat3> turrets;
        if (standing.length() > 0) turrets = standing; else turrets = all;
        if (turrets.length() == 0) return -1;
        // centroid of the turrets counted: the search ring's centre
        AIFloat3 c(0.0f, 0.0f, 0.0f);
        for (uint i = 0; i < turrets.length(); ++i) { c.x += turrets[i].x; c.z += turrets[i].z; }
        c.x /= float(turrets.length()); c.z /= float(turrets.length());
        const float step = 48.0f, reach = nano.GetBuildDistance();
        const float reachU = u is null ? 0.0f : u.circuitDef.GetBuildDistance();
        int probes = 0;
        const int cap = AiMax(16, Global::RoleSettings::Front::EcoPadOverflowCandidates);
        // rings nearest first; a ring beyond a turret's reach of the centroid cannot hold half of them
        for (int ring = 1; float(ring) * step <= reach && probes < cap; ++ring) {
            const int n = 8 * ring;
            for (int k = 0; k < n && probes < cap; ++k) {
                const float a = 6.2831853f * float(k) / float(n);
                const AIFloat3 site = Clamp(AIFloat3(c.x + cos(a) * float(ring) * step, 0.0f, c.z + sin(a) * float(ring) * step));
                ++probes;
                if (!HalfTurretsReach(p, nano, site, turrets) || !aiTerrainMgr.CanReserveBuilding(afus, site, p.facing)) continue;
                if (Team::AllyPaths::OnPath(site, 64.0f + Global::RoleSettings::Front::AllyPathBlockPad)) continue;
                if (u !is null && !aiTerrainMgr.CanReachAt(u, site, reachU)) continue;
                const int slot = aiTerrainMgr.ReserveBuilding(afus, site, p.facing, 0);
                if (slot >= 0) return slot;
            }
        }
        return -1;
    }
    int Overflow(CCircuitDef@ afus, CCircuitUnit@ u, int &out padIndex)
    {
        padIndex = -1;
        if (ai.frame < overflowRetry) return -1;
        bool wasOn;
        if (!LayoutOpen(wasOn)) return -1;
        int slot = -1;
        for (uint i = 0; i < pads.length() && slot < 0; ++i) {
            slot = OverflowSite(int(i), afus, u);
            if (slot >= 0) padIndex = int(i);
        }
        if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (slot < 0) overflowRetry = ai.frame + 20 * SECOND;
        return slot;
    }

    // ---- AFUS -----------------------------------------------------------------------------------------
    // A pad AFUS order for u: a new one on the first pad's nearest free bay (pads in order), else on an overflow
    // site, while fewer than EcoPadAfusInFlight are open; else an open one (u joins it); null when neither a bay
    // nor an overflow site is free (native placement stands).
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
        int slot = -1, pi = -1;
        for (uint i = 0; i < pads.length() && slot < 0; ++i) {
            slot = Bay(pads[i], pads[i].reactor, afus, u, pads[i].centre);
            if (slot >= 0) pi = int(i);
        }
        bool overflow = false;
        if (slot < 0) {
            slot = Overflow(afus, u, pi);
            overflow = slot >= 0;
        }
        if (slot < 0) return null;
        IUnitTask@ t = Order(Task::BuildType::ENERGY, afus, slot);
        if (t is null) {
            if (overflow) aiTerrainMgr.ReleaseReservation(slot);
            return null;
        }
        afusTasks.insertLast(t); afusSlots.insertLast(slot);
        if (overflow) { overflowSlots.insertLast(slot); overflowPads.insertLast(pi); overflowOrders++; }
        Pad@ p = pads[pi];
        GenericHelpers::LogUtil("[FRONT][Pad] AFUS on pad " + pi + (overflow ? " overflow site" : " bay " + (Count(p, p.reactor, afus, -1) - Count(p, p.reactor, afus, 0))
            + "/" + Count(p, p.reactor, afus, -1)) + " slot=" + slot + " at " + Where(slot) + " by " + u.circuitDef.GetName() + " " + u.id + " (" + why + ")"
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
        const int free = Total(1, 0);
        string why = free == 0 ? "no free AFUS bay and no overflow site" : (u is null ? "no builder" : "no free bay in reach of " + u.circuitDef.GetName() + " " + u.id);
        if (u !is null && afus !is null && !u.circuitDef.CanBuild(afus)) why = u.circuitDef.GetName() + " cannot build " + afus.GetName();
        GenericHelpers::LogUtil("[FRONT][Pad] native AFUS order (" + from + ") kept: " + why + " | bays free " + free + "/" + Total(1, -1)
            + " on " + pads.length() + " pads, overflow sites " + overflowSlots.length() + ", open pad AFUS " + afusTasks.length(), 1);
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
            if (t is null) { Kept(u, "task added"); continue; }   // no bay, no overflow site: native's order stands
            nativeMoved++;
            aiBuilderMgr.AbortTask(b);
            if (ai.GetTeamUnit(u.id) !is null) aiBuilderMgr.AssignTask(u, t);
        }
    }

    // ---- T2 converters --------------------------------------------------------------------------------
    // FrontOverflow::OrderCell: a pad's free converter bay first, pads in order (u may be null: native assigns a builder)
    IUnitTask@ Converter(CCircuitUnit@ u, CCircuitDef@ d, const string &in why)
    {
        if (!InUse() || d is null || !(d is ConvDef())) return null;
        if (u !is null && (u.circuitDef is null || !u.circuitDef.CanBuild(d))) return null;
        Prune(convTasks, convSlots);
        int slot = -1, pi = -1;
        for (uint i = 0; i < pads.length() && slot < 0; ++i) {
            slot = Bay(pads[i], pads[i].converter, d, u, pads[i].centre);
            if (slot >= 0) pi = int(i);
        }
        if (slot < 0) return null;
        IUnitTask@ t = Order(Task::BuildType::CONVERT, d, slot);
        if (t is null) return null;
        convTasks.insertLast(t); convSlots.insertLast(slot);
        Pad@ p = pads[pi];
        GenericHelpers::LogUtil("[FRONT][Pad] T2 converter on pad " + pi + " " + (Count(p, p.converter, d, -1) - Count(p, p.converter, d, 0)) + "/" + Count(p, p.converter, d, -1)
            + " slot=" + slot + " at " + Where(slot) + (u is null ? "" : " by " + u.circuitDef.GetName() + " " + u.id) + " (" + why + ")"
            + " | E +" + int(aiEconomyMgr.energy.income) + " pull " + int(aiEconomyMgr.energy.pull)
            + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage), 1);
        return t;
    }

    // ---- turrets --------------------------------------------------------------------------------------
    int nanoLog = -100000;
    // Where pad p's work is: the open AFUS / converter order nearest its centre (within 600), else its centre
    AIFloat3 WorkAnchor(Pad@ p)
    {
        AIFloat3 best = p.centre;
        float bestSq = 600.0f * 600.0f;
        for (uint i = 0; i < afusTasks.length(); ++i) {
            if (afusTasks[i] is null || afusTasks[i].IsDead()) continue;
            const AIFloat3 q = aiTerrainMgr.GetReservationPos(afusSlots[i]);
            const float sq = MapHelpers::SqDist(q, p.centre);
            if (sq < bestSq) { bestSq = sq; best = q; }
        }
        for (uint i = 0; i < convTasks.length(); ++i) {
            if (convTasks[i] is null || convTasks[i].IsDead()) continue;
            const AIFloat3 q = aiTerrainMgr.GetReservationPos(convSlots[i]);
            const float sq = MapHelpers::SqDist(q, p.centre);
            if (sq < bestSq) { bestSq = sq; best = q; }
        }
        return best;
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
        if (int(nanoTasks.length()) >= AiMax(1, Global::RoleSettings::Front::EcoPadNanosInFlight)) {
            for (uint i = 0; i < nanoTasks.length(); ++i)
                if (nanoTasks[i].GetUnits().length() == 0 && aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(nanoSlots[i]), u.circuitDef.GetBuildDistance()))
                    return nanoTasks[i];   // an open turret order nobody is on
            return null;
        }
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ conv = ConvDef();
        for (uint pi = 0; pi < pads.length(); ++pi) {
            Pad@ p = pads[pi];
            const int reactorsUsed = Count(p, p.reactor, afus, -1) - Count(p, p.reactor, afus, 0) + OverflowOn(int(pi), -1);
            const int convertersUsed = Count(p, p.converter, conv, -1) - Count(p, p.converter, conv, 0);
            if (reactorsUsed + convertersUsed == 0) continue;   // nothing on this pad to help yet
            const int slots = Count(p, p.support, nano, -1);
            const int target = AiMin(slots, Global::RoleSettings::Front::EcoPadFirstNanos
                + Global::RoleSettings::Front::EcoPadNanosPerAfus * (Count(p, p.reactor, afus, 3) + OverflowOn(int(pi), 3)));
            const int used = slots - Count(p, p.support, nano, 0);   // ordered, framed or standing
            if (used >= target) continue;
            const int slot = Bay(p, p.support, nano, u, WorkAnchor(p));
            if (slot < 0) continue;
            // the energy-based turret cap is lifted by one for it, as for a gantry caretaker
            if (nano.maxThisUnit >= 0 && nano.count >= nano.maxThisUnit) nano.maxThisUnit = nano.count + 1;
            IUnitTask@ t = Order(Task::BuildType::NANO, nano, slot);
            if (t is null) return null;
            nanoTasks.insertLast(t); nanoSlots.insertLast(slot);
            if (ai.frame - nanoLog >= 10 * SECOND) {
                nanoLog = ai.frame;
                GenericHelpers::LogUtil("[FRONT][Pad] turret " + (used + 1) + "/" + target + " (of " + slots + ") on pad " + pi + " slot=" + slot + " at " + Where(slot)
                    + " by " + u.circuitDef.GetName() + " " + u.id + " | pad AFUS " + reactorsUsed + " converters " + convertersUsed, 1);
            }
            return t;
        }
        return null;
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
        if (pads.length() == 0) {
            if (givenUp || ai.frame < retryAfter || ai.frame < Global::RoleSettings::Front::EcoPadPlanSeconds * SECOND) return;
            Plan();
            return;
        }
        if (!opened) {
            if (FinishedFusions() < AiMax(1, Global::RoleSettings::Front::EcoPadAfterFusions)) return;
            opened = true;
            GenericHelpers::LogUtil("[FRONT][Pad] pad opens at " + FrontEcoLadder::Clock(ai.frame) + ": " + FinishedFusions() + " fusions finished"
                + " | free turret " + Total(0, 0) + "/" + Total(0, -1) + " AFUS " + Total(1, 0) + "/" + Total(1, -1)
                + " converter " + Total(2, 0) + "/" + Total(2, -1), 1);
        }
        SwapNatives();
        PlanExtra();
        if (ai.frame - statusLog < 60 * SECOND) return;
        statusLog = ai.frame;
        int overflowStanding = 0;
        for (uint i = 0; i < overflowSlots.length(); ++i) if (aiTerrainMgr.GetReservationState(overflowSlots[i]) == 3) ++overflowStanding;
        GenericHelpers::LogUtil("[FRONT][Pad] status at " + FrontEcoLadder::Clock(ai.frame) + " | pads " + pads.length()
            + " | turrets " + Total(0, 3) + " standing, " + Total(0, 2) + " framed of " + Total(0, -1)
            + " | AFUS " + Total(1, 3) + " standing, " + Total(1, 2) + " framed, " + Total(1, 1) + " ordered of " + Total(1, -1)
            + " bays, overflow " + overflowStanding + " standing of " + overflowSlots.length() + " sites"
            + " | converters " + Total(2, 3) + " standing, " + Total(2, 2) + " framed of " + Total(2, -1)
            + " | open orders AFUS " + afusTasks.length() + " conv " + convTasks.length() + " turret " + nanoTasks.length()
            + " | native AFUS seen " + nativeSeenCount + " moved " + nativeMoved + " kept " + nativeKept
            + " | E +" + int(aiEconomyMgr.energy.income) + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage)
            + " M +" + int(Economy::GetMinMetalIncomeLast10s()), 1);
    }

    // Front_BuilderAiTaskRemoved: how a pad order ended; an overflow site whose order died unframed is freed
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
        const int k = overflowSlots.find(slot);
        if (k >= 0 && !done && !framed) {
            overflowSlots.removeAt(uint(k)); overflowPads.removeAt(uint(k));
            aiTerrainMgr.ReleaseReservation(slot);
            what += " (overflow site freed)";
        }
        if (done && what == "turret") return;   // turrets are counted in the status line
        GenericHelpers::LogUtil("[FRONT][Pad] " + what + " slot=" + slot + " order ended " + (done ? "done" : "unbuilt")
            + (framed ? ", frame stands" : ", no frame") + ", builders " + task.GetUnits().length(), 1);
    }
}
