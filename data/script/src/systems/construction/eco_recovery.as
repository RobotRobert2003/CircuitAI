// Economy recovery after a base wipe (owner 2026-12-10). Settings: settings/shared/eco_recovery.as.
//
// Headless 12-10 (BAR\eco-recovery-runs, All That Glitters): a FRONT that lost its T1 plant and the
// eco around its start adopted a queued T2 plant order at +5 metal, and the mexes came back one every
// 30 s. This system gives every role one recovery program, in five parts with their own switches:
//   Rebuild  the lost factory at its old site, first, once the site is clear of enemies;
//   Reset    T2 losses come back as T2 only while T2 can be afforded, else as T1;
//   Mex      lost mex spots before energy and converters;
//   Rez      rez bots resurrect the wrecks (ours, an ally's on request, or our own T1 bot lab's);
//   Restore  cratered sites go to the native terrain restore before they are rebuilt.
// A recovery starts when a factory dies leaving no other of its tier, or TriggerLosses eco
// structures die within TriggerSeconds, inside BaseRadius of the start. It ends when every site is
// back or given up, or after EpisodeMaxSeconds. Log lines "[EcoRecovery] ...".
//
// Cost: AiUnitDestroyed is O(1) per own death (a def-kind table built once). Tick runs once a
// second; every 5 s the site check reads our units of each lost def (GetOwnedUnitIdsForDef, at
// most a few dozen sites, one id list per distinct def). Work() is O(sites) per builder ask while
// a recovery runs and returns at once otherwise.
#include "../../define.as"
#include "../../global.as"
#include "../../settings/shared/eco_recovery.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../team/roster.as"

namespace EcoRecovery {
    const int K_NONE = -1, K_FACTORY = 0, K_MEX = 1, K_ENERGY = 2, K_CONV = 3;
    const string MSG = "barbrez";

    class Site {
        int defId = -1;
        int kind = K_NONE;
        int tier = 1;
        AIFloat3 pos;
        float costM = 0.0f;
        int lostFrame = -1;
        bool done = false;
        bool givenUp = false;
        int tries = 0;
        IUnitTask@ task;
        int taskFrame = -1;
        int rezFrame = -100000;
        int restoreFrame = -100000;
        bool blocked = false;       // the last build order died at once: a wreck (or a unit) stands on the site
        int blockedFrame = -100000;
        int nativeFrame = -100000;  // EnqueueMexWithin found the spot taken by a native order
        int diagFrame = -100000;
        IUnitTask@ wreckTask;       // the reclaim that clears it
        int wreckFrame = -100000;
        string how;
    }

    array<int> kindOf;          // def id -> kind (built once)
    array<int> tierOf;          // def id -> tech tier
    bool tablesBuilt = false;
    array<Site@> sites;
    array<int> lossFrames;
    dictionary crew;            // builder id -> site index (int64)
    bool active = false;
    int since = -1, lastLog = -100000, nextCheck = 0, clearFrame = -1;
    int rezAskFrame = -1, rezRequests = 0, rezOrders = 0, rezLabFrame = -1;
    IUnitTask@ rezLabTask;
    int rezLabBuilder = -1;
    float preM = 0.0f, preE = 0.0f;
    array<float> histM, histE;  // last 60 s of income
    int episodes = 0;

    bool On() { return Global::EcoRecovery::Enabled && (!Global::EcoRecovery::TechOnly || Global::AISettings::Role == AiRole::TECH); }
    // No finished factory above MaxTier stands (a T1-only recovery skips teams already on T2).
    bool TierAllowed(int deadId) {
        for (int t = Global::EcoRecovery::MaxTier + 1; t <= 3; ++t) if (OtherFactoryOfTier(t, deadId)) return false;
        return true;
    }
    bool Active() { return On() && active; }
    void Log(const string &in s) { GenericHelpers::LogUtil("[EcoRecovery] " + s, 1); }

    int FactoryTier(const string &in n, CCircuitDef@ d) {
        if (UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT1VehicleLab(n) || UnitHelpers::IsT1AircraftPlant(n) || UnitHelpers::IsT1Shipyard(n)) return 1;
        if (UnitHelpers::IsT2BotLab(n) || UnitHelpers::IsT2VehicleLab(n) || UnitHelpers::IsT2AircraftPlant(n) || UnitHelpers::IsT2Shipyard(n)) return 2;
        if (UnitHelpers::IsGantryLab(n)) return 3;
        return AiMax(1, int(d.GetTechLevel()));
    }

    void BuildTables() {
        if (tablesBuilt) return;
        tablesBuilt = true;
        const int n = ai.GetDefCount();
        kindOf.resize(n + 2); tierOf.resize(n + 2);
        for (int i = 0; i < n + 2; ++i) { kindOf[i] = K_NONE; tierOf[i] = 1; }
        for (int id = 1; id <= n; ++id) {   // ai.GetCircuitDef(Id) has no bounds check
            CCircuitDef@ d = ai.GetCircuitDef(id);
            if (d is null || d.IsMobile()) continue;
            const string name = d.GetName();
            const int idx = int(d.id);
            if (idx < 0 || idx >= int(kindOf.length())) continue;
            tierOf[idx] = AiMax(1, int(d.GetTechLevel()));
            if (d.GetBuildSpeed() > 0.0f && UnitHelpers::GetAllLabs().find(name) >= 0) { kindOf[idx] = K_FACTORY; tierOf[idx] = FactoryTier(name, d); }
            else if (d.GetExtractsMetal() > 0.0f) kindOf[idx] = K_MEX;
            else if (aiEconomyMgr.GetMetalMake(d) > 0.0f && aiEconomyMgr.GetEnergyUse(d) > 0.0f) kindOf[idx] = K_CONV;
            else if (aiEconomyMgr.GetEnergyMake(d) > 0.0f && d.GetBuildSpeed() <= 0.0f && d.GetMaxRange() <= 0.0f) kindOf[idx] = K_ENERGY;
        }
    }
    int KindOf(const CCircuitDef@ d) { return (d is null || int(d.id) >= int(kindOf.length())) ? K_NONE : kindOf[d.id]; }
    int TierOf(const CCircuitDef@ d) { return (d is null || int(d.id) >= int(tierOf.length())) ? 1 : tierOf[d.id]; }

    string KindName(int k) { return k == K_FACTORY ? "factory" : k == K_MEX ? "mex" : k == K_ENERGY ? "energy" : k == K_CONV ? "converter" : "?"; }

    // ---- losses ------------------------------------------------------------
    bool OtherFactoryOfTier(int tier, int deadId) {
        array<string>@ keys = Factory::allFactories.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = null;
            if (!Factory::allFactories.get(keys[i], @f) || f is null || f.id == deadId || f.circuitDef is null) continue;
            if (f.GetBuildProgress() < 1.0f) continue;
            if (TierOf(f.circuitDef) == tier) return true;
        }
        return false;
    }

    void Destroyed(CCircuitUnit@ u) {
        if (!On() || u is null || u.circuitDef is null || u.circuitDef.IsMobile()) return;
        BuildTables();
        const int k = KindOf(u.circuitDef);
        if (k == K_NONE || u.GetBuildProgress() < 1.0f) return;
        const AIFloat3 p = u.GetPos(ai.frame);
        const float r = Global::EcoRecovery::BaseRadius;
        if (MapHelpers::SqDist(p, Global::Map::StartPos) > r * r) return;
        Site s;
        s.defId = u.circuitDef.id; s.kind = k; s.tier = TierOf(u.circuitDef); s.pos = p;
        s.costM = u.circuitDef.costM; s.lostFrame = ai.frame;
        if (!active) {   // outside a recovery only the losses of the trigger window are kept
            const int keep = 2 * Global::EcoRecovery::TriggerSeconds * SECOND;
            while (sites.length() > 0 && ai.frame - sites[0].lostFrame > keep) sites.removeAt(0);
        }
        if (sites.length() >= 80) { Prune(); if (sites.length() >= 80) sites.removeAt(0); }
        sites.insertLast(s);
        if (k == K_FACTORY) {
            if (s.tier <= Global::EcoRecovery::MaxTier && TierAllowed(u.id) && !OtherFactoryOfTier(s.tier, u.id)) Start("T" + s.tier + " factory " + u.circuitDef.GetName() + " lost");
            return;
        }
        lossFrames.insertLast(ai.frame);
        const int window = Global::EcoRecovery::TriggerSeconds * SECOND;
        while (lossFrames.length() > 0 && ai.frame - lossFrames[0] > window) lossFrames.removeAt(0);
        if (int(lossFrames.length()) >= Global::EcoRecovery::TriggerLosses && TierAllowed(-1)) Start(lossFrames.length() + " eco buildings lost in " + Global::EcoRecovery::TriggerSeconds + " s");
    }

    void Prune() {
        for (int i = int(sites.length()) - 1; i >= 0; --i)
            if (sites[i].done || sites[i].givenUp) sites.removeAt(uint(i));
        crew.deleteAll();
    }

    float MaxOf(const array<float> &in a) { float m = 0.0f; for (uint i = 0; i < a.length(); ++i) if (a[i] > m) m = a[i]; return m; }

    void Start(const string &in why) {
        if (active) return;
        active = true; since = ai.frame; clearFrame = -1; lastLog = ai.frame; ++episodes;
        rezAskFrame = -1; rezRequests = 0; rezOrders = 0; rezLabFrame = -1; @rezLabTask = null;
        preM = MaxOf(histM); preE = MaxOf(histE);
        crew.deleteAll();
        Log("start #" + episodes + ": " + why + " | sites " + sites.length() + " (" + Summary() + ") | pre M +" + int(preM) + " E +" + int(preE)
            + " | now M +" + int(aiEconomyMgr.metal.income) + " bank " + int(aiEconomyMgr.metal.current) + " | T2 " + (T2Affordable() ? "yes" : "no"));
    }

    string Summary() {
        int f = 0, m = 0, e = 0, c = 0, back = 0; float v = 0.0f;
        for (uint i = 0; i < sites.length(); ++i) {
            Site@ s = sites[i];
            if (s.done) { ++back; continue; }
            if (s.givenUp) continue;
            v += s.costM;
            if (s.kind == K_FACTORY) ++f; else if (s.kind == K_MEX) ++m; else if (s.kind == K_ENERGY) ++e; else ++c;
        }
        return "factory " + f + " mex " + m + " energy " + e + " conv " + c + " back " + back + " open " + int(v) + " M";
    }

    // ---- economy tier ------------------------------------------------------
    int T2Constructors() {
        return UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors())
            + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2VehicleConstructors());
    }
    bool T2Affordable() {
        if (!Global::EcoRecovery::Reset) return true;
        if (T2Constructors() <= 0) return false;
        return aiEconomyMgr.metal.income >= Global::EcoRecovery::ResetT2MetalIncome
            || aiEconomyMgr.metal.current >= Global::EcoRecovery::ResetT2Bank;
    }

    // ---- tick --------------------------------------------------------------
    void Tick() {
        if (!On()) return;
        BuildTables();
        histM.insertLast(aiEconomyMgr.metal.income); histE.insertLast(aiEconomyMgr.energy.income);
        if (histM.length() > 60) { histM.removeAt(0); histE.removeAt(0); }
        if (!active) return;
        if (ai.frame >= nextCheck) { nextCheck = ai.frame + 5 * SECOND; CheckSites(); CrewSweep(); Recruit(); }
        else CrewSweep();
        if (Global::EcoRecovery::Restore) RestoreSites();
        if (Global::EcoRecovery::Rez) RezSupply();
        int open = 0;
        for (uint i = 0; i < sites.length(); ++i) if (!sites[i].done && !sites[i].givenUp) ++open;
        if (clearFrame < 0 && HomeClear()) { clearFrame = ai.frame; Log("base clear after " + ((ai.frame - since) / SECOND) + " s"); }
        const bool timeUp = ai.frame - since >= Global::EcoRecovery::EpisodeMaxSeconds * SECOND;
        if (open == 0 || timeUp) {
            active = false;
            Log("end #" + episodes + " after " + ((ai.frame - since) / SECOND) + " s (" + (timeUp ? "time" : "all sites back or given up") + "): "
                + Summary() + " | M +" + int(aiEconomyMgr.metal.income) + " of +" + int(preM) + " E +" + int(aiEconomyMgr.energy.income) + " of +" + int(preE));
            Prune();
            lossFrames.resize(0);
            return;
        }
        if (ai.frame - lastLog >= 30 * SECOND) {
            lastLog = ai.frame;
            Log(((ai.frame - since) / SECOND) + " s: " + Summary() + " | crew " + crew.getSize() + " | M +" + int(aiEconomyMgr.metal.income)
                + " of +" + int(preM) + " bank " + int(aiEconomyMgr.metal.current) + " | E +" + int(aiEconomyMgr.energy.income) + " of +" + int(preE)
                + " | T2 " + (T2Affordable() ? "yes" : "no") + " | rez " + RezCount() + " asked " + rezRequests + " ordered " + rezOrders + " | " + WhyText());
        }
    }

    bool HomeClear() { return aiBattle.SurfThreat(Global::Map::StartPos) <= Global::EcoRecovery::SiteClearThreat; }
    bool SiteClear(Site@ s) { return aiBattle.SurfThreat(s.pos) <= Global::EcoRecovery::SiteClearThreat; }

    // A finished structure of the site's kind (any def of that kind, so a T1 mex on a lost T2 spot counts)
    // within DoneRadius. One id list per distinct def per check.
    dictionary defPositions;    // def id -> array<AIFloat3>@ (this check only)
    array<AIFloat3>@ PositionsOf(int defId) {
        array<AIFloat3>@ ps = null;
        if (defPositions.get("" + defId, @ps)) return ps;
        array<AIFloat3> res;
        CCircuitDef@ d = ai.GetCircuitDef(defId);
        if (d !is null) {
            array<Id> ids;
            ai.GetOwnedUnitIdsForDef(d, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u !is null && u.GetBuildProgress() >= 1.0f) res.insertLast(u.GetPos(ai.frame));
            }
        }
        defPositions.set("" + defId, @res);
        return res;
    }
    array<int> kindDefs;        // def ids of every kind (cached: def kinds never change)
    array<int> kindDefKinds;
    void CheckSites() {
        defPositions.deleteAll();
        if (kindDefs.length() == 0) {
            for (uint i = 0; i < kindOf.length(); ++i) if (kindOf[i] != K_NONE) { kindDefs.insertLast(int(i)); kindDefKinds.insertLast(kindOf[i]); }
        }
        // A factory may come back up to a few squares off its old site; any other structure stands on it
        // (two structures never overlap, so a match within SiteRadius was built after the loss).
        const float fr2 = Global::EcoRecovery::DoneRadius * Global::EcoRecovery::DoneRadius;
        const float sr2 = Global::EcoRecovery::SiteRadius * Global::EcoRecovery::SiteRadius;
        for (uint i = 0; i < sites.length(); ++i) {
            Site@ s = sites[i];
            if (s.done || s.givenUp) continue;
            const float r2 = (s.kind == K_FACTORY) ? fr2 : sr2;
            bool back = false;
            for (uint j = 0; j < kindDefs.length() && !back; ++j) {
                if (kindDefKinds[j] != s.kind) continue;
                if (s.kind == K_FACTORY && kindDefs[j] != s.defId) continue;
                CCircuitDef@ d = ai.GetCircuitDef(kindDefs[j]);
                if (d is null || d.count <= 0) continue;
                array<AIFloat3>@ ps = PositionsOf(kindDefs[j]);
                for (uint k = 0; k < ps.length(); ++k) if (MapHelpers::SqDist(ps[k], s.pos) <= r2) { back = true; break; }
            }
            if (!back && s.kind == K_FACTORY && OtherFactoryOfTier(s.tier, -1)) back = true;   // rebuilt elsewhere (headless 12-10 AIR T1)
            if (back) {
                s.done = true;
                if (s.how.length() == 0) s.how = (ai.frame - s.rezFrame < 60 * SECOND) ? "rez" : "built";
                Log("back: " + KindName(s.kind) + " " + ai.GetCircuitDef(s.defId).GetName() + " at " + int(s.pos.x) + "," + int(s.pos.z)
                    + " after " + ((ai.frame - s.lostFrame) / SECOND) + " s (" + s.how + ")");
                continue;
            }
            if (s.task !is null && s.task.IsDead() && ai.frame - s.taskFrame < Global::EcoRecovery::BlockedSeconds * SECOND) {
                @s.task = null; s.blocked = true; s.blockedFrame = ai.frame;   // not a try: the wreck is cleared first
            } else if (s.task !is null && (s.task.IsDead() || ai.frame - s.taskFrame > Global::EcoRecovery::SiteTaskSeconds * SECOND)) {
                if (!s.task.IsDead()) s.task.Abort();
                @s.task = null;
                if (++s.tries >= Global::EcoRecovery::SiteMaxTries) {
                    s.givenUp = true;
                    Log("gave up " + KindName(s.kind) + " at " + int(s.pos.x) + "," + int(s.pos.z) + " after " + s.tries + " tries");
                }
            }
        }
    }

    // ---- restore -----------------------------------------------------------
    void RestoreSites() {
        for (uint i = 0; i < sites.length(); ++i) {
            Site@ s = sites[i];
            if (s.done || s.givenUp || ai.frame - s.restoreFrame < 20 * SECOND) continue;
            s.restoreFrame = ai.frame;
            const float dmg = aiTerrainMgr.GetTerrainDamage(s.pos, Global::EcoRecovery::RestoreRadius);
            if (dmg < Global::EcoRecovery::RestoreDamage || !SiteClear(s)) continue;
            if (aiBuilderMgr.RequestRestore(s.pos, Global::EcoRecovery::RestoreRadius))
                Log("restore " + KindName(s.kind) + " site at " + int(s.pos.x) + "," + int(s.pos.z) + " damage " + int(dmg));
        }
    }

    // ---- rez bots ----------------------------------------------------------
    array<string> rezNames;
    bool IsRez(const CCircuitDef@ d) {
        if (rezNames.length() == 0) rezNames = UnitHelpers::GetAllRezBots();
        return d !is null && rezNames.find(d.GetName()) >= 0;
    }
    int RezCount() {
        if (rezNames.length() == 0) rezNames = UnitHelpers::GetAllRezBots();
        return UnitDefHelpers::SumUnitDefCounts(rezNames);
    }
    float OpenWreckMetal() {
        float v = 0.0f;
        for (uint i = 0; i < sites.length(); ++i) if (!sites[i].done && !sites[i].givenUp) v += sites[i].costM;
        return v;
    }
    void RezSupply() {
        if (RezCount() >= Global::EcoRecovery::RezWant) return;
        const float wrecks = OpenWreckMetal();
        if (wrecks < Global::EcoRecovery::RezMinMetal) return;
        // 1. ask the allies once (they give from their own stock at once)
        if (rezAskFrame < 0) {
            rezAskFrame = ai.frame;
            array<Team::Roster::Entry@>@ all = Team::Roster::All();
            array<int> teams; array<float> dist;
            for (uint i = 0; i < all.length(); ++i) {
                if (all[i].teamId == ai.teamId) continue;
                teams.insertLast(all[i].teamId); dist.insertLast(MapHelpers::SqDist(all[i].startPos, Global::Map::StartPos));
            }
            const int want = Global::EcoRecovery::RezAsk;
            for (int n = 0; n < 3 && teams.length() > 0; ++n) {
                uint best = 0;
                for (uint i = 1; i < teams.length(); ++i) if (dist[i] < dist[best]) best = i;
                AiSendMessage(MSG + "|rec|" + want, teams[best]);
                ++rezRequests;
                teams.removeAt(best); dist.removeAt(best);
            }
            Log("rez asked from " + rezRequests + " allies (wrecks " + int(wrecks) + " M)");
        }
    }
    // Our T1 bot lab makes the rez bots once the allies had RezWaitSeconds.
    IUnitTask@ FactoryTask(CCircuitUnit@ f) {
        if (!Active() || !Global::EcoRecovery::Rez || f is null || f.circuitDef is null) return null;
        if (rezAskFrame < 0 || ai.frame - rezAskFrame < Global::EcoRecovery::RezWaitSeconds * SECOND) return null;
        if (!UnitHelpers::IsT1BotLab(f.circuitDef.GetName()) || RezCount() >= Global::EcoRecovery::RezWant) return null;
        if (OpenWreckMetal() < Global::EcoRecovery::RezMinMetal) return null;
        array<string> defs = UnitHelpers::GetRezBots(UnitHelpers::GetSideForUnitName(f.circuitDef.GetName()));
        if (defs.length() == 0) return null;
        CCircuitDef@ d = ai.GetCircuitDef(defs[0]);
        if (d is null) return null;
        if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        if (!d.IsAvailable(ai.frame)) return null;
        IUnitTask@ t = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::NOW, d, f.GetPos(ai.frame), 64.f));
        if (t !is null) { ++rezOrders; Log("rez bot ordered from lab " + f.id + " (" + defs[0] + ")"); }
        return t;
    }
    bool HasT1BotLab() {
        array<string>@ keys = Factory::allFactories.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = null;
            if (Factory::allFactories.get(keys[i], @f) && f !is null && f.circuitDef !is null && UnitHelpers::IsT1BotLab(f.circuitDef.GetName())) return true;
        }
        return false;
    }
    IUnitTask@ RezLabTask(CCircuitUnit@ u) {
        if (rezAskFrame < 0 || ai.frame - rezAskFrame < Global::EcoRecovery::RezWaitSeconds * SECOND) return null;
        if (RezCount() >= Global::EcoRecovery::RezWant || HasT1BotLab() || OpenWreckMetal() < Global::EcoRecovery::RezOwnLabMinMetal) return null;
        // One builder on the rez lab (headless 12-10 v8: every recruit was handed the lab and the sites stood idle).
        if (rezLabTask !is null && !rezLabTask.IsDead()) {
            CCircuitUnit@ b = ai.GetTeamUnit(rezLabBuilder);
            if (b !is null && b.id != u.id && b.task is rezLabTask) return null;
            rezLabBuilder = u.id;
            return rezLabTask;
        }
        if (rezLabFrame >= 0) return null;   // one try per recovery
        CCircuitDef@ d = ai.GetCircuitDef(UnitHelpers::GetT1BotLabForSide(UnitHelpers::GetSideForUnitName(u.circuitDef.GetName())));
        if (d is null || !u.circuitDef.CanBuild(d)) return null;
        if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        if (!d.IsAvailable(ai.frame)) return null;
        @rezLabTask = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::HIGH, d, Global::Map::StartPos, d, SQUARE_SIZE * 32, false, true, 180 * SECOND));
        if (rezLabTask !is null) { rezLabFrame = ai.frame; rezLabBuilder = u.id; Log("own T1 bot lab for rez bots by " + u.id); }
        return rezLabTask;
    }
    // Donor side of "barbrez|rec|n": any BARb gives up to n of its free finished rez bots at once, keeping one.
    bool HandleMessage(const string &in msg, int fromTeamId) {
        if (msg.length() < MSG.length() + 5 || msg.substr(0, MSG.length() + 5) != MSG + "|rec|") return false;
        array<string>@ p = msg.split("|");
        const int n = (p.length() >= 3) ? AiMax(0, int(parseInt(p[2]))) : 1;
        if (rezNames.length() == 0) rezNames = UnitHelpers::GetAllRezBots();
        array<CCircuitUnit@> give;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int have = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || rezNames.find(u.circuitDef.GetName()) < 0 || u.GetBuildProgress() < 1.0f) continue;
            ++have;
            if (DefensiveGroups::CrewOwner(u.id) !is null) continue;
            if (int(give.length()) < n) give.insertLast(u);
        }
        while (int(give.length()) > 0 && have - int(give.length()) < 1) give.removeLast();
        if (give.length() > 0) {
            ai.GiveUnits(give, fromTeamId);
            for (uint i = 0; i < give.length(); ++i) AiSendMessage(MSG + "|sent|" + give[i].id + "|" + give[i].circuitDef.GetName(), fromTeamId);
        }
        GenericHelpers::LogUtil("[EcoRecovery] rez request from team " + fromTeamId + ": gave " + give.length() + " of " + have, 1);
        return true;
    }

    // While a recovery rebuilds a lost factory, FrontRecovery leaves the plant to it (headless 12-10:
    // FRONT adopted a queued T2 vehicle plant at +5 metal after losing its T1 lab).
    bool OwnsFactoryRebuild() {
        if (!Active() || !Global::EcoRecovery::Rebuild) return false;
        for (uint i = 0; i < sites.length(); ++i) if (sites[i].kind == K_FACTORY && !sites[i].done && !sites[i].givenUp) return true;
        return false;
    }

    // ---- builder work ------------------------------------------------------
    int64 CrewSite(int id) { int64 v = -1; crew.get("" + id, v); return v; }
    int CrewOn(int siteIdx) {
        int n = 0;
        array<string>@ keys = crew.getKeys();
        for (uint i = 0; i < keys.length(); ++i) { int64 v = -1; crew.get(keys[i], v); if (v == siteIdx) ++n; }
        return n;
    }

    // A rez bot takes the nearest resurrectable wreck it can reach safely (native selector: reachable,
    // outside enemy porc keep-outs, never another worker's wreck), within RezSearchRadius of itself.
    // Headless 12-10: an area order on a site with no resurrectable wreck went idle at once and was
    // re-issued every second, and its rez mark kept the builders off the site.
    AIFloat3 lastRezAt;
    // A crew seat is held only while its builder still works its site's order (headless 12-10: builders
    // taken by other programs or killed kept their seats, and the crew stood full and idle for minutes).
    // O(crew) once a second; crew <= Crew.
    void CrewSweep() {
        array<string>@ keys = crew.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            int64 v = -1; crew.get(keys[i], v);
            CCircuitUnit@ u = ai.GetTeamUnit(int(parseInt(keys[i])));
            bool keep = u !is null && v >= 0 && v < int(sites.length());
            if (keep) {
                Site@ s = sites[uint(v)];
                keep = !s.done && !s.givenUp && u.task !is null && (u.task is s.task || u.task is s.wreckTask);
            }
            if (!keep) crew.delete(keys[i]);
        }
    }

    // Builders on long tasks never ask for work (headless 12-10 v7 TECH T1: no builder asked for three
    // minutes while 23 energy sites stood open). Every 5 s, while the crew is short, builders near the start
    // that have not started a frame are offered a site; at most RecruitTries units are looked at.
    void Recruit() {
        if (!Global::EcoRecovery::Recruit || int(crew.getSize()) >= Global::EcoRecovery::Crew) return;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int tried = 0, got = 0;
        for (uint i = 0; i < ids.length() && tried < Global::EcoRecovery::RecruitTries; ++i) {
            if (int(crew.getSize()) >= Global::EcoRecovery::Crew) break;
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.circuitDef.GetBuildSpeed() <= 0.0f
                || IsRez(u.circuitDef) || UnitHelpers::IsCommander(u.circuitDef) || CrewSite(u.id) >= 0) continue;
            ++tried;
            IUnitTask@ t = Work(u);
            if (t is null || t is u.task) continue;
            aiBuilderMgr.AssignTask(u, t);
            ++got;
        }
        if (got > 0) Log("recruited " + got + " builders (crew " + crew.getSize() + ")");
    }

    IUnitTask@ RezWork(CCircuitUnit@ u) {
        if (!Global::EcoRecovery::Rez) return null;
        IUnitTask@ t = aiBuilderMgr.FindRecoveryTask(u, 2, Global::EcoRecovery::RezSearchRadius, null);
        if (t is null) return null;   // nothing to raise: the bot's own program
        IBuilderTask@ b = cast<IBuilderTask>(t);
        if (b !is null) {
            const AIFloat3 at = b.GetBuildPos();
            const float r2 = Global::EcoRecovery::SiteRadius * Global::EcoRecovery::SiteRadius;
            for (uint i = 0; i < sites.length(); ++i)
                if (!sites[i].done && MapHelpers::SqDist(sites[i].pos, at) <= r2) sites[i].rezFrame = ai.frame;
            if (MapHelpers::SqDist(at, lastRezAt) > 64.0f) {
                lastRezAt = at; ++rezOrders;
                Log("rez " + u.circuitDef.GetName() + " " + u.id + " raises the wreck at " + int(at.x) + "," + int(at.z));
            }
        }
        return t;
    }

    bool Busy(CCircuitUnit@ u) {
        IUnitTask@ t = u.task;
        return t !is null && (t.IsExternalControlled() || t.GetType() == int(Task::Type::PLAYER) || t.GetType() == int(Task::Type::RETREAT));
    }

    CCircuitDef@ EnergyFallback(CCircuitUnit@ u) {
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        const bool windy = (ai.GetWindMin() + ai.GetWindMax()) * 0.5f >= 7.0f;
        array<string> names = {UnitHelpers::GetSolarNameForSide(side), UnitHelpers::GetWindNameForSide(side)};
        if (windy) names.reverse();
        for (uint i = 0; i < names.length(); ++i) {
            if (Global::energyAllowed !is null && !Global::energyAllowed(names[i])) continue;   // D-077
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null && u.circuitDef.CanBuild(d) && d.IsAvailable(ai.frame)) return d;
        }
        return null;
    }

    // The def this builder would put on the site now (Reset: a T2 loss as T1 while T2 cannot be afforded), or null.
    // The lost mex's own kind when the builder can make it and (for a moho) T2 is affordable, else the
    // side's T1 extractor (armmex / cormex / legmex).
    CCircuitDef@ MexDef(Site@ s, CCircuitUnit@ u, bool t2ok) {
        CCircuitDef@ d = ai.GetCircuitDef(s.defId);
        if (d !is null && (s.tier < 2 || t2ok) && u.circuitDef.CanBuild(d) && d.IsAvailable(ai.frame)) return d;
        const string n = u.circuitDef.GetName();
        if (n.length() < 3) return null;
        CCircuitDef@ t1 = ai.GetCircuitDef(n.substr(0, 3) + "mex");
        return (t1 !is null && u.circuitDef.CanBuild(t1) && t1.IsAvailable(ai.frame)) ? t1 : null;
    }

    CCircuitDef@ SiteDef(Site@ s, CCircuitUnit@ u, bool t2ok) {
        CCircuitDef@ d = ai.GetCircuitDef(s.defId);
        if (d is null) return null;
        if (s.tier >= 2 && !t2ok && s.kind != K_FACTORY) {
            if (s.kind == K_ENERGY) return EnergyFallback(u);
            if (s.kind == K_CONV) {
                CCircuitDef@ c = ai.GetCircuitDef(UnitHelpers::GetEnergyConverterNameForSide(UnitHelpers::GetSideForUnitName(u.circuitDef.GetName())));
                return (c !is null && u.circuitDef.CanBuild(c)) ? c : null;
            }
        }
        if (!u.circuitDef.CanBuild(d)) {
            if (s.kind == K_ENERGY && s.tier < 2) return EnergyFallback(u);   // a solar site for a wind side, and so on
            return null;
        }
        return d;
    }

    // Why builder asks found no site since the last status line (diagnostics, headless 12-10 TECH T1:
    // crew 0 for five minutes with 23 energy sites open).
    array<int> why = {0, 0, 0, 0, 0, 0, 0, 0};   // asks, busy, far, crew full, started frame, threat, no def, none
    string WhyText() {
        string s = "asks " + why[0] + " busy " + why[1] + " far " + why[2] + " full " + why[3] + " frame " + why[4]
            + " threat " + why[5] + " nodef " + why[6] + " none " + why[7];
        for (uint i = 0; i < why.length(); ++i) why[i] = 0;
        return s;
    }

    IUnitTask@ Work(CCircuitUnit@ u) {
        if (!Active() || u is null || u.circuitDef is null) return null;
        if (IsRez(u.circuitDef)) return RezWork(u);
        if (UnitHelpers::IsCommander(u.circuitDef) || u.circuitDef.GetBuildSpeed() <= 0.0f || !u.circuitDef.IsMobile()) return null;
        ++why[0];
        if (Busy(u)) { ++why[1]; return null; }
        const AIFloat3 at = u.GetPos(ai.frame);
        const int64 mine = CrewSite(u.id);
        if (mine >= 0 && mine < int(sites.length())) {
            Site@ s = sites[uint(mine)];
            if (!s.done && !s.givenUp && s.task !is null && !s.task.IsDead()) return s.task;
            if (!s.done && !s.givenUp && s.wreckTask !is null && !s.wreckTask.IsDead()) return s.wreckTask;
            crew.delete("" + u.id);
        } else if (mine >= 0) crew.delete("" + u.id);
        const float cr = Global::EcoRecovery::CrewRadius;
        if (MapHelpers::SqDist(at, Global::Map::StartPos) > cr * cr) { ++why[2]; return null; }
        if (int(crew.getSize()) >= Global::EcoRecovery::Crew) { ++why[3]; return null; }
        // a finished frame of our own keeps going (never swap a started structure)
        IBuilderTask@ cur = cast<IBuilderTask>(u.task);
        if (cur !is null && !cur.IsDead() && cur.target !is null && Task::BuildType(cur.GetBuildType()) < Task::BuildType::REPAIR) { ++why[4]; return null; }
        // the rez lab when nobody brought rez bots
        if (Global::EcoRecovery::Rez && UnitHelpers::GetConstructorTier(u.circuitDef) == 1) {
            IUnitTask@ lab = RezLabTask(u);
            if (lab !is null) return lab;
        }
        const bool t2ok = T2Affordable();
        // 1. mexes (cheap, and the metal every other site waits on), 2. the factory, 3. energy,
        // 4. converters once the energy is back (ConvEnergyShare of the pre-loss income); nearest first
        // within each. Headless 12-10: with the factory first and +3 metal income the plant stalled for
        // a minute while the mex spots stood empty; converters rebuilt at a third of the energy idled.
        const bool convOk = aiEconomyMgr.energy.income >= Global::EcoRecovery::ConvEnergyShare * preE;
        // 0. Salvage: while metal starves (income under SalvageShare of the pre-loss income and a small
        // bank), up to SalvageCrew builders reclaim the wrecks of cheap lost structures first; their metal
        // pays for the rest. Headless 12-10 TECH T2: +3 metal after the wipe with 24k metal of wrecks
        // around, the crew stalled on a T2 lab for six minutes.
        if (Global::EcoRecovery::Salvage && aiEconomyMgr.metal.income < Global::EcoRecovery::SalvageShare * preM
            && aiEconomyMgr.metal.current < Global::EcoRecovery::SalvageBank && Salvaging() < Global::EcoRecovery::SalvageCrew) {
            int best = -1; float bestD = 1e30f;
            for (uint i = 0; i < sites.length(); ++i) {
                Site@ s = sites[i];
                if (s.done || s.givenUp || s.kind == K_FACTORY || s.kind == K_MEX) continue;
                if (s.costM < Global::EcoRecovery::SalvageMinCost || s.costM > Global::EcoRecovery::SalvageMaxCost) continue;
                if ((s.task !is null && !s.task.IsDead()) || (s.wreckTask !is null && !s.wreckTask.IsDead())) continue;
                if (ai.frame - s.wreckFrame < Global::EcoRecovery::WreckRetrySeconds * SECOND) continue;
                if (ai.frame - s.rezFrame < Global::EcoRecovery::RezHoldSeconds * SECOND || !SiteClear(s)) continue;
                const float d = MapHelpers::SqDist(at, s.pos);
                if (d < bestD) { bestD = d; best = int(i); }
            }
            if (best >= 0) {
                IUnitTask@ w = ClearWreck(sites[uint(best)], u);
                if (w !is null) { crew.set("" + u.id, int64(best)); return w; }
            }
        }
        int threatSkips = 0, defSkips = 0;
        // Once the energy is back the converters go before the remaining energy sites, and energy sites stop at
        // EnergyDoneShare of the pre-loss income (headless 12-10 v6 FRONT T2: energy rose to 180 % while 26
        // converter sites stood open and the metal took 8 minutes).
        const bool energyDone = aiEconomyMgr.energy.income >= Global::EcoRecovery::EnergyDoneShare * preE;
        for (int step = 0; step < 4; ++step) {
            const int pass = (convOk && step >= 2) ? 5 - step : step;   // 0 mex, 1 factory, then 3 conv / 2 energy
            int best = -1; float bestD = 1e30f;
            for (uint i = 0; i < sites.length(); ++i) {
                Site@ s = sites[i];
                if (s.done || s.givenUp) continue;
                if (pass == 1 && (s.kind != K_FACTORY || !Global::EcoRecovery::Rebuild)) continue;
                if (pass == 0 && (s.kind != K_MEX || !Global::EcoRecovery::Mex)) continue;
                if (s.kind == K_MEX && ai.frame - s.nativeFrame < Global::EcoRecovery::MexNativeSeconds * SECOND) continue;
                if (pass == 2 && (s.kind == K_FACTORY || s.kind == K_CONV || (s.kind == K_MEX && Global::EcoRecovery::Mex) || (s.kind == K_ENERGY && (!Global::EcoRecovery::Eco || energyDone)))) continue;
                if (pass == 3 && (s.kind != K_CONV || !Global::EcoRecovery::Eco || !convOk)) continue;
                if (s.wreckTask !is null && !s.wreckTask.IsDead()) continue;
                // An order that died at once is not placed again for BlockedBackoffSeconds unless its wreck
                // can be reclaimed now (headless 12-10 AIR T1: the plant order was re-placed every 8 frames).
                if (s.blocked && ai.frame - s.blockedFrame < Global::EcoRecovery::BlockedBackoffSeconds * SECOND
                    && (!Global::EcoRecovery::ClearWrecks || ai.frame - s.wreckFrame < Global::EcoRecovery::WreckRetrySeconds * SECOND)) continue;
                if (s.kind == K_FACTORY) {
                    if (CrewOn(int(i)) >= Global::EcoRecovery::FactoryCrew || !FactoryAffordable(s)) continue;
                } else if (s.task !is null && !s.task.IsDead()) continue;
                // a wreck a rez bot is on is left to it
                if (s.kind != K_FACTORY && ai.frame - s.rezFrame < Global::EcoRecovery::RezHoldSeconds * SECOND) continue;
                if (!SiteClear(s)) { ++threatSkips; continue; }
                if (s.kind != K_MEX && SiteDef(s, u, t2ok) is null) { ++defSkips; continue; }
                const float d = MapHelpers::SqDist(at, s.pos);
                if (d < bestD) { bestD = d; best = int(i); }
            }
            if (best < 0) continue;
            Site@ s = sites[uint(best)];
            IUnitTask@ t = SiteTask(s, u, t2ok);
            if (t is null) continue;
            crew.set("" + u.id, int64(best));
            return t;
        }
        if (threatSkips > 0) ++why[5]; else if (defSkips > 0) ++why[6]; else ++why[7];
        return null;
    }

    int Salvaging() {
        int n = 0;
        for (uint i = 0; i < sites.length(); ++i) if (sites[i].wreckTask !is null && !sites[i].wreckTask.IsDead()) ++n;
        return n;
    }
    // A cheap plant (a T1 lab) is rebuilt at once; a dear one waits for metal: FactoryIncomeShare of the
    // pre-loss income, or half its cost banked (a T2 lab at +3 metal held two builders for minutes).
    bool FactoryAffordable(Site@ s) {
        if (s.costM <= Global::EcoRecovery::FactoryCheapCost) return true;
        return aiEconomyMgr.metal.income >= Global::EcoRecovery::FactoryIncomeShare * preM
            || aiEconomyMgr.metal.current >= 0.5f * s.costM;
    }

    // A wreck on the site blocks the build (the order dies at once, or no mex spot is open): a builder
    // reclaims it first, which also returns part of its metal. A rez bot's wreck is left to the rez bot.
    IUnitTask@ ClearWreck(Site@ s, CCircuitUnit@ u) {
        if (ai.frame - s.wreckFrame < Global::EcoRecovery::WreckRetrySeconds * SECOND) return null;
        @s.wreckTask = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH, s.pos, s.costM, 30 * SECOND, Global::EcoRecovery::WreckRadius));
        s.wreckFrame = ai.frame; s.blocked = false;
        if (s.wreckTask !is null) Log(KindName(s.kind) + " site at " + int(s.pos.x) + "," + int(s.pos.z) + ": " + u.circuitDef.GetName() + " " + u.id + " clears the wreck");
        return s.wreckTask;
    }

    IUnitTask@ SiteTask(Site@ s, CCircuitUnit@ u, bool t2ok) {
        if (s.task !is null && !s.task.IsDead()) return s.task;   // the factory crew joins the order
        if (s.task !is null && ai.frame - s.taskFrame < Global::EcoRecovery::BlockedSeconds * SECOND) { s.blocked = true; s.blockedFrame = ai.frame; }
        @s.task = null;
        if (s.blocked && Global::EcoRecovery::ClearWrecks) {
            IUnitTask@ w = ClearWreck(s, u);
            if (w !is null) return w;
        }
        IUnitTask@ t = null;
        string what;
        if (s.kind == K_MEX) {
            @t = aiEconomyMgr.EnqueueMexWithin(u, s.pos, 64.0f, 0, true);
            what = "mex";
            // No open spot: the native economy has the spot queued already (headless 12-10 v3: reclaiming
            // there only held the builder); it is left to that order for MexNativeSeconds.
            if (t is null) {
                // MexSpotAdmission bits: 1 spot 2 open 4 ours-open 8 reach 16 allowed 32 placeable 64 task
                // 128 staffed 256 frame. Headless 12-10 v5: lost spots read 59 for minutes (free on the
                // map, no order anywhere, but our economy still marks them closed: a dead mex order left its
                // claim), so neither we nor the native economy rebuilt them. Such a spot is built direct.
                const int adm = aiEconomyMgr.MexSpotAdmission(u, s.pos);
                const bool stale = (adm & (1 | 2 | 8 | 16 | 32)) == (1 | 2 | 8 | 16 | 32) && (adm & (4 | 64)) == 0;
                CCircuitDef@ md = stale ? MexDef(s, u, t2ok) : null;
                if (md !is null && Global::EcoRecovery::MexDirect) {
                    @t = aiBuilderMgr.Enqueue(TaskB::Spot(Task::BuildType::MEXUP, Task::Priority::NOW, md, s.pos, -1));
                    what = md.GetName() + " direct";
                }
                if (t is null) {
                    s.nativeFrame = ai.frame;
                    if (ai.frame - s.diagFrame >= 60 * SECOND) {
                        s.diagFrame = ai.frame;
                        Log("mex site at " + int(s.pos.x) + "," + int(s.pos.z) + ": no order, admission " + adm);
                    }
                    return null;
                }
            }
        } else {
            CCircuitDef@ d = SiteDef(s, u, t2ok);
            if (d is null) return null;
            if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;   // a lost structure may have left its cap full
            if (!d.IsAvailable(ai.frame)) return null;
            what = d.GetName();
            if (s.kind == K_FACTORY) {
                @t = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, d, s.pos, d, SQUARE_SIZE * 8, false, true, 300 * SECOND));
            } else {
                const Task::BuildType bt = (s.kind == K_CONV) ? Task::BuildType::CONVERT : Task::BuildType::ENERGY;
                @t = aiBuilderMgr.Enqueue(TaskB::Common(bt, Task::Priority::HIGH, d, s.pos, SQUARE_SIZE * 8, true, Global::EcoRecovery::SiteTaskSeconds * SECOND));
            }
        }
        if (t is null) return null;
        @s.task = t; s.taskFrame = ai.frame;
        if (s.how.length() == 0 && s.defId >= 0 && what != ai.GetCircuitDef(s.defId).GetName() && s.kind != K_MEX) s.how = "reset to " + what;
        Log(KindName(s.kind) + " site at " + int(s.pos.x) + "," + int(s.pos.z) + ": " + what + " by " + u.circuitDef.GetName() + " " + u.id
            + " (lost " + ((ai.frame - s.lostFrame) / SECOND) + " s ago, try " + (s.tries + 1) + ")");
        return t;
    }
}
