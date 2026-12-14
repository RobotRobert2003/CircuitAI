// Naval constructors stay out of reach of seen enemy ships (owner, 2026-12-12): "If spotted by any
// unit, all 3 types of construction ships/subs retreat to out of weapon range."
//   construction ships   armcs, corcs, legnavyconship ("Construction Ship")
//   advanced con subs    armacsub, coracsub ("Advanced Construction Sub"), leganavyconsub
//                        ("Advanced Construction Submarine")
//   naval engineers      armmls Voyager, cormls Pathfinder, leganavyengineer Artifex ("Naval Engineer")
// (names checked against BAR language/en/units.json, 2026-12-12)
//
// A threat is an enemy mobile unit on or under water that an allied unit sees now (LOS, not radar
// or memory: aiBattle's sea contacts with an owner team), not a constructor, and armed against this
// constructor: a surface hull is hit by surface weapons and torpedoes, a submerged sub only by
// anti-sub weapons. Its reach is the weapon's true range (CCircuitDef max range for that target
// class); the constructor keeps reach * SafetyFactor + SafetyPad away (the owner's 98% rule says
// our units fire from 98% of true range, so staying out uses true range plus 2%).
//  - Tick (main.as AiUpdate, once a second): a constructor inside a threat's reach withdraws
//    straight away from it to WithdrawExtra past the edge (Wait task + one MOVE, as SeaExpansion's
//    withdraw), re-issued only when the threat moved or the last order ran out.
//  - Filter (Builder::AiMakeTask): a task whose spot lies inside a threat's reach plus the
//    builder's build distance is refused (the builder would stand inside to work on it); a short
//    wait instead, so no program walks it back in while the ship is seen.
// Cost: one sea-contact pass per frame it is read (native caches per frame), O(constructors x
// threats) distance tests; both lists are small. Nothing runs while we own no naval constructor.
namespace SeaConSafety {
    array<int> cons;           // our naval constructors (ids), kept by AiUnitAdded / AiUnitRemoved
    dictionary withdrawUntil;  // id -> frame the current withdraw order ends
    dictionary withdrawFrom;   // id -> threat id the order is from

    // threats seen this frame
    int threatFrame = -1;
    array<AIFloat3> tPos;
    array<float> tSurf;        // reach against a surface hull (0: cannot)
    array<float> tSub;         // reach against a submerged sub (0: cannot)
    array<int> tId;
    int lastLog = -100000;

    bool IsNavalCon(const CCircuitDef@ d) {
        if (d is null) return false;
        const string n = d.GetName();
        return n == "armcs" || n == "corcs" || n == "legnavyconship"
            || n == "armacsub" || n == "coracsub" || n == "leganavyconsub"
            || n == "armmls" || n == "cormls" || n == "leganavyengineer";
    }

    void Added(CCircuitUnit@ u) {
        if (u !is null && IsNavalCon(u.circuitDef) && cons.find(u.id) < 0) cons.insertLast(u.id);
    }
    void Removed(CCircuitUnit@ u) {
        if (u is null) return;
        const int i = cons.find(u.id);
        if (i >= 0) cons.removeAt(i);
        withdrawUntil.delete("" + u.id);
        withdrawFrom.delete("" + u.id);
    }

    void Refresh() {
        if (threatFrame == ai.frame) return;
        threatFrame = ai.frame;
        tPos.resize(0); tSurf.resize(0); tSub.resize(0); tId.resize(0);
        const int n = aiBattle.GetSeaForceCount();
        for (int i = 0; i < n; ++i) {
            const int flags = aiBattle.GetSeaForceFlags(i);
            // 1 ours, 8 static, 128 remembered only; owner team < 0: not in an ally's sight now
            if ((flags & (1 | 8 | 128)) != 0 || aiBattle.GetSeaForceTeam(i) < 0) continue;
            const int defId = aiBattle.GetSeaForceDefId(i);
            const CCircuitDef@ d = defId >= 0 ? ai.GetCircuitDef(defId) : null;
            if (d is null || d.GetBuildSpeed() > 0 || d.IsAbleToFly()) continue;
            float surf = 0.0f, sub = 0.0f;
            if (d.HasSurfToLand() || d.HasSubToLand()) surf = AiMax(d.GetMaxRange(1), d.GetMaxRange(2));   // LAND, WATER
            if (d.HasSurfToWater() || d.HasSubToWater()) sub = d.GetMaxRange(2);                          // WATER
            if (surf <= 0.0f && sub <= 0.0f) continue;
            tPos.insertLast(aiBattle.GetSeaForcePos(i));
            tSurf.insertLast(surf); tSub.insertLast(sub);
            tId.insertLast(aiBattle.GetSeaForceId(i));
        }
    }

    float Keep(float reach) {
        return reach * Global::RoleSettings::Sea::ConSafetyFactor + Global::RoleSettings::Sea::ConSafetyPad;
    }
    float Reach(uint i, bool sub) { return sub ? tSub[i] : tSurf[i]; }

    // The most urgent threat at p for this hull: index and how far inside its keep distance (+extra)
    int Worst(const AIFloat3 &in p, bool sub, float extra, float &out depth) {
        depth = 0.0f;
        int worst = -1;
        for (uint i = 0; i < tPos.length(); ++i) {
            const float r = Reach(i, sub);
            if (r <= 0.0f) continue;
            const float keep = Keep(r) + extra;
            const float sq = MapHelpers::SqDist(p, tPos[i]);
            if (sq >= keep * keep) continue;
            const float inside = keep - sqrt(sq);
            if (inside > depth) { depth = inside; worst = int(i); }
        }
        return worst;
    }

    bool Free(CCircuitUnit@ u) {
        IUnitTask@ t = u.task;
        return t is null || !(t.IsEnemyReclaim() || t.GetType() == int(Task::Type::PLAYER)
            || t.GetType() == int(Task::Type::RETREAT));
    }

    // A water spot away from threat i: straight away first, then turned up to 90 degrees each way
    AIFloat3 Away(CCircuitUnit@ u, const AIFloat3 &in from, uint i, float dist) {
        float dx = from.x - tPos[i].x, dz = from.z - tPos[i].z;
        const float len = sqrt(dx * dx + dz * dz);
        if (len < 1.0f) { dx = 1.0f; dz = 0.0f; } else { dx /= len; dz /= len; }
        const array<float> turns = { 0.0f, 0.5236f, -0.5236f, 1.0472f, -1.0472f, 1.5708f, -1.5708f };
        for (uint k = 0; k < turns.length(); ++k) {
            const float c = cos(turns[k]), s = sin(turns[k]);
            AIFloat3 p(from.x + (dx * c - dz * s) * dist, from.y, from.z + (dx * s + dz * c) * dist);
            if (p.x < 32.0f || p.z < 32.0f || p.x > float(AiTerrainWidth()) - 32.0f || p.z > float(AiTerrainHeight()) - 32.0f) continue;
            if (aiBattle.Height(p) >= 0.0f || !aiTerrainMgr.CanMoveTo(u, p)) continue;
            return p;
        }
        return AIFloat3(-1, 0, -1);
    }

    // main.as AiUpdate: once a second
    void Tick() {
        if (cons.length() == 0) return;
        Refresh();
        if (tPos.length() == 0) return;
        for (uint c = 0; c < cons.length(); ++c) {
            CCircuitUnit@ u = ai.GetTeamUnit(cons[c]);
            if (u is null || u.circuitDef is null || !Free(u)) continue;
            const bool sub = UnitHelpers::IsAdvancedConSub(u.circuitDef);
            const AIFloat3 at = u.GetPos(ai.frame);
            float depth;
            const int w = Worst(at, sub, 0.0f, depth);
            if (w < 0) continue;
            const string key = "" + u.id;
            int64 until = 0, from = -1;
            // still on an order from the same ship: let it run (one MOVE per threat, not per second)
            if (withdrawUntil.get(key, until) && ai.frame < until && withdrawFrom.get(key, from) && from == tId[w]) continue;
            const float dist = depth + Global::RoleSettings::Sea::ConSafetyWithdrawExtra;
            const AIFloat3 safe = Away(u, at, uint(w), dist);
            if (safe.x < 0.0f) continue;
            const int id = u.id;
            const string name = u.circuitDef.GetName();
            aiBuilderMgr.AssignTask(u, aiBuilderMgr.Enqueue(TaskB::Wait(Global::RoleSettings::Sea::ConSafetyWaitSeconds * SECOND)));
            @u = ai.GetTeamUnit(id);
            if (u is null) continue;
            u.CmdMoveTo(safe);
            withdrawUntil.set(key, int64(ai.frame + Global::RoleSettings::Sea::ConSafetyWaitSeconds * SECOND));
            withdrawFrom.set(key, int64(tId[w]));
            if (ai.frame - lastLog >= 5 * SECOND) {
                lastLog = ai.frame;
                GenericHelpers::LogUtil("[SEA][ConSafety] " + name + " " + id + " withdraws " + int(dist) + " from enemy "
                    + tId[w] + " (reach " + int(Reach(uint(w), sub)) + ") to (" + int(safe.x) + "," + int(safe.z) + ")", 1);
            }
        }
    }

    // Builder::AiMakeTask: a task that would put the constructor inside a seen ship's reach waits
    IUnitTask@ Filter(CCircuitUnit@ u, IUnitTask@ t) {
        if (u is null || !IsNavalCon(u.circuitDef) || !Free(u)) return t;
        Refresh();
        if (tPos.length() == 0) return t;
        IUnitTask@ check = (t is null) ? u.task : t;
        IBuilderTask@ b = cast<IBuilderTask>(check);
        if (b is null || b.IsDead() || SubLandGuard::NotAProject(b)) return t;
        const AIFloat3 p = b.GetBuildPos();
        if (p.x < 0.0f) return t;
        float depth;
        const bool sub = UnitHelpers::IsAdvancedConSub(u.circuitDef);
        if (Worst(p, sub, u.circuitDef.GetBuildDistance(), depth) < 0) return t;
        if (t !is null && t !is u.task) SubLandGuard::Drop(t);
        return aiBuilderMgr.Enqueue(TaskB::Wait(2 * SECOND));
    }
}
