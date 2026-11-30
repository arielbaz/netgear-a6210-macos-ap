# Netgear A6210 Wi-Fi access point for macOS (Apple silicon)

Turns a **Netgear A6210** USB adapter (MediaTek MT7612U, `0846:9053`) into a
Wi-Fi access point that shares the Mac's Internet connection. User space only:
no kernel extension, SIP stays on.

Built on [mt76-osx](https://github.com/mt76-osx/mt76-osx) (USB and hardware
layer, see [README.mt76-osx.md](README.mt76-osx.md)), the Linux `mt76` driver
and [hostapd](https://w1.fi/hostapd/).

## Two modes, one menu

- **Access point**: share the Mac's connection over Wi-Fi.
- **Second Wi-Fi card**: join another network with the adapter (the client mode
  of mt76-osx; pick networks with its MT76 app or `mt76ctl`).

## Status: experimental

| Feature | State |
|---|---|
| AP: WPA2-PSK, DHCP, NAT | works (tested on 2.4 GHz legacy rates, 5-10 Mbit/s) |
| AP: 5 GHz, 80 MHz, Wi-Fi 4/5, transmit aggregation | written, **not yet tested** |
| Menu: start/stop, name and password, WPS, client mode | written, **not yet tested** |
| Client mode itself | upstream mt76-osx; not retested here |
| Several AP clients, receive aggregation, 2.4 GHz switch | not done |
| Entry in System Settings > Network (DriverKit) | not connected yet |

## Adapters

Tested: Netgear A6210. The hardware layer also lists other MT7612U / MT76x2U
adapters (see `daemon/usb/mt_usb.m`); they are untested in access point mode.
Reports are welcome.

## Menu bar app

```sh
ap/menu.sh        # builds and installs "A6210 AP" in /Applications
```

## Build and run

Apple silicon, Xcode, Homebrew `openssl@3`. No spaces in the path.

```sh
make              # upstream driver and objects
ap/build.sh       # hostapd with the access point driver
sudo ap/start.sh  # Ctrl-C stops and restores the network settings
```

The first start writes `build/ap/ap.conf` with network `A6210-AP` and a random
password. Set `COUNTRY=xx` on that first start for your regulatory domain, and
use only channels allowed where you are.

## Limitations

- One client. No scan for neighbouring networks before using 80 MHz.
- `start.sh` runs a binary from your own folder as root: development only.
- The client can reach services listening on the Mac.

## License

GPL-3.0-or-later, as mt76-osx. Components keep their own licenses (`LICENSES/`).
