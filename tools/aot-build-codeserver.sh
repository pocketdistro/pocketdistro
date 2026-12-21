#!/bin/sh
# code-server's Node (Programs: VS Code, for the desktop) translated ahead of time, for the app,
# as tools/aot-build-programs.sh does for Claude Code: the pinned build, trained on opening VS
# Code in Chromium (tools/aot-train-codeserver.py), 97% of the samples (about 7 MB zipped;
# measured 2026-12-19: server 16 -> 10 s, first open ~90 -> ~75 s). Checked before OUT is written.
# usage: sudo sh tools/aot-build-codeserver.sh ROOT OUT   (ROOT: rootfs-debian.tar.gz unpacked)
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
R=$(cd "$1" && pwd); OUT=$2
cd "$DIR" || exit 1
CORE=$(sed -n 's/^CORE *:= //p' Makefile)
COVER=0.97
mkdir -p build
make -s build/lxrun || exit 1
cc -O2 -Wall -o build/aotgen tools/aotgen.c || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"
set -- $(python3 -c "import json; p=next(p for p in json.load(open('lxios/LxTerm/programs.json'))['programs'] if p['id']=='code-server'); v=p['variants'].get('glibc', p['variants'].get('any')); print(v['url'], v['sha256'], v.get('treeTop',''))")
url=$1; sha=$2; top=${3:-}
echo "== code-server: $url"
curl -fsSL -o /tmp/cs.tgz "$url" || exit 1
echo "$sha  /tmp/cs.tgz" | sha256sum -c - > /dev/null || { echo "sha256 differs"; exit 1; }
rm -rf /tmp/csx "$R/opt/pocketdistro/code-server"; mkdir -p /tmp/csx "$R/opt/pocketdistro"
tar -xzf /tmp/cs.tgz -C /tmp/csx || exit 1
mv "/tmp/csx/${top:-$(ls /tmp/csx | head -1)}" "$R/opt/pocketdistro/code-server" || exit 1
NODE=$R/opt/pocketdistro/code-server/lib/node
pip3 install --break-system-packages -q playwright > /dev/null 2>&1 && python3 -m playwright install --with-deps chromium > /dev/null 2>&1 || { echo "no chromium"; exit 1; }
rm -rf build/csaot; mkdir -p build/csaot/prof build/csaot/ranges build/csaot/c build/csaot/o
for k in 1 2; do python3 tools/aot-train-codeserver.py "$R" build/lxrun build/csaot/prof/$k.prof; done
# and with the Claude Code and Codex panels (measured 2026-12-20: the Claude panel 59 -> 37-50 s, the workbench ~15 s sooner)
for k in 3 4; do TRAIN_EXT=1 python3 tools/aot-train-codeserver.py "$R" build/lxrun build/csaot/prof/$k.prof; done
python3 tests/linux/prof_funcs.py "$R" $COVER build/csaot/ranges build/csaot/prof/*.prof > /dev/null 2>&1
f=build/csaot/ranges/node.ranges
[ -s "$f" ] || { echo "no samples"; ls build/csaot/ranges; exit 1; }
for s in 0 1 2 3 4 5; do
    n=prog_codeserver_s$s
    AOTGEN_SEGMENT=$s build/aotgen "$NODE" $n build/csaot/c/aot_$n.c "$f" > /tmp/aotgen.log 2>&1 || continue
    echo "   $(tail -1 /tmp/aotgen.log)"
    cc -Os -g0 -w -std=gnu11 -Icore -DAOI_AOT -c build/csaot/c/aot_$n.c -o build/csaot/o/aot_$n.o || rm -f build/csaot/c/aot_$n.c
done
ls build/csaot/c/aot_*.c > /dev/null 2>&1 || { echo "no tables"; exit 1; }
names=$(for f in build/csaot/c/aot_*.c; do basename "$f" .c; done)
{ echo '#ifdef AOI_AOT'; echo '#include "aot.h"'
  for n in $names; do echo "extern const struct aoi_aot_lib $n;"; done
  printf 'const struct aoi_aot_lib *const aoi_aot_libs[] = {'; for n in $names; do printf ' &%s,' $n; done; echo ' 0 };'
  echo '#endif'; } > build/csaot/table.c
cc -O2 -g -std=c11 -Icore -DAOI_AOT -o build/lxrun-csaot tools/lxrun.c $CORE build/csaot/o/*.o build/csaot/table.c -lm -lpthread || exit 1
z=0; for o in build/csaot/o/*.o; do z=$((z + $(gzip -9 -c "$o" | wc -c))); done
echo "== tables: $(echo $names | wc -w), about $((z / 1024)) KiB zipped"
bad=0
for js in "console.log(process.version)" "let s=0;for(let i=0;i<3e6;i++)s+=i%7;console.log(s)" "console.log(JSON.stringify(require('path').parse('/a/b.c')))"; do
    for b in lxrun lxrun-csaot; do
        LXRUN_QUIET=1 timeout 600 build/$b "$R" /opt/pocketdistro/code-server/lib/node -e "$js" < /dev/null > /tmp/o.$b 2>&1
    done
    cmp -s /tmp/o.lxrun /tmp/o.lxrun-csaot && echo "   same: $js" || { echo "   DIFFERENT: $js"; bad=1; }
done
[ $bad = 0 ] || { echo "outputs differ: no tables"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT" && cp build/csaot/c/aot_*.c "$OUT/" && ls -l "$OUT"
