import Foundation
import IOKit
import IOKit.hid
import os.log

enum KeyboardMonitorStatus: Equatable, Sendable {
    case stopped
    case starting
    case listening
    case recovering
    case noDevice
    case failed(code: Int32)

    var isHealthy: Bool {
        self == .listening
    }
}

/// 只负责描述 manager 的代际与生命周期，不触碰 IOKit。
/// KeyboardMonitor 用它保证旧 teardown / callback 不能污染新一代监听。
struct KeyboardMonitorLifecycle: Sendable {
    enum StartDecision: Equatable, Sendable {
        case launch(generation: UInt64)
        case waitForTeardown
        case alreadyActive
    }

    enum StopDecision: Equatable, Sendable {
        case beginTeardown(generation: UInt64)
        case waitForManagerOpen(generation: UInt64)
        case alreadyStopping
        case alreadyStopped
    }

    enum OpenDecision: Equatable, Sendable {
        case running
        case teardown
        case ignored
    }

    enum TeardownDecision: Equatable, Sendable {
        case stopped
        case launch(generation: UInt64)
        case ignored
    }

    private enum Phase: Equatable, Sendable {
        case stopped
        case starting(generation: UInt64)
        case running(generation: UInt64)
        case stopping(generation: UInt64)
    }

    private var phase: Phase = .stopped
    private var nextGeneration: UInt64 = 0
    private var shouldRun = false

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    var wantsRunning: Bool { shouldRun }

    func isCurrent(generation: UInt64) -> Bool {
        switch phase {
        case .starting(let current), .running(let current), .stopping(let current):
            return current == generation
        case .stopped:
            return false
        }
    }

    mutating func requestStart() -> StartDecision {
        shouldRun = true
        switch phase {
        case .stopped:
            nextGeneration &+= 1
            phase = .starting(generation: nextGeneration)
            return .launch(generation: nextGeneration)
        case .starting, .running:
            return .alreadyActive
        case .stopping:
            return .waitForTeardown
        }
    }

    mutating func requestStop() -> StopDecision {
        shouldRun = false
        switch phase {
        case .stopped:
            return .alreadyStopped
        case .starting(let generation):
            return .waitForManagerOpen(generation: generation)
        case .running(let generation):
            phase = .stopping(generation: generation)
            return .beginTeardown(generation: generation)
        case .stopping:
            return .alreadyStopping
        }
    }

    mutating func managerOpened(generation: UInt64) -> OpenDecision {
        guard case .starting(let current) = phase, current == generation else { return .ignored }
        if shouldRun {
            phase = .running(generation: generation)
            return .running
        }
        phase = .stopping(generation: generation)
        return .teardown
    }

    mutating func managerOpenFailed(generation: UInt64) -> Bool {
        guard case .starting(let current) = phase, current == generation else { return false }
        phase = .stopped
        return true
    }

    mutating func teardownFinished(generation: UInt64) -> TeardownDecision {
        guard case .stopping(let current) = phase, current == generation else { return .ignored }
        if shouldRun {
            nextGeneration &+= 1
            phase = .starting(generation: nextGeneration)
            return .launch(generation: nextGeneration)
        }
        phase = .stopped
        return .stopped
    }

    mutating func unexpectedRunLoopExit(generation: UInt64) -> Bool {
        guard case .running(let current) = phase, current == generation else { return false }
        phase = .stopped
        return true
    }
}

/// 设备拓扑事件后的快速恢复退避。所有 HID 设备共用这套策略；独占访问只是其中一种
/// 暂时性 open 失败，不能把恢复逻辑绑定到 Karabiner。
struct HIDRecoveryRetryPolicy: Sendable {
    private static let delays: [TimeInterval] = [0.25, 0.5, 1, 2, 5, 10]
    private var attemptIndex = 0

    init() {}

    mutating func nextDelay() -> TimeInterval? {
        guard attemptIndex < Self.delays.count else { return nil }
        let delay = Self.delays[min(attemptIndex, Self.delays.count - 1)]
        attemptIndex += 1
        return delay
    }

    mutating func reset() {
        attemptIndex = 0
    }
}

/// 全局键盘监听服务。IOHIDManager 在专属后台线程的 RunLoop 上跑；
/// 设备 / 输入事件回调走 C 函数，再用 Unmanaged 拿回 self。
final class KeyboardMonitor: @unchecked Sendable {
    static let shared = KeyboardMonitor()

    let registry = HIDDeviceRegistry()
    let aggregator = EventAggregator()

    private let log = Logger(subsystem: "com.ryekee.RuaKey", category: "Monitor")

    /// 生命周期状态。`start()`/`stop()` 在调用方线程（通常 MainActor）跑，`setupManager`
    /// 在 HID RunLoop 线程跑——这些字段跨线程读写，**一律持 `stateLock` 访问**。
    private let stateLock = NSLock()
    private var manager: IOHIDManager?
    private var runLoopThread: Thread?
    private var runLoop: CFRunLoop?
    private var runLoopGeneration: UInt64?
    private var managerGeneration: UInt64?
    /// 只在 HID RunLoop 线程访问；低频主动对账，不依赖输入事件才能发现 callback 停滞。
    private var healthTimer: CFRunLoopTimer?
    /// 设备加入/移除或 open 失败后的短退避恢复；同样只在 HID RunLoop 线程访问。
    private var recoveryRetryTimer: CFRunLoopTimer?
    private var recoveryRetryPolicy = HIDRecoveryRetryPolicy()
    private var pendingOpenPointers: Set<UnsafeMutableRawPointer> = []
    private var recoveryEventPending = false
    /// Manager 使用 independent-devices 模式，设备由这里逐个 open/close。
    /// Karabiner 可能独占其中一部分设备；逐设备隔离才能让其余设备继续上报。
    private var openedDevices: [UnsafeMutableRawPointer: IOHIDDevice] = [:]
    private var openedKeyboardPointers: Set<UnsafeMutableRawPointer> = []
    private var lifecycle = KeyboardMonitorLifecycle()
    private var _status = KeyboardMonitorStatus.stopped
    private var stopCompletions: [() -> Void] = []
    private var recoveryHinted = false

    var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return lifecycle.isRunning
    }

    var status: KeyboardMonitorStatus {
        stateLock.lock(); defer { stateLock.unlock() }
        return _status
    }

    /// 输入事件去重(只在 HID RunLoop 线程读写,无需加锁)。某些设备(如内置键盘)同时
    /// 暴露 Keyboard + Consumer 两个顶层集合,会满足多条 matching dict,IOHIDManager 因此
    /// 把**同一份硬件报告投递多次** → 每个按键被计两次。用 IOHIDValue 的硬件时间戳去重:
    /// 同一物理事件的多次投递时间戳完全相同,而真实的不同按键/重复/抬起各有不同时间戳。
    private struct InputValueKey: Hashable {
        let device: String
        let page: UInt32
        let usage: UInt32
        let down: Bool
    }
    private var lastInputStamp: [InputValueKey: UInt64] = [:]

    var onDeviceAdded:   ((HIDDeviceInfo) -> Void)?
    var onDeviceRemoved: ((HIDDeviceInfo) -> Void)?
    var onPermissionDenied: (() -> Void)?
    var onStatusChanged: ((KeyboardMonitorStatus) -> Void)?
    var onRecoveryNeeded: (() -> Void)?

    private init() {}

    // MARK: - Lifecycle

    func start() {
        stateLock.lock()
        let decision = lifecycle.requestStart()
        stateLock.unlock()

        switch decision {
        case .launch(let generation):
            beginStart(generation: generation)
        case .waitForTeardown:
            // stop 的 teardown 仍在 HID 线程排队；不要抢先创建第二个 manager。
            publishStatus(.recovering)
        case .alreadyActive:
            break
        }
    }

    /// completion 在 manager 真正 close、旧设备指针清空后调用；若本来就没运行则立即调用。
    func stop(completion: (() -> Void)? = nil) {
        stateLock.lock()
        let decision = lifecycle.requestStop()
        if let completion, case .alreadyStopped = decision {
            stateLock.unlock()
            aggregator.stop()
            publishStatus(.stopped)
            completion()
            return
        }
        if let completion { stopCompletions.append(completion) }

        switch decision {
        case .beginTeardown(let generation):
            let manager = self.manager
            let runLoop = self.runLoop
            self.manager = nil
            self.managerGeneration = nil
            self.runLoop = nil
            self.runLoopThread = nil
            self.runLoopGeneration = nil
            stateLock.unlock()

            // 先关聚合入口；HID teardown 完成后才可能启动下一代 manager。
            aggregator.stop()
            publishStatus(.stopped)
            if let runLoop {
                scheduleTeardown(manager: manager, runLoop: runLoop, generation: generation)
            } else {
                // 保护异常退出 / 启动竞态：没有可投递的 RunLoop 时也必须收束状态和 completion。
                finishTeardown(generation: generation, runLoop: nil)
            }

        case .waitForManagerOpen:
            // open 还在后台线程路上；setupManager 会在打开后立即自拆并完成 completion。
            stateLock.unlock()
            aggregator.stop()
            publishStatus(.stopped)

        case .alreadyStopping:
            stateLock.unlock()
            aggregator.stop()

        case .alreadyStopped:
            // 没有 completion 的调用也要让聚合器幂等停下。
            stateLock.unlock()
            aggregator.stop()
            publishStatus(.stopped)
        }
    }

    private func beginStart(generation: UInt64) {
        stateLock.lock()
        guard lifecycle.isCurrent(generation: generation) else {
            stateLock.unlock()
            return
        }
        recoveryHinted = false
        stateLock.unlock()

        // 先打开统一聚合入口，再启动 HID / 鼠标 producer；这样暂停后恢复时，HID manager
        // 尚在异步 open 的短窗口里到达的鼠标事件也不会因 aggregator 仍处于 stop 态而丢失。
        aggregator.start()
        publishStatus(.starting, generation: generation)
        spinUpRunLoopThread(generation: generation)
    }

    private func spinUpRunLoopThread(generation: UInt64) {
        let thread = Thread { [weak self] in
            guard let self, let rl = CFRunLoopGetCurrent() else { return }
            self.stateLock.lock()
            guard self.lifecycle.isCurrent(generation: generation) else {
                self.stateLock.unlock()
                return
            }
            self.runLoop = rl
            self.runLoopGeneration = generation
            self.stateLock.unlock()

            guard self.setupManager(on: rl, generation: generation) else {
                self.clearRunLoopResources(for: generation)
                return
            }
            // 用一个 source 防止 RunLoop 立即退出
            var ctx = CFRunLoopSourceContext()
            ctx.version = 0
            let src = CFRunLoopSourceCreate(nil, 0, &ctx)
            CFRunLoopAddSource(rl, src, .defaultMode)
            CFRunLoopRun()
            self.handleRunLoopExit(generation: generation, runLoop: rl)
        }
        thread.name = "com.ryekee.RuaKey.HIDRunLoop"
        thread.qualityOfService = .userInitiated
        stateLock.lock()
        runLoopThread = thread
        runLoopGeneration = generation
        stateLock.unlock()
        thread.start()
    }

    /// 在 HID 线程上创建 + 打开 IOHIDManager。返回 false 表示不应进入 RunLoop（open 失败，
    /// 或窗口期内收到了 stop 请求），且已自行完成 teardown。
    private func setupManager(on runLoop: CFRunLoop, generation: UInt64) -> Bool {
        // 不让 manager 一次性打开全部设备：Karabiner 会独占它接管的 HID 节点，
        // 普通 IOHIDManagerOpen 因其中一个设备失败而整体返回 kIOReturnExclusiveAccess。
        // independent-devices 让 manager 只负责枚举，下面对每个设备单独 open。
        let manager = IOHIDManagerCreate(
            kCFAllocatorDefault,
            IOOptionBits(0x8) // kIOHIDManagerOptionIndependentDevices
        )

        // matching:
        //   GenericDesktop (0x01) + Keyboard (0x06) / Keypad (0x07) — 普通字母键
        //   Consumer       (0x0C) + ConsumerControl (0x01)         — 音量 / 亮度 / 媒体键
        // Mac 键盘的音量/亮度/Touch Bar/媒体按键通常作为独立的 Consumer Page 逻辑设备
        // 出现，跟字母键的 IOHIDDevice 是分开的。
        //
        // **鼠标不在这里**：鼠标统计 + 点击热力图统一走 MouseEventMonitor 的
        // listen-only CGEventTap（session 层、带屏幕坐标、抓得到触控板）。曾经在这里
        // 加过 GD_Mouse matcher + Button page 路由，但那条会跟 CGEventTap 对同一次点击
        // 双计，已移除。键盘锁定 IOHIDManager 的不变量只管键盘，不管鼠标。
        let matches: [[String: Any]] = [
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keypad],
            [kIOHIDDeviceUsagePageKey: kHIDPage_Consumer,       kIOHIDDeviceUsageKey: kHIDUsage_Csmr_ConsumerControl],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, KeyboardMonitor_deviceMatching, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, KeyboardMonitor_deviceRemoval, ctx)

        IOHIDManagerScheduleWithRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        // 已 schedule 的 manager 不能直接丢给 ARC 释放（runloop source 残留），统一在这里收尾。
        func tearDown() {
            closeAllDevices(on: runLoop)
            IOHIDManagerUnscheduleFromRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        if result == kIOReturnSuccess {
            stateLock.lock()
            let openDecision = lifecycle.managerOpened(generation: generation)
            if openDecision == .running {
                self.manager = manager
                self.managerGeneration = generation
            }
            stateLock.unlock()

            switch openDecision {
            case .running:
                log.info("IOHIDManager opened generation=\(generation)")
                installHealthTimer(on: runLoop, generation: generation)
                reconcileCurrentDevices(generation: generation)
                completePendingStops()
                return true

            case .teardown:
                // stop() 在 open 窗口期到达：不进入 RunLoop，直接走同一条 teardown 状态机。
                tearDown()
                finishTeardown(generation: generation, runLoop: nil)
                return false

            case .ignored:
                tearDown()
                return false
            }
        }

        let resultCode = String(format: "0x%08X", UInt32(bitPattern: result))
        log.error("IOHIDManagerOpen failed generation=\(generation, privacy: .public): code=\(resultCode, privacy: .public)")
        tearDown()

        stateLock.lock()
        let reportFailure = lifecycle.isCurrent(generation: generation) && lifecycle.wantsRunning
        let accepted = lifecycle.managerOpenFailed(generation: generation)
        if runLoopGeneration == generation {
            self.runLoop = nil
            self.runLoopThread = nil
            runLoopGeneration = nil
        }
        let completions = accepted ? takeStopCompletionsLocked() : []
        let statusCallback: ((KeyboardMonitorStatus) -> Void)?
        if accepted {
            let nextStatus: KeyboardMonitorStatus = reportFailure
                ? .failed(code: result)
                : .stopped
            statusCallback = _status == nextStatus ? nil : onStatusChanged
            _status = nextStatus
        } else {
            statusCallback = nil
        }
        stateLock.unlock()

        aggregator.stop()
        registry.resetConnections()
        if accepted {
            let nextStatus: KeyboardMonitorStatus = reportFailure ? .failed(code: result) : .stopped
            dispatchStatus(nextStatus, callback: statusCallback)
            if reportFailure && (result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged) {
                DispatchQueue.main.async { [weak self] in self?.onPermissionDenied?() }
            }
            completions.forEach { $0() }
        }
        return false
    }

    /// 低频 watchdog 只负责兜底；正常设备切换由 matching/removal callback 触发快速恢复。
    private static let healthReconcileInterval: TimeInterval = 180

    private func publishStatus(_ status: KeyboardMonitorStatus, generation: UInt64? = nil) {
        stateLock.lock()
        if let generation, !lifecycle.isCurrent(generation: generation) {
            stateLock.unlock()
            return
        }
        guard _status != status else {
            stateLock.unlock()
            return
        }
        _status = status
        let callback = onStatusChanged
        stateLock.unlock()
        dispatchStatus(status, callback: callback)
    }

    private func dispatchStatus(
        _ status: KeyboardMonitorStatus,
        callback: ((KeyboardMonitorStatus) -> Void)?
    ) {
        guard let callback else { return }
        DispatchQueue.main.async { callback(status) }
    }

    private func takeStopCompletionsLocked() -> [() -> Void] {
        let completions = stopCompletions
        stopCompletions.removeAll(keepingCapacity: true)
        return completions
    }

    private func completePendingStops() {
        stateLock.lock()
        let completions = takeStopCompletionsLocked()
        stateLock.unlock()
        completions.forEach { $0() }
    }

    private func clearRunLoopResources(for generation: UInt64) {
        stateLock.lock()
        guard runLoopGeneration == generation else {
            stateLock.unlock()
            return
        }
        runLoop = nil
        runLoopThread = nil
        runLoopGeneration = nil
        stateLock.unlock()
    }

    private func scheduleTeardown(manager: IOHIDManager?, runLoop: CFRunLoop, generation: UInt64) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            guard let self else { return }
            self.closeAllDevices(on: runLoop)
            if let manager {
                IOHIDManagerUnscheduleFromRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
                IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            self.finishTeardown(generation: generation, runLoop: runLoop)
        }
        CFRunLoopWakeUp(runLoop)
    }

    /// 只在旧 manager 已 close 后调用；下一代 manager 必须等这里完成后才能启动。
    private func finishTeardown(generation: UInt64, runLoop: CFRunLoop?) {
        if let healthTimer { CFRunLoopTimerInvalidate(healthTimer) }
        healthTimer = nil
        resetRecoveryRetryState()
        lastInputStamp.removeAll()   // 只在 HID 线程读写；无 RunLoop 时也已没有输入回调
        registry.resetConnections()

        stateLock.lock()
        let decision = lifecycle.teardownFinished(generation: generation)
        let completions = decision == .ignored ? [] : takeStopCompletionsLocked()
        stateLock.unlock()

        if let runLoop { CFRunLoopStop(runLoop) }
        completions.forEach { $0() }

        switch decision {
        case .stopped:
            publishStatus(.stopped)
        case .launch(let nextGeneration):
            beginStart(generation: nextGeneration)
        case .ignored:
            break
        }
    }

    private func handleRunLoopExit(generation: UInt64, runLoop: CFRunLoop) {
        if let healthTimer { CFRunLoopTimerInvalidate(healthTimer) }
        healthTimer = nil
        resetRecoveryRetryState()

        stateLock.lock()
        guard lifecycle.unexpectedRunLoopExit(generation: generation) else {
            stateLock.unlock()
            return
        }
        let manager = self.manager
        self.manager = nil
        self.managerGeneration = nil
        self.runLoop = nil
        self.runLoopThread = nil
        self.runLoopGeneration = nil
        let callback = _status == .failed(code: kIOReturnError) ? nil : onStatusChanged
        _status = .failed(code: kIOReturnError)
        let recoveryCallback = recoveryHinted ? nil : onRecoveryNeeded
        recoveryHinted = true
        stateLock.unlock()

        closeAllDevices(on: runLoop)
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        lastInputStamp.removeAll()
        registry.resetConnections()
        aggregator.stop()
        dispatchStatus(.failed(code: kIOReturnError), callback: callback)
        if let recoveryCallback { DispatchQueue.main.async { recoveryCallback() } }
    }

    private func installHealthTimer(on runLoop: CFRunLoop, generation: UInt64) {
        if let healthTimer { CFRunLoopTimerInvalidate(healthTimer) }
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + Self.healthReconcileInterval,
            Self.healthReconcileInterval,
            0,
            0,
            { [weak self] _ in self?.reconcileCurrentDevices(generation: generation) }
        )
        healthTimer = timer
        CFRunLoopAddTimer(runLoop, timer, .defaultMode)
    }

    private func resetRecoveryRetryState() {
        if let recoveryRetryTimer { CFRunLoopTimerInvalidate(recoveryRetryTimer) }
        recoveryRetryTimer = nil
        recoveryRetryPolicy.reset()
        pendingOpenPointers.removeAll(keepingCapacity: true)
        recoveryEventPending = false
    }

    /// 设备事件与短暂 open 失败共用 one-shot timer：事件会重置退避，失败则继续指数退避。
    /// 这条路径只在 HID RunLoop 线程调用，避免跨线程操作 IOHIDDevice / CFRunLoopTimer。
    private func scheduleRecoveryAttempt(generation: UInt64, dueToDeviceEvent: Bool) {
        guard lifecycle.isCurrent(generation: generation),
              lifecycle.isRunning,
              managerGeneration == generation,
              let runLoop else { return }

        if dueToDeviceEvent {
            recoveryEventPending = true
            recoveryRetryPolicy.reset()
            if let recoveryRetryTimer {
                CFRunLoopTimerInvalidate(recoveryRetryTimer)
                self.recoveryRetryTimer = nil
            }
        }

        guard recoveryEventPending || !pendingOpenPointers.isEmpty,
              recoveryRetryTimer == nil else { return }

        guard let delay = recoveryRetryPolicy.nextDelay() else {
            log.info("HID fast recovery retries exhausted; waiting for watchdog generation=\(generation)")
            return
        }
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + delay,
            0,
            0,
            0,
            { [weak self] _ in self?.runRecoveryAttempt(generation: generation) }
        )
        recoveryRetryTimer = timer
        CFRunLoopAddTimer(runLoop, timer, .defaultMode)
        log.info("scheduled HID recovery attempt in \(delay, privacy: .public)s generation=\(generation)")
    }

    private func runRecoveryAttempt(generation: UInt64) {
        recoveryRetryTimer = nil
        guard lifecycle.isCurrent(generation: generation),
              lifecycle.isRunning,
              managerGeneration == generation else { return }

        recoveryEventPending = false
        reconcileCurrentDevices(generation: generation)
        if pendingOpenPointers.isEmpty {
            recoveryRetryPolicy.reset()
        } else {
            scheduleRecoveryAttempt(generation: generation, dueToDeviceEvent: false)
        }
    }

    private func reconcileCurrentDevices(generation: UInt64) {
        stateLock.lock()
        guard lifecycle.isCurrent(generation: generation),
              lifecycle.isRunning,
              let manager,
              managerGeneration == generation else {
            stateLock.unlock()
            return
        }
        let runLoop = self.runLoop
        stateLock.unlock()

        guard let runLoop else { return }

        guard let deviceSet = IOHIDManagerCopyDevices(manager) else {
            log.error("IOHIDManagerCopyDevices returned nil generation=\(generation)")
            requestRecoveryHint()
            return
        }
        let count = CFSetGetCount(deviceSet)
        var values = [UnsafeRawPointer?](repeating: nil, count: count)
        CFSetGetValues(deviceSet, &values)
        let devices = values.compactMap { pointer -> IOHIDDevice? in
            guard let pointer else { return nil }
            return unsafeBitCast(pointer, to: IOHIDDevice.self)
        }

        let currentPointers = Set(devices.map { Unmanaged.passUnretained($0).toOpaque() })
        pendingOpenPointers.formIntersection(currentPointers)
        for (pointer, device) in openedDevices where !currentPointers.contains(pointer) {
            closeDevice(device, on: runLoop)
        }

        let before = registry.snapshot().filter { $0.connected && $0.kind == .keyboard }
        let beforeIDs = Set(before.map(\.id))
        let afterSnapshot = registry.reconcile(devices)
        for device in devices {
            let info = registry.register(device)
            openDeviceIfNeeded(device, info: info, on: runLoop)
        }
        let after = afterSnapshot.filter { $0.connected && $0.kind == .keyboard }
        let afterIDs = Set(after.map(\.id))

        for info in after where !beforeIDs.contains(info.id) { emitDeviceAdded(info) }
        for info in before where !afterIDs.contains(info.id) { emitDeviceRemoved(info) }

        refreshHealthForCurrentGeneration()
        if !before.isEmpty && after.isEmpty { requestRecoveryHint() }
    }

    private func refreshHealthForCurrentGeneration() {
        stateLock.lock()
        guard lifecycle.isRunning, let generation = managerGeneration else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()
        let hasKeyboard = !openedKeyboardPointers.isEmpty
        publishStatus(hasKeyboard ? .listening : .noDevice, generation: generation)
    }

    private func requestRecoveryHint() {
        stateLock.lock()
        guard lifecycle.isRunning, !recoveryHinted else {
            stateLock.unlock()
            return
        }
        recoveryHinted = true
        let callback = onRecoveryNeeded
        stateLock.unlock()
        guard let callback else { return }
        DispatchQueue.main.async { callback() }
    }

    private func emitDeviceAdded(_ info: HIDDeviceInfo) {
        guard info.kind == .keyboard else { return }
        DispatchQueue.main.async { [weak self] in self?.onDeviceAdded?(info) }
    }

    private func emitDeviceRemoved(_ info: HIDDeviceInfo) {
        guard info.kind == .keyboard else { return }
        DispatchQueue.main.async { [weak self] in self?.onDeviceRemoved?(info) }
    }

    /// 逐设备建立异步 HID 输入流。失败设备留在 registry 中用于 UI/历史识别，
    /// 但不会阻断其他设备；快速 recovery timer 与低频 watchdog 会重试暂时不可用的设备。
    @discardableResult
    private func openDeviceIfNeeded(
        _ device: IOHIDDevice,
        info: HIDDeviceInfo,
        on runLoop: CFRunLoop
    ) -> IOReturn {
        let pointer = Unmanaged.passUnretained(device).toOpaque()
        guard openedDevices[pointer] == nil else { return kIOReturnSuccess }

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputValueCallback(device, KeyboardMonitor_inputValue, ctx)
        IOHIDDeviceScheduleWithRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)

        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            pendingOpenPointers.insert(pointer)
            IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
            IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)

            let code = String(format: "0x%08X", UInt32(bitPattern: result))
            if result == kIOReturnExclusiveAccess {
                log.info("HID device is owned by another client; skipping until next reconcile: \(info.displayName, privacy: .private) code=\(code, privacy: .public)")
            } else {
                log.error("IOHIDDeviceOpen failed for \(info.displayName, privacy: .private): code=\(code, privacy: .public)")
            }
            if result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged {
                DispatchQueue.main.async { [weak self] in self?.onPermissionDenied?() }
            }
            if let generation = managerGeneration {
                scheduleRecoveryAttempt(generation: generation, dueToDeviceEvent: false)
            }
            return result
        }

        pendingOpenPointers.remove(pointer)
        openedDevices[pointer] = device
        if info.kind == .keyboard { openedKeyboardPointers.insert(pointer) }
        log.info("IOHID device opened: \(info.displayName, privacy: .private) kind=\(info.kind.rawValue, privacy: .public)")
        return result
    }

    private func closeDevice(_ device: IOHIDDevice, on runLoop: CFRunLoop) {
        let pointer = Unmanaged.passUnretained(device).toOpaque()
        let wasOpened = openedDevices.removeValue(forKey: pointer) != nil
        pendingOpenPointers.remove(pointer)
        guard wasOpened else { return }
        openedKeyboardPointers.remove(pointer)
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func closeAllDevices(on runLoop: CFRunLoop) {
        let devices = Array(openedDevices.values)
        for device in devices { closeDevice(device, on: runLoop) }
        openedDevices.removeAll(keepingCapacity: true)
        openedKeyboardPointers.removeAll(keepingCapacity: true)
    }

    fileprivate func handleCallbackError(_ result: IOReturn, callback: String) {
        guard result != kIOReturnSuccess else { return }
        log.error("IOHID \(callback, privacy: .public) callback returned \(String(format: "0x%08X", UInt32(bitPattern: result)), privacy: .public)")
        requestRecoveryHint()
    }

    // MARK: - Callback handlers (called on RunLoop thread)

    fileprivate func handleDeviceAdded(_ device: IOHIDDevice) {
        let beforeIDs = Set(registry.snapshot().filter { $0.connected }.map(\.id))
        let info = registry.register(device)
        log.info("HID device matched: \(info.displayName) kind=\(info.kind.rawValue) transport=\(info.transport) vendor=0x\(String(info.vendorID, radix: 16)) product=0x\(String(info.productID, radix: 16))")

        stateLock.lock()
        let runLoop = self.runLoop
        let generation = self.runLoopGeneration
        stateLock.unlock()
        if let runLoop, let generation, lifecycleIsCurrent(generation: generation) {
            let result = openDeviceIfNeeded(device, info: info, on: runLoop)
            if result != kIOReturnSuccess {
                // 新设备事件本身就是恢复信号：若之前的快速重试已耗尽，重新从短退避开始。
                scheduleRecoveryAttempt(generation: generation, dueToDeviceEvent: true)
            }
        }

        // 鼠标设备只走数据路径，不进 UI（避免在 Sources / Keyboards 视图里冒充键盘）。
        // 鼠标统计由 MouseEventMonitor → EventAggregator 的统一 FlushBatch 单独驱动。
        guard info.kind == .keyboard else { return }
        if !beforeIDs.contains(info.id) { emitDeviceAdded(info) }
        refreshHealthForCurrentGeneration()
    }

    fileprivate func handleDeviceRemoved(_ device: IOHIDDevice) {
        stateLock.lock()
        let runLoop = self.runLoop
        let generation = self.managerGeneration
        stateLock.unlock()
        if let runLoop { closeDevice(device, on: runLoop) }
        if let generation {
            scheduleRecoveryAttempt(generation: generation, dueToDeviceEvent: true)
        }
        guard let info = registry.unregister(device) else { return }
        guard info.kind == .keyboard else { return }
        // 拔出瞬间按住的修饰键 key-up 不会再来——清掉,防止之后所有按键被记成组合键。
        aggregator.resetModifiers()
        emitDeviceRemoved(info)
        refreshHealthForCurrentGeneration()
    }

    private func lifecycleIsCurrent(generation: UInt64) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return lifecycle.isCurrent(generation: generation)
    }

    /// 按键音开关(由 AppState 控制)。纯 Bool 跨线程读写,切换瞬间最多漏/多一击,无害。
    var soundEnabled = false
    /// 每个真实按键事件回调(usagePage, usage, isKeyDown)—— AppState 据此驱动按键音。HID 线程上调。
    var onKey: ((UInt32, UInt32, Bool) -> Void)?

    /// 按键音 per-device 作用域门控(与 soundEnabled 配合)。HID 线程每键读、主线程偶发写,
    /// 必须加锁(soundEnabled 那种裸 Bool 对 Set 不安全,可能并发改 Set 崩)。锁基本永远无竞争。
    private let soundScopeLock = NSLock()
    private var soundScopeAllowlist = false           // true=白名单(只在集合内响)；false=黑名单(集合内静音)
    private var soundScopedDevices: Set<String> = []
    private var soundScopeFailsClosed = false

    /// AppState 在作用域/集合变更时推过来。
    func setSoundScope(
        allowlist: Bool,
        devices: Set<String>,
        hasUnresolvedIdentityTokens: Bool = false
    ) {
        soundScopeLock.lock()
        soundScopeAllowlist = allowlist
        soundScopedDevices = devices
        soundScopeFailsClosed = hasUnresolvedIdentityTokens
        soundScopeLock.unlock()
    }

    /// 该物理键盘此刻是否应发声。白名单=在集合内才响；黑名单=不在集合内才响。
    /// 未知/新设备自然落位:白名单→静音、黑名单→发声；逻辑 token 未解析时两种模式都 fail-closed。
    func soundScopeAllowsDevice(_ deviceKey: String) -> Bool {
        soundScopeLock.lock(); defer { soundScopeLock.unlock() }
        if soundScopeFailsClosed { return false }
        return soundScopeAllowlist ? soundScopedDevices.contains(deviceKey)
                                   : !soundScopedDevices.contains(deviceKey)
    }

    fileprivate func handleInputValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let intValue = IOHIDValueGetIntegerValue(value)

        let device = IOHIDElementGetDevice(element)
        let deviceKey: String
        if let mappedKey = registry.id(for: device) {
            deviceKey = mappedKey
        } else {
            // matching callback 可能迟于 input callback，或重枚举后只换了 pointer。
            // 先用设备元数据补注册并处理当前事件，再触发一次主动对账，避免静默漏键。
            let info = registry.register(device)
            log.error("HID input arrived for an unmapped device; registered stable key \(info.id, privacy: .private)")
            emitDeviceAdded(info)
            refreshHealthForCurrentGeneration()
            requestRecoveryHint()
            deviceKey = info.id
        }

        // 鼠标事件不在这里处理——统一走 MouseEventMonitor 的 CGEventTap（见上面 matcher 注释）。
        // 键盘 / Consumer 媒体键路径——其他页（vendor、system control、X/Y 相对位移等）忽略。
        guard usagePage == UInt32(kHIDPage_KeyboardOrKeypad)
           || usagePage == UInt32(kHIDPage_Consumer) else { return }

        // 丢弃非真实按键的 HID 码——否则它们会污染类别计数 / 总数 / KPM,还以裸 hex 进 per-key 表:
        //   Keyboard 页 0x00–0x03 = Reserved / ErrorRollOver / POSTFail / ErrorUndefined(多键同按的
        //   rollover / ghosting 噪声,非按键);usage 0xFFFFFFFF = 无效 usage(~0,vendor=0 虚拟设备偶发)。
        guard usage != 0xFFFFFFFF,
              !(usagePage == UInt32(kHIDPage_KeyboardOrKeypad) && usage <= 0x03)
        else { return }

        let isKeyDown = intValue == 1

        // 去重:同一份硬件报告被多次投递(设备匹配了多条 matching dict)时,各次投递的
        // 时间戳完全相同 —— 丢掉重复的那次,避免每键计两次。
        let stamp = IOHIDValueGetTimeStamp(value)
        let vk = InputValueKey(device: deviceKey, page: usagePage, usage: usage, down: isKeyDown)
        if lastInputStamp[vk] == stamp { return }
        lastInputStamp[vk] = stamp

        // 普通键的 key-up 不参与任何聚合，别为它额外投递一次 aggregator queue block；
        // 修饰键的 key-up 必须保留，用来清掉 currentModifiers，避免后续组合键统计被污染。
        let isModifier = HIDUsageMapper.modifier(usagePage: usagePage, usage: usage) != nil
        if isKeyDown || isModifier {
            aggregator.ingest(deviceKey: deviceKey, usagePage: usagePage, usage: usage, isKeyDown: isKeyDown)
        }
        // 按键音仍接收完整的 down / up 序列，release 音效不受上面的聚合过滤影响。
        if soundEnabled, soundScopeAllowsDevice(deviceKey) { onKey?(usagePage, usage, isKeyDown) }
    }
}

// MARK: - C callbacks

private func KeyboardMonitor_deviceMatching(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ sender: UnsafeMutableRawPointer?,
    _ device: IOHIDDevice
) {
    guard let context else { return }
    let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handleCallbackError(result, callback: "matching")
    monitor.handleDeviceAdded(device)
}

private func KeyboardMonitor_deviceRemoval(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ sender: UnsafeMutableRawPointer?,
    _ device: IOHIDDevice
) {
    guard let context else { return }
    let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handleCallbackError(result, callback: "removal")
    monitor.handleDeviceRemoved(device)
}

private func KeyboardMonitor_inputValue(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ sender: UnsafeMutableRawPointer?,
    _ value: IOHIDValue
) {
    guard let context else { return }
    let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handleCallbackError(result, callback: "input")
    monitor.handleInputValue(value)
}
