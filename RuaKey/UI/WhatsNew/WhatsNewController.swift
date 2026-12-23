import AppKit
import SwiftUI

/// Automatic and manual requests share one panel and one unread state.
@MainActor
@Observable
final class WhatsNewController: NSObject, NSWindowDelegate {
    private struct Notice {
        let build: Int
        let fromVersion: String?
        let toVersion: String
        let sections: [(kind: String, lines: [WhatsNewLine])]
    }

    private let defaults: UserDefaults
    private let lastShownKey = "whatsNewLastShownBuild"
    private var pending: Notice?
    var hasUnread: Bool { pending != nil }
    @ObservationIgnored private(set) var panel: NSPanel?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func handleLaunch(_ launch: RuaKeyLaunch,
                      current: Int? = Int(Bundle.main.buildNumber),
                      versions: [WhatsNewVersion] = WhatsNew.load()) {
        guard let current, panel == nil else { return }
        let last = defaults.object(forKey: lastShownKey) as? Int
        let updates = last.map { WhatsNew.versions(in: versions, after: $0, upTo: current) } ?? []
        let sections = WhatsNew.mergeByKind(updates)
        switch WhatsNew.decide(lastShown: last, current: current, hasContentInRange: !sections.isEmpty) {
        case .none:
            return
        case .advance(let build):
            defaults.set(build, forKey: lastShownKey)
        case .show(let from, let to):
            pending = Notice(build: to, fromVersion: versions.first { $0.build == from }?.version,
                             toVersion: updates.first { $0.build == to }?.version ?? Bundle.main.shortVersion,
                             sections: sections)
            // A login item waits until the main window opens. Sparkle restarts
            // deliberately suppress that window, so show the panel independently.
            if launch != .login { showPendingIfNeeded() }
        }
    }

    func showPendingIfNeeded() {
        guard panel == nil, let pending else { return }
        present(pending, automatic: true)
    }

    func showCurrent() {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        if let pending {
            present(pending, automatic: false)
            return
        }
        let versions = WhatsNew.load()
        let cur = Int(Bundle.main.buildNumber) ?? .max
        let entry = versions.filter { $0.build <= cur }.max(by: { $0.build < $1.build })
                    ?? versions.max(by: { $0.build < $1.build })
        guard let entry else { return }
        present(Notice(build: entry.build, fromVersion: nil, toVersion: entry.version,
                       sections: WhatsNew.mergeByKind([entry])), automatic: false)
    }

    private func present(_ notice: Notice, automatic: Bool) {
        // "system" 语言:段标题(catalog)跟随 Bundle 本地化,正文也要跟上,否则半英半译。
        let raw = defaults.string(forKey: "appLanguage") ?? "en"
        let lang = (raw == "system") ? (Bundle.main.preferredLocalizations.first ?? "en") : raw
        let content = WhatsNewView(
            sections: notice.sections, fromVersion: notice.fromVersion, toVersion: notice.toVersion, language: lang,
            onOK: { [weak self] in self?.panel?.performClose(nil) }
        )
        let panel = Self.makePanel(automatic: automatic)
        panel.contentView = NSHostingView(rootView: content)
        panel.delegate = self
        panel.center()
        self.panel = panel
        if automatic && !NSApp.isActive {
            panel.orderFrontRegardless()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPanel, closing === panel else { return }
        panel = nil
        guard let pending else { return }
        if defaults.integer(forKey: lastShownKey) < pending.build {
            defaults.set(pending.build, forKey: lastShownKey)
        }
        self.pending = nil
    }

    private static func makePanel(automatic: Bool) -> NSPanel {
        var style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if automatic { style.insert(.nonactivatingPanel) }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: style,
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = NSColor(RKColor.base)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.level = .floating
        panel.hidesOnDeactivate = false
        return panel
    }
}
