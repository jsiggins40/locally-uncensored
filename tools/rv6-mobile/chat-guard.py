#!/usr/bin/env python3
"""Chat guard: sits between the chat page and llama-server and keeps every request inside
the model's context (its working memory), so a long chat with web search doesn't end in
"request exceeds the available context size".

Web search results are sent to the model again with every new message. A few searches fill
the context, and llama-server then refuses the whole request. Before passing a request on,
the guard measures it and, only when it is too big, makes it fit in this order:
  1. search results and pictures from EARLIER messages are shortened / left out;
  2. the oldest messages are left out, a whole question-and-answer at a time;
  3. the search results of the CURRENT message are shortened.
Your newest message and the system prompt are never touched. Nothing is stored or printed
except one line saying what was trimmed (sizes only, never text).

  chat-guard.py [listen_port=8082] [llama_server=http://127.0.0.1:8081]
Standard library only. Started by chat-start (add-chat.sh)."""
import http.client
import json
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8082
UP = urllib.parse.urlparse(sys.argv[2] if len(sys.argv) > 2 else "http://127.0.0.1:8081")
IMAGE_TOKENS = 2048          # what one picture costs at most (llama-server runs with --image-max-tokens 2048)
KEEP = 0.78                  # share of the context a request may use; the rest is for the answer
NOTE_OLD = "\n[... the rest of this older search result was left out to save space]"
NOTE_NOW = "\n[... the rest of this result was left out: the chat's memory is full]"
_ctx = {"n": 0, "t": 0.0}
_lock = threading.Lock()


def upstream(method, path, body=None, headers=None, timeout=3600):
    c = http.client.HTTPConnection(UP.hostname, UP.port or 80, timeout=timeout)
    c.request(method, path, body=body, headers=headers or {})
    return c, c.getresponse()


def context_size():
    """The model's context in tokens, asked from llama-server (kept for a minute)."""
    with _lock:
        if _ctx["n"] and time.time() - _ctx["t"] < 60:
            return _ctx["n"]
    n = 0
    try:
        c, r = upstream("GET", "/props", timeout=10)
        j = json.loads(r.read()); c.close()
        n = int((j.get("default_generation_settings") or {}).get("n_ctx") or 0)
    except Exception:
        pass
    with _lock:
        if n:
            _ctx.update(n=n, t=time.time())
        return n or _ctx["n"]


def text_of(m):
    c = m.get("content")
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return "".join(p.get("text", "") for p in c if isinstance(p, dict) and p.get("type") == "text")
    return ""


def images_in(m):
    c = m.get("content")
    return sum(1 for p in c if isinstance(p, dict) and p.get("type") in ("image_url", "input_image")) if isinstance(c, list) else 0


def chars_of(m):
    return len(text_of(m)) + len(json.dumps(m.get("tool_calls") or "")) + 24


def ratio(messages, extra):
    """Tokens per character for this chat: llama-server counts a sample exactly; 0.34 if it can't."""
    sample = ("\n".join(text_of(m) for m in messages) + extra)[:200000]
    if len(sample) < 400:
        return 0.34
    try:
        body = json.dumps({"content": sample}).encode()
        c, r = upstream("POST", "/tokenize", body, {"Content-Type": "application/json"}, timeout=30)
        j = json.loads(r.read()); c.close()
        return max(0.15, min(1.0, len(j["tokens"]) / len(sample)))
    except Exception:
        return 0.34


def size(messages, extra_chars, per_char):
    return int(sum(chars_of(m) * per_char + images_in(m) * IMAGE_TOKENS for m in messages) + extra_chars * per_char) + 64


def set_text(m, text):
    if isinstance(m.get("content"), list):
        m["content"] = [p for p in m["content"] if not (isinstance(p, dict) and p.get("type") == "text")] + [{"type": "text", "text": text}]
    else:
        m["content"] = text


def fit(req, budget):
    """Makes req["messages"] fit in budget tokens. Gives back a short description of what it did, or ""."""
    msgs = req.get("messages")
    if not isinstance(msgs, list) or not msgs:
        return ""
    extra = len(json.dumps(req.get("tools") or ""))
    per_char = ratio(msgs, json.dumps(req.get("tools") or "")[:20000])
    total = lambda: size(msgs, extra, per_char)
    before = total()
    if before <= budget:
        return ""
    did = {"old": 0, "pics": 0, "turns": 0, "now": 0}
    last_user = max((i for i, m in enumerate(msgs) if m.get("role") == "user"), default=len(msgs) - 1)
    # 1. earlier turns: shorten search results (tool messages), leave pictures out; oldest first
    for i in range(last_user):
        if total() <= budget:
            break
        m = msgs[i]
        if m.get("role") == "tool" and len(text_of(m)) > 700:
            set_text(m, text_of(m)[:400] + NOTE_OLD); did["old"] += 1
        if images_in(m):
            n = images_in(m)
            m["content"] = [p for p in m["content"] if not (isinstance(p, dict) and p.get("type") in ("image_url", "input_image"))] \
                + [{"type": "text", "text": "[a picture from earlier in the chat was left out to save space]"}]
            did["pics"] += n
    # 2. leave out the oldest turns whole (a user message and everything up to the next one)
    while total() > budget:
        first = next((i for i, m in enumerate(msgs) if m.get("role") != "system"), None)
        last_user = max((i for i, m in enumerate(msgs) if m.get("role") == "user"), default=None)
        if first is None or last_user is None or first >= last_user:
            break
        end = next((i for i in range(first + 1, len(msgs)) if msgs[i].get("role") == "user"), last_user)
        del msgs[first:end]; did["turns"] += 1
    # 3. the current turn's own search results: the longest ones first, down to what fits
    cut = 6000
    while total() > budget and cut >= 400:
        tools = [m for m in msgs if m.get("role") == "tool" and len(text_of(m)) > cut + len(NOTE_NOW)]
        if not tools:
            cut = int(cut * 0.6); continue
        for m in tools:
            set_text(m, text_of(m)[:cut] + NOTE_NOW); did["now"] += 1
    parts = []
    if did["old"]: parts.append(f"{did['old']} older results shortened")
    if did["pics"]: parts.append(f"{did['pics']} older pictures left out")
    if did["turns"]: parts.append(f"{did['turns']} oldest question(s) left out")
    if did["now"]: parts.append(f"{did['now']} current results shortened")
    return f"about {before} -> {total()} tokens (limit {budget}): " + (", ".join(parts) or "nothing more could be trimmed")


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"      # answers end when the connection closes: simple, and streams fine

    def log_message(self, *a):
        pass

    def relay(self, conn, resp, body=None):
        self.send_response(resp.status)
        for k, v in resp.getheaders():
            if k.lower() not in ("transfer-encoding", "content-length", "connection", "keep-alive"):
                self.send_header(k, v)
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            if body is not None:
                self.wfile.write(body)
            else:
                while True:
                    chunk = resp.read1(65536)
                    if not chunk:
                        break
                    self.wfile.write(chunk); self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass            # the chat page went away; llama-server notices and stops
        finally:
            conn.close()

    def headers_out(self, length=None):
        h = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "content-length", "connection", "accept-encoding")}
        if length is not None:
            h["Content-Length"] = str(length)
        return h

    def do_GET(self):
        try:
            conn, resp = upstream("GET", self.path, headers=self.headers_out())
        except Exception as e:
            return self.send_error(502, f"The model server is not answering ({type(e).__name__})")
        self.relay(conn, resp)

    do_DELETE = do_GET

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        chat = self.path.split("?")[0].rstrip("/").endswith("/chat/completions")
        req = None
        if chat:
            try:
                req = json.loads(raw)
            except ValueError:
                req = None
        share = KEEP
        for attempt in range(2):
            body = raw
            if isinstance(req, dict):
                n = context_size()
                if n:
                    want = req.get("max_tokens") or req.get("max_completion_tokens") or 0
                    budget = int(n * share) - (min(int(want), n // 4) if isinstance(want, (int, float)) and want > 0 else 0)
                    work = json.loads(json.dumps(req))
                    note = fit(work, max(1024, budget))
                    if note:
                        print(time.strftime("%H:%M:%S"), "trimmed:", note, flush=True)
                        body = json.dumps(work).encode()
            try:
                conn, resp = upstream("POST", self.path, body, self.headers_out(len(body)))
            except Exception as e:
                return self.send_error(502, f"The model server is not answering ({type(e).__name__})")
            if chat and resp.status == 400 and attempt == 0 and isinstance(req, dict):
                err = resp.read()
                if b"context" in err.lower() and (b"exceed" in err.lower() or b"too large" in err.lower() or b"too long" in err.lower()):
                    conn.close(); share = KEEP * 0.6      # the estimate was too generous: once more, much tighter
                    print(time.strftime("%H:%M:%S"), "the model still found it too big: trying again, tighter", flush=True)
                    continue
                return self.relay(conn, resp, err)
            return self.relay(conn, resp)


if __name__ == "__main__":
    print(f"chat guard: 127.0.0.1:{PORT} -> {UP.geturl()}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
