"""Read-only engine velocity, command and preferred-target evidence for Brush Guard."""
import argparse
import json
import re
import statistics
import math
import bisect
from pathlib import Path


def analyze(text):
    owners, phases, cohorts, samples = {}, {}, {}, {2: [], 3: []}
    positions, cohort_sizes = {2: {}, 3: {}}, {}
    outside, observations, preferred, selections, shots, firing, limits = [], [], 0, 0, set(), [], {}
    exposed=[]
    reach_events,source_selections={},[]
    for line in text.splitlines():
        reach=re.search(r'frame=(\d+) defensive_reach id=(\d+) target=(\d+) inrange=(\d+)',line)
        if reach:
            f,u,t,inside=map(int,reach.groups());reach_events.setdefault((u,t),[]).append((f,inside))
        source=re.search(r'DEFENSE: preferred squad=(\d+) id=(\d+) target=(\d+) action=select frame=(\d+)',line)
        if source:
            squad,u,t,f=map(int,source.groups());source_selections.append(dict(frame=f,unit=u,target=t))
        m = re.search(r'member squad=(\d+) id=(\d+) unit=(\w+)', line)
        if m: owners[int(m[2])] = int(m[1])
        m = re.search(r'SQUAD: release squad=(\d+)\b', line)
        if m:
            released=int(m[1])
            owners={unit:squad for unit,squad in owners.items() if squad!=released}
            phases.pop(released,None);cohorts.pop(released,None)
        m = re.search(r'SQUAD: taken squad=(\d+) unit=(\d+)\b', line)
        if m and owners.get(int(m[2]))==int(m[1]):owners.pop(int(m[2]),None)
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
        m = re.search(r'frame=(\d+) unit id=(\d+) unit=\w+ x=(-?[\d.]+) z=(-?[\d.]+)', line)
        if m:
            frame,unit=map(int,m.group(1,2));squad=owners.get(unit)
            phase,entered=phases.get(squad,(-1,frame))
            if phase in positions and unit in cohorts.get(squad,()):
                positions[phase].setdefault((squad,frame),{})[unit]=tuple(map(float,m.group(3,4)))
                cohort_sizes[squad,frame]=len(cohorts[squad])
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
        exposure=re.search(r' exposed=(\d+)',line)
        queue=re.search(r' queued_moves=(\d+)',line)
        if phase in (1,2,3) and unit in cohorts.get(squad,()) and maximum>0 and exposure and exposure[1]=='1':
            exposed.append(dict(frame=frame,unit=unit,speed=speed,maximum=maximum,command=command,fire=fire,phase=phase,queued_moves=int(queue[1]) if queue else -1))
        if phase in (1, 2, 3) and (frame, unit) in shots and maximum > 0: firing.append((frame, squad, speed, maximum))
        if phase in samples and unit in cohorts.get(squad, ()) and maximum > 0:
            samples[phase].append(dict(frame=frame, unit=unit, speed=speed, maximum=maximum, command=command, fire=fire))
    results = {}
    for phase, rows in samples.items():
        slowest = min((r['maximum'] for r in rows), default=0)
        centre_speeds,centre_fractions,radii=[],[],[]
        previous=None
        for (squad,frame),current in sorted(positions[phase].items()):
            if len(current)>=3:
                x=statistics.mean(p[0] for p in current.values());z=statistics.mean(p[1] for p in current.values())
                spread=sorted(math.hypot(p[0]-x,p[1]-z) for p in current.values())
                radii.append(spread[math.ceil(len(spread)*.9)-1])
            if previous is not None:
                old_squad,old_frame,old=previous
                common=current.keys()&old.keys()
                # Same living starting cohort at both endpoints. Recruits or
                # casualties must not manufacture progress by moving the mean.
                if old_squad==squad and 0<frame-old_frame<=60 and len(common)>=max(3,cohort_sizes[squad,frame]//2+1):
                    dx=statistics.mean(current[u][0]-old[u][0] for u in common)
                    dz=statistics.mean(current[u][1]-old[u][1] for u in common)
                    velocity=math.hypot(dx,dz)*30/(frame-old_frame)
                    maximum=min(limits.get((frame,squad),0),limits.get((old_frame,squad),0))
                    if maximum>0:centre_speeds.append(velocity);centre_fractions.append(velocity/maximum)
            previous=squad,frame,current
        results['sweep' if phase == 2 else 'peel'] = dict(
            samples=len(rows), slowest_max_speed=slowest,
            median_speed=statistics.median(r['speed'] for r in rows) if rows else None,
            median_fraction_of_own_max=statistics.median(r['speed']/r['maximum'] for r in rows) if rows else None,
            median_fraction_of_slowest_max=statistics.median(r['speed']/slowest for r in rows) if rows else None,
            move_fraction=sum(r['command'] == 10 for r in rows)/len(rows) if rows else None,
            open_fire_fraction=sum(r['fire'] >= 2 for r in rows)/len(rows) if rows else None,
            centroid_samples=len(centre_speeds),median_centroid_speed=statistics.median(centre_speeds) if centre_speeds else None,
            median_centroid_fraction_of_slowest=statistics.median(centre_fractions) if centre_fractions else None,
            median_observed_cohort_radius90=statistics.median(radii) if radii else None)
    exposure_slowest=min((r['maximum'] for r in exposed),default=0)
    source_outside,source_unknown=[],[]
    for events in reach_events.values():events.sort()
    for selection in source_selections:
        events=reach_events.get((selection['unit'],selection['target']),[])
        index=bisect.bisect_right(events,(selection['frame'],1))-1
        if index<0:source_unknown.append(selection)
        elif not events[index][1]:source_outside.append(selection)
    return dict(schema='defensive-motion-v4',phases=results, commander_preferred_samples=preferred, commander_selection_samples=selections,
                source_selection_samples=len(source_selections),source_selection_outside_range=source_outside,
                source_selection_unknown_range=source_unknown,engine_reach_changes=sum(map(len,reach_events.values())),
                exposure=dict(samples=len(exposed),move_fraction=sum(r['command']==10 for r in exposed)/len(exposed) if exposed else None,
                              paired_move_samples=sum(r['queued_moves']==2 for r in exposed),
                              non_move_samples=[dict(frame=r['frame'],unit=r['unit'],command=r['command'],phase=r['phase']) for r in exposed if r['command']!=10],
                              open_fire_fraction=sum(r['fire']>=2 for r in exposed)/len(exposed) if exposed else None,
                              median_fraction_of_slowest_max=statistics.median(r['speed']/exposure_slowest for r in exposed) if exposed else None),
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
    if cfg.get('commander_selection_range_audit'):
        result['failures']=[]
        if not result['source_selection_samples'] or not result['engine_reach_changes']:result['failures'].append('missing source selection or engine range evidence')
        if result['source_selection_outside_range']:result['failures'].append('AI selected commander outside engine range at send time')
        if result['source_selection_unknown_range']:result['failures'].append('AI selection without preceding independent range observation')
        result['activation_scope']='outside_range retains every late gadget activation; source_selection_outside_range audits every actual AI SELECT send against per-frame engine reach'
    else:result['failures']=['commander selected outside engine range'] if result['outside_range'] else []
    if cfg.get('expect_commander_selection') and not result['commander_selection_samples']:
        result['failures'].append('no commander selection observations')
    print(json.dumps(result, indent=2))
    raise SystemExit(bool(result['failures']))
