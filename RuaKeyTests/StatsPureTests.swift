import XCTest
@testable import RuaKey

/// 纯函数层:不建容器,@Model 直接构造(未插入 context)。
final class StatsPureTests: XCTestCase {

    // MARK: - dailyTotals

    func testDailyTotalsSumsCategories() {
        let t = day(offset: 0)
        let buckets = [
            makeBucket(t: t, total: 10, backspaces: 1, modifiers: 2, letters: 4, digits: 1, space: 1, other: 1),
            makeBucket(t: t.addingTimeInterval(5), total: 6, backspaces: 2, modifiers: 0, letters: 3, digits: 0, space: 1, other: 0),
        ]
        let totals = StatsQueries.dailyTotals(buckets: buckets)
        XCTAssertEqual(totals.total, 16)
        XCTAssertEqual(totals.backspaces, 3)
        XCTAssertEqual(totals.modifiers, 2)
        XCTAssertEqual(totals.letters, 7)
        XCTAssertEqual(totals.digits, 1)
        XCTAssertEqual(totals.space, 2)
        XCTAssertEqual(totals.other, 1)
        XCTAssertEqual(totals.effective, 11)   // total - backspaces - modifiers
    }

    func testDailyTotalsEmpty() {
        XCTAssertEqual(StatsQueries.dailyTotals(buckets: []), DailyTotals())
    }

    // MARK: - breakdown

    func testBreakdownSharesAndFallbackName() {
        let t = day(offset: 0)
        let buckets = [
            makeBucket(device: "a", t: t, total: 10),
            makeBucket(device: "a", t: t.addingTimeInterval(5), total: 20),
            makeBucket(device: "b", t: t, total: 10),
        ]
        let kb = KeyboardRecord(deviceKey: "a", displayName: "Alpha", transport: "usb", vendorID: 1, productID: 2)
        let out = StatsQueries.breakdown(
            buckets: buckets, keyboards: [kb], identitySnapshot: .empty
        )
        XCTAssertEqual(out.count, 2)
        // 降序
        XCTAssertEqual(out[0].id, "a")
        XCTAssertEqual(out[0].keystrokes, 30)
        XCTAssertEqual(out[0].displayName, "Alpha")
        XCTAssertEqual(out[0].transport, "usb")
        XCTAssertEqual(out[0].share, 0.75, accuracy: 1e-9)
        // 无记录设备回退 deviceKey 当名字
        XCTAssertEqual(out[1].id, "b")
        XCTAssertEqual(out[1].displayName, "b")
        XCTAssertEqual(out[1].transport, "unknown")
        // share 总和 = 1
        XCTAssertEqual(out.reduce(0) { $0 + $1.share }, 1.0, accuracy: 1e-9)
    }

    func testBreakdownMergesIdentityMembersBeforeCalculatingShares() {
        let t = day(offset: 0)
        let buckets = [
            makeBucket(device: "a", t: t, total: 100),
            makeBucket(device: "b", t: t, total: 50),
            makeBucket(device: "other", t: t, total: 50),
        ]
        let devices = [
            "a": makeDeviceMetadata(key: "a", name: "A", transport: "usb"),
            "b": makeDeviceMetadata(key: "b", name: "B", transport: "bluetooth"),
            "other": makeDeviceMetadata(key: "other", name: "Other", transport: "usb"),
        ]
        let snapshot = makeIdentitySnapshot(
            id: "i1", name: "Desk", members: ["a", "b"], devices: devices
        )

        let out = StatsQueries.breakdown(
            buckets: buckets, keyboards: [], identitySnapshot: snapshot
        )

        XCTAssertEqual(out.map(\.id), ["identity:i1", "other"])
        XCTAssertEqual(out[0].displayName, "Desk")
        XCTAssertEqual(out[0].transport, "multiple")
        XCTAssertEqual(out[0].keystrokes, 150)
        XCTAssertEqual(out[0].share, 0.75, accuracy: 1e-9)
        XCTAssertEqual(out[1].displayName, "Other")
        XCTAssertEqual(out[1].keystrokes, 50)
        XCTAssertEqual(out[1].share, 0.25, accuracy: 1e-9)
    }

    // MARK: - liveCaliberSeries

    func testLiveCaliberSeriesEmpty() {
        XCTAssertEqual(StatsQueries.liveCaliberSeries(timedTotals: []).count, 0)
        // 全 0 也视为空(byTime 只收 total > 0)
        XCTAssertEqual(StatsQueries.liveCaliberSeries(timedTotals: [(day(offset: 0), 0)]).count, 0)
    }

    func testLiveCaliberSeriesUniformTypingConvergesTo120() {
        // 连续 5s 桶各 10 键 → raw 恒 120 KPM,EMA 单调逼近、绝不越过
        let base = Date(timeIntervalSinceReferenceDate: 1_000_000)   // 5s 对齐
        let totals = (0..<20).map { (base.addingTimeInterval(Double($0) * 5), 10) }
        let series = StatsQueries.liveCaliberSeries(timedTotals: totals)
        XCTAssertEqual(series.count, 20)   // 无空段 → 每桶一点
        XCTAssertLessThanOrEqual(series.map(\.kpm).max() ?? 0, 120)
        XCTAssertGreaterThanOrEqual(series.last!.kpm, 117)   // 收敛到 120 的几 KPM 内
        // 单调不降
        for i in 1..<series.count {
            XCTAssertGreaterThanOrEqual(series[i].kpm, series[i - 1].kpm)
        }
    }

    func testLiveCaliberSeriesGapDecayStopsEarly() {
        // burst 后 1 小时空档(=720 个 5s 槽):EMA 衰到地板即停,不逐槽出点
        let base = Date(timeIntervalSinceReferenceDate: 2_000_000)
        let gapEnd = base.addingTimeInterval(3600)
        let series = StatsQueries.liveCaliberSeries(timedTotals: [(base, 50), (gapEnd, 50)])
        XCTAssertEqual(series.first?.id, base)
        XCTAssertEqual(series.last?.id, gapEnd)
        // 远小于 722(=2 活动桶 + 720 空槽);τ↓=7.9s,~13 步就衰完
        XCTAssertLessThanOrEqual(series.count, 30)
        // 衰减段(掐头去尾)单调不增(取整后尾部会平台在 1),且时间都贴着 burst、不深入空档
        let decay = Array(series.dropFirst().dropLast())
        XCTAssertFalse(decay.isEmpty)
        var prev = series.first!.kpm
        for p in decay {
            XCTAssertLessThanOrEqual(p.kpm, prev)
            XCTAssertLessThan(p.id.timeIntervalSince(base), 300)
            prev = p.kpm
        }
        XCTAssertLessThan(decay.first!.kpm, series.first!.kpm)   // 确在衰减
        XCTAssertLessThanOrEqual(decay.last!.kpm, 1)             // 衰到地板附近才停
        // 空档后从静止起步,末点又是高值
        XCTAssertGreaterThanOrEqual(series.last!.kpm, 500)
    }

    // MARK: - peakKPM

    func testPeakKPM() {
        let t = day(offset: 0)
        let series = [
            SpeedPoint(id: t, kpm: 80),
            SpeedPoint(id: t.addingTimeInterval(5), kpm: 210),
            SpeedPoint(id: t.addingTimeInterval(10), kpm: 40),
        ]
        XCTAssertEqual(StatsQueries.peakKPM(speedSeries: series), 210)
        XCTAssertEqual(StatsQueries.peakKPM(speedSeries: []), 0)
    }

    // MARK: - kpmActivitySeries

    func testKPMActivitySeriesEmpty() {
        XCTAssertEqual(StatsQueries.kpmActivitySeries(buckets: []), .empty)
    }

    func testKPMActivitySeriesSingleBucket() {
        let t = Date(timeIntervalSinceReferenceDate: 3_000_000)
        let series = StatsQueries.kpmActivitySeries(buckets: [makeBucket(t: t, total: 10)])
        XCTAssertEqual(series.activeKPM, 120)
        XCTAssertEqual(series.sustained.count, 1)
        XCTAssertEqual(series.sustained[0].t, t)
        XCTAssertEqual(series.sustained[0].sustained, 120)   // total × 12(单点滑窗原样返回)
    }

    func testActiveKPMKeepsShortPausesAndExcludesEntireLongPauses() {
        let t = day(offset: 0)
        func rate(pause: TimeInterval) -> Int {
            StatsQueries.kpmActivitySeries(buckets: [
                makeBucket(t: t.addingTimeInterval(5 + pause), total: 10),
                makeBucket(t: t, total: 10)
            ]).activeKPM
        }
        XCTAssertEqual(rate(pause: 0), 120)
        XCTAssertEqual(rate(pause: 5), 80)
        XCTAssertEqual(rate(pause: 10), 60)
        XCTAssertEqual(rate(pause: 15), 120)
        XCTAssertEqual(rate(pause: 3600), 120)
    }

    func testActiveKPMWeightsByTimeAndCombinesSimultaneousKeyboards() {
        let t = day(offset: 0)
        let series = StatsQueries.kpmActivitySeries(buckets: [
            makeBucket(device: "a", t: t, total: 5),
            makeBucket(device: "b", t: t, total: 5),
            makeBucket(t: t.addingTimeInterval(5), total: 10),
            makeBucket(t: t.addingTimeInterval(600), total: 1)
        ])
        XCTAssertEqual(series.activeKPM, 84) // 21 presses in 15 seconds
        XCTAssertEqual(series.sustained.count, 121) // Keep the idle gap on the chart.
    }

    func testKPMActivitySeriesBurstMatchesLiveCaliber() {
        let base = Date(timeIntervalSinceReferenceDate: 4_000_000)
        let buckets = [
            makeBucket(t: base, total: 8),
            makeBucket(t: base.addingTimeInterval(5), total: 12),
            makeBucket(t: base.addingTimeInterval(60), total: 5),
        ]
        let series = StatsQueries.kpmActivitySeries(buckets: buckets)
        XCTAssertEqual(series.burst, StatsQueries.liveCaliberSeries(buckets: buckets))
    }

    // MARK: - peakDay / activeStreak / avgNonEmpty

    func testPeakDayTiesTakeMostRecent() {
        let history = [
            DailyCount(day: day(offset: -2), count: 100),
            DailyCount(day: day(offset: -1), count: 100),
            DailyCount(day: day(offset: 0), count: 50),
        ]
        XCTAssertEqual(StatsQueries.peakDay(history: history)?.day, day(offset: -1))
    }

    func testPeakDayAllZeroIsNil() {
        let history = [
            DailyCount(day: day(offset: -1), count: 0),
            DailyCount(day: day(offset: 0), count: 0),
        ]
        XCTAssertNil(StatsQueries.peakDay(history: history))
        XCTAssertNil(StatsQueries.peakDay(history: []))
    }

    func testActiveStreakCountsBackwards() {
        let history = [
            DailyCount(day: day(offset: -4), count: 200),
            DailyCount(day: day(offset: -3), count: 150),
            DailyCount(day: day(offset: -2), count: 50),    // 断点
            DailyCount(day: day(offset: -1), count: 120),
            DailyCount(day: day(offset: 0), count: 130),
        ]
        XCTAssertEqual(StatsQueries.activeStreak(history: history, threshold: 100, endingAt: day(offset: 0)), 2)
        // endingAt 落在低于阈值那天 → 0
        XCTAssertEqual(StatsQueries.activeStreak(history: history, threshold: 100, endingAt: day(offset: -2)), 0)
        // endingAt 落在断点前 → 只数断点前的连续段
        XCTAssertEqual(StatsQueries.activeStreak(history: history, threshold: 100, endingAt: day(offset: -3)), 2)
    }

    func testAvgNonEmpty() {
        XCTAssertEqual(StatsQueries.avgNonEmpty([0, 10, 0, 20]), 15.0, accuracy: 1e-9)
        XCTAssertEqual(StatsQueries.avgNonEmpty([0, 0]), 0)
        XCTAssertEqual(StatsQueries.avgNonEmpty([]), 0)
    }

    // MARK: - DailyTotals delete 口径

    func testDeleteCountAndRateModes() {
        let t = DailyTotals(total: 100, backspaces: 10)
        XCTAssertEqual(t.deleteCount(forwardDeletes: 5, mode: .backspaceOnly), 10)
        XCTAssertEqual(t.deleteCount(forwardDeletes: 5, mode: .allDeletes), 15)
        XCTAssertEqual(t.deleteRate(forwardDeletes: 5, mode: .backspaceOnly), 0.10, accuracy: 1e-9)
        XCTAssertEqual(t.deleteRate(forwardDeletes: 5, mode: .allDeletes), 0.15, accuracy: 1e-9)
        // total = 0 → rate 0,不除零
        XCTAssertEqual(DailyTotals().deleteRate(forwardDeletes: 5, mode: .allDeletes), 0)
    }

    // MARK: - ViewRange.window

    func testViewRangeWindowDay() {
        let w = ViewRange.day.window(anchor: localDate(2026, 7, 1, hour: 15, minute: 30))
        XCTAssertEqual(w.start, localDate(2026, 7, 1))
        XCTAssertEqual(w.end, localDate(2026, 7, 2))
    }

    func testViewRangeWindowWeekStartsSunday() {
        // 2026-07-01 是周三;自然周强制周日起(firstWeekday = 1),不随 locale
        let w = ViewRange.week.window(anchor: localDate(2026, 7, 1))
        XCTAssertEqual(w.start, localDate(2026, 6, 28))
        XCTAssertEqual(Calendar.current.component(.weekday, from: w.start), 1)   // Sunday
        XCTAssertEqual(w.end, localDate(2026, 7, 5))   // 跨 7 天
    }

    func testViewRangeWindowBiweekEndsWithAnchorWeek() {
        let anchor = localDate(2026, 7, 1)
        let w = ViewRange.biweek.window(anchor: anchor)
        let week = ViewRange.week.window(anchor: anchor)
        XCTAssertEqual(w.end, week.end)                    // 与锚点自然周同尾
        XCTAssertEqual(w.start, localDate(2026, 6, 21))    // 前推一整周,共 14 天
        XCTAssertEqual(w.end.timeIntervalSince(w.start), 14 * 86_400, accuracy: 3700)   // DST 容差
    }

    func testViewRangeWindowMonth() {
        let w = ViewRange.month.window(anchor: localDate(2026, 7, 15, hour: 9))
        XCTAssertEqual(w.start, localDate(2026, 7, 1))
        XCTAssertEqual(w.end, localDate(2026, 8, 1))
    }

    func testViewRangeWindowAll() {
        let w = ViewRange.all.window(anchor: .now)
        XCTAssertEqual(w.start, .distantPast)
        XCTAssertEqual(w.end, .distantFuture)
    }

    // MARK: - ViewRange.step

    func testViewRangeStep() {
        let anchor = localDate(2026, 7, 1, hour: 15)
        XCTAssertEqual(ViewRange.day.step(anchor, by: 1), localDate(2026, 7, 2, hour: 15))
        XCTAssertEqual(ViewRange.day.step(anchor, by: -1), localDate(2026, 6, 30, hour: 15))
        XCTAssertEqual(ViewRange.week.step(anchor, by: 1), localDate(2026, 7, 8, hour: 15))
        XCTAssertEqual(ViewRange.biweek.step(anchor, by: 1), localDate(2026, 7, 15, hour: 15))
        XCTAssertEqual(ViewRange.biweek.step(anchor, by: -1), localDate(2026, 6, 17, hour: 15))
        XCTAssertEqual(ViewRange.month.step(anchor, by: 1), localDate(2026, 8, 1, hour: 15))
        XCTAssertEqual(ViewRange.all.step(anchor, by: 1), anchor)   // all 不移动
    }

    // MARK: - bucketStart 边界

    func testBucketStartExactBoundaryMapsToItself() {
        let boundary = Date(timeIntervalSinceReferenceDate: 1_000_000)   // 5 的整数倍
        XCTAssertEqual(EventAggregator.bucketStart(for: boundary), boundary)
    }

    func testBucketStartNegativeIntervalFloors() {
        // floor 语义:负值也向下取整(-3 → -5),不是朝零截断
        let d = Date(timeIntervalSinceReferenceDate: -3)
        XCTAssertEqual(EventAggregator.bucketStart(for: d).timeIntervalSinceReferenceDate, -5)
    }

    // MARK: - KPMMode.counts

    func testKPMModeAllCountsEverything() {
        XCTAssertTrue(KPMMode.all.counts(usagePage: 0x07, usage: 0x04))   // letter
        XCTAssertTrue(KPMMode.all.counts(usagePage: 0x07, usage: 0xE3))   // modifier
        XCTAssertTrue(KPMMode.all.counts(usagePage: 0x07, usage: 0x3A))   // F1
        XCTAssertTrue(KPMMode.all.counts(usagePage: 0xFF, usage: 0x03))   // Apple fn page
    }

    func testKPMModeNoMods() {
        XCTAssertFalse(KPMMode.noMods.counts(usagePage: 0x07, usage: 0xE3))   // ⌘
        XCTAssertFalse(KPMMode.noMods.counts(usagePage: 0x07, usage: 0x3A))   // F1(function)
        XCTAssertFalse(KPMMode.noMods.counts(usagePage: 0xFF, usage: 0x03))   // Apple fn 页整页排除
        XCTAssertTrue(KPMMode.noMods.counts(usagePage: 0x07, usage: 0x04))    // letter
    }

    func testKPMModeOnScreen() {
        XCTAssertTrue(KPMMode.onScreen.counts(usagePage: 0x07, usage: 0x04))    // letter
        XCTAssertTrue(KPMMode.onScreen.counts(usagePage: 0x07, usage: 0x1E))    // digit
        XCTAssertTrue(KPMMode.onScreen.counts(usagePage: 0x07, usage: 0x2C))    // space
        XCTAssertTrue(KPMMode.onScreen.counts(usagePage: 0x07, usage: 0x28))    // enter
        XCTAssertTrue(KPMMode.onScreen.counts(usagePage: 0x07, usage: 0x2D))    // 符号 "-"
        XCTAssertFalse(KPMMode.onScreen.counts(usagePage: 0x07, usage: 0x4F))   // 方向键
        XCTAssertFalse(KPMMode.onScreen.counts(usagePage: 0x07, usage: 0xE3))   // modifier
    }
}
