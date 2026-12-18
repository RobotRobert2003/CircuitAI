# Commander Intercept and Brush Guard

These experimental formations use the pending-all `CBattleSquads` route owner.
The `origin/smrt-test` battle-group controller was also reviewed for composition
and repair-crew behavior. No whole-controller transplant is required.

Policy lives in `data/script/src/systems/combat/defensive_groups.as`; admission
defaults in `settings/shared/defensive_groups.as`; formation and weapon geometry
in `src/circuit/control/group/DefensiveSquads.cpp`; tuning in the balanced
`squad_formations` JSON. Only `experimental_balanced` enables the update hook.

**Ownership invariant:** a member has one native squad and one route. Player,
retreat and external-control tasks retain authority. Recruitment excludes other
battle groups. Closing an operation clears policy ownership before aborting its
pending production and repair tasks, then releases its native squad. Dedicated
repair bots are withheld from ordinary allied donations until release.

## Commander Intercept

Normalized depth is the projection from the allied start centroid toward the
enemy start centroid. Depth <= 0.4 is the emergency boundary, independent of map
orientation. Admission needs an observed commander, accompanying armed ground
units, and recent deaths of our army, mexes, armed structures or energy buildings
inside that boundary. Damage evidence uses legal allied observations only.

The two nearest FRONT seats respond, plus any allied role with a finished T3
gantry. Each AI owns its own group; readiness messages establish a common launch
clock. FRONT and gantry recruitment reuse the air-emergency unit lists and muster
defaults. Existing eligible air-emergency defenders can transfer into Intercept.

T1 vehicle plants keep their faction's pair level (owner 2026-12-06):
Blitz = Stout, Incisor = Brute, Helios + Alaris combined = Decurion
(`InterceptVehicleFast` / `InterceptVehicleSlow`); other plants keep the
air-emergency rotation. The group launches when every AI answering the same
commander has together mustered at least 75% of the escort's unit count and 75%
of its metal (`InterceptCountRatio`, `InterceptCostRatio`). The commander is
excluded from both; the native pressure scan reports only the armed mobile
ground units within the contact radius. `InterceptMinGroup` (5) is a floor for a
nearly unescorted commander; `InterceptGatherSeconds` 0 disables the timeout.
All responders launch on the leader's common clock and fire at will with the
commander as the preferred target.

Members bypass ordinary independent commander avoidance and move to individual
98% elevation-adjusted ground-weapon range. Losing the escort **does not end the
hunt**. A confirmed death or observed retreat beyond the boundary releases the
response; loss of sight retains it and moves toward its last legal observation.
Retreat behind known armed static cover pauses pursuit, except T1 LLTs.

Vehicle responders also request one gathered batch of eight Pawns, Grunts or
Phobos from a bot FRONT within three intervening lane steps. Lane order uses
cross-map ground-lane positions, with FRONT-seat order when explicit lanes are
absent. The donor preserves constructor priorities, counts pending recruits,
gathers the batch before giving it, and cancels unfinished work when its
requester's renewable lease ends. Transfer notices retain IDs only; the receiver
reacquires ownership and admits each unit to the original Intercept route.
The native firing fan spans nearly a semicircle, at each hull's true 98% range.

If no member can reach firing distance, the group patrols the nearest connected
terrain for ten game minutes (`intercept_patrol_seconds`). Inaccessible hulls
move between short tangent patrol points projected into their own movement area.
Bots with access can continue pursuit while vehicles remain nearby. Restored
firing access resets the timer; confirmed death or boundary retreat still ends
the operation immediately. An uninterrupted inaccessible interval expires the
group rather than leaving its units reserved indefinitely. This also uses the
last legal sighting when the commander disappears from radar and LOS.

### Commander Dive: raider groups dive an early commander (trial, owner 2026-12-18)

Replays of quejour on Moonshine Run and of Vic and Aslan3 on Pawn Retreat showed
the same failure. Commander Intercept launched with one or two units at the
rally, while our raider waves of 10 to 20 Blitz, Pawns or Incisors rolled
elsewhere. The coalition pull only takes standing fighters within 5000 of the
site (`CoalitionPullRadius`).

Commander Dive is its own battlegroup, named apart from Commander Intercept
because it answers an earlier attack by a mostly unescorted or lightly escorted
commander. When the first responder calls an intercept before
`DiveEarlySeconds` (360) of game time, or on a commander with at most
`DiveMaxEscort` (4) armed ground escorts, it also calls `dive-<commander>`.
Every `DivePullSeconds` (5 s), each AI groups its eligible army units by task:
a native RAID or ATTACK task, or a FrontOpener mass batch still gathering. A
group whose centre lies within `DiveMapShare` (0.5) of the larger map side
from the commander joins the dive whole, before or after launch; a gathering
batch is handed over through `FrontOpener::HandOver`. Any AI with such a group
opens its share. A dive takes only raider groups: no lane squads, standing
units, factory production, air-emergency units or bot requests. It musters,
launches and dives like Commander Intercept, and it keeps its own battlegroup
(the coalition only shares squads between dives). Log lines:
`dive-<id> hunt: <kind> group of N at (x,z) d elmos from commander ...: M join`.

Validation: arena `cmdr-hunt-moonshine` (live against trial), the attack kit
games on Pawn Retreat, which replay the human commanders' orders, and a D-gun
ring arena (Blitz, Incisor and Alaris rings against a D-gunning commander).
## Brush Guard

Two battlegroups defend (owner 2026-12-06): Commander Intercept answers a push
with an enemy commander, Brush Guard answers a push without one. FRONT Home
Defense was removed. Admission requires an advancing, growing, sustained ground
force causing our losses with no commander in it. With `brush_any_tier` 1 on the
`brush_guard` template (the balanced default) any tier is admitted; 0 restores the
old pure-T1 rule. Unknown nearby radar contacts still block admission. The two
nearest living FRONT seats respond, bot FRONTs included (`BrushVehicleOnly` false;
their labs rotate the air-emergency unit list); a FRONT the edge lanes judged
dead, or a dead team, never takes a slot. Each owns its own growing formation.
Like Intercept, the group launches on the leader's common clock once all
responders together hold 75% of the pushing force's unit count and 75% of its
metal (`InterceptCountRatio`, `InterceptCostRatio`, floor `InterceptMinGroup`),
with no timeout.
Kills of our static defenses/economy inside the boundary prove inward pressure
even when the attacker stops to fire. Army-only losses require observed advance,
so a stationary enemy defending against our own push cannot start the alarm.

T1 vehicle plants build medium tanks, floor(20% tanks) ranged support and
floor(20% tanks) faction riot tanks. A finished T2 vehicle plant stops new T1
combat tasks for this response. T2 plants build heavy tanks, replace one radar,
jammer and flak vehicle, and fill the requested faction support ratios using
integer floors. Pending recruits count toward quotas; lost units can be replaced.

Before its first new heavy-tank order, each responding AI completes an opening
batch: ten Armada Jaguars, five Cortex Salamanders or ten Legion Gladiators.
These join Brush Guard. The completed batch belongs to the operation's lifetime;
subsequent losses do not restart it. Existing heavy tanks can join immediately.
Afterward, support quotas remain Tigers/Tzars 20%, Bulls/Jaguars 50% and Mausers
20%, Prometheus/Medusas 20% and Cleavers 20%.

The takeover applies to combat production. Queued native constructor requests,
the existing specialized constructor providers, FRONT constructor minima and
native build-power replenishment all run before defensive combat selection.
This includes T1 constructor orders after a T2 vehicle factory stands. Constructor
tasks never acquire defensive recruit tickets or combat-group membership.
The commander's finite radar, jammer and funded decoy support requests also run
before Brush Guard's next combat or utility recruit, including its opening batch.
Their completed units retain commander-group ownership and its native follow
task; Brush Guard's eligibility check excludes them.

One resurrection bot per three members (3 to 12, `CrewPerUnits`/`CrewMin`/`CrewMax`)
follows behind; allied rez bots are requested whenever the crew is short. During repair the
crew spreads over the most damaged members, each keeping its unit until it is repaired;
the next pass starts once every hull is back to 90% (`repair_done`).
The compact formation paces its anchor to its slowest member and waits for lagging
slots. It approaches along a range arc, swipes across the enemy, peels outward,
and repairs to full health before another pass. Damage and casualty thresholds
can abort a pass before the desired firing majority. A 20% retreat trigger cannot
guarantee against several simultaneous deaths; measure actual cohort losses.
With `brush_exchange` 1 (balanced default, owner 2026-12-06 after Swirly Rock,
where a brush group peeled before firing a shot and then sat in repair), the pass
trades fire: the sweep runs its whole `brush_angle` arc or `brush_seconds` at the
majority's 98% true-range anchor instead of peeling at the first majority volley,
and only `brush_loss`/`brush_hurt` end it early. Targets under heavy porc
(height-aware true reach) are skipped, so the arc is not blocked before it
starts, and `advantage_enter` 0.5 lets an outnumbered group still brush. Pass cuts (`brush_hurt`) and the repair gate
(`repair_done`) use the median health of the armed hulls with the group, not the single
weakest one, and during an approach or sweep only a quarter of the cohort lagging
makes the ball wait or reform. Each
phase change logs its reason (`DEFENSE: squad=.. phase=a->b why=..`).
Its orientation stays fixed within a pass, so translating around the target
changes which hulls are nearest instead of keeping one front row exposed.
Preferred fire continues through the exit while each shooter remains in range.
The independent report records both firing majority before the peel and firing
majority over the complete pass, including the exit. Damage-triggered departures
may precede a firing majority.

Preferred targets use SET_TARGET alongside MOVE and fire-at-will. Each hull
waits until the preferred contact is within its own elevation-adjusted ground
weapon range; otherwise it clears that preference and can fire freely. Firing
positions still use 98% of the true range.
Commanders receive elevated priority (JSON `commander_priority`), including
during brushes. They no longer cause Brush Guard to abandon its approach.
The peel starts tangent to the swipe and opens outward with distance travelled;
cohesion waits cannot skip ahead along a timed curve. Anchor speed is the slowest
member's speed. Terrain, collisions, braking and cohesion can reduce real speed:
`defensive_motion_observation` records engine velocities to measure this.

An admitted force stays active when identified T2 units join it; the initial
alarm still requires the advancing, growing force (pure T1 when `brush_any_tier` is 0). New eligible free
vehicle recruits may join alongside reserved factory recruits.
Positive identified force members can be tracked beyond the initial 40% line;
unrelated outside forces cannot start this response. Once launched, Brush Guard
continues massing when the original army clears, including its artillery guard.
The quiet timeout applies to groups that have not yet launched.

At full repairs, a launched group whose fighting value reaches 180% of the
observed combined ground army and armed static metal facing it converts
permanently to Frontline Assault. The JSON `breakthrough_ratio` controls this.
The facing area is the engagement-radius circle around the current pressure
front (or guarded artillery); remembered static defenses count at full cost.
Unknown contacts cannot establish an advantage, and absence of defenders alone
does not trigger conversion. Membership, production and utility replenishment
continue. The native route clears armed defenders before economy. The existing
battle squad tracker advances along its impacted lane, then the nearest reachable
adjacent backlines, including field corridors on maps without explicit lanes.
This committed assault supersedes the brush's heavy-porc avoidance and quiet
expiry. The repair crew continues following behind, without scheduling repair
stops during the assault.

Heavy static weapon envelopes include elevation and remembered structures. The
group tries up to two nearby ground lanes, then requests its FRONT artillery
formation and guards outside the envelope. A visible mobile threat within 500 of
that artillery permits a temporary engagement inside the envelope, followed by
the normal peel and repair.

## Cost and validation

The callback-thread ally history retains one expiring record per attacker, not
per attacker/victim pair. Admission runs every three seconds, reuses the shared
ranged snapshot and a dense reusable ID index, and reads local spatial queries.
Formation decisions run every half-second for active groups; the firing census
is linear in membership. Orders change with slots or bounded recovery after a
failed route; arrival alone does not resend MOVE indefinitely.
Recent admitted enemy IDs maintain continuity when the force crosses coarse
tracking cells. Their memory belongs to one controller, expires after 90 seconds
without observation and clears on confirmed death. Lookups are logarithmic in
retained IDs; expiry is linear. Utility cohesion includes the deliberately
assigned rear offset, so support vehicles cannot permanently freeze the ball.

An artillery request uses the existing FRONT T2 artillery gather deadline.
Brush Guard can protect its completed lead gun while the remainder assembles.

Run `defensive_group_test`, `battle_group_test`, `squad_formation_test`,
`group_composition_test` and `trade_momentum_test`. Supplied balanced arenas are
`defensive-intercept` and `defensive-brush`. The former binds the commander kill
and release checks to the admitted target. For the latter, also run
`tools/playtest/defensive_report.py <arena>`: it checks observed shots and deaths
for the cohort present at pass entry, including casualties during the peel.
`ranged_benchmark.summarize` supplies damage, commands and overall casualties.

The supplied fixture's vehicle-seat and free-unit holding switches establish
test preconditions; they never inject emergency admission. Record failed runs,
actual VM load, physical movement and numerical outcomes. Neither component
tests nor a watcher PASS establish multiplayer performance or the complete
three-faction/T2/heavy-static behavior matrix.

`defensive-intercept-bots` observes actual donor completions, eight engine
ownership transfers, receiver admission and fire. `defensive-intercept-patrol`
checks retention beside inaccessible terrain and the ten-minute expiry.
The independent transfer report is `tools/playtest/defensive_bot_report.py`.
