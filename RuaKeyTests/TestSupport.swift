import Foundation
import SQLite3
import SwiftData
import XCTest
@testable import RuaKey

/// 测试默认自建 in-memory 容器，避免用例间共享数据。
/// 测试宿主的 `DataStore.shared` 也已隔离为内存库，由 RuntimeIsolationTests 验证。
enum TestDB {
    static func container() throws -> ModelContainer {
        let schema = Schema(versionedSchema: RuaKeySchemaV3.self)
        let cfg = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(
            for: schema,
            migrationPlan: RuaKeyMigrationPlan.self,
            configurations: [cfg]
        )
    }

    static func v1FileContainer(url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: RuaKeySchemaV1.self)
        let config = ModelConfiguration(schema: schema, url: url)
        return try ModelContainer(for: schema, configurations: [config])
    }

    static func legacyFileContainer(url: URL) throws -> ModelContainer {
        let schema = Schema(RuaKeyLegacyModels.base)
        let config = ModelConfiguration(schema: schema, url: url)
        return try ModelContainer(for: schema, configurations: [config])
    }

    static func currentFileContainer(url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: RuaKeySchemaV3.self)
        let config = ModelConfiguration(schema: schema, url: url)
        return try ModelContainer(
            for: schema,
            migrationPlan: RuaKeyMigrationPlan.self,
            configurations: [config]
        )
    }
}

/// Opt-in diagnostics only open disposable SQLite backups. The supplied fixture
/// remains read-only, including when SwiftData upgrades its schema.
final class DiagnosticStoreFixture {
    enum FixtureError: Error {
        case missingConfiguration(String)
        case unsafePath(String)
        case sqlite(String)
    }

    let directory: URL
    let storeURL: URL
    let baselineURL: URL?

    private init(directory: URL, storeURL: URL, baselineURL: URL?) {
        self.directory = directory
        self.storeURL = storeURL
        self.baselineURL = baselineURL
    }

    static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        enabledBy flag: String,
        storeVariable: String,
        baselineVariable: String? = nil
    ) throws -> DiagnosticStoreFixture {
        guard environment[flag] == "1" else {
            throw XCTSkip("Optional database-copy diagnostic: set \(flag)=1 to run")
        }
        func configuredURL(_ key: String) throws -> URL {
            guard let path = environment[key], !path.isEmpty else {
                throw FixtureError.missingConfiguration(key)
            }
            return try validatedTemporaryFile(URL(fileURLWithPath: path))
        }
        let source = try configuredURL(storeVariable)
        let baseline = try baselineVariable.map(configuredURL)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RuaKeyDiagnostic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let storeURL = directory.appendingPathComponent("snapshot.store")
            try backupSQLite(from: source, to: storeURL)
            let baselineURL = baseline.map { _ in directory.appendingPathComponent("baseline.json") }
            if let baseline, let baselineURL {
                try FileManager.default.copyItem(at: baseline, to: baselineURL)
            }
            return DiagnosticStoreFixture(directory: directory, storeURL: storeURL, baselineURL: baselineURL)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func cleanup() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private static func validatedTemporaryFile(_ url: URL) throws -> URL {
        let input = url.standardizedFileURL
        let resolved = input.resolvingSymlinksInPath()
        // /tmp itself is a system symlink on macOS. Permit that root alias, but
        // reject symlinks anywhere beneath a temporary root, including the file.
        let roots = [URL(fileURLWithPath: "/tmp", isDirectory: true),
                     URL(fileURLWithPath: "/private/tmp", isDirectory: true),
                     FileManager.default.temporaryDirectory]
        let safe = roots.contains { root in
            let prefix = root.standardizedFileURL.path + "/"
            guard input.path.hasPrefix(prefix) else { return false }
            let suffix = String(input.path.dropFirst(prefix.count))
            let expected = root.resolvingSymlinksInPath().appendingPathComponent(suffix).standardizedFileURL
            return resolved.path == expected.path
        }
        guard safe else { throw FixtureError.unsafePath(input.path) }
        let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FixtureError.unsafePath(input.path)
        }
        return resolved
    }

    private static func backupSQLite(from source: URL, to destination: URL) throws {
        var readDB: OpaquePointer?
        let readResult = sqlite3_open_v2(source.path, &readDB, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(readDB) }
        guard readResult == SQLITE_OK else {
            throw FixtureError.sqlite("Cannot open diagnostic source read-only (\(readResult))")
        }
        var writeDB: OpaquePointer?
        let writeResult = sqlite3_open_v2(destination.path, &writeDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(writeDB) }
        guard writeResult == SQLITE_OK else {
            throw FixtureError.sqlite("Cannot create diagnostic backup (\(writeResult))")
        }
        guard let backup = sqlite3_backup_init(writeDB, "main", readDB, "main") else {
            throw FixtureError.sqlite("Cannot initialize diagnostic backup")
        }
        // SQLite's backup API includes committed WAL pages and takes a consistent
        // snapshot; copying only the .store file can silently lose recent rows.
        // Closing a SwiftData fixture can briefly hold the source for a WAL checkpoint.
        let deadline = ContinuousClock.now + .seconds(2)
        var step = sqlite3_backup_step(backup, -1)
        while (step == SQLITE_BUSY || step == SQLITE_LOCKED) && ContinuousClock.now < deadline {
            sqlite3_sleep(20)
            step = sqlite3_backup_step(backup, -1)
        }
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            throw FixtureError.sqlite("Diagnostic backup failed (step \(step), finish \(finish))")
        }
    }
}

extension XCTestCase {
    func diagnosticFixture(
        enabledBy flag: String, storeVariable: String, baselineVariable: String? = nil
    ) throws -> DiagnosticStoreFixture {
        let fixture = try DiagnosticStoreFixture.load(
            enabledBy: flag, storeVariable: storeVariable, baselineVariable: baselineVariable
        )
        addTeardownBlock { try fixture.cleanup() }
        return fixture
    }

    func attachDiagnosticReport<T: Encodable>(_ report: T, name: String) throws {
        let attachment = XCTAttachment(data: try JSONEncoder().encode(report), uniformTypeIdentifier: "public.json")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// 本地 startOfDay 平移 offset 天——与查询层同走 `Calendar.current`,时区无关。
func day(offset: Int) -> Date {
    let cal = Calendar.current
    return cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: .now))!
}

/// 从组件构造本地时间。周几敏感的测试用固定日期,不依赖跑测试那天。
func localDate(_ year: Int, _ month: Int, _ dayOfMonth: Int,
               hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(
        year: year, month: month, day: dayOfMonth, hour: hour, minute: minute, second: second
    ))!
}

/// 未插入 context 的 @Model 可以直接构造(纯函数测试不需要容器)。
func makeBucket(device: String = "dev", t: Date, total: Int,
                backspaces: Int = 0, modifiers: Int = 0, letters: Int = 0,
                digits: Int = 0, space: Int = 0, other: Int = 0) -> KeystrokeBucket {
    KeystrokeBucket(deviceKey: device, timestamp: t, total: total,
                    backspaces: backspaces, modifiers: modifiers,
                    letters: letters, digits: digits, space: space, other: other)
}

func makeDeviceMetadata(key: String, name: String, transport: String = "usb",
                        vendorID: Int = 1, productID: Int = 1,
                        locationID: Int? = nil, lastSeenAt: Date = .now) -> KeyboardDeviceMetadata {
    KeyboardDeviceMetadata(
        deviceKey: key, displayName: name, transport: transport,
        vendorID: vendorID, productID: productID, serialNumber: nil,
        locationID: locationID, firstSeenAt: .distantPast, lastSeenAt: lastSeenAt
    )
}

func makeIdentitySnapshot(id: String, name: String, members: [String],
                          devices: [String: KeyboardDeviceMetadata]? = nil) -> KeyboardIdentitySnapshot {
    let metadata = devices ?? Dictionary(uniqueKeysWithValues: members.map {
        ($0, makeDeviceMetadata(key: $0, name: $0.uppercased()))
    })
    return KeyboardIdentitySnapshot(
        identitiesByID: [id: .init(id: id, displayName: name, createdAt: .distantPast, updatedAt: .distantPast)],
        identityIDByDeviceKey: Dictionary(uniqueKeysWithValues: members.map { ($0, id) }),
        memberKeysByIdentityID: [id: Set(members)],
        devicesByKey: metadata
    )
}
