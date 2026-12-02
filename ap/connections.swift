// SPDX-License-Identifier: GPL-3.0-or-later
// Every link plugged into the Mac, drawn around it, with or without an address.
import SwiftUI
import Combine

struct Port: Identifiable, Equatable {
    var id: String          // BSD name
    var name: String
    var ip: String?
    var internet: Bool      // carries the default route

    var symbol: String {
        let n = name.lowercased()
        return n.contains("wi-fi") ? "wifi" : n.contains("iphone") ? "iphone"
            : n.contains("vpn") ? "lock.shield" : n.contains("thunderbolt") ? "bolt.horizontal"
            : "cable.connector"
    }

    /// Interfaces whose link is up; the system's private ones are left out.
    static func connected(run: (String, [String]) -> String) -> [Port] {
        var names: [String: String] = [:]
        var current = ""
        for line in run("/usr/sbin/networksetup", ["-listnetworkserviceorder"]).split(separator: "\n") {
            if line.hasPrefix("("), !line.hasPrefix("(Hardware"), let close = line.firstIndex(of: ")") {
                current = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            } else if let r = line.range(of: "Device: ") {
                let device = String(line[r.upperBound...].dropLast())
                if !device.isEmpty { names[device] = current }
            }
        }
        let route = run("/sbin/route", ["-n", "get", "default"]).split(separator: "\n")
            .first { $0.contains("interface:") }?.split(separator: " ").last.map(String.init)
        var ports: [Port] = []
        var device = "", ip: String?, active: Bool?, running = false
        func close() {
            let tunnel = device.hasPrefix("utun") && ip != nil
            let physical = (device.hasPrefix("en") || device.hasPrefix("bridge")) && (active ?? (running && names[device] != nil))
            if physical || tunnel {
                ports.append(Port(id: device, name: names[device] ?? (tunnel ? "VPN" : "Interface"),
                                  ip: ip, internet: device == route))
            }
        }
        for line in run("/sbin/ifconfig", []).split(separator: "\n") {
            if let first = line.first, !first.isWhitespace {
                close()
                device = String(line.prefix { $0 != ":" })
                ip = nil
                active = nil
                running = line.contains("RUNNING")
            } else {
                let words = line.split(whereSeparator: \.isWhitespace)
                if words.first == "inet", words.count > 1 { ip = String(words[1]) }
                if words.first == "status:" { active = words.last == "active" }
            }
        }
        close()
        return ports
    }
}

private struct Anchors: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct ConnectionsView: View {
    @ObservedObject var model: DashboardModel
    @State private var ports: [Port] = []
    @State private var from: String?
    @State private var to: String?
    private let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

    private func port(_ id: String?) -> Port? { ports.first { $0.id == id } }

    var body: some View {
        VStack(spacing: 12) {
            Text("Clique la connexion qui donne Internet, puis celle qui doit le recevoir.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                HStack(alignment: .center, spacing: 60) {
                    column(ports.enumerated().filter { $0.offset % 2 == 0 }.map(\.element))
                    Image(systemName: "laptopcomputer").font(.system(size: 44))
                        .anchorPreference(key: Anchors.self, value: .bounds) { ["mac": $0] }
                    column(ports.enumerated().filter { $0.offset % 2 == 1 }.map(\.element))
                }
                .frame(maxWidth: .infinity)
                .padding()
                .backgroundPreferenceValue(Anchors.self) { anchors in
                    GeometryReader { geometry in
                        let mac = anchors["mac"].map { geometry[$0] }
                        ForEach(ports) { port in
                            if let mac, let a = anchors[port.id] {
                                line(geometry[a], mac)
                                    .stroke(port.internet ? Color.green : Color.secondary.opacity(0.4),
                                            style: StrokeStyle(lineWidth: port.internet ? 3 : 1.5,
                                                               dash: port.ip == nil ? [4, 4] : []))
                            }
                        }
                        if let from, let to, let a = anchors[from], let b = anchors[to] {
                            line(geometry[a], geometry[b])
                                .stroke(Color.blue, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                        }
                    }
                }
            }
            if ports.isEmpty { Text("Aucune connexion branchée").foregroundStyle(.secondary) }
            if let a = port(from), let b = port(to) {
                Text("Partager « \(a.name) » (\(a.id)) vers « \(b.name) » (\(b.id))").bold()
                Text("Pas encore actif : dans Partage Internet, choisis ces deux connexions et active-le.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Effacer") { from = nil; to = nil }
                    Button("Ouvrir les réglages de partage…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!)
                    }
                }
            } else {
                Text("Vert : Internet du Mac · Pointillés : pas encore d'adresse IP")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .onAppear { refresh() }
        .onReceive(timer) { _ in refresh() }
    }

    private func column(_ list: [Port]) -> some View {
        VStack(spacing: 14) {
            ForEach(list) { port in
                Button { pick(port.id) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: port.symbol).font(.title2)
                        Text(port.name).lineLimit(1)
                        Text("\(port.id) · \(port.ip ?? "sans adresse IP")").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 170)
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(port.id == from || port.id == to ? Color.blue : Color.secondary.opacity(0.3),
                                lineWidth: port.id == from || port.id == to ? 2 : 1))
                    .shadow(color: .blue.opacity(0.6), radius: 5)
                }
                .buttonStyle(.plain)
                .anchorPreference(key: Anchors.self, value: .bounds) { [port.id: $0] }
            }
        }
    }

    private func line(_ a: CGRect, _ b: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: a.midX, y: a.midY))
            path.addLine(to: CGPoint(x: b.midX, y: b.midY))
        }
    }

    private func pick(_ id: String) {
        if from == nil || to != nil { from = id; to = nil }
        else if from == id { from = nil }
        else { to = id }
    }

    private func refresh() {
        model.runOnBackground({ model in
            let found = Port.connected { model.run($0, $1) }
            DispatchQueue.main.async {
                ports = found
                if !found.contains(where: { $0.id == from }) { from = nil; to = nil }
                if to != nil && !found.contains(where: { $0.id == to }) { to = nil }
            }
            return ""
        }) { _ in }
    }
}
