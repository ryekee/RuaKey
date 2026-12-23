import Foundation
import AppKit

/// 前台 app 上下文。隐私边界：只读 bundle identifier 和 localizedName，
/// 永远不读窗口标题 / 任何 URL / 任何用户输入。
struct AppContext: Equatable, Sendable {
    let bundleID: String
    let displayName: String

    static let unknown = AppContext(bundleID: "unknown", displayName: "Unknown")
}

/// 监听前台 app 切换。订阅 `didActivateApplicationNotification` 拿到大多数切换，
/// 1 秒轮询 `frontmostApplication` 兜底（某些场景 notification 会漏）。
///
/// 不需要 Accessibility 权限——`frontmostApplication` 是 NSWorkspace 公开 API。
final class AppContextWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.ryekee.RuaKey.appContext")
    private var timer: DispatchSourceTimer?
    private var observer: NSObjectProtocol?
    private(set) var currentContext: AppContext?
    private(set) var isRunning = false

    /// 当前前台 app 的「进入时间」——一旦切走，flush 出来的 ActivityWindow 用这个算时长。
    private var currentStart: Date?
    private var timeState: DayTrackerState?
    private var timeEpoch: Int64 = 0
    private var timeSegmentStart: Date?
    private var boundaryPending = false
    private var deferredContexts: [(AppContext, BriefInstant)] = []
    private let wallNow: @Sendable () -> Date
    private var stoppedAt: Date?

    init(now: @escaping @Sendable () -> Date = { Date() }) { wallNow = now }
    var onTimeBoundaryNeeded: (@Sendable (DayObservation, Int64) -> Void)?

    /// 一段连续的前台 app 占用窗口，flush 时按 bundleID 聚合 5 秒桶。
    struct ForegroundWindow: Sendable {
        let bundleID: String
        let displayName: String
        let startedAt: Date
        let endedAt: Date
        var assignment: DayAssignment? = nil
        var epoch: Int64 = 0
        var segmentStart: Date?
        var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
    }
    private var pendingWindows: [ForegroundWindow] = []

    var onTimedChange: ((AppContext, BriefInstant) -> Void)?
    var onChange: ((AppContext) -> Void)?
    var onFlush: (([ForegroundWindow]) -> Void)?

    func start() {
        // 订阅切换 notification（NSWorkspace 的 NotificationCenter 是 main-thread-affined）。
        // 注册/注销统一在 main 上排队、且直接从 start()/stop() 本体入队——main FIFO 保证
        // 与调用顺序一致,start→立即 stop 不会留下注册晚于注销、永不移除的孤儿 observer。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.observer == nil else { return }
            self.observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.queue.async { self?.captureFrontmost() }
            }
        }
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.isRunning else { return }
            self.isRunning = true
            self.stoppedAt = nil
            // 先取一次当前 frontmost
            self.captureFrontmost()
            // 兜底：5 秒低频轮询（主路径由 didActivateApplicationNotification 即时触发）；
            // 每 60 秒（12×5s）强制 flush 一次，把一直在前台的 app 累积时长冲入数据库。
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 5, repeating: 5.0, leeway: .seconds(1))
            var tickCount = 0
            t.setEventHandler { [weak self] in
                guard let self else { return }
                self.captureFrontmost()
                tickCount += 1
                if tickCount >= 12 && !self.boundaryPending {
                    tickCount = 0
                    // 60 秒强制结算一次：关闭当前窗口、推空 pending、再开个新窗口。
                    let now = self.wallNow()
                    self.closeCurrentWindow(at: now)
                    self.flush()
                    if let ctx = self.currentContext {
                        self.currentStart = now
                        _ = ctx
                    }
                }
            }
            t.resume()
            self.timer = t
        }
    }

    /// `completion` 在 watcher 队列上、最后一次 flush(onFlush 已同步调完)**之后**执行——
    /// 给退出排水一个可靠的完成屏障(见 `AppState.drainBeforeTerminate`,以前只能靠 sleep 猜)。
    func stop(finalizeWindow: Bool = true, _ completion: (@Sendable () -> Void)? = nil) {
        let cutoff = wallNow()
        queue.async { [weak self] in
            guard let self else { completion?(); return }
            self.timer?.cancel()
            self.timer = nil
            if self.stoppedAt == nil { self.stoppedAt = cutoff }
            if finalizeWindow { self.finishStoppedWindowIfReady() }
            self.flush()
            self.isRunning = false
            completion?()
        }
        // 注销与注册同在 main 上排队(FIFO):start 的注册 block 必然先于这里执行,
        // 不存在「读到 nil → observer 永不移除」的窗口。
        DispatchQueue.main.async { [weak self] in
            guard let self, let observer = self.observer else { return }
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
    }

    /// 偷一次 NSWorkspace.shared.frontmostApplication 然后看是否切走。
    private func captureFrontmost() {
        guard isRunning else { return }   // stop 后残留的 notification/timer 不再驱动写库
        let app = NSWorkspace.shared.frontmostApplication
        let ctx: AppContext
        if let app, let bid = app.bundleIdentifier {
            ctx = AppContext(
                bundleID: bid,
                displayName: app.localizedName ?? bid
            )
        } else {
            ctx = .unknown
        }
        let observedAt = BriefInstant(wall: wallNow(), monotonic: ProcessInfo.processInfo.systemUptime)
        // Direct timed queue path; the UI callback below is not a second attribution source.
        onTimedChange?(ctx, observedAt)
        acceptContext(ctx, at: observedAt)
    }

    private func acceptContext(_ ctx: AppContext, at observedAt: BriefInstant) {
        if let state = timeState, boundaryPending || observedAt.wall >= state.nextBoundary {
            deferredContexts.append((ctx, observedAt))
            if !boundaryPending {
                boundaryPending = true
                onTimeBoundaryNeeded?(.clockTick(at: state.nextBoundary, context: state.current.context), timeEpoch)
            }
            return
        }
        if currentContext != ctx {
            let now = observedAt.wall
            closeCurrentWindow(at: now)
            currentContext = ctx
            currentStart = now
            onChange?(ctx)
            // 攒太多就提前冲一次(定期 flush 由 timer 的 60s 结算分支负责)。
            if pendingWindows.count >= 32 {
                flush()
            }
        } else if currentStart == nil {
            currentStart = observedAt.wall
        }
    }

    private func closeCurrentWindow(at endedAt: Date) {
        guard let ctx = currentContext, let start = currentStart else { return }
        let window = ForegroundWindow(
            bundleID: ctx.bundleID,
            displayName: ctx.displayName,
            startedAt: start,
            endedAt: endedAt,
            assignment: timeState?.current, epoch: timeEpoch, segmentStart: timeSegmentStart
        )
        if window.duration >= 1 || (timeState != nil && window.duration > 0) {
            pendingWindows.append(window)
        }
        currentStart = nil
    }

    private func flush() {
        guard !pendingWindows.isEmpty else { return }
        let snapshot = pendingWindows
        pendingWindows.removeAll(keepingCapacity: true)
        onFlush?(snapshot)
    }

    var timeHooks: TimeProducerHooks {
        TimeProducerHooks(install: { [weak self] state, epoch in
            await self?.setTimeState(state, epoch: epoch)
        }, seal: { [weak self] boundary, persist in
            guard let self else { throw RuntimeStoreWriter.TimeWriteError.saveFailed }
            let windows: [ForegroundWindow] = await withCheckedContinuation { continuation in
                self.queue.async {
                    self.boundaryPending = true
                    self.closeCurrentWindow(at: min(boundary.observation.instant, self.stoppedAt ?? boundary.observation.instant))
                    let values = self.pendingWindows
                    self.pendingWindows.removeAll(keepingCapacity: true)
                    self.timeState = boundary.advance.state; self.timeEpoch = boundary.epoch
                    self.timeSegmentStart = boundary.observation.instant
                    if self.currentContext != nil, self.stoppedAt.map({ boundary.observation.instant < $0 }) ?? true {
                        self.currentStart = boundary.observation.instant
                    }
                    continuation.resume(returning: values)
                }
            }
            return try await persist(.foreground(windows), UUID())
        }, release: { [weak self] in await self?.releaseTimeContexts() })
    }
    private func releaseTimeContexts() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.boundaryPending = false
                let contexts = self.deferredContexts; self.deferredContexts.removeAll(keepingCapacity: true)
                for (context, instant) in contexts { self.acceptContext(context, at: instant) }
                self.finishStoppedWindowIfReady()
                continuation.resume()
            }
        }
    }

    /// The stop cutoff survives catch-up; each seal closes only its own day.
    private func finishStoppedWindowIfReady() {
        guard let cutoff = stoppedAt else { return }
        if let state = timeState, boundaryPending || cutoff >= state.nextBoundary {
            if !boundaryPending {
                boundaryPending = true
                onTimeBoundaryNeeded?(.clockTick(at: state.nextBoundary, context: state.current.context), timeEpoch)
            }
            return
        }
        closeCurrentWindow(at: cutoff)
        flush()
    }

    /// Injects a captured observation without starting NSWorkspace polling.
    func sampleContext(_ context: AppContext, at instant: BriefInstant) async {
        await withCheckedContinuation { continuation in
            queue.async { self.acceptContext(context, at: instant); continuation.resume() }
        }
    }

    private func setTimeState(_ state: DayTrackerState, epoch: Int64) async {
        await withCheckedContinuation { continuation in
            queue.async { self.timeState = state; self.timeEpoch = epoch; self.timeSegmentStart = self.wallNow(); continuation.resume() }
        }
    }
}
