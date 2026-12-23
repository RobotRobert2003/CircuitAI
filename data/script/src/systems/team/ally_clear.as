// Ally clear (owner, 2026-10-17): TECH and AIR may reclaim an allied SMRTBARb's
// T1 porc and T1 eco that stand in their planned construction-turret blocks,
// T2 factories and spam factories. Human allies are never touched.
#include "../../define.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "roster.as"

/******************************************************************************

ALLY CLEAR

Scripts can only reclaim units they own, so this reuses the GeoRelease
hand-over (geo_release.as): the planner asks, the allied owner gives its own
matching buildings, the planner reclaims them as its own and keeps the metal.

  1. TECH (TechFactories::ReadyCluster) or AIR (AirLayout::Activate) is about
     to give up a planned site because it is blocked; TECH's economy ground
     (Layout::AllyClearEco: the turret box, the box grown behind it and the
     forward cluster) is asked about whenever it places economy. Before relocating it
     calls Hold(key, centre, halfX, halfZ): the first call broadcasts
     allyclear|request|key|x|z|hx|hz to the allied SMRTBARbs and holds the
     site for ReplySeconds.
  2. Each allied SMRTBARb (any role) answers: its own finished or unfinished
     units of the allowed definitions whose footprint overlaps the rectangle
     are given to the requester (GiveUnits), then allyclear|grant|key|ids.
     A stuck T3's request ("t3." keys, owner 2026-12-16) is answered instead by
     reclaiming them in place with the owner's own construction turrets and
     builders (T3Unstick::AllyReclaim); nothing is given.
     Energy buildings stay while the owner is stalling energy.
  3. The requester's builders reclaim the given units (BuilderTask, at most two
     builders each); the site is held until they are gone or ReclaimSeconds
     pass. Then the planner's own checks decide: the site is buildable again,
     or it relocates as before.

A site is asked about once per RetrySeconds. Allowed: Global::Team::AllyClearPorc
and AllyClearEco (owner's lists, 2026-10-17), AllyClearTurrets (T1 construction
turrets) and AllyClearIntel (T2 radars and jammers) (owner, 2026-10-20).

******************************************************************************/
namespace Team {
namespace AllyClear {
    const string Prefix = "allyclear|";

    class Req {
        string key;
        AIFloat3 centre;
        int sent = -1, replyUntil = 0, reclaimUntil = 0;
        array<int> units;   // offered IDs; resolve after engine UnitGiven
        dictionary received; // id -> first received identity; reject later ID reuse
    }
    dictionary reqs;          // key -> Req@
    dictionary allowed;       // def name -> true
    bool allowedReady = false;
    dictionary reclaimTask;   // unit id -> IUnitTask@

    bool Enabled() { return Global::Team::AllyClearEnabled; }
    bool t3Requests = false;  // T3Unstick asked from this AI (any role)
    bool IsT3Key(const string &in key) { return key.findFirst("t3.") == 0; }
    // TECH's T3 reclaim squad is on for this request (owner, 2026-11-18; tech_air_squads.as): fusion
    // reactors are given too (T3Unstick::SquadClearable), and only that squad reclaims them
    bool IsSquadKey(const string &in key) { return IsT3Key(key) && key.length() > 2 && key.substr(key.length() - 2) == ".s"; }
    // key "t3.<unit>.<round, 0-based>[.s]": the round's wider list applies to allied buildings too
    bool T3Eligible(const string &in key, const string &in name)
    {
        if (!IsT3Key(key)) return false;
        array<string>@ f = key.split(".");
        const int round = (f.length() >= 3) ? parseInt(f[2]) + 1 : 1;
        return IsSquadKey(key) ? T3Unstick::SquadClearable(name, round) : T3Unstick::Clearable(name, round);
    }
    // Lolcannon site clearing (owner, 2026-11-18; lolcannon_clear.as): key "lc.<team>.<round>[.f]" from FRONT or
    // TECH; the owner gives only what LolCannonClear::AllyGive allows (owner 2026-12-18: T3 unstick's list of round
    // PopupRound, porc 500+ behind its own porc front line, T2 pop-up porc and heavy pop-up artillery ClearDeepMargin
    // behind it; with ".f" also fusions, each only while its energy stays FusionEnergyMargin above its lolcannon gate)
    bool lcRequests = false;
    bool IsLolKey(const string &in key) { return key.findFirst("lc.") == 0; }
    // FRONT gantry site clearing (owner, 2026-11-18; front_gantry_clear.as): key "fg.<team>.<round>"; the
    // owner gives what FrontGantryClear::Judge allows on its side (porc 500+ behind its own porc front line, eco,
    // turrets, walls, T2 intel)
    bool fgRequests = false;
    bool IsGantryKey(const string &in key) { return key.findFirst("fg.") == 0; }
    // TECH gantry front clearing (owner, 2026-11-27; roles/tech/tech_gantry_front.as): key "gf.<team>.<slot>.<round>";
    // the owner gives what T3 unstick would take from round PopupRound (T1 porc and eco, construction turrets, T2 flak,
    // pop-up porc and artillery, intel, converters, walls, storage, advanced solars), never fusions, and no mexes
    // (their spot stays and would be built on again; new gantry sites keep spots out of their exits, IsExitClear)
    bool gfRequests = false;
    // AIR eco pad v13 (owner 2026-12-04, air_eco_layout.as): key "ap.<team>.<site>" takes the same rule (GantryFrontKind:
    // no mex, fusion or AFUS, real overlaps only): the AIR pad reclaims allied structures on its sites as the gantry front does
    bool IsFrontKey(const string &in key) { return key.findFirst("gf.") == 0 || key.findFirst("ap.") == 0; }
    bool GantryFrontKind(const string &in name)
    {
        return T3Unstick::Clearable(name, Global::T3Unstick::PopupRound) && !UnitHelpers::IsAnyFusionReactor(name)
            && Global::T3Unstick::MexClear.find(name) < 0;
    }
    bool IsRequester()
    {
        return Enabled() && (t3Requests || lcRequests || fgRequests || gfRequests || Global::AISettings::Role == AiRole::TECH || Global::AISettings::Role == AiRole::AIR);
    }
    bool Allowed(const string &in name)
    {
        if (!allowedReady) {
            for (uint i = 0; i < Global::Team::AllyClearPorc.length(); ++i) allowed.set(Global::Team::AllyClearPorc[i], true);
            for (uint i = 0; i < Global::Team::AllyClearEco.length(); ++i) allowed.set(Global::Team::AllyClearEco[i], true);
            for (uint i = 0; i < Global::Team::AllyClearTurrets.length(); ++i) allowed.set(Global::Team::AllyClearTurrets[i], true);
            for (uint i = 0; i < Global::Team::AllyClearIntel.length(); ++i) allowed.set(Global::Team::AllyClearIntel[i], true);
            allowedReady = true;
        }
        return allowed.exists(name);
    }
    bool IsEco(const string &in name) { return Global::Team::AllyClearEco.find(name) >= 0; }

    // Handles are retained for identity, not authority. Native membership must
    // still match before any engine-facing read or order. O(1) average per check.
    bool LiveReclaim(IUnitTask@ task, CCircuitUnit@ target)
    {
        if (task is null || task.IsDead() || !ai.IsOwnedUnit(target)) return false;
        IBuilderTask@ bt = cast<IBuilderTask>(task);
        return bt !is null && Task::BuildType(bt.GetBuildType()) == Task::BuildType::RECLAIM && bt.target is target;
    }

    CCircuitUnit@ Received(Req@ r, int id)
    {
        if (r is null || ai.frame >= r.reclaimUntil) return null;
        CCircuitUnit@ u = ai.GetTeamUnit(id);
        if (!ai.IsOwnedUnit(u) || u.circuitDef.IsMobile()) return null;
        CCircuitUnit@ original = null;
        if (r.received.get("" + id, @original)) return original is u ? u : null;
        // An offer can arrive before UnitGiven. Admit only an eligible blocker,
        // and remember the first owned identity for the lifetime of this request.
        const string name = u.circuitDef.GetName();
        if (IsLolKey(r.key) ? !LolCannonClear::KeyKind(r.key, name)
            : IsGantryKey(r.key) ? !FrontGantryClear::Kind(name)
            : IsFrontKey(r.key) ? !GantryFrontKind(name) : !(Allowed(name) || T3Eligible(r.key, name))) return null;
        r.received.set("" + id, @u);
        return u;
    }

    // ---------------------------------------------------------------- requester

    // True while the site should wait instead of relocating
    bool Hold(const string &in key, const AIFloat3 &in centre, float halfX, float halfZ)
    {
        // T3Unstick (owner, 2026-10-20): any role may ask to free a penned T3
        if (Enabled() && IsT3Key(key)) t3Requests = true;
        if (Enabled() && IsLolKey(key)) lcRequests = true;
        if (Enabled() && IsGantryKey(key)) fgRequests = true;
        if (Enabled() && IsFrontKey(key)) gfRequests = true;
        if (!IsRequester()) return false;
        Req@ r = null;
        if (reqs.get(key, @r) && r !is null) {
            if (ai.frame < r.replyUntil) return true;
            if (Pending(r) && ai.frame < r.reclaimUntil) return true;
            if (ai.frame - r.sent < int(Global::Team::AllyClearRetrySeconds) * SECOND) return false;
        }
        // only allied SMRTBARbs can answer; none known: nothing to wait for
        array<Team::Roster::Entry@>@ allies = Team::Roster::All();
        bool any = false;
        for (uint i = 0; i < allies.length() && !any; ++i) any = allies[i] !is null && allies[i].teamId != ai.teamId;
        if (!any) return false;
        @r = Req();
        r.key = key; r.centre = centre; r.sent = ai.frame;
        r.replyUntil = ai.frame + int(Global::Team::AllyClearReplySeconds) * SECOND;
        r.reclaimUntil = r.replyUntil + int(Global::Team::AllyClearReclaimSeconds) * SECOND;
        reqs.set(key, @r);
        AiSendMessage(Prefix + "request|" + key + "|" + int(centre.x) + "|" + int(centre.z) + "|" + int(halfX) + "|" + int(halfZ));
        GenericHelpers::LogUtil("[AllyClear] asked the allied SMRTBARbs to clear " + key + " at (" + int(centre.x) + "," + int(centre.z)
            + ") " + int(halfX * 2) + "x" + int(halfZ * 2), 1);
        return true;
    }
    // True while a request made by Hold still waits for answers or reclaims (asks nothing)
    bool Busy(const string &in key)
    {
        Req@ r = null;
        if (!reqs.get(key, @r) || r is null) return false;
        return ai.frame < r.replyUntil || (Pending(r) && ai.frame < r.reclaimUntil);
    }
    // The buildings an ally gave us for `key` that are still ours and standing (TECH gantry front clearing pulls
    // construction turrets onto them). O(given).
    array<int>@ Granted(const string &in key)
    {
        array<int> ids;
        Req@ r = null;
        if (!reqs.get(key, @r) || r is null) return ids;
        for (uint i = 0; i < r.units.length(); ++i) if (Received(r, r.units[i]) !is null) ids.insertLast(r.units[i]);
        return ids;
    }
    bool Pending(Req@ r)
    {
        if (r is null) return false;
        for (uint i = 0; i < r.units.length(); ++i) if (Received(r, r.units[i]) !is null) return true;
        return false;
    }

    // The buildings the allies gave us for request `key` that still stand (ours), for the requester's own
    // crew (lolcannon_clear.as, owner 2026-11-24: the whole crew reclaims them, not two builders each). O(given).
    void ReceivedUnits(const string &in key, array<CCircuitUnit@> &inout res)
    {
        res.resize(0);
        Req@ r = null;
        if (!reqs.get(key, @r) || r is null) return;
        for (uint i = 0; i < r.units.length(); ++i) {
            CCircuitUnit@ g = Received(r, r.units[i]);
            if (g !is null) res.insertLast(g);
        }
    }
    // A reclaim the requester's crew started on a given building: BuilderTask joins it instead of starting its own
    void NoteReclaim(CCircuitUnit@ g, IUnitTask@ t)
    {
        if (g !is null && t !is null) reclaimTask.set("" + g.id, @t);
    }

    // Builder::AiMakeTask asks here: reclaim the nearest unit an ally gave us
    IUnitTask@ BuilderTask(CCircuitUnit@ u)
    {
        if (!IsRequester() || !ai.IsOwnedUnit(u) || !u.circuitDef.IsMobile() || reqs.getSize() == 0) return null;
        IBuilderTask@ current = u.task is null ? null : cast<IBuilderTask>(u.task);
        if (current !is null && Task::BuildType(current.GetBuildType()) < Task::BuildType::REPAIR) return null;
        CCircuitUnit@ best = null;
        bool bestT3 = false;
        float bestSq = 1.0e30f;
        array<string>@ keys = reqs.getKeys();
        for (uint k = 0; k < keys.length(); ++k) {
            Req@ r = null;
            if (!reqs.get(keys[k], @r) || r is null) continue;
            for (uint i = 0; i < r.units.length(); ++i) {
                CCircuitUnit@ g = Received(r, r.units[i]);
                if (g is null || g is u) continue;
                if (UnitHelpers::IsAnyFusionReactor(g.circuitDef.GetName()) && IsSquadKey(keys[k])
                    && !T3Eligible(keys[k].substr(0, keys[k].length() - 2), g.circuitDef.GetName())) continue;   // squad-only fusion (SquadTask)
                IUnitTask@ live = null;
                if (reclaimTask.get("" + g.id, @live) && LiveReclaim(live, g)) {
                    if (live.GetUnits().length() < 2) return live;
                    continue;
                }
                if (!aiTerrainMgr.CanReachAt(u, g.GetPos(ai.frame), u.circuitDef.GetBuildDistance())) continue;
                const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), g.GetPos(ai.frame));
                if (sq < bestSq) { bestSq = sq; @best = g; bestT3 = IsT3Key(keys[k]); }
            }
        }
        if (best is null) return null;
        // a building given for a stuck T3: TECH's T1 energy storage exception applies (owner, 2026-11-18)
        IUnitTask@ t = bestT3 ? T3Unstick::EnqueueReclaim(best, 60 * SECOND, false)
                              : aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH, best, 60 * SECOND));
        if (t is null || t.IsDead()) return null;
        if (!ai.IsOwnedUnit(best)) { aiBuilderMgr.AbortTask(t); return null; }   // given back or gone meanwhile
        reclaimTask.set("" + best.id, @t);
        // recorded either way: if this builder went, others join the task
        return ai.IsOwnedUnit(u) ? t : null;
    }

    // TECH's T3 reclaim squad (T3Unstick::SquadTask): the nearest building an ally gave us for a T3,
    // fusions included, at most `cap` on one. O(requests x given).
    IUnitTask@ SquadTask(CCircuitUnit@ u, int cap)
    {
        if (!ai.IsOwnedUnit(u) || reqs.getSize() == 0) return null;
        CCircuitUnit@ best = null;
        float bestSq = 1.0e30f;
        array<string>@ keys = reqs.getKeys();
        for (uint k = 0; k < keys.length(); ++k) {
            Req@ r = null;
            if (!IsT3Key(keys[k]) || !reqs.get(keys[k], @r) || r is null) continue;
            for (uint i = 0; i < r.units.length(); ++i) {
                CCircuitUnit@ g = Received(r, r.units[i]);
                if (g is null || g is u) continue;
                IUnitTask@ live = null;
                if (reclaimTask.get("" + g.id, @live) && LiveReclaim(live, g)) {
                    if (live is u.task) return live;
                    if (int(live.GetUnits().length()) >= cap) continue;
                }
                const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), g.GetPos(ai.frame));
                if (sq < bestSq) { bestSq = sq; @best = g; }
            }
        }
        if (best is null) return null;
        IUnitTask@ live = null;
        if (reclaimTask.get("" + best.id, @live) && LiveReclaim(live, best)) return live;
        IUnitTask@ t = T3Unstick::EnqueueReclaim(best, 60 * SECOND, true);
        if (t is null || t.IsDead()) return null;
        if (!ai.IsOwnedUnit(best)) { aiBuilderMgr.AbortTask(t); return null; }
        reclaimTask.set("" + best.id, @t);
        return ai.IsOwnedUnit(u) ? t : null;
    }

    // ---------------------------------------------------------------- owner

    bool HandleMessage(const string &in message, int sender)
    {
        if (message.findFirst(Prefix) != 0) return false;
        array<string>@ f = message.split("|");
        if (f.length() < 3) return true;
        if (f[1] == "request" && f.length() >= 7) {
            if (!Enabled() || sender == ai.teamId) return true;
            Team::Roster::Entry@ who = Team::Roster::Get(sender);
            const bool t3 = IsT3Key(f[2]);   // T3Unstick: any SMRTBARb role, and its wider list (turrets, T2 flak/arty)
            const bool lc = IsLolKey(f[2]);   // lolcannon site (FRONT or TECH asks): LolCannonClear::Kind only
            const bool fg = IsGantryKey(f[2]);   // FRONT gantry site: FrontGantryClear::Judge decides on our side
            const bool gf = IsFrontKey(f[2]);    // TECH gantry front: GantryFrontKind
            if (who is null || (!t3 && !lc && !fg && !gf && who.role != AiRole::TECH && who.role != AiRole::AIR)) return true;
            if (fg) FrontGantryClear::PrepareJudge();
            if (f[2].length() == 0 || f[2].findFirst(",") >= 0) return true;   // a malformed key could not be granted back
            const float x = float(parseInt(f[3])), z = float(parseInt(f[4]));
            const float hx = float(parseInt(f[5])), hz = float(parseInt(f[6]));
            const bool keepEnergy = aiEconomyMgr.isEnergyStalling;
            array<CCircuitUnit@> give;
            array<int> ids;
            array<Id>@ own = ai.GetOwnedUnitIds();
            for (uint i = 0; i < own.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(own[i]);
                if (!ai.IsOwnedUnit(u) || u.circuitDef.IsMobile()) continue;
                const string name = u.circuitDef.GetName();
                const bool fusion = UnitHelpers::IsAnyFusionReactor(name);
                const bool eligible = lc ? LolCannonClear::AllyGive(u, f[2]) : fg ? FrontGantryClear::Kind(name)
                    : gf ? GantryFrontKind(name) : (Allowed(name) || T3Eligible(f[2], name));
                if (!eligible || (keepEnergy && (IsEco(name) || fusion))) continue;
                if (aiBuilderMgr.IsReclaimProtected(u.circuitDef)) continue;   // never hand over what we may not reclaim ourselves
                const AIFloat3 p = u.GetPos(ai.frame);
                const float rx = float(u.circuitDef.GetFootprintX()) * SQUARE_SIZE;   // half the footprint, elmos
                const float rz = float(u.circuitDef.GetFootprintZ()) * SQUARE_SIZE;
                if (abs(p.x - x) > hx + rx || abs(p.z - z) > hz + rz) continue;
                // a gantry front takes only real overlaps: a footprint touching its edge stays (headless 11-27: 7 edge
                // touchers given, none inside)
                if (gf && (abs(p.x - x) >= hx + rx || abs(p.z - z) >= hz + rz)) continue;
                if (fg) {
                    // never our front porc, a factory's porc cluster or a critical structure (same rules as the asker's)
                    string why;
                    if (!FrontGantryClear::Judge(u, why)) continue;
                    GenericHelpers::LogUtil("[GantryClear] giving " + name + " " + u.id + " at (" + int(p.x) + "," + int(p.z) + ")"
                        + (FrontGantryClear::IsPorc(name) || FrontGantryClear::IsWall(name) ? " behind line +" + int(FrontGantryClear::RearDepth(p)) : "")
                        + " to team " + sender + " for its gantry (" + f[2] + ")", 1);
                }
                if (gf) GenericHelpers::LogUtil("[GantryFront] giving " + name + " " + u.id + " at (" + int(p.x) + "," + int(p.z)
                    + ") to team " + sender + ": it stands in front of that team's gantry (" + f[2] + ")", 1);
                give.insertLast(u); ids.insertLast(u.id);
            }
            if (give.length() == 0) return true;
            if (t3) {
                // Owner 2026-12-16: a stuck allied T3's blockers are reclaimed here, by our own construction
                // turrets in reach and builders (T3Unstick::AllyReclaim), not given away; same lists as before.
                const string started = T3Unstick::AllyReclaim(give, f[2]);
                GenericHelpers::LogUtil("[AllyClear] reclaiming " + ids.length() + " building(s) in " + f[2] + " for "
                    + Team::Roster::RoleName(who.role) + " team " + sender + " in place:" + started, 1);
                return true;
            }
            ai.GiveUnits(give, sender);
            string list = "";
            for (uint i = 0; i < ids.length(); ++i) list += (i > 0 ? "," : "") + ids[i];
            AiSendMessage(Prefix + "grant|" + f[2] + "|" + list, sender);
            GenericHelpers::LogUtil("[AllyClear] gave " + ids.length() + " building(s) in " + f[2] + " to "
                + Team::Roster::RoleName(who.role) + " team " + sender + " to reclaim: " + list, 1);
            return true;
        }
        if (f[1] == "grant" && f.length() >= 4) {
            if (sender == ai.teamId || Team::Roster::Get(sender) is null) return true;
            Req@ r = null;
            if (!reqs.get(f[2], @r) || r is null) return true;
            array<string>@ ids = f[3].split(",");
            if (ids is null) return true;
            for (uint i = 0; i < ids.length(); ++i) {
                if (ids[i].length() == 0) continue;
                const int id = parseInt(ids[i]);
                if (id > 0 && r.units.find(id) < 0) r.units.insertLast(id);
            }
            GenericHelpers::LogUtil("[AllyClear] team " + sender + " gave " + ids.length() + " building(s) in " + f[2] + "; reclaiming", 1);
            return true;
        }
        return true;
    }
}  // namespace AllyClear
}  // namespace Team
