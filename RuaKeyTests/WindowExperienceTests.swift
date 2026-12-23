import AppKit
import XCTest
import SwiftData
@testable import RuaKey

@MainActor
final class WindowExperienceTests: XCTestCase {
    func testDockReopenRequestsMainSceneEvenWhenOtherWindowsAreVisible() {
        let previous = RuaKeyAppDelegate.sharedAppState
        defer { RuaKeyAppDelegate.sharedAppState = previous }
        let app = AppState()
        let delegate = RuaKeyAppDelegate()
        var requests = 0
        app.openMainWindow = { requests += 1 }
        for visible in [false, true] {
            XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: visible))
        }
        XCTAssertEqual(requests, 2)
        app.openMainWindow = nil
        XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
    }

    func testForwardNavigationClampsToLastVisibleDate() throws {
        let app = AppState()
        app.timeReady = false
        app.mainSelection = "apps"
        let calendar = app.statisticalCalendar
        let latest = try XCTUnwrap(calendar.date(from: DateComponents(year: 2090, month: 2, day: 1)))
        app.visibleDayIDs = [latest: UUID()]
        for range in [ViewRange.day, .week, .biweek, .month] {
            let anchor = try XCTUnwrap(calendar.date(byAdding: .day, value: -1,
                                                     to: range.window(anchor: latest, calendar: calendar).start))
            app.selectedDate = anchor
            XCTAssertTrue(app.canStepForward(range: range))
            app.stepRange(by: 1, range: range)
            XCTAssertEqual(app.selectedDate, latest)
            XCTAssertFalse(app.canStepForward(range: range))
            app.stepRange(by: 1, range: range)
            XCTAssertEqual(app.selectedDate, latest)
        }
        XCTAssertFalse(app.canStepForward(range: .all))
    }

    func testAppRankingRetainsFullCountAndLatestActiveDate() throws {
        let container = try TestDB.container()
        let context = ModelContext(container)
        let day = Calendar.current.startOfDay(for: .now)
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: day))
        for index in 1...40 {
            context.insert(AppDailySummary(day: day, bundleID: "test.\(index)", displayName: "Test", keystrokes: index))
        }
        context.insert(AppDailySummary(day: next, bundleID: "test.empty", displayName: "Empty"))
        try context.save()
        let all = StatsQueries.appSharesRange(context: context, from: day, to: next)
        let limited = StatsQueries.appSharesRange(context: context, from: day, to: next, limit: 25)
        XCTAssertEqual(all.count, 40)
        XCTAssertEqual(limited.map(\.id), all.prefix(25).map(\.id))
        XCTAssertEqual(ActivityEmptyView.latestDay(for: .apps, context: context), day)
        XCTAssertNil(ActivityEmptyView.latestDay(for: .mouse, context: context))
    }
}
