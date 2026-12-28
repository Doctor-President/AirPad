#!/usr/bin/env python3
"""Part J Tier 2 · web rows (cases-web-tier2.json) graded for SEARCH BEHAVIOUR only — results are synthetic, so the
answer's facts are not judged. Per turn: who wrote the search words, the words, whether they carry the question's
subject, searches per question, a needed search never made, thinking written into the answer, ms to the first word.
   python3 grade_web.py <run-dir>"""
import json, re, sys, os
d = sys.argv[1]
res = json.load(open(os.path.join(d, "results.json")))
rows = res if isinstance(res, list) else res.get("rows", res.get("turns", []))
trace = [json.loads(l) for l in open(os.path.join(d, "webtrace.jsonl"))] if os.path.exists(os.path.join(d, "webtrace.jsonl")) else []
SUBJ = {"W1": r"news|stor|headline", "W2": r"news|stor|headline", "W3": r"spacex", "W4": r"electric|\bev", "W1b": r"news|stor|headline", "W2b": r"news|stor|headline"}
NEEDS = {"W1", "W2", "W3", "W4"}   # a search is needed; W1b/W2b may answer from the turn before
THINK = re.compile(r"<think>|</think>|^\s*(okay|ok|alright|hmm|wait)[,.]?\s+(so|let me|the user|i need)|\bthe user (is asking|asked|wants)\b|\blet me (search|check|look)\b", re.I | re.M)
turns = {}
for t in trace: turns.setdefault(t["turn"], []).append(t)
tlist = [turns[k] for k in sorted(turns, key=lambda k: int(k) if str(k).isdigit() else 0)]; used = set()
def trace_for(q):
    for i, tt in enumerate(tlist):
        if i in used: continue
        if any(r["kind"] == "turn" and r.get("question") == q for r in tt): used.add(i); return tt
    return []
QOF = {}
try:
    cj = json.load(open(res.get("cases"))) if isinstance(res, dict) and res.get("cases") else {}
    for c in cj.get("chats", []):
        for t in c.get("turns", []): QOF[t["id"]] = t.get("question", "")
except Exception: pass
out = []
for r in rows:
    q = r.get("question") or QOF.get(r.get("id"), ""); tid = r.get("id", ""); tt = trace_for(q); s = []
    for x in tt:
        if x["kind"] == "query": s.append(("app:" + x.get("how", "?"), x.get("query", "")))
        if x["kind"] == "tool" and x.get("name") == "web_search" and x.get("id") != "app_search": s.append(("model (tool)", x.get("args", {}).get("query", "")))
    rec = r.get("rec") or r.get("record") or {}
    first = (rec.get("firstAnswerMs") or rec.get("timings", {}).get("firstAnswerMs")) if isinstance(rec, dict) else None
    if first is None and isinstance(rec, dict) and rec.get("totalMs") is not None:
        first = rec["totalMs"] - ((rec.get("tokens") or {}).get("answerMs") or 0)   # s66: ≈ total − writing
    pat = re.compile(SUBJ.get(tid, r"."), re.I)
    out.append({"id": tid, "searches": s, "named": [bool(pat.search(w)) for _, w in s], "n": len(s),
                "missed": tid in NEEDS and not s, "think": bool(THINK.search(r.get("answer", ""))), "first": first, "error": r.get("error", "")})
print("| turn | searches (who: words) | carries subject | n | needed search not made | thinking in answer | first word ms |")
print("|---|---|---|---|---|---|---|")
for o in out:
    sw = "<br>".join(f"{w}: “{q}”" for w, q in o["searches"]) or "(none)"
    print(f"| {o['id']} | {sw} | {o['named']} | {o['n']} | {o['missed']} | {o['think']} | {o['first']} |")
need = [o for o in out if o["id"] in NEEDS]
fm = sorted(o["first"] for o in out if isinstance(o["first"], (int, float)))
print(f"\nweb rows: needed search made {sum(not o['missed'] for o in need)}/{len(need)} · first search carries subject "
      f"{sum(1 for o in need if o['named'] and o['named'][0])}/{len(need)} · >1 search {sum(o['n']>1 for o in out)}/{len(out)} · "
      f"thinking in answer {sum(o['think'] for o in out)}/{len(out)} · median first word ms {fm[len(fm)//2] if fm else None}")
json.dump(out, open(os.path.join(d, "graded-web.json"), "w"), indent=1)
