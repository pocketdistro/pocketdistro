"""VS Code (code-server) as the app starts it: does it get its dark theme and know Python?  ROOT LXRUN"""
import json, os, subprocess, sys, time, socket
from playwright.sync_api import sync_playwright
ROOT, LX = sys.argv[1], os.path.abspath(sys.argv[2])
S = {"workbench.colorTheme": "Default Dark Modern", "chat.disableAIFeatures": True, "telemetry.telemetryLevel": "off", "workbench.startupEditor": "none",
     "workbench.secondarySideBar.defaultVisibility": "hidden", "editor.minimap.enabled": False, "security.workspace.trust.enabled": False, "extensions.autoCheckUpdates": False, "update.mode": "none"}
for d in ("User", "Machine"):
    os.makedirs(f"{ROOT}/root/.local/share/code-server/{d}", exist_ok=True); json.dump(S, open(f"{ROOT}/root/.local/share/code-server/{d}/settings.json", "w"))
open(f"{ROOT}/root/hello.py", "w").write("from math import pi\n\ndef area(r):\n    return pi * r * r\n\nprint(area(2))\n")
f = f"{ROOT}/opt/pocketdistro/code-server/out/node/wrapper.js"; s = open(f).read(); open(f, "w").write(s.replace("timeoutInterval = 10000;", "timeoutInterval = 600000;"))
log = open("/tmp/cs.log", "w"); t0 = time.time()
p = subprocess.Popen([LX, "-e", "HOME=/root", "-e", "VSCODE_CLI=1", "-e", "LANG=C.UTF-8", ROOT, "/bin/sh", "-c", "exec /opt/pocketdistro/code-server/bin/code-server --auth none --bind-addr 127.0.0.1:8080 --disable-telemetry --disable-update-check --disable-workspace-trust /root"], stdout=log, stderr=log, env=dict(os.environ, LXRUN_QUIET="1"))
while time.time() - t0 < 300:
    try: socket.create_connection(("127.0.0.1", 8080), 1).close(); break
    except OSError:
        if p.poll() is not None: break
        time.sleep(.3)
if p.poll() is not None or time.time() - t0 >= 300: print("NO SERVER, exit", p.poll(), open("/tmp/cs.log").read()[-3000:]); sys.exit(1)
print(f"answers after {time.time() - t0:.1f} s", flush=True)
ok = False
with sync_playwright() as pw:
    pg = pw.chromium.launch().new_page(viewport={"width": 688, "height": 900}); t1 = time.time()
    if os.environ.get("WAY", "").startswith("dark"): pg.add_init_script("""(function(){function go(){var m=document.getElementById('vscode-workbench-web-configuration');if(!m)return false;
        try{var c=JSON.parse(m.getAttribute('data-settings'));c.initialColorTheme={themeType:'dark'};m.setAttribute('data-settings',JSON.stringify(c));console.log('set')}catch(e){console.error('dark: '+e)}return true}
        if(go())return;var o=new MutationObserver(function(){if(go())o.disconnect()});o.observe(document,{childList:true,subtree:true})})();""")
    shot = False
    pg.on("console", lambda m: print("console", m.type, m.text[:200]) if m.type == "error" else None)
    pg.goto('http://127.0.0.1:8080/?folder=/root&payload=[["openFile","vscode-remote://127.0.0.1:8080/root/hello.py"]]', timeout=200000); last = ""
    while time.time() - t1 < 240:
        time.sleep(2)
        r = pg.evaluate("""() => { const w = document.querySelector('.monaco-workbench'), l = document.querySelector('[id="status.editor.mode"]');
            return [w ? (w.classList.contains('vs-dark') ? 'dark' : 'light') : 'no window', l ? l.innerText.trim() : 'no file']; }""")
        if str(r) != last: last = str(r); print(f"{time.time() - t1:.0f} s: {r}", flush=True)
        if r[0] != "no window" and not shot: shot = True; pg.screenshot(path="gui-first.png"); print("first background", pg.evaluate("getComputedStyle(document.querySelector('.monaco-workbench')).backgroundColor"))
        if r == ["dark", "Python"]: ok = True; break
    pg.screenshot(path="gui-vscode.png")
print("log:", open("/tmp/cs.log").read()[-1500:]); p.kill()
print("== vscode:", "OK" if ok else "LOOK: theme or language missing"); sys.exit(not ok)
