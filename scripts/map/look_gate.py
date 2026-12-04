#!/usr/bin/env python3
"""2d stage 5 — the look gate (design `sweep-2d/stage5-design.md` §2g): the new Map's look stills against today's, same run.

  look_gate.py <today_stills_dir> <new_stills_dir> [--label mac] [--freeze bar.json] [--bar bar.json]
               [--sheets <dir>] [--json out.json] [--inputs]

Per still present in both (dark/light × overview/zoom), 0–255 units, the max over RGB per pixel, with the new Map's
region pills masked (today's stills have no SwiftUI pills):
  O = the union of the orb quads at the look's extent (+ 2 px), from today's manifest (centre + on-screen diameter):
      O mean |Δ|, the share of O pixels with |Δ| > 8, O p99.9;
  G = the rest: G mean |Δ|.
--freeze: the bar from the Flat cells (written once, at 5.1, before any look is ported; never loosened):
  per (ground: default | pro2, appearance, framing): O mean ≤ max(1.0, 2 × Flat's O mean); O share > 8 ≤ max(0.5 %, 2 × Flat's); G mean ≤ Flat's G + 0.5.
--bar: gate every non-Flat still against the frozen bar (Flat stills are gated too: they set it). A flagged still gets a
  sheet (today | new | |Δ| × 8, and the three worst orbs) under --sheets.
--dd (5.2b, the lead's ruling): a second column that cancels the ground: per Map, the look minus its own Flat (same ground,
  appearance and framing), then New's minus today's: dd = |(new look − new Flat) − (today look − today Flat)|, max over RGB,
  on the same O / G masks. Its bar is not fitted to the looks: the strictest O bar already frozen on that platform's light or
  zoom cells (min O mean, min O >8). A flagged look PASSES (dd) when dd passes AND its G equals Flat's G on the same mask
  (|ΔG| ≤ 0.01). The plain column stays as it is; the verdict is plain PASS, or dd PASS + G = Flat's.
--inputs: also compare the two Maps' `lookinputs.jsonl` (-MapLookInputsSelfTest) key by key, Float32 bits: keys on both
  must be byte-identical; keys only on today's side are counted as "n/a on New".
Exit 0 when every gated row passes.
"""
import sys, os, json, argparse
import numpy as np
from PIL import Image, ImageDraw

ap = argparse.ArgumentParser()
ap.add_argument("today"); ap.add_argument("new")
ap.add_argument("--label", default="")
ap.add_argument("--freeze"); ap.add_argument("--bar")
ap.add_argument("--sheets"); ap.add_argument("--json")
ap.add_argument("--inputs", action="store_true")
ap.add_argument("--dd", action="store_true", help="5.2b: the ground-cancelling column (see above)")
ap.add_argument("--extent", type=float, default=None, help="override the O mask's extent (orb radii)")
ap.add_argument("--pill-pad", type=float, default=0.0,
                help="INFO only (5.2 diagnosis): grow each pill's mask box by this many pt (the frozen bar is pad 0)")
a = ap.parse_args()
lab = f"[{a.label}] " if a.label else ""


def load(d):
    L = [json.loads(l) for l in open(os.path.join(d, "manifest.jsonl")) if l.strip()]
    return L[0], {r["file"]: r for r in L[1:]}


def load_inputs(d):
    p = os.path.join(d, "lookinputs.jsonl")
    out = {}
    if not os.path.exists(p):
        return None
    for l in open(p):
        if l.strip():
            r = json.loads(l)
            out.setdefault(r["still"], {})[r["k"]] = r["v"]
    return out


ht, T = load(a.today); hn, N = load(a.new)
W, H = ht["size"]; k = ht["pxPerPt"]
inT = load_inputs(a.today)   # also the study looks' extents (a_au_b.w)
inN = load_inputs(a.new) if a.inputs else None


def extent_for(still_key, look):
    """The look's quad extent (orb radii): the dump's a_au_b.w (the extent each study sprite was sized with), else 1."""
    if a.extent:
        return a.extent
    if inT and still_key in inT:
        ws = []
        for kk, v in inT[still_key].items():
            if kk.endswith(".a_au_b"):
                ws.append(np.frombuffer(bytes.fromhex(v.split()[3]), dtype=">f4")[0])
        if ws:
            return float(max(ws))
    return 1.0


def masks(rec, ext):
    cx, cy, cs = rec["c"]
    o = rec["o"]
    yy, xx = np.mgrid[0:int(H * k), 0:int(W * k)]
    O = np.zeros(xx.shape, bool)
    orbs = []
    for i in range(0, len(o), 6):
        oid, x, y, sc, dia, title = o[i:i + 6]
        vx = (x - cx) / cs + W / 2; vy = H / 2 - (y - cy) / cs
        r = dia / 2 * ext * k + 2
        px, py = vx * k, vy * k
        if px + r < 0 or py + r < 0 or px - r > W * k or py - r > H * k:
            continue
        x0, x1 = max(int(px - r), 0), min(int(px + r) + 2, int(W * k)); y0, y1 = max(int(py - r), 0), min(int(py + r) + 2, int(H * k))
        sub = (xx[y0:y1, x0:x1] - px) ** 2 + (yy[y0:y1, x0:x1] - py) ** 2 <= r * r
        O[y0:y1, x0:x1] |= sub
        orbs.append((oid, px, py, r))
    P = np.zeros(xx.shape, bool)   # the new Map's region pills (view pt, y down)
    for key, x, y, al in rec.get("l", []):
        if al <= 0.02:
            continue
        name = key.split(":", 1)[-1]
        hw = (6.5 * len(name) + 22 + a.pill_pad) * k; hh = (18 + a.pill_pad) * k
        P[max(int(y * k - hh), 0):int(y * k + hh), max(int(x * k - hw), 0):int(x * k + hw)] = True
    return O, P, orbs


rows = []; ok = True; res = {}
for f in sorted(N):
    if f not in T:
        rows.append((f, "FAIL", "no such still today")); ok = False; continue
    t, n = T[f], N[f]
    still = f[:-4]
    ext = extent_for(still, t["look"])
    O, P, orbs = masks(t, ext)
    ia = np.asarray(Image.open(os.path.join(a.today, f)).convert("RGB")).astype(np.int16)
    ib = np.asarray(Image.open(os.path.join(a.new, f)).convert("RGB")).astype(np.int16)
    if ia.shape != ib.shape:
        rows.append((f, "FAIL", f"sizes {ia.shape} vs {ib.shape}")); ok = False; continue
    d = np.abs(ia - ib).max(axis=2)
    Om = O & ~P; Gm = ~O & ~P
    od = d[Om]; gd = d[Gm]
    r = dict(still=still, look=t["look"], dark=t["dark"], framing=t["framing"], ext=ext,
             o_mean=float(od.mean()) if od.size else 0.0, o_share8=float((od > 8).mean() * 100) if od.size else 0.0,
             o_p999=float(np.percentile(od, 99.9)) if od.size else 0.0, g_mean=float(gd.mean()) if gd.size else 0.0,
             o_px=int(od.size), pills_px=int(P.sum()))
    worst = []
    for oid, px, py, rr in orbs:
        x0, x1 = max(int(px - rr), 0), int(px + rr) + 1; y0, y1 = max(int(py - rr), 0), int(py + rr) + 1
        sub = d[y0:y1, x0:x1][~P[y0:y1, x0:x1]]   # the pills masked here too
        if sub.size:
            worst.append((float(sub.mean()), oid, px, py, rr))
    worst.sort(reverse=True)
    r["worst"] = [(w[1], round(w[0], 2)) for w in worst[:3]]
    res[f] = r
    r["_d"] = d; r["_ia"] = ia; r["_ib"] = ib; r["_worst"] = worst[:3]; r["_Om"] = Om; r["_Gm"] = Gm

# freeze the bar from the Flat stills
if a.freeze:
    bar = {}
    for f, r in res.items():
        if r["look"] != "flat":
            continue
        key = f"{'pro2-' if '-pro2-' in f else ''}{'dark' if r['dark'] else 'light'}-{r['framing']}"
        bar[key] = dict(flat_o_mean=r["o_mean"], flat_o_share8=r["o_share8"], flat_g_mean=r["g_mean"],
                        o_mean_max=max(1.0, 2 * r["o_mean"]), o_share8_max=max(0.5, 2 * r["o_share8"]),
                        g_mean_max=r["g_mean"] + 0.5)
    json.dump(bar, open(a.freeze, "w"), indent=1)
    rows.append(("bar", "INFO", f"frozen from {len(bar)} Flat stills → {a.freeze}"))

bar = json.load(open(a.bar)) if a.bar else None
# 5.2b — the dd column's bar: the strictest O bar frozen on this platform's light or zoom cells (not fitted to the looks)
ddbar = None
if bar and a.dd:
    lz = [v for kk, v in bar.items() if not kk.endswith("dark-overview")]
    ddbar = dict(o_mean_max=min(v["o_mean_max"] for v in lz), o_share8_max=min(v["o_share8_max"] for v in lz))
    rows.append(("dd bar", "INFO", f"O mean ≤ {ddbar['o_mean_max']:.3f} · O >8 ≤ {ddbar['o_share8_max']:.3f} % (strictest light/zoom O bar)"))


def flat_of(f):
    parts = f[:-4].split("-")   # dark[-pro2]-<look>[-<strength>]-<framing>
    head = parts[:2] if parts[1] == "pro2" else parts[:1]
    return "-".join(head + ["flat", parts[-1]]) + ".png"


def dd_row(f, r):
    ff = flat_of(f)
    if ff not in res or ff == f:
        return None
    rf = res[ff]
    nf = np.asarray(Image.open(os.path.join(a.new, ff)).convert("RGB")).astype(np.int16)
    tf = np.asarray(Image.open(os.path.join(a.today, ff)).convert("RGB")).astype(np.int16)
    dd = np.abs((r["_ib"] - nf) - (r["_ia"] - tf)).max(axis=2)
    Om, Gm = r["_Om"], r["_Gm"]
    od = dd[Om]
    g_flat_same_mask = float(rf["_d"][Gm].mean()) if Gm.any() else 0.0
    return dict(dd_o_mean=float(od.mean()) if od.size else 0.0, dd_o_share8=float((od > 8).mean() * 100) if od.size else 0.0,
                dd_g_mean=float(dd[Gm].mean()) if Gm.any() else 0.0, g_flat=g_flat_same_mask)


for f, r in sorted(res.items()):
    key = f"{'pro2-' if '-pro2-' in f else ''}{'dark' if r['dark'] else 'light'}-{r['framing']}"   # the pro2 cells: their own Flat floor
    txt = (f"O mean {r['o_mean']:.3f} · O >8 {r['o_share8']:.3f} % · O p99.9 {r['o_p999']:.0f} · G mean {r['g_mean']:.3f}"
           f" · ext {r['ext']:.2f} · worst {', '.join(f'{w[0][:8]} {w[1]}' for w in r['worst'])}")
    if bar and key in bar:
        b = bar[key]
        fails = []
        if r["o_mean"] > b["o_mean_max"]: fails.append(f"O mean > {b['o_mean_max']:.3f}")
        if r["o_share8"] > b["o_share8_max"]: fails.append(f"O >8 > {b['o_share8_max']:.3f} %")
        if r["g_mean"] > b["g_mean_max"]: fails.append(f"G mean > {b['g_mean_max']:.3f}")
        st = "FAIL" if fails else "PASS"
        ddok = False
        if ddbar and r["look"] != "flat":
            q = dd_row(f, r)
            if q:
                r.update(q)
                ddf = []
                if q["dd_o_mean"] > ddbar["o_mean_max"]: ddf.append(f"dd O mean > {ddbar['o_mean_max']:.3f}")
                if q["dd_o_share8"] > ddbar["o_share8_max"]: ddf.append(f"dd O >8 > {ddbar['o_share8_max']:.3f} %")
                geq = abs(r["g_mean"] - q["g_flat"]) <= 0.01
                if not geq: ddf.append(f"G {r['g_mean']:.3f} ≠ Flat's {q['g_flat']:.3f}")
                ddok = not ddf
                r["dd_pass"] = ddok
                txt += (f" | dd O mean {q['dd_o_mean']:.3f} · dd O >8 {q['dd_o_share8']:.3f} % · dd G {q['dd_g_mean']:.3f}"
                        f" · Flat G (same mask) {q['g_flat']:.3f} → dd {'PASS' if ddok else 'FAIL: ' + '; '.join(ddf)}")
        if fails and ddok:
            st = "PASS*"; txt += " — plain FLAG (" + "; ".join(fails) + ") cancelled by dd"; fails = []
        if fails:
            ok = False; txt += " — FLAG: " + "; ".join(fails)
            if a.sheets:
                os.makedirs(a.sheets, exist_ok=True)
                ia, ib, d = r["_ia"], r["_ib"], r["_d"]
                h, w = d.shape
                sheet = Image.new("RGB", (w * 3, h + 260), (40, 40, 40))
                sheet.paste(Image.fromarray(ia.astype(np.uint8)), (0, 0))
                sheet.paste(Image.fromarray(ib.astype(np.uint8)), (w, 0))
                sheet.paste(Image.fromarray(np.clip(d * 8, 0, 255).astype(np.uint8)).convert("RGB"), (2 * w, 0))
                for j, (m, oid, px, py, rr) in enumerate(r["_worst"]):
                    rr2 = int(rr) + 4
                    box = (max(int(px) - rr2, 0), max(int(py) - rr2, 0), int(px) + rr2, int(py) + rr2)
                    for c, src in enumerate([ia, ib, np.clip(np.repeat(d[..., None], 3, 2) * 8, 0, 255)]):
                        crop = Image.fromarray(src.astype(np.uint8)).crop(box).resize((240, 240))
                        sheet.paste(crop, (j * 760 + c * 250, h + 10))
                ImageDraw.Draw(sheet).text((10, h + 245), f"{r['still']}: today | new | |d| x8 · {txt}", fill=(255, 255, 255))
                sheet.save(os.path.join(a.sheets, f"{r['still']}.png"))
    else:
        st = "INFO"
    rows.append((f, st, txt))

if a.inputs:
    if inT is None or inN is None:
        rows.append(("inputs", "FAIL", "no lookinputs.jsonl on one side")); ok = False
    else:
        for still in sorted(inN):
            if still not in inT:
                continue
            kt, kn = inT[still], inN[still]
            both = sorted(set(kt) & set(kn))
            diff = [x for x in both if kt[x] != kn[x]]
            only_t = sorted(set(kt) - set(kn)); only_n = sorted(set(kn) - set(kt))
            st = "FAIL" if diff or only_n else "PASS"
            if st == "FAIL": ok = False
            rows.append((f"inputs {still}", st, f"{len(both) - len(diff)}/{len(both)} keys byte-identical"
                         + (f" · differ: {', '.join(diff[:6])}" if diff else "")
                         + (f" · n/a on New: {len(only_t)} ({', '.join(sorted({x.split('/')[0].split('.')[0] for x in only_t})[:6])})" if only_t else "")
                         + (f" · only on New: {', '.join(only_n[:6])}" if only_n else "")))

for name, st, txt in rows:
    print(f"{lab}{st:5} {name:34} {txt}")
if a.json:
    json.dump({f: {k2: v for k2, v in r.items() if not k2.startswith("_")} for f, r in res.items()}, open(a.json, "w"), indent=1)
print(f"{lab}== {'PASS' if ok else 'FAIL'} ==")
sys.exit(0 if ok else 1)
