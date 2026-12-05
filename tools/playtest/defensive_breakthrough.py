"""Check breakthrough telemetry against subsequent engine deaths and movement."""
import argparse
import json
import re
import statistics
from pathlib import Path
from defensive_report import brush_losses_before_breakthrough


def analyze(text, cfg):
    trigger = re.search(r'DEFENSE: breakthrough squad=(\d+) own=([\d.]+) defenders=([\d.]+) ratio=([\d.]+) members=(\d+) frame=(\d+)', text)
    if not trigger: return dict(passed=False, failures=['no breakthrough conversion'])
    squad, own, enemy, ratio, size, frame = map(float, trigger.groups())
    squad, size, frame = int(squad), int(size), int(frame)
    failures = []
    if cfg.get('commander_override_all_teams') and cfg.get('commander_overrides',{}).get('fallback')==0:
        if not re.search(r':::AI LOG:S:\d+:T:1:F:\d+:L::\[Commander\] override fallback=0\b',text):
            failures.append('enemy commander fixture posture was not applied')
    if own+.5 < (enemy-.5)*ratio or enemy <= 0: failures.append('conversion below recorded metal threshold')
    members = set()
    positions, deaths, converted,spawn_positions = {}, {}, False,{}
    for line in text.splitlines():
        spawned=re.search(r'spawn id=(\d+) team=1 unit=\w+ x=(-?[\d.]+) z=(-?[\d.]+)',line)
        if spawned:spawn_positions[int(spawned[1])]=tuple(map(float,spawned.group(2,3)))
        m = re.search(r'member squad=(\d+) id=(\d+) unit=(\w+)', line)
        if m and int(m[1]) == squad and not converted: members.add(int(m[2]))
        if 'DEFENSE: breakthrough squad='+str(squad)+' ' in line: converted=True
        m = re.search(r'frame=(\d+) death id=(\d+) team=1 unit=(\w+)', line)
        if m and int(m[1]) >= frame: deaths.setdefault(m[3], []).append(int(m[2]))
        m = re.search(r'frame=(\d+) unit id=(\d+) unit=\w+ x=(\d+) z=(\d+)', line)
        if m and int(m[2]) in members and int(m[1]) >= frame:
            f, unit, x, z = map(int, m.groups())
            positions.setdefault(f, []).append((x, z))
    home, end = cfg['starts'][0], cfg['starts'][1]
    dx, dz = end[0]-home[0], end[1]-home[1]
    length2 = dx*dx+dz*dz
    progress = {f:statistics.median(((x-home[0])*dx+(z-home[1])*dz)/length2 for x,z in rows)
                for f,rows in positions.items() if len(rows) >= 5}
    first = progress[min(progress)] if progress else None
    last = max(progress.values()) if progress else None
    if first is None or last-first < .15: failures.append('no independently observed advance down the lane')
    if not deaths.get('corllt'): failures.append('no frontline static killed after conversion')
    if not deaths.get('corsolar'): failures.append('no backline economy killed after conversion')
    if cfg.get('require_enemy_commander_kill') and not any(deaths.get(name) for name in ('armcom','corcom','legcom')):
        failures.append('visible enemy commander not killed after conversion')
    pre_conversion=brush_losses_before_breakthrough(text)
    failures+=pre_conversion['failures']
    adjacent_kills=[]
    adjacent=cfg.get('adjacent_economy')
    if adjacent:
        x,z=adjacent['centre']
        for unit in deaths.get('corsolar',[]):
            at=spawn_positions.get(unit)
            if at and (at[0]-x)**2+(at[1]-z)**2<=adjacent['radius']**2:adjacent_kills.append(unit)
        if len(adjacent_kills)<adjacent['minimum_kills']:failures.append('adjacent backline economy not cleared')
    if re.search(r'SQUAD: release squad='+str(squad)+r'\b', text): failures.append('assault group released during scenario')
    completed_lane=bool(re.search(r'\[BattleSquads\] squad '+str(squad)+r' chain: reached the end of its lane',text))
    next_backline=bool(re.search(r'\[BattleSquads\] squad '+str(squad)+r' chain: attacks (corridor|lane) \d+ next',text))
    if not completed_lane or not next_backline: failures.append('missing lane completion and adjacent lane/corridor handoff')
    return dict(passed=not failures, failures=failures, squad=squad, frame=frame,
                recorded_own=own, recorded_defenders=enemy, ratio=ratio, conversion_members=size,
                observed_initial_progress=first, furthest_median_progress=last, completed_lane=completed_lane, next_backline=next_backline,
                pre_conversion_pass_losses=pre_conversion['loss_fractions'],adjacent_economy_kills=adjacent_kills,
                enemy_deaths_after_conversion={k:len(v) for k,v in deaths.items()})


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    result = analyze((args.directory/'infolog.txt').read_text(errors='replace'),
                     json.loads((args.directory/'ranged-arena.json').read_text()))
    print(json.dumps(result, indent=2))
    raise SystemExit(not result['passed'])
