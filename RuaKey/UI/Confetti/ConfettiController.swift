import AppKit

/// 全屏彩带庆祝面板:透明、点击穿透、置顶,放一次约 `duration` 秒后自动收起。
///
/// **每块屏幕各一个 panel,同时撒。** 破纪录瞬间 RuaKey 常在后台(用户在别的 app 里打字),
/// 旧实现只往 `NSApp.keyWindow?.screen ?? NSScreen.main` 单块屏放 —— 多显示器下经常放到
/// 用户没在看的那块屏,表现为「彩带逻辑跑了、却什么都没看到」。改成覆盖当前所有屏。
///
/// 渲染走 `ConfettiLayerView`(CAEmitterLayer / Core Animation),不再用 SwiftUI 的
/// TimelineView+Canvas —— 后者在非 key 的 NSPanel 里不驱动逐帧动画(见 ConfettiLayerView 注释)。
@MainActor
final class ConfettiController {
    private var panels: [NSPanel] = []
    private var closeWork: DispatchWorkItem?
    private let duration: Double = 2.6

    /// 放一次彩带 —— 覆盖**当前所有屏幕**,不论 RuaKey 是否在前台。
    /// `origin` = 用户设置的 HUD 位置,作为每块屏上的彩带发射起点。
    func celebrate(origin corner: AppState.HUDCorner) {
        closeWork?.cancel()
        rebuildPanels()                                  // 屏幕可能插拔过,每次按当前屏重建
        for panel in panels {
            panel.orderFrontRegardless()                 // 后台也能浮出
            (panel.contentView as? ConfettiLayerView)?.burst(duration: duration, corner: corner)
        }
        let work = DispatchWorkItem { [weak self] in
            self?.panels.forEach { $0.orderOut(nil) }
        }
        closeWork = work
        // 留够时间让自由落体落到屏幕底部再收(重力调缓后落得更久)。
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 3.6, execute: work)
    }

    /// 按当前屏幕集合重建 panel:一屏一个,各撒各的彩带。
    private func rebuildPanels() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.map { screen in
            let panel = Self.makePanel()
            panel.setFrame(screen.frame, display: false)
            panel.contentView = ConfettiLayerView(frame: NSRect(origin: .zero, size: screen.frame.size))
            return panel
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver          // 盖在所有窗口(含菜单栏)之上,短暂即收
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true     // 点击穿透,不打断用户
        return panel
    }
}
