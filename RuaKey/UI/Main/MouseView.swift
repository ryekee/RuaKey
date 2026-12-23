import SwiftUI
import AppKit

/// 鼠标统计页：今日点击 / 滚动 + 点击热力图 + 30 天趋势。
/// 隐私边界：只显示「按下了多少次」「滚了多少行」+ 量化后的网格点击,永远不显示原始坐标。
struct MouseView: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var historyDay: Date?
    @State private var tileColumns: Int?

    private static let mmdd: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM/dd"; f.timeZone = TimeZone(secondsFromGMT: 0); return f }()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                let clicks = app.mouseDailyHistory30.contains { $0.count > 0 }
                let scrolls = app.mouseScrollHistory30.contains { $0.count > 0 }
                let hasHeatmap = !app.mouseClickHeatmap.screens.isEmpty
                if app.mouseTrackingUnavailable && app.viewRange == .day && app.isViewingToday
                    && app.permission == .granted && app.isMonitoring {
                    Button("Check Input Monitoring") { app.openSystemSettings() }
                        .buttonStyle(.plain).foregroundStyle(RKColor.amber)
                }
                if hasHeatmap || app.mouseLeftClicksToday > 0 || app.mouseRightClicksToday > 0
                    || app.mouseMiddleClicksToday > 0 || app.mouseScrollsToday > 0 {
                    section(String(localized: "Overview")) { tilesGrid }
                    if hasHeatmap { clickHeatmapCard }
                } else {
                    ActivityEmptyView(.mouse)
                }
                if clicks || scrolls {
                    section(String(localized: "Trends")) {
                        VStack(alignment: .leading, spacing: 16) {
                            if clicks { clicksHistoryCard }
                            if scrolls { scrollHistoryCard }
                            if clicks { keyboardVsMouseCard }
                        }
                    }
                }
            }
            .padding(20)
            .rkPageWidth()
        }
        .tint(RKColor.amber)
        .rkScreenBackground()
        .task { app.refreshMouseSnapshot() }   // 窗口鼠标字段不在 DaySnapshot 里,进页惰性算(off-main)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            RKSectionHeader(title)
            content()
        }
    }

    // MARK: - Tiles

    /// 七日对比徽标只在 Day 档有意义(Week/Month/All 是多日聚合,跟单日均值比无意义)。
    private var showTrend: Bool { app.viewRange == .day }
    private var tilesGrid: some View {
        MouseTileLayout(fourColumnMix: tileColumns.map { $0 == 4 ? 1 : 0 } ?? -1) {
            RKMetricTile(icon: "cursorarrow.click", label: String(localized: "Left clicks"),
                         value: app.mouseLeftClicksToday.formatted(.number), tint: RKColor.domMouse,
                         trend: showTrend ? RKTrendBadge(current: Double(app.mouseLeftClicksToday), average: app.mouseLeftAvg7) : nil)
            RKMetricTile(icon: "cursorarrow.click.2", label: String(localized: "Right clicks"),
                         value: app.mouseRightClicksToday.formatted(.number), tint: RKColor.domMouse,
                         trend: showTrend ? RKTrendBadge(current: Double(app.mouseRightClicksToday), average: app.mouseRightAvg7) : nil)
            RKMetricTile(icon: "circle.grid.cross.fill", label: String(localized: "Middle clicks"),
                         value: app.mouseMiddleClicksToday.formatted(.number), tint: RKColor.textTertiary,
                         trend: showTrend ? RKTrendBadge(current: Double(app.mouseMiddleClicksToday), average: app.mouseMiddleAvg7) : nil)
            RKMetricTile(icon: "scroll", label: String(localized: "Scroll lines"),
                         value: app.mouseScrollsToday.formatted(.number), tint: RKColor.domScroll,
                         trend: showTrend ? RKTrendBadge(current: Double(app.mouseScrollsToday), average: app.mouseScrollAvg7) : nil)
        }
        .onGeometryChange(for: Int.self) { geometry in
            geometry.size.width > 0 ? rkColumns(available: geometry.size.width, maxColumns: 4) : 0
        } action: { columns in
            guard columns > 0 else { return }
            withAnimation(tileColumns == nil || reduceMotion ? nil : RKMotion.reflow) { tileColumns = columns }
        }
    }

    // MARK: - Click heatmap

    private var clickHeatmapCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Where you click"), icon: "scope")
            MouseClickHeatmapView(heatmap: app.mouseClickHeatmap)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .rkPanel(padding: 20)
    }

    // MARK: - History charts

    private var clicksHistoryCard: some View {
        historyCard(app.mouseDailyHistory30, title: String(localized: "Clicks over time (30d)"),
                    icon: "chart.bar.xaxis", tint: RKColor.domMouse,
                    empty: String(localized: "// no clicks logged in the last 30 days"))
    }

    private var scrollHistoryCard: some View {
        historyCard(app.mouseScrollHistory30, title: String(localized: "Scroll lines (30d)"),
                    icon: "scroll", tint: RKColor.domScroll,
                    empty: String(localized: "// no scroll activity in the last 30 days"))
    }

    private func historyCard(_ history: [DailyCount], title: String, icon: String, tint: Color, empty: String) -> some View {
        let total = history.reduce(0) { $0 + $1.count }
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(title, icon: icon, tint: tint) {
                if total > 0 {
                    HStack {
                        Text("TOTAL")
                        Text(total.formatted(.number)).foregroundStyle(tint)
                    }.font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                }
            }
            if total == 0 {
                emptyState(empty)
            } else {
                DailyComparisonBars(history: history, tint: tint, selection: $historyDay,
                                    labels: axisLabels(history), readout: mouseReadout)
            }
        }
        .rkPanel()
    }

    private func mouseReadout(_ day: Date) -> String {
        let clicks = app.mouseDailyHistory30.first { $0.day == day }?.count
        let scrolls = app.mouseScrollHistory30.first { $0.day == day }?.count
        return [Self.mmdd.string(from: day),
                String(localized: "clicks") + "  " + (clicks?.formatted(.number) ?? "—"),
                String(localized: "Scroll lines") + "  " + (scrolls?.formatted(.number) ?? "—")]
            .joined(separator: "  ·  ")
    }

    private func axisLabels(_ h: [DailyCount]) -> [String] {
        let step = max(1, (h.count + 4) / 5)
        return h.enumerated().map { i, dc in i % step == 0 ? Self.mmdd.string(from: dc.day) : "" }
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .font(RKFont.mono(12))
            .foregroundStyle(RKColor.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 120)
    }

    // MARK: - Keyboard vs Mouse

    private var keyboardVsMouseCard: some View {
        let keys = app.dailyHistory30
        let clicks = app.mouseDailyHistory30
        let kSum = keys.reduce(0) { $0 + $1.count }, cSum = clicks.reduce(0) { $0 + $1.count }
        let ratio = cSum > 0 ? Double(kSum) / Double(cSum) : 0
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Keyboard vs mouse"), icon: "cursorarrow.click") {
                Text(String(localized: "\(cSum > 0 ? String(format: "%.1f", ratio) : "—") keys / click")).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
            }
            if kSum == 0 && cSum == 0 {
                emptyState(String(localized: "// no data in the last 30 days"))
            } else {
                KeyboardVsMouseChart(keys: keys, clicks: clicks)
            }
        }
        .rkPanel()
    }
}

// MARK: - Daily comparison charts

/// The shared selection is a statistical day, not a slot index. A snapshot refresh can
/// temporarily leave the two mouse history series with different sets of days.
struct DailyComparisonBars: View {
    let history: [DailyCount]
    let tint: Color
    @Binding var selection: Date?
    let labels: [String]
    var baselines: [Date: Int]? = nil
    let readout: (Date) -> String
    @State private var grown = false
    @State private var inside = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.rkValueAnimation) private var updateAnimation

    var body: some View {
        let maximum = max(history.map(\.count).max() ?? 0, baselines?.values.max() ?? 0, 1)
        let focus = selection ?? (baselines == nil ? history.last?.day : nil)
        let height: CGFloat = baselines == nil ? 120 : 180
        VStack(spacing: 6) {
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(max(history.count, 1))
                let barWidth = min(step, 72)
                HStack(spacing: 0) {
                    ForEach(history) { day in
                        let selected = focus == day.day
                        let scale = grown ? height / CGFloat(maximum) : 0
                        ZStack(alignment: .bottom) {
                            if let baseline = baselines?[day.day], baseline > 0 {
                                RoundedRectangle(cornerRadius: 2).fill(RKColor.textTertiary.opacity(0.28))
                                    .frame(width: barWidth * 0.92, height: CGFloat(baseline) * scale)
                                    .overlay(alignment: .top) {
                                        Rectangle().fill(RKColor.textSecondary).frame(height: 1)
                                    }
                            }
                            if day.count > 0 {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(barColor(selected: selected, fraction: Double(day.count) / Double(maximum)))
                                    .overlay {
                                        if selected && baselines == nil { hatching }
                                    }
                                    .frame(width: barWidth * 0.75, height: grown ? max(2, CGFloat(day.count) * scale) : 0)
                            }
                        }
                        .frame(width: barWidth, height: height, alignment: .bottom)
                        .background(selected ? tint.opacity(0.13) : Color.clear)
                        .frame(width: step)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(readout(day.day))
                    }
                }
                .animation(reduceMotion ? nil : updateAnimation, value: history)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        guard step > 0, !history.isEmpty else { return }
                        inside = true
                        selection = history[min(max(Int(point.x / step), 0), history.count - 1)].day
                    case .ended:
                        if inside { selection = nil }
                        inside = false
                    }
                }
                .overlay(alignment: .top) {
                    if inside, let selection {
                        Text(readout(selection)).font(RKFont.mono(11)).foregroundStyle(RKColor.textPrimary)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RKColor.elevated, in: RoundedRectangle(cornerRadius: 4))
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: height)
            DailyAxis(labels: labels, centered: true)
        }
        .onAppear { withAnimation(reduceMotion ? nil : RKMotion.grow) { grown = true } }
        .onDisappear { if inside { selection = nil; inside = false } }
    }

    private func barColor(selected: Bool, fraction: Double) -> Color {
        if selected { return tint }
        return baselines == nil ? tint.opacity(0.48) : RKColor.ramp(tint, fraction)
    }

    private var hatching: some View {
        Canvas { context, size in
            context.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 2))
            var path = Path()
            for y in stride(from: CGFloat.zero, through: size.height + size.width, by: 5) {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y - size.width))
            }
            context.stroke(path, with: .color(RKColor.base.opacity(0.45)), lineWidth: 1.5)
        }
    }
}

/// Keep MM/dd readable even if one daily slot is narrower than the label.
private struct DailyAxis: View {
    let labels: [String]
    let centered: Bool

    var body: some View {
        GeometryReader { geo in
            let count = labels.count
            let step = geo.size.width / CGFloat(max(1, centered ? count : count - 1))
            ForEach(labels.indices, id: \.self) { i in
                if !labels[i].isEmpty {
                    let x = count == 1 ? geo.size.width / 2 : step * (CGFloat(i) + (centered ? 0.5 : 0))
                    Text(labels[i]).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                        .fixedSize()
                        .position(x: max(17, min(geo.size.width - 17, x)), y: 7)
                }
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}

private struct KeyboardVsMouseChart: View {
    let keys: [DailyCount]
    let clicks: [DailyCount]
    @State private var hover: Date?
    private static let mmdd: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()

    var body: some View {
        let days = (keys.count >= clicks.count ? keys : clicks).map(\.day)
        VStack(spacing: 12) {
            track(days: days, series: keys, label: String(localized: "keystrokes"), tint: RKColor.domKeys)
            track(days: days, series: clicks, label: String(localized: "clicks"), tint: RKColor.domMouse)
            DailyAxis(labels: days.enumerated().map { i, day in
                let step = max(1, (days.count + 4) / 5)
                return (i % step == 0 && i + step < days.count) || i == days.count - 1
                    ? Self.mmdd.string(from: day) : ""
            }, centered: false)
        }
    }

    private func track(days: [Date], series: [DailyCount], label: String, tint: Color) -> some View {
        let values = Dictionary(series.map { ($0.day, $0.count) }, uniquingKeysWith: +)
        let maximum = max(values.values.max() ?? 0, 1)
        let selected = hover.flatMap { days.contains($0) ? $0 : nil }
        return VStack(spacing: 5) {
            HStack {
                RKChartLegend(title: Text(label), icon: "square.fill", tint: tint)
                Spacer()
                if let selected {
                    Text(Self.mmdd.string(from: selected)).foregroundStyle(RKColor.textTertiary)
                    Text(values[selected]?.formatted(.number) ?? "—")
                } else {
                    Text("TOTAL").foregroundStyle(RKColor.textTertiary)
                    Text(values.values.reduce(0, +).formatted(.number))
                }
            }.font(RKFont.mono(11)).foregroundStyle(RKColor.textPrimary)
            GeometryReader { geo in
                Canvas { ctx, size in
                    let step = size.width / CGFloat(max(days.count - 1, 1))
                    let pts = days.enumerated().compactMap { i, day -> CGPoint? in
                        guard let value = values[day] else { return nil }
                        let fraction = CGFloat(value) / CGFloat(maximum)
                        return CGPoint(x: days.count == 1 ? size.width / 2 : CGFloat(i) * step,
                                       y: size.height - 4 - (size.height - 8) * fraction)
                    }
                    guard let first = pts.first, let last = pts.last else { return }
                    let line = smoothPath(pts)
                    var area = line
                    area.addLine(to: CGPoint(x: last.x, y: size.height))
                    area.addLine(to: CGPoint(x: first.x, y: size.height))
                    area.closeSubpath()
                    ctx.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.36), tint.opacity(0.01)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    ctx.stroke(line, with: .color(tint), lineWidth: 2)
                    if pts.count == 1 { dot(&ctx, first, tint) }
                    if let selected, let i = days.firstIndex(of: selected) {
                        let x = days.count == 1 ? size.width / 2 : step * CGFloat(i)
                        var rule = Path()
                        rule.move(to: CGPoint(x: x, y: 0))
                        rule.addLine(to: CGPoint(x: x, y: size.height))
                        ctx.stroke(rule, with: .color(RKColor.textTertiary), lineWidth: 1)
                        if let pt = pts.first(where: { $0.x == x }) { dot(&ctx, pt, tint) }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        guard geo.size.width > 0, !days.isEmpty else { return }
                        let index = Int((point.x / geo.size.width * CGFloat(days.count - 1)).rounded())
                        hover = days[min(max(index, 0), days.count - 1)]
                    case .ended: hover = nil
                    }
                }
            }.frame(height: 76)
        }
    }

    private func dot(_ ctx: inout GraphicsContext, _ p: CGPoint, _ color: Color) {
        let r: CGFloat = 3.5
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(RKColor.base))
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - r + 1, y: p.y - r + 1, width: 2 * (r - 1), height: 2 * (r - 1))), with: .color(color))
    }

}

/// 一组点(按 x 递增)→ 单调三次样条(Fritsch–Carlson)平滑路径。曲线恰过每个数据点、
/// **不在峰谷处过冲**(Catmull-Rom 会过冲、糊出边界),所以线永远落在数据包络内、不破图边。
private func smoothPath(_ pts: [CGPoint]) -> Path {
    var path = Path()
    let n = pts.count
    guard n > 1 else { return path }
    path.move(to: pts[0])
    if n == 2 { path.addLine(to: pts[1]); return path }

    var dx = [CGFloat](repeating: 0, count: n - 1)      // 段宽
    var delta = [CGFloat](repeating: 0, count: n - 1)   // 割线斜率
    for i in 0..<n - 1 {
        dx[i] = pts[i + 1].x - pts[i].x
        delta[i] = dx[i] != 0 ? (pts[i + 1].y - pts[i].y) / dx[i] : 0
    }
    var m = [CGFloat](repeating: 0, count: n)           // 各点切线
    m[0] = delta[0]
    m[n - 1] = delta[n - 2]
    for i in 1..<n - 1 {
        m[i] = delta[i - 1] * delta[i] <= 0 ? 0 : (delta[i - 1] + delta[i]) / 2   // 极值点切线压平
    }
    for i in 0..<n - 1 {                                 // Fritsch–Carlson 单调性收紧
        if delta[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
        let a = m[i] / delta[i], b = m[i + 1] / delta[i]
        let s = a * a + b * b
        if s > 9 {
            let t = 3 / s.squareRoot()
            m[i] = t * a * delta[i]; m[i + 1] = t * b * delta[i]
        }
    }
    for i in 0..<n - 1 {                                 // Hermite → cubic Bézier 控制点
        let c1 = CGPoint(x: pts[i].x + dx[i] / 3, y: pts[i].y + m[i] * dx[i] / 3)
        let c2 = CGPoint(x: pts[i + 1].x - dx[i] / 3, y: pts[i + 1].y - m[i + 1] * dx[i] / 3)
        path.addCurve(to: pts[i + 1], control1: c1, control2: c2)
    }
    return path
}

/// 鼠标点击热力图 —— 按真实多屏排布,每块屏画一个独立画板,画板里铺该屏 64×40 网格,
/// 强度走 RKColor.heat thermal ramp。
private struct MouseClickHeatmapView: View {
    let heatmap: ClickHeatmap

    var body: some View {
        let screens = DisplayInfo.activeScreens()
        let activeKeys = Set(screens.map(\.key))
        // 当前已连接屏 → 主图;曾连过但现已断开(本 range 有数据)→ 弱化右栏。
        let offline = heatmap.screens.filter { !activeKeys.contains($0.key) }
        let union = DisplayInfo.union(of: screens)

        HStack(alignment: .top, spacing: 10) {
            Group {
                if screens.isEmpty || union.width <= 0 || union.height <= 0 {
                    RoundedRectangle(cornerRadius: 5).fill(RKColor.panel).frame(height: 160)
                } else {
                    board(screens: screens, union: union)
                        .aspectRatio(union.width / union.height, contentMode: .fit)
                        .accessibilityLabel("Mouse click heatmap across \(screens.count) display(s)")
                }
            }
            .frame(maxWidth: .infinity)

            if !offline.isEmpty {
                OfflineScreensRail(screens: offline).frame(width: 116)
            }
        }
        .onAppear { DisplayNameStore.record(DisplayInfo.activeScreens()) }
    }

    private func board(screens: [DisplayInfo.Screen], union: CGRect) -> some View {
        let peaks = screens.compactMap { heatmap.screens[$0.key]?.cells.lazy.map(\.count).max() }
        let maxCount = max(peaks.max() ?? 1, 1)
        let names = Self.screenNames()

        return Canvas { ctx, size in
            let scale = min(size.width / union.width, size.height / union.height)
            let ox = (size.width - union.width * scale) / 2
            let oy = (size.height - union.height * scale) / 2

            for screen in screens {
                let b = screen.bounds
                let boardRect = CGRect(
                    x: ox + (b.minX - union.minX) * scale,
                    y: oy + (b.minY - union.minY) * scale,
                    width: b.width * scale,
                    height: b.height * scale
                ).insetBy(dx: 1.5, dy: 1.5)
                let boardPath = Path(roundedRect: boardRect, cornerRadius: 5)

                ctx.fill(boardPath, with: .color(RKColor.well))   // 近黑底,对齐设计稿 #0d0d0d

                let cw = boardRect.width / CGFloat(MouseHeatmapGrid.cols)
                let ch = boardRect.height / CGFloat(MouseHeatmapGrid.rows)
                // 真实点击稀疏、成簇尖刺;设计稿是平滑 blob —— 把每格画大一圈、再整层高斯模糊,
                // 把离散点击糊成柔和的热区。模糊只作用于热区层,边框/标签保持锐利。
                let blurR = max(cw, ch) * 1.9
                ctx.drawLayer { layer in
                    layer.addFilter(.blur(radius: blurR))
                    layer.clip(to: boardPath)
                    for cell in heatmap.screens[screen.key]?.cells ?? [] {
                        let intensity = (Double(cell.count) / Double(maxCount)).squareRoot()
                        guard intensity >= 0.04 else { continue }
                        let bw = cw * 1.8, bh = ch * 1.8
                        let r = CGRect(
                            x: boardRect.minX + CGFloat(cell.gridX) * cw + cw / 2 - bw / 2,
                            y: boardRect.minY + CGFloat(cell.gridY) * ch + ch / 2 - bh / 2,
                            width: bw, height: bh
                        )
                        layer.fill(Path(roundedRect: r, cornerRadius: min(bw, bh) / 2),
                                   with: .color(RKColor.ramp(RKColor.domMouse, intensity).opacity(0.12 + 0.88 * intensity)))
                    }
                }

                ctx.stroke(boardPath, with: .color(RKColor.border), lineWidth: 1)
                let name = names[screen.displayID] ?? (screen.isBuiltin ? String(localized: "Built-in") : String(localized: "Display"))
                let label = Text(name).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
                ctx.draw(label, at: CGPoint(x: boardRect.minX + 6, y: boardRect.minY + 4), anchor: .topLeading)
            }
        }
    }

    private static func screenNames() -> [CGDirectDisplayID: String] {
        var out: [CGDirectDisplayID: String] = [:]
        for s in NSScreen.screens {
            if let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                out[num.uint32Value] = s.localizedName
            }
        }
        return out
    }
}

/// 显示器人类名(displayKey → localizedName)持久化。硬件型号名,非用户数据,留本地。
/// 离线屏拿不到 NSScreen 名,靠它在连接时记下、断开后回显。
enum DisplayNameStore {
    private static let defaultsKey = "displayNames"

    static func record(_ screens: [DisplayInfo.Screen]) {
        var byID: [CGDirectDisplayID: String] = [:]
        for s in NSScreen.screens {
            if let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                byID[num.uint32Value] = s.localizedName
            }
        }
        var map = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        var changed = false
        for s in screens {
            if let n = byID[s.displayID], !n.isEmpty, map[s.key] != n { map[s.key] = n; changed = true }
        }
        if changed { UserDefaults.standard.set(map, forKey: defaultsKey) }
    }

    static func name(for displayKey: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String])?[displayKey]
    }

    /// 没记到真实型号名时的兜底:从 displayKey 的 vendor 号(CGDisplayVendorNumber,十进制)
    /// 解出 EDID/PNP 三字母厂商码,映射成厂商名;未知码就回显三字母码 —— 都比 "Display" 有信息。
    static func vendorName(fromKey displayKey: String) -> String? {
        guard let first = displayKey.split(separator: "-").first, let v = UInt32(first), v != 0 else { return nil }
        let n1 = Int((v >> 10) & 0x1F), n2 = Int((v >> 5) & 0x1F), n3 = Int(v & 0x1F)
        guard (1...26).contains(n1), (1...26).contains(n2), (1...26).contains(n3) else { return nil }
        func ch(_ n: Int) -> Character { Character(UnicodeScalar(UInt8(64 + n))) }   // 1→A
        let code = String([ch(n1), ch(n2), ch(n3)])
        let names: [String: String] = [
            "DEL": "Dell", "GSM": "LG", "GSL": "LG", "SAM": "Samsung", "APP": "Apple",
            "ACR": "Acer", "BNQ": "BenQ", "AUS": "ASUS", "ASU": "ASUS", "HWP": "HP", "HPN": "HP",
            "LEN": "Lenovo", "PHL": "Philips", "SNY": "Sony", "VSC": "ViewSonic", "AOC": "AOC",
            "MSI": "MSI", "NEC": "NEC", "EIZ": "EIZO", "DEN": "Denon", "GIG": "Gigabyte",
        ]
        return names[code] ?? code
    }
}

private struct OfflineScreenData: Identifiable {
    let id: String          // displayKey
    let name: String
    let cells: [ClickCell]
    let total: Int
}

/// 离线屏(曾连过、现已断开但本 range 有点击数据)的弱化缩略图竖栏。
/// 每块屏:框外上方=屏幕名、框内=热区、框外下方=总点击(名与数同字号)。
/// 按总点击降序,数量多可上下滚动;无离线数据时调用方不渲染本栏。
private struct OfflineScreensRail: View {
    let screens: [String: ClickHeatmap.Screen]

    private var ordered: [OfflineScreenData] {
        screens.map { entry in
            OfflineScreenData(id: entry.key,
                              name: DisplayNameStore.name(for: entry.key)
                                  ?? DisplayNameStore.vendorName(fromKey: entry.key)
                                  ?? String(localized: "Display"),
                              cells: entry.value.cells,
                              total: entry.value.cells.reduce(0) { $0 + $1.count })
        }.sorted { $0.total > $1.total }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("OFFLINE").font(RKFont.mono(8)).tracking(0.5).foregroundStyle(RKColor.textTertiary)
            ScrollView(.vertical) {
                VStack(spacing: 10) {
                    ForEach(ordered) { item in
                        VStack(spacing: 2) {
                            Text(item.name)
                                .font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary)
                                .lineLimit(1).truncationMode(.middle)
                            OfflineThumb(cells: item.cells)
                                .aspectRatio(CGFloat(MouseHeatmapGrid.cols) / CGFloat(MouseHeatmapGrid.rows),
                                             contentMode: .fit)
                            Text(item.total.formatted(.number))
                                .font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary)
                        }
                        .opacity(0.5)   // 弱化
                    }
                }
            }
            .frame(maxHeight: 280)
        }
    }
}

/// 单块离线屏的极简热区缩略图:无网格/边框/标签,纯柔和 heat blob。
private struct OfflineThumb: View {
    let cells: [ClickCell]

    var body: some View {
        let maxCount = max(cells.map(\.count).max() ?? 1, 1)
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            let path = Path(roundedRect: rect, cornerRadius: 4)
            ctx.fill(path, with: .color(RKColor.well))
            let cw = size.width / CGFloat(MouseHeatmapGrid.cols)
            let ch = size.height / CGFloat(MouseHeatmapGrid.rows)
            let blurR = max(cw, ch) * 1.9
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: blurR))
                layer.clip(to: path)
                for cell in cells {
                    let intensity = (Double(cell.count) / Double(maxCount)).squareRoot()
                    guard intensity >= 0.04 else { continue }
                    let bw = cw * 1.8, bh = ch * 1.8
                    let r = CGRect(x: CGFloat(cell.gridX) * cw + cw / 2 - bw / 2,
                                   y: CGFloat(cell.gridY) * ch + ch / 2 - bh / 2,
                                   width: bw, height: bh)
                    layer.fill(Path(roundedRect: r, cornerRadius: min(bw, bh) / 2),
                               with: .color(RKColor.ramp(RKColor.domMouse, intensity).opacity(0.12 + 0.88 * intensity)))
                }
            }
        }
    }
}

/// The four tiles keep their view identity. Only the mix between the two arrangements animates;
/// both endpoint frames are calculated at the current window width on every layout pass.
struct MouseTileLayout: Layout {
    var fourColumnMix: CGFloat
    var animatableData: CGFloat {
        get { fourColumnMix }
        set { fourColumnMix = newValue }
    }

    private func frames(width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let columns = rkColumns(available: width, maxColumns: 4)
        func arrangement(_ count: Int) -> [CGRect] {
            let gap: CGFloat = 16
            let cell = max(0, (width - CGFloat(count - 1) * gap) / CGFloat(count))
            var top: CGFloat = 0, rowHeight: CGFloat = 0
            return subviews.enumerated().map { index, view in
                let col = index % count
                if col == 0, index > 0 { top += rowHeight + gap; rowHeight = 0 }
                let height = view.sizeThatFits(.init(width: cell, height: nil)).height
                rowHeight = max(rowHeight, height)
                return CGRect(x: CGFloat(col) * (cell + gap), y: top, width: cell, height: height)
            }
        }
        // Before the first width observation, put the cards straight into their real positions.
        guard fourColumnMix >= 0, columns >= 3 else { return arrangement(columns) }
        if fourColumnMix == 0 { return arrangement(3) }
        if fourColumnMix == 1 { return arrangement(4) }
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * fourColumnMix }
        return zip(arrangement(3), arrangement(4)).map { a, b in
            CGRect(x: blend(a.minX, b.minX), y: blend(a.minY, b.minY),
                   width: blend(a.width, b.width), height: blend(a.height, b.height))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // The grid keeps its proposed width, even while no tile touches the trailing edge.
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 768
        let rects = frames(width: width, subviews)
        return CGSize(width: width,
                      height: rects.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (child, rect) in zip(subviews, frames(width: bounds.width, subviews)) {
            child.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                        anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }
}
