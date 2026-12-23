import XCTest
@testable import RuaKey

@MainActor
final class PermissionFlowTests: XCTestCase {
    func testQuietLaunchRequiresAnExplicitSignal() {
        let now = Date()
        XCTAssertEqual(RuaKeyLaunch.reason(loginItem: true, update: nil, now: now), .login)
        XCTAssertEqual(RuaKeyLaunch.reason(loginItem: false, update: now.addingTimeInterval(-12), now: now), .updateRestart)
        XCTAssertEqual(RuaKeyLaunch.reason(loginItem: true, update: now, now: now), .updateRestart)
        XCTAssertEqual(RuaKeyLaunch.reason(loginItem: false, update: now.addingTimeInterval(-301), now: now), .foreground)
        XCTAssertEqual(RuaKeyLaunch.reason(loginItem: false, update: nil, now: now), .foreground)
    }

    func testGrantedWithAutomaticStartOffIsPausedNotDenied() {
        let previous = RuaKeyAppDelegate.sharedAppState
        let defaults = UserDefaults.standard
        let key = "startMonitoringOnLaunch"
        let original = defaults.object(forKey: key)
        defer {
            RuaKeyAppDelegate.sharedAppState = previous
            defaults.set(original, forKey: key)
        }
        let app = AppState()
        app.startMonitoringOnLaunch = false
        app.resolveInitialAccess(granted: true)
        XCTAssertEqual(app.permission, .granted)
        XCTAssertFalse(app.isMonitoring)
        XCTAssertNil(app.onboarding)
        app.resolveInitialAccess(granted: false)
        XCTAssertEqual(app.permission, .denied)
        XCTAssertFalse(app.isMonitoring)
        XCTAssertNil(app.onboarding)
    }

    func testDenialStopsIndependentProducersAndClearsReadouts() async {
        let previous = RuaKeyAppDelegate.sharedAppState
        defer { RuaKeyAppDelegate.sharedAppState = previous }
        let app = AppState()
        // Exercise only independent timers in the test host. Never request HID or TCC.
        app.permission = .granted
        app.isMonitoring = true
        app.keyboardMonitorStatus = .listening
        app.liveKeyLabel = "A"
        app.keyboardMonitorStatus = .recovering
        XCTAssertEqual(app.liveKeyLabel, "—")
        app.keyboardMonitorStatus = .listening
        app.liveKeyLabel = "B"
        app.liveKPM = 120
        app.idleWatcher.start()
        app.appContextWatcher.start()
        await app.idleWatcher.timeHooks.release()
        await app.appContextWatcher.timeHooks.release()
        XCTAssertTrue(app.idleWatcher.isRunning)
        XCTAssertTrue(app.appContextWatcher.isRunning)
        app.captureAccessDenied()
        // Both queues are serial. A second stop would mask a missing stop, so
        // use the existing producer barriers to wait for the original stop.
        await app.idleWatcher.timeHooks.release()
        await app.appContextWatcher.timeHooks.release()
        XCTAssertFalse(app.idleWatcher.isRunning)
        XCTAssertFalse(app.appContextWatcher.isRunning)
        XCTAssertEqual(app.permission, .denied)
        XCTAssertFalse(app.isMonitoring)
        XCTAssertFalse(app.isKeyboardListening)
        XCTAssertEqual(app.keyboardMonitorStatus, .stopped)
        XCTAssertEqual(app.liveKeyLabel, "—")
        XCTAssertEqual(app.liveKPM, 0)
        XCTAssertNil(app.onboarding)
    }
}
