import Foundation
import SwiftData

struct MigrationProgress: Codable, Sendable {
    let phase: String
    let lastSourceKey: String?
    let isComplete: Bool
}

/// Semantic migration changes identities only; original labels/counts remain available.
/// Call repeatedly behind the startup gate, with all producers stopped.
enum LegacyTimeMigration {
    static func runBatch(context: ModelContext, baseline: TimeContext, limit: Int) throws -> MigrationProgress {
        precondition(limit > 0)
        context.autosaveEnabled = false
        do {
            let state: TimeMigrationState
            if let existing = try context.fetch(FetchDescriptor<TimeMigrationState>()).first {
                state = existing
            } else {
                state = TimeMigrationState(baseline: baseline)
                context.insert(state)
                context.insert(TimeContextRecord(baseline))
            }
            if state.isComplete { return .init(phase: "complete", lastSourceKey: nil, isComplete: true) }
            if state.totalRows == nil {
                var total = 0
                func add<T: PersistentModel>(_ type: T.Type) throws { total += try context.fetchCount(FetchDescriptor<T>()) }
                try add(DailySummary.self); try add(DeviceDailySummary.self); try add(AppDailySummary.self)
                try add(MouseDailySummary.self); try add(DailyModeSummary.self); try add(ModifierComboRecord.self)
                try add(KeyPressCount.self); try add(ActivityBucket.self); try add(MouseClickCell.self)
                try add(KeystrokeBucket.self); try add(MouseBucket.self); try add(AppKeystrokeBucket.self); try add(AppForegroundBucket.self)
                state.totalRows = total
            }
            let frozen = TimeContext(id: state.baselineContextID, timeZoneIdentifier: state.baselineIdentifier)
            var remaining = limit
            if state.phase == 0 {
                let prepared = try prepareDays(context: context, baseline: frozen, limit: remaining)
                remaining -= prepared.count
                if prepared.complete { state.phase = 1 }
                else {
                    try context.save()
                    return .init(phase: "days", lastSourceKey: nil, isComplete: false)
                }
            }
            let days = try context.fetch(FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence)]))
            let byLabel = Dictionary(uniqueKeysWithValues: days.map { ($0.label, $0) })
            let markerRows = try context.fetch(FetchDescriptor<DailySummary>(sortBy: [SortDescriptor(\.day)]))
            let markers = markerRows.map { ($0.legacyDay ?? $0.day, byLabel[$0.dayID == nil ? frozen.localDay(at: $0.day).labelDate : $0.day]) }.sorted { $0.0 < $1.0 }
            while remaining > 0 && state.phase <= 13 {
                var count = 0
                switch state.phase {
                case 1:
                    var descriptor = FetchDescriptor<DailySummary>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 2:
                    var descriptor = FetchDescriptor<DeviceDailySummary>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 3:
                    var descriptor = FetchDescriptor<AppDailySummary>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 4:
                    var descriptor = FetchDescriptor<MouseDailySummary>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 5:
                    var descriptor = FetchDescriptor<DailyModeSummary>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 6:
                    var descriptor = FetchDescriptor<ModifierComboRecord>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 7:
                    var descriptor = FetchDescriptor<KeyPressCount>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 8:
                    var descriptor = FetchDescriptor<ActivityBucket>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 9:
                    var descriptor = FetchDescriptor<MouseClickCell>(predicate: #Predicate { $0.dayID == nil }, sortBy: [SortDescriptor(\.day)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        guard let day = byLabel[frozen.localDay(at: row.day).labelDate] else { throw MigrationError.missingDay }
                        row.dayID = day.dayID; row.daySequence = day.sequence
                        row.legacyDay = row.day; row.day = day.label
                    }
                    count = rows.count
                case 10:
                    var descriptor = FetchDescriptor<KeystrokeBucket>(predicate: #Predicate { $0.assignmentQuality == nil }, sortBy: [SortDescriptor(\.timestamp)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        let coarse = row.activeSlots > 1 || row.timestamp < frozen.calendar.date(byAdding: .day, value: -90, to: frozen.calendar.startOfDay(for: Date()))!
                        row.resolutionSeconds = coarse ? 3600 : 5
                        row.bucketEnd = row.timestamp.addingTimeInterval(coarse ? 3600 : 5)
                        row.contextID = frozen.id
                        if let index = markers.lastIndex(where: { $0.0 <= row.timestamp }), let day = markers[index].1 {
                            let end = index + 1 < markers.count ? markers[index + 1].0 : frozen.calendar.date(byAdding: .day, value: 1, to: markers[index].0)!
                            if row.bucketEnd! <= end {
                                row.dayID = day.dayID; row.daySequence = day.sequence
                                row.assignmentQuality = "legacyCandidate"
                            } else { row.assignmentQuality = "legacyUnassigned" }
                        } else { row.assignmentQuality = "legacyUnassigned" }
                    }
                    count = rows.count
                case 11:
                    var descriptor = FetchDescriptor<MouseBucket>(predicate: #Predicate { $0.assignmentQuality == nil }, sortBy: [SortDescriptor(\.timestamp)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        let coarse = row.timestamp < frozen.calendar.date(byAdding: .day, value: -90, to: frozen.calendar.startOfDay(for: Date()))!
                        row.resolutionSeconds = coarse ? 3600 : 5
                        row.bucketEnd = row.timestamp.addingTimeInterval(coarse ? 3600 : 5)
                        row.contextID = frozen.id
                        if let index = markers.lastIndex(where: { $0.0 <= row.timestamp }), let day = markers[index].1 {
                            let end = index + 1 < markers.count ? markers[index + 1].0 : frozen.calendar.date(byAdding: .day, value: 1, to: markers[index].0)!
                            if row.bucketEnd! <= end {
                                row.dayID = day.dayID; row.daySequence = day.sequence
                                row.assignmentQuality = "legacyCandidate"
                            } else { row.assignmentQuality = "legacyUnassigned" }
                        } else { row.assignmentQuality = "legacyUnassigned" }
                    }
                    count = rows.count
                case 12:
                    var descriptor = FetchDescriptor<AppKeystrokeBucket>(predicate: #Predicate { $0.assignmentQuality == nil }, sortBy: [SortDescriptor(\.timestamp)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        let coarse = row.timestamp < frozen.calendar.date(byAdding: .day, value: -90, to: frozen.calendar.startOfDay(for: Date()))!
                        row.resolutionSeconds = coarse ? 3600 : 5
                        row.bucketEnd = row.timestamp.addingTimeInterval(coarse ? 3600 : 5)
                        row.contextID = frozen.id
                        if let index = markers.lastIndex(where: { $0.0 <= row.timestamp }), let day = markers[index].1 {
                            let end = index + 1 < markers.count ? markers[index + 1].0 : frozen.calendar.date(byAdding: .day, value: 1, to: markers[index].0)!
                            if row.bucketEnd! <= end {
                                row.dayID = day.dayID; row.daySequence = day.sequence
                                row.assignmentQuality = "legacyCandidate"
                            } else { row.assignmentQuality = "legacyUnassigned" }
                        } else { row.assignmentQuality = "legacyUnassigned" }
                    }
                    count = rows.count
                case 13:
                    var descriptor = FetchDescriptor<AppForegroundBucket>(predicate: #Predicate { $0.assignmentQuality == nil }, sortBy: [SortDescriptor(\.timestamp)])
                    descriptor.fetchLimit = remaining
                    let rows = try context.fetch(descriptor)
                    for row in rows {
                        let coarse = row.timestamp < frozen.calendar.date(byAdding: .day, value: -90, to: frozen.calendar.startOfDay(for: Date()))!
                        row.resolutionSeconds = coarse ? 3600 : 5
                        row.bucketEnd = row.timestamp.addingTimeInterval(coarse ? 3600 : 5)
                        row.contextID = frozen.id
                        if let index = markers.lastIndex(where: { $0.0 <= row.timestamp }), let day = markers[index].1 {
                            let end = index + 1 < markers.count ? markers[index + 1].0 : frozen.calendar.date(byAdding: .day, value: 1, to: markers[index].0)!
                            if row.bucketEnd! <= end {
                                row.dayID = day.dayID; row.daySequence = day.sequence
                                row.assignmentQuality = "legacyCandidate"
                            } else { row.assignmentQuality = "legacyUnassigned" }
                        } else { row.assignmentQuality = "legacyUnassigned" }
                    }
                    count = rows.count
                default: break
                }
                remaining -= count
                state.processedRows += count
                // An empty fetch proves this phase complete; a full batch resumes on next call.
                if count == 0 { state.phase += 1 }
            }
            if state.phase > 13 {
                var requests: [CoverageRequest]
                if let saved = state.coveragePlanData { requests = try JSONDecoder().decode([CoverageRequest].self, from: saved) }
                else { requests = try reconcileCoverage(context: context) }
                let chunk = Array(requests.prefix(max(0, remaining)))
                for request in chunk {
                    try StatisticalDayStore.markCoverage(dayID: request.dayID, source: request.source, status: "legacyUnresolved", context: context)
                }
                requests.removeFirst(chunk.count)
                state.coveragePlanData = try JSONEncoder().encode(requests)
                state.isComplete = requests.isEmpty
            }
            try context.save()
            return .init(phase: state.isComplete ? "complete" : "table-\(state.phase)",
                         lastSourceKey: nil, isComplete: state.isComplete)
        } catch {
            context.rollback()
            throw error
        }
    }

    enum MigrationError: Error { case missingDay }

    private static func prepareDays(context: ModelContext, baseline: TimeContext, limit: Int) throws -> (count: Int, complete: Bool) {
        var labels = Set<Date>()
        var descriptorDailySummary = FetchDescriptor<DailySummary>()
        descriptorDailySummary.propertiesToFetch = [\.day]
        try context.enumerate(descriptorDailySummary, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorDeviceDailySummary = FetchDescriptor<DeviceDailySummary>()
        descriptorDeviceDailySummary.propertiesToFetch = [\.day]
        try context.enumerate(descriptorDeviceDailySummary, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorAppDailySummary = FetchDescriptor<AppDailySummary>()
        descriptorAppDailySummary.propertiesToFetch = [\.day]
        try context.enumerate(descriptorAppDailySummary, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorMouseDailySummary = FetchDescriptor<MouseDailySummary>()
        descriptorMouseDailySummary.propertiesToFetch = [\.day]
        try context.enumerate(descriptorMouseDailySummary, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorDailyModeSummary = FetchDescriptor<DailyModeSummary>()
        descriptorDailyModeSummary.propertiesToFetch = [\.day]
        try context.enumerate(descriptorDailyModeSummary, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorModifierComboRecord = FetchDescriptor<ModifierComboRecord>()
        descriptorModifierComboRecord.propertiesToFetch = [\.day]
        try context.enumerate(descriptorModifierComboRecord, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorKeyPressCount = FetchDescriptor<KeyPressCount>()
        descriptorKeyPressCount.propertiesToFetch = [\.day]
        try context.enumerate(descriptorKeyPressCount, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorActivityBucket = FetchDescriptor<ActivityBucket>()
        descriptorActivityBucket.propertiesToFetch = [\.day]
        try context.enumerate(descriptorActivityBucket, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        var descriptorMouseClickCell = FetchDescriptor<MouseClickCell>()
        descriptorMouseClickCell.propertiesToFetch = [\.day]
        try context.enumerate(descriptorMouseClickCell, batchSize: 2000) { row in labels.insert(baseline.localDay(at: row.day).labelDate) }
        // Include real baseline calendar gaps, never infer old travel from missing dates.
        guard let first = labels.min(), let last = labels.max() else { return (0, true) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var descriptor = FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])
        descriptor.fetchLimit = 1
        let previous = try context.fetch(descriptor).first
        var label = previous.map { calendar.date(byAdding: .day, value: 1, to: $0.label)! } ?? first
        var sequence = previous.map { $0.sequence + 1 } ?? 0
        var count = 0
        while label <= last && count < limit {
            let components = calendar.dateComponents([.year, .month, .day], from: label)
            let local = LocalDay(year: components.year!, month: components.month!, day: components.day!)
            let start = baseline.calendar.date(from: DateComponents(year: local.year, month: local.month, day: local.day))!
            let end = baseline.calendar.date(byAdding: .day, value: 1, to: start)!
            let assignment = DayAssignment(dayID: UUID(), sequence: sequence, label: local, context: baseline)
            context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: start,
                                                              endedAt: end, continuity: .legacyBaseline)))
            label = calendar.date(byAdding: .day, value: 1, to: label)!
            sequence += 1; count += 1
        }
        return (count, label > last)
    }

    private struct CoverageRequest: Codable, Hashable { let dayID: UUID; let source: String }
    private static func reconcileCoverage(context: ModelContext) throws -> [CoverageRequest] {
        var requests = Set<CoverageRequest>()
        let summaries = try context.fetch(FetchDescriptor<DailySummary>())
        var daily: [UUID: Int] = [:]
        for row in summaries { if let id = row.dayID { daily[id, default: 0] += row.total } }
        var source: [UUID: Int] = [:]
        try context.enumerate(FetchDescriptor<KeystrokeBucket>(), batchSize: 2000) { row in
            if let id = row.dayID { source[id, default: 0] += row.total }
        }
        for (id, total) in daily where source[id, default: 0] != total {
            requests.insert(CoverageRequest(dayID: id, source: "keyboard"))
        }
        var mouseDaily: [UUID: [Int]] = [:], mouseSource: [UUID: [Int]] = [:]
        for row in try context.fetch(FetchDescriptor<MouseDailySummary>()) {
            guard let id = row.dayID else { continue }
            var totals = mouseDaily[id] ?? [0, 0, 0, 0]
            totals[0] += row.leftClicks; totals[1] += row.rightClicks; totals[2] += row.middleClicks; totals[3] += row.scrollLines
            mouseDaily[id] = totals
        }
        try context.enumerate(FetchDescriptor<MouseBucket>(), batchSize: 2000) { row in
            guard let id = row.dayID else { return }
            var totals = mouseSource[id] ?? [0, 0, 0, 0]
            totals[0] += row.leftClicks; totals[1] += row.rightClicks; totals[2] += row.middleClicks; totals[3] += row.scrollLines
            mouseSource[id] = totals
        }
        for (id, totals) in mouseDaily where (mouseSource[id] ?? [0, 0, 0, 0]) != totals {
            requests.insert(CoverageRequest(dayID: id, source: "mouse"))
        }
        struct AppDay: Hashable { let id: UUID; let bundleID: String }
        var appDaily: [AppDay: [Int]] = [:], appSource: [AppDay: [Int]] = [:]
        for row in try context.fetch(FetchDescriptor<AppDailySummary>()) {
            guard let id = row.dayID else { continue }
            let key = AppDay(id: id, bundleID: row.bundleID)
            var totals = appDaily[key] ?? [0, 0, 0]
            totals[0] += row.keystrokes; totals[1] += row.leftClicks; totals[2] += row.foregroundSeconds
            appDaily[key] = totals
        }
        try context.enumerate(FetchDescriptor<AppKeystrokeBucket>(), batchSize: 2000) { row in
            guard let id = row.dayID else { return }
            let key = AppDay(id: id, bundleID: row.bundleID)
            var totals = appSource[key] ?? [0, 0, 0]
            totals[0] += row.keystrokes; totals[1] += row.leftClicks; appSource[key] = totals
        }
        try context.enumerate(FetchDescriptor<AppForegroundBucket>(), batchSize: 2000) { row in
            guard let id = row.dayID else { return }
            let key = AppDay(id: id, bundleID: row.bundleID)
            var totals = appSource[key] ?? [0, 0, 0]
            totals[2] += row.seconds; appSource[key] = totals
        }
        for (key, totals) in appDaily {
            let sources = appSource[key] ?? [0, 0, 0]
            if Array(sources.prefix(2)) != Array(totals.prefix(2)) {
                requests.insert(CoverageRequest(dayID: key.id, source: "apps"))
            }
            if sources[2] != totals[2] {
                requests.insert(CoverageRequest(dayID: key.id, source: "foreground"))
            }
        }
        return requests.sorted { ($0.dayID.uuidString, $0.source) < ($1.dayID.uuidString, $1.source) }
    }
}
