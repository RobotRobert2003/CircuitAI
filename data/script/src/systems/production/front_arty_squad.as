// Owner (2026-10-20): FRONT T2 artillery squad. On the T2 vehicle plant's roll (FrontTankMass), a
// VehicleT2ArtySquadChance hit (instead of the Bull/Tiger/Prometheus wave) queues one faction squad:
//   Armada: 1 Starlight (lead), 2 Bulls, 3 Mausers, 1 Ambassador, 1 Umbra, 1 Prophet, 1 Shredder
//   Cortex: 2 Quakers (lead), 3 Banishers, 1 Negotiator, 1 Obscurer, 1 Omen, 1 Fury
//   Legion: 3 Cleavers (lead), 2 Prometheus, 2 Medusas, 1 Boreas, 1 Cicero, 1 Pheme, 1 Charon (owner, 2026-10-20)
// A faction's bots, if any are listed, come from a finished T2 bot lab of ours; without one the
// roll becomes a normal tank wave. Every member is enumerated as it comes out and held at the plant
// until the squad is complete (or ArtySquadGatherSeconds pass). Then the lead unit (the first living
// member of the lead type, else the longest-ranged member) walks toward the nearest known enemy and
// stops once that enemy is inside ArtySquadRangeFraction of its range, never closing further; it also
// waits for members straggling past ArtySquadCohesion. Everyone else follows ArtySquadFollowBehind
// behind it. All members are on hold position and fire at will, so they shoot what comes into range
// without chasing. Only units made by the squad's own plant (or its bot lab) are claimed; a member pulled
// onto another task (not retreat or player) is put back on the squad's route, and only members on the
// squad's routes count for cohesion. The lead waits at most ArtySquadStragglerSeconds, then advances anyway.
// Escorts (jammer, radar, AA) never lead. Hooks as FrontWaveEscort; log [FRONT][ArtySquad].
// Owner (2026-10-31): T2 bot lab squads, all from one finished T2 bot lab (BotRoll, called from that lab's
// MakeTask). While a lab stands, every T2BotSquadIntervalSeconds, T2BotSquadChance for one squad, the heavy
// or the artillery one (T2BotSquadArtyShare), each with a radar bot, two jammer bots and a flak bot:
//   Armada heavy: 2 Fatboy, 3 Welder, 2 Gunslinger        Armada arty: 2 Fatboy, 4 Sharpshooter, 1 Welder
//   Cortex heavy: 5 Mammoth                              Cortex arty: 10 Sheldon, 3 Sumo
//   Legion heavy: 3 Incinerator                          Legion arty: 5 Arquebus, 5 Thanatos, 3 Hoplite, 1 Incinerator
//   support: Armada Compass/2 Smuggler/Archangel, Cortex Augur/2 Deceiver/Manticore, Legion Euclid/2 Tiresias/Aquilon
// Owner (2026-11-01): Armada light artillery bot squad, T2BotSquadLightShare of Armada's artillery rolls:
//   3 Gunslinger, 5 Recluse, with a Compass, 2 Smugglers and 2 Archangels
// Owner (2026-11-12): T2BotSquadSuperShare of Armada/Legion heavy rolls are superheavy: Armada 5-6 Fatboys,
//   Legion 5 Incinerators, same support. Cortex has none.
// They move and fight as the vehicle squad, except the lead is the longest-ranged member (ties: the slowest),
// and the squad keeps the slowest member's pace through the cohesion wait. Log [FRONT][ArtySquad] ... bot squad.
// Owner (2026-11-24): with ArtySquadBattleSquads and a behaviour.json "squad_formations" template (t2_artillery
// for the artillery squads, t2_heavy for the heavy and superheavy bot squads) every squad is a native battle
// squad instead (control/group/BattleSquads.h, systems/combat/battle_squads.as): it gathers at a rally
// ArtySquadRallyOffset from its plant until complete or its gather deadline, then the native controller ranks,
// places and orders it (heavies front, radar/jammer/flak middle, artillery back at height-aware reach) and
// merges or sends it home. This file keeps the rolls, compositions, claims, gather deadline and the log; the
// lead/pace/ghost logic below runs only for script squads. Log [FRONT][ArtySquad] ... battle squad.
namespace FrontArtySquad {
    const int OPEN = 2;
    class Squad {
        int id;
        int factoryId;
        int botLabId;
        int started;
        int deadline;
        int leadDefId;          // -1: the longest-ranged member leads (bot squads)
        string label;           // "artillery squad" or "<kind> bot squad", for the log
        array<int> slots;       // def ids still to come out
        array<int> members;
        array<int> fireSent;    // frame each member last got fire at will, parallel to members
        array<int> joined;      // frame each member joined, parallel to members (survival log)
        array<AIFloat3> slotSent;   // slot last sent to the member's own route, parallel to members (x < 0: none)
        bool leadHeavy;         // no artillery left: a heavy leads and the screen route is unused
        int leader;
        bool released;
        CRouteTask@ leadRoute;
        CRouteTask@ followRoute;
        CRouteTask@ frontRoute;     // heavies and anti-spam, ArtySquadHeavyAhead in front of the lead
        AIFloat3 frontGoal;
        AIFloat3 leadGoal;
        AIFloat3 followGoal;
        int nextLog;
        int waitSince;          // frame the lead began waiting for stragglers, -1 when not waiting
        int paceSince;          // frame the lead began pacing for a member short of its place, -1 when not
        bool ghostHeld;         // held or backing out at ghost porc reach (owner, 2026-11-02), for the log
        int native;             // owner 2026-11-24: the native battle squad (-1: this script squad moves itself)
        bool keepLane;          // owner 2026-12-14: never switched off its own lane (lane porc artillery squads)
        // Owner 2026-12-18 (White Fire Remake AI 15): the squad's factory orders (parallel: def id, lab id), so a
        // halt (DefensiveGroups::ArtyHalted) can cancel the unstarted ones and re-order them when it ends.
        array<IUnitTask@> orders;
        array<int> orderDef, orderLab;
        array<int> waitDef, waitLab;   // cancelled by the halt, re-ordered at resume
        bool paused = false;
        int pausedAt = -1;
        bool defense = false;          // a Brush Guard's own artillery (asked for at porc): never paused
        // Owner 2026-12-19 (lane porc artillery): the squad sets off once needCount members of each kind in needKinds
        // (KIND_*) are out; the rest of its members are still claimed and join the launched battle squad on the way.
        // Owner 2026-12-19 (heavy battlegroup): 2 screen units, 1 radar, 1 jammer, 1 flak (needCount parallel).
        bool early = false;
        array<int> needKinds;
        array<int> needCount;
    }
    array<Squad@> squads;
    int nextSquadId = 1;
    int nextUpdate = 0;

    bool Enabled() { return Global::RoleSettings::Front::VehicleT2ArtySquadChance > 0.0f; }

    bool IsEscort(const string &in n) {
        return n == "armjam" || n == "armseer" || n == "armyork" || n == "coreter" || n == "corvrad" || n == "corsent"
            || n == "legavjam" || n == "legavrad" || n == "legvflak"
            // T2 bot lab support (owner, 2026-10-31): radar, jammer, flak bots
            || n == "armmark" || n == "armaser" || n == "armaak" || n == "corvoyr" || n == "corspec" || n == "coraak"
            || n == "legaradk" || n == "legajamk" || n == "legadvaabot";
    }

    // Owner (2026-10-31): heavies and anti-spam screen in front of the artillery
    bool IsHeavy(const string &in n) {
        return n == "armfboy" || n == "armbull" || n == "leginc" || n == "legaheattank" || n == "legstr" || n == "armmav"
            || n == "armzeus" || n == "correap" || n == "corsumo" || n == "corcan";
    }

    // Owner 2026-12-19: kinds for the early departure. Ids checked against BAR language/en/units.json 2026-12-19:
    // radar armseer Prophet, corvrad Omen, legavrad Pheme, armmark Compass, corvoyr Augur, legaradk Euclid;
    // jammer armjam Umbra, coreter Obscurer, legavjam Cicero, armaser Smuggler, corspec Deceiver, legajamk Tiresias;
    // flak armyork Shredder, corsent Fury, legvflak Charon, armaak Archangel, coraak Manticore, legadvaabot Aquilon.
    // The screen is IsHeavy (the t2_artillery "screen" rank); every other member is artillery.
    const int KIND_SCREEN = 0, KIND_RADAR = 1, KIND_JAMMER = 2, KIND_FLAK = 3, KIND_ARTY = 4;
    int KindOf(const string &in n) {
        if (IsHeavy(n)) return KIND_SCREEN;
        if (n == "armseer" || n == "corvrad" || n == "legavrad" || n == "armmark" || n == "corvoyr" || n == "legaradk") return KIND_RADAR;
        if (n == "armjam" || n == "coreter" || n == "legavjam" || n == "armaser" || n == "corspec" || n == "legajamk") return KIND_JAMMER;
        if (n == "armyork" || n == "corsent" || n == "legvflak" || n == "armaak" || n == "coraak" || n == "legadvaabot") return KIND_FLAK;
        return KIND_ARTY;
    }
    string KindName(int k) {
        if (k == KIND_SCREEN) return "screen";
        if (k == KIND_RADAR) return "radar";
        if (k == KIND_JAMMER) return "jammer";
        if (k == KIND_FLAK) return "flak";
        return "artillery";
    }

    // Owner 2026-12-19: how many of kind k an early squad waits for: earlyScreen screen units (the heavy battlegroup
    // sets off with 2 heavies), one of every other kind.
    int EarlyNeed(int k, int earlyScreen) { return k == KIND_SCREEN ? AiMax(1, earlyScreen) : 1; }

    // Owner 2026-12-19: build order of an early-departing squad: the first earlyScreen screen units, the first radar,
    // jammer and flak, the first artillery unit, then everyone else in the composition's order. O(names x kinds).
    array<uint> EarlyOrder(const array<string> &in names, int earlyScreen = 1) {
        array<uint> order;
        for (int k = KIND_SCREEN; k <= KIND_ARTY; ++k) {
            int taken = 0;
            for (uint i = 0; i < names.length() && taken < EarlyNeed(k, earlyScreen); ++i)
                if (KindOf(names[i]) == k) { order.insertLast(i); ++taken; }
        }
        for (uint i = 0; i < names.length(); ++i)
            if (order.find(i) < 0) order.insertLast(i);
        return order;
    }

    // Owner 2026-12-19: the kinds the squad's queued members hold, in KIND order, and how many of each its early
    // departure waits for (at most as many as were queued).
    void SetEarly(Squad@ s, int earlyScreen = 1) {
        s.early = s.native >= 0;   // only a native battle squad takes members after its launch
        s.needKinds.resize(0); s.needCount.resize(0);
        if (!s.early) return;
        for (int k = KIND_SCREEN; k <= KIND_ARTY; ++k) {
            int queued = 0;
            for (uint i = 0; i < s.slots.length(); ++i) {
                CCircuitDef@ d = ai.GetCircuitDef(s.slots[i]);
                if (d !is null && KindOf(d.GetName()) == k) ++queued;
            }
            if (queued == 0) continue;
            s.needKinds.insertLast(k);
            s.needCount.insertLast(AiMin(queued, EarlyNeed(k, earlyScreen)));
        }
    }

    // Early departure ready: each needed kind has its count of living members, or as many as it can still get (lost
    // at the rally with no other on order). `have` lists the kinds for the log. O(kinds x (members + orders)), once a second.
    bool CoreReady(Squad@ s, string &out have) {
        have = "";
        bool ready = true;
        for (uint n = 0; n < s.needKinds.length(); ++n) {
            const int k = s.needKinds[n];
            const int need = n < s.needCount.length() ? s.needCount[n] : 1;
            int got = 0, coming = 0;
            string who = "";
            for (uint i = 0; i < s.members.length(); ++i) {
                CCircuitUnit@ m = ai.GetTeamUnit(s.members[i]);
                if (m is null || m.circuitDef is null || KindOf(m.circuitDef.GetName()) != k) continue;
                if (got < need) who += (who == "" ? "" : "+") + m.circuitDef.GetName();
                ++got;
            }
            // coming = live factory orders of this kind (or ones the halt remembers); a dropped order never comes
            // (Proving Grounds 12-19: a Cortex bot squad's Augur order vanished and the squad waited on its radar)
            for (uint i = 0; i < s.orders.length(); ++i) {
                IUnitTask@ r = s.orders[i];
                if (r is null || r.IsDead() || s.slots.find(s.orderDef[i]) < 0) continue;
                CCircuitDef@ d = ai.GetCircuitDef(s.orderDef[i]);
                if (d !is null && KindOf(d.GetName()) == k) ++coming;
            }
            for (uint i = 0; i < s.waitDef.length(); ++i) {
                CCircuitDef@ d = ai.GetCircuitDef(s.waitDef[i]);
                if (d !is null && KindOf(d.GetName()) == k) ++coming;
            }
            if (got < need && coming > 0) ready = false;
            if (got < need) who += (who == "" ? "" : " ") + (coming > 0 ? "waiting" : "none left");
            have += (have == "" ? "" : ", ") + KindName(k) + (need > 1 ? " x" + need : "") + " " + who;
        }
        return ready;
    }
    // A launched early squad whose remaining members are still on order: it keeps claiming them.
    bool Reinforcing(Squad@ s) { return s.released && s.early && s.slots.length() > 0; }

    string EarlyNote(Squad@ s) {
        if (!s.early) return "";
        string k = "";
        for (uint i = 0; i < s.needKinds.length(); ++i)
            k += (k == "" ? "" : ", ") + (i < s.needCount.length() ? s.needCount[i] : 1) + " " + KindName(s.needKinds[i]);
        return "; departs once " + k + " are out, the rest join on the way";
    }

    // Owner 2026-12-19: the order to re-queue defs (the halt's remembered orders) in: for an early squad not yet
    // departed, the defs its departure core still lacks first (EarlyOrder's kind order), then the rest as given.
    // Anything else: as given. O(defs x (kinds + members)), once per resume.
    array<uint> CoreFirst(Squad@ s, const array<int> &in defs) {
        array<uint> order;
        if (s.early && !s.released) {
            for (uint n = 0; n < s.needKinds.length(); ++n) {
                const int k = s.needKinds[n];
                int missing = n < s.needCount.length() ? s.needCount[n] : 1;
                for (uint i = 0; i < s.members.length(); ++i) {
                    CCircuitUnit@ m = ai.GetTeamUnit(s.members[i]);
                    if (m !is null && m.circuitDef !is null && KindOf(m.circuitDef.GetName()) == k) --missing;
                }
                for (uint i = 0; i < defs.length() && missing > 0; ++i) {
                    CCircuitDef@ d = ai.GetCircuitDef(defs[i]);
                    if (d is null || KindOf(d.GetName()) != k || order.find(i) >= 0) continue;
                    order.insertLast(i); --missing;
                }
            }
        }
        for (uint i = 0; i < defs.length(); ++i)
            if (order.find(i) < 0) order.insertLast(i);
        return order;
    }

    string ClassOf(const string &in n) {
        if (IsEscort(n)) return "support";
        return IsHeavy(n) ? "heavy" : "arty";
    }

    bool BotEnabled() { return Global::RoleSettings::Front::T2BotSquadChance > 0.0f; }

    // Owner (2026-11-24): hand the squad to a native battle squad of `tmpl`, held at a rally off the plant.
    void StartNative(Squad@ s, CCircuitUnit@ plant, const string &in tmpl) {
        s.native = -1;
        if (!Global::RoleSettings::Front::ArtySquadBattleSquads || !BattleSquads::Has(tmpl)) return;
        const AIFloat3 rally = BattleSquads::RallyFrom(plant.GetPos(ai.frame), Global::RoleSettings::Front::ArtySquadRallyOffset);
        s.native = aiMilitaryMgr.BattleSquadCreate(tmpl, s.label + " " + s.id, rally);
        if (s.native >= 0) GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + " is battle squad " + s.native + " (" + tmpl
            + "), rally (" + int(rally.x) + ", " + int(rally.z) + ")", 1);
        // owner 2026-12-18: once launched, a T2 squad is topped up with flak as enemy air hits its lane (lane_air.as)
        if (s.native >= 0) LaneAir::Register(s.native, SquadUtility::IsVehicleLab(plant.circuitDef.GetName()), "[FRONT][ArtySquad] " + s.label + " " + s.id);
    }

    string OrderName(int order) {
        if (order == 1) return "advance";
        if (order == 2) return "attack";
        if (order == 3) return "hold";
        if (order == 4) return "withdraw";
        return "none";
    }

    // Update for a battle squad: launch at the gather deadline, drop the record once the native squad is gone.
    void NativeStep(uint index, Squad@ s) {
        if (!s.released) {
            if (s.paused) return;
            // owner 2026-12-19: an early squad sets off once its first screen, radar, jammer, flak and artillery are out
            string core = "";
            const bool early = s.early && s.slots.length() > 0 && CoreReady(s, core);
            if (!early && s.slots.length() > 0 && ai.frame < s.deadline) return;   // still gathering at the rally
            s.released = true;
            string rest = "";
            if (s.slots.length() > 0)
                rest = s.early ? "; " + s.slots.length() + " more join on the way" + (early ? "" : " (gather deadline)")
                               : " (" + s.slots.length() + " never came, gather deadline)";
            GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + (early ? " departs early" : " departs") + " as battle squad "
                + s.native + " with " + s.members.length() + " member(s) (" + Census(s) + ")"
                + (early ? " [" + core + "]" : "") + rest, 1);
            if (!s.early) s.slots.resize(0);
            aiMilitaryMgr.BattleSquadLaunch(s.native);
            BattleSquads::Track(s.native, s.leadGoal);
            if (s.keepLane) BattleSquads::KeepLane(s.native);   // owner 2026-12-14: lane porc artillery stays in its lane
        }
        if (aiMilitaryMgr.BattleSquadSize(s.native) < 0) {
            // owner 2026-12-19: the members still on order for an early squad have no squad to join: cancel the unstarted ones
            string cancelled = "";
            if (Reinforcing(s)) {
                for (uint k = 0; k < s.orders.length(); ++k) {
                    IUnitTask@ r = s.orders[k];
                    if (r is null || r.IsDead() || !DefensiveGroups::Unstarted(r) || s.slots.find(s.orderDef[k]) < 0) continue;
                    r.Abort();
                    CCircuitDef@ d = ai.GetCircuitDef(s.orderDef[k]);
                    cancelled += (cancelled == "" ? "" : ", ") + (d is null ? "" + s.orderDef[k] : d.GetName());
                }
            }
            GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": battle squad " + s.native
                + " ended (merged, home or destroyed); " + s.members.length() + " member(s) left (" + Census(s) + ")"
                + (cancelled == "" ? "" : "; cancelled the unstarted reinforcements " + cancelled), 1);
            squads.removeAt(index);
            return;
        }
        if (ai.frame >= s.nextLog) {
            s.nextLog = ai.frame + 20 * SECOND;
            GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": battle squad " + s.native + " "
                + OrderName(aiMilitaryMgr.BattleSquadOrder(s.native)) + ", " + aiMilitaryMgr.BattleSquadSize(s.native)
                + " in the squad, " + s.members.length() + " of ours (" + Census(s) + ")"
                + (Reinforcing(s) ? ", " + s.slots.length() + " more to join" : ""), 1);
        }
    }

    // Owner (2026-10-31): T2 bot lab squads; arty false = the heavy squad, light (Armada) = the light artillery
    // squad. Unit ids from Beyond-All-Reason unitdefs.
    array<string> BotComposition(const string &in side, bool arty, bool light = false, bool superHeavy = false) {
        array<string> n;
        array<string> support;
        if (side == "armada") {
            support = array<string> = {"armmark", "armaser", "armaser", "armaak"};   // Compass, 2 Smuggler, Archangel
            if (superHeavy && !arty) {
                const int lo = AiMax(1, Global::RoleSettings::Front::T2BotSquadSuperFatboyMin);
                const int k = AiRandom(lo, AiMax(lo, Global::RoleSettings::Front::T2BotSquadSuperFatboyMax));
                for (int i = 0; i < k; ++i) n.insertLast("armfboy");                   // Fatboy
            } else if (arty && light) {
                support.insertLast("armaak");                                         // a second Archangel
                for (int i = 0; i < 3; ++i) n.insertLast("armmav");                   // Gunslinger
                for (int i = 0; i < 5; ++i) n.insertLast("armsptk");                  // Recluse
            } else if (arty) n = array<string> = {"armfboy", "armfboy", "armsnipe", "armsnipe", "armsnipe", "armsnipe", "armzeus"};
            else n = array<string> = {"armfboy", "armfboy", "armzeus", "armzeus", "armzeus", "armmav", "armmav"};   // Fatboy, Welder, Gunslinger
        } else if (side == "cortex") {
            support = array<string> = {"corvoyr", "corspec", "corspec", "coraak"};   // Augur, 2 Deceiver, Manticore
            if (arty) {
                for (int i = 0; i < 10; ++i) n.insertLast("cormort");                 // Sheldon
                for (int i = 0; i < 3; ++i) n.insertLast("corcan");                   // Sumo (corcan's BAR name)
            } else {
                for (int i = 0; i < 5; ++i) n.insertLast("corsumo");                  // Mammoth
            }
        } else if (side == "legion") {
            support = array<string> = {"legaradk", "legajamk", "legajamk", "legadvaabot"};   // Euclid, 2 Tiresias, Aquilon
            if (arty) {
                for (int i = 0; i < 5; ++i) n.insertLast("legsrail");                 // Arquebus
                for (int i = 0; i < 5; ++i) n.insertLast("leghrk");                   // Thanatos
                for (int i = 0; i < 3; ++i) n.insertLast("legstr");                   // Hoplite
                n.insertLast("leginc");                                               // Incinerator
            } else if (superHeavy) {
                for (int i = 0; i < AiMax(1, Global::RoleSettings::Front::T2BotSquadSuperIncinerators); ++i)
                    n.insertLast("leginc");                                           // Incinerator
            } else {
                for (int i = 0; i < 3; ++i) n.insertLast("leginc");                   // Incinerator
            }
        } else return n;
        // support first, so it is out before the main units and the squad leaves together
        array<string> all = support;
        for (uint i = 0; i < n.length(); ++i) all.insertLast(n[i]);
        return all;
    }

    int nextBotRoll = -1;

    bool BotGathering() {
        for (uint i = 0; i < squads.length(); ++i)
            if (squads[i].botLabId >= 0 && squads[i].botLabId == squads[i].factoryId && (!squads[i].released || Reinforcing(squads[i]))) return true;
        return false;
    }

    // T2 bot lab MakeTask (FRONT): every T2BotSquadIntervalSeconds while a finished T2 bot lab stands,
    // T2BotSquadChance for one squad; returns the lab's first recruit, or null
    IUnitTask@ BotRoll(CCircuitUnit@ u, const string &in side) {
        if (!BotEnabled() || u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f) return null;
        const int interval = AiMax(1, Global::RoleSettings::Front::T2BotSquadIntervalSeconds) * SECOND;
        if (nextBotRoll < 0) {
            nextBotRoll = ai.frame + interval;
            GenericHelpers::LogUtil("[FRONT][ArtySquad] T2 bot lab " + u.id + " stands: first bot squad roll at " + (nextBotRoll / SECOND) + " s", 1);
            return null;
        }
        if (ai.frame < nextBotRoll || BotGathering()) return null;   // one bot squad gathers at a time
        if (DefensiveGroups::ArtyHalted()) return null;   // owner 2026-12-18: a due roll waits for the halt to end
        nextBotRoll = ai.frame + interval;
        const float chance = AiMin(1.0f, Global::RoleSettings::Front::T2BotSquadChance);
        // AiDice's rare -1 endpoint counts as a miss (KI-628)
        const array<float> hit = {AiMax(0.0f, 1.0f - chance), chance};
        if (chance < 1.0f && AiDice(hit) != 1) {
            GenericHelpers::LogUtil("[FRONT][ArtySquad] bot squad roll missed at lab " + u.id + "; next at " + (nextBotRoll / SECOND) + " s", 1);
            return null;
        }
        const float share = AiMax(0.0f, AiMin(1.0f, Global::RoleSettings::Front::T2BotSquadArtyShare));
        const array<float> kind = {1.0f - share, share};
        const bool arty = AiDice(kind) == 1;
        bool light = false;
        if (arty && side == "armada") {   // only Armada has a light artillery squad (owner, 2026-11-01)
            const float ls = AiMax(0.0f, AiMin(1.0f, Global::RoleSettings::Front::T2BotSquadLightShare));
            const array<float> lk = {1.0f - ls, ls};
            light = AiDice(lk) == 1;
        }
        // Owner (2026-11-12): a share of Armada/Legion heavy rolls are the superheavy squad
        bool superHeavy = false;
        const float ss = AiMax(0.0f, AiMin(1.0f, Global::RoleSettings::Front::T2BotSquadSuperShare));
        if (!arty && ss > 0.0f && (side == "armada" || side == "legion")) {
            const array<float> sk = {1.0f - ss, ss};
            superHeavy = AiDice(sk) == 1;
        }
        IUnitTask@ first = Queue(u, null, side, BotComposition(side, arty, light, superHeavy), -1,
            light ? "light artillery bot squad" : (arty ? "artillery bot squad" : (superHeavy ? "superheavy bot squad" : "heavy bot squad")),
            Global::RoleSettings::Front::T2BotSquadGatherSeconds);
        if (first !is null) GenericHelpers::LogUtil("[FRONT][ArtySquad] bot squad roll hit at lab " + u.id + "; next at " + (nextBotRoll / SECOND) + " s", 1);
        return first;
    }

    // Owner 2026-12-19: "have all fronts queue up a heavy battlegroup from their factory's t2 list after the artillery
    // battlegroup is complete, or immediately if it did not produce an artillery battlegroup". Once per T2 factory
    // (T2 bot lab or T2 vehicle plant of FRONT's main type, not an edge or spam lab; asked from front.as after the T2
    // constructor rules): while an artillery battlegroup that factory builds for (as its plant or as the bot lab of a
    // Legion vehicle squad) is not complete (not departed, paused by the artillery halt included, or departed on its
    // gather deadline with orders here still to come out), it waits, at most T2HeavyFollowMaxWaitSeconds; then, or at
    // once when there is none, it queues the factory's heavy battlegroup as a t2_heavy battle squad:
    //   T2 bot lab       the heavy bot squad (BotComposition, not the superheavy roll) with its radar, 2 jammers, flak
    //   T2 vehicle plant VehicleT2TankMassMin..Max Bull / Tiger / Prometheus with the jammer, radar and flak vehicle
    //                    (the T2 tank wave's units, FrontWaveEscort::EscortNames)
    // The squad then holds the factory's own rolls as any squad does (Gathering, BotGathering). One served id per
    // factory (a rebuilt lab is a new factory and gets its own). Cost: O(squads) per ask of an unserved T2 factory;
    // nothing once served. Log [FRONT][ArtySquad] heavy follow.
    array<int> heavyFollowServed;   // factory ids that queued (or could never queue) their heavy battlegroup
    array<int> heavyFollowWaitLogged;   // factory ids that logged their wait once
    array<int> heavyFollowWaitSince;    // parallel: frame that wait began

    // An artillery battlegroup building for factory id that is not complete: not departed (gathering or paused), or
    // departed on its gather deadline with orders at this factory still to come out (the 2026-12-19 test: a Legion
    // plant's leftover artillery orders took its next 4 minutes, so the heavy battlegroup left with 1 of 10).
    // left = those live orders at this factory.
    bool ArtilleryPending(int factoryId, int &out squadId, int &out left) {
        squadId = -1; left = 0;
        for (uint i = 0; i < squads.length(); ++i) {
            Squad@ s = squads[i];
            if (s.factoryId != factoryId && s.botLabId != factoryId) continue;
            if (s.label.findFirst("artillery") < 0) continue;
            int live = 0;
            for (uint k = 0; k < s.orders.length(); ++k)
                if (s.orderLab[k] == factoryId && s.orders[k] !is null && !s.orders[k].IsDead()) ++live;
            if (s.released && live == 0) continue;
            squadId = s.id; left = live;
            return true;
        }
        return false;
    }

    IUnitTask@ HeavyFollow(CCircuitUnit@ u, const string &in side) {
        if (!Global::RoleSettings::Front::T2HeavyFollowSquad || u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f) return null;
        if (heavyFollowServed.find(u.id) >= 0) return null;
        const string fname = u.circuitDef.GetName();
        const bool bot = UnitHelpers::IsT2BotLab(fname);
        if (!bot && !UnitHelpers::IsT2VehicleLab(fname)) return null;
        if (!bot && FrontTankMass::mainType == 0) return null;   // a bot FRONT's vehicle plant makes no squads (FrontTankMass::Try)
        int artyId, artyLeft;
        if (ArtilleryPending(u.id, artyId, artyLeft)) {
            const int w = heavyFollowWaitLogged.find(u.id);
            if (w < 0) {
                heavyFollowWaitLogged.insertLast(u.id);
                heavyFollowWaitSince.insertLast(ai.frame);
                GenericHelpers::LogUtil("[FRONT][ArtySquad] heavy follow: factory " + u.id + " (" + fname + ") waits for artillery squad "
                    + artyId + " to be complete (" + artyLeft + " of its orders here still to come)", 1);
                return null;
            }
            // a stuck order (never built, never dead) must not hold the heavy battlegroup for the rest of the game
            if (ai.frame - heavyFollowWaitSince[uint(w)] < AiMax(1, Global::RoleSettings::Front::T2HeavyFollowMaxWaitSeconds) * SECOND)
                return null;
            GenericHelpers::LogUtil("[FRONT][ArtySquad] heavy follow: factory " + u.id + " waited " + Global::RoleSettings::Front::T2HeavyFollowMaxWaitSeconds
                + " s for artillery squad " + artyId + " (" + artyLeft + " order(s) left); going on", 1);
        }
        // one bot squad gathers at a time (BotRoll's rule); an earlier squad still gathering at this plant goes first
        if (Gathering(u.id) || (bot && BotGathering())) return null;
        array<string> names;
        string label;
        int gather;
        if (bot) {
            names = BotComposition(side, false);
            label = "heavy bot squad";
            gather = Global::RoleSettings::Front::T2BotSquadGatherSeconds;
        } else {
            names = FrontWaveEscort::EscortNames(side);
            const string tank = FrontTankMass::MainTank(side);
            const int lo = AiMax(1, Global::RoleSettings::Front::VehicleT2TankMassMin);
            const int count = AiRandom(lo, AiMax(lo, Global::RoleSettings::Front::VehicleT2TankMassMax));
            if (tank != "") for (int i = 0; i < count; ++i) names.insertLast(tank);
            label = "heavy vehicle squad";
            gather = Global::RoleSettings::Front::VehicleT2TankMassGatherSeconds;
        }
        heavyFollowServed.insertLast(u.id);
        const bool after = heavyFollowWaitLogged.find(u.id) >= 0;
        IUnitTask@ first = names.length() == 0 ? null : Queue(u, null, side, names, -1, label, gather, "t2_heavy",
            Global::RoleSettings::Front::T2HeavyFollowEarlyDeparture, Global::RoleSettings::Front::T2HeavyFollowEarlyHeavies);
        if (first is null) {
            GenericHelpers::LogUtil("[FRONT][ArtySquad] heavy follow: nothing buildable for the " + label + " at factory " + u.id, 1);
            return null;
        }
        if (!bot) squads[squads.length() - 1].botLabId = -1;   // a vehicle squad: not a bot squad (BotGathering)
        GenericHelpers::LogUtil("[FRONT][ArtySquad] heavy follow: factory " + u.id + " (" + fname + ") queued its " + label
            + (after ? " after its artillery squad was complete" : " at once (no artillery squad)"), 1);
        return first;
    }

    // Queue a squad's members at lab u (and optional botLab); returns u's first recruit, null when nothing is buildable
    // tmpl: the native battle squad template ("" = t2_artillery for an artillery label, else t2_heavy)
    // early: the squad sets off once its departure core is out (EarlyOrder builds it first; earlyScreen screen units,
    // one of each other kind) and the rest join it on the way.
    IUnitTask@ Queue(CCircuitUnit@ u, CCircuitUnit@ botLab, const string &in side, const array<string> &in members,
                     int leadDefId, const string &in label, int gatherSeconds, const string &in tmpl = "", bool early = false,
                     int earlyScreen = 1) {
        // owner 2026-12-18: flak raised to what recent enemy air in our lane asks for (lane_air.as), from this lab
        array<string> names = members;
        LaneAir::Raise(names, LaneAir::FlakOf(side, SquadUtility::IsVehicleLab(u.circuitDef.GetName())),
            LaneAir::LaneFor(u.GetPos(ai.frame)), "[FRONT][ArtySquad] " + label, true);
        Squad@ s = Squad();
        s.id = nextSquadId++; s.factoryId = u.id; s.started = ai.frame; s.leadDefId = leadDefId; s.label = label;
        s.deadline = ai.frame + AiMax(1, gatherSeconds) * SECOND;
        s.leader = -1; s.released = false; s.nextLog = 0; s.waitSince = -1; s.paceSince = -1; s.ghostHeld = false; s.native = -1; s.keepLane = false;
        s.botLabId = botLab is null ? (leadDefId < 0 ? u.id : -1) : botLab.id;
        s.leadGoal = u.GetPos(ai.frame); s.followGoal = s.leadGoal; s.frontGoal = s.leadGoal; s.leadHeavy = false;
        string queued = "", skipped = "";
        IUnitTask@ first = null;
        const AIFloat3 pos = u.GetPos(ai.frame);
        array<uint> order;
        if (early) order = EarlyOrder(names, earlyScreen);   // owner 2026-12-19: the departure core first
        else for (uint i = 0; i < names.length(); ++i) order.insertLast(i);
        for (uint o = 0; o < order.length(); ++o) {
            const uint i = order[o];
            CCircuitDef@ def = ai.GetCircuitDef(names[i]);
            if (def is null || !u.circuitDef.CanBuild(def) || !def.IsAvailable(ai.frame)) {
                skipped += (skipped == "" ? "" : ", ") + names[i];
                continue;
            }
            IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, def, pos, 64.f));
            if (r is null) { skipped += (skipped == "" ? "" : ", ") + names[i]; continue; }
            if (first is null) @first = r;
            AddOrder(s, r, def.id, u.id);
            s.slots.insertLast(def.id);
            queued += (queued == "" ? "" : ", ") + names[i];
        }
        if (first is null) {
            GenericHelpers::LogUtil("[FRONT][ArtySquad] no " + label + " member buildable at factory " + u.id
                + (skipped == "" ? "" : " (" + skipped + ")"), 1);
            return null;
        }
        squads.insertLast(s);
        StartNative(s, u, tmpl != "" ? tmpl : (label.findFirst("artillery") >= 0 ? "t2_artillery" : "t2_heavy"));
        if (early) SetEarly(s, earlyScreen);
        GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + " (" + label + ") at factory " + u.id + " (" + side + "): queued " + queued
            + (skipped == "" ? "" : "; unavailable " + skipped) + EarlyNote(s), 1);
        return first;
    }

    // [lead, ...rest] from the vehicle plant; bots (Legion) from a T2 bot lab
    void Composition(const string &in side, array<string> &out vehicles, array<string> &out bots, string &out lead) {
        vehicles.resize(0); bots.resize(0);
        if (side == "armada") {
            lead = "armmanni";
            vehicles = array<string> = {"armmanni", "armbull", "armbull", "armmart", "armmart", "armmart", "armmerl", "armjam", "armseer", "armyork"};
        } else if (side == "cortex") {
            lead = "cormart";
            vehicles = array<string> = {"cormart", "cormart", "corban", "corban", "corban", "corvroc", "coreter", "corvrad", "corsent"};
        } else if (side == "legion") {
            lead = "legamcluster";
            vehicles = array<string> = {"legamcluster", "legamcluster", "legamcluster", "legaheattank", "legaheattank", "legmed", "legmed", "legavroc", "legavjam", "legavrad", "legvflak"};
        } else lead = "";
    }

    CCircuitUnit@ FinishedLab(const string &in name) {
        array<string>@ keys = Factory::allFactories.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = null;
            if (!Factory::allFactories.get(keys[i], @f) || f is null || f.circuitDef is null || f.GetBuildProgress() < 1.0f) continue;
            if (f.circuitDef.GetName() == name) return f;
        }
        return null;
    }

    // Owner 2026-12-14: the squad queued last keeps its own lane once launched, and is relabelled for the log.
    void KeepLaneLast(const string &in label) {
        if (squads.length() == 0) return;
        Squad@ s = squads[squads.length() - 1];
        s.keepLane = true;
        if (label != "") s.label = label;
    }

    // A paused squad (artillery halt) does not hold its plant: the plant answers the attack meanwhile.
    bool Gathering(int factoryId) {
        for (uint i = 0; i < squads.length(); ++i)
            if (squads[i].factoryId == factoryId && (!squads[i].released || Reinforcing(squads[i])) && !squads[i].paused) return true;
        return false;
    }

    void AddOrder(Squad@ s, IUnitTask@ r, int defId, int labId) {
        s.orders.insertLast(r); s.orderDef.insertLast(defId); s.orderLab.insertLast(labId);
    }

    // Owner 2026-12-18: the squad queued last is a Brush Guard's own artillery (defensive_groups.as).
    void DefenseLast() {
        if (squads.length() > 0) squads[squads.length() - 1].defense = true;
    }

    // Owner 2026-12-18 (White Fire Remake: AI 15's T2 plant kept building artillery squad and screen members while a
    // human push walked into its base): "Have the artillery battlegroup production halted and remembered when an
    // attack comes close". While DefensiveGroups::ArtyHalted, every gathering squad (not a Brush Guard's own
    // artillery) pauses: its unstarted orders are cancelled and remembered, a member already on the pad finishes,
    // the members stay at the rally and the squad does not depart; its plant is free for the defense. When the halt
    // ends, the remembered members are ordered again at their labs and the gather deadline moves on by the pause.
    // O(squads x orders), from Update.
    void HaltStep() {
        string why;
        const bool halted = DefensiveGroups::ArtyHalted(why);
        for (uint i = 0; i < squads.length(); ++i) {
            Squad@ s = squads[i];
            if ((s.released && !Reinforcing(s) && !s.paused) || s.defense) continue;   // owner 2026-12-19: reinforcements pause too
            if (halted && !s.paused) {
                s.paused = true; s.pausedAt = ai.frame;
                string cancelled = "";
                for (int k = int(s.orders.length()) - 1; k >= 0; --k) {
                    IUnitTask@ r = s.orders[uint(k)];
                    const int defId = s.orderDef[uint(k)], labId = s.orderLab[uint(k)];
                    s.orders.removeAt(uint(k)); s.orderDef.removeAt(uint(k)); s.orderLab.removeAt(uint(k));
                    if (r is null || r.IsDead() || !DefensiveGroups::Unstarted(r)) continue;
                    if (s.slots.find(defId) < 0) continue;   // already came out
                    s.waitDef.insertLast(defId); s.waitLab.insertLast(labId);
                    r.Abort();
                    CCircuitDef@ d = ai.GetCircuitDef(defId);
                    cancelled += (cancelled == "" ? "" : ", ") + (d is null ? "" + defId : d.GetName());
                }
                GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + " (" + s.label + ") paused: " + why + "; "
                    + (s.released ? "the launched squad fights on, " : s.members.length() + " member(s) wait at the rally, ") + s.waitDef.length() + " order(s) remembered"
                    + (cancelled == "" ? "" : " (" + cancelled + ")") + ", " + s.slots.length() + " to come in all", 1);
            } else if (!halted && s.paused) {
                s.paused = false;
                const int pausedFor = ai.frame - s.pausedAt;
                s.deadline += pausedFor;
                string queued = "", dropped = "";
                // owner 2026-12-19: an early squad still at the rally re-orders its missing departure core first
                const array<uint> resumeOrder = CoreFirst(s, s.waitDef);
                for (uint o = 0; o < resumeOrder.length(); ++o) {
                    const uint k = resumeOrder[o];
                    CCircuitDef@ d = ai.GetCircuitDef(s.waitDef[k]);
                    CCircuitUnit@ lab = ai.GetTeamUnit(s.waitLab[k]);
                    IUnitTask@ r = null;
                    if (d !is null && lab !is null && lab.circuitDef !is null && lab.circuitDef.CanBuild(d) && d.IsAvailable(ai.frame))
                        @r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, d, lab.GetPos(ai.frame), 64.f));
                    const string n = d is null ? "" + s.waitDef[k] : d.GetName();
                    if (r is null) {
                        const int slot = s.slots.find(s.waitDef[k]);
                        if (slot >= 0) s.slots.removeAt(uint(slot));
                        dropped += (dropped == "" ? "" : ", ") + n;
                        continue;
                    }
                    AddOrder(s, r, s.waitDef[k], s.waitLab[k]);
                    queued += (queued == "" ? "" : ", ") + n;
                }
                s.waitDef.resize(0); s.waitLab.resize(0);
                GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + " (" + s.label + ") resumes after " + (pausedFor / SECOND)
                    + " s: " + why + " quiet; re-ordered " + (queued == "" ? "none" : queued)
                    + (dropped == "" ? "" : "; dropped " + dropped + " (lab gone or unbuildable)") + ", " + s.slots.length()
                    + " to come, " + (s.released ? "joining on the way" : "departs by " + (s.deadline / SECOND) + " s"), 1);
            }
        }
    }

    // Queue the squad at plant u; returns the plant's first recruit, null when the squad can't be built.
    // Owner 2026-12-14: tmpl names another native template; forced queues it even with the rolls off
    // (VehicleT2ArtySquadChance 0), for the lane porc artillery squad (lane_porc_arty.as).
    // Owner 2026-12-19: early = the squad sets off with its first screen, radar, jammer, flak and artillery (built first)
    // and the rest join it on the way (lane porc artillery).
    IUnitTask@ Begin(CCircuitUnit@ u, const string &in side, int gatherSeconds, const string &in tmpl = "", bool forced = false,
                     bool early = false) {
        if ((!forced && !Enabled()) || u is null || u.circuitDef is null) return null;
        array<string> vehicles, bots; string lead;
        Composition(side, vehicles, bots, lead);
        CCircuitDef@ leadDef = ai.GetCircuitDef(lead);
        if (leadDef is null || vehicles.length() == 0) return null;
        CCircuitUnit@ botLab = null;
        if (bots.length() > 0) {
            @botLab = FinishedLab(side == "legion" ? "legalab" : "");
            if (botLab is null) {
                GenericHelpers::LogUtil("[FRONT][ArtySquad] " + side + " squad needs a finished T2 bot lab; none, rolling a tank wave instead", 1);
                return null;
            }
        }
        Squad@ s = Squad();
        s.id = nextSquadId++; s.factoryId = u.id; s.started = ai.frame; s.leadDefId = leadDef.id; s.label = "artillery squad";
        s.deadline = ai.frame + AiMax(1, gatherSeconds) * SECOND;
        s.leader = -1; s.released = false; s.nextLog = 0; s.waitSince = -1; s.paceSince = -1; s.ghostHeld = false; s.native = -1; s.keepLane = false;
        s.botLabId = botLab is null ? -1 : botLab.id;
        s.leadGoal = u.GetPos(ai.frame); s.followGoal = s.leadGoal; s.frontGoal = s.leadGoal; s.leadHeavy = false;
        string queued = "", skipped = "";
        IUnitTask@ first = null;
        array<string> names;
        array<bool> fromBotLab;
        for (uint i = 0; i < bots.length(); ++i) { names.insertLast(bots[i]); fromBotLab.insertLast(true); }
        for (uint i = 0; i < vehicles.length(); ++i) { names.insertLast(vehicles[i]); fromBotLab.insertLast(false); }
        // owner 2026-12-18: flak (from the vehicle plant) raised to what recent enemy air in our lane asks for (lane_air.as)
        const int extraFlak = LaneAir::Raise(names, LaneAir::FlakOf(side, true), LaneAir::LaneFor(u.GetPos(ai.frame)), "[FRONT][ArtySquad] artillery squad");
        for (int i = 0; i < extraFlak; ++i) fromBotLab.insertLast(false);
        {
            array<uint> order;
            if (early) order = EarlyOrder(names);   // owner 2026-12-19: the departure core first
            else for (uint i = 0; i < names.length(); ++i) order.insertLast(i);
            for (uint o = 0; o < order.length(); ++o) {
                const uint i = order[o];
                CCircuitUnit@ lab = fromBotLab[i] ? botLab : u;
                if (lab is null) continue;
                const AIFloat3 pos = lab.GetPos(ai.frame);
                CCircuitDef@ def = ai.GetCircuitDef(names[i]);
                if (def is null || !lab.circuitDef.CanBuild(def) || !def.IsAvailable(ai.frame)) {
                    skipped += (skipped == "" ? "" : ", ") + names[i];
                    continue;
                }
                IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, def, pos, 64.f));
                if (r is null) { skipped += (skipped == "" ? "" : ", ") + names[i]; continue; }
                if (first is null && lab is u) @first = r;
                AddOrder(s, r, def.id, lab.id);
                s.slots.insertLast(def.id);
                queued += (queued == "" ? "" : ", ") + names[i];
            }
        }
        if (first is null) {
            GenericHelpers::LogUtil("[FRONT][ArtySquad] no squad vehicle buildable at factory " + u.id + "; rolling a tank wave instead", 1);
            return null;
        }
        if (s.slots.find(leadDef.id) < 0) {
            GenericHelpers::LogUtil("[FRONT][ArtySquad] squad lead '" + lead + "' unavailable at roll; members queued anyway: " + queued, 1);
        }
        squads.insertLast(s);
        StartNative(s, u, tmpl != "" ? tmpl : "t2_artillery");
        if (early) SetEarly(s);
        GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + " at factory " + u.id + " (" + side + "): queued " + queued
            + (skipped == "" ? "" : "; unavailable " + skipped) + EarlyNote(s), 1);
        return first;
    }

    // Military UnitAdded: enumerate a squad member (returns true when claimed)
    bool UnitAdded(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null) return false;
        for (uint i = 0; i < squads.length(); ++i) {
            Squad@ s = squads[i];
            if (s.members.find(unit.id) >= 0) return true;
            if ((s.released && !Reinforcing(s)) || unit.GetProductionFrame() < s.started) continue;   // owner 2026-12-19
            const int producer = unit.GetProducerId();
            if (producer != s.factoryId && (s.botLabId < 0 || producer != s.botLabId)) continue;
            const int slot = s.slots.find(unit.circuitDef.id);
            if (slot < 0) continue;
            s.slots.removeAt(slot);
            s.members.insertLast(unit.id); s.fireSent.insertLast(-100000); s.joined.insertLast(ai.frame);
            s.slotSent.insertLast(AIFloat3(-1.0f, 0.0f, -1.0f));
            if (s.native >= 0) aiMilitaryMgr.BattleSquadAdd(s.native, unit);
            GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": member " + s.members.length() + " " + unit.circuitDef.GetName()
                + " " + unit.id + " (" + ClassOf(unit.circuitDef.GetName()) + ")" + (s.released ? ", joins the launched squad" : "")
                + (s.slots.length() == 0 ? "; squad complete" : ", " + s.slots.length() + " to come"), 1);
            return true;
        }
        return false;
    }

    Squad@ SquadOf(int unitId) {
        for (uint i = 0; i < squads.length(); ++i)
            if (squads[i].members.find(unitId) >= 0) return squads[i];
        return null;
    }

    CRouteTask@ NewRoute(const AIFloat3 &in at) {
        CRouteTask@ r = cast<CRouteTask>(cast<IFighterTask>(aiMilitaryMgr.Enqueue(TaskF::Route())));
        if (r is null) return null;
        r.SetTraversal(false, 96.0f, false);
        r.SetHoldPosition(true);   // never chase: they fire at will on what comes into range
        const array<AIFloat3> points = {at};
        r.SetRoute(points);
        return r;
    }

    void ForgetSlots(Squad@ s) {
        for (uint k = 0; k < s.slotSent.length(); ++k) s.slotSent[k] = AIFloat3(-1.0f, 0.0f, -1.0f);
    }

    bool EnsureRoutes(Squad@ s) {
        if (s.leadRoute is null || s.leadRoute.IsDead()) @s.leadRoute = NewRoute(s.leadGoal);
        if (s.followRoute is null || s.followRoute.IsDead()) { @s.followRoute = NewRoute(s.followGoal); ForgetSlots(s); }
        if (s.frontRoute is null || s.frontRoute.IsDead()) { @s.frontRoute = NewRoute(s.frontGoal); ForgetSlots(s); }
        return s.leadRoute !is null && s.followRoute !is null && s.frontRoute !is null;
    }

    // The route a member belongs on: the lead's, the heavy screen's (ahead of an artillery lead), or the pack's
    IUnitTask@ WantedRoute(Squad@ s, CCircuitUnit@ m) {
        if (m.id == s.leader) return cast<IUnitTask>(s.leadRoute);
        if (!s.leadHeavy && m.circuitDef !is null && IsHeavy(m.circuitDef.GetName())) return cast<IUnitTask>(s.frontRoute);
        return cast<IUnitTask>(s.followRoute);
    }

    // Military MakeTask
    IUnitTask@ MilitaryTask(CCircuitUnit@ unit) {
        if (unit is null) return null;
        Squad@ s = SquadOf(unit.id);
        if (s !is null && s.native >= 0) return aiMilitaryMgr.BattleSquadTask(unit);   // owner 2026-11-24
        if (s is null || !EnsureRoutes(s)) return null;
        const int k = s.members.find(unit.id);
        if (k >= 0) { unit.SetFireState(OPEN); s.fireSent[k] = ai.frame; }
        return WantedRoute(s, unit);
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (unit is null) return;
        for (uint i = 0; i < squads.length(); ++i) {
            const int k = squads[i].members.find(unit.id);
            if (k < 0) continue;
            Squad@ s = squads[i];
            const string n = unit.circuitDef is null ? "?" : unit.circuitDef.GetName();
            // test log (owner, 2026-10-31): survival of artillery vs heavies/anti-spam vs support
            GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": lost " + n + " " + unit.id + " (" + ClassOf(n) + ") after "
                + ((ai.frame - s.joined[k]) / SECOND) + " s" + (s.released ? " in the field" : " at the lab"), 1);
            s.members.removeAt(k); s.fireSent.removeAt(k); s.joined.removeAt(k); s.slotSent.removeAt(k);
            if (s.leader == unit.id) s.leader = -1;
            return;
        }
    }

    void TaskRemoved(IUnitTask@ task) {
        for (uint i = 0; i < squads.length(); ++i) {
            if (squads[i].leadRoute !is null && cast<IUnitTask>(squads[i].leadRoute) is task) @squads[i].leadRoute = null;
            if (squads[i].followRoute !is null && cast<IUnitTask>(squads[i].followRoute) is task) @squads[i].followRoute = null;
            if (squads[i].frontRoute !is null && cast<IUnitTask>(squads[i].frontRoute) is task) @squads[i].frontRoute = null;
        }
    }

    // "heavy N/M arty N/M support N/M" alive of joined so far
    string Census(Squad@ s) {
        int h = 0, a = 0, e = 0;
        for (uint k = 0; k < s.members.length(); ++k) {
            CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
            if (m is null || m.circuitDef is null) continue;
            const string c = ClassOf(m.circuitDef.GetName());
            if (c == "heavy") ++h; else if (c == "support") ++e; else ++a;
        }
        return "heavy " + h + ", arty " + a + ", support " + e;
    }

    void Release(uint index, const string &in why) {
        Squad@ s = squads[index];
        squads.removeAt(index);
        GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + " " + why + ": " + s.members.length() + " member(s) back to normal orders ("
            + Census(s) + ")", 1);
        if (s.native >= 0) aiMilitaryMgr.BattleSquadRelease(s.native);   // owner 2026-11-24
        if (s.leadRoute !is null && !s.leadRoute.IsDead()) s.leadRoute.Abort();
        if (s.followRoute !is null && !s.followRoute.IsDead()) s.followRoute.Abort();
        if (s.frontRoute !is null && !s.frontRoute.IsDead()) s.frontRoute.Abort();
    }

    // The nearest known enemy to `from` (ground contacts, else the nearest enemy group)
    bool NearestEnemy(const AIFloat3 &in from, AIFloat3 &out pos) {
        float best = -1.0f;
        const int n = aiBattle.GetGroundContactCount();
        for (int i = 0; i < n; ++i) {
            const AIFloat3 p = aiBattle.GetGroundContactPos(i);
            const float d = MapHelpers::SqDist(from, p);
            if (best < 0.0f || d < best) { best = d; pos = p; }
        }
        if (best >= 0.0f) return true;
        const AIFloat3 g = aiEnemyMgr.GetNearestGroupPos(from, 0.0f);
        if (g.x >= 0.0f) { pos = g; return true; }
        return false;
    }

    AIFloat3 Clamp(float x, float z) {
        const float m = 64.0f;
        return AIFloat3(AiMax(m, AiMin(float(AiTerrainWidth()) - m, x)), 0.0f, AiMax(m, AiMin(float(AiTerrainHeight()) - m, z)));
    }

    // Re-route r to goal once it moved repath from current; returns the route's goal
    AIFloat3 SetGoal(CRouteTask@ r, const AIFloat3 &in current, const AIFloat3 &in goal, float repath) {
        if (r is null || r.IsDead() || MapHelpers::SqDist(current, goal) < repath * repath) return current;
        const array<AIFloat3> points = {goal};
        r.SetRoute(points);
        return goal;
    }

    bool OnRoute(Squad@ s, CCircuitUnit@ m) {
        return m.task !is null && ((s.leadRoute !is null && cast<IUnitTask>(s.leadRoute) is m.task)
            || (s.followRoute !is null && cast<IUnitTask>(s.followRoute) is m.task)
            || (s.frontRoute !is null && cast<IUnitTask>(s.frontRoute) is m.task));
    }

    // Pick the lead: first living member of the lead type, else the longest-ranged artillery member (ties: the
    // slowest); heavies and anti-spam lead only a squad without artillery (owner, 2026-10-31)
    void ChooseLeader(Squad@ s) {
        int pick = -1; float range = -1.0f, speed = 0.0f; int rank = -1;   // rank 2 lead type, 1 artillery, 0 heavy
        for (uint k = 0; k < s.members.length(); ++k) {
            CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
            if (m is null || m.circuitDef is null || IsEscort(m.circuitDef.GetName())) continue;
            const int rk = m.circuitDef.id == s.leadDefId ? 2 : (IsHeavy(m.circuitDef.GetName()) ? 0 : 1);
            const float r = m.circuitDef.GetMaxRange();
            const float sp = m.circuitDef.GetSpeed();
            if (rk > rank || (rk == rank && (r > range || (r == range && sp < speed)))) {
                pick = m.id; range = r; speed = sp; rank = rk;
            }
        }
        s.leadHeavy = rank == 0;
        ForgetSlots(s);   // members change routes: every slot is re-sent
        if (pick == s.leader) return;
        s.leader = pick;
        CCircuitUnit@ l = ai.GetTeamUnit(pick);
        if (l is null || !EnsureRoutes(s)) return;
        // everyone on a squad route moves to the route of its place (the new lead takes the lead route)
        for (uint k = 0; k < s.members.length(); ++k) {
            CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
            if (m is null || !OnRoute(s, m)) continue;
            IUnitTask@ want = WantedRoute(s, m);
            if (m.task !is want) aiMilitaryMgr.TransferUnit(m, want);
        }
        GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": lead " + l.circuitDef.GetName() + " " + pick
            + " range " + int(l.circuitDef.GetMaxRange()) + (s.leadHeavy ? " (no artillery: heavies lead)" : ""), 1);
    }

    // Owner (2026-10-31): spacing. Each member's own place relative to the lead's goal, as (forward, side):
    // heavies in a line abreast ArtySquadHeavyAhead in front of the frontmost artillery or support place (the lead
    // counts at 0; owner 2026-11-01: 100-120 elmos ahead of artillery and utility), ArtySquadHeavySpacing apart; the other artillery
    // (and heavies when a heavy leads) on a ring of ArtySquadPackRadius over the sides and back (100..260 degrees, a
    // little behind the lead, so the heavy line holds ArtySquadHeavyAhead in front of every gun;
    // a second ring 1.35x out for every other unit of a pack above 8); support on a ring of ArtySquadFollowBehind
    // behind (135..225 degrees). O(members) per update; a place is re-sent only once it moved ArtySquadRepath.
    void Places(Squad@ s, array<float> &out fo, array<float> &out so, float &out heavyLine) {
        const uint n = s.members.length();
        fo.resize(n); so.resize(n);
        int nh = 0, na = 0, ne = 0;
        array<int> cls(n);   // 0 front heavy, 1 pack, 2 support, -1 lead or gone
        for (uint k = 0; k < n; ++k) {
            fo[k] = 0.0f; so[k] = 0.0f; cls[k] = -1;
            CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
            if (m is null || m.circuitDef is null || m.id == s.leader) continue;
            const string nm = m.circuitDef.GetName();
            if (IsEscort(nm)) { cls[k] = 2; ++ne; }
            else if (!s.leadHeavy && IsHeavy(nm)) { cls[k] = 0; ++nh; }
            else { cls[k] = 1; ++na; }
        }
        const float ahead = Global::RoleSettings::Front::ArtySquadHeavyAhead;
        const float gap = Global::RoleSettings::Front::ArtySquadHeavySpacing;
        const float ring = Global::RoleSettings::Front::ArtySquadPackRadius;
        const float back = Global::RoleSettings::Front::ArtySquadFollowBehind;
        const float PI = 3.14159f;
        int ih = 0, ia = 0, ie = 0;
        float front = 0.0f;   // the frontmost artillery/support place (the lead at 0)
        for (uint k = 0; k < n; ++k) {
            if (cls[k] == 1) {
                const float a = PI * (5.0f / 9.0f + (8.0f / 9.0f) * (na > 1 ? float(ia) / float(na - 1) : 0.5f));
                const float r = ring * (na > 8 && (ia % 2) == 1 ? 1.35f : 1.0f);
                ++ia;
                fo[k] = cos(a) * r; so[k] = sin(a) * r;
            } else if (cls[k] == 2) {
                const float a = PI * (0.75f + 0.5f * (ne > 1 ? float(ie) / float(ne - 1) : 0.5f)); ++ie;
                fo[k] = cos(a) * back; so[k] = sin(a) * back;
            }
            if (cls[k] == 1 || cls[k] == 2) front = AiMax(front, fo[k]);
        }
        heavyLine = front + ahead;
        for (uint k = 0; k < n; ++k) {
            if (cls[k] != 0) continue;
            fo[k] = heavyLine; so[k] = (float(ih) - float(nh - 1) * 0.5f) * gap; ++ih;
        }
    }

    // Owner (2026-11-02): ghost porc. How deep `p` sits inside the reach (ground range + ArtySquadGhostMargin) of an
    // armed enemy structure known only as a ghost image (out of radar and LOS, its spot not seen empty), and which
    // image (-1 none). Super weapons and ranges past ArtySquadGhostMaxRange do not count. O(ghosts).
    float GhostDepth(const AIFloat3 &in p, int &out ghost) {
        ghost = -1;
        float worst = 0.0f;
        const float maxRange = Global::RoleSettings::Front::ArtySquadGhostMaxRange;
        if (maxRange <= 0.0f) return 0.0f;
        const int n = aiBattle.GetGhostCount();
        for (int i = 0; i < n; ++i) {
            const int defId = aiBattle.GetGhostDefId(i);
            if (defId < 1 || defId > ai.GetDefCount()) continue;   // ai.GetCircuitDef(Id) has no bounds check
            CCircuitDef@ d = ai.GetCircuitDef(defId);
            if (d is null || d.IsMobile() || !d.HasSurfToLand() || d.IsRoleAny(Unit::Role::SUPER.mask)) continue;
            const float r = d.GetMaxRange(1);   // CCircuitDef::RangeType::LAND
            if (r <= 0.0f || r > maxRange) continue;
            const AIFloat3 g = aiBattle.GetGhostPos(i);
            if (g.x < 0.0f) continue;
            const float depth = r + Global::RoleSettings::Front::ArtySquadGhostMargin - sqrt(MapHelpers::SqDist(p, g));
            if (depth > worst) { worst = depth; ghost = i; }
        }
        return worst;
    }

    // The deepest any of the lead's and the non-heavy members' places around `goal` sits in ghost porc reach.
    // The heavy screen is left out (owner: the units like Thanatos stay out). O(members x ghosts).
    float SquadGhostDepth(Squad@ s, const AIFloat3 &in goal, float dx, float dz, const array<float> &in fo,
                          const array<float> &in so, int &out ghost) {
        float worst = GhostDepth(goal, ghost);
        for (uint k = 0; k < s.members.length(); ++k) {
            CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
            if (m is null || m.circuitDef is null || m.id == s.leader || IsHeavy(m.circuitDef.GetName())) continue;
            int g;
            const float d = GhostDepth(AIFloat3(goal.x + dx * fo[k] - dz * so[k], 0.0f, goal.z + dz * fo[k] + dx * so[k]), g);
            if (d > worst) { worst = d; ghost = g; }
        }
        return worst;
    }

    string GhostName(int ghost) {
        const int defId = ghost < 0 ? -1 : aiBattle.GetGhostDefId(ghost);
        CCircuitDef@ d = (defId >= 1 && defId <= ai.GetDefCount()) ? ai.GetCircuitDef(defId) : null;
        return d is null ? "?" : d.GetName();
    }

    // Test log (owner, 2026-11-01): how far the rearmost heavy walks in front of the frontmost artillery/support
    // member, along the advance; -1 without both
    float HeavyGap(Squad@ s, CCircuitUnit@ l, float dx, float dz) {
        if (s.leadHeavy) return -1.0f;
        const AIFloat3 lp = l.GetPos(ai.frame);
        float heavy = 1e9f, back = 0.0f;   // the lead is artillery: it counts at 0
        bool any = false;
        for (uint k = 0; k < s.members.length(); ++k) {
            CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
            if (m is null || m.circuitDef is null || m.id == l.id || !OnRoute(s, m)) continue;
            const AIFloat3 mp = m.GetPos(ai.frame);
            const float f = (mp.x - lp.x) * dx + (mp.z - lp.z) * dz;
            if (IsHeavy(m.circuitDef.GetName())) { heavy = AiMin(heavy, f); any = true; }
            else back = AiMax(back, f);
        }
        return any ? heavy - back : -1.0f;
    }

    // AiUpdate
    // Owner (2026-10-31): formation. Heavies and anti-spam (IsHeavy) walk ArtySquadHeavyAhead in front of an
    // artillery lead to take the hits; the rest of the artillery and the support space out around it (Places). The lead (longest-ranged artillery) advances in steps of ArtySquadPaceStep, the next step only once every
    // member on the squad's routes is within ArtySquadPaceTolerance of its place, so the squad moves at its slowest
    // member's speed; it stops at ArtySquadRangeFraction of its range from the nearest known enemy.
    void Update() {
        if (squads.length() == 0 || ai.frame < nextUpdate) return;
        nextUpdate = ai.frame + AiMax(1, Global::RoleSettings::Front::ArtySquadUpdateSeconds) * SECOND;
        HaltStep();   // owner 2026-12-18
        const int resend = 15 * SECOND;
        for (int i = int(squads.length()) - 1; i >= 0; --i) {
            Squad@ s = squads[i];
            // prune and keep everyone on fire at will
            int armed = 0;
            for (int k = int(s.members.length()) - 1; k >= 0; --k) {
                CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
                if (m is null) { s.members.removeAt(uint(k)); s.fireSent.removeAt(uint(k)); s.joined.removeAt(uint(k)); s.slotSent.removeAt(uint(k)); continue; }
                if (ai.frame - s.fireSent[k] >= resend) { m.SetFireState(OPEN); s.fireSent[k] = ai.frame; }
                if (!IsEscort(m.circuitDef.GetName())) ++armed;
            }
            if (s.native >= 0) { NativeStep(uint(i), s); continue; }   // owner 2026-11-24: the native squad moves it
            if (!s.released) {
                if (s.paused || (s.slots.length() > 0 && ai.frame < s.deadline)) continue;   // still gathering at the plant (or paused)
                s.released = true;
                GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + " departs with " + s.members.length() + " member(s) ("
                    + Census(s) + ")" + (s.slots.length() > 0 ? " (" + s.slots.length() + " never came, gather deadline)" : ""), 1);
                s.slots.resize(0);
            }
            if (armed == 0) { Release(i, s.members.length() == 0 ? "was destroyed" : "lost its combat units"); continue; }
            if (s.leader < 0 || ai.GetTeamUnit(s.leader) is null) ChooseLeader(s);
            CCircuitUnit@ l = ai.GetTeamUnit(s.leader);
            if (l is null || !EnsureRoutes(s)) continue;
            if (!OnRoute(s, l) && l.task !is null && l.task.GetType() != int(Task::Type::PLAYER)
                && l.task.GetType() != int(Task::Type::RETREAT) && !l.task.IsExternalControlled())
                aiMilitaryMgr.TransferUnit(l, cast<IUnitTask>(s.leadRoute));
            const AIFloat3 lp = l.GetPos(ai.frame);
            AIFloat3 enemy;
            const bool known = NearestEnemy(lp, enemy);
            // advance direction: toward the enemy, else away from home
            float dx = known ? enemy.x - lp.x : lp.x - Global::Map::StartPos.x;
            float dz = known ? enemy.z - lp.z : lp.z - Global::Map::StartPos.z;
            float len = sqrt(dx * dx + dz * dz);
            if (len < 1.0f) { dx = 1.0f; dz = 0.0f; len = 1.0f; }
            dx /= len; dz /= len;
            array<float> fo, so;
            float heavyLine;
            Places(s, fo, so, heavyLine);
            // pace: how far behind its place (relative to the lead's goal) is the slowest member; a member another
            // controller took is put back on its route
            const float goalAhead = (s.leadGoal.x - lp.x) * dx + (s.leadGoal.z - lp.z) * dz;
            float lag = AiMax(0.0f, goalAhead);
            string lagName = l.circuitDef.GetName() + " " + l.id;
            float far = 0.0f;
            string farName = "";
            int pulled = 0;
            for (uint k = 0; k < s.members.length(); ++k) {
                CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
                if (m is null || m.id == l.id) continue;
                if (!OnRoute(s, m)) {
                    if (m.task is null || m.task.GetType() == int(Task::Type::PLAYER)
                        || m.task.GetType() == int(Task::Type::RETREAT) || m.task.IsExternalControlled()) continue;
                    if (aiMilitaryMgr.TransferUnit(m, WantedRoute(s, m))) { ++pulled; s.slotSent[k] = AIFloat3(-1.0f, 0.0f, -1.0f); }
                    continue;
                }
                const AIFloat3 mp = m.GetPos(ai.frame);
                const float d = lp.distance2D(mp);
                if (d > far) { far = d; farName = m.circuitDef.GetName() + " " + m.id; }
                const float place = goalAhead + fo[k];
                const float behind = place - ((mp.x - lp.x) * dx + (mp.z - lp.z) * dz);
                if (behind > lag) { lag = behind; lagName = m.circuitDef.GetName() + " " + m.id; }
            }
            if (pulled > 0) GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": " + pulled + " member(s) put back on the squad route", 1);
            // Owner 2026-12-06: the fraction of the lead's true (height-aware) reach to the enemy, not its flat range.
            const float range = (known ? AiTrueReach(l, enemy) : l.circuitDef.GetMaxRange()) * Global::RoleSettings::Front::ArtySquadRangeFraction;
            AIFloat3 goal = s.leadGoal;
            string state = "hold";
            if (!known) { state = "no enemy known"; goal = lp; }
            else {
                const float d = lp.distance2D(enemy);
                const bool straggling = far > Global::RoleSettings::Front::ArtySquadCohesion;
                if (!straggling) s.waitSince = -1;
                else if (s.waitSince < 0) s.waitSince = ai.frame;
                const bool waitOver = straggling
                    && ai.frame - s.waitSince >= AiMax(0, Global::RoleSettings::Front::ArtySquadStragglerSeconds) * SECOND;
                // a member that cannot reach its place (terrain, a blocked slot) holds the pace at most ArtySquadPaceWaitSeconds
                const bool lagging = lag > Global::RoleSettings::Front::ArtySquadPaceTolerance;
                if (!lagging) s.paceSince = -1;
                else if (s.paceSince < 0) s.paceSince = ai.frame;
                if (d <= range) { state = "in range " + int(d); goal = lp; }
                else if (straggling && !waitOver) state = "waits for stragglers " + int(far) + " (" + farName + ")";
                else if (lagging && !waitOver
                         && ai.frame - s.paceSince < AiMax(0, Global::RoleSettings::Front::ArtySquadPaceWaitSeconds) * SECOND)
                    state = "paces for " + lagName + " " + int(lag) + " behind";
                else {
                    // the next step toward the point at `range` from the enemy
                    const float step = AiMin(d - range, AiMax(1.0f, Global::RoleSettings::Front::ArtySquadPaceStep));
                    goal = Clamp(lp.x + dx * step, lp.z + dz * step);
                    state = "advances, enemy at " + int(d) + (straggling ? ", stragglers left behind " + int(far) + " (" + farName + ")" : "");
                }
            }
            // Owner (2026-11-02): never into ghost porc reach. Hold where the squad stands while that is clear (it
            // waits for other units' radar or LOS to show the structure); from inside, back straight out of it.
            if (!s.leadHeavy) {
                int ghost;
                const float depth = SquadGhostDepth(s, goal, dx, dz, fo, so, ghost);
                if (depth > 0.0f) {
                    const AIFloat3 gp = aiBattle.GetGhostPos(ghost);
                    int here;
                    const float inside = SquadGhostDepth(s, lp, dx, dz, fo, so, here);
                    if (inside <= 0.0f) {
                        goal = lp;
                        state = "holds outside ghost " + GhostName(ghost) + " at (" + int(gp.x) + ", " + int(gp.z)
                            + ") reach, waits for LOS (" + state + ")";
                    } else {
                        const AIFloat3 hp = aiBattle.GetGhostPos(here);
                        float ax = lp.x - hp.x, az = lp.z - hp.z;
                        const float al = sqrt(ax * ax + az * az);
                        if (al < 1.0f) { ax = -dx; az = -dz; } else { ax /= al; az /= al; }
                        const float backOff = inside + Global::RoleSettings::Front::ArtySquadRepath;
                        goal = Clamp(lp.x + ax * backOff, lp.z + az * backOff);
                        state = "backs out of ghost " + GhostName(here) + " at (" + int(hp.x) + ", " + int(hp.z)
                            + ") reach by " + int(inside);
                    }
                    if (!s.ghostHeld) GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": " + state, 1);
                    s.ghostHeld = true;
                } else if (s.ghostHeld) {
                    s.ghostHeld = false;
                    GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": ghost porc reach clear, " + state, 1);
                }
            }
            s.leadGoal = SetGoal(s.leadRoute, s.leadGoal, goal, Global::RoleSettings::Front::ArtySquadRepath);
            // every member to its own place around the lead's goal (heavies ahead, the pack around, support behind)
            const float repath = Global::RoleSettings::Front::ArtySquadRepath;
            s.frontGoal = Clamp(s.leadGoal.x + dx * heavyLine, s.leadGoal.z + dz * heavyLine);   // new members' first goal
            s.followGoal = s.leadGoal;
            for (uint k = 0; k < s.members.length(); ++k) {
                CCircuitUnit@ m = ai.GetTeamUnit(s.members[k]);
                if (m is null || m.id == l.id || m.task is null) continue;
                CRouteTask@ r = cast<CRouteTask>(cast<IFighterTask>(WantedRoute(s, m)));
                if (r is null || m.task !is cast<IUnitTask>(r)) continue;
                const AIFloat3 slot = Clamp(s.leadGoal.x + dx * fo[k] - dz * so[k], s.leadGoal.z + dz * fo[k] + dx * so[k]);
                // the screen tracks its place closer (owner 2026-11-01: 100-120 ahead of the guns, not 96 stale + 48 short)
                const bool screen = !s.leadHeavy && IsHeavy(m.circuitDef.GetName());
                const float rp = screen ? AiMin(repath, Global::RoleSettings::Front::ArtySquadHeavyRepath) : repath;
                if (s.slotSent[k].x >= 0.0f && MapHelpers::SqDist(s.slotSent[k], slot) < rp * rp) continue;
                const array<AIFloat3> points = {slot};
                if (r.SetUnitRoute(m, points, screen ? 24.0f : 48.0f)) s.slotSent[k] = slot;
            }
            if (ai.frame >= s.nextLog) {
                s.nextLog = ai.frame + 20 * SECOND;
                GenericHelpers::LogUtil("[FRONT][ArtySquad] squad " + s.id + ": lead " + s.leader + " at (" + int(lp.x) + ", " + int(lp.z)
                    + ") " + state + ", " + s.members.length() + " member(s) (" + Census(s) + "), farthest " + int(far)
                    + (s.leadHeavy ? "" : ", heavy line " + int(heavyLine) + " gap " + int(HeavyGap(s, l, dx, dz))), 1);
            }
        }
    }

    void Load() {
        for (int i = int(squads.length()) - 1; i >= 0; --i) Release(uint(i), "reset on load");
        nextUpdate = 0;
        nextBotRoll = -1;
    }
}
