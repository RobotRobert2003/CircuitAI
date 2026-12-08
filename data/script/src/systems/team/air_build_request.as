// FRONT side of the air-built high-ground artillery (owner, 2026-12-01 / 12-02).
//
// Owner 2026-12-02: "I intended the code change to cover all 3 factions t1 static arti turrets and all 3 factions
// t2 heavy static arti turrets." Every FRONT static artillery gun whose higher ground (HighGroundSite) no ground
// builder can stand within build distance of is asked of an AIR ally: T1 guns (Gauntlet armguard, Agitator corpun,
// Amputator legcluster) by its T1 air constructors, T2 guns (Rattlesnake armamb, Persecutor cortoast, Eviscerator
// legacluster) by its T2 air constructors (systems/team/air_artillery.as is the AIR side). Callers:
//   - porc cluster counter guns (front_porc_cluster_counter.as), key "pc:<cluster>";
//   - FRONT forward agitator / special porc guns (front_agitator.as), key "ag:<spot id>";
//   - commander group pad and tactical artillery (native CommanderPad.cpp ArtilleryHighGround), key "cp:<cell>":
//     drained once a second from aiBuilderMgr.CommanderAirAsk*, answered with CommanderAirResult.
// The commander group's T1 constructor puts a nano turret within its range of the site once an AIR took a job
// (front_porc_cluster_counter.as AirNano, through its seat job machinery).
//
// One request per key; no answer in AirBuildAckSeconds: the next AIR (HeavyAirEscort::PickAir); none, a refusal from
// every AIR or a failed build: the key ends "failed" and its caller builds on the ground site, with no new request
// for that key for AirBuildRetrySeconds. A built gun "serves" its key for AirBuildServeSeconds.
// Owner 2026-12-07: an AIR with no free air constructor of the tier answers "wait" (it builds one); the request then
// holds for the AIR's wait plus AirBuildAckSeconds before it counts as unanswered. A commander group ask within
// AirBuildMergeRadius of a pending ask of the same tier rides on it (alsoNative): one gun, one crew, one answer each.
// Cost: requests are rare (one per artillery placement that finds air-only ground); Tick walks the live requests
// (a handful) once a second; one message per request, ack and end.
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"

namespace AirBuildRequest {
    class Req {
        int serial = -1;
        string key;
        int tier = 1;
        AIFloat3 site;
        int team = -1;             // the AIR asked now
        array<int> tried;          // AIRs that refused or never answered
        int sentFrame = 0;
        int ackFrame = -1;
        bool nanoDone = false;
        int nanoTries = 0;
        int nativeKey = -1;        // "cp:" keys: the native ask's key
        array<int> alsoNative;     // owner 2026-12-07: native asks merged into this one (answered with it)
        int waitUntil = -1;        // owner 2026-12-07: the AIR said "wait": no ack timeout before this frame
        // owner 2026-12-05 (AirBuildTrade): the AIR traded us its air constructors; we own the order and the crew
        bool traded = false;
        CCircuitDef@ gun;
        IUnitTask@ task;
        array<int> crew;           // traded air constructor ids, ours or still being handed over
        int crewFrame = -1;        // frame the last crew was promised (hand-over grace)
        int lastAsk = 0;           // frame of the last ask for a crew
        int target = -1;           // the frame, once placed
        int until = 0;
        // owner 2026-12-07: threat/AA check (Work's Danger) and the nano hand-off
        dictionary crewHp;         // crew id -> health fraction last second
        int dangerUntil = -1;      // in danger until this frame
        bool crewOff = false;      // the crew flew home: the nanos finish the frame
        IUnitTask@ offTask;        // the crew's wait while away
        int offMove = -1;          // frame the move home was last given
        AIFloat3 nanoAt = AIFloat3(-1.0f, 0.0f, -1.0f);   // the nano turret site ordered (AirTick)
        int nanoFrame = -1;
        AIFloat3 nanoAvoid = AIFloat3(-1.0f, 0.0f, -1.0f);  // the second search skips ring points near this
        bool nanoRedone = false;   // the second search ran (once per request)
        int lost = 0;              // traded air constructors killed on this request (AirBuildMaxLost)
    }
    array<Req@> reqs;
    dictionary served;             // key -> frame an AIR's gun stood there
    dictionary failed;             // key -> frame air building failed (the ground site is used then)
    array<string> endedKeys;       // ended since the callers last drained them (PopEnded)
    array<bool> endedBuilt;
    int serialNext = 0;
    array<int> spare;              // traded air constructors whose job ended: used first for our next air-only gun

    void Log(const string &in s) { GenericHelpers::LogUtil("[AirBuild] " + s, 1); }
    string At(const AIFloat3 &in p) { return "(" + int(p.x) + "," + int(p.z) + ")"; }
    bool On() { return Global::RoleSettings::Front::AirBuildEnabled && Global::RoleSettings::Front::ArtilleryHighGround; }

    void Reset() {
        reqs.resize(0); served.deleteAll(); failed.deleteAll(); endedKeys.resize(0); endedBuilt.resize(0); spare.resize(0);
    }

    // The highest buildable spot near `site` that no ground standing spot of b reaches, when b reaches no higher
    // ground at all, or (owner 2026-12-04) only ground ArtilleryHighGroundAirPrefer or more below it; air-only
    // spots may lie up to ArtilleryHighGroundAirForward ahead (x < 0: none, or air building off)
    AIFloat3 AirSite(CCircuitDef@ d, const AIFloat3 &in site, CCircuitUnit@ b, const AIFloat3 &in enemy) {
        if (!On() || d is null || b is null) return AIFloat3(-1.0f, 0.0f, -1.0f);
        const AIFloat3 fwd(enemy.x - site.x, 0.0f, enemy.z - site.z);
        return aiBuilderMgr.HighGroundAirSite(d, site, b, fwd, Global::RoleSettings::Front::ArtilleryHighGroundRadius,
            Global::RoleSettings::Front::ArtilleryHighGroundGain, Global::RoleSettings::Front::ArtilleryHighGroundForward,
            Global::RoleSettings::Front::ArtilleryHighGroundAirForward, Global::RoleSettings::Front::ArtilleryHighGroundAirPrefer,
            Global::RoleSettings::Front::ArtilleryHighGroundFarRadius, Global::RoleSettings::Front::ArtilleryHighGroundFarGain);
    }
    // AirSite towards the enemy start nearest `site`
    AIFloat3 AirSiteAhead(CCircuitDef@ d, const AIFloat3 &in site, CCircuitUnit@ b) {
        array<AIFloat3> enemies = Lanes::EnemyStarts();
        if (enemies.length() == 0) return AIFloat3(-1.0f, 0.0f, -1.0f);
        AIFloat3 enemy = enemies[0];
        for (uint e = 1; e < enemies.length(); ++e) if (MapHelpers::SqDist(site, enemies[e]) < MapHelpers::SqDist(site, enemy)) enemy = enemies[e];
        return AirSite(d, site, b, enemy);
    }

    bool Recent(dictionary@ d, const string &in key, int seconds) {
        int64 f = -1;
        return d.get(key, f) && int64(ai.frame) - f < int64(seconds) * SECOND;
    }
    bool Served(const string &in key) { return Recent(served, key, Global::RoleSettings::Front::AirBuildServeSeconds); }
    bool FailedRecently(const string &in key) { return Recent(failed, key, Global::RoleSettings::Front::AirBuildRetrySeconds); }
    Req@ Find(const string &in key, int serial) {
        for (uint i = 0; i < reqs.length(); ++i)
            if (reqs[i] !is null && (serial >= 0 ? reqs[i].serial == serial : reqs[i].key == key)) return reqs[i];
        return null;
    }
    bool Pending(const string &in key) { return Find(key, -1) !is null; }
    // owner 2026-12-07: a live request of `tier` whose site lies within AirBuildMergeRadius of `site` (null: none,
    // merging off, or no valid site). One pass over the live requests (a handful).
    Req@ NearPending(int tier, const AIFloat3 &in site) {
        const float radius = Global::RoleSettings::Front::AirBuildMergeRadius;
        if (radius <= 0.0f || site.x < 0.0f || site.z < 0.0f) return null;
        const int t = tier >= 2 ? 2 : 1;
        for (uint i = 0; i < reqs.length(); ++i) {
            Req@ r = reqs[i];
            if (r is null || r.tier != t) continue;
            if (MapHelpers::SqDist(r.site, site) <= radius * radius) return r;
        }
        return null;
    }

    bool Send(Req@ r) {
        const int air = HeavyAirEscort::PickAir(r.site, r.tried);
        if (air < 0) return false;
        r.team = air; r.sentFrame = ai.frame;
        AiSendMessage("barbairbuild|req|" + r.serial + "|" + r.tier + "|" + int(r.site.x) + "|" + int(r.site.z), air);
        Log(r.key + ": high ground " + At(r.site) + " out of our builders' reach; asked AIR team " + air
            + " for a T" + r.tier + " gun by air (request " + r.serial + ")");
        return true;
    }
    // True when the gun for `key` is (or is now being) asked of an AIR; false: build on the ground site.
    bool Try(const string &in key, int tier, const AIFloat3 &in airSite) {
        if (!On() || airSite.x < 0.0f || FailedRecently(key)) return false;
        if (Pending(key)) return true;
        Req@ r = Req(); r.serial = ++serialNext; r.key = key; r.tier = tier >= 2 ? 2 : 1; r.site = airSite;
        if (Global::RoleSettings::Front::AirBuildTrade && TakeSpare(r) > 0) {
            r.traded = true; r.team = ai.teamId; r.ackFrame = ai.frame; r.lastAsk = ai.frame;
            r.until = ai.frame + Global::RoleSettings::Front::AirBuildJobSeconds * SECOND;
            reqs.insertLast(r);
            Log(key + ": high ground " + At(airSite) + " out of our builders' reach; our traded air constructors build "
                + r.gun.GetName() + " (request " + r.serial + ")");
            return true;
        }
        if (!Send(r)) { Log(key + ": no AIR ally to build high ground " + At(airSite) + " by air"); return false; }
        reqs.insertLast(r);
        return true;
    }
    void End(Req@ r, bool built, const string &in why) {
        if (r is null) return;
        if (r.traded) Release(r, built);
        if (built) served.set(r.key, int64(ai.frame));
        else failed.set(r.key, int64(ai.frame));
        if (r.nativeKey >= 0) aiBuilderMgr.CommanderAirResult(r.nativeKey, built);   // native keeps its own state
        else { endedKeys.insertLast(r.key); endedBuilt.insertLast(built); }
        for (uint m = 0; m < r.alsoNative.length(); ++m)
            if (r.alsoNative[m] >= 0) aiBuilderMgr.CommanderAirResult(r.alsoNative[m], built);
        Log(r.key + ": air request " + r.serial + (built ? " built" : " failed") + " (" + why + ")"
            + (built ? "" : "; the gun goes on the ground site next"));
        const int at = reqs.findByRef(r);
        if (at >= 0) reqs.removeAt(at);
    }
    // The next ended request whose key starts with `prefix` (its owner clears holds / marks cover); false: none
    bool PopEnded(const string &in prefix, string &out key, bool &out built) {
        key = ""; built = false;
        for (uint i = 0; i < endedKeys.length(); ++i) {
            if (endedKeys[i].findFirst(prefix) != 0) continue;
            key = endedKeys[i]; built = endedBuilt[i];
            endedKeys.removeAt(i); endedBuilt.removeAt(i);
            return true;
        }
        return false;
    }

    // From AirArtillery::HandleMessage (the AIR's replies)
    void Reply(const string &in kind, int serial, const string &in arg, const string &in ids, int fromTeam) {
        Req@ r = Find("", serial);
        if (r is null || r.team != fromTeam) {   // a late answer to a request we gave up or moved on: release that AIR's crew
            if (kind == "ack" && ids.length() > 0) {   // traded: they are ours already, kept for the next air-only gun
                array<string>@ parts = ids.split(",");
                for (uint i = 0; i < parts.length(); ++i) { const int id = parseInt(parts[i]); if (id >= 0 && spare.find(id) < 0) spare.insertLast(id); }
            } else if (kind == "ack" || kind == "wait") AiSendMessage("barbairbuild|cancel|" + serial, fromTeam);
            return;
        }
        if (kind == "ack" && ids.length() > 0) {
            r.ackFrame = ai.frame; r.traded = true; r.crewFrame = ai.frame;
            if (r.gun is null) @r.gun = ai.GetCircuitDef(arg);
            if (r.until == 0) r.until = ai.frame + Global::RoleSettings::Front::AirBuildJobSeconds * SECOND;
            array<string>@ parts = ids.split(",");
            for (uint i = 0; i < parts.length(); ++i) { const int id = parseInt(parts[i]); if (id >= 0 && r.crew.find(id) < 0) r.crew.insertLast(id); }
            Log(r.key + ": AIR team " + fromTeam + " traded us air constructors " + ids + " to build " + arg + " (request " + serial + ")");
        }
        else if (kind == "ack") { r.ackFrame = ai.frame; Log(r.key + ": AIR team " + fromTeam + " builds " + arg + " by air (request " + serial + ")"); }
        else if (kind == "wait") {   // owner 2026-12-07: none free now; the AIR builds one and answers within <arg> s
            int secs = parseInt(arg);
            if (secs <= 0) secs = Global::RoleSettings::Front::AirBuildWaitSeconds;
            if (secs > 600) secs = 600;
            r.waitUntil = ai.frame + (secs + Global::RoleSettings::Front::AirBuildAckSeconds) * SECOND;
            Log(r.key + ": AIR team " + fromTeam + " has no free air constructor now; it builds one, we wait up to " + secs
                + " s before the ground site (request " + serial + ")");
        }
        else if (kind == "nack" && r.traded) {   // a re-ask for a lost crew: the job stands, the next ask comes in AirBuildReaskSeconds
            r.tried.insertLast(fromTeam); Log(r.key + ": AIR team " + fromTeam + " refused a new crew (" + arg + ")");
            if (!Send(r)) Log(r.key + ": no AIR has a free air constructor now; asking again in " + Global::RoleSettings::Front::AirBuildReaskSeconds + " s");
        }
        else if (kind == "nack") { r.tried.insertLast(fromTeam); Log(r.key + ": AIR team " + fromTeam + " refused (" + arg + ")"); if (!Send(r)) End(r, false, "no AIR took it"); }
        else if (kind == "done") End(r, true, "AIR gun " + arg);
        else if (kind == "fail") End(r, false, arg);
    }

    // CommanderGroup::Update, once a second (FRONT): the commander group's native asks, then answers that never came.
    void Tick() {
        if (Global::AISettings::Role != AiRole::FRONT) return;
        const int n = aiBuilderMgr.CommanderAirAskCount();
        for (int i = 0; i < n; ++i) {
            const int nk = aiBuilderMgr.CommanderAirAskKey(i);
            const string key = "cp:" + nk;
            if (Pending(key)) continue;
            // owner 2026-12-07: one gun, one ask: a pending ask of the tier this near takes this one along
            Req@ near = NearPending(aiBuilderMgr.CommanderAirAskTier(i), aiBuilderMgr.CommanderAirAskSite(i));
            if (near !is null) {
                if (near.alsoNative.find(nk) < 0 && near.nativeKey != nk) near.alsoNative.insertLast(nk);
                Log(key + ": rides on " + near.key + " (request " + near.serial + ", same tier within "
                    + int(Global::RoleSettings::Front::AirBuildMergeRadius) + ")");
                continue;
            }
            if (!Try(key, aiBuilderMgr.CommanderAirAskTier(i), aiBuilderMgr.CommanderAirAskSite(i))) {
                aiBuilderMgr.CommanderAirResult(nk, false);   // no AIR: the group builds on the ground site
                continue;
            }
            Req@ r = Find(key, -1);
            if (r !is null) r.nativeKey = nk;
        }
        if (n > 0) aiBuilderMgr.CommanderAirAsksClear();
        for (int i = int(reqs.length()) - 1; i >= 0; --i) {
            Req@ r = reqs[i];
            if (r is null) { reqs.removeAt(i); continue; }
            if (r.traded) { Work(r); continue; }
            if (r.ackFrame < 0 && ai.frame - r.sentFrame > Global::RoleSettings::Front::AirBuildAckSeconds * SECOND
                && ai.frame > r.waitUntil) {   // owner 2026-12-07: an AIR that said "wait" gets its wait
                r.tried.insertLast(r.team);
                Log(r.key + ": AIR team " + r.team + " did not answer request " + r.serial);
                if (!Send(r)) End(r, false, "no AIR answered");
                continue;
            }
            if (r.ackFrame >= 0 && ai.frame - r.ackFrame > (Global::RoleSettings::Front::AirBuildOrderSeconds + 30) * SECOND) {
                AiSendMessage("barbairbuild|cancel|" + r.serial, r.team);
                End(r, false, "no report");
            }
        }
        // ended keys nobody drained (a caller switched off) do not pile up
        while (endedKeys.length() > 32) { endedKeys.removeAt(0); endedBuilt.removeAt(0); }
    }

    // ---- owner 2026-12-05: traded crews (AirBuildTrade) ----
    // Owner: "when FRONT asks for an AIR constructor to build an elevated Agitator or a Persecutor, the AIR con should be
    // traded to that FRONT and stay on the job until it's finished. If that con dies, FRONT asks for another, at most
    // once every 20 seconds."
    // Cost: Work runs once a second per traded job (a handful), over its crew (AirBuildCons ids); CrewWork is one pass
    // over the live requests per MakeTask ask of a FRONT builder, and returns at once when no job is traded.
    bool Controlled(CCircuitUnit@ u) {
        return u.task !is null && (u.task.IsExternalControlled() || u.task.GetType() == int(Task::Type::PLAYER));
    }
    bool Usable(CCircuitUnit@ u) {
        return u !is null && u.circuitDef !is null && UnitHelpers::IsAirConstructor(u.circuitDef)
            && u.GetBuildProgress() >= 1.0f && !Controlled(u);
    }
    // Spare traded air constructors that build the tier's gun join r's crew (r.gun set by the first); the count joined
    int TakeSpare(Req@ r) {
        int n = 0;
        for (int i = int(spare.length()) - 1; i >= 0 && int(r.crew.length()) < Global::RoleSettings::Front::AirBuildCons; --i) {
            CCircuitUnit@ u = ai.GetTeamUnit(spare[i]);
            if (u is null) { spare.removeAt(i); continue; }
            if (!Usable(u)) continue;
            CCircuitDef@ d = AirArtillery::GunFor(r.tier, u);
            if (d is null || (r.gun !is null && !(d is r.gun))) continue;
            @r.gun = d;
            r.crew.insertLast(u.id); spare.removeAt(i); ++n;
        }
        return n;
    }
    // The crew's order: help the frame once placed, else the gun on the site
    IUnitTask@ Order(Req@ r) {
        if (r.task !is null && !r.task.IsDead()) return r.task;
        @r.task = null;
        if (r.gun is null) return null;
        const int left = r.until - ai.frame;
        if (left <= 0) return null;
        CCircuitUnit@ frame = r.target >= 0 ? ai.GetTeamUnit(r.target) : null;
        IUnitTask@ t;
        if (frame !is null && frame.GetBuildProgress() < 1.0f) @t = aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, left));
        else {
            if (r.gun.maxThisUnit >= 0 && r.gun.maxThisUnit <= r.gun.count) r.gun.maxThisUnit = r.gun.count + 1;
            @t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH, r.gun, r.site, 0.0f, true, left));
        }
        if (t is null || t.IsDead()) return null;
        // no native auto-abort: the job's own clock, crew and re-ask rules end it (as air_artillery.as Take)
        IBuilderTask@ bt = cast<IBuilderTask>(t);
        if (bt !is null) { bt.canAutoAbort = false; if (frame is null) { bt.siteRadius = Global::RoleSettings::Front::AirBuildSiteDrift; bt.siteIgnoreThreat = true; } }   // owner 2026-12-08
        @r.task = t;
        return t;
    }
    // Builder MakeTask (builder.as): a traded crew member asking for work goes back on its gun
    IUnitTask@ CrewWork(CCircuitUnit@ u) {
        if (u is null || reqs.length() == 0) return null;
        for (uint i = 0; i < reqs.length(); ++i) {
            Req@ r = reqs[i];
            if (r is null || !r.traded || r.crew.find(u.id) < 0) continue;
            if (r.crewOff) return OffWait(r);   // owner 2026-12-07: under fire, the nanos finish the frame
            return Order(r);
        }
        return null;
    }
    // The crew's ids go to the spare list (ended job: they become ordinary builders until our next air-only gun)
    void Release(Req@ r, bool built) {
        if (!built && r.task !is null && !r.task.IsDead()) aiBuilderMgr.AbortTask(r.task);
        @r.task = null;
        if (r.offTask !is null && !r.offTask.IsDead()) aiBuilderMgr.AbortTask(r.offTask);
        @r.offTask = null; r.crewOff = false;
        for (uint k = 0; k < r.crew.length(); ++k) if (spare.find(r.crew[k]) < 0) spare.insertLast(r.crew[k]);
        r.crew.resize(0);
    }
    // Once a second: keep the crew on the gun, drop the dead, re-ask for a crew when none is left
    void Work(Req@ r) {
        IBuilderTask@ bt = cast<IBuilderTask>(r.task);
        if (bt !is null && !bt.IsDead() && bt.target !is null) r.target = bt.target.id;
        CCircuitUnit@ frame = r.target >= 0 ? ai.GetTeamUnit(r.target) : null;
        if (frame !is null && frame.GetBuildProgress() >= 1.0f) { End(r, true, "traded crew built " + frame.circuitDef.GetName() + " " + frame.id); return; }
        if (frame is null) r.target = -1;   // never placed, or the frame was destroyed: the order starts over on the site
        string slid;
        if (frame is null && AirArtillery::SlidOff(bt, r.site, slid)) { End(r, false, slid); return; }   // owner 2026-12-08
        if (ai.frame > r.until) { End(r, false, "not finished in " + Global::RoleSettings::Front::AirBuildJobSeconds + " s"); return; }
        Hazard(r, frame);
        int live = 0;
        for (int k = int(r.crew.length()) - 1; k >= 0; --k) {
            CCircuitUnit@ u = ai.GetTeamUnit(r.crew[k]);
            if (u is null) {
                const int owner = ai.GetFriendlyUnitTeam(r.crew[k]);
                if (owner >= 0 && owner != ai.teamId && ai.frame - r.crewFrame < 15 * SECOND) continue;   // still being handed over
                Log(r.key + ": traded air constructor " + r.crew[k] + (owner < 0 ? " lost" : " never arrived") + " (request " + r.serial + ")");
                if (owner < 0) ++r.lost;
                r.crew.removeAt(k);
                continue;
            }
            if (!Usable(u)) { r.crew.removeAt(k); continue; }   // a player took it over
            ++live;
        }
        const int maxLost = Global::RoleSettings::Front::AirBuildMaxLost;
        if (maxLost > 0 && r.lost >= maxLost) { End(r, false, "lost " + r.lost + " air constructors to enemy fire"); return; }   // owner 2026-12-08
        if (live > 0 && r.crewOff) SendHome(r);
        else if (live > 0) {
            IUnitTask@ t = Order(r);
            if (t !is null) for (uint k = 0; k < r.crew.length(); ++k) {
                CCircuitUnit@ u = ai.GetTeamUnit(r.crew[k]);
                if (u !is null && !(u.task is t)) aiBuilderMgr.AssignTask(u, t);
            }
        }
        if (r.crew.length() > 0) return;
        if (TakeSpare(r) > 0) { Log(r.key + ": spare traded air constructors take over request " + r.serial); return; }
        if (ai.frame - r.lastAsk < Global::RoleSettings::Front::AirBuildReaskSeconds * SECOND) return;
        if (ai.frame < r.waitUntil) return;   // owner 2026-12-07: the AIR is building us a crew
        r.lastAsk = ai.frame;
        r.tried.resize(0);
        r.serial = ++serialNext;   // a fresh serial: a late ack of the old one is kept as spare
        if (!Send(r)) Log(r.key + ": no AIR ally for a new crew; asking again in " + Global::RoleSettings::Front::AirBuildReaskSeconds + " s");
    }

    // ---- owner 2026-12-07: threat / AA check on a traded crew ----
    // Owner: "With actual enemies shooting or anti air in range of building constructor, the job should be finished
    // with nanos in range. If no nanos are building in range, the search should be run a second time rejecting spots
    // within 100 elmos of the previous spot."
    // Cost: once a second per traded job with a placed frame: AirBuildCons health reads + AirThreatAlong point checks
    // (threat cell + the seen-AA list, refreshed natively once a second) + one GetStaticBuildPowerNear pass over our units.
    // True when a crew member lost AirBuildHitDrop of its health since the last second, or the air threat at a crew
    // member or the site reaches AirBuildThreatMax (refreshes every crew member's health record)
    bool Danger(Req@ r) {
        const float pad = Global::RoleSettings::Front::AirBuildThreatPadding;
        const float maxThreat = Global::RoleSettings::Front::AirBuildThreatMax;
        bool hit = false, aa = false;
        float drop = 0.0f;
        for (uint k = 0; k < r.crew.length(); ++k) {
            CCircuitUnit@ u = ai.GetTeamUnit(r.crew[k]);
            if (u is null) continue;
            const string id = "" + r.crew[k];
            const float hp = u.GetHealthPercent();
            double was = -1.0;
            if (r.crewHp.get(id, was) && was - double(hp) >= double(Global::RoleSettings::Front::AirBuildHitDrop)) {
                hit = true; if (float(was) - hp > drop) drop = float(was) - hp;
            }
            r.crewHp.set(id, double(hp));
            if (!aa) {
                const AIFloat3 p = u.GetPos(ai.frame);
                if (aiBattle.AirThreatAlong(p, p, pad) >= maxThreat) aa = true;
            }
        }
        if (!aa && aiBattle.AirThreatAlong(r.site, r.site, pad) >= maxThreat) aa = true;
        if ((hit || aa) && ai.frame >= r.dangerUntil)
            Log(r.key + ": crew of request " + r.serial + " in danger at " + At(r.site) + ":"
                + (hit ? " hit (-" + int(drop * 100.0f) + "% health in 1 s)" : "") + (aa ? " enemy anti-air in range" : ""));
        return hit || aa;
    }
    // Build power of our finished static assisters (nano turrets) whose reach covers the frame
    float NanoPower(Req@ r, CCircuitUnit@ frame) {
        if (frame is null || r.gun is null) return 0.0f;
        CCircuitDef@ nano = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(UnitHelpers::GetSideForUnitName(r.gun.GetName())));
        if (nano is null) return 0.0f;
        return aiBuilderMgr.GetStaticBuildPowerNear(frame.GetPos(ai.frame), nano.GetBuildDistance() * 0.9f);
    }
    // Once a second (Work), placed frames only: crew off while in danger and nanos reach the frame; back on once
    // the danger has passed; no nano reaching it (none being built, its order stale): the nano search runs again
    void Hazard(Req@ r, CCircuitUnit@ frame) {
        if (!Global::RoleSettings::Front::AirBuildThreatCheck || frame is null || r.crew.length() == 0) {
            if (r.crewOff && frame is null) CrewBack(r, "frame lost");
            return;
        }
        if (Danger(r)) r.dangerUntil = ai.frame + Global::RoleSettings::Front::AirBuildDangerHoldSeconds * SECOND;
        const bool danger = ai.frame < r.dangerUntil;
        if (!danger) { if (r.crewOff) CrewBack(r, "danger passed"); return; }
        const float power = NanoPower(r, frame);
        if (power > 0.0f) {
            if (!r.crewOff) {
                r.crewOff = true; r.offMove = -1;
                Log(r.key + ": crew of request " + r.serial + " flies home under fire; nano turrets (" + int(power)
                    + " build power) finish " + frame.circuitDef.GetName() + " " + frame.id + " at "
                    + int(frame.GetBuildProgress() * 100.0f) + "%");
            }
            return;
        }
        if (r.crewOff) CrewBack(r, "no nano turret reaches the frame");
        if (r.nanoRedone || !r.nanoDone) return;   // one second search per request; the first one still owed
        if (r.nanoFrame >= 0 && ai.frame - r.nanoFrame < Global::RoleSettings::Front::AirBuildNanoGraceSeconds * SECOND) return;
        if (r.nanoAt.x >= 0.0f) {
            CCircuitDef@ nano = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(UnitHelpers::GetSideForUnitName(r.gun is null ? "" : r.gun.GetName())));
            if (nano !is null && aiBuilderMgr.FindUnfinishedNear(r.nanoAt, 64.0f, nano) !is null) return;   // being built
        }
        r.nanoRedone = true; r.nanoDone = false; r.nanoAvoid = r.nanoAt;
        if (r.nanoTries > 2) r.nanoTries = 2;
        Log(r.key + ": crew of request " + r.serial + " in danger and no nano turret in range of the frame; nano site search runs again"
            + (r.nanoAvoid.x >= 0.0f ? " away from " + At(r.nanoAvoid) : ""));
    }
    void CrewBack(Req@ r, const string &in why) {
        r.crewOff = false;
        if (r.offTask !is null && !r.offTask.IsDead()) aiBuilderMgr.AbortTask(r.offTask);
        @r.offTask = null;
        Log(r.key + ": crew of request " + r.serial + " back on the gun (" + why + ")");
    }
    // The crew's wait while away (one shared task; a fresh one once it ran out)
    IUnitTask@ OffWait(Req@ r) {
        if (r.offTask !is null && !r.offTask.IsDead()) return r.offTask;
        @r.offTask = aiBuilderMgr.Enqueue(TaskB::Wait(20 * SECOND));
        r.offMove = -1;
        return r.offTask;
    }
    // Crew on the wait, flying home (the move again every 8 s: a wait does not keep it)
    void SendHome(Req@ r) {
        IUnitTask@ w = OffWait(r);
        if (w is null) return;
        const bool move = r.offMove < 0 || ai.frame - r.offMove >= 8 * SECOND;
        const AIFloat3 home = Global::Map::StartPos;
        bool moved = false, fresh = false;
        for (uint k = 0; k < r.crew.length(); ++k) {
            CCircuitUnit@ u = ai.GetTeamUnit(r.crew[k]);
            if (u is null) continue;
            if (!(u.task is w)) { aiBuilderMgr.AssignTask(u, w); fresh = true; continue; }   // the move goes out next second
            if (move && home.x > 0.0f) { u.CmdMoveTo(home); moved = true; }
        }
        if (moved && !fresh) r.offMove = ai.frame;
    }

    // The first request an AIR took whose nano turret is still owed (front_porc_cluster_counter.as AirNano)
    Req@ NanoDue() {
        for (uint i = 0; i < reqs.length(); ++i)
            if (reqs[i] !is null && reqs[i].ackFrame >= 0 && !reqs[i].nanoDone && reqs[i].nanoTries < 3) return reqs[i];
        return null;
    }
}
