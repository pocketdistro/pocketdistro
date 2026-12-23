#!/usr/bin/env python3
"""One Linux program as the app opens it, on the interpreter with the app's tables, shown through noVNC:
time to its window and until it is quiet, a click and keys, then its processor use while left alone.
    sudo python3 tools/gui-check.py ROOT LXRUN APP"""
import os, re, signal, socket, subprocess, sys, time
ROOT, LX, APP = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3]
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "aot-train-linuxapps.py")).read()
CMD = eval(re.search(r"CMD = (\{.*?\})", src, re.S).group(1))[APP].split()
JWM = ('<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group>'
       '<Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel></JWM>')
ENV = sum((["-e", e] for e in ("HOME=/root", "DISPLAY=127.0.0.1:1", "NO_AT_BRIDGE=1", "LANG=C.UTF-8", *os.environ.get("GUEST_ENV", "").split())), [])
T = os.sysconf("SC_CLK_TCK")
log = open("/tmp/app.log", "w")
def run(argv, out=subprocess.DEVNULL): return subprocess.Popen([LX] + ENV + [ROOT] + argv, stdout=out, stderr=out, env=dict(os.environ, LXRUN_QUIET="1"))
def cpu(p):
    f = open(f"/proc/{p.pid}/stat").read().rsplit(")", 1)[1].split()
    return (int(f[11]) + int(f[12])) / T
def windows():
    q = subprocess.run([LX, "-e", "DISPLAY=127.0.0.1:1", ROOT, "/bin/sh", "-c", "xwininfo -root -tree | grep '\"'"], capture_output=True, text=True, env=dict(os.environ, LXRUN_QUIET="1"))
    return [l.strip()[:90] for l in q.stdout.splitlines()]
def port(n, secs):
    t = time.time()
    while time.time() - t < secs:
        try: socket.create_connection(("127.0.0.1", n), 1).close(); return True
        except OSError: time.sleep(.2)
    return False
os.makedirs(f"{ROOT}/root/.config/pocket-x", exist_ok=True)
if os.environ.get("NO_BLINK"):
    for v in ("3.0", "4.0"):
        os.makedirs(f"{ROOT}/root/.config/gtk-{v}", exist_ok=True)
        open(f"{ROOT}/root/.config/gtk-{v}/settings.ini", "w").write("[Settings]\ngtk-cursor-blink=false\n")
open(f"{ROOT}/root/.config/pocket-x/jwmrc", "w").write(JWM + "\n")
x = run(["/usr/bin/Xtigervnc", ":1", "-geometry", "402x700", "-depth", "24", "-SecurityTypes", "None", "-localhost", "yes", "-rfbport", "5901", "-AlwaysShared", "-listen", "tcp", "-ac"])
print("X", port(6001, 60)); wm = run(["/usr/bin/jwm", "-f", "/root/.config/pocket-x/jwmrc"])
ws = run(["/usr/bin/python3", "/usr/bin/websockify", "--web", "/usr/share/novnc", "6080", "localhost:5901"]); print("page", port(6080, 200)); time.sleep(3)
bad = []
from playwright.sync_api import sync_playwright
with sync_playwright() as pw:
    pg = pw.chromium.launch().new_page(viewport={"width": 402, "height": 700})
    pg.goto("http://127.0.0.1:6080/vnc.html?autoconnect=true&resize=remote&reconnect=true", timeout=120000)
    pg.wait_for_function("() => { const c = document.querySelector('#noVNC_container canvas'); return c && c.width > 100; }", timeout=120000)
    base = set(windows()); t0 = time.time()
    if os.environ.get("WAY", "").startswith("trace"):
        import collections
        tf = open("/tmp/trace.txt", "w+")
        a = subprocess.Popen([LX, "-t"] + ENV + [ROOT, "/bin/sh", "-c", "exec " + " ".join(CMD)], stdout=tf, stderr=tf, env=dict(os.environ, LXRUN_QUIET="1"))
        time.sleep(25); pos = tf.seek(0, 2); time.sleep(5); end = tf.seek(0, 2)
        a.send_signal(signal.SIGUSR2); time.sleep(1); pg.screenshot(path=f"gui-{APP}-1.png")
        tf.seek(max(0, end - 60000)); tail = tf.read(200000)
        tf.seek(pos); part = tf.read(min(end - pos, 60000000))
        open("trace-tail.txt", "w").write(tail); open("trace-5s.txt", "w").write(part[:4000000])
        print("5 s:", len(part), "bytes"); print(collections.Counter(re.sub(r"0x[0-9a-f]+|-?[0-9]+(\\.[0-9]+)?", "N", l)[:70] for l in part.splitlines()).most_common(40))
        os.system("cp /tmp/trace.txt . && head -c 6000000 trace.txt > trace-head.txt"); a.kill(); sys.exit(0)
    a = run(["/bin/sh", "-c", "exec " + " ".join(CMD)], log)   # (through the shell: LibreOffice is a script)
    hist, win, ready = [], None, None
    while time.time() - t0 < 240 and a.poll() is None:
        time.sleep(.25); hist.append((time.time() - t0, cpu(a)))
        if win is None and len(hist) % 4 == 0 and set(windows()) - base: win = time.time() - t0
        old = [h for h in hist if hist[-1][0] - h[0] >= 3]
        if win and old and hist[-1][1] - old[-1][1] < .3: ready = old[-1][0]; break      # (3 s with under a tenth of a core)
    start_cpu = hist[-1][1]; pg.screenshot(path=f"gui-{APP}-1.png")
    if not win: bad.append("no window")
    if not ready: bad.append("never quiet in 240 s")
    if os.environ.get("TURNS"):      # the window's size changes as when a phone is turned: does the program follow each time?
        W = int(os.environ["TURNS"]); fill = """() => { const c = document.querySelector('#noVNC_container canvas'), x = c.getContext('2d'), h = c.height, w = c.width;
          const black = d => { for (let i = 0; i < d.length; i += 4) if (d[i] + d[i+1] + d[i+2]) return false; return true; };
          let n = 0; while (n < h && black(x.getImageData(0, h - 1 - n, w, 1).data)) n++; let r = 0; while (r < w && black(x.getImageData(w - 1 - r, 0, 1, h).data)) r++;
          return [w, h, n, r]; }"""
        WAY = os.environ["WAY"]
        # hold: the page tells the display a new size only when it has been the same for 0.7 s
        if WAY == "hold": pg.evaluate("""() => { const b = document.getElementById('noVNC_container'); let r = b.getBoundingClientRect(), t = 0;
          window.addEventListener('resize', () => { if (!t) { b.style.width = r.width + 'px'; b.style.height = r.height + 'px'; b.style.flex = 'none'; }
            clearTimeout(t); t = setTimeout(() => { t = 0; b.style.width = b.style.height = b.style.flex = ''; r = b.getBoundingClientRect(); }, 700); }, true); }""")
        nudge = lambda px, ms: pg.evaluate("([px, ms]) => { const b = document.getElementById('noVNC_container'); b.style.height = (b.getBoundingClientRect().height - px) + 'px'; setTimeout(() => { b.style.height = ''; }, ms); }", [px, ms])
        n = missed = healed = 0; pg.mouse.move(W // 2, 60)
        for k in range(44):
            gap = (0, .15, .3, .45)[k % 4]
            pg.set_viewport_size({"width": W, "height": 700}); time.sleep(3.5)
            pg.set_viewport_size({"width": W + 12, "height": 338}); time.sleep(gap); pg.set_viewport_size({"width": W + 12, "height": 383})
            time.sleep(4.5); r = pg.evaluate(fill); n += 1
            if r[2] > 2 or r[3] > 2 or r[1] != 383:
                missed += 1; print(f"TURN gap {gap}: {r}", flush=True)
                if WAY == "restart": run(["/usr/bin/jwm", "-restart"]).wait()
                elif WAY == "nudge1": nudge(1, 1500)
                elif WAY == "nudge4s": nudge(8, 4000)
                time.sleep(8); r = pg.evaluate(fill); ok = r[2] <= 2 and r[3] <= 2 and r[1] == 383; healed += ok
                print(f"  after {WAY}: {r} {'healed' if ok else 'STILL'}", flush=True)
        print(f"TURNS {APP} {WAY}: {n} turns, {missed} missed, {healed} healed"); sys.exit(0)
    c0 = cpu(a) if a.poll() is None else 0
    pg.mouse.click(200, 350); time.sleep(1); pg.keyboard.type("12+34 hello", delay=60); time.sleep(4)
    pg.screenshot(path=f"gui-{APP}-2.png")
    if a.poll() is not None: bad.append(f"ended by itself ({a.returncode})")
    else:
        used = cpu(a) - c0; time.sleep(15); c1, x1, t1 = cpu(a), cpu(x), time.time(); time.sleep(30)
        if a.poll() is None:
            idle, idlex = [100 * d / (time.time() - t1) for d in (cpu(a) - c1, cpu(x) - x1)]
            if idle + idlex > 8: bad.append("busy while left alone")
        else: bad.append("ended while left alone"); idle = idlex = -1
        f = lambda v: "never" if v is None else f"{v:.1f} s"
        print(f"== {APP}: window {f(win)}, ready {f(ready)}, start cpu {start_cpu:.1f} s, a click and 11 keys {used:.1f} s cpu, left alone {idle:.1f}% + screen {idlex:.1f}%, {'OK' if not bad else 'LOOK: ' + ', '.join(bad)}", flush=True)
if a.poll() is not None: print(f"== {APP}: LOOK: " + ", ".join(bad))
print("threads:", sorted(((int(f[11]) + int(f[12])) / T, t) for t in os.listdir(f"/proc/{a.pid}/task") for f in [open(f"/proc/{a.pid}/task/{t}/stat").read().rsplit(")", 1)[1].split()])[-5:] if a.poll() is None else "gone")
print("windows:", sorted(set(windows()) - base)); print("log:", open("/tmp/app.log", errors="replace").read()[-900:])
for p in (a, ws, wm, x):
    if p.poll() is None: p.kill()
sys.exit(bool(bad))
