#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# End-to-end check of the Wi-Fi card mode, through the root service.
#   scripts/card-test.sh [seconds]      (default 40)
# Reports: daemon running, utun interface, association, DHCP lease.
set -u
SECONDS_TO_WAIT="${1:-40}"
INBOX=/Library/PrivilegedHelperTools/a6210-ap/inbox
LOG=/var/log/a6210-card.log
ok=0 fail=0

say() { printf '%s %s\n' "$1" "$2"; }
pass() { say "OK  " "$1"; ok=$((ok + 1)); }
bad() { say "FAIL" "$1"; fail=$((fail + 1)); }

[ -w "$INBOX" ] || { echo "Le service root n'est pas installé (inbox absent)."; exit 1; }

printf 'stop\n' > "$INBOX/req" || exit 1
sleep 3
: > /dev/null
printf 'card\n' > "$INBOX/req" || exit 1
echo "Carte démarrée, attente ${SECONDS_TO_WAIT}s..."
sleep "$SECONDS_TO_WAIT"

pgrep -x mt76wland >/dev/null && pass "démon de carte en cours" || bad "démon de carte absent"

IFACE=$(ifconfig -l | tr ' ' '\n' | grep '^utun' | tail -1)
if [ -n "$IFACE" ] && ifconfig "$IFACE" | grep -q 'inet '; then
	pass "interface $IFACE configurée ($(ifconfig "$IFACE" | awk '/inet /{print $2}'))"
else
	bad "aucune interface utun configurée"
fi

if grep -q "associated" "$LOG" 2>/dev/null; then
	pass "association à un réseau"
else
	bad "pas d'association (aucun réseau connu ou hors portée)"
fi

if grep -q "dhcp lease" "$LOG" 2>/dev/null; then
	pass "bail DHCP : $(grep 'dhcp lease' "$LOG" | tail -1 | sed 's/.*lease //')"
else
	bad "aucun bail DHCP dans $LOG"
fi

echo "---"
echo "$ok réussi(s), $fail échec(s). Journal : $LOG"
printf 'cardstop\n' > "$INBOX/req"
exit $([ "$fail" -eq 0 ] && echo 0 || echo 1)
