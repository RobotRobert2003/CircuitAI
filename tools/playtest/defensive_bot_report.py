"""Verify actual bot ownership transfers and recipient squad admission."""
import argparse,json,re
from pathlib import Path

def analyze(text):
    bots={'armpw','corak','legcen'}
    given={int(u) for u,n in re.findall(r'\[RangedArena\].*given id=(\d+) from=1 to=0 unit=(\w+)',text) if n in bots}
    finished={int(u) for u,n in re.findall(r'\[RangedArena\].*finished id=(\d+) team=1 unit=(\w+)',text) if n in bots}
    joined={int(u) for u in re.findall(r'\[DefensiveGroups\] comm-\d+ bot gift joined id=(\d+)',text)}
    shooters={int(u) for u in re.findall(r'\[RangedArena\].*shot id=(\d+)',text)}
    commanders={int(u) for u in re.findall(r'\[DefensiveGroups\] opened comm-(\d+)',text)}
    hits={int(attacker) for target,attacker in re.findall(r'\[RangedArena\].*damage id=(\d+).* attacker=(\d+)',text) if int(target) in commanders}
    dead={int(u) for u in re.findall(r'\[RangedArena\].*death id=(\d+).*unit=\w*com\b',text)}
    errors=[]
    if len(given)!=8:errors.append('expected exactly eight actual bot transfers')
    if not given<=finished:errors.append('transfers lack donor production completions')
    if not given<=joined:errors.append('not every transferred bot joined the recipient squad')
    if len(given&shooters)<1:errors.append('no transferred bot observed firing')
    if not given&hits:errors.append('no transferred bot damaged the admitted commander')
    if not commanders&dead:errors.append('the admitted commander was not killed')
    return dict(transferred=sorted(given),completed=sorted(finished),joined=sorted(joined),
                transferred_shooters=sorted(given&shooters),commander_attackers=sorted(given&hits),commander_killed=bool(commanders&dead),failures=errors,passed=not errors)

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('directory',type=Path);args=parser.parse_args()
    result=analyze((args.directory/'infolog.txt').read_text(errors='replace'))
    (args.directory/'bot-support-measurements-v2.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2));return not result['passed']
if __name__=='__main__':raise SystemExit(main())
