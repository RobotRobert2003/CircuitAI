"""Summarize [ArtyProf]/[ArtyField]/[Perf] lines of one game's infolog.
usage: python arty_prof.py <game dir> [--from M] [--to M]"""
import sys, re, collections, os
d = sys.argv[1]
lo = int(sys.argv[sys.argv.index("--from") + 1]) if "--from" in sys.argv else 0
hi = int(sys.argv[sys.argv.index("--to") + 1]) if "--to" in sys.argv else 999
f = os.path.join(d, "infolog.txt")
site = collections.OrderedDict()
maxmin = 0
fld = collections.Counter(); fldn = 0
ents = {}
rx = re.compile(r"\[ArtyProf\] min=(\d+) mode=(\w+) site=(\w+) calls=(\d+) ms=([\d.]+) oldMs=([\d.]+) verified=(\d+) differ=(\d+)(?: maxMs=([\d.]+) slow=(\d+) slowMs=([\d.]+))?(?: cpuMs=([\d.]+) oldCpuMs=([\d.]+))?")
rc = re.compile(r"\[ArtyProfCal\] min=\d+ cyclesPerMs=([\d.]+) scopeCpuNs=([\d.]+)")
scope_ns = 0.0
rf = re.compile(r"\[ArtyField\] min=(\d+) ally=(\d+) rebuilds=(\d+) rebuildMs=([\d.]+) avgEntries=(\d+)")
mode = "?"
lastf = None
for line in open(f, errors="replace"):
    m = rx.search(line)
    if m:
        mn = int(m.group(1)); maxmin = max(maxmin, mn); mode = m.group(2)
        if not (lo <= mn <= hi): continue
        s = site.setdefault(m.group(3), [0, 0.0, 0.0, 0, 0, 0.0, 0, 0.0, 0.0, 0.0])
        s[0] += int(m.group(4)); s[1] += float(m.group(5)); s[2] += float(m.group(6)); s[3] += int(m.group(7)); s[4] += int(m.group(8))
        if m.group(9): s[5] = max(s[5], float(m.group(9))); s[6] += int(m.group(10)); s[7] += float(m.group(11))
        if m.group(12): s[8] += float(m.group(12)); s[9] += float(m.group(13))
        continue
    m = rc.search(line)
    if m: scope_ns = float(m.group(2)); continue
    m = rf.search(line)
    if m:
        mn = int(m.group(1))
        ents[(mn, int(m.group(2)))] = int(m.group(5))
        if lo <= mn <= hi:
            fld["rebuilds"] += int(m.group(3)); fld["ms"] += float(m.group(4))
    m = re.match(r"\[t=(\d+):(\d+):(\d+)\.\d+\]\[f=(-?\d+)\]", line)
    if m: lastf = (int(m.group(1)) * 3600 + int(m.group(2)) * 60 + int(m.group(3)), int(m.group(4)))
print(f"{d}: mode={mode} last minute={maxmin} window={lo}-{min(hi, maxmin)}  last line wall={lastf[0] if lastf else '?'}s frame={lastf[1] if lastf else '?'}")
print(f"{'site':18s} {'calls':>9s} {'ms':>10s} {'oldMs':>10s} {'us/call':>8s} {'old us':>8s} {'verified':>9s} {'differ':>6s} {'maxMs':>7s} {'slow':>5s} {'slowMs':>8s}")
tot = [0.0, 0.0]
for k, s in site.items():
    c = max(1, s[0])
    print(f"{k:18s} {s[0]:9d} {s[1]:10.1f} {s[2]:10.1f} {1000 * s[1] / c:8.2f} {1000 * s[2] / max(1, s[3]) if s[3] else 0:8.2f} {s[3]:9d} {s[4]:6d} {s[5]:7.2f} {s[6]:5d} {s[7]:8.1f}")
    if not k.startswith("total_") and k != "field_rebuild": tot[0] += s[1]; tot[1] += s[2]
print(f"sum of lookup sites: new {tot[0]:.1f} ms, old {tot[1]:.1f} ms; field rebuilds {fld['rebuilds']} = {fld['ms']:.1f} ms")
if any(s[8] or s[9] for s in site.values()):
    # CPU time: thread cycle counter, waiting excluded. "net" takes the measured cost of the scope's own counter reads off.
    print(f"CPU time (scope overhead {scope_ns:.0f} ns per call, taken off in the net columns)")
    print(f"{'site':18s} {'calls':>9s} {'cpuMs':>10s} {'oldCpuMs':>10s} {'net us':>8s} {'old net':>8s} {'netMs':>10s} {'oldNetMs':>10s}")
    ct = [0.0, 0.0, 0.0, 0.0]
    for k, s in site.items():
        c = max(1, s[0]); oc = s[3] if s[3] else (0 if s[9] == 0 else s[0])
        net = max(0.0, s[8] - s[0] * scope_ns / 1e6); onet = max(0.0, s[9] - oc * scope_ns / 1e6)
        print(f"{k:18s} {s[0]:9d} {s[8]:10.1f} {s[9]:10.1f} {1000 * net / c:8.2f} {1000 * onet / max(1, oc):8.2f} {net:10.1f} {onet:10.1f}")
        if not k.startswith("total_") and k != "field_rebuild": ct[0] += s[8]; ct[1] += s[9]; ct[2] += net; ct[3] += onet
    fr = site.get("field_rebuild", [0] * 10)
    print(f"sum of lookup sites, CPU: new {ct[0]:.1f} ms (net {ct[2]:.1f}), old {ct[1]:.1f} ms (net {ct[3]:.1f}); field rebuilds CPU {fr[8]:.1f} ms")
if ents:
    last = max(m for m, a in ents)
    print("entries per ally at last minute:", {a: e for (m, a), e in ents.items() if m == last})
