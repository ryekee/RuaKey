import AppKit

extension NSWindow {
    func applyOverlayFullScreenPreference(hide: Bool) {
        // Let WindowServer enforce this even when the foreground app does not
        // expose its full-screen state through presentation options.
        let placement: CollectionBehavior = hide ? .fullScreenNone : .fullScreenAuxiliary
        let behavior = collectionBehavior.subtracting([.fullScreenNone, .fullScreenAuxiliary])
            .union([.canJoinAllSpaces, placement])
        if collectionBehavior != behavior { collectionBehavior = behavior }
    }
}

/// Both overlays use foreground window bounds to select a screen. The shared
/// request reads PID and bounds off the main thread, then discards the bounds.
@MainActor
final class OverlayScreenTarget {
    static let shared = OverlayScreenTarget()

    struct Target {
        var screen: NSScreen?
        var windowIsFullScreen: Bool = false
    }

    private var callbacks: [(Target) -> Void] = []
    private var cachedFullScreen: (pid: pid_t, value: Bool, at: TimeInterval)?

    static func cursorScreen() -> NSScreen? {
        let cursor = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(cursor) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func displayID(_ screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    func resolve(_ callback: @escaping (Target) -> Void) {
        guard let primary = NSScreen.screens.first else {
            callback(Target())
            return
        }
        callbacks.append(callback)
        guard callbacks.count == 1 else { return }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let primaryHeight = primary.frame.height
        let displays = NSScreen.screens.map { (frame: $0.frame, topInset: $0.safeAreaInsets.top) }
        DispatchQueue.global(qos: .utility).async {
            let bounds = Self.frontmostWindowBounds(pid: pid, primaryHeight: primaryHeight, displays: displays)
            DispatchQueue.main.async {
                let screens = NSScreen.screens
                let foreground = pid == NSWorkspace.shared.frontmostApplication?.processIdentifier ? bounds : nil
                let center = foreground.map { CGPoint(x: $0.midX, y: $0.midY) }
                let index = Self.targetIndex(windowCenter: center, primaryHeight: primaryHeight,
                                             pointer: NSEvent.mouseLocation, screenFrames: screens.map(\.frame))
                let screen = index.map { screens[$0] } ?? Self.cursorScreen()
                let fullScreen = if let foreground, let screen {
                    Self.fillsDisplay(windowBounds: foreground, primaryHeight: primaryHeight,
                                      display: screen.frame, safeTopInset: screen.safeAreaInsets.top)
                } else { false }
                let target = Target(screen: screen, windowIsFullScreen: fullScreen)
                if let pid, pid == NSWorkspace.shared.frontmostApplication?.processIdentifier {
                    self.cachedFullScreen = (pid, fullScreen, ProcessInfo.processInfo.systemUptime)
                }
                let callbacks = self.callbacks
                self.callbacks.removeAll()
                for callback in callbacks { callback(target) }
            }
        }
    }

    static func isFullScreen(includeForegroundWindow: Bool) -> Bool {
        if NSApp.currentSystemPresentationOptions.contains(.fullScreen) { return true }
        guard includeForegroundWindow, let primary = NSScreen.screens.first else { return false }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let now = ProcessInfo.processInfo.systemUptime
        if let pid, let cached = shared.cachedFullScreen,
           cached.pid == pid, now - cached.at < 0.5 {
            return cached.value
        }
        let displays = NSScreen.screens.map { (frame: $0.frame, topInset: $0.safeAreaInsets.top) }
        guard let bounds = frontmostWindowBounds(pid: pid, primaryHeight: primary.frame.height, displays: displays)
        else {
            if let pid { shared.cachedFullScreen = (pid, false, now) }
            return false
        }
        let value = displays.contains {
            fillsDisplay(windowBounds: bounds, primaryHeight: primary.frame.height,
                         display: $0.frame, safeTopInset: $0.topInset)
        }
        if let pid { shared.cachedFullScreen = (pid, value, now) }
        return value
    }

    static func targetIndex(windowCenter: CGPoint?, primaryHeight: CGFloat,
                            pointer: CGPoint, screenFrames: [CGRect]) -> Int? {
        // WindowServer uses a top-left origin. AppKit uses a bottom-left origin.
        let focus = windowCenter.map { CGPoint(x: $0.x, y: primaryHeight - $0.y) }
        return focus.flatMap { point in screenFrames.firstIndex { $0.contains(point) } }
            ?? screenFrames.firstIndex { $0.contains(pointer) }
    }

    nonisolated static func fillsDisplay(windowBounds: CGRect, primaryHeight: CGFloat,
                                         display: CGRect, safeTopInset: CGFloat = 0) -> Bool {
        let top = primaryHeight - display.maxY
        let tolerance: CGFloat = 3
        let reachesTop = abs(windowBounds.minY - top) <= tolerance
            || abs(windowBounds.minY - (top + safeTopInset)) <= tolerance
        return abs(windowBounds.minX - display.minX) <= tolerance
            && abs(windowBounds.maxX - display.maxX) <= tolerance
            && reachesTop
            && abs(windowBounds.maxY - (top + display.height)) <= tolerance
    }

    private nonisolated static func frontmostWindowBounds(
        pid: pid_t?, primaryHeight: CGFloat, displays: [(frame: CGRect, topInset: CGFloat)]
    ) -> CGRect? {
        guard let pid,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  // System sharing pills and titlebar accessories can be listed
                  // before the focused window at the same layer.
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width >= 120, rect.height >= 90
            else { continue }
            // A video player can place its full-screen surface above ordinary windows.
            if layer == 0 || (layer > 0 && displays.contains {
                fillsDisplay(windowBounds: rect, primaryHeight: primaryHeight,
                             display: $0.frame, safeTopInset: $0.topInset)
            }) { return rect }
        }
        return nil
    }
}
