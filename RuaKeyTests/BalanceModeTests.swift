import XCTest
import SwiftData
@testable import RuaKey

/// Balance(打字 vs 点按)的不变量:逐槽分类口径、上卷恒等(DailyModeSummary == 现算)、
/// 保留窗口外的诚实降级。
final class BalanceModeTests: XCTestCase {
    // MARK: - 纯分类核心

    func testLiveHeatmapKeepsPreviousScreenSnapshotAndMergesDuplicateCells() {
        let cell = ClickCell(displayKey: "A", gridX: 5, gridY: 8, count: 2)
        let other = ClickCell(displayKey: "B", gridX: 5, gridY: 8, count: 1)
        var heatmap = ClickHeatmap([cell, other])
        let previous = heatmap
        heatmap.add([cell, cell])
        XCTAssertEqual(previous.screens["A"]?.cells, [cell])
        XCTAssertEqual(heatmap.screens["A"]?.cells.map(\.count), [6])
        XCTAssertEqual(heatmap.screens["B"]?.cells, [other])
    }

    func testClassifyModeSlots() {
        let base = day(offset: -3)
        let s = { (i: Int) in base.addingTimeInterval(Double(i) * 5) }
        // 键盘槽 0,1,2;鼠标槽 2,3;槽 5 只鼠标(隔一空槽,段不合并)
        let kb: Set<Date> = [s(0), s(1), s(2)]
        let mouse: Set<Date> = [s(2), s(3), s(5)]
        let m = StatsQueries.classifyModeSlots(keyboard: kb, mouse: mouse)

        XCTAssertEqual(m.typingSeconds, 10)    // 槽 0,1
        XCTAssertEqual(m.mixedSeconds, 5)      // 槽 2(交集)
        XCTAssertEqual(m.pointingSeconds, 10)  // 槽 3,5
        XCTAssertEqual(m.activeSeconds, 25)
        // 段:typing[0,2) → mixed[2,3) → pointing[3,4) → pointing[5,6)(隔空槽,不合并)
        XCTAssertEqual(m.segments.map(\.kind), [.typing, .mixed, .pointing, .pointing])
        XCTAssertEqual(m.segments[0].start, s(0))
        XCTAssertEqual(m.segments[0].end, s(2))
        XCTAssertEqual(m.segments[3].start, s(5))
    }

    func testClassifyEmpty() {
        XCTAssertEqual(StatsQueries.classifyModeSlots(keyboard: [], mouse: []), .empty)
    }

    // MARK: - modeDay 只吃真 5s 行

    func testModeDayIgnoresRolledUpHourRows() throws {
        let container = try TestDB.container()
        let ctx = ModelContext(container)
        let d = day(offset: -2)
        let t0 = d.addingTimeInterval(9 * 3600)
        // 真 5s 行 + 一条伪造的"已上卷"小时行(activeSlots > 1)——后者不得进分类
        ctx.insert(makeBucket(t: t0, total: 12))
        let hourRow = KeystrokeBucket(deviceKey: "dev", timestamp: d.addingTimeInterval(10 * 3600),
                                      total: 999, backspaces: 0, modifiers: 0,
                                      letters: 999, digits: 0, space: 0, other: 0, activeSlots: 100)
        ctx.insert(hourRow)
        ctx.insert(MouseBucket(deviceKey: "system.mouse", timestamp: t0.addingTimeInterval(5), leftClicks: 2))
        try ctx.save()

        let m = StatsQueries.modeDay(context: ctx, day: d)
        XCTAssertEqual(m.typingSeconds, 5)
        XCTAssertEqual(m.pointingSeconds, 5)
        XCTAssertEqual(m.mixedSeconds, 0)
    }

    func testModeDayBeyondRetentionIsEmpty() throws {
        let container = try TestDB.container()
        let ctx = ModelContext(container)
        let old = day(offset: -(DataStore.bucketRetentionDays + 10))
        ctx.insert(makeBucket(t: old.addingTimeInterval(3600), total: 50))
        ctx.insert(MouseBucket(deviceKey: "system.mouse", timestamp: old.addingTimeInterval(7200), leftClicks: 9))
        try ctx.save()
        // 保留窗口外只剩小时桶(鼠标侧无法过滤),必须诚实返回空,不产出错误的小值
        XCTAssertEqual(StatsQueries.modeDay(context: ctx, day: old), .empty)
    }

    // MARK: - 上卷恒等 + 幂等

    func testRollUpModeMatchesLiveComputation() async throws {
        let fixture = try RuntimeMaintenanceFixture(currentSequence: 5)
        let ctx = fixture.context
        let d = fixture.day
        let t0 = d.addingTimeInterval(14 * 3600)
        for i in 0..<4 {
            let timestamp = t0.addingTimeInterval(Double(i) * 5)
            fixture.insert(makeBucket(t: timestamp, total: 8), at: timestamp)
        }
        fixture.insert(MouseBucket(deviceKey: "system.mouse", timestamp: t0.addingTimeInterval(10), scrollLines: 3),
                       at: t0.addingTimeInterval(10))
        fixture.insert(MouseBucket(deviceKey: "system.mouse", timestamp: t0.addingTimeInterval(30), leftClicks: 1),
                       at: t0.addingTimeInterval(30))
        try ctx.save()

        let live = StatsQueries.modeDay(context: ctx, day: d)
        try await fixture.maintain()
        try await fixture.maintain()   // 幂等:重跑不翻倍

        let rows = try ModelContext(fixture.container).fetch(FetchDescriptor<DailyModeSummary>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].day, d)
        XCTAssertEqual(rows[0].dayID, fixture.historical.dayID)
        XCTAssertEqual(rows[0].typingSeconds, live.typingSeconds)      // 槽 0,1,3 有键无鼠?见下断言
        XCTAssertEqual(rows[0].pointingSeconds, live.pointingSeconds)
        XCTAssertEqual(rows[0].mixedSeconds, live.mixedSeconds)
        // 具体口径:键盘 4 槽,鼠标槽 2(与键盘槽 2 重叠)+ 槽 6(键盘范围外)
        XCTAssertEqual(live.typingSeconds, 15)   // 槽 0,1,3
        XCTAssertEqual(live.mixedSeconds, 5)     // 槽 2
        XCTAssertEqual(live.pointingSeconds, 5)  // 槽 6
    }

    func testRollUpModeSkipsEmptyDay() async throws {
        let fixture = try RuntimeMaintenanceFixture(currentSequence: 5)
        try await fixture.maintain()
        let read = ModelContext(fixture.container)
        XCTAssertEqual(try read.fetch(FetchDescriptor<DailyModeSummary>()).count, 0)   // 空日不落行
        XCTAssertEqual(try read.fetch(FetchDescriptor<TimeEpochState>()).first?.modeThrough, 0)
    }

    // MARK: - 趋势读取

    func testModeTrendGridsAndFillsZeros() throws {
        let container = try TestDB.container()
        let ctx = ModelContext(container)
        ctx.insert(DailyModeSummary(day: day(offset: -1), typingSeconds: 600, pointingSeconds: 300, mixedSeconds: 100))
        ctx.insert(DailyModeSummary(day: day(offset: -3), typingSeconds: 50, pointingSeconds: 950, mixedSeconds: 0))
        try ctx.save()

        let trend = StatsQueries.modeTrend(context: ctx, days: 5, endingAt: .now)
        XCTAssertEqual(trend.count, 5)
        XCTAssertEqual(trend.map(\.day), (0..<5).map { day(offset: $0 - 4) })   // 最旧在前
        XCTAssertEqual(trend[1].pointingSeconds, 950)   // -3 天
        XCTAssertEqual(trend[3].typingSeconds, 600)     // -1 天
        XCTAssertEqual(trend[0].activeSeconds, 0)       // 缺日补 0
        XCTAssertEqual(trend[4].activeSeconds, 0)       // 今天不在表里(由现算值替换,这里应为 0)
    }

    // MARK: - 点击热力图 SQL 快路径恒等(文件库走裸 SQLite GROUP BY,必须与 SwiftData 慢路径一字不差)

    func testClickHeatmapRawSQLMatchesSwiftData() throws {
        // 文件库(触发快路径)。in-memory 容器走不到裸 SQL,必须落盘。
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("heatmap-sql-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("heatmap.store")
        let schema = Schema([MouseClickCell.self])
        let container = try ModelContainer(for: schema,
                                           configurations: [ModelConfiguration(schema: schema, url: url)])
        let ctx = ModelContext(container)
        let d1 = day(offset: -2), d2 = day(offset: -1)
        // 同格跨天/跨 button 累加、异屏分开、displayKey=="" 滤掉、窗口外的天滤掉
        ctx.insert(MouseClickCell(day: d1, displayKey: "scrA", gridX: 3, gridY: 5, button: 0, count: 4))
        ctx.insert(MouseClickCell(day: d2, displayKey: "scrA", gridX: 3, gridY: 5, button: 1, count: 6))
        ctx.insert(MouseClickCell(day: d1, displayKey: "scrB", gridX: 3, gridY: 5, button: 0, count: 9))
        ctx.insert(MouseClickCell(day: d1, displayKey: "", gridX: 1, gridY: 1, button: 0, count: 7))
        ctx.insert(MouseClickCell(day: day(offset: -30), displayKey: "scrA", gridX: 0, gridY: 0, button: 0, count: 5))
        try ctx.save()

        let cells = StatsQueries.mouseClickHeatmapRange(context: ctx, from: day(offset: -7), to: day(offset: 0))
        let sorted = cells.sorted { $0.id < $1.id }
        XCTAssertEqual(sorted.map(\.id), ["scrA|5|3", "scrB|5|3"])
        XCTAssertEqual(sorted.map(\.count), [10, 9])   // 跨天/跨 button 求和;""/窗口外不入
    }

    // MARK: - per-app 指纹

    func testModeAppsAggregatesAndRanks() throws {
        let container = try TestDB.container()
        let ctx = ModelContext(container)
        let d1 = day(offset: -1), d2 = day(offset: -2)
        ctx.insert(AppDailySummary(day: d1, bundleID: "com.editor", displayName: "Editor", keystrokes: 900, leftClicks: 50))
        ctx.insert(AppDailySummary(day: d2, bundleID: "com.editor", displayName: "Editor", keystrokes: 100, leftClicks: 50))
        ctx.insert(AppDailySummary(day: d1, bundleID: "com.design", displayName: "Design", keystrokes: 40, leftClicks: 400))
        try ctx.save()

        let rows = StatsQueries.modeApps(context: ctx, from: day(offset: -7), to: day(offset: 0), limit: 8)
        XCTAssertEqual(rows.map(\.id), ["com.editor", "com.design"])   // 按 击键+左键 降序
        XCTAssertEqual(rows[0].keystrokes, 1000)                       // 跨天聚合
        XCTAssertEqual(rows[0].leftClicks, 100)
        XCTAssertEqual(rows[1].leftClicks, 400)
    }
}
