#!/usr/bin/env python3
"""alias_sweep.py <sweep dir> [<more sweep dirs>…] --out <dir> — 2d · amend k · k.4, the aliasing sweep's read
(design `sweep-2d/amendk-design.md` §2d). Each sweep dir holds what `-MapAliasSweep` wrote: records.jsonl and, per measured
orb and step, `<sharp>-<pass>-<k>-<slot>-<kind>-drawn.png` (the Map's render) and, for Good Flow orbs, `-truth.png` (the
shown tier's still drawn by Good Flow's own renderer at ≥ 4 × the drawn pixels, box-filtered 4 × 4 per pixel, under the
same alpha band over the frame with that orb hidden).

Per Good Flow orb and step (pixels of other orbs that reach into the crop, and the 2 pt region ring, are left out):
  E_pic  = mean |drawn − truth| inside 0.45 D (8-bit levels, RGB mean)
  E_edge = the same on the 0.45–0.62 D band (the orb's edge; its alpha band is 0.52–0.62 D)
  E_hf   = the same where the truth's luminance gradient is in its top 10 % (inside 0.45 D): the picture's own edges
Per orb, between adjacent steps (Good Flow and Flat): Δ_k = mean |canon_k − canon_k+1|, each crop resampled to a canonical
256 px disc by its centre and D (inside 0.45 D).
Flags: E_hf > 2 × its median over the sweep (run · pass · sharpness); Δ_k > 2 × the median of its 4 neighbours (k−2 … k+2).
Writes table.tsv, flags.txt, summary.txt and the sheet (2 × nearest-neighbour crops: 1.0× | 1.5× | truth at flagged steps).
"""
import sys, os, json, argparse
import numpy as np
from PIL import Image, ImageDraw

ap = argparse.ArgumentParser()
ap.add_argument("dirs", nargs="+")
ap.add_argument("--out", required=True)
ap.add_argument("--sheet-max", type=int, default=16)
a = ap.parse_args()
os.makedirs(a.out, exist_ok=True)

def load(d):
    recs = [json.loads(l) for l in open(os.path.join(d, "records.jsonl")) if l.strip()]
    for r in recs: r["dir"] = d; r["run"] = os.path.basename(os.path.normpath(d))
    return recs

R = [r for d in a.dirs for r in load(d)]

def rgb(path): return np.asarray(Image.open(path).convert("RGB")).astype(np.float64)

def geom(r):
    h, w = r["h"], r["w"]
    ys, xs = np.mgrid[0:h, 0:w]
    px = r["x0"] + xs + 0.5; py = r["y0"] + ys + 0.5
    Dpx = r["D"] * 2.0
    d = np.hypot(px - r["cx"], py - r["cy"]) / Dpx
    ok = np.ones((h, w), bool)
    for ex, ey, er in r.get("nb", []):
        ok &= np.hypot(px - ex, py - ey) > er
    ring = np.abs(d * Dpx - 0.5 * Dpx) <= 3.5   # the region ring (2 pt = 4 px wide, centred on 0.5 D) and its aa
    return d, ok & ~ring

def lum(img): return img @ np.array([0.2126, 0.7152, 0.0722])

def bilinear(img, x, y):
    h, w = img.shape[:2]
    x = np.clip(x, 0, w - 1.001); y = np.clip(y, 0, h - 1.001)
    x0 = np.floor(x).astype(int); y0 = np.floor(y).astype(int); fx = (x - x0)[..., None]; fy = (y - y0)[..., None]
    a_ = img[y0, x0] * (1 - fx) + img[y0, x0 + 1] * fx
    b_ = img[y0 + 1, x0] * (1 - fx) + img[y0 + 1, x0 + 1] * fx
    return a_ * (1 - fy) + b_ * fy

N = 256
gu = (np.arange(N) + 0.5) / N * 1.2 - 0.6
GU, GV = np.meshgrid(gu, gu)
CMASK = np.hypot(GU, GV) < 0.45

def canon(r, img):
    Dpx = r["D"] * 2.0
    x = r["cx"] + GU * Dpx - r["x0"] - 0.5
    y = r["cy"] + GV * Dpx - r["y0"] - 0.5
    return bilinear(img, x, y)

def canon_ok(r):
    Dpx = r["D"] * 2.0
    X = r["cx"] + GU * Dpx; Y = r["cy"] + GV * Dpx
    ok = CMASK.copy()
    for ex, ey, er in r.get("nb", []): ok &= np.hypot(X - ex, Y - ey) > er
    return ok

rows = []
for r in R:
    f = os.path.join(r["dir"], r["file"])
    drawn = rgb(f + "-drawn.png")
    r["_canon"] = canon(r, drawn); r["_cok"] = canon_ok(r)
    r["E_pic"] = r["E_edge"] = r["E_hf"] = None
    if r["kind"] == "gf" and r.get("truth"):
        truth = rgb(f + "-truth.png")
        d, ok = geom(r)
        diff = np.abs(drawn - truth).mean(axis=2)
        inner = ok & (d < 0.45); edge = ok & (d >= 0.45) & (d <= 0.62)
        if inner.sum() > 20:
            r["E_pic"] = float(diff[inner].mean())
            L = lum(truth); gy, gx = np.gradient(L); g = np.hypot(gx, gy)
            t = np.quantile(g[inner], 0.90)
            hf = inner & (g >= t)
            r["E_hf"] = float(diff[hf].mean()) if hf.sum() else None
        if edge.sum() > 20: r["E_edge"] = float(diff[edge].mean())
    rows.append(r)

# Δ_k per orb series (run, pass, sharp, slot): between step k and the next step it was measured at (k±1 only)
from collections import defaultdict
series = defaultdict(list)
for r in rows: series[(r["run"], r["pass"], r["sharp"], r["slot"], r["kind"])].append(r)
for key, s in series.items():
    s.sort(key=lambda r: r["k"])
    for r in s: r["dk"] = None
    for i in range(len(s) - 1):
        p, q = s[i], s[i + 1]
        if abs(q["k"] - p["k"]) != 1: continue
        ok = p["_cok"] & q["_cok"]
        if ok.sum() < 50: continue
        p["dk"] = float(np.abs(p["_canon"] - q["_canon"]).mean(axis=2)[ok].mean())
        p["dk_tier"] = (p["shown"], q["shown"])
    dks = [(i, r["dk"]) for i, r in enumerate(s) if r["dk"] is not None]
    for j, (i, v) in enumerate(dks):
        nb = [w for jj, (_, w) in enumerate(dks) if jj != j and abs(jj - j) <= 2]
        s[i]["dk_med"] = float(np.median(nb)) if len(nb) >= 2 else None
        s[i]["dk_flag"] = bool(s[i]["dk_med"] is not None and v > 2 * s[i]["dk_med"] and v > 0.5)

# E_hf flags per (run, pass, sharp)
grp = defaultdict(list)
for r in rows:
    if r["E_hf"] is not None: grp[(r["run"], r["pass"], r["sharp"])].append(r["E_hf"])
med = {k: float(np.median(v)) for k, v in grp.items()}
for r in rows:
    m = med.get((r["run"], r["pass"], r["sharp"]))
    r["hf_med"] = m
    r["hf_flag"] = bool(r["E_hf"] is not None and m and r["E_hf"] > 2 * m)
    r.setdefault("dk_flag", False); r.setdefault("dk_med", None); r.setdefault("dk", None)

def fmt(v, n=2): return "-" if v is None else f"{v:.{n}f}"
cols = ["run", "pass", "sharp", "k", "cam", "slot", "kind", "D", "wanted", "shown", "ratio", "lod", "fallback", "E_pic", "E_edge", "E_hf", "hf_med", "hf_flag", "dk", "dk_med", "dk_flag", "truthPx"]
with open(os.path.join(a.out, "table.tsv"), "w") as fo:
    fo.write("\t".join(cols) + "\n")
    for r in sorted(rows, key=lambda r: (r["run"], r["pass"], r["sharp"], r["k"], r["kind"], -r["D"])):
        fo.write("\t".join(fmt(r[c]) if isinstance(r.get(c), float) else str(r.get(c)) for c in cols) + "\n")

out = []
def say(s=""): out.append(s); print(s)
runs = sorted(set(r["run"] for r in rows))
for run in runs:
    for ps in sorted(set((r["pass"], r["sharp"]) for r in rows if r["run"] == run)):
        S = [r for r in rows if r["run"] == run and (r["pass"], r["sharp"]) == ps]
        g = [r for r in S if r["kind"] == "gf"]; fl = [r for r in S if r["kind"] == "flat"]
        gt = [r for r in g if r["E_hf"] is not None]
        say(f"== {run} · {ps[0]} · sharpness {ps[1]:.2f}: {len(g)} Good Flow orb-steps ({len(gt)} with truth), {len(fl)} Flat orb-steps")
        if not gt: continue
        say(f"   E_pic median {np.median([r['E_pic'] for r in gt]):.2f} · E_edge median {np.median([r['E_edge'] for r in gt if r['E_edge'] is not None] or [0]):.2f} · E_hf median {med[(run,)+ps]:.2f} max {max(r['E_hf'] for r in gt):.2f}")
        # by the texel : px ratio (LOD) bucket
        for lo, hi, name in [(-9, 0, "magnified (ratio < 1)"), (0, 0.3, "near 1 : 1 (LOD 0–0.3)"), (0.3, 0.6, "LOD 0.3–0.6"), (0.6, 1.0, "LOD 0.6–1.0"), (1.0, 9, "LOD ≥ 1")]:
            b = [r for r in gt if lo <= r["lod"] < hi]
            if b: say(f"   {name:24s} n {len(b):3d} · E_hf mean {np.mean([r['E_hf'] for r in b]):.2f} · E_pic mean {np.mean([r['E_pic'] for r in b]):.2f} · flagged {sum(r['hf_flag'] for r in b)}")
        fb = [r for r in gt if r["fallback"]]
        say(f"   fallback (shown < wanted): {len(fb)}" + (f" · E_hf mean {np.mean([r['E_hf'] for r in fb]):.2f} vs {np.mean([r['E_hf'] for r in gt if not r['fallback']]):.2f}" if fb else ""))
        sw = [r for r in g if r["dk"] is not None and r.get("dk_tier") and r["dk_tier"][0] != r["dk_tier"][1]]
        ns = [r for r in g if r["dk"] is not None and r.get("dk_tier") and r["dk_tier"][0] == r["dk_tier"][1]]
        say(f"   Δ_k at a tier change: n {len(sw)} · mean {np.mean([r['dk'] for r in sw]) if sw else 0:.2f} · flagged {sum(r['dk_flag'] for r in sw)}  |  no tier change: n {len(ns)} · mean {np.mean([r['dk'] for r in ns]) if ns else 0:.2f} · flagged {sum(r['dk_flag'] for r in ns)}")
        fd = [r for r in fl if r["dk"] is not None]
        say(f"   Flat control Δ_k: n {len(fd)} · mean {np.mean([r['dk'] for r in fd]) if fd else 0:.2f} · flagged {sum(r['dk_flag'] for r in fd)}")
        say(f"   flags: E_hf {sum(r['hf_flag'] for r in g)} · Δ_k {sum(r['dk_flag'] for r in g)} (Good Flow) · Δ_k {sum(r['dk_flag'] for r in fl)} (Flat)")
open(os.path.join(a.out, "summary.txt"), "w").write("\n".join(out) + "\n")

flags = [r for r in rows if r["hf_flag"] or r["dk_flag"]]
with open(os.path.join(a.out, "flags.txt"), "w") as fo:
    for r in sorted(flags, key=lambda r: (r["run"], r["pass"], r["sharp"], r["k"])):
        why = (["E_hf %.2f > 2×%.2f" % (r["E_hf"], r["hf_med"])] if r["hf_flag"] else []) + (["Δ_k %.2f > 2×%.2f (tiers %s)" % (r["dk"], r["dk_med"], r.get("dk_tier"))] if r["dk_flag"] else [])
        fo.write(f"{r['run']} {r['pass']} {r['sharp']:.2f} k{r['k']:02d} cam {r['cam']:.3f} slot {r['slot']} {r['kind']} D {r['D']:.1f} wanted {r['wanted']} shown {r['shown']} ratio {r['ratio']:.2f} lod {r['lod']:.2f} fallback {r['fallback']}: {'; '.join(why)}\n")

# the sheet: at each flagged step (rest pass), the 1.0× drawn | 1.5× drawn | truth of the same orb, 2 × nearest neighbour
def crop_pair(run, sharp, k, slot):
    m = [r for r in rows if r["run"] == run and r["pass"] == "rest" and abs(r["sharp"] - sharp) < 1e-6 and r["k"] == k and r["slot"] == slot]
    return m[0] if m else None
sheet = []
seen = set()
for r in sorted(flags, key=lambda r: (-(r["E_hf"] or 0))):
    if r["pass"] != "rest" or r["kind"] != "gf": continue
    key = (r["run"], r["k"], r["slot"])
    if key in seen: continue
    seen.add(key)
    a1 = crop_pair(r["run"], 1.0, r["k"], r["slot"]); a5 = crop_pair(r["run"], 1.5, r["k"], r["slot"])
    if not (a1 and a5): continue
    sheet.append((r, a1, a5))
    if len(sheet) >= a.sheet_max: break
if sheet:
    tiles = []
    for r, a1, a5 in sheet:
        ims = [Image.open(os.path.join(a1["dir"], a1["file"] + "-drawn.png")).convert("RGB"),
               Image.open(os.path.join(a5["dir"], a5["file"] + "-drawn.png")).convert("RGB"),
               Image.open(os.path.join(a5["dir"], a5["file"] + ("-truth.png" if a5.get("truth") else "-drawn.png"))).convert("RGB")]
        s = min(1.0, 300 / max(ims[0].size))   # big orbs: a 300 px centre crop at 2 × (the detail), small: the whole orb
        cw = int(min(ims[0].size[0], 150)); ch = int(min(ims[0].size[1], 150))
        out_t = []
        for im in ims:
            W, H = im.size; c = im.crop(((W - cw) // 2, (H - ch) // 2, (W - cw) // 2 + cw, (H - ch) // 2 + ch)).resize((cw * 2, ch * 2), Image.NEAREST)
            out_t.append(c)
        lab = f"{r['run']} k{r['k']:02d} cam {r['cam']:.3f} D {r['D']:.0f} pt · 1.0×: tier {a1['shown']} ratio {a1['ratio']:.2f} E_hf {fmt(a1['E_hf'])} · 1.5×: tier {a5['shown']} ratio {a5['ratio']:.2f} E_hf {fmt(a5['E_hf'])} · truth"
        tiles.append((out_t, lab))
    TW = max(sum(t.size[0] for t in ts) + 20 for ts, _ in tiles); TH = sum(max(t.size[1] for t in ts) + 22 for ts, _ in tiles)
    sh = Image.new("RGB", (max(TW, 900), TH), (40, 40, 40)); dr = ImageDraw.Draw(sh); y = 0
    for ts, lab in tiles:
        dr.text((4, y + 4), lab, fill=(255, 255, 255)); x = 0; y += 20
        for t in ts: sh.paste(t, (x, y)); x += t.size[0] + 10
        y += max(t.size[1] for t in ts) + 2
    sh.save(os.path.join(a.out, "sheet-flagged.png"))
print(f"rows {len(rows)} · flags {len(flags)} · sheet {len(sheet)} → {a.out}")
