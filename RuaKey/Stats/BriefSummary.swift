import Foundation

/// Ephemeral clocks and category totals only. Never persisted as an input event stream.
struct BriefInstant: Equatable, Sendable {
    let wall: Date
    let monotonic: TimeInterval
    var timeZoneIdentifier: String = TimeZone.current.identifier
    static var now: Self { Self(wall: Date(), monotonic: ProcessInfo.processInfo.systemUptime) }
}
struct BriefKeyboard: Equatable, Sendable {
    let id: String
    let displayName: String
}
struct BriefAppMetric: Equatable, Sendable {
    let bundleID: String
    let displayName: String
    let activeSeconds: TimeInterval
    let keystrokes: Int
}
enum BriefEndReason: Equatable, Sendable { case idle, locked, sleep, keyboardSwitch }
struct BriefSummary: Equatable, Identifiable, Sendable {
    let id: UUID
    let keyboard: BriefKeyboard
    let startedAt: Date
    let endedAt: Date
    let duration: TimeInterval
    let keystrokes: Int
    let peakKPM: Int
    let clicks: Int
    let scrollLines: Int
    let mostActive: BriefAppMetric?
    let mostKeys: BriefAppMetric?
    var startedTimeZone: String = TimeZone.current.identifier
    var endedTimeZone: String = TimeZone.current.identifier
    var averageKPM: Double? { duration >= 1 ? Double(keystrokes) * 60 / duration : nil }
}
enum BriefInput: Sendable {
    case key(BriefKeyboard, isModifier: Bool, at: BriefInstant)
    case kpm(value: Int, at: BriefInstant)
    case click(at: BriefInstant)
    case scroll(lines: Int, at: BriefInstant)
    case app(AppContext, at: BriefInstant)
    case activity(lastInputAt: BriefInstant, sampledAt: BriefInstant)
    case advance(at: BriefInstant)
    case end(BriefEndReason, at: BriefInstant)
}

/// Bounded display strings, with an unabridged value for help and accessibility.
struct BriefReadoutValue {
    let display: String
    let full: String
    init(count: Int) {
        full = count.formatted()
        display = count >= 1_000_000_000_000_000
            ? count.formatted(.number.notation(.scientific).precision(.fractionLength(0...2)))
            : count >= 100_000
            ? count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) : full
    }
    init(kpm: Double?) {
        guard let kpm, kpm.isFinite, kpm >= 0 else { display = "—"; full = "—"; return }
        let rounded = kpm.rounded()
        full = rounded.formatted(.number.precision(.fractionLength(0)))
        // Foundation's compact notation stops at T; beyond that it grows wide again.
        display = rounded >= 1_000_000_000_000_000
            ? rounded.formatted(.number.notation(.scientific).precision(.fractionLength(0...2)))
            : rounded >= 100_000
            ? rounded.formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) : full
    }
}
enum BriefEffect: Equatable, Sendable {
    case began
    case ended(BriefSummary?, reason: BriefEndReason)
}

struct BriefConfiguration: Sendable {
    let enabled: Bool
    let idleThreshold: TimeInterval
    let epoch: UInt64
    let identities: KeyboardIdentitySnapshot
}
struct BriefSignal: Sendable {
    let epoch: UInt64
    let effects: [BriefEffect]
}
