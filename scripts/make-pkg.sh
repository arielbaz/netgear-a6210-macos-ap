#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds dist/A6210-AP-<version>.pkg: the menu bar app, the root helper and a
# default configuration, installed in one double-click. Unsigned on purpose:
# macOS asks for the administrator password and, for a downloaded copy, one
# right-click "Open" (or `xattr -d com.apple.quarantine`).
set -euo pipefail
export COPYFILE_DISABLE=1
cd "$(dirname "$0")/.."
VERSION="$(tr -d ' \n' < VERSION)"
ROOT="$(pwd)"
BUILD="$ROOT/build/pkg"
AP_ROOT=/Users/Shared/A6210AP
APP="$BUILD/root/Applications/USB Wi-Fi Network Manager.app"
PAYLOAD="$APP/Contents/Resources/payload"

[ -x "$ROOT/build/ap/hostapd" ] || { echo "run ap/build.sh first" >&2; exit 1; }
[ -x "$ROOT/build/rndisd" ] || { echo "run usbtether/build.sh first" >&2; exit 1; }
[ -x "$ROOT/build/mt76wland" ] || { echo "run make daemon first" >&2; exit 1; }
rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$PAYLOAD/ap" \
	"$PAYLOAD/build/ap" "$PAYLOAD/usbtether" "$PAYLOAD/firmware" "$PAYLOAD/scripts" "$BUILD/scripts"

swiftc -O -parse-as-library ap/menu.swift ap/dashboard.swift ap/connections.swift ap/macap.swift \
	app/Sources/MT76Kit/Client.swift app/Sources/MT76Kit/ControlSocket.swift -o "$APP/Contents/MacOS/WiFiRepeater"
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
mkdir -p "$BUILD/AppIcon.iconset"
"$APP/Contents/MacOS/WiFiRepeater" --icon "$BUILD/AppIcon.iconset"
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
codesign -s - -f "$APP"

cp ap/ctl.sh ap/start.sh ap/reset.sh ap/install-helper.sh ap/uninstall.sh ap/macap.sh "$PAYLOAD/ap/"
cp usbtether/run.sh "$PAYLOAD/usbtether/"
cp build/rndisd "$PAYLOAD/build/"
cp build/ap/hostapd build/ap/hostapd_cli "$PAYLOAD/build/ap/"
cp build/mt76wland build/mt76cli "$PAYLOAD/build/"
cp scripts/mt76-up.sh scripts/name-interface.sh scripts/route.sh "$PAYLOAD/scripts/"
for lib in $(otool -L build/ap/hostapd | awk 'NR>1 && $1 !~ /^\/(usr\/lib|System)\// {print $1}'); do
	cp "$lib" "$PAYLOAD/build/ap/$(basename "$lib")"
done
cp firmware/*.bin "$PAYLOAD/firmware/"
chmod 755 "$PAYLOAD/ap/"*.sh "$PAYLOAD/scripts/"*.sh \
	"$PAYLOAD/usbtether/run.sh" "$PAYLOAD/build/rndisd" \
	"$PAYLOAD/build/ap/hostapd" "$PAYLOAD/build/ap/hostapd_cli" \
	"$PAYLOAD/build/mt76wland" "$PAYLOAD/build/mt76cli"

cat > "$BUILD/scripts/postinstall" <<'POST'
#!/bin/bash
set -e
PAYLOAD="/Applications/USB Wi-Fi Network Manager.app/Contents/Resources/payload"
CONF=/Users/Shared/A6210AP
USER_NAME=$(stat -f %Su /dev/console)
mkdir -p "$CONF/build/ap" "$CONF/ap"
cp "$PAYLOAD/ap/reset.sh" "$CONF/ap/reset.sh"
chmod 755 "$CONF/ap/reset.sh"
chown -R "$USER_NAME" "$CONF"
# The menu runs it as root: keep it out of the user's reach.
chown root:wheel "$CONF/ap/reset.sh"
cd "$PAYLOAD"
./ap/install-helper.sh
exit 0
POST
chmod 755 "$BUILD/scripts/postinstall"

mkdir -p "$ROOT/dist"
pkgbuild --root "$BUILD/root" --scripts "$BUILD/scripts" \
	--identifier io.github.a6210ap.pkg --version "$VERSION" \
	--install-location / "$ROOT/dist/A6210-AP-$VERSION.pkg"
echo "built $ROOT/dist/A6210-AP-$VERSION.pkg"
