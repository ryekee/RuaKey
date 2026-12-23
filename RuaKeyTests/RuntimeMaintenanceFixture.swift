import Foundation
import SwiftData
@testable import RuaKey

/// Fixed GMT ledger days keep maintenance tests independent of wall-clock date and timezone.
struct RuntimeMaintenanceFixture {
    let container: ModelContainer
    let context: ModelContext
    let writer: RuntimeStoreWriter
    let historical: DayAssignment
    let current: DayAssignment

    var day: Date { historical.label.labelDate }
    var nextDay: Date { day.addingTimeInterval(86400) }

    init(currentSequence: Int64 = 200) throws {
        container = try TestDB.container()
        context = ModelContext(container)
        let zone = TimeContext(timeZoneIdentifier: "GMT")
        let first = LocalDay(year: 2025, month: 1, day: 1)
        historical = DayAssignment(dayID: UUID(), sequence: 0, label: first, context: zone)
        let currentDate = first.labelDate.addingTimeInterval(Double(currentSequence) * 86400)
        current = DayAssignment(dayID: UUID(), sequence: currentSequence,
                                label: zone.localDay(at: currentDate), context: zone)
        context.insert(TimeContextRecord(zone))
        context.insert(StatisticalDayRecord(change: .init(assignment: historical,
            openedAt: first.labelDate, endedAt: first.labelDate.addingTimeInterval(86400), continuity: .confirmed)))
        context.insert(StatisticalDayRecord(change: .init(assignment: current,
            openedAt: currentDate, endedAt: nil, continuity: .confirmed)))
        let epoch = TimeEpochState()
        epoch.trackerData = try JSONEncoder().encode(DayTrackerState(current: current,
            openedAt: currentDate, lastObservedAt: currentDate, continuity: .confirmed))
        context.insert(epoch)
        try context.save()
        writer = RuntimeStoreWriter(modelContainer: container)
    }

    func insert<T: TimeSourceModel>(_ row: T, at timestamp: Date, assignment: DayAssignment? = nil) {
        let assignment = assignment ?? historical
        row.dayID = assignment.dayID
        row.daySequence = assignment.sequence
        row.contextID = assignment.context.id
        row.resolutionSeconds = 5
        row.bucketEnd = timestamp.addingTimeInterval(5)
        row.assignmentQuality = "confirmed"
        context.insert(row)
    }

    func maintain() async throws {
        try await writer.maintainTime(modeDayLimit: 1, compactDayLimit: 1)
    }
}
