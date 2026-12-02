// SPDX-License-Identifier: GPL-3.0-or-later
// Every link plugged into the Mac, drawn around it, with or without an address.
import SwiftUI
import Combine

struct Port: Identifiable, Equatable {
    var id: String          // BSD name
    var name: String
    var ip: String?
    var internet: Bool      // carries the default route
    var up = true           // false: present, but off or without a cable

    var virtual: Bool { !id.hasPrefix("en") }

    var symbol: String {
        let n = name.lowercased()
        return n == "network manager" ? "wifi" : n.contains("wi-fi") ? "wifi" : n.contains("iphone") ? "iphone"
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
        var device = "", ip: String?, active: Bool?, running = false, enabled = false
        func close() {
            let tunnel = device.hasPrefix("utun") && ip != nil
            let pair = device.hasPrefix("feth") && ip != nil
            let present = device.hasPrefix("en") && names[device] != nil
            let linked = enabled && (active ?? (running && names[device] != nil))
            let physical = (device.hasPrefix("en") || device.hasPrefix("bridge")) && (active ?? (running && names[device] != nil))
            if present || physical || tunnel || pair {
                ports.append(Port(id: device, name: names[device] ?? (tunnel ? "Tunnel VPN" : "Interface"),
                                  ip: ip, internet: device == route, up: tunnel || pair || linked))
            }
        }
        for line in run("/sbin/ifconfig", []).split(separator: "\n") {
            if let first = line.first, !first.isWhitespace {
                close()
                device = String(line.prefix { $0 != ":" })
                ip = nil
                active = nil
                running = line.contains("RUNNING")
                enabled = line.contains("<UP")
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

/// A Wi-Fi key plugged into USB, whether or not it has an interface.
struct Key: Identifiable, Equatable {
    var id: String
    var name: String
    /// The name of the network service it provides, if it is driven.
    var service: String?

    static func plugged(run: (String, [String]) -> String) -> [Key] {
        let tree = run("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-w0"])
        func count(_ product: Int) -> Int { tree.components(separatedBy: "\"idProduct\" = \(product)\n").count - 1 }
        var keys: [Key] = []
        if count(36947) > 0 { keys.append(Key(id: "0846:9053", name: "Netgear A6210", service: "Network Manager")) }
        if count(51217) > 0 { keys.append(Key(id: "0bda:c811", name: "Clé Realtek 802.11ac")) }
        return keys
    }
}

/// The order of macOS's network services: the first one that works carries the
/// Mac's Internet, so the others stay as a fallback.
enum ServiceOrder {
    static func names(run: (String, [String]) -> String) -> [String] {
        run("/usr/sbin/networksetup", ["-listnetworkserviceorder"]).split(separator: "\n").compactMap { line in
            guard line.hasPrefix("("), !line.hasPrefix("(Hardware"), let close = line.firstIndex(of: ")")
            else { return nil }
            return line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        }
    }

    /// Puts Network Manager first, or back where it was.
    static func set(first: Bool, run: (String, [String]) -> String) {
        let current = names(run: run)
        guard current.contains("Network Manager") else { return }
        var order = current.filter { $0 != "Network Manager" }
        if first {
            UserDefaults.standard.set(current, forKey: "serviceOrder")
            order.insert("Network Manager", at: 0)
        } else if let saved = UserDefaults.standard.stringArray(forKey: "serviceOrder"),
                  Set(saved) == Set(current), saved.first != "Network Manager" {
            order = saved
        } else {
            order.append("Network Manager")
        }
        _ = run("/usr/sbin/networksetup", ["-ordernetworkservices"] + order)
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
    @State private var keys: [Key] = []
    @State private var keyFirst = false
    @State private var switching = false
    @State private var from: String?
    @State private var to: String?
    private static let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

    private func port(_ id: String?) -> Port? { ports.first { $0.id == id } }

    var body: some View {
        VStack(spacing: 12) {
            Text("Clique la connexion qui donne Internet, puis celle qui doit le recevoir.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                HStack(alignment: .center, spacing: 44) {
                    devices
                    column("Interfaces", ports)
                    VStack {
                        Image(systemName: "laptopcomputer").font(.system(size: 40))
                        Text("Mac").font(.caption)
                    }
                    .anchorPreference(key: Anchors.self, value: .bounds) { ["mac": $0] }
                }
                .frame(maxWidth: .infinity)
                .padding()
                .backgroundPreferenceValue(Anchors.self) { anchors in
                    GeometryReader { geometry in
                        /* Each key to the interface it provides. */
                        ForEach(keys) { key in
                            if let a = anchors[key.id],
                               let port = ports.first(where: { $0.name == key.service }), let b = anchors[port.id] {
                                let start = CGPoint(x: geometry[a].maxX, y: geometry[a].midY)
                                let end = CGPoint(x: geometry[b].minX - 2, y: geometry[b].midY)
                                line(start, end).stroke(Color.teal, lineWidth: 2.5)
                                arrow(start, end, end, at: 1).fill(Color.teal)
                            }
                        }
                        /* Each interface to the Mac; green carries its Internet. */
                        if let m = anchors["mac"] {
                            let mac = geometry[m]
                            ForEach(ports) { port in
                                if let a = anchors[port.id] {
                                    let start = CGPoint(x: geometry[a].maxX, y: geometry[a].midY)
                                    let end = CGPoint(x: mac.minX - 6, y: mac.midY)
                                    let colour = port.internet ? Color.green : Color.secondary.opacity(0.4)
                                    line(start, end)
                                        .stroke(colour, style: StrokeStyle(lineWidth: port.internet ? 3 : 1.5,
                                                                           dash: port.ip == nil || !port.up ? [4, 4] : []))
                                    if port.internet {
                                        ForEach([0.5, 1.0], id: \.self) { t in arrow(start, end, end, at: t).fill(colour) }
                                    }
                                }
                            }
                        }
                    }
                }
                .overlayPreferenceValue(Anchors.self) { anchors in
                    GeometryReader { geometry in
                        if let from, let to, let a = anchors[from], let b = anchors[to] {
                            share(geometry[a], geometry[b])
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            Toggle("Internet du Mac via Network Manager (les autres en secours)", isOn: Binding(
                get: { keyFirst },
                set: { on in
                    keyFirst = on
                    switching = true
                    model.runOnBackground({ model in
                        ServiceOrder.set(first: on) { model.run($0, $1) }
                        return ""
                    }) { _ in
                        switching = false
                        refresh()
                    }
                }))
                .toggleStyle(.switch)
                .disabled(switching || (!keyFirst && !ports.contains { $0.name == "Network Manager" && $0.ip != nil }))
            if let source = ports.first(where: \.internet) {
                Label("Le Mac reçoit Internet par « \(source.name) » (\(source.id)).", systemImage: "globe")
                    .foregroundStyle(.green)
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
                Text("Vert : Internet vers le Mac · Turquoise : interface matérielle · Violet en tirets : virtuelle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .onAppear { refresh() }
        .onReceive(Self.timer) { _ in refresh() }
    }

    private var devices: some View {
        VStack(spacing: 14) {
            Text("Périphériques").font(.headline)
            if keys.isEmpty { Text("Aucune clé").font(.caption).foregroundStyle(.secondary).frame(width: 166) }
            ForEach(keys) { key in
                VStack(spacing: 3) {
                    Image(systemName: "cable.connector").font(.title2).foregroundStyle(.blue)
                    Text(key.name).lineLimit(1)
                    Text(key.service == nil ? "Branchée · sans interface" : "Branchée · USB \(key.id)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(width: 150)
                .padding(8)
                .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .shadow(color: .blue.opacity(0.7), radius: 6)
                .anchorPreference(key: Anchors.self, value: .bounds) { [key.id: $0] }
            }
        }
    }

    private func column(_ title: String, _ list: [Port]) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.headline)
            if list.isEmpty { Text("Aucune").font(.caption).foregroundStyle(.secondary).frame(width: 166) }
            ForEach(list) { port in
                Button { pick(port.id) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: port.symbol).font(.title2)
                            .foregroundStyle(port.virtual ? Color.purple : Color.teal)
                        Text(port.virtual ? "Virtuelle" : port.name == "Network Manager" ? "Via la clé USB" : "Matérielle")
                            .font(.caption2.bold()).foregroundStyle(port.virtual ? Color.purple : Color.teal)
                        if port.internet { badge("Internet du Mac", .green) }
                        if port.id == from { badge("1 · Source", .blue) }
                        if port.id == to { badge("2 · Destination", .orange) }
                        Text(port.name).lineLimit(1)
                        Text("\(port.id) · \(port.up ? (port.ip ?? "sans adresse IP") : "désactivée ou sans lien")").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 150)
                    .padding(8)
                    .background((port.virtual ? Color.purple : Color.teal).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(port.id == from ? Color.blue : port.id == to ? Color.orange
                                : (port.virtual ? Color.purple : Color.teal).opacity(0.6),
                                style: StrokeStyle(lineWidth: port.id == from || port.id == to ? 3 : 1,
                                                   dash: port.virtual ? [5, 3] : [])))
                }
                .buttonStyle(.plain)
                .opacity(port.up ? 1 : 0.5)
                .anchorPreference(key: Anchors.self, value: .bounds) { [port.id: $0] }
            }
        }
    }

    private func badge(_ text: String, _ colour: Color) -> some View {
        Text(text).font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(colour, in: Capsule())
    }

    private func line(_ a: CGPoint, _ b: CGPoint) -> Path {
        Path { path in
            path.move(to: a)
            path.addLine(to: b)
        }
    }

    /// From the first card to the second: a curve that goes from blue to
    /// orange, with arrowheads along it.
    private func share(_ a: CGRect, _ b: CGRect) -> some View {
        /* Bent out to the left of the interfaces. */
        let start = CGPoint(x: a.minX, y: a.midY + 14), end = CGPoint(x: b.minX, y: b.midY + 14)
        let bend = CGPoint(x: min(start.x, end.x) - 80, y: (start.y + end.y) / 2)
        let colours = Gradient(colors: [.blue, .orange])
        let paint = LinearGradient(gradient: colours, startPoint: .top, endPoint: .bottom)
        return ZStack {
            Path { path in
                path.move(to: start)
                path.addQuadCurve(to: end, control: bend)
            }
            .stroke(paint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            Circle().fill(Color.blue).frame(width: 11, height: 11).position(start)
            arrow(start, bend, end, at: 0.35).fill(Color.blue)
            arrow(start, bend, end, at: 0.65).fill(Color.orange)
            arrow(start, bend, end, at: 1).fill(Color.orange)
        }
    }

    /// An arrowhead on the quadratic curve a-c-b, pointing toward b.
    private func arrow(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, at t: CGFloat) -> Path {
        let u = 1 - t
        let tip = CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
                          y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        var dx = u * (c.x - a.x) + t * (b.x - c.x), dy = u * (c.y - a.y) + t * (b.y - c.y)
        if dx == 0 && dy == 0 { dx = b.x - a.x; dy = b.y - a.y }
        let angle = atan2(dy, dx)
        return Path { path in
            path.move(to: tip)
            for side in [-1.0, 1.0] {
                let wing = angle + .pi + side * 0.5
                path.addLine(to: CGPoint(x: tip.x + 13 * cos(wing), y: tip.y + 13 * sin(wing)))
            }
            path.closeSubpath()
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
            let plugged = Key.plugged { model.run($0, $1) }
            let first = ServiceOrder.names { model.run($0, $1) }.first == "Network Manager"
            DispatchQueue.main.async {
                ports = found
                keys = plugged
                if !switching { keyFirst = first }
                if !found.contains(where: { $0.id == from }) { from = nil; to = nil }
                if to != nil && !found.contains(where: { $0.id == to }) { to = nil }
            }
            return ""
        }) { _ in }
    }
}
