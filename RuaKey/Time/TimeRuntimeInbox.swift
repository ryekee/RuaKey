import Foundation

/// Only flushes enter this lock (never individual keys). Producer FIFO is preserved before any
/// MainActor UI hop. New epoch batches wait in memory until their ledger commits.
final class TimeRuntimeInbox: @unchecked Sendable {
    private let lock = NSLock()
    private let writer: RuntimeStoreWriter
    private var tail: Task<Void, Error>?
    private var committedEpoch: Int64
    private var held: [TimeProducerBatch] = []
    private var pending: [(UUID, TimeProducerBatch)] = []
    private var holdingEpoch: Int64?

    init(writer: RuntimeStoreWriter, epoch: Int64) { self.writer = writer; committedEpoch = epoch }

    func hold(newEpoch: Int64) {
        lock.lock(); holdingEpoch = newEpoch; lock.unlock()
    }
    func submit(_ batch: TimeProducerBatch) {
        lock.lock(); defer { lock.unlock() }
        if let boundary = holdingEpoch, batch.epoch >= boundary { held.append(batch); return }
        enqueueLocked(batch)
    }
    func commit(epoch: Int64) {
        lock.lock(); defer { lock.unlock() }
        committedEpoch = epoch; holdingEpoch = nil
        let batches = held; held.removeAll(keepingCapacity: true)
        for batch in batches { enqueueLocked(batch) }
    }
    private func enqueueLocked(_ batch: TimeProducerBatch) {
        pending.append((UUID(), batch))
        startPumpLocked()
    }
    private func startPumpLocked() {
        let prior = tail
        tail = Task { [self] in
            // A rolled-back failure leaves the head batch in memory. The next attempt
            // retries it before any later delta; an error never silently discards the queue.
            _ = try? await prior?.value
            while let (id, value) = nextPending() {
                let saved: Bool
                switch value {
                case .events(let batch): saved = await writer.ingest(batch)
                case .activity(let batches): saved = await writer.ingestActivity(batches)
                case .foreground(let batches): saved = await writer.ingestAppForeground(batches)
                }
                guard saved else { throw RuntimeStoreWriter.TimeWriteError.saveFailed }
                finishPending(id)
            }
        }
    }
    private func nextPending() -> (UUID, TimeProducerBatch)? {
        lock.lock(); defer { lock.unlock() }; return pending.first
    }
    private func finishPending(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if pending.first?.0 == id { pending.removeFirst() }
    }
    private func latest() -> Task<Void, Error>? { lock.lock(); defer { lock.unlock() }; return tail }
    func drain() async throws {
        do { try await latest()?.value }
        catch {
            // Retry a rolled-back head even when no later producer flush arrives.
            lock.withLock { startPumpLocked() }
            try await latest()?.value
        }
    }
}

extension TimeProducerBatch {
    var epoch: Int64 {
        switch self {
        case .events(let value): return value.epoch
        case .activity(let values): return values.first?.epoch ?? 0
        case .foreground(let values): return values.first?.epoch ?? 0
        }
    }
}
