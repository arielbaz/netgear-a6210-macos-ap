#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Packages the menu bar app as build/MT76.app (without the driver extension;
# for that, see dext/project.yml). Signed ad hoc for use on this Mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/MT76.app"

cd "$ROOT/app"
swift build -c release
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/MT76Bar "$APP/Contents/MacOS/MT76"
cp "$ROOT/scripts/MT76-Info.plist" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp "$ROOT/packaging/icon/MT76.icns" "$APP/Contents/Resources/MT76.icns"
plutil -replace CFBundleIconFile -string MT76 "$APP/Contents/Info.plist"
VERSION="$(tr -d ' \n' < "$ROOT/VERSION")"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "built $APP"
