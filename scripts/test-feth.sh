#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks the feth network backend with real macOS networking. Run with sudo.
# It needs no Wi-Fi network or password: the access point is hostapd on the
# simulated radio. A temporary pair of feth interfaces is created and removed.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$(id -u)" != 0 ]; then
	echo "run this with sudo" >&2
	exit 1
fi
if [ ! -x "$ROOT/build/sim/mt76wland" ] || [ ! -x "$ROOT/build/sim/hostapd" ]; then
	echo "build the simulation first (without sudo): tests/sim/build.sh" >&2
	exit 1
fi
/usr/bin/python3 "$ROOT/tests/sim/run.py" feth
status=$?
# Give the logs back to the person who ran sudo.
if [ -n "${SUDO_UID:-}" ]; then
	chown -R "$SUDO_UID:$SUDO_GID" "$ROOT/build/sim/run/feth" 2>/dev/null
fi
exit $status
