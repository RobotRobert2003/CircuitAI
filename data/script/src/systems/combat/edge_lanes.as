// Edge lanes (owner, 2026-10-17): two FRONTs each build one spam lab that sends
// its units down one edge of the map.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../team/roster.as"

/******************************************************************************

EDGE LANES

Two special spam lanes, one along each side edge of the map. The axis runs
from the centre of our team's starts to the centre of the enemy team's starts;
"left" and "right" are the two sides of it.

  rally 1   on the map edge on that side, EdgeFirstShare (1/3) of the way
            along the axis toward the enemy
  rally 2   on the same edge, EdgeSecondShare (2/3) of the way
  rally 3   the far corner on that side (the map corner furthest along the
            axis and toward that edge)
  rally 4   the enemy's other back corner, across the map from rally 3
            (Spam::AppendEnemyCorner, owner 2026-10-24): the lane is an L.
            Left out when no playable ground is found near it

Owner, 2026-10-25: with Global::Spam::RimEnabled the rallies come from the
playable rim instead (Rim, RimEnds): the rim on the lane's side at the two
shares (left out where that side has none, e.g. sea), the end of the enemy's
back edge on the lane's side, then the jackknife to the back edge's other end.
The rectangle points above remain the fallback when no back edge is found.

Owner, 2026-10-26 (Global::Spam::RimReturnEnabled): two more points run back
along that same back edge: its middle, then its first end again (the corner
nearest where the lane reached it), so the run sweeps the enemy's back side.

Each point is pulled inward from the edge (map corner toward the centre) until
it stands in the spam unit's own movement area reachable from its lab: the
same test Spam uses for its routes (CanTraverse), so a rally point is never on
a cliff, in deep water or outside the playable ground.

The lanes are given to two FRONTs: of the team's FRONT SMRTBARbs (this one
and the roster), the one furthest to the left of the axis takes the left lane
and the one furthest to the right takes the right lane. A lone FRONT takes
the lane on its own side. Every FRONT computes the same order from the same
starts, so no message is needed.

Each lane's FRONT builds one spam cluster the way TECH builds its spam labs
(D-114/D-119): two construction turrets directly behind the planned lab, the
turrets first, then the lab (a T1 bot lab, or a T1 vehicle plant when
EdgeVehicleLab). Native placement: FRONT has no layout reservations, so the
lab faces the way native would face it (toward the map centre) and the
turrets are ordered behind that.

The lane starts (cluster, then production) once FRONT has a finished T2
factory and has held EdgeMinMetalIncome (60) and EdgeMinEnergyIncome for 10 s;
below ReleaseFraction of them it pauses. The lab produces
Spam::SpamUnitFor(lab) on repeat (native repeat recruit, as
Spam::FactoryMakeTask) while the lane is on. Its units take the lane as their factory route
(Spam::SendFactoryRoute: a T1 lab gets the whole lane, owner 2026-12-06) and join
the lab's Spam route task (Spam::RouteFor / MilitaryMakeTask), which holds
them on the lane and at the far corner. The edge lab is not one of Spam's
income-scaled pumps: it never counts toward LabsWanted, never takes a spread
lane, and is never lent to heavy delivery.

******************************************************************************/
namespace EdgeLanes {
    int lane = 0;               // -1 left, +1 right, 0 none
    bool decided = false;
    bool funded = false;
    AIFloat3 site(-1.0f, 0.0f, -1.0f);   // the planned lab's centre
    int facing = 0;
    array<AIFloat3> turretSite;
    array<IUnitTask@> turretTask(2);
    array<int> turretFrame = {-1, -1};
    array<int> turretOrder = {-1, -1};   // the last order's frame
    array<int> turretFails = {0, 0};     // orders that died with no turret
    IUnitTask@ labTask;
    int labOrderFrame = -1;
    int labId = -1;
    // Played 2026-10-20 (White Fire Remake, team 15): native placed each lane lab
    // on the nearest free footprint, more than 96 elmos off the planned site, so
    // Lab() never knew it; the order was sent again 273 times, 10 extra labs went
    // up and the lane never spammed. The lab the order raised is now adopted, at
    // most EdgeLabOrders orders are sent, and an order that dies with no frame
    // waits EdgeLabRetrySeconds (EdgeLabDeadOrders of them end the lane)
    int labOrders = 0;          // lab orders sent for this lane
    int labDeadOrders = 0;      // lab orders that died with no frame
    int labRetryFrame = -1;     // no new lab order before this frame
    bool labGaveUp = false;
    const int EdgeLabOrders = 2;
    const int EdgeLabDeadOrders = 3;
    const int EdgeLabRetrySeconds = 60;
    IUnitTask@ repeat;
    int planFrame = -100000;
    array<AIFloat3> badSites;   // sites whose turret spots the engine kept refusing
    int routeSent = -1;         // Spam::routesVersion last given to the lab as its factory route
    array<AIFloat3> rally;      // the lane's three rally points, from the lab

    bool Enabled()
    {
        return Global::Spam::EdgeLanesEnabled && Global::AISettings::Role == AiRole::FRONT && Spam::IsEnabled();
    }

    // ---------------------------------------------------------------- geometry

    AIFloat3 Centre(const array<AIFloat3> &in ps)
    {
        float x = 0.0f, z = 0.0f;
        for (uint i = 0; i < ps.length(); ++i) { x += ps[i].x; z += ps[i].z; }
        const float n = float(AiMax(1, int(ps.length())));
        return AIFloat3(x / n, 0.0f, z / n);
    }

    // Our team's starts and the enemy's
    void Starts(array<AIFloat3> &out ours, array<AIFloat3> &out theirs)
    {
        ours = Lanes::ScriptStarts(false);
        if (ours.length() == 0) {
            ours.insertLast(Global::Map::StartPos);
            array<Team::Roster::Entry@>@ allies = Team::Roster::All();
            for (uint i = 0; i < allies.length(); ++i) ours.insertLast(allies[i].startPos);
        }
        theirs = Lanes::EnemyStarts();
    }
    // Our team's centre S, the enemy's centre E; false without an enemy.
    bool Ends(AIFloat3 &out s, AIFloat3 &out e)
    {
        array<AIFloat3> ours, theirs;
        Starts(ours, theirs);
        s = Centre(ours);
        e = (theirs.length() > 0) ? Centre(theirs) : Spam::_MirrorOfStart();
        return MapHelpers::SqDist(s, e) > 1.0f;
    }
    void Axis(const AIFloat3 &in s, const AIFloat3 &in e, float &out ax, float &out az, float &out nx, float &out nz)
    {
        ax = e.x - s.x; az = e.z - s.z;
        const float len = sqrt(ax * ax + az * az);
        ax /= len; az /= len;
        nx = -az; nz = ax;
    }

    bool InBounds(const AIFloat3 &in p)
    {
        const float m = Global::Spam::EdgeMargin;
        return p.x >= m && p.z >= m && p.x <= float(AiTerrainWidth()) - m && p.z <= float(AiTerrainHeight()) - m;
    }
    // Playable for the spam unit: inside the margin and in its movement area,
    // reachable from the lab (as Spam's routes test every waypoint)
    bool Playable(CCircuitDef@ d, const AIFloat3 &in from, const AIFloat3 &in p)
    {
        return InBounds(p) && aiTerrainMgr.CanTraverse(d, from, p);
    }
    // From `p` toward `to`, 128 elmos a step: the first playable point
    AIFloat3 PullIn(CCircuitDef@ d, const AIFloat3 &in from, const AIFloat3 &in p, const AIFloat3 &in to)
    {
        const float dx = to.x - p.x, dz = to.z - p.z;
        const float len = sqrt(dx * dx + dz * dz);
        const int steps = int(len / 128.0f);
        for (int k = 0; k <= steps; ++k) {
            const float f = (len < 1.0f) ? 0.0f : float(k) * 128.0f / len;
            const AIFloat3 q(p.x + dx * f, 0.0f, p.z + dz * f);
            if (Playable(d, from, q)) return q;
        }
        return AIFloat3(-1.0f, 0.0f, -1.0f);
    }
    // The edge on side `s` at `share` of the way from S to E: straight out
    // sideways from the axis point to the margin, then pulled back inward
    AIFloat3 EdgePoint(CCircuitDef@ d, const AIFloat3 &in from, const AIFloat3 &in s0, const AIFloat3 &in e0, int s, float share)
    {
        float ax, az, nx, nz;
        Axis(s0, e0, ax, az, nx, nz);
        const AIFloat3 p(s0.x + (e0.x - s0.x) * share, 0.0f, s0.z + (e0.z - s0.z) * share);
        const float dx = nx * float(s), dz = nz * float(s);
        const float m = Global::Spam::EdgeMargin;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        float t = 1.0e30f;
        if (dx > 0.001f) t = AiMin(t, (w - m - p.x) / dx);
        if (dx < -0.001f) t = AiMin(t, (m - p.x) / dx);
        if (dz > 0.001f) t = AiMin(t, (h - m - p.z) / dz);
        if (dz < -0.001f) t = AiMin(t, (m - p.z) / dz);
        if (t > 1.0e29f || t < 0.0f) t = 0.0f;
        const AIFloat3 edge(p.x + dx * t, 0.0f, p.z + dz * t);
        return PullIn(d, from, edge, p);
    }
    // The far corner on side `s`: the margin corner furthest along (axis + side)
    AIFloat3 CornerPoint(CCircuitDef@ d, const AIFloat3 &in from, const AIFloat3 &in s0, const AIFloat3 &in e0, int s)
    {
        float ax, az, nx, nz;
        Axis(s0, e0, ax, az, nx, nz);
        const float m = Global::Spam::EdgeMargin;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        const array<float> cx = { m, w - m, m, w - m }, cz = { m, m, h - m, h - m };
        int best = 0;
        float bestScore = -1.0e30f;
        for (int i = 0; i < 4; ++i) {
            const float score = (cx[i] - s0.x) * (ax + nx * float(s)) + (cz[i] - s0.z) * (az + nz * float(s));
            if (score > bestScore) { bestScore = score; best = i; }
        }
        return PullIn(d, from, AIFloat3(cx[best], 0.0f, cz[best]), AIFloat3(w * 0.5f, 0.0f, h * 0.5f));
    }
    // ---------------------------------------------------------------- the playable rim
    // Owner, 2026-10-25: on diagonal maps the rectangle's corners are sea, cliff or our
    // own side (Supreme Isthmus sent every lane's last leg beside our own TACTICAL
    // start; Sulphur Springs' 45-degree axis picked the empty right edge). Lanes now
    // end on the enemy's back edge of the playable rim and jackknife along it.
    // The rim: the map edge clockwise from the top-left corner, one sample every
    // RimStep, each pulled straight in (128 elmos a step, at most RimDepth) to the
    // first Playable point; a sample with none is a gap (x < 0). Cost: one build per
    // spam def and 1024-elmo lab cell, at most 4 * (size / RimStep) * (RimDepth / 128
    // + 1) cached area lookups (~2,500 on a 12288 map), cached for the game; every
    // later lane rebuild reads it, O(samples).
    dictionary rimByKey;   // def name | lab cell -> array<AIFloat3>@
    array<AIFloat3>@ Rim(CCircuitDef@ d, const AIFloat3 &in from)
    {
        const string key = d.GetName() + "|" + int(from.x / 1024.0f) + "," + int(from.z / 1024.0f);
        array<AIFloat3>@ rim = null;
        if (rimByKey.get(key, @rim) && rim !is null) return rim;
        @rim = array<AIFloat3>();
        const float m = Global::Spam::EdgeMargin;
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        const float step = AiMax(64.0f, Global::Spam::RimStep);
        const int depth = int(Global::Spam::RimDepth / 128.0f);
        // top (inward +z), right (-x), bottom (-z), left (+x)
        const array<float> x0 = { m, w - m, w - m, m }, z0 = { m, m, h - m, h - m };
        const array<float> dx = { 1.0f, 0.0f, -1.0f, 0.0f }, dz = { 0.0f, 1.0f, 0.0f, -1.0f };
        const array<float> ix = { 0.0f, -1.0f, 0.0f, 1.0f }, iz = { 1.0f, 0.0f, -1.0f, 0.0f };
        int found = 0;
        for (int e = 0; e < 4; ++e) {
            const float len = (dx[e] != 0) ? (w - 2.0f * m) : (h - 2.0f * m);
            const int n = int(len / step);
            for (int k = 0; k < n; ++k) {
                const float x = x0[e] + dx[e] * float(k) * step, z = z0[e] + dz[e] * float(k) * step;
                AIFloat3 got(-1.0f, 0.0f, -1.0f);
                for (int j = 0; j <= depth; ++j) {
                    const AIFloat3 q(x + ix[e] * float(j) * 128.0f, 0.0f, z + iz[e] * float(j) * 128.0f);
                    if (Playable(d, from, q)) { got = q; ++found; break; }
                }
                rim.insertLast(got);
            }
        }
        rimByKey.set(key, @rim);
        GenericHelpers::LogUtil("[EdgeLanes] playable rim for " + key + ": " + found + " of " + rim.length() + " samples", 1);
        return rim;
    }
    float Median(array<float> v)
    {
        if (v.length() == 0) return 0.0f;
        v.sortAsc();
        return v[v.length() / 2];
    }
    float NearestSq(const AIFloat3 &in p, const array<AIFloat3> &in ps)
    {
        float best = 1.0e30f;
        for (uint i = 0; i < ps.length(); ++i) best = AiMin(best, MapHelpers::SqDist(p, ps[i]));
        return best;
    }
    // From rim sample i1, follow the rim both ways through the back (back or behind
    // samples), over short gaps; ends[0] the last sample reached going +1, ends[1] going -1.
    // Owner, 2026-10-30 (Starwatcher): a gap is also a playable sample that is not back but
    // not an ally's either - the map's corner sample, just past RimBackReach of every enemy
    // start, cut the left edge lane's walk there, so it never crossed to the far corner.
    // O(samples).
    void Walk(const array<AIFloat3> &in rim, const array<bool> &in back, const array<bool> &in behind,
        const array<AIFloat3> &in theirs, const array<AIFloat3> &in ours, int i1, array<int> &inout ends)
    {
        const int n = int(rim.length());
        ends[0] = i1; ends[1] = i1;
        for (int k = 0; k < 2; ++k) {
            const int dir = (k == 0) ? 1 : -1;
            int j = i1, gap = 0;
            for (int c = 0; c < n; ++c) {
                j = (j + dir + n) % n;
                if (back[j] || behind[j]) { ends[k] = j; gap = 0; }
                else if (gap < Global::Spam::RimGapSamples
                    && (rim[j].x < 0.0f || NearestSq(rim[j], theirs) < NearestSq(rim[j], ours))) ++gap;
                else {
                    // owner, 2026-11-08 (The Tartar Steppe): the top-left corner is
                    // unreachable for 5-6 samples, but the rim either side of it (pulled
                    // in) stands ~600 apart. Bridge such a pocket: the next back/behind
                    // sample within RimBridgeSamples whose point is within RimBridgeReach
                    // of the walk's last one. O(RimBridgeSamples) per break.
                    int next = -1, skipped = 0, q = j;
                    for (int b = 1; b <= Global::Spam::RimBridgeSamples; ++b) {
                        q = (q + dir + n) % n;
                        if (q == i1) break;
                        if ((back[q] || behind[q]) && MapHelpers::SqDist(rim[q], rim[ends[k]])
                            <= Global::Spam::RimBridgeReach * Global::Spam::RimBridgeReach) { next = q; skipped = b; break; }
                    }
                    if (next < 0) break;
                    c += skipped;   // the skipped samples count toward the one lap
                    j = next; ends[k] = j; gap = 0;
                }
            }
        }
    }
    dictionary rimTurn;    // lane key -> +1 / -1, the random side for a lane ending mid-back
    // The lane's end on the enemy's back edge and its jackknife along it (turn.x < 0:
    // none). `toward`: a point on the lane's own line (sideways place); or, with
    // `sideSign` != 0, the end of the back edge furthest on that side (edge lanes).
    // False when no back edge is found (the caller keeps the rectangle logic).
    bool RimEnds(CCircuitDef@ d, const AIFloat3 &in from, const AIFloat3 &in toward, int sideSign,
        const string &in key, AIFloat3 &out end, AIFloat3 &out turn)
    {
        AIFloat3 mid, home;
        return RimEnds(d, from, toward, sideSign, key, end, turn, mid, home);
    }
    // Owner, 2026-10-26: after the jackknife the lane runs back along the same back
    // edge, `mid` the back edge's middle sample and `home` its other end (the corner
    // nearest where the lane first reached it), so the run sweeps the whole enemy
    // back side twice. Both x < 0 when there is no turn or Spam::RimReturnEnabled is
    // off; `mid` also when it would stand within 400 of the turn or home. Rim samples,
    // so playable and reachable from the lab like the rest. Cost: O(rim samples).
    bool RimEnds(CCircuitDef@ d, const AIFloat3 &in from, const AIFloat3 &in toward, int sideSign,
        const string &in key, AIFloat3 &out end, AIFloat3 &out turn, AIFloat3 &out mid, AIFloat3 &out home)
    {
        end = AIFloat3(-1.0f, 0.0f, -1.0f); turn = end; mid = end; home = end;
        if (!Global::Spam::RimEnabled || d is null) return false;
        array<AIFloat3> ours, theirs;
        Starts(ours, theirs);
        if (theirs.length() == 0) return false;
        const AIFloat3 s0 = Centre(ours), e0 = Centre(theirs);
        if (MapHelpers::SqDist(s0, e0) <= 1.0f) return false;
        float ax, az, nx, nz;
        Axis(s0, e0, ax, az, nx, nz);
        array<float> ea, es;
        for (uint i = 0; i < theirs.length(); ++i) {
            ea.insertLast((theirs[i].x - s0.x) * ax + (theirs[i].z - s0.z) * az);
            es.insertLast((theirs[i].x - s0.x) * nx + (theirs[i].z - s0.z) * nz);
        }
        const float backAlong = Median(ea), enemySide = Median(es);
        const float reach = Global::Spam::RimBackReach * Global::Spam::RimBackReach;
        array<AIFloat3>@ rim = Rim(d, from);
        const int n = int(rim.length());
        array<bool> back(n);
        array<bool> behind(n);
        const float ts = (toward.x - s0.x) * nx + (toward.z - s0.z) * nz;
        int i1 = -1;
        float best = 1.0e30f;
        for (int i = 0; i < n; ++i) {
            const AIFloat3 p = rim[i];
            back[i] = false; behind[i] = false;
            if (p.x < 0.0f) continue;
            const float al = (p.x - s0.x) * ax + (p.z - s0.z) * az;
            if (al < backAlong) continue;
            const float de = NearestSq(p, theirs);
            if (de >= NearestSq(p, ours)) continue;   // never an ally's ground
            // owner, 2026-11-08 (The Tartar Steppe): the enemy starts stand 1,950-2,230
            // from the rim, so RimBackReach kept only the corner spawns' stretches and
            // both edge lanes turned near their corner. Behind the median enemy start
            // and nearer an enemy than us, the walk (and its middle) goes on past the
            // reach; the reach still picks where the lane first meets the back.
            behind[i] = true;
            if (de > reach) continue;
            back[i] = true;
        }
        // Owner, 2026-11-12 (Proving Grounds, team 8's left edge lane): the end can stand on
        // a short piece of back rim cut off from the rest of the back edge (the bottom rim
        // at (3128,12856), ~1,700 from the left edge's back across an unplayable south-west
        // corner), so the walk found no turn and the lane had no jackknife and no return.
        // A walk whose two ends stand within RimMinSweep of each other is such a piece: its
        // samples are left out and the next best end is tried, at most RimEndTries ends;
        // when none sweeps that far the longest walk is kept. Cost: O(tries * samples).
        array<bool> skip(n);
        for (int i = 0; i < n; ++i) skip[i] = false;
        array<int> ends = { -1, -1 };
        int bestI1 = -1;
        float bestSweep = -1.0f;
        array<int> bestEnds = { -1, -1 };
        int tried = 0;
        for (int attempt = 0; attempt < AiMax(1, Global::Spam::RimEndTries); ++attempt) {
            i1 = -1;
            best = 1.0e30f;
            for (int i = 0; i < n; ++i) {
                if (!back[i] || skip[i]) continue;
                const AIFloat3 p = rim[i];
                const float al = (p.x - s0.x) * ax + (p.z - s0.z) * az;
                const float sd = (p.x - s0.x) * nx + (p.z - s0.z) * nz;
                // where the lane's line meets the back (a little deeper wins), or its far end on the lane's side
                const float score = (sideSign != 0) ? -sd * float(sideSign) : abs(sd - ts) - 0.25f * al;
                if (score < best) { best = score; i1 = i; }
            }
            if (i1 < 0) break;
            Walk(rim, back, behind, theirs, ours, i1, ends);
            ++tried;
            // the longest chord from the end (the turn is one of the two walk ends)
            const float sweep = sqrt(AiMax(MapHelpers::SqDist(rim[ends[0]], rim[i1]), MapHelpers::SqDist(rim[ends[1]], rim[i1])));
            if (sweep > bestSweep) { bestSweep = sweep; bestI1 = i1; bestEnds[0] = ends[0]; bestEnds[1] = ends[1]; }
            if (sweep >= Global::Spam::RimMinSweep) break;
            // leave out the piece walked, from ends[1] (+1 steps) to ends[0]
            const int span = (ends[0] - ends[1] + n) % n;
            for (int k = 0; k <= span; ++k) skip[(ends[1] + k) % n] = true;
        }
        if (bestI1 < 0) return false;
        if (tried > 1)
            GenericHelpers::LogUtil("[EdgeLanes] rim end " + ((sideSign != 0) ? ("for the " + Name(sideSign) + " side") : ("of lane " + key)) + " at (" + int(rim[bestI1].x) + ","
                + int(rim[bestI1].z) + ") after " + tried + " end(s) tried: it sweeps " + int(bestSweep) + " of the back edge", (sideSign != 0) ? 1 : 2);
        i1 = bestI1;
        ends[0] = bestEnds[0]; ends[1] = bestEnds[1];
        end = rim[i1];
        int t = sideSign;
        if (t == 0) {
            const float off = (end.x - s0.x) * nx + (end.z - s0.z) * nz - enemySide;
            if (abs(off) > 800.0f) t = (off > 0.0f) ? 1 : -1;
            else if (key.length() == 0 || !rimTurn.get(key, t)) {
                t = (AiRandom(0, 1) == 0) ? -1 : 1;   // ends mid-back: either way, kept per lane
                if (key.length() > 0) rimTurn.set(key, t);
            }
        }
        int i2 = ends[0];
        const float sd0 = (rim[ends[0]].x - s0.x) * nx + (rim[ends[0]].z - s0.z) * nz;
        const float sd1 = (rim[ends[1]].x - s0.x) * nx + (rim[ends[1]].z - s0.z) * nz;
        if (sd1 * float(t) < sd0 * float(t)) i2 = ends[1];
        if (MapHelpers::SqDist(rim[i2], end) > 400.0f * 400.0f) turn = rim[i2];
        if (turn.x < 0.0f || !Global::Spam::RimReturnEnabled) return true;
        const int i3 = (i2 == ends[0]) ? ends[1] : ends[0];
        home = rim[i3];
        if (MapHelpers::SqDist(home, turn) <= 400.0f * 400.0f) { home = AIFloat3(-1.0f, 0.0f, -1.0f); return true; }
        // the middle of the walk from ends[1] (+1 steps) to ends[0]; the nearest back sample to it
        const int span = (ends[0] - ends[1] + n) % n;
        const int im = (ends[1] + span / 2) % n;
        for (int k = 0; k <= span / 2; ++k) {
            const int a = (im + k) % n, b = (im - k + n) % n;
            const int j = behind[a] ? a : (behind[b] ? b : -1);
            if (j < 0) continue;
            if (MapHelpers::SqDist(rim[j], turn) > 400.0f * 400.0f && MapHelpers::SqDist(rim[j], home) > 400.0f * 400.0f) mid = rim[j];
            break;
        }
        return true;
    }
    // The rim on side `s` at `share` of the axis, the furthest out; x < 0 when none
    AIFloat3 RimSide(CCircuitDef@ d, const AIFloat3 &in from, const AIFloat3 &in s0, const AIFloat3 &in e0, int s, float share)
    {
        float ax, az, nx, nz;
        Axis(s0, e0, ax, az, nx, nz);
        const float t = share * sqrt(MapHelpers::SqDist(s0, e0));
        array<AIFloat3>@ rim = Rim(d, from);
        AIFloat3 r(-1.0f, 0.0f, -1.0f);
        float best = 0.0f;
        for (uint i = 0; i < rim.length(); ++i) {
            const AIFloat3 p = rim[i];
            if (p.x < 0.0f || abs((p.x - s0.x) * ax + (p.z - s0.z) * az - t) > 700.0f) continue;
            const float sd = ((p.x - s0.x) * nx + (p.z - s0.z) * nz) * float(s);
            if (sd > best) { best = sd; r = p; }
        }
        return r;
    }

    // The lane's rally points from `from`; empty when one has no playable point
    array<AIFloat3> Rally(CCircuitDef@ d, const AIFloat3 &in from)
    {
        return RallyFor(d, from, lane);
    }
    // The rally points of the edge lane on side `side` (-1 left, +1 right) from
    // `from`; also used by GantryFallback for each T3 gantry's nearest lane
    int rallyEndAt = -1;   // RallyFor's lane end index (the legs after it sweep the back edge); -1 none
    array<AIFloat3> RallyFor(CCircuitDef@ d, const AIFloat3 &in from, int side)
    {
        rallyEndAt = -1;
        array<AIFloat3> r;
        AIFloat3 s0, e0;
        if (side == 0 || d is null || !Ends(s0, e0)) return r;
        // owner, 2026-10-25: the playable rim on the lane's side, then the end of the
        // enemy's back edge on that side, then the jackknife to its other end
        AIFloat3 end, turn, mid, home;
        if (RimEnds(d, from, from, side, "", end, turn, mid, home)) {
            const float ax = e0.x - s0.x, az = e0.z - s0.z;
            const float endAlong = (end.x - s0.x) * ax + (end.z - s0.z) * az;
            const array<float> shares = { Global::Spam::EdgeFirstShare, Global::Spam::EdgeSecondShare };
            for (uint i = 0; i < shares.length(); ++i) {
                const AIFloat3 q = RimSide(d, from, s0, e0, side, shares[i]);
                if (q.x >= 0.0f && (q.x - s0.x) * ax + (q.z - s0.z) * az < endAlong) r.insertLast(q);
            }
            r.insertLast(end);
            rallyEndAt = int(r.length()) - 1;
            if (turn.x >= 0.0f) r.insertLast(turn);
            if (mid.x >= 0.0f) r.insertLast(mid);      // owner, 2026-10-26: back along the back edge
            if (home.x >= 0.0f) r.insertLast(home);
            return r;
        }
        const AIFloat3 r1 = EdgePoint(d, from, s0, e0, side, Global::Spam::EdgeFirstShare);
        const AIFloat3 r2 = EdgePoint(d, from, s0, e0, side, Global::Spam::EdgeSecondShare);
        const AIFloat3 r3 = CornerPoint(d, from, s0, e0, side);
        if (r1.x < 0.0f || r2.x < 0.0f || r3.x < 0.0f) return r;
        r.insertLast(r1); r.insertLast(r2); r.insertLast(r3);
        rallyEndAt = int(r.length()) - 1;
        Spam::AppendEnemyCorner(r, d, from, "");   // rally 4, when playable (owner, 2026-10-24)
        return r;
    }
    string Name(int s) { return (s < 0) ? "left" : "right"; }

    // ---------------------------------------------------------------- which FRONTs

    // The FRONTs ordered by their sideways place: the leftmost takes -1, the
    // rightmost +1; decided once the roster is complete (or after 3 minutes).
    // Owner, 2026-11-01: the same order, read from each edge, is the lane's line of
    // succession (Succession): orderLeft leftmost first, orderRight rightmost first
    array<int> orderLeft, orderRight;
    int Decide()
    {
        if (decided) return lane;
        if (!Team::Roster::IsComplete() && ai.frame < 3 * MINUTE) return 0;
        AIFloat3 s0, e0;
        if (!Ends(s0, e0)) return 0;
        float ax, az, nx, nz;
        Axis(s0, e0, ax, az, nx, nz);
        array<int> teams = { ai.teamId };
        array<float> sides = { (Global::Map::StartPos.x - s0.x) * nx + (Global::Map::StartPos.z - s0.z) * nz };
        array<Team::Roster::Entry@>@ fronts = Team::Roster::WithRole(AiRole::FRONT);
        for (uint i = 0; i < fronts.length(); ++i) {
            if (fronts[i].teamId == ai.teamId) continue;
            teams.insertLast(fronts[i].teamId);
            sides.insertLast((fronts[i].startPos.x - s0.x) * nx + (fronts[i].startPos.z - s0.z) * nz);
        }
        int left = 0, right = 0;
        for (uint i = 1; i < teams.length(); ++i) {
            if (sides[i] < sides[left] || (sides[i] == sides[left] && teams[i] < teams[left])) left = int(i);
            if (sides[i] > sides[right] || (sides[i] == sides[right] && teams[i] < teams[right])) right = int(i);
        }
        if (teams.length() == 1) lane = (sides[0] < 0.0f) ? -1 : 1;
        else if (left == 0) lane = -1;
        else if (right == 0) lane = 1;
        else lane = 0;
        // both lines: by sideways place (team id breaks ties), O(F^2) with F <= 16 FRONTs, once
        orderLeft.resize(0); orderRight.resize(0);
        array<float> keyLeft, keyRight;
        for (uint i = 0; i < teams.length(); ++i) {
            uint at = 0;
            while (at < keyLeft.length() && (keyLeft[at] < sides[i] || (keyLeft[at] == sides[i] && orderLeft[at] < teams[i]))) ++at;
            orderLeft.insertAt(at, teams[i]); keyLeft.insertAt(at, sides[i]);
            at = 0;
            while (at < keyRight.length() && (keyRight[at] > sides[i] || (keyRight[at] == sides[i] && orderRight[at] < teams[i]))) ++at;
            orderRight.insertAt(at, teams[i]); keyRight.insertAt(at, sides[i]);
        }
        // a lone FRONT holds only its own side's lane
        if (teams.length() == 1) { if (lane < 0) orderRight.resize(0); else orderLeft.resize(0); }
        decided = true;
        GenericHelpers::LogUtil("[EdgeLanes] " + teams.length() + " FRONT(s); this one (team " + ai.teamId + ", "
            + int(sides[0]) + " elmos sideways) " + ((lane == 0) ? "takes no edge lane" : ("takes the " + Name(lane) + " edge lane"))
            + "; succession left " + Teams(orderLeft) + ", right " + Teams(orderRight), 1);
        return lane;
    }
    string Teams(const array<int> &in ts)
    {
        string s = "";
        for (uint i = 0; i < ts.length(); ++i) s += ((i == 0) ? "" : ",") + ts[i];
        return (s.length() == 0) ? "none" : s;
    }

    // ---------------------------------------------------------------- succession

    // Owner, 2026-11-01: a dead lane FRONT hands its lane to the next FRONT nearest
    // that edge, which builds the lab, its two turrets and the edge porc itself once
    // funded (EdgeMinMetalIncome, as the first); its lab's rally points come from the
    // same rim geometry (RallyFor on the same side), so its units walk the same lane.
    // When that one dies too the third takes it, and so on; a FRONT holds one lane.
    //
    // Every FRONT judges only itself (Judge: settings/shared/spam.as EdgeDead*),
    // latches and broadcasts "edgelane|dead|<team>|<frame>"; a team with no metal
    // income for 30 s counts as dead too (its AI may be gone). Every FRONT then
    // replays the same deaths in (frame, team) order over the same two lines, so
    // all agree on the holders without a hand-over exchange. Cost: Judge O(1) a
    // second; Watch one team-economy refresh per living FRONT ally every 10 s;
    // Holders O(D * F) per death, D deaths, F FRONTs (both at most 16).
    dictionary deadFrame;            // team id string -> frame it was judged dead (the smallest heard)
    bool selfDead = false;
    bool hadCommander = false;
    int lowSince = -1;               // own income under EdgeDeadMetalIncome since this frame
    int starvedSince = -1;           // no mex and income under EdgeStarvedMetalIncome since this frame
    int watchFrame = -1;
    int resendFrame = -1;
    dictionary noIncomeChecks;       // ally team id string -> 10 s checks in a row with no metal income
    const string DeadPrefix = "edgelane|dead|";

    int OwnMexes()
    {
        const string side = Global::AISettings::Side;
        const array<string> names = { (side == "armada") ? "armmex" : ((side == "cortex") ? "cormex" : "legmex"), UnitHelpers::GetT2MexNameForSide(side) };
        int n = 0;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null) n += AiMax(0, d.count - aiBuilderMgr.GetUnfinishedCount(d));
        }
        return n;
    }

    void MarkDead(int team, int frame, const string &in why)
    {
        int was = -1;
        const string k = "" + team;
        const bool known = deadFrame.exists(k);   // get's &out zeroes `was` when the key is missing
        if (known && deadFrame.get(k, was) && was <= frame) return;
        deadFrame.set(k, frame);
        if (!known) GenericHelpers::LogUtil("[EdgeLanes] FRONT team " + team + " is dead at " + (frame / MINUTE) + ":"
            + ((frame / SECOND) % 60 < 10 ? "0" : "") + ((frame / SECOND) % 60) + " (" + why + ")", 1);
    }

    // Once a second: are we dead? Latched
    void Judge(float mi)
    {
        if (selfDead) {
            if (ai.frame - resendFrame >= 2 * MINUTE) { resendFrame = ai.frame; AiSendMessage(DeadPrefix + ai.teamId + "|" + deadSelfFrame); }
            return;
        }
        if (Builder::commander !is null) hadCommander = true;
        const int mexes = OwnMexes();
        if (mi < Global::Spam::EdgeDeadMetalIncome) { if (lowSince < 0) lowSince = ai.frame; } else lowSince = -1;
        if (mexes == 0 && mi < Global::Spam::EdgeStarvedMetalIncome) { if (starvedSince < 0) starvedSince = ai.frame; } else starvedSince = -1;
        if (ai.frame < Global::Spam::EdgeDeadAfterMinutes * MINUTE) return;
        string why = "";
        if (hadCommander && Builder::commander is null && lowSince >= 0 && mexes < Global::Spam::EdgeDeadMexes
            && ai.frame - lowSince >= Global::Spam::EdgeDeadHoldSeconds * SECOND)
            why = "commander lost, metal income " + int(mi) + " under " + int(Global::Spam::EdgeDeadMetalIncome) + " for "
                + ((ai.frame - lowSince) / SECOND) + " s, " + mexes + " mexes";
        else if (starvedSince >= 0 && ai.frame - starvedSince >= Global::Spam::EdgeStarvedHoldSeconds * SECOND)
            why = "no mex and metal income " + int(mi) + " under " + int(Global::Spam::EdgeStarvedMetalIncome) + " for "
                + ((ai.frame - starvedSince) / SECOND) + " s";
        if (why.length() == 0) return;
        selfDead = true;
        deadSelfFrame = ai.frame;
        resendFrame = ai.frame;
        MarkDead(ai.teamId, ai.frame, "this one: " + why);
        AiSendMessage(DeadPrefix + ai.teamId + "|" + ai.frame);
    }
    int deadSelfFrame = -1;

    // Every 10 s: an allied FRONT with no metal income for 30 s is gone
    void Watch()
    {
        if (ai.frame - watchFrame < 10 * SECOND) return;
        watchFrame = ai.frame;
        if (ai.frame < Global::Spam::EdgeDeadAfterMinutes * MINUTE) return;
        array<int> fronts = orderLeft;
        for (uint i = 0; i < orderRight.length(); ++i) if (fronts.find(orderRight[i]) < 0) fronts.insertLast(orderRight[i]);
        for (uint i = 0; i < fronts.length(); ++i) {
            const int t = fronts[i];
            const string k = "" + t;
            if (t == ai.teamId || deadFrame.exists(k)) continue;
            int n = 0;
            noIncomeChecks.get(k, n);
            TeamEconomy::UpdateTeam(t);
            n = TeamEconomy::Alive(t) ? 0 : n + 1;
            noIncomeChecks.set(k, n);
            if (n < 3) continue;
            MarkDead(t, ai.frame, "no metal income for 30 s");
            AiSendMessage(DeadPrefix + t + "|" + ai.frame);
        }
    }

    // Team::HandleMessage: an allied FRONT judged dead (by itself or by an ally)
    bool HandleMessage(const string &in msg, int fromTeamId)
    {
        if (msg.findFirst(DeadPrefix) != 0) return false;
        array<string>@ p = msg.split("|");
        if (p.length() < 4) return true;
        MarkDead(int(parseInt(p[2])), int(parseInt(p[3])), "reported by team " + fromTeamId);
        return true;
    }

    // The holder of each lane, -1 none: the first of its line, replaying every death
    // in (frame, team) order, a dead holder's lane going to the next living FRONT on
    // its line that holds no lane. Every FRONT computes the same from the same deaths.
    void Holders(int &out left, int &out right)
    {
        array<string>@ keys = deadFrame.getKeys();
        array<int> dt, df;
        for (uint i = 0; i < keys.length(); ++i) {
            const int t = int(parseInt(keys[i]));
            int f = 0;
            deadFrame.get(keys[i], f);
            uint at = 0;
            while (at < df.length() && (df[at] < f || (df[at] == f && dt[at] < t))) ++at;
            dt.insertAt(at, t); df.insertAt(at, f);
        }
        array<int> dead;
        left = (orderLeft.length() > 0) ? orderLeft[0] : -1;
        right = (orderRight.length() > 0) ? orderRight[0] : -1;
        if (left == right) right = -1;   // never with two or more FRONTs; Decide keeps one line for a lone one
        for (uint d = 0; d < dt.length(); ++d) {
            dead.insertLast(dt[d]);
            if (left == dt[d]) left = NextHolder(orderLeft, dead, right);
            if (right == dt[d]) right = NextHolder(orderRight, dead, left);
        }
    }
    int NextHolder(const array<int> &in order, const array<int> &in dead, int other)
    {
        for (uint i = 0; i < order.length(); ++i)
            if (order[i] != other && dead.find(order[i]) < 0) return order[i];
        return -1;
    }

    // Once a second (Update): judge ourselves, watch the allies, follow the holders
    int holderLeft = -2, holderRight = -2;
    void Succession(float mi)
    {
        if (!Global::Spam::EdgeHandoffEnabled || !decided) return;
        Judge(mi);
        Watch();
        int l, r;
        Holders(l, r);
        if (l == holderLeft && r == holderRight) return;
        const bool first = holderLeft == -2;
        holderLeft = l; holderRight = r;
        const int now = (l == ai.teamId) ? -1 : ((r == ai.teamId) ? 1 : 0);
        if (!first) GenericHelpers::LogUtil("[EdgeLanes] lane holders now: left team " + l + ", right team " + r, 1);
        if (now == lane) return;
        if (lane != 0) {
            // ours went to the next FRONT: stop the lab; its units on the lane keep going
            GenericHelpers::LogUtil("[EdgeLanes] this one (team " + ai.teamId + ") gives up the " + Name(lane) + " edge lane"
                + (selfDead ? " (dead)" : ""), 1);
            if (repeat !is null && !repeat.IsDead()) repeat.Abort();
            @repeat = null;
            lane = 0;
        }
        if (now != 0 && !selfDead && labId < 0 && site.x < 0.0f) {
            lane = now;
            planFrame = -100000;
            rally.resize(0);
            const int rank = (now < 0) ? orderLeft.find(ai.teamId) : orderRight.find(ai.teamId);
            const uint count = (now < 0) ? orderLeft.length() : orderRight.length();
            GenericHelpers::LogUtil("[EdgeLanes] this one (team " + ai.teamId + ") takes the " + Name(lane) + " edge lane, FRONT "
                + (rank + 1) + " of " + count + " nearest that edge; it builds once mi >= "
                + int(Global::Spam::EdgeMinMetalIncome) + " held 10 s", 1);
        }
    }

    // ---------------------------------------------------------------- economy

    // Main::AiUpdate (via Spam::Update), every 30 frames
    void Update()
    {
        if (!Enabled()) { funded = false; return; }
        const float mi = Economy::GetMinMetalIncomeLast10s();
        const float ei = Economy::GetMinEnergyIncomeLast10s();
        Decide();
        Succession(mi);   // owner, 2026-11-01: a dead lane FRONT's lane goes to the next FRONT on that edge
        const float keep = funded ? Global::Spam::ReleaseFraction : 1.0f;
        // owner, 2026-10-17: start only with a finished T2 factory and the
        // income held for 10 s (the sliding minimum); once on, ReleaseFraction pauses
        const bool t2 = funded || !Global::Spam::EdgeNeedsT2Factory || HasT2Factory();
        const bool now = t2 && mi >= Global::Spam::EdgeMinMetalIncome * keep && ei >= Global::Spam::EdgeMinEnergyIncome * keep
            && aiBuilderMgr.GetWorkerCount() >= Global::Spam::MinWorkers;
        if (now != funded) {
            funded = now;
            GenericHelpers::LogUtil("[EdgeLanes] " + (now ? "funded" : "paused") + ": mi=" + int(mi) + "/" + int(Global::Spam::EdgeMinMetalIncome)
                + " ei=" + int(ei) + "/" + int(Global::Spam::EdgeMinEnergyIncome) + " T2 factory=" + (HasT2Factory() ? "yes" : "no"), 1);
        }
        CCircuitUnit@ lab = Lab();
        if (repeat !is null && (repeat.IsDead() || lab is null || lab.task !is repeat)) @repeat = null;
        if (repeat !is null && !funded) {
            repeat.Abort();   // the lab asks again; its units on the lane keep going
            @repeat = null;
        }
        if (lab !is null && repeat !is null && routeSent != Spam::routesVersion) {
            Spam::SendFactoryRoute(lab, Spam::RouteOf(lab));
            routeSent = Spam::routesVersion;
        }
        if (repeat !is null) {
            CCircuitDef@ d = ai.GetCircuitDef(ProductFor(lab.circuitDef));
            if (d !is null && d.maxThisUnit < d.count + 50) d.maxThisUnit = d.count + 50;
        }
        ReleaseArrived(lab);
        Report(lab);
    }
    // Owner, 2026-10-17: a unit that reached the lane's end (its last rally)
    // leaves the route task and goes back to the ordinary military logic
    // (native attack/raid tasks). It stops getting route orders, and Spam never
    // pulls it back onto a lane. Checked every 2 s, O(units on the lane).
    dictionary released;      // unit id string -> true
    int releaseFrame = -1;
    bool IsReleased(CCircuitUnit@ u) { return u !is null && released.exists("" + u.id); }
    void ReleaseArrived(CCircuitUnit@ lab)
    {
        if (lab is null || rally.length() == 0 || ai.frame - releaseFrame < 2 * SECOND) return;
        releaseFrame = ai.frame;
        CRouteTask@ task = null;
        if (!Spam::routeByFactory.get("" + lab.id, @task) || task is null || task.IsDead()) return;
        array<CCircuitUnit@>@ us = task.GetUnits();
        int n = 0;
        for (uint i = 0; i < us.length(); ++i) {
            CCircuitUnit@ u = us[i];
            // owner, 2026-10-24: only once the route task counts it arrived, within
            // Spam::LaneEndRadius (150) of its own final move order
            if (u is null || !task.IsAtEnd(u)) continue;
            released.set("" + u.id, true);
            if (Spam::Release(u, "edge")) ++n;
        }
        if (n > 0) GenericHelpers::LogUtil("[EdgeLanes] " + Name(lane) + " lane: released " + n
            + " unit(s) at the lane's end to normal attacks", 1);
        // forget dead units
        if (ai.frame % (60 * SECOND) < 2 * SECOND) {
            array<string>@ keys = released.getKeys();
            for (uint i = 0; i < keys.length(); ++i)
                if (ai.GetTeamUnit(int(parseInt(keys[i]))) is null) released.delete(keys[i]);
        }
    }

    // Once a minute: how many units run the lane and how far the leader got
    int reportFrame = -1;
    void Report(CCircuitUnit@ lab)
    {
        if (lab is null || rally.length() == 0 || ai.frame - reportFrame < MINUTE) return;
        reportFrame = ai.frame;
        CRouteTask@ task = null;
        if (!Spam::routeByFactory.get("" + lab.id, @task) || task is null || task.IsDead()) return;
        array<CCircuitUnit@>@ us = task.GetUnits();
        float best = 1.0e30f;
        AIFloat3 lead(-1.0f, 0.0f, -1.0f);
        for (uint i = 0; i < us.length(); ++i) {
            const AIFloat3 q = us[i].GetPos(ai.frame);
            const float sq = MapHelpers::SqDist(q, rally[rally.length() - 1]);
            if (sq < best) { best = sq; lead = q; }
        }
        GenericHelpers::LogUtil("[EdgeLanes] " + Name(lane) + " lane: " + us.length() + " unit(s) on it; nearest the lane's end at ("
            + int(lead.x) + "," + int(lead.z) + "), " + int(sqrt(best)) + " from it", 1);
    }

    // A finished T2 bot lab or vehicle plant of ours
    bool HasT2Factory()
    {
        array<string> names = UnitHelpers::GetAllT2BotLabs();
        array<string> vp = UnitHelpers::GetAllT2VehicleLabs();
        for (uint i = 0; i < vp.length(); ++i) names.insertLast(vp[i]);
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null && d.count > aiBuilderMgr.GetUnfinishedCount(d)) return true;
        }
        return false;
    }

    // ---------------------------------------------------------------- the cluster

    // Owner 2026-12-08 (Glacial Gap: some spawns' land units reach only part of the enemy team): when the
    // side's scout hovercraft reaches more enemy starts from our start than the edge lab's land spam unit, the
    // edge lab is a T1 hovercraft plant on repeat with the scout hovercraft, the same cluster, rallies, legs and
    // release as the land lane (TechIslandHover's island plant, for FRONT's edge lanes). Decided once, when the
    // enemy starts are known. hoverMode -1 undecided, 0 land, 1 hover. Cost: 2 x enemy starts movement-area
    // searches (Spam::ReachableNear, <= 64 cached lookups each), once a game.
    int hoverMode = -1;
    CCircuitDef@ LandLabDef()
    {
        const string side = Global::AISettings::Side;
        if (!Global::Spam::EdgeVehicleLab) return ai.GetCircuitDef(UnitHelpers::GetT1BotLabForSide(side));
        if (side == "cortex") return ai.GetCircuitDef("corvp");
        if (side == "legion") return ai.GetCircuitDef("legvp");
        return ai.GetCircuitDef("armvp");
    }
    string HoverScout()
    {
        string n;
        if (!Global::RoleSettings::Tech::IslandHoverScout.get(Global::AISettings::Side, n)) n = "";
        return n;
    }
    bool IsHoverLab() { return hoverMode == 1; }
    void DecideHover()
    {
        if (hoverMode >= 0) return;
        if (!Global::Spam::EdgeHoverWhenCut) { hoverMode = 0; return; }
        AIFloat3 s0, e0;
        if (lane == 0 || !Ends(s0, e0)) return;
        float ax, az, nx, nz;
        Axis(s0, e0, ax, az, nx, nz);
        // the enemy starts on this lane's side of the axis (the middle one counts for both lanes)
        array<AIFloat3> all = Lanes::EnemyStarts(), theirs;
        for (uint i = 0; i < all.length(); ++i)
            if (((all[i].x - s0.x) * nx + (all[i].z - s0.z) * nz) * float(lane) >= -400.0f) theirs.insertLast(all[i]);
        if (theirs.length() == 0) return;
        CCircuitDef@ lab = LandLabDef();
        CCircuitDef@ land = lab is null ? null : ai.GetCircuitDef(Spam::SpamUnitFor(lab));
        CCircuitDef@ hover = ai.GetCircuitDef(HoverScout());
        CCircuitDef@ plant = ai.GetCircuitDef(UnitHelpers::GetT1HoverPlantForSide(Global::AISettings::Side));
        hoverMode = 0;
        if (land is null || hover is null || plant is null) return;
        const AIFloat3 home = Global::Map::StartPos;
        int byLand = 0, byHover = 0;
        for (uint i = 0; i < theirs.length(); ++i) {
            if (Spam::ReachableNear(land, home, theirs[i]).x >= 0.0f) ++byLand;
            if (Spam::ReachableNear(hover, home, theirs[i]).x >= 0.0f) ++byHover;
        }
        if (byHover > byLand) hoverMode = 1;
        GenericHelpers::LogUtil("[EdgeLanes] lane lab: " + land.GetName() + " reaches " + byLand + " of " + theirs.length() + " enemy starts on the " + Name(lane) + " side by land, "
            + hover.GetName() + " " + byHover + ": " + (hoverMode == 1 ? ("hovercraft lane (" + plant.GetName() + ")") : "land lane"), 1);
    }
    // The spam unit the edge lab makes: the hover scout from a hovercraft edge lab, else Spam::SpamUnitFor.
    string ProductFor(const CCircuitDef@ lab)
    {
        if (lab !is null && hoverMode == 1 && UnitHelpers::IsT1HoverPlant(lab.GetName())) return HoverScout();
        return Spam::SpamUnitFor(lab);
    }
    CCircuitDef@ LabDef()
    {
        const string side = Global::AISettings::Side;
        DecideHover();
        if (hoverMode == 1) {
            CCircuitDef@ plant = ai.GetCircuitDef(UnitHelpers::GetT1HoverPlantForSide(side));
            if (plant !is null && plant.maxThisUnit <= plant.count) plant.maxThisUnit = plant.count + 1;
            return plant;
        }
        if (!Global::Spam::EdgeVehicleLab) return ai.GetCircuitDef(UnitHelpers::GetT1BotLabForSide(side));
        if (side == "cortex") return ai.GetCircuitDef("corvp");
        if (side == "legion") return ai.GetCircuitDef("legvp");
        return ai.GetCircuitDef("armvp");
    }
    CCircuitDef@ Nano() { return ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Global::AISettings::Side)); }
    CCircuitUnit@ Lab()
    {
        if (labId >= 0) {
            CCircuitUnit@ u = ai.GetTeamUnit(labId);
            if (u !is null) return u;
            labId = -1;
        }
        CCircuitDef@ d = LabDef();
        if (d is null) return null;
        // the frame our own order raised, wherever native put it
        IBuilderTask@ bt = (labTask is null || labTask.IsDead()) ? null : cast<IBuilderTask>(labTask);
        if (bt !is null && bt.target !is null && bt.target.circuitDef is d) {
            labId = bt.target.id;
            if (MapHelpers::SqDist(bt.target.GetPos(ai.frame), site) > 96.0f * 96.0f) {
                GenericHelpers::LogUtil("[EdgeLanes] the " + Name(lane) + " lane lab " + labId + " went up at (" + int(bt.target.GetPos(ai.frame).x) + ","
                    + int(bt.target.GetPos(ai.frame).z) + "), " + int(sqrt(MapHelpers::SqDist(bt.target.GetPos(ai.frame), site))) + " from the planned site; adopted", 1);
                site = bt.target.GetPos(ai.frame);
                rally.resize(0);
            }
            return bt.target;
        }
        if (site.x < 0.0f) return null;
        CCircuitUnit@ f = aiBuilderMgr.FindOwnNear(site, 96.0f, d);
        if (f is null) @f = aiBuilderMgr.FindUnfinishedNear(site, 96.0f, d);
        if (f !is null) labId = f.id;
        return f;
    }
    bool IsEdgeLab(CCircuitUnit@ f) { return f !is null && labId >= 0 && f.id == labId; }
    bool IsEdgeKey(const string &in key) { return labId >= 0 && key == ("" + labId); }

    // Native's own factory facing (IBuilderTask::FindFacing): toward the map
    // centre along the longer offset
    int NativeFacing(const AIFloat3 &in p)
    {
        const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
        if (abs(w - 2.0f * p.x) > abs(h - 2.0f * p.z)) return (2.0f * p.x > w) ? 3 : 1;
        return (2.0f * p.z > h) ? 2 : 0;
    }
    // The two turret sites directly behind the lab at `p` facing `f`, side by side
    array<AIFloat3> TurretSites(CCircuitDef@ lab, CCircuitDef@ nano, const AIFloat3 &in p, int f)
    {
        const float cell = SQUARE_SIZE * 2;
        const float back = (float(Layout::Along(lab, f)) * 0.5f + float(Layout::Along(nano, f)) * 0.5f) * cell;
        const float across = float(Layout::Across(nano, f)) * 0.5f * cell;
        const AIFloat3 b = p - Layout::Fwd(f) * back;
        array<AIFloat3> r = { b - Layout::Side(f) * across, b + Layout::Side(f) * across };
        return r;
    }

    // A site on our side of the lane's edge: out from our start toward that
    // edge, the first where the lab, its turrets and its exit fit on flat,
    // free ground and the spam unit can walk from it to the lane's first rally
    bool PlanSite(CCircuitUnit@ u, CCircuitDef@ lab, CCircuitDef@ nano, CCircuitDef@ product)
    {
        if (ai.frame - planFrame < 30 * SECOND) return false;
        planFrame = ai.frame;
        AIFloat3 s0, e0;
        if (!Ends(s0, e0)) return false;
        float ax, az, nx, nz;
        Axis(s0, e0, ax, az, nx, nz);
        const AIFloat3 home = Global::Map::StartPos;
        // toward the lane's edge first; a FRONT already near that edge looks back inward
        const array<float> outward = { 400.0f, 700.0f, 1000.0f, 1300.0f, 0.0f, -400.0f, -700.0f, -1000.0f, -1300.0f, -1600.0f };
        const array<float> along = { 0.0f, 300.0f, -300.0f, 600.0f, -600.0f, 900.0f, -900.0f };
        const float cell = SQUARE_SIZE * 2;
        // why candidates fail, for the log: map, passable/reach, ally layout, flat, room, exit, rally
        array<int> why = { 0, 0, 0, 0, 0, 0, 0 };
        // first pass roomy and flat as TECH's front clusters (D-114), then looser
        for (int pass = 0; pass < 2; ++pass) {
            const float flat = (pass == 0) ? Global::RoleSettings::Tech::FrontMinFlat : 0.6f;
            const float room = (pass == 0) ? Global::RoleSettings::Tech::FrontRoomyShare : 0.6f;
            const float pad = (pass == 0) ? cell : 0.0f;
            for (uint i = 0; i < outward.length(); ++i) for (uint j = 0; j < along.length(); ++j) {
                const AIFloat3 p(home.x + nx * float(lane) * outward[i] + ax * along[j], 0.0f, home.z + nz * float(lane) * outward[i] + az * along[j]);
                bool bad = false;
                for (uint k = 0; k < badSites.length() && !bad; ++k) bad = MapHelpers::SqDist(p, badSites[k]) < 400.0f * 400.0f;
                if (bad) continue;
                if (p.x < 256.0f || p.z < 256.0f || p.x > float(AiTerrainWidth()) - 256.0f || p.z > float(AiTerrainHeight()) - 256.0f) { ++why[0]; continue; }
                const int f = NativeFacing(p);
                const float halfAcross = float(Layout::Across(lab, f)) * 0.5f * cell;
                const float halfAlong = float(Layout::Along(lab, f) + Layout::Along(nano, f)) * 0.5f * cell;
                const AIFloat3 centre = p - Layout::Fwd(f) * (float(Layout::Along(nano, f)) * 0.5f * cell);
                if (!aiBattle.IsPassable(p, Lanes::BOT) || !aiTerrainMgr.CanReachAt(u, p, u.circuitDef.GetBuildDistance())) { ++why[1]; continue; }
                if (aiTerrainMgr.IsAllyLayoutBlocked(lab, p, f)) { ++why[2]; continue; }
                if (aiTerrainMgr.FlatFraction(centre, f, halfAcross, halfAlong, Global::RoleSettings::Tech::LayoutBoxMaxSlope) < flat) { ++why[3]; continue; }
                if (aiTerrainMgr.BuildableFraction(lab, centre, halfAcross + pad, halfAlong + pad, f) < room) { ++why[4]; continue; }
                if (!aiTerrainMgr.IsExitClear(lab, p, f, 320.0f, 32.0f)) { ++why[5]; continue; }
                array<AIFloat3> r = Rally(product, p);
                if (r.length() == 0) { ++why[6]; continue; }
                site = p;
                facing = f;
                turretSite = TurretSites(lab, nano, p, f);
                rally = r;
                GenericHelpers::LogUtil("[EdgeLanes] " + Name(lane) + " lane lab site (" + int(p.x) + "," + int(p.z) + ") facing " + f
                    + " (pass " + (pass + 1) + "); rally" + Spam::RouteText(r), 1);
                return true;
            }
        }
        GenericHelpers::LogUtil("[EdgeLanes] candidates refused: map " + why[0] + ", passable/reach " + why[1] + ", ally layout " + why[2]
            + ", flat " + why[3] + ", room " + why[4] + ", exit " + why[5] + ", rally " + why[6], 1);
        GenericHelpers::LogUtil("[EdgeLanes] no site for the " + Name(lane) + " lane lab yet (retry in 30 s)", 1);
        return false;
    }

    // Join a live order (at most two builders), else null
    IUnitTask@ Join(IUnitTask@ t)
    {
        if (t is null || t.IsDead()) return null;
        return (t.GetUnits().length() < 2) ? t : null;
    }

    // The cluster's own orders: the turret and lab orders and the repairs of their frames
    array<IUnitTask@> helpTasks;
    bool OwnsTask(IUnitTask@ t)
    {
        if (t is null || t.IsDead()) return false;
        if (t is turretTask[0] || t is turretTask[1] || t is labTask) return true;
        for (uint i = 0; i < helpTasks.length(); ++i) if (t is helpTasks[i]) return true;
        return false;
    }
    IUnitTask@ Help(CCircuitUnit@ frame)
    {
        for (int i = int(helpTasks.length()) - 1; i >= 0; --i)
            if (helpTasks[i] is null || helpTasks[i].IsDead()) helpTasks.removeAt(i);
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 30 * SECOND));
        if (t !is null) helpTasks.insertLast(t);
        return t;
    }

    // Builder::AiMakeTask asks here before Spam
    IUnitTask@ BuilderTask(CCircuitUnit@ u)
    {
        if (!Enabled() || u is null || !u.circuitDef.IsMobile() || UnitHelpers::IsCommander(u.circuitDef)) return null;
        // A builder on a cluster order keeps it. Native re-asks a builder every few
        // seconds and swaps when the answer is another kind; this used to answer null
        // for any builder already on a construction, so FRONT's reclaim and eco
        // ladder took it. Played 2026-10-19 (All That Simmers): team 15's turret 1
        // builder went to reclaim a solar in the same frame, the order sat 120 s
        // unbuilt and the right lane never had a turret; team 12's lab builder went
        // to help an advanced fusion in the same frame.
        if (decided && lane == 0) return null;   // no lane, or ours went to the next FRONT (Succession)
        if (OwnsTask(u.task)) return u.task;
        if (!funded) return null;
        if (Decide() == 0) return null;
        IBuilderTask@ current = u.task is null ? null : cast<IBuilderTask>(u.task);
        if (current !is null && Task::BuildType(current.GetBuildType()) < Task::BuildType::REPAIR) return null;
        CCircuitDef@ lab = LabDef();
        CCircuitDef@ nano = Nano();
        if (lab is null || nano is null || !u.circuitDef.CanBuild(lab) || !u.circuitDef.CanBuild(nano)) return null;
        CCircuitDef@ product = ai.GetCircuitDef(ProductFor(lab));
        if (product is null) return null;
        if (site.x < 0.0f && !PlanSite(u, lab, nano, product)) return null;
        // 1. the two turrets, directly behind the lab, before it
        int standing = 0;
        bool pending = false;
        for (uint i = 0; i < 2; ++i) {
            CCircuitUnit@ t = aiBuilderMgr.FindOwnNear(turretSite[i], 56.0f, nano);
            if (t !is null && t.GetBuildProgress() >= 1.0f) { ++standing; turretFrame[i] = -1; turretFails[i] = 0; turretOrder[i] = -1; continue; }
            if (t is null) @t = aiBuilderMgr.FindUnfinishedNear(turretSite[i], 56.0f, nano);
            if (t !is null) { turretOrder[i] = -1; return Help(t); }
            IUnitTask@ joined = Join(turretTask[i]);
            if (joined !is null) return joined;
            if (turretTask[i] !is null && !turretTask[i].IsDead()) { pending = true; continue; }
            // an order that died with no turret: native refused the spot. After two,
            // let native look round it; after six (or 240 s) the lab goes up behind
            // what stands, as TECH's clusters do with a dead slot
            if (turretOrder[i] >= 0) { ++turretFails[i]; turretOrder[i] = -1; }
            if (turretFails[i] >= 6 || (turretFrame[i] >= 0 && ai.frame - turretFrame[i] >= 240 * SECOND)) continue;
            if (nano.maxThisUnit <= nano.count) nano.maxThisUnit = nano.count + 1;
            if (!nano.IsAvailable(ai.frame)) return null;
            @turretTask[i] = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::NANO, Task::Priority::HIGH, nano, turretSite[i],
                (turretFails[i] >= 2) ? 96.0f : 0.0f, true, 120 * SECOND));
            if (turretTask[i] is null) { ++turretFails[i]; return null; }
            turretOrder[i] = ai.frame;
            if (turretFrame[i] < 0) turretFrame[i] = ai.frame;
            GenericHelpers::LogUtil("[EdgeLanes] " + u.circuitDef.GetName() + " " + u.id + " orders turret " + (i + 1) + " of the "
                + Name(lane) + " lane lab at (" + int(turretSite[i].x) + "," + int(turretSite[i].z) + ")", 1);
            return turretTask[i];
        }
        // 2. the lab, once both turrets stand (or the turret orders gave up)
        CCircuitUnit@ f = Lab();
        if (f !is null) {
            if (f.GetBuildProgress() < 1.0f) return Help(f);
            return null;   // it stands; its turrets assist it
        }
        if (pending) return null;   // a turret order still lives: the cluster waits
        if (standing == 0) {
            // Both turret spots refused (six dead orders each, or 240 s): the
            // ground behind this site does not take turrets. Played 2026-10-17
            // (All That Glitters, team 15): 12 orders died and no lab was ever
            // ordered. Try another site twice; then the lab goes up without
            // turrets rather than never.
            const bool gaveUp0 = turretFails[0] >= 6 || (turretFrame[0] >= 0 && ai.frame - turretFrame[0] >= 240 * SECOND);
            const bool gaveUp1 = turretFails[1] >= 6 || (turretFrame[1] >= 0 && ai.frame - turretFrame[1] >= 240 * SECOND);
            if (!gaveUp0 || !gaveUp1) return null;
            if (badSites.length() < 2) {
                badSites.insertLast(site);
                GenericHelpers::LogUtil("[EdgeLanes] the " + Name(lane) + " lane's turret spots at (" + int(site.x) + "," + int(site.z)
                    + ") were refused " + (turretFails[0] + turretFails[1]) + " times; planning another site (" + badSites.length() + " of 2)", 1);
                site = AIFloat3(-1.0f, 0.0f, -1.0f);
                turretFrame[0] = -1; turretFrame[1] = -1;
                turretOrder[0] = -1; turretOrder[1] = -1;
                turretFails[0] = 0; turretFails[1] = 0;
                @turretTask[0] = null; @turretTask[1] = null;
                rally.resize(0);
                planFrame = -100000;
                return null;
            }
            // third site refused too: build the lab without turrets
        }
        IUnitTask@ joined = Join(labTask);
        if (joined !is null) return joined;
        if (labTask !is null && labTask.IsDead()) {
            // the order ended and Lab() found no lab of it: native had no site
            @labTask = null;
            ++labDeadOrders;
            labRetryFrame = ai.frame + EdgeLabRetrySeconds * SECOND;
            GenericHelpers::LogUtil("[EdgeLanes] the " + Name(lane) + " lane lab order ended with no lab (" + labDeadOrders + " of "
                + EdgeLabDeadOrders + "); next try in " + EdgeLabRetrySeconds + " s", 1);
        }
        if (labDeadOrders >= EdgeLabDeadOrders || labOrders >= EdgeLabOrders) {
            if (!labGaveUp) {
                labGaveUp = true;
                GenericHelpers::LogUtil("[EdgeLanes] the " + Name(lane) + " lane lab: " + labOrders + " order(s), " + labDeadOrders
                    + " with no lab; no more lane lab orders", 1);
            }
            return null;
        }
        if (ai.frame < labRetryFrame) return null;
        if (labTask !is null && !labTask.IsDead()) {
            if (ai.frame - labOrderFrame < 300 * SECOND) return null;
            aiBuilderMgr.AbortTask(labTask);   // the order never became a frame: plan again
            @labTask = null;
            site = AIFloat3(-1.0f, 0.0f, -1.0f);
            turretFrame[0] = -1; turretFrame[1] = -1;
            turretOrder[0] = -1; turretOrder[1] = -1;
            turretFails[0] = 0; turretFails[1] = 0;
            GenericHelpers::LogUtil("[EdgeLanes] the " + Name(lane) + " lane lab order made no frame in 300 s; planning another site", 1);
            return null;
        }
        if (lab.maxThisUnit <= lab.count) lab.maxThisUnit = lab.count + 1;
        if (!lab.IsAvailable(ai.frame)) return null;
        @labTask = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::HIGH, lab, site, product, 0.0f, false, true, 300 * SECOND));
        if (labTask is null) return null;
        ++labOrders;
        labOrderFrame = ai.frame;
        GenericHelpers::LogUtil("[EdgeLanes] " + u.circuitDef.GetName() + " " + u.id + " orders the " + Name(lane) + " lane "
            + lab.GetName() + " at (" + int(site.x) + "," + int(site.z) + ") (" + standing + " of 2 turrets stand)", 1);
        return labTask;
    }

    // ---------------------------------------------------------------- production

    // Spam::FactoryMakeTask asks here first: the edge lab spams on repeat while funded
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ factory)
    {
        if (!Enabled() || !funded || factory is null || lane == 0) return null;
        if (labId < 0) Lab();
        if (!IsEdgeLab(factory) || factory.GetBuildProgress() < 1.0f) return null;
        if (repeat !is null && !repeat.IsDead()) return null;
        const string unitName = ProductFor(factory.circuitDef);
        CCircuitDef@ d = ai.GetCircuitDef(unitName);
        if (d is null) return null;
        // a hovercraft edge lab's units carry no spam attribute (D-038): register the lab, so Spam routes its
        // units onto the lane (Spam::IsHoverLaneUnit) like an island hover plant's
        if (hoverMode == 1 && !Spam::hoverLabs.exists("" + factory.id)) Spam::hoverLabs.set("" + factory.id, unitName);
        if (d.maxThisUnit < d.count + 50) d.maxThisUnit = d.count + 50;
        if (!d.IsAvailable(ai.frame)) return null;
        if (Spam::RouteFor(factory) is null) return null;
        Spam::SendFactoryRoute(factory, Spam::RouteOf(factory));
        routeSent = Spam::routesVersion;
        @repeat = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::NORMAL, d,
            factory.GetPos(ai.frame), 64.f, true));
        GenericHelpers::LogUtil("[EdgeLanes] repeat factory=" + factory.id + " unit=" + unitName + " on the " + Name(lane) + " edge lane", 1);
        return repeat;
    }

    // Spam::_RouteOfKey: the edge lab's route (cached; recomputed if it went empty)
    array<AIFloat3> Route(CCircuitDef@ d, const AIFloat3 &in from)
    {
        if (rally.length() == 0) {
            rally = Rally(d, from);
            // owner 2026-12-08: legs past the lane's end that retrace through mid-map, or have no land route, go
            Spam::PruneLegs(rally, rallyEndAt, Spam::LaneClass(d, null), "edge-" + Name(lane));
            if (rally.length() > 0) GenericHelpers::LogUtil("[EdgeLanes] " + Name(lane) + " lane route from (" + int(from.x) + ","
                + int(from.z) + "); rally" + Spam::RouteText(rally), 1);
        }
        return rally;
    }

    void OnFactoryRemoved(CCircuitUnit@ factory)
    {
        if (!IsEdgeLab(factory)) return;
        labId = -1;
        @repeat = null;
        @labTask = null;
        routeSent = -1;
        GenericHelpers::LogUtil("[EdgeLanes] the " + Name(lane) + " lane lab was lost; its builders rebuild it", 1);
    }
}  // namespace EdgeLanes
