#!/usr/bin/env python3
"""Interactive speed, measured as a person feels it (CI only):

  claude      Claude Code on the app's terminal (lxrun -i, 80x24), its API answered by a local
              stand-in that streams a long reply: the screen is rendered with pyte, so a typed
              key counts once it shows in the input box; then a long streamed answer: time to
              the first word, time to the last, and every pause of the screen over 0.25 s
              while words are still arriving, with keys typed during the stream
  vscode      code-server (VS Code) started in the root, its page opened in Chromium: server
              ready, workbench shown, a file opened, a typed key in the editor, the terminal
              panel answering a command; a screenshot of it

usage: sudo python3 tools/measure-ui.py DEBIAN_ROOT BUILD_DIR [claude] [vscode]
(BUILD_DIR holds lxrun-interp and lxrun-aot)
"""
import glob, importlib.util, json, os, shutil, statistics, subprocess, sys, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT, BUILD = sys.argv[1], os.path.abspath(sys.argv[2])
PARTS = set(sys.argv[3:]) or {"none"}   # (a push only checks the script; runs are dispatched with parts)
HERE = os.path.dirname(os.path.abspath(__file__))
sys.argv = [sys.argv[0], ROOT, os.path.join(BUILD, "lxrun-aot")]
spec = importlib.util.spec_from_file_location("tp", os.path.join(HERE, "test-programs.py"))
tp = importlib.util.module_from_spec(spec); spec.loader.exec_module(tp)
import pyte

OUT = {}

# ---- a stand-in for the Claude API -------------------------------------------------------------

WORDS = ("Here is a careful walk through the folder and what each part does. " * 40).split()
STREAM_GAP = 0.02                                   # seconds between streamed pieces (~50 words/s)


REQS = []


class API(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass

    def _json(self, obj, code=200):
        b = json.dumps(obj).encode()
        self.send_response(code); self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(b))); self.end_headers(); self.wfile.write(b)

    def do_GET(self): REQS.append((time.time(), "GET " + self.path)); self._json({})

    def do_POST(self):
        REQS.append((time.time(), "POST " + self.path))
        n = int(self.headers.get("content-length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}") if n else {}
        if not self.path.startswith("/v1/messages") or self.path.startswith("/v1/messages/count_tokens"):
            return self._json({"input_tokens": 10} if "count_tokens" in self.path else {})
        model = body.get("model", "claude")
        small = body.get("max_tokens", 0) and body.get("max_tokens") < 600   # (title / quota probes)
        words = WORDS[:5] if small else WORDS
        if not body.get("stream"):
            return self._json({"id": "msg_1", "type": "message", "role": "assistant", "model": model,
                               "content": [{"type": "text", "text": " ".join(words)}], "stop_reason": "end_turn",
                               "usage": {"input_tokens": 10, "output_tokens": len(words)}})
        self.send_response(200); self.send_header("content-type", "text/event-stream")
        self.send_header("cache-control", "no-cache"); self.send_header("connection", "close"); self.end_headers()
        def ev(name, data):
            self.wfile.write(f"event: {name}\ndata: {json.dumps(data)}\n\n".encode()); self.wfile.flush()
        try:
            ev("message_start", {"type": "message_start", "message": {"id": "msg_1", "type": "message", "role": "assistant", "model": model,
                 "content": [], "stop_reason": None, "usage": {"input_tokens": 10, "output_tokens": 1}}})
            ev("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
            if not small: OUT.setdefault("_stream_t0", time.time())
            for i in range(0, len(words), 2):
                ev("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": " ".join(words[i:i + 2]) + " "}})
                if not small: time.sleep(STREAM_GAP)
            if not small: OUT["_stream_t1"] = time.time()
            ev("content_block_stop", {"type": "content_block_stop", "index": 0})
            ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn"}, "usage": {"output_tokens": len(words)}})
            ev("message_stop", {"type": "message_stop"})
        except BrokenPipeError:
            pass


class Screen:
    """The terminal's bytes through pyte: what a person would see."""
    def __init__(self, t):
        self.t, self.n = t, 0
        self.s = pyte.Screen(80, 24); self.st = pyte.ByteStream(self.s)
    def text(self):
        with self.t.lock: b = bytes(self.t.out[self.n:]); self.n = len(self.t.out)
        if b: self.st.feed(b)
        return "\n".join(self.s.display)


def wait_screen(sc, pred, limit):
    t0 = time.time()
    while time.time() - t0 < limit:
        if pred(sc.text()): return time.time() - t0
        if not sc.t.alive(): return None
        time.sleep(0.005)
    return None


KEY = "sk-ant-api03-" + "x" * 80 + "AAAAtestkeyforpocket"


def claude(lx):
    OUT.pop("_stream_t0", None); OUT.pop("_stream_t1", None)
    tp.LXRUN = os.path.join(BUILD, "lxrun-" + lx)
    os.makedirs(os.path.join(ROOT, "root/work"), exist_ok=True)
    json.dump({"hasCompletedOnboarding": True, "theme": "dark", "customApiKeyResponses": {"approved": [KEY[-20:]], "rejected": []},
               "projects": {"/root/work": {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True}}},
              open(os.path.join(ROOT, "root/.claude.json"), "w"))
    env = ("ANTHROPIC_BASE_URL=http://127.0.0.1:8765", "ANTHROPIC_API_KEY=" + KEY, "DISABLE_TELEMETRY=1",
           "DISABLE_ERROR_REPORTING=1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1", "DISABLE_AUTOUPDATER=1") + tuple(os.environ.get("CLAUDE_EXTRA_ENV", "").split())
    t = tp.Term(["/usr/local/bin/claude"], env, "/root/work")
    sc = Screen(t)
    r = {"build": lx}
    r["ready_s"] = wait_screen(sc, lambda s: "for shortcuts" in s or "Try \"" in s or "to cycle)" in s, 300)
    first_lat, ft = [], ""                                    # typing the moment it is ready (what a first open feels like)
    for c in "hello there":
        ft += c; t.send(c)
        d = wait_screen(sc, lambda s, want=ft: want in s, 10)
        first_lat.append(round(d if d is not None else 10.0, 3)); time.sleep(0.15)
    r["type_first_s"] = first_lat
    for _ in ft: t.send("\x7f")
    t.settle(2.0, 60); r["start_screen"] = sc.text()[-900:]
    print(f"== claude screen after first typing ({lx}):\n" + sc.text(), flush=True)
    # typing into an idle prompt: until the typed text shows on the screen
    typed, lat = "", []
    for c in "explain this folder please":
        typed += c; t0 = time.time(); t.send(c)
        d = wait_screen(sc, lambda s, want=typed: want in s, 10)
        lat.append(d if d is not None else 10.0); time.sleep(0.15)
    r["type_idle_median_s"] = round(statistics.median(lat[1:]), 3)
    r["type_idle_max_s"] = round(max(lat), 3)
    # a long streamed answer
    t.send("\r"); t_enter = time.time()
    first = wait_screen(sc, lambda s: "walk through the folder" in s, 120)
    r["first_word_s"] = round(first, 2) if first is not None else None
    # pauses while words are still arriving, and keys typed during the stream
    pauses, last_n, last_t, during = [], t.size(), time.time(), []
    typed2 = ""
    t_end = time.time() + 120
    while time.time() < t_end:
        n = t.size(); now = time.time()
        if n != last_n:
            if now - last_t > 0.25 and "_stream_t1" not in OUT: pauses.append(round(now - last_t, 2))
            last_n, last_t = n, now
        if "_stream_t1" in OUT and now - last_t > 2.0: break
        if len(typed2) < 12 and int((now - t_enter) * 2) > len(typed2) and first is not None:
            c = "abcdefghijkl"[len(typed2)]; typed2 += c; k0 = time.time(); t.send(c)
            d = wait_screen(sc, lambda s, want=typed2: want in s, 10)
            during.append(round(d if d is not None else 10.0, 3))
        time.sleep(0.01)
    s0, s1 = OUT.get("_stream_t0"), OUT.get("_stream_t1")
    r["server_stream_s"] = round(s1 - s0, 2) if s0 and s1 else None
    r["screen_done_after_server_s"] = round(last_t - s1, 2) if s1 else None
    r["pauses_over_0_25s"] = pauses
    r["pause_total_s"] = round(sum(pauses), 2)
    r["type_during_stream_s"] = during
    r["screen"] = sc.text()[-1200:]
    t.send("\x03"); time.sleep(1); t.send("\x03")             # (a clean exit: lxrun writes its profile then)
    for _ in range(90):
        if not t.alive(): break
        time.sleep(1)
    t.close(())
    return r



# ---- the app's planned file server: static files from disk, the rest to code-server ----------

import asyncio, mimetypes, re as _re
PROXY_LOG = []
STATIC = _re.compile(r"^/(?:stable|insider)-[0-9a-f]+/static/(.+)$")


def static_file(path):
    root = os.path.join(ROOT, "opt/pocketdistro/code-server")
    p = path.split("?", 1)[0]
    m = STATIC.match(p)
    rel = None
    if m: rel = os.path.join("lib/vscode", m.group(1))
    elif p.startswith("/_static/"): rel = p[len("/_static/"):]
    if not rel: return None
    f = os.path.realpath(os.path.join(root, __import__("urllib.parse").parse.unquote(rel)))
    if not f.startswith(os.path.realpath(root) + "/") or not os.path.isfile(f): return None
    return f


async def handle(reader, writer):
    try:
        while True:
            head = await reader.readuntil(b"\r\n\r\n")
            line = head.split(b"\r\n", 1)[0].decode("latin-1")
            method, path = line.split(" ")[:2]
            f = static_file(path) if method == "GET" else None
            if f:
                body = open(f, "rb").read()
                ct = mimetypes.guess_type(f)[0] or "application/octet-stream"
                if f.endswith(".js"): ct = "application/javascript"
                writer.write(f"HTTP/1.1 200 OK\r\nContent-Type: {ct}\r\nContent-Length: {len(body)}\r\nCache-Control: public, max-age=31536000\r\n\r\n".encode() + body)
                await writer.drain()
                PROXY_LOG.append(("disk", path[:90], len(body)))
                continue
            PROXY_LOG.append(("node", path[:90], 0))
            upgrade = b"upgrade:" in head.lower()
            if not upgrade:
                head = _re.sub(rb"(?im)^connection:[^\r\n]*\r\n", b"", head).replace(b"\r\n\r\n", b"\r\nConnection: close\r\n\r\n", 1)
            r2, w2 = await asyncio.open_connection("127.0.0.1", 8080)
            w2.write(head); await w2.drain()
            async def pipe(a, b):
                try:
                    while True:
                        d = await a.read(65536)
                        if not d: break
                        b.write(d); await b.drain()
                except Exception: pass
                try: b.close()
                except Exception: pass
            await asyncio.gather(pipe(reader, w2), pipe(r2, writer))
            return
    except Exception:
        pass
    try: writer.close()
    except Exception: pass


def start_proxy():
    loop = asyncio.new_event_loop()
    async def run():
        srv = await asyncio.start_server(handle, "127.0.0.1", 8081)
        async with srv: await srv.serve_forever()
    threading.Thread(target=lambda: loop.run_until_complete(run()), daemon=True).start()

# ---- VS Code (code-server) -------------------------------------------------------------------

CS_URL = "https://github.com/coder/code-server/releases/download/v4.151.0/code-server-4.151.0-linux-arm64.tar.gz"
CS_SHA = "c63a93feaf4f902ca3af7a0ce784777d0a0abbcfcf29376a722406696b75b4ef"


def http_ok(url):
    try:
        with urllib.request.urlopen(url, timeout=2) as r: return r.status < 500
    except Exception:
        return False


def vscode_setup():
    opt = os.path.join(ROOT, "opt/pocketdistro/code-server")
    if not os.path.exists(opt):
        f = tp.fetch(CS_URL, CS_SHA)
        x = os.path.join(ROOT, "opt/pocketdistro/cs-x"); os.makedirs(x, exist_ok=True)
        subprocess.run(["tar", "-xzf", f, "-C", x], check=True)
        shutil.move(os.path.join(x, os.listdir(x)[0]), opt); shutil.rmtree(x)
    os.makedirs(os.path.join(ROOT, "root/work"), exist_ok=True)
    open(os.path.join(ROOT, "root/work/hello.py"), "w").write("def greet(name):\n    return 'hi ' + name\n\nprint(greet('pocket'))\n")


def vscode(lx, port=8080):
    r = {"build": lx, "port": port}
    PROXY_LOG.clear()
    vscode_setup()
    log = open(f"vscode-{lx}.log", "w")
    t0 = time.time()
    p = subprocess.Popen([os.path.join(BUILD, "lxrun-" + lx), "-e", "HOME=/root", "-e", "LANG=C.UTF-8", "-C", "/root/work", ROOT, "/bin/sh", "-c",
                          ("VSCODE_CLI=1 " if "vscli" in PARTS else "") + "exec /opt/pocketdistro/code-server/bin/code-server --auth none --bind-addr 127.0.0.1:8080 "
                          "--disable-telemetry --disable-update-check --disable-workspace-trust /root/work"],
                         stdout=log, stderr=subprocess.STDOUT)
    while time.time() - t0 < 600 and p.poll() is None and not http_ok("http://127.0.0.1:8080/healthz"): time.sleep(0.2)
    r["server_ready_s"] = round(time.time() - t0, 1) if http_ok("http://127.0.0.1:8080/healthz") else None
    r["vscli"] = "vscli" in PARTS
    if r["server_ready_s"] is None:
        p.kill(); log.close(); r["log"] = open(f"vscode-{lx}.log").read()[-2000:]; return r
    from playwright.sync_api import sync_playwright
    with sync_playwright() as pw:
        b = pw.chromium.launch()
        pg = b.new_page(viewport={"width": 1366, "height": 900})
        t1 = time.time()
        pg.goto(f"http://127.0.0.1:{port}/?folder=/root/work", timeout=600000)
        try:
            pg.wait_for_selector(".monaco-workbench", timeout=600000)
            pg.wait_for_selector(".explorer-folders-view .monaco-list-row", timeout=600000)
            r["workbench_s"] = round(time.time() - t1, 1)
            t2 = time.time()
            pg.locator(".explorer-folders-view .monaco-list-row", has_text="hello.py").first.click()
            pg.wait_for_selector(".monaco-editor .view-lines:has-text('greet')", timeout=300000)
            r["open_file_s"] = round(time.time() - t2, 2)
            pg.click(".monaco-editor .view-lines"); pg.keyboard.press("Control+End")
            lat = []
            for i, c in enumerate("# typed in pocket distro"):
                k0 = time.time(); pg.keyboard.type(c)
                lat.append(time.time() - k0)
            pg.wait_for_selector(".monaco-editor .view-lines:has-text('pocket distro')", timeout=60000)
            r["editor_key_s"] = round(statistics.median(lat), 3)
            t3 = time.time()
            pg.keyboard.press("Control+Backquote")
            pg.wait_for_selector(".terminal-wrapper .xterm", timeout=300000)
            r["terminal_open_s"] = round(time.time() - t3, 1)
            time.sleep(2)
            t4 = time.time()
            pg.keyboard.type("echo pocket-$((6*7))\n")
            pg.wait_for_function("() => document.querySelector('.terminal-wrapper .xterm') && "
                                 "[...document.querySelectorAll('.terminal-wrapper .xterm-rows > div')].some(d => d.textContent.includes('pocket-42'))",
                                 timeout=120000)
            r["terminal_cmd_s"] = round(time.time() - t4, 2)
        except Exception as e:
            r["error"] = str(e)[:400]
        pg.screenshot(path=f"vscode-{lx}-{port}.png")
        b.close()
    p.terminate()
    try: p.wait(60)
    except Exception: p.kill(); p.wait()
    log.close()
    full = open(f"vscode-{lx}.log").read()
    r["shell_env_timeouts"] = full.count("Unable to resolve your shell environment")
    r["log"] = full[-800:]
    if port == 8081:
        disk = [x for x in PROXY_LOG if x[0] == "disk"]; node = [x for x in PROXY_LOG if x[0] == "node"]
        r["from_disk"] = len(disk); r["disk_bytes"] = sum(x[2] for x in disk); r["to_node"] = len(node)
        r["node_paths"] = sorted(set(x[1] for x in node))[:40]
    return r



# ---- Claude Code and Codex extensions inside VS Code ------------------------------------------

def any_frame_has(pg, text):
    for f in pg.frames:
        try:
            if text in (f.evaluate("() => document.body ? document.body.innerText : ''") or ""): return True
        except Exception: pass
    return False


def frame_texts(pg):
    out = []
    for f in pg.frames:
        try:
            t = f.evaluate("() => document.body ? document.body.innerText : ''") or ""
            if t.strip(): out.append(f.url[:80] + " :: " + t.strip()[:600].replace("\n", " / "))
        except Exception: pass
    return out


def command(pg, name):
    pg.keyboard.press("F1"); time.sleep(1.0)
    pg.keyboard.type(name); time.sleep(2.0)
    pg.keyboard.press("Enter")


def extensions(lx):
    r = {"build": lx, "noet": "noet" in PARTS}
    if "noet" in PARTS: os.environ["AOI_NO_ET"] = "1"
    vscode_setup()
    cs = "/opt/pocketdistro/code-server/bin/code-server"
    env = ["-e", "HOME=/root", "-e", "LANG=C.UTF-8"]
    for ext in ("anthropic.claude-code", "openai.chatgpt"):
        ed = os.path.join(ROOT, "root/.local/share/code-server/extensions")
        if os.path.isdir(ed) and any(d.lower().startswith(ext) for d in os.listdir(ed)): continue
        t0 = time.time()
        q = subprocess.run([os.path.join(BUILD, "lxrun-" + lx)] + env + ["-C", "/root", ROOT, "/bin/sh", cs, "--install-extension", ext],
                           capture_output=True, text=True, timeout=1800)
        r["install_" + ext] = {"s": round(time.time() - t0, 1), "rc": q.returncode, "out": (q.stdout + q.stderr)[-400:]}
        print("   install", ext, r["install_" + ext], flush=True)
    json.dump({"hasCompletedOnboarding": True, "theme": "dark", "customApiKeyResponses": {"approved": [KEY[-20:]], "rejected": []},
               "projects": {"/root/work": {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True}}},
              open(os.path.join(ROOT, "root/.claude.json"), "w"))
    ud = os.path.join(ROOT, "root/.local/share/code-server/User"); os.makedirs(ud, exist_ok=True)
    json.dump({"workbench.colorTheme": "Default Dark Modern", "chat.disableAIFeatures": True, "telemetry.telemetryLevel": "off",
               "workbench.startupEditor": "none", "workbench.secondarySideBar.defaultVisibility": "hidden", "editor.minimap.enabled": False,
               "security.workspace.trust.enabled": False, "extensions.autoCheckUpdates": False, "update.mode": "none"},
              open(os.path.join(ud, "settings.json"), "w"), indent=1)
    log = open(f"ext-{lx}.log", "w")
    t0 = time.time()
    p = subprocess.Popen([os.path.join(BUILD, "lxrun-" + lx)] + env + [
                          "-e", "ANTHROPIC_BASE_URL=http://127.0.0.1:8765", "-e", "ANTHROPIC_API_KEY=" + KEY,
                          "-e", "DISABLE_TELEMETRY=1", "-e", "DISABLE_AUTOUPDATER=1", "-e", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1",
                          "-C", "/root/work", ROOT, "/bin/sh", "-c",
                          "exec " + cs + " --auth none --bind-addr 127.0.0.1:8080 --disable-telemetry --disable-update-check --disable-workspace-trust /root/work"],
                         stdout=log, stderr=subprocess.STDOUT)
    while time.time() - t0 < 600 and p.poll() is None and not http_ok("http://127.0.0.1:8080/healthz"): time.sleep(0.2)
    from playwright.sync_api import sync_playwright
    with sync_playwright() as pw:
        b = pw.chromium.launch()
        pg = b.new_page(viewport={"width": 1366, "height": 900})
        try:
            pg.goto("http://127.0.0.1:8080/?folder=/root/work", timeout=600000)
            pg.wait_for_selector(".explorer-folders-view .monaco-list-row", timeout=600000)
            r["workbench_s"] = round(time.time() - t0, 1)
            time.sleep(20)
            pg.screenshot(path=f"ext-{lx}-1-workbench.png")
            t1 = time.time()
            command(pg, "Claude Code: Open in New Tab")
            ok = False
            while time.time() - t1 < 300:
                if any_frame_has(pg, "Claude") and any(f.query_selector("textarea, [contenteditable]") for f in pg.frames if f != pg.main_frame):
                    ok = True; break
                time.sleep(2)
            r["claude_panel_s"] = round(time.time() - t1, 1) if ok else None
            time.sleep(5)
            pg.screenshot(path=f"ext-{lx}-2-claude.png")
            if ok:
                box = None
                for f in pg.frames:
                    if f == pg.main_frame: continue
                    try:
                        box = f.query_selector("textarea, [contenteditable]")
                        if box: break
                    except Exception: pass
                box.click(); box.type("explain this folder please"); box.press("Enter")
                t2 = time.time(); got = False
                while time.time() - t2 < 300:
                    if any_frame_has(pg, "walk through the folder"): got = True; break
                    time.sleep(1)
                r["claude_answer_s"] = round(time.time() - t2, 1) if got else None
                time.sleep(8)
                pg.screenshot(path=f"ext-{lx}-3-claude-answer.png")
            r["frames_claude"] = frame_texts(pg)[:6]
            command(pg, "Codex: Open Codex Sidebar")
            t5 = time.time()
            while time.time() - t5 < 600 and not any_frame_has(pg, "Sign in"): time.sleep(3)
            r["codex_panel_s"] = round(time.time() - t5, 1)
            pg.screenshot(path=f"ext-{lx}-4-codex.png")
            r["frames_codex"] = frame_texts(pg)[:6]
        except Exception as e:
            r["error"] = str(e)[:400]
            pg.screenshot(path=f"ext-{lx}-err.png")
        b.close()
    p.terminate()                                              # (lxrun writes its profile on SIGTERM)
    try: p.wait(120)
    except Exception: p.kill(); p.wait()
    log.close()
    r["log"] = open(f"ext-{lx}.log").read()[-1500:]
    print("   logs:", subprocess.run(f"find {ROOT}/root/.local/share/code-server/logs -type f | head -30; tail -c 3000 $(find {ROOT}/root/.local/share/code-server/logs -name 'remoteexthost.log' | head -1)",
                                   shell=True, capture_output=True, text=True).stdout[-4000:], flush=True)
    exthost = subprocess.run(f"find {ROOT}/root/.local/share/code-server/logs -name '*.log' | xargs grep -ihE 'error|fail|claude|codex' | tail -40",
                             shell=True, capture_output=True, text=True).stdout
    r["exthost"] = exthost[-4000:]
    return r



# ---- Claude Code tables trained on use (typing, a streamed answer), not only on its start ------

def sh(cmd, **k):
    print("   $", cmd[:160], flush=True)
    return subprocess.run(cmd, shell=True, **k)


def _close_gently(self, keys=("\x03", "\x03", "\x04")):
    for k in keys:
        if not self.alive(): break
        self.send(k); time.sleep(1)
    if self.alive():
        self.p.terminate()                                     # (lxrun writes its profile on SIGTERM)
        try: self.p.wait(30)
        except Exception: self.p.kill()
    try: self.p.wait(10)
    except Exception: pass


def train():
    tp.Term.close = _close_gently
    r = {}
    real = os.path.realpath(os.path.join(ROOT, "usr/local/bin/claude"))
    if not real.startswith(ROOT): real = os.path.join(ROOT, real.lstrip("/"))
    r["binary"] = real[len(ROOT):]
    prof = os.path.abspath("build/train/prof"); os.makedirs(prof, exist_ok=True)
    # what the app's tables train on today: its start and short commands
    exe = elf_of("claude")                                    # (/usr/local/bin/claude is Programs' wrapper script)
    if exe: real = exe; r["binary"] = exe[len(ROOT):]
    for k, args in enumerate(["--version", "--help", "-p hi", "doctor", "-p hi"]):
        q = sh(f"LXRUN_PROF={prof}/start{k}.prof timeout 900 {BUILD}/lxrun-interp -e HOME=/root -e DISABLE_AUTOUPDATER=1 "
               f"-e ANTHROPIC_BASE_URL=http://127.0.0.1:8765 -e ANTHROPIC_API_KEY={KEY} -C /root/work {ROOT} /bin/sh -c 'exec /usr/local/bin/claude {args}' < /dev/null 2>&1 | tail -3", capture_output=True, text=True)
        print("     ->", q.stdout.strip().replace("\n", " | ")[:300], "| prof:", os.path.exists(f"{prof}/start{k}.prof"), flush=True)
    # use: the UI test's session (typing into the prompt, a long streamed answer, typing during it), three times
    for k in range(3):
        os.environ["LXRUN_PROF"] = f"{prof}/use{k}.prof"
        try: claude("interp")
        except Exception as e: print("   training run failed:", e, flush=True)
        os.environ.pop("LXRUN_PROF", None)
    r["profiles"] = sorted(os.listdir(prof))
    sh("cc -O2 -Wall -o build/aotgen tools/aotgen.c")
    core = subprocess.run("sed -n 's/^CORE *:= //p' Makefile", shell=True, capture_output=True, text=True).stdout.strip()
    base = [f for f in glob.glob("build/pt/o/*.o") if "prog_claude" not in os.path.basename(f) and not os.path.basename(f).startswith("aot_prog_claude")]
    for cover in ("0.90", "0.97"):
        tag = cover[2:]
        d = f"build/train/{tag}"; shutil.rmtree(d, ignore_errors=True); os.makedirs(d + "/ranges"); os.makedirs(d + "/o")
        sh(f"python3 tests/linux/prof_funcs.py {ROOT} {cover} {d}/ranges {prof}/*.prof > /dev/null 2>&1")
        ranges = os.path.join(d, "ranges", os.path.basename(real) + ".ranges")
        if not os.path.exists(ranges):
            r["cover" + tag] = "no ranges: " + ",".join(os.listdir(d + "/ranges"))[:300]; continue
        names = []
        for seg in range(6):
            n = f"aot_prog_claude_t{tag}_s{seg}"
            q = sh(f"AOTGEN_SEGMENT={seg} build/aotgen {real} {n[4:]} {d}/{n}.c {ranges} > {d}/gen{seg}.log 2>&1")
            if q.returncode != 0: continue
            if sh(f"cc -Os -g0 -w -std=gnu11 -Icore -DAOI_AOT -c {d}/{n}.c -o {d}/o/{n}.o").returncode == 0: names.append(n)
        zipped = sum(len(__import__("gzip").compress(open(o, "rb").read(), 9)) for o in glob.glob(d + "/o/*.o"))
        # the table file: every library's table, the new Claude ones instead of the start-only ones
        with open(f"{d}/table.c", "w") as t:
            t.write('#ifdef AOI_AOT\n#include "aot.h"\n')
            syms = [os.path.basename(f)[:-2] for f in base] + [n for n in names]
            for sname in syms: t.write(f"extern const struct aoi_aot_lib {sname};\n")
            t.write("const struct aoi_aot_lib *const aoi_aot_libs[] = {" + "".join(f" &{x}," for x in syms) + " 0 };\n#endif\n")
        objs = " ".join(base + glob.glob(d + "/o/*.o"))
        ok = sh(f"cc -O2 -g -std=c11 -Icore -DAOI_AOT -o {BUILD}/lxrun-t{tag} tools/lxrun.c {core} {objs} {d}/table.c -lm -lpthread").returncode == 0
        r["cover" + tag] = {"tables": names, "zipped_kib": zipped // 1024, "built": ok}
        print("   cover", cover, r["cover" + tag], flush=True)
    return r



# ---- code-server's Node trained on opening VS Code, as Claude Code's tables are -------------

def build_tables(binary_rel, prefix, profs, covers=("0.90", "0.97")):
    """Tables for one binary from profiles; an lxrun per coverage with today's tables plus these."""
    out = {}
    real = os.path.join(ROOT, binary_rel.lstrip("/"))
    sh("cc -O2 -Wall -o build/aotgen tools/aotgen.c")
    core = subprocess.run("sed -n 's/^CORE *:= //p' Makefile", shell=True, capture_output=True, text=True).stdout.strip()
    base = glob.glob("build/pt/o/*.o")
    for cover in covers:
        tag = cover[2:]
        d = f"build/{prefix}/{tag}"; shutil.rmtree(d, ignore_errors=True); os.makedirs(d + "/ranges"); os.makedirs(d + "/o")
        sh(f"python3 tests/linux/prof_funcs.py {ROOT} {cover} {d}/ranges {' '.join(profs)} > /dev/null 2>&1")
        ranges = os.path.join(d, "ranges", os.path.basename(real) + ".ranges")
        if not os.path.exists(ranges):
            out[tag] = "no ranges: " + ",".join(os.listdir(d + "/ranges"))[:300]; continue
        names = []
        for seg in range(6):
            n = f"aot_{prefix}_t{tag}_s{seg}"
            if sh(f"AOTGEN_SEGMENT={seg} build/aotgen {real} {n[4:]} {d}/{n}.c {ranges} > {d}/gen{seg}.log 2>&1").returncode != 0:
                print("     aotgen:", open(f"{d}/gen{seg}.log", errors="replace").read()[-300:].replace("\n", " | "), flush=True); continue
            if sh(f"cc -Os -g0 -w -std=gnu11 -Icore -DAOI_AOT -c {d}/{n}.c -o {d}/o/{n}.o").returncode == 0: names.append(n)
        zipped = sum(len(__import__("gzip").compress(open(o, "rb").read(), 9)) for o in glob.glob(d + "/o/*.o"))
        syms = [os.path.basename(f)[:-2] for f in base] + names
        with open(f"{d}/table.c", "w") as t:
            t.write('#ifdef AOI_AOT\n#include "aot.h"\n')
            for x in syms: t.write(f"extern const struct aoi_aot_lib {x};\n")
            t.write("const struct aoi_aot_lib *const aoi_aot_libs[] = {" + "".join(f" &{x}," for x in syms) + " 0 };\n#endif\n")
        ok = sh(f"cc -O2 -g -std=c11 -Icore -DAOI_AOT -o {BUILD}/lxrun-{prefix}{tag} tools/lxrun.c {core} {' '.join(base + glob.glob(d + '/o/*.o'))} {d}/table.c -lm -lpthread").returncode == 0
        out[tag] = {"tables": names, "zipped_kib": zipped // 1024, "built": ok}
        print("   ", prefix, cover, out[tag], flush=True)
    return out


def native_ext_install():
    """The app's own extension install (Programs.swift VSCodeExtensions), replayed."""
    vscode_setup()
    import zipfile
    gdir = "/root/.local/share/code-server/extensions"; hdir = ROOT + gdir; os.makedirs(hdir, exist_ok=True)
    lst = []
    for ext in ("openai.chatgpt", "anthropic.claude-code"):
        ns, nm = ext.split(".")
        meta = None
        for path in (f"{ns}/{nm}/linux-arm64/latest", f"{ns}/{nm}/latest"):
            try: meta = json.load(urllib.request.urlopen("https://open-vsx.org/api/" + path, timeout=60)); break
            except Exception: pass
        t0 = time.time(); urllib.request.urlretrieve(meta["files"]["download"], "/tmp/e.vsix"); t1 = time.time()
        plat = meta.get("targetPlatform"); plat = None if plat in (None, "", "universal") else plat
        folder = f"{ext}-{meta['version']}" + (f"-{plat}" if plat else "")
        shutil.rmtree("/tmp/ex", ignore_errors=True); zipfile.ZipFile("/tmp/e.vsix").extractall("/tmp/ex")
        shutil.rmtree(os.path.join(hdir, folder), ignore_errors=True); shutil.move("/tmp/ex/extension", os.path.join(hdir, folder))
        for dp, _, fs in os.walk(os.path.join(hdir, folder, "bin")):
            for f in fs: os.chmod(os.path.join(dp, f), 0o755)
        lst.append({"identifier": {"id": ext}, "version": meta["version"], "location": {"$mid": 1, "path": gdir + "/" + folder, "scheme": "file"},
                    "relativeLocation": folder, "metadata": {"installedTimestamp": int(time.time() * 1000), "source": "gallery", "targetPlatform": plat or "undefined",
                    "pinned": False, "isApplicationScoped": False, "isMachineScoped": False, "isBuiltin": False, "preRelease": False, "updated": False, "private": False}})
        print(f"== native-style install {ext} {meta['version']} {plat}: download {t1 - t0:.0f} s, unpack {time.time() - t1:.0f} s (python, on the runner)", flush=True)
    json.dump(lst, open(os.path.join(hdir, "extensions.json"), "w"))


def train_vscode():
    prof = os.path.abspath("build/cstrain/prof"); os.makedirs(prof, exist_ok=True)
    for k in range(2):
        os.environ["LXRUN_PROF"] = f"{prof}/open{k}.prof"
        try: vscode("interp")
        except Exception as e: print("   training run failed:", e, flush=True)
        os.environ.pop("LXRUN_PROF", None)
    profs = glob.glob(prof + "/*.prof")
    print("   profiles:", [(os.path.basename(f), os.path.getsize(f)) for f in profs], flush=True)
    return build_tables("/opt/pocketdistro/code-server/lib/node", "cs", profs)


# ---- other web programs for the desktop: install, start, first page in Chromium -------------

def web_app(name, setup, start, port, selector, lx="aot", wait=900):
    r = {"name": name}
    t0 = time.time()
    q = subprocess.run([os.path.join(BUILD, "lxrun-" + lx), "-e", "HOME=/root", "-e", "LANG=C.UTF-8", "-e", "DEBIAN_FRONTEND=noninteractive",
                        "-C", "/root", ROOT, "/bin/sh", "-c", setup], capture_output=True, text=True, timeout=3600)
    r["install_s"] = round(time.time() - t0, 1); r["install_rc"] = q.returncode; r["install_tail"] = (q.stdout + q.stderr)[-500:]
    log = open(f"app-{name}.log", "w")
    t0 = time.time()
    p = subprocess.Popen([os.path.join(BUILD, "lxrun-" + lx), "-e", "HOME=/root", "-e", "LANG=C.UTF-8", "-C", "/root", ROOT, "/bin/sh", "-c", start],
                         stdout=log, stderr=subprocess.STDOUT)
    while time.time() - t0 < wait and p.poll() is None and not http_ok(f"http://127.0.0.1:{port}/"): time.sleep(0.5)
    r["server_s"] = round(time.time() - t0, 1) if http_ok(f"http://127.0.0.1:{port}/") else None
    if r["server_s"] is not None:
        from playwright.sync_api import sync_playwright
        with sync_playwright() as pw:
            b = pw.chromium.launch(); pg = b.new_page(viewport={"width": 1180, "height": 820})
            t1 = time.time()
            try:
                pg.goto(f"http://127.0.0.1:{port}/", timeout=600000)
                pg.wait_for_selector(selector, timeout=600000)
                r["page_s"] = round(time.time() - t1, 1)
                time.sleep(5)
            except Exception as e:
                r["error"] = str(e)[:300]
            pg.screenshot(path=f"app-{name}.png"); b.close()
    p.terminate()
    try: p.wait(30)
    except Exception: p.kill()
    log.close(); lg = open(f"app-{name}.log", errors="replace").read(); r["log_head"] = lg[:1500]; r["log"] = lg[-600:]
    return r


def apps():
    out = {}
    out["filebrowser"] = web_app("filebrowser",
        "cd /tmp && curl -fsSL -o fb.tgz https://github.com/filebrowser/filebrowser/releases/latest/download/linux-arm64-filebrowser.tar.gz && "
        "tar -xzf fb.tgz filebrowser && mv filebrowser /usr/local/bin/ && /usr/local/bin/filebrowser version",
        "exec /usr/local/bin/filebrowser -r /root -p 8090 -a 127.0.0.1 --noauth -d /root/.filebrowser.db", 8090, "#app, .breadcrumbs, #listing")
    if "marimo" in PARTS:
        out["marimo"] = web_app("marimo",
            "apt-get update -qq && apt-get install -y -qq python3-pip python3-venv > /dev/null && python3 -m venv /opt/mo && "
            "/opt/mo/bin/pip install -q marimo && /opt/mo/bin/marimo --version",
            "exec /opt/mo/bin/marimo edit --headless --host 127.0.0.1 --port 2718 --no-token /root",
            2718, "#root, [data-testid], .marimo, body > div", wait=1800)
    if "jupyter" not in PARTS: return out
    out["jupyterlab"] = web_app("jupyterlab",
        "apt-get update -qq && apt-get install -y -qq python3-pip python3-venv > /dev/null && python3 -m venv /opt/jl && "
        "/opt/jl/bin/pip install -q jupyterlab && /opt/jl/bin/jupyter lab --version",
        "exec /opt/jl/bin/jupyter lab --no-browser --allow-root --ip 127.0.0.1 --port 8888 --IdentityProvider.token= --ServerApp.password= /root",
        8888, ".jp-LabShell, #jp-main-dock-panel", wait=1800)
    return out



# ---- a light X desktop: Xvnc + a small window manager + xterm, shown through VNC ------------

def lx(cmd, timeout=1800, build="aot"):
    t0 = time.time()
    q = subprocess.run([os.path.join(BUILD, "lxrun-" + build), "-e", "HOME=/root", "-e", "DEBIAN_FRONTEND=noninteractive", ROOT, "/bin/sh", "-c", cmd],
                       capture_output=True, text=True, timeout=timeout)
    return round(time.time() - t0, 1), q.returncode, (q.stdout + q.stderr)


XAPPS = [  # (packages, command, a word of its window's title)
    ("python3-tk", "python3 -c \"import tkinter as t; r=t.Tk(); r.title('PocketTk'); t.Label(r, text='hello').pack(); r.mainloop()\"", "PocketTk"),
    ("mousepad", "mousepad", "Mousepad"),
    ("geany", "geany", "Geany"),
    ("pcmanfm", "pcmanfm /root", "root"),
    ("gimp", "gimp", "GIMP"),
    ("libreoffice-writer libreoffice-gtk3", "libreoffice --writer", "LibreOffice"),
    ("firefox-esr", "firefox-esr about:blank", "Firefox"),
]
XAPPS2 = [  # light, quick ones for learning and making things
    ("thonny", "thonny", "Thonny"),
    ("idle", "idle", "IDLE"),
    ("python3-matplotlib python3-tk", "python3 -c \"import matplotlib; matplotlib.use('TkAgg'); import matplotlib.pyplot as p; p.plot([1,4,2,5]); p.show()\"", "Figure"),
    ("gnumeric", "gnumeric", "Gnumeric"),
    ("abiword", "abiword", "AbiWord"),
    ("sgt-puzzles", "for g in /usr/games/sgt-mines /usr/games/mines; do [ -x $g ] && exec $g; done", "Mines"),
    ("xaos", "xaos", "XaoS"),
]
XAPPS4 = [  # working tools
    ("filezilla", "filezilla", "FileZilla"),
    ("meld", "meld", "Meld"),
    ("qalculate-gtk", "qalculate-gtk", "Qalculate"),
    ("wxmaxima", "wxmaxima", "wxMaxima"),
    ("librecad", "librecad", "LibreCAD"),
    ("ghex", "ghex", "GHex"),
    ("dia", "dia", "Dia"),
    ("xdot graphviz", "printf 'digraph{a->b;b->c;a->c}' > /tmp/g.dot && xdot /tmp/g.dot", "xdot"),
]
XAPPS3 = [  # tools
    ("mtpaint", "mtpaint", "mtPaint"),
    ("galculator", "galculator", "galculator"),
    ("featherpad", "featherpad", "FeatherPad"),
    ("dillo", "dillo", "Dillo"),
    ("netsurf-gtk", "netsurf-gtk3 || netsurf-gtk || netsurf", "NetSurf"),
    ("git gitk", "mkdir -p /tmp/g && cd /tmp/g && git init -q && git -c user.name=a -c user.email=a@b commit -q --allow-empty -m first && gitk", "gitk"),
    ("sqlitebrowser", "sqlitebrowser", "DB Browser"),
]


def xwin():
    """One Linux program per Pocket window: its own X server, matchbox keeping it full size, noVNC."""
    pk = "tigervnc-standalone-server x11-utils matchbox-window-manager jwm xdotool novnc python3-websockify fonts-dejavu-core python3-tk mtpaint xterm"
    du = "du -sm /usr /etc /var 2>/dev/null | awk '{s+=$1} END {print s}'"
    b = lx(du, 600)[2].split()
    dt, rc, o = lx(f"apt-get update -qq && apt-get install -y -qq --no-install-recommends {pk} > /tmp/xw.log 2>&1; echo rc=$?", 3600)
    a = lx(du, 600)[2].split()
    try: mib = int(a[-1]) - int(b[-1])
    except Exception: mib = None
    print(f"== xwin install: {dt} s {o.strip()[-10:]} +{mib} MiB (base without the two test programs is smaller)", flush=True)
    apps = {"tk": ("python3 -c \"import tkinter as t; r=t.Tk(); r.title('PocketTk'); t.Text(r).pack(fill='both', expand=1); r.mainloop()\"", "PocketTk"),
            "tktext": ("python3 /root/tktext.py", "PocketTk"),
            "tknoim": ("python3 -c \"import tkinter as t; r=t.Tk(); r.tk.call('tk','useinputmethods','0'); r.title('PocketTk'); x=t.Text(r); x.pack(fill='both', expand=1); x.focus_force(); r.mainloop()\"", "PocketTk"),
            "tkentry": ("python3 -c \"import tkinter as t; r=t.Tk(); r.title('PocketTk'); e=t.Entry(r); e.pack(fill='x'); e.focus_set(); r.bind_all('<Key>', lambda ev: print('KEY', ev.keysym, flush=True)); r.mainloop()\"", "PocketTk"),
            "xterm": ("xterm -T PocketXterm", "PocketXterm")}
    jwmrc = ('<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group>'
             '<Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel></JWM>')
    open(os.path.join(ROOT, "root/.pocket-jwmrc"), "w").write(jwmrc)
    open(os.path.join(ROOT, "root/tktext.py"), "w").write(
        "import tkinter as t, sys\n"
        "r = t.Tk(); r.title('PocketTk')\n"
        "x = t.Text(r); x.pack(fill='both', expand=1); x.insert('1.0', 'preset text\\n'); x.focus_set()\n"
        "print('TK', r.tk.call('info', 'patchlevel'), r.tk.call('tk', 'windowingsystem'), flush=True)\n"
        "def rep():\n"
        "    print('GET', repr(x.get('1.0', 'end')[:60]), 'BBOX', x.bbox('1.0'), 'DLINE', x.dlineinfo('1.0'), 'FOCUS', r.focus_get(), 'MAPPED', x.winfo_ismapped(), x.winfo_width(), x.winfo_height(), flush=True)\n"
        "    r.after(3000, rep)\n"
        "r.after(1500, rep)\n"
        "r.mainloop()\n")
    wmcmds = {"jwm": "jwm -f /root/.pocket-jwmrc"}
    only = [n for n in apps if n in PARTS]
    for (name, (cmd, title)), wmname in [(x, w) for x in apps.items() for w in wmcmds if not only or x[0] in only]:
        r = {"wm": wmname}
        qcmd = cmd.replace("'", "'\\''")
        script = ("t0=$(date +%s.%N); st() { echo \"T $1 $(awk \"BEGIN{print $(date +%s.%N) - $t0}\")\"; }; "
                  "rm -rf /tmp/.X2-lock /tmp/.X11-unix/X2; "
                  "Xtigervnc :2 -geometry 800x1000 -depth 24 -SecurityTypes None -localhost -rfbport 5902 -AlwaysShared > /tmp/xvnc.log 2>&1 & "
                  "websockify --web /usr/share/novnc 6082 localhost:5902 > /tmp/ws.log 2>&1 & "
                  "for i in $(seq 600); do xdpyinfo -display :2 > /dev/null 2>&1 && break; sleep 0.2; done; st xserver; "
                  f"DISPLAY=:2 {wmcmds[wmname]} > /tmp/wm.log 2>&1 & sleep 1; st wm; "
                  f"DISPLAY=:2 sh -c '{qcmd}' > /tmp/app.log 2>&1 & "
                  f"for i in $(seq 900); do xwininfo -display :2 -root -tree 2>/dev/null | grep -qi '{title}' && break; sleep 0.2; done; st window; "
                  "while true; do sleep 3; echo \"G $(DISPLAY=:2 xdotool getactivewindow getwindowname getwindowgeometry 2>/dev/null | tr '\\n' ' ') F $(DISPLAY=:2 xdotool getwindowfocus getwindowname 2>/dev/null) S $(xdpyinfo -display :2 | awk '/dimensions/{print $2}')\"; done")
        log = open(f"app-xwin-{name}-{wmname}.log", "w")
        p = subprocess.Popen([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", ROOT, "/bin/sh", "-c", script], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        t0 = time.time(); lines = []
        def rd():
            for ln in p.stdout: lines.append(ln); log.write(ln); log.flush()
        threading.Thread(target=rd, daemon=True).start()
        while time.time() - t0 < 300 and not any(l.startswith("T window") for l in lines) and p.poll() is None: time.sleep(0.5)
        for l in list(lines):
            if l.startswith("T "): k, v = l.split()[1:3]; r[k + "_s"] = float(v)
        try:
            from playwright.sync_api import sync_playwright
            with sync_playwright() as pw:
                br = pw.chromium.launch(); pg = br.new_page(viewport={"width": 800, "height": 1000})
                t1 = time.time()
                pg.goto("http://127.0.0.1:6082/vnc.html?autoconnect=true&resize=remote&reconnect=true", timeout=120000)
                pg.wait_for_function("() => { const c = document.querySelector('#noVNC_container canvas'); return c && c.width > 100 && !/Disconnected|Connecting/.test(document.title); }", timeout=120000)
                r["novnc_s"] = round(time.time() - t1, 2)
                time.sleep(4); pg.screenshot(path=f"app-xwin-{name}-{wmname}-1.png")
                r["geometry_1"] = next((l.strip() for l in reversed(lines) if l.startswith("G ")), None)
                pg.mouse.click(300, 300); pg.keyboard.type("hello from pocket"); time.sleep(3)
                pg.screenshot(path=f"app-xwin-{name}-{wmname}-2-typed.png")
                subprocess.run([os.path.join(BUILD, "lxrun-aot"), ROOT, "/bin/sh", "-c", "DISPLAY=:2 xdotool type --delay 50 ' direct-x'"], capture_output=True, timeout=60); time.sleep(3)
                pg.screenshot(path=f"app-xwin-{name}-{wmname}-2b-direct.png")
                try: r["applog"] = open(os.path.join(ROOT, "tmp/app.log"), errors="replace").read()[-500:]
                except Exception as e: r["applog"] = str(e)
                r["windows"] = subprocess.run([os.path.join(BUILD, "lxrun-aot"), ROOT, "/bin/sh", "-c", "xwininfo -display :2 -root -tree | grep '\"' | head -12"], capture_output=True, text=True, timeout=60).stdout[-600:]
                r["focus_after_click"] = next((l.strip() for l in reversed(lines) if l.startswith("G ")), None)
                pg.set_viewport_size({"width": 1100, "height": 700}); time.sleep(8)   # the Pocket window resized
                pg.screenshot(path=f"app-xwin-{name}-{wmname}-3-resized.png")
                r["geometry_2"] = next((l.strip() for l in reversed(lines) if l.startswith("G ")), None)
                br.close()
        except Exception as e:
            r["error"] = str(e)[:300]
        p.terminate()
        try: p.wait(30)
        except Exception: p.kill()
        r["tail"] = "".join(x for x in lines if not x.startswith(("I/aoi", "G "))) [-400:]
        print(f"== xwin {name} {wmname}: " + json.dumps(r), flush=True)


def qtdiag():
    """Why Qt programs never show a window: one under lxrun -t, its syscalls summed up."""
    print("== qtdiag install:", lx("apt-get update -qq && apt-get install -y -qq --no-install-recommends tigervnc-standalone-server x11-utils jwm fonts-dejavu-core featherpad qt6-qpa-plugins > /tmp/q.log 2>&1; echo rc=$?", 3600)[:2], flush=True)
    srv = subprocess.Popen([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", ROOT, "/bin/sh", "-c",
                            "rm -f /tmp/.X1-lock /tmp/.X11-unix/X1; Xtigervnc :1 -geometry 1000x800 -depth 24 -SecurityTypes None -localhost yes -rfbport 5901 > /tmp/xv.log 2>&1 & "
                            "sleep 3; DISPLAY=:1 jwm > /tmp/wm.log 2>&1 & sleep 600"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(12)
    for label, env in (("default", []), ("no-shm", ["QT_X11_NO_MITSHM=1"]), ("glib-off", ["QT_NO_GLIB=1"])):
        tr = open(f"app-qtdiag-{label}.trace", "w")
        q = subprocess.Popen([os.path.join(BUILD, "lxrun-aot"), "-t", "-e", "HOME=/root", "-e", "DISPLAY=:1", "-e", "QT_DEBUG_PLUGINS=1", "-e", "QT_LOGGING_RULES=qt.qpa.*=true"]
                             + sum((["-e", e] for e in env), []) + [ROOT, "/usr/bin/featherpad"], stdout=tr, stderr=subprocess.STDOUT)
        time.sleep(90); q.kill(); q.wait(); tr.close()
        lines = open(f"app-qtdiag-{label}.trace", errors="replace").read().splitlines()
        import collections, re as _r
        tail = lines[-30000:]
        hist = collections.Counter(m.group(1) for l in tail for m in [_r.match(r"\[sys \d+\] +(\d+)\(", l)] if m)
        win = subprocess.run([os.path.join(BUILD, "lxrun-aot"), ROOT, "/bin/sh", "-c", "DISPLAY=:1 xwininfo -root -tree | grep '\"' | head"], capture_output=True, text=True).stdout
        print(f"== qtdiag {label}: {len(lines)} trace lines; last-30000 syscall counts {hist.most_common(12)}\n   windows: {win.strip()[:300]}", flush=True)
        notsys = [l for l in lines if not l.startswith("[sys")][-25:]
        print("   messages:\n     " + "\n     ".join(x[:200] for x in notsys), flush=True)
        print("   last syscalls:\n     " + "\n     ".join(x[:160] for x in lines[-40:]), flush=True)
    srv.kill()


def xapps():
    """Real programs on the light desktop: install time, size, and how long until their window is up."""
    base = "tigervnc-standalone-server x11-utils jwm fonts-dejavu-core dbus-x11"
    print("== xapps base:", lx(f"apt-get update -qq && apt-get install -y -qq --no-install-recommends {base} > /tmp/xb.log 2>&1; echo rc=$?", 3600)[:2], flush=True)
    du = "du -sm /usr /etc /var 2>/dev/null | awk '{s+=$1} END {print s}'"
    todo = (XAPPS if "xapps" in PARTS else []) + (XAPPS2 if "xapps2" in PARTS else []) + (XAPPS3 if "xapps3" in PARTS else []) + (XAPPS4 if "xapps4" in PARTS else [])
    for pk, cmd, title in todo:
        b = lx(du, 600)[2].split()
        dt, rc, o = lx(f"apt-get install -y -qq --no-install-recommends {pk} > /tmp/xa.log 2>&1; echo rc=$?; tail -2 /tmp/xa.log", 3600)
        a = lx(du, 600)[2].split()
        try: mib = int(a[-1]) - int(b[-1])
        except Exception: mib = None
        qcmd = cmd.replace("'", "'\\''")
        script = f"""
rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
Xtigervnc :1 -geometry 1170x1100 -depth 24 -SecurityTypes None -localhost yes -rfbport 5901 > /tmp/xv.log 2>&1 &
n=0; while [ ! -S /tmp/.X11-unix/X1 ] && [ $n -lt 60 ]; do sleep 0.5; n=$((n+1)); done
DISPLAY=:1 jwm > /tmp/wm.log 2>&1 & sleep 6
export DISPLAY=:1 NO_AT_BRIDGE=1
t0=$(date +%s.%N)
sh -c '{qcmd}' > /tmp/app.log 2>&1 & pid=$!
n=0; up=no
while [ $n -lt 900 ]; do
  if xwininfo -root -tree 2>/dev/null | grep -qi '{title}'; then up=yes; break; fi
  kill -0 $pid 2>/dev/null || break
  sleep 0.5; n=$((n+1))
done
t1=$(date +%s.%N)
echo "WINDOW $up $(echo "$t0 $t1" | awk '{{printf "%.1f", $2-$1}}')"
sleep 5; xwininfo -root -tree 2>/dev/null | grep -v '^ *$' | grep '"' | head -8
echo "--- app log"; tail -5 /tmp/app.log
kill $pid 2>/dev/null; sleep 2; pkill jwm; pkill -f Xtigervnc; sleep 2; rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
"""
        t, rc2, out = lx(script, 900)
        win = next((l for l in out.splitlines() if l.startswith("WINDOW")), "WINDOW ?")
        print(f"== xapp {cmd.split()[0]}: install {dt} s rc {o.strip().splitlines()[0] if o.strip() else '?'} +{mib} MiB | {win}", flush=True)
        print("    " + "\n    ".join(l[:160] for l in out.splitlines() if not l.startswith("I/aoi") and not l.startswith("WINDOW"))[-1500:], flush=True)


def xdesk():
    out = {}
    wms = {"jwm": "jwm", "icewm": "icewm-session", "fluxbox": "fluxbox"}
    pk = "tigervnc-standalone-server tigervnc-tools xterm x11-utils x11-apps novnc python3-websockify " + " ".join(k for k in wms) + " fonts-dejavu-core"
    du = "du -sm /usr /etc /var 2>/dev/null | awk '{s+=$1} END {print s}'"
    before = lx(du, 600)[2].strip().splitlines()
    dt, rc, o = lx(f"apt-get update -qq && apt-get install -y -qq --no-install-recommends {pk} > /tmp/xi.log 2>&1; echo rc=$?; tail -3 /tmp/xi.log", 3600)
    after = lx(du, 600)[2].strip().splitlines()
    nums = lambda ls: [int(x) for x in ls if x.strip().isdigit()]
    added = (nums(after)[-1] - nums(before)[-1]) if nums(before) and nums(after) else None
    out["install"] = {"s": dt, "added_mib": added}
    big = lx("dpkg-query -W -f='${Installed-Size} ${Package}\\n' | sort -n | tail -40", 600)[2]
    print("== xdesk largest packages (KiB):\n    " + "\n    ".join(l for l in big.splitlines() if l[:1].isdigit()), flush=True)
    why = lx("for p in libllvm19 libllvm20 libllvm18 mesa-libgallium libgl1-mesa-dri; do dpkg -s $p >/dev/null 2>&1 && echo \"$p <- $(apt-cache rdepends --installed $p 2>/dev/null | tail -n +3 | tr '\\n' ' ')\"; done", 600)[2]
    print("== xdesk why:\n    " + "\n    ".join(l for l in why.splitlines() if "<-" in l), flush=True)
    print(f"== xdesk install: {dt} s, +{added} MiB on disk | {o[-200:]!r}", flush=True)
    for wm, cmd in wms.items():
        r = {}
        script = ("t0=$(date +%s.%N); st() { echo \"T $1 $(awk \"BEGIN{print $(date +%s.%N) - $t0}\")\"; }; "
                  "rm -rf /tmp/.X1-lock /tmp/.X11-unix/X1; "
                  "Xtigervnc :1 -geometry 1170x2532 -depth 24 -SecurityTypes None -localhost -rfbport 5901 -AlwaysShared > /tmp/xvnc.log 2>&1 & "
                  "websockify --web /usr/share/novnc 6080 localhost:5901 > /tmp/ws.log 2>&1 & "
                  "for i in $(seq 600); do xdpyinfo -display :1 > /dev/null 2>&1 && break; sleep 0.2; done; st xserver; "
                  f"DISPLAY=:1 {cmd} > /tmp/wm.log 2>&1 & "
                  "for i in $(seq 600); do DISPLAY=:1 xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -q 'window id' && break; sleep 0.2; done; st wm; "
                  "DISPLAY=:1 xterm -fa 'DejaVu Sans Mono' -fs 14 -geometry 70x20+40+80 > /tmp/xt.log 2>&1 & "
                  "for i in $(seq 600); do xwininfo -display :1 -root -tree 2>/dev/null | grep -qi xterm && break; sleep 0.2; done; st xterm; "
                  "sleep 600")
        log = open(f"app-xdesk-{wm}.log", "w")
        p = subprocess.Popen([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", ROOT, "/bin/sh", "-c", script], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        t0 = time.time(); lines = []
        import threading
        def rd():
            for ln in p.stdout: lines.append(ln); log.write(ln); log.flush()
        threading.Thread(target=rd, daemon=True).start()
        while time.time() - t0 < 300 and not any(l.startswith("T xterm") for l in lines) and p.poll() is None: time.sleep(0.5)
        for l in list(lines):
            if l.startswith("T "): k, v = l.split()[1:3]; r[k + "_s"] = float(v)
        try:
            from playwright.sync_api import sync_playwright
            with sync_playwright() as pw:
                b = pw.chromium.launch(); pg = b.new_page(viewport={"width": 390, "height": 760})
                t1 = time.time()
                pg.goto("http://127.0.0.1:6080/vnc.html?autoconnect=true&resize=scale&reconnect=true", timeout=120000)
                pg.wait_for_function("() => { const c = document.querySelector('#noVNC_container canvas'); return c && c.width > 100 && !/Disconnected|Connecting/.test(document.title); }", timeout=120000)
                r["novnc_connected_s"] = round(time.time() - t1, 2)
                time.sleep(3); pg.screenshot(path=f"app-xdesk-{wm}.png")
                t2 = time.time()
                pg.mouse.click(150, 150); pg.keyboard.type("echo pocket-$((6*7))\n"); time.sleep(4)
                pg.screenshot(path=f"app-xdesk-{wm}-typed.png")
                r["typed_s"] = round(time.time() - t2, 2)
                b.close()
        except Exception as e:
            r["novnc_error"] = str(e)[:300]
            try: pg.screenshot(path=f"app-xdesk-{wm}-timeout.png"); r["page_title"] = pg.title(); r["status"] = pg.evaluate("() => (document.querySelector('#noVNC_status')||{}).textContent")
            except Exception: pass
        p.terminate()
        try: p.wait(30)
        except Exception: p.kill()
        r["tail"] = "".join(x for x in lines if not x.startswith("I/aoi"))[-500:]
        for f in ("ws.log", "xvnc.log", "wm.log"):
            try: r[f] = open(os.path.join(ROOT, "tmp", f), errors="replace").read()[-600:]
            except Exception as e: r[f] = str(e)
        try: r["http_6080"] = urllib.request.urlopen("http://127.0.0.1:6080/vnc.html", timeout=5).status
        except Exception as e: r["http_6080"] = str(e)[:120]
        out[wm] = r
        print(f"== xdesk {wm}: " + json.dumps(r, ensure_ascii=False)[:1200], flush=True)
    return out


# ---- Codex and opencode: tables trained on their start and typing into them ------------------

def elf_of(cmd):
    """The program's real executable (through links and wrapper scripts: its largest ELF)."""
    real = os.path.realpath(os.path.join(ROOT, "usr/local/bin", cmd))
    if not real.startswith(ROOT): real = os.path.join(ROOT, real.lstrip("/"))
    if open(real, "rb").read(4) == b"\x7fELF": return real
    best = None
    for d in glob.glob(os.path.join(ROOT, "opt/pocketdistro/*")):
        for f in glob.glob(d + "/**/*", recursive=True):
            try:
                if os.path.isfile(f) and open(f, "rb").read(4) == b"\x7fELF" and (best is None or os.path.getsize(f) > os.path.getsize(best)): best = f
            except Exception: pass
    return best


def cli_version(lx, cmd):
    q = subprocess.run([os.path.join(BUILD, "lxrun-" + lx), "-e", "HOME=/root", ROOT, "/usr/local/bin/" + cmd, "--version"], capture_output=True, text=True, timeout=300)
    return (q.stdout + q.stderr)[-800:]


def cli_session(lx, cmd, env):
    """Start it on the app's terminal, wait for its screen to settle, type a sentence: start and key times."""
    tp.LXRUN = os.path.join(BUILD, "lxrun-" + lx)
    t = tp.Term(["/usr/local/bin/" + cmd] + os.environ.get("CLI_ARGS", "").split(), env, "/root/work")
    sc = Screen(t)
    def answer():                                             # (as the app's terminal does: cursor position, device attributes)
        seen = 0
        while t.alive():
            with t.lock: b = bytes(t.out[seen:]); n = len(t.out)
            if b"\x1b[6n" in b: t.send("\x1b[1;1R")
            if b"\x1b[c" in b or b"\x1b[0c" in b: t.send("\x1b[?62;22c")
            if b"\x1b]11;?" in b: t.send("\x1b]11;rgb:0000/0000/0000\x1b\\")
            if b"\x1b]10;?" in b: t.send("\x1b]10;rgb:ffff/ffff/ffff\x1b\\")
            seen = max(seen, n - 8); time.sleep(0.05)
    threading.Thread(target=answer, daemon=True).start()
    r = {"build": lx}
    t0 = time.time()
    last = (None, time.time())
    while time.time() - t0 < 300:
        s = sc.text()
        if s != last[0]: last = (s, time.time())
        elif s.strip() and time.time() - last[1] > 4: break
        time.sleep(0.2)
    r["start_s"] = round(last[1] - t0, 1)
    r["start_screen"] = sc.text()[-600:]
    with t.lock: raw = bytes(t.out)
    r["alive"] = t.alive(); r["raw_bytes"] = len(raw); r["raw_tail"] = repr(raw[-700:])
    typed, lat = "", []
    for c in "refactor the parser please":
        typed += c; t.send(c)
        d = wait_screen(sc, lambda s, want=typed: want in s, 10)
        lat.append(d if d is not None else 10.0); time.sleep(0.15)
    r["type_median_s"] = round(statistics.median(lat[1:]), 3); r["type_max_s"] = round(max(lat), 3)
    r["typed_seen"] = typed in sc.text()
    t.send("\x03"); time.sleep(1); t.send("\x03"); time.sleep(1); t.send("\x03")
    for _ in range(60):
        if not t.alive(): break
        time.sleep(1)
    t.close(())
    return r


CLIS = {
    "codex": ("codex", ["OPENAI_API_KEY=sk-test-" + "x" * 40, "CODEX_HOME=/root/.codex"], ["--version", "--help", "exec --help"]),
    "opencode": ("opencode", ["OPENCODE_DISABLE_AUTOUPDATE=1"], ["--version", "--help", "models"]),
}


def clis():
    out = {}
    os.makedirs(os.path.join(ROOT, "root/work"), exist_ok=True)
    for pid, (cmd, env, starts) in CLIS.items():
        r = {}
        try:
            tp.install(next(x for x in tp.PROGRAMS if x["id"] == pid))
            exe = elf_of(cmd); r["binary"] = exe[len(ROOT):] if exe else None
            if not exe: out[pid] = r; continue
            prof = os.path.abspath(f"build/{pid}train/prof"); os.makedirs(prof, exist_ok=True)
            e = " ".join(f"-e {kv}" for kv in env)
            for k, args in enumerate(starts):
                sh(f"LXRUN_PROF={prof}/start{k}.prof LXRUN_QUIET=1 timeout 600 {BUILD}/lxrun-interp -e HOME=/root {e} -C /root/work {ROOT} /usr/local/bin/{cmd} {args} < /dev/null > /dev/null 2>&1")
            r["version"] = cli_version("aot", cmd)
            r["before"] = cli_session("aot", cmd, env)
            print(f"== {pid} first look: version {r['version']!r} | alive {r['before'].get('alive')} bytes {r['before'].get('raw_bytes')} tail {r['before'].get('raw_tail')}", flush=True)
            if os.environ.get("CLI_SERVE") and pid == "opencode":    # its server alone: how long until it answers
                for sub in ("--help", "serve --help", "attach --help"):
                    q = subprocess.run([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", ROOT, "/bin/sh", "-c", f"/usr/local/bin/opencode {sub} 2>&1 | head -40"],
                                       capture_output=True, text=True, timeout=300)
                    print(f"== opencode {sub}:\n    " + q.stdout.replace("\n", "\n    ")[:2500], flush=True)
                lg = open("trace-opencode-serve.txt", "w")
                t0 = time.time()
                q = subprocess.Popen([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", *sum((["-e", kv] for kv in env), []), "-C", "/root/work", ROOT,
                                      "/usr/local/bin/opencode", "serve", "--port", "4096", "--hostname", "127.0.0.1"], stdout=lg, stderr=subprocess.STDOUT)
                while time.time() - t0 < 300 and q.poll() is None and not http_ok("http://127.0.0.1:4096/"): time.sleep(0.5)
                up = http_ok("http://127.0.0.1:4096/")
                print(f"== opencode serve: answers {up} after {time.time() - t0:.1f} s, alive {q.poll() is None}", flush=True)
                q.terminate(); lg.close()
                print("    serve log: " + open("trace-opencode-serve.txt", errors="replace").read()[-1500:].replace("\n", "\n    "), flush=True)
            if os.environ.get("CLI_QUICK") and pid == "opencode":
                os.environ["CLI_ARGS"] = "--standalone"
                rs = cli_session("aot", cmd, env); os.environ.pop("CLI_ARGS", None)
                print(f"== opencode --standalone: start {rs.get('start_s')} s, alive {rs.get('alive')}, bytes {rs.get('raw_bytes')}, typing median {rs.get('type_median_s')} seen {rs.get('typed_seen')}\n    raw: {rs.get('raw_tail')}\n    screen: " + " ".join(rs.get("start_screen", "").split())[:600], flush=True)
            if False and os.environ.get("CLI_QUICK") and pid == "opencode":    # where it waits: a syscall trace on a terminal
                import pty
                m, sl = pty.openpty()
                tr = open(f"trace-{pid}.txt", "w")
                q = subprocess.Popen([os.path.join(BUILD, "lxrun-aot"), "-t", "-e", "HOME=/root", "-e", "TERM=xterm-256color", *sum((["-e", kv] for kv in env), []),
                                      "-C", "/root/work", ROOT, "/usr/local/bin/" + cmd], stdin=sl, stdout=sl, stderr=tr)
                time.sleep(90); q.kill(); tr.close(); os.close(m); os.close(sl)
                lines = open(f"trace-{pid}.txt", errors="replace").read().splitlines()
                print(f"== {pid} trace: {len(lines)} lines; last 120:\n    " + "\n    ".join(l[:220] for l in lines[-120:]), flush=True)
            if os.environ.get("CLI_QUICK"): out[pid] = r; continue
            for k in range(2):
                os.environ["LXRUN_PROF"] = f"{prof}/use{k}.prof"
                try: cli_session("interp", cmd, env)
                except Exception as ex: print("   training run failed:", ex, flush=True)
                os.environ.pop("LXRUN_PROF", None)
            r["tables"] = build_tables(exe[len(ROOT):], pid, glob.glob(prof + "/*.prof"))
            for tag in ("90", "97"):
                if os.path.exists(os.path.join(BUILD, f"lxrun-{pid}{tag}")):
                    r["after" + tag] = cli_session(f"{pid}{tag}", cmd, env)
        except Exception as ex:
            r["error"] = str(ex)[:300]
        out[pid] = r
        print(f"== {pid}: " + json.dumps(r, ensure_ascii=False)[:3000], flush=True)
    return out


def main():
    results = {}
    if "claudejit" in PARTS:                                   # the first minute: JavaScriptCore's compilers on the one core
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "claude"))
        srv = ThreadingHTTPServer(("127.0.0.1", 8765), API)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        for extra in ("", "BUN_JSC_useFTLJIT=0", "BUN_JSC_useDFGJIT=0", "BUN_JSC_useConcurrentJIT=0", "") * 2:
            os.environ["CLAUDE_EXTRA_ENV"] = extra
            r = claude("aot")
            fl = r.get("type_first_s") or [10]
            print(f"== claudejit [{extra or 'default'}]: ready {r['ready_s']} s | first typing median {statistics.median(fl)} max {max(fl)} {fl} | "
                  f"idle median {r['type_idle_median_s']} | first word {r['first_word_s']} | pauses total {r['pause_total_s']} | during {r['type_during_stream_s']}", flush=True)
        os.environ.pop("CLAUDE_EXTRA_ENV", None)
    if "claude" in PARTS:
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "claude"))
        srv = ThreadingHTTPServer(("127.0.0.1", 8765), API)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        for lx in ("interp", "aot"):
            r = claude(lx); results["claude-" + lx] = r
            print(f"== Claude Code ({lx}): ready {r['ready_s']} s | typing idle median {r['type_idle_median_s']} s max {r['type_idle_max_s']} s | "
                  f"first word {r['first_word_s']} s | server streamed {r['server_stream_s']} s, screen done {r['screen_done_after_server_s']} s later | "
                  f"pauses {r['pauses_over_0_25s']} (total {r['pause_total_s']} s) | typing during stream {r['type_during_stream_s']}", flush=True)
            print("    | " + r["screen"].replace("\n", "\n    | "), flush=True)
    if "vscode" in PARTS:
        start_proxy()
        for lx, port in (("aot", 8081), ("aot", 8080)):
            r = vscode(lx, port); results[f"vscode-{lx}-{port}"] = r
            print(f"== VS Code ({lx}): " + json.dumps({k: v for k, v in r.items() if k != "log"}), flush=True)
            print("    log| " + r.get("log", "").replace("\n", "\n    log| "), flush=True)
    if "cstrain" in PARTS:
        tr = train_vscode(); results["cstrain"] = tr
        print("== VS Code training: " + json.dumps(tr, ensure_ascii=False)[:3000], flush=True)
        for lx in ["aot"] + [f"cs{c}" for c in ("90", "97") if os.path.exists(os.path.join(BUILD, f"lxrun-cs{c}"))]:
            for rep in range(2):
                r = vscode(lx); results[f"vscode-{lx}-{rep}"] = r
                print(f"== VS Code ({lx}#{rep}): " + json.dumps({k: v for k, v in r.items() if k != "log"}), flush=True)
    if "keys" in PARTS:                                        # typing during a streamed answer: key wake + priority off / on
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "claude"))
        srv = ThreadingHTTPServer(("127.0.0.1", 8765), API)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        for mode in ("off", "on", "off", "on"):
            if mode == "on": os.environ["AOI_KEY_WAKE"] = "1"
            else: os.environ.pop("AOI_KEY_WAKE", None)
            for lx in ("interp", "aot"):
                r = claude(lx); results.setdefault(f"keys-{mode}-{lx}", []).append(r)
                d = r["type_during_stream_s"]
                print(f"== keys {mode} {lx}: typing idle median {r['type_idle_median_s']} | during stream median {statistics.median(d) if d else None} max {max(d) if d else None} | pauses {r['pause_total_s']} s", flush=True)
        os.environ.pop("AOI_KEY_WAKE", None)
    if "claudelogin" in PARTS:                                 # Claude Code's sign-in, "Claude account with subscription", as on the phone
        open(os.path.join(ROOT, "usr/local/bin/xdg-open"), "w").write(
            "#!/bin/sh\n# Pocket Distro: a link opened on the iPhone (a server in Linux in the app, anything else in Safari)\n"
            "case \"$1\" in http://*|https://*) printf '\\033]777;open;%s\\007' \"$1\" > /dev/tty 2>/dev/null || printf '\\033]777;open;%s\\007' \"$1\" ;;\n"
            "*) echo \"Pocket Distro opens web links (http, https): $1\" >&2; exit 1 ;; esac\n")
        os.chmod(os.path.join(ROOT, "usr/local/bin/xdg-open"), 0o755)
        print("== xdg-open:", open(os.path.join(ROOT, "usr/local/bin/xdg-open")).read(), flush=True)
        for lx in ("aot", "interp"):
            try: os.remove(os.path.join(ROOT, "root/.claude.json"))
            except OSError: pass
            shutil.rmtree(os.path.join(ROOT, "root/.claude"), ignore_errors=True)
            tp.LXRUN = os.path.join(BUILD, "lxrun-" + lx)
            t = tp.Term(["/usr/local/bin/claude"], ("BROWSER=/usr/local/bin/xdg-open", "DISABLE_TELEMETRY=1", "DISABLE_AUTOUPDATER=1"), "/root/work")
            sc = Screen(t)
            def answer():
                seen = 0
                while t.alive():
                    with t.lock: b = bytes(t.out[seen:]); n = len(t.out)
                    if b"\x1b[6n" in b: t.send("\x1b[1;1R")
                    if b"\x1b[c" in b or b"\x1b[0c" in b: t.send("\x1b[?62;22c")
                    if b"\x1b]11;?" in b: t.send("\x1b]11;rgb:0000/0000/0000\x1b\\")
                    if b"\x1b]10;?" in b: t.send("\x1b]10;rgb:ffff/ffff/ffff\x1b\\")
                    seen = max(seen, n - 8); time.sleep(0.05)
            threading.Thread(target=answer, daemon=True).start()
            steps = []
            t0 = time.time()
            while time.time() - t0 < 400 and t.alive():
                st = sc.text()
                if "subscription" in st.lower():
                    t.settle(2.0, 30); steps.append(("login screen", round(time.time() - t0, 1), " ".join(sc.text().split())[:400]))
                    t.send("\r"); break
                if st.strip(): t.settle(3.0, 60); steps.append(("enter", round(time.time() - t0, 1), " ".join(sc.text().split())[-200:])); t.send("\r")
                time.sleep(3)
            time.sleep(40)
            with t.lock: raw = bytes(t.out)
            k = raw.find(b"777;open;")
            print(f"== claudelogin ({lx}): alive {t.alive()}, exit {t.p.poll()}, steps {steps}\n   osc 777 open: {raw[k:k + 160] if k >= 0 else None}\n   screen: " + " ".join(sc.text().split())[:700], flush=True)
            try: t.close()
            except Exception: pass
    if "exttrain" in PARTS:                                    # code-server's Node trained on the extension panels too
        native_ext_install()
        prof = os.path.abspath("build/exttrain"); os.makedirs(prof, exist_ok=True)
        for k in range(2):
            os.environ["LXRUN_PROF"] = f"{prof}/ext{k}.prof"
            try: extensions("interp")
            except Exception as e: print("   training run failed:", e, flush=True)
            os.environ.pop("LXRUN_PROF", None)
        profs = glob.glob(prof + "/*.prof")
        print("   profiles:", [(os.path.basename(f), os.path.getsize(f)) for f in profs], flush=True)
        tb = build_tables("/opt/pocketdistro/code-server/lib/node", "csx", profs, covers=("0.97",))
        print("== exttrain tables:", tb, flush=True)
        for lx in ("aot", "csx97", "aot", "csx97"):
            if not os.path.exists(os.path.join(BUILD, "lxrun-" + lx)): continue
            r = extensions(lx)
            print(f"== exttrain {lx}:", {k: r.get(k) for k in ("workbench_s", "claude_panel_s", "claude_answer_s", "codex_panel_s", "error")}, flush=True)
    if "extnative" in PARTS:
        native_ext_install()
        q = subprocess.run([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", "-C", "/root", ROOT, "/bin/sh", "/opt/pocketdistro/code-server/bin/code-server", "--list-extensions", "--show-versions"],
                           capture_output=True, text=True, timeout=1200)
        print("== code-server --list-extensions:", " | ".join(l for l in (q.stdout + q.stderr).splitlines() if "@" in l and "aoi" not in l)[-500:], flush=True)
        r = extensions("aot")
        print("== Extensions after native-style install:", {k: r.get(k) for k in ("workbench_s", "claude_panel_s", "claude_answer_s", "codex_panel_s", "error")}, flush=True)
    if "vsix" in PARTS:                                        # the Codex extension: where its 13 min install goes
        vscode_setup()
        meta = json.load(urllib.request.urlopen("https://open-vsx.org/api/openai/chatgpt/linux-arm64/latest", timeout=60))
        t0 = time.time(); urllib.request.urlretrieve(meta["files"]["download"], os.path.join(ROOT, "tmp/c.vsix"))
        print(f"== vsix download (native) {time.time() - t0:.1f} s, {os.path.getsize(os.path.join(ROOT, 'tmp/c.vsix')) >> 20} MiB", flush=True)
        import zipfile
        zi = zipfile.ZipFile(os.path.join(ROOT, "tmp/c.vsix")).infolist()
        print(f"   {len(zi)} files, {sum(z.file_size for z in zi) >> 20} MiB unpacked; biggest:", sorted(((z.file_size >> 20, z.filename) for z in zi), reverse=True)[:5], flush=True)
        for name, cmd in (("python zipfile", "python3 -c \"import zipfile; zipfile.ZipFile('/tmp/c.vsix').extractall('/tmp/cx1')\""),
                          ("unzip", "command -v unzip && unzip -q /tmp/c.vsix -d /tmp/cx2 || echo no unzip"),
                          ("bsdtar", "command -v bsdtar && bsdtar -xf /tmp/c.vsix -C /tmp/cx3 || echo no bsdtar"),
                          ("code-server", "/bin/sh /opt/pocketdistro/code-server/bin/code-server --install-extension /tmp/c.vsix")):
            t0 = time.time()
            q = subprocess.run([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", "-C", "/root", ROOT, "/bin/sh", "-c", "mkdir -p /tmp/cx3; " + cmd],
                               capture_output=True, text=True, timeout=3000)
            print(f"== {name}: {time.time() - t0:.1f} s | " + (q.stdout + q.stderr).strip().replace("\n", " | ")[-300:], flush=True)
    if "appserver" in PARTS:                                   # the Codex extension's app-server alone: its first answer
        import zipfile
        meta = json.load(urllib.request.urlopen("https://open-vsx.org/api/openai/chatgpt/linux-arm64/latest", timeout=60))
        url = meta["files"]["download"]; print("== vsix", meta.get("version"), url, flush=True)
        urllib.request.urlretrieve(url, "/tmp/codex.vsix")
        dst = os.path.join(ROOT, "opt/codexext"); shutil.rmtree(dst, ignore_errors=True)
        zipfile.ZipFile("/tmp/codex.vsix").extractall(dst)
        bins = [f for f in glob.glob(dst + "/**/codex", recursive=True) if os.path.isfile(f)]
        print("== binaries", [b[len(ROOT):] for b in bins], flush=True)
        if "waitgrep" in PARTS:                                    # where its "Waiting for ..." words come from
            g = subprocess.run(f"grep -rhoaiE '.{{0,160}}waiting for (start|.{{0,20}}start).{{0,160}}' {dst}/extension --include=*.js | head -20", shell=True, capture_output=True, text=True).stdout
            print("== waitgrep:\n    " + g.replace("\n", "\n    ")[:6000], flush=True)
            bins = []
        os.makedirs(os.path.join(ROOT, "root/.codex"), exist_ok=True)
        for b in bins:
            os.chmod(b, 0o755)
            os.makedirs("/tmp/nativehome/.codex", exist_ok=True)
            os.makedirs("/tmp/nativehome/.codex", exist_ok=True)
            if os.environ.get("AS_DEEP"):
              pass
            # where its time goes: a profile of 90 s (written on SIGTERM), resolved to functions
            q = subprocess.Popen([os.path.join(BUILD, "lxrun-interp"), "-e", "HOME=/root", "-e", "CODEX_HOME=/root/.codex", "-C", "/root", ROOT, b[len(ROOT):], "app-server"],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=dict(os.environ, LXRUN_PROF="/tmp/as.prof"))
            q.stdin.write(b'{"method":"initialize","id":0,"params":{"clientInfo":{"name":"pocket-test","title":"t","version":"0.0.1"}}}\n'); q.stdin.flush()
            time.sleep(90); q.terminate(); q.wait(60)
            rr = subprocess.run(["python3", "tests/linux/prof_resolve.py", "/tmp/as.prof", ROOT, "40"], capture_output=True, text=True)
            print("== app-server profile:\n    " + (rr.stdout + rr.stderr)[-5000:].replace("\n", "\n    "), flush=True)
            for lx in ("native", "aot", "interp"):
                t0 = time.time()
                argv = ([b, "app-server"] if lx == "native" else
                        [os.path.join(BUILD, "lxrun-" + lx), "-e", "RUST_LOG=info", "-e", "NO_COLOR=1"] + ["-e", "HOME=/root", "-e", "CODEX_HOME=/root/.codex", "-C", "/root", ROOT, b[len(ROOT):], "app-server"])
                q = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     env=dict(os.environ, HOME="/tmp/nativehome", CODEX_HOME="/tmp/nativehome/.codex", RUST_LOG="debug", NO_COLOR="1") if lx == "native" else
                                         dict(os.environ, AOI_NO_ET="1") if lx == "aot-noet" else None)
                q.stdin.write(b'{"method":"initialize","id":0,"params":{"clientInfo":{"name":"pocket-test","title":"t","version":"0.0.1"}}}\n'); q.stdin.flush()
                line = [None]
                th = threading.Thread(target=lambda: line.__setitem__(0, q.stdout.readline()), daemon=True); th.start(); th.join(120)
                dt = time.time() - t0
                q.kill(); q.wait(); err = q.stderr.read()
                open(f"trace-appserver-{lx}.txt", "wb").write(err)
                import re as _r
                lines = [_r.sub(r"^\S+Z\s+", "", x) for x in err.decode(errors="replace").splitlines()]
                print(f"== app-server log ({lx}): {len(lines)} lines\n    " + "\n    ".join(x[:220] for x in lines[:60]) + "\n    ...\n    " + "\n    ".join(x[:220] for x in lines[-25:]), flush=True)
                err = b""
                print(f"== app-server ({lx}): first answer after {dt:.1f} s: {str(line[0])[:300]} | stderr {err!r}", flush=True)
    if "agentsdk" in PARTS:                                    # Claude Code driven as an app would (stream-json): its start and turns
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "claude"))
        os.makedirs(os.path.join(ROOT, "root/work"), exist_ok=True)
        json.dump({"hasCompletedOnboarding": True, "customApiKeyResponses": {"approved": [KEY[-20:]], "rejected": []},
                   "projects": {"/root/work": {"hasTrustDialogAccepted": True}}}, open(os.path.join(ROOT, "root/.claude.json"), "w"))
        srv = ThreadingHTTPServer(("127.0.0.1", 8765), API)        # (the API's stand-in: the turns' time is Claude Code's own)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        for lx in ("aot", "aot", "interp"):
            argv = [os.path.join(BUILD, "lxrun-" + lx), "-e", "HOME=/root", "-e", "DISABLE_AUTOUPDATER=1", "-e", "DISABLE_TELEMETRY=1",
                    "-e", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1", "-e", "ANTHROPIC_BASE_URL=http://127.0.0.1:8765", "-e", "ANTHROPIC_API_KEY=" + KEY,
                    "-C", "/root/work", ROOT, "/bin/sh", "-c", "exec /usr/local/bin/claude -p --verbose --input-format stream-json --output-format stream-json --permission-mode acceptEdits"]
            t0 = time.time()
            q = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            events = []
            def reader():
                for line in q.stdout:
                    events.append((time.time(), line.decode(errors="replace").strip()))
            threading.Thread(target=reader, daemon=True).start()
            def send(text):
                q.stdin.write((json.dumps({"type": "user", "message": {"role": "user", "content": text}}) + "\n").encode()); q.stdin.flush()
            def wait(pred, limit):
                t = time.time()
                while time.time() - t < limit:
                    for ts, l in list(events):
                        if pred(l): return ts
                    if q.poll() is not None: return None
                    time.sleep(0.02)
                return None
            r = {}
            send("hello")
            ti = wait(lambda l: '"subtype":"init"' in l, 300); r["init_s"] = round(ti - t0, 2) if ti else None
            ta = wait(lambda l: '"type":"assistant"' in l, 300); r["first_answer_s"] = round(ta - t0, 2) if ta else None
            tr = wait(lambda l: '"type":"result"' in l, 300); r["first_result_s"] = round(tr - t0, 2) if tr else None
            n = len(events); t1 = time.time(); send("and again")
            tr2 = wait(lambda l, n=n: '"type":"result"' in l and events.index(next(e for e in events if e[1] == l)) >= n, 300)
            r["second_turn_s"] = round(tr2 - t1, 2) if tr2 else None
            q.stdin.close()
            try: q.wait(20)
            except Exception: q.kill()
            print(f"== agentsdk ({lx}): {r} | events {len(events)}:\n    " + "\n    ".join(f"{ts - t0:7.2f} {l[:200]}" for ts, l in events if not l.startswith("[aoiproc]"))[:3000], flush=True)
            print("== api requests:\n    " + "\n    ".join(f"{t - t0:7.2f} {x}" for t, x in REQS if t >= t0), flush=True)
        srv.shutdown(); srv.server_close()
    if "wscheck" in PARTS:                                     # the ready-made x-base: does websockify (files only) answer?
        import socket
        man = json.load(urllib.request.urlopen("https://github.com/pocketdistro/pocketdistro/releases/download/linux-apps-2/linuxapps.json", timeout=60))
        urllib.request.urlretrieve("https://github.com/pocketdistro/pocketdistro/releases/download/linux-apps-2/x-base.tar.gz", "/tmp/xb.tgz")
        sh(f"tar -xzf /tmp/xb.tgz -C {ROOT}")
        for lx in ("aot", "interp"):
            t0 = time.time()
            q = subprocess.Popen([os.path.join(BUILD, "lxrun-" + lx), "-e", "HOME=/root", ROOT, "/usr/bin/python3", "/usr/bin/websockify", "--web", "/usr/share/novnc", "6090", "localhost:5901"],
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            ok = None
            while time.time() - t0 < 240 and q.poll() is None:
                try: socket.create_connection(("127.0.0.1", 6090), 2).close(); ok = round(time.time() - t0, 1); break
                except OSError: time.sleep(0.5)
            alive = q.poll() is None
            q.kill(); out = q.stdout.read().decode(errors="replace")
            print(f"== wscheck ({lx}): answers after {ok}, alive {alive}\n    " + out[-2500:].replace("\n", "\n    "), flush=True)
    if "codexstart" in PARTS:                                  # how long Codex's "Waiting for startup" lasts, and what it waits on
        os.makedirs(os.path.join(ROOT, "root/work"), exist_ok=True)
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "codex"))
        shutil.rmtree(os.path.join(ROOT, "root/.codex/log"), ignore_errors=True)
        os.makedirs(os.path.join(ROOT, "root/.codex"), exist_ok=True)
        open(os.path.join(ROOT, "root/.codex/config.toml"), "a").close()
        lgin = subprocess.run([os.path.join(BUILD, "lxrun-aot"), "-e", "HOME=/root", "-e", "CODEX_HOME=/root/.codex", "-e", "OPENAI_API_KEY=sk-test-" + "x" * 40, ROOT, "/bin/sh", "-c",
                               "printenv OPENAI_API_KEY | /usr/local/bin/codex login --with-api-key 2>&1 | tail -3"], capture_output=True, text=True, timeout=300)
        print("== codexstart login:", (lgin.stdout + lgin.stderr)[-300:], flush=True)
        for lx in ("aot",):
            tp.LXRUN = os.path.join(BUILD, "lxrun-" + lx)
            t = tp.Term(["/usr/local/bin/codex"], ["OPENAI_API_KEY=sk-test-" + "x" * 40, "CODEX_HOME=/root/.codex", "RUST_LOG=debug"], "/root/work")
            sc = Screen(t)
            def answer():
                seen = 0
                while t.alive():
                    with t.lock: bb = bytes(t.out[seen:]); n = len(t.out)
                    if b"\x1b[6n" in bb: t.send("\x1b[1;1R")
                    if b"\x1b[c" in bb or b"\x1b[0c" in bb: t.send("\x1b[?62;22c")
                    if b"\x1b]11;?" in bb: t.send("\x1b]11;rgb:0000/0000/0000\x1b\\")
                    if b"\x1b]10;?" in bb: t.send("\x1b]10;rgb:ffff/ffff/ffff\x1b\\")
                    seen = max(seen, n - 8); time.sleep(0.05)
            threading.Thread(target=answer, daemon=True).start()
            t0 = time.time(); typed = False; seen_wait = None; gone = None; marks = []
            while time.time() - t0 < 240:
                with t.lock: sx = bytes(t.out).decode(errors="replace")
                sx = sx[-3000:]
                if not typed and "Codex" in sx: t.send("test123"); time.sleep(0.3); t.send("\r"); typed = time.time() - t0
                ws = "Waiting" in sx and "startup" in sx
                if ws and seen_wait is None: seen_wait = time.time() - t0
                if seen_wait is not None and not ws: gone = time.time() - t0; break
                if typed and seen_wait is None and time.time() - t0 > typed + 30: break
                time.sleep(0.2)
            with t.lock: raw = bytes(t.out)
            print(f"== codexstart ({lx}): typed at {typed}, waiting shown at {seen_wait}, gone at {gone}, alive {t.alive()}, {len(raw)} bytes\n    raw head: {raw[:600]!r}\n    raw tail: {raw[-900:]!r}\n    screen: " + sc.text()[-700:].replace("\n", "\n    "), flush=True)
            for _ in range(3): t.send("\x03"); time.sleep(1)
            t.close(())
        lg = subprocess.run(f"ls -la {ROOT}/root/.codex {ROOT}/root/.codex/log 2>&1 | head -30; cat {ROOT}/root/.codex/log/*.log 2>/dev/null | grep -v ' TRACE ' | head -250", shell=True, capture_output=True, text=True).stdout
        print("== codexstart log:\n    " + lg.replace("\n", "\n    ")[:30000], flush=True)
    if "cli" in PARTS or "cliquick" in PARTS:
        if "cliquick" in PARTS: os.environ["CLI_QUICK"] = "1"
        results["cli"] = clis()
    if "claudekeys" in PARTS:                                  # which engine setting the typed keys need
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "claude"))
        for var in ("", "AOI_KEY_WAKE=1", "AOI_NO_ET=1", "AOI_NO_ET=1 AOI_KEY_WAKE=1"):
            saved = {k: os.environ.get(k) for k in ("AOI_KEY_WAKE", "AOI_NO_ET")}
            for kv in var.split(): k, v = kv.split("="); os.environ[k] = v
            try:
                r = claude("aot")
                print(f"== claudekeys [{var or 'default'}]: ready {r['ready_s']} | first typing {r['type_first_s']} | idle median {r['type_idle_median_s']}", flush=True)
            except Exception as e: print(f"== claudekeys [{var}] failed: {e}", flush=True)
            for k, v in saved.items():
                if v is None: os.environ.pop(k, None)
                else: os.environ[k] = v
    if "xdesk" in PARTS:
        results["xdesk"] = xdesk()
    if "qtdiag" in PARTS:
        qtdiag()
    if "xwin" in PARTS:
        xwin()
    if any(x in PARTS for x in ("xapps", "xapps2", "xapps3", "xapps4")):
        xapps()
    if "apps" in PARTS:
        snippet = ('import ctypes,os\nl=ctypes.CDLL(None); l.mmap.restype=ctypes.c_void_p; l.mmap.argtypes=[ctypes.c_void_p,ctypes.c_size_t,ctypes.c_int,ctypes.c_int,ctypes.c_int,ctypes.c_long]\n'
                   'fd=os.open("/tmp/fv",os.O_RDWR|os.O_CREAT|os.O_TRUNC); os.write(fd,b"a"*16384); p=l.mmap(None,65536,1,1,fd,0)\n'
                   'os.pwrite(fd,b"hello",100); os.pwrite(fd,b"world"*10,20000); os.lseek(fd,0,2); os.write(fd,b"x"*5000)\n'
                   'print(ctypes.string_at(p+100,5), ctypes.string_at(p+20000,5), ctypes.string_at(p+20050,1))\n')
        q = subprocess.run([os.path.join(BUILD, "lxrun-aot"), ROOT, "/usr/bin/python3", "-c", snippet], capture_output=True, text=True, timeout=300)
        print("== mmap sees pwrite:", q.stdout.strip(), q.stderr.strip()[-300:], "(expected: b'hello' b'world' b'x')", flush=True)
        a = apps(); results["apps"] = a
        for k, v in a.items(): print(f"== App {k}: " + json.dumps(v, ensure_ascii=False)[:2500], flush=True)
    if "train" in PARTS:
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "claude"))
        srv = ThreadingHTTPServer(("127.0.0.1", 8765), API)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        tr = train(); results["train"] = tr
        print("== Training: " + json.dumps(tr, ensure_ascii=False)[:3000], flush=True)
        for lx in ["aot"] + [f"t{c}" for c in ("90", "97") if os.path.exists(os.path.join(BUILD, f"lxrun-t{c}"))]:
            for rep in range(2):
                r = claude(lx); results[f"claude-{lx}-{rep}"] = r
                print(f"== Claude Code ({lx}#{rep}): ready {r['ready_s']} s | typing idle median {r['type_idle_median_s']} s max {r['type_idle_max_s']} s | "
                      f"first word {r['first_word_s']} s | pauses {r['pauses_over_0_25s']} (total {r['pause_total_s']} s) | typing during stream {r['type_during_stream_s']}", flush=True)
    if "ext" in PARTS:
        tp.install(next(x for x in tp.PROGRAMS if x["id"] == "claude"))
        if "claude" not in PARTS:
            srv = ThreadingHTTPServer(("127.0.0.1", 8765), API)
            threading.Thread(target=srv.serve_forever, daemon=True).start()
        r = extensions("aot"); results["ext-aot"] = r
        print("== Extensions (aot): " + json.dumps({k: v for k, v in r.items() if k not in ("log", "exthost")}, ensure_ascii=False), flush=True)
        print("    log| " + r.get("log", "").replace("\n", "\n    log| "), flush=True)
        print("    ext| " + r.get("exthost", "").replace("\n", "\n    ext| "), flush=True)
    json.dump(results, open("measure-ui.json", "w"), indent=1)


if __name__ == "__main__":
    main()
