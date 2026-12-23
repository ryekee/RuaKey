import XCTest
@testable import RuaKey

/// 冒烟:test target 接线正确(TEST_HOST + @testable)、宿主进程处于测试模式。
final class SmokeTests: XCTestCase {
    func testHostIsInTestMode() {
        XCTAssertTrue(AppState.isRunningTests)
        #if DEBUG
        XCTAssertNotEqual(Bundle.main.bundleIdentifier, "com.ryekee.RuaKey",
                          "An ad-hoc test host must not launch with RuaKey’s input monitoring identity.")
        #endif
    }

    func testBucketStartFloorsTo5s() {
        let d = Date(timeIntervalSinceReferenceDate: 1_234_567.89)
        let b = EventAggregator.bucketStart(for: d)
        XCTAssertEqual(b.timeIntervalSinceReferenceDate, 1_234_565)
    }

    func testStoppingInactiveKeyboardMonitorStillCompletes() {
        let completed = expectation(description: "stop completion")

        KeyboardMonitor.shared.stop {
            completed.fulfill()
        }

        wait(for: [completed], timeout: 1)
    }

    func testKeyboardMonitorLifecycleDoesNotLetOldTeardownClearNewGeneration() {
        var lifecycle = KeyboardMonitorLifecycle()

        XCTAssertEqual(lifecycle.requestStart(), .launch(generation: 1))
        XCTAssertEqual(lifecycle.managerOpened(generation: 1), .running)
        XCTAssertEqual(lifecycle.requestStop(), .beginTeardown(generation: 1))

        // Resume requested while the old manager is still closing must wait for
        // teardown, then start a fresh generation.
        XCTAssertEqual(lifecycle.requestStart(), .waitForTeardown)
        XCTAssertEqual(lifecycle.teardownFinished(generation: 1), .launch(generation: 2))

        // A late callback from generation 1 must not change generation 2.
        XCTAssertEqual(lifecycle.managerOpened(generation: 1), .ignored)
        XCTAssertEqual(lifecycle.managerOpened(generation: 2), .running)
    }

    func testKeyboardMonitorLifecycleClosesManagerWhenStoppedDuringOpening() {
        var lifecycle = KeyboardMonitorLifecycle()

        XCTAssertEqual(lifecycle.requestStart(), .launch(generation: 1))
        XCTAssertEqual(lifecycle.requestStop(), .waitForManagerOpen(generation: 1))
        XCTAssertEqual(lifecycle.managerOpened(generation: 1), .teardown)
        XCTAssertEqual(lifecycle.teardownFinished(generation: 1), .stopped)
    }

    func testKeyboardMonitorStatusOnlyCallsHealthyStateListening() {
        XCTAssertTrue(KeyboardMonitorStatus.listening.isHealthy)
        XCTAssertFalse(KeyboardMonitorStatus.starting.isHealthy)
        XCTAssertFalse(KeyboardMonitorStatus.recovering.isHealthy)
        XCTAssertFalse(KeyboardMonitorStatus.noDevice.isHealthy)
        XCTAssertFalse(KeyboardMonitorStatus.failed(code: -1).isHealthy)
        XCTAssertFalse(KeyboardMonitorStatus.stopped.isHealthy)
    }

    func testKarabinerUnknownTransportIsPresentedAsVirtual() {
        XCTAssertEqual(
            TransportIcon.label(
                "unknown",
                deviceName: "Karabiner DriverKit VirtualHIDKeyboard 1.8.0"
            ),
            "Virtual"
        )
    }

    func testUnknownTransportWithoutKarabinerIdentityRemainsUnknown() {
        XCTAssertEqual(TransportIcon.label("unknown", deviceName: "Generic Keyboard"), "unknown")
    }

    func testHIDRecoveryRetryPolicyStartsFastAndBacksOff() {
        var policy = HIDRecoveryRetryPolicy()

        XCTAssertEqual(policy.nextDelay()!, 0.25, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelay()!, 0.5, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelay()!, 1.0, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelay()!, 2.0, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelay()!, 5.0, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelay()!, 10.0, accuracy: 0.001)
        XCTAssertNil(policy.nextDelay())
    }

    func testHIDRecoveryRetryPolicyResetStartsFastAgain() {
        var policy = HIDRecoveryRetryPolicy()

        _ = policy.nextDelay()
        _ = policy.nextDelay()
        policy.reset()

        XCTAssertEqual(policy.nextDelay()!, 0.25, accuracy: 0.001)
    }
}
