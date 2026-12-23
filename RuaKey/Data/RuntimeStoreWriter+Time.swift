import Foundation
import SwiftData

extension RuntimeStoreWriter {
    enum TimeWriteError: Error { case conflictingBoundary, missingReceipt, staleEpoch, saveFailed }

    func prepareTime(at date: Date, timeContext: TimeContext) throws -> (DayTrackerState, Int64) {
        while true {
            let migrationContext = ModelContext(modelContainer)
            if try LegacyTimeMigration.runBatch(context: migrationContext, baseline: timeContext, limit: 2000).isComplete { break }
        }
        _ = try StatisticalDayStore.restore(at: date, timeContext: timeContext, context: modelContext)
        try recoverPendingTimeBoundaries()
        let epoch = try StatisticalDayStore.epochState(context: modelContext)
        let state = try JSONDecoder().decode(DayTrackerState.self, from: epoch.trackerData!)
        return (state, epoch.committedEpoch)
    }

    func visibleDayCatalog() throws -> [Date: UUID] {
        let rows = try modelContext.fetch(FetchDescriptor<StatisticalDayRecord>(sortBy: [SortDescriptor(\.sequence)]))
        var result: [Date: UUID] = [:]
        for row in rows where result[row.label] == nil { result[row.label] = row.dayID }
        return result
    }

    func beginTimeBoundary(_ boundary: TimeBoundary) throws {
        modelContext.autosaveEnabled = false
        do {
            let id = boundary.transitionID
            if let row = try modelContext.fetch(FetchDescriptor<TimeTransitionRecord>(predicate: #Predicate { $0.transitionID == id })).first {
                guard row.epoch == boundary.epoch else { throw TimeWriteError.conflictingBoundary }
                return
            }
            let epoch = try StatisticalDayStore.epochState(context: modelContext)
            guard boundary.epoch == epoch.committedEpoch + 1 else { throw TimeWriteError.staleEpoch }
            guard try modelContext.fetchCount(FetchDescriptor<TimeTransitionRecord>(predicate: #Predicate { $0.status == "pending" })) == 0 else {
                throw TimeWriteError.conflictingBoundary
            }
            do {
                let oldID: UUID? = boundary.oldAssignment.dayID, oldContext: UUID? = boundary.oldAssignment.context.id
                let instant = boundary.observation.instant
                let rows = try modelContext.fetch(FetchDescriptor<KeystrokeBucket>(predicate: #Predicate {
                    $0.dayID == oldID && $0.contextID == oldContext && $0.timestamp < instant && ($0.bucketEnd ?? $0.timestamp) > instant && ($0.resolutionSeconds ?? 3600) <= 5
                }))
                for row in rows { row.bucketEnd = instant }
            }
            do {
                let oldID: UUID? = boundary.oldAssignment.dayID, oldContext: UUID? = boundary.oldAssignment.context.id
                let instant = boundary.observation.instant
                let rows = try modelContext.fetch(FetchDescriptor<MouseBucket>(predicate: #Predicate {
                    $0.dayID == oldID && $0.contextID == oldContext && $0.timestamp < instant && ($0.bucketEnd ?? $0.timestamp) > instant && ($0.resolutionSeconds ?? 3600) <= 5
                }))
                for row in rows { row.bucketEnd = instant }
            }
            do {
                let oldID: UUID? = boundary.oldAssignment.dayID, oldContext: UUID? = boundary.oldAssignment.context.id
                let instant = boundary.observation.instant
                let rows = try modelContext.fetch(FetchDescriptor<AppKeystrokeBucket>(predicate: #Predicate {
                    $0.dayID == oldID && $0.contextID == oldContext && $0.timestamp < instant && ($0.bucketEnd ?? $0.timestamp) > instant && ($0.resolutionSeconds ?? 3600) <= 5
                }))
                for row in rows { row.bucketEnd = instant }
            }
            do {
                let oldID: UUID? = boundary.oldAssignment.dayID, oldContext: UUID? = boundary.oldAssignment.context.id
                let instant = boundary.observation.instant
                let rows = try modelContext.fetch(FetchDescriptor<AppForegroundBucket>(predicate: #Predicate {
                    $0.dayID == oldID && $0.contextID == oldContext && $0.timestamp < instant && ($0.bucketEnd ?? $0.timestamp) > instant && ($0.resolutionSeconds ?? 3600) <= 5
                }))
                for row in rows { row.bucketEnd = instant }
            }
            try StatisticalDayStore.register(boundary.oldAssignment.context, context: modelContext)
            if boundary.advance.assignment.context.id != boundary.oldAssignment.context.id {
                try StatisticalDayStore.register(boundary.advance.assignment.context, observedAt: boundary.observation.instant, context: modelContext)
            }
            modelContext.insert(try TimeTransitionRecord(id: id, epoch: boundary.epoch,
                observation: boundary.observation, oldAssignment: boundary.oldAssignment, candidate: boundary.advance))
            try modelContext.save()
        } catch { modelContext.rollback(); throw error }
    }

    func storeSealed(_ batch: TimeProducerBatch, batchID: UUID, boundary: TimeBoundary) throws -> ProducerSealAck {
        modelContext.autosaveEnabled = false
        do {
            let epoch = try StatisticalDayStore.epochState(context: modelContext)
            guard boundary.epoch > epoch.committedEpochFloor else { throw TimeWriteError.staleEpoch }
            let valid: Bool
            switch batch {
            case .events(let value):
                valid = value.assignment == boundary.oldAssignment && value.epoch == boundary.epoch - 1
            case .activity(let values):
                valid = values.allSatisfy { $0.assignment == boundary.oldAssignment && $0.epoch == boundary.epoch - 1 }
            case .foreground(let values):
                valid = values.allSatisfy { $0.assignment == boundary.oldAssignment && $0.epoch == boundary.epoch - 1 }
            }
            guard valid else { throw TimeWriteError.staleEpoch }
            let identity = boundary.transitionID.uuidString + "|" + batch.source + "|" + batchID.uuidString
            if try modelContext.fetchCount(FetchDescriptor<ProcessedBatchReceipt>(predicate: #Predicate { $0.identity == identity })) == 0 {
                let id = boundary.transitionID
                guard try modelContext.fetchCount(FetchDescriptor<TimeTransitionRecord>(predicate: #Predicate { $0.transitionID == id && $0.status == "pending" })) == 1 else {
                    throw TimeWriteError.staleEpoch
                }
                switch batch {
                case .events(let value): try TimeAssignedIngest.events(value, context: modelContext)
                case .activity(let values): try TimeAssignedIngest.activity(values, context: modelContext)
                case .foreground(let values): try TimeAssignedIngest.foreground(values, context: modelContext)
                }
                modelContext.insert(ProcessedBatchReceipt(transitionID: id, producerID: batch.source,
                                                          batchID: batchID, epoch: boundary.epoch))
                // One save atomically commits aggregate deltas and their replay receipt.
                try modelContext.save()
            }
            return ProducerSealAck(producerID: batch.source, batchID: batchID)
        } catch { modelContext.rollback(); throw error }
    }

    func commitTimeBoundary(_ boundary: TimeBoundary) throws {
        do {
            let id = boundary.transitionID
            guard let transition = try modelContext.fetch(FetchDescriptor<TimeTransitionRecord>(predicate: #Predicate { $0.transitionID == id })).first else {
                throw TimeWriteError.staleEpoch
            }
            if transition.status == "committed" { return }
            let receipts = try modelContext.fetch(FetchDescriptor<ProcessedBatchReceipt>(predicate: #Predicate { $0.transitionID == id }))
            guard Set(receipts.map(\.producerID)) == Set(["events", "activity", "foreground"]) else { throw TimeWriteError.missingReceipt }
            try StatisticalDayStore.commit(boundary.advance, context: modelContext)
            try StatisticalDayStore.epochState(context: modelContext).committedEpoch = boundary.epoch
            transition.status = "committed"
            try modelContext.save()
        } catch { modelContext.rollback(); throw error }
    }

    /// Called only after the inbox has drained the old epoch and all producers installed the new one.
    func reclaimTimeReceipts(through epoch: Int64) throws {
        do {
            let state = try StatisticalDayStore.epochState(context: modelContext)
            guard epoch <= state.committedEpoch else { throw TimeWriteError.staleEpoch }
            // Floor uses transition epochs; a sealed batch at/below this value may never replay.
            state.committedEpochFloor = max(state.committedEpochFloor, epoch)
            for row in try modelContext.fetch(FetchDescriptor<ProcessedBatchReceipt>(predicate: #Predicate { $0.epoch <= epoch })) { modelContext.delete(row) }
            for row in try modelContext.fetch(FetchDescriptor<TimeTransitionRecord>(predicate: #Predicate { $0.epoch <= epoch && $0.status == "committed" })) { modelContext.delete(row) }
            try modelContext.save()
        } catch { modelContext.rollback(); throw error }
    }

    private func recoverPendingTimeBoundaries() throws {
        let pending = try modelContext.fetch(FetchDescriptor<TimeTransitionRecord>(predicate: #Predicate { $0.status == "pending" || $0.status == "committed" }, sortBy: [SortDescriptor(\.epoch)]))
        for transition in pending {
            let candidate = try JSONDecoder().decode(DayAdvance.self, from: transition.candidateData)
            let old = try JSONDecoder().decode(DayAssignment.self, from: transition.oldAssignmentData)
            let id = transition.transitionID
            let receipts = try modelContext.fetch(FetchDescriptor<ProcessedBatchReceipt>(predicate: #Predicate { $0.transitionID == id }))
            let present = Set(receipts.map(\.producerID))
            for source in ["events", "activity", "foreground"] where transition.status == "pending" && !present.contains(source) {
                try StatisticalDayStore.markCoverage(dayID: old.dayID, source: source, status: "coverageGap", context: modelContext)
            }
            // Until release + inbox drain finishes, new-epoch buffers may exist only
            // in memory, even if all old seals and the ledger have already committed.
            for source in ["events", "activity", "foreground"] {
                try StatisticalDayStore.markCoverage(dayID: candidate.assignment.dayID, source: source, status: "coverageGap", context: modelContext)
            }
            // Preserve the saved identity and continuity; uncertainty concerns counts.
            if transition.status == "pending" { try StatisticalDayStore.commit(candidate, context: modelContext) }
            let epoch = try StatisticalDayStore.epochState(context: modelContext)
            epoch.committedEpoch = transition.epoch
            transition.status = "committed"
            try modelContext.save()
        }
        let epoch = try StatisticalDayStore.epochState(context: modelContext).committedEpoch
        if epoch > 0 { try reclaimTimeReceipts(through: epoch) }
    }
}
