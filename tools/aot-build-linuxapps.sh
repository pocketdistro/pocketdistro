#!/bin/sh
# The Linux apps' shared libraries translated ahead of time, for the app (core/aot.c), as
# tools/aot-build-debian.sh does for apt: the X server (Xtigervnc), JWM, GTK 3, GLib, cairo,
# pango, HarfBuzz, FreeType, fontconfig, pixman, Tk, Qt... from the ready-made archives
# (tools/linux-apps.py; the tables match a library by its build-id, so they fit exactly the
# archives the app downloads), trained on the apps opened and used through noVNC
# (tools/aot-train-linuxapps.py). Libraries Debian's tables already have (libc, Python...)
# are left out. Checked before OUT is written. Names are x_*.
# usage: sudo sh tools/aot-build-linuxapps.sh ROOT ARCHIVES OUT [APP...]
#   ROOT: rootfs-debian.tar.gz unpacked (changed); ARCHIVES: tools/linux-apps.py's OUTDIR
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
R=$(cd "$1" && pwd); A=$(cd "$2" && pwd); OUT=$3; shift 3
APPS=${*:-thonny mousepad gnumeric abiword geany pcmanfm mines dillo sqlitebrowser qalculate}
cd "$DIR" || exit 1
CORE=$(sed -n 's/^CORE *:= //p' Makefile)
COVER=${COVER:-0.92}
mkdir -p build
make -s build/lxrun || exit 1
cc -O2 -Wall -o build/aotgen tools/aotgen.c || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"
echo "== archives into the root: x-base $APPS"
for a in x-base $APPS; do tar -xzf "$A/$a.tar.gz" -C "$R" || { echo "no $a"; exit 1; }; done
chroot "$R" /bin/sh -c 'ldconfig; glib-compile-schemas /usr/share/glib-2.0/schemas 2>/dev/null; true'

echo "== debug symbols (function bounds), natively"
mount -t proc proc "$R/proc"; mount --rbind /dev "$R/dev"
chmod 1777 "$R/tmp"
chroot "$R" /bin/bash -c '. /etc/os-release; echo "deb http://deb.debian.org/debian-debug $VERSION_CODENAME-debug main" > /etc/apt/sources.list.d/lx-debug.list
apt-get update -qq -o APT::Sandbox::User=root 2>&1 | tail -n 3
for p in tigervnc-standalone-server-dbgsym jwm-dbgsym libgtk-3-0t64-dbgsym libglib2.0-0t64-dbgsym libcairo2-dbgsym \
         libpango-1.0-0-dbgsym libpangocairo-1.0-0-dbgsym libpangoft2-1.0-0-dbgsym libharfbuzz0b-dbgsym libfreetype6-dbgsym \
         libfontconfig1-dbgsym libpixman-1-0-dbgsym libx11-6-dbgsym libxcb1-dbgsym libgdk-pixbuf-2.0-0-dbgsym libpng16-16t64-dbgsym \
         libtk8.6-dbgsym libtcl8.6-dbgsym libxft2-dbgsym libjpeg62-turbo-dbgsym libexpat1-dbgsym libffi8-dbgsym libpcre2-8-0-dbgsym \
         libqt6core6t64-dbgsym libqt6gui6t64-dbgsym libqt6widgets6t64-dbgsym libqt5core5t64-dbgsym libqt5gui5t64-dbgsym libqt5widgets5t64-dbgsym \
         libfltk1.3t64-dbgsym libgoffice-0.10-10-dbgsym libgsf-1-114-dbgsym libxml2-dbgsym libepoxy0-dbgsym libfribidi0-dbgsym \
         libgraphite2-3-dbgsym libbrotli1-dbgsym libxrender1-dbgsym libxext6-dbgsym libxi6-dbgsym libatk1.0-0t64-dbgsym; do
    apt-get install -y -qq -o APT::Sandbox::User=root "$p" > /dev/null 2>&1 && echo "   $p" || echo "   (no $p)"
done
rm -f /etc/apt/sources.list.d/lx-debug.list'
umount -R "$R/dev" "$R/proc"

echo "== training (interpreted, sampled)"
pip3 install --break-system-packages -q playwright > /dev/null 2>&1 && python3 -m playwright install --with-deps chromium > /dev/null 2>&1 || { echo "no chromium"; exit 1; }
rm -rf build/xaot; mkdir -p build/xaot/prof build/xaot/ranges build/xaot/c build/xaot/o
python3 tools/aot-train-linuxapps.py "$R" build/lxrun build/xaot/prof $APPS
ls -la build/xaot/prof; cp /tmp/train-*.log . 2>/dev/null; for f in xserver jwm websockify; do echo "   $f log:"; tail -5 /tmp/train-$f.log; done
PROF_EXCLUDE='^_*(mem(cpy|move|set|chr|cmp)|rawmemchr|str(len|nlen|chr|chrnul|rchr|cmp|ncmp|cpy)|stpcpy)(_|$)' \
    python3 tests/linux/prof_funcs.py "$R" $COVER build/xaot/ranges build/xaot/prof/*.prof > /tmp/funcs.log 2>&1; tail -60 /tmp/funcs.log

echo "== translated"
# (Debian's tables have these: tools/aot-build-debian.sh)
SKIP='^(libLLVM|libgallium|libc\.so|ld-linux|libstdc\+\+|libz\.so|liblzma|libzstd|python3|libpython|bash|libgcc_s|libapt|dpkg|liblz4|libxxhash)'
KEEP=${KEEP:-'^(Xtigervnc|libgtk-3|libgdk-3|libcairo\.|libpango|libharfbuzz\.|libfreetype|libfontconfig|libpixman|libglib-2|libgobject|libgio-2|libX11\.|libxcb\.|libQt5(Core|Gui|Widgets)|libQt6(Core|Gui|Widgets)|libtcl8|libtk8|libgdk_pixbuf|libpng16|libexpat|libfribidi|libgraphite2)'}
names=""
for rf in build/xaot/ranges/*.ranges; do
    b=$(basename "$rf" .ranges)
    echo "$b" | grep -Eq "$SKIP" && continue
    echo "$b" | grep -Eq "$KEEP" || continue                     # (what every app draws through; an app's own code is left out: size)
    [ "$(wc -l < "$rf")" -ge 4 ] || continue                   # (a few samples: not worth a table)
    real=$(find "$R/usr" -name "$b" -type f 2>/dev/null | grep -v /usr/lib/debug | head -1)
    [ -n "$real" ] || { echo "   (no file $b)"; continue; }
    n=x_$(echo "$b" | sed 's/\.so.*//; s/[^A-Za-z0-9]/_/g')
    build/aotgen "$real" "$n" "build/xaot/c/aot_$n.c" "$rf" > /tmp/aotgen.log 2>&1 || { rm -f "build/xaot/c/aot_$n.c"; continue; }
    cc -Os -g0 -w -std=gnu11 -Icore -DAOI_AOT -c "build/xaot/c/aot_$n.c" -o "build/xaot/o/aot_$n.o" || { rm -f "build/xaot/c/aot_$n.c"; continue; }
    names="$names aot_$n"
    echo "   $n: $(tail -1 /tmp/aotgen.log), $(($(gzip -9 -c "build/xaot/o/aot_$n.o" | wc -c) / 1024)) KiB zipped"
done
[ -n "$names" ] || { echo "no tables"; exit 1; }
{ echo '#ifdef AOI_AOT'; echo '#include "aot.h"'
  for n in $names; do echo "extern const struct aoi_aot_lib $n;"; done
  printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for n in $names; do printf ' &%s,' $n; done; echo ' 0 };'
  echo '#endif'; } > build/xaot/table.c
cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-xaot tools/lxrun.c $CORE build/xaot/o/*.o build/xaot/table.c -lm -lpthread || exit 1
z=0; for o in build/xaot/o/*.o; do z=$((z + $(gzip -9 -c "$o" | wc -c))); done
echo "== tables: $(echo $names | wc -w), about $((z / 1024)) KiB zipped"
bad=0
LXRUN_QUIET=1 timeout 600 build/lxrun "$R" /bin/sh -c 'fc-cache -f > /dev/null 2>&1; fc-list > /dev/null 2>&1' < /dev/null   # (the font cache made first: both runs read it)
for c in "fc-list | sort | head -20" "python3 -c 'import tkinter; print(tkinter.TkVersion)'" "Xtigervnc -version 2>&1 | head -2" \
         "python3 -c 'import gi' 2>&1 | head -1; echo ok" "xdpyinfo -version 2>&1 | head -1"; do
    for b in lxrun lxrun-xaot; do
        LXRUN_QUIET=1 timeout 600 build/$b "$R" /bin/sh -c "$c" < /dev/null > /tmp/o.$b 2>&1
    done
    cmp -s /tmp/o.lxrun /tmp/o.lxrun-xaot && echo "   same: $c" || { echo "   DIFFERENT: $c"; diff /tmp/o.lxrun /tmp/o.lxrun-xaot | head -20; bad=1; }
done
[ $bad = 0 ] || { echo "outputs differ: no tables"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT" && cp build/xaot/c/aot_*.c "$OUT/" && ls -l "$OUT" | tail -n +2 | awk '{s+=$5} END {print "== C sources:", s/1048576, "MiB"}'
if [ -n "${AGAIN:-}" ]; then
    echo "== measured: no tables, the shipped ones, the new ones"
    rm -rf build/ship; mkdir -p build/ship
    for c in shipped/aot_*.c; do cc -Os -g0 -w -std=gnu11 -Icore -DAOI_AOT -c "$c" -o "build/ship/$(basename "$c" .c).o" & [ $(jobs | wc -l) -ge 4 ] && wait; done; wait
    { echo '#ifdef AOI_AOT'; echo '#include "aot.h"'
      for o in build/ship/*.o; do echo "extern const struct aoi_aot_lib $(basename "$o" .o);"; done
      printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for o in build/ship/*.o; do printf ' &%s,' "$(basename "$o" .o)"; done; echo ' 0 };'
      echo '#endif'; } > build/ship.c
    cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-ship tools/lxrun.c $CORE build/ship/*.o build/ship.c -lm -lpthread || exit 1
    timeout 1500 python3 tools/aot-measure-linuxapps.py "$R" none=build/lxrun,shipped=build/lxrun-ship,new=build/lxrun-xaot $APPS
fi
