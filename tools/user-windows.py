#!/usr/bin/env python3
"""Programs the app does not know, as its user starts them: from a tab (a display comes when the program wants
one) or from its icon (pocket-x-screen COMMAND). On the interpreter with the app's tables, shown through noVNC.
    sudo python3 tools/user-windows.py ROOT LXRUN tab|icon NAME COMMAND..."""
import os, re, subprocess, sys, time
ROOT, LX, WAY, NAME, CMD = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3], sys.argv[4], " ".join(sys.argv[5:])
for s in ("pocket-x", "pocket-x-screen"):
    subprocess.run([sys.executable, "tools/guest-script.py", s, f"{ROOT}/usr/local/bin/{s}"], check=True); os.chmod(f"{ROOT}/usr/local/bin/{s}", 0o755)
N = 41; tmp = lambda k: f"{ROOT}/tmp/pocket-x-{N}.{k}"
for k in ("step", "window", "size", "log"):
    if os.path.exists(tmp(k)): os.remove(tmp(k))
open(tmp("size"), "w").write("402x700")
env = "export SDL_AUDIODRIVER=dummy NO_AT_BRIDGE=1 GSK_RENDERER=cairo; "
if WAY == "tab":   # the program first, as in a tab; its display a second later, as the app starts it
    sh = env + f"(sleep 1; pocket-x {7000+N} '' pocket-x-screen) > /tmp/screen.out 2>&1 & export DISPLAY=:{N}; cd /root; {CMD} > /tmp/prog.out 2>&1 & p=$!; wait $p; echo program-ended $? >> /tmp/prog.out; wait"
else: sh = env + f"pocket-x {7000+N} '' pocket-x-screen {CMD} > /tmp/screen.out 2>&1"
t0 = time.time()
a = subprocess.Popen([LX, "-e", "HOME=/root", ROOT, "/bin/bash", "-c", sh], env=dict(os.environ, LXRUN_QUIET="1", LXRUN_DISPLAY=str(N)))
read = lambda f: open(f, errors="replace").read().strip() if os.path.exists(f) else ""
opened = None
while time.time() - t0 < 240 and a.poll() is None:
    if read(tmp("step")) == "open": opened = time.time() - t0; break
    if read(tmp("step")) in ("ended", "failed"): break
    time.sleep(.3)
print(f"== {NAME}: window after {opened and round(opened, 1)} s, step {read(tmp('step'))}, needs {read(tmp('window'))}", flush=True)
from playwright.sync_api import sync_playwright
if opened:
    with sync_playwright() as pw:
        pg = pw.chromium.launch().new_page(viewport={"width": 402, "height": 700})
        for k in range(60):
            try: pg.goto(f"http://127.0.0.1:{7000+N}/vnc.html?autoconnect=true&resize=remote&reconnect=true", timeout=20000); break
            except Exception: time.sleep(1)
        time.sleep(float(os.environ.get("REST", "20"))); pg.screenshot(path=f"user-{NAME}-1.png"); print("needs", read(tmp("window")))
        for k in ("ArrowUp", "ArrowLeft"): pg.keyboard.press(k); time.sleep(.6)
        time.sleep(2); pg.screenshot(path=f"user-{NAME}-2.png")
        pg.keyboard.down("Alt"); pg.keyboard.press("F4"); pg.keyboard.up("Alt"); t1 = time.time()
        while time.time() - t1 < 80 and read(tmp("step")) != "ended": time.sleep(.3)
        pg.screenshot(path=f"user-{NAME}-3.png"); print(f"   closed: step {read(tmp('step'))} after {time.time() - t1:.1f} s; left:", os.path.exists(tmp("window")))
print("   program:", read(f"{ROOT}/tmp/prog.out")[-700:]); print("   screen:", read(f"{ROOT}/tmp/screen.out")[-700:])
if a.poll() is None:
    try: a.wait(15); print("   all ended")
    except subprocess.TimeoutExpired: print("   STILL RUNNING"); a.kill()
