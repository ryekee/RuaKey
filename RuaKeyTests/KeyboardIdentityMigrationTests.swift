import XCTest
import SwiftData
@testable import RuaKey

final class KeyboardIdentityMigrationTests: XCTestCase {
    func testLegacyNakedSchemaStoreMigratesToV2WithoutChangingRawRows() throws {
        let url = try temporaryStoreURL()
        autoreleasepool {
            let legacy = try! TestDB.legacyFileContainer(url: url)
            let context = ModelContext(legacy)
            context.insert(RuaKeyLegacyModels.KeyboardRecord(deviceKey: "raw-a", displayName: "A", transport: "usb", vendorID: 1, productID: 2))
            context.insert(RuaKeyLegacyModels.KeystrokeBucket(deviceKey: "raw-a", timestamp: localDate(2026, 8, 31, hour: 9), total: 12, backspaces: 0, modifiers: 0, letters: 0, digits: 0, space: 0, other: 0))
            context.insert(RuaKeyLegacyModels.DeviceDailySummary(day: localDate(2026, 8, 31), deviceKey: "raw-a", total: 12))
            try! context.save()
        }

        let v2 = try TestDB.currentFileContainer(url: url)
        let context = ModelContext(v2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyboardRecord>()).map(\.deviceKey), ["raw-a"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeystrokeBucket>()).map(\.total), [12])
        XCTAssertEqual(try context.fetch(FetchDescriptor<DeviceDailySummary>()).map(\.total), [12])
        XCTAssertTrue(try context.fetch(FetchDescriptor<KeyboardIdentity>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<KeyboardIdentityMember>()).isEmpty)
    }

    func testV1StoreMigratesToV2WithoutChangingRawRows() throws {
        let url = try temporaryStoreURL()
        autoreleasepool {
            let v1 = try! TestDB.v1FileContainer(url: url)
            let context = ModelContext(v1)
            context.insert(RuaKeyLegacyModels.KeyboardRecord(deviceKey: "raw-a", displayName: "A", transport: "usb", vendorID: 1, productID: 2))
            context.insert(RuaKeyLegacyModels.KeystrokeBucket(deviceKey: "raw-a", timestamp: localDate(2026, 8, 31, hour: 9), total: 12, backspaces: 0, modifiers: 0, letters: 0, digits: 0, space: 0, other: 0))
            context.insert(RuaKeyLegacyModels.DeviceDailySummary(day: localDate(2026, 8, 31), deviceKey: "raw-a", total: 12))
            try! context.save()
        }

        let v2 = try TestDB.currentFileContainer(url: url)
        let context = ModelContext(v2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyboardRecord>()).map(\.deviceKey), ["raw-a"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeystrokeBucket>()).map(\.total), [12])
        XCTAssertEqual(try context.fetch(FetchDescriptor<DeviceDailySummary>()).map(\.total), [12])
        XCTAssertTrue(try context.fetch(FetchDescriptor<KeyboardIdentity>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<KeyboardIdentityMember>()).isEmpty)
    }

    private func temporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RuaKeyMigration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("RuaKey.store")
    }
}
