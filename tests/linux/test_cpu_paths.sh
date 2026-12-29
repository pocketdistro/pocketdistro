#!/bin/sh
# On Linux/arm64 compile the fixture locally. Other hosts can supply the ELF.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cc=${CC:-cc}
image=${1:-"$tmp/blocks"}
if [ "$#" -eq 0 ]; then
    "${AARCH64_CC:-$cc}" -static -nostdlib -Wl,--build-id -o "$image" tests/linux/cpu_blocks.S
fi
"$cc" -O2 -std=c11 tools/aotgen.c -o "$tmp/gen"
"$tmp/gen" "$image" blocks "$tmp/blocks.c"
core=$(sed -n 's/^CORE *:= //p' Makefile)
"$cc" -O2 -std=c11 -DAOI_AOT -Icore tests/linux/test_cpu_paths.c "$tmp/blocks.c" $core -lm -lpthread -o "$tmp/test"
"$tmp/test"
