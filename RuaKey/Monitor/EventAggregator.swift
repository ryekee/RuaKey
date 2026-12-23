import Foundation
import IOKit.hid

/// Live KPM 的计数口径:决定哪些按键计入**实时 KPM**(不影响落库统计)。
/// rawValue 用语义名、与 UI 展示名(Total / Active / Effective)解耦,改展示名不破坏持久化。
enum KPMMode: String, CaseIterable, Identifiable, Sendable {
    case all       // Total:所有按键都算
    case noMods    // Active:排除修饰键(⌘⌃⌥⇧)
    case onScreen  // Effective:只算会上屏的字符 —— 字母 / 数字 / 空格 / 回车

    var id: String { rawValue }

    /// 给定按键 (page, usage) 是否计入 KPM。
    /// 吃 (page,usage) 而非 category——粗粒度 category 在 .other 里区分不出符号键 / 电源键 / fn。
    func counts(usagePage: UInt32, usage: UInt32) -> Bool {
        counts(usagePage: usagePage, usage: usage,
               category: HIDUsageMapper.category(usagePage: usagePage, usage: usage))
    }

    /// 热路径重载:调用方已经算过 category 就直接传进来,别在每个按键上重复跑一遍映射 switch。
    func counts(usagePage: UInt32, usage: UInt32, category: KeyCategory) -> Bool {
        switch self {
        case .all:
            return true
        case .noMods:
            // Active:排除修饰键、功能键(F 区 + 媒体)、电源键、fn —— 只留真正敲下去的输入键。
            if category == .modifier || category == .function { return false }
            return !HIDUsageMapper.isPowerOrFn(usagePage: usagePage, usage: usage)
        case .onScreen:
            // Effective:只算会上屏的字符 —— 字母 / 数字 / 空格 / 回车 + 符号标点(- = [ ] \ ; ' ` , . /)。
            if category == .letter || category == .digit || category == .space || category == .enterKey {
                return true
            }
            return HIDUsageMapper.isPrintableSymbol(usagePage: usagePage, usage: usage)
        }
    }
}

/// KPM 口径(全局唯一)。**实时 live KPM** 走下面的仪表链(滑动计数窗 → 不对称 EMA),见
/// docs/superpowers/specs/2026-06-03-kpm-ema-gauge-design.md;**离线侧**(Keyboards 画像 /
/// 历史日 peak / Peak 时刻)走 `StatsQueries.liveCaliberSeries`,把 5s 桶喂进**同一套 EMA**
/// (τ↑/τ↓ 复用下列常数)重建出同口径速度,确保各页 Peak/速度数字一致。早先那套 20s
/// `windowSec`/`scale` 已废弃——它和 live 3.8s+EMA 不同口径,会让 Keyboards 等页的峰值
/// 系统性低于 Dashboard 的 Peak KPM(同一段打字,20s 窗把突发摊平、峰值远低于短窗 EMA)。
enum KPM {
    /// Live KPM 仪表链:raw = 最近 `liveWindowSec` 秒键数 / liveWindowSec × 60 → 不对称 EMA(升 `liveTauUp`/落 `liveTauDown`),
    /// 显示值每 `liveReadoutSec` 取一次(节流,稳定可读)。参数由实时原型用真实打字调出。
    static let liveWindowSec: Double = 3.8
    static let liveTauUp: Double = 1.4        // 升起(attack):跟手
    static let liveTauDown: Double = 7.9      // 回落(release):慢,停手数字黏住、缓降可读
    static let liveReadoutSec: Double = 0.5   // 数字读数刷新间隔(节流)
    static let liveTickSec: Double = 0.08     // EMA 采样步进(~12.5Hz)
}

/// 5 秒桶聚合器。在 monitor 串行队列上运行，定期 flush 到 DataStore。
final class EventAggregator: @unchecked Sendable {
    static let bucketSeconds: TimeInterval = 5

    struct Counters {
        var total: Int = 0
        var backspaces: Int = 0
        var modifiers: Int = 0
        var letters: Int = 0
        var digits: Int = 0
        var space: Int = 0
        var other: Int = 0

        mutating func ingest(_ category: KeyCategory) {
            total += 1
            switch category {
            case .letter:     letters += 1
            case .digit:      digits += 1
            case .backspace:  backspaces += 1
            case .space:      space += 1
            case .modifier:   modifiers += 1
            case .enterKey, .navigation, .function, .other:
                              other += 1
            }
        }
    }

    struct BucketSnapshot: Sendable {
        let deviceKey: String
        let bucketStart: Date
        var total: Int
        var backspaces: Int
        var modifiers: Int
        var letters: Int
        var digits: Int
        var space: Int
        var other: Int
    }

    struct ComboSnapshot: Sendable {
        let day: Date
        let deviceKey: String
        let modifiers: String     // 排序后的修饰键符号串
        let baseKey: String
        let count: Int
    }

    /// Per-key 按天聚合的增量。**严格按天**，不带子日时序信息；
    /// onFlush 的接收方（DataStore）按 (deviceKey, day, page, usage) upsert 累加。
    struct KeyDelta: Sendable {
        let deviceKey: String
        let day: Date            // startOfDay
        let usagePage: UInt32
        let usage: UInt32
        let delta: Int
    }

    /// 鼠标事件的 5 秒桶快照。
    struct MouseSnapshot: Sendable {
        let deviceKey: String
        let bucketStart: Date
        var leftClicks: Int
        var rightClicks: Int
        var middleClicks: Int
        var scrollLines: Int
    }

    private struct MouseCounters {
        var left: Int = 0
        var right: Int = 0
        var middle: Int = 0
        var scroll: Int = 0
    }

    /// 鼠标点击热力图格子的按天增量。`gridX/gridY` 已是量化后的网格索引——
    /// 原始屏幕坐标在 MouseEventMonitor 回调里就量化掉了，从不到达这里。
    struct ClickCellSnapshot: Sendable {
        let day: Date            // startOfDay
        let displayKey: String
        let gridX: Int
        let gridY: Int
        let button: Int
        let delta: Int
    }

    private struct PendingClickCell: Hashable {
        let day: Date
        let displayKey: String
        let gridX: Int
        let gridY: Int
        let button: Int
    }

    /// Per-app 击键 5 秒桶快照。
    struct AppKeystrokeSnapshot: Sendable {
        let bundleID: String
        let displayName: String
        let bucketStart: Date
        var keystrokes: Int
        var leftClicks: Int
    }

    /// 同一个 5 秒边界的完整运行期写入批次。键盘、鼠标、点击格子与 app 归因在 writer
    /// 的同一个 ModelContext 事务内保存；peak 也随批次落库，不再额外每秒开事务。
    struct FlushBatch: Sendable {
        let buckets: [BucketSnapshot]
        let combos: [ComboSnapshot]
        let keyDeltas: [KeyDelta]
        let mouse: [MouseSnapshot]
        let clickCells: [ClickCellSnapshot]
        let appKeys: [AppKeystrokeSnapshot]
        let peakDay: Date
        let dailyPeak: Int
        let devicePeaks: [String: Int]

        var assignment: DayAssignment? = nil
        var segmentEnd: Date? = nil
        var epoch: Int64 = 0

        var keyboardTotal: Int { buckets.reduce(0) { $0 + $1.total } }
    }

    private struct AppCounters {
        var displayName: String
        var keystrokes: Int = 0
        var leftClicks: Int = 0
    }

    private struct PendingKey: Hashable {
        let deviceKey: String
        let day: Date
        let usagePage: UInt32
        let usage: UInt32
    }

    /// combo 聚合键。曾经用 `"day|device|mods|base"` 字符串拼接,deviceKey 内嵌的设备自报
    /// serial 含 `"|"` 时(劣质外设完全可能)解析会错位、污染 baseKey 词表字段——struct key
    /// 没有编解码这一步,天然免疫。
    private struct PendingCombo: Hashable {
        let day: Date
        let deviceKey: String
        let modifiers: String
        let baseKey: String
    }

    private let queue = DispatchQueue(label: "com.ryekee.RuaKey.aggregator")
    private let wallNow: @Sendable () -> Date
    /// stop 后迟到的 HID / CGEventTap 回调仍可能已经在路上；统一在串行队列入口丢弃，
    /// 保证退出/擦除 drain 之后不会重新积出一批旧事件。新实例默认可接收，便于无 timer 单测。
    private var acceptingEvents = true
    private var perDevice: [String: Counters] = [:]
    private var currentBucketStart: Date

    private var pendingCombos: [PendingCombo: Int] = [:]
    private var pendingKeyCounts: [PendingKey: Int] = [:]
    private var currentModifiers: Set<Modifier> = [] // 全局当前按下的修饰键
    private var perDeviceMouse: [String: MouseCounters] = [:]
    private var pendingClickCells: [PendingClickCell: Int] = [:]
    private var perAppCounters: [String: AppCounters] = [:]   // key = bundleID
    private var currentAppContext: AppContext?

    private enum TimerCadence: Equatable {
        case active
        case idle
    }

    private static let idleTickSec: TimeInterval = 1.0
    private var timer: DispatchSourceTimer?
    /// timer 的创建、重排和取消全部只在 `queue` 上执行，避免 DispatchSource 生命周期竞态。
    private var timerCadence: TimerCadence?

    /// Live KPM 仪表链状态(只在内部 queue 上读写)。**一律用单调钟 `systemUptime`**——
    /// 墙钟(NTP 校时/手动改时间)回拨会让滑动窗里出现"未来"时间戳,KPM 虚高/冻结直到追上。
    private var kpmPressTimes: [TimeInterval] = []  // 计入 KPM 的按键时刻(systemUptime),滑动窗 = liveWindowSec
    private var emaKPM: Double = 0                  // EMA 后的 KPM
    private var lastKPMTick: TimeInterval?          // 上次 tick 时刻(算真实 Δt)
    private var lastPushedKPM = -1                  // 去重:只在取整值变化时 onLiveCounter
    private var lastReadoutAt: TimeInterval?        // 数字读数 liveReadoutSec 节流锚点
    private var lastLiveTickAt: TimeInterval?       // onLiveTick / flush 的 ~1s 节流锚点

    /// HUD 的逐键展示最多 20Hz。队列里累计 Today 增量 / KPM 活跃标记，只保留最后一把键；
    /// 这样一批输入只跨 MainActor 一次，同时保留首键即时出现与收尾键展示。
    private static let liveKeyPublishInterval: TimeInterval = 0.05
    private var lastLiveKeyPublishAt: TimeInterval?
    private var pendingLiveKeyPage: UInt32?
    private var pendingLiveKeyUsage: UInt32 = 0
    private var pendingLiveTotalDelta = 0
    private var pendingLiveCountsKPM = false
    private var pendingLiveKeyWorkItem: DispatchWorkItem?

    /// 每设备 live KPM gauge —— 与上面的合并 gauge **同口径**(同 `liveWindowSec` 滑动窗 + 同不对称
    /// EMA),只是按 deviceKey 分桶,给 Keyboards 页存「这把键盘今天最快多少」的精确峰值。只在 queue
    /// 上读写。只对**活跃设备**(窗里还有按键 / EMA 未衰减到 0)tick,空闲设备移出活跃集、峰值留在
    /// `kpmDevicePeak` 里。`kpmDevicePeak` 当天 running,午夜 / eraseAll 由 `resetDevicePeaks()` 清零。
    private var kpmDeviceTimes: [String: [TimeInterval]] = [:]   // 每设备计入 KPM 的按键时刻(单调钟,滑动窗)
    private var kpmDeviceEMA: [String: Double] = [:]
    private var kpmDevicePeak: [String: Int] = [:]
    private var kpmDeviceLastFlushed: [String: Int] = [:]        // 去重:只 flush 升高过的峰值
    private var dailyPeak = 0
    private var dailyPeakLastFlushed = 0
    private var peakDay: Date

    /// 当日边界缓存(只在 queue 上读写)——每个按键都要拿 startOfDay,Calendar 调用不便宜,
    /// 只有跨界(午夜)才重算;改时区时 `now` 通常仍落在旧区间内、惰性检查不触发,
    /// 由 `NSSystemTimeZoneDidChange` 通知(见 `start()`)显式作废。
    private var cachedDayStart: Date = .distantPast
    private var cachedNextDayStart: Date = .distantPast
    private var tzObserver: NSObjectProtocol?
    private var timeState: DayTrackerState?
    private var timeEpoch: Int64 = 0
    private var timeSegmentStart: Date = .distantPast
    private var timeBoundaryPending = false
    private var deferredTimeEvents: [(Date, () -> Void)] = []
    var onTimeBoundaryNeeded: (@Sendable (DayObservation, Int64) -> Void)?
    var onTimeSealedFlush: ((FlushBatch) -> Void)?

    private let monotonicNow: @Sendable () -> TimeInterval
    private var briefConfiguration = BriefConfiguration(enabled: false, idleThreshold: 300, epoch: 0, identities: .empty)
    private var briefTracker = BriefSessionTracker()
    private var briefRawKeyboard: String?
    private let briefDiagnostics: BriefDiagnostics
    private var briefLastSample: (idle: Double, sampled: Double, gap: Double?)?
    private var briefLastSampleLog: Double?
    private var briefDesktopReady = true
    private var lastContextObservedAt: TimeInterval = -.infinity
    var onBriefSignal: ((BriefSignal) -> Void)?

    init(now: @escaping @Sendable () -> Date = { Date() },
         monotonicNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         briefDiagnostics: BriefDiagnostics = .shared) {
        self.briefDiagnostics = briefDiagnostics
        self.monotonicNow = monotonicNow
        wallNow = now
        let initialNow = now()
        currentBucketStart = Self.bucketStart(for: initialNow)
        peakDay = Calendar.current.startOfDay(for: initialNow)
    }

    private func currentDayStart(for now: Date) -> Date {
        if let state = timeState { return state.current.label.labelDate }
        if now >= cachedNextDayStart || now < cachedDayStart {
            cachedDayStart = Calendar.current.startOfDay(for: now)
            cachedNextDayStart = Calendar.current.date(byAdding: .day, value: 1, to: cachedDayStart)
                ?? cachedDayStart.addingTimeInterval(86_400)
        }
        return cachedDayStart
    }

    /// 在处理新事件 / tick 前对齐墙钟桶与日边界。跨日必须先用旧 `peakDay` flush，
    /// 再清峰值锚点；否则旧桶会被错误地和新日 peak 写进同一个批次。`!=` 也覆盖
    /// 手动回拨墙钟：先封口当前桶，再从新的 5 秒边界重新开始。
    @discardableResult
    private func reconcileWallClock(_ now: Date) -> Date {
        let expectedBucket = timeState == nil ? Self.bucketStart(for: now) : max(Self.bucketStart(for: now), timeSegmentStart)
        let day = currentDayStart(for: now)
        let dayChanged = day != peakDay
        if expectedBucket != currentBucketStart || dayChanged {
            flush()
            currentBucketStart = expectedBucket
        }
        if dayChanged {
            resetPeakAnchors(for: day)
        }
        return day
    }

    /// 只清「当天 running peak + 去重锚点」，EMA / 滑动窗保留，保证午夜连续打字
    /// 的仪表交互不中断。强制下一次 readout 重采当前 EMA，避免取整值恰好没变时
    /// 新一天的 daily peak 长时间留在 0。
    private func resetPeakAnchors(for day: Date) {
        peakDay = day
        dailyPeak = 0
        dailyPeakLastFlushed = 0
        kpmDevicePeak.removeAll(keepingCapacity: true)
        kpmDeviceLastFlushed.removeAll(keepingCapacity: true)
        lastPushedKPM = -1
        lastReadoutAt = nil
    }

    /// 打字及 KPM 回落阶段保持 80ms EMA；窗口已空、所有 gauge 已显示为 0 后才进入 1Hz。
    /// 5 秒桶边界和 HUD live tick 本来就是 1s 口径，因此空闲降频不改变其语义。
    private var needsActiveTimer: Bool {
        !kpmPressTimes.isEmpty
            || emaKPM >= 0.5
            || lastPushedKPM > 0
            || !kpmDeviceTimes.isEmpty
            || !kpmDeviceEMA.isEmpty
            || tickKPMKeystrokes > 0
    }

    /// 仅从 aggregator queue 调用。重排同一个 resumed source，不反复创建/取消 timer。
    private func setTimerCadence(_ cadence: TimerCadence) {
        guard timerCadence != cadence, let timer else { return }
        if cadence == .active, timerCadence == .idle {
            // 空闲 tick 距今可能接近 1s；从首键重新锚定，避免把这段空闲时间算进
            // EMA attack 的 dt，导致第一下 KPM / device peak 突然跳高。
            lastKPMTick = ProcessInfo.processInfo.systemUptime
        }
        let interval: TimeInterval
        let leeway: DispatchTimeInterval
        switch cadence {
        case .active:
            interval = KPM.liveTickSec
            leeway = .milliseconds(8)
        case .idle:
            interval = Self.idleTickSec
            leeway = .milliseconds(200)
        }
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        timerCadence = cadence
    }

    var onFlush: ((FlushBatch) -> Void)?
    var onLiveCounter: ((Int) -> Void)?   // KPM 估算回调（~12.5Hz,仅取整值变化时推）
    /// 每秒推送 (未 flush 的今日击键增量, 这一秒是否有**计入 KPM 口径**的按键) —— 给 HUD
    /// 做实时 Today + 自动显隐,1s 粒度,不增加每键主线程开销。HUD 显隐跟随 KPM Mode:
    /// `active` 只在这一秒有计入当前 KPM 口径的键时为 true。
    var onLiveTick: ((Int, Bool) -> Void)?
    private var tickKPMKeystrokes = 0   // 这一秒「计入 KPM」的按键数(给 HUD 显隐,跟随 KPM Mode)
    struct LiveKeyUpdate: Sendable {
        let usagePage: UInt32
        let usage: UInt32
        /// 自上次发布 / 1s 对账后的已计数按键增量。未知 Consumer 键为 0。
        let totalDelta: Int
        /// 本批是否至少有一把键计入当前 KPM 口径；HUD 显隐据此跟随 KPM Mode。
        let countsKPM: Bool
    }

    /// 合并后的 HUD 逐键回调，首键立即推送、连续输入最多 20Hz；每批只保留最后一把键，
    /// 但 Today 增量累加、KPM 活跃标记取 OR。纯展示、不落库，默认关闭。
    var onLiveKeyUpdate: ((LiveKeyUpdate) -> Void)?
    private var liveKeyEnabled = false

    /// 只在 aggregator queue 调用。
    private func enqueueLiveKeyUpdate(
        usagePage: UInt32,
        usage: UInt32,
        totalDelta: Int,
        countsKPM: Bool
    ) {
        guard liveKeyEnabled else { return }
        pendingLiveKeyPage = usagePage
        pendingLiveKeyUsage = usage
        pendingLiveTotalDelta += totalDelta
        pendingLiveCountsKPM = pendingLiveCountsKPM || countsKPM

        let now = ProcessInfo.processInfo.systemUptime
        guard let last = lastLiveKeyPublishAt else {
            publishPendingLiveKeyUpdate(at: now)
            return
        }
        let elapsed = now - last
        if elapsed >= Self.liveKeyPublishInterval {
            pendingLiveKeyWorkItem?.cancel()
            pendingLiveKeyWorkItem = nil
            publishPendingLiveKeyUpdate(at: now)
        } else if pendingLiveKeyWorkItem == nil {
            let delay = Self.liveKeyPublishInterval - elapsed
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingLiveKeyWorkItem = nil
                guard self.liveKeyEnabled else {
                    self.clearPendingLiveKeyUpdate(resetPublishAnchor: true)
                    return
                }
                self.publishPendingLiveKeyUpdate(at: ProcessInfo.processInfo.systemUptime)
            }
            pendingLiveKeyWorkItem = item
            queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    /// 只在 aggregator queue 调用。
    private func publishPendingLiveKeyUpdate(at now: TimeInterval) {
        guard let usagePage = pendingLiveKeyPage else { return }
        let update = LiveKeyUpdate(
            usagePage: usagePage,
            usage: pendingLiveKeyUsage,
            totalDelta: pendingLiveTotalDelta,
            countsKPM: pendingLiveCountsKPM
        )
        pendingLiveKeyPage = nil
        pendingLiveTotalDelta = 0
        pendingLiveCountsKPM = false
        lastLiveKeyPublishAt = now
        onLiveKeyUpdate?(update)
    }

    /// 只在 aggregator queue 调用。HUD 关闭时完整清理，避免重新打开后补发旧键。
    private func clearPendingLiveKeyUpdate(resetPublishAnchor: Bool) {
        pendingLiveKeyWorkItem?.cancel()
        pendingLiveKeyWorkItem = nil
        pendingLiveKeyPage = nil
        pendingLiveKeyUsage = 0
        pendingLiveTotalDelta = 0
        pendingLiveCountsKPM = false
        if resetPublishAnchor { lastLiveKeyPublishAt = nil }
    }

    /// Live KPM 计数口径。只在 queue 上读写(setter 派到 queue,ingest/tick 也在 queue)。
    private var kpmMode: KPMMode = .all
    func setKPMMode(_ mode: KPMMode) {
        queue.async { [weak self] in self?.kpmMode = mode }
    }

    /// 开 / 关实时按键回调。走 queue 设置，避免和 ingest 的读取竞争。
    func setLiveKeyEnabled(_ on: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.liveKeyEnabled = on
            if !on { self.clearPendingLiveKeyUpdate(resetPublishAnchor: true) }
        }
    }

    /// 午夜跨日 / eraseAll 后清空每设备当天峰值累计,新的一天从 0 起算(EMA / 滑动窗保留——
    /// 打字不在午夜停;只清 running 峰值与去重锚点,确保峰值不跨天泄进新一天)。走 queue。
    func resetDevicePeaks() {
        queue.async { [weak self] in
            guard let self else { return }
            let now = self.wallNow()
            let day = self.currentDayStart(for: now)
            if day != self.peakDay {
                // 先把旧日 pending 数据和峰值以旧 peakDay 封口，再切日。
                _ = self.reconcileWallClock(now)
            } else {
                self.resetPeakAnchors(for: day)
            }
        }
    }

    /// 清空「当前按住的修饰键」。按住 ⌘ 时键盘拔出/蓝牙断连/系统睡眠,key-up 永远不来,
    /// 卡死的修饰键会让之后**每一个**按键都被记成组合键、持续污染 ModifierComboRecord。
    /// 由 KeyboardMonitor 的设备移除回调和 AppState 的睡眠通知兜底调用。
    func resetModifiers() {
        queue.async { [weak self] in self?.currentModifiers.removeAll() }
    }

    /// 退出前排水:把当前所有未 flush 的聚合数据立即推给 onFlush 系列回调,完成后在
    /// aggregator 队列上调 completion(届时下游的写库 Task 已全部入队)。不动 timer——
    /// 进程马上退出,无需收尾。
    func drainNow(_ completion: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            self?.flush()
            completion()
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.acceptingEvents = true
            // stop() → 长时间暂停 → start():currentBucketStart 还停在暂停前(跨午夜甚至是昨天),
            // 首个 tick 换桶之前的按键会记进旧时间戳的桶/错天——恢复时重置到当前桶边界。
            // 安全:stop() 已 flush 干净,没有未决计数引用旧值。
            _ = self.reconcileWallClock(self.wallNow())
            self.timer?.cancel()
            self.timer = nil
            self.timerCadence = nil
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.setEventHandler { [weak self] in self?.tick() }
            self.timer = t
            self.setTimerCadence(self.needsActiveTimer ? .active : .idle)
            t.resume()
            // 改时区 → 作废日边界缓存(注册一次,跨 start/stop 存活)。不作废的话,per-key/combo/
            // 点击热力图的 day 归属会沿用旧时区边界直到旧的"当天"过完。
            if self.tzObserver == nil {
                self.tzObserver = NotificationCenter.default.addObserver(
                    forName: NSNotification.Name.NSSystemTimeZoneDidChange, object: nil, queue: nil
                ) { [weak self] _ in
                    guard let self else { return }
                    self.queue.async {
                        self.cachedDayStart = .distantPast
                        self.cachedNextDayStart = .distantPast
                    }
                }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            // 必须先关入口再 flush：已经排在 stop 前的事件会被计入，stop 后才到队列的
            // monitor 回调会在各 ingest 入口被丢弃，不会越过退出/擦除 barrier。
            self.acceptingEvents = false
            self.flush()
            self.timer?.cancel()
            self.timer = nil
            self.timerCadence = nil
            self.clearPendingLiveKeyUpdate(resetPublishAnchor: true)
            self.currentModifiers.removeAll()

            // Pause / resume 是一条新的实时仪表会话：不携带暂停前的滑动窗、EMA、
            // 1 秒活跃标记或 timer 锚点；当日历史 peak 已在上面的 flush 中保留。
            self.kpmPressTimes.removeAll(keepingCapacity: true)
            self.emaKPM = 0
            self.lastKPMTick = nil
            self.lastPushedKPM = -1
            self.lastReadoutAt = nil
            self.lastLiveTickAt = nil
            self.tickKPMKeystrokes = 0
            self.kpmDeviceTimes.removeAll(keepingCapacity: true)
            self.kpmDeviceEMA.removeAll(keepingCapacity: true)
        }
    }

    /// 来自 KeyboardMonitor 回调线程的事件入口（非 actor，使用内部 queue 串行化）。
    /// `usagePage` 用于区分字母键页 (0x07) 与 Consumer 页 (0x0C, 音量/媒体)。
    func ingest(deviceKey: String, usagePage: UInt32, usage: UInt32, isKeyDown: Bool) {
        let capturedAt = wallNow()
        queue.async { [weak self] in
            guard let self, self.acceptingEvents else { return }
            let capturedAppContext = self.currentAppContext
            self.acceptTimeEvent(at: capturedAt) {
            let eventDay = self.reconcileWallClock(capturedAt)
            // 空闲 timer 可能还要近 1s 才触发；首个键先把 deadline 拉回 80ms。
            self.setTimerCadence(.active)
            // 修饰键状态跟踪（key-down 加入，key-up 移除）—— 只在 Keyboard 页有效。
            if let mod = HIDUsageMapper.modifier(usagePage: usagePage, usage: usage) {
                if isKeyDown { self.currentModifiers.insert(mod) }
                else         { self.currentModifiers.remove(mod) }
            }
            guard isKeyDown else { return }

            let category = HIDUsageMapper.category(usagePage: usagePage, usage: usage)
            // .other 的 Consumer 事件（很多 Apple 私有 / 系统控制）不计入，避免噪音。
            guard category != .other || usagePage == UInt32(kHIDPage_KeyboardOrKeypad) else {
                // 仍更新 HUD last-key，但不增加 Today / KPM。
                self.enqueueLiveKeyUpdate(
                    usagePage: usagePage,
                    usage: usage,
                    totalDelta: 0,
                    countsKPM: false
                )
                return
            }
            if self.briefConfiguration.enabled, self.briefDesktopReady {
                let keyboard = self.briefKeyboard(for: deviceKey)
                self.emitBrief(.key(keyboard, isModifier: category == .modifier, at: self.briefNow))
                self.briefRawKeyboard = deviceKey
            }
            var counters = self.perDevice[deviceKey] ?? Counters()
            counters.ingest(category)
            self.perDevice[deviceKey] = counters

            // HUD 显隐跟随 KPM Mode:这把键是否计入当前 KPM 口径。`.all`(All) 无条件 true,
            // 所以 All 模式下任何键盘键(含不在布局图里的)都触发,只排除上面已滤掉的 .other 噪音键。
            let countsKPM = self.kpmMode.counts(usagePage: usagePage, usage: usage, category: category)
            if countsKPM { self.tickKPMKeystrokes += 1 }

            // HUD 连续输入合并到最多 20Hz：Today 累加全部键，last-key 只保留最新；首键即时推送。
            self.enqueueLiveKeyUpdate(
                usagePage: usagePage,
                usage: usage,
                totalDelta: 1,
                countsKPM: countsKPM
            )

            // Per-app 击键归因：仅在 modifier 之外的键计入（避免对单纯按 ⌘ 不松手的场景刷数）。
            if category != .modifier, let ctx = capturedAppContext {
                var ac = self.perAppCounters[ctx.bundleID] ?? AppCounters(displayName: ctx.displayName)
                // 显示名跟最新拿到的为准（同 bundle 改名罕见，但不至于贵）。
                ac.displayName = ctx.displayName
                ac.keystrokes += 1
                self.perAppCounters[ctx.bundleID] = ac
            }

            // Per-key 按天计数（用于键盘热力图）。粒度严格按天，无子日时序。
            let pk = PendingKey(deviceKey: deviceKey, day: eventDay, usagePage: usagePage, usage: usage)
            self.pendingKeyCounts[pk, default: 0] += 1

            // 修饰键组合：当 non-modifier 键按下，且存在修饰键
            if category != .modifier, !self.currentModifiers.isEmpty {
                let modsString = self.currentModifiers
                    .sorted { $0.rawValue < $1.rawValue }
                    .map(\.symbol)
                    .joined()
                let base = HIDUsageMapper.baseKeyLabel(usagePage: usagePage, usage: usage)
                let pc = PendingCombo(day: eventDay, deviceKey: deviceKey, modifiers: modsString, baseKey: base)
                self.pendingCombos[pc, default: 0] += 1
            }

            // Live KPM:按 KPM 口径(卡丁车/拉力赛/方程式)过滤后记一个时间戳,tick 里算滑动窗速率。
            // 同步记进每设备窗口 —— Keyboards 页要「这把键盘」的精确峰值(同口径,只是分设备)。
            if countsKPM {
                let now = ProcessInfo.processInfo.systemUptime
                self.kpmPressTimes.append(now)
                self.kpmDeviceTimes[deviceKey, default: []].append(now)
            }
            }
        }
    }

    /// CGEventTap 鼠标监听的入口。所有 trackpad / Magic Mouse / 外接鼠标的事件都走这里
    /// （session 层、驱动之后的统一通道，比 IOHIDManager Button page 全：Apple trackpad
    /// 不发标准 HID button report）。`deviceKey` 用合成 ID `system.mouse`，所有桌面鼠标
    /// 活动聚合到一个虚拟设备下——我们不按物理鼠标区分点击。
    static let desktopMouseDeviceKey = "system.mouse"

    func ingestMouseButton(_ kind: MouseEventMonitor.ButtonKind) {
        let capturedAt = wallNow()
        queue.async { [weak self] in
            guard let self, self.acceptingEvents else { return }
            let capturedAppContext = self.currentAppContext
            self.acceptTimeEvent(at: capturedAt) {
            _ = self.reconcileWallClock(capturedAt)
            var counters = self.perDeviceMouse[Self.desktopMouseDeviceKey] ?? MouseCounters()
            self.emitBrief(.click(at: self.briefNow))
            switch kind {
            case .left:   counters.left += 1
            case .right:  counters.right += 1
            case .middle: counters.middle += 1
            }
            self.perDeviceMouse[Self.desktopMouseDeviceKey] = counters

            // Per-app 左键归因。
            if kind == .left, let ctx = capturedAppContext {
                var ac = self.perAppCounters[ctx.bundleID] ?? AppCounters(displayName: ctx.displayName)
                ac.displayName = ctx.displayName
                ac.leftClicks += 1
                self.perAppCounters[ctx.bundleID] = ac
            }
            }
        }
    }

    func ingestMouseScroll(lines: Int) {
        let capturedAt = wallNow()
        queue.async { [weak self] in
            guard let self, self.acceptingEvents else { return }
            self.acceptTimeEvent(at: capturedAt) {
            _ = self.reconcileWallClock(capturedAt)
            var counters = self.perDeviceMouse[Self.desktopMouseDeviceKey] ?? MouseCounters()
            self.emitBrief(.scroll(lines: lines, at: self.briefNow))
            counters.scroll += lines
            self.perDeviceMouse[Self.desktopMouseDeviceKey] = counters
            }
        }
    }

    /// 点击热力图格子入口。`displayKey` = 落在哪块屏；`gridX/gridY` 已是该屏内量化后的
    /// 网格索引（原始屏幕坐标在 MouseEventMonitor 回调里就量化掉了）。按天 × 屏 × 格子 ×
    /// button 累加，flush 时按天 upsert。
    func ingestMouseClickCell(displayKey: String, gridX: Int, gridY: Int, button: Int) {
        let capturedAt = wallNow()
        queue.async { [weak self] in
            guard let self, self.acceptingEvents else { return }
            self.acceptTimeEvent(at: capturedAt) {
            let day = self.reconcileWallClock(capturedAt)
            let key = PendingClickCell(
                day: day,
                displayKey: displayKey,
                gridX: gridX,
                gridY: gridY,
                button: button
            )
            self.pendingClickCells[key, default: 0] += 1
            }
        }
    }

    /// AppContextWatcher 在前台 app 切换时调，把「当前 app」缓存进来，
    /// 后续的 keystroke/mouse 都按这个 bundle 归因。
    func updateAppContext(_ ctx: AppContext?) {
        updateAppContext(ctx, observedAt: BriefInstant(wall: wallNow(), monotonic: monotonicNow()))
    }

    func updateAppContext(_ ctx: AppContext?, observedAt: BriefInstant) {
        queue.async { [weak self] in
            guard let self, observedAt.monotonic >= self.lastContextObservedAt else { return }
            self.lastContextObservedAt = observedAt.monotonic
            self.currentAppContext = ctx
            self.emitBrief(.app(ctx ?? .unknown, at: observedAt))
        }
    }

    private var briefNow: BriefInstant { BriefInstant(wall: wallNow(), monotonic: monotonicNow()) }
    private func briefKeyboard(for raw: String) -> BriefKeyboard {
        let resolver = KeyboardIdentityResolver(snapshot: briefConfiguration.identities)
        return BriefKeyboard(id: resolver.canonicalID(for: raw), displayName: resolver.displayName(for: raw))
    }
    func configureBrief(_ configuration: BriefConfiguration) {
        queue.async { [weak self] in
            guard let self else { return }
            if configuration.epoch != self.briefConfiguration.epoch || !configuration.enabled {
                self.briefTracker.reset()
                self.briefRawKeyboard = nil
            }
            if configuration.enabled != self.briefConfiguration.enabled || configuration.epoch != self.briefConfiguration.epoch || configuration.idleThreshold != self.briefConfiguration.idleThreshold {
                self.briefDiagnostics.record(.init(event: .configuration, thresholdSeconds: configuration.idleThreshold,
                    enabled: configuration.enabled, epoch: configuration.epoch))
            }
            self.briefConfiguration = configuration
            self.briefTracker.setIdleThreshold(configuration.idleThreshold)
            if let raw = self.briefRawKeyboard {
                self.briefTracker.reidentifyCurrentKeyboard(self.briefKeyboard(for: raw))
            }
            // Reopening while the foreground app is unchanged must still seed attribution.
            _ = self.briefTracker.apply(.app(self.currentAppContext ?? .unknown, at: self.briefNow))
        }
    }
    func receiveBriefActivity(lastInputAt: BriefInstant, sampledAt: BriefInstant) {
        queue.async { [weak self] in
            guard let self else { return }
            let gap = self.briefLastSample.map { sampledAt.monotonic - $0.sampled }
            self.briefLastSample = (sampledAt.monotonic - lastInputAt.monotonic, sampledAt.monotonic, gap)
            // One sample every 30 seconds, even when gated, reveals missing/stalled polling.
            if self.briefLastSampleLog.map({ sampledAt.monotonic - $0 >= 30 }) ?? true {
                self.briefLastSampleLog = sampledAt.monotonic
                self.briefDiagnostics.record(self.briefDiagnosticEntry(event: .sample, source: .activity))
            }
            self.emitBrief(.activity(lastInputAt: lastInputAt, sampledAt: sampledAt))
        }
    }
    func endBrief(_ reason: BriefEndReason, at: BriefInstant) {
        queue.async { [weak self] in self?.emitBrief(.end(reason, at: at)) }
    }
    func setBriefDesktopReady(_ ready: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            if ready, !self.briefDesktopReady {
                // Foreground observations continue while locked, although Brief input is gated.
                // Seed the latest known app before the first unlocked key/click arrives.
                _ = self.briefTracker.apply(.app(self.currentAppContext ?? .unknown, at: self.briefNow))
            }
            if ready != self.briefDesktopReady {
                self.briefDiagnostics.record(.init(event: .desktop, desktopReady: ready))
            }
            self.briefDesktopReady = ready
        }
    }
    private func emitBrief(_ input: BriefInput) {
        guard briefConfiguration.enabled, briefDesktopReady else { return }
        let before = briefTracker.diagnosticLastActivity
        let effects = briefTracker.apply(input)
        guard !effects.isEmpty else { return }
        for effect in effects {
            var entry = briefDiagnosticEntry(event: .began, source: input.diagnosticSource)
            switch effect {
            case .began: break
            case let .ended(summary, reason):
                entry.event = .boundary; entry.reason = reason.diagnosticSource
                entry.summaryID = summary?.id
                entry.sessionEndedAt = summary?.endedAt
                entry.decision = summary == nil ? .belowThreshold : .eligible
                entry.activityAgeSeconds = before.map { max(0, monotonicNow() - $0.monotonic).rounded() }
            }
            briefDiagnostics.record(entry)
        }
        onBriefSignal?(BriefSignal(epoch: briefConfiguration.epoch, effects: effects))
    }

    private func briefDiagnosticEntry(event: BriefDiagnostics.Event, source: BriefDiagnostics.Source) -> BriefDiagnostics.Entry {
        let now = monotonicNow()
        return .init(time: wallNow(), event: event, source: source,
            thresholdSeconds: briefConfiguration.idleThreshold,
            sampledIdleSeconds: briefLastSample.map { $0.idle.rounded() },
            sampleAgeSeconds: briefLastSample.map { max(0, now - $0.sampled).rounded() },
            activityAgeSeconds: briefTracker.diagnosticLastActivity.map { max(0, now - $0.monotonic).rounded() },
            sampleGapSeconds: briefLastSample?.gap.map { $0.rounded() },
            sampleValid: briefLastSample == nil ? nil : true,
            enabled: briefConfiguration.enabled, desktopReady: briefDesktopReady,
            hasSession: briefTracker.diagnosticHasSession, epoch: briefConfiguration.epoch)
    }

    private func tick() {
        let wall = wallNow()
        if let state = timeState, wall >= state.nextBoundary, !timeBoundaryPending {
            timeBoundaryPending = true
            onTimeBoundaryNeeded?(.clockTick(at: state.nextBoundary, context: state.current.context), timeEpoch)
        }
        let mono = ProcessInfo.processInfo.systemUptime   // 单调钟:墙钟回拨免疫
        // 1) Live KPM(每 tick,~liveTickSec):滑动计数窗 → EMA。空闲时窗剪空 → raw=0 → 指数衰减到 0。
        let dt = lastKPMTick.map { mono - $0 } ?? KPM.liveTickSec
        lastKPMTick = mono
        let cutoff = mono - KPM.liveWindowSec
        kpmPressTimes.removeAll { $0 < cutoff }
        let raw = Double(kpmPressTimes.count) / KPM.liveWindowSec * 60.0
        // 不对称 EMA:升快(τ↑)、落慢(τ↓)—— 停手时数字黏住、缓降可读。EMA 每 tick 更新。
        let tau = raw > emaKPM ? KPM.liveTauUp : KPM.liveTauDown
        emaKPM += (1 - exp(-dt / tau)) * (raw - emaKPM)
        // 数字读数节流:每 liveReadoutSec 取一次 EMA 再推(仅变化时),让 HUD 数字稳、不逐帧晃。
        if lastReadoutAt.map({ mono - $0 >= KPM.liveReadoutSec }) ?? true {
            lastReadoutAt = mono
            let out = Int(emaKPM.rounded())
            // Feed every readout: a new session may start while the displayed KPM is unchanged.
            emitBrief(.kpm(value: out, at: briefNow))
            if out != lastPushedKPM {
                lastPushedKPM = out
                if out > dailyPeak { dailyPeak = out }
                onLiveCounter?(out)
            }
        }

        // 1b) 每设备同口径 gauge —— 维护各键盘当天峰值。只对活跃设备 tick,窗空且 EMA 归零即移出。
        if !kpmDeviceTimes.isEmpty {
            for dev in Array(kpmDeviceTimes.keys) {
                kpmDeviceTimes[dev]!.removeAll { $0 < cutoff }
                let r = Double(kpmDeviceTimes[dev]!.count) / KPM.liveWindowSec * 60.0
                var e = kpmDeviceEMA[dev] ?? 0
                let tauD = r > e ? KPM.liveTauUp : KPM.liveTauDown
                e += (1 - exp(-dt / tauD)) * (r - e)
                kpmDeviceEMA[dev] = e
                let p = Int(e.rounded())
                if p > (kpmDevicePeak[dev] ?? 0) { kpmDevicePeak[dev] = p }
                if kpmDeviceTimes[dev]!.isEmpty && e < 0.5 {   // 闲置:窗空 + EMA 归零 → 移出活跃集(峰值已留存)
                    kpmDeviceTimes[dev] = nil
                    kpmDeviceEMA[dev] = nil
                }
            }
        }

        // 2) ~1s 节流:HUD 今日实时 Today + 自动显隐,以及 5s flush 边界检查(频率口径同原 1Hz)。
        if lastLiveTickAt.map({ mono - $0 >= 1.0 }) ?? true {
            lastLiveTickAt = mono
            let unflushed = perDevice.values.reduce(0) { $0 + $1.total }
            let active = tickKPMKeystrokes > 0   // HUD 显隐跟随 KPM:这一秒有计入 KPM 口径的键
            tickKPMKeystrokes = 0
            // onLiveTick 会把 UI 对账到绝对值；尚未发布的键只需继续补 last-key 动效，不能
            // 再把相同增量加一遍。保留 pending page/usage/countsKPM 给 20Hz trailing publish。
            pendingLiveTotalDelta = 0
            onLiveTick?(unflushed, active)

            // 桶边界仍用墙钟——桶的 timestamp 语义就是墙钟时刻。
            if !timeBoundaryPending { _ = reconcileWallClock(wallNow()) }
        }

        if timerCadence == .active, !needsActiveTimer {
            setTimerCadence(.idle)
        }
    }

    private func flush() {
        let hasMouse = !perDeviceMouse.isEmpty
        let hasClicks = !pendingClickCells.isEmpty
        let hasApps = !perAppCounters.isEmpty
        var risenPeaks: [String: Int] = [:]
        for (dev, p) in kpmDevicePeak where p > (kpmDeviceLastFlushed[dev] ?? 0) {
            risenPeaks[dev] = p
        }
        let risenDailyPeak = dailyPeak > dailyPeakLastFlushed ? dailyPeak : 0
        let hasPeaks = risenDailyPeak > 0 || !risenPeaks.isEmpty
        guard !perDevice.isEmpty || !pendingCombos.isEmpty || !pendingKeyCounts.isEmpty
                || hasMouse || hasClicks || hasApps || hasPeaks else { return }
        // 这批键即将进入 DB；若 20Hz trailing 尚未发布，只保留其 last-key 展示，避免
        // onFlush 清零 liveUnflushed 后又把已落库的 delta 加回去。
        pendingLiveTotalDelta = 0
        var bucketSnapshots: [BucketSnapshot] = []
        for (deviceKey, counters) in perDevice where counters.total > 0 {
            bucketSnapshots.append(.init(
                deviceKey: deviceKey,
                bucketStart: currentBucketStart,
                total: counters.total,
                backspaces: counters.backspaces,
                modifiers: counters.modifiers,
                letters: counters.letters,
                digits: counters.digits,
                space: counters.space,
                other: counters.other
            ))
        }
        var comboSnapshots: [ComboSnapshot] = []
        for (pc, count) in pendingCombos where count > 0 {
            comboSnapshots.append(.init(
                day: pc.day,
                deviceKey: pc.deviceKey,
                modifiers: pc.modifiers,
                baseKey: pc.baseKey,
                count: count
            ))
        }
        var keyDeltaSnapshots: [KeyDelta] = []
        for (pk, delta) in pendingKeyCounts where delta > 0 {
            keyDeltaSnapshots.append(.init(
                deviceKey: pk.deviceKey,
                day: pk.day,
                usagePage: pk.usagePage,
                usage: pk.usage,
                delta: delta
            ))
        }
        var mouseSnapshots: [MouseSnapshot] = []
        for (deviceKey, m) in perDeviceMouse where (m.left + m.right + m.middle + m.scroll) > 0 {
            mouseSnapshots.append(.init(
                deviceKey: deviceKey,
                bucketStart: currentBucketStart,
                leftClicks: m.left,
                rightClicks: m.right,
                middleClicks: m.middle,
                scrollLines: m.scroll
            ))
        }
        var clickCellSnapshots: [ClickCellSnapshot] = []
        for (cell, delta) in pendingClickCells where delta > 0 {
            clickCellSnapshots.append(.init(
                day: cell.day,
                displayKey: cell.displayKey,
                gridX: cell.gridX,
                gridY: cell.gridY,
                button: cell.button,
                delta: delta
            ))
        }
        var appSnapshots: [AppKeystrokeSnapshot] = []
        for (bid, ac) in perAppCounters where (ac.keystrokes + ac.leftClicks) > 0 {
            appSnapshots.append(.init(
                bundleID: bid,
                displayName: ac.displayName,
                bucketStart: currentBucketStart,
                keystrokes: ac.keystrokes,
                leftClicks: ac.leftClicks
            ))
        }
        perDevice.removeAll(keepingCapacity: true)
        pendingCombos.removeAll(keepingCapacity: true)
        pendingKeyCounts.removeAll(keepingCapacity: true)
        perDeviceMouse.removeAll(keepingCapacity: true)
        pendingClickCells.removeAll(keepingCapacity: true)
        perAppCounters.removeAll(keepingCapacity: true)
        if risenDailyPeak > 0 { dailyPeakLastFlushed = risenDailyPeak }
        for (dev, p) in risenPeaks { kpmDeviceLastFlushed[dev] = p }
        var batch = FlushBatch(
            buckets: bucketSnapshots,
            combos: comboSnapshots,
            keyDeltas: keyDeltaSnapshots,
            mouse: mouseSnapshots,
            clickCells: clickCellSnapshots,
            appKeys: appSnapshots,
            peakDay: peakDay,
            dailyPeak: risenDailyPeak,
            devicePeaks: risenPeaks
        )
        batch.assignment = timeState?.current
        if timeState != nil { batch.segmentEnd = Self.bucketStart(for: currentBucketStart).addingTimeInterval(Self.bucketSeconds) }
        batch.epoch = timeEpoch
        onFlush?(batch)
    }


    private func acceptTimeEvent(at: Date, body: @escaping () -> Void) {
        if let state = timeState, (timeBoundaryPending || at >= state.nextBoundary) {
            deferredTimeEvents.append((at, body))
            if !timeBoundaryPending {
                timeBoundaryPending = true
                onTimeBoundaryNeeded?(.clockTick(at: state.nextBoundary, context: state.current.context), timeEpoch)
            }
        } else { body() }
    }

    var timeHooks: TimeProducerHooks {
        TimeProducerHooks(install: { [weak self] state, epoch in
            await self?.installTimeState(state, epoch: epoch)
        }, seal: { [weak self] boundary, persist in
            guard let self else { throw RuntimeStoreWriter.TimeWriteError.saveFailed }
            let batch = await self.takeTimeSeal(boundary)
            return try await persist(.events(batch), UUID())
        }, release: { [weak self] in await self?.releaseTimeEvents() })
    }

    private func installTimeState(_ state: DayTrackerState, epoch: Int64) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.timeState = state; self.timeEpoch = epoch
                self.timeSegmentStart = self.wallNow()
                self.currentBucketStart = max(Self.bucketStart(for: self.wallNow()), self.timeSegmentStart)
                self.peakDay = state.current.label.labelDate
                continuation.resume()
            }
        }
    }

    private func takeTimeSeal(_ boundary: TimeBoundary) async -> FlushBatch {
        await withCheckedContinuation { continuation in
            queue.async {
                self.timeBoundaryPending = true
                let callback = self.onFlush
                var sealed: FlushBatch?
                self.onFlush = { sealed = $0 }
                self.flush()
                self.onFlush = callback
                var batch = sealed ?? FlushBatch(buckets: [], combos: [], keyDeltas: [], mouse: [],
                    clickCells: [], appKeys: [], peakDay: self.peakDay, dailyPeak: 0, devicePeaks: [:])
                batch.assignment = self.timeState?.current ?? boundary.oldAssignment
                batch.epoch = boundary.epoch - 1
                batch.segmentEnd = boundary.observation.instant
                if sealed != nil { self.onTimeSealedFlush?(batch) }
                let changedDay = boundary.oldAssignment.dayID != boundary.advance.assignment.dayID
                self.timeState = boundary.advance.state; self.timeEpoch = boundary.epoch
                self.timeSegmentStart = boundary.observation.instant
                self.currentBucketStart = max(Self.bucketStart(for: self.wallNow()), self.timeSegmentStart)
                if changedDay { self.resetPeakAnchors(for: boundary.advance.assignment.label.labelDate) }
                continuation.resume(returning: batch)
            }
        }
    }

    private func releaseTimeEvents() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.timeBoundaryPending = false
                let events = self.deferredTimeEvents; self.deferredTimeEvents.removeAll(keepingCapacity: true)
                for (at, event) in events { self.acceptTimeEvent(at: at, body: event) }
                continuation.resume()
            }
        }
    }

    // MARK: - Time helpers

    static func bucketStart(for date: Date) -> Date {
        let seconds = floor(date.timeIntervalSinceReferenceDate / bucketSeconds) * bucketSeconds
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
}
