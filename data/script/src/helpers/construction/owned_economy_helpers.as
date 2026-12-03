// Membership only: completion, reach, position and task state are always read
// live by consumers. Native revision changes on create/death/gift/morph/load.
// Rebuild in original owned iteration order, preserving selection tie breaks.
namespace OwnedEconomy {
    bool initialized = false;
    uint revision = 0;
    string workerTargetName;
    array<Id> workers, extractors, geothermal;
    void Refresh() {
        const uint current = ai.GetOwnedUnitRevision();
        if (initialized && revision == current) return;
        initialized = true; revision = current;
        workers.resize(0); extractors.resize(0); geothermal.resize(0);
        array<Id>@ owned = ai.GetOwnedUnitIds();
        CCircuitDef@ workerTarget = workerTargetName.length() == 0 ? null : ai.GetCircuitDef(workerTargetName);
        for (uint index = 0; index < owned.length(); ++index) {
            CCircuitUnit@ unit = ai.GetTeamUnit(owned[index]);
            if (unit is null || unit.circuitDef is null) continue;
            const CCircuitDef@ definition = unit.circuitDef;
            if (workerTarget !is null && definition.IsMobile() && definition.CanBuild(workerTarget)) workers.insertLast(unit.id);
            if (definition.GetExtractsMetal() > 0) extractors.insertLast(unit.id);
            const string name = definition.GetName();
            if (name == "armgeo" || name == "armageo" || name == "corgeo" || name == "corageo"
                || name == "leggeo" || name == "legageo") geothermal.insertLast(unit.id);
        }
    }
    array<Id>@ Workers(const CCircuitDef@ target) {
        const string name = target is null ? "" : target.GetName();
        if (name != workerTargetName) { workerTargetName = name; initialized = false; }
        Refresh(); return workers;
    }
    array<Id>@ Extractors() { Refresh(); return extractors; }
    array<Id>@ Geothermal() { Refresh(); return geothermal; }

    // O(M) over the revision-maintained extractor subset, not all owned units
    // per builder. Read completion/position live; ownership changes invalidate
    // Refresh. A remembered coordinate is not evidence of an upgradeable mex.
    // Owner 2026-12-01: a TECH mex standing on a metal spot the mex-territory resolver gives to another
    // team (an ally) is not TECH's to upgrade. One native lookup per candidate; TECH only.
    bool OnAllySpot(const AIFloat3& in p) {
        if (Global::AISettings::Role != AiRole::TECH || !Global::RoleSettings::Tech::MexUpgradeSkipAllySpots) return false;
        const int owner = aiEconomyMgr.MexSpotOwner(p);
        return owner >= 0 && owner != ai.teamId;
    }
    // Owner 2026-12-01 (live AI 8): TECH's rush chain put T1 mexes on ally team 9's HOME spots at 1-2 min
    // (native admission let them through). A spot whose resolved owner is another team under a claiming
    // rule (home, lane, walk, race, sea, forward) is that ally's; NONE and the post-window openings
    // (OPEN_LAND 9, OPEN_CLASS 10) stay free to anyone, and a capture (built for its owner) is allowed.
    // Two cached native lookups; TECH only.
    bool AllyClaimedSpot(const AIFloat3& in p) {
        if (Global::AISettings::Role != AiRole::TECH || !Global::RoleSettings::Tech::MexUpgradeSkipAllySpots) return false;
        const int owner = aiEconomyMgr.MexSpotOwner(p);
        if (owner < 0 || owner == ai.teamId || aiEconomyMgr.MexCaptureOwner(p) >= 0) return false;
        const int rule = aiEconomyMgr.MexSpotRule(p);
        return rule != 0 && rule != 9 && rule != 10;
    }
    CCircuitUnit@ NearestUpgradeTarget(CCircuitUnit@ worker, const CCircuitDef@ upgrade,
            const AIFloat3& in center, float radius, bool reachable = false) {
        if (worker is null || upgrade is null || radius < 0.0f || (radius == 0.f && !reachable)) return null;
        array<Id>@ ids = Extractors();
        const AIFloat3 from = worker.GetPos(ai.frame);
        float best = 3.402823466e+38F;
        CCircuitUnit@ chosen = null;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ unit = ai.GetTeamUnit(ids[i]);
            if (unit is null || unit.GetBuildProgress() < 1.0f
                || unit.circuitDef.GetExtractsMetal() >= upgrade.GetExtractsMetal()) continue;
            const AIFloat3 pos = unit.GetPos(ai.frame);
            if (OnAllySpot(pos)) continue;   // owner 2026-12-01: TECH leaves its mexes on an ally's spots at T1
            const float distance = MapHelpers::SqDist(from, pos);
            if (distance >= best || (radius>0.f && MapHelpers::SqDist(center, pos) > radius * radius)) continue;
            if (reachable && !aiTerrainMgr.CanReachAtSafe(worker,pos,worker.circuitDef.GetBuildDistance())) continue;
            best = distance;
            @chosen = unit;
        }
        return chosen;
    }
}
