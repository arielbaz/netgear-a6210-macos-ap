#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Stops the access point and undoes everything it changed, also after a crash:
# pf rules, IP forwarding, the feth pair, and the saved access point settings.
#   sudo ap/reset.sh
set -u
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
cd "$(dirname "$0")/.."
pkill -x hostapd 2>/dev/null || true
STATE=build/ap/start.state
FWD=$(sysctl -n net.inet.ip.forwarding)
HOST="" WIRE="" TOKEN=""
if [ -f "$STATE" ] && [ ! -L "$STATE" ]; then
	TOKEN=$(sed -n 's/^TOKEN=//p' "$STATE")
	HOST=$(sed -n 's/^HOST=//p' "$STATE")
	WIRE=$(sed -n 's/^WIRE=//p' "$STATE")
	SAVED=$(sed -n 's/^FWD=//p' "$STATE")
	[ -z "$SAVED" ] || FWD=$SAVED
fi
pfctl -q -a com.apple/mt76ap -F all 2>/dev/null || true
[ -z "$TOKEN" ] || pfctl -q -X "$TOKEN" 2>/dev/null || true
sysctl -q net.inet.ip.forwarding="$FWD" 2>/dev/null || true
[ -z "$HOST" ] || ifconfig "$HOST" destroy 2>/dev/null || true
[ -z "$WIRE" ] || ifconfig "$WIRE" destroy 2>/dev/null || true
rm -f "$STATE" build/ap/ap.conf
rm -f /Library/PrivilegedHelperTools/a6210-ap/build/ap/ap.conf 2>/dev/null || true
rm -f /Library/PrivilegedHelperTools/a6210-ap/build/ap/start.state 2>/dev/null || true
echo "Reglages par defaut retablis : NAT, partage et configuration du point d'acces."
