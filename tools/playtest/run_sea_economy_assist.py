"""Supplied shared-project acceptance; not a natural T2 timing benchmark."""
import argparse
import shutil
import subprocess
import sys
from pathlib import Path

import playtest
import storage


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dll', type=Path, required=True)
    parser.add_argument('--data', type=Path, default=playtest.REPO / 'data')
    parser.add_argument('--engine', default='recoil_2026.07.04')
    parser.add_argument('--mode', choices=('fast', 'visual', 'performance'), default='fast')
    parser.add_argument('--headless', action='store_true')
    parser.add_argument('--assist-off', action='store_true')
    parser.add_argument('--priority-chain', action='store_true',
                        help='Exercise the production priority function with competing worker-group demand suppressed')
    args = parser.parse_args()
    directory = storage.allocate('sea', 'economy', 'shared-projects', 'glacial', 'supplied', seed=1911)
    print('SEA_ASSIST_DIRECTORY=' + str(directory), flush=True)
    map_file = directory / 'fixture-map.as'
    map_file.write_text(
        'StartSpot(AIFloat3(2300,0,4400), AiRole::SEA, false),\n'
        'StartSpot(AIFloat3(12925,0,4000), AiRole::SEA, false),\n'
    )
    command = [sys.executable, str(playtest.HERE / 'playtest.py')]
    stage = command + [
        'stage', '--dir', str(directory), '--dll', str(args.dll), '--data', str(args.data),
        '--map', 'Glacial Gap v1.1', '--map-file', str(map_file),
        '--role', 'SEA', '--roles', 'SEA', '--side', 'armada', '--isolated',
        '--ai-option', 'profile=experimental_balanced', '--ai-option', 'random_seed=1911',
        '--engine', args.engine, '--mode', args.mode, '--speed', '20',
        '--minutes', '6', '--shots', '1@1500@1600:4500,1.6@1500@1700:4500' if args.mode == 'visual' else '',
        '--bonus', '0', '--modoption', 'startmetal=10000', '--modoption', 'startmetalstorage=20000',
        '--modoption', 'startenergy=100000', '--modoption', 'startenergystorage=100000',
        '--set', 'Sea.AssistEconomyProjects=' + ('false' if args.assist_off else 'true'),
        '--set', 'Sea.ReclaimTidalsForT2=false',
    ]
    if args.headless:
        stage.append('--headless')
    for widget in ('dense_economy_watch.lua', 'sea_economy_assist_watch.lua', 'workforce_perf_watch.lua'):
        stage += ['--extra-widget', str(playtest.HERE / 'widgets' / widget)]
    subprocess.run(stage, check=True)
    source = directory / 'AI' / 'Skirmish' / 'BARbTest' / 'test' / 'script' / 'src'
    shutil.copy2(playtest.HERE / 'sea_economy_assist_probe.as', source / 'roles' / 'sea_economy_assist_probe.as')
    if args.priority_chain:
        probe = source / 'roles' / 'sea_economy_assist_probe.as'
        text = probe.read_text()
        probe.write_text(text.replace('bool priorityChain=false;', 'bool priorityChain=true;', 1))
    for name, method in (('builder', 'MakeTask'), ('factory', 'Produce')):
        path = source / 'manager' / (name + '.as')
        text = path.read_text()
        start = text.index('{', text.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)')) + 1
        path.write_text('#include "../roles/sea_economy_assist_probe.as"\n' + text[:start]
                        + '\n if (ai.frame>=0) return SeaEconomyAssistProbe::' + method + '(u);\n'
                        + text[start:])
    config = directory / 'LuaUI' / 'Config'
    config.mkdir(parents=True, exist_ok=True)
    (config / 'dense_economy.lua').write_text('return {counts={},support=false}\n')
    checks = 'sea/layout/economy-assist-control.json' if args.assist_off else 'sea/layout/economy-assist.json'
    launch = command + ['launch', '--dir', str(directory), '--engine', args.engine]
    if args.headless:
        launch.append('--headless')
    try:
        subprocess.run(launch, check=True)
        return subprocess.run(command + [
            'watch', '--dir', str(directory), '--role', 'SEA', '--checks', checks,
            '--minutes', '6', '--wall-minutes', '4',
        ]).returncode
    finally:
        subprocess.run(command + ['stop', '--dir', str(directory)], check=True)


if __name__ == '__main__':
    sys.exit(main())
