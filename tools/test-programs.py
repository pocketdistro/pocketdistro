#!/usr/bin/env python3
"""Programs quality gate: every program of lxios/LxTerm/programs.json installed into the
Debian root the way the app installs it (Programs.swift: /usr/local/bin, /opt/pocketdistro),
then used, not only asked for --version:

  task         a small real job in a shell (a query, a build, a REPL sum), with its output checked
  interactive  the program started on the app's terminal (lxrun -i: core/tty.c, keys typed in),
               a few keys typed while the time each one takes to show is measured, then quit;
               it must still be running after the keys and show no crash

The report gives, per program: ok / SLOW / FAILS, the start time, the key response times
and what went wrong, then a JSON copy for the app's catalog notes.

usage: sudo python3 tools/test-programs.py DEBIAN_ROOT LXRUN [ids...]   (env EXTRA_JSON: more
entries in programs.json form, e.g. a candidate build to compare)
"""
import hashlib, io, json, os, re, shutil, statistics, subprocess, sys, tarfile, tempfile, threading, time, urllib.request, zipfile

ROOT, LXRUN = sys.argv[1], os.path.abspath(sys.argv[2])
ONLY = set(sys.argv[3:])
HERE = os.path.dirname(os.path.abspath(__file__))
CATALOG = json.load(open(os.path.join(HERE, "..", "lxios", "LxTerm", "programs.json"), encoding="utf-8"))
PROGRAMS = CATALOG["programs"] if isinstance(CATALOG, dict) else CATALOG
if os.environ.get("EXTRA_JSON"):
    PROGRAMS = PROGRAMS + json.load(open(os.environ["EXTRA_JSON"], encoding="utf-8"))

ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()][A-Za-z0-9]|\x1b[=>78DEHMNOc]|[\x00-\x08\x0b-\x1f]")
CRASH = re.compile(r"\[lxrun\] stopped|Segmentation fault|panicked at|SIGSEGV|core dumped|Illegal instruction|Bus error|fatal error:|Aborted|no complete local package")


def clean(b):
    return ANSI.sub("", b.decode("utf-8", "replace"))


# ---- install, as Programs.swift does -------------------------------------------------------

def fetch(url, sha):
    cache = os.path.join(tempfile.gettempdir(), "progcache")
    os.makedirs(cache, exist_ok=True)
    f = os.path.join(cache, sha)
    if not os.path.exists(f):
        req = urllib.request.Request(url, headers={"User-Agent": "pocketdistro-test"})
        with urllib.request.urlopen(req, timeout=600) as r, open(f + ".part", "wb") as o:
            shutil.copyfileobj(r, o)
        os.rename(f + ".part", f)
    h = hashlib.sha256()
    with open(f, "rb") as i:
        for chunk in iter(lambda: i.read(1 << 20), b""): h.update(chunk)
    if h.hexdigest() != sha: raise RuntimeError("checksum differs")
    return f


def install(p):
    vs = p["variants"]
    v = vs.get("glibc") or vs.get("any")
    if not v: raise RuntimeError("no Debian build")
    f = fetch(v["url"], v["sha256"])
    x = tempfile.mkdtemp(prefix="prog-")
    if v["format"] == "tar.gz":
        subprocess.run(["tar", "-xzf", f, "-C", x], check=True)
    elif v["format"] == "zip":
        with zipfile.ZipFile(f) as z: z.extractall(x)
        for dp, _, fs in os.walk(x):           # (zipfile drops the mode bits)
            for n in fs: os.chmod(os.path.join(dp, n), 0o755)
    else:
        shutil.copy(f, os.path.join(x, next(iter(v["bins"].values()), p["id"])))
    binr = os.path.join(ROOT, "usr/local/bin"); os.makedirs(binr, exist_ok=True)
    opt = os.path.join(ROOT, "opt/pocketdistro", p["id"])
    shutil.rmtree(opt, ignore_errors=True)
    if p.get("tree"):
        os.makedirs(os.path.dirname(opt), exist_ok=True)
        shutil.move(os.path.join(x, v["treeTop"]) if v.get("treeTop") else x, opt)
        for cmd, rel in v["bins"].items():
            inside = rel[len(v["treeTop"]) + 1:] if v.get("treeTop") else rel
            if not os.path.exists(os.path.join(opt, inside)): continue
            link = os.path.join(binr, cmd)
            if os.path.lexists(link): os.remove(link)
            os.symlink(f"/opt/pocketdistro/{p['id']}/{inside}", link)
    elif p.get("env"):
        os.makedirs(opt)
        for cmd, rel in v["bins"].items():
            real = os.path.join(opt, cmd); shutil.move(os.path.join(x, rel), real); os.chmod(real, 0o755)
            exports = "\n".join(f"export {k}={val}" for k, val in sorted(p["env"].items()))
            dst = os.path.join(binr, cmd)
            if os.path.lexists(dst): os.remove(dst)
            open(dst, "w").write(f"#!/bin/sh\n{exports}\nexec /opt/pocketdistro/{p['id']}/{cmd} \"$@\"\n"); os.chmod(dst, 0o755)
    else:
        for cmd, rel in v["bins"].items():
            dst = os.path.join(binr, cmd)
            if os.path.lexists(dst): os.remove(dst)
            shutil.move(os.path.join(x, rel), dst); os.chmod(dst, 0o755)
    shutil.rmtree(x, ignore_errors=True)
    return v["version"]


# ---- running ---------------------------------------------------------------------------------

ENV = ["-e", "LANG=C.UTF-8", "-e", "COLORTERM=truecolor"]


class Term:
    """A program on the app's terminal (lxrun -i): keys in through stdin, the screen's bytes out."""
    def __init__(self, argv, env=(), cwd="/root"):
        e = []
        for kv in env: e += ["-e", kv]
        # (through the shell, as the app's tab starts it: a program may be a #! script, Claude Code's wrapper)
        self.p = subprocess.Popen([LXRUN, "-i"] + ENV + e + ["-C", cwd, ROOT, "/bin/sh", "-c", 'exec "$0" "$@"'] + argv,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  env=dict(os.environ, LXRUN_QUIET="1"))
        self.t0 = time.time()
        self.out = bytearray(); self.last = self.t0; self.lock = threading.Lock()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        while True:
            b = self.p.stdout.read1(65536) if hasattr(self.p.stdout, "read1") else os.read(self.p.stdout.fileno(), 65536)
            if not b: break
            with self.lock: self.out += b; self.last = time.time()

    def text(self, frm=0):
        with self.lock: return clean(bytes(self.out[frm:]))

    def size(self):
        with self.lock: return len(self.out)

    def alive(self): return self.p.poll() is None

    def first_output(self, limit):
        while time.time() - self.t0 < limit and self.size() == 0 and self.alive(): time.sleep(0.05)
        return time.time() - self.t0 if self.size() else None

    def settle(self, quiet=3.0, limit=180):
        """Waits until the screen has not changed for `quiet` seconds: the program is ready."""
        while time.time() - self.t0 < limit and self.alive():
            if self.size() and time.time() - self.last > quiet: return self.last - self.t0
            time.sleep(0.1)
        return None

    def wait(self, rx, limit, frm=0):
        end = time.time() + limit
        while time.time() < end:
            if re.search(rx, self.text(frm)): return True
            if not self.alive(): return bool(re.search(rx, self.text(frm)))
            time.sleep(0.1)
        return False

    def send(self, s):
        try: self.p.stdin.write(s.encode() if isinstance(s, str) else s); self.p.stdin.flush()
        except Exception: pass

    def key(self, c, limit=20):
        """One key; the seconds until the screen answers (None: no answer in `limit`)."""
        n = self.size(); t = time.time(); self.send(c)
        while time.time() - t < limit:
            if self.size() > n: return time.time() - t
            if not self.alive(): return None
            time.sleep(0.01)
        return None

    def close(self, keys=("\x03", "\x03", "\x04")):
        for k in keys:
            if not self.alive(): break
            self.send(k); time.sleep(1)
        if self.alive():
            self.p.kill()
        try: self.p.wait(10)
        except Exception: pass


def shell(cmd, limit=600, env=()):
    """A shell command on the terminal; (rc, seconds, screen text)."""
    t = Term(["/bin/bash", "-c", cmd + "\necho __RC=$?"], env)
    ok = t.wait(r"__RC=\d+", limit)
    dt = time.time() - t.t0
    txt = t.text()
    t.close(())
    m = re.search(r"__RC=(\d+)", txt)
    return (int(m.group(1)) if m and ok else None), dt, txt


# ---- what each program is asked to do --------------------------------------------------------
# task: (shell command, regex its output must contain, time limit)
# ui:   argv started on the terminal, then keys typed ("hi h" unless keys=...), then quit keys
# setup: shell commands first (not timed)

PY = "/usr/bin/python3"
T = {
    "claude": dict(setup="mkdir -p /root/work && cd /root/work && printf '{\"hasCompletedOnboarding\":true,\"theme\":\"dark\"}' > /root/.claude.json",
                   task=("cd /root/work && claude -p hi", r"(?i)invalid api key|not logged in|authentication|401|please run /login", 600),
                   ui=dict(argv=["/usr/local/bin/claude"], cwd="/root/work", ready=300)),
    "codex": dict(setup="echo sk-test-not-a-key | codex login --with-api-key",
                  task=("codex --version && codex login status", r"(?i)codex-cli|logged in", 300),
                  ui=dict(argv=["/usr/local/bin/codex"], ready=300)),
    "opencode": dict(task=("opencode --version", r"\d+\.\d+", 300), ui=dict(argv=["/usr/local/bin/opencode"], ready=300)),
    "node": dict(task=("node -e 'console.log([1,2,3].map(x=>x*2).join())' && mkdir -p /tmp/np && cd /tmp/np && npm init -y >/dev/null && echo npm-ok", r"2,4,6[\s\S]*npm-ok", 600),
                 ui=dict(argv=["/usr/local/bin/node"], ready=120, keys=list("1+2"), repl=("\r", r"\b3\b"))),
    "bun": dict(task=("bun -e 'console.log(6*7)'", r"\b42\b", 300)),
    "deno": dict(task=("deno eval 'console.log(6*7)'", r"\b42\b", 300), ui=dict(argv=["/usr/local/bin/deno"], ready=180, keys=list("1+2"), repl=("\r", r"\b3\b"))),
    "go": dict(task=("mkdir -p /tmp/g && cd /tmp/g && printf 'package main\\nimport \"fmt\"\\nfunc main(){fmt.Println(\"hello-go\")}\\n' > m.go && go run m.go", r"hello-go", 1800)),
    "rustup": dict(task=("__SETUP__ && cd /tmp && rm -rf hr && cargo new -q hr && cd hr && cargo run -q", r"Hello, world!", 3600)),
    "uv": dict(task=(f"uv venv -q /tmp/v --python {PY} && uv pip install -q --python /tmp/v/bin/python six && /tmp/v/bin/python -c 'import six;print(\"six\",six.__version__)'", r"six \d", 900)),
    "gh": dict(task=("gh auth status; gh --version", r"gh version", 300), ui=dict(argv=["/usr/local/bin/gh", "auth", "login"], ready=120, keys=["\x1b[B", "\x1b[A"])),
    "lazygit": dict(setup="rm -rf /tmp/repo && mkdir /tmp/repo && cd /tmp/repo && git init -q && echo a > a && git add a && git -c user.email=a@b -c user.name=t commit -qm one",
                    task=("lazygit --version", r"version", 120), ui=dict(argv=["/usr/local/bin/lazygit"], cwd="/tmp/repo", ready=180, keys=["j", "k", "2"], quit=("q",))),
    "ruff": dict(task=("printf 'import os\\n' > /tmp/r.py && ruff check /tmp/r.py", r"F401", 300)),
    "shellcheck": dict(task=("printf '#!/bin/sh\\necho $1\\n' > /tmp/s.sh && shellcheck /tmp/s.sh", r"SC2086", 300)),
    "hugo": dict(task=("cd /tmp && rm -rf hs && hugo new site hs >/dev/null && cd hs && hugo", r"Total in", 600)),
    "caddy": dict(task=("printf ':8080 {\\n respond \"hi\"\\n}\\n' > /tmp/Caddyfile && caddy adapt --config /tmp/Caddyfile", r"\"body\":\"hi\"", 300)),
    "kubectl": dict(task=("kubectl create deployment web --image=nginx --dry-run=client -o yaml", r"kind: Deployment", 300)),
    "terraform": dict(task=("rm -rf /tmp/tf && mkdir /tmp/tf && cd /tmp/tf && printf 'output \"x\" {\\n value = 1+2\\n}\\n' > main.tf && terraform init -input=false >/dev/null && terraform apply -auto-approve -input=false", r"x = 3", 900),
                      ui=dict(argv=["/usr/local/bin/terraform", "console"], cwd="/tmp", ready=180, keys=list("1+2"), repl=("\r", r"\b3\b"))),
    "just": dict(task=("cd /tmp && printf 'hi:\\n\\techo hello-just\\n' > justfile && just hi", r"hello-just", 120)),
    "hyperfine": dict(task=("hyperfine -N -r 3 true", r"Time", 300)),
    "ripgrep": dict(task=("rg -c 'def ' /usr/lib/python3*/json/", r":\d+", 120)),
    "fd": dict(task=("fd '\\.py$' /usr/lib/python3*/json | head -n 3", r"\.py", 120)),
    "bat": dict(task=("bat --paging=never --color=always /etc/os-release", r"Debian", 120)),
    "fzf": dict(ui=dict(argv=["/bin/bash", "-c", "printf 'apple\\nbanana\\ncherry\\n' | fzf; echo picked-$?"], ready=60, keys=["b", "a", "n"], repl=("\r", r"banana[\s\S]*picked-0"))),
    "jq": dict(task=("echo '{\"a\":[1,2,3]}' | jq '.a|add'", r"\b6\b", 60)),
    "yq": dict(task=("printf 'a: [1, 2]\\n' | yq '.a[1]'", r"\b2\b", 120)),
    "eza": dict(task=("eza -l /etc | grep os-release", r"os-release", 120)),
    "zoxide": dict(task=("zoxide add /usr/lib && zoxide query lib", r"/usr/lib", 120)),
    "starship": dict(task=("starship prompt; echo; starship --version", r"starship \d", 120)),
    "glow": dict(task=("printf '# Title\\n\\n- item\\n' > /tmp/r.md && glow /tmp/r.md", r"Title", 120)),
    "rclone": dict(task=("rclone lsf /etc | head -n 40", r"os-release", 120), ui=dict(argv=["/usr/local/bin/rclone", "config"], ready=120, keys=["q"], quit=())),
    "nvim": dict(ui=dict(argv=["/usr/local/bin/nvim", "/tmp/n.txt"], ready=120, keys=["i", "h", "e", "y"], quit=("\x1b", ":wq\r")),
                 after=("cat /tmp/n.txt", r"hey", 60)),
    "micro": dict(ui=dict(argv=["/usr/local/bin/micro", "/tmp/m.txt"], ready=120, keys=["h", "e", "y"], quit=("\x13", "\x11")),
                  after=("cat /tmp/m.txt", r"hey", 60)),
    "code-server": dict(task=("code-server --version", r"\d+\.\d+\.\d+", 900)),
    "filebrowser": dict(task=("filebrowser version && (filebrowser -r /root -p 8090 -a 127.0.0.1 --noauth -d /tmp/fb.db & sleep 20; curl -fs http://127.0.0.1:8090/ | head -c 300; kill %1)", r"(?i)file ?browser", 300)),
    "zellij": dict(ui=dict(argv=["/usr/local/bin/zellij"], ready=240, script=[("",8),("\x1b",6),("\r",6),("echo one-$((40+2))\r",8)], keys=["e", "c", "h", "o"], repl=(" zj-ok\r", r"zj-ok[\s\S]*zj-ok"), quit=("\x11",)),
                   after=("tail -n 30 /tmp/zellij-*/zellij-log/zellij.log 2>&1; ls -la /dev/pts /dev/ptmx 2>&1", r"__show__", 60)),
}


def ui_test(spec):
    t = Term(spec["argv"], spec.get("env", ()), spec.get("cwd", "/root"))
    r = {}
    r["first_output_s"] = t.first_output(spec.get("ready", 120))
    r["ready_s"] = t.settle(3.0, spec.get("ready", 120))
    for send, secs in spec.get("script", ()):
        if send: t.send(send)
        time.sleep(secs)
        import pyte
        sc = type("S", (pyte.Screen,), {"report_device_status": lambda self, *a, **k: None, "report_device_attributes": lambda self, *a, **k: None, "select_graphic_rendition": lambda self, *a, **k: None if k else pyte.Screen.select_graphic_rendition(self, *a)})(80, 24); pyte.ByteStream(sc).feed(bytes(t.out))
        print("== after", repr(send)); print("\n".join(l.rstrip() for l in sc.display)); sys.stdout.flush()
    lat = []
    if t.alive():
        for k in spec.get("keys", list("hi h")):
            d = t.key(k)
            lat.append(d)
            time.sleep(0.3)
    if lat:
        got = [x for x in lat if x is not None]
        r["key_s"] = [round(x, 2) if x is not None else None for x in lat]
        r["key_median_s"] = round(statistics.median(got[1:] or got), 2) if got else None   # (after the first)
        r["first_key_s"] = round(got[0], 2) if got else None
    if spec.get("repl") and t.alive():
        n = t.size(); t.send(spec["repl"][0])
        r["repl_ok"] = t.wait(spec["repl"][1], 120, n)
    time.sleep(5)                                  # (a crash shortly after the keys, like Codex's)
    r["alive_after_keys"] = t.alive() or bool(spec.get("repl"))
    screen = t.text()
    r["crash"] = (CRASH.search(screen) or [None])[0] if CRASH.search(screen) else None
    r["screen_tail"] = "\n".join([l.rstrip() for l in screen.splitlines() if l.strip()][-8:])[-700:]
    t.close(spec.get("quit", ("\x03", "\x03", "\x04")))
    return r


def verdict(r):
    why = []
    if r.get("install_error"): return "FAILS", ["install: " + r["install_error"]]
    for k in ("task", "after"):
        if k in r and not r[k]["ok"]: why.append(f"{k}: " + (r[k]["why"] or "no expected output"))
    u = r.get("ui")
    if u:
        if u.get("crash"): why.append("crash: " + u["crash"])
        if u.get("ready_s") is None and u.get("first_output_s") is None: why.append("nothing on the screen")
        if not u.get("alive_after_keys"): why.append("quit by itself after the keys")
        if "repl_ok" in u and not u["repl_ok"]: why.append("no answer to the input")
    if why: return "FAILS", why
    slow = []
    if u:
        if (u.get("ready_s") or 0) > 30: slow.append(f"starts in {u['ready_s']:.0f} s")
        if (u.get("key_median_s") or 0) > 1.0: slow.append(f"keys answer in {u['key_median_s']:.1f} s")
        if (u.get("first_key_s") or 0) > 3.0: slow.append(f"first key answers in {u['first_key_s']:.1f} s")
    if "task" in r and r["task"]["s"] > 60 and r["id"] not in ("go", "rustup", "uv", "terraform"):
        slow.append(f"task {r['task']['s']:.0f} s")
    return ("SLOW", slow) if slow else ("ok", [])


def main():
    # what several programs need from Debian (Node's libatomic; git for lazygit; cc for cargo)
    rc, dt, txt = shell("apt-get update -qq >/dev/null 2>&1; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq libatomic1 git gcc libc6-dev python3-venv >/dev/null 2>&1; echo deps-done", 3600)
    print(f"== deps rc {rc} in {dt:.0f} s", flush=True)
    results = []
    for p in PROGRAMS:
        if ONLY and p["id"] not in ONLY: continue
        r = {"id": p["id"], "name": p["name"]}
        t = T.get(p["id"], {})
        try:
            r["version"] = install(p)
        except Exception as e:
            r["install_error"] = str(e)[:200]
        if "install_error" not in r:
            if t.get("setup"): shell(t["setup"], 600)
            if t.get("task"):
                cmd, rx, lim = t["task"]
                if p.get("setup"): cmd = cmd.replace("__SETUP__", p["setup"]["command"])
                rc, dt, txt = shell(cmd, lim)
                ok = rc is not None and bool(re.search(rx, txt)) and not CRASH.search(txt)
                why = None if ok else ("timeout" if rc is None else f"rc {rc}: " + " | ".join([l for l in txt.splitlines() if l.strip()][-3:])[:300])
                r["task"] = {"ok": ok, "s": round(dt, 1), "why": why}
            if t.get("ui"):
                r["ui"] = ui_test(t["ui"])
            if t.get("after"):
                cmd, rx, lim = t["after"]
                rc, dt, txt = shell(cmd, lim)
                r["after"] = {"ok": bool(re.search(rx, txt)), "s": round(dt, 1), "why": None if re.search(rx, txt) else txt[-1500:]}
            if not t: r["task"] = {"ok": False, "s": 0, "why": "no test written"}
        r["verdict"], r["why"] = verdict(r)
        u = r.get("ui", {})
        print(f"{r['id']:11} {r['verdict']:5} task {r.get('task', {}).get('s', '-')!s:>6} s  start {u.get('ready_s') and round(u['ready_s'], 1)!s:>6} s  keys {u.get('key_median_s')!s:>5} s  {'; '.join(r['why'])}", flush=True)
        if u.get("screen_tail") and r["verdict"] != "ok": print("    | " + u["screen_tail"].replace("\n", "\n    | "), flush=True)
        results.append(r)
    print("== summary: " + ", ".join(f"{v} {sum(1 for r in results if r['verdict'] == v)}" for v in ("ok", "SLOW", "FAILS")))
    json.dump(results, open("programs-test.json", "w"), indent=1)


if __name__ == "__main__":
    main()
