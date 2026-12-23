import Foundation
import CoreGraphics
import os.log

/// 活跃时间 / 空闲时间侦测。每 5 秒读一次「自上次任意输入以来的秒数」（CGEventSource，
/// 不需要 Accessibility），把当前这一个 5 秒桶归类为 active 或 idle。
///
/// 隐私边界：完全不读事件内容，只读「距离最后一次系统级输入的秒数」。聚合粒度按天，
/// 不存子日时序——只往 `ActivityBucket` 的「当日 active 秒 / idle 秒」上加。
final class IdleWatcher: @unchecked Sendable {
    /// 多久无输入算 idle。沿用 macOS Screen Saver / Time Machine 的常见阈值。
    static let idleThresholdSeconds: TimeInterval = 60

    /// 采样间隔（每个 tick 直接计入 active 或 idle 累积量）。
    static let sampleIntervalSeconds: TimeInterval = 5

    private let queue = DispatchQueue(label: "com.ryekee.RuaKey.idleWatcher")
    private var timer: DispatchSourceTimer?
    private let log = Logger(subsystem: "com.ryekee.RuaKey", category: "IdleWatcher")

    /// flush 时把当日累积量交给主线程写库。
    struct ActivitySnapshot: Sendable {
        let day: Date
        let activeSeconds: Int
        let idleSeconds: Int
        var assignment: DayAssignment? = nil
        var epoch: Int64 = 0
    }

    /// 上次 flush 到现在攒下来的「活跃秒 / 空闲秒」，按 startOfDay 分桶。
    /// 跨日的时候自然分裂成两条。
    private var timeState: DayTrackerState?
    private var timeEpoch: Int64 = 0
    private var boundaryPending = false
    private var deferredSamples: [(Date, Date, Bool)] = []
    // In-memory only: a timer sample may arrive after a boundary has committed.
    // Keep at most the preceding sample interval, never backfill an unsampled gap.
    private var sealedSegments: [(start: Date, end: Date, assignment: DayAssignment)] = []
    private var segmentStart: Date?
    var onTimeBoundaryNeeded: (@Sendable (DayObservation, Int64) -> Void)?
    private var pending: [Date: (active: Int, idle: Int)] = [:]
    private(set) var isRunning = false

    /// flush 节流：每 60 秒推一次（足够实时但不至于把主线程刷爆）。
    private var lastInvalidSampleLog: TimeInterval = -.infinity
    private var lastFlushAt: Date = .distantPast
    private static let flushIntervalSeconds: TimeInterval = 60

    var onActivitySample: ((BriefInstant, BriefInstant) -> Void)?
    var onFlush: (([ActivitySnapshot]) -> Void)?

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.isRunning else { return }
            self.isRunning = true
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + Self.sampleIntervalSeconds,
                       repeating: Self.sampleIntervalSeconds)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
            self.log.info("IdleWatcher started")
        }
    }

    /// `completion` 在 watcher 队列上、最后一次 flush(onFlush 已同步调完)**之后**执行——
    /// 给退出排水一个可靠的完成屏障(见 `AppState.drainBeforeTerminate`,以前只能靠 sleep 猜)。
    func stop(_ completion: (@Sendable () -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { completion?(); return }
            self.timer?.cancel()
            self.timer = nil
            self.flush()
            self.isRunning = false
            completion?()
        }
    }

    private func tick() {
        let now = Date()
        // kCGAnyInputEventType = (CGEventType)(~0) = 0xFFFFFFFF；
        // 该值刚好与 `kCGEventTapDisabledByUserInput` 共用一个 raw value，所以
        // 在 Swift 里走 forced-init 是安全的。
        let anyInput = CGEventType(rawValue: ~UInt32(0))!
        let secondsSince = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: anyInput
        )
        let sample = BriefInstant(wall: now, monotonic: ProcessInfo.processInfo.systemUptime)
        if secondsSince.isFinite, secondsSince >= 0 {
            let last = BriefInstant(wall: now.addingTimeInterval(-secondsSince),
                                    monotonic: sample.monotonic - secondsSince)
            onActivitySample?(last, sample)
        } else if sample.monotonic - lastInvalidSampleLog >= 30 {
            lastInvalidSampleLog = sample.monotonic
            BriefDiagnostics.shared.record(.init(event: .sample, source: .activity, sampleValid: false))
        }
        recordSample(from: now.addingTimeInterval(-Self.sampleIntervalSeconds), to: now,
                     active: secondsSince < Self.idleThresholdSeconds)
        if now.timeIntervalSince(lastFlushAt) >= Self.flushIntervalSeconds {
            flush()
            lastFlushAt = now
        }
    }

    /// Sampling intervals split at a known day boundary; no per-key times enter this path.
    private func recordSample(from start: Date, to end: Date, active: Bool) {
        guard end > start else { return }
        if boundaryPending { deferredSamples.append((start, end, active)); return }
        var remainingStart = start
        var retrospective: [ActivitySnapshot] = []
        for segment in sealedSegments {
            let lower = max(start, segment.start), upper = min(end, segment.end)
            let seconds = Int(floor(upper.timeIntervalSince1970) - floor(lower.timeIntervalSince1970))
            if upper > lower, seconds > 0 {
                retrospective.append(ActivitySnapshot(day: segment.assignment.label.labelDate,
                    activeSeconds: active ? seconds : 0, idleSeconds: active ? 0 : seconds,
                    assignment: segment.assignment, epoch: timeEpoch))
            }
        }
        if !retrospective.isEmpty { onFlush?(retrospective) }
        if let segmentStart { remainingStart = max(remainingStart, segmentStart) }
        guard end > remainingStart else { return }
        if let state = timeState, end > state.nextBoundary {
            let boundary = state.nextBoundary
            if remainingStart < boundary { addSeconds(from: remainingStart, to: boundary, active: active) }
            deferredSamples.append((max(remainingStart, boundary), end, active))
            boundaryPending = true
            onTimeBoundaryNeeded?(.clockTick(at: boundary, context: state.current.context), timeEpoch)
            return
        }
        addSeconds(from: remainingStart, to: end, active: active)
    }
    private func addSeconds(from start: Date, to end: Date, active: Bool) {
        let seconds = Int(floor(end.timeIntervalSince1970) - floor(start.timeIntervalSince1970))
        guard seconds > 0 else { return }
        let label = timeState?.current.label.labelDate ?? Calendar.current.startOfDay(for: end)
        var entry = pending[label] ?? (active: 0, idle: 0)
        if active { entry.active += seconds } else { entry.idle += seconds }
        pending[label] = entry
    }
    func sampleActivity(from start: Date, to end: Date, active: Bool) async {
        await withCheckedContinuation { continuation in
            queue.async { self.recordSample(from: start, to: end, active: active); continuation.resume() }
        }
    }
    private func releaseTimeSamples() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.boundaryPending = false
                let samples = self.deferredSamples; self.deferredSamples.removeAll(keepingCapacity: true)
                for (start, end, active) in samples { self.recordSample(from: start, to: end, active: active) }
                continuation.resume()
            }
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        let snapshots = pending.map { (day, entry) in
            ActivitySnapshot(day: day, activeSeconds: entry.active, idleSeconds: entry.idle, assignment: timeState?.current, epoch: timeEpoch)
        }
        pending.removeAll(keepingCapacity: true)
        onFlush?(snapshots)
    }

    var timeHooks: TimeProducerHooks {
        TimeProducerHooks(install: { [weak self] state, epoch in
            await self?.setTimeState(state, epoch: epoch)
        }, seal: { [weak self] boundary, persist in
            guard let self else { throw RuntimeStoreWriter.TimeWriteError.saveFailed }
            let snapshots: [ActivitySnapshot] = await withCheckedContinuation { continuation in
                self.queue.async {
                    self.boundaryPending = true
                    let values = self.pending.map { day, entry in
                        ActivitySnapshot(day: day, activeSeconds: entry.active, idleSeconds: entry.idle,
                                         assignment: self.timeState?.current ?? boundary.oldAssignment, epoch: boundary.epoch - 1)
                    }
                    self.pending.removeAll(keepingCapacity: true)
                    let cutoff = boundary.observation.instant
                    let previous = self.timeState?.current ?? boundary.oldAssignment
                    let lower = self.segmentStart ?? self.timeState?.lastObservedAt ?? cutoff
                    if cutoff > lower {
                        self.sealedSegments.append((lower, cutoff, previous))
                    }
                    self.sealedSegments.removeAll { $0.end <= cutoff.addingTimeInterval(-Self.sampleIntervalSeconds) }
                    self.segmentStart = cutoff
                    self.timeState = boundary.advance.state; self.timeEpoch = boundary.epoch
                    continuation.resume(returning: values)
                }
            }
            return try await persist(.activity(snapshots), UUID())
        }, release: { [weak self] in await self?.releaseTimeSamples() })
    }
    private func setTimeState(_ state: DayTrackerState, epoch: Int64) async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.segmentStart == nil { self.segmentStart = state.lastObservedAt }
                self.timeState = state; self.timeEpoch = epoch; continuation.resume()
            }
        }
    }
}
