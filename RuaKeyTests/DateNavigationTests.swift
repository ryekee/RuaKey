import XCTest
import SwiftData
@testable import RuaKey

final class DateNavigationTests: XCTestCase {
    func testRhythmRestoresDateAndRangeAfterBrowsing() {
        let date = Calendar.current.startOfDay(for: .now)
        let otherDate = date.addingTimeInterval(-14 * 86400)
        for range: ViewRange in [.day, .week, .month, .all] {
            var navigation = RhythmNavigationState()
            let entered = navigation.transition(from: "dashboard", to: "rhythm", date: date, range: range)
            XCTAssertEqual(entered.range, range == .day ? .week : range)
            let exited = navigation.transition(from: "rhythm", to: "heatmap", date: otherDate, range: .biweek)
            XCTAssertEqual(exited.date, date)
            XCTAssertEqual(exited.range, range)
            let shared = navigation.transition(from: "heatmap", to: "apps", date: exited.date, range: exited.range)
            XCTAssertEqual(shared.date, date)
            XCTAssertEqual(shared.range, range)
        }
    }

    func testRepeatedRhythmVisitsRestoreLatestSharedSelection() {
        var navigation = RhythmNavigationState()
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = first.addingTimeInterval(86400)
        _ = navigation.transition(from: "dashboard", to: "rhythm", date: first, range: .day)
        _ = navigation.transition(from: "rhythm", to: "records", date: first, range: .week)
        _ = navigation.transition(from: "apps", to: "rhythm", date: second, range: .month)
        let restored = navigation.transition(from: "rhythm", to: "dashboard", date: first, range: .all)
        XCTAssertEqual(restored.date, second)
        XCTAssertEqual(restored.range, .month)
    }

    func testCurrentStreakIgnoresHistoricalBrowsing() throws {
        let container = try TestDB.container()
        let context = ModelContext(container)
        let today = Calendar.current.startOfDay(for: .now)
        func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: today)! }
        for offset in [-8, -7, -6, -2, -1, 0] {
            context.insert(DailySummary(day: day(offset), total: 200))
        }
        try context.save()
        XCTAssertEqual(StatsQueries.currentActiveStreak(context: context, now: today), 3)
        // 查询历史窗口后，当前 streak 仍应读取截至今天的连续三天。
        _ = StatsQueries.yearHeatmap(context: context, endingAt: day(-7))
        XCTAssertEqual(StatsQueries.currentActiveStreak(context: context, now: today), 3)
        XCTAssertEqual(StatsQueries.currentActiveStreak(context: context, now: day(1)), 0)
    }
}
