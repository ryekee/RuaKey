// Rhythm 页窗口聚合:punchcard / 逐时 / 脊线 / 全史按月(从 StatsQueries.swift 机械拆出,行为零变化)
import Foundation
import SQLite3
import SwiftData

extension StatsQueries {
    /// 任意区间 [from, to) 内每个周几的总击键(读 `DailySummary`,很轻)。index 0 = Sunday。
    /// 渲染层用 `Calendar.current.firstWeekday` 做 locale shift。
    static func weekdayTotalsRange(context: ModelContext, from: Date, to: Date) -> [Int] {
        let cal = TimeQueryContext.calendar(context)
        let predicate = #Predicate<DailySummary> { $0.day >= from && $0.day < to }
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: predicate))) ?? []
        var out = Array(repeating: 0, count: 7)
        for r in rows {
            let idx = (cal.component(.weekday, from: r.day) - 1) % 7
            if idx >= 0 && idx < 7 { out[idx] += r.total }
        }
        return out
    }

    /// 任意区间 [from, to) 内按小时聚合(长度 24,0~23 时)。**扫 5s `KeystrokeBucket`** ——
    /// 区间越大越重(lifetime 扫全量桶),调用方应放后台。子日时序只在内存聚合成 24 个 bin、不落库。
    static func hourlyTotalsRange(context: ModelContext, from: Date, to: Date) -> [Int] {
        let rows = TimeQueryContext.rows(KeystrokeBucket.self, context: context, from: from, to: to)
        var out = Array(repeating: 0, count: 24)
        let calendars = TimeQueryContext.capturedCalendars(context)
        for b in rows {
            let cal = b.contextID.flatMap { calendars[$0] } ?? Calendar.current
            let h = cal.component(.hour, from: b.timestamp)
            if h >= 0 && h < 24 { out[h] += b.total }
        }
        return out
    }

    /// 7×24 grid [weekday 0=Sun..6=Sat][hour 0..23] of keystroke totals in [from, to). Scans 5s
    /// KeystrokeBucket; weekday/hour bucketed in memory (no sub-day timing stored). Heavy on large
    /// ranges — caller must run off-main.
    static func punchcard(context: ModelContext, from: Date, to: Date) -> [[Int]] {
        if from == .distantPast, to == .distantFuture,
           TimeQueryContext.hasLedger(context),
           let grid = withReadOnlyStore(context: context, lifetimePunchcard) {
            return grid
        }
        return modelPunchcard(context: context, from: from, to: to)
    }

    static func modelPunchcard(context: ModelContext, from: Date, to: Date) -> [[Int]] {
        let rows = TimeQueryContext.rows(KeystrokeBucket.self, context: context, from: from, to: to)
        var grid = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        let calendars = TimeQueryContext.capturedCalendars(context)
        let dayLabels = Dictionary(uniqueKeysWithValues: ((try? context.fetch(FetchDescriptor<StatisticalDayRecord>())) ?? []).map { ($0.dayID, $0.label) })
        for b in rows {
            let cal = b.contextID.flatMap { calendars[$0] } ?? Calendar.current
            let wd = b.dayID.flatMap { dayLabels[$0] }.map { TimeQueryContext.labelCalendar.component(.weekday, from: $0) - 1 } ?? (cal.component(.weekday, from: b.timestamp) - 1)   // 1..7 → 0..6 (0 = Sunday)
            let h = cal.component(.hour, from: b.timestamp)
            if wd >= 0 && wd < 7 && h >= 0 && h < 24 { grid[wd][h] += b.total }
        }
        return grid
    }

    /// Mirrors TimeQueryContext.rows for all history: assigned sequences plus legacy unassigned
    /// rows. SQLite projects only the columns selected by the caller through this CTE.
    static let lifetimeKeyboardBucketsSQL = """
        WITH selected AS (
            SELECT * FROM ZKEYSTROKEBUCKET WHERE ZDAYSEQUENCE IN (
                SELECT ZSEQUENCE FROM ZSTATISTICALDAYRECORD WHERE ZLABEL >= ? AND ZLABEL < ?
            )
            UNION ALL
            SELECT * FROM ZKEYSTROKEBUCKET WHERE ZDAYID IS NULL
        )
        """

    private static func lifetimePunchcard(_ db: OpaquePointer) -> [[Int]]? {
        let sql = """
        \(lifetimeKeyboardBucketsSQL)
        SELECT b.ZTIMESTAMP, b.ZTOTAL, d.ZLABEL, c.Z_PK, c.ZIDENTIFIER
        FROM selected b
        LEFT JOIN ZSTATISTICALDAYRECORD d ON d.ZDAYID = b.ZDAYID
        LEFT JOIN ZTIMECONTEXTRECORD c ON c.ZCONTEXTID = b.ZCONTEXTID
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_double(statement, 1, Date.distantPast.timeIntervalSinceReferenceDate) == SQLITE_OK,
              sqlite3_bind_double(statement, 2, Date.distantFuture.timeIntervalSinceReferenceDate) == SQLITE_OK
        else { return nil }

        let labelCalendar = TimeQueryContext.labelCalendar
        var calendars = SavedBucketCalendars()
        var weekdays: [Double: Int] = [:]
        var grid = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                let time = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 0))
                let calendar = calendars.calendar(statement: statement, keyColumn: 3, identifierColumn: 4)
                let weekday: Int
                if sqlite3_column_type(statement, 2) == SQLITE_NULL {
                    weekday = calendar.component(.weekday, from: time) - 1
                } else {
                    let label = sqlite3_column_double(statement, 2)
                    if let cached = weekdays[label] {
                        weekday = cached
                    } else {
                        weekday = labelCalendar.component(.weekday, from: Date(timeIntervalSinceReferenceDate: label)) - 1
                        weekdays[label] = weekday
                    }
                }
                let hour = calendar.component(.hour, from: time)
                grid[weekday][hour] += Int(sqlite3_column_int64(statement, 1))
            case SQLITE_DONE:
                return grid
            default:
                return nil
            }
        }
    }

    /// 一天的 24 小时击键序列(给脊线图 RKRidge:每天一条曲线叠排)。
    struct DayHours: Equatable, Sendable {
        let day: Date          // startOfDay
        let hours: [Int]       // 长度 24
    }

    /// 最近 `days` 天(含 endingAt 当日)每天的 24 小时击键序列,旧→新。扫 5s `KeystrokeBucket`,
    /// 小时分量只在内存聚合(无子日落库)。重 —— 调用方放后台。空白天填 0,保证脊线行数稳定。
    static func hourlyByDay(context: ModelContext, days: Int, endingAt: Date) -> [DayHours] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let rows = TimeQueryContext.rows(KeystrokeBucket.self, context: context, from: start, to: endExclusive)
        let calendars = TimeQueryContext.capturedCalendars(context)
        let dayLabels = Dictionary(uniqueKeysWithValues: ((try? context.fetch(FetchDescriptor<StatisticalDayRecord>())) ?? []).map { ($0.dayID, $0.label) })
        var byDay: [Date: [Int]] = [:]
        for b in rows {
            let d = b.dayID.flatMap { dayLabels[$0] } ?? cal.startOfDay(for: b.timestamp)
            let captured = b.contextID.flatMap { calendars[$0] } ?? Calendar.current
            let h = captured.component(.hour, from: b.timestamp)
            if h >= 0 && h < 24 { byDay[d, default: Array(repeating: 0, count: 24)][h] += b.total }
        }
        return labels.map { d -> DayHours in
            return DayHours(day: d, hours: byDay[d] ?? Array(repeating: 0, count: 24))
        }
    }

    /// 全历史按月聚合(从最早 summary 所在月到 `endingAt` 月,零月填 0)。HISTORY 的 lifetime 档用。
    static func monthlyHistoryAll(context: ModelContext, endingAt: Date = .now) -> [DailyCount] {
        let cal = TimeQueryContext.calendar(context)
        guard let first = lifetimeFirstDay(context: context),
              let startMonth = cal.dateInterval(of: .month, for: first)?.start,
              let endMonth = cal.dateInterval(of: .month, for: endingAt)?.start,
              let endExclusive = cal.date(byAdding: .month, value: 1, to: endMonth)
        else { return [] }
        let predicate = #Predicate<DailySummary> { $0.day >= startMonth && $0.day < endExclusive }
        let rows = (try? context.fetch(FetchDescriptor<DailySummary>(predicate: predicate))) ?? []
        var byMonth: [Date: Int] = [:]
        for r in rows {
            guard let m = cal.dateInterval(of: .month, for: r.day)?.start else { continue }
            byMonth[m, default: 0] += r.total
        }
        var out: [DailyCount] = []
        var m = startMonth
        while m < endExclusive {
            out.append(DailyCount(day: m, count: byMonth[m] ?? 0))
            guard let next = cal.date(byAdding: .month, value: 1, to: m) else { break }
            m = next
        }
        return out
    }
}
