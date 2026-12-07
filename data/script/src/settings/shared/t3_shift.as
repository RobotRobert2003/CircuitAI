// T3 shift (owner 2026-12-06; systems/production/t3_shift.as).
// Owner: "When an AI has a well stocked brush guard group and/or defense reserve battlegroup, have the AI change its
// production away from the standard t2 production for that battlegroup and switch to t3 production. The t2
// production should be swapped to only low cost units from this list: gladiators, jaguars, salamanders, as well as
// all the utility that battlegroups ask for. The gantry should be sited and placed at this point when above 100 metal."
namespace Global { namespace T3Shift {
    bool Enabled = true;
    // Well stocked, Brush Guard: one of its operations this AI answers has mustered and launched (all responders
    // together held 75% of the push's count and metal) and this AI still has at least this many living members in it.
    int BrushMinMembers = 6;
    // Well stocked, lane reserve: its metal is at least this share of its cap (Global::LaneReserve::CapShare of our
    // mobile army metal) and it has at least this many members. Headless Forge 12-06: reserves reached their cap
    // with 3-9 members (T2 hulls are costly) and only 1 of 12 ever held 10, so the floor is 5.
    float ReserveCapFill = 0.9f;
    int ReserveMinMembers = 5;
    // The shift stays on this long after neither group is well stocked (no flapping when a pass costs a few hulls).
    int ReleaseSeconds = 60;
    // While shifted, the T2 vehicle plants build only these (Jaguar armlatnk, Salamander corsala, Gladiator
    // legaskirmtank; checked against language/en/units.json 2026-12-06), after every utility / constructor ask
    // that runs ahead of them (battlegroup radar, jammer, flak, escorts, commander support, constructors).
    array<string> CheapT2 = {"armlatnk", "corsala", "legaskirmtank"};
    // While shifted, the FRONT gantry order waits only for this metal income (10 s min) instead of
    // Front::MetalIncomeForGantry (125); the energy gate (Front::EnergyIncomeForGantry) and the bank waiver still apply.
    float GantryMetalIncome = 100.0f;
    float LogSeconds = 30.0f;
} }
