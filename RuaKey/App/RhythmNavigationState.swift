import Foundation

/// Rhythm 的周期浏览不能覆盖其他页面共享的日期和范围。
struct RhythmNavigationState {
    private var previous: (date: Date, range: ViewRange)?

    mutating func transition(from oldPage: String, to newPage: String,
                             date: Date, range: ViewRange) -> (date: Date, range: ViewRange) {
        if newPage == "rhythm", oldPage != "rhythm" {
            previous = (date, range)
            return (date, range == .day ? .week : range)
        }
        if oldPage == "rhythm", newPage != "rhythm", let saved = previous {
            previous = nil
            return saved
        }
        return (date, range)
    }
}
