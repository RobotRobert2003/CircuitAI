#include "../../helpers/units/unit_helpers.as"

// FRONT mini TECH eco pad (owner 2026-11-30 and 2026-12-02; Front::EcoPad, on in experimental_balanced).
//   2026-11-30: "drop a mini-TECH eco pad after their second fusion, where it reserves a 4x4 compact nano pad and
//   places AFUS and t2 extractors in a compact arrangement identical to how TECH does their t2 eco."
//   2026-12-02: "at minimum a 16 nano pad, either 2x8 oriented in the dimension of greatest space available, or 4x4
//   depending on availability, and a 2x2 AFUS area where fusions are also allowed to be dropped. Spaces are reserved
//   for the requisite number of t2 converters built flush up to the nano pads just like TECH does ... after the first
//   fusion stands, the t1 eco is reclaimed and any spots the t1 eco used to occupy that are near the 4x4 or 2x8 nanos
//   is added to the blueprint reservation ... all FRONTS end up with 4 afus built in range of at least 8-16 turrets
//   adjacent to an edge of the turret block, and t2 converters elsewhere ... a tightly packed rectangular grid ...
//   both fusions are reclaimed after the first afus stands and the second afus is started."
// "T2 extractors" are read as T2 energy converters (metal makers): TECH's T2 eco pad has no mex.
//   - Blueprint (native aiTerrainMgr.PlanEconomyPad, src/circuit/terrain/EconomyPad.h): a 16-turret block, 4 x 4
//     or 2 x 8 (the 2 x 8 laid along whichever axis has the room: the search tries both shapes, every facing and
//     both sides), a 2 x 2 AFUS block flush against the turret block's long edge (every AFUS bay reached by at least
//     EcoPadMinSupport turrets), and the requisite T2 converter bays (EcoPadConverterShare of the four AFUS' energy,
//     at a converter's draw) on a lattice flush against the turret block's other edges, nearest layer first; all
//     footprints aligned to one grid. Reserved at Front::EcoPadPlanSeconds (the base is still empty; headless 11-30:
//     planned mid-game it found no room), never on an ally's reserved ground, EcoPadNeighbourClearance off every
//     ally start, away from allied starts, and dropped when a T2 lab / gantry path crosses it (Team::AllyPaths).
//     Blueprint bays the opening's buildings still cover are kept in the plan; once the first fusion stands (the T1
//     eco is then reclaimed, front_reclaim.as) RestoreEconomyPad re-reserves them every EcoPadRestoreSeconds.
//   - Fusions: native fusion orders go on the AFUS bays farthest from the turrets (EcoPadFusionBays at most), the
//     bay's AFUS reservation swapped for the fusion's. AFUS orders take the free AFUS bays nearest the turrets.
//     Both fusions come down once the first AFUS stands and the second is started (ReclaimFusions, read by
//     FrontReclaim); their bays then return to AFUS bays.
//   - Overflow (owner 2026-12-02): with every AFUS bay used, an AFUS goes on a site near a pad only where at least
//     half of that pad's standing turrets (all its slots while none stands) are within a turret's build distance.
//     Extra pads of the same blueprint (EcoPadMaxPads, 1 by default) are reserved ahead once the free AFUS bays drop
//     to EcoPadExtraFreeBays.
//   - T2 converters: every T2 converter order FrontOverflow places (native fill-in tidied, overflow cells, the
//     ladder) takes a free pad converter bay first, then the old gap-free blocks.
//   - Turrets: per pad, EcoPadFirstNanos once it has reactor or converter work, EcoPadNanosPerAfus more per AFUS
//     standing on it or its overflow sites, EcoPadNanosInFlight at a time, the slot nearest the work under way.
//   - Blueprint printout: every EcoPadPrintMinutes and when a pad's fourth AFUS stands, one [FRONT][Pad][BP] line
//     per cell row: N/n turret, A/a AFUS, F/f fusion, C/c converter, O/o overflow AFUS (upper case built, lower
//     case reserved), '+' zone ground with no bay, '.' outside the zone.
// Null guards: units are resolved per call and checked; task handles are checked for null / IsDead before use,
// pruned on every ask; casts to IBuilderTask are checked.
// Cost: planning is at most EcoPadPlanTries native calls of <= EcoPadCandidates memoised templates, 10 s apart,
// once per pad. Asks read the pads' bay groups (<= 64 ids each) and test reach for at most 3 bays. Restore is at
// most 32 engine probes per pad per EcoPadRestoreSeconds. An overflow search is at most EcoPadOverflowCandidates
// probes per pad, 20 s back-off. Native fusion / AFUS orders are noted on TaskAdded (one cast) and swapped on the
// 1 s tick. Log [FRONT][Pad].
namespace FrontEcoPad {
    const string PAD = "front.pad";
    bool On() {
        if (Global::AISettings::Role == AiRole::FRONT) return Global::RoleSettings::Front::EcoPad;
        if (Global::AISettings::Role == AiRole::TACTICAL) return Global::RoleSettings::Tactical::EcoPad;
        return false;
    }

    class Pad {
        string key;
        int zone = 0, support = 0, reactor = 0, converter = 0, facing = 0;
        AIFloat3 centre = AIFloat3(-1.0f, 0.0f, -1.0f);
        bool fourLogged = false;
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
    array<int> afusSlots, convSlots, nanoSlots;     // afusTasks hold fusion and AFUS orders
    array<int> overflowSlots, overflowPads;         // overflow AFUS reservations and the pad each one serves
    int overflowRetry = 0;
    array<IUnitTask@> natives;  // native fusion / AFUS orders noted on TaskAdded
    array<int> nativeSeen;

    string Side() { return Global::AISettings::Side; }
    CCircuitDef@ NanoDef() { return ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Side())); }
    CCircuitDef@ AfusDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Side())); }
    CCircuitDef@ FusionDef() { return ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(Side())); }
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
    // The pad takes fusions from the first one on (2026-12-02: fusions stand in the AFUS bays)
    bool InUse() { return Active(); }
    int nativeSeenCount = 0, nativeMoved = 0, nativeKept = 0, overflowOrders = 0, restoredTotal = 0;
    int keptLog = -100000;

    // ---- fusions and their reclaim --------------------------------------------------------------------
    // Fusions and AFUS of any faction (rezzed ones included), finished; geothermals are not fusions here.
    const array<string> Reactors = {"armfus", "corfus", "legfus", "armckfus", "armuwfus", "coruwfus", "armafus", "corafus", "legafus"};
    int FinishedFusions()
    {
        int n = 0;
        for (uint i = 0; i < Reactors.length(); ++i) n += FrontEcoLadder::Done(Reactors[i]);
        return n;
    }
    // Finished reactors in fusion equivalents: a fusion 1, an AFUS 2 (Drive's AFUS gate)
    int StandingFusionEquivalents()
    {
        int n = 0;
        for (uint i = 0; i < Reactors.length(); ++i)
            n += FrontEcoLadder::Done(Reactors[i]) * (Reactors[i].findFirst("afus") >= 0 ? 2 : 1);
        return n;
    }
    // FrontReclaim: both fusions come down once the first AFUS stands and the second is started
    // Headless 12-04 (All That Glitters, AI 15): both fusions filled the pad's only reactor bays and AFUS 1 stood
    // off the pad, so AFUS 2 had no bay to start on and the fusions waited for it to the end. With AFUS 1
    // standing and no free AFUS bay left on the pads, the fusions come down to make room.
    bool ReclaimFusions()
    {
        if (!Active() || FrontEcoLadder::AdvFusions() < 1) return false;
        return FrontEcoLadder::AdvFusionsTotal() >= 2 || (Total(3, 3) > 0 && Total(1, 0) == 0);
    }
    int reclaimLog = -100000;
    // FrontReclaim: a fusion standing on a pad's AFUS bay (those come down first)
    bool IsPadFusion(int unitId)
    {
        CCircuitDef@ fusion = FusionDef();
        if (fusion is null || !Active()) return false;
        for (uint pi = 0; pi < pads.length(); ++pi) {
            array<int> ids;
            aiTerrainMgr.GetScopedReservationIds(pads[pi].zone, pads[pi].reactor, fusion, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = aiTerrainMgr.GetReservationUnit(ids[i]);
                if (u !is null && u.id == unitId) return true;
            }
        }
        return false;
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
    // kind 0 turrets, 1 AFUS bays, 2 converter bays, 3 fusions in AFUS bays, over every pad
    int Total(int kind, int state)
    {
        CCircuitDef@ d = kind == 0 ? NanoDef() : (kind == 1 ? AfusDef() : (kind == 2 ? ConvDef() : FusionDef()));
        int n = 0;
        for (uint i = 0; i < pads.length(); ++i) {
            Pad@ p = pads[i];
            n += Count(p, kind == 0 ? p.support : (kind == 2 ? p.converter : p.reactor), d, state);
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
        if (i == 2) return Clamp(c - fwd * 600.0f);
        if (i == 3) return Clamp(c - fwd * 600.0f + side * 800.0f);
        return Clamp(c - fwd * 600.0f - side * 800.0f);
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
    // The requisite T2 converters: EcoPadConverterShare of four AFUS' energy, at a converter's draw
    int RequisiteConverters()
    {
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ conv = ConvDef();
        if (afus is null || conv is null) return 0;
        const float e = 4.0f * aiEconomyMgr.GetEnergyMake(afus) * Global::RoleSettings::Front::EcoPadConverterShare;
        return AiMax(4, AiMin(Global::RoleSettings::Front::EcoPadMaxConverters, int(e / AiMax(1.0f, aiEconomyMgr.GetEnergyUse(conv)) + 0.5f)));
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
        if (!aiTerrainMgr.PlanEconomyPad(key, nano, afus, conv, origin, f, Global::RoleSettings::Front::EcoPadShapes,
            RequisiteConverters(), Global::RoleSettings::Front::EcoPadConverterLayers, Global::RoleSettings::Front::EcoPadMinAfusBays,
            Global::RoleSettings::Front::EcoPadMinSupport, Global::RoleSettings::Front::EcoPadCandidates,
            Global::RoleSettings::Front::EcoPadSearchRadius, Global::RoleSettings::Front::EcoPadNeighbourClearance,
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
            + " shape " + aiTerrainMgr.GetLayoutInt(p.key + ".columns", 0) + "x" + aiTerrainMgr.GetLayoutInt(p.key + ".rows", 0)
            + " mirror=" + aiTerrainMgr.GetLayoutInt(p.key + ".mirror", 0)
            + " turrets=" + aiTerrainMgr.GetGroupCount(p.support, false) + " afusBays=" + aiTerrainMgr.GetGroupCount(p.reactor, false)
            + " converterBays=" + aiTerrainMgr.GetGroupCount(p.converter, false) + "/" + aiTerrainMgr.GetLayoutInt(p.key + ".converters", 0)
            + " zone=" + p.zone + " | " + why + ", fusions " + FinishedFusions() + " at " + FrontEcoLadder::Clock(ai.frame), 1);
        Print(p, int(pads.length()) - 1, "reserved");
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
            GenericHelpers::LogUtil("[FRONT][Pad] no pad after " + tries + " tries: fusions, AFUS and converters placed as before", 1);
        }
        return false;
    }
    // The next pad of the same blueprint, reserved ahead once the free AFUS bays drop to EcoPadExtraFreeBays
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
    // Native's re-ask keeps a builder on its pad order (manager/builder.as)
    bool Keep(CCircuitUnit@ u) { return Active() && u !is null && IsPadTask(u.task); }

    // The free bay of group (def d) on pad p nearest anchor, or farthest when far, that u can reach (u null:
    // any free bay); -1 if none. At most 3 reach tests; held bays are never released here.
    int Bay(Pad@ p, int group, CCircuitDef@ d, CCircuitUnit@ u, const AIFloat3 &in anchor, bool far = false)
    {
        if (p is null || group <= 0 || d is null) return -1;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(p.zone, group, d, ids);
        const float reach = u is null ? 0.0f : u.circuitDef.GetBuildDistance();
        for (int attempt = 0; attempt < 3; ++attempt) {
            int best = -1, bestIndex = -1;
            float bestSq = far ? -1.0f : 1.0e30f;
            for (uint i = 0; i < ids.length(); ++i) {
                if (ids[i] < 0 || aiTerrainMgr.GetReservationState(ids[i]) != 0 || !aiTerrainMgr.IsReservationBuildable(ids[i])) continue;
                const float sq = MapHelpers::SqDist(aiTerrainMgr.GetReservationPos(ids[i]), anchor);
                if (far ? sq > bestSq : sq < bestSq) { bestSq = sq; best = ids[i]; bestIndex = int(i); }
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
    bool HalfTurretsReach(CCircuitDef@ nano, const AIFloat3 &in site, const array<AIFloat3> &in turrets)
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
                if (!HalfTurretsReach(nano, site, turrets) || !aiTerrainMgr.CanReserveBuilding(afus, site, p.facing)) continue;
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

    // ---- fusions and AFUS -----------------------------------------------------------------------------
    // A fusion on the AFUS bay farthest from pad p's turrets: the bay's AFUS reservation is swapped for the
    // fusion's (native ReserveInZone, same zone and reactor group); restored if the swap fails. -1 if none.
    int FusionBay(Pad@ p, CCircuitDef@ fusion, CCircuitDef@ afus, CCircuitUnit@ u)
    {
        if (Count(p, p.reactor, fusion, -1) >= Global::RoleSettings::Front::EcoPadFusionBays) return -1;
        const int bay = Bay(p, p.reactor, afus, u, p.centre, true);
        if (bay < 0) return -1;
        const AIFloat3 pos = aiTerrainMgr.GetReservationPos(bay);
        bool wasOn;
        if (!LayoutOpen(wasOn)) return -1;
        aiTerrainMgr.ReleaseReservation(bay);
        int slot = aiTerrainMgr.ReserveInZone(fusion, pos, p.facing, p.zone, p.reactor);
        if (slot < 0) aiTerrainMgr.ReserveInZone(afus, pos, p.facing, p.zone, p.reactor);   // put the bay back
        if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
        return slot;
    }
    // A pad order for a fusion or an AFUS (def d) by u: a new one while fewer than EcoPadAfusInFlight are open,
    // else u joins the open one with the fewest builders; null when nothing fits (native placement stands).
    IUnitTask@ Reactor(CCircuitUnit@ u, CCircuitDef@ d, const string &in why)
    {
        if (!InUse() || u is null || u.circuitDef is null || d is null || !u.circuitDef.CanBuild(d)) return null;
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ fusion = FusionDef();
        const bool isFusion = d is fusion;
        if (!isFusion && !(d is afus)) return null;
        if (isFusion && ReclaimFusions()) return null;   // the fusions' era on the pad is over
        Prune(afusTasks, afusSlots);
        if (int(afusTasks.length()) >= AiMax(1, Global::RoleSettings::Front::EcoPadAfusInFlight)) {
            IUnitTask@ best = null;
            uint fewest = 1000;
            for (uint i = 0; i < afusTasks.length(); ++i) {
                IBuilderTask@ bt = cast<IBuilderTask>(afusTasks[i]);
                if (bt is null || !(bt.buildDef is d)) continue;
                const uint n = afusTasks[i].GetUnits().length();
                if (n < fewest) { fewest = n; @best = afusTasks[i]; }
            }
            return best;
        }
        int slot = -1, pi = -1;
        for (uint i = 0; i < pads.length() && slot < 0; ++i) {
            slot = isFusion ? FusionBay(pads[i], fusion, afus, u) : Bay(pads[i], pads[i].reactor, afus, u, pads[i].centre);
            if (slot >= 0) pi = int(i);
        }
        bool overflow = false;
        if (slot < 0 && !isFusion) {
            slot = Overflow(afus, u, pi);
            overflow = slot >= 0;
        }
        if (slot < 0) return null;
        IUnitTask@ t = Order(Task::BuildType::ENERGY, d, slot);
        if (t is null) {
            if (overflow) aiTerrainMgr.ReleaseReservation(slot);
            return null;
        }
        afusTasks.insertLast(t); afusSlots.insertLast(slot);
        if (overflow) { overflowSlots.insertLast(slot); overflowPads.insertLast(pi); overflowOrders++; }
        Pad@ p = pads[pi];
        GenericHelpers::LogUtil("[FRONT][Pad] " + (isFusion ? "fusion" : "AFUS") + " on pad " + pi + (overflow ? " overflow site"
            : " bay (AFUS " + Count(p, p.reactor, afus, -1) + " fusions " + Count(p, p.reactor, fusion, -1) + " in its 2x2)")
            + " slot=" + slot + " at " + Where(slot) + " by " + u.circuitDef.GetName() + " " + u.id + " (" + why + ")"
            + " | M +" + int(Economy::GetMinMetalIncomeLast10s()) + " bank " + int(aiEconomyMgr.metal.current)
            + " E +" + int(aiEconomyMgr.energy.income), 1);
        return t;
    }
    bool IsReactorDef(CCircuitDef@ d)
    {
        return d !is null && (d is AfusDef() || d is FusionDef());
    }
    // Front_BuilderAiMakeTask: native's default task is a fusion / AFUS order: the pad's instead (null keeps native's)
    IUnitTask@ TidyReactor(CCircuitUnit@ u, IBuilderTask@ nat)
    {
        if (!InUse() || u is null || nat is null || nat.IsDead() || IsPadTask(nat) || nat.target !is null || !IsReactorDef(nat.buildDef)) return null;
        nativeSeenCount++;
        IUnitTask@ t = Reactor(u, nat.buildDef, "native default task moved to the pad");
        if (t is null) { Kept(u, nat.buildDef, "default task"); return null; }
        nativeMoved++;
        aiBuilderMgr.AbortTask(nat);
        return t;
    }
    // Front_BuilderAiTaskAdded: native fusion / AFUS orders reach builders without our AiMakeTask too (build
    // chain, native economy); noted here and moved on the next tick while nobody has framed them
    void NoteNative(IUnitTask@ task)
    {
        if (ordering || task is null || !InUse()) return;
        IBuilderTask@ b = cast<IBuilderTask>(task);
        if (b is null || b.GetBuildType() != int(Task::BuildType::ENERGY) || !IsReactorDef(b.buildDef)) return;
        natives.insertLast(task); nativeSeen.insertLast(ai.frame);
        nativeSeenCount++;
    }
    // Why a native order stayed where native put it (throttled diagnostic)
    void Kept(CCircuitUnit@ u, CCircuitDef@ d, const string &in from)
    {
        nativeKept++;
        if (ai.frame - keptLog < 30 * SECOND) return;
        keptLog = ai.frame;
        const int free = Total(1, 0);
        string why = free == 0 ? "no free AFUS bay" + (d is AfusDef() ? " and no overflow site" : "") : (u is null ? "no builder" : "no free bay in reach of " + u.circuitDef.GetName() + " " + u.id);
        if (d is FusionDef() && Total(3, -1) >= Global::RoleSettings::Front::EcoPadFusionBays) why = "the pad already holds its fusions";
        if (d is FusionDef() && ReclaimFusions()) why = "the fusions' era is over (AFUS 1 stands, AFUS 2 started)";
        // per AFUS bay of the first pad: state, the native buildable test, the builder's reach
        string bays = "";
        CCircuitDef@ afusDef = AfusDef();
        if (pads.length() > 0 && afusDef !is null) {
            array<int> ids;
            aiTerrainMgr.GetScopedReservationIds(pads[0].zone, pads[0].reactor, afusDef, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                const AIFloat3 bp = aiTerrainMgr.GetReservationPos(ids[i]);
                bays += " [" + ids[i] + " s" + aiTerrainMgr.GetReservationState(ids[i]) + (aiTerrainMgr.IsReservationBuildable(ids[i]) ? " B" : " -")
                    + (u is null ? "" : (aiTerrainMgr.CanReachAt(u, bp, u.circuitDef.GetBuildDistance()) ? " R" : " -")) + "]";
            }
        }
        GenericHelpers::LogUtil("[FRONT][Pad] native " + (d is null ? "?" : d.GetName()) + " order (" + from + ") kept: " + why + " | bays" + bays
            + " | AFUS bays free " + free + "/" + Total(1, -1) + ", fusions on pads " + Total(3, -1) + ", overflow sites " + overflowSlots.length()
            + ", open pad reactor orders " + afusTasks.length(), 1);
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
                // no builder yet: wait for native's assignment up to 20 s (an unstaffed reactor order is never
                // picked up while the energy bank is full, front_eco_ladder.as)
                if (ai.frame - seen >= 20 * SECOND) { natives.removeAt(uint(i)); nativeSeen.removeAt(uint(i)); }
                continue;
            }
            natives.removeAt(uint(i)); nativeSeen.removeAt(uint(i));
            IUnitTask@ t = Reactor(u, b.buildDef, "native order moved to the pad");
            if (t is null) { Kept(u, b.buildDef, "task added"); continue; }
            nativeMoved++;
            aiBuilderMgr.AbortTask(b);
            if (ai.GetTeamUnit(u.id) !is null) aiBuilderMgr.AssignTask(u, t);
        }
    }
    // A fusion bay with no fusion on it (reclaimed, lost, or its order ended unframed) goes back to an AFUS bay:
    // the fusion reservation is released and RestoreEconomyPad lays the AFUS bay again.
    int ReturnFusionBays()
    {
        CCircuitDef@ fusion = FusionDef();
        if (fusion is null) return 0;
        int n = 0;
        for (uint pi = 0; pi < pads.length(); ++pi) {
            array<int> ids;
            aiTerrainMgr.GetScopedReservationIds(pads[pi].zone, pads[pi].reactor, fusion, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                if (aiTerrainMgr.GetReservationState(ids[i]) != 0 || afusSlots.find(ids[i]) >= 0) continue;
                aiTerrainMgr.ReleaseReservation(ids[i]);
                ++n;
            }
        }
        return n;
    }

    // ---- driving the reactors ------------------------------------------------------------------------
    // Owner 2026-12-02 ("all FRONTs end up with 4 afus built"): headless 12-02 (two 70-minute games), FRONTs on
    // the native economy alone had no AFUS by minute 38 and some no fusion. A free T2 constructor asking for work
    // orders the pad's next reactor itself: a fusion while fewer than two fusions are built or started (from
    // EcoPadDriveFusionMinute), then AFUS up to EcoPadDriveAfus (AfusOpen), one open order at a time, when the bank holds EcoPadDriveBankShare of its cost or
    // metal income reaches EcoPadDriveMetalIncome. An open pad reactor order nobody is on is joined first.
    int driveLog = -100000;
    // Owner 2026-12-04: "The AFUS should wait on a low-ish energy check from its first fusions to build the afus,
    // since we don't want to build an afus if the fusions die. We want to rebuild the fusions." An AFUS is ordered
    // only while two fusions' worth of reactors stand (a fusion 1, an AFUS 2) and energy income is at least
    // Front::EcoPadAfusMinEnergyIncome. Fusions lost before then: reactorsStarted drops under 2 and the fusion
    // branch rebuilds them first. (Replaces the minute-22 AFUS opening, which ignored the fusions.)
    int afusGateLog = -100000;
    bool AfusOpen()
    {
        const int standing = StandingFusionEquivalents();
        const int income = int(aiEconomyMgr.energy.income);
        const bool open = standing >= 2 && income >= Global::RoleSettings::Front::EcoPadAfusMinEnergyIncome;
        if (!open && standing >= 1 && ai.frame - afusGateLog >= 60 * SECOND) {
            afusGateLog = ai.frame;
            GenericHelpers::LogUtil("[FRONT][Pad] AFUS waits on the fusions: standing " + standing + "/2 fusion equivalents, E +"
                + income + " (needs +" + Global::RoleSettings::Front::EcoPadAfusMinEnergyIncome + ")", 1);
        }
        return open;
    }
    // Live Bismuth 12-04 (AI 10): at 26-33 min with +80-119 metal and the energy bank stalling, the pad never
    // ordered its fusion: a stall was a veto here, though a reactor is what ends it. No energy gate.
    bool Afford(CCircuitDef@ d)
    {
        return d !is null
            && (aiEconomyMgr.metal.current >= d.costM * Global::RoleSettings::Front::EcoPadDriveBankShare
                || Economy::GetMinMetalIncomeLast10s() >= Global::RoleSettings::Front::EcoPadDriveMetalIncome);
    }
    // Owner 2026-12-03 (All That Glitters 11-30: AI 11's T2 constructors spent 19:18-30:50 on lab porc, edge porc,
    // forward radar and the commander group, first fusion 33:54): while no fusion stands, the pad's fusion order is
    // asked ahead of the lab porc, agitator, tactical and long-range AA rungs (front.as Front_BuilderAiMakeTask).
    // Fusions only: AFUS keep their place after those rungs. Same gates as Drive (pad planned, free T2 constructor,
    // EcoPadDriveFusionMinute, Afford, one open pad reactor order at a time); cost one FinishedFusions() count.
    IUnitTask@ FirstFusion(CCircuitUnit@ u)
    {
        if (!Global::RoleSettings::Front::EcoPadFusionFirst || FinishedFusions() > 0) return null;
        return Drive(u, true);
    }
    // owner 2026-12-19 (Swirly Rock AI 13): a pad reactor frame that stands with nobody on it (its builder was
    // thrown off) gets this free T2 constructor back, ahead of the local mex upgrade (builder.as). Standing frames
    // only: an unstarted order waits for Drive. One pass over the pad's reactor orders (a handful).
    IUnitTask@ Unstaffed(CCircuitUnit@ u)
    {
        if (!Global::RoleSettings::Front::EcoPadDrive || !Active() || u is null || u.circuitDef is null
            || !Team::IsT2Constructor(u.circuitDef) || !FrontFactoryNanos::Free(u)) return null;
        Prune(afusTasks, afusSlots);
        for (uint i = 0; i < afusTasks.length(); ++i) {
            if (afusTasks[i].GetUnits().length() != 0) continue;
            IBuilderTask@ b = cast<IBuilderTask>(afusTasks[i]);
            if (b is null || b.target is null) continue;
            GenericHelpers::LogUtil("[FRONT][Pad] unstaffed frame: " + u.circuitDef.GetName() + " " + u.id + " rejoins "
                + (b.buildDef is null ? "?" : b.buildDef.GetName()), 2);
            return afusTasks[i];
        }
        return null;
    }
    IUnitTask@ Drive(CCircuitUnit@ u, bool fusionOnly = false)
    {
        if (!Global::RoleSettings::Front::EcoPadDrive || !Active() || u is null || u.circuitDef is null
            || !Team::IsT2Constructor(u.circuitDef) || !FrontFactoryNanos::Free(u)) return null;
        Prune(afusTasks, afusSlots);
        if (afusTasks.length() > 0) {
            for (uint i = 0; i < afusTasks.length(); ++i) {
                if (afusTasks[i].GetUnits().length() != 0) continue;
                if (fusionOnly) {
                    IBuilderTask@ b = cast<IBuilderTask>(afusTasks[i]);
                    if (b is null || !(b.buildDef is FusionDef())) continue;
                }
                return afusTasks[i];   // nobody on it: take it
            }
            return null;
        }
        const int minute = ai.frame / (60 * SECOND);
        CCircuitDef@ fusion = FusionDef();
        CCircuitDef@ afus = AfusDef();
        const int reactorsStarted = FrontEcoLadder::FusionsTotal() + FrontEcoLadder::AdvFusionsTotal();
        IUnitTask@ t = null;
        string what = "";
        if (reactorsStarted < 2 && minute >= Global::RoleSettings::Front::EcoPadDriveFusionMinute && !ReclaimFusions() && Afford(fusion)) {
            @t = Reactor(u, fusion, "pad drive: fusion " + (reactorsStarted + 1) + "/2" + (fusionOnly ? " (ahead of porc jobs)" : ""));
            what = "fusion";
        }
        if (fusionOnly) return t;
        const bool afusOpen = AfusOpen();
        if (t is null && afusOpen && FrontEcoLadder::AdvFusionsTotal() < Global::RoleSettings::Front::EcoPadDriveAfus && Afford(afus)) {
            @t = Reactor(u, afus, "pad drive: AFUS " + (FrontEcoLadder::AdvFusionsTotal() + 1) + "/" + Global::RoleSettings::Front::EcoPadDriveAfus);
            what = "AFUS";
        }
        if (t is null && ai.frame - driveLog >= 60 * SECOND && afusOpen && FrontEcoLadder::AdvFusionsTotal() < Global::RoleSettings::Front::EcoPadDriveAfus) {
            driveLog = ai.frame;
            GenericHelpers::LogUtil("[FRONT][Pad] drive waits: AFUS " + FrontEcoLadder::AdvFusionsTotal() + "/" + Global::RoleSettings::Front::EcoPadDriveAfus
                + (Afford(afus) ? " (no bay in reach of " + u.circuitDef.GetName() + " " + u.id + ")" : " (metal +" + int(Economy::GetMinMetalIncomeLast10s())
                + " bank " + int(aiEconomyMgr.metal.current) + ", AFUS " + (afus is null ? 0 : int(afus.costM)) + ")"), 1);
        }
        return t;
    }

    // ---- T2 converters --------------------------------------------------------------------------------
    // FrontOverflow::OrderCell: a pad's free converter bay first, pads in order (u may be null: native assigns a builder)
    IUnitTask@ Converter(CCircuitUnit@ u, CCircuitDef@ d, const string &in why)
    {
        if (!InUse() || d is null || !(d is ConvDef())) return null;
        if (u !is null && (u.circuitDef is null || !u.circuitDef.CanBuild(d))) return null;
        Prune(convTasks, convSlots);
        if (int(convTasks.length()) >= AiMax(1, Global::RoleSettings::Front::EcoPadConvertersInFlight)) {
            IUnitTask@ best = null;
            uint fewest = 1000;
            for (uint i = 0; i < convTasks.length(); ++i) {
                if (u !is null && !aiTerrainMgr.CanReachAt(u,
                    aiTerrainMgr.GetReservationPos(convSlots[i]), u.circuitDef.GetBuildDistance())) continue;
                const uint n = convTasks[i].GetUnits().length();
                if (n < fewest) { fewest = n; @best = convTasks[i]; }
            }
            return best;
        }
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
    // Where pad p's work is: the open reactor / converter order nearest its centre (within 600), else its centre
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
            IUnitTask@ best = null;
            uint fewest = 1000;
            for (uint i = 0; i < nanoTasks.length(); ++i)
                if (aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(nanoSlots[i]), u.circuitDef.GetBuildDistance())) {
                    const uint n = nanoTasks[i].GetUnits().length();
                    if (n < fewest) { fewest = n; @best = nanoTasks[i]; }
                }
            return best;
        }
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ fusion = FusionDef();
        CCircuitDef@ conv = ConvDef();
        for (uint pi = 0; pi < pads.length(); ++pi) {
            Pad@ p = pads[pi];
            const int reactorsUsed = Count(p, p.reactor, afus, -1) - Count(p, p.reactor, afus, 0) + Count(p, p.reactor, fusion, -1) + OverflowOn(int(pi), -1);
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
                    + " by " + u.circuitDef.GetName() + " " + u.id + " | pad reactors " + reactorsUsed + " converters " + convertersUsed, 1);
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

    // ---- blueprint printout ---------------------------------------------------------------------------
    // Marks def d's slots of group on pad p into grid (w x h cells from cell x0, z0); upper case when built.
    void Mark(array<int>@ grid, int w, int h, int x0, int z0, Pad@ p, int group, CCircuitDef@ d, int lower)
    {
        if (d is null || group <= 0) return;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(p.zone, group, d, ids);
        MarkIds(grid, w, h, x0, z0, ids, d, lower);
    }
    void MarkIds(array<int>@ grid, int w, int h, int x0, int z0, const array<int> &in ids, CCircuitDef@ d, int lower)
    {
        const int fx = d.GetFootprintX(), fz = d.GetFootprintZ();
        for (uint i = 0; i < ids.length(); ++i) {
            const int state = aiTerrainMgr.GetReservationState(ids[i]);
            if (state < 0) continue;
            const AIFloat3 pos = aiTerrainMgr.GetReservationPos(ids[i]);
            const int ch = state == 3 ? lower - 32 : lower;
            const int cx0 = int(floor((pos.x - float(fx) * 8.0f) / 16.0f + 0.5f)) - x0;
            const int cz0 = int(floor((pos.z - float(fz) * 8.0f) / 16.0f + 0.5f)) - z0;
            for (int z = cz0; z < cz0 + fz; ++z) for (int x = cx0; x < cx0 + fx; ++x)
                if (x >= 0 && z >= 0 && x < w && z < h) grid[z * w + x] = ch;
        }
    }
    string Ch(int c)
    {
        switch (c) {
            case 110: return "n"; case 78: return "N"; case 97: return "a"; case 65: return "A";
            case 102: return "f"; case 70: return "F"; case 99: return "c"; case 67: return "C";
            case 111: return "o"; case 79: return "O";
        }
        return "+";
    }
    void Print(Pad@ p, int pi, const string &in why)
    {
        if (p is null) return;
        const int x0 = aiTerrainMgr.GetLayoutInt(p.key + ".minX", 0), z0 = aiTerrainMgr.GetLayoutInt(p.key + ".minZ", 0);
        const int w = aiTerrainMgr.GetLayoutInt(p.key + ".maxX", 0) - x0, h = aiTerrainMgr.GetLayoutInt(p.key + ".maxZ", 0) - z0;
        if (w <= 0 || h <= 0 || w > 128 || h > 128) return;
        array<int> grid(w * h, 43);   // '+': zone ground with no bay
        Mark(grid, w, h, x0, z0, p, p.converter, ConvDef(), 99);   // c
        Mark(grid, w, h, x0, z0, p, p.reactor, AfusDef(), 97);     // a
        Mark(grid, w, h, x0, z0, p, p.reactor, FusionDef(), 102);  // f
        Mark(grid, w, h, x0, z0, p, p.support, NanoDef(), 110);    // n
        array<int> over;
        for (uint i = 0; i < overflowSlots.length(); ++i) if (overflowPads[i] == pi) over.insertLast(overflowSlots[i]);
        CCircuitDef@ afus = AfusDef();
        if (afus !is null) MarkIds(grid, w, h, x0, z0, over, afus, 111);   // o
        GenericHelpers::LogUtil("[FRONT][Pad][BP] pad " + pi + " " + why + " at " + FrontEcoLadder::Clock(ai.frame) + " shape "
            + aiTerrainMgr.GetLayoutInt(p.key + ".columns", 0) + "x" + aiTerrainMgr.GetLayoutInt(p.key + ".rows", 0)
            + " facing " + p.facing + " cells " + w + "x" + h + " from " + (x0 * 16) + "," + (z0 * 16)
            + " | N turret A AFUS F fusion C converter O overflow AFUS (lower case: reserved, upper: built)", 1);
        for (int z = 0; z < h; ++z) {
            string row = "";
            for (int x = 0; x < w; ++x) row += Ch(grid[z * w + x]);
            GenericHelpers::LogUtil("[FRONT][Pad][BP] pad " + pi + " r" + (z < 10 ? "0" : "") + z + " " + row, 1);
        }
    }

    // ---- replanning a pad taken over early ------------------------------------------------------------
    // Headless 12-02 round 2: allied AIR / TECH layouts (higher placement tiers, allied_layout priority) were laid
    // over freshly reserved FRONT pads at 1-4 min and killed their turret slots ("[Layout][Pad] dead slot ... ally=1").
    // While nothing on the first pad is ordered or built, a pad that has lost turret slots or is below
    // EcoPadMinAfusBays AFUS bays is released and planned again at the next origin (at most EcoPadReplans times).
    int replans = 0;
    int replanCheck = 0;
    bool Replan()
    {
        if (pads.length() != 1 || replans >= Global::RoleSettings::Front::EcoPadReplans || ai.frame < replanCheck) return false;
        replanCheck = ai.frame + 5 * SECOND;
        Pad@ p = pads[0];
        CCircuitDef@ nano = NanoDef();
        CCircuitDef@ afus = AfusDef();
        CCircuitDef@ fusion = FusionDef();
        CCircuitDef@ conv = ConvDef();
        if (afusTasks.length() > 0 || convTasks.length() > 0 || nanoTasks.length() > 0) return false;
        const int turrets = Count(p, p.support, nano, -1), turretsFree = Count(p, p.support, nano, 0);
        const int afusBays = Count(p, p.reactor, afus, -1) + Count(p, p.reactor, fusion, -1);
        // anything ordered or built on the pad keeps it
        if (turretsFree < turrets || Count(p, p.reactor, fusion, -1) > 0 || Count(p, p.reactor, afus, 0) < Count(p, p.reactor, afus, -1)
            || Count(p, p.converter, conv, 0) < Count(p, p.converter, conv, -1)) return false;
        if (turrets >= 16 && afusBays >= Global::RoleSettings::Front::EcoPadMinAfusBays) return false;
        replans++;
        GenericHelpers::LogUtil("[FRONT][Pad] pad 0 at " + int(p.centre.x) + "," + int(p.centre.z) + " lost its ground (turrets " + turrets
            + "/16, AFUS bays " + afusBays + ") at " + FrontEcoLadder::Clock(ai.frame) + ": released, planning again (" + replans + " of "
            + Global::RoleSettings::Front::EcoPadReplans + ")", 1);
        bool wasOn;
        if (LayoutOpen(wasOn)) {
            aiTerrainMgr.ReleaseZone(p.zone);
            if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
        }
        aiTerrainMgr.SetLayoutInt(p.key + ".zone", 0);
        aiTerrainMgr.SetLayoutInt(PAD + ".count", 0);
        pads.resize(0);
        retryAfter = 0;
        if (givenUp) { givenUp = false; aiTerrainMgr.SetLayoutInt(PAD + ".given_up", 0); }
        if (tries >= Global::RoleSettings::Front::EcoPadPlanTries) tries = Global::RoleSettings::Front::EcoPadPlanTries - 5;
        return true;
    }

    // ---- tick (Front_MainUpdate, every second) --------------------------------------------------------
    int statusLog = -100000;
    int restoreAfter = 0;
    int printAfter = -1;
    bool inUseLogged = false;
    void Tick()
    {
        if (!On()) return;
        Load();
        if (pads.length() == 0) {
            if (givenUp || ai.frame < retryAfter || ai.frame < Global::RoleSettings::Front::EcoPadPlanSeconds * SECOND) return;
            Plan();
            return;
        }
        if (Replan()) return;
        SwapNatives();
        PlanExtra();
        // the T1 eco comes down once the first fusion stands (front_reclaim.as): its ground near the turrets is
        // laid back into the blueprint; fusion bays with no fusion return to AFUS bays
        // Headless 12-03 round 3: after both pad fusions were reclaimed, native fusion orders took the freed fusion
        // reservations (native placement matches a reserved slot of its def) before the 10 s return below, and the
        // bays held fusions again. In the fusions' reclaim era an emptied fusion bay goes back to AFUS at once.
        if (ReclaimFusions() && Total(3, 0) > 0) restoreAfter = 0;
        if (ai.frame >= restoreAfter && FinishedFusions() >= 1) {
            restoreAfter = ai.frame + Global::RoleSettings::Front::EcoPadRestoreSeconds * SECOND;
            const int returned = ReturnFusionBays();
            bool wasOn;
            if (LayoutOpen(wasOn)) {
                int restored = 0;
                for (uint i = 0; i < pads.length(); ++i)
                    restored += aiTerrainMgr.RestoreEconomyPad(pads[i].key, NanoDef(), AfusDef(), ConvDef(), 32);
                if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
                restoredTotal += restored;
                if (restored > 0 || returned > 0)
                    GenericHelpers::LogUtil("[FRONT][Pad] blueprint: " + restored + " bays laid back on freed ground (" + restoredTotal + " so far), "
                        + returned + " fusion bays returned to AFUS | turrets " + Total(0, -1) + " AFUS bays " + Total(1, -1)
                        + " converter bays " + Total(2, -1) + " at " + FrontEcoLadder::Clock(ai.frame), 1);
            }
        }
        if (ReclaimFusions() && ai.frame - reclaimLog >= 60 * SECOND && Total(3, 3) > 0) {
            reclaimLog = ai.frame;
            GenericHelpers::LogUtil("[FRONT][Pad] fusions due for reclaim: AFUS " + FrontEcoLadder::AdvFusions() + " standing, "
                + FrontEcoLadder::AdvFusionsTotal() + " started; fusions on the pad " + Total(3, 3), 1);
        }
        // the printout: every EcoPadPrintMinutes, and when a pad's fourth AFUS stands
        for (uint i = 0; i < pads.length(); ++i) {
            if (pads[i].fourLogged || Count(pads[i], pads[i].reactor, AfusDef(), 3) < 4) continue;
            pads[i].fourLogged = true;
            GenericHelpers::LogUtil("[FRONT][Pad] pad " + i + ": four AFUS stand at " + FrontEcoLadder::Clock(ai.frame), 1);
            Print(pads[i], int(i), "four AFUS");
        }
        const int every = AiMax(1, Global::RoleSettings::Front::EcoPadPrintMinutes) * 60 * SECOND;
        if (printAfter < 0) printAfter = every;
        if (ai.frame >= printAfter) {
            printAfter = ai.frame + every;
            for (uint i = 0; i < pads.length(); ++i) Print(pads[i], int(i), "periodic");
        }
        if (ai.frame - statusLog < 60 * SECOND) return;
        statusLog = ai.frame;
        int overflowStanding = 0;
        for (uint i = 0; i < overflowSlots.length(); ++i) if (aiTerrainMgr.GetReservationState(overflowSlots[i]) == 3) ++overflowStanding;
        GenericHelpers::LogUtil("[FRONT][Pad] status at " + FrontEcoLadder::Clock(ai.frame) + " | pads " + pads.length()
            + " | turrets " + Total(0, 3) + " standing, " + Total(0, 2) + " framed of " + Total(0, -1)
            + " | AFUS " + Total(1, 3) + " standing, " + Total(1, 2) + " framed, " + Total(1, 1) + " ordered of " + Total(1, -1)
            + " bays; fusions on pads " + Total(3, 3) + " standing of " + Total(3, -1) + "; overflow " + overflowStanding + " standing of " + overflowSlots.length()
            + " | converters " + Total(2, 3) + " standing, " + Total(2, 2) + " framed of " + Total(2, -1)
            + " | AFUS total " + FrontEcoLadder::AdvFusions() + "/" + FrontEcoLadder::AdvFusionsTotal() + " fusions total " + FrontEcoLadder::Fusions()
            + " | open orders reactor " + afusTasks.length() + " conv " + convTasks.length() + " turret " + nanoTasks.length()
            + " | native reactor orders seen " + nativeSeenCount + " moved " + nativeMoved + " kept " + nativeKept
            + " | E +" + int(aiEconomyMgr.energy.income) + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage)
            + " M +" + int(Economy::GetMinMetalIncomeLast10s()), 1);
    }

    // Front_BuilderAiTaskRemoved: how a pad order ended; an overflow site whose order died unframed is freed
    void TaskRemoved(IUnitTask@ task, bool done)
    {
        if (task is null || !InUse()) return;
        string what = "";
        int slot = -1;
        for (uint i = 0; i < afusTasks.length() && slot < 0; ++i) if (afusTasks[i] is task) { what = "reactor"; slot = afusSlots[i]; }
        for (uint i = 0; i < convTasks.length() && slot < 0; ++i) if (convTasks[i] is task) { what = "T2 converter"; slot = convSlots[i]; }
        for (uint i = 0; i < nanoTasks.length() && slot < 0; ++i) if (nanoTasks[i] is task) { what = "turret"; slot = nanoSlots[i]; }
        if (slot < 0) return;
        IBuilderTask@ bt = cast<IBuilderTask>(task);
        const bool framed = bt !is null && bt.target !is null;
        if (bt !is null && bt.buildDef !is null && what == "reactor") what = bt.buildDef.GetName();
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
