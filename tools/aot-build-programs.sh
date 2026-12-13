#!/bin/sh
# Programs (lxios/LxTerm/programs.json) translated ahead of time, for the app: the exact builds
# the catalog pins, so a table always matches what Programs installs (by build-id; a program
# that updates itself runs interpreted, as before). Bun executables such as Claude Code have
# several executable segments: a table per segment (tools/aotgen.c AOTGEN_SEGMENT). Coverage
# 90% of the training samples and -Os (project.yml) keep the size down: for Claude Code ~4 MB
# zipped for ~2x faster start (measured 2026-12-13, tools/explore-aot-claude.sh). The app's
# budget is 100 MB in all.
# Before OUT is written, every check must give the same output with the tables as without.
# usage: sudo sh tools/aot-build-programs.sh ROOT OUT   (ROOT: rootfs-debian.tar.gz unpacked)
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
R=$(cd "$1" && pwd); OUT=$2
cd "$DIR" || exit 1
CORE=$(sed -n 's/^CORE *:= //p' Makefile)
COVER=0.90
mkdir -p build
make -s build/lxrun || exit 1
cc -O2 -Wall -o build/aotgen tools/aotgen.c || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"
export HOME=/root DISABLE_AUTOUPDATER=1
rm -rf build/aotp; mkdir -p build/aotp/c build/aotp/o
# id, glibc binary as programs.json names it, training argument lists (| between), checks
for spec in "claude|claude|--version|--help|-p hi|doctor|-p hi"; do
    id=${spec%%|*}; rest=${spec#*|}; cmd=${rest%%|*}; train=${rest#*|}
    url=$(python3 -c "import json,sys; p=next(p for p in json.load(open('lxios/LxTerm/programs.json'))['programs'] if p['id']==sys.argv[1]); print(p['variants'].get('glibc', p['variants'].get('any'))['url'])" "$id") || continue
    echo "== $id: $url"
    curl -fsSL -o "$R/usr/local/bin/$cmd" "$url" && chmod +x "$R/usr/local/bin/$cmd" || { echo "   download failed"; continue; }
    mkdir -p build/aotp/prof/$id build/aotp/ranges/$id
    k=0; IFS='|'
    for args in $train; do
        k=$((k + 1)); IFS=' '
        LXRUN_PROF=build/aotp/prof/$id/$k.prof LXRUN_QUIET=1 timeout 900 build/lxrun "$R" "/usr/local/bin/$cmd" $args < /dev/null > /dev/null 2>&1
        IFS='|'
    done
    unset IFS
    python3 tests/linux/prof_funcs.py "$R" $COVER build/aotp/ranges/$id build/aotp/prof/$id/*.prof > /dev/null 2>&1
    f=build/aotp/ranges/$id/$cmd.ranges
    [ -s "$f" ] || { echo "   no samples"; continue; }
    for s in 0 1 2 3 4 5; do
        n=prog_${id}_s$s
        AOTGEN_SEGMENT=$s build/aotgen "$R/usr/local/bin/$cmd" $n build/aotp/c/aot_$n.c "$f" > /tmp/aotgen.log 2>&1 || continue
        echo "   $(tail -1 /tmp/aotgen.log)"
        cc -Os -g0 -w -std=gnu11 -Icore -DAOI_AOT -c build/aotp/c/aot_$n.c -o build/aotp/o/aot_$n.o || rm -f build/aotp/c/aot_$n.c
    done
done
ls build/aotp/c/aot_*.c > /dev/null 2>&1 || { echo "no tables"; exit 1; }
names=$(for f in build/aotp/c/aot_*.c; do basename "$f" .c; done)
{ echo '#ifdef AOI_AOT'; echo '#include "aot.h"'
  for n in $names; do echo "extern const struct aoi_aot_lib $n;"; done
  printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for n in $names; do printf ' &%s,' $n; done; echo ' 0 };'
  echo '#endif'; } > build/aotp/table.c
cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-aot tools/lxrun.c $CORE build/aotp/o/*.o build/aotp/table.c -lm -lpthread || exit 1
z=0; for o in build/aotp/o/*.o; do z=$((z + $(gzip -9 -c "$o" | wc -c))); done
echo "== tables: $(echo $names | wc -w), about $((z / 1024)) KiB zipped"
bad=0
for args in '--version' '--help' '-p hi'; do
    for b in lxrun lxrun-aot; do
        t0=$(date +%s.%N)
        LXRUN_QUIET=1 timeout 900 build/$b "$R" /usr/local/bin/claude $args < /dev/null > /tmp/o.$b 2>&1
        echo "$(date +%s.%N) - $t0" | bc > /tmp/t.$b
    done
    cmp -s /tmp/o.lxrun /tmp/o.lxrun-aot && same=same || { same=DIFFERENT; bad=1; }
    printf '   claude %-10s interpreted %6.2f s  translated %6.2f s  output %s\n' "$args" "$(cat /tmp/t.lxrun)" "$(cat /tmp/t.lxrun-aot)" $same
done
[ $bad = 0 ] || { echo "outputs differ: no tables"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT" && cp build/aotp/c/aot_*.c "$OUT/" && ls -l "$OUT"
