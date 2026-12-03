// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum Security: String, Sendable {
    case open = "Open"
    case wpa2 = "WPA2"
    case wpa3 = "WPA3"
    case wpa2wpa3 = "WPA2/WPA3"
    case unsupported = "Unsupported"

    public var needsPassword: Bool { self == .wpa2 || self == .wpa3 || self == .wpa2wpa3 }

    /// From the bracketed flags of a scan result.
    init(flags: String) {
        let sae = flags.contains("SAE")
        // "FT/PSK" alone would need fast-transition support.
        let psk = flags.range(of: #"[\[+-]PSK(-SHA256)?"#, options: .regularExpression) != nil
        if sae && psk {
            self = .wpa2wpa3
        } else if sae {
            self = .wpa3
        } else if psk {
            self = .wpa2
        } else if flags.contains("WPA") || flags.contains("RSN") || flags.contains("WEP") {
            self = .unsupported   // Enterprise, OWE, WEP, ...
        } else {
            self = .open
        }
    }
}

public struct Network: Identifiable, Sendable, Equatable {
    public let ssid: Data
    public let bssid: String
    public let frequency: Int
    public let signal: Int
    public let security: Security

    public var id: String { ssid.map { String(format: "%02x", $0) }.joined() + security.rawValue }
    public var name: String { String(decoding: ssid, as: UTF8.self) }
    public var band: String { frequency < 3000 ? "2.4 GHz" : "5 GHz" }

    public init(ssid: Data, bssid: String, frequency: Int, signal: Int, security: Security) {
        self.ssid = ssid
        self.bssid = bssid
        self.frequency = frequency
        self.signal = signal
        self.security = security
    }
}

/// Reverses wpa_supplicant's printf_encode() of an SSID.
public func decodeSSID(_ text: Substring) -> Data {
    var out = Data()
    var bytes = Array(text.utf8)[...]
    while let byte = bytes.popFirst() {
        guard byte == UInt8(ascii: "\\"), let next = bytes.popFirst() else {
            out.append(byte)
            continue
        }
        switch next {
        case UInt8(ascii: "n"): out.append(10)
        case UInt8(ascii: "r"): out.append(13)
        case UInt8(ascii: "t"): out.append(9)
        case UInt8(ascii: "e"): out.append(27)
        case UInt8(ascii: "x"):
            let digits = String(decoding: bytes.prefix(2), as: UTF8.self)
            if digits.count == 2, let value = UInt8(digits, radix: 16) {
                out.append(value)
                bytes = bytes.dropFirst(2)
            }
        default: out.append(next)   // backslash and quote
        }
    }
    return out
}

func keyValues(_ text: String) -> [String: String] {
    var result: [String: String] = [:]
    for line in text.split(separator: "\n") {
        guard let equals = line.firstIndex(of: "=") else { continue }
        result[String(line[..<equals])] = String(line[line.index(after: equals)...])
    }
    return result
}

public struct SavedNetwork: Sendable {
    public let id: Int
    public let ssid: Data
}

public enum DaemonLocation {
    /// Where scripts/mt76-up.sh puts the control socket, as root and not.
    public static var candidates: [String] {
        var paths: [String] = []
        if let env = ProcessInfo.processInfo.environment["MT76_CTRL"] { paths.append(env) }
        paths.append("/var/run/mt76/mt76")
        paths.append(NSHomeDirectory() + "/Library/Application Support/MT76/ctrl/mt76")
        return paths
    }

    public static func find() -> String? {
        candidates.first { FileManager.default.fileExists(atPath: $0) }
    }
}

/// The operations the command line tool and the menu bar app share.
public final class Client {
    public let path: String
    private let control: ControlSocket

    public init(path: String? = nil) throws {
        // Without a path, the first socket that answers: one left behind by
        // a daemon that ran as root must not hide one running now.
        let paths = path.map { [$0] } ??
            DaemonLocation.candidates.filter { FileManager.default.fileExists(atPath: $0) }
        var firstError: Error = ControlError("the daemon is not running")
        for (index, candidate) in paths.enumerated() {
            do {
                control = try Client.open(candidate)
                self.path = candidate
                return
            } catch {
                if index == 0 { firstError = error }
            }
        }
        throw firstError
    }

    private static func open(_ path: String) throws -> ControlSocket {
        let control = try ControlSocket(path: path)
        guard try control.request("PING", timeout: 2).hasPrefix("PONG") else {
            throw ControlError("unexpected answer from \(path)")
        }
        return control
    }

    public func status() throws -> [String: String] {
        keyValues(try control.request("STATUS"))
    }

    public func driverStatus() throws -> [String: String] {
        keyValues(try control.request("STATUS-DRIVER"))
    }

    /// Networks seen so far, strongest first, one entry per name and security.
    public func scanResults() throws -> [Network] {
        var best: [String: Network] = [:]
        for line in try control.request("SCAN_RESULTS").split(separator: "\n").dropFirst() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 5, let frequency = Int(fields[1]),
                  let signal = Int(fields[2]) else { continue }
            let ssid = decodeSSID(fields[4])
            if ssid.allSatisfy({ $0 == 0 }) { continue }
            let network = Network(ssid: ssid, bssid: String(fields[0]), frequency: frequency,
                                  signal: signal, security: Security(flags: String(fields[3])))
            if best[network.id].map({ $0.signal < signal }) ?? true {
                best[network.id] = network
            }
        }
        return best.values.sorted { $0.signal > $1.signal }
    }

    /// Scans and waits for the results.
    public func scan(timeout: TimeInterval = 15) throws -> [Network] {
        let events = try ControlSocket(path: path)
        try events.attach()
        let reply = try control.request("SCAN")
        guard reply.hasPrefix("OK") || reply.hasPrefix("FAIL-BUSY") else {
            throw ControlError("the daemon refused to scan")
        }
        let deadline = Date().addingTimeInterval(timeout)
        while deadline.timeIntervalSinceNow > 0 {
            if let event = events.nextEvent(timeout: deadline.timeIntervalSinceNow),
               event.hasPrefix("CTRL-EVENT-SCAN-RESULTS") {
                break
            }
        }
        _ = try? events.request("DETACH", timeout: 1)
        return try scanResults()
    }

    /// On 2.4 GHz, moves to the strongest 5 GHz access point of the same network
    /// if it is heard well enough. Nothing is saved or restricted: the daemon
    /// stays free to come back.
    public func preferFiveGHz(minimumSignal: Int = -70) throws -> Bool {
        let now = try status()
        guard now["wpa_state"] == "COMPLETED", let name = now["ssid"],
              let frequency = Int(now["freq"] ?? ""), frequency < 3000 else { return false }
        var best: (bssid: String, signal: Int)?
        for line in try control.request("SCAN_RESULTS").split(separator: "\n").dropFirst() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 5, String(fields[4]) == name,
                  let f = Int(fields[1]), f > 5000,
                  let signal = Int(fields[2]), signal >= minimumSignal else { continue }
            if best.map({ $0.signal < signal }) ?? true { best = (String(fields[0]), signal) }
        }
        guard let best else { return false }
        try control.command("ROAM \(best.bssid)")
        return true
    }

    /// Restricts the current network to 5 GHz and reconnects. If that does not
    /// connect in time, both bands are allowed again and false is returned.
    public func forceFiveGHz(timeout: TimeInterval = 20) throws -> Bool {
        let now = try status()
        guard now["wpa_state"] == "COMPLETED", let id = now["id"].flatMap({ Int($0) }) else {
            throw ControlError("not connected")
        }
        try control.command("SET_NETWORK \(id) freq_list \(Self.fiveGHz)")
        if Int(now["freq"] ?? "").map({ $0 > 5000 }) == true { return true }
        try control.command("REASSOCIATE")
        let deadline = Date().addingTimeInterval(timeout)
        while deadline.timeIntervalSinceNow > 0 {
            Thread.sleep(forTimeInterval: 1)
            let state = try status()
            if state["wpa_state"] == "COMPLETED", let f = Int(state["freq"] ?? ""), f > 5000 { return true }
        }
        try allowBothBands()
        try control.command("REASSOCIATE")
        return false
    }

    /// Undoes forceFiveGHz on every saved network.
    public func allowBothBands() throws {
        let all = "2412 2417 2422 2427 2432 2437 2442 2447 2452 2457 2462 2467 2472 " + Self.fiveGHz
        for network in try savedNetworks() {
            try control.command("SET_NETWORK \(network.id) freq_list \(all)")
        }
    }

    private static let fiveGHz = "5180 5200 5220 5240 5260 5280 5300 5320 5500 5520 5540 5560 "
        + "5580 5600 5620 5640 5660 5680 5700 5720 5745 5765 5785 5805 5825"

    public func savedNetworks() throws -> [SavedNetwork] {
        try control.request("LIST_NETWORKS").split(separator: "\n").dropFirst().compactMap {
            let fields = $0.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2, let id = Int(fields[0]) else { return nil }
            return SavedNetwork(id: id, ssid: decodeSSID(fields[1]))
        }
    }

    public func forget(ssid: Data) throws -> Bool {
        let matching = try savedNetworks().filter { $0.ssid == ssid }
        for network in matching {
            try control.command("REMOVE_NETWORK \(network.id)")
        }
        if !matching.isEmpty { _ = try? control.request("SAVE_CONFIG") }
        return !matching.isEmpty
    }

    /// Joins a saved network, keeping its stored password.
    public func select(ssid: Data, timeout: TimeInterval = 30) throws {
        guard let network = try savedNetworks().first(where: { $0.ssid == ssid }) else {
            throw ControlError("this network is not saved")
        }
        let events = try ControlSocket(path: path)
        try events.attach()
        defer {
            _ = try? events.request("DETACH", timeout: 1)
            // SELECT_NETWORK disabled the other saved networks.
            _ = try? control.request("ENABLE_NETWORK all")
        }
        try control.command("SELECT_NETWORK \(network.id)")
        let deadline = Date().addingTimeInterval(timeout)
        while deadline.timeIntervalSinceNow > 0 {
            guard let event = events.nextEvent(timeout: deadline.timeIntervalSinceNow)
            else { continue }
            if event.hasPrefix("CTRL-EVENT-CONNECTED") { return }
            if event.contains("reason=WRONG_KEY") {
                throw ControlError("wrong password (forget the network, then join again)")
            }
        }
        throw ControlError("timed out while connecting")
    }

    /// Leaves the current network and moves on to another saved one, if any.
    /// The one left stays out until it is chosen again.
    public func leave() throws {
        let current = try status()["id"].flatMap { Int($0) }
        let others = try savedNetworks().contains { $0.id != current }
        try disconnect()
        guard let current, others else { return }
        try control.command("DISABLE_NETWORK \(current)")
        try reconnect()
    }

    public func disconnect() throws { try control.command("DISCONNECT") }

    public func reconnect() throws { try control.command("RECONNECT") }

    public func stopDaemon() throws { try control.command("TERMINATE") }

    private func configure(_ id: Int, ssid: Data, password: String?,
                           security: Security, hidden: Bool) throws {
        func set(_ field: String, _ value: String) throws {
            try control.command("SET_NETWORK \(id) \(field) \(value)")
        }
        try set("ssid", ssid.map { String(format: "%02x", $0) }.joined())
        if hidden { try set("scan_ssid", "1") }
        if security == .open {
            try set("key_mgmt", "NONE")
            return
        }
        guard let password else { throw ControlError("this network needs a password") }
        let isRawKey = password.count == 64 && password.allSatisfy(\.isHexDigit)
        if !isRawKey {
            guard (8...63).contains(password.utf8.count) else {
                throw ControlError("a Wi-Fi password has 8 to 63 characters")
            }
        }
        guard !password.contains(where: \.isNewline) else {
            throw ControlError("the password contains a line break")
        }
        switch security {
        case .wpa3:
            try set("key_mgmt", "SAE")
            try set("ieee80211w", "2")
        case .wpa2wpa3:
            try set("key_mgmt", "SAE WPA-PSK-SHA256 WPA-PSK")
            try set("ieee80211w", "1")
        default:
            try set("key_mgmt", "WPA-PSK-SHA256 WPA-PSK")
            try set("ieee80211w", "1")
        }
        try set("proto", "RSN WPA")
        try set("pairwise", "CCMP")
        try set("psk", isRawKey ? password : "\"\(password)\"")
    }

    /// Saves a network for later, without leaving the current one.
    public func add(ssid: Data, password: String, security: Security) throws {
        guard try !savedNetworks().contains(where: { $0.ssid == ssid }) else { return }
        guard let id = Int(try control.request("ADD_NETWORK")
            .trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ControlError("the daemon cannot add a network")
        }
        var keep = false
        defer { if !keep { _ = try? control.request("REMOVE_NETWORK \(id)") } }
        try configure(id, ssid: ssid, password: password, security: security, hidden: false)
        try control.command("ENABLE_NETWORK \(id)")
        _ = try? control.request("SAVE_CONFIG")
        keep = true
    }

    /// Joins a network and waits until it works or clearly will not. The
    /// network is saved only if the connection succeeds.
    public func connect(ssid: Data, password: String?, security: Security,
                        hidden: Bool = false, timeout: TimeInterval = 30,
                        progress: (String) -> Void = { _ in }) throws {
        guard security != .unsupported else {
            throw ControlError("this kind of network security is not supported")
        }
        guard (1...32).contains(ssid.count) else {
            throw ControlError("a network name has 1 to 32 bytes")
        }
        _ = try forget(ssid: ssid)
        guard let id = Int(try control.request("ADD_NETWORK")
            .trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ControlError("the daemon cannot add a network")
        }
        var keep = false
        defer {
            if !keep { _ = try? control.request("REMOVE_NETWORK \(id)") }
            // SELECT_NETWORK disabled the other saved networks.
            _ = try? control.request("ENABLE_NETWORK all")
        }
        // Accept both ways of deriving the SAE password element.
        try control.command("SET sae_pwe 2")
        try configure(id, ssid: ssid, password: password, security: security, hidden: hidden)

        let events = try ControlSocket(path: path)
        try events.attach()
        defer { _ = try? events.request("DETACH", timeout: 1) }
        try control.command("SELECT_NETWORK \(id)")

        let deadline = Date().addingTimeInterval(timeout)
        var rejections = 0
        while deadline.timeIntervalSinceNow > 0 {
            guard let event = events.nextEvent(timeout: deadline.timeIntervalSinceNow)
            else { continue }
            if event.hasPrefix("CTRL-EVENT-CONNECTED") {
                keep = true
                _ = try control.request("ENABLE_NETWORK all")
                _ = try? control.request("SAVE_CONFIG")
                return
            }
            if event.contains("reason=WRONG_KEY") {
                throw ControlError("wrong password")
            }
            // SAE verifies the password in its second exchange.
            if event.hasPrefix("CTRL-EVENT-AUTH-REJECT")
                && event.contains("auth_type=3 auth_transaction=2") {
                throw ControlError("wrong password")
            }
            if event.hasPrefix("CTRL-EVENT-ASSOC-REJECT")
                || event.hasPrefix("CTRL-EVENT-AUTH-REJECT") {
                rejections += 1
                if rejections >= 3 {
                    throw ControlError("the access point rejected the connection"
                        + (security == .open ? "" : " (check the password)"))
                }
                progress("rejected, trying again")
            }
            if event.hasPrefix("CTRL-EVENT-NETWORK-NOT-FOUND") {
                progress("looking for the network")
            }
        }
        throw ControlError("timed out while connecting")
    }
}
