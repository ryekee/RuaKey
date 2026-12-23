import AppKit
import Foundation
import os.log
import SwiftData

extension AppState {
    func systemTimeContext() -> TimeContext {
        let identifier = TimeZone.current.identifier
        if let current = currentTimeAssignment?.context, current.timeZoneIdentifier == identifier { return current }
        return TimeContext(timeZoneIdentifier: identifier)
    }

    func beginTimeStartup() {
        timeFailure = nil
        migrationProgressTask?.cancel()
        migrationProgressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, !self.timeReady, self.timeFailure == nil else { return }
                let context = ModelContext(DataStore.shared.container)
                if let state = (try? context.fetch(FetchDescriptor<TimeMigrationState>()))?.first {
                    self.timeMigrationProgress = state.isComplete ? 1 : min(0.99, Double(state.processedRows) / Double(max(1, state.totalRows ?? 1)))
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (state, epoch) = try await runtimeWriter.prepareTime(at: .now, timeContext: systemTimeContext())
                currentTimeAssignment = state.current
                let inbox = TimeRuntimeInbox(writer: runtimeWriter, epoch: epoch)
                let coordinator = TimeAssignmentCoordinator(state: state, epoch: epoch, writer: runtimeWriter,
                    inbox: inbox, producers: [monitor.aggregator.timeHooks, idleWatcher.timeHooks, appContextWatcher.timeHooks])
                timeInbox = inbox; timeCoordinator = coordinator
                wireMonitor(inbox: inbox)
                let boundary: @Sendable (DayObservation, Int64) -> Void = { [weak self] observation, epoch in
                    Task { @MainActor in self?.observeTime(observation, expectedProducerEpoch: epoch) }
                }
                monitor.aggregator.onTimeBoundaryNeeded = boundary
                idleWatcher.onTimeBoundaryNeeded = boundary
                appContextWatcher.onTimeBoundaryNeeded = boundary
                monitor.aggregator.onTimeSealedFlush = { [weak self] batch in
                    Task { @MainActor in
                        guard let self else { return }
                        self.applyRuntimeFlush(batch)
                        self.liveUnflushed = max(0, self.liveUnflushed - batch.keyboardTotal)
                    }
                }
                await coordinator.install()
                let advance = try await coordinator.transition(.resume(at: .now, context: systemTimeContext()))
                currentTimeAssignment = advance.assignment
                visibleDayIDs = try await runtimeWriter.visibleDayCatalog()
                selectedDate = advance.assignment.label.labelDate; lastKnownToday = selectedDate; lastKnownDayID = advance.assignment.dayID
                timeReady = true; timeFailure = nil; timeMigrationProgress = 1
                migrationProgressTask?.cancel()
                observeTimeChanges()
                scheduleRefresh()
                scheduleMaintenance()
                bootDateThisSession = bootWatcher.recordCurrentBootIfNeeded()
                checkInitialAccess()
                bootstrapSnapshots()
            } catch {
                timeFailure = error.localizedDescription
                migrationProgressTask?.cancel()
                Logger(subsystem: "com.ryekee.RuaKey", category: "Time").error("Startup time migration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func observeTime(_ observation: DayObservation, expectedProducerEpoch: Int64? = nil) {
        guard timeReady, let coordinator = timeCoordinator else { return }
        let previous = pendingTimeObservation
        pendingTimeObservation = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            timeTransitioning = true
            do {
                let advance = try await coordinator.transition(observation, expectedProducerEpoch: expectedProducerEpoch)
                let changed = advance.assignment != currentTimeAssignment || advance.continuity == .unknown
                currentTimeAssignment = advance.assignment
                visibleDayIDs = try await runtimeWriter.visibleDayCatalog()
                if changed {
                    runtimeWriteGeneration &+= 1; snapshotGeneration &+= 1
                    invalidateDayCache(); invalidateFingerprintCache(); invalidateRhythmCache()
                    invalidateMouseWindowCache(); invalidateDeviceWindowCache()
                    checkDayRollover()
                }
                timeFailure = nil
            } catch { timeFailure = error.localizedDescription }
            timeTransitioning = false
            if timeFailure == nil { refreshSnapshots(invariants: false) }
        }
    }

    private func observeTimeChanges() {
        timeObservers.append(NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.observeTime(.confirmedTimeZoneChange(at: .now, context: self.systemTimeContext()))
            }
        })
        timeObservers.append(NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.observeTime(.wallClockCorrection(at: .now, context: self.systemTimeContext()))
            }
        })
    }
}
