#!/usr/bin/env bash
# Upgrade safety (the App Store version, then this one installed over it, as an update does):
# the old app sets itself up, gets a person's data (a file in Debian, a font size, a saved command
# of their own), then the new build is installed over it and launched. Passes only if Debian was
# not unpacked again, the file, the setting and the saved command are still there, and the app runs.
# Usage: sim-upgrade.sh "<device name>" OLD.app NEW.app
set -uo pipefail
NAME_DEV=$1; OLD=$2; NEW=$3
BUNDLE=com.heyobi.lxterm
DEV=$(bash scripts/sim-device.sh "$NAME_DEV")
xcrun simctl boot "$DEV" 2>/dev/null || true
xcrun simctl bootstatus "$DEV" -b > /dev/null
xcrun simctl uninstall "$DEV" "$BUNDLE" 2>/dev/null || true
fail=0; check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi; }
running() { xcrun simctl spawn "$DEV" launchctl list 2>/dev/null | grep "UIKitApplication:$BUNDLE" > /dev/null; }   # (not -q: it stops reading, launchctl fails, pipefail says "not running")

echo "== old: $(defaults read "$PWD/$OLD/Info.plist" CFBundleShortVersionString) ($(defaults read "$PWD/$OLD/Info.plist" CFBundleVersion))"
xcrun simctl install "$DEV" "$OLD"
xcrun simctl launch "$DEV" "$BUNDLE"
DATA=$(xcrun simctl get_app_container "$DEV" "$BUNDLE" data)
ROOT="$DATA/Library/Application Support/debian"
for i in $(seq 1 300); do [ -f "$ROOT/.lxterm-ok" ] && break; sleep 1; done
check "old version set Debian up" '[ -f "$ROOT/.lxterm-ok" ]'
sleep 5
xcrun simctl terminate "$DEV" "$BUNDLE" 2>/dev/null || true
sleep 2
# a person's data
echo "my notes, kept across the update" > "$ROOT/root/upgrade-marker.txt"
mkdir -p "$ROOT/root/Files/project" && echo 'print("hi")' > "$ROOT/root/Files/project/main.py"
xcrun simctl spawn "$DEV" defaults write "$BUNDLE" fontSize -float 17
SN='[{"id":"11111111-2222-4333-8444-555555555555","title":"My backup","command":"tar czf /root/b.tgz /root/Files"},{"id":"6C5A1E00-0000-4000-8000-000000000005","title":"Update packages","command":"apt update && apt upgrade -y"}]'
xcrun simctl spawn "$DEV" defaults write "$BUNDLE" snippets -data "$(printf '%s' "$SN" | xxd -p | tr -d '\n')"
BASH_BEFORE=$(stat -f %m "$ROOT/usr/bin/bash" 2>/dev/null); OK_BEFORE=$(stat -f %m "$ROOT/.lxterm-ok")
names() { (cd "$ROOT" && find . -xdev | LC_ALL=C sort); }
names > "${TMPDIR:-/tmp}/names-before"

echo "== new: $(defaults read "$PWD/$NEW/Info.plist" CFBundleShortVersionString) ($(defaults read "$PWD/$NEW/Info.plist" CFBundleVersion))"
xcrun simctl install "$DEV" "$NEW"
xcrun simctl launch "$DEV" "$BUNDLE"
sleep 45
DATA2=$(xcrun simctl get_app_container "$DEV" "$BUNDLE" data)
ROOT="$DATA2/Library/Application Support/debian"
echo "      data container: $([ "$DATA" = "$DATA2" ] && echo same || echo moved by the simulator, contents checked below)"
check "app still running 45 s after the update" 'running'
check "Debian still set up" '[ -f "$ROOT/.lxterm-ok" ]'
check "Debian not unpacked again (bash untouched)" '[ "$(stat -f %m "$ROOT/usr/bin/bash" 2>/dev/null)" = "$BASH_BEFORE" ]'
check "set-up mark untouched" '[ "$(stat -f %m "$ROOT/.lxterm-ok")" = "$OK_BEFORE" ]'
check "file in /root kept" 'grep -q "kept across" "$ROOT/root/upgrade-marker.txt"'
check "project in /root/Files kept" '[ -f "$ROOT/root/Files/project/main.py" ]'
names > "${TMPDIR:-/tmp}/names-after"
echo "      files in Debian: $(wc -l < "${TMPDIR:-/tmp}/names-before") before, $(wc -l < "${TMPDIR:-/tmp}/names-after") after"
LC_ALL=C comm -13 "${TMPDIR:-/tmp}/names-before" "${TMPDIR:-/tmp}/names-after" | head -40 | sed 's/^/      new:  /'
GONE=$(LC_ALL=C comm -23 "${TMPDIR:-/tmp}/names-before" "${TMPDIR:-/tmp}/names-after")
[ -n "$GONE" ] && printf '%s\n' "$GONE" | head -40 | sed 's/^/      gone: /'
# (the notes up to 1.1.0 put in place of graphical programs are taken away on purpose)
LOST=$(printf '%s\n' "$GONE" | grep -vxE '\./usr/local/bin/(firefox|firefox-esr|chromium|chromium-browser|google-chrome|gimp|libreoffice|thunderbird)' | grep . || true)
check "no files lost from Debian" '[ -z "$LOST" ]'
check "font size kept" '[ "$(xcrun simctl spawn "$DEV" defaults read "$BUNDLE" fontSize 2>/dev/null)" = "17" ]'
SNT=$(xcrun simctl spawn "$DEV" defaults export "$BUNDLE" - 2>/dev/null | python3 -c 'import plistlib,sys
p=plistlib.loads(sys.stdin.buffer.read()); sys.stdout.write(p.get("snippets", b"").decode())' 2>/dev/null || true)
echo "      saved commands now: $(printf '%s' "$SNT" | python3 -c 'import json,sys
try: print([s["title"] for s in json.load(sys.stdin)])
except Exception as e: print("unreadable:", e)')"
check "own saved command kept" 'printf "%s" "$SNT" | grep -q "My backup"'
xcrun simctl io "$DEV" screenshot upgrade-after.png > /dev/null 2>&1 || true
xcrun simctl shutdown "$DEV" || true
[ $fail = 0 ] && echo "== upgrade: all checks passed" || echo "== upgrade: FAILED"
exit $fail
