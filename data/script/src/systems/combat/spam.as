// Spam: economy-gated mass production of cheap units sent down fixed routes.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../helpers/math/spam_math.as"
#include "../team/roster.as"
#include "../presentation/widget_link.as"
#include "../world/land_route.as"
#include "edge_lanes.as"
#include "edge_porc.as"

/******************************************************************************

SPAM

Units listed as products in Global::Spam::UnitByFactory get their own
behaviour once the economy
clears Global::Spam::MinMetalIncome and MinEnergyIncome (both, sliding 10 s
minimum; deactivation at ReleaseFraction of each so a dip does not flap):

  factories   Every T1 factory in Global::Spam::UnitByFactory a role owns
              produces that unit on repeat and nothing else while spam is
              active (Factory::AiMakeTask asks here first). The income budget
              (LabsWanted) decides how many labs are BUILT for spam, never
              which of the existing labs pump (D-360): a lab left out of the
              budget went on producing the same cheap unit one recruit at a
              time, off repeat and off its lane, each offspring an ordinary
              military task (the owner's FRONT report).
  routes      Each spam factory owns one native CRouteTask (TaskF::Route)
              holding a multi-step route from the factory to the destination.
              Routes of different factories run in parallel lanes: the k-th
              factory is offset sideways by LaneSpacing * (0, +1, -1, +2, ...)
              from the direct line, with two intermediate waypoints so the
              lane is held, not just the end point. Every lane then ends at
              the enemy team's back corner across the map from where it
              ended (AppendEnemyCorner, owner 2026-10-24): an L.
  units       A finished spam unit is assigned to its factory's route task
              from Military::AiMakeTask using the real producer ID (nearest
              live pump only for gifts or a lost producer). Plain move orders
              nothing on the way interrupts the run; the units hold at the
              destination and fire at whatever comes into range.
  focus       The destination is BehindEnemyDistance beyond the current focus
              along the line from our start through it, clamped to the map:
              behind the enemy line and past its radar and LOS when the map
              allows. Actual enemy lobby starts take precedence; map slots
              exclude allied starts/boxes, with a mirrored-start fallback.
              It rotates through
              the enemy spots nearest-first every RefocusMinutes, and
              SetFocus(pos) retargets on demand. Every refocus rebuilds every
              factory route and the route task re-issues it to all units
              already on the field.

Everything here is data on the script side plus one native task type; the
task keeps only unit pointers it is told about through the normal assignment
path and drops them through the normal removal path.

******************************************************************************/
namespace Spam {
    bool active = false;
    int activeSinceFrame = -1;
    dictionary routeByFactory;     // factory id string -> CRouteTask@
    dictionary laneByFactory;      // factory id string -> int lane (0, 1, -1, 2, -2 ...)
    // D-119 (owner: each spam lab correlates to a lane; lanes spaced apart, spread
    // across the active front, straight to the enemy backline): a role may give a
    // factory a SPREAD lane: a line parallel to the axis from our start to the
    // enemy starts, at a sideways place across the front. It replaces the lane
    // number's offset for that factory
    dictionary spreadByFactory;    // factory id string -> float sideways place (elmos from the axis)
    int lanesIssued = 0;
    // D-111 (owner: each factory correlates directly to a lane): a spam unit
    // runs the lane of the factory that built it, for good; the nearest
    // factory only decides at its first sight (it spawns at its factory)
    dictionary producerOf;         // unit id string -> factory id
    int routesVersion = 0;         // bumped whenever any route changes (a role re-applies factory routes)
    dictionary repeatTask;         // factory id -> owned persistent recruit handle
    dictionary factoryVersion;     // route version last installed on factory
    dictionary routedUnits;        // unit id string -> factory id (INV-043)
    int routeCheckFrame = -1;
    int adoptFrame = -100000;
    // Two different points, previously conflated:
    //   focus  - WHERE THE RUN ENDS. An enemy start spot; the destination is
    //            BehindEnemyDistance past it. Rotates on the refocus timer.
    //   front  - WHERE THE RUN GOES THROUGH. The AI's current combat focus
    //            from aiMilitaryMgr.GetCombatFocusPos(): the leader of the
    //            strongest ATTACK squad, else the enemy centroid. Spam is
    //            worth most crossing the fight - vision and decoy targets
    //            where the shooting already is - and only then carrying on
    //            into the backline.
    AIFloat3 focus;
    bool hasFocus = false;
    int focusIdx = 0;
    int lastFocusFrame = -1;
    AIFloat3 front;
    bool hasFront = false;
    // Diagnostics. Activation is one line; everything between activation and a
    // unit actually moving used to be silent, so a game where spam activated
    // and then did nothing (Eight Horses, f=19115: "Activated", no "Route
    // created", ever) could not be told apart from one where no spam factory
    // existed. Both memos log only when the answer changes, so a factory that
    // asks every few seconds produces one line, not hundreds.
    dictionary rejectByFactory;    // factory id string -> last reason logged
    int lastIdleReportFrame = -1;
    // owner, 2026-10-25: the gate must hold ActivateHoldSeconds before spam
    // turns on; a paused TECH pump draws on the bank, idle it is reclaimed
    int fundedSinceFrame = -1;     // frame the inactive gate last became funded, -1 not funded
    int lastFundedLogFrame = -100000;
    dictionary pumpLabs;           // TECH factory id that ran a repeat -> frame idle since paused, -1 busy
    // owner, 2026-10-28: the rez lab (RezReplenish SecondLab) fills in with spam on the lane of the
    // AI's first pump, "repeat order, same calculated path": follower factory id -> lead factory id.
    // A follower gets no spread lane of its own; its units join the lead's route task and its factory
    // route is the lead's lane drawn from the follower. Set by RezReplenish only.
    dictionary laneLead;

    // The lane key a factory's pump runs: the lead's while it lives and has a route, else its own.
    string _LaneKey(const string &in key)
    {
        int lead = -1;
        if (laneLead.getSize() == 0 || !laneLead.get(key, lead)) return key;
        const string lk = "" + lead;
        if (ai.GetTeamUnit(lead) is null || !routeByFactory.exists(lk)) return key;
        return lk;
    }
    array<int> retiredPumps;       // pumps retired for idling, until gone (rule lab.spam.reclaim)

    bool IsEnabled()
    {
        if (SeaCoast::Active()) return false; // lost-sea labs/land army defend their coast
        if (!Global::Spam::Enabled) return false;
        if (Global::Map::LandLocked && !Global::Spam::AllowLandLocked) {
            if (!landLockedReported) {
                landLockedReported = true;
                GenericHelpers::LogUtil("[Spam] Off: this start is land-locked; the T1 factories keep their role logic (Global::Spam::AllowLandLocked)", 1);
            }
            return false;
        }
        return true;
    }
    bool landLockedReported = false;
    bool IsActive() { return active; }

    dictionary spamProducts;
    bool productsReady = false;
    bool IsSpamDef(const CCircuitDef@ d)
    {
        if (d is null) return false;
        if (!productsReady) {
            // Configuration is fixed for this AI instance. Resolve once, then
            // O(1) membership without allocating a factory-key list per unit.
            // JSON "spam" is also a role: the native loader treats colliding
            // attribute names as roles, so testing Attr::SPAM never enrolled
            // Pawns. Use the explicit pump roster; do not capture rezzers that
            // happen to carry the broad combat-role label "spam".
            array<string>@ keys = Global::Spam::UnitByFactory.getKeys();
            for (uint i=0; i<keys.length(); ++i) {
                string name;
                if (Global::Spam::UnitByFactory.get(keys[i],name)) spamProducts.set(name,true);
            }
            productsReady = true;
        }
        return spamProducts.exists(d.GetName());
    }

    // The spam unit a factory produces, "" when the factory is not a spam factory.
    string SpamUnitFor(const CCircuitDef@ facDef)
    {
        if (facDef is null) return "";
        string name = "";
        if (!Global::Spam::UnitByFactory.get(facDef.GetName(), name)) return "";
        return name;
    }

    // Owner 2026-12-08 (TechIslandHover): a hovercraft spam lane from an island hover plant. Hover plants stay
    // out of UnitByFactory (D-038: hovers are ordinary combat units all game); only a plant standing on a site
    // TECH registered pumps, its product named with the site. O(sites) (at most IslandHoverLabs) per lab ask.
    array<AIFloat3> hoverSites;
    array<string> hoverProducts;
    dictionary hoverLabs;          // factory id string -> product, once a plant on a site has asked (kept after it dies)
    void AddHoverSite(const AIFloat3 &in p, const string &in product)
    {
        for (uint i = 0; i < hoverSites.length(); ++i)
            if (MapHelpers::SqDist(hoverSites[i], p) < 64.0f * 64.0f) { hoverProducts[i] = product; return; }
        hoverSites.insertLast(p); hoverProducts.insertLast(product);
    }
    string HoverProductAt(CCircuitUnit@ f)
    {
        if (f is null || f.circuitDef is null || hoverSites.length() == 0 || !UnitHelpers::IsT1HoverPlant(f.circuitDef.GetName())) return "";
        const AIFloat3 p = f.GetPos(ai.frame);
        for (uint i = 0; i < hoverSites.length(); ++i)
            if (MapHelpers::SqDist(hoverSites[i], p) < 192.0f * 192.0f) return hoverProducts[i];
        return "";
    }
    // Live island hover plants of ours: O(registered plants).
    int HoverLabsAlive()
    {
        int n = 0;
        array<string>@ keys = hoverLabs.getKeys();
        for (uint i = 0; i < keys.length(); ++i)
            if (ai.GetTeamUnit(int(parseInt(keys[i]))) !is null) ++n;
        return n;
    }
    bool IsHoverLaneUnit(CCircuitUnit@ u) { return u !is null && hoverLabs.exists("" + u.GetProducerId()); }
    // The spam unit a factory produces: its def's (UnitByFactory), else an island hover plant's scout; "" when neither.
    string ProductOf(CCircuitUnit@ f)
    {
        if (f is null) return "";
        if (EdgeLanes::IsEdgeLab(f)) return EdgeLanes::ProductFor(f.circuitDef);   // a hovercraft edge lab
        const string s = SpamUnitFor(f.circuitDef);
        if (s.length() > 0) return s;
        string h;
        if (hoverLabs.get("" + f.id, h)) return h;
        return HoverProductAt(f);
    }

    /**************************************************************************
     Activation (Main::AiUpdate, every 30 frames).
     **************************************************************************/
    void Update()
    {
        EdgeLanes::Update();   // owner, 2026-10-17: the edge lanes' lab and its repeat
        EdgePorc::Update();    // owner, 2026-10-19: the edge lanes' forward porc
        ReleaseAtLaneEnds();   // owner, 2026-10-20: units at their lane's end go to normal attacks
        CheckRoutedUnits();    // D-111: INV-043, also while spam is paused (its routes still run)
        const float mi = Economy::GetMinMetalIncomeLast10s();
        const float ei = Economy::GetMinEnergyIncomeLast10s();
        const bool funded = IsEnabled() && SpamMath::Funded(mi, ei, aiEconomyMgr.isEnergyEmpty,
            aiEconomyMgr.isMetalFull, aiEconomyMgr.metal.current, Global::Spam::MinMetalIncome,
            Global::Spam::MinEnergyIncome, Global::Spam::FloatMetalIncome, Global::Spam::MinMetalBank,
            active, Global::Spam::ReleaseFraction);
        // Persistent repeats do not re-ask the factory hook on every offspring.
        // The once-a-second policy census owns cancellation; ongoing units keep
        // their MOVE route. Only abort a task still owned by this controller.
        MaintainFactories(funded && aiBuilderMgr.GetWorkerCount() >= Global::Spam::MinWorkers);
        TendPausedPumps();
        if (!IsEnabled()) { active = false; fundedSinceFrame = -1; return; }
        if (!active) {
            if (mi < Global::Spam::MinMetalIncome || ei < Global::Spam::MinEnergyIncome) {
                // Dedicated pressure needs a mature, funded economy; no fusion
                // building is required. Below the gate these units remain normal
                // early raiders. Report the shortfall occasionally so
                // "never activated" is distinguishable from "never evaluated".
                // Level 1, every two minutes: LOG_LEVEL is 1, and "never activated"
                // has to be tellable from "never evaluated" in a game log.
                if (lastIdleReportFrame < 0 || (ai.frame - lastIdleReportFrame) >= 2 * MINUTE) {
                    lastIdleReportFrame = ai.frame;
                    GenericHelpers::LogUtil("[Spam] Idle: mi=" + int(mi) + "/" + int(Global::Spam::MinMetalIncome)
                        + " ei=" + int(ei) + "/" + int(Global::Spam::MinEnergyIncome), 1);
                }
            }
            if (!funded) { fundedSinceFrame = -1; return; }
            if (fundedSinceFrame < 0) {
                fundedSinceFrame = ai.frame;
                if (ai.frame - lastFundedLogFrame >= MINUTE) lastFundedLogFrame = ai.frame;
                if (lastFundedLogFrame == ai.frame) GenericHelpers::LogUtil("[Spam] Funded: mi=" + int(mi) + " ei=" + int(ei) + "; on if it holds "
                    + int(Global::Spam::ActivateHoldSeconds) + " s", 1);
            }
            if (ai.frame - fundedSinceFrame >= int(Global::Spam::ActivateHoldSeconds * SECOND)) {
                fundedSinceFrame = -1;
                active = true;
                activeSinceFrame = ai.frame;
                _EnsureFocus();
                GenericHelpers::LogUtil("[Spam] Activated: mi=" + mi + " ei=" + ei + " focus=(" + int(focus.x) + "," + int(focus.z) + ")", 1);
                WidgetLink::Send("spam", "on|" + int(mi) + "|" + int(ei));
            }
            return;
        }
        if (!funded) {
            active = false;
            GenericHelpers::LogUtil("[Spam] Deactivated: mi=" + mi + " ei=" + ei + "; units on the field keep their routes", 1);
            WidgetLink::Send("spam", "off|" + int(mi) + "|" + int(ei));
            return;
        }
        if (repeatTask.getSize() == 0 && ai.frame % (30 * SECOND) == 0)
            GenericHelpers::LogUtil("[Spam] waiting for eligible pump; workers=" + aiBuilderMgr.GetWorkerCount(), 1);
        AdoptProducedUnits();
        if (lastFocusFrame >= 0 && (ai.frame - lastFocusFrame) >= Global::Spam::RefocusMinutes * MINUTE) {
            NextFocus();
        }
        UpdateFront();
    }

    void AdoptProducedUnits()
    {
        if (routeByFactory.getSize() == 0 || ai.frame - adoptFrame < 5 * SECOND) return;
        adoptFrame = ai.frame;
        // An already-finished raider can be sitting in an ordinary assembling
        // squad when its factory becomes a spam pump. Make the transition once;
        // steady-state routes get no orders from this O(U) census.
        array<int>@ ids = ai.GetOwnedUnitIds();
        int joined = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || !IsSpamDef(u.circuitDef) || u.GetBuildProgress() < 1.0f) continue;
            if (u.task !is null && (u.task.GetType() == int(Task::Type::PLAYER)
                || u.task.GetType() == int(Task::Type::RETREAT) || u.task.IsExternalControlled())) continue;
            IFighterTask@ fight = u.task is null ? null : cast<IFighterTask>(u.task);
            if (fight !is null && cast<CRouteTask>(fight) !is null) continue;
            const string from = (u.task is null) ? "none" : ("" + u.task.GetType() + (fight is null ? "" : "/" + int(fight.GetFightType())));
            IUnitTask@ route = MilitaryMakeTask(u);
            if (route !is null && aiMilitaryMgr.TransferUnit(u, route)) {
                ++joined;
                // which task held a spam unit off its lane (type/fight type); the route
                // task resumes it from where it stands (SetResumeAhead), not its lab
                const AIFloat3 p = u.GetPos(ai.frame);
                GenericHelpers::LogUtil("[SpamAdopt] unit=" + u.id + " def=" + u.circuitDef.GetName() + " from task " + from
                    + " pos=(" + int(p.x) + "," + int(p.z) + ")", 1);
            }
        }
        if (joined > 0) GenericHelpers::LogUtil("[Spam] released " + joined + " existing units onto producer lanes", 1);
    }

    int LabsWanted()
    {
        const float income = Economy::GetMinMetalIncomeLast10s();
        return SpamMath::Labs(AiMax(income, active ? Global::Spam::MinMetalIncome : 0.0f),
            Global::Spam::MinMetalIncome, Global::Spam::LabMetalStep, Global::Spam::MaxLabs);
    }

    int lastLabAttempt = -100000;
    IUnitTask@ BuilderMakeTask(CCircuitUnit@ u)
    {
        if (!active || u is null || !u.circuitDef.IsMobile() || UnitHelpers::IsCommander(u.circuitDef)
            || aiBuilderMgr.GetWorkerCount() < Global::Spam::MinWorkers
            || aiEconomyMgr.isEnergyEmpty || aiEconomyMgr.metal.current < Global::Spam::MinMetalBank) return null;
        // Native re-asks while a constructor walks to a pinned site, before a
        // frame exists. Do not enqueue the next turret and abandon that walk.
        // The role's existing keep-current rule still owns the current job.
        IBuilderTask@ current = u.task is null ? null : cast<IBuilderTask>(u.task);
        if (current !is null && Task::BuildType(current.GetBuildType()) < Task::BuildType::REPAIR) return null;
        CCircuitDef@ lab = ai.GetCircuitDef(UnitHelpers::GetT1BotLabForSide(Global::AISettings::Side));
        if (lab is null || !u.circuitDef.CanBuild(lab) || TechForward::Recalled(u)) return null;
        const int queued = aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), lab);
        if (Global::AISettings::Role == AiRole::TECH && Global::RoleSettings::Tech::ExperimentalBuild) {
            // Keep TECH's reserved clusters and exact advanced-lab-before-T1
            // rebuild lifecycle; only remove the unrelated +200/air-worker gate.
            if (!TechFactories::AdvancedLabUp()) return null;
            array<TechFactories::Cluster@> clusters = TechForward::SpamClusters();
            IUnitTask@ task = TechFactories::Work(lab, u, int(clusters.length()) < LabsWanted() && queued == 0);
            if (task !is null) TechForward::lastOrderT1 = ai.frame;
            return task;
        }
        // Other roles get one dedicated land pump before their own planner.
        // Existing mapped factories can provide the remaining income-scaled
        // pumps. Never repurpose an aircraft lab or shipyard.
        if (lab.count + queued > 0 || ai.frame - lastLabAttempt < 30 * SECOND) return null;
        CCircuitDef@ product = ai.GetCircuitDef(SpamUnitFor(lab));
        if (product is null) return null;
        lastLabAttempt = ai.frame;
        _EnsureFocus();
        const AIFloat3 home = Global::Map::StartPos;
        // Search a bounded ring outside the core. Native factory placement
        // respects all allied layout reservations; connectivity uses the spam
        // unit's movement area, not the flying constructor's movement area.
        for (int ring = 1; ring <= 3; ++ring) for (int k = 0; k < 8; ++k) {
            const float angle = float(k) * 0.785398f;
            const AIFloat3 p = _Clamp(AIFloat3(home.x + cos(angle) * float(ring) * 600.0f, 0,
                home.z + sin(angle) * float(ring) * 600.0f));
            if (!aiBattle.IsPassable(p, Lanes::BOT) || !aiTerrainMgr.CanReachAt(u, p, u.circuitDef.GetBuildDistance())
                || aiTerrainMgr.IsAllyLayoutBlocked(lab, p, 0) || ReachableNear(product, p, focus).x < 0.0f) continue;
            if (lab.maxThisUnit <= lab.count) lab.maxThisUnit = lab.count + 1;
            if (!lab.IsAvailable(ai.frame)) return null;
            GenericHelpers::LogUtil("[Spam] dedicated land lab at " + int(p.x) + "," + int(p.z), 1);
            return aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NORMAL, lab, p, product, 128.0f));
        }
        return null;
    }

    void MaintainFactories(bool enabled)
    {
        array<string>@ keys = repeatTask.getKeys();
        array<CCircuitUnit@> labs;
        array<CCircuitUnit@> followers;   // laneLead: they run their lead's lane, no spread lane of their own
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = ai.GetTeamUnit(int(parseInt(keys[i])));
            IUnitTask@ task;
            if (!repeatTask.get(keys[i], @task)) continue;
            if (f is null || task is null || task.IsDead() || f.task !is task) { repeatTask.delete(keys[i]); continue; }
            // D-360: a pump ends with spam (ReleaseFraction), retirement or a
            // recovery claim, not with a dip under the lab-construction budget.
            if (!enabled || Lifecycle::IsRetiring(f) || Team::Recovery::WantsFactory(f)) {
                repeatTask.delete(keys[i]); task.Abort(); continue;
            }
            const string lk = _LaneKey(keys[i]);
            if (lk == keys[i] && laneLead.exists(keys[i])) {
                // its lead is gone: stop it; asked again, it pumps on a lane of its own
                laneLead.delete(keys[i]);
                repeatTask.delete(keys[i]); task.Abort(); continue;
            }
            CRouteTask@ route;
            if (!routeByFactory.get(lk, @route) || route is null || route.GetRouteSize() == 0)
                Invariants::Violation("INV-157", keys[i], "repeating spam factory lacks a reachable MOVE route");
            CCircuitDef@ d = ai.GetCircuitDef(ProductOf(f));
            if (d !is null && d.maxThisUnit < d.count + 50) d.maxThisUnit = d.count + 50;
            if (lk == keys[i]) labs.insertLast(f);
            else followers.insertLast(f);
        }
        // O(F^2) stable ordering is bounded by MaxLabs (6), never unit count.
        // Geometry only changes on new labs/front displacement; equality in
        // SetSpreadLanes prevents repeated unit orders for unchanged positions.
        SetSpreadLanes(labs);
        for (uint i = 0; i < labs.length(); ++i) {
            const string key = "" + labs[i].id;
            int previous = -1;
            if (!factoryVersion.get(key, previous) || previous != routesVersion) {
                SendFactoryRoute(labs[i], RouteOf(labs[i]));
                factoryVersion.set(key, routesVersion);
            }
        }
        for (uint i = 0; i < followers.length(); ++i) {
            const string key = "" + followers[i].id;
            int previous = -1;
            if (!factoryVersion.get(key, previous) || previous != routesVersion) {
                SendFactoryRoute(followers[i], _RouteOfKey(_LaneKey(key), followers[i].GetPos(ai.frame)));
                factoryVersion.set(key, routesVersion);
            }
        }
        for (uint i = 0; i < followers.length(); ++i) {
            const string key = "" + followers[i].id;
            int previous = -1;
            if (!factoryVersion.get(key, previous) || previous != routesVersion) {
                followers[i].CmdFactoryRoute(_RouteOfKey(_LaneKey(key), followers[i].GetPos(ai.frame)));
                factoryVersion.set(key, routesVersion);
            }
        }
    }

    // Poll the AI's combat focus and rebuild every lane when it has moved far
    // enough to matter. This is the "route updated whenever the combat target
    // changed" half; the refocus timer above only moves the destination.
    void UpdateFront()
    {
        const AIFloat3 p = aiMilitaryMgr.GetCombatFocusPos();
        if (p.x < 0.0f) {   // invalid: no army and no known enemy
            return;
        }
        if (hasFront && MapHelpers::SqDist(p, front)
                < Global::Spam::FrontMoveThreshold * Global::Spam::FrontMoveThreshold) {
            return;
        }
        front = p;
        hasFront = true;
        RefreshRoutes();
        GenericHelpers::LogUtil("[Spam] Front moved to (" + int(p.x) + "," + int(p.z) + "); "
            + routeByFactory.getSize() + " route(s) rebuilt", 2);
        WidgetLink::Send("spam", "front|" + int(p.x) + "|" + int(p.z));
    }

    /**************************************************************************
     Focus (the target the routes lead behind).
     **************************************************************************/
    // Map start spots that are neither ours nor an ally's, nearest to us first.
    array<AIFloat3> EnemyStartSpots()
    {
        array<AIFloat3> result;
        // Lobby starts are authoritative. Unoccupied friendly map slots are
        // not enemies: selecting the nearest unused slot sent spam backwards.
        for (int i = 0; i < aiSetupMgr.GetScriptStartCount(); ++i)
            if (aiSetupMgr.IsScriptStartEnemy(i)) result.insertLast(aiSetupMgr.GetScriptStart(i));
        if (result.length() > 0) return result;
        StartSpot@[]@ spots = Global::Map::Config.StartSpots;
        if (spots is null || spots.length() == 0) return result;
        dictionary taken;
        const int own = MapHelpers::NearestSpotIdx(Global::Map::StartPos, spots);
        if (own >= 0) taken.set("" + own, true);
        array<Team::Roster::Entry@>@ allies = Team::Roster::All();
        for (uint i = 0; i < allies.length(); ++i) {
            if (allies[i].spotIndex >= 0) taken.set("" + allies[i].spotIndex, true);
        }
        // Owner, 2026-11-07 (All That Glitters, live): the lobby's start boxes
        // need not fit the map's spots - left/right half boxes on a top/bottom
        // map kept 2 of the 8 enemy spots, so the back-edge rim walk (needs an
        // enemy start within RimBackReach) stopped a third of the way along and
        // the return leg's "far corner" was planned at x 2248 of 6144. When the
        // box keeps fewer spots than the enemy has teams, it does not describe
        // where they start: take the untaken spots furthest from our team instead.
        array<int> free, boxed;
        for (uint i = 0; i < spots.length(); ++i) {
            if (taken.exists("" + i)) continue;
            free.insertLast(int(i));
            if (aiSetupMgr.EnemyStartBoxAt(spots[i].pos) != 0) boxed.insertLast(int(i));
        }
        const int enemies = ai.GetEnemyTeamSize();
        array<int>@ pick = @boxed;
        if (enemies > 0 && int(boxed.length()) < enemies && int(free.length()) > int(boxed.length())) {
            float cx = Global::Map::StartPos.x, cz = Global::Map::StartPos.z;
            for (uint i = 0; i < allies.length(); ++i) { cx += allies[i].startPos.x; cz += allies[i].startPos.z; }
            const AIFloat3 c(cx / float(allies.length() + 1), 0.0f, cz / float(allies.length() + 1));
            array<float> far;
            array<int> order;
            for (uint i = 0; i < free.length(); ++i) {
                const float d = MapHelpers::SqDist(c, spots[free[i]].pos);
                uint pos = 0;
                while (pos < far.length() && far[pos] >= d) ++pos;
                order.insertAt(pos, free[i]);
                far.insertAt(pos, d);
            }
            if (int(order.length()) > enemies) order.resize(uint(enemies));
            @pick = @order;
            if (!boxMismatchLogged) {
                boxMismatchLogged = true;
                GenericHelpers::LogUtil("[Spam] enemy start box holds " + boxed.length() + " of " + free.length()
                    + " free map spots for " + enemies + " enemy team(s): using the " + order.length() + " spots furthest from us", 1);
            }
        }
        array<float> dist;
        for (uint k = 0; k < pick.length(); ++k) {
            const AIFloat3 q = spots[pick[k]].pos;
            const float d = MapHelpers::SqDist(Global::Map::StartPos, q);
            uint pos = 0;
            while (pos < dist.length() && dist[pos] <= d) ++pos;
            result.insertAt(pos, q);
            dist.insertAt(pos, d);
        }
        return result;
    }
    bool boxMismatchLogged = false;

    AIFloat3 _MirrorOfStart()
    {
        const float w = float(aiTerrainMgr.GetTerrainWidth());
        const float h = float(aiTerrainMgr.GetTerrainHeight());
        return AIFloat3(w - Global::Map::StartPos.x, 0.0f, h - Global::Map::StartPos.z);
    }

    void _EnsureFocus()
    {
        if (hasFocus) return;
        focusIdx = 0;
        array<AIFloat3> enemies = EnemyStartSpots();
        SetFocus(enemies.length() > 0 ? enemies[0] : _MirrorOfStart());
    }

    void NextFocus()
    {
        array<AIFloat3> enemies = EnemyStartSpots();
        if (enemies.length() == 0) { SetFocus(_MirrorOfStart()); return; }
        focusIdx = (focusIdx + 1) % int(enemies.length());
        SetFocus(enemies[focusIdx]);
    }

    // Retarget every route and every unit already on the field.
    void SetFocus(const AIFloat3 &in pos)
    {
        focus = pos;
        hasFocus = true;
        lastFocusFrame = ai.frame;
        RefreshRoutes();
        GenericHelpers::LogUtil("[Spam] Focus set to (" + int(pos.x) + "," + int(pos.z) + "); " + routeByFactory.getSize() + " route(s) rebuilt", 1);
        WidgetLink::Send("spam", "focus|" + int(pos.x) + "|" + int(pos.z));
    }

    /**************************************************************************
     Routes.
     **************************************************************************/
    AIFloat3 _Clamp(const AIFloat3 &in p)
    {
        const float margin = Global::Spam::MapMargin;
        const float w = float(aiTerrainMgr.GetTerrainWidth());
        const float h = float(aiTerrainMgr.GetTerrainHeight());
        float x = p.x, z = p.z;
        if (x < margin) x = margin;
        if (x > w - margin) x = w - margin;
        if (z < margin) z = margin;
        if (z > h - margin) z = h - margin;
        return AIFloat3(x, 0.0f, z);
    }

    // Destination: BehindEnemyDistance past the focus on the line from our start.
    AIFloat3 Destination()
    {
        float dx = focus.x - Global::Map::StartPos.x;
        float dz = focus.z - Global::Map::StartPos.z;
        float len = sqrt(dx * dx + dz * dz);
        if (len < 1.0f) { dx = 1.0f; dz = 0.0f; len = 1.0f; }
        const float d = Global::Spam::BehindEnemyDistance;
        return _Clamp(AIFloat3(focus.x + dx / len * d, 0.0f, focus.z + dz / len * d));
    }

    // Factory -> two lane waypoints -> destination. Lane k is offset sideways by
    // LaneSpacing * k from the direct line so several factories run in parallel.
    array<AIFloat3> BuildRoute(const AIFloat3 &in from, int lane)
    {
        array<AIFloat3> route;
        const AIFloat3 to = Destination();
        float dx = to.x - from.x;
        float dz = to.z - from.z;
        float len = sqrt(dx * dx + dz * dz);
        if (len < 1.0f) { route.insertLast(to); return route; }
        const float nx = -dz / len;   // left-hand normal
        const float nz = dx / len;
        const float off = Global::Spam::LaneSpacing * float(lane);

        // Via the front when we know where it is, otherwise the old straight
        // run. The lane offset is applied to every waypoint including the
        // destination, so parallel lanes stay parallel the whole way instead
        // of converging on one point.
        if (hasFront) {
            // Half way to the front, then the front itself: two waypoints hold
            // the lane on the approach, which one waypoint would not.
            route.insertLast(_Clamp(AIFloat3(from.x + (front.x - from.x) * 0.5f + nx * off, 0.0f,
                                             from.z + (front.z - from.z) * 0.5f + nz * off)));
            route.insertLast(_Clamp(AIFloat3(front.x + nx * off, 0.0f, front.z + nz * off)));
        } else {
            route.insertLast(_Clamp(AIFloat3(from.x + dx * 0.33f + nx * off, 0.0f, from.z + dz * 0.33f + nz * off)));
            route.insertLast(_Clamp(AIFloat3(from.x + dx * 0.66f + nx * off, 0.0f, from.z + dz * 0.66f + nz * off)));
        }
        route.insertLast(_Clamp(AIFloat3(to.x + nx * off, 0.0f, to.z + nz * off)));
        return route;
    }

    // D-119: the axis of the spread lanes: from our start toward the focus (the
    // enemy start the runs end behind); `nx, nz` sideways. Not the centre of all
    // unused start spots: on a many-spot map most of them are empty
    void _Axis(float &out ax, float &out az, float &out nx, float &out nz)
    {
        _EnsureFocus();
        ax = focus.x - Global::Map::StartPos.x; az = focus.z - Global::Map::StartPos.z;
        float len = sqrt(ax * ax + az * az);
        if (len < 1.0f) { ax = 1.0f; az = 0.0f; len = 1.0f; }
        ax /= len; az /= len;
        nx = -az; nz = ax;
    }
    float _Along(const AIFloat3 &in p, float ax, float az) { return (p.x - Global::Map::StartPos.x) * ax + (p.z - Global::Map::StartPos.z) * az; }
    float _Side(const AIFloat3 &in p, float nx, float nz) { return (p.x - Global::Map::StartPos.x) * nx + (p.z - Global::Map::StartPos.z) * nz; }
    AIFloat3 _At(float along, float side, float ax, float az, float nx, float nz)
    {
        return AIFloat3(Global::Map::StartPos.x + ax * along + nx * side, 0.0f, Global::Map::StartPos.z + az * along + nz * side);
    }

    // The lab -> half way to its lane's front point -> its lane's front point ->
    // straight on to the enemy backline (BehindEnemyDistance past the focus), all
    // but the first leg on one line parallel to the axis
    array<AIFloat3> BuildSpreadRoute(const AIFloat3 &in from, float side)
    {
        float ax, az, nx, nz;
        _Axis(ax, az, nx, nz);
        const float back = _Along(focus, ax, az) + Global::Spam::BehindEnemyDistance;
        const float fromAlong = _Along(from, ax, az);
        float frontAlong = hasFront ? _Along(front, ax, az) : fromAlong + (back - fromAlong) * 0.5f;
        if (frontAlong < fromAlong + 200.0f) frontAlong = fromAlong + 200.0f;
        const AIFloat3 fp = _At(frontAlong, side, ax, az, nx, nz);
        array<AIFloat3> route;
        route.insertLast(_Clamp(AIFloat3((from.x + fp.x) * 0.5f, 0.0f, (from.z + fp.z) * 0.5f)));
        route.insertLast(_Clamp(fp));
        route.insertLast(_Clamp(_At(back, side, ax, az, nx, nz)));
        return route;
    }

    // D-119: spread lanes for these factories, one each, LaneSpacing apart, centred
    // on the active front (the combat focus; the axis while none is known), the
    // set shifted to stay on the map. Sorted by the labs' own sideways places, so
    // no two routes cross.
    void SetSpreadLanes(array<CCircuitUnit@>@ labs)
    {
        const uint n = labs.length();
        if (n == 0) return;
        float ax, az, nx, nz;
        _Axis(ax, az, nx, nz);
        const float step = Global::Spam::LaneSpacing;
        const float centre = hasFront ? _Side(front, nx, nz) : 0.0f;
        float first = centre - step * float(n - 1) * 0.5f;
        float last = first + step * float(n - 1);
        // on the map: the corners' sideways places, less the margin
        const float w = float(aiTerrainMgr.GetTerrainWidth()), h = float(aiTerrainMgr.GetTerrainHeight());
        const array<float> cx = { 0.0f, w, 0.0f, w }, cz = { 0.0f, 0.0f, h, h };
        float mlo = 1.0e30f, mhi = -1.0e30f;
        for (uint i = 0; i < 4; ++i) {
            const float s = _Side(AIFloat3(cx[i], 0.0f, cz[i]), nx, nz);
            if (s < mlo) mlo = s;
            if (s > mhi) mhi = s;
        }
        mlo += Global::Spam::MapMargin; mhi -= Global::Spam::MapMargin;
        if (last > mhi) { first -= last - mhi; last = mhi; }
        if (first < mlo) { last += mlo - first; first = mlo; }
        // the labs by their own sideways place
        array<CCircuitUnit@> order;
        array<float> key;
        for (uint i = 0; i < n; ++i) {
            if (labs[i] is null) continue;
            const float s = _Side(labs[i].GetPos(ai.frame), nx, nz);
            uint at = 0;
            while (at < key.length() && key[at] <= s) ++at;
            order.insertAt(at, labs[i]);
            key.insertAt(at, s);
        }
        bool changed = false;
        for (uint i = 0; i < order.length(); ++i) {
            const float side = first + step * float(i);
            const string k = "" + order[i].id;
            float cur = 0.0f;
            if (spreadByFactory.get(k, cur) && abs(cur - side) < 50.0f) continue;
            spreadByFactory.set(k, side);
            changed = true;
            CRouteTask@ task = null;
            array<AIFloat3> points = _RouteOfKey(k, order[i].GetPos(ai.frame));
            if (routeByFactory.get(k, @task) && task !is null && points.length() > 0) task.SetRoute(points);
            GenericHelpers::LogUtil("[Spam] factory " + order[i].id + " runs spread lane " + (i + 1) + " of " + order.length()
                + " at " + int(side) + " elmos sideways (front at " + int(centre) + ", lanes " + int(step) + " apart) (D-119); waypoints" + RouteText(points), 1);
        }
        if (changed) ++routesVersion;
    }
    // `corner`: end with the enemy corner (AppendEnemyCorner); off for deliveries
    array<AIFloat3> _RouteOfKey(const string &in key, const AIFloat3 &in from, bool corner = true)
    {
        float side = 0.0f;
        int lane = 0;
        if (!laneByFactory.get(key, lane)) lane = 0;
        array<AIFloat3> valid;
        CCircuitUnit@ f = ai.GetTeamUnit(int(parseInt(key)));
        CCircuitDef@ d = f is null ? null : ai.GetCircuitDef(ProductOf(f));
        if (d is null) return valid;
        // the edge lab's lane: its three rally points, already playable and reachable
        if (EdgeLanes::IsEdgeKey(key)) return EdgeLanes::Route(d, from);
        array<AIFloat3> raw = spreadByFactory.get(key, side) ? BuildSpreadRoute(from, side) : BuildRoute(from, lane);
        for (uint i = 0; i < raw.length(); ++i)
            if (aiTerrainMgr.CanTraverse(d, from, raw[i])) valid.insertLast(raw[i]);
        // A lane offset/behind-start extension can fall into water or a cliff.
        // Use the reachable enemy start as the endpoint, never a mid-map stop.
        if (valid.length() == 0 || MapHelpers::SqDist(valid[valid.length()-1], raw[raw.length()-1]) > 1.0f) {
            AIFloat3 end = ReachableNear(d, from, raw[raw.length()-1]);
            if (end.x < 0.0f) end = ReachableNear(d, from, focus);
            if (end.x < 0.0f) { valid.resize(0); return valid; }
            valid.insertLast(end);
        }
        if (!corner) return valid;
        int endAt = int(valid.length()) - 1;
        if (!RimFinish(valid, d, from, key, raw[raw.length() - 1], endAt)) {
            endAt = int(valid.length()) - 1;
            AppendEnemyCorner(valid, d, from, key);
        }
        PruneLegs(valid, endAt, LaneClass(d, f.circuitDef), key);
        return valid;
    }

    // ---------------------------------------------------------------- lane legs on land
    // Owner 2026-12-08 ("C maps": sea maps, Glacial Gap, The Rock Jungle): the legs past a lane's end (the
    // jackknife turn, the return's middle and home, the enemy corner) are rim points each reachable from the
    // lab, but not necessarily from the waypoint before them: across a bay or a channel the units walk back
    // through mid-map (or nowhere) and never sweep the backline. Each such waypoint is walked on land from the
    // last kept one (LandRoute::LengthBetween, the lane grid of the unit's class); one with no land route, or
    // longer than Global::Spam::LegMaxCircuity x the straight line and LegSlack over it, is dropped and the
    // next is tried from the same point. Points up to `endAt` (the way down the lane) are left alone.
    // Cost: one lane grid Dijkstra per leg on a route rebuild, cached LandRoute::CacheSeconds.
    dictionary pruneLogged;    // lane key -> the last prune summary logged
    void PruneLegs(array<AIFloat3>@ route, int endAt, int cls, const string &in key)
    {
        if (route is null || endAt < 0 || endAt >= int(route.length()) - 1) return;
        const string name = key.length() > 0 ? key : "edge";
        string text = "";
        array<AIFloat3> kept;
        for (int i = 0; i <= endAt; ++i) kept.insertLast(route[i]);
        AIFloat3 prev = route[endAt];
        int dropped = 0;
        for (uint i = uint(endAt) + 1; i < route.length(); ++i) {
            const AIFloat3 q = route[i];
            const float straight = sqrt(prev.SqDistance2D(q));
            const float land = LandRoute::LengthBetween(prev, q, cls);
            string why = "";
            if (land == LandRoute::NONE) why = "no land route";
            else if (land > 0.0f && land > straight * Global::Spam::LegMaxCircuity && land > straight + Global::Spam::LegSlack)
                why = "land " + int(land) + " vs straight " + int(straight);
            text += " (" + int(q.x) + "," + int(q.z) + ")" + (why.length() > 0 ? "x" : "")
                + (land >= 0.0f ? (" " + int(land) + "/" + int(straight)) : (land == LandRoute::NONE ? " none" : " ?"));
            if (why.length() > 0) {
                ++dropped;
                GenericHelpers::LogUtil("[Spam] lane " + name + " leg (" + int(prev.x) + "," + int(prev.z) + ") -> (" + int(q.x) + "," + int(q.z) + "): "
                    + why + (Global::Spam::LegPrune ? ", waypoint dropped" : ", would drop (LegPrune off)"), 2);
                if (Global::Spam::LegPrune) continue;
            }
            kept.insertLast(q);
            prev = q;
        }
        string was = "";
        const string summary = "class " + cls + ":" + text;
        if (!pruneLogged.get(name, was) || was != summary) {
            pruneLogged.set(name, summary);
            GenericHelpers::LogUtil("[Spam] lane " + name + " legs past its end" + text + " (land/straight; x = past "
                + Global::Spam::LegMaxCircuity + "x and +" + int(Global::Spam::LegSlack) + ", or no route): "
                + dropped + " of " + (route.length() - uint(endAt) - 1) + (Global::Spam::LegPrune ? " dropped" : " would drop"), 1);
        }
        if (!Global::Spam::LegPrune || dropped == 0) return;
        route.resize(0);
        for (uint i = 0; i < kept.length(); ++i) route.insertLast(kept[i]);
    }
    // The lane grid class a spam unit walks as: the lab that builds it (vehicle plants LAND, hover plants
    // HOVER, every other ground lab BOT); without a lab, the first standard plant that can build it.
    dictionary laneClassByDef;
    int LaneClass(const CCircuitDef@ d, const CCircuitDef@ lab)
    {
        if (lab !is null) {
            const string n = lab.GetName();
            if (UnitHelpers::IsT1HoverPlant(n) || n == "armfhp" || n == "corfhp" || n == "legfhp") return Lanes::HOVER;
            if (UnitHelpers::IsT1VehicleLab(n) || UnitHelpers::IsT2VehicleLab(n)) return Lanes::LAND;
            return Lanes::BOT;
        }
        if (d is null) return Lanes::BOT;
        int64 c = -1;
        if (laneClassByDef.get(d.GetName(), c)) return int(c);
        c = Lanes::BOT;
        const array<string> hovers = { "armhp", "corhp", "leghp", "armfhp", "corfhp", "legfhp" };
        const array<string> vehicles = { "armvp", "corvp", "legvp", "armavp", "coravp", "legavp" };
        for (uint i = 0; i < vehicles.length() && c == Lanes::BOT; ++i) {
            CCircuitDef@ l = ai.GetCircuitDef(vehicles[i]);
            if (l !is null && l.CanBuild(d)) c = Lanes::LAND;
        }
        for (uint i = 0; i < hovers.length() && c == Lanes::BOT; ++i) {
            CCircuitDef@ l = ai.GetCircuitDef(hovers[i]);
            if (l !is null && l.CanBuild(d)) c = Lanes::HOVER;
        }
        laneClassByDef.set(d.GetName(), c);
        return int(c);
    }

    // Owner, 2026-10-25: the lane's end moves to where its own line (the sideways
    // place of `lanePoint`) meets the enemy's back edge of the playable rim, and the
    // lane then jackknifes along that edge (EdgeLanes::RimEnds). Waypoints at or past
    // the new end along the team axis are dropped. False (route unchanged) when the
    // rim has no back edge: AppendEnemyCorner's rectangle corners then apply.
    // Cost: O(rim samples) per route rebuild; the rim itself is cached.
    dictionary rimLogged;      // factory id string -> the last end/turn logged
    bool RimFinish(array<AIFloat3>@ route, CCircuitDef@ d, const AIFloat3 &in from, const string &in key, const AIFloat3 &in lanePoint, int &out endAt)
    {
        endAt = -1;
        if (!Global::Spam::EnemyCornerEnabled || route is null || route.length() == 0) return false;
        AIFloat3 end, turn, mid, home, s, e;
        if (!EdgeLanes::Ends(s, e) || !EdgeLanes::RimEnds(d, from, lanePoint, 0, key, end, turn, mid, home)) return false;
        const float ax = e.x - s.x, az = e.z - s.z;
        const float endAlong = (end.x - s.x) * ax + (end.z - s.z) * az;
        const AIFloat3 last = route[route.length() - 1];
        while (route.length() > 0) {
            const AIFloat3 q = route[route.length() - 1];
            if ((q.x - s.x) * ax + (q.z - s.z) * az < endAlong && MapHelpers::SqDist(q, end) > 400.0f * 400.0f) break;
            route.removeLast();
        }
        route.insertLast(end);
        endAt = int(route.length()) - 1;
        if (turn.x >= 0.0f) route.insertLast(turn);
        if (mid.x >= 0.0f) route.insertLast(mid);      // owner, 2026-10-26: back along the back edge
        if (home.x >= 0.0f) route.insertLast(home);
        const AIFloat3 c = (turn.x >= 0.0f) ? turn : end;
        const string text = "" + int(end.x) + "," + int(end.z) + "|" + int(c.x) + "," + int(c.z) + "|" + int(home.x) + "," + int(home.z);
        string was = "";
        if (key.length() == 0 || !rimLogged.get(key, was) || was != text) {
            if (key.length() > 0) rimLogged.set(key, text);
            GenericHelpers::LogUtil("[Spam] lane " + (key.length() > 0 ? key : "edge") + " ends at (" + int(end.x) + "," + int(end.z)
                + "); enemy corner (" + int(c.x) + "," + int(c.z) + ") on the playable rim (was (" + int(last.x) + "," + int(last.z) + "))"
                + ((home.x >= 0.0f) ? ("; back via (" + int(mid.x) + "," + int(mid.z) + ") to (" + int(home.x) + "," + int(home.z) + ")") : ""), 1);
        }
        return true;
    }

    // Owner, 2026-10-24: every spam lane ends with one more point, the enemy team's
    // back corner across the map from where the lane ended, so the run goes down its
    // lane and then along the enemy's back edge: an L or a reverse L. The back edge
    // is the map edge the team axis (our starts' centre to theirs, EdgeLanes::Ends)
    // points at, snapped to x or z. A lane ending within CornerMiddleShare of that
    // edge's length from its middle takes either corner at random, once per lane.
    // The corner is pulled in until it stands in the spam unit's movement area
    // reachable from its lab (EdgeLanes::PullIn, as the edge rallies).
    // Cost: only on a route rebuild; at most three rays of ~80 cached area lookups
    // per corner, and a lab's two corners are cached by its key (an empty key, the
    // edge lane's, caches nothing: its rallies are cached by EdgeLanes instead).
    dictionary cornerPick;     // factory id string -> 0 the low corner, 1 the high corner
    dictionary cornerX;        // factory id string + "|" + pick -> the playable corner
    dictionary cornerZ;
    void AppendEnemyCorner(array<AIFloat3>@ route, CCircuitDef@ d, const AIFloat3 &in from, const string &in key)
    {
        if (!Global::Spam::EnemyCornerEnabled || route is null || route.length() == 0 || d is null) return;
        AIFloat3 s, e;
        if (!EdgeLanes::Ends(s, e)) return;
        const AIFloat3 last = route[route.length() - 1];
        const float w = float(aiTerrainMgr.GetTerrainWidth()), h = float(aiTerrainMgr.GetTerrainHeight());
        const float m = Global::Spam::MapMargin;
        const bool acrossX = abs(e.x - s.x) >= abs(e.z - s.z);   // the enemy is across x: the back edge is x = 0 or x = w
        const float back = acrossX ? ((e.x > s.x) ? w - m : m) : ((e.z > s.z) ? h - m : m);
        const float size = acrossX ? h : w;                         // the back edge's length
        const float at = acrossX ? last.z : last.x;                 // where along it the lane ended
        int pick = 0;
        bool random = false;
        if (at < size * (0.5f - Global::Spam::CornerMiddleShare)) pick = 1;        // ended low: the high corner
        else if (at > size * (0.5f + Global::Spam::CornerMiddleShare)) pick = 0;   // ended high: the low corner
        else {
            random = true;
            if (key.length() == 0 || !cornerPick.get(key, pick)) {
                pick = AiRandom(0, 1);
                if (key.length() > 0) cornerPick.set(key, pick);
            }
        }
        bool fresh = false;
        const AIFloat3 c = BackCorner(d, from, key, pick, acrossX, back, size, fresh);
        if (fresh)
            GenericHelpers::LogUtil("[Spam] lane " + (key.length() > 0 ? key : "edge") + " ends at (" + int(last.x) + "," + int(last.z)
                + "); enemy corner (" + int(c.x) + "," + int(c.z) + ")" + (random ? " picked at random (lane ends mid-map)" : "")
                + (c.x < 0.0f ? ": no playable ground, lane unchanged" : ""), 1);
        // no playable ground there, or the lane already ends at that corner
        if (c.x < 0.0f || MapHelpers::SqDist(c, last) < 400.0f * 400.0f) return;
        route.insertLast(c);
        // owner, 2026-10-26: then back along the back edge, its middle pulled in toward
        // the map centre, to its other corner (the one nearest where the lane reached it)
        if (!Global::Spam::RimReturnEnabled) return;
        const AIFloat3 o = BackCorner(d, from, key, 1 - pick, acrossX, back, size, fresh);
        if (o.x < 0.0f || MapHelpers::SqDist(o, c) < 400.0f * 400.0f) return;
        const AIFloat3 rawMid = acrossX ? AIFloat3(back, 0.0f, size * 0.5f) : AIFloat3(size * 0.5f, 0.0f, back);
        const AIFloat3 mid = EdgeLanes::PullIn(d, from, rawMid, AIFloat3(w * 0.5f, 0.0f, h * 0.5f));
        if (mid.x >= 0.0f && MapHelpers::SqDist(mid, c) > 400.0f * 400.0f && MapHelpers::SqDist(mid, o) > 400.0f * 400.0f)
            route.insertLast(mid);
        route.insertLast(o);
    }
    // The enemy back edge's corner `pick` (0 low, 1 high), pulled in until playable and
    // reachable from `from`; cached by the lab's key (`fresh`: just computed). x < 0: none.
    AIFloat3 BackCorner(CCircuitDef@ d, const AIFloat3 &in from, const string &in key, int pick, bool acrossX, float back, float size, bool &out fresh)
    {
        fresh = false;
        const string ck = key + "|" + pick;
        float cx = 0.0f, cz = 0.0f;
        if (key.length() > 0 && cornerX.get(ck, cx) && cornerZ.get(ck, cz)) return AIFloat3(cx, 0.0f, cz);
        fresh = true;
        const float w = float(aiTerrainMgr.GetTerrainWidth()), h = float(aiTerrainMgr.GetTerrainHeight());
        const float m = Global::Spam::MapMargin;
        const float along = (pick == 1) ? size - m : m;
        const AIFloat3 raw = acrossX ? AIFloat3(back, 0.0f, along) : AIFloat3(along, 0.0f, back);
        // In from the corner three ways - along the back edge, along the side
        // edge toward our side, and toward the map centre - and keep the
        // playable point nearest the corner. Played 2026-10-24 (Kings Assault):
        // the centre ray alone stopped 2400 elmos short of an unplayable corner
        const float other = (pick == 1) ? m : size - m;
        const float home = (back > (acrossX ? w : h) * 0.5f) ? m : (acrossX ? w : h) - m;
        array<AIFloat3> toward = {
            acrossX ? AIFloat3(back, 0.0f, other) : AIFloat3(other, 0.0f, back),
            acrossX ? AIFloat3(home, 0.0f, along) : AIFloat3(along, 0.0f, home),
            AIFloat3(w * 0.5f, 0.0f, h * 0.5f) };
        AIFloat3 c(-1.0f, 0.0f, -1.0f);
        for (uint i = 0; i < toward.length(); ++i) {
            const AIFloat3 q = EdgeLanes::PullIn(d, from, raw, toward[i]);
            if (q.x >= 0.0f && (c.x < 0.0f || MapHelpers::SqDist(q, raw) < MapHelpers::SqDist(c, raw))) c = q;
        }
        if (key.length() > 0) { cornerX.set(ck, c.x); cornerZ.set(ck, c.z); }
        return c;
    }

    AIFloat3 ReachableNear(CCircuitDef@ def, const AIFloat3 &in from, const AIFloat3 &in desired)
    {
        if (aiTerrainMgr.CanTraverse(def, from, desired)) return desired;
        // A legal commander start can sit on a rim which ordinary bots cannot
        // reach. Find nearby ground in the SAME connected movement area, not
        // merely any dry cell. At most 64 cached area lookups, only on route
        // creation/retarget or bounded factory-site admission, never per unit.
        for (int ring=1; ring<=4; ++ring) for (int k=0; k<16; ++k) {
            const float a=float(k)*0.392699f;
            const AIFloat3 p=_Clamp(AIFloat3(desired.x+cos(a)*float(ring)*256.0f,0,
                desired.z+sin(a)*float(ring)*256.0f));
            if (aiTerrainMgr.CanTraverse(def,from,p)) return p;
        }
        return AIFloat3(-1,0,-1);
    }

    // D-111: the waypoints of a factory's lane, for its factory route
    array<AIFloat3> RouteOf(CCircuitUnit@ factory, bool corner = true)
    {
        _EnsureFocus();
        return _RouteOfKey("" + factory.id, factory.GetPos(ai.frame), corner);
    }

    // Owner 2026-12-06 (Proving Grounds, AI 14 legvp): a T1 factory doing spam
    // production is exempt from the 2-waypoint route cap, so its rally carries
    // the whole jackknife lane. Callers are the spam and edge-lane pumps only.
    bool IsT1Factory(const CCircuitDef@ d)
    {
        if (d is null) return false;
        const string n = d.GetName();
        return UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT1VehicleLab(n) || UnitHelpers::IsT1HoverPlant(n)
            || UnitHelpers::IsT1Shipyard(n) || UnitHelpers::GetAllT1AircraftPlants().find(n) >= 0;
    }
    bool FullFactoryRoute(CCircuitUnit@ factory)
    {
        return Global::Spam::FullLaneOrders && factory !is null && IsT1Factory(factory.circuitDef);
    }
    // Send a spam factory its lane: the whole lane for a T1 spam factory, else 2 points.
    void SendFactoryRoute(CCircuitUnit@ factory, const array<AIFloat3> &in route)
    {
        if (factory is null) return;
        const bool full = FullFactoryRoute(factory);
        factory.CmdFactoryRoute(route, full);
        GenericHelpers::LogUtil("[Spam] factory route " + factory.circuitDef.GetName() + " " + factory.id
            + " points=" + route.length() + " sent=" + ((full || route.length() < 2) ? route.length() : uint(2))
            + RouteText(route), 1);
    }

    // D-312: logistics borrows a real spam lane without creating a factory or
    // route task. O(F) live route entries, only when planning a delivery. Choose
    // nearest the midpoint of the active lane set; team-local factory ID breaks
    // even-lane ties. Empty sets use the same centreline spam would create.
    array<AIFloat3> DeliveryLane()
    {
        _EnsureFocus();
        array<string>@ keys=routeByFactory.getKeys();
        array<int> ids; array<float> sides;
        float low=1e30f, high=-1e30f;
        for (uint i=0;i<keys.length();++i) {
            CRouteTask@ task;
            CCircuitUnit@ factory=ai.GetTeamUnit(int(parseInt(keys[i])));
            if (EdgeLanes::IsEdgeKey(keys[i])) continue;   // the edge lane is not lent to deliveries
            if (factory is null || !routeByFactory.get(keys[i],@task) || task is null || task.IsDead()) continue;
            float side=0.0f;
            if (!spreadByFactory.get(keys[i],side)) {
                int lane=0;
                if (!laneByFactory.get(keys[i],lane)) lane=0;
                side=float(lane)*Global::Spam::LaneSpacing;
            }
            ids.insertLast(factory.id); sides.insertLast(side);
            low=AiMin(low,side); high=AiMax(high,side);
        }
        int selected=-1; float nearest=1e30f;
        for (uint i=0;i<ids.length();++i) {
            const float distance=abs(sides[i]-(low+high)*0.5f);
            if (distance<nearest || (distance==nearest && ids[i]<selected)) {
                nearest=distance; selected=ids[i];
            }
        }
        if (selected>=0) {
            CCircuitUnit@ factory=ai.GetTeamUnit(selected);
            array<AIFloat3> points=RouteOf(factory,false);   // a delivery ends at the lane's end, not the enemy corner
            points.insertAt(0,factory.GetPos(ai.frame));
            return points;
        }
        float ax,az,nx,nz; _Axis(ax,az,nx,nz);
        array<AIFloat3> points=BuildSpreadRoute(Global::Map::StartPos,hasFront?_Side(front,nx,nz):0.0f);
        points.insertAt(0,Global::Map::StartPos);
        return points;
    }
    int _NextLane()
    {
        // 0, +1, -1, +2, -2, ...
        const int n = lanesIssued++;
        if (n == 0) return 0;
        const int k = (n + 1) / 2;
        return (n % 2 == 1) ? k : -k;
    }

    // The route task of a factory, created on first use.
    CRouteTask@ RouteFor(CCircuitUnit@ factory)
    {
        if (factory is null) return null;
        const string key = "" + factory.id;
        CRouteTask@ task = null;
        if (routeByFactory.get(_LaneKey(key), @task) && task !is null) return task;   // a follower: its lead's

        _EnsureFocus();
        array<AIFloat3> points = _RouteOfKey(key, factory.GetPos(ai.frame));
        if (points.length() == 0) return null;

        int lane = 0;
        if (!laneByFactory.get(key, lane)) {
            lane = _NextLane();
            laneByFactory.set(key, lane);
        }
        points = _RouteOfKey(key, factory.GetPos(ai.frame));
        if (points.length() == 0) return null;
        IUnitTask@ t = aiMilitaryMgr.Enqueue(TaskF::Route());
        IFighterTask@ ft = cast<IFighterTask>(t);
        @task = (ft is null) ? null : cast<CRouteTask>(ft);
        if (task is null) return null;
        task.SetRoute(points);
        task.SetSpam(true);   // debug goal (debug-widget-test): never takes spam units
        // Owner, 2026-10-24: a unit keeps its move queue to the very end. A lane
        // change applies to units produced after it (those on the field keep their
        // own lane, CRouteTask per-unit routes); a unit that rejoins or idles carries
        // on from the next waypoint ahead, never from the first one; and the task
        // counts it arrived only within LaneEndRadius of its final move order.
        task.SetResumeAhead(true);
        // Owner 2026-12-02: spam and edge lanes are exempt from the 2-waypoint cap;
        // each unit gets its whole lane (end, corner, back, home) in one order.
        task.SetMoveCapExempt(Global::Spam::FullLaneOrders);
        task.SetTraversal(false, Global::Spam::LaneEndRadius, false);
        // Spread WITHIN the factory's line: each unit is dealt its own lane
        // across a band, so the stream crosses the map as a broad front that
        // one shell cannot erase and that sees a band's width, then focuses
        // back toward one endpoint. The factory-level offset above keeps
        // different factories' bands apart; this keeps one band from being a
        // single file.
        if (EdgeLanes::IsEdgeKey(key)) task.SetLanes(Global::Spam::EdgeUnitLanes, Global::Spam::EdgeUnitLaneSpacing, Global::Spam::EndSpread);
        else task.SetLanes(Global::Spam::UnitLanes, Global::Spam::UnitLaneSpacing, Global::Spam::EndSpread);
        routeByFactory.set(key, @task);
        ++routesVersion;
        GenericHelpers::LogUtil("[Spam] Route created for factory " + factory.id + " lane " + lane
            + " -> (" + int(Destination().x) + "," + int(Destination().z) + "); waypoints" + RouteText(points), 1);
        return task;
    }
    string RouteText(const array<AIFloat3> &in points)
    {
        string s = "";
        for (uint i = 0; i < points.length(); ++i) s += " (" + int(points[i].x) + "," + int(points[i].z) + ")";
        return s;
    }

    void RefreshRoutes()
    {
        array<string>@ keys = routeByFactory.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CRouteTask@ task = null;
            if (!routeByFactory.get(keys[i], @task) || task is null) continue;
            CCircuitUnit@ factory = ai.GetTeamUnit(int(parseInt(keys[i])));
            if (factory is null) { task.Abort(); routeByFactory.delete(keys[i]); continue; }
            // A focus can move to another island. Keep the last reachable
            // backline route until a reachable focus is available.
            array<AIFloat3> points = _RouteOfKey(keys[i], factory.GetPos(ai.frame));
            if (points.length() > 0) task.SetRoute(points);
        }
        ++routesVersion;
    }

    // Nearest known spam factory to a position (spam units spawn at their factory).
    CCircuitUnit@ _NearestSpamFactory(const AIFloat3 &in pos)
    {
        CCircuitUnit@ best = null;
        float bestSq = 1e30f;
        array<string>@ keys = routeByFactory.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = ai.GetTeamUnit(int(parseInt(keys[i])));
            if (f is null || EdgeLanes::IsEdgeKey(keys[i])) continue;
            const float sq = MapHelpers::SqDist(pos, f.GetPos(ai.frame));
            if (sq < bestSq) { bestSq = sq; @best = f; }
        }
        return best;
    }

    /**************************************************************************
     Hooks.
     **************************************************************************/
    // Factory::AiMakeTask asks here first. Returns null when this factory is not
    // producing spam right now, so the normal role logic runs.
    // Log `why` for this factory, but only when it differs from the last answer.
    void _Reject(CCircuitUnit@ factory, const string &in why)
    {
        const string key = "" + factory.id;
        string last = "";
        if (rejectByFactory.get(key, last) && last == why) return;
        rejectByFactory.set(key, why);
        if (why.length() == 0) return;   // memo cleared on success; nothing to say
        GenericHelpers::LogUtil("[Spam] " + factory.circuitDef.GetName() + " (" + factory.id
            + ") not spamming: " + why, 1);
    }

    IUnitTask@ FactoryMakeTask(CCircuitUnit@ factory)
    {
        // D-309: finish the finite opener before converting its producer to a pump.
        if (FrontOpener::OwnsFactory(factory)) return null;
        // owner, 2026-10-17: an edge lab spams its own lane, never as an income pump
        IUnitTask@ edge = EdgeLanes::FactoryMakeTask(factory);
        if (edge !is null) return edge;
        if (EdgeLanes::IsEdgeLab(factory)) return null;
        // owner 2026-12-08: an island hover plant (TechIslandHover) registers its lane on its first ask, so it
        // pumps like a TECH spam lab: on repeat while spam is on, one from the bank while it is paused
        if (factory !is null && factory.circuitDef !is null && !hoverLabs.exists("" + factory.id)) {
            const string hp = HoverProductAt(factory);
            if (hp.length() > 0) {
                hoverLabs.set("" + factory.id, hp);
                if (Global::AISettings::Role == AiRole::TECH) pumpLabs.set("" + factory.id, int(-1));
                GenericHelpers::LogUtil("[Spam] island hover plant " + factory.id + " pumps " + hp + " down its own lane", 1);
            }
        }
        if (!active) {
            IUnitTask@ paused = PausedPumpTask(factory);
            // an island plant makes nothing else (its units could only be hovers sent nowhere)
            if (paused is null && factory !is null && hoverLabs.exists("" + factory.id) && !Lifecycle::IsRetiring(factory))
                return aiFactoryMgr.Enqueue(TaskS::Wait(false, 5 * SECOND));
            return paused;
        }
        if (factory is null || factory.circuitDef is null) return null;
        const string unitName = ProductOf(factory);
        if (unitName.length() == 0) {
            // Not a spam factory. Expected for every T2/T3/air/sea factory, so
            // this is the one rejection worth keeping quiet.
            return null;
        }
        if (Lifecycle::IsRetiring(factory)) { _Reject(factory, "retiring"); return null; }
        if (aiBuilderMgr.GetWorkerCount() < Global::Spam::MinWorkers) {
            _Reject(factory, "recovering workers (" + aiBuilderMgr.GetWorkerCount() + ")"); return null;
        }
        CCircuitDef@ d = ai.GetCircuitDef(unitName);
        if (d is null) {
            _Reject(factory, "unit '" + unitName + "' is not a loaded def");
            return null;
        }
        // D-360: no LabsWanted cap here. Every eligible lab the role owns pumps,
        // as TECH's spam clusters always did (TECH never owns more T1 labs than
        // the budget built). The budget still caps lab construction
        // (BuilderMakeTask) and spam deactivates at ReleaseFraction.
        if (d.maxThisUnit < d.count + 50) d.maxThisUnit = d.count + 50;
        if (!d.IsAvailable(ai.frame)) {
            // The likely cause when a listed T1 factory still exists and still
            // produces nothing: a role start limit or a reached unit cap makes
            // the spam unit unavailable.
            _Reject(factory, "'" + unitName + "' unavailable (tech gate or unit limit)");
            return null;
        }
        if (RouteFor(factory) is null) { _Reject(factory, "no reachable enemy land route"); return null; }
        _Reject(factory, "");   // clear only after admission, not on every failed retry
        IUnitTask@ task = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER,
            Task::Priority::NORMAL, d, factory.GetPos(ai.frame), 64.f, true));
        repeatTask.set("" + factory.id, @task);
        if (Global::AISettings::Role == AiRole::TECH) pumpLabs.set("" + factory.id, int(-1));
        GenericHelpers::LogUtil("[Spam] repeat factory=" + factory.id + " unit=" + unitName, 1);
        return task;
    }

    // owner, 2026-10-25: a TECH pump while spam is paused. TECH's own rows make
    // no combat unit under its +200 combat gate, so the lab stood idle (played:
    // Mescaline, 6 units and then nothing). From a bank over PausedMinMetalBank
    // it makes its unit one at a time; they still run its lane.
    IUnitTask@ PausedPumpTask(CCircuitUnit@ factory)
    {
        if (factory is null || factory.circuitDef is null || !pumpLabs.exists("" + factory.id)
            || Lifecycle::IsRetiring(factory) || aiEconomyMgr.isEnergyEmpty
            || aiEconomyMgr.metal.current < Global::Spam::PausedMinMetalBank
            || aiBuilderMgr.GetWorkerCount() < Global::Spam::MinWorkers) return null;
        // TECH's T1 constructor floor comes first (Tech_FactoryAiMakeTask)
        if (UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1BotConstructors())
            < Global::RoleSettings::Tech::MinimumT1ConstructorBots) return null;
        CCircuitDef@ d = ai.GetCircuitDef(ProductOf(factory));
        if (d is null) return null;
        if (d.maxThisUnit < d.count + 50) d.maxThisUnit = d.count + 50;
        if (!d.IsAvailable(ai.frame)) return null;
        IUnitTask@ pending = aiFactoryMgr.GetPendingFactoryTask(factory);
        if (pending !is null) return pending;
        GenericHelpers::LogUtil("[Spam] paused: factory=" + factory.id + " makes one " + d.GetName()
            + " from the bank (" + int(aiEconomyMgr.metal.current) + ")", 2);
        return aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER,
            Task::Priority::NORMAL, d, factory.GetPos(ai.frame), 64.f));
    }

    // owner, 2026-10-25: a paused TECH pump idle PausedIdleRetireSeconds is
    // retired; rule lab.spam.reclaim takes it back. Its cluster rebuilds it
    // when spam is on again (TechFactories::Work through BuilderMakeTask).
    void TendPausedPumps()
    {
        for (int i = int(retiredPumps.length()) - 1; i >= 0; --i)
            if (ai.GetTeamUnit(retiredPumps[i]) is null) retiredPumps.removeAt(i);
        if (pumpLabs.getSize() == 0) return;
        array<string>@ keys = pumpLabs.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = ai.GetTeamUnit(int(parseInt(keys[i])));
            if (f is null || Lifecycle::IsRetiring(f)) { pumpLabs.delete(keys[i]); continue; }
            int since = -1;
            pumpLabs.get(keys[i], since);
            const bool busy = active || (f.task !is null && f.task.GetType() == int(Task::Type::FACTORY));
            if (busy) { if (since >= 0) pumpLabs.set(keys[i], int(-1)); continue; }
            if (since < 0) { pumpLabs.set(keys[i], ai.frame); continue; }
            if (ai.frame - since < int(Global::Spam::PausedIdleRetireSeconds * SECOND)) continue;
            pumpLabs.delete(keys[i]);
            if (f.task !is null && f.task.GetType() == int(Task::Type::WAIT)) aiFactoryMgr.AbortTask(f.task);
            Lifecycle::Retire(f, "spam paused and the lab idle " + ((ai.frame - since) / SECOND)
                + " s: reclaimed (owner, 2026-10-25)");
            retiredPumps.insertLast(f.id);
        }
    }

    // A retired idle pump still standing, for rule lab.spam.reclaim; null if none.
    CCircuitUnit@ RetiredPump()
    {
        for (uint i = 0; i < retiredPumps.length(); ++i) {
            CCircuitUnit@ f = ai.GetTeamUnit(retiredPumps[i]);
            if (f !is null && Lifecycle::IsRetiring(f)) return f;
        }
        return null;
    }

    // Military::AiMakeTask asks here first. Spam units join their factory's route
    // while spam is active or while any route still exists (units built just
    // before deactivation still go).
    IUnitTask@ MilitaryMakeTask(CCircuitUnit@ u)
    {
        // Also guards AdoptProducedUnits: mature income must not strip a
        // gathering opener into individual lanes before its power threshold.
        if (FrontOpener::OwnsUnit(u)) return null;
        if (EdgeLanes::IsReleased(u)) return null;   // reached its edge lane's end: normal attacks (owner, 2026-10-17)
        if (IsReleased(u)) return null;              // reached its lane's end: normal attacks (owner, 2026-10-20)
        if (!IsEnabled() || u is null || !(IsSpamDef(u.circuitDef) || IsHoverLaneUnit(u))) return null;
        if (routeByFactory.getSize() == 0) return null;
        const string ukey = "" + u.id;
        int fid = u.GetProducerId();
        CCircuitUnit@ factory = null;
        int saved = -1;
        if (producerOf.get(ukey, saved)) fid = saved;
        if (laneLead.getSize() > 0) fid = int(parseInt(_LaneKey("" + fid)));   // a follower's units run its lead's lane
        if (routeByFactory.exists("" + fid)) @factory = ai.GetTeamUnit(fid);
        if (factory is null) {
            // A known non-spam producer's raiders remain ordinary combat.
            // Only transferred/resurrected units or a destroyed pump fall back.
            if (fid >= 0 && ai.GetTeamUnit(fid) !is null) return null;
            @factory = _NearestSpamFactory(u.GetPos(ai.frame));
            if (factory is null) return null;
            producerOf.set(ukey, factory.id);
        }
        CRouteTask@ task = RouteFor(factory);
        if (task is null) return null;
        // one line per unit joining a lane, so a test knows which units are on lanes
        if (!routedUnits.exists(ukey))
            GenericHelpers::LogUtil("[SpamJoin] unit=" + u.id + " def=" + u.circuitDef.GetName() + " lane="
                + (EdgeLanes::IsEdgeKey("" + factory.id) ? "edge" : ("" + factory.id)), 1);
        routedUnits.set(ukey, factory.id);
        return task;
    }

    // Owner, 2026-10-20: every spam lane, as the edge lanes (EdgeLanes::ReleaseArrived):
    // a unit that has reached its final move order leaves the route task for a native
    // default military task (attack/raid), and MilitaryMakeTask and AdoptProducedUnits
    // never put it back on a lane. Owner, 2026-10-24: "reached" is the route task's own
    // IsAtEnd, within LaneEndRadius (150) of the unit's last lane point (lane offset
    // included), not 400 elmos of the lane's centre end. The edge lab's lane is left
    // to EdgeLanes (the same rule). Every 2 s, O(units on lanes), O(1) each.
    dictionary released;          // unit id string -> true
    int laneReleaseFrame = -1;
    bool IsReleased(CCircuitUnit@ u) { return u !is null && released.exists("" + u.id); }
    // Hand one arrived unit back to normal attacks; one line per unit, so a test can
    // match every hand-back with the unit's final move order (spam_route_watch.lua)
    bool Release(CCircuitUnit@ u, const string &in lane)
    {
        const string key = "" + u.id;
        released.set(key, true);
        routedUnits.delete(key);   // INV-043: leaving the lane on purpose
        const AIFloat3 p = u.GetPos(ai.frame);
        GenericHelpers::LogUtil("[SpamRelease] unit=" + u.id + " def=" + u.circuitDef.GetName() + " lane=" + lane
            + " pos=(" + int(p.x) + "," + int(p.z) + ")", 1);
        IUnitTask@ normal = aiMilitaryMgr.DefaultMakeTask(u);
        return normal !is null && aiMilitaryMgr.TransferUnit(u, normal);
    }
    // Owner, 2026-10-24: a lost lab's lane runs on. Its route task is not aborted (that
    // sent every unit on the field to native scout/raid tasks: Project SD-129, a bombed
    // Hades lab); no unit joins it any more, its units keep their queues to the end and
    // are handed back there as on any lane, and it is aborted once its last unit left.
    array<CRouteTask@> orphanRoutes;
    array<bool> orphanEdge;
    void ReleaseAtLaneEnds()
    {
        if (ai.frame - laneReleaseFrame < 2 * SECOND || (routeByFactory.getSize() == 0 && orphanRoutes.length() == 0)) return;
        laneReleaseFrame = ai.frame;
        int n = 0;
        for (int i = int(orphanRoutes.length()) - 1; i >= 0; --i) {
            CRouteTask@ task = orphanRoutes[i];
            array<CCircuitUnit@>@ us = (task is null || task.IsDead()) ? null : task.GetUnits();
            if (us is null || us.length() == 0) {
                orphanRoutes.removeAt(i); orphanEdge.removeAt(i);   // first: Abort calls OnTaskRemoved
                if (us !is null) task.Abort();
                continue;
            }
            if (!orphanEdge[i] && !Global::Spam::LaneReleaseAtEnd) continue;   // held at the end, as on a live lane
            for (uint j = 0; j < us.length(); ++j)
                if (us[j] !is null && task.IsAtEnd(us[j]) && Release(us[j], orphanEdge[i] ? "edge" : "orphan")) ++n;
        }
        if (!Global::Spam::LaneReleaseAtEnd) return;
        array<string>@ keys = routeByFactory.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            if (EdgeLanes::IsEdgeKey(keys[i])) continue;
            CRouteTask@ task = null;
            if (!routeByFactory.get(keys[i], @task) || task is null || task.IsDead()) continue;
            array<CCircuitUnit@>@ us = task.GetUnits();
            for (uint j = 0; j < us.length(); ++j) {
                CCircuitUnit@ u = us[j];
                if (u is null || !task.IsAtEnd(u)) continue;
                if (Release(u, keys[i])) ++n;
            }
        }
        if (n > 0) GenericHelpers::LogUtil("[Spam] released " + n + " unit(s) at their lane's end to normal attacks", 1);
        if (ai.frame % (60 * SECOND) < 2 * SECOND) {
            array<string>@ ids = released.getKeys();
            for (uint i = 0; i < ids.length(); ++i)
                if (ai.GetTeamUnit(int(parseInt(ids[i]))) is null) released.delete(ids[i]);
        }
    }

    // INV-043 (D-111): a spam unit given its lane stays on it (a unit found on
    // another task names what took it: the owner saw routes cleared at once)
    void CheckRoutedUnits()
    {
        if (ai.frame - routeCheckFrame < 10 * SECOND) return;
        routeCheckFrame = ai.frame;
        array<string>@ keys = routedUnits.getKeys();
        int moved = 0;
        string example = "";
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(int(parseInt(keys[i])));
            if (u is null) { routedUnits.delete(keys[i]); producerOf.delete(keys[i]); continue; }
            IFighterTask@ ft = (u.task is null) ? null : cast<IFighterTask>(u.task);
            if (u.task !is null && u.task.GetType() == Task::Type::PLAYER) { routedUnits.delete(keys[i]); continue; }
            CRouteTask@ rt = (ft is null) ? null : cast<CRouteTask>(ft);
            if (rt !is null) continue;
            ++moved;
            if (example.length() == 0) example = u.circuitDef.GetName() + " " + u.id + " now on task type " + ((u.task is null) ? -1 : int(u.task.GetType())) + (ft is null ? "" : "/" + int(ft.GetFightType()));
            routedUnits.delete(keys[i]);
        }
        if (moved > 0) Invariants::Violation("INV-043", "spam", moved + " spam unit(s) left their lane (" + example + ")");
    }

    void OnFactoryRemoved(CCircuitUnit@ factory)
    {
        if (factory is null) return;
        const string key = "" + factory.id;
        const bool edge = EdgeLanes::IsEdgeKey(key);   // before EdgeLanes forgets its lab
        EdgeLanes::OnFactoryRemoved(factory);
        CRouteTask@ task = null;
        if (routeByFactory.get(key, @task) && task !is null && !task.IsDead()) {
            // owner, 2026-10-24: units on the field keep their lane (orphanRoutes)
            if (task.GetUnits().length() > 0) { orphanRoutes.insertLast(task); orphanEdge.insertLast(edge); }
            else task.Abort();
        }
        routeByFactory.delete(key);
        laneByFactory.delete(key);
        spreadByFactory.delete(key);
        cornerPick.delete(key);
        rimLogged.delete(key);
        EdgeLanes::rimTurn.delete(key);
        for (int i = 0; i < 2; ++i) { cornerX.delete(key + "|" + i); cornerZ.delete(key + "|" + i); }
        repeatTask.delete(key);
        factoryVersion.delete(key);
        pumpLabs.delete(key);
        laneLead.delete(key);
    }

    void OnTaskRemoved(IUnitTask@ task)
    {
        if (task is null) return;
        for (int i = int(orphanRoutes.length()) - 1; i >= 0; --i)
            if (cast<IUnitTask>(orphanRoutes[i]) is task) { orphanRoutes.removeAt(i); orphanEdge.removeAt(i); }
        if (routeByFactory.getSize() == 0) return;
        array<string>@ keys = routeByFactory.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CRouteTask@ t = null;
            if (routeByFactory.get(keys[i], @t) && t is task) routeByFactory.delete(keys[i]);
        }
    }
}  // namespace Spam
