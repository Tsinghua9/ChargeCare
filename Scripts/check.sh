#!/bin/bash
# No charging writes, no app installation. The demo renderer links only sample data.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
./Scripts/build.sh
version="$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
archive="dist/$version/ChargeCare-universal.zip"
(cd "dist/$version" && shasum -a 256 -c ChargeCare-universal.zip.sha256)
work="$(mktemp -d .build/verify.XXXXXX)"
ditto -x -k "$archive" "$work"
app="$work/ChargeCare.app"
codesign --verify --strict --verbose=2 "$app"
for arch in arm64 x86_64; do lipo "$app/Contents/MacOS/ChargeCare" -verify_arch "$arch"; done
# Verify that only the isolated monitor reaches its first refresh. The check
# never opens the controller journal, and stops only the child it started.
(
    : > "$work/monitor.log"
    "$app/Contents/MacOS/ChargeCare" --monitor > "$work/monitor.log" &
    monitor=$!
    trap 'kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true' EXIT
    for ((i=0; i<60; ++i)); do
        kill -0 "$monitor"
        if grep -q '隔离只读已启动' "$work/monitor.log"; then
            cat "$work/monitor.log"
            exit 0
        fi
        sleep 0.2
    done
    echo "Read-only monitor did not report readiness" >&2
    exit 1
)
swift run -c release Showcase
