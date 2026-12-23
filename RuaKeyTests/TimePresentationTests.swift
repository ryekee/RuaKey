import XCTest
import SwiftData
@testable import RuaKey

final class TimePresentationTests: XCTestCase {
    private func instant(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    func testAllFingerprintKeepsEastboundDateLabelsBeyondWallClock() throws {
        let context = ModelContext(try TestDB.container())
        let label = TimeContext(timeZoneIdentifier: "GMT").localDay(at: Date.now.addingTimeInterval(86400))
        let assignment = DayAssignment(dayID: UUID(), sequence: 0, label: label, context: TimeContext(timeZoneIdentifier: "Pacific/Kiritimati"))
        context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: .now, endedAt: nil, continuity: .confirmed)))
        let daily = DailySummary(day: label.labelDate, total: 200)
        daily.dayID = assignment.dayID; daily.daySequence = 0; context.insert(daily)
        try context.save()
        let fingerprint = StatsQueries.fingerprintStats(context: context, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(fingerprint.lifetimeKeystrokes, 200)
        XCTAssertEqual(StatsQueries.weeklyAverageDailyTotal(context: context, today: label.labelDate), 200)
    }

    func testRepeatedVisibleDateSumsActivityAcrossLedgerMembers() throws {
        let context = ModelContext(try TestDB.container())
        let label = LocalDay(year: 2026, month: 10, day: 1)
        for sequence in [Int64(0), Int64(2)] {
            let assignment = DayAssignment(dayID: UUID(), sequence: sequence, label: label, context: TimeContext(timeZoneIdentifier: "GMT"))
            context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: label.labelDate, endedAt: nil, continuity: .confirmed)))
            let row = ActivityBucket(day: label.labelDate, activeSeconds: 10, idleSeconds: 20)
            row.dayID = assignment.dayID; row.daySequence = sequence; context.insert(row)
        }
        try context.save()
        XCTAssertEqual(StatsQueries.activityTotals(context: context, day: label.labelDate), .init(activeSeconds: 20, idleSeconds: 40))
    }

    func testCapturedClockKeepsHistoricalHoursAfterTravel() {
        let switchAt = instant("2026-10-01T12:00:00Z")
        let clock = CapturedClock(baseline: "Asia/Shanghai", changes: [.init(instant: switchAt, identifier: "Asia/Tokyo")])
        XCTAssertEqual(clock.calendar(at: switchAt.addingTimeInterval(-3600)).component(.hour, from: switchAt.addingTimeInterval(-3600)), 19)
        XCTAssertEqual(clock.calendar(at: switchAt).component(.hour, from: switchAt), 21)

    }

    func testHeldSkippedDateFindsFirstDestinationMidnight() {
        let time = TimeContext(timeZoneIdentifier: "Pacific/Apia")
        let at = instant("2011-12-29T12:00:00Z")
        let state = DayTrackerState(current: .init(dayID: UUID(), sequence: 0,
            label: .init(year: 2011, month: 12, day: 30), context: time), openedAt: at, lastObservedAt: at, continuity: .confirmed)
        XCTAssertEqual(state.nextBoundary, instant("2011-12-30T10:00:00Z"))
    }

    func testForegroundFractionalBoundaryConservesTotalSeconds() async throws {
        let at = instant("2026-10-01T12:00:00Z").addingTimeInterval(0.2)
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, _) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let split = at.addingTimeInterval(2.4), end = at.addingTimeInterval(5)
        let saved = await writer.ingestAppForeground([
            .init(bundleID: "test.app", displayName: "Test", startedAt: at, endedAt: split, assignment: state.current, segmentStart: at),
            .init(bundleID: "test.app", displayName: "Test", startedAt: split, endedAt: end, assignment: state.current, segmentStart: split)
        ])
        XCTAssertTrue(saved)
        let context = ModelContext(container)
        XCTAssertEqual(try context.fetch(FetchDescriptor<AppDailySummary>()).reduce(0) { $0 + $1.foregroundSeconds }, 5)
        XCTAssertEqual(try context.fetch(FetchDescriptor<AppForegroundBucket>()).reduce(0) { $0 + $1.seconds }, 5)
    }

    func testCalendarGridDistinguishesSkippedLabelFromObservedEmptyDay() throws {
        let context = ModelContext(try TestDB.container())
        let time = TimeContext(timeZoneIdentifier: "Asia/Tokyo")
        for (sequence, number) in [(0, 1), (1, 3)] {
            let label = LocalDay(year: 2026, month: 10, day: number)
            let assignment = DayAssignment(dayID: UUID(), sequence: Int64(sequence), label: label, context: time)
            context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: label.labelDate, endedAt: nil, continuity: .confirmed)))
        }
        try context.save()
        let grid = StatsQueries.dailyHistory(context: context, days: 3, endingAt: LocalDay(year: 2026, month: 10, day: 3).labelDate, calendarGrid: true)
        XCTAssertEqual(grid.map(\.count), [0, 0, 0])
        XCTAssertEqual(grid.map(\.isExperienced), [true, false, true])
    }
    @MainActor
    func testWestboundCurrentLabelDoesNotHideRecordedLaterDate() {
        let app = AppState()
        app.timeReady = false // Navigation check does not launch asynchronous queries.
        let current = LocalDay(year: 2026, month: 10, day: 2)
        let later = LocalDay(year: 2026, month: 10, day: 3).labelDate
        let stableID = UUID()
        app.currentTimeAssignment = .init(dayID: UUID(), sequence: 1, label: current, context: TimeContext(timeZoneIdentifier: "America/Los_Angeles"))
        app.visibleDayIDs[later] = stableID
        app.selectedDate = current.labelDate
        app.stepDate(by: 1)
        XCTAssertEqual(app.selectedDate, later)
        XCTAssertEqual(app.selectedDayID, stableID)
        app.setSelectedDate(later.addingTimeInterval(86400))
        XCTAssertEqual(app.selectedDate, later)
    }

    func testMenuMouseUsesDailyTruthWhenLegacySourceIsUnassigned() throws {
        let context = ModelContext(try TestDB.container())
        let label = LocalDay(year: 2026, month: 10, day: 1)
        let assignment = DayAssignment(dayID: UUID(), sequence: 0, label: label, context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: label.labelDate, endedAt: nil, continuity: .legacyBaseline)))
        let daily = MouseDailySummary(day: label.labelDate, leftClicks: 100, scrollLines: 200)
        daily.dayID = assignment.dayID; daily.daySequence = 0; context.insert(daily)
        try context.save()
        let menu = StatsQueries.mouseTotals(context: context, day: label.labelDate)
        XCTAssertEqual(menu.leftClicks, 100); XCTAssertEqual(menu.scrolls, 200)
    }

}
