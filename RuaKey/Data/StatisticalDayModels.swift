import Foundation
import SwiftData

@Model
final class StatisticalDayRecord {
    @Attribute(.unique) var dayID: UUID
    #Index<StatisticalDayRecord>([\.sequence], [\.label])
    var sequence: Int64
    var label: Date // Gregorian UTC date label, NOT an activity timestamp.
    var openedAt: Date
    var endedAt: Date?
    var continuity: String
    var contextID: UUID
    init(change: StatisticalDayChange) {
        dayID = change.assignment.dayID; sequence = change.assignment.sequence
        label = change.assignment.label.labelDate; openedAt = change.openedAt
        endedAt = change.endedAt; continuity = change.continuity.rawValue
        contextID = change.assignment.context.id
    }
}

@Model
final class DayCoverageRecord {
    @Attribute(.unique) var identity: String
    #Index<DayCoverageRecord>([\.dayID])
    var dayID: UUID
    var source: String
    var status: String
    init(dayID: UUID, source: String, status: String) {
        self.dayID = dayID; self.source = source; self.status = status
        identity = dayID.uuidString + "|" + source
    }
}

@Model
final class TimeContextRecord {
    @Attribute(.unique) var contextID: UUID
    var identifier: String
    var rulesVersion: Int
    var observedAt: Date?
    init(_ value: TimeContext) {
        contextID = value.id; identifier = value.timeZoneIdentifier; rulesVersion = value.rulesVersion
    }
    var value: TimeContext { TimeContext(id: contextID, timeZoneIdentifier: identifier, rulesVersion: rulesVersion) }
}

@Model
final class TimeMigrationState {
    @Attribute(.unique) var identity: String = "timezone-v3"
    var baselineIdentifier: String
    var baselineContextID: UUID
    var phase: Int = 0
    var coveragePlanData: Data?
    var processedRows: Int = 0
    var totalRows: Int?
    var isComplete: Bool = false
    var trackerData: Data?
    init(baseline: TimeContext) {
        baselineIdentifier = baseline.timeZoneIdentifier; baselineContextID = baseline.id
    }
}

@Model
final class TimeEpochState {
    @Attribute(.unique) var identity: String = "time-epoch"
    var committedEpochFloor: Int64 = -1
    var committedEpoch: Int64 = 0
    var trackerData: Data?
    var modeThrough: Int64 = -1
    var compactThrough: Int64 = -1
    init() {}
}

@Model
final class TimeTransitionRecord {
    @Attribute(.unique) var transitionID: UUID
    var epoch: Int64
    var observationData: Data
    var oldAssignmentData: Data
    var candidateData: Data
    var status: String = "pending"
    init(id: UUID, epoch: Int64, observation: DayObservation, oldAssignment: DayAssignment, candidate: DayAdvance) throws {
        transitionID = id; self.epoch = epoch
        oldAssignmentData = try JSONEncoder().encode(oldAssignment)
        observationData = try JSONEncoder().encode(observation)
        candidateData = try JSONEncoder().encode(candidate)
    }
}

@Model
final class ProcessedBatchReceipt {
    @Attribute(.unique) var identity: String
    var transitionID: UUID
    var producerID: String
    var batchID: UUID
    var epoch: Int64
    init(transitionID: UUID, producerID: String, batchID: UUID, epoch: Int64) {
        self.transitionID = transitionID; self.producerID = producerID
        self.batchID = batchID; self.epoch = epoch
        identity = transitionID.uuidString + "|" + producerID + "|" + batchID.uuidString
    }
}
