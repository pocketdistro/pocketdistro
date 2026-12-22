#!/usr/bin/env python3
"""The same Linux app opened and killed again and again in one engine; when an opening hangs,
what every process of the engine waits for. usage: check-hang.py ROOT LXRUN APP SECONDS"""
import re, subprocess, sys, threading, time, os, signal
ROOT, LX, APP, SECS = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3], int(sys.argv[4])
PORT, CMD = {"mousepad": (7016, "mousepad"), "dillo": (7027, "dillo"), "mines": (7025, "/usr/games/sgt-mines")}[APP]
s = open("lxios/LxTerm/Distros.swift", encoding="utf-8").read()
s = s.split('helpers.append(("pocket-x", """\n', 1)[1].split('\n            """))', 1)[0]
s = "\n".join(l[12:] for l in s.split("\n")).replace("\\\\", "\\")
os.makedirs(ROOT + "/usr/local/bin", exist_ok=True)
open(ROOT + "/usr/local/bin/pocket-x", "w").write(s); os.chmod(ROOT + "/usr/local/bin/pocket-x", 0o755)
st = ROOT + "/var/lib/dpkg/status"; key = lambda t: re.search(r"^Package: (.*)$", t, re.M)[1]; all_ = {}
for f in [st] + [f"{ROOT}/var/lib/pocketdistro/dpkg/{i}.status" for i in ("x-base", APP)]:
    for t in open(f, encoding="utf-8").read().split("\n\n"):
        if t.strip(): all_[key(t)] = t.strip("\n")
open(st, "w", encoding="utf-8").write("\n\n".join(all_.values()) + "\n")
n = PORT - 7000
open(ROOT + "/tmp/s.sh", "w").write(f"""set -m
r=0
while :; do
  r=$((r+1)); t=$(date +%s)
  pocket-x {PORT} '' {CMD} > /tmp/out 2>&1 &
  p=$!; ok=
  while [ $(($(date +%s) - t)) -lt 50 ]; do
    sleep 1
    [ -S /tmp/.X11-unix/X{n} ] && DISPLAY=:{n} timeout 10 xwininfo -root -tree 2>/dev/null | grep -E '^ +0x' | grep -vi jwm | grep -qE '[0-9]{{3}}x[0-9]{{3}}' && {{ ok=1; break; }}
  done
  if [ -n "$ok" ]; then echo "@ok $r $(($(date +%s) - t))"; else echo "@hang $r"; tail -3 /tmp/out /tmp/pocket-x-{n}.log; for q in /proc/[0-9]*; do echo "${{q#/proc/}} $(cut -d' ' -f3-5,14 $q/stat 2>/dev/null) $(tr '\\0' ' ' < $q/cmdline 2>/dev/null | cut -c1-70)"; done; sleep 12; fi
  kill -9 -- -$p; wait 2>/dev/null; sleep 0.3
done
""")
t0 = time.time(); oks = []; hangs = 0
p = subprocess.Popen([LX, "-e", "HOME=/root", "-C", "/root", ROOT, "/bin/bash", "-l", "/tmp/s.sh"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
threading.Timer(SECS, lambda: p.send_signal(signal.SIGKILL)).start()
for l in p.stdout:
    l = l.decode(errors="replace").rstrip()
    if l.startswith("@ok"): oks.append(int(l.split()[2])); continue
    if re.match(r"\s*(\[(sys|sched|sig|unix|proc)|I/aoi|\d+:\d)", l): continue
    print(l[:200], flush=True)
    if l.startswith("@hang"):
        hangs += 1
        if hangs <= 2:
            if sys.platform == "darwin": o = subprocess.run(["sample", str(p.pid), "2"], capture_output=True, text=True).stdout.split("Total number in stack")[0]
            else: o = subprocess.run(["sudo", "gdb", "-p", str(p.pid), "-batch", "-ex", "thread apply all bt 12"], capture_output=True, text=True).stdout
            open(f"hang-{hangs}.txt", "w").write(o); print(f"(stacks: {len(o)} bytes)", flush=True)
print(f"{'FAIL' if hangs or not oks else 'PASS'} {APP}: {len(oks)} opened, {hangs} hung, seconds {sorted(oks)}, {time.time() - t0:.0f} s")
sys.exit(bool(hangs) or not oks)
