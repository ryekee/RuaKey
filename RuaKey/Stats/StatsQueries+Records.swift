// Records / 活跃时长 / per-key / boot 查询(从 StatsQueries.swift 机械拆出,行为零变化)
import Foundation
import SQLite3
import SwiftData

extension StatsQueries {
    // MARK: - Boot events

    /// 区间内所有 boot 事件（按时间升序）。
    static func bootEvents(context: ModelContext, from: Date, to: Date) -> [BootEvent] {
        if TimeQueryContext.hasLedger(context) {
            return ((try? context.fetch(FetchDescriptor<BootEvent>(sortBy: [SortDescriptor(\.startedAt)]))) ?? [])
                .filter { let label = TimeQueryContext.instantLabel($0.startedAt, context: context); return label >= from && label < to }
        }
        let predicate = #Predicate<BootEvent> {
            $0.startedAt >= from && $0.startedAt < to
        }
        let descriptor = FetchDescriptor<BootEvent>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.startedAt, order: .forward)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Activity time

    struct ActivityTotals: Equatable, Sendable {
        var activeSeconds: Int = 0
        var idleSeconds: Int = 0
        var activeTime: TimeInterval { TimeInterval(activeSeconds) }
        var idleTime: TimeInterval { TimeInterval(idleSeconds) }
    }

    /// 单日活跃秒 / 空闲秒。
    static func activityTotals(context: ModelContext, day: Date) -> ActivityTotals {
        let start = TimeQueryContext.label(day, context: context)
        let predicate = #Predicate<ActivityBucket> { $0.day == start }
        let descriptor = FetchDescriptor<ActivityBucket>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        return ActivityTotals(
            activeSeconds: rows.reduce(0) { $0 + $1.activeSeconds },
            idleSeconds: rows.reduce(0) { $0 + $1.idleSeconds }
        )
    }

    /// 任意区间内活跃秒 / 空闲秒之和。`to` 为 exclusive 上界（按 day 比较）。
    static func activityTotalsRange(context: ModelContext, from: Date, to: Date) -> ActivityTotals {
        let predicate = #Predicate<ActivityBucket> { $0.day >= from && $0.day < to }
        let descriptor = FetchDescriptor<ActivityBucket>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        var totals = ActivityTotals()
        for r in rows {
            totals.activeSeconds += r.activeSeconds
            totals.idleSeconds += r.idleSeconds
        }
        return totals
    }

    // MARK: - Key heatmap (per-key, daily)

    /// 取指定 day 的所有 KeyPressCount，聚合到 (usagePage, usage)。
    /// 跨所有设备汇总——视图层可以再做 per-device 拆分（v1 暂不做）。
    static func keyHeatmap(context: ModelContext, day: Date) -> [KeyCount] {
        let start = TimeQueryContext.label(day, context: context)
        let predicate = #Predicate<KeyPressCount> { $0.day == start }
        let descriptor = FetchDescriptor<KeyPressCount>(predicate: predicate)
        let records = (try? context.fetch(descriptor)) ?? []
        var agg: [UInt64: Int] = [:]
        var raw: [UInt64: (UInt32, UInt32)] = [:]
        for r in records {
            let page = UInt32(truncatingIfNeeded: r.usagePage)
            let usage = UInt32(truncatingIfNeeded: r.usage)
            let key = (UInt64(page) << 32) | UInt64(usage)
            agg[key, default: 0] += r.count
            raw[key] = (page, usage)
        }
        return agg.map { (key, total) -> KeyCount in
            let (page, usage) = raw[key] ?? (0, 0)
            return KeyCount(usagePage: page, usage: usage, count: total)
        }.sorted { $0.count > $1.count }
    }

    // MARK: - Dashboard Records(全历史成就)

    /// 历史最高 Peak KPM + 其日期(读 `DailySummary.peakKPM`,已是 live 口径)。无数据返回 nil。
    static func peakKPMRecord(context: ModelContext) -> PeakKPMRecord? {
        var d = FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.peakKPM > 0 },
            sortBy: [SortDescriptor(\.peakKPM, order: .reverse)]
        )
        d.fetchLimit = 1
        guard let r = (try? context.fetch(d))?.first else { return nil }
        return PeakKPMRecord(kpm: r.peakKPM, day: r.day)
    }

    /// 历史最低删除率 + 其日期。只看 `total ≥ minTotal` 的天(否则低活跃天的 0% 刷榜)。
    /// 按 `mode` 算;并列取最早。无合格天返回 nil。
    static func bestDeleteRateRecord(context: ModelContext, mode: DeleteRateMode,
                                     minTotal: Int = 500) -> DeleteRateRecord? {
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>())) ?? []
        var best: DeleteRateRecord?
        for (day, members) in Dictionary(grouping: rows, by: \.day) {
            let total = members.reduce(0) { $0 + $1.total }
            guard total >= minTotal else { continue }
            let deletes = members.reduce(0) { $0 + $1.backspaces + (mode == .allDeletes ? $1.forwardDeletes : 0) }
            let rate = Double(deletes) / Double(total)
            if best == nil || rate < best!.rate || (rate == best!.rate && day < best!.day) {
                best = DeleteRateRecord(rate: rate, day: day)
            }
        }
        return best
    }

    /// 原始物理设备的历史累计击键量，key 永远是持久化的 raw `deviceKey`。
    /// Identity canonicalization 由调用方按其当前 snapshot 决定，不能在这层覆盖原始归属。
    static func rawDeviceLifetimeTotals(context: ModelContext) -> [String: Int] {
        var byDevice: [String: Int] = [:]
        for r in (try? context.fetch(FetchDescriptor<DeviceDailySummary>())) ?? [] {
            byDevice[r.deviceKey, default: 0] += r.total
        }
        return byDevice
    }

    static func topKeyboard(
        context: ModelContext, keyboards: [KeyboardRecord],
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> TopKeyboardRecord? {
        let resolver = keyboardIdentityResolver(
            identitySnapshot: identitySnapshot, keyboards: keyboards
        )
        var byDevice: [String: Int] = [:]
        for (deviceKey, total) in rawDeviceLifetimeTotals(context: context) {
            byDevice[resolver.canonicalID(for: deviceKey), default: 0] += total
        }
        guard let (key, total) = byDevice.max(by: { $0.value < $1.value }), total > 0 else { return nil }
        return TopKeyboardRecord(
            name: resolver.displayName(for: key), total: total,
            transport: resolver.transport(forCanonicalID: key)
        )
    }

    // MARK: - Records 页扩展成就（全历史，冷路径：小汇总表全扫，进页时算一次）

    /// 活跃天数：DailySummary 里 total ≥ threshold 的天数。
    static func totalActiveDays(context: ModelContext, threshold: Int = 100) -> Int {
        if let day = TimeQueryContext.currentDay(context),
           let result = try? StatisticalDayQueries.activity(context: context, currentDayID: day.dayID, threshold: threshold) { return result.totalActiveDays }
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>())) ?? []
        return rows.reduce(0) { $0 + ($1.total >= threshold ? 1 : 0) }
    }

    /// 单日点击峰值（left+right+middle 最大的一天）+ 日期。
    static func peakClickDay(context: ModelContext) -> DailyCount? {
        let rows = (try? context.fetch(FetchDescriptor<MouseDailySummary>())) ?? []
        return Dictionary(grouping: rows, by: \.day).map { day, members in
            DailyCount(day: day, count: members.reduce(0) { $0 + $1.leftClicks + $1.rightClicks + $1.middleClicks })
        }.filter { $0.count > 0 }.max { $0.count < $1.count }
    }

    /// 单日滚动行数峰值 + 日期。
    static func peakScrollDay(context: ModelContext) -> DailyCount? {
        let rows = (try? context.fetch(FetchDescriptor<MouseDailySummary>())) ?? []
        return Dictionary(grouping: rows, by: \.day).map { day, members in
            DailyCount(day: day, count: members.reduce(0) { $0 + $1.scrollLines })
        }.filter { $0.count > 0 }.max { $0.count < $1.count }
    }

    /// 一次扫 ActivityBucket：单日 active/idle 峰值（秒）+ 日期 + 全历史累计。
    static func activitySummary(context: ModelContext) -> ActivitySummary {
        let rows = (try? context.fetch(FetchDescriptor<ActivityBucket>())) ?? []
        let cal = TimeQueryContext.calendar(context)
        var byDay: [Date: (a: Int, i: Int)] = [:]
        var la = 0, li = 0
        for r in rows {
            let d = cal.startOfDay(for: r.day)
            var e = byDay[d] ?? (0, 0)
            e.a += r.activeSeconds; e.i += r.idleSeconds
            byDay[d] = e
            la += r.activeSeconds; li += r.idleSeconds
        }
        var out = ActivitySummary(lifetimeActive: la, lifetimeIdle: li)
        out.peakActive = byDay.map { DailyCount(day: $0.key, count: $0.value.a) }.filter { $0.count > 0 }.max { $0.count < $1.count }
        out.peakIdle  = byDay.map { DailyCount(day: $0.key, count: $0.value.i) }.filter { $0.count > 0 }.max { $0.count < $1.count }
        return out
    }

    /// 全历史 top-N 键盘（DeviceDailySummary 按 deviceKey 求和，降序）。rank-1 上卡、2..N 供 hover。
    static func topKeyboards(
        context: ModelContext, keyboards: [KeyboardRecord], limit: Int,
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> [TopKeyboardRecord] {
        let resolver = keyboardIdentityResolver(
            identitySnapshot: identitySnapshot, keyboards: keyboards
        )
        var byDevice: [String: Int] = [:]
        for (deviceKey, total) in rawDeviceLifetimeTotals(context: context) {
            byDevice[resolver.canonicalID(for: deviceKey), default: 0] += total
        }
        return byDevice.sorted { $0.value > $1.value }.prefix(limit).compactMap { key, total -> TopKeyboardRecord? in
            guard total > 0 else { return nil }
            return TopKeyboardRecord(
                name: resolver.displayName(for: key), total: total,
                transport: resolver.transport(forCanonicalID: key)
            )
        }
    }

    /// 全历史 top-N App（AppDailySummary 按 bundleID 求和，降序）。
    static func topApps(context: ModelContext, limit: Int = 10) -> [TopAppRecord] {
        var byApp: [String: (name: String, keys: Int)] = [:]
        for r in ((try? context.fetch(FetchDescriptor<AppDailySummary>())) ?? []) where r.bundleID != "com.apple.loginwindow" {
            var e = byApp[r.bundleID] ?? (r.displayName, 0)
            e.keys += r.keystrokes
            if !r.displayName.isEmpty { e.name = r.displayName }
            byApp[r.bundleID] = e
        }
        return byApp.sorted { $0.value.keys > $1.value.keys }.prefix(limit).compactMap { key, v in
            v.keys > 0 ? TopAppRecord(bundleID: key, displayName: v.name, keystrokes: v.keys) : nil
        }
    }

    /// 周 / 月 / 年 top-N（DailySummary.total 按周一起始 / 月首 / 年首归并，各降序取前 limit）。
    static func periodRecords(context: ModelContext, limit: Int = 10) -> PeriodRecords {
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>())) ?? []
        var cal = TimeQueryContext.calendar(context)
        cal.firstWeekday = 2   // 周一
        func top(_ startOf: (Date) -> Date?) -> [DailyCount] {
            var m: [Date: Int] = [:]
            for r in rows where r.total > 0 { if let k = startOf(r.day) { m[k, default: 0] += r.total } }
            return m.map { DailyCount(day: $0.key, count: $0.value) }.sorted { $0.count > $1.count }.prefix(limit).map { $0 }
        }
        return PeriodRecords(
            weeks:  top { cal.dateInterval(of: .weekOfYear, for: $0)?.start },
            months: top { cal.dateInterval(of: .month, for: $0)?.start },
            years:  top { cal.dateInterval(of: .year, for: $0)?.start })
    }

    /// TOP SCREEN：MouseClickCell 按 displayKey 累计点击，降序。name 留给 AppState 补。
    static func screenClickTotals(context: ModelContext, limit: Int = 10) -> [(key: String, clicks: Int)] {
        if let totals = withReadOnlyStore(context: context, { db -> [String: Int]? in
            let sql = """
            SELECT ZDISPLAYKEY, SUM(ZCOUNT) FROM ZMOUSECLICKCELL
            WHERE ZDISPLAYKEY != '' GROUP BY ZDISPLAYKEY
            """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
            var result: [String: Int] = [:]
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    guard let key = sqlite3_column_text(statement, 0) else { return nil }
                    result[String(cString: key), default: 0] += Int(sqlite3_column_int64(statement, 1))
                case SQLITE_DONE: return result
                default: return nil
                }
            }
        }) {
            return rankedScreens(totals, limit: limit)
        }
        return modelScreenClickTotals(context: context, limit: limit)
    }

    static func modelScreenClickTotals(context: ModelContext, limit: Int) -> [(key: String, clicks: Int)] {
        var m: [String: Int] = [:]
        for c in ((try? context.fetch(FetchDescriptor<MouseClickCell>())) ?? []) where !c.displayKey.isEmpty {
            m[c.displayKey, default: 0] += c.count
        }
        return rankedScreens(m, limit: limit)
    }

    private static func rankedScreens(_ totals: [String: Int], limit: Int) -> [(key: String, clicks: Int)] {
        totals.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.prefix(limit).map { (key: $0.key, clicks: $0.value) }
    }

    /// 某一天用了哪些键盘 / app（TOP BY DAY hover）。都走日级汇总表（留全史）。
    static func dayContext(
        context: ModelContext,
        day: Date,
        keyboards: [KeyboardRecord],
        limit: Int = 6,
        identitySnapshot: KeyboardIdentitySnapshot
    ) -> DayContext {
        let cal = TimeQueryContext.calendar(context)
        let start = TimeQueryContext.label(day, context: context)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
        let kbs = deviceBreakdownRange(
            context: context, from: start, to: end, keyboards: keyboards,
            identitySnapshot: identitySnapshot
        )
            .filter { $0.keystrokes > 0 }.sorted { $0.keystrokes > $1.keystrokes }.prefix(limit)
            .map { DayContext.KbUse(name: $0.displayName, transport: $0.transport, keys: $0.keystrokes) }
        let appPred = #Predicate<AppDailySummary> { $0.day >= start && $0.day < end }
        var byApp: [String: (name: String, keys: Int)] = [:]
        for r in ((try? context.fetch(FetchDescriptor<AppDailySummary>(predicate: appPred))) ?? []) where r.bundleID != "com.apple.loginwindow" {
            var e = byApp[r.bundleID] ?? (r.displayName, 0)
            e.keys += r.keystrokes
            if !r.displayName.isEmpty { e.name = r.displayName }
            byApp[r.bundleID] = e
        }
        let apps = byApp.values.filter { $0.keys > 0 }.sorted { $0.keys > $1.keys }.prefix(limit)
            .map { DayContext.AppUse(name: $0.name, keys: $0.keys) }
        return DayContext(keyboards: Array(kbs), apps: Array(apps))
    }

    struct KeyDayStat: Equatable {
        let day: Date
        let total: Int       // 该日 per-key 总按数(全页)
        let distinct: Int    // 该日按过的不同键数(全页,count>0)
        let topCount: Int    // 该日最常按键的按数(仅 Keyboard page 0x07,对齐 Top keys)
    }

    /// Heatmap Overview 三块读数(Total presses / Distinct keys / Most pressed)的按天序列。
    static func keyDailyStats(context: ModelContext, days: Int, endingAt: Date) -> [KeyDayStat] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<KeyPressCount> { $0.day >= start && $0.day < endExclusive }
        let records = (try? context.fetch(FetchDescriptor<KeyPressCount>(predicate: predicate))) ?? []
        var byDay: [Date: (total: Int, distinct: Set<Int64>, top: [Int64: Int])] = [:]
        for r in records {
            let d = cal.startOfDay(for: r.day)
            var e = byDay[d] ?? (0, Set<Int64>(), [Int64: Int]())
            e.total += r.count
            let key = (Int64(r.usagePage) << 32) | Int64(r.usage)
            if r.count > 0 { e.distinct.insert(key) }
            if r.usagePage == 0x07 { e.top[key, default: 0] += r.count }
            byDay[d] = e
        }
        return labels.map { d -> KeyDayStat in
            let e = byDay[d] ?? (0, Set<Int64>(), [Int64: Int]())
            return KeyDayStat(day: d, total: e.total, distinct: e.distinct.count, topCount: e.top.values.max() ?? 0)
        }
    }

    struct MouseDayStat: Equatable {
        let day: Date
        let left: Int; let right: Int; let middle: Int; let scroll: Int
    }

    /// Mouse 四块读数(Left/Right/Middle clicks · Scroll lines)的按天序列。
    static func mouseDailyBreakdown(context: ModelContext, days: Int, endingAt: Date) -> [MouseDayStat] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<MouseDailySummary> { $0.day >= start && $0.day < endExclusive }
        let rows = (try? context.fetch(FetchDescriptor<MouseDailySummary>(predicate: predicate))) ?? []
        var byDay: [Date: (l: Int, r: Int, m: Int, s: Int)] = [:]
        for row in rows {
            // startOfDay 重归一 + 累加:换时区后存的 day 可能不再对齐当前日历的日起点,
            // 裸键匹配不上日网格会显示 0(与 dailyHistory / mouseDailyHistory 同款防御)。
            let d = cal.startOfDay(for: row.day)
            var e = byDay[d] ?? (0, 0, 0, 0)
            e.l += row.leftClicks; e.r += row.rightClicks; e.m += row.middleClicks; e.s += row.scrollLines
            byDay[d] = e
        }
        return labels.map { d -> MouseDayStat in
            let e = byDay[d] ?? (0, 0, 0, 0)
            return MouseDayStat(day: d, left: e.l, right: e.r, middle: e.m, scroll: e.s)
        }
    }

    struct ActivityDayStat: Equatable, Sendable { let day: Date; let active: Int; let idle: Int }

    /// Apps 页 Active / Idle 的按天序列(秒)。
    static func activityHistory(context: ModelContext, days: Int, endingAt: Date) -> [ActivityDayStat] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<ActivityBucket> { $0.day >= start && $0.day < endExclusive }
        let rows = (try? context.fetch(FetchDescriptor<ActivityBucket>(predicate: predicate))) ?? []
        var byDay: [Date: (a: Int, i: Int)] = [:]
        for row in rows {
            let d = cal.startOfDay(for: row.day)
            var e = byDay[d] ?? (0, 0)
            e.a += row.activeSeconds; e.i += row.idleSeconds
            byDay[d] = e
        }
        return labels.map { d -> ActivityDayStat in
            let e = byDay[d] ?? (0, 0)
            return ActivityDayStat(day: d, active: e.a, idle: e.i)
        }
    }

    /// 区间内 per-key 汇总（lifetime / 7d / 30d 用）。
    static func keyHeatmapRange(context: ModelContext, from: Date, to: Date) -> [KeyCount] {
        let predicate = #Predicate<KeyPressCount> { $0.day >= from && $0.day < to }
        let descriptor = FetchDescriptor<KeyPressCount>(predicate: predicate)
        let records = (try? context.fetch(descriptor)) ?? []
        var agg: [UInt64: Int] = [:]
        var raw: [UInt64: (UInt32, UInt32)] = [:]
        for r in records {
            let page = UInt32(truncatingIfNeeded: r.usagePage)
            let usage = UInt32(truncatingIfNeeded: r.usage)
            let key = (UInt64(page) << 32) | UInt64(usage)
            agg[key, default: 0] += r.count
            raw[key] = (page, usage)
        }
        return agg.map { (key, total) -> KeyCount in
            let (page, usage) = raw[key] ?? (0, 0)
            return KeyCount(usagePage: page, usage: usage, count: total)
        }.sorted { $0.count > $1.count }
    }
}
