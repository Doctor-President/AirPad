#!/usr/bin/env python3
"""Sweep 2c · 1.3 speed fix-up — read a `-MacSpeedBench switch|zoom` recording (PerfRecorder JSON).
For each "speedbench <kind> <step> go" mark: in-process "input → free" (from the mark to the end of the last main-thread
busy span (≥ 4 ms, the recorder's) before 300 ms with none) and the longest busy span until the next step.
Usage: speedbench.py recording.json [--json]"""
import json, sys, statistics
r = json.load(open(sys.argv[1]))
marks = [(t, m) for t, m in r['marks'] if m.startswith('speedbench ') and m.endswith(' go')]
spans = sorted((s[0], s[0] + s[1] / 1000.0, s[1]) for s in r['spans'])
rows = []
for i, (t, m) in enumerate(marks):
    nxt = marks[i + 1][0] if i + 1 < len(marks) else t + 3
    _, kind, step, _ = m.split(' ')
    mine = [s for s in spans if s[1] >= t and s[0] < nxt]
    end = t
    for a, b, d in mine:
        if a - end > 0.3: break
        end = max(end, b)
    rows.append(dict(kind=kind, step=step, free=round((end - t) * 1000, 1), longest=round(max([d for _, _, d in mine] or [0]), 1),
                     over100=sum(1 for _, _, d in mine if d > 100)))
other = [m for _, m in r['marks'] if m.startswith('speedbench faces')]
if '--json' in sys.argv:
    print(json.dumps(rows)); sys.exit()
by = {}
for x in rows: by.setdefault(x['step'], []).append(x)
for step, xs in by.items():
    fr = [x['free'] for x in xs]; lo = [x['longest'] for x in xs]
    print(f"{xs[0]['kind']:6} {step:12} n={len(xs)}  free p50 {statistics.median(fr):6.1f} ms  [{', '.join(f'{v:.0f}' for v in fr)}]"
          f"  longest stall max {max(lo):6.1f} ms [{', '.join(f'{v:.0f}' for v in lo)}]  >100ms: {sum(x['over100'] for x in xs)}")
for m in other: print(m)
