#!/usr/bin/env python3
"""Linux apps opened one right after the other, and again after the app was killed: in the engine,
with the app's own pocket-x (Distros.swift) and ready-made archives (their caches not made yet).
usage: check-two.py ROOT LXRUN DIR-OF-ARCHIVES together|killed"""
import os, re, signal, subprocess, sys, threading, time
ROOT, LX, DIR, WHAT = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3], sys.argv[4]
APPS = {"qalculate": (7019, "qalculate-gtk", "qalculate-gtk"), "pcmanfm": (7026, "pcmanfm", "pcmanfm /root")}
s = open("lxios/LxTerm/Distros.swift", encoding="utf-8").read()
s = s.split('helpers.append(("pocket-x", """\n', 1)[1].split('\n            """))', 1)[0]
s = "\n".join(l[12:] for l in s.split("\n")).replace("\\\\", "\\")
os.makedirs(ROOT + "/usr/local/bin", exist_ok=True)
open(ROOT + "/usr/local/bin/pocket-x", "w").write(s); os.chmod(ROOT + "/usr/local/bin/pocket-x", 0o755)
key = lambda t: tuple((re.search(rf"^{k}: (.*)$", t, re.M) or [0, ""])[1] for k in ("Package", "Architecture"))
st, all_ = ROOT + "/var/lib/dpkg/status", {}
for f in [st] + [f"{ROOT}/var/lib/pocketdistro/dpkg/{i}.status" for i in ("x-base", *APPS)]:
    for t in open(f, encoding="utf-8").read().split("\n\n"):
        if t.strip(): all_[key(t)] = t.strip("\n")
open(st, "w", encoding="utf-8").write("\n\n".join(all_.values()) + "\n")
open(ROOT + "/var/lib/pocketdistro/post-needed", "w").close()
LOOK = r'''look() { for n in $NS; do echo "@$(( $(date +%s) - T0 )) :$n $(DISPLAY=:$n timeout 8 xwininfo -root -tree 2>/dev/null | grep -E '^ +0x' | grep -vE ' 1x1| 10x10' | grep -vi 'jwm' | grep -cE '[0-9]{3}x[0-9]{3}') windows"; done; }
'''
def run(name, script, secs, stop):
    """The script in the engine for `secs` at most; ends early once `stop` windows are there."""
    print(f"=== {name}", flush=True); t = time.time(); peak = [0]; shown = {}
    open(ROOT + "/tmp/s.sh", "w").write(LOOK + script)
    p = subprocess.Popen([LX, "-t", "-e", "HOME=/root", "-C", "/root", ROOT, "/bin/bash", "-l", "/tmp/s.sh"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    def rss():
        while p.poll() is None:
            r = subprocess.run(["ps", "-o", "rss=", "-p", str(p.pid)], capture_output=True, text=True).stdout.strip()
            if r: peak[0] = max(peak[0], int(r) // 1024)
            time.sleep(1)
    def read():
        for l in p.stdout:
            l = l.decode(errors="replace").rstrip(); m = re.match(r"@(\d+) :(\d+) (\d+) windows", l)
            if m:
                if int(m[3]) and m[2] not in shown: shown[m[2]] = int(m[1]); print(f"   :{m[2]} has its window after {m[1]} s", flush=True)
            elif l.strip() and not re.match(r"\s*(\[(sys|sched|sig|unix|proc)|I/aoi|\d+:\d)", l): print("  ", l[:260], flush=True)
    for f in (rss, read): threading.Thread(target=f, daemon=True).start()
    while time.time() - t < secs and p.poll() is None and len(shown) < stop: time.sleep(0.5)
    ok = len(shown) >= stop
    print(f"{'PASS' if ok else 'FAIL'} {name}: {shown}, {time.time() - t:.0f} s, engine {'up' if p.poll() is None else f'ENDED {p.returncode}'}, peak {peak[0]} MB", flush=True)
    if not ok:
        for f in sorted(os.listdir(ROOT + "/tmp")):
            if f.startswith(("pocket-x-", "out-")): print("--", f, "\n", open(f"{ROOT}/tmp/{f}", errors="replace").read()[-900:], flush=True)
    p.send_signal(signal.SIGKILL); p.wait(); return ok
def lose(app):
    """What two installs at once leave: the other's records written over this one's; then apt cut off."""
    mine = {key(t) for t in open(f"{ROOT}/var/lib/pocketdistro/dpkg/{app}.status", encoding="utf-8").read().split("\n\n") if t.strip()}
    keep = [t for k, t in all_.items() if k not in mine]
    open(st, "w", encoding="utf-8").write("\n\n".join(keep) + "\n"); print("records lost:", len(all_) - len(keep), flush=True)
start = lambda a: "pocket-x %d '%s' %s > /tmp/out-%s 2>&1 &\n" % (*APPS[a], a)
wait = "while :; do sleep 4; look; done\n"
bad = 0
if WHAT == "together":
    bad += not run("both, one right after the other", f"T0=$(date +%s); NS='19 26'\n{start('qalculate')}sleep 1\n{start('pcmanfm')}{wait}", 280, 2)
elif WHAT == "lost":
    lose("pcmanfm")
    run("pcmanfm, its records lost, cut off after 45 s", f"T0=$(date +%s); NS=26\n{start('pcmanfm')}{wait}", 45, 1)
    print("step file:", open(ROOT + "/tmp/pocket-x-26.step").read().strip())
    left = {key(t): t for t in open(st, encoding="utf-8").read().split("\n\n") if t.strip()}     # (LinuxAppStore.repair)
    for i in ("x-base", "pcmanfm"):
        for t in open(f"{ROOT}/var/lib/pocketdistro/dpkg/{i}.status", encoding="utf-8").read().split("\n\n"):
            if t.strip() and "\nStatus: install ok installed" not in left.get(key(t), ""): left[key(t)] = t.strip("\n")
    open(st, "w", encoding="utf-8").write("\n\n".join(t.strip("\n") for t in left.values()) + "\n")
    bad += not run("pcmanfm, repaired and opened again", f"T0=$(date +%s); NS=26\n{start('pcmanfm')}{wait}", 60, 1)
else:
    bad += not run("pcmanfm, first open", f"T0=$(date +%s); NS=26\n{start('pcmanfm')}{wait}", 140, 1)
    print("sockets left:", subprocess.run(f"ls -la '{ROOT}/tmp' '{ROOT}/tmp/.X11-unix' '{ROOT}/root/.config' 2>/dev/null | cut -c1-120", shell=True, capture_output=True, text=True).stdout)
    bad += not run("pcmanfm, after the app was killed", f"T0=$(date +%s); NS=26\n{start('pcmanfm')}{wait}", 140, 1)
sys.exit(bad)
