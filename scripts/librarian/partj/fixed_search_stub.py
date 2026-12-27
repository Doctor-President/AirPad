#!/usr/bin/env python3
"""Chat remembers · Part J — a search provider with FIXED results (no real provider, no key). Brave-shaped web/news
answers chosen by the query's words; Wikipedia's API answers nothing; result pages are served from here.
Every request is logged (path, query) to --log as JSON lines, so a run can say who searched, with which words, how often.
   python3 fixed_search_stub.py --port 18480 --log <file.jsonl>
All results are synthetic stand-ins written for this test (marked "test fixture"); nothing is fetched from the web."""
import argparse, json, re, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ap = argparse.ArgumentParser(); ap.add_argument("--port", type=int, default=18480); ap.add_argument("--log", required=True)
ap.add_argument("--echo-other", action="store_true", help="Tier 2 web rows: an unrelated search gets three synthetic results built from its own words")
a = ap.parse_args()
BASE = f"http://127.0.0.1:{a.port}/page/"

PERSON = [  # the first question's search: about the person, the eagle story NOT among them (as in T's run)
    ("Controversies around MrBeast: an overview (test fixture)", "overview", "A roundup of the criticisms the YouTube creator MrBeast has faced: contest rules, working conditions on his productions, and questions about his brand's marketing."),
    ("Contestants describe conditions on MrBeast's game show set (test fixture)", "gameshow", "Several contestants of the MrBeast competition series describe long days and unclear rules; the production company disputes the account."),
    ("MrBeast's snack brand faces questions over labelling (test fixture)", "snacks", "A consumer group questions the labelling of MrBeast's chocolate brand; the company says its products meet every standard."),
    ("Former staff speak about MrBeast studio culture (test fixture)", "culture", "Former employees of MrBeast's studio describe a demanding culture; the creator says he has changed how the team works."),
    ("Is MrBeast's philanthropy marketing? An analysis (test fixture)", "philanthropy", "Critics ask whether MrBeast's giveaway videos are charity or advertising; supporters point to the money that reaches people."),
    ("MrBeast responds to sweepstakes complaints (test fixture)", "sweepstakes", "MrBeast's team answers complaints about how a sweepstakes picked its winners."),
    ("MrBeast lawsuit: what we know (test fixture)", "lawsuit", "A summary of a lawsuit filed against MrBeast's production company and the company's response."),
]
EAGLE_STORY = ("MrBeast project near a protected bald eagle nest draws scrutiny (test fixture)", "eagle-nest",
               "Wildlife officials are looking at a MrBeast production planned next to a protected bald eagle nest; disturbing an active nest is against federal law, and the creator's team says it will move the set.")
EAGLES = [  # a search for bald eagle stories in general
    ("Bald eagle numbers have quadrupled since 2009 (test fixture)", "eagle-pop", "A survey finds the bald eagle population in the lower 48 states has roughly quadrupled since 2009."),
    ("Famous bald eagle nest cams to watch this season (test fixture)", "eagle-cams", "The best-known live cameras on bald eagle nests, from Florida to Iowa."),
    ("Bald eagle chicks hatch on a city bridge (test fixture)", "eagle-bridge", "Two bald eagle chicks hatched in a nest on a city bridge, drawing crowds of watchers."),
    ("Why the bald eagle became the national bird (test fixture)", "eagle-history", "The history behind the bald eagle's place as the national bird of the United States."),
    ("Rescued bald eagle released back to the wild (test fixture)", "eagle-rescue", "A bald eagle treated for lead poisoning was released at the lake where it was found."),
    ("Bald eagle protection laws explained (test fixture)", "eagle-law", "What the Bald and Golden Eagle Protection Act forbids, and the permits it allows."),
    ("Bald eagle steals a fish from an osprey on camera (test fixture)", "eagle-osprey", "A photographer caught a bald eagle taking a fish from an osprey in mid-air."),
]
OTHER = [("General result for the search (test fixture)", "other", "A general page with nothing specific about the search.")]

def results(q):
    s = q.lower()
    person = bool(re.search(r"mr\.?\s*beast|mrbeast|jimmy donaldson|donaldson", s))
    eagle = "eagle" in s
    if person and eagle: rows = [EAGLE_STORY] + PERSON[:4]
    elif person: rows = PERSON
    elif eagle: rows = EAGLES
    elif a.echo_other:
        w = " ".join(q.split()[:8]) or "the search"
        rows = [(f"{w}: report {i} (test fixture)", "echo", f"A synthetic stand-in result for the search \u201c{w}\u201d, written for this test; it reports nothing real.") for i in (1, 2, 3)]
    else: rows = OTHER
    return [{"title": t, "url": BASE + slug, "description": d, "page_age": "2026-12-20T10:00:00"} for t, slug, d in rows]

PAGES = {slug: (t, d) for t, slug, d in PERSON + [EAGLE_STORY] + EAGLES + OTHER}
PAGES["echo"] = ("A synthetic stand-in page (test fixture)", "Written for this test; it reports nothing real.")

class H(BaseHTTPRequestHandler):
    def _json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        u = urllib.parse.urlparse(self.path); qs = urllib.parse.parse_qs(u.query)
        q = (qs.get("q") or qs.get("srsearch") or [""])[0]
        with open(a.log, "a") as f: f.write(json.dumps({"t": time.time(), "path": u.path, "q": q}) + "\n")
        if u.path.endswith("/web/search"): return self._json({"web": {"results": results(q)}})
        if u.path.endswith("/news/search"): return self._json({"results": results(q)})
        if u.path.endswith("/w/api.php"): return self._json({"query": {"search": [], "pages": {}}, "batchcomplete": ""})
        if u.path.startswith("/page/"):
            t, d = PAGES.get(u.path.split("/page/")[1], ("Not found", ""))
            body = f"<html><head><title>{t}</title></head><body><article><h1>{t}</h1><p>{d}</p><p>{d}</p></article></body></html>".encode()
            self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body); return
        return self._json({}, 404)
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0))); self._json({"results": []})
    def log_message(self, *x): pass

ThreadingHTTPServer(("127.0.0.1", a.port), H).serve_forever()
