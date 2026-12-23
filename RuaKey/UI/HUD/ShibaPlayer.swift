import SwiftUI
import ImageIO

// MARK: - 精灵表

/// 柴犬精灵表：512×1152 = 4 列 × 9 行、每格 128px、脚底基线对齐。
/// 一次切成 36 张 128px 帧(空格 r08c03=30、头像 r09c04=35 也切,只是不进任何动作组)。
enum ShibaSheet {
    static let cols = 4, rows = 9, cell = 128

    /// (行,列) 1-indexed → 帧序号 0..35。
    static func idx(_ r: Int, _ c: Int) -> Int { (r - 1) * cols + (c - 1) }

    // 按资源名缓存(赤/白/黑三张表各切一次)。
    @MainActor private static var cache: [String: [CGImage]] = [:]
    @MainActor static func frames(_ name: String) -> [CGImage] {
        if let c = cache[name] { return c }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return [] }
        var out: [CGImage] = []
        for r in 0..<rows {
            for c in 0..<cols {
                // CGImage.cropping 用左上角原点像素坐标 —— r 从上往下。
                let rect = CGRect(x: c * cell, y: r * cell, width: cell, height: cell)
                if let f = sheet.cropping(to: rect) { out.append(f) }
            }
        }
        cache[name] = out
        return out
    }
}

/// 一组动作：帧序列 + 每帧基准时长(ms)。
struct ShibaAnim: Equatable {
    let frames: [Int]
    let baseFrameMS: Double

    /// 活跃/响应池:四方向走 + 向右奔跑(源真 `design/shiba-sprites/柴犬动作分组说明.md`)。
    static let runPool: [ShibaAnim] = [
        ShibaAnim(frames: [ShibaSheet.idx(1,1), ShibaSheet.idx(1,2), ShibaSheet.idx(1,3), ShibaSheet.idx(1,4)], baseFrameMS: 120), // 正面走
        ShibaAnim(frames: [ShibaSheet.idx(2,1), ShibaSheet.idx(2,2), ShibaSheet.idx(2,3), ShibaSheet.idx(2,4)], baseFrameMS: 120), // 向右走
        ShibaAnim(frames: [ShibaSheet.idx(3,1), ShibaSheet.idx(3,2), ShibaSheet.idx(3,3), ShibaSheet.idx(3,4)], baseFrameMS: 120), // 背面走
        ShibaAnim(frames: [ShibaSheet.idx(4,1), ShibaSheet.idx(4,2), ShibaSheet.idx(4,3), ShibaSheet.idx(4,4)], baseFrameMS: 120), // 向左走
        ShibaAnim(frames: [ShibaSheet.idx(9,1), ShibaSheet.idx(9,2), ShibaSheet.idx(9,3), ShibaSheet.idx(9,2)], baseFrameMS: 90),  // 向右奔跑(往返)
    ]

    /// 待机池:正面坐 / 向右坐 / 趴卧。
    static let idlePool: [ShibaAnim] = [
        ShibaAnim(frames: [ShibaSheet.idx(5,3), ShibaSheet.idx(5,4), ShibaSheet.idx(7,4)], baseFrameMS: 340),                     // 正面坐姿待机
        ShibaAnim(frames: [ShibaSheet.idx(7,1), ShibaSheet.idx(7,2), ShibaSheet.idx(7,3), ShibaSheet.idx(7,2)], baseFrameMS: 340),// 向右坐姿待机(往返)
        ShibaAnim(frames: [ShibaSheet.idx(8,1), ShibaSheet.idx(8,2)], baseFrameMS: 600),                                          // 趴卧待机
    ]
}

// MARK: - 逐帧驱动器（状态机）

/// 柴犬帧动画驱动器:按下一帧 / 状态切换的实际时刻安排一次性计时器。两态——
/// **活跃**:随 KPM 提速的跑动(KPM 越高越快);**待机**:停手超过 idleThreshold 秒后的慢速坐/趴。
/// **每次进入一个态,从该态的池里随机挑一组动作、整段只播它**;下次再进这个态才重挑(可能同款,纯随机)。
@MainActor @Observable
final class ShibaPlayer {
    private(set) var frameIndex = 0        // 当前显示的帧序号(0..35)
    var speedKPM = 0 {
        didSet { if speedKPM != oldValue { reschedulePlayback() } }
    }
    var previewMode = false {              // 设置预览:强制活跃、固定中速、忽略按键/HUD
        didSet { if previewMode != oldValue { reschedulePlayback() } }
    }

    @ObservationIgnored private var frames: [CGImage] = []
    @ObservationIgnored private var anim = ShibaAnim(frames: [0], baseFrameMS: 300)
    @ObservationIgnored private var step = 0            // 在 anim.frames 里的位置
    @ObservationIgnored private var accum: Double = 0   // ms 累加
    @ObservationIgnored private var idle = true
    @ObservationIgnored private var lastKeyAt: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var frozen = false      // reduce-motion
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var scheduledAt: Date?
    @ObservationIgnored private var scheduledPhase: PlaybackPhase?

    private enum PlaybackPhase {
        case idle
        case preview
        case running(baseSpeed: Double, lastKeyAt: Date)
    }

    /// 停手超过这么久 → 待机。ponytail: 4s —— 够短能停手就坐下、够长不会在打字间隙误坐;要更黏/更活就调这一个数。
    static let idleThreshold: Double = 4

    var currentFrame: CGImage? { frames.indices.contains(frameIndex) ? frames[frameIndex] : nil }

    func configure(sheet: String, reduceMotion: Bool) {
        cancelScheduledTimer()
        frames = ShibaSheet.frames(sheet)
        frozen = reduceMotion
        idle = wantIdle()
        pickAnim()
        scheduleNextEvent()
    }

    /// 一次按键:记录时刻;若正在待机就立刻起身跑动。
    func noteKeystroke() {
        settleScheduledProgress()
        cancelScheduledTimer()
        consumeFinishedFrames()
        lastKeyAt = Date()
        if idle { idle = false; pickAnim() }
        scheduleNextEvent()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        reconcileState()
        scheduleNextEvent()
    }

    func stop() {
        guard isRunning else { return }
        settleScheduledProgress()
        cancelScheduledTimer()
        consumeFinishedFrames()
        isRunning = false
    }

    // teardown 时 hosting view 直接 dealloc、onChange/onDisappear 不来,deinit 兜底防 timer 泄漏。
    deinit { timer?.invalidate() }

    private func wantIdle() -> Bool {
        if previewMode { return false }
        guard let last = lastKeyAt else { return true }   // 从没按过 → 待机(坐着)
        return Date().timeIntervalSince(last) > Self.idleThreshold
    }

    private func reconcileState() {
        let nowIdle = wantIdle()
        if nowIdle != idle { idle = nowIdle; pickAnim() }   // 态切换 → 换池重挑
    }

    /// KPM / 预览状态变化时，先按旧速率结算已播放进度，再重排下一帧或待机切换。
    private func reschedulePlayback() {
        guard isRunning else { return }
        settleScheduledProgress()
        cancelScheduledTimer()
        reconcileState()
        consumeFinishedFrames()
        scheduleNextEvent()
    }

    private func scheduleNextEvent() {
        guard isRunning, !frozen, frames.count > 1, !anim.frames.isEmpty else { return }
        reconcileState()
        consumeFinishedFrames()

        let now = Date()
        let phase = playbackPhase()
        let remainingMS = max(anim.baseFrameMS - accum, 0.001)
        let frameDelay = delayToConsume(remainingMS, in: phase, from: now)
        let stateDelay = delayToIdleTransition(in: phase, from: now)
        guard let delay = [frameDelay, stateDelay].compactMap({ $0 }).min() else { return }

        scheduledAt = now
        scheduledPhase = phase
        let t = Timer(timeInterval: max(delay, 0.001), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.eventTimerFired() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func eventTimerFired() {
        timer = nil
        settleScheduledProgress()
        reconcileState()
        consumeFinishedFrames()
        scheduleNextEvent()
    }

    private func settleScheduledProgress() {
        guard let scheduledAt, let scheduledPhase else { return }
        accum += progressMS(from: scheduledAt, to: Date(), in: scheduledPhase)
        self.scheduledAt = nil
        self.scheduledPhase = nil
    }

    private func cancelScheduledTimer() {
        timer?.invalidate()
        timer = nil
        scheduledAt = nil
        scheduledPhase = nil
    }

    private func consumeFinishedFrames() {
        guard !anim.frames.isEmpty, anim.baseFrameMS > 0 else { return }
        let cycleMS = Double(anim.frames.count) * anim.baseFrameMS
        if cycleMS > 0, accum >= cycleMS {
            accum.formTruncatingRemainder(dividingBy: cycleMS)
        }
        var guardSteps = 0
        while accum + 0.01 >= anim.baseFrameMS, guardSteps < anim.frames.count {
            accum = max(0, accum - anim.baseFrameMS)
            advanceFrame()
            guardSteps += 1
        }
    }

    private func playbackPhase() -> PlaybackPhase {
        if previewMode { return .preview }
        if idle { return .idle }
        guard let lastKeyAt else { return .idle }
        return .running(baseSpeed: runBaseSpeed(), lastKeyAt: lastKeyAt)
    }

    /// 算出当前帧还需的动画进度何时耗尽；跑动阶段的速度随停手时间线性回落，用二分积分求时刻。
    private func delayToConsume(_ remainingMS: Double, in phase: PlaybackPhase,
                                from now: Date) -> TimeInterval? {
        switch phase {
        case .idle:
            return remainingMS / 1_000
        case .preview:
            return remainingMS / (1.4 * 1_000)
        case .running(_, let lastKeyAt):
            let untilIdle = max(0, Self.idleThreshold - now.timeIntervalSince(lastKeyAt))
            guard progressMS(from: now, to: now.addingTimeInterval(untilIdle), in: phase) + 0.01
                    >= remainingMS else { return nil }
            var low: TimeInterval = 0
            var high = untilIdle
            for _ in 0..<20 {
                let mid = (low + high) / 2
                if progressMS(from: now, to: now.addingTimeInterval(mid), in: phase) >= remainingMS {
                    high = mid
                } else {
                    low = mid
                }
            }
            return high
        }
    }

    private func delayToIdleTransition(in phase: PlaybackPhase, from now: Date) -> TimeInterval? {
        guard case .running(_, let lastKeyAt) = phase else { return nil }
        return max(0, Self.idleThreshold - now.timeIntervalSince(lastKeyAt))
    }

    private func progressMS(from start: Date, to end: Date, in phase: PlaybackPhase) -> Double {
        let elapsed = max(0, end.timeIntervalSince(start))
        switch phase {
        case .idle:
            return elapsed * 1_000
        case .preview:
            return elapsed * 1.4 * 1_000
        case .running(let baseSpeed, let lastKeyAt):
            let a = min(max(start.timeIntervalSince(lastKeyAt), 0), Self.idleThreshold)
            let b = min(max(end.timeIntervalSince(lastKeyAt), a), Self.idleThreshold)
            return baseSpeed * (runSpeedIntegral(b) - runSpeedIntegral(a)) * 1_000
        }
    }

    /// ∫ max(0.35, 1 - t/idleThreshold) dt，用于保持旧 60Hz 驱动器的平滑减速语义。
    private func runSpeedIntegral(_ time: TimeInterval) -> Double {
        let t = min(max(time, 0), Self.idleThreshold)
        let linearEnd = Self.idleThreshold * 0.65
        let linearArea = linearEnd - linearEnd * linearEnd / (2 * Self.idleThreshold)
        if t <= linearEnd {
            return t - t * t / (2 * Self.idleThreshold)
        }
        return linearArea + (t - linearEnd) * 0.35
    }

    private func runBaseSpeed() -> Double {
        let t = min(max(Double(speedKPM) / 300.0, 0), 1)
        return 0.7 + (2.2 - 0.7) * t
    }

    /// 循环当前这一组(往返序列已编码在 frames 里),态内不换组。
    private func advanceFrame() {
        step = (step + 1) % anim.frames.count
        frameIndex = anim.frames[step]
    }

    /// 进入某个态时随机挑一组,整段状态期间只播这一组(只在态切换 / 起身时调)。
    private func pickAnim() {
        let pool = idle ? ShibaAnim.idlePool : ShibaAnim.runPool
        anim = pool.randomElement() ?? pool[0]
        step = 0
        frameIndex = anim.frames.first ?? 0
        accum = 0
    }

}

// MARK: - HUD「Funny」块（shiba）

/// HUD Funny 块的 shiba 分支:随打字跑动、停手坐/趴。未监听定格调暗、reduce-motion 定格。
struct ShibaFunnyBlock: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player = ShibaPlayer()

    var body: some View {
        shibaImage(player)
            .frame(width: 56, height: 56)
            .opacity(app.isKeyboardListening ? 1 : 0.4)
            .onAppear {
                player.configure(sheet: app.funnyArt.resourceName, reduceMotion: reduceMotion)
                player.speedKPM = app.liveKPM
                syncRunning()
            }
            .onDisappear { player.stop() }
            // HUD 隐藏只是 orderOut,onDisappear 不触发 —— 计时器由 hudActive 起停,免后台继续逐帧调度(同 GIF)。
            .onChange(of: app.hudActive) { syncRunning() }
            .onChange(of: app.liveKeyTick) { player.noteKeystroke() }   // 每次按键 → 起身/续跑
            .onChange(of: app.liveKPM) { player.speedKPM = app.liveKPM }
            .onChange(of: app.isMonitoring) { syncRunning() }
            .onChange(of: app.keyboardMonitorStatus) { syncRunning() }
            .onChange(of: app.funnyArt) { player.configure(sheet: app.funnyArt.resourceName, reduceMotion: reduceMotion); syncRunning() }
            .onChange(of: reduceMotion) { player.configure(sheet: app.funnyArt.resourceName, reduceMotion: reduceMotion); syncRunning() }
    }

    private func syncRunning() {
        if app.hudActive && app.isKeyboardListening { player.start() } else { player.stop() }
    }
}

/// Settings ▸ HUD 预览的 shiba 分支:强制活跃、固定中速循环跑,让用户挑 art 时看得见动画。
// ponytail: 预览只演跑动(不演坐/趴),够看清是哪个 art;要预览也轮播待机再加个 previewMode 计时切态。
struct ShibaArtPreview: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player = ShibaPlayer()

    var body: some View {
        shibaImage(player)
            .onAppear {
                player.previewMode = true
                player.configure(sheet: app.funnyArt.resourceName, reduceMotion: reduceMotion)
                player.start()
            }
            .onDisappear { player.stop() }
            .onChange(of: app.funnyArt) { player.configure(sheet: app.funnyArt.resourceName, reduceMotion: reduceMotion); player.start() }
            .onChange(of: reduceMotion) { player.configure(sheet: app.funnyArt.resourceName, reduceMotion: reduceMotion); player.start() }
    }
}

/// 两个 shiba 视图共用的帧渲染。currentFrame 是 @MainActor 隔离的,故本函数也标 @MainActor(只由 View body 调)。
@MainActor @ViewBuilder
private func shibaImage(_ player: ShibaPlayer) -> some View {
    if let frame = player.currentFrame {
        Image(decorative: frame, scale: 1.0, orientation: .up)
            .resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
    } else {
        Color.clear
    }
}

// MARK: - Funny 分发器（GIF 类 vs shiba）

/// HUD Funny 模块入口:按选中的 art 分发到 GIF 播放器或 shiba 状态机。
struct FunnyBlock: View {
    @Environment(AppState.self) private var app
    var body: some View {
        if app.funnyArt.isShiba { ShibaFunnyBlock() } else { GIFFunnyBlock() }
    }
}

/// Settings ▸ HUD 预览入口:同样按 art 分发。
struct FunnyArtPreview: View {
    @Environment(AppState.self) private var app
    var body: some View {
        if app.funnyArt.isShiba { ShibaArtPreview() } else { GIFFunnyArtPreview() }
    }
}

#if DEBUG
enum ShibaSelfCheck {
    static func run() {
        assert(ShibaSheet.idx(1, 1) == 0)
        assert(ShibaSheet.idx(9, 3) == 34)
        let used = (ShibaAnim.runPool + ShibaAnim.idlePool).flatMap(\.frames)
        assert(used.allSatisfy { (0...35).contains($0) })
        assert(!used.contains(30) && !used.contains(35))   // 空格 / 头像不进动作组
        assert(!ShibaAnim.runPool.isEmpty && !ShibaAnim.idlePool.isEmpty)
    }
}
#endif
