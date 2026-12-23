import XCTest
@testable import RuaKey

final class MouseMonitorLifecycleTests: XCTestCase {
    func testStoppedLaunchCannotPublishAfterRestart() throws {
        var lifecycle = MouseMonitorLifecycle()
        let first = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.requestStop())
        let second = try XCTUnwrap(lifecycle.requestStart())

        // The old CGEvent.tapCreate finishes while the new launch is pending.
        XCTAssertFalse(lifecycle.tapCreated(generation: first))
        XCTAssertTrue(lifecycle.isRunning)
        XCTAssertTrue(lifecycle.tapCreated(generation: second))
        XCTAssertFalse(lifecycle.acceptsEvents(generation: first))
        XCTAssertTrue(lifecycle.acceptsEvents(generation: second))
    }

    func testStoppedLaunchFailureCannotStopNewLaunch() throws {
        var lifecycle = MouseMonitorLifecycle()
        let first = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.requestStop())
        let second = try XCTUnwrap(lifecycle.requestStart())

        XCTAssertFalse(lifecycle.finished(generation: first))
        XCTAssertFalse(lifecycle.shouldReportUnavailable(generation: first))
        XCTAssertTrue(lifecycle.tapCreated(generation: second))
        XCTAssertTrue(lifecycle.acceptsEvents(generation: second))
    }

    func testOldTeardownCannotStopRunningReplacement() throws {
        var lifecycle = MouseMonitorLifecycle()
        let first = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.tapCreated(generation: first))
        XCTAssertTrue(lifecycle.requestStop())
        let second = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.tapCreated(generation: second))

        XCTAssertFalse(lifecycle.finished(generation: first))
        XCTAssertFalse(lifecycle.tapCreated(generation: first))
        XCTAssertFalse(lifecycle.acceptsEvents(generation: first))
        XCTAssertTrue(lifecycle.acceptsEvents(generation: second))
    }

    func testStopRejectsPendingPublicationAndCallbacks() throws {
        var lifecycle = MouseMonitorLifecycle()
        let pending = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.requestStop())
        XCTAssertFalse(lifecycle.tapCreated(generation: pending))
        XCTAssertFalse(lifecycle.acceptsEvents(generation: pending))

        let running = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.tapCreated(generation: running))
        XCTAssertTrue(lifecycle.acceptsEvents(generation: running))
        XCTAssertTrue(lifecycle.requestStop())
        XCTAssertFalse(lifecycle.acceptsEvents(generation: running))
        XCTAssertFalse(lifecycle.isRunning)
    }

    func testRepeatedStartDoesNotLaunchSecondTap() throws {
        var lifecycle = MouseMonitorLifecycle()
        let generation = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertNil(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.tapCreated(generation: generation))
        XCTAssertNil(lifecycle.requestStart())
        XCTAssertFalse(lifecycle.tapCreated(generation: generation))
        XCTAssertTrue(lifecycle.acceptsEvents(generation: generation))
    }

    func testFailureNotificationBecomesStaleAfterRestart() throws {
        var lifecycle = MouseMonitorLifecycle()
        let first = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertTrue(lifecycle.finished(generation: first))
        XCTAssertFalse(lifecycle.isRunning)
        XCTAssertTrue(lifecycle.shouldReportUnavailable(generation: first))

        let second = try XCTUnwrap(lifecycle.requestStart())
        XCTAssertFalse(lifecycle.shouldReportUnavailable(generation: first))
        XCTAssertTrue(lifecycle.tapCreated(generation: second))
        XCTAssertTrue(lifecycle.finished(generation: second))
        XCTAssertFalse(lifecycle.isRunning)
    }
}
