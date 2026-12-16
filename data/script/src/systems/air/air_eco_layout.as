// AIR's persistent economy modules, independent of the aircraft campus.
// Slots/claims and allied exclusion remain owned by the native layout service.
// D-292: two module kinds share one list and one named-state key space.
//   kind 0 (KindAfus):   AFUS reactor + eight advanced converters (none on metal maps) + support bank
//   kind 1 (KindFusion): ordinary fusion reactor + its own support bank
// A module only ever serves orders of its own kind; reactor spacing applies across kinds.
namespace AirEcoLayout {
    const int KindAfus = 0;
    const int KindFusion = 1;
    string Prefix() { return aiEconomyMgr.IsMetalMap() ? "air.fieldEco." : "air.eco."; }
    int ConverterSlots(int kind = 0) { return kind == KindFusion || aiEconomyMgr.IsMetalMap() ? 0 : 8; }
    string KindName(int kind) { return kind == KindFusion ? "fusion" : "afus"; }
    CCircuitDef@ ReactorDef(const string &in side, int kind) {
        return ai.GetCircuitDef(kind == KindFusion ? UnitHelpers::GetFusionNameForSide(side) : UnitHelpers::GetAdvFusionNameForSide(side));
    }
    int SupportSlots(int kind) {
        return AiMax(0, AiMin(20, kind == KindFusion ? Global::RoleSettings::Air::FusionSupportSlots
            : Global::RoleSettings::Air::EcoSupportSlots));
    }
    bool IsFusion(const CCircuitDef@ d) {
        return d !is null && d.GetName() == UnitHelpers::GetFusionNameForSide(UnitHelpers::GetSideForUnitName(d.GetName()));
    }
    class Module {
        string key;
        string side;
        int zone = 0;
        int facing = 0;
        bool started = false;
        array<int> slots; // reactor first, then advanced converters
        array<int> support; // schema 2: independent economy turret bank
        int supportRetry = 0;
        int kind = 0; // KindAfus or KindFusion; persisted as <key>.kind (absent in schema 2 = KindAfus)
    }
    array<Module@> modules;
    array<int> retryAfter = {0, 0}; // per kind: a failed fusion search never delays AFUS planning, and the reverse
    int planFrame = -100000;
    // Owner 2026-10-19: one reactor order per slot per EcoSlotRetrySeconds.
    // A pinned order marks its slot only on first assignment, so every idle
    // builder re-ordered slot 40 every 8 frames (Entrenched Plains, 120/min).
    dictionary slotAskedUntil; // slot id -> frame the slot may be ordered again
    dictionary supportPositions;
    string PositionKey(const AIFloat3 &in pos) { return "" + int(pos.x / 8.0f + .5f) + ":" + int(pos.z / 8.0f + .5f); }
    bool Owns(const AIFloat3 &in pos) { return supportPositions.exists(PositionKey(pos)) || blockPositions.exists(PositionKey(pos)); }
    int ReactorAt(const AIFloat3 &in pos) {
        const int block = BlockOf(pos);
        if (block >= 0) return ReactorAtBlock(block);
        int owner = -1;
        if (!supportPositions.get(PositionKey(pos), owner) || owner < 0 || owner >= int(modules.length())
            || modules[owner].slots.length() == 0) return -1;
        CCircuitUnit@ u = aiTerrainMgr.GetReservationUnit(modules[owner].slots[0]);
        return u is null ? -1 : u.id;
    }
    void IndexSupport() {
        supportPositions.deleteAll();
        for (uint i = 0; i < modules.length(); ++i) for (uint s = 0; s < modules[i].support.length(); ++s) {
            const int pin = modules[i].support[s];
            if (aiTerrainMgr.GetReservationState(pin) >= 0)
                supportPositions.set(PositionKey(aiTerrainMgr.GetReservationPos(pin)), int(i));
        }
    }

    void Save(Module@ m)
    {
        aiTerrainMgr.SetLayoutInt(Prefix() + "count", int(modules.length()));
        aiTerrainMgr.SetLayoutInt(m.key + ".zone", m.zone);
        aiTerrainMgr.SetLayoutInt(m.key + ".facing", m.facing);
        aiTerrainMgr.SetLayoutInt(m.key + ".started", m.started ? 1 : 0);
        aiTerrainMgr.SetLayoutInt(m.key + ".side", m.side == "cortex" ? 1 : m.side == "legion" ? 2 : 0);
        aiTerrainMgr.SetLayoutInt(m.key + ".count", int(m.slots.length()));
        for (uint i = 0; i < m.slots.length(); ++i) aiTerrainMgr.SetLayoutInt(m.key + ".slot." + i, m.slots[i]);
        aiTerrainMgr.SetLayoutInt(m.key + ".schema", 3);
        aiTerrainMgr.SetLayoutInt(m.key + ".kind", m.kind);
        aiTerrainMgr.SetLayoutInt(m.key + ".supportCount", int(m.support.length()));
        for (uint i = 0; i < m.support.length(); ++i) aiTerrainMgr.SetLayoutInt(m.key + ".support." + i, m.support[i]);
        IndexSupport();
    }
    void Init()
    {
        modules.resize(0); retryAfter[0] = 0; retryAfter[1] = 0; planFrame = -100000; slotAskedUntil.deleteAll();
        ResetFallback();
        const int count = aiTerrainMgr.GetLayoutInt(Prefix() + "count", 0);
        for (int i = 0; i < count; ++i) {
            Module m;
            m.key = Prefix() + i;
            m.zone = aiTerrainMgr.GetLayoutInt(m.key + ".zone", 0);
            m.facing = aiTerrainMgr.GetLayoutInt(m.key + ".facing", AirLayout::facing);
            m.started = aiTerrainMgr.GetLayoutInt(m.key + ".started", 0) != 0;
            const int side = aiTerrainMgr.GetLayoutInt(m.key + ".side", 0);
            m.side = side == 1 ? "cortex" : side == 2 ? "legion" : "armada";
            m.kind = aiTerrainMgr.GetLayoutInt(m.key + ".kind", KindAfus) == KindFusion ? KindFusion : KindAfus;
            const int n = aiTerrainMgr.GetLayoutInt(m.key + ".count", 0);
            for (int s = 0; s < AiMin(n, 9); ++s) m.slots.insertLast(aiTerrainMgr.GetLayoutInt(m.key + ".slot." + s, -1));
            const int support = aiTerrainMgr.GetLayoutInt(m.key + ".supportCount", 0);
            for (int s = 0; s < AiMin(support, 20); ++s) m.support.insertLast(aiTerrainMgr.GetLayoutInt(m.key + ".support." + s, -1));
            modules.insertLast(m);
        }
        IndexSupport();
        InitBlocks();
    }
    bool NearReactor(const AIFloat3 &in pos, float separation)
    {
        for (uint i = 0; i < blocks.length(); ++i)
            if (MapHelpers::SqDist(pos, blocks[i].centre) < separation * separation) return true;
        for (uint i = 0; i < modules.length(); ++i) {
            Module@ m = modules[i];
            if (m.slots.length() > 0 && aiTerrainMgr.GetReservationState(m.slots[0]) >= 0
                && MapHelpers::SqDist(pos, aiTerrainMgr.GetReservationPos(m.slots[0])) < separation * separation) return true;
        }
        return false;
    }
    void ReleaseUnused(Module@ m)
    {
        for (uint i = 0; i < m.slots.length(); ++i) aiTerrainMgr.ReleasePersistentBuilding(m.slots[i]);
        for (uint i = 0; i < m.support.length(); ++i) aiTerrainMgr.ReleasePersistentBuilding(m.support[i]);
        if (m.zone > 0) aiTerrainMgr.ReleaseZone(m.zone);
        m.slots.resize(0); m.support.resize(0); m.zone = 0; Save(m);
    }
    // Reserve a whole support bank or nothing. The first candidate fits between
    // reactor and converters before the module envelope is claimed. Alternatives
    // allow safe supplementary banks for old occupied modules, without moving them.
    void ReserveSupport(Module@ m) {
        if (m is null || m.slots.length() == 0 || m.support.length() > 0 || ai.frame < m.supportRetry) return;
        m.supportRetry = ai.frame + 30 * SECOND;
        CCircuitDef@ nano = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(m.side));
        CCircuitDef@ reactor = ReactorDef(m.side, m.kind);
        if (nano is null || reactor is null) return;
        const int count = SupportSlots(m.kind);
        if (count == 0) return;
        // GetFootprint is in half-cells; adjacent centers need a full footprint.
        const float step = float(AiMax(nano.GetFootprintX(), nano.GetFootprintZ())) * SQUARE_SIZE * 2.0f;
        const AIFloat3 origin = aiTerrainMgr.GetReservationPos(m.slots[0]);
        const float first = float(reactor.GetFootprintZ()) * SQUARE_SIZE + step * .5f + 16;
        for (int candidate = 0; candidate < 5; ++candidate) {
            array<int> pins;
            const int f = candidate == 0 ? m.facing : (m.facing + candidate - 1) % 4;
            const float offset = candidate == 0 ? first : first + step;
            for (int i = 0; i < count; ++i) {
                const AIFloat3 p = AirLayout::Offset(origin, f, (float(i % 6) - 2.5f) * step,
                    offset + float(i / 6) * step);
                if (!AirHome::EconomySite(p) || !ProductionMath::WithinReach(MapHelpers::SqDist(p, origin), nano.GetBuildDistance())
                    || !aiTerrainMgr.CanReserveBuilding(nano, p, f)) break;
                const int pin = aiTerrainMgr.ReservePersistentBuilding(nano, p, f);
                if (pin < 0) break;
                pins.insertLast(pin);
            }
            if (int(pins.length()) == count) {
                m.support = pins;
                if (m.key.length() > 0) Save(m);
                return;
            }
            for (uint i = 0; i < pins.length(); ++i) aiTerrainMgr.ReleasePersistentBuilding(pins[i]);
        }
    }
    Module@ Reserve(const string &in side, Module@ reuse = null, int kind = 0)
    {
        if (kind != KindFusion) kind = KindAfus;
        if (!AirLayout::enabled || ai.frame < retryAfter[kind]) return null;
        CCircuitDef@ reactor = ReactorDef(side, kind);
        CCircuitDef@ converter = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(side));
        const int converters = ConverterSlots(kind);
        if (reactor is null || (converter is null && converters > 0)) return null;
        const int f = AirLayout::facing;
        const float rw = float(reactor.GetFootprintX()) * SQUARE_SIZE;
        const float rd = float(reactor.GetFootprintZ()) * SQUARE_SIZE;
        const float cw = converter is null ? 0.0f : float(converter.GetFootprintX()) * SQUARE_SIZE;
        const float cd = converter is null ? 0.0f : float(converter.GetFootprintZ()) * SQUARE_SIZE;
        const float pitch = 2.0f * cw; // advanced converters touch footprint edges
        CCircuitDef@ nano = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(side));
        const float nanoSize = nano is null ? 0.0f : float(AiMax(nano.GetFootprintX(), nano.GetFootprintZ())) * SQUARE_SIZE * 2.0f;
        const int supportRows = (SupportSlots(kind) + 5) / 6;
        const float across = AiMax(converters == 0 ? rw : AiMax(rw, 1.5f * pitch + cw),
            3.0f * nanoSize) + 16.0f;
        const float bankZ = rd + AiMax(Global::RoleSettings::Air::EcoConverterClearance,
            float(supportRows) * nanoSize + 32.0f) + cd;
        const float front = converters == 0 ? rd + float(supportRows) * nanoSize + 32.0f : bankZ + 3.0f * cd;
        const float along = (front + rd) * 0.5f + 16.0f;
        const float shift = (front - rd) * 0.5f;
        // Fine candidate spacing can move an unused module around one blocker
        // without requiring another whole module-width of free land.
        const float step = 128.0f;
        const AIFloat3 anchor = AirLayout::Offset(Global::Map::StartPos, f, 0.0f, -900.0f);
        const int rings = 1 + int((Global::RoleSettings::Air::HomeEconomyRadius + 900.0f) / step);
        for (int ring = 0; ring <= rings; ++ring) {
            const int width = 2 * ring + 1;
            for (int cell = 0; cell < width * width; ++cell) {
                const int x = cell % width - ring, z = cell / width - ring;
                if (ring > 0 && x > -ring && x < ring && z > -ring && z < ring) continue;
                AIFloat3 at = AirLayout::Offset(anchor, f, float(x) * step, float(z) * step);
                if (!AirLayout::Inside(at, AiMax(across, front)) || !AirHome::EconomySite(at)
                    || NearReactor(at, Global::RoleSettings::Air::EcoReactorSpacing)) continue;
                bool near = AirLayout::bays.length() == 0 && MapHelpers::SqDist(at, Global::Map::StartPos)
                    < Global::RoleSettings::Air::EcoFactorySeparation * Global::RoleSettings::Air::EcoFactorySeparation;
                for (uint b = 0; b < AirLayout::bays.length(); ++b) {
                    AirLayout::Bay@ bay = AirLayout::bays[b];
                    if (bay.slot >= 0 && MapHelpers::SqDist(at, bay.centre)
                        < Global::RoleSettings::Air::EcoFactorySeparation * Global::RoleSettings::Air::EcoFactorySeparation) near = true;
                }
                if (near || !aiTerrainMgr.CanReserveBuilding(reactor, at, f)) continue;
                const AIFloat3 zone = AirLayout::Offset(at, f, 0.0f, shift);
                bool home = true;
                for (int corner = 0; corner < 4; ++corner)
                    if (!AirHome::EconomySite(AirLayout::Offset(zone, f, corner % 2 == 0 ? -across : across,
                        corner < 2 ? -along : along))) home = false;
                if (!home || !aiTerrainMgr.CanReserveArea(zone, f, across, along)) continue;
                array<int> slots;
                const int first = aiTerrainMgr.ReservePersistentBuilding(reactor, at, f);
                if (first < 0) continue;
                slots.insertLast(first);
                at = aiTerrainMgr.GetReservationPos(first);
                for (int s = 0; s < converters; ++s) {
                    const AIFloat3 p = AirLayout::Offset(at, f, (float(s % 4) - 1.5f) * pitch,
                        bankZ + float(s / 4) * (2.0f * cd));
                    const int id = aiTerrainMgr.ReservePersistentBuilding(converter, p, f);
                    if (id < 0) break;
                    slots.insertLast(id);
                }
                if (slots.length() != uint(1 + converters) || (converters>0
                    && !LayoutHelpers::CheckGrid(slots,1,4,f,pitch,2.0f*cd))) {
                    for (uint s = 0; s < slots.length(); ++s) aiTerrainMgr.ReleasePersistentBuilding(slots[s]);
                    continue;
                }
                Module@ m = reuse is null ? Module() : reuse;
                m.side = side; m.facing = f; m.slots = slots; m.supportRetry = 0; m.kind = kind;
                ReserveSupport(m);
                const int envelope = aiTerrainMgr.ReserveZone(AirLayout::Offset(at, f, 0.0f, shift), f, across, along, false);
                if (envelope <= 0) {
                    for (uint s = 0; s < slots.length(); ++s) aiTerrainMgr.ReleasePersistentBuilding(slots[s]);
                    for (uint s = 0; s < m.support.length(); ++s) aiTerrainMgr.ReleasePersistentBuilding(m.support[s]);
                    m.support.resize(0); m.slots.resize(0);
                    continue;
                }
                if (reuse is null) m.key = Prefix() + modules.length();
                m.side = side; m.facing = f; m.slots = slots;
                m.zone = envelope;
                if (reuse is null) modules.insertLast(m);
                Save(m);
                GenericHelpers::LogUtil("[AIR][EcoLayout] reserved " + m.key + " reactor=" + int(at.x) + "," + int(at.z)
                    + " converters=" + converters + " support=" + m.support.length() + " zone=" + m.zone
                    + " kind=" + KindName(kind), 1);
                return m;
            }
        }
        retryAfter[kind] = ai.frame + 10 * SECOND;
        return null;
    }
    Module@ Activate(Module@ m)
    {
        if (m.started) return m;
        if (m.slots.length() == 0) return Reserve(m.side, m, m.kind);
        array<int> pins = m.slots;
        for (uint i = 0; i < m.support.length(); ++i) pins.insertLast(m.support[i]);
        const int state = LayoutHelpers::ActivationState(pins);
        if (state == 2) { m.started = true; Save(m); return m; }
        if (state == 0) return m;
        GenericHelpers::LogUtil("[AIR][EcoLayout] relocate blocked unused " + m.key, 1);
        ReleaseUnused(m); retryAfter[m.kind] = 0;
        return Reserve(m.side, m, m.kind);
    }
    void PlanAhead()
    {
        if (!AirLayout::enabled || ai.frame - planFrame < SECOND) return;
        if (MetalEconomy::Active() && AirLayout::bays.length() == 0) return;
        planFrame = ai.frame;
        if (Blocks()) { PlanBlocks(); AuditBlockReactors(); return; }
        // Counts are kept per kind so fusion modules never satisfy (or starve)
        // the AFUS plan. O(modules) per second; modules stay in single digits.
        array<int> active = {0, 0}, planned = {0, 0};
        Module@ retryA = null;
        Module@ retryF = null;
        for (uint i = 0; i < modules.length(); ++i) {
            Module@ m = modules[i];
            if (m.started && m.support.length() == 0) ReserveSupport(m);
            if (!m.started && LayoutHelpers::ActivationState(m.slots) == 2) { m.started = true; Save(m); }
            if (m.started) ++active[m.kind];
            if (m.slots.length() > 0) ++planned[m.kind];
            else if (!m.started && m.kind == KindFusion && retryF is null) @retryF = m;
            else if (!m.started && m.kind == KindAfus && retryA is null) @retryA = m;
        }
        if (planned[KindAfus] < AirMath::PlannedBays(active[KindAfus], AiMax(2, Global::RoleSettings::Air::PlannedEcoModules)))
            Reserve(Global::AISettings::Side, retryA, KindAfus);
        // Fusion modules only in the fusion era: no early land use before the
        // first reactor matters (D-292).
        if ((AirEconomy::PreparingFusion() || AirEconomy::HasReactor())
            && planned[KindFusion] < AirMath::PlannedBays(active[KindFusion], AiMax(1, Global::RoleSettings::Air::PlannedFusionModules)))
            Reserve(Global::AISettings::Side, retryF, KindFusion);
        AuditReactors();
    }
    bool Managed(const CCircuitDef@ d)
    {
        const string side = UnitHelpers::GetSideForUnitName(d.GetName());
        return d.GetName() == UnitHelpers::GetAdvFusionNameForSide(side)
            || d.GetName() == UnitHelpers::GetAdvEnergyConverterNameForSide(side)
            || d.GetName() == UnitHelpers::GetFusionNameForSide(side); // D-292: ordinary fusion is a module kind
    }
    // D-292 fallback: a fusion never stalls (D-148 first-fusion target) when the
    // home disc has no module site. Only after module placement has failed
    // continuously for FusionModuleFallbackSeconds does AirLayout run its old
    // ring search; each such order is recorded so INV-203 can tell it apart
    // from an unmanaged placement. An attempt gap over 10 s restarts the window.
    int fusionFailSince = -1, fusionLastAttempt = -1;
    array<IUnitTask@> fallbackTasks;
    void ResetFallback() { fusionFailSince = -1; fusionLastAttempt = -1; fallbackTasks.resize(0); }
    bool FusionFallbackDue(const CCircuitDef@ d)
    {
        if (!IsFusion(d)) return false;
        if (!AirLayout::enabled) return true; // no modules exist without the layout: old placement, no delay
        if (fusionFailSince < 0 || ai.frame - fusionLastAttempt > 10 * SECOND) fusionFailSince = ai.frame;
        fusionLastAttempt = ai.frame;
        return ai.frame - fusionFailSince >= Global::RoleSettings::Air::FusionModuleFallbackSeconds * SECOND;
    }
    void FallbackPlaced(IUnitTask@ t, const CCircuitDef@ d)
    {
        if (t is null) return;
        fallbackTasks.insertLast(t);
        GenericHelpers::LogUtil("[AIR][EcoLayout] fusion fallback field site: no module fits def=" + d.GetName()
            + " waited=" + ((ai.frame - fusionFailSince) / SECOND) + "s", 1);
        fusionFailSince = -1;
    }
    // INV-203, once a second from PlanAhead: every unstarted AIR fusion/AFUS
    // order is pinned to slot 0 of a module of its own kind, or is a recorded
    // fallback. O(projects * modules); both stay small (tens x single digits).
    void AuditReactors()
    {
        for (int i = int(fallbackTasks.length()) - 1; i >= 0; --i)
            if (fallbackTasks[i] is null || fallbackTasks[i].IsDead()) fallbackTasks.removeAt(i);
        for (uint i = 0; i < AirBuild::projects.length(); ++i) {
            IBuilderTask@ t = cast<IBuilderTask>(AirBuild::projects[i]);
            if (t is null || t.IsDead() || t.target !is null || t.buildDef is null
                || t.GetBuildType() != int(Task::BuildType::ENERGY) || !AirBuild::IsReactor(t.buildDef)) continue;
            if (fallbackTasks.findByRef(AirBuild::projects[i]) >= 0) continue;
            const int kind = IsFusion(t.buildDef) ? KindFusion : KindAfus;
            // A pin is served on the order's first assignment (IBuilderTask
            // keeps pinnedReservation apart from reservationId until then), so
            // an order enqueued since the last audit still reads -1. Match it
            // by its build position, as INV-078 does for wind pins; a genuine
            // field order is at no module's reactor position.
            const int slot = AiTaskReservationId(AirBuild::projects[i]);
            const AIFloat3 at = t.GetBuildPos();
            bool pinned = false;
            for (uint m = 0; m < modules.length() && !pinned; ++m) {
                if (modules[m].kind != kind || modules[m].slots.length() == 0) continue;
                const int reactor = modules[m].slots[0];
                pinned = reactor == slot || (slot < 0 && aiTerrainMgr.GetReservationState(reactor) >= 0
                    && MapHelpers::SqDist(at, aiTerrainMgr.GetReservationPos(reactor)) < 1.0f);
            }
            if (!pinned) Invariants::Violation("INV-203", t.buildDef.GetName() + " slot " + slot,
                "AIR reactor order is not pinned to a " + KindName(kind) + " module reactor slot");
        }
    }
    IUnitTask@ Place(CCircuitUnit@ u, CCircuitDef@ d, Task::BuildType type, Task::Priority priority)
    {
        const string side = UnitHelpers::GetSideForUnitName(d.GetName());
        const bool fusion = d.GetName() == UnitHelpers::GetFusionNameForSide(side);
        const bool reactor = fusion || d.GetName() == UnitHelpers::GetAdvFusionNameForSide(side);
        if (Blocks()) return PlaceBlocks(u, d, type, priority);
        const int kind = fusion ? KindFusion : KindAfus; // advanced converters live in AFUS modules
        // One extra module is allowed when all existing slots of this kind are occupied.
        const uint count = modules.length();
        for (uint i = 0; i <= count; ++i) {
            Module@ m = i == count ? Reserve(side, null, kind) : modules[i];
            if (m is null || m.side != side || m.kind != kind) continue;
            @m = Activate(m);
            if (m is null) continue;
            const uint limit = reactor && m.slots.length() > 0 ? 1 : m.slots.length();
            for (uint s = reactor ? 0 : 1; s < limit; ++s) {
                const int slot = m.slots[s];
                if (aiTerrainMgr.GetReservationState(slot) != 0 || !aiTerrainMgr.IsReservationBuildable(slot)) continue;
                const float slotRetry = Global::RoleSettings::Air::EcoSlotRetrySeconds;
                int askedUntil = 0;
                if (slotRetry > 0.0f && slotAskedUntil.get("" + slot, askedUntil) && ai.frame < askedUntil) continue;
                if (!aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(slot), u.circuitDef.GetBuildDistance())) continue;
                IUnitTask@ task = AirLayout::Pinned(type, priority, d, slot);
                if (task is null) continue;
                if (slotRetry > 0.0f) slotAskedUntil.set("" + slot, ai.frame + int(slotRetry * SECOND));
                m.started = true; Save(m);
                if (m.zone <= 0 || m.slots.length() != uint(1 + ConverterSlots(m.kind)))
                    Invariants::Violation("INV-107", m.key, "AIR economy module order lacks its complete reserved module");
                if (fusion) fusionFailSince = -1;
                GenericHelpers::LogUtil("[AIR][EcoLayout] place " + d.GetName() + " in " + m.key + " slot=" + slot
                    + " kind=" + KindName(m.kind), 1);
                return task;
            }
        }
        return null;
    }
    // thinHome (AirThinHome): a reactor under construction gets its support bank at
    // once, without the workforce-shortage and funding tests; the nano's cost must be
    // banked. Moonshine 2026-11-13: both fusions finished with 0 nanos in reach.
    IUnitTask@ Nano(CCircuitUnit@ u, CCircuitDef@ nano, bool thinHome = false) {
        if (Blocks()) return NanoBlocks(u, nano, thinHome);
        for (uint i = 0; i < modules.length(); ++i) {
            Module@ m = modules[i];
            if (m.slots.length() == 0) continue;
            CCircuitUnit@ reactor = aiTerrainMgr.GetReservationUnit(m.slots[0]);
            // Reserved future districts are not a reason to build unused power.
            if (reactor is null || reactor.GetBuildProgress() >= 1.0f) continue;
            if (thinHome) {
                if (aiEconomyMgr.metal.current < nano.costM) continue;
            } else {
                if (AirWorkforce::shortage <= 0 || !AirWorkforce::Useful(reactor, u)) continue;
                const CCircuitDef@ job = reactor.circuitDef;
                if (job.GetBuildTime() <= 0 || !AirWorkforce::Fund(nano, u.circuitDef.GetBuildSpeed(),
                    nano.GetBuildSpeed() * job.costM / job.GetBuildTime(), nano.GetBuildSpeed() * job.costE / job.GetBuildTime())) continue;
            }
            ReserveSupport(m);
            for (uint s = 0; s < m.support.length(); ++s) {
                const int pin = m.support[s];
                if (aiTerrainMgr.GetReservationState(pin) != 0 || !aiTerrainMgr.IsReservationBuildable(pin)) continue;
                const AIFloat3 pos = aiTerrainMgr.GetReservationPos(pin);
                if (!aiTerrainMgr.CanReachAt(u, pos, u.circuitDef.GetBuildDistance())) continue;
                IUnitTask@ task = AirLayout::Pinned(Task::BuildType::NANO, Task::Priority::HIGH, nano, pin);
                if (task !is null) return task;
            }
        }
        return null;
    }
    void Leave() { modules.resize(0); supportPositions.deleteAll(); slotAskedUntil.deleteAll(); retryAfter[0] = 0; retryAfter[1] = 0; planFrame = -100000; ResetFallback(); LeaveBlocks(); }

    // ------------------------------------------------------------------------
    // Owner 2026-11-24 (Air::EcoBlocks): TECH-style economy blocks for AIR.
    // A block = one reserved zone in the home disc, a construction-turret block
    // (EcoBlockTurretColumns x EcoBlockTurretRows) laid in its middle as one
    // native group, and an advanced-fusion footprint held next to the turrets.
    // Fusions, advanced fusions and advanced converters are packed flush
    // against the turrets (PackNearGroup ranks cells by turret distance, standing
    // or framed turrets first, as TECH packs around its turret rows). When no
    // block has room a new one is reserved, nearest home first.
    // Cost: Place is O(blocks) PackNearGroup asks (native cached per frame);
    // PlanAhead once per 5 s asks CanPackNearGroup on the newest block only;
    // Nano is O(blocks x turret slots), slots <= 8, blocks <= EcoBlockMax.
    // Ownership: zone/group/afus ids live in the native layout and in named
    // layout ints ("air.block.<i>.*"); work ids are this AI's own pinned orders.
    // ------------------------------------------------------------------------
    bool Blocks() { return Global::RoleSettings::Air::EcoBlocks; }
    class Block {
        string key;
        int zone = 0;
        int group = 0;
        int facing = 0;
        int afusSlot = -1;
        AIFloat3 centre;
        array<int> extra;  // EcoBlockWindMode 3: later zones over the same rectangle as its T1 energy is reclaimed
        bool site = false; // reserved over the reclaimed T1 energy field
        array<int> work;   // reservations this AI ordered here (economy), pruned as they finish
        // Owner 2026-11-30 (half pad): a native economy spine. group is its support
        // (turret) group; reactor and converter bays are their own native groups.
        bool spine = false;
        int reactorGroup = 0;
        int convGroup = 0;
        array<int> fusionSlots; // reactor bays exchanged for the pad's first fusions
    }
    array<Block@> blocks;
    dictionary blockPositions;   // turret slot position key -> block index
    dictionary blockNoRoom;      // block key + def name -> frame a new pack may be asked
    int blockRetry = 0;
    int blockPlanFrame = -100000;
    string BlockPrefix() { return aiEconomyMgr.IsMetalMap() ? "air.fieldBlock." : "air.block."; }
    CCircuitDef@ BlockNano() { return ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Global::AISettings::Side)); }
    void LeaveBlocks() { blocks.resize(0); blockPositions.deleteAll(); blockNoRoom.deleteAll(); blockRetry = 0; blockPlanFrame = -100000; padRetry = 0; padGivenUp = false;
        padOrderTasks.resize(0); padOrderBays.resize(0); padBayFails.deleteAll(); padBaySkip.deleteAll(); LeaveTransit(); }
    void BlockSlots(Block@ b, array<int>& out ids)
    {
        ids.resize(0);
        CCircuitDef@ nano = BlockNano();
        if (b is null || nano is null || b.zone <= 0 || b.group <= 0) return;
        // A group scope covers every zone the band was laid in (native keys it by group).
        array<int> scoped;
        aiTerrainMgr.GetScopedReservationIds(b.zone, b.group, nano, scoped);
        for (uint i = 0; i < scoped.length(); ++i) if (aiTerrainMgr.GetReservationState(scoped[i]) >= 0) ids.insertLast(scoped[i]);
    }
    void IndexBlocks()
    {
        blockPositions.deleteAll();
        array<int> ids;
        for (uint i = 0; i < blocks.length(); ++i) {
            BlockSlots(blocks[i], ids);
            for (uint s = 0; s < ids.length(); ++s) blockPositions.set(PositionKey(aiTerrainMgr.GetReservationPos(ids[s])), int(i));
        }
    }
    void SaveBlock(Block@ b)
    {
        aiTerrainMgr.SetLayoutInt(BlockPrefix() + "count", int(blocks.length()));
        aiTerrainMgr.SetLayoutInt(b.key + ".zone", b.zone);
        aiTerrainMgr.SetLayoutInt(b.key + ".group", b.group);
        aiTerrainMgr.SetLayoutInt(b.key + ".facing", b.facing);
        aiTerrainMgr.SetLayoutInt(b.key + ".afus", b.afusSlot);
        aiTerrainMgr.SetLayoutInt(b.key + ".x", int(b.centre.x));
        aiTerrainMgr.SetLayoutInt(b.key + ".z", int(b.centre.z));
        aiTerrainMgr.SetLayoutInt(b.key + ".site", b.site ? 1 : 0);
        aiTerrainMgr.SetLayoutInt(b.key + ".extraCount", int(b.extra.length()));
        for (uint i = 0; i < b.extra.length(); ++i) aiTerrainMgr.SetLayoutInt(b.key + ".extra." + i, b.extra[i]);
        aiTerrainMgr.SetLayoutInt(b.key + ".spine", b.spine ? 1 : 0);
        aiTerrainMgr.SetLayoutInt(b.key + ".reactorGroup", b.reactorGroup);
        aiTerrainMgr.SetLayoutInt(b.key + ".convGroup", b.convGroup);
        aiTerrainMgr.SetLayoutInt(b.key + ".fusionCount", int(b.fusionSlots.length()));
        for (uint i = 0; i < b.fusionSlots.length(); ++i) aiTerrainMgr.SetLayoutInt(b.key + ".fusion." + i, b.fusionSlots[i]);
    }
    void InitBlocks()
    {
        LeaveBlocks();
        const int count = aiTerrainMgr.GetLayoutInt(BlockPrefix() + "count", 0);
        for (int i = 0; i < count; ++i) {
            Block b;
            b.key = BlockPrefix() + i;
            b.zone = aiTerrainMgr.GetLayoutInt(b.key + ".zone", 0);
            b.group = aiTerrainMgr.GetLayoutInt(b.key + ".group", 0);
            b.facing = aiTerrainMgr.GetLayoutInt(b.key + ".facing", AirLayout::facing);
            b.afusSlot = aiTerrainMgr.GetLayoutInt(b.key + ".afus", -1);
            b.centre = AIFloat3(float(aiTerrainMgr.GetLayoutInt(b.key + ".x", -1)), 0.0f, float(aiTerrainMgr.GetLayoutInt(b.key + ".z", -1)));
            b.site = aiTerrainMgr.GetLayoutInt(b.key + ".site", 0) != 0;
            const int extras = AiMin(16, aiTerrainMgr.GetLayoutInt(b.key + ".extraCount", 0));
            for (int e = 0; e < extras; ++e) b.extra.insertLast(aiTerrainMgr.GetLayoutInt(b.key + ".extra." + e, 0));
            b.spine = aiTerrainMgr.GetLayoutInt(b.key + ".spine", 0) != 0;
            b.reactorGroup = aiTerrainMgr.GetLayoutInt(b.key + ".reactorGroup", 0);
            b.convGroup = aiTerrainMgr.GetLayoutInt(b.key + ".convGroup", 0);
            const int fusions = AiMin(4, aiTerrainMgr.GetLayoutInt(b.key + ".fusionCount", 0));
            for (int e = 0; e < fusions; ++e) b.fusionSlots.insertLast(aiTerrainMgr.GetLayoutInt(b.key + ".fusion." + e, -1));
            blocks.insertLast(b);
        }
        IndexBlocks();
    }
    int BlockOf(const AIFloat3 &in pos)
    {
        int b = -1;
        if (!blockPositions.get(PositionKey(pos), b) || b < 0 || b >= int(blocks.length())) return -1;
        return b;
    }
    // ------------------------------------------------------------------------
    // Owner 2026-11-30 (half pad, Air::EcoPadSpine): the first block is a half-length
    // copy of TECH's economy spine, planned by the same native transaction TECH uses
    // (PlanEconomySpine): turret support column, reactor bays and advanced converter
    // bays as three native groups in one zone. Allied ground (TECH's own spine, its
    // campus) is never overlapped: the native plan refuses any rectangle an ally holds
    // and any plan within EcoPadSpineNeighbourClearance of an ally's start, and TECH
    // starts are passed as expansion preferences so the pad grows away from them.
    // The EcoPadFusions reactor bays nearest the turrets are exchanged for fusion
    // footprints (TECH ReserveSpineFusion). Later blocks (the reclaimed wind site)
    // take over only once the pad has no free bay.
    // Cost: PlanPad is startup only: at most 5 native plans of <= EcoPadSpineCandidates
    // memoised templates, retried every 15 s until EcoPadSpineGiveUpSeconds. A pad
    // order reads its bay group once (<= ~100 ids, one reach test per tried bay).
    // ------------------------------------------------------------------------
    const string PAD = "air.halfpad";
    int padRetry = 0;
    bool padGivenUp = false;
    bool PadEnabled() { return Global::RoleSettings::Air::EcoPadSpine && Blocks() && !aiEconomyMgr.IsMetalMap(); }
    Block@ Pad() { return blocks.length() > 0 && blocks[0] !is null && blocks[0].spine ? blocks[0] : null; }
    bool PadActive() { return Pad() !is null; }
    // Allied TECH starts (map roles before the roster broadcast, announced roles after).
    // Startup-only value snapshot, at most 16 entries.
    array<AIFloat3> TechStarts()
    {
        array<AIFloat3> result;
        if (Global::RoleSettings::Air::EcoPadSpineTechRadius <= 0.0f) return result;
        StartSpot@[]@ spots = Global::Map::Config.StartSpots;
        array<Team::Roster::Entry@>@ roster = Team::Roster::All();
        for (int i = 0; i < aiSetupMgr.GetScriptStartCount() && result.length() < 16; ++i) {
            if (aiSetupMgr.IsScriptStartEnemy(i)) continue;
            const AIFloat3 pos = aiSetupMgr.GetScriptStart(i);
            if (MapHelpers::SqDist(pos, Global::Map::StartPos) < 64.0f * 64.0f) continue;
            bool tech = false;
            float nearest = 256.0f * 256.0f;
            if (spots !is null) for (uint j = 0; j < spots.length(); ++j) {
                if (spots[j] is null) continue;
                const float distance = MapHelpers::SqDist(pos, spots[j].pos);
                if (distance < nearest) { nearest = distance; tech = spots[j].aiRole == AiRole::TECH; }
            }
            nearest = 256.0f * 256.0f;
            if (roster !is null) for (uint j = 0; j < roster.length(); ++j) {
                if (roster[j] is null) continue;
                const float distance = MapHelpers::SqDist(pos, roster[j].startPos);
                if (distance < nearest) { nearest = distance; tech = roster[j].role == AiRole::TECH; }
            }
            if (tech) result.insertLast(pos);
        }
        return result;
    }
    // Owner 2026-12-02 (Glitters P10 live): the old origin list (behind the start, the start,
    // the flanks, deeper) took the first plan the native accepted, a strip at 3436,9563 under
    // high cliffs: few sites, turrets on a different level from the reactors and little ground
    // for mobile builders, while open flat ground lay at 2908,9108. PadSiteScore rates one
    // rectangle the size of a 12-row half pad: flat share x buildable share (free of
    // structures and reservations) x relief (height range over a 5x5 grid) x distance and
    // forward penalties. Cost: startup only; <= (2R/step)^2 origins (~300 at R=1400, step 160),
    // each one FlatFraction (16-elmo grid), one BuildableFraction (32-elmo grid) and 25
    // elevation reads; then at most EcoPadSiteTries native plans. Retried every 15 s until
    // the pad exists (PlanPad), so the survey runs a handful of times at most.
    float PadRelief(const AIFloat3 &in c, int f, float ha, float hl)
    {
        float lo = 1.0e9f, hi = -1.0e9f;
        for (int i = 0; i < 25; ++i) {
            const AIFloat3 p = AirLayout::Offset(c, f, (float(i % 5) - 2.0f) * ha * 0.5f, (float(i / 5) - 2.0f) * hl * 0.5f);
            if (!AirLayout::Inside(p, 0.0f)) continue;
            const float h = aiTerrainMgr.GetOriginalElevation(p);
            lo = AiMin(lo, h); hi = AiMax(hi, h);
        }
        return hi >= lo ? hi - lo : 0.0f;
    }
    float PadSiteScore(CCircuitDef@ nano, const AIFloat3 &in c, int f, float &out flat, float &out build, float &out relief)
    {
        const float ha = Global::RoleSettings::Air::EcoPadSiteHalfAcross, hl = Global::RoleSettings::Air::EcoPadSiteHalfAlong;
        // Played (Glitters v1): TECH's 0.02 box slope left no origin above the floor, so the
        // old origin list ran. The engine's own build test (BuildableFraction) carries the
        // weight; flatness only shades it.
        flat = aiTerrainMgr.FlatFraction(c, f, ha, hl, Global::RoleSettings::Air::EcoPadSiteMaxSlope);
        build = aiTerrainMgr.BuildableFraction(nano, c, ha, hl, f);
        relief = PadRelief(c, f, ha, hl);
        const float span = AiMax(1.0f, Global::RoleSettings::Air::EcoPadSiteReliefSpan);
        const float reliefFactor = AiMax(0.05f, AiMin(1.0f, 1.0f - AiMax(0.0f, relief - Global::RoleSettings::Air::EcoPadSiteReliefFree) / span));
        const AIFloat3 start = Global::Map::StartPos;
        const float radius = AiMax(1.0f, Global::RoleSettings::Air::EcoPadSiteRadius);
        const float d = sqrt(MapHelpers::SqDist(c, start));
        // forward = toward the enemy along the AIR layout facing (Offset's "along" axis)
        const AIFloat3 ahead = AirLayout::Offset(start, f, 0.0f, 100.0f);
        const float fx = (ahead.x - start.x) * 0.01f, fz = (ahead.z - start.z) * 0.01f;
        const float forward = AiMax(0.0f, (c.x - start.x) * fx + (c.z - start.z) * fz);
        const float place = AiMax(0.05f, 1.0f - Global::RoleSettings::Air::EcoPadSiteDistanceWeight * AiMin(1.0f, d / radius)
            - Global::RoleSettings::Air::EcoPadSiteForwardWeight * AiMin(1.0f, forward / radius));
        return build * (0.5f + 0.5f * flat) * reliefFactor * place;
    }
    void ReleasePadPlan()
    {
        aiTerrainMgr.ReleaseGroup(aiTerrainMgr.GetLayoutInt(PAD + ".support", 0));
        aiTerrainMgr.ReleaseGroup(aiTerrainMgr.GetLayoutInt(PAD + ".reactor", 0));
        aiTerrainMgr.ReleaseGroup(aiTerrainMgr.GetLayoutInt(PAD + ".converter", 0));
        const int zone = aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0);
        if (zone > 0) aiTerrainMgr.ReleaseZone(zone);
        // v13: one zone per site when allied plans touched the bounds
        for (int i = 0; i < aiTerrainMgr.GetLayoutInt(PAD + ".sites", 0); ++i) {
            const int z = aiTerrainMgr.GetLayoutInt(PAD + ".sz" + i, 0);
            if (z > 0 && z != zone) aiTerrainMgr.ReleaseZone(z);
            aiTerrainMgr.SetLayoutInt(PAD + ".sz" + i, 0);
        }
        aiTerrainMgr.SetLayoutInt(PAD + ".sites", 0);
        aiTerrainMgr.SetLayoutInt(PAD + ".zone", 0);
    }
    bool PadV13() { return Global::RoleSettings::Air::EcoPadV13; }
    // One native plan at a scored origin: the v13 partial-fit pad, or the v12 half spine.
    bool PlanAt(const AIFloat3 &in c, CCircuitDef@ nano, CCircuitDef@ afus, CCircuitDef@ conv, const array<AIFloat3> &in prefs, float radius)
    {
        if (PadV13())
            return aiTerrainMgr.PlanAirEcoPad(PAD, nano, afus, conv, c, AirLayout::facing,
                Global::RoleSettings::Air::EcoPadV13MinRows, Global::RoleSettings::Air::EcoPadV13MaxRows,
                Global::RoleSettings::Air::EcoPadV13Reactors, Global::RoleSettings::Air::EcoPadV13Converters,
                Global::RoleSettings::Air::EcoPadV13Candidates, Global::RoleSettings::Air::EcoPadV13SearchRadius,
                Global::RoleSettings::Air::EcoPadSpineNeighbourClearance, Global::RoleSettings::Air::EcoPadV13ClearCost,
                AiMax(Global::RoleSettings::Air::EcoPadV13ReactorLead, Global::RoleSettings::Air::EcoPadFusions),
                Global::RoleSettings::Air::EcoPadV13ConverterLead);
        return aiTerrainMgr.PlanEconomySpine(PAD, nano, afus, conv, c, AirLayout::facing,
            Global::RoleSettings::Air::EcoPadSpineRows, Global::RoleSettings::Air::EcoPadSpineServiceDepth,
            Global::RoleSettings::Air::EcoPadSpineCandidates, radius,
            Global::RoleSettings::Air::EcoPadSpineNeighbourClearance,
            Global::RoleSettings::Air::EcoPadSpineReactors, prefs,
            prefs.length() > 0 ? Global::RoleSettings::Air::EcoPadSpineTechRadius : 0.0f);
    }
    bool PlanPadSearch(CCircuitDef@ nano, CCircuitDef@ afus, CCircuitDef@ conv, const array<AIFloat3> &in prefs)
    {
        const int f = AirLayout::facing;
        const AIFloat3 start = Global::Map::StartPos;
        const float step = AiMax(64.0f, Global::RoleSettings::Air::EcoPadSiteStep);
        const float radius = Global::RoleSettings::Air::EcoPadSiteRadius;
        const float margin = AiMax(Global::RoleSettings::Air::EcoPadSiteHalfAcross, Global::RoleSettings::Air::EcoPadSiteHalfAlong);
        const int n = int(radius / step);
        array<AIFloat3> sites;
        array<float> scores, flats, builds, reliefs;
        int off = 0, foreign = 0, ally = 0, low = 0;
        float top = 0.0f;
        for (int z = -n; z <= n; ++z) for (int x = -n; x <= n; ++x) {
            if (x * x + z * z > n * n) continue;
            const AIFloat3 c(start.x + float(x) * step, 0.0f, start.z + float(z) * step);
            if (!AirLayout::Inside(c, margin * 0.5f)) { ++off; continue; }
            if (!AirHome::EconomySite(c)) { ++foreign; continue; }
            // Played (Glitters/Hera v4): IsZoneAlly held 135 of 197 origins (the home sits in the
            // allied zone partition); the native plan already refuses allied reservations.
            if (aiTerrainMgr.IsAllyLayoutBlocked(nano, c, f)) { ++ally; continue; }
            float fl, bu, re;
            const float s = PadSiteScore(nano, c, f, fl, bu, re);
            top = AiMax(top, s);
            if (s <= 0.05f) { ++low; continue; }
            sites.insertLast(c); scores.insertLast(s); flats.insertLast(fl); builds.insertLast(bu); reliefs.insertLast(re);
        }
        GenericHelpers::LogUtil("[AIR][PadSite] survey: " + sites.length() + " origins kept, off map " + off + ", outside home "
            + foreign + ", ally zone " + ally + ", low score " + low + ", best " + int(top * 100.0f), 1);
        const int tries = AiMax(1, PadV13() ? Global::RoleSettings::Air::EcoPadV13Tries : Global::RoleSettings::Air::EcoPadSiteTries);
        for (int t = 0; t < tries; ++t) {
            int best = -1;
            for (uint i = 0; i < scores.length(); ++i) if (scores[i] > 0.0f && (best < 0 || scores[i] > scores[best])) best = int(i);
            if (best < 0) break;
            const AIFloat3 c = sites[best];
            const float s = scores[best];
            // Spread the tries: drop this origin and its close neighbours (the native search
            // radius already covers them).
            for (uint i = 0; i < sites.length(); ++i)
                if (MapHelpers::SqDist(sites[i], c) < 1.5f * step * 1.5f * step) scores[i] = 0.0f;
            const bool ok = PlanAt(c, nano, afus, conv, prefs, Global::RoleSettings::Air::EcoPadSiteSearchRadius);
            if (!ok) {
                GenericHelpers::LogUtil("[AIR][PadSite] no plan at " + int(c.x) + "," + int(c.z) + " score " + int(s * 100.0f), 1);
                continue;
            }
            const int turrets = aiTerrainMgr.GetGroupCount(aiTerrainMgr.GetLayoutInt(PAD + ".support", 0), false);
            const int reactors = aiTerrainMgr.GetGroupCount(aiTerrainMgr.GetLayoutInt(PAD + ".reactor", 0), false);
            const int convs = aiTerrainMgr.GetGroupCount(aiTerrainMgr.GetLayoutInt(PAD + ".converter", 0), false);
            const AIFloat3 at(float(aiTerrainMgr.GetLayoutInt(PAD + ".x", int(c.x))), 0.0f, float(aiTerrainMgr.GetLayoutInt(PAD + ".z", int(c.z))));
            // v13: the native planner already holds the 80% fit, and holds bays only a few ahead, so these counts
            // say nothing about its size (2026-12-04: a 47/48-turret 12-AFUS plan was released on converterBays=4).
            const bool small = !PadV13() && (turrets < Global::RoleSettings::Air::EcoPadSiteMinTurrets || reactors < Global::RoleSettings::Air::EcoPadSiteMinReactors
                || convs < Global::RoleSettings::Air::EcoPadSiteMinConverters);
            GenericHelpers::LogUtil("[AIR][PadSite] " + (small && t + 1 < tries ? "released" : "kept") + " plan at " + int(at.x) + "," + int(at.z)
                + " from origin " + int(c.x) + "," + int(c.z) + " score " + int(s * 100.0f) + " flat " + int(flats[best] * 100.0f)
                + "% free " + int(builds[best] * 100.0f) + "% relief " + int(reliefs[best]) + " turrets=" + turrets + " reactorBays=" + reactors
                + " converterBays=" + convs + " origins=" + sites.length() + " try " + (t + 1), 1);
            if (!small || t + 1 >= tries) return true;
            ReleasePadPlan();
        }
        return false;
    }
    bool PlanPad()
    {
        if (ai.frame < padRetry || blocks.length() > 0) return false;
        padRetry = ai.frame + 15 * SECOND;
        const string side = Global::AISettings::Side;
        CCircuitDef@ nano = BlockNano();
        CCircuitDef@ afus = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side));
        CCircuitDef@ conv = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(side));
        CCircuitDef@ fusion = ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(side));
        if (nano is null || afus is null || conv is null || fusion is null) { padGivenUp = true; return false; }
        const int f = AirLayout::facing;
        const array<AIFloat3> prefs = TechStarts();
        // Behind the start first (away from the front), then the start, the flanks, deeper.
        const AIFloat3 start = Global::Map::StartPos;
        array<AIFloat3> origins = {AirLayout::Offset(start, f, 0.0f, -400.0f), start,
            AirLayout::Offset(start, f, -640.0f, -200.0f), AirLayout::Offset(start, f, 640.0f, -200.0f),
            AirLayout::Offset(start, f, 0.0f, -900.0f)};
        bool planned = aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0) > 0;
        if (!planned && Global::RoleSettings::Air::EcoPadSiteSearch) planned = PlanPadSearch(nano, afus, conv, prefs);
        for (uint i = 0; i < origins.length() && !planned; ++i) {
            if (!AirLayout::Inside(origins[i], 64.0f)) continue;
            planned = PlanAt(origins[i], nano, afus, conv, prefs, Global::RoleSettings::Air::EcoPadSpineSearchRadius);
        }
        if (!planned) {
            GenericHelpers::LogUtil("[AIR][Pad] no half pad site yet (TECH starts " + prefs.length() + ")", 1);
            return false;
        }
        Block b;
        b.key = BlockPrefix() + blocks.length();
        b.spine = true;
        b.zone = aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0);
        b.group = aiTerrainMgr.GetLayoutInt(PAD + ".support", 0);
        b.reactorGroup = aiTerrainMgr.GetLayoutInt(PAD + ".reactor", 0);
        b.convGroup = aiTerrainMgr.GetLayoutInt(PAD + ".converter", 0);
        b.facing = aiTerrainMgr.GetLayoutInt(PAD + ".facing", f);
        b.centre = AIFloat3(float(aiTerrainMgr.GetLayoutInt(PAD + ".x", int(start.x))), 0.0f,
            float(aiTerrainMgr.GetLayoutInt(PAD + ".z", int(start.z))));
        // TECH ReserveSpineFusion: free the reactor bay nearest the turrets and pack the
        // smaller fusion footprint there, once per pad fusion.
        for (int k = 0; k < Global::RoleSettings::Air::EcoPadFusions; ++k) {
            const int bay = aiTerrainMgr.NextSlotAny(b.reactorGroup, b.centre);
            if (bay < 0) break;
            const AIFloat3 at = aiTerrainMgr.GetReservationPos(bay);
            aiTerrainMgr.ReleaseReservation(bay);
            const int id = aiTerrainMgr.PackNearGroup(b.zone, fusion, b.group, b.facing, at, 0.0f, 0.0f, 0);
            if (id >= 0) b.fusionSlots.insertLast(id);
        }
        blocks.insertLast(b);
        SaveBlock(b);
        IndexBlocks();
        blockRetry = 0;
        GenericHelpers::LogUtil("[AIR][Pad] half pad at " + int(b.centre.x) + "," + int(b.centre.z) + " facing " + b.facing
            + " rows=" + aiTerrainMgr.GetLayoutInt(PAD + ".rows", 0) + " columns=" + aiTerrainMgr.GetLayoutInt(PAD + ".columns", 0)
            + " turrets=" + aiTerrainMgr.GetGroupCount(b.group, false) + " afusBays=" + aiTerrainMgr.GetGroupCount(b.reactorGroup, false)
            + " converterBays=" + aiTerrainMgr.GetGroupCount(b.convGroup, false) + " fusionSlots=" + b.fusionSlots.length()
            + " zone=" + b.zone + " techStarts=" + prefs.length() + " " + int(MapHelpers::SqDist(b.centre, start) > 0.0f
                ? sqrt(MapHelpers::SqDist(b.centre, start)) : 0.0f) + " from start", 1);
        return true;
    }
    // Owner 2026-12-16 (Rock Jungle, AI 8 Cortex AIR): fusion 3 went to the same bay
    // (slot 91) four times from 21:16 to 30:23. Twice the order was aborted at once (the
    // site predicate refused it) and twice it sat unstarted until its 180 s timeout; the
    // third fusion finished only at ~32:20, 11.5 min after the second, and fusion 4 went
    // three times to slot 89 for another 4.5 min. A pad reactor order that dies with its
    // bay still empty counts against that bay; EcoPadBayFailLimit such deaths skip the
    // bay for EcoPadBaySkipSeconds so the next bay (or the advanced fusion) is ordered.
    // Native D-108 already kills a bay the engine refuses three times; this covers the
    // other reasons (reach, threat, no builder). Cost: O(open pad reactor orders) <= a few
    // per AirBuild tick; dictionaries keyed by bay id, cleared with the blocks.
    array<IUnitTask@> padOrderTasks;
    array<int> padOrderBays;
    dictionary padBayFails;   // bay id -> failed reactor orders in a row
    dictionary padBaySkip;    // bay id -> frame the bay may be offered again
    bool PadBaySkipped(int bay)
    {
        int64 until = 0;   // int64: an int out-arg reads garbage (pending-all 2215c25c1)
        return padBaySkip.get("" + bay, until) && int64(ai.frame) < until;
    }
    void RecordPadOrder(IUnitTask@ task, int bay)
    {
        if (task is null || bay < 0) return;
        for (uint i = 0; i < padOrderTasks.length(); ++i) if (padOrderTasks[i] is task) return;
        padOrderTasks.insertLast(task);
        padOrderBays.insertLast(bay);
    }
    void WatchPadOrders()
    {
        for (int i = int(padOrderTasks.length()) - 1; i >= 0; --i) {
            IUnitTask@ t = padOrderTasks[i];
            const int bay = padOrderBays[i];
            const string key = "" + bay;
            if (t !is null && !t.IsDead()) {
                IBuilderTask@ bt = cast<IBuilderTask>(t);
                if (bt is null || bt.target is null) continue;  // still unstarted: wait
                padBayFails.delete(key);                         // framed: the bay serves
            } else if (aiTerrainMgr.GetReservationUnit(bay) is null && aiTerrainMgr.GetReservationState(bay) == 0) {
                int64 stored = 0;
                padBayFails.get(key, stored);
                const int fails = int(stored) + 1;
                const int limit = AiMax(1, Global::RoleSettings::Air::EcoPadBayFailLimit);
                if (fails >= limit) {
                    padBayFails.delete(key);
                    padBaySkip.set(key, ai.frame + Global::RoleSettings::Air::EcoPadBaySkipSeconds * SECOND);
                    GenericHelpers::LogUtil("[AIR][Pad] skip bay " + bay + " at " + int(aiTerrainMgr.GetReservationPos(bay).x) + ","
                        + int(aiTerrainMgr.GetReservationPos(bay).z) + " for " + Global::RoleSettings::Air::EcoPadBaySkipSeconds
                        + " s: " + fails + " reactor orders there ended unstarted", 1);
                } else {
                    padBayFails.set(key, fails);
                    GenericHelpers::LogUtil("[AIR][Pad] reactor order on bay " + bay + " ended unstarted (" + fails + "/" + limit + ")", 1);
                }
            } else padBayFails.delete(key);
            padOrderTasks.removeAt(i);
            padOrderBays.removeAt(i);
        }
    }
    // True when the pad has no fusion bay left to order on (used, skipped or refused):
    // PadReactor then moves on to the advanced fusion instead of waiting for one.
    bool PadFusionBaysBlocked()
    {
        Block@ b = Pad();
        if (b is null || b.fusionSlots.length() == 0) return false;
        for (uint i = 0; i < b.fusionSlots.length(); ++i) {
            const int id = b.fusionSlots[i];
            if (id >= 0 && aiTerrainMgr.GetReservationState(id) == 0 && aiTerrainMgr.IsReservationBuildable(id) && !PadBaySkipped(id))
                return false;
        }
        return true;
    }
    // The pad's free bay for d nearest its turret centre that u can reach; -1 if none.
    // Held bays are never released on failure (they are the pad's own plan).
    int PadSlot(Block@ b, CCircuitDef@ d, CCircuitUnit@ u)
    {
        if (b is null || d is null || u is null) return -1;
        const string side = UnitHelpers::GetSideForUnitName(d.GetName());
        array<int> ids;
        if (IsFusion(d)) ids = b.fusionSlots;
        else if (d.GetName() == UnitHelpers::GetAdvFusionNameForSide(side)) aiTerrainMgr.GetScopedReservationIds(b.zone, b.reactorGroup, d, ids);
        else if (d.GetName() == UnitHelpers::GetAdvEnergyConverterNameForSide(side)) aiTerrainMgr.GetScopedReservationIds(b.zone, b.convGroup, d, ids);
        else return -1;
        const float reach = u.circuitDef.GetBuildDistance();
        for (int tries = 0; tries < 3; ++tries) {
            int best = -1, bestIndex = -1;
            float bestSq = 1.0e30f;
            for (uint i = 0; i < ids.length(); ++i) {
                if (ids[i] < 0 || aiTerrainMgr.GetReservationState(ids[i]) != 0 || !aiTerrainMgr.IsReservationBuildable(ids[i])
                    || PadBaySkipped(ids[i])) continue;
                const float sq = MapHelpers::SqDist(aiTerrainMgr.GetReservationPos(ids[i]), b.centre);
                if (sq < bestSq) { bestSq = sq; best = ids[i]; bestIndex = int(i); }
            }
            if (best < 0) return -1;
            if (aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(best), reach)) return best;
            ids[bestIndex] = -1;
        }
        return -1;
    }
    int PadFreeBays(Block@ b, int group, CCircuitDef@ d)
    {
        if (b is null || d is null || group <= 0) return 0;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(b.zone, group, d, ids);
        int n = 0;
        for (uint i = 0; i < ids.length(); ++i) if (aiTerrainMgr.GetReservationState(ids[i]) == 0) ++n;
        return n;
    }
    // Energy of the completed reactors (fusions and advanced fusions).
    float ReactorEnergy()
    {
        const string side = Global::AISettings::Side;
        CCircuitDef@ fus = ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(side));
        CCircuitDef@ af = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side));
        float e = 0.0f;
        if (fus !is null) e += float(AirEconomy::CompletedFusions()) * aiEconomyMgr.GetEnergyMake(fus);
        if (af !is null) e += float(AirEconomy::CompletedAfus()) * aiEconomyMgr.GetEnergyMake(af);
        return e;
    }
    // Owner 2026-11-30: "the corresponding number of T2 converters": advanced converters
    // draw up to EcoPadConverterEnergyShare of the reactors' energy, two more while the
    // energy bank floats and metal does not (no energy is wasted at a full bank).
    int PadConverterCap(CCircuitDef@ conv)
    {
        if (conv is null) return 0;
        const float use = AiMax(1.0f, aiEconomyMgr.GetEnergyUse(conv));
        // Played (Starwatcher 11-30 v4): at minute 42 the bank sat full (97k of 99k E) with
        // ~1,000 E/s wasted while the cap held 31 converters; the live AIR had 46. While the
        // energy floats (and metal does not) only the draw-share rule above limits them.
        if (AirEconomy::EnergyFloating() && !AirEconomy::MetalFloating()) return 1 << 20;
        return int(Global::RoleSettings::Air::EcoPadConverterEnergyShare * ReactorEnergy() / use);
    }
    int padNanoLog = -100000;
    // The pad's turrets with its reactors: EcoPadEarlyNanos with the first fusions, then
    // EcoPadNanosPerAfus more per completed advanced fusion, EcoPadNanosInFlight at a time,
    // nearest the reactor under way. Funded from the bank (BlockTurret), no workforce test.
    IUnitTask@ PadSupport(CCircuitUnit@ u)
    {
        Block@ b = Pad();
        CCircuitDef@ nano = BlockNano();
        if (b is null || nano is null || u is null || AirEconomy::recovery || aiEconomyMgr.isEnergyStalling
            || !u.circuitDef.CanBuild(nano) || !AirBuild::ReactorPending()) return null;
        AIFloat3 anchor = b.centre;
        bool reactor = false;
        BlockBusy(b);
        for (uint i = 0; i < b.work.length() && !reactor; ++i) {
            CCircuitUnit@ r = aiTerrainMgr.GetReservationUnit(b.work[i]);
            const bool isReactor = r !is null ? (r.circuitDef !is null && AirBuild::IsReactor(r.circuitDef))
                : (b.fusionSlots.find(b.work[i]) >= 0 || aiTerrainMgr.CountGroupSlotsWithin(b.reactorGroup, aiTerrainMgr.GetReservationPos(b.work[i]), 1.0f) > 0);
            if (isReactor) { reactor = true; anchor = aiTerrainMgr.GetReservationPos(b.work[i]); }
        }
        if (!reactor) return null;
        int inFlight = 0, free = 0;
        const int built = BlockTurrets(b, inFlight, free);
        const int target = Global::RoleSettings::Air::EcoPadEarlyNanos + Global::RoleSettings::Air::EcoPadNanosPerAfus * AirEconomy::CompletedAfus();
        if (free == 0 || built + inFlight >= target || inFlight >= AiMax(1, Global::RoleSettings::Air::EcoPadNanosInFlight)) return null;
        IUnitTask@ t = BlockTurret(u, b, nano, anchor);
        if (t !is null && ai.frame - padNanoLog >= 10 * SECOND) {
            padNanoLog = ai.frame;
            GenericHelpers::LogUtil("[AIR][Pad] turret " + (built + inFlight + 1) + "/" + target + " beside the reactor at "
                + int(anchor.x) + "," + int(anchor.z), 1);
        }
        return t;
    }
    // Reserve one block: a spiral of candidate centres behind the start, inside the
    // home disc, clear of production bays and of the other blocks. Whole block or nothing.
    // Played (All That Glitters 11-24): the T1 wind/converter field had covered the
    // home disc by the fusion era and no full-size block fit for 25 minutes. Smaller
    // shapes are tried after the configured one: less halo, then one turret row.
    Block@ ReserveBlock()
    {
        if (!AirLayout::enabled || ai.frame < blockRetry || int(blocks.length()) >= Global::RoleSettings::Air::EcoBlockMax) return null;
        blockRetry = ai.frame + 10 * SECOND;
        const int cols = AiMax(1, Global::RoleSettings::Air::EcoBlockTurretColumns);
        const int rows = AiMax(1, Global::RoleSettings::Air::EcoBlockTurretRows);
        const float halo = AiMax(64.0f, Global::RoleSettings::Air::EcoBlockHaloElmos);
        Block@ b = ReserveBlockShape(cols, rows, halo);
        if (b is null) @b = ReserveBlockShape(cols, rows, AiMax(64.0f, halo * 0.6f));
        if (b is null && rows > 1) @b = ReserveBlockShape(cols, 1, AiMax(64.0f, halo * 0.5f));
        if (b is null) blockRetry = ai.frame + 20 * SECOND;
        return b;
    }
    Block@ ReserveBlockShape(int cols, int rows, float halo)
    {
        CCircuitDef@ nano = BlockNano();
        if (nano is null) return null;
        const int f = AirLayout::facing;
        const float nanoSize = float(AiMax(nano.GetFootprintX(), nano.GetFootprintZ())) * SQUARE_SIZE * 2.0f;
        const float blockHalfAcross = float(cols) * nanoSize * 0.5f;
        const float blockHalfAlong = float(rows) * nanoSize * 0.5f;
        const float halfAcross = blockHalfAcross + halo;
        const float halfAlong = blockHalfAlong + halo;
        const float spacing = 2.0f * AiMax(halfAcross, halfAlong);
        const float step = 128.0f;
        const AIFloat3 anchor = AirLayout::Offset(Global::Map::StartPos, f, 0.0f, -500.0f);
        const int rings = 1 + int((Global::RoleSettings::Air::HomeEconomyRadius + 500.0f) / step);
        const float sep = Global::RoleSettings::Air::EcoFactorySeparation + AiMax(halfAcross, halfAlong);
        int tested = 0, ground = 0, failed = 0, area = 0;
        for (int ring = 0; ring <= rings; ++ring) {
            const int width = 2 * ring + 1;
            for (int cell = 0; cell < width * width; ++cell) {
                const int x = cell % width - ring, z = cell / width - ring;
                if (ring > 0 && x > -ring && x < ring && z > -ring && z < ring) continue;
                const AIFloat3 at = AirLayout::Offset(anchor, f, float(x) * step, float(z) * step);
                if (!AirLayout::Inside(at, AiMax(halfAcross, halfAlong))) continue;
                bool home = true;
                for (int corner = 0; corner < 4 && home; ++corner)
                    if (!AirHome::EconomySite(AirLayout::Offset(at, f, corner % 2 == 0 ? -halfAcross : halfAcross,
                        corner < 2 ? -halfAlong : halfAlong))) home = false;
                if (!home || aiTerrainMgr.IsZoneAlly(at)) continue;
                bool near = MapHelpers::SqDist(at, Global::Map::StartPos) < 256.0f * 256.0f;
                for (uint b = 0; b < AirLayout::bays.length() && !near; ++b)
                    if (AirLayout::bays[b].slot >= 0 && MapHelpers::SqDist(at, AirLayout::bays[b].centre) < sep * sep) near = true;
                for (uint b = 0; b < blocks.length() && !near; ++b)
                    if (MapHelpers::SqDist(at, blocks[b].centre) < spacing * spacing) near = true;
                for (uint m = 0; m < modules.length() && !near; ++m)
                    if (modules[m].slots.length() > 0 && aiTerrainMgr.GetReservationState(modules[m].slots[0]) >= 0
                        && MapHelpers::SqDist(at, aiTerrainMgr.GetReservationPos(modules[m].slots[0])) < spacing * spacing) near = true;
                if (near) continue;
                if (++tested > 400) break;
                if (!aiTerrainMgr.CanReserveArea(at, f, blockHalfAcross + 8.0f, blockHalfAlong + 8.0f)) { ++area; continue; }
                const float score = aiTerrainMgr.FlatFraction(at, f, halfAcross, halfAlong, Global::RoleSettings::Tech::LayoutBoxMaxSlope)
                    * aiTerrainMgr.BuildableFraction(nano, at, halfAcross, halfAlong, f);
                if (score < Global::RoleSettings::Air::EcoBlockMinGround) { ++ground; continue; }
                const int zone = aiTerrainMgr.ReserveZone(at, f, halfAcross, halfAlong, false);
                if (zone <= 0) { ++failed; continue; }
                const AIFloat3 front = AirLayout::Offset(at, f, 0.0f, blockHalfAlong);
                const int group = aiTerrainMgr.LayBand(zone, nano, front, f, cols, rows, 0, false, true, false, 0);
                if (group <= 0 || aiTerrainMgr.GetGroupCount(group, false) < cols) {
                    if (group > 0) aiTerrainMgr.ReleaseGroup(group);
                    aiTerrainMgr.ReleaseZone(zone);
                    ++failed;
                    continue;
                }
                Block b;
                b.key = BlockPrefix() + blocks.length();
                b.zone = zone; b.group = group; b.facing = f; b.centre = at;
                // Hold the advanced fusion's ground beside the turrets before converters
                // can take it (TECH D-108: converters filled the box and no AFUS fit).
                CCircuitDef@ afus = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
                if (afus !is null) b.afusSlot = aiTerrainMgr.PackNearGroup(zone, afus, group, f, at, 0.0f, 0.0f, 0);
                blocks.insertLast(b);
                SaveBlock(b);
                IndexBlocks();
                blockRetry = 0;
                GenericHelpers::LogUtil("[AIR][EcoBlock] reserved " + cols + "x" + rows + " halo " + int(halo) + " " + b.key + " at " + int(at.x) + "," + int(at.z)
                    + " zone=" + zone + " turrets=" + aiTerrainMgr.GetGroupCount(group, false) + " afusSlot=" + b.afusSlot
                    + " ground=" + int(score * 100.0f) + "%", 1);
                return b;
            }
            if (tested > 400) break;
        }
        GenericHelpers::LogUtil("[AIR][EcoBlock] no block site " + cols + "x" + rows + " halo " + int(halo) + ": tested=" + tested + " area=" + area + " lowGround=" + ground + " failed=" + failed
            + " blocks=" + blocks.length(), 1);
        return null;
    }
    // Prune finished, dead or released orders; true while one is claimed or framed.
    bool BlockBusy(Block@ b)
    {
        for (int i = int(b.work.length()) - 1; i >= 0; --i) {
            const int st = aiTerrainMgr.GetReservationState(b.work[i]);
            if (st != 1 && st != 2) b.work.removeAt(i);
        }
        return b.work.length() > 0;
    }
    int BlockTurrets(Block@ b, int &out inFlight, int &out free)
    {
        array<int> ids;
        BlockSlots(b, ids);
        int built = 0; inFlight = 0; free = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            const int st = aiTerrainMgr.GetReservationState(ids[i]);
            if (st == 3) ++built;
            else if (st == 1 || st == 2) ++inFlight;
            else if (st == 0) ++free;
        }
        return built;
    }
    IUnitTask@ BlockTurret(CCircuitUnit@ u, Block@ b, CCircuitDef@ nano)
    {
        return BlockTurret(u, b, nano, u is null ? AIFloat3(-1.0f, 0.0f, -1.0f) : u.GetPos(ai.frame));
    }
    // anchor: the turret slot nearest this point (the half pad: its reactor under way).
    IUnitTask@ BlockTurret(CCircuitUnit@ u, Block@ b, CCircuitDef@ nano, const AIFloat3 &in anchor)
    {
        if (u is null || b is null || nano is null || !u.circuitDef.CanBuild(nano) || aiEconomyMgr.metal.current < nano.costM) return null;
        const int slot = aiTerrainMgr.NextSlotAny(b.group, anchor);
        if (slot < 0 || aiTerrainMgr.GetReservationState(slot) != 0 || !aiTerrainMgr.IsReservationBuildable(slot)) return null;
        if (!aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(slot), u.circuitDef.GetBuildDistance())) return null;
        IUnitTask@ t = AirLayout::Pinned(Task::BuildType::NANO, Task::Priority::HIGH, nano, slot);
        if (t !is null) GenericHelpers::LogUtil("[AIR][EcoBlock] turret in " + b.key + " slot=" + slot, 2);
        return t;
    }
    IUnitTask@ PlaceBlocks(CCircuitUnit@ u, CCircuitDef@ d, Task::BuildType type, Task::Priority priority)
    {
        const string side = UnitHelpers::GetSideForUnitName(d.GetName());
        const bool afus = d.GetName() == UnitHelpers::GetAdvFusionNameForSide(side);
        // Played (Moonshine 11-24): blocks had room for every converter ask; 40 advanced
        // converters stood at 5,600 E/s income (24,000 E/s of draw, most idle). Converters
        // are held while their total draw passes EcoBlockConverterDrawShare of energy income.
        if (d.GetName() == UnitHelpers::GetAdvEnergyConverterNameForSide(side)) {
            const float draw = float(d.count + aiBuilderMgr.GetUnfinishedCount(d)) * AiMax(1.0f, aiEconomyMgr.GetEnergyUse(d));
            if (draw >= AiMax(0.0f, Global::RoleSettings::Air::EcoBlockConverterDrawShare) * aiEconomyMgr.energy.income) return null;
            // Half pad: converters follow the reactors' energy (PadConverterCap).
            if (PadActive() && d.count + aiBuilderMgr.GetUnfinishedCount(d) >= PadConverterCap(d)) return null;
        }
        // EcoBlockWindMode 1: no block until the T1 energy field is reclaimed; the first
        // reactors and converters use the old field ring search meanwhile.
        if (WindMode() == 1 && blocks.length() == 0 && !SiteGivenUp())
            return AirLayout::PlaceField(u, d, type, priority, AirBuild::IsReactor(d), 0.0f);
        CCircuitDef@ nano = BlockNano();
        const AIFloat3 anchor = u.GetPos(ai.frame);
        const uint count = blocks.length();
        for (uint i = 0; i <= count; ++i) {
            Block@ b = i == count ? ReserveBlock() : blocks[i];
            if (b is null || b.zone <= 0 || b.group <= 0) continue;
            // TECH PrepareEconomySupport: a block's first turret before its first project.
            int inFlight = 0, free = 0;
            if (BlockTurrets(b, inFlight, free) == 0 && inFlight == 0) {
                IUnitTask@ first = BlockTurret(u, b, nano);
                if (first !is null) return first;
            }
            if (b.spine) {
                // Half pad: fusions on its fusion slots, advanced fusions and advanced
                // converters on their pre-reserved bays, nearest the turrets first.
                int bay = PadSlot(b, d, u);
                bool packed = false;
                // Played (Glitters 11-30 v4): a cramped home gave an 8-row pad (4 AFUS bays,
                // 14 converter bays), no wind site or block fitted after it, and 12,000 E
                // floated from minute 30 with AFUS stuck at 4. Once its bays are used the pad
                // packs into its own spare ground (the service ends), nearest the turrets.
                const string padKey = b.key + ".pack." + d.GetName();
                int padUntil = 0;
                if (bay < 0 && !(blockNoRoom.get(padKey, padUntil) && ai.frame < padUntil)) {
                    bay = aiTerrainMgr.PackNearGroup(b.zone, d, b.group, b.facing, b.centre, 0.0f, 0.0f, 0);
                    if (bay < 0) blockNoRoom.set(padKey, ai.frame + 20 * SECOND);
                    else if (!aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(bay), u.circuitDef.GetBuildDistance())) {
                        aiTerrainMgr.ReleaseReservation(bay); bay = -1;
                    } else packed = true;
                }
                if (bay < 0) continue;
                IUnitTask@ padTask = AirLayout::Pinned(type, priority, d, bay);
                if (padTask is null) { if (packed) aiTerrainMgr.ReleaseReservation(bay); continue; }
                // Owner 2026-12-16 (Rock Jungle, AI 8): the pad sits in the home base. The
                // threat-aware site check refused fusion 3's bay twice (21:16, 27:19), and from
                // 43:06 to the end every advanced converter order on bays 78/65/87 died within
                // a few frames with no log while energy sat full (44k of 45k, converters stuck at
                // 21): native's unlogged safe-reach auto-abort, as on FRONT's pad and TECH's
                // gantries. Reach is still checked (PadSlot and the native predicate); an order
                // nobody serves is cancelled by AirBuild::CancelOrphanReactors / its timeout.
                IBuilderTask@ padBt = cast<IBuilderTask>(padTask);
                if (padBt !is null) { padBt.siteIgnoreThreat = true; padBt.canAutoAbort = false; }
                if (AirBuild::IsReactor(d)) RecordPadOrder(padTask, bay);
                b.work.insertLast(bay);
                if (IsFusion(d)) fusionFailSince = -1;
                GenericHelpers::LogUtil("[AIR][Pad] place " + d.GetName() + (packed ? " (spare ground)" : "") + " slot=" + bay + " at "
                    + int(aiTerrainMgr.GetReservationPos(bay).x) + "," + int(aiTerrainMgr.GetReservationPos(bay).z)
                    + " reactorsE=" + int(ReactorEnergy()) + " converters=" + (d.count + aiBuilderMgr.GetUnfinishedCount(d)), 1);
                return padTask;
            }
            int id = -1;
            if (afus && b.afusSlot >= 0 && aiTerrainMgr.GetReservationState(b.afusSlot) == 0
                && aiTerrainMgr.IsReservationBuildable(b.afusSlot)) id = b.afusSlot;
            const string noRoomKey = b.key + "." + d.GetName();
            int until = 0;
            if (id < 0 && blockNoRoom.get(noRoomKey, until) && ai.frame < until) continue;
            const bool held = id >= 0;
            for (int z = -1; z < int(b.extra.length()) && id < 0; ++z)
                id = aiTerrainMgr.PackNearGroup(z < 0 ? b.zone : b.extra[z], d, b.group, b.facing, anchor, 0.0f, 0.0f, 0);
            if (id < 0) { blockNoRoom.set(noRoomKey, ai.frame + 20 * SECOND); continue; }
            if (!aiTerrainMgr.CanReachAt(u, aiTerrainMgr.GetReservationPos(id), u.circuitDef.GetBuildDistance())) {
                if (!held) aiTerrainMgr.ReleaseReservation(id);
                continue;
            }
            IUnitTask@ task = AirLayout::Pinned(type, priority, d, id);
            if (task is null) { if (!held) aiTerrainMgr.ReleaseReservation(id); continue; }
            if (held) { b.afusSlot = -1; SaveBlock(b); }
            b.work.insertLast(id);
            if (IsFusion(d)) fusionFailSince = -1;
            GenericHelpers::LogUtil("[AIR][EcoBlock] place " + d.GetName() + " in " + b.key + " slot=" + id
                + (held ? " (held afus ground)" : ""), 1);
            return task;
        }
        return null;
    }
    // Support for a block with a project under way: funded turrets, a few at a time.
    IUnitTask@ NanoBlocks(CCircuitUnit@ u, CCircuitDef@ nano, bool thinHome)
    {
        if (nano is null || aiEconomyMgr.isEnergyStalling) return null;
        for (uint i = 0; i < blocks.length(); ++i) {
            Block@ b = blocks[i];
            if (!BlockBusy(b)) continue;
            int inFlight = 0, free = 0;
            BlockTurrets(b, inFlight, free);
            if (free == 0 || inFlight >= AiMax(1, Global::RoleSettings::Air::EcoBlockTurretsInFlight)) continue;
            IUnitTask@ t = BlockTurret(u, b, nano);
            if (t !is null) return t;
        }
        return null;
    }
    int ReactorAtBlock(int index)
    {
        Block@ b = blocks[index];
        BlockBusy(b);
        for (uint i = 0; i < b.work.length(); ++i) {
            CCircuitUnit@ r = aiTerrainMgr.GetReservationUnit(b.work[i]);
            if (r !is null && r.GetBuildProgress() < 1.0f && AirBuild::IsReactor(r.circuitDef)) return r.id;
        }
        return -1;
    }
    void PlanBlocks()
    {
        if (ai.frame - blockPlanFrame < 5 * SECOND) return;
        blockPlanFrame = ai.frame;
        const int mode = WindMode();
        // Owner 2026-11-30: the half pad is the first block, planned in the opening (after
        // TECH's spine and AIR's first campus search), before the winds spread.
        if (PadV13() && PadActive()) RestorePadV13();
        if (blocks.length() == 0 && PadEnabled() && !padGivenUp) {
            if (ai.frame >= Global::RoleSettings::Air::EcoPadSpineFirstSeconds * SECOND
                && (AirLayout::bays.length() > 0 || ai.frame >= 30 * SECOND)) {
                if (PlanPad()) return;
                if (ai.frame >= Global::RoleSettings::Air::EcoPadSpineGiveUpSeconds * SECOND) {
                    padGivenUp = true;
                    GenericHelpers::LogUtil("[AIR][Pad] no half pad by " + Global::RoleSettings::Air::EcoPadSpineGiveUpSeconds
                        + " s: ordinary eco blocks", 1);
                }
            }
            return;
        }
        // Modes 0, 2 and 3: the first block is held early, beside the T1 wind/converter field.
        // Played (Hera mode 3): with only the overlay block, winds covered all but 2 turret
        // cells, no fusion fit, and nothing is reclaimed before the first reactor: 0 fusions
        // in 43 minutes. The side block carries the first reactors; the overlay grows later.
        if (blocks.length() == 0 && mode != 1) {
            if (ai.frame >= Global::RoleSettings::Air::EcoBlockFirstSeconds * SECOND) ReserveBlock();
            return;
        }
        if (!(AirEconomy::PreparingFusion() || AirEconomy::HasReactor())) return;
        if (mode != 0 && PlanSite()) return;
        if (blocks.length() == 0) return;
        // Plan the next block before the newest one is full (converters ask often).
        Block@ last = blocks[blocks.length() - 1];
        CCircuitDef@ conv = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side));
        if (last.spine) {
            // The pad is full when its converter bays and reactor bays are all used.
            CCircuitDef@ af = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
            // v13: bays the pad has not taken yet (under transitory eco or allied blockers) are still its room
            if (PadFreeBays(last, last.convGroup, conv) == 0 && PadFreeBays(last, last.reactorGroup, af) == 0
                && (!PadV13() || PadV13OpenBays() <= Global::RoleSettings::Air::EcoPadFusions)) ReserveBlock();   // fusion bays stay "open"
            return;
        }
        if (conv !is null && !aiTerrainMgr.CanPackNearGroup(last.zone, conv, last.group, last.facing, 0.0f, 0.0f)) ReserveBlock();
    }
    // ------------------------------------------------------------------------
    // Owner 2026-11-24 (All That Glitters): the T1 winds should make way for the
    // block, not push it aside. Air::EcoBlockWindMode picks one of three ways:
    //   1 reclaim first: no block until the T1 energy in the site rectangle is
    //     reclaimed; reactors use the field ring search meanwhile.
    //   2 beside, then move: the early block beside the field as mode 0; once the
    //     site rectangle is clear a block is re-reserved where the winds stood.
    //   3 overlay: the block is reserved over the field at once (turret slots only on
    //     free cells); every 10 s a new zone over the same rectangle takes the cells
    //     reclaim has freed and the turret band is laid again into the same group.
    // The site is the densest patch of this AI's own T1 energy (wind, solar, advanced
    // solar, T1 converter); AirReclaim takes the site's structures first, still under
    // its energy-margin and concurrency rules, so energy is replaced progressively.
    // Cost: ChooseSite O(n^2) once (n own T1 energy <= ~150); SiteClutter O(owned)
    // every 5 s while a site is clearing; growth one ReserveZone + LayBand per 10 s.
    // ------------------------------------------------------------------------
    int WindMode() { return Global::RoleSettings::Air::EcoBlockWindMode; }
    AIFloat3 site = AIFloat3(-1.0f, 0.0f, -1.0f);
    int siteState = 0;   // 0 none, 1 clearing, 2 reserved or given up
    int siteFrame = 0, siteGrowFrame = 0;
    bool siteGivenUp = false;
    bool SiteGivenUp() { return siteGivenUp; }
    bool SiteClearing() { return PadV13Clearing() || WindMode() != 0 && site.x >= 0.0f && (siteState == 1 || (siteState == 2 && WindMode() == 3 && !siteGivenUp)); }
    void BlockHalves(int cols, int rows, float halo, float &out halfAcross, float &out halfAlong, float &out bandAcross, float &out bandAlong)
    {
        CCircuitDef@ nano = BlockNano();
        const float nanoSize = nano is null ? 48.0f : float(AiMax(nano.GetFootprintX(), nano.GetFootprintZ())) * SQUARE_SIZE * 2.0f;
        bandAcross = float(cols) * nanoSize * 0.5f;
        bandAlong = float(rows) * nanoSize * 0.5f;
        halfAcross = bandAcross + halo;
        halfAlong = bandAlong + halo;
    }
    bool InSite(const AIFloat3 &in p)
    {
        if (site.x < 0.0f) return false;
        float ha, hl, ba, bl;
        BlockHalves(Global::RoleSettings::Air::EcoBlockTurretColumns, Global::RoleSettings::Air::EcoBlockTurretRows,
            Global::RoleSettings::Air::EcoBlockHaloElmos, ha, hl, ba, bl);
        const bool odd = (AirLayout::facing & 1) == 1;
        const float dx = abs(p.x - site.x), dz = abs(p.z - site.z);
        return (odd ? dz : dx) <= ha + 24.0f && (odd ? dx : dz) <= hl + 24.0f;
    }
    bool IsT1Energy(const CCircuitDef@ d)
    {
        if (d is null) return false;
        const string n = d.GetName();
        const string s = UnitHelpers::GetSideForUnitName(n);
        return n == UnitHelpers::GetWindNameForSide(s) || n == UnitHelpers::GetSolarNameForSide(s)
            || n == UnitHelpers::GetAdvSolarNameForSide(s) || n == UnitHelpers::GetEnergyConverterNameForSide(s);
    }
    // AirReclaim: true for a structure the site wants gone first.
    bool ReclaimFirst(const AIFloat3 &in p) { return (SiteClearing() && InSite(p)) || OnPadV13(p); }
    bool ChooseSite()
    {
        float ha, hl, ba, bl;
        BlockHalves(Global::RoleSettings::Air::EcoBlockTurretColumns, Global::RoleSettings::Air::EcoBlockTurretRows,
            Global::RoleSettings::Air::EcoBlockHaloElmos, ha, hl, ba, bl);
        array<AIFloat3> pts;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || !IsT1Energy(u.circuitDef)) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            if (AirHome::EconomySite(p)) pts.insertLast(p);
        }
        const float r = AiMin(ha, hl);
        int best = -1, bestCount = 0;
        for (uint i = 0; i < pts.length(); ++i) {
            int c = 0;
            for (uint j = 0; j < pts.length(); ++j) if (MapHelpers::SqDist(pts[i], pts[j]) < r * r) ++c;
            if (c > bestCount) { bestCount = c; best = int(i); }
        }
        if (best < 0 || bestCount < 4) return false;
        AIFloat3 sum(0.0f, 0.0f, 0.0f);
        int n = 0;
        for (uint j = 0; j < pts.length(); ++j)
            if (MapHelpers::SqDist(pts[best], pts[j]) < r * r) { sum.x += pts[j].x; sum.z += pts[j].z; ++n; }
        site = AIFloat3(sum.x / float(n), 0.0f, sum.z / float(n));
        GenericHelpers::LogUtil("[AIR][EcoSite] mode " + WindMode() + " site at " + int(site.x) + "," + int(site.z)
            + " over " + n + " T1 energy structures (" + pts.length() + " in the home disc)", 1);
        return true;
    }
    int SiteClutter()
    {
        int n = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && IsT1Energy(u.circuitDef) && InSite(u.GetPos(ai.frame))) ++n;
        }
        return n;
    }
    // A block at (or within a few steps of) a given centre; minSlots turret slots needed.
    Block@ ReserveBlockAt(const AIFloat3 &in centre, int minSlots)
    {
        CCircuitDef@ nano = BlockNano();
        if (nano is null || int(blocks.length()) >= Global::RoleSettings::Air::EcoBlockMax) return null;
        const int cols = AiMax(1, Global::RoleSettings::Air::EcoBlockTurretColumns);
        const int rows = AiMax(1, Global::RoleSettings::Air::EcoBlockTurretRows);
        float ha, hl, ba, bl;
        BlockHalves(cols, rows, AiMax(64.0f, Global::RoleSettings::Air::EcoBlockHaloElmos), ha, hl, ba, bl);
        const int f = AirLayout::facing;
        // Played (Glitters mode 3): the site lay 200 elmos from the start, beside the plant's
        // exit corridor and allied plans; the 3x3 search never found a zone. Rings out to 3 steps.
        for (int k = 0; k < 49; ++k) {
            const int ring = k == 0 ? 0 : k < 9 ? 1 : k < 25 ? 2 : 3;
            const int side = 2 * ring + 1, first = (side - 2) * (side - 2);
            const int idx = k - (ring == 0 ? 0 : first);
            int ox = 0, oz = 0;
            if (ring > 0) {
                const int per = 2 * ring;   // cells per edge, walking the ring
                const int edge = idx / per, off = idx % per;
                ox = edge == 0 ? -ring + off : edge == 1 ? ring : edge == 2 ? ring - off : -ring;
                oz = edge == 0 ? -ring : edge == 1 ? -ring + off : edge == 2 ? ring : ring - off;
            }
            const AIFloat3 c = AirLayout::Offset(centre, f, float(ox) * 96.0f, float(oz) * 96.0f);
            if (!AirLayout::Inside(c, AiMax(ha, hl)) || aiTerrainMgr.IsZoneAlly(c)) continue;
            const int zone = aiTerrainMgr.ReserveZone(c, f, ha, hl, false);
            if (zone <= 0) continue;
            const int group = aiTerrainMgr.LayBand(zone, nano, AirLayout::Offset(c, f, 0.0f, bl), f, cols, rows, 0, false, true, false, 0);
            if (group <= 0 || aiTerrainMgr.GetGroupCount(group, false) < minSlots) {
                if (group > 0) aiTerrainMgr.ReleaseGroup(group);
                aiTerrainMgr.ReleaseZone(zone);
                continue;
            }
            Block b;
            b.key = BlockPrefix() + blocks.length();
            b.zone = zone; b.group = group; b.facing = f; b.centre = c; b.site = true;
            CCircuitDef@ afus = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
            if (afus !is null) b.afusSlot = aiTerrainMgr.PackNearGroup(zone, afus, group, f, c, 0.0f, 0.0f, 0);
            blocks.insertLast(b);
            SaveBlock(b);
            IndexBlocks();
            GenericHelpers::LogUtil("[AIR][EcoSite] block " + b.key + " over the T1 energy field at " + int(c.x) + "," + int(c.z)
                + " zone=" + zone + " turrets=" + aiTerrainMgr.GetGroupCount(group, false) + " afusSlot=" + b.afusSlot
                + " after " + ((ai.frame - siteFrame) / SECOND) + " s", 1);
            return b;
        }
        return null;
    }
    // Mode 3: add the cells reclaim has freed to the site block, turret band included.
    void GrowSiteBlock()
    {
        if (WindMode() != 3 || ai.frame - siteGrowFrame < 10 * SECOND) return;
        siteGrowFrame = ai.frame;
        CCircuitDef@ nano = BlockNano();
        if (nano is null) return;
        const int cols = AiMax(1, Global::RoleSettings::Air::EcoBlockTurretColumns);
        const int rows = AiMax(1, Global::RoleSettings::Air::EcoBlockTurretRows);
        float ha, hl, ba, bl;
        BlockHalves(cols, rows, AiMax(64.0f, Global::RoleSettings::Air::EcoBlockHaloElmos), ha, hl, ba, bl);
        for (uint i = 0; i < blocks.length(); ++i) {
            Block@ b = blocks[i];
            if (!b.site || b.extra.length() >= 16) continue;
            if (SiteClutter() == 0 && aiTerrainMgr.GetGroupCount(b.group, false) >= cols * rows) { siteGivenUp = true; return; }
            const int zone = aiTerrainMgr.ReserveZone(b.centre, b.facing, ha, hl, false);
            if (zone <= 0) continue;
            const int before = aiTerrainMgr.GetGroupCount(b.group, false);
            aiTerrainMgr.LayBand(zone, nano, AirLayout::Offset(b.centre, b.facing, 0.0f, bl), b.facing, cols, rows, 0, false, true, false, b.group);
            b.extra.insertLast(zone);
            SaveBlock(b);
            IndexBlocks();
            GenericHelpers::LogUtil("[AIR][EcoSite] " + b.key + " grew: zone " + zone + " turrets " + before + " -> "
                + aiTerrainMgr.GetGroupCount(b.group, false) + ", T1 energy left in the site " + SiteClutter(), 1);
        }
    }
    int siteLogFrame = -100000;
    // A wind slot whose turbine is gone keeps its persistent 3x3 zone, and the block's zone
    // cannot take those cells: release the site's empty wind slots. O(wind slots).
    void ReleaseSiteWindSlots()
    {
        for (uint c = 0; c < AirLayout::windClusters.length(); ++c)
            for (uint s = 0; s < AirLayout::windClusters[c].slots.length(); ++s) {
                const int slot = AirLayout::windClusters[c].slots[s];
                if (aiTerrainMgr.GetReservationState(slot) == 0 && aiTerrainMgr.GetReservationUnit(slot) is null
                    && InSite(aiTerrainMgr.GetReservationPos(slot))) aiTerrainMgr.ReleasePersistentBuilding(slot);
            }
    }
    // Called from PlanBlocks every 5 s in modes 1-3; true when it used the tick.
    bool PlanSite()
    {
        const int mode = WindMode();
        if (siteState == 2) { GrowSiteBlock(); return false; }
        if (siteState == 0) {
            // Modes 1 and 2 wait for reclaim, which starts with the first completed reactor.
            if (mode != 3 && !AirEconomy::HasReactor()) return false;
            if (!ChooseSite()) {
                if (ai.frame >= (Global::RoleSettings::Air::EcoBlockFirstSeconds + 600) * SECOND) { siteState = 2; siteGivenUp = true; }
                return false;
            }
            siteState = 1; siteFrame = ai.frame;
        }
        // Played (Glitters mode 3): the site was chosen at 8 minutes, nothing reclaims before
        // the first reactor, and the 300 s wait ran out first. The wait counts from the reactor.
        if (!AirEconomy::HasReactor()) siteFrame = ai.frame;
        ReleaseSiteWindSlots();
        const int clutter = SiteClutter();
        if (ai.frame - siteLogFrame >= 60 * SECOND) {
            siteLogFrame = ai.frame;
            GenericHelpers::LogUtil("[AIR][EcoSite] clearing: " + clutter + " T1 energy left in the site, "
                + ((ai.frame - siteFrame) / SECOND) + " s since the first reactor", 1);
        }
        const bool waited = ai.frame - siteFrame >= Global::RoleSettings::Air::EcoBlockSiteWaitSeconds * SECOND;
        const int cols = AiMax(1, Global::RoleSettings::Air::EcoBlockTurretColumns);
        if (mode == 3) {
            Block@ b = ReserveBlockAt(site, 1);
            if (b !is null || waited) { siteState = 2; if (b is null) siteGivenUp = true; }
            return b !is null;
        }
        // Played (Glitters mode 1): 10 of 15 site structures were reclaimed in 300 s; the last
        // few wait on the energy margin. EcoBlockSiteLeftover of them may stay as holes.
        if (clutter > Global::RoleSettings::Air::EcoBlockSiteLeftover && !waited) return mode == 1;
        Block@ b = ReserveBlockAt(site, cols);
        siteState = 2;
        if (b is null) {
            siteGivenUp = true;
            GenericHelpers::LogUtil("[AIR][EcoSite] no block fits the cleared site (" + clutter + " T1 energy left); ordinary blocks", 1);
        }
        return b !is null;
    }
    // ------------------------------------------------------------------------
    // Owner 2026-12-04 (pad v13, Air::EcoPadV13): the pad's ground funds the pad. Its AFUS and converter bays
    // are held only a few ahead of construction (native RestoreAirEcoPad); AIR's transitory wind, solar,
    // advanced solar and T1 converters go onto the open bays meanwhile, farthest bays first, inside the pad's
    // own zone (ReserveInZone: FRONT and TECH never may, AIR's ordinary placements never do). Reclaim takes
    // structures on the pad first (ReclaimFirst), still under its energy-margin rules; a transitory slot is
    // released once its structure is gone, and the bay is re-taken for the pad. Allied structures on a
    // clearable site are asked for with Team::AllyClear key "ap.<team>.<site>" (GantryFrontKind: no mex,
    // fusion or AFUS).
    // Cost: PlaceTransit reads <= 184 stored sites and tries <= ~16 ReserveInZone per site it can reach, at
    // most once per 3 s per builder kind when nothing fits; TickTransit every 5 s is O(transit + owned + 3).
    // ------------------------------------------------------------------------
    array<int> transit;          // transitory slot ids on the pad
    array<bool> transitBuilt;    // its structure was seen standing
    array<int> transitSince;     // frame it was reserved (or loaded)
    int transitRetry = 0;
    int padClutter = 0;          // own T1 energy standing on the pad (TickTransit)
    bool transitLoaded = false;
    const string TRANSIT = "air.pad13.transit";
    void LeaveTransit() { transit.resize(0); transitBuilt.resize(0); transitSince.resize(0); transitRetry = 0; padClutter = 0; transitLoaded = false; }
    void SaveTransit()
    {
        aiTerrainMgr.SetLayoutInt(TRANSIT + ".count", int(transit.length()));
        for (uint i = 0; i < transit.length(); ++i) aiTerrainMgr.SetLayoutInt(TRANSIT + "." + i, transit[i]);
    }
    void LoadTransit()
    {
        if (transitLoaded) return;
        transitLoaded = true;
        transit.resize(0); transitBuilt.resize(0); transitSince.resize(0);
        const int n = AiMin(aiTerrainMgr.GetLayoutInt(TRANSIT + ".count", 0), 128);
        for (int i = 0; i < n; ++i) {
            transit.insertLast(aiTerrainMgr.GetLayoutInt(TRANSIT + "." + i, -1));
            transitBuilt.insertLast(false); transitSince.insertLast(ai.frame);
        }
    }
    bool PadV13Clearing() { return PadV13() && PadActive() && padClutter > 0; }
    bool OnPadV13(const AIFloat3 &in p)
    {
        if (!PadV13() || !PadActive()) return false;
        const float x1 = float(aiTerrainMgr.GetLayoutInt(PAD + ".minX", 0)) * 16.0f, z1 = float(aiTerrainMgr.GetLayoutInt(PAD + ".minZ", 0)) * 16.0f;
        const float x2 = float(aiTerrainMgr.GetLayoutInt(PAD + ".maxX", 0)) * 16.0f, z2 = float(aiTerrainMgr.GetLayoutInt(PAD + ".maxZ", 0)) * 16.0f;
        return x2 > x1 && p.x >= x1 && p.x <= x2 && p.z >= z1 && p.z <= z2;
    }
    CCircuitDef@ SiteDef(int family)
    {
        const string side = Global::AISettings::Side;
        return family == 0 ? BlockNano() : family == 1 ? ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side))
            : ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(side));
    }
    IUnitTask@ PlaceTransit(CCircuitUnit@ u, CCircuitDef@ d, Task::BuildType type, Task::Priority priority)
    {
        if (!PadV13() || !PadActive() || u is null || d is null || !IsT1Energy(d) || ai.frame < transitRetry) return null;
        LoadTransit();
        if (int(transit.length()) >= Global::RoleSettings::Air::EcoPadV13TransitSlots) return null;
        const int n = aiTerrainMgr.GetLayoutInt(PAD + ".sites", 0);
        const int f = aiTerrainMgr.GetLayoutInt(PAD + ".facing", 0);
        const bool odd = (f & 1) == 1;
        const AIFloat3 here = u.GetPos(ai.frame);
        const float r = Global::RoleSettings::Air::EcoPadV13TransitRadius;
        const float w = float(odd ? d.GetFootprintZ() : d.GetFootprintX()) * 16.0f, h = float(odd ? d.GetFootprintX() : d.GetFootprintZ()) * 16.0f;
        const float reach = u.circuitDef.GetBuildDistance();
        // Farthest bays first: the pad builds from its first sites outward, so the transitory eco stands longest
        // where the pad comes last.
        for (int i = n - 1; i >= 0; --i) {
            AIFloat3 c;
            int slot, zone;
            const int code = aiTerrainMgr.AirEcoPadSite(PAD, i, c, slot, zone, null);
            if (code < 0 || (code & 3) == 0 || zone <= 0) continue;
            CCircuitDef@ bay = SiteDef(code & 3);
            if (bay is null || MapHelpers::SqDist(here, c) > r * r) continue;
            aiTerrainMgr.AirEcoPadSite(PAD, i, c, slot, zone, bay);
            if (slot >= 0 || !aiTerrainMgr.CanReachAt(u, c, reach + 64.0f)) continue;
            const float fx = float(odd ? bay.GetFootprintZ() : bay.GetFootprintX()) * 16.0f;
            const float fz = float(odd ? bay.GetFootprintX() : bay.GetFootprintZ()) * 16.0f;
            const int nx = AiMax(1, int(fx / w)), nz = AiMax(1, int(fz / h));
            for (int iz = 0; iz < nz; ++iz) for (int ix = 0; ix < nx; ++ix) {
                const AIFloat3 p(c.x - fx * 0.5f + (float(ix) + 0.5f) * w, 0.0f, c.z - fz * 0.5f + (float(iz) + 0.5f) * h);
                const int id = aiTerrainMgr.ReserveInZone(d, p, f, zone, 0);
                if (id < 0) continue;
                IUnitTask@ task = AirLayout::Pinned(type, priority, d, id);
                if (task is null) { aiTerrainMgr.ReleaseReservation(id); continue; }
                transit.insertLast(id); transitBuilt.insertLast(false); transitSince.insertLast(ai.frame);
                SaveTransit();
                GenericHelpers::LogUtil("[AIR][Pad13] transitory " + d.GetName() + " slot=" + id + " on site " + i
                    + " (" + ((code & 3) == 1 ? "afus" : "converter") + " bay) at " + int(p.x) + "," + int(p.z) + " builder=" + u.id
                    + " transit=" + transit.length(), 1);
                return task;
            }
        }
        transitRetry = ai.frame + 3 * SECOND;
        return null;
    }
    // Every 5 s from PlanBlocks: drop transitory slots whose structure is gone (reclaimed or lost) or never came,
    // count the T1 energy still standing on the pad, ask allies for the next clearable sites, re-take bays.
    void TickTransit()
    {
        LoadTransit();
        bool changed = false;
        for (int i = int(transit.length()) - 1; i >= 0; --i) {
            const int id = transit[i];
            const int st = aiTerrainMgr.GetReservationState(id);
            bool drop = st < 0;
            if (!drop) {
                CCircuitUnit@ occupant = aiTerrainMgr.GetReservationUnit(id);
                if (occupant !is null) { transitBuilt[i] = true; continue; }
                drop = transitBuilt[i] || st == 2 || st == 4 || (st == 0 && ai.frame - transitSince[i] > 180 * SECOND);
                if (drop) aiTerrainMgr.ReleaseReservation(id);
            }
            if (!drop) continue;
            transit.removeAt(i); transitBuilt.removeAt(i); transitSince.removeAt(i);
            changed = true;
        }
        if (changed) SaveTransit();
        padClutter = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && IsT1Energy(u.circuitDef) && u.GetBuildProgress() >= 1.0f && OnPadV13(u.GetPos(ai.frame))) ++padClutter;
        }
        // Allied blockers: the first three clearable sites the pad does not hold yet, in the pad's own order.
        const int n = aiTerrainMgr.GetLayoutInt(PAD + ".sites", 0);
        int asked = 0;
        for (int i = 0; i < n && asked < 3; ++i) {
            AIFloat3 c;
            int slot, zone;
            const int code = aiTerrainMgr.AirEcoPadSite(PAD, i, c, slot, zone, null);
            if (code < 0 || (code & 4) == 0) continue;
            CCircuitDef@ bay = SiteDef(code & 3);
            if (bay is null) continue;
            aiTerrainMgr.AirEcoPadSite(PAD, i, c, slot, zone, bay);
            if (slot >= 0 || zone > 0) continue;   // an allied structure stood there: its site zone is still deferred
            ++asked;
            const float half = float(AiMax(bay.GetFootprintX(), bay.GetFootprintZ())) * 8.0f;
            Team::AllyClear::Hold("ap." + ai.teamId + "." + i, c, half, half);
        }
    }
    // Reactor and converter sites of the v13 pad that hold no bay yet. O(sites) native reads.
    int PadV13OpenBays()
    {
        const int n = aiTerrainMgr.GetLayoutInt(PAD + ".sites", 0);
        int open = 0;
        for (int i = 0; i < n; ++i) {
            AIFloat3 c;
            int slot, zone;
            const int code = aiTerrainMgr.AirEcoPadSite(PAD, i, c, slot, zone, null);
            if (code < 0 || (code & 3) == 0) continue;
            CCircuitDef@ bay = SiteDef(code & 3);
            if (bay is null) continue;
            aiTerrainMgr.AirEcoPadSite(PAD, i, c, slot, zone, bay);
            if (slot < 0) ++open;
        }
        return open;
    }
    void RestorePadV13()
    {
        TickTransit();
        CCircuitDef@ nano = SiteDef(0), afus = SiteDef(1), conv = SiteDef(2);
        if (nano is null || afus is null || conv is null) return;
        aiTerrainMgr.RestoreAirEcoPad(PAD, nano, afus, conv, Global::RoleSettings::Air::EcoPadV13RestoreBudget,
            Global::RoleSettings::Air::EcoPadV13ReactorLead, Global::RoleSettings::Air::EcoPadV13ConverterLead);
    }
    void AuditBlockReactors()
    {
        CCircuitDef@ nano = BlockNano();
        if (nano is null) return;
        for (int i = int(fallbackTasks.length()) - 1; i >= 0; --i)
            if (fallbackTasks[i] is null || fallbackTasks[i].IsDead()) fallbackTasks.removeAt(i);
        for (uint i = 0; i < AirBuild::projects.length(); ++i) {
            IBuilderTask@ t = cast<IBuilderTask>(AirBuild::projects[i]);
            if (t is null || t.IsDead() || t.target !is null || t.buildDef is null
                || t.GetBuildType() != int(Task::BuildType::ENERGY) || !AirBuild::IsReactor(t.buildDef)) continue;
            if (fallbackTasks.findByRef(AirBuild::projects[i]) >= 0) continue;
            const AIFloat3 at = t.GetBuildPos();
            bool supported = false;
            for (uint b = 0; b < blocks.length() && !supported; ++b)
                supported = aiTerrainMgr.CountGroupSlotsWithin(blocks[b].group, at, nano.GetBuildDistance()) > 0;
            if (!supported) Invariants::Violation("INV-203", t.buildDef.GetName(),
                "AIR reactor order is not within turret reach of an economy block");
        }
    }
}
