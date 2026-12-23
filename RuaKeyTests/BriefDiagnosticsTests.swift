import XCTest
@testable import RuaKey

final class BriefDiagnosticsTests: XCTestCase {
    func testBufferBoundsRetentionAndExportsStructuredMetadata() throws {
        let log = BriefDiagnostics(capacity: 2, retention: 100)
        let date = Date(timeIntervalSince1970: 1000)
        for i in 0..<3 {
            log.record(.init(time: date.addingTimeInterval(Double(i)), event: .sample, source: .activity,
                             sampledIdleSeconds: Double(i)))
        }
        XCTAssertEqual(log.snapshot(now: date.addingTimeInterval(3)).map(\.sampledIdleSeconds), [1, 2])
        let data = try log.exportData(now: date.addingTimeInterval(3))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(root["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(Set(entries[0].keys), ["time", "event", "scope", "source", "sampledIdleSeconds"])
        XCTAssertEqual(entries[0]["event"] as? String, "sample")
        XCTAssertTrue(log.snapshot(now: date.addingTimeInterval(103)).isEmpty)
    }

    func testPresentationLogsWaitingShownAndFullScreenDiscard() {
        let log = BriefDiagnostics()
        var state = BriefPresentationState(diagnostics: log)
        let summary = briefFixture()
        var visibility = BriefVisibility(hudEnabled: true, briefEnabled: true, desktopReady: true,
                                         fullScreen: false, hideInFullScreen: true)
        state.receive(.ended(summary, reason: .idle), visibility: visibility, now: 0)
        XCTAssertEqual(log.snapshot().map(\.decision), [.waitingNextInput])
        state.receive(.began, visibility: visibility, now: 1)
        XCTAssertEqual(log.snapshot().last?.decision, .shown)
        XCTAssertEqual(log.snapshot().last?.summaryID, summary.id)
        state.dismiss()
        visibility.fullScreen = true
        state.receive(.ended(summary, reason: .idle), visibility: visibility, now: 2)
        state.receive(.began, visibility: visibility, now: 3)
        XCTAssertEqual(log.snapshot().last?.decision, .fullScreenSkip)
        XCTAssertNil(state.visible)
        let count = log.snapshot().count
        visibility.fullScreen = false
        state.updateVisibility(visibility, now: 4)
        XCTAssertEqual(log.snapshot().count, count, "Polling unchanged visibility must not spam logs")
    }

    func testPreviewDiagnosticsHaveSeparateScope() {
        let log = BriefDiagnostics()
        var state = BriefPresentationState(diagnosticScope: .preview, diagnostics: log)
        state.receive(.ended(briefFixture(), reason: .keyboardSwitch),
            visibility: .init(hudEnabled: true, briefEnabled: true, desktopReady: true,
                              fullScreen: false, hideInFullScreen: true), now: 0)
        state.dismiss()
        XCTAssertEqual(log.snapshot().map(\.decision), [.queued, .shown, .dismissed])
        XCTAssertTrue(log.snapshot().allSatisfy { $0.scope == .preview })
    }

    func testAggregatorLogsIdleBoundaryAndThrottlesSamplesWithoutKeyPayload() throws {
        let log = BriefDiagnostics()
        let agg = EventAggregator(briefDiagnostics: log)
        agg.configureBrief(.init(enabled: true, idleThreshold: 180, epoch: 1, identities: .empty))
        for _ in 0..<100 {
            agg.ingest(deviceKey: "SECRET_DEVICE_NAME", usagePage: 7, usage: 4, isKeyDown: true)
            agg.ingest(deviceKey: "SECRET_DEVICE_NAME", usagePage: 7, usage: 4, isKeyDown: false)
        }
        drain(agg)
        let now = BriefInstant.now
        for offset in [0.0, 5, 10] {
            agg.receiveBriefActivity(lastInputAt: now, sampledAt: .init(wall: now.wall.addingTimeInterval(offset), monotonic: now.monotonic + offset))
        }
        agg.receiveBriefActivity(lastInputAt: now, sampledAt: .init(wall: now.wall.addingTimeInterval(181), monotonic: now.monotonic + 181))
        drain(agg)
        let entries = log.snapshot()
        XCTAssertEqual(entries.filter { $0.event == .sample }.count, 2)
        XCTAssertEqual(entries.filter { $0.event == .began }.count, 1, "No per-key logging")
        let boundary = try XCTUnwrap(entries.last { $0.event == .boundary })
        XCTAssertEqual(boundary.reason, .idle)
        XCTAssertEqual(boundary.source, .activity)
        XCTAssertEqual(boundary.decision, .eligible)
        XCTAssertEqual(boundary.thresholdSeconds, 180)
        XCTAssertEqual(boundary.sampledIdleSeconds, 181)
        XCTAssertEqual(boundary.sampleGapSeconds, 171)
        XCTAssertNotNil(boundary.summaryID)
        XCTAssertNotNil(boundary.sessionEndedAt)
        let exported = String(decoding: try log.exportData(), as: UTF8.self)
        XCTAssertTrue(exported.contains("boundary"))
        XCTAssertFalse(exported.contains("SECRET_DEVICE_NAME"))
    }
    private func drain(_ agg: EventAggregator) {
        let done = expectation(description: "aggregation drained")
        agg.drainNow { done.fulfill() }
        wait(for: [done], timeout: 3)
    }
}
