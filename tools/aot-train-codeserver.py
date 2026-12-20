#!/usr/bin/env python3
"""One training run for code-server's tables (tools/aot-build-codeserver.sh): the server
started under LXRUN_PROF, VS Code opened in Chromium (the page, the extension host, a file
and the terminal panel), then the server stopped so lxrun writes the profile.
usage: aot-train-codeserver.py ROOT LXRUN PROFILE"""
import os, subprocess, sys, time, urllib.request

root, lxrun, prof = sys.argv[1], sys.argv[2], sys.argv[3]


def up():
    try:
        return urllib.request.urlopen("http://127.0.0.1:8080/healthz", timeout=2).status == 200
    except Exception:
        return False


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
        except Exception as e:
            print("   training page:", str(e)[:200], flush=True)
        b.close()
p.terminate()
try: p.wait(120)
except Exception: p.kill()
print(f"   profile {os.path.getsize(prof) if os.path.exists(prof) else 0} bytes", flush=True)
