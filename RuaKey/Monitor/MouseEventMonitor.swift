import Foundation
import CoreGraphics
import os.log

/// Pure lifecycle state; the monitor holds stateLock while using it.
/// A stopped launch may finish later, but cannot publish into a newer generation.
struct MouseMonitorLifecycle: Sendable {
    private enum Phase: Sendable {
        case stopped
        case starting(UInt64)
        case running(UInt64)
    }

    private var phase: Phase = .stopped
    private var generation: UInt64 = 0

    var isRunning: Bool {
        if case .stopped = phase { return false }
        return true
    }

    mutating func requestStart() -> UInt64? {
        guard !isRunning else { return nil }
        generation &+= 1
        phase = .starting(generation)
        return generation
    }

    mutating func requestStop() -> Bool {
        guard isRunning else { return false }
        phase = .stopped
        return true
    }

    mutating func tapCreated(generation: UInt64) -> Bool {
        guard case .starting(let current) = phase, current == generation else { return false }
        phase = .running(generation)
        return true
    }

    mutating func finished(generation: UInt64) -> Bool {
        guard self.generation == generation, isRunning else { return false }
        phase = .stopped
        return true
    }

    func acceptsEvents(generation: UInt64) -> Bool {
        guard case .running(let current) = phase else { return false }
        return current == generation
    }

    func shouldReportUnavailable(generation: UInt64) -> Bool {
        self.generation == generation && !isRunning
    }
}

/// One callback identity per tap. It stays alive until that tap's run loop exits.
private final class MouseTapContext {
    weak var monitor: MouseEventMonitor?
    let generation: UInt64

    init(monitor: MouseEventMonitor, generation: UInt64) {
        self.monitor = monitor
        self.generation = generation
    }
}

/// 鼠标事件监听 — CGEventTap，`.listenOnly`，跑在自己的后台 RunLoop 线程上。
///
/// 为什么是这条路（其他都试过 / 排除过）：
/// - **IOHIDManager Button page** 抓不到 Mac 触控板（AppleMultitouch 私有协议），而且
///   只有相对位移、没有屏幕坐标 → 画不了热力图。
/// - **NSEvent.addGlobalMonitorForEvents** 经验上会弄死本 app 自己的点击（2026-05 实测，
///   100% 复现，见 memory `mouse-monitor-breaks-clicks`）。怀疑是它挂在主 RunLoop 上，
///   干扰了主线程往自己窗口派发事件。
/// - **CGEventTap + `.listenOnly`**：文档明确不能改 / 不能丢事件，纯被动观察；且我们把它
///   挂在独立后台线程的 RunLoop 上（跟 `KeyboardMonitor` 同构），绕开主 RunLoop。这是
///   系统级、驱动之后的单一通道，触控板 / Magic Mouse / USB 鼠标全从这里出，因此也是
///   鼠标计数的**唯一**数据源（IOHIDManager 的鼠标分支已停用，避免双计）。
///
/// 权限：listen-only 的 mouse tap 走 Input Monitoring（我们已有的 TCC）。若 `tapCreate`
/// 返回 nil（极少数情况下可能要 Accessibility），`onUnavailable` 触发，调用方据此提示用户。
///
/// 隐私边界：点击屏幕坐标只在本回调里**瞬时**存在，立即量化成 `MouseHeatmapGrid` 的网格
/// 格子索引 (gridX, gridY) 再往下游传；原始像素坐标永不离开此回调、永不落库。计数路径
/// 只读事件类型（左 / 右 / 中键、滚轮行数）。
final class MouseEventMonitor: @unchecked Sendable {
    enum ButtonKind: Sendable {
        case left, right, middle
    }

    /// 鼠标按下回调（左 / 右 / 中键）。
    var onButton: ((ButtonKind) -> Void)?
    /// 滚动回调（参数 = 滚动了多少「行」，已取绝对值）。
    var onScroll: ((Int) -> Void)?
    /// 已量化的点击格子 (displayKey, gridX, gridY, button)，供热力图聚合。
    /// gridX/gridY 是**该屏内**的网格索引；原始坐标到此为止。
    var onClickCell: ((String, Int, Int, Int) -> Void)?
    /// tap 创建失败时回调（通常是缺权限）。
    var onUnavailable: (() -> Void)?

    /// 生命周期状态。`start()`/`stop()` 在调用方线程跑，`run()` 在 tap 的后台线程跑——
    /// 跨线程字段一律持 `stateLock` 访问。无锁时代快速 stop→start 会留下孤儿 tap
    /// （stop 早于 run() 赋值时什么都没拆掉），再 start 就双 tap、每次点击计两遍。
    private let stateLock = NSLock()
    private var lifecycle = MouseMonitorLifecycle()

    var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return lifecycle.isRunning
    }

    private let log = Logger(subsystem: "com.ryekee.RuaKey", category: "MouseTap")
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    /// 给 C 回调里的「tap 被系统禁用后重新启用」用——回调线程与 stop() 并发，要持锁读。
    fileprivate func currentTap(generation: UInt64) -> CFMachPort? {
        stateLock.lock(); defer { stateLock.unlock() }
        return lifecycle.acceptsEvents(generation: generation) ? tap : nil
    }

    /// active screens 的短 TTL 缓存。`emitCell` 每次点击都查 `CGGetActiveDisplayList` 略浪费
    /// （拖动 / 游戏点击频繁时更明显）；屏幕排布变化是低频事件，1 秒内复用同一份足够。
    /// stop/start 时旧回调可能正在收尾；缓存也持锁，避免与新 tap 的回调并发读写。
    private var cachedScreens: [DisplayInfo.Screen] = []
    private var cachedScreensAt: TimeInterval = 0
    private func currentScreens() -> [DisplayInfo.Screen] {
        stateLock.lock(); defer { stateLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if cachedScreens.isEmpty || now - cachedScreensAt > 1.0 {
            cachedScreens = DisplayInfo.activeScreens()
            cachedScreensAt = now
        }
        return cachedScreens
    }

    func start() {
        stateLock.lock()
        guard let generation = lifecycle.requestStart() else { stateLock.unlock(); return }
        let t = Thread { [weak self] in self?.run(generation: generation) }
        t.name = "com.ryekee.RuaKey.MouseTap"
        t.qualityOfService = .userInitiated
        thread = t
        stateLock.unlock()
        t.start()
    }

    func stop() {
        stateLock.lock()
        guard lifecycle.requestStop() else { stateLock.unlock(); return }
        guard let rl = runLoop else {
            // The pending launch retains its generation and will reject publication.
            thread = nil
            stateLock.unlock()
            return
        }
        let tap = self.tap
        let src = self.source
        self.tap = nil
        self.source = nil
        self.runLoop = nil
        self.thread = nil
        stateLock.unlock()

        // teardown 投递到 tap 线程执行，避免与正在跑的回调并发；线程随 RunLoopStop 退出。
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            if let src, let current = CFRunLoopGetCurrent() {
                CFRunLoopRemoveSource(current, src, .commonModes)
            }
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(rl)
    }

    private func run(generation: UInt64) {
        guard let rl = CFRunLoopGetCurrent() else { finish(generation: generation, unavailable: true); return }
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)
        let callbackContext = MouseTapContext(monitor: self, generation: generation)
        let ctx = Unmanaged.passUnretained(callbackContext).toOpaque()
        defer { withExtendedLifetime(callbackContext) {} }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: MouseEventMonitor_callback,
            userInfo: ctx
        ) else {
            log.error("CGEvent.tapCreate failed — mouse tracking unavailable (permission?)")
            finish(generation: generation, unavailable: true)
            return
        }
        guard let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            finish(generation: generation, unavailable: true)
            return
        }
        stateLock.lock()
        guard lifecycle.tapCreated(generation: generation) else {
            stateLock.unlock()
            CFMachPortInvalidate(tap)
            return
        }
        self.tap = tap
        self.source = src
        self.runLoop = rl
        stateLock.unlock()
        CFRunLoopAddSource(rl, src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        log.info("mouse CGEventTap enabled")
        CFRunLoopRun()
        CFMachPortInvalidate(tap)
        CFRunLoopRemoveSource(rl, src, .commonModes)
        finish(generation: generation, unavailable: false)
    }

    private func finish(generation: UInt64, unavailable: Bool) {
        stateLock.lock()
        let finishedCurrent = lifecycle.finished(generation: generation)
        if finishedCurrent {
            tap = nil; source = nil; runLoop = nil; thread = nil
        }
        stateLock.unlock()
        if finishedCurrent, unavailable {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                let shouldReport = self.lifecycle.shouldReportUnavailable(generation: generation)
                self.stateLock.unlock()
                if shouldReport { self.onUnavailable?() }
            }
        }
    }

    fileprivate func handle(type: CGEventType, event: CGEvent, generation: UInt64) {
        stateLock.lock()
        let acceptsEvents = lifecycle.acceptsEvents(generation: generation)
        stateLock.unlock()
        guard acceptsEvents else { return }
        switch type {
        case .leftMouseDown:
            onButton?(.left)
            emitCell(event: event, button: 0)
        case .rightMouseDown:
            onButton?(.right)
            emitCell(event: event, button: 1)
        case .otherMouseDown:
            // 中键 / 侧键一律计成 middle，不区分第 4 / 第 5 键。
            onButton?(.middle)
            emitCell(event: event, button: 2)
        case .scrollWheel:
            // 连续（trackpad / Magic Mouse 像素级）→ 每个事件算 1 个 tick；
            // 离散（鼠标滚轮）→ 累加行数。跟旧 NSEvent 路径语义一致。
            let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            if continuous {
                onScroll?(1)
            } else {
                let lines = Int(abs(event.getIntegerValueField(.scrollWheelEventDeltaAxis1)))
                onScroll?(max(lines, 1))
            }
        default:
            break
        }
    }

    /// 把屏幕坐标量化成「哪块屏 + 屏内网格格子」。**原始坐标到此为止，不再往下游传。**
    /// 每块屏归一化到它**自己**的 bounds（而不是所有屏的 union），这样不同尺寸 / 排布
    /// 的多屏不会互相挤压，热力图画板也能按真实排布摆放。
    private func emitCell(event: CGEvent, button: Int) {
        let loc = event.location   // 全局显示坐标，原点在主屏左上，Y 向下
        let screens = currentScreens()
        guard let screen = DisplayInfo.screen(containing: loc, in: screens)
                ?? DisplayInfo.nearestScreen(to: loc, in: screens),
              screen.bounds.width > 0, screen.bounds.height > 0
        else { return }
        let b = screen.bounds
        let fx = (loc.x - b.minX) / b.width
        let fy = (loc.y - b.minY) / b.height
        let cx = min(MouseHeatmapGrid.cols - 1, max(0, Int(fx * Double(MouseHeatmapGrid.cols))))
        let cy = min(MouseHeatmapGrid.rows - 1, max(0, Int(fy * Double(MouseHeatmapGrid.rows))))
        onClickCell?(screen.key, cx, cy, button)
    }
}

// MARK: - C callback (called on the tap's RunLoop thread)

private func MouseEventMonitor_callback(
    _ proxy: CGEventTapProxy,
    _ type: CGEventType,
    _ event: CGEvent,
    _ userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let context = Unmanaged<MouseTapContext>.fromOpaque(userInfo).takeUnretainedValue()
    guard let monitor = context.monitor else { return Unmanaged.passUnretained(event) }
    // 系统在超时 / 输入过载时会禁用 tap —— 重新启用，否则后续事件全丢。
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = monitor.currentTap(generation: context.generation) { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    monitor.handle(type: type, event: event, generation: context.generation)
    return Unmanaged.passUnretained(event)
}
