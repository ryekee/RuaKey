import Foundation
import SwiftData

struct StatisticalWindow: Sendable {
    let sequenceRanges: [ClosedRange<Int64>]
    let visibleDayIDs: [UUID]
    let contextVersion: Int
}
struct ActiveDayResult: Sendable {
    let totalActiveDays: Int
    let confirmedStreak: Int
    let hasUnknownPredecessor: Bool
    let hasCoverageGap: Bool
    var confirmedStart: Date? = nil
}
enum StatisticalDayQueries {
    private static func ledger(_ context: ModelContext) throws -> [StatisticalDayRecord] {
        try context.fetch(FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence)]))
    }

    static func activity(context: ModelContext, currentDayID: UUID, threshold: Int = 100) throws -> ActiveDayResult {
        let days = try ledger(context)
        let summaries = try context.fetch(FetchDescriptor<DailySummary>())
        var counts: [UUID: Int] = [:]
        for row in summaries { if let id = row.dayID { counts[id, default: 0] += row.total } }
        var visibleCounts: [Date: Int] = [:]
        for day in days { visibleCounts[day.label, default: 0] += counts[day.dayID, default: 0] }
        let total = visibleCounts.values.filter { $0 >= threshold }.count
        let coverage = try context.fetch(FetchDescriptor<DayCoverageRecord>())
        let gaps = Set(coverage.filter {
            ($0.source == "events" || $0.source == "keyboard") && $0.status == "coverageGap"
        }.map(\.dayID))
        guard let current = days.firstIndex(where: { $0.dayID == currentDayID }) else {
            return .init(totalActiveDays: total, confirmedStreak: 0, hasUnknownPredecessor: true, hasCoverageGap: false)
        }
        var streak = 0
        var start: Date?
        var unknown = false
        var gap = false
        // Continuity belongs to the edge entering this ledger day. Count the day before
        // stopping at an unknown edge; visible-label merging never changes these edges.
        for day in days[...current].reversed() {
            unknown = unknown || day.continuity == DayContinuity.unknown.rawValue
            gap = gap || gaps.contains(day.dayID)
            guard counts[day.dayID, default: 0] >= threshold else { break }
            streak += 1; start = day.label
            if day.continuity == DayContinuity.unknown.rawValue { break }
        }
        return .init(totalActiveDays: total, confirmedStreak: streak,
                     hasUnknownPredecessor: unknown, hasCoverageGap: gap, confirmedStart: start)
    }

    static func window(context: ModelContext, anchorDayID: UUID, range: ViewRange) throws -> StatisticalWindow {
        let days = try ledger(context)
        guard let anchor = days.first(where: { $0.dayID == anchorDayID }) else { return makeWindow([]) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 1
        let start: Date
        let end: Date
        switch range {
        case .day:
            start = anchor.label; end = calendar.date(byAdding: .day, value: 1, to: start)!
        case .week, .biweek:
            let week = calendar.dateInterval(of: .weekOfYear, for: anchor.label)!.start
            start = range == .biweek ? calendar.date(byAdding: .day, value: -7, to: week)! : week
            end = calendar.date(byAdding: .day, value: 7, to: week)!
        case .month:
            let interval = calendar.dateInterval(of: .month, for: anchor.label)!
            start = interval.start; end = interval.end
        case .all:
            return makeWindow(days)
        }
        return makeWindow(days.filter { $0.label >= start && $0.label < end })
    }

    static func recentWindow(context: ModelContext, anchorDayID: UUID, count: Int) throws -> StatisticalWindow {
        let days = try ledger(context)
        guard count > 0, let anchor = days.first(where: { $0.dayID == anchorDayID }) else { return makeWindow([]) }
        let groups = Dictionary(grouping: days, by: \.label)
        // A repeated current label is recent at its latest appearance, while its stable
        // visible selection ID remains the first member's ID.
        let anchorSequence = groups[anchor.label]!.map(\.sequence).max()!
        let labels = groups.compactMap { label, members -> (Date, Int64)? in
            guard let latest = members.map(\.sequence).max(), latest <= anchorSequence else { return nil }
            return (label, latest)
        }.sorted { $0.1 > $1.1 }.prefix(count).map { $0.0 }
        let selected = Set(labels)
        return makeWindow(days.filter { selected.contains($0.label) })
    }

    private static func makeWindow(_ days: [StatisticalDayRecord]) -> StatisticalWindow {
        var ranges: [ClosedRange<Int64>] = []
        var visible: [UUID] = []
        var labels: Set<Date> = []
        for day in days {
            if labels.insert(day.label).inserted { visible.append(day.dayID) }
            if let last = ranges.last, last.upperBound + 1 == day.sequence {
                ranges[ranges.count - 1] = last.lowerBound...day.sequence
            } else { ranges.append(day.sequence...day.sequence) }
        }
        return .init(sequenceRanges: ranges, visibleDayIDs: visible, contextVersion: 1)
    }
}
