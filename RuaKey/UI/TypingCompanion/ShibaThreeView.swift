import AppKit
import OSLog
import QuartzCore
import SwiftUI

/// Hosts the native Metal Shiba companion (`shiba.glb` + 3D instanced keyboard + Magic Trackpad +
/// SIMD spring/IK engine + demand-driven CADisplayLink). Zero WebKit/WebContent processes.
struct ShibaThreeView: View {
    let animator: TypingCompanionAnimator
    var showsStaticFallback = true
    @State private var hasMetalFrame = false

    var body: some View {
        ZStack {
            if showsStaticFallback && !hasMetalFrame {
                ShibaStaticFallbackView()
            }
            ShibaMetalSurface(
                animator: animator,
                state: .init(
                    layoutID: animator.keyboard.layoutID,
                    layoutSpec: animator.keyboard.layoutSpec,
                    visible: animator.isVisible,
                    reduceMotion: animator.reduceMotion
                ),
                hasMetalFrame: $hasMetalFrame
            )
        }
    }
}

private struct ShibaMetalSurface: NSViewRepresentable {
    struct SceneState: Equatable {
        let layoutID: String
        let layoutSpec: CompanionKeyboard.LayoutSpec
        let visible: Bool
        let reduceMotion: Bool
    }

    let animator: TypingCompanionAnimator
    let state: SceneState
    @Binding var hasMetalFrame: Bool

    func makeNSView(context: Context) -> ShibaMetalHostingView {
        let view = ShibaMetalHostingView(frame: .zero)
        view.onRenderedChange = { [hasMetalFrame = _hasMetalFrame] ready in
            DispatchQueue.main.async {
                if hasMetalFrame.wrappedValue != ready {
                    hasMetalFrame.wrappedValue = ready
                }
            }
        }
        view.attach(animator: animator, state: state)
        return view
    }

    func updateNSView(_ view: ShibaMetalHostingView, context: Context) {
        view.attach(animator: animator, state: state)
    }

    static func dismantleNSView(_ view: ShibaMetalHostingView, coordinator: ()) {
        view.detach()
    }
}

/// Transparent CAMetalLayer-backed NSView driven by an on-demand CADisplayLink.
/// Automatically pauses when hidden or idle (0% CPU) and wakes for blinks/idle gestures or input.
@MainActor
final class ShibaMetalHostingView: NSView {
    private static let log = Logger(subsystem: "com.ryekee.RuaKey", category: "BuddyMetal")

    private(set) var renderer: ShibaMetalRenderer?
    var onRenderedChange: ((Bool) -> Void)?

    private weak var animator: TypingCompanionAnimator?
    private var appliedLayoutID: String?
    private var sceneVisible = false
    private var reduceMotion = false
    private(set) var hasRenderedFirstFrame = false

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var idleWakeTimer: Timer?
    private var quietCycles = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        let metalLayer = CAMetalLayer()
        metalLayer.pixelFormat = .bgra8Unorm_srgb
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 2
        metalLayer.presentsWithTransaction = false
        return metalLayer
    }

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopLoop(scheduleIdleWake: false)
            displayLink?.invalidate()
            displayLink = nil
            return
        }
        configureMetalLayerScaleAndSize()
        ensureDisplayLink()
        if sceneVisible {
            renderSingleFrame(dt: 0)
            startLoop()
        }
    }

    override func layout() {
        super.layout()
        configureMetalLayerScaleAndSize()
        if sceneVisible && (displayLink?.isPaused ?? true) {
            renderSingleFrame(dt: 0)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        configureMetalLayerScaleAndSize()
        if sceneVisible && (displayLink?.isPaused ?? true) {
            renderSingleFrame(dt: 0)
        }
    }

    fileprivate func attach(animator: TypingCompanionAnimator, state: ShibaMetalSurface.SceneState) {
        if self.animator !== animator {
            self.animator?.commandSink = nil
            self.animator = animator
            animator.commandSink = { [weak self] command in
                self?.handle(command)
            }
        }

        if renderer == nil {
            if let r = ShibaMetalRenderer(layout: state.layoutSpec) {
                renderer = r
                metalLayer?.device = r.shared.device
                appliedLayoutID = state.layoutID
            } else {
                Self.log.error("Failed to initialize ShibaMetalRenderer")
                onRenderedChange?(false)
                return
            }
        }

        if appliedLayoutID != state.layoutID {
            appliedLayoutID = state.layoutID
            renderer?.setLayout(state.layoutSpec)
        }

        if reduceMotion != state.reduceMotion {
            reduceMotion = state.reduceMotion
            renderer?.motion.setReduceMotion(state.reduceMotion)
        }

        let visibilityChanged = (sceneVisible != state.visible)
        sceneVisible = state.visible

        if !sceneVisible {
            stopLoop(scheduleIdleWake: false)
        } else {
            configureMetalLayerScaleAndSize()
            ensureDisplayLink()
            if visibilityChanged || !hasRenderedFirstFrame {
                renderer?.motion.wake(hold: 1.2)
                renderSingleFrame(dt: 0)
            }
            startLoop()
        }
    }

    func detach() {
        stopLoop(scheduleIdleWake: false)
        displayLink?.invalidate()
        displayLink = nil
        animator?.commandSink = nil
        animator = nil
    }

    private func handle(_ command: TypingCompanionCommand) {
        guard let renderer else { return }
        renderer.handle(command)
        if sceneVisible {
            startLoop()
        }
    }

    private func configureMetalLayerScaleAndSize() {
        guard let metalLayer else { return }
        let scale = min(2.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        if metalLayer.contentsScale != scale {
            metalLayer.contentsScale = scale
        }
        let targetW = max(1, (bounds.width * scale).rounded())
        let targetH = max(1, (bounds.height * scale).rounded())
        let nextSize = CGSize(width: targetW, height: targetH)
        if metalLayer.drawableSize != nextSize {
            metalLayer.drawableSize = nextSize
        }
    }

    private func ensureDisplayLink() {
        guard displayLink == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(displayLinkTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func startLoop() {
        guard sceneVisible, window != nil, renderer != nil else { return }
        clearIdleTimer()
        ensureDisplayLink()
        if displayLink?.isPaused == true {
            lastFrameTimestamp = 0
            displayLink?.isPaused = false
        }
    }

    private func stopLoop(scheduleIdleWake: Bool) {
        displayLink?.isPaused = true
        clearIdleTimer()

        guard scheduleIdleWake, sceneVisible, window != nil, let renderer else { return }
        let blinkDelay = renderer.motion.timeUntilNextBlinkSeconds()
        guard blinkDelay > 0 else { return }

        let doIdleAct = quietCycles >= 1 && (quietCycles >= 2 || Double.random(in: 0 ... 1) < 0.55)
        let delay = doIdleAct ? Double.random(in: 7.0 ... 12.5) : blinkDelay
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sceneVisible, let renderer = self.renderer else { return }
                self.idleWakeTimer = nil
                if doIdleAct {
                    self.quietCycles = 0
                    renderer.motion.triggerIdleAction()
                } else {
                    self.quietCycles += 1
                    renderer.motion.triggerBlink()
                }
                self.startLoop()
            }
        }
        timer.tolerance = min(0.5, delay * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        idleWakeTimer = timer
    }

    private func clearIdleTimer() {
        idleWakeTimer?.invalidate()
        idleWakeTimer = nil
    }

    private func renderSingleFrame(dt: Float) {
        guard let renderer, let metalLayer else { return }
        configureMetalLayerScaleAndSize()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if renderer.render(to: metalLayer, dt: dt), !hasRenderedFirstFrame {
            hasRenderedFirstFrame = true
            onRenderedChange?(true)
        }
    }

    @objc private func displayLinkTick(_ link: CADisplayLink) {
        guard sceneVisible, let renderer, let metalLayer else {
            stopLoop(scheduleIdleWake: false)
            return
        }

        let now = link.timestamp
        let dt: Float = lastFrameTimestamp > 0 ? Float(min(0.05, max(0, now - lastFrameTimestamp))) : (1.0 / 60.0)
        lastFrameTimestamp = now

        if renderer.render(to: metalLayer, dt: dt), !hasRenderedFirstFrame {
            hasRenderedFirstFrame = true
            onRenderedChange?(true)
        }

        if renderer.motion.isIdle() {
            stopLoop(scheduleIdleWake: true)
        }
    }
}
