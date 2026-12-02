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
    @Published var connectingSSID = ""
    private var attempt = 0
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
        Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            guard let self, self.mode == 1, self.clientRunning, !self.scanning,
                  self.connectedSSID.isEmpty else { return }
            self.scan()
        }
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
            var connectedSSID = ""
            var connectedBSSID = ""
            if clientRunning {
                let st = self.run(self.clientCLI, ["-p", self.clientCtrl, "-i", "mt76", "status"])
                for line in st.components(separatedBy: "\n") {
                    if line.hasPrefix("ssid=") { connectedSSID = String(line.dropFirst(5)) }
                    else if line.hasPrefix("bssid=") { connectedBSSID = String(line.dropFirst(6)) }
                }
                if !st.components(separatedBy: "\n").contains("wpa_state=COMPLETED") {
                    connectedSSID = ""
                    connectedBSSID = ""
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
                if !self.settingsLoaded {
                    self.settingsLoaded = true
                    self.editSSID = ssid
                    self.editPassword = editPassword
                    self.editBand = editBand
                    self.maxClients = maxClients
                }
                self.clients = clients
                self.connectedSSID = connectedSSID
                self.connectedBSSID = connectedBSSID
                if !connectedSSID.isEmpty && connectedSSID == self.connectingSSID {
                    self.connectingSSID = ""
                    self.message = nil
                }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            self.busy = false
            self.reload()
            if !self.clientRunning { self.message = "La carte n'a pas démarré. Débranche puis rebranche la clé." }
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
                    var seen = Set<String>()
                    self.networks = found.sorted { $0.signal > $1.signal }
                        .filter { seen.insert($0.ssid).inserted }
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
        attempt += 1
        connectingSSID = network.ssid
        connectedSSID = ""
        connectedBSSID = ""
        message = nil
        runOnBackground({ model in
            /* One network at a time: older entries would compete with it. */
            _ = model.cli(["remove_network", "all"])
            let id = model.cli(["add_network"]).components(separatedBy: "\n").last ?? ""
            guard Int(id) != nil else { return "refused" }
            var settings = [["ssid", "\"\(network.ssid)\""]]
            settings.append(password.isEmpty ? ["key_mgmt", "NONE"] : ["psk", "\"\(password)\""])
            for pair in settings where model.cli(["set_network", id] + pair) != "OK" { return "refused" }
            guard model.cli(["select_network", id]) == "OK" else { return "refused" }
            _ = model.cli(["save_config"])
            return "ok"
        }) { [weak self] result in
            guard let self else { return }
            if result != "ok" {
                self.connectingSSID = ""
                self.message = "La carte refuse ce réseau."
            } else {
                self.followJoin(self.attempt, remaining: 20)
            }
        }
    }

    /// Refreshes every second until the association completes or times out.
    private func followJoin(_ id: Int, remaining: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, id == self.attempt, !self.connectingSSID.isEmpty else { return }
            if remaining == 0 {
                self.message = "Échec de la connexion à \(self.connectingSSID) : vérifie le mot de passe."
                self.connectingSSID = ""
                return
            }
            self.reload()
            self.followJoin(id, remaining: remaining - 1)
        }
    }
}

struct Dashboard: View {
    @ObservedObject var model: DashboardModel

    private var active: Bool { model.mode == 1 ? model.clientRunning : model.running }

    private var status: String {
        if !model.plugged { return "Clé absente" }
        if !active { return "Arrêté" }
        if model.mode == 0 { return "\(model.ssid) · \(model.band) · canal \(model.channel)" }
        if !model.connectingSSID.isEmpty { return "Connexion à \(model.connectingSSID)…" }
        return model.connectedSSID.isEmpty ? "Non connecté" : "Connecté à " + model.connectedSSID
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading) {
                        Text("A6210").font(.title2.bold())
                        Text(status).foregroundStyle(model.plugged ? Color.secondary : Color.red)
                    }
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Toggle("", isOn: Binding(
                        get: { active },
                        set: { on in
                            if model.mode == 1 { on ? model.startClient() : model.stopClient() }
                            else { on ? model.start() : model.stop() }
                        }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .disabled(model.busy || (!model.plugged && !active))
                }
                Picker("", selection: $model.mode) {
                    Text("Carte Wi-Fi").tag(1)
                    Text("Point d'accès").tag(0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                /* One radio: the other mode must be off before switching. */
                .disabled(model.busy || active)
                .onChange(of: model.mode) { _, new in UserDefaults.standard.set(new, forKey: "mode") }
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.mode == 1 { card } else { accessPoint }
                    if let message = model.message {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            Divider()
            HStack {
                Spacer()
                Button("Quitter") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .padding(10)
        }
        /* A fixed size: a ScrollView alone collapses in a MenuBarExtra window. */
        .frame(width: 400, height: 500)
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

    @ViewBuilder private var card: some View {
        HStack {
            Text("Réseaux").font(.headline)
            Spacer()
            if model.scanning { ProgressView().controlSize(.small) }
            Button("Rechercher") { model.scan() }
                .disabled(!model.clientRunning || model.scanning)
        }
        ForEach(model.networks) { network in
            /* By name: the card may roam to another access point of the same network. */
            let connected = network.ssid == model.connectedSSID
            let connecting = network.ssid == model.connectingSSID
            Button {
                if !connected && !connecting { model.beginJoin(network) }
            } label: {
                HStack {
                    Group {
                        if connecting { ProgressView().controlSize(.small) }
                        else { Image(systemName: "checkmark").opacity(connected ? 1 : 0) }
                    }
                    .frame(width: 18)
                    Text(network.ssid).lineLimit(1).fontWeight(connected ? .semibold : .regular)
                    Spacer()
                    if network.secure { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                    Image(systemName: "wifi", variableValue: min(1, max(0.2, Double(network.signal + 90) / 40)))
                }
                .contentShape(Rectangle())
                .padding(.vertical, 3)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var accessPoint: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow { Text("Nom"); TextField("Réseau", text: $model.editSSID) }
            GridRow { Text("Mot de passe"); TextField("8 à 63 caractères", text: $model.editPassword) }
            GridRow {
                Text("Bande")
                Picker("", selection: $model.editBand) {
                    Text("2,4 GHz").tag(2)
                    Text("5 GHz").tag(5)
                }.pickerStyle(.segmented).labelsHidden()
            }
            GridRow { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]); Button("Enregistrer") { model.saveSettings() } }
        }
        Divider()
        Text("Appareils connectés (\(model.clients.count))").font(.headline)
        ForEach(model.clients) { client in
            HStack {
                Text(client.ip ?? client.mac)
                Spacer()
                Text("\(client.signal) dBm").foregroundStyle(.secondary)
            }
        }
    }
}
