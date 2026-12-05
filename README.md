<img src="docs/icon.png" width="120" align="right" alt="USB Wi-Fi Network Manager">

# USB Wi-Fi Network Manager for macOS (Apple silicon)

A menu bar app that makes USB Wi-Fi adapters usable on the Mac. User space and
DriverKit only: no kernel extension, SIP stays on. Experimental.

- **Wi-Fi card**: the adapter joins a network. With the DriverKit extension it
  appears in Network settings as an Ethernet interface.
- **Access point / repeater**: the adapter shares the Mac's connection (DHCP,
  NAT, WPS, QR code). Mac Wi-Fi in, adapter out = a Wi-Fi repeater.
- **Android phone by USB cable** (experimental): macOS lacks RNDIS, which
  Samsung and many phones use for USB tethering. The app speaks it and the
  phone's Internet arrives on the "Network Manager" interface (one switch in
  the menu; needs the DriverKit extension, not at the same time as card mode).
  Tried with a Galaxy S20 FE.
- **Connections**: draw arrows between interfaces to set which one the Mac uses
  first and which one the adapter shares.
- **The Mac's own Wi-Fi broadcasts** (experimental, Advanced tab): the built-in
  Wi-Fi becomes an access point while Internet arrives through the adapter or a
  cable. The built-in chip cannot receive and broadcast at the same time, on
  any band: for a repeater, the USB adapter is needed.

## Adapters

| Adapter | Chip | USB ID | State |
|---|---|---|---|
| Netgear A6210 | MediaTek MT7612U | `0846:9053` | Card and access point modes work |
| "802.11ac NIC" | Realtek RTL8811CU | `0bda:c811` | Experiment only, no driver here |

Other MT76x2U adapters (Asus USB-AC55, Alfa AWUS036ACM, TP-Link TL-WDN6200…)
are recognised but untested. Speeds and adding an adapter (French):
[docs/06-ajouter-une-cle.md](docs/06-ajouter-une-cle.md).

## Build and install

Apple silicon, Xcode, Homebrew `openssl@3`. No spaces in the path.

```sh
make                  # driver
ap/build.sh           # hostapd with the access point driver
usbtether/build.sh    # Android USB tethering
ap/menu.sh            # builds and installs the app in /Applications
ap/update-helper.sh   # installs the root helper (asks for the Mac's password)
```

Uninstall:

```sh
sudo "/Applications/USB Wi-Fi Network Manager.app/Contents/Resources/payload/ap/uninstall.sh"
```

## Documentation (French)

- [The adapter](docs/01-la-cle.md): firmware, radio, 802.11
- [Modes and routing](docs/02-modes-et-routage.md)
- [Drivers and several adapters](docs/04-pilotes-et-multi-cles.md)
- [Adding an adapter](docs/06-ajouter-une-cle.md)

## Limitations

- In card mode, receive speed is below the Mac's own Wi-Fi.
- The access point serves up to 127 clients; heavy load is untested.
- The DriverKit extension is development-signed: not yet distributable.

## License

GPL-3.0-or-later. Based on [mt76-osx](https://github.com/mt76-osx/mt76-osx)
([README.mt76-osx.md](README.mt76-osx.md)), the Linux `mt76` driver and
[hostapd](https://w1.fi/hostapd/). Components keep their own licenses (`LICENSES/`).
