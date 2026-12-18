// Owner 2026-11-29: every T3 battle squad gets UtilityEach (2) radar, 2 jammer and 2 flak that
// trail its heavy frontliner (behaviour.json "squad_formations": utility rank behind the screen).
// The type follows the lab that builds them: a T2 bot lab builds bot radar / jammer / flak, a T2
// vehicle plant the vehicle ones (owner: "t2 factory produces factory-type jammers/radars/aa flak,
// t2 botlab produces bot-type").
//
// Who builds: our own finished T2 ground lab, the vehicle plant first for a vehicle squad (Thor),
// the bot lab first otherwise, then the nearest. TECH reclaims its T2 lab early (D-078: headless
// 11-27 its t3rush squad left with no utility), so with no lab of ours the squad asks the allied
// BARbs (barbsqu|req|token|vehicle); every ally with a finished T2 ground lab answers
// barbsqu|offer|token|vehicle; after UtilityOfferSeconds the requester accepts one (lab type
// matching first, then the nearest start) with barbsqu|accept|token|each|vehicle. The donor queues the six
// in its lab and gives each one as it finishes (ai.GiveUnits + barbsqu|sent|token|id); the
// requester puts it into the squad (Military::AiMakeTask / AiUnitAdded). The squad waits for its
// utility until UtilityWaitSeconds from the request (SquadUtility::Ready); a unit arriving later
// still joins the launched squad and walks to its rank. A squad that is gone releases its order
// (barbsqu|cancel to the donor); utility arriving for it stays with ordinary military policy.
//
// Cost: Update once a second, O(orders + owed gifts); one factory scan per request; messages only
// per request (one req, one offer per ally, one accept, one sent per unit). Log [SquadUtility].
#include "../../define.as"
#include "../../unit.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"

namespace SquadUtility {
    const string MSG = "barbsqu";

    class Order {
        int squad = -1, token = -1;
        string label;
        bool vehicle = false;      // a vehicle squad prefers the vehicle plant's utility
        int started = -1, readyBy = -1;
        int lab = -1;              // our lab building it, -1 none
        array<string> owed;        // names still to come from our lab
        array<string> toPlace;     // of those, not yet handed to the lab (FactoryMakeTask)
        int state = 0;             // 0 our lab, 1 asking allies, 2 an ally builds it, 3 none to be had
        int askFrame = -1, acceptFrame = -1, donor = -1;
        array<int> offerTeam;
        array<bool> offerVehicle;
        int wanted = 0, admitted = 0;
        // owner 2026-12-18 (LaneAir, settings/shared/lane_flak.as): radar and jammer `each`, flak `flak` (raised by
        // recent enemy air in the squad's lane); a top-up order (flak only) for a launched squad
        int each = 0, flak = 0, flakAdmitted = 0;
        bool topUp = false;
    }
    array<Order@> orders;
    array<int> incoming;           // ids an ally sent us ...
    array<int> incomingSquad;      // ... and the squad each is for
    array<int> incomingAt;
    int seq = 0;
    int lastUpdate = -100000;

    // donor side
    class Owed {
        int team = -1, token = -1, since = -1, lab = -1, each = 0, flak = 0;
        bool vehicle = false;      // the lab type we offered (bot lab or vehicle plant)
        bool queued = false;
        array<string> names;       // still to be built for them
        array<string> toPlace;     // of those, not yet handed to our lab (FactoryMakeTask)
        array<int> gifts;          // built for them, not given yet
        int given = 0;
    }
    array<Owed@> owedTo;

    void Log(const string &in t) { GenericHelpers::LogUtil("[SquadUtility] " + t, 1); }
    int Each() { return AiMax(0, Global::BattleSquads::UtilityEach); }

    // The radar, jammer and flak (in that order) a T2 ground lab of this name builds; empty for any other.
    array<string> KindsFor(const string &in lab) {
        if (lab == "armalab") return array<string> = {"armmark", "armaser", "armaak"};       // radar bot, jammer bot, flak bot
        if (lab == "coralab") return array<string> = {"corvoyr", "corspec", "coraak"};
        if (lab == "legalab") return array<string> = {"legaradk", "legajamk", "legadvaabot"};
        if (lab == "armavp") return array<string> = {"armseer", "armjam", "armyork"};        // radar, jammer, flak vehicle
        if (lab == "coravp") return array<string> = {"corvrad", "coreter", "corsent"};
        if (lab == "legavp") return array<string> = {"legavrad", "legavjam", "legvflak"};
        return array<string>();
    }
    bool IsVehicleLab(const string &in lab) { return lab == "armavp" || lab == "coravp" || lab == "legavp"; }

    // Our finished T2 ground lab for a squad: matching type first, then nearest `near`. O(factories).
    CCircuitUnit@ OwnLab(bool vehicle, const AIFloat3 &in near) {
        array<string>@ keys = Factory::allFactories.getKeys();
        CCircuitUnit@ best = null;
        float bestScore = 1e30f;
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = null;
            if (!Factory::allFactories.get(keys[i], @f) || f is null || f.circuitDef is null || f.GetBuildProgress() < 1.0f) continue;
            if (Lifecycle::IsRetiring(f)) continue;   // owner 2026-11-30 (Hera): a lab being reclaimed builds nothing
            const string n = f.circuitDef.GetName();
            if (KindsFor(n).length() == 0) continue;
            const float score = f.GetPos(ai.frame).SqDistance2D(near) + (IsVehicleLab(n) == vehicle ? 0.0f : 1e12f);
            if (score < bestScore) { bestScore = score; @best = f; }
        }
        return best;
    }

    // Unit caps (headless 11-29: an ally's legalab queued only the 2 flak of 6 because its own T2
    // squads held the radar and jammer bots at their owner cap of 5, behaviour.json "limit"). A
    // squad order lifts the cap of each kind it queues by the units it still waits for, and puts the
    // saved cap back once the last held unit of that kind is out or the order closes (as
    // MobileAntiNuke does for its one unit). O(1) per unit.
    dictionary savedCap;     // name -> the cap before the first hold
    dictionary held;         // name -> units still held open
    void Hold(CCircuitDef@ d, int k) {
        const string n = d.GetName();
        int64 h = 0;   // dictionary ints are int64 (an int out-arg can come back as garbage)
        if (!held.get(n, h)) { savedCap.set(n, int64(d.maxThisUnit)); h = 0; }
        h += k;
        held.set(n, h);
        const int want = int(d.count) + aiFactoryMgr.GetPendingRecruitCount(d) + k;
        if (int(d.maxThisUnit) >= 0 && int(d.maxThisUnit) < want) d.maxThisUnit = want;
    }
    void Unhold(const string &in n) {
        int64 h = 0;
        if (!held.get(n, h)) return;
        if (--h > 0) { held.set(n, h); return; }
        held.delete(n);
        int64 cap = -1;
        CCircuitDef@ d = ai.GetCircuitDef(n);
        if (savedCap.get(n, cap) && d !is null) d.maxThisUnit = int(cap);
        savedCap.delete(n);
    }
    void UnholdAll(const array<string> &in names) { for (uint i = 0; i < names.length(); ++i) Unhold(names[i]); }

    // `each` radar and jammer and `flak` flak (owner 2026-12-18) of the kinds `lab` builds, caps lifted; the names
    // planned (empty when none can be). Flak first: a squad under air attack needs it before its sensors.
    // Headless 11-29: recruits enqueued up front were never taken by a FRONT vehicle plant whose
    // policy hands it its own task each ask (LandSiege Merls); the lab now gets them one by one
    // from Factory::AiMakeTask (FactoryMakeTask below). O(kinds x each).
    array<string> Queue(CCircuitUnit@ lab, int each, int flak) {
        array<string> queued;
        const array<string> kinds = KindsFor(lab.circuitDef.GetName());
        for (int o = int(kinds.length()) - 1; o >= 0; --o) {
            const uint k = uint(o);
            const int n = k == 2 ? flak : each;
            if (n <= 0) continue;
            CCircuitDef@ d = ai.GetCircuitDef(kinds[k]);
            if (d is null || !lab.circuitDef.CanBuild(d)) continue;
            Hold(d, n);
            if (!d.IsAvailable(ai.frame)) { for (int i = 0; i < n; ++i) Unhold(kinds[k]); continue; }
            for (int i = 0; i < n; ++i) queued.insertLast(kinds[k]);
        }
        return queued;
    }

    // The next planned unit as this lab's task, or null; a kind the lab cannot build now is
    // dropped from `toPlace` and `owed`. Returns the dropped count through `dropped`. O(planned).
    IUnitTask@ Next(CCircuitUnit@ lab, array<string>@ toPlace, array<string>@ owed, int &out dropped) {
        dropped = 0;
        while (toPlace.length() > 0) {
            const string n = toPlace[0];
            toPlace.removeAt(0);
            CCircuitDef@ d = ai.GetCircuitDef(n);
            if (d !is null && lab.circuitDef.CanBuild(d) && d.IsAvailable(ai.frame)) {
                IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, d, lab.GetPos(ai.frame), 64.f));
                if (r !is null) return r;
            }
            const int k = owed.find(n);
            if (k >= 0) owed.removeAt(uint(k));
            Unhold(n);
            ++dropped;
        }
        return null;
    }

    // Factory::AiMakeTask, before the role policies: a lab that owes squad utility (ours or an
    // ally's) builds it first. O(orders + owed) per ask; null at once when nothing is owed.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ u) {
        if (u is null || (orders.length() == 0 && owedTo.length() == 0)) return null;
        int dropped = 0;
        for (uint i = 0; i < orders.length(); ++i) {
            Order@ o = orders[i];
            if (o.state != 0 || o.lab != u.id || o.toPlace.length() == 0) continue;
            IUnitTask@ t = Next(u, o.toPlace, o.owed, dropped);
            o.wanted = AiMax(o.admitted, o.wanted - dropped);
            if (t !is null) return t;
        }
        for (uint i = 0; i < owedTo.length(); ++i) {
            Owed@ o = owedTo[i];
            if (!o.queued || o.lab != u.id || o.toPlace.length() == 0) continue;
            IUnitTask@ t = Next(u, o.toPlace, o.names, dropped);
            if (t !is null) return t;
        }
        return null;
    }

    // the squad's first (composition) order; a top-up order is not it
    int FindSquad(int squad) { for (uint i = 0; i < orders.length(); ++i) if (orders[i].squad == squad && !orders[i].topUp) return int(i); return -1; }
    // Owner 2026-12-18 (LaneAir): an open flak top-up for the squad, and the flak still owed to it by any open order.
    bool HasTopUp(int squad) { for (uint i = 0; i < orders.length(); ++i) if (orders[i].squad == squad && orders[i].topUp) return true; return false; }
    int FlakOwed(int squad) {
        int n = 0;
        for (uint i = 0; i < orders.length(); ++i) {
            Order@ o = orders[i];
            if (o.squad != squad || o.state == 3) continue;
            if (o.state == 0) { for (uint k = 0; k < o.owed.length(); ++k) if (LaneAir::IsFlak(o.owed[k])) ++n; }
            else n += AiMax(0, o.flak - o.flakAdmitted);
        }
        return n;
    }
    int FindToken(int token) { for (uint i = 0; i < orders.length(); ++i) if (orders[i].token == token) return int(i); return -1; }

    int Allies() {
        array<Id>@ teams = ai.GetTeamIds();
        int n = 0;
        if (teams is null) return 0;
        for (uint i = 0; i < teams.length(); ++i) if (int(teams[i]) != ai.teamId) ++n;
        return n;
    }

    // A new T3 squad asks for its utility. O(factories). Owner 2026-12-18: its flak is raised to what recent
    // enemy air in the lane it will push asks for (LaneAir, at most Global::LaneFlak::MaxFlak).
    void Request(int squad, const AIFloat3 &in near, bool vehicle, const string &in label) {
        if (squad < 0 || Each() <= 0 || FindSquad(squad) >= 0) return;
        const int lane = LaneAir::LaneFor(near);
        const int flak = LaneAir::Total(lane, Each());
        if (flak > Each()) Log(label + " (squad " + squad + "): lane " + lane + " held " + int(LaneAir::LaneHeld(lane))
            + " metal of enemy air -> " + flak + " flak");
        LaneAir::Register(squad, vehicle, label);
        Open(squad, near, vehicle, label, Each(), flak, false);
    }

    // Owner 2026-12-18 (LaneAir top-up): `flak` more flak for a launched squad. O(factories).
    void RequestFlak(int squad, int flak, const AIFloat3 &in near, bool vehicle, const string &in label) {
        if (squad < 0 || flak <= 0 || HasTopUp(squad)) return;
        Open(squad, near, vehicle, label + " flak top-up", 0, flak, true);
    }

    void Open(int squad, const AIFloat3 &in near, bool vehicle, const string &in label, int each, int flak, bool topUp) {
        Order@ o = Order();
        o.squad = squad; o.label = label; o.vehicle = vehicle; o.started = ai.frame;
        o.each = each; o.flak = flak; o.topUp = topUp;
        o.readyBy = ai.frame + AiMax(0, Global::BattleSquads::UtilityWaitSeconds) * SECOND;
        o.token = ai.frame * 16 + (seq++ % 16);
        CCircuitUnit@ lab = OwnLab(vehicle, near);
        if (lab !is null) {
            o.owed = Queue(lab, each, flak);
            o.toPlace = o.owed;
            if (o.owed.length() > 0) {
                o.lab = lab.id; o.wanted = int(o.owed.length()); o.state = 0;
                orders.insertLast(o);
                Log(label + " (squad " + squad + "): our " + lab.circuitDef.GetName() + " " + lab.id + " builds " + o.wanted
                    + " utility (" + Join(o.owed) + ")");
                return;
            }
        }
        if (Allies() == 0) {
            o.state = 3;
            orders.insertLast(o);
            Log(label + " (squad " + squad + "): no T2 ground lab of ours and no ally to ask; no utility");
            return;
        }
        o.state = 1; o.askFrame = ai.frame; o.wanted = 2 * each + flak;
        orders.insertLast(o);
        AiSendMessage(MSG + "|req|" + o.token + "|" + (vehicle ? 1 : 0));
        Log(label + " (squad " + squad + "): no finished T2 ground lab of ours, asked the allies (request " + o.token + ")");
    }

    string Join(const array<string> &in names) {
        string s = "";
        for (uint i = 0; i < names.length(); ++i) s += (i == 0 ? "" : ", ") + names[i];
        return s;
    }

    // The squad may leave: its utility is in, none is coming, or the wait is over. O(orders).
    bool Ready(int squad) {
        const int i = FindSquad(squad);
        if (i < 0) return true;
        Order@ o = orders[i];
        return o.state == 3 || o.admitted >= o.wanted || ai.frame >= o.readyBy;
    }
    // Utility units still expected (for the hold log).
    int Waiting(int squad) {
        const int i = FindSquad(squad);
        return i < 0 || orders[i].state == 3 ? 0 : AiMax(0, orders[i].wanted - orders[i].admitted);
    }

    bool Enlist(Order@ o, CCircuitUnit@ unit, const string &in how) {
        if (aiMilitaryMgr.BattleSquadSize(o.squad) < 0 || !aiMilitaryMgr.BattleSquadAdd(o.squad, unit)) return false;
        ++o.admitted;
        if (LaneAir::IsFlak(unit.circuitDef.GetName())) ++o.flakAdmitted;
        Log(o.label + " (squad " + o.squad + "): utility " + o.admitted + "/" + o.wanted + " " + unit.circuitDef.GetName() + " " + unit.id
            + " joined (" + how + ")");
        return true;
    }

    // A unit of ours just made: utility from our lab for a squad. O(orders x owed).
    bool Admit(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null || orders.length() == 0) return false;
        if (aiMilitaryMgr.BattleSquadOf(unit.id) >= 0) return false;
        const int inc = incoming.find(unit.id);
        if (inc >= 0) {
            const int squad = incomingSquad[inc];
            incoming.removeAt(uint(inc)); incomingSquad.removeAt(uint(inc)); incomingAt.removeAt(uint(inc));
            int i = -1;
            for (uint k = 0; k < orders.length() && i < 0; ++k)
                if (orders[k].squad == squad && (orders[k].state == 1 || orders[k].state == 2) && orders[k].admitted < orders[k].wanted) i = int(k);
            if (i < 0) i = FindSquad(squad);
            return i >= 0 && Enlist(orders[i], unit, "sent by an ally");
        }
        const string n = unit.circuitDef.GetName();
        for (uint i = 0; i < orders.length(); ++i) {
            Order@ o = orders[i];
            if (o.state != 0 || unit.GetProductionFrame() < o.started) continue;
            const int k = o.owed.find(n);
            if (k < 0) continue;
            // only the lab we queued in: a FRONT T2 squad of that lab orders the same kinds (FrontArtySquad)
            if (unit.GetProducerId() != o.lab) continue;
            CCircuitUnit@ p = ai.GetTeamUnit(o.lab);
            if (p is null || p.circuitDef is null) continue;
            o.owed.removeAt(uint(k));
            Unhold(n);
            return Enlist(o, unit, "our " + p.circuitDef.GetName() + " " + p.id);
        }
        return false;
    }

    // Military::AiMakeTask: a utility unit for a squad goes to the squad's route. O(orders).
    IUnitTask@ MilitaryTask(CCircuitUnit@ u) {
        if (u is null || (orders.length() == 0 && incoming.length() == 0)) return null;
        if (!Admit(u)) return null;
        return aiMilitaryMgr.BattleSquadTask(u);
    }
    // Military::AiUnitAdded
    void UnitAdded(CCircuitUnit@ unit) {
        if (unit is null) return;
        Admit(unit);
        DonorUnitAdded(unit);
    }

    // ---------------- requester ----------------
    void RequesterUpdate() {
        for (int i = int(incoming.length()) - 1; i >= 0; --i)
            if (ai.frame - incomingAt[i] > 60 * SECOND) { incoming.removeAt(uint(i)); incomingSquad.removeAt(uint(i)); incomingAt.removeAt(uint(i)); }
        for (int i = int(orders.length()) - 1; i >= 0; --i) {
            Order@ o = orders[i];
            const bool gone = aiMilitaryMgr.BattleSquadSize(o.squad) < 0;
            const bool done = o.admitted >= o.wanted || o.state == 3;
            const bool stale = ai.frame - o.started > AiMax(60, Global::BattleSquads::UtilityDeliverSeconds) * SECOND;
            if (gone || done || stale) {
                if (o.state == 2 && o.donor >= 0 && !done) AiSendMessage(MSG + "|cancel|" + o.token, o.donor);
                UnholdAll(o.owed);   // our lab's units that never came: caps back
                Log(o.label + " (squad " + o.squad + "): utility order closed, " + o.admitted + "/" + o.wanted + " joined ("
                    + (done ? "complete" : (gone ? "squad gone" : "timed out")) + ")");
                orders.removeAt(uint(i));
                continue;
            }
            if (o.state == 0 && o.owed.length() > 0) {
                CCircuitUnit@ lab = ai.GetTeamUnit(o.lab);
                if (lab is null || Lifecycle::IsRetiring(lab)) {
                    // owner 2026-11-30 (Hera): the lab went before it built them; the squad would wait out
                    // UtilityWaitSeconds for nothing. Ask the allies for the rest instead.
                    Log(o.label + " (squad " + o.squad + "): our lab " + o.lab + " is " + (lab is null ? "gone" : "retiring") + " with "
                        + o.owed.length() + " utility owed; asking the allies");
                    UnholdAll(o.owed);
                    o.owed.resize(0); o.toPlace.resize(0); o.lab = -1;
                    if (Allies() == 0) { o.state = 3; continue; }
                    o.state = 1; o.askFrame = ai.frame; o.offerTeam.resize(0); o.offerVehicle.resize(0);
                    o.readyBy = AiMax(o.readyBy, ai.frame + AiMax(0, Global::BattleSquads::UtilityWaitSeconds) * SECOND / 2);
                    AiSendMessage(MSG + "|req|" + o.token + "|" + (o.vehicle ? 1 : 0));
                    continue;
                }
            }
            if (o.state != 1 || ai.frame - o.askFrame < AiMax(1, Global::BattleSquads::UtilityOfferSeconds) * SECOND) continue;
            int best = -1; float bd = 1e30f;
            for (uint k = 0; k < o.offerTeam.length(); ++k) {
                Team::Roster::Entry@ e = Team::Roster::Get(o.offerTeam[k]);
                const float d = (e is null ? 1e20f : MapHelpers::SqDist(e.startPos, Global::Map::StartPos))
                    + (o.offerVehicle[k] == o.vehicle ? 0.0f : 1e25f);
                if (d < bd) { bd = d; best = int(k); }
            }
            if (best < 0) {
                o.state = 3;
                Log(o.label + " (squad " + o.squad + "): no ally has a T2 ground lab; no utility");
                continue;
            }
            o.donor = o.offerTeam[best]; o.state = 2; o.acceptFrame = ai.frame;
            AiSendMessage(MSG + "|accept|" + o.token + "|" + o.each + "|" + (o.offerVehicle[best] ? 1 : 0) + "|" + o.flak, o.donor);
            Log(o.label + " (squad " + o.squad + "): team " + o.donor + " builds our utility in its "
                + (o.offerVehicle[best] ? "vehicle plant" : "bot lab") + " (" + o.offerTeam.length() + " offer(s))");
        }
    }

    // ---------------- donor ----------------
    bool HasLab() {
        array<string>@ keys = Factory::allFactories.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ f = null;
            if (Factory::allFactories.get(keys[i], @f) && f !is null && f.circuitDef !is null && f.GetBuildProgress() >= 1.0f
                && !Lifecycle::IsRetiring(f) && KindsFor(f.circuitDef.GetName()).length() > 0) return true;
        }
        return false;
    }
    int FindOwed(int team, int token) {
        for (uint i = 0; i < owedTo.length(); ++i) if (owedTo[i].team == team && owedTo[i].token == token) return int(i);
        return -1;
    }

    void DonorUnitAdded(CCircuitUnit@ unit) {
        if (owedTo.length() == 0 || unit.circuitDef is null) return;
        const string n = unit.circuitDef.GetName();
        for (uint i = 0; i < owedTo.length(); ++i) {
            Owed@ o = owedTo[i];
            if (!o.queued || unit.GetProductionFrame() < o.since || o.gifts.find(unit.id) >= 0) continue;
            const int k = o.names.find(n);
            if (k < 0) continue;
            if (unit.GetProducerId() != o.lab) continue;
            o.names.removeAt(uint(k));
            Unhold(n);
            o.gifts.insertLast(unit.id);
            return;
        }
    }

    void DonorUpdate() {
        for (int i = int(owedTo.length()) - 1; i >= 0; --i) {
            Owed@ o = owedTo[i];
            if (!Team::IsAlly(o.team) || ai.frame - o.since > AiMax(60, Global::BattleSquads::UtilityDeliverSeconds) * SECOND) {
                Log("utility for team " + o.team + " (request " + o.token + ") dropped: " + (Team::IsAlly(o.team) ? "timed out" : "not an ally")
                    + ", " + o.given + " given");
                UnholdAll(o.names);
                owedTo.removeAt(uint(i));
                continue;
            }
            if (o.queued && o.names.length() > 0) {
                CCircuitUnit@ l = ai.GetTeamUnit(o.lab);
                if (l is null || Lifecycle::IsRetiring(l)) {
                    Log("utility for team " + o.team + ": our lab " + o.lab + " is " + (l is null ? "gone" : "retiring") + ", " + o.given + " given; dropped");
                    UnholdAll(o.names);
                    o.names.resize(0); o.toPlace.resize(0);
                    if (o.gifts.length() == 0) { owedTo.removeAt(uint(i)); continue; }
                }
            }
            if (!o.queued) {
                CCircuitUnit@ lab = OwnLab(o.vehicle, Global::Map::StartPos);   // the type we offered
                if (lab is null) { Log("utility for team " + o.team + ": our T2 ground lab is gone"); owedTo.removeAt(uint(i)); continue; }
                o.names = Queue(lab, o.each, o.flak);
                o.toPlace = o.names;
                o.queued = true; o.lab = lab.id;
                Log("building " + o.names.length() + " utility for team " + o.team + " in our " + lab.circuitDef.GetName() + " " + lab.id
                    + " (" + Join(o.names) + ")");
                if (o.names.length() == 0) { owedTo.removeAt(uint(i)); continue; }
            }
            for (int g = int(o.gifts.length()) - 1; g >= 0; --g) {
                CCircuitUnit@ u = ai.GetTeamUnit(o.gifts[g]);
                if (u is null) { o.gifts.removeAt(uint(g)); continue; }   // died before it was given: that one is not replaced
                if (u.GetBuildProgress() < 1.0f) continue;
                const int id = u.id;
                const string name = u.circuitDef.GetName();
                array<CCircuitUnit@> give = { u };
                ai.GiveUnits(give, o.team);
                AiSendMessage(MSG + "|sent|" + o.token + "|" + id, o.team);
                o.gifts.removeAt(uint(g));
                ++o.given;
                Log("gave " + name + " " + id + " to team " + o.team + " (request " + o.token + ", " + o.given + " given)");
            }
            if (o.names.length() == 0 && o.gifts.length() == 0) owedTo.removeAt(uint(i));
        }
    }

    // AiUpdate (main.as): once a second. O(orders + owed).
    void Update() {
        if (ai.frame - lastUpdate < SECOND) return;
        lastUpdate = ai.frame;
        if (orders.length() > 0 || incoming.length() > 0) RequesterUpdate();
        if (owedTo.length() > 0) DonorUpdate();
    }

    // Team::HandleMessage
    bool HandleMessage(const string &in msg, int from) {
        if (msg.findFirst(MSG + "|") != 0) return false;
        array<string>@ p = msg.split("|");
        if (p.length() < 3 || from == ai.teamId) return true;
        const string verb = p[1];
        const int tok = int(parseInt(p[2]));
        if (verb == "req") {
            int open = 0;
            for (uint i = 0; i < owedTo.length(); ++i) if (owedTo[i].team == from) ++open;
            if (open < AiMax(1, Global::BattleSquads::UtilityMaxOwed) && HasLab()) {
                CCircuitUnit@ lab = OwnLab(p.length() >= 4 && p[3] == "1", Global::Map::StartPos);
                const bool vehicle = lab !is null && IsVehicleLab(lab.circuitDef.GetName());
                AiSendMessage(MSG + "|offer|" + tok + "|" + (vehicle ? 1 : 0), from);
            }
            return true;
        }
        if (verb == "accept") {
            if (FindOwed(from, tok) >= 0) return true;
            Owed@ o = Owed();
            o.team = from; o.token = tok; o.since = ai.frame;
            o.each = p.length() >= 4 ? AiMax(0, AiMin(4, int(parseInt(p[3])))) : AiMax(1, Each());
            o.vehicle = p.length() >= 5 && p[4] == "1";
            // owner 2026-12-18: the flak count (LaneAir); an older requester sends none and gets `each`
            o.flak = p.length() >= 6 ? AiMax(0, AiMin(AiMax(1, Global::LaneFlak::MaxFlak), int(parseInt(p[5])))) : o.each;
            if (o.each + o.flak <= 0) return true;
            owedTo.insertLast(o);
            Log("team " + from + " asks for " + (2 * o.each + o.flak) + " squad utility (" + o.flak + " flak, request " + tok + ")");
            return true;
        }
        if (verb == "cancel") {
            const int at = FindOwed(from, tok);
            if (at >= 0) {
                Log("utility for team " + from + " cancelled (" + owedTo[at].given + " given; the rest stays ours)");
                UnholdAll(owedTo[at].names);
                owedTo.removeAt(uint(at));
            }
            return true;
        }
        const int i = FindToken(tok);
        if (i < 0) return true;
        Order@ o = orders[i];
        if (verb == "offer" && o.state == 1) {
            if (o.offerTeam.find(from) < 0) { o.offerTeam.insertLast(from); o.offerVehicle.insertLast(p.length() >= 4 && p[3] == "1"); }
            return true;
        }
        if (verb == "sent" && p.length() >= 4) {
            const int id = int(parseInt(p[3]));
            if (incoming.find(id) < 0) { incoming.insertLast(id); incomingSquad.insertLast(o.squad); incomingAt.insertLast(ai.frame); }
            // the hand-over may already have landed: put it in the squad now
            CCircuitUnit@ u = ai.GetTeamUnit(id);
            if (u !is null) Admit(u);
            return true;
        }
        return true;
    }

    void Load() {
        array<string>@ keys = savedCap.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            int64 cap = -1;
            CCircuitDef@ d = ai.GetCircuitDef(keys[i]);
            if (savedCap.get(keys[i], cap) && d !is null) d.maxThisUnit = int(cap);
        }
        savedCap.deleteAll(); held.deleteAll();
        orders.resize(0); incoming.resize(0); incomingSquad.resize(0); incomingAt.resize(0); owedTo.resize(0);
    }
}
