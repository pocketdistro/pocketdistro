#!/usr/bin/env python3
"""Linux apps with windows, made ready in CI: each one's Debian packages installed (natively,
in a chroot of the root the app ships) and what they added to the root packed into one
.tar.gz. On the phone apt and dpkg run in the interpreter and an install took hours; the app
now downloads the archive with iOS's downloader and unpacks it natively (as Programs do),
then merges the packages' dpkg records (var/lib/pocketdistro/dpkg/ID.status) into
/var/lib/dpkg/status so apt knows them.

    sudo python3 tools/linux-apps.py ROOTFS.tar.gz OUTDIR

OUTDIR gets x-base.tar.gz (the X server, window manager, noVNC: every app needs it), one
.tar.gz per app (what it adds on top of x-base) and linuxapps.json (sizes, SHA-256)."""
import hashlib, json, os, re, shutil, subprocess, sys, time

BASE = "tigervnc-standalone-server x11-utils jwm fonts-dejavu-core"
# noVNC's page and websockify, as files only: their packages bring Node.js, numpy, Perl modules,
# redis and more (~150 MB) that a page and a small proxy in Python never use (numpy is optional)
FILES_ONLY = "novnc python3-websockify websockify"
# id: packages (the same as Launcher.linuxApps in Desktop.swift)
APPS = {
    "thonny": "thonny",
    "gnumeric": "gnumeric",
    "abiword": "abiword",
    "writer": "libreoffice-writer libreoffice-gtk3",
    "gimp": "gimp",
    "sqlitebrowser": "sqlitebrowser",
    "mousepad": "mousepad",
    "geany": "geany",
    "meld": "meld",
    "qalculate": "qalculate-gtk",
    "wxmaxima": "wxmaxima",
    "librecad": "librecad",
    "filezilla": "filezilla",
    "dia": "dia",
    "ghex": "ghex",
    "mines": "sgt-puzzles",
    "pcmanfm": "pcmanfm",
    "dillo": "dillo",
}
SKIP = re.compile(r"^(proc|dev|sys|tmp|run|root|var/tmp|var/log|var/cache/apt|var/cache/debconf|var/cache/man|var/lib/apt|"
                  r"var/lib/dpkg/(status|status-old|lock|lock-frontend|triggers/Lock)$|usr/sbin/policy-rc.d$|etc/resolv.conf$|etc/hostname$)")


def sh(cmd, **kw):
    print("+", cmd, flush=True)
    return subprocess.run(cmd, shell=True, check=True, **kw)


def snapshot(r):
    """path -> (kind, size, mtime, mode, link) of every file under r (minus SKIP)."""
    out = {}
    for d, dirs, files in os.walk(r):
        rel_d = os.path.relpath(d, r)
        rel_d = "" if rel_d == "." else rel_d
        keep = []
        for n in dirs:
            p = os.path.join(rel_d, n) if rel_d else n
            if SKIP.match(p): continue
            full = os.path.join(d, n)
            if os.path.islink(full): out[p] = ("l", 0, 0, 0, os.readlink(full))
            else: out[p] = ("d", 0, 0, 0, ""); keep.append(n)
        dirs[:] = keep
        for n in files:
            p = os.path.join(rel_d, n) if rel_d else n
            if SKIP.match(p): continue
            full = os.path.join(d, n)
            st = os.lstat(full)
            if os.path.islink(full): out[p] = ("l", 0, 0, 0, os.readlink(full))
            else: out[p] = ("f", st.st_size, int(st.st_mtime), st.st_mode, "")
    return out


def stanzas(path):
    """dpkg status: Package:Architecture -> its stanza."""
    out = {}
    for s in open(path, encoding="utf-8", errors="replace").read().split("\n\n"):
        if not s.strip(): continue
        pk = re.search(r"^Package: (.+)$", s, re.M); ar = re.search(r"^Architecture: (.+)$", s, re.M)
        out[f"{pk.group(1) if pk else '?'}:{ar.group(1) if ar else ''}"] = s.strip() + "\n"
    return out


def chroot(r, cmd):
    sh(f"chroot {r} /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive /bin/sh -c '{cmd}'")


def mounts(r, on):
    for m in ("proc", "dev"):
        if on:
            os.makedirs(f"{r}/{m}", exist_ok=True)
            sh(f"mount --bind /{m} {r}/{m}")
        else:
            subprocess.run(f"umount -l {r}/{m}", shell=True)


def install(r, pkgs):
    t0 = time.time()
    chroot(r, f"apt-get install -y -q --no-install-recommends {pkgs} > /tmp/apt.log 2>&1 || {{ tail -40 /tmp/apt.log; exit 1; }}")
    return round(time.time() - t0, 1)


def pack(r, before, bid, outdir, status_before):
    """What r gained since before (and its new dpkg records), as OUTDIR/BID.tar.gz."""
    after = snapshot(r)
    changed = sorted(p for p, v in after.items() if before.get(p) != v and not (v[0] == "d" and p in before))
    new = stanzas(f"{r}/var/lib/dpkg/status")
    rec = [s for k, s in new.items() if status_before.get(k) != s]
    os.makedirs(f"{r}/var/lib/pocketdistro/dpkg", exist_ok=True)
    open(f"{r}/var/lib/pocketdistro/dpkg/{bid}.status", "w").write("\n".join(rec))
    for p in ("var/lib/pocketdistro", "var/lib/pocketdistro/dpkg", f"var/lib/pocketdistro/dpkg/{bid}.status"):
        if p not in changed: changed.append(p)
    lst = f"/tmp/{bid}.list"
    open(lst, "w").write("\n".join("./" + p for p in changed) + "\n")
    out = os.path.join(outdir, f"{bid}.tar.gz")
    sh(f"tar --no-recursion -czf {out} -C {r} -T {lst}")
    os.remove(f"{r}/var/lib/pocketdistro/dpkg/{bid}.status")
    h = hashlib.sha256(open(out, "rb").read()).hexdigest()
    unpacked = sum(after[p][1] for p in changed if p in after and after[p][0] == "f")
    return {"sha256": h, "size": os.path.getsize(out), "unpacked": unpacked, "files": len(changed),
            "packages": sorted(k.split(":")[0] for k in new if k not in status_before)}


def main():
    rootfs, outdir = sys.argv[1], sys.argv[2]
    only = set(sys.argv[3:])
    os.makedirs(outdir, exist_ok=True)
    work = "/tmp/la"
    shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    r0 = f"{work}/root"; os.makedirs(r0)
    sh(f"tar -xzf {rootfs} -C {r0}")
    shutil.copy("/etc/resolv.conf", f"{r0}/etc/resolv.conf")
    open(f"{r0}/usr/sbin/policy-rc.d", "w").write("#!/bin/sh\nexit 101\n"); os.chmod(f"{r0}/usr/sbin/policy-rc.d", 0o755)
    mounts(r0, True)
    try:
        chroot(r0, "apt-get update -q > /tmp/apt.log 2>&1 || { tail -20 /tmp/apt.log; exit 1; }")
        snap0, st0 = snapshot(r0), stanzas(f"{r0}/var/lib/dpkg/status")
        man = {"base": {}, "apps": {}}
        dt = install(r0, BASE)
        chroot(r0, f"cd /tmp && apt-get download -q {FILES_ONLY} > /tmp/apt.log 2>&1 && for f in /tmp/*.deb; do dpkg-deb -x $f /; done && rm -f /tmp/*.deb "
                   "&& rm -rf /usr/share/doc/novnc /usr/share/doc/websockify /usr/share/doc/python3-websockify")
        man["base"] = pack(r0, snap0, "x-base", outdir, st0) | {"install_s": dt}
        print("== x-base", {k: v for k, v in man["base"].items() if k != "packages"}, flush=True)
    finally:
        mounts(r0, False)
    snap1, st1 = snapshot(r0), stanzas(f"{r0}/var/lib/dpkg/status")
    for aid, pkgs in APPS.items():
        if only and aid not in only: continue
        ra = f"{work}/{aid}"
        sh(f"cp -a {r0} {ra}")
        mounts(ra, True)
        try:
            dt = install(ra, pkgs)
            man["apps"][aid] = pack(ra, snap1, aid, outdir, st1) | {"install_s": dt}
            print(f"== {aid}", {k: v for k, v in man["apps"][aid].items() if k != "packages"}, flush=True)
        except Exception as e:
            print(f"== {aid} FAILED {e}", flush=True)
        finally:
            mounts(ra, False)
            shutil.rmtree(ra, ignore_errors=True)
    json.dump(man, open(os.path.join(outdir, "linuxapps.json"), "w"), indent=1)
    print("== total MiB", round((man["base"]["size"] + sum(a["size"] for a in man["apps"].values())) / 2**20, 1), flush=True)


if __name__ == "__main__":
    main()
