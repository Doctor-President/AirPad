#!/usr/bin/env python3
"""2d stage 0 — compare two Map proof runs (scripts/map/run_proof.sh outputs).

  proof_compare.py <runA> <runB> [--tol-pt 0.5] [--tol-px 0] [--json out.json]

runX is a dir holding stills/ (manifest.jsonl + PNGs) and/or replay/ (replay.jsonl).
Stills: every PNG pixel-compared (max channel |A-B| over 0-255 and the share of pixels that differ at all) and every
still's numbers (camera, each orb's drawn place / scale / on-screen size, the region pills) compared.
  PASS when every still's max channel diff <= --tol-px (default 0: identical) AND its orb places agree to --tol-pt.
Replay: per frame, the max |Δ| of any orb's drawn place (scene pt), scale, on-screen diameter, title fade, the camera and
the pills (screen pt). PASS when the max orb place delta over all frames <= --tol-pt (default 0.5) and the orb sets,
frame counts and camera agree; the other columns are reported. Exit 0 on PASS.
"""
import sys, os, json, argparse
import numpy as np
from PIL import Image


def load_jsonl(p):
    with open(p) as f:
        return [json.loads(l) for l in f if l.strip()]


def orbs_of(rec, ids=None, stride=5):
    o = rec["o"]
    if ids is None:  # stills: [id, x, y, scale, diameter, title, id, ...]
        out = {}
        for i in range(0, len(o), stride + 1):
            out[o[i]] = o[i + 1:i + 1 + stride]
        return out
    a = np.asarray(o, dtype=np.float64).reshape(-1, stride)
    return a


def pills_delta(la, lb):
    da = {p[0]: p[1:] for p in la}; db = {p[0]: p[1:] for p in lb}
    if set(da) != set(db):
        return float("inf"), f"pill set {sorted(set(da) ^ set(db))}"
    worst = 0.0
    for k in da:
        worst = max(worst, abs(da[k][0] - db[k][0]), abs(da[k][1] - db[k][1]), abs(da[k][2] - db[k][2]))
    return worst, ""


def compare_stills(A, B, tol_px, tol_pt, rows):
    ma = load_jsonl(os.path.join(A, "manifest.jsonl")); mb = load_jsonl(os.path.join(B, "manifest.jsonl"))
    ha, hb = ma[0], mb[0]
    ok = True
    if ha.get("framings") != hb.get("framings") or ha.get("size") != hb.get("size"):
        rows.append(("stills", "framings/size", "FAIL", f"{ha.get('framings')} vs {hb.get('framings')}")); ok = False
    if ha.get("halos") != hb.get("halos"):
        rows.append(("stills", "halo orbs", "INFO", f"{ha.get('halos')} vs {hb.get('halos')}"))
    sa = {r["file"]: r for r in ma[1:]}; sb = {r["file"]: r for r in mb[1:]}
    if set(sa) != set(sb):
        rows.append(("stills", "set of stills", "FAIL", f"only in one: {sorted(set(sa) ^ set(sb))}")); ok = False
    n_equal = 0; worst_px = 0; worst_pt = 0.0; worst_pill = 0.0; per = []
    for f in sorted(set(sa) & set(sb)):
        ia = np.asarray(Image.open(os.path.join(A, f)).convert("RGB")).astype(np.int16)
        ib = np.asarray(Image.open(os.path.join(B, f)).convert("RGB")).astype(np.int16)
        if ia.shape != ib.shape:
            per.append((f, 999, 100.0, float("inf"), float("inf"))); ok = False; continue
        d = np.abs(ia - ib); mx = int(d.max()); share = float((d.max(axis=2) > 0).mean() * 100)
        oa, ob = orbs_of(sa[f]), orbs_of(sb[f])
        if set(oa) != set(ob):
            dpt = float("inf")
        else:
            dpt = max((max(abs(oa[k][0] - ob[k][0]), abs(oa[k][1] - ob[k][1])) for k in oa), default=0.0)
        dcam = max(abs(x - y) for x, y in zip(sa[f]["c"], sb[f]["c"]))
        dpill, _ = pills_delta(sa[f]["l"], sb[f]["l"])
        per.append((f, mx, share, dpt, dpill))
        n_equal += mx == 0
        worst_px = max(worst_px, mx); worst_pt = max(worst_pt, dpt, dcam); worst_pill = max(worst_pill, dpill)
        if mx > tol_px or dpt > tol_pt:
            ok = False
    bad = [p for p in per if p[1] > tol_px or p[3] > tol_pt]
    rows.append(("stills", f"{len(per)} stills pixel-identical", "PASS" if n_equal == len(per) else ("PASS" if not bad else "FAIL"),
                 f"{n_equal}/{len(per)} identical; worst max channel diff {worst_px}/255 (tol {tol_px})"))
    rows.append(("stills", "orb places + camera at each still", "PASS" if worst_pt <= tol_pt else "FAIL", f"max Δ {worst_pt:.4f} pt (tol {tol_pt})"))
    rows.append(("stills", "region pills at each still", "INFO", f"max Δ {worst_pill:.4f} (pos pt / alpha)"))
    for p in bad[:12]:
        rows.append(("stills", p[0], "FAIL", f"max ch {p[1]} · {p[2]:.3f}% px differ · orb Δ {p[3]:.4f} pt · pill Δ {p[4]:.4f}"))
    return ok, per


def load_frames_jsonl(p):
    with open(p) as f:
        return [json.loads(l) for l in f if l.strip()]


def orb_matrix(rec, n_fields):
    """(n_orbs, n_fields) float array; null (orb not on the Map) → NaN."""
    o = [np.nan if v is None else v for v in rec["o"]]
    return np.asarray(o, dtype=np.float64).reshape(-1, n_fields)


def masked_max(d):
    d = d[~np.isnan(d)] if d.size else d
    return float(d.max()) if d.size else 0.0


CARD_PT = (2, 3, 4, 5)       # focal screen x, y, diameter, final diameter (pt)
CARD_UNIT = (6, 7)           # scale progress, morph (0…1)
CARD_IDS = (0, 1, 8, 9)      # current id, disengaging id, shade hex, carded id


def card_delta(ka, kb):
    """(max pt Δ, max unit Δ, discrete mismatch?) for the card's 8 published values (+ the carded id)."""
    if not ka and not kb:
        return 0.0, 0.0, False
    if not ka or not kb:
        return float("inf"), float("inf"), True
    pt = max(abs(ka[i] - kb[i]) for i in CARD_PT)
    un = max(abs(ka[i] - kb[i]) for i in CARD_UNIT)
    return pt, un, any(ka[i] != kb[i] for i in CARD_IDS)


def hover_delta(ha, hb):
    """hv = [orb id, ring x, ring y, ring r, tag id, tag x, tag y] (view pt) or []."""
    if not ha and not hb:
        return 0.0, False
    if not ha or not hb:
        return float("inf"), True
    d = max(abs(ha[i] - hb[i]) for i in (1, 2, 3))
    if ha[4] is not None or hb[4] is not None:
        d = max(d, abs(ha[5] - hb[5]), abs(ha[6] - hb[6]))
    return d, ha[0] != hb[0] or ha[4] != hb[4]


def pills_split(la, lb):
    """(max pos Δ pt, max alpha Δ, set differs?)"""
    da = {p[0]: p[1:] for p in la}; db = {p[0]: p[1:] for p in lb}
    if set(da) != set(db):
        return float("inf"), float("inf"), True
    pos = 0.0; al = 0.0
    for k in da:
        pos = max(pos, abs(da[k][0] - db[k][0]), abs(da[k][1] - db[k][1])); al = max(al, abs(da[k][2] - db[k][2]))
    return pos, al, False


def haptic_delta(pa, pb):
    """(sequence differs?, max intensity Δ)"""
    if [(x[0], x[1]) for x in pa] != [(x[0], x[1]) for x in pb]:
        return True, float("inf")
    return False, max((abs(x[2] - y[2]) for x, y in zip(pa, pb)), default=0.0)


def compare_frames(name, ra, rb, tol_pt, rows, tol_unit=0.01):
    """Per-frame compare of two replay / scenario files (header + frames). Gated: orb places, camera, and — when both
    files carry them (2d · 1.0) — the pills, the card's 8 values, hover ring + tag, haptics. INFO: scale / diameter /
    title / alpha, the busy reason, the newcomer halos. Returns (ok, per-frame rows)."""
    ha, hb = ra[0], rb[0]
    ok = True
    if ha["ids"] != hb["ids"]:
        rows.append((name, "orb set", "FAIL", f"{len(ha['ids'])} vs {len(hb['ids'])} orbs")); return False, []
    if len(ra) != len(rb):
        rows.append((name, "frame count", "FAIL", f"{len(ra) - 1} vs {len(rb) - 1}")); ok = False
    if ha.get("halos") != hb.get("halos"):
        rows.append((name, "halo orbs", "INFO", f"{ha.get('halos')} vs {hb.get('halos')}"))
    fa_n, fb_n = len(ha.get("fields", [0] * 5)), len(hb.get("fields", [0] * 5))
    common = min(fa_n, fb_n)
    ext = "k" in ra[1] and "k" in rb[1] if len(ra) > 1 and len(rb) > 1 else False
    per = []  # frame, pos, scale, diam, title, cam, pill_pos, pill_alpha, alpha, card_pt, card_unit, hover
    acts = 0; pill_set = card_ids = hover_ids = hp_seq = 0; busy_diff = 0; halo_d = 0.0; hp_val = 0.0
    first_bad = {}
    for fa, fb in zip(ra[1:], rb[1:]):
        a = orb_matrix(fa, fa_n)[:, :common]; b = orb_matrix(fb, fb_n)[:, :common]
        if not np.array_equal(np.isnan(a[:, 0]), np.isnan(b[:, 0])):
            pos = float("inf")
        else:
            pos = masked_max(np.abs(a[:, 0:2] - b[:, 0:2]))
        d = np.abs(a - b)
        sc = masked_max(d[:, 2]); di = masked_max(d[:, 3]); ti = masked_max(d[:, 4])
        al = masked_max(d[:, 5]) if common >= 6 else 0.0
        cam = max(abs(x - y) for x, y in zip(fa["c"], fb["c"]))
        pp, pa_, pset = pills_split(fa["l"], fb["l"])
        if pset: pill_set += 1; first_bad.setdefault("pills", fa["f"])
        acts = max(acts, fa["a"], fb["a"])
        cpt = cun = hv = 0.0
        if ext:
            cpt, cun, cid = card_delta(fa["k"], fb["k"])
            if cid: card_ids += 1; first_bad.setdefault("card", fa["f"])
            hv, hid = hover_delta(fa["hv"], fb["hv"])
            if hid: hover_ids += 1; first_bad.setdefault("hover", fa["f"])
            hseq, hval = haptic_delta(fa.get("hp", []), fb.get("hp", []))
            if hseq: hp_seq += 1; first_bad.setdefault("haptics", fa["f"])
            else: hp_val = max(hp_val, hval)
            if fa.get("b") != fb.get("b"): busy_diff += 1
            ha_a = {x[0]: x[1] for x in fa.get("ha", [])}; ha_b = {x[0]: x[1] for x in fb.get("ha", [])}
            halo_d = max(halo_d, float("inf") if set(ha_a) != set(ha_b) else max((abs(ha_a[k] - ha_b[k]) for k in ha_a), default=0.0))
        per.append((fa["f"], pos, sc, di, ti, cam, pp, pa_, al, cpt, cun, hv))
    if not per:
        rows.append((name, "frames", "FAIL", "no frames")); return False, []
    P = np.array([p[1:] for p in per])
    worst = P.max(axis=0)
    wf = per[int(P[:, 0].argmax())][0]
    over = int((P[:, 0] > tol_pt).sum())
    def row(label, good, text):
        nonlocal ok
        ok = ok and good
        rows.append((name, label, "PASS" if good else "FAIL", text))
    row(f"orb places, {len(per)} frames", worst[0] <= tol_pt, f"max Δ {worst[0]:.4f} pt at frame {wf}; frames over {tol_pt}: {over}")
    row("camera", worst[4] <= tol_pt, f"max Δ {worst[4]:.4f}")
    rows.append((name, "orb scale / diameter / title" + (" / alpha" if common >= 6 else ""), "INFO",
                 f"max Δ {worst[1]:.5f} / {worst[2]:.4f} pt / {worst[3]:.4f}" + (f" / {worst[7]:.4f}" if common >= 6 else "")))
    if ext:
        row("region pills (pos pt / alpha / set)", worst[5] <= tol_pt and worst[6] <= tol_unit and pill_set == 0,
            f"max Δ {worst[5]:.4f} pt / {worst[6]:.4f}; frames with another pill set: {pill_set}")
        row("card 8 values (pt / progress+morph / ids)", worst[8] <= tol_pt and worst[9] <= tol_unit and card_ids == 0,
            f"max Δ {worst[8]:.4f} pt / {worst[9]:.4f}; frames with other ids: {card_ids}")
        row("hover ring + tag (pt / ids)", worst[10] <= tol_pt and hover_ids == 0,
            f"max Δ {worst[10]:.4f} pt; frames with another orb / tag: {hover_ids}")
        row("haptics (sequence / intensity)", hp_seq == 0 and hp_val <= tol_unit,
            f"frames with other events: {hp_seq}; max intensity Δ {hp_val:.4f}")
        rows.append((name, "busy reason", "INFO", f"frames that differ: {busy_diff}"))
        rows.append((name, "newcomer halos (alpha)", "INFO", f"max Δ {halo_d:.4f}"))
        if first_bad:
            rows.append((name, "first differing frame", "INFO", ", ".join(f"{k} @{v}" for k, v in first_bad.items())))
    else:
        rows.append((name, "region pills", "INFO", f"max Δ {max(worst[5], worst[6]):.4f} (pos pt / alpha) — no 1.0 fields in one run"))
    if acts and not ext:
        rows.append((name, "SKActions during the path", "WARN", f"up to {acts} nodes carried actions"))
    return ok, per


def compare_replay(A, B, tol_pt, rows):
    ra = load_frames_jsonl(os.path.join(A, "replay.jsonl")); rb = load_frames_jsonl(os.path.join(B, "replay.jsonl"))
    ok, per = compare_frames("replay", ra, rb, tol_pt, rows)
    # 2d · 1.0 — the action-driven scenarios and SpriteKit's measured curves (when the runs have them).
    sa = sorted(f for f in os.listdir(A) if f.startswith("scenario-")); sb = sorted(f for f in os.listdir(B) if f.startswith("scenario-"))
    for f in sorted(set(sa) | set(sb)):
        nm = f[len("scenario-"):-len(".jsonl")]
        if f not in sb:
            rows.append((nm, "scenario", "FAIL", "missing in the new run")); ok = False; continue
        if f not in sa:
            rows.append((nm, "scenario", "INFO", "new (not in the baseline)")); continue
        s_ok, _ = compare_frames(nm, load_frames_jsonl(os.path.join(A, f)), load_frames_jsonl(os.path.join(B, f)), tol_pt, rows)
        ok &= s_ok
    ca, cb = os.path.join(A, "curves.jsonl"), os.path.join(B, "curves.jsonl")
    if os.path.exists(ca) and os.path.exists(cb):
        la, lb = load_frames_jsonl(ca), load_frames_jsonl(cb)
        d = max((abs(x - y) for fa, fb in zip(la[1:], lb[1:]) for x, y in zip(fa["v"], fb["v"])), default=float("inf"))
        good = len(la) == len(lb) and la[0] == lb[0] and d <= 1e-3
        rows.append(("curves", "SKAction values per frame", "PASS" if good else "FAIL", f"max Δ {d:.6f} over {len(la) - 1} frames"))
        ok &= good
    elif os.path.exists(cb):
        rows.append(("curves", "SKAction values per frame", "INFO", "new (not in the baseline)"))
    return ok, per


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("a"); ap.add_argument("b")
    ap.add_argument("--tol-pt", type=float, default=0.5)
    ap.add_argument("--tol-px", type=int, default=0)
    ap.add_argument("--label", default="")
    ap.add_argument("--json")
    ap.add_argument("--perframe", help="write the replay's per-frame deltas (csv)")
    ap.add_argument("--partial", action="store_true", help="B may hold only some parts (stills or replay)")
    args = ap.parse_args()
    rows = []; ok = True; out = {}
    for part in ("stills", "replay"):   # a part only one run has (e.g. a stills-only control) is reported, not compared
        ha_, hb_ = os.path.isdir(os.path.join(args.a, part)), os.path.isdir(os.path.join(args.b, part))
        if ha_ != hb_:
            rows.append((part, "part", "FAIL" if ha_ and not args.partial else "INFO", f"only in {'A' if ha_ else 'B'}"))
            ok &= not (ha_ and not args.partial)
    if os.path.isdir(os.path.join(args.a, "stills")) and os.path.isdir(os.path.join(args.b, "stills")):
        s_ok, per = compare_stills(os.path.join(args.a, "stills"), os.path.join(args.b, "stills"), args.tol_px, args.tol_pt, rows)
        ok &= s_ok; out["stills"] = per
    if os.path.isdir(os.path.join(args.a, "replay")) and os.path.isdir(os.path.join(args.b, "replay")):
        r_ok, per = compare_replay(os.path.join(args.a, "replay"), os.path.join(args.b, "replay"), args.tol_pt, rows)
        ok &= r_ok; out["replay_max"] = [max(p[i] for p in per) for i in range(1, len(per[0]))] if per else []
        if args.perframe and per:
            with open(args.perframe, "w") as f:
                f.write("frame,pos_pt,scale,diameter_pt,title,camera,pill_pt,pill_alpha,alpha,card_pt,card_unit,hover_pt\n")
                for p in per: f.write(",".join(str(x) for x in p) + "\n")
    lab = f"[{args.label}] " if args.label else ""
    for r in rows:
        print(f"{lab}{r[0]:8s} {r[2]:5s} {r[1]:42s} {r[3]}")
    print(f"{lab}OVERALL {'PASS' if ok else 'FAIL'}")
    if args.json:
        json.dump({"ok": ok, "rows": rows}, open(args.json, "w"), indent=1, default=str)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
