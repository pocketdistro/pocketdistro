#!/usr/bin/env python3
"""Training runs for the Linux apps' tables (tools/aot-build-linuxapps.sh): the X server, the
window manager, websockify and each app run as Pocket Distro runs them (pocket-x), each in an
lxrun of its own under LXRUN_PROF (it samples the main process), while Chromium shows the app
through noVNC and a finger clicks, types and resizes the window, so the server's drawing and
VNC encoding, GTK/cairo/pango/Tk's layout and drawing are what gets sampled.

    python3 tools/aot-train-linuxapps.py ROOT LXRUN PROFDIR APP...
APP: an id of tools/linux-apps.py's APPS (its archive already unpacked into ROOT)."""
import os, signal, subprocess, sys, time

ROOT, LXRUN, PROF = sys.argv[1], sys.argv[2], sys.argv[3]
APPS = sys.argv[4:]
CMD = {"thonny": "thonny", "gnumeric": "gnumeric", "abiword": "abiword", "writer": "/usr/lib/libreoffice/program/soffice.bin --writer --norestore",
       "gimp": "/usr/bin/gimp", "sqlitebrowser": "sqlitebrowser", "mousepad": "mousepad", "geany": "geany", "meld": "meld",
       "qalculate": "qalculate-gtk", "wxmaxima": "wxmaxima", "librecad": "librecad", "filezilla": "filezilla", "dia": "dia",
       "ghex": "ghex", "mines": "/usr/games/sgt-mines", "pcmanfm": "pcmanfm /root", "dillo": "dillo"}
os.makedirs(PROF, exist_ok=True)
ENV = ["-e", "HOME=/root", "-e", "DISPLAY=127.0.0.1:1", "-e", "NO_AT_BRIDGE=1", "-e", "LANG=C.UTF-8"]


def run(name, argv):
    log = open(f"/tmp/train-{name}.log", "w")
    return subprocess.Popen([LXRUN] + ENV + [ROOT] + argv, stdout=log, stderr=subprocess.STDOUT,
                            env=dict(os.environ, LXRUN_PROF=f"{PROF}/{name}.prof", LXRUN_QUIET="1"))


def stop(p):
    if p.poll() is None:
        p.send_signal(signal.SIGTERM)                               # (the profile is written then)
        try: p.wait(60)
        except Exception: p.kill()


def named_windows():
    q = subprocess.run([LXRUN, "-e", "DISPLAY=127.0.0.1:1", ROOT, "/bin/sh", "-c", "xwininfo -root -tree | grep -c '\"'"],
                       capture_output=True, text=True, env=dict(os.environ, LXRUN_QUIET="1"))
    try: return int(q.stdout.strip() or 0)
    except ValueError: return 0


subprocess.run(f"rm -f {ROOT}/tmp/.X1-lock {ROOT}/tmp/.X11-unix/X1", shell=True)
os.makedirs(f"{ROOT}/root/.config/pocket-x", exist_ok=True)
open(f"{ROOT}/root/.config/pocket-x/jwmrc", "w").write(
    '<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group>'
    '<Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel></JWM>\n')
x = run("xserver", ["/usr/bin/Xtigervnc", ":1", "-geometry", "1024x768", "-depth", "24", "-SecurityTypes", "None",
                     "-localhost", "yes", "-rfbport", "5901", "-AlwaysShared", "-listen", "tcp", "-ac"])
import socket
for _ in range(600):                                              # (each lxrun has its own unix sockets: X over TCP)
    try: socket.create_connection(("127.0.0.1", 6001), 1).close(); break
    except OSError: time.sleep(0.5)
wm = run("jwm", ["/usr/bin/jwm", "-f", "/root/.config/pocket-x/jwmrc"])
ws = run("websockify", ["/usr/bin/python3", "/usr/bin/websockify", "--web", "/usr/share/novnc", "6080", "localhost:5901"])
t0 = time.time()
while time.time() - t0 < 300:                                     # (Python, interpreted: up to minutes)
    try: socket.create_connection(("127.0.0.1", 6080), 2).close(); break
    except OSError: time.sleep(1)
print(f"== websockify answers after {time.time() - t0:.0f} s", flush=True)

from playwright.sync_api import sync_playwright
with sync_playwright() as pw:
    br = pw.chromium.launch()
    for app in APPS:
        cmd = CMD[app].split()
        base = named_windows()
        t0 = time.time()
        a = run(f"app-{app}", ["/bin/sh", "-c", "exec " + " ".join(cmd)] if not cmd[0].startswith("/") else cmd)
        pg = br.new_page(viewport={"width": 900, "height": 1000})
        try:
            pg.goto("http://127.0.0.1:6080/vnc.html?autoconnect=true&resize=remote&reconnect=true", timeout=180000)
            pg.wait_for_function("() => { const c = document.querySelector('#noVNC_container canvas'); return c && c.width > 100 && !/Disconnected|Connecting/.test(document.title); }", timeout=120000)
            for _ in range(240):                                    # its window (up to 2 minutes, interpreted)
                if named_windows() > base: break
                time.sleep(0.5)
            up = time.time() - t0
            time.sleep(6)
            for k in range(3):                                      # a finger: clicks, typing, the window resized
                pg.mouse.click(450, 400 + 40 * k); time.sleep(1)
                pg.keyboard.type("hello pocket distro 123 "); time.sleep(2)
                pg.mouse.wheel(0, 400); time.sleep(1)
            pg.set_viewport_size({"width": 1200, "height": 700}); time.sleep(8)
            pg.set_viewport_size({"width": 700, "height": 1100}); time.sleep(8)
            pg.keyboard.press("Escape"); time.sleep(2)
            print(f"== trained {app}: window after {up:.1f} s (windows {base} -> {named_windows()})", flush=True)
            try: pg.screenshot(path=f"linuxapps-train-{app}.png")
            except Exception: pass
        except Exception as e:
            print(f"== trained {app}: {str(e)[:200]}", flush=True)
            time.sleep(60)                                          # (it still runs a while: its start is sampled)
        pg.close()
        stop(a)
        print(f"   {app} log: " + open(f"/tmp/train-app-{app}.log", errors="replace").read()[-1200:].replace("\n", "\n      "), flush=True)
    br.close()
for p in (ws, wm, x): stop(p)
print("== profiles:", sorted(os.listdir(PROF)), flush=True)
