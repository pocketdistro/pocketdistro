#!/bin/sh
# Usage: sh tests/macos/measure.sh SOURCE_TREE DISPOSABLE_ROOT [COMMAND_COUNT|terminal|idle|snapshot]
# Produces CSV. ports = trial, nanoseconds, number of listeners.
# tty/shell = trial, heap bytes in use, physical footprint, virtual size.
# terminal starts a login shell (including the engine's rootfs setup) and
# reports test, trial, milliseconds to callback, bytes, callback count.
# PD_CAT_ROUNDS overrides the default 7 checked transfers of 1 MiB each.
# idle: trial, elapsed ms, process CPU ms, task interrupt wakeups.
# snapshot prints snapshot-ok, then save ns, restore ns and image bytes.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$2" && pwd -P)
[ "$root" != / ] && [ -d "$root/root" ] || { echo "Use a disposable Linux rootfs" >&2; exit 2; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$1"
legacy=
if ! grep -q 'lx_session_release(' lxios/LxTerm/engine.h; then legacy=-DLEGACY; fi
core=$(sed -n 's/^CORE *:= //p' Makefile)
source=measure.c
case "${3:-}" in terminal|idle) source=terminal.c ;; esac
cc -O2 -g -std=gnu11 -I. $legacy "$here/$source" $core \
    lxios/LxTerm/engine.c lxios/LxTerm/untar.c -lm -lpthread -lz -lresolv -o "$tmp/test"
if [ "${3:-}" = idle ]; then "$tmp/test" "$root" idle; exit; fi
if [ "$source" = terminal.c ]; then "$tmp/test" "$root"; exit; fi
if [ "${3:-}" = snapshot ]; then "$tmp/test" "$root" snapshot "$tmp/image"; exit; fi
"$tmp/test"
"$tmp/test" "$root" "${3:-272}"
