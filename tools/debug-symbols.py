#!/usr/bin/env python3
"""Debian's debug symbols for exactly the packages installed in ROOT, unpacked beside them:
debug-symbols.py ROOT PACKAGE-dbgsym... (as root; ROOT needs /etc/resolv.conf)

Not installed with apt: a debug package of a newer version brings its newer library along, and
the tables made from that one matched nothing in the shipped root (libc's, in December 2026).
A version the mirrors no longer have comes from snapshot.debian.org."""
import json, re, subprocess, sys, tempfile, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

root = Path(sys.argv[1])
# (a ready-made program's packages are recorded beside dpkg's own list until the app merges them)
status = "\n\n".join(f.read_text(errors="replace") for f in [root / "var/lib/dpkg/status", *sorted((root / "var/lib/pocketdistro/dpkg").glob("*.status"))])
have = {}
for s in status.split("\n\n"):
    p, v = re.search(r"^Package: (.+)$", s, re.M), re.search(r"^Version: (.+)$", s, re.M)
    if p and v and " installed" in s: have[p.group(1)] = v.group(1)


def get(url):
    for i in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "table-build"}), timeout=60) as r: return r.read()
        except Exception as e: last = e
    raise last


def fetch(p):
    base = re.sub(r"-(dbgsym|dbg)$", "", p)
    v = have.get(base)
    if not v: return p, None, "not installed"
    q = urllib.parse.quote(v, safe="")
    try:
        r = json.loads(get(f"https://snapshot.debian.org/mr/binary/{p}/{q}/binfiles?fileinfo=1"))
        h = next(x["hash"] for x in r["result"] if x["architecture"] in ("arm64", "all"))
        import hashlib
        b = get(f"https://snapshot.debian.org/file/{h}")
        assert hashlib.sha1(b).hexdigest() == h, "checksum"
        return p, b, v
    except Exception as e: return p, None, f"{v}: {e!r}"


missing = 0
with ThreadPoolExecutor(4) as ex:
    for p, b, what in ex.map(fetch, sys.argv[2:]):
        if b:
            with tempfile.NamedTemporaryFile(suffix=".deb") as f:
                f.write(b); f.flush()
                subprocess.run(["dpkg-deb", "-x", f.name, str(root)], check=True)
        elif what != "not installed": missing += 1
        print(f"   {p} {what}" if b else f"   (no {p}: {what})", flush=True)
print(f"== {missing} installed packages without their debug symbols")
