// Trapped commander airlift (owner 2026-12-07). Included by ferry.as.
/******************************************************************************

TRAPPED COMMANDER AIRLIFT

Owner 2026-12-07 (AI 10 = team 10, FRONT, Cortex Commander 19702): the
commander's front deployment stalled every 10 s for minutes ("[CommanderFront]
stalled yield", then a short assist and a new deploy to the same front) - its
moves kept failing and it never got anywhere.

The owner's design:
  1. after 20 s of the commander's movement failing, the FRONT decides its
     commander is trapped;
  2. it asks an AIR ally for a heavy transport (Osprey armhvytrans, Hephaestus
     corhvytrans, Hippotes legatrans - only a heavy transport lifts a
     commander: the light ones carry mass <= 750, a commander weighs 2700);
  3. AIR builds one and trades it to that FRONT - unless AIR is in the middle
     of an air emergency, when it waits and builds it once the emergency ends;
  4. the heavy transport picks the commander up and drops it a short distance
     away, retrying up to TrappedCommanderDropRetries times if a drop fails.

Detection is native (CCommanderController::MoveFailSeconds): the seconds since
the commander's moves began failing within 96 elmos of one spot (an engine
move-failed event, a deploy stall or a detour that gave up), cleared when it
leaves that spot or no failure came for 15 s.

Request: the existing ferry protocol, "barbferry|req|x|z|heavy|rescue" to the
nearest AIR whose side has a heavy transport. "rescue" makes AIR fly it to the
commander (not the requester's start), queue it ahead of ordinary requests,
and hold the order while its air emergency lasts (ferry.as).

Run: a routed CFerryTask run with one drop point (the native lands it within
64 elmos of it). While the run lasts the native commander controller is held
(CommanderLiftHold, renewed every second, so a stopped script lets it go within
5 s) and the builder MakeTask gate keeps the ferry's hold. The drop is the most
open ring point (BuildableFraction: structures and reserved slots count as
blocked) at TrappedCommanderDropRings, from which the commander can walk to its
front goal (or our start), nearest the goal first, never a point already tried.

A drop that fails (run failed, or done with the commander still at the trap)
is retried with the next drop point, TrappedCommanderDropRetries times. Then the
rescue gives up for TrappedCommanderCooldownSeconds. The heavy transport stays
with this FRONT (held at its start) for the next rescue.

AIR (owner 2026-12-12, Eight Horses: AI 8 = AIR team 8, its commander stuck
among its own turrets): AIR runs the same watch on its own commander
(TrappedCommanderAirSelf). It asks nobody: once trapped, its own T1 air plant
builds one heavy transport (FactoryTask, before every other factory order but
after an air emergency, RescueWaitsForAirEmergency), OwnAdded claims it ahead
of the ferry's obligations to other teams, and the run is the FRONT's. The drop
is walked on to our start (the air plants) rather than a front goal. The
transport stays as AIR's standby carrier, parked at our start.

A drop is never another pocket: at most TrappedCommanderDropWalledMax of its
8 sides walled (16 BuildableFraction calls per candidate that passed the
cheaper tests, at most 24 candidates, once per drop search).

Cost: one native O(1) query per second while idle; a drop search of at most
8 x rings BuildableFraction/CanTraverse calls per drop; one CFerryTask poll per
second while a run is active. Messages: one request per trap (re-sent after
TrappedCommanderRequestSeconds with no transport); AIR sends none. AIR's
factory hook is O(1) per factory poll (a stage test) until it is trapped. No
per-frame work.

******************************************************************************/
namespace Team {
namespace TrappedCommander {

    const int Idle = 0;          // watching the commander's movement clock
    const int NeedCarrier = 1;   // trapped; waiting for our heavy transport
    const int Lifting = 2;       // a run is in flight

    array<int> carriers;         // own finished heavy transports
    array<int> parked;           // carriers whose CFerryTask holds at our start (applied once a task exists)
    int stage = Idle;
    int cmdId = -1;
    AIFloat3 trapPos;
    int trapFrame = -1;
    int carrierId = -1;
    int runStart = -1;
    AIFloat3 dropPos;
    int retries = 0;             // failed drops of this rescue
    array<AIFloat3> triedDrops;
    int cooldownUntil = -1;
    AIFloat3 lastLiftTrap(-1, 0, -1);   // the trap of our last set-down
    int lastLiftFrame = -1;
    int nextTry = -1;            // drop search retry (no open drop found)
    int requestedProvider = -1;
    int requestFrame = -1;
    bool noProviderLogged = false;
    // AIR (owner 2026-12-12): its own heavy transport. Kept across _Clear: a
    // transport ordered for a commander that then walked out is still claimed,
    // as the standby carrier for the next rescue.
    int ownOrderFrame = -1;      // our recruit order, until its unit exists
    int ownBuiltId = -1;         // that unit, until it is finished and a carrier
    bool ownWaitLogged = false;

    bool _Air() { return Global::AISettings::Role == AiRole::AIR; }
    bool Enabled()
    {
        if (!Global::Ferry::Enabled || !Global::Ferry::TrappedCommanderEnabled) return false;
        return Global::AISettings::Role == AiRole::FRONT || (_Air() && Global::Ferry::TrappedCommanderAirSelf);
    }
    bool IsCargo(int id) { return stage == Lifting && id == cmdId; }

    /**************************************************************************
     Carriers
     **************************************************************************/
    void CarrierAdded(CCircuitUnit@ unit)
    {
        if (!Enabled() || !Ferry::IsHeavyTransport(unit) || unit.GetBuildProgress() < 1.0f) return;
        if (carriers.find(unit.id) >= 0) return;
        carriers.insertLast(unit.id);
        GenericHelpers::LogUtil("[TrappedCommander] heavy transport " + unit.circuitDef.GetName() + " " + unit.id
            + " received" + (stage == NeedCarrier ? " for commander " + cmdId : ", held for the next rescue"), 1);
    }
    void CarrierRemoved(CCircuitUnit@ unit)
    {
        if (unit is null) return;
        if (unit.id == ownBuiltId) ownBuiltId = -1;   // AIR: lost before or after it finished
        const int i = carriers.find(unit.id);
        if (i >= 0) carriers.removeAt(i);
        const int j = parked.find(unit.id);
        if (j >= 0) parked.removeAt(j);
        if (unit.id == carrierId && stage == Lifting) {
            GenericHelpers::LogUtil("[TrappedCommander] heavy transport " + carrierId + " lost during the run of commander "
                + cmdId, 1);
            _Unhold();
            carrierId = -1; runStart = -1;
            stage = NeedCarrier;   // still trapped unless the clock says otherwise; ask again
            requestFrame = -1;
        }
    }
    void CommanderRemoved(CCircuitUnit@ unit)
    {
        if (unit is null || unit.id != cmdId) return;
        GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " lost; rescue ended", 1);
        if (stage == Lifting) {
            CFerryTask@ t = Ferry::TaskOf(ai.GetTeamUnit(carrierId));
            if (t !is null && t.GetCargoId() == cmdId) t.Reset();
        }
        _CancelRequest();
        _Clear(0);
    }
    int _FreeCarrier(CCircuitUnit@ cargo)
    {
        for (uint i = 0; i < carriers.length(); ++i) {
            CFerryTask@ t = Ferry::TaskOf(ai.GetTeamUnit(carriers[i]));
            if (t is null) continue;
            const int st = t.GetState();
            if (st != 0 && st != Ferry::StateDone && st != Ferry::StateFailed) continue;
            if (st != 0) t.Reset();
            if (t.CanCarry(cargo.id)) return carriers[i];
        }
        return -1;
    }

    /**************************************************************************
     Request a heavy transport from the nearest AIR that can build one
     **************************************************************************/
    void _Request(CCircuitUnit@ cmd)
    {
        if (requestFrame >= 0 && ai.frame - requestFrame < Global::Ferry::TrappedCommanderRequestSeconds * SECOND) return;
        array<Team::Roster::Entry@>@ providers = Team::Roster::WithRole(AiRole::AIR);
        int provider = -1;
        float nearest = 1e30f;
        for (uint i = 0; i < providers.length(); ++i) {
            string name;
            if (!Global::Ferry::HeavyTransportBySide.get(providers[i].side, name) || ai.GetCircuitDef(name) is null) continue;
            const float d = MapHelpers::SqDist(trapPos, providers[i].startPos);
            if (d < nearest || (d == nearest && providers[i].teamId < provider)) { nearest = d; provider = providers[i].teamId; }
        }
        if (provider < 0) {
            if (!noProviderLogged) {
                noProviderLogged = true;
                GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " trapped but no AIR ally can build a heavy transport", 1);
            }
            return;
        }
        if (requestedProvider >= 0 && requestedProvider != provider) _CancelRequest();
        requestedProvider = provider;
        requestFrame = ai.frame;
        const AIFloat3 at = cmd.GetPos(ai.frame);
        AiSendMessage(Ferry::MSG + "|req|" + int(at.x) + "|" + int(at.z) + "|heavy|rescue", provider);
        GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " trapped at (" + int(trapPos.x) + ", "
            + int(trapPos.z) + "): heavy transport requested from AIR team " + provider, 1);
    }
    void _CancelRequest()
    {
        if (requestedProvider < 0) return;
        AiSendMessage(Ferry::MSG + "|cancel|heavy", requestedProvider);
        requestedProvider = -1;
        requestFrame = -1;
    }

    /**************************************************************************
     AIR (owner 2026-12-12): our own heavy transport for our own commander
     **************************************************************************/
    string _OwnCarrierName()
    {
        string name;
        if (!Global::Ferry::HeavyTransportBySide.get(Global::AISettings::Side, name)) return "";
        return name;
    }
    // Factory::AiMakeTask, AIR, ahead of the ferry's obligations. O(1) unless an
    // order timed out (then one scan of our units for its unfinished frame).
    IUnitTask@ FactoryTask(CCircuitUnit@ factory)
    {
        if (!Enabled() || !_Air() || stage != NeedCarrier || factory is null || factory.circuitDef is null) return null;
        if (carriers.length() > 0 || ownBuiltId >= 0) return null;
        const string name = _OwnCarrierName();
        CCircuitDef@ d = (name.length() == 0) ? null : ai.GetCircuitDef(name);
        if (d is null || !factory.circuitDef.CanBuild(d) || Lifecycle::IsRetiring(factory)) return null;
        if (ownOrderFrame >= 0) {
            if (ai.frame - ownOrderFrame < int(Global::Ferry::OrderTimeoutSeconds) * SECOND) return null;
            // A slow frame is still our order (the ferry's latch, ferry.as FactoryMakeTask)
            array<Id>@ own = ai.GetOwnedUnitIds();
            for (uint i = 0; i < own.length(); ++i) {
                CCircuitUnit@ frame = ai.GetTeamUnit(own[i]);
                if (frame !is null && frame.circuitDef is d && frame.GetBuildProgress() < 1.0f) {
                    ownBuiltId = frame.id; ownOrderFrame = -1;
                    return null;
                }
            }
            GenericHelpers::LogUtil("[TrappedCommander] AIR: own " + name + " order produced nothing in "
                + int(Global::Ferry::OrderTimeoutSeconds) + " s; re-ordering", 1);
            ownOrderFrame = -1;
        }
        if (Global::Ferry::RescueWaitsForAirEmergency && ::AirEmergencyDefense::announced) {
            if (!ownWaitLogged) {
                ownWaitLogged = true;
                GenericHelpers::LogUtil("[TrappedCommander] AIR: own heavy transport for commander " + cmdId
                    + " waits for the air emergency to end", 1);
            }
            return null;
        }
        ownWaitLogged = false;
        // One slot beyond what we own and what is already queued (the ferry may owe an ally one too)
        array<string> one = { name };
        UnitHelpers::BatchApplyUnitCaps(one, UnitDefHelpers::GetUnitDefCount(name) + 1 + aiFactoryMgr.GetPendingRecruitCount(d));
        IUnitTask@ order = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::NOW,
            d, factory.GetPos(ai.frame), 64.0f));
        if (order !is null) {
            ownOrderFrame = ai.frame;
            GenericHelpers::LogUtil("[TrappedCommander] AIR: ordered own " + name + " for commander " + cmdId
                + " trapped at (" + int(trapPos.x) + ", " + int(trapPos.z) + ")", 1);
        }
        return order;
    }
    // Ferry::OnUnitAdded, AIR, before the ferry's obligations claim it: the
    // first heavy transport after our order is ours. True when claimed.
    bool OwnAdded(CCircuitUnit@ unit)
    {
        if (!Enabled() || !_Air() || unit is null || ownOrderFrame < 0 || ownBuiltId >= 0
            || !Ferry::IsHeavyTransport(unit)) return false;
        ownBuiltId = unit.id; ownOrderFrame = -1;
        GenericHelpers::LogUtil("[TrappedCommander] AIR: own heavy transport " + unit.id + " built"
            + (stage == NeedCarrier ? " for commander " + cmdId : ""), 1);
        _OwnFinished();
        return true;
    }
    // Ferry::Update: once our own transport is finished it is a carrier. O(1).
    void _OwnFinished()
    {
        if (ownBuiltId < 0) return;
        CCircuitUnit@ u = ai.GetTeamUnit(ownBuiltId);
        if (u is null) { ownBuiltId = -1; return; }
        if (u.GetBuildProgress() < 1.0f) return;
        CarrierAdded(u);
        ownBuiltId = -1;
        // Close the slot unless the ferry still owes an ally a heavy transport
        if (!(Ferry::requestPending && Ferry::requestHeavy)) {
            array<string> one = { u.circuitDef.GetName() };
            UnitHelpers::BatchApplyUnitCaps(one, 0);
        }
    }

    /**************************************************************************
     Drop choice: the most open ring point the commander can walk on from,
     nearest its goal, never one already tried
     **************************************************************************/
    AIFloat3 _Goal(CCircuitUnit@ cmd)
    {
        if (_Air()) return Global::Map::StartPos;   // AIR's commander works at its air plants
        // DescribeCommanderFront: frame,mode,screens,screenProgress,bound,goalProgress,home,x,z,...
        array<string>@ f = aiBuilderMgr.DescribeCommanderFront(cmd.id).split(",");
        if (f.length() >= 9) {
            const float x = parseFloat(f[7]), z = parseFloat(f[8]);
            if (x >= 0.0f && z >= 0.0f && x < float(AiTerrainWidth()) && z < float(AiTerrainHeight())) return AIFloat3(x, 0.0f, z);
        }
        return Global::Map::StartPos;
    }
    array<int> dropRejects(6);   // last drop search: edge, built-up, unsafe, near/tried, no walk, pocket
    bool _Tried(const AIFloat3 &in p)
    {
        for (uint i = 0; i < triedDrops.length(); ++i)
            if (MapHelpers::SqDist(triedDrops[i], p) < 128.0f * 128.0f) return true;
        return false;
    }
    AIFloat3 _Drop(CCircuitUnit@ cmd)
    {
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        const CCircuitDef@ probe = ai.GetCircuitDef(UnitHelpers::GetSolarNameForSide(Global::AISettings::Side));
        CCircuitDef@ walker = ai.GetCircuitDef(cmd.circuitDef.GetName());
        const AIFloat3 from = cmd.GetPos(ai.frame);
        const AIFloat3 goal = _Goal(cmd);
        const float minDrop = Global::Ferry::TrappedCommanderMinDrop;
        for (uint i = 0; i < dropRejects.length(); ++i) dropRejects[i] = 0;
        for (uint r = 0; r < Global::Ferry::TrappedCommanderDropRings.length(); ++r) {
            const float radius = Global::Ferry::TrappedCommanderDropRings[r];
            float bestDist = 1e30f;
            AIFloat3 best(-1.0f, 0.0f, -1.0f);
            for (int k = 0; k < 8; ++k) {
                const float a = float(k) * 0.785398f;   // pi / 4
                const AIFloat3 p(from.x + cos(a) * radius, 0.0f, from.z + sin(a) * radius);
                if (p.x < 64.0f || p.z < 64.0f || p.x > w - 64.0f || p.z > h - 64.0f) { ++dropRejects[0]; continue; }
                const float open = (probe is null) ? 1.0f : aiTerrainMgr.BuildableFraction(probe, p, 48.0f, 48.0f, 0);
                if (open < Global::Ferry::TrappedCommanderDropOpen) { ++dropRejects[1]; continue; }
                const AIFloat3 safe = aiTerrainMgr.FindSafeDropSpot(cmd, p, 64.0f,
                    Global::Ferry::DropSurfaceThreat, Global::Ferry::DropAirThreat);
                if (safe.x < 0.0f) { ++dropRejects[2]; continue; }
                if (MapHelpers::SqDist(safe, from) < minDrop * minDrop || _Tried(safe)) { ++dropRejects[3]; continue; }
                // It must be able to walk on from there (terrain areas; structures were the openness test)
                if (walker !is null && !aiTerrainMgr.CanTraverse(walker, safe, goal)
                    && !aiTerrainMgr.CanTraverse(walker, safe, Global::Map::StartPos)) { ++dropRejects[4]; continue; }
                // ... and not into another pocket of structures (owner 2026-12-12: an AIR base's turret field)
                if (_Walled(safe) > Global::Ferry::TrappedCommanderDropWalledMax) { ++dropRejects[5]; continue; }
                const float d = MapHelpers::SqDist(safe, goal);
                if (d < bestDist) { bestDist = d; best = safe; }
            }
            if (best.x >= 0.0f) return best;
        }
        return AIFloat3(-1.0f, 0.0f, -1.0f);
    }

    /**************************************************************************
     The run
     **************************************************************************/
    void _Hold() { aiBuilderMgr.CommanderLiftHold(cmdId, Global::Ferry::TrappedCommanderHoldSeconds * SECOND); }
    void _Unhold()
    {
        if (cmdId < 0) return;
        aiBuilderMgr.CommanderLiftHold(cmdId, 0);
        CCircuitUnit@ cmd = ai.GetTeamUnit(cmdId);
        if (cmd is null) return;
        IUnitTask@ t = cmd.task;
        if (t !is null && !t.IsDead() && int(t.GetType()) == int(Task::Type::WAIT)) aiBuilderMgr.AbortTask(t);
    }
    void _Clear(int cooldownSeconds)
    {
        stage = Idle; cmdId = -1; carrierId = -1; runStart = -1; retries = 0;
        triedDrops.resize(0); nextTry = -1; noProviderLogged = false;
        cooldownUntil = cooldownSeconds > 0 ? ai.frame + cooldownSeconds * SECOND : -1;
    }

    void _Start(CCircuitUnit@ cmd, int carrier)
    {
        const AIFloat3 drop = _Drop(cmd);
        if (drop.x < 0.0f) {
            nextTry = ai.frame + 10 * SECOND;
            GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " at (" + int(trapPos.x) + ", " + int(trapPos.z)
                + "): no open, safe, walkable drop within "
                + int(Global::Ferry::TrappedCommanderDropRings[Global::Ferry::TrappedCommanderDropRings.length() - 1])
                + " (" + triedDrops.length() + " tried; rejected: edge " + dropRejects[0] + ", built-up " + dropRejects[1]
                + ", unsafe " + dropRejects[2] + ", near/tried " + dropRejects[3] + ", no walk " + dropRejects[4]
                + ", pocket " + dropRejects[5] + "); retry in 10 s", 1);
            return;
        }
        CFerryTask@ task = Ferry::TaskOf(ai.GetTeamUnit(carrier));
        array<AIFloat3> route = {drop};
        _Hold();   // before SetCargoRoute: its cargo hold must not be undone by the controller
        if (task is null || !task.SetCargoRoute(cmdId, route, Global::Ferry::DropSurfaceThreat,
            Global::Ferry::TrappedAirThreat, 64.0f, 20.0f)) {
            aiBuilderMgr.CommanderLiftHold(cmdId, 0);
            nextTry = ai.frame + 10 * SECOND;
            GenericHelpers::LogUtil("[TrappedCommander] heavy transport " + carrier + " refused commander " + cmdId
                + " (no safe flight to it or the drop); retry in 10 s", 1);
            return;
        }
        carrierId = carrier; runStart = ai.frame; dropPos = drop; stage = Lifting;
        triedDrops.insertLast(drop);
        GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " trapped at (" + int(trapPos.x) + ", "
            + int(trapPos.z) + "): heavy transport " + carrier + " lifts it to (" + int(drop.x) + ", " + int(drop.z)
            + "), " + int(sqrt(MapHelpers::SqDist(trapPos, drop))) + " away, drop " + (retries + 1)
            + " of " + (Global::Ferry::TrappedCommanderDropRetries + 1), 1);
    }

    // A drop did not take: retry with the next point, or give up
    void _DropFailed(CCircuitUnit@ cmd, CFerryTask@ task, const string &in why)
    {
        const AIFloat3 at = cmd.GetPos(ai.frame);
        if (task !is null) task.Reset();
        _Unhold();
        carrierId = -1; runStart = -1;
        ++retries;
        if (retries > Global::Ferry::TrappedCommanderDropRetries) {
            GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " " + why + " at (" + int(at.x) + ", "
                + int(at.z) + "); gave up after " + retries + " drops, next rescue in "
                + Global::Ferry::TrappedCommanderCooldownSeconds + " s", 1);
            _Clear(Global::Ferry::TrappedCommanderCooldownSeconds);
            return;
        }
        GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " " + why + " at (" + int(at.x) + ", "
            + int(at.z) + "); retry " + retries + " of " + Global::Ferry::TrappedCommanderDropRetries, 1);
        stage = NeedCarrier;
        nextTry = -1;
    }

    void _Poll()
    {
        CCircuitUnit@ cmd = ai.GetTeamUnit(cmdId);
        if (cmd is null) { _Clear(0); return; }
        CFerryTask@ task = Ferry::TaskOf(ai.GetTeamUnit(carrierId));
        if (task is null) { _DropFailed(cmd, null, "lost its transport task"); return; }
        _Hold();
        const int st = task.GetState();
        if (task.GetCargoId() != cmdId && st != Ferry::StateDone && st != Ferry::StateFailed) {
            _DropFailed(cmd, null, "run taken over"); return;
        }
        if (st == Ferry::StateToCargo && ai.frame - runStart > Global::Ferry::TrappedCommanderRunSeconds * SECOND) {
            _DropFailed(cmd, task, "no pickup in " + Global::Ferry::TrappedCommanderRunSeconds + " s"); return;
        }
        if (st != Ferry::StateDone && st != Ferry::StateFailed) return;
        const AIFloat3 at = cmd.GetPos(ai.frame);
        const bool aboard = at.y > aiBattle.Height(at) + 32.0f;   // still hanging under the transport
        const float moved = sqrt(MapHelpers::SqDist(at, trapPos));
        if (!aboard && moved >= Global::Ferry::TrappedCommanderMinDrop * 0.5f) {
            GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " set down at (" + int(at.x) + ", "
                + int(at.z) + "), " + int(moved) + " from the trap (" + int(sqrt(MapHelpers::SqDist(at, dropPos)))
                + " from the drop), after " + int((ai.frame - runStart) / SECOND) + " s"
                + (st == Ferry::StateFailed ? " (run ended early)" : ""), 1);
            lastLiftTrap = trapPos; lastLiftFrame = ai.frame;
            task.Reset();   // home; held at our start for the next rescue
            Ferry::_ApplyHold(carrierId, Global::Map::StartPos, "rescue");
            _Unhold();
            _Clear(Global::Ferry::TrappedCommanderAfterSeconds);
            return;
        }
        _DropFailed(cmd, task, st == Ferry::StateFailed ? "drop failed" : "still at the trap after the run");
    }

    /**************************************************************************
     Ferry::Update, once a second
     **************************************************************************/
    // Directions (of 8) walled by structures, reserved slots or unbuildable
    // ground at 56 or 96 elmos. A commander whose moves fail in the open is
    // crowding (its army, a fight), not trapped (headless 2026-12-07: FRONT
    // commanders fighting at the front at 12-14 min). AI 10's base pocket and
    // the test cage both wall 6-8 directions. 16 BuildableFraction calls,
    // only when the clock has already reached TrappedCommanderSeconds.
    int _Walled(const AIFloat3 &in at)
    {
        const CCircuitDef@ probe = ai.GetCircuitDef(UnitHelpers::GetSolarNameForSide(Global::AISettings::Side));
        if (probe is null) return 8;
        int walled = 0;
        for (int k = 0; k < 8; ++k) {
            const float a = float(k) * 0.785398f;
            for (int r = 0; r < 2; ++r) {
                const float radius = (r == 0) ? 56.0f : 96.0f;
                const AIFloat3 p(at.x + cos(a) * radius, 0.0f, at.z + sin(a) * radius);
                if (aiTerrainMgr.BuildableFraction(probe, p, 16.0f, 16.0f, 0) < 0.5f) { ++walled; break; }
            }
        }
        return walled;
    }

    void _Park()
    {
        // O(carriers), normally 0-1. An idle carrier waits at our start, not over the front.
        for (uint i = 0; i < carriers.length(); ++i) {
            if (parked.find(carriers[i]) >= 0 || (stage == Lifting && carriers[i] == carrierId)) continue;
            if (Ferry::_ApplyHold(carriers[i], Global::Map::StartPos, "rescue standby")) parked.insertLast(carriers[i]);
        }
    }
    void Update()
    {
        if (!Enabled()) return;
        _OwnFinished();   // AIR: O(1), nothing to do without an own transport in the making
        if (stage == Lifting) { _Poll(); return; }
        if (stage == Idle) _Park();
        if (stage == Idle) {
            if (ai.frame < cooldownUntil) return;
            const int id = aiBuilderMgr.FrontCommanderId();
            if (id < 0) return;
            const int failing = aiBuilderMgr.CommanderMoveFailSeconds(id);
            if (failing < Global::Ferry::TrappedCommanderSeconds) return;
            CCircuitUnit@ cmd = ai.GetTeamUnit(id);
            if (cmd is null) return;
            const AIFloat3 here = cmd.GetPos(ai.frame);
            const int walled = _Walled(here);
            if (walled < Global::Ferry::TrappedCommanderWalledMin) {
                GenericHelpers::LogUtil("[TrappedCommander] commander " + id + " moves failed for " + failing
                    + " s at (" + int(here.x) + ", " + int(here.z) + ") but only " + walled
                    + " of 8 sides are walled: crowded, not trapped", 1);
                cooldownUntil = ai.frame + 30 * SECOND;
                return;
            }
            // Walked back into the spot we lifted it from: its own goal leads
            // there, so lifting again only repeats the loop (headless 12-07).
            if (lastLiftFrame >= 0 && ai.frame - lastLiftFrame < Global::Ferry::TrappedCommanderSameSpotSeconds * SECOND
                && MapHelpers::SqDist(here, lastLiftTrap) < 192.0f * 192.0f) {
                GenericHelpers::LogUtil("[TrappedCommander] commander " + id + " stuck again at (" + int(here.x) + ", "
                    + int(here.z) + "), the spot it was lifted from " + int((ai.frame - lastLiftFrame) / SECOND)
                    + " s ago: its goal leads back there; no lift for "
                    + Global::Ferry::TrappedCommanderSameSpotSeconds + " s", 1);
                cooldownUntil = ai.frame + Global::Ferry::TrappedCommanderSameSpotSeconds * SECOND;
                return;
            }
            cmdId = id; trapPos = here; trapFrame = ai.frame; retries = 0;
            triedDrops.resize(0); stage = NeedCarrier; nextTry = -1; requestFrame = -1;
            GenericHelpers::LogUtil("[TrappedCommander] commander " + cmd.circuitDef.GetName() + " " + id
                + " trapped at (" + int(trapPos.x) + ", " + int(trapPos.z) + "): its moves failed for "
                + failing + " s, " + walled + " of 8 sides walled", 1);
        }
        // NeedCarrier
        CCircuitUnit@ cmd = ai.GetTeamUnit(cmdId);
        if (cmd is null) { _CancelRequest(); _Clear(0); return; }
        // Freed itself (walked out) before a transport came: stand down
        if (retries == 0 && aiBuilderMgr.CommanderMoveFailSeconds(cmdId) == 0
            && MapHelpers::SqDist(cmd.GetPos(ai.frame), trapPos) > 192.0f * 192.0f) {
            GenericHelpers::LogUtil("[TrappedCommander] commander " + cmdId + " walked out of the trap on its own", 1);
            _CancelRequest();
            _Clear(30);
            return;
        }
        if (ai.frame < nextTry) return;
        const int carrier = _FreeCarrier(cmd);
        if (carrier >= 0) {
            if (requestedProvider >= 0) { requestedProvider = -1; requestFrame = -1; }   // delivered
            _Start(cmd, carrier);
            return;
        }
        // AIR builds its own (FactoryTask); FRONT asks the nearest AIR
        if (carriers.length() == 0 && !_Air()) _Request(cmd);
    }

}  // namespace TrappedCommander
}  // namespace Team
