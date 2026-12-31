#!/bin/sh
# An idle snapshot must rebuild the sparse index before the next fork.
set -eu
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export LXRUN_QUIET=1
script='v=restored; echo 2>/dev/null >/dev/aoi_snapshot
i=0; while [ "$i" -lt 100 ]; do i=$((i+1)); done
/bin/echo "$v-$i" | /bin/cat'
first=$(AOI_SNAPSHOT_SAVE="$t/snap" "$1" "$2" /bin/sh -c "$script")
[ "$first" = restored-100 ] && [ -s "$t/snap" ] || exit 1
again=$(AOI_SNAPSHOT_LOAD="$t/snap" "$1" "$2")
[ "$again" = "$first" ] || { echo "FAIL restored snapshot: [$again]"; exit 1; }
echo "PASS fork and pipe after snapshot restore"

# Opening the marker must yield before the next pipeline can start, even
# when there is no arithmetic loop between the two. The shell temporarily
# redirects stderr for the marker and saves its own copies of stdout/stderr.
immediate='x=ok; echo 2>/dev/null >/dev/aoi_snapshot; /bin/echo "$x-42" | /bin/cat; echo diagnostic >&2'
first=$(AOI_SNAPSHOT_SAVE="$t/now" "$1" "$2" /bin/sh -c "$immediate" 2>"$t/before")
[ "$first" = ok-42 ] && [ -s "$t/now" ] && [ "$(cat "$t/before")" = diagnostic ] || exit 1
again=$(AOI_SNAPSHOT_LOAD="$t/now" "$1" "$2" 2>"$t/after")
[ "$again" = "$first" ] && cmp "$t/before" "$t/after" || { echo "FAIL immediate restore: [$again]"; exit 1; }
echo "PASS immediate pipeline and stderr redirection after snapshot restore"
