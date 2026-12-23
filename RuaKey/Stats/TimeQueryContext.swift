import Foundation
import SwiftData

/// Labels use UTC only as a carrier. Source timestamps remain absolute instants.
enum TimeQueryContext {
    static var labelCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    static func hasLedger(_ context: ModelContext) -> Bool {
        var query = FetchDescriptor<StatisticalDayRecord>(); query.fetchLimit = 1
        return !((try? context.fetch(query)) ?? []).isEmpty
    }
    static func calendar(_ context: ModelContext) -> Calendar {
        hasLedger(context) ? labelCalendar : Calendar.current
    }
    static func currentDay(_ context: ModelContext) -> StatisticalDayRecord? {
        if let data = (try? context.fetch(FetchDescriptor<TimeEpochState>()))?.first?.trackerData,
           let state = try? JSONDecoder().decode(DayTrackerState.self, from: data) {
            let id = state.current.dayID
            return (try? context.fetch(FetchDescriptor<StatisticalDayRecord>(predicate: #Predicate { $0.dayID == id })))?.first
        }
        var query = FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])
        query.fetchLimit = 1
        return (try? context.fetch(query))?.first
    }
    static func label(_ date: Date, context: ModelContext) -> Date {
        guard hasLedger(context) else { return Calendar.current.startOfDay(for: date) }
        if date == labelCalendar.startOfDay(for: date) { return date }
        let days = (try? context.fetch(FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence, order: .reverse)]))) ?? []
        if let day = days.first(where: { $0.openedAt <= date && ($0.endedAt == nil || date < $0.endedAt!) }) { return day.label }
        if let migration = (try? context.fetch(FetchDescriptor<TimeMigrationState>()))?.first {
            return TimeContext(timeZoneIdentifier: migration.baselineIdentifier).localDay(at: date).labelDate
        }
        return labelCalendar.startOfDay(for: date)
    }
    static func instantLabel(_ instant: Date, context: ModelContext) -> Date {
        guard hasLedger(context) else { return Calendar.current.startOfDay(for: instant) }
        let rows = (try? context.fetch(FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence, order: .reverse)]))) ?? []
        if let day = rows.first(where: { $0.openedAt <= instant && ($0.endedAt == nil || instant < $0.endedAt!) }) { return day.label }
        let clock = CapturedClock.read(context)
        let parts = clock.calendar(at: instant).dateComponents([.year, .month, .day], from: instant)
        return LocalDay(year: parts.year!, month: parts.month!, day: parts.day!).labelDate
    }
    static func capturedCalendars(_ context: ModelContext) -> [UUID: Calendar] {
        Dictionary(uniqueKeysWithValues: ((try? context.fetch(FetchDescriptor<TimeContextRecord>())) ?? []).map { ($0.contextID, $0.value.calendar) })
    }
    static func bucketDescriptors(_ context: ModelContext, from: Date, to: Date) throws -> [FetchDescriptor<KeystrokeBucket>] {
        var probe = FetchDescriptor<StatisticalDayRecord>(); probe.fetchLimit = 1
        guard !(try context.fetch(probe)).isEmpty else {
            return [FetchDescriptor(predicate: #Predicate { $0.timestamp >= from && $0.timestamp < to }, sortBy: [SortDescriptor(\.timestamp)])]
        }
        let ledger = try context.fetch(FetchDescriptor<StatisticalDayRecord>(predicate: #Predicate { $0.label >= from && $0.label < to }, sortBy: [SortDescriptor(\.sequence)]))
        // One sorted query preserves UTC order across rollback epochs and legacy
        // unassigned rows; concatenating sequence ranges can reorder the export.
        if from == .distantPast && to == .distantFuture {
            return [FetchDescriptor(sortBy: [SortDescriptor(\KeystrokeBucket.timestamp)])]
        }
        let sequences: [Int64?] = ledger.map { $0.sequence }
        return [FetchDescriptor(predicate: #Predicate { sequences.contains($0.daySequence) },
                                sortBy: [SortDescriptor(\.timestamp)])]
    }

    static func historyLabels(_ context: ModelContext, days count: Int, endingAt: Date, calendarGrid: Bool = false) -> [Date] {
        guard count > 0 else { return [] }
        let anchorLabel = label(endingAt, context: context)
        if !calendarGrid, hasLedger(context) {
            let ledger = (try? context.fetch(FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence)]))) ?? []
            // Select by latest occurrence, then emit by first occurrence. Both
            // orders matter when travel produces several ledger days with one label.
            let labels = ledger.map(\.label)
            var seen = Set<Date>()
            var selected = Set<Date>()
            var reachedAnchor = false
            for label in labels.reversed() where seen.insert(label).inserted {
                if label == anchorLabel { reachedAnchor = true }
                if reachedAnchor {
                    selected.insert(label)
                    if selected.count == count { break }
                }
            }
            return labels.filter { selected.remove($0) != nil }
        }
        let calendar = calendar(context)
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0 - count + 1, to: anchorLabel) }
    }

    static func ranges(_ context: ModelContext, from: Date, to: Date) -> [ClosedRange<Int64>]? {
        guard hasLedger(context) else { return nil }
        let days = (try? context.fetch(FetchDescriptor<StatisticalDayRecord>(predicate: #Predicate { $0.label >= from && $0.label < to }, sortBy: [SortDescriptor(\.sequence)]))) ?? []
        var result: [ClosedRange<Int64>] = []
        for day in days {
            if let last = result.last, last.upperBound + 1 == day.sequence { result[result.count - 1] = last.lowerBound...day.sequence }
            else { result.append(day.sequence...day.sequence) }
        }
        return result
    }
}

extension TimeQueryContext {
    static func rows(_ type: KeystrokeBucket.Type, context: ModelContext, from: Date, to: Date) -> [KeystrokeBucket] {
        guard let ranges = ranges(context, from: from, to: to) else {
            return (try? context.fetch(FetchDescriptor<KeystrokeBucket>(predicate: #Predicate { $0.timestamp >= from && $0.timestamp < to }))) ?? []
        }
        var rows: [KeystrokeBucket] = []
        for range in ranges {
            let sequences: [Int64?] = range.map { $0 }
            rows += (try? context.fetch(FetchDescriptor<KeystrokeBucket>(predicate: #Predicate { sequences.contains($0.daySequence) }))) ?? []
        }
        if from == .distantPast && to == .distantFuture {
            rows += (try? context.fetch(FetchDescriptor<KeystrokeBucket>(predicate: #Predicate { $0.dayID == nil }))) ?? []
        }
        return rows.sorted { $0.timestamp < $1.timestamp }
    }
    static func rows(_ type: MouseBucket.Type, context: ModelContext, from: Date, to: Date) -> [MouseBucket] {
        guard let ranges = ranges(context, from: from, to: to) else {
            return (try? context.fetch(FetchDescriptor<MouseBucket>(predicate: #Predicate { $0.timestamp >= from && $0.timestamp < to }))) ?? []
        }
        var rows: [MouseBucket] = []
        for range in ranges {
            let sequences: [Int64?] = range.map { $0 }
            rows += (try? context.fetch(FetchDescriptor<MouseBucket>(predicate: #Predicate { sequences.contains($0.daySequence) }))) ?? []
        }
        if from == .distantPast && to == .distantFuture {
            rows += (try? context.fetch(FetchDescriptor<MouseBucket>(predicate: #Predicate { $0.dayID == nil }))) ?? []
        }
        return rows.sorted { $0.timestamp < $1.timestamp }
    }
    static func rows(_ type: AppKeystrokeBucket.Type, context: ModelContext, from: Date, to: Date) -> [AppKeystrokeBucket] {
        guard let ranges = ranges(context, from: from, to: to) else {
            return (try? context.fetch(FetchDescriptor<AppKeystrokeBucket>(predicate: #Predicate { $0.timestamp >= from && $0.timestamp < to }))) ?? []
        }
        var rows: [AppKeystrokeBucket] = []
        for range in ranges {
            let sequences: [Int64?] = range.map { $0 }
            rows += (try? context.fetch(FetchDescriptor<AppKeystrokeBucket>(predicate: #Predicate { sequences.contains($0.daySequence) }))) ?? []
        }
        if from == .distantPast && to == .distantFuture {
            rows += (try? context.fetch(FetchDescriptor<AppKeystrokeBucket>(predicate: #Predicate { $0.dayID == nil }))) ?? []
        }
        return rows.sorted { $0.timestamp < $1.timestamp }
    }
    static func rows(_ type: AppForegroundBucket.Type, context: ModelContext, from: Date, to: Date) -> [AppForegroundBucket] {
        guard let ranges = ranges(context, from: from, to: to) else {
            return (try? context.fetch(FetchDescriptor<AppForegroundBucket>(predicate: #Predicate { $0.timestamp >= from && $0.timestamp < to }))) ?? []
        }
        var rows: [AppForegroundBucket] = []
        for range in ranges {
            let sequences: [Int64?] = range.map { $0 }
            rows += (try? context.fetch(FetchDescriptor<AppForegroundBucket>(predicate: #Predicate { sequences.contains($0.daySequence) }))) ?? []
        }
        if from == .distantPast && to == .distantFuture {
            rows += (try? context.fetch(FetchDescriptor<AppForegroundBucket>(predicate: #Predicate { $0.dayID == nil }))) ?? []
        }
        return rows.sorted { $0.timestamp < $1.timestamp }
    }
}
