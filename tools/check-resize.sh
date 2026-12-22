#!/bin/bash
# A Linux app's window while the phone's keyboard opens and closes (natively, no interpreter).
# usage: check-resize.sh OUTDIR APP
O=$1; A=$2; mkdir -p "$O"; pk=$A; [ $A = mines ] && pk=sgt-puzzles
sudo apt-get update -qq; sudo apt-get install -y -qq --no-install-recommends tigervnc-standalone-server tigervnc-common jwm x11-utils x11-xserver-utils imagemagick fonts-dejavu-core $pk 2>&1 | tail -n 1
sed -n "s/.*printf '%s\\\\\\\\n' '\(<?xml version=\"1.0\"?><JWM>.*<\/JWM>\)' > \$rc.*/\1/p" lxios/LxTerm/Distros.swift > /tmp/rc; cat /tmp/rc
export DISPLAY=:31 NO_AT_BRIDGE=1
Xtigervnc :31 -geometry 1024x768 -depth 24 -SecurityTypes None -localhost yes -rfbport 5931 -AlwaysShared > /tmp/x.log 2>&1 & sleep 2
cat > /tmp/v.py <<'P'
import socket, struct, sys, threading, time
k = socket.create_connection(("127.0.0.1", 5931)); k.recv(12); k.sendall(b"RFB 003.008\n"); n = k.recv(1)[0]; k.recv(n); k.sendall(b"\x01"); k.recv(4); k.sendall(b"\x01")
h = k.recv(24); k.recv(struct.unpack(">I", h[20:24])[0]); k.sendall(struct.pack(">BBHiii", 2, 0, 3, 0, -308, -223)); k.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, 1024, 768)); time.sleep(0.5)
def drain():
    while k.recv(65536): pass
threading.Thread(target=drain, daemon=True).start()
for l in sys.stdin:
    w, h = map(int, l.split()); k.sendall(struct.pack(">BBHHBBIHHHHI", 251, 0, w, h, 1, 0, 0, 0, 0, w, h, 0))
P
mkfifo /tmp/f; python3 /tmp/v.py < /tmp/f & exec 9> /tmp/f; echo 402 700 >&9; sleep 1
jwm -f /tmp/rc > /dev/null 2>&1 & sleep 1
C=$A; [ $A = pcmanfm ] && C="pcmanfm /tmp"; [ $A = mines ] && C=/usr/games/sgt-mines
$C > /tmp/app.log 2>&1 & sleep 5
look() { echo "== $1: root $(xwininfo -root | awk '/geometry/{print $2}')"; xwininfo -root -tree | grep -E '^ +0x' | grep -vE ' 1x1| 10x10' | cut -c1-140; import -window root "$O/$1.png"; }
look 1-open
i=2; for s in "402 370" "402 700" "402 370" "402 700"; do echo $s >&9; sleep 3; look "$i-${s/ /x}"; i=$((i+1)); done
for s in "402 370" "402 700" "402 370" "402 700"; do echo $s >&9; sleep 0.7; done; sleep 3; look 6-quick
jwm -restart; sleep 2; look 7-jwm-restarted
exec 9>&-; kill $(jobs -p) 2> /dev/null; true
