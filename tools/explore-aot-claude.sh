#!/bin/sh
# Programs + AOT: Claude Code's own executable (the build programs.json pins) translated ahead
# of time as tools/aot-build-debian.sh does for apt: a training run under LXRUN_PROF, the
# hottest pages (no symbols: 512-byte windows around samples) through tools/aotgen.c, then
# start-up times with and without the table, the same output, and the table's size.
# usage: sudo sh tools/explore-aot-claude.sh ROOT
R=$(cd "$1" && pwd)
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
CORE=$(sed -n 's/^CORE *:= //p' Makefile)
mkdir -p build
make -s build/lxrun 2>/dev/null || exit 1
cc -O2 -Wall -o build/aotgen tools/aotgen.c || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"
url=$(python3 -c "import json; print(next(p for p in json.load(open('lxios/LxTerm/programs.json'))['programs'] if p['id']=='claude')['variants']['glibc']['url'])")
echo "== $url"
curl -fsSL -o "$R/usr/local/bin/claude" "$url" && chmod +x "$R/usr/local/bin/claude" || exit 1
ls -l "$R/usr/local/bin/claude"
readelf -lW "$R/usr/local/bin/claude" | sed -n '/Program Headers/,/Section to Segment/p'
readelf -SW "$R/usr/local/bin/claude" | grep -E "\.text|\.plt|Nr\]|AX"
[ -n "${HEADERS_ONLY:-}" ] && exit 0
export HOME=/root DISABLE_AUTOUPDATER=1
echo "== training"
rm -rf build/prof build/ranges build/aot; mkdir -p build/prof build/ranges build/aot
k=0
for args in '--version' '--help' '-p hi' 'doctor' '-p hi'; do
    k=$((k + 1)); cmd="claude $args"
    LXRUN_PROF=build/prof/$k.prof LXRUN_QUIET=1 timeout 900 build/lxrun "$R" /usr/local/bin/claude $args < /dev/null > /dev/null 2>&1
    echo "   $cmd: $(head -1 build/prof/$k.prof)"
done
for c in 0.90 0.99; do
    rm -rf build/ranges build/aot build/aot_*.o; mkdir -p build/ranges build/aot
    python3 tests/linux/prof_funcs.py "$R" $c build/ranges build/prof/*.prof > /dev/null 2>&1
    f=build/ranges/claude.ranges
    [ -s "$f" ] || { echo "   no ranges for claude ($c)"; ls build/ranges | head; continue; }
    bytes=$(awk '{ s += strtonum("0x" $2) - strtonum("0x" $1) } END { print s }' "$f")
    names=""
    for k in 0 1 2 3 4 5; do
        n=claude_$(echo $c | tr . _)_s$k
        AOTGEN_SEGMENT=$k build/aotgen "$R/usr/local/bin/claude" $n build/aot/aot_$n.c "$f" > /tmp/aotgen.log 2>&1 || { grep -v "no pages\|no executable" /tmp/aotgen.log | tail -3; continue; }
        echo "   segment $k: $(tail -1 /tmp/aotgen.log)"
        cc -O1 -g0 -w -std=gnu11 -Icore -DAOI_AOT -c build/aot/aot_$n.c -o build/aot_$n.o || { echo "   cc failed ($n)"; continue; }
        names="$names $n"
    done
    { echo '#ifdef AOI_AOT'; echo '#include "aot.h"'
      for n in $names; do echo "extern const struct aoi_aot_lib aot_$n;"; done
      printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for n in $names; do printf ' &aot_%s,' $n; done; echo ' 0 };'
      echo '#endif'; } > build/aot/aot_table.c
    cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-aot tools/lxrun.c $CORE build/aot_*.o build/aot/aot_table.c -lm -lpthread || { echo "   link failed"; continue; }
    echo "== cover $c: $(wc -l < "$f") ranges, $((bytes / 1024)) KiB of guest code, objects $(( $(cat build/aot_*.o | wc -c) / 1024 )) KiB"
    for args in '--version' '-p hi' '--help'; do
        for b in lxrun lxrun-aot; do
            t0=$(date +%s.%N)
            LXRUN_STATS=1 LXRUN_QUIET=1 timeout 900 build/$b "$R" /usr/local/bin/claude $args < /dev/null > /tmp/o.$b 2>/tmp/e.$b
            printf '   claude %-10s %-9s %6.2f s  %s  %s\n' "$args" "$b" "$(echo "$(date +%s.%N) - $t0" | bc)" "$(head -1 /tmp/o.$b | cut -c1-40)" "$(grep -i aot /tmp/e.$b | tail -1 | cut -c1-80)"
        done
        cmp -s /tmp/o.lxrun /tmp/o.lxrun-aot && echo "   same output" || echo "   OUTPUT DIFFERS"
    done
done
