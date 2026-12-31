#!/bin/bash
# Every program on a display as low and wide as the upper half of an iPhone Duo gives (700 x 349 points).
export DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
apt-get update -qq
apt-get install -y -qq --no-install-recommends tigervnc-standalone-server x11-utils jwm fonts-dejavu-core imagemagick xdotool procps \
  thonny gnumeric abiword libreoffice-writer libreoffice-gtk3 sqlitebrowser mousepad geany meld qalculate-gtk librecad filezilla dia ghex sgt-puzzles pcmanfm > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
mkdir -p out
rc=/tmp/jwmrc
echo '<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group><Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel></JWM>' > $rc
n=10
one() {  # name W H wait command
  local name=$1 w=$2 h=$3 t=$4 d=$5; shift 5
  export HOME=/tmp/h$d DISPLAY=:$d NO_AT_BRIDGE=1 GSK_RENDERER=cairo; mkdir -p $HOME
  Xtigervnc :$d -geometry ${w}x$h -depth 24 -SecurityTypes None -localhost yes > /tmp/x$d.log 2>&1 &
  sleep 2; jwm -f $rc > /dev/null 2>&1 &
  sleep 1; "$@" > /tmp/p$d.log 2>&1 &
  sleep $t
  import -window root out/$name-${w}x$h.png
  for id in $(xprop -root _NET_CLIENT_LIST | grep -o '0x[0-9a-f]*'); do
    echo "$name ${w}x$h: $(xprop -id $id WM_NAME WM_NORMAL_HINTS WM_TRANSIENT_FOR 2>/dev/null | grep -E 'WM_NAME|minimum|TRANSIENT.*id' | tr '\n' ' ') $(xwininfo -id $id | grep -E 'Width|Height' | tr '\n' ' ')"
  done >> out/sizes.txt
}
fit() { # name needW needH command: the app's own rule
  local name=$1 nw=$2 nh=$3; shift 3
  read w h < <(awk -v a=$nw -v b=$nh 'BEGIN{W=700;H=349;s=1;if(W/(a+6)<s)s=W/(a+6);if(H/(b+6)<s)s=H/(b+6);if(s<.5)s=.5;print int(W/s),int(H/s)}')
  n=$((n+1)); one $name $w $h 60 $n "$@" &
}
fit thonny 480 400 thonny;  fit gnumeric 500 300 gnumeric; fit abiword 526 300 abiword; fit writer 390 300 libreoffice --writer
fit sqlitebrowser 636 716 sqlitebrowser; fit mousepad 461 300 mousepad; fit geany 482 300 geany
sleep 75
fit meld 474 406 meld; fit qalculate 788 520 qalculate-gtk; fit filezilla 696 506 filezilla; fit dia 536 423 dia; fit ghex 418 300 ghex
fit mines 300 300 /usr/games/sgt-mines; fit pcmanfm 408 300 pcmanfm /root
sleep 75
for h in 446 500 560 620 680 760; do n=$((n+1)); one librecad $((h*2)) $h 45 $n librecad & done
sleep 65
cat out/sizes.txt; ls out
chmod -R a+rX out
