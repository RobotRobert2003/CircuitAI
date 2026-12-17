// Site safety for TECH's big build sites (owner, 2026-12-15).
#include "../../define.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../world/lanes.as"
#include "../world/porc_front_line.as"

/******************************************************************************

SITE SAFETY

Owner, 2026-12-15 (All That Glitters 11:48: Ragnarok sites at (2560,6384),
then (624,1680) 7910 from home beside an enemy start, (1264,6224), then
(5920,2352) 7955 from home in an enemy corner, every one logged "moved back";
55 of the cannon's air constructors died flying to them. Salt Reef: the
Starfall site walked from 1981 to 3494 and 3660 from home after crews died,
the crews crossing live fights; the 6-LRPC block's first site at 11:03 sat
among 25 enemy Lazarus and 4 Sharpshooters). "Alternative locations should be
repeatedly tried backwards from the initial projected site"; "reject sites
near live ground fights, not just enemy porc; hold crews at home until the
new site is safe".

The lolcannon program (lolcannon.as) and the LRPC block (lrpc_block.as) ask
Refuse(p, home) for every site candidate and every running site:

  front   our side of the map: no more than PorcAheadMax ahead of our porc
          front line where one is known (PorcFrontLine), else no nearer the
          nearest enemy start than MidlineShare of the way from it to the
          allied start nearest it;
  fight   no live ground fight: enemy armed mobile ground contacts within
          FightRadius worth less than FightEnemyCost metal, and fewer than
          FightLosses of our units lost within FightRadius in the last
          FightLossWindowSeconds (Loss, fed from AiUnitDestroyed through
          LolCannon::Destroyed; armed aircraft not counted);
  route   the crews' flight from home: enemy air threat along it no more than
          AirRouteThreat (lolcannon: CannonAirRouteThreat; aiBattle.AirThreatAlong, AirRoutePadding wide).

Both programs also step back: a site given up for losses, threat or porc is
replaced only by one no further from home than it minus StepBackElmos, and
the crews wait at home (Hold) until the new site has been safe
HoldQuietSeconds in a row; HoldMaxSeconds unsafe moves it one step further
back.

Cost: Refuse is O(enemy ground contacts + our recent losses) plus one air
corridor raster, per candidate a site search reaches (at most the search's
probe count, every 30 s while searching) and once a second for a running
site. Loss is O(1) amortised (the window is pruned as it grows).

******************************************************************************/
namespace SiteSafety {

    array<AIFloat3> lossPos;
    array<int> lossFrame;

    bool On() { return Global::SiteSafety::On; }

    void Prune()
    {
        const int from = ai.frame - Global::SiteSafety::FightLossWindowSeconds * SECOND;
        int n = 0;
        while (uint(n) < lossFrame.length() && lossFrame[n] < from) ++n;
        if (n > 0) { lossFrame.removeRange(0, n); lossPos.removeRange(0, n); }
    }

    // Main AiUnitDestroyed (through LolCannon::Destroyed): one of ours died
    void Loss(CCircuitUnit@ u)
    {
        if (!On() || u is null) return;
        // armed aircraft die wherever they patrol or raid (headless Glitters 12-15: base-wide "fights" from them);
        // unarmed air - the crews' constructors - still count
        if (u.circuitDef !is null && u.circuitDef.IsAbleToFly() && u.circuitDef.GetMaxRange() > 0.0f) return;
        Prune();
        lossPos.insertLast(u.GetPos(ai.frame));
        lossFrame.insertLast(ai.frame);
        if (lossPos.length() > 600) { lossPos.removeAt(0); lossFrame.removeAt(0); }
    }

    int LossesNear(const AIFloat3 &in p, float r)
    {
        Prune();
        int n = 0;
        for (uint i = 0; i < lossPos.length(); ++i) if (MapHelpers::SqDist(lossPos[i], p) < r * r) ++n;
        return n;
    }

    // Enemy armed mobile ground contacts within r of p: their metal (count in n)
    float EnemyFight(const AIFloat3 &in p, float r, int &out n)
    {
        n = 0;
        float metal = 0.0f;
        const int contacts = aiBattle.GetGroundContactCount();
        for (int i = 0; i < contacts; ++i) {
            if (MapHelpers::SqDist(aiBattle.GetGroundContactPos(i), p) > r * r) continue;
            const int defId = aiBattle.GetGroundContactDefId(i);
            if (defId < 1 || defId > ai.GetDefCount()) continue;   // ai.GetCircuitDef(Id) indexes without a bounds check
            const CCircuitDef@ d = ai.GetCircuitDef(defId);
            if (d is null || !d.IsMobile() || d.GetMaxRange() <= 0.0f) continue;
            ++n;
            metal += d.costM;
        }
        return metal;
    }

    // "" when no live ground fight is at p, else what
    string Fight(const AIFloat3 &in p)
    {
        const float r = Global::SiteSafety::FightRadius;
        int n = 0;
        const float metal = EnemyFight(p, r, n);
        if (metal >= Global::SiteSafety::FightEnemyCost)
            return "live fight: " + n + " enemy armed ground units (" + int(metal) + " M) within " + int(r);
        const int lost = LossesNear(p, r);
        if (lost >= Global::SiteSafety::FightLosses)
            return "live fight: " + lost + " of our units lost within " + int(r) + " in " + Global::SiteSafety::FightLossWindowSeconds + " s";
        return "";
    }

    // How far p stands ahead of our side (> 0 ahead); how says which line
    float Ahead(const AIFloat3 &in p, string &out how)
    {
        bool known = false;
        const float b = PorcFrontLine::Behind(p, known);
        if (known) { how = "porc line"; return -b - Global::SiteSafety::PorcAheadMax; }
        how = "midline";
        const array<AIFloat3> enemies = Lanes::EnemyStarts();
        const array<AIFloat3> allies = Lanes::AllyStarts();
        if (enemies.length() == 0 || allies.length() == 0) return -1.0f;
        float best = 1.0e30f; uint bi = 0;
        for (uint i = 0; i < enemies.length(); ++i) {
            const float sq = MapHelpers::SqDist(enemies[i], p);
            if (sq < best) { best = sq; bi = i; }
        }
        float ab = 1.0e30f;
        for (uint i = 0; i < allies.length(); ++i) ab = AiMin(ab, MapHelpers::SqDist(allies[i], enemies[bi]));
        return sqrt(ab) * Global::SiteSafety::MidlineShare - sqrt(best);
    }

    string Front(const AIFloat3 &in p)
    {
        string how;
        const float a = Ahead(p, how);
        if (a <= 0.0f) return "";
        return "ahead of our side: " + int(a) + " past the " + how;
    }

    // "" when the crews can fly from `from` to p, else what
    // airMax < 0: AirRouteThreat (the lolcannon passes CannonAirRouteThreat)
    string Route(const AIFloat3 &in from, const AIFloat3 &in p, float airMax = -1.0f)
    {
        if (from.x < 0.0f) return "";
        const float t = aiBattle.AirThreatAlong(from, p, Global::SiteSafety::AirRoutePadding);
        // an infinite answer is a route the corridor test cannot measure (near the map's edge): not refused
        if (t > 1.0e30f || t != t || t <= (airMax >= 0.0f ? airMax : Global::SiteSafety::AirRouteThreat)) return "";
        return "enemy air threat " + int(t * 10.0f) / 10.0f + " on the flight from home";
    }

    // "" when p may be a site (front, fight, route), else why not
    string Refuse(const AIFloat3 &in p, const AIFloat3 &in home, float airMax = -1.0f)
    {
        if (!On()) return "";
        string why = Front(p);
        if (why.length() > 0) return why;
        why = Fight(p);
        if (why.length() > 0) return why;
        return Route(home, p, airMax);
    }

    // A running site is not refused for its own front: it was on our side when chosen, and the
    // porc line moves as porc is lost; a fight or the route holds its crews (Hold)
    string Unsafe(const AIFloat3 &in p, const AIFloat3 &in home, float airMax = -1.0f)
    {
        if (!On()) return "";
        const string why = Fight(p);
        if (why.length() > 0) return why;
        return Route(home, p, airMax);
    }

    // The step-back limit set at frame `since` has run StepCapResetSeconds (owner 2026-12-15: reset every
    // 3 minutes, in case repeated cancellations pushed it back and our forces moved forward again)
    bool CapExpired(float cap, int since)
    {
        return cap >= 0.0f && since >= 0 && ai.frame - since >= Global::SiteSafety::StepCapResetSeconds * SECOND;
    }

    // ------------------------------------------------------------ the hold (one per program)

    class Hold {
        int from = -1;          // frame the hold began, -1 none
        int quietFrom = -1;     // first frame of the current safe spell
        string why = "";
        bool Active() { return from >= 0; }
        void Begin(const string &in w) { if (from < 0) { from = ai.frame; quietFrom = -1; why = w; } }
        void End() { from = -1; quietFrom = -1; why = ""; }
        // Once a second: 1 the site has been safe HoldQuietSeconds (the hold ends), -1 unsafe
        // HoldMaxSeconds (move on), 0 still holding
        int Tick(const string &in unsafe)
        {
            if (from < 0) return 1;
            if (unsafe.length() > 0) {
                quietFrom = -1; why = unsafe;
                return (ai.frame - from >= Global::SiteSafety::HoldMaxSeconds * SECOND) ? -1 : 0;
            }
            if (quietFrom < 0) quietFrom = ai.frame;
            if (ai.frame - quietFrom >= Global::SiteSafety::HoldQuietSeconds * SECOND) { End(); return 1; }
            return 0;
        }
        int Seconds() { return from < 0 ? 0 : (ai.frame - from) / SECOND; }
    }
}  // namespace SiteSafety
