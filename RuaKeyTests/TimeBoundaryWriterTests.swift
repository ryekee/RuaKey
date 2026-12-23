import XCTest
import SwiftData
@testable import RuaKey

final class TimeBoundaryWriterTests: XCTestCase {
    private func assignedBatch(at: Date, context: TimeContext, id: UUID = UUID()) -> EventAggregator.FlushBatch {
        var batch = EventAggregator.FlushBatch(
            buckets: [.init(deviceKey: "dev", bucketStart: at, total: 120, backspaces: 0, modifiers: 0, letters: 120, digits: 0, space: 0, other: 0)],
            combos: [.init(day: at, deviceKey: "dev", modifiers: "⌘", baseKey: "C", count: 2)],
            keyDeltas: [.init(deviceKey: "dev", day: at, usagePage: 7, usage: 4, delta: 120)],
            mouse: [], clickCells: [], appKeys: [], peakDay: at, dailyPeak: 50, devicePeaks: ["dev": 50])
        batch.assignment = .init(dayID: id, sequence: 0, label: .init(year: 2026, month: 10, day: 1), context: context)
        batch.segmentEnd = at.addingTimeInterval(2)
        return batch
    }

    func testDataAndReceiptAreAtomicAndRetryDoesNotDoubleCount() async throws {
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let at = ISO8601DateFormatter().date(from: "2026-10-01T12:00:00Z")!
        let old = DayTrackerState.initial(at: at, context: TimeContext(timeZoneIdentifier: "Asia/Shanghai"))
        var tracker = StatisticalDayTracker(state: old)
        let observation = DayObservation.confirmedTimeZoneChange(at: at.addingTimeInterval(2), context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let boundary = TimeBoundary(transitionID: UUID(), epoch: 1, observation: observation,
                                    oldAssignment: old.current, advance: tracker.advance(observation))
        var batch = assignedBatch(at: at, context: old.current.context, id: old.current.dayID)
        batch.segmentEnd = at.addingTimeInterval(2)
        let batchID = UUID()
        try await writer.beginTimeBoundary(boundary)
        _ = try await writer.storeSealed(.events(batch), batchID: batchID, boundary: boundary)
        _ = try await writer.storeSealed(.events(batch), batchID: batchID, boundary: boundary)
        let context = ModelContext(container)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailySummary>()).reduce(0) { $0 + $1.total }, 120)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ProcessedBatchReceipt>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TimeTransitionRecord>()).first?.status, "pending")
    }

    func testNewEpochCannotCommitBeforeLedger() async throws {
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let at = Date(timeIntervalSince1970: 1790841600)
        var batch = assignedBatch(at: at, context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        batch.epoch = 99
        let saved = await writer.ingest(batch)
        XCTAssertFalse(saved)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<DailySummary>()), 0)
    }

    func testQueuedOldBatchRetainsAssignment() async throws {
        let container = try TestDB.container()
        let writer = RuntimeStoreWriter(modelContainer: container)
        let at = ISO8601DateFormatter().date(from: "2026-10-01T15:59:58Z")!
        let batch = assignedBatch(at: at, context: TimeContext(timeZoneIdentifier: "Asia/Shanghai"))
        let saved = await writer.ingest(batch)
        XCTAssertTrue(saved)
        let context = ModelContext(container)
        let daily = try XCTUnwrap(context.fetch(FetchDescriptor<DailySummary>()).first)
        XCTAssertEqual(daily.dayID, batch.assignment?.dayID)
        XCTAssertEqual(daily.total, 120)
        XCTAssertEqual(daily.day, ISO8601DateFormatter().date(from: "2026-10-01T00:00:00Z")!)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyPressCount>()).first?.dayID, daily.dayID)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ModifierComboRecord>()).first?.dayID, daily.dayID)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeystrokeBucket>()).first?.contextID, batch.assignment?.context.id)
    }

    func testPerKeyRemainsOneDailyAggregate() async throws {
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let at = Date(timeIntervalSince1970: 1790841600)
        let id = UUID()
        let china = assignedBatch(at: at, context: TimeContext(timeZoneIdentifier: "Asia/Shanghai"), id: id)
        let japan = assignedBatch(at: at.addingTimeInterval(2), context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"), id: id)
        _ = await writer.ingest(china); _ = await writer.ingest(japan)
        let rows = try ModelContext(container).fetch(FetchDescriptor<KeyPressCount>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.count, 240)
        XCTAssertEqual(rows.first?.dayID, id)
    }

    func testMidSlotBoundarySplitsAllSourceSegmentsWithoutMerging() async throws {
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let at = ISO8601DateFormatter().date(from: "2026-10-01T12:00:00Z")!
        let id = UUID()
        var a = assignedBatch(at: at, context: TimeContext(timeZoneIdentifier: "Asia/Shanghai"), id: id)
        var b = assignedBatch(at: at.addingTimeInterval(2), context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"), id: id)
        a.segmentEnd = at.addingTimeInterval(2); b.segmentEnd = at.addingTimeInterval(5)
        _ = await writer.ingest(a); _ = await writer.ingest(b)
        let rows = try ModelContext(container).fetch(FetchDescriptor<KeystrokeBucket>(sortBy: [SortDescriptor(\.timestamp)]))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.total), [120, 120])
        XCTAssertEqual(rows.map(\.bucketEnd), [at.addingTimeInterval(2), at.addingTimeInterval(5)])
        XCTAssertEqual(Set(rows.compactMap(\.contextID)).count, 2)
    }
}
