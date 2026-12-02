#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Gives the card's network service a recognisable name in System Settings.
# Run as root once the daemon has started.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
NAME="Network Manager"
cli="$(cd "$(dirname "$0")/.." && pwd)/build/mt76cli"
for _ in $(seq 1 30); do
	sleep 1
	# The interface carries the adapter's own address.
	mac=$("$cli" -p /var/run/mt76 -i mt76 status 2>/dev/null | sed -n 's/^address=//p')
	[ -n "$mac" ] || continue
	dev=$(networksetup -listallhardwareports | grep -iB1 "^Ethernet Address: $mac$" | sed -n 's/^Device: \(en[0-9]*\)$/\1/p' | head -n 1)
	[ -n "$dev" ] || continue
	networksetup -listallnetworkservices | grep -qxF "$NAME" && exit 0
	order=$(networksetup -listnetworkserviceorder)
	service=$(printf '%s\n' "$order" | grep -B1 "Device: $dev)" | sed -n 's/^([0-9*]*) //p' | head -n 1)
	if [ -n "$service" ]; then
		networksetup -renamenetworkservice "$service" "$NAME" && exit 0
	else
		port=$(networksetup -listallhardwareports | grep -B1 "^Device: $dev$" | sed -n 's/^Hardware Port: //p')
		[ -z "$port" ] || { networksetup -createnetworkservice "$NAME" "$port" && exit 0; }
	fi
done
echo "network service not named"
exit 1
