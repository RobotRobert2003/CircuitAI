// Battle squad lanes (owner 2026-11-25). Policy: systems/combat/battle_squads.as.
// Every squad attacks down its own AI's lane (Military::AiGroundObjective). Every
// LaneCheckSeconds it sums, along the rest of the D-127 ground lane it stands on and
// within LaneWidth of it, the enemy's armed metal (seen army x1, seen and ghost land
// porc x LaneStaticWeight) against its own value plus our other squads on that lane.
// Below LaneSwitchBelow it moves to the other lane whose ratio is best, preferring
// one where our squads already fight, if that ratio is at least LaneSwitchGain times
// better and reaches LaneSwitchMin; it attacks down that lane for at least
// LaneHoldSeconds, then returns to its own lane once that lane's ratio reaches LaneSwitchBack.
namespace Global {
namespace BattleSquads {
    bool LaneSwitch = true;
    int LaneCheckSeconds = 10;
    float LaneWidth = 900.0f;
    float LaneStaticWeight = 1.5f;
    float LaneSwitchBelow = 0.5f;
    float LaneSwitchGain = 1.5f;
    float LaneSwitchMin = 0.6f;
    float LaneFriendBonus = 1.25f;
    int LaneHoldSeconds = 120;
    float LaneSwitchBack = 1.0f;
    // Owner 2026-11-30: squads walk the FRONT lanes (coverage corridors): the goal is LaneAhead
    // elmos down the lane past the squad's place; the lane rule samples the rest of a lane every
    // LaneSampleStep elmos.
    float LaneAhead = 700.0f;
    float LaneSampleStep = 400.0f;
    // Owner 2026-11-29: squad utility (systems/production/squad_utility.as). Every T3 squad gets
    // UtilityEach radar, UtilityEach jammer and UtilityEach flak from a T2 ground lab (bot lab: bot
    // ones, vehicle plant: vehicle ones; ours first, else an allied BARb's, asked by message and
    // given unit by unit). The squad waits for them up to UtilityWaitSeconds from its start; later
    // ones still join it. UtilityOfferSeconds: how long the requester collects offers;
    // UtilityDeliverSeconds: an order (either side) is dropped this long after it began;
    // UtilityMaxOwed: open orders a donor takes from one ally at a time.
    int UtilityEach = 2;
    int UtilityWaitSeconds = 300;
    int UtilityOfferSeconds = 3;
    int UtilityDeliverSeconds = 900;
    int UtilityMaxOwed = 2;
}
}
