import XCTest
@testable import RuaKey

final class HUDVisibilityTests: XCTestCase {
    func testHardGatesApplyToBriefAndOrdinaryHUD() {
        for hud in [false, true] { for desktop in [false, true] { for full in [false, true] { for hide in [false, true] {
            let v = BriefVisibility(hudEnabled: hud, briefEnabled: true, desktopReady: desktop, fullScreen: full, hideInFullScreen: hide)
            XCTAssertEqual(v.permitsHUD, hud && desktop && !(full && hide))
            XCTAssertEqual(v.permitsBrief, v.permitsHUD)
        } } } }
        let v = BriefVisibility(hudEnabled: true, briefEnabled: false, desktopReady: true, fullScreen: false, hideInFullScreen: true)
        XCTAssertTrue(v.permitsHUD); XCTAssertFalse(v.permitsBrief)
    }
    @MainActor func testObserverConstructorIsInertAndStartIsIdempotent() {
        var reads = 0; var changes: [(Bool, Bool)] = []; var fullscreen = false
        let observer = HUDSystemStateObserver(readState: { reads += 1; return (fullscreen, true) }, observeSystem: false)
        observer.onChange = { changes.append(($0, $1)) }
        XCTAssertEqual(reads, 0)
        observer.start(); observer.start()
        XCTAssertEqual(reads, 1)
        fullscreen = true; observer.refresh()
        XCTAssertEqual(changes.last?.0, true)
        observer.stop(); observer.refresh()
        XCTAssertEqual(reads, 2)
        observer.start(); XCTAssertEqual(reads, 3)
        observer.stop()
    }
    @MainActor func testStartupDefersFactoriesAndRunsEachExactlyOnce() {
        let gate = HUDStartupGate(); var hud = 0; var observers = 0
        let startHUD = { hud += 1 }; let startObservers = { observers += 1 }
        XCTAssertFalse(gate.completed); XCTAssertEqual(hud, 0); XCTAssertEqual(observers, 0)
        gate.complete(startHUD: startHUD, startObservers: startObservers)
        gate.complete(startHUD: startHUD, startObservers: startObservers)
        XCTAssertTrue(gate.completed); XCTAssertEqual(hud, 1); XCTAssertEqual(observers, 1)
    }
    @MainActor func testSleepWakeRequiresDesktopReadyAndLockSleepDeduplicates() {
        var desktop = true; var boundaries: [BriefEndReason] = []; var ready: [Bool] = []
        let observer = HUDSystemStateObserver(readState: { (false, desktop) }, observeSystem: false)
        observer.onBoundary = { reason, _ in boundaries.append(reason) }
        observer.onChange = { _, value in ready.append(value) }
        observer.start()
        observer.lock(); observer.sleep(); desktop = false; observer.wake()
        XCTAssertEqual(ready.last, false)
        desktop = true; observer.unlock()
        XCTAssertEqual(ready.last, true)
        XCTAssertEqual(boundaries, [.locked, .sleep]) // Tracker deduplicates empty sessions.
        observer.stop()
    }
    func testOldEpochCannotChangePresentationAfterDisableReenable() {
        var state = BriefPresentationState()
        let visibility = BriefVisibility(hudEnabled: true, briefEnabled: true, desktopReady: true, fullScreen: false, hideInFullScreen: true)
        state.receive(BriefSignal(epoch: 1, effects: [.ended(briefFixture(), reason: .keyboardSwitch)]), epoch: 2, visibility: visibility, now: 0)
        XCTAssertNil(state.visible)
        state.receive(BriefSignal(epoch: 2, effects: [.ended(briefFixture(), reason: .keyboardSwitch)]), epoch: 2, visibility: visibility, now: 1)
        XCTAssertNotNil(state.visible)
    }
}
