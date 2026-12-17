#!/usr/bin/env python3
"""rig_cells.py <rig.png> [--save-dir D --prefix P] — find the parity rig's cells (non-black rows, split at the centre)
and print, per row, old-vs-new: mean |Δ| (0–255), share of pixels over 16, signed mean per channel."""
import sys, os
from PIL import Image
import numpy as np
NAMES = {0: ["carousel", "grid2", "vertical"], 1: ["entry", "quickCapture", "listThumb", "tile"], 2: ["glowTile", "glowBand", "pinnedBand"],
         3: ["gfListThumb", "gfCard"]}   # Good Flow (List thumb rim, 2026-12-17): no old engine

def cells(path):
    a = np.asarray(Image.open(path).convert("RGB")).astype(int)
    h, w, _ = a.shape
    nonblack = (a.max(2) > 3)
    rows = nonblack[:, w // 4: 3 * w // 4].any(1)
    rows[: int(h * 0.04)] = False                      # the status bar
    bands, y = [], 0
    while y < h:
        if rows[y]:
            y0 = y
            while y < h and rows[y]: y += 1
            if y - y0 > 20: bands.append((y0, y))
        y += 1
    out = []
    for (y0, y1) in bands:
        band = nonblack[y0:y1]
        xs = np.where(band.any(0))[0]
        mid = w // 2
        L = xs[xs < mid]; R = xs[xs >= mid]
        if len(L) == 0 or len(R) == 0: continue
        left = a[y0:y1, L.min(): L.max() + 1]; right = a[y0:y1, R.min(): R.max() + 1]
        ww = min(left.shape[1], right.shape[1]); out.append((left[:, :ww], right[:, :ww]))
    return out

def main():
    p = sys.argv[1]; page = 2 if "-p2" in os.path.basename(p) else (1 if "-p1" in os.path.basename(p) else 0)
    res = []
    for i, (o, n) in enumerate(cells(p)):
        name = NAMES[page][i] if i < len(NAMES[page]) else f"row{i}"
        d = n - o; ad = np.abs(d).mean(2)
        res.append((name, ad.mean(), (ad > 16).mean() * 100, d.reshape(-1, 3).mean(0)))
        if "--save-dir" in sys.argv:
            sd = sys.argv[sys.argv.index("--save-dir") + 1]; pre = sys.argv[sys.argv.index("--prefix") + 1]
            os.makedirs(sd, exist_ok=True)
            Image.fromarray(o.astype("uint8")).save(f"{sd}/{pre}-{name}-old.png"); Image.fromarray(n.astype("uint8")).save(f"{sd}/{pre}-{name}-new.png")
    for name, m, over, s in res:
        print(f"{os.path.basename(p):24s} {name:13s} mean|Δ| {m:5.2f}  >16: {over:5.2f}%  signed {s.round(2)}")

if __name__ == "__main__": main()
