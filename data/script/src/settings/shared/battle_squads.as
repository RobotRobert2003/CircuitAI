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
    // Owner 2026-12-18 (live Tartar, AI 15's artillery squad parked at a lane spike on the top edge): the
    // squad's place on its lane is searched from LaneTrackBack behind its last place to LaneTrackAhead
    // ahead (read every second), so it never jumps back across a lane that folds (0: it only moves on);
    // more than LaneTrackSlack farther from that stretch than from the lane's nearest point (withdrawn,
    // sent home, a new lead member), it takes the nearest point again. LaneTrackAhead 0 = off.
    float LaneTrackBack = 0.0f;
    float LaneTrackAhead = 1500.0f;
    float LaneTrackSlack = 400.0f;
    // Owner 2026-12-18: log a squad whose goal stayed put this long (lead member, lane place, order); 0 = off.
    int GoalHeldLogSeconds = 60;
    // Owner 2026-12-18: a squad's lane place is its native anchor's when that lies on the lane ahead of the
    // lead member's place (at most LaneAhead + LaneAnchorLead ahead of it, within LaneTrackSlack of the lane).
    bool LaneFromAnchor = true;
    float LaneAnchorLead = 300.0f;
    // Owner 2026-12-03: lane chaining. A squad whose leading member comes within ChainArriveRadius
    // of the end of the lane it attacks (its own lane, a lane it switched to, or a chained lane)
    // then attacks, one after another, the other ground lanes near it: nearest first (distance from
    // the squad to the lane's nearest point, at most ChainMaxDistance), walking each toward its
    // enemy-side end. Lanes: this AI's D-127 LAND/BOT lanes and the field's LAND/BOT corridors.
    // A lane is skipped when every live non-flying member cannot reach both its entry and its end
    // by its own movetype (CanReachAt, ChainReachRange), or when its end lies within ChainSameEnd
    // of an end the squad already reached. With no lane left the squad holds at its last end, looks
    // again every ChainRetrySeconds, and after ChainRevisitSeconds there forgets the ends it took.
    bool Chain = true;
    float ChainArriveRadius = 500.0f;
    float ChainMaxDistance = 3000.0f;
    float ChainSameEnd = 600.0f;
    float ChainReachRange = 200.0f;
    float ChainCorridorMinWidth = 64.0f;
    int ChainRetrySeconds = 15;
    int ChainRevisitSeconds = 180;
    // Owner 2026-12-16 circuitous routes (Rock Jungle AI 13: an Artillery Screen of 9 Blitz and 13 more took
    // the allied lane nearest it in a straight line, across a lake, and stood on its own shore for 9 minutes):
    // a lane, lane entry or chained lane the squad reaches only by a land route (its least capable ground move
    // type on the lane grid) over LaneMaxDetour x the straight line, the line floored at LaneDetourMinDistance,
    // is not assisted. TrackNearestLane takes the lane nearest by land among the others, else our own lane, else
    // none (the objective fallback); the lane switch and the chain skip such lanes; a squad whose place on its
    // lane is across water joins the lane where it reaches it by land; press-on picks the enemy start nearest by
    // land. 0 = off. The native squads skip circuitous aims too (behaviour.json max_detour).
    float LaneMaxDetour = 1.5f;
    float LaneDetourMinDistance = 800.0f;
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
