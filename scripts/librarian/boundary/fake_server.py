#!/usr/bin/env python3
# Amend 12-28e — a stand-in for the user's own server (OpenAI-style /v1/chat/completions, SSE, as LM Studio speaks) for
# the chat-boundary self-tests. Synthetic text only. Every request body is logged WHOLE to <dir>/requests.jsonl (one JSON
# object per line: {"id", "body"}), so a test can read the exact bytes a chat sent. Each answer carries its own token
# ("QZSERVER<n>") and restates twenty words of the last user message (every other one: a paraphrase, to the text scan).
#   fake_server.py <port> <dir> [words_per_sec=6] [answer_words=40]
import json, sys, time, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT, DIR = int(sys.argv[1]), sys.argv[2]
RATE = float(sys.argv[3]) if len(sys.argv) > 3 else 6.0
WORDS = int(sys.argv[4]) if len(sys.argv) > 4 else 40
MODEL = "fake/boundary-server"
lock = threading.Lock()
seq = [0]

def log(rec):
    with lock, open(f"{DIR}/requests.jsonl", "a") as f:
        f.write(json.dumps(rec) + "\n")

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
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
            self.send_json({"models": [{"key": MODEL, "type": "llm", "max_context_length": 32768,
                                        "loaded_instances": [{"id": MODEL, "config": {"context_length": 16384}}],
                                        "capabilities": {"vision": False}}]}); return
        if self.path.startswith("/api/v0/models"):
            self.send_json({"data": [{"id": MODEL, "type": "llm", "state": "loaded", "max_context_length": 32768,
                                      "loaded_context_length": 16384}]}); return
        if self.path.startswith("/v1/models"):
            self.send_json({"object": "list", "data": [{"id": MODEL, "object": "model"}]}); return
        self.send_json({"error": "not found"}, 404)
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            body = json.loads(raw or b"{}")
        except Exception:
            body = {}
        if not self.path.startswith("/v1/chat/completions"):
            self.send_json({"error": "not found"}, 404); return
        with lock:
            seq[0] += 1
            rid = seq[0]
        log({"id": rid, "at": time.strftime("%H:%M:%S"), "stream": bool(body.get("stream")), "body": body})
        token = f"QZSERVER{rid}"
        # The answer restates the last question's material in its own order, as a model writing from an entry does: every
        # other word of forty near its end (never six in a row, so the Private check's text scan can't see it: a paraphrase).
        user = next((str(m.get("content", "")) for m in reversed(body.get("messages", [])) if m.get("role") == "user"), "")
        echo = [w for w in user.replace("\n", " ").split(" ") if w][-80:-40][::2]
        words = [token] + echo + [f"word{i}" for i in range(WORDS)] + ["end."]
        if not body.get("stream"):
            self.send_json({"choices": [{"index": 0, "message": {"role": "assistant", "content": " ".join(words)},
                                         "finish_reason": "stop"}], "model": MODEL}); return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        def sse(obj):
            b = ("data: " + json.dumps(obj) + "\n\n").encode()
            self.wfile.write(b"%x\r\n%s\r\n" % (len(b), b)); self.wfile.flush()
        try:
            sent, t1 = 0, time.time()
            while sent < len(words):
                due = min(len(words), int((time.time() - t1) * RATE) + 1)
                while sent < due:
                    sse({"id": f"c{rid}", "model": MODEL, "choices": [{"index": 0, "delta": {"content": words[sent] + " "}}]})
                    sent += 1
                time.sleep(0.05)
            sse({"id": f"c{rid}", "model": MODEL, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]})
            b = b"data: [DONE]\n\n"
            self.wfile.write(b"%x\r\n%s\r\n" % (len(b), b)); self.wfile.write(b"0\r\n\r\n"); self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass

ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
