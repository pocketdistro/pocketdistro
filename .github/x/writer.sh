#!/bin/bash
# LibreOffice Writer as pocket-x starts it, on the engine with the tables of a TestFlight build.
set -u; mkdir -p out t; W=$PWD
[ $KIND = after ] && cp .github/x/proc-fixed.c core/proc.c
RUN=53015063966; [ $KIND = old ] && RUN=52757564500
for a in rootfs aot aot-debian aot-linuxapps; do gh run download $RUN -n $a -D t/$a & done; wait
sudo apt-get update -qq; sudo apt-get install -y -qq bc clang imagemagick x11-utils x11-xserver-utils xdotool > /dev/null 2>&1
mkdir -p tb; cp t/aot/aot_*.c t/aot-debian/aot_*.c t/aot-linuxapps/aot_*.c tb/ ; rm -f tb/aot_table.c; ls tb | wc -l
{ echo '#include "aot.h"'; for f in tb/aot_*.c; do echo "extern const struct aoi_aot_lib $(basename $f .c);"; done
  printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for f in tb/aot_*.c; do printf ' &%s,' $(basename $f .c); done; echo ' 0 };'; } > /tmp/at.c; mv /tmp/at.c tb/aot_table.c
ls tb/*.c | xargs -P 4 -I{} sh -c 'clang -Os -w -std=gnu11 -Icore -DAOI_AOT -c {} -o {}.o || echo "no {}"'
CORE=$(sed -n 's/^CORE *:= //p' Makefile)
clang -O2 -w -std=gnu11 -Icore -DAOI_AOT -o lx tools/lxrun.c $CORE tb/*.o -lm -lpthread || exit 1
R=$W/root; mkdir -p $R; tar -xzf t/rootfs/rootfs-debian.tar.gz -C $R
TAG=$(python3 -c "import json;print(json.load(open('lxios/LxTerm/linuxapps.json'))['tag'])")
for a in x-base writer; do curl -fsSL https://github.com/$GH_REPO/releases/download/$TAG/$a.tar.gz | tar -xz -C $R; done
sudo chroot $R /bin/sh -c 'ldconfig; glib-compile-schemas /usr/share/glib-2.0/schemas 2>/dev/null; true'; sudo chown -R $(id -u) $R; mkdir -p $R/tmp
python3 - <<'P'
import re
s=open('lxios/LxTerm/Distros.swift',encoding='utf-8').read()
m=re.search(r'helpers\.append\(\("pocket-x", """\n(.*?)\n\s*"""\)\)',s,re.S)
l=m.group(1).split('\n'); n=len(l[0])-len(l[0].lstrip())
t='\n'.join(x[n:] for x in l).replace('\\\\','\\').replace('-AlwaysShared','-AlwaysShared -listen tcp -ac')
open('root/usr/local/bin/pocket-x','w',encoding='utf-8',newline='').write(t+'\n')
P
chmod 755 $R/usr/local/bin/pocket-x
cp /etc/resolv.conf $R/etc/ 2>/dev/null
if true; then
  cat > m.c <<'C'
#include <stdio.h>
#include "modes.h"
int main(int c, char **v) { printf("lost %d\n", aoi_modes_lost(v[1])); printf("changed %lu\n", aoi_modes_restore(v[1])); return 0; }
C
  cc -Ilxios/LxTerm -o m m.c lxios/LxTerm/modes.c
fi
echo 478x582 > $R/tmp/pocket-x-13.size
export LXRUN_QUIET=1; [ $KIND = off ] && export AOI_AOT=0
start() { ./lx -e HOME=/root -e LANG=C.UTF-8 -e PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin $R /bin/bash -c "pocket-x 7013 'libreoffice-writer libreoffice-gtk3' /usr/bin/libreoffice --writer" > out/log$1.txt 2>&1 & L=$!; }
look() { DISPLAY=127.0.0.1:13 import -window root out/$1.png 2>/dev/null; }
D="env DISPLAY=127.0.0.1:13"
win() { $D timeout 10 xwininfo -root -tree 2>/dev/null | grep -c 'LibreOffice Writer'; }
for n in 1 2 3; do
  # 1: as installed; 2: the app was ended and its files came to a new iPhone; 3: ended once more
  if [ $n = 2 ]; then find $R -type f -exec chmod a-x {} +; ./m $R; fi
  [ $n = 1 ] || chmod 644 $R/tmp/OSL_PIPE*
  echo "left: $(ls -la $R/tmp | grep OSL)"
  t0=$(date +%s); start $n; up=
  while [ $(($(date +%s) - t0)) -lt 90 ]; do
    sleep 2; kill -0 $L 2>/dev/null || break
    grep -q ended $R/tmp/pocket-x-13.step 2>/dev/null && break
    [ "$(win)" -gt 0 ] && { up=$(($(date +%s) - t0)); break; }
  done
  echo "== $KIND, start $n: window after ${up:-NONE} s, step $(cat $R/tmp/pocket-x-13.step)"; sleep 5; look $n-open; tail -4 out/log$n.txt | cut -c1-200
  kill -9 $L 2>/dev/null; sleep 2
done
true
