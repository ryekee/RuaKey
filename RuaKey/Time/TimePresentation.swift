import Foundation

/// Statistical labels and event instants have different formatting contracts.
enum TimePresentation {
    static func date(_ date: Date, style: Date.FormatStyle.DateStyle = .abbreviated, calendar: Calendar) -> String {
        date.formatted(Date.FormatStyle(date: style, time: .omitted, calendar: calendar, timeZone: calendar.timeZone))
    }
    static func monthDay(_ date: Date, calendar: Calendar) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day())
    }
    static func monthYear(_ date: Date, calendar: Calendar, wide: Bool = false) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(wide ? .wide : .abbreviated).year())
    }
}
