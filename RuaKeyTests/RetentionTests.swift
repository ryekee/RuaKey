import XCTest
import SwiftData
@testable import RuaKey

/// 分层保留(5s 桶 → 小时桶)的不变量:按天/按小时口径一字不差,只有 5s 时序粒度消失。
final class RetentionTests: XCTestCase {
    /// 造一个"老日子":d1 在两个小时里 5 个 5s 桶、d2 一个桶;app 桶 3 行;鼠标桶 2 行。
    private func seed(_ fixture: RuntimeMaintenanceFixture) throws {
        let hourA = fixture.day.addingTimeInterval(9 * 3600)
        let hourB = fixture.day.addingTimeInterval(14 * 3600)
        // d1 hour A:三个 5s 桶
        for (i, total) in [10, 20, 30].enumerated() {
            let timestamp = hourA.addingTimeInterval(Double(i) * 5)
            fixture.insert(KeystrokeBucket(deviceKey: "d1", timestamp: timestamp,
                                       total: total, backspaces: i, modifiers: 0,
                                       letters: total - i, digits: 0, space: 0, other: 0), at: timestamp)
        }
        // d1 hour B:两个
        for i in 0..<2 {
            let timestamp = hourB.addingTimeInterval(Double(i) * 5)
            fixture.insert(KeystrokeBucket(deviceKey: "d1", timestamp: timestamp,
                                       total: 5, backspaces: 0, modifiers: 1,
                                       letters: 4, digits: 0, space: 0, other: 0), at: timestamp)
        }
        // d2 hour A:一个
        fixture.insert(KeystrokeBucket(deviceKey: "d2", timestamp: hourA.addingTimeInterval(100),
                                   total: 7, backspaces: 0, modifiers: 0,
                                   letters: 7, digits: 0, space: 0, other: 0), at: hourA.addingTimeInterval(100))
        // app 桶:同 bundle 三行(hour A)
        for i in 0..<3 {
            let timestamp = hourA.addingTimeInterval(Double(i) * 5)
            fixture.insert(AppKeystrokeBucket(bundleID: "com.x", displayName: "X",
                                          timestamp: timestamp,
                                          keystrokes: 10, leftClicks: 1), at: timestamp)
        }
        // 鼠标桶:两行(hour B)
        for i in 0..<2 {
            let timestamp = hourB.addingTimeInterval(Double(i) * 5)
            fixture.insert(MouseBucket(deviceKey: "system.mouse", timestamp: timestamp,
                                   leftClicks: 3, rightClicks: 1, middleClicks: 0, scrollLines: 8), at: timestamp)
        }
        try fixture.context.save()
    }

    func testRollupPreservesDailyAndHourlyTotals() async throws {
        let fixture = try RuntimeMaintenanceFixture()
        let ctx = fixture.context
        let cal = fixture.historical.context.calendar
        let day = fixture.day, next = fixture.nextDay
        try seed(fixture)

        // 上卷前口径
        let preDaily = StatsQueries.dailyTotals(buckets: StatsQueries.todayBuckets(context: ctx, day: day))
        let preHourly = StatsQueries.hourlyTotalsRange(context: ctx, from: day, to: next)
        let preProfiles = StatsQueries.deviceTypingProfilesRange(
            context: ctx, from: day, to: next,
            deleteMode: .allDeletes, identitySnapshot: .empty
        )

        try await fixture.maintain()
        let read = ModelContext(fixture.container)

        // 键盘桶:6 行 → 3 行(d1×2 小时 + d2×1),activeSlots 记录聚合槽数
        let rows = try read.fetch(FetchDescriptor<KeystrokeBucket>())
        XCTAssertEqual(rows.count, 3)
        let slotsByKey = Dictionary(uniqueKeysWithValues: rows.map { ("\($0.deviceKey)|\($0.timestamp.timeIntervalSinceReferenceDate)", $0.activeSlots) })
        XCTAssertEqual(Set(slotsByKey.values), Set([3, 2, 1]))
        // 时间戳全部落在小时起点
        for r in rows {
            XCTAssertEqual(cal.dateInterval(of: .hour, for: r.timestamp)?.start, r.timestamp)
        }

        // 按天/按小时/设备画像口径一字不差
        let postDaily = StatsQueries.dailyTotals(buckets: StatsQueries.todayBuckets(context: read, day: day))
        XCTAssertEqual(postDaily, preDaily)
        XCTAssertEqual(StatsQueries.hourlyTotalsRange(context: read, from: day, to: next), preHourly)
        let postProfiles = StatsQueries.deviceTypingProfilesRange(
            context: read, from: day, to: next,
            deleteMode: .allDeletes, identitySnapshot: .empty
        )
        XCTAssertEqual(postProfiles["d1"]?.avgKPM, preProfiles["d1"]?.avgKPM)   // Σ activeSlots 保住 AVG 口径
        XCTAssertEqual(postProfiles["d1"]?.deleteRate, preProfiles["d1"]?.deleteRate)
        XCTAssertEqual(postProfiles["d1"]?.total, preProfiles["d1"]?.total)

        // app / 鼠标桶合并
        XCTAssertEqual(try read.fetch(FetchDescriptor<AppKeystrokeBucket>()).count, 1)
        let app = try XCTUnwrap(try read.fetch(FetchDescriptor<AppKeystrokeBucket>()).first)
        XCTAssertEqual(app.keystrokes, 30); XCTAssertEqual(app.leftClicks, 3)
        let mouse = try XCTUnwrap(try read.fetch(FetchDescriptor<MouseBucket>()).first)
        XCTAssertEqual(try read.fetch(FetchDescriptor<MouseBucket>()).count, 1)
        XCTAssertEqual(mouse.leftClicks, 6); XCTAssertEqual(mouse.rightClicks, 2)
        XCTAssertEqual(mouse.middleClicks, 0); XCTAssertEqual(mouse.scrollLines, 16)
    }

    func testRollupExcludesCoarseRowsFromSpeedReconstruction() async throws {
        let fixture = try RuntimeMaintenanceFixture()
        try seed(fixture)
        try await fixture.maintain()

        let rows = try ModelContext(fixture.container).fetch(FetchDescriptor<KeystrokeBucket>())
        // Current maintenance marks every retained hour row coarse, including a one-slot group.
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.resolutionSeconds == 3600 })
        let series = StatsQueries.liveCaliberSeries(buckets: rows)
        XCTAssertTrue(series.isEmpty, "Hourly aggregates must not enter the 5-second speed reconstruction")
        // kpmActivitySeries 同口径
        let activity = StatsQueries.kpmActivitySeries(buckets: rows)
        XCTAssertTrue(activity.sustained.isEmpty)
    }

    func testRollupIsIdempotent() async throws {
        let fixture = try RuntimeMaintenanceFixture()
        try seed(fixture)
        try await fixture.maintain()
        let firstPass = try ModelContext(fixture.container).fetch(FetchDescriptor<KeystrokeBucket>())
            .map { "\($0.deviceKey)|\($0.timestamp.timeIntervalSinceReferenceDate)|\($0.total)|\($0.activeSlots)" }
            .sorted()
        // 再跑一遍:行集合一字不差(已是小时粒度 → 跳过重写)
        try await fixture.maintain()
        let secondPass = try ModelContext(fixture.container).fetch(FetchDescriptor<KeystrokeBucket>())
            .map { "\($0.deviceKey)|\($0.timestamp.timeIntervalSinceReferenceDate)|\($0.total)|\($0.activeSlots)" }
            .sorted()
        XCTAssertEqual(firstPass, secondPass)
    }

    func testRollupLeavesOtherDaysAlone() async throws {
        let fixture = try RuntimeMaintenanceFixture()
        try seed(fixture)
        // 相邻的"新鲜日"数据不该被动到
        let freshDay = fixture.current.label.labelDate
        let timestamp = freshDay.addingTimeInterval(3600)
        fixture.insert(KeystrokeBucket(deviceKey: "d1", timestamp: timestamp,
                                   total: 42, backspaces: 0, modifiers: 0, letters: 42, digits: 0, space: 0, other: 0),
                       at: timestamp, assignment: fixture.current)
        try fixture.context.save()
        try await fixture.maintain()
        let fresh = try ModelContext(fixture.container).fetch(FetchDescriptor<KeystrokeBucket>(
            predicate: #Predicate { $0.timestamp >= freshDay }))
        XCTAssertEqual(fresh.count, 1)
        XCTAssertEqual(fresh.first?.total, 42)
        XCTAssertEqual(fresh.first?.activeSlots, 1)
        XCTAssertEqual(fresh.first?.resolutionSeconds, 5)
    }
}
