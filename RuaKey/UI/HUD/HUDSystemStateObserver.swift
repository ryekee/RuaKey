import AppKit

/// Kept separate from AppState construction to avoid re-entering SwiftUI's startup graph.
@MainActor
final class HUDStartupGate {
    private(set) var completed = false
    func complete(startHUD: () -> Void, startObservers: () -> Void) {
        guard !completed else { return }
        completed = true
        startHUD()
        startObservers()
    }
}

/// Observes public presentation state, foreground window geometry, and session metadata.
/// Screen wake alone does not establish an unlocked, interactive desktop.
@MainActor
final class HUDSystemStateObserver {
    var onChange: ((Bool, Bool) -> Void)?
    var onFocusedScreen: ((NSScreen?) -> Void)?
    var onBoundary: ((BriefEndReason, BriefInstant) -> Void)?
    private let readState: @MainActor () -> (Bool, Bool)
    private let observeSystem: Bool
    private var running = false
    private var sleeping = false
    private var locked = false
    private var lastState: (Bool, Bool)?
    private var foregroundFullScreen = false
    private var screenRequestPending = false
    private var timer: Timer?
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var presentationObservation: NSKeyValueObservation?

    init(readState: @escaping @MainActor () -> (Bool, Bool) = HUDSystemStateObserver.systemState,
         observeSystem: Bool = true) {
        self.readState = readState
        self.observeSystem = observeSystem
    }
    static func systemState() -> (Bool, Bool) {
        let full = NSApp.currentSystemPresentationOptions.contains(.fullScreen)
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return (full, false) }
        let onConsole = session[kCGSessionOnConsoleKey as String] as? Bool ?? false
        let screenLocked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        return (full, onConsole && !screenLocked)
    }
    func start() {
        guard !running else { return }
        running = true
        refresh()
        guard observeSystem else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.sleep() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.wake() }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.lock() }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.unlock() }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.refresh() }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.refresh() }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, NSNotification.Name("com.apple.screenIsLocked")) { $0.lock() }
        observe(distributed, NSNotification.Name("com.apple.screenIsUnlocked")) { $0.unlock() }
        presentationObservation = NSApp.observe(\.currentSystemPresentationOptions, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        let fallback = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        fallback.tolerance = 1.0
        timer = fallback
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor (HUDSystemStateObserver) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.running { action(self) } }
        }
        tokens.append((center, token))
    }
    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        presentationObservation = nil
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll(); lastState = nil
        foregroundFullScreen = false; screenRequestPending = false
        sleeping = false; locked = false
    }
    func refresh() {
        guard running else { return }
        let ready = publishState()
        guard observeSystem, ready, !screenRequestPending else { return }
        screenRequestPending = true
        OverlayScreenTarget.shared.resolve { [weak self] target in
            guard let self, self.running else { return }
            self.screenRequestPending = false
            self.foregroundFullScreen = target.windowIsFullScreen
            if self.publishState() { self.onFocusedScreen?(target.screen) }
        }
    }
    @discardableResult private func publishState() -> Bool {
        let (systemFullScreen, systemReady) = readState()
        let full = systemFullScreen || foregroundFullScreen
        let ready = systemReady && !sleeping && !locked
        if lastState?.1 == true, !ready, !sleeping, !locked { onBoundary?(.locked, .now) }
        if lastState?.0 != full || lastState?.1 != ready {
            lastState = (full, ready)
            onChange?(full, ready)
        }
        return ready
    }
    func lock() {
        guard running, !locked else { return }
        onBoundary?(.locked, .now)
        locked = true; refresh()
    }
    func unlock() { guard running else { return }; locked = false; refresh() }
    func sleep() {
        guard running, !sleeping else { return }
        onBoundary?(.sleep, .now)
        sleeping = true; refresh()
    }
    func wake() { guard running else { return }; sleeping = false; refresh() }
    deinit {
        timer?.invalidate()
        for (center, token) in tokens { center.removeObserver(token) }
    }
}
