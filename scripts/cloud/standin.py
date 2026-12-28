#!/usr/bin/env python3
"""A local stand-in for Anthropic's Messages API (cloud keys first cut, P5: CC never holds a real key; every test
runs against this). Speaks what AirPad uses: GET /v1/models (paged), POST /v1/messages with stream:true (SSE:
message_start → content_block_start → content_block_delta… → content_block_stop → message_delta → message_stop),
usage numbers, and the API's error shapes.

    python3 scripts/cloud/standin.py --port 8790 --log build/runs/<tag>/requests.jsonl

Every request body is appended to --log (one JSON object per line: {"path", "headers" (key redacted), "body"}), so a
scan can prove what left the app.

Keys (the `authorization: Bearer <key>` or `x-api-key` header) choose the behaviour:
  sk-ant-standin-ok          answers
  sk-ant-standin-bad         401 authentication_error
  sk-ant-standin-nocredit    400 billing_error ("credit balance is too low")
  sk-ant-standin-ratelimit   429 rate_limit_error
  sk-ant-standin-spend       429 … "spend limit"
  sk-ant-standin-overloaded  529 overloaded_error
  sk-ant-standin-midstream   200, a few words, then an `error` event (overloaded)
  sk-ant-standin-org         an organization-scoped key: 400 without an `anthropic-workspace-id` header (wrkspc_…);
                             a malformed ID → 400, wrkspc_unknown… → 404 (Anthropic's documented words)
  anything else              401
Model "claude-withdrawn-1" → 404 not_found_error.

Search (Librarian rebuild step 5):
  * `tools` are checked as the API does: Anthropic's `web_search_20250305` (name web_search, max_uses ≥ 1) or a custom
    tool ({name, description, input_schema}); anything else → 400.
  * Echoed assistant blocks are checked: no empty text block; a `thinking` block's signature and a search result's
    `encrypted_content` must come back exactly as this stand-in sent them (else 400, like the API); a user turn's
    `tool_result` must answer a `tool_use` id of the assistant turn before it.
  * A question that reads like one to search ("latest", "current", "today", "news", "search", "price", "who is",
    "pause", "twice") is searched: with Anthropic's tool → a thinking block, a short preamble, `server_tool_use`, a
    `web_search_tool_result` (two results), then text with `web_search_result_location` citations and
    `usage.server_tool_use.web_search_requests`; "pause" in the question → `pause_turn` after the results (the answer
    comes on the continuation); "twice" → two searches. With a custom web_search tool → text + `tool_use` (stop
    `tool_use`); once the user turn carries the tool_result → an answer citing [1]. --search-delay holds each search.

Vision (2026-12-18):
  * image blocks are validated as the API does (base64 source, jpeg/png/gif/webp, the bytes match the media type,
    ≤ 5 MB decoded, ≤ 8000 px a side, ≤ 100 a request); a bad one gets the API's 400.
  * POST /debug/canary {"canary": [sha256…], "control": [sha256…]} arms a picture scan; GET /debug/canary returns
    {"images", "canaryHits", "controlHits"}: every image block received since is hashed and counted.
  * --openai sees|blind|hang turns this into an OpenAI-compatible server (GET /v1/models, POST /v1/chat/completions)
    whose one model, "fake-vision", answers a picture: "Green" (sees), HTTP 400 (blind), or never (hang). For the
    app's vision probe tests.
"""
import argparse, base64, hashlib, json, re, struct, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

MODELS = [
    {"type": "model", "id": "claude-opus-5-5", "display_name": "Claude Opus 5.5", "created_at": "2026-11-01T00:00:00Z",
     "max_input_tokens": 1000000, "max_tokens": 128000, "lifecycle": "active",
     "capabilities": {"image_input": {"supported": True}}},
    {"type": "model", "id": "claude-sonnet-5-5", "display_name": "Claude Sonnet 5.5", "created_at": "2026-11-01T00:00:00Z",
     "max_input_tokens": 1000000, "max_tokens": 64000, "lifecycle": "active",
     "capabilities": {"image_input": {"supported": True}}},
    {"type": "model", "id": "claude-haiku-5-5", "display_name": "Claude Haiku 5.5", "created_at": "2026-11-01T00:00:00Z",
     "max_input_tokens": 200000, "max_tokens": 64000, "lifecycle": "active",
     "capabilities": {"image_input": {"supported": True}}},
    {"type": "model", "id": "claude-withdrawn-1", "display_name": "Claude Withdrawn (test)", "created_at": "2025-01-01T00:00:00Z",
     "max_input_tokens": 200000, "max_tokens": 8000, "lifecycle": "retired",
     "capabilities": {"image_input": {"supported": False}}},
]

LOCK = threading.Lock()
ARGS = None
SCAN = {"canary": set(), "control": set(), "images": 0, "canaryHits": 0, "controlHits": 0}
MEDIA = {"image/jpeg": b"\xff\xd8\xff", "image/png": b"\x89PNG", "image/gif": b"GIF8", "image/webp": b"RIFF"}


def picture_size(data, media):
    """(width, height) from a PNG's IHDR or a JPEG's SOF marker; None if unreadable."""
    if media == "image/png" and len(data) > 24:
        return struct.unpack(">II", data[16:24])
    if media == "image/jpeg":
        i = 2
        while i + 9 < len(data):
            if data[i] != 0xFF:
                i += 1; continue
            marker = data[i + 1]
            if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                h, w = struct.unpack(">HH", data[i + 5:i + 9]); return (w, h)
            seg = struct.unpack(">H", data[i + 2:i + 4])[0]
            i += 2 + seg
        return None
    return (1, 1)


ISSUED = {"signatures": set(), "encrypted": set()}   # what this stand-in sent, so an echo can be checked


def check_tools(tools):
    if tools is None:
        return None
    if not isinstance(tools, list):
        return "tools: must be a list"
    for t in tools:
        if t.get("type") == "web_search_20250305":
            if t.get("name") != "web_search" or not isinstance(t.get("max_uses", 1), int) or t.get("max_uses", 1) < 1:
                return "tools: web_search_20250305 needs name web_search and max_uses >= 1"
        elif "type" in t and t.get("type") != "custom":
            return f"tools: unknown tool type {t.get('type')}"
        else:
            if not t.get("name") or not isinstance(t.get("input_schema"), dict) or t["input_schema"].get("type") != "object":
                return "tools: a custom tool needs a name and an object input_schema"
    return None


def check_images(msgs):
    """The API's picture rules and the tool-turn rules. Returns (error message or None, [(w, h, bytes, sha256)])."""
    seen = []
    prev_tool_ids = set()
    for m in msgs:
        c = m.get("content")
        ids_here = set()
        if isinstance(c, str):
            prev_tool_ids = set()
            continue
        if not isinstance(c, list):
            return "messages: content must be a string or a list of blocks", seen
        for b in c:
            t = b.get("type")
            if t == "text":
                if not isinstance(b.get("text"), str):
                    return "text block: text must be a string", seen
                if b["text"].strip() == "":
                    return "messages: text content blocks must contain non-whitespace text", seen
                continue
            if t in ("thinking",):
                if b.get("signature") not in ISSUED["signatures"]:
                    return "messages: thinking block signature is invalid (blocks must be passed back unchanged)", seen
                continue
            if t == "tool_use" or t == "server_tool_use":
                if m.get("role") != "assistant":
                    return f"{t} only in assistant turns", seen
                ids_here.add(b.get("id"))
                continue
            if t == "web_search_tool_result":
                for r in b.get("content") if isinstance(b.get("content"), list) else []:
                    if r.get("encrypted_content") not in ISSUED["encrypted"]:
                        return "web_search_tool_result: encrypted_content is missing or modified", seen
                continue
            if t == "tool_result":
                if m.get("role") != "user" or b.get("tool_use_id") not in prev_tool_ids:
                    return "tool_result: tool_use_id must answer a tool_use in the previous assistant turn", seen
                continue
            if t == "document":
                src = b.get("source") or {}
                if src.get("type") != "base64" or src.get("media_type") != "application/pdf":
                    return "document: source must be base64 application/pdf", seen
                try:
                    data = base64.b64decode(src.get("data") or "", validate=True)
                except Exception:
                    return "document: data is not valid base64", seen
                if not data.startswith(b"%PDF"):
                    return "document: the bytes are not a PDF", seen
                with LOCK:
                    SCAN["documents"] = SCAN.get("documents", 0) + 1
                continue
            if t != "image":
                return f"unsupported block type: {t}", seen
            src = b.get("source") or {}
            if src.get("type") != "base64":
                return "image: source.type must be base64", seen
            media = src.get("media_type")
            if media not in MEDIA:
                return f"image: media_type {media} is not supported", seen
            try:
                data = base64.b64decode(src.get("data") or "", validate=True)
            except Exception:
                return "image: data is not valid base64", seen
            if not data.startswith(MEDIA[media]):
                return f"image: the bytes are not {media}", seen
            if len(data) > 5 * 1024 * 1024:
                return "image exceeds 5 MB maximum", seen
            wh = picture_size(data, media)
            if wh is None:
                return "image: could not read its size", seen
            if max(wh) > 8000:
                return "image dimensions exceed max allowed size: 8000 pixels", seen
            seen.append((wh[0], wh[1], len(data), hashlib.sha256(data).hexdigest()))
        prev_tool_ids = ids_here
    if len(seen) > 100:
        return "too many images: at most 100 per request", seen
    return None, seen


def key_of(h):
    a = h.get("authorization") or ""
    if a.lower().startswith("bearer "):
        return a[7:].strip()
    return (h.get("x-api-key") or "").strip()


def log(path, headers, body):
    if not ARGS.log:
        return
    hs = {k.lower(): ("…redacted" if k.lower() in ("authorization", "x-api-key") else v) for k, v in headers.items()}
    with LOCK, open(ARGS.log, "a", encoding="utf-8") as f:
        f.write(json.dumps({"t": time.time(), "path": path, "headers": hs, "body": body}, ensure_ascii=False) + "\n")


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send_json(self, status, obj):
        b = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def error(self, status, etype, msg):
        self.send_json(status, {"type": "error", "error": {"type": etype, "message": msg}})

    def auth(self):
        k = key_of({k.lower(): v for k, v in self.headers.items()})
        behaviours = {"sk-ant-standin-ok", "sk-ant-standin-midstream"}
        if k == "sk-ant-standin-bad" or not k.startswith("sk-ant-standin-"):
            self.error(401, "authentication_error", "invalid x-api-key")
            return None
        if k == "sk-ant-standin-nocredit":
            self.error(400, "billing_error", "Your credit balance is too low to access the Anthropic API.")
            return None
        if k == "sk-ant-standin-ratelimit":
            self.error(429, "rate_limit_error", "Number of request tokens has exceeded your per-minute rate limit")
            return None
        if k == "sk-ant-standin-spend":
            self.error(429, "rate_limit_error", "You have reached your specified workspace API usage limits (spend limit).")
            return None
        if k == "sk-ant-standin-overloaded":
            self.error(529, "overloaded_error", "Overloaded")
            return None
        # Vision amend (c) — an organization-scoped key: every request names a workspace (Anthropic's documented words).
        ws = (self.headers.get("anthropic-workspace-id") or "").strip()
        if k == "sk-ant-standin-org" and not ws:
            self.error(400, "invalid_request_error", "This API key is not scoped to a workspace, so this request must include the "
                       "anthropic-workspace-id header with the ID of the workspace to use. Add the header, or use an API key that is scoped to a workspace.")
            return None
        if ws and not re.match(r"^wrkspc_[A-Za-z0-9]+$", ws):
            self.error(400, "invalid_request_error", "anthropic-workspace-id header must be a valid workspace ID.")
            return None
        if ws and ws.startswith("wrkspc_unknown"):
            self.error(404, "not_found_error", f"Workspace `{ws}` not found.")
            return None
        return k if k in behaviours else "sk-ant-standin-ok"

    def do_GET(self):
        u = urlparse(self.path)
        if u.path == "/debug/canary":
            with LOCK:
                return self.send_json(200, {k: SCAN.get(k, 0) for k in ("images", "canaryHits", "controlHits", "documents")})
        if ARGS.openai:
            if u.path == "/v1/models":
                return self.send_json(200, {"object": "list", "data": [{"id": "fake-vision", "object": "model"}]})
            return self.error(404, "not_found_error", "no such path")
        if u.path != "/v1/models":
            return self.error(404, "not_found_error", "no such path")
        log(u.path, dict(self.headers), None)
        if self.auth() is None:
            return
        q = parse_qs(u.query)
        limit = int((q.get("limit") or ["20"])[0])
        after = (q.get("after_id") or [None])[0]
        ms = MODELS
        if after:
            ids = [m["id"] for m in ms]
            ms = ms[ids.index(after) + 1:] if after in ids else []
        page = ms[:limit]
        self.send_json(200, {"data": page, "has_more": len(ms) > limit,
                             "first_id": page[0]["id"] if page else None, "last_id": page[-1]["id"] if page else None})

    def do_POST(self):
        u = urlparse(self.path)
        n = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(n)
        try:
            body = json.loads(raw)
        except Exception:
            log(u.path, dict(self.headers), raw.decode("utf-8", "replace"))
            return self.error(400, "invalid_request_error", "body is not JSON")
        if u.path == "/debug/canary":
            with LOCK:
                SCAN.update({"canary": set(body.get("canary") or []), "control": set(body.get("control") or []),
                             "images": 0, "canaryHits": 0, "controlHits": 0})
            return self.send_json(200, {"armed": True})
        if ARGS.openai:
            return self.openai_chat(u, body)
        log(u.path, dict(self.headers), body)
        if u.path != "/v1/messages":
            return self.error(404, "not_found_error", "no such path")
        key = self.auth()
        if key is None:
            return
        model = body.get("model", "")
        if model == "claude-withdrawn-1" or model not in [m["id"] for m in MODELS]:
            return self.error(404, "not_found_error", f"model: {model}")
        msgs = body.get("messages") or []
        # The API's own shape rules (a request that breaks them gets the API's 400).
        if not msgs or msgs[0].get("role") != "user" or any(a.get("role") == b.get("role") for a, b in zip(msgs, msgs[1:])):
            return self.error(400, "invalid_request_error", "messages: roles must alternate, starting with user")
        for bad in ("temperature", "top_p", "top_k"):
            if bad in body:
                return self.error(400, "invalid_request_error", f"{bad}: removed in 2026-10-21")
        err, pics = check_images(msgs)
        if err:
            return self.error(400, "invalid_request_error", err)
        with LOCK:
            for (_, _, _, h) in pics:
                SCAN["images"] += 1
                SCAN["canaryHits"] += h in SCAN["canary"]
                SCAN["controlHits"] += h in SCAN["control"]
        lastm = msgs[-1]
        if lastm.get("role") == "assistant" and isinstance(lastm.get("content"), list) and lastm["content"] \
                and lastm["content"][-1].get("type") == "text" and lastm["content"][-1].get("text", "") != lastm["content"][-1].get("text", "").rstrip():
            return self.error(400, "invalid_request_error", "messages: final assistant content cannot end with trailing whitespace")
        terr = check_tools(body.get("tools"))
        if terr:
            return self.error(400, "invalid_request_error", terr)
        if body.get("tools") and key == "sk-ant-standin-ok":
            done = self.tool_turn(body, model, msgs)
            if done:
                return
        lc = msgs[-1].get("content")
        last = lc if isinstance(lc, str) else "\n".join(b.get("text", "") for b in lc if b.get("type") == "text")
        cites = sorted(set(re.findall(r"\[(\d{1,2})\]", last)), key=int)[:2]
        words = f"Stand-in answer from {model}, reading {len(last)} characters".split(" ")
        if pics:
            words += ["and", f"{len(pics)}", "pictures", "(" + ", ".join(f"{w}x{h}" for (w, h, _, _) in pics) + ")"]
        ndocs = sum(1 for m in msgs if isinstance(m.get("content"), list) for b in m["content"] if b.get("type") == "document")
        if ndocs:
            words += ["and", f"{ndocs}", "PDF", "documents"]
        if cites:
            words += ["from", "entry"] + [f"[{c}]" for c in cites]
        words += ["(stand-in)."]
        # Text at ~4 characters a token; each picture as the API bills it: ceil(w/28) * ceil(h/28).
        text_chars = len(json.dumps(body.get("system", ""))) + sum(
            len(m["content"]) if isinstance(m.get("content"), str) else sum(len(str(b.get("text", b.get("content", "")))) for b in m["content"]) for m in msgs)
        in_tokens = max(1, text_chars // 4) + sum(-(-w // 28) * -(-h // 28) for (w, h, _, _) in pics)
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("cache-control", "no-cache")
        self.send_header("connection", "close")
        self.end_headers()

        def ev(name, obj):
            self.wfile.write(f"event: {name}\ndata: {json.dumps(obj)}\n\n".encode())
            self.wfile.flush()

        cin, cread, cwrite = cache_usage(body, model)
        if cread + cwrite == 0:
            cin = in_tokens
        ev("message_start", {"type": "message_start", "message": {"id": "msg_standin", "type": "message", "role": "assistant",
            "model": model, "content": [], "stop_reason": None,
            "usage": {"input_tokens": cin, "output_tokens": 1, "cache_read_input_tokens": cread, "cache_creation_input_tokens": cwrite}}})
        ev("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
        ev("ping", {"type": "ping"})
        for i, w in enumerate(words):
            ev("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": (" " if i else "") + w}})
            time.sleep(ARGS.delay)
            if key == "sk-ant-standin-midstream" and i == 3:
                ev("error", {"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}})
                self.close_connection = True
                return
        ev("content_block_stop", {"type": "content_block_stop", "index": 0})
        ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None},
                             "usage": {"output_tokens": len(words) * 2}})
        ev("message_stop", {"type": "message_stop"})
        self.close_connection = True


SEARCH_CUES = ("latest", "current", "today", "news", "search", "price", "who is", "pause", "twice")

# ── Prompt caching, by Anthropic's documented rules (read 2026-12-27): the prefix is tools → system → messages; a mark
# (`cache_control` on a block, or the top-level automatic one, which lands on the last block) writes the prefix up to it;
# each mark looks back at most 20 positions (itself first) for a prefix an EARLIER request wrote; a run of tool_use or of
# tool_result blocks is one position; a prefix shorter than the model's minimum isn't cached; an entry lives 5 minutes,
# refreshed by each read. Tokens: ~4 characters each, a picture ceil(w/28)·ceil(h/28). The stand-in can only model this:
# only the user's key against the real API can confirm it.
CACHE = {}          # prefix digest → (tokens, expires)
CACHE_TTL = 300


def _block_tokens(b):
    if isinstance(b, str):
        return max(1, len(b) // 4)
    t = b.get("type")
    if t == "image":
        try:
            data = base64.b64decode(b["source"]["data"])
            wh = picture_size(data, b["source"].get("media_type", ""))
            if wh:
                return -(-wh[0] // 28) * -(-wh[1] // 28)
        except Exception:
            pass
        return 1600
    if t == "document":
        return 3000
    c = {k: v for k, v in b.items() if k != "cache_control"}
    return max(1, len(json.dumps(c, sort_keys=True)) // 4)


def cache_positions(body):
    """[(digest of the prefix through this position, tokens through it, marked)] in prefix order."""
    out = []
    h = hashlib.sha256()
    total = 0

    def add(piece, toks, marked):
        nonlocal total
        h.update(json.dumps(piece, sort_keys=True).encode())
        total += toks
        out.append((h.copy().hexdigest(), total, marked))

    tools = body.get("tools") or []
    if tools:
        plain = [{k: v for k, v in t.items() if k != "cache_control"} for t in tools]
        add(["tools", plain], max(1, len(json.dumps(plain)) // 4), any("cache_control" in t for t in tools))
    sysv = body.get("system")
    if isinstance(sysv, str) and sysv:
        add(["system", sysv], _block_tokens(sysv), False)
    elif isinstance(sysv, list):
        for b in sysv:
            add(["system", {k: v for k, v in b.items() if k != "cache_control"}], _block_tokens(b), "cache_control" in b)
    for m in body.get("messages") or []:
        c = m.get("content")
        if isinstance(c, str):
            add([m.get("role"), c], _block_tokens(c), False)
            continue
        run = None
        for b in c or []:
            t = b.get("type")
            plain = {k: v for k, v in b.items() if k != "cache_control"}
            if t in ("tool_use", "tool_result") and run == t and out:
                # the same position as the block before it (a run counts once)
                last = out.pop()
                h.update(json.dumps(plain, sort_keys=True).encode())
                toks = _block_tokens(b)
                total += toks
                out.append((h.copy().hexdigest(), last[1] + toks, last[2] or "cache_control" in b))
                continue
            run = t if t in ("tool_use", "tool_result") else None
            add([m.get("role"), plain], _block_tokens(b), "cache_control" in b)
    if body.get("cache_control") and out:   # the automatic mark: the last block
        d, t, _ = out[-1]
        out[-1] = (d, t, True)
    return out


def cache_usage(body, model):
    """(input_tokens, cache_read_input_tokens, cache_creation_input_tokens) for this request; updates the cache."""
    pos = cache_positions(body)
    if not pos:
        return (1, 0, 0)
    total = pos[-1][1]
    minimum = 1024 if model in ("claude-sonnet-5",) else 512 if re.search(r"-(5|6)(-|$)", model) else 4096
    now = time.time()
    marks = [i for i, p in enumerate(pos) if p[2]]
    if not marks:
        return (total, 0, 0)
    with LOCK:
        for k in [k for k, (_, exp) in CACHE.items() if exp < now]:
            del CACHE[k]
        read_at = -1
        for m in marks:
            for j in range(m, max(-1, m - 20), -1):
                if pos[j][0] in CACHE:
                    read_at = max(read_at, j)
                    break
        read = pos[read_at][1] if read_at >= 0 else 0
        if read_at >= 0:
            CACHE[pos[read_at][0]] = (pos[read_at][1], now + CACHE_TTL)
        last_mark = marks[-1]
        written = 0
        for m in marks:
            if pos[m][1] >= minimum:
                CACHE[pos[m][0]] = (pos[m][1], now + CACHE_TTL)
        if pos[last_mark][1] >= minimum:
            written = max(0, pos[last_mark][1] - read)
        else:
            read = 0
        return (max(0, total - read - written), read, written)


def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text", "") for b in content if b.get("type") == "text")


# A message that asks Claude to look in the library ("look in my library …", "check my library for …").
LIBRARY_CUE = r"(?:look in|check|search) my library"


def tool_turn_impl(self, body, model, msgs):
    """A request with tools. Returns True when it answered (else the plain answer runs)."""
    tools = body["tools"]
    anthropic = any(t.get("type") == "web_search_20250305" for t in tools)
    first_user = next((m for m in reversed(msgs) if m.get("role") == "user" and (isinstance(m.get("content"), str)
                       or not any(b.get("type") == "tool_result" for b in m["content"]))), None)
    question = text_of(first_user.get("content")) if first_user else ""
    # A carrying chat's message is material + a turn line + "Question: …": the cues are read from the question only.
    if "\nQuestion: " in question:
        question = question.rsplit("\nQuestion: ", 1)[1]
    q = question.lower()
    last = msgs[-1]
    lastc = last.get("content")
    continuing = last.get("role") == "assistant"          # pause_turn continuation
    has_results = last.get("role") == "user" and isinstance(lastc, list) and any(b.get("type") == "tool_result" for b in lastc)
    library = any(t.get("name") == "search_library" for t in tools) and re.search(LIBRARY_CUE, q) is not None   # Part L: "check my library for …" too
    if not continuing and not has_results and not library and not any(c in q for c in SEARCH_CUES + ("forever",)):
        return False
    tc = (body.get("tool_choice") or {}).get("type")
    if tc not in (None, "auto", "none"):
        self.error(400, "invalid_request_error", "tool_choice: type \"tool\" and \"any\" are not supported for this model.")
        return True
    if tc == "none" and not anthropic:
        has_results = True   # it may not call a tool: it answers from what it has
    self.send_response(200)
    self.send_header("content-type", "text/event-stream")
    self.send_header("cache-control", "no-cache")
    self.send_header("connection", "close")
    self.end_headers()
    idx = [0]

    def ev(name, obj):
        self.wfile.write(f"event: {name}\ndata: {json.dumps(obj)}\n\n".encode())
        self.wfile.flush()

    def start(block):
        ev("content_block_start", {"type": "content_block_start", "index": idx[0], "content_block": block})

    def stop():
        ev("content_block_stop", {"type": "content_block_stop", "index": idx[0]})
        idx[0] += 1

    def text_block(t, citations=None):
        start({"type": "text", "text": ""})
        for i, w in enumerate(t.split(" ")):
            ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "text_delta", "text": (" " if i else "") + w}})
            time.sleep(ARGS.delay)
        for c in citations or []:
            ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "citations_delta", "citation": c}})
        stop()

    def thinking():
        sig = "sig-" + hashlib.sha256(f"{time.time()}{idx[0]}".encode()).hexdigest()[:24]
        with LOCK:
            ISSUED["signatures"].add(sig)
        start({"type": "thinking", "thinking": "", "signature": ""})
        ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "signature_delta", "signature": sig}})
        stop()

    searches = 0
    cin, cread, cwrite = cache_usage(body, model)
    if cread + cwrite == 0:
        cin = 400 + len(json.dumps(msgs)) // 4
    ev("message_start", {"type": "message_start", "message": {"id": "msg_standin_tools", "type": "message", "role": "assistant",
        "model": model, "content": [], "stop_reason": None,
        "usage": {"input_tokens": cin, "output_tokens": 1, "cache_read_input_tokens": cread, "cache_creation_input_tokens": cwrite}}})
    if anthropic:
        results = []
        if not continuing:
            thinking()
            text_block("I'll search for that.")
            n = 2 if "twice" in q else 1
            for k in range(n):
                sid = f"srvtoolu_standin_{int(time.time() * 1000)}_{k}"
                start({"type": "server_tool_use", "id": sid, "name": "web_search", "input": {}})
                ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "input_json_delta", "partial_json": json.dumps({"query": question[:60] + (f" part {k + 1}" if n > 1 else "")})}})
                stop()
                time.sleep(ARGS.search_delay)
                res = []
                for j in range(2):
                    enc = "enc-" + hashlib.sha256(f"{sid}{j}".encode()).hexdigest()[:32]
                    with LOCK:
                        ISSUED["encrypted"].add(enc)
                    res.append({"type": "web_search_result", "url": f"https://example.org/standin/{k + 1}-{j + 1}", "title": f"Stand-in result {k + 1}.{j + 1}",
                                "encrypted_content": enc, "page_age": "December 21, 2026"})
                start({"type": "web_search_tool_result", "tool_use_id": sid, "content": res})
                stop()
                results += res
                searches += 1
            if "pause" in q:
                ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": "pause_turn", "stop_sequence": None},
                                     "usage": {"output_tokens": 40, "server_tool_use": {"web_search_requests": searches}}})
                ev("message_stop", {"type": "message_stop"})
                self.close_connection = True
                return True
        else:
            for b in last.get("content") or []:
                if b.get("type") == "web_search_tool_result" and isinstance(b.get("content"), list):
                    results += b["content"]
        cite = [{"type": "web_search_result_location", "url": r["url"], "title": r["title"], "encrypted_index": "idx-" + r["encrypted_content"][-8:],
                 "cited_text": f"The stand-in page {r['title']} says the answer is 42."} for r in results[:1]]
        text_block("Stand-in found that the answer is 42", citations=cite)
        text_block(f", from {len(results)} results (stand-in).")
        ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None},
                             "usage": {"output_tokens": 60, "server_tool_use": {"web_search_requests": searches}}})
    elif library:
        # which library tool answered last (by the tool_use it answers)
        last_tool = None
        if has_results:
            tid = next((b.get("tool_use_id") for b in lastc if b.get("type") == "tool_result"), None)
            for m in msgs:
                if m.get("role") == "assistant" and isinstance(m.get("content"), list):
                    for b in m["content"]:
                        if b.get("type") == "tool_use" and b.get("id") == tid:
                            last_tool = b.get("name")
        got = next((b for b in lastc if b.get("type") == "tool_result"), {}) if has_results else {}
        content = got.get("content") if isinstance(got.get("content"), str) else json.dumps(got.get("content"))
        listed = re.search(r"(?m)^(\d+)\. ", content or "")   # review fix 10: results carry chat-wide numbers
        # s68 (builder F) — "… and read two": Claude reads the first two entries listed (two read_entry calls in one step) and
        # cites both in ONE bracket ("[a, b]"), as a frontier model often does; "… and read two apart" cites them "[a] [b]".
        many = 2 if re.search(r"\bread two\b", q) else 1
        if last_tool == "search_library" and not got.get("is_error") and listed:
            nums = [int(x) for x in re.findall(r"(?m)^(\d+)\. ", content or "")][:many]
            text_block("Let me read the first one." if many == 1 else "Let me read the first two.")
            for k, num in enumerate(nums):
                tid = f"toolu_standin_read_{int(time.time() * 1000)}_{k}"
                start({"type": "tool_use", "id": tid, "name": "read_entry", "input": {}})
                ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "input_json_delta", "partial_json": json.dumps({"number": num})}})
                stop()
            stop_reason = "tool_use"
        elif has_results:
            texts = [(b.get("content") if isinstance(b.get("content"), str) else json.dumps(b.get("content")))
                     for b in lastc if b.get("type") == "tool_result"]
            heads = [m for t in texts for m in re.finditer(r"\[(\d+)\] ([^\n·]{0,60})", t or "")][:many]
            if len(heads) > 1:
                names = " and ".join(f"“{h.group(2).strip()}”" for h in heads)
                marks = " ".join(f"[{h.group(1)}]" for h in heads) if "apart" in q else "[" + ", ".join(h.group(1) for h in heads) + "]"
                text_block(f"Stand-in read your library: {names} {marks} (stand-in).")
            else:
                first = heads[0] if heads else None
                mark = f" [{first.group(1)}]" if first else ""
                text_block(f"Stand-in read your library: {first.group(2).strip() if first else (content or '')[:80]}{mark} (stand-in).")
            stop_reason = "end_turn"
        else:
            tid = f"toolu_standin_lib_{int(time.time() * 1000)}"
            text_block("I'll look in your library.")
            start({"type": "tool_use", "id": tid, "name": "search_library", "input": {}})
            words = re.sub("(?i)" + LIBRARY_CUE + "( for)?", "", question.split("Question:")[-1])
            words = re.sub(r"(?i),? and read two( apart)?", "", words).strip(" ?.") or question[:40]
            ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "input_json_delta", "partial_json": json.dumps({"query": words[:60]})}})
            stop()
            stop_reason = "tool_use"
        ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop_reason, "stop_sequence": None}, "usage": {"output_tokens": 50}})
    else:
        if has_results and ("forever" not in q or tc == "none"):
            got = next((b for b in lastc if b.get("type") == "tool_result"), {}) if isinstance(lastc, list) else {}
            content = got.get("content") if isinstance(got.get("content"), str) else json.dumps(got.get("content"))
            first = re.search(r"\[(\d+)\] ([^\n]{0,60})", content or "")
            mark = f" [{first.group(1)}]" if first else ""
            text_block(f"Stand-in read the results: {first.group(2) if first else 'nothing usable'}{mark} (stand-in).")
            stop_reason = "end_turn"
        else:
            thinking()
            text_block("Let me look that up.")
            time.sleep(ARGS.search_delay)   # Claude deciding (lets a walk-away probe leave during this step)
            tid = f"toolu_standin_{int(time.time() * 1000)}"
            start({"type": "tool_use", "id": tid, "name": "web_search", "input": {}})
            ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "input_json_delta", "partial_json": json.dumps({"query": question[:60]})[:10]}})
            ev("content_block_delta", {"type": "content_block_delta", "index": idx[0], "delta": {"type": "input_json_delta", "partial_json": json.dumps({"query": question[:60]})[10:]}})
            stop()
            stop_reason = "tool_use"
        ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop_reason, "stop_sequence": None}, "usage": {"output_tokens": 50}})
    ev("message_stop", {"type": "message_stop"})
    self.close_connection = True
    return True


H.tool_turn = tool_turn_impl


def openai_chat_impl(self, u, body):
    if u.path != "/v1/chat/completions":
        return self.error(404, "not_found_error", "no such path")
    has_pic = any(isinstance(m.get("content"), list) and any(p.get("type") == "image_url" for p in m["content"])
                  for m in body.get("messages") or [])
    if has_pic and ARGS.openai == "blind":
        return self.send_json(400, {"error": {"message": "Model does not support images. Please use a model that does.", "type": "invalid_request_error"}})
    if has_pic and ARGS.openai == "hang":
        time.sleep(600)
        return
    text = "Green" if has_pic else "ok"
    self.send_json(200, {"id": "chatcmpl-standin", "object": "chat.completion", "model": "fake-vision",
                         "choices": [{"index": 0, "message": {"role": "assistant", "content": text}, "finish_reason": "stop"}]})


H.openai_chat = openai_chat_impl


def main():
    global ARGS
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=8790)
    p.add_argument("--log", default=None)
    p.add_argument("--delay", type=float, default=0.01)
    p.add_argument("--search-delay", type=float, default=0.2)
    p.add_argument("--openai", choices=["sees", "blind", "hang"], default=None)
    ARGS = p.parse_args()
    srv = ThreadingHTTPServer(("127.0.0.1", ARGS.port), H)
    what = f"OpenAI-compatible ({ARGS.openai})" if ARGS.openai else "Messages API"
    print(f"stand-in {what} on http://127.0.0.1:{ARGS.port} (log {ARGS.log})", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
