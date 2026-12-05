"""Independent shot/casualty checks for the supplied Brush Guard scenario.

Membership and phase boundaries come from policy telemetry; shots and deaths
come from the game observer. A pass includes its outward peel. Reinforcements
cannot dilute the starting cohort's losses. This is fixture evidence, not a
guarantee against simultaneous deaths in an arbitrary game.
"""
import argparse
import json
import re
from pathlib import Path

UTILITY = {'armseer', 'armjam', 'armyork', 'corvrad', 'coreter', 'corsent',
           'legavrad', 'legavjam', 'legvflak'}


def analyze(text):
    members, all_members, passes, active, shots, dead = {}, {}, [], {}, [], {}
    partial, last_frame = [], 0
    repairs = []
    for line in text.splitlines():
        observed = re.search(r'\[RangedArena\] frame=(\d+)', line)
        if observed: last_frame = max(last_frame, int(observed[1]))
        m = re.search(r'\[DefensiveGroups\] member squad=(\d+) id=(\d+) unit=(\w+)', line)
        if m:
            squad, unit = map(int, m.group(1, 2))
            all_members.setdefault(squad, set()).add(unit)
            if m[3] not in UTILITY: members.setdefault(squad, set()).add(unit)
        m = re.search(r'\[RangedArena\] frame=(\d+) shot id=(\d+)', line)
        if m: shots.append(tuple(map(int, m.groups())))
        m = re.search(r'\[RangedArena\] frame=(\d+) death id=(\d+)', line)
        if m: dead[int(m[2])] = int(m[1])
        m = re.search(r'SQUAD: release squad=(\d+).* frame=(\d+)', line)
        if m and int(m[1]) in active:
            p = active.pop(int(m[1])); p['end'] = int(m[2]); partial.append(p)
        m = re.search(r'DEFENSE: squad=(\d+) phase=(\d+)->(\d+).*minhp=([\d.]+) frame=(\d+)', line)
        if not m: continue
        squad, before, after = map(int, m.group(1, 2, 3))
        health, frame = float(m[4]), int(m[5])
        if after == 1:
            repairs.append(health)
            cohort = {u for u in members.get(squad, ()) if dead.get(u, frame+1) > frame}
            all_cohort = {u for u in all_members.get(squad, ()) if dead.get(u, frame+1) > frame}
            active[squad] = dict(start=frame, units=sorted(cohort), all_units=sorted(all_cohort), peel=None, end=None, peel_health=None)
        if after == 3 and squad in active:
            active[squad]['peel'] = frame
            active[squad]['peel_health'] = health
        if before == 3 and after == 4 and squad in active:
            p = active.pop(squad)
            p['end'] = frame
            passes.append(p)
    failures = []
    successful = 0
    for p in active.values():
        p['end'] = last_frame
        partial.append(p)
    for p in passes + partial:
        cohort = set(p['units'])
        all_cohort = set(p['all_units'])
        before_peel = {u for f, u in shots if u in cohort and p['start'] <= f <= (p['peel'] or p['end'])}
        shooters = {u for f, u in shots if u in cohort and p['start'] <= f <= p['end']}
        losses = {u for u in all_cohort if p['start'] <= dead.get(u, -1) <= p['end']}
        p['shooters'] = len(shooters)
        p['shooters_before_peel'] = len(before_peel)
        p['losses'] = len(losses)
        p['loss_fraction'] = len(losses)/len(all_cohort) if all_cohort else None
        p['majority_fired'] = len(shooters)*2 > len(cohort)
        p['majority_before_peel'] = len(before_peel)*2 > len(cohort)
        if p in passes: successful += p['majority_fired']
        if not cohort: failures.append('pass has no observed starting cohort')
        elif len(losses) > len(all_cohort)*.2: failures.append('pass exceeded 20% starting-cohort losses')
    if not passes: failures.append('no completed brush and peel')
    if not successful: failures.append('no completed pass with an independently observed firing majority')
    if any(h < .9995 for h in repairs): failures.append('pass began before full repairs')
    return dict(passes=passes, incomplete_passes=partial, full_health_departures=repairs, failures=failures, passed=not failures)


def brush_losses_before_breakthrough(text):
    trigger=re.search(r'DEFENSE: breakthrough squad=\d+.* frame=(\d+)',text)
    if not trigger:return dict(passed=False,failures=['no breakthrough conversion'],loss_fractions=[])
    report=analyze(text[:trigger.start()])
    rows=report['passes']+report['incomplete_passes']
    fractions=[row['loss_fraction'] for row in rows]
    failures=[]
    if any(value is None for value in fractions):failures.append('missing pre-conversion Brush casualty denominator')
    if any(value is not None and value>.2 for value in fractions):failures.append('pre-conversion Brush pass exceeded20% starting-cohort losses')
    return dict(passed=not failures,failures=failures,loss_fractions=fractions,conversion_frame=int(trigger[1]))


def production(text, minimum):
    completed = {}
    for unit, name in re.findall(r'\[DefensiveGroups\] member squad=\d+ id=(\d+) unit=(\w+)', text):
        completed.setdefault(name, set()).add(int(unit))
    counts = {name: len(ids) for name, ids in completed.items()}
    failures = [f'completed {name}: {counts.get(name, 0)} < {count}'
                for name, count in minimum.items() if counts.get(name, 0) < count]
    return dict(completed_members=counts, minimum=minimum, failures=failures, passed=not failures)


def opening_order(text, cfg):
    """Observe completed products, including constructor requests outside squads."""
    finished, requests, failures = {}, [], []
    for line in text.splitlines():
        m = re.search(r'\[RangedArena\] frame=(\d+) finished id=(\d+) team=0 unit=(\w+)', line)
        if m: finished.setdefault(m[3], {})[int(m[2])] = int(m[1])
        m = re.search(r'\[DefensiveGroups\].*factory=\d+ builds (\w+)', line)
        frame = re.search(r'\[f=0*(\d+)\]', line)
        if m and frame: requests.append((int(frame[1]), m[1]))
    for name, minimum in cfg.get('constructor_minimum', {}).items():
        if len(finished.get(name, {})) < minimum: failures.append('missing completed constructors: '+name)
    for name in cfg.get('constructor_minimum', {}):
        if re.search(r'\[DefensiveGroups\] member squad=\d+ id=\d+ unit='+re.escape(name)+r'\b', text):
            failures.append('constructor consumed as a combat member: '+name)
    rule = cfg['defensive_opening']
    heavy = next((f for f, n in requests if n == rule['heavy']), None)
    completed = sum(f <= heavy for f in finished.get(rule['unit'], {}).values()) if heavy is not None else 0
    if heavy is None: failures.append('heavy production never started')
    elif completed != rule['count']: failures.append('opening batch before the first heavy was not the exact requested count')
    return dict(first_heavy_frame=heavy, opening_completed_before_heavy=completed,
                finished_counts={n: len(v) for n, v in finished.items()}, failures=failures, passed=not failures)


def guard(text, return_after=None):
    samples = [tuple(map(int, m.groups())) for m in re.finditer(
        r'\[RangedArena\] frame=(\d+) heavy_guard units=(\d+) in_range=(\d+)', text)]
    failures = []
    if len(samples) < 60 or samples[-1][0]-samples[0][0] < 60*30:
        failures.append('missing a full minute of independent guard observations')
    if any(units == 0 or exposed for _, units, exposed in samples):
        failures.append('guard units absent or inside the engine weapon envelope')
    if 'guarding artillery=' not in text: failures.append('no artillery guard assignment')
    if return_after is not None:
        returned = [f for f, _, _ in samples if f >= return_after*30]
        if len(returned) < 60 or returned[-1]-returned[0] < 60*30:
            failures.append('missing a full minute of safe guarding after the supplied threat')
    return dict(samples=len(samples), first_frame=samples[0][0] if samples else None,
                last_frame=samples[-1][0] if samples else None, failures=failures, passed=not failures)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    text = (args.directory/'infolog.txt').read_text(errors='replace')
    cfg = json.loads((args.directory/'ranged-arena.json').read_text())
    result = (guard(text, cfg.get('heavy_guard_return_seconds')) if cfg.get('heavy_guard_observation') else
              production(text, cfg['defensive_production']) if cfg.get('defensive_production') else analyze(text))
    if cfg.get('defensive_opening'):
        result['opening_order'] = opening_order(text, cfg)
        result['failures'] += result['opening_order']['failures']
        result['passed'] = not result['failures']
    output = args.directory/'defensive-measurements-v6.json'
    if output.exists() and json.loads(output.read_text()) != result:
        raise RuntimeError('Refusing to overwrite different measurements: '+str(output))
    output.write_text(json.dumps(result, indent=2)+'\n')
    print(json.dumps(result, indent=2))
    return not result['passed']


if __name__ == '__main__':
    raise SystemExit(main())
