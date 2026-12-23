import XCTest
import SwiftData
@testable import RuaKey

final class ExporterTests: XCTestCase {

    private func tempBaseURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RuaKeyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("export.csv")
    }

    func testExportFolderNeverOverwritesAnotherExportOrLooseCSV() throws {
        let container = try TestDB.container()
        let base = try tempBaseURL()
        let parent = base.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let existing = parent.appendingPathComponent("export-keys.csv")
        try Data("old".utf8).write(to: existing)
        let range = DateInterval(start: day(offset: -1), end: day(offset: 1))
        let first = try Exporter.writeAll(container: container, range: range, baseURL: base)
        try Data("keep".utf8).write(to: first[2])
        let second = try Exporter.writeAll(container: container, range: range, baseURL: base)
        XCTAssertNotEqual(first[0].deletingLastPathComponent(), second[0].deletingLastPathComponent())
        XCTAssertEqual(try Data(contentsOf: first[2]), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: existing), Data("old".utf8))
    }

    func testFailedThirdFilePublishesNothing() throws {
        let base = try tempBaseURL()
        let parent = base.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        XCTAssertThrowsError(try Exporter.publishFolder(at: base.deletingPathExtension()) { staging in
            try Data().write(to: staging.appendingPathComponent("first.csv"))
            try Data().write(to: staging.appendingPathComponent("second.csv"))
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
    }

    /// 去掉尾部空行的行数组。
    private func lines(of url: URL) throws -> [String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var out = text.components(separatedBy: "\n")
        while out.last?.isEmpty == true { out.removeLast() }
        return out
    }

    private func localDayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current   // day 是本地 startOfDay,导出也按本地日期
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    func testBucketsExportKeepsUTCOrderAcrossNonadjacentAndUnassignedDays() throws {
        let container = try TestDB.container(), context = ModelContext(container)
        let label = LocalDay(year: 2026, month: 10, day: 1)
        let time = TimeContext(timeZoneIdentifier: "GMT")
        let timestamps = [label.labelDate.addingTimeInterval(30), label.labelDate.addingTimeInterval(10)]
        for (index, sequence) in [Int64(0), Int64(2)].enumerated() {
            let assignment = DayAssignment(dayID: UUID(), sequence: sequence, label: label, context: time)
            context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: timestamps[index], endedAt: nil, continuity: .unknown)))
            let row = makeBucket(device: "assigned", t: timestamps[index], total: 1)
            row.dayID = assignment.dayID; row.daySequence = sequence; context.insert(row)
        }
        context.insert(makeBucket(device: "legacy", t: label.labelDate.addingTimeInterval(20), total: 1))
        try context.save()
        let url = try tempBaseURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Exporter.writeBucketsCSV(container: container, range: DateInterval(start: .distantPast, end: .distantFuture), to: url)
        let all = try lines(of: url).dropFirst(2).map { String($0.split(separator: ",", omittingEmptySubsequences: false)[0]) }
        XCTAssertEqual(all.count, 3); XCTAssertEqual(all, all.sorted())
        try Exporter.writeBucketsCSV(container: container, range: DateInterval(start: label.labelDate, duration: 86400), to: url)
        let selected = try lines(of: url).dropFirst(2).map { String($0.split(separator: ",", omittingEmptySubsequences: false)[0]) }
        XCTAssertEqual(selected.count, 2); XCTAssertEqual(selected, selected.sorted())
    }

    func testWriteAllProducesThreeCSVs() throws {
        let container = try TestDB.container()
        let ctx = ModelContext(container)
        let d0 = day(offset: 0)
        let t1 = d0.addingTimeInterval(10 * 3600)       // 10:00
        let t2 = d0.addingTimeInterval(10 * 3600 + 5)
        ctx.insert(KeyboardRecord(deviceKey: "raw-a", displayName: "Desk, Left", transport: "usb", vendorID: 1, productID: 2))
        ctx.insert(KeyboardRecord(deviceKey: "raw-b", displayName: "Desk Right", transport: "usb", vendorID: 1, productID: 3))
        ctx.insert(KeyboardIdentity(identityID: "i1", displayName: "Desk"))
        ctx.insert(KeyboardIdentityMember(deviceKey: "raw-a", identityID: "i1", soundScopeSelectedBeforeGrouping: false))
        ctx.insert(makeBucket(device: "raw-a", t: t1, total: 5, backspaces: 1, letters: 3, space: 1))
        ctx.insert(makeBucket(device: "raw-b", t: t2, total: 2, letters: 2))
        ctx.insert(ModifierComboRecord(day: d0, deviceKey: "raw-a", modifiers: "⌘", baseKey: "C", count: 5))
        ctx.insert(KeyPressCount(deviceKey: "raw-a", day: d0, usagePage: 0x07, usage: 0x04, count: 9))    // A
        ctx.insert(KeyPressCount(deviceKey: "raw-a", day: d0, usagePage: 0x07, usage: 0x4C, count: 2))    // ⌦
        try ctx.save()

        let base = try tempBaseURL()
        defer { try? FileManager.default.removeItem(at: base.deletingLastPathComponent()) }
        let range = DateInterval(start: day(offset: -1), end: day(offset: 1))
        let urls = try Exporter.writeAll(container: container, range: range, baseURL: base)

        XCTAssertEqual(urls.count, 3)
        for url in urls {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "missing \(url.lastPathComponent)")
        }
        XCTAssertEqual(urls[1].lastPathComponent, "export-combos.csv")
        XCTAssertEqual(urls[2].lastPathComponent, "export-keys.csv")

        // buckets.csv
        let buckets = try lines(of: urls[0])
        XCTAssertEqual(buckets[0], "# schema=3")
        XCTAssertEqual(buckets[1], "timestamp_iso8601,device_key,device_display_name,transport,total,backspaces,modifiers,letters,digits,space,other,keyboard_identity_id,keyboard_identity_name,day_id,day_label,time_context_id,time_zone,resolution_seconds,assignment_quality,end_timestamp_iso8601")
        XCTAssertEqual(buckets.count - 2, 2)   // 2 行数据
        let groupedBucket = try XCTUnwrap(buckets.dropFirst(2).first { $0.contains(",raw-a,") })
        XCTAssertTrue(groupedBucket.contains("\"Desk, Left\""), "comma display name must be quoted: \(groupedBucket)")
        XCTAssertTrue(groupedBucket.contains(",i1,Desk,"))
        let ungroupedBucket = try XCTUnwrap(buckets.dropFirst(2).first { $0.contains(",raw-b,") })
        XCTAssertTrue(ungroupedBucket.contains(",2,0,0,2,0,0,0,,,,,,,,unknown,"), "unassigned identity columns must be empty: \(ungroupedBucket)")

        // combos.csv:day 列 = 本地 yyyy-MM-dd
        let combos = try lines(of: urls[1])
        XCTAssertEqual(combos[0], "# schema=3")
        XCTAssertEqual(combos[1], "day_iso8601,device_key,modifiers,base_key,count,keyboard_identity_id,keyboard_identity_name,day_id,legacy_day_marker_iso8601")
        XCTAssertEqual(combos.count - 2, 1)
        XCTAssertTrue(combos[2].contains(",raw-a,"))
        XCTAssertEqual(combos[2], "\(localDayString(d0)),raw-a,⌘,C,5,i1,Desk,,")

        // keys.csv:label 列走 baseKeyLabel 词表
        let keys = try lines(of: urls[2])
        XCTAssertEqual(keys[0], "# schema=3")
        XCTAssertEqual(keys[1], "day_iso8601,device_key,usage_page,usage_code,label,count,keyboard_identity_id,keyboard_identity_name,day_id,legacy_day_marker_iso8601")
        XCTAssertEqual(keys.count - 2, 2)
        XCTAssertTrue(keys.contains { $0.contains(",A,") }, "expected label A in \(keys)")
        XCTAssertTrue(keys.contains { $0.contains(",⌦,") }, "expected label ⌦ in \(keys)")
        XCTAssertTrue(keys.dropFirst(2).allSatisfy { $0.hasSuffix(",i1,Desk,,") }, "key rows must retain raw device key plus identity metadata: \(keys)")
    }

    func testBucketsCSVOrderedByTimestampAscending() throws {
        let container = try TestDB.container()
        let ctx = ModelContext(container)
        let d0 = day(offset: 0)
        // 乱序插入,导出必须按 timestamp 升序(分页 fetch 的 sortBy)
        ctx.insert(makeBucket(device: "usb-1", t: d0.addingTimeInterval(150), total: 3, letters: 3))
        ctx.insert(makeBucket(device: "usb-1", t: d0.addingTimeInterval(50), total: 1, letters: 1))
        ctx.insert(makeBucket(device: "usb-1", t: d0.addingTimeInterval(100), total: 2, letters: 2))
        try ctx.save()

        let base = try tempBaseURL()
        defer { try? FileManager.default.removeItem(at: base.deletingLastPathComponent()) }
        let urls = try Exporter.writeAll(
            container: container,
            range: DateInterval(start: day(offset: -1), end: day(offset: 1)),
            baseURL: base
        )
        let rows = try lines(of: urls[0]).dropFirst(2)
        XCTAssertEqual(rows.count, 3)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamps = rows.map { row -> Date in
            let field = row.split(separator: ",", maxSplits: 1)[0]
            return iso.date(from: String(field))!
        }
        XCTAssertEqual(stamps, stamps.sorted())
        XCTAssertEqual(stamps.first, d0.addingTimeInterval(50))
        XCTAssertEqual(stamps.last, d0.addingTimeInterval(150))
    }
}
