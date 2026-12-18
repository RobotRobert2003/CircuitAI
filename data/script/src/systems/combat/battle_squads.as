// Owner 2026-11-24: battle squads (native control/group/BattleSquads.h). Script
// builds a squad (FrontArtySquad, HeavyWave) and hands its members over; the
// native controller ranks, places and orders them (screen front, utility middle,
// artillery back). This file is the script half that stays after the hand-over:
//   MilitaryTask  a member's task is its squad's route, claimed before the native
//                 ranged task (Military::AiMakeTask), so nothing pulls it away
//   Track/Update  each launched squad gets its lane goal once a second from
//                 Military::AiGroundObjective (FRONT lanes, else the best lane,
//                 else the nearest enemy start) read at one of its members
//   Lanes (owner 2026-11-25) every squad attacks down its own AI's lane; when it is well behind
//                 the enemy metal (land porc + army) on the rest of that lane it moves to the lane
//                 with the best ratio, preferring one our squads already fight on, then comes back
//                 once its own lane is even again. Settings: settings/shared/battle_squads.as.
//   Chain (owner 2026-12-03) a squad that reaches the end of the lane it attacks then attacks the
//                 other ground lanes near it one after another, nearest first, skipping lanes its
//                 members cannot reach by land (each member's own movetype) and lane ends it
//                 already took; with none left it holds at its last end and looks again.
// Templates: behaviour.json "squad_formations"; no template, no battle squad.
#include "../../define.as"
#include "../../unit.as"
#include "../../helpers/common/generic_helpers.as"

namespace BattleSquads {
    array<int> ids;          // launched squads whose goal script keeps
    array<AIFloat3> goals;   // parallel: the last goal sent
    array<int> lanes;        // parallel: -1 = its own AI's lane (AiGroundObjective), else the D-127 lane it moved to
    array<int> switchedAt;   // parallel: frame of the last lane move
    array<int> nextCheck;    // parallel: frame of the next lane assessment
    // Owner 2026-11-30: "the squads should move down their respective lanes". A FRONT squad walks
    // its own seat lane (CoverageLanes fixed corridor), any other squad the allied FRONT lane
    // nearest its rally; the lane switch below picks among those lanes. -1: no lane published,
    // the D-127 lane fallback (lanes[]).
    array<int> homeTeams;    // parallel: the lane (team id) the squad belongs to
    array<int> laneTeams;    // parallel: the lane it walks now (homeTeams unless switched)
    // Owner 2026-12-18 (live Tartar, AI 15's T1 artillery squad stood 3.5 min at the top edge): the squad's
    // place along the lane it walks, -1 unknown; kept per lane team (laneAtTeam) so a folding lane is walked on.
    array<float> laneAt;     // parallel
    array<int> laneAtTeam;   // parallel
    // owner 2026-12-18: a goal that stays put (within 64 elmos) for GoalHeldLogSeconds is logged with the lead
    // member and its lane place, so a squad parked mid-lane names its cause in the infolog.
    array<AIFloat3> heldGoal; // parallel
    array<int> heldSince;     // parallel: frame the goal came to rest, -1 unknown
    array<bool> committedPush; // Brush conversion: clear its lane, then reuse the lane/corridor chain
    // Owner 2026-12-03: lane chaining (Chain*, settings/shared/battle_squads.as)
    const int CHAIN_NONE = -1, CHAIN_LANE = 0, CHAIN_CORRIDOR = 1;
    array<int> chainKind;              // parallel: CHAIN_NONE, or what the chained lane is
    array<int> chainId;                // parallel: the D-127 lane or field corridor it attacks
    array<bool> chainReverse;          // parallel: a corridor walked from progress 1 toward 0
    array<AIFloat3> chainEnd;          // parallel: the end it walks to, or holds at with none left
    array<int> chainRetry;             // parallel: holding: frame of the next look; -1 not holding
    array<int> chainHeldSince;         // parallel: frame it began holding at its last end
    array<array<AIFloat3>> reached;    // parallel: lane ends it reached
    // Owner 2026-12-06 (live 12-05: the lane switch walked T1 artillery squads off their front lane onto
    // lanes with no enemy at all): squads that keep their lane, never switched. Not parallel; O(kept).
    array<int> keepLane;
    // Owner 2026-12-16 (headless All That Simmers: an Artillery Screen with 12 guns reached its lane end at a dead
    // enemy start in minute 10 and held there, "no land lane within 3000", for 30 minutes): squads that press on
    // instead of holding: with no lane left near them they march (one long group move) on the nearest enemy start
    // they have not taken yet. Not parallel; O(pressed).
    array<int> pressOn;
    array<AIFloat3> pressAt;   // parallel to pressOn: the start it marches on (x < 0: none), kept until taken
    const int SAMPLES = 20;
    dictionary joinLogAt;   // owner 2026-12-16: squad id -> frame of its last "joins its lane by land" line (int64)

    bool Has(const string &in tmpl) { return aiMilitaryMgr.BattleSquadTemplate(tmpl); }

    // Military MakeTask: the squad's route for a member, else null.
    IUnitTask@ MilitaryTask(CCircuitUnit@ u) {
        if (u is null || aiMilitaryMgr.BattleSquadOf(u.id) < 0) return null;
        return aiMilitaryMgr.BattleSquadTask(u);
    }

    void Track(int squad, const AIFloat3 &in first) {
        if (squad < 0 || ids.find(squad) >= 0) return;
        ids.insertLast(squad);
        goals.insertLast(first);
        lanes.insertLast(-1); switchedAt.insertLast(-1); nextCheck.insertLast(ai.frame + SECOND * (1 + squad % 10));
        const int home = HomeLane(first);
        homeTeams.insertLast(home); laneTeams.insertLast(home);
        laneAt.insertLast(-1.0f); laneAtTeam.insertLast(-1);
        heldGoal.insertLast(first); heldSince.insertLast(-1);
        GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " walks " + (home < 0 ? "the D-127 lane (no FRONT lane published)"
            : (home == ai.teamId ? "our own lane" : "team " + home + "'s lane")), 1);
        committedPush.insertLast(false);
        chainKind.insertLast(CHAIN_NONE); chainId.insertLast(-1); chainReverse.insertLast(false);
        chainEnd.insertLast(first); chainRetry.insertLast(-1); chainHeldSince.insertLast(-1);
        reached.insertLast(array<AIFloat3>());
        aiMilitaryMgr.BattleSquadGoal(squad, first);
    }
    void PressOn(int squad) {
        if (squad >= 0 && pressOn.find(squad) < 0) { pressOn.insertLast(squad); pressAt.insertLast(AIFloat3(-1.0f, 0.0f, -1.0f)); }
    }
    // The nearest enemy start squad i has not taken, false when none is left; nearest by land when the squad
    // has a land field (owner 2026-12-16 circuitous routes), a start with no land route last. O(enemy starts x reached).
    bool NextStart(uint i, const AIFloat3 &in pos, AIFloat3 &out at) {
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        float best = 1e30f;
        const bool byLand = Global::BattleSquads::LaneMaxDetour > 0.0f;
        for (uint k = 0; k < starts.length(); ++k) {
            if (Taken(i, starts[k])) continue;
            float d = sqrt(pos.SqDistance2D(starts[k]));
            if (byLand) {
                const float r = aiMilitaryMgr.BattleSquadRoute(ids[i], starts[k]);
                if (r >= 0.0f) d = r; else if (r == -1.0f) d += 1.0e6f;
            }
            if (d < best) { best = d; at = starts[k]; }
        }
        return best < 1e29f;
    }
    // Owner 2026-12-16 circuitous routes: the point of `path` (every LaneSampleStep elmos and its end) the squad
    // reaches soonest by land, as `progress` along the lane; `straight` is the lane's nearest straight distance
    // from pos. Returns that land route, -1 when no point is reached by land, -2 when the squad has no land field
    // (flying, water or gone: cannot tell). O(points), each a native field lookup plus O(members).
    float LaneJoin(int squad, array<AIFloat3>@ path, const AIFloat3 &in pos, float &out progress, float &out straight) {
        progress = CoverageLanes::Progress(path, pos, straight);
        const float len = CoverageLanes::Length(path);
        const float step = AiMax(100.0f, Global::BattleSquads::LaneSampleStep);
        float best = -1.0f;
        int index;
        for (float d = 0.0f; d < len + step; d += step) {
            const float at = AiMin(d, len);
            const float r = aiMilitaryMgr.BattleSquadRoute(squad, CoverageLanes::PointAt(path, at, index));
            if (r == -2.0f) return -2.0f;
            if (r < 0.0f) continue;
            if (best < 0.0f || r < best) { best = r; progress = at; }
            if (at >= len) break;
        }
        return best;
    }
    // A goal held GoalHeldLogSeconds: one line per period while it stays (O(lane points) then, else O(1)).
    void LogHeld(uint i, CCircuitUnit@ m, array<AIFloat3>@ path, const AIFloat3 &in goal, bool dive, bool chained) {
        if (heldSince[i] < 0 || goal.SqDistance2D(heldGoal[i]) > 64.0f * 64.0f) { heldGoal[i] = goal; heldSince[i] = ai.frame; return; }
        const int held = (ai.frame - heldSince[i]) / SECOND;   // Update runs once a second: one line per period
        if (held < Global::BattleSquads::GoalHeldLogSeconds || held % Global::BattleSquads::GoalHeldLogSeconds != 0) return;
        const AIFloat3 p = m.GetPos(ai.frame);
        string place = "";
        if (path !is null) { float off; const float at = CoverageLanes::Progress(path, p, off);
            place = " place " + int(laneAt[i]) + " (nearest " + int(at) + ", " + int(off) + " off)"; }
        GenericHelpers::LogUtil("[BattleSquads] squad " + ids[i] + " goal held " + held + " s at ("
            + int(goal.x) + ", " + int(goal.z) + "): order " + aiMilitaryMgr.BattleSquadOrder(ids[i]) + ", lead " + m.id + " at ("
            + int(p.x) + ", " + int(p.z) + ")" + place + ", lane " + laneTeams[i] + (dive ? ", dive" : "") + (chained ? ", chained" : ""), 1);
    }

    // The native anchor's place on `path` when the anchor stands within LaneTrackSlack of the lane between the
    // lead's place `at` and LaneAhead + LaneAnchorLead past it, so the anchor never walks more than that ahead of
    // its lead gun (a withdrawn or turned formation keeps the lead's place). O(points).
    float AnchorPlace(int squad, array<AIFloat3>@ path, float at) {
        const AIFloat3 a = aiMilitaryMgr.BattleSquadPosition(squad);
        if (a.x < 0.0f) return at;
        float near;
        const float placed = CoverageLanes::ProgressWithin(path, a, at,
            at + Global::BattleSquads::LaneAhead + Global::BattleSquads::LaneAnchorLead, near);
        return near <= Global::BattleSquads::LaneTrackSlack && placed > at ? placed : at;
    }

    // Owner 2026-12-18 (live Tartar, AI 15 on P16): the squad's place on the lane it walks. Its lane ran up
    // a spike to the map's top edge at (9776,144) and back, and its T1 artillery squad stood at the spike
    // from 11:30 to 14:10 (cause not reproduced in headless games on that lane; LogHeld traces the next one).
    // On a folding lane the nearest lane point can lie back across the fold (headless 12-18: squads of
    // six AIs, 700 to 1,500 elmos back), which pulls the goal back. The place is searched only from
    // LaneTrackBack behind the last one to LaneTrackAhead ahead of it, so it never jumps back across a
    // fold; when the squad stands far from that stretch (more than LaneTrackSlack farther than from the
    // lane's nearest point: sent home, moved off), it takes the nearest point again. O(points).
    float LaneProgress(uint i, array<AIFloat3>@ path, const AIFloat3 &in pos, float &out off) {
        float at = CoverageLanes::Progress(path, pos, off);
        const float last = laneAt[i];
        if (last >= 0.0f && laneAtTeam[i] == laneTeams[i] && Global::BattleSquads::LaneTrackAhead > 0.0f) {
            float near;
            const float kept = CoverageLanes::ProgressWithin(path, pos, last - Global::BattleSquads::LaneTrackBack,
                last + Global::BattleSquads::LaneTrackAhead, near);
            if (near <= off + Global::BattleSquads::LaneTrackSlack) {
                if (kept > at + Global::BattleSquads::LaneAhead) {
                    int64 logged = -1000000;
                    if (!joinLogAt.get("t" + ids[i], logged) || int64(ai.frame) - logged >= int64(30 * SECOND)) {
                        joinLogAt.set("t" + ids[i], int64(ai.frame));
                        GenericHelpers::LogUtil("[BattleSquads] squad " + ids[i] + " keeps its place " + int(kept)
                            + " on the lane; the nearest point " + int(at) + " lies back across a fold", 1);
                    }
                }
                at = kept; off = near;
            }
        }
        laneAt[i] = at; laneAtTeam[i] = laneTeams[i];
        return at;
    }
    // A land route over LaneMaxDetour x the straight line (floored at LaneDetourMinDistance). No route or unknown: false.
    bool Circuitous(float route, float straight) {
        const float ratio = Global::BattleSquads::LaneMaxDetour;
        if (ratio <= 0.0f || route < 0.0f) return false;
        return route > ratio * AiMax(straight, Global::BattleSquads::LaneDetourMinDistance);
    }
    // The squad keeps its lane: no lane switch (chaining at the lane's end still applies).
    void KeepLane(int squad) {
        if (squad >= 0 && keepLane.find(squad) < 0) keepLane.insertLast(squad);
    }
    void TrackAssault(int squad,const AIFloat3 &in first,int lane) {
        Track(squad,first);
        const int i=ids.find(squad);
        if (i>=0) { committedPush[uint(i)]=true; lanes[uint(i)]=lane; }
    }

    // Owner 2026-12-06: the FRONT lane passing nearest `pos`, whoever's seat it is; -1 none. O(lanes x points).
    int NearestLaneTeam(const AIFloat3 &in pos) {
        const array<int>@ teams = CoverageLanes::LaneTeams();
        int best = -1; float nearest = 1e30f;
        for (uint t = 0; t < teams.length(); ++t) {
            array<AIFloat3>@ path = CoverageLanes::LaneOf(teams[t]);
            if (path is null) continue;
            float d;
            CoverageLanes::Progress(path, pos, d);
            if (d < nearest) { nearest = d; best = teams[t]; }
        }
        return best;
    }
    // Owner 2026-12-16 circuitous routes: the FRONT lane nearest `pos` by the squad's land route, skipping lanes
    // reached only by a long bypass (Circuitous) or not by land at all; with none left our own lane, else -1.
    // Squads with no land field fall back to the straight distance. O(lanes x points).
    int NearestLaneTeamByLand(int squad, const AIFloat3 &in pos, string &out why) {
        const array<int>@ teams = CoverageLanes::LaneTeams();
        int best = -1, straightTeam = -1; float bestRoute = 1e30f, nearest = 1e30f;
        bool unknown = false;
        string skipped = "";
        for (uint t = 0; t < teams.length(); ++t) {
            array<AIFloat3>@ path = CoverageLanes::LaneOf(teams[t]);
            if (path is null) continue;
            float progress, straight;
            const float r = LaneJoin(squad, path, pos, progress, straight);
            if (straight < nearest) { nearest = straight; straightTeam = teams[t]; }
            if (r == -2.0f) { unknown = true; continue; }
            if (r < 0.0f) { skipped += " team " + teams[t] + " (no land route)"; continue; }
            if (Circuitous(r, straight)) {
                skipped += " team " + teams[t] + " (circuitous route only: land " + int(r) + " vs straight " + int(straight) + ")";
                continue;
            }
            if (r < bestRoute) { bestRoute = r; best = teams[t]; }
        }
        if (unknown) { why = "nearest in a straight line (no land field)"; return straightTeam; }
        if (best >= 0) { why = "nearest by land, " + int(bestRoute) + " elmos" + (skipped.isEmpty() ? "" : "; not assisted:" + skipped); return best; }
        if (teams.find(ai.teamId) >= 0) { why = "our own lane; not assisted:" + skipped; return ai.teamId; }
        why = "no lane reached directly:" + skipped;
        return -1;
    }
    // Owner 2026-12-06: a squad that moves as one down the lane it stands nearest, and keeps it.
    // Owner 2026-12-16: nearest by land; a lane reached only by a long bypass is not assisted.
    void TrackNearestLane(int squad, const AIFloat3 &in pos) {
        Track(squad, pos);
        const int i = ids.find(squad);
        if (i < 0) return;
        string why = "";
        const int team = Global::BattleSquads::LaneMaxDetour > 0.0f ? NearestLaneTeamByLand(squad, pos, why) : NearestLaneTeam(pos);
        homeTeams[uint(i)] = team; laneTeams[uint(i)] = team;
        KeepLane(squad);
        GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " keeps the lane nearest it: " + (team < 0 ? "none (objective fallback)" : "team " + team + "'s lane")
            + (why.isEmpty() ? "" : " (" + why + ")"), 1);
    }

    // Owner 2026-12-18 (LaneAir top-up): a launched squad whose lane script keeps, and the FRONT lane (team id) it walks now; -1 none.
    bool IsTracked(int squad) { return ids.find(squad) >= 0; }
    int LaneTeamOf(int squad) {
        const int i = ids.find(squad);
        return i < 0 ? -1 : laneTeams[uint(i)];
    }

    void Untrack(uint i) {
        const int kept = keepLane.find(ids[i]);
        if (kept >= 0) keepLane.removeAt(uint(kept));
        ids.removeAt(i); goals.removeAt(i); lanes.removeAt(i); switchedAt.removeAt(i); nextCheck.removeAt(i);
        committedPush.removeAt(i);
        chainKind.removeAt(i); chainId.removeAt(i); chainReverse.removeAt(i); chainEnd.removeAt(i);
        chainRetry.removeAt(i); chainHeldSince.removeAt(i); reached.removeAt(i);
        homeTeams.removeAt(i); laneTeams.removeAt(i);
        laneAt.removeAt(i); laneAtTeam.removeAt(i);
        heldGoal.removeAt(i); heldSince.removeAt(i);
    }

    // AiUpdate (every 30 frames): O(tracked squads), one objective query each.
    void Update() {
        for (int i = int(ids.length()) - 1; i >= 0; --i) {
            const int squad = ids[i];
            if (aiMilitaryMgr.BattleSquadSize(squad) < 0) {
                Untrack(uint(i));
                continue;
            }
            CCircuitUnit@ m = ai.GetTeamUnit(aiMilitaryMgr.BattleSquadMember(squad));
            if (m is null) continue;
            const bool dive = committedPush[i] || aiMilitaryMgr.BattleSquadDive(squad) == 1;
            // owner 2026-12-03: every squad chains, a diving one too once it reaches its backline start
            if (Global::BattleSquads::Chain) Chain(uint(i), m.GetPos(ai.frame), dive);
            const bool chained = chainKind[i] != CHAIN_NONE || chainRetry[i] >= 0;
            if (!dive && !chained && Global::BattleSquads::LaneSwitch && ai.frame >= nextCheck[i] && keepLane.find(squad) < 0) {
                nextCheck[i] = ai.frame + AiMax(1, Global::BattleSquads::LaneCheckSeconds) * SECOND;
                if (homeTeams[i] >= 0) CheckCorridor(uint(i), m); else CheckLane(uint(i), m);
            }
            AIFloat3 goal;
            array<AIFloat3>@ path = null;
            if (!dive && !chained && laneTeams[i] >= 0) @path = CoverageLanes::LaneOf(laneTeams[i]);
            if (dive && !chained) {
                // Owner 2026-11-25: a diving heavy squad heads through the front for the enemy's backline.
                if (committedPush[i] && lanes[i]>=0) {
                    const int k=NearestSample(lanes[i],m.GetPos(ai.frame));
                    goal=aiBattle.GetLanePoint(lanes[i],float(AiMin(SAMPLES,k+2))/float(SAMPLES));
                } else goal = Backline(m.GetPos(ai.frame), goals[i]);
            } else if (chainKind[i] != CHAIN_NONE) {
                // owner 2026-12-03: down the chained lane toward its end, two samples ahead
                const int k = ChainSample(chainKind[i], chainId[i], chainReverse[i], m.GetPos(ai.frame));
                goal = ChainPoint(chainKind[i], chainId[i], chainReverse[i], float(AiMin(SAMPLES, k + 2)) / float(SAMPLES));
            } else if (chainRetry[i] >= 0) {
                goal = chainEnd[i];   // no lane left near it: hold at the last end reached
                const int p = pressOn.find(squad);
                if (p >= 0) {
                    // owner 2026-12-16: press on to the next enemy start, kept until reached (then a taken end), so the
                    // goal does not flip between two starts as the lead member moves (check game 12-16)
                    AIFloat3 start = pressAt[uint(p)];
                    if (start.x < 0.0f || Taken(uint(i), start)) {
                        if (!NextStart(uint(i), m.GetPos(ai.frame), start) && reached[i].length() > 1) {
                            // every enemy start taken: the enemy may have come back; forget all but the last
                            const AIFloat3 last = reached[i][reached[i].length() - 1];
                            reached[i].resize(0); reached[i].insertLast(last);
                            GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " chain: every enemy start taken, revisits them", 1);
                            if (!NextStart(uint(i), m.GetPos(ai.frame), start)) start = AIFloat3(-1.0f, 0.0f, -1.0f);
                        } else if (start.x >= 0.0f && Taken(uint(i), start)) start = AIFloat3(-1.0f, 0.0f, -1.0f);
                        pressAt[uint(p)] = start;
                        if (start.x >= 0.0f)
                            GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " chain: no lane left, presses on to the enemy start at ("
                                + int(start.x) + ", " + int(start.z) + ")", 1);
                    }
                    if (start.x >= 0.0f) {
                        const float arrive = Global::BattleSquads::ChainArriveRadius;
                        if (m.GetPos(ai.frame).SqDistance2D(start) <= arrive * arrive) {
                            Reach(uint(i), start, "an enemy start");
                            pressAt[uint(p)] = AIFloat3(-1.0f, 0.0f, -1.0f);
                        } else goal = start;
                    }
                }
            } else if (path !is null) {
                // owner 2026-11-30: down its lane, LaneAhead elmos past the squad's place on it
                float off;
                float at = LaneProgress(uint(i), path, m.GetPos(ai.frame), off);
                // owner 2026-12-18 (headless Tartar, AI 15's live lane): the formation's anchor may cut across a fold
                // ahead of the lead gun, whose own place then sits LaneAhead behind the anchor: the goal was the anchor
                // itself and the squad stood. The place is the anchor's when it lies on the lane ahead of the lead's.
                if (Global::BattleSquads::LaneFromAnchor) at = AnchorPlace(squad, path, at);
                int index;
                // owner 2026-12-16 circuitous routes: a place on the lane across water joins the lane where the squad
                // reaches it by land
                if (Global::BattleSquads::LaneMaxDetour > 0.0f && off > Global::BattleSquads::LaneDetourMinDistance) {
                    const AIFloat3 place = CoverageLanes::PointAt(path, at, index);
                    const float r = aiMilitaryMgr.BattleSquadRoute(squad, place);
                    if (Circuitous(r, off)) {
                        float join, straight;
                        const float best = LaneJoin(squad, path, m.GetPos(ai.frame), join, straight);
                        if (best >= 0.0f && best < r) {
                            int64 last = -1000000;
                            if (!joinLogAt.get("" + squad, last) || int64(ai.frame) - last >= int64(30 * SECOND)) {
                                joinLogAt.set("" + squad, int64(ai.frame));
                                GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " joins its lane by land at progress " + int(join)
                                    + " (" + int(best) + " elmos) instead of across " + int(off) + " (land " + int(r) + ")", 1);
                            }
                            at = join;
                            laneAt[i] = at;
                        }
                    }
                }
                goal = CoverageLanes::PointAt(path, at + Global::BattleSquads::LaneAhead, index);
            } else if (lanes[i] >= 0) {
                const AIFloat3 pos = m.GetPos(ai.frame);
                goal = aiBattle.GetLanePoint(lanes[i], float(AiMin(SAMPLES, NearestSample(lanes[i], pos) + 2)) / float(SAMPLES));
            } else goal = Military::AiGroundObjective(m, goals[i]);
            goals[i] = goal;
            aiMilitaryMgr.BattleSquadGoal(squad, goal);
            if (Global::BattleSquads::GoalHeldLogSeconds > 0) LogHeld(uint(i), m, path, goal, dive, chained);
        }
    }

    // The rally `offset` elmos from `from` toward the nearest enemy start (off a factory's exit).
    AIFloat3 RallyFrom(const AIFloat3 &in from, float offset) {
        array<AIFloat3> enemies = Lanes::EnemyStarts();
        float best = -1.0f;
        AIFloat3 goal = from;
        for (uint i = 0; i < enemies.length(); ++i) {
            const float d = from.SqDistance2D(enemies[i]);
            if (best < 0.0f || d < best) { best = d; goal = enemies[i]; }
        }
        if (best <= 0.0f) return from;
        const float len = sqrt(best);
        const float step = AiMin(offset, len * 0.5f);
        return AIFloat3(from.x + (goal.x - from.x) / len * step, from.y, from.z + (goal.z - from.z) / len * step);
    }

    // The nearest enemy start: the backline a dive heads for (eco first). O(enemy starts).
    AIFloat3 Backline(const AIFloat3 &in from, const AIFloat3 &in previous) {
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        AIFloat3 goal = previous; float best = 1e30f;
        for (uint i = 0; i < starts.length(); ++i) {
            const float d = from.SqDistance2D(starts[i]);
            if (d < best) { best = d; goal = starts[i]; }
        }
        return goal;
    }

    // The lane sample (0..SAMPLES) nearest `pos`. O(SAMPLES).
    int NearestSample(int lane, const AIFloat3 &in pos) {
        int best = 0; float nearest = 1e30f;
        for (int k = 0; k <= SAMPLES; ++k) {
            const float d = pos.SqDistance2D(aiBattle.GetLanePoint(lane, float(k) / float(SAMPLES)));
            if (d < nearest) { nearest = d; best = k; }
        }
        return best;
    }
    // Squads mix bots and vehicles: the vehicle (LAND) lanes when there are any, else the bot lanes.
    int GroundClass() {
        for (int l = 0; l < aiBattle.GetLaneCount(); ++l) if (aiBattle.GetLaneClass(l) == Lanes::LAND) return Lanes::LAND;
        return Lanes::BOT;
    }
    // The ground lane `pos` stands on (nearest sample), -1 none. O(lanes x SAMPLES).
    int LaneAt(const AIFloat3 &in pos) {
        int best = -1; float nearest = 1e30f;
        for (int l = 0; l < aiBattle.GetLaneCount(); ++l) {
            if (aiBattle.GetLaneClass(l) != GroundClass()) continue;
            const float d = pos.SqDistance2D(aiBattle.GetLanePoint(l, float(NearestSample(l, pos)) / float(SAMPLES)));
            if (d < nearest) { nearest = d; best = l; }
        }
        return best;
    }
    array<AIFloat3> Ahead(int lane, int from) {
        array<AIFloat3> path;
        for (int k = AiMax(0, from); k <= SAMPLES; ++k) path.insertLast(aiBattle.GetLanePoint(lane, float(k) / float(SAMPLES)));
        return path;
    }
    // (own + our squads on it) / enemy on the rest of `lane` from the squad's progress; 1e6 with no enemy.
    float Ratio(int squad, int lane, const AIFloat3 &in pos, float own, float &out enemy, float &out friends) {
        const array<AIFloat3> path = Ahead(lane, NearestSample(lane, pos));
        const float width = Global::BattleSquads::LaneWidth;
        enemy = aiMilitaryMgr.BattleSquadPathEnemy(path, width, Global::BattleSquads::LaneStaticWeight);
        friends = aiMilitaryMgr.BattleSquadPathFriends(path, width, squad);
        return enemy <= 0.0f ? 1.0e6f : (own + friends) / enemy;
    }

    // Owner 2026-11-25: stay on the own lane while it is winnable; move to the best other lane when
    // well behind there; come back once the own lane is even again. O(lanes x SAMPLES x contacts near).
    void CheckLane(uint i, CCircuitUnit@ m) {
        const int squad = ids[i];
        const float own = aiMilitaryMgr.BattleSquadValue(squad);
        if (own <= 0.0f || aiBattle.GetLaneCount() == 0) return;
        const AIFloat3 pos = m.GetPos(ai.frame);
        const int home = LaneAt(pos);
        if (home < 0) return;
        float enemy, friends;
        const int current = lanes[i] >= 0 ? lanes[i] : home;
        const float here = Ratio(squad, current, pos, own, enemy, friends);
        const bool held = switchedAt[i] >= 0 && ai.frame - switchedAt[i] < Global::BattleSquads::LaneHoldSeconds * SECOND;
        if (lanes[i] >= 0 && !held) {
            // back to our own lane once it is even again
            float e2, f2;
            const float back = Ratio(squad, home, pos, own, e2, f2);
            if (home != lanes[i] && back >= Global::BattleSquads::LaneSwitchBack) {
                GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " back to its own lane (ratio " + back + ")", 1);
                lanes[i] = -1; switchedAt[i] = ai.frame;
                return;
            }
        }
        if (here >= Global::BattleSquads::LaneSwitchBelow || held) return;
        int best = -1; float bestScore = 0.0f, bestRatio = 0.0f, bestEnemy = 0.0f, bestFriends = 0.0f;
        for (int l = 0; l < aiBattle.GetLaneCount(); ++l) {
            if (l == current || aiBattle.GetLaneClass(l) != GroundClass()) continue;
            float e, f;
            const float r = Ratio(squad, l, pos, own, e, f);
            const float score = r * (f > 0.0f ? Global::BattleSquads::LaneFriendBonus : 1.0f);
            if (best < 0 || score > bestScore) { best = l; bestScore = score; bestRatio = r; bestEnemy = e; bestFriends = f; }
        }
        if (best < 0 || bestRatio < Global::BattleSquads::LaneSwitchMin || bestRatio < here * Global::BattleSquads::LaneSwitchGain) {
            GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " behind on lane " + (current + 1) + " (own " + int(own)
                + " + friends " + int(friends) + " vs enemy " + int(enemy) + "), no better lane", 2);
            return;
        }
        GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " lane " + (current + 1) + " -> " + (best + 1) + ": own " + int(own)
            + " + friends " + int(friends) + " vs enemy " + int(enemy) + " (ratio " + here + "); there friends " + int(bestFriends)
            + " vs enemy " + int(bestEnemy) + " (ratio " + bestRatio + ")", 1);
        lanes[i] = best; switchedAt[i] = ai.frame;
    }

    // The lane a squad rallying at `rally` belongs to: ours when we hold a FRONT seat, else the
    // allied FRONT lane passing nearest the rally; -1 none. O(lanes x points).
    int HomeLane(const AIFloat3 &in rally) {
        const array<int>@ teams = CoverageLanes::LaneTeams();
        if (teams.find(ai.teamId) >= 0) return ai.teamId;
        int best = -1; float nearest = 1e30f;
        for (uint t = 0; t < teams.length(); ++t) {
            array<AIFloat3>@ path = CoverageLanes::LaneOf(teams[t]);
            if (path is null) continue;
            float d;
            CoverageLanes::Progress(path, rally, d);
            if (d < nearest) { nearest = d; best = teams[t]; }
        }
        return best;
    }
    // The rest of a lane from the squad's place, one point per LaneSampleStep elmos. O(points).
    array<AIFloat3> AheadOn(array<AIFloat3>@ path, const AIFloat3 &in pos) {
        array<AIFloat3> pts;
        float off;
        const float at = CoverageLanes::Progress(path, pos, off);
        const float len = CoverageLanes::Length(path);
        const float step = AiMax(100.0f, Global::BattleSquads::LaneSampleStep);
        int index;
        for (float d = at; d <= len; d += step) pts.insertLast(CoverageLanes::PointAt(path, d, index));
        pts.insertLast(path[path.length() - 1]);
        return pts;
    }
    float RatioOn(int squad, array<AIFloat3>@ path, const AIFloat3 &in pos, float own, float &out enemy, float &out friends) {
        const array<AIFloat3> ahead = AheadOn(path, pos);
        const float width = Global::BattleSquads::LaneWidth;
        enemy = aiMilitaryMgr.BattleSquadPathEnemy(ahead, width, Global::BattleSquads::LaneStaticWeight);
        friends = aiMilitaryMgr.BattleSquadPathFriends(ahead, width, squad);
        return enemy <= 0.0f ? 1.0e6f : (own + friends) / enemy;
    }

    // Owner 2026-11-25/30: the lane rule on the FRONT lanes. Stay on the squad's own lane while it is
    // winnable; well behind there, move to the allied lane with the best ratio (friends preferred);
    // back home once the own lane is even again. O(lanes x samples x contacts near).
    void CheckCorridor(uint i, CCircuitUnit@ m) {
        const int squad = ids[i];
        const float own = aiMilitaryMgr.BattleSquadValue(squad);
        if (own <= 0.0f) return;
        const AIFloat3 pos = m.GetPos(ai.frame);
        array<AIFloat3>@ current = CoverageLanes::LaneOf(laneTeams[i]);
        array<AIFloat3>@ home = CoverageLanes::LaneOf(homeTeams[i]);
        if (home is null) { homeTeams[i] = HomeLane(pos); laneTeams[i] = homeTeams[i]; return; }   // that FRONT's lane is gone
        if (current is null) { laneTeams[i] = homeTeams[i]; @current = home; }
        float enemy, friends;
        const float here = RatioOn(squad, current, pos, own, enemy, friends);
        const bool held = switchedAt[i] >= 0 && ai.frame - switchedAt[i] < Global::BattleSquads::LaneHoldSeconds * SECOND;
        if (laneTeams[i] != homeTeams[i] && !held) {
            float e2, f2;
            const float back = RatioOn(squad, home, pos, own, e2, f2);
            if (back >= Global::BattleSquads::LaneSwitchBack) {
                GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " back to its own lane (ratio " + back + ")", 1);
                laneTeams[i] = homeTeams[i]; switchedAt[i] = ai.frame;
                return;
            }
        }
        if (here >= Global::BattleSquads::LaneSwitchBelow || held) return;
        const array<int>@ teams = CoverageLanes::LaneTeams();
        int best = -1; float bestScore = 0.0f, bestRatio = 0.0f, bestEnemy = 0.0f, bestFriends = 0.0f;
        for (uint t = 0; t < teams.length(); ++t) {
            if (teams[t] == laneTeams[i]) continue;
            array<AIFloat3>@ path = CoverageLanes::LaneOf(teams[t]);
            if (path is null) continue;
            if (Global::BattleSquads::LaneMaxDetour > 0.0f) {   // owner 2026-12-16: never switch to a lane across water
                float progress, straight;
                const float r = LaneJoin(squad, path, pos, progress, straight);
                if (r == -1.0f || Circuitous(r, straight)) continue;
            }
            float e, f;
            const float r = RatioOn(squad, path, pos, own, e, f);
            const float score = r * (f > 0.0f ? Global::BattleSquads::LaneFriendBonus : 1.0f);
            if (best < 0 || score > bestScore) { best = teams[t]; bestScore = score; bestRatio = r; bestEnemy = e; bestFriends = f; }
        }
        if (best < 0 || bestRatio < Global::BattleSquads::LaneSwitchMin || bestRatio < here * Global::BattleSquads::LaneSwitchGain) {
            GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " behind on team " + laneTeams[i] + "'s lane (own " + int(own)
                + " + friends " + int(friends) + " vs enemy " + int(enemy) + "), no better lane", 2);
            return;
        }
        GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " lane of team " + laneTeams[i] + " -> team " + best + ": own " + int(own)
            + " + friends " + int(friends) + " vs enemy " + int(enemy) + " (ratio " + here + "); there friends " + int(bestFriends)
            + " vs enemy " + int(bestEnemy) + " (ratio " + bestRatio + ")", 1);
        laneTeams[i] = best; switchedAt[i] = ai.frame;
    }

    // ==================== Lane chaining (owner 2026-12-03) ====================

    // A chain lane's point at progress t (0 our side .. 1 its enemy-side end).
    AIFloat3 ChainPoint(int kind, int id, bool reverse, float t) {
        if (kind == CHAIN_CORRIDOR) return aiBattle.CorridorPoint(id, reverse ? 1.0f - t : t);
        return aiBattle.GetLanePoint(id, t);
    }
    // The sample (0..SAMPLES) of a chain lane nearest `pos`. O(SAMPLES).
    int ChainSample(int kind, int id, bool reverse, const AIFloat3 &in pos) {
        int best = 0; float nearest = 1e30f;
        for (int k = 0; k <= SAMPLES; ++k) {
            const AIFloat3 p = ChainPoint(kind, id, reverse, float(k) / float(SAMPLES));
            if (p.x < 0.0f) continue;
            const float d = pos.SqDistance2D(p);
            if (d < nearest) { nearest = d; best = k; }
        }
        return best;
    }
    // The end of the lane the squad attacks while not chained, false when it follows no lane:
    // a switched lane, else the lane Military::AiGroundObjective walks (FRONT's front lane, else
    // the best bot lane), else the enemy start it heads for. O(1) (BestLane: O(lanes)).
    bool CurrentEnd(uint i, bool dive, AIFloat3 &out end) {
        if (dive) {
            if (committedPush[i] && lanes[i]>=0) { end=aiBattle.GetLanePoint(lanes[i],1.0f); return end.x>=0.0f; }
            // its backline start (Backline), from where the squad is now: on its first update goals[i] is
            // still the rally, which would read as an arrival
            CCircuitUnit@ lead = ai.GetTeamUnit(aiMilitaryMgr.BattleSquadMember(ids[i]));
            end = Backline(lead is null ? goals[i] : lead.GetPos(ai.frame), goals[i]);
            return end.x >= 0.0f;
        }
        // owner 2026-11-30 branch: the FRONT lane the squad walks (laneTeams) ends at its last point
        if (laneTeams[i] >= 0) {
            array<AIFloat3>@ path = CoverageLanes::LaneOf(laneTeams[i]);
            if (path !is null && path.length() > 0) { end = path[path.length() - 1]; return end.x >= 0.0f; }
        }
        if (lanes[i] >= 0) { end = aiBattle.GetLanePoint(lanes[i], 1.0f); return end.x >= 0.0f; }
        if (Global::AISettings::Role == AiRole::FRONT && aiBattle.ArmyFrontLanesEnabled() && aiBattle.GetFrontLaneLength() > 0.0f) {
            end = aiBattle.GetFrontLanePoint(aiBattle.GetFrontLaneLength());
            return end.x >= 0.0f;
        }
        const int lane = Lanes::BestLane(Lanes::BOT);
        if (lane >= 0) { end = aiBattle.GetLanePoint(lane, 1.0f); return end.x >= 0.0f; }
        // no lane: AiGroundObjective heads for the nearest enemy start, so that start is the end
        // (never goals[i]: at launch that is still the rally in our base)
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        if (starts.length() == 0) return false;
        CCircuitUnit@ m = ai.GetTeamUnit(aiMilitaryMgr.BattleSquadMember(ids[i]));
        const AIFloat3 from = m is null ? goals[i] : m.GetPos(ai.frame);
        float best = 1e30f;
        for (uint k = 0; k < starts.length(); ++k) {
            const float d = from.SqDistance2D(starts[k]);
            if (d < best) { best = d; end = starts[k]; }
        }
        return true;
    }
    bool Taken(uint i, const AIFloat3 &in end) {
        const float same = Global::BattleSquads::ChainSameEnd * Global::BattleSquads::ChainSameEnd;
        for (uint r = 0; r < reached[i].length(); ++r) if (reached[i][r].SqDistance2D(end) < same) return true;
        return false;
    }
    // One live non-flying member of each unit type in the squad: the movetypes a lane must suit.
    // O(owned units); runs only when a squad picks its next lane.
    array<CCircuitUnit@>@ Movers(int squad) {
        array<CCircuitUnit@>@ movers = array<CCircuitUnit@>();
        array<int> defs;
        array<Id>@ owned = ai.GetOwnedUnitIds();
        if (owned is null) return movers;
        for (uint k = 0; k < owned.length(); ++k) {
            if (aiMilitaryMgr.BattleSquadOf(owned[k]) != squad) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(owned[k]);
            if (u is null || u.circuitDef is null || u.circuitDef.IsAbleToFly()) continue;
            const int def = int(u.circuitDef.id);
            if (defs.find(def) >= 0) continue;
            defs.insertLast(def); movers.insertLast(u);
        }
        return movers;
    }
    bool Reachable(array<CCircuitUnit@>@ movers, const AIFloat3 &in p) {
        for (uint k = 0; k < movers.length(); ++k)
            if (!aiTerrainMgr.CanReachAt(movers[k], p, Global::BattleSquads::ChainReachRange)) return false;
        return true;
    }

    // Lane-chain state per squad, every update (30 frames). O(1) until it reaches an end; then
    // Next: O(owned units + (lanes + corridors) x (SAMPLES + reached + movers)).
    void Chain(uint i, const AIFloat3 &in pos, bool dive) {
        const float arrive = Global::BattleSquads::ChainArriveRadius * Global::BattleSquads::ChainArriveRadius;
        if (chainKind[i] == CHAIN_NONE && chainRetry[i] < 0) {
            AIFloat3 end;
            if (!CurrentEnd(i, dive, end) || pos.SqDistance2D(end) > arrive) return;
            // an end in our own base is no lane end (g1 12-03: false arrival at the rally on launch)
            if (Global::Map::StartPos.SqDistance2D(end) < 4.0f * arrive) return;
            Reach(i, end, "its lane");
            Next(i, pos);
            return;
        }
        if (chainKind[i] != CHAIN_NONE) {
            if (pos.SqDistance2D(chainEnd[i]) > arrive) return;
            Reach(i, chainEnd[i], (chainKind[i] == CHAIN_CORRIDOR ? "corridor " : "lane ") + (chainId[i] + 1));
            Next(i, pos);
            return;
        }
        if (ai.frame < chainRetry[i]) return;
        // (owner 2026-12-16: a pressing-on squad is marching, not holding; Update forgets its ends once none is left)
        if (ai.frame - chainHeldSince[i] >= Global::BattleSquads::ChainRevisitSeconds * SECOND && reached[i].length() > 1
            && pressOn.find(ids[i]) < 0) {
            // after a long hold the enemy may have come back: the ends it took become targets again
            const AIFloat3 last = reached[i][reached[i].length() - 1];
            reached[i].resize(0); reached[i].insertLast(last);
            GenericHelpers::LogUtil("[BattleSquads] squad " + ids[i] + " chain: held " + ((ai.frame - chainHeldSince[i]) / SECOND)
                + " s, revisits the lane ends it took", 1);
        }
        Next(i, pos);
    }
    void Reach(uint i, const AIFloat3 &in end, const string &in what) {
        if (!Taken(i, end)) reached[i].insertLast(end);
        GenericHelpers::LogUtil("[BattleSquads] squad " + ids[i] + " chain: reached the end of " + what + " at ("
            + int(end.x) + ", " + int(end.z) + "), " + reached[i].length() + " end(s) taken", 1);
    }
    // Pick the nearest ground lane not yet taken that every member can reach; else hold.
    void Next(uint i, const AIFloat3 &in pos) {
        const int squad = ids[i];
        array<CCircuitUnit@>@ movers = Movers(squad);
        const float maxDist = Global::BattleSquads::ChainMaxDistance;
        float best = maxDist * maxDist;
        int bestKind = CHAIN_NONE, bestId = -1; bool bestReverse = false; AIFloat3 bestEnd;
        for (int l = 0; l < aiBattle.GetLaneCount(); ++l) {
            const int cls = aiBattle.GetLaneClass(l);
            if (cls != Lanes::LAND && cls != Lanes::BOT) continue;
            AIFloat3 end;
            const float d = Consider(i, pos, movers, CHAIN_LANE, l, false, best, end);
            if (d < 0.0f) continue;
            best = d; bestKind = CHAIN_LANE; bestId = l; bestReverse = false; bestEnd = end;
        }
        if (aiBattle.CorridorRevision() > 0) {
            const AIFloat3 home = Global::Map::StartPos;
            const AIFloat3 enemy = Lanes::NearestEnemyStart(home);
            const array<int> classes = {Lanes::LAND, Lanes::BOT};
            for (uint c = 0; c < classes.length(); ++c) {
                array<int>@ corridors = aiBattle.CorridorsForClass(classes[c], home, enemy, Global::BattleSquads::ChainCorridorMinWidth);
                if (corridors is null) continue;
                for (uint k = 0; k < corridors.length(); ++k) {
                    const AIFloat3 p0 = aiBattle.CorridorPoint(corridors[k], 0.0f), p1 = aiBattle.CorridorPoint(corridors[k], 1.0f);
                    if (p0.x < 0.0f || p1.x < 0.0f) continue;
                    // walked toward its end on the enemy side: the end farther from our start
                    const bool reverse = home.SqDistance2D(p0) > home.SqDistance2D(p1);
                    AIFloat3 end;
                    const float d = Consider(i, pos, movers, CHAIN_CORRIDOR, corridors[k], reverse, best, end);
                    if (d < 0.0f) continue;
                    best = d; bestKind = CHAIN_CORRIDOR; bestId = corridors[k]; bestReverse = reverse; bestEnd = end;
                }
            }
        }
        if (bestKind != CHAIN_NONE) {
            GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " chain: attacks " + (bestKind == CHAIN_CORRIDOR ? "corridor " : "lane ")
                + (bestId + 1) + " next (" + int(sqrt(best)) + " away, end (" + int(bestEnd.x) + ", " + int(bestEnd.z) + "), "
                + movers.length() + " movetype(s) checked)", 1);
            chainKind[i] = bestKind; chainId[i] = bestId; chainReverse[i] = bestReverse; chainEnd[i] = bestEnd;
            chainRetry[i] = -1; chainHeldSince[i] = -1;
            lanes[i] = -1;
            return;
        }
        if (chainRetry[i] < 0) {
            chainHeldSince[i] = ai.frame;
            if (reached[i].length() > 0) chainEnd[i] = reached[i][reached[i].length() - 1];
            GenericHelpers::LogUtil("[BattleSquads] squad " + squad + " chain: no land lane within " + int(maxDist)
                + " left to attack, holds at (" + int(chainEnd[i].x) + ", " + int(chainEnd[i].z) + ")", 1);
        }
        chainKind[i] = CHAIN_NONE;
        chainRetry[i] = ai.frame + AiMax(1, Global::BattleSquads::ChainRetrySeconds) * SECOND;
    }
    // The squared distance to a lane's nearest point when it beats `best`, is not taken and every
    // movetype reaches its entry and end; else -1. O(SAMPLES + reached + movers).
    float Consider(uint i, const AIFloat3 &in pos, array<CCircuitUnit@>@ movers, int kind, int id, bool reverse,
                   float best, AIFloat3 &out end) {
        end = ChainPoint(kind, id, reverse, 1.0f);
        if (end.x < 0.0f || Taken(i, end)) return -1.0f;
        const float same = Global::BattleSquads::ChainSameEnd * Global::BattleSquads::ChainSameEnd;
        if (pos.SqDistance2D(end) < same) return -1.0f;   // where it stands: nothing to attack toward
        const int k = ChainSample(kind, id, reverse, pos);
        const AIFloat3 entry = ChainPoint(kind, id, reverse, float(k) / float(SAMPLES));
        const float d = pos.SqDistance2D(entry);
        if (d >= best) return -1.0f;
        if (!Reachable(movers, entry) || !Reachable(movers, end)) return -1.0f;   // not by land for every movetype
        // owner 2026-12-16 circuitous routes: an entry reached only by a long bypass is no next lane
        if (Global::BattleSquads::LaneMaxDetour > 0.0f && Circuitous(aiMilitaryMgr.BattleSquadRoute(ids[i], entry), sqrt(d))) return -1.0f;
        return d;
    }

    void Load() {
        ids.resize(0); goals.resize(0); lanes.resize(0); switchedAt.resize(0); nextCheck.resize(0);
        homeTeams.resize(0); laneTeams.resize(0);
        laneAt.resize(0); laneAtTeam.resize(0);
        heldGoal.resize(0); heldSince.resize(0);
        committedPush.resize(0);
        chainKind.resize(0); chainId.resize(0); chainReverse.resize(0); chainEnd.resize(0);
        chainRetry.resize(0); chainHeldSince.resize(0); reached.resize(0);
    }
}
