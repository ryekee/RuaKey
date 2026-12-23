import XCTest
import SwiftData
@testable import RuaKey

final class FingerprintStatsTests: XCTestCase {
    private func context() throws -> ModelContext { ModelContext(try TestDB.container()) }

    private func seed(_ ctx: ModelContext, at date: Date, total: Int, peak: Int,
                      slots: Int = 1, device: String = "test") {
        ctx.insert(DailySummary(day: Calendar.current.startOfDay(for: date), total: total,
                                letters: total, peakKPM: peak))
        ctx.insert(KeystrokeBucket(deviceKey: device, timestamp: date, total: total,
                                  backspaces: 0, modifiers: 0, letters: total,
                                  digits: 0, space: 0, other: 0, activeSlots: slots))
    }

    func testAllMatchesMonthWhenAllDataIsInThatMonth() throws {
        let ctx = try context()
        seed(ctx, at: localDate(2020, 1, 10, hour: 23), total: 10, peak: 300)
        try ctx.save()
        let month = StatsQueries.fingerprintStats(context: ctx, from: localDate(2020, 1, 1),
                                                  to: localDate(2020, 2, 1))
        let all = StatsQueries.fingerprintStats(context: ctx, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(month.profile.nightOwl, 1)
        XCTAssertEqual(month.profile.burst, 0.4, accuracy: 1e-9)
        XCTAssertEqual(all.profile, month.profile)
    }

    func testLongRangeIncludesDataOlderThanSixtyDays() throws {
        let ctx = try context()
        seed(ctx, at: localDate(2020, 1, 10, hour: 23), total: 30, peak: 300, slots: 3)
        seed(ctx, at: localDate(2020, 5, 10, hour: 12), total: 70, peak: 200, slots: 7)
        try ctx.save()
        let result = StatsQueries.fingerprintStats(context: ctx, from: localDate(2020, 1, 1),
                                                   to: localDate(2020, 6, 1))
        XCTAssertEqual(result.profile.nightOwl, 0.3 / 0.35, accuracy: 1e-9)
        XCTAssertEqual(result.profile.burst, 0.4, accuracy: 1e-9)
    }

    func testHourlyRollupPreservesProfile() throws {
        let raw = try context(), rolled = try context()
        let date = localDate(2020, 1, 10, hour: 23)
        seed(rolled, at: date, total: 100, peak: 300, slots: 10)
        seed(raw, at: date, total: 10, peak: 300)
        let summary = try XCTUnwrap(raw.fetch(FetchDescriptor<DailySummary>()).first)
        summary.total = 100; summary.letters = 100
        for i in 1..<10 {
            raw.insert(KeystrokeBucket(deviceKey: "test", timestamp: date.addingTimeInterval(Double(i * 5)),
                                      total: 10, backspaces: 0, modifiers: 0, letters: 10,
                                      digits: 0, space: 0, other: 0))
        }
        try raw.save(); try rolled.save()
        let from = localDate(2020, 1, 1), to = localDate(2020, 2, 1)
        let expected = StatsQueries.fingerprintStats(context: raw, from: from, to: to).profile
        XCTAssertEqual(expected.burst, 0.4, accuracy: 1e-9)
        XCTAssertEqual(StatsQueries.fingerprintStats(context: rolled, from: from, to: to).profile, expected)
    }

    func testHistoricalWindowExcludesOutsideDataAndAllowsZeroNightShare() throws {
        let ctx = try context()
        seed(ctx, at: localDate(2020, 1, 10, hour: 12), total: 10, peak: 300)
        seed(ctx, at: localDate(2020, 2, 1), total: 100, peak: 1200)
        try ctx.save()
        let result = StatsQueries.fingerprintStats(context: ctx, from: localDate(2020, 1, 1),
                                                   to: localDate(2020, 2, 1))
        XCTAssertEqual(result.category.total, 10)
        XCTAssertEqual(result.profile.nightOwl, 0)
        XCTAssertEqual(result.profile.burst, 0.4, accuracy: 1e-9)
    }

    func testEmptyAndFutureOnlyDataProduceEmptyProfile() throws {
        let ctx = try context()
        XCTAssertEqual(StatsQueries.fingerprintStats(context: ctx, from: .distantPast,
                                                     to: .distantFuture).profile, RadarProfile())
        seed(ctx, at: day(offset: 2), total: 10, peak: 300)
        try ctx.save()
        XCTAssertEqual(StatsQueries.fingerprintStats(context: ctx, from: .distantPast,
                                                     to: .distantFuture).profile, RadarProfile())
    }

    func testEnumerationIncludesEveryBatchAndDeviceAtTheSameTimestamp() throws {
        let ctx = try context()
        let date = localDate(2020, 1, 10, hour: 23)
        ctx.insert(DailySummary(day: Calendar.current.startOfDay(for: date), total: 20_050,
                                letters: 20_050, peakKPM: 300))
        for i in 0..<2_005 {
            ctx.insert(KeystrokeBucket(deviceKey: "device-\(i)", timestamp: date, total: 10,
                                      backspaces: 0, modifiers: 0, letters: 10,
                                      digits: 0, space: 0, other: 0))
        }
        // A final daytime row makes skipped/duplicated batches observable in the ratio.
        ctx.insert(DailySummary(day: localDate(2020, 1, 11), total: 60_150, peakKPM: 300))
        ctx.insert(KeystrokeBucket(deviceKey: "daytime", timestamp: localDate(2020, 1, 11, hour: 12),
                                  total: 60_150, backspaces: 0, modifiers: 0, letters: 60_150,
                                  digits: 0, space: 0, other: 0, activeSlots: 6_015))
        try ctx.save()
        let profile = StatsQueries.fingerprintStats(context: ctx, from: .distantPast, to: .distantFuture).profile
        XCTAssertEqual(profile.nightOwl, 0.25 / 0.35, accuracy: 1e-9)
        XCTAssertEqual(profile.burst, 0.4, accuracy: 1e-9)
    }

    func testSavedAndInMemoryFingerprintsMatchAcrossLedgerAndLegacyWindows() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let saved = ModelContext(try TestDB.currentFileContainer(url: directory.appendingPathComponent("test.store")))
        let memory = try context()
        let zone = TimeContext(timeZoneIdentifier: "Asia/Kathmandu")
        let label = LocalDay(year: 2020, month: 1, day: 2)
        let start = label.labelDate
        let end = start.addingTimeInterval(86400)
        let assignment = DayAssignment(dayID: UUID(), sequence: 2, label: label, context: zone)
        let change = StatisticalDayChange(assignment: assignment, openedAt: start, endedAt: end, continuity: .confirmed)
        for context in [saved, memory] {
            context.insert(TimeContextRecord(zone))
            context.insert(DailySummary(day: start, total: 100, letters: 100, peakKPM: 300))
            context.insert(KeyPressCount(deviceKey: "keyboard", day: start, usagePage: 0x07, usage: 0x04, count: 9))
            context.insert(ModifierComboRecord(day: start, deviceKey: "keyboard", modifiers: "⌘", baseKey: "C", count: 2))
            for (hour, count, assigned) in [(0, 2, true), (1, 8, true), (24, 30, true), (16, 60, false)] {
                let bucket = KeystrokeBucket(deviceKey: "keyboard", timestamp: start.addingTimeInterval(Double(hour * 3600)),
                                             total: count, backspaces: 0, modifiers: 0, letters: count,
                                             digits: 0, space: 0, other: 0, activeSlots: 3)
                if assigned {
                    bucket.dayID = assignment.dayID
                    bucket.daySequence = assignment.sequence
                    bucket.contextID = zone.id
                }
                context.insert(bucket)
            }
            try context.save()
        }
        for hasLedger in [false, true] {
            if hasLedger {
                for context in [saved, memory] {
                    context.insert(StatisticalDayRecord(change: change))
                    try context.save()
                }
            }
            for (from, to) in [(start, end), (.distantPast, .distantFuture)] {
                let expected = StatsQueries.fingerprintStats(context: memory, from: from, to: to)
                XCTAssertEqual(StatsQueries.fingerprintStats(context: saved, from: from, to: to), expected)
            }
        }
    }

    /// Opt-in runtime query on a SQLite backup, never the live store.
    /// TEST_RUNNER_RUAKEY_FINGERPRINT_DIAG=1 TEST_RUNNER_RUAKEY_FINGERPRINT_STORE=/tmp/.../snapshot.store xcodebuild ... test
    func testDiagnosticSnapshotProfile() throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_FINGERPRINT_DIAG", storeVariable: "RUAKEY_FINGERPRINT_STORE")
        let container = try TestDB.currentFileContainer(url: fixture.storeURL)
        let ctx = ModelContext(container)
        let start = Date.now
        let stats = StatsQueries.fingerprintStats(context: ctx, from: .distantPast, to: .distantFuture)
        print("[fingerprint-snapshot] elapsed=\(Date.now.timeIntervalSince(start)) total=\(stats.category.total) profile=\(stats.profile)")
        XCTAssertGreaterThan(stats.category.total, 0)
        XCTAssertTrue(stats.profile.nightOwl.isFinite)
        XCTAssertTrue(stats.profile.burst.isFinite)
    }
}
