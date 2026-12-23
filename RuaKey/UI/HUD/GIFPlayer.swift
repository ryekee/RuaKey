import SwiftUI
import ImageIO

/// 解出的 GIF：帧 + 每帧时长（秒），等长。
struct GIFFrames {
    let frames: [CGImage]
    let durations: [Double]
}

/// GIF 解码器：用 ImageIO 拆帧，按资源名缓存（只解一次）。
enum GIFLoader {
    @MainActor private static var cache: [String: GIFFrames] = [:]

    @MainActor
    static func load(named name: String) -> GIFFrames? {
        if let hit = cache[name] { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "gif"),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let n = CGImageSourceGetCount(src)
        guard n > 0 else { return nil }
        var frames: [CGImage] = []
        var durations: [Double] = []
        for i in 0..<n {
            guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            frames.append(img)
            durations.append(delay(src, i))
        }
        guard !frames.isEmpty else { return nil }
        let g = GIFFrames(frames: frames, durations: durations)
        cache[name] = g
        return g
    }

    private static func delay(_ src: CGImageSource, _ i: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
              let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else { return 0.1 }
        let d = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return d < 0.011 ? 0.1 : d   // 过小延时按浏览器惯例归 100ms
    }
}

/// 逐帧驱动器：按当前帧的实际结束时间安排一次性计时器，按 speed(kpm) 推进帧。
/// NSImage 动图无法动态调速，所以自管帧序；KPM / 播放状态变化时按已播放进度重排下一帧。
@MainActor @Observable
final class GIFPlayer {
    private(set) var frameIndex = 0
    var live = true {
        didSet { if live != oldValue { reschedulePlayback() } }
    }
    var speedKPM = 0 {
        didSet { if speedKPM != oldValue { reschedulePlayback() } }
    }

    @ObservationIgnored private var frames: [CGImage] = []
    @ObservationIgnored private var durations: [Double] = []
    @ObservationIgnored private var accum: Double = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var frozen = false   // reduce-motion
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var scheduledAt: Date?
    @ObservationIgnored private var scheduledSpeed: Double = 0

    // 调速：KPM 0 → floor，KPM ceiling+ → cap（线性、封顶）。
    private static let floor = 0.5, cap = 4.0, ceiling = 300.0

    var currentFrame: CGImage? { frames.indices.contains(frameIndex) ? frames[frameIndex] : nil }

    func configure(artName: String, reduceMotion: Bool) {
        timer?.invalidate()
        timer = nil
        scheduledAt = nil
        scheduledSpeed = 0
        let g = GIFLoader.load(named: artName)
        frames = g?.frames ?? []
        durations = g?.durations ?? []
        frameIndex = 0
        accum = 0
        frozen = reduceMotion
        scheduleNextFrame()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        scheduleNextFrame()
    }

    func stop() {
        guard isRunning else { return }
        settleScheduledProgress()
        timer?.invalidate()
        timer = nil
        consumeFinishedFrames()
        isRunning = false
    }

    // teardown 时 hosting view 直接 dealloc、onChange/onDisappear 不来,deinit 兜底防 timer 泄漏。
    deinit { timer?.invalidate() }

    private var playbackSpeed: Double? {
        guard live, !frozen, frames.count > 1, speedKPM > 0 else { return nil }
        let t = min(max(Double(speedKPM) / Self.ceiling, 0), 1)
        return Self.floor + (Self.cap - Self.floor) * t
    }

    /// KPM / live 变化时先结算旧速率下已经播放的部分，再按新速率安排一次下一帧。
    private func reschedulePlayback() {
        guard isRunning else { return }
        settleScheduledProgress()
        timer?.invalidate()
        timer = nil
        consumeFinishedFrames()
        scheduleNextFrame()
    }

    private func settleScheduledProgress() {
        guard let scheduledAt else { return }
        accum += max(0, Date().timeIntervalSince(scheduledAt)) * scheduledSpeed
        self.scheduledAt = nil
        scheduledSpeed = 0
    }

    private func scheduleNextFrame() {
        guard isRunning, let speed = playbackSpeed,
              durations.indices.contains(frameIndex) else { return }
        consumeFinishedFrames()
        let remaining = max(durations[frameIndex] - accum, 0.001)
        let interval = max(remaining / speed, 0.001)
        scheduledAt = Date()
        scheduledSpeed = speed
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.frameTimerFired() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func frameTimerFired() {
        timer = nil
        scheduledAt = nil
        scheduledSpeed = 0
        guard isRunning, playbackSpeed != nil,
              durations.indices.contains(frameIndex) else { return }
        // 计时器就是为当前帧边界安排的；主线程迟到时也只跨这一帧，避免卡顿后瞬间跳过整轮。
        accum = durations[frameIndex]
        consumeFinishedFrames()
        scheduleNextFrame()
    }

    private func consumeFinishedFrames() {
        guard frames.count > 1, durations.count == frames.count,
              durations.indices.contains(frameIndex) else { return }
        let cycle = durations.reduce(0, +)
        if cycle > 0, accum >= cycle {
            accum.formTruncatingRemainder(dividingBy: cycle)
        }
        var steps = 0
        while accum >= durations[frameIndex], steps < frames.count {
            accum -= durations[frameIndex]
            frameIndex = (frameIndex + 1) % frames.count
            steps += 1
        }
    }
}

/// HUD「Funny」块（GIF 类 art）：猫敲键盘 GIF，播放速度随 Live KPM 变化。
/// 离线（未监听）定格 + 调暗；reduce-motion 定格单帧。shiba 走 ShibaFunnyBlock，见 `FunnyBlock` 分发器。
struct GIFFunnyBlock: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player = GIFPlayer()

    var body: some View {
        Group {
            if let frame = player.currentFrame {
                Image(decorative: frame, scale: 1.0, orientation: .up)
                    .resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .frame(width: 56, height: 56)
        .opacity(app.isKeyboardListening ? 1 : 0.4)
        .onAppear {
            player.configure(artName: app.funnyArt.resourceName, reduceMotion: reduceMotion)
            player.live = app.isKeyboardListening
            player.speedKPM = app.liveKPM
            syncRunning()
        }
        .onDisappear { player.stop() }
        // HUD 隐藏只是 orderOut(不卸载 SwiftUI 树),onDisappear 不会触发——所以计时器要由
        // hudActive(HUD 是否真正可见)驱动起停,否则一旦开过 Funny,逐帧计时器仍会在后台运行。
        .onChange(of: app.hudActive) { syncRunning() }
        .onChange(of: app.funnyArt) {
            player.configure(artName: app.funnyArt.resourceName, reduceMotion: reduceMotion)
            syncRunning()
        }
        .onChange(of: app.liveKPM) { player.speedKPM = app.liveKPM }
        .onChange(of: app.isMonitoring) { player.live = app.isKeyboardListening; syncRunning() }
        .onChange(of: app.keyboardMonitorStatus) { player.live = app.isKeyboardListening; syncRunning() }
        .onChange(of: reduceMotion) {
            player.configure(artName: app.funnyArt.resourceName, reduceMotion: reduceMotion)
            syncRunning()
        }
    }

    /// 仅在 HUD 真正可见且正在监听时跑计时器(暂停/隐藏即停,猫定格在当前帧)。
    private func syncRunning() {
        if app.hudActive && app.isKeyboardListening { player.start() } else { player.stop() }
    }
}

/// Settings ▸ HUD 的猫预览 —— 始终以固定中速循环播放选中的猫(不随 KPM、不受 HUD 显隐影响),
/// 让用户挑 art 时看得见动画。reduce-motion 下定格单帧。shiba 走 ShibaArtPreview，见 `FunnyArtPreview` 分发器。
struct GIFFunnyArtPreview: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player = GIFPlayer()

    var body: some View {
        Group {
            if let frame = player.currentFrame {
                Image(decorative: frame, scale: 1.0, orientation: .up)
                    .resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .onAppear {
            player.configure(artName: app.funnyArt.resourceName, reduceMotion: reduceMotion)
            player.live = true
            player.speedKPM = 150        // 固定中速,纯预览(不受 §2 的 KPM0 定格影响)
            player.start()
        }
        .onDisappear { player.stop() }
        .onChange(of: app.funnyArt) {
            player.configure(artName: app.funnyArt.resourceName, reduceMotion: reduceMotion)
            player.speedKPM = 150
            player.start()
        }
        .onChange(of: reduceMotion) {
            player.configure(artName: app.funnyArt.resourceName, reduceMotion: reduceMotion)
            player.start()
        }
    }
}
