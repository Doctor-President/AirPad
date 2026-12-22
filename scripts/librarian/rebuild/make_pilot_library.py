#!/usr/bin/env python3
"""Turn the overnight pilot's synthetic year (library.jsonl, 217 entries, 2025-09-01..2026-08-30) into a synthetic
library folder the app opens with `-TwoDeviceRoot <dir> -UITestLibrary`  (format: Ops design-refs/librarian-rules/
evidence/make_synthetic_library.py: nodes/<id>/node.json).

  python3 make_pilot_library.py <out_dir> [--months N | --end-date YYYY-MM-DD] [--summaries FILE] [--jsonl FILE]

DATE SHIFT (the app's "today" is the real date, so the year must end just before it):
  default  --months 3   every date moves forward 3 CALENDAR months (day clamped): 2025-09-01 -> 2025-12-01,
                        2026-08-30 -> 2026-11-30. Named months line up one-to-one with the pilot's months
                        (pilot June = September, pilot August = November = "last month" on 2026-12-21).
  --end-date D          shift by whole DAYS so the last entry lands on D (e.g. 2026-12-20 = +112 days). Then
                        "lately"/"the past three months" match the pilot's Q2/Q3 windows exactly, but named months
                        no longer match pilot months.
cases-dates.json is written for the default (--months 3). Regenerate it with make_dates_cases.py for another shift.
Titles are title_source "user" (else the app's enrichment re-titles entries between launches). An entry with no title
gets its first words as title. Summaries: empty unless --summaries (a {id: line} json, e.g. the pilot's
evidence/summaries.json) is given. Copy the folder fresh for each run. No text of the body is altered, so words such as
"Mon 6 July" inside entries still carry the ORIGINAL month; only createdAt moves.
"""
import argparse, calendar, datetime as dt, json, os, sys

PILOT = os.path.expanduser("~/Developer/Ops/design-refs/overnight-pilot")


def load(path=None):
    path = path or os.path.join(PILOT, "library", "library.jsonl")
    return [json.loads(l) for l in open(path, encoding="utf-8") if l.strip()]


def add_months(d, n):
    m = d.month - 1 + n
    y, m = d.year + m // 12, m % 12 + 1
    return dt.date(y, m, min(d.day, calendar.monthrange(y, m)[1]))


def shifter(rows, months=3, end_date=None):
    if end_date:
        delta = dt.date.fromisoformat(end_date) - dt.date.fromisoformat(max(r["date"] for r in rows))
        return lambda s: dt.date.fromisoformat(s) + delta
    return lambda s: add_months(dt.date.fromisoformat(s), months)


def title_of(r):
    t = (r.get("title") or "").strip()
    return t or " ".join(r["body"].split()[:6])


def make(rows, out, shift, summaries=None):
    for r in rows:
        nid = "pilot-" + r["id"]
        d = os.path.join(out, "nodes", nid)
        os.makedirs(os.path.join(d, "items"), exist_ok=True)
        ts = shift(r["date"]).isoformat() + "T12:00:00Z"
        summ = (summaries or {}).get(r["id"], "")
        items = [{"created_at": ts, "id": nid + "-note", "is_expanded": True, "type": "text", "content": r["body"], "updated_at": ts}]
        n = {"collection_ids": [], "connections": [], "created_at": ts, "description_on_card": bool(summ), "domain_confirmed": False,
             "embedding_version": 0, "entry_schema_version": 4, "id": nid, "is_journal_entry": False, "is_meta": False,
             "is_private": False, "items": items, "needs_ai_processing": False, "needs_review": False,
             "substrate_layout_version": 0, "summary": summ, "title_source": "user",
             "tag_sources": {}, "tags": [], "threads": [], "title": title_of(r), "updated_at": ts}
        if summ: n["summary_source"] = "user"   # an empty string isn't a TagSource: the app refused the whole library
        json.dump(n, open(os.path.join(d, "node.json"), "w", encoding="utf-8"), indent=2, ensure_ascii=False)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--months", type=int, default=3)
    ap.add_argument("--end-date")
    ap.add_argument("--summaries")
    ap.add_argument("--jsonl")
    a = ap.parse_args()
    rows = load(a.jsonl)
    sh = shifter(rows, a.months, a.end_date)
    summ = json.load(open(a.summaries, encoding="utf-8")) if a.summaries else None
    os.makedirs(os.path.join(a.out, "nodes"), exist_ok=True)
    make(rows, a.out, sh, summ)
    print(f"{len(rows)} entries -> {a.out}; dates {sh(rows[0]['date'])} .. {sh(rows[-1]['date'])}"
          f"; summaries {'from ' + a.summaries if summ else 'empty'}")
