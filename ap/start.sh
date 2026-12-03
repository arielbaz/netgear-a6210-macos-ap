#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Starts the access point and shares the Mac's connection. Ctrl-C stops it and
# undoes the network changes.   sudo ap/start.sh
set -euo pipefail
trap 'echo "start.sh: echec ligne $LINENO: $BASH_COMMAND"' ERR
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
cd "$(dirname "$0")/.."
# The card mode's own interface goes away with it: it cannot be what is shared.
CARD=$(build/mt76cli -p /var/run/mt76 -i mt76 raw STATUS-DRIVER 2>/dev/null | sed -n 's/^ifname=//p' || true)
pkill -9 -f scripts/mt76-up.sh || true	# client mode off, or it holds the adapter
pkill -9 -x mt76wland || true
pkill -x hostapd && sleep 3 || true
pkill -9 -x hostapd || true
rm -rf build/ap/ctrl	# a stale control socket from a killed run blocks hostapd
if [ ! -f build/ap/ap.conf ]; then	# first run: random password
	( umask 077
	printf '%s\n' interface=mtap0 driver=mtap ctrl_interface=build/ap/ctrl ssid=A6210-AP auth_algs=1 wpa=2 \
		wpa_key_mgmt=WPA-PSK rsn_pairwise=CCMP ieee80211w=0 \
		"wpa_passphrase=$(LC_ALL=C tr -dc 'a-z0-9' < /dev/urandom | head -c 16 || true)" \
		hw_mode=a channel=36 ieee80211n=1 ieee80211ac=1 wmm_enabled=1 \
		'ht_capab=[HT40+][SHORT-GI-20][SHORT-GI-40]' 'vht_capab=[SHORT-GI-80]' \
		vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42 > build/ap/ap.conf
	[ -z "${COUNTRY:-}" ] || echo "country_code=$COUNTRY" >> build/ap/ap.conf )
	[ -z "${SUDO_USER:-}" ] || chown "$SUDO_USER" build/ap/ap.conf
fi
# Wait for the default route to leave the adapter that is about to serve.
for _ in $(seq 15); do
	OUT=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}' || true)
	[ -n "$OUT" ] && [ "$OUT" != "$CARD" ] && break
	OUT=""; sleep 1
done
[ -n "$OUT" ] || { echo "Le Mac n'a pas de connexion Internet"; exit 1; }
DNS=$(scutil --dns | awk '/nameserver\[0\]/ && $3 ~ /^[0-9]+\./ && $3 !~ /^127\./ {print $3; exit}' || true)
FWD=$(sysctl -n net.inet.ip.forwarding)
HOST="" WIRE="" TOKEN=""
cleanup() {
	pfctl -q -a com.apple/mt76ap -F all 2>/dev/null || true
	[ -n "$TOKEN" ] && pfctl -q -X "$TOKEN" 2>/dev/null || true
	sysctl -q net.inet.ip.forwarding="$FWD" || true
	[ -n "$HOST" ] && ifconfig "$HOST" destroy || true
	[ -n "$WIRE" ] && ifconfig "$WIRE" destroy || true
	echo "Point d'acces arrete, reglages restaures."
}
trap cleanup EXIT
trap 'exit 0' INT TERM
HOST=$(ifconfig feth create)
WIRE=$(ifconfig feth create)
ifconfig "$HOST" peer "$WIRE"
ifconfig "$WIRE" mtu 1500 up
ifconfig "$HOST" inet 192.168.77.1 netmask 255.255.255.0 mtu 1500 up
sysctl -q net.inet.ip.forwarding=1
echo "nat on $OUT inet from 192.168.77.0/24 to any -> ($OUT)" | pfctl -q -a com.apple/mt76ap -f - 2>/dev/null
TOKEN=$(pfctl -E 2>&1 | awk '/Token/{print $3}')
# For ap/reset.sh, if this script is killed before its cleanup runs.
( umask 077
printf 'FWD=%s\nHOST=%s\nWIRE=%s\nTOKEN=%s\n' "$FWD" "$HOST" "$WIRE" "$TOKEN" > build/ap/start.state )
echo "Partage de $OUT via $HOST. Reseau $(sed -n "s/^ssid=//p" build/ap/ap.conf). Ctrl-C pour arreter."
# settings added by later versions
grep -q '^wps_state=' build/ap/ap.conf || printf '%s\n' wps_state=2 eap_server=1 config_methods=virtual_push_button >> build/ap/ap.conf
sed -i '' 's|^ctrl_interface=ctrl$|ctrl_interface=build/ap/ctrl|' build/ap/ap.conf
# radio lines follow hw_mode (g = 2.4 GHz, a = 5 GHz)
BAND=5
if grep -q '^hw_mode=g' build/ap/ap.conf; then BAND=2; fi
sed -i '' -E '/^(channel|ht_capab|vht_|ieee80211ac|supported_rates|basic_rates)/d' build/ap/ap.conf
if [ $BAND = 2 ]; then
	printf '%s\n' channel=6 'ht_capab=[SHORT-GI-20]' 'supported_rates=60 90 120 180 240 360 480 540' 'basic_rates=60 120 240' >> build/ap/ap.conf
else
	printf '%s\n' channel=36 ieee80211ac=1 'ht_capab=[HT40+][SHORT-GI-20][SHORT-GI-40]' 'vht_capab=[SHORT-GI-80]' \
		vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42 >> build/ap/ap.conf
fi
MTAP_BAND=$BAND MTAP_WIRE="$WIRE" MTAP_DNS="${DNS:-1.1.1.1}" build/ap/hostapd -t build/ap/ap.conf 2>&1 | tee build/ap/ap.log
