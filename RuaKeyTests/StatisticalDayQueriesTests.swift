import XCTest
import SwiftData
@testable import RuaKey

final class StatisticalDayQueriesTests: XCTestCase {
    private func add(_ label: Int, sequence: Int64, total: Int, continuity: DayContinuity = .confirmed,
                     context: ModelContext) -> UUID {
        let time = TimeContext(timeZoneIdentifier: "Asia/Tokyo")
        let day = LocalDay(year: 2026, month: 10, day: label)
        let at = day.labelDate
        let assignment = DayAssignment(dayID: UUID(), sequence: sequence, label: day, context: time)
        context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: at, endedAt: nil, continuity: continuity)))
        let summary = DailySummary(day: at, total: total)
        summary.dayID = assignment.dayID; summary.daySequence = sequence
        context.insert(summary)
        return assignment.dayID
    }

    func testSkippedDateDoesNotBreakStreak() throws {
        let context = ModelContext(try TestDB.container())
        _ = add(1, sequence: 0, total: 100, context: context)
        let current = add(3, sequence: 1, total: 100, context: context)
        try context.save()
        let result = try StatisticalDayQueries.activity(context: context, currentDayID: current)
        XCTAssertEqual(result.totalActiveDays, 2)
        XCTAssertEqual(result.confirmedStreak, 2)
    }

    func testRealInactiveDayBreaksStreak() throws {
        let context = ModelContext(try TestDB.container())
        _ = add(1, sequence: 0, total: 100, context: context)
        _ = add(2, sequence: 1, total: 99, context: context)
        let current = add(3, sequence: 2, total: 100, context: context)
        try context.save()
        XCTAssertEqual(try StatisticalDayQueries.activity(context: context, currentDayID: current).confirmedStreak, 1)
    }

    func testUnknownSameLabelTotalMerges60Plus60And120Plus120() throws {
        for count in [60, 120] {
            let context = ModelContext(try TestDB.container())
            _ = add(1, sequence: 0, total: count, context: context)
            let current = add(1, sequence: 1, total: count, continuity: .unknown, context: context)
            try context.save()
            let result = try StatisticalDayQueries.activity(context: context, currentDayID: current)
            XCTAssertEqual(result.totalActiveDays, 1)
            XCTAssertEqual(result.confirmedStreak, count >= 100 ? 1 : 0)
            XCTAssertTrue(result.hasUnknownPredecessor)
        }
    }

    func testOfflineWestboundProducesNonAdjacentRepeatedLabelButOneVisibleDay() throws {
        let context = ModelContext(try TestDB.container())
        let first = add(3, sequence: 0, total: 120, context: context)
        _ = add(2, sequence: 1, total: 120, continuity: .unknown, context: context)
        let current = add(3, sequence: 2, total: 120, context: context)
        try context.save()
        let result = try StatisticalDayQueries.activity(context: context, currentDayID: current)
        XCTAssertEqual(result.totalActiveDays, 2)
        XCTAssertEqual(result.confirmedStreak, 2)
        XCTAssertTrue(result.hasUnknownPredecessor)
        let window = try StatisticalDayQueries.window(context: context, anchorDayID: current, range: .day)
        XCTAssertEqual(window.visibleDayIDs, [first])
        XCTAssertEqual(window.sequenceRanges, [0...0, 2...2])
        let second = LocalDay(year: 2026, month: 10, day: 2).labelDate
        let third = LocalDay(year: 2026, month: 10, day: 3).labelDate
        XCTAssertEqual(TimeQueryContext.historyLabels(context, days: 2, endingAt: third), [third, second])
        XCTAssertEqual(TimeQueryContext.historyLabels(context, days: 2, endingAt: second), [second])
        let recent = try StatisticalDayQueries.recentWindow(context: context, anchorDayID: current, count: 1)
        XCTAssertEqual(recent.sequenceRanges, [0...0, 2...2])
    }

    func testUnknownContinuityReturnsConfirmedSuffix() throws {
        let context = ModelContext(try TestDB.container())
        _ = add(1, sequence: 0, total: 100, context: context)
        _ = add(3, sequence: 1, total: 100, continuity: .unknown, context: context)
        let current = add(4, sequence: 2, total: 100, context: context)
        try context.save()
        let result = try StatisticalDayQueries.activity(context: context, currentDayID: current)
        XCTAssertEqual(result.confirmedStreak, 2)
        XCTAssertTrue(result.hasUnknownPredecessor)
    }

    func testCoverageGapIsNotConfirmedInactive() throws {
        let context = ModelContext(try TestDB.container())
        _ = add(1, sequence: 0, total: 120, context: context)
        let gap = add(2, sequence: 1, total: 50, context: context)
        let current = add(3, sequence: 2, total: 120, context: context)
        context.insert(DayCoverageRecord(dayID: gap, source: "events", status: "coverageGap"))
        try context.save()
        let result = try StatisticalDayQueries.activity(context: context, currentDayID: current)
        XCTAssertEqual(result.confirmedStreak, 1)
        XCTAssertTrue(result.hasCoverageGap)
    }
    func testExistingQueryEntryPointsUseAssignedDayInsteadOfAbsoluteMidnight() throws {
        let context = ModelContext(try TestDB.container())
        let id = add(1, sequence: 0, total: 120, context: context)
        let zone = TimeContext(timeZoneIdentifier: "Asia/Tokyo")
        context.insert(TimeContextRecord(zone))
        let instant = ISO8601DateFormatter().date(from: "2026-09-30T16:00:00Z")!
        let bucket = makeBucket(t: instant, total: 120)
        bucket.dayID = id; bucket.daySequence = 0; bucket.contextID = zone.id
        bucket.resolutionSeconds = 5
        context.insert(bucket)
        try context.save()
        let label = LocalDay(year: 2026, month: 10, day: 1).labelDate
        XCTAssertEqual(StatsQueries.todayBuckets(context: context, day: label).reduce(0) { $0 + $1.total }, 120)
        XCTAssertEqual(StatsQueries.totalActiveDays(context: context), 1)
        XCTAssertEqual(StatsQueries.currentActiveStreak(context: context), 1)
        let hours = StatsQueries.hourlyTotalsRange(context: context, from: label, to: label.addingTimeInterval(86400))
        XCTAssertEqual(hours[1], 120)
        XCTAssertEqual(hours[16], 0)
    }

    func testRollingHistoryUsesVisibleDaysWhileCalendarRetainsSkippedCell() throws {
        let context = ModelContext(try TestDB.container())
        _ = add(1, sequence: 0, total: 120, context: context)
        _ = add(3, sequence: 1, total: 240, context: context)
        try context.save()
        let label = LocalDay(year: 2026, month: 10, day: 3).labelDate
        let history = StatsQueries.dailyHistory(context: context, days: 2, endingAt: label)
        XCTAssertEqual(history.map(\.count), [120, 240])
        XCTAssertEqual(StatsQueries.range7dTotal(context: context, endingAt: label), 360)
        let calendar = StatsQueries.dailyHistory(context: context, days: 3, endingAt: label, calendarGrid: true)
        XCTAssertEqual(calendar.map(\.count), [120, 0, 240])
    }

}
