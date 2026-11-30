# Changelog

## 0.1.0

First public release, for Apple silicon Macs with macOS 14 or later. Tested on
macOS 27.2.1 with an MT7612U adapter.

- Joins open, WPA2 and WPA3 networks. WPA2 is tested on real access points;
  WPA3 so far only against hostapd on a simulated radio.
- Gives macOS a real network interface (a `feth` pair) with DHCP from your
  router. Measured 275-363 Mbit/s down and 140-220 Mbit/s up on 5 GHz, 80 MHz.
- Runs as a system service that waits for the adapter and starts at boot.
- `mt76ctl` command and a menu bar app, which installs and updates the driver
  service itself. Signed with a Developer ID and notarized by Apple, and
  updates itself (Sparkle).
- Not yet tested: the adapter as the Mac's only connection, sleep and wake,
  unplugging while connected, joining on 2.4 GHz.
