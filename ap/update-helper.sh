#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Updates the root service from this build, asking for the Mac's password in a
# window. An administrator process may not read ~/Documents, so what it needs
# is first copied to a private temporary folder.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
t=$(mktemp -d /private/tmp/a6210.XXXXXX)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/ap" "$t/build/ap" "$t/firmware" "$t/scripts"
cp ap/ctl.sh ap/start.sh ap/macap.sh ap/install-helper.sh "$t/ap/"
cp build/ap/hostapd build/ap/hostapd_cli "$t/build/ap/"
cp build/mt76wland build/mt76cli "$t/build/"
mkdir -p "$t/usbtether"
cp usbtether/run.sh "$t/usbtether/"
cp build/rndisd "$t/build/"
cp scripts/mt76-up.sh scripts/name-interface.sh "$t/scripts/"
cp firmware/*.bin "$t/firmware/"
osascript -e 'on run a' -e 'do shell script "/bin/bash " & quoted form of item 1 of a with administrator privileges' -e 'end run' "$t/ap/install-helper.sh"
