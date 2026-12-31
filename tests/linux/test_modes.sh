#!/bin/sh
# A distribution whose files lost their execute bits on the way to another iPhone (modes.c): Debian's
# sh finds no program, then finds them again after the repair.
# usage: sh tests/linux/test_modes.sh [LXRUN]   (arm64 Debian or Ubuntu; without LXRUN only the files are checked)
set -eu; export LXRUN_QUIET=1
cd "$(dirname "$0")/../.."; lxrun=${1:-}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/m.c" <<'C'
#include <stdio.h>
#include <string.h>
#include "modes.h"
int main(int c, char **v) {
    if (c != 3) return 2;
    if (!strcmp(v[1], "lost")) return !aoi_modes_lost(v[2]);
    printf("%lu\n", aoi_modes_restore(v[2]));
    return 0;
}
C
cc -O2 -Wall -Wextra -Werror -Ilxios/LxTerm -o "$T/m" "$T/m.c" lxios/LxTerm/modes.c
R="$T/root"; mkdir -p "$R/usr/bin" "$R/usr/local/bin" "$R/etc/ssh" "$R/root/.ssh" "$R/mnt/linked" "$R/tmp"
if [ -n "$lxrun" ]; then
    for f in /usr/bin/dash /usr/bin/dirname /usr/lib/ld-linux-aarch64.so.1 /usr/lib/aarch64-linux-gnu/libc.so.6; do
        mkdir -p "$R$(dirname "$f")"; cp -L "$f" "$R$f"
    done
    cp -L /usr/lib/ld-linux-aarch64.so.1 "$R/usr/lib/aarch64-linux-gnu/"
    ln -s usr/bin "$R/bin"; ln -s usr/lib "$R/lib"
else
    printf '\177ELF program' > "$R/usr/bin/dash"; printf '\177ELF program' > "$R/usr/bin/dirname"
fi
printf '#!/bin/sh\ndirname /a/b\n' > "$R/usr/local/bin/tool"
printf '#!/bin/sh\n' > "$R/mnt/linked/theirs"
echo text > "$R/root/notes.txt"; : > "$R/root/empty"
echo key > "$R/root/.ssh/id_ed25519"; echo pub > "$R/root/.ssh/id_ed25519.pub"; echo key > "$R/etc/ssh/ssh_host_rsa_key"
find "$R" -type f -exec chmod 644 {} +; chmod 755 "$R/root/.ssh"
is() { m=$(ls -ld "$R/$1" | cut -c1-10); [ "$m" = "$2" ] || { echo "FAIL $1: $m, not $2"; exit 1; }; }
runs() { "$lxrun" "$R" /bin/dash -c 'PATH=/usr/bin:/usr/local/bin; dirname /a/b' 2>&1; }

"$T/m" lost "$R" || { echo "FAIL: not seen as lost"; exit 1; }
if [ -n "$lxrun" ]; then
    out=$(runs || true); echo "before: $out"
    case $out in *"Permission denied"*) ;; *) echo "FAIL: the problem is not here"; exit 1 ;; esac
fi
echo "changed: $("$T/m" restore "$R")"
if "$T/m" lost "$R"; then echo "FAIL: still lost"; exit 1; fi
is usr/bin/dash -rwxr-xr-x; is usr/bin/dirname -rwxr-xr-x; is usr/local/bin/tool -rwxr-xr-x
is root/notes.txt -rw-r--r--; is root/empty -rw-r--r--; is mnt/linked/theirs -rw-r--r--
is root/.ssh drwx------; is root/.ssh/id_ed25519 -rw-------; is root/.ssh/id_ed25519.pub -rw-r--r--; is etc/ssh/ssh_host_rsa_key -rw-------
if [ -n "$lxrun" ]; then out=$(runs); echo "after: $out"; [ "$out" = /a ] || { echo "FAIL"; exit 1; }; fi
[ "$("$T/m" restore "$R")" = 0 ] || { echo "FAIL: a second run changes files"; exit 1; }
echo "modes: all checks passed"
