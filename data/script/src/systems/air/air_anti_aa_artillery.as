// AIR: enemy anti-air near home is shelled by a static gun our own air constructors build (owner, 2026-12-16).
//
// Owner: "add for AIR if aa bots, vehicles, or aa static is detected within 1800 of its home base, to task a t1 air
// con to build the agitator/gauntlet/amputator in range of the enemy aa if metal minima 10s is 25m/s and energy
// income is at least 500 e/s. If AIR is t2, then task a t2 air con to built a rattlesnake/persecutor/eviscerator in
// range of the enemy aa bots, vehicles, or static. Prefer locations closer to base than further away."
//
// Readings:
//  - home base: this AI's start (Global::Map::StartPos), 2-D distance at most AntiAAArtyBaseRadius (1800).
//  - enemy anti-air: an identified enemy ground unit (bot, vehicle) or structure whose definition has the AA role,
//    or anti-air weapons and no surface-to-land weapon; seen / radar contacts and remembered structures (ghosts).
//    Commanders and aircraft never.
//  - metal: the 10 s minimum metal income (Economy::GetMinMetalIncomeLast10s) at least AntiAAArtyMinMetalIncome
//    (25); energy: the current energy income at least AntiAAArtyMinEnergyIncome (500), for both tiers.
//  - "AIR is t2": a finished T2 aircraft plant (AirEconomy::t2 > 0). Then the T2 gun (Rattlesnake armamb,
//    Persecutor cortoast, Eviscerator legacluster) by T2 air constructors, else the T1 gun (Gauntlet armguard,
//    Agitator corpun, Amputator legcluster) by T1 air constructors (the lists and crew rules of air_artillery.as).
//  - in range: at most AntiAAArtyRangeFraction (98%, owner rule 2026-12-06) of the gun's height-aware reach from
//    the site to the target (aiBattle.EffectiveRange). Of the sites that reach, the one nearest our start wins.
//  - the site stays outside every known enemy anti-air reach + AntiAAArtyCrewMargin (the air constructors hover
//    within their 136 build distance of it), outside known enemy static land guns (EnemyStaticCovering) and
//    observed ground hazards, on land the gun's footprint can be reserved on. An anti-air unit that out-ranges our
//    gun (Mercury / Screamer 2400) gets no site and is held.
// The job is an AIR-owned AirArtillery job (team -1): its crew is kept on it, lost members replaced, its clock fits
// the gun's build time, and a request with no free air constructor waits for one (air.as builds it). One job at a
// time; at most AntiAAArtyMaxT1 guns of the T1 list and AntiAAArtyMaxT2 of the T2 list of ours stand (owner 12-16: 1 each); a target one of our guns already reaches
// is skipped; a target whose job failed or that has no site is held AntiAAArtyHoldSeconds.
//
// Cost: every AntiAAArtyScanSeconds (5) while AIR and no own job is open: one ground-contact + ghost pass (C + G).
// Only with an anti-air target in the radius and the gates open: one owned-unit pass, then for at most
// AntiAAArtyTargetsPerScan targets a sort of 6 x 9 candidate sites by distance home and, nearest first, cheap tests
// (reach, O(A) anti-air reach) before CanReserveBuilding, GroundHazard and EnemyStaticCovering (O(enemy infos)),
// stopping at the first site that passes. Log [AIR][AntiAAArty].
#include "../../global.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"

namespace AirAntiAAArtillery {
    const array<float> Rings = { 0.98f, 0.9f, 0.8f, 0.7f, 0.6f, 0.5f };      // shares of the gun's nominal range
    const array<float> Angles = { 0.0f, 20.0f, -20.0f, 40.0f, -40.0f, 60.0f, -60.0f, 80.0f, -80.0f };   // off home
    const float DEG = 3.14159265f / 180.0f;
    const float ThreatScan = 2600.0f;   // anti-air this far beyond the base radius can still cover a site

    class Target {
        int id = -1;
        AIFloat3 pos;
        CCircuitDef@ def;
        float dist = 0.0f;   // from our start
    }
    class Threat {
        AIFloat3 pos;
        float reach = 0.0f;  // its anti-air range
    }
    class OurGun {
        AIFloat3 pos;
        const CCircuitDef@ def;
    }

    int lastScan = -100000;
    int nextSerial = 1;
    int openSerial = -1;
    int openTarget = -1;
    AIFloat3 openSite;
    string openWhat = "";
    dictionary holds;          // target id -> frame its hold ends
    dictionary fails;          // target id -> failed jobs in a row (the hold grows with them, up to 5x)
    string lastWhy = "";       // the state key last logged
    int lastWhyFrame = -100000;
    array<CCircuitDef@> guns;  // T1 then T2 gun definitions
    uint t1Guns = 0;           // the first t1Guns entries of guns are the T1 list
    bool defsDone = false;

    bool On() { return Global::AISettings::Role == AiRole::AIR && Global::RoleSettings::Air::AntiAAArty; }
    void Log(const string &in s) { GenericHelpers::LogUtil("[AIR][AntiAAArty] " + s, 1); }
    // A state line when the state changes (at most every 30 s while it flickers) and every 5 min while it holds;
    // the key names the state, the text carries the numbers
    void Why(const string &in key, const string &in w) {
        const int since = ai.frame - lastWhyFrame;
        if (key == lastWhy ? since < 300 * SECOND : since < 30 * SECOND) return;
        lastWhy = key; lastWhyFrame = ai.frame;
        Log(w);
    }

    void Defs() {
        if (defsDone) return;
        defsDone = true;
        for (int t = 1; t <= 2; ++t) {
            const array<string>@ names = t >= 2 ? Global::RoleSettings::Front::PorcClusterT2Guns : Global::RoleSettings::Front::PorcClusterT1Guns;
            for (uint i = 0; i < names.length(); ++i) {
                CCircuitDef@ d = ai.GetCircuitDef(names[i]);
                if (d !is null) guns.insertLast(d);
            }
            if (t == 1) t1Guns = guns.length();
        }
    }
    // 1 for a gun of the T1 list, 2 for the T2 list, 0 for anything else
    int GunTier(const CCircuitDef@ d) {
        for (uint i = 0; i < guns.length(); ++i) if (guns[i] is d) return i < t1Guns ? 1 : 2;
        return 0;
    }

    // Anti-air on the ground: AA role, or weapons that hit aircraft and none that hit the ground
    bool IsAA(const CCircuitDef@ d) {
        if (d is null || d.IsAbleToFly() || d.IsRoleAny(Unit::Role::COMM.mask)) return false;
        if (d.IsRoleAny(Unit::Role::AA.mask)) return true;
        return d.HasSurfToAir() && !d.HasSurfToLand();
    }
    float AirReach(const CCircuitDef@ d) {
        const float r = d.GetMaxRange(0);   // CCircuitDef::RangeType::AIR
        return r > 0.0f ? r : d.GetMaxRange();
    }

    // From AirArtillery (End / an expired or refused wait): our open job ended
    void Ended(int serial, bool built, const string &in why) {
        if (serial != openSerial) return;
        if (built) Log("gun " + openWhat + " stands at (" + int(openSite.x) + "," + int(openSite.z) + ") against target " + openTarget);
        int n = 0;
        fails.get("" + openTarget, n);
        if (built) fails.delete("" + openTarget);
        else {
            n = AiMin(5, n + 1);
            fails.set("" + openTarget, n);
            const int hold = Global::RoleSettings::Air::AntiAAArtyHoldSeconds * n;
            Log("job for target " + openTarget + " (" + openWhat + ") failed: " + why + "; target held " + hold + " s (" + n + " in a row)");
            holds.set("" + openTarget, ai.frame + hold * SECOND);
        }
        openSerial = -1; openTarget = -1; openWhat = "";
        lastScan = ai.frame - Global::RoleSettings::Air::AntiAAArtyScanSeconds * SECOND + SECOND;   // rescan in 1 s
    }

    bool Held(int id) {
        int until = -1;
        if (!holds.get("" + id, until)) return false;
        if (ai.frame < until) return true;
        holds.delete("" + id);
        return false;
    }

    void Tick() {
        if (!On()) return;
        if (ai.frame - lastScan < Global::RoleSettings::Air::AntiAAArtyScanSeconds * SECOND) return;
        lastScan = ai.frame;
        if (AiPerfEnabled) AiPerfBeginLabel("air-anti-aa-arty");
        Scan();
        if (AiPerfEnabled) AiPerfEndLabel();
    }

    void Scan() {
        if (AirArtillery::OwnOpen()) return;
        if (openSerial >= 0) { openSerial = -1; openTarget = -1; }   // no job of ours is open any more
        Defs();
        const AIFloat3 home = Global::Map::StartPos;
        const float radius = Global::RoleSettings::Air::AntiAAArtyBaseRadius;
        array<Target@> targets;
        array<Threat@> threats;
        const float scan = radius + ThreatScan;
        // seen / radar contacts and remembered structures; the two lists are disjoint
        const int nc = aiBattle.GetGroundContactCount(), ng = aiBattle.GetGhostCount();
        for (int i = 0; i < nc + ng; ++i) {
            const bool ghost = i >= nc;
            CCircuitDef@ d = ai.GetCircuitDef(ghost ? aiBattle.GetGhostDefId(i - nc) : aiBattle.GetGroundContactDefId(i));
            if (!IsAA(d)) continue;
            const AIFloat3 p = ghost ? aiBattle.GetGhostPos(i - nc) : aiBattle.GetGroundContactPos(i);
            const float sq = MapHelpers::SqDist(p, home);
            if (sq > scan * scan) continue;
            Threat@ th = Threat(); th.pos = p; th.reach = AirReach(d);
            threats.insertLast(th);
            if (sq > radius * radius) continue;
            Target@ t = Target(); t.id = ghost ? -1 : aiBattle.GetGroundContactId(i); t.pos = p; @t.def = d; t.dist = sqrt(sq);
            uint at = 0;   // nearest our start first
            while (at < targets.length() && targets[at].dist <= t.dist) ++at;
            targets.insertAt(at, t);
        }
        if (targets.length() == 0) { Why("none", "no enemy anti-air within " + int(radius) + " of our start"); return; }
        // ghost targets have no unit id here: key their holds by position (64-elmo cells)
        for (uint i = 0; i < targets.length(); ++i)
            if (targets[i].id < 0) targets[i].id = -(1 + int(targets[i].pos.x / 64.0f) * 4096 + int(targets[i].pos.z / 64.0f));

        const float mi = Economy::GetMinMetalIncomeLast10s();
        const float ei = aiEconomyMgr.energy.income;
        if (mi < Global::RoleSettings::Air::AntiAAArtyMinMetalIncome || ei < Global::RoleSettings::Air::AntiAAArtyMinEnergyIncome) {
            Why("economy", targets.length() + " enemy anti-air near home (nearest " + targets[0].def.GetName() + " at " + int(targets[0].dist)
                + "); waiting for economy: 10 s minimum metal +" + int(mi) + " (need " + int(Global::RoleSettings::Air::AntiAAArtyMinMetalIncome)
                + "), energy +" + int(ei) + " (need " + int(Global::RoleSettings::Air::AntiAAArtyMinEnergyIncome) + ")");
            return;
        }
        const int tier = AirEconomy::t2 > 0 ? 2 : 1;

        // one owned-unit pass: our standing guns, and the gun a free air constructor of the tier builds
        array<OurGun@> ours;
        int ourT1 = 0, ourT2 = 0;
        CCircuitDef@ gun = null;
        bool free = false;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; ids !is null && i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null) continue;
            const int gt = GunTier(u.circuitDef);
            if (gt > 0) {
                OurGun@ g = OurGun(); g.pos = u.GetPos(ai.frame); @g.def = u.circuitDef;
                ours.insertLast(g);
                if (gt == 1) ++ourT1; else ++ourT2;
                continue;
            }
            if (free || !UnitHelpers::IsAirConstructor(u.circuitDef) || u.GetBuildProgress() < 1.0f) continue;
            CCircuitDef@ d = AirArtillery::GunFor(tier, u);
            if (d is null) continue;
            const bool isFree = AirArtillery::FreeAirCon(u);
            if (gun is null || isFree) { @gun = d; free = isFree; }
        }
        // our own guns of the tier, frames included (a frame under way counts: no second order on top of it)
        const int have = tier >= 2 ? ourT2 : ourT1;
        const int cap = tier >= 2 ? Global::RoleSettings::Air::AntiAAArtyMaxT2 : Global::RoleSettings::Air::AntiAAArtyMaxT1;
        if (have >= cap) {
            Why("cap" + tier, "enemy anti-air near home, but " + have + " T" + tier + " gun(s) of ours stand (cap " + cap + ")");
            return;
        }
        if (gun is null) { Why("crew" + tier, "enemy anti-air near home, but no T" + tier + " air constructor of ours builds a T" + tier + " gun"); return; }

        const float frac = Global::RoleSettings::Air::AntiAAArtyRangeFraction;
        int tried = 0;
        string last = "";
        for (uint i = 0; i < targets.length() && tried < Global::RoleSettings::Air::AntiAAArtyTargetsPerScan; ++i) {
            Target@ t = targets[i];
            if (Held(t.id)) continue;
            bool reached = false;
            for (uint g = 0; g < ours.length() && !reached; ++g) {
                const float r = aiBattle.EffectiveRange(ours[g].def, ours[g].pos, t.pos) * frac;
                reached = MapHelpers::SqDist(ours[g].pos, t.pos) <= r * r;
            }
            if (reached) continue;
            ++tried;
            AIFloat3 site;
            string why;
            if (!FindSite(gun, t, threats, site, why)) {
                holds.set("" + t.id, ai.frame + Global::RoleSettings::Air::AntiAAArtyHoldSeconds * SECOND);
                last = t.def.GetName() + " at (" + int(t.pos.x) + "," + int(t.pos.z) + "): " + why;
                Log("no site for " + gun.GetName() + " against " + last + "; held " + Global::RoleSettings::Air::AntiAAArtyHoldSeconds + " s");
                continue;
            }
            const uint want = uint(AiMax(1, Global::RoleSettings::Air::AntiAAArtyCons));
            // the clock fits the build: build time over the crew's power, x1.3, plus a minute to fly there
            float power = 0.0f;
            CCircuitDef@ con = ai.GetCircuitDef(UnitHelpers::GetSideForUnitName(gun.GetName()) == "legion"
                ? (tier >= 2 ? "legaca" : "legca") : UnitHelpers::GetSideForUnitName(gun.GetName()) == "cortex"
                ? (tier >= 2 ? "coraca" : "corca") : (tier >= 2 ? "armaca" : "armca"));
            if (con !is null) power = con.GetBuildSpeed() * float(want);
            const int seconds = AiMax(Global::RoleSettings::Front::AirBuildOrderSeconds,
                power > 0.0f ? int(gun.GetBuildTime() / power * 1.3f) + 60 : 0);
            const int serial = nextSerial++;
            string refused;
            const int took = AirArtillery::TakeOwn(serial, tier, gun, site, want, seconds, refused);
            const string what = gun.GetName() + " at (" + int(site.x) + "," + int(site.z) + ") against " + t.def.GetName() + " "
                + (t.id >= 0 ? "" + t.id : "image") + " at (" + int(t.pos.x) + "," + int(t.pos.z) + "), " + int(t.dist)
                + " from our start, " + int(sqrt(MapHelpers::SqDist(site, t.pos))) + " from the target (reach "
                + int(aiBattle.EffectiveRange(gun, site, t.pos)) + ")";
            if (took == 0) {
                holds.set("" + t.id, ai.frame + Global::RoleSettings::Air::AntiAAArtyHoldSeconds * SECOND);
                Log("T" + tier + " " + what + " refused: " + refused);
                continue;
            }
            openSerial = serial; openTarget = t.id; openSite = site; openWhat = gun.GetName();
            lastWhy = "";
            Log("T" + tier + " request " + serial + ": up to " + want + " T" + tier + " air constructors build " + what
                + (took == 2 ? "; waiting for a free air constructor" : "") + "; clock " + seconds + " s; metal +" + int(mi)
                + " energy +" + int(ei));
            return;
        }
        if (last != "") Why("nosite", "no gun ordered this scan; last: " + last);
    }

    // The site nearest our start that reaches the target, clear of enemy anti-air, porc and ground hazards
    bool FindSite(CCircuitDef@ gun, Target@ t, const array<Threat@>& in threats, AIFloat3 &out site, string &out why) {
        const AIFloat3 home = Global::Map::StartPos;
        float dx = home.x - t.pos.x, dz = home.z - t.pos.z;
        float len = sqrt(dx * dx + dz * dz);
        if (len < 1.0f) { dx = 0.0f; dz = 1.0f; len = 1.0f; }
        dx /= len; dz /= len;
        const float nominal = gun.GetMaxRange();
        const float frac = Global::RoleSettings::Air::AntiAAArtyRangeFraction;
        const float margin = Global::RoleSettings::Air::AntiAAArtyCrewMargin;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        array<AIFloat3> cand;
        array<float> score;
        for (uint r = 0; r < Rings.length(); ++r) {
            const float dist = nominal * Rings[r];
            for (uint a = 0; a < Angles.length(); ++a) {
                const float c = cos(Angles[a] * DEG), s = sin(Angles[a] * DEG);
                AIFloat3 p(t.pos.x + (dx * c - dz * s) * dist, 0.0f, t.pos.z + (dx * s + dz * c) * dist);
                if (p.x < 64.0f || p.z < 64.0f || p.x > w - 64.0f || p.z > h - 64.0f) continue;
                const float sq = MapHelpers::SqDist(p, home);
                uint at = 0;   // nearest our start first
                while (at < score.length() && score[at] <= sq) ++at;
                cand.insertAt(at, p); score.insertAt(at, sq);
            }
        }
        int nReach = 0, nAA = 0, nWater = 0, nBlocked = 0, nHazard = 0, nPorc = 0;
        for (uint i = 0; i < cand.length(); ++i) {
            AIFloat3 p = cand[i];
            p.y = aiBattle.Height(p);
            if (p.y < 0.0f) { ++nWater; continue; }
            const float reach = aiBattle.EffectiveRange(gun, p, t.pos) * frac;
            if (MapHelpers::SqDist(p, t.pos) > reach * reach) { ++nReach; continue; }
            bool covered = false;
            for (uint k = 0; k < threats.length() && !covered; ++k) {
                const float rr = threats[k].reach + margin;
                covered = MapHelpers::SqDist(p, threats[k].pos) <= rr * rr;
            }
            if (covered) { ++nAA; continue; }
            if (!aiTerrainMgr.CanReserveBuilding(gun, p, 0)) { ++nBlocked; continue; }
            if (aiBattle.GroundHazard(p, 0.0f) > 0.0f) { ++nHazard; continue; }
            if (aiBattle.EnemyStaticCovering(p, 0.0f, 0.0f) >= 0) { ++nPorc; continue; }
            site = p;
            return true;
        }
        why = "of " + cand.length() + " sites " + nReach + " out of reach, " + nAA + " in enemy anti-air reach, " + nWater + " water, "
            + nBlocked + " blocked, " + nHazard + " in observed enemy fire, " + nPorc + " in enemy porc reach";
        return false;
    }
}
