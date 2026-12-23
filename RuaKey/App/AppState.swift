import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import SwiftData
import UserNotifications
import os.log

@MainActor
@Observable
final class AppState {
    /// 单测宿主检测:`xcodebuild test` 以 app 为 TEST_HOST 拉起,测试进程里不该真开
    /// HID 监听(会碰 TCC)、弹 onboarding、起 HUD。测试一律自建 in-memory container,
    /// 与宿主 AppState 无关。
    nonisolated static var isBriefPreview: Bool {
        // Fail closed in every build configuration. A missing DEBUG compiler flag
        // must never turn an isolated preview into a normal database startup.
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--timezone-") || $0 == "--brief-preview" }
            || Bundle.main.bundleIdentifier != "com.ryekee.RuaKey"

    }
    nonisolated static let isRunningTests = NSClassFromString("XCTestCase") != nil

    enum PermissionState: Equatable {
        case unknown
        case granted
        case denied

        var requiresOnboarding: Bool { self == .denied }
    }

    // 用户偏好
    var startMonitoringOnLaunch: Bool {
        didSet { UserDefaults.standard.set(startMonitoringOnLaunch, forKey: "startMonitoringOnLaunch") }
    }

    /// Live KPM 计数口径(Total/Active/Effective)—— 只影响实时 KPM 显示,不动落库统计。
    var kpmMode: KPMMode = .all {
        didSet {
            UserDefaults.standard.set(kpmMode.rawValue, forKey: "kpmMode")
            monitor.aggregator.setKPMMode(kpmMode)
        }
    }

    /// Delete Rate 口径(只 ⌫ / ⌫+⌦)。改它要重算快照,让 Dashboard 卡 / 七日基线 / per-device /
    /// Records 三处的删除率同步刷新。默认 allDeletes(本次升级的新口径)。走后台快照路径
    /// (applySelectedDate,含 windowDeviceProfiles / bestDeleteRateRecord 等全部口径派生字段),
    /// **不走同步 refreshSnapshots**——那条带 lifetime 全表扫描,大库上设置窗口切个开关就冻主线程。
    var deleteRateMode: DeleteRateMode = .allDeletes {
        didSet {
            guard oldValue != deleteRateMode else { return }
            UserDefaults.standard.set(deleteRateMode.rawValue, forKey: "deleteRateMode")
            guard !restoringPrefs else { return }   // init 恢复期:bootstrapSnapshots 本就会全量算一轮
            invalidateDayCache()                    // 历史日快照缓存里存的是旧口径的删除率
            invalidateDeviceWindowCache()           // 设备画像的删除率同口径,缓存一并作废
            rebuildDaySnapshot()                    // 只重建快照;fingerprint 不吃删除率口径,不必戳
        }
    }
    /// init 偏好恢复期抑制 didSet 的重副作用(@Observable 的 init 内 didSet 会触发)。
    @ObservationIgnored var restoringPrefs = true

    var timeReady = AppState.isRunningTests || AppState.isBriefPreview
    var timeFailure: String?
    var streakIncomplete = false
    var timeTransitioning = false
    var timeMigrationProgress: Double = 0
    @ObservationIgnored var migrationProgressTask: Task<Void, Never>?
    var currentTimeAssignment: DayAssignment?
    var lastKnownDayID: UUID?
    var statisticalCalendar: Calendar { currentTimeAssignment == nil ? Calendar.current : TimeQueryContext.labelCalendar }
    var statisticalToday: Date { currentTimeAssignment?.label.labelDate ?? Calendar.current.startOfDay(for: .now) }
    @ObservationIgnored var timeCoordinator: TimeAssignmentCoordinator?
    @ObservationIgnored var timeInbox: TimeRuntimeInbox?
    @ObservationIgnored var pendingTimeObservation: Task<Void, Never>?
    @ObservationIgnored var timeObservers: [NSObjectProtocol] = []

    // 运行状态
    var permission: PermissionState = .unknown
    @ObservationIgnored var silentLaunch = false
    @ObservationIgnored var accessCheck: Task<Void, Never>?
    var hasUnreadWhatsNew = false
    var isMonitoring: Bool = false {
        didSet {
            // 暂停/停止监听 → 立刻隐藏浮动 HUD(没有实时数据,HUD 不该停留)。
            // 覆盖所有暂停路径(stop()、权限被拒回调等)。恢复监听后有键盘输入会自动重现。
            if !isMonitoring {
                hudActive = false
                liveKeyLabel = "—"
                liveKPM = 0
            }
            if oldValue != isMonitoring, !restoringPrefs {
                if isMonitoring { configureBrief() } else { resetBrief() }
                typingCompanionController?.setPointerTracking(isMonitoring)
            }
        }
    }
    /// 用户要求监听 ≠ HID manager 当前健康；UI 的 Listening 灯和实时模块使用这个派生值。
    var keyboardMonitorStatus: KeyboardMonitorStatus = .stopped {
        didSet {
            if !keyboardMonitorStatus.isHealthy { liveKeyLabel = "—" }
        }
    }
    var isKeyboardListening: Bool {
        isMonitoring && keyboardMonitorStatus.isHealthy
    }
    @ObservationIgnored var keyboardRecoveryInFlight = false
    var liveKPM: Int = 0
    var devices: [HIDDeviceInfo] = []
    // 仅作内部诊断时间戳，当前没有 UI 消费者；避免 2Hz KPM 回调触发无意义的观察通知。
    @ObservationIgnored var lastEventAt: Date?

    // MARK: - 全局快捷键(Carbon)
    /// 默认组合用 ⌥⌘ 系(2026-06-10 定),避开 ⌘⇧R/⌘⇧M 这类常见 app 内快捷键被 Carbon 全局吞掉。
    var hotkeyToggleListening = HotkeySpec(keyCode: UInt16(kVK_ANSI_R),
                                           modifiers: NSEvent.ModifierFlags([.command, .option]).rawValue) {
        didSet { guard !restoringHotkeys else { return }
                 saveHotkey(hotkeyToggleListening, "hotkeyToggleListening"); applyHotkeys() }
    }
    var hotkeyToggleListeningMode = "single" {   // "single" | "triple"(防误触)
        didSet { UserDefaults.standard.set(hotkeyToggleListeningMode, forKey: "hotkeyListeningMode") }
    }
    var hotkeyToggleHUD = HotkeySpec(keyCode: UInt16(kVK_ANSI_U),
                                     modifiers: NSEvent.ModifierFlags([.command, .option]).rawValue) {
        didSet { guard !restoringHotkeys else { return }
                 saveHotkey(hotkeyToggleHUD, "hotkeyToggleHUD"); applyHotkeys() }
    }
    var hotkeyShowHideWindow = HotkeySpec(keyCode: UInt16(kVK_ANSI_K),
                                          modifiers: NSEvent.ModifierFlags([.command, .option]).rawValue) {
        didSet { guard !restoringHotkeys else { return }
                 saveHotkey(hotkeyShowHideWindow, "hotkeyShowHideWindow"); applyHotkeys() }
    }
    /// bootstrap 恢复期间抑制 didSet 的「写回 defaults + 重注册」(@Observable 的 init 里 didSet 会触发)。
    @ObservationIgnored private var restoringHotkeys = false
    /// RegisterEventHotKey 失败的行(id 同 ShortcutRecorder:listening/hud/window)。
    /// 典型原因:组合键被别的 app 全局独占(eventHotKeyExistsErr)——只进 NSLog 用户毫无感知,
    /// 设置页按它显示「未注册」提示。
    var hotkeyFailures: Set<String> = []
    var listeningShortcutLabel: String {
        guard !hotkeyToggleListening.isEmpty, !hotkeyFailures.contains("listening") else { return "" }
        return hotkeyToggleListening.display + (hotkeyToggleListeningMode == "triple" ? " ×3" : "")
    }
    /// 快捷键录制进行中(ShortcutRecorder 置位)。录制时全局热键已挂起,期间任何 spec 写入
    /// (典型:录制行 B 时点行 A 的 Clear)触发的 didSet→applyHotkeys() 必须跳过,否则
    /// 热键被重新注册、Carbon 又在系统层吞组合键,录制当场失灵。录制结束统一恢复注册。
    @ObservationIgnored var recordingHotkeys = false
    /// 由 SwiftUI view 注入的 openWindow(id:"main") 闭包(AppState 不能直接调 openWindow)。
    @ObservationIgnored var openMainWindow: (() -> Void)?
    @ObservationIgnored var hotkeyTripleTaps: [Date] = []

    @ObservationIgnored var onboarding: OnboardingController?
    @ObservationIgnored var onboardingDismissed = false

    // MARK: - 按键音
    var typingSoundEnabled = false {
        didSet {
            UserDefaults.standard.set(typingSoundEnabled, forKey: "typingSoundEnabled")
            monitor.soundEnabled = typingSoundEnabled
            if typingSoundEnabled {
                TypingSoundPlayer.shared.muteModifiers = typingSoundMuteModifiers
                TypingSoundPlayer.shared.volume = Float(typingSoundVolume)
                TypingSoundPlayer.shared.loadPack(typingSoundPack)
                if isMonitoring { TypingSoundPlayer.shared.start() }
            } else {
                TypingSoundPlayer.shared.stop()
            }
        }
    }
    var typingSoundPack = TypingSoundPlayer.defaultPackID {
        didSet {
            UserDefaults.standard.set(typingSoundPack, forKey: "typingSoundPack")
            // 仅更新音包。试听由用户主动触发。
            if typingSoundEnabled { TypingSoundPlayer.shared.loadPack(typingSoundPack) }
        }
    }
    var typingSoundVolume: Double = 0.8 {
        didSet { UserDefaults.standard.set(typingSoundVolume, forKey: "typingSoundVolume"); TypingSoundPlayer.shared.volume = Float(typingSoundVolume) }
    }
    var typingSoundMuteModifiers = false {
        didSet { UserDefaults.standard.set(typingSoundMuteModifiers, forKey: "typingSoundMuteModifiers"); TypingSoundPlayer.shared.muteModifiers = typingSoundMuteModifiers }
    }

    /// 按键音作用域:only=白名单(只在选中键盘响)、except=黑名单(除选中键盘外都响)。
    /// rawValue 用于 UserDefaults 持久化;RKSegmented 只要 Hashable(String 自带),不需要 CaseIterable/Identifiable。
    enum SoundScope: String { case only, except }

    /// 当前作用域模式。改它会重推给 monitor。默认 except + 空集 = 现状(每把键盘都响)。
    var typingSoundScope: SoundScope = .except {
        didSet {
            UserDefaults.standard.set(typingSoundScope.rawValue, forKey: "typingSoundScope")
            applySoundScope()
        }
    }
    /// 被作用域选中的键盘 deviceKey 集合。only 模式下=允许响的；except 模式下=要静音的。
    var typingSoundScopedDevices: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(Array(typingSoundScopedDevices), forKey: "typingSoundScopedDevices")
            applySoundScope()
        }
    }

    /// 当前正在查看的「自然日」起点。永远通过 `applySelectedDate` 改(它负责触发快照重建)。
    var selectedDate: Date = Calendar.current.startOfDay(for: .now)

    /// 当前 selectedDate 是否就是今天。
    var isViewingToday: Bool {
        currentTimeAssignment.map { selectedDate == $0.label.labelDate } ?? Calendar.current.isDateInToday(selectedDate)
    }

    // 派生统计快照（写入到主线程，UI 直接读）—— 反映 selectedDate
    var dailyTotals: DailyTotals = .init()
    var breakdown: [KeyboardBreakdown] = []
    var combosTop: [ComboTop] = []
    var weeklyAverage: Int = 0
    /// 当天「per-app × 时间」堆叠时间线 —— 给 Dashboard 的 Activity by App 图。
    var appTimeline: AppTimelineSeries = .empty
    var kpmActivity: KPMActivitySeries = .empty
    var hourlyTotals: [Int] = Array(repeating: 0, count: 24)
    var peakKPM: Int = 0
    /// 所看日的 forward-delete(⌦)计数(读 `DailySummary.forwardDeletes`)——与 `dailyTotals.backspaces`
    /// 一起按 `deleteRateMode` 组合出 Delete Rate。桶里没有这个量,故单独走快照字段。
    var forwardDeletes: Int = 0
    /// 峰值达成时刻 + 那一刻在打字的 app（Dashboard 的 Peak KPM 卡片右侧展示）。纯派生。
    var peakMoment: PeakMoment? = nil
    // Dashboard ▸ Records 的全历史成就(纯派生,不随 selectedDate)。
    var peakKPMRecord: PeakKPMRecord? = nil
    var bestDeleteRateRecord: DeleteRateRecord? = nil

    // Records 页扩展成就（refreshRecords 填，全历史、与 selectedDate 无关）
    var totalActiveDays: Int = 0
    var streakStartDay: Date? = nil
    var peakClickDay: DailyCount? = nil
    var peakScrollDay: DailyCount? = nil
    var peakActiveDay: DailyCount? = nil
    var peakIdleDay: DailyCount? = nil
    var lifetimeActiveTime: TimeInterval = 0
    var lifetimeIdleTime: TimeInterval = 0
    var topKeyboards: [TopKeyboardRecord] = []
    var topApps: [TopAppRecord] = []
    var topScreens: [TopScreenRecord] = []
    var periodRecords: PeriodRecords = .init()
    var recordDayContexts: [Date: DayContext] = [:]   // 4 个 peak-day 记录日 → 当日键盘/app 明细（hover）
    /// 世代号:擦除数据时 +1,作废在途的 Records 页后台计算(同 fingerprintGeneration)。
    @ObservationIgnored var recordsGeneration = 0

    /// 当前口径下所看日的"删除"计数 / 占比 —— Dashboard 的 Delete Rate 卡用。口径公式集中在 `DailyTotals`。
    var deleteCount: Int { dailyTotals.deleteCount(forwardDeletes: forwardDeletes, mode: deleteRateMode) }
    var deleteRate: Double { dailyTotals.deleteRate(forwardDeletes: forwardDeletes, mode: deleteRateMode) }
    /// 今日「实时 KPM(滚动 60s)」达到过的最高值 —— 让 Peak 即刻跟随实时读数,
    /// 而不是等某个整分钟桶恰好累积到那么高(滚动窗常跨分钟,分钟桶峰值会偏低)。新一天清零。
    var todayLivePeak: Int = 0
    /// 上次判定的「自然日」起点;用于检测午夜跨日并自动滚到新的一天。
    var lastKnownToday: Date = Calendar.current.startOfDay(for: .now)

    // T1.1 — range totals
    var lifetimeTotal: Int = 0
    /// 设置页成员检查使用的 raw 历史累计量。Identity 只改变展示投影，不改底层 deviceKey 数据。
    var rawKeyboardLifetimeTotals: [String: Int] = [:]
    /// Lifetime 纯字母区按键总和（DailySummary.letters 上卷）。CJK「字数」口径的分子，
    /// 只随 invariants 路径（bootstrap / 60s refreshInvariants）更新——不进 5s hot 路径。
    var lifetimeLetters: Int = 0
    var lifetimeScroll: Int = 0
    var lifetimeClicks: Int = 0
    var lifetimeFirstDay: Date?
    var sevenDayTotal: Int = 0
    var thirtyDayTotal: Int = 0

    // T1.2 — history
    var dailyHistory7: [DailyCount] = []
    var peakKPMHistory7: [DailyCount] = []   // 7 天每日 Peak KPM(含当天)—— Dashboard GOAL 卡用
    var dailyHistory30: [DailyCount] = []
    var monthlyHistory12: [DailyCount] = []
    /// 全历史按月(lifetime 档的 Keys over time)。
    var monthlyHistoryAll: [DailyCount] = []
    /// RHYTHM 区段的 hour-of-day / day-of-week —— **随顶部 viewRange/selectedDate 窗口聚合**
    /// (不同于今天口径的 hourlyTotals)。hourly 扫桶、较重,在后台算。
    var historyHourly: [Int] = Array(repeating: 0, count: 24)
    var historyWeekday: [Int] = Array(repeating: 0, count: 7)
    var punchcard: [[Int]] = Array(repeating: Array(repeating: 0, count: 24), count: 7)
    var rhythmActiveSeconds: Int = 0
    var rhythmIdleSeconds: Int = 0
    var rhythmActiveTrend: [DailyCount] = []   // per-day active seconds across the window (day + seconds)
    var rhythmDaily: [DailyCount] = []         // per-day keystroke totals over the window (Keys-over-time; empty in All → 用按月)
    var rhythmRidge: [StatsQueries.DayHours] = []   // 当前窗口末尾 7 天逐时(脊线图;随 selectedDate/range 走)

    // T1.3 — yearly heatmap(随 DaySnapshot 在后台整算,无需再做主线程节流)
    var yearHeatmap: [DailyCount] = []

    // T1.5 — peak / streak
    var peakDay: DailyCount?
    var activeStreak: Int = 0

    // T1.6 — combo filters + trend cache
    var combosExcludeShiftOnly: Bool = true {
        didSet {
            UserDefaults.standard.set(combosExcludeShiftOnly, forKey: "combosExcludeShiftOnly")
            invalidateDayCache()   // 改变 combos 计算口径 → 历史日缓存作废
            invalidateFingerprintCache()   // Fingerprint 的 Combo master 同口径,一并作废
        }
    }
    var combosLimit: Int = 5 {
        didSet {
            UserDefaults.standard.set(combosLimit, forKey: "combosLimit")
            invalidateDayCache()
        }
    }
    var combosTrends: [String: [DailyCount]] = [:]

    // T1.7 — per-device history
    var devicesHistory: [String: [DailyCount]] = [:]
    /// Keyboards tab 的窗口聚合 per-device breakdown(随 viewRange 变)。跟 Dashboard 的 day
    /// `breakdown` 分开 —— 两个 tab 对同一概念要不同窗口,不能共用一个字段。
    var windowDeviceBreakdown: [KeyboardBreakdown] = []
    /// Keyboards tab 的窗口聚合 per-device 打字画像(均速/峰值/⌫占比,随 viewRange 变;读桶算)。
    var windowDeviceProfiles: [String: DeviceTypingProfile] = [:]
    // Keyboards 页窗口统计的惰性刷新状态(refreshDeviceWindow,模式同 fingerprint:进页算、
    // 历史窗口缓存、含今天的窗口节流)。曾长在 DaySnapshot 里,.all 档全表扫桶 ~2s 却每次快照白付。
    @ObservationIgnored var deviceWindowCache: [String: DeviceWindowStats] = [:]
    @ObservationIgnored var deviceWindowCacheOrder: [String] = []
    @ObservationIgnored var deviceWindowKey = ""
    @ObservationIgnored var deviceWindowInFlightKey = ""
    @ObservationIgnored var deviceWindowComputedAt: Date? = nil
    @ObservationIgnored var deviceWindowGeneration = 0
    // Mouse 页窗口聚合的「历史段」缓存(refreshMouseSnapshot):窗口内今天之前的部分数据已冻结,
    // 宽窗口(.all)只扫一次;flush 重刷只算今天的单日增量再合并。
    @ObservationIgnored var mouseWindowCache: [String: MouseWindowSlice] = [:]
    @ObservationIgnored var mouseWindowCacheOrder: [String] = []
    @ObservationIgnored var mouseRefreshInFlightKey = ""

    // T1-A.1 — active time / idle
    var activeTimeToday: TimeInterval = 0
    var idleTimeToday: TimeInterval = 0

    // T1-A.2 — mouse (today + 30d series)
    var mouseLeftClicksToday: Int = 0
    var mouseRightClicksToday: Int = 0
    var mouseMiddleClicksToday: Int = 0
    var mouseScrollsToday: Int = 0
    var mouseDailyHistory30: [DailyCount] = []
    var mouseScrollHistory30: [DailyCount] = []
    /// 鼠标点击热力图（selectedDate 当天，所有 button 合并）。
    var mouseClickHeatmap = ClickHeatmap()
    /// CGEventTap 创建失败（通常缺权限）时翻 true，UI 据此提示。
    var mouseTrackingUnavailable: Bool = false

    // Balance 页(type vs click):当日逐槽分类 + 90 天趋势 + 30 天 per-app 指纹(随 DaySnapshot)。
    var modeDay: ModeDay = .empty
    var modeTrend: [ModeTrendDay] = []
    var modeApps: [ModeAppRow] = []

    // T1-A.3 — per-app stats
    var appsToday: [AppShare] = []
    var currentFrontmostApp: AppContext?

    // T1-A.4 — boot calendar
    var bootDateThisSession: Date?

    // T1.13 — per-key heatmap
    var keyHeatmap: [KeyCount] = []

    /// Windowed typing identity for the Fingerprint page (windowed by viewRange/selectedDate).
    /// Computed off-main, cached; refreshed on page appear and on range/date change.
    var fingerprint: FingerprintStats = .init()
    @ObservationIgnored var fingerprintWindowKey: String = ""
    @ObservationIgnored var fingerprintComputedAt: Date?   // 当前窗口节流锚点(含今天的 live 窗口不缓存,改节流)
    @ObservationIgnored var fingerprintCache: [String: FingerprintStats] = [:]   // per-window cache → snappy range/date switching
    @ObservationIgnored var fingerprintCacheOrder: [String] = []   // FIFO 上限用(长会话翻历史窗口不无界累积)
    @ObservationIgnored var fingerprintInFlightKey: String = ""    // in-flight 去重(Dashboard 与 Fingerprint 页同时 .task 时不重复全表扫)
    /// 世代号:擦除数据/改口径时 +1,作废在途的 fingerprint 后台计算(否则旧数据/旧口径的结果会在之后落地)。
    @ObservationIgnored var fingerprintGeneration = 0
    /// 窗口级派生缓存的统一上限(fingerprint / rhythm / day snapshot 各自独立计数)。
    static let derivedCacheLimit = 64
    /// 全局时间范围(Day/Week/Month/All)。驱动 Heatmap / Mouse / Apps / Keyboards 四个 tab 的
    /// 窗口聚合(Dashboard 固定按天,不受影响)。week/month 取 selectedDate 所在的自然周/月。
    var viewRange: ViewRange = .day {
        didSet {
            if oldValue != viewRange {
                invalidateDayCache()              // 窗口口径变了 → 历史日缓存作废
                applySelectedDate(selectedDate)   // 按新 range 重算全部窗口字段(今天走同步、过去日走后台)
            }
        }
    }
    /// 选中那块物理键盘布局(Heatmap 页),持久化。
    var heatmapLayout: String = KBLayouts.defaultID {
        didSet {
            UserDefaults.standard.set(heatmapLayout, forKey: "heatmapLayout")
            typingCompanionController?.setLayout(KBLayouts.layout(heatmapLayout))
        }
    }

    // MARK: - 七日基线(selectedDate 之前 7 天、过滤空日的非空均值)——给「与七日平均对比」徽标
    var peakKPMAvg7: Double = 0
    var deleteRateAvg7: Double = 0
    var heatTotalAvg7: Double = 0
    var heatDistinctAvg7: Double = 0
    var heatTopAvg7: Double = 0
    var mouseLeftAvg7: Double = 0
    var mouseRightAvg7: Double = 0
    var mouseMiddleAvg7: Double = 0
    var mouseScrollAvg7: Double = 0
    var activeAvg7: Double = 0
    var idleAvg7: Double = 0

    /// 「最近 7 日(= 今天之前的 6 日)单日最高」—— 今日总数 / Peak KPM 超过它 → Milestone Confetti。
    var priorMaxTotal7: Int = 0
    var priorMaxPeak7: Int = 0
    /// 上面两条基线属于哪一天(= 落地它们的 DaySnapshot.day)。evaluateConfetti 要求它等于
    /// 「今天」才评估——防止午夜后、新快照落地前,用昨天口径的基线误放/误抑(旧实现靠
    /// rollover 时主线程同步重算基线来堵这个窗口)。
    var baselinesForDay: Date = .distantPast

    // HUD live key identifier — 纯展示、永不落库；只在 HUD 打开时由 aggregator 推送。
    var liveKeyLabel: String = "—"
    /// HUD 实时按键脉冲信号（连续输入最多 20Hz）——让键帽做「按下回弹 + 微光」微动；
    /// `liveKeyLabel` 不变时 tick 仍会变化。纯展示。
    var liveKeyTick: Int = 0
    /// 最近按键在键盘上的归一化水平位置 0(左)…1(右)—— HUD 边缘光影按它定方位(A 亮左、
    /// P 亮右,查 `KBLayouts.normalizedX`;查不到的键落中间)。纯展示、永不落库。
    var liveKeyX: Double = 0.5

    // T1.9 — HUD
    enum HUDCorner: String, CaseIterable, Identifiable {
        case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight
        var id: String { rawValue }
        /// 六宫格的行布局(共享:Settings ▸ HUD 的位置选择器和菜单栏 STRIP 网格都按这个排,
        /// 加/改位置只动这一处)。
        static let gridRows: [[HUDCorner]] = [[.topLeft, .topCenter, .topRight], [.bottomLeft, .bottomCenter, .bottomRight]]
    }
    /// HUD 布局形态。strip=横排(现状)、column=竖排贴边、mini=单 Live KPM 药丸。
    enum HUDLayout: String, CaseIterable, Identifiable {
        case strip, column, mini
        var id: String { rawValue }
    }
    /// 竖排 HUD 贴哪一侧屏幕边(垂直居中)。横排/Mini 用 hudPosition 六宫格,竖排用这个。
    enum HUDSide: String, CaseIterable, Identifiable {
        case left, right
        var id: String { rawValue }
    }

    /// HUD 用户开关(是否启用)。启用后由键盘活动自动显隐。
    /// NSHostingView must not be created while SwiftUI is evaluating the App's lazy @State.
    @ObservationIgnored let hudStartupGate = HUDStartupGate()
    var hudStartupCompleted: Bool { hudStartupGate.completed }
    var briefEnabled = true {
        didSet {
            guard !restoringPrefs else { return }
            UserDefaults.standard.set(briefEnabled, forKey: "briefEnabled")
            if briefEnabled { configureBrief() } else { resetBrief() }
        }
    }
    private var storedBriefIdleMinutes = 5
    var briefIdleMinutes: Int {
        get { storedBriefIdleMinutes }
        set {
            let minutes = min(30, max(1, newValue))
            guard minutes != storedBriefIdleMinutes else { return }
            // Normalize before mutating the observed storage. Assigning back to an
            // @Observable property inside its own didSet recursively re-enters its setter.
            storedBriefIdleMinutes = minutes
            guard !restoringPrefs else { return }
            UserDefaults.standard.set(minutes, forKey: "briefIdleMinutes")
            configureBrief()
        }
    }
    var hudHideInFullScreen = true {
        didSet {
            guard !restoringPrefs else { return }
            UserDefaults.standard.set(hudHideInFullScreen, forKey: "hudHideInFullScreen")
            hudController?.setHideInFullScreen(hudHideInFullScreen)
            updateBriefVisibility()
        }
    }
    var briefPresentation = BriefPresentationState()
    @ObservationIgnored var briefEpoch: UInt64 = 0
    @ObservationIgnored var briefTimer: Timer?
    @ObservationIgnored var hudSystemObserver: HUDSystemStateObserver?
    @ObservationIgnored var hudFullScreen = false
    @ObservationIgnored var hudDesktopReady = false
    var typingCompanionEnabled = false {
        didSet {
            guard !restoringPrefs else { return }
            if !Self.isRunningTests {
                UserDefaults.standard.set(typingCompanionEnabled, forKey: "typingCompanionEnabled")
            }
            syncLiveKeyUpdates()
            syncHUDSystemObserver()
            syncTypingCompanionVisibility()
        }
    }
    var typingCompanionCorner: HUDCorner = .bottomRight {
        didSet {
            guard !restoringPrefs, !Self.isRunningTests else { return }
            UserDefaults.standard.set(typingCompanionCorner.rawValue, forKey: "typingCompanionCorner")
            typingCompanionController?.setCorner(typingCompanionCorner)
        }
    }
    var typingCompanionDodgeCursor = true {
        didSet {
            guard !restoringPrefs, !Self.isRunningTests else { return }
            UserDefaults.standard.set(typingCompanionDodgeCursor, forKey: "typingCompanionDodgeCursor")
            typingCompanionController?.setDodgeCursor(typingCompanionDodgeCursor)
        }
    }
    var typingCompanionAutoHideSeconds = 0 {
        didSet {
            guard !restoringPrefs, !Self.isRunningTests else { return }
            UserDefaults.standard.set(typingCompanionAutoHideSeconds, forKey: "typingCompanionAutoHideSeconds")
            typingCompanionController?.setAutoHideSeconds(typingCompanionAutoHideSeconds)
        }
    }
    var typingCompanionHideInFullScreen = true {
        didSet {
            guard !restoringPrefs, !Self.isRunningTests else { return }
            UserDefaults.standard.set(typingCompanionHideInFullScreen, forKey: "typingCompanionHideInFullScreen")
            typingCompanionController?.setHideInFullScreen(typingCompanionHideInFullScreen)
            syncTypingCompanionVisibility()
        }
    }
    @ObservationIgnored var typingCompanionController: TypingCompanionController?
    var hudVisible: Bool = false {
        didSet {
            UserDefaults.standard.set(hudVisible, forKey: "hudVisible")
            applyHUDVisibility()
        }
    }
    /// HUD 固定屏幕位置(6 选 1)。
    var hudPosition: HUDCorner = .bottomCenter {
        didSet {
            UserDefaults.standard.set(hudPosition.rawValue, forKey: "hudPosition")
            hudController?.reposition()
        }
    }
    /// HUD 布局形态(Strip/Column/Mini)。变更会改面板尺寸与适用的定位规则。
    var hudLayout: HUDLayout = .strip {
        didSet {
            UserDefaults.standard.set(hudLayout.rawValue, forKey: "hudLayout")
            hudController?.reposition()
        }
    }
    /// 竖排专用贴边侧(仅 hudLayout == .column 生效)。与六宫格 hudPosition 分开存,切布局不丢选择。
    var hudColumnSide: HUDSide = .left {
        didSet {
            UserDefaults.standard.set(hudColumnSide.rawValue, forKey: "hudColumnSide")
            hudController?.reposition()
        }
    }
    /// 无输入多少秒后自动隐藏 HUD(0 = 不自动隐藏)。
    var hudAutoHideSeconds: Int = 15 {
        didSet { UserDefaults.standard.set(hudAutoHideSeconds, forKey: "hudAutoHideSeconds") }
    }
    /// HUD 鼠标规避:光标移到 HUD 区域时自动让路隐藏(默认开)。关掉则 HUD 不躲鼠标。
    var hudDodgeCursor: Bool = true {
        didSet {
            UserDefaults.standard.set(hudDodgeCursor, forKey: "hudDodgeCursor")
            hudController?.syncHoverTimer()   // 10Hz 悬停规避计时器随开关起停(关着不空烧)
        }
    }
    /// HUD 模块顺序（左→右）。KPM 恒在且恒首位。
    /// 增删/重排会改 Strip 宽度、Column 高度 → 必须 reposition() 让窗口按新 fittingSize 重测,
    /// 否则窗口尺寸滞留旧值:内容变宽被裁、变窄两侧漏出模糊层(与 hudLayout/hudColumnSide 同款)。
    var hudModuleOrder: [HUDModule] = [.kpm, .activeKey, .funny, .odometer] {
        didSet {
            UserDefaults.standard.set(hudModuleOrder.map(\.rawValue), forKey: "hudModuleOrder")
            hudController?.reposition()
        }
    }
    /// 被隐藏的 HUD 模块（KPM 不可入此集，由写入侧保证）。
    /// 同 hudModuleOrder:改可见模块集会改面板尺寸,需 reposition()。
    var hudHiddenModules: Set<HUDModule> = [.funny] {
        didSet {
            UserDefaults.standard.set(hudHiddenModules.map(\.rawValue), forKey: "hudHiddenModules")
            hudController?.reposition()
        }
    }
    /// Funny 模块用哪只猫。
    var funnyArt: FunnyArt = .cat2 {
        didSet { UserDefaults.standard.set(funnyArt.rawValue, forKey: "funnyArt") }
    }
    /// HUD 实际可见模块（有序、去隐藏；KPM 强制保留并置首）。
    var hudVisibleModules: [HUDModule] {
        var order = hudModuleOrder.filter { $0 != .kpm }
        order.insert(.kpm, at: 0)
        return order.filter { $0 == .kpm || !hudHiddenModules.contains($0) }
    }
    /// HUD 当前是否因近期活动而显示(true 才真正显示面板)。
    var hudActive: Bool = false {
        // ⚠️ onLiveKeyUpdate/onLiveTick 都可能执行 `hudActive = true`;Swift 的 didSet
        // 对**同值赋值照样触发**,若不守卫,每次输入都会跑一遍 setShown(true) → reposition()
        // (layoutSubtreeIfNeeded + setContentSize + orderFrontRegardless),这是 HUD 开着打字时
        // 主线程 CPU 的大头。只在真正显隐翻转(false↔true)时才驱动 controller。
        didSet {
            guard oldValue != hudActive else { return }
            hudController?.setShown(hudActive)
        }
    }
    /// 未 flush 的今日击键增量(每秒更新),用于 HUD 实时 Today。
    var liveUnflushed: Int = 0
    @ObservationIgnored var lastInputAt: Date?
    var hudController: HUDController?

    /// HUD 显示的实时今日总数:已 flush 的今日 + 未 flush 增量(仅看今天时)。
    var liveTodayTotal: Int {
        dailyTotals.total + (isViewingToday ? liveUnflushed : 0)
    }

    // HUD 专用「今天」固定值 —— 恒为今天,**不随 selectedDate**。主窗口切到历史日时,
    // dailyTotals/peakKPM 会变成那天的值,但 HUD 必须始终显示今天,所以单独维护这套。
    // 启动/60s 由后台 DaySnapshot 校准，运行中由每个 5s FlushBatch 增量维护。
    var todayFlushedTotal: Int = 0   // 今天已 flush 总数
    var todayDBPeak: Int = 0         // 今天 DailySummary.peakKPM(live 实测、单调存值)——hudPeakKPM 要带上它,口径同主窗口
    // Goal 进度条基线(always-today,与主窗口 selectedDate 解耦,镜像上面 today* 字段)。
    // 口径同 confetti 基线(前 6 日单日最高),但 priorEnd 永远是今天-1。
    var todayPriorMaxTotal7: Int = 0   // 前 6 日单日总键最高
    var todayPriorMaxPeak7: Int = 0    // 前 6 日单日峰值 KPM 最高
    /// HUD odometer:今天已 flush + 实时未 flush 增量(liveUnflushed 本就恒为今天)。
    var hudTodayTotal: Int { todayFlushedTotal + liveUnflushed }
    // Goal 目标兜底:首日/新装没有「前 6 日最高」(=0)时给新手目标,不然菜单栏 Goal 条恒空、
    // 看着像坏了。有真实基线后自动切回。数值取普通用户一天摸得到的量级。
    static let starterGoalPeakKPM = 300
    static let starterGoalTotal = 10_000
    /// Goal 条的 KPM 目标(前 6 日峰值最高,缺基线 → 新手目标)。恒 > 0。
    var goalPeakKPM: Int { todayPriorMaxPeak7 > 0 ? todayPriorMaxPeak7 : Self.starterGoalPeakKPM }
    /// Goal 条的日总键目标(前 6 日总键最高,缺基线 → 新手目标)。恒 > 0。
    var goalTotal: Int { todayPriorMaxTotal7 > 0 ? todayPriorMaxTotal7 : Self.starterGoalTotal }
    /// 当前 Goal 目标是否在用新手兜底(UI 据此把「NEW BEST」降级成「STARTER GOAL」)。
    var goalIsStarter: Bool { todayPriorMaxPeak7 == 0 || todayPriorMaxTotal7 == 0 }
    /// HUD / 菜单栏 KPM goal bar 的今日峰值：live 与持久化单调峰值取大。
    var hudPeakKPM: Int { max(todayLivePeak, todayDBPeak) }

    /// 菜单栏弹窗专用「今天(按天)」快照 —— 恒为今天,与 selectedDate / viewRange 都无关。
    /// 后台 DaySnapshot 负责启动/周期校准，运行中由 FlushBatch 增量维护。
    struct MenuToday: Sendable {
        var total = 0
        var deleteRate = 0.0
        var peakKPM = 0
        var leftClicks = 0
        var rightClicks = 0
        var middleClicks = 0
        var combosTop: [ComboTop] = []
        var breakdown: [KeyboardBreakdown] = []
        var appsToday: [AppShare] = []
        var keyHeatmap: [KeyCount] = []
    }
    var menuToday = MenuToday()

    // T1.10 — milestones
    var milestonesEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(milestonesEnabled, forKey: "milestonesEnabled")
        }
    }
    var milestonesHit: Set<Int> = [] {
        didSet { persistMilestonesHit() }
    }
    /// 最近一次触发的里程碑列表（用于 dashboard 脉冲 + 通知）
    var lastMilestone: [Int] = []
    static let milestoneThresholds: [Int] = [
        10_000, 50_000, 100_000, 250_000, 500_000,
        1_000_000, 2_500_000, 5_000_000, 10_000_000
    ]

    // T1.12 — palette + nav routing
    var paletteVisible: Bool = false
    /// 主窗口当前显示的 detail；命令面板和外部跳转写它。
    var mainSelection: String = "dashboard" {
        didSet {
            guard oldValue != mainSelection else { return }
            let restored = rhythmNavigation.transition(from: oldValue, to: mainSelection,
                                                        date: selectedDate, range: viewRange)
            selectedDate = restored.date
            if viewRange != restored.range {
                viewRange = restored.range
            } else if oldValue == "rhythm" {
                applySelectedDate(restored.date)
            }
        }
    }

    @ObservationIgnored private var rhythmNavigation = RhythmNavigationState()

    /// 独立 Settings 窗口当前 tab（命令面板/深链可预设;非持久化）。
    var settingsTab: SettingsTab = .general
    var requestStatsExport = false
    var exportingStats = false
    var erasingStats = false
    var statsExportFolder: URL?
    var statsExportError: String?
    var eraseOutcome: DataStore.EraseResult?


    var loginItemEnabled: Bool {
        didSet {
            guard oldValue != loginItemEnabled else { return }
            LoginItemController.setEnabled(loginItemEnabled)
            // 注册可能失败 / 进入 requiresApproval(等用户去系统设置批准)——回读实态校正,
            // 不让开关与系统真实状态脱节。回读值不同会再触发一次 didSet:第二轮 setEnabled
            // 幂等,且回读必相等,不会递归。
            let actual = LoginItemController.isEnabled
            if actual != loginItemEnabled { loginItemEnabled = actual }
        }
    }

    /// 是否在 Dock 显示图标。ON → `.regular`(图标常驻,关窗也在、点 Dock 重开);
    /// OFF → `.accessory`(纯菜单栏/后台 App,无 Dock 图标,关窗即后台运行、从菜单栏重开)。
    var showDockIcon: Bool {
        didSet {
            UserDefaults.standard.set(showDockIcon, forKey: "showDockIcon")
            if !showDockIcon && !showMenuBarIcon { showMenuBarIcon = true }   // 不可两者皆关
            applyActivationPolicy()
        }
    }
    /// 是否显示菜单栏图标(MenuBarExtra 状态项)。
    var showMenuBarIcon: Bool {
        didSet {
            UserDefaults.standard.set(showMenuBarIcon, forKey: "showMenuBarIcon")
            if !showMenuBarIcon && !showDockIcon { showDockIcon = true }      // 不可两者皆关
            syncLiveKeyUpdates()
        }
    }
    /// 菜单栏显示模式。iconOnly 显示像素 R 或对应的状态图标。
    enum MenuBarReadout: String, CaseIterable, Identifiable {
        case iconOnly, kpm, today, lastKey, goal
        var id: String { rawValue }
    }
    /// 读数和目标进度模式下隐藏状态图标。
    var menuBarReadout: MenuBarReadout = .iconOnly {
        didSet {
            UserDefaults.standard.set(menuBarReadout.rawValue, forKey: "menuBarReadout")
            syncLiveKeyUpdates()
        }
    }

    /// UI 语言。**默认 "en"**(产品约定:默认英文,不跟系统);"system" = 跟系统语言。
    /// 机制:启动最早期(`init` 首行)把它落成 `AppleLanguages` 覆写 —— CFBundle 在首次取
    /// localized 字符串时就缓存语言,之后改语言只能**重启生效**(与 TCC 授权重启同一口径)。
    var appLanguage: String = "en" {
        didSet {
            UserDefaults.standard.set(appLanguage, forKey: "appLanguage")
            Self.applyLanguageOverride()
        }
    }
    /// 本次启动实际生效的语言(init 恢复值)。设置页据此判断「改了但还没重启」。
    @ObservationIgnored private(set) var launchAppLanguage: String = "en"

    /// 把 `appLanguage` 落到 `AppleLanguages`。必须在任何 localized 字符串加载前调用
    /// (AppState 在 RuaKeyApp.init 里构造,早于全部 UI)。"system" = 移除覆写、交还系统。
    nonisolated static func applyLanguageOverride() {
        let lang = UserDefaults.standard.string(forKey: "appLanguage") ?? "en"
        if lang == "system" {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([lang], forKey: "AppleLanguages")
        }
    }

    let monitor = KeyboardMonitor.shared
    @ObservationIgnored private let liveKeyAggregator: EventAggregator

    func syncLiveKeyUpdates() {
        guard hudStartupCompleted, !restoringPrefs else { return }
        let enabled = needsLiveKeyUpdates
        liveKeyAggregator.setLiveKeyEnabled(enabled)
        if !needsLiveKeyReadouts { liveKeyLabel = "—" }
    }

    let idleWatcher = IdleWatcher()
    let appContextWatcher = AppContextWatcher()
    let bootWatcher = BootWatcher()
    let mouseEventMonitor = MouseEventMonitor()
    let keyboardIdentityStore: KeyboardIdentityStore
    var keyboardIdentitySnapshot: KeyboardIdentitySnapshot = .empty
    var refreshTimer: Timer?
    var maintenanceTimer: Timer?

    private static let identityLog = Logger(
        subsystem: "com.ryekee.RuaKey",
        category: "KeyboardIdentity"
    )

    /// 可切换的 app 图标变体(Dock / ⌘-Tab 运行时图标;Finder 磁盘图标不变)。id = `Resources/Brand/` 下 PNG 基名。
    struct AppIconOption: Identifiable, Hashable {
        let id: String
        let label: String
    }
    static let defaultAppIconName = "ruakey-appicon-default"
    static let appIconOptions: [AppIconOption] = [
        .init(id: defaultAppIconName,          label: String(localized: "Default")),
        .init(id: "ruakey-appicon-8bit-dark",  label: "8bit Dark"),
        .init(id: "ruakey-appicon-8bit-light", label: "8bit Light"),
        .init(id: "ruakey-appicon-orange",     label: "Orange"),
        .init(id: "ruakey-appicon-white",      label: "White"),
        .init(id: "ruakey-appicon-typeR",      label: "typeR"),
        .init(id: "ruakey-appicon-counter-3d", label: "Counter 3D"),
        .init(id: "ruakey-appicon-typewriter-3d", label: "Typewriter 3D"),
    ]
    /// 存储稳定的样式名。升级后从当前包加载同款图标。
    var appIconName: String = AppState.defaultAppIconName {
        didSet {
            guard !restoringPrefs else { return }
            UserDefaults.standard.set(appIconName, forKey: "appIconName")
            applyAppIcon()
        }
    }

    init(liveKeyAggregator: EventAggregator? = nil) {
        self.liveKeyAggregator = liveKeyAggregator ?? KeyboardMonitor.shared.aggregator
        // 语言覆写要抢在任何 localized 字符串加载之前(CFBundle 首查即缓存,见 applyLanguageOverride)。
        Self.applyLanguageOverride()
        let identityStore = KeyboardIdentityStore(
            container: DataStore.shared.container,
            isolatePreferences: Self.isRunningTests || Self.isBriefPreview
        )
        keyboardIdentityStore = identityStore
        keyboardIdentitySnapshot = Self.loadKeyboardIdentitiesForStartup(from: identityStore)
        let lang = UserDefaults.standard.string(forKey: "appLanguage") ?? "en"
        appLanguage = lang
        launchAppLanguage = lang
        startMonitoringOnLaunch = UserDefaults.standard.object(forKey: "startMonitoringOnLaunch") as? Bool ?? true
        loginItemEnabled = LoginItemController.isEnabled
        showDockIcon = UserDefaults.standard.object(forKey: "showDockIcon") as? Bool ?? true
        showMenuBarIcon = UserDefaults.standard.object(forKey: "showMenuBarIcon") as? Bool ?? true
        if let raw = UserDefaults.standard.string(forKey: "menuBarReadout"),
           let m = MenuBarReadout(rawValue: raw) {
            self.menuBarReadout = m
        }

        // Restore preferences
        if UserDefaults.standard.object(forKey: "combosExcludeShiftOnly") != nil {
            self.combosExcludeShiftOnly = UserDefaults.standard.bool(forKey: "combosExcludeShiftOnly")
        }
        let storedLimit = UserDefaults.standard.integer(forKey: "combosLimit")
        if storedLimit > 0 { self.combosLimit = storedLimit }
        if UserDefaults.standard.object(forKey: "milestonesEnabled") != nil {
            self.milestonesEnabled = UserDefaults.standard.bool(forKey: "milestonesEnabled")
        }
        if let data = UserDefaults.standard.data(forKey: "milestonesHit"),
           let arr = try? JSONDecoder().decode([Int].self, from: data) {
            self.milestonesHit = Set(arr)
        }
        if let raw = UserDefaults.standard.string(forKey: "kpmMode"),
           let mode = KPMMode(rawValue: raw) {
            self.kpmMode = mode
        }
        if let raw = UserDefaults.standard.string(forKey: "deleteRateMode"),
           let mode = DeleteRateMode(rawValue: raw) {
            self.deleteRateMode = mode
        }
        if let raw = UserDefaults.standard.string(forKey: "heatmapLayout"),
           KBLayouts.allIDs.contains(raw) {
            self.heatmapLayout = raw
        }
        self.briefEnabled = UserDefaults.standard.object(forKey: "briefEnabled") as? Bool ?? true
        self.briefIdleMinutes = min(30, max(1, UserDefaults.standard.object(forKey: "briefIdleMinutes") as? Int ?? 5))
        self.hudHideInFullScreen = UserDefaults.standard.object(forKey: "hudHideInFullScreen") as? Bool ?? true
        self.typingCompanionEnabled = UserDefaults.standard.bool(forKey: "typingCompanionEnabled")
        self.typingCompanionDodgeCursor = UserDefaults.standard.object(forKey: "typingCompanionDodgeCursor") as? Bool ?? true
        self.typingCompanionAutoHideSeconds = UserDefaults.standard.integer(forKey: "typingCompanionAutoHideSeconds")
        self.typingCompanionHideInFullScreen = UserDefaults.standard.object(forKey: "typingCompanionHideInFullScreen") as? Bool ?? true
        if let raw = UserDefaults.standard.string(forKey: "typingCompanionCorner"),
           let corner = HUDCorner(rawValue: raw) {
            self.typingCompanionCorner = corner
        }
        self.hudVisible = UserDefaults.standard.bool(forKey: "hudVisible")
        if let raw = UserDefaults.standard.string(forKey: "hudPosition"),
           let pos = HUDCorner(rawValue: raw) {
            self.hudPosition = pos
        }
        if let raw = UserDefaults.standard.string(forKey: "hudLayout"),
           let l = HUDLayout(rawValue: raw) {
            self.hudLayout = l
        }
        if let raw = UserDefaults.standard.string(forKey: "hudColumnSide"),
           let s = HUDSide(rawValue: raw) {
            self.hudColumnSide = s
        }
        if UserDefaults.standard.object(forKey: "hudAutoHideSeconds") != nil {
            self.hudAutoHideSeconds = UserDefaults.standard.integer(forKey: "hudAutoHideSeconds")
        }
        if UserDefaults.standard.object(forKey: "hudDodgeCursor") != nil {
            self.hudDodgeCursor = UserDefaults.standard.bool(forKey: "hudDodgeCursor")
        }
        if let raw = UserDefaults.standard.array(forKey: "hudModuleOrder") as? [String] {
            var merged: [HUDModule] = []
            for m in raw.compactMap(HUDModule.init(rawValue:)) where !merged.contains(m) { merged.append(m) }  // 去重(防 defaults 损坏)
            for m in HUDModule.allCases where !merged.contains(m) { merged.append(m) }   // 向后兼容：补齐新增模块
            self.hudModuleOrder = merged
        }
        if let raw = UserDefaults.standard.array(forKey: "hudHiddenModules") as? [String] {
            self.hudHiddenModules = Set(raw.compactMap(HUDModule.init(rawValue:))).subtracting([.kpm])
        }
        if let raw = UserDefaults.standard.string(forKey: "funnyArt"), let a = FunnyArt(rawValue: raw) {
            self.funnyArt = a
        }
        if let raw = UserDefaults.standard.string(forKey: "appIconName"),
           Self.appIconOptions.contains(where: { $0.id == raw }) {
            self.appIconName = raw
        }
        restoringPrefs = false

        RuaKeyAppDelegate.sharedAppState = self   // Quit 排水用(adaptor 模式 delegate 拿不到 @State)
        // Native preview uses memory-only fixtures and does not start monitoring, timers or hotkeys.
        if Self.isBriefPreview || Self.isRunningTests { return }
        observeWindowState()
        beginTimeStartup()
        // HUD creation is deferred until after applicationDidFinishLaunching. Restoring
        // @Observable properties here runs didSet inside SwiftUI's graph update; creating
        // and synchronously laying out a second hosting view would re-enter that update.

        // 全局快捷键:恢复持久化的组合键 + mode,只注册一次(didSet 被 restoringHotkeys 抑制)
        restoringHotkeys = true
        hotkeyToggleListening = loadHotkey("hotkeyToggleListening", default: hotkeyToggleListening)
        hotkeyToggleHUD       = loadHotkey("hotkeyToggleHUD",       default: hotkeyToggleHUD)
        hotkeyShowHideWindow  = loadHotkey("hotkeyShowHideWindow",  default: hotkeyShowHideWindow)
        hotkeyToggleListeningMode = UserDefaults.standard.string(forKey: "hotkeyListeningMode") ?? "single"
        restoringHotkeys = false
        applyHotkeys()

        // 按键音:先恢复 pack/volume/mute,再 enabled(末位,避免用默认值加载)
        if let savedPack = UserDefaults.standard.string(forKey: "typingSoundPack") {
            typingSoundPack = TypingSoundPlayer.restoredPackID(savedPack)
        }
        if UserDefaults.standard.object(forKey: "typingSoundVolume") != nil {
            typingSoundVolume = UserDefaults.standard.double(forKey: "typingSoundVolume")
        }
        typingSoundMuteModifiers = UserDefaults.standard.bool(forKey: "typingSoundMuteModifiers")
        typingSoundEnabled = UserDefaults.standard.bool(forKey: "typingSoundEnabled")
        // 这两个赋值的 didSet 各推一次 setSoundScope —— devices 那次带最终的 scope+集合,
        // 所以不再显式补调 applySoundScope()(原来是冗余第三次)。
        if let s = UserDefaults.standard.string(forKey: "typingSoundScope"), let sc = SoundScope(rawValue: s) {
            typingSoundScope = sc
        }
        typingSoundScopedDevices = Set(UserDefaults.standard.stringArray(forKey: "typingSoundScopedDevices") ?? [])


    }

    /// 启动路径必须 fail-safe：Identity 读坏不能阻止 HID 启动；失败留痕并临时退回 raw 设备投影。
    private static func loadKeyboardIdentitiesForStartup(
        from store: KeyboardIdentityStore
    ) -> KeyboardIdentitySnapshot {
        do {
            return try store.snapshot()
        } catch {
            identityLog.error(
                "Keyboard Identity startup load failed; using raw devices: \(error.localizedDescription, privacy: .public)"
            )
            return .empty
        }
    }

    // MARK: - Wiring

    // MARK: - 全局快捷键 wiring

    // MARK: - Onboarding(权限引导窗口)

    // MARK: - Control

    // MARK: - Date selection + per-day snapshot cache

    /// 历史日(< 今天)的派生快照缓存。历史日的数据不再变化,看过一次就存下来,
    /// 切回时直接套用、跳过全部 SwiftData 查询 —— 解决切日期卡顿。今天不缓存(数据在变)。
    /// 影响计算口径的设置变化(heatmapRange / combos 过滤)会清空缓存。
    var capturedClock = CapturedClock()
    var selectedDayStartInstant = Date()
    var selectedDayEndInstant = Date().addingTimeInterval(86400)
    var selectedDayCoverageIncomplete = false
    func eventTimeLabel(_ instant: Date) -> String { capturedClock.label(instant) }
    enum DayCacheIdentity: Hashable { case visible(UUID), legacy(Date) }
    var visibleDayIDs: [Date: UUID] = [:]
    var latestSelectableDay: Date { max(statisticalToday, visibleDayIDs.keys.max() ?? statisticalToday) }
    var selectedDayID: UUID? { visibleDayIDs[selectedDate] }
    func dayCacheIdentity(_ date: Date) -> DayCacheIdentity {
        visibleDayIDs[date].map(DayCacheIdentity.visible) ?? .legacy(date)
    }
    var dayCache: [DayCacheIdentity: DaySnapshot] = [:]
    @ObservationIgnored var dayCacheOrder: [DayCacheIdentity] = []   // FIFO 上限(DaySnapshot 含整套 heatmap/series,不无界累积)

    /// 后台快照的「世代号」——每次切日期 +1,作废任何在途的后台计算结果(快速连切时只让
    /// 最后一次落地)。
    var snapshotGeneration = 0
    /// 在后台 context 上算 `DaySnapshot` 的 ModelActor —— 把切日期的一堆 fetch 挪离主线程。
    /// `@ObservationIgnored`:不参与 UI 观察(@Observable 会把存储属性变计算属性,跟它冲突)。
    @ObservationIgnored let snapshotActor = BackgroundModelActor.make(container: DataStore.shared.container) { SnapshotActor(modelContainer: $0) }
    /// 运行期唯一写 actor；所有 producer 经 pendingRuntimeWrite 串行排队，避免 MainActor I/O
    /// 以及多个 ModelContext 对日汇总行并发 read-modify-write。
    @ObservationIgnored let runtimeWriter = BackgroundModelActor.make(container: DataStore.shared.container) { RuntimeStoreWriter(modelContainer: $0) }
    @ObservationIgnored var pendingRuntimeWrite: Task<Void, Never>?
    /// 每个运行期写入入队时递增；后台快照用它识别计算期间的新数据，防止统一 FlushBatch、
    /// activity 或 app foreground 等较新值被旧快照覆盖。
    @ObservationIgnored var runtimeWriteGeneration: UInt64 = 0
    /// Quit / erase 排水完成后关闸，阻止迟到的设备回调或在途快照在 barrier 之后再排新写入。
    @ObservationIgnored var runtimeWritesEnabled = true
    /// 仅指 id="main" 的内容窗口；Settings/HUD/菜单弹窗不算。隐藏时暂停 60s 全量快照。
    @ObservationIgnored var isMainContentVisible = true

    // MARK: - RHYTHM section (windowed by viewRange/selectedDate)

    @ObservationIgnored var rhythmSectionCache: [String: RhythmSection] = [:]
    @ObservationIgnored var rhythmSectionCacheOrder: [String] = []   // FIFO 上限,同 fingerprintCacheOrder
    @ObservationIgnored var rhythmWindowKey: String = ""
    /// 世代号:擦除数据时 +1,作废在途的 rhythm 后台计算(同 fingerprintGeneration)。
    @ObservationIgnored var rhythmGeneration = 0

    // MARK: - Snapshots

    /// 一次鼠标 flush 会分别触发 bucket 与 click-cell 两个回调，各想刷一次 mouse 快照
    /// （今日 totals + 30 天 click/scroll history + 当天 heatmap，都是查询）。两个回调各自
    /// 在 MainActor 上排队，合并成本轮只刷一次，避免对同一批事件做两次完整查询。
    var pendingMouseRefresh = false

    // MARK: - Dock / menu-bar presence

    // MARK: - Milestone Confetti

    var confettiController: ConfettiController?
    var whatsNewController: WhatsNewController?

    // MARK: - T1.9 — HUD

    // MARK: - T1.10 — milestones

}

extension AppState {
    @discardableResult
    func createKeyboardIdentity(name: String, assigning deviceKey: String?) async throws -> String {
        try await KeyboardIdentityMutationCoordinator.perform(
            mutation: { try keyboardIdentityStore.createIdentity(name: name, assigning: deviceKey) },
            reload: { try await self.reloadKeyboardIdentities() }
        )
    }

    @discardableResult
    func mergeKeyboards(name: String, keys: Set<String>) async throws -> String {
        try await KeyboardIdentityMutationCoordinator.perform(
            mutation: { try keyboardIdentityStore.createIdentity(name: name, deviceKeys: keys) },
            reload: { try await self.reloadKeyboardIdentities() }
        )
    }

    func renameKeyboardIdentity(id: String, name: String) async throws {
        try await KeyboardIdentityMutationCoordinator.perform(
            mutation: { try keyboardIdentityStore.renameIdentity(id: id, name: name) },
            reload: { try await self.reloadKeyboardIdentities() }
        )
    }

    func assignKeyboard(deviceKey: String, to identityID: String) async throws {
        try await KeyboardIdentityMutationCoordinator.perform(
            mutation: { try keyboardIdentityStore.assign(deviceKey: deviceKey, to: identityID) },
            reload: { try await self.reloadKeyboardIdentities() }
        )
    }

    func unassignKeyboard(deviceKey: String) async throws {
        try await KeyboardIdentityMutationCoordinator.perform(
            mutation: { try keyboardIdentityStore.unassign(deviceKey: deviceKey) },
            reload: { try await self.reloadKeyboardIdentities() }
        )
    }

    func deleteKeyboardIdentity(id: String) async throws {
        try await KeyboardIdentityMutationCoordinator.perform(
            mutation: { try keyboardIdentityStore.deleteIdentity(id: id) },
            reload: { try await self.reloadKeyboardIdentities() }
        )
    }
}
