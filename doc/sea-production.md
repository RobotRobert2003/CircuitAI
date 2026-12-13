# SEA production after the 2026-12-13 refactor

Owner request, 2026-12-13: after the first advanced construction subs, the
SEA surface fleet is 3 cruisers for every missile ship, moving together as
before. Once cruisers plus missile ships reach 15, the yard builds
2 battleships for every 2 cruisers and 1 missile ship. Every minimum that
worked as a cruiser maximum is gone. Anti-sub submarine production (fast
and long range) keeps its steps.

This page has four parts: the new T2 yard order, how anti-sub submarines
are produced for all three factions, every piece of SEA production that was
taken out (with what it did), and what is still open.

Unit names were checked against BAR's `language/en/units.json` on
2026-12-13.

| Job | Armada | Cortex | Legion |
| --- | --- | --- | --- |
| Cruiser | `armcrus` Paladin | `corcrus` Buccaneer | `leganavycruiser` Thalassa |
| Missile ship | `armmship` Longbow | `cormship` Messenger | `leganavymissileship` Ultor |
| Battleship | `armbats` Dreadnought | `corbats` Despot | `leganavybattleship` Scylla |
| Fast assault sub | `armsubk` Barracuda | `corshark` Predator | `leganavybattlesub` Architeuthis |
| Long-range battle sub | `armserp` Serpent | `corssub` Kraken | `leganavyheavysub` Sphyrna |
| T1 sub | `armsub` Eel | `corsub` Orca | `legnavysub` Ketea |
| T1 anti-sub surface | `armroy` Corsair | `corroy` Oppressor | `legnavyfrigate` Argonaut |
| Advanced con sub | `armacsub` | `coracsub` | `leganavyconsub` |
| Flagship | `armepoch` Epoch | `corblackhy` Black Hydra | `leganavyflagship` Neptune |
| Anti-swarm ship | `armlship` Maelstrom | `corfship` Brimstone | `leganavyantiswarm` Leocampus |

All three surface hulls are on each faction's T2 yard (`armasy`, `corasy`,
`legadvshipyard` build options).

## 1. The T2 yard, in order

The live profile (`experimental_balanced`) runs SEA with `RR04Combat = true`,
so every T2 yard ask goes through `SeaFactories::Produce` (layout active) or
`RoleSea::Sea_FactoryAiMakeTask` (layout off). Both reach the same steps:

1. **Urgent counters** (`SeaCombat::Select(yard, urgentOnly=true)`), once the
   yard's tier has a constructor. Unchanged. Section 2 describes the
   submarine part.
2. **Advanced constructors** (`SeaFactories::Workforce`): at least
   `T2ConstructionShips` (3 in the live profile) advanced con subs, more
   while the economy has growth work. Unchanged. These are the "initial
   advanced construction subs" that upgrade mexes; the fleet starts after
   them.
3. **AA escort** (`RR04Advanced`): AA ships up to
   `AAProductionTarget(RR04MinimumAA 3, frigates, destroyers, 3 per ship,
   RR04MaximumAA 5)`. Unchanged.
4. **First fleet packet** (new, `FleetOpeningShips = 4`): while cruisers plus
   missile ships are under 4, the fleet plan builds (3 cruisers, then 1
   missile ship). This sits where the old three-cruiser minimum sat, ahead
   of the anti-nuke ship, so the first packet is not delayed. It is not a
   cap: the plan keeps building at step 9.
5. **Anti-nuke ship**: one per finished T2 yard. Unchanged.
6. **Jammer ship, radar ship**: one each while the sea is not won.
   Unchanged (moved ahead of the submarine steps, as before).
7. **Submarine steps**, gates and targets unchanged (section 2):
   Excalibur/Onager to 2 (Experimental Extra Units only), fast assault subs
   to `RR04AssaultSubs` (5), the random nuke sub (Extra Units only).
8. **Long-range sub share** (`SeaFleetPlan::LongRangeSubShare`): keeps the
   share the T2 balanced composition gave long-range subs (section 2.4).
9. **Fleet plan** (`SeaFleetPlan::Produce`), never runs out:
   - **Phase one**, cruisers + missile ships under
     `FleetBattleshipPhaseShips` (15): the next hull is the one whose next
     unit leaves it least over its share of the standing inventory,
     cruisers 3 : missile ships 1 (`FleetCruisersPerMissileShip`). Order from
     empty: C C C M C C C M ... A lost cruiser is replaced before the next
     missile ship.
   - **Phase two**, 15 or more: battleships 2 : cruisers 2 : missile ships 1
     (`FleetPhaseTwoBattleships`, `FleetPhaseTwoCruisers`,
     `FleetPhaseTwoMissileShips`) over the hulls queued since the phase
     began (per-AI counters `sea.fleet.phase2.<hull>`). Order:
     B C B C M B C B C M ...
   - Counts are built + building + queued (`def.count` plus pending
     recruits). The phase follows the inventory: if losses drop cruisers +
     missile ships below 15, the yard goes back to 3:1 until the screen is
     rebuilt, then battleships resume where the counters left off.
   - A hull the yard cannot take now (not buildable, or a battleship while
     another heavy hull is queued or being built) is skipped for that ask;
     its share is caught up on later asks.
   - Battleships in phase two skip the old conventional-fleet gates
     (`RR04SuperFleetUnits` 20, `RR04FirstCapitalFleetUnits` 12). The rule
     "one heavy hull queued or building at a time" in `RR04HeavyAllowed`
     still applies; with one T2 yard it changes nothing.
10. **Fallback** (`RR04AdvancedFallback`): fast assault sub, cruiser, AA ship.
    Unchanged. Reached only if the plan could build none of its three hulls.

Packets: a T2 packet used to wait for 3 cruisers **and** 1 battleship
(`PacketCapitalCoreReady`). With no battleships before 15 hulls that would
have held every packet at the gather point, so a missile ship now completes
the core too: 3 cruisers and (1 battleship or 1 missile ship)
(`T2PacketRequiredMissileShips = 1`, `SeaMath::FleetPacketCoreReady`).
Packet gathering, release and joining the main fleet are unchanged.

Every fleet-plan recruit logs `[SEA][FleetPlan] recruit=<name> phase=<1|2>
cruisers=<n> missiles=<n> battleships=<n>`.

## 2. Anti-sub submarine production (unchanged steps)

### 2.1 Urgent submarine response (fast subs)

`SeaCombat::Select(yard, urgentOnly=true)`, first thing on every yard ask
once that tier has one constructor, before the workforce and everything
else. At a **T2 yard** with `AssaultSubResponse` (true in the live profile):

- Count enemy submarine contacts the AI sees right now on the yard's water
  body (sea-force flag 2, not allied, not dead).
- Target = `AssaultSubResponseTarget`: at least `AssaultSubResponseMinimum`,
  else `ceil(enemy subs x AssaultSubResponseRatio)`. Live values: minimum
  10, ratio 2.0. So one seen enemy sub asks for 10 fast subs; 6 ask for 12.
- Own fast subs on that water body plus queued ones under the target: build
  the faction's fast assault sub (Barracuda, Predator, Architeuthis).
- Logged as `[SEA][SubResponse] enemy=<n> target=<n> have=<n> recruit=<name>`.

### 2.2 Urgent submarine deficit (fast or long range, or cruiser)

Same function, after 2.1, at either tier:

- `underwater` = enemy submarine metal seen near the harbour, remembered
  for `SubThreatMemorySeconds` (D-347) because subs vanish between sonar
  pings; an unidentified sonar contact counts `UnknownSubContactMetal` (500).
- Need = `underwater x SubCounterRatio (1.2)` minus own anti-sub cover on
  the yard's water body. Cover is hull metal x underwater weight:
  T1 sub 1, Corsair/Oppressor 0.5 (`HybridSubCoverWeight`), Argonaut 1,
  cruiser 1, fast sub 1, long-range sub 1.25.
- If the sub need beats the air need, the yard builds the hull with the
  best `CounterScore` (need covered per cost and build time) among hulls
  with an underwater weapon it can build: at T2 that is the cruiser, the
  fast sub or the long-range sub. Logged as `[SEA][Response] layer=1`.

### 2.3 Standing fast-sub screen

`RR04Advanced`, step 7 above: while fewer than `RR04SeaWonAssaultSubs` (60)
fast subs (plus Excalibur/Onager) exist, keep `RR04AssaultSubs` (5) fast
subs built or queued. With Experimental Extra Units on (Armada, Cortex),
Excalibur/Onager to 2 come first, and a nuke sub (Seadragon/Desolator) is
rolled after (20% per ask, 75% once the sea is won, 120 s cooldown, income
gates). Same gates, targets and order as before; only the steps around them
changed.

### 2.4 Long-range sub share

Before this refactor, long-range subs at the T2 yard came mostly from the
balanced composition (`SeaComposition::Select`, ratios
`TierTwoRatios = {0.5 long-range sub, 0.5 anti-swarm ship, 2.0 cruiser}` for
all three factions). That composition ran whenever `RR04Advanced` had nothing
to build. The new fleet plan always has something to build, so the
composition is no longer reached; the same share is kept by
`SeaFleetPlan::LongRangeSubShare`: a long-range sub is due while
`subs / 0.5 <= cruisers / 2.0`, ties to the sub as in the composition. That
is one long-range sub at 0 to 3 cruisers, two at 4 to 7, three at 8 to 11,
and so on. Counts are built + queued for the whole AI (the composition
counted the yard's water body; with one sea this is the same).

### 2.5 T1 yard (unchanged, for completeness)

Live profile, T1 yard: urgent counters (2.1 applies only at T2; 2.2 at T1
picks among T1 subs, Corsair/Oppressor and Argonaut), constructors, scouts,
rez subs, then after the T2 yard is finished up to `RR04T1AntiSubShips` (3)
Corsair / Oppressor / Argonaut, then frigates : destroyers 2:1, then the T1
balanced composition (T1 sub share 0.25 against 2.0 frigates and 1.0
destroyers, subs only after 6 surface ships before T2).

## 3. Everything taken out of SEA production

### 3.1 The cruiser minimum that was a maximum

- **`RR04MinimumCruisers = 3`** (setting, `settings/roles/sea.as`). Used by
  `RR04Advanced` as `RR04Count(cruiser, 3)`. `RR04Count` recruits only while
  built + queued is under the target, so it built cruisers up to 3 and then
  never again from that step. On Supreme Isthmus the AI built 21 Buccaneers
  but never held more than 3. Removed with the setting. Its other uses:
  `RR04CoreCapital` (battleships only from 3 cruisers) and `RR04HeavyAllowed`
  (the first capital ship only while the setting was above 0); both rewritten
  below.
- **`MinT2DestroyerCount = 5`, `T2DestroyerBatchSize = 5`** (settings). The
  legacy T2 block in `RoleSea::Sea_FactoryAiMakeTask` (layout off, RR04 off)
  queued a batch of 5 cruisers whenever fewer than 5 existed; the
  non-adaptive goal list in `SeaFactories::Produce` (adaptive fleet off) kept
  cruisers at 5. Both were cruiser caps. Removed; both paths now end in the
  fleet plan.

### 3.2 Missile ship caps

- **`RR04MissileShips = 5`** (setting): `RR04Count(missile ship, 5)` in
  `RR04Advanced`; missile ships stopped at 5. Removed; the fleet plan builds
  them.
- **Legacy T2 block step 5**: a batch of 5 missile ships while fewer than 5
  existed. Removed.
- **Non-adaptive goal list**: missile ship goal 5. Removed.

### 3.3 `RR04CoreCapital` (function removed)

Ran in `RR04Advanced` right after the anti-nuke ship.
- Battleships: once cruisers (built + queued) were at least
  `RR04MinimumCruisers` (3), wanted `CapitalTarget(cruisers, 3,
  CruisersPerBattleship 3, MaxBattleships 5)` = 1 + (cruisers - 3) / 3, at
  most 5. Because cruisers never passed 3, this asked for 1 battleship, and
  `RR04HeavyAllowed` refused it until 12 to 20 conventional hulls.
- Flagship (Epoch, Black Hydra, Neptune or Corinth): when
  `FlagshipReady` held: fleet metal at least `FlagshipFleetMetal` (12,000),
  `FlagshipRequiredCruisers` (15) and `FlagshipRequiredBattleships` (5),
  fewer than `MaxFlagships` (1), holding the water and enemy sub metal under
  `SiegeMaxEnemySubMetal`. With at most 3 cruisers it never happened.
- Replaced by the fleet plan's phase two. **No flagship is built by the
  RR04 path any more** (the owner's fleet is cruisers, missile ships and
  battleships). The settings above stay because `SeaComposition` (non-RR04
  profiles) and `FactoryAllowed` still read them.

### 3.4 `RR04LateProduction` (function removed)

Once `RR04LateFusions` (6) naval fusions were finished, `RR04Advanced` handed
every ask to a weighted random roll and never reached the steps after it:
flagship 30, battleship 20, Epoch/Black Hydra/Corinth 10, fast assault sub
25, long-range sub 10, cruiser 2, missile ship 1, anti-swarm ship 1,
jammer 1; with Extra Units also Excalibur/Onager 25, Black Prince 10
(Cortex), nuke sub 10 and Adjudicator 10 (cooldowns and income gates).
Heavy hulls were zeroed while `RR04HeavyAllowed` refused them, so before
20 conventional hulls the roll was mostly submarines. Removed with the
settings `RR04LateFusions` and `RR04ExtraSuperCooldownSeconds`. This roll
also built fast and long-range subs; see section 4.

### 3.5 Tail of `RR04Advanced` (steps removed)

These ran after the missile-ship cap. "Heavy fleet" meant
`aiMilitaryMgr.armyCost >= RR04HeavyFleetMetal` (35,000 metal of the AI's
whole army):
- Anti-swarm ships to `RR04AntiSwarmShips` (5) in a heavy fleet.
- **Unbounded fast assault subs in a heavy fleet**, until 60 (sea won).
  See section 4.
- Artillery ship: Epoch / Black Prince (Extra Units) or Black Hydra /
  Corinth, one at any time, unlimited in a heavy fleet.
- Battleships to 5 in a heavy fleet.
- Flagship: one at any time, unlimited in a heavy fleet.
- Adjudicator (Extra Units, Cortex) in a heavy fleet, 180 s cooldown.
Removed with the settings `RR04HeavyFleetMetal` and `RR04AntiSwarmShips`.

### 3.6 Other changes

- **`RR04HeavyAllowed`**: the first-capital exception no longer needs
  `RR04MinimumCruisers > 0`; a phase-two battleship needs no conventional
  fleet count. The one-heavy-at-a-time rule is unchanged.
- **Legacy T2 block** (`sea.as`, layout off and RR04 off): steps 1 (cruiser
  batch) and 5 (missile batch) removed; AA 2, jammer 1, radar 1, anti-nuke
  1 and one flagship stay, then the fleet plan.
- **Non-adaptive goal list** (`SeaFactories::Produce`, adaptive fleet off):
  cruiser and missile goals removed; AA 2, jammer, radar, anti-nuke,
  flagship 1 stay, then the fleet plan.
- **Packet core**: see section 1.
- Playtest fixture `sea_rr04_t1_production.as` no longer prints the removed
  heavy-fleet threshold. The RR04 playtest cases under
  `tools/playtest/cases/sea/combat/sea-rr04-*.json` still set the removed
  settings (`RR04MinimumCruisers`, `RR04MissileShips`,
  `RR04HeavyFleetMetal`, `RR04AntiSwarmShips`); they test the old policy and
  need rewriting before they are run again.

### 3.7 Not changed

- T1 yard production, the light assault opening, scouts, rez subs,
  constructors, tech hold.
- `SeaComposition` (the balanced composition used by profiles without
  RR04): its D-301 capital step still builds battleships by
  `CapitalTarget`, a flagship by `FlagshipReady`, and missile "siege" ships
  by fleet metal. It is not on the live T2 path any more.
- Combat, packets (except the core rule), squads, retreat, recovery.

## 4. Open: two submarine sources removed

The owner asked to keep anti-sub submarine production unchanged. Two
open-ended sources that also built submarines had to go, because each one
took every ask from that point on and would have stopped the fleet plan:
- the late roll (3.4), which after 6 naval fusions built mostly fast
  (weight 25) and long-range (weight 10) subs;
- the heavy-fleet fast-sub stream (3.5), unbounded at 35,000 army metal.

Everything that answers enemy submarines (2.1, 2.2), the standing screen of
5 fast subs (2.3) and the long-range share (2.4) is kept. If late-game
submarine numbers drop too far, the simplest restore is a bounded step, for
example one fast sub per N fleet-plan hulls once the army passes 35,000.

## 5. Verification

- `tests/sea_math_tests.as`: the 3:1 order, the 2:2:1 order, refusal and
  catch-up, the phase threshold, the packet core, the long-range share
  (run alone; the full `sea_math` suite needs a runner that registers
  `AIFloat3`).
- Headless games: see the commit message and the project thread.
