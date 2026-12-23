"""Turn an arty-samples.txt (CIRCUIT_ARTY_SAMPLE, util/ArtySampler.cpp) into a profile.

usage: python arty_samples.py <arty-samples.txt> <SkirmishAI.full.dll or .dbg> [--top N] [--era E]

Prints, per ten-minute era: where the engine thread was (in the AI library, in the engine called from the AI,
elsewhere), the share of AI samples inside each artillery profiler site, and the hottest functions (inclusive of
the engine calls they make) overall and inside the artillery sites. Addresses are resolved with addr2line.
"""
import collections, subprocess, sys, re

SITES = ["static_in_range", "porc_first", "radar_dot", "real_unsafe", "hold_move", "approach", "ghost_fire",
         "double_heavy", "priority", "call_comm", "slow_pick", "stage0_threats", "stage0_cands", "snipe_hazards",
         "prep_porc", "find_target", "path_targets", "ranged_march", "ranged_ghost", "total_execute",
         "total_snipe_step", "total_ghost_step", "field_rebuild"]
ADDR2LINE = r"C:\msys64\mingw64\bin\addr2line.exe"
OBJDUMP = r"C:\msys64\mingw64\bin\objdump.exe"

def site_name(s):
    if s < 0: return "-"
    old = s >= len(SITES)
    s %= len(SITES)
    return SITES[s] + ("(old)" if old else "")

def image_base(dll):
    out = subprocess.run([OBJDUMP, "-p", dll], capture_output=True, text=True).stdout
    m = re.search(r"ImageBase\s+([0-9a-fA-F]+)", out)
    return int(m.group(1), 16)

def resolve(dll, offs, base):
    offs = sorted(offs)
    res = {}
    for i in range(0, len(offs), 2000):
        chunk = offs[i:i + 2000]
        out = subprocess.run([ADDR2LINE, "-e", dll, "-f", "-C", "-s"] + [hex(base + o) for o in chunk],
                             capture_output=True, text=True).stdout.splitlines()
        for j, o in enumerate(chunk):
            fn = out[2 * j] if 2 * j < len(out) else "??"
            ln = out[2 * j + 1] if 2 * j + 1 < len(out) else "??"
            res[o] = (fn, ln.split(" ")[0])
    return res

def short(fn, n=95):
    fn = re.sub(r"\(.*\)", "()", fn) if len(fn) > n else fn
    return fn[:n]

def main():
    path, dll = sys.argv[1], sys.argv[2]
    top = int(sys.argv[sys.argv.index("--top") + 1]) if "--top" in sys.argv else 25
    only = int(sys.argv[sys.argv.index("--era") + 1]) if "--era" in sys.argv else None
    eras, rows = {}, []
    cpm = 0.0
    for line in open(path):
        if line.startswith("# artysampler"):
            m = re.search(r"cycPerMs=(\d+)", line)
            if m: cpm = float(m.group(1))
            print(line.strip())
        elif line.startswith("# era="):
            d = dict(kv.split("=") for kv in line[2:].split())
            eras[int(d["era"])] = {k: int(v) for k, v in d.items()}
        elif line.startswith("#"):
            pass
        else:
            p = line.split()
            era, site, leaf, a0, a1, a2, n = p[:7]
            # weight: CPU ms the thread ran before the sample when the file has cycles, else the sample count
            w = (int(p[7]) / cpm) if (len(p) > 7 and cpm > 0) else float(n)
            rows.append((int(era), int(site), int(leaf), int(a0, 16), int(a1, 16), int(a2, 16), w))
    base = image_base(dll)
    # a return address points after the call: look one byte back so the line is the call's
    def key(off, is_ret): return off - 1 if is_ret else off
    need = set()
    for era, site, leaf, a0, a1, a2, n in rows:
        need.add(key(a0, not leaf))
        if a1: need.add(key(a1, True))
        if a2: need.add(key(a2, True))
    sym = resolve(dll, need, base)
    for era in sorted(eras):
        if only is not None and era != only: continue
        t = eras[era]
        cpu = cpm > 0 and "cycAll" in t
        if cpu:
            t = {"all": t["cycAll"] / cpm, "inLib": t["cycInLib"] / cpm, "viaLib": t["cycViaLib"] / cpm,
                 "elsewhere": t["cycElsewhere"] / cpm, "failed": t["failed"], "n": t["all"], "nAi": t["inLib"] + t["viaLib"]}
        ai = t["inLib"] + t["viaLib"]
        unit = "CPU ms" if cpu else "samples"
        print(f"\n=== game minutes {era * 10}-{era * 10 + 9}: {t['all']:.0f} {unit}; AI {100.0 * ai / max(1, t['all']):.1f}% "
              f"(own code {t['inLib']:.0f}, engine calls from AI {t['viaLib']:.0f}), elsewhere {t['elsewhere']:.0f}, failed {t['failed']}")
        if cpu: print(f"  wall samples: {t['n']} taken, {t['nAi']} in the AI ({100.0 * t['nAi'] / max(1, t['n']):.1f}%); the AI's CPU share above excludes waiting")
        by_site = collections.Counter()
        fn_all, fn_arty, line_arty, callers = collections.Counter(), collections.Counter(), collections.Counter(), collections.Counter()
        arty = 0
        for e, site, leaf, a0, a1, a2, n in rows:
            if e != era: continue
            by_site[site_name(site)] += n
            fn, ln = sym[key(a0, not leaf)]
            tag = fn if leaf else fn + "  [in engine call]"
            fn_all[tag] += n
            if site >= 0:
                arty += n
                fn_arty[tag] += n
                line_arty[(fn, ln)] += n
                if a1: callers[(fn, sym[key(a1, True)][0])] += n
        print(f"  inside artillery profiler sites: {arty:.0f} {unit} = {100.0 * arty / max(1, ai):.1f}% of AI, "
              f"{100.0 * arty / max(1, t['all']):.2f}% of the thread")
        for s, n in by_site.most_common():
            print(f"    {s:28s} {n:8.0f}  {100.0 * n / max(1, ai):5.1f}% of AI")
        print("  hottest functions, whole AI:")
        for fn, n in fn_all.most_common(top):
            print(f"    {n:8.0f} {100.0 * n / max(1, ai):5.1f}%  {short(fn)}")
        print("  hottest functions inside artillery sites:")
        for fn, n in fn_arty.most_common(top):
            print(f"    {n:8.0f} {100.0 * n / max(1, arty):5.1f}%  {short(fn)}")
        print("  hottest lines inside artillery sites:")
        for (fn, ln), n in line_arty.most_common(top):
            print(f"    {n:8.0f} {100.0 * n / max(1, arty):5.1f}%  {ln:28s} {short(fn, 70)}")

if __name__ == "__main__":
    main()
