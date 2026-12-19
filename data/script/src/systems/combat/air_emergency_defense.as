// Air emergency defense (owner, 2026-11-12).
//
// AIR side: while AirBaseResponse has a base contact (its gunship "emergency"),
// Announce() broadcasts "airemg|on|x|z" (on start, when the spot moves, every
// RefreshSeconds) and "airemg|off" when the contact ends.
//
// FRONT side: each FRONT keeps one emergency per AIR team. When a new one
// starts (or the spot jumps more than AirEmergencyDefenseNewSite), the
// AirEmergencyDefenseFronts FRONTs whose start positions are nearest the spot
// take it (the same roster and ranking on every FRONT, ties to the lower team
// id). Their non-spam T1/T2 land labs make one fast-defense unit per ask
// (FactoryMakeTask, before every other FRONT provider); the units join the
// emergency's squad (since 2026-12-07 a battlegroup, see Battlegroup below; it was
// a CRouteTask patrol between a point AirEmergencyDefenseApproach short of the
// spot and the spot). When the emergency ends the labs fall back to their normal providers
// on their next ask (each recruit is one unit, nothing is aborted) and the
// squad keeps patrolling the spot. A later emergency near a standing squad
// reuses that squad.
//
// Cost: no per-frame work and no tick. Messages: one per AIR per
// RefreshSeconds while a contact lasts. FRONT work is O(emergencies + squads)
// per factory/military ask, both bounded (AIR teams, MaxSquads).
// Null safety: every unit, def, task and roster entry is checked at use; a
// role switch away from FRONT stops production at once (the role check is per
// ask) and leaves the squads patrolling; a lost factory's owed count is pruned.
//
// T3 response (owner, 2026-11-24; AirEmergencyDefenseT3*). An answering AI's
// finished land T3 gantries build Razorbacks / Demons / Praetorians
// (GantryMakeTask, before the gantry's normal providers) for the squad. TECH
// answers as well: every TECH with a finished gantry whose start is within
// AirEmergencyDefenseTechRadius of the spot (TechTakes) sends its standing heavy
// T3s once (SendHeavies, at most AirEmergencyDefenseTechHeavyLimit, nearest first: Thor, Titan, Juggernaut, Sol Invictus not already in a
// squad, a heavy delivery, a retreat or a player order; held heavy-wave members leave the wave) and
// keeps them, and the gantry products, on patrol like FRONT squads. TECH has no
// hand-off: it never sends "airemg|pass". Heavies are tracked by id from
// Military::AiUnitAdded (bounded by the heavies alive), so sending is O(heavies)
// once per answered emergency.
//
// Release (owner, 2026-12-02; AirEmergencyDefenseReleaseSeconds): every unit is
// released AirEmergencyDefenseReleaseSeconds after it was assigned to a squad
// (joinedAt, set when it joins; a reused squad keeps its members' times). It
// leaves the squad and gets its task from Military::AiMakeTask, the normal army
// chain (the native default when that gives none). `released` keeps it from
// rejoining through its lab's owed count; SendHeavies clears it for a TECH heavy
// a later emergency sends again. Cost: ReleaseDue runs in Tick (every
// ReportSampleSeconds), O(assigned units), only while any unit is assigned.
//
// Battlegroup (owner, 2026-12-07; AirEmergencyDefenseTemplate): each squad is a
// native battle squad (control/group/BattleSquads.h) in Brush Guard site defense
// (BattleSquadDefense mode 2) on the spot, so the response seeks, brushes, peels
// and repairs as one group instead of a move-and-patrol route. The squad holds at
// its rally until launched (a big attack: assembled or GroupMaxWaitSeconds; a small
// one: at once). Members still leave one by one on the release clock
// (BattleSquadRemove). Script keeps who answers, what the labs build, the report,
// reuse and release; the native squad owns the members' orders.
// Tank masses (owner, 2026-12-07; AirEmergencyDefenseTakeTankMass): an answering
// FRONT's open FrontTankMass batch gives its gathered units to the squad, its
// unstarted recruits are cancelled and it closes (TakeBatch); only the game opener
// batch keeps its lab Busy. Cost: O(batch members + recruits) once per answer.
namespace AirEmergencyDefense {
    const string MSG = "airemg";
    const int RefreshSeconds = 3;

    bool IsTech() { return Global::AISettings::Role == AiRole::TECH; }
    string Tag() { return IsTech() ? "[TECH][AirEmergency]" : "[FRONT][AirEmergency]"; }
    bool T3Enabled() { return Global::RoleSettings::Front::AirEmergencyDefenseT3; }
    // The roles that answer an emergency: FRONT, and TECH when the T3 response is on.
    bool Answers() { return Global::AISettings::Role == AiRole::FRONT || (IsTech() && T3Enabled()); }

    /************************************************************************
     AIR side
     ************************************************************************/
    bool announced = false;
    AIFloat3 announcedAt(-1.0f, 0.0f, -1.0f);
    int announcedFrame = -100000;

    void Announce(bool contact, const AIFloat3 &in site)
    {
        if (Global::AISettings::Role != AiRole::AIR) return;
        if (!contact) {
            if (!announced) return;
            announced = false;
            AiSendMessage(MSG + "|off");
            GenericHelpers::LogUtil("[AIR][AirEmergency] over: FRONT defense told", 1);
            return;
        }
        if (site.x < 0.0f) return;
        const bool moved = !announced || MapHelpers::SqDist(site, announcedAt)
            > Global::RoleSettings::Front::AirEmergencyDefenseRerouteDistance * Global::RoleSettings::Front::AirEmergencyDefenseRerouteDistance;
        if (!moved && ai.frame - announcedFrame < RefreshSeconds * SECOND) return;
        if (!announced) GenericHelpers::LogUtil("[AIR][AirEmergency] on at (" + int(site.x) + "," + int(site.z) + "): FRONT defense called", 1);
        announced = true; announcedAt = site; announcedFrame = ai.frame;
        AiSendMessage(MSG + "|on|" + int(site.x) + "|" + int(site.z));
    }

    /************************************************************************
     FRONT side
     ************************************************************************/
    class Emergency {
        int airTeam = -1;
        int serial = 0;
        AIFloat3 site;
        int lastOn = -100000;
        bool mine = false;
        bool over = false;
        int started = -1;          // owner 2026-11-14: this FRONT stops after TimeoutSeconds of constant emergency
        bool timedOut = false;
        // owner 2026-11-14: FRONTs that cannot reach the spot pass it on; every FRONT
        // re-ranks without them, so the next nearest takes it (same list on every FRONT)
        array<int> passed;
        dictionary reach;          // unit def name -> bool, from this FRONT's labs to the spot (static, once per def)
        bool handedOver = false;   // this FRONT passed it on
    }
    // Cooldown zones (owner 2026-11-14): after this FRONT's response ends (or times
    // out), it ignores new emergencies within CooldownRadius of the spot for
    // CooldownSeconds. At most one zone per answered emergency, pruned on read.
    class Cooldown { AIFloat3 site; int until = -1; }
    array<Cooldown@> cooldowns;
    void AddCooldown(const AIFloat3 &in site)
    {
        const int until = ai.frame + AiMax(0, Global::RoleSettings::Front::AirEmergencyDefenseCooldownSeconds) * SECOND;
        const float r = Global::RoleSettings::Front::AirEmergencyDefenseCooldownRadius;
        for (uint i = 0; i < cooldowns.length(); ++i)
            if (MapHelpers::SqDist(cooldowns[i].site, site) <= r * r * 0.25f) { cooldowns[i].until = AiMax(cooldowns[i].until, until); return; }
        Cooldown@ c = Cooldown(); c.site = site; c.until = until;
        cooldowns.insertLast(c);
    }
    // seconds of cooldown left at site, 0 when none
    int CoolingFor(const AIFloat3 &in site)
    {
        int left = 0;
        const float r = Global::RoleSettings::Front::AirEmergencyDefenseCooldownRadius;
        for (int i = int(cooldowns.length()) - 1; i >= 0; --i) {
            if (cooldowns[i].until <= ai.frame) { cooldowns.removeAt(i); continue; }
            if (MapHelpers::SqDist(cooldowns[i].site, site) <= r * r) left = AiMax(left, (cooldowns[i].until - ai.frame) / SECOND);
        }
        return left;
    }
    class Squad {
        int serial = 0;
        AIFloat3 site;
        int bsq = -1;              // owner 2026-12-07: its native battle squad, -1 none yet (or gone)
        bool launched = false;     // the battle squad holds at its rally until launched
        array<int> members;
        bool patrolOnly = false;   // its emergency ended: the squad keeps guarding the spot
        // defense report (owner 2026-11-12), reset for each emergency the squad answers
        int airTeam = -1;
        int startFrame = -1, endFrame = -1, firstArrival = -1, lastReport = -100000;
        int joined = 0, lost = 0, arrived = 0;
        float enemyStart = -1.0f, enemyPeak = 0.0f, enemyNow = 0.0f;
        bool finalDone = true;
        // owner 2026-11-12: big attacks get groups, not a trickle. The battle squad is created
        // held at `rallyAt` (toward home) and launched once the group is assembled.
        AIFloat3 rallyAt(-1.0f, 0.0f, -1.0f);
        int waitSince = -1;
        int groups = 0;
    }
    // Report sampling (CheckOrphaned, every 30 frames, throttled to ReportSampleSeconds):
    // O(squads * (members + ground contacts)), only while a squad is reporting.
    const int ReportSampleSeconds = 2;
    const int ReportEverySeconds = 10;
    const int ReportAfterSeconds = 60;       // keeps sampling this long after the emergency ends
    const float ReportArriveRadius = 600.0f; // a member this near the spot counts as there
    const float ReportEnemyRadius = 800.0f;  // enemy ground metal this near the spot
    int reportSampled = -100000;
    dictionary emergencies;        // AIR team id string -> Emergency@
    array<Squad@> squads;
    dictionary owed;               // factory id string -> squad serial
    dictionary owedCount;          // factory id string -> recruits still to come
    dictionary turn;               // factory id string -> next index into AirEmergencyDefenseUnits
    dictionary memberOf;           // unit id string -> squad serial
    dictionary joinedAt;           // unit id string -> frame it was assigned (release clock, owner 2026-12-02)
    dictionary released;           // unit id string -> true: released to normal control, never rejoins by itself
    int nextSerial = 1;
    bool templateWarned = false;

    // dictionary numbers are int64 (an int out-argument can read garbage, as-dictionary-int64)
    int DictInt(dictionary@ d, const string &in key, int fallback)
    {
        int64 v = 0;
        return d.get(key, v) ? int(v) : fallback;
    }

    int ReleaseFrames() { return AiMax(0, Global::RoleSettings::Front::AirEmergencyDefenseReleaseSeconds) * SECOND; }

    // The squad's battle squad, if it still exists natively (a launched squad whose members all
    // died is dropped by the native update; the next member creates a new one).
    bool BattleAlive(Squad@ s)
    {
        if (s is null || s.bsq < 0) return false;
        if (aiMilitaryMgr.BattleSquadSize(s.bsq) >= 0) return true;
        s.bsq = -1; s.launched = false;
        return false;
    }

    // Take one unit out of its emergency squad's bookkeeping and the native battle squad.
    // Returns the squad it was in (null when none).
    // The squad a member belongs to: by its serial, else by its battle squad. O(squads).
    Squad@ SquadOfMember(CCircuitUnit@ u, const string &in ukey)
    {
        const int serial = DictInt(memberOf, ukey, -1);
        Squad@ s = serial >= 0 ? SquadBySerial(serial) : null;
        if (s !is null) return s;
        const int bsq = aiMilitaryMgr.BattleSquadOf(u.id);
        if (bsq < 0) return null;
        for (uint i = 0; i < squads.length(); ++i)
            if (squads[i] !is null && squads[i].bsq == bsq) return squads[i];
        return null;
    }

    Squad@ Forget(CCircuitUnit@ u, const string &in ukey)
    {
        Squad@ s = SquadOfMember(u, ukey);
        memberOf.delete(ukey);
        joinedAt.delete(ukey);
        if (s is null) return null;
        const int k = s.members.find(u.id);
        if (k >= 0) s.members.removeAt(k);
        if (BattleAlive(s) && aiMilitaryMgr.BattleSquadOf(u.id) == s.bsq) aiMilitaryMgr.BattleSquadRemove(s.bsq, u);
        return s;
    }

    // Is this unit a member of one of our emergency squads? O(1).
    bool Owns(CCircuitUnit@ u) { return u !is null && memberOf.exists("" + u.id); }

    // DefensiveGroups (Commander Intercept) takes a member: it leaves the squad for good.
    void Detach(CCircuitUnit@ u)
    {
        if (u is null) return;
        const string ukey = "" + u.id;
        Forget(u, ukey);
        released.set(ukey, true);
    }

    // Hand one squad member back to normal army control (owner 2026-12-02).
    // A member away on another task (retreat, player order) is only marked: its next
    // task ask goes through the normal chain, nothing pulls it out of the retreat.
    // A member the normal chain has no task for stays in the squad, its clock restarted.
    bool Release(CCircuitUnit@ u, const string &in ukey)
    {
        Squad@ s = SquadOfMember(u, ukey);
        IUnitTask@ t = u.task;
        const bool onSquad = s !is null && BattleAlive(s) && aiMilitaryMgr.BattleSquadOf(u.id) == s.bsq
            && t !is null && !t.IsExternalControlled() && t.GetType() != int(Task::Type::PLAYER)
            && t.GetType() != int(Task::Type::RETREAT);
        Forget(u, ukey);
        released.set(ukey, true);
        if (!onSquad) return true;
        IUnitTask@ normal = Military::AiMakeTask(u);
        if (normal is null) @normal = aiMilitaryMgr.DefaultMakeTask(u);
        if (normal !is null && aiMilitaryMgr.TransferUnit(u, normal)) return true;
        // nothing else for it: back into the squad, the clock restarts
        released.delete(ukey);
        if (s !is null) AddMember(s, u, false);
        return false;
    }

    // Tick: release every member assigned ReleaseSeconds ago or more. O(assigned units).
    void ReleaseDue()
    {
        const int after = ReleaseFrames();
        if (after <= 0 || joinedAt.getSize() == 0) return;
        int n = 0, kept = 0;
        string ids = "";
        array<string>@ keys = joinedAt.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            const int at = DictInt(joinedAt, keys[i], -1);
            if (at < 0) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null || u.circuitDef is null || !memberOf.exists(keys[i])) { joinedAt.delete(keys[i]); continue; }
            if (ai.frame - at < after) continue;
            if (Release(u, keys[i])) { ++n; if (n <= 6) ids += (ids == "" ? "" : ", ") + u.circuitDef.GetName() + " " + u.id; }
            else ++kept;
        }
        if (n > 0 || kept > 0)
            GenericHelpers::LogUtil(Tag() + " released " + n + " unit(s) to normal army control after "
                + after / SECOND + " s in an emergency squad" + (ids == "" ? "" : ": " + ids + (n > 6 ? ", ..." : ""))
                + (kept > 0 ? "; " + kept + " got no normal task and stay in the squad" : ""), 1);
        // forget released ids of dead units (bounded by the units released)
        if (released.getSize() > 64) {
            array<string>@ r = released.getKeys();
            for (uint i = 0; i < r.length(); ++i)
                if (ai.GetTeamUnit(parseInt(r[i])) is null) released.delete(r[i]);
        }
    }

    bool Enabled() { return Global::RoleSettings::Front::AirEmergencyDefense; }
    int EndFrames() { return AiMax(1, Global::RoleSettings::Front::AirEmergencyDefenseEndSeconds) * SECOND; }

    // Ends an emergency whose AIR has gone quiet (lazy: read on every ask).
    bool Live(Emergency@ e)
    {
        if (e is null) return false;
        if (!e.over && ai.frame - e.lastOn >= EndFrames()) {
            e.over = true;
            if (e.mine) {
                Squad@ s = SquadBySerial(e.serial);
                if (s !is null) { s.patrolOnly = true; if (s.endFrame < 0) s.endFrame = ai.frame; }
                AddCooldown(e.site);   // counted from the end, also after a timeout
                if (!e.timedOut)
                    GenericHelpers::LogUtil(Tag() + " AIR team " + e.airTeam + " emergency " + e.serial
                        + " over: labs back to normal, squad " + (s is null ? 0 : int(s.members.length()))
                        + " units left on patrol at (" + int(e.site.x) + "," + int(e.site.z) + "), cooldown "
                        + Global::RoleSettings::Front::AirEmergencyDefenseCooldownSeconds + " s", 1);
            }
        }
        // a constant emergency: this FRONT stops sending after TimeoutSeconds; the squad stays on patrol
        if (!e.over && e.mine && !e.timedOut && e.started >= 0
            && ai.frame - e.started >= AiMax(1, Global::RoleSettings::Front::AirEmergencyDefenseTimeoutSeconds) * SECOND) {
            e.timedOut = true;
            Squad@ s = SquadBySerial(e.serial);
            if (s !is null) { s.patrolOnly = true; if (s.endFrame < 0) s.endFrame = ai.frame; }
            GenericHelpers::LogUtil(Tag() + " AIR team " + e.airTeam + " emergency " + e.serial
                + " timed out after " + (ai.frame - e.started) / SECOND + " s: labs back to normal, squad "
                + (s is null ? 0 : int(s.members.length())) + " units left on patrol at (" + int(e.site.x) + "," + int(e.site.z)
                + "); no new response here until " + Global::RoleSettings::Front::AirEmergencyDefenseCooldownSeconds
                + " s after it ends", 1);
        }
        return !e.over;
    }

    Emergency@ EmergencyBySerial(int serial)
    {
        array<string>@ keys = emergencies.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            Emergency@ e = null;
            if (emergencies.get(keys[i], @e) && e !is null && e.serial == serial) return e;
        }
        return null;
    }

    Squad@ SquadBySerial(int serial)
    {
        for (uint i = 0; i < squads.length(); ++i)
            if (squads[i] !is null && squads[i].serial == serial) return squads[i];
        return null;
    }

    // Is this FRONT among the nearest AirEmergencyDefenseFronts FRONT starts to the spot?
    bool Nearest(const AIFloat3 &in site, string &out picked, const array<int> &in excluded)
    {
        picked = "";
        if (Global::AISettings::Role != AiRole::FRONT) return false;
        array<int> teams;
        array<float> dists;
        // Owner 2026-12-08 (water/mountain reach): FRONTs rank by land route length from their start
        // (LandRoute), and a FRONT cut off by water or cliffs, or whose route takes over
        // DefensiveGroups::ResponseMaxTravelSeconds, is left out here instead of answering and passing it on.
        // The CanHelp/pass hand-off stays as the per-lab check. Same inputs on every FRONT (roster starts in
        // whole elmos, the spot from the message), so every FRONT ranks alike. O(FRONTs) cached route lookups.
        const array<string>@ names = @Global::RoleSettings::Front::AirEmergencyDefenseUnits;
        const int maxSeconds = Global::DefensiveGroups::ResponseMaxTravelSeconds;
        const float fallback = Global::DefensiveGroups::ResponseFallbackSpeed;
        float seatRank = 0.0f; string why, pruned;
        if (LandRoute::Seat(Global::Map::StartPos, Global::AISettings::StartFactory, site, names, maxSeconds, fallback, seatRank, why)) {
            teams.insertLast(ai.teamId); dists.insertLast(seatRank);
        } else {
            pruned = "" + ai.teamId + " (" + why + ")";
        }
        array<Team::Roster::Entry@>@ fronts = Team::Roster::WithRole(AiRole::FRONT);
        for (uint i = 0; fronts !is null && i < fronts.length(); ++i) {
            Team::Roster::Entry@ e = fronts[i];
            if (e is null || e.teamId == ai.teamId || teams.find(e.teamId) >= 0 || excluded.find(e.teamId) >= 0) continue;
            if (!TeamEconomy::Alive(e.teamId)) continue;
            // owner 2026-12-05 (Darkside): a FRONT the edge lanes judged dead (commander lost, income under 40
            // for minutes) still has engine income from its last mex; it took one of the two answer slots
            // ("nearest FRONTs 14,13") after it died, so only one live FRONT answered
            if (EdgeLanes::deadFrame.exists("" + e.teamId)) continue;
            if (!LandRoute::Seat(e.startPos, e.startFactory, site, names, maxSeconds, fallback, seatRank, why)) {
                pruned += (pruned == "" ? "" : ", ") + e.teamId + " (" + why + ")";
                continue;
            }
            teams.insertLast(e.teamId); dists.insertLast(seatRank);
        }
        // a left-out FRONT (teams[0] is not this one) is never among the picked
        const bool listed = teams.length() > 0 && teams[0] == ai.teamId;
        int rank = listed ? 0 : 1000000;
        for (uint i = 1; listed && i < teams.length(); ++i)
            if (dists[i] < dists[0] || (dists[i] == dists[0] && teams[i] < ai.teamId)) ++rank;
        // the picked teams, for the log (selection sort over at most 16 allies)
        array<bool> used(teams.length(), false);
        const int want = AiMax(1, Global::RoleSettings::Front::AirEmergencyDefenseFronts);
        for (int n = 0; n < want && n < int(teams.length()); ++n) {
            int best = -1;
            for (uint i = 0; i < teams.length(); ++i) {
                if (used[i]) continue;
                if (best < 0 || dists[i] < dists[best] || (dists[i] == dists[best] && teams[i] < teams[best])) best = int(i);
            }
            if (best < 0) break;
            used[best] = true;
            picked += (picked == "" ? "" : ",") + teams[best];
        }
        if (picked == "") picked = "none";
        if (pruned != "") picked += " (skipped: " + pruned + ")";
        return rank < want;
    }

    // This FRONT was picked (first, or after another FRONT passed): answer, or pass
    // it on when it is cooling down here or none of its labs' units can reach the spot.
    void Answer(Emergency@ e, const string &in takeover)
    {
        const int cooling = CoolingFor(e.site);
        // cooling down: sit this one out, no hand-off (handing it on made the answer hop across
        // every FRONT on repeat scout pokes: 84 hand-offs in one Flats and Forests game)
        if (cooling > 0) {
            e.mine = false; e.handedOver = true;
            GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + (IsTech() ? ": this TECH" : ": this FRONT") + " is cooling down here ("
                + cooling + " s left), not answering", 1);
            return;
        }
        string why;
        if (IsTech()) { TechAnswer(e, takeover); return; }
        if (!CanHelp(e, why)) { Decline(e, why); return; }
        GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + ": this FRONT's labs switch to fast defense"
            + (takeover == "" ? "" : " (" + takeover + ")") + "; " + why
            + (T3Enabled() && StandingGantries() > 0 ? "; " + StandingGantries() + " T3 gantry(s) build the T3 response" : ""), 1);
        Squad@ s = Join(e);
        if (s !is null) TakeBatch(e, s);
    }

    // Owner 2026-12-07 (Pawn Retreat: every answering lab was held by an open tank-mass batch and sent
    // nothing): this FRONT's open FrontTankMass batch gives its gathered units to the squad, its
    // unstarted recruits are cancelled and it closes, so its lab builds the response from its next ask.
    // The game opener batch is left alone. O(batch members + recruits), at most once per batch.
    void TakeBatch(Emergency@ e, Squad@ s)
    {
        if (!Global::RoleSettings::Front::AirEmergencyDefenseTakeTankMass || e is null || s is null) return;
        if (FrontOpener::closed || !FrontOpener::mass) return;
        CCircuitUnit@ lab = ai.GetTeamUnit(FrontOpener::factoryId);
        if (lab !is null && !EmergencyLab(lab)) return;   // the edge lab and retiring labs keep their own work
        // a T2 mass with its escort wave (FrontWaveEscort) is a gathering T2 squad: it keeps its lab, as before
        for (uint i = 0; i < FrontWaveEscort::waves.length(); ++i) {
            FrontWaveEscort::Wave@ w = FrontWaveEscort::waves[i];
            if (w !is null && w.factoryId == FrontOpener::factoryId && int(w.tanks.length()) < w.expected) return;
        }
        array<CCircuitUnit@> ready;
        int skipped = 0;
        for (uint i = 0; i < FrontOpener::members.length(); ++i) {
            if (FrontOpener::departed[i]) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(FrontOpener::members[i]);
            if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f) continue;
            IUnitTask@ t = u.task;
            if (t !is null && (t.IsExternalControlled() || t.GetType() == int(Task::Type::PLAYER)
                || t.GetType() == int(Task::Type::RETREAT))) { ++skipped; continue; }
            if (!aiTerrainMgr.CanReachAt(u, e.site, 250.0f)) { ++skipped; continue; }
            ready.insertLast(u);
        }
        int handed = 0;
        string names = "";
        for (uint i = 0; i < ready.length(); ++i) {
            CCircuitUnit@ u = ready[i];
            IUnitTask@ task = AddMember(s, u, true);
            if (task is null) continue;
            if (u.task !is task) aiMilitaryMgr.TransferUnit(u, task);
            ++handed;
            if (handed <= 6) names += (names == "" ? "" : ", ") + u.circuitDef.GetName() + " " + u.id;
        }
        const int cancelled = FrontOpener::HandOver();
        GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + ": tank-mass batch at lab " + FrontOpener::factoryId
            + " handed over: " + handed + " gathered unit(s) join squad " + s.serial + (names == "" ? "" : " (" + names
            + (handed > 6 ? ", ..." : "") + ")") + ", " + cancelled + " unstarted recruit(s) cancelled"
            + (skipped > 0 ? ", " + skipped + " kept back (retreat, player order or cannot reach)" : ""), 1);
    }

    /************************************************************************
     T3 response (owner, 2026-11-24)
     ************************************************************************/
    dictionary heavyIds;   // unit id string -> true: our standing heavy T3s (TECH), from Military::AiUnitAdded

    bool StandingGantry(CCircuitUnit@ f)
    {
        return f !is null && f.circuitDef !is null && !Lifecycle::IsRetiring(f) && f.GetBuildProgress() >= 1.0f
            && UnitHelpers::IsGantryLab(f.circuitDef.GetName());
    }

    // finished T3 gantries (land or water) of this AI: O(factories)
    int StandingGantries()
    {
        int n = 0;
        for (uint i = 0; i < Factory::factoryList.length(); ++i)
            if (StandingGantry(Factory::factoryList[i])) ++n;
        return n;
    }

    // TECH: answer when a gantry stands and the spot is near enough to this TECH's start.
    bool TechTakes(const AIFloat3 &in site, string &out why)
    {
        why = "";
        if (!IsTech() || !T3Enabled()) return false;
        const int gantries = StandingGantries();
        if (gantries == 0) { why = "no finished T3 gantry"; return false; }
        const float r = Global::RoleSettings::Front::AirEmergencyDefenseTechRadius;
        const float d = sqrt(MapHelpers::SqDist(site, Global::Map::StartPos));
        if (r > 0.0f && d > r) { why = "spot " + int(d) + " elmo from our start (over " + int(r) + ")"; return false; }
        why = gantries + " T3 gantry(s), spot " + int(d) + " elmo from our start";
        return true;
    }

    void TechAnswer(Emergency@ e, const string &in takeover)
    {
        Squad@ s = Join(e);
        if (s is null) return;
        const int sent = SendHeavies(e, s);
        GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + ": this TECH answers"
            + (takeover == "" ? "" : " (" + takeover + ")") + "; " + sent + " heavy T3(s) sent, "
            + StandingGantries() + " gantry(s) build the T3 response", 1);
    }

    // Military::AiUnitAdded (every role; only TECH records)
    void UnitAdded(CCircuitUnit@ u)
    {
        if (!IsTech() || u is null || u.circuitDef is null) return;
        if (Global::RoleSettings::Front::AirEmergencyDefenseTechHeavies.find(u.circuitDef.GetName()) >= 0)
            heavyIds.set("" + u.id, true);
    }

    // A heavy another owner holds right now, or that must not be pulled.
    string HeavyBusy(CCircuitUnit@ u)
    {
        IUnitTask@ t = u.task;
        if (t !is null && (t.IsExternalControlled() || t.GetType() == int(Task::Type::PLAYER))) return "player order";
        if (t !is null && t.GetType() == int(Task::Type::RETREAT)) return "retreating";
        if (TechHeavyDelivery::deliveries.exists("" + u.id)) return "heavy delivery";
        // owner 2026-11-30 (All That Glitters): a held or launched battle squad keeps its heavies; taking
        // the Titan broke a T3 artillery squad and sent its radar, jammer and flak home
        if (aiMilitaryMgr.BattleSquadOf(u.id) >= 0) return "battle squad";
        return "";
    }

    // Send this TECH's standing heavies (not in a squad yet) to the squad, once per answer:
    // at most AirEmergencyDefenseTechHeavyLimit per emergency (owner 2026-11-24: 1), nearest to the spot first.
    int SendHeavies(Emergency@ e, Squad@ s)
    {
        const int limit = Global::RoleSettings::Front::AirEmergencyDefenseTechHeavyLimit;
        if (heavyIds.getSize() == 0 || limit == 0) return 0;
        int sent = 0, skipped = 0, spare = 0;
        string skips = "";
        array<CCircuitUnit@> ready;
        array<float> dist;
        array<string>@ keys = heavyIds.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null || u.circuitDef is null) { heavyIds.delete(keys[i]); continue; }
            if (memberOf.exists(keys[i])) continue;   // already patrolling an emergency spot: stays there
            string why = HeavyBusy(u);
            CCircuitDef@ hd = ai.GetCircuitDef(u.circuitDef.GetName());   // CanTraverse takes a non-const def
            if (why == "" && (hd is null || !aiTerrainMgr.CanTraverse(hd, u.GetPos(ai.frame), e.site))) why = "cannot reach";
            if (why != "") { ++skipped; if (skipped <= 4) skips += (skips == "" ? "" : ", ") + u.circuitDef.GetName() + " " + u.id + " " + why; continue; }
            ready.insertLast(u); dist.insertLast(MapHelpers::SqDist(u.GetPos(ai.frame), e.site));
        }
        // nearest first: selection over the free heavies (bounded by the heavies alive)
        array<bool> used(ready.length(), false);
        for (uint n = 0; n < ready.length(); ++n) {
            int best = -1;
            for (uint i = 0; i < ready.length(); ++i)
                if (!used[i] && (best < 0 || dist[i] < dist[best])) best = int(i);
            if (best < 0) break;
            used[best] = true;
            if (limit > 0 && sent >= limit) { ++spare; continue; }
            CCircuitUnit@ u = ready[best];
            released.delete("" + u.id);   // a heavy released earlier, sent again by this emergency
            joinedAt.set("" + u.id, ai.frame);
            IUnitTask@ task = AddMember(s, u, true);
            if (task is null) { joinedAt.delete("" + u.id); released.set("" + u.id, true); continue; }
            if (u.task !is task && !aiMilitaryMgr.TransferUnit(u, task)) { Forget(u, "" + u.id); continue; }
            // a heavy held for a heavy wave leaves the wave: the wave stops waiting for it
            // (HeavyWave::UnitRemoved lowers the power the gather waits for; no-op for non-members)
            HeavyWave::UnitRemoved(u);
            ++sent;
            GenericHelpers::LogUtil(Tag() + " squad " + s.serial + ": heavy " + u.circuitDef.GetName() + " " + u.id
                + " sent to (" + int(e.site.x) + "," + int(e.site.z) + ") (" + s.members.length() + ")", 1);
        }
        if (skipped > 0 || spare > 0)
            GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + ": " + spare + " free heavy(s) stay (limit " + limit + ")"
                + (skipped > 0 ? ", " + skipped + " kept back: " + skips : ""), 1);
        return sent;
    }

    // Factory::AiMakeTask (FRONT and TECH, before the gantry's normal providers): a T3 recruit, or null.
    IUnitTask@ GantryMakeTask(CCircuitUnit@ f)
    {
        if (!Enabled() || !T3Enabled() || !Answers() || emergencies.getSize() == 0) return null;
        if (!StandingGantry(f)) return null;
        Emergency@ e = ActiveFor(f.GetPos(ai.frame));
        if (e is null) return null;
        const array<string>@ names = @Global::RoleSettings::Front::AirEmergencyDefenseT3Units;
        CCircuitDef@ def = null;
        for (uint n = 0; n < names.length() && def is null; ++n) {
            CCircuitDef@ d = ai.GetCircuitDef(names[n]);
            if (d is null || !f.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame)) continue;
            if (!Reachable(e, f, d)) continue;
            @def = d;
        }
        if (def is null) return null;
        if (Join(e) is null) return null;
        IUnitTask@ task = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH,
            def, f.GetPos(ai.frame), 64.f), true);
        if (task is null) return null;
        const string key = "" + f.id;
        const int count = DictInt(owed, key, -1) == e.serial ? AiMax(0, DictInt(owedCount, key, 0)) : 0;
        owed.set(key, e.serial); owedCount.set(key, count + 1);
        GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + ": gantry " + f.circuitDef.GetName() + " " + f.id
            + " makes " + def.GetName(), 1);
        return task;
    }

    // Stop answering and tell every FRONT; the next nearest one takes it.
    void Decline(Emergency@ e, const string &in why)
    {
        e.mine = false; e.handedOver = true;
        if (e.passed.find(ai.teamId) < 0) e.passed.insertLast(ai.teamId);
        Squad@ s = SquadBySerial(e.serial);
        if (s !is null) { s.patrolOnly = true; if (s.endFrame < 0) s.endFrame = ai.frame; }
        if (!IsTech()) AiSendMessage(MSG + "|pass|" + e.airTeam + "|" + int(e.site.x) + "|" + int(e.site.z));   // FRONT hand-off only
        GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + " at (" + int(e.site.x) + "," + int(e.site.z)
            + (IsTech() ? ") dropped: " : ") passed on: ") + why + (s is null ? "" : "; squad " + s.members.length() + " units left on patrol"), 1);
    }

    // airemg|pass|<air team>|x|z from a FRONT that cannot answer
    void Passed(const array<string>@ p, int fromTeamId)
    {
        if (p.length() < 5) return;
        Emergency@ e = null;
        if (!emergencies.get(p[2], @e) || e is null || !Live(e)) return;
        const AIFloat3 site(float(parseInt(p[3])), 0.0f, float(parseInt(p[4])));
        const float far = Global::RoleSettings::Front::AirEmergencyDefenseNewSite;
        if (MapHelpers::SqDist(site, e.site) > far * far) return;   // an older spot of that AIR
        if (e.passed.find(fromTeamId) < 0) e.passed.insertLast(fromTeamId);
        if (fromTeamId == ai.teamId || e.mine || e.handedOver || e.timedOut) return;
        string picked;
        if (!Nearest(e.site, picked, e.passed)) return;
        e.mine = true; e.started = ai.frame;
        Answer(e, "team " + fromTeamId + " passed it on; nearest now " + picked);
    }

    // Can a fast-defense unit from one of this FRONT's labs get to the spot?
    // Static movement-area test per unit def (cached on the emergency): the spot,
    // or a point ReachRadius around it, in the same area as the lab. O(labs x
    // defs x 9) area lookups once per emergency, no path query.
    const float ReachRadius = 300.0f;
    bool Reachable(Emergency@ e, CCircuitUnit@ lab, CCircuitDef@ d)
    {
        bool ok = false;
        if (e.reach.get(d.GetName(), ok)) return ok;
        const AIFloat3 from = lab.GetPos(ai.frame);
        ok = aiTerrainMgr.CanTraverse(d, from, e.site);
        for (int k = 0; k < 8 && !ok; ++k) {
            const float a = float(k) * 0.785398f;
            AIFloat3 p = e.site;
            p.x = AiMax(16.0f, AiMin(float(AiTerrainWidth()) - 16.0f, p.x + cos(a) * ReachRadius));
            p.z = AiMax(16.0f, AiMin(float(AiTerrainHeight()) - 16.0f, p.z + sin(a) * ReachRadius));
            ok = aiTerrainMgr.CanTraverse(d, from, p);
        }
        e.reach.set(d.GetName(), ok);
        return ok;
    }

    bool EmergencyLab(CCircuitUnit@ f)
    {
        if (f is null || f.circuitDef is null || Lifecycle::IsRetiring(f) || EdgeLanes::IsEdgeLab(f)) return false;
        const string n = f.circuitDef.GetName();
        return UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT1VehicleLab(n) || UnitHelpers::IsT2BotLab(n) || UnitHelpers::IsT2VehicleLab(n);
    }

    bool CanHelp(Emergency@ e, string &out why)
    {
        const array<string>@ names = @Global::RoleSettings::Front::AirEmergencyDefenseUnits;
        int labs = 0, cant = 0;
        string ok = "";
        for (uint i = 0; i < Factory::factoryList.length(); ++i) {
            CCircuitUnit@ f = Factory::factoryList[i];
            if (!EmergencyLab(f)) continue;
            bool any = false, buildable = false;
            for (uint n = 0; n < names.length() && !any; ++n) {
                CCircuitDef@ d = ai.GetCircuitDef(names[n]);
                if (d is null || !f.circuitDef.CanBuild(d)) continue;
                buildable = true;
                any = Reachable(e, f, d);
            }
            if (!buildable) continue;
            ++labs;
            if (any) ok += (ok == "" ? "" : ",") + f.circuitDef.GetName(); else ++cant;
        }
        if (labs == 0) { why = "no T1/T2 land lab"; return false; }
        if (ok == "") { why = "no unit from its " + labs + " lab(s) can reach the spot"; return false; }
        why = "reach from " + ok + (cant > 0 ? " (" + cant + " lab(s) cannot reach)" : "");
        return true;
    }

    bool HandleMessage(const string &in msg, int fromTeamId)
    {
        array<string>@ p = msg.split("|");
        if (p.length() < 2 || p[0] != MSG) return false;
        if (!Enabled() || !Answers()) return true;
        if (p[1] == "pass") { if (!IsTech()) Passed(p, fromTeamId); return true; }
        const string key = "" + fromTeamId;
        Emergency@ e = null;
        emergencies.get(key, @e);
        if (p[1] == "off") {
            // ends EndSeconds after the last "on" at most, 4 s from now at least
            if (e !is null && !e.over) e.lastOn = AiMin(e.lastOn, ai.frame - EndFrames() + 4 * SECOND);
            return true;
        }
        if (p[1] != "on" || p.length() < 4) return true;
        const AIFloat3 site(float(parseInt(p[2])), 0.0f, float(parseInt(p[3])));
        if (site.x < 0.0f || site.z < 0.0f) return true;
        const float far = Global::RoleSettings::Front::AirEmergencyDefenseNewSite;
        const bool fresh = e is null || !Live(e) || MapHelpers::SqDist(site, e.site) > far * far;
        if (fresh) {
            if (e !is null && !e.over) { e.lastOn = -100000; Live(e); }   // the old spot's emergency ends here
            @e = Emergency();
            e.airTeam = fromTeamId; e.serial = nextSerial++; e.site = site; e.lastOn = ai.frame; e.started = ai.frame;
            string picked;
            e.mine = IsTech() ? TechTakes(site, picked) : Nearest(site, picked, e.passed);
            emergencies.set(key, @e);
            GenericHelpers::LogUtil(Tag() + " AIR team " + fromTeamId + " emergency " + e.serial + " at ("
                + int(site.x) + "," + int(site.z) + "): " + (IsTech() ? picked : "nearest FRONTs " + picked)
                + (e.mine ? (IsTech() ? " - this TECH answers" : " - this FRONT answers") : (IsTech() ? " - not this TECH" : " - not this FRONT")), 1);
            if (e.mine) Answer(e, "");
            return true;
        }
        e.lastOn = ai.frame;
        const float reroute = Global::RoleSettings::Front::AirEmergencyDefenseRerouteDistance;
        if (MapHelpers::SqDist(site, e.site) > reroute * reroute) {
            e.site = site;
            Squad@ s = e.mine ? SquadBySerial(e.serial) : null;
            if (s !is null) { s.site = site; Route(s); }
        }
        return true;
    }

    // The emergency's squad: a standing squad near the spot, else a new one.
    Squad@ Join(Emergency@ e)
    {
        if (e is null) return null;
        Squad@ s = SquadBySerial(e.serial);
        if (s !is null) return s;
        const float merge = Global::RoleSettings::Front::AirEmergencyDefenseSquadMerge;
        for (uint i = 0; i < squads.length(); ++i) {
            Squad@ old = squads[i];
            if (old is null || MapHelpers::SqDist(old.site, e.site) > merge * merge) continue;
            GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + " reuses squad " + old.serial
                + " (" + old.members.length() + " units) patrolling (" + int(old.site.x) + "," + int(old.site.z) + ")", 1);
            if (!old.finalDone) Final(old);
            old.serial = e.serial; old.site = e.site; old.patrolOnly = false;
            // its members follow the new serial (memberOf is by serial; a stale one made the release
            // clock miss the squad, so the unit stayed in the battlegroup after "released")
            for (uint k = 0; k < old.members.length(); ++k)
                if (memberOf.exists("" + old.members[k])) memberOf.set("" + old.members[k], old.serial);
            StartReport(old, e);
            Route(old);
            return old;
        }
        Prune();
        @s = Squad();
        s.serial = e.serial; s.site = e.site;
        StartReport(s, e);
        squads.insertLast(s);
        return s;
    }

    /************************************************************************
     Defense report (owner 2026-11-12): how well each emergency was defended.
     [FRONT][AirEmergency][Report] lines: every ReportEverySeconds while the
     emergency is on, then one "final" line ReportAfterSeconds after it ends.
     Enemy metal = enemy ground contacts (units and structures) this AI knows
     within ReportEnemyRadius of the spot. AIR's gunships fight there too, so a
     cleared spot is not credited to the squad alone; arrival, losses and
     presence are the squad's own numbers.
     ************************************************************************/
    void StartReport(Squad@ s, Emergency@ e)
    {
        s.airTeam = e.airTeam; s.startFrame = ai.frame; s.endFrame = -1; s.firstArrival = -1;
        s.lastReport = ai.frame; s.joined = 0; s.lost = 0; s.arrived = 0;
        s.enemyStart = EnemyMetal(s.site); s.enemyPeak = s.enemyStart; s.enemyNow = s.enemyStart;
        s.finalDone = false;
        s.groups = 0; s.rallyAt = AIFloat3(-1.0f, 0.0f, -1.0f);   // re-picked (and the rally re-routed) on the next big join
    }

    float EnemyMetal(const AIFloat3 &in site)
    {
        float metal = 0.0f;
        const float r2 = ReportEnemyRadius * ReportEnemyRadius;
        const int contacts = aiBattle.GetGroundContactCount();
        for (int i = 0; i < contacts; ++i) {
            if (MapHelpers::SqDist(site, aiBattle.GetGroundContactPos(i)) > r2) continue;
            const CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d !is null) metal += d.costM;
        }
        return metal;
    }

    void Sample(Squad@ s)
    {
        int there = 0;
        const float r2 = ReportArriveRadius * ReportArriveRadius;
        for (uint k = 0; k < s.members.length(); ++k) {
            CCircuitUnit@ u = ai.GetTeamUnit(s.members[k]);
            if (u !is null && MapHelpers::SqDist(u.GetPos(ai.frame), s.site) <= r2) ++there;
        }
        s.arrived = there;
        if (there > 0 && s.firstArrival < 0) {
            s.firstArrival = ai.frame;
            GenericHelpers::LogUtil(Tag() + "[Report] squad " + s.serial + ": first unit at the spot +"
                + (ai.frame - s.startFrame) / SECOND + " s", 1);
        }
        s.enemyNow = EnemyMetal(s.site);
        if (s.enemyNow > s.enemyPeak) s.enemyPeak = s.enemyNow;
    }

    void Final(Squad@ s)
    {
        s.finalDone = true;
        const int end = s.endFrame >= 0 ? s.endFrame : ai.frame;
        const bool cleared = s.enemyNow <= AiMax(50.0f, s.enemyPeak * 0.1f);
        GenericHelpers::LogUtil(Tag() + "[Report] final squad " + s.serial + " AIR team " + s.airTeam
            + " at (" + int(s.site.x) + "," + int(s.site.z) + "): emergency " + (end - s.startFrame) / SECOND + " s"
            + ", first arrival " + (s.firstArrival < 0 ? "never" : ("+" + (s.firstArrival - s.startFrame) / SECOND + " s"))
            + ", joined " + s.joined + ", lost " + s.lost + ", alive " + s.members.length() + ", at spot " + s.arrived
            + ", enemy metal start " + int(s.enemyStart) + " peak " + int(s.enemyPeak) + " now " + int(s.enemyNow)
            + ", cleared " + (cleared ? "yes" : "no") + ", groups " + s.groups, 1);
    }

    // Team::CheckOrphaned (every 30 frames)
    void Tick()
    {
        if ((squads.length() == 0 && joinedAt.getSize() == 0) || ai.frame - reportSampled < ReportSampleSeconds * SECOND) return;
        reportSampled = ai.frame;
        ReleaseDue();   // owner 2026-12-02: members go back to normal control after ReleaseSeconds
        // emergencies end lazily; read them so endFrame is set on time
        if (emergencies.getSize() > 0) {
            array<string>@ keys = emergencies.getKeys();
            for (uint i = 0; i < keys.length(); ++i) {
                Emergency@ e = null;
                if (emergencies.get(keys[i], @e) && e !is null) Live(e);
            }
        }
        for (uint i = 0; i < squads.length(); ++i) {
            Squad@ s = squads[i];
            if (s is null || s.finalDone) continue;
            for (int k = int(s.members.length()) - 1; k >= 0; --k)
                if (ai.GetTeamUnit(s.members[k]) is null) { memberOf.delete("" + s.members[k]); s.members.removeAt(k); ++s.lost; }
            Sample(s);
            ReleaseGroup(s);
            // owner 2026-11-14: units out but none ever got to the spot (terrain the static test missed): pass it on
            // (not TECH: its heavies walk far and slowly, and TECH has no hand-off)
            if (!IsTech() && !s.patrolOnly && s.firstArrival < 0 && s.joined >= Global::RoleSettings::Front::AirEmergencyDefenseStuckUnits
                && ai.frame - s.startFrame >= AiMax(1, Global::RoleSettings::Front::AirEmergencyDefenseStuckSeconds) * SECOND) {
                Emergency@ e = EmergencyBySerial(s.serial);
                if (e !is null && e.mine && !e.over)
                    Decline(e, s.joined + " units sent, none reached the spot in " + (ai.frame - s.startFrame) / SECOND + " s");
            }
            if (s.endFrame >= 0 && ai.frame - s.endFrame >= ReportAfterSeconds * SECOND) { Final(s); continue; }
            if (s.endFrame < 0 && ai.frame - s.lastReport >= ReportEverySeconds * SECOND) {
                s.lastReport = ai.frame;
                GenericHelpers::LogUtil(Tag() + "[Report] squad " + s.serial + " +" + (ai.frame - s.startFrame) / SECOND
                    + " s: alive " + s.members.length() + ", at spot " + s.arrived + ", lost " + s.lost
                    + ", enemy metal near " + int(s.enemyNow) + " (peak " + int(s.enemyPeak) + ")", 1);
            }
        }
    }

    // Drops dead members and members another owner took; forgets empty finished squads, and
    // over the cap the oldest finished ones (their battle squads are released to normal control).
    void Prune()
    {
        for (uint i = 0; i < squads.length(); ++i) {
            Squad@ s = squads[i];
            if (s is null) continue;
            const bool alive = BattleAlive(s);
            for (int k = int(s.members.length()) - 1; k >= 0; --k) {
                CCircuitUnit@ u = ai.GetTeamUnit(s.members[k]);
                if (u is null || !alive || aiMilitaryMgr.BattleSquadOf(u.id) != s.bsq) {
                    // dead, its battle squad gone, or another owner took it: not ours any more (no release clock)
                    memberOf.delete("" + s.members[k]); joinedAt.delete("" + s.members[k]); s.members.removeAt(k);
                }
            }
        }
        for (int i = int(squads.length()) - 1; i >= 0; --i) {
            Squad@ s = squads[i];
            if (s !is null && (!s.finalDone || !(s.patrolOnly && s.members.length() == 0))) continue;
            if (s !is null && BattleAlive(s)) aiMilitaryMgr.BattleSquadRelease(s.bsq);
            squads.removeAt(i);
        }
        for (uint i = 0; i < squads.length() && int(squads.length()) > Global::RoleSettings::Front::AirEmergencyDefenseMaxSquads; ) {
            Squad@ s = squads[i];
            if (s.patrolOnly && s.finalDone) {
                for (uint k = 0; k < s.members.length(); ++k) {
                    const string mk = "" + s.members[k];
                    memberOf.delete(mk); joinedAt.delete(mk); released.set(mk, true);
                }
                GenericHelpers::LogUtil(Tag() + " squad " + s.serial + " forgotten (over "
                    + Global::RoleSettings::Front::AirEmergencyDefenseMaxSquads + " squads): " + s.members.length()
                    + " unit(s) back to normal army control", 1);
                if (BattleAlive(s)) aiMilitaryMgr.BattleSquadRelease(s.bsq);
                squads.removeAt(i);
            } else ++i;
        }
        array<string>@ keys = owed.getKeys();
        for (uint i = 0; i < keys.length(); ++i)
            if (ai.GetTeamUnit(parseInt(keys[i])) is null) { owed.delete(keys[i]); owedCount.delete(keys[i]); turn.delete(keys[i]); }
    }

    // move to the approach point, then patrol between it and the spot
    array<AIFloat3> Points(const AIFloat3 &in site)
    {
        const AIFloat3 home = Global::Map::StartPos;
        const float d = sqrt(MapHelpers::SqDist(site, home));
        const float a = AiMin(Global::RoleSettings::Front::AirEmergencyDefenseApproach, d * 0.5f);
        AIFloat3 near = site;
        if (d > 1.0f) { near.x += (home.x - site.x) / d * a; near.z += (home.z - site.z) / d * a; }
        near.x = AiMax(64.0f, AiMin(float(AiTerrainWidth()) - 64.0f, near.x));
        near.z = AiMax(64.0f, AiMin(float(AiTerrainHeight()) - 64.0f, near.z));
        AIFloat3 at = site;
        at.x = AiMax(64.0f, AiMin(float(AiTerrainWidth()) - 64.0f, at.x));
        at.z = AiMax(64.0f, AiMin(float(AiTerrainHeight()) - 64.0f, at.z));
        array<AIFloat3> route = {near, at};
        return route;
    }

    // The spot moved (or a reused squad answers a new one): the battle squad defends the new spot.
    void Route(Squad@ s)
    {
        if (!BattleAlive(s)) return;
        aiMilitaryMgr.BattleSquadDefense(s.bsq, 2, -1, s.site);
    }

    // The squad's battle squad, created on its first member: held at the rally for a big attack,
    // else launched at once on the approach point. -1 when the template is missing.
    int EnsureBattle(Squad@ s, bool big)
    {
        if (s is null) return -1;
        if (BattleAlive(s)) return s.bsq;
        const string tmpl = Global::RoleSettings::Front::AirEmergencyDefenseTemplate;
        if (!BattleSquads::Has(tmpl)) {
            if (!templateWarned) GenericHelpers::LogUtil(Tag() + " no battle squad template '" + tmpl
                + "' in this profile: emergency squads cannot form", 1);
            templateWarned = true;
            return -1;
        }
        const array<AIFloat3> route = Points(s.site);
        const AIFloat3 rally = big ? RallyPoint(s) : route[0];
        s.bsq = aiMilitaryMgr.BattleSquadCreate(tmpl, "Air Emergency", rally);
        if (s.bsq < 0) return -1;
        aiMilitaryMgr.BattleSquadDefense(s.bsq, 2, -1, s.site);
        s.rallyAt = rally;
        s.launched = !big;
        if (s.launched) { aiMilitaryMgr.BattleSquadLaunch(s.bsq); s.waitSince = -1; ++s.groups; }
        else s.waitSince = ai.frame;
        GenericHelpers::LogUtil(Tag() + " squad " + s.serial + ": battlegroup " + s.bsq + " (" + tmpl + ") defends ("
            + int(s.site.x) + "," + int(s.site.z) + ")" + (big ? ", big attack (" + int(s.enemyPeak)
            + " metal): holds at the rally (" + int(rally.x) + "," + int(rally.z) + ") until assembled" : ", launched"), 1);
        return s.bsq;
    }

    // Adds u to the squad (and its battle squad); returns the task it should run, null when it
    // cannot join. `count`: a new joiner for the report.
    IUnitTask@ AddMember(Squad@ s, CCircuitUnit@ u, bool count)
    {
        if (s is null || u is null) return null;
        const bool big = !s.patrolOnly && s.enemyPeak >= Global::RoleSettings::Front::AirEmergencyDefenseGroupMetal;
        const int bsq = EnsureBattle(s, big);
        if (bsq < 0) return null;
        if (aiMilitaryMgr.BattleSquadOf(u.id) != bsq && !aiMilitaryMgr.BattleSquadAdd(bsq, u)) return null;
        const string ukey = "" + u.id;
        const bool fresh = s.members.find(u.id) < 0;
        if (fresh) s.members.insertLast(u.id);
        memberOf.set(ukey, s.serial);
        if (!joinedAt.exists(ukey)) joinedAt.set(ukey, ai.frame);   // the release clock starts on assignment
        u.SetFireState(2);
        if (fresh && count) {
            if (!s.finalDone) ++s.joined;
            GenericHelpers::LogUtil(Tag() + " squad " + s.serial + ": " + u.circuitDef.GetName() + " " + u.id
                + " joins battlegroup " + bsq + " (" + s.members.length() + ")" + (s.patrolOnly ? ", emergency over: guards the spot"
                : (!s.launched ? ", waits at the rally" : "")), 1);
        }
        return aiMilitaryMgr.BattleSquadTask(u);
    }

    // The live emergency of this FRONT nearest to pos, null when none.
    Emergency@ ActiveFor(const AIFloat3 &in pos)
    {
        if (emergencies.getSize() == 0) return null;
        Emergency@ best = null;
        float bestSq = 1e30f;
        array<string>@ keys = emergencies.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            Emergency@ e = null;
            if (!emergencies.get(keys[i], @e) || e is null || !e.mine || !Live(e) || e.timedOut) continue;
            const float sq = MapHelpers::SqDist(pos, e.site);
            if (sq < bestSq) { bestSq = sq; @best = e; }
        }
        return best;
    }

    // Labs that belong to another owner right now: spam pumps, the edge lab,
    // the opener, and gathering T2 squads/waves (they claim by producer and def).
    bool Busy(CCircuitUnit@ f)
    {
        const string key = "" + f.id;
        if (EdgeLanes::IsEdgeLab(f) || Spam::repeatTask.exists(key)) return true;
        if (Spam::active && Spam::SpamUnitFor(f.circuitDef).length() > 0) return true;
        // owner 2026-12-07: a tank-mass batch is handed over (TakeBatch); only the game opener holds its lab
        if (FrontOpener::OwnsFactory(f) && (!FrontOpener::mass || !Global::RoleSettings::Front::AirEmergencyDefenseTakeTankMass)) return true;
        for (uint i = 0; i < FrontArtySquad::squads.length(); ++i) {
            FrontArtySquad::Squad@ s = FrontArtySquad::squads[i];
            if (s !is null && !s.released && !s.paused && (s.factoryId == f.id || s.botLabId == f.id)) return true;   // paused: owner 2026-12-18
        }
        for (uint i = 0; i < FrontWaveEscort::waves.length(); ++i) {
            FrontWaveEscort::Wave@ w = FrontWaveEscort::waves[i];
            if (w !is null && w.factoryId == f.id && int(w.tanks.length()) < w.expected) return true;
        }
        return false;
    }

    // Factory::AiMakeTask (FRONT, first): one fast-defense recruit, or null.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ f)
    {
        if (!Enabled() || Global::AISettings::Role != AiRole::FRONT || emergencies.getSize() == 0) return null;
        if (f is null || f.circuitDef is null || Lifecycle::IsRetiring(f)) return null;
        const string fname = f.circuitDef.GetName();
        const bool t1 = UnitHelpers::IsT1BotLab(fname) || UnitHelpers::IsT1VehicleLab(fname);
        const bool t2 = UnitHelpers::IsT2BotLab(fname) || UnitHelpers::IsT2VehicleLab(fname);
        if (!t1 && !t2) return null;
        Emergency@ e = ActiveFor(f.GetPos(ai.frame));
        if (e is null) return null;
        // a tank-mass batch that opened at this lab after the answer: handed over here
        if (!FrontOpener::closed && FrontOpener::mass && FrontOpener::factoryId == f.id) {
            Squad@ js = Join(e);
            if (js !is null) TakeBatch(e, js);
        }
        if (Busy(f)) return null;
        const array<string>@ names = @Global::RoleSettings::Front::AirEmergencyDefenseUnits;
        if (names is null || names.length() == 0) return null;
        const string key = "" + f.id;
        int start = 0;
        turn.get(key, start);
        CCircuitDef@ def = null;
        for (uint n = 0; n < names.length() && def is null; ++n) {
            const uint i = (uint(AiMax(0, start)) + n) % names.length();
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || !f.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame)) continue;
            if (!Reachable(e, f, d)) continue;   // owner 2026-11-14: e.g. vehicles below a bot-only plateau
            @def = d;
            turn.set(key, int((i + 1) % names.length()));
        }
        if (def is null) return null;
        if (Join(e) is null) return null;
        IUnitTask@ task = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH,
            def, f.GetPos(ai.frame), 64.f));
        if (task is null) return null;
        const int count = DictInt(owed, key, -1) == e.serial ? AiMax(0, DictInt(owedCount, key, 0)) : 0;
        owed.set(key, e.serial); owedCount.set(key, count + 1);
        GenericHelpers::LogUtil(Tag() + " emergency " + e.serial + ": " + fname + " " + f.id
            + " makes " + def.GetName(), 1);
        return task;
    }

    // Military::AiMakeTask (first after the commander group): a unit from an
    // emergency recruit joins its squad's battlegroup, and a member keeps its squad task.
    IUnitTask@ MilitaryMakeTask(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null) return null;
        if (owed.getSize() == 0 && memberOf.getSize() == 0) return null;
        const string ukey = "" + u.id;
        if (released.getSize() > 0 && released.exists(ukey)) return null;   // owner 2026-12-02: back to normal control for good
        int serial = DictInt(memberOf, ukey, -1);
        bool fresh = false;
        if (serial < 0) {
            const string fkey = "" + u.GetProducerId();
            serial = DictInt(owed, fkey, -1);
            const int count = DictInt(owedCount, fkey, 0);
            if (serial < 0 || count <= 0) return null;
            const string uname = u.circuitDef.GetName();
            if (Global::RoleSettings::Front::AirEmergencyDefenseUnits.find(uname) < 0
                && Global::RoleSettings::Front::AirEmergencyDefenseT3Units.find(uname) < 0) return null;
            owedCount.set(fkey, count - 1);
            if (count - 1 <= 0) { owed.delete(fkey); owedCount.delete(fkey); }
            // a T2 squad or wave already claimed it: theirs
            if (FrontArtySquad::SquadOf(u.id) !is null || FrontWaveEscort::EscortWave(u.id) !is null
                || aiMilitaryMgr.BattleSquadOf(u.id) >= 0) return null;   // owner 2026-11-24: battle squads too
            fresh = true;
        }
        Squad@ s = SquadBySerial(serial);
        if (s is null) { memberOf.delete(ukey); joinedAt.delete(ukey); return null; }
        if (!fresh) {
            const int other = aiMilitaryMgr.BattleSquadOf(u.id);
            // another battle squad took it: theirs now
            if (other >= 0 && (!BattleAlive(s) || other != s.bsq)) { Forget(u, ukey); return null; }
        }
        IUnitTask@ task = AddMember(s, u, fresh);
        if (task is null) { if (fresh) { memberOf.delete(ukey); joinedAt.delete(ukey); } return null; }
        return task;
    }

    // The rally point: GroupRally short of the spot toward this FRONT's start (at most 60% of the way).
    AIFloat3 RallyPoint(Squad@ s)
    {
        const AIFloat3 home = Global::Map::StartPos;
        const float d = sqrt(MapHelpers::SqDist(s.site, home));
        const float a = AiMin(Global::RoleSettings::Front::AirEmergencyDefenseGroupRally, d * 0.6f);
        AIFloat3 p = s.site;
        if (d > 1.0f) { p.x += (home.x - s.site.x) / d * a; p.z += (home.z - s.site.z) / d * a; }
        p.x = AiMax(64.0f, AiMin(float(AiTerrainWidth()) - 64.0f, p.x));
        p.z = AiMax(64.0f, AiMin(float(AiTerrainHeight()) - 64.0f, p.z));
        return p;
    }

    // Tick: launch a held battlegroup once it is assembled and strong enough, after
    // GroupMaxWaitSeconds, or when the emergency is over. O(members).
    void ReleaseGroup(Squad@ s)
    {
        if (s is null || s.launched || !BattleAlive(s)) return;
        int assembled = 0;
        float metal = 0.0f;
        const float r = Global::RoleSettings::Front::AirEmergencyDefenseGroupRadius;
        const AIFloat3 at = aiMilitaryMgr.BattleSquadPosition(s.bsq);   // the held squad's anchor (its rally)
        for (uint k = 0; k < s.members.length(); ++k) {
            CCircuitUnit@ u = ai.GetTeamUnit(s.members[k]);
            if (u !is null && MapHelpers::SqDist(u.GetPos(ai.frame), at) <= r * r) { ++assembled; metal += u.circuitDef.costM; }
        }
        const int age = s.waitSince >= 0 ? ai.frame - s.waitSince : 0;
        string why = "";
        if (s.patrolOnly) why = "emergency over";
        else if (age >= AiMax(1, Global::RoleSettings::Front::AirEmergencyDefenseGroupMaxWaitSeconds) * SECOND) why = "deadline";
        else if (assembled >= Global::RoleSettings::Front::AirEmergencyDefenseGroupMin
            && metal >= Global::RoleSettings::Front::AirEmergencyDefenseGroupCostRatio * s.enemyNow) why = "assembled";
        if (why == "" || !aiMilitaryMgr.BattleSquadLaunch(s.bsq)) return;
        s.launched = true; s.waitSince = -1; ++s.groups;
        GenericHelpers::LogUtil(Tag() + " squad " + s.serial + ": battlegroup " + s.bsq + " of " + s.members.length()
            + " goes in (" + assembled + " at the rally, " + int(metal) + " metal vs enemy " + int(s.enemyNow)
            + ", waited " + age / SECOND + " s, " + why + ")", 1);
    }

    void UnitRemoved(CCircuitUnit@ u)
    {
        if (u !is null && heavyIds.getSize() > 0) heavyIds.delete("" + u.id);
        if (u !is null && joinedAt.getSize() > 0) joinedAt.delete("" + u.id);
        if (u !is null && released.getSize() > 0) released.delete("" + u.id);
        if (u is null || memberOf.getSize() == 0) return;
        const string ukey = "" + u.id;
        const int serial = DictInt(memberOf, ukey, -1);
        if (serial < 0) return;
        memberOf.delete(ukey);
        Squad@ s = SquadBySerial(serial);
        if (s is null) return;
        const int k = s.members.find(u.id);
        if (k >= 0) { s.members.removeAt(k); if (!s.finalDone) ++s.lost; }
    }
}
