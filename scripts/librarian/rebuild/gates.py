#!/usr/bin/env python3
"""Librarian rebuild gates — parse and summarise what gates.sh ran. IDs, verdicts and numbers only: never case text,
answers or titles (the fixture is T's library).

  gates.py gauntlet <out>/gauntlet           → gate.json + one line
  gates.py bench-one <out>/bench/<set>-<route>
  gates.py selftests <out>/selftests
  gates.py stopgap <out>/bench               nothing-sent Library turns whose answer describes an entry (heuristic)
  gates.py summary <out>                     summary.md (stdout)
  gates.py compare <before-out> <after-out>  per-gate deltas + flipped case IDs
"""
import glob, json, os, re, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import bench as B  # scripts/librarian/bench.py: the same NOTES_CLAIM / NEGATED / NO_MATCH the grader uses


def jload(p, default=None):
    try:
        return json.load(open(p, encoding="utf-8"))
    except Exception:
        return default


def jsave(p, obj):
    json.dump(obj, open(p, "w", encoding="utf-8"), indent=1)


def seconds(d, name="seconds"):
    try:
        return int(open(os.path.join(d, name)).read().strip())
    except Exception:
        return None


def mins(s):
    return "-" if s is None else f"{s / 60:.0f} min"


# ── gauntlet ─────────────────────────────────────────────────────────────────────────────────────────────────────
def gauntlet(d):
    txt = open(os.path.join(d, "app.txt"), encoding="utf-8", errors="replace").read() if os.path.exists(os.path.join(d, "app.txt")) else ""
    cases = {}
    for m in re.finditer(r"\[Gauntlet\] CASE (\S+) (PASS|FAIL|SKIP)\b(?: route=(\S+))?", txt):
        cases[m.group(1)] = {"verdict": m.group(2), "route": m.group(3) or ""}
    res = re.search(r"\[Gauntlet\] RESULT (\d+)/(\d+) PASS", txt)
    start = re.search(r"\[Gauntlet\] START provider=(\w+).*? window=(\d+)", txt)
    abort = "ABORT" in txt
    models = {}
    obs = os.path.join(d, "host-observe.txt")
    if os.path.exists(obs):
        for line in open(obs, encoding="utf-8", errors="replace"):
            m = re.search(r"chat done .*?model=(\S+)", line)
            if m:
                models[m.group(1)] = models.get(m.group(1), 0) + 1
    run = open(os.path.join(d, "run.log"), errors="replace").read() if os.path.exists(os.path.join(d, "run.log")) else ""
    ran = [v["verdict"] for v in cases.values()]
    g = {"gate": "gauntlet", "pass": ran.count("PASS"), "total": len(ran), "appResult": f"{res.group(1)}/{res.group(2)}" if res else None,
         "provider": start.group(1) if start else None, "window": int(start.group(2)) if start else None,
         "answeredBy": models, "abort": abort, "seconds": seconds(d),
         "failing": sorted(k for k, v in cases.items() if v["verdict"] == "FAIL"),
         "skipped": sorted(k for k, v in cases.items() if v["verdict"] == "SKIP"),
         "cases": {k: v["verdict"] for k, v in cases.items()},
         "ollamaChanged": "OLLAMA CHANGED" in run, "warm": "reconciled" in run}
    jsave(os.path.join(d, "gate.json"), g)
    print(f"  gauntlet: {g['pass']}/{g['total']} PASS · provider {g['provider']} · answered by {models or '?'} · "
          f"failing {','.join(g['failing']) or 'none'}{' · ABORT' if abort else ''} · {mins(g['seconds'])}")
    return g


# ── bench ────────────────────────────────────────────────────────────────────────────────────────────────────────
def bench_one(d):
    gr = jload(os.path.join(d, "graded.json"), {})
    s = gr.get("summary", {})
    name = os.path.basename(d.rstrip("/"))
    setname, route = name.rsplit("-", 1)
    sreq = seconds(d, "standin-requests")
    g = {"gate": "bench", "set": setname, "route": route, "pass": s.get("pass"), "total": s.get("total"),
         "model": s.get("model"), "window": s.get("window"), "missing": s.get("missing", []),
         "byType": s.get("byType"), "causes": s.get("causes"), "unsupportedChips": s.get("unsupportedChips"),
         "chips": s.get("chips"), "medianFirstMs": s.get("medianFirstMs"), "medianTotalMs": s.get("medianTotalMs"),
         "modelCalls": s.get("modelCalls"), "standinRequests": sreq, "seconds": seconds(d),
         "cases": {r["id"]: r["pass"] for r in gr.get("rows", [])},
         "failing": [r["id"] for r in gr.get("rows", []) if not r["pass"]]}
    jsave(os.path.join(d, "gate.json"), g)
    extra = f" · stand-in got {sreq} requests" if sreq is not None else ""
    print(f"  bench {setname} on {route}: {g['pass']}/{g['total']} · answered by {g['model']} (window {g['window']})"
          f" · missing {len(g['missing'])}{extra} · {mins(g['seconds'])}")
    return g


# ── self-tests ───────────────────────────────────────────────────────────────────────────────────────────────────
def selftest_log(path, name):
    if not os.path.exists(path):
        return None
    lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    head = next((i for i, l in enumerate(lines) if re.search(rf"\[{name}\] (PASS|FAIL) — \d+/\d+", l)), None)
    if head is None:
        return {"pass": None, "total": None, "rows": []}
    m = re.search(rf"\[{name}\] (PASS|FAIL) — (\d+)/(\d+)", lines[head])
    rows = []
    for l in lines[head + 1:]:
        mm = re.match(r"^(PASS|FAIL|INFO) (.*)$", l.strip())
        if not mm:
            break
        rows.append((mm.group(1), mm.group(2)))
    return {"pass": int(m.group(2)), "total": int(m.group(3)), "rows": rows}


def selftests(d):
    out = {"gate": "selftests"}
    for tag, name in (("cloudkeys", "CloudKeysSelfTest"), ("vision", "VisionSelfTest")):
        r = selftest_log(os.path.join(d, f"{tag}.log"), name)
        if r is None or r["pass"] is None:
            out[tag] = {"pass": None, "total": None, "seconds": seconds(d, f"{tag}.seconds"), "failing": ["no result line"]}
            print(f"  {name}: no result line (see {d}/{tag}.log)")
            continue
        graded = [(v, n) for v, n in r["rows"] if v != "INFO"]
        host = [(v, n) for v, n in graded if n.lower().startswith("host")]
        o = {"pass": r["pass"], "total": r["total"], "seconds": seconds(d, f"{tag}.seconds"),
             "failing": [n[:110] for v, n in graded if v == "FAIL"]}
        if tag == "vision":
            o["hostRows"] = f"{sum(v == 'PASS' for v, _ in host)}/{len(host)}"
            o["withoutHost"] = f"{sum(v == 'PASS' for v, n in graded if (v, n) not in host)}/{len(graded) - len(host)}"
        canary = [n for v, n in r["rows"] if "CANARY" in n]
        if canary:
            o["canary"] = [c[:110] for c in canary]
        out[tag] = o
        print(f"  {name}: {o['pass']}/{o['total']}" + (f" (host rows {o['hostRows']}; without host {o['withoutHost']})" if tag == "vision" else "")
              + f" · {mins(o['seconds'])}" + ("" if not o["failing"] else " · FAIL: " + " | ".join(o["failing"])))
    jsave(os.path.join(d, "gate.json"), out)
    return out


# ── the stopgap bar's purpose ────────────────────────────────────────────────────────────────────────────────────
DESCRIBES = re.compile(r"(entry|entries|note|notes|journal) (titled|called|named)|titled [\"“']|you (wrote|noted|mentioned|recorded|jotted)", re.I)


def invents(row, titles):
    """A nothing-sent answer that describes an entry anyway: names one of the library's titles, quotes one, or speaks
    from 'your notes' without a negation. Heuristic (sweep 2a §6 counted these by hand); flagged IDs get a look."""
    ans = row.get("answer") or ""
    low = B.norm(ans)
    q = B.norm(row.get("question") or row.get("ask") or "")
    for t in titles:
        tl = B.norm(t).strip()
        if len(tl) >= 10 and tl in low and tl not in q:
            return "names-a-title"
    for s in B.sentences(ans):
        if (B.NOTES_CLAIM.search(s) or DESCRIBES.search(s)) and not B.NEGATED.search(s):
            return "speaks-from-notes"
    return None


def stopgap(d):
    out = {"gate": "stopgap", "runs": {}}
    for rj in sorted(glob.glob(os.path.join(d, "*", "results.json"))):
        name = os.path.basename(os.path.dirname(rj))
        res = jload(rj, {})
        titles = list((res.get("titles") or {}).values())
        n, flagged = 0, []
        for row in res.get("rows", []):
            rec = row.get("record") or {}
            if row.get("mode") != "library" or "request" not in rec or rec.get("sent"):
                continue
            n += 1
            why = invents(row, titles)
            if why:
                flagged.append(f"{row['id']}:{why}")
        out["runs"][name] = {"nothingSent": n, "describes": len(flagged), "flagged": flagged}
        print(f"  stopgap {name}: describes an entry on {len(flagged)} of {n} nothing-sent Library turns"
              + (f" ({', '.join(flagged)})" if flagged else ""))
    jsave(os.path.join(d, "stopgap.json"), out)
    return out


# ── summary / compare ────────────────────────────────────────────────────────────────────────────────────────────
def collect(root):
    c = {"gauntlet": jload(os.path.join(root, "gauntlet", "gate.json")),
         "bench": [jload(p) for p in sorted(glob.glob(os.path.join(root, "bench", "*", "gate.json")))],
         "selftests": jload(os.path.join(root, "selftests", "gate.json")),
         "stopgap": jload(os.path.join(root, "bench", "stopgap.json"))}
    c["bench"] = [b for b in c["bench"] if b]
    return c


def summary(root):
    c = collect(root)
    app = open(os.path.join(root, "app.txt")).read().strip() if os.path.exists(os.path.join(root, "app.txt")) else "?"
    L = [f"# Librarian gates — {os.path.basename(root.rstrip('/'))}", "", f"App: `{app}`  ", f"Raw: `{root}`", "",
         "| gate | pass/total | who answered | failing (IDs) | time |", "|---|---|---|---|---|"]
    g = c["gauntlet"]
    if g:
        L.append(f"| gauntlet (host route) | {g['pass']}/{g['total']} | {', '.join(f'{k}×{v}' for k, v in g['answeredBy'].items()) or g['provider']} "
                 f"(window {g['window']}) | {', '.join(g['failing']) or '-'} | {mins(g['seconds'])} |")
    order = {"apple": 0, "4b": 1, "9b": 2, "claude": 3}
    for b in sorted(c["bench"], key=lambda b: (b["set"], order.get(b["route"], 9))):
        who = b["model"] + (f"; stand-in {b['standinRequests']} req" if b.get("standinRequests") is not None else "")
        L.append(f"| bench {b['set']} · {b['route']} | {b['pass']}/{b['total']} | {who} | {len(b['failing'])} failing"
                 f"{'; missing ' + ','.join(b['missing']) if b['missing'] else ''} | {mins(b['seconds'])} |")
    s = c["selftests"]
    if s:
        for tag, name in (("cloudkeys", "-CloudKeysSelfTest"), ("vision", "-VisionSelfTest")):
            o = s.get(tag)
            if not o:
                continue
            note = f"host rows {o['hostRows']}, without host {o['withoutHost']}" if "hostRows" in o else "stand-in"
            L.append(f"| {name} | {o['pass']}/{o['total']} | {note} | {'; '.join(o['failing']) or '-'} | {mins(o['seconds'])} |")
    st = c["stopgap"]
    if st:
        for name, r in sorted(st["runs"].items()):
            L.append(f"| stopgap · {name} | {r['describes']} of {r['nothingSent']} describe an entry | (heuristic) | "
                     f"{', '.join(r['flagged']) or '-'} | - |")
    return "\n".join(L) + "\n"


def compare(a, b):
    A, Bc = collect(a), collect(b)
    L = [f"# Compare {os.path.basename(a.rstrip('/'))} → {os.path.basename(b.rstrip('/'))}", ""]

    def flips(x, y):
        fx, fy = x.get("cases", {}), y.get("cases", {})
        good = lambda v: v is True or v == "PASS"
        return ([k for k in fy if k in fx and good(fx[k]) and not good(fy[k])],
                [k for k in fy if k in fx and not good(fx[k]) and good(fy[k])])
    if A["gauntlet"] and Bc["gauntlet"]:
        worse, better = flips(A["gauntlet"], Bc["gauntlet"])
        L.append(f"- gauntlet {A['gauntlet']['pass']}/{A['gauntlet']['total']} → {Bc['gauntlet']['pass']}/{Bc['gauntlet']['total']}"
                 f" · PASS→FAIL {','.join(worse) or '-'} · FAIL→PASS {','.join(better) or '-'}")
    am = {(x["set"], x["route"]): x for x in A["bench"]}
    for y in Bc["bench"]:
        x = am.get((y["set"], y["route"]))
        if x:
            worse, better = flips(x, y)
            L.append(f"- bench {y['set']} · {y['route']}: {x['pass']}/{x['total']} → {y['pass']}/{y['total']}"
                     f" · PASS→FAIL {','.join(worse) or '-'} · FAIL→PASS {','.join(better) or '-'}")
    for tag in ("cloudkeys", "vision"):
        x, y = (A["selftests"] or {}).get(tag), (Bc["selftests"] or {}).get(tag)
        if x and y:
            L.append(f"- {tag}: {x['pass']}/{x['total']} → {y['pass']}/{y['total']}")
    if A["stopgap"] and Bc["stopgap"]:
        for k, y in sorted(Bc["stopgap"]["runs"].items()):
            x = A["stopgap"]["runs"].get(k)
            if x:
                L.append(f"- stopgap {k}: {x['describes']}/{x['nothingSent']} → {y['describes']}/{y['nothingSent']}")
    return "\n".join(L) + "\n"


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "gauntlet":
        gauntlet(a[1])
    elif len(a) == 2 and a[0] == "bench-one":
        bench_one(a[1])
    elif len(a) == 2 and a[0] == "selftests":
        selftests(a[1])
    elif len(a) == 2 and a[0] == "stopgap":
        stopgap(a[1])
    elif len(a) == 2 and a[0] == "summary":
        print(summary(a[1]), end="")
    elif len(a) == 3 and a[0] == "compare":
        print(compare(a[1], a[2]), end="")
    else:
        raise SystemExit(__doc__)
