"""T3 laser engagement arena (owner 2026-12-07, test only). Adapted from run_t3arty_arena.py.

All That Glitters 12-07: AI 8's Juggernauts (corkorg) hit Daedalus with rockets only and never closed to
beam laser range. Owner: Juggernauts and Titans (armbanth) engage at their second-longest weapon (beam
laser), stand-off 98% of its true height-aware reach (behaviour "engage_weapon", CEngageMicro).

Full Metal Plate 1.7. Team 0: the AI under test (FRONT, cortex, isolated, experimental_balanced, global LOS)
gets the heavies at its "gantry" by cheat give. Team 1: the host, a real player on its own ally team; its
commander is removed and widgets/t3_laser_arena_fixture.lua gives it the scenario's targets on hold position
(fire at will) along the diagonal plus a base far behind them (so the AI has somewhere to go).

--scenario daedalus : 2 Daedalus (legerailtank, rail 1000: outranges rockets and laser), the 12-07 case
--scenario peewee   : 6 Peewees (armpw) on hold ~950-1000 from the heavies, the 12-07 replay stall (rocket reach, not laser)
--scenario porc     : 3 Overwatch (armhlt) + 1 Warden (corhlt), range 620: both weapons outrange them

Measured by the fixture ([T3Laser] lines): volleys of each weapon, distance to the nearest host unit at each
volley, and stall = seconds still while the nearest host unit is inside rocket reach but outside laser reach.
The AI writes [EngageMicro] / [EngageWeapon] lines. Default: stage only (launch the script.txt through
BAR/scripts/headless-slot.ps1, hidden, x10, bonus 50); --launch runs it through playtest.py instead.
"""
import os
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

MAP = 'Full Metal Plate 1.7'
HOST_START = (11800, 11800)
GANTRY = (2200, 1800)
UNITS = ['corkorg', 'corkorg', 'armbanth', 'armbanth']


def at(along, side):
    """along the diagonal from the gantry toward the host: u = (0.707, 0.707), perpendicular v = (0.707, -0.707)"""
    return (GANTRY[0] + 0.7071 * (along + side), GANTRY[1] + 0.7071 * (along - side))


SCENARIOS = {
    'daedalus': [('legerailtank',) + tuple(int(c) for c in at(1900, s)) for s in (-250, 250)],
    'peewee': [('armpw',) + tuple(int(c) for c in at(1000, s)) for s in (-480, -240, 0, 240, 480, 720)],
    'porc': [('armhlt',) + tuple(int(c) for c in at(1900, s)) for s in (-360, 0, 360)] + [('corhlt',) + tuple(int(c) for c in at(2000, 180))],
}
BASE = [(['armfus', 'armalab', 'armavp', 'armfus'][j], 8600 + i * 420, 8600 + j * 420) for i in range(3) for j in range(4)]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--dir', required=True)
    p.add_argument('--dll', required=True)
    p.add_argument('--data', type=Path, default=ROOT / 'data')
    p.add_argument('--scenario', choices=sorted(SCENARIOS), required=True)
    p.add_argument('--units', default='', help='comma-separated AI unit defs given at the gantry (default: 2 corkorg + 2 armbanth)')
    p.add_argument('--watch-minutes', type=float, default=6, help='game minutes measured after the units are given')
    p.add_argument('--wall-minutes', type=float, default=30)
    p.add_argument('--speed', type=float, default=10)
    p.add_argument('--bonus', default='50', help='handicap percent for the AI team')
    p.add_argument('--launch', action='store_true', help='launch and watch through playtest.py (default: stage only)')
    p.add_argument('--blind', action='store_true', help='no global LOS for the AI: its heavies meet the targets on their own way '
                   '(FIGHT orders: the engine stops them at the first weapon that reaches, the 12-07 failure)')
    a = p.parse_args()
    units_list = [u.strip() for u in a.units.split(',') if u.strip()] or UNITS
    targets = SCENARIOS[a.scenario]
    os.environ["BAR_PLAYTEST_LOW_PRIORITY"] = "1"
    d = Path(a.dir).resolve(); d.mkdir(parents=True, exist_ok=True)
    place_at, units_at = 300, 600
    minutes = units_at / 30 / 60 + a.watch_minutes + 0.5
    check = d / 'checks.json'
    check.write_text(json.dumps({'stop_minute': minutes, 'expect': [
        {'key': 'observer', 'pattern': r'\[T3Laser\] host team=', 'by_minute': 0.1, 'scope': 'any'},
        {'key': 'done', 'pattern': r'\[T3Laser\] DONE', 'by_minute': minutes, 'scope': 'any'}],
        'forbid': [{'key': 'script', 'pattern': r': ERR\s+:|SCRIPT CRASH|Lib exception', 'scope': 'any'}]}, indent=2))
    cmd = [sys.executable, str(HERE / 'playtest.py')]
    stage = cmd + ['stage', '--dir', str(d), '--dll', a.dll, '--data', str(a.data), '--map', MAP,
                   '--map-file', str(ROOT / 'data/script/src/maps/full_metal_plate.as'),
                   '--role', 'FRONT', '--roles', 'FRONT', '--side', 'cortex', '--isolated',
                   '--modoption', 'deathmode=neverend', '--modoption', 'allowunitcontrolwidgets=1',
                   '--ai-option', 'profile=experimental_balanced', '--bonus', str(a.bonus),
                   '--mode', 'fast', '--speed', str(a.speed), '--minutes', str(minutes), '--headless', '--lean-render',
                   '--extra-widget', str(HERE / 'widgets/t3_laser_arena_fixture.lua')]
    subprocess.run(stage, cwd=ROOT, check=True)
    script = d / 'script.txt'
    s = script.read_text(encoding='utf-8')
    m = re.search(r'\[PLAYER0\] \{ Name=Playtest; Spectator=1; Team=(\d+);', s)
    if not m:
        raise ValueError('host player line changed in script.txt')
    t = m.group(1)
    s = s.replace('Spectator=1; Team=%s;' % t, 'Spectator=0; Team=%s;' % t, 1)
    s, n = re.subn(r'(\[TEAM%s\] \{ AllyTeam=2; TeamLeader=0; Side=armada; RgbColor=[^;]*; )StartPosX=64; StartPosZ=64;' % t,
                   r'\g<1>StartPosX=%d; StartPosZ=%d;' % HOST_START, s)
    if n != 1:
        raise ValueError('host team line changed in script.txt')
    script.write_text(s, encoding='utf-8')
    (d / 'LuaUI/Config').mkdir(parents=True, exist_ok=True)
    lua = lambda rows: '{' + ','.join('{"%s",%d,%d}' % r for r in rows) + '}'
    units = [(u, GANTRY[0] + 160 * (i % 4), GANTRY[1] + 180 * (i // 4)) for i, u in enumerate(units_list)]
    conf = ('return {scenario="%s", placeAt=%d, unitsAt=%d, watchSec=%d, losOnAt=%s, targets=%s, base=%s, units=%s, '
            'targetDefs={%s}}\n') % (a.scenario + ('-blind' if a.blind else ''), place_at, units_at, int(a.watch_minutes * 60), 'nil' if a.blind else '60', lua(targets), lua(BASE), lua(units),
                                     ''.join('%s=true,' % r[0] for r in {(r[0],) for r in targets}))
    (d / 'LuaUI/Config/t3_laser_arena.lua').write_text(conf)
    (d / 'scenario.json').write_text(json.dumps({'dll': a.dll, 'map': MAP, 'scenario': a.scenario, 'gantry': GANTRY,
                                                 'units': units, 'targets': targets, 'base': BASE, 'units_at': units_at}, indent=2))
    if not a.launch:
        print(script)
        return 0
    from playtest import running_pids
    watch = cmd + ['watch', '--dir', str(d), '--role', 'FRONT', '--checks', str(check),
                   '--minutes', str(minutes), '--wall-minutes', str(a.wall_minutes), '--stop-when-met', '--play-decided']
    try:
        subprocess.run(cmd + ['launch', '--dir', str(d), '--headless'], cwd=ROOT, check=True)
        return subprocess.run(watch, cwd=ROOT).returncode
    finally:
        if running_pids(d):
            subprocess.run(cmd + ['stop', '--dir', str(d)], cwd=ROOT, check=False)


if __name__ == '__main__':
    raise SystemExit(main())
