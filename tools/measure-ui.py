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
import importlib.util, json, os, shutil, statistics, subprocess, sys, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT, BUILD = sys.argv[1], os.path.abspath(sys.argv[2])
PARTS = set(sys.argv[3:]) or {"claude", "vscode"}
HERE = os.path.dirname(os.path.abspath(__file__))
sys.argv = [sys.argv[0], ROOT, os.path.join(BUILD, "lxrun-aot")]
spec = importlib.util.spec_from_file_location("tp", os.path.join(HERE, "test-programs.py"))
tp = importlib.util.module_from_spec(spec); spec.loader.exec_module(tp)
import pyte

OUT = {}

# ---- a stand-in for the Claude API -------------------------------------------------------------

WORDS = ("Here is a careful walk through the folder and what each part does. " * 40).split()
STREAM_GAP = 0.02                                   # seconds between streamed pieces (~50 words/s)


class API(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass

    def _json(self, obj, code=200):
        b = json.dumps(obj).encode()
        self.send_response(code); self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(b))); self.end_headers(); self.wfile.write(b)

    def do_GET(self): self._json({})

    def do_POST(self):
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
           "DISABLE_ERROR_REPORTING=1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1", "DISABLE_AUTOUPDATER=1")
    t = tp.Term(["/usr/local/bin/claude"], env, "/root/work")
    sc = Screen(t)
    r = {"build": lx}
    r["ready_s"] = wait_screen(sc, lambda s: "for shortcuts" in s or "Try \"" in s, 300)
    t.settle(2.0, 60); r["start_screen"] = sc.text()[-900:]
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
    t.close(("\x03", "\x03"))
    return r


# ---- VS Code (code-server) -------------------------------------------------------------------

CS_URL = "https://github.com/coder/code-server/releases/download/v4.151.0/code-server-4.151.0-linux-arm64.tar.gz"
CS_SHA = "c63a93feaf4f902ca3af7a0ce784777d0a0abbcfcf29376a722406696b75b4ef"


def http_ok(url):
    try:
        with urllib.request.urlopen(url, timeout=2) as r: return r.status < 500
    except Exception:
        return False


def vscode(lx):
    r = {"build": lx}
    opt = os.path.join(ROOT, "opt/pocketdistro/code-server")
    if not os.path.exists(opt):
        f = tp.fetch(CS_URL, CS_SHA)
        x = os.path.join(ROOT, "opt/pocketdistro/cs-x"); os.makedirs(x, exist_ok=True)
        subprocess.run(["tar", "-xzf", f, "-C", x], check=True)
        shutil.move(os.path.join(x, os.listdir(x)[0]), opt); shutil.rmtree(x)
    os.makedirs(os.path.join(ROOT, "root/work"), exist_ok=True)
    open(os.path.join(ROOT, "root/work/hello.py"), "w").write("def greet(name):\n    return 'hi ' + name\n\nprint(greet('pocket'))\n")
    log = open(f"vscode-{lx}.log", "w")
    t0 = time.time()
    p = subprocess.Popen([os.path.join(BUILD, "lxrun-" + lx), "-e", "HOME=/root", "-e", "LANG=C.UTF-8", "-C", "/root/work", ROOT, "/bin/sh", "-c",
                          "exec /opt/pocketdistro/code-server/bin/code-server --auth none --bind-addr 127.0.0.1:8080 "
                          "--disable-telemetry --disable-update-check --disable-workspace-trust /root/work"],
                         stdout=log, stderr=subprocess.STDOUT)
    while time.time() - t0 < 600 and p.poll() is None and not http_ok("http://127.0.0.1:8080/healthz"): time.sleep(0.2)
    r["server_ready_s"] = round(time.time() - t0, 1) if http_ok("http://127.0.0.1:8080/healthz") else None
    if r["server_ready_s"] is None:
        p.kill(); log.close(); r["log"] = open(f"vscode-{lx}.log").read()[-2000:]; return r
    from playwright.sync_api import sync_playwright
    with sync_playwright() as pw:
        b = pw.chromium.launch()
        pg = b.new_page(viewport={"width": 1366, "height": 900})
        t1 = time.time()
        pg.goto("http://127.0.0.1:8080/?folder=/root/work", timeout=600000)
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
        pg.screenshot(path=f"vscode-{lx}.png")
        b.close()
    p.kill(); p.wait(); log.close()
    r["log"] = open(f"vscode-{lx}.log").read()[-800:]
    return r


def main():
    results = {}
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
        for lx in ("aot", "interp"):
            r = vscode(lx); results["vscode-" + lx] = r
            print(f"== VS Code ({lx}): " + json.dumps({k: v for k, v in r.items() if k != "log"}), flush=True)
            print("    log| " + r.get("log", "").replace("\n", "\n    log| "), flush=True)
    json.dump(results, open("measure-ui.json", "w"), indent=1)


if __name__ == "__main__":
    main()
