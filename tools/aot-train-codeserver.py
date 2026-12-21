#!/usr/bin/env python3
"""One training run for code-server's tables (tools/aot-build-codeserver.sh): the server
started under LXRUN_PROF, VS Code opened in Chromium (the page, the extension host, a file
and the terminal panel; with TRAIN_EXT=1 also the Claude Code and Codex extension panels,
installed as the app installs them), then the server stopped so lxrun writes the profile.
usage: aot-train-codeserver.py ROOT LXRUN PROFILE"""
import json, os, shutil, subprocess, sys, time, urllib.request, zipfile

root, lxrun, prof = sys.argv[1], sys.argv[2], sys.argv[3]


def up():
    try:
        return urllib.request.urlopen("http://127.0.0.1:8080/healthz", timeout=2).status == 200
    except Exception:
        return False


EXT = os.environ.get("TRAIN_EXT") == "1"


def install_extensions():
    """Open VSX's linux-arm64 builds, unpacked and listed as Programs.swift VSCodeExtensions does."""
    gdir = "/root/.local/share/code-server/extensions"; hdir = root + gdir; os.makedirs(hdir, exist_ok=True)
    lst = []
    for ext in ("openai.chatgpt", "anthropic.claude-code"):
        ns, nm = ext.split(".")
        meta = None
        for path in (f"{ns}/{nm}/linux-arm64/latest", f"{ns}/{nm}/latest"):
            try: meta = json.load(urllib.request.urlopen("https://open-vsx.org/api/" + path, timeout=60)); break
            except Exception: pass
        if not meta: print("   no", ext, flush=True); continue
        urllib.request.urlretrieve(meta["files"]["download"], "/tmp/e.vsix")
        plat = meta.get("targetPlatform"); plat = None if plat in (None, "", "universal") else plat
        folder = f"{ext}-{meta['version']}" + (f"-{plat}" if plat else "")
        shutil.rmtree("/tmp/ex", ignore_errors=True); zipfile.ZipFile("/tmp/e.vsix").extractall("/tmp/ex")
        shutil.rmtree(os.path.join(hdir, folder), ignore_errors=True); shutil.move("/tmp/ex/extension", os.path.join(hdir, folder))
        for dp, _, fs in os.walk(os.path.join(hdir, folder, "bin")):
            for f in fs: os.chmod(os.path.join(dp, f), 0o755)
        lst.append({"identifier": {"id": ext}, "version": meta["version"], "location": {"$mid": 1, "path": gdir + "/" + folder, "scheme": "file"},
                    "relativeLocation": folder, "metadata": {"installedTimestamp": int(time.time() * 1000), "source": "gallery", "targetPlatform": plat or "undefined",
                    "pinned": False, "isApplicationScoped": False, "isMachineScoped": False, "isBuiltin": False, "preRelease": False, "updated": False, "private": False}})
        print(f"   extension {ext} {meta['version']}", flush=True)
    json.dump(lst, open(os.path.join(hdir, "extensions.json"), "w"))
    json.dump({"hasCompletedOnboarding": True, "projects": {"/root/work": {"hasTrustDialogAccepted": True}}}, open(os.path.join(root, "root/.claude.json"), "w"))


def command(pg, name):
    pg.keyboard.press("F1"); time.sleep(1.0)
    pg.keyboard.type(name); time.sleep(2.0)
    pg.keyboard.press("Enter")


if EXT and not os.path.exists(os.path.join(root, "root/.local/share/code-server/extensions/extensions.json")): install_extensions()
os.makedirs(os.path.join(root, "root/work"), exist_ok=True)
open(os.path.join(root, "root/work/hello.py"), "w").write("def greet(name):\n    return 'hi ' + name\n\nprint(greet('pocket'))\n")
p = subprocess.Popen([lxrun, "-e", "HOME=/root", "-e", "LANG=C.UTF-8", "-C", "/root/work", root, "/bin/sh", "-c",
                      "exec /opt/pocketdistro/code-server/bin/code-server --auth none --bind-addr 127.0.0.1:8080 "
                      "--disable-telemetry --disable-update-check --disable-workspace-trust /root/work"],
                     env=dict(os.environ, LXRUN_PROF=prof, LXRUN_QUIET="1"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
t0 = time.time()
while time.time() - t0 < 900 and p.poll() is None and not up(): time.sleep(0.5)
print(f"   server {'up' if up() else 'DOWN'} after {time.time() - t0:.0f} s", flush=True)
if up():
    from playwright.sync_api import sync_playwright
    with sync_playwright() as pw:
        b = pw.chromium.launch(); pg = b.new_page(viewport={"width": 1366, "height": 900})
        try:
            pg.goto("http://127.0.0.1:8080/?folder=/root/work", timeout=900000)
            pg.wait_for_selector(".explorer-folders-view .monaco-list-row", timeout=900000)
            print(f"   workbench after {time.time() - t0:.0f} s", flush=True)
            pg.locator(".explorer-folders-view .monaco-list-row", has_text="hello.py").first.click()
            pg.wait_for_selector(".monaco-editor .view-lines:has-text('greet')", timeout=300000)
            pg.keyboard.press("Control+Backquote")
            pg.wait_for_selector(".terminal-wrapper .xterm", timeout=300000)
            time.sleep(20)
            if EXT:                                                 # the extension host's code: the panels opened
                command(pg, "Claude Code: Open in New Tab"); time.sleep(90)
                command(pg, "Codex: Open Codex Sidebar"); time.sleep(90)
                print(f"   extension panels after {time.time() - t0:.0f} s", flush=True)
        except Exception as e:
            print("   training page:", str(e)[:200], flush=True)
        b.close()
p.terminate()
try: p.wait(120)
except Exception: p.kill()
print(f"   profile {os.path.getsize(prof) if os.path.exists(prof) else 0} bytes", flush=True)
