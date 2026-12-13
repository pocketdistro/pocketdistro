#!/bin/sh
# ldconfig in the Debian root the app bundles, with lxrun and with the AOT tables:
# dpkg runs it after every package that ships a library, silent for minutes on a phone.
# usage: sudo sh tools/explore-ldconfig.sh ROOT
R=$1
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
CORE=$(sed -n 's/^CORE *:= //p' Makefile)
mkdir -p build tabs
make -s build/lxrun || exit 1
cp aot/aot_*.c aot-debian/aot_*.c tabs/ 2>/dev/null; rm -f tabs/aot_table.c
names=$(for f in tabs/aot_*.c; do basename "$f" .c; done)
echo "== tables: $names"
{ echo '#ifdef AOI_AOT'; echo '#include "aot.h"'
  for n in $names; do echo "extern const struct aoi_aot_lib $n;"; done
  printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for n in $names; do printf ' &%s,' "$n"; done; echo ' 0 };'
  echo '#endif'; } > tabs/aot_table.c
for n in $names; do cc -O1 -g0 -w -std=gnu11 -Icore -DAOI_AOT -c "tabs/$n.c" -o "tabs/$n.o" || exit 1; done
cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-aot tools/lxrun.c $CORE tabs/aot_*.o tabs/aot_table.c -lm -lpthread || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"
v=$(curl -fsSL https://downloads.claude.ai/claude-code-releases/latest)
# ldconfig (dpkg's libc-bin trigger, after every package with a library): how long, where it goes
echo "== libs: $(find "$R/usr/lib" "$R/lib" -name '*.so*' 2>/dev/null | wc -l) files"
for b in lxrun-aot lxrun; do
    for cmd in 'ldconfig' 'ldconfig -X' 'ldconfig -N'; do
        echo "== $b: $cmd"
        LXRUN_QUIET=1 timeout 900 /usr/bin/time -f "   (%e s, user %U s, sys %S s, rc %x)" build/$b "$R" /bin/bash -c "$cmd" 2>&1 | tail -n 4
    done
done
echo "== profile of ldconfig (lxrun, by program and function)"
LXRUN_QUIET=1 LXRUN_PROF=/tmp/ld.prof timeout 900 build/lxrun "$R" /sbin/ldconfig > /dev/null 2>&1
head -1 /tmp/ld.prof
awk 'NR>1 {n[$2]+=$1} END {for (k in n) print n[k], k}' /tmp/ld.prof | sort -rn | head -8
python3 tests/linux/prof_resolve.py /tmp/ld.prof "$R" 30 2>&1 | head -30
echo "== ldconfig -v count"
LXRUN_QUIET=1 build/lxrun "$R" /sbin/ldconfig -v 2>/dev/null | wc -l
