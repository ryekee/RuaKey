import Foundation

struct TimeProducerHooks: Sendable {
    let install: @Sendable (DayTrackerState, Int64) async -> Void
    let seal: @Sendable (TimeBoundary, @escaping @Sendable (TimeProducerBatch, UUID) async throws -> ProducerSealAck) async throws -> ProducerSealAck
    let release: @Sendable () async -> Void
}

/// Every cause travels through this single owner. Actor reentrancy is gated across awaits.
actor TimeAssignmentCoordinator {
    private var tracker: StatisticalDayTracker
    private var epoch: Int64
    private let writer: RuntimeStoreWriter
    private let inbox: TimeRuntimeInbox
    private let producers: [TimeProducerHooks]
    private var pendingBoundary: TimeBoundary?
    private var pendingTracker: StatisticalDayTracker?
    private var sealed: [Int: (TimeProducerBatch, UUID)] = [:]
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(state: DayTrackerState, epoch: Int64, writer: RuntimeStoreWriter,
         inbox: TimeRuntimeInbox, producers: [TimeProducerHooks]) {
        precondition(producers.count == 3)
        tracker = StatisticalDayTracker(state: state); self.epoch = epoch
        self.writer = writer; self.inbox = inbox; self.producers = producers
    }

    func install() async {
        for producer in producers { await producer.install(tracker.state, epoch) }
    }

    func transition(_ observation: DayObservation, expectedProducerEpoch: Int64? = nil) async throws -> DayAdvance {
        await acquire()
        defer { releaseGate() }
        // Check after acquiring the gate: an earlier queued wake/travel may advance
        // the epoch while this producer's midnight request is waiting.
        if let expectedProducerEpoch, expectedProducerEpoch != epoch {
            return DayAdvance(assignment: tracker.state.current, openedDays: [], closedDays: [],
                              continuity: tracker.state.continuity, state: tracker.state)
        }
        return try await performFollowingTransition(observation, followNewerObservation: expectedProducerEpoch == nil)
    }

    private func performFollowingTransition(_ observation: DayObservation, followNewerObservation: Bool = true,
                                            catchUpNaturalBoundaries: Bool = true) async throws -> DayAdvance {
        // Install/release each actual midnight before the final observation. A single
        // multi-day assignment would replay all buffered input into the last day.
        let naturalCatchUp: Bool
        switch observation {
        case .confirmedTimeZoneChange: naturalCatchUp = true
        case .clockTick, .resume: naturalCatchUp = tracker.state.current.context.hasSameRules(as: observation.context)
        case .wallClockCorrection: naturalCatchUp = false
        }
        if pendingBoundary == nil, catchUpNaturalBoundaries, naturalCatchUp,
           observation.instant >= tracker.state.lastObservedAt {
            while tracker.state.nextBoundary < observation.instant {
                let midnight = DayObservation.clockTick(at: tracker.state.nextBoundary, context: tracker.state.current.context)
                _ = try await performFollowingTransition(midnight, followNewerObservation: false, catchUpNaturalBoundaries: false)
            }
        }
        let retrying = pendingBoundary != nil
        let boundary: TimeBoundary
        let candidate: StatisticalDayTracker
        if let pending = pendingBoundary, let savedTracker = pendingTracker {
            boundary = pending; candidate = savedTracker
        } else {
            var next = tracker
            let advance = next.advance(observation)
            if advance.openedDays.isEmpty && advance.closedDays.isEmpty &&
                advance.assignment == tracker.state.current && advance.continuity == tracker.state.continuity {
                tracker = next
                return advance
            }
            candidate = next
            boundary = TimeBoundary(transitionID: UUID(), epoch: epoch + 1,
                observation: observation, oldAssignment: tracker.state.current, advance: advance)
            pendingBoundary = boundary; pendingTracker = next
        }
        inbox.hold(newEpoch: boundary.epoch)
        try await writer.beginTimeBoundary(boundary)
        // All seals finish even if one persistence attempt fails. Immutable captured batches
        // survive retries with the same receipt identity; producers never seal a second delta.
        let failures = await withTaskGroup(of: Error?.self, returning: [Error].self) { group in
            for (index, producer) in producers.enumerated() {
                group.addTask {
                    do {
                        if let cached = await self.cachedSeal(index) {
                            _ = try await self.persistSeal(cached.0, id: cached.1, index: index, boundary: boundary)
                        } else {
                            _ = try await producer.seal(boundary) { batch, id in
                                try await self.persistSeal(batch, id: id, index: index, boundary: boundary)
                            }
                        }
                        return nil
                    } catch { return error }
                }
            }
            var errors: [Error] = []
            for await error in group { if let error { errors.append(error) } }
            return errors
        }
        if let error = failures.first { throw error }
        try await writer.commitTimeBoundary(boundary)
        tracker = candidate; epoch = boundary.epoch
        pendingBoundary = nil; pendingTracker = nil; sealed.removeAll()
        inbox.commit(epoch: epoch)
        for producer in producers { await producer.release() }
        try await inbox.drain()
        try await writer.reclaimTimeReceipts(through: epoch)
        if retrying && followNewerObservation && boundary.observation != observation {
            // Preserve the newer notification after completing the older recovery.
            var next = tracker
            let newer = next.advance(observation)
            if newer.assignment == tracker.state.current && newer.openedDays.isEmpty && newer.closedDays.isEmpty {
                tracker = next
            } else {
                return try await performFollowingTransition(observation)
            }
        }
        return boundary.advance
    }

    private func cachedSeal(_ index: Int) -> (TimeProducerBatch, UUID)? { sealed[index] }
    private func persistSeal(_ batch: TimeProducerBatch, id: UUID, index: Int, boundary: TimeBoundary) async throws -> ProducerSealAck {
        sealed[index] = (batch, id)
        try await inbox.drain()
        return try await writer.storeSealed(batch, batchID: id, boundary: boundary)
    }

    private func acquire() async {
        if busy { await withCheckedContinuation { waiters.append($0) } }
        else { busy = true }
    }
    private func releaseGate() {
        if waiters.isEmpty { busy = false }
        else { waiters.removeFirst().resume() }
    }
}
