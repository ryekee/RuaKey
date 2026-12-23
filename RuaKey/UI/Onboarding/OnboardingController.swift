import AppKit
import SwiftUI

/// Input Monitoring 被明确拒绝时弹出的独立分步引导窗口。
/// 用 NSPanel(同 HUD/Confetti 的命令式套路),不进 SwiftUI Scene 图 —— 既守住「只 main + Settings
/// 两个场景」的规矩,又是真正的独立窗口。NSPanel 还能被 toggleMainWindow / 激活策略的「排除 panel」
/// 判定自动避开,不会被 ⌥⌘K(Show/Hide window 热键)误当主窗口。
@MainActor
final class OnboardingController: NSWindowController, NSWindowDelegate {
    private let onClose: () -> Void

    init(appState: AppState, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 390),
                            styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .black
        panel.isReleasedWhenClosed = false
        panel.identifier = NSUserInterfaceItemIdentifier("onboarding")
        panel.center()
        super.init(window: panel)
        panel.delegate = self
        let hosting = NSHostingView(rootView:
            OnboardingView(onClose: { [weak self] in self?.window?.close() })
                .environment(appState)
                .preferredColorScheme(.dark))
        hosting.sizingOptions = []   // 关键:别让 hosting 按内容 fitting size 反向撑大窗口
        panel.contentView = hosting
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // 红色关闭按钮 / Later 都走这里 → 标记为「本次启动已忽略」。
    func windowWillClose(_ notification: Notification) { onClose() }
}
