#!/usr/bin/env python3
"""Two looks at real behaviour, natively on an arm64 runner (no interpreter):
1. a Linux app's window when noVNC changes the display's size (JWM as pocket-x sets it up);
2. Codex's app-server: its protocol's types, and a whole conversation with a stand-in for the API.
usage: python3 tools/explore-gui.py OUTDIR display|codex"""
import re, http.server, json, os, socket, struct, subprocess, sys, tarfile, threading, time, urllib.request
OUT = os.path.abspath(sys.argv[1]); os.makedirs(OUT, exist_ok=True)
WHAT = sys.argv[2]
def sh(c, t=90, **k):
    f = f"/tmp/sh-{WHAT}.txt"                                        # (a file, not a pipe: what stays running does not hold it)
    try: subprocess.run(c, shell=True, stdout=open(f, "w"), stderr=subprocess.STDOUT, timeout=t, **k)
    except subprocess.TimeoutExpired: print("TIMEOUT", c[:80], flush=True)
    return type("R", (), {"stdout": open(f, errors="replace").read()})

# ---- 1. the display's size
def display():
    print(sh("sudo apt-get update -qq; sudo apt-get install -y -qq tigervnc-standalone-server jwm gnumeric x11-utils x11-apps imagemagick mousepad 2>&1 | tail -1").stdout)
    RC = '<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group><Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel></JWM>'
    open("/tmp/rc", "w").write(RC)

    class VNC:
        """noVNC's part: asks for a display size as resize=remote does."""
        def __init__(s, port):
            s.k = socket.create_connection(("127.0.0.1", port)); s.k.recv(12); s.k.sendall(b"RFB 003.008\n")
            n = s.k.recv(1)[0]; s.k.recv(n); s.k.sendall(b"\x01"); s.k.recv(4); s.k.sendall(b"\x01")
            h = s.k.recv(24); s.k.recv(struct.unpack(">I", h[20:24])[0])
            s.k.sendall(struct.pack(">BBHiii", 2, 0, 3, 0, -308, -223))
            s.k.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, 1024, 768)); time.sleep(1)
            threading.Thread(target=s.drain, daemon=True).start()
        def drain(s):
            try:
                while s.k.recv(65536): pass
            except OSError: pass
        def size(s, w, h): s.k.sendall(struct.pack(">BBHHBBIHHHHI", 251, 0, w, h, 1, 0, 0, 0, 0, w, h, 0))

    env = dict(os.environ, DISPLAY=":31", NO_AT_BRIDGE="1")
    x = subprocess.Popen("exec Xtigervnc :31 -geometry 1024x768 -depth 24 -SecurityTypes None -localhost yes -rfbport 5931 -AlwaysShared", shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(3); v = VNC(5931); v.size(402, 510); time.sleep(1)
    subprocess.Popen(["jwm", "-f", "/tmp/rc"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); time.sleep(1)
    def look(tag):
        root = sh("xwininfo -root | grep -E 'geometry'", env=env).stdout.strip()
        tree = sh("xwininfo -root -tree | grep -E '^ +0x' | grep -vE ' 1x1| 10x10' | cut -c1-150", env=env).stdout
        print(f"== {tag}: root {root}\n{tree}", flush=True)
        sh(f"import -window root {OUT}/{tag}.png", env=env)
    for app in ("gnumeric", "mousepad"):
        p = subprocess.Popen([app], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); time.sleep(7); look(app + "-1-402x510")
        v.size(402, 660); time.sleep(3); look(app + "-2-402x660")
        v.size(800, 400); time.sleep(3); look(app + "-3-800x400")
        sh("jwm -restart", env=env); time.sleep(3); look(app + "-4-restarted")
        print(sh("xprop -id $(xwininfo -root -tree | grep -iE '\"(gnumeric|mousepad)\"\\)' | tail -1 | awk '{print $1}') WM_NORMAL_HINTS _NET_WM_STATE", env=env).stdout)
        v.size(402, 510); time.sleep(1); p.kill(); time.sleep(1)
    x.kill()


def codex():
    global REQ
    # ---- 2. Codex's app-server
    c = next(p for p in json.load(open("lxios/LxTerm/programs.json"))["programs"] if p["id"] == "codex")["variants"]["any"]
    urllib.request.urlretrieve(c["url"], "/tmp/codex.tgz"); os.makedirs("/tmp/codex", exist_ok=True)
    tarfile.open("/tmp/codex.tgz").extractall("/tmp/codex", filter="fully_trusted")
    X = "/tmp/codex/bin/codex"
    print(sh(f"{X} --version; {X} app-server --help; {X} app-server generate-ts --out {OUT}/codex-ts; ls {OUT}/codex-ts {OUT}/codex-ts/v2 | wc -l"))

    REQ = []
    class API(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        def log_message(s, *a): pass
        def do_GET(s):
            b = b'{"models":[],"data":[]}'; s.send_response(200); s.send_header("content-length", str(len(b))); s.end_headers(); s.wfile.write(b)
        def do_POST(s):
            body = json.loads(s.rfile.read(int(s.headers.get("content-length") or 0)) or b"{}")
            REQ.append(s.path); tools = [t.get("name") or t.get("type") for t in body.get("tools", [])]
            print("API", s.path, "tools:", tools, flush=True)
            s.send_response(200); s.send_header("content-type", "text/event-stream"); s.send_header("connection", "close"); s.end_headers()
            def ev(d): s.wfile.write(f"event: {d['type']}\ndata: {json.dumps(d)}\n\n".encode()); s.wfile.flush()
            n = len(REQ); ev({"type": "response.created", "response": {"id": f"r{n}"}})
            if n == 1:
                name = next((t for t in ("exec_command", "shell_command", "shell") if t in tools), "exec_command")
                cmd = "touch /tmp/outside.txt && echo made"
                args = {"cmd": cmd} if name == "exec_command" else {"command": cmd if name == "shell_command" else ["bash", "-lc", cmd]}
                args |= {"sandbox_permissions": "require_escalated", "justification": "It writes outside the folder."}
                ev({"type": "response.output_item.done", "output_index": 0, "item": {"type": "function_call", "id": "f1", "call_id": "c1", "name": name, "arguments": json.dumps(args)}})
            else:
                ev({"type": "response.output_item.added", "output_index": 0, "item": {"type": "message", "id": f"m{n}", "role": "assistant", "content": []}})
                for w in ("Hello ", "from ", "Codex."): ev({"type": "response.output_text.delta", "item_id": f"m{n}", "output_index": 0, "content_index": 0, "delta": w})
                ev({"type": "response.output_item.done", "output_index": 0, "item": {"type": "message", "id": f"m{n}", "role": "assistant", "content": [{"type": "output_text", "text": "Hello from Codex."}]}})
            ev({"type": "response.completed", "response": {"id": f"r{n}", "usage": {"input_tokens": 1, "input_tokens_details": None, "output_tokens": 1, "output_tokens_details": None, "total_tokens": 2}}})
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 8766), API); threading.Thread(target=srv.serve_forever, daemon=True).start()
    os.makedirs("/tmp/ch", exist_ok=True); os.makedirs("/tmp/work", exist_ok=True)
    open("/tmp/ch/config.toml", "w").write('model = "gpt-5.5-codex"\nmodel_provider = "mock"\n[model_providers.mock]\nname = "mock"\nbase_url = "http://127.0.0.1:8766/v1"\nwire_api = "responses"\n')
    log = open(f"{OUT}/codex-talk.txt", "w")
    q = subprocess.Popen([X, "app-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(f"{OUT}/codex-err.txt", "w"), env=dict(os.environ, CODEX_HOME="/tmp/ch"))
    got = []
    def reader():
        for line in q.stdout:
            m = json.loads(line); got.append(m); log.write("<- " + json.dumps(m) + "\n"); log.flush()
            if "id" in m and "method" in m: send({"id": m["id"], "result": {"decision": "accept"}})
    def send(m): log.write("-> " + json.dumps(m) + "\n"); q.stdin.write((json.dumps(m) + "\n").encode()); q.stdin.flush()
    threading.Thread(target=reader, daemon=True).start()
    def ask(i, method, params, t=20):
        send({"id": i, "method": method, "params": params}); t0 = time.time()
        while time.time() - t0 < t:
            for m in got:
                if m.get("id") == i and "method" not in m: return m
            time.sleep(0.05)
        return {}
    ask(1, "initialize", {"clientInfo": {"name": "pocket_distro", "title": "Pocket Distro", "version": "1.0"}}); send({"method": "initialized"})
    ask(2, "account/read", {"refreshToken": False}); ask(3, "model/list", {})
    r = ask(4, "thread/start", {"cwd": "/tmp/work", "approvalPolicy": "on-request", "sandbox": "workspace-write"})
    tid = r.get("result", {}).get("thread", {}).get("id")
    ask(5, "turn/start", {"threadId": tid, "input": [{"type": "text", "text": "hello"}]})
    t0 = time.time()
    while time.time() - t0 < 60 and not any(m.get("method") == "turn/completed" for m in got): time.sleep(0.2)
    ask(6, "thread/list", {"limit": 10}); ask(7, "thread/resume", {"threadId": tid})
    ask(8, "account/login/start", {"type": "chatgpt"}); ask(9, "account/login/start", {"type": "chatgptDeviceCode"})
    q.kill(); log.close(); print(open(f"{OUT}/codex-err.txt").read()[-1500:])
    for l in open(f"{OUT}/codex-talk.txt"): print(l[:700].rstrip())


def widths():
    """Every Linux app on a phone's display (402x660), then a taller one: its window's place and
    smallest size (WM_NORMAL_HINTS). An app wider than the display cannot be maximized by JWM."""
    apps = {"thonny": "thonny", "gnumeric": "gnumeric", "abiword": "abiword", "writer": "libreoffice --writer", "gimp": "gimp",
            "sqlitebrowser": "sqlitebrowser", "mousepad": "mousepad", "geany": "geany", "meld": "meld", "qalculate": "qalculate-gtk",
            "wxmaxima": "wxmaxima", "librecad": "librecad", "filezilla": "filezilla", "dia": "dia", "ghex": "ghex",
            "mines": "/usr/games/sgt-mines", "pcmanfm": "pcmanfm /root", "dillo": "dillo"}
    pk = "thonny gnumeric abiword libreoffice-writer libreoffice-gtk3 gimp sqlitebrowser mousepad geany meld qalculate-gtk wxmaxima librecad filezilla dia ghex sgt-puzzles pcmanfm dillo"
    print(sh(f"sudo apt-get update -qq; sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends tigervnc-standalone-server x11-utils x11-xserver-utils jwm fonts-dejavu-core dbus-x11 imagemagick {pk} 2>&1 | tail -3", t=400).stdout, flush=True)
    rc = "/tmp/jwmrc"
    open(rc, "w").write('<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group><Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel></JWM>')
    q = dict(shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for i, a in enumerate(apps):
        subprocess.Popen(f"exec Xtigervnc :{20+i} -geometry 402x660 -depth 24 -SecurityTypes None -localhost yes -rfbport {5920+i}", **q)
    time.sleep(3)
    for i, (a, c) in enumerate(apps.items()):
        e = dict(os.environ, DISPLAY=f":{20+i}", NO_AT_BRIDGE="1", HOME=f"/tmp/h-{a}")
        os.makedirs(e["HOME"], exist_ok=True)
        subprocess.Popen(f"exec jwm -f {rc}", env=e, **q)
        subprocess.Popen(f"dbus-run-session -- {c}", env=e, **q)
    time.sleep(45)
    def look(tag):
        for i, a in enumerate(apps):
            d = f":{20+i}"
            print(f"== {a} {tag}", flush=True)
            for l in sh(f"xwininfo -display {d} -root -tree", t=10).stdout.splitlines():
                m = re.match(r"\s+(0x[0-9a-f]+) (.*?)\s+(\d+)x(\d+)\+(-?\d+)\+(-?\d+)", l)
                if not m or int(m[3]) < 60 or int(m[4]) < 60: continue
                h = sh(f"xprop -display {d} -id {m[1]} WM_NORMAL_HINTS WM_STATE", t=10).stdout
                if "window state" not in h: continue
                mn = re.search(r"minimum size: (\d+) by (\d+)", h)
                print("  ", m[2][:60], f"{m[3]}x{m[4]}+{m[5]}+{m[6]}", "min", mn.groups() if mn else None, flush=True)
            sh(f"import -display {d} -window root {OUT}/w-{a}-{tag}.png", t=15)
    look("402x660")
    for i in range(len(apps)): sh(f"xrandr -display :{20+i} --fb 402x780; xrandr -display :{20+i} -s 402x780", t=10)
    time.sleep(6)
    look("taller")


{"widths": widths, "display": display, "codex": codex}[WHAT]()
os._exit(0)
