#!/bin/bash
# Which JWM settings make every program fill a phone's display. usage: check-size.sh APP
A=$1; sudo apt-get update -qq; sudo apt-get install -y -qq --no-install-recommends tigervnc-standalone-server jwm x11-utils xdotool fonts-dejavu-core $A 2>&1 | tail -n 1; jwm -v | head -1
export NO_AT_BRIDGE=1; d=40
geo() { xwininfo -root -tree | grep -E '^ +0x' | grep -vE ' 1x1| 10x10| 1x' | sed 's/^ *0x[0-9a-f]* //' | cut -c1-110; }
try() { d=$((d+1)); export DISPLAY=:$d; Xtigervnc :$d -geometry 402x700 -depth 24 -SecurityTypes None > /dev/null 2>&1 & sleep 1.5
  echo "<?xml version=\"1.0\"?><JWM><Group>$2</Group>$4<Desktops width=\"1\" height=\"1\"/><FocusModel>click</FocusModel><Key mask=\"A\" key=\"F4\">close</Key><Key mask=\"A\" key=\"F10\">maximize</Key></JWM>" > /tmp/rc$d
  jwm -f /tmp/rc$d 2>&1 | head -3 & sleep 0.7; $A > /dev/null 2>&1 & p=$!; sleep 6; echo "== $A, $1"; geo
  xprop -id $(xdotool search --onlyvisible --name . | tail -1) WM_NORMAL_HINTS _NET_WM_STATE 2>/dev/null | tr '\n' ' ' | cut -c1-400; echo
  for k in $3; do xdotool key $k; sleep 1.2; echo "-- after $k"; geo; done; kill -9 $p; }
T='<Tray autohide="invisible" height="1"/>'
M='<Option>maximized</Option><Option>notitle</Option><Option>noborder</Option>'
try "now" "$M" "alt+F10 alt+F10" "$T"
try "no tray" "$M" "" ""
try "iignore" "$M<Option>iignore</Option>" "" "$T"
try "fullscreen" "<Option>fullscreen</Option><Option>notitle</Option><Option>noborder</Option>" "" "$T"
try "ignore program position" "$M<Option>pignore</Option><Option>iignore</Option>" "" ""
