#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Routing between the Mac, the access point and the card interface.
#   scripts/route.sh status                  no root needed
#   sudo scripts/route.sh default <iface>     send the Mac's traffic that way
#   sudo scripts/route.sh nat <subnet> <if>   share a subnet through <if>
#   sudo scripts/route.sh clear              remove our NAT rules
set -u
ANCHOR="com.apple/a6210-routing"

case "${1:-status}" in
status)
	echo "Sortie par défaut du Mac :"
	route -n get default 2>/dev/null | awk '/gateway|interface/ {print "  " $0}'
	echo "Interfaces :"
	ifconfig -l | tr ' ' '\n' | grep -E '^(en|utun)' | sed 's/^/  /'
	echo "Règles NAT de ce logiciel ($ANCHOR) :"
	pfctl -q -a "$ANCHOR" -s nat 2>/dev/null | sed 's/^/  /' || echo "  (aucune)"
	;;
default)
	[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
	[ -n "${2:-}" ] || { echo "usage: $0 default <interface>"; exit 1; }
	route -n change default -interface "$2" || route -n add default -interface "$2"
	;;
nat)
	[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
	[ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "usage: $0 nat <subnet> <interface>"; exit 1; }
	sysctl -q net.inet.ip.forwarding=1
	printf 'nat on %s inet from %s to any -> (%s)\n' "$3" "$2" "$3" |
		pfctl -q -a "$ANCHOR" -f -
	pfctl -E >/dev/null 2>&1 || true
	echo "NAT $2 -> $3 actif"
	;;
clear)
	[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
	pfctl -q -a "$ANCHOR" -F all
	echo "Règles NAT retirées"
	;;
*)
	echo "usage: $0 [status|default <iface>|nat <subnet> <iface>|clear]" >&2
	exit 64 ;;
esac
