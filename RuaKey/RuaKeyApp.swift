import SwiftUI
import AppKit
import Carbon.HIToolbox
import Sparkle

enum RuaKeyLaunch {
    case foreground, login, updateRestart

    static let updateKey = "backgroundUpdateRestartAt"

    static func reason(loginItem: Bool, update: Date?, now: Date = .now) -> Self {
        if let update, (0..<300).contains(now.timeIntervalSince(update)) { return .updateRestart }
        return loginItem ? .login : .foreground
    }

    @MainActor static var isLoginItem: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == AEKeyword(keyAELaunchedAsLogInItem)
            || event?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem)) != nil
    }

    @MainActor static let initial = reason(
        loginItem: isLoginItem, update: UserDefaults.standard.object(forKey: updateKey) as? Date)

    // A login event can arrive later than SwiftUI's initial scene decision.
    @MainActor static func resolved(silentLaunch: Bool = false) -> Self {
        if initial != .foreground { return initial }
        return silentLaunch || isLoginItem ? .login : .foreground
    }
}


final class RuaKeyAppDelegate: NSObject, NSApplicationDelegate {
    /// 由 AppState.init 注入 —— @NSApplicationDelegateAdaptor 模式下 delegate 拿不到
    /// SwiftUI @State 持有的 AppState,Quit 排水(applicationShouldTerminate)需要它。
    @MainActor static weak var sharedAppState: AppState?

    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.sharedAppState?.silentLaunch = RuaKeyLaunch.resolved() != .foreground
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        RecordSpriteSelfCheck.run()
        RecordPlaceSelfCheck.run()
        ShibaSelfCheck.run()
        WhatsNewSelfCheck.run()
        #endif
        RKFont.registerBundledFonts()
        NSApp.appearance = NSAppearance(named: .darkAqua)   // 强制深色,不跟随系统
        let launch = RuaKeyLaunch.resolved(silentLaunch: Self.sharedAppState?.silentLaunch == true)
        let background = launch != .foreground
        Self.sharedAppState?.silentLaunch = background
        if background {
            // macOS may deliver the login Apple event after SwiftUI creates its scene.
            Self.sharedAppState?.hideInitialMainWindow()
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        if !AppState.isRunningTests && !AppState.isBriefPreview {
            UserDefaults.standard.removeObject(forKey: RuaKeyLaunch.updateKey)
            NotificationCenter.default.addObserver(forName: .SUUpdaterWillRestart,
                                                    object: nil, queue: .main) { _ in
                UserDefaults.standard.set(Date(), forKey: RuaKeyLaunch.updateKey)
            }
            _ = AppUpdater.shared
            if !background { Self.sharedAppState?.requestNotificationAuthorizationIfNeeded() }
        }
        // Leave the initial scene graph update before creating/layouting the HUD hosting view.
        // Until then preference didSets cannot create a HUDController, so restoration is inert.
        DispatchQueue.main.async {
            if background { Self.sharedAppState?.hideInitialMainWindow() }
            // Sparkle 静默重启也要等窗口和 Dock 状态确定后再恢复上次选中的样式。
            Self.sharedAppState?.applyAppIcon()
            Self.sharedAppState?.completeHUDStartup()
            if !AppState.isRunningTests && !AppState.isBriefPreview {
                Self.sharedAppState?.whatsNewController.handleLaunch(launch)
            }
            #if DEBUG
            if AppState.timePreviewMode != nil { Self.sharedAppState?.showTimePreview() }
            else if AppState.isBriefPreview { Self.sharedAppState?.showBriefPreview() }
            #endif
        }
    }

    /// 关闭主窗口不退出 App —— 留在后台(菜单栏 / Dock 重新打开)。这让「关窗即后台运行」
    /// 在 `.regular`(Dock 图标常驻)和 `.accessory`(无 Dock 图标)两种模式下都成立。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Quit 前先排掉聚合器/监视器里没 flush 的最后一批数据(≤5s 键击桶、≤60s 活跃秒与
    /// 前台窗口)——aggregator 的 flush 是 async,不拦一下每次退出固定丢这截。
    /// drain 自带 2s 超时,不会卡住退出。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app = Self.sharedAppState else { return .terminateNow }
        app.drainBeforeTerminate {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Other windows (including settings and panels) say nothing about the main scene.
        guard let openMainWindow = Self.sharedAppState?.openMainWindow else { return true }
        openMainWindow()
        return false
    }
}

@main
struct RuaKeyApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(RuaKeyAppDelegate.self) var delegate
    @State private var appState = AppState()

    var body: some Scene {
        Window("RuaKey", id: "main") {
            MainWindowView()
                .environment(appState)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)   // 去掉标题栏文字 + sidebar 切换按钮,红绿灯悬浮在内容上
        .defaultLaunchBehavior(RuaKeyLaunch.initial == .foreground ? .automatic : .suppressed)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1080, height: 720)
        // Install the action even when a Sparkle restart suppresses the initial window.
        .onChange(of: ObjectIdentifier(appState), initial: true) { [openWindow] in
            appState.openMainWindow = { openWindow(id: "main") }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            #if DEBUG
            if AppState.isBriefPreview {
            CommandMenu("Brief Preview") {
                Button("Show sample Brief") { appState.showBriefPreview() }
                    .keyboardShortcut("b", modifiers: [.command, .option, .shift])
                    .disabled(!AppState.isBriefPreview)
                Button("Dismiss sample Brief") {
                    if let id = appState.briefPresentation.visible?.id { appState.dismissBrief(id: id) }
                }.disabled(!AppState.isBriefPreview)
            }
            }
            #endif
        }

        MenuBarExtra(isInserted: Binding(
            get: { appState.showMenuBarIcon },
            set: { appState.showMenuBarIcon = $0 }
        )) {
            MenuBarRootView()
                .environment(appState)
                .preferredColorScheme(.dark)
        } label: {
            MenuBarLabel()
                .environment(appState)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsWindowView()
                .environment(appState)
                .preferredColorScheme(.dark)
        }
    }
}

/// 菜单栏按设置显示状态图标、实时读数或目标进度，系统按菜单栏明暗自动染色。
/// 正常监听时显示像素 R，暂停或拒绝授权时切换为相应的状态图标。
private struct MenuBarLabel: View {
    @Environment(AppState.self) private var app

    var body: some View {
        Image(nsImage: composed)
            .renderingMode(.template)
            .accessibilityLabel("RuaKey")
    }

    /// 按读数模式合成菜单栏图。访问到的 app 属性会被 @Observable 跟踪 → 变化时自动重建。
    /// 仅 iconOnly 模式显示状态图标。
    private var composed: NSImage {
        if app.menuBarReadout == .goal {
            // 左 = KPM Goal:今日峰值 / 目标。右 = odo Goal:今日总键 / 目标。
            // 目标 = 前 6 日最高,缺基线(首日)时 AppState 兜底成新手目标——恒 > 0,条不再恒空。
            let kpmFill = Double(app.hudPeakKPM) / Double(app.goalPeakKPM)
            let odoFill = Double(app.hudTodayTotal) / Double(app.goalTotal)
            return MenuBarImageRenderer.goalBars([kpmFill, odoFill])
        }
        let statusIcon = app.menuBarReadout == .iconOnly ? Self.icon(named: iconName) : nil
        return MenuBarImageRenderer.image(icon: statusIcon, text: readoutText, font: RKFont.nsCondensed(14))
    }

    /// 读数文本(iconOnly → nil)。各分支只访问自己需要的属性,iconOnly 不会订阅 KPM 等高频值。
    private var readoutText: String? {
        switch app.menuBarReadout {
        case .iconOnly: return nil
        case .kpm:      return Self.compact(app.liveKPM)
        case .today:    return Self.compact(app.hudTodayTotal)
        case .lastKey:  return app.isKeyboardListening ? app.liveKeyLabel : "—"
        case .goal:     return nil   // .goal 在 composed 里先走 goalBars,这里只为穷尽
        }
    }

    /// 菜单栏空间紧:最多 3 位数,超过 999 转 "1.0k"(与 HUD 同口径)。
    private static func compact(_ v: Int) -> String {
        v < 1000 ? "\(v)" : String(format: "%.1fk", Double(v) / 1000)
    }

    private var iconName: String {
        switch app.permission {
        case .denied:  return "menubar-disabled"
        case .granted: return app.isKeyboardListening ? "menubar-normal" : "menubar-paused"
        case .unknown: return "menubar-normal"
        }
    }

    private static func icon(named name: String) -> NSImage {
        let img = (Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Brand")
            ?? Bundle.main.url(forResource: name, withExtension: "png"))
            .flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "RuaKey")
            ?? NSImage()
        img.isTemplate = true
        img.size = NSSize(width: 18, height: 18)
        return img
    }
}
