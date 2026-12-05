#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Removes everything the package installed. The saved settings are kept
# unless --purge is given.
#   sudo "/Applications/USB Wi-Fi Network Manager.app/Contents/Resources/payload/ap/uninstall.sh" [--purge]
set -u
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
DIR=/Library/PrivilegedHelperTools/a6210-ap
ID=io.github.a6210ap.helper
PLIST=/Library/LaunchDaemons/$ID.plist
CONF=/Users/Shared/A6210AP

pkill -9 -x hostapd 2>/dev/null || true
pkill -f usbtether/run.sh 2>/dev/null || true; pkill -x rndisd 2>/dev/null || true
pkill -9 -f scripts/mt76-up.sh 2>/dev/null || true
pkill -9 -x mt76wland 2>/dev/null || true
pfctl -q -a com.apple/mt76ap -F all 2>/dev/null || true
pfctl -q -a com.apple/a6210-routing -F all 2>/dev/null || true
launchctl bootout "system/$ID" 2>/dev/null || true
rm -f "$PLIST"
rm -rf "$DIR"
rm -rf "/Applications/USB Wi-Fi Network Manager.app"
if [ "${1:-}" = "--purge" ]; then
	rm -rf "$CONF"
	echo "Service, application et réglages supprimés."
else
	echo "Service et application supprimés ; réglages conservés dans $CONF (--purge pour les effacer)."
fi
