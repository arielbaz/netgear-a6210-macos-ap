// SPDX-License-Identifier: GPL-3.0-or-later
// The dashboard window: a big switch, the settings and the connected clients.
// The menu bar keeps only the essentials and opens this window.
import SwiftUI
import Combine
import CoreImage.CIFilterBuiltins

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
    @Published var connectingSSID: Data?
    /// The network whose password field is open.
    @Published var joinTarget: Network.ID?
    @Published var joinPassword = ""
    @Published var showPassword = false
    private var lastLink: String?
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
            guard let self, self.menuOpen else { return }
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
            var networks: [Network] = []
            var saved: Set<Data> = []
            if clientRunning, let daemon = try? Client() {
                if let status = try? daemon.status(), status["wpa_state"] == "COMPLETED" {
                    connectedSSID = status["ssid"].map { decodeSSID($0[...]) }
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
                self.networks = networks
                self.savedSSIDs = saved
                self.journal(clientRunning: clientRunning, running: running, ssid: connectedSSID)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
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
            if !failure.isEmpty { self.message = "Recherche impossible : " + failure }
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

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.mode == 1 ? "Wi-Fi" : "Point d'accès").font(.headline)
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
            VStack(spacing: 0) {
                MenuRow(action: {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }) {
                    Text("Réglages avancés…")
                    Spacer()
                }
                MenuRow(action: { model.switchMode() }) {
                    Text(model.mode == 1 ? "Passer en point d'accès…" : "Passer en carte Wi-Fi…")
                    Spacer()
                }
                .disabled(model.busy)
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
                PasswordField(title: "Mot de passe", text: $model.joinPassword, shown: model.showPassword)
                    .onSubmit { submit(network) }
                Button("Se connecter") { submit(network) }
                    .disabled(model.joinPassword.count < 8)
            }
            .padding(.horizontal, 8)
            Toggle("Afficher le mot de passe", isOn: $model.showPassword)
                .toggleStyle(.checkbox)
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
    var shown: Bool

    var body: some View {
        if shown { TextField(title, text: $text) } else { SecureField(title, text: $text) }
    }
}

/// The application window: what does not belong in the menu.
struct MainWindow: View {
    @ObservedObject var model: DashboardModel
    @State private var log = ""
    @State private var summary = ""
    @State private var showQR = false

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

    var body: some View {
        TabView {
            saved.tabItem { Text("Réseaux enregistrés") }
            accessPoint.tabItem { Text("Point d'accès") }
            devices.tabItem { Text("Appareils") }
            AddressingView(model: model).tabItem { Text("Avancé") }
            diagnostic.tabItem { Text("Diagnostic") }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 380)
        .onAppear { model.reload() }
    }

    @ViewBuilder private var devices: some View {
        if !model.running {
            Text("Le point d'accès est arrêté.").foregroundStyle(.secondary)
        } else {
            Table(model.clients) {
                TableColumn("Adresse IP") { Text($0.ip ?? "—").textSelection(.enabled) }
                TableColumn("Adresse MAC") { Text($0.mac).textSelection(.enabled) }
                TableColumn("Signal") { Text("\($0.signal) dBm") }
                TableColumn("Veille") { Text($0.ps ? "oui" : "non") }
            }
        }
    }

    @ViewBuilder private var saved: some View {
        if !model.clientRunning {
            Text("Active le mode carte Wi-Fi pour voir les réseaux enregistrés.").foregroundStyle(.secondary)
        } else {
            List(model.savedSSIDs.sorted { $0.lexicographicallyPrecedes($1) }, id: \.self) { ssid in
                HStack {
                    Text(String(decoding: ssid, as: UTF8.self))
                    Spacer()
                    Button("Oublier") { model.forget(ssid) }
                }
            }
        }
    }

    private var accessPoint: some View {
        Form {
            TextField("Nom du réseau", text: $model.editSSID)
            PasswordField(title: "Mot de passe", text: $model.editPassword, shown: model.showPassword)
            Toggle("Afficher le mot de passe", isOn: $model.showPassword)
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
            Button("Enregistrer") { model.saveSettings() }
            DisclosureGroup("Afficher le QR code", isExpanded: $showQR) {
                if let code = qrCode() {
                    Image(nsImage: code).interpolation(.none).resizable()
                        .frame(width: 200, height: 200)
                        .padding(8).background(Color.white)
                    Text("Scanne avec un téléphone pour rejoindre « \(model.editSSID) ». Enregistre et redémarre d'abord si tu viens de modifier.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let message = model.message { Text(message).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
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
    static let service = "Wi-Fi USB"
    @ObservedObject var model: DashboardModel
    @State private var manual = false
    @State private var address = ""
    @State private var mask = "255.255.255.0"
    @State private var router = ""
    @State private var dns = ""
    @State private var result = ""
    @State private var adapters: [(id: String, name: String, status: String)] = []

    /// USB adapters this software knows about or that look like Wi-Fi ones.
    private func detect() {
        model.runOnBackground({ $0.run("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-w0"]) }) { out in
            adapters = out.components(separatedBy: "+-o ").compactMap { block in
                func value(_ key: String) -> String? {
                    block.components(separatedBy: "\n").first { $0.contains("\"\(key)\" = ") }
                        .flatMap { $0.components(separatedBy: " = ").last }?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                }
                guard let vendor = value("idVendor").flatMap({ Int($0) }),
                      let product = value("idProduct").flatMap({ Int($0) }) else { return nil }
                let name = value("USB Product Name") ?? "Clé USB"
                let id = String(format: "%04x:%04x", vendor, product)
                let status: String
                if id == "0846:9053" {
                    status = "Pilote MediaTek intégré"
                } else if id == "0bda:c811" {
                    status = "Realtek : à l'essai, pas encore utilisable dans l'application"
                } else if ["802.11", "wlan", "wi-fi", "wireless"].contains(where: { name.lowercased().contains($0) }) {
                    status = "Aucun pilote"
                } else {
                    return nil
                }
                return (id, name, status)
            }
        }
    }

    var body: some View {
        Form {
            Section("Clés Wi-Fi détectées et pilotes") {
                ForEach(adapters, id: \.id) { adapter in
                    LabeledContent("\(adapter.name) (\(adapter.id))", value: adapter.status)
                }
                if adapters.isEmpty { Text("Aucune clé détectée").foregroundStyle(.secondary) }
                Button("Actualiser") { detect() }
            }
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
