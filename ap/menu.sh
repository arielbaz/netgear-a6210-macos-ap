#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds and installs the menu bar app.
set -euo pipefail
cd "$(dirname "$0")/.."
AP_ROOT="${AP_ROOT:-$PWD}"
APP="build/ap/USB Wi-Fi Network Manager.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library ap/menu.swift ap/dashboard.swift ap/connections.swift ap/macap.swift \
	app/Sources/MT76Kit/Client.swift app/Sources/MT76Kit/ControlSocket.swift -o "$APP/Contents/MacOS/WiFiRepeater"
ICONS=build/ap/AppIcon.iconset
mkdir -p "$ICONS" "$APP/Contents/Resources"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>WiFiRepeater</string>
<key>CFBundleIdentifier</key><string>io.github.a6210ap</string>
<key>CFBundleName</key><string>USB Wi-Fi Network Manager</string>
<key>CFBundleDisplayName</key><string>USB Wi-Fi Network Manager</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>APRoot</key><string>$AP_ROOT</string>
</dict></plist>
PL
"$APP/Contents/MacOS/WiFiRepeater" --icon "$ICONS"
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/AppIcon.icns"
codesign -s - -f "$APP"
pkill -x WiFiRepeater || true
pkill -x A6210AP || true
rm -rf "/Applications/A6210 AP.app" "/Applications/Wi-Fi Repeater.app"
ditto "$APP" "/Applications/USB Wi-Fi Network Manager.app"
open "/Applications/USB Wi-Fi Network Manager.app"
