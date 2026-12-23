import SwiftUI
import AppKit

/// 菜单栏弹窗(终端皮肤)。源真 design_system_v4 menubar-popover。
/// 分区:HEADER · 大数(TODAY/CLICKS) · 小数(PEAK/BACKSPACE/TOP KEY + Top combo/keyboard/app)
/// · SWITCHES(HUD/KPM mode/Listening) · FOOTER(Open/Settings/Quit)。
enum MenuBarSpacing {
    static let inset: CGFloat = 14
    static let rowInset: CGFloat = 8
    static let groupInset = inset - rowInset
    static let iconWidth: CGFloat = 13
    static let gap: CGFloat = 8
}

struct MenuBarRootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private let pad = MenuBarSpacing.inset

    private var denied: Bool { app.permission == .denied }
    private var clicksTotal: Int {
        app.menuToday.leftClicks + app.menuToday.rightClicks + app.menuToday.middleClicks
    }

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 0) {
            header
            hair
            if !app.timeReady {
                Text(app.timeFailure == nil ? String(localized: "Preparing activity history…") : String(localized: "History preparation paused"))
                    .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary).padding(pad)
                ProgressView(value: app.timeMigrationProgress).tint(RKColor.domKeys).padding(.horizontal, pad)
            } else {
            if denied {
                deniedBanner
                hair
            }
            bigBlock
            hair
            goalBlock
            hair
            smallBlock
            hair
            switchesZone
            hair
            }
            footer
        }
        .frame(width: 340)
        .background(RKColor.base)
    }

    private var hair: some View { Rectangle().fill(RKColor.separator).frame(height: 1) }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            brandLogo.resizable().interpolation(.none).frame(width: 18, height: 18)
            Text("RuaKey").font(RKFont.display(15)).foregroundStyle(RKColor.textPrimary)
            Spacer()
            RKStatusLamp(state: lampState)
        }
        .padding(.horizontal, pad).padding(.vertical, 10)
    }

    private var deniedBanner: some View {
        Button { app.reopenOnboarding() } label: {
            HStack(alignment: .top, spacing: 9) {
                RKIcon(name: "exclamationmark.triangle.fill", size: 14, color: RKColor.err)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Input Monitoring is off. RuaKey stores counts only. It never records typed text, and nothing leaves this Mac.")
                        .font(.system(size: 12)).foregroundStyle(RKColor.textSecondary)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Text("Set up permission →")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(RKColor.amber)
                }
            }
            .padding(pad)
            .contentShape(Rectangle())
        }
        .buttonStyle(RKIconPressStyle())
    }

    // MARK: - INFO · big block

    private var bigBlock: some View {
        HStack(alignment: .top, spacing: 0) {
            big(label: String(localized: "TODAY"), value: app.menuToday.total, unit: String(localized: "keystrokes"),
                emptyMsg: String(localized: "no keystrokes yet today"), size: 34)
            Rectangle().fill(RKColor.separator).frame(width: 1, height: 54).padding(.horizontal, 12)
            big(label: String(localized: "CLICKS"), value: clicksTotal, unit: String(localized: "L + M + R"),
                emptyMsg: String(localized: "no clicks yet"), size: 28)
        }
        .padding(.horizontal, pad).padding(.top, pad).padding(.bottom, 12)
    }

    private func big(label: String, value: Int, unit: String, emptyMsg: String, size: CGFloat) -> some View {
        let isEmpty = value == 0
        return VStack(alignment: .leading, spacing: 4) {
            Text("// \(label)").font(RKFont.mono(10)).tracking(1.5).foregroundStyle(RKColor.textTertiary)
            Text(value.formatted(.number))
                .font(RKFont.display(size))
                .foregroundStyle(isEmpty ? RKColor.textTertiary : RKColor.amber)
                .shadow(color: isEmpty ? .clear : RKColor.amber.opacity(0.3), radius: 4)
                .lineLimit(1)
                .contentTransition(.numericText())
            Text(isEmpty ? "// \(emptyMsg)" : unit)
                .font(isEmpty ? RKFont.mono(10) : .system(size: 10.5))
                .foregroundStyle(RKColor.textTertiary)
                .lineLimit(1)
        }
        // 刻意固定字号(不挂 minimumScaleFactor):这个 .window 弹窗展开二级面板时整体会被重新测量,
        // minimumScaleFactor 会让大数随可用宽度重新缩放「跳字号」(用户明确不要)。代价是 8 位以上
        // (单日 100 万+ 击键,实际不可达)会被 lineLimit 截断而非缩放 —— 权衡取「不跳」。
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - GOAL · today pace vs 7-day best

    /// 与菜单栏 Goal 图标同口径:KPM = 今日峰值 / 前 6 日峰值最高、ODO = 今日总键 / 前 6 日总键最高。
    /// 进度满(≥ goal)= 创最近 7 日新高(也就是放 confetti 的那条线)。
    private var goalBlock: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Text("// GOAL").font(RKFont.mono(10)).tracking(1.5).foregroundStyle(RKColor.textTertiary)
                Spacer(minLength: 6)
                Text("today vs 7-day best").font(.system(size: 10)).foregroundStyle(RKColor.textTertiary)
            }
            // 目标缺基线(首日)时 AppState 兜底成新手目标——条恒有刻度,不再显示空条 + no baseline。
            goalBar(label: "KPM", value: app.hudPeakKPM, goal: app.goalPeakKPM,
                    live: app.isKeyboardListening ? app.liveKPM : nil, unit: "kpm",
                    starter: app.todayPriorMaxPeak7 == 0)
            goalBar(label: "ODO", value: app.hudTodayTotal, goal: app.goalTotal,
                    live: nil, unit: String(localized: "keys"), starter: app.todayPriorMaxTotal7 == 0)
        }
        .padding(.horizontal, pad).padding(.vertical, 12)
    }

    /// 一条进度行:左标签 · 右读数(value / goal)· 下方胶囊进度条。
    /// 命中目标 → 金(成就标杆)+「NEW BEST」;否则击键域色。`live` 非空时在条上画一根「此刻 KPM」竖刻。
    /// `starter` = 目标是新手兜底(缺 7 日基线):命中不算破纪录,徽标降级成 STARTER GOAL。
    @ViewBuilder
    private func goalBar(label: String, value: Int, goal: Int, live: Int?, unit: String,
                         starter: Bool = false) -> some View {
        let fill = min(Double(value) / Double(max(goal, 1)), 1)
        let hit = value >= goal
        let accent: Color = hit ? RKColor.achGold : RKColor.domKeys
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).font(RKFont.mono(10.5)).tracking(0.5).foregroundStyle(RKColor.textSecondary)
                Spacer(minLength: 6)
                if hit {
                    Text(starter ? "STARTER GOAL" : "NEW BEST")
                        .font(RKFont.mono(9)).tracking(0.5).foregroundStyle(RKColor.achGold)
                }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(value.formatted(.number))
                        .font(RKFont.mono(12)).foregroundStyle(value == 0 ? RKColor.textTertiary : accent)
                        .contentTransition(.numericText())
                    Text(" / \(goal.formatted(.number))").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                    Text(" \(unit)").font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                }
            }
            goalTrack(fill: fill, accent: accent, live: live, goal: goal)
        }
    }

    /// 胶囊轨道 + 填充(从左)+ 可选 live-KPM 竖刻(白,在琥珀/绿填充上都看得见)。
    private func goalTrack(fill: Double, accent: Color, live: Int?, goal: Int) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(RKColor.elevated).frame(height: 7)
                if fill > 0 {
                    Capsule().fill(accent).frame(width: max(2, w * fill), height: 7)
                        .shadow(color: accent.opacity(0.35), radius: 3)
                }
                if let live, goal > 0, live > 0 {
                    let lx = min(Double(live) / Double(goal), 1)
                    RoundedRectangle(cornerRadius: 1.25).fill(RKColor.textPrimary)
                        .frame(width: 2.5, height: 11)
                        .offset(x: max(0, min(w - 2.5, w * lx - 1.25)))
                }
            }
            .frame(height: 11, alignment: .leading)
        }
        .frame(height: 11)
    }

    // MARK: - INFO · small block

    private var smallBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                stat(String(localized: "PEAK")) {
                    if app.menuToday.peakKPM == 0 { dash } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(app.menuToday.peakKPM)").font(RKFont.mono(15)).foregroundStyle(RKColor.achGold)
                            Text("kpm").font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                        }
                    }
                }
                stat(String(localized: "DELETE")) {
                    if app.menuToday.total == 0 { dash } else {
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text("\(Int((app.menuToday.deleteRate * 100).rounded()))")
                                .font(RKFont.mono(15)).foregroundStyle(RKColor.textPrimary)
                            Text("%").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                        }
                    }
                }
                stat(String(localized: "TOP KEY")) {
                    if let top = topKey {
                        HStack(spacing: 6) {
                            RKKeycap(label: top.label, hot: true, width: 22, height: 22, fontSize: 11)
                            Text("×\(top.count.formatted(.number))").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                        }
                    } else { dash }
                }
            }
            .padding(.bottom, 12)
            hair
            VStack(spacing: 0) {
                listRow(icon: "command", label: String(localized: "Top combo")) {
                    if let c = app.menuToday.combosTop.first {
                        // 每个修饰键 + base 各自一个键帽(用共享 RKCombo,跟 Dashboard 一致)。
                        RKCombo(modifiers: c.modifiers, baseKey: c.baseKey, count: c.count,
                                keycapSize: 22, fontSize: 11, spacing: 4)
                    } else { comment(String(localized: "no combos yet")) }
                }
                listRow(icon: "keyboard", label: String(localized: "Top keyboard")) {
                    if let kb = app.menuToday.breakdown.first(where: { $0.keystrokes > 0 }) {
                        HStack(spacing: 8) {
                            Text(kb.displayName).font(.system(size: 12.5)).foregroundStyle(RKColor.textPrimary).lineLimit(1)
                            Text("\(Int((kb.share * 100).rounded()))%").font(RKFont.mono(11)).foregroundStyle(RKColor.amber)
                        }
                    } else { comment(String(localized: "new device, no data yet")) }
                }
                listRow(icon: "macwindow", label: String(localized: "Top app")) {
                    if let a = app.menuToday.appsToday.first {
                        HStack(spacing: 8) {
                            Text(a.displayName).font(.system(size: 12.5)).foregroundStyle(RKColor.textPrimary).lineLimit(1)
                            Text("\(Int((appShare(a) * 100).rounded()))%").font(RKFont.mono(11)).foregroundStyle(RKColor.amber)
                        }
                    } else { comment(String(localized: "no app data yet")) }
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, pad).padding(.vertical, 12)
    }

    private func stat<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(RKFont.mono(9.5)).tracking(1).foregroundStyle(RKColor.textTertiary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func listRow<C: View>(icon: String, label: String, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: MenuBarSpacing.gap) {
            RKIcon(name: icon, size: 12, color: RKColor.textTertiary, kind: .chart).frame(width: MenuBarSpacing.iconWidth)
            Text(label).font(.system(size: 12.5)).foregroundStyle(RKColor.textSecondary)
            Spacer(minLength: 8)
            content()
        }
        .frame(minHeight: 26)
    }

    private var dash: some View {
        Text("—").font(RKFont.mono(15)).foregroundStyle(RKColor.textTertiary)
    }

    private func comment(_ s: String) -> some View {
        Text("// \(s)").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
    }

    /// Top app 在「今日各 app 击键」里的占比(跟 Top keyboard 的 share 同口径:分母是被统计到的
    /// 各 app 击键之和)。
    private func appShare(_ a: AppShare) -> Double {
        let total = app.menuToday.appsToday.reduce(0) { $0 + $1.keystrokes }
        return total > 0 ? Double(a.keystrokes) / Double(total) : 0
    }

    /// 今日最常按的物理键(Keyboard page)。
    private var topKey: (label: String, count: Int)? {
        guard let k = app.menuToday.keyHeatmap.filter({ $0.usagePage == 0x07 }).max(by: { $0.count < $1.count }),
              k.count > 0 else { return nil }
        return (HIDUsageMapper.baseKeyLabel(usagePage: k.usagePage, usage: k.usage), k.count)
    }

    // MARK: - SWITCHES

    private var switchesZone: some View { MenuBarControls() }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 2) {
            footBtn(icon: "macwindow", String(localized: "Show Main Window")) {
                openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut("o", modifiers: .command)
            footBtn(icon: "gearshape", String(localized: "Settings")) {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            if !AppState.isBriefPreview && !AppState.isRunningTests {
                footBtn(icon: "arrow.triangle.2.circlepath", String(localized: "Check for updates")) {
                    NSApp.activate(ignoringOtherApps: true)
                    AppUpdater.shared.checkForUpdates()
                }
            }
            footBtn(icon: "power", String(localized: "Quit"), danger: true) { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, MenuBarSpacing.groupInset).padding(.vertical, 8)
    }

    private func footBtn(icon: String, _ title: String, danger: Bool = false,
                         action: @escaping () -> Void) -> some View {
        FootButton(icon: icon, title: title, danger: danger, action: action)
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

    private var brandLogo: Image { BrandAssets.logoAmber }   // 静态缓存,body 重算不再碰磁盘
}

/// footer 按钮 —— hover 抬一档背景(对齐设计稿)。
private struct FootButton: View {
    let icon: String
    let title: String
    var danger: Bool = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let c = danger ? RKColor.err : (hover ? RKColor.textPrimary : RKColor.textSecondary)
        Button(action: action) {
            HStack(spacing: MenuBarSpacing.gap) {
                RKIcon(name: icon, size: 13, color: c).frame(width: MenuBarSpacing.iconWidth)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(c)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MenuBarSpacing.rowInset).padding(.vertical, 7)
            .rkRowHover(lit: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(RKIconPressStyle())
        .onHover { hover = $0 }
    }
}
