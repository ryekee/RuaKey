import XCTest
@testable import RuaKey

final class BriefAggregatorTests: XCTestCase {
    private final class Sink {
        var signals: [BriefSignal] = []
        var total = 0
        var summaries: [BriefSummary] { signals.flatMap(\.effects).compactMap { if case let .ended(summary, _) = $0 { return summary }; return nil } }
    }
    private func make(_ sink: Sink) -> EventAggregator {
        let agg = EventAggregator(now: { Date(timeIntervalSince1970: 1_790_000_000) }, monotonicNow: { 100 })
        agg.onBriefSignal = { sink.signals.append($0) }
        agg.onFlush = { sink.total += $0.buckets.reduce(0) { $0 + $1.total } }
        agg.configureBrief(BriefConfiguration(enabled: true, idleThreshold: 300, epoch: 1, identities: .empty))
        return agg
    }
    private func drain(_ agg: EventAggregator) {
        let exp = expectation(description: "queue barrier"); agg.drainNow { exp.fulfill() }; wait(for: [exp], timeout: 5)
    }
    private func press(_ agg: EventAggregator, count: Int = 100, device: String = "A") {
        for _ in 0..<count {
            agg.ingest(deviceKey: device, usagePage: 7, usage: 4, isKeyDown: true)
            agg.ingest(deviceKey: device, usagePage: 7, usage: 4, isKeyDown: false)
        }
    }
    private func t(_ s: Double) -> BriefInstant { BriefInstant(wall: Date(timeIntervalSince1970: 1_790_000_000 + s - 100), monotonic: s) }
    func testSwitchKeepsOrdinaryTotalsAndExcludesKeyUpAndConsumerNoise() {
        let sink = Sink(); let agg = make(sink)
        agg.ingest(deviceKey: "noise", usagePage: 12, usage: 0x41, isKeyDown: true)
        press(agg); press(agg, count: 1, device: "B"); drain(agg)
        XCTAssertEqual(sink.total, 101); XCTAssertEqual(sink.summaries.count, 1)
        XCTAssertEqual(sink.summaries.first?.keystrokes, 100)
        XCTAssertEqual(sink.signals.flatMap(\.effects).filter { $0 == .began }.count, 2)
    }
    func testDisabledBriefLeavesOrdinaryStatsUnchanged() {
        let sink = Sink(); let agg = make(sink)
        agg.configureBrief(BriefConfiguration(enabled: false, idleThreshold: 300, epoch: 2, identities: .empty))
        press(agg); press(agg, count: 1, device: "B"); drain(agg)
        XCTAssertEqual(sink.total, 101); XCTAssertTrue(sink.signals.isEmpty)
    }
    func testIdentityMappingRefreshDoesNotSplitCurrentKeyboard() {
        let sink = Sink(); let agg = make(sink); press(agg)
        var identity = KeyboardIdentitySnapshot.empty
        identity.identitiesByID["shared"] = KeyboardIdentityValue(id: "shared", displayName: "Shared", createdAt: Date(), updatedAt: Date())
        identity.identityIDByDeviceKey = ["A": "shared", "A-interface2": "shared"]
        agg.configureBrief(BriefConfiguration(enabled: true, idleThreshold: 300, epoch: 1, identities: identity))
        press(agg, count: 1, device: "A-interface2")
        agg.endBrief(.locked, at: t(101)); drain(agg)
        XCTAssertEqual(sink.summaries.count, 1)
        XCTAssertEqual(sink.summaries.first?.keystrokes, 101)
        XCTAssertEqual(sink.summaries.first?.keyboard.displayName, "Shared")
    }
    func testAppAttributionUsesLatestObservationWithoutRetroactiveReassignment() {
        let sink = Sink(); let agg = make(sink)
        agg.updateAppContext(AppContext(bundleID: "a", displayName: "A"), observedAt: t(90))
        press(agg, count: 60)
        agg.updateAppContext(AppContext(bundleID: "b", displayName: "B"), observedAt: t(99))
        agg.updateAppContext(AppContext(bundleID: "a", displayName: "A"), observedAt: t(98))
        press(agg, count: 40)
        agg.endBrief(.locked, at: t(101)); drain(agg)
        XCTAssertEqual(sink.summaries.first?.mostKeys?.bundleID, "a")
        XCTAssertEqual(sink.summaries.first?.mostKeys?.keystrokes, 60)
        agg.configureBrief(BriefConfiguration(enabled: true, idleThreshold: 300, epoch: 2, identities: .empty))
        press(agg); agg.endBrief(.locked, at: t(102)); drain(agg)
        XCTAssertEqual(sink.summaries.last?.mostKeys?.bundleID, "b")
        XCTAssertEqual(sink.signals.last?.epoch, 2)
    }
    func testDesktopGateExcludesUnlockInputAndDuplicateBoundaries() {
        let sink = Sink(); let agg = make(sink); press(agg)
        agg.endBrief(.locked, at: t(101)); agg.setBriefDesktopReady(false)
        press(agg); agg.ingestMouseButton(.left)
        agg.endBrief(.sleep, at: t(102)); drain(agg)
        XCTAssertEqual(sink.summaries.count, 1)
        XCTAssertEqual(sink.signals.flatMap(\.effects).count, 2)
        agg.setBriefDesktopReady(true); press(agg)
        agg.endBrief(.sleep, at: t(103)); drain(agg)
        XCTAssertEqual(sink.summaries.count, 2)
    }
    func testUnlockSeedsLatestForegroundContextObservedWhileLocked() {
        let sink = Sink(); let agg = make(sink)
        agg.updateAppContext(AppContext(bundleID: "a", displayName: "A"), observedAt: t(90))
        press(agg); agg.endBrief(.locked, at: t(101)); agg.setBriefDesktopReady(false)
        agg.updateAppContext(AppContext(bundleID: "b", displayName: "B"), observedAt: t(102))
        agg.setBriefDesktopReady(true)
        press(agg); agg.endBrief(.sleep, at: t(103)); drain(agg)
        XCTAssertEqual(sink.summaries.last?.mostKeys?.bundleID, "b")
    }
    func testMouseCountsOnceAndIdleThresholdChangeEndsAtLastInput() {
        let sink = Sink(); let agg = make(sink); press(agg)
        for button in [MouseEventMonitor.ButtonKind.left, .middle, .right] { agg.ingestMouseButton(button) }
        agg.ingestMouseClickCell(displayKey: "test", gridX: 1, gridY: 1, button: 0)
        agg.ingestMouseScroll(lines: 6)
        agg.configureBrief(BriefConfiguration(enabled: true, idleThreshold: 60, epoch: 1, identities: .empty))
        agg.receiveBriefActivity(lastInputAt: t(100), sampledAt: t(160)); drain(agg)
        XCTAssertEqual(sink.summaries.first?.clicks, 3)
        XCTAssertEqual(sink.summaries.first?.scrollLines, 6)
        XCTAssertEqual(sink.summaries.first?.duration, 0)
    }
}
