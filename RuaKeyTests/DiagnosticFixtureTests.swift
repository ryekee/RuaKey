import SQLite3
import SwiftData
import XCTest
@testable import RuaKey

final class DiagnosticFixtureTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RuaKeyDiagnosticTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func load(_ source: URL, enabled: Bool = true) throws -> DiagnosticStoreFixture {
        let fixture = try DiagnosticStoreFixture.load(
            environment: ["DIAGNOSTIC_ENABLED": enabled ? "1" : "0", "DIAGNOSTIC_SOURCE": source.path],
            enabledBy: "DIAGNOSTIC_ENABLED", storeVariable: "DIAGNOSTIC_SOURCE"
        )
        addTeardownBlock { try fixture.cleanup() }
        return fixture
    }

    func testExistingFixtureDoesNotEnableDiagnosticWithoutExplicitOptIn() throws {
        let source = try temporaryDirectory().appendingPathComponent("existing.store")
        let original = Data("Do not open this file".utf8)
        try original.write(to: source)

        XCTAssertThrowsError(try load(source, enabled: false)) { error in
            XCTAssertTrue(error is XCTSkip)
        }
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testNonTemporaryPathAndSymbolicLinksAreRejectedBeforeOpeningSQLite() throws {
        // This path is never read: validation rejects the location first.
        let outside = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("RuaKey-diagnostic.store")
        XCTAssertThrowsError(try load(outside)) { error in
            guard case DiagnosticStoreFixture.FixtureError.unsafePath = error else {
                return XCTFail("Expected unsafe path rejection, got \(error)")
            }
        }
        let directory = try temporaryDirectory()
        let source = directory.appendingPathComponent("source.store")
        try Data("Not a SQLite database".utf8).write(to: source)
        let link = directory.appendingPathComponent("linked.store")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try load(link)) { error in
            guard case DiagnosticStoreFixture.FixtureError.unsafePath = error else {
                return XCTFail("Expected symlink rejection, got \(error)")
            }
        }
        let directoryLink = directory.appendingPathComponent("linked-directory", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: directoryLink, withDestinationURL: directory)
        XCTAssertThrowsError(try load(directoryLink.appendingPathComponent("source.store"))) { error in
            guard case DiagnosticStoreFixture.FixtureError.unsafePath = error else {
                return XCTFail("Expected parent symlink rejection, got \(error)")
            }
        }
    }

    func testBackupIncludesCommittedWALAndCopyWritesLeaveSourceUnchanged() throws {
        let source = try temporaryDirectory().appendingPathComponent("source.store")
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(source.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        defer { sqlite3_close(database) }
        let sourceDB = try XCTUnwrap(database)
        XCTAssertEqual(sqlite3_exec(sourceDB,
            "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE evidence(value INTEGER); INSERT INTO evidence VALUES(7);",
            nil, nil, nil), SQLITE_OK)
        let wal = URL(fileURLWithPath: source.path + "-wal")
        let beforeStore = try Data(contentsOf: source)
        let beforeWAL = try Data(contentsOf: wal)
        XCTAssertFalse(beforeWAL.isEmpty)

        let fixture = try load(source)
        var copy: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(fixture.storeURL.path, &copy, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(copy) }
        let copyDB = try XCTUnwrap(copy)
        XCTAssertEqual(try scalar("SELECT sum(value) FROM evidence", database: copyDB), 7)
        XCTAssertEqual(sqlite3_exec(copyDB, "INSERT INTO evidence VALUES(11)", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try scalar("SELECT sum(value) FROM evidence", database: copyDB), 18)
        XCTAssertEqual(try scalar("SELECT sum(value) FROM evidence", database: sourceDB), 7)
        XCTAssertEqual(try Data(contentsOf: source), beforeStore)
        XCTAssertEqual(try Data(contentsOf: wal), beforeWAL)
    }

    func testIndependentCopiesUpgradeLegacySchemaWithoutChangingInput() async throws {
        let source = try temporaryDirectory().appendingPathComponent("legacy.store")
        let at = Date(timeIntervalSince1970: 1_790_856_000)
        try autoreleasepool {
            let schema = Schema(versionedSchema: RuaKeySchemaV2.self)
            let container = try ModelContainer(for: schema,
                configurations: [ModelConfiguration(schema: schema, url: source)])
            let context = ModelContext(container)
            context.insert(RuaKeyLegacyModels.DailySummary(day: at, total: 123))
            context.insert(RuaKeyLegacyModels.KeyboardIdentity(identityID: "kept", displayName: "Fixture"))
            try context.save()
        }

        // Establish the byte baseline after checkpointing the synthetic SwiftData store.
        var sourceConnection: OpaquePointer?
        defer { sqlite3_close(sourceConnection) }
        XCTAssertEqual(sqlite3_open_v2(source.path, &sourceConnection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let sourceDB = try XCTUnwrap(sourceConnection)
        XCTAssertEqual(sqlite3_busy_timeout(sourceDB, 2_000), SQLITE_OK)
        _ = try scalar("PRAGMA schema_version", database: sourceDB) // Open the WAL before checkpointing.
        XCTAssertEqual(sqlite3_wal_checkpoint_v2(sourceDB, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
        let beforeStore = try Data(contentsOf: source)
        let first = try load(source)
        let second = try load(source)
        XCTAssertNotEqual(first.storeURL, second.storeURL)

        for fixture in [first, second] {
            let container = try TestDB.currentFileContainer(url: fixture.storeURL)
            let writer = RuntimeStoreWriter(modelContainer: container)
            let (state, _) = try await writer.prepareTime(at: at, timeContext: TimeContext(timeZoneIdentifier: "Asia/Tokyo"))
            let context = ModelContext(container)
            XCTAssertEqual(try context.fetch(FetchDescriptor<DailySummary>()).reduce(0) { $0 + $1.total }, 123)
            XCTAssertEqual(try context.fetch(FetchDescriptor<KeyboardIdentity>()).first?.identityID, "kept")
            XCTAssertEqual(TimeQueryContext.currentDay(context)?.dayID, state.current.dayID)
            XCTAssertEqual(try context.fetch(FetchDescriptor<TimeEpochState>()).count, 1)
        }
        XCTAssertEqual(try Data(contentsOf: source), beforeStore)
    }

    private func scalar(_ sql: String, database: OpaquePointer) throws -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DiagnosticStoreFixture.FixtureError.sqlite("Cannot prepare synthetic fixture query")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DiagnosticStoreFixture.FixtureError.sqlite("Cannot read synthetic fixture query")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }
}
