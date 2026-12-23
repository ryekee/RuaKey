import XCTest
import SwiftData
import SQLite3
@testable import RuaKey

final class TimeDatabaseAcceptanceTests: XCTestCase {
    /// TEST_RUNNER_RUAKEY_TIMEZONE_DIAG=1 TEST_RUNNER_RUAKEY_TIMEZONE_STORE=/tmp/.../snapshot.store
    /// TEST_RUNNER_RUAKEY_TIMEZONE_BASELINE=/tmp/.../before.json xcodebuild ... test
    func testRealDatabaseCopyPreservesEveryAggregateAndMigrationIsIdempotent() async throws {
        let fixture = try diagnosticFixture(enabledBy: "RUAKEY_TIMEZONE_DIAG", storeVariable: "RUAKEY_TIMEZONE_STORE",
                                            baselineVariable: "RUAKEY_TIMEZONE_BASELINE")
        let baseline = try JSONDecoder().decode([String: [String: Int]].self,
            from: Data(contentsOf: try XCTUnwrap(fixture.baselineURL)))
        let began = Date()
        let container = try TestDB.currentFileContainer(url: fixture.storeURL)
        let writer = RuntimeStoreWriter(modelContainer: container)
        let (state, _) = try await writer.prepareTime(at: .now, timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
        let elapsed = Date().timeIntervalSince(began)
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(fixture.storeURL.path, &database, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(database) }
        func scalar(_ sql: String) throws -> Int {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw NSError(domain: "AcceptanceSQL", code: 1)
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw NSError(domain: "AcceptanceSQL", code: 2) }
            return Int(sqlite3_column_int64(statement, 0))
        }
        for (table, metrics) in baseline {
            for (column, expected) in metrics {
                let expression = column == "rows" ? "count(*)" : "coalesce(sum(\(column)),0)"
                XCTAssertEqual(try scalar("SELECT \(expression) FROM \(table)"), expected, "\(table).\(column)")
            }
        }
        for table in ["ZDAILYSUMMARY", "ZDEVICEDAILYSUMMARY", "ZAPPDAILYSUMMARY", "ZMOUSEDAILYSUMMARY", "ZKEYPRESSCOUNT", "ZMODIFIERCOMBORECORD", "ZMOUSECLICKCELL", "ZACTIVITYBUCKET"] {
            XCTAssertEqual(try scalar("SELECT count(*) FROM \(table) WHERE ZDAYID IS NULL"), 0, table)
            XCTAssertEqual(try scalar("SELECT count(*) FROM \(table) WHERE CAST(ZDAY AS INTEGER) % 86400 != 0"), 0, "date label must carry no sub-day time")
        }
        let (repeated, _) = try await writer.prepareTime(at: .now, timeContext: TimeContext(timeZoneIdentifier: "America/Los_Angeles"))
        XCTAssertEqual(repeated.current.dayID, state.current.dayID)
        let context = ModelContext(container)
        let coverage = try context.fetchCount(FetchDescriptor<DayCoverageRecord>())
        let dayCount = try context.fetchCount(FetchDescriptor<StatisticalDayRecord>())
        let queryStarted = Date()
        _ = StatsQueries.totalActiveDays(context: context)
        _ = StatsQueries.dailyHistory(context: context, days: 30)
        let querySeconds = Date().timeIntervalSince(queryStarted)
        print("TIME_COPY_ACCEPTANCE migrationSeconds=\(elapsed) days=\(dayCount) coverage=\(coverage) querySeconds=\(querySeconds)")
        let report: [String: Double] = ["migrationSeconds": elapsed, "days": Double(dayCount), "coverage": Double(coverage), "querySeconds": querySeconds]
        try attachDiagnosticReport(report, name: "timezone-acceptance-result.json")
    }
}
