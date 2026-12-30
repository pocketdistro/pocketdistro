#!/bin/sh
# Debian's apt libraries translated ahead of time, for the app (core/aot.c), as
# tools/aot-build.sh does for AlmaLinux's dnf: a training run under LXRUN_PROF picks, in
# each library, the functions that hold 99% of its samples (bounds from Debian's dbgsym
# packages), tools/aotgen.c turns their pages into C. The tables match a library by its
# build-id, so they fit the root the app bundles (scripts/make-roots.sh's, ROOT here); an
# apt upgrade that brings another build runs interpreted as before.
# Before OUT is written, lxrun is built with the tables and every check command must give
# the same output as without them. Names are deb_*, apart from AlmaLinux's.
# usage: sudo sh tools/aot-build-debian.sh ROOT OUT   (ROOT: rootfs-debian.tar.gz unpacked; changed)
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
R=$(cd "$1" && pwd); OUT=$2
cd "$DIR" || exit 1
CORE=$(sed -n 's/^CORE *:= //p' Makefile)
mkdir -p build
make -s build/lxrun || exit 1
cc -O2 -Wall -o build/aotgen tools/aotgen.c || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"
LXRUN_QUIET=1 timeout 1800 build/lxrun "$R" /bin/bash -c 'apt-get update' > /dev/null 2>&1   # (lists for all runs)

echo "== training (interpreted, sampled)"
rm -rf build/prof build/ranges; mkdir -p build/prof
k=0
for cmd in 'apt-cache policy tree' 'apt-get install -s tree' 'apt-get install -s build-essential' \
           'apt-get install -y tree; apt-get remove -y tree' 'apt list --installed' 'apt-cache search json' \
           'apt-cache show python3' 'apt-get update' 'apt-get upgrade -s' 'dpkg -l' \
           'apt-get install -y --no-install-recommends htop; apt-get purge -y htop' \
           'for ((i=0;i<30000;i++)); do ((s+=i)); done; echo "$s"' \
           'exec ls -lR /usr/share' 'exec ls -lR --color=always /usr/lib' 'exec grep -rn license /usr/share/doc' 'exec grep -rnE "[a-z]+_[0-9]+" /etc /usr/share/doc' \
           'exec find /usr -name "*.so*" -size +1k' 'exec sort /var/lib/dpkg/status' 'exec sort -k2 -n /var/lib/dpkg/status' \
           'exec sed -E "s/([a-z]+)-([0-9.]+)/\2 \1/g" /var/lib/dpkg/status'; do
    k=$((k + 1))
    LXRUN_PROF=build/prof/$k.prof LXRUN_QUIET=1 timeout 1800 build/lxrun "$R" /bin/bash -c "$cmd" > /dev/null 2>&1
done
# LXRUN_PROF samples the main process only. Include the interpreter loop itself.
LXRUN_PROF=build/prof/python.prof LXRUN_QUIET=1 timeout 1800 build/lxrun "$R" /usr/bin/python3 -B -c '
import json, re
s=0
for i in range(300000): s+=i
d=[{"k": i} for i in range(30000)]
print(s, len(re.findall(r"[0-9]+", json.dumps(d))))' >/dev/null || exit 1
# Profile a fresh interpreter as well. Module loading and path lookups are
# underrepresented in a long-running arithmetic/JSON process.
LXRUN_PROF=build/prof/python-imports.prof LXRUN_QUIET=1 timeout 1800 build/lxrun "$R" /usr/bin/python3 -B -c '
import re, json, pathlib, sqlite3, datetime, gzip, urllib.parse, argparse, collections, csv' >/dev/null || exit 1
echo "== debug symbols (function bounds), of the shipped versions"
python3 tools/debug-symbols.py "$R" libapt-pkg7.0-dbgsym apt-dbgsym liblz4-1-dbgsym libxxhash0-dbgsym libc6-dbg \
    libstdc++6-dbgsym libgcc-s1-dbgsym dpkg-dbgsym bash-dbgsym zlib1g-dbgsym liblzma5-dbgsym libzstd1-dbgsym \
    libbz2-1.0-dbgsym libgnutls30t64-dbgsym libpython3.13-dbgsym libpython3.13-minimal-dbgsym python3.13-dbgsym \
    libudev1-dbgsym libsystemd0-dbgsym coreutils-dbgsym grep-dbgsym findutils-dbgsym sed-dbgsym libpcre2-8-0-dbgsym libselinux1-dbgsym
PROF_EXCLUDE='^_*(mem(cpy|move|set|chr|cmp)|rawmemchr|str(len|nlen|chr|chrnul|rchr|cmp|ncmp|cpy)|stpcpy)(_|$)' \
    python3 tests/linux/prof_funcs.py "$R" 0.99 build/ranges build/prof/*.prof

echo "== translated"
A=usr/lib/aarch64-linux-gnu
LIBS="deb_aptpkg:$A/libapt-pkg.so.7.0 deb_aptpriv:$A/libapt-private.so.0.0 deb_lz4:$A/liblz4.so.1 deb_xxhash:$A/libxxhash.so.0 deb_stdcxx:$A/libstdc++.so.6 deb_libc:$A/libc.so.6 deb_ldso:$A/ld-linux-aarch64.so.1 deb_dpkg:usr/bin/dpkg deb_bash:usr/bin/bash deb_z:$A/libz.so.1 deb_lzma:$A/liblzma.so.5 deb_zstd:$A/libzstd.so.1 deb_python:usr/bin/python3.13 deb_gcc:$A/libgcc_s.so.1 deb_ls:usr/bin/ls deb_sort:usr/bin/sort deb_grep:usr/bin/grep deb_find:usr/bin/find deb_sed:usr/bin/sed"
rm -rf build/aot; mkdir -p build/aot
TABLE="#include \"aot.h\"
"; REFS=""; total=0
for l in $LIBS; do
    name=${l%%:*}; real=$(readlink -f "$R/${l#*:}")
    [ -f "$real" ] || { echo "   (no ${l#*:})"; continue; }
    rf="build/ranges/$(basename "$real").ranges"
    [ -s "$rf" ] || { echo "   (no samples in $(basename "$real"))"; continue; }
    build/aotgen "$real" "$name" "build/aot/aot_$name.c" "$rf" || { rm -f "build/aot/aot_$name.c"; continue; }
    cc -O1 -g0 -w -std=gnu11 -Icore -DAOI_AOT -c "build/aot/aot_$name.c" -o "build/aot_$name.o" || { rm -f "build/aot/aot_$name.c"; continue; }
    sz=$(stat -c %s "build/aot_$name.o"); total=$((total + sz))
    TABLE="${TABLE}extern const struct aoi_aot_lib aot_$name;
"; REFS="$REFS &aot_$name,"
done
echo "   all translated code: $((total / 1024)) KiB of objects (this host)"
printf "/* Generated by tools/aot-build-debian.sh. */\n#ifdef AOI_AOT\n${TABLE}const struct aoi_aot_lib *const aoi_aot_libs[] = {$REFS 0 };\n#endif\n" > build/aot/aot_table.c
cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-aot tools/lxrun.c $CORE build/aot_*.o build/aot/aot_table.c -lm -lpthread || { echo "link failed"; exit 1; }

bad=0
check() {   # check LABEL COMMAND: same output with the tables, and the time
    for b in lxrun lxrun-aot; do
        t0=$(date +%s.%N)
        LXRUN_STATS=1 LXRUN_QUIET=1 timeout 1800 build/$b "$R" /bin/bash -c "$2" > /tmp/out.$b 2> /tmp/err.$b
        echo "$(date +%s.%N) - $t0" | bc > /tmp/t.$b
    done
    sed -i -e 's/ *[0-9.]* [kMG]\?B\/s.*//' -e 's/Fetched .* in .*//' /tmp/out.lxrun /tmp/out.lxrun-aot
    if cmp -s /tmp/out.lxrun /tmp/out.lxrun-aot; then same=same; else same=DIFFERENT; bad=1; fi
    a=$(cat /tmp/t.lxrun); b=$(cat /tmp/t.lxrun-aot)
    printf '%-30s interpreted %7.2f s   translated %7.2f s   %4.0f%%   output %s\n' "$1" "$a" "$b" "$(echo "100 * (1 - $b / $a)" | bc -l)" "$same"
    [ $same = same ] || { diff /tmp/out.lxrun /tmp/out.lxrun-aot | head -n 10; tail -n 4 /tmp/err.lxrun-aot; }
}
echo "== checks"
check "apt-cache policy"          'apt-cache policy tree bash python3'
check "apt-get install -s"        'apt-get install -s tree vim git'
check "apt-get upgrade -s"        'apt-get upgrade -s'
check "apt-cache search"          'apt-cache search --names-only "^lib.*json" | sort | head -n 50'
check "apt-cache depends"         'apt-cache depends --recurse --no-recommends --no-suggests python3 | sort | head -n 300'
check "install, remove tree"      'apt-get install -y tree >/dev/null 2>&1; dpkg -s tree | grep Status; apt-get remove -y tree >/dev/null 2>&1; dpkg -s tree 2>&1 | grep -c installed'
check "dpkg -l"                   'dpkg -l | sort'
check "python3 json + re"         'python3 -c "import json, re; d=[{\"k\": i, \"v\": str(i)*5} for i in range(40000)]; s=json.dumps(d); print(len(s), len(re.findall(r\"[0-9]{5}\", s)), len(json.loads(s)))"'
check "ls -lR"                    'ls -lR /usr/share'
check "grep -r"                   'grep -rnE "[a-z]+_[0-9]+" /usr/share/doc /etc | sort'
check "find"                      'find /usr -name "*.so*" -size +1k | sort'
check "sort"                      'sort -k2 -n /var/lib/dpkg/status; sort -u /var/lib/dpkg/status'
check "sed"                       'sed -E "s/([a-z]+)-([0-9.]+)/\2 \1/g" /var/lib/dpkg/status'
[ $bad = 0 ] || { echo "outputs differ: no tables"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT" && cp build/aot/*.c "$OUT/" && rm -f "$OUT/aot_table.c" && ls -l "$OUT"
