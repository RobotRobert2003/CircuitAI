"""Artillery snipe headless test (owner 2026-11-03, test only).

Full Metal Plate (flat). Team 0: the AI under test (FRONT, cortex, isolated,
experimental_balanced) gets Thanatos, Arbiter, Boreas, Negotiator and
Ambassador artillery by cheat give. Team 1: the host, a real player on its own
ally team; its commander self-destructs and widgets/arty_snipe_fixture.lua
gives it a Persecutor (cortoast) ringed by Bulwark, Pulsar, HLT and Twin Guard.
--mode seen: the AI has global LOS all game. --mode ghost: global LOS only
until --los-off seconds, so the cluster is a set of ghost images after that.
Pass: "CONFIG ... artillery snipe enabled", SNIPE start/prep/fired/done lines,
no script errors; the RESULT line says whether the Persecutor died and which
artillery died to what.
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
AI_START = (1536, 768)
HOST_START = (11800, 11800)
CLUSTER = (6800, 5200)
ARTY_AT = (3400, 2600)
# ghost mode: given after LOS goes off, about 2100 from the Persecutor (inside its reach + trigger_distance),
# because the native controller does not walk artillery toward ghost-only targets from far away
ARTY_NEAR = (CLUSTER[0] - 1500, CLUSTER[1] - 1500)
PORC = [('cortoast', 0, 0), ('cordoom', -260, -260), ('armanni', -260, 260), ('corhlt', -420, 0),
        ('corhllt', -330, 140), ('corhllt', -330, -140), ('armhlt', 0, -380), ('armhlt', 0, 380)]
ARTY = [('leghrk', 0, 0), ('leghrk', 80, 0), ('corhrk', 0, 80), ('corhrk', 80, 80), ('legavroc', 160, 0),
        ('corvroc', 160, 80), ('armmerl', 0, 160), ('armmerl', 80, 160)]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--dir', required=True)
    p.add_argument('--dll', required=True)
    p.add_argument('--data', type=Path, default=ROOT / 'data')
    p.add_argument('--mode', choices=['seen', 'ghost'], required=True)
    p.add_argument('--minutes', type=float, default=10)
    p.add_argument('--wall-minutes', type=float, default=25)
    p.add_argument('--los-off', type=int, default=25, help='ghost mode: game seconds when global LOS goes off')
    p.add_argument('--extra', default='', help='host units at absolute spots, "def,x,z;def,x,z" (e.g. a parked commander or Tremor for the artillery_commander priority)')
    p.add_argument('--damage', default='', help='pre-damage host porc, "def:healthPct,..." (e.g. cortoast:18,armanni:20; BAR dev sethealth, cheats on)')
    p.add_argument('--pulsar-offset', default='', help='"dx,dz": the Pulsar (armanni) moved to this offset from the Persecutor (e.g. -1131,1131 for a ~0.3 half-disc share)')
    p.add_argument('--arty-list', default='', help='kill test: "def:N" shooters replace the 8-unit artillery group (e.g. legavroc:3)')
    p.add_argument('--target', default='', help='kill test: a single host structure at the cluster centre replaces the porc cluster (e.g. cortoast)')
    p.add_argument('--radar', action='store_true', help='kill test: give the AI a radar tower 1700 from the target (radar dot, no LOS)')
    p.add_argument('--ai-extra', default='', help='AI units at absolute spots, "def,x,z;..." (e.g. an armeyes camera for a live Persecutor next to a ghost Pulsar, or extra artillery)')
    p.add_argument('--main-at', default='', help='"x,z": where the artillery group is given instead of the default spot')
    p.add_argument('--kill-at', type=int, default=0, help='ghost-gone test: game second the host self-destructs the target (while out of the AI LOS)')
    p.add_argument('--los-again', type=int, default=0, help='ghost-gone test: game second global LOS comes back for the AI (the spot is seen empty)')
    p.add_argument('--protect', action='store_true', help='ghost-gone test: the target is healed to full on every hit, so only its self-destruct kills it')
    p.add_argument('--reveal-at', type=int, default=0, help='ghost-gone test: game second the AI gets an armeyes camera 350 from the target (real unit LOS; globallos does not reach the AI LOS map)')
    p.add_argument('--extra-at', type=int, default=0, help='lock test: game second the --extra host units are given (default with the porc), e.g. a commander walking into range later')
    p.add_argument('--no-los', action='store_true', help='radar dot test: the AI never gets global LOS (targets stay unidentified radar dots)')
    p.add_argument('--extra-move', default='', help='radar dot test: "x,z" the --extra host units are ordered to move to, 1 s after they are given')
    p.add_argument('--radar-at', type=int, default=0, help='re-sighting test: game second the --radar tower is given (default with the artillery)')
    p.add_argument('--radar-off', type=int, default=0, help='re-sighting test: game second the AI radar towers are destroyed (the target goes dark again)')
    p.add_argument('--hold-fire', action='store_true', help='volley count test: the host porc is set to hold fire, so the artillery lives to fire every volley')
    p.add_argument('--host-blind', action='store_true', help='volley count test: the host gets no global LOS, so its porc cannot see (and shoot) the artillery; count volleys from the AI log')
    p.add_argument('--off-defs', default='', help='closed-popup test (owner 2026-12-12): host defs switched OFF after placement so they close armored, "cordoom,armanni"')
    p.add_argument('--on-at', type=int, default=0, help='closed-popup test: game second the --off-defs units are switched back on')
    p.add_argument('--stage-only', action='store_true')
    p.add_argument('--second-ai', action='store_true', help='ally test (owner 2026-11-23): a second BARb (team 2, same ally team, same DLL); --ai-extra "def,x,z,2" gives it units')
    p.add_argument('--speed', type=float, default=10)
    p.add_argument('--bonus', default='', help='handicap percent for the AI under test (standing headless rule: 50)')
    p.add_argument('--scout-withdraw', action='store_true', help='Real scout reveals the target then withdraws before artillery arrives')
    a = p.parse_args()
    os.environ["BAR_PLAYTEST_LOW_PRIORITY"] = "1"
    d = Path(a.dir).resolve(); d.mkdir(parents=True, exist_ok=True)
    minutes = a.minutes
    check = d / 'checks.json'
    check.write_text(json.dumps({'stop_minute': minutes, 'expect': [
        {'key':'observer','pattern':r'\[ArtySnipe\] host team=', 'by_minute':0.1, 'scope':'any'},
        {'key': 'done', 'pattern': r'\[ArtySnipe\] DONE', 'by_minute': minutes, 'scope': 'any'}],
        'forbid': [{'key': 'script', 'pattern': r': ERR\s+:|SCRIPT CRASH|Lib exception|\[ArtySnipe\] ERROR', 'scope': 'any'}]}, indent=2))
    cmd = [sys.executable, str(HERE / 'playtest.py')]
    stage = cmd + ['stage', '--dir', str(d), '--dll', a.dll, '--data', str(a.data), '--map', MAP,
                   '--map-file', str(ROOT / 'data/script/src/maps/full_metal_plate.as'),
                   '--role', 'FRONT', '--roles', 'FRONT', '--side', 'cortex', '--isolated',
                   '--modoption', 'deathmode=neverend', '--modoption', 'allowunitcontrolwidgets=1',
                   '--ai-option', 'profile=experimental_balanced',
                   '--mode', 'fast', '--speed', str(a.speed), '--minutes', str(minutes), '--headless', '--lean-render',
                   '--extra-widget', str(HERE / 'widgets/arty_snipe_fixture.lua')]
    if a.bonus:
        stage += ['--bonus', a.bonus]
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
    if a.second_ai:
        hcap = ('Handicap=%s; ' % a.bonus) if a.bonus else ''
        s = s[:s.rfind('}')] + ('\t[TEAM2] { AllyTeam=0; TeamLeader=0; Side=armada; RgbColor=0.9 0.6 0.1; StartPosX=2600; StartPosZ=768; %s}\n'
             '\t[AI1] { ShortName=BARbTest; Version=test; Name=BARbTest-front-1; Team=2; Host=0; IsFromDemo=0; [OPTIONS] { profile=experimental_balanced; } }\n}\n') % hcap
    if a.scout_withdraw:
        s = s[:s.rfind('}')] + '\n[TEAM2] { TeamLeader=0; AllyTeam=0; Side=armada; RgbColor=0.2 0.8 0.8; StartPosX=64; StartPosZ=64; }\n}\n'
    script.write_text(s, encoding='utf-8')
    (d / 'LuaUI/Config').mkdir(parents=True, exist_ok=True)
    porc = PORC
    arty = ARTY
    if a.target:
        porc = [(a.target, 0, 0)]
    if a.arty_list:
        adef, n = a.arty_list.split(':')
        arty = [(adef, 80 * (i % 3), 80 * (i // 3)) for i in range(int(n))]
    if a.pulsar_offset:
        dx, dz = (int(v) for v in a.pulsar_offset.split(','))
        porc = [('armanni', dx, dz) if r[0] == 'armanni' else r for r in PORC]
    lua = lambda rows: '{' + ','.join('{"%s",%d,%d}' % r for r in rows) + '}'
    defs = '{' + ','.join('%s=true' % r[0] for r in arty) + '}'
    extra = [tuple(int(v) if i else v for i, v in enumerate(e.split(','))) for e in a.extra.split(';') if e]
    ghost = a.mode == 'ghost'
    at = ARTY_NEAR if ghost else ARTY_AT
    if a.main_at:
        at = tuple(int(v) for v in a.main_at.split(','))
    conf = ('return {mode="%s", cx=%d, cz=%d, ax=%d, az=%d, porc=%s, arty=%s, artyDefs=%s, placeAt=300, artyAt=%d, '
            'hostBlind=%s, holdFire=%s, radarAt=%s, radarOffAt=%s, losOnAt=%s, extraMove=%s, extraAt=%s, revealAt=%s, protect=%s, killAt=%s, losAgainAt=%s, aiRadar=%s, aiExtra=%s, extra=%s, extraDefs=%s, damage=%s, %stimeoutMin=%d, afterKill=60}\n') % (
        a.mode, CLUSTER[0], CLUSTER[1], at[0], at[1], lua(porc), lua(arty), defs, a.los_off * 30 + 60 if ghost else 360, 'true' if a.host_blind else 'false', 'true' if a.hold_fire else 'false', (a.radar_at * 30) if a.radar_at else 'nil', (a.radar_off * 30) if a.radar_off else 'nil', '-1' if a.no_los else '60', ('{%s}' % a.extra_move) if a.extra_move else 'nil', (a.extra_at * 30) if a.extra_at else 'nil', (a.reveal_at * 30) if a.reveal_at else 'nil', 'true' if a.protect else 'false', (a.kill_at * 30) if a.kill_at else 'nil', (a.los_again * 30) if a.los_again else 'nil',
        ('{%d,%d}' % (CLUSTER[0] - 1202, CLUSTER[1] - 1202)) if a.radar else 'nil',
        ('{' + ','.join(('{"%s",%d,%d,%d}' if len(r) == 4 else '{"%s",%d,%d}') % r for r in [tuple(int(v) if i else v for i, v in enumerate(e.split(','))) for e in a.ai_extra.split(';') if e]) + '}'), lua(extra), '{' + ''.join('%s=true,' % e[0] for e in extra) + '}',
        '{' + ''.join('%s=%s,' % tuple(kv.split(':')) for kv in a.damage.split(',') if kv) + '}',
        ('losOffAt=%d, ' % (a.los_off * 30)) if a.mode == 'ghost' else '', int(minutes))
    if a.scout_withdraw:
        conf = conf.replace('return {', 'return {scoutWithdraw=true,', 1).replace('losOnAt=60', 'losOnAt=-1')
    if a.off_defs:
        conf = conf.replace('return {', 'return {offDefs={%s},%s' % (','.join('%s=true' % x for x in a.off_defs.split(',') if x), ('onAt=%d,' % (a.on_at * 30)) if a.on_at else ''), 1)
    (d / 'LuaUI/Config/arty_snipe.lua').write_text(conf)
    (d / 'scenario.json').write_text(json.dumps({'dll': a.dll, 'map': MAP, 'mode': a.mode, 'cluster': CLUSTER,
        'arty_at': at, 'porc': porc, 'arty': arty, 'radar': a.radar, }, indent=2))
    if a.stage_only:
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
