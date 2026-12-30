#!/bin/bash
# Package only the reviewed source tree, never .git, personal preferences or test logs.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
mkdir -p .build "dist/$version"
stage="$(mktemp -d .build/source.XXXXXX)"
mkdir "$stage/ChargeCare"
cp -R .gitignore .swift-format LICENSE README.md Package.swift Docs Resources Scripts Sources Tests "$stage/ChargeCare/"
archive="dist/$version/ChargeCare-source.zip"
ditto -c -k --keepParent --norsrc "$stage/ChargeCare" "$archive"
unzip -tq "$archive"
(cd "dist/$version" && shasum -a 256 ChargeCare-source.zip > ChargeCare-source.zip.sha256)
echo "$PWD/$archive"
