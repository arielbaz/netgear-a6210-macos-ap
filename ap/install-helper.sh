#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Run once as administrator: the menu can then start/stop the access point
# without a password. "--uninstall" removes everything.
# Everything run as root is copied to a root-owned folder first.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
DIR="/Library/PrivilegedHelperTools/a6210-ap"
ID=io.github.a6210ap.helper
PLIST=/Library/LaunchDaemons/$ID.plist
[ "$(id -u)" = 0 ] || { echo "Droits administrateur requis"; exit 1; }
launchctl bootout system/$ID 2>/dev/null || true
if [ "${1:-}" = --uninstall ]; then pkill -x hostapd || true; rm -rf "$DIR" "$PLIST"; echo "Desinstalle."; exit 0; fi
user=$(stat -f %Su /dev/console)
[ "$user" != root ]
cd "$(dirname "$0")/.."
umask 022
rm -rf "$DIR"
mkdir -p "$DIR/ap" "$DIR/build/ap" "$DIR/firmware" "$DIR/inbox" "$DIR/scripts"
install -m 755 ap/ctl.sh "$DIR/ctl"
install -m 755 ap/start.sh "$DIR/ap/start.sh"
install -m 755 ap/macap.sh "$DIR/ap/macap.sh"
mkdir -p "$DIR/usbtether"
install -m 755 usbtether/run.sh "$DIR/usbtether/run.sh"
install -m 755 build/rndisd "$DIR/build/rndisd"
install -m 755 build/ap/hostapd build/ap/hostapd_cli "$DIR/build/ap/"
# The card mode runs the same daemon from the root folder: no password needed.
install -m 755 build/mt76wland build/mt76cli "$DIR/build/"
install -m 755 scripts/mt76-up.sh scripts/name-interface.sh "$DIR/scripts/"
install -m 644 firmware/*.bin "$DIR/firmware/"
# libraries outside the system are user-writable: keep private copies
for lib in $(otool -L "$DIR/build/ap/hostapd" | awk 'NR>1 && $1 !~ /^\/(usr\/lib|System)\// {print $1}'); do
	name=$(basename "$lib")
	install -m 755 "$lib" "$DIR/build/ap/$name"
	install_name_tool -change "$lib" "$DIR/build/ap/$name" "$DIR/build/ap/hostapd"
	install_name_tool -id "$DIR/build/ap/$name" "$DIR/build/ap/$name"
	codesign -f -s - "$DIR/build/ap/$name"
done
codesign -f -s - "$DIR/build/ap/hostapd"
if otool -L "$DIR"/build/ap/*.dylib "$DIR/build/ap/hostapd" | grep -E '^[[:space:]]+(/opt|/usr/local|@)'; then
	echo "Bibliotheque non copiee, installation annulee"; rm -rf "$DIR"; exit 1
fi
chown -R root:wheel "$DIR"
chown "$user" "$DIR/inbox"
chmod 700 "$DIR/inbox"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$ID</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$DIR/ctl</string></array>
<key>QueueDirectories</key><array><string>$DIR/inbox</string></array>
<key>ThrottleInterval</key><integer>1</integer>
<key>AbandonProcessGroup</key><true/>
<key>StandardOutPath</key><string>/var/log/a6210-helper.log</string>
<key>StandardErrorPath</key><string>/var/log/a6210-helper.log</string>
</dict></plist>
PL
chown root:wheel "$PLIST"; chmod 644 "$PLIST"
launchctl bootstrap system "$PLIST"
echo "Installe."
