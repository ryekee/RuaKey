// 监听控制/接线/快捷键/onboarding/擦除/维护调度(从 AppState.swift 机械拆出,行为零变化;private→internal 的放宽仅为跨文件 extension 访问)。
import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import SwiftData
import UserNotifications
import os.log

struct SoundScopeExpansion: Equatable, Sendable {
    let rawDeviceKeys: Set<String>
    let unresolvedIdentityTokens: Set<String>

    var hasUnresolvedIdentityTokens: Bool {
        !unresolvedIdentityTokens.isEmpty
    }
}

extension AppState {
    /// 把不同 producer 的写入串成一条链。Task 只负责 await，实际 fetch/upsert/save 在
    /// RuntimeStoreWriter actor 上执行；返回值用于退出、擦除与写后读 barrier。
    @discardableResult
    func enqueueRuntimeWrite(
        _ operation: @escaping @Sendable (RuntimeStoreWriter) async -> Void
    ) -> Task<Void, Never> {
        guard runtimeWritesEnabled else { return Task {} }
        // 快照在独立 ModelContext 上并发读取；任何运行期写入（不只统一 FlushBatch）
        // 都必须推进世代号，防止旧快照稍后覆盖 activity / foreground 等较新值。
        runtimeWriteGeneration &+= 1
        let previous = pendingRuntimeWrite
        let writer = runtimeWriter
        let task = Task {
            if let previous { await previous.value }
            await operation(writer)
        }
        pendingRuntimeWrite = task
        return task
    }

    /// 把作用域(模式 + 集合)推给 monitor 的 per-device 门控。scope 与 master(soundEnabled)正交,
    /// master toggle 不需要重推 scope。
    func applySoundScope() {
        let expansion = Self.expandedSoundScope(
            tokens: typingSoundScopedDevices,
            snapshot: keyboardIdentitySnapshot
        )
        monitor.setSoundScope(
            allowlist: typingSoundScope == .only,
            devices: expansion.rawDeviceKeys,
            hasUnresolvedIdentityTokens: expansion.hasUnresolvedIdentityTokens
        )
    }

    /// UserDefaults 保存逻辑 token；HID 热路径只接收 raw deviceKey。
    /// 不存在的 Identity 会作为未解析状态显式传给 monitor，only / except 都临时 fail-closed。
    nonisolated static func expandedSoundScope(
        tokens: Set<String>,
        snapshot: KeyboardIdentitySnapshot
    ) -> SoundScopeExpansion {
        let identityPrefix = "identity:"
        var rawDeviceKeys: Set<String> = []
        var unresolvedIdentityTokens: Set<String> = []
        for token in tokens {
            guard token.hasPrefix(identityPrefix) else {
                rawDeviceKeys.insert(token)
                continue
            }
            let identityID = String(token.dropFirst(identityPrefix.count))
            guard snapshot.identitiesByID[identityID] != nil else {
                Logger(subsystem: "com.ryekee.RuaKey", category: "KeyboardIdentity")
                    .error("Sound Identity token is unresolved; failing closed: \(token, privacy: .public)")
                unresolvedIdentityTokens.insert(token)
                continue
            }
            rawDeviceKeys.formUnion(snapshot.memberKeysByIdentityID[identityID] ?? [])
        }
        return SoundScopeExpansion(
            rawDeviceKeys: rawDeviceKeys,
            unresolvedIdentityTokens: unresolvedIdentityTokens
        )
    }

    /// 默认款也显式使用包内 PNG，避免升级后继续依赖系统缓存的旧图标。
    func applyAppIcon() {
        guard let app = NSApp else { return }
        app.applicationIconImage = BrandAssets.appIcon(appIconName)
            ?? BrandAssets.appIcon(Self.defaultAppIconName)
        app.dockTile.display()
    }

    func wireMonitor(inbox: TimeRuntimeInbox? = nil) {
        monitor.onDeviceAdded = { [weak self] info in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.devices = self.monitor.registry.snapshot()
                    self.configureBrief()
                    self.enqueueRuntimeWrite { writer in _ = await writer.upsertKeyboard(info) }
                }
            }
        }
        monitor.onDeviceRemoved = { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.devices = self.monitor.registry.snapshot()
                }
            }
        }
        monitor.onPermissionDenied = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.captureAccessDenied()
                }
            }
        }
        monitor.onStatusChanged = { [weak self] status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isMonitoring else { return }
                    self.keyboardMonitorStatus = status
                }
            }
        }
        monitor.onRecoveryNeeded = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.recoverKeyboardMonitor()
                }
            }
        }
        // 按键音:HID 线程上拿到每次按键 → 直接播放(player 非 @MainActor、内部加锁;零主 actor 跳转,避免延迟)。
        // gating 在 monitor.soundEnabled;soundType 是纯函数。
        monitor.onKey = { page, usage, isDown in
            let type = TypingSoundPlayer.soundType(usagePage: page, usage: usage)
            TypingSoundPlayer.shared.play(type: type, isDown: isDown)
        }
        monitor.aggregator.onFlush = { [weak self] batch in
            inbox?.submit(.events(batch))
            // producer queue 上先提交 main block；drain completion 随后也提交 main block，FIFO
            // 保证退出 barrier 看到的 pendingRuntimeWrite 已包含最后一批。
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.applyRuntimeFlush(batch)
                    // 已进入 todayFlushedTotal 的键从 live 增量扣除；若期间已有新键，只扣本批。
                    self.liveUnflushed = max(0, self.liveUnflushed - batch.keyboardTotal)
                    self.enqueueRuntimeWrite { writer in
                        if let inbox { try? await inbox.drain() } else { _ = await writer.ingest(batch) }
                    }
                }
            }
        }
        monitor.aggregator.onLiveCounter = { [weak self] kpm in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isKeyboardListening else { return }
                    self.liveKPM = kpm
                    if kpm > 0 { self.lastEventAt = .now }
                    if kpm > self.todayLivePeak { self.todayLivePeak = kpm }
                    if self.isMainContentVisible, self.isViewingToday, kpm > self.peakKPM {
                        self.peakKPM = kpm
                    }
                }
            }
        }
        monitor.aggregator.onLiveTick = { [weak self] unflushed, active in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isKeyboardListening else { return }
                    self.liveUnflushed = unflushed
                    if active {
                        self.lastInputAt = .now
                        if self.hudVisible { self.hudActive = true }
                    }
                    self.evaluateHudAutoHide()
                    // HUD 跟随活跃屏:常驻(auto-hide=Never)时没有隐→显转换、setShown 不会再跑
                    // reposition,靠这条每秒 tick 兜底检测活跃屏变化(方法内有单屏/同屏早退守卫,
                    // 廉价;分辨率变化另有通知即时触发,见 HUDController init。app 切换刻意不听
                    // 通知 —— 太高频,用户要求只靠这条打字 tick)。
                    self.hudController?.followActiveScreenIfNeeded()
                }
            }
        }
        monitor.aggregator.onLiveKeyUpdate = { [weak self] update in
            let keyX = KBLayouts.normalizedX(page: update.usagePage, usage: update.usage) ?? 0.5
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isKeyboardListening else { return }
                    self.liveUnflushed += update.totalDelta
                    if self.needsLiveKeyReadouts {
                        self.liveKeyLabel = HIDUsageMapper.baseKeyLabel(usagePage: update.usagePage, usage: update.usage)
                        self.liveKeyX = keyX
                        self.liveKeyTick &+= 1
                    }
                    if self.isKeyboardListening {
                        self.typingCompanionController?.pressKey(page: update.usagePage, usage: update.usage)
                    }
                    guard update.countsKPM else { return }
                    self.lastInputAt = .now
                    if self.hudVisible { self.hudActive = true }
                }
            }
        }

        idleWatcher.onFlush = { [weak self] snapshots in
            inbox?.submit(.activity(snapshots))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let write = self.enqueueRuntimeWrite { writer in
                        if let inbox { try? await inbox.drain() } else { _ = await writer.ingestActivity(snapshots) }
                    }
                    Task { @MainActor [weak self] in
                        await write.value
                        guard let self, self.isMainContentVisible else { return }
                        self.refreshActivitySnapshot()
                    }
                }
            }
        }
        let briefAggregator = monitor.aggregator
        appContextWatcher.onTimedChange = { [weak briefAggregator] context, at in
            briefAggregator?.updateAppContext(context, observedAt: at)
        }
        idleWatcher.onActivitySample = { [weak briefAggregator] last, sample in
            briefAggregator?.receiveBriefActivity(lastInputAt: last, sampledAt: sample)
        }
        briefAggregator.onBriefSignal = { [weak self] signal in
            DispatchQueue.main.async { self?.receiveBriefSignal(signal) }
        }
        appContextWatcher.onChange = { [weak self] ctx in
            Task { @MainActor in
                guard let self else { return }
                self.currentFrontmostApp = ctx
            }
        }
        appContextWatcher.onFlush = { [weak self] windows in
            inbox?.submit(.foreground(windows))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let write = self.enqueueRuntimeWrite { writer in
                        if let inbox { try? await inbox.drain() } else { _ = await writer.ingestAppForeground(windows) }
                    }
                    Task { @MainActor [weak self] in
                        await write.value
                        guard let self, self.isMainContentVisible else { return }
                        self.refreshAppsSnapshot()
                    }
                }
            }
        }
        // CGEventTap 鼠标监听：trackpad / Magic Mouse / 外接鼠标统一走这条（session 层，
        // 带屏幕坐标，能画热力图）。计数 + 点击格子两条数据。
        mouseEventMonitor.onButton = { [weak self] kind in
            self?.monitor.aggregator.ingestMouseButton(kind)
            DispatchQueue.main.async {
                guard let self, self.isMonitoring else { return }
                self.typingCompanionController?.press(.trackpad)
            }
        }
        mouseEventMonitor.onScroll = { [weak self] lines in
            self?.monitor.aggregator.ingestMouseScroll(lines: lines)
        }
        mouseEventMonitor.onClickCell = { [weak self] displayKey, gridX, gridY, button in
            self?.monitor.aggregator.ingestMouseClickCell(displayKey: displayKey, gridX: gridX, gridY: gridY, button: button)
        }
        mouseEventMonitor.onUnavailable = { [weak self] in
            Task { @MainActor in self?.mouseTrackingUnavailable = true }
        }
    }

    func saveHotkey(_ s: HotkeySpec, _ key: String) {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
    }

    func loadHotkey(_ key: String, default def: HotkeySpec) -> HotkeySpec {
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(HotkeySpec.self, from: d) else { return def }
        return s
    }

    /// 把当前三个 spec 注册到 HotkeyManager，并接好触发回调。任何 spec 变化或启动时调用。
    /// 录制期间(`recordingHotkeys`)静默跳过——由 ShortcutRecorder 在录制结束时统一恢复。
    func applyHotkeys() {
        guard !recordingHotkeys else { return }
        HotkeyManager.shared.onFire = { [weak self] action in self?.fireHotkey(action) }
        let result = HotkeyManager.shared.register([
            .toggleListening: hotkeyToggleListening,
            .toggleHUD: hotkeyToggleHUD,
            .showHideWindow: hotkeyShowHideWindow,
        ])
        var failures: Set<String> = []
        for (action, ok) in result where !ok {
            NSLog("RuaKey: RegisterEventHotKey failed for \(action)")
            switch action {
            case .toggleListening: failures.insert("listening")
            case .toggleHUD:       failures.insert("hud")
            case .showHideWindow:  failures.insert("window")
            }
        }
        hotkeyFailures = failures
    }

    private func fireHotkey(_ action: HotkeyAction) {
        switch action {
        case .toggleListening:
            if hotkeyToggleListeningMode == "triple" {
                let now = Date.now
                hotkeyTripleTaps = hotkeyTripleTaps.filter { now.timeIntervalSince($0) <= 0.6 }  // 仅保留 600ms 内
                hotkeyTripleTaps.append(now)
                guard hotkeyTripleTaps.count >= 3 else { return }
                hotkeyTripleTaps.removeAll()
            }
            let turningOn = !isMonitoring
            turningOn ? start() : stop()
            playToggleCue(on: turningOn)
        case .toggleHUD:
            toggleHUD()
            playToggleCue(on: hudVisible)
        case .showHideWindow:
            toggleMainWindow()
        }
    }

    /// 全局热键无任何可视反馈(可能在别的 app 前台触发),用系统短音提示开(亮)/关(闷)。
    private func playToggleCue(on: Bool) {
        NSSound(named: on ? "Pop" : "Bottle")?.play()
    }

    /// 显/隐主窗口。可见 → orderOut;否则激活 app + openWindow 重新浮现。
    /// 用 scene id "main" 的 identifier 定位(标题启发式仅兜底,Settings 窗口标题可能本地化)。
    func toggleMainWindow() {
        let main = NSApp.windows.first(where: isMainContentWindow)
        if let main, main.isVisible {
            setMainContentVisible(false)
            main.orderOut(nil)
            applyActivationPolicy()   // orderOut 不发 willClose,Dock OFF 时需手动收 Dock 图标
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if let openMainWindow { openMainWindow() }
            else { NSWorkspace.shared.open(Bundle.main.bundleURL) }
        }
    }

    private func ensureOnboarding() -> OnboardingController {
        if onboarding == nil {
            onboarding = OnboardingController(appState: self, onClose: { [weak self] in
                self?.onboardingDismissed = true
                // 异步释放面板和它的 SwiftUI 树(别在 willClose 回调里同步释放窗口)——
                // 否则 OnboardingView 的 1.5s 权限轮询计时器会在隐藏后继续跑一整个会话。
                DispatchQueue.main.async { self?.onboarding = nil }
            })
        }
        return onboarding!
    }

    /// 启动 / 权限被拒时调:只在明确 denied 且未被用户「Later」忽略时弹引导。
    /// unknown 可能只是异步探测尚未返回,不能抢先弹窗。
    func showOnboardingIfNeeded() {
        guard permission.requiresOnboarding, !onboardingDismissed, onboarding == nil,
              !silentLaunch, NSApp.isActive, !Self.isRunningTests, !Self.isBriefPreview else { return }
        ensureOnboarding().show()
    }

    /// 从菜单栏 denied banner 主动重开(重置「已忽略」标记)。
    func reopenOnboarding() {
        guard permission != .granted else { return }
        onboardingDismissed = false
        ensureOnboarding().show()
    }

    /// Query on a worker thread even when automatic capture is off. No provider
    /// starts until access is confirmed. An explicit pause cancels a late reply.
    func checkInitialAccess() {
        accessCheck?.cancel()
        let requestIfUnknown = startMonitoringOnLaunch && !silentLaunch && NSApp.isActive
            && !Self.isRunningTests && !Self.isBriefPreview
        accessCheck = Task { @MainActor [weak self] in
            let granted = await Task.detached(priority: .userInitiated) {
                PermissionsChecker.initialAccess(requestIfUnknown: requestIfUnknown)
            }.value
            guard !Task.isCancelled, let self, self.timeReady else { return }
            self.accessCheck = nil
            self.resolveInitialAccess(granted: granted)
        }
    }

    func resolveInitialAccess(granted: Bool) {
        permission = granted ? .granted : .denied
        if granted {
            if startMonitoringOnLaunch || ProcessInfo.processInfo.arguments.contains("--resume-after-grant") { start() }
        } else if isMonitoring {
            captureAccessDenied()
        } else if startMonitoringOnLaunch {
            showOnboardingIfNeeded()
        }
    }

    func captureAccessDenied() {
        permission = .denied
        stop()
        showOnboardingIfNeeded()
    }

    func start() {
        guard timeReady, !isMonitoring else { return }
        guard permission == .granted else {
            if permission == .denied { reopenOnboarding() }
            return
        }
        runtimeWritesEnabled = true
        monitor.start()
        // monitor.start() 异步派起后台 RunLoop 线程；isMonitoring 表示用户意图，
        // keyboardMonitorStatus / isKeyboardListening 才表示 manager 与设备交付健康。
        isMonitoring = true
        // With permission confirmed, non-keyboard feeds also work without a connected board.
        idleWatcher.start()
        appContextWatcher.start()
        // 鼠标监听走 MouseEventMonitor 的 listen-only CGEventTap（在自己的后台 RunLoop
        // 线程上）。这取代了之前会弄死本 app 点击的 NSEvent 全局监听——CGEventTap 在
        // 独立线程 + .listenOnly，绕开主 RunLoop，不干扰自己窗口的事件派发。同时提供
        // 计数 + 屏幕坐标（量化成网格）给点击热力图。
        mouseTrackingUnavailable = false
        mouseEventMonitor.start()
        // 暂停期间挂起的按键音引擎恢复预热(没键自然没声,但冷启不该等到第一击)。
        if typingSoundEnabled { TypingSoundPlayer.shared.start() }
    }

    func stop() {
        accessCheck?.cancel()
        accessCheck = nil
        resetBrief()
        monitor.stop()
        idleWatcher.stop()
        appContextWatcher.stop()
        mouseEventMonitor.stop()
        isMonitoring = false
        keyboardMonitorStatus = .stopped
        liveKeyLabel = "—"
        liveKPM = 0
        liveUnflushed = 0
        // 暂停时没有按键事件,无声;但 AVAudioEngine 的 audio I/O 仍会跑满会话(白耗电),挂起。
        if typingSoundEnabled { TypingSoundPlayer.shared.stop() }
    }

    /// 部分 USB 键盘接收器在屏幕休眠后会重枚举；重建 manager，避免旧 IOHIDDevice 映射静默失效。
    private func recoverKeyboardMonitor() {
        guard isMonitoring, !keyboardRecoveryInFlight else { return }
        keyboardRecoveryInFlight = true
        keyboardMonitorStatus = .recovering
        monitor.stop { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.keyboardRecoveryInFlight = false
                    guard self.isMonitoring else { return }
                    self.monitor.start()
                }
            }
        }
    }

    func openSystemSettings() {
        PermissionsChecker.openInputMonitoringSettings()
    }

    /// 停掉全部运行期 producer，并等待它们的最后一批写入落盘。Quit / erase 共用同一条
    /// 顺序协议，避免两条路径日后只改一边：先截断入口 → 等 producer flush → 关写闸 → 等 writer。
    private func drainRuntimeProducers() async {
        // Stop accepting lifecycle observations before draining their existing queue.
        timeReady = false
        accessCheck?.cancel()
        accessCheck = nil
        resetBrief()
        // 先截断键盘 / 鼠标入口；aggregator.stop() 与下面 drainNow 在同一 serial queue 上，
        // 因此 stop 的最后一次 flush 必然先于 drain completion。
        monitor.stop()
        mouseEventMonitor.stop()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            group.enter()
            idleWatcher.stop {
                DispatchQueue.main.async { group.leave() }
            }
            group.enter()
            appContextWatcher.stop(finalizeWindow: false) {
                DispatchQueue.main.async { group.leave() }
            }
            group.enter()
            monitor.aggregator.drainNow {
                DispatchQueue.main.async { group.leave() }
            }
            group.notify(queue: .main) { continuation.resume() }
        }
        // 每个 completion 都排在同 producer 的 onFlush main block 之后；此刻 pending 已覆盖
        // 最后一批写入。先关闸，防止迟到回调在 barrier 之后排新写，再准确 await 落盘。
        await pendingTimeObservation?.value
        if let coordinator = timeCoordinator {
            // Catch up through every elapsed midnight even if a producer originally
            // requested only the first one. Lifecycle callbacks are stopped during Quit.
            do {
                _ = try await coordinator.transition(.clockTick(at: .now, context: systemTimeContext()))
                timeFailure = nil
            } catch { timeFailure = error.localizedDescription }
        }
        // A boundary release can replay input after the initial stop flush. Timers
        // are stopped, so explicitly seal that final replay before closing writes.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            group.enter(); idleWatcher.stop { DispatchQueue.main.async { group.leave() } }
            group.enter(); appContextWatcher.stop { DispatchQueue.main.async { group.leave() } }
            group.enter(); monitor.aggregator.drainNow { DispatchQueue.main.async { group.leave() } }
            group.notify(queue: .main) { continuation.resume() }
        }
        runtimeWritesEnabled = false
        await pendingRuntimeWrite?.value
        do { try await timeInbox?.drain() }
        catch { timeFailure = error.localizedDescription }
        timeCoordinator = nil
        timeInbox = nil
    }

    /// Quit 前排水:把聚合器里没 flush 的最后一批(≤5s 键击桶 + 鼠标/热力图/per-app 增量)
    /// 和两个 watcher 的活跃秒/前台窗口冲进库,写完再放行退出——否则每次退出固定丢这截。
    /// 带 2s 超时兜底,排水路径异常也绝不卡死退出。由 AppDelegate.applicationShouldTerminate 调。
    func drainBeforeTerminate(_ completion: @escaping @MainActor () -> Void) {
        var finished = false
        let finish: @MainActor () -> Void = {
            guard !finished else { return }
            finished = true
            completion()
        }
        Task { @MainActor in
            await drainRuntimeProducers()
            finish()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { finish() }
        }
    }

    /// 先停掉并排空所有
    /// producer，再等运行期 writer 落盘，防止 erase 后旧 batch 晚到、把已删数据写回来。
    func eraseAllData() async {
        guard !exportingStats, !erasingStats, timeReady else { return }
        erasingStats = true
        defer { erasingStats = false }
        eraseOutcome = nil
        isMonitoring = false
        liveKPM = 0
        if typingSoundEnabled { TypingSoundPlayer.shared.stop() }
        await drainRuntimeProducers()

        let result = DataStore.shared.eraseAll()
        eraseOutcome = result
        guard result != .unchanged else {
            runtimeWritesEnabled = true
            beginTimeStartup()
            return
        }
        statsExportFolder = nil
        // live/today 镜像字段也要清——它们不走库查询,漏了的话 Dashboard/HUD/菜单栏
        // 会一直残留擦除前的今日峰值和未 flush 增量,直到下一次按键 flush 才被冲掉。
        todayLivePeak = 0
        monitor.aggregator.resetDevicePeaks()   // 每设备 gauge 的 running 峰值也清,否则会把擦除前的峰值重写回库
        liveUnflushed = 0
        todayFlushedTotal = 0
        todayDBPeak = 0
        todayPriorMaxTotal7 = 0
        todayPriorMaxPeak7 = 0
        menuToday = MenuToday()
        lastEventAt = nil
        // Drop derived caches so the next refresh starts from zero
        invalidateDayCache()
        milestonesHit = []
        lastMilestone = []
        combosTrends = [:]
        devicesHistory = [:]
        yearHeatmap = []
        // lifetime/月历现在由 refreshInvariants 异步算——擦除后先手动清零,别让旧值挂到任务落地。
        lifetimeTotal = 0
        rawKeyboardLifetimeTotals = [:]
        lifetimeLetters = 0
        lifetimeScroll = 0
        lifetimeClicks = 0
        lifetimeFirstDay = nil
        monthlyHistory12 = []
        monthlyHistoryAll = []
        activeTimeToday = 0
        idleTimeToday = 0
        mouseLeftClicksToday = 0
        mouseRightClicksToday = 0
        mouseMiddleClicksToday = 0
        mouseScrollsToday = 0
        mouseDailyHistory30 = []
        mouseScrollHistory30 = []
        mouseClickHeatmap = ClickHeatmap()
        appsToday = []
        bootDateThisSession = nil
        // 窗口级派生缓存与镜像字段——漏清的话切回看过的窗口会把擦除前的统计原样画出来。
        // (invalidate* 同时 +1 世代号,作废**在途**的后台计算,防擦除前的数据稍后落地。)
        fingerprint = FingerprintStats()
        invalidateFingerprintCache()
        invalidateRhythmCache()
        windowDeviceBreakdown = []
        windowDeviceProfiles = [:]
        invalidateDeviceWindowCache()
        invalidateMouseWindowCache()
        // 同理 +1:作废在途的 Records 页 / 窗口设备统计后台计算(擦除前的数据别再落地)。
        recordsGeneration &+= 1
        snapshotGeneration &+= 1
        refreshSnapshots()
        // 擦除成功 → 重启自身,让下次启动(独占)的 VACUUM 立刻把空库缩到最小,而不是把一坨空页文件留到
        // 用户下次手动重启(常驻菜单栏可能数天不重启,期间删 app 还会在 App Support 留个膨胀孤儿)。数据此刻
        // 已删(隐私即时生效),重启只为回收磁盘体积。不能在库还开着时原地 VACUUM——那要跟 SwiftData 的连接抢
        // WAL/锁,正是开库前独占 VACUUM 存在的原因。
        // A committed erase with unfinished preference cleanup is replayed by
        // KeyboardIdentityStore on relaunch. Never ask the user to erase again.
        if result == .cleanupPending {
            try? await Task.sleep(for: .seconds(2))
        }
        relaunchApp()
    }

    /// 通用无重叠重启(eraseAllData 回收磁盘 / 切换 UI 语言共用):先派一个 sh 子进程「等本进程退出、再
    /// `open` 自身」,绝不让新旧两个实例同时持库(否则新实例开库前的 VACUUM 不再独占)。`NSApp.terminate`
    /// 触发干净退出 → SwiftData checkpoint WAL、把删除落进主库 freelist → 新进程 `DataStore.init` 的
    /// `vacuumStore`(若被 eraseAll armed)独占把空页缩还系统。子进程起不来就放弃重启(已 `return`、
    /// 不 terminate),失败也安全。
    func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        let pid = ProcessInfo.processInfo.processIdentifier
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"\(bundlePath)\""]
        guard (try? task.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    func scheduleRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // 主窗隐藏时停掉常规全量刷新，但午夜滚日仍须执行一次，否则菜单栏/HUD 会
                // 继续显示昨天的数据。rollover 自己会发起新日快照。
                let knownDay = self.lastKnownToday
                self.observeTime(.clockTick(at: .now, context: self.systemTimeContext()))
                await self.pendingTimeObservation?.value
                self.checkDayRollover()
                guard self.isMainContentVisible, self.lastKnownToday == knownDay else { return }
                self.refreshVisibleContentAfterPendingWrites(invariants: true)
            }
        }
    }

    /// 通过 RuntimeStoreWriter 冻结模式汇总、压缩旧桶并清理持久历史。
    /// 启动后延迟首跑，之后每 30 分钟排入同一写队列，避免与采集写入竞争。
    func scheduleMaintenance() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            Task { @MainActor [weak self] in self?.enqueueRuntimeWrite { writer in try? await writer.maintainTime() } }
        }
        maintenanceTimer?.invalidate()
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enqueueRuntimeWrite { writer in try? await writer.maintainTime() } }
        }
    }

    /// 当前是否有可见的主窗口(排除 HUD/菜单栏弹窗这类 NSPanel)。
    private var mainWindowVisible: Bool {
        NSApp.windows.contains { !($0 is NSPanel) && $0.isVisible && $0.canBecomeMain }
    }

    /// SwiftUI `Window(id: "main")` 的窗口识别。identifier 是主路径；固定标题仅兜底旧系统，
    /// 明确排除 Settings 与所有 Panel，避免设置窗打开时唤醒主内容快照。
    private func isMainContentWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel) else { return false }
        if let identifier = window.identifier?.rawValue, !identifier.isEmpty {
            return identifier.hasPrefix("main")
        }
        return window.canBecomeMain && window.title == "RuaKey"
    }

    private func setMainContentVisible(_ visible: Bool) {
        guard isMainContentVisible != visible else { return }
        isMainContentVisible = visible
        if visible { refreshVisibleContentAfterPendingWrites(invariants: false) }
    }

    /// 主窗口从隐藏态恢复：先跨过 writer barrier，再启动后台快照，避免读到最后一批写入前的旧值。
    private func refreshVisibleContentAfterPendingWrites(invariants: Bool) {
        guard timeReady else { return }
        let pending = pendingRuntimeWrite
        let knownDay = lastKnownToday
        Task { @MainActor [weak self] in
            await pending?.value
            guard let self, self.isMainContentVisible else { return }
            self.checkDayRollover()
            // 跨日路径本身已触发一次重建；常规路径才在这里发起本轮刷新。
            if self.lastKnownToday == knownDay {
                self.refreshSnapshots(invariants: invariants)
                // orderOut / 最小化期间这些页面不吃 hot 更新；SwiftUI 树通常不会重建，
                // 不能依赖子 View 的 .task 再跑，恢复窗口时显式补当前页。
                switch self.mainSelection {
                case "mouse":
                    self.refreshMouseSnapshot()
                case "dashboard", "fingerprint":
                    self.refreshFingerprint()
                case "records":
                    self.refreshFingerprint()
                    self.refreshRecords()
                default:
                    break   // rhythm / sources 已由 refreshSnapshots 门控刷新
                }
            }
        }
    }

    func hideInitialMainWindow() {
        for window in NSApp.windows where isMainContentWindow(window) {
            window.orderOut(nil)
        }
        setMainContentVisible(false)
        applyActivationPolicy()
    }

    /// 仅由 main scene 的 SwiftUI 根视图调用；窗口通知负责 close / miniaturize / orderOut 兜底。
    func mainContentDidAppear() {
        setMainContentVisible(true)
    }
    func mainContentDidDisappear() { setMainContentVisible(false) }

    /// 按 showDockIcon + 窗口状态切换 Dock 图标。
    /// - ON:始终 `.regular`(Dock 图标常驻,关窗也在)。
    /// - OFF:**主窗口可见时 `.regular`**(露 Dock 图标),**关窗后 `.accessory`**(隐藏 Dock、
    ///   退后台)。关窗不退出 App(见 AppDelegate.applicationShouldTerminateAfterLastWindowClosed)。
    func applyActivationPolicy() {
        let target: NSApplication.ActivationPolicy = showDockIcon || mainWindowVisible ? .regular : .accessory
        guard NSApp.activationPolicy() != target, NSApp.setActivationPolicy(target) else { return }
        if target == .regular { applyAppIcon() }
    }

    /// 监听主窗口开/关 —— Dock OFF 时据此在「关窗隐藏 Dock / 开窗显示 Dock」之间切换。
    func observeWindowState() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let window = note.object as? NSWindow, self.isMainContentWindow(window) {
                    self.setMainContentVisible(true)
                    self.whatsNewController.showPendingIfNeeded()
                    if !self.silentLaunch && self.startMonitoringOnLaunch {
                        self.showOnboardingIfNeeded()
                    }
                }
                self.applyActivationPolicy()
            }
        }
        // willClose 早于窗口从 NSApp.windows 移除,延一拍再评估窗口可见性。
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let window = note.object as? NSWindow, self.isMainContentWindow(window) {
                    self.setMainContentVisible(false)
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { self.applyActivationPolicy() } }
            }
        }
        center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow,
                      self.isMainContentWindow(window) else { return }
                self.setMainContentVisible(false)
            }
        }
        center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow,
                      self.isMainContentWindow(window) else { return }
                self.setMainContentVisible(true)
            }
        }
        // AppKit 没有公开的 orderOut/orderFront 通知；可见性切换会触发 occlusion-state 变化，
        // 这里按 isVisible / isMiniaturized 判定，不能直接用 occlusionState（被别窗完全遮住仍算内容窗口开着）。
        center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow,
                      self.isMainContentWindow(window) else { return }
                self.setMainContentVisible(window.isVisible && !window.isMiniaturized)
            }
        }
        // 睡眠时按住的修饰键 key-up 在唤醒后不会补发——清掉,防止卡死的 ⌘/⌥ 把之后
        // 所有按键都污染成组合键(同 KeyboardMonitor 设备拔出路径的兜底)。
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.aggregator.resetModifiers() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.observeTime(.resume(at: .now, context: self.systemTimeContext()))
                self.recoverKeyboardMonitor()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.observeTime(.resume(at: .now, context: self.systemTimeContext()))
                self.recoverKeyboardMonitor()
            }
        }
    }
}
