#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
usb="$(brew --prefix libusb)"
mkdir -p build
clang -O2 -g -Wall -Idaemon/netif -Idext/Shared -I"$usb/include/libusb-1.0" \
	usbtether/rndisd.c daemon/netif/netif_dext.c "$usb/lib/libusb-1.0.a" \
	-framework IOKit -framework CoreFoundation -framework Security -o build/rndisd
echo build/rndisd
