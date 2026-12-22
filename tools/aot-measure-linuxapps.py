#!/usr/bin/env python3
"""How long the Linux apps take to be ready with different sets of tables (tools/aot-build-linuxapps.sh):
from the start until the app has a window and has been quiet for 2 s; and the processor time it took.
    python3 tools/aot-measure-linuxapps.py ROOT NAME=LXRUN[,NAME=LXRUN...] APP..."""
import os, re, signal, socket, statistics, subprocess, sys, time
ROOT = sys.argv[1]; BIN = dict(x.split("=") for x in sys.argv[2].split(",")); APPS = sys.argv[3:]
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "aot-train-linuxapps.py")).read()
CMD = eval(re.search(r"CMD = (\{.*?\})", src, re.S).group(1))
ENV = ["-e", "HOME=/root", "-e", "DISPLAY=127.0.0.1:1", "-e", "NO_AT_BRIDGE=1", "-e", "LANG=C.UTF-8"]
T = os.sysconf("SC_CLK_TCK")
def run(b, argv): return subprocess.Popen([b] + ENV + [ROOT] + argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, LXRUN_QUIET="1"))
def cpu(p):
    try: f = open(f"/proc/{p.pid}/stat").read().rsplit(")", 1)[1].split()
    except OSError: return 0
    return (int(f[11]) + int(f[12])) / T
def stop(p):
    p.send_signal(signal.SIGTERM)
    try: p.wait(8)
    except Exception: p.kill(); p.wait()
def windows(b):
    q = subprocess.run([b, "-e", "DISPLAY=127.0.0.1:1", ROOT, "/bin/sh", "-c", "xwininfo -root -tree | grep -c '\"'"], capture_output=True, text=True, env=dict(os.environ, LXRUN_QUIET="1"))
    return int(q.stdout.strip() or 0)
res = {}
for rnd in range(4):
    for n, b in BIN.items():
        subprocess.run(f"rm -f {ROOT}/tmp/.X1-lock {ROOT}/tmp/.X11-unix/X1", shell=True)
        x = run(b, ["/usr/bin/Xtigervnc", ":1", "-geometry", "402x700", "-depth", "24", "-SecurityTypes", "None", "-localhost", "yes", "-rfbport", "5901", "-listen", "tcp", "-ac"])
        for _ in range(200):
            try: socket.create_connection(("127.0.0.1", 6001), 1).close(); break
            except OSError: time.sleep(0.1)
        wm = run(b, ["/usr/bin/jwm", "-f", "/root/.config/pocket-x/jwmrc"]); time.sleep(1.5)
        for app in APPS:
            base = windows(b); t0 = time.time(); c = CMD[app].split()
            a = run(b, c if c[0].startswith("/") else ["/bin/sh", "-c", "exec " + CMD[app]])
            hist = []; ready = None
            while time.time() - t0 < 60:
                time.sleep(0.1); hist.append((time.time(), cpu(a)))
                old = [h for h in hist if hist[-1][0] - h[0] >= 2]
                if old and hist[-1][1] - old[-1][1] < 0.08 and hist[-1][1] > 0.3 and windows(b) > base:
                    end = hist[-1][1]; ready = next(h[0] for h in hist if end - h[1] < 0.08) - t0; break
            if rnd: res.setdefault((app, n), []).append((ready or 60, cpu(a)))   # (the first round fills caches)
            stop(a); time.sleep(0.3)
        stop(wm); stop(x)
for app in APPS:
    print("== ready", app + ":", "; ".join(f"{n} {statistics.median(r[0] for r in res[app, n]):.1f} s (cpu {statistics.median(r[1] for r in res[app, n]):.1f}) {[round(r[0], 1) for r in res[app, n]]}" for n in BIN), flush=True)
