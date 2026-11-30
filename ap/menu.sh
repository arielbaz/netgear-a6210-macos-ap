#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds and installs the menu bar app.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="build/ap/A6210 AP.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -O ap/menu.swift -o "$APP/Contents/MacOS/A6210AP"
ICONS=build/ap/AppIcon.iconset
mkdir -p "$ICONS" "$APP/Contents/Resources"
"$APP/Contents/MacOS/A6210AP" --icon "$ICONS"
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>A6210AP</string>
<key>CFBundleIdentifier</key><string>io.github.a6210ap</string>
<key>CFBundleName</key><string>A6210 AP</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>APRoot</key><string>$PWD</string>
</dict></plist>
PL
codesign -s - -f "$APP"
pkill -x A6210AP || true
ditto "$APP" "/Applications/A6210 AP.app"
open "/Applications/A6210 AP.app"
