"""Isolated SEA combat fixtures. Assets are supplied; AI alone commands combat."""
from script_settings import role_settings_path
import argparse, hashlib, json, re, subprocess, sys, os, math
from pathlib import Path
import playtest, storage
from air_arena import lua
from sea_tempo_benchmark import summarize, audit
from sea_progression_audit import audit as audit_progression

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]


def audit_retreat(text):
    """Correlate a fresh policy hint, health retreat and an actual MOVE endpoint.

    This proves native staging admission/dispatch, not arrival, survival or
    repair. State sampling can follow the native order by up to one second.
    """
    hints={}; moves={}; states=[]
    for line in text.splitlines():
        match=re.search(r'\[f=0*(\d+)\]',line)
        if not match:continue
        frame=int(match[1]); fields=dict(re.findall(r'(\w+)=([^\s]+)',line))
        if '[RetreatProbe] waypoint' in line:
            hints.setdefault(fields['ship'],[]).append((frame,float(fields['x']),float(fields['z'])))
        elif '[RetreatProbe] state' in line and fields.get('retreat')=='true':
            states.append((fields['ship'],frame))
        elif '[SeaArena]' in line and ' move ' in line:
            moves.setdefault(fields['id'],[]).append((frame,float(fields['x']),float(fields['z'])))
    evidence=[]
    for unit,frame in states:
        prior=[hint for hint in hints.get(unit,[]) if hint[0]<=frame]
        if not prior:continue
        hint=prior[-1]
        if frame-hint[0]>=45*30:continue
        for command,x,z in moves.get(unit,[]):
            distance=((x-hint[1])**2+(z-hint[2])**2)**.5
            if frame-30<=command<=frame+60 and distance<=129:
                evidence.append(dict(unit=unit,retreat_frame=frame,command_frame=command,
                                     hint_frame=hint[0],endpoint_error=distance))
                break
    return ([] if evidence else ['No fresh retreat hint matched a native withdrawal MOVE'],evidence)

def audit_pressure(text,spec):
    failures=[]; steps=[]; resumes=0
    for line in text.splitlines():
        if '[SEA][SquadPressure]' in line and ' resume ships=' in line:
            resumes+=1
        if '[SEA][Squad]' not in line or 'pressure ' not in line or ' step ' not in line:
            continue
        fields=dict(re.findall(r'(\w+)=(-?\d+)',line))
        distance=int(fields.get('pressureDistance','-1'))
        steps.append(distance)
        if int(fields.get('joined','0'))<=0 or int(fields.get('live','0'))<=0:
            failures.append('Pressure step cleared fleet membership')
        if distance<spec['minimum_step']:
            failures.append(f'Pressure step {distance} is shorter than {spec["minimum_step"]}')
        if distance>spec['maximum_step']:
            failures.append(f'Pressure step {distance} exceeds {spec["maximum_step"]}')
    if not steps: failures.append('No bounded pressure step was observed')
    if re.search(r'\[SEA\]\[Squad\].* fallback outmatched',text):
        failures.append('Ordinary pressure dissolved the fleet into full fallback')
    return failures,dict(pressure_steps=steps,resumes=resumes)

def audit_fleet_endpoint(text):
    failures=[]; by_frame={}
    for line in text.splitlines():
        if '[SEA][Fleet]' not in line or 'fleetGoal=' not in line: continue
        team=re.search(r':T:(\d+):F:',line)
        frame=re.search(r'\[f=0*(\d+)\]',line)
        fields=dict(re.findall(r'(\w+)=(-?\d+(?:,\-?\d+)?)',line))
        if team is None or frame is None or 'goal' not in fields or 'fleetGoal' not in fields: continue
        key=(int(team.group(1)),int(frame.group(1)))
        actual=tuple(int(value) for value in fields['goal'].split(','))
        fleet=tuple(int(value) for value in fields['fleetGoal'].split(','))
        hull=re.search(r'\[SEA\]\[Fleet\] (\S+)',line)
        by_frame.setdefault(key,[]).append((hull.group(1) if hull else '?',actual,fleet,int(fields.get('inRange','0'))))
        if actual!=fleet:
            failures.append(f'{key}: cohort goal {actual} differs from fleet goal {fleet}')
    mixed=0; firing_split=0
    for key,rows in by_frame.items():
        goals={row[2] for row in rows}
        hulls={row[0] for row in rows}
        if len(hulls)>1 and len(goals)==1: mixed+=1
        if len(hulls)>1 and len(goals)==1 and {row[3] for row in rows}=={0,1}: firing_split+=1
    if mixed==0: failures.append('No same-frame mixed-hull fleet endpoint was observed')
    return failures,dict(mixed_endpoint_frames=mixed,range_specific_fire_frames=firing_split)

def audit_native_surface(text):
    failures=[]; owners=[]; mixed_tasks=0; gathers=0; releases=[]; focuses=[]; targets=[]; recalls=[]
    aa_escorts=set()
    failure_floors={}
    for line in text.splitlines():
        if '[SEA][NativeSurface] route-owner violation' in line:
            failures.append('Native surface ship remained on scripted CRouteTask')
        match=re.search(r'\[SEA\]\[NativeSurface\] owner=native ships=(\d+) attack=(\d+) defend=(\d+) route=(\d+)',line)
        if match:
            sample=tuple(int(value) for value in match.groups())
            owners.append(sample)
            if sample[3]!=0:
                failures.append(f'Native owner census reported {sample[3]} route-owned ships')
        task=re.search(r'\[SEA\]\[NativeSurfaceTask\].*units=(\d+) mixed=([01]) defs=',line)
        if task and int(task.group(1))>=2 and task.group(2)=='1': mixed_tasks+=1
        if '[SEA][NativeWave]' in line and ' gather=' in line: gathers+=1
        focus=re.search(r'\[SEA\]\[NativeWaveFocus\] team=(\d+) body=(\d+) focus=(-?\d+),(-?\d+) radius=(\d+)',line)
        if focus:
            focuses.append(tuple(int(value) for value in focus.groups()))
        target=re.search(r'\[SEA\]\[Target\] unit=(\d+) def=(\S+) target=(\d+) range=(\d+) standoff=([0-9.]+)',line)
        if target:
            targets.append((int(target.group(1)),target.group(2),int(target.group(3)),
                            int(target.group(4)),float(target.group(5))))
        aa=re.search(r'\[SEA\]\[Escort\] (?:armaas|corarch|leganavyaaship) follows flagship=\d+ persistent=1 escort=(\d+)',line)
        if aa: aa_escorts.add(int(aa.group(1)))
        release=re.search(
            r'\[SEA\]\[NativeWave\].*release=(.+?) ships=(\d+)/(\d+) metal=(\d+) required=(\d+) enemy=(\d+) urgent=(\d+)',line)
        if release:
            reason=release.group(1); ships=int(release.group(2)); minimum=int(release.group(3))
            metal=int(release.group(4)); required=int(release.group(5))
            releases.append((reason,ships,minimum,metal,required,int(release.group(6)),int(release.group(7))))
            if ships>16:
                failures.append(f'{reason} released {ships} ships above the 16-ship operational ceiling')
            staging=re.search(r'reserve=(\d+) staged=(\d+)',line)
            if reason!='home defense':
                if staging is None:
                    failures.append(f'{reason} release omitted bounded-wave staging evidence')
                elif int(staging.group(2))<30 or int(staging.group(2))>45:
                    failures.append(f'{reason} released after {staging.group(2)} staged seconds, outside 30-45')
            body=re.search(r'\[SEA\]\[NativeWave\] team=(\d+) body=(\d+) wave=',line)
            if body:
                body_id=int(body.group(2)); floor=failure_floors.get(body_id,0)
                if floor>0 and ships<floor:
                    failures.append(f'{reason} released {ships} ships below learned failure floor {floor}')
            if ships<minimum: failures.append(f'{reason} released {ships} ships below minimum {minimum}')
            if reason not in ('home defense','muster timeout') and metal<required:
                failures.append(f'{reason} released {metal} own metal below {required} required')
        recall=re.search(r'\[SEA\]\[NativeWave\].* recall wave=(\d+) reason=([a-z]+) committed=(\d+) healthy=(\d+) live=(\d+) repairing=(\d+) next=(\d+)',line)
        if recall:
            body=re.search(r'\[SEA\]\[NativeWave\] team=(\d+) body=(\d+) recall wave=',line)
            next_floor=int(recall.group(7))
            if next_floor>16:
                failures.append(f'Recalled wave raised the next floor to invalid {next_floor} (maximum 16)')
            if body: failure_floors[int(body.group(2))]=next_floor
            recalls.append((int(recall.group(1)),recall.group(2),int(recall.group(3)),
                           int(recall.group(4)),int(recall.group(5)),int(recall.group(6)),
                           next_floor))
    if not owners: failures.append('No native surface owner census was observed')
    if owners and max(sample[0] for sample in owners)<2:
        failures.append('Native owner census never reported a multi-ship fleet')
    if owners and max(sample[1] for sample in owners)==0:
        failures.append('Native DEFEND squad never promoted to ATTACK')
    if mixed_tasks==0: failures.append('No mixed-hull native squad was observed')
    if gathers==0: failures.append('No native metal-wave gather was created')
    if not releases: failures.append('No native metal wave released')
    if not targets: failures.append('No native surface SET_TARGET order was observed')
    if len(aa_escorts)<5:
        failures.append(f'Only {len(aa_escorts)} T2 AA ships attached to the flagship; expected 5')
    return failures,dict(owner_samples=owners,mixed_native_tasks=mixed_tasks,
                         gathers=gathers,releases=releases,focuses=focuses,targets=targets,
                         recalls=recalls)


def audit_transit(text, case):
    """Physical arrival/health evidence, independent of AI decision messages."""
    spec=case['native_transit']; latest={}; maximum_queue=0
    for line in text.splitlines():
        if '[SeaArena]' not in line or ' boat ' not in line:continue
        fields=dict(re.findall(r'(\w+)=([^\s]+)',line))
        if fields.get('unit')==spec['unit'] and all(key in fields for key in ('x','z','health','maxhealth')):
            latest[fields['id']]=fields
            maximum_queue=max(maximum_queue,int(fields.get('queue',0)))
    expected=sum(g['count'] for g in case['groups'] if g['team']==0 and g['unit']==spec['unit'])
    failures=[]; x,z=spec['points'][-1]
    if 'maximum_queue' in spec and maximum_queue>spec['maximum_queue']:
        failures.append(f'INV-186: rounded straight transit queue {maximum_queue} exceeds {spec["maximum_queue"]}')
    if len(latest)!=expected:failures.append(f'Expected {expected} observed boats; got {len(latest)}')
    for unit,sample in latest.items():
        if int(sample['frame'])<90*30:failures.append(f'{unit}: missing late observation')
        if (float(sample['x'])-x)**2+(float(sample['z'])-z)**2>360**2:
            failures.append(f'{unit}: did not reach formation destination')
        if sample['health']!=sample['maxhealth']:failures.append(f'{unit}: damaged during empty-sea transit')
    return failures

def scenario_label(name, control=False):
    """Fit storage's 24-character category without merging long case names."""
    suffix='-ctrl' if control else '-cand'
    normalized=re.sub(r'[^a-z0-9]+','-',name.lower()).strip('-') or 'sea'
    if len(normalized+suffix)<=24:
        return normalized+suffix
    # The full case identity remains in sea-arena.json. Hash the unshortened
    # name: mere prefix truncation merged supported/unsupported counter cases.
    digest=hashlib.sha256(name.encode('utf-8')).hexdigest()[:8]
    return normalized[:10].rstrip('-')+'-'+digest+suffix

def frozen_actor_condition(manager, support_turrets):
    if not support_turrets:
        return 'ai.frame>=0'
    # Static nanos belong to FactoryManager, not BuilderManager. A repair
    # fixture must leave both their task selection and recovery subs active.
    return ('(SeaEconomy::ConstructorDef(u.circuitDef) || UnitHelpers::IsCommander(u.circuitDef))'
            if manager=='builder' else 'SeaEconomy::SupportedFactory(u.circuitDef)')

def apply_start_boxes(script, boxes):
    for team, box in enumerate(boxes):
        left, top, right, bottom = box
        if not (0 <= left < right <= 1 and 0 <= top < bottom <= 1): raise ValueError('Invalid normalized start box')
        replacement=f'[ALLYTEAM{team}] {{ NumAllies=0; StartRectLeft={left}; StartRectTop={top}; StartRectRight={right}; StartRectBottom={bottom}; }}'
        script,n=re.subn(r'\[ALLYTEAM'+str(team)+r'\]\s*\{[^}]*\}',lambda _: replacement,script,count=1)
        if n != 1: raise ValueError(f'Missing ally-team section for start box {team}')
    return script


def prepare(a):
    case=json.loads(storage.resolve_definition(a.case,'cases').read_text())
    if getattr(a,'mode','fast')!='visual': case['follow_shots']=[]
    label=scenario_label(case.get('name',Path(a.case).stem),a.control)
    d=storage.allocate('sea','combat',label,case.get('map_key','glacial'),'supplied',seed=a.seed)
    role=case.get('role','SEA')
    if role not in ('SEA','TACTICAL'):
        raise ValueError(f'Unsupported naval arena role: {role}')
    starts=d/'starts.as'; starts.write_text(''.join(
        f'StartSpot(AIFloat3({x},0,{z}), AiRole::{role if i==0 else "SEA"}, false),\n'
        for i,(x,z) in enumerate(case.get('starts',[[2300,4400],[4600,4400]]))))
    call=[sys.executable,str(HERE/'playtest.py')]
    subprocess.run(call+['stage','--dir',str(d),'--dll',str(a.dll),'--data',str(a.data),'--map',case.get('map','Glacial Gap v1.1'),'--map-file',str(starts),
        *(['--game',a.game] if getattr(a,'game',None) else []),'--engine',getattr(a,'engine','recoil_2026.07.04'),'--role',role,'--roles','all','--ally-spots',str(case.get('ally_spots','1')),'--side',a.side,
        '--speed',str(a.speed),'--minutes',str(a.minutes),'--mode',getattr(a,'mode','fast'),
        '--shots',case.get('shots','0.4@2400@3400:4450,0.7@2400@3400:4450,3@3200@3400:4450,7@4000@3400:4450') if getattr(a,'mode','fast')=='visual' else '',
        '--width','1280','--height','720','--lean-render', *(['--bonus-all',str(a.bonus_all)] if getattr(a,'bonus_all',None) is not None else ['--bonus','0']),'--ai-option','profile='+case.get('profile',a.profile),'--ai-option','random_seed='+str(a.seed),
        '--modoption','deathmode=neverend','--modoption','startenergy=1000000','--modoption','startenergystorage=1000000',
        *[x for k,v in (case.get('modoptions') or {}).items() for x in ('--modoption',str(k)+'='+str(v))],
        '--extra-widget',str(HERE/'widgets/sea_arena.lua'),
        '--extra-widget',str(HERE/'widgets/workforce_perf_watch.lua'),
        *(['--isolated','--isolated-allies'] if case.get('isolated_allies') else []),
        *(['--extra-widget',str(HERE/'widgets/sea_native_loss_watch.lua')] if case.get('loss_observer') else []),
        *[x for w in (getattr(a,'extra_widget',None) or []) for x in ('--extra-widget',w)],
        # D-351: a case may force role settings in the staged script ("settings":
        # {"Key": "value"} is Sea.Key; "Role.Key" selects another role), so a
        # fixture such as the crowded coast no longer needs a hand-edited data copy.
        *[x for k,v in (case.get('settings') or {}).items() for x in ('--set',(k if '.' in k else 'Sea.'+k)+'='+str(v))]],check=True)
    script=d/'script.txt'; s=script.read_text();s=s.replace('[GAME]\n{','[GAME]\n{\n FixedRNGSeed='+str(a.seed)+';',1)
    s=apply_start_boxes(s,case.get('start_boxes', []))
    script.write_text(s)
    staged=d/'AI/Skirmish/BARbTest/test/script'; g=role_settings_path(staged/'src', 'Sea');s=g.read_text();before,sea=s.split('namespace Sea {',1)
    sea,n=re.subn(r'bool ExperimentalBuild = (true|false);','bool ExperimentalBuild = '+('false' if a.legacy_layout else 'true')+';',sea,count=1);assert n==1
    if a.control: sea=sea.replace('bool AdaptiveFleet = true;','bool AdaptiveFleet = false;')
    if a.order_slack is not None:
        sea,n=re.subn(r'float OrderPositionSlack = [^;]+;', 'float OrderPositionSlack = '+str(a.order_slack)+'f;',sea,count=1);assert n==1
    if case.get('scout_diagnostics'):
        sea=sea.replace('bool ScoutDiagnostics = false;', 'bool ScoutDiagnostics = true;')
    g.write_text(before+'namespace Sea {'+sea)
    # Constructors are frozen in all combat-only tests. Production is real only
    # in response cases, where actual supplied economy funds new hulls.
    for name,manager,wait in [('builder','aiBuilderMgr','TaskB::Wait(60*SECOND)'),('factory','aiFactoryMgr','TaskS::Wait(false,60*SECOND)')]:
        if case.get('opening_economy') or name=='factory' and case.get('production'): continue
        p=staged/'src/manager'/(name+'.as');s=p.read_text();b=s.index('{',s.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)'))
        # Recovery submarines must retain their native reclaim/repair task and
        # leave the yard. Freezing them like construction ships can obstruct
        # subsequent hulls and turn a response test into a fixture artifact.
        condition=frozen_actor_condition(name,case.get('support_turrets',False))
        p.write_text(s[:b+1]+'\n if ('+condition+') return '+manager+'.Enqueue('+wait+'); // supplied fixture only\n'+s[b+1:])
    if case.get('production'):
        # Finish the supplied initial workforce before the first recruitment
        # decision; otherwise the just-spawned yard creates an extra builder.
        p=staged/'src/manager/factory.as';s=p.read_text();b=s.index('{',s.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)'))
        p.write_text(s[:b+1]+'\n if (ai.frame<600) return aiFactoryMgr.Enqueue(TaskS::Wait(false,SECOND)); // fixture setup barrier\n'+s[b+1:])
    # The map file sets launch positions, not the AI's compiled map roles.
    setup=staged/'src/setup.as'
    s=setup.read_text()
    marker='Global::AISettings::Role = derivedRole;'
    if s.count(marker)!=1:
        raise ValueError('Missing or ambiguous arena role assignment')
    assignment='ai.teamId==0 ? AiRole::TACTICAL : AiRole::SEA' if role=='TACTICAL' else 'AiRole::SEA'
    setup.write_text(s.replace(marker,f'derivedRole={assignment};\n'+marker))
    if case.get('native_transit'):
        # Mechanism fixture, not autonomous combat evidence. Both builds get
        # identical routes/formation; only the candidate exposes compaction.
        spec=case['native_transit']
        p=staged/'src/systems/sea/sea_combat.as';s=p.read_text()
        s=s.replace('bool Active() { return ', 'bool Active() { return false && ',1);p.write_text(s)
        points=','.join(f'AIFloat3({float(x)},0,{float(z)})' for x,z in spec['points'])
        compact=('transit.SetMoveCompaction(Global::RoleSettings::Sea::CompactMoveRoutes);'
                 if 'CompactMoveRoutes' in g.read_text() else '')
        p=staged/'src/manager/military.as';s=p.read_text();b=s.index('{',s.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)'))
        s=s[:b+1]+f'\n if (ai.teamId==0 && u.circuitDef.GetName()=="{spec["unit"]}") return SeaTransitFixture::Task();\n'+s[b+1:]
        s+='''\nnamespace SeaTransitFixture {
            CRouteTask@ transit;
            IUnitTask@ Task() {
                if (transit is null || transit.IsDead()) {
                    @transit=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
                    transit.SetSeaControl(true); transit.SetTraversal(true,48,false);
                    transit.SetLanes(3,96,1); transit.SetRowSpacing(80);
                    '''+compact+''' array<AIFloat3> points={'''+points+'''};
                    transit.SetRoute(points);
                }
                return transit;
            }
        }\n'''
        p.write_text(s)
    if case.get('enemy_air_route'):
        # Script only the enemy transit. Friendly scout/AA orders remain wholly
        # production policy, so physical response is not a fixture instruction.
        points=','.join(f'AIFloat3({float(x)},160,{float(z)})' for x,z in case['enemy_air_route'])
        p=staged/'src/manager/military.as';s=p.read_text();b=s.index('{',s.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)'))
        s=s[:b+1]+'''\n if (ai.teamId==1 && u.circuitDef.IsAbleToFly()) {
            CRouteTask@ transit=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
            array<AIFloat3> points={'''+points+'''};
            transit.SetTraversal(true,64,false); transit.SetPatrol(true); transit.SetRoute(points); return transit;
        } // enemy flight path fixture only\n'''+s[b+1:];p.write_text(s)
    if case.get('native_focus_radius') is not None:
        radius=float(case['native_focus_radius'])
        if not math.isfinite(radius) or radius<=0:
            raise ValueError('native_focus_radius must be finite and positive')
        p=staged/'src/systems/sea/sea_native_waves.as';s=p.read_text()
        s,n=re.subn(r'bodyFocus\.set\(key,focus\);',
            'radius='+str(radius)+'f; // supplied sector precondition only\n        bodyFocus.set(key,focus);',s,count=1)
        if n!=1: raise ValueError('Native focus fixture did not find the sector publication')
        p.write_text(s)
    if case.get('contact_observer'):
        p=staged/'src/systems/sea/sea_combat.as';s=p.read_text()
        needle='<=1600.0f*1600.0f) contact.urgent=true;'
        if s.count(needle)!=1: raise ValueError('Contact observer did not find urgency evaluation')
        probe='''
                    if (ai.teamId==0 && ai.frame%(5*SECOND)==0) {
                        AiLog("[SeaContactProbe] id="+id+" flags="+flags+" def="+defId
                            +" x="+p.x+" z="+p.z+" urgent="+contact.urgent
                            +" home_x="+Global::Map::StartPos.x+" home_z="+Global::Map::StartPos.z);
                        for (uint n=0;n<allies.length();++n)
                            AiLog("[SeaContactProbe] ally="+allies[n].teamId
                                +" x="+allies[n].startPos.x+" z="+allies[n].startPos.z);
                    }
'''
        p.write_text(s.replace(needle,needle+probe))
        s=p.read_text()
        needle='SeaNativeWaves::SetEnemy(int(parseInt(enemyBodies[body])),metal,urgent);'
        if s.count(needle)!=1: raise ValueError('Contact observer did not find budget publication')
        p.write_text(s.replace(needle,'''
            if (ai.teamId==0 && ai.frame%(5*SECOND)==0)
                AiLog("[SeaContactProbe] body="+enemyBodies[body]+" metal="+metal
                    +" urgent="+urgent+" has_urgent="+bodyUrgent.exists(enemyBodies[body]));
''' +needle))
    if case.get('enemy_routes'):
        # Deterministic opposing bait only. Friendly combat remains entirely AI
        # controlled; identical trajectories are used for old/new comparisons.
        p=staged/'src/systems/sea/sea_combat.as';s=p.read_text()
        s=s.replace('bool Active() { return ', 'bool Active() { return ai.teamId!='+str(case.get('enemy_team',1))+' && ',1);p.write_text(s)
        clauses=[]
        for route in case['enemy_routes']:
            points=','.join(f'AIFloat3({float(x)},0,{float(z)})' for x,z in route['points'])
            clauses.append('if (ai.teamId=='+str(case.get('enemy_team',1))+' && u.circuitDef.GetName()=="'+route['unit']+'") { '
                'CRouteTask@ scripted=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route())); '
                'array<AIFloat3> points={'+points+'}; scripted.SetTraversal(true,32,false); '
                'scripted.SetPatrol(true); scripted.SetRoute(points); return scripted; }')
        p=staged/'src/manager/military.as';s=p.read_text();b=s.index('{',s.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)'))
        p.write_text(s[:b+1]+'\n'+'\n'.join(clauses)+'\n'+s[b+1:])
    if case.get('friendly_routes'):
        # Exercise escort following a moving protected ship. Only that ship's
        # route is scripted; support movement/stockpiling remains production AI.
        clauses, exclusions = [], []
        for route in case['friendly_routes']:
            points=','.join(f'AIFloat3({float(x)},0,{float(z)})' for x,z in route['points'])
            match='ai.teamId==0 && u.circuitDef.GetName()=="'+route['unit']+'"'
            exclusions.append('if (u !is null && '+match+') return false;')
            clauses.append('if ('+match+') { CRouteTask@ scripted=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route())); '
                'array<AIFloat3> points={'+points+'}; scripted.SetSeaControl(true); scripted.SetTraversal(true,32,false); '
                'scripted.SetPatrol(true); scripted.SetRoute(points); return scripted; }')
        p=staged/'src/systems/sea/sea_operations.as';s=p.read_text();b=s.index('{',s.index('bool Eligible(CCircuitUnit@ u)'))
        p.write_text(s[:b+1]+'\n'+'\n'.join(exclusions)+'\n'+s[b+1:])
        p=staged/'src/manager/military.as';s=p.read_text();b=s.index('{',s.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)'))
        p.write_text(s[:b+1]+'\n'+'\n'.join(clauses)+'\n'+s[b+1:])
    if case.get('verified_water_fixture'):
        # Isolate the post-survey policy with a declared scenario precondition.
        # This is not evidence that the natural-game survey gate has passed.
        x,z=case['verified_water_fixture']
        p=staged/'src/systems/sea/sea_invasion.as';s=p.read_text();b=s.index('{',s.index('void Tick()'))
        p.write_text(s[:b+1]+f'\n if (ai.teamId==0) {{ secured=ai.frame>=600; body=aiBattle.WaterBody(AIFloat3({x},0,{z}),false); return; }} // supplied survey precondition only\n'+s[b+1:])
    if case.get('retreat_boundary_observer'):
        # Read-only observation of actual offset candidates, before the runtime
        # bounds guard. This fixture proves edge geometry is exercised, rather
        # than treating an absence of crashes as evidence of coverage.
        path=staged/'src/systems/sea/sea_retreat.as'
        source=path.read_text()
        needle='const AIFloat3 point=anchorPosition+direction*(BehindLine/length)+tangent*offset;'
        assert source.count(needle)==1
        source=source.replace(needle,needle+'\n if (!ProductionMath::Inside(point.x,point.z,float(AiTerrainWidth()),float(AiTerrainHeight()),0)) AiLog("[RetreatBoundary] rejected ship="+ship.id+" x="+point.x+" z="+point.z);')
        path.write_text(source)
    if case.get('retreat_observer') or case.get('fireline_observer'):
        if case.get('screen_anchor_fixture'):
            # Mechanism isolation: hold the supplied submarine screen near its
            # spawn. Surface ships still choose combat and health retreat.
            path=staged/'src/systems/sea/sea_operations.as'
            source=path.read_text()
            # Keep the normal decision-pass gate and late recruit transfers:
            # ships supplied after the first tick must join the held route.
            needle='            RepairPolicy(g);\n            if (ContinueLeg(g))'
            assert source.count(needle)==1
            source=source.replace(needle,'''
            if (SeaSubmarines::Handles(ai.GetCircuitDef(g.defId))) {
                if (g.route is null || g.route.IsDead()) Route(g,g.centre+AIFloat3(128,0,0),false,true,true);
                continue;
            }
'''+needle)
            path.write_text(source)
        # Observation only; do not force retreat, alter health or command ships.
        path=staged/'src/systems/sea/sea_retreat.as'
        source=path.read_text()
        # D-346 added a second loop over owned ships (forward holds); probe the
        # withdrawal-waypoint loop, identified by its multi-line filter.
        needle='CCircuitUnit@ ship=ai.GetTeamUnit(SeaCombat::owned[i]);\n            if (ship is null || !ship.circuitDef.IsMobile() || ship.circuitDef.IsAbleToFly()\n'
        if source.count(needle)!=1: needle=needle.replace('\n','\r\n')
        assert source.count(needle)==1
        first=needle.split(';',1)[0]+';'
        source=source.replace(needle,first+'\n SeaRetreatProbe::Observe(ship);'+needle[len(first):])
        needle='ship.SetRetreatWaypoint(goal,anchor,ai.frame+WaypointSeconds*SECOND);'
        assert source.count(needle)==1
        source=source.replace(needle,needle+'\n if (anchor>=0) GenericHelpers::LogUtil("[RetreatProbe] waypoint ship="+ship.id+" anchor="+anchor+" x="+goal.x+" z="+goal.z,1);')
        source+='''
namespace SeaRetreatProbe {
    dictionary states;
    void Observe(CCircuitUnit@ unit) {
        if (unit is null) return;
        const bool retreat=unit.task !is null && unit.task.GetType()==int(Task::Type::RETREAT);
        bool previous=false; states.get(""+unit.id,previous);
        if (retreat!=previous) GenericHelpers::LogUtil("[RetreatProbe] state ship="+unit.id+" retreat="+retreat+" def="+unit.circuitDef.GetName(),1);
        states.set(""+unit.id,retreat);
    }
}
'''
        path.write_text(source)
    if case.get('recovery_groups_observer'):
        # Observe real census/tasks and reconstruct persisted seats once.
        path=staged/'src/systems/sea/sea_combat.as'
        source=path.read_text()
        needle='SeaOperations::Tick();'
        assert source.count(needle)==1
        source=source.replace(needle,needle+'\n SeaRecoveryGroups::Tick();')
        source+='\n'+(HERE/'fixtures/sea_recovery_groups.as').read_text()
        path.write_text(source)
        import shutil
        shutil.copy2(HERE/'widgets/sea_recovery_groups_watch.lua',d/'LuaUI/Widgets/sea_recovery_groups_watch.lua')
    if case.get('invasion_cover_observer'):
        path=staged/'src/systems/sea/sea_combat.as'
        source=path.read_text()
        needle='SeaOperations::Tick();'
        assert source.count(needle)==1
        source=source.replace(needle,needle+'\n SeaInvasionCoverProbe::Tick();')
        source+='\n'+(HERE/'fixtures/sea_invasion_cover.as').read_text()
        path.write_text(source)
    if case.get('native_task_observer'):
        path=staged/'src/systems/sea/sea_combat.as'
        source=path.read_text()
        needle='SeaOperations::Tick();'
        assert source.count(needle)==1
        source=source.replace(needle,needle+'\n SeaNativeTaskProbe::Tick();')
        source+='\n'+(HERE/'fixtures/sea_native_tasks.as').read_text()
        path.write_text(source)
    if case.get('rr04_t1_production_observer'):
        path=staged/'src/systems/sea/sea_combat.as'
        source=path.read_text()
        needle='SeaOperations::Tick();'
        assert source.count(needle)==1
        source=source.replace(needle,needle+'\n SeaRR04T1Probe::Tick();')
        probe=(HERE/'fixtures/sea_rr04_t1_production.as').read_text()
        if case.get('rr04_t1_pending_fixture'):
            probe=probe.replace('bool injectPending=false,', 'bool injectPending=true,', 1)
        if case.get('rr04_t1_ratio_fixture'):
            probe=probe.replace('ratioProbe=false,', 'ratioProbe=true,', 1)
        if case.get('rr04_t2_factory_fixture'):
            probe=probe.replace('ratioProbe=false,', 'ratioProbe=true,', 1)
            probe=probe.replace('advancedProbe=false,', 'advancedProbe=true,', 1)
        if case.get('rr04_probe_second'):
            second=int(case['rr04_probe_second'])
            if second <= 0: raise ValueError('rr04_probe_second must be positive')
            probe=probe.replace('ai.frame<30*SECOND',f'ai.frame<{second}*SECOND',1)
        if case.get('rr04_flagship_cycle_ready'):
            probe=probe.replace('ratioProbed=true;',
                'aiTerrainMgr.SetLayoutInt("sea.fleet.phase2.0",2);'
                ' aiTerrainMgr.SetLayoutInt("sea.fleet.phase2.1",2);'
                ' aiTerrainMgr.SetLayoutInt("sea.fleet.phase2.2",1);'
                ' aiTerrainMgr.SetLayoutInt("sea.fleet.lastFlagshipCycle",0); ratioProbed=true;',1)
        if case.get('rr04_t2_gate_fixture'):
            probe=probe.replace('gateProbe=false;', 'gateProbe=true;', 1)
        if case.get('rr04_t2_extra_fixture'):
            probe=probe.replace('extraProbe=false;', 'extraProbe=true;', 1)
        if case.get('rr04_missile_gate_probe'):
            probe=probe.replace('extraProbe=false, missileProbe=false;',
                                'extraProbe=false, missileProbe=true;', 1)
        if case.get('rr04_t2_ready_cruisers'):
            count=int(case['rr04_t2_ready_cruisers'])
            if count <= 0:
                raise ValueError('rr04_t2_ready_cruisers must be positive')
            probe=probe.replace('int readyCruisers=0,', f'int readyCruisers={count},', 1)
        if case.get('rr04_t2_ready_assault_subs'):
            count=int(case['rr04_t2_ready_assault_subs'])
            if count <= 0:
                raise ValueError('rr04_t2_ready_assault_subs must be positive')
            probe=probe.replace('readyAssaultSubs=0;', f'readyAssaultSubs={count};', 1)
        source+='\n'+probe
        path.write_text(source)
    if case.get('expansion_escort_probe'):
        path=staged/'src/systems/sea/sea_combat.as'
        source=path.read_text()
        needle='SeaOperations::Tick();'
        assert source.count(needle)==1
        source=source.replace(needle,needle+'\n SeaExpansionEscortProbe::Tick();')
        source+='\n'+(HERE/'fixtures/sea_expansion_escort.as').read_text()
        path.write_text(source)
    case.update(seed=a.seed,side=a.side,minutes=a.minutes,speed=a.speed,control=a.control,order_slack=a.order_slack,
                bonus_all=getattr(a,'bonus_all',None))
    if a.cost:
        from run_full_match_performance import wrap
        wrap(staged/'src/systems/sea/sea_combat.as','Tick','void','','','sea.total')
        if (staged/'src/systems/sea/sea_control.as').exists():
            wrap(staged/'src/systems/sea/sea_control.as','Tick','void','','','sea.control')
        wrap(staged/'src/systems/sea/sea_operations.as','Tick','void','','','sea.operations')
        wrap(staged/'src/systems/sea/sea_operations.as','Census','void','','','sea.cohort-census')
        case['cost_profiling']=True
    (d/'LuaUI/Config').mkdir(exist_ok=True,parents=True);(d/'LuaUI/Config/sea_arena.lua').write_text('return '+lua(case)+'\n')
    (d/'sea-arena.json').write_text(json.dumps(case,indent=2))
    (d/'sea-arena-pins.json').write_text(json.dumps({
        'dll_sha256':hashlib.sha256(a.dll.read_bytes()).hexdigest(),
        'staged_data':{str(p.relative_to(staged.parent)):hashlib.sha256(p.read_bytes()).hexdigest()
            for p in staged.parent.rglob('*') if p.is_file() and p.suffix in ('.as','.json')},
        'observer_sha256':hashlib.sha256((HERE/'widgets/sea_arena.lua').read_bytes()).hexdigest(),
        'overrides':['SEA role forced' if role=='SEA' else 'Tactical first seat',
            'builders and factories active' if case.get('opening_economy') else 'economic builders frozen; recovery active in supported fixtures; factories frozen unless production fixture; setup barrier at frame 600',
            'supplied forces and startup energy','fixed engine RNG seed']
            +(['enemy transit routes scripted'] if case.get('enemy_routes') else [])
            +(['native target-sector radius fixed for local eligibility regression'] if case.get('native_focus_radius') is not None else [])
            +(['read-only native contact/urgency operand logging'] if case.get('contact_observer') else [])
            +(['protected friendly ship route scripted; escort commands remain autonomous'] if case.get('friendly_routes') else [])
            +(['friendly native formation route supplied; mechanism test only'] if case.get('native_transit') else [])
            +(['verified-water gate supplied; not a natural survey test'] if case.get('verified_water_fixture') else [])
            +(['invasion cover observed with a temporary local basin'] if case.get('invasion_cover_observer') else [])
            +(['native task type observed'] if case.get('native_task_observer') else [])
            +(['RR04 T1 production decision observed'] if case.get('rr04_t1_production_observer') else [])
            +(['three unframed T1 recruits supplied and cancelled'] if case.get('rr04_t1_pending_fixture') else [])
            +(['legacy SEA factory hook exercised for T1 ratio'] if case.get('rr04_t1_ratio_fixture') else [])
            +(['legacy SEA factory hook exercised for T2 production'] if case.get('rr04_t2_factory_fixture') else [])
            +(['heavy recruit gate and cancellation exercised'] if case.get('rr04_t2_gate_fixture') else [])
            +(['retreat state and waypoint observation; no surface retreat commands supplied'] if case.get('retreat_observer') else [])
            +(['read-only T1 submarine retreat-state observation'] if case.get('fireline_observer') else [])
            +(['read-only observation of off-map retreat candidates'] if case.get('retreat_boundary_observer') else [])
            +(['supplied submarines held near spawn; retreat mechanism test only'] if case.get('screen_anchor_fixture') else [])},indent=2))
    subprocess.run([sys.executable,str(ROOT/'tools/knowledge/check_script_api.py'),'--dll',str(a.dll),'--scripts',str(staged)],check=True)
    print('SEA_ARENA='+str(d),flush=True)
    return d,call,case.get('checks','sea-arena')

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--case',default='surface-line');p.add_argument('--dll',required=True,type=Path)
    p.add_argument('--extra-widget',action='append',help='Stage another widget under test, e.g. tools/widgets/gui_barb_team_link.lua');p.add_argument('--data',type=Path,default=ROOT/'data');p.add_argument('--side',default='armada');p.add_argument('--profile',default='experimental_hard')
    p.add_argument('--game',default=None)
    p.add_argument('--engine',default='recoil_2026.07.04')
    p.add_argument('--bonus-all',type=int,help='handicap percent for every AI team (default: zero)')
    p.add_argument('--control',action='store_true');p.add_argument('--seed',type=int,default=1891);p.add_argument('--minutes',type=int,default=8);p.add_argument('--speed',type=int,default=10)
    p.add_argument('--legacy-layout',action='store_true',help='Verify adaptive combat independently of experimental building')
    p.add_argument('--cost',action='store_true',help='Record native phases and inclusive SEA policy CPU; run comparisons serially')
    p.add_argument('--order-slack',type=float,help='Isolate optional native naval order changes; zero uses native defaults')
    p.add_argument('--mode',choices=['fast','visual','performance'],default='fast')
    p.add_argument('--headless',action='store_true')
    a=p.parse_args();d,call,checks=prepare(a)
    case=json.loads((d/'sea-arena.json').read_text())
    try:
        subprocess.run(call+['launch','--dir',str(d),'--engine',a.engine]+(['--headless'] if a.headless else []),check=True,
            env={**os.environ,**({'CIRCUIT_PERF_PHASES':'1'} if a.cost else {})})
        code=subprocess.run(call+['watch','--dir',str(d),'--role',case.get('role','SEA'),'--checks',checks,'--minutes',str(a.minutes),'--wall-minutes','15']).returncode
    finally:
        subprocess.run(call+['stop','--dir',str(d)],check=True)
    acceptance=case.get('acceptance')
    if acceptance or case.get('native_transit') or case.get('progression_audit') or case.get('retreat_observer') or case.get('production_audit') or case.get('handoff_audit') or case.get('pressure_audit') or case.get('fleet_endpoint_audit') or case.get('native_surface_audit'):
        archive=max((d/'runs').glob('*'),key=lambda p:p.name)
        text=(archive/'infolog.txt').read_text(errors='replace')
        measurements={}
        if case.get('retreat_observer'):
            failures,measurements=audit_retreat(text)
        elif case.get('pressure_audit'):
            failures,measurements=audit_pressure(text,case['pressure_audit'])
            if acceptance:
                failures.extend(audit(summarize(text),acceptance))
        elif case.get('fleet_endpoint_audit'):
            failures,measurements=audit_fleet_endpoint(text)
            if acceptance:
                failures.extend(audit(summarize(text),acceptance))
        elif case.get('native_surface_audit'):
            failures,measurements=audit_native_surface(text)
            if acceptance:
                failures.extend(audit(summarize(text),acceptance))
        elif case.get('progression_audit'):
            failures,measurements=audit_progression(text,case)
        else:
            failures=audit_transit(text,case) if case.get('native_transit') else audit(summarize(text),acceptance or {})
        for pattern in case.get('required_log_patterns', []):
            if not re.search(pattern, text): failures.append('Required policy evidence missing: '+pattern)
        if case.get('handoff_audit'):
            from sea_station_audit import audit_handoff
            handoff_failures, measurements['handoff'] = audit_handoff(text, case['handoff_audit'])
            failures.extend(handoff_failures)
        if case.get('station_audit'):
            from sea_station_audit import audit as audit_stations
            station_failures, measurements['stations'] = audit_stations(text, case['station_audit'])
            failures.extend(station_failures)
        if case.get('production_audit'):
            from sea_station_audit import audit_production
            production_failures, measurements['production'] = audit_production(text, case['production_audit'])
            failures.extend(production_failures)
        if case.get('visibility_audit'):
            from sea_station_audit import audit_visibility
            visibility_failures, measurements['visibility'] = audit_visibility(text, case['visibility_audit'])
            failures.extend(visibility_failures)
        if case.get('coast_audit'):
            from sea_station_audit import audit_coast
            coast_failures, measurements['coast'] = audit_coast(text, case['coast_audit'])
            failures.extend(coast_failures)
        # Never replace the runner's report/result. A smoke PASS may still be
        # a tactical failure; publish the explicit physical judgment beside it.
        with (archive/'sea-tempo-acceptance.json').open('x',encoding='utf-8') as f:
            json.dump(dict(acceptance=acceptance or case.get('progression_audit'),measurements=measurements,failures=failures,pass_outcome=not failures),f,indent=2)
        print('SEA outcome: '+('FAIL '+str(failures) if failures else 'PASS'),flush=True)
        code=code or int(bool(failures))
    return code

if __name__=='__main__':sys.exit(main())
