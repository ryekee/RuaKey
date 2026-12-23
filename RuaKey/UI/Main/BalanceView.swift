import SwiftUI

/// BALANCE —— 「打字 vs 点按」输入模式页。度量 = **活跃时间占比**(逐 5s 桶分类,见
/// `StatsQueries.modeDay`),不是事件计数比——打字事件密度天然远高于点击,裸比计数永远偏键盘。
/// 配色是双轨制的展示位:TYPING = `domKeys`(peach)、POINTING = `domMouse`(sapphire)同图对峙,
/// MIXED = `cat5`(lavender,A 轨序列色——落在暖冷两极之间,可填充;灰是"无数据"语义,不能用);
/// 职业刻板印象只降级成 hero 下的终端注释彩蛋。
struct BalanceView: View {
    @Environment(AppState.self) private var app

    @State private var focusedMode: ModeKind?

    /// MIXED 的域色:两极(peach/sapphire)之间取 A 轨序列色 lavender。灰(`catOther`/`stIdle`)
    /// 在本设计系统里表示"无数据/未激活",不能拿来表示"两种输入同时发生"。
    private static let mixedColor = RKColor.cat5

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                let hasTrend = app.modeTrend.contains { $0.activeSeconds > 0 }
                if app.modeDay.activeSeconds > 0 {
                    heroCard
                    timelineCard
                } else if hasTrend && app.modeTrend.contains(where: { $0.day == app.selectedDate && $0.activeSeconds > 0 }) {
                    heroCard
                } else {
                    ActivityEmptyView(.balance)
                }
                if hasTrend { trendCard }
                if !app.modeApps.isEmpty { appsCard }
            }
            .padding(20)
            .rkPageWidth()
        }
        .tint(RKColor.amber)
        .rkScreenBackground()
    }

    /// 调用方传入**已含 `// ` 前缀的完整已本地化文案**(让 "// " 前缀留在 key 里)。
    private func emptyState(_ s: String) -> some View {
        Text(s).font(RKFont.mono(12)).foregroundStyle(RKColor.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
    }

    private func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
    // MARK: - Hero:今日(所看日)模式天平

    private var heroCard: some View {
        let m = app.modeDay
        let total = max(m.activeSeconds, 1)
        let t = Double(m.typingSeconds) / Double(total)
        let x = Double(m.mixedSeconds) / Double(total)
        let p = Double(m.pointingSeconds) / Double(total)
        return VStack(alignment: .leading, spacing: 14) {
            RKPanelHeader(String(localized: "Input balance"), icon: "circle.lefthalf.filled") {
                if m.activeSeconds > 0 {
                    Text(verbatim: "\(String(localized: "Active")) · \(duration(m.activeSeconds))")
                        .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                }
            }
            if m.activeSeconds == 0 {
                emptyState(app.isViewingToday
                           ? String(localized: "// no input yet")
                           : String(localized: "// needs 5s data (kept \(DataStore.bucketRetentionDays) days). see trend below"))
            } else {
                HStack(alignment: .firstTextBaseline) {
                    RKStatReadout(label: String(localized: "TYPING"), value: pct(t), tint: RKColor.domKeys, size: 28,
                                  caption: duration(m.typingSeconds))
                        .opacity(modeOpacity(.typing))
                        .onHover { focusedMode = $0 ? .typing : nil }
                    Spacer()
                    RKStatReadout(label: String(localized: "MIXED"), value: pct(x), tint: Self.mixedColor, size: 28,
                                  caption: duration(m.mixedSeconds))
                        .opacity(modeOpacity(.mixed))
                        .onHover { focusedMode = $0 ? .mixed : nil }
                    Spacer()
                    RKStatReadout(label: String(localized: "POINTING"), value: pct(p), tint: RKColor.domMouse, size: 28,
                                  caption: duration(m.pointingSeconds))
                        .opacity(modeOpacity(.pointing))
                        .onHover { focusedMode = $0 ? .pointing : nil }
                }
                modeScale(typing: t, mixed: x, pointing: p)
            }
        }
        .rkPanel()
    }

    private func modeOpacity(_ mode: ModeKind) -> Double {
        focusedMode == nil || focusedMode == mode ? 1 : 0.35
    }

    /// Mask the continuous distribution, so segment boundaries retain sub-percent precision.
    private func modeScale(typing: Double, mixed: Double, pointing: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            HStack(spacing: 0) {
                Rectangle().fill(RKColor.domKeys).frame(width: w * typing).opacity(modeOpacity(.typing))
                Rectangle().fill(Self.mixedColor).frame(width: w * mixed).opacity(modeOpacity(.mixed))
                Rectangle().fill(RKColor.domMouse).frame(width: w * pointing).opacity(modeOpacity(.pointing))
            }
            .mask {
                Canvas { ctx, size in
                    let step = size.width / 100
                    for i in 0..<100 {
                        let rect = CGRect(x: CGFloat(i) * step, y: 0, width: max(1, step - 2), height: size.height)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(RKColor.textPrimary))
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let fraction = point.x / max(1, w)
                    focusedMode = fraction < typing ? .typing : (fraction < typing + mixed ? .mixed : .pointing)
                case .ended: focusedMode = nil
                }
            }
        }
        .frame(height: 36)
        .accessibilityHidden(true)
    }

    // MARK: - 当日模式时间线(条码带)

    private var timelineCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Mode timeline"), icon: "barcode")
            if app.modeDay.segments.isEmpty {
                emptyState(String(localized: "// no sub-day data for this day"))
            } else {
                let day = app.modeDay
                ModeSummary(typing: duration(day.typingSeconds), mixed: duration(day.mixedSeconds),
                            pointing: duration(day.pointingSeconds), mixedColor: Self.mixedColor)
                ModeTimelineCanvas(segments: app.modeDay.segments,
                                   dayStart: app.selectedDayStartInstant, dayEnd: app.selectedDayEndInstant, clockFormatter: app.eventTimeLabel,
                                   mixedColor: Self.mixedColor)
            }
        }
        .rkPanel()
    }

    // MARK: - 90 天趋势(100% 堆叠份额)

    private var trendCard: some View {
        let hasData = app.modeTrend.contains { $0.activeSeconds > 0 }
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Trend"), icon: "chart.bar.xaxis")
            if !hasData {
                emptyState(String(localized: "// no data yet"))
            } else {
                ModeTrendCanvas(days: app.modeTrend, mixedColor: Self.mixedColor)
            }
        }
        .rkPanel()
    }

    // MARK: - per-app 输入指纹

    private var appsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "App fingerprint"), icon: "app.badge")
            if app.modeApps.isEmpty {
                emptyState(String(localized: "// no per-app data yet"))
            } else {
                VStack(spacing: 14) {
                    ForEach(app.modeApps) { row in appRow(row) }
                }
                .padding(.top, 2)
                Text("keystrokes vs left clicks · last 30 days · scroll not attributed per-app")
                    .font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
            }
        }
        .rkPanel()
    }

    private func appRow(_ a: ModeAppRow) -> some View {
        let total = max(a.keystrokes + a.leftClicks, 1)
        let ks = Double(a.keystrokes) / Double(total)
        return HStack(spacing: 12) {
            AppIconView(bundleID: a.id, size: 22)
            Text(a.displayName)
                .font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
                .lineLimit(1).truncationMode(.tail)
                .frame(width: 150, alignment: .leading)
            GeometryReader { geo in
                let w = geo.size.width
                HStack(spacing: 0) {
                    Rectangle().fill(RKColor.domKeys).frame(width: max(w * ks, 0))
                    Rectangle().fill(RKColor.domMouse).frame(width: max(w * (1 - ks), 0))
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(alignment: .center) {
                    Rectangle().fill(RKColor.base).frame(width: 1.5)   // 50% 中点
                }
            }
            .frame(height: 10)
            VStack(alignment: .leading, spacing: 3) {
                countReadout(icon: "keyboard", tint: RKColor.domKeys, count: a.keystrokes)
                countReadout(icon: "cursorarrow.click", tint: RKColor.domMouse, count: a.leftClicks)
            }
            .frame(width: 70, alignment: .trailing)
        }
        .help("\(a.displayName): \(a.keystrokes.formatted()) keystrokes · \(a.leftClicks.formatted()) left clicks")
    }

    /// 图标 + 计数的迷你读数:图标走 RKIcon,固定 14pt 图标槽 +
    /// 右对齐数字——两行的图标/数字各自成列,不随数字位数漂移。
    private func countReadout(icon: String, tint: Color, count: Int) -> some View {
        HStack(spacing: 4) {
            RKIcon(name: icon, size: 11, color: tint, kind: .chart)
                .frame(width: 14)
            Text(count.formatted(.number.notation(.compactName)))
                .font(RKFont.mono(10)).foregroundStyle(RKColor.textSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private func duration(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds],
                                               width: .abbreviated, maximumUnitCount: 2))
}

private struct ModeSummary: View {
    let typing: String
    let mixed: String
    let pointing: String
    let mixedColor: Color

    var body: some View {
        HStack(spacing: 36) {
            RKStatReadout(label: String(localized: "TYPING"), value: typing, tint: RKColor.domKeys, size: RKFont.RKType.d3)
            RKStatReadout(label: String(localized: "MIXED"), value: mixed, tint: mixedColor, size: RKFont.RKType.d3)
            RKStatReadout(label: String(localized: "POINTING"), value: pointing, tint: RKColor.domMouse, size: RKFont.RKType.d3)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 当日模式时间线（三轨）

/// 00–24 全天横轴,逐段按主导模式染色(typing=peach / pointing=sapphire / mixed=lavender),
/// 一眼看出「上午在写、下午在点」。段是相邻同类 5s 槽的合并,最细一段 5s(≈亚像素,自然聚成纹理)。
private struct ModeTimelineCanvas: View {
    let segments: [ModeSegment]
    let dayStart: Date
    let dayEnd: Date
    let clockFormatter: (Date) -> String
    let mixedColor: Color
    @State private var hover: ModeSegment? = nil
    @State private var hoverPt: CGPoint = .zero
    @State private var width: CGFloat = 0

    private let trackY: CGFloat = 4
    private let laneHeight: CGFloat = 24
    private let laneStep: CGFloat = 29
    private var trackH: CGFloat { 2 * laneStep + laneHeight }

    private func laneY(for mode: ModeKind) -> CGFloat {
        switch mode {
        case .typing: return trackY
        case .mixed: return trackY + laneStep
        case .pointing: return trackY + 2 * laneStep
        }
    }
    private let padB: CGFloat = 18
    private var daySpan: TimeInterval {
        return max(dayEnd.timeIntervalSince(dayStart), 1)
    }


    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let w = size.width
                for kind in [ModeKind.typing, .mixed, .pointing] {
                    let lane = CGRect(x: 0, y: laneY(for: kind), width: w, height: laneHeight)
                    ctx.fill(Path(roundedRect: lane, cornerRadius: 4), with: .color(RKColor.well))
                }
                for seg in segments {
                    let x0 = seg.start.timeIntervalSince(dayStart) / daySpan * w
                    let x1 = seg.end.timeIntervalSince(dayStart) / daySpan * w
                    ctx.fill(Path(CGRect(x: x0, y: laneY(for: seg.kind), width: max(x1 - x0, 0.8), height: laneHeight)),
                             with: .color(color(for: seg.kind)))
                }
                for h in stride(from: 0, through: 24, by: 6) {
                    let x = CGFloat(h) / 24 * w
                    ctx.draw(Text(clockFormatter(dayStart.addingTimeInterval(Double(h) / 24 * daySpan))).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary),
                             at: CGPoint(x: min(max(x, 17), w - 17), y: trackY + trackH + padB / 2 + 2), anchor: .center)
                }
            }
            if let hv = hover {
                Rectangle().fill(RKColor.textPrimary.opacity(0.5))
                    .frame(width: 1, height: trackH)
                    .offset(x: hoverPt.x, y: trackY)
                rkReadoutLabel(label(for: hv.kind),
                               coord: "\(clockFormatter(hv.start))–\(clockFormatter(hv.end))")
                    .position(x: min(max(hoverPt.x, 56), max(width - 56, 56)), y: max(hoverPt.y - 16, 10))
            }
        }
        .frame(height: trackY + trackH + padB)
        .onChange(of: dayStart) { hover = nil }
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.width, initial: true) { _, w in width = w }
        })
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                hoverPt = pt
                guard width > 0, pt.y >= trackY, pt.y <= trackY + trackH else { hover = nil; return }
                let time = dayStart.addingTimeInterval(Double(pt.x / width) * daySpan)
                // Resolve the visible lane first, including subpixel intervals widened by Canvas.
                let minimumSpan = 0.8 / width * daySpan
                hover = segments.last { segment in
                    let y = laneY(for: segment.kind)
                    return pt.y >= y && pt.y < y + laneHeight && segment.start <= time
                        && (time < segment.end || time.timeIntervalSince(segment.start) < minimumSpan)
                }
            case .ended:
                hover = nil
            }
        }
    }

    private func color(for kind: ModeKind) -> Color {
        switch kind {
        case .typing:   return RKColor.domKeys
        case .pointing: return RKColor.domMouse
        case .mixed:    return mixedColor
        }
    }

    private func label(for kind: ModeKind) -> String {
        switch kind {
        case .typing: return String(localized: "TYPING")
        case .pointing: return String(localized: "POINTING")
        case .mixed: return String(localized: "MIXED")
        }
    }
}

// MARK: - 90 天趋势(100% 堆叠份额柱,Canvas + hover)

/// 每天一根满高柱:自下而上 typing(peach)→ mixed(lavender)→ pointing(sapphire)按份额堆叠;
/// 无数据日留空。50% 中线虚线参考——柱内 peach 越过中线 = 那天以打字为主。
/// 默认读最后一个活跃日，悬停时日期和三项占比同步更新。
private struct ModeTrendCanvas: View {
    let days: [ModeTrendDay]
    let mixedColor: Color
    @State private var hover: Int? = nil
    @State private var hoverPt: CGPoint = .zero
    @State private var width: CGFloat = 0

    private let chartH: CGFloat = 130
    private let padB: CGFloat = 18
    private static let mmdd: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM/dd"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()

    private var selected: ModeTrendDay? {
        if let hover, days.indices.contains(hover) { return days[hover] }
        return days.last { $0.activeSeconds > 0 }
    }

    private func share(_ seconds: Int, in day: ModeTrendDay) -> String {
        guard day.activeSeconds > 0 else { return "—" }
        return (Double(seconds) / Double(day.activeSeconds)).formatted(.percent.precision(.fractionLength(0)))
    }

    var body: some View {
        if let d = selected {
            HStack {
                ModeSummary(typing: share(d.typingSeconds, in: d), mixed: share(d.mixedSeconds, in: d),
                            pointing: share(d.pointingSeconds, in: d), mixedColor: mixedColor)
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Self.mmdd.string(from: d.day)).font(RKFont.mono(12)).foregroundStyle(RKColor.textPrimary)
                    Text("share of active time · last 90 days")
                        .font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                }
            }
        }
        chart
    }

    private var chart: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let w = size.width
                let n = max(days.count, 1)
                let step = w / CGFloat(n)
                let barW = max(step - 1, 1)
                let activeDay = selected?.day
                for (i, d) in days.enumerated() {
                    ctx.opacity = hover == nil || hover == i ? 1 : 0.6
                    guard d.activeSeconds > 0 else { continue }
                    let x = CGFloat(i) * step
                    let total = Double(d.activeSeconds)
                    let tH = chartH * CGFloat(Double(d.typingSeconds) / total)
                    let xH = chartH * CGFloat(Double(d.mixedSeconds) / total)
                    let pH = chartH - tH - xH
                    ctx.fill(Path(CGRect(x: x, y: chartH - tH, width: barW, height: tH)),
                             with: .color(RKColor.domKeys))
                    ctx.fill(Path(CGRect(x: x, y: chartH - tH - xH, width: barW, height: xH)),
                             with: .color(mixedColor))
                    ctx.fill(Path(CGRect(x: x, y: 0, width: barW, height: max(pH, 0))),
                             with: .color(RKColor.domMouse))
                    if activeDay == d.day {
                        ctx.stroke(Path(CGRect(x: x - 0.5, y: -0.5, width: barW + 1, height: chartH + 1)),
                                   with: .color(RKColor.textPrimary.opacity(0.8)), lineWidth: 1)
                    }
                }
                ctx.opacity = 1
                // 50% 中线
                var mid = Path()
                mid.move(to: CGPoint(x: 0, y: chartH / 2))
                mid.addLine(to: CGPoint(x: w, y: chartH / 2))
                ctx.stroke(mid, with: .color(RKColor.textPrimary.opacity(0.25)),
                           style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                // x 轴日期标签(~每 15 天一个)
                let labelStep = max(n / 6, 1)
                for i in stride(from: 0, to: n, by: labelStep) {
                    ctx.draw(Text(Self.mmdd.string(from: days[i].day)).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary),
                             at: CGPoint(x: min(max(CGFloat(i) * step + step / 2, 16), w - 16), y: chartH + padB / 2 + 2),
                             anchor: .center)
                }
            }
            if let i = hover, i < days.count, days[i].activeSeconds > 0 {
                let d = days[i]
                rkReadoutLabel(duration(d.activeSeconds), coord: Self.mmdd.string(from: d.day))
                    .position(x: min(max(hoverPt.x, 80), max(width - 80, 80)), y: max(hoverPt.y - 16, 10))
            }
        }
        .frame(height: chartH + padB)
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.width, initial: true) { _, w in width = w }
        })
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                hoverPt = pt
                guard width > 0, !days.isEmpty, pt.y <= chartH else { hover = nil; return }
                let i = Int(pt.x / (width / CGFloat(days.count)))
                hover = (0..<days.count).contains(i) ? i : nil
            case .ended:
                hover = nil
            }
        }
    }
}
