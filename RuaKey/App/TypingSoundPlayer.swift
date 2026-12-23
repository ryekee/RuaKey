@preconcurrency import AVFoundation
import Foundation

/// 按键音的键类型(决定放哪组样本)。Int raw value 给 play 热路径做轮播游标下标用。
enum KeySoundType: Int, CaseIterable { case alpha, space, enter, backspace, modifier, other }

/// thock 音包 config.json 的最小解码 —— 我们只用 metadata + sounds。
/// sounds 用语义键(default/space/enter/backspace),每键含 down/up 文件名数组,与本引擎天然对齐。
private struct ThockPackConfig: Decodable {
    struct Meta: Decodable { let name: String; let author: String?; let supportsKeyUp: Bool? }
    struct KeySound: Decodable { let down: [String]; let up: [String]? }
    let metadata: Meta
    let sounds: [String: KeySound]
}

/// 机械键盘按键音播放器。AVAudioEngine + 一池 player node(预加载 PCM buffer),低延迟复音。
///
/// **关键:不走 @MainActor。** `play` 直接在 HID 回调线程上调用并 `scheduleBuffer`,
/// 避免「按键 → Task@MainActor → 排队等 UI/KPM/HUD」带来的可闻延迟。可变状态用 `NSLock` 保护,
/// 引擎在启用时预热好(`start()`),所以正常打字时 `play` 只是取 buffer + 排程,零跳转。
final class TypingSoundPlayer: @unchecked Sendable {
    static let shared = TypingSoundPlayer()

    /// 音包清单(id ↔ 展示名,与 Resources/Sounds/<id>/ 对齐)。Settings 和菜单栏共用,加/删包改这一处。
    static let packs: [(id: String, name: String)] = [
        ("alpaca", "Alpaca"), ("black_abs", "Black ABS"), ("black_pbt", "Black PBT"),
        ("blue_abs", "Blue ABS"), ("blue_pbt", "Blue PBT"), ("box_navy", "Box Navy"),
        ("brown_abs", "Brown ABS"), ("brown_pbt", "Brown PBT"), ("buckling_spring", "Buckling Spring"),
        ("cream", "Cream"), ("crystal_purple", "Crystal Purple"), ("holy_panda", "Holy Panda"),
        ("ink_black", "Ink Black"), ("ink_red", "Ink Red"), ("oreo", "Oreo"),
        ("purple_hybrid_pbt", "Purple Hybrid PBT"), ("red_abs", "Red ABS"),
        ("red_pbt", "Red PBT"), ("skcm_blue", "SKCM Blue"), ("turquoise_tealios", "Turquoise Tealios"),
        ("unknown", "Unknown"), ("webdevcody_unknown", "Unknown 2"),
    ]

    static let defaultPackID = "cream"

    /// Saved preferences may reference a sound pack removed in an update.
    static func restoredPackID(_ savedID: String?) -> String {
        guard let savedID, packs.contains(where: { $0.id == savedID }) else { return defaultPackID }
        return savedID
    }

    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    private let lock = NSLock()
    /// 加载/启停的后台串行队列 —— 解码 WAV、冷启引擎都不上主线程,更不上 HID 线程。
    private let workQueue = DispatchQueue(label: "com.ryekee.RuaKey.typing-sound", qos: .userInitiated)

    // —— lock 保护 ——
    private var press: [KeySoundType: [AVAudioPCMBuffer]] = [:]
    private var release: [KeySoundType: [AVAudioPCMBuffer]] = [:]
    // 每组轮播游标,下标 = (type.rawValue << 1) | isDown —— 曾用 "\(isDown)-\(type)" 字符串键,
    // 每键在锁内走一遍 String(describing:) 反射 + 堆分配,跟"零延迟 play"的设计目标相悖。
    private var rr = [Int](repeating: 0, count: KeySoundType.allCases.count << 1)
    private var nextNode = 0
    private var started = false
    private var wantsRunning = false             // 用户开着按键音(start/stop 设置);引擎被系统停掉后据此重启
    private var restartPending = false           // 防止 play 失败路径每键都排一个重启任务
    private var requestedPack: String?           // 最近一次请求加载的包(去重 + 加载竞态判定)
    // ——————————————

    /// 统一画布格式 —— 所有样本转到这个格式,player node 也按它连到 mixer,避免格式不匹配崩溃。
    private let canvas = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    var muteModifiers = false                     // 纯 Bool,切换瞬间最多漏/多一击,无害
    var volume: Float = 0.8 { didSet { engine.mainMixerNode.outputVolume = max(0, min(1, volume)) } }
    private(set) var loadedPack: String?

    private init() {
        for _ in 0..<12 {
            let p = AVAudioPlayerNode()
            players.append(p)
            engine.attach(p)
            engine.connect(p, to: engine.mainMixerNode, format: canvas)
        }
        engine.mainMixerNode.outputVolume = volume
        // 输出设备变化(连 AirPods/插耳机)时系统会停掉引擎;不处理的话 `started` 滞留 true,
        // 按键音从此永久哑掉。收到通知就在后台队列按需重启。
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.workQueue.async {
                self.lock.lock()
                self.started = false              // 引擎已被系统停掉
                let wants = self.wantsRunning
                self.lock.unlock()
                if wants { self.startEngineOnQueue() }
            }
        }
    }

    // MARK: - 键类型映射(HID keyboard 页,自包含,不依赖 HIDUsageMapper)

    static func soundType(usagePage: UInt32, usage: UInt32) -> KeySoundType {
        guard usagePage == 0x07 else { return .other }      // Keyboard/Keypad 页
        switch usage {
        case 0x2C:          return .space                   // Spacebar
        case 0x28, 0x58:    return .enter                   // Return, Keypad Enter
        case 0x2A:          return .backspace               // Delete (Backspace)
        case 0xE0...0xE7:   return .modifier                // L/R Ctrl/Shift/Alt/GUI
        default:            return .alpha
        }
    }

    // MARK: - 音包加载

    /// 加载 Resources/Sounds/<packID>/config.json(thock 格式)。**异步**:解码丢后台串行队列
    /// (一包几十个 WAV 读取+重采样,不能堵主线程),最后只在锁内换指针。重复请求同一包直接去重。
    func loadPack(_ packID: String) {
        lock.lock()
        let duplicate = (requestedPack == packID)
        requestedPack = packID
        lock.unlock()
        guard !duplicate else { return }
        workQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); let want = self.requestedPack; self.lock.unlock()
            guard want == packID else { return }   // 期间又切了别的包,这次作废
            guard let cfgURL = Bundle.main.url(forResource: "config", withExtension: "json",
                                               subdirectory: "Sounds/\(packID)"),
                  let data = try? Data(contentsOf: cfgURL),
                  let cfg = try? JSONDecoder().decode(ThockPackConfig.self, from: data)
            else {
                // 失败必须清掉 requestedPack,否则下次再选同一包被 dedup 直接吞掉,
                // 损坏的包就永久无声、无法重试。
                self.lock.lock()
                if self.requestedPack == packID { self.requestedPack = nil }
                self.lock.unlock()
                NSLog("TypingSoundPlayer: failed to load pack '%@' (missing/bad config.json)", packID)
                return
            }
            let dir = cfgURL.deletingLastPathComponent()
            let newPress = self.buildGroups(cfg, dir: dir, up: false)
            let newRelease = self.buildGroups(cfg, dir: dir, up: true)
            self.lock.lock()
            if self.requestedPack == packID {
                self.press = newPress; self.release = newRelease
                self.rr = [Int](repeating: 0, count: KeySoundType.allCases.count << 1)
                self.loadedPack = packID
            }
            self.lock.unlock()
        }
    }

    private func buildGroups(_ cfg: ThockPackConfig, dir: URL, up: Bool) -> [KeySoundType: [AVAudioPCMBuffer]] {
        func load(_ key: String) -> [AVAudioPCMBuffer] {
            guard let ks = cfg.sounds[key] else { return [] }
            let names = up ? (ks.up ?? []) : ks.down
            return names.compactMap { buffer(dir.appendingPathComponent($0)) }
        }
        let def = load("default")
        let space = load("space"), enter = load("enter"), back = load("backspace")
        return [
            .alpha:     def,
            .other:     def,
            .modifier:  def,
            .space:     space.isEmpty ? def : space,
            .enter:     enter.isEmpty ? def : enter,
            .backspace: back.isEmpty ? def : back,
        ]
    }

    /// 读音频文件 → 转成 canvas 格式的 PCM buffer。
    private func buffer(_ url: URL) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let src = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0,
              let srcBuf = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: frames),
              (try? file.read(into: srcBuf)) != nil
        else { return nil }

        if src.sampleRate == canvas.sampleRate, src.channelCount == canvas.channelCount,
           src.commonFormat == canvas.commonFormat {
            return srcBuf
        }
        guard let conv = AVAudioConverter(from: src, to: canvas) else { return nil }
        let cap = AVAudioFrameCount(Double(frames) * canvas.sampleRate / src.sampleRate) + 2_048
        guard let dst = AVAudioPCMBuffer(pcmFormat: canvas, frameCapacity: cap) else { return nil }
        var fed = false
        var convErr: NSError?
        let status = conv.convert(to: dst, error: &convErr) { _, inputStatus in
            if fed { inputStatus.pointee = .noDataNow; return nil }
            fed = true; inputStatus.pointee = .haveData; return srcBuf
        }
        guard convErr == nil, status == .haveData || status == .inputRanDry, dst.frameLength > 0 else { return nil }
        return dst
    }

    // MARK: - 引擎启停

    /// 用户启用按键音 → 标记常驻 + 后台预热引擎(冷启可达百 ms 级,不上主线程)。
    /// 预热完成前的几击只是没声音,不会阻塞 HID 线程。
    func start() {
        lock.lock(); wantsRunning = true; lock.unlock()
        workQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); let wants = self.wantsRunning; self.lock.unlock()
            if wants { self.startEngineOnQueue() }
        }
    }

    /// 关闭后引擎**延迟几秒再真正停**:立即停的话,快速「关-开」(手滑/试效果)会让重开
    /// 撞上一次完整冷启,冷启完成前的头几击被静默丢掉——听感就是"重开后丢音"。宽限期内
    /// 重新打开 → 引擎根本没停过,零冷启零丢音;宽限期内无键即无声,只是 audio I/O 多跑
    /// 几秒。多次快速 toggle 会排多个延迟检查,都有 `wantsRunning` 守卫 + 停机幂等,无害。
    private static let stopGraceSeconds: TimeInterval = 3

    func stop() {
        lock.lock(); wantsRunning = false; lock.unlock()
        workQueue.asyncAfter(deadline: .now() + Self.stopGraceSeconds) { [weak self] in
            guard let self else { return }
            self.lock.lock(); let wants = self.wantsRunning; self.lock.unlock()
            if !wants { self.stopEngineOnQueue() }
        }
    }

    /// **只在 workQueue 上调用。** 引擎冷启(百 ms 级)在锁外进行——曾经在锁内启动,
    /// HID 线程的 `play()` 第一行 `lock.lock()` 会卡同样久,打字瞬间被冻住。
    /// workQueue 是串行队列,引擎调用天然互斥,锁只圈标志位。
    @discardableResult
    private func startEngineOnQueue() -> Bool {
        lock.lock(); let already = started; lock.unlock()
        if already { return true }
        engine.prepare()
        do {
            try engine.start()
            players.forEach { $0.play() }
            lock.lock(); started = true; lock.unlock()
            return true
        } catch {
            lock.lock(); started = false; lock.unlock()
            return false
        }
    }

    /// **只在 workQueue 上调用。** 同上,引擎停止在锁外。
    private func stopEngineOnQueue() {
        lock.lock()
        let running = started
        started = false
        lock.unlock()
        guard running else { return }
        players.forEach { $0.stop() }
        engine.stop()
    }

    // MARK: - 播放(HID 线程直接调,零主 actor 跳转)

    /// **绝不在调用线程上启动引擎**(HID 线程上冷启会拖延所有后续按键)。
    /// 引擎没就绪就丢掉这一声,必要时丢个后台重启任务补救。
    func play(type: KeySoundType, isDown: Bool) {
        if muteModifiers, type == .modifier { return }
        lock.lock()
        guard started else {
            let needRestart = wantsRunning && !restartPending
            if needRestart { restartPending = true }
            lock.unlock()
            if needRestart {
                workQueue.async { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    self.restartPending = false
                    let wants = self.wantsRunning
                    self.lock.unlock()
                    if wants { self.startEngineOnQueue() }
                }
            }
            return
        }
        let table = isDown ? press : release
        guard let arr = table[type], !arr.isEmpty else { lock.unlock(); return }
        let slot = (type.rawValue << 1) | (isDown ? 1 : 0)
        let i = rr[slot] % arr.count
        rr[slot] = i + 1
        let buf = arr[i]
        let node = players[nextNode % players.count]
        nextNode += 1
        lock.unlock()
        node.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
    }

    // MARK: - 试听(设置页切包)

    /// 最近一次试听时刻(systemUptime)。**只在 workQueue 上读写**,用来让连续试听时
    /// 早先排下的停机定时器让位,不掐掉最后一声的尾音。
    private var lastPreviewAt: TimeInterval = 0

    /// 在后台队列上排在所有未完成的 loadPack 之后:起引擎 → 播一声 → 若按键音并未启用,
    /// 几秒后把引擎停回去(否则试听会让音频 I/O 跑满整个会话)。
    func preview(type: KeySoundType = .alpha) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard self.startEngineOnQueue() else { return }
            self.lastPreviewAt = ProcessInfo.processInfo.systemUptime
            self.play(type: type, isDown: true)
            self.workQueue.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let wants = self.wantsRunning; self.lock.unlock()
                // 期间又试听过 → 停机让给最后那次排的定时器
                let idle = ProcessInfo.processInfo.systemUptime - self.lastPreviewAt >= 2.9
                if !wants, idle { self.stopEngineOnQueue() }
            }
        }
    }
}
