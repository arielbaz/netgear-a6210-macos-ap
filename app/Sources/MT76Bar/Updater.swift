// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

#if canImport(Sparkle)
import Sparkle

/// Checks for, downloads and installs updates of the app, via Sparkle.
///
/// The trust anchor is not the feed. Each disk image must carry an Ed25519
/// signature made with this project's private key, and the app inside must be
/// signed by the same Developer ID team as the copy already running, so
/// whoever controls where the feed is served cannot install anything.
///
/// The feed URL, the public key and the check interval are in Info.plist.
/// After an update the app finds the driver service older than itself and
/// offers to update it too (ServiceInstaller).
@MainActor
final class Updater: NSObject, ObservableObject {
    static let available = true

    @Published private(set) var canCheck = false
    private let reminders = UpdateReminders()
    private var controller: SPUStandardUpdaterController!
    private var observation: NSKeyValueObservation?

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true,
                                                  updaterDelegate: nil,
                                                  userDriverDelegate: reminders)
        canCheck = controller.updater.canCheckForUpdates
        observation = controller.updater.observe(\.canCheckForUpdates) { [weak self] updater, _ in
            let value = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheck = value }
        }
    }

    func check() {
        controller.checkForUpdates(nil)
    }
}

/// Gentle reminders, which Sparkle asks of every app without a Dock icon.
///
/// MT76 lives in the menu bar and may not steal focus, so a scheduled update
/// alert would open behind other windows. While an update is shown the app
/// joins the Dock, so the alert can come to the front and Command-Tab reaches
/// it, and the Dock icon is badged until the user has seen it.
final class UpdateReminders: NSObject, SPUStandardUserDriverDelegate {
    private var attentionRequest: Int?

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                   forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: false)
        // A check the user asked for already has their attention.
        guard !state.userInitiated else { return }
        NSApp.dockTile.badgeLabel = "1"
        attentionRequest = NSApp.requestUserAttention(.informationalRequest)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        clearAttention()
    }

    func standardUserDriverWillFinishUpdateSession() {
        clearAttention()
        NSApp.setActivationPolicy(.accessory)
    }

    private func clearAttention() {
        NSApp.dockTile.badgeLabel = nil
        if let attentionRequest {
            NSApp.cancelUserAttentionRequest(attentionRequest)
        }
        attentionRequest = nil
    }
}

#else

/// Builds without Sparkle (plain `swift build`, as in development) do not
/// update themselves.
@MainActor
final class Updater: ObservableObject {
    static let available = false
    let canCheck = false
    func check() {}
}

#endif
