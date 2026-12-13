#!/bin/sh
# apt-get install of one small library (libatomic1, what Programs installs for Node.js) in
# the Debian root the app bundles, each output line stamped with seconds since the start:
# on the phone it stayed silent after "Processing triggers for libc-bin".
# usage: sudo sh tools/explore-aptinstall.sh ROOT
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
stamp() { awk -v t0="$(date +%s.%N)" '{ "date +%s.%N" | getline t; close("date +%s.%N"); printf "%7.2f  %s\n", t - t0, $0; fflush() }'; }
for b in lxrun-aot lxrun; do
    echo "== $b"
    LXRUN_QUIET=1 build/$b "$R" /bin/sh -c 'dpkg -r libatomic1 >/dev/null 2>&1; rm -rf /var/lib/apt/lists/*' >/dev/null 2>&1
    LXRUN_QUIET=1 timeout 1500 build/$b "$R" /bin/sh -c '{ ls /var/lib/apt/lists/*_Packages >/dev/null 2>&1 || apt-get update; } && apt-get install -y libatomic1; echo "rc $?"' 2>&1 | stamp
    echo "== $b: install again (lists present)"
    LXRUN_QUIET=1 build/$b "$R" /usr/bin/dpkg -r libatomic1 >/dev/null 2>&1
    LXRUN_QUIET=1 timeout 900 build/$b "$R" /bin/sh -c 'apt-get install -y libatomic1; echo "rc $?"' 2>&1 | stamp
    echo "== $b: dpkg --triggers-only / ldconfig"
    LXRUN_QUIET=1 timeout 300 /usr/bin/time -f "   (%e s)" build/$b "$R" /usr/bin/dpkg --triggers-only -a 2>&1 | tail -2
done
