// Owner 2026-12-18 (Starwatcher: human gunships wiped the south lane's T2 artillery squad, which
// carried one Shredder): T2 and T3 battle squads carry more flak, up to MaxFlak in all, as enemy
// air has recently attacked the lane they push down. Policy: systems/combat/lane_air.as.
//
// Air memory. Every CheckSeconds the armed enemy air the ally team sees (aiBattle air contacts:
// gunships, bombers and fighters; scouts are unarmed and do not count) is summed in metal along
// each allied FRONT lane (within LaneWidth of the lane line) and round each tracked battle squad
// (within SquadRadius of its place). A lane or squad holds the larger of the air seen now and its
// last peak fading linearly to zero over MemorySeconds, so a strike that has just flown off still
// counts and a quiet lane forgets it in a few minutes.
//
// Flak wanted. ceil(held metal / MetalPerFlak), at most MaxFlak; nothing below MinMetal. A squad's
// own composition (1 or 2 flak) stays its floor: the wanted count only adds flak above it.
//   Composition: when a T2 squad (FrontArtySquad vehicle and bot squads, FrontWaveEscort tank
//     waves) or a T3 squad (SquadUtility: HeavyWave, the TECH t3rush squad) is queued, its flak
//     is raised to the wanted count of the lane it will push (our own FRONT lane, else the one
//     nearest its rally).
//   Top-up: every TopUpSeconds each launched T2/T3 battle squad compares its living flak plus the
//     flak still owed to it with the wanted count of its lane (or of the air round it, if more);
//     a squad short by any orders the difference (one open top-up per squad, at least
//     TopUpGapSeconds after its last one) from our finished T2 ground lab of its type, else from
//     an allied BARb's lab (SquadUtility's request protocol). Top-ups arriving after the squad is
//     gone stay with ordinary military policy.
namespace Global {
namespace LaneFlak {
    bool Enabled = true;
    int MaxFlak = 5;
    float MetalPerFlak = 1000.0f;
    float MinMetal = 400.0f;
    int CheckSeconds = 5;
    float MemorySeconds = 240.0f;
    float LaneWidth = 1200.0f;
    float SquadRadius = 1600.0f;
    bool TopUp = true;
    int TopUpSeconds = 10;
    int TopUpGapSeconds = 45;
}
}
