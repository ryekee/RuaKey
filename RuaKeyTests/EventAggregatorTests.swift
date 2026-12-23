import SwiftData
import XCTest
@testable import RuaKey

/// EventAggregator 队列/flush 逻辑。不调 `start()`(不需要 timer,drainNow 自己 flush);
/// 回调在 aggregator 队列上、drainNow completion 之前同步触发,wait 返回后读 sink 无竞争。
final class EventAggregatorTests: XCTestCase {

    private final class FlushSink {
        var buckets: [EventAggregator.BucketSnapshot] = []
        var combos: [EventAggregator.ComboSnapshot] = []
        var keyDeltas: [EventAggregator.KeyDelta] = []
        var mouse: [EventAggregator.MouseSnapshot] = []
        var clickCells: [EventAggregator.ClickCellSnapshot] = []
        var appKeys: [EventAggregator.AppKeystrokeSnapshot] = []
        var peakDays: [Date] = []
        var flushCount = 0
        var mouseFlushCount = 0
        var clickFlushCount = 0
        var appFlushCount = 0
    }

    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date

        init(_ value: Date) { self.value = value }

        func get() -> Date {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func set(_ newValue: Date) {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }

    private func makeAggregator(
        _ sink: FlushSink,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> EventAggregator {
        let agg = EventAggregator(now: now)
        agg.onFlush = { batch in
            sink.peakDays.append(batch.peakDay)
            if !batch.buckets.isEmpty || !batch.combos.isEmpty || !batch.keyDeltas.isEmpty {
                sink.flushCount += 1
                sink.buckets.append(contentsOf: batch.buckets)
                sink.combos.append(contentsOf: batch.combos)
                sink.keyDeltas.append(contentsOf: batch.keyDeltas)
            }
            if !batch.mouse.isEmpty {
                sink.mouseFlushCount += 1
                sink.mouse.append(contentsOf: batch.mouse)
            }
            if !batch.clickCells.isEmpty {
                sink.clickFlushCount += 1
                sink.clickCells.append(contentsOf: batch.clickCells)
            }
            if !batch.appKeys.isEmpty {
                sink.appFlushCount += 1
                sink.appKeys.append(contentsOf: batch.appKeys)
            }
        }
        return agg
    }

    /// 不触发持久化 flush 的队列 barrier：未知 Consumer 键只推 live-key 回调。
    private func waitUntilProcessed(_ agg: EventAggregator) {
        let exp = expectation(description: "aggregator queue barrier")
        agg.onLiveKeyUpdate = { _ in exp.fulfill() }
        agg.setLiveKeyEnabled(true)
        agg.ingest(deviceKey: "barrier", usagePage: 0x0C, usage: 0x41, isKeyDown: true)
        wait(for: [exp], timeout: 1)
        agg.setLiveKeyEnabled(false)
    }

    private func drain(_ agg: EventAggregator) {
        let exp = expectation(description: "drain")
        agg.drainNow { exp.fulfill() }
        wait(for: [exp], timeout: 5)
    }

    /// down + up 各一发(up 不该被计数)。
    private func press(_ agg: EventAggregator, page: UInt32 = 0x07, usage: UInt32, device: String = "dev1") {
        agg.ingest(deviceKey: device, usagePage: page, usage: usage, isKeyDown: true)
        agg.ingest(deviceKey: device, usagePage: page, usage: usage, isKeyDown: false)
    }

    // MARK: - 键盘类别计数

    func testKeyboardCategoriesAndKeyUpsNotCounted() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        press(agg, usage: 0x04)   // A(letter)
        press(agg, usage: 0x1E)   // 1(digit)
        press(agg, usage: 0x2A)   // backspace
        press(agg, usage: 0x2C)   // space
        drain(agg)

        XCTAssertEqual(sink.buckets.count, 1)
        let b = sink.buckets[0]
        XCTAssertEqual(b.deviceKey, "dev1")
        XCTAssertEqual(b.total, 4)   // 4 个 down;4 个 up 不计
        XCTAssertEqual(b.letters, 1)
        XCTAssertEqual(b.digits, 1)
        XCTAssertEqual(b.backspaces, 1)
        XCTAssertEqual(b.space, 1)
        XCTAssertEqual(b.modifiers, 0)
        XCTAssertEqual(b.other, 0)
    }

    // MARK: - KeyDelta(per-key 按天)

    func testKeyDeltaAggregatesPerKeyByDay() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        let expectedDay = Calendar.current.startOfDay(for: .now)
        press(agg, usage: 0x04)
        press(agg, usage: 0x04)
        press(agg, usage: 0x04)
        drain(agg)

        XCTAssertEqual(sink.keyDeltas.count, 1)   // 同 (device, day, page, usage) 合并
        let d = sink.keyDeltas[0]
        XCTAssertEqual(d.day, expectedDay)   // 严格按天,无子日时序
        XCTAssertEqual(d.usagePage, 0x07)
        XCTAssertEqual(d.usage, 0x04)
        XCTAssertEqual(d.delta, 3)
    }

    // MARK: - 修饰键组合

    func testComboRecordedWhileModifierHeld() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0xE3, isKeyDown: true)    // ⌘ down
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x06, isKeyDown: true)    // C down
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x06, isKeyDown: false)
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0xE3, isKeyDown: false)   // ⌘ up
        drain(agg)

        XCTAssertEqual(sink.combos.count, 1)
        let c = sink.combos[0]
        XCTAssertEqual(c.modifiers, "⌘")
        XCTAssertEqual(c.baseKey, "C")
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c.day, Calendar.current.startOfDay(for: .now))
        // 桶:⌘ + C 各计一次
        XCTAssertEqual(sink.buckets[0].total, 2)
        XCTAssertEqual(sink.buckets[0].modifiers, 1)
        XCTAssertEqual(sink.buckets[0].letters, 1)
    }

    func testNoComboWithoutModifier() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        press(agg, usage: 0x04)   // 裸 A
        drain(agg)
        XCTAssertEqual(sink.flushCount, 1)
        XCTAssertTrue(sink.combos.isEmpty)
    }

    func testModifierOnlyPressIsNoCombo() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        press(agg, usage: 0xE3)   // 只按 ⌘
        drain(agg)
        XCTAssertTrue(sink.combos.isEmpty)
        XCTAssertEqual(sink.buckets[0].total, 1)
        XCTAssertEqual(sink.buckets[0].modifiers, 1)
    }

    func testResetModifiersClearsHeldState() {
        // ⌘ 按住时设备拔出等场景:resetModifiers 兜底,之后的键不再算组合
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0xE3, isKeyDown: true)   // ⌘ down,up 永远不来
        agg.resetModifiers()
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x06, isKeyDown: true)   // C down
        drain(agg)
        XCTAssertTrue(sink.combos.isEmpty)
    }

    // MARK: - Consumer 页过滤

    func testUnknownConsumerKeyIsFullyIgnored() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.ingest(deviceKey: "dev1", usagePage: 0x0C, usage: 0x41, isKeyDown: true)   // .other 的 consumer 噪音
        drain(agg)
        XCTAssertEqual(sink.flushCount, 0)   // 空 flush 直接短路,回调不触发
        XCTAssertTrue(sink.buckets.isEmpty)
        XCTAssertTrue(sink.keyDeltas.isEmpty)
    }

    func testVolumeUpCountsAsOther() {
        // Vol+ → .function 类别 → Counters.ingest 记进 other + total
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.ingest(deviceKey: "dev1", usagePage: 0x0C, usage: 0xE9, isKeyDown: true)
        drain(agg)
        XCTAssertEqual(sink.buckets.count, 1)
        XCTAssertEqual(sink.buckets[0].total, 1)
        XCTAssertEqual(sink.buckets[0].other, 1)
        XCTAssertEqual(sink.keyDeltas.count, 1)
        XCTAssertEqual(sink.keyDeltas[0].usagePage, 0x0C)
        XCTAssertEqual(sink.keyDeltas[0].usage, 0xE9)
    }

    func testLiveKeyBurstCoalescesAndUnknownConsumerOnlyUpdatesLastKey() {
        let agg = EventAggregator()
        let first = expectation(description: "first live key publishes immediately")
        let trailing = expectation(description: "burst publishes one trailing update")
        var updates: [EventAggregator.LiveKeyUpdate] = []
        agg.onLiveKeyUpdate = { update in
            updates.append(update)
            if updates.count == 1 { first.fulfill() }
            if updates.count == 2 { trailing.fulfill() }
        }
        agg.setLiveKeyEnabled(true)

        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x04, isKeyDown: true) // A: immediate
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x05, isKeyDown: true) // B: counted
        agg.ingest(deviceKey: "dev1", usagePage: 0x0C, usage: 0x41, isKeyDown: true) // unknown: last-key only

        wait(for: [first, trailing], timeout: 1)
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(updates[0].usagePage, 0x07)
        XCTAssertEqual(updates[0].usage, 0x04)
        XCTAssertEqual(updates[0].totalDelta, 1)
        XCTAssertTrue(updates[0].countsKPM)

        // 高频窗口只保留最新按键；未知 Consumer 本身不计 Today，但前面的 B 增量不丢。
        XCTAssertEqual(updates[1].usagePage, 0x0C)
        XCTAssertEqual(updates[1].usage, 0x41)
        XCTAssertEqual(updates[1].totalDelta, 1)
        XCTAssertTrue(updates[1].countsKPM)
    }

    func testUnknownConsumerLiveKeyDoesNotIncrementToday() {
        let agg = EventAggregator()
        let updateReceived = expectation(description: "unknown consumer live key")
        var received: EventAggregator.LiveKeyUpdate?
        agg.onLiveKeyUpdate = {
            received = $0
            updateReceived.fulfill()
        }
        agg.setLiveKeyEnabled(true)
        agg.ingest(deviceKey: "dev1", usagePage: 0x0C, usage: 0x41, isKeyDown: true)

        wait(for: [updateReceived], timeout: 1)
        XCTAssertEqual(received?.usagePage, 0x0C)
        XCTAssertEqual(received?.usage, 0x41)
        XCTAssertEqual(received?.totalDelta, 0)
        XCTAssertEqual(received?.countsKPM, false)
    }

    func testStopCancelsTrailingLiveKeyUpdate() {
        let agg = EventAggregator()
        let first = expectation(description: "first live key")
        let unexpectedTrailing = expectation(description: "no trailing update after stop")
        unexpectedTrailing.isInverted = true
        var count = 0
        agg.onLiveKeyUpdate = { [weak agg] _ in
            count += 1
            if count == 1 {
                // 在首个回调里连续排队，避免 XCTest 唤醒耗时超过 50ms，
                // 让第二把变成立即更新而非本测试要取消的 trailing。
                agg?.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x05, isKeyDown: true)
                agg?.stop()
                first.fulfill()
            } else {
                unexpectedTrailing.fulfill()
            }
        }
        agg.setLiveKeyEnabled(true)
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x04, isKeyDown: true)
        wait(for: [first], timeout: 1)

        wait(for: [unexpectedTrailing], timeout: 0.15)
        XCTAssertEqual(count, 1)
    }

    func testStopRejectsLateMonitorEventsUntilRestart() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)

        // stop 后才到 aggregator queue 的 monitor 回调必须被丢弃，不能越过 quit/erase barrier。
        agg.stop()
        drain(agg)
        press(agg, usage: 0x04)
        drain(agg)
        XCTAssertTrue(sink.buckets.isEmpty)

        // 正常恢复监听后重新开放入口。
        agg.start()
        press(agg, usage: 0x05)
        drain(agg)
        XCTAssertEqual(sink.buckets.reduce(0) { $0 + $1.total }, 1)
        agg.stop()
    }

    func testCrossDayFlushKeepsOldAndNewPeakDaysSeparated() {
        let calendar = Calendar.current
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 7, day: 15, hour: 23, minute: 59, second: 58))!
        let day2 = calendar.date(byAdding: .second, value: 5, to: day1)!
        let clock = TestClock(day1)
        let sink = FlushSink()
        let agg = EventAggregator(now: { clock.get() })
        agg.onFlush = { batch in
            sink.peakDays.append(batch.peakDay)
            sink.buckets.append(contentsOf: batch.buckets)
        }

        // 用首键 live 回调作为队列 barrier，确保改钟前第一把已进入旧日桶。
        let first = expectation(description: "old-day key ingested")
        agg.onLiveKeyUpdate = { update in
            if update.usage == 0x04 { first.fulfill() }
        }
        agg.setLiveKeyEnabled(true)
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x04, isKeyDown: true)
        wait(for: [first], timeout: 1)

        clock.set(day2)
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x05, isKeyDown: true)
        drain(agg)

        let expectedDay1 = calendar.startOfDay(for: day1)
        let expectedDay2 = calendar.startOfDay(for: day2)
        XCTAssertEqual(sink.buckets.count, 2)
        XCTAssertEqual(sink.peakDays, [expectedDay1, expectedDay2])
        XCTAssertEqual(calendar.startOfDay(for: sink.buckets[0].bucketStart), expectedDay1)
        XCTAssertEqual(calendar.startOfDay(for: sink.buckets[1].bucketStart), expectedDay2)
    }

    func testRuntimeWriterPersistsUnifiedFlushBatch() async throws {
        let container = try TestDB.container()
        let writer = RuntimeStoreWriter(modelContainer: container)
        let timestamp = EventAggregator.bucketStart(for: localDate(2026, 7, 15, hour: 10))
        let day = Calendar.current.startOfDay(for: timestamp)
        let batch = EventAggregator.FlushBatch(
            buckets: [.init(deviceKey: "dev1", bucketStart: timestamp, total: 3,
                            backspaces: 0, modifiers: 0, letters: 3, digits: 0, space: 0, other: 0)],
            combos: [],
            keyDeltas: [.init(deviceKey: "dev1", day: day, usagePage: 0x07, usage: 0x04, delta: 3)],
            mouse: [.init(deviceKey: EventAggregator.desktopMouseDeviceKey, bucketStart: timestamp,
                          leftClicks: 1, rightClicks: 0, middleClicks: 0, scrollLines: 2)],
            clickCells: [.init(day: day, displayKey: "display", gridX: 4, gridY: 5, button: 0, delta: 1)],
            appKeys: [.init(bundleID: "com.example.Editor", displayName: "Editor",
                            bucketStart: timestamp, keystrokes: 3, leftClicks: 1)],
            peakDay: day,
            dailyPeak: 321,
            devicePeaks: ["dev1": 300]
        )

        let saved = await writer.ingest(batch)
        XCTAssertTrue(saved)

        let context = ModelContext(container)
        let daily = try XCTUnwrap(context.fetch(FetchDescriptor<DailySummary>()).first)
        XCTAssertEqual(daily.total, 3)
        XCTAssertEqual(daily.peakKPM, 321)
        let device = try XCTUnwrap(context.fetch(FetchDescriptor<DeviceDailySummary>()).first)
        XCTAssertEqual(device.total, 3)
        XCTAssertEqual(device.peakKPM, 300)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyPressCount>()).first?.count, 3)
        XCTAssertEqual(try context.fetch(FetchDescriptor<MouseDailySummary>()).first?.leftClicks, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<MouseClickCell>()).first?.count, 1)
        let app = try XCTUnwrap(context.fetch(FetchDescriptor<AppDailySummary>()).first)
        XCTAssertEqual(app.keystrokes, 3)
        XCTAssertEqual(app.leftClicks, 1)
    }

    // MARK: - 鼠标

    func testMouseButtonsAndScrollAggregate() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.ingestMouseButton(.left)
        agg.ingestMouseButton(.left)
        agg.ingestMouseButton(.right)
        agg.ingestMouseScroll(lines: 5)
        drain(agg)

        XCTAssertEqual(sink.mouse.count, 1)
        let m = sink.mouse[0]
        XCTAssertEqual(m.deviceKey, "system.mouse")   // 合成 deviceKey,不分物理鼠标
        XCTAssertEqual(m.leftClicks, 2)
        XCTAssertEqual(m.rightClicks, 1)
        XCTAssertEqual(m.middleClicks, 0)
        XCTAssertEqual(m.scrollLines, 5)
    }

    func testClickCellsAggregateByDay() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.ingestMouseClickCell(displayKey: "d1", gridX: 3, gridY: 4, button: 0)
        agg.ingestMouseClickCell(displayKey: "d1", gridX: 3, gridY: 4, button: 0)
        drain(agg)

        XCTAssertEqual(sink.clickCells.count, 1)
        let c = sink.clickCells[0]
        XCTAssertEqual(c.displayKey, "d1")
        XCTAssertEqual(c.gridX, 3)
        XCTAssertEqual(c.gridY, 4)
        XCTAssertEqual(c.button, 0)
        XCTAssertEqual(c.delta, 2)
        XCTAssertEqual(c.day, Calendar.current.startOfDay(for: .now))
    }

    func testMouseButtonReconcilesBucketBeforeCounting() {
        let calendar = Calendar.current
        let firstTime = calendar.date(from: DateComponents(
            year: 2026, month: 7, day: 15, hour: 10, minute: 0, second: 3
        ))!
        let secondTime = calendar.date(byAdding: .second, value: 5, to: firstTime)!
        let clock = TestClock(firstTime)
        let sink = FlushSink()
        let agg = makeAggregator(sink, now: { clock.get() })

        agg.updateAppContext(AppContext(bundleID: "com.x", displayName: "X"))
        agg.ingestMouseButton(.left)
        waitUntilProcessed(agg)
        clock.set(secondTime)
        agg.ingestMouseButton(.left)
        drain(agg)

        XCTAssertEqual(sink.mouse.map(\.bucketStart), [
            EventAggregator.bucketStart(for: firstTime),
            EventAggregator.bucketStart(for: secondTime),
        ])
        XCTAssertEqual(sink.mouse.map(\.leftClicks), [1, 1])
        XCTAssertEqual(sink.appKeys.map(\.bucketStart), [
            EventAggregator.bucketStart(for: firstTime),
            EventAggregator.bucketStart(for: secondTime),
        ])
        XCTAssertEqual(sink.appKeys.map(\.leftClicks), [1, 1])
    }

    func testMouseScrollReconcilesBucketBeforeCounting() {
        let calendar = Calendar.current
        let firstTime = calendar.date(from: DateComponents(
            year: 2026, month: 7, day: 15, hour: 10, minute: 0, second: 3
        ))!
        let secondTime = calendar.date(byAdding: .second, value: 5, to: firstTime)!
        let clock = TestClock(firstTime)
        let sink = FlushSink()
        let agg = makeAggregator(sink, now: { clock.get() })

        agg.ingestMouseScroll(lines: 2)
        waitUntilProcessed(agg)
        clock.set(secondTime)
        agg.ingestMouseScroll(lines: 7)
        drain(agg)

        XCTAssertEqual(sink.mouse.map(\.bucketStart), [
            EventAggregator.bucketStart(for: firstTime),
            EventAggregator.bucketStart(for: secondTime),
        ])
        XCTAssertEqual(sink.mouse.map(\.scrollLines), [2, 7])
    }

    func testClickCellReconcilesDayBeforeCounting() {
        let calendar = Calendar.current
        let firstTime = calendar.date(from: DateComponents(
            year: 2026, month: 7, day: 15, hour: 23, minute: 59, second: 58
        ))!
        let secondTime = calendar.date(byAdding: .second, value: 5, to: firstTime)!
        let clock = TestClock(firstTime)
        let sink = FlushSink()
        let agg = makeAggregator(sink, now: { clock.get() })

        agg.ingestMouseClickCell(displayKey: "d1", gridX: 1, gridY: 1, button: 0)
        waitUntilProcessed(agg)
        clock.set(secondTime)
        agg.ingestMouseClickCell(displayKey: "d1", gridX: 2, gridY: 2, button: 0)
        drain(agg)

        let firstDay = calendar.startOfDay(for: firstTime)
        let secondDay = calendar.startOfDay(for: secondTime)
        XCTAssertEqual(sink.peakDays, [firstDay, secondDay])
        XCTAssertEqual(sink.clickFlushCount, 2)
        XCTAssertEqual(sink.clickCells.map(\.day), [firstDay, secondDay])
    }

    // MARK: - Per-app 归因

    func testAppAttributionSkipsModifiers() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.updateAppContext(AppContext(bundleID: "com.x", displayName: "X"))
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0xE3, isKeyDown: true)   // ⌘ 不归因
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0x04, isKeyDown: true)   // A 归因
        agg.ingestMouseButton(.left)                                                    // 左键也归因
        drain(agg)

        XCTAssertEqual(sink.appKeys.count, 1)
        let a = sink.appKeys[0]
        XCTAssertEqual(a.bundleID, "com.x")
        XCTAssertEqual(a.displayName, "X")
        XCTAssertEqual(a.keystrokes, 1)   // 只有 A;⌘ 被跳过
        XCTAssertEqual(a.leftClicks, 1)
    }

    func testModifierOnlyDoesNotCreateAppSnapshot() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        agg.updateAppContext(AppContext(bundleID: "com.x", displayName: "X"))
        agg.ingest(deviceKey: "dev1", usagePage: 0x07, usage: 0xE3, isKeyDown: true)
        drain(agg)
        XCTAssertEqual(sink.appFlushCount, 0)
        XCTAssertTrue(sink.appKeys.isEmpty)
    }

    // MARK: - 空 flush 短路

    func testSecondDrainWithNoNewEventsDoesNotFlushAgain() {
        let sink = FlushSink()
        let agg = makeAggregator(sink)
        press(agg, usage: 0x04)
        drain(agg)
        XCTAssertEqual(sink.flushCount, 1)
        drain(agg)   // 无新事件
        XCTAssertEqual(sink.flushCount, 1)
        XCTAssertEqual(sink.mouseFlushCount, 0)
        XCTAssertEqual(sink.clickFlushCount, 0)
    }
}
