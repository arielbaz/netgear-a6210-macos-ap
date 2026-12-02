// SPDX-License-Identifier: GPL-3.0-or-later
// The dashboard window: a big switch, the settings and the connected clients.
// The menu bar keeps only the essentials and opens this window.
import SwiftUI
import Combine

struct WifiNetwork: Identifiable {
    let id = UUID()
    var ssid: String
    var bssid: String
    var signal: Int
    var secure: Bool
}

struct Reservation: Identifiable {
    let id = UUID()
    var mac: String
    var ip: String
}

struct Client: Identifiable {
    let id = UUID()
    var mac: String
    var signal: Int
    var mcs: Int
    var ip: String?
    var ps: Bool
}

final class DashboardModel: ObservableObject {
    @Published var running = false
    @Published var plugged = false
    @Published var ssid = ""
    @Published var band = "5 GHz"
    @Published var channel = "36"
    @Published var clients: [Client] = []
    @Published var busy = false
    @Published var message: String?
    @Published var mode = (UserDefaults.standard.object(forKey: "mode") == nil)
        ? 1 : UserDefaults.standard.integer(forKey: "mode")	/* 0: AP, 1: card */
    @Published var clientRunning = false
    @Published var networks: [WifiNetwork] = []
    @Published var connectedSSID = ""
    @Published var connectedBSSID = ""
    @Published var scanning = false
    @Published var utunAddr = UserDefaults.standard.string(forKey: "utunAddr") ?? "10.0.0.2"
    @Published var utunGw = UserDefaults.standard.string(forKey: "utunGw") ?? "10.0.0.1"

    @Published var editSSID = ""
    @Published var editPassword = ""
    @Published var editBand = 5
    @Published var sameSSID = false
    @Published var poolFirst = ""
    @Published var poolLast = ""
    @Published var poolLease = ""
    @Published var maxClients = "32"
    @Published var reservations: [Reservation] = []
    @Published var drivers: [String] = []
    @Published var routeDefault = UserDefaults.standard.bool(forKey: "routeDefault")
    @Published var adapters: [String] = []
    @Published var defaultIface = ""
    @Published var newMac = ""
    @Published var newIP = ""

    let root: String
    let helper = "/Library/PrivilegedHelperTools/a6210-ap"
    private let commandQueue = DispatchQueue(label: "a6210.commands", qos: .userInitiated)
    var helped: Bool { FileManager.default.isWritableFile(atPath: helper + "/inbox") }

    func ensureConf() {
        let dir = root + "/build/ap"
        let conf = dir + "/ap.conf"
        guard !FileManager.default.fileExists(atPath: conf) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let password = String((0..<16).map { _ in alphabet.randomElement()! })
        let lines = [
            "interface=mtap0", "driver=mtap", "ctrl_interface=build/ap/ctrl",
            "ssid=A6210-AP", "auth_algs=1", "wpa=2", "wpa_key_mgmt=WPA-PSK",
            "rsn_pairwise=CCMP", "ieee80211w=0",
            "wpa_passphrase=" + password,
            "hw_mode=a", "channel=36", "ieee80211n=1", "ieee80211ac=1",
            "wmm_enabled=1", "ht_capab=[HT40+][SHORT-GI-20][SHORT-GI-40]",
            "vht_capab=[SHORT-GI-80]", "vht_oper_chwidth=1",
            "vht_oper_centr_freq_seg0_idx=42",
        ]
        try? (lines.joined(separator: "\n") + "\n").write(toFile: conf, atomically: false, encoding: .utf8)
    }

    init(root: String) {
        self.root = root
        ensureConf()
        /* An empty field was saved by an earlier version and stopped the card. */
        utunAddr = Self.ipv4(utunAddr, or: "10.0.0.2")
        utunGw = Self.ipv4(utunGw, or: "10.0.0.1")
        reload()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.reload() }
        Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            guard let self, self.mode == 1, self.clientRunning, !self.scanning,
                  self.connectedSSID.isEmpty else { return }
            self.scan()
        }
        if mode == 1 { startClient() }
    }

    // MARK: - shell

    /// Runs work on the command queue, then hands the result back on the main
    /// thread. Every blocking shell command must go through here.
    func runOnBackground(_ work: @escaping (DashboardModel) -> String,
                         then: @escaping (String) -> Void) {
        commandQueue.async { [weak self] in
            guard let self else { return }
            let out = work(self)
            DispatchQueue.main.async { then(out) }
        }
    }

    @discardableResult
    func run(_ tool: String, _ args: [String] = []) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    @discardableResult
    func admin(_ command: String) -> Bool {
        let quoted = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(quoted)\" with administrator privileges")?
            .executeAndReturnError(&error)
        if let e = error {
            message = e[NSAppleScript.errorMessage] as? String
            return false
        }
        return true
    }

    // MARK: - state

    var confPath: String { root + "/build/ap/ap.conf" }

    func conf(_ key: String) -> String {
        guard let text = try? String(contentsOfFile: confPath, encoding: .utf8) else { return "" }
        for line in text.components(separatedBy: "\n") where line.hasPrefix(key + "=") {
            return String(line.dropFirst(key.count + 1))
        }
        return ""
    }

    func writeConf(_ updates: [String: String]) {
        guard var text = try? String(contentsOfFile: confPath, encoding: .utf8) else { return }
        var lines = text.components(separatedBy: "\n")
        for (key, value) in updates {
            if let i = lines.firstIndex(where: { $0.hasPrefix(key + "=") }) {
                lines[i] = key + "=" + value
            } else {
                lines.append(key + "=" + value)
            }
        }
        text = lines.joined(separator: "\n")
        try? text.write(toFile: confPath, atomically: false, encoding: .utf8)
    }

    func reload() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let running = !self.run("/usr/bin/pgrep", ["-x", "hostapd"]).isEmpty
            let clientRunning = !self.run("/usr/bin/pgrep", ["-x", "mt76wland"]).isEmpty
            let usb = self.run("/usr/sbin/ioreg", ["-p", "IOUSB", "-w0"])
            let plugged = usb.contains("A6210") || usb.contains("9053")
            let ssid = self.conf("ssid")
            let is24 = self.conf("hw_mode") == "g"
            let band = is24 ? "2,4 GHz" : "5 GHz"
            let channel = is24 ? "6" : "36"
            let sameSSID = self.confExists("clone=1")
            let editPassword = self.conf("wpa_passphrase")
            let editBand = is24 ? 2 : 5
            let poolFirst = self.dhcp("start", or: "192.168.77.10")
            let poolLast = self.dhcp("end", or: "192.168.77.136")
            let poolLease = self.dhcp("lease", or: "3600")
            let drivers = self.installedDrivers()
            let adapters = self.detectedAdapters()
            let routeOut = self.run("/sbin/route", ["-n", "get", "default"])
            let defaultIface: String
            if let line = routeOut.components(separatedBy: "\n").first(where: { $0.contains("interface:") }),
               let name = line.components(separatedBy: ":").last {
                defaultIface = name.trimmingCharacters(in: CharacterSet.whitespaces)
            } else {
                defaultIface = ""
            }
            let reservations: [Reservation] = self.dhcpFile().components(separatedBy: "\n").compactMap { line -> Reservation? in
                guard line.hasPrefix("reserve=") else { return nil }
                let rest = line.dropFirst("reserve=".count)
                let parts = rest.components(separatedBy: "=")
                return parts.count == 2 ? Reservation(mac: parts[0], ip: parts[1]) : nil
            }
            let limit = self.conf("max_num_sta")
            let maxClients = limit.isEmpty ? "127" : limit
            let clients = self.readClients()
            var connectedSSID = ""
            var connectedBSSID = ""
            if clientRunning {
                let st = self.run(self.clientCLI, ["-p", self.clientCtrl, "-i", "mt76", "status"])
                for line in st.components(separatedBy: "\n") {
                    if line.hasPrefix("ssid=") { connectedSSID = String(line.dropFirst(5)) }
                    else if line.hasPrefix("bssid=") { connectedBSSID = String(line.dropFirst(6)) }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = running
                self.clientRunning = clientRunning
                self.plugged = plugged
                self.ssid = ssid
                self.band = band
                self.channel = channel
                self.sameSSID = sameSSID
                self.editSSID = ssid
                self.editPassword = editPassword
                self.editBand = editBand
                self.poolFirst = poolFirst
                self.poolLast = poolLast
                self.poolLease = poolLease
                self.drivers = drivers
                self.adapters = adapters
                self.defaultIface = defaultIface
                self.reservations = reservations
                self.maxClients = maxClients
                self.clients = clients
                self.connectedSSID = connectedSSID
                self.connectedBSSID = connectedBSSID
            }
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }

    func confExists(_ needle: String) -> Bool {
        ((try? String(contentsOfFile: confPath, encoding: .utf8)) ?? "").contains(needle)
    }

    func dhcp(_ key: String, or fallback: String) -> String {
        let text = (try? String(contentsOfFile: root + "/build/ap/dhcp.conf", encoding: .utf8)) ?? ""
        for line in text.components(separatedBy: "\n") where line.hasPrefix(key + "=") {
            return String(line.dropFirst(key.count + 1))
        }
        return fallback
    }

    func readClients() -> [Client] {
        let candidates = [root + "/build/ap/status", helper + "/build/ap/status"]
        let newest = candidates.compactMap { path -> (Date, String)? in
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            return (date, text)
        }.max { $0.0 < $1.0 }
        guard let text = newest?.1 else { return [] }
        var out: [Client] = []
        for line in text.components(separatedBy: "\n") {
            var mac = "", signal = 0, mcs = 0, ip: String? = nil, ps = false
            for field in line.components(separatedBy: " ") {
                guard let split = field.firstIndex(of: "=") else { continue }
                let key = String(field[..<split]), value = String(field[field.index(after: split)...])
                switch key {
                case "sta", "mac": mac = value
                case "signal": signal = Int(value) ?? 0
                case "mcs": mcs = Int(value) ?? 0
                case "ip": if value != "0.0.0.0" { ip = value }
                case "ps": ps = value == "1"
                default: break
                }
            }
            if !mac.isEmpty { out.append(Client(mac: mac, signal: signal, mcs: mcs, ip: ip, ps: ps)) }
        }
        return out
    }

    // MARK: - actions

    func toggle() {
        running ? stop() : start()
        reload()
    }

    func start() {
        busy = true
        message = nil
        if confExists("clone=1") {
            // The name follows the Mac's Wi-Fi when one is available.
            if let current = currentSSID { writeConf(["ssid": current]) }
        }
        if helped {
            send("start")
        } else {
            _ = admin("'\(root)/ap/start.sh' > /var/log/a6210-ap.log 2>&1 < /dev/null &")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.busy = false
            self?.reload()
        }
    }

    var currentSSID: String? {
        let out = run("/usr/sbin/networksetup", ["-getairportnetwork", "en0"])
        guard let r = out.range(of: ": ", options: .backwards) else { return nil }
        let name = String(out[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name.hasPrefix("<redacted>") ? nil : name
    }

    func stop() {
        busy = true
        if helped { send("stop") } else { _ = admin("/usr/bin/pkill -x hostapd; sleep 1; /usr/bin/pkill -9 -x hostapd; true") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.busy = false
            self?.reload()
        }
    }

    func writeRequest(_ request: String) {
        do {
            try (request + "\n").write(toFile: helper + "/inbox/req", atomically: true, encoding: .utf8)
        } catch {
            message = error.localizedDescription
        }
    }

    func send(_ action: String) {
        var request = action + "\n"
        if action == "start" {
            request += (try? String(contentsOfFile: confPath, encoding: .utf8)) ?? ""
        }
        do {
            try request.write(toFile: helper + "/inbox/req", atomically: true, encoding: .utf8)
        } catch {
            message = error.localizedDescription
        }
    }

    func saveSettings() {
        let s = editSSID, p = editPassword
        guard (1...32).contains(s.utf8.count), (8...63).contains(p.utf8.count),
              !(s + p).contains(where: { $0.isNewline }) else {
            message = "Nom ou mot de passe invalide."
            return
        }
        guard let limit = Int(maxClients), (1...127).contains(limit) else {
            message = "Limite d'appareils invalide (1 à 127)."
            return
        }
        writeConf(["ssid": s, "wpa_passphrase": p, "hw_mode": editBand == 2 ? "g" : "a",
                   "max_num_sta": String(limit)])
        message = "Réglages enregistrés : redémarre pour les appliquer."
        reload()
    }

    func dhcpFile() -> String {
        (try? String(contentsOfFile: root + "/build/ap/dhcp.conf", encoding: .utf8)) ?? ""
    }

    func addReservation() {
        let mac = newMac.uppercased().trimmingCharacters(in: .whitespaces)
        let ip = newIP.trimmingCharacters(in: .whitespaces)
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        guard mac.filter({ $0 == ":" }).count == 5, mac.count == 17,
              octets.count == 4, octets[0] == 192, octets[1] == 168, octets[2] == 77,
              octets[3] >= 2, octets[3] <= 254 else {
            message = "MAC (AA:BB:CC:DD:EE:FF) ou adresse 192.168.77.x invalide."
            return
        }
        var lines = dhcpFile().components(separatedBy: "\n").filter { !$0.isEmpty }
        lines.append("reserve=\(mac)=\(ip)")
        try? (lines.joined(separator: "\n") + "\n").write(toFile: root + "/build/ap/dhcp.conf", atomically: false, encoding: .utf8)
        newMac = ""; newIP = ""
        message = "Réservation enregistrée : redémarre pour l'appliquer."
        reload()
    }

    func removeReservation(_ mac: String) {
        var lines = dhcpFile().components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix("reserve=\(mac)=") }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: root + "/build/ap/dhcp.conf", atomically: false, encoding: .utf8)
        reload()
    }

    func savePool() {
        let parts = { (text: String) -> [Int]? in
            let values = text.split(separator: ".").compactMap { Int($0) }
            return values.count == 4 && values.allSatisfy { (0...255).contains($0) } ? values : nil
        }
        guard let first = parts(poolFirst), let last = parts(poolLast),
              first[0] == 192, first[1] == 168, first[2] == 77,
              last[0] == 192, last[1] == 168, last[2] == 77,
              first[3] >= 2, last[3] <= 254, first[3] <= last[3], last[3] - first[3] < 127,
              let lease = Int(poolLease), lease >= 60 else {
            message = "Plage invalide (192.168.77.2 à .254, 127 adresses au plus)."
            return
        }
        var lines = ((try? String(contentsOfFile: root + "/build/ap/dhcp.conf", encoding: .utf8)) ?? "")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("start=") && !$0.hasPrefix("end=") && !$0.hasPrefix("lease=") }
        lines.removeAll { $0.isEmpty }
        lines += ["start=" + poolFirst, "end=" + poolLast, "lease=\(lease)"]
        try? (lines.joined(separator: "\n") + "\n").write(toFile: root + "/build/ap/dhcp.conf", atomically: false, encoding: .utf8)
        message = "Adressage enregistré : redémarre pour l'appliquer."
    }

    func setSameSSID(_ on: Bool) {
        sameSSID = on
        if on {
            writeConf(["clone": "1"])
            if let current = currentSSID {
                writeConf(["ssid": current])
                editSSID = current
                message = "Le répéteur prendra le nom du Wi-Fi du Mac au démarrage."
            } else {
                message = "macOS cache le nom : saisis-le dans « Nom », puis redémarre."
            }
        } else {
            if var text = try? String(contentsOfFile: confPath, encoding: .utf8) {
                text = text.components(separatedBy: "\n").filter { $0 != "clone=1" }.joined(separator: "\n")
                try? text.write(toFile: confPath, atomically: false, encoding: .utf8)
            }
            message = "Le répéteur garde son propre nom."
        }
        reload()
    }

    func resetDefaults() {
        busy = true
        if helped { send("stop") }
        _ = admin("'\(root)/ap/reset.sh' > /var/log/a6210-ap.log 2>&1")
        sameSSID = false
        message = "Réglages d'origine rétablis."
        busy = false
        reload()
    }

    /// The utun backend needs two IPv4 addresses. An empty or malformed field
    /// made the daemon exit at once (exit 64), so no interface existed and the
    /// scan had nothing to report.
    static func ipv4(_ text: String, or fallback: String) -> String {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: ".")
        guard parts.count == 4,
              parts.allSatisfy({ part in
                  guard let n = Int(part) else { return false }
                  return (0...255).contains(n) && String(n) == part
              }) else { return fallback }
        return parts.joined(separator: ".")
    }

    /// The installed root service knows the "card" action from 0.2.0 onwards.
    var helperSupportsCard: Bool {
        ((try? String(contentsOfFile: helper + "/ctl", encoding: .utf8)) ?? "").contains("card)")
    }

    func startClient() {
        let addr = Self.ipv4(utunAddr, or: "10.0.0.2")
        let gw = Self.ipv4(utunGw, or: "10.0.0.1")
        utunAddr = addr
        utunGw = gw
        UserDefaults.standard.set(addr, forKey: "utunAddr")
        UserDefaults.standard.set(gw, forKey: "utunGw")
        busy = true
        message = nil
        if helped && helperSupportsCard {
            send("stop")		/* one radio: the access point must stop */
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.send("card") }
        } else if helped {
            busy = false
            message = "Le service root est trop ancien pour le mode carte. Installe le paquet A6210-AP-0.2.0.pkg (une seule fois)."
            return
        } else {
            _ = admin("/usr/bin/pkill -x hostapd; sleep 1; MT76_UTUN_ADDR=\(addr) MT76_UTUN_GW=\(gw) '\(root)/scripts/mt76-up.sh' --netif utun > /var/log/mt76-client.log 2>&1 < /dev/null &")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            self.busy = false
            self.reload()
            if !self.clientRunning { self.showClientFailure() }
        }
    }

    /// Shows why the Wi-Fi card did not come up, instead of an empty list.
    func showClientFailure() {
        let path = helped ? "/var/log/a6210-card.log" : "/var/log/mt76-client.log"
        let log = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let tail = log.components(separatedBy: "\n").filter { !$0.isEmpty }.suffix(3)
            .joined(separator: "\n")
        message = tail.isEmpty ? "La carte n'a pas démarré." : "La carte n'a pas démarré :\n" + tail
    }

    func stopClient() {
        busy = true
        if helped {
            send("cardstop")
        } else {
            _ = admin("/usr/bin/pkill -9 -f scripts/mt76-up.sh; /usr/bin/pkill -9 -x mt76wland; true")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.busy = false
            self?.reload()
        }
    }

    var clientCLI: String {
        let helperPath = helper + "/build/mt76cli"
        if helped, FileManager.default.isExecutableFile(atPath: helperPath) { return helperPath }
        return root + "/build/mt76cli"
    }
    var clientCtrl: String { "/var/run/mt76" }

    func cli(_ args: [String]) -> String {
        run(clientCLI, ["-p", clientCtrl, "-i", "mt76"] + args)
    }

    func scan() {
        guard clientRunning else { message = "Démarre d'abord la carte."; return }
        guard FileManager.default.isExecutableFile(atPath: clientCLI) else {
            message = "L'outil de scan manque dans le service : réinstalle le paquet."
            return
        }
        scanning = true
        message = nil
        runOnBackground({ $0.cli(["scan"]) }) { [weak self] started in
            guard let self else { return }
            if started.contains("Failed to connect") || started.contains("FAIL") {
                self.scanning = false
                self.message = "La carte ne répond pas : " + started
            } else {
                self.pollScan(remaining: 14)
            }
        }
    }

    /// A full scan walks every channel: 4 s was often too short, so poll until
    /// something shows up or the budget runs out.
    func pollScan(remaining: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.runOnBackground({ $0.cli(["scan_results"]) }) { [weak self] out in
                guard let self else { return }
                let found = self.parseScan(out)
                if !found.isEmpty || remaining <= 2 {
                    self.scanning = false
                    self.networks = found.sorted { $0.signal > $1.signal }
                    if found.isEmpty { self.message = "Aucun réseau vu (carte connectée à un réseau ?)." }
                } else {
                    self.pollScan(remaining: remaining - 2)
                }
            }
        }
    }

    func parseScan(_ out: String) -> [WifiNetwork] {
        var found: [WifiNetwork] = []
        for line in out.components(separatedBy: "\n").dropFirst() {
            let parts = line.components(separatedBy: "\t")
            guard parts.count >= 5, !parts[0].isEmpty else { continue }
            let ssid = parts[4]
            if ssid.isEmpty || ssid.contains("\\x00") { continue }
            let flags = parts[3]
            found.append(WifiNetwork(ssid: ssid, bssid: parts[0],
                                     signal: Int(parts[2]) ?? 0,
                                     secure: flags.contains("WPA")))
        }
        return found
    }

    // The join dialog is a SwiftUI alert, not an AppKit one.
    @Published var joinTarget: WifiNetwork?
    @Published var joinPassword = ""

    var joinVisible: Binding<Bool> {
        Binding(get: { self.joinTarget != nil },
                set: { if !$0 { self.joinTarget = nil } })
    }

    func beginJoin(_ network: WifiNetwork) {
        joinPassword = ""
        joinTarget = network
    }

    func confirmJoin() {
        guard let network = joinTarget else { return }
        if network.secure && joinPassword.count < 8 {
            message = "Mot de passe trop court (8 caractères minimum)."
            return
        }
        joinTarget = nil
        join(network, password: network.secure ? joinPassword : "")
    }

    func cancelJoin() {
        joinTarget = nil
    }

    func join(_ network: WifiNetwork, password: String) {
        guard clientRunning else { return }
        busy = true
        runOnBackground({ model in
            let id = model.cli(["add_network"]).components(separatedBy: "\n").last ?? ""
            guard !id.isEmpty, Int(id) != nil else { return "refused" }
            _ = model.cli(["set_network", id, "ssid", "\"\(network.ssid)\""])
            if password.isEmpty {
                _ = model.cli(["set_network", id, "key_mgmt", "NONE"])
            } else {
                _ = model.cli(["set_network", id, "psk", "\"\(password)\""])
            }
            _ = model.cli(["enable_network", id])
            _ = model.cli(["select_network", id])
            return "ok"
        }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            self.message = result == "ok"
                ? "Connexion à \(network.ssid) demandée."
                : "La carte refuse un nouveau réseau."
        }
    }

    func wps() {
        if helped {
            send("wps")
        } else {
            _ = admin("'\(root)/build/ap/hostapd_cli' -p '\(root)/build/ap/ctrl' -i mtap0 wps_pbc")
        }
        message = "WPS pendant 2 minutes : lance l'appairage sur l'appareil."
    }

    /// Copies a driver library into the folder the daemon loads from.
    func importDriver() {
        let panel = NSOpenPanel()
        panel.title = "Choisir un pilote (.dylib)"
        panel.allowedContentTypes = [.init(filenameExtension: "dylib") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension == "dylib" else {
            message = "Ce n'est pas une bibliothèque .dylib."
            return
        }
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/A6210AP/drivers")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.copyItem(at: url, to: dst)
            message = "Pilote \"\(url.lastPathComponent)\" importé. Il sera chargé au prochain démarrage de la carte."
            drivers = installedDrivers()
        adapters = detectedAdapters()
        defaultIface = run("/sbin/route", ["-n", "get", "default"])
            .components(separatedBy: "\n")
            .first { $0.contains("interface:") }?
            .components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? ""
        } catch {
            message = "Import impossible : " + error.localizedDescription
        }
    }

    /// Every supported adapter on the USB bus, ready for several keys.
    func detectedAdapters() -> [String] {
        let ids: [(Int, Int, String)] = [
            (0x0846, 0x9053, "Netgear A6210"), (0x0846, 0x9014, "Netgear WNDA3100v3"),
            (0x0e8d, 0x7612, "Generic MT7612U"), (0x0e8d, 0x7632, "HC-M7662BU1"),
            (0x0b05, 0x1833, "Asus USB-AC54"), (0x0b05, 0x17eb, "Asus USB-AC55"),
            (0x0b05, 0x180b, "Asus USB-N53 B1"), (0x057c, 0x8503, "AVM FRITZ!WLAN AC860"),
            (0x7392, 0xb711, "Edimax EW-7722UAC"), (0x056e, 0x400a, "ELECOM WDC-867SU3S"),
            (0x2c4e, 0x0103, "Mercury UD13"), (0x2357, 0x0137, "TP-Link TL-WDN6200"),
        ]
        func number(_ block: String, _ key: String) -> Int? {
            for line in block.components(separatedBy: "\n") where line.contains("\"" + key + "\"") {
                let parts = line.components(separatedBy: "=")
                if parts.count == 2 {
                    return Int(parts[1].trimmingCharacters(in: .whitespaces))
                }
            }
            return nil
        }
        let out = run("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-w0"])
        var found: [String] = []
        for block in out.components(separatedBy: "+-o ") where block.contains("IOUSBHostDevice") {
            guard let vid = number(block, "idVendor"), let pid = number(block, "idProduct") else { continue }
            if let entry = ids.first(where: { $0.0 == vid && $0.1 == pid }) {
                found.append(entry.2)
            }
        }
        return found
    }

    func installedDrivers() -> [String] {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/A6210AP/drivers")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".dylib") }.sorted()
    }

    /// Where the routing helper script lives: the root service or the tree.
    var routeScript: String? {
        for base in [helper, root] {
            let path = base + "/scripts/route.sh"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    func routeStatus() {
        guard let script = routeScript else {
            message = "Le script de routage n'est pas installé (réinstalle le paquet)."
            return
        }
        message = run(script, ["status"]).prefix(600).description
    }

    func openClientLog() {
        let path = helped ? "/var/log/a6210-card.log" : "/var/log/mt76-client.log"
        NSWorkspace.shared.open([URL(fileURLWithPath: path)],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func openLog() {
        NSWorkspace.shared.open([URL(fileURLWithPath: (helped ? helper : root) + "/build/ap/ap.log")],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }
}

struct Dashboard: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: model.running ? "wifi.router.fill" : "wifi.router")
                    .font(.system(size: 34))
                    .foregroundStyle(model.running ? Color.green : Color.secondary)
                VStack(alignment: .leading) {
                    Text(model.mode == 1 ? "Carte Wi-Fi" : "Répéteur Wi-Fi").font(.title2.bold())
                    Text(model.plugged ? "Clé A6210 branchée" : "Clé A6210 absente")
                        .foregroundStyle(model.plugged ? Color.secondary : Color.red)
                    if model.mode == 1 && model.clientRunning {
                        Text("Interface utun active · \(model.networks.count) réseau(x) vus")
                            .foregroundStyle(.secondary)
                    } else if model.mode == 0 && model.running {
                        Text("\(model.ssid) · \(model.band) · canal \(model.channel) · \(model.clients.count)/\(model.maxClients) appareils")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.mode == 1 ? model.clientRunning : model.running },
                    set: { on in
                        if model.mode == 1 { on ? model.startClient() : model.stopClient() }
                        else { on ? model.start() : model.stop() }
                    }))
                    .toggleStyle(.switch)
                    .disabled(model.busy || (!model.plugged && !(model.mode == 1 ? model.clientRunning : model.running)))
            }

            Picker("", selection: $model.mode) {
                Text("Carte Wi-Fi").tag(1)
                Text("Répéteur Wi-Fi").tag(0)
            }
            .pickerStyle(.segmented)
            .onChange(of: model.mode) { _, new in
                UserDefaults.standard.set(new, forKey: "mode")
                if new == 1 { model.startClient() } else { model.stopClient() }
            }

            if model.mode == 1 {
                GroupBox("La clé comme carte réseau") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.clientRunning
                             ? (model.connectedSSID.isEmpty
                                ? "Carte active, en recherche…"
                                : "Connecté : " + model.connectedSSID + " (IP via utun)")
                             : "Carte arrêtée.")
                            .foregroundStyle(.secondary)
                        Toggle("Faire passer Internet par cette carte", isOn: Binding(
                            get: { model.routeDefault },
                            set: { on in
                                model.routeDefault = on
                                UserDefaults.standard.set(on, forKey: "routeDefault")
                                model.stopClient()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.startClient() }
                            }))
                        HStack {
                            if model.busy { ProgressView().controlSize(.small) }
                            Button("Journal") { model.openClientLog() }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            if model.mode == 1 {
                GroupBox("Réseaux à portée") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button("Rechercher") { model.scan() }
                                .disabled(!model.clientRunning || model.scanning)
                            if model.scanning { ProgressView().controlSize(.small) }
                            Spacer()
                            Text("\(model.networks.count) réseau(x)").foregroundStyle(.secondary)
                        }
                        ForEach(model.networks) { network in
                            HStack {
                                Image(systemName: network.bssid == model.connectedBSSID ? "checkmark.circle.fill" : (network.secure ? "lock.fill" : "lock.open"))
                                    .foregroundStyle(network.bssid == model.connectedBSSID ? Color.green : .secondary)
                                Text(network.ssid)
                                Spacer()
                                Text("\(network.signal) dBm").foregroundStyle(.secondary)
                                Button("Connecter") { model.beginJoin(network) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            GroupBox("Routage") {
                HStack {
                    Button("État du routage") { model.routeStatus() }
                    Spacer()
                    Text("sortie par défaut : " + (model.defaultIface.isEmpty ? "aucune" : model.defaultIface))
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            GroupBox("Clés et réseau") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.adapters.isEmpty ? "Aucune clé compatible détectée"
                         : "\(model.adapters.count) clé(s) : " + model.adapters.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                    Text("Sortie par défaut du Mac : " + (model.defaultIface.isEmpty ? "aucune" : model.defaultIface))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            if model.mode == 1 {
                GroupBox("Pilotes") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.drivers, id: \.self) { name in
                            Text(name).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Importer un pilote…") { model.importDriver() }
                            Spacer()
                            Text("dossier drivers/").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            GroupBox("Appareils connectés (\(model.clients.count))") {
                if model.clients.isEmpty {
                    Text(model.running ? "Aucun appareil" : "Répéteur arrêté")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                } else {
                    Table(model.clients) {
                        TableColumn("MAC", value: \.mac)
                        TableColumn("Signal") { Text("\($0.signal) dBm") }
                        TableColumn("MCS") { Text("\($0.mcs)") }
                        TableColumn("IP") { Text($0.ip ?? "—") }
                        TableColumn("Veille") { Text($0.ps ? "oui" : "non") }
                    }
                    .frame(minHeight: 120)
                }
            }

            DisclosureGroup("Réglages") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow { Text("Nom"); TextField("Réseau", text: $model.editSSID).frame(width: 200) }
                    GridRow { Text("Mot de passe"); TextField("8 à 63 caractères", text: $model.editPassword).frame(width: 200) }
                    GridRow {
                        Text("Bande")
                        Picker("", selection: $model.editBand) {
                            Text("2,4 GHz").tag(2)
                            Text("5 GHz").tag(5)
                        }.pickerStyle(.segmented).frame(width: 200)
                    }
                    GridRow { Spacer(); Button("Enregistrer") { model.saveSettings() } }
                }
                Divider().padding(.vertical, 6)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow { Text("Adresse IP des clients"); Text("") }
                    GridRow { Text("Première"); TextField("192.168.77.10", text: $model.poolFirst).frame(width: 160) }
                    GridRow { Text("Dernière"); TextField("192.168.77.136", text: $model.poolLast).frame(width: 160) }
                    GridRow { Text("Bail (s)"); TextField("3600", text: $model.poolLease).frame(width: 160) }
                    GridRow {
                        Text("Réservations")
                        Text("\(model.reservations.count)").foregroundStyle(.secondary)
                    }
                    ForEach(model.reservations) { reservation in
                        GridRow {
                            Text(reservation.mac + "  →  " + reservation.ip)
                            Button("Retirer") { model.removeReservation(reservation.mac) }
                        }
                    }
                    GridRow {
                        TextField("AA:BB:CC:DD:EE:FF", text: $model.newMac).frame(width: 150)
                        TextField("192.168.77.50", text: $model.newIP).frame(width: 120)
                        Button("Ajouter") { model.addReservation() }
                    }
                    GridRow { Spacer(); Button("Enregistrer l'adressage") { model.savePool() } }
                }
                Divider().padding(.vertical, 6)
                Toggle("Utiliser le même SSID que le Mac", isOn: Binding(
                    get: { model.sameSSID }, set: { model.setSameSSID($0) }))
                Button("Rétablir les réglages par défaut") { model.resetDefaults() }
                    .foregroundStyle(.red)
            }

            if let message = model.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }

            HStack {
                Button("WPS…") { model.wps() }.disabled(!model.running)
                Button("Journal") { model.openLog() }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
            }
        }
        .padding(18)
        }
        .frame(minWidth: 540, maxWidth: 740)
        .frame(minHeight: 460, maxHeight: 800)
        .alert("Mot de passe", isPresented: model.joinVisible) {
            if let network = model.joinTarget, network.secure {
                SecureField("Mot de passe (8 caractères min.)", text: $model.joinPassword)
            }
            Button("Connecter") { model.confirmJoin() }
            Button("Annuler", role: .cancel) { model.cancelJoin() }
        } message: {
            Text(model.joinTarget?.ssid ?? "")
        }
    }
}
