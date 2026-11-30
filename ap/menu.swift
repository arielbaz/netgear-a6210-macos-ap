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

    var running: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", "hostapd"]
        p.standardOutput = Pipe()
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    func refresh() { item.button?.title = running ? "AP ●" : "AP ○" }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let on = running
        m.addItem(withTitle: on ? "Point d'accès actif" : "Point d'accès arrêté", action: nil, keyEquivalent: "")
        m.addItem(.separator())
        add(on ? "Arrêter" : "Démarrer", on ? #selector(stop) : #selector(start))
        add("Voir le mot de passe", #selector(password))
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
    @objc func password() { NSWorkspace.shared.open([URL(fileURLWithPath: root + "/build/ap/ap.conf")], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration()) }
    @objc func log() { NSWorkspace.shared.open([URL(fileURLWithPath: root + "/build/ap/ap.log")], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"), configuration: NSWorkspace.OpenConfiguration()) }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
