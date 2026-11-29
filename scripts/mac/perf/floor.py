#!/usr/bin/env python3
"""floor.py <recording.json> [t0 t1 | --marks autoscroll | --phases phases.tsv] [--json]

Sweep 2c · 1.2 — the Cards floor reader (Ops design-refs/sweep-2c/cards-floor.md §2). Reads the recorder's `link` rows
([callback t, link timestamp, link targetTimestamp] per display-link tick; bench / DEBUG builds from 1.2 on) and splits the
gaps that are not one vsync into what they are:

  slips         the callback ran >= half a frame late against the frame before it (callback gap >= 1.5 P) while the
                link's own timestamp stayed on cadence (timestamp gap < 1.25 P): no frame skipped, the timer moved.
  half-steps    the link's OWN timestamp stepped by 1.5 P (1.25-1.75 P, i.e. 12.5 ms at 120): the display timeline moved
                half a frame (half a frame of time lost, not a whole frame). Reported apart: a 1.5 P cut sits on it.
  jitter        timestamp on cadence, callback gap off by >= 1 ms but < half a frame (and not a slip).
  missed        whole frames the link never fired for: timestamp gaps >= 1.75 P (14.6 ms at 120);
                frames = round(gap / P) - 1 each.
  deficit       frames of display time with no tick: (timestamp span / P + 1) - ticks (half-steps and missed together).
  one-vsync     share of timestamp gaps that are one frame (< 1.25 P); and, for the old readers' view, share of callback
                gaps within 1 ms of P.
  late          callback gaps >= 14.6 ms (not 12.5: that cut sits on the slip), and timestamp gaps >= 14.6 ms.
  fps           ticks per whole second of the window (timestamps), lowest / median; and the callback count the same way.

P is the display's frame (1 / maxFPS from the recording, 8.333 ms at 120). The window: two times (media clock, or wall
clock when > 1e9: the harness's own phases), the first "autoscroll start" .. "autoscroll end" marks (--marks autoscroll),
a phases.tsv (name, wall t0, wall t1; first row), or the whole recording. Old recordings with no `link` rows fall back
to callback-only figures (slips / jitter / missed then from callback gaps, as cards-floor.md's appendix).
"""
import json
import statistics
import sys


def pct(x, n):
    return 100.0 * x / n if n else 0.0


def window(d, args):
    off = d.get("wallOffset", 0.0)
    if "--marks" in args:
        name = args[args.index("--marks") + 1]
        starts = [m[0] for m in d["marks"] if m[1].startswith(name + " start")]
        ends = [m[0] for m in d["marks"] if m[1].startswith(name + " end")]
        if not starts or not ends:
            sys.exit(f"floor: no '{name} start' / '{name} end' marks")
        t0 = starts[0]
        t1 = next((e for e in ends if e > t0), None)
        if t1 is None:
            sys.exit(f"floor: no '{name} end' after the start")
        return t0, t1, f"marks {name}"
    if "--phases" in args:
        row = open(args[args.index("--phases") + 1]).readline().split("\t")
        return float(row[1]) - off, float(row[2]) - off, f"phase {row[0]}"
    nums = [a for a in args if a.replace(".", "", 1).isdigit()]
    if len(nums) >= 2:
        t0, t1 = float(nums[0]), float(nums[1])
        if t0 > 1e9:
            t0, t1 = t0 - off, t1 - off
        return t0, t1, "given"
    rows = d.get("link") or d.get("frames")
    return rows[0][0], rows[-1][0], "whole recording"


def seconds_counts(times, t0, t1):
    n = int(t1 - t0)
    if n < 1:
        return []
    c = [0] * n
    for t in times:
        i = int(t - t0)
        if 0 <= i < n:
            c[i] += 1
    return c


def main():
    argv = sys.argv[1:]
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return
    d = json.load(open(argv[0]))
    args = argv[1:]
    t0, t1, how = window(d, args)
    hz = d.get("device", {}).get("maxFPS") or 120
    P = 1000.0 / hz
    out = {"window": how, "t0": round(t0, 4), "t1": round(t1, 4), "seconds": round(t1 - t0, 2), "hz": hz,
           "windowPt": d.get("device", {}).get("windowPt"), "lowPower": d.get("device", {}).get("lowPower")}

    link = [r for r in d.get("link", []) if t0 <= r[0] <= t1]
    frames = [f for f in d.get("frames", []) if t0 <= f[0] <= t1]
    if len(link) >= 2:
        out["source"] = "link"
        cb_gap = [(link[i][0] - link[i - 1][0]) * 1000 for i in range(1, len(link))]
        ts_gap = [(link[i][1] - link[i - 1][1]) * 1000 for i in range(1, len(link))]
        lat = [(r[0] - r[1]) * 1000 for r in link]                  # callback after its vsync timestamp
        dur = [(r[2] - r[1]) * 1000 for r in link]                  # target - timestamp (the link's frame)
        n = len(ts_gap)
        on = [g < 1.25 * P for g in ts_gap]
        slips = sum(1 for c, o in zip(cb_gap, on) if o and c >= 1.5 * P)
        jitter = sum(1 for c, o in zip(cb_gap, on) if o and c < 1.5 * P and abs(c - P) >= 1.0)
        miss_gaps = [g for g in ts_gap if g >= 1.75 * P]
        missed = sum(max(2, round(g / P)) - 1 for g in miss_gaps)
        half = sum(1 for g in ts_gap if 1.25 * P <= g < 1.75 * P)    # a half-frame step on the link's OWN clock
        deficit = round((link[-1][1] - link[0][1]) * 1000 / P + 1 - len(link), 1)
        out.update({
            "ticks": len(link), "gaps": n,
            "slips": slips, "slips_per_s": round(slips / max(1e-9, t1 - t0), 2),
            "jitter": jitter,
            "missed_gaps": len(miss_gaps), "missed_frames": missed,
            "link_half_steps": half, "deficit_frames": deficit,
            "one_vsync_pct": round(pct(sum(on), n), 1),
            "one_vsync_cb_pct": round(pct(sum(1 for c in cb_gap if abs(c - P) < 1.0), n), 1),
            "late_cb_pct": round(pct(sum(1 for c in cb_gap if c >= 14.6), n), 1),
            "late_ts_pct": round(pct(sum(1 for g in ts_gap if g >= 14.6), n), 1),
            "late_cb_12_5_pct": round(pct(sum(1 for c in cb_gap if c >= 12.5), n), 1),
            "cb_latency_ms_p50": round(statistics.median(lat), 2),
            "cb_latency_ms_p95": round(sorted(lat)[int(0.95 * (len(lat) - 1))], 2),
            "link_frame_ms_p50": round(statistics.median(dur), 3),
        })
        fps_ts = seconds_counts([r[1] for r in link], t0, t1)
        fps_cb = seconds_counts([r[0] for r in link], t0, t1)
    else:
        out["source"] = "callbacks only (no link rows: an older build)"
        cb_gap = [f[1] for f in frames]
        n = len(cb_gap)
        slips = sum(1 for c in cb_gap if 11.5 <= c < 13.5)
        miss_gaps = [c for c in cb_gap if c >= 14.6]
        out.update({
            "ticks": len(frames), "gaps": n, "slips": slips, "slips_per_s": round(slips / max(1e-9, t1 - t0), 2),
            "jitter": sum(1 for c in cb_gap if c < 11.5 and abs(c - P) >= 1.0),
            "missed_gaps": len(miss_gaps), "missed_frames": sum(max(1, round(c / P)) - 1 for c in miss_gaps),
            "one_vsync_cb_pct": round(pct(sum(1 for c in cb_gap if abs(c - P) < 1.0), n), 1),
            "late_cb_pct": round(pct(sum(1 for c in cb_gap if c >= 14.6), n), 1),
            "late_cb_12_5_pct": round(pct(sum(1 for c in cb_gap if c >= 12.5), n), 1),
        })
        fps_ts = None
        fps_cb = seconds_counts([f[0] for f in frames], t0, t1)
    if fps_ts:
        out["fps_low"] = min(fps_ts); out["fps_median"] = statistics.median(fps_ts)
    if fps_cb:
        out["fps_cb_low"] = min(fps_cb); out["fps_cb_median"] = statistics.median(fps_cb)
    v = [x for x in d.get("vitals", []) if t0 <= x[0] <= t1]
    if v:
        out["cpu_pct"] = round(sum(x[2] for x in v) / len(v), 1)
        out["main_pct"] = round(sum(x[3] for x in v) / len(v), 1)
    sp = [s for s in d.get("spans", []) if t0 <= s[0] <= t1]
    out["main_busy_ge4ms"] = len(sp); out["main_busy_ms"] = round(sum(s[1] for s in sp), 1)

    if "--json" in args:
        print(json.dumps(out))
        return
    print(f"window {out['window']} · {out['seconds']} s · {hz} Hz (P {P:.3f} ms) · window pt {out['windowPt']} · "
          f"low power {out['lowPower']} · source {out['source']}")
    print(f"ticks {out['ticks']} · slips {out['slips']} ({out['slips_per_s']}/s) · jitter {out['jitter']} · "
          f"missed {out['missed_frames']} frames in {out['missed_gaps']} gaps"
          + (f" · link half-steps {out['link_half_steps']} · deficit {out['deficit_frames']} frames" if "link_half_steps" in out else ""))
    line = []
    if "one_vsync_pct" in out:
        line.append(f"one-vsync {out['one_vsync_pct']} % (link) / {out['one_vsync_cb_pct']} % (callback ±1 ms)")
    else:
        line.append(f"one-vsync {out['one_vsync_cb_pct']} % (callback ±1 ms)")
    line.append(f"late ≥14.6 ms {out['late_cb_pct']} % callback" + (f" / {out['late_ts_pct']} % link" if "late_ts_pct" in out else "")
                + f" (≥12.5: {out['late_cb_12_5_pct']} %)")
    print(" · ".join(line))
    fl = []
    if "fps_low" in out:
        fl.append(f"fps (link) lowest {out['fps_low']} median {out['fps_median']}")
    if "fps_cb_low" in out:
        fl.append(f"fps (callback) lowest {out['fps_cb_low']} median {out['fps_cb_median']}")
    if "cb_latency_ms_p50" in out:
        fl.append(f"callback after vsync p50 {out['cb_latency_ms_p50']} p95 {out['cb_latency_ms_p95']} ms · link frame {out['link_frame_ms_p50']} ms")
    print(" · ".join(fl))
    print(f"cpu {out.get('cpu_pct', '-')} % · main {out.get('main_pct', '-')} % · main busy ≥4 ms {out['main_busy_ge4ms']} times, {out['main_busy_ms']} ms")


if __name__ == "__main__":
    main()
