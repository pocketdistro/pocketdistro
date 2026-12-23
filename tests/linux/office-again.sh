#!/bin/bash
# LibreOffice Writer opened again after the app ended in different ways (each lxrun is one "app").
# usage: office-again.sh LXRUN ROOT SCENARIO WRITER.tar.gz
L=$1; R=$2; S=$3; A=$4
python3 - "$R" <<'P'
import sys, re, os
s = open('lxios/LxTerm/Distros.swift', encoding='utf-8').read()
b = s.split('helpers.append(("pocket-x", """\n', 1)[1].split('\n            """))', 1)[0]
t = '\n'.join(l[12:] for l in b.split('\n')).replace('\\\\', '\\')
t = t.replace('\n"$@"\n', '\n"$@"\necho "EXIT CODE $?"\n')
p = sys.argv[1] + '/usr/local/bin/pocket-x'; os.makedirs(os.path.dirname(p), exist_ok=True)
open(p, 'w', newline='\n').write(t); os.chmod(p, 0o755)
P
cat > "$R/root/drive.sh" <<'D'
# drive.sh NAME SECONDS AFTER: opens Writer, says when its window is there or that it ended
pocket-x 7013 'libreoffice-writer libreoffice-gtk3' /usr/bin/libreoffice --writer > /tmp/out.txt 2>&1 &
i=0
while [ $i -lt $2 ]; do
    sleep 1; i=$((i + 1))
    if grep -q "EXIT CODE" /tmp/out.txt; then echo "RESULT $1: ENDED after $i s"; sed 's/^/    /' /tmp/out.txt; cat /tmp/pocket-x-13.log; ls -la /tmp /root/.config/libreoffice/4 | sed 's/^/    /'; exit 0; fi
    if [ $((i % 3)) = 0 ] && xwininfo -display :13 -root -tree 2> /dev/null | grep -qi "untitled\|recover\|libreoffice writer"; then
        echo "RESULT $1: window after $i s"; xwininfo -display :13 -root -tree | grep '"' | head -5 | sed 's/^/    /'; break; fi
done
[ $i -lt $2 ] || { echo "RESULT $1: nothing after $i s"; cat /tmp/out.txt; }
case "$3" in
hold) sleep 600 ;;
again) # the window closed by force (Session.close: its terminal hangs up), opened again at once
    for p in $(cd /proc; ls -d [0-9]*); do [ $p = $$ ] || [ $p = 1 ] || kill -HUP $p 2> /dev/null; done
    rm -f /tmp/out.txt; sh /root/drive.sh "$1-reopened" $2 end ;;
quit) # LibreOffice asked to end by itself (as by its last window), opened again at once
    pkill -TERM soffice.bin; rm -f /tmp/out.txt; sh /root/drive.sh "$1-quit-reopened" $2 end ;;
esac
D
app() { LXRUN_QUIET=1 "$L" -e HOME=/root -e LANG=C.UTF-8 -e TERM=xterm-256color "$R" /bin/sh /root/drive.sh "$@"; }
open_then_kill() {   # NAME SECONDS-AFTER-THE-WINDOW (or "early N")
    app "$1" 240 hold > "$R.log" 2>&1 & p=$!
    if [ "$2" = early ]; then sleep "$3"; else for i in $(seq 250); do grep -q RESULT "$R.log" && break; sleep 1; done; sleep "$2"; fi
    pkill -9 -x lxrun; wait $p 2> /dev/null; sleep 1; pgrep -a lxrun; cat "$R.log"
}
case $S in
killed) open_then_kill fresh 8; app after-kill 200 again ;;
early)  for n in 4 10 20; do open_then_kill "cut-$n" early $n; app "after-cut-$n" 200 end; done ;;
reopen) app first 240 again; app second 200 quit ;;
replaced) open_then_kill first 5
    (sleep 3; tar xzf "$A" -C "$R" 2> /dev/null; echo "(files replaced)") & app while-replaced 200 again; wait ;;
esac
