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
]
RUNS = 3


def run(lx, cmd):
    t0 = time.time()
    p = subprocess.run([os.path.join(BUILD, lx), "-e", "LANG=C.UTF-8", "-e", "HOME=/root", ROOT, "/bin/sh", "-c", cmd],
                       capture_output=True, timeout=1800)
    return time.time() - t0, p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def main():
    for pid in ("ripgrep", "node", "claude"):
        p = next(x for x in tp.PROGRAMS if x["id"] == pid)
        print(f"installed {pid} {tp.install(p)}", flush=True)
    results = []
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
              f"({r['predecoded_best_pct']} %) | AOT -{r['aot_gain_pct']} % | rc {rc}", flush=True)
        results.append(r)
    json.dump(results, open("measure-speed.json", "w"), indent=1)


if __name__ == "__main__":
    main()
