import SwiftUI
import SwiftData

/// Keep the current range. Only suggest a date when this page has data in another period.
struct ActivityEmptyView: View {
    @Environment(AppState.self) private var app
    let page: MainView
    @State private var recent: Date?

    init(_ page: MainView) { self.page = page }

    private var range: ViewRange {
        switch page {
        case .dashboard, .balance: .day
        case .records: .all
        default: app.viewRange
        }
    }

    private var message: String {
        if !app.isViewingCurrentPeriod(range: range) { return String(localized: "No activity in this period") }
        if app.permission == .denied { return String(localized: "Input Monitoring is off") }
        if app.permission == .granted && !app.isMonitoring { return String(localized: "Paused") }
        switch page {
        case .apps: return String(localized: "// no app data yet")
        case .sources: return String(localized: "// no keyboards detected")
        case .mouse: return String(localized: "No mouse activity yet")
        default: return String(localized: "Type a few keys to see your stats")
        }
    }

    var body: some View {
        let isCurrent = app.isViewingCurrentPeriod(range: range)
        VStack(spacing: 12) {
            RKIcon(name: page.symbol, size: 26, color: RKColor.textTertiary)
            Text(message).font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
            if isCurrent && app.permission == .denied {
                Button("Set up permission →") { app.reopenOnboarding() }
            } else if isCurrent && app.permission == .granted && !app.isMonitoring {
                Button("Resume capture") { app.start() }
            } else if let recent, recent <= app.latestSelectableDay,
                      range.window(anchor: recent, calendar: app.statisticalCalendar).start != range.window(anchor: app.selectedDate, calendar: app.statisticalCalendar).start {
                Button("View latest activity") { app.setSelectedDate(recent) }
            } else if !isCurrent {
                Button("Today") { app.goToToday() }
            }
        }
        .font(RKFont.mono(12, weight: .semibold))
        .buttonStyle(.plain)
        .foregroundStyle(RKColor.amber)
        .frame(maxWidth: .infinity, minHeight: 200)
        .task(id: range) {
            recent = nil
            guard range != .all else { return }
            let container = DataStore.shared.container
            let target = page
            let day = await Task.detached(priority: .utility) {
                Self.latestDay(for: target, context: ModelContext(container))
            }.value
            if !Task.isCancelled { recent = day }
        }
    }

    nonisolated static func latestDay(for page: MainView, context: ModelContext) -> Date? {
        func latest<T: PersistentModel>(_ day: KeyPath<T, Date> & Sendable, _ predicate: Predicate<T>) -> Date? {
            var fetch = FetchDescriptor<T>(predicate: predicate, sortBy: [SortDescriptor(day, order: .reverse)])
            fetch.fetchLimit = 1
            return try? context.fetch(fetch).first?[keyPath: day]
        }
        switch page {
        case .apps:
            return latest(\AppDailySummary.day, #Predicate<AppDailySummary> { $0.keystrokes > 0 || $0.leftClicks > 0 || $0.foregroundSeconds > 0 })
        case .sources:
            return latest(\DeviceDailySummary.day, #Predicate<DeviceDailySummary> { $0.total > 0 })
        case .heatmap:
            return latest(\KeyPressCount.day, #Predicate<KeyPressCount> { $0.count > 0 })
        case .mouse:
            return latest(\MouseDailySummary.day, #Predicate<MouseDailySummary> { $0.leftClicks > 0 || $0.rightClicks > 0 || $0.middleClicks > 0 || $0.scrollLines > 0 })
        case .balance:
            return latest(\DailyModeSummary.day, #Predicate<DailyModeSummary> { $0.typingSeconds > 0 || $0.pointingSeconds > 0 || $0.mixedSeconds > 0 })
        case .rhythm:
            let active = latest(\ActivityBucket.day, #Predicate<ActivityBucket> { $0.activeSeconds > 0 || $0.idleSeconds > 0 })
            let typing = latest(\DailySummary.day, #Predicate<DailySummary> { $0.total > 0 })
            return [active, typing].compactMap { $0 }.max()
        case .records: return nil
        default: return latest(\DailySummary.day, #Predicate<DailySummary> { $0.total > 0 })
        }
    }
}
