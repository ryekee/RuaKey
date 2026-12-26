import Sparkle
import SwiftUI

/// Sparkle remains the only network client. Notes arrive inside the appcast.
@MainActor
final class AppUpdater {
    static let shared = AppUpdater()
    private let updater: SPUUpdater?

    private init() {
        guard !AppState.isBriefPreview, !AppState.isRunningTests else {
            updater = nil
            return
        }
        let driver = UpdateDriver(hostBundle: .main, delegate: nil)
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
        do { try updater?.start() }
        catch { NSLog("Sparkle startup failed: %@", error.localizedDescription) }
    }

    func checkForUpdates() { updater?.checkForUpdates() }

    var automaticallyChecks: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue }
    }

    var lastCheckDate: Date? { updater?.lastUpdateCheckDate }
}

/// Only replace the ordinary update offer. Sparkle owns checking, special
/// update policies, progress, signature validation, installation and relaunch.
@MainActor
final class UpdateDriver: SPUStandardUserDriver, NSWindowDelegate {
    private(set) var panel: NSPanel?
    private var pending: ((SPUUserUpdateChoice) -> Void)?

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard !item.isCriticalUpdate, !item.isInformationOnlyUpdate, !item.isMajorUpgrade,
              state.stage != .installing, item.releaseNotesURL == nil,
              item.itemDescription == nil || item.itemDescriptionFormat == "plain-text" else {
            super.showUpdateFound(with: item, state: state, reply: reply)
            return
        }
        // Close Sparkle's manual check progress window before showing our panel.
        super.dismissUpdateInstallation()
        present(installed: Bundle.main.shortVersion, available: item.displayVersionString,
                notes: item.itemDescription ?? "", activate: state.userInitiated, reply: reply)
    }

    func present(installed: String, available: String, notes: String, activate: Bool,
                 reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let content = NSHostingView(rootView: UpdateOffer(installed: installed, available: available,
                                                          notes: notes) { [weak self] in self?.finish($0) })
        content.safeAreaRegions = []
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.delegate = self
        window.center()
        pending = reply
        panel = window
        if activate { showUpdateInFocus() } else { window.orderFront(nil) }
    }

    private func finish(_ choice: SPUUserUpdateChoice) {
        let reply = pending
        clear()
        reply?(choice)
    }

    private func clear() {
        pending = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func windowWillClose(_ notification: Notification) { finish(.dismiss) }

    override func showUpdateInFocus() {
        guard let panel else { super.showUpdateInFocus(); return }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    override func dismissUpdateInstallation() {
        clear()
        super.dismissUpdateInstallation()
    }
}
