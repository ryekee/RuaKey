import Foundation
import os.log
import SwiftData

/// 运行期的唯一写 actor。它拥有自己的 `ModelContext`，避免 monitor flush 在
/// MainActor 上做 SwiftData fetch/upsert/save。上游仍需串行 enqueue，并在退出、
/// 擦除及写后读之前 await 最后一个写任务。
actor RuntimeStoreWriter: ModelActor {
    nonisolated let modelContainer: ModelContainer
    nonisolated let modelExecutor: any ModelExecutor

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
        modelExecutor = BackgroundSerialModelExecutor(container: modelContainer)
    }
    private let log = Logger(subsystem: "com.ryekee.RuaKey", category: "RuntimeStoreWriter")

    /// EventAggregator 的一个 5s flush 只在末尾 save 一次：键盘、鼠标、
    /// 点击热力图、per-app 以及两类 peak 共享同一事务。
    @discardableResult
    func ingest(_ batch: EventAggregator.FlushBatch) -> Bool {
        modelContext.autosaveEnabled = false
        if batch.assignment != nil {
            do {
                let epoch = try StatisticalDayStore.epochState(context: modelContext)
                guard batch.epoch == epoch.committedEpoch else { return false }
                try TimeAssignedIngest.events(batch, context: modelContext)
                return save(label: "assigned event flush")
            } catch { modelContext.rollback(); return false }
        }
        DataStore.ingestKeyboard(
            buckets: batch.buckets,
            combos: batch.combos,
            keyDeltas: batch.keyDeltas,
            context: modelContext
        )
        DataStore.ingestMouse(batch.mouse, context: modelContext)
        DataStore.ingestMouseClicks(batch.clickCells, context: modelContext)
        DataStore.ingestAppKeystrokes(batch.appKeys, context: modelContext)
        DataStore.setDailyPeakKPM(
            day: batch.peakDay,
            peakKPM: batch.dailyPeak,
            context: modelContext
        )
        for (deviceKey, peakKPM) in batch.devicePeaks {
            DataStore.setDevicePeakKPM(
                day: batch.peakDay,
                deviceKey: deviceKey,
                peakKPM: peakKPM,
                context: modelContext
            )
        }
        return save(label: "event flush")
    }

    @discardableResult
    func ingestActivity(_ snapshots: [IdleWatcher.ActivitySnapshot]) -> Bool {
        modelContext.autosaveEnabled = false
        if snapshots.contains(where: { $0.assignment != nil }) {
            do {
                let epoch = try StatisticalDayStore.epochState(context: modelContext).committedEpoch
                guard snapshots.allSatisfy({ $0.assignment != nil && $0.epoch == epoch }) else { return false }
                try TimeAssignedIngest.activity(snapshots, context: modelContext)
            }
            catch { modelContext.rollback(); return false }
        } else { DataStore.ingestActivity(snapshots, context: modelContext) }
        return save(label: "activity flush")
    }

    @discardableResult
    func ingestAppForeground(_ windows: [AppContextWatcher.ForegroundWindow]) -> Bool {
        modelContext.autosaveEnabled = false
        if windows.contains(where: { $0.assignment != nil }) {
            do {
                let epoch = try StatisticalDayStore.epochState(context: modelContext).committedEpoch
                guard windows.allSatisfy({ $0.assignment != nil && $0.epoch == epoch }) else { return false }
                try TimeAssignedIngest.foreground(windows, context: modelContext)
            }
            catch { modelContext.rollback(); return false }
        } else { DataStore.ingestAppForeground(windows, context: modelContext) }
        return save(label: "app foreground flush")
    }

    @discardableResult
    func upsertKeyboard(_ info: HIDDeviceInfo) -> Bool {
        modelContext.autosaveEnabled = false
        DataStore.upsertKeyboard(info, context: modelContext)
        return save(label: "keyboard upsert")
    }

    @discardableResult
    func setDailyPeakKPM(day: Date, peakKPM: Int) -> Bool {
        // Assigned capture batches already persist the measured peak. A reconstructed
        // visible-label peak must never overwrite a legacy baseline or another ledger member.
        if TimeQueryContext.hasLedger(modelContext) { return true }
        modelContext.autosaveEnabled = false
        DataStore.setDailyPeakKPM(day: day, peakKPM: peakKPM, context: modelContext)
        return save(label: "daily peak")
    }

    private func save(label: String) -> Bool {
        guard modelContext.hasChanges else { return true }
        do {
            try modelContext.save()
            return true
        } catch {
            log.error("\(label, privacy: .public) save failed: \(error.localizedDescription, privacy: .public)")
            modelContext.rollback()
            return false
        }
    }
}
