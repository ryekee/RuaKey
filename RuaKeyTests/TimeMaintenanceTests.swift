import XCTest
import SwiftData
@testable import RuaKey

final class TimeMaintenanceTests: XCTestCase {
    func testRetentionKeepsContextGroupsCountsAndAtomicallyAdvancesLedgerCursor() async throws {
        let container = try TestDB.container(); let context = ModelContext(container)
        let tokyo = TimeContext(timeZoneIdentifier: "Asia/Tokyo")
        let newYork = TimeContext(timeZoneIdentifier: "America/New_York")
        context.insert(TimeContextRecord(tokyo)); context.insert(TimeContextRecord(newYork))
        let first = LocalDay(year: 2026, month: 1, day: 1).labelDate
        var assignments: [DayAssignment] = []
        for sequence in 0...92 {
            let label = TimeContext(timeZoneIdentifier: "GMT").localDay(at: first.addingTimeInterval(Double(sequence) * 86400))
            let assignment = DayAssignment(dayID: UUID(), sequence: Int64(sequence), label: label, context: tokyo)
            assignments.append(assignment)
            context.insert(StatisticalDayRecord(change: .init(assignment: assignment,
                openedAt: label.labelDate, endedAt: sequence == 92 ? nil : label.labelDate.addingTimeInterval(86400), continuity: .confirmed)))
        }
        for (zone, offset, count) in [(tokyo, 3600.0, 10), (tokyo, 3605.0, 20), (newYork, 3610.0, 30)] {
            let row = makeBucket(t: first.addingTimeInterval(offset), total: count)
            row.dayID = assignments[0].dayID; row.daySequence = 0; row.contextID = zone.id
            row.resolutionSeconds = 5; row.bucketEnd = row.timestamp.addingTimeInterval(5); row.assignmentQuality = "confirmed"
            context.insert(row)
        }
        let epoch = TimeEpochState()
        epoch.trackerData = try JSONEncoder().encode(DayTrackerState(current: assignments[92], openedAt: assignments[92].label.labelDate,
            lastObservedAt: assignments[92].label.labelDate, continuity: .confirmed))
        context.insert(epoch); try context.save()
        let writer = RuntimeStoreWriter(modelContainer: container)
        try await writer.maintainTime(modeDayLimit: 1, compactDayLimit: 1)
        let read = ModelContext(container)
        let rows = try read.fetch(FetchDescriptor<KeystrokeBucket>())
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.reduce(0) { $0 + $1.total }, 60)
        XCTAssertEqual(Set(rows.compactMap(\.contextID)).count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.resolutionSeconds == 3600 && $0.dayID == assignments[0].dayID })
        XCTAssertTrue(StatsQueries.liveCaliberSeries(buckets: rows).isEmpty)
        XCTAssertEqual(try read.fetch(FetchDescriptor<TimeEpochState>()).first?.compactThrough, 0)
        XCTAssertEqual(try read.fetch(FetchDescriptor<DailyModeSummary>()).first?.typingSeconds, 15)
        try await writer.maintainTime(modeDayLimit: 1, compactDayLimit: 1)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<KeystrokeBucket>()).reduce(0) { $0 + $1.total }, 60)
    }

    func testPartialIntervalsDoNotManufactureFiveSecondsOnEachSide() {
        let start = Date(timeIntervalSince1970: 1000)
        let before = TimeModeClassifier.classify(keyboard: [DateInterval(start: start, duration: 2)], mouse: [])
        let after = TimeModeClassifier.classify(keyboard: [DateInterval(start: start.addingTimeInterval(2), duration: 3)], mouse: [])
        XCTAssertEqual(before.typingSeconds, 2); XCTAssertEqual(after.typingSeconds, 3)
        let mixed = TimeModeClassifier.classify(keyboard: [DateInterval(start: start, duration: 5)], mouse: [DateInterval(start: start.addingTimeInterval(2), duration: 3)])
        XCTAssertEqual(mixed.typingSeconds, 2); XCTAssertEqual(mixed.mixedSeconds, 3)
    }
}
