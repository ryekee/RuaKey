import Foundation
import SwiftData

protocol TimeDailyModel: PersistentModel {
    var dayID: UUID? { get set }
    var daySequence: Int64? { get set }
}
protocol TimeSourceModel: TimeDailyModel {
    var contextID: UUID? { get set }
    var resolutionSeconds: Double? { get set }
    var bucketEnd: Date? { get set }
    var assignmentQuality: String? { get set }
}
extension DailySummary: TimeDailyModel {}
extension DeviceDailySummary: TimeDailyModel {}
extension MouseDailySummary: TimeDailyModel {}
extension AppDailySummary: TimeDailyModel {}
extension DailyModeSummary: TimeDailyModel {}
extension KeyPressCount: TimeDailyModel {}
extension ModifierComboRecord: TimeDailyModel {}
extension MouseClickCell: TimeDailyModel {}
extension ActivityBucket: TimeDailyModel {}
extension KeystrokeBucket: TimeSourceModel {}
extension MouseBucket: TimeSourceModel {}
extension AppKeystrokeBucket: TimeSourceModel {}
extension AppForegroundBucket: TimeSourceModel {}

/// No Calendar.current in this path. Every upsert uses capture-time identity.
enum TimeAssignedIngest {
    private static func row<T: TimeDailyModel>(_ descriptor: FetchDescriptor<T>, assignment: DayAssignment,
                                              context: ModelContext, make: () -> T) throws -> T {
        var query = descriptor; query.fetchLimit = 1
        let value: T
        if let found = try context.fetch(query).first { value = found }
        else { value = make(); context.insert(value) }
        value.dayID = assignment.dayID; value.daySequence = assignment.sequence
        return value
    }

    private static func source<T: TimeSourceModel>(_ value: T, assignment: DayAssignment, end: Date) {
        value.contextID = assignment.context.id; value.bucketEnd = end
        value.resolutionSeconds = 5; value.assignmentQuality = "confirmed"
    }

    static func events(_ batch: EventAggregator.FlushBatch, context: ModelContext) throws {
        guard let assignment = batch.assignment else { return }
        try StatisticalDayStore.register(assignment.context, context: context)
        let transitionEnd = try pendingBoundaryEnd(assignment, context: context)
        let id: UUID? = assignment.dayID, ctxID: UUID? = assignment.context.id
        let label = assignment.label.labelDate
        let summary = try row(FetchDescriptor<DailySummary>(predicate: #Predicate { $0.dayID == id }),
                              assignment: assignment, context: context) { DailySummary(day: label) }
        for snap in batch.buckets {
            let device = snap.deviceKey, start = snap.bucketStart
            let end: Date? = min(batch.segmentEnd ?? start.addingTimeInterval(5), transitionEnd ?? .distantFuture)
            let value = try row(FetchDescriptor<KeystrokeBucket>(predicate: #Predicate {
                $0.deviceKey == device && $0.dayID == id && $0.contextID == ctxID && $0.timestamp == start && $0.bucketEnd == end
            }), assignment: assignment, context: context) {
                KeystrokeBucket(deviceKey: device, timestamp: start, total: 0, backspaces: 0, modifiers: 0,
                                letters: 0, digits: 0, space: 0, other: 0)
            }
            source(value, assignment: assignment, end: end!)
            value.total += snap.total; value.backspaces += snap.backspaces; value.modifiers += snap.modifiers
            value.letters += snap.letters; value.digits += snap.digits; value.space += snap.space; value.other += snap.other
            summary.total += snap.total; summary.backspaces += snap.backspaces; summary.modifiers += snap.modifiers
            summary.letters += snap.letters; summary.digits += snap.digits; summary.space += snap.space; summary.other += snap.other
            let daily = try row(FetchDescriptor<DeviceDailySummary>(predicate: #Predicate { $0.dayID == id && $0.deviceKey == device }),
                                assignment: assignment, context: context) { DeviceDailySummary(day: label, deviceKey: device) }
            daily.total += snap.total
        }
        summary.peakKPM = max(summary.peakKPM, batch.dailyPeak)
        for (device, peak) in batch.devicePeaks {
            let daily = try row(FetchDescriptor<DeviceDailySummary>(predicate: #Predicate { $0.dayID == id && $0.deviceKey == device }),
                                assignment: assignment, context: context) { DeviceDailySummary(day: label, deviceKey: device) }
            daily.peakKPM = max(daily.peakKPM, peak)
        }
        for snap in batch.keyDeltas {
            let device = snap.deviceKey, page = Int(snap.usagePage), usage = Int(snap.usage)
            let value = try row(FetchDescriptor<KeyPressCount>(predicate: #Predicate {
                $0.dayID == id && $0.deviceKey == device && $0.usagePage == page && $0.usage == usage
            }), assignment: assignment, context: context) {
                KeyPressCount(deviceKey: device, day: label, usagePage: page, usage: usage, count: 0)
            }
            value.count += snap.delta
            if page == 7 && usage == 0x4c { summary.forwardDeletes += snap.delta }
        }
        for snap in batch.combos {
            let device = snap.deviceKey, modifiers = snap.modifiers, key = snap.baseKey
            let value = try row(FetchDescriptor<ModifierComboRecord>(predicate: #Predicate {
                $0.dayID == id && $0.deviceKey == device && $0.modifiers == modifiers && $0.baseKey == key
            }), assignment: assignment, context: context) {
                ModifierComboRecord(day: label, deviceKey: device, modifiers: modifiers, baseKey: key, count: 0)
            }
            value.count += snap.count
        }
        for snap in batch.mouse {
            let device = snap.deviceKey, start = snap.bucketStart
            let end: Date? = min(batch.segmentEnd ?? start.addingTimeInterval(5), transitionEnd ?? .distantFuture)
            let value = try row(FetchDescriptor<MouseBucket>(predicate: #Predicate {
                $0.deviceKey == device && $0.dayID == id && $0.contextID == ctxID && $0.timestamp == start && $0.bucketEnd == end
            }), assignment: assignment, context: context) { MouseBucket(deviceKey: device, timestamp: start) }
            source(value, assignment: assignment, end: end!)
            value.leftClicks += snap.leftClicks; value.rightClicks += snap.rightClicks
            value.middleClicks += snap.middleClicks; value.scrollLines += snap.scrollLines
            let daily = try row(FetchDescriptor<MouseDailySummary>(predicate: #Predicate { $0.dayID == id }),
                                assignment: assignment, context: context) { MouseDailySummary(day: label) }
            daily.leftClicks += snap.leftClicks; daily.rightClicks += snap.rightClicks
            daily.middleClicks += snap.middleClicks; daily.scrollLines += snap.scrollLines
        }
        for snap in batch.clickCells {
            let display = snap.displayKey, x = snap.gridX, y = snap.gridY, button = snap.button
            let value = try row(FetchDescriptor<MouseClickCell>(predicate: #Predicate {
                $0.dayID == id && $0.displayKey == display && $0.gridX == x && $0.gridY == y && $0.button == button
            }), assignment: assignment, context: context) {
                MouseClickCell(day: label, displayKey: display, gridX: x, gridY: y, button: button, count: 0)
            }
            value.count += snap.delta
        }
        for snap in batch.appKeys {
            let app = snap.bundleID, start = snap.bucketStart
            let end: Date? = min(batch.segmentEnd ?? start.addingTimeInterval(5), transitionEnd ?? .distantFuture)
            let value = try row(FetchDescriptor<AppKeystrokeBucket>(predicate: #Predicate {
                $0.bundleID == app && $0.dayID == id && $0.contextID == ctxID && $0.timestamp == start && $0.bucketEnd == end
            }), assignment: assignment, context: context) { AppKeystrokeBucket(bundleID: app, displayName: snap.displayName, timestamp: start) }
            source(value, assignment: assignment, end: end!)
            value.keystrokes += snap.keystrokes; value.leftClicks += snap.leftClicks
            let daily = try row(FetchDescriptor<AppDailySummary>(predicate: #Predicate { $0.dayID == id && $0.bundleID == app }),
                                assignment: assignment, context: context) { AppDailySummary(day: label, bundleID: app, displayName: snap.displayName) }
            daily.keystrokes += snap.keystrokes; daily.leftClicks += snap.leftClicks; daily.displayName = snap.displayName
        }
    }

    static func activity(_ snapshots: [IdleWatcher.ActivitySnapshot], context: ModelContext) throws {
        for snap in snapshots {
            guard let assignment = snap.assignment else { continue }
            let id: UUID? = assignment.dayID
            let value = try row(FetchDescriptor<ActivityBucket>(predicate: #Predicate { $0.dayID == id }),
                                assignment: assignment, context: context) { ActivityBucket(day: assignment.label.labelDate) }
            value.activeSeconds += snap.activeSeconds; value.idleSeconds += snap.idleSeconds
        }
    }

    private static func pendingBoundaryEnd(_ assignment: DayAssignment, context: ModelContext) throws -> Date? {
        let transitions = try context.fetch(FetchDescriptor<TimeTransitionRecord>(predicate: #Predicate { $0.status == "pending" }))
        for transition in transitions {
            let old = try JSONDecoder().decode(DayAssignment.self, from: transition.oldAssignmentData)
            if old == assignment { return try JSONDecoder().decode(DayObservation.self, from: transition.observationData).instant }
        }
        return nil
    }

    static func foreground(_ windows: [AppContextWatcher.ForegroundWindow], context: ModelContext) throws {
        for window in windows {
            guard let assignment = window.assignment else { continue }
            let id: UUID? = assignment.dayID, app = window.bundleID
            let value = try row(FetchDescriptor<AppDailySummary>(predicate: #Predicate { $0.dayID == id && $0.bundleID == app }),
                                assignment: assignment, context: context) {
                AppDailySummary(day: assignment.label.labelDate, bundleID: app, displayName: window.displayName)
            }
            value.foregroundSeconds += max(0, Int(floor(window.endedAt.timeIntervalSince1970) - floor(window.startedAt.timeIntervalSince1970)))
            try StatisticalDayStore.register(assignment.context, context: context)
            let boundaryEnd = try pendingBoundaryEnd(assignment, context: context)
            let ctxID: UUID? = assignment.context.id
            var cursor = window.startedAt
            while cursor < window.endedAt {
                let slot = Date(timeIntervalSince1970: floor(cursor.timeIntervalSince1970 / 5) * 5)
                let next = min(slot.addingTimeInterval(5), window.endedAt)
                let seconds = max(0, Int(floor(next.timeIntervalSince1970) - floor(cursor.timeIntervalSince1970)))
                if seconds > 0 {
                    let start = max(slot, window.segmentStart ?? slot)
                    let end: Date? = min(slot.addingTimeInterval(5), boundaryEnd ?? .distantFuture)
                    let row = try row(FetchDescriptor<AppForegroundBucket>(predicate: #Predicate {
                        $0.bundleID == app && $0.dayID == id && $0.contextID == ctxID && $0.timestamp == start && $0.bucketEnd == end
                    }), assignment: assignment, context: context) {
                        AppForegroundBucket(bundleID: app, displayName: window.displayName, timestamp: start, seconds: 0)
                    }
                    source(row, assignment: assignment, end: end!)
                    row.seconds += seconds
                }
                cursor = next
            }
            value.displayName = window.displayName
        }
    }
}
