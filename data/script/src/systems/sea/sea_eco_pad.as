// SEA T2 eco pad fallback (owner 2026-12-13; Sea::EcoPad, on in experimental_balanced).
//   "Let's make a fallback that resembles what we did with FRONT: 2x8 or 4x4 sea nanos, fusions, and t2 sea
//   energy converters."
// Supreme Isthmus 12-12 (Cortex SEA): every sweep of the T2 eco template (sea_eco_layout.as PlanTemplate) failed
// for the whole game, and T2EconomyTemplate makes naval fusions and advanced naval converters template-only, so
// the AI built no fusion and no T2 converter. After EcoPadAfterSweeps template sweeps fail, SEA first attempts
// its compact 2x2 turret / one fusion / converter blocks. Only after those compact searches also fail and no
// economy block stands is this pad planned with the same native blueprint FRONT uses
// (aiTerrainMgr.PlanEconomyPad, src/circuit/terrain/EconomyPad.h): a 16-turret block of Naval Construction
// Turrets, 4 x 4 or 2 x 8 (whichever fits, every facing and side), a 2 x 2 reactor block of naval fusions flush
// against it, and the requisite advanced naval converter bays (EcoPadConverterShare of four fusions' energy) flush
// against the turret block's other edges. Searched behind the T1 harbour, its flanks, deeper, then the harbour
// itself; dropped when it would cut the harbour's ship paths (SeaLayout::NewlyBlocked).
//   - Fusions: SEA's fusion orders (EconomyGrowth / ContinuousGrowth, their funding gates unchanged) take the
//     pad's reactor bays nearest the turrets; once all four are used, an overflow site where at least half the
//     pad's turrets reach (Cortex wants six).
//   - T2 converters: SEA's advanced converter orders take the pad's converter bays.
//   - Turrets: built by T1 construction ships (T2 subs cannot build them). A fusion order asks first for
//     EcoPadFirstNanos turrets; the first fusion waits until FusionMinimumTurrets stand or are under way (at most
//     EcoPadNanoWaitSeconds), then the target grows by EcoPadNanosPerFusion per standing fusion and one per two
//     standing converters, up to the 16 slots. EcoPadNanosInFlight at a time.
// Logs [SEA][Pad]: when the fallback fires, the plan, the first fusion placed and standing with the eco turret
// counts at that moment, a status line every minute and a blueprint printout every EcoPadPrintMinutes.
// Cost: planning is at most EcoPadPlanTries native calls of <= EcoPadCandidates templates, 10 s apart, once.
// Asks read the pad's bay groups (<= 64 ids) and test reach for at most 3 bays; the overflow search is at most
// EcoPadOverflowCandidates probes, 20 s back-off. The tick is once a second (SeaEcoLayout::Tick).
namespace SeaEcoPad {
    const string PAD = "sea.pad";
    bool On() { return Global::RoleSettings::Sea::EcoPad && Global::RoleSettings::Sea::T2EconomyTemplate; }

    int zone = 0, support = 0, reactor = 0, converter = 0, facing = 0;
    AIFloat3 centre = AIFloat3(-1.0f, 0.0f, -1.0f);
    bool loaded = false, fired = false, givenUp = false;
    int tries = 0, retryAfter = 0, firedFrame = -1;
    int wantsFusionFrame = -1;
    int firstFusionFrame = -1, firstFusionStandFrame = -1;
    array<IUnitTask@> reactorTasks, convTasks, nanoTasks;
    array<int> reactorSlots, convSlots, nanoSlots;
    array<int> overflowSlots;
    int overflowRetry = 0;

    string Side() { return Global::AISettings::Side; }
    CCircuitDef@ NanoDef() { return ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(Side())); }
    CCircuitDef@ FusionDef() { return ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(Side())); }
    CCircuitDef@ ConvDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvNavalEnergyConverterNameForSide(Side())); }
    string Clock(int frame) {
        const int s = AiMax(0, frame) / SECOND;
        const int m = s / 60, r = s % 60;
        return (m < 10 ? "0" : "") + m + ":" + (r < 10 ? "0" : "") + r;
    }

    void Load()
    {
        if (loaded) return;
        loaded = true;
        zone = aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0);
        support = aiTerrainMgr.GetLayoutInt(PAD + ".support", 0);
        reactor = aiTerrainMgr.GetLayoutInt(PAD + ".reactor", 0);
        converter = aiTerrainMgr.GetLayoutInt(PAD + ".converter", 0);
        facing = aiTerrainMgr.GetLayoutInt(PAD + ".facing", 0);
        centre = AIFloat3(float(aiTerrainMgr.GetLayoutInt(PAD + ".x", -1)), 0.0f, float(aiTerrainMgr.GetLayoutInt(PAD + ".z", -1)));
        fired = aiTerrainMgr.GetLayoutInt(PAD + ".fired", 0) != 0;
        givenUp = aiTerrainMgr.GetLayoutInt(PAD + ".given_up", 0) != 0;
        tries = aiTerrainMgr.GetLayoutInt(PAD + ".tries", 0);
    }
    void Reset()
    {
        loaded = false; fired = false; givenUp = false; zone = 0; tries = 0; retryAfter = 0; firedFrame = -1;
        wantsFusionFrame = -1; firstFusionFrame = -1; firstFusionStandFrame = -1;
        reactorTasks.resize(0); reactorSlots.resize(0); convTasks.resize(0); convSlots.resize(0);
        nanoTasks.resize(0); nanoSlots.resize(0); overflowSlots.resize(0);
    }
    bool Active() { if (!On()) return false; Load(); return zone > 0; }

    // ---- counting ---------------------------------------------------------------------------------------
    // Slots of group (def d) in state; -1 state = any. States: 0 free, 1 ordered, 2 framed, 3 built.
    int Count(int group, CCircuitDef@ d, int state)
    {
        if (zone <= 0 || group <= 0 || d is null) return 0;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(zone, group, d, ids);
        if (state < 0) return int(ids.length());
        int n = 0;
        for (uint i = 0; i < ids.length(); ++i) if (aiTerrainMgr.GetReservationState(ids[i]) == state) ++n;
        return n;
    }
    int OverflowIn(int state)
    {
        int n = 0;
        for (uint i = 0; i < overflowSlots.length(); ++i)
            if (state < 0 || aiTerrainMgr.GetReservationState(overflowSlots[i]) == state) ++n;
        return n;
    }
    int FusionsStanding() { return Count(reactor, FusionDef(), 3) + OverflowIn(3); }
    int FusionsUsed() { return Count(reactor, FusionDef(), -1) - Count(reactor, FusionDef(), 0) + OverflowIn(-1) - OverflowIn(0); }
    string Nanos()
    {
        CCircuitDef@ nano = NanoDef();
        return "eco turrets " + Count(support, nano, 3) + " standing, " + Count(support, nano, 2) + " framed, "
            + Count(support, nano, 1) + " ordered of " + Count(support, nano, -1);
    }

    // ---- planning ---------------------------------------------------------------------------------------
    // Headless 12-13 (isthmus-1, team 0): five origins near the harbour all failed and the pad gave up at 04:11.
    // Origins are now rings round the harbour (radii 400, 800, 1200, eight bearings each, nearest ring first,
    // straight back first), never forward of it, then the harbour itself; the list repeats.
    AIFloat3 Origin(const AIFloat3 &in harbor, int k)
    {
        const int dir = SeaEcoLayout::direction;
        // bearings from straight back: 0, +-45, +-90 (flanks), +-135 would be forward and are skipped
        const array<float> across = {0.0f, 0.7071f, -0.7071f, 1.0f, -1.0f};
        const array<float> along = {-1.0f, -0.7071f, -0.7071f, 0.0f, 0.0f};
        const int i = k % 16;
        if (i == 15) return harbor;
        const int ring = i / 5, b = i % 5;
        const float r = 400.0f * float(ring + 1);
        return LayoutHelpers::Offset(harbor, dir, across[b] * r, along[b] * r);
    }
    int RequisiteConverters()
    {
        CCircuitDef@ fusion = FusionDef();
        CCircuitDef@ conv = ConvDef();
        if (fusion is null || conv is null) return 0;
        const float e = 4.0f * aiEconomyMgr.GetEnergyMake(fusion) * Global::RoleSettings::Sea::EcoPadConverterShare;
        return AiMax(4, AiMin(Global::RoleSettings::Sea::EcoPadMaxConverters, int(e / AiMax(1.0f, aiEconomyMgr.GetEnergyUse(conv)) + 0.5f)));
    }
    bool LayoutOpen(bool &out wasOn)
    {
        wasOn = aiTerrainMgr.IsLayoutEnabled();
        return wasOn || aiTerrainMgr.SetLayoutEnabled(true);
    }
    void GiveUp(const string &in why)
    {
        givenUp = true; aiTerrainMgr.SetLayoutInt(PAD + ".given_up", 1);
        GenericHelpers::LogUtil("[SEA][Pad] " + why, 1);
    }
    bool Plan()
    {
        if (givenUp || ai.frame < retryAfter) return false;
        retryAfter = ai.frame + 10 * SECOND;
        CCircuitDef@ nano = NanoDef();
        CCircuitDef@ fusion = FusionDef();
        CCircuitDef@ conv = ConvDef();
        if (nano is null || fusion is null || conv is null) { GiveUp("no naval turret / fusion / T2 converter for " + Side() + ": no pad"); return false; }
        const AIFloat3 harbor = SeaEcoLayout::Harbor();
        if (harbor.x < 0) return false;
        bool wasOn;
        if (!LayoutOpen(wasOn)) { GiveUp("native layout refused: no pad"); return false; }
        const AIFloat3 origin = Origin(harbor, tries);
        tries++;
        aiTerrainMgr.SetLayoutInt(PAD + ".tries", tries);
        int f = SeaEcoLayout::direction;
        if (f < 0 || f > 3) f = 0;
        SeaLayout::PathState@ paths = SeaLayout::Baseline(harbor);
        const array<AIFloat3> prefs;
        bool ok = aiTerrainMgr.PlanEconomyPad(PAD, nano, fusion, conv, origin, f, Global::RoleSettings::Sea::EcoPadShapes,
            RequisiteConverters(), Global::RoleSettings::Sea::EcoPadConverterLayers, Global::RoleSettings::Sea::EcoPadMinReactorBays,
            Global::RoleSettings::Sea::EcoPadMinSupport, Global::RoleSettings::Sea::EcoPadCandidates,
            Global::RoleSettings::Sea::EcoPadSearchRadius, Global::RoleSettings::Sea::EcoPadNeighbourClearance, prefs, 0.0f);
        int z = aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0);
        if (ok && z > 0 && SeaLayout::NewlyBlocked(paths, harbor)) {
            aiTerrainMgr.ReleaseZone(z);
            aiTerrainMgr.SetLayoutInt(PAD + ".zone", 0);
            GenericHelpers::LogUtil("[SEA][Pad] site near " + int(origin.x) + "," + int(origin.z) + " dropped: it cuts the harbour's ship paths", 1);
            ok = false;
        }
        if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (ok && z > 0) {
            loaded = false; Load();
            SeaLayout::geometryFrame = -1; SeaLayout::Invalidate();
            GenericHelpers::LogUtil("[SEA][Pad] pad at " + int(centre.x) + "," + int(centre.z) + " facing " + facing
                + " shape " + aiTerrainMgr.GetLayoutInt(PAD + ".columns", 0) + "x" + aiTerrainMgr.GetLayoutInt(PAD + ".rows", 0)
                + " turrets=" + aiTerrainMgr.GetGroupCount(support, false) + " fusionBays=" + aiTerrainMgr.GetGroupCount(reactor, false)
                + " converterBays=" + aiTerrainMgr.GetGroupCount(converter, false) + "/" + aiTerrainMgr.GetLayoutInt(PAD + ".converters", 0)
                + " zone=" + zone + " harbour " + int(harbor.x) + "," + int(harbor.z) + " | origin " + ((tries - 1) % 5 + 1) + " of 5, try " + tries
                + " at " + Clock(ai.frame), 1);
            Print("reserved");
            return true;
        }
        GenericHelpers::LogUtil("[SEA][Pad] no pad site at origin " + int(origin.x) + "," + int(origin.z) + " (try " + tries
            + " of " + Global::RoleSettings::Sea::EcoPadPlanTries + ")", 1);
        // never a permanent give-up: the harbour's ground changes (tidals reclaimed, ships gone); after
        // EcoPadPlanTries the search pauses EcoPadRetrySeconds and runs the origin list again
        if (tries % AiMax(1, Global::RoleSettings::Sea::EcoPadPlanTries) == 0) {
            retryAfter = ai.frame + Global::RoleSettings::Sea::EcoPadRetrySeconds * SECOND;
            GenericHelpers::LogUtil("[SEA][Pad] no pad after " + tries + " tries: fusions and T2 converters still wait; searching again in "
                + Global::RoleSettings::Sea::EcoPadRetrySeconds + " s", 1);
        }
        return false;
    }

    // ---- bays -------------------------------------------------------------------------------------------
    void Prune(array<IUnitTask@>@ tasks, array<int>@ slots)
    {
        for (int i = int(tasks.length()) - 1; i >= 0; --i) {
            if (tasks[i] !is null && !tasks[i].IsDead()) continue;
            const int k = overflowSlots.find(slots[i]);
            if (k >= 0 && aiTerrainMgr.GetReservationState(slots[i]) == 0) {
                aiTerrainMgr.ReleaseReservation(slots[i]);
                overflowSlots.removeAt(uint(k));
            }
            tasks.removeAt(uint(i)); slots.removeAt(uint(i));
        }
    }
    // The free bay of group (def d) nearest anchor that u can reach; -1 if none. At most 3 reach tests.
    int Bay(int group, CCircuitDef@ d, CCircuitUnit@ u, const AIFloat3 &in anchor)
    {
        if (zone <= 0 || group <= 0 || d is null) return -1;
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
    AIFloat3 TurretCentre(bool &out any)
    {
        CCircuitDef@ nano = NanoDef();
        any = false;
        AIFloat3 c(0.0f, 0.0f, 0.0f);
        if (nano is null) return centre;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(zone, support, nano, ids);
        for (uint i = 0; i < ids.length(); ++i) { const AIFloat3 p = aiTerrainMgr.GetReservationPos(ids[i]); c.x += p.x; c.z += p.z; }
        if (ids.length() == 0) return centre;
        any = true;
        c.x /= float(ids.length()); c.z /= float(ids.length());
        return c;
    }
    // An extra fusion site where at least half of the pad's turret slots reach; reserved slot id or -1.
    int Overflow(CCircuitDef@ fusion, CCircuitUnit@ u)
    {
        if (ai.frame < overflowRetry) return -1;
        CCircuitDef@ nano = NanoDef();
        if (nano is null || fusion is null) return -1;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(zone, support, nano, ids);
        array<AIFloat3> turrets;
        for (uint i = 0; i < ids.length(); ++i) turrets.insertLast(aiTerrainMgr.GetReservationPos(ids[i]));
        if (turrets.length() == 0) return -1;
        bool any;
        const AIFloat3 c = TurretCentre(any);
        const float reach = nano.GetBuildDistance(), reachU = u is null ? 0.0f : u.circuitDef.GetBuildDistance();
        const float step = 48.0f;
        const int cap = AiMax(16, Global::RoleSettings::Sea::EcoPadOverflowCandidates);
        bool wasOn;
        if (!LayoutOpen(wasOn)) return -1;
        int probes = 0, slot = -1;
        for (int ring = 1; float(ring) * step <= reach && probes < cap && slot < 0; ++ring) {
            const int n = 8 * ring;
            for (int k = 0; k < n && probes < cap && slot < 0; ++k) {
                const float a = 6.2831853f * float(k) / float(n);
                const AIFloat3 site(c.x + cos(a) * float(ring) * step, 0.0f, c.z + sin(a) * float(ring) * step);
                ++probes;
                int inReach = 0;
                for (uint t = 0; t < turrets.length(); ++t) if (MapHelpers::SqDist(turrets[t], site) <= reach * reach) ++inReach;
                if (inReach * 2 < int(turrets.length()) || !aiTerrainMgr.CanReserveBuilding(fusion, site, facing)) continue;
                if (u !is null && !aiTerrainMgr.CanReachAt(u, site, reachU)) continue;
                slot = aiTerrainMgr.ReserveBuilding(fusion, site, facing, 0);
            }
        }
        if (!wasOn) aiTerrainMgr.SetLayoutEnabled(false);
        if (slot < 0) overflowRetry = ai.frame + 20 * SECOND;
        return slot;
    }
    // Turrets under way or standing on the pad
    int NanosUsed() { CCircuitDef@ nano = NanoDef(); return Count(support, nano, -1) - Count(support, nano, 0); }

    // ---- SeaEcoLayout::Place: fusions and advanced converters --------------------------------------------
    IUnitTask@ Place(CCircuitUnit@ u, CCircuitDef@ d, Task::BuildType kind)
    {
        if (!Active() || u is null || u.circuitDef is null || d is null || !u.circuitDef.CanBuild(d)) return null;
        CCircuitDef@ fusion = FusionDef();
        CCircuitDef@ conv = ConvDef();
        const bool isFusion = d is fusion;
        if (!isFusion && !(d is conv)) return null;
        bool any;
        const AIFloat3 anchor = TurretCentre(any);
        int slot = -1;
        bool overflow = false;
        if (isFusion) {
            Prune(reactorTasks, reactorSlots);
            if (wantsFusionFrame < 0) {
                wantsFusionFrame = ai.frame;
                GenericHelpers::LogUtil("[SEA][Pad] fusion wanted at " + Clock(ai.frame) + " | " + Nanos(), 1);
            }
            // the first fusion waits for its first turrets (T1 ships build them), at most EcoPadNanoWaitSeconds
            if (FusionsUsed() == 0 && NanosUsed() < Global::RoleSettings::Sea::FusionMinimumTurrets
                && ai.frame - wantsFusionFrame < Global::RoleSettings::Sea::EcoPadNanoWaitSeconds * SECOND) return null;
            slot = Bay(reactor, fusion, u, anchor);
            if (slot < 0 && Count(reactor, fusion, 0) == 0) { slot = Overflow(fusion, u); overflow = slot >= 0; }
        } else {
            Prune(convTasks, convSlots);
            slot = Bay(converter, conv, u, anchor);
        }
        if (slot < 0) return null;
        IUnitTask@ t = SeaLayout::Pinned(d, slot, kind, Task::Priority::NORMAL);
        if (t is null) { if (overflow) aiTerrainMgr.ReleaseReservation(slot); return null; }
        const AIFloat3 at = aiTerrainMgr.GetReservationPos(slot);
        if (isFusion) {
            reactorTasks.insertLast(t); reactorSlots.insertLast(slot);
            if (overflow) overflowSlots.insertLast(slot);
            const bool first = firstFusionFrame < 0;
            if (first) firstFusionFrame = ai.frame;
            GenericHelpers::LogUtil("[SEA][Pad] " + (first ? "FIRST " : "") + "fusion placed " + (overflow ? "on an overflow site" : "in a pad bay")
                + " slot=" + slot + " at " + int(at.x) + "," + int(at.z) + " by " + u.circuitDef.GetName() + " " + u.id + " at " + Clock(ai.frame)
                + (firedFrame >= 0 ? " (fallback fired " + Clock(firedFrame) + ")" : "")
                + " | " + Nanos() + " | fusions used " + FusionsUsed() + " standing " + FusionsStanding()
                + " | M +" + int(aiEconomyMgr.metal.income) + " bank " + int(aiEconomyMgr.metal.current)
                + " E +" + int(aiEconomyMgr.energy.income), 1);
        } else {
            convTasks.insertLast(t); convSlots.insertLast(slot);
            GenericHelpers::LogUtil("[SEA][Pad] T2 converter placed slot=" + slot + " at " + int(at.x) + "," + int(at.z) + " at " + Clock(ai.frame)
                + " | converters " + (Count(converter, conv, -1) - Count(converter, conv, 0)) + "/" + Count(converter, conv, -1)
                + " | E +" + int(aiEconomyMgr.energy.income) + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage), 1);
        }
        return t;
    }

    // ---- SeaEcoLayout::Support: the pad's turrets (T1 construction ships) ----------------------------------
    int nanoLog = -100000;
    IUnitTask@ Turret(CCircuitUnit@ u)
    {
        if (!Active() || u is null || u.circuitDef is null) return null;
        CCircuitDef@ nano = NanoDef();
        if (nano is null || !nano.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(nano)) return null;
        CCircuitDef@ conv = ConvDef();
        const int slots = Count(support, nano, -1);
        const int used = slots - Count(support, nano, 0);
        const int convertersUsed = Count(converter, conv, -1) - Count(converter, conv, 0);
        // nothing to help until a fusion is wanted or a converter is on the pad
        if (wantsFusionFrame < 0 && FusionsUsed() == 0 && convertersUsed == 0) return null;
        const int target = AiMin(slots, Global::RoleSettings::Sea::EcoPadFirstNanos
            + Global::RoleSettings::Sea::EcoPadNanosPerFusion * FusionsStanding() + Count(converter, conv, 3) / 2);
        if (used >= target) return null;
        Prune(nanoTasks, nanoSlots);
        if (int(nanoTasks.length()) >= AiMax(1, Global::RoleSettings::Sea::EcoPadNanosInFlight)) {
            for (uint i = 0; i < nanoTasks.length(); ++i)
                if (nanoTasks[i].GetUnits().length() == 0
                    && aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(nanoSlots[i]), u.circuitDef.GetBuildDistance()))
                    return nanoTasks[i];   // an open turret order nobody is on
            return null;
        }
        if (!SeaEconomy::Fund(nano, u.circuitDef.GetBuildSpeed(), 0, 0)) return null;
        // the work under way: an open fusion order, else the fusion bays
        AIFloat3 anchor = centre;
        for (uint i = 0; i < reactorTasks.length(); ++i)
            if (reactorTasks[i] !is null && !reactorTasks[i].IsDead()) { anchor = aiTerrainMgr.GetReservationPos(reactorSlots[i]); break; }
        const int slot = Bay(support, nano, u, anchor);
        if (slot < 0) return null;
        // the energy-based turret cap is lifted by one for it, as for FRONT's pad
        if (nano.maxThisUnit >= 0 && nano.count >= nano.maxThisUnit) nano.maxThisUnit = nano.count + 1;
        IUnitTask@ t = SeaLayout::Pinned(nano, slot, Task::BuildType::NANO, Task::Priority::HIGH);
        if (t is null) return null;
        SeaEconomy::Admit(nano, true, true);
        nanoTasks.insertLast(t); nanoSlots.insertLast(slot);
        if (ai.frame - nanoLog >= 10 * SECOND) {
            nanoLog = ai.frame;
            GenericHelpers::LogUtil("[SEA][Pad] turret " + (used + 1) + "/" + target + " (of " + slots + ") slot=" + slot
                + " by " + u.circuitDef.GetName() + " " + u.id + " at " + Clock(ai.frame) + " | fusions standing " + FusionsStanding()
                + " converters " + convertersUsed, 1);
        }
        return t;
    }

    // ---- blueprint printout -------------------------------------------------------------------------------
    void Mark(array<int>@ grid, int w, int h, int x0, int z0, const array<int> &in ids, CCircuitDef@ d, int lower)
    {
        if (d is null) return;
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
    void MarkGroup(array<int>@ grid, int w, int h, int x0, int z0, int group, CCircuitDef@ d, int lower)
    {
        if (d is null || group <= 0) return;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(zone, group, d, ids);
        Mark(grid, w, h, x0, z0, ids, d, lower);
    }
    string Ch(int c)
    {
        switch (c) {
            case 110: return "n"; case 78: return "N"; case 102: return "f"; case 70: return "F";
            case 99: return "c"; case 67: return "C"; case 111: return "o"; case 79: return "O";
        }
        return "+";
    }
    void Print(const string &in why)
    {
        const int x0 = aiTerrainMgr.GetLayoutInt(PAD + ".minX", 0), z0 = aiTerrainMgr.GetLayoutInt(PAD + ".minZ", 0);
        const int w = aiTerrainMgr.GetLayoutInt(PAD + ".maxX", 0) - x0, h = aiTerrainMgr.GetLayoutInt(PAD + ".maxZ", 0) - z0;
        if (w <= 0 || h <= 0 || w > 128 || h > 128) return;
        array<int> grid(w * h, 43);
        MarkGroup(grid, w, h, x0, z0, converter, ConvDef(), 99);
        MarkGroup(grid, w, h, x0, z0, reactor, FusionDef(), 102);
        MarkGroup(grid, w, h, x0, z0, support, NanoDef(), 110);
        Mark(grid, w, h, x0, z0, overflowSlots, FusionDef(), 111);
        GenericHelpers::LogUtil("[SEA][Pad][BP] " + why + " at " + Clock(ai.frame) + " cells " + w + "x" + h + " from " + (x0 * 16) + "," + (z0 * 16)
            + " | N turret F fusion C converter O overflow fusion (lower case: reserved, upper: built)", 1);
        for (int z = 0; z < h; ++z) {
            string row = "";
            for (int x = 0; x < w; ++x) row += Ch(grid[z * w + x]);
            GenericHelpers::LogUtil("[SEA][Pad][BP] r" + (z < 10 ? "0" : "") + z + " " + row, 1);
        }
    }

    // ---- tick (SeaEcoLayout::Tick, every second) ------------------------------------------------------------
    int statusLog = -100000, printAfter = -1;
    void Tick(int failedSweeps, int failedCompactSweeps, bool geometryReserved)
    {
        if (!On()) return;
        Load();
        if (zone <= 0) {
            if (givenUp || geometryReserved) return;
            if (!SeaMath::EconomyPadFallbackReady(failedSweeps,Global::RoleSettings::Sea::EcoPadAfterSweeps,
                failedCompactSweeps,Global::RoleSettings::Sea::EcoPadAfterCompactSweeps,false)) return;
            if (!fired) {
                fired = true; firedFrame = ai.frame; aiTerrainMgr.SetLayoutInt(PAD + ".fired", 1);
                GenericHelpers::LogUtil("[SEA][Pad] FALLBACK FIRED at " + Clock(ai.frame) + ": the T2 eco template failed "
                    + failedSweeps + " sweeps and the compact pad failed " + failedCompactSweeps
                    + " sweeps (" + SeaEcoLayout::TemplateFailureSummary() + " )", 1);
            }
            Plan();
            return;
        }
        if (firstFusionStandFrame < 0 && FusionsStanding() > 0) {
            firstFusionStandFrame = ai.frame;
            GenericHelpers::LogUtil("[SEA][Pad] FIRST fusion stands at " + Clock(ai.frame) + " (placed " + Clock(firstFusionFrame) + ") | " + Nanos(), 1);
        }
        const int every = AiMax(1, Global::RoleSettings::Sea::EcoPadPrintMinutes) * 60 * SECOND;
        if (printAfter < 0) printAfter = ai.frame + every;
        if (ai.frame >= printAfter) { printAfter = ai.frame + every; Print("periodic"); }
        if (ai.frame - statusLog < 60 * SECOND) return;
        statusLog = ai.frame;
        CCircuitDef@ fusion = FusionDef();
        CCircuitDef@ conv = ConvDef();
        GenericHelpers::LogUtil("[SEA][Pad] status at " + Clock(ai.frame) + " | " + Nanos()
            + " | fusions " + Count(reactor, fusion, 3) + " standing, " + Count(reactor, fusion, 2) + " framed of " + Count(reactor, fusion, -1)
            + " bays, overflow " + OverflowIn(3) + "/" + overflowSlots.length()
            + " | converters " + Count(converter, conv, 3) + " standing, " + Count(converter, conv, 2) + " framed of " + Count(converter, conv, -1)
            + " | open orders fusion " + reactorTasks.length() + " conv " + convTasks.length() + " turret " + nanoTasks.length()
            + " | E +" + int(aiEconomyMgr.energy.income) + " M +" + int(aiEconomyMgr.metal.income), 1);
    }
}
