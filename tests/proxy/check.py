#!/usr/bin/env python3
"""VS Code through the app's file server (8081) and straight (8080): the workbench, a file,
the terminal panel running a command, then a minute of use; any 'WebSocket close' or
'unexpected error' on the page fails it."""
import json, os, sys, time
from playwright.sync_api import sync_playwright

out = {}
with sync_playwright() as pw:
    b = pw.chromium.launch()
    for port in (8081, 8080):
        r = {}; t0 = time.time()
        pg = b.new_page(viewport={"width": 1366, "height": 900})
        msgs = []
        pg.on("console", lambda m: msgs.append(m.text[:200]) if ("WebSocket" in m.text or "1006" in m.text or "rror" in m.text) else None)
        try:
            pg.goto(f"http://localhost:{port}/?folder=/tmp/work", timeout=300000)
            pg.wait_for_selector(".explorer-folders-view .monaco-list-row", timeout=300000)
            r["workbench_s"] = round(time.time() - t0, 1)
            pg.locator(".explorer-folders-view .monaco-list-row", has_text="hello.py").first.click()
            pg.wait_for_selector(".monaco-editor .view-lines:has-text('greet')", timeout=120000)
            r["file"] = True
            pg.keyboard.press("Control+Backquote")
            pg.wait_for_selector(".terminal-wrapper .xterm", timeout=120000)
            time.sleep(3)
            pg.keyboard.type(f"echo pocket-$((6*7)) > /tmp/work/t{port}.txt\n")
            t1 = time.time()
            while time.time() - t1 < 60 and not os.path.exists(f"/tmp/work/t{port}.txt"): time.sleep(0.5)
            assert os.path.exists(f"/tmp/work/t{port}.txt"), "the terminal did not run the command"
            r["terminal"] = True
            time.sleep(60)
            body = pg.evaluate("() => document.body.innerText")
            r["errors_on_page"] = [w for w in ("WebSocket close", "unexpected error", "ENOPRO", "Unable to") if w in body]
        except Exception as e:
            r["error"] = str(e)[:300]
        r["console"] = msgs[-15:]
        pg.screenshot(path=f"proxy-{port}.png"); pg.close()
        out[port] = r
        print(port, json.dumps(r), flush=True)
    b.close()
ok = out[8081].get("terminal") and not out[8081].get("errors_on_page") and not out[8081].get("error")
print("RESULT", "PASS" if ok else "FAIL")
sys.exit(0 if ok else 1)
