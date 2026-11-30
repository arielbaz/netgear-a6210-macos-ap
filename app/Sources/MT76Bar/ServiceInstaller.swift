// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Installs or updates the driver service from the copy embedded in a release
/// build of the app (Contents/Resources/driver), asking for an administrator
/// password through macOS's own prompt.
@MainActor
final class ServiceInstaller: ObservableObject {
    enum State: Equatable {
        case unavailable          // a development build: nothing embedded
        case notInstalled
        case outdated(String)     // the installed version
        case current
    }

    @Published private(set) var state: State = .unavailable
    @Published private(set) var working = false
    @Published var message: String?

    static let installedVersionFile = "/usr/local/mt76/share/mt76/VERSION"

    private let script = Bundle.main.resourceURL?
        .appendingPathComponent("driver/install.sh")
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

    init() { refresh() }

    func refresh() {
        guard let script, FileManager.default.isExecutableFile(atPath: script.path) else {
            state = .unavailable
            return
        }
        guard let installed = try? String(contentsOfFile: Self.installedVersionFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !installed.isEmpty else {
            state = .notInstalled
            return
        }
        state = installed == version ? .current : .outdated(installed)
    }

    /// The service's files point at /Applications/MT76.app.
    var inApplications: Bool {
        Bundle.main.bundleURL.deletingLastPathComponent().path == "/Applications"
    }

    func install() {
        guard let script, !working else { return }
        guard inApplications else {
            message = "Move MT76 to the Applications folder, open it from there, then install."
            return
        }
        working = true
        message = nil
        // The path goes in as an argument, so no quoting can go wrong.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script (quoted form of item 1 of argv) & \" --from-app\" "
                + "with prompt \"MT76 needs an administrator password to install the "
                + "USB Wi-Fi driver.\" with administrator privileges",
            "-e", "end run",
            script.path,
        ]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        process.terminationHandler = { finished in
            let detail = String(data: errors.fileHandleForReading.readDataToEndOfFile(),
                                encoding: .utf8) ?? ""
            let status = finished.terminationStatus
            Task { @MainActor in
                self.working = false
                self.refresh()
                if status != 0 {
                    // -128: the user cancelled the password prompt.
                    self.message = detail.contains("-128") ? nil
                        : "The driver could not be installed: "
                            + detail.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        do {
            try process.run()
        } catch {
            working = false
            message = "The installer could not start: \(error.localizedDescription)"
        }
    }
}
