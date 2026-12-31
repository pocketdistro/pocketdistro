#!/bin/bash
# Every program on a display as low and wide as the upper half of an iPhone Duo gives (700 x 349 points).
export DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
apt-get update -qq
apt-get install -y -qq --no-install-recommends tigervnc-standalone-server x11-utils jwm fonts-dejavu-core imagemagick xdotool procps \
  librecad > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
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
  if [ $name = librecad ]; then for k in 1 2; do xdotool key Return; sleep 6; done; fi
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
for h in 446 520 560 600 640 680 760 900; do n=$((n+1)); one librecad $((h*2)) $h 45 $n librecad & done
sleep 90
cat out/sizes.txt; ls out
chmod -R a+rX out
