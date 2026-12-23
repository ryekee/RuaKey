import Foundation

struct TimeBoundary: Codable, Sendable {
    let transitionID: UUID
    let epoch: Int64 // new epoch; old epoch = epoch - 1
    let observation: DayObservation
    let oldAssignment: DayAssignment
    let advance: DayAdvance
}

enum TimeProducerBatch: Sendable {
    case events(EventAggregator.FlushBatch)
    case activity([IdleWatcher.ActivitySnapshot])
    case foreground([AppContextWatcher.ForegroundWindow])
    var source: String {
        switch self { case .events: return "events"; case .activity: return "activity"; case .foreground: return "foreground" }
    }
}

struct ProducerSealAck: Sendable {
    let producerID: String
    let batchID: UUID
}
