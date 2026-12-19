// Heavy T3 wave hold (owner, 2026-11-16). Settings: settings/shared/heavy_wave.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"

/******************************************************************************

HEAVY WAVE

TECH and FRONT gantries. Owner 2026-12-07: no timer. After the first
InitialUnits (10) units out of our gantries (the t3rush / FRONT rush opening
and its battle squad, unchanged), every UnitsPerRoll (3) more gantry units
earn one RollChance (50%) roll, taken on the next gantry ask. Units of a wave
do not count. A roll earned while a wave is still building or holding waits
for its close (at most MaxPendingRolls wait). Owner 2026-12-19: a FRONT's
first roll comes with its FirstRollUnitFront-th (4th) gantry unit instead
(OpeningUnits), and FrontGantry asks for the wave before its rush.

A hit picks the wave's kind, artillery or heavy (KindArtilleryWeight /
KindHeavyWeight); a heavy pick once late is the superheavy wave on
SuperShareLate (1: every late heavy pick). Owner 2026-12-07 (later): a heavy
wave is a random WaveMin..WaveMax (3-5) of the side's heavy, and once late the
6-10 superheavy wave. Cortex: each earned roll first rolls BehemothChance for
one Behemoth (corjugg) instead of the artillery or heavy group. The asking
gantry builds the wave one after another, skipping the gantry's usual rotation
(TechHeavyChoice / FrontGantry resume where they were). The units are held by
one native gather task (CMilitaryManager::EnqueueGather) RallyOffset elmos from
the gantry towards the nearest enemy start, and launch as one ATTACK squad when
the last is out (power reached) or at the deadline (GatherSecondsPerUnit per
unit from the hit). Losses lower the power needed, so survivors never wait for
a dead unit.

Late: game time >= LateMinutes<Role> AND Economy::GetMinMetalIncomeLast10s()
>= LateIncome<Role> (the income held at or above it for 10 s in a row);
latched once reached.

Log tag [HeavyWave]: count, roll (hit/miss), build k/n, held k/n, launch,
abort. One wave per AI at a time; no periodic job, no world scan.

Owner 2026-11-24: with Global::HeavyWave::BattleSquad and the behaviour.json
"squad_formations" template t3_heavy, the same rolls, sizes, late rule and
deadline hold the wave as a native battle squad at the rally instead of the
gather task (systems/combat/battle_squads.as). Update (every 30 frames) launches
it once every expected unit is out, or at the deadline, and it then walks down
the lane under the battle group's orders, merges and break-up.

******************************************************************************/
namespace HeavyWave {
    int gantryUnits = 0;      // owner 2026-12-07: units out of our gantries that are not wave members
    int sinceRoll = 0;        // gantry units past the first InitialUnits since the last earned roll
    int pendingRolls = 0;     // rolls earned and not yet taken (a wave was active, or no gantry asked yet)
    int rolls = 0;
    int waves = 0;
    bool late = false;

    bool active = false;
    int gantryId = -1;
    string unitName;          // the wave's plan for the log ("1 x armbanth + 2 x armvang")
    string kind = "heavy";    // owner 2026-11-29: heavy, artillery or superheavy (settings/shared/heavy_wave.as)
    array<string> plan;       // what the gantry builds, in order (frontliners first)
    array<int> need;          // def ids still to be admitted (one entry per unit)
    int size = 0;             // units this wave builds
    int ordered = 0;          // recruits placed (cancelled ones are placed again)
    int expected = 0;         // units the hold waits for (size less losses)
    int admitted = 0;
    int started = -1;
    int deadline = -1;
    float unitPower = 0.0f;
    AIFloat3 rally;
    IUnitTask@ gather;
    int squad = -1;           // owner 2026-11-24: the native battle squad holding this wave (-1: the gather task)
    array<IUnitTask@> recruits;
    array<int> members;
    array<bool> departed;

    bool Enabled() {
        return Global::HeavyWave::Enabled
            && (Global::AISettings::Role == AiRole::TECH || Global::AISettings::Role == AiRole::FRONT);
    }
    bool IsTech() { return Global::AISettings::Role == AiRole::TECH; }
    string Tag() { return "[HeavyWave][" + (IsTech() ? "TECH" : "FRONT") + "] "; }

    string HeavyName(const string &in side) {
        if (side == "cortex") return "corkorg";            // Juggernaut
        if (side == "legion") return "legeheatraymech";    // Sol Invictus
        return "armbanth";                                 // Titan
    }
    // Owner 2026-11-29: the side's T3 artillery, and its second heavy that a superheavy wave
    // alternates with ("" = none: the wave is all HeavyName).
    string GunName(const string &in side) {
        if (side == "cortex") return "corcat";             // Catapult
        if (side == "legion") return "legelrpcmech";       // Astraeus
        return "armvang";                                  // Vanguard
    }
    string SecondHeavyName(const string &in side) {
        if (side == "cortex" || side == "legion") return "";
        return "armthor";                                  // Thor
    }
    string Template(const string &in k) {
        if (k == "artillery") return "t3_artillery";
        if (k == "superheavy" || k == "behemoth") return "t3_superheavy";   // its screen lists corjugg
        return "t3_heavy";
    }

    void UpdateLate() {
        if (late) return;
        const int minutes = IsTech() ? Global::HeavyWave::LateMinutesTech : Global::HeavyWave::LateMinutesFront;
        const float income = IsTech() ? Global::HeavyWave::LateIncomeTech : Global::HeavyWave::LateIncomeFront;
        if (ai.frame < minutes * MINUTE) return;
        const float min10 = Economy::GetMinMetalIncomeLast10s();
        if (min10 < income) return;
        late = true;
        GenericHelpers::LogUtil(Tag() + "late: heavy waves of " + Global::HeavyWave::SuperMin + "-" + Global::HeavyWave::SuperMax + " (t=" + (ai.frame / SECOND)
            + " s, 10 s min metal income " + min10 + " >= " + income + ")", 1);
    }

    float RequiredPower() {
        return unitPower * float(expected) * 0.99999f;
    }
    void RefreshPower() {
        if (gather !is null && !gather.IsDead()) aiMilitaryMgr.SetGatherPower(gather, RequiredPower());
    }
    int Alive() {
        int n = 0;
        for (uint i = 0; i < departed.length(); ++i) if (!departed[i]) ++n;
        return n;
    }

    // Owner 2026-12-12 (King's Assault Behemoth 16646): a member waiting at the rally stands still on purpose;
    // T3Unstick must not call it stuck (it asked the allies to clear around it twice). O(members).
    bool Holds(CCircuitUnit@ unit) {
        if (!active || unit is null) return false;
        const int member = members.find(unit.id);
        return member >= 0 && !departed[member];
    }

    bool SquadMode(const string &in k) { return Global::HeavyWave::BattleSquad && BattleSquads::Has(Template(k)); }

    // Owner 2026-11-24: the battle squad leaves the rally; true when it did.
    bool LaunchSquad(const string &in why) {
        if (squad < 0) return false;
        const int alive = aiMilitaryMgr.BattleSquadSize(squad);
        if (alive <= 0) {
            if (alive == 0) aiMilitaryMgr.BattleSquadRelease(squad);
            squad = -1;
            return false;
        }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        BattleSquads::Track(squad, rally);
        GenericHelpers::LogUtil(Tag() + "wave " + waves + " LAUNCH as battle squad " + squad + " (" + kind + "): " + alive + " unit(s), plan " + unitName
            + " (built " + admitted + "/" + size + ") after " + ((ai.frame - started) / SECOND) + " s (" + why + ")", 1);
        squad = -1;
        return true;
    }

    // AiUpdate: launches a held battle squad wave. O(1).
    void Update() {
        if (!active || squad < 0) return;
        // owner 2026-11-29: complete = every T3 unit out and its radar, jammer and flak in (or their wait over)
        if (Alive() > 0 && ((Alive() >= expected && SquadUtility::Ready(squad)) || ai.frame >= deadline)) {
            if (LaunchSquad(ai.frame >= deadline ? "deadline" : "complete, " + aiMilitaryMgr.BattleSquadSize(squad) + " in the squad, "
                + SquadUtility::Waiting(squad) + " still coming")) Close("launched");
        } else if (admitted == 0 && ai.frame >= deadline) {
            Close("deadline with no unit out");
        } else if (admitted > 0 && Alive() == 0 && expected == 0) {
            Close("every held unit lost");
        }
    }

    void Close(const string &in why) {
        if (!active) return;
        if (squad >= 0 && !LaunchSquad(why)) squad = -1;   // survivors leave as a squad
        GenericHelpers::LogUtil(Tag() + "wave " + waves + " closed (" + why + "): built " + admitted + "/" + size
            + " alive " + Alive() + "; " + RollState(), 1);
        if (gather !is null && !gather.IsDead()) aiMilitaryMgr.SetGatherPower(gather, 0.0f);   // release survivors
        active = false;
        @gather = null;
        recruits.resize(0); members.resize(0); departed.resize(0);
        gantryId = -1; plan.resize(0); need.resize(0); size = 0; ordered = 0; expected = 0; admitted = 0;
    }

    AIFloat3 RallyFor(CCircuitUnit@ g) {
        const AIFloat3 from = g.GetPos(ai.frame);
        array<AIFloat3> enemies = Lanes::EnemyStarts();
        float best = -1.0f;
        AIFloat3 goal = from;
        for (uint i = 0; i < enemies.length(); ++i) {
            const float d = from.SqDistance2D(enemies[i]);
            if (best < 0.0f || d < best) { best = d; goal = enemies[i]; }
        }
        if (best <= 0.0f) return from;
        const float len = sqrt(best);
        const float step = AiMin(Global::HeavyWave::RallyOffset, len * 0.5f);
        return AIFloat3(from.x + (goal.x - from.x) / len * step, from.y, from.z + (goal.z - from.z) / len * step);
    }

    // Gantry units before the roll counting starts: TECH InitialUnits (first roll at 13); owner 2026-12-19: a FRONT's
    // first roll comes with its FirstRollUnitFront-th unit (4), so its free units are that less one roll's worth.
    int OpeningUnits() {
        const int first = Global::HeavyWave::FirstRollUnitFront;
        if (IsTech() || first <= 0) return Global::HeavyWave::InitialUnits;
        return AiMax(0, first - AiMax(1, Global::HeavyWave::UnitsPerRoll));
    }

    string RollState() {
        return "gantry units " + gantryUnits + " (first " + OpeningUnits() + " free), "
            + sinceRoll + "/" + AiMax(1, Global::HeavyWave::UnitsPerRoll) + " to the next roll, " + pendingRolls + " roll(s) waiting";
    }

    // owner 2026-12-07: one more unit out of our gantries (not a wave member). After the first
    // InitialUnits, every UnitsPerRoll units earn one roll; at most MaxPendingRolls wait. O(1).
    void CountGantryUnit(CCircuitUnit@ unit) {
        ++gantryUnits;
        const int opening = OpeningUnits();
        if (gantryUnits <= opening) {
            if (gantryUnits == opening)
                GenericHelpers::LogUtil(Tag() + "gantry unit " + gantryUnits + " (" + unit.circuitDef.GetName() + ") out at t="
                    + (ai.frame / SECOND) + " s: opening done, a roll every " + AiMax(1, Global::HeavyWave::UnitsPerRoll) + " gantry units", 1);
            return;
        }
        if (++sinceRoll < AiMax(1, Global::HeavyWave::UnitsPerRoll)) return;
        sinceRoll = 0;
        pendingRolls = AiMin(AiMax(1, Global::HeavyWave::MaxPendingRolls), pendingRolls + 1);
        GenericHelpers::LogUtil(Tag() + "gantry unit " + gantryUnits + " (" + unit.circuitDef.GetName() + ") earned a roll at t="
            + (ai.frame / SECOND) + " s" + (active ? " (waits for wave " + waves + " to close)" : "") + "; " + RollState(), 1);
    }

    void Roll(CCircuitUnit@ g, const string &in side) {
        ++rolls;
        const int nLo = AiMax(1, Global::HeavyWave::WaveMin);
        const int n = nLo + int(AiRandom(0, AiMax(nLo, Global::HeavyWave::WaveMax) - nLo));   // owner 2026-12-07: 3-5
        // Owner 2026-12-07: "specifically for Cortex, add a roll after every 3 units produced ... to produce a
        // Behemoth instead of the normal artillery and heavy squads". A hit is one Behemoth as its own battle squad.
        CCircuitDef@ behemoth = side == "cortex" ? Buildable(g, Global::HeavyWave::BehemothName) : null;
        if (behemoth !is null && Global::HeavyWave::BehemothChance > 0.0f) {
            const float bc = AiMin(1.0f, Global::HeavyWave::BehemothChance);
            bool bhit = bc >= 1.0f;
            if (!bhit) {
                const array<float> bw = {1.0f - bc, bc};
                bhit = AiDice(bw) == 1;   // -1 counts as a miss (KI-628)
            }
            GenericHelpers::LogUtil(Tag() + "roll " + rolls + " Behemoth " + (bhit ? "HIT" : "miss") + " (" + int(bc * 100.0f)
                + "%) at gantry " + g.circuitDef.GetName() + " " + g.id + " t=" + (ai.frame / SECOND) + " s"
                + (bhit ? "" : "; the group roll follows"), 1);
            if (bhit) {
                kind = "behemoth";
                plan.resize(0);
                plan.insertLast(behemoth.GetName());
                unitName = "1 x " + behemoth.GetName();
                Begin(g);
                return;
            }
        }
        const float chance = Global::HeavyWave::RollChance;
        bool hit = chance >= 1.0f;
        if (!hit && chance > 0.0f) {
            const array<float> weights = {1.0f - chance, chance};
            hit = AiDice(weights) == 1;   // AiDice's rare -1 counts as a miss (KI-628)
        }
        GenericHelpers::LogUtil(Tag() + "roll " + rolls + (hit ? " HIT" : " miss") + " (" + int(chance * 100.0f) + "%, "
            + (late ? "late " : "") + "heavy size " + n + ") at gantry " + g.circuitDef.GetName() + " " + g.id
            + " t=" + (ai.frame / SECOND) + " s; " + RollState(), 1);
        if (!hit) return;
        // Owner 2026-12-07: the wave is artillery or heavy (KindArtilleryWeight : KindHeavyWeight); a heavy
        // pick is the superheavy wave on SuperShareLate once late (owner 2026-11-29: 6-10 heavies)
        CCircuitDef@ heavy = Buildable(g, HeavyName(side));
        CCircuitDef@ gun = Buildable(g, GunName(side));
        CCircuitDef@ second = StrategicSites::Moated() ? null : Buildable(g, SecondHeavyName(side));   // a Thor cannot cross a moat
        const bool superOk = heavy !is null && (late || !Global::HeavyWave::SuperOnlyLate);
        array<string> kinds;
        array<float> weights;
        if (heavy !is null && Global::HeavyWave::KindHeavyWeight > 0.0f) { kinds.insertLast("heavy"); weights.insertLast(Global::HeavyWave::KindHeavyWeight); }
        if (heavy !is null && gun !is null && Global::HeavyWave::KindArtilleryWeight > 0.0f) { kinds.insertLast("artillery"); weights.insertLast(Global::HeavyWave::KindArtilleryWeight); }
        if (kinds.length() == 0) {
            GenericHelpers::LogUtil(Tag() + "roll hit but " + g.circuitDef.GetName() + " cannot build '" + HeavyName(side) + "'", 1);
            return;
        }
        const int pick = kinds.length() == 1 ? 0 : AiDice(weights);
        kind = kinds[AiMax(0, AiMin(int(kinds.length()) - 1, pick))];   // AiDice's rare -1 picks the first kind (KI-628)
        if (kind == "heavy" && superOk) {   // owner 2026-12-07: "at later times this changes to a 6-10 roll"
            const float share = AiMax(0.0f, AiMin(1.0f, Global::HeavyWave::SuperShareLate));
            bool up = share >= 1.0f;
            if (!up && share > 0.0f) {
                const array<float> sw = {1.0f - share, share};
                up = AiDice(sw) == 1;   // -1 keeps the heavy wave (KI-628)
            }
            if (up) kind = "superheavy";
        }
        plan.resize(0);
        if (kind == "artillery") {
            const int front = AiMax(1, late ? Global::HeavyWave::ArtilleryFrontLate : Global::HeavyWave::ArtilleryFront);
            const int guns = AiMax(1, late ? Global::HeavyWave::ArtilleryGunsLate : Global::HeavyWave::ArtilleryGuns);
            for (int i = 0; i < front; ++i) plan.insertLast(heavy.GetName());
            for (int i = 0; i < guns; ++i) plan.insertLast(gun.GetName());
            unitName = front + " x " + heavy.GetName() + " + " + guns + " x " + gun.GetName();
        } else if (kind == "superheavy") {
            // owner 2026-11-29: a 6-10 heavy wave (Armada: Titan, Thor, Titan ...)
            const int lo = AiMax(1, Global::HeavyWave::SuperMin);
            const int hi = AiMax(lo, Global::HeavyWave::SuperMax);
            const int m = lo + int(AiRandom(0, hi - lo));
            int seconds = 0;
            for (int i = 0; i < m; ++i) {
                const bool alt = second !is null && i % 2 == 1;
                plan.insertLast(alt ? second.GetName() : heavy.GetName());
                if (alt) ++seconds;
            }
            unitName = (m - seconds) + " x " + heavy.GetName() + (seconds > 0 ? " + " + seconds + " x " + second.GetName() : "");
        } else {
            for (int i = 0; i < n; ++i) plan.insertLast(heavy.GetName());
            unitName = n + " x " + heavy.GetName();
        }
        Begin(g);
    }

    // The rolled plan becomes the held wave at gantry g (its battle squad, rally and utility request).
    void Begin(CCircuitUnit@ g) {
        const int count = int(plan.length());
        need.resize(0);
        float power = 0.0f;
        for (uint i = 0; i < plan.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(plan[i]);
            need.insertLast(d.id);
            power += d.power;
        }
        ++waves;
        active = true;
        gantryId = g.id; unitPower = power / float(count);
        size = count; ordered = 0; expected = count; admitted = 0;
        started = ai.frame;
        deadline = started + count * AiMax(1, Global::HeavyWave::GatherSecondsPerUnit) * SECOND;
        if (kind == "behemoth") deadline = AiMax(deadline, started + Global::HeavyWave::BehemothGatherSeconds * SECOND);
        rally = RallyFor(g);
        @gather = null;
        squad = SquadMode(kind) ? aiMilitaryMgr.BattleSquadCreate(Template(kind), kind + " wave " + waves, rally) : -1;
        recruits.resize(0); members.resize(0); departed.resize(0);
        GenericHelpers::LogUtil(Tag() + "wave " + waves + " hold (" + kind + "): " + unitName + " back to back at gantry "
            + g.id + ", rally (" + int(rally.x) + "," + int(rally.z) + "), deadline " + (deadline / SECOND) + " s"
            + (squad >= 0 ? ", battle squad " + squad + " (" + Template(kind) + ")" : ""), 1);
        // owner 2026-11-29: its radar, jammer and flak from a T2 lab (the bot lab first: the heavies are mechs)
        if (squad >= 0) SquadUtility::Request(squad, rally, false, "[HeavyWave] " + kind + " wave " + waves);
    }

    // `name` when this gantry can build it and it is available now; null otherwise (and for "").
    CCircuitDef@ Buildable(CCircuitUnit@ g, const string &in name) {
        if (name.length() == 0) return null;
        CCircuitDef@ d = ai.GetCircuitDef(name);
        if (d is null || !g.circuitDef.CanBuild(d) || d.power <= 0.0f || !d.IsAvailable(ai.frame)) return null;
        return d;
    }

    // Called by the TECH and FRONT gantry policies before their rotation; null = rotate as usual
    IUnitTask@ Produce(CCircuitUnit@ g, const string &in side) {
        if (!Enabled() || g is null || g.circuitDef is null) return null;
        if (!UnitHelpers::IsGantryLab(g.circuitDef.GetName()) || g.GetBuildProgress() < 1.0f) return null;
        UpdateLate();
        if (active && gather is null && admitted == 0 && ai.frame >= deadline) Close("deadline with no unit out");
        if (!active && pendingRolls > 0) { --pendingRolls; Roll(g, side); }   // owner 2026-12-07: earned by gantry units, no timer
        if (!active || g.id != gantryId || ordered >= size) return null;
        array<string> one = {plan[ordered]};
        IUnitTask@ task = Factory::EnqueueGantryBatchFrom(g, one, 1, Task::Priority::HIGH);
        if (task is null) {
            // capped or unavailable: the wave is what was already placed
            GenericHelpers::LogUtil(Tag() + "wave " + waves + ": '" + plan[ordered] + "' unavailable, wave cut to " + ordered, 1);
            size = ordered; expected = AiMin(expected, ordered);
            if (ordered == 0) Close("no unit buildable");
            else RefreshPower();
            return null;
        }
        recruits.insertLast(task);
        ++ordered;
        GenericHelpers::LogUtil(Tag() + "wave " + waves + " build " + ordered + "/" + size + " " + plan[ordered - 1]
            + " at gantry " + g.id, 1);
        return task;
    }

    bool Admit(CCircuitUnit@ unit) {
        if (!active || unit is null || unit.circuitDef is null) return false;
        const int member = members.find(unit.id);
        if (member >= 0) return !departed[member];
        const int k = need.find(int(unit.circuitDef.id));
        if (admitted >= size || k < 0
            || unit.GetProducerId() != gantryId || unit.GetProductionFrame() < started) return false;
        need.removeAt(uint(k));
        members.insertLast(unit.id); departed.insertLast(false); ++admitted;
        if (squad >= 0) aiMilitaryMgr.BattleSquadAdd(squad, unit);
        GenericHelpers::LogUtil(Tag() + "wave " + waves + " held " + admitted + "/" + size + " " + unit.circuitDef.GetName()
            + " " + unit.id + " (alive " + Alive() + ")", 1);
        return true;
    }

    // Military UnitAdded: admits wave members, counts every other unit out of our gantries
    // (owner 2026-12-07: the rolls). True = a held wave member. O(members).
    bool UnitAdded(CCircuitUnit@ unit) {
        if (!Enabled() || unit is null || unit.circuitDef is null) return false;
        if (Admit(unit)) return true;
        if (members.find(unit.id) >= 0) return false;   // a departed member asking again
        const int producer = unit.GetProducerId();
        if (producer < 0) return false;
        CCircuitUnit@ p = ai.GetTeamUnit(producer);
        if (p is null || p.circuitDef is null || !UnitHelpers::IsGantryLab(p.circuitDef.GetName())) return false;
        CountGantryUnit(unit);
        return false;
    }

    IUnitTask@ MilitaryTask(CCircuitUnit@ unit) {
        if (!active || unit is null) return null;
        const int member = members.find(unit.id);
        if (member < 0 || departed[member]) return null;
        if (squad >= 0) return aiMilitaryMgr.BattleSquadTask(unit);   // the battle squad holds it at the rally
        if (gather !is null && gather.IsDead()) { Close("gather task gone"); return null; }
        if (gather is null) {
            const int until = AiMax(deadline, ai.frame + SECOND);
            @gather = aiMilitaryMgr.EnqueueGather(TaskF::Defend(Task::FightType::ATTACK, RequiredPower()), rally, until);
            if (gather is null) { Close("gather refused"); return null; }
        }
        return gather;
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (!active || unit is null) return;
        const int member = members.find(unit.id);
        if (member < 0 || departed[member]) return;
        departed[member] = true;
        expected = AiMax(0, expected - 1);
        GenericHelpers::LogUtil(Tag() + "wave " + waves + " lost held " + unit.circuitDef.GetName() + " " + unit.id
            + " (alive " + Alive() + ", waiting for " + expected + ")", 1);
        RefreshPower();
    }

    void RecruitRemoved(IUnitTask@ task, bool done) {
        if (!active || task is null) return;
        for (uint i = 0; i < recruits.length(); ++i) {
            if (recruits[i] !is task) continue;
            recruits.removeAt(i);
            if (!done) ordered = AiMax(0, ordered - 1);   // the gantry places it again on its next ask
            return;
        }
    }

    void FactoryRemoved(CCircuitUnit@ unit) {
        if (!active || unit is null || unit.id != gantryId) return;
        // finished members still idle join the released squad (as FrontOpener)
        if (gather !is null && !gather.IsDead()) {
            for (uint i = 0; i < members.length(); ++i) {
                if (departed[i]) continue;
                CCircuitUnit@ m = ai.GetTeamUnit(members[i]);
                if (m !is null && m.task !is null && m.task.GetType() == Task::Type::IDLE)
                    aiMilitaryMgr.TransferUnit(m, gather);
            }
        }
        Close("gantry lost, survivors released");
    }

    void TaskRemoved(IUnitTask@ task, bool done) {
        if (!active || task is null || gather !is task) return;
        @gather = null;
        // A gather also ends when its last unit is taken off it (retreat, a damaged unit's
        // repair) with no native launch: keep the hold; the next member asking for a task
        // opens a new gather (g1 2026-11-16 logged that as a 1/3 launch).
        if (admitted < size && ai.frame < deadline) {
            GenericHelpers::LogUtil(Tag() + "wave " + waves + " hold emptied before launch (units pulled away), still holding "
                + admitted + "/" + size + " alive " + Alive(), 1);
            return;
        }
        GenericHelpers::LogUtil(Tag() + "wave " + waves + (Alive() > 0 ? " LAUNCH: " : " gone before launch: ")
            + Alive() + " of " + unitName + " (built "
            + admitted + "/" + size + ") after " + ((ai.frame - started) / SECOND) + " s"
            + (ai.frame >= deadline ? " at the deadline" : ""), 1);
        Close("launched");
    }

    void Load() {
        squad = -1;   // a native squad outlives a script reload
        Close("reload");
    }
}  // namespace HeavyWave
