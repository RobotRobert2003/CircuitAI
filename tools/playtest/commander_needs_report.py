"""Verify commander support demand outranks Brush Guard on its T2 plant."""
import argparse,json,re
from pathlib import Path

def analyze(text):
    opened=None;first_brush=None;requests={};members=set();owned=set();samples=0
    for line in text.splitlines():
        f=re.search(r':F:(\d+):',line);frame=int(f[1]) if f else None
        if frame is not None and '[DefensiveGroups] opened brush-' in line:opened=frame if opened is None else opened
        m=re.search(r'\[CommanderGroup\] recruit seat=([34]) def=(\w+)',line)
        if m and frame is not None:requests.setdefault(int(m[1]),frame)
        if frame is not None and re.search(r'\[DefensiveGroups\] brush-.*factory=\d+ builds ',line) and first_brush is None:first_brush=frame
        m=re.search(r'\[DefensiveGroups\] member squad=\d+ id=(\d+)',line)
        if m:members.add(int(m[1]))
        m=re.search(r'\[CommanderNeeds\] radar=(\d+) jammer=(\d+) radar_owned=true jammer_owned=true radar_squad=-1 jammer_squad=-1',line)
        if m:samples+=1;owned.update(map(int,m.groups()))
    errors=[]
    if opened is None or first_brush is None:errors.append('Brush Guard production was not observed')
    for seat in (3,4):
        if seat not in requests:errors.append('commander support seat not requested: '+str(seat))
        elif first_brush is not None and requests[seat]>=first_brush:errors.append('Brush Guard preceded commander support seat: '+str(seat))
        elif opened is not None and requests[seat]<opened:errors.append('support request did not exercise active Brush takeover: '+str(seat))
    if not samples:errors.append('no completed radar/jammer pair retained by the commander group')
    if owned&members:errors.append('commander support was taken into Brush Guard')
    return dict(brush_admission=opened,first_brush_recruit=first_brush,commander_requests=requests,
        commander_owned_ids=sorted(owned),ownership_samples=samples,failures=errors,passed=not errors)

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('directory',type=Path);a=p.parse_args()
    r=analyze((a.directory/'infolog.txt').read_text(errors='replace'))
    (a.directory/'commander-needs-measurements.json').write_text(json.dumps(r,indent=2)+'\n');print(json.dumps(r,indent=2));return not r['passed']
if __name__=='__main__':raise SystemExit(main())
