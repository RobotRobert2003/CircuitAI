// Owner 2026-12-18: T2/T3 battle squads add flak, up to Global::LaneFlak::MaxFlak in all, as enemy air
// has recently attacked the lane they push down. Settings and the full rule: settings/shared/lane_flak.as.
//
//   Update       every CheckSeconds: armed enemy air metal along each allied FRONT lane and round each
//                eligible squad, held as a peak that fades over MemorySeconds
//   Wanted       the flak count a lane (or squad) asks for now, 0..MaxFlak
//   Raise        composition: the flak names to add to a squad about to be queued
//   Register     a T2/T3 battle squad that may be topped up once launched (FrontArtySquad, FrontWaveEscort,
//                HeavyWave, TechRushSquad call it with the squad's lab type)
//   TopUp        every TopUpSeconds: each launched eligible squad short of its wanted flak orders the rest
//                through SquadUtility::RequestFlak (our T2 lab, else an ally's)
//
// Cost: Update O(contacts x lanes x lane points + contacts x squads) every 5 s (lanes <= 8, about 20 points,
// a few dozen squads at most); TopUp one pass over our units every 10 s, O(units + squads x orders).
// Log [LaneFlak].
#include "../../define.as"
#include "../../unit.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../task.as"

namespace LaneAir {
    // per lane (FRONT team id) and per squad: the decaying peak
    class Memory { float peak = 0.0f; int frame = -1; float now = 0.0f; }
    dictionary lanes;      // "team" -> Memory@
    dictionary squads;     // "squad" -> Memory@
    Memory@ teamAir = Memory();   // all armed enemy air our team sees, map-wide (FactoryAA)
    array<int> eligible;           // registered T2/T3 battle squads
    array<bool> eligibleVehicle;   // parallel: the squad prefers vehicle-plant flak
    array<string> eligibleLabel;   // parallel: for the log
    array<int> lastTopUp;          // parallel: frame of the squad's last top-up order (-1 none)
    int nextCheck = 0, nextTopUp = 0;
    int lastLogFrame = -100000;

    void Log(const string &in t) { GenericHelpers::LogUtil("[LaneFlak] " + t, 1); }

    bool IsFlak(const string &in n) {
        return n == "armaak" || n == "coraak" || n == "legadvaabot" || n == "armyork" || n == "corsent" || n == "legvflak";
    }
    // The flak a lab type of this side builds (vehicle: Shredder / Fury / Charon; bot: Archangel / Manticore / Aquilon).
    string FlakOf(const string &in side, bool vehicle) {
        if (side == "armada") return vehicle ? "armyork" : "armaak";
        if (side == "cortex") return vehicle ? "corsent" : "coraak";
        if (side == "legion") return vehicle ? "legvflak" : "legadvaabot";
        return "";
    }

    float Held(Memory@ m) {
        if (m is null) return 0.0f;
        const int memory = int(Global::LaneFlak::MemorySeconds * SECOND);
        float decayed = 0.0f;
        if (m.frame >= 0 && memory > 0) decayed = m.peak * AiMax(0.0f, 1.0f - float(ai.frame - m.frame) / float(memory));
        return AiMax(m.now, decayed);
    }
    void Observe(Memory@ m, float metal) {
        m.now = metal;
        if (metal >= Held(m) || m.frame < 0) { m.peak = metal; m.frame = ai.frame; }
    }
    Memory@ Get(dictionary@ d, int key, bool create) {
        Memory@ m = null;
        if (d.get("" + key, @m) && m !is null) return m;
        if (!create) return null;
        @m = Memory();
        d.set("" + key, @m);
        return m;
    }

    float LaneHeld(int team) { return team < 0 ? 0.0f : Held(Get(lanes, team, false)); }
    float SquadHeld(int squad) { return Held(Get(squads, squad, false)); }

    // Flak wanted for `metal` of recent air: ceil(metal / MetalPerFlak), 0 below MinMetal, at most MaxFlak.
    int Wanted(float metal) {
        if (!Global::LaneFlak::Enabled || metal < Global::LaneFlak::MinMetal) return 0;
        const float per = AiMax(1.0f, Global::LaneFlak::MetalPerFlak);
        return AiMin(AiMax(0, Global::LaneFlak::MaxFlak), int(ceil(metal / per)));
    }

    // Composition: how many flak a squad with `base` flak, pushing `lane`, should be queued with (never below base).
    int Total(int lane, int base) {
        if (!Global::LaneFlak::Enabled) return base;
        return AiMax(base, Wanted(LaneHeld(lane)));
    }

    // Composition: add flak names of `flak` to `names` until it holds Total(lane, its flak now); the count added.
    // atFront: put them first (a bot squad's support comes out before its main units).
    int Raise(array<string>@ names, const string &in flak, int lane, const string &in what, bool atFront = false) {
        if (names is null || flak.isEmpty() || !Global::LaneFlak::Enabled) return 0;
        int have = 0;
        for (uint i = 0; i < names.length(); ++i) if (IsFlak(names[i])) ++have;
        const int want = Total(lane, have);
        const int add = AiMax(0, want - have);
        for (int i = 0; i < add; ++i) { if (atFront) names.insertAt(0, flak); else names.insertLast(flak); }
        if (add > 0) Log(what + ": lane " + lane + " held " + int(LaneHeld(lane)) + " metal of enemy air -> " + want + " flak (+" + add + " " + flak + ")");
        return add;
    }

    // The lane a squad rallying at `rally` will push (BattleSquads::HomeLane: ours, else the nearest allied FRONT lane).
    int LaneFor(const AIFloat3 &in rally) { return BattleSquads::HomeLane(rally); }

    void Register(int squad, bool vehicle, const string &in label) {
        if (squad < 0 || eligible.find(squad) >= 0) return;
        eligible.insertLast(squad); eligibleVehicle.insertLast(vehicle); eligibleLabel.insertLast(label); lastTopUp.insertLast(-1);
    }

    // AiUpdate (main.as) every frame call; works every CheckSeconds / TopUpSeconds.
    void Update() {
        if (!Global::LaneFlak::Enabled) return;
        if (ai.frame >= nextCheck) {
            nextCheck = ai.frame + AiMax(1, Global::LaneFlak::CheckSeconds) * SECOND;
            Sense();
        }
        if (Global::LaneFlak::TopUp && ai.frame >= nextTopUp) {
            nextTopUp = ai.frame + AiMax(1, Global::LaneFlak::TopUpSeconds) * SECOND;
            TopUp();
        }
    }

    // Armed enemy air along each FRONT lane and round each eligible squad. O(contacts x (lane points + squads)).
    void Sense() {
        for (int i = int(eligible.length()) - 1; i >= 0; --i) {
            if (aiMilitaryMgr.BattleSquadSize(eligible[i]) >= 0) continue;
            squads.delete("" + eligible[i]);
            eligible.removeAt(uint(i)); eligibleVehicle.removeAt(uint(i)); eligibleLabel.removeAt(uint(i)); lastTopUp.removeAt(uint(i));
        }
        const int contacts = aiBattle.GetAirContactCount();
        array<AIFloat3> pos; array<float> cost;
        for (int c = 0; c < contacts; ++c) {
            if (!aiBattle.IsAirContactArmed(c)) continue;
            pos.insertLast(aiBattle.GetAirContactPos(c));
            cost.insertLast(aiBattle.GetAirContactCost(c));
        }
        float all = 0.0f;
        for (uint k = 0; k < cost.length(); ++k) all += cost[k];
        Observe(teamAir, all);
        const array<int>@ teams = CoverageLanes::LaneTeams();
        const float width = Global::LaneFlak::LaneWidth;
        for (uint t = 0; t < teams.length(); ++t) {
            float metal = 0.0f;
            if (pos.length() > 0) {
                array<AIFloat3>@ path = CoverageLanes::LaneOf(teams[t]);
                if (path !is null) {
                    for (uint k = 0; k < pos.length(); ++k) {
                        float off;
                        CoverageLanes::Progress(path, pos[k], off);
                        if (off <= width) metal += cost[k];
                    }
                }
            }
            Memory@ m = Get(lanes, teams[t], metal > 0.0f);
            if (m !is null) Observe(m, metal);
        }
        const float sq = Global::LaneFlak::SquadRadius * Global::LaneFlak::SquadRadius;
        for (uint s = 0; s < eligible.length(); ++s) {
            float metal = 0.0f;
            if (pos.length() > 0) {
                const AIFloat3 at = aiMilitaryMgr.BattleSquadPosition(eligible[s]);
                if (at.x >= 0.0f) for (uint k = 0; k < pos.length(); ++k) if (MapHelpers::SqDist(at, pos[k]) <= sq) metal += cost[k];
            }
            Memory@ m = Get(squads, eligible[s], metal > 0.0f);
            if (m !is null) Observe(m, metal);
        }
        if (ai.frame - lastLogFrame >= 60 * SECOND) {
            string s = "";
            for (uint t = 0; t < teams.length(); ++t) {
                const float h = LaneHeld(teams[t]);
                if (h > 0.0f) s += (s.isEmpty() ? "" : ", ") + "team " + teams[t] + " " + int(h) + " (" + Wanted(h) + " flak)";
            }
            const float map = Held(teamAir);
            if (!s.isEmpty() || map > 0.0f) { Log("recent enemy air map-wide " + int(map) + "; by lane: " + s); lastLogFrame = ai.frame; }
        }
    }

    // Top-up: one pass over our units counts living flak per eligible squad. O(units + squads x orders).
    void TopUp() {
        if (eligible.length() == 0) return;
        array<int> have(eligible.length(), 0);
        array<Id>@ owned = ai.GetOwnedUnitIds();
        for (uint k = 0; k < owned.length(); ++k) {
            const int sq = aiMilitaryMgr.BattleSquadOf(int(owned[k]));
            if (sq < 0) continue;
            const int i = eligible.find(sq);
            if (i < 0) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(owned[k]);
            if (u !is null && u.circuitDef !is null && IsFlak(u.circuitDef.GetName())) ++have[uint(i)];
        }
        const int gap = AiMax(0, Global::LaneFlak::TopUpGapSeconds) * SECOND;
        for (uint i = 0; i < eligible.length(); ++i) {
            const int squad = eligible[i];
            if (!BattleSquads::IsTracked(squad)) continue;   // still gathering: its composition already counted the lane
            if (lastTopUp[i] >= 0 && ai.frame - lastTopUp[i] < gap) continue;
            if (SquadUtility::HasTopUp(squad)) continue;
            const int lane = BattleSquads::LaneTeamOf(squad);
            const float laneAir = LaneHeld(lane), ownAir = SquadHeld(squad);
            const int want = Wanted(AiMax(laneAir, ownAir));
            const int owed = SquadUtility::FlakOwed(squad);
            const int missing = want - have[i] - owed;
            if (missing <= 0) continue;
            lastTopUp[i] = ai.frame;
            Log(eligibleLabel[i] + " (squad " + squad + "): lane " + lane + " air " + int(laneAir) + ", round it " + int(ownAir)
                + " -> " + want + " flak; has " + have[i] + ", owed " + owed + ": orders " + missing);
            SquadUtility::RequestFlak(squad, missing, aiMilitaryMgr.BattleSquadPosition(squad), eligibleVehicle[i], eligibleLabel[i]);
        }
    }

    // FactoryAA (owner 2026-12-18): the native anti_air response rule, checked by a FRONT T2 ground lab
    // ahead of its mass wave. Our AA metal = this AI's finished mobile units with the anti_air response
    // role (as CMilitaryManager::AddResponse counts them), re-summed at most every OwnAACacheSeconds.
    float ownAA = 0.0f;
    int ownAAFrame = -100000;
    float OwnAAMetal() {
        if (ai.frame - ownAAFrame < int(Global::LaneFlak::OwnAACacheSeconds * SECOND)) return ownAA;
        ownAAFrame = ai.frame;
        ownAA = 0.0f;
        array<Id>@ owned = ai.GetOwnedUnitIds();
        for (uint k = 0; k < owned.length(); ++k) {
            CCircuitUnit@ u = ai.GetTeamUnit(owned[k]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f) continue;
            // a flak type counts even without the anti_air role (Charon had none until 2026-12-18)
            if (u.circuitDef.IsRespRoleAny(Unit::Role::AA.mask) || IsFlak(u.circuitDef.GetName())) ownAA += u.circuitDef.costM;
        }
        return ownAA;
    }

    // Does the native rule ask for AA now? CMilitaryManager::RoleProbability's gates for the anti_air
    // role (its ratio, factor and maxPercent from response.json): enemy air x ratio >= our AA metal x
    // factor, our AA + one more within maxPercent of the army. Enemy air here is the armed air our team
    // has seen recently, map-wide (held peak fading over MemorySeconds), not the native ever-seen total:
    // that total only drops for kills seen in LOS and reached 228k metal in a 40 min headless game
    // (2026-12-18 g2), where FRONTs then built AA without end and the T2 mass wave never ran.
    bool NativeWantsAA(float addCost, float &out enemyAir, float &out ratio, float &out factor) {
        enemyAir = Held(teamAir);
        ratio = 0.0f; factor = 1.0f;
        const SResponseInfo@ r = aiMilitaryMgr.GetResponseInfo(Unit::Role::AA.type);
        if (r is null) return false;
        factor = r.factor;
        const SVsInfo@ vs = r.GetVsInfo(Unit::Role::AIR.type);
        if (vs is null) return false;
        ratio = vs.ratio;
        const float own = OwnAAMetal();
        if (enemyAir < Global::LaneFlak::MinMetal || enemyAir * ratio < own * factor) return false;
        return own + addCost <= (aiMilitaryMgr.armyCost + addCost) * r.maxPercent;
    }

    IUnitTask@ FactoryAA(CCircuitUnit@ u, const string &in side, bool vehicle) {
        if (!Global::LaneFlak::FactoryAA || u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f) return null;
        const string flak = FlakOf(side, vehicle);
        CCircuitDef@ d = flak.isEmpty() ? null : ai.GetCircuitDef(flak);
        if (d is null || !u.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame)) return null;
        float enemyAir, ratio, factor;
        if (!NativeWantsAA(d.costM, enemyAir, ratio, factor)) return null;
        Log("[FactoryAA] " + u.circuitDef.GetName() + "(" + u.id + ") builds " + flak + ": recent enemy air " + int(enemyAir)
            + " x " + ratio + " >= our AA " + int(OwnAAMetal()) + " x " + factor + " (ahead of the mass wave and siege)");
        return aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, d, u.GetPos(ai.frame), 64.f));
    }

    void Load() {
        ownAA = 0.0f; ownAAFrame = -100000;
        lanes.deleteAll(); squads.deleteAll(); @teamAir = Memory();
        eligible.resize(0); eligibleVehicle.resize(0); eligibleLabel.resize(0); lastTopUp.resize(0);
        nextCheck = 0; nextTopUp = 0; lastLogFrame = -100000;
    }
}
