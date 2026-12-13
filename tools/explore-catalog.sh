#!/bin/sh
# The Programs catalog (tools/catalog.py): every recipe resolved, downloaded, checked and
# run under lxrun in the bundled Debian root and in Alpine; prints the report and the JSON.
# usage: sudo sh tools/explore-catalog.sh ROOT
R=$1
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
make -s build/lxrun 2>/dev/null || exit 1
A="$RUNNER_TEMP/alpine"; mkdir -p "$A"
sh tests/linux/fetch-image.sh "$A" latest alpine > /dev/null || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"; cp /etc/resolv.conf "$A/etc/resolv.conf"
python3 tools/catalog.py "$R" "$A" programs.json
echo "== programs.json"
cat programs.json
