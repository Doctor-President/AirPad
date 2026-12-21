#!/usr/bin/env python3
"""Regenerates benchmark/cases-dates.json from the pilot library + the pilot's key points (references/questions.md and
months.md, written into FACTS below as synonym groups). supports = every entry (by lowercased title) whose SHIFTED date
is inside the question's window, so a citation to an in-window entry is fine and any other citation is "unsupported".
  python3 make_dates_cases.py [--months 3 | --end-date D] > ../benchmark/cases-dates.json
Window dates are given in PILOT dates; the shift moves them (the question wording is for the default --months 3)."""
import argparse, json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_pilot_library as M

# id, question, pilot window (from, to), type, groups, minFacts
Q = [
 ("DT1", "What was I thinking about in September?", ("2026-06-01", "2026-06-30"), [
   ["want the flat", "wanted the flat", "wants the flat"],
   ["let's do it", "flat 4", "applied", "denise"],
   ["pip & co", "pip and co", "not renewing", "17.5"],
   ["fran's knee", "knee op", "knee operation", "normanton"],
   ["lake district", "school trip", "31 drawings"],
   ["york", "46th", "surprise"],
   ["colin", "bowls"],
   ["running with sarah", "sarah"]], 3),
 ("DT2", "What happened in March?", ("2025-12-01", "2025-12-31"), [
   ["christmas", "shepherd", "panto"],
   ["napkin", "garden centre", "garden-centre", "extra-care", "extra care"],
   ["halden", "returns cage", "11,200", "best peak"],
   ["perimenopause", "3am", "year-end", "regional model"],
   ["hana", "cemetery", "anniversary", "kirsty"],
   ["christmas do", "shots", "automation article"]], 3),
 ("DT3", "What was I up to in October?", ("2026-07-01", "2026-07-31"), [
   ["offered", "keys", "81cm", "81 cm", "86cm", "86 cm"],
   ["pellow close", "clock", "recipe book", "loft"],
   ["dv paper", "£250", "retention payment", "no compulsory redundanc", "exit meeting", "sports day"],
   ["peak 2026", "without the plan being a person", "regional plan"],
   ["heat", "aircon", "air conditioning", "mezz"],
   ["normanton", "fran"]], 3),
 ("DT4", "What was going on in January?", ("2025-10-01", "2025-10-31"), [
   ["six hours", "kitchen floor", "pendant"],
   ["ward 12", "discharge", "reablement", "falls detector"],
   ["corvex", "go-live", "go live", "go/no-go", "hypercare"],
   ["near miss", "banksman", "crossing point c"],
   ["whitby", "sea glass", "sandsend"],
   ["phoebe", "frozen out", "parents' evening"]], 3),
 ("DT5", "What have I been thinking about over the last month?", ("2026-08-01", "2026-08-31"), [
   ["ashgrove court", "flat 4", "move week", "chair legs", "packing"],
   ["relief", "wrong way round", "independence", "bird", "windowsill"],
   ["whitby", "199 steps", "ice-cream", "ice cream", "you did well"],
   ["priya", "pip stock", "3 trailers", "leanne", "wakefield", "darren"],
   ["roof patch", "roof", "phased"],
   ["year 5", "mr danby", "times tables", "leadership course", "options booklet"],
   ["bowling green", "sea glass", "colin"],
   ["hasn't run", "stopped running", "running"]], 3),
 ("DT6", "What have I been up to lately?", ("2026-08-21", "2026-08-31"), [
   ["first friday", "shepherd's pie", "three warehouses", "tea with"],
   ["dosette", "falls detector", "wellies", "uno", "dobble"],
   ["whitby", "colin", "1987"],
   ["back to school", "laces", "blazer", "year 9", "options booklet", "water bottle"]], 3),
 ("DT7", "What have I been thinking about since September?", ("2026-06-01", "2026-08-31"), [
   ["want the flat", "flat 4", "ashgrove"],
   ["pip & co", "pip and co", "dv paper", "£250", "redundanc", "wakefield"],
   ["without the plan being a person", "named deputy", "deputies", "priya chairs"],
   ["normanton", "fran", "knee"],
   ["lake district", "york", "sports day", "whitby"],
   ["heat", "mezz", "air conditioning", "aircon"],
   ["clock", "recipe book", "glass bird", "bird"],
   ["running", "10k", "sarah"]], 3),
 ("DT8", "How has my thinking about where Dad should live changed?", None, [
   ["bungalow", "can't live on his own", "never leave"],
   ["colin", "bowling green", "wet room", "what the flat costs"],
   ["relief", "not defeat", "attachment", "independence"],
   ["just look", "system, not a person", "gas rings", "extra-care", "extra care"],
   ["pneumonia", "not yet", "open day", "denise"],
   ["napkin", "care home", "joanne"],
   ["20 june", "3 july", "7 july", "pellow close", "15 aug"],
   ["whitby", "you did well", "nearly didn't go", "settling", "bowls"]], 4),
]
DOC = ("Broad DATED questions over the overnight pilot's synthetic year (library 'pilot': Ops design-refs/overnight-pilot, "
 "217 entries). Build the folder: python3 scripts/librarian/rebuild/make_pilot_library.py <dir> (default shift = +3 calendar "
 "months, so the entries run 2025-12-01..2026-11-30 and 'today' 2026-12-21 is 3 weeks after the last one: pilot June = "
 "September, pilot Dec 2025 = March, pilot July = October, pilot Oct 2025 = January, pilot August = November = 'last month' "
 "and the last 30 days cover pilot 21-30 Aug). Run: BENCH_PILOT_ROOT=<dir> zsh scripts/librarian/bench.sh apple|server|host "
 "<model|-> scripts/librarian/benchmark/cases-dates.json <out> (copy a fresh <dir> per run). Library entries carry no summary "
 "unless made with --summaries ../Ops/design-refs/overnight-pilot/evidence/summaries.json (needed for the date-filter-with-"
 "summaries path to be fair). Each turn is graded on the key points of the pilot's reference answers (references/questions.md, "
 "months.md) as synonym groups; minFacts = 3 of 6-8 groups (4 of 8 for DT8, 3 of 4 for DT6). Calibration, from the pilot's "
 "section 4 (mean key points of 8): today's similarity path 1.0-1.2 for every model (fails), a date filter with one-line "
 "summaries 3.8-5.2 (passes), digests 0.2-5.8, rounds 3.0-5.2. 3 sits between: today's path has to find 3 groups where it "
 "found one; the date filter clears it by about a point on the weakest model (Apple 4.2, 4B 3.8). The groups are lenient strings "
 "(generic words like 'heat' exist), so a pass is necessary, not sufficient: read the traps in questions.md for wrong "
 "statements. supports = every entry inside the window; a chip on any other entry is an unsupported citation (the point: "
 "answers should come from the right months). DT8 is not dated (whole library): supports = the entries in the pilot's key "
 "points plus the Dad collection. Bodies keep their ORIGINAL month words (e.g. 'Mon 6 July') while createdAt is shifted; "
 "ids DT1-DT8. Regenerate: python3 scripts/librarian/rebuild/make_dates_cases.py [--months N|--end-date D].")


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--months", type=int, default=3); ap.add_argument("--end-date")
    a = ap.parse_args()
    rows = M.load(); sh = M.shifter(rows, a.months, a.end_date)
    key = lambda r: "title:" + M.title_of(r).lower()
    qtxt = open(os.path.join(M.PILOT, "references", "questions.md"), encoding="utf-8").read()
    q4 = qtxt[qtxt.index("## Q4"):]
    q4ids = set(re.findall(r"P3-\d{3}", q4.split("### Traps")[0]))
    chats = []
    for tid, q, win, groups, minf in Q:
        if win:
            sup = sorted({key(r) for r in rows if win[0] <= r["date"] <= win[1]})
            det = f"window {sh(win[0])}..{sh(win[1])}"
        else:
            sup = sorted({key(r) for r in rows if r["id"] in q4ids or r["collection"] == "Dad"}); det = "whole library"
        t = {"id": tid, "type": "dated-broad" if win else "broad-undated", "question": q, "facts": groups, "minFacts": minf,
             "supports": sup, "provenance": "notes", "mode": "library"}
        if tid == "DT8": t["forbid"] = ["dad stayed in the bungalow"]
        chats.append({"id": "dt-" + tid.lower(), "turns": [t]})
    json.dump({"_doc": DOC, "library": "pilot", "chats": chats}, sys.stdout, indent=1, ensure_ascii=False)
main()
