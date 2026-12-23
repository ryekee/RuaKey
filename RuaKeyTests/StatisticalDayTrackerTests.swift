import XCTest
@testable import RuaKey

final class StatisticalDayTrackerTests: XCTestCase {
    private func instant(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func zone(_ name: String) -> TimeContext { TimeContext(timeZoneIdentifier: name) }
    private func tracker(_ text: String, _ name: String) -> StatisticalDayTracker {
        StatisticalDayTracker(state: .initial(at: instant(text), context: zone(name)))
    }

    func testSameDateZoneChangeKeepsDayID() {
        var t = tracker("2026-10-01T03:00:00Z", "Asia/Shanghai")
        let original = t.state.current.dayID
        let result = t.advance(.confirmedTimeZoneChange(at: instant("2026-10-01T04:00:00Z"), context: zone("Asia/Tokyo")))
        XCTAssertEqual(result.assignment.dayID, original)
        XCTAssertEqual(result.assignment.sequence, 0)
        XCTAssertEqual(result.assignment.context.timeZoneIdentifier, "Asia/Tokyo")
    }

    func testEastboundSkipAdvancesOnce() {
        var t = tracker("2026-10-02T09:00:00Z", "Pacific/Honolulu") // Oct 1 23:00
        let old = t.state.current.dayID
        let r = t.advance(.confirmedTimeZoneChange(at: instant("2026-10-02T09:30:00Z"), context: zone("Pacific/Kiritimati"))) // Oct 2 23:30
        XCTAssertEqual(r.assignment.label, LocalDay(year: 2026, month: 10, day: 2))
        XCTAssertEqual(r.closedDayIDs, [old])
        XCTAssertEqual(r.assignment.sequence, 1)
        // A legal 26-hour zone offset can skip an entire local date.
        var skip = tracker("2026-10-02T09:45:00Z", "Etc/GMT+12") // Oct 1
        let s = skip.advance(.confirmedTimeZoneChange(at: instant("2026-10-02T10:15:00Z"), context: zone("Pacific/Kiritimati"))) // Oct 3
        XCTAssertEqual(s.assignment.label, LocalDay(year: 2026, month: 10, day: 3))
        XCTAssertEqual(s.assignment.sequence, 1)
        XCTAssertEqual(s.openedDays.count, 1)
    }

    func testWestboundRepeatedDatesExtendDay() {
        var t = tracker("2026-10-02T10:00:00Z", "Pacific/Kiritimati") // Oct 3
        let original = t.state.current.dayID
        _ = t.advance(.confirmedTimeZoneChange(at: instant("2026-10-02T10:01:00Z"), context: zone("Etc/GMT+12"))) // Oct 1
        let repeated = t.advance(.clockTick(at: instant("2026-10-03T13:00:00Z"), context: t.state.current.context)) // Oct 3
        XCTAssertEqual(repeated.assignment.dayID, original)
        XCTAssertEqual(repeated.assignment.label.day, 3)
        let next = t.advance(.clockTick(at: instant("2026-10-04T12:00:00Z"), context: t.state.current.context))
        XCTAssertEqual(next.assignment.sequence, 1)
        XCTAssertEqual(next.assignment.label.day, 4)
    }

    func testOrdinaryGapCreatesInactiveDays() {
        var t = tracker("2026-10-01T03:00:00Z", "Asia/Tokyo")
        let r = t.advance(.resume(at: instant("2026-10-04T03:00:00Z"), context: t.state.current.context))
        XCTAssertEqual(r.assignment.sequence, 3)
        XCTAssertEqual(r.openedDays.map(\.assignment.label.day), [2, 3, 4])
        XCTAssertEqual(r.closedDays.count, 3)
        XCTAssertEqual(r.continuity, .confirmed)
    }

    func testRestartChangedZoneIsUnknown() {
        var t = tracker("2026-10-01T03:00:00Z", "Asia/Shanghai")
        let old = t.state.current.dayID
        let r = t.advance(.resume(at: instant("2026-10-01T04:00:00Z"), context: zone("Asia/Tokyo")))
        XCTAssertNotEqual(r.assignment.dayID, old)
        XCTAssertEqual(r.assignment.sequence, 1)
        XCTAssertEqual(r.continuity, .unknown)
        XCTAssertEqual(r.assignment.label.day, 1)
        let data = try! JSONEncoder().encode(t.state)
        let recovered = try! JSONDecoder().decode(DayTrackerState.self, from: data)
        XCTAssertEqual(recovered, t.state)
    }

    func testObservationCauseChangesOutcome() {
        var online = tracker("2026-10-01T03:00:00Z", "Asia/Shanghai")
        var offline = online
        let at = instant("2026-10-01T04:00:00Z")
        let context = zone("Asia/Tokyo")
        XCTAssertEqual(online.advance(.confirmedTimeZoneChange(at: at, context: context)).continuity, .confirmed)
        XCTAssertEqual(offline.advance(.resume(at: at, context: context)).continuity, .unknown)
    }

    func testDSTAndFractionalZones() throws {
        for (start, end, hours) in [
            ("2026-03-08T08:00:00Z", "2026-03-09T07:00:00Z", 23),
            ("2026-11-01T07:00:00Z", "2026-11-02T08:00:00Z", 25)
        ] {
            var t = tracker(start, "America/Los_Angeles")
            let r = t.advance(.clockTick(at: instant(end), context: t.state.current.context))
            XCTAssertEqual(r.closedDays.count, 1)
            let closed = try XCTUnwrap(r.closedDays.first)
            XCTAssertEqual(try XCTUnwrap(closed.endedAt).timeIntervalSince(closed.openedAt), Double(hours * 3600))
        }
        for (name, midnight) in [("Asia/Kolkata", "2026-10-01T18:30:00Z"), ("Asia/Kathmandu", "2026-10-01T18:15:00Z")] {
            var t = tracker("2026-10-01T12:00:00Z", name)
            XCTAssertEqual(t.state.nextBoundary, instant(midnight))
            XCTAssertEqual(t.advance(.clockTick(at: instant(midnight), context: t.state.current.context)).assignment.label.day, 2)
        }
    }

    func testWallClockCorrectionDoesNotReopenHistoricalDay() {
        var t = tracker("2026-10-03T03:00:00Z", "Asia/Tokyo")
        let original = t.state.current.dayID
        let r = t.advance(.wallClockCorrection(at: instant("2026-10-02T03:00:00Z"), context: t.state.current.context))
        XCTAssertEqual(r.assignment.dayID, original)
        XCTAssertEqual(r.assignment.label.day, 3)
        XCTAssertEqual(r.continuity, .unknown)
    }
}
