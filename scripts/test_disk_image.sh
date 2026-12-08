#!/bin/bash
# Destructive-write tests use a newly created FAT32 disk image only.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
mount="$work/volume"
image="$work/Tonica-FAT32.dmg"
mkdir "$mount"
attached=false
cleanup() {
    if $attached; then
        if ! hdiutil detach "$mount" >/dev/null; then
            echo "Could not detach the test image mounted at $mount" >&2
            return
        fi
    fi
    rm -rf "$work"
}
trap cleanup EXIT
hdiutil create -size 96m -fs 'MS-DOS FAT32' -volname TONICA_TEST -layout NONE "$image" >/dev/null
hdiutil attach "$image" -nobrowse -mountpoint "$mount" >/dev/null
attached=true
: > "$mount/.tonica-test-volume"
export TONICA_FAT_FIXTURE_ROOT="$mount"
export TONICA_IPOD_BIN_DIR="$PWD/.build/ipod-$(uname -m)/bin"
export TONICA_FFMPEG_BIN_DIR="$PWD/.build/ffmpeg-$(uname -m)/bin"
swift test --filter IPodKitTests "$@"
