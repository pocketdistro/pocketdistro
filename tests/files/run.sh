#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
swiftc -O lxios/LxTermFiles/*.swift tests/files/*.swift -o "$T/test"
"$T/test"
