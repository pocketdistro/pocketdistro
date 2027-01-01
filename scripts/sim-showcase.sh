#!/usr/bin/env bash
# Pictures and video of the Desktop for the App Store (lxios/LxTerm/Showcase.swift lays the scenes out).
# Usage: sim-showcase.sh "<device name>" <out dir> [laptop] (an iPhone Duo: upright and folded like a laptop)
set -euo pipefail
OUT=$2; BUNDLE=com.heyobi.lxterm; mkdir -p "$OUT"
DEV=$(bash scripts/sim-device.sh "$1")
xcrun simctl boot "$DEV" || true; xcrun simctl bootstatus "$DEV" -b > /dev/null
ARGS=""; SHOT=""; HINGE=""
case "$1" in *Duo*)                                             # the large display, folded as a scene asks (tools/duo-hinge.m)
  clang -fobjc-arc -framework Foundation -o build/duo-hinge tools/duo-hinge.m; HINGE=build/duo-hinge; ARGS="-duo -appearance light"; SHOT=--display=3
  "$HINGE" -d "$DEV" flat; sleep 8
  if [ "${3:-}" = laptop ]; then
    ARGS="$ARGS -laptop"
    TEST_RUNNER_TURN=upright perl -e 'alarm shift; exec @ARGV' 600 xcodebuild test-without-building -project LxTerm.xcodeproj -scheme LxTerm -destination "id=$DEV" \
      -derivedDataPath build/dd -parallel-testing-enabled NO -only-testing:TerminalUITests/TurnTests/testUpright CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "error: -|Test Case|skipped|orientation" || echo "the device was not turned"
    xcrun simctl terminate "$DEV" "$BUNDLE" || true
  fi ;;
esac
case "$1" in *iPad*)                                            # on its side: full-screen apps (a windowed one may not turn itself), and the device turned
  xcrun simctl spawn "$DEV" defaults write com.apple.springboard SBChamoisWindowingEnabled -bool false || true
  xcrun simctl shutdown "$DEV"; xcrun simctl boot "$DEV"; xcrun simctl bootstatus "$DEV" -b > /dev/null
  open -a Simulator --args -CurrentDeviceUDID "$DEV" || true; sleep 15
  TEST_RUNNER_TURN=1 perl -e 'alarm shift; exec @ARGV' 400 xcodebuild test-without-building -project LxTerm.xcodeproj -scheme LxTerm -destination "id=$DEV" \
    -derivedDataPath build/dd -parallel-testing-enabled NO -only-testing:TerminalUITests/TurnTests CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "error: -|Test Case|skipped" || echo "the device was not turned" ;;
esac
xcrun simctl status_bar "$DEV" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 || true
xcrun simctl install "$DEV" "$(find build/dd -name LxTerm.app -path '*iphonesimulator*' | head -n 1)"
DATA=$(xcrun simctl get_app_container "$DEV" "$BUNDLE" data)
mkdir -p "$DATA/Documents/showcase"; cp store/showcase/* "$DATA/Documents/showcase/"
xcrun simctl launch "$DEV" "$BUNDLE" -desktop -emptydesk -showcase $ARGS
LAST=""; REC=""
bounded() { perl -e 'alarm shift; exec @ARGV' "$@"; }          # (simctl can wait for ever on a busy Mac)
for i in $(seq 1 5400); do
  NAME=$(cat "$DATA/Documents/shots/ready" 2>/dev/null || true)
  if [ -n "$NAME" ] && [ "$NAME" != "$LAST" ]; then
    LAST=$NAME; echo "$NAME after $((i / 2)) s"
    case "$NAME" in
      # The scene goes on once frames are really being taken: an interrupt sent before that is lost
      # and the recorder never ends (the iPad waited 47 minutes there).
      video-start)
        xcrun simctl io "$DEV" recordVideo --codec h264 --force "$OUT/video.mov" > rec.log 2>&1 & REC=$!
        for t in $(seq 1 180); do grep -q "Recording started" rec.log && break; sleep 0.5; done
        cat rec.log; sleep 1 ;;
      video-stop)
        for t in $(seq 1 60); do
          kill -0 "$REC" 2>/dev/null || break
          [ $((t % 10)) = 1 ] && kill -INT "$REC" 2>/dev/null
          sleep 1
        done
        kill -9 "$REC" 2>/dev/null && echo "the recorder did not stop"
        wait "$REC" || true; ls -l "$OUT" ;;
      hinge-*) "$HINGE" -d "$DEV" "${NAME##*@}"; sleep 3 ;;
      done) break ;;
      *) bounded 180 xcrun simctl io "$DEV" screenshot $SHOT "$OUT/$NAME.png" || echo "no picture of $NAME" ;;
    esac
    printf '%s' "$NAME" > "$DATA/Documents/shots/next"
  fi
  sleep 0.5
done
cat "$DATA/Documents/shots/tour.log" || true
bounded 60 xcrun simctl shutdown "$DEV" || true
[ "$LAST" = done ]
