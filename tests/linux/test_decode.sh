#!/bin/sh
# Host regression. No guest compiler or root filesystem is needed.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
core=$(sed -n 's/^CORE *:= //p' Makefile)
"${CC:-cc}" -O2 -std=c11 -Icore tests/linux/test_decode.c $core -lm -lpthread -o "$tmp/test"
"$tmp/test"
