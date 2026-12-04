"""Read-only engine velocity, command and preferred-target evidence for Brush Guard."""
import argparse
import json
import re
import statistics
from pathlib import Path


def analyze(text):
    owners, phases, cohorts, samples = {}, {}, {}, {2: [], 3: []}
    outside, observations, preferred, selections, shots, firing, limits = [], [], 0, 0, set(), [], {}
    for line in text.splitlines():
        m = re.search(r'member squad=(\d+) id=(\d+) unit=(\w+)', line)
        if m: owners[int(m[2])] = int(m[1])
        m = re.search(r'frame=(\d+) death id=(\d+)', line)
        if m: owners.pop(int(m[2]), None)
        m = re.search(r'frame=(\d+) shot id=(\d+)', line)
        if m: shots.add(tuple(map(int, m.groups())))
        m = re.search(r'frame=(\d+) defensive_priority id=(\d+) target=(\d+) inrange=(\d+)', line)
        if m and int(m[2]) in owners:
            selections += 1
            if not int(m[4]): outside.append(dict(frame=int(m[1]), unit=int(m[2]), target=int(m[3])))
        m = re.search(r'DEFENSE: breakthrough squad=(\d+).* frame=(\d+)', line)
        if m: phases[int(m[1])] = (6, int(m[2]))
        m = re.search(r'DEFENSE: squad=(\d+) phase=\d+->(\d+).* frame=(\d+)', line)
        if m:
            squad, phase, frame = map(int, m.groups())
            phases[squad] = (phase, frame)
            if phase == 1: cohorts[squad] = {u for u, s in owners.items() if s == squad}
        m = re.search(r'frame=(\d+) defensive_motion id=(\d+) speed=([\d.]+) max=([\d.]+) command=(-?\d+) fire=(-?\d+) preferred=(-?\d+) commander=(\d+) inrange=(\d+)', line)
        if not m: continue
        frame, unit = map(int, m.group(1, 2))
        speed, maximum = map(float, m.group(3, 4))
        command, fire, target, commander, inrange = map(int, m.group(5, 6, 7, 8, 9))
        squad = owners.get(unit)
        if squad is None: continue
        limits[frame, squad] = min(limits.get((frame, squad), maximum), maximum)
        if commander:
            preferred += 1
            if not inrange: observations.append(dict(frame=frame, unit=unit, target=target))
        phase, entered = phases.get(squad, (-1, frame))
        if phase in (1, 2, 3) and (frame, unit) in shots and maximum > 0: firing.append((frame, squad, speed, maximum))
        if phase in samples and frame-entered >= 60 and unit in cohorts.get(squad, ()) and maximum > 0:
            samples[phase].append(dict(frame=frame, unit=unit, speed=speed, maximum=maximum, command=command, fire=fire))
    results = {}
    for phase, rows in samples.items():
        slowest = min((r['maximum'] for r in rows), default=0)
        results['sweep' if phase == 2 else 'peel'] = dict(
            samples=len(rows), slowest_max_speed=slowest,
            median_speed=statistics.median(r['speed'] for r in rows) if rows else None,
            median_fraction_of_own_max=statistics.median(r['speed']/r['maximum'] for r in rows) if rows else None,
            median_fraction_of_slowest_max=statistics.median(r['speed']/slowest for r in rows) if rows else None,
            move_fraction=sum(r['command'] == 10 for r in rows)/len(rows) if rows else None,
            open_fire_fraction=sum(r['fire'] >= 2 for r in rows)/len(rows) if rows else None)
    return dict(phases=results, commander_preferred_samples=preferred, commander_selection_samples=selections,
                outside_range=outside, out_of_range_observations=observations,
                firing_samples=len(firing),
                median_firing_fraction_of_own_max=statistics.median(r[2]/r[3] for r in firing) if firing else None,
                median_firing_fraction_of_slowest_max=statistics.median(r[2]/limits[r[0],r[1]] for r in firing) if firing else None,
                note='Velocity is physical engine speed; collisions, braking and cohesion remain in these measurements.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    result = analyze((args.directory/'infolog.txt').read_text(errors='replace'))
    cfg=json.loads((args.directory/'ranged-arena.json').read_text())
    result['failures']=['commander selected outside engine range'] if result['outside_range'] else []
    if cfg.get('expect_commander_selection') and not result['commander_selection_samples']:
        result['failures'].append('no commander selection observations')
    print(json.dumps(result, indent=2))
    raise SystemExit(bool(result['failures']))
