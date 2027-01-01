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
# the name of a socket that an ended program left (LibreOffice in /tmp: it never opened again)
if [ -n "$lxrun" ]; then
    cat > "$T/s.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
int main(int c, char **v) {
    struct sockaddr_un a = { AF_UNIX, "/tmp/left" };
    struct stat st;
    if (c > 1) return bind(socket(AF_UNIX, SOCK_STREAM, 0), (struct sockaddr *)&a, sizeof a) != 0;
    puts(!lstat("/tmp/left", &st) && S_ISSOCK(st.st_mode) ? "socket" : "no socket");
    return (void)v, 0;
}
C
    cc -static -O1 -o "$R/usr/bin/left" "$T/s.c"
    "$lxrun" "$R" /usr/bin/left bind; [ "$("$lxrun" "$R" /usr/bin/left)" = socket ] || { echo "FAIL: no socket was left"; exit 1; }
fi
printf '#!/bin/sh\ndirname /a/b\n' > "$R/usr/local/bin/tool"
printf '#!/bin/sh\n' > "$R/mnt/linked/theirs"
echo text > "$R/root/notes.txt"; : > "$R/root/empty"
echo key > "$R/root/.ssh/id_ed25519"; echo pub > "$R/root/.ssh/id_ed25519.pub"; echo key > "$R/etc/ssh/ssh_host_rsa_key"
find "$R" -type f ! -name left -exec chmod 644 {} +; find "$R" -type f -name left -exec chmod a-x {} +; chmod 755 "$R/root/.ssh"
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
if [ -n "$lxrun" ]; then [ "$("$lxrun" "$R" /usr/bin/left)" = socket ] || { echo "FAIL: the socket's name became a plain file"; exit 1; }; fi
# ... with a mode that says nothing (0644): a program can take the name again; not a file with text, not a new one
if [ -n "$lxrun" ]; then
    f="$R/tmp/left"
    for m in 644 600 666; do
        rm -f "$f"; : > "$f"; chmod $m "$f"; touch -d '1 hour ago' "$f"
        "$lxrun" "$R" /usr/bin/left bind || { echo "FAIL: the left name ($m) cannot be taken again"; exit 1; }
        [ "$("$lxrun" "$R" /usr/bin/left)" = socket ] || { echo "FAIL: no socket after $m"; exit 1; }
    done
    if "$lxrun" "$R" /usr/bin/left bind; then echo "FAIL: a socket's name was taken twice"; exit 1; fi
    rm -f "$f"; echo text > "$f"; touch -d '1 hour ago' "$f"
    if "$lxrun" "$R" /usr/bin/left bind; then echo "FAIL: a file with text was replaced"; exit 1; fi
    [ "$(cat "$f")" = text ] || { echo "FAIL: the text is gone"; exit 1; }
fi
[ "$("$T/m" restore "$R")" = 0 ] || { echo "FAIL: a second run changes files"; exit 1; }
echo "modes: all checks passed"
