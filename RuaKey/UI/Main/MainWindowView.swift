import SwiftUI
import AppKit

enum MainView: String, CaseIterable, Identifiable, Hashable {
    case dashboard, records, heatmap, mouse, apps, sources, fingerprint, rhythm, balance
    var id: String { rawValue }
    var label: String {
        switch self {
        case .dashboard: return String(localized: "Dashboard")
        case .records:   return String(localized: "Records")
        case .heatmap:   return String(localized: "Heatmap")
        case .mouse:     return String(localized: "Mouse")
        case .apps:      return String(localized: "Apps")
        case .sources:   return String(localized: "Keyboards")
        case .fingerprint: return String(localized: "Fingerprint")
        case .rhythm:      return String(localized: "Rhythm")
        case .balance:     return String(localized: "Balance")
        }
    }
    /// Both the page selector and the command palette use this list.
    var rangeChoices: [(ViewRange, String)] {
        switch self {
        case .dashboard, .records, .balance: return []
        case .rhythm: return [(.week, String(localized: "Week")), (.biweek, String(localized: "Bi-week")),
                              (.month, String(localized: "Month")), (.all, String(localized: "All"))]
        case .heatmap, .mouse, .apps, .sources, .fingerprint:
            return [(.day, String(localized: "Day")), (.week, String(localized: "Week")),
                    (.month, String(localized: "Month")), (.all, String(localized: "All"))]
        }
    }

    /// 侧栏图标固定轮廓，选中状态由颜色和背景区分。
    var symbol: String {
        switch self {
        case .dashboard: return "command.square"
        case .records:   return "trophy"
        case .heatmap:   return "app.background.dotted"
        case .mouse:     return "magicmouse"
        case .apps:      return "app"
        case .sources:   return "zr.button.roundedtop.horizontal"
        case .fingerprint: return "hand.raised.fingers.spread"
        case .rhythm:      return "cup.and.heat.waves"
        case .balance:     return "circle.lefthalf.filled.inverse"
        }
    }
}

struct MainWindowView: View {
    @Environment(AppState.self) private var app
    @State private var showDatePicker = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    private var selection: MainView {
        get { MainView(rawValue: app.mainSelection) ?? .dashboard }
        nonmutating set { app.mainSelection = newValue.rawValue }
    }

    var body: some View {
        // 不用 NavigationSplitView —— 它在 macOS 26 会给侧栏套一圈悬浮圆角面板(且收起按钮难去)。
        // 侧栏本就固定不可收起,直接 HStack 平铺:扁平侧栏 + 一条右分隔线,完全自控。
        HStack(spacing: 0) {
            sidebar
                .frame(width: 210)
            VStack(spacing: 0) {
                if app.timeReady {
                    header
                    if let failure = app.timeFailure {
                        HStack {
                            Text("Time update paused · Pending activity is retained")
                            Spacer()
                            Button("Retry") { app.observeTime(.clockTick(at: .now, context: app.systemTimeContext())) }
                        }.font(RKFont.mono(11)).foregroundStyle(RKColor.stPaused)
                            .padding(12).help(failure)
                    }
                    if app.selectedDayCoverageIncomplete {
                        Text("Activity coverage is incomplete · Some historical detail or pending activity cannot be recovered")
                            .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
                    }
                    detailContent
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(app.timeFailure == nil ? String(localized: "PREPARING ACTIVITY HISTORY") : String(localized: "HISTORY PREPARATION PAUSED"))
                            .font(RKFont.display(20)).foregroundStyle(RKColor.domKeys)
                        Text("Your existing counts are preserved. Tracking starts when preparation finishes.")
                            .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
                        if let failure = app.timeFailure {
                            Button("Retry") { app.beginTimeStartup() }.help(failure)
                        } else {
                            ProgressView(value: app.timeMigrationProgress).tint(RKColor.domKeys)
                            Text(app.timeMigrationProgress, format: .percent.precision(.fractionLength(0)))
                                .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
                        }
                    }.padding(24).rkPanel().padding(20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .padding(.top, 28)        // 标题栏没了,把 header 压到和侧栏 logo 同一水平线
            // 800:既保证 Overview 在最小宽度时是 3 列(可用 ~760,放不下第 4 列),
            // 又让固定宽 ~707 的年历(ACTIVITY CALENDAR)在面板内放得下不被裁。
            .frame(minWidth: 800, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity, alignment: .top)
            .background(RKColor.base)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RKColor.base)
        .ignoresSafeArea()
        .onAppear {
            app.openMainWindow = { openWindow(id: "main") }
            app.mainContentDidAppear()
        }
        .onDisappear { app.mainContentDidDisappear() }
        .overlay {
            if app.paletteVisible {
                CommandPaletteView()
                    .transition(.opacity)
            }
        }
        .background {
            Button("Toggle command palette") {
                app.paletteVisible.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)
            .opacity(0)
            .accessibilityHidden(true)
            .frame(width: 0, height: 0)
        }
        .focusEffectDisabled()
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // logo
            HStack(spacing: 9) {
                brandLogo
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 24, height: 24)
                Text("RuaKey")
                    .font(RKFont.display(17))
                    .tracking(0.8)
                    .foregroundStyle(RKColor.amber)
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 14)

            // nav
            VStack(spacing: 2) {
                ForEach([MainView.dashboard, .records, .heatmap, .fingerprint, .rhythm, .balance, .mouse, .apps, .sources]) { item in
                    navRow(item)
                }
                Spacer().frame(height: 10)
                settingsButton
            }

            Spacer(minLength: 0)

            // HUD 快捷开关(放在状态灯上方)
            hudToggle

            // status at bottom — 点击 = 暂停 / 恢复。布局对齐导航行:圆点落在 18 宽的图标槽里
            // (中位线和上面各 icon 对齐),文字标签和导航文字左对齐。
            VStack(spacing: 0) {
                Rectangle().fill(RKColor.separator).frame(height: 1)
                Button {
                    // 已授权:点 = 暂停/恢复;未授权时进入权限引导。
                    if app.permission == .granted {
                        app.isMonitoring ? app.stop() : app.start()
                    } else {
                        app.reopenOnboarding()
                    }
                } label: {
                    HStack(spacing: 9) {
                        Circle()
                            .fill(lampState.color)
                            .frame(width: 8, height: 8)
                            .shadow(color: lampState.glows ? lampState.color.opacity(0.7) : .clear,
                                    radius: lampState.glows ? 4 : 0)
                            .frame(width: 18)
                        Text(lampState.label)
                            .font(.system(size: 13))
                            .foregroundStyle(RKColor.textTertiary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .rkSidebarRow()
                .disabled(!app.timeReady || app.permission == .unknown)
                .help(app.permission == .granted
                      ? (app.isMonitoring ? "Pause keystroke capture" : "Resume keystroke capture")
                      : "Set up permission →")
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 38)        // 给悬浮的红绿灯留出空间
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RKColor.base)
        // 扁平侧栏:只在右缘留一条分隔线,去掉系统那圈悬浮圆角描边
        .overlay(alignment: .trailing) {
            Rectangle().fill(RKColor.separator).frame(width: 1)
        }
        .ignoresSafeArea()
        // 启动时窗口高度 0→720 撑开 Spacer,会把底部 hudToggle 从中部「滑落」到底——那是窗口
        // 出现动画带起的隐式动画。侧栏本就无意做动画,整株关掉,布局一步到位、不掉落。
        .transaction { $0.animation = nil }
    }

    private var hudToggle: some View {
        Button { app.hudVisible.toggle() } label: {
            HStack(spacing: 9) {
                RKIcon(name: app.hudVisible ? "lightswitch.on.square.fill" : "lightswitch.off.square.fill", size: 15,
                       color: app.hudVisible ? RKColor.amber : RKColor.textSecondary)
                    .frame(width: 18)
                Text("Show HUD")
                    .font(.system(size: 13, weight: app.hudVisible ? .semibold : .regular))
                    .foregroundStyle(app.hudVisible ? RKColor.amber : RKColor.textSecondary)
                Spacer(minLength: 0)
                Circle()
                    .fill(app.hudVisible ? RKColor.amber : Color.clear)
                    .overlay(Circle().strokeBorder(app.hudVisible ? Color.clear : RKColor.border, lineWidth: 1))
                    .frame(width: 7, height: 7)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .rkSidebarRow(active: app.hudVisible)
    }

    /// sidebar 设置入口 —— 打开独立 ⌘, 窗口（不再是 detail 页）。
    private var settingsButton: some View {
        Button { openSettings() } label: {
            HStack(spacing: 9) {
                RKIcon(name: "gearshape", size: 15, color: RKColor.textSecondary).frame(width: 18)
                Text("Settings").font(.system(size: 13)).foregroundStyle(RKColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .rkSidebarRow()
    }

    private func navRow(_ item: MainView) -> some View {
        let active = selection == item
        return Button {
            selection = item
        } label: {
            HStack(spacing: 9) {
                RKIcon(name: item.symbol, size: 15,
                       color: active ? RKColor.amber : RKColor.textSecondary)
                    .frame(width: 18)
                Text(item.label)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(active ? RKColor.amber : RKColor.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .rkSidebarRow(active: active)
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

    // MARK: - Header bar

    private var header: some View {
        @Bindable var app = app
        return RKHeaderBar(title: selection.label, subtitle: subtitle, center: {
            // Range 段控(Day/Week/Month/All)居中,影响整个 tab。只在接了窗口聚合的 tab 显示。
            if rangeSelectorVisible {
                RKSegmented(selection: $app.viewRange, options: rangeOptions)
            }
        }, trailing: {
            if showsDateNav {
                dateNavigator
            }
        })
    }

    private var rangeSelectorVisible: Bool { !selection.rangeChoices.isEmpty }
    private var rangeOptions: [(ViewRange, String)] { selection.rangeChoices }

    /// 当前 tab 的有效 range:接了 range 的 tab 用 `viewRange`,Dashboard 固定按天。
    private var effectiveRange: ViewRange { rangeSelectorVisible ? app.viewRange : .day }

    /// 日期/周期导航:Dashboard 始终(按天);range tab 在 All 档隐藏(全历史无锚点)。
    private var showsDateNav: Bool {
        switch selection {
        case .dashboard, .balance: return true
        case .records:   return false
        case .heatmap, .mouse, .apps, .sources, .fingerprint, .rhythm: return app.viewRange != .all
        }
    }

    private var subtitle: String? {
        if selection == .records { return String(localized: "All time") }
        // The range control and date navigator already identify longer periods.
        guard effectiveRange == .day else { return nil }
        return app.isViewingToday
            ? String(localized: "Today · \(TimePresentation.date(app.statisticalToday, calendar: app.statisticalCalendar))")
            : TimePresentation.date(app.selectedDate, style: .complete, calendar: app.statisticalCalendar)
    }

    private var dateNavigator: some View {
        let range = effectiveRange
        let atCurrent = app.isViewingCurrentPeriod(range: range)
        return HStack(spacing: 4) {
            if !atCurrent {
                todayPill
            }
            RKIconButton(systemImage: "chevron.left") { app.stepRange(by: -1, range: range) }
            dateButton
            RKIconButton(systemImage: "chevron.right", disabled: !app.canStepForward(range: range)) { app.stepRange(by: 1, range: range) }
        }
    }

    /// 「跳回含今天的周期」pill —— 文案随 range:Today / This week / This month。
    private var currentPeriodLabel: String {
        switch effectiveRange {
        case .day, .all: return String(localized: "Today")
        case .week:      return String(localized: "This week")
        case .biweek:    return String(localized: "Last 2 wks")
        case .month:     return String(localized: "This month")
        }
    }

    /// 日期按钮显示的周期文案:Day=具体日、Week="May 25–31"、Month="May 2026"。
    private var periodLabel: String {
        let range = effectiveRange
        let anchor = app.selectedDate
        switch range {
        case .day, .all:
            return TimePresentation.monthDay(anchor, calendar: app.statisticalCalendar)
        case .month:
            return TimePresentation.monthYear(anchor, calendar: app.statisticalCalendar)
        case .week, .biweek:
            let w = range.window(anchor: anchor, calendar: app.statisticalCalendar)
            let cal = app.statisticalCalendar
            let last = cal.date(byAdding: .day, value: -1, to: w.end) ?? w.end
            let sameMonth = cal.isDate(w.start, equalTo: last, toGranularity: .month)
            let startStr = TimePresentation.monthDay(w.start, calendar: cal)
            let endStr = sameMonth ? String(cal.component(.day, from: last)) : TimePresentation.monthDay(last, calendar: cal)
            return String(localized: "\(startStr)–\(endStr)")
        }
    }

    private var todayPill: some View {
        Button { app.goToToday() } label: {
            HStack(spacing: 5) {
                RKIcon(name: "arrow.counterclockwise", size: 10, color: RKColor.amber)
                Text(currentPeriodLabel).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(RKColor.amber)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(RKColor.amber.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(RKColor.amber.opacity(0.4), lineWidth: 1))
        }
        .buttonStyle(RKIconPressStyle())
        .help("Jump to current period")
    }

    private var dateButton: some View {
        Button { showDatePicker.toggle() } label: {
            HStack(spacing: 6) {
                RKIcon(name: "calendar", size: 10, color: RKColor.amber)
                Text(periodLabel)
                    .font(RKFont.mono(11))
                    .foregroundStyle(RKColor.textPrimary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)   // 周区间文案不换行
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minWidth: 76)
            .background(RoundedRectangle(cornerRadius: 4).fill(RKColor.elevated))
            .overlay(RoundedRectangle(cornerRadius: 4)
                .strokeBorder(showDatePicker ? RKColor.borderStrong : RKColor.border, lineWidth: 1))
        }
        .buttonStyle(RKIconPressStyle())
        .popover(isPresented: $showDatePicker, arrowEdge: .bottom) {
            RKCalendarPopover(selected: app.selectedDate, highlightRange: effectiveRange, calendar: app.statisticalCalendar, today: app.statisticalToday, latestSelectable: app.latestSelectableDay) { date in
                app.setSelectedDate(date)
                showDatePicker = false
            }
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - Detail content

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .dashboard: DashboardView()
        case .records:   RecordsView()
        case .heatmap:   KeyboardHeatmapPageView()
        case .mouse:     MouseView()
        case .apps:      AppsView()
        case .sources:   SourcesView()
        case .fingerprint: FingerprintView()
        case .rhythm:      RhythmView()
        case .balance:     BalanceView()
        }
    }
}
