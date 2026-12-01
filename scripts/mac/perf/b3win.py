#!/usr/bin/env python3
# Sweep 2c block 3: per-window cost between rperf step times (recording.json + rperf.txt).
#   b3win.py <recording.json> <rperf.txt> [--screens]   windows = consecutive timed rperf lines (label … at <wall ms>)
# Per window: seconds, layer redraws (/s), recorder CPU % and main %, frames (fps), Good Flow probe (row 41 = GPU ms per
# live frame: n, p50, p95, max). --screens: every "screen:" mark with the step window it falls in.
import json, re, sys
d = json.load(open(sys.argv[1])); off = d["wallOffset"]
steps = []
for line in open(sys.argv[2]):
    m = re.match(r"^(\S+) .* at (\d{13})", line.strip())
    if m: steps.append((m.group(1), int(m.group(2)) / 1000 - off))
end = d["now"]
def pct(v, q):
    v = sorted(v); return v[min(len(v) - 1, int(q * len(v)))] if v else None
if "--screens" in sys.argv:
    for t, s in d["marks"]:
        if not s.startswith("screen:"): continue
        lab = "-"
        for i, (l, t0) in enumerate(steps):
            if t >= t0: lab = l
        print(f"{t:.2f} [{lab}] {s}")
    sys.exit()
for i, (lab, t0) in enumerate(steps):
    t1 = steps[i + 1][1] if i + 1 < len(steps) else end
    if t1 - t0 < 1.5: continue
    dr = sum(sum(c.values()) for t, c in d.get("draws", []) if t0 <= t <= t1)
    v = [x for x in d["vitals"] if t0 <= x[0] <= t1]
    cpu = sum(x[2] for x in v) / max(1, len(v)); main = sum(x[3] for x in v) / max(1, len(v))
    fr = [f for f in d.get("frames", []) if t0 <= (f[0] if isinstance(f, list) else f) <= t1]
    g = [p[2] for p in d.get("probe", []) if p[1] == 41 and t0 <= p[0] <= t1]
    gs = f" · GF live frames {len(g)} ({len(g)/(t1-t0):.1f}/s) GPU p50 {pct(g,.5):.2f} p95 {pct(g,.95):.2f} max {max(g):.2f} ms" if g else " · GF live frames 0"
    print(f"{lab:14s} {t1-t0:5.1f} s · layer redraws {dr} ({dr/(t1-t0):.1f}/s) · CPU {cpu:.1f} % · main {main:.1f} % · frames {len(fr)} ({len(fr)/(t1-t0):.1f}/s){gs}")
