// SPDX-License-Identifier: GPL-3.0-or-later
// Menu bar control for the A6210 access point.
import Cocoa

let root = Bundle.main.object(forInfoDictionaryKey: "APRoot") as! String

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        item.menu = menu
        refresh()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in self.refresh() }
    }

    var running: Bool { alive("hostapd") }
    var client: Bool { alive("mt76wland") }

    func alive(_ name: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", name]
        p.standardOutput = Pipe()
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    func refresh() { item.button?.title = running ? "AP ●" : client ? "Wi-Fi 2 ●" : "MT76 ○" }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let on = running
        let sta = client
        m.addItem(withTitle: on ? "Mode : point d'accès" : sta ? "Mode : carte Wi-Fi" : "Adaptateur inactif", action: nil, keyEquivalent: "")
        m.addItem(.separator())
        add(on ? "Arrêter le point d'accès" : "Démarrer le point d'accès", on ? #selector(stop) : #selector(start))
        if on { add("WPS : appairer un appareil", #selector(wps)) }
        add("Nom et mot de passe…", #selector(settings))
        m.addItem(.separator())
        add(sta ? "Arrêter la carte Wi-Fi" : "Utiliser comme 2e carte Wi-Fi", sta ? #selector(stopClient) : #selector(startClient))
        if sta { add("Choisir un réseau…", #selector(networks)) }
        m.addItem(.separator())
        add("Voir le journal", #selector(log))
        m.addItem(.separator())
        add("Quitter ce menu", #selector(quit))
    }

    func add(_ title: String, _ action: Selector) {
        menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }

    // macOS asks for the administrator password itself.
    func admin(_ command: String) {
        let quoted = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(quoted)\" with administrator privileges")?.executeAndReturnError(&error)
        if let e = error, (e[NSAppleScript.errorNumber] as? Int) != -128 {
            let a = NSAlert()
            a.messageText = e[NSAppleScript.errorMessage] as? String ?? "Erreur"
            a.runModal()
        }
        refresh()
    }

    @objc func start() { admin("nohup '\(root)/ap/start.sh' > /dev/null 2>&1 &") }
    @objc func stop() { admin("/usr/bin/pkill -x hostapd") }
    @objc func startClient() { admin("/usr/bin/pkill -x hostapd; sleep 5; nohup '\(root)/scripts/mt76-up.sh' > /var/log/mt76-client.log 2>&1 &") }
    @objc func stopClient() { admin("/usr/bin/pkill -f scripts/mt76-up.sh; /usr/bin/pkill -x mt76wland; true") }
    // The network picker is the menu bar app of mt76-osx.
    @objc func networks() {
        if !NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/MT76.app")) { alert("Installez MT76.app (voir README).") }
    }
    @objc func wps() { admin("'\(root)/build/ap/hostapd_cli' -p '\(root)/build/ap/ctrl' -i mtap0 wps_pbc") }

    func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    @objc func settings() {
        let path = root + "/build/ap/ap.conf"
        guard let conf = try? String(contentsOfFile: path, encoding: .utf8) else {
            return alert("Démarrez le point d'accès une première fois.")
        }
        var lines = conf.components(separatedBy: "\n")
        func value(_ k: String) -> String { lines.first { $0.hasPrefix(k + "=") }.map { String($0.dropFirst(k.count + 1)) } ?? "" }
        let name = NSTextField(string: value("ssid")), pass = NSTextField(string: value("wpa_passphrase"))
        let stack = NSStackView(views: [NSTextField(labelWithString: "Nom du réseau"), name, NSTextField(labelWithString: "Mot de passe (8 à 63 caractères)"), pass])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 110)
        name.widthAnchor.constraint(equalToConstant: 260).isActive = true
        pass.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let a = NSAlert()
        a.messageText = "Point d'accès"
        a.informativeText = "Appliqué au prochain démarrage."
        a.accessoryView = stack
        a.addButton(withTitle: "Enregistrer")
        a.addButton(withTitle: "Annuler")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let s = name.stringValue, p = pass.stringValue
        guard (1...32).contains(s.utf8.count), (8...63).contains(p.utf8.count), !(s + p).contains(where: { $0.isNewline }) else {
            return alert("Nom ou mot de passe invalide.")
        }
        lines = lines.map { $0.hasPrefix("ssid=") ? "ssid=" + s : $0.hasPrefix("wpa_passphrase=") ? "wpa_passphrase=" + p : $0 }
        do { try lines.joined(separator: "\n").write(toFile: path, atomically: false, encoding: .utf8) }
        catch { alert(error.localizedDescription) }
    }
    @objc func password() { NSWorkspace.shared.open([URL(fileURLWithPath: root + "/build/ap/ap.conf")], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration()) }
    @objc func log() { NSWorkspace.shared.open([URL(fileURLWithPath: root + "/build/ap/ap.log")], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"), configuration: NSWorkspace.OpenConfiguration()) }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
