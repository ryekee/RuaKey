import Foundation

struct LocalDay: Hashable, Comparable, Codable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }

    /// A label only: UTC midnight carries no event time or actual day boundary.
    var labelDate: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

struct TimeContext: Equatable, Codable, Sendable {
    let id: UUID
    let timeZoneIdentifier: String
    let rulesVersion: Int

    init(id: UUID = UUID(), timeZoneIdentifier: String, rulesVersion: Int = 1) {
        precondition(TimeZone(identifier: timeZoneIdentifier) != nil)
        self.id = id
        self.timeZoneIdentifier = timeZoneIdentifier
        self.rulesVersion = rulesVersion
    }

    var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: timeZoneIdentifier)!
        return value
    }

    func localDay(at date: Date) -> LocalDay {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return LocalDay(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    func hasSameRules(as other: TimeContext) -> Bool {
        timeZoneIdentifier == other.timeZoneIdentifier && rulesVersion == other.rulesVersion
    }
}

struct DayAssignment: Equatable, Codable, Sendable {
    let dayID: UUID
    let sequence: Int64
    let label: LocalDay
    let context: TimeContext
}

enum DayContinuity: String, Codable, Sendable {
    case confirmed, unknown, legacyBaseline
}

struct StatisticalDayChange: Equatable, Codable, Sendable {
    let assignment: DayAssignment
    let openedAt: Date
    let endedAt: Date?
    let continuity: DayContinuity
}

struct DayAdvance: Equatable, Codable, Sendable {
    let assignment: DayAssignment
    let openedDays: [StatisticalDayChange]
    let closedDays: [StatisticalDayChange]
    let continuity: DayContinuity
    let state: DayTrackerState
    var closedDayIDs: [UUID] { closedDays.map(\.assignment.dayID) }
}

struct DayTrackerState: Equatable, Codable, Sendable {
    var current: DayAssignment
    var openedAt: Date
    var lastObservedAt: Date
    var continuity: DayContinuity

    static func initial(at date: Date, context: TimeContext, sequence: Int64 = 0) -> Self {
        Self(current: DayAssignment(dayID: UUID(), sequence: sequence,
                                    label: context.localDay(at: date), context: context),
             openedAt: date, lastObservedAt: date, continuity: .confirmed)
    }

    var nextBoundary: Date {
        let calendar = current.context.calendar
        // Advance the label in its UTC carrier, then resolve that next date in the
        // destination. Resolving a skipped current date first can skip two days.
        var carrier = Calendar(identifier: .gregorian)
        carrier.timeZone = TimeZone(secondsFromGMT: 0)!
        let nextLabel = carrier.date(byAdding: .day, value: 1, to: current.label.labelDate)!
        let components = carrier.dateComponents([.year, .month, .day], from: nextLabel)
        return calendar.date(from: components)!

    }
}

enum DayObservation: Equatable, Codable, Sendable {
    case clockTick(at: Date, context: TimeContext)
    case confirmedTimeZoneChange(at: Date, context: TimeContext)
    case resume(at: Date, context: TimeContext)
    case wallClockCorrection(at: Date, context: TimeContext)

    var instant: Date {
        switch self {
        case .clockTick(let at, _), .confirmedTimeZoneChange(let at, _),
             .resume(let at, _), .wallClockCorrection(let at, _): return at
        }
    }
    var context: TimeContext {
        switch self {
        case .clockTick(_, let context), .confirmedTimeZoneChange(_, let context),
             .resume(_, let context), .wallClockCorrection(_, let context): return context
        }
    }
}
