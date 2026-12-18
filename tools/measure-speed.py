#!/usr/bin/env python3
"""How much would downloadable pre-decoded data save? A few everyday jobs in the Debian root,
each timed on three builds of the interpreter:

  nodc    every instruction word decoded down the pattern chain (decode cache off)
  interp  the decode cache on: a word seen before jumps straight to its code (the app today,
          without its AOT tables)
  aot     interp plus the AOT tables the app carries

and counted once on a build that reports decode-cache hits and misses (AOI_DCSTAT). A miss is
the only decode pre-decoded data could skip, so its best case is
    (nodc - interp) * misses / (hits + misses)
the decode time of the misses alone, against the job's whole time.

usage: sudo python3 tools/measure-speed.py DEBIAN_ROOT BUILD_DIR   (BUILD_DIR holds lxrun-nodc,
lxrun-interp, lxrun-aot, lxrun-interp-stat, lxrun-aot-stat)
"""
import importlib.util, json, os, re, statistics, subprocess, sys, time

ROOT, BUILD = sys.argv[1], os.path.abspath(sys.argv[2])
HERE = os.path.dirname(os.path.abspath(__file__))

# install programs as the app does, with the programs test's own code
sys.argv = [sys.argv[0], ROOT, os.path.join(BUILD, "lxrun-aot")]
spec = importlib.util.spec_from_file_location("tp", os.path.join(HERE, "test-programs.py"))
tp = importlib.util.module_from_spec(spec); spec.loader.exec_module(tp)

JOBS = [
    ("bash start", "bash -c true"),
    ("python start", "python3 -c pass"),
    ("python loop", "python3 -c 's=0\nfor i in range(1500000): s+=i*i%7\nprint(s)'"),
    ("ripgrep", "rg -c import /usr/lib/python3* | wc -l"),
    ("apt-cache", "apt-cache search python3 | wc -l"),
    ("node start", "node -e 0"),
    ("claude --version", "claude --version"),
    ("apt install git", "apt-get install -y -qq --reinstall /tmp/debs/git_*.deb >/dev/null 2>&1; echo $?"),
    ("git add+commit", "cd /tmp && rm -rf gr && mkdir gr && cp -r /usr/lib/python3.*/[a-h]* gr/ && cd gr && git init -q && git add -A && git -c user.name=t -c user.email=a@b commit -qm x && git ls-files | wc -l"),
    ("git status+log", "cd /tmp/gr && git status --short | wc -l && git log --stat | wc -l"),
]
SETUP = ("apt-get update -qq >/dev/null 2>&1; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq libatomic1 git >/dev/null 2>&1; "
         "mkdir -p /tmp/debs && cd /tmp/debs && apt-get download git >/dev/null 2>&1; "
         "mkdir -p /root/work && printf '{\"hasCompletedOnboarding\":true,\"theme\":\"dark\"}' > /root/.claude.json; ls /tmp/debs")
TYPED = "hello can you explain this folder"
RUNS = 3


def run(lx, cmd):
    t0 = time.time()
    p = subprocess.run([os.path.join(BUILD, lx), "-e", "LANG=C.UTF-8", "-e", "HOME=/root", ROOT, "/bin/sh", "-c", cmd],
                       capture_output=True, timeout=1800)
    return time.time() - t0, p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def claude_ui(lx):
    """Claude Code on the app's terminal: start until the screen settles, then each typed key:
    seconds to the first byte back (echo) and to the screen going quiet for 0.3 s (redraw done)."""
    tp.LXRUN = os.path.join(BUILD, "lxrun-" + lx)
    t = tp.Term(["/usr/local/bin/claude"], (), "/root/work")
    r = {"ready_s": t.settle(3.0, 300)}
    echo, done = [], []
    for c in TYPED:
        n = t.size(); t0 = time.time(); t.send(c)
        while time.time() - t0 < 20 and t.size() == n: time.sleep(0.005)
        if t.size() == n: echo.append(None); done.append(None); continue
        echo.append(time.time() - t0)
        while time.time() - t.last < 0.3: time.sleep(0.01)
        done.append(t.last - t0)
    e = [x for x in echo if x is not None]; d = [x for x in done if x is not None]
    r["first"] = round(e[0], 3) if e else None
    r["echo_med"] = round(statistics.median(e[1:]), 3) if len(e) > 1 else None
    r["done_med"] = round(statistics.median(d[1:]), 3) if len(d) > 1 else None
    r["tail"] = t.text()[-300:]
    t.close()
    return r


def main():
    for pid in ("ripgrep", "node", "claude"):
        p = next(x for x in tp.PROGRAMS if x["id"] == pid)
        print(f"installed {pid} {tp.install(p)}", flush=True)
    print("setup:", run("lxrun-aot", SETUP)[2].strip(), flush=True)
    results = []
    for lx in ("nodc", "interp", "aot"):
        r = claude_ui(lx); r["job"] = "claude typing " + lx; results.append(r)
        print(f"claude UI {lx:7} ready {r['ready_s']} s | per key: echo {r['echo_med']} s, redraw done {r['done_med']} s (median of {len(TYPED)}) | first key {r['first']}", flush=True)
    for name, cmd in JOBS:
        r = {"job": name}
        dt, rc, out, err = run("lxrun-aot", cmd)                   # warm the file cache, check it works
        r["check"] = {"rc": rc, "out": out.strip()[-120:], "err": err.strip()[-300:]}
        for lx in ("nodc", "interp", "aot"):
            ts = [run("lxrun-" + lx, cmd)[0] for _ in range(RUNS)]
            r[lx] = round(min(ts), 3)
        for lx in ("interp-stat", "aot-stat"):
            err = run("lxrun-" + lx, cmd)[3]
            h = sum(int(x) for x in re.findall(r"\[dcstat\] hits (\d+)", err))
            m = sum(int(x) for x in re.findall(r"misses (\d+)", err))
            r[lx] = {"hits": h, "misses": m}
        s = r["interp-stat"]; n = s["hits"] + s["misses"]
        r["decode_s"] = round(max(r["nodc"] - r["interp"], 0), 3)
        r["predecoded_best_s"] = round(r["decode_s"] * s["misses"] / n, 4) if n else None
        r["predecoded_best_pct"] = round(100 * r["predecoded_best_s"] / r["interp"], 2) if n and r["interp"] else None
        r["aot_gain_pct"] = round(100 * (r["interp"] - r["aot"]) / r["interp"], 1) if r["interp"] else None
        print(f"{name:17} nodc {r['nodc']:7.2f}  interp {r['interp']:7.2f}  aot {r['aot']:7.2f} s | "
              f"insns {n:>12,}  misses {s['misses']:>8,} | pre-decoded best {r['predecoded_best_s']} s "
              f"({r['predecoded_best_pct']} %) | AOT -{r['aot_gain_pct']} % | rc {rc} {r['check']['out'][-40:]!r} {r['check']['err'][-80:]!r}", flush=True)
        results.append(r)
    json.dump(results, open("measure-speed.json", "w"), indent=1)


if __name__ == "__main__":
    main()
