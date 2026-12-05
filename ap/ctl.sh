#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Root helper run by launchd when the menu drops a request in inbox/.
# Only start, stop, wps, card and macap; settings are validated, nothing else is read.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C OPENSSL_CONF=/dev/null OPENSSL_MODULES=/var/empty
set -euo pipefail
DIR="/Library/PrivilegedHelperTools/a6210-ap"
cd "$DIR"
[ -f inbox/req ] && [ ! -L inbox/req ] || { sleep 1; [ -f inbox/req ] || exit 0; [ ! -L inbox/req ] || { rm -f inbox/req; exit 1; }; }
in=$(head -c 4096 inbox/req)
rm -f inbox/req
get() { printf '%s\n' "$in" | sed -n "s/^$1=//p" | head -n 1; }
case "$(printf '%s\n' "$in" | head -n 1)" in
start)
	ssid=$(get ssid); pass=$(get wpa_passphrase); cc=$(get country_code); mode=$(get hw_mode); [ "$mode" = g ] || mode=a
	max=$(get max_num_sta); [[ $max =~ ^[0-9]+$ ]] || max=127; [ "$max" -ge 1 ] && [ "$max" -le 127 ] || max=127
	[[ ${#ssid} -ge 1 && ${#ssid} -le 32 && ! $ssid =~ [[:cntrl:]] ]] || { echo "Nom de reseau invalide"; exit 1; }
	[[ $pass =~ ^[[:print:]]{8,63}$ ]] || { echo "Mot de passe invalide"; exit 1; }
	( umask 077
	printf '%s\n' interface=mtap0 driver=mtap ctrl_interface=build/ap/ctrl "ssid=$ssid" auth_algs=1 wpa=2 \
		wpa_key_mgmt=WPA-PSK rsn_pairwise=CCMP ieee80211w=0 "wpa_passphrase=$pass" \
		"hw_mode=$mode" channel=36 ieee80211n=1 ieee80211ac=1 wmm_enabled=1 max_num_sta=$max \
		'ht_capab=[HT40+][SHORT-GI-20][SHORT-GI-40]' 'vht_capab=[SHORT-GI-80]' \
		vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42 > build/ap/ap.conf
	if [[ $cc =~ ^[A-Z]{2}$ ]]; then echo "country_code=$cc" >> build/ap/ap.conf; fi )
	./ap/start.sh > /var/log/a6210-ap.log 2>&1 < /dev/null & ;;
stop) pkill -x hostapd || true; sleep 1; pkill -9 -x hostapd || true ;;
wps) build/ap/hostapd_cli -p "$DIR/build/ap/ctrl" -i mtap0 wps_pbc ;;
card)
	pkill -f usbtether/run.sh || true; pkill -x rndisd || true
	# Card mode, as root: the daemon and the interface, no password.
	pkill -9 -x hostapd || true
	pkill -9 -f scripts/mt76-up.sh || true
	pkill -9 -x mt76wland || true
	# The Ethernet interface of the driver extension, listed in System Settings >
	# Network. Without the extension, the utun tunnel (not listed there).
	if [ "$(ioreg -l -w0 | grep -c '"IOUserClass" = "MT76Control"')" -gt 0 ]; then
		./scripts/mt76-up.sh --netif dext > /var/log/a6210-card.log 2>&1 < /dev/null &
		./scripts/name-interface.sh >> /var/log/a6210-helper.log 2>&1 < /dev/null &
	else
		MT76_UTUN_ADDR=10.0.0.2 MT76_UTUN_GW=10.0.0.1 MT76_ROUTE_DEFAULT=0 \
			./scripts/mt76-up.sh --netif utun > /var/log/a6210-card.log 2>&1 < /dev/null &
	fi ;;
phone)
	pkill -f usbtether/run.sh || true; pkill -x rndisd || true
	# the virtual interface serves one at a time
	pkill -9 -f scripts/mt76-up.sh || true; pkill -9 -x mt76wland || true
	./usbtether/run.sh > /var/log/a6210-phone.log 2>&1 < /dev/null & ;;
phonestop) pkill -f usbtether/run.sh || true; pkill -x rndisd || true ;;
macap) pkill -f ap/macap.sh || true; ./ap/macap.sh > /var/log/a6210-macap.log 2>&1 < /dev/null & ;;
macapstop) pkill -f ap/macap.sh || true ;;
cardstop) pkill -9 -f scripts/mt76-up.sh || true; pkill -9 -x mt76wland || true ;;
esac
