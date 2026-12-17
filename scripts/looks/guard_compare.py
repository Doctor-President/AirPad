#!/usr/bin/env python3
"""guard_compare.py <shots dir> <tag> <approved dir> [--write-refs <name>] — the looks guard's comparison (blob pilot).

Cuts every parity-rig shot `<tag>-<look>-p<page>[-e<n>].png` into its cells (scripts/looks/rig_cells.py) and compares the
RIGHT column (the build's shader) with the approved references:
  approved/current/<look>-p<page>-e<n>-<cell>.png    the shader's render of the approved values — TIGHT: mean |Δ| ≤ 1.0/255
                                                     and pixels over 16/255 ≤ 0.5 %  (any unapproved drift fails)
  approved/old-engine/<…>.png                        T's approved look drawn by the old SwiftUI field (10-18 values) —
                                                     the port's distance, reported, LOOSE: mean ≤ 4.0/255, over 16 ≤ 2.5 %
  Page 3 = Good Flow's cells (gfListThumb, gfCard; List thumb rim 2026-12-17): `current` only (no old engine).
--write-refs current|old-engine: store this shot's LEFT column (an ENGINE=old or ENGINE=new run) as those references.
Prints a table; exit 1 if any cell is over a threshold or a reference is missing.
"""
import sys, os, glob, re, json
import numpy as np
from PIL import Image
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from rig_cells import cells, NAMES

TH = {'current': (1.0, 0.5), 'old-engine': (4.0, 2.5)}
shots, tag, appr = sys.argv[1], sys.argv[2], sys.argv[3]
write = sys.argv[sys.argv.index('--write-refs') + 1] if '--write-refs' in sys.argv else None
rows, bad = [], 0
for p in sorted(glob.glob(os.path.join(shots, f'{tag}-*-p[0-9]*.png'))):
    m = re.match(rf'{re.escape(tag)}-(dark|light)-p(\d)(?:-e(\d+))?\.png$', os.path.basename(p))
    if not m: continue
    look, page, e = m.group(1), int(m.group(2)), int(m.group(3) or 0)
    for i, (left, right) in enumerate(cells(p)):
        name = NAMES[page][i] if i < len(NAMES[page]) else f'row{i}'
        key = f'{look}-p{page}-e{e}-{name}.png'
        if write:
            d = os.path.join(appr, write); os.makedirs(d, exist_ok=True)
            Image.fromarray(left.astype('uint8')).save(os.path.join(d, key)); continue
        for ref in (('current',) if name.startswith('gf') else ('current', 'old-engine')):   # Good Flow has no old engine
            rp = os.path.join(appr, ref, key)
            if not os.path.exists(rp):
                rows.append((key, ref, None, None, 'MISSING')); bad += ref == 'current'; continue
            r = np.asarray(Image.open(rp).convert('RGB')).astype(int)
            hh, ww = min(r.shape[0], right.shape[0]), min(r.shape[1], right.shape[1])
            d = np.abs(right[:hh, :ww] - r[:hh, :ww]).mean(2)
            mean, over = float(d.mean()), float((d > 16).mean() * 100)
            ok = mean <= TH[ref][0] and over <= TH[ref][1]
            rows.append((key, ref, mean, over, 'ok' if ok else 'DRIFT')); bad += not ok
if write:
    print(f'wrote {write} references → {appr}/{write}'); sys.exit(0)
print(f'{"cell":34s} {"reference":11s} {"mean|Δ|":>8s} {">16 %":>7s}')
for k, ref, mean, over, st in rows:
    print(f'{k:34s} {ref:11s} {"-" if mean is None else f"{mean:8.2f}"} {"-" if over is None else f"{over:7.2f}"}  {st}')
worst = {ref: max([r[2] for r in rows if r[1] == ref and r[2] is not None] or [0]) for ref in TH}
summary = {'cells': len({r[0] for r in rows}), 'failures': bad, 'worstMean': worst, 'thresholds': TH}
json.dump({'summary': summary, 'rows': rows}, open(os.path.join(shots, f'{tag}-guard.json'), 'w'), indent=1)
print(f'LOOKS GUARD: {"PASS" if bad == 0 else "FAIL"} · {summary["cells"]} cells · worst mean vs current {worst["current"]:.2f}/255 '
      f'(≤ {TH["current"][0]}), vs the old engine {worst["old-engine"]:.2f}/255 (≤ {TH["old-engine"][0]})')
sys.exit(0 if bad == 0 else 1)
