<img src="docs/icon.png" width="120" align="right" alt="USB Wi-Fi Network Manager">

# USB Wi-Fi Network Manager for macOS (Apple silicon)

USB Wi-Fi Network Manager aims to make USB Wi-Fi adapters usable on the Mac, with one
menu bar application and one driver backend per chip family. User space and
DriverKit only: no kernel extension, SIP stays on. The project is experimental.

- **Wi-Fi card**: the adapter joins a network.
- **Access point / repeater**: share the Mac's connection over Wi-Fi (DHCP, NAT,
  WPS).
- **Connections**: see the Mac's network interfaces and connected devices, and
  choose whether the Mac's Internet goes through the adapter first.
- **Routing other networks** (Ethernet to Wi-Fi and back): a goal. The arrows of
  the Connections tab are a diagram only and do not change any route yet;
  `scripts/route.sh` holds routing helpers.

## Tried adapters

| Adapter | Chip | USB ID | State |
|---|---|---|---|
| Netgear A6210 | MediaTek MT7612U | `0846:9053` | Driver included. Card and access point modes work; receive speed in card mode is still well below the Mac's own Wi-Fi |
| "802.11ac NIC" | Realtek RTL8811CU | `0bda:c811` | **Experiment only, no driver in this repository** |

Speeds and how to add an adapter (French): [docs/06-ajouter-une-cle.md](docs/06-ajouter-une-cle.md).

The application can import a JSON **description** of an adapter to name it. This
loads no code: it does not add a driver.

## How it is organised

| Part | What it does | Docs |
|---|---|---|
| **1. The adapter** | firmware, radio, 802.11, transmit/receive | [docs/01-la-cle.md](docs/01-la-cle.md) |
| **2. How it is used** | access point, Wi-Fi card, DHCP, NAT, macOS Network settings | [docs/02-modes-et-routage.md](docs/02-modes-et-routage.md) |

The built-in backend is based on [mt76-osx](https://github.com/mt76-osx/mt76-osx)
(see [README.mt76-osx.md](README.mt76-osx.md)), the Linux `mt76` driver and
[hostapd](https://w1.fi/hostapd/). File names and install paths still carry the
earlier names (`a6210-ap`).

## Other MediaTek MT76x2U adapters

The MediaTek backend also recognises these USB IDs. They are **untested**. Check
the USB ID, not just the model name. Reports are welcome.

| USB ID | Adapter |
|---|---|
| `0846:9014` | Netgear WNDA3100v3 |
| `0b05:1833` | Asus USB-AC54 |
| `0b05:17eb` | Asus USB-AC55 |
| `0b05:180b` | Asus USB-N53 B1 |
| `0e8d:7612` | Generic MT7612U (Alfa AWUS036ACM, Aukey USBAC1200, ...) |
| `0e8d:7632` | HC-M7662BU1 |
| `057c:8503` | AVM FRITZ!WLAN AC860 |
| `7392:b711` | Edimax EW-7722UAC |
| `056e:400a` | ELECOM WDC-867SU3S |
| `0471:2126` | LiteOn WN4516R |
| `0471:7600` | LiteOn WN4519R |
| `2c4e:0103` | Mercury UD13 |
| `2357:0137` | TP-Link TL-WDN6200 |
| `045e:02e6` | Xbox One Wireless Adapter |
| `045e:02fe` | Xbox One Wireless Adapter |

## macOS package (older version)

The published package predates the current application and does not include the
DriverKit extension. Download `A6210-AP-0.2.0.pkg` from the
[release](https://github.com/arielbaz/usb-wifi-network-manager/releases), open it
and follow the Installer. It puts **Wi-Fi Repeater** in Applications and the
root helper in `/Library/PrivilegedHelperTools`, with the default settings in
`/Users/Shared/A6210AP`.

The package is not signed or notarized: on a downloaded copy, macOS asks once to
open it (right-click → Open, or `xattr -d com.apple.quarantine A6210-AP-0.2.0.pkg`).
Build it yourself with `scripts/make-pkg.sh`.

## Uninstall

```sh
sudo "/Applications/USB Wi-Fi Network Manager.app/Contents/Resources/payload/ap/uninstall.sh"
# add --purge to erase the saved settings in /Users/Shared/A6210AP
```

## Menu bar app

```sh
ap/menu.sh        # builds and installs the app in /Applications
```

From the menu, **Wi-Fi repeater: same SSID as the Mac** makes the access point
use the same name and password as the network the Mac is on (the subnet stays
separate), **IP addressing…** sets the DHCP pool and lease time, and
**Restore the default settings…** stops the access point, removes the NAT and IP
forwarding, and erases the saved name and password.

The access point accepts up to **127 clients** (the hardware has 128 WCID
entries, one of which is kept for station mode). The menu lists each connected
device with its MAC, signal, MCS and lease.

### Client addressing

`build/ap/dhcp.conf` (optional) drives the built-in DHCP server:

```
start=192.168.77.10     # first address of the pool
end=192.168.77.136      # last address (at most 127 addresses)
lease=3600              # seconds
reserve=AA:BB:CC:DD:EE:FF=192.168.77.50
```

The network stays 192.168.77.0/24 with the gateway on 192.168.77.1, matching the
`feth` pair that `start.sh` creates.

## Writing a backend

Step-by-step guide (French), tried keys and measured speeds: [docs/06-ajouter-une-cle.md](docs/06-ajouter-une-cle.md).

The project is built in two layers, and only the lower one is tied to a
specific adapter:

```
daemon/wlan, daemon/netif, daemon/wpa, ap/   network features: unchanged
                 ▲
        daemon/hw/mt_dev.h                   the contract (30 functions)
                 ▲
        backends/<name>.mk                   one adapter: USB, firmware, radio
```

Everything above the contract — the 802.11 stack, WPA2/CCMP, the interfaces
(`feth`, `utun`), DHCP, NAT, the menu bar app, the scan window — is shared. A
new key therefore means **one backend**, not a new program:

```sh
cp backends/mt7612u.mk backends/my-key.mk   # object list, libraries
# implement daemon/hw/mt_dev.h for the new chip
make BACKEND=my-key lib netlib daemon
BACKEND=my-key ap/build.sh
```

What helps when writing that backend: the Linux `mt76` sources (this repository
is built on them), the vendor's datasheet or register map, a USB capture of a
working driver, and the vendor `.inf` file (hardware IDs, firmware names,
GPIO/EEPROM settings). A **signed Windows driver is not usable as a binary**:
different format (`.sys` vs `.dylib`), different kernel model and different
signature authority. It is only useful as documentation, and its licence
usually forbids redistribution.

`make backends` lists the backends present. The next step is a **droppable
driver**: each backend built as a `.dylib` and loaded at run time from a
`drivers/` folder, so adding an adapter means copying one file
(see [docs/04-pilotes-et-multi-cles.md](docs/04-pilotes-et-multi-cles.md); the
ABI and the loadable library exist, the loader is not wired into the daemon
yet).

## Build and run

Apple silicon, Xcode, Homebrew `openssl@3`. No spaces in the path.

```sh
make              # upstream driver and objects
ap/build.sh       # hostapd with the access point driver
sudo ap/start.sh  # Ctrl-C stops and restores the network settings
sudo ap/reset.sh  # after a crash: removes NAT, forwarding, feth and the settings
```

The first start writes `build/ap/ap.conf` with network `A6210-AP` and a random
password (`/Applications` menu and `ap/reset.sh` act on the same file). Set `COUNTRY=xx` on that first start for your regulatory domain, and
use only channels allowed where you are.

## Limitations

- No scan for neighbouring networks before using 80 MHz in access point mode.
- Group traffic is copied, encrypted, to every client: with many clients, a
  group-key multicast path would be cheaper.
- The TIM bitmap announces a single association ID, so buffered frames for
  sleeping clients beyond the first are delivered late.
- Many simultaneous clients and receive aggregation are untested under load.
- In card mode, receive speed is far below the Mac's own Wi-Fi.
- `start.sh` runs a binary from your own folder as root: development only.
- The client can reach services listening on the Mac.

## License

GPL-3.0-or-later, as mt76-osx. Components keep their own licenses (`LICENSES/`).

## Network settings (DriverKit, experimental)

With the extension in `dext/` installed, client mode appears in Network settings
as an **Ethernet** interface (not Wi-Fi); macOS handles DHCP. Tested on one Mac
with a development-signed build: association, DHCP, ping and HTTP. The package
does not include the extension; without it, client mode uses a `utun` tunnel that
Network settings does not list. Internet Sharing is untested. An earlier
experiment caused a kernel panic: back up before installing.
