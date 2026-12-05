#!/usr/bin/env python3
"""2d · stage 7 · 7.4 — read one phone-driver session (design-refs/sweep-2d/stage7-design.md §2e, §4c).

  read_phone.py <run dir>                 → <run dir>/read.json + a table, one column per case
  read_phone.py --table <run dir>…        → one markdown table, a column per run (the whole session's rows)

A run dir holds what the run script pulled from the app's container:
  recording.json   the recorder's whole session (`Caches/PerfRecordings/…`, the file the driver's DONE line names)
  phone-drive.json the driver's JSON lines (START header, one DONE line per case, the final DONE)
Cases are the spans between the driver's marks `phone-<case>-start` and `-end` (in place of bench_1439's posted steps).
Rows (bench_1439_read.py's, per case, plus the phone's):
  frames        presented drawables: code 20 (value 1) on a device — New's presented handler (7.6: stamped with presentedTime,
                as today's is; it was the handler's run time), today's via the SKView hook
                (code 32 = view id + 100000, the busiest view); on the Simulator New has no presented handler, so its link
                ticks (code 37) stand in, said in the row ("ticks").
  on time       gaps < 1.38 vsyncs (11.5 ms at 120 Hz; the display's top rate from the recording) inside the case, not crossing a pause / wake (7 / 8); gaps > 25 ms
  per second    frames in each whole second of the case: median · lowest
  main / frame  vitals main CPU ÷ frames in each 1 s sample (p50 / p95); New's code 37 whole, 37 − 19 (minus the drawable
                wait), 37 − 19 − 46 (minus both waits = the work); each 37 paired with the 19 / 46 stamped inside its own
                tick (2d stage 8 · 8.0); guard: < 95 % of the 37s paired with a 19 → FAIL and the 37 − … cells read void;
                ticks 7.2 skipped (a 47 in the tick, no 19 by design) are left out of the guard and counted beside it (8.6)
  waits         19 drawable wait p95; 46 in-flight wait p95; 47 skips in the case
  stills        48 tier fallbacks in the case (a fill made below the tier it aimed at for lack of room, k.4f; New only — the
                counter is in New's stills step, DEBUG || PANBENCH); the session's total in the header line
  GPU           38 p50 / p95 (in-app, on screen); fills 43 p95, 44 stills, 45 pool MB max
  memory        footprint at the case's start / end (driver), peak (vitals); the rest cases' baseline / after
  heat          thermal per minute (max of the vitals in it), battery (header)
  misses        `MapAdaptiveRate`'s rule computed, not applied: a gap > 12.5 ms is a miss; a 24-frame window with ≥ 3 misses
                is a "would demote"; per regime (rg= in the driver's marks: 1 = wells drawing)
  rest          New link ticks in the rest case (driver), code 37 / 3 counts, pauses (7), wakes by reason; the wait for the
                newcomer halos before it (7.6) and the halos left (the bar "0 frames at rest" reads a rest with 0 left)
  cards         opens · carded · picture landed before the first morph frame n / with a picture
"""
import json, sys, os, re, bisect, collections

def pct(a, p):
    a = sorted(a)
    return a[min(len(a) - 1, int((len(a) - 1) * p + 0.5))] if a else None

def r2(x): return None if x is None else round(x, 2)

# 2d stage 8 · 8.0 — pair each code 37 (New's tick, wall ms, stamped at the tick's END) with the wait row stamped inside
# that same tick: the latest one with t37 − v37 ≤ t_w − v_w and t_w ≤ t37 (the whole wait lies inside the tick), ±Q for the
# recorder's 0.1 ms stamps. Returns (one wait value per 37, 0 where none paired; how many paired).
# PAIR37=stamp brings back the old join (round(t, 4) equality) — the control the guard must FAIL; never for a reading.
Q = 1e-4
def pair37(m37, waits):
    if os.environ.get("PAIR37") == "stamp":
        j = {round(t, 4): v for t, v in waits}
        vals = [j.get(round(t, 4)) for t, _ in m37]
        return [v or 0 for v in vals], sum(1 for v in vals if v is not None)
    ws = sorted(waits); tw = [t for t, _ in ws]
    vals, n = [], 0
    for t, v in m37:
        s = t - v / 1000
        i = bisect.bisect_right(tw, t + Q) - 1
        if i >= 0 and tw[i] >= s - Q and tw[i] - ws[i][1] / 1000 >= s - Q:
            vals.append(ws[i][1]); n += 1
        else: vals.append(0)
    return vals, n

# 2d stage 8 · 8.6 (review L1) — the ticks 7.2's non-blocking take skipped: the take found no free buffer, stamped 46 and
# 47 and encoded nothing, so the tick has no 19 by design (its 37 − 19 is right: 0 subtracted). Each 37 is paired with a 47
# stamped inside its own tick (a zero-length stamp: t37 − v37 ≤ t47 ≤ t37, ±Q). A skipped tick with no 19 is left out of
# the guard's denominator and counted beside it. Under PAIR37=stamp (the control) nothing is left out, as before.
def skipped37(m37, skips, p19):
    if os.environ.get("PAIR37") == "stamp": return 0
    ts = sorted(t for t, _ in skips)
    n = 0
    for (t, v), w in zip(m37, p19):
        if w: continue
        i = bisect.bisect_right(ts, t + Q) - 1
        if i >= 0 and ts[i] >= t - v / 1000 - Q: n += 1
    return n

# the pairing guard: ≥ 95 % of the 37s that drew must find their 19, else every "37 − 19" cell is void
def guard37(n, total, skipped=0):
    drew = total - skipped
    share = 100 * n / drew if drew else 0
    return f"{n} / {drew} ({share:.1f} %) {'PASS' if share >= 95 else 'FAIL'} · {skipped} skipped"

def load(run):
    d = json.load(open(os.path.join(run, "recording.json")))
    lines = [json.loads(l) for l in open(os.path.join(run, "phone-drive.json")) if l.strip()]
    return d, lines

WAKE = {1: "touch", 2: "scroll", 3: "pinch", 4: "hover", 5: "defaults", 6: "external", 7: "delayed", 8: "haloStep", 9: "size",
        10: "appearance", 11: "keyboardZoom", 12: "momentum", 13: "active", 14: "foreground", 99: "other"}

def header_hz(run):
    try:
        return next((json.loads(l).get("maxFPS") for l in open(os.path.join(run, "phone-drive.json")) if '"START"' in l), None)
    except Exception: return None

def read(run):
    d, lines = load(run)
    by = collections.defaultdict(list)
    for t, c, v in d["probe"]: by[int(c)].append((t, v))
    for k in by: by[k].sort()
    marks = [(t, str(n)) for t, n in d.get("marks", [])]
    header = next((l for l in lines if l.get("status") == "START"), {})
    rows = {l["case"]: l for l in lines if l.get("case")}
    sim = bool(d.get("device", {}).get("simulator"))
    # one vsync at the display's top rate: the bars' 11.5 ms (on time) and 12.5 ms (a miss) are 1.38 / 1.5 vsyncs at 120 Hz;
    # a 60 Hz Simulator reads against its own vsync (23 / 25 ms), so its rows still mean something
    hz = (d.get("device", {}).get("maxFPS") or header_hz(run) or 120)
    vs = 1000.0 / hz; ON, MISS = 1.38 * vs, 1.5 * vs
    out = {"run": os.path.basename(run.rstrip("/")), "map": header.get("map"), "simulator": sim,
           "battery": header.get("battery"), "batteryState": header.get("batteryState"), "lowPower": header.get("lowPower"),
           "orbs": header.get("orbs"), "view": header.get("view"), "maxFPS": header.get("maxFPS"),
           "hz": hz, "done": any(l.get("status") == "DONE" and "recording" in l for l in lines), "cases": []}
    # presented frames
    shown = [t for t, v in by[20] if v > 0]
    src = "presented"
    if not shown:
        vid = collections.Counter(int(v) for t, v in by[30]).most_common(1)
        if vid: shown = [t for t, v in by[32] if int(v) == vid[0][0] + 100000]
    if not shown:
        shown = [t for t, v in by[37]] or [t for t, v in by[3]]
        src = "ticks (no presented handler)"
    shown.sort()
    out["frames_source"] = src
    pw = sorted(t for c in (7, 8) for t, v in by[c])
    def crosses(x, y):
        i = bisect.bisect_right(pw, x); return i < len(pw) and pw[i] < y
    vit = d.get("vitals", [])
    seen = set()
    for t, n in marks:
        m = re.match(r"phone-(\w+)-start", n)
        if not m: continue
        name = m.group(1)
        end = next((t2 for t2, n2 in marks if t2 > t and n2.startswith(f"phone-{name}-end")), None)
        if end is None: continue
        key = name if name not in seen else f"{name}#{sum(1 for c in out['cases'] if c['case'].split('#')[0] == name) + 1}"
        seen.add(name)
        a0, a1 = t, end
        o = {"case": key, "seconds": round(a1 - a0, 1)}
        row = rows.get(name, {})
        fs = [x for x in shown if a0 <= x <= a1]
        g = [(y - x) * 1000 for x, y in zip(fs, fs[1:]) if not crosses(x, y)]
        o["frames"] = len(fs)
        if g:
            o["on_time_pct"] = round(100 * sum(1 for x in g if x < ON) / len(g), 1)
            o["gaps_over_25"] = sum(1 for x in g if x > 25)
            o["gap_p50_p95"] = [r2(pct(g, .5)), r2(pct(g, .95))]
        sec = []
        s = a0
        while s + 1 <= a1: sec.append(sum(1 for x in fs if s <= x < s + 1)); s += 1
        if sec: o["per_second_median_min"] = [pct(sec, .5), min(sec)]
        mpf = []
        for p, c in zip(vit, vit[1:]):
            if p[0] < a0 or c[0] > a1: continue
            fr = sum(1 for x in fs if p[0] < x <= c[0])
            if fr >= 30: mpf.append(c[3] / 100 * (c[0] - p[0]) * 1000 / fr)
        if mpf: o["main_vitals_p50_p95"] = [r2(pct(mpf, .5)), r2(pct(mpf, .95))]
        m37 = [(t3, v) for t3, v in by[37] if a0 <= t3 <= a1]
        if m37:
            # 2d stage 8 · 8.0: each 37 with the 19 / 46 stamped inside its own tick (was a join on round(t, 4), which
            # never matched: 37 is stamped at the tick's end, 19 when nextDrawable returns, so it subtracted 0)
            p19, n19 = pair37(m37, by[19])
            p46, n46 = pair37(m37, by[46])
            k19 = skipped37(m37, by[47], p19)   # 8.6 (L1): no 19 by design, out of the guard's denominator
            whole = [v for _, v in m37]
            less19 = [v - w for (_, v), w in zip(m37, p19)]
            less_both = [v - w - x for (_, v), w, x in zip(m37, p19, p46)]
            o["main37_p50_p95"] = [r2(pct(whole, .5)), r2(pct(whole, .95))]
            o["pair37_19"] = guard37(n19, len(m37), k19)
            o["pair37_46"] = f"{n46} / {len(m37)}"
            void = "PASS" not in o["pair37_19"]
            o["main37_less19_p95"] = "void (guard)" if void else r2(pct(less19, .95))
            o["main37_less_both_p95"] = "void (guard)" if void else r2(pct(less_both, .95))
        for code, k in ((19, "drawable_wait_p95"), (46, "inflight_wait_p95"), (38, "gpu38_p95"), (43, "fill_gpu_p95")):
            vs = [v for t3, v in by[code] if a0 <= t3 <= a1]
            if vs: o[k] = r2(pct(vs, .95))
        g38 = [v for t3, v in by[38] if a0 <= t3 <= a1]
        if g38: o["gpu38_p50"] = r2(pct(g38, .5))
        sk = [v for t3, v in by[47] if a0 <= t3 <= a1]
        o["skips"] = int(max(sk) - min(sk) + 1) if sk else 0
        fb = [v for t3, v in by[48] if a0 <= t3 <= a1]
        if header.get("map") == "new": o["stills_fallbacks"] = int(max(fb) - min(fb) + 1) if fb else 0
        st = sum(v for t3, v in by[44] if a0 <= t3 <= a1)
        if st: o["fill_stills"] = int(st)
        pb = [v for t3, v in by[45] if a0 <= t3 <= a1]
        if pb: o["pool_mb_max"] = round(max(pb) / 1048576, 2)
        if name == "rest":
            rw = next((t3 for t3, n3 in marks if a0 <= t3 <= a1 and n3.startswith("phone-rest-window")), a0)
            o["rest_window_ticks37"] = sum(1 for t3, v in by[37] if rw <= t3 <= a1)
            o["rest_window_updates3"] = sum(1 for t3, v in by[3] if rw <= t3 <= a1)
            wk = collections.Counter(WAKE.get(int(v), str(int(v))) for t3, v in by[8] if rw <= t3 <= a1)
            o["rest_window_wakes"] = dict(wk)
        o["ticks37"] = len(m37); o["updates3"] = sum(1 for t3, v in by[3] if a0 <= t3 <= a1)
        o["pauses7"] = sum(1 for t3, v in by[7] if a0 <= t3 <= a1); o["wakes8"] = sum(1 for t3, v in by[8] if a0 <= t3 <= a1)
        fp = [v[1] for v in vit if a0 <= v[0] <= a1]
        if fp: o["fp_peak"] = round(max(fp), 1)
        o["fp_start_end"] = [row.get("fpStart"), row.get("fpEnd")]
        th = collections.defaultdict(int)
        for v in vit:
            if a0 <= v[0] <= a1: th[int((v[0] - a0) // 60)] = max(th[int((v[0] - a0) // 60)], int(v[4]))
        o["thermal_per_min"] = [th[k] for k in sorted(th)]
        # MapAdaptiveRate's rule, computed: misses per regime (the regime of the segment's closing mark)
        seg = [(t3, n3) for t3, n3 in marks if a0 <= t3 <= a1]
        bounds = [a0] + [t3 for t3, _ in seg] + [a1]
        rg_of = []
        for t3, n3 in seg:
            mm = re.search(r"rg=(\d)", n3); rg_of.append(int(mm.group(1)) if mm else 0)
        rg_of.append(rg_of[-1] if rg_of else 0)
        miss = {0: [0, 0, 0], 1: [0, 0, 0]}   # frames, misses, would-demote windows
        for i in range(len(bounds) - 1):
            sf = [x for x in fs if bounds[i] <= x <= bounds[i + 1]]
            gg = [(y - x) * 1000 for x, y in zip(sf, sf[1:]) if not crosses(x, y)]
            flags = [x > MISS for x in gg]
            r = rg_of[i]
            miss[r][0] += len(flags); miss[r][1] += sum(flags)
            j = 0
            while j + 24 <= len(flags):
                if sum(flags[j:j + 24]) >= 3: miss[r][2] += 1; j += 24
                else: j += 1
        o["misses_by_regime"] = {f"rg{k}": {"frames": v[0], "misses": v[1], "wouldDemote": v[2]} for k, v in miss.items() if v[0]}
        for k in ("restNewTicks", "fpBaseline", "fpAfter", "paused", "quiet", "waited", "opens", "carded", "revealedPicked",
                  "pictureLanded", "pictureLate", "noPicture", "flicks", "pinches", "rows", "moved", "newTicks", "haloWait", "halosLeft"):
            if k in row: o[k] = row[k]
        out["cases"].append(o)
    rest = [c for c in out["cases"] if c["case"].startswith("rest")]
    if rest:
        out["fp_baseline"] = rest[0].get("fpBaseline")
        if len(rest) > 1: out["fp_after_fill"] = rest[-1].get("fpAfter")
        if out.get("fp_baseline") and out.get("fp_after_fill"): out["fp_delta"] = round(out["fp_after_fill"] - out["fp_baseline"], 1)
    out["fp_peak"] = round(max((v[1] for v in vit), default=0), 1)
    # 7.6 — probe 48 (New's stills step): the count so far, so the session's total is its last value (0 on New with none)
    out["stills_fallbacks"] = int(max(v for _, v in by[48])) if by[48] else (0 if header.get("map") == "new" else None)
    return out

def fmt(c, k):
    v = c.get(k)
    if v is None: return "–"
    if isinstance(v, list): return " / ".join("–" if x is None else str(x) for x in v)
    if isinstance(v, dict) and all(not isinstance(b, dict) for b in v.values()): return "; ".join(f"{a} {b}" for a, b in v.items()) or "none"
    if isinstance(v, dict): return "; ".join(f"{a}: {b['misses']}/{b['frames']} ({b['wouldDemote']})" for a, b in v.items())
    return str(v)

ROWS = [("seconds", "s"), ("frames", "frames"), ("on_time_pct", "on time % (< 1.38 vsync: 11.5 ms at 120) ≥ 95"), ("gaps_over_25", "gaps > 25 ms"),
        ("per_second_median_min", "frames / s median · lowest ≥ ~115"), ("main_vitals_p50_p95", "main / frame vitals p50 / p95"),
        ("main37_p50_p95", "main 37 p50 / p95"), ("pair37_19", "37 ↔ 19 paired in its tick (guard ≥ 95 %)"),
        ("pair37_46", "37 ↔ 46 paired in its tick"), ("main37_less19_p95", "main 37 − 19 p95"),
        ("main37_less_both_p95", "main 37 − 19 − 46 p95 ≤ 2.0"), ("drawable_wait_p95", "drawable wait 19 p95 ≤ 1"),
        ("inflight_wait_p95", "in-flight wait 46 p95 ≤ 1"), ("skips", "skips (47)"), ("stills_fallbacks", "stills tier fallbacks (48)"), ("gpu38_p50", "GPU 38 p50"),
        ("gpu38_p95", "GPU 38 p95 ≤ 4.0"), ("fill_gpu_p95", "fill GPU 43 p95"), ("pool_mb_max", "pool MB max"),
        ("fp_start_end", "footprint start / end MB"), ("fp_peak", "footprint peak MB"), ("thermal_per_min", "thermal per minute"),
        ("misses_by_regime", "misses / frames (would-demote) per regime"), ("ticks37", "New ticks (37)"),
        ("updates3", "Today updates (3)"), ("rest_window_ticks37", "rest window: New ticks (37)"),
        ("rest_window_updates3", "rest window: Today updates (3)"), ("rest_window_wakes", "rest window: wakes by reason"), ("pauses7", "pauses (7)"), ("restNewTicks", "rest: New link ticks (driver)"),
        ("haloWait", "rest: waited for the halos s"), ("halosLeft", "rest: halos left (0 = none live)"),
        ("fpBaseline", "rest: footprint baseline"), ("fpAfter", "rest: footprint after"), ("quiet", "seed: quiet"),
        ("waited", "seed: waited s"), ("opens", "cards: opens"), ("carded", "cards: carded"),
        ("revealedPicked", "cards: revealed picked"), ("pictureLanded", "cards: picture landed by 1st morph"),
        ("pictureLate", "cards: picture late"), ("flicks", "flicks"), ("pinches", "pinches")]

def print_run(o):
    print(f"run {o['run']} · {o['hz']} Hz · map {o['map']} · simulator {o['simulator']} · orbs {o['orbs']} · view {o['view']} · maxFPS {o['maxFPS']} · "
          f"battery {o['battery']} state {o['batteryState']} · lowPower {o['lowPower']} · frames from {o['frames_source']} · DONE {o['done']}")
    print(f"footprint baseline {o.get('fp_baseline')} · after fill {o.get('fp_after_fill')} · Δ {o.get('fp_delta')} (stop rule > 48 MB) · "
          f"peak {o.get('fp_peak')} · stills fallbacks {o.get('stills_fallbacks') if o.get('stills_fallbacks') is not None else '– (Today: no stills)'}")
    cs = o["cases"]
    print("| row | " + " | ".join(c["case"] for c in cs) + " |")
    print("|---|" + "---|" * len(cs))
    for k, label in ROWS:
        if any(k in c for c in cs): print(f"| {label} | " + " | ".join(fmt(c, k) for c in cs) + " |")

if __name__ == "__main__":
    if sys.argv[1] == "--table":
        for r in sys.argv[2:]: print_run(read(r)); print()
    else:
        o = read(sys.argv[1])
        json.dump(o, open(os.path.join(sys.argv[1], "read.json"), "w"), indent=1)
        print_run(o)
