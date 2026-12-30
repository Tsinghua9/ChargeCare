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
executable="$app/Contents/MacOS/ChargeCare"
cp "$bin/ChargeCare" "$executable"
# Strip the staged copy only. SwiftPM linker debug records can include absolute
# paths to the developer's home. Sign after stripping, never mutate a signed download.
if codesign -d "$executable" >/dev/null 2>&1; then
    codesign --remove-signature "$executable"
fi
xcrun strip -S -x "$executable"
if LC_ALL=C grep -aF -e '/Users/' -e "$HOME/" "$executable" >/dev/null; then
    echo "Unexpected local path in staged executable." >&2
    exit 1
fi
iconutil -c icns .build/ChargeCare.iconset -o "$app/Contents/Resources/ChargeCare.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
archive="$out/ChargeCare-universal.zip"
ditto -c -k --keepParent --norsrc "$app" "$archive"
(cd "$out" && shasum -a 256 ChargeCare-universal.zip > ChargeCare-universal.zip.sha256)
echo "$PWD/$app"
