#include "../../define.as"
#include "../../unit.as"
#include "../../global.as"
#include "../../settings/shared/commander_keepout.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../world/lanes.as"

// Commander keep-out (2026-12-20; settings/shared/commander_keepout.as, off by default).
//
// Every second: each living enemy commander we can see (or saw in the last MemorySeconds) gets a bubble of
// Radius elmos, unless he stands inside our start box, near an allied start or near our own commander. Any
// of our armed ground army units found inside a bubble is sent straight back out to Radius + ExitMargin.
// The unit's own task may send it in again; it is turned round again the next second, so the army fights a
// commander's fort from its edge instead of inside his D-gun and laser reach.
//
// Not covered here (needs the DLL): target choice still picks units inside a bubble, and the commander's
// health is not known to scripts, so there is no "finish a hurt commander" exception.
//
// Cost: O(G) ground contacts + O(U * B) per second for U tracked army units and B bubbles (B <= enemy
// commanders in sight); one move order per unit inside a bubble per second; nothing while B is 0.
namespace CommanderKeepOut {
    final class Bubble {
        int id = -1;
        AIFloat3 pos;
        int seen = 0;
    }

    array<int> units;          // ids of our armed ground army units
    array<Bubble@> bubbles;
    int lastTick = -100000;
    int lastLog = 0;
    int orders = 0, ordersAtLog = 0, exempted = 0;
    dictionary pushed;         // unit id -> true, every unit ever turned round (log only)
    array<AIFloat3> towerPos;  // known enemy ground-firing towers near a bubble (rebuilt each tick that has a bubble)
    array<float> towerReach;
    int lengthened = 0;

    bool Enabled() { return Global::CommanderKeepOut::Enabled && Global::CommanderKeepOut::Radius > 0.0f; }

    bool CommanderName(const string &in n)
    {
        if (n.length() < 6) return false;
        const string head = n.substr(0, 6);
        return head == "armcom" || head == "corcom" || head == "legcom";
    }

    // Military::AiUnitAdded, before any group takes the unit
    void UnitAdded(CCircuitUnit@ unit)
    {
        if (!Enabled() || unit is null || unit.circuitDef is null) return;
        const CCircuitDef@ d = unit.circuitDef;
        if (!d.IsMobile() || d.IsAbleToFly() || d.GetMaxRange() <= 0.0f) return;
        if (d.IsRoleAny(Unit::Role::COMM.mask) || d.IsRoleAny(Unit::Role::BUILDER.mask)) return;
        if (units.find(unit.id) < 0) units.insertLast(unit.id);
    }

    bool Defending(const AIFloat3 &in c)
    {
        if (Global::CommanderKeepOut::StartBoxExempt && aiSetupMgr.FriendlyStartBoxAt(c) == 1) return true;
        const float br = Global::CommanderKeepOut::BaseRadius;
        if (br > 0.0f) {
            array<AIFloat3> allies = Lanes::AllyStarts();
            for (uint i = 0; i < allies.length(); ++i)
                if (MapHelpers::SqDist(c, allies[i]) < br * br) return true;
        }
        const float cr = Global::CommanderKeepOut::OwnCommanderRadius;
        CCircuitUnit@ com = Builder::GetCommander();
        if (cr > 0.0f && com !is null && MapHelpers::SqDist(c, com.GetPos(ai.frame)) < cr * cr) return true;
        return false;
    }

    void Observe()
    {
        const int n = aiBattle.GetGroundContactCount();
        for (int i = 0; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || !CommanderName(d.GetName())) continue;
            const int id = aiBattle.GetGroundContactId(i);
            Bubble@ b = null;
            for (uint k = 0; k < bubbles.length(); ++k) if (bubbles[k].id == id) { @b = bubbles[k]; break; }
            if (b is null) { @b = Bubble(); b.id = id; bubbles.insertLast(b); }
            b.pos = aiBattle.GetGroundContactPos(i);
            b.seen = ai.frame;
        }
        const int keep = Global::CommanderKeepOut::MemorySeconds * SECOND;
        for (int k = int(bubbles.length()) - 1; k >= 0; --k)
            if (ai.frame - bubbles[k].seen > keep) bubbles.removeAt(uint(k));
    }

    void AddTower(const AIFloat3 &in p, int defId, const array<AIFloat3> &in live)
    {
        CCircuitDef@ d = ai.GetCircuitDef(defId);
        if (d is null || d.IsMobile() || !d.HasSurfToLand()) return;
        const float reach = d.GetMaxRange();
        if (reach <= 0.0f) return;
        const float scan = Global::CommanderKeepOut::TowerScan;
        for (uint k = 0; k < live.length(); ++k) {
            if (MapHelpers::SqDist(p, live[k]) > scan * scan) continue;
            towerPos.insertLast(p); towerReach.insertLast(reach + 60.0f);
            return;
        }
    }

    void ScanTowers(const array<AIFloat3> &in live)
    {
        towerPos.resize(0); towerReach.resize(0);
        if (!Global::CommanderKeepOut::ExitClearsTowers) return;
        const int nc = aiBattle.GetGroundContactCount();
        for (int i = 0; i < nc; ++i) AddTower(aiBattle.GetGroundContactPos(i), aiBattle.GetGroundContactDefId(i), live);
        const int ng = aiBattle.GetGhostCount();
        for (int i = 0; i < ng; ++i) AddTower(aiBattle.GetGhostPos(i), aiBattle.GetGhostDefId(i), live);
    }

    bool UnderTower(float x, float z)
    {
        for (uint t = 0; t < towerPos.length(); ++t) {
            const float dx = x - towerPos[t].x, dz = z - towerPos[t].z;
            if (dx * dx + dz * dz < towerReach[t] * towerReach[t]) return true;
        }
        return false;
    }

    // Main::AiUpdate (every 30 frames); self-limited to once per second.
    void Tick()
    {
        if (!Enabled() || ai.frame < lastTick + SECOND) return;
        lastTick = ai.frame;
        Observe();
        array<AIFloat3> live;
        for (uint k = 0; k < bubbles.length(); ++k) {
            if (Defending(bubbles[k].pos)) { ++exempted; continue; }
            live.insertLast(bubbles[k].pos);
        }
        if (live.length() > 0) {
            ScanTowers(live);
            const float R = Global::CommanderKeepOut::Radius;
            const float outTo = R + Global::CommanderKeepOut::ExitMargin;
            const float w = float(AiTerrainWidth()), h = float(AiTerrainHeight());
            for (int i = int(units.length()) - 1; i >= 0; --i) {
                CCircuitUnit@ u = ai.GetTeamUnit(units[i]);
                if (u is null) { units.removeAt(uint(i)); continue; }
                const AIFloat3 p = u.GetPos(ai.frame);
                for (uint k = 0; k < live.length(); ++k) {
                    const float sq = MapHelpers::SqDist(p, live[k]);
                    if (sq >= R * R) continue;
                    float dx = p.x - live[k].x, dz = p.z - live[k].z;
                    float len = sqrt(dx * dx + dz * dz);
                    if (len < 1.0f) { dx = 1.0f; dz = 0.0f; len = 1.0f; }
                    float dist = outTo;
                    if (towerPos.length() > 0) {
                        const float most = outTo + Global::CommanderKeepOut::ExitMaxExtra;
                        const float step = AiMax(50.0f, Global::CommanderKeepOut::ExitStep);
                        while (dist < most && UnderTower(live[k].x + dx / len * dist, live[k].z + dz / len * dist)) dist += step;
                        if (dist > outTo) ++lengthened;
                    }
                    AIFloat3 to(AiMax(64.0f, AiMin(w - 64.0f, live[k].x + dx / len * dist)), 0.0f,
                                AiMax(64.0f, AiMin(h - 64.0f, live[k].z + dz / len * dist)));
                    u.CmdMoveTo(to);
                    ++orders;
                    pushed.set("" + units[i], true);
                    break;
                }
            }
        }
        if (ai.frame - lastLog >= Global::CommanderKeepOut::LogSeconds * SECOND && orders != ordersAtLog) {
            lastLog = ai.frame; ordersAtLog = orders;
            GenericHelpers::LogUtil("[CommanderKeepOut] bubbles=" + live.length() + " (of " + bubbles.length() + " commanders in sight) army="
                + units.length() + " orders=" + orders + " units turned round=" + pushed.getSize() + " defending skips=" + exempted
                + " towers=" + towerPos.length() + " lengthened=" + lengthened, 1);
        }
    }
}
