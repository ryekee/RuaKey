import XCTest
import SwiftData
@testable import RuaKey

final class TimeCoordinatorTests: XCTestCase {
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    func testFinalStopFlushPersistsInputReplayedAfterBoundaryRelease() async throws {
        let boundary = date("2026-10-01T15:00:00Z")
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, epoch) = try await writer.prepareTime(at: boundary.addingTimeInterval(-3), timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let inbox = TimeRuntimeInbox(writer: writer, epoch: epoch)
        let capturedAt = boundary.addingTimeInterval(172802)
        let clock = TimeReplayClock(boundary.addingTimeInterval(86402))
        let aggregator = EventAggregator(now: { clock.read() })
        let idle = IdleWatcher(), foreground = AppContextWatcher(now: { clock.read() }), gate = TimeSealPause()
        aggregator.onFlush = { inbox.submit(.events($0)) }
        let capturedWindows = ForegroundCapture()
        foreground.onFlush = { capturedWindows.append($0) }
        let foregroundHooks = foreground.timeHooks
        let capturedForeground = TimeProducerHooks(install: foregroundHooks.install, seal: { boundary, persist in
            try await foregroundHooks.seal(boundary) { batch, id in
                if case .foreground(let windows) = batch { capturedWindows.append(windows) }
                return try await persist(.foreground([]), id)
            }
        }, release: foregroundHooks.release)
        let original = aggregator.timeHooks
        let paused = TimeProducerHooks(install: original.install, seal: { boundary, persist in
            let ack = try await original.seal(boundary, persist)
            await gate.pause()
            return ack
        }, release: original.release)
        let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer, inbox: inbox,
            producers: [paused, idle.timeHooks, capturedForeground])
        await coordinator.install()
        await foreground.sampleContext(.init(bundleID: "test.foreground", displayName: "Test"), at: .init(wall: boundary.addingTimeInterval(-3), monotonic: 0))
        let transition = Task { try await coordinator.transition(.clockTick(at: boundary, context: state.current.context)) }
        await gate.waitUntilPaused()
        aggregator.ingest(deviceKey: "deferred", usagePage: 7, usage: 4, isKeyDown: true)
        clock.set(capturedAt)
        aggregator.ingest(deviceKey: "deferred", usagePage: 7, usage: 4, isKeyDown: true)
        aggregator.stop()
        await withCheckedContinuation { continuation in foreground.stop(finalizeWindow: false) { continuation.resume() } }
        await withCheckedContinuation { continuation in aggregator.drainNow { continuation.resume() } }
        await gate.release()
        _ = try await transition.value
        // Quit stops lifecycle callbacks, so catch up to wall time before its final flush.
        let advance = try await coordinator.transition(.clockTick(at: capturedAt, context: state.current.context))
        XCTAssertEqual(advance.assignment.sequence, state.current.sequence + 3)
        // Equivalent to the final producer drain in Quit/erase, after awaiting the transition.
        await withCheckedContinuation { continuation in aggregator.drainNow { continuation.resume() } }
        await withCheckedContinuation { continuation in foreground.stop { continuation.resume() } }
        try await inbox.drain()
        let context = ModelContext(container)
        // Assert producer partitioning; separate writer tests cover fine-bucket persistence.
        let windows = capturedWindows.read()
        XCTAssertEqual(windows.map { Int($0.duration) }, [3, 86400, 86400, 2])
        XCTAssertEqual(windows.compactMap { $0.assignment?.sequence }, [0, 1, 2, 3])
        let rows = try context.fetch(FetchDescriptor<KeyPressCount>(sortBy: [SortDescriptor(\.daySequence)]))
        XCTAssertEqual(rows.map(\.count), [1, 1])
        XCTAssertEqual(rows.compactMap(\.daySequence), [state.current.sequence + 2, state.current.sequence + 3])
        XCTAssertEqual(rows.last?.dayID, advance.assignment.dayID)
    }

    func testStaleProducerMidnightCannotUndoWakeOrTravel() async throws {
        for destination in ["GMT", "Asia/Tokyo"] {
            let at = date("2026-10-01T12:00:00Z")
            let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
            let (state, epoch) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "GMT"))
            let inbox = TimeRuntimeInbox(writer: writer, epoch: epoch)
            let aggregator = EventAggregator(now: { at }); let idle = IdleWatcher(); let foreground = AppContextWatcher()
            let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer, inbox: inbox,
                producers: [aggregator.timeHooks, idle.timeHooks, foreground.timeHooks])
            await coordinator.install()
            let wake = try await coordinator.transition(.resume(at: date("2026-10-03T12:00:00Z"), context: TimeContext(timeZoneIdentifier: destination)))
            let stale = try await coordinator.transition(.clockTick(at: state.nextBoundary, context: state.current.context), expectedProducerEpoch: epoch)
            XCTAssertEqual(stale.assignment, wake.assignment)
            XCTAssertEqual(stale.continuity, wake.continuity)
            XCTAssertEqual(stale.state.lastObservedAt, wake.state.lastObservedAt)
            XCTAssertTrue(stale.openedDays.isEmpty); XCTAssertTrue(stale.closedDays.isEmpty)
        }
    }

    func testRealProducersSealBeforeNewEpochAndPreserveDailyKeyAggregate() async throws {
        let at = date("2026-10-01T12:00:00Z")
        let container = try TestDB.container()
        let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, epoch) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Shanghai"))
        let inbox = TimeRuntimeInbox(writer: writer, epoch: epoch)
        let aggregator = EventAggregator(now: { at })
        let idle = IdleWatcher(); let foreground = AppContextWatcher()
        aggregator.onFlush = { inbox.submit(.events($0)) }
        let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer, inbox: inbox,
            producers: [aggregator.timeHooks, idle.timeHooks, foreground.timeHooks])
        await coordinator.install()
        aggregator.ingest(deviceKey: "dev", usagePage: 7, usage: 4, isKeyDown: true)
        let advance = try await coordinator.transition(.confirmedTimeZoneChange(at: at.addingTimeInterval(2), context: TimeContext(timeZoneIdentifier: "Asia/Tokyo")))
        XCTAssertEqual(advance.assignment.dayID, state.current.dayID)
        aggregator.ingest(deviceKey: "dev", usagePage: 7, usage: 4, isKeyDown: true)
        await withCheckedContinuation { continuation in aggregator.drainNow { continuation.resume() } }
        try await inbox.drain()
        let context = ModelContext(container)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyPressCount>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyPressCount>()).first?.count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailySummary>()).first?.total, 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ProcessedBatchReceipt>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TimeTransitionRecord>()), 0)
    }

    func testConfirmedSameDateCrashKeepsDayIDAndContinuityButMarksCoverageGap() async throws {
        let at = date("2026-10-01T12:00:00Z")
        let container = try TestDB.container()
        let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, epoch) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Shanghai"))
        var tracker = StatisticalDayTracker(state: state)
        let observation = DayObservation.confirmedTimeZoneChange(at: at.addingTimeInterval(2), context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let boundary = TimeBoundary(transitionID: UUID(), epoch: epoch + 1, observation: observation,
                                    oldAssignment: state.current, advance: tracker.advance(observation))
        try await writer.beginTimeBoundary(boundary)
        let restarted = RuntimeStoreWriter(modelContainer: container)
        let (recovered, _) = try await restarted.prepareTime(at: at.addingTimeInterval(3), timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        XCTAssertEqual(recovered.current.dayID, state.current.dayID)
        XCTAssertEqual(recovered.continuity, .confirmed)
        let context = ModelContext(container)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DayCoverageRecord>()), 3)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TimeTransitionRecord>()), 0)
    }

    func testObservationCauseReachesWriter() async throws {
        for offline in [false, true] {
            let at = date("2026-10-01T12:00:00Z")
            let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
            let (state, epoch) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Shanghai"))
            let inbox = TimeRuntimeInbox(writer: writer, epoch: epoch)
            // Keep real producer instances alive: hooks intentionally use weak captures.
            let aggregator = EventAggregator(now: { at }); let idle = IdleWatcher(); let foreground = AppContextWatcher()
            let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer, inbox: inbox,
                producers: [aggregator.timeHooks, idle.timeHooks, foreground.timeHooks])
            await coordinator.install()
            let context = TimeContext(timeZoneIdentifier: "Asia/Tokyo")
            let observation: DayObservation = offline ? .resume(at: at.addingTimeInterval(2), context: context) : .confirmedTimeZoneChange(at: at.addingTimeInterval(2), context: context)
            let advance = try await coordinator.transition(observation)
            XCTAssertEqual(advance.continuity, offline ? .unknown : .confirmed)
            let stored = try ModelContext(container).fetch(FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])).first
            XCTAssertEqual(stored?.continuity, offline ? "unknown" : "confirmed")
        }
    }
    func testIdleSampleCrossingMidnightIsSplitWithoutLostSeconds() async throws {
        let boundary = date("2026-10-01T15:00:00Z")
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, epoch) = try await writer.prepareTime(at: boundary.addingTimeInterval(-3), timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let inbox = TimeRuntimeInbox(writer: writer, epoch: epoch)
        let aggregator = EventAggregator(now: { boundary.addingTimeInterval(-3) })
        let idle = IdleWatcher(); let foreground = AppContextWatcher()
        idle.onFlush = { inbox.submit(.activity($0)) }
        let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer, inbox: inbox,
            producers: [aggregator.timeHooks, idle.timeHooks, foreground.timeHooks])
        await coordinator.install()
        await idle.sampleActivity(from: boundary.addingTimeInterval(-3), to: boundary.addingTimeInterval(2), active: true)
        _ = try await coordinator.transition(.clockTick(at: boundary, context: state.current.context))
        await withCheckedContinuation { continuation in idle.stop { continuation.resume() } }
        try await inbox.drain()
        let rows = try ModelContext(container).fetch(FetchDescriptor<ActivityBucket>(sortBy: [SortDescriptor(\.daySequence)]))
        XCTAssertEqual(rows.map(\.activeSeconds), [3, 2])
        XCTAssertEqual(Set(rows.compactMap(\.dayID)).count, 2)
    }

    func testIdleSampleArrivingAfterBoundaryStillSplitsActualFiveSeconds() async throws {
        for travel in [false, true] {
            let boundary = date("2026-10-01T15:00:00Z")
            let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
            let (state, epoch) = try await writer.prepareTime(at: boundary.addingTimeInterval(-3), timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
            let inbox = TimeRuntimeInbox(writer: writer, epoch: epoch)
            let aggregator = EventAggregator(now: { boundary }), idle = IdleWatcher(), foreground = AppContextWatcher()
            idle.onFlush = { inbox.submit(.activity($0)) }
            let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer, inbox: inbox,
                producers: [aggregator.timeHooks, idle.timeHooks, foreground.timeHooks])
            await coordinator.install()
            let observation: DayObservation = travel
                ? .confirmedTimeZoneChange(at: boundary.addingTimeInterval(-1), context: TimeContext(timeZoneIdentifier: "Pacific/Auckland"))
                : .clockTick(at: boundary, context: state.current.context)
            _ = try await coordinator.transition(observation)
            let start = observation.instant.addingTimeInterval(-2)
            await idle.sampleActivity(from: start, to: observation.instant.addingTimeInterval(3), active: true)
            await withCheckedContinuation { continuation in idle.stop { continuation.resume() } }
            try await inbox.drain()
            let rows = try ModelContext(container).fetch(FetchDescriptor<ActivityBucket>(sortBy: [SortDescriptor(\.daySequence)]))
            XCTAssertEqual(rows.map(\.activeSeconds), [2, 3])
        }
    }

    func testLostAcknowledgmentRetriesSameSealWithoutDuplicateCounts() async throws {
        let at = date("2026-10-01T12:00:00Z")
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, epoch) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Shanghai"))
        let inbox = TimeRuntimeInbox(writer: writer, epoch: epoch)
        let counter = SealCounter()
        let events = TimeProducerHooks(install: { _, _ in }, seal: { boundary, persist in
            await counter.increment()
            var batch = EventAggregator.FlushBatch(buckets: [.init(deviceKey: "dev", bucketStart: at,
                total: 120, backspaces: 0, modifiers: 0, letters: 120, digits: 0, space: 0, other: 0)],
                combos: [], keyDeltas: [], mouse: [], clickCells: [], appKeys: [], peakDay: at, dailyPeak: 0, devicePeaks: [:])
            batch.assignment = boundary.oldAssignment; batch.epoch = boundary.epoch - 1
            let ack = try await persist(.events(batch), UUID())
            if await counter.value == 1 { throw RuntimeStoreWriter.TimeWriteError.saveFailed } // first durable ack was lost
            return ack
        }, release: {})
        let idle = TimeProducerHooks(install: { _, _ in }, seal: { _, persist in try await persist(.activity([]), UUID()) }, release: {})
        let foreground = TimeProducerHooks(install: { _, _ in }, seal: { _, persist in try await persist(.foreground([]), UUID()) }, release: {})
        let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer, inbox: inbox, producers: [events, idle, foreground])
        let observation = DayObservation.confirmedTimeZoneChange(at: at.addingTimeInterval(2), context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        do { _ = try await coordinator.transition(observation); XCTFail("expected lost acknowledgment") } catch {}
        let newer = DayObservation.confirmedTimeZoneChange(at: at.addingTimeInterval(4), context: TimeContext(timeZoneIdentifier: "Asia/Seoul"))
        let recovered = try await coordinator.transition(newer)
        XCTAssertEqual(recovered.assignment.context.timeZoneIdentifier, "Asia/Seoul")
        let seals = await counter.value
        XCTAssertEqual(seals, 2)
        let read = ModelContext(container)
        XCTAssertEqual(try read.fetch(FetchDescriptor<DailySummary>()).reduce(0) { $0 + $1.total }, 240)
        XCTAssertEqual(try read.fetchCount(FetchDescriptor<ProcessedBatchReceipt>()), 0)
    }

    func testHundredTransitionsReclaimReceiptsRejectLateBatchAndKeepCoverage() async throws {
        let at = date("2026-10-01T12:00:00Z")
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, epoch) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Shanghai"))
        let context = ModelContext(container)
        context.insert(DayCoverageRecord(dayID: state.current.dayID, source: "events", status: "coverageGap")); try context.save()
        let hooks = [
            TimeProducerHooks(install: { _, _ in }, seal: { boundary, persist in
                var batch = EventAggregator.FlushBatch(buckets: [], combos: [], keyDeltas: [], mouse: [], clickCells: [], appKeys: [], peakDay: at, dailyPeak: 0, devicePeaks: [:])
                batch.assignment = boundary.oldAssignment; batch.epoch = boundary.epoch - 1
                return try await persist(.events(batch), UUID())
            }, release: {}),
            TimeProducerHooks(install: { _, _ in }, seal: { _, persist in try await persist(.activity([]), UUID()) }, release: {}),
            TimeProducerHooks(install: { _, _ in }, seal: { _, persist in try await persist(.foreground([]), UUID()) }, release: {})
        ]
        let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: writer,
            inbox: TimeRuntimeInbox(writer: writer, epoch: epoch), producers: hooks)
        var tracker = StatisticalDayTracker(state: state)
        let firstObservation = DayObservation.confirmedTimeZoneChange(at: at.addingTimeInterval(1), context: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let staleBoundary = TimeBoundary(transitionID: UUID(), epoch: 1, observation: firstObservation,
            oldAssignment: state.current, advance: tracker.advance(firstObservation))
        for index in 1...100 {
            let zone = index % 2 == 1 ? "Asia/Tokyo" : "Asia/Shanghai"
            _ = try await coordinator.transition(.confirmedTimeZoneChange(at: at.addingTimeInterval(Double(index)), context: TimeContext(timeZoneIdentifier: zone)))
            let read = ModelContext(container)
            XCTAssertEqual(try read.fetchCount(FetchDescriptor<ProcessedBatchReceipt>()), 0)
            XCTAssertEqual(try read.fetchCount(FetchDescriptor<TimeTransitionRecord>()), 0)
        }
        do { _ = try await writer.storeSealed(.activity([]), batchID: UUID(), boundary: staleBoundary); XCTFail("old epoch must be rejected") }
        catch { XCTAssertTrue(error is RuntimeStoreWriter.TimeWriteError) }
        let restarted = RuntimeStoreWriter(modelContainer: container)
        _ = try await restarted.prepareTime(at: at.addingTimeInterval(101), timeContext: state.current.context)
        let read = ModelContext(container)
        XCTAssertEqual(try read.fetch(FetchDescriptor<TimeEpochState>()).first?.committedEpochFloor, 100)
        XCTAssertEqual(try read.fetch(FetchDescriptor<DayCoverageRecord>()).first?.status, "coverageGap")
    }

    func testCrashAfterLedgerCommitMarksNewDayCoverageWithoutChangingContinuity() async throws {
        let at = date("2026-10-01T14:59:59Z")
        let container = try TestDB.container(); let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, _) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        var tracker = StatisticalDayTracker(state: state)
        let observation = DayObservation.clockTick(at: at.addingTimeInterval(1), context: state.current.context)
        let boundary = TimeBoundary(transitionID: UUID(), epoch: 1, observation: observation, oldAssignment: state.current, advance: tracker.advance(observation))
        try await writer.beginTimeBoundary(boundary)
        var empty = EventAggregator.FlushBatch(buckets: [], combos: [], keyDeltas: [], mouse: [], clickCells: [], appKeys: [], peakDay: at, dailyPeak: 0, devicePeaks: [:])
        empty.assignment = state.current
        _ = try await writer.storeSealed(.events(empty), batchID: UUID(), boundary: boundary)
        _ = try await writer.storeSealed(.activity([]), batchID: UUID(), boundary: boundary)
        _ = try await writer.storeSealed(.foreground([]), batchID: UUID(), boundary: boundary)
        try await writer.commitTimeBoundary(boundary) // process exits before release/drain/GC
        let restarted = RuntimeStoreWriter(modelContainer: container)
        let (recovered, _) = try await restarted.prepareTime(at: at.addingTimeInterval(2), timeContext: state.current.context)
        XCTAssertEqual(recovered.current.dayID, boundary.advance.assignment.dayID)
        XCTAssertEqual(recovered.continuity, .confirmed)
        let rows = try ModelContext(container).fetch(FetchDescriptor<DayCoverageRecord>())
        XCTAssertEqual(rows.filter { $0.dayID == recovered.current.dayID && $0.status == "coverageGap" }.count, 3)
    }

}

private actor SealCounter {
    var value = 0
    func increment() { value += 1 }
}

private actor TimeSealPause {
    private var paused = false, released = false
    private var pauseWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    func pause() async {
        paused = true; pauseWaiter?.resume(); pauseWaiter = nil
        if !released { await withCheckedContinuation { releaseWaiter = $0 } }
    }
    func waitUntilPaused() async {
        if !paused { await withCheckedContinuation { pauseWaiter = $0 } }
    }
    func release() {
        released = true; releaseWaiter?.resume(); releaseWaiter = nil
    }
}

private final class TimeReplayClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    func read() -> Date { lock.withLock { value } }
    func set(_ value: Date) { lock.withLock { self.value = value } }
}

private final class ForegroundCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [AppContextWatcher.ForegroundWindow] = []
    func append(_ values: [AppContextWatcher.ForegroundWindow]) { lock.withLock { windows.append(contentsOf: values) } }
    func read() -> [AppContextWatcher.ForegroundWindow] { lock.withLock { windows } }
}
