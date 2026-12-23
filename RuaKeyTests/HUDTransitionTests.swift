import XCTest
@testable import RuaKey

final class HUDTransitionTests: XCTestCase {
    @MainActor func testReversalIsContinuousAndStaleCompletionCannotFinishNewTransition() {
        var time = 0.0; var frames: [HUDMorphFrame] = []; var completions = 0
        let animator = HUDTransitionAnimator(now: { time }, automatic: false)
        animator.onFrame = { frames.append($0) }; animator.onComplete = { completions += 1 }
        let small = HUDMorphFrame(body: CGRect(x: 500, y: 800, width: 200, height: 60), cornerRadius: 15, contentOpacity: 0, contentOffset: .zero)
        let big = HUDMorphFrame(body: CGRect(x: 390, y: 610, width: 420, height: 250), cornerRadius: 15, contentOpacity: 1, contentOffset: .zero)
        animator.retarget(from: small, to: big, expanding: true, reduceMotion: false)
        time = 0.20; animator.advance(); let interrupted = frames.last!
        animator.retarget(from: interrupted, to: small, expanding: false, reduceMotion: false)
        XCTAssertEqual(frames.last!, interrupted)
        time = 0.25; animator.advance()
        animator.retarget(from: frames.last!, to: big, expanding: true, reduceMotion: false)
        time = 2; animator.advance()
        XCTAssertEqual(frames.last!, big); XCTAssertEqual(completions, 1)
        animator.cancel(); let count = frames.count
        time = 3; animator.advance(); XCTAssertEqual(frames.count, count)
    }
    @MainActor func testInterruptedSpringKeepsMovingWithoutAContentDelayFreeze() {
        var time = 0.0; var frame: HUDMorphFrame?
        let animator = HUDTransitionAnimator(now: { time }, automatic: false)
        animator.onFrame = { frame = $0 }
        let small = HUDMorphFrame(body: CGRect(x: 0, y: 0, width: 200, height: 60), cornerRadius: 15, contentOpacity: 0, contentOffset: .zero)
        let big = HUDMorphFrame(body: CGRect(x: 0, y: 0, width: 420, height: 250), cornerRadius: 15, contentOpacity: 1, contentOffset: .zero)
        animator.retarget(from: small, to: big, expanding: true, reduceMotion: false)
        time = 0.08; animator.advance(); let before = frame!
        animator.retarget(from: before, to: small, expanding: false, reduceMotion: false)
        time = 0.081; animator.advance()
        XCTAssertGreaterThan(frame!.body.width, before.body.width)
    }
    @MainActor func testReduceMotionUsesNoSizeSpringOrOffset() {
        var time = 0.0; var frames: [HUDMorphFrame] = []
        let animator = HUDTransitionAnimator(now: { time }, automatic: false)
        animator.onFrame = { frames.append($0) }
        let small = HUDMorphFrame(body: CGRect(x: 0, y: 0, width: 200, height: 60), cornerRadius: 15, contentOpacity: 0, contentOffset: .zero)
        let big = HUDMorphFrame(body: CGRect(x: 0, y: 0, width: 420, height: 250), cornerRadius: 15, contentOpacity: 1, contentOffset: .zero)
        animator.retarget(from: small, to: big, expanding: true, reduceMotion: true)
        time = 0.075; animator.advance()
        XCTAssertEqual(frames.last?.body, big.body); XCTAssertEqual(frames.last?.contentOffset, .zero)
        XCTAssertEqual(frames.last!.contentOpacity, 0.5, accuracy: 0.01)
        time = 0.15; animator.advance(); XCTAssertEqual(frames.last!, big)
    }
}
