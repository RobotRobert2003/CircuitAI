# CircuitAI documentation

SEA and Tactical apply the surface wave minimum to new launches only. After
a partial transfer, even a single remaining ship keeps following the fleet
under the normal proximity and withdrawal rules.

In experimental_balanced, spotting a distant fleet does not trigger an odds
withdrawal. A threat must reach a non-escaping hull (800 elmos for unidentified
sub contacts). Count enemy support within each weapon's reach plus one cohesion
radius of that hull, and friendly support within gathering range of the exposed
hull, capped at the task force radius. Ships can skirmish against up to 125% of their local metal.
Damage escapes and repair rules remain independent.

An escaping surface ship cannot initiate another local odds check. When only
the leading edge is outmatched, nearby ships withdraw while the rear keeps
its enemy-coast objective. Safe forward rallies persist until the route changes
or they become unsafe; fallback rallies at the yard can move forward again.
Overdue reinforcements use the lane corridor for both selecting and joining
the nearest ready edge of the formation.

See the [canonical document](../../../rjm.bar.docs/projects/circuitai/scripting/README.md) in `rjm.bar.docs/projects/circuitai/`.

## TACTICAL 50/50 boat and land paths (experimental_balanced)

TACTICAL chooses one persisted path at game start. Both paths share the normal
hover opener and may build at most three land/floating hover plants.

The **boat path** opens the T1/T2 shipyard branch and follows SEA's production,
allied tech coordination and gantry/seaplane choice. Its T2
vehicle plant is transitional: once three T2 vehicle constructors stand it
retires, is reclaimed, and is permanently blocked from rebuilding. Those three
constructors remain on land economy work while sea constructors and shipyards
own the naval production branch. When a hover constructor can build the first
yard, it takes the trip to the coast instead of the land commander.

The **land path** does not initiate a shipyard, but can adopt a working yard
or seed one with a donated naval constructor. Its T2 vehicle plant
stays, and recruits only the role's amphibious combat roster: Triton
(`legfloat`) for Legion, Turtle (`armcroc`) for Armada, and a balanced
Salamander/Poison Arrow (`corsala`/`corparrow`) mix for Cortex. Those products
are registered as one 5-10 unit wave at the factory, held at its rally, and
released together. Released members resume attack rather than gathering again.
Each wave keeps its own forward-only waypoint index and finishes at the enemy
start. The wave retries a waypoint only after ten seconds without closing
the distance while still outside the arrival radius.

Naval missions inherit SEA's attack power, wait and scale through
`quota.navalAttack`, `navalAttackWait` and `navalAttackScale`. A negative naval
threshold leaves the default manager quotas in effect. In balanced Tactical,
naval squads use 150 power; hover and amphibious land squads keep 20 even in
water. Explicit muster counts still govern scripted waves. The hover opening
replaces SEA's light-assault roll; the commander stays on Tactical duties.

The Lanes tab previews a separate direction for TACTICAL in `experimental_balanced`.
It reflects the Tactical seat across the perpendicular bisector of the two team
centres and picks the closest enemy start regardless of role. The land layer
shows one water-capable Hover / T2 / T3 route; the sea layer shows Naval.
The shared route starts at the finished land gantry, otherwise the T2 vehicle
plant, otherwise a hover plant. The naval route uses a shipyard. Equal-tier
choices use the lowest unit ID. Until a factory exists each uses the start.
Once a T1 or T2 shipyard frame exists, the next refresh hides the Naval
partial line. Complete naval routes and the shared route remain visible.
Losing the last yard restores the start preview.
These are terrain guides, not orders or predictions of individual units'
movement. The shared lane uses hover slope limits and permits water crossings.
They do not replace factory reservations, combat targets or live SEA routes.

`aiBattle.GetPreviewRoute` checks slope and depth at 16-elmo resolution on
32-elmo steps. The nominal half-width is 48 elmos for the shared lane and 32
for naval. Both sides of
a diagonal must be clear. A dim line marked partial ends at the closest
reachable staging point if the route cannot get within 128 elmos of the
opponent (768 for naval approaches). Unavailable means no usable start or
forward progress. The AI retains results by exit, target and terrain revision.
FRONT first tries its assigned corridor. If that fails, it tries nearby unclaimed
physical lanes before shared ones, treating vehicle and bot variants as one lane.
If the ranked enemy start is disconnected, it retries against the enemy-facing
corridor ends. These searches run only when the assignment key changes.

The widget receives `frontlanes` kinds 4 and 7 with status -1, -2 or -3 respectively
for complete, partial or unavailable. Deploy the matching DLL, scripts and
BARb plans widget together.

The land path keeps the land gantry after the three-constructor economy crew
and scales to a persisted 20:1 production ratio. Every twenty faction hover
experimentals (`armlun`, `corsok`, or `legehovertank`) are followed by one
signature T3 unit. Hover production is split into random 5-10 unit batches;
every batch must assemble before any member leaves the gantry rally.

Like FRONT, TACTICAL now protects a live eco-pad task while its constructor is
walking to the reservation or building it. Pad decisions run before native
default-task creation, and extra constructors join the bounded open pad jobs
instead of replacing them or opening the rest of the bay row.

TACTICAL factory corridors use their own lane. They connect to a FRONT
factory corridor only when a land-class route proves both starts share the
same connected land body. If TACTICAL starts on a detached island, its
factory lane stops at the nearest reachable hover-water approach instead of
reserving a straight line across open sea to a remote FRONT lane.
On the land path, TACTICAL reserves both the T2 vehicle plant and land T3
gantry at startup, including their native factory exit zones, and later pins
each construction order to its reserved slot and facing. A failed land
reservation is held for retry rather than falling through to ordinary
placement beside an allied AIR blueprint. Floating hover plants do not create
strategic factory corridors: native still reserves their physical footprint,
but hover-only units leave by water or shore without a ground-lane claim.
On a Tactical hover path, the live controller still uses its own home-water
to opposing SEA seat's water HOVER corridor. P1 therefore follows P16 on
Supreme Isthmus and P9 follows P8. When Tactical
chooses the boat path, the units use
the SEA seat's rank and joined SEA route instead. It does not attach to the
FRONT factory lane merely because the two land bodies are connected; FRONT is
only a fallback when the land-path Tactical hover route cannot be found.
The live route checks offshore segments separately from the approach, so
it can differ from the preview at cliffs. Up to sixteen separated shoreline approaches are considered,
and the preferred route passes through a deep open-water waypoint before its
final shore approach instead of hugging the surrounding cliffs. A direct
two-leg offshore polyline is validated first; the native pathfinder is used
only if no direct open-water construction clears every sampled segment.

TECH's landlocked harbour does not run a second sea economy. SEA transfers a
T2 construction sub with one spare T1 construction ship: the T1 ship fills
naval construction-turret reservations, while the T2 sub clears the yard and
assists it. After each flagship, the advanced shipyard completes one new
jammer, one additional anti-nuke ship and four T2 AA ships. It then builds one
weighted phase-two capital round (cruisers, battleships and a missile ship)
before another flagship is eligible. Each post-flagship support unit is bound
to that just-started flagship and keeps its persistent guard assignment after
construction. Long-range battle submarines continue on
their separate cruiser ratio rather than delaying that package.

Armada Skater and Cortex Herring are dual-role hulls, but only the first
completed hull owns the opening scout round. Every later hull is fleet AA and
is admitted to the same rally, 90% release and attack/defend packet as the
main fleet instead of entering a separate three-boat scout muster. Production
keeps one AA escort for each two assault frigates plus one destroyer; the
single opening scout counts toward that quota.
The normal surface screen enforces four assault frigates before every
destroyer, including pending recruits. The destroyer is never selected after a
single frigate merely because both weighted composition scores are close.

Damaged SEA packet members are not counted as combat value or connected
muster ships. They leave the active packet on a repair lease, retreat to a
safe packet rally for mobile repair, and re-enter that packet after casualty
recovery and health return. The fleet therefore cannot claim a ship still
moving to repair as present strength, and a repaired straggler receives the
same gather again instead of being stranded on an old retreat hold.
Independent native ATTACK tasks are reunited with the canonical main fleet on
the same water body every ten frames. Open reinforcement packets still own
their recruits, and DEFEND/repair/defense tasks remain admission-controlled,
but an already-attacking two- or three-ship fragment cannot continue feeding
outside the main fleet while a replacement packet is mustering.

### SEA fleet recovery and opening attacks

In `experimental_balanced`, SEA selects the light assault in 50% of openings.
The first yard finishes one construction ship, then five fast assault ships
with commander assistance. The commander resumes radar and normal work.
The yard holds additional constructors until
launch (at most 20 seconds after all five finish if gathering stalls). A released
opening is not rebuilt after losses. With `LightAssaultNoRetreat` enabled,
harbor raids cannot release a partial group or recall its survivors.

The light assault musters separately from the main fleet on the same sea. It
does not contribute to main-fleet strength or join reinforcement waves.
It launches at the configured opening count and uses the assigned
enemy coast as its full transit destination, not the main fleet's first waypoint.
The ships fire on contacts en route without diverting to defend home or waiting
for replacements after losses. Scout patrol and fleet
consolidation leave the released boats on that mission. Casualty recovery counts
ships assigned to the recovering fleet, not every friendly hull of the same
type. Once rebuilt, the fleet can resume when compact, after quiet, or after
holding the rebuild target for `SquadCasualtyQuietSeconds` despite incoming fire.
An advanced-yard frame is immediately re-staffed if its original construction
task loses its builder. Completion releases the connected-sea T2 transition
lease so the next qualified SEA can start rather than remaining on T1 for the
rest of the match.

SEA fleet packets keep a valid strategic focus when a Supreme-style map has no
usable dedicated SEA-seat endpoint: a same-water enemy contact comes first,
then the nearest connected enemy water or beach projection. Quiet fleets can
release on that fallback focus instead of remaining DEFEND at their harbor.
DEFEND is a muster state, not a stand-still state. A fleet keeps its rally at
least 1,000 elmos from a known enemy, re-selects the rearward safe checkpoint
when a contact appears, fires with eligible in-range hulls while gathering,
and releases/skirmishes or retreats as the local force comparison changes.
Normal muster is capped at 20 seconds: a connected core with the five-hull
floor, required screen composition and 80% of expected healthy metal launches
without waiting for an extreme straggler. Pending allied metal blocks local
release for at most 10 seconds. The rear rally remains stable for eight
seconds after contact is lost; late reinforcements rally to the moving main
task and append to it instead of recalling that task.
Observed forward enemy shipyards replace the endpoint only for the laterally
closest SEA lane: its slot in the complete endpoint table changes, while every
other SEA seat retains its stable main-base sector. The complete table remains
the authority for lane assignment so a shipyard-only one-entry list cannot
collapse every seat onto the new yard.
Normal SEA attacks stay within 500 elmos of their assigned route centre.
Adjacent lanes are not treated as shared hunting ground: they become eligible
only while the explicit joint-defense lease points at that lane's active
contact. Native surface tasks receive the next stable 500-elmo waypoint on that
assigned route, rather than a final endpoint that can create a shortcut across
a teammate's lane. A main fleet that already entered ATTACK stays on that route;
neighbor joint help may redirect DEFEND/staging, but cannot continuously replace
an active attacker's own-lane objective. Urgent home defense and direct
interception remain exceptions.

For a split surface fleet, the healthy members' centre measures progress
along the shared shipyard lane. It is not the route origin: at a bend that
centre can fall on land. Without a finished yard the fleet still routes from
its centre. A failed lane lookup preserves the caller's assigned water goal
instead of passing an invalid focus and leaving the previous MOVE in force.
The `tundra-fleet-advance` arena checks the crossing using ship positions.
SEA keeps its opening floating radar and expansion radar coverage. Once an
advanced sea constructor is available, it also places one home advanced sonar
(`armason`, `corason`, or `leganavalsonarstation`) and uses that advanced sonar
definition for later expansion coverage.
An active surface squad checks cohesion every `SquadRegroupSeconds`: it enters
regroup only when the lead's area is safe and the healthy joined units are not
one connected group. The fleet's safe stage rally is the regroup point, not a
random member position. Regroup ends when compact, when the point becomes
unsafe, or at `SquadRegroupMaxSeconds`; a stalled regroup/pressure route is
reissued instead of silently remaining a live hold. Incoming fire switches the
fleet to a bounded rear pressure point, or to the safe stage rally when that
step is unavailable.
In `experimental_balanced`, the ten-T2 retirement permanently stops the normal
T1 submarine stream. T1 submarines remain only as a fifteen-hull home-defense
reserve while an urgent harbor contact is present; surviving T1 hulls return to
their birth-water anchor when no target exists. Submarine cohorts keep a target
for eight seconds and bridge a two-second sonar dropout unless a new urgent
threat supersedes it, which prevents dozens of small target flips from
rebuilding every fleet route each second.

After `TechLateMinute` (15 by default), an SEA with the basic sustained T2
income and controlled water may frame its first T2 shipyard even when the full
yard-plus-constructor funding forecast is not yet satisfied. Placement,
support turrets, shared-water coordination and site safety still apply.
If the yard still cannot be ordered, constructors return to normal energy
growth rather than remaining on a permanent wait task.

The unit monitor reports known enemy mobile metal across the map and SEA's
remembered naval metal. Neither is the local engagement estimate: SEA compares
friendly health-adjusted metal and hostile contacts near the engagement, not
the whole enemy army.

Recovery submarines treat low metal as a local salvage emergency: reclaim and
resurrection on their connected water body precede repair work, scans refresh
every two seconds, and nearby wrecks are no longer rejected by fleet-sector
ownership. Threat-path safety still prevents unsafe recovery routes.
Constructor guards never take ships from the opening light-assault packet:
those hulls remain wave-owned by stable unit ID. Once the wave releases, SEA
counts active expanding constructors and builds separate fast-assault escorts
for any remaining guard slots.

Ground FRONT groups admit a contact or Commander Intercept target only when at
least one member's movement area can reach that position. Reserve, brush,
assault, escort, interceptor and preferred-fire decisions therefore ignore
surface sea targets on the other side of terrain instead of holding a land
push or issuing projected moves toward an unreachable shoreline.

## TECH flank launch and bounded route dispatch

The dedicated TECH flank lab is a two-stage route owner. Its completed factory
reserves a 320-elmo exit cone, faces the selected specialist lane, and installs
only a short exit-to-assembly factory route. New Recluse/Rail/Termite units
inherit that two-point route from the lab and stay on the shared CRouteTask
until they clear the assembly gate. At that point each unit receives its own
frozen lane route; later lane surveys update future launches but do not replace
the route of units already travelling. A task hand-off therefore cannot queue
all 200+ lane cells for every existing member in one frame.

The route task can opt into a bounded dispatch window. TECH flank uses eight
waypoint commands per dispatch; consumed windows are refilled on the normal
idle/update lifecycle. This preserves the exact remaining route while bounding
worst-case command emission to a small fixed window per unit. The launch cone
also prevents economy reservations from occupying the factory mouth, and the
assembly point is path-checked for the produced movement class before a unit
is admitted.

**Verification.** The 2026-11-29 Armada TECH Glacial regression ran to 25
minutes with the balanced profile. TECH reserved an exit zone, selected a
structure-aware nine-point launch detour around the packed economy, handed
Recluses onto the mountain route, and the observer never saw more than ten MOVE
commands or a `command-burst` failure. Earlier 35-minute evidence also crossed
21 flank units over the mountain with no full-route replacement burst. Native
build, dispatch-window boundary test, AngelScript lint and script/DLL API parity
passed. The stopped-horizon runs did not produce a finalized replay or serial
before/after performance comparison.

## SEA decision debugger (experimental_balanced)

Stage [the standalone debugger](../../tools/widgets/gui_barb_sea_debug.lua)
alongside [the BARb hub](../../tools/widgets/gui_barb_team_link.lua), with the
matching native DLL and active scripts. The owner deploys widgets; development
does not write to the live game installation. `/barbseadebug` opens a separate
window, not a tab and not the unfinished SEA monitor.

- Choose the hosted SEA AI and fleet. **Why** shows actual gates and per-player
  counted metal or native group contributions; **Candidates** retains every
  evaluated candidate plus separately labelled input-contribution records.
  Rejected groups do not fabricate individual target evaluations.
- A fleet target passing admission does not prove a hull can fire it. Hull
  outcomes expose the retained target, in-range and approach scans, and
  firing-ring/SET_TARGET requests. These are requests, not proof of hits.
- **History** contains 256 snapshot-observed transitions per AI, with an
  overwritten count. Intermediate changes between publications are not an
  exhaustive event archive. **Export** writes the complete latest records and
  retained history to `LuaUI/Config/BARb/sea-debug/` only when pressed.
- **Map** shows selected-fleet positions; `/barbseadebugall` includes all fleets
  of that AI. Duplicate circles share snapshot-scoped terrain heights. Select
  units and Go to affect local selection/camera only.

[Capture](src/systems/presentation/sea_debug.as) is diagnostic-only: no aggression,
  command suppression, candidate ordering or decision cadence changes. Only
  balanced SEA enables it. The counted lease renews every 15 simulation seconds,
  expires after 45 simulation seconds, and publishes every two simulation
  seconds. Closing, switching AI or removing the hub releases the lease.
  Candidate memory scales with the latest evaluated sets, including per-hull
  scans; full capture can be expensive in large battles.

The debugger opts into the hub's simulation-clock lease renewal so 20x playtests
cannot outrun the 45-simulation-second expiry. Existing consumers retain the
legacy wall-clock default. Those consumers can still expire during accelerated
games if their AI-side TTL is in simulation time; migrate their own `Lease`
calls to the optional simulation-clock argument when addressing that separately.

Admission metal aggregates remembered contacts inside the assigned water
sector, without separating players or adding allied combat metal. Native
spatial groups can also mix players and inferred contacts. Their recorded
influence is not metal. Group input values come from the existing worker's
owned snapshot; owner labels are joined from a legal census and can remain
unknown. Input-generation frames and observation frames are different.
`not_evaluated` and actual `nan`/`inf` are shown separately. Underlying native
recovery-search candidates and group input position-observation timestamps are
explicitly not exposed.

**Verification / open limits:** native snapshot builds and balanced VM loading
passed. Lua 5.1 checks cover complete export, lease/reload, map caching, live
messages without a state-key argument, and accelerated polling age. The window
and overlays were inspected in a rendered surface arena. This is not full
integration clearance: repeated runs did not obtain the debugger watcher's
complete admission/group-input/hull-outcome PASS, even when the original arena
and numerical combat checks passed. At 90 simulation seconds one run read
`barbstate|1|0|0|1|1632`; the hub had accepted sequence 1, but no decoded
diagnostic publication had arrived. Startup roster discovery and subsequent
state publication/read timing still need tracing before deployment.

The state store currently caps each value at 512 KiB. This debugger publishes
one value, so large snapshots require chunked transport and an above-limit
round-trip test before complete large-fleet capture can be promised. No
representative serial off/on or 16-AI performance clearance has been obtained.
The debugger development snapshot was handed to the requested Dev folder;
that handoff does not clear these integration or performance limits.
Retired external documentation registers are not recreated.

## Shared T1 SEA economy construction

### T2 economy pad ownership

In `experimental_balanced`, SEA tries T2 economy geometry in a fixed order:
the main 3x3-nano / multi-fusion template, the compact 2x2-nano / one-fusion
pad with two advanced converters, then the FRONT-style 4x4 or 2x8 final
fallback. A later geometry cannot reserve or receive work while an earlier
economy block is active. The final fallback waits for a complete failed compact
search; the sweep threshold is `EcoPadAfterCompactSweeps`.
The compact reservation is footprint-derived rather than a fixed square: the
2x2 nano band and rear fusion envelope include only the configured gap and
clearance. Once all four nanos, the fusion and two advanced converters stand,
the closed module releases the planner to reserve another adjacent tile, up to
`CompactPadMaxBlocks`.

Caretaker turrets for the first T2 shipyard are best-effort build power, not a
yard admission requirement. SEA queues a reachable, affordable turret while a
paid support slot still remains; after the bank is constrained or the desired
work is pending, normal yard funding and safety checks own the T2 decision.

### Live Glacial review and combat repairs

The 2026-11-26 human-versus-AI Glacial match (GameID
`0aec086b0251b3d11df3b334becb4ec1`) exposed native-wave defects;
the detailed [review and retained evidence](../../../../CircuitAI-debug-evidence/live-games/0aec086b0251b3d11df3b334becb4ec1/analysis.md)
records the replay-stat validation and limits. This is the local issue record
while the external registers are retired. The repairs below are implemented;
verification is tracked separately, not inferred from compilation.

- **Casualty accounting:** `ObserveBattle` returns healthy ATTACK members,
  not surviving committed members. Armada recalled at 12 committed / 7
  healthy / 11 on ATTACK, including four damaged hulls. The earlier
  launch-floor correction does not prevent enough damaged/repairing hulls
  from triggering loss escalation. Separate actual loss and repair/task
  departures; test both before claiming casualty correctness.
- **Persistent ship floor:** recalls raised the minimum to 16, vetoing
  Armada's later 13-15-hull force. Reset only runs during a subsequent active
  battle, so an undersized waiting gather cannot age it out. Give the floor
  an explicit waiting-state lifetime and verify a high-value T2 force after
  T1 losses without bypassing power safety.
- **Endpoint whitelist:** native contact/target filters used 472-elmo circles
  at enemy starts, excluding most mid-sea positions. Separate strategic
  endpoints from nearby combat/harbor threat eligibility; test local enemies
  outside the circle, including urgent defense.
- **Existing scout-owner conflict:** Cortex logged 1,390 `corpt` route-owner
  violations. Patrol recognizes the boat by name while native admission uses
  a SCOUT-role exclusion that disagrees with its balanced configuration.
  Reuse one canonical specialist-owner predicate rather than changing
  global roles without checking their factory/counter contracts.

Both SEA AIs reached their first T2 yard at 12.36 / 17.54 minutes, and economy
assistance activated. Cortex nevertheless showed 51 native surface hulls on
DEFEND and none on ATTACK at 29.60 minutes. The exact rejected admission/staging
gate for that full interval is unproven without historical gate snapshots.
Test changing selections under continuous production. Whole-team replay
statistics are not ship-only trades; TACTICAL's hover contribution still needs
per-unit or visual attribution.

**Decision: balanced combat repairs.** Keep C++ as opt-in local/home targeting
mechanism and script as admission policy. Count explicit destroyed-member
callbacks, not health or task departure, for the 40% casualty recall. Replace
the learned ship-count floor with 105% of the failed fleet's committed
health-adjusted metal **and** power for 60 simulation seconds. A subsequent
failure replaces the reference; it does not compound it. Waiting gathers
expire the retry too. Urgent defense bypasses this temporary penalty, not its
current-threat or minimum-ship checks. Preserve the normal five-ship,
150-power, 30-45-second admission and the existing native combat safety.

Freeze a qualified staging batch while rechecking every selected member's
ownership, completion and health. Later arrivals become reserves instead of
restarting the hold. Reject a blanket staging shortcut: the baseline supplied
arrival fixture withheld its healthy force until 181 seconds; the repaired
combined DLL/scripts released five at 72 seconds with two reserves and the
normal 30-second hold. This reproduces completion churn, not natural factory
production timing. Reinforcement-route selection has not been frozen without
an independent reproduction. Allied power credit, joint fleets, factory/economy
redesign and hover changes are outside this repair.

| Area | Implementation and checks | Verification so far |
| --- | --- | --- |
| Scope and script levers | [balanced main](experimental_balanced/main.as), [SEA defaults](src/settings/roles/sea.as) | Balanced VM loaded with matching new DLL |
| Scout ownership | [operations](src/systems/sea/sea_operations.as), [patrol](src/systems/sea/sea_patrol.as) | Final matching DLL/data: five Cortex cruisers attacked while two corpt remained scout-owned, without route-owner violations |
| Loss, retry, staging and compact gate snapshot | [waves](src/systems/sea/sea_native_waves.as), [math](src/helpers/math/sea_math.as), [math tests](../../tests/sea_math_tests.as) | Final matching DLL/data: wounded survivors did not recall; two actual destructions did; a strong mixed force passed the active retry; expiry occurred after exactly 60 seconds while gathering |
| Contact admission | [combat](src/systems/sea/sea_combat.as) | Two local destroyers counted as 1920 metal, required 2016 before integer log formatting; five cruisers released normally with 150 power required and no false urgency |
| Native context ownership and targeting | [squad header](../../src/circuit/task/fighter/SquadTask.h), [attack header](../../src/circuit/task/fighter/AttackTask.h), [attack implementation](../../src/circuit/task/fighter/AttackTask.cpp), [defend promotion](../../src/circuit/task/fighter/DefendTask.cpp) | Native build passed; local-sector target, health loss and destruction observed |
| Registered native lever | [manager header](../../src/circuit/module/MilitaryManager.h), [manager implementation](../../src/circuit/module/MilitaryManager.cpp), [binding](../../src/circuit/script/MilitaryScript.cpp) | Exact staged API parity and balanced runtime load passed |
| Harness and observations | [runner](../../tools/playtest/sea_arena.py), [arena observer](../../tools/playtest/widgets/sea_arena.lua), [loss observer](../../tools/playtest/widgets/sea_native_loss_watch.lua), [debug observer](../../tools/playtest/widgets/sea_debug_watch.lua) | Identity-checked cleanup; independent health samples; lifecycle/settings tests passed |
| Reproductions | [arrival case](../../tools/playtest/cases/sea/combat/sea-native-arrival-staging.json), [arrival checks](../../tools/playtest/checks/sea/combat/sea-native-arrival-staging.json), [loss case](../../tools/playtest/cases/sea/combat/sea-native-reinforcement-losses.json), [loss checks](../../tools/playtest/checks/sea/combat/sea-native-reinforcement-losses.json), [local case](../../tools/playtest/cases/sea/combat/sea-native-local-contact.json), [local checks](../../tools/playtest/checks/sea/combat/sea-native-local-contact.json), [retry case](../../tools/playtest/cases/sea/combat/sea-native-retry-expiry.json), [retry checks](../../tools/playtest/checks/sea/combat/sea-native-retry-expiry.json) | Final arrival, loss, local admission, Cortex, urgent defense and expiry checks passed; rendered local targeting passed with retained screenshots |

**Observation decisions and remaining verification gaps.** The initial local
arena's fast enemy destroyers survived after losing most of their health and
retreating. It was not a kill-test pass. Use the existing supplied enemy-route
control for a reproducible engagement; friendly orders remain entirely AI-owned.
The corrected case declares a 472-elmo endpoint radius because the three-team
setup did not naturally reproduce that radius. It tests eligibility outside
the real match's narrow-sector condition, not the endpoint assignment algorithm.
Bind target ID to independently sampled health below 70% and actual destruction.
BAR withheld the damage callback: this proves target outcome, not per-weapon
damage attribution. Keep the original failed outcomes. Five-second observer
detection may follow native selection; selection must follow release, not that
coarse observation.

The full harness run currently has five pre-existing widget-mock errors
(missing `AddAction` and a lane vertex-count assertion), an obsolete storage
alias error and an obsolete two-argument naval-standoff source assertion.
Update those fixtures against the current widget/API contracts; do not change
correct runtime behavior merely to satisfy old text checks.
Standalone regression recorded 114 passing suites and one failing SEA math
suite: `test_tidal_reclaim_preserves_energy_margin_and_refund_storage` and
`test_squad_fallback_regresses_only_one_fifteen_percent_band`. The new casualty
and retry tests passed, but this is not full-suite clearance. Reconcile those
pre-existing assertions with their unchanged policy helpers in separate work.
The native surface audit also retains a legacy 16-ship ceiling, inconsistent
with balanced's existing 30-ship setting; validate against the declared effective
profile ceiling before using it for broad clearance.
Final combined focused checks passed. Natural Glacial and the reverse cost
comparison are blocked as described below. The owner authorized provisional
publication of the matching DLL, symbols and data to the Dev folder with those
limits recorded in its manifest. The retired external documentation registers
and real-map archive matrix are not recreated by this repair.

**Additional producer correction: false urgency.** A focused
[admission case](../../tools/playtest/cases/sea/combat/sea-native-local-admission.json)
and [checks](../../tools/playtest/checks/sea/combat/sea-native-local-admission.json)
observed two corroy around x=6800, both explicitly non-urgent, while publication
reported `metal=1920 urgent=1920 has_urgent=false`. A failed dictionary `get`
overwrote its `&out` value despite initialization to zero. Check success and
explicitly restore zero for absent optional contact budgets; native-wave
budget accessors likewise return zero on failure. This uses existing reads,
not another enemy scan. The corrected fixture passed ordinary admission with
`enemy=1920 urgent=0`, five ships, 150 required power and a 30-second hold.
The nearby radar supplies legal identification; observer full view is not AI
knowledge. Preserve the original failures rather than treating their
early false-emergency releases as ordinary admission passes.

The [Cortex case](../../tools/playtest/cases/sea/combat/sea-native-cortex-scouts.json)
and [checks](../../tools/playtest/checks/sea/combat/sea-native-cortex-scouts.json)
exercise canonical scout ownership. The
[urgent retry case](../../tools/playtest/cases/sea/combat/sea-native-urgent-retry.json)
and [checks](../../tools/playtest/checks/sea/combat/sea-native-urgent-retry.json)
use three T2 cruisers after two genuine losses: urgent release bypassed the
active retry, targeted and destroyed the same home enemy, then cleared defense.
T1 destroyers do not emit the standoff-specific target diagnostic, so requiring
that tag from armroy was an invalid observation precondition. Fresh urgency
can clear temporarily during radar loss before reacquisition. Exclude that
early transition when binding the subsequent defense exit to the actual kill;
the kill and post-kill exit remain required. This is not a guarantee of
continuous visibility or new threat-memory policy.

**Reinforcement observation correction.** The existing
[T2 case](../../tools/playtest/cases/sea/combat/sea-native-reinforcement.json)
passed with the
[physical observer](../../tools/playtest/widgets/sea_native_reinforcement_watch.lua):
two cruisers and a battleship reached the healthy active fleet and joined
natively. The observer originally required every late hull to approach an
original T1 hull, rejecting a battleship that reached a newly arrived cruiser.
Allow a healthy late hull to serve as an anchor only after its own physical
arrival was independently observed. Keep the 768-elmo radius and native join
checks; native join logs alone never establish physical arrival. The original
failed observation remains retained. No friendly orders or reinforcement-route
shortcut were added.

**Final broader verification and provisional issue record.** The
[natural match runner](../../tools/playtest/run_full_match_performance.py)
and [economy smoke runner](../../tools/playtest/run_sea_economy_assist.py) now
accept `--engine`, retaining their previous default. With the matching final
DLL/data and `recoil_2026.09.03`, the six-minute priority-chain economy smoke
passed. This verifies shared tidal/converter construction, not natural T2
timing.

The 25-minute natural Glacial attempt stopped early on native `INV-262`:
initial commander mex construction was replaced before role setup. The
unchanged baseline reproduced the same commander ID, mex and replacement at
frame 92. Both original FAILs are retained; neither reached the combat/T2
horizon. This is the existing commander-handoff compatibility issue documented
below, not evidence of a new SEA regression. Resolve construction ownership in
[BuilderManager::AssignTask](../../src/circuit/module/BuilderManager.cpp) and
rerun both pins before claiming natural-game clearance; do not suppress the
invariant or alter unrelated commander behavior as part of this SEA repair.

The new [quiet 16-AI control](../../tools/playtest/cases/sea/combat/sea-native-cost-16.json)
and [checks](../../tools/playtest/checks/sea/combat/sea-native-cost-16.json)
use 480 cruisers, isolated allied teams and a fixed twelve-minute window.
Serialized supplied spawning delayed the last team; all sixteen must release
their thirty-ship fleet by nine minutes. The original shorter-window failure
is retained. One baseline and two candidate controls completed; two reverse
baseline attempts instead crashed during script startup before wave checks.
Those invalid samples do not complete AB/BA clearance. Their retained reports
prove access violations, but not a script call site: detailed stacks were not
retained before pruning, so do not equate them with the earlier
`StrategicSites::LandAt` crash. Preserve complete crash context and matching
baseline symbols on the next reproduction before choosing a native/script fix.
Quiet controls do not establish combat CPU, natural efficacy, FPS improvements
or network savings. The owner's live lobby stayed open; timings are contended.

One explicitly bounded `--keep-going` natural diagnostic subsequently reached
25 minutes without script errors. Its verdict remains FAIL, including the
original `INV-262` and later `INV-254` reports. All four SEA teams repeatedly
released surface waves with a nominal minimum of five. Their first releases
were at 9.94 / 11.04 / 14.46 / 16.92 minutes with 6 / 6 / 10 / 11 ships:
the preserved 150-power requirement is separate from the five-ship minimum.
Cortex recalled after five actual destructions among twelve committed hulls,
expired its retry exactly sixty seconds later, and relaunched without a
learned sixteen-ship floor. This is diagnostic behavior evidence, not a clean
regression, a win guarantee or measured natural T2 completion timing. At
25 minutes the observer counted 1,890 total units and achieved 2.95x speed;
the requested multiplier was 20x.

**Additional commander-defense observation.** The diagnostic logged `INV-254`
from 11-24 minutes: a commander waited on a seat-only defense while its own
alternative was reported ready. Trace choice freshness, seat-job ownership
and the post-grace anchor fallback in
[CommanderDefense::CheckSeatWait](../../src/circuit/control/unit/commander/CommanderDefense.cpp)
before deciding whether the readiness diagnostic is stale or the fallback
really starves. Reproduce with a buildable own light-defense rule and an
unbuildable group rule; verify placement/ownership and bounded fallback
without shortening decision cadence. No commander-defense code was changed,
and the baseline was not continued to this late horizon, so the report does
not establish a new SEA-caused defect.

For the stable 9-12-minute samples, all-AI mean CPU was 2.141 ms/frame for
the baseline and 2.169 / 2.143 for the candidates. Inclusive `sea.total` was
0.934 versus 0.949 / 0.942 ms/call. The recorded hardware, engine, power plan
and competing-engine configuration matched. Achieved speed was 6.45-7.20x,
not the requested 20x. Full-run replay AI command packets were 103,961 versus
108,596 / 105,858, with maximum MOVE queue length two; the stable window had
zero versus two / zero packets. Do not claim command reduction or performance
clearance from these partial, quiet, contended controls.

Final focused harness validation passed 44 lifecycle/settings tests, changed
Python syntax, Lua 5.1 observer syntax, AngelScript lint, field isolation and
476-member script/DLL API parity. The standard invariant and documentation
link validators still cannot run without the retired shared documentation
checkout. Keep that gap separate from the known full-suite assertion failures
and the played `INV-262` failures; none is a passing check.

Balanced enables `AssistEconomyProjects` in
[the profile](experimental_balanced/main.as), retaining one tidal and one
converter project at a time. [SEA construction](src/roles/sea/sea_build.as)
offers a free T1 constructor an existing same-faction tidal/converter project
before new nano-support/capacity/factory proposals. Existing construction, external
orders, the mex/expansion worker, T2 constructors and TECH/TACTICAL policy keep
their ownership. Productive guards are not forcibly redirected.

The native `aiBuilderMgr.SupportAssist` path joins the existing builder task
when admissible, or reuses a repair task for its unfinished frame. It retains
native build-power, solo, local-threat and assignment checks; the script also
requires reachability. Assistance does not admit another structure, reprice the
same project or relax the converter's original funding/surplus gates. The
selector runs only on new-task asks: O(P+B) over the lifecycle-maintained project
ledger and its assignees, plus native reachability/assistance queries. It adds
no per-frame census, periodic worker stealing or combat cadence change.

**Checked / Played:** balanced VM loading, targeted lint/API parity, 44
override/lifecycle tests, actual two-constructor tidal and converter work,
competing `Place` requests refused at each cap, and converter-destruction
recovery passed. Fast and rendered supplied checks passed; screenshots retain
the placement/travel evidence. The reproducible
[runner](../../tools/playtest/run_sea_economy_assist.py) deliberately supplies
capital and serial demand, disables tidal retirement only in the fixture and
finishes two structures of each type. Fast and rendered `--priority-chain`
checks also passed through the production `PriorityGrowth` function. That
variant keeps supplied helpers free until a frame exists and suppresses their
competing worker-group demand only in the fixture. Helpers are supplied inside
the unchanged 900-elmo assist radius. It is not a natural economy
or full builder-priority regression.

**Decision / retained failures:** initially placing assistance after `GroupWork`
did not reach it when funded nano-support proposals won first. The first
priority-chain run demonstrated that starvation. Assistance now precedes new
support proposals, without stealing an already assigned constructor. An
unframed project can still reject an extra native seat; there is no new runtime
wait or forced assignment to bypass that limit. A subsequent unrestricted
fixture failed its sharing/completion deadlines because constructors had
already taken support work. Both failures are retained, not replaced by the
controlled framed-project passes. The intermittent `StrategicSites::LandAt`
startup crash also recurred before constructors were supplied; it remains
unresolved.

**Observer correction:** older records asserted only a destruction request;
`destroy <id>` did not prove the target was removed. The final observer uses
the existing select-and-destroy convention and requires the target ID to
disappear before claiming destruction recovery. Corrected fast and rendered
checks passed. A retained rendered attempt with helpers initially near the
radius boundary missed completion; the final fixture supplies them closer,
without widening runtime range or relaxing its four-minute deadline.

**Timing investigation remains open:** the reported Glacial game first
completed team 6's T2 at 22.29 minutes, then completed a later yard at 25.06;
team 4 completed at 26.32. Their saves began at 10.52 and 14.54 minutes, but
expired unframed after four minutes. Logs repeatedly say the completed-support
package lacked funding; shared-sea leases then serialized later attempts.
Income/bank `TechGate ready=true` is not the stronger package-funding proof.
Assistance addresses unused construction opportunities, not those policies.
Before changing them, compare `SeaEconomy::TechSaving`, `SeaBuild::PrepareTech`
and `SeaFactories` production spending with the
[shared lease](src/systems/team/sea_tech.as). Do not claim an 18-20-minute natural
T2 result from this supplied test.

**Cost / control limits:** serial six-minute headless supplied windows were
contended by the owner's open BAR lobby. Excluding the first minute, observed
all-AI engine CPU was 0.097828 ms/frame with assistance off and 0.095626 with it
on; both achieved about 19.977x. These are observations, not improvement or
performance clearance, and precede the final priority correction: the off
control replaced several unfinished frames and
failed its six-minute completion deadline. Its original report/log is retained.
Trace frame destruction and native task/command ownership before treating that
control as a completion-time baseline. No isolated selector attribution,
natural-game timing, 16-AI, FPS or network clearance is claimed. Retired external
decision/issue/role registers remain absent; these limits stay documented here.

## Native SEA reinforcements and repair departures

Balanced enables `NativeSurfaceReinforcements` in
[the profile](experimental_balanced/main.as). Later ready surface hulls can join
the body's surviving native ATTACK fleet instead of waiting for it to disappear.
The initial wave still uses its ship, metal, power and staging gates; reinforcing
an already admitted fleet is not another independent offensive launch.

[Native waves](src/systems/sea/sea_native_waves.as) resolve an active healthy
anchor by ID, move the existing native gather through threat-aware water-route
waypoints, then transfer nearby healthy hulls to the anchor's current task.
The native `aiMilitaryMgr.SetGatherPosition(task, position)` binding only updates
a live, same-manager gather's rally; it does not promote or issue commands.
Routing, safe threat and rendezvous radius remain script levers
(`NativeSurfaceReinforceRouteSeconds`, `SquadSafeThreat`,
`NativeSurfaceReinforceRadius` in
[SEA defaults](src/settings/roles/sea.as)). Native DEFEND/ATTACK still owns orders.
The route is advisory engine-grid geometry, not a guarantee against enemies
appearing during travel. A missing safe route holds reinforcements rather than
sending a fresh isolated offensive wave.

The route belongs to one gather, is replanned no more often than the configured
interval while travelling, and is cleared after transfers or loss of the active
fleet. Each check scans only the body's recorded active fleet and the selected
reserve, not all allied units. Added anchor/waypoint work is O(B + R), where B
is the body's recorded fleet and R its selected reserve; joining-membership
guards can cost O(B * R). The ledger grows with reinforcements and removes IDs
through destruction/lifecycle observations. One route search can still visit
many grid cells; this is not a constant-time operation. Added members enter the
battle ledger once, so casualties and repair departures remain observable.

[Post-launch recall](src/helpers/math/sea_math.as) uses the configured loss share
and the absence of ready survivors, not the initial launch minimum. A single
repair departure from a five-ship fleet therefore does not recall all four
healthy ships. Genuine large losses still recall the fleet and raise its next
admission floor.

**Evidence and open limits.** The latest live game held five ready reserve hulls
(42,760 metal, about 895 power, including two flagships) behind an active fleet.
Its actual snapshot said `reserve: active wave blocks release`. It also recalled
a 14-ship wave with 13 healthy ships and no deaths, raising the next floor to 16.
These are the handover and premature-recall defects addressed here.
The live game's installed small-contact minimum was still 14, although the
current source minimum is 5; this is deployment drift, not a new math defect.
Repeated native surface scout route-owner violations and the 512 KiB diagnostic
truncation remain separate unresolved issues. Neither is repaired by this change.
The [reinforcement arena](../../tools/playtest/cases/sea/combat/sea-native-reinforcement.json)
passed fast and rendered eight-minute runs. Both cruisers and the battleship
travelled at least 1,500 elmos, rendezvoused, and joined once each within the
768-elmo radius. A hull reduced to 70% health did not recall its four healthy
companions. This exercises the repair-health floor, not a complete native
repair trip. The [casualty arena](../../tools/playtest/cases/sea/combat/sea-native-reinforcement-losses.json)
also passed: two actual losses from five hulls recalled the three survivors,
raised the next floor to seven, and returned them to the existing gather.
These fixtures lower admission power and staging waits; the casualty fixture
also isolates the script loss rule from native's separate power quota.

The native ATTACK task's power floor is deliberately unchanged: removing a
member can still abort an underpowered task. This fix removes the permanent
launch-headcount floor, not every safety-based recall. Threat-blocked travel,
complete repair trips, large fleets and the full historical naval matrix still
need separate runtime coverage.

Serial eight-minute supplied controls retained identical forces and settings.
Steady inclusive SEA policy averaged 0.266 ms/call before and 0.294 ms/call
after; all-AI engine CPU averaged 0.157 and 0.162 ms/frame. Achieved speed was
19.95x and 19.84x. Replay AI command packets for team zero were 2,375 and 1,843.
Behavior intentionally differs (one false recall before, three reinforcements
and no false recall after), so these are not exact optimization comparisons.
Both timings were contended by the owner's open BAR lobby; neither clears
16-AI cost, FPS or multiplayer traffic. No performance improvement is claimed.

One casualty-run attempt crashed during SEA startup at
[StrategicSites::LandAt](src/systems/world/strategic_sites.as), before wave logic.
The retained script stack leads through `SeaShorelines::FactoryPad`; matching
native symbols resolve to AngelScript's interpreter. A retry passed, but the
original failure remains unresolved. Next work should verify mapped/grid-size
and finite-position invariants before indexing, defer shoreline preparation
until the survey is complete, and inspect AI-local global/bytecode lifetime if
those invariants hold. Do not edit the vendored interpreter to mask the crash.
The full harness suite is also not green: existing SEA-monitor mock actions,
lane vertices, a stale backline alias and a standoff source assertion fail.
The updated recall audit, override and runner-lifecycle tests pass together.
The sea math suite also has two existing failures (tidal reclaim and squad
fallback bands), reproduced with the unchanged baseline policy; they are not
silently treated as a pass.

## TECH post-fusion anti-nuke priority

In `experimental_balanced`, a T2 constructor now gets a dedicated anti-nuke
attempt immediately after a fusion or advanced fusion physically completes.
This row precedes floating reactor, converter and turret growth, while retaining
the existing 80 M/s and 3,000 E/s gates, income-scaled count target, anti-nuke
cooldown, and normal placement checks. A queued or unfinished fusion does not
trigger it.

## SEA stable production and staging (experimental_balanced)

TACTICAL's donated sea constructors use the SEA placement layer rather than
generic builder placement. `SeaLayout` may run as a placement-only consumer for
TACTICAL: shipyards receive persistent naval berths and exit reservations,
while naval converters, fusions, tidals and shipyard nanos use SEA economy
patches. Once TACTICAL owns a sea constructor and commits the seeded shipyard,
the naval branch becomes a full SEA policy consumer: SEA controls its naval
builders, shipyard production, economy, recovery, expansion, invasion, squads
and combat while TACTICAL retains its land/hover policy. The committed
hybrid is persisted. The roster keeps the TACTICAL role and appends a naval
capability flag after the mex claim for fleet coordination and lane assignment.
A default/native naval task is also replaced
with a SEA reserved task; if no legal blueprint can be claimed, the unreserved
task is rejected so a naval footprint cannot consume a land factory's reserved
space.

The balanced profile remains on local SEA squads (`JointFleet` is false). The
naval distributed lanes use lateral seat spacing and multi-spot mex clusters,
so wide maps spread fleets across channels instead of collapsing every SEA
player onto the same short route around an isolated mex. The
post-T2 T1 submarine stream waits until the faction has two completed naval
fusions, not merely two queued/frame orders. Before that gate, T1 shipyards
continue the ordinary queue-aware surface composition after scouts, emergency
counters, constructors and recovery demand.
The first T2 shipyard is a home-harbor build, not a forward-harbor build. It
may search any same-water home facing without satisfying the later-yard
`ForwardSite` gate; Team 11's home berth was repeatedly rejected by that
forward-only rule even after economy and tech readiness. Threat, reach,
footprint/exit geometry, reservations and funding still apply. The focused
natural Glacial transition started T2 at 11.0 minutes and completed the yard at
14.6 minutes with no SEA invariant.
Balanced rolls a persisted 30% opener when its first T1 shipyard asks for work.
If selected, that yard queues five faction scout boats before the first
construction ship. The ordinary scout cap remains four after the opener, so
five is a one-time opening exception rather than a new standing target.

Surface squads cache one naval route per connected water body from the active
harbor to the nearest enemy start with a reachable water endpoint on that
body. Reinforcements gather one quarter of the way along this route (halfway
between harbor and the route midpoint), unless current threat covers that
point or the approach to it. In that case the muster point walks backward in
5% route steps to the nearest clear point, as far as 5% from the harbor. The
desired stage remains unchanged, so the fleet returns to it when the enemy
leaves. A spread regroup uses the same threat-cleared rear stage before the
squad crosses the route midpoint. A winning squad then advances its
muster/regroup point in 5% route steps, only after that line has been held for
30 seconds and the lead is at least 6% farther along. The line stops at 85% of
the route, so reinforcements do not keep returning to the old rear quarter.
Ordinary resistance no longer aborts or dissolves an attacking fleet. A
three-second local outmatch enters a persistent pressure state: the joined
fleet moves one bounded tactical band behind its current route position
(5%, clamped to 500-800 elmos), closes up there, and keeps firing at targets
inside each hull's weapon range. It holds for 15 seconds and resumes only
after the local pressure clears and 90% of the live fleet is compact. A
20-second cooldown prevents one enemy contact from forcing repeated backward
steps. If no safe same-water rear point is available, the fleet holds its
current position instead of returning to the harbor. Live fleet membership
is tracked separately from ready combatants, so ships in native repair
retreat do not count as destroyed and cannot trigger a fleet-wide casualty
fallback in that compatibility scripted-squad path. This is not clearance for
the balanced native-wave path; see the live Glacial review above.
Gather routes are refreshed every 15 seconds while a cohort remains outside
the 900-elmo rally disc. A live route task with the right stored destination
can therefore no longer remain permanently stalled after a rejected/idle
command; the refresh reconstructs the path from the cohort's current position.
Once a non-attacking squad has its required ships at the rally, an uncontested
sector advances the gather stage 5% after a 30-second hold. If the currently
observed sector force outweighs the gathered fleet, the stage moves back 10%,
the rally re-arms for 30 seconds, and normal launch waits. A weapon-range enemy
contact at the rally still receives a priority target and the fleet moves to
its normal standoff point rather than sitting inert at the muster marker.
Nearby allied SEA squads still publish status for diagnostics, but rally
stage, release and fallback are independent. Close allies do not wait for one
another's handshake or adopt the same muster percentage.
Failsafe: after game minute 15 and 30 seconds at the current gather stage, 20 or more eligible
surface combat ships that have never passed that stage commit a one-way
breakout. Every current and later-ready surface combat cohort joins the shared
fleet, moves to its assigned enemy base without squad/pursuit/repair retreat,
and stops only for enemy shipyards. Other hulls, mobile combat ships and
non-yard structures are not priority targets in this mode. Every fresh normal
or forced release raises that connected body's next failsafe threshold by
five ships (20, 25, 30, ...).
The opposing endpoint split also owns non-surface work. Combat submarines and
scouts ignore contacts outside their SEA endpoint sector, scout raid groups
stop crossing into another seat's target, and recovery subs accept only repair,
reclaim or resurrection work in their own sector. Urgent home-defense contacts
remain an explicit cross-lane exception.
Strategic SEA lane interiors and fleet transit legs are projected 300 elmos
offshore from dry land. Harbor mouths and live-contact/landing endpoints remain
fixed for actual access and combat, while rally, stage, published lane and
between-target waypoints use the connected water body with the clearance.
After that point-by-point shore correction, the lane is line-of-sight thinned:
a span is removed only when every 64-elmo sample remains passable naval water
in the same body. SEA lanes use no lateral percentile force or mex attraction: their assigned
enemy endpoint remains owned, while strategic routing is the shortest legal
connected-water path with a deep-water tie-break. The SEA
normalizer looks up to 48 samples ahead (land lanes are unchanged), while every
collapsed span still has to pass the full 64-elmo water line check. Both the
published lane and SEA fleet route legs use this bounded simplification.
Open-water SEA lanes keep a small 128-elmo shore clearance. A rock-free
section therefore remains straight; detours begin at
the obstruction instead of being displaced hundreds of elmos across open sea.
After the bounded simplification, NAVAL routes pass through every retained
waypoint with a six-sample Catmull-style curve. Every curved segment is
revalidated as naval water; any unsafe curve falls back to the original
straight segment instead of crossing land or a different sea.
NAVAL distributed search also applies a bounded shallow-water penalty: deep
middle-sea crossings win over long shelf detours, while a shallow-only connected
route remains legal rather than becoming unreachable.
The balanced launch metal gate is 105% of the largest recently remembered
enemy naval force on that water body.
SEA lanes are ownership lanes, not free roaming bands. Normal target scoring
prefers the own endpoint, then permits the immediately adjacent lane
(`FleetHelpAdjacentLanes = 1`) for a live ally request or local defense.
Home-defense candidates are ranked by lane distance before metal, so a
neighbor's larger contact cannot replace an own-lane threat; an edge lane has
only one possible neighbor. Urgent home defense remains the explicit override
to normal target ownership. Surface hovers receive a target-priority lift, and
balanced gun hulls stand at local parity plus a modest margin while torpedo-only
and hover-blind hulls retain their existing cannot-engage/evade rules.
The current native packet path publishes the assigned lane, visible opponent
team, and lane-local enemy metal in the v6 `sea-wave` summary. A packet may leave
for one adjacent lane only when its own lane is clear and the recipient plus
the donor's available share meets the combined-attack gate. The donor keeps a
bounded 60-second joint lease, while the recipient stays at rally for a pending
reinforcement and counts its metal only after the donor reaches the recipient
fleet. Radar-only contacts keep team `-1`; they contribute threat but never
invent an opponent identity.
Fast-assault packets are not eligible for that diversion until their current
fleet has reached the normal task-force radius of its own enemy endpoint.
Squad power, ship count and metal exclude any hull already in native retreat
and any hull below `ForwardRepairHealth`. Those ships retain normal repair
task ownership; the launch waits for healthy replacements instead of treating
an inert repair hold as combat strength.
Recovery subs keep one live repair, reclaim or resurrection task until native
completion. Idle selection is staggered across five-second per-sub scans rather
than re-scanning every friendly unit and wreck for every sub on one shared
two-second tick. This removes late-game recovery search/task churn while
preserving repair response at the fleet regroup point.
Each SEA squad also watches the starts of allied SEA players within the same
connected water body. A live armed enemy inside an allied harbor danger zone
detaches half of that squad's ready hulls to the contact, bypassing its normal
sector and shared-target waypoint only for that defense. The detachment keeps
its serial-selected membership while the contact remains in the zone, and the
rest of the fleet continues its previous mission. Once the threat leaves the
danger zone, the defenders return to the normal squad rally/release rules.
`experimental_balanced` now uses RR04's native ownership model for ordinary
surface combat. Compatible naval hulls remain in native DEFEND/ATTACK squads:
one squad travel path, the slowest member's speed, range-class attack positions,
native merge/regroup, and reachable-group strength refusal. Scripted
`SeaOperations` cohorts do not capture these units into `CRouteTask` movement.
The shared squad logic can therefore accommodate mixed destroyer/frigate fleets
without per-hull strategic endpoints or pressure-route ownership.
This is gated by `NativeSurfaceCombat`; the old scripted cohort path remains
available to other profiles and for rollback. Submarines, scouts, AA/jammer/
anti-nuke escorts, recovery and carrier-controlled units remain specialist
owners. A 30-second diagnostic reports native ATTACK/DEFEND/route counts and
mixed-hull native tasks.
Before release, each SEA commander computes a shortest-legal assignment from
the allied SEA starts to the opposing naval starts. The finite gather carries
that selected water endpoint and its sector radius into the promoted native
ATTACK task. Native target selection then ignores contacts outside the assigned
side, and with no visible target it routes toward that own enemy coast instead
of choosing a global front. Native ATTACK keeps the battlefield water route
cached and reissues bounded FIGHT waypoints every three seconds, so a released
fleet continues creeping when the enemy-target id is `-1` while still engaging
contacts it meets. Focused attack tasks do not merge with another coast's
attack task.
The `sealanes` widget publication uses that same native assignment and
shortest legal naval route. Its contact marker is also restricted to the
assigned sector, so the GUI cannot display a cross-map lane while the fleet
is focused on the short opposing coast.
The strategic NAVAL route uses the distributed-water solver's metal-cluster
resource weighting. It therefore bends through the economy's actual contested
metal chain where that remains passable in the assigned body, instead of only
following a geometric corridor centre. Enemy mobile ships still win immediate
engagement, but between contacts the fleet advances and stages around mex
control; the lane is an economic contest path, not a straight kill line.
While it waits for enough ships/metal, the native finite wave gathers on the
assigned legal naval route at 25% of harbor-to-enemy-coast distance: halfway
between the shipyard and the strategic midline. If that point is threatened,
the rally walks rearward in 5% steps and uses the yard only when no safer
forward staging point exists. Ordinary combat hulls use profile `standoff`
fractions (95% in balanced) while either gathering or attacking: movement is
an independent MOVE command at each hull's firing ring and BAR `SET_TARGET` is the
only enemy-unit target order. Once a hull enters range it keeps one target while
that target remains shootable; a dead or out-of-range target is replaced by the
highest-metal eligible nearby unit. A nearby contact therefore kites with the fleet
instead of pinning the ship in an ATTACK order or leaving the rally inert.
Balanced native surface combat also uses a finite native gather per connected
water body before each ordinary wave. New destroyers/frigates join that gather
instead of immediately reinforcing an existing ATTACK task. The gather sums
live ready metal and releases only when it reaches 105% of the currently
remembered enemy naval metal for that body and contains at least 5 ready
ships and 150 aggregate combat power. The normal combat release selects at
least one adjacent-lane reinforcement path before a severe local disadvantage
returns the fleet to its rear rally. After the three-second confirmation, an
outmatched wave stops attacking, requests nearby help and rebuilds at the
gather gate; it does not hold a forward kite point while understrength. The
remembered body total remains authoritative during short fog/LOS gaps, so an
enemy that moves out of local sight cannot trigger a tiny replacement wave.
most 30 ordinary surface hulls, preserving a mixed definition spread and a
live flagship; additional ready hulls remain a forward reserve while that
wave is active. A completed selection holds for 30 seconds with a strong
metal/power margin, or 45 seconds near parity, before its identity-checked
subset is promoted. Urgent contacts near a friendly SEA start retain a
separate three-ship defense release, including during a temporary strength retry.
A released wave remains owned by SEA admission
policy: actual destruction of 40% of the committed members recalls surviving
healthy ATTACK members to the next gather. Repair, reduced health and task
departure alone are not destruction. A native task ending with survivors closes
the recorded battle without casualty escalation. For 60 simulation seconds after
a genuine failure, ordinary release requires 105% of that failed commitment's
effective metal and power, in addition to normal admission. The waiting state
expires this retry and later failures replace, rather than stack, its reference.
A 120-second timeout can release a valid full-strength wave only when no
reliable enemy metal is currently known; it cannot bypass a known deficit,
power floor or temporary strength retry, or turn damaged survivors into an attack
wave. Urgent home defense bypasses the temporary retry while retaining its
existing current-threat and minimum-ship checks.
`ReleaseGather` promotes only the selected stable unit IDs; the native
CAttackTask owns all movement after release and excess units stay in the next
gather instead of trickling into the fight. The previous scripted
pressure/cohort path remains compatibility only and is not used for balanced
native waves.
When the compatibility scripted squad regroups, holds under pressure or takes a tactical step, repair-role recovery subs move to that
same safe hold on their own single-point route. They still prefer native repair
jobs every update, so hulls that arrive at the retreat point are repaired there
rather than being left exposed at the front or at an unrelated old position.
The completed home T1 shipyard is the SEA economy anchor. Later forward
berths may receive factories and their own reserved pads, but their existence
no longer relocates the main tidal/converter/fusion economy away from the
opening base. Caretaker admission also keeps the actual primary T1 yard ahead
of other yards until its product-speed target is met; only then do forward
yards win support allocation.
The route is rebuilt only when the active harbor changes, while native tasks
continue to own legal movement and command dispatch.

On maps with multiple SEA seats, balanced also ranks allied SEA starts and the
opposing map spots marked as SEA along the team axis. Each seat gets a distinct
opposing endpoint, and observed naval contacts remain with the endpoint they
are nearest while that sector has an active contact. A home-water emergency
overrides the partition. With no local contact, search routes to that seat's
own endpoint through the native naval graph, which prevents Tropical
Assault's two SEA AIs from collapsing onto one inland/shore route.
Once an opposing endpoint is assigned, staging and forward attack transit use
the distributed `CoverageLanes` naval route rather than a raw point-to-point
water search. This keeps each SEA seat on its outer coastal side where terrain
permits, while the route planner's resource weighting can follow mex-bearing
segments. Direct native routing remains the fallback for unavailable lanes or
backward regrouping.

On the first current enemy submarine contact in a connected water body, a
completed T2 shipyard switches to a dedicated assault-sub response: at least
three fast hunter subs, or two for every enemy sub if that is larger. Armada
uses Barracuda, Cortex Predator, and Legion Architeuthis. Live plus pending
local counters are queue-aware. Balanced's native surface fleet remains native,
but the scripted submarine-only operations loop still assigns these cohorts:
visible enemy submarines bypass shore-sector ownership, release incomplete
hunter packets immediately, and publish a shared nearby target so available
hunter cohorts swarm it. Dead, vanished and remembered-only contacts do not
extend the response. The existing target rank still prefers enemy submarines
without limiting hunters to ASW-only targets.
All combat submarines on one connected water body are members of a persistent
submarine squad, separate from the native surface fleet. The squad selects one
current enemy-submarine target for every submarine cohort, reports its own
strength and goal, and lets the cohorts react without waiting for the surface
squad's gather, fallback or regroup state. `Handles()` is the admission boundary:
construction and resurrection submarines never join the combat submarine squad.

SEA lanes prioritize dedicated enemy SEA start locations on maps that define
them. Assignment is independent of native surface-wave or scripted fleet state,
so RR04 surface fleets do not fall back to the nearest water-overlapping start.
SEA seats are stable and distinct: ordered along the lane axis, they take
mirror-opposite enemy SEA endpoints. This preserves the seat split while
allowing a fleet's tactical lane to be shaped toward its assigned base; maps
without dedicated enemy SEA starts retain the existing nearest-water fallback.

Balanced surface combat ships use an 80% weapon-range stand-off ring. Native
naval movement approaches with MOVE, acquires a target in weapon range through
SET_TARGET, and kites to roughly 80% instead of closing to the prior 95%. This
covers Armada and Cortex combat ships plus Legion's T1 and T2 combat surface
hulls. Submarines and non-combat utility/escort vessels remain unchanged.

A balanced native surface squad with more than 30 committed combat ships
remains on the attack until destroyed members exceed 50% of its committed
fleet, then enters the normal casualty recovery/regroup path. At 30 ships or
below, the established 75% loss trigger remains in force. The threshold and
large-fleet loss share are script levers, not C++ policy constants.

Capital surface production now maintains a three-cruiser/one-battleship core.
Balanced T2 fleets may build five battleships, with a flagship gated behind
10 completed cruisers, 2 completed battleships and 8,000 fleet metal. The
active RR04 fleet-plan path evaluates this gate before the ordinary
cruiser/missile/battleship cycle, so weighted late production cannot starve it.
Water control and the 1.25x anti-submarine cover gate still apply. Before a
packet containing any T2 combat hull joins the main
surface squad, that packet must contain at least three T2 cruisers and one
battleship. T1-only packets retain the normal squad admission rules.

Local firing-range contact overrides the normal DEFEND metal wait. A packet may
still wait when a stronger force is visible far away, but once any compatible
enemy is inside a member's actual surface/water weapon range, the packet
promotes and fights at its configured stand-off ring instead of remaining
stationary in DEFEND. The same rule prevents active fleets from opening a
maintenance regroup while an enemy is already in range.

Surface regrouping now reacts to incoming fire instead of completing a
move-only order passively. If a regrouping hull can shoot the attacker it keeps
the regroup route but independently targets the attacker; if damage arrives
from outside its own weapon range, the whole squad enters pressure and backs
up together. Regroup release uses connected 100-elmo ship neighborhoods:
reinforcements may chain through any overlapping group member, but disconnected
two-ship pockets do not count as one assembled fleet.

Balanced SEA selects the highest-metal mobile enemy inside its actual firing
range before using the normal distance/objective score. Home-defense urgency
and submarine role rank still win over value. Legion's torpedo-only assault
frigates now use their water-weapon range against surfaced ships and enter the
same `SetNavalTarget` path as Armada/Cortex hulls.

The SEA diagnostics remember each observed enemy hull by its stable unit ID.
Only its latest naval metal, submarine flag and last-seen frame are retained;
records expire after 90 seconds without a re-sight. The widget therefore
reports "remembered" enemy metal instead of a fresh sonar count that can spike
when one scout blinks. No remembered enemy position is used for firing.

Stable local SEA squads exchange compact status summaries every two seconds.
The summary is advisory: the monitor may show nearby allied ships, power and
metal, but it does not satisfy another commander's five-ship, power or 105%
enemy-metal gates. Each commander releases, chooses targets, advances and
falls back independently on its assigned lane.

An outmatched commander can publish a bounded `sea-help` request containing
body, position, target and enemy metal. A nearby ally with a local fight
endpoint may answer by temporarily detaching half of its ready surface fleet
to that request; otherwise it keeps its own target and rally. This is explicit
assistance, not a launch or target handshake. Urgent home-defense contacts
remain an immediate exception to lane selection.

Within one commander's squad, the fleet remains target-linked internally: the
local lead selects once and local hull cohorts filter to that target.
Within a shared target set, balanced surface combat first chooses the highest
metal enemy currently inside the ship's weapon reach, then works down the value
order. Route movement uses MOVE-only traversal plus a separate naval
task target; no committed surface ship is issued an engine ATTACK command.
Submarines use the inverse contract: their live torpedo target is issued as a
direct engine ATTACK-to-unit command, because SET_TARGET alone does not provide
the forward-cone maneuver they need. Patrol, withdrawal and repair transit stay
MOVE-only.
Damaged naval ships search a 7x7 contact-cell envelope for a forward repair
hold, so long-ranged cruisers/artillery two or three cells away still force the
damaged ship to keep withdrawing to a clear point while repair help approaches.
The hold includes an additional lead-distance margin, so a pursuing enemy must
consume that headroom before the ship stops again rather than pinning it at the
instant it reaches minimum weapon clearance.

Joined surface combat converges on one shared local attack point instead of
forming several independently offset squad destinations. The route remains
water-clear and may use up to four checked navigation legs; if four legs cannot
represent the route safely, the full native path is retained. This changes the
movement destination, not firing authority. Submarines retain their multi-lane
and fireline routing. Fleet AA boats are escort-only and are excluded from both
our squad attack power and the remembered enemy combat-metal calculation.

Balanced T2 maintains three construction subs for economy scaling. Continuous
T2 economy alternates naval fusions and advanced floating converters. Each
module lays out two rows of advanced converters, a 3x3 naval caretaker grid,
and a naval fusion bank, sized from each faction's building footprints.
The fusion bank has four rows for Armada and two for Cortex and Legion.
The planner tries both axes behind the harbor and adds the next module beside
the last one on demand. If the full module cannot fit, the compact 2x2
caretaker and single-fusion layout remains available. Once at
least one fusion is complete, an unfunded next fusion/converter may retire
completed tidals for their metal. At most two tidal reclaims run together, the
remaining energy income must cover pull by 1.15x, and pending refunds must fit
metal storage. The closest reachable completed tidal is reclaimed first. Its
persistent layout slot is released, and the named `sea.tidal.retired` phase
blocks every later SEA tidal-placement path from replacing it.
The release also matches a reservation to the completed tidal's exact position,
so a consumed slot is freed even if the native reservation no longer retains
its unit handle. As soon as the first naval fusion finishes, every remaining
empty tidal reservation is released in one pass because SEA will not enqueue
more tidals after that point.
The T2 template planner also uses this retirement path for space. When an
exact candidate rectangle is blocked by completed tidals, only overlapping
tidals are reclaimed, the candidate is remembered, and the same site is
retried after they disappear. Space-driven retirement deliberately skips the
funding and energy-margin gate; no more than two concurrent tidal reclaims run,
so refunded metal may temporarily float. It never bypasses the
completed-fusion requirement: queued, unfinished or cancelled fusion frames do
not unlock tidal reclamation.
Converter admission uses the live UnitDef energy draw: one T1 naval converter
needs a full 70 E/s of surplus and one advanced naval converter needs a full
600 E/s (10.3 M/s at 0% bonus). A 69-or-599-E/s shortfall is not rounded up
or admitted. The 100 E/s reserve remains outside capacity, so conversion
approaches all usable surplus without taking production energy or allowing a
partial converter to overflow the budget. Small fallback patches now use
near-square grids (including 3x2 tidal and 2x2 converter packs) rather than
six-unit tidal lines. The supplied mature-tidal fixture completed an advanced
converter at 7.5 minutes and a fusion at 13.1 minutes; at 10 minutes it held
2,570 E/s conversion capacity against 2,530 E/s actual use (about 98.4% use),
with no script or invariant failures.
Standing T1 shipyards get the first funded caretaker asks. Their pre-reserved
support patches are selected before repeatable T1/T2 converter, energy or
fusion growth, and any unmet T1-yard support outranks T2-yard support. The
normal live two-resource funding gate remains, so an unaffordable pad falls
through to useful economy instead of deadlocking the builder.
Before T2, the regular composition waits for six screen/heavy surface hulls
before selecting a submarine and lowers the T1 submarine ratio to one twelfth
of the surface core (0.25:2:1). Actual enemy submarine coverage still enters
the immediate counter path. Post-T2 assault/T1 stream production is unchanged.
Combat submarines also use the same three-ship ATTACK minimum and home regroup
lease as surface hulls, so one or two subs do not raid alone. A Supreme arena
observed the two-sub ATTACK holding, then one native ATTACK task containing
three subs after the third arrived.
The first T2 shipyard berth is anchored from the completed primary T1 yard and
its bounded search is restricted to `TechHomeHarborRadius`. Stale forward or
invalid saved plans (including `(0,0)`) are rebased before support/funding;
later overflow yards retain the forward-harbor rules.
Balanced caps true flagships at 10 per SEA AI. The existing cruiser,
battleship, fleet-metal, water-control and submarine-safety admission gates
remain unchanged. Each finished flagship is the surface squad lead and reserves
one anti-nuke ship (in addition to the base guard), one jammer, and five T2 AA
boats. Flagships, jammers, and each five-boat AA packet use separate cohorts;
the packet follows its assigned capital instead of drifting to whichever
ordinary hull has the highest local metal.
Legion's roster includes both capital classes: `leganavyflagship` remains the
close brawler lead, while `leganavyartyship` is the long-range flagship. Both
receive the same lead/escort ownership while retaining their own weapon-range
standoff.
Surface `SET_TARGET` remains persistent while a route moves: it is removed only
when the target dies, becomes invalid, or the shared squad deliberately changes
target. An engaged mobile enemy inside the normal firing band can therefore be
worked while the joined fleet follows the common waypoint. The movement is
still ordinary same-water MOVE, not engine ATTACK/chase.
There is only one live surface member set per connected body. Cohorts remain
per-hull firing policy, but newly arrived ready ships and older gathered ships
are added together to the existing joined fleet on the next census. The first
fresh launch still requires five ready ships; once that fleet is active, an
arrival batch joins it immediately rather than waiting to form a separate
five-ship wave, provided the shared fleet still clears its power and 105%
remembered-metal gates.
The long-range navigation contact and the priority-fire target are separate:
surface cohorts may route toward a distant enemy, but `SET_TARGET` is only
issued once that live contact is inside the hull's actual firing range. It is
cleared when the contact leaves range, is lost, or the squad changes target.
The underwater gantry now mixes its faction T3 assault bots with the matching
T3 hover tank (Armada Lun, Cortex Sokol, Legion hovertank). It targets roughly
one hover for every three amphibious assault units, skipping a hover when the
effective factory edge or availability does not permit it.

Verification for this follow-up: AngelScript lint and source/API checks pass;
the deployed stable script/DLL pair also has zero API findings. Helper runtime,
the supplied arenas, rendered staging, and serial cost comparison remain
pending because the benchmark checkout and an AngelScript/C++ test compiler
are unavailable in this environment.

## SEA squads (pending transfer to decisions.md / known-issues.md)

The shared documentation checkout here lacks `decisions.md` and
`known-issues.md`; move this record there when it is available.

**Decision.** `experimental_balanced` keeps ordinary surface combat in native
CircuitAI DEFEND/ATTACK squads, matching RR04's ownership model. A
balanced-only `NativeSurfaceCombat` lever excludes those units from
`SeaOperations` cohort census and prevents their transfer into scripted
`CRouteTask`s. The native squad already supplies mixed-hull travel, slowest-unit
speed, merge, spread regroup, range-class attack placement and reachable-group
safety. SMRTBARb retains production, submarines, scouts, recovery, AA/jammer/
anti-nuke escort and carrier policy outside that movement owner. Siege-tagged
destroyers and other ordinary combat hulls remain native; the tag alone is not
treated as a separate strategic movement owner.

The older `SeaSquads`/pressure system remains behind `NativeSurfaceCombat=false`
for compatibility and rollback, but it is not the balanced surface owner.
Rejected: copying RR04's entire SEA script/config, replacing the SMRT native DLL
with RR04, and retaining a second scripted MOVE owner alongside native squads.

**Verification.** Built; API parity 0 findings; the previous
`sea-squad-hold-launch` and full-fallback arenas passed. The pressure redesign
replaces that fallback assertion with a bounded-step audit and still requires
a fresh rendered game. Four 25-minute Glacial Gap 2v2 games against RR04 (2 seeds,
deployed build vs this build, contended by a live BAR session) were all lost;
this build lost less by minute 15 but RR04 fielded 3-5x the naval metal.

**Known issues.**
- Two allied SMRTBARb SEA AIs keep separate squads; neither reaches the quota
  alone, so in those games neither launched. Pooling needs a safety contract
  for allied commitment.
- SEA economy: team 0 metal income fell from +18/s (minute 10) to +10/s
  (minute 15) against RR04; production, not grouping, decided those games.
- `GetReachableGroupThreat` returned 0-30 for ships even beside known enemy
  fleets (likely k-means group centres outside the naval area); the metal gate
  covers identified hulls only, because unidentified surface radar blips are
  not SEA contacts (`CBattleAnalysis::GetSeaForceCount`).
- Arena damage events do not reach the observer widget, so damage-based
  acceptance (`destroyed_units`) cannot pass; the squad checks use deaths.

## Main surface fleets (experimental_balanced)

SEA and Tactical naval packets compare local combat metal within `TaskForceRadius`.
Equal value permits combat; inferior groups withdraw, including during DEFEND.
Unseen damage totaling 15% of one ship's maximum HP or 10% of the local
fleet's maximum HP over three seconds triggers a local
escape with a regroup lock. The independent opening rush and submarines are
outside this policy. Standoff hulls aim with SET_TARGET at 90% usable range.
A valid current-task MOVE stays until within 20 elmos, except for escape,
invalid destinations, first contact, emergency kiting or a stationary stall.
Promotion invalidates old rally legs. Connected reinforcements can transfer
together without waiting for stragglers.

On the same water body, fleets with goals within `JointObjectiveRadius` (2200)
exchange `sea-stage` readiness at a shared rally. After `JointMeetSeconds`
(60) they revert to solo odds. Only recently reported `sea-crew` IDs physically
at the fight contribute allied metal. The Glacial Gap cases `surface-odds`
and `surface-pair` exercise withdrawal, reinforcement and paired release.

## SEA casualty recovery (experimental_balanced)

**Decision.** The active RR04-style native surface owner now opts native
DEFEND/ATTACK squad tasks into a casualty-only recovery latch. Task transfers
to repair, retreat or another owner do not count as losses. A fleet enters
recovery only when explicit fleet-wide destructions exceed 75% of its committed
baseline. The remaining hulls move to a reachable rendezvous selected from live
hull positions and every replacement joins that same recovery state. Replacement
DEFEND/ATTACK tasks can join it, but the fleet does not resume combat until every
live hull has another fleet hull within 100 elmos and their count is 110% of the
original committed ship count. This is a member-count
threshold: 16 lost from 20 triggers recovery, exactly 15 does not, and a
20-ship commitment resumes at 22 ships.
On release, the complete validated member set is transferred into one surviving
native ATTACK task before the latch clears. The next target query therefore
advances one 14-ship task instead of letting each replacement DEFEND task
depart independently. If the first home coordinate is inland, the SEA script
snaps it to the nearest point on the fleet's connected water body.

Outside casualty recovery, RR04-style SEA reconciles native surface tasks once
per second by connected water body. All combat-surface ships join the largest
live DEFEND/ATTACK task; tie-breaking selects the stable lowest member ID.
Recovered retreaters join after reaching the configured forward-repair health,
while damaged retreaters, player-controlled units and externally controlled
carriers remain with their current owner. This closes both task-specialist
singletons (including fleet AA) and healthy ships stranded in an old task after
the squad around them leaves.

Balanced SEA also applies two static-defence rules. RR04 scouts do not target
immobile naval weapons, and every proposed scout endpoint/path point is
rejected inside an observed static naval weapon range plus 256 elmos. An
ATTACK squad stays at home below three live ships. For an immobile target, a
hull with a 128-elmo range advantage may engage as outranger; a shorter-ranged
force holds outside the static and consolidates seven same-home surface hulls
across DEFEND/ATTACK tasks before entering.

The natural SEA opening is serialized: the commander claims at most four
completed or active nearby mex spots, then completes three opening tidals, then
starts the T1 shipyard, then starts a floating radar. Existing mex work is
remembered when a game resumes so native startup work cannot make a fifth claim.
Premature unstarted yard tasks are cancelled while the mex/tidal phase is open;
AA, anti-nuke and scout ships retain their specialist guard/scout tasks rather
than being absorbed into the combat fleet.

Balanced RR04 surface combat now admits fresh ordinary hulls through one
five-ship (minimum `SquadMinShips`) gather packet per connected water body.
The packet releases only after every hull has a neighbour within
`SquadReleaseCohesionRadius`. It always joins the active main task, including
when the new packet is larger; production never pulls an attacking fleet home
or replaces its mission. A spread ATTACK task is regrouped only when observed
local enemy metal exceeds the fleet's remaining metal. With no local opposing
force, or after winning one, it keeps advancing while newly completed hulls are
transferred into it. This comparison reads only the current sea-force census
inside the task force radius. A current allied scout report can intentionally
hold the fleet until its local power is sufficient; remembered, vanished and
destroyed hulls cannot accumulate as a game-long enemy army. The minimum attack
count is an admission gate: a DEFEND
gather waits for it before launch, but an already-attacking fleet does not stop
when losses put it below that floor. True casualty recovery remains separate.
After a normal main-fleet release, `SquadWaveGrowth=2` raises the next
regrouped attack's requirement by two live hulls, so repeated attacks do not
reuse the same fleet size while production has been reinforcing it.
Any incomplete fleet packet is exempt from the admission count while an
observed enemy is within the home harbor or the ships' local task-force radius:
one or more available hulls may release immediately to defend after the
one-second harbor-release debounce, which lets units created in the same
callback batch join one packet. Main-fleet hulls resume their normal attack
mission after the next complete attack packet; they first hold at the 20% lane
rally and cannot trickle out as one- and two-ship ATTACK tasks. The opening
light-assault gather instead withdraws to its home rally after the contact
disappears.
Normal main-fleet attacks use a persistent per-water wave count. The first
wave uses `SquadMinShips`; every later wave requires the actual number committed
by the previous normal attack plus `SquadWaveGrowth` (2 in
`experimental_balanced`). Emergency defense and maintenance regroup do not
replace that history. Survivors from a health or harbor fallback are reserved
into the next packet, so an 11-ship wave that fell back requires 13 ships
before its next attack, and a 3-ship emergency defense waits for 5 before it
becomes an offensive wave.
Main-fleet emergency ATTACK tasks remain in the authorization census so their
harbor-defense flag is cleared when the threat expires; the task then remains
in rally rearm ownership until the next complete packet absorbs it.
Once SEA has reached T2, each normal attack packet keeps a per-water frontline
core. The first packet needs two completed direct-combat T2 hulls
(cruiser/destroyer, anti-swarm, battleship or flagship); every later normal
packet needs the previous packet's actual frontline count plus two. The count
is persisted through packet deletion and save/load and does not reset when the
prior wave is lost. Emergency harbor defense and recovery maintenance remain
exempt because they are not new attack waves. Direct fleet consolidation leaves
phase-zero/phase-one packet members alone, so cheap T1 arrivals cannot bypass
the admission gate.
Released native main fleets also evaluate one combat-local average-health value
per task. The sample is anchored on the nearest live enemy contact, or on the
member most advanced toward the assigned enemy goal when contact is absent.
Only members inside the configured fleet-screen radius enter the average, so
reinforcements still at the rear cannot raise it. Below 60% the ATTACK task
stops accepting the offensive objective and regroups at that body's persisted
20% lane rally, using a 70% resume threshold to avoid oscillation. Home-harbor
emergencies still take precedence; individual repair/retreat owners remain
responsible for damaged hulls while the surviving task holds the fallback
point.
T2 submarine combat can form stable 4+1 battle groups. Four faction fast
assault subs (`armsubk`, `corshark`, or `leganavybattlesub`) screen one
long-range sub (`armserp`, `corssub`, or `leganavyheavysub`). Both cohorts
prefer the complete 4+1 pair, the rear sub inherits the screen's target, and
its route stays behind the fast line at its own firing range. Incomplete T2
cohorts continue toward the assigned offensive lane instead of reverting to a
defensive shore hold. Balanced also opts T1 and other untargeted submarines
into that offensive lane search; home threats and in-range contacts still take
precedence. Other profiles retain the legacy perimeter hold. Production adds
one rear sub for each completed set of four fast subs.
Cheap Legion drone definitions (`legdrone`, `legheavydrone`, and
`legheavydronesmall`) do not add to SEA's T2 air-response cost. They can still
be handled by normal combat, but they cannot keep the T2 yard replacing combat
hulls with additional anti-air ships.
Commissioned T2 naval AA is owned by the same finite packet/main-fleet task as
the surface line, including the first opening AA ships. It no longer falls
through to an independent default AA task that can wander away before a
flagship exists.
Legion's hover-blind `legnavyfrigate` stays at the fleet's lane rally while an
armed hover is in reach unless at least one `legnavydestro` or two
`legnavyscout` units per frigate are nearby. Support is counted from live units
on the same connected water body inside the screen radius; global fleet counts
cannot make an isolated frigate fight a hover.
Missile cruisers are artillery, not frontline T2. Every SEA production path
requires ten completed frontline T2 combat hulls before it may admit a missile
ship. Pending/building hulls, submarines, AA, radar/jammer and anti-nuke ships
do not satisfy that gate.
Fast assault submarines are urgent anti-sub counters, not the default T2 bulk
fleet. Their response starts at three hulls; every additional assault sub above
that floor requires two completed frontline T2 surface ships. A large enemy
submarine count therefore expands the request, but cannot make the T2 yard
produce an unbounded run of assault submarines while its surface core is
missing.
Home-defense state is now distinct from an ordinary contact beside the moving
fleet: a down-lane enemy may keep ATTACK permission but cannot switch the task's
objective back to its harbor. An active fleet also remains committed through a
near-equal fight; scripted maintenance regroup now requires more than 150% of
the fleet's local metal rather than any numerical enemy advantage.
Maintenance is bounded to one cycle per 30 simulation seconds and connected
water body. This is AngelScript policy over the existing native gather/transfer
APIs; C++ only preserves the launch gate and suppresses the generic formation
regroup for active naval ATTACK tasks.

Casualty recovery locks its first reachable survivor medoid for the complete
recovery cycle. Arriving construction packets move toward that fixed forward
rally instead of changing it as each replacement appears. The rally resets
after the fleet releases, so a later casualty event can select a new point
from the survivors at that time. This keeps a deep front fleet from walking
back to its home yard merely to meet production. Losses are counted during
DEFEND as well as ATTACK. Once the threshold activates, the recovery task
immediately claims compatible live ships from other active combat tasks and
issues their rally movement under one owner; being in combat never delays the
retreat.

T1 naval production adds one resurrection submarine per five ordinary surface
combat ships on the connected water body. Every SEA factory fallback uses the
same ratio, so the older income-gated path cannot add extra rez subs beyond the
fleet requirement. Fleet AA remains on its specialist guard task and prefers a
T1/T2 destroyer target over other combat hulls. Its GUARD command is persistent
so nearby enemy contacts do not replace following with a long ATTACK order.
When the guarded destroyer dies, the AA unit becomes idle and selects another
destroyer. It temporarily uses another suitable surface combat ship only when no
destroyer is available. This includes both T1 and T2 fleet-AA hulls: Legion's
`legnavyaaship` therefore guards a destroyer immediately instead of forming a
three-boat ATTACK packet. Scout muster cooldowns remain independent.

Recovery submarines now treat observed submarines and units with underwater
weapons as no-go contacts. A recovery target or resurrection/repair route is
rejected when it crosses the contact's weapon range plus the configured
`RecoveryRepairCombatClearance`. If a recovery sub is already inside that
radius, it takes a bounded safe-water escape route before considering more
work; it waits rather than accepting another combat-zone task when no exit is
reachable.

The mechanism is native because native DEFEND/ATTACK tasks own active balanced
surface movement. SEA AngelScript supplies the home point and all policy
levers, while C++ only preserves one shared fleet state, destruction accounting,
task merging and periodic return orders. The older scripted `SeaSquads` casualty
setting remains separate and compatibility-only.

**Cost.** Ordinary combat reconciles one fleet roster per connected water body
once per second, using O(N) task groups and O(N) ownership transfers. During
recovery, each task resolves one legal home point per surviving unit and
issues one MOVE to that rally every 12 seconds; there is no additional world
scan, worker job or recurring cross-AI message. Replacement merges use the
existing 32-update task merge check. The release check traverses only the live
attack/DEFEND recovery member set, O(N) on the task update that samples it.
Every five seconds SEA also compares the engine-owned unit list with the AI
registry; only missing live units run the ordinary creation/finish callbacks.
Static-defense admission counts same-home squad members only while an immobile
target is under consideration. Scout envelope avoidance scans observed enemies
on the existing scout query cadence.
Formation work runs only when a squad receives a new path or enters its
standoff update. It sorts N live hulls and validates P shared route points per
hull, with one owned path copy per hull; it adds no engine-wide scan or
per-frame query.

Balanced native SEA fleets also form compact, deterministic rows. The profile
limits each formation to five hulls across with 72-elmo lanes and 96-elmo
rows. Each hull receives its own terrain-validated copy of the squad route,
and naval standoff micro uses centered slots around the same firing approach
instead of placing every hull on the leader's shared endpoint or around an
uncoordinated arc. A formation point that cannot remain in the hull's movement
area falls back to the original legal squad route. This applies to the active
RR04 T1/T2 surface and combat-submarine tasks; scripted fleet routing remains
disabled and unchanged. When recovery replaces an ATTACK task, all minimum-pack,
static-defence and formation policy is copied so the resumed fleet cannot lose
those gates.

**Verification.** Built and played. The pinned native snapshot compiled all 284
objects, and the matching script/DLL API check reported zero findings. The
standalone boundary test passed; the existing native suite otherwise passed 73
suites before its only failing run was the initial floating-point 10% boundary
test, which was corrected and rerun. Live-log investigation found that natural
SEA combat can split across several native DEFEND/ATTACK tasks, so the first
per-task latch missed a fleet-wide collapse. The correction shares one state
per SEA home and includes replacement DEFEND units while recovery is active.
The focused Glacial arena loaded the balanced VM, promoted 12 native ATTACK
hulls, destroyed 10 of them, observed a survivor move to the home rally, added
12 DEFEND-owned replacements, and released only when 14 live hulls were compact
at that rally (furthest 255 elmos). The Supreme Isthmus rendered run repeated
the case with an inland start and a canonical same-water home. The final 2026-11-29
rendered run triggered at 10/12, reconciled two survivor/defend owners and all
12 replacements, released at 14/14 (furthest 510 elmos), then measured a
14-hull block with major 64, minor 54 and aspect 0.832. Native debug observed
all 14 hulls in one ATTACK task at release. Two-ship and
static-defense arenas also passed on Supreme: two destroyers held
at home until a third arrived; all three then formed one ATTACK task. Three
scouts survived the torpedo launcher without issuing an attack. Six frigates
held outside it, the seventh consolidated all DEFEND/ATTACK tasks, and one
seven-frigate ATTACK task acquired the launcher. Equivalent-input serial
before/after CPU clearance and a natural full match remain pending. The
canonical `rjm.bar.docs` CircuitAI checkout is absent in this environment, so
the shared invariant and documentation-link checkers could not run; the field-
isolation, API-parity and whitespace checks were run locally.

## RR04-style SEA integration (in progress)

This supersedes the balanced SEA ownership decision above, not the historical
verification. Balanced disables scripted fleet operations and native metal
waves, and sends surface ships and submarines to native tasks. The RR04-style
policy holds scouts by water body until three are available or 120 seconds
elapse and assigns AA ships to reachable fleet units. One anti-nuke ship guards
a completed T2 yard across the team; additional interceptors guard distinct
reachable flagships. At ten completed T2 combat ships, T1 yards stop surface
combat production including scouts, but retain constructors, recovery and
T1 attack subs for both fleet coverage and home defense. Surface production can resume below ten. The team limit of
50 T1 attack subs includes frames and pending orders, not resurrection subs.
The native attack power threshold is 150, scale 1, with no timed
promotion; 150 is power, not a minimum ship count. Other profiles retain their
existing defaults. The underlying native reachable-enemy gate is not proven
identical to the installed RR04 binary.

The focused Armada and Legion arenas loaded and observed three scouts released,
both guard types, native surface tasks without route ownership, and enemy health
loss. A separate invasion-cover arena observed six native ships providing cover.
The Cortex arena failed: twelve `corroy` destroyers entered SUPPORT tasks.
Forcing them into ATTACK tasks did not fix the failure: the other destroyers
guarded the squad leader, which had no queued command, and no enemy lost health.
The native decision trace rejected the remembered enemies as "target too fast";
the observations were stale and do not establish their current speed. That
experimental bypass was removed. The cause of the leader's missing movement
command and broad combat effectiveness remain unproven. A
22.5-minute diagnostic game at 50% handicap for each AI reached a T2 yard at
12.02 minutes and produced the initial advanced priorities, but failed on the
pre-existing `INV-262`. RR04 repeatedly cancelled its opening task and fell
behind, so this is not a valid strength comparison. The requested speed was
20; the game advanced 22.5 minutes in 118 seconds of reported wall time.
In a second diagnostic with the same invariant failure, an Armada radar ship
was recruited and finished at frame 31936 (17.74 minutes).
After the production changes, a further equal-50%-handicap Glacial diagnostic
reached a T2 yard at 11.56 minutes and built advanced ships. RR04's observed
team had no remaining units by minute 20, but the run still failed `INV-262`;
this single game is not clean regression or parity evidence. It reached
25.5 simulated minutes in 152 wall seconds, about 10x overall, requested 20x.

An experimental task-scoped native option now lets selected support-tagged
surface combat hulls act as squad combatants without changing UnitDef roles.
The option is set before assignment, carried into ATTACK on promotion, and
prevents merging with differently configured squads. SEA releases its opted-in
units on role exit. The candidate still requires Cortex moving-target,
lifecycle and before/after cost verification.

The matching candidate DLL (`234e6ca3dc71d0c6`) was built and loaded. The
Armada and Legion controls again passed with it, including enemy health loss;
each reached 4.5 simulated minutes in 53 and 56 wall seconds respectively
(requested 20x). A Cortex control with an explicitly detected stationary tidal
also passed: twelve destroyers entered ATTACK and the tidal fell to 14/400
health. It took 68 wall seconds for 4.5 simulated minutes (requested 20x).
This establishes neither moving-target combat nor RR04 parity. The unchanged
Cortex moving-enemy case still failed its enemy-damage assertion with twelve
ATTACK-owned ships, reaching 4.5 minutes in 53 seconds. Its remembered
contacts were rejected as too fast after they had moved away; their stale
velocities do not prove their current movement or that pursuit was possible.
The leader's no-target fallback and the treatment of fresh approaching or
in-range fast contacts remain to be tested separately.

A slower mobile battleship control was inconclusive: it was damaged before the
first ATTACK decision snapshot, then left radar coverage. A check requiring
damage after target acceptance failed on event ordering, so that fixture was
not retained as a passing combat test. The failed run and its log were
published before pruning; it reached two simulated minutes in 31 wall seconds
at requested 20x.

A [delayed-contact control](../../tools/playtest/cases/sea/combat/sea-rr04-cortex-delayed-contact.json)
and its [checks](../../tools/playtest/checks/sea/combat/sea-rr04-cortex-delayed-contact.json)
spawn the moving battleship after the twelve destroyers are ATTACK-owned.
With one radar, the squad selected its last-seen position but did not damage
it; the check failed. With two supplied forward radars, the check passed:
the battleship was damaged after the ownership snapshot, and a later
decision selected the radar contact. The damage still preceded that decision
snapshot, so it does not prove which command caused the hit. Neither artificial
radar placement proves natural-game vision. Both runs reached 4.5 simulated
minutes in 59 and 58 wall seconds, respectively, at requested 20x. A repeat
requiring detection, selection and damage of the same unit also passed in
51 wall seconds.

A closer [moving-contact control](../../tools/playtest/cases/sea/combat/sea-rr04-cortex-contact.json)
and its [checks](../../tools/playtest/checks/sea/combat/sea-rr04-cortex-contact.json)
passed: an observed `armroy` lost health while moving away, and the twelve
Cortex ships were subsequently ATTACK-owned. The health loss preceded the
ownership snapshot, so this alone does not establish that the native ATTACK
decision caused it. Requested speed was 20x; the game reached four minutes in
133 wall seconds (about 1.8x including startup), with another BAR engine
present. It is not a cost comparison.

The [approaching-contact control](../../tools/playtest/cases/sea/combat/sea-rr04-cortex-approaching.json)
and [checks](../../tools/playtest/checks/sea/combat/sea-rr04-cortex-approaching.json)
use a scripted enemy route after Cortex has formed an ATTACK squad. The same
enemy was detected, selected and damaged after selection; the control passed
in 57 wall seconds for 4.5 simulated minutes at requested 20x. The first run
incorrectly failed because the enemy died between health samples; its failure
and log were retained, and the check now accepts death of the same observed
enemy. The observer did not identify the attacker, so this does not prove
which unit dealt the damage or establish that every fresh fast target is
admitted. The original retreating-enemy case remains failed.

The supplied RR04 source differs from this tree's ATTACK group scaling: it
divides enemy-to-base distance by own-to-base distance clamped to at least one,
whereas this tree divides by the squared own-to-base distance. The latter can
divide by zero at the base. Installed RR04 binary equivalence is unconfirmed.
An isolated SEA-only experiment using the reference formula built and loaded
(`0dc1d10e1a3ebfd1`); the stationary control passed, but the original moving
Cortex check still failed with no enemy damage. Its trace showed power 228
against group influence 0.1-0.2 and scale 1, followed by "target too fast":
the group power gate was not the rejection. The experiment is not enabled:
the larger reference scale can make the power gate more conservative, and
neither this scenario nor the source difference establishes an aggression
improvement. A focused unsafe-influence gate test and verified RR04 native
identity are needed before choosing the formula. The experiment reached 8.5
and 4.5 simulated minutes in 58 and 47 wall seconds, respectively, requested
20x; these are not performance comparisons.

The balanced legacy-layout factory hook now applies the RR04 T1 scout and
post-T2 anti-sub priorities before utility, then the queue-aware frigate to
destroyer ratio before generic selection. Emergency counters, the workforce
and tech hold remain ahead of these decisions; the new path is RR04-only.
With two constructors, three scouts and one destroyer supplied, the
[factory-hook probe](../../tools/playtest/cases/sea/combat/sea-rr04-t1-ratio-cortex.json)
selected `corsub` before the fix and `corpship` afterward. The passing run
advanced 2.5 simulated minutes in 50 wall seconds at requested 20x, including
startup (about 3x overall). A separate
[post-T2 factory-hook probe](../../tools/playtest/cases/sea/combat/sea-rr04-t1-hook-antisub.json)
selected the required `corroy`. Legacy-layout helper probes passed pending
anti-sub enqueue/cancellation and non-RR04 submarine-stream compatibility.
These probes do not establish end-to-end production or performance parity.

(2026-12-13: the T2 priority path below was replaced by the fleet plan; the
heavy-fleet steps, `RR04HeavyFleetMetal`, `RR04MinimumCruisers` and
`RR04MissileShips` are gone. See [SEA production](../../doc/sea-production.md).)
For the T2 priority path, `RR04HeavyFleetMetal` defaulted to 35,000 of the AI's
total native army cost, as in the reference; this is not enemy naval cost.
Above that threshold, the priority adds up to five anti-swarm ships, then
continues building assault submarines beyond the normal five-ship target.
Three Cortex hook probes passed with supplied earlier priorities: a small army
selected `corshark`, while a test-forced heavy threshold selected `corfship`
and, with five anti-swarm ships and five assault subs supplied, `corshark`.
Each ran 2.5 simulated minutes in 48-49 wall seconds at requested 20x (about
3x overall). Additional supplied-fleet controls at actual army costs of
34,680 and 35,680 selected the assault submarine and anti-swarm ship
respectively, exercising both sides of the 35,000 threshold. Each reached
2.5 simulated minutes in 45-46 wall seconds, about 3.3x overall; this is not
an exact equality-boundary test or proof of the remaining late-game policy.
The reference's six-completed-fusion switch
now selects from a weighted T2 roster; five and six supplied-fusion controls
selected the ordinary jammer and late heavy submarine respectively. Extra
units are considered only with the BAR option enabled; a Cortex factory-hook
control selected its extra assault submarine. A supplied Cortex control with
an existing extra artillery ship selected a battleship instead of exceeding
the reference's one-ship extra-artillery limit. Supplied controls at 59 and
60 standard assault submarines selected another assault submarine and an
artillery ship respectively, exercising the sea-won threshold. Each reached
3.5 simulated minutes in 46-47 wall seconds, about 4.5x overall, requested 20x;
a third control with 58 standard plus two optional assault submarines also
selected the artillery ship and reached 3.5 minutes in 47 seconds. A separate
Cortex optional nuke-sub probe confirmed its build edge, pending-task cap,
cancellation and 120-second cooldown expiry; it reached 4.5 minutes in 55
seconds, about 4.9x overall. This does not exercise a started frame or save/load.
The [Armada](../../tools/playtest/cases/sea/combat/sea-rr04-t2-armada.json)
and [Legion](../../tools/playtest/cases/sea/combat/sea-rr04-t2-legion.json)
legacy-layout T2 hook controls selected `armsubk` and `leganavybattlesub`,
respectively. Each reached 2.5 simulated minutes in 47-48 wall seconds
(about 3.1-3.2x including startup, requested 20x). These supplied controls
check selection and buildability, not completed natural production.

Heavy naval recruits normally use a 20-conventional-unit gate and one
in-production slot, including pending recruit tasks and started owned heavy
frames. The first RR04 battleship/flagship is the explicit exception: once the
fleet gate admits a capital candidate it is evaluated before low-tier
replenishment and the weighted fleet cycle can starve it. The normal 20-hull
gate and one-heavy-slot limit still apply to later heavy production. The
flagship requires 10 completed cruisers, 2 completed battleships, 8,000 fleet
metal, home-water control and 1.25x known enemy-submarine cover.
Legion treats the close-range flagship and artillery ship as separate one-each
capital slots and chooses the lower completed/queued count, so production
alternates between them.

The original Cortex moving-enemy regression was repeated with the current
scripts and candidate DLL: twelve ships entered ATTACK, but no enemy health
loss was observed by four minutes. It failed unchanged and reached 4.5
simulated minutes in 60 wall seconds (about 4.5x including startup, requested
20x). The failure log was retained; the production controls do not resolve it.

The script `AiUnitDestroyed` callback is not an authoritative death-only
event: native `GiveUnits` and `GiveUnitIfAccepted` also call `UnitDestroyed`
when transferring a unit. Consequently, `SeaNativeWaves::Destroyed` can count
such transfers as casualties when its strength-retry mode is enabled. RR04
mode currently disables native metal waves. A death-only policy needs an
explicit notification at `EVENT_UNIT_DESTROYED` and transfer/death regression
tests; the existing callback must not be assumed to distinguish these cases.

With `FleetOperations=false`, the shore-station snapshot still counts only
live `SeaOperations` cohorts. Native submarines therefore cannot mark a shore
as covered through that path. Rather than treat passing submarines as occupied
stations, RR04 mode no longer uses that snapshot to drive the T1 submarine
stream. After a completed T2 yard it maintains three queue-aware T1 anti-sub
ships, matching the reference's class and target; it recruits individually
rather than in batches. Other modes keep their existing stream. Supplied
Armada, Cortex and Legion fixtures checked the pre-T2, deficit and filled
states; a Cortex fixture also checked three pending recruits and cancellation.
Each ran for 2.5 simulated minutes in 42-43 seconds wall time, requested 20x.
This tests decisions in supplied conditions, not natural production. The
cohort-only shore snapshot remains incomplete for other consumers when native
submarines are active.

SEA fleet diagnostics use one immutable post-sample naval-contact snapshot per
combat frame. `SeaCombat` refreshes it after the native naval sample, then
combat, squad, cohort and shore-control policy read the same ordered values; a
helper called before that refresh reads the live pre-sample snapshot exactly
as before.
Squad-ready power/metal/ship values are census scratch keyed by cohort serial
and reused only inside the same frame. Shore control preclassifies each allied
asset's land component once per five-second publication and keeps station and
asset buckets separate, so a sector cannot infer coastline occupancy from a
different connected body. The full-match runner's `--detail-sea
--native-phases` mode exposes these populations and phases only in staged
attribution runs; it is not production policy and does not establish end-to-end
performance clearance by itself.

Naval gather tasks keep rally ownership separate from combat standoff. Native
defence starts packet hulls within a compact 64-elmo ring, retargets an
updated gather position for all current assignees, and keeps `SET_TARGET`
permission without replacing the rally MOVE with a 90%-range orbit. Phase-zero
packet admission closes at the committed wave target once its T2/frontline
and capital requirements are satisfied; later production waits for the next
packet. A phase-one reinforcement packet takes one interception point from
the main task and transfers the complete packet only after rally connectivity
succeeds, so a moving target cannot leave late members repeatedly changing
their endpoint. Released light-assault packets carry an independent naval
transit policy: each evaluation selects a contact, issues its persistent
`SET_TARGET`, then reissues the strategic MOVE as the final command. This keeps
fire intent while preventing target range from replacing the enemy-base route.

**Open verification:** scout and guard handover under casualties, player
control, role changes and disconnected seas; submarine combat; Cortex combat;
the remaining RR04 heavy-threat, late-game and extra-unit production choices;
cohort-dependent shore control and invasion; clean natural games, a valid RR04
comparison, rendered movement, and serial before/after performance. Do not
deploy this candidate as a completed integration until those checks pass.

## SEA continuous economy (experimental_balanced)

**Decision.** Adapt RR04's deficit-first naval growth policy rather than copying
its builder ownership or map-specific openings. `Sea::ContinuousEconomy`
(default off, enabled in balanced) records ten-second minima of income minus
pull on the existing once-per-second census. Non-expansion T1 ships recover
energy with tidals, or metal with converters at 90% stored energy. T2 workers
prioritize recovery, then grow naval fusion/converter pairs continuously.
The balanced tidal setting is 2,400 E/s; the existing demand-aware energy
target still determines actual tidal construction.

The policy uses the existing project ledger (including frames and unframed
orders), placement, surplus-conversion, fusion funding and home-water safety
checks. It neither cancels productive work nor changes fleet coordination,
first-T2 funding or map openings. The only new recurring work is two
amortized O(1) bounded-window samples per SEA census; decisions reuse native
definition counts and existing pending-project queries. No additional unit
scan, scheduled job or broadcast was added.

**Verification / open limits.** The helper suite passed 63 tests. Both stable
and joint loaded in separate four-minute headless balanced games, with the
new tidal-recovery branch observed and no script errors. These are smoke
checks, not proof of stronger economy or performance clearance. T2 physical
fusion/converter progression, rendered construction, full-game regressions
and equivalent-input cost comparisons remain pending. The joint build's
previous slowdown remains unresolved. Invariant/role-document validation and
the canonical decision/known-issue updates remain blocked by the missing
shared documentation checkout; transfer this record when it is available.

## SEA surface wave size (stable and joint)

Balanced requires five gathered surface combat ships for an attack or a
reinforcement wave (`SquadMinShips`). Submarines, scouts, escorts and dedicated
siege ships retain their separate policies and do not inflate this count.
Balanced disables uncapped wave-count growth (`SquadWaveGrowth = 0`), so every
release keeps the five-ship floor and the actual combat-power/metal comparison
decides whether the attack is worth taking. Nearby allied summaries are
diagnostic only and do not contribute to this commander's release total.

An attacking squad returns to its rally below five live members or after
losing at least 40% of committed members (`SquadLossShare`), before accepting
another wave. Reinforcements add to that committed-member baseline. This is
a member-count rule, not damage or metal strength; existing power/threat
retreats remain in force. Local defensive fire remains allowed while gathering.
Loose-cohort auto-merging is disabled for count-gated waves so it cannot bypass
the reinforcement minimum. Count decisions use existing census counts:
O(1) per squad, no additional scans or messages. Defaults are off outside the
balanced overrides. Nearby summaries add O(A) advisory work for A allies on
the existing census; explicit `sea-help` requests may detach an assistance
wave without changing release ownership.

**Checked / Played.** The older 5/9/13 wave-growth fixture verified the retired
uncapped setting: four cruisers plus five submarines held, the fifth surface
ship launched, and eight held for nine. That evidence does not verify the new
fixed five-ship/combined-local policy. The numerical survivor assertion passed.
An initial fixture failed because
its submarine row crossed land and five T1 ships did not clear the unchanged
power quota; the corrected case uses a wet row and cruisers to isolate count.
Both five-minute checks reached 5.5 simulated minutes in 42/40 watcher wall
seconds (approximately 7.9x/8.3x including startup, requested 20x). These are
not controlled cost comparisons.

The five-hull allied launch fixture initially failed: one ally launched,
the planner held the other, and both ultimately withdrew. The nearby-partner
handover above corrected that path: the rendered seed 1891 run passed both
normal-release checks and enemy destruction, with screenshots retained and
inspected (5.5 simulated minutes / 52 watcher seconds, approximately 6.3x,
requested 20x). The final joint size scenario also passed again.

**Open joint combat limit.** Seed 1892 released both allies normally, but
failed its enemy-destruction check: one squad's assigned surface membership
fell from five to four and triggered the requested fallback; its ally then
withdrew as outmatched. This is not full joint-combat clearance. Next trace
the member IDs through `SeaOperations` census/cohort ownership and native
retreat handoff, distinguish destruction from temporary exclusion, and retain
the ship's commitment until a real loss or ownership handover if the census
is dropping it temporarily. Re-run both seeds without relaxing the five-ship
gate or destruction assertion. Full regressions and cost comparisons remain
unverified; the prior joint slowdown remains open. Canonical decision/known-
issue registration is blocked by the absent shared documentation checkout.

## SEA commander opening (stable and joint)

Naval mex territory remains SEA-owned after the temporary theatre window.
When several SEA roles reach one water body, the native territory pass deals
the spots among them in sailing-distance rounds so every lane receives the
nearest remaining share. AIR and hover roles can inherit water spots only after
the corresponding SEA roster claim is removed because that team is dead. The
roster performs this transition at its existing one-second cadence, so no new
per-unit scan or recurring message is added.

An expanding T1 sea constructor admits a contested mex only when two eligible
fast assault hulls are available on its water body. Those two units receive
persistent native guard tasks on the constructor while its MEX task is live
and return to ordinary SEA military policy when the expansion task ends.
Armada uses `armdecade`, Cortex `coresupp`, and Legion `legnavyscout`; the count
is configurable with `Sea::ExpansionEscortUnits`.

Once 10 completed T2 combat hulls exist, T1 shipyards stop ordinary combat
production. They remain available for constructors, resurrection submarines,
scout replacement and T1 submarines only when the home water still needs
submarine support. The combat cutoff is the script lever
`Sea::T1CombatStopAtT2Ships`.

SEA assistance is bounded by stable roster-seat order rather than raw map
distance. On Deeploria-style 8v8 SEA maps, a surface fleet or submarine may
help its own lane and the neighboring `Sea::FleetHelpAdjacentLanes` seats on
either side (default 1). Requests and targets two or more lanes away are
ignored even when the last known enemy shipyard endpoint is shared.

SEA fleet rallies stay on the furthest completed owned sea-mex checkpoint the
fleet has passed. A structurally valid mex is probed by rallying there; it is
not declared tactically unsafe from a remote prediction. Once live fleet
pressure or health proves that hold unsafe within 600 elmos, the fallback scans
rearward through earlier safe checkpoints. The fixed 20% rally is used only
when none remains. Existing packet gathers receive a native position update
whenever the selected mex checkpoint advances, so they do not remain at an old
rally. Checkpoints are admitted within the shared 1,200-elmo SEA lane band,
then projected onto that AI seat's assigned CoverageLanes route; the rally
marker and the movement target therefore use the same line drawn by the SEA
lane widget.

Balanced enables `Sea::OpeningTidals=3` (default zero leaves other profiles
unchanged). Before normal commander economy/yard assistance, finish the free,
reachable, ally-aware mex selection within `Team::MexClaim::HomeRadius()`
of the start (normally 900 elmos), with no discrete-spot count cap. Then
complete three tidals, then the first T1 shipyard. Continuous metal maps retain
the native three-extractor bootstrap rather than attempting to exhaust a field.
Existing construction, player orders, retreat and lost-water recovery retain
ownership; this opening does not cancel their work.

The opening phase and skipped-spot coordinates live in the native named
layout store; the script-owned coordinate array is reconstructed after reload.
The pinned DLL can re-offer a completed/occupied mex: the opening uses
`EnqueueMexAvoiding` and `IsMexTaskUsable` to skip that spot locally, without
changing later expansion or another worker's task. Only an unassigned,
unstarted queued opening yard is replaced to refresh its placement anchor.
A wet commander uses its current position; shore starts retain the existing
reachable preplanned-berth fallback. Native placement still decides whether
the footprint fits. Deferred work logs a bounded retry message.

No new periodic job, unit scan or message is added. Finished openings cost one
named-state lookup on an idle commander offer. During the finite opening, mex
selection reuses the native bounded-radius query with S local exclusions
(candidate filtering O(M*S) for M local spots, plus native selection cost).
Tidals use native counts; the existing berth scan supplies shore fallback.

**Played / limits.** Stable `opening-stable-final-v2-1901` and joint
`opening-joint-final-v4-1901` observed four- and two-nearby-mex starts, exactly
three completed tidals before the first yard frame, and the completed yard.
The event-only `tools/playtest/widgets/sea_opening_watch.lua` records the actual
finished buildings and commander-to-yard distance; observed distances were
166-199 elmos. A rendered joint run also retained and inspected opening
screenshots. Each final check reached 5.5 simulated minutes in 40/41 watcher
seconds (about 8.3x/8.0x including startup, requested 20x); not a cost comparison.
Earlier diagnostics are retained: mex re-offer and queued-yard stalls failed
the requested sequence despite their generic startup watcher passing. The
initial assumed two-mex fixture actually had four; later checks counted total
mexes rather than the opening-radius population. The observer now records
both nearby and total counts plus positions; no runtime gate was relaxed.

**Open compatibility issue.** Both the pre-change economy smoke and these
games emit native `INV-262` at frames 90/94, before role setup (frames
151/152), when initial commander mex construction is swapped. This prevents
claiming invariant-clean regression clearance. Trace the initial commander
controller/task handoff in `BuilderManager::AssignTask` and its construction
ownership check against the matching DLL before changing it; do not suppress
the warning. Other-faction/shore openings, save/load, full regressions and
controlled cost comparisons are not cleared here. Canonical decision,
known-issue and role-document updates remain blocked by the missing shared
documentation checkout.

## SEA recovery submarine seats (stable and joint)

Balanced enables `Sea::RecoverySplitRoles` and `Sea::RepairRequireRecovery`;
both default off outside this profile. Recovery subs alternate repair and
salvage seats, starting with repair. Replacements fill the smaller group.
Survivors never change seats merely because another sub died. Repair seats
only repair or wait; salvage seats only reclaim, resurrect or wait, retaining
the existing bounded resurrection commitment and low-metal hysteresis.
One sub therefore repairs only; two subs enable both jobs.

Seats belong to stable unit IDs and are reconstructed from native named keys
`sea.recovery.job.<id>` after a script reset. Removal/transfer retires the key;
role exit releases the seats. INV-153 additionally rejects tasks incompatible
with the assigned seat. The recovery policy remains the sole assignment owner.

The existing one-second fleet census indexes finished, safe, unprotected own
repair subs by connected water body. Unfinished subs, salvage seats, player/
external orders, retreat, enemy reclaim and threatened service positions do
not qualify. Without a provider in the ship's body, SEA routes disable both
their custom repair threshold and native damage-retreat fallthrough, and
forward repair holds are cleared/not renewed. Threshold zero alone was not
sufficient: the native route still called its inherited damage handler.
Squad/cohort tactical withdrawals and native-only task families retain their
normal behavior. Existing accepted RETREAT tasks are not forcibly cancelled.

**Cost/lifetime.** No new periodic scan or message is added. The existing U-unit
census adds O(S) provider indexing, and each cohort/forward-hold ship uses an
O(1) body lookup. Live dictionaries use O(S+B) storage for S recovery subs and
B supported bodies. Death/transfer removes the provider immediately and
invalidates matching routes in O(G), without path searches, for G cohorts.
Position, threat and task eligibility refresh on the existing census cadence.
The existing 15-second repair approach/path check is retained. Assignment and
persistence work happens only on admission/removal/reset, not per ship hit.

**Played / checked.** The supplied
[recovery-groups arena](../../tools/playtest/cases/sea/combat/sea-recovery-groups.json)
and [observer](../../tools/playtest/widgets/sea_recovery_groups_watch.lua) passed
both final Supreme Isthmus runs, seed 1922:
`sea-recovery-groups-1922-stable-supreme-v3` and
`sea-recovery-groups-1922-joint-supreme-v3`. Both observed two repair and two
salvage subs working concurrently, persisted seats across a script registry
reset, no support with zero subs or salvage-only survivors, no support in a
different actual water body, and restored support with a repair replacement.
The joint rendered run retained screenshots. Requested 20x; approximately
3.8x/3.3x over the watcher windows including startup/rendering, not a controlled
performance comparison. Both original DLLs remain unchanged and pass API
parity. The initial Supreme diagnostic failed because its assumed second
start was in the same sea; the final probe locates a distinct real water body
without weakening the assertion. Original failed evidence is retained.

43 focused arena/retreat/lifecycle tests passed. The wider harness ran 288
tests with two unrelated errors: the lane widget vertex-count assertion and
the old backline case alias (below). Script lint, field isolation, Python
syntax and whitespace checks passed.

The full eight-minute supplied recovery-priorities fixture also passed on
joint (`sea-recovery-priorities-joint-six-seats`): reclaim, flagship and ordinary
repair, three-sub resurrection, high-value wreck selection, repair at low
metal, sub scaling and all three production tiers. It reached 8.5 simulated
minutes in 65 watcher seconds (about 7.8x including startup, requested 20x).
This is supplied correctness evidence, not natural production or cost clearance.

**Open verification / provisional register.** Full combat withdrawal,
save/load (beyond script-registry reconstruction), other-faction recovery,
natural production and serial large-fleet before/after cost comparisons
remain pending. Run damage-event fleet/no-provider cases and serial pinned
costs before claiming broader clearance. The priorities fixture now supplies
six subs so its original three-sub
resurrection crew assertion remains meaningful alongside three repair seats;
the original crew assertion is unchanged. Canonical decisions/invariant/known-issue registration, link checks
and invariant checks remain blocked by the missing documentation checkout.

Two unrelated harness failures were left unchanged:

- [Storage alias test](../../tools/playtest/test_storage.py): its legacy-case
  kind inference recognizes only `air_cases`, so the backline case path is
  incorrectly resolved as a check. Update case/check inference for categorized
  aliases and retain the original alias-preservation assertion.
- [Lane UI memory test](../../tools/playtest/test_lane_ui_memory.py): the actual
  widget draw output fails its `vertex count` assertion. Capture the expected
  and produced clipped dash vertices in that isolated fixture before changing
  the renderer or mock; preserve the clipping/shorter-refresh checks.
### Balanced SEA response

The seventh surface-policy argument sets the local unseen damage threshold:
10% of combined maximum HP over three seconds, alongside the individual 15%
trigger. Escaping ships prefer a safe reachable submarine screen; critical
health can still transfer a ship to its repair retreat task.

Allied strikes share a rally and report crews in numbered parts. Only complete
reports qualify for local support. One available home T1 worker tries recovery,
energy and shipyard work before discretionary assistance. The selected SEA
opening builds one constructor before five assault ships; four minutes without
progress unlock normal production.
