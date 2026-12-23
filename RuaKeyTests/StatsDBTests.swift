import XCTest
import SwiftData
@testable import RuaKey

/// 查询层:自建 in-memory 容器,StatsQueries 无隔离、同步调用。
/// 注意几张表有 `@Attribute(.unique)`(DailySummary.day 等),seed 一律用不同的天 + 显式 save。
final class StatsDBTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        ModelContext(try TestDB.container())
    }

    // MARK: - dailyHistory / range totals

    func testDailyHistoryZeroFillsAndAligns() throws {
        let ctx = try makeContext()
        ctx.insert(DailySummary(day: day(offset: -2), total: 100))
        ctx.insert(DailySummary(day: day(offset: 0), total: 50))
        try ctx.save()

        let history = StatsQueries.dailyHistory(context: ctx, days: 4, endingAt: day(offset: 0))
        XCTAssertEqual(history.count, 4)
        XCTAssertEqual(history.map(\.count), [0, 100, 0, 50])
        XCTAssertEqual(history.last?.day, day(offset: 0))
        XCTAssertEqual(history.first?.day, day(offset: -3))
    }

    func testSummaryRangeTotalHalfOpen() throws {
        let ctx = try makeContext()
        ctx.insert(DailySummary(day: day(offset: -3), total: 1))
        ctx.insert(DailySummary(day: day(offset: -2), total: 2))
        ctx.insert(DailySummary(day: day(offset: -1), total: 4))
        ctx.insert(DailySummary(day: day(offset: 0), total: 8))
        try ctx.save()
        // [from, to) 半开:day(0) 不含
        XCTAssertEqual(StatsQueries.summaryRangeTotal(context: ctx, from: day(offset: -2), to: day(offset: 0)), 6)
    }

    func testRange7dTotal() throws {
        let ctx = try makeContext()
        ctx.insert(DailySummary(day: day(offset: -7), total: 999))   // 窗外
        ctx.insert(DailySummary(day: day(offset: -6), total: 10))    // 窗口首日
        ctx.insert(DailySummary(day: day(offset: 0), total: 5))      // 今天含在内
        try ctx.save()
        XCTAssertEqual(StatsQueries.range7dTotal(context: ctx, endingAt: day(offset: 0)), 15)
    }

    // MARK: - peakKPMHistory

    func testPeakKPMHistoryZeroFills() throws {
        let ctx = try makeContext()
        ctx.insert(DailySummary(day: day(offset: -3), total: 100, peakKPM: 200))
        ctx.insert(DailySummary(day: day(offset: 0), total: 50, peakKPM: 100))
        try ctx.save()
        let history = StatsQueries.peakKPMHistory(context: ctx, days: 4, endingAt: day(offset: 0))
        XCTAssertEqual(history.map(\.count), [200, 0, 0, 100])
        XCTAssertEqual(history.last?.day, day(offset: 0))
    }

    // MARK: - deleteRates / bestDeleteRateRecord

    func testDeleteRatesSkipsEmptyDaysAndFollowsMode() throws {
        let ctx = try makeContext()
        ctx.insert(DailySummary(day: day(offset: -2), total: 100, backspaces: 10, forwardDeletes: 5))
        ctx.insert(DailySummary(day: day(offset: -1), total: 0))   // total=0 排除
        ctx.insert(DailySummary(day: day(offset: 0), total: 200, backspaces: 30, forwardDeletes: 10))
        try ctx.save()

        let backOnly = StatsQueries.deleteRates(context: ctx, days: 3, endingAt: day(offset: 0), mode: .backspaceOnly)
        XCTAssertEqual(backOnly.sorted(), [0.10, 0.15])   // fetch 顺序不保证,排序后比
        let allDel = StatsQueries.deleteRates(context: ctx, days: 3, endingAt: day(offset: 0), mode: .allDeletes)
        XCTAssertEqual(allDel.sorted(), [0.15, 0.20])
    }

    func testBestDeleteRateRecordMinTotalAndTies() throws {
        let ctx = try makeContext()
        ctx.insert(DailySummary(day: day(offset: -3), total: 400, backspaces: 0))      // < minTotal(500) 排除
        ctx.insert(DailySummary(day: day(offset: -2), total: 1000, backspaces: 50))    // 0.05,最早
        ctx.insert(DailySummary(day: day(offset: -1), total: 1000, backspaces: 50))    // 0.05,并列
        ctx.insert(DailySummary(day: day(offset: 0), total: 1000, backspaces: 100))    // 0.10
        try ctx.save()

        let best = StatsQueries.bestDeleteRateRecord(context: ctx, mode: .backspaceOnly)
        XCTAssertEqual(best?.rate ?? -1, 0.05, accuracy: 1e-9)
        XCTAssertEqual(best?.day, day(offset: -2))   // 并列取最早
    }

    // MARK: - appSharesRange

    func testAppSharesRangeMergesAndSorts() throws {
        let ctx = try makeContext()
        ctx.insert(AppDailySummary(day: day(offset: -1), bundleID: "com.x", displayName: "X",
                                   keystrokes: 100, leftClicks: 10, foregroundSeconds: 60))
        ctx.insert(AppDailySummary(day: day(offset: 0), bundleID: "com.x", displayName: "",   // 空名不覆盖
                                   keystrokes: 50, leftClicks: 5, foregroundSeconds: 30))
        ctx.insert(AppDailySummary(day: day(offset: 0), bundleID: "com.y", displayName: "Y", keystrokes: 500))
        try ctx.save()

        let shares = StatsQueries.appSharesRange(context: ctx, from: day(offset: -1), to: day(offset: 1))
        XCTAssertEqual(shares.count, 2)
        XCTAssertEqual(shares[0].bundleID, "com.y")   // keystrokes 降序
        XCTAssertEqual(shares[1].bundleID, "com.x")
        XCTAssertEqual(shares[1].keystrokes, 150)
        XCTAssertEqual(shares[1].leftClicks, 15)
        XCTAssertEqual(shares[1].foregroundSeconds, 90)
        XCTAssertEqual(shares[1].displayName, "X")
    }

    // MARK: - keyHeatmapRange

    func testKeyHeatmapRangeAggregatesAcrossDevicesAndDays() throws {
        let ctx = try makeContext()
        ctx.insert(KeyPressCount(deviceKey: "d1", day: day(offset: -1), usagePage: 0x07, usage: 0x04, count: 3))
        ctx.insert(KeyPressCount(deviceKey: "d2", day: day(offset: 0), usagePage: 0x07, usage: 0x04, count: 4))
        ctx.insert(KeyPressCount(deviceKey: "d1", day: day(offset: 0), usagePage: 0x07, usage: 0x05, count: 2))
        try ctx.save()

        let heat = StatsQueries.keyHeatmapRange(context: ctx, from: day(offset: -1), to: day(offset: 1))
        XCTAssertEqual(heat.count, 2)
        XCTAssertEqual(heat[0].usage, 0x04)   // count 降序
        XCTAssertEqual(heat[0].count, 7)      // 跨设备跨天合并
        XCTAssertEqual(heat[1].usage, 0x05)
        XCTAssertEqual(heat[1].count, 2)
    }

    // MARK: - mouseTotalsRange / activityTotalsRange

    func testMouseTotalsRange() throws {
        let ctx = try makeContext()
        ctx.insert(MouseDailySummary(day: day(offset: -1), leftClicks: 10, rightClicks: 2, middleClicks: 1, scrollLines: 100))
        ctx.insert(MouseDailySummary(day: day(offset: 0), leftClicks: 5, rightClicks: 3, middleClicks: 0, scrollLines: 50))
        ctx.insert(MouseDailySummary(day: day(offset: -5), leftClicks: 99))   // 窗外
        try ctx.save()

        let totals = StatsQueries.mouseTotalsRange(context: ctx, from: day(offset: -1), to: day(offset: 1))
        XCTAssertEqual(totals.leftClicks, 15)
        XCTAssertEqual(totals.rightClicks, 5)
        XCTAssertEqual(totals.middleClicks, 1)
        XCTAssertEqual(totals.scrolls, 150)
        XCTAssertEqual(totals.totalClicks, 21)
    }

    func testActivityTotalsRange() throws {
        let ctx = try makeContext()
        ctx.insert(ActivityBucket(day: day(offset: -1), activeSeconds: 100, idleSeconds: 50))
        ctx.insert(ActivityBucket(day: day(offset: 0), activeSeconds: 200, idleSeconds: 25))
        ctx.insert(ActivityBucket(day: day(offset: -3), activeSeconds: 999))   // 窗外
        try ctx.save()

        let totals = StatsQueries.activityTotalsRange(context: ctx, from: day(offset: -1), to: day(offset: 1))
        XCTAssertEqual(totals.activeSeconds, 300)
        XCTAssertEqual(totals.idleSeconds, 75)
    }

    // MARK: - hourlyTotalsRange / punchcard

    func testScreenRankingUsesSavedAndPendingCounts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try TestDB.currentFileContainer(url: directory.appendingPathComponent("test.store"))
        let context = ModelContext(container)
        context.autosaveEnabled = false
        defer { context.rollback() }
        for (key, count) in [("A", 3), ("B", 6), ("A", 4), ("", 50)] {
            context.insert(MouseClickCell(day: .now, displayKey: key, gridX: 1, gridY: 2, button: 0, count: count))
        }
        try context.save()
        let saved = StatsQueries.screenClickTotals(context: context, limit: 1)
        XCTAssertEqual(saved.map(\.key), ["A"])
        XCTAssertEqual(saved.map(\.clicks), [7])
        context.insert(MouseClickCell(day: .now, displayKey: "B", gridX: 2, gridY: 1, button: 1, count: 5))
        let pending = StatsQueries.screenClickTotals(context: context)
        XCTAssertEqual(pending.map(\.key), ["B", "A"])
        XCTAssertEqual(pending.map(\.clicks), [11, 7])
    }

    func testLifetimePunchcardPreservesRecordedHoursAndUnsavedRows() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try TestDB.currentFileContainer(url: directory.appendingPathComponent("test.store"))
        let context = ModelContext(container)
        context.autosaveEnabled = false
        defer { context.rollback() }
        let label = LocalDay(year: 2026, month: 11, day: 3)
        let zone = TimeContext(timeZoneIdentifier: "America/New_York")
        let assignment = DayAssignment(dayID: UUID(), sequence: 1, label: label, context: zone)
        context.insert(TimeContextRecord(zone))
        context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: label.labelDate,
                                                         endedAt: nil, continuity: .confirmed)))
        // 01:30 occurs twice when New York leaves DST. Use a separately assigned weekday.
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T05:30:00Z"))
        for time in [first, first.addingTimeInterval(3600)] {
            let bucket = makeBucket(t: time, total: 3)
            bucket.contextID = zone.id
            bucket.dayID = assignment.dayID
            bucket.daySequence = assignment.sequence
            context.insert(bucket)
        }
        context.insert(makeBucket(t: first, total: 5))
        try context.save()
        let saved = StatsQueries.punchcard(context: context, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(saved, StatsQueries.modelPunchcard(context: context, from: .distantPast, to: .distantFuture))
        XCTAssertGreaterThanOrEqual(saved[2][1], 6)
        XCTAssertEqual(saved.flatMap { $0 }.reduce(0, +), 11)

        context.insert(makeBucket(t: first.addingTimeInterval(7200), total: 7))
        let pending = StatsQueries.punchcard(context: context, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(pending.flatMap { $0 }.reduce(0, +), 18)
    }

    func testLifetimePunchcardMatchesModelQueryOnStoreCopy() throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_PERF_DIAG", storeVariable: "RUAKEY_PERF_STORE")
        let container = try TestDB.currentFileContainer(url: fixture.storeURL)
        let clock = ContinuousClock()
        for _ in 0..<3 {
            let referenceContext = ModelContext(container)
            let referenceStart = clock.now
            let expected = StatsQueries.modelPunchcard(context: referenceContext, from: .distantPast, to: .distantFuture)
            let referenceTime = referenceStart.duration(to: clock.now)
            let context = ModelContext(container)
            let start = clock.now
            let actual = StatsQueries.punchcard(context: context, from: .distantPast, to: .distantFuture)
            let elapsed = start.duration(to: clock.now)
            XCTAssertEqual(actual, expected)
            print("[rhythm-benchmark] model=\(referenceTime) streaming=\(elapsed)")
        }
    }

    func testHourlyTotalsRangeAndPunchcard() throws {
        let ctx = try makeContext()
        let cal = Calendar.current
        let t9 = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day(offset: 0))!
        let t14 = cal.date(bySettingHour: 14, minute: 30, second: 0, of: day(offset: 0))!
        ctx.insert(makeBucket(t: t9, total: 7, letters: 7))
        ctx.insert(makeBucket(t: t14, total: 5, letters: 5))
        try ctx.save()

        let hourly = StatsQueries.hourlyTotalsRange(context: ctx, from: day(offset: 0), to: day(offset: 1))
        XCTAssertEqual(hourly.count, 24)
        XCTAssertEqual(hourly[9], 7)
        XCTAssertEqual(hourly[14], 5)
        XCTAssertEqual(hourly.reduce(0, +), 12)

        let grid = StatsQueries.punchcard(context: ctx, from: day(offset: 0), to: day(offset: 1))
        let wd = cal.component(.weekday, from: t9) - 1   // 0 = Sunday
        XCTAssertEqual(grid[wd][9], 7)
        XCTAssertEqual(grid[wd][14], 5)
        XCTAssertEqual(grid.flatMap { $0 }.reduce(0, +), 12)
    }

    // MARK: - deviceTypingProfilesRange

    func testDeviceQueriesCanonicalizeIdentityMembersAndEmptySnapshotRestoresRawRows() throws {
        let ctx = try makeContext()
        ctx.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "a", total: 100))
        ctx.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "b", total: 50))
        try ctx.save()

        let keyboards = [
            KeyboardRecord(deviceKey: "a", displayName: "A", transport: "usb", vendorID: 1, productID: 1),
            KeyboardRecord(deviceKey: "b", displayName: "B", transport: "bluetooth", vendorID: 2, productID: 2),
        ]
        let devices = [
            "a": makeDeviceMetadata(key: "a", name: "A", transport: "usb"),
            "b": makeDeviceMetadata(key: "b", name: "B", transport: "bluetooth"),
        ]
        let snapshot = makeIdentitySnapshot(
            id: "i1", name: "Desk", members: ["a", "b"], devices: devices
        )

        let breakdown = StatsQueries.deviceBreakdownRange(
            context: ctx, from: day(offset: 0), to: day(offset: 1),
            keyboards: keyboards, identitySnapshot: snapshot
        )
        XCTAssertEqual(breakdown.map(\.id), ["identity:i1"])
        XCTAssertEqual(breakdown.first?.displayName, "Desk")
        XCTAssertEqual(breakdown.first?.transport, "multiple")
        XCTAssertEqual(breakdown.first?.keystrokes, 150)

        let history = StatsQueries.dailyHistoryByDevice(
            context: ctx, days: 1, endingAt: day(offset: 0), identitySnapshot: snapshot
        )
        XCTAssertEqual(history.keys.sorted(), ["identity:i1"])
        XCTAssertEqual(history["identity:i1"]?.map(\.count), [150])

        let top = StatsQueries.topKeyboard(
            context: ctx, keyboards: keyboards, identitySnapshot: snapshot
        )
        XCTAssertEqual(top, TopKeyboardRecord(name: "Desk", total: 150, transport: "multiple"))
        XCTAssertEqual(
            StatsQueries.topKeyboards(
                context: ctx, keyboards: keyboards, limit: 10, identitySnapshot: snapshot
            ),
            [TopKeyboardRecord(name: "Desk", total: 150, transport: "multiple")]
        )

        let rawBreakdown = StatsQueries.deviceBreakdownRange(
            context: ctx, from: day(offset: 0), to: day(offset: 1),
            keyboards: keyboards, identitySnapshot: .empty
        )
        XCTAssertEqual(Set(rawBreakdown.map(\.id)), Set(["a", "b"]))
        let rawHistory = StatsQueries.dailyHistoryByDevice(
            context: ctx, days: 1, endingAt: day(offset: 0), identitySnapshot: .empty
        )
        XCTAssertEqual(Set(rawHistory.keys), Set(["a", "b"]))
        XCTAssertEqual(StatsQueries.rawDeviceLifetimeTotals(context: ctx), ["a": 100, "b": 50])
    }

    func testLifetimeTypingProfilesOnStoreCopy() throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_PERF_DIAG", storeVariable: "RUAKEY_PERF_STORE")
        let container = try TestDB.currentFileContainer(url: fixture.storeURL)
        let clock = ContinuousClock()
        let reference = ModelContext(container)
        let rows = TimeQueryContext.rows(KeystrokeBucket.self, context: reference, from: .distantPast, to: .distantFuture)
        let stored = try reference.fetch(FetchDescriptor<DeviceDailySummary>())
        let forwardKeys = try reference.fetch(FetchDescriptor<KeyPressCount>(predicate: #Predicate {
            $0.usagePage == 7 && $0.usage == 76
        }))
        var expected: [String: DeviceTypingProfile] = [:]
        for (key, buckets) in Dictionary(grouping: rows, by: \.deviceKey) {
            let total = buckets.reduce(0) { $0 + $1.total }
            let active = buckets.reduce(0) { $0 + ($1.total > 0 ? $1.activeSlots : 0) }
            let avg = active > 0 ? Int((Double(total) / (Double(active) * EventAggregator.bucketSeconds) * 60).rounded()) : 0
            let peak = StatsQueries.liveCaliberSeries(buckets: buckets).lazy.map(\.kpm).max() ?? 0
            let storedPeak = stored.filter { $0.deviceKey == key }.map(\.peakKPM).max() ?? 0
            let deletes = buckets.reduce(0) { $0 + $1.backspaces } +
                forwardKeys.filter { $0.deviceKey == key }.reduce(0) { $0 + $1.count }
            expected[key] = DeviceTypingProfile(id: key, avgKPM: avg, peakKPM: max(peak, storedPeak, avg),
                deleteRate: total > 0 ? Double(deletes) / Double(total) : 0, total: total)
        }
        for _ in 0..<3 {
            let context = ModelContext(container)
            let start = clock.now
            let profiles = StatsQueries.deviceTypingProfilesRange(context: context, from: .distantPast, to: .distantFuture,
                deleteMode: .allDeletes, identitySnapshot: .empty)
            print("[keyboard-benchmark] \(start.duration(to: clock.now))")
            XCTAssertEqual(expected, profiles)
        }
    }

    func testSavedDeviceProfilesMergeSimultaneousPeaksAndExcludeCoarseSamples() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try TestDB.currentFileContainer(url: directory.appendingPathComponent("test.store"))
        let context = ModelContext(container)
        let zone = TimeContext(timeZoneIdentifier: "GMT")
        let label = LocalDay(year: 2026, month: 10, day: 5)
        let assignment = DayAssignment(dayID: UUID(), sequence: 1, label: label, context: zone)
        context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: label.labelDate,
                                                         endedAt: nil, continuity: .confirmed)))
        let time = label.labelDate
        let a = makeBucket(device: "a", t: time, total: 16, backspaces: 1)
        a.dayID = assignment.dayID
        a.daySequence = assignment.sequence
        let b = makeBucket(device: "b", t: time, total: 14)
        let coarse = makeBucket(device: "a", t: time.addingTimeInterval(3600), total: 600, backspaces: 4)
        coarse.resolutionSeconds = 3600
        coarse.activeSlots = 100
        for bucket in [a, b, coarse] { context.insert(bucket) }
        context.insert(KeyPressCount(deviceKey: "b", day: time, usagePage: 0x07, usage: 0x4C, count: 3))
        try context.save()
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a", "b"])
        let expectedPeak = try XCTUnwrap(StatsQueries.liveCaliberSeries(timedTotals: [(time, 30)]).first?.kpm)
        for mode in [DeleteRateMode.allDeletes, .backspaceOnly] {
            let profiles = StatsQueries.deviceTypingProfilesRange(context: context, from: .distantPast, to: .distantFuture,
                deleteMode: mode, identitySnapshot: snapshot)
            let profile = try XCTUnwrap(profiles["identity:i1"])
            XCTAssertEqual(profiles.count, 1)
            XCTAssertEqual(profile.total, 630)
            XCTAssertEqual(profile.avgKPM, 74)
            XCTAssertEqual(profile.peakKPM, expectedPeak)
            XCTAssertEqual(profile.deleteRate, Double(mode == .allDeletes ? 8 : 5) / 630)
        }
    }

    func testDeviceTypingProfilesRange() throws {
        let ctx = try makeContext()
        let cal = Calendar.current
        let t0 = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day(offset: 0))!
        // d1:两个连续活跃桶 10+10,退格共 2
        ctx.insert(makeBucket(device: "d1", t: t0, total: 10, backspaces: 1, letters: 9))
        ctx.insert(makeBucket(device: "d1", t: t0.addingTimeInterval(5), total: 10, backspaces: 1, letters: 9))
        // d2:同样的桶,但无存储峰值、无 ⌦
        ctx.insert(makeBucket(device: "d2", t: t0, total: 10, backspaces: 1, letters: 9))
        ctx.insert(makeBucket(device: "d2", t: t0.addingTimeInterval(5), total: 10, backspaces: 1, letters: 9))
        // d1 的当天精确峰值(live gauge 实测)> 桶重建 → PEAK 用存值
        ctx.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "d1", total: 20, peakKPM: 400))
        // d1 的 forward-delete(⌦)按天计数
        ctx.insert(KeyPressCount(deviceKey: "d1", day: day(offset: 0), usagePage: 0x07, usage: 0x4C, count: 3))
        try ctx.save()

        let all = StatsQueries.deviceTypingProfilesRange(
            context: ctx, from: day(offset: 0), to: day(offset: 1),
            deleteMode: .allDeletes, identitySnapshot: .empty)
        let d1 = try XCTUnwrap(all["d1"])
        XCTAssertEqual(d1.avgKPM, 120)          // 20 / (2×5s) × 60
        XCTAssertEqual(d1.peakKPM, 400)         // 存值赢过桶重建(120)
        XCTAssertEqual(d1.total, 20)
        XCTAssertEqual(d1.deleteRate, 5.0 / 20.0, accuracy: 1e-9)   // (2 ⌫ + 3 ⌦) / 20

        let d2 = try XCTUnwrap(all["d2"])
        XCTAssertEqual(d2.peakKPM, 120)         // 无存值 → max(重建, avg)
        XCTAssertEqual(d2.deleteRate, 2.0 / 20.0, accuracy: 1e-9)

        let backOnly = StatsQueries.deviceTypingProfilesRange(
            context: ctx, from: day(offset: 0), to: day(offset: 1),
            deleteMode: .backspaceOnly, identitySnapshot: .empty)
        XCTAssertEqual(try XCTUnwrap(backOnly["d1"]).deleteRate, 2.0 / 20.0, accuracy: 1e-9)
    }

    func testDeviceTypingProfileMergesIdentityTotalsSlotsDeletesAndStoredPeak() throws {
        let ctx = try makeContext()
        let t0 = Calendar.current.date(
            bySettingHour: 9, minute: 0, second: 0, of: day(offset: 0)
        )!
        let a = makeBucket(device: "a", t: t0, total: 10, backspaces: 1, letters: 9)
        let b = KeystrokeBucket(
            deviceKey: "b", timestamp: t0, total: 20, backspaces: 4,
            modifiers: 0, letters: 16, digits: 0, space: 0, other: 0,
            activeSlots: 2
        )
        ctx.insert(a)
        ctx.insert(b)
        ctx.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "a", total: 10, peakKPM: 250))
        ctx.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "b", total: 20, peakKPM: 400))
        ctx.insert(KeyPressCount(deviceKey: "a", day: day(offset: 0), usagePage: 0x07, usage: 0x4C, count: 2))
        ctx.insert(KeyPressCount(deviceKey: "b", day: day(offset: 0), usagePage: 0x07, usage: 0x4C, count: 3))
        try ctx.save()
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a", "b"])

        let profiles = StatsQueries.deviceTypingProfilesRange(
            context: ctx, from: day(offset: 0), to: day(offset: 1),
            deleteMode: .allDeletes, identitySnapshot: snapshot
        )

        XCTAssertEqual(profiles.keys.sorted(), ["identity:i1"])
        let profile = try XCTUnwrap(profiles["identity:i1"])
        XCTAssertEqual(profile.id, "identity:i1")
        XCTAssertEqual(profile.total, 30)
        XCTAssertEqual(profile.avgKPM, 120) // 30 / ((1 + 2) × 5s) × 60
        XCTAssertEqual(profile.deleteRate, 10.0 / 30.0, accuracy: 1e-9)
        XCTAssertEqual(profile.peakKPM, 400)
    }

    func testDeviceTypingProfileRebuildsPeakFromCombinedMemberBuckets() throws {
        let ctx = try makeContext()
        let t0 = Calendar.current.date(
            bySettingHour: 9, minute: 0, second: 0, of: day(offset: 0)
        )!
        ctx.insert(makeBucket(device: "a", t: t0, total: 10))
        ctx.insert(makeBucket(device: "b", t: t0, total: 20))
        try ctx.save()
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a", "b"])

        let profiles = StatsQueries.deviceTypingProfilesRange(
            context: ctx, from: day(offset: 0), to: day(offset: 1),
            deleteMode: .backspaceOnly, identitySnapshot: snapshot
        )

        let profile = try XCTUnwrap(profiles["identity:i1"])
        XCTAssertEqual(profile.avgKPM, 180)
        XCTAssertEqual(profile.peakKPM, 350) // combined raw 360 KPM through one 5s attack step
    }

    // MARK: - topKeyboard / topApps

    func testTopKeyboardSumsAcrossDays() throws {
        let ctx = try makeContext()
        ctx.insert(DeviceDailySummary(day: day(offset: -1), deviceKey: "kb1", total: 100))
        ctx.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "kb1", total: 50))
        ctx.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "kb2", total: 120))
        try ctx.save()

        let kb = KeyboardRecord(deviceKey: "kb1", displayName: "Magic", transport: "bluetooth", vendorID: 1, productID: 2)
        let top = StatsQueries.topKeyboard(
            context: ctx, keyboards: [kb], identitySnapshot: .empty
        )
        XCTAssertEqual(top?.name, "Magic")
        XCTAssertEqual(top?.total, 150)   // 跨天求和 150 > 120
        XCTAssertEqual(top?.transport, "bluetooth")
    }

    func testTopAppsExcludesLoginwindow() throws {
        let ctx = try makeContext()
        ctx.insert(AppDailySummary(day: day(offset: -1), bundleID: "com.a", displayName: "A", keystrokes: 100))
        ctx.insert(AppDailySummary(day: day(offset: 0), bundleID: "com.a", displayName: "A", keystrokes: 50))
        ctx.insert(AppDailySummary(day: day(offset: 0), bundleID: "com.apple.loginwindow", displayName: "loginwindow", keystrokes: 999))
        ctx.insert(AppDailySummary(day: day(offset: 0), bundleID: "com.b", displayName: "B", keystrokes: 30))
        try ctx.save()

        let apps = StatsQueries.topApps(context: ctx)
        XCTAssertEqual(apps.map(\.bundleID), ["com.a", "com.b"])   // loginwindow 剔除
        XCTAssertEqual(apps[0].keystrokes, 150)
    }

    // MARK: - periodRecords

    func testPeriodRecordsMergesSameISOWeek() throws {
        let ctx = try makeContext()
        // 2026-06-30(周二)与 2026-07-01(周三)同属周一 2026-06-29 起始的一周,但跨月
        ctx.insert(DailySummary(day: localDate(2026, 6, 30), total: 100))
        ctx.insert(DailySummary(day: localDate(2026, 7, 1), total: 50))
        try ctx.save()

        var cal = Calendar.current
        cal.firstWeekday = 2   // periodRecords 的周口径:周一起始
        let weekStart = cal.dateInterval(of: .weekOfYear, for: localDate(2026, 6, 30))!.start

        let records = StatsQueries.periodRecords(context: ctx)
        XCTAssertEqual(records.weeks.count, 1)
        XCTAssertEqual(records.weeks[0].day, weekStart)
        XCTAssertEqual(records.weeks[0].count, 150)
        XCTAssertEqual(records.months.map(\.count).sorted(), [50, 100])   // 6 月 / 7 月各一
        XCTAssertEqual(records.years.count, 1)
        XCTAssertEqual(records.years[0].count, 150)
    }
}
