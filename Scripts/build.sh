#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
out="dist/$version"
app="$out/ChargeCare.app"
# A running --monitor or --demo has extra arguments and would escape an argv-only check.
if [[ -f "$app/Contents/MacOS/ChargeCare" ]] && /usr/sbin/lsof -t "$app/Contents/MacOS/ChargeCare" >/dev/null; then
    echo "Please quit this build before replacing it." >&2
    exit 1
fi
swift run -c release Showcase --icon
swift build -c release --product ChargeCare --arch arm64 --arch x86_64
bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
for arch in arm64 x86_64; do lipo "$bin/ChargeCare" -verify_arch "$arch"; done
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/LICENSE"
cp "$bin/ChargeCare" "$app/Contents/MacOS/ChargeCare"
iconutil -c icns .build/ChargeCare.iconset -o "$app/Contents/Resources/ChargeCare.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
archive="$out/ChargeCare-universal.zip"
ditto -c -k --keepParent --norsrc "$app" "$archive"
shasum -a 256 "$archive" > "$archive.sha256"
echo "$PWD/$app"
