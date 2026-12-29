#!/usr/bin/env python3
"""Compare two lxrun builds in alternating order. Use isolated arm64 rootfs copies.

Example on a Linux/arm64 host:
    cc -O2 -static tests/linux/bench_ops.c -o build/bench_ops
    python3 tests/linux/bench_compare.py --before build/old-lxrun --after build/lxrun \
        --debian build/debian --alpine build/alpine --probe build/bench_ops --snapshot \
        --python-root build/debian --output build/timings.json

Each workload gets one unrecorded warmup per build. The C probe measures just
the operations, the other cases measure wall time including command startup.
"""
import argparse
import json
import math
import os
from pathlib import Path
import platform
import shutil
from statistics import median
import subprocess
import tempfile
import time


def compare(args):
    builds = {"before": args.before.resolve(), "after": args.after.resolve()}
    data = {"platform": platform.platform(), "aot": args.aot, "milliseconds": {}}
    env = dict(os.environ, LXRUN_QUIET="1", LXRUN_STATS="1", AOI_AOT=str(int(args.aot)),
               AOI_LXFAST="1", GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")

    for name in ("AOI_SNAPSHOT_LOAD", "AOI_SNAPSHOT_SAVE", "AOI_SNAP_ANY_BUILD"):
        env.pop(name, None)

    def run(binary, command, settings=None):
        options = dict(env, **(settings or {}))
        start = time.perf_counter_ns()
        proc = subprocess.run([binary, *command], env=options, capture_output=True,
                              stdin=subprocess.DEVNULL, text=True, timeout=120)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        if proc.returncode:
            raise RuntimeError(f"{binary} failed ({proc.returncode}): {proc.stderr[-1000:]}")
        return proc, elapsed

    def bench(names, command, count, expected=None, check_aot=False, snapshot=None):
        samples = {name: {label: [] for label in builds} for name in names}
        for i in range(-1, args.rounds or count):
            order = list(builds)
            if i % 2:
                order.reverse()
            for label in order:
                settings = None
                if snapshot:
                    mode, directory = snapshot
                    path = directory / label
                    if mode == "AOI_SNAPSHOT_SAVE":
                        path.unlink(missing_ok=True)
                    settings = {mode: str(path)}
                proc, ms = run(builds[label], command, settings)
                if snapshot and (not path.is_file() or not path.stat().st_size):
                    raise RuntimeError(f"{label}: missing shell snapshot")
                if check_aot and ("translated ahead of time:" in proc.stderr) != args.aot:
                    raise RuntimeError(f"{label} did not use the requested AOT mode")
                if expected is None:
                    values = list(map(float, proc.stdout.split()))
                else:
                    if proc.stdout.split() != expected:
                        raise RuntimeError(f"{label} {names}: unexpected output {proc.stdout!r}")
                    values = [ms]
                if len(values) != len(names) or any(not math.isfinite(x) or x <= 0 for x in values):
                    raise RuntimeError(f"{label} {names}: bad measurement {values}")
                if i >= 0:
                    for key, value in zip(names, values):
                        samples[key][label].append(value)
        for name, pair in samples.items():
            old, new = median(pair["before"]), median(pair["after"])
            print(f"{name:21} {old:9.3f} -> {new:9.3f} ms   {100*(new/old-1):+6.1f}%"
                  f"   n={len(pair['before'])}", flush=True)
        data["milliseconds"].update(samples)
        if args.output:
            args.output.write_text(json.dumps(data, indent=2) + "\n")

    if args.debian:
        bash = [args.debian.resolve(), "/bin/bash", "--noprofile", "--norc", "-c"]
        bench(["bash_start"], bash + ["true"], 21, [])
        bench(["true_x20"], bash + [
            'i=0; while [ "$i" -lt 20 ]; do /bin/true || exit 1; i=$((i+1)); done; echo "$i"'
        ], 9, ["20"])
        bench(["pipeline_x5"], bash + [
            "set -eo pipefail; for i in 1 2 3 4 5; do printf hello | /bin/cat | /usr/bin/wc -c; done"
        ], 9, ["5"] * 5)
    if args.alpine:
        root = args.alpine.resolve()
        bench(["sh_start"], [root, "/bin/sh", "-c", "true"], 21, [])
        if args.snapshot:
            with tempfile.TemporaryDirectory() as tmp:
                snapdir = Path(tmp)
                # Older engines only save at a slice boundary. Give both
                # builds the same work before printing the checked result.
                script = ('v=restored; echo 2>/dev/null >/dev/aoi_snapshot; '
                          'i=0; while [ "$i" -lt 100 ]; do i=$((i+1)); done; echo "$v-$i"')
                bench(["shell_and_save"], [root, "/bin/sh", "-c", script], 11, ["restored-100"],
                      snapshot=("AOI_SNAPSHOT_SAVE", snapdir))
                bench(["shell_restore"], [root], 11, ["restored-100"], snapshot=("AOI_SNAPSHOT_LOAD", snapdir))
        if args.probe or args.git:
            with tempfile.TemporaryDirectory(dir=root, prefix="pd-bench-") as tmp:
                dest = Path(tmp)
                guest = "/" + dest.name
                for i in range(1000):
                    f = dest / "repo" / f"group{i//50:02}" / f"file{i:04}.txt"
                    f.parent.mkdir(parents=True, exist_ok=True)
                    f.write_bytes(bytes([97 + i % 26]) * 256)
                    # A file as recent as the index can make Git re-read its
                    # contents. Keep the number of such files independent of
                    # the wall clock and the time it takes to build the tree.
                    stamp = 1_700_000_000 + int(i >= 500)
                    os.utime(f, (stamp, stamp))
                if args.probe:
                    shutil.copy(args.probe, dest / "probe")
                    bench(["integer_10M", "stat_5k", "open_read_close_1k"],
                          ["-C", guest, root, guest + "/probe"], 11)
                if args.git:
                    git = ["-C", guest + "/repo", root, "/usr/bin/git", "-c", "core.fsmonitor=false",
                           "-c", "core.preloadIndex=false"]
                    run(builds["after"], git + ["init", "-q"])
                    run(builds["after"], git + ["add", "."])
                    changed = "group00/file0000.txt"
                    (dest / "repo" / changed).write_text("modified\n")
                    bench(["git_diff"], git + ["diff", "--name-only"], 15, [changed])
                    # Also exercise Git's racy-index check. Only this disposable
                    # index gets the same mtime as the final 500 unchanged files.
                    index = dest / "repo" / ".git" / "index"
                    os.utime(index, (1_700_000_001, 1_700_000_001))
                    bench(["git_same_mtime"], git + ["diff", "--name-only"], 9, [changed])
                    if index.stat().st_mtime != 1_700_000_001:
                        raise RuntimeError("Git refreshed the disposable test index")
    if args.python_root:
        python = [args.python_root.resolve(), args.python_bin, "-I", "-c"]
        tests = [
            ("python_start", 7, "pass", []),
            ("python_imports", 7, "import json,re,pathlib,sqlite3", []),
            ("python_json", 5, 'import json,re\nd=[{"k": i, "v": str(i)*5} for i in range(2500)]\n'
             's=json.dumps(d)\nprint(len(s),len(re.findall(r"[0-9]{5}",s)),len(json.loads(s)))',
             ["98340", "8890", "2500"]),
            ("python_sum", 5, "print(sum(range(1000000)))", ["499999500000"]),
            ("python_loop", 5, "s=0\nfor i in range(1000000):s+=i\nprint(s)", ["499999500000"]),
        ]
        for name, count, script, expected in tests:
            bench([name], python + [script], count, expected, check_aot=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for option in ("before", "after", "alpine", "debian", "probe", "python-root", "output"):
        parser.add_argument("--" + option, type=Path, required=option in ("before", "after"))
    parser.add_argument("--git", action="store_true", help="also test Git installed in Alpine")
    parser.add_argument("--snapshot", action="store_true", help="save and reload an Alpine shell for each build")
    parser.add_argument("--python-bin", default="/usr/bin/python3")
    parser.add_argument("--aot", action="store_true", help="require both builds to accelerate guest Python")
    parser.add_argument("--rounds", type=int, help="override repetition count for all cases")
    args = parser.parse_args()
    if not (args.alpine or args.debian or args.python_root):
        parser.error("provide an Alpine, Debian or Python root")
    if (args.git or args.probe or args.snapshot) and not args.alpine:
        parser.error("--git, --probe and --snapshot require --alpine")
    if args.aot and not args.python_root:
        parser.error("--aot requires --python-root")
    if args.rounds is not None and args.rounds < 1:
        parser.error("--rounds must be positive")
    compare(args)
