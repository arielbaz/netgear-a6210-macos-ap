#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds hostapd with the MT7612U AP driver (build/ap/hostapd). Run "make" first.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/ap"; SRC="$OUT/hostapd-src"
OPENSSL="$(brew --prefix openssl@3)"
mkdir -p "$OUT"
[ -d "$SRC/.git" ] || git clone --quiet "$ROOT/build/hostap" "$SRC"
git -C "$SRC" checkout --quiet --force "$(git -C "$ROOT/build/hostap" rev-parse HEAD)"
rm -f "$OUT/libmt76hw.a"
ar -rcs "$OUT/libmt76hw.a" "$ROOT"/build/third_party/mt76/*.o "$ROOT"/build/third_party/mt76/mt76x2/*.o \
	"$ROOT"/build/daemon/hw/*.o "$ROOT"/build/daemon/usb/mt_usb.o
cp "$ROOT/ap/driver_mt76ap.c" "$SRC/src/drivers/"
cat >> "$SRC/src/drivers/drivers.mak" <<'MK'

ifdef CONFIG_DRIVER_MTAP
DRV_CFLAGS += -DCONFIG_DRIVER_MTAP -I$(MT76_ROOT)/daemon/hw -I$(MT76_ROOT)/daemon/usb
DRV_AP_OBJS += ../src/drivers/driver_mt76ap.o
DRV_AP_LIBS += $(MT76_ROOT)/build/ap/libmt76hw.a -lobjc -framework Foundation
DRV_AP_LIBS += -framework IOKit -framework IOUSBHost -framework CoreFoundation
endif
MK
python3 - "$SRC/src/drivers/drivers.c" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
a = "const struct wpa_driver_ops *const wpa_drivers[] =\n{\n"
assert s.count(a) == 1
open(p, "w").write(s.replace(a, "extern const struct wpa_driver_ops wpa_driver_mtap_ops;\n\n" + a + "\t&wpa_driver_mtap_ops,\n"))
PY
# no neighbour scan before 40/80 MHz: the driver cannot scan
sed -i '' 's/if (!iface->conf->secondary_channel || iface->conf->no_pri_sec_switch)/if (1)/' "$SRC/src/ap/hw_features.c"
sed -i '' -e '/^LIBS.* += -lrt$/d' -e 's/l2_packet_linux\.o/l2_packet_none.o/' "$SRC/hostapd/Makefile"
printf '%s\n' CONFIG_DRIVER_MTAP=y NEED_AP_MLME=y CONFIG_L2_PACKET=none CONFIG_OS=unix CONFIG_ELOOP=eloop \
	CONFIG_CTRL_IFACE=unix CONFIG_IEEE80211AC=y CONFIG_WPS=y CONFIG_TLS=openssl "CFLAGS += -I$OPENSSL/include -O2 -g" > "$SRC/hostapd/.config"
export MT76_ROOT="$ROOT" LDFLAGS="-L$OPENSSL/lib"
rm -f "$SRC/hostapd/hostapd"
make -C "$SRC/hostapd" -j8 hostapd hostapd_cli > "$OUT/build.log" 2>&1 ||
	{ grep -E -A3 'error:|Undefined|ld:' "$OUT/build.log" | head -30; exit 1; }
rm -f "$OUT/hostapd" "$OUT/hostapd_cli"; cp "$SRC/hostapd/hostapd" "$SRC/hostapd/hostapd_cli" "$OUT/"
echo "built $OUT/hostapd"
