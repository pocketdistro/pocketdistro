#!/bin/sh
# The Programs catalog (tools/catalog.py): every recipe resolved, downloaded, checked and
# run under lxrun in the bundled Debian root and in Alpine; prints the report and the JSON.
# The libraries some programs need from the distribution (their "deps") are installed first.
# usage: sudo sh tools/explore-catalog.sh ROOT
R=$1
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
make -s build/lxrun 2>/dev/null || exit 1
A="$RUNNER_TEMP/alpine"; mkdir -p "$A"
sh tests/linux/fetch-image.sh "$A" latest alpine > /dev/null || exit 1
cp /etc/resolv.conf "$R/etc/resolv.conf"; cp /etc/resolv.conf "$A/etc/resolv.conf"
LXRUN_QUIET=1 timeout 1500 build/lxrun "$R" /bin/sh -c "apt-get update -qq && apt-get install -y -qq libatomic1" > /dev/null 2>&1; echo "== deps debian rc $?"
LXRUN_QUIET=1 timeout 600 build/lxrun "$A" /sbin/apk add -q libstdc++ libgcc > /dev/null 2>&1; echo "== deps alpine rc $?"
python3 tools/catalog.py "$R" "$A" programs.json
echo "== programs.json"
cat programs.json
