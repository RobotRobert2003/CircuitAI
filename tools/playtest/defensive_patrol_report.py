"""Check the full inaccessible-commander patrol interval and physical movement."""
import argparse,json,re
from pathlib import Path

def analyze(text):
    starts={};intervals=[];positions={};errors=[]
    for line in text.splitlines():
        m=re.search(r'DEFENSE: intercept patrol squad=\d+ target=(\d+) frame=(\d+)',line)
        if m:starts[int(m[1])]=int(m[2])
        m=re.search(r':F:(\d+):.*\[DefensiveGroups\] released comm-(\d+)',line)
        if m and int(m[2]) in starts:intervals.append((starts[int(m[2])],int(m[1])))
        m=re.search(r'\[RangedArena\] frame=(\d+) unit id=(\d+) unit=armstump x=(-?\d+) z=(-?\d+)',line)
        if m:positions.setdefault(int(m[2]),[]).append(tuple(map(int,m.group(1,3,4))))
    if not intervals:errors.append('no patrol followed by release')
    if any(not 600*30<=end-start<=605*30 for start,end in intervals):errors.append('patrol did not last ten uninterrupted game minutes')
    moving=0
    for points in positions.values():
        # Exclude initial approach: require movement late in the retained patrol.
        late=[(x,z) for f,x,z in points if any(start+120*30<=f<end for start,end in intervals)]
        if late and max((x-late[0][0])**2+(z-late[0][1])**2 for x,z in late)>64**2:moving+=1
    if moving<1:errors.append('no physical patrol movement after the initial approach')
    return dict(intervals=[dict(start=s,end=e,seconds=(e-s)/30) for s,e in intervals],moving_patrollers=moving,failures=errors,passed=not errors)
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('directory',type=Path);a=p.parse_args()
    r=analyze((a.directory/'infolog.txt').read_text(errors='replace'))
    (a.directory/'patrol-measurements.json').write_text(json.dumps(r,indent=2)+'\n');print(json.dumps(r,indent=2));return not r['passed']
if __name__=='__main__':raise SystemExit(main())
