import Foundation
import SwiftData

/// CSV 导出。三个文件：buckets.csv（5 秒桶 × 类别）+ combos.csv（修饰键组合）
/// + keys.csv（按天 × 设备 × 键码计数）。每个文件以 `# schema=3` 注释行起首。
/// 隐私边界：所有输出都是聚合计数，没有任何子日时序的 per-key 字段，无法重建文本。
///
/// 无 actor 隔离:查询全走自建 `ModelContext`(container 由调用方传入),lifetime 范围会
/// 把整张桶表实体化 + 拼字符串,放后台线程跑、不卡 UI(曾经 @MainActor 同步跑)。
enum Exporter {
    static let schemaVersion = 3

    enum ExportError: Error, LocalizedError {
        case writeFailed(String)
        var errorDescription: String? {
            switch self {
            case .writeFailed(let msg): return "Failed to write CSV: \(msg)"
            }
        }
    }

    /// 导出击键桶 CSV,**流式写盘**。`range` 为 [start, end)（end exclusive）。
    /// 5s 桶是最大表——lifetime 范围一次性 fetch 全表再拼一个 String 是数百 MB 的瞬时内存
    /// 峰值,改成按 timestamp 排序分页 fetch(每页独立 ModelContext,出作用域即释放)、逐页
    /// 追加 FileHandle。CSV 字节与旧的整串版本逐字一致。offset 分页在导出期间有新桶插入时
    /// 理论上会错位一行(live 打字的 5s 桶),可接受——导出本就与实时写入并发。
    private static let bucketPageSize = 10_000

    static func writeBucketsCSV(container: ModelContainer, range: DateInterval, to url: URL, visibleLabels: Set<Date>? = nil) throws {
        let from = range.start
        let to = range.end
        let metadataContext = ModelContext(container)
        let descriptors = try TimeQueryContext.bucketDescriptors(metadataContext, from: from, to: to)
        let timeContexts = Dictionary(uniqueKeysWithValues: try metadataContext.fetch(FetchDescriptor<TimeContextRecord>()).map { ($0.contextID, $0.identifier) })
        let labels = Dictionary(uniqueKeysWithValues: try metadataContext.fetch(FetchDescriptor<StatisticalDayRecord>()).map { ($0.dayID, $0.label) })
        let dateLabel = ISO8601DateFormatter(); dateLabel.formatOptions = [.withFullDate]
        let keyboards = (try? ModelContext(container).fetch(FetchDescriptor<KeyboardRecord>())) ?? []   // 名字查不到可降级
        let nameMap = Dictionary(uniqueKeysWithValues: keyboards.map {
            ($0.deviceKey, (name: $0.displayName, transport: $0.transport))
        })
        let identityMap = try identityMetadataByDeviceKey(container: container)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw ExportError.writeFailed("cannot create \(url.lastPathComponent)")
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        func append(_ s: String) throws { try handle.write(contentsOf: Data(s.utf8)) }

        try append("# schema=\(schemaVersion)\n")
        try append("timestamp_iso8601,device_key,device_display_name,transport,total,backspaces,modifiers,letters,digits,space,other,keyboard_identity_id,keyboard_identity_name,day_id,day_label,time_context_id,time_zone,resolution_seconds,assignment_quality,end_timestamp_iso8601\n")

        for sourceDescriptor in descriptors {
        var offset = 0
        while true {
            let context = ModelContext(container)
            var descriptor = sourceDescriptor
            descriptor.fetchLimit = Self.bucketPageSize
            descriptor.fetchOffset = offset
            let page = try context.fetch(descriptor)   // 导出失败应让用户看到错误，不静默吞成空 CSV
            guard !page.isEmpty else { break }
            var chunk = ""
            chunk.reserveCapacity(page.count * 96)
            for b in page {
                if let visibleLabels, !(b.dayID.flatMap({ labels[$0] }).map({ visibleLabels.contains($0) }) ?? false) { continue }
                let kb = nameMap[b.deviceKey]
                let identity = identityMap[b.deviceKey]
                let cols: [String] = [
                    iso.string(from: b.timestamp),
                    csvEscape(b.deviceKey),
                    csvEscape(kb?.name ?? ""),
                    csvEscape(kb?.transport ?? ""),
                    String(b.total),
                    String(b.backspaces),
                    String(b.modifiers),
                    String(b.letters),
                    String(b.digits),
                    String(b.space),
                    String(b.other),
                    csvEscape(identity?.id ?? ""),
                    csvEscape(identity?.name ?? ""),
                    b.dayID?.uuidString ?? "",
                    b.dayID.flatMap { labels[$0] }.map { dateLabel.string(from: $0) } ?? "",
                    b.contextID?.uuidString ?? "",
                    csvEscape(b.contextID.flatMap { timeContexts[$0] } ?? ""),
                    b.resolutionSeconds.map { String($0) } ?? "",
                    b.assignmentQuality ?? "unknown",
                    b.bucketEnd.map { iso.string(from: $0) } ?? "",

                ]
                chunk += cols.joined(separator: ",") + "\n"
            }
            try append(chunk)
            offset += page.count
            if page.count < Self.bucketPageSize { break }
        }
        }
    }

    /// 导出修饰键组合 CSV。
    static func combosCSV(container: ModelContainer, range: DateInterval, visibleLabels: Set<Date>? = nil) throws -> String {
        let context = ModelContext(container)
        let from = range.start
        let to = range.end
        let predicate = #Predicate<ModifierComboRecord> {
            $0.day >= from && $0.day < to
        }
        let descriptor = FetchDescriptor<ModifierComboRecord>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.day, order: .forward)]
        )
        let records = try context.fetch(descriptor)   // 导出失败应抛出，不静默吞成空 CSV
        let identityMap = try identityMetadataByDeviceKey(container: container)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        iso.timeZone = TimeQueryContext.calendar(context).timeZone

        var out = "# schema=\(schemaVersion)\n"
        out += "day_iso8601,device_key,modifiers,base_key,count,keyboard_identity_id,keyboard_identity_name,day_id,legacy_day_marker_iso8601\n"
        for r in records {
            if let visibleLabels, !visibleLabels.contains(r.day) { continue }
            let identity = identityMap[r.deviceKey]
            let cols: [String] = [
                iso.string(from: r.day),
                csvEscape(r.deviceKey),
                csvEscape(r.modifiers),
                csvEscape(r.baseKey),
                String(r.count),
                csvEscape(identity?.id ?? ""),
                csvEscape(identity?.name ?? ""),
                r.dayID?.uuidString ?? "",
                r.legacyDay.map { ISO8601DateFormatter().string(from: $0) } ?? "",
            ]
            out += cols.joined(separator: ",") + "\n"
        }
        return out
    }

    /// 导出 per-key 按天计数 CSV。
    static func keysCSV(container: ModelContainer, range: DateInterval, visibleLabels: Set<Date>? = nil) throws -> String {
        let context = ModelContext(container)
        let from = range.start
        let to = range.end
        let predicate = #Predicate<KeyPressCount> {
            $0.day >= from && $0.day < to
        }
        let descriptor = FetchDescriptor<KeyPressCount>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.day, order: .forward)]
        )
        let records = try context.fetch(descriptor)   // 导出失败应抛出，不静默吞成空 CSV
        let identityMap = try identityMetadataByDeviceKey(container: container)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        iso.timeZone = TimeQueryContext.calendar(context).timeZone

        var out = "# schema=\(schemaVersion)\n"
        out += "day_iso8601,device_key,usage_page,usage_code,label,count,keyboard_identity_id,keyboard_identity_name,day_id,legacy_day_marker_iso8601\n"
        for r in records {
            if let visibleLabels, !visibleLabels.contains(r.day) { continue }
            let page = UInt32(truncatingIfNeeded: r.usagePage)
            let usage = UInt32(truncatingIfNeeded: r.usage)
            let label = HIDUsageMapper.baseKeyLabel(usagePage: page, usage: usage)
            let identity = identityMap[r.deviceKey]
            let cols: [String] = [
                iso.string(from: r.day),
                csvEscape(r.deviceKey),
                String(format: "0x%02X", r.usagePage),
                String(format: "0x%02X", r.usage),
                csvEscape(label),
                String(r.count),
                csvEscape(identity?.id ?? ""),
                csvEscape(identity?.name ?? ""),
                r.dayID?.uuidString ?? "",
                r.legacyDay.map { ISO8601DateFormatter().string(from: $0) } ?? "",
            ]
            out += cols.joined(separator: ",") + "\n"
        }
        return out
    }

    /// Stage all files on the destination volume and publish with one exclusive rename.
    /// A concurrent export or an existing folder never loses its contents.
    static func publishFolder(at destination: URL, write: (URL) throws -> Void) throws -> URL {
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".ruakey-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        try write(staging)
        var number = 1
        while true {
            let name = destination.lastPathComponent + (number == 1 ? "" : " (\(number))")
            let target = parent.appendingPathComponent(name, isDirectory: true)
            if renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            let code = errno
            guard code == EEXIST else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
            number += 1
        }
    }

    /// Export into a new folder, keeping the selected date prefix on each file.
    /// 例如 baseURL 末段 "ruakey-export-2026-05-27.csv" 会产出：
    ///   - ".../ruakey-export-2026-05-27.csv"        — buckets
    ///   - ".../ruakey-export-2026-05-27-combos.csv" — combos
    ///   - ".../ruakey-export-2026-05-27-keys.csv"   — per-key daily
    @discardableResult
    static func writeAll(container: ModelContainer, range: DateInterval, baseURL: URL, rollingDays: Int? = nil) throws -> [URL] {
        // combos / keys 是按天小表,整串生成没负担;buckets(最大表)走流式,见 writeBucketsCSV。
        let context = ModelContext(container)
        let selected = rollingDays.map { Set(TimeQueryContext.historyLabels(context, days: $0,
            endingAt: TimeQueryContext.currentDay(context)?.label ?? range.start)) }
        let exportRange: DateInterval
        if let selected, let first = selected.min(), let last = selected.max() {
            exportRange = DateInterval(start: first, end: TimeQueryContext.calendar(context).date(byAdding: .day, value: 1, to: last)!)
        } else { exportRange = range }
        let combos = try combosCSV(container: container, range: exportRange, visibleLabels: selected)
        let keys = try keysCSV(container: container, range: exportRange, visibleLabels: selected)

        let dir = baseURL.deletingLastPathComponent()
        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension.isEmpty ? "csv" : baseURL.pathExtension
        let names = ["", "-combos", "-keys"].map { stem + $0 + "." + ext }
        let folder = try publishFolder(at: dir.appendingPathComponent(stem, isDirectory: true)) { staging in
            let files = names.map { staging.appendingPathComponent($0) }
            try writeBucketsCSV(container: container, range: exportRange, to: files[0], visibleLabels: selected)
            try combos.write(to: files[1], atomically: true, encoding: .utf8)
            try keys.write(to: files[2], atomically: true, encoding: .utf8)
        }
        return names.map { folder.appendingPathComponent($0) }
    }

    private static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            let escaped = s.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return s
    }

    /// 保留各数据表的 raw device row；这里只补充该 raw key 当前所属 Identity 的导出元数据。
    private static func identityMetadataByDeviceKey(container: ModelContainer) throws -> [String: (id: String, name: String)] {
        let context = ModelContext(container)
        let namesByID = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<KeyboardIdentity>()).map {
            ($0.identityID, $0.displayName)
        })

        var metadata: [String: (id: String, name: String)] = [:]
        for member in try context.fetch(FetchDescriptor<KeyboardIdentityMember>()) {
            guard let name = namesByID[member.identityID] else { continue }
            metadata[member.deviceKey] = (id: member.identityID, name: name)
        }
        return metadata
    }
}
