#if DEBUG
import Foundation
import SwiftData

extension AppState {
    /// Only foreign preview bundles may select a fixture through their Info.plist.
    nonisolated static var timePreviewMode: String? {
        if ProcessInfo.processInfo.arguments.contains("--timezone-gate") { return "gate" }
        if ProcessInfo.processInfo.arguments.contains("--timezone-preview") { return "records" }
        guard Bundle.main.bundleIdentifier != "com.ryekee.RuaKey" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "RKTimePreview") as? String
    }

    /// Opt-in, memory-only native UI acceptance. No monitoring, updater or real store.
    func showTimePreview() {
        if Self.timePreviewMode == "gate" {
            timeReady = false; timeMigrationProgress = 0.43; return
        }
        let context = ModelContext(DataStore.shared.container)
        let time = TimeContext(timeZoneIdentifier: "America/Los_Angeles")
        let currentLabel = TimeContext(timeZoneIdentifier: "GMT").localDay(at: .now).labelDate
        let labels = [currentLabel.addingTimeInterval(-86400), currentLabel]
        var current: DayAssignment?
        let migration = TimeMigrationState(baseline: time); migration.isComplete = true
        context.insert(migration)
        let clock = TimeContextRecord(time); clock.observedAt = .now.addingTimeInterval(-3600)
        context.insert(clock)
        for (sequence, date) in labels.enumerated() {
            let label = TimeContext(timeZoneIdentifier: "GMT").localDay(at: date)
            let assignment = DayAssignment(dayID: UUID(), sequence: Int64(sequence), label: label, context: time)
            let opened = Date.now.addingTimeInterval(sequence == 0 ? -100000 : -3600)
            context.insert(StatisticalDayRecord(change: .init(assignment: assignment, openedAt: opened,
                endedAt: sequence == 0 ? Date.now.addingTimeInterval(-3600) : nil,
                continuity: sequence == 0 ? .confirmed : .unknown)))
            let summary = DailySummary(day: date, total: sequence == 0 ? 200 : 250)
            summary.dayID = assignment.dayID; summary.daySequence = assignment.sequence
            context.insert(summary)
            if sequence == 1 {
                context.insert(DayCoverageRecord(dayID: assignment.dayID, source: "keyboard", status: "legacyUnresolved"))
                current = assignment
            }
        }
        guard let current else { return }
        let state = DayTrackerState(current: current, openedAt: .now.addingTimeInterval(-3600), lastObservedAt: .now, continuity: .unknown)
        let epoch = TimeEpochState(); epoch.trackerData = try? JSONEncoder().encode(state); context.insert(epoch)
        do { try context.save() } catch { timeFailure = error.localizedDescription; return }
        currentTimeAssignment = current; selectedDate = current.label.labelDate
        lastKnownToday = selectedDate; lastKnownDayID = current.dayID
        timeReady = true; mainSelection = "records"
        bootstrapSnapshots()
    }
}
#endif
