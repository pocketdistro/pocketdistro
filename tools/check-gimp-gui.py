#!/usr/bin/env python3
"""GIMP opened as the app opens it (its own pocket-x, gimprc and plug-in list) in the engine: what it
does in which second, and a picture of its display at the end. usage: ROOT LXRUN ARCHIVES SECONDS"""
import os, re, signal, subprocess, sys, threading, time
ROOT, LX, DIR, SECS = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3], int(sys.argv[4])
s = open("lxios/LxTerm/Distros.swift", encoding="utf-8").read()
s = s.split('helpers.append(("pocket-x", """\n', 1)[1].split('\n            """))', 1)[0]
s = "\n".join(l[12:] for l in s.split("\n")).replace("\\\\", "\\")
os.makedirs(ROOT + "/usr/local/bin", exist_ok=True)
open(ROOT + "/usr/local/bin/pocket-x", "w").write(s); os.chmod(ROOT + "/usr/local/bin/pocket-x", 0o755)
key = lambda t: tuple((re.search(rf"^{k}: (.*)$", t, re.M) or [0, ""])[1] for k in ("Package", "Architecture"))
st, all_ = ROOT + "/var/lib/dpkg/status", {}
for f in [st] + [f"{ROOT}/var/lib/pocketdistro/dpkg/{i}.status" for i in ("x-base", "gimp")]:
    for t in open(f, encoding="utf-8").read().split("\n\n"):
        if t.strip(): all_[key(t)] = t.strip("\n")
open(st, "w", encoding="utf-8").write("\n\n".join(all_.values()) + "\n")
open(ROOT + "/var/lib/pocketdistro/post-needed", "w").close()
g = ROOT + "/root/.config/GIMP/3.0"; os.makedirs(g, exist_ok=True)
subprocess.run(["cp", "tools/gimp-pluginrc.txt", g + "/pluginrc"], check=True)
open(g + "/gimprc", "w").write('(prev-language "C.UTF-8")\n(config-version "3.0.4")\n(show-welcome-dialog no)\n')
open(ROOT + "/tmp/pocket-x-14.size", "w").write("546x930")
open(ROOT + "/tmp/s.sh", "w").write(r'''
pocket-x 7014 'gimp' /usr/bin/gimp --verbose > /tmp/out-gimp 2>&1 &
last=""
while :; do sleep 5
  w=$(DISPLAY=:14 timeout 20 xwininfo -root -tree 2>/dev/null | grep -E '^ +0x' | grep -vE ' 1x1| 10x10' | sed 's/^ *0x[0-9a-f]* //' | cut -c1-110)
  [ "$w" != "$last" ] && { echo "WINDOWS"; echo "$w"; last="$w"; }
  if [ -f /tmp/shoot ]; then rm -f /tmp/shoot; DISPLAY=:14 xwd -root -silent -out /tmp/gimp.xwd; echo SHOT; fi
done
''')
t0 = time.time()
p = subprocess.Popen([LX, "-t", "-e", "HOME=/root", "-e", "LANG=C.UTF-8", "-C", "/root", ROOT, "/bin/bash", "-l", "/tmp/s.sh"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
say = lambda *a: print(f"{time.time() - t0:6.1f}", *a, flush=True)
def read():
    for l in p.stdout: say("  ", l.decode(errors="replace").rstrip()[:200])
def tail():
    n = 0
    while p.poll() is None:
        time.sleep(1)
        try: d = open(ROOT + "/tmp/out-gimp", "rb").read()
        except OSError: continue
        for l in d[n:].decode(errors="replace").split("\n"):
            if l.strip(): say("gimp:", l[:170])
        n = len(d)
def cpu():
    a = 0
    while p.poll() is None:
        time.sleep(20)
        try: f = open(f"/proc/{p.pid}/stat").read().rsplit(")", 1)[1].split()
        except OSError: return
        c = (int(f[11]) + int(f[12])) / 100; r = int(open(f"/proc/{p.pid}/statm").read().split()[1]) * 4 // 1024
        say(f"-- busy {(c - a) / 20:.1f} cores, {r} MB"); a = c
for f in (read, tail, cpu): threading.Thread(target=f, daemon=True).start()
while time.time() - t0 < SECS and p.poll() is None: time.sleep(1)
say("engine", "up" if p.poll() is None else f"ENDED {p.returncode}")
open(ROOT + "/tmp/shoot", "w").close(); time.sleep(20)
p.send_signal(signal.SIGKILL)
