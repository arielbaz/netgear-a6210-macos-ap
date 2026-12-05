#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Keeps the phone's USB tethering connected, again after each replug. As root.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
child=""
trap 'kill $child 2>/dev/null; wait; exit 0' INT TERM HUP
while true; do
	"$ROOT/build/rndisd" & child=$!
	wait $child
	sleep 3
done
