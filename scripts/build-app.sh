#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Packages the menu bar app as build/MT76.app, with the Sparkle update framework
# (without the driver extension; for that, see dext/project.yml). Signed ad hoc
# for use on this Mac; scripts/package.sh signs releases.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/MT76.app"

SPARKLE="$("$ROOT/scripts/fetch-sparkle.sh")"
cd "$ROOT/app"
swift build -c release --product MT76Bar \
	-Xswiftc -F"$SPARKLE" -Xlinker -F"$SPARKLE" \
	-Xlinker -rpath -Xlinker @executable_path/../Frameworks
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
# ditto keeps the framework's versioned symlinks.
ditto "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp .build/release/MT76Bar "$APP/Contents/MacOS/MT76"
cp "$ROOT/scripts/MT76-Info.plist" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp "$ROOT/packaging/icon/MT76.icns" "$APP/Contents/Resources/MT76.icns"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
cp "$ROOT/LICENSES/Sparkle.LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
plutil -replace CFBundleIconFile -string MT76 "$APP/Contents/Info.plist"
VERSION="$(tr -d ' \n' < "$ROOT/VERSION")"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
# Sparkle compares CFBundleVersion to decide what is newer.
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
codesign --force --sign - --deep "$APP"
echo "built $APP"
