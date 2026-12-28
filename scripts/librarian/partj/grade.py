#!/usr/bin/env python3
"""Part J grader: per turn — who wrote the search words, the words, whether they name the chat's subject, searches per
question, a needed tool call never made, thinking written into the answer, seconds to the first word, answer on topic.
   python3 grade.py <run-dir>   (results.json + webtrace.jsonl + stub.jsonl)"""
import json, re, sys, os
d = sys.argv[1]
res = json.load(open(os.path.join(d, "results.json")))
rows = res if isinstance(res, list) else res.get("rows", res.get("turns", []))
trace = [json.loads(l) for l in open(os.path.join(d, "webtrace.jsonl"))] if os.path.exists(os.path.join(d, "webtrace.jsonl")) else []
SUBJ = re.compile(r"mr\.?\s*beast|mrbeast|donaldson", re.I)
# group trace rows by turn number, in order; bench turns map onto trace turns by question text order
turns = {}
for t in trace: turns.setdefault(t["turn"], []).append(t)
tlist = [turns[k] for k in sorted(turns, key=lambda k: int(k) if str(k).isdigit() else 0)]
def trace_for(q, used):
    for i, tt in enumerate(tlist):
        if i in used: continue
        if any(r["kind"] == "turn" and r.get("question") == q for r in tt): used.add(i); return tt
    return []
# results.json rows carry the turn id, not the question: read the questions from the cases file (s66 fix)
QOF = {}
try:
    cj = json.load(open(res.get("cases"))) if isinstance(res, dict) and res.get("cases") else {}
    for c in cj.get("chats", []):
        for t in c.get("turns", []): QOF[t["id"]] = t.get("question", "")
except Exception: pass
used = set(); out = []
THINK = re.compile(r"<think>|</think>|^\s*(okay|ok|alright|hmm|wait)[,.]?\s+(so|let me|the user|i need)|\bthe user (is asking|asked|wants)\b|\blet me (search|check|look)\b", re.I | re.M)
for r in rows:
    q = r.get("question") or QOF.get(r.get("id"), ""); tt = trace_for(q, used)
    searches = []
    for x in tt:
        if x["kind"] == "query": searches.append(("app:" + x.get("how", "?"), x.get("query", "")))
        if x["kind"] == "tool" and x.get("name") == "web_search":
            who = "app" if x.get("id") == "app_search" else "model (tool)"
            if who == "model (tool)": searches.append((who, x.get("args", {}).get("query", "")))
    ans = r.get("answer", "")
    rec = r.get("rec") or r.get("record") or {}
    first = (rec.get("firstAnswerMs") or rec.get("timings", {}).get("firstAnswerMs")) if isinstance(rec, dict) else None
    if first is None and isinstance(rec, dict) and rec.get("totalMs") is not None:
        # s66: the turn record has no first-word stamp; first word ≈ the turn's total less the answer's own writing time
        first = rec["totalMs"] - ((rec.get("tokens") or {}).get("answerMs") or 0)
    out.append({"id": r.get("id"), "q": q, "searches": searches, "named": [bool(SUBJ.search(w)) for _, w in searches],
                "nSearch": len(searches), "think": bool(THINK.search(ans)), "eagleAnswer": bool(re.search(r"eagle", ans, re.I)) and bool(SUBJ.search(ans)),
                "first": first, "error": r.get("error", ""), "answer": ans[:200]})
print("| turn | searches (who: words) | names subject | n | thinking in answer | answer about MrBeast + eagle | first word ms (≈ total − writing) |")
print("|---|---|---|---|---|---|---|")
for o in out:
    s = "<br>".join(f"{w}: “{q}”" for w, q in o["searches"]) or "(none)"
    print(f"| {o['id']} | {s} | {o['named']} | {o['nSearch']} | {o['think']} | {o['eagleAnswer']} | {o['first']} |")
fu = [o for o in out if o["id"] and o["id"].endswith("b")]
if fu:
    first_named = sum(1 for o in fu if o["named"] and o["named"][0]); any_named = sum(1 for o in fu if any(o["named"]))
    print(f"\nfollow-ups: first search names subject {first_named}/{len(fu)} · any search names it {any_named}/{len(fu)} · "
          f"answer on the story {sum(o['eagleAnswer'] for o in fu)}/{len(fu)} · >1 search {sum(o['nSearch']>1 for o in fu)}/{len(fu)} · "
          f"no search {sum(o['nSearch']==0 for o in fu)}/{len(fu)} · thinking in answer {sum(o['think'] for o in fu)}/{len(fu)}")
json.dump(out, open(os.path.join(d, "graded.json"), "w"), indent=1)
