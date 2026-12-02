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


def compare_replay(A, B, tol_pt, rows):
    ra = load_jsonl(os.path.join(A, "replay.jsonl")); rb = load_jsonl(os.path.join(B, "replay.jsonl"))
    ha, hb = ra[0], rb[0]
    ok = True
    if ha["ids"] != hb["ids"]:
        rows.append(("replay", "orb set", "FAIL", f"{len(ha['ids'])} vs {len(hb['ids'])} orbs")); return False, []
    if len(ra) != len(rb):
        rows.append(("replay", "frame count", "FAIL", f"{len(ra) - 1} vs {len(rb) - 1}")); ok = False
    if ha.get("halos") != hb.get("halos"):
        rows.append(("replay", "halo orbs", "INFO", f"{ha.get('halos')} vs {hb.get('halos')}"))
    per = []  # (frame, pos, scale, diam, title, cam, pill)
    acts = 0
    for fa, fb in zip(ra[1:], rb[1:]):
        a = orbs_of(fa, ids=True); b = orbs_of(fb, ids=True)
        d = np.abs(a - b)
        pos = float(d[:, 0:2].max()); sc = float(d[:, 2].max()); di = float(d[:, 3].max()); ti = float(d[:, 4].max())
        cam = max(abs(x - y) for x, y in zip(fa["c"], fb["c"]))
        pill, _ = pills_delta(fa["l"], fb["l"])
        acts = max(acts, fa["a"], fb["a"])
        per.append((fa["f"], pos, sc, di, ti, cam, pill))
    P = np.array([p[1:] for p in per]) if per else np.zeros((1, 6))
    worst = P.max(axis=0)
    wf = per[int(P[:, 0].argmax())][0] if per else -1
    over = int((P[:, 0] > tol_pt).sum())
    ok = ok and worst[0] <= tol_pt and worst[4] <= tol_pt
    rows.append(("replay", f"orb places, {len(per)} frames", "PASS" if worst[0] <= tol_pt else "FAIL",
                 f"max Δ {worst[0]:.4f} pt at frame {wf}; frames over {tol_pt}: {over}"))
    rows.append(("replay", "camera", "PASS" if worst[4] <= tol_pt else "FAIL", f"max Δ {worst[4]:.4f}"))
    rows.append(("replay", "orb scale / diameter / title fade", "INFO", f"max Δ {worst[1]:.5f} / {worst[2]:.4f} pt / {worst[3]:.4f}"))
    rows.append(("replay", "region pills", "INFO", f"max Δ {worst[5]:.4f} (pos pt / alpha)"))
    if acts:
        rows.append(("replay", "SKActions during the path", "WARN", f"up to {acts} nodes carried actions (not evaluated by the harness)"))
    return ok, per


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("a"); ap.add_argument("b")
    ap.add_argument("--tol-pt", type=float, default=0.5)
    ap.add_argument("--tol-px", type=int, default=0)
    ap.add_argument("--label", default="")
    ap.add_argument("--json")
    ap.add_argument("--perframe", help="write the replay's per-frame deltas (csv)")
    args = ap.parse_args()
    rows = []; ok = True; out = {}
    if os.path.isdir(os.path.join(args.a, "stills")) or os.path.isdir(os.path.join(args.b, "stills")):
        s_ok, per = compare_stills(os.path.join(args.a, "stills"), os.path.join(args.b, "stills"), args.tol_px, args.tol_pt, rows)
        ok &= s_ok; out["stills"] = per
    if os.path.isdir(os.path.join(args.a, "replay")) or os.path.isdir(os.path.join(args.b, "replay")):
        r_ok, per = compare_replay(os.path.join(args.a, "replay"), os.path.join(args.b, "replay"), args.tol_pt, rows)
        ok &= r_ok; out["replay_max"] = [max(p[i] for p in per) for i in range(1, 7)] if per else []
        if args.perframe and per:
            with open(args.perframe, "w") as f:
                f.write("frame,pos_pt,scale,diameter_pt,title,camera,pill\n")
                for p in per: f.write(",".join(str(x) for x in p) + "\n")
    lab = f"[{args.label}] " if args.label else ""
    for r in rows:
        print(f"{lab}{r[0]:7s} {r[2]:5s} {r[1]:38s} {r[3]}")
    print(f"{lab}OVERALL {'PASS' if ok else 'FAIL'}")
    if args.json:
        json.dump({"ok": ok, "rows": rows}, open(args.json, "w"), indent=1, default=str)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
