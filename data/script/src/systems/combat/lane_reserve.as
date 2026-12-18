// Owner 2026-12-06: the lane reserve. Settings: settings/shared/lane_reserve.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../settings/shared/lane_reserve.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../world/lanes.as"
#include "battle_squads.as"

/******************************************************************************

LANE RESERVE

Owner 2026-12-06: "a battlegroup that is kind of passive called a lane
reserve. It caps out at about 30% of the AI's total army value (mobile units)
on the map, hangs out near the furthest front porc, and defends if anything
comes near it. It takes 25% of the non-ambassador/negotiator/boreas units
produced that aren't already part of a battlegroup and sets them within jammer
range 100 elmos behind the furthest forward porc. Its job is to defend and grow
in size to defeat t1 pushes, and reinforce building porc until it finishes."
The fighting (push to 98% true reach, return, artillery snipe with a screen
line) is native: control/group/ReserveSquads.cpp, template behaviour.json
"lane_reserve".

FRONT only, one reserve per AI. This file:

  census  every ScanSeconds, one pass over our units: lane porc (ground-armed
          statics, reach <= PorcMaxRange, no supers, at least MinBuildShare
          built: a frame still being built counts), static jammers, and our
          army = the metal of every finished mobile non-builder non-commander.
  front   the porc furthest along our start -> nearest enemy start axis among
          those within LaneHalfWidth of the axis (else the furthest at all).
          Front porc = that one plus those within FrontBand behind it and
          FrontRadius of it, furthest first (FrontMax at most).
  post    BehindPorc (100) elmos behind the furthest front porc, toward our
          start. The nearest of our static jammers within JammerSearch keeps it
          inside JammerShare of its jam radius. Sent with the front porc and
          their metal to BattleSquadReserve every census.
  lane    the furthest front porc -> the nearest enemy start, sent with
          BattleSquadReserveLane. Owner 12-06: "If the opposing enemies in the
          lane are in a state of full collapse (all porc destroyed, enemy units
          destroyed) and the lane reserve has grown to at least 20 units, then
          the lane reserve can push down the lane until it meets resistance of
          80% of its metal value, then withdraw." The advance is native
          (collapse_* levers in the template).
  recruit each unit added to the military manager is judged
          RecruitDelaySeconds later, so production owners that take a unit as
          it comes out (battle squads, waves, intercepts) have it first. It is
          eligible when it is a finished mobile ground non-builder, not a
          commander, scout, Ambassador, Negotiator, Boreas or mobile antinuke,
          in no battle squad or other group, and its task is none or a plain
          native fighter task (rally, guard, defend, raid, attack, support,
          arty, melee, AA). Every eligible unit adds TakeShare (0.25) to a
          running share; at 1 it joins the reserve (every 4th eligible unit),
          unless that would lift the reserve past CapShare (30%) of the army.
          Resurrected units (owner 12-06: "also recruit 25% of rezzed units")
          keep their own running share (RezTakeShare); their native
          retreat-to-repair does not disqualify them, and one still
          retreating is judged once RezReadyHealth healthy or after
          RezWaitSeconds.

Cost: the census is one O(U) pass over our units every ScanSeconds plus
O(P log P) for P lane porc; the recruit check is O(1) per produced unit; the
member list is pruned once per census, O(R). Commands: one task transfer per
recruit; the native squad sends the rest.

******************************************************************************/
namespace LaneReserve {
    array<int> pendingIds, pendingFrames;   // units added, judged RecruitDelaySeconds later
    array<bool> pendingRez;                 // ... resurrected (rules param "resurrected"), own share
    array<int> members;                     // our reserve's members (pruned per census)
    int squad = -1;
    float share = 0.0f, rezShare = 0.0f;
    int nextScan = 0, nextLog = 0;
    int eligible = 0, taken = 0, capped = 0, noPorc = 0, rezEligible = 0, rezTaken = 0;
    AIFloat3 post(-1.0f, 0.0f, -1.0f);
    array<AIFloat3> front;                  // front porc, furthest first
    array<AIFloat3> lane;                   // advance lane: furthest front porc -> nearest enemy start
    float porcValue = 0.0f, army = 0.0f, reserveValue = 0.0f;
    bool frontBuilding = false;
    int jammerId = -1;
    float jammerRadius = 0.0f;

    void Log(const string &in s) { GenericHelpers::LogUtil("[LaneReserve] " + s, 1); }

    bool Active()
    {
        return Global::LaneReserve::Enabled && Global::AISettings::Role == AiRole::FRONT
            && BattleSquads::Has(Global::LaneReserve::Template);
    }

    bool Alive() { return squad >= 0 && aiMilitaryMgr.BattleSquadSize(squad) >= 0; }

    // ---------------- census ----------------
    void Axis(AIFloat3 &out home, AIFloat3 &out axis, AIFloat3 &out enemy)
    {
        home = Global::Map::StartPos;
        enemy = home;
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        float best = 1.0e30f;
        for (uint i = 0; i < starts.length(); ++i) {
            const float d = starts[i].SqDistance2D(home);
            if (d < best) { best = d; enemy = starts[i]; }
        }
        if (starts.length() == 0) enemy = AIFloat3(float(AiTerrainWidth()) - home.x, 0.0f, float(AiTerrainHeight()) - home.z);
        const float dx = enemy.x - home.x, dz = enemy.z - home.z;
        const float len = sqrt(dx * dx + dz * dz);
        axis = len > 1.0f ? AIFloat3(dx / len, 0.0f, dz / len) : AIFloat3(1.0f, 0.0f, 0.0f);
    }

    bool IsPorc(const CCircuitDef@ d)
    {
        if (d is null || d.IsMobile() || !d.HasSurfToLand()) return false;
        const float r = d.GetMaxRange();
        return r > 0.0f && r <= Global::LaneReserve::PorcMaxRange && !d.IsRoleAny(Unit::Role::SUPER.mask);
    }

    void Scan()
    {
        AIFloat3 home, axis, enemy;
        Axis(home, axis, enemy);
        array<AIFloat3> pPos; array<float> pFwd, pCost; array<bool> pDone;
        array<AIFloat3> jPos; array<float> jRad; array<int> jId;
        army = 0.0f;
        array<Id>@ own = ai.GetOwnedUnitIds();
        if (own is null) return;
        for (uint i = 0; i < own.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(own[i]);
            if (u is null || u.circuitDef is null) continue;
            const CCircuitDef@ d = u.circuitDef;
            const float progress = u.GetBuildProgress();
            if (d.IsMobile()) {
                if (progress >= 1.0f && d.GetBuildSpeed() <= 0.0f && !UnitHelpers::IsCommander(d)) army += d.costM;
                continue;
            }
            if (IsPorc(d)) {
                if (progress < Global::LaneReserve::MinBuildShare) continue;
                const AIFloat3 p = u.GetPos(ai.frame);
                pPos.insertLast(p);
                pFwd.insertLast((p.x - home.x) * axis.x + (p.z - home.z) * axis.z);
                pCost.insertLast(d.costM * AiMin(1.0f, progress));
                pDone.insertLast(progress >= 1.0f);
            }
            if (progress >= 1.0f) {
                const float jr = aiMilitaryMgr.JammerRadius(u.circuitDef);
                if (jr >= Global::LaneReserve::JammerMinRadius) { jPos.insertLast(u.GetPos(ai.frame)); jRad.insertLast(jr); jId.insertLast(u.id); }
            }
        }
        // The furthest lane porc (within LaneHalfWidth of the axis), else the furthest of all.
        int best = -1, bestAny = -1;
        for (uint i = 0; i < pPos.length(); ++i) {
            const float side = abs(-(pPos[i].x - home.x) * axis.z + (pPos[i].z - home.z) * axis.x);
            if (bestAny < 0 || pFwd[i] > pFwd[bestAny]) bestAny = int(i);
            if (side <= Global::LaneReserve::LaneHalfWidth && (best < 0 || pFwd[i] > pFwd[best])) best = int(i);
        }
        if (best < 0) best = bestAny;
        front.resize(0); porcValue = 0.0f; frontBuilding = false;
        if (best < 0) { post = AIFloat3(-1.0f, 0.0f, -1.0f); lane.resize(0); return; }
        frontBuilding = !pDone[best];
        // Front porc, furthest first: insertion by Forward (P is small).
        array<int> picked;
        const float band = Global::LaneReserve::FrontBand, radius = Global::LaneReserve::FrontRadius;
        for (uint i = 0; i < pPos.length(); ++i) {
            if (pFwd[i] < pFwd[best] - band || pPos[i].SqDistance2D(pPos[best]) > radius * radius) continue;
            uint at = 0;
            while (at < picked.length() && pFwd[picked[at]] >= pFwd[i]) ++at;
            picked.insertAt(at, int(i));
        }
        if (int(picked.length()) > Global::LaneReserve::FrontMax) picked.resize(uint(Global::LaneReserve::FrontMax));
        for (uint k = 0; k < picked.length(); ++k) { front.insertLast(pPos[picked[k]]); porcValue += pCost[picked[k]]; }
        // The post: BehindPorc behind the furthest front porc, toward our start.
        const AIFloat3 lead = pPos[best];
        // The lane it may advance down once the enemy there collapses: the furthest front porc -> the enemy start.
        lane.resize(0);
        if (enemy.SqDistance2D(lead) > 1000.0f * 1000.0f) { lane.insertLast(lead); lane.insertLast(enemy); }
        AIFloat3 p(lead.x - axis.x * Global::LaneReserve::BehindPorc, 0.0f, lead.z - axis.z * Global::LaneReserve::BehindPorc);
        // ... inside JammerShare of the nearest static jammer's radius.
        jammerId = -1; jammerRadius = 0.0f;
        float jBest = Global::LaneReserve::JammerSearch * Global::LaneReserve::JammerSearch;
        int jk = -1;
        for (uint i = 0; i < jPos.length(); ++i) {
            const float dsq = jPos[i].SqDistance2D(p);
            if (dsq <= jBest) { jBest = dsq; jk = int(i); }
        }
        if (jk >= 0) {
            jammerId = jId[jk]; jammerRadius = jRad[jk];
            const float keep = jRad[jk] * Global::LaneReserve::JammerShare;
            const float dist = sqrt(jBest);
            if (dist > keep && dist > 1.0f) {
                p.x = jPos[jk].x + (p.x - jPos[jk].x) * keep / dist;
                p.z = jPos[jk].z + (p.z - jPos[jk].z) * keep / dist;
            }
        }
        p.x = AiMax(64.0f, AiMin(float(AiTerrainWidth()) - 64.0f, p.x));
        p.z = AiMax(64.0f, AiMin(float(AiTerrainHeight()) - 64.0f, p.z));
        p.y = aiBattle.Height(p);
        post = p;
    }

    // Live members still in our squad, and their metal.
    void Prune()
    {
        reserveValue = 0.0f;
        for (int i = int(members.length()) - 1; i >= 0; --i) {
            CCircuitUnit@ u = ai.GetTeamUnit(members[i]);
            if (u is null || !ai.IsOwnedUnit(u) || !Alive() || aiMilitaryMgr.BattleSquadOf(members[i]) != squad) {
                members.removeAt(uint(i));
                continue;
            }
            reserveValue += u.circuitDef.costM;
        }
    }

    void Send()
    {
        if (!Alive() || post.x < 0.0f) return;
        aiMilitaryMgr.BattleSquadReserve(squad, post, front, porcValue);
        aiMilitaryMgr.BattleSquadReserveLane(squad, lane);
    }

    // ---------------- recruits ----------------
    // rez: a resurrected unit's native retreat-to-repair (ITaskModule::Resurrected) does not keep it out.
    bool PlainTask(CCircuitUnit@ u, bool rez)
    {
        IUnitTask@ task = u.task;
        if (task is null) return true;
        const int type = task.GetType();
        if (rez && type == int(Task::Type::RETREAT) && !task.IsExternalControlled()) return true;
        if (type == int(Task::Type::PLAYER) || type == int(Task::Type::RETREAT) || task.IsExternalControlled()) return false;
        if (type != int(Task::Type::FIGHTER)) return type == int(Task::Type::IDLE);
        IFighterTask@ ft = cast<IFighterTask>(task);
        if (ft is null) return false;
        const Task::FightType f = Task::FightType(ft.GetFightType());
        return f == Task::FightType::RALLY || f == Task::FightType::GUARD || f == Task::FightType::DEFEND
            || f == Task::FightType::RAID || f == Task::FightType::ATTACK || f == Task::FightType::SUPPORT
            || f == Task::FightType::ARTY || f == Task::FightType::MELEE || f == Task::FightType::AA;
    }

    bool Eligible(CCircuitUnit@ u, bool rez)
    {
        if (u is null || u.circuitDef is null || !ai.IsOwnedUnit(u)) return false;
        const CCircuitDef@ d = u.circuitDef;
        if (!d.IsMobile() || d.IsAbleToFly() || d.GetBuildSpeed() > 0.0f || u.GetBuildProgress() < 1.0f
            || UnitHelpers::IsCommander(d) || d.IsRoleAny(Unit::Role::SCOUT.mask)) return false;
        if (Global::LaneReserve::Excluded.find(d.GetName()) >= 0) return false;
        if (aiMilitaryMgr.BattleSquadOf(u.id) >= 0 || CommanderGroup::Owns(u.id) || DefensiveGroups::Owns(u.id)
            || HeavyLaneGroup::Owns(u.id)
            || FrontArtySquad::SquadOf(u.id) !is null || FrontWaveEscort::EscortWave(u.id) !is null
            || AirEmergencyDefense::memberOf.exists("" + u.id)) return false;
        return PlainTask(u, rez);
    }

    void UnitAdded(CCircuitUnit@ u)
    {
        if (u is null || !Active() || u.circuitDef is null || !u.circuitDef.IsMobile() || u.circuitDef.IsAbleToFly()) return;
        if (pendingIds.length() >= 256) return;   // bounded; a burst beyond it is simply not judged
        pendingIds.insertLast(u.id); pendingFrames.insertLast(ai.frame);
        pendingRez.insertLast(u.GetRulesParam("resurrected", 0.0f) != 0.0f);
    }

    void UnitRemoved(CCircuitUnit@ u)
    {
        if (u is null) return;
        const int k = members.find(u.id);
        if (k >= 0) members.removeAt(uint(k));
    }

    bool Ensure()
    {
        if (Alive()) return true;
        members.resize(0);
        squad = aiMilitaryMgr.BattleSquadCreate(Global::LaneReserve::Template, "Lane Reserve", post);
        if (squad < 0) return false;
        aiMilitaryMgr.BattleSquadLaunch(squad);
        Send();
        Log("opened squad=" + squad + " post=" + int(post.x) + "," + int(post.z) + " porc=" + front.length()
            + " jammer=" + jammerId);
        return true;
    }

    // A rezzed unit still retreating to be repaired waits (RezReadyHealth, at most RezWaitSeconds).
    bool RezWaiting(CCircuitUnit@ u, int waited)
    {
        if (u is null || waited >= Global::LaneReserve::RezWaitSeconds * SECOND) return false;
        IUnitTask@ task = u.task;
        return task !is null && task.GetType() == int(Task::Type::RETREAT) && u.GetHealthPercent() < Global::LaneReserve::RezReadyHealth;
    }

    void Judge(CCircuitUnit@ u, bool rez)
    {
        if (!Eligible(u, rez)) return;
        if (rez) {
            ++rezEligible;
            rezShare += Global::LaneReserve::RezTakeShare;
            if (rezShare < 1.0f) return;
            rezShare -= 1.0f;
        } else {
            ++eligible;
            share += Global::LaneReserve::TakeShare;
            if (share < 1.0f) return;
            share -= 1.0f;
        }
        Take(u, u.circuitDef.GetName() + (rez ? " (rezzed)" : ""), rez);
    }

    // The cap, the post's reachability, then into the reserve. True when it joined.
    bool Take(CCircuitUnit@ u, const string &in name, bool rez)
    {
        if (post.x < 0.0f) { ++noPorc; Log("skip id=" + u.id + " unit=" + name + ": no lane porc"); return false; }
        const float cost = u.circuitDef.costM;
        if (reserveValue + cost > Global::LaneReserve::CapShare * army) {
            ++capped;
            Log("skip id=" + u.id + " unit=" + name + ": cap reserve=" + int(reserveValue) + "+" + int(cost)
                + " > " + int(Global::LaneReserve::CapShare * 100.0f) + "% of army=" + int(army));
            return false;
        }
        if (!aiTerrainMgr.CanReachAt(u, post, 250.0f) || !Ensure()) return false;
        if (!aiMilitaryMgr.BattleSquadAdd(squad, u)) return false;
        members.insertLast(u.id);
        reserveValue += cost;
        ++taken;
        if (rez) ++rezTaken;
        IUnitTask@ task = aiMilitaryMgr.BattleSquadTask(u);
        if (task !is null) aiMilitaryMgr.TransferUnit(u, task);
        Log("join squad=" + squad + " id=" + u.id + " unit=" + name + " reserve=" + int(reserveValue) + "/" + int(army)
            + " members=" + members.length());
        return true;
    }

    // Another system hands a unit straight to the reserve (no TakeShare count, no recruit delay), e.g. the 25% of an
    // ended Commander Intercept's force (owner 2026-12-06). The unit must be ours, a finished mobile ground
    // non-builder not on the Excluded list, and in no battle squad (release it from yours first: BattleSquadAdd
    // refuses a member of another squad). The 30% cap and the post's reachability still apply: false = refused,
    // the caller keeps the unit. FRONT only (Active()).
    // lane: a BattleSquads::LaneAt lane index, or -1 for "nearest". Each AI has one reserve, on the lane of its post;
    // a unit meant for another lane is refused (an ally's reserve cannot take our units).
    bool Donate(CCircuitUnit@ u, int lane, const string &in from)
    {
        if (!Active() || u is null || u.circuitDef is null || !ai.IsOwnedUnit(u)) return false;
        const CCircuitDef@ d = u.circuitDef;
        if (!d.IsMobile() || d.IsAbleToFly() || d.GetBuildSpeed() > 0.0f || u.GetBuildProgress() < 1.0f
            || UnitHelpers::IsCommander(d) || Global::LaneReserve::Excluded.find(d.GetName()) >= 0
            || aiMilitaryMgr.BattleSquadOf(u.id) >= 0) return false;
        if (ai.frame >= nextScan) { nextScan = ai.frame + int(Global::LaneReserve::ScanSeconds * SECOND); Scan(); Prune(); Send(); }
        if (lane >= 0 && post.x >= 0.0f) {
            const int ours = BattleSquads::LaneAt(post);
            if (ours >= 0 && ours != lane) {
                Log("skip id=" + u.id + " unit=" + d.GetName() + " (from " + from + "): lane " + lane + ", our reserve is on lane " + ours);
                return false;
            }
        }
        return Take(u, d.GetName() + " (from " + from + ")", false);
    }

    // T3 shift (owner 2026-12-06, systems/production/t3_shift.as): the reserve holds at least capFill of its cap
    // (CapShare of our army metal) with minMembers members. "" = not stocked, else a short description. O(1).
    string Stocked(float capFill, int minMembers)
    {
        if (!Active() || !Alive() || army <= 0.0f) return "";
        const float cap = Global::LaneReserve::CapShare * army;
        if (int(members.length()) < minMembers || reserveValue < capFill * cap) return "";
        return members.length() + " members, " + int(reserveValue) + "/" + int(cap) + " metal of its cap";
    }

    // Main AiUpdate, once a second.
    void Tick()
    {
        if (!Active()) return;
        if (ai.frame >= nextScan) {
            nextScan = ai.frame + int(Global::LaneReserve::ScanSeconds * SECOND);
            Scan();
            Prune();
            Send();
        }
        const int delay = Global::LaneReserve::RecruitDelaySeconds * SECOND;
        uint keep = 0;
        for (uint i = 0; i < pendingIds.length(); ++i) {
            CCircuitUnit@ u = null;
            bool wait = ai.frame - pendingFrames[i] < delay;
            if (!wait && pendingRez[i]) { @u = ai.GetTeamUnit(pendingIds[i]); wait = RezWaiting(u, ai.frame - pendingFrames[i]); }
            if (wait) {
                pendingIds[keep] = pendingIds[i]; pendingFrames[keep] = pendingFrames[i]; pendingRez[keep] = pendingRez[i]; ++keep;
                continue;
            }
            if (u is null) @u = ai.GetTeamUnit(pendingIds[i]);
            Judge(u, pendingRez[i]);
        }
        pendingIds.resize(keep); pendingFrames.resize(keep); pendingRez.resize(keep);
        if (ai.frame >= nextLog) {
            nextLog = ai.frame + int(Global::LaneReserve::LogSeconds * SECOND);
            Log("status squad=" + (Alive() ? "" + squad : "none") + " mode=" + (Alive() ? aiMilitaryMgr.BattleSquadReserveMode(squad) : -1)
                + " members=" + members.length() + " reserve=" + int(reserveValue) + " army=" + int(army)
                + " share=" + (army > 0.0f ? int(100.0f * reserveValue / army) : 0) + "% eligible=" + eligible + " taken=" + taken
                + " rez=" + rezTaken + "/" + rezEligible + " capped=" + capped + " noporc=" + noPorc + " post=" + int(post.x) + "," + int(post.z) + " front=" + front.length()
                + (frontBuilding ? " building" : "") + " porcmetal=" + int(porcValue) + " jammer=" + jammerId + "/" + int(jammerRadius));
        }
    }

    void Load()
    {
        pendingIds.resize(0); pendingFrames.resize(0); pendingRez.resize(0); members.resize(0);
        squad = -1; share = 0.0f; rezShare = 0.0f; nextScan = 0; nextLog = 0;
    }
}
