#!/usr/bin/env python3
"""Codex as the app's chat window drives it (CodexAgent.swift): app-server in the app's engine, on a
terminal set raw, "untrusted" approvals without Codex's own sandbox, against a stand-in for the API.
usage: check-codex.py ROOT LXRUN"""
import http.server, json, os, pty, select, subprocess, sys, tarfile, threading, time, tty, urllib.request
ROOT, LX = sys.argv[1], os.path.abspath(sys.argv[2])
c = next(p for p in json.load(open("lxios/LxTerm/programs.json"))["programs"] if p["id"] == "codex")["variants"]["any"]
urllib.request.urlretrieve(c["url"], "/tmp/codex.tgz"); os.makedirs(ROOT + "/opt/codex", exist_ok=True)
tarfile.open("/tmp/codex.tgz").extractall(ROOT + "/opt/codex", filter="fully_trusted")
os.makedirs(ROOT + "/root/.codex", exist_ok=True); os.makedirs(ROOT + "/root/work", exist_ok=True)
open(ROOT + "/root/.codex/config.toml", "w").write('model = "gpt-5.5-codex"\nmodel_provider = "mock"\n[model_providers.mock]\nname = "mock"\nbase_url = "http://127.0.0.1:8766/v1"\nwire_api = "responses"\n')
N = [0]
PATCH = "*** Begin Patch\n*** Add File: hello.txt\n+hello\n*** End Patch"
STEPS = [("exec_command", {"cmd": "ls /root/work"}), ("exec_command", {"cmd": "touch /root/work/made && echo made"}), ("apply_patch", PATCH)]
class API(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(s, *a): pass
    def do_GET(s):
        b = b'{"models":[],"data":[]}'; s.send_response(200); s.send_header("content-length", str(len(b))); s.end_headers(); s.wfile.write(b)
    def do_POST(s):
        body = json.loads(s.rfile.read(int(s.headers.get("content-length") or 0)) or b"{}")
        if N[0] == 0: print("tools", [(t.get("name"), t.get("type")) for t in body.get("tools", [])], flush=True)
        else: print("model was told:", json.dumps(body.get("input", [])[-1])[:300], flush=True)
        s.send_response(200); s.send_header("content-type", "text/event-stream"); s.send_header("connection", "close"); s.end_headers()
        def ev(d): s.wfile.write(f"event: {d['type']}\ndata: {json.dumps(d)}\n\n".encode()); s.wfile.flush()
        n = N[0]; N[0] += 1; ev({"type": "response.created", "response": {"id": f"r{n}"}})
        if n < len(STEPS):
            name, a = STEPS[n]
            it = {"type": "custom_tool_call", "id": f"f{n}", "call_id": f"c{n}", "name": name, "input": a, "status": "completed"} if name == "apply_patch" else \
                 {"type": "function_call", "id": f"f{n}", "call_id": f"c{n}", "name": name, "arguments": json.dumps(a)}
            ev({"type": "response.output_item.done", "output_index": 0, "item": it})
        else:
            ev({"type": "response.output_item.added", "output_index": 0, "item": {"type": "message", "id": f"m{n}", "role": "assistant", "content": []}})
            for w in ("Hello ", "from ", "Codex. ğüş 中文"): ev({"type": "response.output_text.delta", "item_id": f"m{n}", "output_index": 0, "content_index": 0, "delta": w})
            ev({"type": "response.output_item.done", "output_index": 0, "item": {"type": "message", "id": f"m{n}", "role": "assistant", "content": [{"type": "output_text", "text": "Hello from Codex. ğüş 中文"}]}})
        ev({"type": "response.completed", "response": {"id": f"r{n}", "usage": {"input_tokens": 1, "input_tokens_details": None, "output_tokens": 1, "output_tokens_details": None, "total_tokens": 2}}})
threading.Thread(target=http.server.ThreadingHTTPServer(("127.0.0.1", 8766), API).serve_forever, daemon=True).start()

t0 = time.time()
q = subprocess.Popen([LX, ROOT, "stty raw -echo; printf '\\nPOCKET-READY\\n'; cd /root; exec /opt/codex/bin/codex app-server 2>/tmp/pocket-codex.log"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open("lxrun-err.txt", "w"))
m = q.stdout.fileno()
got, buf, ready = [], b"", threading.Event()
def say(*a): print(f"{time.time() - t0:7.2f}", *a, flush=True)
def send(d): q.stdin.write(json.dumps(d, ensure_ascii=False).encode() + b"\n"); q.stdin.flush()
def read():
    global buf
    while True:
        try: b = os.read(m, 65536)
        except OSError: return
        if not b: return
        buf += b
        while b"\n" in buf:
            l, buf = buf.split(b"\n", 1)
            if not ready.is_set():
                if b"POCKET-READY" in l: ready.set(); say("ready")
                continue
            try: d = json.loads(l)
            except ValueError: say("NOT JSON", l[:200]); continue
            got.append(d); say("<-", json.dumps(d, ensure_ascii=False)[:420])
            if "id" in d and "method" in d:
                a = d["params"].get("availableDecisions"); say("ASKED", d["method"], "offers", a); send({"id": d["id"], "result": {"decision": "accept"}})
threading.Thread(target=read, daemon=True).start()
ready.wait(8); time.sleep(0.3); say('alive' if q.poll() is None else f'ENDED {q.returncode}', buf[:300])
if q.poll() is not None:
    e = subprocess.run([LX, ROOT, 'echo hi; ls /'], stdin=subprocess.PIPE, capture_output=True, text=True, timeout=20); print("plain:", e.returncode, e.stdout[:300], e.stderr[:300])
    r = subprocess.Popen([LX, ROOT, 'echo hi; stty raw -echo; echo two; /opt/codex/bin/codex --version; echo end $?; sleep 1'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    time.sleep(6); r.kill(); print("steps:", r.stdout.read()[:800]); print("files:", os.path.exists(ROOT + '/opt/codex/bin/codex'), open(ROOT + '/tmp/pocket-codex.log').read()[:500] if os.path.exists(ROOT + '/tmp/pocket-codex.log') else 'no log'); os._exit(1)
def ask(i, method, params, t=40):
    send({"id": i, "method": method, "params": params}); s = time.time()
    while time.time() - s < t:
        for d in got:
            if d.get("id") == i and "method" not in d: return d
        time.sleep(0.02)
    say("NO ANSWER", method); return {}
rules = {"approvalPolicy": "untrusted", "sandbox": "danger-full-access"}
ask(1, "initialize", {"clientInfo": {"name": "pocket_distro", "title": "Pocket Distro", "version": "1.0"}}); send({"method": "initialized"}); say("INITIALIZED")
ask(2, "account/read", {"refreshToken": False}); ask(3, "model/list", {}); ask(10, "thread/list", {"limit": 50, "sortKey": "updated_at"})
tid = ask(4, "thread/start", {"cwd": "/root/work", **rules}).get("result", {}).get("thread", {}).get("id")
def turn(i, text):
    n = sum(1 for d in got if d.get("method") == "turn/completed")
    ask(i, "turn/start", {"threadId": tid, "input": [{"type": "text", "text": text, "text_elements": []}], "approvalPolicy": "untrusted", "sandboxPolicy": {"type": "dangerFullAccess"}})
    s = time.time()
    while time.time() - s < 30 and sum(1 for d in got if d.get("method") == "turn/completed") <= n: time.sleep(0.05)
turn(5, "hello ğüş 中文 " + "x" * 50000)                             # (a long message through the terminal's buffer)
turn(6, "again")
r = ask(7, "thread/resume", {"threadId": tid, **rules})
say("RESUMED items:", [i["type"] for t in r.get("result", {}).get("thread", {}).get("turns", []) for i in t["items"]])
ask(8, "thread/unsubscribe", {"threadId": tid}); ask(9, "thread/archive", {"threadId": tid})
first = next((i for d in got if d.get("method") == "item/completed" for i in [d["params"]["item"]] if i["type"] == "userMessage"), None)
say("LONG MESSAGE WHOLE:", bool(first) and len(first["content"][0]["text"]) == 50000 + len("hello ğüş 中文 "))
asked = [d["method"] for d in got if "id" in d and "method" in d]
say("ASKED:", asked, "| made:", os.path.exists(ROOT + "/root/work/made"), "| patch:", os.path.exists(ROOT + "/root/work/hello.txt"))
q.kill(); print(open(ROOT + "/tmp/pocket-codex.log").read()[-1500:])
os._exit(0)
