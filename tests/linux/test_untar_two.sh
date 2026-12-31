#!/bin/sh
# Two archives unpacked at the same time come out as they went in (they shared one buffer: files of
# one got the other's bytes, and apt refused a package list of an app installed next to another one).
# usage: sh tests/linux/test_untar_two.sh
set -e
cd "$(dirname "$0")/../.."; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/two.c" <<'C'
#include <pthread.h>
#include <stdio.h>
#include "untar.h"
static void *go(void *p) {
    char **a = p;
    unsigned long n;
    const char *e = aoi_untar_gz(a[0], a[1], &n);
    if (e) fprintf(stderr, "%s: %s\n", a[0], e);
    return e ? p : NULL;
}
int main(int c, char **v) {
    pthread_t t[2];
    void *error;
    if (c != 5) return 1;
    for (int i = 0; i < 2; i++) if (pthread_create(&t[i], NULL, go, v + 1 + 2 * i)) return 1;
    for (int i = 0; i < 2; i++) if (pthread_join(t[i], &error) || error) return 1;
    return 0;
}
C
cc -O2 -Ilxios/LxTerm -o "$T/two" "$T/two.c" lxios/LxTerm/untar.c -lz -lpthread
for a in a b; do mkdir -p "$T/$a/src"; i=0; while [ $i -lt 1500 ]; do yes "/usr/lib/$a/file$i" | head -n $((40 + i % 90)) > "$T/$a/src/$i.list"; i=$((i + 1)); done; tar czf "$T/$a.tgz" -C "$T/$a/src" .; done
for r in 1 2 3 4 5; do
    rm -rf "$T/oa" "$T/ob"; "$T/two" "$T/a.tgz" "$T/oa" "$T/b.tgz" "$T/ob"
    for a in a b; do diff -rq "$T/$a/src" "$T/o$a"; done
done
echo "PASS two at once (15000 files)"
