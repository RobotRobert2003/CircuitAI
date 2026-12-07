// Trapped constructor airlift (owner 2026-12-06). Included by ferry.as.
/******************************************************************************

TRAPPED CONSTRUCTOR AIRLIFT

Scylla and Charybdis 2026-12-06, TECH (team 8): two Advanced Construction Bots
(legack 22326 and 26894) stood in a pocket of their own converter block for
minutes. Every build order failed its move ("EXP: move failed ... a radial move
of 256 follows"), the native radial nudge only shuffled them inside the pocket,
and the converter seat's work stopped. A light transport (Aeolus / leglts for
Legion) sat idle at the base the whole time.

This lifts such a constructor out with an idle light transport, one at a time,
and sets it down nearby on open ground outside the pocket, where its next task
can reach its site.

Trapped = all three, measured on a ScanSeconds cadence:
  - it stayed within TrappedRadius of one spot for TrappedSeconds,
  - its build task's site was out of build reach on TrappedFarChecks scans
    (a builder that works in reach, or whose structure is going up, resets it),
  - it is an ordinary mobile ground builder: not a commander, a ferry gift,
    a player-controlled unit or this airlift's own cargo.

Carrier = an own light transport whose CFerryTask is idle. The constructor
ferry's transport only while the ferry has no run and no queue: gifts keep
priority, and the ferry waits for a rescue run (HeavyTransport::Busy).

The run is a routed CFerryTask run with a single drop point, so the native
lands it within 64 elmos of that point (the plain SetCargo searches 320 and
unloads anywhere in 256, which could put it straight back in the pocket). The
drop is the most open ring point (BuildableFraction, structures and reserved
slots count as blocked) at TrappedDropRings from the constructor, nearest
first, at least TrappedMinDrop away.

Cost: builder index maintained on add/remove; one O(B) pass every ScanSeconds
(B = own mobile builders, tens), skipped while no light transport is owned;
a drop search of at most 8 x rings BuildableFraction calls per rescue; one
CFerryTask poll per second while a run is active. No per-frame work.

******************************************************************************/
namespace Team {
namespace TrappedLift {

    class Watch {
        int id;
        AIFloat3 anchor;
        int anchorFrame;
        int farChecks;
        int targetId;
        float lastProgress;
        int cooldownUntil;
        int lifts;
        Watch(int i, const AIFloat3 &in p) { id = i; anchor = p; anchorFrame = ai.frame; farChecks = 0;
            targetId = -1; lastProgress = -1.0f; cooldownUntil = -1; lifts = 0; }
    }

    array<Watch@> watches;          // own mobile ground builders
    dictionary watchIndex;          // id -> Watch@
    array<int> carriers;            // own light transports
    int nextScan = 0;

    // The run in flight
    int cargoId = -1;
    int carrierId = -1;
    int runStart = -1;
    AIFloat3 trapPos;
    AIFloat3 dropPos;

    bool Enabled()
    {
        return Global::Ferry::Enabled && Global::Ferry::TrappedLiftEnabled
            && Global::AISettings::Role != AiRole::AIR;   // AIR's transports are owed to its allies
    }
    bool IsCargo(int id) { return cargoId >= 0 && id == cargoId; }

    // Builder MakeTask gate: our cargo keeps its hold until the drop.
    IUnitTask@ CargoTask(CCircuitUnit@ unit)
    {
        IUnitTask@ current = unit.task;
        if (current !is null && !current.IsDead() && int(current.GetType()) == int(Task::Type::WAIT)) return current;
        return aiBuilderMgr.Enqueue(TaskB::Wait(10 * SECOND));
    }

    /**************************************************************************
     Index maintenance
     **************************************************************************/
    void BuilderAdded(CCircuitUnit@ unit)
    {
        if (unit is null || unit.circuitDef is null) return;
        const CCircuitDef@ d = unit.circuitDef;
        if (!d.IsMobile() || d.IsAbleToFly() || UnitHelpers::IsCommander(d)) return;
        if (watchIndex.exists("" + unit.id)) return;
        Watch@ w = Watch(unit.id, unit.GetPos(ai.frame));
        watches.insertLast(w);
        watchIndex.set("" + unit.id, @w);
    }
    void BuilderRemoved(CCircuitUnit@ unit)
    {
        if (unit is null) return;
        const string key = "" + unit.id;
        if (!watchIndex.exists(key)) return;
        watchIndex.delete(key);
        for (uint i = 0; i < watches.length(); ++i) {
            if (watches[i].id == unit.id) { watches.removeAt(i); break; }
        }
        if (unit.id == cargoId) {
            CFerryTask@ t = Ferry::TaskOf(ai.GetTeamUnit(carrierId));
            if (t !is null && t.GetCargoId() == cargoId) t.Reset();
            GenericHelpers::LogUtil("[TrappedLift] cargo " + cargoId + " lost during the run", 1);
            _Clear();
        }
    }
    void CarrierAdded(CCircuitUnit@ unit)
    {
        if (!Ferry::IsLightTransport(unit) || unit.GetBuildProgress() < 1.0f) return;
        if (carriers.find(unit.id) < 0) carriers.insertLast(unit.id);
    }
    void CarrierRemoved(CCircuitUnit@ unit)
    {
        if (unit is null) return;
        const int i = carriers.find(unit.id);
        if (i >= 0) carriers.removeAt(i);
        if (unit.id == carrierId && cargoId >= 0) {
            CCircuitUnit@ cargo = ai.GetTeamUnit(cargoId);
            GenericHelpers::LogUtil("[TrappedLift] carrier " + carrierId + " lost with cargo " + cargoId, 1);
            _Release(cargo);
            _Clear();
        }
    }

    /**************************************************************************
     Carrier choice
     **************************************************************************/
    bool _Free(int id)
    {
        CCircuitUnit@ u = ai.GetTeamUnit(id);
        CFerryTask@ t = Ferry::TaskOf(u);
        if (t is null || t.GetState() != 0) return false;   // IDLE only
        // Gifts keep the constructor ferry's transport
        if (id == Ferry::transportId && (Ferry::cargoId >= 0 || Ferry::queuedCargo.length() > 0)) return false;
        return true;
    }
    int _FreeCarrier(CCircuitUnit@ cargo)
    {
        for (uint i = 0; i < carriers.length(); ++i) {
            if (!_Free(carriers[i])) continue;
            CFerryTask@ t = Ferry::TaskOf(ai.GetTeamUnit(carriers[i]));
            if (t.CanCarry(cargo.id)) return carriers[i];
        }
        return -1;
    }

    /**************************************************************************
     Drop choice: the most open ring point outside the pocket, nearest first
     **************************************************************************/
    AIFloat3 _Drop(CCircuitUnit@ cargo, const CCircuitDef@ probe, const AIFloat3 &in from)
    {
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        const float minDrop = Global::Ferry::TrappedMinDrop;
        for (uint r = 0; r < Global::Ferry::TrappedDropRings.length(); ++r) {
            const float radius = Global::Ferry::TrappedDropRings[r];
            float bestScore = -1.0f;
            AIFloat3 best(-1.0f, 0.0f, -1.0f);
            for (int k = 0; k < 8; ++k) {
                const float a = float(k) * 0.785398f;   // pi / 4
                const AIFloat3 p(from.x + cos(a) * radius, 0.0f, from.z + sin(a) * radius);
                if (p.x < 64.0f || p.z < 64.0f || p.x > w - 64.0f || p.z > h - 64.0f) continue;
                const float open = (probe is null) ? 1.0f : aiTerrainMgr.BuildableFraction(probe, p, 48.0f, 48.0f, 0);
                if (open < Global::Ferry::TrappedDropOpen || open <= bestScore) continue;
                const AIFloat3 safe = aiTerrainMgr.FindSafeDropSpot(cargo, p, 64.0f,
                    Global::Ferry::DropSurfaceThreat, Global::Ferry::DropAirThreat);
                if (safe.x < 0.0f || MapHelpers::SqDist(safe, from) < minDrop * minDrop) continue;
                bestScore = open;
                best = safe;
            }
            if (best.x >= 0.0f) return best;
        }
        return AIFloat3(-1.0f, 0.0f, -1.0f);
    }

    /**************************************************************************
     Detection
     **************************************************************************/
    // One scan of one builder; true when it is trapped now.
    bool _Trapped(Watch@ w, CCircuitUnit@ u)
    {
        const AIFloat3 pos = u.GetPos(ai.frame);
        const float radius = Global::Ferry::TrappedRadius;
        if (MapHelpers::SqDist(pos, w.anchor) > radius * radius) {
            w.anchor = pos; w.anchorFrame = ai.frame; w.farChecks = 0; w.targetId = -1;
            return false;
        }
        IBuilderTask@ bt = cast<IBuilderTask>(u.task);
        if (bt is null || bt.buildDef is null) return false;
        const AIFloat3 site = bt.GetBuildPos();
        const float reach = u.circuitDef.GetBuildDistance() + Global::Ferry::TrappedSiteMargin;
        const bool far = MapHelpers::SqDist(pos, site) > reach * reach;
        CCircuitUnit@ target = bt.target;
        if (!far && target !is null) {
            // Working in reach and the structure grows: not trapped
            const float progress = target.GetBuildProgress();
            if (target.id == w.targetId && progress > w.lastProgress) {
                w.anchorFrame = ai.frame; w.farChecks = 0;
            }
            w.targetId = target.id; w.lastProgress = progress;
            return false;
        }
        if (far) ++w.farChecks;
        return (ai.frame - w.anchorFrame) >= Global::Ferry::TrappedSeconds * SECOND
            && w.farChecks >= Global::Ferry::TrappedFarChecks;
    }

    void _Scan()
    {
        if (carriers.length() == 0) return;
        Watch@ pick = null;
        CCircuitUnit@ pickUnit = null;
        for (uint i = 0; i < watches.length(); ++i) {
            Watch@ w = watches[i];
            CCircuitUnit@ u = ai.GetTeamUnit(w.id);
            if (u is null || u.GetBuildProgress() < 1.0f) continue;
            if (IsCargo(w.id) || ai.frame < w.cooldownUntil || Ferry::IsGift(w.id)) continue;
            IUnitTask@ t = u.task;
            if (t !is null && (int(t.GetType()) == int(Task::Type::PLAYER) || t.IsExternalControlled())) continue;
            if (_Trapped(w, u) && pick is null && w.lifts < Global::Ferry::TrappedMaxLifts) {
                @pick = w; @pickUnit = u;   // one at a time; the rest keep counting
            }
        }
        if (pick !is null && cargoId < 0) _Start(pick, pickUnit);
    }

    void _Start(Watch@ w, CCircuitUnit@ u)
    {
        const int carrier = _FreeCarrier(u);
        if (carrier < 0) return;   // still trapped next scan; a carrier may free up
        IBuilderTask@ bt = cast<IBuilderTask>(u.task);
        const CCircuitDef@ probe = (bt is null) ? null : bt.buildDef;
        const AIFloat3 from = u.GetPos(ai.frame);
        const AIFloat3 drop = _Drop(u, probe, from);
        if (drop.x < 0.0f) {
            w.cooldownUntil = ai.frame + 30 * SECOND;
            GenericHelpers::LogUtil("[TrappedLift] " + u.circuitDef.GetName() + " " + u.id + " trapped at ("
                + int(from.x) + ", " + int(from.z) + ") but no open safe drop within "
                + int(Global::Ferry::TrappedDropRings[Global::Ferry::TrappedDropRings.length() - 1]) + "; retry in 30 s", 1);
            return;
        }
        CFerryTask@ task = Ferry::TaskOf(ai.GetTeamUnit(carrier));
        array<AIFloat3> route = {drop};
        if (!task.SetCargoRoute(u.id, route, Global::Ferry::DropSurfaceThreat, Global::Ferry::TrappedAirThreat,
            64.0f, 20.0f)) {
            w.cooldownUntil = ai.frame + 30 * SECOND;
            GenericHelpers::LogUtil("[TrappedLift] carrier " + carrier + " refused cargo " + u.id
                + " (no safe flight to it or the drop); retry in 30 s", 1);
            return;
        }
        cargoId = u.id; carrierId = carrier; runStart = ai.frame; trapPos = from; dropPos = drop;
        ++w.lifts;
        GenericHelpers::LogUtil("[TrappedLift] " + u.circuitDef.GetName() + " " + u.id + " trapped at ("
            + int(from.x) + ", " + int(from.z) + ") for " + int((ai.frame - w.anchorFrame) / SECOND)
            + " s (" + w.farChecks + " out-of-reach scans" + (probe is null ? "" : ", building " + probe.GetName())
            + "): carrier " + carrier + " lifts it to (" + int(drop.x) + ", " + int(drop.z) + "), "
            + int(sqrt(MapHelpers::SqDist(from, drop))) + " away, lift " + w.lifts, 1);
    }

    /**************************************************************************
     Run polling
     **************************************************************************/
    void _Release(CCircuitUnit@ cargo)
    {
        if (cargo is null) return;
        IUnitTask@ t = cargo.task;
        if (t !is null && !t.IsDead() && int(t.GetType()) == int(Task::Type::WAIT)) aiBuilderMgr.AbortTask(t);
    }
    void _Clear() { cargoId = -1; carrierId = -1; runStart = -1; }

    void _End(CCircuitUnit@ cargo, CFerryTask@ task, bool reset, int cooldownSeconds, const string &in outcome)
    {
        Watch@ w;
        if (watchIndex.get("" + cargoId, @w) && w !is null) {
            w.cooldownUntil = ai.frame + cooldownSeconds * SECOND;
            if (cargo !is null) w.anchor = cargo.GetPos(ai.frame);
            w.anchorFrame = ai.frame; w.farChecks = 0; w.targetId = -1;
        }
        const AIFloat3 at = (cargo is null) ? trapPos : cargo.GetPos(ai.frame);
        GenericHelpers::LogUtil("[TrappedLift] " + outcome + ": cargo " + cargoId + " carrier " + carrierId
            + " now at (" + int(at.x) + ", " + int(at.z) + "), " + int(sqrt(MapHelpers::SqDist(at, trapPos)))
            + " from the trap, after " + int((ai.frame - runStart) / SECOND) + " s", 1);
        _Release(cargo);
        if (reset && task !is null) task.Reset();
        _Clear();
    }

    void _Poll()
    {
        CCircuitUnit@ cargo = ai.GetTeamUnit(cargoId);
        CFerryTask@ task = Ferry::TaskOf(ai.GetTeamUnit(carrierId));
        if (cargo is null) { if (task !is null && task.GetCargoId() == cargoId) task.Reset(); _Clear(); return; }
        if (task is null) { _End(cargo, null, false, 30, "carrier gone"); return; }
        const int st = task.GetState();
        if (task.GetCargoId() != cargoId && st != Ferry::StateDone && st != Ferry::StateFailed) {
            // Another owner reused the transport after a terminal state; ours is over
            _End(cargo, null, false, 30, "carrier taken");
            return;
        }
        if (st == Ferry::StateDone) { _End(cargo, task, true, Global::Ferry::TrappedCooldownSeconds, "set down"); return; }
        if (st == Ferry::StateFailed) { _End(cargo, task, true, 60, "run failed"); return; }
        if (st == Ferry::StateToCargo && ai.frame - runStart > Global::Ferry::TrappedRunSeconds * SECOND) {
            _End(cargo, task, true, 60, "no pickup in time");
        }
    }

    // Ferry::Update, once a second
    void Update()
    {
        if (!Enabled()) return;
        if (cargoId >= 0) _Poll();
        if (ai.frame < nextScan) return;
        nextScan = ai.frame + Global::Ferry::TrappedScanSeconds * SECOND;
        _Scan();
    }

}  // namespace TrappedLift
}  // namespace Team
