#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Root side of "the Mac's own Wi-Fi broadcasts": the app turns the radio into an
# access point (ap1); this gives ap1 an address, hands out leases with bootpd and
# shares the connection that is not the built-in Wi-Fi. TERM undoes everything.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
NET=192.168.78
IF=ap1
CONF=/etc/bootpd.plist
SAVE=/Library/PrivilegedHelperTools/a6210-ap/build/ap/bootpd.plist.saved
for _ in $(seq 20); do
	ifconfig $IF 2>/dev/null | grep -q 'status: active' && break
	sleep 1
done
ifconfig $IF | grep -q 'status: active' || { echo "Le Wi-Fi du Mac n'emet pas"; exit 1; }
# The built-in Wi-Fi stops receiving while it broadcasts: share another way out.
OUT=""
for _ in $(seq 15); do
	OUT=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}' || true)
	case "$OUT" in en0|$IF|"") OUT=""; sleep 1 ;; *) break ;; esac
done
[ -n "$OUT" ] || { echo "Aucune connexion Internet autre que le Wi-Fi du Mac (cle USB, Ethernet)"; exit 1; }
DNS=$(scutil --dns | awk '/nameserver\[0\]/ && $3 ~ /^[0-9]+\./ && $3 !~ /^127\./ {print $3; exit}' || true)
FWD=$(sysctl -n net.inet.ip.forwarding)
TOKEN=""
mkdir -p "$(dirname "$SAVE")"
[ -f "$SAVE" ] || cp "$CONF" "$SAVE"
cleanup() {
	trap - EXIT INT TERM
	pfctl -q -a com.apple/mt76macap -F all 2>/dev/null || true
	[ -n "$TOKEN" ] && pfctl -q -X "$TOKEN" 2>/dev/null || true
	sysctl -q net.inet.ip.forwarding="$FWD" || true
	launchctl kill TERM system/com.apple.bootpd 2>/dev/null || true
	[ -f "$SAVE" ] && cp "$SAVE" "$CONF" && rm -f "$SAVE"
	ifconfig $IF inet $NET.1 delete 2>/dev/null || true
	echo "Emission du Mac arretee, reglages restaures."
}
trap cleanup EXIT
trap 'exit 0' INT TERM
ifconfig $IF inet $NET.1 netmask 255.255.255.0 up
cat > "$CONF" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>bootp_enabled</key><false/>
<key>detect_other_dhcp_server</key><false/>
<key>dhcp_enabled</key><array><string>$IF</string></array>
<key>Subnets</key><array><dict>
<key>name</key><string>$NET</string>
<key>net_address</key><string>$NET.0</string>
<key>net_mask</key><string>255.255.255.0</string>
<key>net_range</key><array><string>$NET.10</string><string>$NET.200</string></array>
<key>allocate</key><true/>
<key>lease_max</key><integer>3600</integer>
<key>dhcp_router</key><string>$NET.1</string>
<key>dhcp_domain_name_server</key><array><string>${DNS:-1.1.1.1}</string></array>
</dict></array>
</dict></plist>
EOF
sysctl -q net.inet.ip.forwarding=1
echo "nat on $OUT inet from $NET.0/24 to any -> ($OUT)" | pfctl -q -a com.apple/mt76macap -f - 2>/dev/null
TOKEN=$(pfctl -E 2>&1 | awk '/Token/{print $3}')
launchctl enable system/com.apple.bootpd 2>/dev/null || true
launchctl kickstart -k system/com.apple.bootpd 2>/dev/null || true
echo "Le Wi-Fi du Mac partage $OUT sur $NET.0/24."
# Stop by itself when the radio stops broadcasting.
while ifconfig $IF | grep -q 'status: active'; do sleep 3; done
