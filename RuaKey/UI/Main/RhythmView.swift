import SwiftUI

struct RhythmView: View {
    @Environment(AppState.self) private var app
    @State private var historyDay: Date?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if app.rhythmActiveSeconds + app.rhythmIdleSeconds > 0 || currentHistory.contains(where: { $0.count > 0 })
                    || app.historyHourly.contains(where: { $0 > 0 }) {
                    activeTimeCard
                    HStack(alignment: .top, spacing: 16) {
                        rhythmClockCard.frame(maxWidth: .infinity)
                        yearHeatmapCard.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .fixedSize(horizontal: false, vertical: true)   // 行高 = 较高的时钟卡,年历撑齐
                    ridgeCard
                    punchcardCard
                    historyChartCard
                    historyWeekdayCard
                } else {
                    ActivityEmptyView(.rhythm)
                    if app.yearHeatmap.contains(where: { $0.count > 0 }) { yearHeatmapCard }
                }
            }
            .padding(20)
            .rkPageWidth()
        }
        .tint(RKColor.amber)
        .rkScreenBackground()
        .task { app.refreshHistorySection() }
    }

    // MARK: - Shared display helpers

    private static let mmdd: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM/dd"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()
    private static let yyyymm: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy/MM"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()
    private static let hourClock: [String] = (0..<24).map { String(format: "%02d:00", $0) }
    private func mmddStr(_ d: Date) -> String { Self.mmdd.string(from: d) }
    private func emptyState(_ s: String) -> some View {
        Text(s).font(RKFont.mono(12)).foregroundStyle(RKColor.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
    }

    // MARK: - Active time

    private var activeTimeCard: some View {
        let active = app.rhythmActiveSeconds, idle = app.rhythmIdleSeconds
        let total = max(active + idle, 1)
        let pct = Double(active) / Double(total)
        let trend = app.rhythmActiveTrend
        let activeDays = trend.map(\.count).filter { $0 > 0 }
        let avgActiveHours = activeDays.isEmpty ? 0 : Double(activeDays.reduce(0, +)) / Double(activeDays.count) / 3600
        let longestActiveHours = Double(trend.map(\.count).max() ?? 0) / 3600
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Active time"), icon: "clock.badge.checkmark")
            if active + idle == 0 {
                emptyState(String(localized: "// no activity in range"))
            } else {
                HStack(alignment: .center, spacing: 24) {
                    Canvas { ctx, size in
                        let r = min(size.width, size.height) / 2 - 6
                        let c = CGPoint(x: size.width / 2, y: size.height / 2)
                        let track = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                        ctx.stroke(track, with: .color(RKColor.elevated), lineWidth: 12)
                        var arc = Path()
                        arc.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * pct), clockwise: false)
                        ctx.stroke(arc, with: .color(RKColor.domTime), style: StrokeStyle(lineWidth: 12, lineCap: .round))   // 活跃时长 = 时间域
                        ctx.draw(Text("\(Int(pct * 100))%").font(RKFont.display(RKFont.RKType.d3)).foregroundStyle(RKColor.textPrimary), at: c, anchor: .center)
                        ctx.draw(Text("ACTIVE").font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary), at: CGPoint(x: c.x, y: c.y + 18), anchor: .center)
                    }
                    .frame(width: 120, height: 120)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 16) {
                            RKStatReadout(label: String(localized: "TOTAL"), value: String(localized: "\(String(format: "%.1f", Double(active) / 3600))h"), tint: RKColor.domTime, size: 20)
                            RKStatReadout(label: String(localized: "AVG/DAY"), value: String(localized: "\(String(format: "%.1f", avgActiveHours))h"), size: 20)
                            RKStatReadout(label: String(localized: "LONGEST"), value: String(localized: "\(String(format: "%.1f", longestActiveHours))h"), tint: RKColor.domTime, size: 20)
                        }
                        if !trend.isEmpty {
                            RKBars(values: trend.map { $0.count / 60 }, labels: [], xLabels: trend.map { mmddStr($0.day) }, tinting: .recency, tint: RKColor.domTime, height: 64)
                                .id(app.viewRange)
                        }
                        Text("per-day active minutes").font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
                    }
                }
            }
        }
        .rkPanel()
    }

    // MARK: - Punch-card

    private var punchcardCard: some View {
        let g = app.punchcard
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Punch-card"), icon: "calendar.day.timeline.left")
            if g.flatMap({ $0 }).allSatisfy({ $0 == 0 }) {
                emptyState(String(localized: "// no data in range"))
            } else {
                PunchcardCanvas(grid: g)
            }
        }
        .rkPanel()
    }

    // MARK: - History chart

    private var historyChartCard: some View {
        let history = currentHistory
        let baselines = historyIsMonthly ? [:] : Self.weekdayBaselines(
            history: history, calendarDays: app.yearHeatmap,
            firstDay: app.lifetimeFirstDay, calendar: app.statisticalCalendar
        )
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Keys over time"), icon: "chart.bar.xaxis") {
                if !baselines.isEmpty {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(RKColor.textTertiary.opacity(0.4))
                            .frame(width: 10, height: 10)
                        Text("Avg. of previous 4 matching weekdays")
                    }.font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                }
            }
            if history.isEmpty || (history.map(\.count).max() ?? 0) == 0 && baselines.isEmpty {
                emptyState(String(localized: "// no history yet"))
            } else if historyIsMonthly {
                RKBars(values: history.map(\.count), labels: historyLabels, xLabels: historyXLabels,
                       tinting: .heat, domain: RKColor.domTime, height: 200)
            } else {
                DailyComparisonBars(history: history, tint: RKColor.domTime, selection: $historyDay,
                                    labels: historyLabels, baselines: baselines) { date in
                    let count = history.first { $0.day == date }?.count ?? 0
                    let value = mmddStr(date) + "  ·  " + String(localized: "keystrokes") + "  " + count.formatted(.number)
                    guard let baseline = baselines[date] else { return value }
                    let delta = count - baseline
                    let difference = (delta > 0 ? "+" : "") + delta.formatted(.number)
                    return [value, String(localized: "Baseline") + "  " + baseline.formatted(.number),
                            String(localized: "Difference") + "  " + difference].joined(separator: "  ·  ")
                }
                .id(app.viewRange)
            }
        }
        .rkPanel()
    }

    /// Use calendar dates, not offsets into a travel-aware history. A skipped day is
    /// not a zero. Require all four prior weekdays before displaying a comparison.
    static func weekdayBaselines(history: [DailyCount], calendarDays: [DailyCount],
                                 firstDay: Date?, calendar: Calendar) -> [Date: Int] {
        var counts: [Date: Int] = [:]
        for sample in calendarDays + history where sample.isExperienced && sample.day >= (firstDay ?? .distantPast) {
            counts[sample.day] = sample.count
        }
        var result: [Date: Int] = [:]
        for day in history where day.isExperienced {
            let prior = (1...4).compactMap { week in
                calendar.date(byAdding: .day, value: -7 * week, to: day.day).flatMap { counts[$0] }
            }
            if prior.count == 4 {
                result[day.day] = Int((Double(prior.reduce(0, +)) / 4).rounded())
            }
        }
        return result
    }

    /// Day/Week/Month 用按日序列;All 用按月序列(全历史)。
    private var currentHistory: [DailyCount] {
        app.viewRange == .all ? app.monthlyHistoryAll : app.rhythmDaily
    }

    private var historyIsMonthly: Bool { app.viewRange == .all }

    private var historyXLabels: [String] {
        currentHistory.map { historyIsMonthly ? Self.yyyymm.string(from: $0.day) : mmddStr($0.day) }
    }

    private var historyLabels: [String] {
        let cal = app.statisticalCalendar
        let count = currentHistory.count
        let step: Int
        switch app.viewRange {
        case .day, .week: step = 1
        case .biweek:     step = 2
        case .month:      step = 5
        case .all:        step = max(1, count / 6)   // 全历史:约 6 个标签,别太密
        }
        return currentHistory.enumerated().map { i, dc in
            guard i % step == 0 else { return "" }
            if historyIsMonthly { return Self.yyyymm.string(from: dc.day) }
            return "\(cal.component(.day, from: dc.day))"
        }
    }

    // MARK: - Yearly heatmap

    private var yearHeatmapCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Activity calendar"), icon: "calendar")
            if app.yearHeatmap.isEmpty || (app.yearHeatmap.map(\.count).max() ?? 0) == 0 {
                emptyState(String(localized: "// no activity yet")).frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)   // 与左侧时钟卡等高时,年历垂直居中
                YearHeatmapCanvas(days: app.yearHeatmap, calendar: app.statisticalCalendar, dateLabel: { mmddStr($0) })
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: .infinity)
        .rkPanel()
    }

    // MARK: - Ridgeline(当前窗口末尾 7 天逐时叠排;看今天=近 7 天,看历史窗口=该窗口末 7 天)

    private static let ridgeLabel: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()

    private var ridgeCard: some View {
        let ridge = app.rhythmRidge
        let hasData = ridge.contains { $0.hours.contains { $0 > 0 } }
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Last 7 days"), icon: "waveform.path.ecg")
            if !hasData {
                emptyState(String(localized: "// no activity in the last 7 days"))
            } else {
                RKRidge(days: ridge.map { RKRidgeDay(label: Self.ridgeLabel.string(from: $0.day).uppercased(), values: $0.hours) },
                        domain: RKColor.domTime)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
        }
        .rkPanel()
    }

    // MARK: - Hour of day (windowed) — 径向时钟 hero

    private var rhythmClockCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Hour of day"), icon: "clock")
            if (app.historyHourly.max() ?? 0) == 0 {
                emptyState(String(localized: "// no data in range"))
            } else {
                RKClock(hours: app.historyHourly, domain: RKColor.domTime)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .id(app.viewRange)
            }
        }
        .rkPanel()
    }

    // MARK: - Day of week (windowed)

    private var historyWeekdayCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Day of week"), icon: "calendar.day.timeline.left")
            if (app.historyWeekday.max() ?? 0) == 0 {
                emptyState(String(localized: "// no data in range"))
            } else {
                let cal = app.statisticalCalendar
                let firstWeekday = cal.firstWeekday
                let symbols = cal.shortWeekdaySymbols
                let values = (0..<7).map { app.historyWeekday[(firstWeekday - 1 + $0) % 7] }
                let labels = (0..<7).map { symbols[(firstWeekday - 1 + $0) % 7] }
                RKBars(values: values, labels: labels, xLabels: labels, tinting: .heat, domain: RKColor.domTime, height: 140)
                    .id(app.viewRange)
            }
        }
        .rkPanel()
    }
}

// MARK: - Punch-card (Canvas + hover)

/// 24h × 7天 打点图(源真原型 rkPunch):每格一个**圆点**,半径随强度(√t)、色走 `ramp(domTime, ·)`
/// 双编码;空格 = 小灰点。左侧星期标签(随 locale firstWeekday 排,周一首)、底部 00/06/12/18 钟点。
/// hover 放大该点并跟手浮出读数。`hover.w` 存的是 **grid 的 weekday 索引**(0=Sun)。
private struct PunchcardCanvas: View {
    let grid: [[Int]]   // [weekday 0..6 (0=Sun)][hour 0..23]
    @State private var hover: (w: Int, h: Int)? = nil
    @State private var hoverPt: CGPoint = .zero
    @State private var width: CGFloat = 0
    private let labelW: CGFloat = 38
    private let padT: CGFloat = 4
    private let padB: CGFloat = 18

    var body: some View {
        let maxV = grid.flatMap { $0 }.max() ?? 1
        let cal = Calendar.current
        let syms = cal.shortWeekdaySymbols                          // index 0 = Sunday
        let rowWd = (0..<7).map { (cal.firstWeekday - 1 + $0) % 7 } // 显示行 r → grid weekday 索引
        let cell = width > labelW ? (width - labelW) / 24 : 0
        let height = cell > 0 ? cell * 7 + padT + padB : 180

        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let cell = (size.width - labelW) / 24
                for r in 0..<7 {
                    let gw = rowWd[r]
                    let cy = padT + CGFloat(r) * cell + cell / 2
                    ctx.draw(Text(syms[gw].uppercased()).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary),
                             at: CGPoint(x: labelW - 8, y: cy), anchor: .trailing)
                    for h in 0..<24 {
                        let v = grid[gw][h]
                        let t = maxV > 0 ? Double(v) / Double(maxV) : 0
                        let cx = labelW + CGFloat(h) * cell + cell / 2
                        let isHov = hover.map { $0.w == gw && $0.h == h } ?? false
                        let rr = (v == 0 ? 1.2 : 1.5 + CGFloat(t.squareRoot()) * (cell / 2 - 3.5)) + (isHov ? 1 : 0)
                        let col = v == 0 ? RKColor.noData : RKColor.ramp(RKColor.domTime, 0.25 + t * 0.75)
                        ctx.fill(Path(ellipseIn: CGRect(x: cx - rr, y: cy - rr, width: 2 * rr, height: 2 * rr)),
                                 with: .color(col))
                        if isHov {
                            ctx.stroke(Path(ellipseIn: CGRect(x: cx - rr - 1.5, y: cy - rr - 1.5, width: 2 * rr + 3, height: 2 * rr + 3)),
                                       with: .color(RKColor.textPrimary.opacity(0.8)), lineWidth: 1)
                        }
                    }
                }
                for h in stride(from: 0, to: 24, by: 6) {
                    ctx.draw(Text(String(format: "%02d", h)).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary),
                             at: CGPoint(x: labelW + CGFloat(h) * cell + cell / 2, y: padT + 7 * cell + padB / 2), anchor: .center)
                }
            }
            if let hv = hover, cell > 0 {
                rkReadoutLabel(grid[hv.w][hv.h].formatted(.number), coord: "\(syms[hv.w].uppercased()) \(String(format: "%02d:00", hv.h))")
                    .position(x: min(max(hoverPt.x, 44), max(width - 44, 44)), y: max(hoverPt.y - 16, 10))
            }
        }
        .frame(height: height)
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.width, initial: true) { _, w in width = w }
        })
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                hoverPt = pt
                guard cell > 0, pt.x >= labelW, pt.y >= padT, pt.y < padT + 7 * cell else { hover = nil; return }
                let h = Int((pt.x - labelW) / cell)
                let r = Int((pt.y - padT) / cell)
                hover = (0..<7).contains(r) && (0..<24).contains(h) ? (rowWd[r], h) : nil
            case .ended:
                hover = nil
            }
        }
    }
}

// MARK: - Year heatmap (Canvas)

/// 年历热力。**折带布局**:整年按可用宽折成 N 个横带(像挂历那样上下分段),
/// 这样窄卡片里格子也能保持正常大小(满宽时自然只 1 带 = GitHub 单行观感)。
private struct YearHeatmapCanvas: View {
    let days: [DailyCount]
    let calendar: Calendar
    let dateLabel: (Date) -> String
    private let leftMargin: CGFloat = 18
    private let pitch: CGFloat = 13       // 目标格距(折带保证它不缩小)
    private let bandGap: CGFloat = 12     // 带间距
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero
    @State private var width: CGFloat = 0

    private var cell: CGFloat { pitch - 2 }
    private var bandH: CGFloat { 7 * pitch }

    var body: some View {
        let cal = calendar
        let firstWeekday = cal.firstWeekday
        let maxCount = max(days.map(\.count).max() ?? 1, 1)
        let symbols = cal.veryShortWeekdaySymbols
        let shifted = (0..<7).map { symbols[(firstWeekday - 1 + $0) % 7] }
        // 每天的 (绝对周号, 星期行)
        let wr: [(week: Int, row: Int)] = days.enumerated().map { idx, dc in
            let weekday = cal.component(.weekday, from: dc.day)
            return (idx / 7, (weekday - firstWeekday + 7) % 7)
        }
        let totalWeeks = max((days.count + 6) / 7, 1)
        // 每带放多少周(按宽度)→ 折成多少带。未测到宽前按整年单带兜底。
        let perBand = width > leftMargin ? max(Int((width - leftMargin) / pitch), 1) : totalWeeks
        let bands = max((totalWeeks + perBand - 1) / perBand, 1)
        let h = CGFloat(bands) * bandH + CGFloat(bands - 1) * bandGap

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                for (idx, dc) in days.enumerated() {
                    let band = wr[idx].week / perBand
                    let col = wr[idx].week % perBand
                    let rect = CGRect(x: leftMargin + CGFloat(col) * pitch,
                                      y: CGFloat(band) * (bandH + bandGap) + CGFloat(wr[idx].row) * pitch,
                                      width: cell, height: cell)
                    let fill: Color = dc.count == 0
                        ? RKColor.noData
                        : RKColor.ramp(RKColor.domTime, 0.18 + 0.82 * (Double(dc.count) / Double(maxCount)).squareRoot())
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(fill))
                    if !dc.isExperienced {
                        ctx.stroke(Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 1),
                                   with: .color(RKColor.separator), lineWidth: 0.5)
                    }
                    if hover == idx {
                        ctx.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: 2),
                                   with: .color(RKColor.textPrimary), lineWidth: 1.5)
                    }
                }
                // 每带左侧星期标签
                for band in 0..<bands {
                    for r in [1, 3, 5] {
                        let y = CGFloat(band) * (bandH + bandGap) + CGFloat(r) * pitch + cell / 2
                        ctx.draw(Text(shifted[r]).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary),
                                 at: CGPoint(x: 0, y: y), anchor: .leading)
                    }
                }
            }
            if let hidx = hover, hidx < days.count {
                rkReadoutLabel(days[hidx].isExperienced ? days[hidx].count.formatted(.number) : String(localized: "Not observed"), coord: dateLabel(days[hidx].day))
                    .position(x: min(max(hoverPt.x, 30), max(width - 30, 30)), y: max(hoverPt.y - 16, 10))
            }
        }
        .frame(height: h)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.width, initial: true) { _, w in width = w }
        })
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                hoverPt = pt
                guard pt.x >= leftMargin else { hover = nil; return }
                let band = Int(pt.y / (bandH + bandGap))
                let row = Int((pt.y - CGFloat(band) * (bandH + bandGap)) / pitch)
                let col = Int((pt.x - leftMargin) / pitch)
                let week = band * perBand + col
                hover = (0..<7).contains(row) ? wr.firstIndex(where: { $0.week == week && $0.row == row }) : nil
            case .ended:
                hover = nil
            }
        }
    }
}
