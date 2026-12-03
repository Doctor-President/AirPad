#!/usr/bin/env python3
"""2d stage 0 — one Map run at T's full-screen size, read the same way for today's SpriteKit Map and the trial Map.
  bench_1439_read.py <run dir>            → <run dir>/read.json + a few lines
  bench_1439_read.py --table <run dir>…   → a markdown table, one column per run, the bars beside each row
Input = the map-* steps of bench_1439.steps (rperf labels), from the first to the last posted input after the Map opened.
Rows:
  size        the Map layer's bounds in pt: the trial's "metal layers trial map:" mark (its CAMetalLayer), the new Map's
              "metal layers new map:" mark (2d stage 3; its CAMetalLayer, once a second while recording), today's Map's
              "map views:" mark (the SKView on screen, win 1 hid 0); the last one before the input ends
  on time     present gaps of the Map's own drawables (code 32 = view id + 100000) inside the input block, not crossing a
              pause / wake (7 / 8): share < 11.5 ms (one vsync at 120 Hz); two-vsync share; gaps > 25 ms
  per second  "full input seconds": whole seconds inside the block in which posted input never stops for more than 0.25 s
              (a trackpad hold — fingers still — is not one): presented frames, median and lowest
  main / frame  vitals (the recorder's 1 s samples): main-thread CPU in the sample ÷ frames presented in it, over the
              samples lying inside full input seconds: p50 / p95 across samples. Same measure for both Maps. The trial
              also writes its own per frame row (code 37, link callback → commit incl. the drawable wait; 37 − 19 = work)
  GPU / frame the trial's command buffer GPU time (code 38) per repeat; both Maps from the Metal System Trace run (gpu-summary.txt)
  drawable wait  code 19 (nextDrawable on the Map's layer), inside the block, p50 / p95
  rest        from 0.5 s after the last input, 10 s: frames presented, link ticks (1), scene updates (3), process CPU %
              mean (vitals, recorder on)
  asked rate  code 3 values inside the block (today's Map asks 120 / 60; the trial has no chooser) + "map rate 120→60" marks
  fills       2d stage 3 (the new Map with Good Flow stills): codes 43 (a fill buffer's own GPU ms, from 3.6: what it adds
              after its frame's end), 44 (its stills), 45 (the
              pool's bytes) inside the block: fill GPU per buffer p50 / p95 / max, frame + fill GPU p95 (each fill paired
              with the last code 38 before it), fills / s over the input block, pool bytes max; absent (–) when none
  fastcores   2d fast-core try (-MapFastCores): the "fastcores arm / disarm" marks (the kernel's readback): arms, arms that
              took (kr 0 and the thread in mode RR), disarms, once-a-second readbacks not RR while armed (demoted), arms
              inside the rest window, and whether the input block ended disarmed (the last mark before the rest window
              is a disarm); absent (–) when the run had no flag (the control must show none)
  energy      energy.csv (scripts/map/energy.py, proc_pid_rusage every 0.5 s), interpolated at the block's / rest's ends:
              process CPU energy mJ per s and CPU %, the P-core share of CPU time and of cycles; input block and rest
"""
import json, sys, re, os, collections, bisect

def pct(a, p):
    a = sorted(a)
    return a[min(len(a) - 1, int((len(a) - 1) * p + 0.5))] if a else None

def read(run):
    d = json.load(open(os.path.join(run, "recording.json")))
    wall = d.get("wallOffset", 0)
    steps = []
    for l in open(os.path.join(run, "rperf.txt")):
        m = re.match(r"^(\S+) (\S+) .* at (\d+)", l)
        if m: steps.append((int(m.group(3)) / 1000 - wall, m.group(1)))
    tmap = min((t for t, n in steps if n == "view-map"), default=None)
    out = {"run": os.path.basename(run.rstrip("/"))}
    setup = open(os.path.join(run, "setup.txt")).read() if os.path.exists(os.path.join(run, "setup.txt")) else ""
    out["setup"] = setup.splitlines()[0] if setup else ""
    q = os.path.join(run, "quiet.log")
    out["busy"] = sum(1 for l in open(q) if "BUSY" in l) if os.path.exists(q) else None
    if tmap is None: out["error"] = "no view-map step"; return out
    by = collections.defaultdict(list)
    for t, c, v in d["probe"]: by[int(c)].append((t, v))
    # the input block starts at the first measured step after the Map opened (rperf.txt lists no waits; the view-map
    # click itself is an input and is left out)
    after = sorted(t for t, n in steps if t > tmap + 0.01)
    tin = (after[0] - 0.05) if after else tmap + 1
    inp = sorted(r[1] for r in d["inputs"] if r[2] in (1, 4, 5) and r[1] >= tin)
    if not inp: out["error"] = "no Map input"; return out
    a0, a1 = inp[0], inp[-1]
    out["input_s"] = round(a1 - a0, 1)
    ids = collections.Counter(int(v) for t, v in by[30] if a0 <= t <= a1).most_common(1)
    vid = ids[0][0] if ids else None
    shown = sorted(t for t, v in by[32] if vid is not None and int(v) == vid + 100000)
    if not shown: shown = sorted(t for t, v in by[20] if v > 0)
    pw = sorted(t for c in (7, 8) for t, v in by[c])
    def crosses(x, y):
        i = bisect.bisect_right(pw, x); return i < len(pw) and pw[i] < y
    g = [(y - x) * 1000 for x, y in zip(shown, shown[1:]) if a0 <= x and y <= a1 and not crosses(x, y)]
    n = max(1, len(g))
    out["gaps"] = len(g)
    out["one_vsync_pct"] = round(100 * sum(1 for x in g if x < 11.5) / n, 1)
    out["two_vsync_pct"] = round(100 * sum(1 for x in g if 13.5 < x < 19.5) / n, 1)
    out["gaps_over_12_5"] = sum(1 for x in g if x > 12.5)
    out["gaps_over_25"] = sum(1 for x in g if x > 25)
    out["gap_p50_p95"] = [round(pct(g, .5) or 0, 2), round(pct(g, .95) or 0, 2)]
    # full input seconds: inside the block, input never stops > 0.25 s
    def flowing(x, y):
        i = bisect.bisect_left(inp, x); j = bisect.bisect_right(inp, y)
        pts = [x] + inp[i:j] + [y]
        return max(b - c for c, b in zip(pts, pts[1:])) <= 0.25
    full = []
    s = a0
    while s + 1 <= a1:
        if flowing(s, s + 1):
            full.append((s, sum(1 for t in shown if s <= t < s + 1))); s += 1
        else:
            s += 0.05
    F = [k for _, k in full]
    out["full_seconds"] = len(F)
    out["per_second_median"] = pct(F, .5); out["per_second_min"] = min(F) if F else None
    out["per_second"] = F
    out["seconds_under_115"] = sum(1 for x in F if x < 115)
    # the same seconds without a pause / wake inside (the trial's rest rule pauses the link 0.4 s after the last pan /
    # pinch change, also mid-gesture when the fingers rest; today's Map steps down to 8 Hz instead) — the 2b "full awake" row
    A = [k for s0, k in full if not any(s0 <= t < s0 + 1 for t in pw)]
    out["awake_seconds"] = len(A); out["awake_median"] = pct(A, .5); out["awake_min"] = min(A) if A else None
    out["pauses_in_block"] = sum(1 for t, v in by[7] if a0 <= t <= a1)
    lat = []
    for t, v in by[8]:
        if a0 < t <= a1:
            i = bisect.bisect_right(shown, t)
            if i < len(shown): lat.append((shown[i] - t) * 1000)
    out["wake_to_frame_ms_max"] = round(max(lat), 1) if lat else None
    # main thread per frame from vitals, samples inside flowing input
    vit = [v for v in d.get("vitals", [])]
    mpf = []
    for p, c in zip(vit, vit[1:]):
        t0, t1 = p[0], c[0]
        if t0 < a0 or t1 > a1 or not flowing(t0, t1): continue
        fr = sum(1 for t in shown if t0 < t <= t1)
        if fr >= 30: mpf.append(c[3] / 100 * (t1 - t0) * 1000 / fr)
    out["main_vitals_n"] = len(mpf)
    out["main_vitals_p50_p95"] = [round(pct(mpf, .5), 2), round(pct(mpf, .95), 2)] if mpf else None
    m37 = [v for t, v in by[37] if a0 <= t <= a1]
    if m37:
        w19 = {round(t, 4): v for t, v in by[19]}
        work = [v - w19.get(round(t, 4), 0) for t, v in by[37] if a0 <= t <= a1]
        out["main37_p50_p95"] = [round(pct(m37, .5), 2), round(pct(m37, .95), 2)]
        out["work37_p50_p95"] = [round(pct(work, .5), 2), round(pct(work, .95), 2)]
    gp = [v for t, v in by[38] if a0 <= t <= a1]
    if gp: out["gpu38_p50_p95"] = [round(pct(gp, .5), 2), round(pct(gp, .95), 2)]
    # 2d stage 3 — Good Flow's fills (codes 43–45), inside the block
    fg = [(t, v) for t, v in by[43] if a0 <= t <= a1]
    if fg:
        g38 = sorted((t, v) for t, v in by[38])
        t38 = [t for t, _ in g38]
        pair = []
        for t, v in fg:
            i = bisect.bisect_right(t38, t) - 1
            if i >= 0: pair.append(g38[i][1] + v)
        fv = [v for _, v in fg]
        out["fill_gpu_p50_p95_max"] = [round(pct(fv, .5), 2), round(pct(fv, .95), 2), round(max(fv), 2)]
        out["fill_buffers"] = len(fv)
        if pair: out["frame_fill_p95"] = round(pct(pair, .95), 2); out["frame_fill_over_4"] = sum(1 for x in pair if x > 4.0)
    st = sum(v for t, v in by[44] if a0 <= t <= a1)
    out["fills_per_s"] = round(st / max(a1 - a0, 0.001), 2) if by[44] else None
    pb = [v for t, v in by[45]]
    out["pool_mb_max"] = round(max(pb) / 1048576, 2) if pb else None
    dw = [v for t, v in by[19] if a0 <= t <= a1]
    out["drawable_wait_n"] = len(dw)
    out["drawable_wait_p50_p95"] = [round(pct(dw, .5), 2), round(pct(dw, .95), 2)] if dw else None
    asks = collections.Counter(int(v) for t, v in by[3] if a0 <= t <= a1)
    out["asked"] = dict(asks)
    out["rate_drops"] = [str(n)[:60] for t, n in d.get("marks", []) if "120→60" in str(n) and t >= tmap]
    # rest
    r0, r1 = a1 + 0.5, a1 + 10.5
    out["rest_frames"] = sum(1 for t in shown if r0 <= t < r1)
    out["rest_ticks"] = sum(1 for t, v in by[1] if r0 <= t < r1)
    out["rest_updates"] = sum(1 for t, v in by[3] if r0 <= t < r1)
    rc = [v[2] for v in vit if r0 + 1 <= v[0] <= r1]
    out["rest_cpu_pct"] = round(sum(rc) / len(rc), 2) if rc else None
    out["rest_covered_s"] = round(min(r1, max((v[0] for v in vit), default=0)) - r0, 1)
    # size
    size = None
    for t, name in d.get("marks", []):
        name = str(name)
        if t > a1: break
        m = re.search(r"metal layers (trial|new) map: \S+ depth \d+ bounds ([\d.]+)×([\d.]+)", name)
        if m: size = (float(m.group(2)), float(m.group(3)), f"{m.group(1)} CAMetalLayer")
        if name.startswith("map views:") and t >= tmap:
            for m in re.finditer(r"win 1 hid 0 paused \d rate \d+ (\d+)x(\d+)\]", name):
                size = (float(m.group(1)), float(m.group(2)), "SKView bounds (Int)")
    out["size"] = size
    out["window_pt"] = d.get("device", {}).get("windowPt")
    gs = os.path.join(run, "gpu-summary.txt")
    if os.path.exists(gs):
        m = re.search(r"AirPad: (\d+) cmdbufs, GPU ms per cmdbuf p50 ([\d.]+) p95 ([\d.]+) max ([\d.]+)", open(gs).read())
        if m: out["gpu_trace"] = {"cmdbufs": int(m.group(1)), "p50": float(m.group(2)), "p95": float(m.group(3)), "max": float(m.group(4))}
        m = re.search(r"WindowServer: (\d+) cmdbufs, GPU ms per cmdbuf p50 ([\d.]+) p95 ([\d.]+)", open(gs).read())
        if m: out["ws_trace"] = {"p50": float(m.group(2)), "p95": float(m.group(3))}
    out["size_ok"] = bool(size and abs(size[0] - 1439) <= 1 and abs(size[1] - 1028) <= 1)
    # 2d fast-core try — the policy's marks (a flagged run with no arm that took is thrown away, not read as "no effect")
    fc = [(t, str(n)) for t, n in d.get("marks", []) if str(n).startswith("fastcores")]
    if fc:
        arms = [(t, n) for t, n in fc if n.startswith("fastcores arm")]
        before_rest = [n for t, n in fc if t < r0 and not n.startswith("fastcores armed")]
        out["fastcores"] = {
            "arms": len(arms), "arms_ok": sum(1 for t, n in arms if " kr 0 " in n and "mode RR" in n),
            "disarms": sum(1 for t, n in fc if n.startswith("fastcores disarm")),
            "demoted": sum(1 for t, n in fc if n.startswith("fastcores armed") and " rt " in n and "mode RR" not in n),
            "arms_in_rest": sum(1 for t, n in arms if r0 <= t < r1),
            "disarmed_by_rest": bool(before_rest and before_rest[-1].startswith("fastcores disarm")),
            "first_arm": arms[0][1][:200] if arms else None,
            "last_disarm": next((n[:200] for t, n in reversed(fc) if n.startswith("fastcores disarm")), None)}
    en = os.path.join(run, "energy.csv")
    if os.path.exists(en):
        rows = []
        for l in open(en).read().splitlines()[1:]:
            v = l.split(",")
            if len(v) == 7: rows.append([float(v[0]) - wall] + [float(x) for x in v[1:]])
        def at(t):   # the cumulative counters at recording time t (linear between the polls)
            for x, y in zip(rows, rows[1:]):
                if x[0] <= t <= y[0]:
                    f = (t - x[0]) / max(y[0] - x[0], 1e-9)
                    return [a + (b - a) * f for a, b in zip(x[1:], y[1:])]
            return None
        def span(t0, t1):
            a, b = at(t0), at(t1)
            if a is None or b is None: return None
            dc = [y - x for x, y in zip(a, b)]; dt = t1 - t0
            return {"mj_per_s": round(dc[4] / 1e6 / dt, 1), "cpu_pct": round(dc[0] / 1e9 / dt * 100, 1),
                    "p_share_time": round(dc[1] / dc[0], 3) if dc[0] else None,
                    "p_share_cycles": round(dc[3] / dc[2], 3) if dc[2] else None}
        out["energy_input"] = span(a0, a1); out["energy_rest"] = span(r0, r1)
    return out

def f2(x): return "–" if x is None else f"{x[0]:.2f} / {x[1]:.2f}"

def table(runs):
    R = [read(r) for r in runs]
    rows = [
        ("Map layer (pt)", "1439 × 1028", lambda o: f"{o['size'][0]:.0f} × {o['size'][1]:.0f}" if o.get("size") else "–"),
        ("BUSY seconds", "0", lambda o: str(o.get("busy"))),
        ("input (s) · full input seconds", "≥ 15", lambda o: f"{o.get('input_s')} · {o.get('full_seconds')}"),
        ("frames on time (one vsync)", "≥ 95 %", lambda o: f"{o.get('one_vsync_pct')} %"),
        ("two-vsync · gaps > 25 ms", "–", lambda o: f"{o.get('two_vsync_pct')} % · {o.get('gaps_over_25')}"),
        ("frames per full input second: median · lowest", "≥ ~115", lambda o: f"{o.get('per_second_median')} · {o.get('per_second_min')}"),
        ("  same, seconds with no pause / wake inside: n · median · lowest", "≥ ~115", lambda o: f"{o.get('awake_seconds')} · {o.get('awake_median')} · {o.get('awake_min')}"),
        ("  pauses inside the input · wake → next frame max (ms)", "–", lambda o: f"{o.get('pauses_in_block')} · {o.get('wake_to_frame_ms_max')}"),
        ("main thread per frame, vitals p50 / p95 (ms)", "p95 ≤ 2.0", lambda o: f2(o.get("main_vitals_p50_p95"))),
        ("main per frame, trial code 37 (incl. wait) p50 / p95", "p95 ≤ 2.0", lambda o: f2(o.get("main37_p50_p95"))),
        ("GPU per frame, command buffer (code 38) p50 / p95", "p95 ≤ 4.0", lambda o: f2(o.get("gpu38_p50_p95"))),
        ("GPU per frame, Metal System Trace p50 / p95", "p95 ≤ 4.0", lambda o: f"{o['gpu_trace']['p50']:.2f} / {o['gpu_trace']['p95']:.2f}" if o.get("gpu_trace") else "–"),
        ("drawable wait p50 / p95 (ms)", "p95 ≤ 1", lambda o: f2(o.get("drawable_wait_p50_p95"))),
        ("rest 10 s: frames · process CPU %", "0 frames", lambda o: f"{o.get('rest_frames')} · {o.get('rest_cpu_pct')}"),
        ("asked rate during input", "–", lambda o: "/".join(str(k) for k in sorted(o.get("asked", {}))) or "–"),
        ("fill GPU per buffer p50 / p95 / max (codes 43) · buffers", "–", lambda o: "{:.2f} / {:.2f} / {:.2f} · {}".format(*o["fill_gpu_p50_p95_max"], o["fill_buffers"]) if o.get("fill_gpu_p50_p95_max") else "–"),
        ("frame + fill GPU p95 · fill ticks > 4.0 ms", "p95 ≤ 4.0", lambda o: f"{o['frame_fill_p95']:.2f} · {o['frame_fill_over_4']}" if o.get("frame_fill_p95") is not None else "–"),
        ("fast cores: arms (took) · disarms · demoted · arms in rest · disarmed by rest", "took = arms; 0 demoted; 0 in rest",
         lambda o: "{arms} ({arms_ok}) · {disarms} · {demoted} · {arms_in_rest} · {disarmed_by_rest}".format(**o["fastcores"]) if o.get("fastcores") else "–"),
        ("energy input: mJ / s · CPU % · P share time / cycles", "≤ +20 % mJ/s",
         lambda o: "{mj_per_s} · {cpu_pct} · {p_share_time} / {p_share_cycles}".format(**o["energy_input"]) if o.get("energy_input") else "–"),
        ("energy rest 10 s: mJ / s · CPU % · P share time", "unchanged",
         lambda o: "{mj_per_s} · {cpu_pct} · {p_share_time}".format(**o["energy_rest"]) if o.get("energy_rest") else "–"),
        ("fills / s (input block) · pool MB max", "–", lambda o: f"{o.get('fills_per_s') if o.get('fills_per_s') is not None else '–'} · {o.get('pool_mb_max') if o.get('pool_mb_max') is not None else '–'}"),
    ]
    print("| row | bar | " + " | ".join(o["run"] for o in R) + " |")
    print("|---|---|" + "---|" * len(R))
    for name, bar, fn in rows:
        cells = []
        for o in R:
            try: cells.append(fn(o))
            except Exception: cells.append("–")
        print(f"| {name} | {bar} | " + " | ".join(cells) + " |")

if __name__ == "__main__":
    if sys.argv[1] == "--table":
        table(sys.argv[2:])
    else:
        o = read(sys.argv[1])
        json.dump(o, open(os.path.join(sys.argv[1], "read.json"), "w"), indent=1)
        for k, v in o.items():
            if k != "per_second": print(f"{k}: {v}")
        print("per second:", " ".join(map(str, o.get("per_second", []))))
