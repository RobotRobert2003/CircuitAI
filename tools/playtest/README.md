# CircuitAI documentation

See the [canonical document](../../../rjm.bar.docs/projects/circuitai/testing/playtest/README.md) in `rjm.bar.docs/projects/circuitai/`.

## Plain external evidence directory

When the benchmark checkout is retired, explicitly set
`CIRCUIT_EVIDENCE_DIRECTORY` to an existing external folder. For example:

```powershell
$env:CIRCUIT_EVIDENCE_DIRECTORY = 'C:\Users\Robot\OneDrive\Documents\CircuitAI-debug-evidence'
python tools\playtest\benchmark_store.py validation
```

This mode needs no Git repository or synthetic benchmark marker. Missing
directories, filesystem roots, the home directory and locations inside the
source checkout are rejected. With this override absent, the existing
`CIRCUIT_BENCHMARK_REPO` checkout contract is unchanged. Set the environment
variable in every fresh shell.

For equal-bonus SEA comparisons, `run_sea.py --bonus-all 50` applies a 50%
handicap to every AI team. Use `--others none --enemies prod --prod-ai RR04
--prod-version unstable` to keep installed RR04 opponents off the test AI's
side. Select one enemy with `--enemy-spots <spot>` for a one-on-one match;
`--ally-spots` permits mirrored starts. Check the staged team list. The
spectator remains at zero handicap. The existing default is zero.
For a pinned RR04 opponent, use `--opponent-dll` and `--opponent-data` with
`--opponent-ai-option profile=experimental_HundredBonus`; opponent options
replace rather than inherit the test AI's options. Set `--engine` to the
matching installed engine for both staging and launch. Supplied SEA arenas
also accept `--bonus-all 50`; inspect `script.txt` before interpreting results.
When the candidate is an older pin, pass its `src/circuit/script` directory
as `--registration-source` so the checker validates the staged script and DLL
against the same native source rather than the current checkout.

Build pins, original failures, run manifests and compact evidence stay outside
the source tree. Keep supplied-force performance windows fixed; compare pins
serially and record achieved speed. Use identity-checked runner cleanup, then
publish needed evidence before pruning the exact completed game folder.

For debugger integration checks, stage the BARb hub, standalone sea debugger
and [read-only watcher](widgets/sea_debug_watch.lua) with a supplied SEA arena.
Require its decoded snapshots and final PASS as well as the original arena's
process/verdict/numerical assertions. A parser-only PASS is not runtime proof.

## Explicit fixture settings

`--set Sea.Key=value` updates the staged shared default. When an explicit
`--ai-option profile=experimental_balanced` selects a profile, matching
assignments in that staged profile's entry file are updated too, so startup
cannot silently restore a different value. Other profiles and the source data
remain untouched. [Settings tests](test_script_settings.py) cover this
precedence, comments, quoted semicolons and retained line endings.

The [reinforcement case](cases/sea/combat/sea-native-reinforcement.json) isolates
five-hull admission with short staging and a low script power gate. Its watcher
reduces one hull's health and measures all three late hulls' physical travel;
stage [the observer](widgets/sea_native_reinforcement_watch.lua) explicitly.
The [casualty case](cases/sea/combat/sea-native-reinforcement-losses.json)
additionally lowers the native task power quota to measure the exact 40% loss
rule independently. These are fixture overrides, not new production defaults.

## SEA shared economy assistance

[run_sea_economy_assist.py](run_sea_economy_assist.py) stages balanced SEA on
Glacial with a pinned DLL and optional `--data`, `--headless` and
`--mode fast|visual|performance`. `--assist-off` retains the previous selection
behavior. The window stays six minutes; positive sharing/cap/cancellation checks
retain their four-minute deadline. Do not shorten a performance window after
the functional scenario finishes.

`--priority-chain` calls real `SeaBuild::PriorityGrowth` rather than only its
assistance selector. It holds supplied helpers free until a frame exists and
removes their fixture-only worker-group demand, while leaving new support
proposals enabled. Constructors are supplied inside the existing assist radius,
not at its boundary. This isolates the available-helper decision: native
unframed build-power limits and already assigned support work are not bypassed
in production. Fast and rendered framed-project checks passed after assistance
was moved ahead of new support proposals.

The [probe](sea_economy_assist_probe.as) supplies demand through real SEA
placement and calls the production assistance selector. The
[observer](widgets/sea_economy_assist_watch.lua) counts actual constructor build
targets, rejects duplicate physical projects and destroys the first shared
converter to exercise recovery. Separate competing `Place` calls verify both
project caps, rather than relying only on the probe's serial demand. Destruction
is asserted by the target ID disappearing after select-and-destroy, not merely
by logging a request. Older request-only records are not destruction proof.

This fixture supplies three T1 constructors, a yard, a reactor and capital;
disables tidal retirement only in staged data; and suppresses other builder and
factory demand. It does not verify natural T2 timing, productive-guard diversion
or the entire production builder chain. Unrestricted priority fixtures failed
when helpers had already taken support work; an intermittent SEA startup
`StrategicSites::LandAt` crash also recurred before fixture supply. Preserve
those failures alongside the controlled passes. The assistance-off control currently
fails completion with repeated unfinished-frame replacements; preserve that
failure, not a success-shaped cost baseline. The runner always uses
identity-checked stop in `finally`. Publish original logs/checks/manifests and
visual screenshots before pruning each completed game.
