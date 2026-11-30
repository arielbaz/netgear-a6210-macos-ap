// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import MT76Kit

struct Snapshot: Sendable {
    var status: [String: String] = [:]
    var driver: [String: String] = [:]
    var networks: [Network] = []

    var connected: Bool { status["wpa_state"] == "COMPLETED" }
    var ssid: String? { status["ssid"].map { String(decoding: decodeSSID($0[...]), as: UTF8.self) } }
}

@MainActor
final class Model: ObservableObject {
    @Published var snapshot: Snapshot?   // nil while the daemon is not running
    @Published var busy: String?
    @Published var message: String?

    /// All daemon traffic happens here, so a slow answer never blocks the menu.
    private let queue = DispatchQueue(label: "mt76.client")
    private var timer: Timer?
    private var refreshing = false

    init() {
        refresh()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    nonisolated private static func read() -> Snapshot? {
        do {
            let client = try Client()
            return Snapshot(status: try client.status(), driver: try client.driverStatus(),
                            networks: try client.scanResults())
        } catch {
            return nil
        }
    }

    func refresh() {
        guard !refreshing, busy == nil else { return }
        refreshing = true
        queue.async {
            let snapshot = Self.read()
            Task { @MainActor in
                self.snapshot = snapshot
                self.refreshing = false
            }
        }
    }

    private func perform(_ label: String, _ work: @escaping @Sendable (Client) throws -> Void) {
        guard busy == nil else { return }
        busy = label
        message = nil
        queue.async {
            var failure: String?
            do {
                try work(try Client())
            } catch {
                failure = "\(error)"
            }
            let snapshot = Self.read()
            let result = failure
            Task { @MainActor in
                self.snapshot = snapshot
                self.message = result
                self.busy = nil
            }
        }
    }

    func scan() {
        perform("Scanning…") { _ = try $0.scan() }
    }

    func connect(_ network: Network, password: String?) {
        perform("Connecting to \(network.name)…") {
            try $0.connect(ssid: network.ssid, password: password, security: network.security)
        }
    }

    func disconnect() {
        perform("Disconnecting…") { try $0.disconnect() }
    }

    func forget(_ ssid: Data) {
        perform("Forgetting…") { _ = try $0.forget(ssid: ssid) }
    }
}
