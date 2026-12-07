// Gantry front clear (owner, 2026-11-27; roles/tech/tech_gantry_front.as): the
// ground TECH's gantry plan reserves in front of a gantry (TechFactories::PlanAhead's
// exit zone) is cleared of our own and allied SMRTBARbs' structures from the moment
// the gantry's cluster is activated, so its T3s never have to wait for T3Unstick.
namespace Global { namespace GantryFrontClear {
    bool Enabled = false;                 // on in experimental_balanced
    // The rectangle: the exit zone of TechFactories::PlanAhead (Gap past the
    // footprint's front edge, Length deep, Margin wider than the footprint each side)
    float Gap = 16.0f;
    float Length = 320.0f;
    float Margin = 32.0f;
    float FirstRoundsSeconds = 30.0f;     // between the first FastRounds rounds of a gantry
    int FastRounds = 6;                   // ... then one round every SlowRoundSeconds while the gantry stands
    float SlowRoundSeconds = 120.0f;
    float ReclaimSeconds = 90.0f;         // a reclaim order gives up after this
    float PullSeconds = 10.0f;            // construction turrets in reach are pulled onto the blockers this often
} }
