// 鼠标统计查询(从 StatsQueries.swift 机械拆出,行为零变化)
import Foundation
import SQLite3
import SwiftData

extension StatsQueries {
    // MARK: - Mouse

    struct MouseTotals: Equatable {
        var leftClicks: Int = 0
        var rightClicks: Int = 0
        var middleClicks: Int = 0
        var scrolls: Int = 0
        var totalClicks: Int { leftClicks + rightClicks + middleClicks }
    }

    /// 单日鼠标统计。
    static func mouseTotals(context: ModelContext, day: Date) -> MouseTotals {
        let start = TimeQueryContext.label(day, context: context)
        let end = TimeQueryContext.calendar(context).date(byAdding: .day, value: 1, to: start) ?? start
        if TimeQueryContext.hasLedger(context) { return mouseTotalsRange(context: context, from: start, to: end) }
        let rows = TimeQueryContext.rows(MouseBucket.self, context: context, from: start, to: end)
        var totals = MouseTotals()
        for r in rows {
            totals.leftClicks += r.leftClicks
            totals.rightClicks += r.rightClicks
            totals.middleClicks += r.middleClicks
            totals.scrolls += r.scrollLines
        }
        return totals
    }

    /// 窗口内鼠标统计,读 `MouseDailySummary`(Week/Month/All 不宽扫 5s 桶)。[from,to) 按天对齐。
    static func mouseTotalsRange(context: ModelContext, from: Date, to: Date) -> MouseTotals {
        let predicate = #Predicate<MouseDailySummary> { $0.day >= from && $0.day < to }
        let rows = (try? context.fetch(FetchDescriptor<MouseDailySummary>(predicate: predicate))) ?? []
        var totals = MouseTotals()
        for r in rows {
            totals.leftClicks += r.leftClicks
            totals.rightClicks += r.rightClicks
            totals.middleClicks += r.middleClicks
            totals.scrolls += r.scrollLines
        }
        return totals
    }

    /// 窗口内鼠标点击热力图:`MouseClickCell` 在 [from,to) 内按 (屏, 格子) 合并。滤掉 displayKey=="" 老数据。
    /// 快路径 = 裸 SQLite GROUP BY:这是全库最宽的扫描(.all = 全表,45 天实测 ~6 万行),SwiftData
    /// 逐对象物化要 ~1-1.5s;聚合下沉进 SQL 后只回传 ≤(屏数 × 64×40) 行。失败回退 SwiftData,口径一致。
    static func mouseClickHeatmapRange(context: ModelContext, from: Date, to: Date) -> [ClickCell] {
        if let fast = rawClickHeatmapRange(context: context, from: from, to: to) { return fast }
        // 慢路径回退(in-memory 测试容器 / 只读连接打不开):逐行物化 + 字典合并。
        let predicate = #Predicate<MouseClickCell> { $0.day >= from && $0.day < to && $0.displayKey != "" }
        let rows = (try? context.fetch(FetchDescriptor<MouseClickCell>(predicate: predicate))) ?? []
        var byCell: [String: (display: String, x: Int, y: Int, count: Int)] = [:]
        for r in rows {
            let key = "\(r.displayKey)|\(r.gridY)|\(r.gridX)"
            let prev = byCell[key]?.count ?? 0
            byCell[key] = (r.displayKey, r.gridX, r.gridY, prev + r.count)
        }
        return byCell.values.map {
            ClickCell(displayKey: $0.display, gridX: $0.x, gridY: $0.y, count: $0.count)
        }
    }

    /// 裸 SQLite 只读聚合(先例:`DataStore.vacuumStore` 同样直连 store 文件)。**只读连接**
    /// (`SQLITE_OPEN_READONLY`),WAL 模式下与 SwiftData 主连接并发读安全;只 SELECT、无任何写口。
    /// `ZDAY` 是 Core Data 的 REAL 时间戳(2001 纪元秒),直接用 timeIntervalSinceReferenceDate 绑定。
    /// 任何一步失败返回 nil → 调用方回退 SwiftData 慢路径,绝不静默丢数据。
    private static func rawClickHeatmapRange(context: ModelContext, from: Date, to: Date) -> [ClickCell]? {
        withReadOnlyStore(context: context) { db in
            clickHeatmap(db: db, from: from, to: to)
        }
    }

    private static func clickHeatmap(db: OpaquePointer, from: Date, to: Date) -> [ClickCell]? {
        let sql = """
        SELECT ZDISPLAYKEY, ZGRIDX, ZGRIDY, SUM(ZCOUNT) FROM ZMOUSECLICKCELL
        WHERE ZDAY >= ?1 AND ZDAY < ?2 AND ZDISPLAYKEY != ''
        GROUP BY ZDISPLAYKEY, ZGRIDX, ZGRIDY
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, from.timeIntervalSinceReferenceDate)
        sqlite3_bind_double(stmt, 2, to.timeIntervalSinceReferenceDate)
        var out: [ClickCell] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                guard let cKey = sqlite3_column_text(stmt, 0) else { continue }
                out.append(ClickCell(displayKey: String(cString: cKey),
                                     gridX: Int(sqlite3_column_int(stmt, 1)),
                                     gridY: Int(sqlite3_column_int(stmt, 2)),
                                     count: Int(sqlite3_column_int64(stmt, 3))))
            case SQLITE_DONE:
                return out
            default:
                return nil   // 读取出错 → 回退慢路径
            }
        }
    }

    /// 「鼠标按天总点击数」最近 N 天的序列，用于 mouse view 的 7/30 天图。
    static func mouseDailyHistory(
        context: ModelContext,
        days: Int = 30,
        endingAt: Date = .now
    ) -> [DailyCount] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<MouseDailySummary> {
            $0.day >= start && $0.day < endExclusive
        }
        let descriptor = FetchDescriptor<MouseDailySummary>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        var byDay: [Date: Int] = [:]
        for r in rows {   // startOfDay 重归一 + 累加:防换时区后精确键匹配不上(同 dailyHistory)
            byDay[cal.startOfDay(for: r.day), default: 0] += r.leftClicks + r.rightClicks + r.middleClicks
        }
        return labels.map { d -> DailyCount in
            return DailyCount(day: d, count: byDay[d] ?? 0)
        }
    }

    /// 滚轮版的 daily history。
    static func mouseScrollHistory(
        context: ModelContext,
        days: Int = 30,
        endingAt: Date = .now
    ) -> [DailyCount] {
        let cal = TimeQueryContext.calendar(context)
        let labels = TimeQueryContext.historyLabels(context, days: days, endingAt: endingAt)
        guard let start = labels.min(), let last = labels.max() else { return [] }
        let endExclusive = cal.date(byAdding: .day, value: 1, to: last) ?? last
        let predicate = #Predicate<MouseDailySummary> {
            $0.day >= start && $0.day < endExclusive
        }
        let descriptor = FetchDescriptor<MouseDailySummary>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        var byDay: [Date: Int] = [:]
        for r in rows {   // startOfDay 重归一 + 累加:防换时区后精确键匹配不上(同 dailyHistory)
            byDay[cal.startOfDay(for: r.day), default: 0] += r.scrollLines
        }
        return labels.map { d -> DailyCount in
            return DailyCount(day: d, count: byDay[d] ?? 0)
        }
    }

    /// Lifetime total scroll lines (sum of all MouseDailySummary.scrollLines).
    static func lifetimeScrollLines(context: ModelContext) -> Int {
        let rows = (try? context.fetch(FetchDescriptor<MouseDailySummary>())) ?? []
        return rows.reduce(0) { $0 + $1.scrollLines }
    }

    /// Lifetime 总点击数（左+中+右），读 `MouseDailySummary`。镜像 lifetimeScrollLines。
    static func lifetimeClicks(context: ModelContext) -> Int {
        let rows = (try? context.fetch(FetchDescriptor<MouseDailySummary>())) ?? []
        return rows.reduce(0) { $0 + $1.leftClicks + $1.rightClicks + $1.middleClicks }
    }

    /// 单日鼠标点击热力图：把当天所有 `MouseClickCell`（含各 button）按 (屏, 格子) 合并。
    /// 滤掉 `displayKey == ""` 的老数据（迁移前的 union 网格行，坐标语义已不兼容）。
    static func mouseClickHeatmap(context: ModelContext, day: Date) -> [ClickCell] {
        let start = TimeQueryContext.label(day, context: context)
        let predicate = #Predicate<MouseClickCell> { $0.day == start && $0.displayKey != "" }
        let descriptor = FetchDescriptor<MouseClickCell>(predicate: predicate)
        let rows = (try? context.fetch(descriptor)) ?? []
        var byCell: [String: (display: String, x: Int, y: Int, count: Int)] = [:]
        for r in rows {
            let key = "\(r.displayKey)|\(r.gridY)|\(r.gridX)"
            let prev = byCell[key]?.count ?? 0
            byCell[key] = (r.displayKey, r.gridX, r.gridY, prev + r.count)
        }
        return byCell.values.map {
            ClickCell(displayKey: $0.display, gridX: $0.x, gridY: $0.y, count: $0.count)
        }
    }
}
