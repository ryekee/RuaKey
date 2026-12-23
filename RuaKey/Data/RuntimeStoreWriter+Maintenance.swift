import Foundation
import SwiftData

extension RuntimeStoreWriter {
    /// Ledger cursors and transformed rows commit together on the sole writer.
    func maintainTime(modeDayLimit: Int = 3, compactDayLimit: Int = 1) throws {
        guard modeDayLimit > 0, compactDayLimit > 0 else { return }
        modelContext.autosaveEnabled = false
        let epoch = try StatisticalDayStore.epochState(context: modelContext)
        guard let data = epoch.trackerData else { return }
        let state = try JSONDecoder().decode(DayTrackerState.self, from: data)
        let current = state.current.sequence
        if epoch.modeThrough == -1 { epoch.modeThrough = max(-1, current - 91) }
        let modeCursor = epoch.modeThrough
        var modes = FetchDescriptor<StatisticalDayRecord>(predicate: #Predicate {
            $0.sequence > modeCursor && $0.sequence < current && $0.endedAt != nil
        }, sortBy: [SortDescriptor(\.sequence)])
        modes.fetchLimit = max(0, modeDayLimit)
        for day in try modelContext.fetch(modes) {
            do {
                try freezeMode(day)
                epoch.modeThrough = day.sequence
                try modelContext.save()
            } catch { modelContext.rollback(); throw error }
        }
        let cursor = epoch.compactThrough, cutoff = current - 90
        var old = FetchDescriptor<StatisticalDayRecord>(predicate: #Predicate {
            $0.sequence > cursor && $0.sequence < cutoff && $0.endedAt != nil
        }, sortBy: [SortDescriptor(\.sequence)])
        old.fetchLimit = max(0, compactDayLimit)
        let calendars = TimeQueryContext.capturedCalendars(modelContext)
        for day in try modelContext.fetch(old) {
            do {
                try freezeMode(day)
                try compactSources(day, calendars: calendars)
                epoch.compactThrough = day.sequence
                try modelContext.save()
            } catch { modelContext.rollback(); throw error }
        }
        var history = HistoryDescriptor<DefaultHistoryTransaction>()
        let historyCutoff = Date.now.addingTimeInterval(-60)
        history.predicate = #Predicate { $0.timestamp < historyCutoff }
        try modelContext.deleteHistory(history)
    }

    private func freezeMode(_ day: StatisticalDayRecord) throws {
        let id: UUID? = day.dayID
        let existing = try modelContext.fetch(FetchDescriptor<DailyModeSummary>(predicate: #Predicate { $0.dayID == id }))
        // Legacy frozen mode totals are authoritative, just like legacy daily summaries.
        if !existing.isEmpty { return }
        let keyboard = try modelContext.fetch(FetchDescriptor<KeystrokeBucket>(predicate: #Predicate { $0.dayID == id }))
        let mouse = try modelContext.fetch(FetchDescriptor<MouseBucket>(predicate: #Predicate { $0.dayID == id }))
        guard keyboard.allSatisfy({ ($0.resolutionSeconds ?? 3600) <= 5 }),
              mouse.allSatisfy({ ($0.resolutionSeconds ?? 3600) <= 5 }) else {
            try StatisticalDayStore.markCoverage(dayID: day.dayID, source: "mode", status: "coarse", context: modelContext)
            return
        }
        func interval(_ start: Date, _ end: Date?) -> DateInterval {
            DateInterval(start: start, end: max(start, min(end ?? start.addingTimeInterval(5), start.addingTimeInterval(5))))
        }
        let mode = TimeModeClassifier.classify(
            keyboard: keyboard.filter { $0.total > 0 }.map { interval($0.timestamp, $0.bucketEnd) },
            mouse: mouse.filter { $0.leftClicks + $0.rightClicks + $0.middleClicks + $0.scrollLines > 0 }.map { interval($0.timestamp, $0.bucketEnd) })
        if mode.activeSeconds > 0 {
            let row = DailyModeSummary(day: day.label, typingSeconds: mode.typingSeconds,
                                      pointingSeconds: mode.pointingSeconds, mixedSeconds: mode.mixedSeconds)
            row.dayID = day.dayID; row.daySequence = day.sequence
            modelContext.insert(row)
        }
    }

    private struct HourGroup: Hashable {
        let dimension: String
        let contextID: UUID?
        let quality: String?
        let start: Date
    }
    private func compactSources(_ day: StatisticalDayRecord, calendars: [UUID: Calendar]) throws {
        let id: UUID? = day.dayID
        let starts = Dictionary(uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<TimeContextRecord>()).compactMap { row in row.observedAt.map { (row.contextID, $0) } })
        func group(_ dimension: String, _ row: some TimeSourceModel, timestamp: Date) -> HourGroup {
            let calendar = row.contextID.flatMap { calendars[$0] } ?? TimeQueryContext.labelCalendar
            let hour = calendar.dateInterval(of: .hour, for: timestamp)?.start ?? timestamp
            return HourGroup(dimension: dimension, contextID: row.contextID,
                             quality: row.assignmentQuality, start: max(hour, day.openedAt, row.contextID.flatMap { starts[$0] } ?? day.openedAt))
        }
        func metadata<T: TimeSourceModel>(_ row: T, group: HourGroup, end: Date) {
            row.resolutionSeconds = 3600; row.bucketEnd = min(end, day.endedAt ?? end)
        }
        do {
            let rows = try modelContext.fetch(FetchDescriptor<KeystrokeBucket>(predicate: #Predicate { $0.dayID == id && ($0.resolutionSeconds ?? 3600) <= 5 }))
            let groups = Dictionary(grouping: rows) { group($0.deviceKey, $0, timestamp: $0.timestamp) }
            for (key, members) in groups {
                guard let retained = members.first else { continue }
                let end = members.map { $0.bucketEnd ?? $0.timestamp.addingTimeInterval(5) }.max()!
                let total = members.reduce(0) { $0 + $1.total }
                let backspaces = members.reduce(0) { $0 + $1.backspaces }
                let modifiers = members.reduce(0) { $0 + $1.modifiers }
                let letters = members.reduce(0) { $0 + $1.letters }
                let digits = members.reduce(0) { $0 + $1.digits }
                let space = members.reduce(0) { $0 + $1.space }
                let other = members.reduce(0) { $0 + $1.other }
                let activeSlots = members.reduce(0) { $0 + $1.activeSlots }
                retained.total = total
                retained.backspaces = backspaces
                retained.modifiers = modifiers
                retained.letters = letters
                retained.digits = digits
                retained.space = space
                retained.other = other
                retained.activeSlots = activeSlots
                retained.timestamp = key.start
                metadata(retained, group: key, end: end)
                for member in members.dropFirst() { modelContext.delete(member) }
            }
        }
        do {
            let rows = try modelContext.fetch(FetchDescriptor<MouseBucket>(predicate: #Predicate { $0.dayID == id && ($0.resolutionSeconds ?? 3600) <= 5 }))
            let groups = Dictionary(grouping: rows) { group($0.deviceKey, $0, timestamp: $0.timestamp) }
            for (key, members) in groups {
                guard let retained = members.first else { continue }
                let end = members.map { $0.bucketEnd ?? $0.timestamp.addingTimeInterval(5) }.max()!
                let leftClicks = members.reduce(0) { $0 + $1.leftClicks }
                let rightClicks = members.reduce(0) { $0 + $1.rightClicks }
                let middleClicks = members.reduce(0) { $0 + $1.middleClicks }
                let scrollLines = members.reduce(0) { $0 + $1.scrollLines }
                retained.leftClicks = leftClicks
                retained.rightClicks = rightClicks
                retained.middleClicks = middleClicks
                retained.scrollLines = scrollLines
                retained.timestamp = key.start
                metadata(retained, group: key, end: end)
                for member in members.dropFirst() { modelContext.delete(member) }
            }
        }
        do {
            let rows = try modelContext.fetch(FetchDescriptor<AppKeystrokeBucket>(predicate: #Predicate { $0.dayID == id && ($0.resolutionSeconds ?? 3600) <= 5 }))
            let groups = Dictionary(grouping: rows) { group($0.bundleID, $0, timestamp: $0.timestamp) }
            for (key, members) in groups {
                guard let retained = members.first else { continue }
                let end = members.map { $0.bucketEnd ?? $0.timestamp.addingTimeInterval(5) }.max()!
                let keystrokes = members.reduce(0) { $0 + $1.keystrokes }
                let leftClicks = members.reduce(0) { $0 + $1.leftClicks }
                retained.keystrokes = keystrokes
                retained.leftClicks = leftClicks
                retained.timestamp = key.start
                metadata(retained, group: key, end: end)
                for member in members.dropFirst() { modelContext.delete(member) }
            }
        }
        do {
            let rows = try modelContext.fetch(FetchDescriptor<AppForegroundBucket>(predicate: #Predicate { $0.dayID == id && ($0.resolutionSeconds ?? 3600) <= 5 }))
            let groups = Dictionary(grouping: rows) { group($0.bundleID, $0, timestamp: $0.timestamp) }
            for (key, members) in groups {
                guard let retained = members.first else { continue }
                let end = members.map { $0.bucketEnd ?? $0.timestamp.addingTimeInterval(5) }.max()!
                let seconds = members.reduce(0) { $0 + $1.seconds }
                retained.seconds = seconds
                retained.timestamp = key.start
                metadata(retained, group: key, end: end)
                for member in members.dropFirst() { modelContext.delete(member) }
            }
        }
    }
}
