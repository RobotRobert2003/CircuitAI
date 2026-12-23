// Owner 2026-12-14: lane porc artillery. Settings: settings/shared/lane_porc_arty.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../settings/shared/lane_porc_arty.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../world/lanes.as"
#include "../world/coverage_lanes.as"
#include "../combat/battle_squads.as"
#include "front_arty_squad.as"

/******************************************************************************

LANE PORC ARTILLERY

Owner 2026-12-14: "seeing an individual enemy human/AI opposing a FRONT in its
lane that builds at least 2 heavy laser towers, or an equivalent amount of
metal in porc, prompts that FRONT to build a T2 artillery squad once its T2
factory is done and the first T2 cons from that factory are done. The T2
artillery squad is that artillery battlegroup that moves down the lane and
attacks as artillery does."

FRONT only.

  census  every ScanSeconds, aiMilitaryMgr.EnemyLandPorc (native): every enemy
          ground-armed static our ally team knows (seen or ghost), reach <=
          PorcMaxRange, no supers, with its owner team. It counts once finished,
          or 20 s after it was first seen under construction (owner rule).
  lane    our FRONT seat lane (CoverageLanes, oriented to the enemy), else the
          straight line from our start to the nearest enemy start. A porc is in
          it within LaneHalfWidth of it, and (NearestLaneOnly) when no allied
          FRONT lane passes nearer.
  trigger per enemy team, over its counted porc in our lane: at least
          HeavyLaserCount heavy laser towers (HeavyLasers), or metal at least
          HeavyLaserCount x the cheapest heavy laser tower x MetalShare. Each
          triggering team is served once, MaxSquads per game.
  squad   on the next ask (factory.as, and inside Brush Guard production)
          of a finished T2 bot lab or vehicle plant of ours
          (not an edge or spam lab) that has already turned out a finished T2
          constructor (producer = that lab): the faction's T2 artillery squad
          through FrontArtySquad (vehicle plant: Begin, the vehicle squad with its
          radar/jammer/flak; bot lab: the artillery bot squad), as the native
          battle squad Template (the normal t2_artillery battlegroup). It
          gathers at the rally, then walks our own lane and keeps it
          (BattleSquads::KeepLane); the fighting is the native artillery
          controller's. Owner 2026-12-19 (EarlyDeparture): its first screen
          unit, one radar, one jammer, one flak and its first artillery unit
          are built first and it sets off as soon as they are out; the rest
          of the battlegroup follows from the same lab and joins it on the
          way.

Log [FRONT][LanePorcArty]. Cost: the census is O(enemy units) native plus
O(P x lane vertices) for P porc every ScanSeconds; the lab check is
O(own T2 constructors) per factory ask until the squad is queued.

******************************************************************************/
namespace LanePorcArty {
    bool loaded = false;
    array<int> heavyIds;              // def ids of the heavy laser towers
    float metalLine = 880.0f;
    int nextScan = 0, nextLog = 0, retryAt = 0;
    array<int> pendingTeams;          // triggered, not yet served
    array<string> pendingWhy;         // parallel
    array<int> servedTeams;           // got a squad (or are queued for one)
    int queued = 0;
    array<int> readyLabs;             // T2 labs that turned out a finished T2 constructor
    array<int> waitLogged;            // labs already logged as waiting for their first T2 constructor

    bool Enabled() {
        return Global::LanePorcArty::Enabled && Global::AISettings::Role == AiRole::FRONT;
    }

    void Log(const string &in m) { GenericHelpers::LogUtil("[FRONT][LanePorcArty] " + m, 1); }

    void Load() {
        if (loaded) return;
        loaded = true;
        float cheapest = 1.0e30f;
        for (uint i = 0; i < Global::LanePorcArty::HeavyLasers.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(Global::LanePorcArty::HeavyLasers[i]);
            if (d is null) continue;
            heavyIds.insertLast(d.id);
            cheapest = AiMin(cheapest, d.costM);
        }
        if (cheapest > 1.0e29f) cheapest = 440.0f;
        metalLine = float(AiMax(1, Global::LanePorcArty::HeavyLaserCount)) * cheapest * AiMax(0.0f, Global::LanePorcArty::MetalShare);
        if (Enabled()) Log("on: " + Global::LanePorcArty::HeavyLaserCount + " heavy laser towers (" + heavyIds.length()
            + " kinds) or " + int(metalLine) + " metal of one enemy's porc in our lane; template " + Global::LanePorcArty::Template
            + (BattleSquads::Has(Global::LanePorcArty::Template) ? "" : " (missing: t2_artillery)"));
    }

    // Our lane: the FRONT seat lane, else our start -> the nearest enemy start.
    array<AIFloat3>@ OurLane() {
        array<AIFloat3>@ lane = CoverageLanes::LaneOf(ai.teamId);
        if (lane !is null && lane.length() >= 2) return lane;
        array<AIFloat3> line;
        const AIFloat3 home = Global::Map::StartPos;
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        float best = 1.0e30f;
        AIFloat3 enemy = AIFloat3(float(AiTerrainWidth()) - home.x, 0.0f, float(AiTerrainHeight()) - home.z);
        for (uint i = 0; i < starts.length(); ++i) {
            const float d = starts[i].SqDistance2D(home);
            if (d < best) { best = d; enemy = starts[i]; }
        }
        line.insertLast(home); line.insertLast(enemy);
        return line;
    }

    bool Served(int team) { return servedTeams.find(team) >= 0 || pendingTeams.find(team) >= 0; }

    // AiUpdate (FRONT main update, every second): the census every ScanSeconds.
    void Tick() {
        if (!Enabled()) return;
        Load();
        if (ai.frame < nextScan) return;
        nextScan = ai.frame + int(AiMax(1.0f, Global::LanePorcArty::ScanSeconds) * SECOND);
        if (queued >= Global::LanePorcArty::MaxSquads) return;
        array<float>@ porc = aiMilitaryMgr.EnemyLandPorc(Global::LanePorcArty::PorcMaxRange);
        if (porc is null) return;
        array<AIFloat3>@ lane = OurLane();
        array<array<AIFloat3>@> allies;
        if (Global::LanePorcArty::NearestLaneOnly) {
            const array<int>@ teams = CoverageLanes::LaneTeams();
            for (uint t = 0; t < teams.length(); ++t) {
                if (teams[t] == ai.teamId) continue;
                array<AIFloat3>@ p = CoverageLanes::LaneOf(teams[t]);
                if (p !is null) allies.insertLast(p);
            }
        }
        array<int> teams, heavies, pieces;
        array<float> metal;
        array<string> kinds;   // per team: "name x n, ..." for the trigger line
        int inLane = 0, building = 0;
        for (uint i = 0; i + 5 < porc.length(); i += 6) {
            const AIFloat3 at(porc[i + 2], 0.0f, porc[i + 3]);
            float off;
            CoverageLanes::Progress(lane, at, off);
            if (off > Global::LanePorcArty::LaneHalfWidth) continue;
            bool theirs = false;
            for (uint a = 0; a < allies.length() && !theirs; ++a) {
                float o;
                CoverageLanes::Progress(allies[a], at, o);
                theirs = o < off;
            }
            if (theirs) continue;
            ++inLane;
            if (porc[i + 5] < 0.5f) { ++building; continue; }
            const int team = int(porc[i]);
            int k = teams.find(team);
            if (k < 0) {
                k = int(teams.length());
                teams.insertLast(team); heavies.insertLast(0); pieces.insertLast(0); metal.insertLast(0.0f); kinds.insertLast("");
            }
            CCircuitDef@ pd = ai.GetCircuitDef(int(porc[i + 1]));
            kinds[k] += (kinds[k] == "" ? "" : " ") + (pd is null ? "?" : pd.GetName());
            if (heavyIds.find(int(porc[i + 1])) >= 0) heavies[k] += 1;
            pieces[k] += 1;
            metal[k] += porc[i + 4];
        }
        for (uint k = 0; k < teams.length(); ++k) {
            if (Served(teams[k])) continue;
            const bool byHeavy = heavies[k] >= Global::LanePorcArty::HeavyLaserCount;
            if (!byHeavy && metal[k] < metalLine) continue;
            const string why = "enemy team " + teams[k] + " has " + pieces[k] + " porc in our lane (" + heavies[k]
                + " heavy laser towers, " + int(metal[k]) + " metal; line " + Global::LanePorcArty::HeavyLaserCount
                + " or " + int(metalLine) + "): " + kinds[k];
            pendingTeams.insertLast(teams[k]);
            pendingWhy.insertLast(why);
            Log("TRIGGER: " + why + "; a T2 artillery squad once our T2 factory and its first T2 constructor are out");
        }
        if (pendingTeams.length() == 0 && ai.frame >= nextLog) {
            nextLog = ai.frame + int(AiMax(5.0f, Global::LanePorcArty::LogSeconds) * SECOND);
            string per = "";
            for (uint k = 0; k < teams.length(); ++k)
                per += (per == "" ? "" : ", ") + "team " + teams[k] + ": " + heavies[k] + " HLT/" + int(metal[k]) + " m";
            Log("census: " + inLane + " enemy porc in our lane (" + building + " still under the 20 s build grace)"
                + (per == "" ? "" : "; " + per) + "; lane " + lane.length() + " points");
        }
    }

    // Has T2 lab u turned out a finished T2 constructor? Remembered once true.
    bool ConsOut(CCircuitUnit@ u, const string &in side, bool bot) {
        if (readyLabs.find(u.id) >= 0) return true;
        array<string> names;
        if (bot) names = UnitHelpers::GetT2BotConstructors(side);
        else names = UnitHelpers::GetT2VehicleConstructors(side);
        for (uint n = 0; n < names.length(); ++n) {
            CCircuitDef@ d = ai.GetCircuitDef(names[n]);
            if (d is null) continue;
            array<Id> ids;
            ai.GetOwnedUnitIdsForDef(d, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ c = ai.GetTeamUnit(ids[i]);
                if (c is null || c.GetProducerId() != u.id || c.GetBuildProgress() < 1.0f) continue;
                readyLabs.insertLast(u.id);
                Log("T2 " + (bot ? "bot lab " : "vehicle plant ") + u.circuitDef.GetName() + " " + u.id
                    + ": first T2 constructor " + names[n] + " " + c.id + " is out");
                return true;
            }
        }
        if (waitLogged.find(u.id) < 0) {
            waitLogged.insertLast(u.id);
            Log("T2 " + (bot ? "bot lab " : "vehicle plant ") + u.circuitDef.GetName() + " " + u.id
                + " stands; the squad waits for its first T2 constructor");
        }
        return false;
    }

    // Factory MakeTask (FRONT): the squad's first recruit at a ready T2 lab, else null. Asked in manager/factory.as
    // beside the rocket artillery escort, and inside a Brush Guard's production (defensive_groups.as) the same way,
    // so continuous Brush Guard production does not starve it.
    IUnitTask@ Produce(CCircuitUnit@ u) {
        if (!Enabled() || pendingTeams.length() == 0 || u is null || u.circuitDef is null) return null;
        const string factoryName = u.circuitDef.GetName();
        const string side = UnitHelpers::GetSideForUnitName(factoryName);
        if (queued >= Global::LanePorcArty::MaxSquads || ai.frame < retryAt || u.GetBuildProgress() < 1.0f) return null;
        const bool bot = UnitHelpers::IsT2BotLab(factoryName);
        if (!bot && !UnitHelpers::IsT2VehicleLab(factoryName)) return null;
        if (EdgeLanes::IsEdgeLab(u) || Spam::routeByFactory.exists("" + u.id)) return null;
        if (!ConsOut(u, side, bot)) return null;
        if (FrontArtySquad::Gathering(u.id) || (bot && FrontArtySquad::BotGathering())) return null;
        if (DefensiveGroups::ArtyHalted()) return null;   // owner 2026-12-18: the trigger waits for the halt to end
        const string tmpl = BattleSquads::Has(Global::LanePorcArty::Template) ? Global::LanePorcArty::Template : "";
        const string label = bot ? "lane porc artillery bot squad" : "lane porc artillery squad";
        IUnitTask@ first = bot
            ? FrontArtySquad::Queue(u, null, side, FrontArtySquad::BotComposition(side, true), -1, label,
                Global::RoleSettings::Front::T2BotSquadGatherSeconds, tmpl, Global::LanePorcArty::EarlyDeparture)
            : FrontArtySquad::Begin(u, side, Global::RoleSettings::Front::VehicleT2TankMassGatherSeconds, tmpl, true,
                Global::LanePorcArty::EarlyDeparture);
        if (first is null) {
            retryAt = ai.frame + int(AiMax(1.0f, Global::LanePorcArty::RetrySeconds) * SECOND);
            Log("no squad member buildable at " + factoryName + " " + u.id + "; next try at " + (retryAt / SECOND) + " s");
            return null;
        }
        FrontArtySquad::KeepLaneLast(label);
        const int team = pendingTeams[0];
        Log("squad queued at " + factoryName + " " + u.id + " (" + side + ", template "
            + (tmpl == "" ? "t2_artillery" : tmpl) + ") for " + pendingWhy[0]);
        servedTeams.insertLast(team);
        pendingTeams.removeAt(0); pendingWhy.removeAt(0);
        ++queued;
        if (queued >= Global::LanePorcArty::MaxSquads && pendingTeams.length() > 0) {
            Log("MaxSquads " + Global::LanePorcArty::MaxSquads + " reached; " + pendingTeams.length() + " other trigger(s) dropped");
            pendingTeams.resize(0); pendingWhy.resize(0);
        }
        return first;
    }
}
