import Foundation

/// Bounded, process-local diagnostics. No automatic file/OS-log writes or input payloads.
final class BriefDiagnostics: @unchecked Sendable {
    static let shared = BriefDiagnostics()
    enum Event: String, Codable { case sample, boundary, began, configuration, desktop, presentation, lifecycle }
    enum Source: String, Codable { case key, click, scroll, activity, advance, kpm, app, locked, sleep, keyboardSwitch, idle }
    enum Decision: String, Codable {
        case eligible, belowThreshold, waitingNextInput, waitingDesktop, queued, shown
        case fullScreenSkip, disabled, dismissed, expired, hidden, reset, staleEpoch, previewStarted
    }
    enum Scope: String, Codable { case session, preview }
    struct Entry: Codable {
        var time = Date()
        var event: Event
        var scope: Scope = .session
        var source: Source?
        var reason: Source?
        var decision: Decision?
        var summaryID: UUID?
        var sessionEndedAt: Date?
        var thresholdSeconds: Double?
        var sampledIdleSeconds: Double?
        var sampleAgeSeconds: Double?
        var activityAgeSeconds: Double?
        var sampleGapSeconds: Double?
        var sampleValid: Bool?
        var enabled: Bool?
        var desktopReady: Bool?
        var fullScreen: Bool?
        var hideInFullScreen: Bool?
        var hasSession: Bool?
        var epoch: UInt64?
    }
    private let lock = NSLock()
    private var entries: [Entry] = []
    private let capacity: Int
    private let retention: TimeInterval
    init(capacity: Int = 2_000, retention: TimeInterval = 4 * 3600) {
        self.capacity = max(1, capacity); self.retention = max(0, retention)
    }
    func record(_ entry: Entry) {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.time < entry.time.addingTimeInterval(-retention) }
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }
    func snapshot(now: Date = .now) -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.time < now.addingTimeInterval(-retention) }
        return entries
    }
    func exportData(now: Date = .now) throws -> Data {
        struct Report: Encodable {
            let formatVersion = 1
            let exportedAt: Date
            let appVersion: String
            let build: String
            let entries: [Entry]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Report(exportedAt: now,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            entries: snapshot(now: now)))
    }
}

extension BriefEndReason {
    var diagnosticSource: BriefDiagnostics.Source {
        switch self {
        case .idle: return .idle
        case .locked: return .locked
        case .sleep: return .sleep
        case .keyboardSwitch: return .keyboardSwitch
        }
    }
}
extension BriefInput {
    var diagnosticSource: BriefDiagnostics.Source {
        switch self {
        case .key: return .key
        case .click: return .click
        case .scroll: return .scroll
        case .activity: return .activity
        case .advance: return .advance
        case .kpm: return .kpm
        case .app: return .app
        case let .end(reason, _): return reason.diagnosticSource
        }
    }
}
