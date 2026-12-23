import XCTest
import SwiftData
@testable import RuaKey

/// Opt in with the same RUAKEY_TIMEZONE_* variables as TimeDatabaseAcceptanceTests.
/// Each test migrates its own copy, so execution order does not affect coverage.
final class TimeWindowAcceptanceTests: XCTestCase {
    func testCopiedStoreRepresentativeWindowsPreserveSourceMembership() async throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_TIMEZONE_DIAG", storeVariable: "RUAKEY_TIMEZONE_STORE",
                                            baselineVariable: "RUAKEY_TIMEZONE_BASELINE")
        let baseline = try JSONDecoder().decode([String: [String: Int]].self,
            from: Data(contentsOf: try XCTUnwrap(fixture.baselineURL)))
        let container = try TestDB.currentFileContainer(url: fixture.storeURL)
        let writer = RuntimeStoreWriter(modelContainer: container)
        _ = try await writer.prepareTime(at: .now, timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let metadata = ModelContext(container)
        let current = try XCTUnwrap(TimeQueryContext.currentDay(metadata), "Copy migration must establish a current day")
        var results: [String: Double] = [:]
        for (name, days) in [("90", 90), ("year", 365), ("All", 0)] {
            let labels = TimeQueryContext.historyLabels(metadata, days: days, endingAt: current.label)
            let from = days == 0 ? Date.distantPast : try XCTUnwrap(labels.min())
            let to = days == 0 ? Date.distantFuture : try XCTUnwrap(labels.max()).addingTimeInterval(86400)
            let began = Date()
            autoreleasepool {
                let context = ModelContext(container)
                let keyboard = TimeQueryContext.rows(KeystrokeBucket.self, context: context, from: from, to: to)
                if days == 0 {
                    XCTAssertEqual(keyboard.count, baseline["ZKEYSTROKEBUCKET"]?["rows"])
                    XCTAssertEqual(keyboard.reduce(0) { $0 + $1.total }, baseline["ZKEYSTROKEBUCKET"]?["ZTOTAL"])
                }
            }
            autoreleasepool {
                let context = ModelContext(container)
                let mouse = TimeQueryContext.rows(MouseBucket.self, context: context, from: from, to: to)
                if days == 0 {
                    XCTAssertEqual(mouse.count, baseline["ZMOUSEBUCKET"]?["rows"])
                    XCTAssertEqual(mouse.reduce(0) { $0 + $1.leftClicks }, baseline["ZMOUSEBUCKET"]?["ZLEFTCLICKS"])
                }
            }
            results[name] = Date().timeIntervalSince(began)
        }
        try attachDiagnosticReport(results, name: "timezone-window-timings.json")
        print("TIME_WINDOW_ACCEPTANCE keyboard+mouse seconds=\(results)")
    }
}
