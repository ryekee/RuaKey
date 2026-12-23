import XCTest
@testable import RuaKey

func briefFixture(keys: Int = 100) -> BriefSummary {
    BriefSummary(id: UUID(), keyboard: BriefKeyboard(id: "A", displayName: "Keyboard A"),
                 startedAt: Date(timeIntervalSince1970: 1_790_000_000), endedAt: Date(timeIntervalSince1970: 1_790_000_100),
                 duration: 100, keystrokes: keys, peakKPM: 120, clicks: 20, scrollLines: 80, mostActive: nil, mostKeys: nil)
}
final class BriefPresentationTests: XCTestCase {
    private var ready: BriefVisibility { BriefVisibility(hudEnabled: true, briefEnabled: true, desktopReady: true, fullScreen: false, hideInFullScreen: true) }
    func testIdleWaitsForBeganAndFullScreenConsumesWithoutReplay() {
        var state = BriefPresentationState(); var visibility = ready; let summary = briefFixture()
        state.receive(.ended(summary, reason: .idle), visibility: visibility, now: 0)
        XCTAssertNil(state.visible); XCTAssertEqual(state.pending?.id, summary.id)
        visibility.fullScreen = true
        state.receive(.began, visibility: visibility, now: 1)
        XCTAssertNil(state.visible); XCTAssertNil(state.pending)
        visibility.fullScreen = false
        state.updateVisibility(visibility, now: 2)
        XCTAssertNil(state.visible)
    }
    func testLockUnlockDoesNotConsumeIdleWithoutNewSession() {
        var state = BriefPresentationState(); var visibility = ready; let summary = briefFixture()
        state.receive(.ended(summary, reason: .idle), visibility: visibility, now: 0)
        visibility.desktopReady = false; state.updateVisibility(visibility, now: 1)
        visibility.desktopReady = true; state.updateVisibility(visibility, now: 2)
        XCTAssertNil(state.visible); XCTAssertEqual(state.pending, summary)
        state.receive(.began, visibility: visibility, now: 3)
        XCTAssertEqual(state.visible, summary)
    }
    func testBeganWhileLockedIsRememberedUntilDesktopReady() {
        for fullscreen in [true, false] {
            var state = BriefPresentationState(); var visibility = ready; let summary = briefFixture()
            state.receive(.ended(summary, reason: .idle), visibility: visibility, now: 0)
            visibility.desktopReady = false
            state.receive(.began, visibility: visibility, now: 1)
            XCTAssertNil(state.visible); XCTAssertNotNil(state.pending)
            visibility.desktopReady = true; visibility.fullScreen = fullscreen
            state.updateVisibility(visibility, now: 2)
            XCTAssertEqual(state.visible?.id, fullscreen ? nil : summary.id)
            XCTAssertNil(state.pending)
        }
    }
    func testExplicitBoundaryWaitsForUnlockAndLowSessionClearsPending() {
        var state = BriefPresentationState(); var visibility = ready; visibility.desktopReady = false
        state.receive(.ended(briefFixture(), reason: .sleep), visibility: visibility, now: 0)
        XCTAssertNotNil(state.pending); XCTAssertNil(state.visible)
        visibility.desktopReady = true; state.updateVisibility(visibility, now: 1)
        XCTAssertNotNil(state.visible)
        state.receive(.ended(briefFixture(), reason: .idle), visibility: visibility, now: 2)
        state.receive(.ended(nil, reason: .locked), visibility: visibility, now: 3)
        XCTAssertNil(state.pending)
    }
    func testTwelveSecondsActualElapsedAndHoverPause() {
        var state = BriefPresentationState()
        state.receive(.ended(briefFixture(), reason: .keyboardSwitch), visibility: ready, now: 10)
        state.advance(now: 21.9); XCTAssertNotNil(state.visible)
        state.advance(now: 22); XCTAssertNil(state.visible)
        state.receive(.ended(briefFixture(), reason: .keyboardSwitch), visibility: ready, now: 30)
        state.hover(true, now: 34)
        state.advance(now: 134); XCTAssertNotNil(state.visible)
        state.hover(false, now: 134)
        state.advance(now: 141.9); XCTAssertNotNil(state.visible)
        state.advance(now: 142); XCTAssertNil(state.visible)
    }
    func testDisableOrFullscreenDiscardsVisibleAndDoesNotReplay() {
        for gate in 0..<3 {
            var state = BriefPresentationState(); var visibility = ready
            state.receive(.ended(briefFixture(), reason: .keyboardSwitch), visibility: visibility, now: 0)
            if gate == 0 { visibility.hudEnabled = false }
            if gate == 1 { visibility.briefEnabled = false }
            if gate == 2 { visibility.fullScreen = true }
            state.updateVisibility(visibility, now: 1)
            XCTAssertNil(state.visible)
            state.updateVisibility(ready, now: 2); XCTAssertNil(state.visible)
        }
    }
    func testReplacingBriefWhileHoveredKeepsCountdownPaused() {
        var state = BriefPresentationState()
        state.receive(.ended(briefFixture(), reason: .keyboardSwitch), visibility: ready, now: 0)
        state.hover(true, now: 1)
        let second = briefFixture(keys: 200)
        state.receive(.ended(second, reason: .keyboardSwitch), visibility: ready, now: 2)
        state.advance(now: 102)
        XCTAssertEqual(state.visible?.id, second.id)
    }
    func testNewSummaryReplacesOldAndStaleDismissCannotCloseIt() {
        var state = BriefPresentationState(); var visibility = ready
        visibility.fullScreen = true; visibility.hideInFullScreen = false
        let first = briefFixture(); let second = briefFixture(keys: 200)
        state.receive(.ended(first, reason: .keyboardSwitch), visibility: visibility, now: 0)
        state.receive(.ended(second, reason: .keyboardSwitch), visibility: visibility, now: 1)
        state.dismiss(id: first.id)
        XCTAssertEqual(state.visible, second)
        state.dismiss(id: second.id); XCTAssertNil(state.visible)
    }
}
