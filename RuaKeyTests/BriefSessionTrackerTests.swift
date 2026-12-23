import XCTest
@testable import RuaKey

final class BriefSessionTrackerTests: XCTestCase {
    private let keyboard = BriefKeyboard(id: "A", displayName: "Keyboard A")
    private let appA = AppContext(bundleID: "a", displayName: "A")
    private let appB = AppContext(bundleID: "b", displayName: "B")
    private func t(_ s: Double) -> BriefInstant {
        BriefInstant(wall: Date(timeIntervalSince1970: 1_790_000_000 + s), monotonic: s)
    }
    private func type(_ tracker: inout BriefSessionTracker, count: Int = 100, end: Double = 80) {
        for i in 0..<count { _ = tracker.apply(.key(keyboard, isModifier: false, at: t(Double(i) * end / Double(max(1, count - 1))))) }
    }
    private func summary(_ effects: [BriefEffect], file: StaticString = #filePath, line: UInt = #line) -> BriefSummary? {
        guard case let .ended(value, _) = effects.first else { XCTFail("Missing boundary", file: file, line: line); return nil }
        return value
    }
    func testPeakIsHighestActualReadoutOfThePreviousSession() {
        var tracker = BriefSessionTracker()
        _ = tracker.apply(.kpm(value: 9999, at: t(-1))) // No session yet.
        type(&tracker)
        for (time, value) in [(81.0, 123), (82.0, 280), (83.0, 220)] {
            XCTAssertEqual(tracker.apply(.kpm(value: value, at: t(time))), [])
        }
        XCTAssertEqual(summary(tracker.apply(.end(.locked, at: t(84))))?.peakKPM, 280)
        for i in 0..<100 { _ = tracker.apply(.key(keyboard, isModifier: false, at: t(100 + Double(i)))) }
        _ = tracker.apply(.kpm(value: 140, at: t(200)))
        XCTAssertEqual(summary(tracker.apply(.end(.locked, at: t(201))))?.peakKPM, 140)
    }
    func testKeyboardSwitchResetsPeakAndReadoutsCannotExtendIdle() {
        var tracker = BriefSessionTracker()
        type(&tracker)
        _ = tracker.apply(.kpm(value: 410, at: t(81)))
        let other = BriefKeyboard(id: "B", displayName: "B")
        let effects = tracker.apply(.key(other, isModifier: false, at: t(82)))
        XCTAssertEqual(summary(effects)?.peakKPM, 410)
        for i in 1..<100 { _ = tracker.apply(.key(other, isModifier: false, at: t(82 + Double(i)))) }
        _ = tracker.apply(.kpm(value: 90, at: t(182)))
        _ = tracker.apply(.kpm(value: 9999, at: t(481))) // Already beyond the idle boundary.
        let second = summary(tracker.apply(.advance(at: t(481))))
        XCTAssertEqual(second?.peakKPM, 90)
        XCTAssertEqual(second?.duration, 99)
        XCTAssertEqual(tracker.apply(.kpm(value: 9999, at: t(500))), [])
        XCTAssertEqual(tracker.apply(.end(.locked, at: t(501))), [])
    }
    func testBriefReadoutsKeepSmallValuesAndCompactVeryLargeValues() {
        let small = BriefReadoutValue(count: 2368)
        XCTAssertEqual(small.display, small.full)
        for number in [100_000, 9_999_999, Int.max] {
            let value = BriefReadoutValue(count: number)
            XCTAssertEqual(value.full, number.formatted())
            XCTAssertLessThan(value.display.count, value.full.count)
        }
        let speed = BriefReadoutValue(kpm: Double(Int.max) * 60)
        XCTAssertLessThan(speed.display.count, speed.full.count)
        XCTAssertLessThanOrEqual(speed.display.count, 10, "Leave room for the KPM label even at extreme values")
        XCTAssertLessThanOrEqual(BriefReadoutValue(kpm: .greatestFiniteMagnitude).display.count, 10)
        XCTAssertEqual(BriefReadoutValue(kpm: nil).display, "—")
        XCTAssertEqual(BriefReadoutValue(kpm: .infinity).display, "—")
    }
    func test99KeysDoNotGenerateAnd100KeysDo() {
        for count in [99, 100, 101] {
            var tracker = BriefSessionTracker()
            type(&tracker, count: count)
            let value = summary(tracker.apply(.advance(at: t(380))))
            XCTAssertEqual(value?.keystrokes, count < 100 ? nil : count)
            XCTAssertEqual(value?.duration, count < 100 ? nil : 80)
            XCTAssertEqual(tracker.apply(.advance(at: t(999))), [])
            XCTAssertEqual(tracker.apply(.click(at: t(1000))), [.began])
        }
    }
    func testMouseOnlyAnd99KeysWithMouseNeverProduceBrief() {
        for keys in [0, 99] {
            var tracker = BriefSessionTracker()
            type(&tracker, count: keys)
            for i in 100..<300 {
                _ = tracker.apply(.click(at: t(Double(i))))
                _ = tracker.apply(.scroll(lines: 4, at: t(Double(i))))
            }
            XCTAssertEqual(tracker.apply(.end(.locked, at: t(300))), [.ended(nil, reason: .locked)])
            XCTAssertEqual(tracker.apply(.end(.sleep, at: t(301))), [])
        }
    }
    func testSwitchFirstKeyBelongsToNewKeyboardAndReidentityDoesNotSplit() {
        var tracker = BriefSessionTracker()
        type(&tracker)
        let renamed = BriefKeyboard(id: "canonical-A", displayName: "Renamed")
        tracker.reidentifyCurrentKeyboard(renamed)
        XCTAssertEqual(tracker.apply(.key(renamed, isModifier: false, at: t(81))), [])
        let other = BriefKeyboard(id: "B", displayName: "B")
        let effects = tracker.apply(.key(other, isModifier: false, at: t(90)))
        XCTAssertEqual(effects.count, 2)
        XCTAssertEqual(effects.last, .began)
        XCTAssertEqual(summary(effects)?.keystrokes, 101)
        XCTAssertEqual(summary(effects)?.keyboard, renamed)
        for i in 1..<100 { _ = tracker.apply(.key(other, isModifier: false, at: t(90 + Double(i)))) }
        XCTAssertEqual(summary(tracker.apply(.end(.sleep, at: t(200))))?.keystrokes, 100)
    }
    func testModifiersCountTowardGateButNotAppKeysAndKPMUsesMonotonicTime() {
        var tracker = BriefSessionTracker()
        _ = tracker.apply(.app(appA, at: t(0)))
        for i in 0..<100 { _ = tracker.apply(.key(keyboard, isModifier: true, at: t(Double(i)))) }
        let backwards = BriefInstant(wall: t(0).wall.addingTimeInterval(-1000), monotonic: 100)
        let value = summary(tracker.apply(.end(.locked, at: backwards)))
        XCTAssertEqual(value?.duration, 100)
        XCTAssertEqual(value?.averageKPM, 60)
        XCTAssertNil(value?.mostKeys)
        XCTAssertEqual(value?.mostActive?.bundleID, "a")
    }
    func testAppTailNeverAgesIntoConfirmedTimeDuringIdleWait() {
        for threshold in [300.0, 1800.0] {
            var tracker = populatedApps(threshold: threshold)
            var effects: [BriefEffect] = []
            for s in stride(from: 105.0, through: 80 + threshold, by: 5) { effects += tracker.apply(.advance(at: t(s))) }
            let value = summary(effects)
            XCTAssertEqual(value?.duration, 80)
            XCTAssertEqual(value?.mostActive?.activeSeconds, 40)
            XCTAssertEqual(value?.mostKeys?.activeSeconds, 40)
            XCTAssertEqual(value?.mostActive?.bundleID, "a")
        }
    }
    func testNewActivityCommitsOldTailButNotInactiveGap() {
        var tracker = populatedApps(threshold: 300)
        _ = tracker.apply(.advance(at: t(190)))
        _ = tracker.apply(.key(keyboard, isModifier: false, at: t(200)))
        let value = summary(tracker.apply(.advance(at: t(500))))
        XCTAssertEqual(value?.mostActive?.bundleID, "a")
        XCTAssertEqual(value?.mostActive?.activeSeconds, 80)
        XCTAssertEqual(value?.mostKeys?.activeSeconds, 80)
    }
    func testMouseMoveKeepsSessionAliveWithoutStartingOneAndStaleSamplesCannotRevive() {
        var tracker = BriefSessionTracker()
        XCTAssertEqual(tracker.apply(.activity(lastInputAt: t(5), sampledAt: t(5))), [])
        type(&tracker)
        _ = tracker.apply(.activity(lastInputAt: t(200), sampledAt: t(201)))
        XCTAssertEqual(tracker.apply(.advance(at: t(380))), [])
        XCTAssertEqual(summary(tracker.apply(.advance(at: t(500))))?.duration, 200)
        XCTAssertEqual(tracker.apply(.activity(lastInputAt: t(200), sampledAt: t(201))), [])
        XCTAssertEqual(tracker.apply(.end(.locked, at: t(501))), [])
    }
    func testClicksScrollAndShortDurationKPM() {
        var tracker = BriefSessionTracker()
        type(&tracker, end: 0)
        _ = tracker.apply(.click(at: t(0)))
        _ = tracker.apply(.scroll(lines: 8, at: t(0)))
        let value = summary(tracker.apply(.end(.locked, at: t(0.5))))
        XCTAssertEqual(value?.clicks, 1)
        XCTAssertEqual(value?.scrollLines, 8)
        XCTAssertNil(value?.averageKPM)
    }
    func testLateMouseSampleAfterAppPollKeepsSessionAliveAndSplitsForegroundTime() {
        var tracker = BriefSessionTracker()
        _ = tracker.apply(.app(appA, at: t(0)))
        type(&tracker)
        _ = tracker.apply(.app(appA, at: t(138)))
        _ = tracker.apply(.app(appB, at: t(145)))
        _ = tracker.apply(.app(appB, at: t(149)))
        _ = tracker.apply(.activity(lastInputAt: t(142), sampledAt: t(150)))
        XCTAssertEqual(tracker.apply(.advance(at: t(400))), [])
        let value = summary(tracker.apply(.advance(at: t(442))))
        XCTAssertEqual(value?.duration, 142)
        XCTAssertEqual(value?.mostActive?.activeSeconds, 140) // active 0–140, idle 140–142
        XCTAssertEqual(value?.mostActive?.bundleID, "a")
    }
    func testLateActivityCannotResurrectBoundaryOrOverrideNewerKey() {
        var tracker = BriefSessionTracker()
        type(&tracker)
        _ = tracker.apply(.key(keyboard, isModifier: false, at: t(200)))
        _ = tracker.apply(.activity(lastInputAt: t(150), sampledAt: t(205)))
        let value = summary(tracker.apply(.advance(at: t(500))))
        XCTAssertEqual(value?.duration, 200)
        XCTAssertEqual(tracker.apply(.activity(lastInputAt: t(400), sampledAt: t(505))), [])
    }
    private func populatedApps(threshold: Double) -> BriefSessionTracker {
        var tracker = BriefSessionTracker(idleThreshold: threshold)
        _ = tracker.apply(.app(appA, at: t(0)))
        for i in 0..<100 {
            let time = Double(i) * 80 / 99
            if i == 50 { _ = tracker.apply(.app(appB, at: t(40))) }
            _ = tracker.apply(.key(keyboard, isModifier: false, at: t(time)))
        }
        _ = tracker.apply(.app(appA, at: t(100)))
        return tracker
    }
}
