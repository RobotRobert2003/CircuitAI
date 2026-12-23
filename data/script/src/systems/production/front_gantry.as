// FRONT T3 gantry production (owner, 2026-11-01).
#include "../../define.as"
#include "../../unit.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../world/strategic_sites.as"
#include "heavy_wave.as"

/******************************************************************************

FRONT GANTRY

FRONT had no gantry policy: its gantries fell through to the native picker
(DefaultMakeTask), which returned only waits on Carrot Mountains 2026-11-01,
so four finished FRONT gantries with 14k-39k metal banked never built a unit.
Without a first product the GantryFallback repeat had nothing to repeat and
the lane waypoints had no unit to send.

FRONT now builds TECH's late heavies, one unit per ask: HeavyPair<Side>
(Armada Titan, Thor, Titan, Vanguard), rotating per gantry; on a moated start
HeavyMoated<Side> (Armada: Titans). An empty pair falls back to the side's
signature unit. Each candidate still passes the gantry's CanBuild and the
unit cap in Factory::EnqueueGantryBatchFrom. With no candidate buildable the
native picker runs as before.

T3 rush opening (owner, 2026-11-18): before that, the first
Front::GantryRushUnits units (10) of all FRONT gantries together come from
TECH's T3Rush<Side> list (Armada Razorback/Vanguard, Cortex Shiva/Catapult,
Legion Daedalus/Myrmidon), taking turns. A gantry that can build neither of
them right now (a water gantry, a map cap) falls through to the heavies
without using up the opening. Log tag [FRONT][Gantry] ... rush k/n.

Battle group rolls (owner, 2026-12-19): HeavyWave runs before the rush. A
FRONT earns its first roll with its 4th gantry unit out
(HeavyWave::FirstRollUnitFront), then every 3; a hit's group is built back to
back, then the rush resumes where it was.

******************************************************************************/
namespace FrontGantry {
    dictionary lastPos;      // gantry id -> list position its last order built (a unit may repeat, owner 2026-11-07)
    array<string> order;     // reused candidate order
    int orderStart = 0;      // list position of Order()'s first entry
    bool orderRotated = false;
    int rushOrdered = 0;     // T3 rush units ordered so far, every gantry together
    int rushNext = 0;        // the rush list's unit in turn
    array<string> rushOrder; // reused rush candidate order

    array<string>@ RushList(const string &in side)
    {
        if (side == "cortex") return Global::RoleSettings::Tech::T3RushCortex;
        if (side == "legion") return Global::RoleSettings::Tech::T3RushLegion;
        return Global::RoleSettings::Tech::T3RushArmada;
    }

    // The opening's next unit (the one in turn first, the others as fallback); null once done or none buildable
    IUnitTask@ Rush(CCircuitUnit@ g, const string &in side)
    {
        const int total = Global::RoleSettings::Front::GantryRushUnits;
        if (total <= 0 || rushOrdered >= total) return null;
        array<string>@ list = RushList(side);
        if (list.length() == 0) return null;
        rushOrder.resize(0);
        const uint start = uint(rushNext) % list.length();
        for (uint i = 0; i < list.length(); ++i)
            rushOrder.insertLast(list[(start + i) % list.length()]);
        IUnitTask@ task = Factory::EnqueueGantryBatchFrom(g, rushOrder, 1, Task::Priority::HIGH);
        if (task is null || Factory::lastGantryBatchIndex < 0) return null;
        rushNext = int((start + uint(Factory::lastGantryBatchIndex) + 1) % list.length());
        ++rushOrdered;
        GenericHelpers::LogUtil("[FRONT][Gantry] gantry=" + g.circuitDef.GetName() + " " + g.id
            + " unit=" + Factory::lastGantryBatchUnit + " rush " + rushOrdered + "/" + total
            + (rushOrdered >= total ? " (opening done: heavies next)" : ""), 1);
        return task;
    }

    array<string>@ List(const string &in side, bool moated)
    {
        if (side == "cortex")
            return (moated && Global::RoleSettings::Tech::HeavyMoatedCortex.length() > 0)
                ? Global::RoleSettings::Tech::HeavyMoatedCortex : Global::RoleSettings::Tech::HeavyPairCortex;
        if (side == "legion")
            return (moated && Global::RoleSettings::Tech::HeavyMoatedLegion.length() > 0)
                ? Global::RoleSettings::Tech::HeavyMoatedLegion : Global::RoleSettings::Tech::HeavyPairLegion;
        return (moated && Global::RoleSettings::Tech::HeavyMoatedArmada.length() > 0)
            ? Global::RoleSettings::Tech::HeavyMoatedArmada : Global::RoleSettings::Tech::HeavyPairArmada;
    }

    // The gantry's candidates, starting with the unit after the one it built last
    array<string>@ Order(CCircuitUnit@ g, const string &in side)
    {
        const bool moated = StrategicSites::Moated();
        array<string>@ list = List(side, moated);
        order.resize(0);
        orderStart = 0; orderRotated = false;
        if (list.length() == 0) {
            const string signature = UnitHelpers::GetGantrySignatureUnitForSide(side);
            if (signature.length() > 0) order.insertLast(signature);
            return @order;
        }
        int at = -1;
        if (moated || !lastPos.get("" + g.id, at) || at < 0 || uint(at) >= list.length()) at = -1;   // a moated list never rotates
        orderRotated = !moated;
        orderStart = int(uint(at + 1) % list.length());
        for (uint i = 0; i < list.length(); ++i)
            order.insertLast(list[(uint(orderStart) + i) % list.length()]);
        return @order;
    }

    IUnitTask@ Produce(CCircuitUnit@ g, const string &in side)
    {
        if (!Global::RoleSettings::Front::GantryHeavies || g is null || g.circuitDef is null) return null;
        if (!UnitHelpers::IsGantryLab(g.circuitDef.GetName()) || g.GetBuildProgress() < 1.0f) return null;
        IUnitTask@ pending = aiFactoryMgr.GetPendingFactoryTask(g);
        if (pending !is null) return pending;
        // owner 2026-11-16: a heavy wave roll's units back to back, outside the rotation. Owner 2026-12-19: FRONT's
        // first roll comes with its 4th gantry unit (Global::HeavyWave::FirstRollUnitFront), so a hit's group goes
        // ahead of the rest of the rush; with no roll waiting and no wave to build here this returns null. O(1).
        IUnitTask@ wave = HeavyWave::Produce(g, side);
        if (wave !is null) return wave;
        // owner 2026-11-18: the first GantryRushUnits units are TECH's T3 rush list
        IUnitTask@ rush = Rush(g, side);
        if (rush !is null) return rush;
        IUnitTask@ task = Factory::EnqueueGantryBatchFrom(g, Order(g, side), 1, Task::Priority::HIGH);
        if (task is null) return null;
        if (orderRotated && Factory::lastGantryBatchIndex >= 0)
            lastPos.set("" + g.id, int(uint(orderStart + Factory::lastGantryBatchIndex) % order.length()));
        GenericHelpers::LogUtil("[FRONT][Gantry] gantry=" + g.circuitDef.GetName() + " " + g.id
            + " unit=" + Factory::lastGantryBatchUnit + (StrategicSites::Moated() ? " (moated)" : ""), 1);
        return task;
    }
}  // namespace FrontGantry
