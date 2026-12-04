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
    }
    array<Req@> reqs;
    dictionary served;             // key -> frame an AIR's gun stood there
    dictionary failed;             // key -> frame air building failed (the ground site is used then)
    array<string> endedKeys;       // ended since the callers last drained them (PopEnded)
    array<bool> endedBuilt;
    int serialNext = 0;

    void Log(const string &in s) { GenericHelpers::LogUtil("[AirBuild] " + s, 1); }
    string At(const AIFloat3 &in p) { return "(" + int(p.x) + "," + int(p.z) + ")"; }
    bool On() { return Global::RoleSettings::Front::AirBuildEnabled && Global::RoleSettings::Front::ArtilleryHighGround; }

    void Reset() {
        reqs.resize(0); served.deleteAll(); failed.deleteAll(); endedKeys.resize(0); endedBuilt.resize(0);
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
        if (!Send(r)) { Log(key + ": no AIR ally to build high ground " + At(airSite) + " by air"); return false; }
        reqs.insertLast(r);
        return true;
    }
    void End(Req@ r, bool built, const string &in why) {
        if (r is null) return;
        if (built) served.set(r.key, int64(ai.frame));
        else failed.set(r.key, int64(ai.frame));
        if (r.nativeKey >= 0) aiBuilderMgr.CommanderAirResult(r.nativeKey, built);   // native keeps its own state
        else { endedKeys.insertLast(r.key); endedBuilt.insertLast(built); }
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
    void Reply(const string &in kind, int serial, const string &in arg, int fromTeam) {
        Req@ r = Find("", serial);
        if (r is null || r.team != fromTeam) {   // a late answer to a request we gave up or moved on: release that AIR's crew
            if (kind == "ack") AiSendMessage("barbairbuild|cancel|" + serial, fromTeam);
            return;
        }
        if (kind == "ack") { r.ackFrame = ai.frame; Log(r.key + ": AIR team " + fromTeam + " builds " + arg + " by air (request " + serial + ")"); }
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
            if (r.ackFrame < 0 && ai.frame - r.sentFrame > Global::RoleSettings::Front::AirBuildAckSeconds * SECOND) {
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

    // The first request an AIR took whose nano turret is still owed (front_porc_cluster_counter.as AirNano)
    Req@ NanoDue() {
        for (uint i = 0; i < reqs.length(); ++i)
            if (reqs[i] !is null && reqs[i].ackFrame >= 0 && !reqs[i].nanoDone && reqs[i].nanoTries < 3) return reqs[i];
        return null;
    }
}
