// Heavy T3 wave hold (owner, 2026-11-16). Policy: systems/production/heavy_wave.as.
// TECH and FRONT gantries. Owner 2026-12-07: no timer. After the first InitialUnits units out of our
// gantries (the rush opening and its battle squad, kept as is), every UnitsPerRoll more gantry units
// (wave members do not count) earn one RollChance roll on the next gantry ask. A hit builds an
// artillery or a heavy battle group (KindArtilleryWeight : KindHeavyWeight) of the side's T3 units
// back to back, skipping the gantry's rotation, holds it at a rally off the gantry with its radar,
// jammer and flak from a T2 lab (systems/production/squad_utility.as), then sends it down its lane as
// one battle squad. Late (heavy groups become 6-10): once the game is LateMinutes<Role> old AND our 10 s
// minimum metal income (Economy::GetMinMetalIncomeLast10s, i.e. the income stayed at or above it for
// 10 s in a row) reaches LateIncome<Role>.
namespace Global {
namespace HeavyWave {
    bool Enabled = true;
    // owner 2026-12-07: "after the initial 10 units ... every 3 units produced has a 50% chance to call for a
    // battlegroup of either artillery or heavy". Replaces FirstHeavies (3 heavies armed the rolls) and the
    // 300 s RollIntervalSeconds timer.
    int InitialUnits = 10;
    // owner 2026-12-19: "Let's have 4 units from FRONT and then the first roll of battlegroup". A FRONT earns its
    // first roll when its FirstRollUnitFront-th gantry unit is out (then every UnitsPerRoll: 7, 10, ...) instead of
    // after InitialUnits; a hit's group is built before the rest of the 10-unit rush (FrontGantry::Produce).
    // 0 = FRONT uses InitialUnits like TECH.
    int FirstRollUnitFront = 4;
    int UnitsPerRoll = 3;
    float RollChance = 0.5f;
    int MaxPendingRolls = 1;   // rolls earned while a wave builds or holds wait for it; more are dropped
    // owner 2026-12-07: "randomly 3-5 heavy units within a heavy battlegroup ... and at later times this changes
    // to a 6-10 roll" (SuperMin..SuperMax below, SuperShareLate 1). Replaces WaveSize 3 / LateWaveSize 5.
    int WaveMin = 3;
    int WaveMax = 5;
    // owner 2026-12-07: Cortex only, each earned roll first rolls this for one Behemoth (corjugg, checked in
    // language/en/units.json) built as its own battle squad (template t3_superheavy) instead of the artillery or
    // heavy group; a miss goes on to the group roll. The owner gave no chance: 50% like the group roll.
    float BehemothChance = 0.5f;
    string BehemothName = "corjugg";
    int BehemothGatherSeconds = 900;   // the hold's deadline (one Behemoth takes far longer than 240 s)
    int LateMinutesTech = 45;
    float LateIncomeTech = 600.0f;
    int LateMinutesFront = 40;
    float LateIncomeFront = 250.0f;
    // the hold's deadline from the hit: per wave unit (a wave launches with what it has then)
    int GatherSecondsPerUnit = 240;
    // the held units wait this far from the gantry towards the nearest enemy start (off its exit)
    float RallyOffset = 300.0f;
    // Owner 2026-11-24: the wave is a native battle squad (behaviour.json "squad_formations" t3_heavy):
    // held at the rally until the last unit is out or the deadline, then down the lane with the battle
    // group's orders, merges and break-up. False (or no template) keeps the native gather + ATTACK squad.
    bool BattleSquad = true;
    // Owner 2026-11-29: every faction has at least two T3 squads, heavy and artillery, and a
    // superheavy one: "By super heavy I mean an 6-10 heavy t3 wave, not a particular unit."
    // Owner 2026-12-07: a hit is artillery or heavy, by these weights (0 = never), among the kinds the
    // gantry can build; a heavy pick once late is the superheavy wave on SuperShareLate:
    //   heavy       WaveMin..WaveMax (random) Titan / Juggernaut / Sol Invictus         template t3_heavy
    //   artillery   ArtilleryFront (late ..Late) of that heavy as the frontliner, then
    //               ArtilleryGuns (late ..Late) Vanguard / Catapult / Astraeus          template t3_artillery
    //   superheavy  SuperMin..SuperMax (random) heavies, Armada alternating Titan and
    //               Thor (Titans only on a moated start); only once the wave is late
    //               when SuperOnlyLate (6-10 T3s is 80k-290k metal)                       template t3_superheavy
    // Each kind's squad also gets radar, jammer and flak (Global::BattleSquads::Utility*).
    float KindHeavyWeight = 1.0f;
    float KindArtilleryWeight = 1.0f;
    float SuperShareLate = 1.0f;   // owner 2026-12-07: every late heavy group is 6-10 (was KindSuperWeight 1 of 3)
    int ArtilleryFront = 1;
    int ArtilleryFrontLate = 2;
    int ArtilleryGuns = 2;
    int ArtilleryGunsLate = 3;
    int SuperMin = 6;
    int SuperMax = 10;
    bool SuperOnlyLate = true;
}
}
