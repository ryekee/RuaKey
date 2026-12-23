import AppKit
import Observation
import SwiftUI

/// Event-driven coordinator between native input hooks and the 3D WebGL BuddyScene.
/// The 60fps spring kinematics, blinking, and idle auto-sleep all live inside `BuddyScene`.
@MainActor
@Observable
final class TypingCompanionAnimator {
    private(set) var keyboard: CompanionKeyboard
    private(set) var isVisible = false
    private(set) var reduceMotion = false

    @ObservationIgnored var commandSink: ((TypingCompanionCommand) -> Void)?
    @ObservationIgnored var pointerDirection: (() -> CGVector?)?

    @ObservationIgnored private var tracksPointer = false
    @ObservationIgnored private var pointerTimer: Timer?
    @ObservationIgnored private var lastPointerDirection: CGVector?

    init(layout: KBLayout) {
        keyboard = CompanionKeyboard(layout: layout)
    }

    func setLayout(_ layout: KBLayout) {
        guard keyboard.layoutID != layout.id else { return }
        keyboard = CompanionKeyboard(layout: layout)
    }

    func pressKey(page: UInt32, usage: UInt32) {
        guard isVisible, let index = keyboard.keyIndex(page: page, usage: usage) else { return }
        commandSink?(.pressKey(index))
    }

    func press(_ target: TypingCompanionMotion.Target) {
        guard isVisible else { return }
        switch target {
        case .key(let index):
            commandSink?(.pressKey(index))
        case .trackpad:
            samplePointer(force: true)
            commandSink?(.trackpad)
        }
    }

    func lookToward(_ direction: CGVector) {
        guard isVisible, !reduceMotion else { return }
        emitPointer(direction)
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        lastPointerDirection = nil
        syncPointerTimer()
    }

    func setReduceMotion(_ reduced: Bool) {
        guard reduced != reduceMotion else { return }
        reduceMotion = reduced
        syncPointerTimer()
    }

    func setPointerTracking(_ enabled: Bool) {
        guard enabled != tracksPointer else { return }
        tracksPointer = enabled
        lastPointerDirection = nil
        syncPointerTimer()
    }

    private func syncPointerTimer() {
        let shouldPoll = isVisible && tracksPointer && !reduceMotion
        guard shouldPoll else {
            pointerTimer?.invalidate()
            pointerTimer = nil
            return
        }
        guard pointerTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.samplePointer(force: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
        samplePointer(force: false)
    }

    private func samplePointer(force: Bool) {
        guard isVisible, tracksPointer, !reduceMotion, let direction = pointerDirection?() else { return }
        let clamped = Self.clampDirection(direction)
        let moved = lastPointerDirection.map { hypot($0.dx - clamped.dx, $0.dy - clamped.dy) > 0.008 } ?? false
        if force || moved {
            emitPointer(clamped)
        }
        if force || moved || lastPointerDirection == nil {
            lastPointerDirection = clamped
        }
    }

    private func emitPointer(_ direction: CGVector) {
        let clamped = Self.clampDirection(direction)
        commandSink?(.pointer(dx: Double(clamped.dx), dy: Double(clamped.dy)))
    }

    static func clampDirection(_ direction: CGVector) -> CGVector {
        let dx = direction.dx.isFinite ? max(-1, min(1, direction.dx)) : 0
        let dy = direction.dy.isFinite ? max(-1, min(1, direction.dy)) : 0
        return CGVector(dx: dx, dy: dy)
    }

    deinit { pointerTimer?.invalidate() }
}

@MainActor
final class TypingCompanionController {
    private let panel: NSPanel
    private let animator: TypingCompanionAnimator
    private let mouseLocation: () -> NSPoint
    private let scrollEventCount: () -> UInt32
    private let isFullScreen: @MainActor (_ includeForegroundWindow: Bool) -> Bool
    private let uptime: () -> TimeInterval
    private var corner: AppState.HUDCorner
    private var wantsShown = false
    private var dodgeCursor: Bool
    private var hideInFullScreen: Bool
    private var autoHideSeconds: Int
    private var lastActivity: TimeInterval?
    private var tracksPointer = false
    private var lastMouseSample: (location: NSPoint, scrollCount: UInt32)?
    private var visibilityTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var screenRequestPending = false

    init(corner: AppState.HUDCorner, layout: KBLayout = KBLayouts.macbook,
         dodgeCursor: Bool = true,
         autoHideSeconds: Int = 0, hideInFullScreen: Bool = true,
         mouseLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation },
         scrollEventCount: @escaping () -> UInt32 = {
             CGEventSource.counterForEventType(.combinedSessionState, eventType: .scrollWheel)
         },
         isFullScreen: @escaping @MainActor (_ includeForegroundWindow: Bool) -> Bool = {
             OverlayScreenTarget.isFullScreen(includeForegroundWindow: $0)
         },
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.corner = corner
        self.dodgeCursor = dodgeCursor
        self.hideInFullScreen = hideInFullScreen
        self.autoHideSeconds = autoHideSeconds
        self.mouseLocation = mouseLocation
        self.scrollEventCount = scrollEventCount
        self.isFullScreen = isFullScreen
        self.uptime = uptime
        animator = TypingCompanionAnimator(layout: layout)
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.title = String(localized: "Typing Buddy")
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.ignoresCycle]
        panel.applyOverlayFullScreenPreference(hide: hideInFullScreen)
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = NSHostingView(rootView: TypingCompanionView(animator: animator))
        animator.pointerDirection = { [weak self] in self?.cursorDirection() }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
    }

    func setShown(_ shown: Bool) {
        let waking = shown && !wantsShown
        if waking {
            if lastActivity == nil { lastActivity = uptime() }
            reposition(on: OverlayScreenTarget.cursorScreen())
        }
        wantsShown = shown
        syncVisibilityTimer()
        if waking { followActiveScreenIfNeeded() }
    }

    func setDodgeCursor(_ enabled: Bool) {
        dodgeCursor = enabled
        syncVisibilityTimer()
    }

    func setAutoHideSeconds(_ seconds: Int) {
        autoHideSeconds = seconds
        syncVisibilityTimer()
    }

    func setHideInFullScreen(_ hide: Bool) {
        hideInFullScreen = hide
        panel.applyOverlayFullScreenPreference(hide: hide)
        applyVisibility()
    }

    private func isIdle(at now: TimeInterval) -> Bool {
        guard autoHideSeconds > 0, let lastActivity else { return false }
        return now - lastActivity >= Double(autoHideSeconds)
    }

    private func recordActivity() {
        guard wantsShown else { return }
        if hideInFullScreen && isFullScreen(false) {
            applyVisibility()
            return
        }
        let now = uptime()
        let wasIdle = isIdle(at: now)
        lastActivity = now
        if wasIdle {
            syncVisibilityTimer()
            followActiveScreenIfNeeded()
        }
    }

    private func stopVisibilityTimer() {
        visibilityTimer?.invalidate()
        visibilityTimer = nil
    }

    private func syncVisibilityTimer() {
        let samplesMouse = wantsShown && tracksPointer && autoHideSeconds > 0
        if samplesMouse {
            if lastMouseSample == nil { lastMouseSample = mouseActivitySample() }
        } else {
            lastMouseSample = nil
        }

        let interval = dodgeCursor || samplesMouse ? 0.1 : 0.5
        let checksVisibility = wantsShown && !isIdle(at: uptime()) && (dodgeCursor || autoHideSeconds > 0)
        if !samplesMouse && !checksVisibility {
            stopVisibilityTimer()
        } else if visibilityTimer?.timeInterval != interval {
            stopVisibilityTimer()
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkVisibility() }
            }
            visibilityTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        applyVisibility()
    }

    private func mouseActivitySample() -> (location: NSPoint, scrollCount: UInt32) {
        (mouseLocation(), scrollEventCount())
    }

    private func checkVisibility() {
        // Keep mouse wake-up independent of the animation timer and Reduce Motion.
        // Only the current sample is retained, and only while auto-hide is armed.
        if let previous = lastMouseSample {
            let current = mouseActivitySample()
            lastMouseSample = current
            if current.location != previous.location || current.scrollCount != previous.scrollCount {
                recordActivity()
            }
        }
        applyVisibility()
    }

    private func applyVisibility() {
        let awake = wantsShown && !isIdle(at: uptime())
        if !awake && lastMouseSample == nil { stopVisibilityTimer() }
        let canShow = awake && !(dodgeCursor && panel.frame.contains(mouseLocation()))
        // The shared observer can lag at Space transitions. Check current window state
        // before ordering a hidden panel front, including on single-display setups.
        let showsPanel = canShow && !(hideInFullScreen && isFullScreen(!panel.isVisible))
        if showsPanel != panel.isVisible {
            if showsPanel { panel.orderFrontRegardless() }
            else { panel.orderOut(nil) }
        }
        animator.setVisible(showsPanel && panel.isOnActiveSpace)
    }

    func setCorner(_ corner: AppState.HUDCorner) {
        self.corner = corner
        reposition()
    }

    func press(_ target: TypingCompanionMotion.Target) {
        recordActivity()
        animator.press(target)
    }

    func pressKey(page: UInt32, usage: UInt32) {
        recordActivity()
        animator.pressKey(page: page, usage: usage)
    }

    func setLayout(_ layout: KBLayout) {
        animator.setLayout(layout)
    }

    func setPointerTracking(_ enabled: Bool) {
        guard enabled != tracksPointer else { return }
        tracksPointer = enabled
        animator.setPointerTracking(enabled)
        syncVisibilityTimer()
    }

    /// Converts raw pointer position into a bounded normalized direction in `[-1, 1]`.
    /// Scales softly with display dimensions so far-side screen movement retains full
    /// trackpad glide sensitivity. Raw screen pixels never leave this method.
    static func normalizedCursorDirection(cursor: NSPoint, panelFrame: CGRect,
                                          screenFrame: CGRect? = nil) -> CGVector {
        let dx = cursor.x - panelFrame.midX
        let dy = panelFrame.maxY - panelFrame.height * 0.35 - cursor.y
        let scaleX = max(220.0, (screenFrame?.width ?? 800.0) * 0.45)
        let scaleY = max(160.0, (screenFrame?.height ?? 600.0) * 0.45)
        return CGVector(dx: dx / hypot(dx, scaleX), dy: dy / hypot(dy, scaleY))
    }

    private func cursorDirection() -> CGVector {
        Self.normalizedCursorDirection(
            cursor: mouseLocation(),
            panelFrame: panel.frame,
            screenFrame: panel.screen?.visibleFrame ?? OverlayScreenTarget.cursorScreen()?.visibleFrame
        )
    }

    func followActiveScreenIfNeeded() {
        applyVisibility()
        guard wantsShown, !isIdle(at: uptime()), NSScreen.screens.count > 1, !screenRequestPending else { return }
        screenRequestPending = true
        OverlayScreenTarget.shared.resolve { [weak self] target in
            guard let self else { return }
            self.screenRequestPending = false
            self.follow(screen: target.screen)
        }
    }

    func follow(screen: NSScreen?) {
        applyVisibility()
        guard let screen, wantsShown, !isIdle(at: uptime()), panel.screen?.frame != screen.frame else { return }
        reposition(on: screen)
    }

    private func reposition(on target: NSScreen? = nil) {
        guard let screen = target ?? panel.screen ?? OverlayScreenTarget.cursorScreen() else { return }
        panel.setFrame(Self.frame(in: screen.visibleFrame, corner: corner), display: panel.isVisible)
        applyVisibility()
    }

    static func frame(in visible: CGRect, corner: AppState.HUDCorner) -> CGRect {
        let inset: CGFloat = 16
        let stage = TypingCompanionDesk.size
        let scale = max(0, min(0.875, (visible.width - 2 * inset) / stage.width,
                               (visible.height - 2 * inset) / stage.height))
        let width = stage.width * scale
        let height = stage.height * scale
        let x: CGFloat
        switch corner {
        case .topLeft, .bottomLeft: x = visible.minX + inset
        case .topCenter, .bottomCenter: x = visible.midX - width / 2
        case .topRight, .bottomRight: x = visible.maxX - inset - width
        }
        let y: CGFloat
        switch corner {
        case .topLeft, .topCenter, .topRight: y = visible.maxY - inset - height
        case .bottomLeft, .bottomCenter, .bottomRight: y = visible.minY + inset
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    deinit {
        visibilityTimer?.invalidate()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }
}
