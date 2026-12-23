import AppKit
import SwiftUI

/// Mark upgrades on the About screen. Only an explicit request opens a window.
@MainActor
final class WhatsNewController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var onCloseWork: (() -> Void)?
    private let lastShownKey = "whatsNewLastShownBuild"

    func checkForNotes() -> Bool {
        guard let current = Int(Bundle.main.buildNumber) else { return false }
        let versions = WhatsNew.load()
        let defaults = UserDefaults.standard
        let lastShown = defaults.object(forKey: lastShownKey) as? Int
        let inRange = lastShown.map { WhatsNew.versions(in: versions, after: $0, upTo: current) } ?? []

        switch WhatsNew.decide(lastShown: lastShown, current: current, hasContentInRange: !inRange.isEmpty) {
        case .none:
            break
        case .advance(let build):
            defaults.set(build, forKey: lastShownKey)
        case .show:
            return true
        }
        return false
    }

    /// On request, include all updates since the last visit.
    func showCurrent() {
        let versions = WhatsNew.load()
        let cur = Int(Bundle.main.buildNumber) ?? .max
        if let last = UserDefaults.standard.object(forKey: lastShownKey) as? Int, last < cur {
            let updates = WhatsNew.versions(in: versions, after: last, upTo: cur)
            if !updates.isEmpty {
                present(sections: WhatsNew.mergeByKind(updates),
                        fromVersion: versions.first { $0.build == last }?.version,
                        toVersion: Bundle.main.shortVersion, onClose: {})
                UserDefaults.standard.set(cur, forKey: lastShownKey)
                return
            }
        }
        // build ≤ 当前的最高一条；再兜底为最新一条。
        let entry = versions.filter { $0.build <= cur }.max(by: { $0.build < $1.build })
                    ?? versions.max(by: { $0.build < $1.build })
        guard let entry else { return }
        present(sections: WhatsNew.mergeByKind([entry]),
                fromVersion: nil, toVersion: entry.version, onClose: {})
    }

    private func present(sections: [(kind: String, lines: [WhatsNewLine])],
                         fromVersion: String?, toVersion: String,
                         onClose: @escaping () -> Void) {
        onCloseWork?()          // 前一个面板还开着就先落它的水位线写入(orderOut 不触发 windowWillClose)
        onCloseWork = nil
        panel?.orderOut(nil)
        // "system" 语言:段标题(catalog)跟随 Bundle 本地化,正文也要跟上,否则半英半译。
        let raw = UserDefaults.standard.string(forKey: "appLanguage") ?? "en"
        let lang = (raw == "system") ? (Bundle.main.preferredLocalizations.first ?? "en") : raw
        let content = WhatsNewView(
            sections: sections, fromVersion: fromVersion, toVersion: toVersion, language: lang,
            onOK: { [weak self] in self?.panel?.performClose(nil) }
        )
        let panel = Self.makePanel()
        panel.contentView = NSHostingView(rootView: content)
        panel.delegate = self
        panel.center()
        self.onCloseWork = onClose
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        onCloseWork?()
        onCloseWork = nil
        panel = nil
    }

    private static func makePanel() -> NSPanel {
        // .titled + fullSizeContentView 拿标准圆角；藏掉三颗红绿灯 → 只留 OK/Esc（贴截图，纯 OK 收尾）。
        // 仍保 .closable，performClose 才有效。
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView],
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
        panel.level = .floating
        panel.hidesOnDeactivate = false
        return panel
    }
}
