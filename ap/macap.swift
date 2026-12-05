// SPDX-License-Identifier: GPL-3.0-or-later
// The Mac's own Wi-Fi as an access point. macOS keeps the radio for one job at a
// time: while it broadcasts, it leaves the network it had joined, so Internet
// has to come from somewhere else (the USB key, Ethernet). The radio is driven
// with CoreWLAN's undocumented host AP calls; the root helper gives the network
// its addresses and sharing (ap/macap.sh).
import CoreWLAN
import SwiftUI

enum MacAP {
    static let helper = "/Library/PrivilegedHelperTools/a6210-ap"

    static var active: Bool {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        p.arguments = ["ap1"]
        p.standardOutput = pipe
        try? p.run()
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return out.contains("status: active")
    }

    /// Starts the radio; nil on success, else a message.
    static func start(name: String, password: String, fiveGHz: Bool) -> String? {
        guard let wifi = CWWiFiClient.shared().interface() else { return "Pas de Wi-Fi intégré" }
        let number = fiveGHz ? 36 : 6
        guard let channel = wifi.supportedWLANChannels()?.first(where: {
            $0.channelNumber == number && $0.channelWidth == .width20MHz
        }) else { return "Canal \(number) indisponible" }
        let sel = NSSelectorFromString("startHostAPModeWithSSID:securityType:channel:password:error:")
        guard wifi.responds(to: sel), let ssid = name.data(using: .utf8) else {
            return "Ce macOS ne permet pas l'émission"
        }
        typealias Start = @convention(c) (AnyObject, Selector, NSData, UInt, CWChannel, NSString,
                                          UnsafeMutablePointer<NSError?>) -> Bool
        let call = unsafeBitCast(wifi.method(for: sel), to: Start.self)
        var error: NSError?
        // 2: WPA2 personal (the only security value this call accepts).
        if !call(wifi, sel, ssid as NSData, 2, channel, password as NSString, &error) {
            return "macOS a refusé l'émission (\(error?.code ?? 0))"
        }
        try? "macap\n".write(toFile: helper + "/inbox/req", atomically: true, encoding: .utf8)
        return nil
    }

    static func stop() {
        CWWiFiClient.shared().interface()?.perform(NSSelectorFromString("stopHostAPMode"))
        try? "macapstop\n".write(toFile: helper + "/inbox/req", atomically: true, encoding: .utf8)
    }
}

struct MacAPSection: View {
    @AppStorage("macAPName") private var name = "Mac Wi-Fi"
    @AppStorage("macAPFiveGHz") private var fiveGHz = true
    @State private var password = ""
    @State private var on = false
    @State private var result = ""

    var body: some View {
        Section {
            Toggle("Émettre avec le Wi-Fi du Mac", isOn: Binding(get: { on }, set: { want in
                if want { start() } else { MacAP.stop(); on = false; result = "" }
            }))
            TextField("Nom du réseau", text: $name).disabled(on)
            PasswordField(title: "Mot de passe (8 caractères minimum)", text: $password).disabled(on)
            Picker("Bande", selection: $fiveGHz) {
                Text("5 GHz").tag(true)
                Text("2,4 GHz").tag(false)
            }
            .disabled(on)
            if !result.isEmpty { Text(result).foregroundStyle(.secondary) }
        } footer: {
            Text("Le Wi-Fi du Mac quitte alors le réseau qu'il reçoit : Internet doit arriver par la clé USB ou un câble Ethernet. macOS ne permet pas de recevoir et d'émettre en même temps avec la puce intégrée.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            on = MacAP.active
            if password.isEmpty, let saved = Keychain.read("macAP") { password = saved }
        }
    }

    private func start() {
        guard (1...32).contains(name.utf8.count) else { result = "Nom de réseau invalide"; return }
        guard password.count >= 8, password.count <= 63 else { result = "Mot de passe : 8 à 63 caractères"; return }
        Keychain.save("macAP", password)
        if let error = MacAP.start(name: name, password: password, fiveGHz: fiveGHz) {
            result = error
            return
        }
        on = true
        result = "Le Mac émet « \(name) ». Les appareils reçoivent une adresse en 192.168.78.x."
    }
}

/// Android USB tethering (RNDIS), run by the root helper (usbtether/):
/// one switch in the menu, and what it is doing underneath.
struct PhoneRow: View {
    @AppStorage("phoneTether") private var on = false
    @State private var status = ""
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Téléphone par câble USB")
                Spacer()
                Toggle("", isOn: Binding(get: { on }, set: { want in
                    on = want
                    try? (want ? "phone\n" : "phonestop\n")
                        .write(toFile: MacAP.helper + "/inbox/req", atomically: true, encoding: .utf8)
                    refresh()
                }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            if on { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .onAppear(perform: refresh)
        .onReceive(tick) { _ in if on { refresh() } }
    }

    private func refresh() {
        let log = (try? String(contentsOfFile: "/var/log/a6210-phone.log", encoding: .utf8)) ?? ""
        let last = log.split(separator: "\n").last.map(String.init) ?? ""
        switch last {
        case "connected": status = "Connecté"
        case let l where l.contains("another program"): status = "Téléphone occupé : quitte TetherKit"
        default: status = "Branche le téléphone et active « Modem USB »"
        }
    }
}

/// The access point password stays in the user's keychain, not in preferences.
enum Keychain {
    static let service = "USB Wi-Fi Network Manager"

    static func save(_ account: String, _ value: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
