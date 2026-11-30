#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Removes mt76-osx. Saved networks in /usr/local/etc/mt76 stay unless you
# add --purge (that file holds your Wi-Fi passwords).
#
#   sudo /usr/local/mt76/share/mt76/uninstall.sh [--purge]
set -euo pipefail

PREFIX=/usr/local/mt76
LABEL=org.mt76osx.mt76d
purge=0
for arg in "$@"; do
	case "$arg" in
	--purge) purge=1 ;;
	*) echo "usage: $0 [--purge]" >&2; exit 64 ;;
	esac
done
[ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 1; }

launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist" /etc/newsyslog.d/mt76.conf
if [ "$(readlink /usr/local/bin/mt76ctl 2>/dev/null)" = "$PREFIX/bin/mt76ctl" ]; then
	rm -f /usr/local/bin/mt76ctl
fi
app=/Applications/MT76.app
if [ -d "$app" ] &&
	[ "$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null)" = org.mt76osx.app ]; then
	pkill -f "$app/Contents/MacOS/MT76" 2>/dev/null || true
	rm -rf "$app"
fi
rm -rf "$PREFIX" /var/run/mt76
if [ "$purge" = 1 ]; then
	rm -rf /usr/local/etc/mt76 /var/log/mt76.log*
	echo "removed, including saved networks"
else
	echo "removed; saved networks are still in /usr/local/etc/mt76 (--purge deletes them)"
fi
