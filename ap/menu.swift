// SPDX-License-Identifier: GPL-3.0-or-later
// Menu bar control for the A6210 access point.
import Cocoa

let root = Bundle.main.object(forInfoDictionaryKey: "APRoot") as! String

// Original artwork: a USB stick sending Wi-Fi waves, drawn on a 100 x 100 grid.
func stick(_ size: CGFloat, _ color: NSColor, tile: Bool = false) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let t = NSAffineTransform()
        t.scale(by: size / 100)
        t.concat()
        if tile {
            let back = NSBezierPath(roundedRect: NSRect(x: 8, y: 8, width: 84, height: 84), xRadius: 19, yRadius: 19)
            NSGradient(starting: NSColor(red: 0.05, green: 0.22, blue: 0.55, alpha: 1),
                       ending: NSColor(red: 0.10, green: 0.55, blue: 0.90, alpha: 1))?.draw(in: back, angle: 90)
            let inner = NSAffineTransform()
            inner.translateX(by: 17, yBy: 16)
            inner.scale(by: 0.66)
            inner.concat()
        }
        color.set()
        NSBezierPath(roundedRect: NSRect(x: 30, y: 18, width: 40, height: 38), xRadius: 8, yRadius: 8).fill()
        NSBezierPath(rect: NSRect(x: 39, y: 3, width: 22, height: 13)).fill()
        NSBezierPath(ovalIn: NSRect(x: 44, y: 60, width: 12, height: 12)).fill()
        for r in [20.0, 33.0] {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: 50, y: 62), radius: r, startAngle: 40, endAngle: 140)
            arc.lineWidth = 8
            arc.lineCapStyle = .round
            arc.stroke()
        }
        return true
    }
}

// "--icon DIR" renders the application icon set, used by menu.sh.
func writeIcons(_ dir: String) throws {
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            stick(CGFloat(px), .white, tile: true).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name))
        }
    }
}

// A raster image drawn at Retina resolution: sharp in the menu bar.
func raster(_ px: CGFloat, _ color: NSColor, tile: Bool = false) -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    stick(px, color, tile: tile).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    let image = NSImage(size: NSSize(width: px / 2, height: px / 2))
    image.addRepresentation(rep)
    return image
}

// French or English: the system language, unless chosen in the menu.
var french: Bool {
    (UserDefaults.standard.string(forKey: "language") ?? Locale.preferredLanguages.first ?? "en").hasPrefix("fr")
}
func L(_ fr: String, _ en: String) -> String { french ? fr : en }

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        item.menu = menu
        ensureConf()
        refresh()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in self.refresh() }
    }

    // Installed by install-helper.sh: requests dropped here need no password.
    let helper = "/Library/PrivilegedHelperTools/a6210-ap"
    var helped: Bool { FileManager.default.isWritableFile(atPath: helper + "/inbox") }

    func ask(_ action: String) -> Bool {
        var request = action + "\n"
        if action == "start" {
            let path = root + "/build/ap/ap.conf"
            var conf = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            if conf.contains("clone=1"), let ssid = currentSSID {
                conf = replace(conf, "ssid", ssid)
                try? conf.write(toFile: path, atomically: false, encoding: .utf8)
            }
            request += conf
        }
        do { try request.write(toFile: helper + "/inbox/req", atomically: true, encoding: .utf8) }
        catch { alert(error.localizedDescription); return false }
        return true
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

    var starting = false

    func refresh() {
        let on = running, sta = client
        let title = on ? L("AP actif", "AP on") : sta ? "Wi-Fi 2" : starting ? L("Démarrage…", "Starting…") : L("AP arrêté", "AP off")
        let color: NSColor? = on || sta ? .systemGreen : starting ? .systemOrange : nil
        let image = raster(36, color ?? .black)
        image.isTemplate = color == nil
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        item.button?.attributedTitle = NSAttributedString(string: " " + title,
            attributes: [.foregroundColor: color ?? NSColor.labelColor])
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let head = m.addItem(withTitle: "Wi-Fi Repeater", action: nil, keyEquivalent: "")
        head.image = NSApp.applicationIconImage
        head.isEnabled = false
        m.addItem(.separator())
        let key = m.addItem(withTitle: keyPlugged ? L("Clé A6210 : branchée", "A6210 adapter: plugged in")
                                                  : L("Clé A6210 : absente", "A6210 adapter: not plugged in"),
                         action: nil, keyEquivalent: "")
        key.image = tinted(keyPlugged ? "cable.connector" : "cable.connector.slash", keyPlugged ? .systemGreen : .systemRed)
        key.isEnabled = false
        let on = running
        let sta = client
        let state = m.addItem(withTitle: on ? L("Mode : répéteur / point d'accès", "Mode: repeater / access point") : sta ? L("Mode : carte Wi-Fi", "Mode: Wi-Fi card") : L("Adaptateur inactif", "Adapter idle"), action: nil, keyEquivalent: "")
        state.image = NSImage(systemSymbolName: on || sta ? "checkmark.circle.fill" : "moon.zzz", accessibilityDescription: nil)
        m.addItem(.separator())
        let enable = m.addItem(withTitle: L("Activer le répéteur Wi-Fi", "Turn the Wi-Fi repeater on"), action: #selector(start), keyEquivalent: "")
        enable.target = self
        enable.image = tinted("play.circle.fill", .systemGreen)
        enable.isEnabled = !on && !starting && keyPlugged
        let disable = m.addItem(withTitle: L("Désactiver le répéteur Wi-Fi", "Turn the Wi-Fi repeater off"), action: #selector(stop), keyEquivalent: "")
        disable.target = self
        disable.image = tinted("stop.circle.fill", .systemRed)
        disable.isEnabled = on
        if on { add(L("WPS : appairer un appareil", "WPS: pair a device"), #selector(wps), "dot.radiowaves.left.and.right") }
        m.addItem(.separator())
        let devices = m.addItem(withTitle: L("Appareils connectés", "Connected devices"), action: nil, keyEquivalent: "")
        devices.image = NSImage(systemSymbolName: "person.2.wave.2", accessibilityDescription: nil)
        devices.isEnabled = false
        if !on {
            let idle = m.addItem(withTitle: L("Répéteur arrêté", "Repeater off"), action: nil, keyEquivalent: "")
            idle.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: nil)
            idle.isEnabled = false
        } else if !stations.isEmpty {
            for st in stations {
                var title = st.mac + "  ·  \(st.signal) dBm  ·  MCS \(st.mcs)"
                if let ip = st.ip, ip != "0.0.0.0" { title += "  ·  " + ip }
                let entry = m.addItem(withTitle: title, action: nil, keyEquivalent: "")
                entry.image = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil)
                entry.isEnabled = false
            }
        } else {
            let none = m.addItem(withTitle: L("Aucun appareil", "No device"), action: nil, keyEquivalent: "")
            none.image = NSImage(systemSymbolName: "wifi.slash", accessibilityDescription: nil)
            none.isEnabled = false
        }
        add(L("Nom et mot de passe…", "Name and password…"), #selector(settings), "key")
        add(L("Adressage IP…", "IP addressing…"), #selector(addressing), "number")
        let same = m.addItem(withTitle: L("Répéteur Wi-Fi : même SSID que le Mac", "Wi-Fi repeater: same SSID as the Mac"), action: #selector(toggleClone), keyEquivalent: "")
        same.target = self
        same.state = cloneEnabled ? .on : .off
        same.image = NSImage(systemSymbolName: "wifi.router", accessibilityDescription: nil)
        add(L("Bande : ", "Band: ") + (band24 ? "2.4 GHz" : "5 GHz") + L(" (changer)", " (switch)"), #selector(band), "antenna.radiowaves.left.and.right")
        m.addItem(.separator())
        add(sta ? L("Arrêter la carte Wi-Fi", "Stop Wi-Fi card") : L("Utiliser comme 2e carte Wi-Fi", "Use as second Wi-Fi card"), sta ? #selector(stopClient) : #selector(startClient), sta ? "wifi.slash" : "wifi")
        if sta && FileManager.default.fileExists(atPath: "/Applications/MT76.app") { add(L("Choisir un réseau…", "Choose a network…"), #selector(networks), "list.bullet") }
        m.addItem(.separator())
        add(french ? "English" : "Français", #selector(language), "globe")
        add(L("Voir le journal", "View log"), #selector(log), "doc.text")
        m.addItem(.separator())
        add(L("Rétablir les réglages par défaut…", "Restore the default settings…"), #selector(resetDefaults), "arrow.counterclockwise")
        add(L("Quitter ce menu", "Quit this menu"), #selector(quit), "power")
    }

    func tinted(_ symbol: String, _ color: NSColor) -> NSImage? {
        let palette = NSImage.SymbolConfiguration(paletteColors: [color])
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(palette)
    }

    struct Station {
        var mac = ""
        var signal = 0
        var mcs = 0
        var ip: String?
    }

    // The access point driver writes one "sta=..." line per connected device.
    var stations: [Station] {
        // The file sits next to the hostapd that wrote it: the repo's or the helper's.
        let candidates = [root + "/build/ap/status", helper + "/build/ap/status"]
        let newest = candidates.compactMap { path -> (Date, String)? in
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? Date.distantPast
            return (date, text)
        }.max { $0.0 < $1.0 }
        guard let text = newest?.1 else { return [] }
        var out: [Station] = []
        for line in text.components(separatedBy: "\n") where line.hasPrefix("sta=") {
            var st = Station()
            for field in line.components(separatedBy: " ") {
                guard let split = field.firstIndex(of: "=") else { continue }
                let key = String(field[..<split]), value = String(field[field.index(after: split)...])
                switch key {
                case "sta": st.mac = value
                case "signal": st.signal = Int(value) ?? 0
                case "mcs": st.mcs = Int(value) ?? 0
                case "ip": st.ip = value
                default: break
                }
            }
            if !st.mac.isEmpty { out.append(st) }
        }
        if out.isEmpty {	/* a build from before the multi-station status file */
            var legacy = Station()
            for line in text.components(separatedBy: "\n") {
                guard let split = line.firstIndex(of: "=") else { continue }
                let key = String(line[..<split]), value = String(line[line.index(after: split)...])
                switch key {
                case "mac": legacy.mac = value
                case "signal": legacy.signal = Int(value) ?? 0
                case "mcs": legacy.mcs = Int(value) ?? 0
                case "ip": legacy.ip = value
                default: break
                }
            }
            if !legacy.mac.isEmpty { out.append(legacy) }
        }
        return out
    }

    func add(_ title: String, _ action: Selector, _ symbol: String) {
        let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    // macOS asks for the administrator password itself.
    @discardableResult func admin(_ command: String) -> Bool {
        let quoted = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(quoted)\" with administrator privileges")?.executeAndReturnError(&error)
        if let e = error, (e[NSAppleScript.errorNumber] as? Int) != -128 {
            let a = NSAlert()
            a.messageText = e[NSAppleScript.errorMessage] as? String ?? L("Erreur", "Error")
            a.runModal()
        }
        refresh()
        return error == nil
    }

    @objc func start() {
        starting = true
        refresh()
        let ok = helped ? ask("start")
            : admin("'\(root)/ap/start.sh' > /var/log/a6210-ap.log 2>&1 < /dev/null &")
        guard ok else {
            starting = false
            return refresh()
        }
        wait(30)
    }

    // Shows the green state as soon as hostapd stays up; reports a failure otherwise.
    func wait(_ seconds: Int, _ alive: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let up = self.running ? alive + 1 : 0
            if up < 3 && seconds > 0 { self.refresh(); return self.wait(seconds - 1, up) }
            self.starting = false
            self.refresh()
            if up > 0 { return }
            let text = (try? String(contentsOfFile: "/var/log/a6210-ap.log", encoding: .utf8)) ?? L("aucun journal", "no log")
            self.alert(L("Échec du démarrage :\n", "Start failed:\n") + text.suffix(600))
        }
    }
    @objc func stop() { if helped { _ = ask("stop") } else { admin("/usr/bin/pkill -x hostapd; sleep 1; /usr/bin/pkill -9 -x hostapd; true") } }
    @objc func startClient() { admin("/usr/bin/pkill -x hostapd; sleep 5; '\(root)/scripts/mt76-up.sh' > /var/log/mt76-client.log 2>&1 < /dev/null &") }
    @objc func stopClient() { admin("/usr/bin/pkill -9 -f scripts/mt76-up.sh; /usr/bin/pkill -9 -x mt76wland; true") }
    // The network picker is the menu bar app of mt76-osx.
    @objc func networks() {
        if !NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/MT76.app")) { alert(L("Installez MT76.app (voir README).", "Install MT76.app (see README).")) }
    }
    @objc func wps() {
        if helped { _ = ask("wps") }
        else { admin("'\(root)/build/ap/hostapd_cli' -p '\(root)/build/ap/ctrl' -i mtap0 wps_pbc") }
    }

    func run(_ tool: String, _ args: [String]) -> String {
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

    // "Hardware Port: Wi-Fi" followed by its device name.
    var wifiDevice: String? {
        var wifi = false
        for line in run("/usr/sbin/networksetup", ["-listallhardwareports"]).components(separatedBy: "\n") {
            if line.hasPrefix("Hardware Port:") { wifi = line.contains("Wi-Fi") || line.contains("AirPort") }
            if wifi, line.hasPrefix("Device:") { return String(line.dropFirst("Device:".count)).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    var currentSSID: String? {
        guard let dev = wifiDevice else { return nil }
        func usable(_ text: String) -> String? {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty || name.hasPrefix("<redacted>") || name.contains("not associated") ||
                name.contains("n'est connecté") ? nil : name
        }
        let out = run("/usr/sbin/networksetup", ["-getairportnetwork", dev])
        if let range = out.range(of: ": ", options: .backwards),
           let name = usable(String(out[range.upperBound...])) { return name }
        // networksetup refuses on recent macOS: system_profiler may still know.
        let lines = run("/usr/sbin/system_profiler", ["SPAirPortDataType"]).components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.contains("Current Network Information") }), i + 1 < lines.count {
            var name = lines[i + 1].trimmingCharacters(in: .whitespaces)
            if name.hasSuffix(":") { name = String(name.dropLast()) }
            return usable(name)
        }
        return nil
    }

    func replace(_ conf: String, _ key: String, _ value: String) -> String {
        var lines = conf.components(separatedBy: "\n")
        lines = lines.map { $0.hasPrefix(key + "=") ? key + "=" + value : $0 }
        return lines.joined(separator: "\n")
    }

    // The adapter shows up as "A6210" on the USB bus.
    var keyPlugged: Bool {
        let out = run("/usr/sbin/ioreg", ["-p", "IOUSB", "-w0"])
        return out.contains("A6210") || out.contains("9053")
    }

    // The packaged app starts with no configuration: write the defaults.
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

    var cloneEnabled: Bool {
        ((try? String(contentsOfFile: root + "/build/ap/ap.conf", encoding: .utf8)) ?? "").contains("clone=1")
    }

    @objc func toggleClone() {
        let path = root + "/build/ap/ap.conf"
        guard var conf = try? String(contentsOfFile: path, encoding: .utf8) else {
            return alert(L("Démarrez le point d'accès une première fois.", "Start the access point once first."))
        }
        if cloneEnabled {
            conf = conf.components(separatedBy: "\n").filter { $0 != "clone=1" }.joined(separator: "\n")
            do { try conf.write(toFile: path, atomically: false, encoding: .utf8) } catch { return alert(error.localizedDescription) }
            return alert(L("Le répéteur garde son propre nom.", "The repeater keeps its own name."))
        }
        clone()
    }

    func dhcpValue(_ key: String) -> String {
        let text = (try? String(contentsOfFile: root + "/build/ap/dhcp.conf", encoding: .utf8)) ?? ""
        for line in text.components(separatedBy: "\n") where line.hasPrefix(key + "=") {
            return String(line.dropFirst(key.count + 1))
        }
        return ""
    }

    @objc func addressing() {
        let first = NSTextField(string: dhcpValue("start").isEmpty ? "192.168.77.10" : dhcpValue("start"))
        let last = NSTextField(string: dhcpValue("end").isEmpty ? "192.168.77.136" : dhcpValue("end"))
        let lease = NSTextField(string: dhcpValue("lease").isEmpty ? "3600" : dhcpValue("lease"))
        for field in [first, last, lease] { field.frame = NSRect(x: 0, y: 0, width: 200, height: 24) }
        let stack = NSStackView(views: [
            NSTextField(labelWithString: L("Première adresse", "First address")), first,
            NSTextField(labelWithString: L("Dernière adresse", "Last address")), last,
            NSTextField(labelWithString: L("Durée du bail (secondes)", "Lease time (seconds)")), lease,
            NSTextField(labelWithString: L("Réservations : lignes reserve=MAC=IP dans build/ap/dhcp.conf", "Reservations: reserve=MAC=IP lines in build/ap/dhcp.conf")),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 190)
        let a = NSAlert()
        a.messageText = L("Adressage des clients", "Client addressing")
        a.informativeText = L("Réseau 192.168.77.0/24, passerelle 192.168.77.1. Jusqu'à 127 clients.", "192.168.77.0/24, gateway 192.168.77.1. Up to 127 clients.")
        a.accessoryView = stack
        a.addButton(withTitle: L("Enregistrer", "Save"))
        a.addButton(withTitle: L("Annuler", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        func octets(_ text: String) -> [Int]? {
            let parts = text.split(separator: ".").compactMap { Int($0) }
            return parts.count == 4 && parts.allSatisfy { (0...255).contains($0) } ? parts : nil
        }
        guard let f = octets(first.stringValue), let l = octets(last.stringValue),
              f[0] == 192, f[1] == 168, f[2] == 77, l[0] == 192, l[1] == 168, l[2] == 77,
              f[3] >= 2, l[3] <= 254, f[3] <= l[3], l[3] - f[3] < 127,
              let seconds = Int(lease.stringValue), seconds >= 60 else {
            return alert(L("Plage invalide (192.168.77.2 à .254, 127 adresses au plus, bail ≥ 60 s).", "Invalid range (192.168.77.2 to .254, at most 127 addresses, lease ≥ 60 s)."))
        }
        var kept = ((try? String(contentsOfFile: root + "/build/ap/dhcp.conf", encoding: .utf8)) ?? "")
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("start=") && !$0.hasPrefix("end=") && !$0.hasPrefix("lease=") }
        if kept == [""] { kept = [] }
        kept.append("start=" + first.stringValue)
        kept.append("end=" + last.stringValue)
        kept.append("lease=\(seconds)")
        do { try (kept.joined(separator: "\n") + "\n").write(toFile: root + "/build/ap/dhcp.conf", atomically: false, encoding: .utf8) }
        catch { return alert(error.localizedDescription) }
        alert(L("Appliqué au prochain démarrage du répéteur.", "Applied at the next start of the repeater."))
    }

    @objc func clone() {
        let path = root + "/build/ap/ap.conf"
        guard var conf = try? String(contentsOfFile: path, encoding: .utf8) else {
            return alert(L("Démarrez le point d'accès une première fois.", "Start the access point once first."))
        }
        func value(_ key: String) -> String {
            conf.components(separatedBy: "\n").first { $0.hasPrefix(key + "=") }
                .map { String($0.dropFirst(key.count + 1)) } ?? ""
        }
        let ssid = currentSSID ?? value("ssid")
        var saved = run("/usr/bin/security", ["find-generic-password", "-D", "AirPort network password", "-a", ssid, "-w"])
        if !(8...63).contains(saved.utf8.count) { saved = value("wpa_passphrase") }
        let name = NSTextField(string: ssid), pass = NSSecureTextField(string: saved)
        name.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        pass.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let stack = NSStackView(views: [
            NSTextField(labelWithString: L("Nom du Wi-Fi à répéter", "Wi-Fi network to repeat")), name,
            NSTextField(labelWithString: L("Mot de passe (8 à 63 caractères)", "Password (8 to 63 characters)")), pass,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 110)
        let a = NSAlert()
        a.messageText = L("Répéteur Wi-Fi : même SSID", "Wi-Fi repeater: same SSID")
        a.informativeText = L("macOS cache souvent le nom du Wi-Fi : vérifie-le. Le sous-réseau reste séparé.", "macOS often hides the Wi-Fi name: check it. The subnet stays separate.")
        a.accessoryView = stack
        a.addButton(withTitle: L("Enregistrer", "Save"))
        a.addButton(withTitle: L("Annuler", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let s = name.stringValue, p = pass.stringValue
        guard (1...32).contains(s.utf8.count), (8...63).contains(p.utf8.count),
              !(s + p).contains(where: { $0.isNewline }) else {
            return alert(L("Nom ou mot de passe invalide.", "Invalid name or password."))
        }
        conf = replace(conf, "ssid", s)
        conf = replace(conf, "wpa_passphrase", p)
        if !conf.contains("clone=1") { conf += "\nclone=1" }
        do { try conf.write(toFile: path, atomically: false, encoding: .utf8) } catch { return alert(error.localizedDescription) }
        alert(L("Le répéteur portera ce nom. « Désactiver » puis « Activer » pour l'appliquer.", "The repeater will use this name. Turn it off, then on, to apply."))
    }

    @objc func resetDefaults() {
        let a = NSAlert()
        a.messageText = L("Rétablir les réglages par défaut ?", "Restore the default settings?")
        a.informativeText = L("Arrête le point d'accès, retire le partage (NAT, redirection IP) et efface le nom et le mot de passe enregistrés.", "Stops the access point, removes sharing (NAT, IP forwarding) and erases the saved name and password.")
        a.addButton(withTitle: L("Rétablir", "Restore"))
        a.addButton(withTitle: L("Annuler", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if helped { _ = ask("stop") }
        _ = admin("'\(root)/ap/reset.sh' > /var/log/a6210-ap.log 2>&1")
        starting = false
        alert(L("Réglages d'origine retablis.", "Default settings restored."))
    }

    func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    @objc func settings() {
        let path = root + "/build/ap/ap.conf"
        guard let conf = try? String(contentsOfFile: path, encoding: .utf8) else {
            return alert(L("Démarrez le point d'accès une première fois.", "Start the access point once first."))
        }
        var lines = conf.components(separatedBy: "\n")
        func value(_ k: String) -> String { lines.first { $0.hasPrefix(k + "=") }.map { String($0.dropFirst(k.count + 1)) } ?? "" }
        let name = NSTextField(string: value("ssid")), pass = NSTextField(string: value("wpa_passphrase"))
        let stack = NSStackView(views: [NSTextField(labelWithString: L("Nom du réseau", "Network name")), name, NSTextField(labelWithString: L("Mot de passe (8 à 63 caractères)", "Password (8 to 63 characters)")), pass])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 110)
        name.widthAnchor.constraint(equalToConstant: 260).isActive = true
        pass.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let a = NSAlert()
        a.messageText = L("Point d'accès", "Access point")
        a.informativeText = L("Appliqué au prochain démarrage.", "Applied at next start.")
        a.accessoryView = stack
        a.addButton(withTitle: L("Enregistrer", "Save"))
        a.addButton(withTitle: L("Annuler", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let s = name.stringValue, p = pass.stringValue
        guard (1...32).contains(s.utf8.count), (8...63).contains(p.utf8.count), !(s + p).contains(where: { $0.isNewline }) else {
            return alert(L("Nom ou mot de passe invalide.", "Invalid name or password."))
        }
        lines = lines.map { $0.hasPrefix("ssid=") ? "ssid=" + s : $0.hasPrefix("wpa_passphrase=") ? "wpa_passphrase=" + p : $0 }
        do { try lines.joined(separator: "\n").write(toFile: path, atomically: false, encoding: .utf8) }
        catch { alert(error.localizedDescription) }
    }
    @objc func password() { NSWorkspace.shared.open([URL(fileURLWithPath: root + "/build/ap/ap.conf")], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration()) }
    @objc func log() { NSWorkspace.shared.open([URL(fileURLWithPath: (helped ? helper : root) + "/build/ap/ap.log")], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"), configuration: NSWorkspace.OpenConfiguration()) }
    var band24: Bool {
        (try? String(contentsOfFile: root + "/build/ap/ap.conf", encoding: .utf8))?.contains("\nhw_mode=g") ?? false
    }
    @objc func band() {
        let path = root + "/build/ap/ap.conf"
        guard var conf = try? String(contentsOfFile: path, encoding: .utf8) else {
            return alert(L("Démarrez le point d'accès une première fois.", "Start the access point once first."))
        }
        conf = conf.replacingOccurrences(of: band24 ? "\nhw_mode=g" : "\nhw_mode=a", with: band24 ? "\nhw_mode=a" : "\nhw_mode=g")
        do { try conf.write(toFile: path, atomically: false, encoding: .utf8) } catch { return alert(error.localizedDescription) }
        alert(L("Appliqué au prochain démarrage (arrêtez puis démarrez).", "Applied at next start (stop, then start)."))
    }
    @objc func language() {
        UserDefaults.standard.set(french ? "en" : "fr", forKey: "language")
        refresh()
    }
    @objc func quit() { NSApp.terminate(nil) }
}

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--icon" {
    try writeIcons(CommandLine.arguments[2])
    exit(0)
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
