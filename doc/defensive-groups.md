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

Members bypass ordinary independent commander avoidance and move to individual
98% elevation-adjusted ground-weapon range. Losing the escort **does not end the
hunt**. A confirmed death or observed retreat beyond the boundary releases the
response; loss of sight retains it and moves toward its last legal observation.
Retreat behind known armed static cover pauses pursuit, except T1 LLTs.

## Brush Guard

Admission requires an advancing, growing, sustained pure T1 ground force causing
our losses. Unknown nearby radar contacts prevent pure-T1 admission; a recently
identified contact can retain its tier for composition classification. Only the
nearest two vehicle FRONT seats respond. Each owns its own growing formation.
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

Three to six resurrection bots follow behind and repair during safe intervals.
The compact formation paces its anchor to its slowest member and waits for lagging
slots. It approaches along a range arc, swipes across the enemy, peels outward,
and repairs to full health before another pass. Damage and casualty thresholds
can abort a pass before the desired firing majority. A 20% retreat trigger cannot
guarantee against several simultaneous deaths; measure actual cohort losses.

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
