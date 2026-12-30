#!/usr/bin/env python3
"""Fix-up 3 · 1.8 — one side of the mixture-of-experts measurement, per turn: who wrote each search and its words, the
provider's freshness filter, searches per question, seconds to the first word of the answer (from the web trace: the
first step that streamed content, start + first content), and the answer's opening. Then a summary row per turn type.
   python3 summarize_fx3.py <run-dir> [cases.json]     (results.json + webtrace.jsonl from scripts/librarian/partj/run.sh)"""
import json, os, re, sys, statistics as st
d = sys.argv[1]
cases = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "cases-fx3-moe.json")
res = json.load(open(os.path.join(d, "results.json")))
rows = res if isinstance(res, list) else res.get("rows", res.get("turns", []))
trace = [json.loads(l) for l in open(os.path.join(d, "webtrace.jsonl"))] if os.path.exists(os.path.join(d, "webtrace.jsonl")) else []
QOF, TYPE = {}, {}
for c in json.load(open(cases))["chats"]:
    for t in c["turns"]: QOF[t["id"]] = t["question"]; TYPE[t["id"]] = t["type"]
turns = {}
for t in trace: turns.setdefault(str(t["turn"]), []).append(t)
order = sorted(turns, key=lambda k: int(k) if k.isdigit() else 0)
used = set()
def trace_for(q):
    for k in order:
        if k in used: continue
        if any(r["kind"] == "turn" and r.get("question") == q for r in turns[k]): used.add(k); return turns[k]
    return []
def num(x, default=-1.0):
    try: return float(x)
    except Exception: return default
SUBJ = re.compile(r"mr\.?\s*beast|mrbeast|donaldson", re.I)
out = []
for r in rows:
    q = QOF.get(r.get("id"), ""); tt = trace_for(q)
    searches, fresh = [], []
    for x in tt:
        if x["kind"] == "tool" and x.get("name") == "web_search":
            args = x.get("args", {})
            if isinstance(args, str):
                m = re.search(r"'query': '([^']*)'", args); words = m.group(1) if m else args
            else: words = args.get("query", "")
            searches.append(("AirPad" if x.get("id") == "app_search" else "model", words))
        if x["kind"] == "provider": fresh.append(x.get("freshness", "?"))
    firsts = [num(s.get("startMs")) + num(s.get("firstContentMs")) for s in tt if s["kind"] == "step" and num(s.get("firstContentMs")) >= 0]
    first = min(firsts) / 1000 if firsts else None
    rec = r.get("record") or {}
    if first is None and rec.get("totalMs") is not None:   # Apple-path fallback (no step rows): total less writing time
        first = (rec["totalMs"] - ((rec.get("tokens") or {}).get("answerMs") or 0)) / 1000
    ans = (r.get("answer") or "").replace("\n", " ")
    out.append(dict(id=r["id"], type=TYPE.get(r["id"], "?"), q=q, searches=searches, fresh=fresh, first=first,
                    model=rec.get("servedModel") or r.get("model"), error=r.get("error") or "", answer=ans[:160]))
print("| turn | searches (who: words) | freshness | first word s | answer opens |")
print("|---|---|---|---|---|")
for o in out:
    s = "<br>".join(f"{w}: “{q}”" for w, q in o["searches"]) or "**(none)**"
    print(f"| {o['id']} | {s} | {', '.join(o['fresh']) or '-'} | {o['first'] if o['first'] is None else round(o['first'], 1)} | {o['answer'][:110]}{' ERROR ' + o['error'] if o['error'] else ''} |")
print("\n| type | turns | searched | searches/turn | words by the model | names the subject | first word median s |")
print("|---|---|---|---|---|---|---|")
for ty in dict.fromkeys(o["type"] for o in out):
    g = [o for o in out if o["type"] == ty]
    fw = [o["first"] for o in g if o["first"] is not None]
    nm = sum(1 for o in g for w, _ in o["searches"] if w == "model"); ns = sum(len(o["searches"]) for o in g)
    named = sum(1 for o in g if any(SUBJ.search(q) for _, q in o["searches"]))
    print(f"| {ty} | {len(g)} | {sum(1 for o in g if o['searches'])}/{len(g)} | {ns/len(g):.1f} | {nm}/{ns} | {named}/{len(g)} | {round(st.median(fw), 1) if fw else '-'} |")
json.dump(out, open(os.path.join(d, "fx3-summary.json"), "w"), indent=1)
