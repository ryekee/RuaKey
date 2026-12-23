import Foundation
import SQLite3
import SwiftData

/// 纯查询，无副作用、无 actor 隔离——可在主线程同步调用，也可在后台 `@ModelActor`
/// 的 context 上调用（见 `AppState` 的切日期后台快照路径）。返回类型为 Sendable 派生结构。
/// ⚠️ 两个例外仍返回 `@Model`:`todayBuckets` 与 `bootEvents`——它们的结果**只能在取出它们
/// 的同一 context 内消费,绝不能越 actor 边界传递**（现有调用方均满足;新调用方注意）。
enum StatsQueries {
    /// Resolve captured time zones once per context during a saved bucket scan.
    /// A missing capture uses the same local calendar as the SwiftData queries.
    struct SavedBucketCalendars {
        private let fallback = Calendar.current
        private var byRowID: [Int64: Calendar] = [:]

        mutating func calendar(statement: OpaquePointer?, keyColumn: Int32, identifierColumn: Int32) -> Calendar {
            let key = sqlite3_column_int64(statement, keyColumn)
            if let calendar = byRowID[key] { return calendar }
            guard let text = sqlite3_column_text(statement, identifierColumn),
                  let zone = TimeZone(identifier: String(cString: text)) else { return fallback }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            byRowID[key] = calendar
            return calendar
        }
    }

    /// Only read committed rows directly. Contexts with pending edits must use SwiftData.
    static func withReadOnlyStore<Result>(context: ModelContext, _ body: (OpaquePointer) -> Result?) -> Result? {
        let configurations = context.container.configurations
        guard !context.hasChanges, configurations.count == 1,
              let configuration = configurations.first, !configuration.isStoredInMemoryOnly else { return nil }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(configuration.url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle else { return nil }
        return body(handle)
    }

    /// `KeyboardRecord` remains the metadata source for callers that have not yet loaded an Identity
    /// snapshot. Membership and canonical presentation still resolve exclusively through one resolver.
    static func keyboardIdentityResolver(
        identitySnapshot: KeyboardIdentitySnapshot,
        keyboards: [KeyboardRecord]
    ) -> KeyboardIdentityResolver {
        var snapshot = identitySnapshot
        for keyboard in keyboards where snapshot.devicesByKey[keyboard.deviceKey] == nil {
            snapshot.devicesByKey[keyboard.deviceKey] = KeyboardDeviceMetadata(
                deviceKey: keyboard.deviceKey,
                displayName: keyboard.displayName,
                transport: keyboard.transport,
                vendorID: keyboard.vendorID,
                productID: keyboard.productID,
                serialNumber: keyboard.serialNumber,
                locationID: keyboard.locationID,
                firstSeenAt: keyboard.firstSeenAt,
                lastSeenAt: keyboard.lastSeenAt
            )
        }
        return KeyboardIdentityResolver(snapshot: snapshot)
    }

    static func todayBuckets(context: ModelContext, day: Date = .now) -> [KeystrokeBucket] {
        let start = TimeQueryContext.label(day, context: context)
        let end = TimeQueryContext.calendar(context).date(byAdding: .day, value: 1, to: start) ?? start
        return TimeQueryContext.rows(KeystrokeBucket.self, context: context, from: start, to: end)
    }

    static func dailyTotals(context: ModelContext, day: Date) -> DailyTotals {
        guard TimeQueryContext.hasLedger(context) else { return dailyTotals(buckets: todayBuckets(context: context, day: day)) }
        let label = TimeQueryContext.label(day, context: context)
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: #Predicate { $0.day == label }))) ?? []
        var totals = DailyTotals()
        for row in rows {
            totals.total += row.total; totals.backspaces += row.backspaces; totals.modifiers += row.modifiers
            totals.letters += row.letters; totals.digits += row.digits; totals.space += row.space; totals.other += row.other
        }
        return totals
    }

    static func dailyTotals(buckets: [KeystrokeBucket]) -> DailyTotals {
        var t = DailyTotals()
        for b in buckets {
            t.total += b.total
            t.backspaces += b.backspaces
            t.modifiers += b.modifiers
            t.letters += b.letters
            t.digits += b.digits
            t.space += b.space
            t.other += b.other
        }
        return t
    }

    static func breakdown(
        buckets: [KeystrokeBucket],
        keyboards: [KeyboardRecord],
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> [KeyboardBreakdown] {
        let resolver = keyboardIdentityResolver(
            identitySnapshot: identitySnapshot, keyboards: keyboards
        )
        var sums: [String: Int] = [:]
        for b in buckets {
            sums[resolver.canonicalID(for: b.deviceKey), default: 0] += b.total
        }
        let grand = sums.values.reduce(0, +)
        var out: [KeyboardBreakdown] = []
        for (key, count) in sums {
            let transport = resolver.transport(forCanonicalID: key)
            out.append(.init(
                id: key,
                displayName: resolver.displayName(for: key),
                transport: transport.isEmpty ? "unknown" : transport,
                keystrokes: count,
                share: grand > 0 ? Double(count) / Double(grand) : 0
            ))
        }
        return out.sorted(by: { $0.keystrokes > $1.keystrokes })
    }

    static func speedSeries(
        buckets: [KeystrokeBucket],
        windowMinutes: Int = 5
    ) -> [SpeedPoint] {
        // 把 5 秒桶聚合为 1 分钟点
        let minuteBuckets = Dictionary(
            grouping: buckets,
            by: { (b: KeystrokeBucket) -> Date in
                let interval = b.timestamp.timeIntervalSinceReferenceDate
                let minute = floor(interval / 60) * 60
                return Date(timeIntervalSinceReferenceDate: minute)
            }
        )
        return minuteBuckets
            .map { SpeedPoint(id: $0.key, kpm: $0.value.reduce(0) { $0 + $1.total }) }
            .sorted(by: { $0.id < $1.id })
    }

    /// 把 5s 桶重建成 **与实时 Live KPM 同口径**的速度序列 —— 离线侧(Keyboards 画像 / 历史日
    /// peak / Peak 时刻)全部走它,保证和 Dashboard 的 Live/Peak KPM 一致(曲线最高点 == Peak)。
    ///
    /// 口径:每个 5s 桶视作「桶内均匀」→ 瞬时速率 `count × (60/5)`,再过和 live 路径**一模一样**
    /// 的不对称 EMA(升 `KPM.liveTauUp` / 落 `KPM.liveTauDown`,常数直接复用)。隐私铁律下离线
    /// 只有 5s 桶、**永不存更细子桶时序**,故无法逐字节复现 live 的 3.8s 滑窗;但在 5s 粒度上,
    /// 3.8s 滑窗相对 5s 桶不再提供额外信息(没有子桶时序可分),按桶步进即最忠实重建。
    /// **均匀打字时与 live 无偏**(持续 raw = count×12 正好等于 live 在均匀突发下的 raw);仅当真实
    /// 击键在 5s 内成簇/留空时与 live 偏离(成簇时 live 可更高),故这是个量级一致的中心估计——
    /// 足以让 Keyboards/历史日/Peak 各页与 Dashboard 口径对齐、消除"键盘峰值系统性低于 Dashboard"。
    /// 空段按 5s 衰减,EMA 落回近 0 即跳过余下空段(O(活跃桶))。
    static func liveCaliberSeries(buckets: [KeystrokeBucket]) -> [SpeedPoint] {
        // 只吃真 5s 行:被分层保留上卷成小时桶的老数据(activeSlots > 1)喂进 EMA 会得出
        // 荒谬的瞬时速度(1h 的键数当 5s 突发)。老日子的 peak 已冻结在 DailySummary.peakKPM,
        // 速度曲线对 >保留窗口 的日子留空是诚实的降级。
        liveCaliberSeries(timedTotals: buckets.filter { $0.resolutionSeconds.map { $0 <= 5 } ?? ($0.activeSlots == 1) }.map { ($0.timestamp, $0.total) })
    }

    /// 同 `liveCaliberSeries(buckets:)`,但吃轻量 `(时刻, 击键数)` 序列——backfill 分页流式重算时
    /// 只从桶提取这两个字段、不跨天持有 @Model 对象(内存恒定)。算法体与 buckets 版共用,口径逐字一致。
    static func liveCaliberSeries(timedTotals: [(Date, Int)]) -> [SpeedPoint] {
        guard !timedTotals.isEmpty else { return [] }
        // 同一 5s 时间点多设备相加(combined 口径 ≥ 任何单设备,保证 Dashboard 峰 ≥ 各 Keyboard 峰)
        var byTime: [Date: Int] = [:]
        for (t, total) in timedTotals where total > 0 { byTime[t, default: 0] += total }
        return liveCaliberSeries(totalsByTime: byTime)
    }

    static func liveCaliberSeries(totalsByTime byTime: [Date: Int]) -> [SpeedPoint] {
        let times = byTime.keys.sorted()
        guard !times.isEmpty else { return [] }

        let step = EventAggregator.bucketSeconds          // 5s 网格(= 桶粒度,EMA 步长)
        let instScale = 60.0 / step                       // 桶内键数 → 瞬时 KPM
        let floorKPM = 0.5                                // EMA 衰减到此以下视作归零,跳过后续空段

        var out: [SpeedPoint] = []
        out.reserveCapacity(times.count)
        var ema = 0.0
        func emaStep(_ raw: Double) {                     // 不对称 EMA,dt 恒为一格 step
            let tau = raw > ema ? KPM.liveTauUp : KPM.liveTauDown
            ema += (1 - exp(-step / tau)) * (raw - ema)
        }

        for (i, t) in times.enumerated() {
            emaStep(Double(byTime[t]!) * instScale)       // 有活动的 5s 桶
            out.append(SpeedPoint(id: t, kpm: Int(ema.rounded())))
            guard i + 1 < times.count else { break }
            // 到下一个活动桶之间的空段:按 5s 衰减(raw=0),直到 EMA 落回近 0 就跳过余下空段
            let nextStart = times[i + 1].timeIntervalSinceReferenceDate
            var cursor = t.timeIntervalSinceReferenceDate + step
            while cursor < nextStart - 0.001 && ema >= floorKPM {
                emaStep(0)
                out.append(SpeedPoint(id: Date(timeIntervalSinceReferenceDate: cursor), kpm: Int(ema.rounded())))
                cursor += step
            }
            if ema < floorKPM { ema = 0 }                 // 跨过剩余空段,下一桶从静止干净起步
        }
        return out
    }

    /// Three consecutive empty 5s slots separate typing intervals.
    static let typingPauseSeconds = 15

    /// 单日「KPM 随时间」双轨：实线 = 连续 5s 网格(首→末活跃, 0 填充)的瞬时 keys/min
    /// 过**双通道箱滑窗**(≈三角窗)→ 平静的持续速度；虚线 = `liveCaliberSeries`(口径= Live/Peak KPM)。
    /// 纯派生现有 5s 桶，**无新存储字段、不落库**。原型口径见 docs/.../2026-06-19-kpm-over-time-dashboard-design.md。
    static func kpmActivitySeries(buckets: [KeystrokeBucket]) -> KPMActivitySeries {
        // 同一 5s 时刻多设备相加(combined 口径，与 liveCaliberSeries 一致)。
        // 同 liveCaliberSeries:上卷小时行(activeSlots > 1)不进速度网格。
        var byTime: [Date: Int] = [:]
        for b in buckets where b.total > 0 && (b.resolutionSeconds == nil ? b.activeSlots == 1 : b.resolutionSeconds! <= 5) { byTime[b.timestamp, default: 0] += b.total }
        let times = byTime.keys.sorted()
        guard let first = times.first, let last = times.last else { return .empty }

        let step = EventAggregator.bucketSeconds              // 5s
        let instScale = 60.0 / step                           // 桶内键数 → 瞬时 KPM (=12)
        let base = first.timeIntervalSinceReferenceDate
        let n = Int((last.timeIntervalSinceReferenceDate - base) / step) + 1
        var grid = [Double](repeating: 0, count: max(n, 1))
        var activeSeconds = 0.0
        var keystrokes = 0
        var previousEnd: Date?
        for t in times {
            guard let total = byTime[t] else { continue }
            // Count simultaneous keyboards once for time, and all their presses for volume.
            if let previousEnd {
                let pause = t.timeIntervalSince(previousEnd)
                if pause < Double(typingPauseSeconds) { activeSeconds += max(0, pause) }
            }
            activeSeconds += step
            previousEnd = t.addingTimeInterval(step)
            keystrokes += total
            let idx = Int((t.timeIntervalSinceReferenceDate - base) / step)
            if idx >= 0 && idx < grid.count { grid[idx] += Double(total) * instScale }
        }
        let win = 37                                          // ~3min 滑窗；双通道 ≈ 三角窗
        let smoothed = slidingMean(slidingMean(grid, win: win), win: win)
        var sustained: [KPMActivityPoint] = []
        sustained.reserveCapacity(smoothed.count)
        for (i, v) in smoothed.enumerated() {
            let t = Date(timeIntervalSinceReferenceDate: base + Double(i) * step)
            sustained.append(KPMActivityPoint(t: t, sustained: Int(v.rounded())))
        }
        let activeKPM = Int((Double(keystrokes) * 60 / activeSeconds).rounded())
        return KPMActivitySeries(sustained: sustained, burst: liveCaliberSeries(buckets: buckets),
                                 activeKPM: activeKPM)
    }

    /// 居中箱滑窗均值(前缀和 O(n))。win ≤ 1 或空数组原样返回。
    private static func slidingMean(_ g: [Double], win: Int) -> [Double] {
        guard g.count > 1, win > 1 else { return g }
        let n = g.count
        var pref = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { pref[i + 1] = pref[i] + g[i] }
        let half = win / 2
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let a = max(0, i - half)
            let b = min(n, i + half + 1)
            out[i] = (pref[b] - pref[a]) / Double(b - a)
        }
        return out
    }

    /// 单日「per-app × 时间」堆叠时间线 —— 给 Dashboard 的 Activity by App 图。把当天
    /// `AppKeystrokeBucket`(5s)上卷到 `bucketMinutes` 分钟桶 × app：当天 top-N app 各占一段、
    /// 其余并入 Other，只画首→末击键的活跃区间（中间空桶补 0，让面积如实落地）。
    /// **纯派生已有聚合，无新字段、无新隐私面**——只读「哪个 app 在哪个时段打了多少」，
    /// 重建不出输入内容；统计的是「归因到某前台 app 的击键」，纯修饰键/无 app 上下文不计入。
    static func appTimeline(
        context: ModelContext,
        day: Date,
        bucketMinutes: Int = 10,
        topApps: Int = 3
    ) -> AppTimelineSeries {
        let cal = TimeQueryContext.calendar(context)
        let start = TimeQueryContext.label(day, context: context)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return .empty }

        // 单次拉当天 app 击键 5s 桶,既用来定 top-N 也用来分桶(避免重复扫表)。
        let rows = TimeQueryContext.rows(AppKeystrokeBucket.self, context: context, from: start, to: end).filter { $0.keystrokes > 0 }
        guard !rows.isEmpty else { return .empty }

        // 1) 当天 per-app 总数 → top-N 命名 app(击键降序;并列时名字升序保稳定),其余并为 Other。
        var totals: [String: (name: String, count: Int)] = [:]
        for r in rows {
            var cur = totals[r.bundleID] ?? (r.displayName, 0)
            if !r.displayName.isEmpty { cur.name = r.displayName }   // 以最新非空名为准
            cur.count += r.keystrokes
            totals[r.bundleID] = cur
        }
        let ranked = totals.sorted {
            $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.value.name < $1.value.name
        }
        let named = Array(ranked.prefix(topApps))
        let indexOf = Dictionary(uniqueKeysWithValues: named.enumerated().map { ($1.key, $0) })
        let hasOther = ranked.count > named.count
        let slotCount = named.count + (hasOther ? 1 : 0)
        guard slotCount > 0 else { return .empty }
        let otherSlot = slotCount - 1

        // 2) 分桶：floor 到 bucketMinutes 边界（相对当天 0 点，桶边界稳定）。
        let bucketSec = Double(bucketMinutes * 60)
        let originRef = start.timeIntervalSinceReferenceDate
        var bins: [Date: [Int]] = [:]
        for r in rows {
            let offset = r.timestamp.timeIntervalSinceReferenceDate - originRef
            let k = floor(offset / bucketSec) * bucketSec + originRef
            let key = Date(timeIntervalSinceReferenceDate: k)
            var seg = bins[key] ?? Array(repeating: 0, count: slotCount)
            if let idx = indexOf[r.bundleID] {
                seg[idx] += r.keystrokes
            } else if hasOther {
                seg[otherSlot] += r.keystrokes
            }
            bins[key] = seg
        }
        let sortedKeys = bins.keys.sorted()
        guard let first = sortedKeys.first, let last = sortedKeys.last else { return .empty }

        // 3) 首→末活跃区间，逐桶补齐（中间空桶填 0）。
        var buckets: [AppTimelineBucket] = []
        var cursor = first
        while cursor <= last {
            let seg = bins[cursor] ?? Array(repeating: 0, count: slotCount)
            buckets.append(AppTimelineBucket(id: cursor, segments: seg, total: seg.reduce(0, +)))
            cursor = Date(timeIntervalSinceReferenceDate: cursor.timeIntervalSinceReferenceDate + bucketSec)
        }

        let legend = named.map { AppTimelineLegend(id: $0.key, displayName: $0.value.name, dayTotal: $0.value.count) }
        return AppTimelineSeries(apps: legend, hasOther: hasOther, buckets: buckets)
    }

    static func combosTop(
        context: ModelContext,
        day: Date = .now,
        limit: Int = 10,
        excludeShiftOnly: Bool = false
    ) -> [ComboTop] {
        let start = TimeQueryContext.label(day, context: context)
        let predicate = #Predicate<ModifierComboRecord> { $0.day == start }
        let descriptor = FetchDescriptor<ModifierComboRecord>(predicate: predicate)
        let records = (try? context.fetch(descriptor)) ?? []
        var grouped: [String: ComboTop] = [:]
        for r in records {
            if excludeShiftOnly && r.modifiers == "⇧" { continue }
            let key = r.modifiers + "|" + r.baseKey
            var c = grouped[key] ?? ComboTop(id: key, modifiers: r.modifiers, baseKey: r.baseKey, count: 0)
            c.count += r.count
            grouped[key] = c
        }
        return grouped.values
            .sorted(by: { $0.count > $1.count })
            .prefix(limit)
            .map { $0 }
    }

    /// 把今天的桶按小时聚合，返回长度 24 的数组（0~23 时）。
    static func hourlyTotals(buckets: [KeystrokeBucket], context: ModelContext? = nil) -> [Int] {
        var out = Array(repeating: 0, count: 24)
        let calendars = context.map { TimeQueryContext.capturedCalendars($0) } ?? [:]
        for b in buckets {
            let cal = b.contextID.flatMap { calendars[$0] } ?? Calendar.current
            let h = cal.component(.hour, from: b.timestamp)
            if h >= 0 && h < 24 { out[h] += b.total }
        }
        return out
    }

    /// 峰值 KPM = 序列最大值。现在吃的是 `liveCaliberSeries`(5s 桶 → 不对称 EMA 重建,与 Live KPM 同口径)。
    static func peakKPM(speedSeries: [SpeedPoint]) -> Int {
        speedSeries.map(\.kpm).max() ?? 0
    }

    /// 峰值时刻：峰值 KPM **出现在一天里的哪个时刻**，以及那一刻（峰值 60s 滚动窗口内）
    /// 击键最多的几个 app。全部由已有数据派生——时刻来自 5s 类别桶、app 来自 5s per-app 桶，
    /// **无新字段、无新隐私面**（窗口里只读「哪些 app 被打字 + 各打了多少」，仍是聚合元数据）。
    static func peakMoment(
        context: ModelContext,
        series: [SpeedPoint],
        topApps: Int = 3
    ) -> PeakMoment? {
        // max(by:) 对并列取最早出现的点 —— 峰值首次达成的时刻(与 Peak KPM 同口径)。
        guard let top = series.max(by: { $0.kpm < $1.kpm }), top.kpm > 0 else { return nil }
        let moment = top.id
        // 峰值反映 moment 处那段 ~liveWindowSec 的突发 —— 取这段附近的 per-app 桶归因「峰值时在打哪些 app」。
        // 纯展示用的模糊归因,窗口略放宽一格桶(含峰值桶 [moment, moment+5))求稳。
        let windowStart = moment.addingTimeInterval(-KPM.liveWindowSec)
        let windowEnd = moment.addingTimeInterval(EventAggregator.bucketSeconds)
        let predicate = #Predicate<AppKeystrokeBucket> {
            $0.timestamp > windowStart && $0.timestamp <= windowEnd && $0.keystrokes > 0
        }
        let appBuckets = (try? context.fetch(FetchDescriptor<AppKeystrokeBucket>(predicate: predicate))) ?? []
        var byApp: [String: (name: String, count: Int)] = [:]
        for b in appBuckets {
            var cur = byApp[b.bundleID] ?? (b.displayName, 0)
            cur.name = b.displayName        // 以最新名字为准
            cur.count += b.keystrokes
            byApp[b.bundleID] = cur
        }
        let apps = byApp.sorted { $0.value.count > $1.value.count }
            .prefix(topApps)
            .map { PeakApp(bundleID: $0.key, name: $0.value.name) }
        return PeakMoment(kpm: top.kpm, time: moment, apps: Array(apps))
    }

    static func weeklyAverageDailyTotal(context: ModelContext, today: Date = .now) -> Int {
        let history = dailyHistory(context: context, days: 7, endingAt: today)
        return history.isEmpty ? 0 : history.reduce(0) { $0 + $1.count } / history.count
    }

    // MARK: - T1.1 — range totals

    /// Lifetime 总和（不带下界）。读 `DailySummary`（每天一行），不再全表扫 5s 桶。
    static func lifetimeTotal(context: ModelContext) -> Int {
        let descriptor = FetchDescriptor<DailySummary>()
        let rows = (try? context.fetch(descriptor)) ?? []
        return rows.reduce(0) { $0 + $1.total }
    }

    /// Lifetime 纯字母区按键总和（`DailySummary.letters` 上卷）。CJK「字数」估算的分子
    /// （UI 层 estimatedCJKChars 用）；同 lifetimeTotal 读每天一行的汇总表，不扫桶。
    static func lifetimeLetters(context: ModelContext) -> Int {
        let descriptor = FetchDescriptor<DailySummary>()
        let rows = (try? context.fetch(descriptor)) ?? []
        return rows.reduce(0) { $0 + $1.letters }
    }

    /// 数据库里最早一条 summary 的 day（已是 startOfDay）。
    static func lifetimeFirstDay(context: ModelContext) -> Date? {
        var descriptor = FetchDescriptor<DailySummary>(
            sortBy: [SortDescriptor(\.day, order: .forward)]
        )
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first?.day
    }

    /// `DailySummary` 上的按天区间总和。`from`/`to` 都按天对齐（startOfDay 边界），`to` exclusive。
    static func summaryRangeTotal(context: ModelContext, from: Date, to: Date) -> Int {
        let predicate = #Predicate<DailySummary> { $0.day >= from && $0.day < to }
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: predicate))) ?? []
        return rows.reduce(0) { $0 + $1.total }
    }

    /// 7 天总和，ending at `endingAt` (exclusive end-of-day boundary)。
    static func range7dTotal(context: ModelContext, endingAt: Date) -> Int {
        dailyHistory(context: context, days: 7, endingAt: endingAt).reduce(0) { $0 + $1.count }
    }

    /// 30 天总和。
    static func range30dTotal(context: ModelContext, endingAt: Date) -> Int {
        dailyHistory(context: context, days: 30, endingAt: endingAt).reduce(0) { $0 + $1.count }
    }

    // MARK: - T1.2 / T1.3 / T1.7 — daily history

    /// 按天聚合 `days` 天的总击键数；零日填 0；最旧的在前。
    /// `endingAt` 默认 `.now`；返回的最后一项 `day` = `startOfDay(endingAt)`。
    static func dailyHistory(context: ModelContext, days: Int, endingAt: Date = .now, calendarGrid: Bool = false) -> [DailyCount] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt, calendarGrid: calendarGrid)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<DailySummary> {
            $0.day >= start && $0.day < endExclusive
        }
        let descriptor = FetchDescriptor<DailySummary>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        var byDay: [Date: Int] = [:]
        // 防御归并:day 是「写入时所在时区」的 startOfDay,换时区后与当前网格不再相等——
        // 精确键覆盖会让旧行静默显示 0(而范围总数仍算得进,图和卡片自相矛盾)。
        // 重归一到当前时区 startOfDay 并 += 累加,症状从"丢数据"降为"归到相邻日"。
        for r in rows { byDay[cal.startOfDay(for: r.day), default: 0] += r.total }
        let ledgerLabels = Set(((try? context.fetch(FetchDescriptor<StatisticalDayRecord>())) ?? []).map(\.label))
        return labels.map { d -> DailyCount in
            DailyCount(day: d, count: byDay[d] ?? 0, isExperienced: ledgerLabels.isEmpty || ledgerLabels.contains(d))
        }
    }

    /// 按月聚合，倒数 12 个月（含 endingAt 所在月，作为「month-to-date」尾部 bin）。
    static func monthlyHistory12(context: ModelContext, endingAt: Date = .now) -> [DailyCount] {
        let cal = TimeQueryContext.calendar(context)
        guard
            let endMonth = cal.dateInterval(of: .month, for: endingAt)?.start,
            let startMonth = cal.date(byAdding: .month, value: -11, to: endMonth)
        else { return [] }
        let endExclusive = cal.date(byAdding: .month, value: 1, to: endMonth) ?? endMonth
        let predicate = #Predicate<DailySummary> {
            $0.day >= startMonth && $0.day < endExclusive
        }
        let descriptor = FetchDescriptor<DailySummary>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        var byMonth: [Date: Int] = [:]
        for r in rows {
            guard let m = cal.dateInterval(of: .month, for: r.day)?.start else { continue }
            byMonth[m, default: 0] += r.total
        }
        return (0..<12).compactMap { offset -> DailyCount? in
            guard let m = cal.date(byAdding: .month, value: offset, to: startMonth) else { return nil }
            return DailyCount(day: m, count: byMonth[m] ?? 0)
        }
    }

    /// 每个设备的最近 N 天 daily 序列，键为 deviceKey。
    static func dailyHistoryByDevice(
        context: ModelContext,
        days: Int,
        endingAt: Date,
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> [String: [DailyCount]] {
        let resolver = KeyboardIdentityResolver(snapshot: identitySnapshot)
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [:] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<DeviceDailySummary> {
            $0.day >= start && $0.day < endExclusive
        }
        let descriptor = FetchDescriptor<DeviceDailySummary>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        // device -> day -> count(day 过 startOfDay 重归一,换时区后裸键会匹配不上日网格)
        var byDevice: [String: [Date: Int]] = [:]
        for r in rows {
            let canonicalID = resolver.canonicalID(for: r.deviceKey)
            byDevice[canonicalID, default: [:]][cal.startOfDay(for: r.day), default: 0] += r.total
        }
        var out: [String: [DailyCount]] = [:]
        for (device, dayMap) in byDevice {
            let series = labels.map { d -> DailyCount in
                return DailyCount(day: d, count: dayMap[d] ?? 0)
            }
            out[device] = series
        }
        return out
    }

    // MARK: - T1.3 — yearly heatmap

    /// 最近 365 天的 daily 序列（含 endingAt 所在日）。
    static func yearHeatmap(context: ModelContext, endingAt: Date = .now) -> [DailyCount] {
        dailyHistory(context: context, days: 365, endingAt: endingAt, calendarGrid: true)
    }

    // MARK: - T1.5 — peak day + active streak

    /// 在给定 history 中找最大的一天；并列时取最近的。
    static func peakDay(history: [DailyCount]) -> DailyCount? {
        guard !history.isEmpty else { return nil }
        var best: DailyCount?
        for entry in history {
            guard entry.count > 0 else { continue }
            if let b = best {
                if entry.count > b.count || (entry.count == b.count && entry.day > b.day) {
                    best = entry
                }
            } else {
                best = entry
            }
        }
        return best
    }

    /// 当前连续活跃天数始终截至今天，与浏览日期和历史日缓存无关。
    static func currentActiveStreak(context: ModelContext, now: Date = .now) -> Int {
        if let day = TimeQueryContext.currentDay(context),
           let result = try? StatisticalDayQueries.activity(context: context, currentDayID: day.dayID) { return result.confirmedStreak }
        return activeStreak(history: yearHeatmap(context: context, endingAt: now), endingAt: now)
    }

    /// 从 history 末尾向前数 — 连续多少天 `count >= threshold`。`endingAt` 决定从哪一天开始倒数。
    /// 若末尾那天不满足阈值，streak = 0。
    static func activeStreak(history: [DailyCount], threshold: Int = 100, endingAt: Date = .now) -> Int {
        let cal = Calendar.current
        let target = cal.startOfDay(for: endingAt)
        // 找到对应那一天的 index
        guard let endIdx = history.lastIndex(where: { $0.day <= target }) else { return 0 }
        var streak = 0
        var i = endIdx
        while i >= 0 {
            if history[i].count >= threshold {
                streak += 1
                i -= 1
            } else {
                break
            }
        }
        return streak
    }

    // MARK: - T1.6 — combo trend sparkline

    /// 某个 modifiers+baseKey 组合最近 N 天的每日命中次数。
    static func combosTrend(
        context: ModelContext,
        modifiers: String,
        baseKey: String,
        labels: [Date],
        calendar cal: Calendar
    ) -> [DailyCount] {
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<ModifierComboRecord> {
            $0.modifiers == modifiers
                && $0.baseKey == baseKey
                && $0.day >= start
                && $0.day < endExclusive
        }
        let descriptor = FetchDescriptor<ModifierComboRecord>(predicate: predicate)
        let records = (try? context.fetch(descriptor)) ?? []
        var byDay: [Date: Int] = [:]
        for r in records {
            let d = cal.startOfDay(for: r.day)
            byDay[d, default: 0] += r.count
        }
        return labels.map { d -> DailyCount in
            return DailyCount(day: d, count: byDay[d] ?? 0)
        }
    }

    // MARK: - 7-day baselines（前 7 日基线,给「与七日平均对比」徽标用）

    /// 非空均值:过滤掉为 0 的日子后求平均(对应「过滤掉空的数据」);全 0 返回 0。
    static func avgNonEmpty(_ values: [Int]) -> Double {
        let nonEmpty = values.filter { $0 > 0 }
        guard !nonEmpty.isEmpty else { return 0 }
        return Double(nonEmpty.reduce(0, +)) / Double(nonEmpty.count)
    }

    /// 最近 `days` 天每天的「滚动 60s 峰值 KPM」。读 `DailySummary.peakKPM`(写路径已按天算好),
    /// 不再每天拉桶重算。`endingAt` 当天含在内,最旧在前;无 summary 的日补 0。
    static func peakKPMHistory(context: ModelContext, days: Int, endingAt: Date) -> [DailyCount] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<DailySummary> { $0.day >= start && $0.day < endExclusive }
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: predicate))) ?? []
        var byDay: [Date: Int] = [:]
        // startOfDay 重归一(防换时区后精确键匹配不上);peak 非线性,同日多行取 max 而非求和。
        for r in rows { byDay[cal.startOfDay(for: r.day)] = max(byDay[cal.startOfDay(for: r.day)] ?? 0, r.peakKPM) }
        return labels.map { day -> DailyCount in
            return DailyCount(day: day, count: byDay[day] ?? 0)
        }
    }

    // MARK: - Balance(打字 vs 点按模式,度量口径见 ModeDay)

    /// 纯分类核心:键盘活跃槽 ∖ 鼠标 = typing、鼠标 ∖ 键盘 = pointing、交集 = mixed(每槽 5s);
    /// 相邻(首尾相接)同类槽合并成时间线段。输入是两侧「活跃 5s 槽起点」集合,与存储层解耦、可单测。
    static func classifyModeSlots(keyboard: Set<Date>, mouse: Set<Date>) -> ModeDay {
        let all = keyboard.union(mouse).sorted()
        guard !all.isEmpty else { return .empty }
        let slot = EventAggregator.bucketSeconds
        var out = ModeDay()
        var segments: [ModeSegment] = []
        for t in all {
            let kind: ModeKind = keyboard.contains(t)
                ? (mouse.contains(t) ? .mixed : .typing)
                : .pointing
            switch kind {
            case .typing:   out.typingSeconds += Int(slot)
            case .pointing: out.pointingSeconds += Int(slot)
            case .mixed:    out.mixedSeconds += Int(slot)
            }
            let end = t.addingTimeInterval(slot)
            if let i = segments.indices.last, segments[i].kind == kind,
               abs(segments[i].end.timeIntervalSince(t)) < 0.001 {
                segments[i] = ModeSegment(start: segments[i].start, end: end, kind: kind)
            } else {
                segments.append(ModeSegment(start: t, end: end, kind: kind))
            }
        }
        out.segments = segments
        return out
    }

    /// 某一天的「打字 vs 点按」逐槽分类。**只吃真 5s 行**:键盘侧过滤 activeSlots == 1;超过
    /// 保留窗口的老日子已上卷成小时桶(鼠标桶无 activeSlots 标记、无法过滤),直接返回 .empty
    /// ——与单日速度曲线同款诚实降级,老日子的占比走 `DailyModeSummary`(上卷时已冻结)。
    /// `kbBuckets` 可传入已取好的当天键盘桶(buildDaySnapshot 复用,省一次重复 fetch)。
    static func modeDay(context: ModelContext, day: Date, kbBuckets: [KeystrokeBucket]? = nil) -> ModeDay {
        let cal = TimeQueryContext.calendar(context)
        let start = TimeQueryContext.label(day, context: context)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return .empty }
        if !TimeQueryContext.hasLedger(context) {
            let cutoff = cal.date(byAdding: .day, value: -DataStore.bucketRetentionDays, to: cal.startOfDay(for: .now)) ?? .distantPast
            guard start >= cutoff else { return .empty }
        }
        let kb = kbBuckets ?? todayBuckets(context: context, day: start)
        var kbSlots: Set<Date> = []
        for b in kb where (b.resolutionSeconds == nil ? b.activeSlots == 1 : b.resolutionSeconds! <= 5) && b.total > 0 { kbSlots.insert(b.timestamp) }
        let mouse = TimeQueryContext.rows(MouseBucket.self, context: context, from: start, to: end)
        var mouseSlots: Set<Date> = []
        for m in mouse where m.leftClicks + m.rightClicks + m.middleClicks + m.scrollLines > 0 {
            mouseSlots.insert(m.timestamp)
        }
        if TimeQueryContext.hasLedger(context) {
            func interval(_ start: Date, _ end: Date?) -> DateInterval {
                DateInterval(start: start, end: max(start, min(end ?? start.addingTimeInterval(5), start.addingTimeInterval(5))))
            }
            return TimeModeClassifier.classify(
                keyboard: kb.filter { $0.total > 0 && ($0.resolutionSeconds ?? 3600) <= 5 }.map { interval($0.timestamp, $0.bucketEnd) },
                mouse: mouse.filter { $0.leftClicks + $0.rightClicks + $0.middleClicks + $0.scrollLines > 0 && ($0.resolutionSeconds ?? 3600) <= 5 }.map { interval($0.timestamp, $0.bucketEnd) })
        }
        return classifyModeSlots(keyboard: kbSlots, mouse: mouseSlots)
    }

    /// 最近 `days` 天的每日三类秒数(读 `DailyModeSummary`;缺日补 0,最旧在前)。「今天」不在
    /// 表里(只上卷已结束的日子),由调用方用 `modeDay` 现算值替换末项。
    static func modeTrend(context: ModelContext, days: Int, endingAt: Date) -> [ModeTrendDay] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let startDay = labels.min(), let last = labels.max(),
              let endExclusive = cal.date(byAdding: .day, value: 1, to: last) else { return [] }
        let pred = #Predicate<DailyModeSummary> { $0.day >= startDay && $0.day < endExclusive }
        let rows = (try? context.fetch(FetchDescriptor<DailyModeSummary>(predicate: pred))) ?? []
        // startOfDay 重归一 + 累加(换时区后精确键匹配不上日网格,防御同 dailyHistory)。
        var byDay: [Date: (t: Int, p: Int, m: Int)] = [:]
        for r in rows {
            let d = cal.startOfDay(for: r.day)
            var e = byDay[d] ?? (0, 0, 0)
            e.t += r.typingSeconds; e.p += r.pointingSeconds; e.m += r.mixedSeconds
            byDay[d] = e
        }
        return labels.map { d in
            let e = byDay[d] ?? (0, 0, 0)
            return ModeTrendDay(day: d, typingSeconds: e.t, pointingSeconds: e.p, mixedSeconds: e.m)
        }
    }

    /// per-app 输入指纹:窗口内 `AppDailySummary` 按 bundle 聚合,按(击键+左键)取 top-N。
    static func modeApps(context: ModelContext, from: Date, to: Date, limit: Int = 8) -> [ModeAppRow] {
        let pred = #Predicate<AppDailySummary> { $0.day >= from && $0.day < to }
        let rows = (try? context.fetch(FetchDescriptor<AppDailySummary>(predicate: pred))) ?? []
        var byBundle: [String: (name: String, ks: Int, lc: Int)] = [:]
        for r in rows where r.keystrokes > 0 || r.leftClicks > 0 {
            var e = byBundle[r.bundleID] ?? (r.displayName, 0, 0)
            if !r.displayName.isEmpty { e.name = r.displayName }
            e.ks += r.keystrokes; e.lc += r.leftClicks
            byBundle[r.bundleID] = e
        }
        return byBundle.sorted { ($0.value.ks + $0.value.lc, $1.key) > ($1.value.ks + $1.value.lc, $0.key) }
            .prefix(limit)
            .map { ModeAppRow(id: $0.key, displayName: $0.value.name,
                              keystrokes: $0.value.ks, leftClicks: $0.value.lc) }
    }

    /// 前 N 天每天的删除率,按 `mode` 算(`(backspaces[+forwardDeletes]) / total`),只取 total>0 的日子。
    /// 给 Delete Rate 卡的七日对比基线。
    static func deleteRates(context: ModelContext, days: Int, endingAt: Date, mode: DeleteRateMode) -> [Double] {
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let end = TimeQueryContext.calendar(context).date(byAdding: .day, value: 1, to: last)!
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: #Predicate { $0.day >= start && $0.day < end }))) ?? []
        let grouped = Dictionary(grouping: rows, by: \.day)
        return labels.compactMap { label in
            let members = grouped[label] ?? []
            let total = members.reduce(0) { $0 + $1.total }
            guard total > 0 else { return nil }
            let deletes = members.reduce(0) { $0 + $1.backspaces + (mode == .allDeletes ? $1.forwardDeletes : 0) }
            return Double(deletes) / Double(total)
        }
    }

}
