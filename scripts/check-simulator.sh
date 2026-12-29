#!/bin/bash
# Run on a disposable, booted simulator with the test app installed.
# Usage: bash scripts/check-simulator.sh UDID OUTPUT_DIR [demo distros accel accel2]
set -euo pipefail
udid=$1
output=$2
shift 2
app=com.heyobi.lxterm
data=$(xcrun simctl get_app_container "$udid" "$app" data)
docs="$data/Documents"
distros="$data/Library/Application Support/distros"
mkdir -p "$output"
if [ "$#" = 0 ]; then set -- demo distros accel accel2; fi

# Fedora and AlmaLinux ship both terminfo/A and terminfo/a. Simulator enforces
# exact case on lookups, but a default Mac volume cannot create both. Give only
# this fresh simulator's downloaded systems a case-sensitive scratch volume.
scratch=
mounted=0
prepare_distros() {
    mkdir -p "$data/Library/Application Support"
    if [ -e "$distros" ] || [ -L "$distros" ]; then
        echo "Use a fresh simulator for the distribution install and repair tests" >&2
        exit 1
    fi
    scratch=$(mktemp -d)
    mkdir "$scratch/mount"
    hdiutil create -size 8g -type SPARSE -fs "Case-sensitive APFS" -volname PocketDistroTests "$scratch/roots.sparseimage"
    hdiutil attach -nobrowse -noautoopen -mountpoint "$scratch/mount" "$scratch/roots.sparseimage"
    mounted=1
    mkdir "$scratch/mount/roots"
    ln -s "$scratch/mount/roots" "$distros"
}

finish() {
    local log
    for log in "$docs/ci-status.log" "$docs/$mode.log"; do
        if [ -f "$log" ]; then cp "$log" "$output/$mode-$(basename "$log")"; fi
    done
    case "$mode" in
        demo) cp "$docs"/lxterm.trace* "$output/" 2>/dev/null || true ;;
        distros) cp "$docs"/distro-*.log "$output/" 2>/dev/null || true ;;
        accel*) for log in "$docs"/{engine,accel*}.log; do
            if [ -f "$log" ]; then cp "$log" "$output/$mode-$(basename "$log")"; fi
        done ;;
    esac
    if [ -n "$scratch" ]; then
        xcrun simctl terminate "$udid" "$app" >/dev/null 2>&1 || true
        if [ "$(readlink "$distros" || true)" = "$scratch/mount/roots" ]; then unlink "$distros"; fi
        if [ "$mounted" = 1 ]; then
            hdiutil detach "$scratch/mount"
            mounted=0
        fi
        if [ -f "$scratch/roots.sparseimage" ]; then unlink "$scratch/roots.sparseimage"; fi
        if [ -d "$scratch/mount" ]; then rmdir "$scratch/mount"; fi
        rmdir "$scratch"
        scratch=
    fi
}

for mode in "$@"; do
    args=("-$mode")
    case "$mode" in
        demo) seconds=300; args+=(-trace) ;;
        distros) seconds=2100 ;;
        accel) seconds=600 ;;
        accel2) seconds=180 ;;
        *) echo "Unknown simulator test $mode" >&2; exit 2 ;;
    esac
    echo "== $mode"
    xcrun simctl terminate "$udid" "$app" >/dev/null 2>&1 || true
    : > "$docs/ci-status.log"
    trap finish EXIT
    if [ "$mode" = distros ]; then prepare_distros; fi
    launch=$(xcrun simctl launch "$udid" "$app" "${args[@]}")
    if [ "$mode" = demo ]; then xcrun simctl io "$udid" screenshot "$output/unpacking.png"; fi
    python3 "$(dirname "$0")/wait-for-simulator.py" "$docs/ci-status.log" "-$mode" "$seconds" "${launch##* }"
    xcrun simctl io "$udid" screenshot "$output/$mode.png"
    trap - EXIT
    finish
done
