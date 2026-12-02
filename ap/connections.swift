// SPDX-License-Identifier: GPL-3.0-or-later
// Every link plugged into the Mac, drawn around it, with or without an address.
import SwiftUI
import Combine

struct Port: Identifiable, Equatable {
    var id: String          // BSD name
    var name: String
    var ip: String?
    var internet: Bool      // carries the default route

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
        var device = "", ip: String?, active: Bool?, running = false
        func close() {
            let tunnel = device.hasPrefix("utun") && ip != nil
            let pair = device.hasPrefix("feth") && ip != nil
            let physical = (device.hasPrefix("en") || device.hasPrefix("bridge")) && (active ?? (running && names[device] != nil))
            if physical || tunnel || pair {
                ports.append(Port(id: device, name: names[device] ?? (tunnel ? "Tunnel VPN" : "Interface"),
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
                    column("Physiques", ports.filter { !$0.virtual })
                    Image(systemName: "laptopcomputer").font(.system(size: 44))
                        .anchorPreference(key: Anchors.self, value: .bounds) { ["mac": $0] }
                    column("Virtuelles", ports.filter(\.virtual))
                }
                .frame(maxWidth: .infinity)
                .padding()
                .backgroundPreferenceValue(Anchors.self) { anchors in
                    GeometryReader { geometry in
                        let mac = anchors["mac"].map { geometry[$0] }
                        ForEach(ports) { port in
                            if let mac, let a = anchors[port.id] {
                                let card = geometry[a]
                                let left = card.midX < mac.midX
                                let start = CGPoint(x: left ? card.maxX : card.minX, y: card.midY)
                                let end = CGPoint(x: left ? mac.minX - 6 : mac.maxX + 6, y: mac.midY)
                                let colour = port.internet ? Color.green : Color.secondary.opacity(0.4)
                                line(start, end)
                                    .stroke(colour, style: StrokeStyle(lineWidth: port.internet ? 3 : 1.5,
                                                                       dash: port.ip == nil ? [4, 4] : []))
                                if port.internet {
                                    ForEach([0.5, 1.0], id: \.self) { t in arrow(start, end, end, at: t).fill(colour) }
                                }
                            }
                        }
                    }
                }
                .overlayPreferenceValue(Anchors.self) { anchors in
                    GeometryReader { geometry in
                        if let from, let to, let a = anchors[from], let b = anchors[to] {
                            share(geometry[a], geometry[b], middle: geometry.size.width / 2)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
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
                Text("Vert : Internet vers le Mac · Turquoise : physique · Violet en tirets : virtuelle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .onAppear { refresh() }
        .onReceive(timer) { _ in refresh() }
    }

    private func column(_ title: String, _ list: [Port]) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.headline)
            if list.isEmpty { Text("Aucune").font(.caption).foregroundStyle(.secondary).frame(width: 186) }
            ForEach(list) { port in
                Button { pick(port.id) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: port.symbol).font(.title2)
                            .foregroundStyle(port.virtual ? Color.purple : Color.teal)
                        Text(port.virtual ? "Virtuelle" : port.name == "Network Manager" ? "Physique · clé Wi-Fi USB" : "Physique")
                            .font(.caption2.bold()).foregroundStyle(port.virtual ? Color.purple : Color.teal)
                        if port.internet { badge("Internet du Mac", .green) }
                        if port.id == from { badge("1 · Source", .blue) }
                        if port.id == to { badge("2 · Destination", .orange) }
                        Text(port.name).lineLimit(1)
                        Text("\(port.id) · \(port.ip ?? "sans adresse IP")").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 170)
                    .padding(8)
                    .background((port.virtual ? Color.purple : Color.teal).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(port.id == from ? Color.blue : port.id == to ? Color.orange
                                : (port.virtual ? Color.purple : Color.teal).opacity(0.6),
                                style: StrokeStyle(lineWidth: port.id == from || port.id == to ? 3 : 1,
                                                   dash: port.virtual ? [5, 3] : [])))
                }
                .buttonStyle(.plain)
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
    private func share(_ a: CGRect, _ b: CGRect, middle: CGFloat) -> some View {
        let leftA = a.midX < middle, leftB = b.midX < middle
        let start = CGPoint(x: leftA ? a.maxX : a.minX, y: a.midY + 12)
        let end = CGPoint(x: leftB ? b.maxX : b.minX, y: b.midY + 12)
        /* Bent toward the middle within one column, downward across. */
        let bend = leftA == leftB
            ? CGPoint(x: start.x + (leftA ? 90 : -90), y: (start.y + end.y) / 2)
            : CGPoint(x: middle, y: max(start.y, end.y) + 90)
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
            DispatchQueue.main.async {
                ports = found
                if !found.contains(where: { $0.id == from }) { from = nil; to = nil }
                if to != nil && !found.contains(where: { $0.id == to }) { to = nil }
            }
            return ""
        }) { _ in }
    }
}
