#!/usr/bin/env python3
"""2c-select.py — grades sweep 2c · 1.4's selection proof table (Ops design-refs/sweep-2c/selection-proof-table.md) from
one run.sh run of a 2c-select-<screen>.steps file (cards, list, collection, recents, map).

  2c-select.py <run dir>

Joins rperf.txt (each step's wall time, `ax` reads) to app.log's MACSEL lines (a DEBUG / PERFLOG build with
`-MacSelLog YES`; indices and counts only, never entry text):
  MACSEL sel n=<k> mode=<0|1> via=<…> idx=<sorted positions, first 16> at=<ms>
  MACSEL open idx=<i> via=<…> at=<ms>      MACSEL cursor idx=<i> cols=<c> extend=<0|1> at=<ms>
  MACSEL menu kind=<batch|entry> n=<k> idx=<i> at=<ms>      MACSEL items n=<count> view=<…> at=<ms>
  MACSEL band began mods=<…> / band ended n=<k>
Sweep 2d · stage 4 · window F — Map rows (2d-select-map.steps on the new Map, Cards' model): with MAP=1 in the environment the
rows whose Cards answer is a count of cards take the Map's count from the hook dump instead (EXP7, EXP8, EXP15, EXP16 = the
orbs the ⇧ / box rectangles touch; TOTAL = the library's orbs for ⌘A), row 1 reads "no mode" only (the card is the hook's),
and row 22 is the card → entry path (label r22-card: the mode ends via=open).
Each table row present in the steps file gets one PASS / FAIL (rows whose labels aren't in the run are skipped); INFO
lines report what a row records for T (row 8: the Finder's way or range-only; row 15e: whether the box auto-scrolled)."""
import re, sys, os
MAP = os.environ.get("MAP") == "1"
def env(k): return int(os.environ[k]) if k in os.environ else None

run = sys.argv[1]
steps = []   # (label, verb, time ms or None, raw line)
for line in open(os.path.join(run, "rperf.txt"), encoding="utf-8", errors="replace"):
    m = re.match(r"(\S+) (\S+) visible \S+ settled \S+ frames \d+ at (\d+)", line)
    if m: steps.append((m[1], m[2], float(m[3]), line.strip())); continue
    m = re.match(r"(\S+) (ax|reveal|front|focus|menu) .* at (\d+)", line)
    if m: steps.append((m[1], m[2], float(m[3]), line.strip())); continue
    if " NOT FOUND " in line or " menu " in line: steps.append((line.split()[0], "other", None, line.strip()))
events = []  # (t, kind, dict, raw)
for line in open(os.path.join(run, "app.log"), encoding="utf-8", errors="replace"):
    m = re.search(r"MACSEL (\w+)(.*?) at=(\d+)", line)
    if m: events.append((float(m[3]), m[1], dict(re.findall(r"(\w+)=(\S*)", m[2])), m[2].strip()))
if not events: print("no MACSEL lines in app.log (a DEBUG / PERFLOG build with -MacSelLog YES?)"); sys.exit(1)

def idxs(e): return [int(x) for x in e[2].get("idx", "").split(",") if x]
def window(i):
    t0 = steps[i][2]
    if t0 is None: return []
    t1 = next((s[2] for s in steps[i + 1:] if s[2] is not None), float("inf"))
    return [e for e in events if t0 - 30 <= e[0] < t1 - 30]
def by(label): return [i for i, s in enumerate(steps) if s[0] == label]
def present(*labels): return all(by(l) for l in labels)
def evs(label, kind=None): return [e for i in by(label) for e in window(i) if kind is None or e[1] == kind]
def sel(label):
    """The selection at the end of the step: (n, mode, via, idx), or None if it didn't change in that step."""
    s = evs(label, "sel")
    if not s: return None
    e = s[-1]; return (int(e[2]["n"]), int(e[2]["mode"]), e[2].get("via"), idxs(e))
def state_before(label):
    """The last selection line before the step (what is selected when it starts)."""
    i = by(label)
    if not i or steps[i[0]][2] is None: return None
    prior = [e for e in events if e[1] == "sel" and e[0] < steps[i[0]][2] - 30]
    if not prior: return (0, 0, None, [])
    e = prior[-1]; return (int(e[2]["n"]), int(e[2]["mode"]), e[2].get("via"), idxs(e))
def ax(label):
    for i in by(label):
        m = re.search(r" ax \S+ (\S+?)=(\S+)", steps[i][3])
        if m: return m[2]
    return None
def total_before(label):
    i = by(label); t = steps[i[0]][2] if i and steps[i[0]][2] else float("inf")
    items = [e for e in events if e[1] == "items" and e[0] < t]
    return int(items[-1][2]["n"]) if items else env("TOTAL")
def opened(label, via=None): return [e for e in evs(label, "open") if via is None or e[2].get("via") == via]

rows = []
def row(name, ok, detail=""): rows.append(("PASS" if ok else "FAIL", name, detail))
def info(name, detail): rows.append(("INFO", name, detail))
contig = lambda xs: bool(xs) and xs == list(range(xs[0], xs[0] + len(xs)))

if MAP and present("r1-click"):
    row("1 Map: click (no mode) → no mode (the card: hook)", not any(int(e[2]["mode"]) for e in evs("r1-click", "sel")), f"{[e[3] for e in evs('r1-click')]}")
elif present("r1-click"):
    row("1 click (no mode) opens, no mode", bool(opened("r1-click", "click")) and not any(int(e[2]["mode"]) for e in evs("r1-click", "sel")),
        f"{[e[3] for e in evs('r1-click')]}")
if present("r22a-back"):
    s = state_before("r2-select") if present("r2-select") else None
    row("22a back from the entry: mode off", s is None or s[1] == 0, f"{s}")
if present("r2-select"):
    s = sel("r2-select"); a = ax("r2-ax")
    row("2 Select button: mode on, 0 selected; button reads Done", s is not None and s[:2] == (0, 1) and s[2] == "button" and (a is None or a == "Done"),
        f"{s} · AXDescription {a}")
if present("r3-c3"):
    s = sel("r3-c3"); opens = sum(len(opened(l)) for l in ("r3-c1", "r3-c2", "r3-c3"))
    row("3 in the mode, 3 clicks: 3 selected, nothing opens", s is not None and s[:2] == (3, 1) and opens == 0, f"{s} · opens {opens} · AXSelected {ax('r3-ax')}")
if present("r4-esc"):
    s = sel("r4-esc"); row("4 Esc: mode off, 0 selected", s is not None and s[:2] == (0, 0) and s[2] == "esc", f"{s}")
if present("r5-cmd"):
    s = sel("r5-cmd")
    row("5 ⌘-click (no mode): mode on, that 1, nothing opens", s is not None and s[:2] == (1, 1) and s[2] == "cmd" and not opened("r5-cmd"), f"{s}")
if present("r6-cmd2", "r6-cmd3"):
    a, b, c = sel("r5-cmd"), sel("r6-cmd2"), sel("r6-cmd3")
    row("6 ⌘-click a second, then the first again: 1 (the second)", bool(a and b and c) and c[0] == 1 and c[3] != a[3] and set(c[3]) < set(b[3]), f"{a} → {b} → {c}")
if present("r7-shift1", "r7-shift2"):
    a, b = sel("r7-shift1"), sel("r7-shift2")
    if MAP: row(f"7 Map ⇧-click (no mode): mode on with it; ⇧-click another: the box's {env('EXP7')}", bool(a and b) and a[:2] == (1, 1) and b[0] == env("EXP7") and b[2] == "shift", f"{a} → {b}")
    else: row("7 ⇧-click (no mode): mode on with it; ⇧-click 4 further: 5", bool(a and b) and a[:2] == (1, 1) and b[0] == 5 and contig(b[3]), f"{a} → {b}")
if present("r8-f"):
    a, c, f = sel("r8-a"), sel("r8-c"), sel("r8-f")
    ok = bool(a and c and f) and f[1] == 1
    finder = ok and a[3][0] in f[3] and (f[0] == env("EXP8") if MAP else contig([x for x in f[3] if x != a[3][0]]))
    row("8 ⌘A ⌘C ⇧F: A + C…F", ok and finder, f"{a and a[3]} {c and c[3]} → {f and f[3]}")
    info("8 for T: the way ⇧ after ⌘-clicks went", "Finder's (A kept + C…F)" if finder else f"other: {f}")
if present("r9-cmdA"):
    s = sel("r9-cmdA"); t = total_before("r9-cmdA")
    row("9 ⌘A in the mode: every entry of the scope", s is not None and s[1] == 1 and t is not None and s[0] == t and s[2] == "cmdA", f"{s and s[0]} of {t}")
if present("r10-ground", "r10-cmdA"):
    g = sel("r10-ground"); s = sel("r10-cmdA"); t = total_before("r10-cmdA")
    row("10 ⌘A outside the mode (after a click on empty space): mode on, all", (g is None or g[1] == 0) and s is not None and s[1] == 1 and s[0] == t,
        f"ground {g} · {s and s[0]} of {t}")
if present("r11-down1", "r11-sdown2"):
    cur = [e for l in ("r11-down1", "r11-down2", "r11-down3", "r11-sdown1", "r11-sdown2") for e in evs(l, "cursor")]
    pos = [int(e[2]["idx"]) for e in cur]; cols = int(cur[0][2].get("cols", 1)) if cur else 1
    steps_ok = len(pos) == 5 and all(pos[k + 1] - pos[k] == cols for k in range(4))
    s = sel("r11-sdown2")
    row("11 ↓×3 then ⇧↓×2: one row per press, ⇧ extends", steps_ok and s is not None and s[0] == 2 * cols + 1 and contig(s[3]) and s[2] == "arrow",
        f"cursor {pos} (cols {cols}) · selected {s}")
if present("r12-right", "r12-left"):
    r = [int(e[2]["idx"]) for e in evs("r12-right", "cursor")]; l = [int(e[2]["idx"]) for e in evs("r12-left", "cursor")]
    row("12 → / ←: one card", bool(r and l) and l[-1] == r[-1] - 1, f"{r} {l}")
if present("r13-space", "r13-space2"):
    b = state_before("r13-space"); a, c = sel("r13-space"), sel("r13-space2")
    row("13 Space toggles the cursor entry", bool(a and c and b) and abs(a[0] - b[0]) == 1 and c[0] == b[0] and a[2] == "space", f"{b and b[0]} → {a} → {c and c[0]}")
if present("r14-return"):
    s = sel("r14-return")
    row("14 ↩ opens the cursor entry; mode left", bool(opened("r14-return", "return")) and s is not None and s[1] == 0, f"{[e[3] for e in evs('r14-return')]}")
if present("r15-box"):
    s = sel("r15-box"); began = evs("r15-box", "band")
    n15 = env("EXP15") if MAP else 4
    row(f"15 box drag from empty space over {n15}: mode on, those {n15}", s is not None and s[:2] == (n15, 1) and s[2] == "band", f"{s} · band lines {len(began)}")
if present("r15-back"):
    ns = [int(e[2]["n"]) for e in evs("r15-back", "sel")]
    row("15b dragging back shrinks it", bool(ns) and max(ns) >= 4 and ns[-1] < max(ns), f"n over the drag {ns}")
if present("r16-cmdbox"):
    b = state_before("r16-cmdbox"); s = sel("r16-cmdbox")
    want16 = env("EXP16") if MAP else (b[0] + 2 if b else None)
    row(f"16 ⌘-box over more: added (to {want16})", bool(b and s) and s[0] == want16 and set(b[3]) <= set(s[3]), f"{b} → {s}")
if present("r15e-edge"):
    ns = [int(e[2]["n"]) for e in evs("r15e-edge", "sel")]; s = sel("r15e-edge")
    info("15e box past the bottom edge (auto-scroll?)", f"n over the drag {ns[:3]}…{ns[-3:]} · last idx {s and s[3][-1:]} (positions beyond the first screen = it scrolled)")
if present("r17-menu"):
    m = [e[2] for e in evs("r17-menu", "menu")]; b = state_before("r17-menu")
    row("17 right-click a selected entry with 3 selected: the batch menu for 3", bool(m) and m[-1].get("kind") == "batch" and m[-1].get("n") == "3" and b and b[0] == 3,
        f"selected {b and b[0]} · menu {m}")
    c = state_before("r18-menu") if present("r18-menu") else None
    info("17 after Esc closes the menu", f"selection {c}")
if present("r18-menu"):
    m = [e[2] for e in evs("r18-menu", "menu")]
    row("18 right-click an unselected entry in the mode: its own menu", bool(m) and m[-1].get("kind") == "entry", f"{m}")
if present("r19-pick"):
    b = state_before("r19-tag"); s = sel("r19-pick")
    row("19 Bar · Tag on 2 selected: applied, mode ends", bool(b) and b[0] == 2 and s is not None and s[:2] == (0, 0) and s[2] == "bar", f"{b} → {s}")
if present("r20-ground"):
    s = sel("r20-ground"); row("20 click on empty space in the mode: cleared, mode stays", s is not None and s[:2] == (0, 1) and s[2] == "ground", f"{s}")
if present("r21-c2", "r21-esc"):
    labels = [s[0] for s in steps]
    span = labels[labels.index("r21-c2") + 1: labels.index("r21-esc")]
    changes = [e for l in set(span) for e in evs(l, "sel")]
    b = state_before("r21-esc")
    row("21 Cards ↔ List in the mode: the selection kept", not changes and b is not None and b[:2] == (2, 1), f"changes during the switch {[e[3] for e in changes]} · before Esc {b}")
if MAP and present("r22-card"):
    s = sel("r22-card"); b = state_before("r22-card")
    row("22 Map: in the mode, click the open card → the entry: mode off (via open)", bool(b) and b[1] == 1 and s is not None and s[:2] == (0, 0) and s[2] == "open", f"{b} → {s}")
if present("r22-return"):
    s = sel("r22-return"); after = state_before("r24-select") if present("r24-select") else None
    row("22 open an entry from the mode, come back: mode off", bool(opened("r22-return")) and s is not None and s[1] == 0 and (after is None or after[1] == 0), f"{s} · on return {after}")
if present("r23-select", "r23-esc"):
    a, b = sel("r23-select"), sel("r23-esc")
    row("23 Map: Select button → the Map's mode on; Esc leaves", bool(a and b) and a[:2] == (0, 1) and b[:2] == (0, 0) and b[2] == "esc", f"{a} → {b} · AXDescription {ax('r23-ax')}")
if present("r24-esc1", "r24-esc2"):
    a, b = sel("r24-esc1"), sel("r24-esc2")
    row("24 text in the search, Esc: the field's first; 2nd Esc leaves the mode", (a is None or a[1] == 1) and b is not None and b[1] == 0 and b[2] == "esc", f"{a} → {b}")
if present("r25-menu"):
    s = sel("r25-menu"); row("25 View › Select Entries: mode on", s is not None and s[:2] == (0, 1) and s[2] == "menu", f"{s}")

for st, name, d in rows: print(f"{st:4}  {name}   {d}")
graded = [r for r in rows if r[0] != "INFO"]
missing = [s[3] for s in steps if "NOT FOUND" in s[3]]
print(f"\n{sum(r[0] == 'PASS' for r in graded)} of {len(graded)}" + (f" · NOT FOUND: {missing}" if missing else ""))
