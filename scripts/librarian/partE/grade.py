#!/usr/bin/env python3
"""Part E (s68) — grade Claude's search_library on the Sample Library, before (passages only) and after (passages + cards).

usage: python3 -I scripts/librarian/partE/grade.py <ClaudeSearchBarBench.jsonl> [--sweep] [--bar CARD OFFSET CAP]

The .jsonl comes from the app (`-ClaudeSearchBarBench scripts/librarian/partE/cases.json -SampleSeedDemo -EmbedCPUOnly`,
Documents/selftest/ClaudeSearchBarBench.jsonl in the app's data container): per search, the raw passage scores (best per
entry), every card score, the ten before and after, and the ten the real search_library listed.

Grading, per search (the ten listed):
  hit        every entry the case expects is in the ten;
  unrelated  entries in the ten that are plainly unrelated: not expected, not in the case's `also`, sharing no tag with
             the case's `topic` and no collection with its `coll` (the Sample Library's own tags and collections).
`--sweep` replays the merge offline for a grid of bars (card floor, card offset, cap on entries found by the card alone)
from the raw scores, with the same rule as `ClaudeLibraryRunner.merged`.
"""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
SAMPLE = os.path.join(REPO, "AirPad", "Resources", "SampleLibrary", "nodes")
PASSAGE_BAR = 0.60 * 0.9


def load_sample():
    meta = {}
    for d in os.listdir(SAMPLE):
        n = json.load(open(os.path.join(SAMPLE, d, "node.json"), encoding="utf-8"))
        meta[n["id"]] = {"title": n["title"], "tags": set(n.get("tags") or []), "coll": set(n.get("collection_ids") or [])}
    return meta


def merged(passages, cards, card_bar, offset, cap):
    best = {}
    for p in passages:
        if p["s"] >= PASSAGE_BAR and best.get(p["id"], (-1, False))[0] < p["s"]:
            best[p["id"]] = (p["s"], False)
    for c in cards:
        if c["s"] < card_bar:
            continue
        s = c["s"] + offset
        if c["id"] in best:
            if s > best[c["id"]][0]:
                best[c["id"]] = (s, best[c["id"]][1])
        else:
            best[c["id"]] = (s, True)
    out, card_only = [], 0
    for i, (s, card) in sorted(best.items(), key=lambda kv: (-kv[1][0], kv[0])):
        if card:
            if card_only >= cap:
                continue
            card_only += 1
        out.append(i)
    return out[:10]


def grade(case, ten, meta):
    exp = [e for e in case["expect"]]
    found = [e for e in exp if any(t.startswith(e) for t in ten)]
    also = case.get("also", [])
    topic, coll = set(case.get("topic", [])), set(case.get("coll", []))

    def related(i):
        if any(i.startswith(e) for e in exp + also):
            return True
        m = meta.get(i, {"tags": set(), "coll": set()})
        return bool(m["tags"] & topic) or bool(m["coll"] & coll)

    unrel = [i for i in ten if not related(i)]
    return len(found) == len(exp), len(found), len(exp), unrel


def summarise(rows, cases, meta, pick):
    hits = rec = n_exp = unrel = listed = 0
    for r in rows:
        c = cases[r["id"]]
        h, f, e, u = grade(c, pick(r), meta)
        hits += h; rec += f; n_exp += e; unrel += len(u); listed += len(pick(r))
    return hits, rec, n_exp, unrel, listed


def main():
    args = sys.argv[1:]
    path = args[0]
    lines = [json.loads(l) for l in open(path, encoding="utf-8") if l.strip()]
    rows = [l for l in lines if "q" in l]
    cases = {c["id"]: c for c in json.load(open(os.path.join(HERE, "cases.json"), encoding="utf-8"))}
    meta = load_sample()
    title = lambda i: meta.get(i, {}).get("title", i[:8])

    if "--sweep" in args:
        base = summarise(rows, cases, meta, lambda r: merged(r["passages"], [], 2, 0, 0))
        print(f"before (passages only): hits {base[0]}/{len(rows)} · expected found {base[1]}/{base[2]} · unrelated {base[3]} · listed {base[4]}")
        res = []
        for bar in [x / 100 for x in range(50, 76)]:
            for off in [-0.05, -0.03, -0.02, 0, 0.02]:
                for cap in [1, 2, 3, 4, 5, 10]:
                    s = summarise(rows, cases, meta, lambda r: merged(r["passages"], r["cards"], bar, off, cap))
                    res.append((bar, off, cap) + s)
        res.sort(key=lambda x: (-x[3], x[6], -x[4]))
        print("card  offset cap | hits  found  unrelated listed")
        for x in res[:40]:
            print(f"{x[0]:.2f}  {x[1]:+.2f}  {x[2]:>3} | {x[3]:>4}  {x[4]:>2}/{x[5]}  {x[6]:>4}  {x[7]:>5}")
        return

    pick_after = (lambda r: r["after"])
    if "--bar" in args:
        i = args.index("--bar")
        bar_card, bar_off, bar_cap = float(args[i + 1]), float(args[i + 2]), int(args[i + 3])
        pick_after = (lambda r: merged(r["passages"], r["cards"], bar_card, bar_off, bar_cap))
    tb = ta = 0
    print("| # | search | right entry in the ten: before → after | unrelated in the ten: before → after | listed before → after |")
    print("|---|---|---|---|---|")
    totals = [0, 0, 0, 0, 0, 0, 0]
    for r in rows:
        c = cases[r["id"]]
        hb, fb, e, ub = grade(c, r["before"], meta)
        ha, fa, _, ua = grade(c, pick_after(r), meta)
        totals = [totals[0] + hb, totals[1] + ha, totals[2] + len(ub), totals[3] + len(ua), totals[4] + len(r["before"]), totals[5] + len(pick_after(r)), totals[6] + 1]
        print(f"| {r['id']} | {r['q']} | {'yes' if hb else 'no'} ({fb}/{e}) → {'yes' if ha else 'no'} ({fa}/{e}) | {len(ub)} → {len(ua)}"
              + (f" ({'; '.join(title(i) for i in ua)})" if ua else "") + f" | {len(r['before'])} → {len(pick_after(r))} |")
    print(f"| total | {totals[6]} searches | {totals[0]} → {totals[1]} | {totals[2]} → {totals[3]} | {totals[4]} → {totals[5]} |")
    # The real search_library's ten must equal the merge's (titles; the app ran the real function).
    mism = [r["id"] for r in rows if r.get("realTitles") is not None and r["realTitles"] != [title(i) for i in r["after"]]]
    print(f"\nreal search_library ten == merged ten: {'all ' + str(len(rows)) if not mism else 'MISMATCH ' + ', '.join(mism)}")


if __name__ == "__main__":
    main()
