#!/bin/bash
# Firefox or Chromium in the engine (interpreter only): does it open, how long, how much memory.
# usage: check-browser.sh ROOT LXRUN firefox|chromium
R=$1; LX=$(realpath "$2"); B=$3; [ "$B" = firefox ] && P=firefox-esr || P=chromium
cp /etc/resolv.conf "$R/etc/resolv.conf"; mount -t proc proc "$R/proc"; mount --bind /dev "$R/dev"
chroot "$R" sh -c "apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends $P tigervnc-standalone-server x11-utils jwm fonts-dejavu-core imagemagick" > apt.txt 2>&1; tail -n 1 apt.txt
umount "$R/dev" "$R/proc"; du -shx "$R/usr/lib/$P" 
mkdir -p "$R/tmp/web"; echo '<title>LOCALPAGE</title><h1>hello</h1><script>let t=performance.now(),s=0;for(let i=0;i<3e6;i++)s+=i%7;document.title="LOCALPAGE loop "+Math.round(performance.now()-t)+" ms"</script>' > "$R/tmp/web/i.html"
cat > "$R/tmp/s.sh" <<EOS
export HOME=/root DISPLAY=:5 MOZ_DISABLE_CONTENT_SANDBOX=1 MOZ_DISABLE_GMP_SANDBOX=1 MOZ_DISABLE_RDD_SANDBOX=1 MOZ_DISABLE_SOCKET_PROCESS_SANDBOX=1 NO_AT_BRIDGE=1
rm -f /usr/local/bin/$P /usr/local/bin/$B
Xtigervnc :5 -geometry 800x900 -depth 24 -SecurityTypes None -rfbport 5905 > /tmp/x.log 2>&1 &
while [ ! -S /tmp/.X11-unix/X5 ]; do sleep 0.2; done; jwm > /dev/null 2>&1 &
T0=\$(date +%s)
if [ $B = firefox ]; then mkdir -p /tmp/pf; printf '%s\n' 'user_pref("browser.shell.checkDefaultBrowser",false);' 'user_pref("browser.aboutwelcome.enabled",false);' 'user_pref("dom.ipc.processCount",1);' 'user_pref("fission.autostart",false);' 'user_pref("gfx.webrender.software",true);' 'user_pref("datareporting.policy.dataSubmissionEnabled",false);' > /tmp/pf/user.js
  firefox-esr --no-remote --profile /tmp/pf file:///tmp/web/i.html > /tmp/b.log 2>&1 &
else chromium --no-sandbox --no-zygote --disable-gpu --disable-dev-shm-usage --no-first-run --user-data-dir=/tmp/pf file:///tmp/web/i.html > /tmp/b.log 2>&1 & fi
p=\$!
while :; do sleep 4; echo "@\$((\$(date +%s)-T0)) alive=\$(kill -0 \$p 2>/dev/null && echo yes || echo no) \$(timeout 9 xwininfo -root -tree 2>/dev/null | grep -E '^ +0x' | grep -E '[0-9]{3}x[0-9]{3}' | cut -c1-110 | head -n 2 | tr '\n' '|')"; done
EOS
"$LX" -t -e HOME=/root -C /root "$R" /bin/bash /tmp/s.sh < <(sleep 400) > out.txt 2>&1 & L=$!
top=0
for i in $(seq 90); do sleep 3; m=$(ps -eo pid,rss,args | awk '/lxrun/ && !/awk/ {s+=$2} END {print int(s/1024)}'); [ "$m" -gt "$top" ] && top=$m; [ $((i % 5)) = 0 ] && echo "t=$((i*3)) mem=$m MB $(grep -a '^@' out.txt | tail -n 1 | tr -d '\r')"; grep -aq "LOCALPAGE loop" out.txt && { echo "PAGE SHOWN $(grep -a 'LOCALPAGE loop' out.txt | head -n 1)"; break; }; grep -aq "alive=no" out.txt && { echo ENDED; break; }; done
echo "peak $top MB"; grep -av '^@' out.txt | tail -n 5 | cut -c1-300; echo "-- its log"; tail -n 14 "$R/tmp/b.log" | cut -c1-260
pkill -9 lxrun; true
