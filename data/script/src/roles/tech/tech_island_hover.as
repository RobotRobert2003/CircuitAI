// TECH island hovercraft lane (owner 2026-12-08: "when it is detected that there's an unreachable landmass by
// tech that aircons might otherwise make a spam lane, instead make a hovercraft spam lane there with the same
// rallies and building repeat command scout hovercraft").
//
// Detection: TechFactories::Plan skips every front cluster spot TECH's land constructors cannot walk to
// (LandRoute::GroundReach: the side's T1 construction bot's movement area from the base) and keeps the first
// T1 one (islandSpot). Here an air constructor builds the side's T1 hovercraft plant on that spot while spam
// is on, at most IslandHoverLabs at a time. Spam registers the plant on its first ask (Spam::hoverLabs): it
// repeats the side's scout hovercraft (IslandHoverScout) and sends them down its own spam lane, the same
// route task, spread lane, rally points and end corner as a TECH spam lab; paused, it makes one from the bank
// and an idle plant is retired as the other pumps are. Hover plants elsewhere stay ordinary (D-038).
//
// Cost: one check per air constructor ask, gated by a 30 s order cooldown; at most 9 reservation tries and
// one movement-area search (Spam::ReachableNear, <= 64 cached lookups) per order.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../systems/combat/spam.as"
#include "../../systems/construction/layout.as"
#include "tech_factories.as"

namespace TechIslandHover {
    IUnitTask@ order = null;       // the hover plant order going
    int lastOrder = -100000;       // frame of the last order attempt
    int lastLog = -100000;

    void Log(const string &in s) { GenericHelpers::LogUtil("[TECH][IslandHover] " + s, 1); }

    string ScoutFor(const string &in side)
    {
        string n;
        if (!Global::RoleSettings::Tech::IslandHoverScout.get(side, n)) n = "";
        return n;
    }

    bool OrderAlive() { return order !is null && !order.IsDead(); }

    // An air constructor's island hover plant order; null when none is due.
    IUnitTask@ Work(CCircuitUnit@ u)
    {
        if (!Global::RoleSettings::Tech::IslandHoverLanes || u is null || u.circuitDef is null) return null;
        if (TechFactories::islandFrame < 0 || !UnitHelpers::IsAirConstructor(u.circuitDef)) return null;
        if (!Spam::active || aiEconomyMgr.isEnergyEmpty || aiEconomyMgr.metal.current < Global::Spam::MinMetalBank) return null;
        if (OrderAlive() || ai.frame - lastOrder < 30 * SECOND) return null;
        if (Spam::HoverLabsAlive() >= Global::RoleSettings::Tech::IslandHoverLabs) return null;
        const string side = Global::AISettings::Side;
        CCircuitDef@ plant = ai.GetCircuitDef(UnitHelpers::GetT1HoverPlantForSide(side));
        CCircuitDef@ scout = ai.GetCircuitDef(ScoutFor(side));
        if (plant is null || scout is null || !u.circuitDef.CanBuild(plant)) return null;
        lastOrder = ai.frame;
        const AIFloat3 spot = TechFactories::islandSpot;
        // its hovercraft must reach the front from there (over the water), or the plant is wasted
        if (Spam::ReachableNear(scout, spot, Layout::FrontTarget()).x < 0.0f) {
            if (ai.frame - lastLog >= 5 * MINUTE) {
                lastLog = ai.frame;
                Log("island spot (" + int(spot.x) + ", " + int(spot.z) + "): no " + scout.GetName() + " route to the front from there; no plant");
            }
            return null;
        }
        if (plant.maxThisUnit <= plant.count) plant.maxThisUnit = plant.count + 1;
        if (!plant.IsAvailable(ai.frame)) return null;
        const int facing = TechFactories::islandFacing;
        for (int k = -1; k < 8; ++k) {
            const float a = float(AiMax(0, k)) * 0.785398f;
            const float r = (k < 0) ? 0.0f : 128.0f;
            const AIFloat3 p(spot.x + cos(a) * r, spot.y, spot.z + sin(a) * r);
            if (LandRoute::GroundReach(Layout::HomeCentre(), p, 0.0f)) continue;   // stays on the island
            const int id = aiTerrainMgr.ReserveBuilding(plant, p, facing);
            if (id < 0) continue;
            const AIFloat3 at = aiTerrainMgr.GetReservationPos(id);
            Spam::AddHoverSite(at, scout.GetName());
            @order = TechFactories::OrderPinned(u, Task::BuildType::FACTORY, plant, id, "island hover plant " + plant.GetName());
            if (order is null) { aiTerrainMgr.ReleaseReservation(id); continue; }
            Log(u.circuitDef.GetName() + " " + u.id + " builds " + plant.GetName() + " at (" + int(at.x) + ", " + int(at.z)
                + ") on the island our land constructors cannot reach; it repeats " + scout.GetName() + " down a spam lane");
            return order;
        }
        if (ai.frame - lastLog >= 5 * MINUTE) {
            lastLog = ai.frame;
            Log("island spot (" + int(spot.x) + ", " + int(spot.z) + "): no ground there holds a " + plant.GetName());
        }
        return null;
    }
}
