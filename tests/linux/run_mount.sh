#!/bin/sh
# Linked folders (aoi_proc_mount) in the core: run_mount.sh LXRUN ALPINE-ROOT
L="$1"; R="$2"; W="$(mktemp -d)"; fail=0
mkdir "$W/notes" "$W/ro"; echo real > "$W/notes/a.md"; echo keep > "$W/ro/k.md"
run() { LXRUN_QUIET=1 LXRUN_MOUNT="/mnt/My Notes=$W/notes,/mnt/ro=$W/ro:ro" timeout 60 "$L" "$R" /bin/sh -c "$1" 2>&1; }
want() { if [ "$2" = "$3" ]; then echo "OK   mount: $1"; else echo "FAIL mount: $1: got [$2], wanted [$3]"; fail=1; fi; }
want "listed"            "$(run 'ls /mnt | tr "\n" ,')" "My Notes,ro,"
want "read"              "$(run 'cat "/mnt/My Notes/a.md"')" "real"
run 'echo x > "/mnt/My Notes/b"; mkdir -p "/mnt/My Notes/d/e"; mv "/mnt/My Notes/b" /root/b; mv /root/b "/mnt/My Notes/d/e/c"' > /dev/null
want "written, moved in and out" "$(cat "$W/notes/d/e/c" 2>&1)$(ls "$W/notes" | tr '\n' ,)" "xa.md,d,"
run 'cd "/mnt/My Notes" && rm -rf d && ln -s a.md l && mv a.md z' > /dev/null
want "in its own folder" "$(ls "$W/notes" | tr '\n' ,)" "l,z,"
want "the mount point stays" "$(run 'mv "/mnt/My Notes" /mnt/q 2>/dev/null; rmdir /mnt/ro 2>/dev/null; ls /mnt | tr "\n" ,')" "My Notes,ro,"
run 'echo n > /mnt/ro/new; echo n >> /mnt/ro/k.md; : > /mnt/ro/k.md; mkdir /mnt/ro/d; mv /mnt/ro/k.md /mnt/ro/j; mv /mnt/ro/k.md /root/j; ln -s x /mnt/ro/l; touch -t 200001010000 /mnt/ro/k.md; chmod 000 /mnt/ro/k.md; rm -rf /mnt/ro' > "$W/log"
want "read only"         "$(ls "$W/ro" | tr '\n' ,)$(cat "$W/ro/k.md")" "k.md,keep"
want "says why"          "$(run 'echo n > /mnt/ro/new' | grep -c "Read-only file system")" "1"
want "read only is read" "$(run 'cat /mnt/ro/k.md; mkdir -p /mnt/ro && echo ok')" "keep
ok"
if gcc -static -O1 -pthread -o "$R/root/engine" "$(dirname "$0")/engine.c" 2> "$W/cc"; then
    LXRUN_DISPLAY=41; export LXRUN_DISPLAY
    run /root/engine > "$W/engine"; rc=$?
    grep -E "^(OK|FAIL|     )" "$W/engine"; [ $rc = 0 ] || { echo "FAIL engine: ended with $rc"; tail -n 5 "$W/engine"; fail=1; }
    # (an iPhone keeps ordinary mode bits only: setuid, setgid and sticky marks are lost there)
    want "a socket's mark is one an iPhone keeps" "$(find "$R/root/name" -perm /7000 | wc -l) $(stat -c %s "$R/root/name")" "0 0"
    rm -f "$W/engine" "$R/root/name"
else echo "FAIL engine: not built"; cat "$W/cc"; fail=1; fi
rm -f "$W/cc"
run 'rm -rf "/mnt/My Notes"' > /dev/null
want "rm -rf empties it, the folder stays" "$(ls -A "$W" | tr '\n' ,)$(ls -A "$W/notes")" "log,notes,ro,"
[ $fail = 0 ] || sed 's/^/     > /' "$W/log"
exit $fail
