import SwiftUI

/// Per-app 统计：今日每个 app 的击键数 / 左键数 / 前台时长。
/// 隐私边界：仅 bundle identifier + 本地化 app 名称。绝不显示窗口标题、URL、任何输入内容。
struct AppsView: View {
    @Environment(AppState.self) private var app

    @State private var expanded = false
    private let initialRows = 25

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !app.appsToday.isEmpty || app.activeTimeToday > 0 || app.idleTimeToday > 0 {
                    section(String(localized: "Activity")) { activityCard }
                }
                if app.appsToday.isEmpty {
                    ActivityEmptyView(.apps)
                } else {
                    timeVsTypingCard
                    let limited = !expanded && app.appsToday.count > initialRows
                    section(limited ? String(localized: "Top 25 apps") : String(localized: "Apps")) { appsTable }
                }
            }
            .padding(20)
            .rkPageWidth()
        }
        .onChange(of: app.viewRange) { expanded = false }
        .onChange(of: app.selectedDate) { expanded = false }
        .tint(RKColor.amber)
        .rkScreenBackground()
        .task { app.refreshAppsSnapshot() }   // 进页即刷(off-main);flush 驱动的刷新只在本页可见时跑
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            RKSectionHeader(title)
            content()
        }
    }

    // MARK: - Activity card

    /// 七日对比徽标只在 Day 档有意义(窗口聚合跟单日均值比无意义)。
    private var showTrend: Bool { app.viewRange == .day }
    /// 「Frontmost」是实时「当前激活窗口」,只在 Day + 看今天时有意义;其余显示「Apps tracked」。
    private var showFrontmost: Bool { app.viewRange == .day && app.isViewingToday }

    private var activityCard: some View {
        HStack(alignment: .top, spacing: 0) {
            metricColumn(title: String(localized: "Active"), value: formatDuration(app.activeTimeToday),
                         icon: "bolt.fill", tint: RKColor.domTime,
                         trend: showTrend ? RKTrendBadge(current: app.activeTimeToday, average: app.activeAvg7,
                                             format: { formatDuration(TimeInterval($0)) }) : nil)
            divider
            metricColumn(title: String(localized: "Idle"), value: formatDuration(app.idleTimeToday),
                         icon: "moon.zzz.fill", tint: RKColor.textTertiary,
                         trend: showTrend ? RKTrendBadge(current: app.idleTimeToday, average: app.idleAvg7,
                                             format: { formatDuration(TimeInterval($0)) }) : nil)
            divider
            if showFrontmost {
                metricColumn(title: String(localized: "Frontmost"), value: app.currentFrontmostApp?.displayName ?? "—",
                             icon: "macwindow", tint: RKColor.domKeys, mono: false)
            } else {
                // 看历史 / 多日窗口时「当前激活窗口」没有意义,改成该窗口有多少 app 被统计到。
                metricColumn(title: String(localized: "Apps tracked"), value: "\(appsWithActivity)",
                             icon: "square.stack.3d.up", tint: RKColor.domKeys)
            }
            Spacer(minLength: 0)
        }
        .rkPanel()
    }

    private var divider: some View {
        Rectangle().fill(RKColor.separator).frame(width: 1, height: 40).padding(.horizontal, 20)
    }

    private var appsWithActivity: Int {
        app.appsToday.filter { $0.keystrokes > 0 || $0.foregroundSeconds > 0 }.count
    }

    private func metricColumn(title: String, value: String, icon: String, tint: Color,
                              mono: Bool = true, trend: RKTrendBadge? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RKPanelHeader(title, icon: icon, tint: tint)
            Text(value)
                // 数据用 Departure d3(20);非数据(app 名)改 SF Mono 14 —— 像素字不画自由文本
                .font(mono ? RKFont.display(RKFont.RKType.d3) : RKFont.mono(14, weight: .semibold))
                .foregroundStyle(mono ? tint : RKColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .truncationMode(.tail)
            if let trend { trend }
        }
        .frame(minWidth: 110, alignment: .leading)
    }

    // MARK: - Apps table

    private var appsTable: some View {
        let rows = expanded ? app.appsToday : Array(app.appsToday.prefix(initialRows))
        return VStack(spacing: 0) {
            if app.appsToday.count > initialRows {
                Button { expanded.toggle() } label: {
                    HStack {
                        Text(expanded ? "Show top 25" : "Show all apps")
                        Spacer()
                        Text(verbatim: "\(rows.count) / \(app.appsToday.count)")
                        RKIcon(name: expanded ? "chevron.up" : "chevron.down", size: 12, color: RKColor.amber)
                    }
                    .font(RKFont.mono(12)).foregroundStyle(RKColor.amber)
                    .padding(14).contentShape(Rectangle())
                }.buttonStyle(RKIconPressStyle())
            }
            tableHeader
            Rectangle().fill(RKColor.separator).frame(height: 1)
            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                tableRow(idx: idx, row: row)
                if idx < rows.count - 1 {
                    Rectangle().fill(RKColor.separator).frame(height: 1)
                }
            }
        }
        .rkPanel(padding: 0)
    }

    private var tableHeader: some View {
        HStack(spacing: 12) {
            headerCell("#", width: 28, align: .trailing)
            headerCell(String(localized: "APP"), width: nil, align: .leading)
            headerCell(String(localized: "KEYSTROKES"), width: 100, align: .trailing)
            headerCell(String(localized: "CLICKS"), width: 70, align: .trailing)
            headerCell(String(localized: "FOREGROUND"), width: 96, align: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func headerCell(_ text: String, width: CGFloat?, align: Alignment) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(RKColor.textTertiary)
            .frame(width: width, alignment: align)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: align)
    }

    private func tableRow(idx: Int, row: AppShare) -> some View {
        HStack(spacing: 12) {
            Text("\(idx + 1)")
                .font(RKFont.mono(12)).foregroundStyle(RKColor.textTertiary)
                .frame(width: 28, alignment: .trailing)
            AppIconView(bundleID: row.bundleID, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.displayName)
                    .font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
                    .lineLimit(1).truncationMode(.tail)
                Text(row.bundleID)
                    .font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.keystrokes.formatted(.number))
                .font(RKFont.mono(12)).foregroundStyle(RKColor.textPrimary)
                .frame(width: 100, alignment: .trailing)
            Text(row.leftClicks.formatted(.number))
                .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
                .frame(width: 70, alignment: .trailing)
            Text(formatDuration(row.foregroundTime))
                .font(RKFont.mono(12)).foregroundStyle(RKColor.textSecondary)
                .frame(width: 96, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(idx % 2 == 1 ? RKColor.elevated.opacity(0.3) : Color.clear)   // 隔行色
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(localized: "\(h)h \(m)m") }
        if m > 0 { return String(localized: "\(m)m \(sec)s") }
        return String(localized: "\(sec)s")
    }

    // MARK: - Time vs Typing card

    private var timeVsTypingCard: some View {
        let apps = Array(app.appsToday
            .filter { $0.id != "com.apple.loginwindow" && ($0.foregroundSeconds > 0 || $0.keystrokes > 0) }
            .sorted { $0.foregroundSeconds > $1.foregroundSeconds }
            .prefix(10))
        return VStack(alignment: .leading, spacing: 12) {
            RKPanelHeader(String(localized: "Time vs typing"), icon: "square.stack.3d.up.fill") {
                HStack(spacing: 12) {
                    RKChartLegend(title: Text("produce"), icon: "circle.fill", tint: RKColor.domKeys)
                    RKChartLegend(title: Text("consume"), icon: "circle.fill", tint: RKColor.textTertiary)
                }.font(RKFont.mono(9)).foregroundStyle(RKColor.textSecondary)
            }
            .help("// above the dashed line = types more than average for its time (production)")
            if apps.isEmpty {
                Text("// no app data yet").font(RKFont.mono(12)).foregroundStyle(RKColor.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
            } else {
                TimeVsTypingScatter(apps: apps)
            }
        }
        .rkPanel()
    }
}

// MARK: - Time vs typing (scatter quadrant)

/// 停留时间 × 敲键量散点图。X=前台秒、Y=击键(各按自身峰值归一);一条过原点的虚线 = 全体平均
/// 敲键强度(keys/秒),线上方 = 比平均敲得多(生产/琥珀)、下方 = 停留久但敲得少(消费/灰)。
/// hover 出详情(时长 / 击键 / 强度 / 生产·消费)。比逐 app 横条更像分析仪表,跟下面的 Apps 表区分开。
private struct TimeVsTypingScatter: View {
    let apps: [AppShare]
    @State private var hover: Int? = nil

    var body: some View {
        let totalT = Double(apps.reduce(0) { $0 + $1.foregroundSeconds })
        let totalK = Double(apps.reduce(0) { $0 + $1.keystrokes })
        let avgSlope = totalT > 0 ? totalK / totalT : 0      // 全体平均敲键强度 keys/秒
        // app 用量量级跨度大 → 对数轴(log1p,容 0),否则少数高频 app 把其余全挤到左下角。
        let lt = apps.map { log1p(Double($0.foregroundSeconds)) }
        let lk = apps.map { log1p(Double($0.keystrokes)) }
        let ltMin = lt.min() ?? 0, ltMax = lt.max() ?? 1
        let lkMin = lk.min() ?? 0, lkMax = lk.max() ?? 1
        let ltRange = max(ltMax - ltMin, 1e-9), lkRange = max(lkMax - lkMin, 1e-9)
        return GeometryReader { geo in
            // 内嵌画框留边:左给 keys 轴标、下给 time 轴标,四周留出图标半径不裁角。
            let plot = CGRect(x: 18, y: 18, width: geo.size.width - 34, height: geo.size.height - 38)
            let positions = apps.map { a -> CGPoint in
                let xN: CGFloat = ltMax > ltMin ? CGFloat((log1p(Double(a.foregroundSeconds)) - ltMin) / ltRange) : 0.5
                let yN: CGFloat = lkMax > lkMin ? CGFloat((log1p(Double(a.keystrokes)) - lkMin) / lkRange) : 0.5
                return CGPoint(x: plot.minX + xN * plot.width, y: plot.maxY - yN * plot.height)
            }
            let production = apps.map { Double($0.keystrokes) * totalT > Double($0.foregroundSeconds) * totalK }
            // 平均强度虚线:在 time 跨度两端取 (t, avgSlope·t),走同一对数归一映射到屏幕,clip 到画框内。
            let tLo = Double(apps.map(\.foregroundSeconds).min() ?? 0)
            let tHi = Double(apps.map(\.foregroundSeconds).max() ?? 1)
            let linePts = [tLo, tHi].map { t -> CGPoint in
                let k = avgSlope * t
                let xN: CGFloat = ltMax > ltMin ? CGFloat((log1p(t) - ltMin) / ltRange) : 0.5
                let yN: CGFloat = lkMax > lkMin ? CGFloat((log1p(k) - lkMin) / lkRange) : 0.5
                return CGPoint(x: plot.minX + xN * plot.width, y: plot.maxY - yN * plot.height)
            }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    // 画框底 + 细线网格 + 边框(对齐其他卡片的「框中图」观感)
                    let frame = Path(roundedRect: plot, cornerRadius: 4)
                    ctx.fill(frame, with: .color(RKColor.well))
                    var grid = Path()
                    for f in [0.25, 0.5, 0.75] {
                        let x = plot.minX + CGFloat(f) * plot.width
                        grid.move(to: CGPoint(x: x, y: plot.minY)); grid.addLine(to: CGPoint(x: x, y: plot.maxY))
                        let y = plot.minY + CGFloat(f) * plot.height
                        grid.move(to: CGPoint(x: plot.minX, y: y)); grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    }
                    ctx.stroke(grid, with: .color(RKColor.separator), lineWidth: 0.5)   // 网格用足 separator(原 ×0.45 几乎不可见)
                    // 平均强度虚线(端点可能落在画框外 → clip 上下文副本画)
                    var lineCtx = ctx
                    lineCtx.clip(to: frame)
                    var line = Path()
                    line.move(to: linePts[0]); line.addLine(to: linePts[1])
                    lineCtx.stroke(line, with: .color(RKColor.textTertiary.opacity(0.5)),   // 均值参考线 = 中性引导
                                   style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    ctx.stroke(frame, with: .color(RKColor.border), lineWidth: 1)
                    ctx.draw(Text("keys").font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary),
                             at: CGPoint(x: plot.minX + 2, y: plot.minY - 6), anchor: .bottomLeading)
                    ctx.draw(Text("time").font(RKFont.mono(8)).foregroundStyle(RKColor.textTertiary),
                             at: CGPoint(x: plot.maxX, y: plot.maxY + 13), anchor: .trailing)
                }
                ForEach(Array(apps.enumerated()), id: \.element.id) { i, a in
                    marker(a, at: positions[i], highlighted: hover == i, production: production[i], dimmed: hover != nil && hover != i)
                }
                if let h = hover, h < apps.count {
                    tooltip(apps[h], production: production[h])
                        .position(x: min(max(positions[h].x, 54), max(geo.size.width - 54, 54)),
                                  y: max(positions[h].y - 40, 22))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    hover = positions.enumerated()
                        .map { ($0.offset, hypot($0.element.x - pt.x, $0.element.y - pt.y)) }
                        .filter { $0.1 < 18 }.min { $0.1 < $1.1 }?.0
                case .ended:
                    hover = nil
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)   // 正方形画区
        .frame(maxWidth: 520)                 // 画区放大 → 整卡更高、画布空间更足
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// app 图标作点 + 生产/消费色环(domKeys=生产、灰=消费);hover 放大并把其余压暗。
    private func marker(_ a: AppShare, at p: CGPoint, highlighted: Bool, production: Bool, dimmed: Bool) -> some View {
        let size: CGFloat = highlighted ? 30 : 24
        let ring = production ? RKColor.domKeys : RKColor.textTertiary
        return ZStack {
            AppIconView(bundleID: a.bundleID, size: size)
            RoundedRectangle(cornerRadius: size * 0.22)
                .strokeBorder(ring, lineWidth: 2)
                .frame(width: size, height: size)
        }
        .opacity(dimmed ? 0.4 : 1)
        .position(x: p.x, y: p.y)
        .allowsHitTesting(false)
    }

    private func tooltip(_ a: AppShare, production: Bool) -> some View {
        let intensity = a.foregroundSeconds > 0 ? Double(a.keystrokes) * 60 / Double(a.foregroundSeconds) : 0
        let intensityStr = String(format: "%.0f", intensity)
        return VStack(alignment: .leading, spacing: 2) {
            Text(a.displayName).font(RKFont.mono(10)).foregroundStyle(RKColor.textPrimary).lineLimit(1)
            Text("\(formatDuration(a.foregroundTime)) · \(a.keystrokes.formatted(.number)) keys")
                .font(RKFont.mono(9)).foregroundStyle(RKColor.textSecondary)
            Text(production ? String(localized: "\(intensityStr) keys/min · production")
                            : String(localized: "\(intensityStr) keys/min · consumption"))
                .font(RKFont.mono(9)).foregroundStyle(production ? RKColor.domKeys : RKColor.textTertiary)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(RKColor.elevated))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(RKColor.border, lineWidth: 1))
        .fixedSize()
        .allowsHitTesting(false)
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(localized: "\(h)h \(m)m") }
        if m > 0 { return String(localized: "\(m)m \(sec)s") }
        return String(localized: "\(sec)s")
    }
}
