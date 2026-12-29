#!/bin/sh
# The same C bridge as the app, with a local loopback socket.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
core=$(sed -n 's/^CORE *:= //p' Makefile)
cc -std=gnu11 -g -O1 -fsanitize=address -fno-omit-frame-pointer -I. \
    tests/macos/listeners.c $core lxios/LxTerm/engine.c lxios/LxTerm/untar.c \
    -lz -lresolv -lpthread -lm -o "$tmp/test"
"$tmp/test"
