#!/usr/bin/env python3
# Librarian fix-up 1 (A1) — an LM Studio stand-in for the walk-away probes. T's own server is LM Studio, so the app
# talks to it over the OpenAI-style /v1/chat/completions (SSE), not Ollama's /api/chat that the rebuild's probes used.
# Synthetic text only. Every chat request is logged to <dir>/requests.jsonl: when it began, its body size, the user
# turn's first characters, whether it streamed, how many words went out and how it ended (done / client gone).
#   lmstudio_standin.py <port> <dir> [words_per_sec=12] [answer_words=700] [seconds_before_first_word=0]
# Fix-up 3 · 1.5 — STANDIN_MODELS="a/one,b/two,c/three" lists several models (the first loaded, the rest not; default:
# the one fake model, loaded, as before). /api/v1/models reports each one's loaded instances; POST /api/v1/models/load
# {"model"} loads one (an instance named as the key) and /api/v1/models/unload {"instance_id"} unloads it, as LM Studio
# 0.4's REST does; /api/v0/models reports "loaded"/"not-loaded". Every load/unload is logged to requests.jsonl too.
import json, os, sys, time, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT, DIR = int(sys.argv[1]), sys.argv[2]
RATE = float(sys.argv[3]) if len(sys.argv) > 3 else 12.0
WORDS = int(sys.argv[4]) if len(sys.argv) > 4 else 700
TTFT = float(sys.argv[5]) if len(sys.argv) > 5 else 0.0   # silence before the first word (a cold model load, a long prompt)
MODEL = "fake/lm-standin"
MODELS = [m.strip() for m in os.environ.get("STANDIN_MODELS", MODEL).split(",") if m.strip()]
MODEL = MODELS[0]
LOADED = {MODELS[0]}   # the keys with a loaded instance (the instance id is the key, as LM Studio names the first one)
lock = threading.Lock()
seq = [0]

def log(rec):
    with lock, open(f"{DIR}/requests.jsonl", "a") as f:
        f.write(json.dumps(rec) + "\n")

SENTENCES = [
    "Tides are the regular rise and fall of the sea.",
    "The Moon's gravity pulls on the near side of the Earth a little more than on its centre.",
    "That difference in pull stretches the oceans into two bulges.",
    "As the Earth turns, a coast passes through both bulges each day.",
    "The Sun adds a smaller pull of its own.",
    "When Sun and Moon line up the tides are larger, and these are called spring tides.",
    "At right angles they partly cancel, giving the smaller neap tides.",
    "Coastlines and the shape of the sea floor change the timing and height of the tide in each place.",
]

def answer_words(n):
    # Seeded, varied sentences: no line repeats (the app's loop guard stops a repeating answer, which isn't under test).
    import random
    r = random.Random(7)
    subj = ["The Moon", "The Sun", "A coastline", "The sea floor", "A bay", "An estuary", "The ocean", "A harbour",
            "The Earth", "A shallow shelf", "A narrow strait", "An island chain", "A deep basin", "A river mouth"]
    verb = ["pulls on", "shapes", "slows", "lifts", "funnels", "delays", "amplifies", "steers", "lowers", "stretches"]
    obj = ["the water", "the tidal bulge", "the incoming flood", "the evening ebb", "the spring tide", "the neap tide",
           "the tidal range", "the current", "the high water", "the low water", "the tidal wave", "the swell"]
    tail = ["twice a day", "near the full moon", "at the new moon", "over a fortnight", "along the shore",
            "in narrow channels", "across the shelf", "in the open ocean", "by a few minutes each day", "every season"]
    out, i = [], 0
    while len(out) < n:
        i += 1
        out.extend(f"{r.choice(subj)} {r.choice(verb)} {r.choice(obj)} {r.choice(tail)}, note {i}.".split(" "))
        if i % 6 == 0:
            out[-1] += "\n\n"
    return out[:n]


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def setup(self):
        super().setup()
        import socket   # one small write per word: without TCP_NODELAY the kernel holds each back (~6 words/s at most)
        self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def log_message(self, *a):
        pass

    def send_json(self, obj, status=200):
        b = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if self.path.startswith("/api/version"):
            self.send_json({"error": "not found"}, 404); return
        if self.path.startswith("/api/v1/models"):
            with lock: loaded = set(LOADED)
            self.send_json({"models": [{"key": k, "type": "llm", "max_context_length": 32768,
                                        "loaded_instances": [{"id": k, "config": {"context_length": 16384}}] if k in loaded else [],
                                        "capabilities": {"vision": False}} for k in MODELS]}); return
        if self.path.startswith("/api/v0/models"):
            with lock: loaded = set(LOADED)
            self.send_json({"data": [{"id": k, "type": "llm", "state": "loaded" if k in loaded else "not-loaded", "max_context_length": 32768,
                                      **({"loaded_context_length": 16384} if k in loaded else {})} for k in MODELS]}); return
        if self.path.startswith("/v1/models"):
            self.send_json({"object": "list", "data": [{"id": k, "object": "model"} for k in MODELS]}); return
        self.send_json({"error": "not found"}, 404)

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            body = json.loads(raw or b"{}")
        except Exception:
            body = {}
        if self.path.startswith("/api/v1/models/load"):
            k = body.get("model", "")
            if k not in MODELS: self.send_json({"error": {"message": f"Model {k} not found"}}, 404); return
            with lock: LOADED.add(k)
            log({"at": time.strftime("%H:%M:%S"), "event": "load", "model": k})
            self.send_json({"type": "llm", "instance_id": k, "status": "loaded", "load_time_seconds": 0.1}); return
        if self.path.startswith("/api/v1/models/unload"):
            i = body.get("instance_id", "")
            with lock:
                hit = i in LOADED
                LOADED.discard(i)
            log({"at": time.strftime("%H:%M:%S"), "event": "unload", "instance_id": i, "was_loaded": hit})
            if not hit: self.send_json({"error": {"message": f"No loaded instance {i}"}}, 404); return
            self.send_json({"instance_id": i}); return
        if not self.path.startswith("/v1/chat/completions"):
            self.send_json({"error": "not found"}, 404); return
        with lock:
            seq[0] += 1
            rid = seq[0]
        if body.get("model") in MODELS:
            with lock: LOADED.add(body["model"])   # LM Studio loads a model a chat names (just in time)
        msgs = body.get("messages", [])
        user = next((str(m.get("content", "")) for m in reversed(msgs) if m.get("role") == "user"), "")
        rec = {"id": rid, "at": time.strftime("%H:%M:%S"), "model": body.get("model"), "bytes": len(raw), "stream": bool(body.get("stream")),
               "messages": len(msgs), "userHead": user[:60], "ua": self.headers.get("User-Agent", "")[:60]}
        words = answer_words(WORDS)
        if not body.get("stream"):
            short = len(user) < 400 and ("title" in user.lower() or "query" in user.lower())
            if not short:
                log({**rec, "event": "begin (not streamed)"})
                time.sleep(len(words) / RATE)   # the whole answer is written before anything is sent
            self.send_json({"choices": [{"index": 0, "message": {"role": "assistant", "content": " ".join(words)},
                                         "finish_reason": "stop"}], "model": MODEL})
            rec.update(ended="done (not streamed)", sent=len(words)); log(rec); return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()

        def sse(obj):
            b = ("data: " + json.dumps(obj) + "\n\n").encode()
            self.wfile.write(b"%x\r\n%s\r\n" % (len(b), b)); self.wfile.flush()

        sent, t0 = 0, time.time()
        log({**rec, "event": "begin"})
        try:
            time.sleep(TTFT)
            # Paced by the clock, not by one sleep per word: a background-priority process's short sleeps are
            # coalesced (sleep(0.025) measured 0.16 s here), which capped the stream at ~6 words/s.
            t1 = time.time()
            while sent < len(words):
                due = min(len(words), int((time.time() - t1) * RATE) + 1)
                while sent < due:
                    sse({"id": f"c{rid}", "model": MODEL, "choices": [{"index": 0, "delta": {"content": words[sent] + " "}}]})
                    sent += 1
                time.sleep(0.05)
            sse({"id": f"c{rid}", "model": MODEL, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]})
            b = b"data: [DONE]\n\n"
            self.wfile.write(b"%x\r\n%s\r\n" % (len(b), b)); self.wfile.write(b"0\r\n\r\n"); self.wfile.flush()
            rec.update(ended="done")
        except (BrokenPipeError, ConnectionResetError):
            rec.update(ended="client gone")
        rec.update(sent=sent, seconds=round(time.time() - t0, 1), event="end")
        log(rec)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
