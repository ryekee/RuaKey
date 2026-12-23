import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - General

enum IconPlacement: Hashable {
    case dock, menu, both

    init(dock: Bool, menu: Bool) {
        self = dock && menu ? .both : (menu ? .menu : .dock)
    }

    var showsDock: Bool { self != .menu }
    var showsMenu: Bool { self != .dock }
}

struct GeneralSettingsTab: View {
    @Environment(AppState.self) private var app
    @State private var activeShortcut: String?
    @State private var showLanguageRelaunchAlert = false

    /// UI 语言选项。语言名用 endonym(母语自称),不随界面语言翻译 —— 只有 System 是普通文案。
    private static let languageOptions: [(value: String, label: String)] = [
        ("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"),
        ("ja", "日本語"), ("system", String(localized: "System")),
    ]

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 24) {
            settingsGroup(String(localized: "Capture")) {
                settingsRow(String(localized: "Listening")) { RKStatusLamp(state: lampState) }
                settingsRow(String(localized: "Start listening on launch")) { settingsToggle($app.startMonitoringOnLaunch) }
                settingsRow(String(localized: "Launch RuaKey at login"), last: true) { settingsToggle($app.loginItemEnabled) }
                // 用户在系统设置 ▸ 登录项里禁用了 RuaKey → SMAppService 进 requiresApproval,
                // 这里的开关会静默弹回 off。给出原因 + 直达按钮,别让用户对着开关干瞪眼。
                if LoginItemController.status == .requiresApproval {
                    HStack(spacing: 6) {
                        RKIcon(name: "exclamationmark.triangle.fill", size: 10, color: RKColor.stPaused)
                        Text("Blocked in System Settings ▸ Login Items")
                            .font(RKFont.mono(11)).foregroundStyle(RKColor.stPaused)
                        Button("Open…") { SMAppService.openSystemSettingsLoginItems() }
                            .buttonStyle(.plain)
                            .font(RKFont.mono(11)).foregroundStyle(RKColor.amber)
                    }
                    .padding(.top, 2)
                }
            }
            settingsGroup(String(localized: "Language")) {
                settingsRow(String(localized: "App language"), last: true) {
                    RKSegmented(selection: $app.appLanguage, options: Self.languageOptions)
                }
            }
            // 换语言 → 弹窗给「立即重启 / 稍后」(CFBundle 启动即缓存语言,只能重启换)。
            // 弹窗流程与擦除数据的 confirmationDialog 同一套 native 交互,不再用行内小字提示。
            .onChange(of: app.appLanguage) { _, newValue in
                if newValue != app.launchAppLanguage { showLanguageRelaunchAlert = true }
            }
            .alert("Relaunch to switch language?", isPresented: $showLanguageRelaunchAlert) {
                Button("Relaunch Now") { app.relaunchApp() }
                Button("Later", role: .cancel) {}
            }
            settingsGroup(String(localized: "Statistics")) {
                settingsRow(String(localized: "Delete rate counts"), last: true) {
                    RKSegmented(selection: $app.deleteRateMode, options: [
                        (.backspaceOnly, String(localized: "⌫ only")), (.allDeletes, String(localized: "⌫ + ⌦")),
                    ])
                    .help("⌦ = fn + delete")
                }
            }
            settingsGroup(String(localized: "Shortcuts")) {
                ShortcutRecorder(id: "listening", title: String(localized: "Toggle listening"), spec: $app.hotkeyToggleListening,
                                 others: [app.hotkeyToggleHUD, app.hotkeyShowHideWindow],
                                 showModeToggle: true, mode: $app.hotkeyToggleListeningMode,
                                 activeID: $activeShortcut)
                Rectangle().fill(RKColor.separator).frame(height: 1)
                ShortcutRecorder(id: "hud", title: String(localized: "Toggle HUD"), spec: $app.hotkeyToggleHUD,
                                 others: [app.hotkeyToggleListening, app.hotkeyShowHideWindow],
                                 mode: .constant("single"), activeID: $activeShortcut)
                Rectangle().fill(RKColor.separator).frame(height: 1)
                ShortcutRecorder(id: "window", title: String(localized: "Show / Hide window"), spec: $app.hotkeyShowHideWindow,
                                 others: [app.hotkeyToggleListening, app.hotkeyToggleHUD],
                                 mode: .constant("single"), activeID: $activeShortcut)
            }
            settingsGroup(String(localized: "App icons")) {
                settingsRow(String(localized: "Show in")) {
                    RKSegmented(selection: Binding(
                        get: { IconPlacement(dock: app.showDockIcon, menu: app.showMenuBarIcon) },
                        set: { placement in
                            // Make the new entry available before hiding the previous one.
                            if placement.showsDock { app.showDockIcon = true }
                            if placement.showsMenu { app.showMenuBarIcon = true }
                            if !placement.showsDock { app.showDockIcon = false }
                            if !placement.showsMenu { app.showMenuBarIcon = false }
                        }
                    ), options: [(.dock, "Dock"), (.menu, String(localized: "Menu bar")), (.both, String(localized: "Both"))])
                }
                if app.showMenuBarIcon {
                    menuBarReadoutPicker()
                    Rectangle().fill(RKColor.separator).frame(height: 1)
                }
                appIconPicker()
            }
            settingsGroup(String(localized: "Celebrations")) {
                settingsRow(String(localized: "Milestone Confetti"),
                            sub: String(localized: "Full-screen confetti when today beats your 7-day best in total keystrokes or peak KPM"),
                            last: true) {
                    if app.milestonesEnabled {
                        Button { app.fireConfetti() } label: {
                            Text("Preview").font(.system(size: 12)).foregroundStyle(RKColor.amber)
                        }.buttonStyle(.plain)
                    }
                    settingsToggle($app.milestonesEnabled)
                }
            }
        }
    }

    // 菜单栏读数选择器 —— 每个模式一行,带该模式真实的菜单栏渲染预览,点选切换。
    @ViewBuilder
    private func menuBarReadoutPicker() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Menu bar shows").font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
            HStack(spacing: 10) {
                menuBarReadoutCell(.iconOnly, String(localized: "Icon"))
                menuBarReadoutCell(.kpm, "KPM")
                menuBarReadoutCell(.today, String(localized: "Today"))
                menuBarReadoutCell(.lastKey, String(localized: "Key"))
                menuBarReadoutCell(.goal, String(localized: "Goal"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private func menuBarReadoutCell(_ mode: AppState.MenuBarReadout, _ label: String) -> some View {
        let selected = app.menuBarReadout == mode
        return Button {
            app.menuBarReadout = mode
        } label: {
            HStack(spacing: 7) {
                Image(nsImage: Self.menuBarPreview(mode))
                    .renderingMode(.template)
                    .foregroundStyle(selected ? RKColor.amber : RKColor.textSecondary)
                    .frame(height: 16)
                Text(label).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? RKColor.amber : RKColor.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(selected ? RKColor.amber.opacity(0.10) : RKColor.elevated))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? RKColor.amber : RKColor.border, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(SegmentPressStyle())
    }

    /// 各模式的菜单栏预览图(与真实渲染同一套 MenuBarImageRenderer;template,按 selected 染色)。
    private static func menuBarPreview(_ mode: AppState.MenuBarReadout) -> NSImage {
        switch mode {
        case .iconOnly: return MenuBarImageRenderer.image(icon: previewIcon, text: nil, font: RKFont.nsCondensed(14))
        case .kpm:      return MenuBarImageRenderer.image(icon: nil, text: "120", font: RKFont.nsCondensed(14))
        case .today:    return MenuBarImageRenderer.image(icon: nil, text: "1.2k", font: RKFont.nsCondensed(14))
        case .lastKey:  return MenuBarImageRenderer.image(icon: nil, text: "A", font: RKFont.nsCondensed(14))
        case .goal:     return MenuBarImageRenderer.goalBars([0.62, 0.45])
        }
    }

    private static let previewIcon: NSImage = {
        let img = (Bundle.main.url(forResource: "menubar-normal", withExtension: "png", subdirectory: "Brand")
            ?? Bundle.main.url(forResource: "menubar-normal", withExtension: "png"))
            .flatMap { NSImage(contentsOf: $0) } ?? NSImage()
        img.isTemplate = true
        img.size = NSSize(width: 18, height: 18)
        return img
    }()

    // App 图标选择器：点选切 Dock / ⌘-Tab 图标(运行时;Finder .app 图标不变)。
    @ViewBuilder
    private func appIconPicker() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dock icon style")
                .font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 14) {
                ForEach(AppState.appIconOptions) { opt in appIconCell(opt) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private func appIconCell(_ opt: AppState.AppIconOption) -> some View {
        let selected = app.appIconName == opt.id
        return Button {
            app.appIconName = opt.id
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let img = BrandAssets.appIcon(opt.id) {
                        Image(nsImage: img).resizable().interpolation(.high)
                    } else {
                        RoundedRectangle(cornerRadius: 12).fill(RKColor.elevated)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? RKColor.amber : RKColor.border, lineWidth: selected ? 2 : 1))
                Text(opt.label)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? RKColor.amber : RKColor.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SegmentPressStyle())
    }

    private var lampState: RKStatusLamp.State {
        switch app.permission {
        case .granted:
            if !app.isMonitoring { return .paused }
            return app.isKeyboardListening ? .listening : .idle
        case .denied:  return .denied
        case .unknown: return .idle
        }
    }
}

// MARK: - Privacy & Data

struct PrivacyDataSettingsTab: View {
    @Environment(AppState.self) private var app
    @State private var showEraseConfirm = false
    @State private var showExportRangeDialog = false
    private var busy: Bool { app.erasingStats || app.exportingStats || !app.timeReady }
    private var canExport: Bool { !busy && app.lifetimeTotal > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            settingsGroup(String(localized: "Permission")) {
                settingsRow(String(localized: "Input Monitoring"), sub: app.permission == .denied
                    ? String(localized: "Required to count new keystrokes. Existing history stays on this Mac.") : nil) {
                    permissionChip
                }
                settingsLinkRow(String(localized: "System Settings"), icon: "arrow.up.forward.app") {
                    app.openSystemSettings()
                }
                settingsLinkRow(String(localized: "Install location"), sub: installDir, icon: "folder", last: true) {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
            }
            if app.permission == .denied {
                Text("// after granting permission, quit and relaunch RuaKey. macOS won't enable it for the running process")
                    .font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary).padding(.leading, 4)
            }
            settingsGroup(String(localized: "Data")) {
                settingsLinkRow(String(localized: "Export keyboard statistics"), sub: String(localized: "CSV · stays on this Mac"),
                                icon: "square.and.arrow.up", hint: "chevron.right") {
                    showExportRangeDialog = true
                }
                .disabled(!canExport)
                .opacity(canExport ? 1 : 0.4)
                if app.exportingStats {
                    ProgressView("Exporting…").controlSize(.small).padding(12)
                } else if let folder = app.statsExportFolder {
                    settingsLinkRow(String(localized: "Show in Finder"), sub: folder.lastPathComponent, icon: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
                if app.eraseOutcome == .cleanupPending {
                    Text("Data erased. Finishing cleanup…").padding(12)
                } else if app.eraseOutcome == .erased {
                    Text("Data erased. Restarting…").padding(12)
                } else if app.erasingStats {
                    ProgressView("Erasing…").controlSize(.small).padding(12)
                } else {
                    settingsLinkRow(String(localized: "Erase all data"), icon: "trash", hint: nil,
                                    destructive: true, last: true) { showEraseConfirm = true }
                        .disabled(busy)
                        .opacity(busy ? 0.4 : 1)
                }
            }
        }
        .onChange(of: app.requestStatsExport, initial: true) { _, requested in
            guard requested else { return }
            app.requestStatsExport = false
            if canExport { showExportRangeDialog = true }
        }
        .confirmationDialog("Erase all RuaKey data?", isPresented: $showEraseConfirm, titleVisibility: .visible) {
            Button("Erase", role: .destructive) {
                Task { await app.eraseAllData() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keyboard, mouse, app and activity history and keyboard groups will be permanently deleted. CSV files cannot restore them. RuaKey will restart.")
        }
        .alert("Erase failed", isPresented: Binding(get: { app.eraseOutcome == .unchanged }, set: { if !$0 { app.eraseOutcome = nil } }),
               actions: { Button("OK") { app.eraseOutcome = nil } },
               message: { Text("No data was erased.") })
        .confirmationDialog("Export CSV", isPresented: $showExportRangeDialog, titleVisibility: .visible) {
            Button("Today") { runExport(range: .today) }
            Button("Last 7 days") { runExport(range: .last7d) }
            Button("Last 30 days") { runExport(range: .last30d) }
            Button("All time") { runExport(range: .all) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Export failed", isPresented: Binding(get: { app.statsExportError != nil }, set: { if !$0 { app.statsExportError = nil } }),
               actions: { Button("OK") { app.statsExportError = nil } }, message: { Text(app.statsExportError ?? "") })
    }

    private var permissionChip: some View {
        Group {
            switch app.permission {
            case .granted: RKChip(text: String(localized: "Granted"), tint: RKColor.stLive)
            case .denied:  RKChip(text: String(localized: "Denied"), tint: RKColor.err)
            case .unknown: RKChip(text: String(localized: "Unknown"), tint: RKColor.textTertiary)
            }
        }
    }

    private var installDir: String { Bundle.main.bundleURL.deletingLastPathComponent().path }

    private enum ExportRange { case today, last7d, last30d, all }

    private func runExport(range: ExportRange) {
        guard canExport else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Export")
        panel.message = String(localized: "Choose a location for a new folder with three CSV files.")
        guard panel.runModal() == .OK, let dir = panel.url, canExport else { return }
        let url = dir.appendingPathComponent(defaultFilename(for: range))
        let interval = dateInterval(for: range)
        let container = DataStore.shared.container
        let rollingDays: Int? = range == .last7d ? 7 : range == .last30d ? 30 : nil
        app.exportingStats = true
        app.statsExportFolder = nil
        app.statsExportError = nil
        Task { @MainActor [app] in
            defer { app.exportingStats = false }
            do {
                let files = try await Task.detached(priority: .userInitiated) {
                    try Exporter.writeAll(container: container, range: interval, baseURL: url, rollingDays: rollingDays)
                }.value
                app.statsExportFolder = files.first?.deletingLastPathComponent()
            } catch {
                app.statsExportError = error.localizedDescription
            }
        }
    }

    private func dateInterval(for range: ExportRange) -> DateInterval {
        let cal = app.statisticalCalendar
        let endOfToday = cal.date(byAdding: .day, value: 1, to: app.statisticalToday) ?? app.statisticalToday
        switch range {
        case .today:  return DateInterval(start: app.statisticalToday, end: endOfToday)
        case .last7d: return DateInterval(start: cal.date(byAdding: .day, value: -7, to: endOfToday) ?? endOfToday, end: endOfToday)
        case .last30d:return DateInterval(start: cal.date(byAdding: .day, value: -30, to: endOfToday) ?? endOfToday, end: endOfToday)
        case .all:    return DateInterval(start: .distantPast, end: .distantFuture)
        }
    }

    private func defaultFilename(for range: ExportRange) -> String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        let suffix: String
        switch range {
        case .today: suffix = "today"; case .last7d: suffix = "7d"
        case .last30d: suffix = "30d"; case .all: suffix = "all"
        }
        return "ruakey-\(suffix)-\(df.string(from: .now)).csv"
    }
}

// MARK: - About

/// 身份簇居中(logo → 字标 → tagline),信息区面板化(VERSION / UPDATES / LICENSES 三个
/// settingsGroup,与其他 tab 同构)——2026-07-12 用户定,替换早先「全居中悬浮」版式。
struct AboutSettingsTab: View {
    @Environment(AppState.self) private var app
    @State private var showLicenses = false
    // AppUpdater 不是 @Observable(值直通 Sparkle 的 SPUUpdater),直接绑它的属性 SwiftUI
    // 感知不到变化 → 开关点了不动、上次检查时间不刷新。用 @State 镜像,写时双写。
    @State private var autoChecks = AppUpdater.shared.automaticallyChecks
    @State private var lastCheck = AppUpdater.shared.lastCheckDate

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // 身份簇:logo → 字标 → tagline(仍居中,About 的仪式感)
            VStack(spacing: 0) {
                brandLogo
                    .resizable().interpolation(.none)
                    .frame(width: 84, height: 84)
                Spacer().frame(height: 16)
                Text("RuaKey")
                    .font(RKFont.display(28))
                    .foregroundStyle(RKColor.textPrimary)
                Spacer().frame(height: 8)
                Text("Knows how you type, never what you type.")
                    .font(RKFont.display(15))
                    .foregroundStyle(RKColor.amber)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)

            settingsGroup(String(localized: "Version")) {
                settingsRow(String(localized: "Version")) {
                    Text(verbatim: "\(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))")
                        .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
                }
                settingsRow(String(localized: "Built"), last: true) {
                    Text(verbatim: Self.buildDateString)
                        .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
                }
            }
            settingsGroup(String(localized: "Updates")) {
                if !AppState.isBriefPreview && !AppState.isRunningTests {
                    settingsRow(String(localized: "Automatically check for updates")) {
                        settingsToggle(Binding(get: { autoChecks },
                                               set: { autoChecks = $0; AppUpdater.shared.automaticallyChecks = $0 }))
                    }
                    settingsLinkRow(String(localized: "Check for updates"), sub: lastCheckSub,
                                    icon: "arrow.triangle.2.circlepath", hint: "chevron.right") {
                        AppUpdater.shared.checkForUpdates()
                        // Sparkle 在检查启动后才更新 lastUpdateCheckDate,稍后回读一次刷新文案。
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(2))
                            lastCheck = AppUpdater.shared.lastCheckDate
                        }
                    }
                }
                settingsLinkRow(String(localized: "What's New"), icon: "sparkles",
                                value: app.hasUnreadWhatsNew ? String(localized: "New") : nil, hint: "chevron.right", last: true) {
                    if app.whatsNewController == nil { app.whatsNewController = WhatsNewController() }
                    app.whatsNewController?.showCurrent()
                    app.hasUnreadWhatsNew = false
                }
            }
            settingsGroup(String(localized: "Licenses")) {
                settingsLinkRow(String(localized: "Open-source licenses"), icon: "doc.text",
                                hint: "chevron.right", last: true) {
                    showLicenses = true
                }
            }
        }
        .sheet(isPresented: $showLicenses) { LicensesView() }
        .onAppear {
            autoChecks = AppUpdater.shared.automaticallyChecks
            lastCheck = AppUpdater.shared.lastCheckDate
        }
    }

    private var lastCheckSub: String {
        if let d = lastCheck {
            return String(localized: "Last checked \(d.formatted(date: .abbreviated, time: .shortened))")
        }
        return String(localized: "Not checked yet")
    }

    private var brandLogo: Image { BrandAssets.logoAmber }   // 静态缓存,body 重算不再碰磁盘

    /// 构建时间 = 可执行文件修改时间(发布构建即打包时间)。ISO 风机器读数,免掉英文 'at' 的本地化问题。
    private static var buildDateString: String {
        let date: Date = {
            if let url = Bundle.main.executableURL,
               let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let d = attrs[.modificationDate] as? Date {
                return d
            }
            return Date()
        }()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: date)
    }
}
