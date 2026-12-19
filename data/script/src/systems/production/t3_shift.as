// T3 shift (owner 2026-12-06). Settings: settings/shared/t3_shift.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../settings/shared/t3_shift.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"

/******************************************************************************

T3 SHIFT

Owner 2026-12-06: once a FRONT's Brush Guard and/or lane reserve is well
stocked, its T2 production stops feeding that battlegroup the standard T2
units and the AI moves on to T3:

  well stocked  Brush Guard: an operation this AI answers has launched (its
                responders mustered 75% of the push's count and metal) and
                this AI still has BrushMinMembers living members in it.
                Lane reserve: at ReserveCapFill of its 30%-of-army cap with
                ReserveMinMembers (5) members. Either one turns the shift on; it
                turns off ReleaseSeconds after neither holds.
  T2 plants     every T2 vehicle plant of ours builds only its faction's
                CheapT2 unit (Jaguar / Salamander / Gladiator). Utility,
                constructors and escorts asked by battlegroups run before this
                in Factory::AiMakeTask and DefensiveGroups::FactoryTask, so
                they are still built. T2 bot labs have no unit on the list and
                are left alone (their heavy / artillery squad rolls go on).
  T2 artillery  owner 2026-12-07: once a finished T3 gantry of ours stands,
                a shifted T2 vehicle plant also rolls ArtySquadChance every
                Front::VehicleT2TankMassIntervalSeconds for one faction T2
                artillery battle group (FrontArtySquad::Begin, the same squad
                and utility as the plant's normal roll). A gathering squad's
                own recruits come before the cheap units.
  gantry        Front_TryLadderGantry waits for GantryMetalIncome (100) metal
                income instead of Front::MetalIncomeForGantry (125). The gantry
                then builds its normal T3 production.

Cost: Tick once a second is O(operations x members) + O(1); the factory hook is O(1)
plus the constructor checks it runs first, plus O(factories) for the gantry check
while the artillery roll is due (Factory::factoryList, no allocation).

******************************************************************************/
namespace T3Shift {
    bool on = false;
    int lastStocked = -100000, nextLog = 0;
    string why = "";

    void Log(const string &in s) { GenericHelpers::LogUtil("[T3Shift] " + s, 1); }

    bool On() { return Global::T3Shift::Enabled && on; }

    void Tick()
    {
        if (!Global::T3Shift::Enabled || Global::AISettings::Role != AiRole::FRONT) return;
        const string brush = DefensiveGroups::BrushStocked(Global::T3Shift::BrushMinMembers);
        const string reserve = LaneReserve::Stocked(Global::T3Shift::ReserveCapFill, Global::T3Shift::ReserveMinMembers);
        const bool stocked = brush != "" || reserve != "";
        if (stocked) {
            lastStocked = ai.frame;
            why = (brush != "" ? "brush " + brush : "") + (brush != "" && reserve != "" ? ", " : "") + (reserve != "" ? "reserve " + reserve : "");
            if (!on) { on = true; Log("on: " + why + "; T2 vehicle plants build only Jaguar/Salamander/Gladiator + utility, gantry at +" + int(Global::T3Shift::GantryMetalIncome) + " metal"); }
        } else if (on && ai.frame - lastStocked >= Global::T3Shift::ReleaseSeconds * SECOND) {
            on = false;
            Log("off: no battlegroup well stocked for " + Global::T3Shift::ReleaseSeconds + " s");
        }
        if (on && ai.frame >= nextLog) {
            nextLog = ai.frame + int(Global::T3Shift::LogSeconds * SECOND);
            Log("status: " + (stocked ? why : "releasing (" + ((ai.frame - lastStocked) / SECOND) + " s)"));
        }
    }

    // Factory::AiMakeTask, after utility / constructor / escort providers and before the role's own production.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ f)
    {
        if (!On() || f is null || f.circuitDef is null || Global::AISettings::Role != AiRole::FRONT) return null;
        if (!UnitHelpers::IsT2VehicleLab(f.circuitDef.GetName())) return null;
        CCircuitDef@ d = Cheap(f);
        if (d is null) return null;
        // Constructors stay ahead (the gantry needs T2 constructors): queued native orders, FRONT's own minima,
        // then native build-power replenishment, as DefensiveGroups::ConstructorTask does.
        IUnitTask@ t = aiFactoryMgr.MakeConstructorTask(f, true);
        if (t !is null) return t;
        @t = RoleFront::Front_ConstructionTask(f);
        if (t !is null) return t;
        @t = aiFactoryMgr.MakeConstructorTask(f);
        if (t !is null) return t;
        // owner 2026-12-07: once the gantry stands, T2 artillery battle groups as well as the cheap units
        @t = ArtyRoll(f);
        if (t !is null) return t;
        return aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::NORMAL, d, f.GetPos(ai.frame), 64.0f));
    }

    // A finished T3 gantry of ours (land or water). O(factories), no allocation.
    bool GantryStands()
    {
        for (uint i = 0; i < Factory::factoryList.length(); ++i) {
            CCircuitUnit@ g = Factory::factoryList[i];
            if (g is null || g.circuitDef is null || g.GetBuildProgress() < 1.0f) continue;
            if (UnitHelpers::IsGantryLab(g.circuitDef.GetName())) return true;
        }
        return false;
    }

    // Owner 2026-12-07: "allow t2 factories to produce t2 artillery battlegroups throughout the game in
    // addition to light t2 units (gladiators etc) after the t3 gantry stands". A shifted T2 vehicle plant
    // rolls ArtySquadChance every Front::VehicleT2TankMassIntervalSeconds (one timer per AI, as the plant's
    // normal roll) once a gantry of ours stands; a hit is FrontArtySquad::Begin: the faction's T2 artillery
    // squad with its radar, jammer and flak, held at the rally, then a native battle squad down its lane.
    // While a squad gathers at this plant its queued recruits come first. Null = build the cheap unit.
    int nextArtyRoll = -1;
    IUnitTask@ ArtyRoll(CCircuitUnit@ f)
    {
        if (f is null || f.circuitDef is null || f.GetBuildProgress() < 1.0f) return null;
        if (Global::T3Shift::ArtySquadChance <= 0.0f || !FrontArtySquad::Enabled()) return null;
        if (FrontArtySquad::Gathering(f.id)) return aiFactoryMgr.GetPendingFactoryTask(f);
        if (nextArtyRoll >= 0 && ai.frame < nextArtyRoll) return null;
        if (DefensiveGroups::ArtyHalted()) return null;   // owner 2026-12-18: a due roll waits for the halt to end
        if (!GantryStands()) return null;
        const int interval = AiMax(1, Global::RoleSettings::Front::VehicleT2TankMassIntervalSeconds) * SECOND;
        if (nextArtyRoll < 0) {
            nextArtyRoll = ai.frame + interval;
            Log("gantry stands: T2 artillery battle group rolls (" + int(Global::T3Shift::ArtySquadChance * 100.0f)
                + "%) from T2 vehicle plants, first at " + (nextArtyRoll / SECOND) + " s");
            return null;
        }
        nextArtyRoll = ai.frame + interval;
        const float chance = AiMin(1.0f, Global::T3Shift::ArtySquadChance);
        if (chance < 1.0f) {
            const array<float> hit = {1.0f - chance, chance};
            if (AiDice(hit) != 1) {   // AiDice's rare -1 counts as a miss (KI-628)
                Log("T2 artillery roll missed at plant " + f.id + "; next at " + (nextArtyRoll / SECOND) + " s");
                return null;
            }
        }
        IUnitTask@ squad = FrontArtySquad::Begin(f, UnitHelpers::GetSideForUnitName(f.circuitDef.GetName()),
            Global::RoleSettings::Front::VehicleT2TankMassGatherSeconds);
        Log("T2 artillery roll hit at plant " + f.circuitDef.GetName() + " " + f.id
            + (squad is null ? ": no squad possible (no T2 bot lab for its bots?), cheap units instead" : ": artillery battle group queued")
            + "; next at " + (nextArtyRoll / SECOND) + " s");
        return squad;
    }

    // The factory's CheapT2 unit, or null.
    CCircuitDef@ Cheap(CCircuitUnit@ f)
    {
        if (f is null || f.circuitDef is null) return null;
        for (uint i = 0; i < Global::T3Shift::CheapT2.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(Global::T3Shift::CheapT2[i]);
            if (d !is null && f.circuitDef.CanBuild(d) && d.IsAvailable(ai.frame)) return d;
        }
        return null;
    }

    float GantryMetalIncome(float normal)
    {
        return On() ? AiMin(normal, Global::T3Shift::GantryMetalIncome) : normal;
    }

    void Load() { on = false; lastStocked = -100000; nextLog = 0; why = ""; nextArtyRoll = -1; }
}
