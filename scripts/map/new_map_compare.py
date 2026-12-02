#!/usr/bin/env python3
"""2d stage 2 — the new Map's stills (-MapLookStills … -MapRenderer new: the 4 Flat cells) against today's.

  new_map_compare.py <today_stills_dir> <new_stills_dir> [--tol-pt 0.5] [--sheet out.png] [--label mac]

Per still (dark/light × overview/zoom), from the two manifests:
  - orb set equal; every orb's drawn CENTRE (x, y, scene pt) and drawn RADIUS (world pt) within --tol-pt (gated).
    Today's radius = the orb's base radius (the new manifest's "dr" rows carry it) × today's drawn scale; the new Map's
    = base × scale read back from its GPU instance buffer.
  - camera equal (gated); titles: the orbs whose title shows (fade > 0.5) equal, orb by orb (gated);
  - the new Map's title glyphs drawn ("tg", 2.4 on) and the pixel difference against today's PNG (INFO: the rasterisers
    differ; stage 5 gates pixels). --sheet writes a contact sheet: today | new | |diff|×4, one row per still.
Exit 0 when every gated row passes.
"""
import sys, os, json, argparse
import numpy as np
from PIL import Image, ImageDraw


def load(d):
    L = [json.loads(l) for l in open(os.path.join(d, "manifest.jsonl")) if l.strip()]
    return L[0], {r["file"]: r for r in L[1:]}


def orbs(rec):
    o = rec["o"]
    return {o[i]: o[i + 1:i + 6] for i in range(0, len(o), 6)}


ap = argparse.ArgumentParser()
ap.add_argument("today"); ap.add_argument("new")
ap.add_argument("--tol-pt", type=float, default=0.5)
ap.add_argument("--sheet"); ap.add_argument("--label", default="")
a = ap.parse_args()
ht, T = load(a.today); hn, N = load(a.new)
lab = f"[{a.label}] " if a.label else ""
ok = True
rows = []
if ht["size"] != hn["size"] or ht["framings"] != hn["framings"]:
    rows.append(("header", "FAIL", f"size/framings {ht['size']} {ht['framings']} vs {hn['size']} {hn['framings']}")); ok = False
sheet_rows = []
for f in sorted(N):
    if f not in T:
        rows.append((f, "FAIL", "no such still today")); ok = False; continue
    t, n = T[f], N[f]
    ot, on = orbs(t), orbs(n)
    if set(ot) != set(on):
        rows.append((f, "FAIL", f"orb sets differ ({len(ot)} vs {len(on)})")); ok = False; continue
    dr = {r[0]: (r[1], r[2]) for r in n.get("dr", [])}
    dc = max(max(abs(ot[k][0] - on[k][0]), abs(ot[k][1] - on[k][1])) for k in ot)
    drad = max(abs(dr[k][1] * ot[k][2] - dr[k][0]) for k in ot) if dr else float("inf")
    dcam = max(abs(x - y) for x, y in zip(t["c"], n["c"]))
    tt = {k for k in ot if ot[k][4] > 0.5}
    # the new Map's titles: fade > 0.5 AND glyphs drawn for the orb (2.4's "dr" rows carry the glyph count)
    tn = {k for k in on if on[k][4] > 0.5 and (len(n.get("dr", [[]])[0]) < 4 or any(r[0] == k and r[3] > 0 for r in n["dr"]))}
    good = dc <= a.tol_pt and drad <= a.tol_pt and dcam <= a.tol_pt and tt == tn
    ok &= good
    ia = np.asarray(Image.open(os.path.join(a.today, f)).convert("RGB")).astype(np.int16)
    ib = np.asarray(Image.open(os.path.join(a.new, f)).convert("RGB")).astype(np.int16)
    d = np.abs(ia - ib) if ia.shape == ib.shape else None
    px = (f"mean |Δ| {d.mean():.2f}/255 · max {int(d.max())} · {float((d.max(axis=2) > 8).mean() * 100):.1f}% px > 8"
          if d is not None else f"shape {ia.shape} vs {ib.shape}")
    glyphs = f" · glyphs drawn {n['tg']}" if "tg" in n else ""
    rows.append((f, "PASS" if good else "FAIL",
                 f"centre Δ {dc:.4f} pt · radius Δ {drad:.4f} pt · camera Δ {dcam:.4f} · titles today {len(tt)} / new {len(tn)}"
                 f"{'' if tt == tn else ' (DIFFER)'}{glyphs} · pixels (INFO) {px}"))
    if a.sheet and d is not None:
        sheet_rows.append((f, ia.astype(np.uint8), ib.astype(np.uint8), np.clip(d * 4, 0, 255).astype(np.uint8)))
for r in rows:
    print(f"{lab}{r[1]:5s} {r[0]:32s} {r[2]}")
print(f"{lab}OVERALL {'PASS' if ok else 'FAIL'}")
if a.sheet and sheet_rows:
    W = 360
    ims = []
    for f, x, y, z in sheet_rows:
        h = int(x.shape[0] * W / x.shape[1])
        ims.append((f, [Image.fromarray(v).resize((W, h), Image.LANCZOS) for v in (x, y, z)], h))
    H = sum(h + 18 for _, _, h in ims) + 22
    S = Image.new("RGB", (3 * (W + 4) + 4, H), (128, 128, 128)); D = ImageDraw.Draw(S)
    D.text((6, 4), f"{a.label} today | new | |diff| x4", fill=(0, 0, 0))
    y = 22
    for f, three, h in ims:
        D.text((6, y + 2), f, fill=(0, 0, 0))
        for k, im in enumerate(three):
            S.paste(im, (4 + k * (W + 4), y + 16))
        y += h + 18
    S.save(a.sheet, optimize=True)
    print(f"{lab}sheet {a.sheet}")
sys.exit(0 if ok else 1)
