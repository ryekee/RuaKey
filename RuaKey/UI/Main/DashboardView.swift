import SwiftUI

struct DashboardView: View {
    @Environment(AppState.self) private var app
    @State private var milestonePulseActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previousSnapshotDay: Date?
    @State private var contentWidth: CGFloat = 0
    @State private var hoveredApp: Int? = nil
    @State private var deviceHover: Int? = nil   // By-keyboard donut ↔ 图例联动

    /// 卡片区可用宽度 = 视口宽 − 两侧 padding(20)。
    private var cardsWidth: CGFloat { min(contentWidth, RKLayout.maxContentWidth) - 40 }

    // hover 读数的横轴坐标格式器
    private static let mmdd: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM/dd"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()
    private static let hourClock: [String] = (0..<24).map { String(format: "%02d:00", $0) }
    private func mmddStr(_ d: Date) -> String { Self.mmdd.string(from: d) }

    var body: some View {
        @Bindable var app = app
        // selectedDate changes before an uncached day loads. Choose the curve when its data arrives.
        let snapshotDay: Date? = app.baselinesForDay == .distantPast ? nil : app.baselinesForDay
        let switchedDay = previousSnapshotDay != nil && snapshotDay != nil && previousSnapshotDay != snapshotDay
        ScrollView {
            // Four fixed sections: use their measured heights throughout the scroll gesture.
            VStack(alignment: .leading, spacing: 28) {
                if app.dailyTotals.total > 0 || app.thirtyDayTotal > 0 {
                    section(String(localized: "Overview")) { totalsTiles }
                }
                if app.dailyTotals.total > 0 {
                    section(String(localized: "Activity")) {
                        VStack(alignment: .leading, spacing: 16) {
                            activityTiles
                            todayHourCard
                            if !app.appTimeline.buckets.isEmpty { activityByAppCard }
                            if !app.kpmActivity.sustained.isEmpty { kpmOverTimeCard }
                        }
                    }
                } else {
                    ActivityEmptyView(.dashboard)
                }
                if app.sevenDayTotal > 0 { section(String(localized: "Goal")) { goalCard } }
                if !app.breakdown.isEmpty { section(String(localized: "Devices")) { deviceShareCard } }
            }
            .padding(20)
            .rkPageWidth()
        }
        .environment(\.rkValueAnimation, switchedDay ? (reduceMotion ? nil : RKMotion.dashboardUpdate) : RKMotion.grow)
        .onChange(of: snapshotDay, initial: true) { _, day in previousSnapshotDay = day }
        .tint(RKColor.amber)
        .rkScreenBackground()
        .rkMeasureWidth(into: $contentWidth)
        // task(id:) 在 id 变化时自动取消旧任务——连续两次里程碑间隔 <2s 时,
        // 第一个任务醒来不会提前掐灭第二次的脉冲(裸 Task 会)。
        .task(id: app.lastMilestone) {
            guard !app.lastMilestone.isEmpty else { return }
            milestonePulseActive = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { milestonePulseActive = false }
        }
        .task { app.refreshFingerprint() }
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            RKSectionHeader(title)
            content()
        }
    }

    // MARK: - Tile groups

    private var totalsTiles: some View {
        let week = app.dailyHistory7
        let month = app.dailyHistory30
        let average = week.count == 7 ? Double(app.sevenDayTotal) / 7 : nil
        let previous = DashboardComparison.previousWeek(in: month, current: week)
        let dailyMean = Double(app.thirtyDayTotal) / Double(max(month.count, 1))
        return MetricGrid(columns: rkColumns(available: cardsWidth, maxColumns: 3)) {
            MetricCard(
                icon: "keyboard",
                label: app.isViewingToday ? String(localized: "Today") : String(localized: "Keystrokes"),
                value: app.dailyTotals.total.formatted(.number),
                tint: RKColor.amber,
                subtitle: String(localized: "vs 7-day avg"),
                comparison: DashboardComparison.change(app.dailyTotals.total, from: average),
                miniChart: { RKBarSparkline(values: app.hourlyTotals, xLabels: Self.hourClock, height: 50) }
            )
            .scaleEffect(milestonePulseActive ? 1.04 : 1.0)
            .animation(.easeOut(duration: 0.6), value: milestonePulseActive)

            MetricCard(
                icon: "calendar",
                label: String(localized: "7-Day"),
                value: app.sevenDayTotal.formatted(.number),
                tint: RKColor.amber,
                subtitle: String(localized: "vs prior week"),
                comparison: DashboardComparison.change(app.sevenDayTotal, from: previous),
                miniChart: { RKBarSparkline(values: week.map(\.count),
                                            xLabels: week.map { mmddStr($0.day) }, height: 50) }
            )

            MetricCard(
                icon: "calendar",
                label: String(localized: "30-Day"),
                value: app.thirtyDayTotal.formatted(.number),
                tint: RKColor.amber,
                subtitle: String(localized: "daily avg"),
                comparison: month.isEmpty ? "—" : Int(dailyMean.rounded()).formatted(.number),
                miniChart: { RKBarSparkline(values: month.map(\.count),
                                            xLabels: month.map { mmddStr($0.day) }, height: 50) }
            )
        }
    }

    private var activityTiles: some View {
        MetricGrid(columns: rkColumns(available: cardsWidth, maxColumns: 3)) {
            // 高频 liveKPM 只让这一张子卡订阅；Dashboard 根视图不再每 0.5s 整页重算。
            LiveKPMTile()
                .environment(\.rkValueAnimation, RKMotion.grow)
            StatTile(
                title: String(localized: "Peak KPM"),
                value: app.peakKPM.formatted(.number),
                icon: "speedometer",
                tint: RKColor.achGold,   // 峰值 = 成就色(双轨制:green 收窄为 live 独占)
                caption: app.isViewingToday ? String(localized: "today") : String(localized: "on this day"),
                trend: RKTrendBadge(current: Double(app.peakKPM), average: app.peakKPMAvg7),
                accessory: peakMomentAccessory
            )
            StatTile(
                title: String(localized: "Delete Rate"),
                value: percentString(app.deleteRate),
                icon: "delete.left",
                tint: RKColor.amber,
                caption: String(localized: "\(app.deleteCount.formatted(.number)) deletes"),
                trend: RKTrendBadge(current: app.deleteRate,
                                    average: app.deleteRateAvg7,
                                    format: { "\(Int(($0 * 100).rounded()))%" },
                                    higherIsBetter: false)   // 删除率越低越好 → 反转红绿
            )
        }
    }

    /// Peak KPM 卡片右侧:峰值**何时**达成 + 当时在**哪些 app** 里打字。占大数字右边的空白带,
    /// 两行(时刻 / app 图标)高度 ≤ 数字行,不增卡片高。无峰值数据时返回 nil(卡片照旧)。
    private var peakMomentAccessory: AnyView? {
        guard let pm = app.peakMoment, pm.kpm > 0 else { return nil }
        return AnyView(
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    RKIcon(name: "clock", size: 11, color: RKColor.textTertiary, kind: .chart)
                    Text(app.eventTimeLabel(pm.time))
                        .font(RKFont.mono(10)).foregroundStyle(RKColor.textSecondary)
                }
                if !pm.apps.isEmpty {
                    PeakAppsRow(apps: Array(pm.apps.prefix(3)))
                }
            }
        )
    }

    // MARK: - Goal (today's confetti targets)

    /// 今天要拿 confetti 的两个门槛:Peak KPM / 总击键 各自破「最近 7 天单日最高」。双柱图展示
    /// 过去 7 天,高亮各自的目标值柱(前 6 日纪录),今天破了 → 转绿 + cleared。
    private var goalCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Goal"), icon: "flag.checkered")
            HStack(alignment: .top, spacing: 20) {
                GoalChart(title: String(localized: "PEAK KPM"), icon: "speedometer", series: app.peakKPMHistory7, isViewingToday: app.isViewingToday)
                    .frame(maxWidth: .infinity)
                GoalChart(title: String(localized: "KEYSTROKES"), icon: "keyboard", series: app.dailyHistory7, isViewingToday: app.isViewingToday)
                    .frame(maxWidth: .infinity)
            }
        }
        .rkPanel()
    }

    // MARK: - Activity by app

    private var activityByAppCard: some View {
        let series = app.appTimeline
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "ACTIVITY BY APP"), icon: "square.stack.3d.up.fill") {
                if !series.buckets.isEmpty {
                    let total = series.buckets.reduce(0) { $0 + $1.total }
                    Text("\(total.formatted(.number)) keystrokes")
                        .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                }
            }
            if series.buckets.isEmpty {
                emptyState(String(localized: "// no keystrokes yet today"))
            } else {
                let names = series.apps.map(\.displayName) + (series.hasOther ? [String(localized: "Other")] : [])
                activityLegend(series)
                RKAppActivityBars(buckets: series.buckets, names: names, colors: bandColors(for: series),
                                  clock: app.eventTimeLabel, hovered: $hoveredApp)
            }
        }
        .rkPanel()
    }

    // MARK: - KPM over time (dual-track)

    private var kpmOverTimeCard: some View {
        let s = app.kpmActivity
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "KPM OVER TIME"), icon: "speedometer")
            if let start = s.sustained.first?.t, let end = s.sustained.last?.t {
                let peak = app.peakMoment
                HStack(spacing: 16) {
                    RKStatReadout(label: String(localized: "Active KPM"), value: s.activeKPM.formatted(),
                                  size: RKFont.RKType.d3)
                        .help("Keystrokes per active minute. Pauses of \(StatsQueries.typingPauseSeconds) seconds or longer are excluded.")
                    RKStatReadout(label: String(localized: "Max burst"), value: peak.map { "\($0.kpm) KPM" } ?? "—",
                                  tint: RKColor.achGold, size: RKFont.RKType.d3)
                    RKStatReadout(label: String(localized: "Peak time"), value: peak.map { app.eventTimeLabel($0.time) } ?? "—",
                                  tint: RKColor.textPrimary, size: RKFont.RKType.d3)
                }
                // 线性时间轴(首→末活跃,与正上方 ACTIVITY BY APP 一致);sustained 降采样到 ≤300 点保证 hover 跟手。
                let c = Self.linearKPM(s, peakTime: app.peakMoment?.time)
                RKKPMActivity(
                    day: app.selectedDate,
                    sustained: c.sustained,
                    sustainedTimes: c.times,
                    burstSegments: c.burst,
                    peakKPM: peak?.kpm ?? 0,
                    peakX: c.peakX,
                    height: 180, clockFormatter: app.eventTimeLabel
                )
                RKActivityAxis(start: start, end: end, clock: app.eventTimeLabel)
            } else {
                emptyState(String(localized: "// no typing yet today"))
            }
        }
        .rkPanel()
    }

    /// KPM 双轨的渲染数据(**线性时间轴**,首→末活跃,与 ACTIVITY BY APP 一致):sustained 降采样到
    /// ≤300 点(原每 5s 一点、全天可达数千,直接喂 Shape 会让 hover 每帧重画跟不上光标)+ 平行时刻 +
    /// burst 段(断空段)+ 峰值 x;所有 x 均按真实时间 `(t-start)/span` 线性归一化。
    static func linearKPM(_ s: KPMActivitySeries, peakTime: Date?)
        -> (sustained: [CGPoint], times: [Date], burst: [[CGPoint]], peakX: Double?) {
        let pts = s.sustained
        let n = pts.count
        guard let startT = pts.first?.t, let endT = pts.last?.t else { return ([], [], [], nil) }
        let s0 = startT.timeIntervalSinceReferenceDate
        let span = max(endT.timeIntervalSinceReferenceDate - s0, 1)
        func xOf(_ t: Date) -> Double { min(max((t.timeIntervalSinceReferenceDate - s0) / span, 0), 1) }
        // sustained 均匀降采样(线性下 = 均匀时间);保末点
        var sus: [CGPoint] = []; var times: [Date] = []
        let target = 300
        let stride = n > target ? Int(ceil(Double(n) / Double(target))) : 1
        var k = 0
        while k < n { sus.append(CGPoint(x: xOf(pts[k].t), y: Double(pts[k].sustained))); times.append(pts[k].t); k += stride }
        if let last = pts.last, times.last != last.t {
            sus.append(CGPoint(x: 1, y: Double(last.sustained))); times.append(last.t)
        }
        // burst：真实时间断空段(>7.5s)，x 线性归一化
        let gapLimit = EventAggregator.bucketSeconds * 1.5
        var segs: [[CGPoint]] = []; var cur: [CGPoint] = []; var prev: TimeInterval? = nil
        for p in s.burst {
            let tv = p.id.timeIntervalSinceReferenceDate
            if let pr = prev, tv - pr > gapLimit { if cur.count > 1 { segs.append(cur) }; cur = [] }
            cur.append(CGPoint(x: xOf(p.id), y: Double(p.kpm))); prev = tv
        }
        if cur.count > 1 { segs.append(cur) }
        return (sus, times, segs, peakTime.map(xOf))
    }

    /// Categorical slots match both the legend and the tooltip.
    private func bandColors(for series: AppTimelineSeries) -> [Color] {
        var out = series.apps.indices.map { RKColor.cat($0) }
        if series.hasOther { out.append(RKColor.catOther) }   // "其他"桶 = 序列尾灰(双轨制)
        return out
    }

    private func activityLegend(_ series: AppTimelineSeries) -> some View {
        let otherTotal = series.hasOther
            ? series.buckets.reduce(0) { $0 + ($1.segments.last ?? 0) }
            : 0
        return HStack(spacing: 14) {
            ForEach(Array(series.apps.enumerated()), id: \.element.id) { i, a in
                legendItem(slot: i, color: RKColor.cat(i), name: a.displayName, count: a.dayTotal)
            }
            if series.hasOther {
                legendItem(slot: series.apps.count, color: RKColor.catOther, name: String(localized: "Other"), count: otherTotal)
            }
            Spacer(minLength: 0)
        }
    }

    private func legendItem(slot: Int, color: Color, name: String, count: Int) -> some View {
        let isHovered = hoveredApp == slot
        let dimmed = hoveredApp != nil && !isHovered
        return HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(name)
                .font(.caption)
                .foregroundStyle(isHovered ? RKColor.textPrimary : RKColor.textSecondary)
                .lineLimit(1)
            Text(count.formatted(.number))
                .font(RKFont.mono(11))
                .foregroundStyle(isHovered ? RKColor.textSecondary : RKColor.textTertiary)
        }
        .opacity(dimmed ? 0.45 : 1)
        .scaleEffect(isHovered ? 1.08 : 1.0, anchor: .leading)
        .animation(.easeOut(duration: 0.12), value: hoveredApp)
        .onHover { inside in
            if inside { hoveredApp = slot }
            else if hoveredApp == slot { hoveredApp = nil }
        }
    }

    // MARK: - Device share

    private var deviceShareCard: some View {
        let rows = DashboardComparison.devices(app.breakdown)
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "By keyboard"), icon: "rectangle.split.3x1") {
                if !rows.isEmpty {
                    let count = app.breakdown.count
                    Text(count == 1 ? String(localized: "1 device") : String(localized: "\(count) devices"))
                        .font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                }
            }
            if rows.isEmpty {
                emptyState(String(localized: "// no devices captured yet"))
            } else {
                let segs = rows.enumerated().map { i, row in
                    RKDonutSeg(label: row.displayName, value: row.keystrokes, color: RKColor.cat(i))
                }
                HStack(spacing: 28) {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            if i > 0 { Rectangle().fill(RKColor.separator).frame(height: 1) }
                            deviceRow(row, index: i)
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: deviceHover)
                    RKDonut(segs: segs, size: 190, centerLabel: String(localized: "KEYS"), selection: $deviceHover)
                        .accessibilityHidden(true)
                }
                .onChange(of: rows.map(\.id)) { deviceHover = nil }
            }
        }
        .rkPanel()
    }

    private func deviceRow(_ row: KeyboardBreakdown, index: Int) -> some View {
        let on = deviceHover == index
        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(RKColor.cat(index)).frame(width: 8, height: 8)
            if index < 5 {
                RKTransportIcon(transport: row.transport, size: 12, box: 15, color: RKColor.textTertiary, kind: .chart)
            }
            Text(row.displayName).font(.callout).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(on ? RKColor.textPrimary : RKColor.textSecondary)
            Spacer(minLength: 6)
            Text(row.keystrokes.formatted(.number)).font(RKFont.display(14))
                .foregroundStyle(RKColor.textPrimary)
                .contentTransition(.numericText())
            Text(percentString(row.share)).font(RKFont.mono(11))
                .foregroundStyle(RKColor.textSecondary).frame(width: 46, alignment: .trailing)
        }
        .padding(.vertical, 10).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(on ? RKColor.elevated : .clear))
        .opacity(deviceHover == nil || on ? 1 : 0.4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .onHover { inside in
            if inside { deviceHover = index }
            else if deviceHover == index { deviceHover = nil }
        }
    }

    private var todayHourCard: some View {
        HourlyKeysCard(values: app.hourlyTotals, labels: Self.hourClock, today: app.isViewingToday)
    }

    // MARK: - Helpers

    /// 调用方传入**已含 `// ` 前缀的完整已本地化文案**(让 "// " 前缀留在 key 里)。
    private func emptyState(_ s: String) -> some View {
        Text(s)
            .font(RKFont.mono(12))
            .foregroundStyle(RKColor.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
    }

    private func percentString(_ d: Double) -> String {
        "\(Int((d * 100).rounded()))%"
    }

}

enum DashboardComparison {
    static func previousWeek(in history: [DailyCount], current: [DailyCount]) -> Double? {
        // Ledger days can be missing or reordered across a time-zone change.
        guard history.count >= 14, current.count == 7,
              history.suffix(7).elementsEqual(current, by: { $0.day == $1.day }),
              history.suffix(14).allSatisfy(\.isExperienced) else { return nil }
        return history.suffix(14).prefix(7).reduce(0.0) { $0 + Double($1.count) }
    }

    static func change(_ value: Int, from baseline: Double?) -> String {
        guard let baseline, baseline > 0 else { return "—" }
        let delta = Int(((Double(value) / baseline - 1) * 100).rounded())
        return (delta > 0 ? "+" : "") + delta.formatted(.number) + "%"
    }

    static func devices(_ rows: [KeyboardBreakdown]) -> [KeyboardBreakdown] {
        guard rows.count > 5 else { return rows }
        let rest = rows.dropFirst(5)
        let other = KeyboardBreakdown(id: "aggregate:other", displayName: String(localized: "Other"),
                                      transport: "", keystrokes: rest.reduce(0) { $0 + $1.keystrokes },
                                      share: rest.reduce(0) { $0 + $1.share })
        return Array(rows.prefix(5)) + [other]
    }
}

private struct HourlyKeysCard: View {
    let values: [Int]
    let labels: [String]
    let today: Bool
    @State private var hover: Int?

    var body: some View {
        let peak = values.max() ?? 0
        let focus = hover ?? values.firstIndex(of: peak)
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(today ? String(localized: "Today by hour") : String(localized: "Keys by hour"), icon: "clock") {
                if peak > 0, let focus, values.indices.contains(focus), labels.indices.contains(focus) {
                    HStack(spacing: 6) {
                        if hover == nil { Text("Peak") }
                        Text(labels[focus])
                        Text(values[focus].formatted(.number)).foregroundStyle(RKColor.domKeys)
                    }
                    .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                }
            }
            if peak == 0 {
                Text("// no data yet").font(RKFont.mono(12)).foregroundStyle(RKColor.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
            } else {
                RKBars(values: values, labels: labels.enumerated().map { $0.offset % 3 == 0 ? String($0.element.prefix(2)) : "" },
                       xLabels: labels, height: 140, focusSelection: $hover)
            }
        }
        .rkPanel()
    }
}

// MARK: - MetricCard

private struct MetricCard<MiniChart: View>: View {
    @Environment(\.rkValueAnimation) private var updateAnimation
    let icon: String
    let label: String
    let value: String
    let tint: Color
    let subtitle: String?
    var comparison: String? = nil
    var trend: RKTrendBadge? = nil
    /// 没有趋势徽标的卡片(如 Live KPM)预留一行徽标高度,和同排带徽标的卡片等高。
    var reserveTrendSpace: Bool = false
    /// 大数字右侧的空白带里放的附加读数(如 Peak KPM 的达成时刻 + app)。高度 ≤ 数字行,不增卡高。
    var accessory: AnyView? = nil
    @ViewBuilder let miniChart: () -> MiniChart

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RKPanelHeader(label, icon: icon, tint: tint)
            // 大数字按整行宽度布局(跟无 accessory 的卡片完全一致,绝不被挤小);
            // accessory 作 trailing overlay 浮在右侧空白带,不参与数字的尺寸计算、也不增卡高。
            Text(value)
                .font(RKFont.display(28))
                .foregroundStyle(tint)
                .shadow(color: tint.opacity(0.30), radius: 4)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
                .animation(updateAnimation, value: value)   // 切日期 → 大数字跳动到新值
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) { accessory }
            if let subtitle {
                HStack(spacing: 6) {
                    if let comparison {
                        Text(comparison).font(RKFont.mono(11)).foregroundStyle(RKColor.textPrimary)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(RKColor.elevated, in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(subtitle).font(.caption).foregroundStyle(RKColor.textTertiary)
                }
                .lineLimit(1)
            }
            miniChart()
            if let trend { trend }
            else if reserveTrendSpace { RKTrendBadge(current: 0, average: 1).hidden() }
        }
        .rkPanel()
    }
}

extension MetricCard where MiniChart == EmptyView {
    init(icon: String, label: String, value: String, tint: Color, subtitle: String? = nil,
         trend: RKTrendBadge? = nil, reserveTrendSpace: Bool = false, accessory: AnyView? = nil) {
        self.icon = icon
        self.label = label
        self.value = value
        self.tint = tint
        self.subtitle = subtitle
        self.trend = trend
        self.reserveTrendSpace = reserveTrendSpace
        self.accessory = accessory
        self.miniChart = { EmptyView() }
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color
    let caption: String?
    var trend: RKTrendBadge? = nil
    var reserveTrendSpace: Bool = false
    var accessory: AnyView? = nil

    var body: some View {
        MetricCard(icon: icon, label: title, value: value, tint: tint, subtitle: caption,
                   trend: trend, reserveTrendSpace: reserveTrendSpace, accessory: accessory)
    }
}

/// 把 2Hz Live KPM 的观察边界收窄到单卡。父 Dashboard 不读取 liveKPM，图表和其他卡片
/// 不会因实时读数变化反复重建；外观与原 MetricCard 完全一致。
private struct LiveKPMTile: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let today = app.isViewingToday
        StatTile(
            title: String(localized: "Live KPM"),
            value: today ? app.liveKPM.formatted(.number) : "—",
            icon: "waveform",
            tint: today ? RKColor.stLive : RKColor.textTertiary,
            caption: today ? String(localized: "smoothed · real-time") : String(localized: "real-time only"),
            reserveTrendSpace: true
        )
    }
}

// MARK: - Goal dual-bar chart

/// 单个指标的「过去 7 天 + 目标」柱图。目标 = 前 6 日单日最高(confetti 门槛),自该序列直接派生
/// (永远与所画柱一致、不依赖会随导航变陈旧的 priorMax 字段)。目标值柱染绿高亮、今天破了也转绿,
/// 虚线标目标高度;hover 出当日日期 + 数值。
private struct GoalChart: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingBadgeDay: Date?
    @State private var lastAnimatedDay: Date?
    let title: String
    let icon: String
    let series: [DailyCount]       // 7 天,末位 = 今天 / 查看日
    let isViewingToday: Bool       // 历史日时末柱是「该日」——文案不再写 today / new 7-day best
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero
    private static let md: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M/d"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()

    var body: some View {
        let values = series.map(\.count)
        let todayVal = values.last ?? 0
        let goal = values.dropLast().max() ?? 0            // 前 6 日单日最高 = 要破的纪录
        let goalIdx = goal > 0 ? values.dropLast().firstIndex(of: goal) : nil
        let cleared = goal > 0 && todayVal > goal
        let live = isViewingToday && series.last?.day == app.statisticalToday && app.milestonesEnabled && !reduceMotion
        let reading = GoalBadgeReading(liveDay: live ? series.last?.day : nil, record: goal, value: todayVal)
        let waiting = pendingBadgeDay != nil && pendingBadgeDay == reading.liveDay
        let maxV = Double(max(values.max() ?? 1, 1))
        let gap: CGFloat = 5
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                RKIcon(name: icon, size: 12, color: RKColor.amber, kind: .chart)
                Text(title).font(RKFont.mono(10)).tracking(0.5).foregroundStyle(RKColor.textSecondary)
                Spacer(minLength: 6)
                if cleared {
                    RKChartLegend(title: Text("cleared"), icon: "checkmark.seal.fill", tint: RKColor.achGold)
                        .font(RKFont.mono(9))
                        .scaleEffect(waiting ? 0.97 : 1)
                        .offset(y: waiting ? 5 : 0)
                        .opacity(waiting ? 0 : 1)
                } else if goal > 0 {
                    Text("goal \(goal.formatted(.number))").font(RKFont.mono(9)).foregroundStyle(RKColor.domKeys)
                }
            }
            if values.allSatisfy({ $0 == 0 }) {
                Text("// no data yet").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                GeometryReader { geo in
                    let n = values.count
                    let bw = (geo.size.width - gap * CGFloat(n - 1)) / CGFloat(max(n, 1))
                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, size in
                            if goal > 0 {                          // 目标高度虚线
                                let gy = size.height - size.height * CGFloat(Double(goal) / maxV)
                                var gl = Path(); gl.move(to: CGPoint(x: 0, y: gy)); gl.addLine(to: CGPoint(x: size.width, y: gy))
                                ctx.stroke(gl, with: .color(RKColor.textTertiary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            }
                            for (i, v) in values.enumerated() {
                                let h = size.height * CGFloat(Double(v) / maxV)
                                let rect = CGRect(x: CGFloat(i) * (bw + gap), y: size.height - h, width: bw, height: max(h, 1))
                                let isToday = i == n - 1
                                let color: Color = (i == goalIdx || (isToday && cleared)) ? RKColor.achGold   // 记录柱/破纪录 = 金
                                    : isToday ? RKColor.domKeys : RKColor.domKeys.opacity(0.5)
                                ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
                                if hover == i {
                                    ctx.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: 2),
                                               with: .color(RKColor.textPrimary), lineWidth: 1)
                                }
                            }
                        }
                        if let h = hover, h < series.count {
                            rkReadoutLabel(values[h].formatted(.number), coord: Self.md.string(from: series[h].day))
                                .position(x: min(max(hoverPt.x, 28), max(geo.size.width - 28, 28)), y: max(hoverPt.y - 16, 10))
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt):
                            let idx = Int(pt.x / (bw + gap))
                            hover = (0..<n).contains(idx) ? idx : nil
                            hoverPt = pt
                        case .ended:
                            hover = nil
                        }
                    }
                }
                .frame(height: 120)
            }
            HStack(spacing: 4) {
                Text(isViewingToday ? String(localized: "today") : String(localized: "this day")).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
                Text(todayVal.formatted(.number)).font(RKFont.mono(10)).foregroundStyle(cleared ? RKColor.achGold : RKColor.domKeys)
                if cleared && isViewingToday { Text("· new 7-day best").font(RKFont.mono(9)).foregroundStyle(RKColor.achGold) }
            }
        }
        .onChange(of: reading) { old, new in
            if new.crossed(since: old), lastAnimatedDay != new.liveDay {
                lastAnimatedDay = new.liveDay
                pendingBadgeDay = new.liveDay
            } else if new.liveDay != pendingBadgeDay || !cleared {
                pendingBadgeDay = nil
            }
        }
        .task(id: pendingBadgeDay) {
            guard let day = pendingBadgeDay else { return }
            do { try await Task.sleep(for: RKMotion.goalBadgeDelay) } catch { return }
            guard !Task.isCancelled, pendingBadgeDay == day else { return }
            withAnimation(RKMotion.goalBadge) { pendingBadgeDay = nil }
        }
        .onDisappear { pendingBadgeDay = nil }
    }
}

struct GoalBadgeReading: Equatable {
    let liveDay: Date?
    let record: Int
    let value: Int

    /// Loading a day or revising its historical baseline is not a new record event.
    func crossed(since old: Self) -> Bool {
        liveDay != nil && liveDay == old.liveDay && record > 0 && record == old.record
            && old.value <= record && value > record
    }
}

/// Peak KPM 卡片右下角的 app 图标行 —— 悬停某个图标:图标高亮(琥珀环 + 微放大),并在下方
/// 浮出该 app 名字(终端皮肤小标签)。名字标签走 overlay 浮层、不占布局,所以**不增卡高、不挤数字**;
/// rkPanel 不裁剪内容,浮层落在卡片右下空白区(today / trend 在左,互不遮挡)。
private struct PeakAppsRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let apps: [PeakApp]
    private let iconSize: CGFloat = 22
    @State private var hovered: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            ForEach(apps) { a in
                AppIconView(bundleID: a.bundleID, size: iconSize)
                    .overlay(
                        RoundedRectangle(cornerRadius: iconSize * 0.22)
                            .strokeBorder(RKColor.amber, lineWidth: hovered == a.bundleID ? 1.5 : 0)
                    )
                    .scaleEffect(hovered == a.bundleID ? 1.14 : 1, anchor: .bottom)
                    .onHover { inside in
                        if inside { hovered = a.bundleID }
                        else if hovered == a.bundleID { hovered = nil }
                    }
                    .animation(.easeOut(duration: 0.1), value: hovered == a.bundleID)
                    .overlay(alignment: .bottomTrailing) {
                        if hovered == a.bundleID {
                            Text(a.name)
                                .font(RKFont.mono(10))
                                .foregroundStyle(RKColor.amber)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 3).fill(RKColor.elevated))
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(RKColor.border, lineWidth: 1))
                                .fixedSize()
                                .allowsHitTesting(false)
                                .offset(y: iconSize + 8)
                                .transition(reduceMotion ? .opacity : .opacity
                                    .combined(with: .offset(y: -4))
                                    .combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                        }
                    }
                    .animation(hovered == a.bundleID ? RKMotion.tooltipIn : RKMotion.tooltipOut,
                               value: hovered == a.bundleID)
            }
        }
    }
}
