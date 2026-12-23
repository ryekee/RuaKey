import AppKit
import SwiftUI

/// One nonactivating panel and one chrome/blur contour, shared by the live HUD and Brief.
@MainActor
final class HUDController: NSWindowController {
    private weak var appState: AppState?
    private let mouseLocation: () -> NSPoint
    private let host: NSHostingView<AnyView>
    private let briefHost = NSHostingView(rootView: AnyView(EmptyView()))
    private let container = NSView()
    private let contentClip = NSView()
    private let blur = NSVisualEffectView()
    private let chrome = CAShapeLayer()
    private let highlight = CAGradientLayer()
    private let highlightMask = CAShapeLayer()
    private let clipMask = CAShapeLayer()
    private let animator = HUDTransitionAnimator()
    var compactContentOpacity: CGFloat { host.alphaValue }
    private var wantsShown = false
    private var mouseInside = false
    private var hoverTimer: Timer?
    private var screenParamsObserver: NSObjectProtocol?
    private var followState = HUDFollowState()
    private var displayedSummary: BriefSummary?
    // Separate from real session summaries; kept through collapse when HUD is disabled.
    private var previewPresentation: BriefPresentationState?
    private var previewTimer: Timer?
    var isPreviewingBrief: Bool { previewPresentation != nil }
    var isShowingBrief: Bool { displayedSummary != nil }
    private var expanded = false
    private var transitioning = false
    private var currentFrame: HUDMorphFrame?
    private var compactRect = CGRect.zero
    private var briefRect = CGRect.zero
    private var edge = HUDExpansionEdge.bottom

    private var presentationVisibility: BriefVisibility? {
        guard var visibility = appState?.briefVisibility else { return nil }
        if isPreviewingBrief {
            visibility.hudEnabled = true
            visibility.briefEnabled = true
        }
        return visibility
    }

    init(appState: AppState, mouseLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
        self.appState = appState
        self.mouseLocation = mouseLocation
        host = NSHostingView(rootView: AnyView(HUDView(usesExternalChrome: true).environment(appState)))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 100),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "RuaKey HUD"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.applyOverlayFullScreenPreference(hide: appState.hudHideInFullScreen)
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        container.frame = panel.contentRect(forFrameRect: panel.frame)
        container.wantsLayer = true
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.maskImage = Self.roundedMask(radius: HUDView.cornerRadius)
        container.addSubview(blur)
        let chromeView = NSView(frame: container.bounds)
        chromeView.autoresizingMask = [.width, .height]
        chromeView.wantsLayer = true
        chrome.fillColor = NSColor(RKColor.well).withAlphaComponent(0.66).cgColor
        chrome.strokeColor = NSColor(RKColor.border).cgColor
        chrome.lineWidth = 1
        chromeView.layer?.addSublayer(chrome)
        highlight.colors = [NSColor.clear.cgColor, NSColor(RKColor.insetHi).cgColor]
        highlight.startPoint = CGPoint(x: 0.5, y: 0.5)
        highlight.endPoint = CGPoint(x: 0.5, y: 1)
        highlightMask.fillColor = nil
        highlightMask.strokeColor = NSColor.white.cgColor
        highlightMask.lineWidth = 1
        highlight.mask = highlightMask
        chromeView.layer?.addSublayer(highlight)
        container.addSubview(chromeView)
        contentClip.frame = container.bounds
        contentClip.autoresizingMask = [.width, .height]
        contentClip.wantsLayer = true
        contentClip.layer?.mask = clipMask
        contentClip.addSubview(host)
        contentClip.addSubview(briefHost)
        briefHost.alphaValue = 0
        container.addSubview(contentClip)
        panel.contentView = container
        super.init(window: panel)
        animator.onFrame = { [weak self] frame in self?.applyMorph(frame) }
        animator.onComplete = { [weak self] in self?.completeTransition() }
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let id = self.followState.frozenDisplayID,
                   !NSScreen.screens.contains(where: { OverlayScreenTarget.displayID($0) == id }) {
                    self.animator.cancel()
                    if let screen = self.cheapActiveScreen { self.followState.freeze(displayID: OverlayScreenTarget.displayID(screen)) }
                    self.currentFrame = nil
                }
                self.reposition()
            }
        }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }
    deinit {
        hoverTimer?.invalidate()
        previewTimer?.invalidate()
        if let screenParamsObserver { NotificationCenter.default.removeObserver(screenParamsObserver) }
    }
    override func close() {
        finishPreview()
        animator.cancel(); stopHoverTimer(); followState.unfreeze()
        super.close()
    }
    func previewBrief(_ summary: BriefSummary) {
        guard let app = appState else { return }
        previewTimer?.invalidate(); previewTimer = nil
        previewPresentation = BriefPresentationState(diagnosticScope: .preview)
        // Observe lock/fullscreen even when the user's ordinary HUD is switched off.
        app.syncHUDSystemObserver()
        guard let visibility = presentationVisibility, visibility.permitsBrief else {
            finishPreview()
            releaseTemporaryHUDIfNeeded()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        previewPresentation?.receive(.ended(summary, reason: .keyboardSwitch), visibility: visibility, now: now)
        // Preserve a real Brief's remaining display time while the sample covers it.
        app.briefPresentation.hover(true, now: now)
        refreshBrief()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.previewPresentation?.advance(now: ProcessInfo.processInfo.systemUptime)
                if self.previewPresentation?.visible == nil {
                    self.previewTimer?.invalidate(); self.previewTimer = nil
                    self.refreshBrief()
                }
            }
        }
        previewTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func finishPreview() {
        guard isPreviewingBrief else { return }
        previewTimer?.invalidate(); previewTimer = nil
        previewPresentation = nil
        appState?.briefPresentation.hover(false, now: ProcessInfo.processInfo.systemUptime)
        appState?.syncHUDSystemObserver()
    }
    private func releaseTemporaryHUDIfNeeded() {
        guard !isPreviewingBrief, let app = appState, !app.hudVisible, app.hudController === self else { return }
        close()
        app.hudController = nil
    }
    private func hoverDisplayedBrief(_ inside: Bool) {
        // Rendered content survives its logical dismissal until the collapse finishes.
        // It must no longer forward pointer events to either presentation in that interval.
        guard expanded else { return }
        if isPreviewingBrief {
            previewPresentation?.hover(inside, now: ProcessInfo.processInfo.systemUptime)
        } else {
            appState?.hoverBrief(inside)
        }
    }
    private func dismissDisplayedBrief(id: UUID) {
        if previewPresentation?.visible?.id == id {
            dismissBriefPreview()
        } else {
            appState?.dismissBrief(id: id)
        }
    }
    func dismissBriefPreview() {
        guard isPreviewingBrief else { return }
        previewPresentation?.dismiss()
        previewTimer?.invalidate(); previewTimer = nil
        refreshBrief()
    }
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let size = radius * 2 + 1
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
    func setShown(_ shown: Bool) {
        wantsShown = shown
        if shown, displayedSummary == nil { reposition() }
        syncHoverTimer()
        applyVisibility()
    }
    func setHideInFullScreen(_ hide: Bool) {
        window?.applyOverlayFullScreenPreference(hide: hide)
    }
    func refreshBrief() {
        guard let app = appState, let visibility = presentationVisibility else { return }
        previewPresentation?.updateVisibility(visibility, now: ProcessInfo.processInfo.systemUptime)
        guard visibility.permitsHUD else {
            animator.cancel(); transitioning = false; expanded = false
            displayedSummary = nil; currentFrame = nil; followState.unfreeze()
            briefHost.rootView = AnyView(EmptyView()); briefHost.alphaValue = 0
            stopHoverTimer(); window?.orderOut(nil)
            finishPreview()
            releaseTemporaryHUDIfNeeded()
            return
        }
        // A hard suppression discarded the expanded presentation. Restore the compact
        // contour and content alpha before ordinary visibility can order this panel front.
        if currentFrame == nil { reposition() }
        let summary = previewPresentation?.visible ?? app.briefPresentation.visible
        if isPreviewingBrief, previewPresentation?.visible == nil, summary != nil { finishPreview() }
        if summary?.id != displayedSummary?.id || (summary != nil && !expanded) {
            if let summary {
                if followState.frozenDisplayID == nil, let screen = window?.screen ?? cheapActiveScreen {
                    followState.freeze(displayID: OverlayScreenTarget.displayID(screen))
                }
                displayedSummary = summary
                briefHost.rootView = AnyView(BriefView(summary: summary, isPreview: previewPresentation?.visible?.id == summary.id,
                    onDismiss: { [weak self] in self?.dismissDisplayedBrief(id: summary.id) })
                    .preferredColorScheme(.dark))
                expanded = true
                beginTransition()
                hoverDisplayedBrief(currentFrame?.body.contains(mouseLocation()) ?? false)
            } else if expanded {
                expanded = false
                beginTransition()
            }
        }
        syncHoverTimer()
        applyVisibility()
    }
    private func applyVisibility() {
        guard let window else { return }
        guard presentationVisibility?.permitsHUD == true else { window.orderOut(nil); return }
        let showingBrief = displayedSummary != nil
        if showingBrief || (appState?.hudVisible == true && wantsShown && !mouseInside) { window.orderFrontRegardless() }
        else { window.orderOut(nil) }
    }
    private func stopHoverTimer() { hoverTimer?.invalidate(); hoverTimer = nil; mouseInside = false }
    func syncHoverTimer() {
        if presentationVisibility?.permitsHUD == true,
           displayedSummary != nil || (wantsShown && appState?.hudDodgeCursor == true) {
            if hoverTimer == nil {
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tickHover() } }
                hoverTimer = timer; RunLoop.main.add(timer, forMode: .common)
            }
            tickHover()
        } else { stopHoverTimer(); applyVisibility() }
    }
    private func tickHover() {
        let inside = currentFrame?.body.contains(mouseLocation()) ?? false
        if displayedSummary != nil {
            guard inside != mouseInside else { return }
            // Hover can expire a Brief and synchronously refresh this controller. Commit
            // the pointer state first so a nested sample cannot report the same change.
            mouseInside = inside
            hoverDisplayedBrief(inside)
            return
        }
        guard appState?.hudDodgeCursor == true else { return }
        guard inside != mouseInside else { return }
        mouseInside = inside
        applyVisibility()
        if inside, (appState?.hudAutoHideSeconds ?? 0) > 0 { appState?.hudActive = false }
    }
    private var cheapActiveScreen: NSScreen? { OverlayScreenTarget.cursorScreen() }
    private var frozenScreen: NSScreen? {
        guard let id = followState.frozenDisplayID else { return nil }
        return NSScreen.screens.first { OverlayScreenTarget.displayID($0) == id }
    }
    func followActiveScreenIfNeeded() {
        guard wantsShown, NSScreen.screens.count > 1, let token = followState.beginRequest() else { return }
        OverlayScreenTarget.shared.resolve { [weak self] target in
            guard let self, self.followState.finishRequest(token), self.wantsShown, let window = self.window else { return }
            if let screen = target.screen, window.screen?.frame != screen.frame { self.reposition(on: screen) }
        }
    }

    private func endpoints(on screen: NSScreen) {
        guard let app = appState else { return }
        // Endpoint measurement only. Animation ticks below never lay out either hosting view.
        host.layoutSubtreeIfNeeded()
        let fit = host.fittingSize
        let compactSize = CGSize(width: max(24, fit.width - 2 * HUDView.glowMargin),
                                 height: max(24, fit.height - 2 * HUDView.glowMargin))
        let bounds = screen.visibleFrame.insetBy(dx: 24 + HUDView.glowMargin, dy: 24 + HUDView.glowMargin)
        let anchor: CGPoint
        let align: CGFloat
        if app.hudLayout == .column {
            edge = app.hudColumnSide == .left ? .left : .right
            anchor = CGPoint(x: edge == .left ? bounds.minX : bounds.maxX, y: bounds.midY)
            align = 0.5
        } else {
            switch app.hudPosition {
            case .topLeft, .topCenter, .topRight: edge = .top
            default: edge = .bottom
            }
            switch app.hudPosition {
            case .topLeft, .bottomLeft: align = 0
            case .topRight, .bottomRight: align = 1
            default: align = 0.5
            }
            anchor = CGPoint(x: bounds.minX + bounds.width * align, y: edge == .top ? bounds.maxY : bounds.minY)
        }
        compactRect = HUDGeometry.frame(size: compactSize, anchor: anchor, edge: edge, alignment: align, visibleFrame: bounds)
        if displayedSummary != nil {
            briefHost.layoutSubtreeIfNeeded()
            briefRect = HUDGeometry.frame(size: briefHost.fittingSize, anchor: anchor, edge: edge, alignment: align, visibleFrame: bounds)
        }
    }
    func reposition(on knownTarget: NSScreen? = nil) {
        guard let screen = frozenScreen ?? knownTarget ?? cheapActiveScreen else { return }
        if displayedSummary != nil { beginTransition(on: screen); return }
        endpoints(on: screen)
        let frame = HUDMorphFrame(body: compactRect, cornerRadius: HUDView.cornerRadius, contentOpacity: 0, contentOffset: .zero)
        window?.setFrame(compactRect.insetBy(dx: -HUDView.glowMargin, dy: -HUDView.glowMargin), display: false)
        applyMorph(frame)
    }
    private func beginTransition(on targetScreen: NSScreen? = nil) {
        guard let screen = frozenScreen ?? targetScreen ?? window?.screen ?? cheapActiveScreen else { return }
        endpoints(on: screen)
        let from = currentFrame ?? HUDMorphFrame(body: compactRect, cornerRadius: HUDView.cornerRadius, contentOpacity: 0, contentOffset: .zero)
        let to = HUDMorphFrame(body: expanded ? briefRect : compactRect, cornerRadius: HUDView.cornerRadius,
                              contentOpacity: expanded ? 1 : 0, contentOffset: .zero)
        // One envelope resize, including overshoot and existing key glow. Tighten after settling.
        let envelope = from.body.union(to.body).insetBy(dx: -32, dy: -32)
        window?.setFrame(envelope, display: false)
        transitioning = true
        animator.retarget(from: from, to: to, expanding: expanded,
                          reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    private func applyMorph(_ frame: HUDMorphFrame) {
        guard let window else { return }
        currentFrame = frame
        let origin = window.frame.origin
        let body = frame.body.offsetBy(dx: -origin.x, dy: -origin.y)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        blur.frame = body
        let path = CGPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5), cornerWidth: frame.cornerRadius,
                          cornerHeight: frame.cornerRadius, transform: nil)
        chrome.path = path
        highlight.frame = container.bounds
        highlightMask.path = path
        let clip = displayedSummary == nil ? body.insetBy(dx: -HUDView.glowMargin, dy: -HUDView.glowMargin) : body
        clipMask.path = CGPath(roundedRect: clip, cornerWidth: frame.cornerRadius, cornerHeight: frame.cornerRadius, transform: nil)
        host.frame = compactRect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -HUDView.glowMargin, dy: -HUDView.glowMargin)
        var offset = frame.contentOffset
        switch edge {
        case .top: offset.height = -offset.height
        case .bottom: break
        case .left: offset = CGSize(width: offset.height, height: 0)
        case .right: offset = CGSize(width: -offset.height, height: 0)
        }
        briefHost.frame = briefRect.offsetBy(dx: -origin.x + offset.width, dy: -origin.y + offset.height)
        briefHost.alphaValue = frame.contentOpacity
        host.alphaValue = max(0, 1 - frame.contentOpacity * 3)
        CATransaction.commit()
    }
    private func completeTransition() {
        transitioning = false
        guard let frame = currentFrame else { return }
        if !expanded {
            displayedSummary = nil; briefHost.rootView = AnyView(EmptyView())
            followState.unfreeze()
        }
        window?.setFrame(frame.body.insetBy(dx: -HUDView.glowMargin, dy: -HUDView.glowMargin), display: false)
        applyMorph(frame)
        syncHoverTimer(); applyVisibility()
        if !expanded {
            finishPreview()
            releaseTemporaryHUDIfNeeded()
            followActiveScreenIfNeeded()
        }
    }
}
