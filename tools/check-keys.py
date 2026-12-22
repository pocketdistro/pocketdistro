#!/usr/bin/env python3
"""The Linux app window's page script (LinuxAppWindow.swift) in WebKit on noVNC as the phone gets it:
its keys reach a program (text in Turkish and Chinese, Enter, Backspace, Ctrl+A), the handle is
hidden, the display follows the scale, "drawn" is noticed. usage: check-keys.py NOVNC_DIR"""
import os, re, subprocess, sys, time
from playwright.sync_api import sync_playwright
src = open("LinuxAppWindow.swift", encoding="utf-8").read()
js = re.search(r'static let script = """\n(.*?)\n    """', src, re.S)[1].replace("\\\\n", "\\n")
rc = "/tmp/jwmrc"
open(rc, "w").write('<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group><Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel></JWM>')
q = dict(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
E = dict(os.environ, DISPLAY=":11", NO_AT_BRIDGE="1")
subprocess.Popen(["Xtigervnc", ":11", "-geometry", "1024x768", "-depth", "24", "-SecurityTypes", "None", "-localhost", "yes", "-rfbport", "5911", "-AlwaysShared"], **q); time.sleep(2)
subprocess.Popen(["jwm", "-f", rc], env=E, **q)
subprocess.Popen(["websockify", "--web", sys.argv[1], "7011", "localhost:5911"], **q); time.sleep(1.5)
def tree():
    o = subprocess.run("xwininfo -root -tree; xdpyinfo | grep dimensions", shell=True, env=E, capture_output=True, text=True).stdout
    return [l.strip()[:110] for l in o.splitlines() if re.search(r"\d{3}x\d{3}|dimensions", l)]
with sync_playwright() as p:
    b = p.webkit.launch(); c = b.new_context(**{k: v for k, v in p.devices["iPhone 13"].items() if k != "default_browser_type"})
    pg = c.new_page(); pg.on("console", lambda m: print("console:", m.text[:150]) if m.type == "error" else None)
    pg.goto("http://localhost:7011/vnc.html?autoconnect=true&resize=remote&reconnect=true&reconnect_delay=1000")
    pg.evaluate(js); time.sleep(3)
    print("drawn before the program:", pg.evaluate("pocketDrawn()"), tree())
    out = "/tmp/typed.txt"
    if os.path.exists(out): os.remove(out)
    open(out, "w").close()
    subprocess.Popen(["dbus-run-session", "--", "mousepad", out], env=E, **q)
    for i in range(40):
        time.sleep(0.5)
        if pg.evaluate("pocketDrawn()"): break
    print(f"drawn after {i / 2} s:", pg.evaluate("pocketDrawn()"), tree())
    print("handle shown:", pg.evaluate("getComputedStyle(document.getElementById('noVNC_control_bar_anchor')).display"))
    pg.screenshot(path="keys-1.png"); time.sleep(1)
    def saved():
        pg.evaluate("pocketKey('s','KeyS',true)"); time.sleep(1.5); return open(out, encoding="utf-8").read()
    pg.evaluate("t=>pocketText(t)", "Merhaba, ğüşıöç ĞÜŞİ 你好 €!\nABC def"); time.sleep(1.5)
    print("typed:", repr(saved()))
    pg.evaluate("pocketKey('Backspace','Backspace',false)"); pg.evaluate("pocketKey('ArrowLeft','ArrowLeft',false)"); pg.evaluate("pocketText('X')")
    print("Backspace, Left, X:", repr(saved()))
    pg.evaluate("pocketKey('a','KeyA',true)"); pg.evaluate("pocketText('all')")
    print("Ctrl+A, all:", repr(saved()))
    print("viewport:", pg.evaluate("[innerWidth,innerHeight,document.querySelector('meta[name=viewport]')?.content]"))
    pg.evaluate("pocketScale(0.6)"); time.sleep(3)
    print("scale 0.6:", pg.evaluate("[innerWidth,innerHeight,document.querySelector('meta[name=viewport]')?.content]"), tree())
    pg.screenshot(path="keys-2.png"); b.close()
os._exit(0)
