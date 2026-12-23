import AppKit
import SwiftUI

/// Samples the public SwiftUI spring. Independent of window layout and injectable for replay tests.
@MainActor
final class HUDTransitionAnimator {
    var onFrame: ((HUDMorphFrame) -> Void)?
    var onComplete: (() -> Void)?
    private let now: () -> TimeInterval
    private let automatic: Bool
    private var timer: Timer?
    private var source: HUDMorphFrame?
    private var target: HUDMorphFrame?
    private var velocity = [Double](repeating: 0, count: 5)
    private var initialVelocity = [Double](repeating: 0, count: 5)
    private var start: TimeInterval = 0
    private var expanding = true
    private var reduced = false
    private var spring = Spring(duration: RKMotion.briefExpandDuration, bounce: RKMotion.briefExpandBounce)
    private var duration: TimeInterval = 0
    private var geometryDelay: TimeInterval = 0
    private(set) var generation: UInt64 = 0

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, automatic: Bool = true) {
        self.now = now; self.automatic = automatic
    }
    func retarget(from: HUDMorphFrame, to: HUDMorphFrame, expanding: Bool, reduceMotion: Bool) {
        let wasRunning = target != nil
        timer?.invalidate(); timer = nil; generation &+= 1
        source = from; target = to; start = now(); self.expanding = expanding; reduced = reduceMotion
        initialVelocity = wasRunning && !reduceMotion ? velocity : [Double](repeating: 0, count: 5)
        spring = Spring(duration: expanding ? RKMotion.briefExpandDuration : RKMotion.briefCollapseDuration,
                        bounce: expanding ? RKMotion.briefExpandBounce : RKMotion.briefCollapseBounce)
        geometryDelay = !expanding && !wasRunning ? RKMotion.briefContentFadeOut : 0
        duration = reduceMotion ? RKMotion.briefReducedMotionFade
            : (expanding ? RKMotion.briefExpandDuration : RKMotion.briefCollapseDuration + geometryDelay)
        // No discontinuity when interrupted. Geometry advances on the next display tick.
        onFrame?(from)
        guard automatic else { return }
        let token = generation
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.advance()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func advance() {
        guard let source, let target else { return }
        let elapsed = max(0, now() - start)
        if elapsed >= duration {
            timer?.invalidate(); timer = nil; self.target = nil
            velocity = [Double](repeating: 0, count: 5)
            onFrame?(target); onComplete?(); return
        }
        if reduced {
            let progress = elapsed / duration
            onFrame?(HUDMorphFrame(body: target.body, cornerRadius: target.cornerRadius,
                contentOpacity: source.contentOpacity + (target.contentOpacity - source.contentOpacity) * progress,
                contentOffset: .zero))
            return
        }
        let time = max(0, elapsed - geometryDelay)
        let a = values(source), b = values(target)
        var output = a
        for i in a.indices {
            let distance = b[i] - a[i]
            output[i] = a[i] + spring.value(target: distance, initialVelocity: initialVelocity[i], time: time)
            velocity[i] = spring.velocity(target: distance, initialVelocity: initialVelocity[i], time: time)
        }
        let fade = expanding ? min(1, max(0, elapsed - RKMotion.briefContentDelay) / RKMotion.briefContentFadeIn)
                             : min(1, elapsed / RKMotion.briefContentFadeOut)
        let opacity = source.contentOpacity + (target.contentOpacity - source.contentOpacity) * fade
        onFrame?(HUDMorphFrame(body: CGRect(x: output[0], y: output[1], width: max(1, output[2]), height: max(1, output[3])),
                               cornerRadius: max(0, output[4]), contentOpacity: opacity,
                               contentOffset: CGSize(width: 0, height: expanding ? (1 - fade) * 6 : 0)))
    }
    func cancel() {
        generation &+= 1; timer?.invalidate(); timer = nil; target = nil; source = nil
        velocity = [Double](repeating: 0, count: 5)
    }
    private func values(_ frame: HUDMorphFrame) -> [Double] {
        [frame.body.minX, frame.body.minY, frame.body.width, frame.body.height, frame.cornerRadius].map(Double.init)
    }
    deinit { timer?.invalidate() }
}
