import Foundation
import SwiftData

/// Clock labels use the recorded timezone change history. Calendar dates remain
/// immutable statistical labels; timestamps remain absolute instants.
struct CapturedClock: Sendable {
    struct Change: Sendable { let instant: Date; let identifier: String }
    var baseline: String = "GMT"
    var changes: [Change] = []

    func calendar(at instant: Date) -> Calendar {
        let identifier = changes.last(where: { $0.instant <= instant })?.identifier ?? baseline
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    func label(_ instant: Date) -> String {
        let calendar = calendar(at: instant)
        return instant.formatted(Date.FormatStyle(date: .omitted, time: .shortened,
            calendar: calendar, timeZone: calendar.timeZone).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
    static func read(_ context: ModelContext) -> CapturedClock {
        let migration = (try? context.fetch(FetchDescriptor<TimeMigrationState>()))?.first
        let rows = (try? context.fetch(FetchDescriptor<TimeContextRecord>())) ?? []
        return CapturedClock(baseline: migration?.baselineIdentifier ?? TimeZone.current.identifier,
            changes: rows.compactMap { row in row.observedAt.map { Change(instant: $0, identifier: row.identifier) } }
                .sorted { $0.instant < $1.instant })
    }
}
