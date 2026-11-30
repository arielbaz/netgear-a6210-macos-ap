// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import MT76Kit

let usage = """
usage: mt76ctl [--ctrl SOCKET] COMMAND

  status                 connection and adapter state
  scan                   list the networks in range
  connect NAME           join a network (asks for the password)
      --hidden           the network does not announce its name
      --wpa3             with --hidden: the network uses WPA3 only
      --open             with --hidden: the network has no password
      --password-stdin   read the password from standard input
  disconnect             leave the network
  reconnect              rejoin a saved network
  saved                  list saved networks
  forget NAME            remove a saved network
  stop                   stop the daemon
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func pad(_ text: String, _ width: Int) -> String {
    text + String(repeating: " ", count: max(0, width - text.count))
}

/// Network names come from strangers: keep control characters off the terminal.
func printable(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map {
        CharacterSet.controlCharacters.contains($0) ? "\u{FFFD}" : $0
    }))
}

func table(_ networks: [Network]) {
    guard !networks.isEmpty else { return print("no networks found") }
    print(pad("NAME", 33) + pad("SECURITY", 13) + pad("BAND", 9) + "SIGNAL")
    for network in networks {
        print(pad(printable(network.name), 33) + pad(network.security.rawValue, 13)
              + pad(network.band, 9) + "\(network.signal) dBm")
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())
var socketPath: String?
if arguments.first == "--ctrl" {
    guard arguments.count >= 2 else { fail(usage, code: 64) }
    socketPath = arguments[1]
    arguments.removeFirst(2)
}
guard let command = arguments.first else { fail(usage, code: 64) }
arguments.removeFirst()
if ["help", "-h", "--help"].contains(command) {
    print(usage)
    exit(0)
}
let flags = Set(arguments.filter { $0.hasPrefix("--") })
let names = arguments.filter { !$0.hasPrefix("--") }

do {
    let client = try Client(path: socketPath)
    switch command {
    case "status":
        let status = try client.status()
        let driver = try client.driverStatus()
        print("state:    " + (status["wpa_state"] ?? "?"))
        if status["wpa_state"] == "COMPLETED" {
            print("network:  " + printable(status["ssid"] ?? "?"))
            print("security: " + (status["key_mgmt"] ?? "?"))
            print("channel:  \(driver["freq"] ?? "?") MHz, \(driver["width"] ?? "?") MHz wide")
            print("signal:   \(driver["signal"] ?? "?") dBm")
            print("rate:     tx \((Int(driver["tx_kbps"] ?? "") ?? 0) / 1000) Mbit/s, "
                  + "rx \((Int(driver["rx_kbps"] ?? "") ?? 0) / 1000) Mbit/s")
        }
        print("adapter:  " + (driver["adapter"] ?? "?"))
        print("address:  " + (driver["mac"] ?? "?"))
        print("traffic:  \(driver["tx_packets"] ?? "0") sent, "
              + "\(driver["rx_packets"] ?? "0") received, "
              + "\(driver["tx_failed"] ?? "0") failed")
        var backend = "network:  backend \(driver["netif"] ?? "?")"
        if let interface = driver["ifname"] { backend += ", interface \(interface)" }
        if let phase = driver["test_phase"] {
            backend += ", \(phase), ping \(driver["test_ping"] ?? "0/0")"
        }
        print(backend)
    case "scan":
        table(try client.scan())
    case "connect":
        guard names.count == 1 else { fail(usage, code: 64) }
        let ssid = Data(names[0].utf8)
        let hidden = flags.contains("--hidden")
        var security: Security
        if hidden {
            security = flags.contains("--open") ? .open
                : flags.contains("--wpa3") ? .wpa3 : .wpa2wpa3
        } else {
            var found = try client.scanResults().filter { $0.ssid == ssid }
            if found.isEmpty { found = try client.scan().filter { $0.ssid == ssid } }
            guard let network = found.first else {
                fail("no network named \(names[0]) is in range (use --hidden if it is hidden)")
            }
            security = network.security
        }
        var password: String?
        if security.needsPassword {
            if flags.contains("--password-stdin") {
                password = readLine(strippingNewline: true)
            } else {
                guard let typed = getpass("Password for \(printable(names[0])): ") else {
                    fail("no password entered")
                }
                password = String(cString: typed)
            }
        }
        print("connecting to \(printable(names[0])) (\(security.rawValue))…")
        try client.connect(ssid: ssid, password: password, security: security,
                           hidden: hidden, progress: { print($0) })
        print("connected")
    case "disconnect":
        try client.disconnect()
    case "reconnect":
        try client.reconnect()
    case "saved":
        for network in try client.savedNetworks() {
            print(printable(String(decoding: network.ssid, as: UTF8.self)))
        }
    case "forget":
        guard names.count == 1 else { fail(usage, code: 64) }
        if try !client.forget(ssid: Data(names[0].utf8)) { fail("not a saved network") }
    case "stop":
        try client.stopDaemon()
    default:
        fail(usage, code: 64)
    }
} catch {
    fail("mt76ctl: \(error)")
}
