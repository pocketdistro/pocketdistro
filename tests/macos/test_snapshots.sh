#!/bin/sh
# The same C bridge as the app, with an isolated aarch64 root (e.g. Alpine).
set -eu
cd "$(dirname "$0")/../.."
root=$1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
core=$(sed -n 's/^CORE *:= //p' Makefile)
cc -std=gnu11 -g -O1 -fsanitize=address -fno-omit-frame-pointer -I. \
    tests/macos/snapshots.c $core lxios/LxTerm/engine.c lxios/LxTerm/untar.c \
    -lz -lresolv -lpthread -lm -o "$tmp/test"
"$tmp/test" "$root" "$tmp/shell.snap"
