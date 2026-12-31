#!/bin/bash
# The app as it is on a new iPhone: Debian's files came along without their execute bits. The app
# has to give them back before the first shell. After check-simulator.sh (Debian is set up).
# Usage: bash scripts/sim-moved.sh UDID OUTPUT_DIR
set -euo pipefail
udid=$1; output=$2; app=com.heyobi.lxterm
root="$(xcrun simctl get_app_container "$udid" "$app" data)/Library/Application Support/debian"
[ -f "$root/.lxterm-ok" ]
xcrun simctl terminate "$udid" "$app" > /dev/null 2>&1 || true
find "$root" -type f -exec chmod a-x {} +
[ ! -x "$root/usr/bin/dirname" ]
xcrun simctl launch "$udid" "$app" > /dev/null
xcrun simctl io "$udid" screenshot "$output/moved-start.png" || true
for i in $(seq 1 90); do [ -x "$root/usr/bin/dash" ] && break; sleep 1; done
sleep 12
xcrun simctl io "$udid" screenshot "$output/moved.png"
for f in usr/bin/dash usr/bin/bash usr/bin/dirname usr/local/bin/xdg-open; do [ -x "$root/$f" ] || { echo "FAIL: $f cannot be executed"; exit 1; }; done
[ ! -x "$root/etc/hostname" ] || { echo "FAIL: a text file became a program"; exit 1; }
xcrun simctl spawn "$udid" launchctl list | grep "UIKitApplication:$app" > /dev/null || { echo "FAIL: the app is not running"; exit 1; }
echo "moved to a new device: repaired in about ${i} s"
