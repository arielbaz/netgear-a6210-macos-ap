#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the Wi-Fi daemon and restarts it when the adapter is replugged or the
# Mac wakes up. Stop it with Ctrl-C or "mt76ctl stop".
#
#   sudo scripts/mt76-up.sh        a real network interface (netif "feth")
#   scripts/mt76-up.sh             no root: joins networks and tests the link
#                                  with its own DHCP and ping (netif "test")
#
# Options: --netif test|feth|utun|dext|none, --verbose
#   --netif utun needs MT76_UTUN_ADDR and MT76_UTUN_GW (IPv4), for example
#   MT76_UTUN_ADDR=10.0.0.2 MT76_UTUN_GW=10.0.0.1 sudo -E scripts/mt76-up.sh --netif utun
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Installed: <prefix>/bin/mt76-up and <prefix>/libexec. In the source tree:
# scripts/ and build/.
if [ -x "$ROOT/libexec/mt76wland" ]; then
	BIN="$ROOT/libexec"
else
	BIN="$ROOT/build"
fi
DAEMON="$BIN/mt76wland"
netif=""
verbose=""
while [ $# -gt 0 ]; do
	case "$1" in
	--netif) netif="${2:-}"; shift 2 ;;
	--verbose) verbose="-d"; shift ;;
	*) echo "usage: $0 [--netif test|feth|utun|dext|none] [--verbose]" >&2; exit 64 ;;
	esac
done

if [ "$(id -u)" = 0 ]; then
	state=/usr/local/etc/mt76
	ctrl=/var/run/mt76
	# Administrators may control the daemon.
	ctrl_line="ctrl_interface=DIR=$ctrl GROUP=80"
	: "${netif:=feth}"
else
	state="$HOME/Library/Application Support/MT76"
	ctrl="$state/ctrl"
	ctrl_line="ctrl_interface=$ctrl"
	: "${netif:=test}"
fi
conf="$state/wpa_supplicant.conf"

if [ ! -x "$DAEMON" ]; then
	echo "$DAEMON is missing: run 'make' first" >&2
	exit 1
fi
# Parent folders get normal permissions. Made under umask 077, one that did not
# exist yet, such as /usr/local/etc, would be closed to everyone but its owner.
(umask 022 && mkdir -p "$(dirname "$state")") || exit 1
# The file holds Wi-Fi passwords: only its owner may read it.
umask 077
mkdir -p "$state" || exit 1
if [ ! -f "$conf" ]; then
	printf '%s\nupdate_config=1\nsae_pwe=2\n' "$ctrl_line" > "$conf" || exit 1
fi
if [ -S "$ctrl/mt76" ] &&
	"$BIN/mt76cli" -p "$ctrl" -i mt76 ping 2>/dev/null | grep -q PONG
then
	echo "the daemon is already running" >&2
	exit 1
fi
echo "configuration: $conf"
echo "network backend: $netif"

child=""
stopping=0
stop() {
	stopping=1
	if [ -n "$child" ]; then
		kill -TERM "$child" 2>/dev/null
	fi
}
trap stop INT TERM HUP

failures=0
waiting=0
while [ "$stopping" = 0 ]; do
	started=$(date +%s)
	"$DAEMON" -D mt76 -i mt76 -c "$conf" -p "netif=$netif" -t $verbose &
	child=$!
	wait "$child"
	code=$?
	# A trapped signal interrupts wait before the daemon has finished.
	while kill -0 "$child" 2>/dev/null; do
		wait "$child"
		code=$?
	done
	child=""
	[ "$stopping" = 1 ] && break
	if [ $(($(date +%s) - started)) -gt 60 ]; then
		failures=0
	fi
	case "$code" in
	0)
		break ;;
	64)
		echo "configuration error; not restarting" >&2
		exit 64 ;;
	69)
		if [ "$waiting" = 0 ]; then
			echo "waiting for the adapter..."
			waiting=1
		fi
		sleep 3 ;;
	75)
		echo "the adapter was removed"
		waiting=0
		sleep 2 ;;
	76)
		echo "restarting after sleep"
		waiting=0
		sleep 5 ;;
	*)
		waiting=0
		failures=$((failures + 1))
		if [ "$failures" -ge 5 ]; then
			echo "the daemon keeps failing (exit $code)." >&2
			echo "Unplug the adapter, plug it back in and try again." >&2
			exit "$code"
		fi
		echo "the daemon stopped with exit code $code; restarting" >&2
		sleep 3 ;;
	esac
done
echo "stopped"
