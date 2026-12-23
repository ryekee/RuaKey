import Foundation
import SwiftData

/// Called only by the startup migration context or the single runtime writer.
enum StatisticalDayStore {
    enum StoreError: Error { case migrationIncomplete, missingContext }

    static func restore(at date: Date, timeContext: TimeContext, context: ModelContext) throws -> DayTrackerState {
        guard try context.fetch(FetchDescriptor<TimeMigrationState>()).first?.isComplete == true else {
            throw StoreError.migrationIncomplete
        }
        let epoch = try epochState(context: context)
        if let data = epoch.trackerData {
            return try JSONDecoder().decode(DayTrackerState.self, from: data)
        }
        var descriptor = FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])
        descriptor.fetchLimit = 1
        let state: DayTrackerState
        if let last = try context.fetch(descriptor).first {
            let ctxID = last.contextID
            guard let oldContext = try context.fetch(FetchDescriptor<TimeContextRecord>(predicate: #Predicate { $0.contextID == ctxID })).first else {
                throw StoreError.missingContext
            }
            let frozen = oldContext.value
            let label = TimeContext(timeZoneIdentifier: "GMT").localDay(at: last.label)
            state = DayTrackerState(current: DayAssignment(dayID: last.dayID, sequence: last.sequence,
                                                           label: label, context: frozen),
                                    openedAt: last.openedAt, lastObservedAt: last.openedAt,
                                    continuity: .legacyBaseline)
            last.endedAt = nil
        } else {
            state = .initial(at: date, context: timeContext)
            try register(timeContext, observedAt: date, context: context)
            try upsert(change: .init(assignment: state.current, openedAt: date, endedAt: nil,
                                    continuity: .confirmed), context: context)
        }
        epoch.trackerData = try JSONEncoder().encode(state)
        try context.save()
        return state
    }

    static func epochState(context: ModelContext) throws -> TimeEpochState {
        if let value = try context.fetch(FetchDescriptor<TimeEpochState>()).first { return value }
        let value = TimeEpochState(); context.insert(value); return value
    }

    static func upsert(change: StatisticalDayChange, context: ModelContext) throws {
        let id = change.assignment.dayID
        if let row = try context.fetch(FetchDescriptor<StatisticalDayRecord>(predicate: #Predicate { $0.dayID == id })).first {
            row.endedAt = change.endedAt
            row.contextID = change.assignment.context.id
            row.continuity = change.continuity.rawValue
        } else { context.insert(StatisticalDayRecord(change: change)) }
        try register(change.assignment.context, context: context)
    }

    static func register(_ value: TimeContext, observedAt: Date? = nil, context: ModelContext) throws {
        let id = value.id
        if let row = try context.fetch(FetchDescriptor<TimeContextRecord>(predicate: #Predicate { $0.contextID == id })).first {
            if row.observedAt == nil, let observedAt { row.observedAt = observedAt }
        } else {
            let row = TimeContextRecord(value); row.observedAt = observedAt; context.insert(row)
        }
    }

    static func commit(_ advance: DayAdvance, context: ModelContext) throws {
        for change in advance.closedDays { try upsert(change: change, context: context) }
        for change in advance.openedDays { try upsert(change: change, context: context) }
        try upsert(change: .init(assignment: advance.assignment, openedAt: advance.state.openedAt,
                                endedAt: nil, continuity: advance.continuity), context: context)
        try epochState(context: context).trackerData = JSONEncoder().encode(advance.state)
    }

    static func markCoverage(dayID: UUID, source: String, status: String, context: ModelContext) throws {
        let identity = dayID.uuidString + "|" + source
        if let row = try context.fetch(FetchDescriptor<DayCoverageRecord>(predicate: #Predicate { $0.identity == identity })).first {
            if row.status != "coverageGap" { row.status = status }
        } else { context.insert(DayCoverageRecord(dayID: dayID, source: source, status: status)) }
    }
}
