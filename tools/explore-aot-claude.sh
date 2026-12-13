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
sizeof() {   # object sizes: code+data (size), stripped, stripped and zipped (an .ipa is a zip)
    t=0; z=0; d=0
    for o in "$@"; do
        set -- $(size "$o" | tail -1); d=$((d + $1 + $2))
        strip -o /tmp/s.o "$o" 2>/dev/null || cp "$o" /tmp/s.o
        t=$((t + $(stat -c %s /tmp/s.o))); z=$((z + $(gzip -9 -c /tmp/s.o | wc -c)))
    done
    echo "code+data $((d / 1024)) KiB, stripped $((t / 1024)) KiB, zipped $((z / 1024)) KiB"
}
for c in 0.50 0.70 0.90; do
  for opt in -O1 -Os; do
    rm -rf build/ranges build/aot build/aot_*.o; mkdir -p build/ranges build/aot
    python3 tests/linux/prof_funcs.py "$R" $c build/ranges build/prof/*.prof > /dev/null 2>&1
    f=build/ranges/claude.ranges
    [ -s "$f" ] || { echo "   no ranges for claude ($c)"; continue; }
    names=""
    for k in 0 1 2 3 4 5; do
        n=claude_$(echo $c | tr . _)_s$k
        AOTGEN_SEGMENT=$k build/aotgen "$R/usr/local/bin/claude" $n build/aot/aot_$n.c "$f" > /tmp/aotgen.log 2>&1 || continue
        cc $opt -g0 -w -std=gnu11 -Icore -DAOI_AOT -c build/aot/aot_$n.c -o build/aot_$n.o || { echo "   cc failed ($n)"; continue; }
        names="$names $n"
    done
    { echo '#ifdef AOI_AOT'; echo '#include "aot.h"'
      for n in $names; do echo "extern const struct aoi_aot_lib aot_$n;"; done
      printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for n in $names; do printf ' &aot_%s,' $n; done; echo ' 0 };'
      echo '#endif'; } > build/aot/aot_table.c
    cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-aot tools/lxrun.c $CORE build/aot_*.o build/aot/aot_table.c -lm -lpthread || { echo "   link failed"; continue; }
    echo "== cover $c $opt: $(wc -l < "$f") ranges; $(sizeof build/aot_*.o)"
    for args in '-p hi' '--help'; do
        best=999; for r in 1 2; do
            t0=$(date +%s.%N)
            LXRUN_QUIET=1 timeout 900 build/lxrun-aot "$R" /usr/local/bin/claude $args < /dev/null > /tmp/o.aot 2>/dev/null
            t=$(echo "$(date +%s.%N) - $t0" | bc); best=$(echo "if ($t < $best) $t else $best" | bc)
        done
        printf '   claude %-8s %6.2f s\n' "$args" "$best"
    done
  done
done
echo "== interpreted"
for args in '-p hi' '--help'; do
    t0=$(date +%s.%N); LXRUN_QUIET=1 timeout 900 build/lxrun "$R" /usr/local/bin/claude $args < /dev/null > /dev/null 2>&1
    printf '   claude %-8s %6.2f s\n' "$args" "$(echo "$(date +%s.%N) - $t0" | bc)"
done
