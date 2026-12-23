import XCTest
import SwiftData
@testable import RuaKey

final class TimeMigrationTests: XCTestCase {
    private var baseline: TimeContext { TimeContext(timeZoneIdentifier: "Asia/Tokyo") }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    @MainActor
    func testWriterContextConstructionLeavesMainThread() async throws {
        let container = try TestDB.container()
        let writer = BackgroundModelActor.make(container: container) { container in
            XCTAssertFalse(Thread.isMainThread, "The storage context must be created off-main")
            return RuntimeStoreWriter(modelContainer: container)
        }
        let (_, _) = try await writer.prepareTime(at: Date(), timeContext: TimeContext(timeZoneIdentifier: "GMT"))
        let runsOnMain = await writer.executesOnMainThread()
        XCTAssertFalse(runsOnMain, "Actor jobs, not only construction, must leave the main thread")
        let snapshot = BackgroundModelActor.make(container: container) { SnapshotActor(modelContainer: $0) }
        let snapshotRunsOnMain = await snapshot.executesOnMainThread()
        XCTAssertFalse(snapshotRunsOnMain, "Snapshot queries must also execute off-main")
    }

    func testTwoMidnightMarkersShareOneLegacyDay() throws {
        let context = ModelContext(try TestDB.container())
        context.insert(DailySummary(day: date("2026-02-10T15:00:00Z"), total: 60))
        context.insert(DailySummary(day: date("2026-02-10T16:00:00Z"), total: 60))
        try context.save()
        let progress = try LegacyTimeMigration.runBatch(context: context, baseline: baseline, limit: 2000)
        XCTAssertTrue(progress.isComplete)
        let rows = try context.fetch(FetchDescriptor<DailySummary>())
        XCTAssertEqual(rows.reduce(0) { $0 + $1.total }, 120)
        XCTAssertEqual(Set(rows.compactMap(\.dayID)).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<StatisticalDayRecord>()).count, 1)
    }

    func testInterruptedMigrationResumes() throws {
        let context = ModelContext(try TestDB.container())
        for day in 1...5 { context.insert(DailySummary(day: localDate(2026, 9, day), total: day * 100)) }
        try context.save()
        XCTAssertFalse(try LegacyTimeMigration.runBatch(context: context, baseline: baseline, limit: 2).isComplete)
        while !(try LegacyTimeMigration.runBatch(context: context, baseline: TimeContext(timeZoneIdentifier: "America/Los_Angeles"), limit: 2)).isComplete {}
        let rows = try context.fetch(FetchDescriptor<DailySummary>())
        XCTAssertEqual(rows.reduce(0) { $0 + $1.total }, 1500)
        XCTAssertEqual(rows.filter { $0.dayID != nil }.count, 5)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TimeMigrationState>()).first?.baselineIdentifier, "Asia/Tokyo")
    }

    func testSecondLaunchIsIdempotent() throws {
        let context = ModelContext(try TestDB.container())
        context.insert(DailySummary(day: date("2026-02-10T15:00:00Z"), total: 2000))
        try context.save()
        _ = try LegacyTimeMigration.runBatch(context: context, baseline: baseline, limit: 2000)
        let original = try context.fetch(FetchDescriptor<DailySummary>()).first?.dayID
        _ = try LegacyTimeMigration.runBatch(context: context, baseline: TimeContext(timeZoneIdentifier: "Pacific/Honolulu"), limit: 2000)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailySummary>()).first?.dayID, original)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailySummary>()).first?.total, 2000)
        XCTAssertEqual(try context.fetch(FetchDescriptor<StatisticalDayRecord>()).count, 1)
    }

    func testLegacySourceOffsetIsNotFabricated() throws {
        let context = ModelContext(try TestDB.container())
        // Synthetic counts exercise unresolved source coverage without copying user statistics.
        let marker = date("2026-02-09T16:00:00Z")
        context.insert(DailySummary(day: marker, total: 2000))
        context.insert(makeBucket(t: marker.addingTimeInterval(3600), total: 1700))
        try context.save()
        _ = try LegacyTimeMigration.runBatch(context: context, baseline: baseline, limit: 2000)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailySummary>()).first?.total, 2000)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeystrokeBucket>()).first?.total, 1700)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DayCoverageRecord>()).first?.status, "legacyUnresolved")
    }

    func testMigrationGateBlocksRestoreUntilComplete() throws {
        let context = ModelContext(try TestDB.container())
        context.insert(DailySummary(day: date("2026-02-10T15:00:00Z"), total: 100))
        try context.save()
        XCTAssertThrowsError(try StatisticalDayStore.restore(at: Date(), timeContext: baseline, context: context))
        XCTAssertFalse(try LegacyTimeMigration.runBatch(context: context, baseline: baseline, limit: 1).isComplete)
        XCTAssertThrowsError(try StatisticalDayStore.restore(at: Date(), timeContext: baseline, context: context))
        while !(try LegacyTimeMigration.runBatch(context: context, baseline: baseline, limit: 1)).isComplete {}
        let state = try StatisticalDayStore.restore(at: date("2026-02-11T03:00:00Z"), timeContext: baseline, context: context)
        XCTAssertEqual(state.current.dayID, try context.fetch(FetchDescriptor<DailySummary>()).first?.dayID)
    }

    func testV2StoreMigratesWithoutLosingTotals() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("legacy.store")
        try autoreleasepool {
            let schema = Schema(versionedSchema: RuaKeySchemaV2.self)
            let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
            let context = ModelContext(container)
            context.insert(RuaKeyLegacyModels.DailySummary(day: date("2026-02-10T15:00:00Z"), total: 123))
            context.insert(RuaKeyLegacyModels.KeyPressCount(deviceKey: "dev", day: date("2026-02-10T15:00:00Z"), usagePage: 7, usage: 4, count: 123))
            context.insert(RuaKeyLegacyModels.KeyboardIdentity(identityID: "stable", displayName: "Keyboard"))
            try context.save()
        }
        let container = try TestDB.currentFileContainer(url: url)
        let context = ModelContext(container)
        _ = try LegacyTimeMigration.runBatch(context: context, baseline: baseline, limit: 2000)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailySummary>()).first?.total, 123)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyPressCount>()).first?.count, 123)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyboardIdentity>()).first?.identityID, "stable")
    }
}

extension RuntimeStoreWriter {
    func executesOnMainThread() -> Bool { Thread.isMainThread }
}

extension SnapshotActor {
    func executesOnMainThread() -> Bool { Thread.isMainThread }
}
