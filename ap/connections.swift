// SPDX-License-Identifier: GPL-3.0-or-later
// Every link plugged into the Mac, drawn around it, with or without an address.
import SwiftUI
import SystemConfiguration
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

/// What an arrow really does once applied.
enum LinkAction: Equatable {
    case priority(service: String)                  // interface → Mac
    case share(service: String, device: String)     // interface → key, as access point
    case unsupported(String)

    var summary: String {
        switch self {
        case .priority(let service): return "Le Mac prend Internet par « \(service) »."
        case .share(let service, _): return "Internet de « \(service) » diffusé en Wi-Fi par la clé."
        case .unsupported(let why): return why
        }
    }
}

/// Applies an arrow, checks that it works, and puts things back if it does not.
enum LinkRunner {
    struct Before {
        var order: [String]
        var apRunning: Bool
        var clientRunning: Bool
        var mode: Int
    }

    static func reorder(_ order: [String], run: (String, [String]) -> String) {
        _ = run("/usr/sbin/networksetup", ["-ordernetworkservices"] + order)
    }

    static func defaultDevice(run: (String, [String]) -> String) -> String? {
        run("/sbin/route", ["-n", "get", "default"]).split(separator: "\n")
            .first { $0.contains("interface:") }?.split(separator: " ").last.map(String.init)
    }

    /// Waits for the default route to be on the device and to reach the Internet.
    static func online(_ device: String, seconds: Int, run: (String, [String]) -> String) -> Bool {
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        while Date() < end {
            if defaultDevice(run: run) == device,
               run("/sbin/ping", ["-c", "1", "-t", "2", "1.1.1.1"]).contains(" 0.0% packet loss") {
                return true
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return false
    }
}

/// Posts a notification as soon as macOS reports that an interface, an address
/// or the default route changed.
final class NetworkWatcher {
    static let changed = Notification.Name("networkChanged")
    static let shared = NetworkWatcher()
    private var store: SCDynamicStore?

    private init() {
        store = SCDynamicStoreCreate(nil, "NetworkManager" as CFString, { _, _, _ in
            NotificationCenter.default.post(name: NetworkWatcher.changed, object: nil)
        }, nil)
        guard let store else { return }
        let patterns = ["State:/Network/Global/IPv4",
                        "State:/Network/Interface/.*/(Link|IPv4|AirPort)"]
        SCDynamicStoreSetNotificationKeys(store, nil, patterns as CFArray)
        SCDynamicStoreSetDispatchQueue(store, .main)
    }
}

private struct Link: Hashable, Identifiable {
    var from: String
    var to: String
    var id: String { from + ">" + to }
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
    /// The first card clicked, waiting for the second.
    @State private var from: String?
    @State private var links: [Link] = []
    @State private var applied: Link?
    @State private var failed: Link?
    @State private var working = false
    @State private var outcome = ""
    @State private var before: LinkRunner.Before?
    private static let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

    private func port(_ id: String?) -> Port? { ports.first { $0.id == id } }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top) {
                Text("Clique le départ puis l'arrivée, trace la flèche, puis « Appliquer ».")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { refresh() } label: { Label("Actualiser", systemImage: "arrow.clockwise") }
                    .help("Actualiser les interfaces")
            }
            ScrollView {
                HStack(alignment: .center, spacing: 44) {
                    devices
                    column("Interfaces", ports)
                    Button { pick("mac") } label: {
                        VStack {
                            Image(systemName: "laptopcomputer").font(.system(size: 40))
                            Text("Mac").font(.caption)
                        }
                        .padding(6)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.blue, lineWidth: from == "mac" ? 3 : 0))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                        ForEach(links) { link in
                            if let a = anchors[link.from], let b = anchors[link.to] {
                                share(geometry[a], geometry[b], applied: link == applied, failed: link == failed)
                            }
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
            if !links.isEmpty {
                ForEach(links) { link in
                    let action = action(for: link)
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(title(link.from)) → \(title(link.to))")
                            Text(action.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if link == applied {
                            badge("Active", .green)
                        } else {
                            if case .unsupported = action {} else {
                                Button("Appliquer") { apply(link) }.disabled(working || applied != nil)
                            }
                            Button { links.removeAll { $0 == link } } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless)
                                .disabled(working)
                        }
                    }
                }
            } else {
                Text("Vert : Internet vers le Mac · Turquoise : interface matérielle · Violet en tirets : virtuelle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if working { ProgressView("Application et vérification…").controlSize(.small) }
            if !outcome.isEmpty { Text(outcome).font(.callout).foregroundStyle(failed == nil ? Color.secondary : Color.red) }
            if !links.isEmpty || before != nil {
                Button("Tout réinitialiser") { reset() }.disabled(working)
            }
        }
        .padding()
        .onAppear {
            _ = NetworkWatcher.shared
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NetworkWatcher.changed)) { _ in refresh() }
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
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.blue, lineWidth: from == key.id ? 3 : 0))
                .shadow(color: .blue.opacity(0.7), radius: 6)
                .contentShape(Rectangle())
                .onTapGesture { pick(key.id) }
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
                        if port.id == from { badge("Départ", .blue) }
                        Text(port.name).lineLimit(1)
                        Text("\(port.id) · \(port.up ? (port.ip ?? "sans adresse IP") : "désactivée ou sans lien")").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 150)
                    .padding(8)
                    .background((port.virtual ? Color.purple : Color.teal).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(port.id == from ? Color.blue
                                : (port.virtual ? Color.purple : Color.teal).opacity(0.6),
                                style: StrokeStyle(lineWidth: port.id == from ? 3 : 1,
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
    private func share(_ a: CGRect, _ b: CGRect, applied: Bool, failed: Bool) -> some View {
        let dx = b.midX - a.midX, dy = b.midY - a.midY, length = max(1, hypot(dx, dy))
        let bend = CGPoint(x: (a.midX + b.midX) / 2 - dy / length * 90,
                           y: (a.midY + b.midY) / 2 + dx / length * 90)
        let start = edge(a, toward: bend), end = edge(b, toward: bend)
        let colours = Gradient(colors: failed ? [.red, .red] : [.blue, .orange])
        let paint = LinearGradient(gradient: colours, startPoint: .top, endPoint: .bottom)
        return ZStack {
            Path { path in
                path.move(to: start)
                path.addQuadCurve(to: end, control: bend)
            }
            .stroke(paint, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: applied ? [] : [9, 7]))
            Circle().fill(Color.blue).frame(width: 11, height: 11).position(start)
            arrow(start, bend, end, at: 0.35).fill(Color.blue)
            arrow(start, bend, end, at: 0.65).fill(Color.orange)
            arrow(start, bend, end, at: 1).fill(Color.orange)
        }
    }

    /// Where the line from the card's centre to the point leaves the card.
    private func edge(_ rect: CGRect, toward point: CGPoint) -> CGPoint {
        let dx = point.x - rect.midX, dy = point.y - rect.midY
        let t = min(1, 1 / max(abs(dx) / (rect.width / 2), abs(dy) / (rect.height / 2), 0.001))
        return CGPoint(x: rect.midX + dx * t, y: rect.midY + dy * t)
    }

    private func title(_ id: String) -> String {
        id == "mac" ? "Mac" : port(id)?.name ?? keys.first { $0.id == id }?.name ?? id
    }

    private func action(for link: Link) -> LinkAction {
        let source = link.from == "mac" ? ports.first(where: \.internet) : port(link.from)
        let toKey = keys.contains { $0.id == link.to && $0.service != nil }
            || port(link.to)?.name == "Network Manager"
        guard let source, !source.virtual, source.id.hasPrefix("en") else {
            return .unsupported("Pas encore possible depuis ce départ.")
        }
        guard source.up, source.ip != nil else { return .unsupported("« \(source.name) » n'a pas de connexion.") }
        if link.to == "mac" { return .priority(service: source.name) }
        guard toKey else { return .unsupported("Pas encore possible vers cette arrivée.") }
        if source.name == "Network Manager" { return .unsupported("La clé ne peut pas recevoir et diffuser à la fois.") }
        if !model.helped { return .unsupported("Installe d'abord le service (diffusion sans mot de passe).") }
        return .share(service: source.name, device: source.id)
    }

    private func apply(_ link: Link) {
        let action = action(for: link)
        let device: String
        let service: String
        switch action {
        case .priority(let name): service = name; device = port(link.from)?.id ?? ""
        case .share(let name, let id): service = name; device = id
        case .unsupported: return
        }
        let model = model
        let state = LinkRunner.Before(order: ServiceOrder.names { model.run($0, $1) },
                                      apRunning: model.running, clientRunning: model.clientRunning, mode: model.mode)
        guard state.order.contains(service) else { outcome = "Service « \(service) » introuvable."; return }
        working = true
        failed = nil
        outcome = ""
        before = state
        let sharing: Bool = { if case .share = action { return true } else { return false } }()
        DispatchQueue.global(qos: .userInitiated).async {
            let run: (String, [String]) -> String = { model.run($0, $1) }
            LinkRunner.reorder([service] + state.order.filter { $0 != service }, run: run)
            var good = LinkRunner.online(device, seconds: 15, run: run)
            if good && sharing {
                /* An access point already up keeps its old source: restart it. */
                if state.apRunning {
                    DispatchQueue.main.sync { model.stop() }
                    Thread.sleep(forTimeInterval: 4)
                }
                DispatchQueue.main.sync { model.mode = 0; model.start() }
                good = false
                for _ in 0..<30 where !good {
                    Thread.sleep(forTimeInterval: 1)
                    good = !run("/usr/bin/pgrep", ["-x", "hostapd"]).isEmpty
                }
                /* It must still be up, with the Mac online, a moment later. */
                Thread.sleep(forTimeInterval: 8)
                good = good && !run("/usr/bin/pgrep", ["-x", "hostapd"]).isEmpty
                    && LinkRunner.online(device, seconds: 10, run: run)
            }
            DispatchQueue.main.async {
                working = false
                if good {
                    applied = link
                    outcome = "Liaison vérifiée."
                } else {
                    failed = link
                    restore(state, sharing: sharing)
                    outcome = "Échec : pas de connexion vérifiée. Réglages précédents rétablis."
                    before = nil
                }
                refresh()
            }
        }
    }

    private func restore(_ state: LinkRunner.Before, sharing: Bool) {
        let model = model
        LinkRunner.reorder(state.order) { model.run($0, $1) }
        guard sharing else { return }
        model.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            model.mode = state.mode
            if state.apRunning { model.start() } else if state.clientRunning { model.startClient() }
        }
    }

    private func reset() {
        if let state = before {
            let sharing = applied.map { if case .share = action(for: $0) { return true } else { return false } } ?? false
            restore(state, sharing: sharing)
        }
        before = nil
        applied = nil
        failed = nil
        outcome = ""
        links = []
        from = nil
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
        guard let start = from else { from = id; return }
        from = nil
        let link = Link(from: start, to: id)
        if start != id && !links.contains(link) { links.append(link) }
    }

    private func refresh() {
        let model = model
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Port.connected { model.run($0, $1) }
            let plugged = Key.plugged { model.run($0, $1) }
            let first = ServiceOrder.names { model.run($0, $1) }.first == "Network Manager"
            DispatchQueue.main.async {
                /* The driver extension's interface stays in macOS without a
                   key: it leads nowhere then, so it is not shown. */
                let driven = plugged.contains { $0.service != nil }
                let found = found.filter { driven || $0.name != "Network Manager" }
                ports = found
                keys = plugged
                if !switching { keyFirst = first }
                let ids = Set(found.map(\.id) + plugged.map(\.id) + ["mac"])
                if let start = from, !ids.contains(start) { from = nil }
                /* The active link stays listed so that it can be undone. */
                links.removeAll { $0 != applied && (!ids.contains($0.from) || !ids.contains($0.to)) }
            }
        }
    }
}
