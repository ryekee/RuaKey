import XCTest
@testable import RuaKey

final class GoalBadgeMotionTests: XCTestCase {
    func testOnlyCrossingAnEstablishedRecordDuringTheSameLiveDayPlays() {
        let day = Date(timeIntervalSinceReferenceDate: 86400)
        let at = GoalBadgeReading(liveDay: day, record: 100, value: 100)
        let over = GoalBadgeReading(liveDay: day, record: 100, value: 101)
        XCTAssertTrue(over.crossed(since: at))
        XCTAssertFalse(over.crossed(since: over))
        XCTAssertFalse(at.crossed(since: .init(liveDay: day, record: 100, value: 99)))
        XCTAssertFalse(over.crossed(since: .init(liveDay: nil, record: 100, value: 70)))
        XCTAssertFalse(over.crossed(since: .init(liveDay: day.addingTimeInterval(-86400), record: 100, value: 70)))
        XCTAssertFalse(over.crossed(since: .init(liveDay: day, record: 120, value: 101)))
        XCTAssertFalse(GoalBadgeReading(liveDay: nil, record: 100, value: 101).crossed(since: at))
    }
}
