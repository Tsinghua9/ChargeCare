#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product ChargeCare -c release
bin="$(swift build -c release --show-bin-path)"
clang -O2 -Wall Scripts/idle.c -o .build/idle
"$bin/ChargeCare" --monitor &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
echo "Read-only monitor, PID $pid. Leave the panel closed."
sleep 10
.build/idle "$pid" "${1:-120}"
