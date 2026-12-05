// SPDX-License-Identifier: GPL-3.0-or-later
// The dashboard window: a big switch, the settings and the connected clients.
// The menu bar keeps only the essentials and opens this window.
import SwiftUI
import Combine
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

struct Station: Identifiable {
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
    @Published var clients: [Station] = []
    @Published var busy = false
    @Published var message: String?
    @Published var mode = (UserDefaults.standard.object(forKey: "mode") == nil)
        ? 1 : UserDefaults.standard.integer(forKey: "mode")	/* 0: AP, 1: card */
    @Published var clientRunning = false
    @Published var networks: [Network] = []
    @Published var savedSSIDs: Set<Data> = []
    @Published var connectedSSID: Data?
    /// 1 to 5 while connected, 0 otherwise.
    @Published var bars = 0
    /// Wi-Fi keys plugged in, and whether the Mac's Internet comes by cable.
    @Published var keys = 0
    @Published var wired = false
    @Published var connectingSSID: Data?
    /// The network whose password field is open.
    @Published var joinTarget: Network.ID?
    @Published var joinPassword = ""
    private var lastLink: String?
    private var lastRoam = Date.distantPast
    private var lastForce = Date.distantPast
    var menuOpen = false
    /// Joining and leaving wait for the daemon: apart from scans and commands.
    private let linkQueue = DispatchQueue(label: "a6210.link", qos: .userInitiated)
    @Published var scanning = false
    @Published var editSSID = ""
    @Published var editPassword = ""
    @Published var editBand = 5
    @Published var maxClients = "32"
    private var settingsLoaded = false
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
        reload()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.reload() }
        /* Like the macOS menu: the list stays fresh while it is open. */
        let rescan = Timer(timeInterval: 12, repeats: true) { [weak self] _ in
            /* A scan takes the radio off its channel: connected, only
               the one made when the menu opens. */
            guard let self, self.menuOpen, self.connectedSSID == nil else { return }
            self.scan()
        }
        RunLoop.main.add(rescan, forMode: .common)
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
            let editPassword = self.conf("wpa_passphrase")
            let editBand = is24 ? 2 : 5
            let limit = self.conf("max_num_sta")
            let maxClients = limit.isEmpty ? "127" : limit
            let clients = self.readClients()
            var connectedSSID: Data?
            var bars = 0
            /* 0846:9053 and 0bda:c811, by their product numbers. */
            let tree = self.run("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-w0"])
            let keys = ["\"idProduct\" = 36947", "\"idProduct\" = 51217"]
                .reduce(0) { $0 + tree.components(separatedBy: $1).count - 1 }
            let wired = Port.connected { self.run($0, $1) }
                .contains { $0.internet && $0.symbol == "cable.connector" && $0.name != "Network Manager" }
            var networks: [Network] = []
            var saved: Set<Data> = []
            if clientRunning, let daemon = try? Client() {
                if let status = try? daemon.status(), status["wpa_state"] == "COMPLETED" {
                    connectedSSID = status["ssid"].map { decodeSSID($0[...]) }
                }
                if connectedSSID != nil,
                   let dbm = (try? daemon.driverStatus())?["signal"].flatMap({ Int($0) }), dbm < 0 {
                    bars = dbm >= -55 ? 5 : dbm >= -62 ? 4 : dbm >= -70 ? 3 : dbm >= -78 ? 2 : 1
                }
                networks = (try? daemon.scanResults()) ?? []
                saved = Set(((try? daemon.savedNetworks()) ?? []).map(\.ssid))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = running
                self.clientRunning = clientRunning
                self.plugged = plugged
                self.ssid = ssid
                self.band = band
                self.channel = channel
                if !self.settingsLoaded {
                    self.settingsLoaded = true
                    self.editSSID = ssid
                    self.editPassword = editPassword
                    self.editBand = editBand
                    self.maxClients = maxClients
                }
                self.clients = clients
                self.connectedSSID = connectedSSID
                self.bars = bars
                self.keys = keys
                self.wired = wired
                self.networks = networks
                self.savedSSIDs = saved
                self.preferFiveGHz()
                self.journal(clientRunning: clientRunning, running: running, ssid: connectedSSID)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }

    /// At most every five minutes, so that a poor 5 GHz link is not retried
    /// over and over.
    private func preferFiveGHz() {
        if UserDefaults.standard.bool(forKey: "force5GHz") {
            applyForceFiveGHz()
            return
        }
        guard clientRunning, connectedSSID != nil, connectingSSID == nil, !busy,
              UserDefaults.standard.object(forKey: "prefer5GHz") as? Bool ?? true,
              Date().timeIntervalSince(lastRoam) > 300 else { return }
        linkQueue.async { [weak self] in
            guard (try? Client().preferFiveGHz()) == true else { return }
            DispatchQueue.main.async { self?.lastRoam = Date() }
        }
    }

    /// Forced mode: the card must not stay on 2.4 GHz. Given up, and said so,
    /// when 5 GHz cannot be joined, so that the connection is not lost.
    func applyForceFiveGHz() {
        guard clientRunning, connectedSSID != nil, connectingSSID == nil, !busy,
              Date().timeIntervalSince(lastForce) > 30 else { return }
        lastForce = Date()
        linkQueue.async { [weak self] in
            guard let joined = try? Client().forceFiveGHz(), !joined else { return }
            DispatchQueue.main.async {
                UserDefaults.standard.set(false, forKey: "force5GHz")
                self?.message = "5 GHz inaccessible : retour automatique aux deux bandes."
            }
        }
    }

    func setForceFiveGHz(_ on: Bool) {
        message = nil
        if on {
            lastForce = .distantPast
            applyForceFiveGHz()
        } else {
            linkQueue.async { try? Client().allowBothBands() }
        }
    }

    static let journalURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/A6210.log")

    /// One line per change of state, kept across restarts; on a loss, the end
    /// of the daemon's log, which the next start overwrites.
    private func journal(clientRunning: Bool, running: Bool, ssid: Data?) {
        let link = running ? "point d'accès actif" : !clientRunning ? "carte arrêtée"
            : ssid.map { "connecté à " + String(decoding: $0, as: UTF8.self) } ?? "non connecté"
        guard link != lastLink else { return }
        var entry = "\(Date().formatted(.iso8601)) \(link)\n"
        if lastLink?.hasPrefix("connecté") == true,
           let log = try? String(contentsOfFile: "/var/log/a6210-card.log", encoding: .utf8) {
            entry += log.split(separator: "\n").suffix(8).map { "    \($0)\n" }.joined()
        }
        lastLink = link
        let old = (try? String(contentsOf: Self.journalURL, encoding: .utf8)) ?? ""
        try? String((old + entry).suffix(60_000)).write(to: Self.journalURL, atomically: true, encoding: .utf8)
    }

    /// Changes mode; what was on is started again in the other one.
    func switchMode() {
        let wasOn = mode == 1 ? clientRunning : running
        mode = mode == 1 ? 0 : 1
        message = nil
        guard wasOn else { return }
        mode == 1 ? startClient() : start()
    }

    func readClients() -> [Station] {
        let candidates = [root + "/build/ap/status", helper + "/build/ap/status"]
        let newest = candidates.compactMap { path -> (Date, String)? in
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            return (date, text)
        }.max { $0.0 < $1.0 }
        guard let text = newest?.1 else { return [] }
        var out: [Station] = []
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
            if !mac.isEmpty { out.append(Station(mac: mac, signal: signal, mcs: mcs, ip: ip, ps: ps)) }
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

    /// Push-button mode stays open for the two minutes the standard sets.
    @Published var wpsEnd = Date.distantPast

    func startWPS() {
        send("wps")
        wpsEnd = Date().addingTimeInterval(120)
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
        message = nil
        reload()
    }

    /// The installed root service knows the "card" action from 0.2.0 onwards.
    var helperSupportsCard: Bool {
        ((try? String(contentsOfFile: helper + "/ctl", encoding: .utf8)) ?? "").contains("card)")
    }

    func startClient() {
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
            _ = admin("/usr/bin/pkill -x hostapd; sleep 1; '\(root)/scripts/mt76-up.sh' --netif dext > /var/log/mt76-client.log 2>&1 < /dev/null &")
        }
        awaitClient(remaining: 20)
    }

    /// Looks every second; switching from the access point takes a while.
    private func awaitClient(remaining: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.runOnBackground({ $0.run("/usr/bin/pgrep", ["-x", "mt76wland"]) }) { [weak self] pid in
                guard let self else { return }
                /* The first seconds may still see the daemon that is being replaced. */
                if !pid.isEmpty && remaining <= 17 {
                    self.busy = false
                    self.reload()
                } else if remaining > 0 {
                    self.awaitClient(remaining: remaining - 1)
                } else {
                    self.busy = false
                    self.message = "La carte n'a pas démarré. Débranche puis rebranche la clé."
                    self.reload()
                }
            }
        }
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

    // MARK: - networks

    func scan() {
        guard clientRunning, !busy, !scanning, connectingSSID == nil else { return }
        scanning = true
        runOnBackground({ _ in
            do {
                _ = try Client().scan()
                return ""
            } catch {
                return "\(error)"
            }
        }) { [weak self] failure in
            guard let self else { return }
            self.scanning = false
            /* While the daemon is being replaced (a change of mode) its socket
               answers nothing; the next refresh brings the list. */
            if !failure.isEmpty && !failure.contains("daemon") { self.message = "Recherche impossible : " + failure }
            self.reload()
        }
    }

    /// A click on a row; on the current network it disconnects.
    func choose(_ network: Network) {
        guard connectingSSID == nil else { return }
        message = nil
        joinPassword = ""
        if network.ssid == connectedSSID {
            joinTarget = nil
            disconnect()
        } else if savedSSIDs.contains(network.ssid) || !network.security.needsPassword {
            join(network, password: nil)
        } else if macNetworks.contains(network.name) && !refused.contains(network.name) {
            importFromMac(network.name, then: network)
        } else {
            joinTarget = joinTarget == network.id ? nil : network.id
        }
    }

    func disconnect() {
        connectedSSID = nil
        link(nil) { try $0.leave() }
    }

    /// Without a password, a saved network is used as it is.
    func join(_ network: Network, password: String?) {
        joinTarget = nil
        joinPassword = ""
        connectedSSID = nil
        let saved = savedSSIDs.contains(network.ssid) && password == nil
        link(network.ssid) { daemon in
            if saved {
                try daemon.select(ssid: network.ssid)
            } else {
                try daemon.connect(ssid: network.ssid, password: password, security: network.security)
            }
        }
    }

    /// The names macOS remembers for its own Wi-Fi.
    @Published var macNetworks: [String] = []
    /// Not copied (refused or missing): the next click asks to type it.
    private var refused: Set<String> = []

    func loadMacNetworks() {
        runOnBackground({ model in
            let ports = model.run("/usr/sbin/networksetup", ["-listallhardwareports"])
                .components(separatedBy: "\n")
            guard let i = ports.firstIndex(of: "Hardware Port: Wi-Fi"), i + 1 < ports.count,
                  let device = ports[i + 1].split(separator: " ").last else { return "" }
            return model.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", String(device)])
        }) { [weak self] out in
            self?.macNetworks = out.components(separatedBy: "\n").dropFirst()
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// Copies one password from the Mac's keychain; macOS asks the user to
    /// allow it. The password only goes to the card's saved networks.
    func importFromMac(_ name: String, then network: Network) {
        let ssid = Data(name.utf8)
        let security = network.security
        message = nil
        linkQueue.async { [weak self] in
            guard let self else { return }
            let password = self.run("/usr/bin/security", ["find-generic-password",
                "-D", "AirPort network password", "-a", name, "-w", "/Library/Keychains/System.keychain"])
            var result: String?
            if password.isEmpty {
                result = "Rien d'importé : accès refusé, ou pas de mot de passe pour « \(name) » dans le trousseau."
            } else {
                do { try Client().add(ssid: ssid, password: password, security: security) }
                catch { result = "Échec : \(error)" }
            }
            DispatchQueue.main.async {
                if let result {
                    self.refused.insert(name)
                    self.joinTarget = network.id
                    self.message = result
                } else {
                    self.savedSSIDs.insert(ssid)
                    self.join(network, password: nil)
                }
            }
        }
    }

    func forget(_ ssid: Data) {
        link(nil) { _ = try $0.forget(ssid: ssid) }
    }

    private func link(_ joining: Data?, _ work: @escaping (Client) throws -> Void) {
        connectingSSID = joining
        message = nil
        linkQueue.async { [weak self] in
            var failure: String?
            do {
                try work(try Client())
            } catch {
                failure = "\(error)"
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.connectingSSID = nil
                self.message = failure.map { "Échec : " + $0 }
                self.reload()
            }
        }
    }
}

struct Dashboard: View {
    @ObservedObject var model: DashboardModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showOtherNetworks") private var showOthers = false
    @State private var listHeight: CGFloat = 60

    private var active: Bool { model.mode == 1 ? model.clientRunning : model.running }

    private var power: Binding<Bool> {
        Binding(get: { active }, set: { on in
            if model.mode == 1 { on ? model.startClient() : model.stopClient() }
            else { on ? model.start() : model.stop() }
        })
    }

    private func modeButton(_ title: String, mode: Int) -> some View {
        let selected = model.mode == mode
        return Button {
            if !selected { withAnimation(.smooth(duration: 0.25)) { model.switchMode() } }
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(selected ? Color.accentColor : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 2) {
                    modeButton("Wi-Fi", mode: 1)
                    modeButton("Point d'accès", mode: 0)
                }
                .padding(2)
                .background(Color.primary.opacity(0.08), in: Capsule())
                .disabled(model.busy)
                Spacer()
                if model.busy || model.scanning { ProgressView().controlSize(.small) }
                Toggle("", isOn: power)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(model.busy || (!model.plugged && !active))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider().padding(.horizontal, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !model.plugged {
                        note("Clé absente")
                    } else if model.mode == 0 {
                        note(model.running ? "\(model.ssid) · \(model.band) · \(model.clients.count) appareil(s)"
                             : "Point d'accès arrêté")
                    } else if model.clientRunning {
                        networkList
                    } else {
                        note("Wi-Fi désactivé")
                    }
                    if let message = model.message { note(message) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    withAnimation(.smooth(duration: 0.3)) { listHeight = height }
                }
            }
            /* As tall as its content, like the macOS menu; beyond that it scrolls.
               An explicit height: a ScrollView alone collapses in this window. */
            .frame(height: min(max(listHeight, 40), 360))
            .scrollBounceBehavior(.basedOnSize)
            Divider().padding(.horizontal, 14)
            PhoneRow()
            Divider().padding(.horizontal, 14)
            VStack(spacing: 0) {
                MenuRow(action: {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }) {
                    Text("Réglages avancés…")
                    Spacer()
                }
                MenuRow(action: openSettings) {
                    Text("Réglages Réseau…")
                    Spacer()
                }
                MenuRow(action: { NSApplication.shared.terminate(nil) }) {
                    Text("Quitter")
                    Spacer()
                }
                .keyboardShortcut("q")
            }
            .padding(6)
        }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: model.mode) { _, new in UserDefaults.standard.set(new, forKey: "mode") }
        .onAppear { opened() }
        .onDisappear { model.menuOpen = false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in opened() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in model.menuOpen = false }
    }

    private func opened() {
        model.loadMacNetworks()
        model.menuOpen = true
        model.reload()
        model.scan()
    }

    private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 6)
    }

    @ViewBuilder private var networkList: some View {
        let current = model.connectingSSID ?? model.connectedSSID
        let known = model.networks
            .filter { $0.ssid == current || model.savedSSIDs.contains($0.ssid) }
            .sorted { ($0.ssid == current ? 0 : 1, -$0.signal) < ($1.ssid == current ? 0 : 1, -$1.signal) }
        let others = model.networks.filter { network in !known.contains { $0.id == network.id } }
        if !known.isEmpty {
            section("Réseaux connus")
            ForEach(known) { row($0) }
        }
        MenuRow(action: { withAnimation(.smooth(duration: 0.3)) { showOthers.toggle() } }) {
            Text("Autres réseaux").font(.subheadline.weight(.semibold))
            Spacer()
            Image(systemName: "chevron.right").font(.caption)
                .rotationEffect(.degrees(showOthers ? 90 : 0))
        }
        .foregroundStyle(.secondary)
        if showOthers {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(others) { row($0) }
                if others.isEmpty { note(model.scanning ? "Recherche…" : "Aucun autre réseau") }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
            .clipped()
        }
    }

    @ViewBuilder private func row(_ network: Network) -> some View {
        /* By name: the card may roam to another access point of the same network. */
        let connected = network.ssid == model.connectedSSID
        MenuRow(action: { model.choose(network) }) {
            ZStack {
                Circle().fill(connected ? Color.accentColor : Color.primary.opacity(0.1))
                if network.ssid == model.connectingSSID {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "wifi", variableValue: min(1, max(0.2, Double(network.signal + 90) / 40)))
                        .foregroundStyle(connected ? Color.white : Color.primary)
                }
            }
            .frame(width: 26, height: 26)
            Text(network.name).lineLimit(1)
            Spacer()
            if network.security != .open {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(network.security == .unsupported || model.connectingSSID != nil)
        .help(connected ? "Cliquer pour se déconnecter" : "\(network.band), \(network.signal) dBm")
        .contextMenu {
            if connected { Button("Se déconnecter") { model.disconnect() } }
            if model.savedSSIDs.contains(network.ssid) {
                Button("Oublier ce réseau") { model.forget(network.ssid) }
            }
        }
        if model.joinTarget == network.id {
            HStack {
                PasswordField(title: "Mot de passe", text: $model.joinPassword)
                    .onSubmit { submit(network) }
                Button("Se connecter") { submit(network) }
                    .disabled(model.joinPassword.count < 8)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
    }

    private func submit(_ network: Network) {
        guard model.joinPassword.count >= 8 else { return }
        model.join(network, password: model.joinPassword)
    }
}

/// A full-width row that lights up under the pointer, like a menu item.
struct MenuRow<Content: View>: View {
    var action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { content }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(Color.primary.opacity(hovering && enabled ? 0.1 : 0)))
        .onHover { hovering = $0 }
    }
}

struct PasswordField: View {
    var title: String
    @Binding var text: String
    @State private var shown = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            if shown { TextField(title, text: $text) } else { SecureField(title, text: $text) }
            /* The eye appears under the pointer, and stays while the text is visible. */
            Button { shown.toggle() } label: {
                Image(systemName: shown ? "eye.slash" : "eye").frame(width: 20)
            }
            .buttonStyle(.borderless)
            .opacity(hovering || shown ? 1 : 0)
            .help(shown ? "Masquer le mot de passe" : "Afficher le mot de passe")
        }
        .onHover { hovering = $0 }
    }
}

/// The application window: what does not belong in the menu.
struct MainWindow: View {
    @ObservedObject var model: DashboardModel
    @State private var log = ""
    @State private var summary = ""
    @State private var showPassword = false

    private func qrCode() -> NSImage? {
        func escape(_ text: String) -> String {
            text.reduce(into: "") { out, c in
                if "\\;,:\"".contains(c) { out.append("\\") }
                out.append(c)
            }
        }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("WIFI:T:WPA;S:\(escape(model.editSSID));P:\(escape(model.editPassword));;".utf8)
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: image.extent.width, height: image.extent.height))
    }

    /// Writes the code as a PNG, with the white margin scanners need.
    private func saveQRCode() {
        guard let code = qrCode() else { return }
        let margin: CGFloat = 32
        let side = Int(code.size.width + 2 * margin)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .none
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        code.draw(in: NSRect(x: margin, y: margin, width: code.size.width, height: code.size.height))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "QR \(model.editSSID.replacingOccurrences(of: "/", with: "-")).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url) } catch { model.message = error.localizedDescription }
    }

    var body: some View {
        TabView {
            saved.tabItem { Text("Réseaux enregistrés") }
            accessPoint.tabItem { Text("Point d'accès") }
            ConnectionsView(model: model).tabItem { Text("Connexions") }
            AddressingView(model: model).tabItem { Text("Avancé") }
            diagnostic.tabItem { Text("Diagnostic") }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 380)
        .onAppear { model.reload() }
    }

    private var devices: some View {
        Section("Appareils connectés (\(model.running ? model.clients.count : 0))") {
            if !model.running {
                Text("Le point d'accès est arrêté.").foregroundStyle(.secondary)
            } else if model.clients.isEmpty {
                Text("Aucun appareil connecté.").foregroundStyle(.secondary)
            }
            ForEach(model.running ? model.clients : []) { client in
                HStack {
                    VStack(alignment: .leading) {
                        Text(client.ip ?? "Adresse IP inconnue")
                        Text(client.mac).font(.caption).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                    Spacer()
                    Text("\(client.signal) dBm" + (client.ps ? " · en veille" : "")).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var saved: some View {
        if !model.clientRunning {
            Text("Active le mode carte Wi-Fi pour voir les réseaux enregistrés.").foregroundStyle(.secondary)
        } else {
            List {
                ForEach(model.savedSSIDs.sorted { $0.lexicographicallyPrecedes($1) }, id: \.self) { ssid in
                    HStack {
                        Text(String(decoding: ssid, as: UTF8.self))
                        Spacer()
                        Button("Oublier") { model.forget(ssid) }
                    }
                }
                Text("Un réseau déjà connu du Mac s'ajoute en le choisissant dans le menu.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
            }
        }
    }

    private var accessPoint: some View {
        Form {
            Section {
                Toggle("Point d'accès activé", isOn: Binding(
                    get: { model.mode == 0 && model.running },
                    set: { on in
                        if !on { model.stop() }
                        else if model.mode == 1 && model.clientRunning { model.switchMode() }
                        else { model.mode = 0; model.start() }
                    }))
                    .toggleStyle(.switch)
                    .disabled(model.busy || (!model.plugged && !model.running))
                if model.busy { ProgressView().controlSize(.small) }
            }
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = Int(model.wpsEnd.timeIntervalSince(context.date).rounded(.up))
                    Button { model.startWPS() } label: {
                        HStack {
                            Text(left > 0 ? "WPS en cours : appuie sur WPS sur l'appareil" : "Connecter un appareil par WPS")
                            Spacer()
                            if left > 0 { Text(String(format: "%d:%02d", left / 60, left % 60)).monospacedDigit() }
                            Image(systemName: "dot.radiowaves.left.and.right")
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.running || !model.helped || left > 0)
                }
            } footer: {
                Text(model.running ? "Ouvre le réseau aux nouveaux appareils pendant 2 minutes."
                     : "Démarre le point d'accès pour utiliser le WPS.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                TextField("Nom du réseau", text: $model.editSSID)
                LabeledContent("Mot de passe") {
                    if showPassword {
                        HStack {
                            TextField("", text: $model.editPassword).labelsHidden()
                            Button { showPassword = false } label: { Image(systemName: "eye.slash") }
                                .buttonStyle(.borderless)
                                .help("Masquer")
                        }
                    } else {
                        Button { showPassword = true } label: {
                            Text(String(repeating: "•", count: max(8, model.editPassword.count)))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Cliquer pour afficher et modifier")
                    }
                }
                Picker("Bande", selection: $model.editBand) {
                    Text("2,4 GHz").tag(2)
                    Text("5 GHz").tag(5)
                }
                .pickerStyle(.segmented)
                LabeledContent("Appareils autorisés : \(model.maxClients)") {
                    Slider(value: Binding(get: { Double(model.maxClients) ?? 127 },
                                          set: { model.maxClients = String(Int($0.rounded())) }),
                           in: 1...127)
                }
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("Enregistré automatiquement, appliqué au prochain démarrage du point d'accès.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                /* The whole line is the button. */
                Button {
                    if let code = qrCode() { QRPreview.show(code, network: model.editSSID) }
                } label: {
                    HStack {
                        Text("QR code du réseau")
                        Spacer()
                        Image(systemName: "qrcode")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    saveQRCode()
                } label: {
                    HStack {
                        Text("Télécharger le QR code")
                        Spacer()
                        Image(systemName: "square.and.arrow.down")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            devices
        }
        .formStyle(.grouped)
        .onChange(of: model.mode) { _, new in UserDefaults.standard.set(new, forKey: "mode") }
        /* Saved as soon as something changes; an incomplete entry only shows why. */
        .onChange(of: [model.editSSID, model.editPassword, String(model.editBand), model.maxClients]) {
            model.saveSettings()
        }
    }

    private var diagnostic: some View {
        VStack(alignment: .leading) {
            Text(summary).font(.callout.monospaced()).textSelection(.enabled)
            Divider()
            Text("Historique des connexions").font(.headline)
            ScrollView {
                Text(log.isEmpty ? "Journal vide" : log)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            Button("Actualiser") { readLog() }
        }
        .onAppear { readLog() }
    }

    private func readLog() {
        log = (try? String(contentsOf: DashboardModel.journalURL, encoding: .utf8)) ?? ""
        model.runOnBackground({ model in
            var lines = ["Clé détectée : \(model.plugged ? "oui" : "non")",
                         "Mode carte : \(model.clientRunning ? "actif" : "arrêté")",
                         "Point d'accès : \(model.running ? "actif" : "arrêté")"]
            if model.clientRunning, let daemon = try? Client() {
                let status = (try? daemon.status()) ?? [:]
                let driver = (try? daemon.driverStatus()) ?? [:]
                lines.append("Réseau : \(status["ssid"] ?? "—")  (\(driver["freq"] ?? "?") MHz, \(driver["width"] ?? "?") MHz de large)")
                lines.append("Signal : \(driver["signal"] ?? "?") dBm   Envoi : \((Int(driver["tx_kbps"] ?? "") ?? 0) / 1000) Mbit/s")
                lines.append("Interface : \(driver["ifname"] ?? "—")   Adresse MAC : \(status["address"] ?? "—")")
            }
            lines.append(model.run("/usr/sbin/networksetup", ["-getinfo", AddressingView.service]))
            return lines.joined(separator: "\n")
        }) { summary = $0 }
    }
}

/// IP addressing of the card's network service, as in System Settings.
struct AddressingView: View {
    static let service = "Network Manager"
    @ObservedObject var model: DashboardModel
    @State private var manual = false
    @State private var address = ""
    @State private var mask = "255.255.255.0"
    @State private var router = ""
    @State private var dns = ""
    @State private var result = ""
    /// Every adapter seen so far (USB id -> name), plugged in or not.
    @State private var known = UserDefaults.standard.dictionary(forKey: "knownAdapters") as? [String: String] ?? [:]
    @State private var plugged: Set<String> = []
    /// Imported driver descriptions (USB id -> driver name). Data only, never code.
    @State private var imported = UserDefaults.standard.dictionary(forKey: "importedDrivers") as? [String: String] ?? [:]
    @State private var importing = false
    @State private var importResult = ""
    @AppStorage("iconStyle") private var iconStyle = "auto"
    @AppStorage("prefer5GHz") private var prefer5GHz = true
    @AppStorage("force5GHz") private var force5GHz = false

    private struct DriverDescription: Decodable {
        let name: String
        let usb: String
        let driver: String
    }

    private func status(_ id: String) -> String {
        let driver = id == "0846:9053" ? "Pilote MediaTek intégré"
            : id == "0bda:c811" ? "Realtek : à l'essai"
            : imported[id].map { "« \($0) » importé, pas encore chargé" } ?? "Aucun pilote"
        return (plugged.contains(id) ? "Branchée" : "Déconnectée") + " · " + driver
    }

    private func remember() {
        UserDefaults.standard.set(known, forKey: "knownAdapters")
        UserDefaults.standard.set(imported, forKey: "importedDrivers")
    }

    private func importDriver(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let d = try JSONDecoder().decode(DriverDescription.self, from: Data(contentsOf: url))
            let id = d.usb.lowercased()
            guard id.range(of: "^[0-9a-f]{4}:[0-9a-f]{4}$", options: .regularExpression) != nil else {
                importResult = "Identifiant USB invalide (attendu : 0bda:c811)."
                return
            }
            known[id] = String(d.name.prefix(60))
            imported[id] = String(d.driver.prefix(40))
            remember()
            importResult = "Description importée."
        } catch {
            importResult = "Fichier illisible. Format JSON : {\"name\": …, \"usb\": \"0bda:c811\", \"driver\": …}"
        }
    }

    /// USB adapters this software knows about or that look like Wi-Fi ones.
    private func detect() {
        model.runOnBackground({ $0.run("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-w0"]) }) { out in
            let found: [(String, String)] = out.components(separatedBy: "+-o ").compactMap { block in
                func value(_ key: String) -> String? {
                    block.components(separatedBy: "\n").first { $0.contains("\"\(key)\" = ") }
                        .flatMap { $0.components(separatedBy: " = ").last }?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                }
                guard let vendor = value("idVendor").flatMap({ Int($0) }),
                      let product = value("idProduct").flatMap({ Int($0) }) else { return nil }
                let name = value("USB Product Name") ?? "Clé USB"
                let id = String(format: "%04x:%04x", vendor, product)
                let wireless = ["802.11", "wlan", "wi-fi", "wireless"].contains { name.lowercased().contains($0) }
                guard id == "0846:9053" || id == "0bda:c811" || imported[id] != nil || wireless else { return nil }
                return (id, name)
            }
            plugged = Set(found.map(\.0))
            for (id, name) in found { known[id] = name }
            remember()
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(known.keys.sorted(), id: \.self) { id in
                    HStack {
                        Image(systemName: "cable.connector")
                            .foregroundStyle(plugged.contains(id) ? Color.blue : Color.secondary)
                            .shadow(color: plugged.contains(id) ? .blue : .clear, radius: 6)
                            .shadow(color: plugged.contains(id) ? .blue.opacity(0.7) : .clear, radius: 3)
                            .frame(width: 24)
                        VStack(alignment: .leading) {
                            Text("\(known[id] ?? "Clé USB") (\(id))")
                            Text(status(id)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            known[id] = nil
                            imported[id] = nil
                            remember()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .disabled(plugged.contains(id))
                        .help(plugged.contains(id) ? "Débranche la clé pour la supprimer" : "Supprimer")
                    }
                }
                if known.isEmpty { Text("Aucune clé détectée").foregroundStyle(.secondary) }
                Button("Actualiser") { detect() }
                if !importResult.isEmpty { Text(importResult).font(.caption).foregroundStyle(.secondary) }
            } header: {
                HStack {
                    Text("Clés Wi-Fi détectées et pilotes")
                    Spacer()
                    Button("Importer un pilote…") { importing = true }
                        .controlSize(.small)
                        .help("Fichier JSON : name, usb, driver. Aucun code n'est exécuté.")
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { importDriver($0) }
            Section("Adresse IP de la carte Wi-Fi") {
                Picker("Configuration", selection: $manual) {
                    Text("Automatique (DHCP)").tag(false)
                    Text("Manuelle").tag(true)
                }
                if manual {
                    TextField("Adresse IP", text: $address)
                    TextField("Masque", text: $mask)
                    TextField("Routeur", text: $router)
                }
                TextField("Serveurs DNS (vide : automatiques)", text: $dns)
                Button("Appliquer") { apply() }
                if !result.isEmpty { Text(result).foregroundStyle(.secondary) }
            }
            MacAPSection()
            Section {
                Toggle("Préférer le 5 GHz", isOn: $prefer5GHz)
                    .disabled(force5GHz)
                Toggle("Forcer le 5 GHz", isOn: $force5GHz)
                    .onChange(of: force5GHz) { _, on in model.setForceFiveGHz(on) }
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("Préférer : quitte le 2,4 GHz si le 5 GHz est bien reçu (-70 dBm ou mieux). Forcer : 5 GHz même avec un signal faible ; retour aux deux bandes s'il est inaccessible.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Icône de la barre de menu", selection: $iconStyle) {
                    Text("Automatique").tag("auto")
                    Text("Wi-Fi, 5 niveaux").tag("fan")
                    Text("Barres").tag("bars")
                    Text("Wi-Fi dans un cercle").tag("circle")
                    Text("Câble Ethernet").tag("cable")
                }
                .pickerStyle(.menu)
            }
        }
        .formStyle(.grouped)
        .onAppear { load(); detect() }
    }

    private func load() {
        model.runOnBackground({ model in
            model.run("/usr/sbin/networksetup", ["-getinfo", Self.service]) + "\n---\n"
                + model.run("/usr/sbin/networksetup", ["-getdnsservers", Self.service])
        }) { out in
            let parts = out.components(separatedBy: "\n---\n")
            let info = parts[0].components(separatedBy: "\n")
            func value(_ key: String) -> String? {
                info.first { $0.hasPrefix(key + ": ") }.map { String($0.dropFirst(key.count + 2)) }
            }
            manual = info.first?.hasPrefix("Manual") == true
            address = value("IP address") ?? ""
            mask = value("Subnet mask") ?? "255.255.255.0"
            router = value("Router") ?? ""
            let servers = parts.count > 1 ? parts[1].split(separator: "\n").map(String.init) : []
            dns = servers.allSatisfy(isAddress) ? servers.joined(separator: " ") : ""
        }
    }

    private func isAddress(_ text: String) -> Bool {
        var buffer = in_addr()
        return inet_pton(AF_INET, text, &buffer) == 1
    }

    private func apply() {
        let servers = dns.split(whereSeparator: { " ,".contains($0) }).map(String.init)
        guard !manual || [address, mask, router].allSatisfy(isAddress), servers.allSatisfy(isAddress) else {
            result = "Adresse invalide (format attendu : 192.168.1.10)."
            return
        }
        let ip = manual ? ["-setmanual", Self.service, address, mask, router] : ["-setdhcp", Self.service]
        let names = ["-setdnsservers", Self.service] + (servers.isEmpty ? ["Empty"] : servers)
        model.runOnBackground({ model in
            /* networksetup prints only when it fails. */
            model.run("/usr/sbin/networksetup", ip) + model.run("/usr/sbin/networksetup", names)
        }) { out in
            result = out.isEmpty ? "Appliqué." : out
        }
    }
}

/// The QR code in a small card; a click, any key or clicking elsewhere closes it.
final class QRPreview: NSPanel {
    private static var current: QRPreview?

    static func show(_ code: NSImage, network: String) {
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        current?.orderOut(nil)
        let size = NSSize(width: 280, height: 320)
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
        let panel = QRPreview(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: VStack(spacing: 8) {
            Image(nsImage: code).interpolation(.none).resizable()
                .frame(width: 220, height: 220)
                .padding(10).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            Text(network).font(.headline)
            Text("Cliquer pour fermer").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .contentShape(Rectangle())
        .onTapGesture { QRPreview.dismiss() })
        current = panel
        panel.makeKeyAndOrderFront(nil)
    }

    static func dismiss() {
        current?.orderOut(nil)
        current = nil
    }

    override var canBecomeKey: Bool { true }
    override func resignKey() { super.resignKey(); Self.dismiss() }
    override func keyDown(with event: NSEvent) { Self.dismiss() }
    override func cancelOperation(_ sender: Any?) { Self.dismiss() }
}
