import SwiftUI

/// Records 页：四组全历史成就读数（① DAY STREAK ② TOP BY DAY ③ ALL-TIME TOP ④ LIFETIME）。
/// hover 明细走一个**跟随光标的方框**（无箭头，viewport 级、不被卡片裁剪，和图表 tooltip 同风格）：
/// - 可量化读数（KPM / 手指行程 / 滚动距离 / 词数）→ 顶部一块 IN PERSPECTIVE（`≈ N× EVEREST`）。
/// - TOP BY DAY 的峰值 → 当日键盘 / app + 日期。
/// - ALL-TIME TOP → 完整 1..N 名次（TOP APP 带 app 图标）。
struct RecordsView: View {
    @Environment(AppState.self) private var app
    @State private var hover = RecordHover()

    private static let space = "recordsRoot"

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if app.lifetimeTotal > 0 || app.lifetimeClicks > 0 || app.lifetimeScroll > 0
                            || app.lifetimeActiveTime > 0 || app.lifetimeIdleTime > 0 {
                            streakCard
                            topByDayCard
                            allTimeCard
                            lifetimeCard
                        } else {
                            ActivityEmptyView(.records)
                        }
                    }
                    .padding(20)
                    .rkPageWidth()
                }

                RecordHoverOverlay(hover: hover, size: geo.size)
            }
            .coordinateSpace(.named(Self.space))
        }
        .rkScreenBackground()
        .task { app.refreshFingerprint(); app.refreshRecords() }
    }

    private func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 18) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 卡片

    private var streakCard: some View {
        RecordCard(String(localized: "Day streak"), icon: "flame.fill", domain: RKColor.achGold) {
            grid {
                GridRow {
                    recordCell(String(localized: "TOTAL ACTIVE DAYS"), app.totalActiveDays > 0 ? "\(app.totalActiveDays)" : "—", tint: RKColor.domKeys)
                    recordCell(String(localized: app.streakIncomplete ? "CONFIRMED STREAK" : "ACTIVE STREAK"), app.activeStreak > 0 ? "\(app.activeStreak)" : "—",
                               sub: app.streakStartDay.map { String(localized: "since \(recDate($0))") },
                               tint: app.activeStreak >= 7 ? RKColor.achGold : RKColor.textPrimary)
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
            if app.streakIncomplete {
                Text("Earlier continuity is unknown · Showing the confirmed streak")
                    .font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
            }
        }
    }

    private var topByDayCard: some View {
        RecordCard(String(localized: "Top by day"), icon: "trophy.fill", domain: RKColor.achGold) {
            grid {
                GridRow {
                    peakCell(String(localized: "PEAK KPM"), app.peakKPMRecord.map { "\($0.kpm)" }, day: app.peakKPMRecord?.day, tint: RKColor.achGold,
                             perspective: (Double(app.peakKPMRecord?.kpm ?? app.peakKPM), tempoRefs))
                    peakCell(String(localized: "PEAK DAY"), app.peakDay.map { $0.count.formatted(.number) }, day: app.peakDay?.day, tint: RKColor.domKeys)
                    peakCell(String(localized: "BEST DELETE RATE"), app.bestDeleteRateRecord.map { String(format: "%.1f%%", $0.rate * 100) },
                             day: app.bestDeleteRateRecord?.day, tint: RKColor.jdBetter)
                }
                GridRow {
                    recordCell(String(localized: "PEAK CLICKS"), app.peakClickDay.map { $0.count.formatted(.number) } ?? "—",
                               sub: dateSub(app.peakClickDay?.day), tint: RKColor.domMouse)
                    recordCell(String(localized: "PEAK SCROLL"), app.peakScrollDay.map { $0.count.formatted(.number) } ?? "—",
                               sub: dateSub(app.peakScrollDay?.day), tint: RKColor.domScroll)
                }
                GridRow {
                    peakCell(String(localized: "LONGEST ACTIVE"), app.peakActiveDay.map { dur(Double($0.count)) }, day: app.peakActiveDay?.day, tint: RKColor.domTime)
                    recordCell(String(localized: "LONGEST IDLE"), app.peakIdleDay.map { dur(Double($0.count)) } ?? "—",
                               sub: dateSub(app.peakIdleDay?.day), tint: RKColor.textSecondary)
                }
            }
        }
    }

    private var allTimeCard: some View {
        RecordCard(String(localized: "All-time top"), icon: "crown.fill", domain: RKColor.achGold) {
            grid {
                GridRow {
                    topCell(String(localized: "TOP KEYBOARD"), unit: String(localized: "keys"), tint: RKColor.domKeys,
                            rows: app.topKeyboards.map { ($0.name, $0.total.formatted(.number), $0.transport.isEmpty ? nil : TransportIcon.label($0.transport, deviceName: $0.name), nil) })
                    topCell(String(localized: "TOP APP"), unit: String(localized: "keys"), tint: RKColor.domKeys,
                            rows: app.topApps.map { ($0.displayName, $0.keystrokes.formatted(.number), nil, $0.bundleID) })
                    topCell(String(localized: "TOP SCREEN"), unit: String(localized: "clicks"), tint: RKColor.domMouse,
                            rows: app.topScreens.map { ($0.name, $0.clicks.formatted(.number), nil, nil) })
                }
                GridRow {
                    topCell(String(localized: "TOP WEEK"), unit: String(localized: "keys"), tint: RKColor.domKeys,
                            rows: app.periodRecords.weeks.map { (periodLabel($0.day, .week), $0.count.formatted(.number), nil, nil) })
                    topCell(String(localized: "TOP MONTH"), unit: String(localized: "keys"), tint: RKColor.domKeys,
                            rows: app.periodRecords.months.map { (periodLabel($0.day, .month), $0.count.formatted(.number), nil, nil) })
                    topCell(String(localized: "TOP YEAR"), unit: String(localized: "keys"), tint: RKColor.domKeys,
                            rows: app.periodRecords.years.map { (periodLabel($0.day, .year), $0.count.formatted(.number), nil, nil) })
                }
            }
        }
    }

    private var lifetimeCard: some View {
        RecordCard(String(localized: "Lifetime"), icon: "infinity", domain: RKColor.domKeys) {
            grid {
                GridRow {
                    recordCell(String(localized: "KEYS"), nz(app.lifetimeTotal) { app.lifetimeTotal.formatted(.number) }, tint: RKColor.domKeys)
                    compCell(String(localized: "WORDS"), nz(app.lifetimeTotal) { lifetimeWords.formatted(.number) },
                             tint: RKColor.domKeys, compValue: Double(lifetimeWords), refs: libraryScale(for: currentRecordLanguage).works)
                    compCell(String(localized: "FINGER TRAVEL"), nz(app.lifetimeTotal) { metersStr(Double(app.lifetimeTotal) * 0.0023) },
                             tint: RKColor.domKeys, compValue: Double(app.lifetimeTotal) * 0.0023, refs: mileageRefs)
                }
                GridRow {
                    recordCell(String(localized: "SCROLL LINES"), nz(app.lifetimeScroll) { app.lifetimeScroll.formatted(.number) }, tint: RKColor.domScroll)
                    compCell(String(localized: "SCROLL DISTANCE"), nz(app.lifetimeScroll) { metersStr(Double(app.lifetimeScroll) * 0.085) },
                             tint: RKColor.domScroll, compValue: Double(app.lifetimeScroll) * 0.085, refs: mileageRefs)
                    recordCell(String(localized: "CLICKS"), nz(app.lifetimeClicks) { app.lifetimeClicks.formatted(.number) }, tint: RKColor.domMouse)
                }
                GridRow {
                    recordCell(String(localized: "ACTIVE TIME"), app.lifetimeActiveTime > 0 ? dur(app.lifetimeActiveTime) : "—", tint: RKColor.domTime)
                    recordCell(String(localized: "IDLE TIME"), app.lifetimeIdleTime > 0 ? dur(app.lifetimeIdleTime) : "—", tint: RKColor.textSecondary)
                }
            }
        }
    }

    // MARK: - Cell builders

    private func cellBody(_ label: String, _ value: String, tint: Color, sub: String?, valueSize: CGFloat = 22) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary).tracking(0.5).lineLimit(1)
            Text(value).font(RKFont.display(valueSize)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.45)
            Text(sub ?? " ").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 纯读数格（无 hover）。
    private func recordCell(_ label: String, _ value: String, sub: String? = nil, tint: Color) -> some View {
        cellBody(label, value, tint: tint, sub: sub)
    }

    /// TOP BY DAY 峰值格：卡上值 + 日期；hover 看（可选）现实参照 + 当日键盘/app。
    private func peakCell(_ label: String, _ value: String?, day: Date?, tint: Color,
                          perspective: (value: Double, refs: [ScaleRef])? = nil) -> some View {
        let ctx = day.flatMap { app.recordDayContexts[$0] }
        return withTip(cellBody(label, value ?? "—", tint: tint, sub: day.map(recDate)),
                       peakTip(perspective: perspective, ctx: ctx, day: day))
    }

    /// LIFETIME 里带现实参照 hover 的读数格。
    private func compCell(_ label: String, _ value: String, tint: Color, compValue: Double, refs: [ScaleRef]) -> some View {
        let t: RecordTip? = compValue > 0 ? RecordTip(perspective: perspectiveText(compValue, refs)) : nil
        return withTip(cellBody(label, value, tint: tint, sub: nil), t)
    }

    /// ALL-TIME TOP 格：卡上 rank-1；hover 完整 1..N（rows 末位可带 bundleID → app 图标）。
    private func topCell(_ label: String, unit: String, tint: Color,
                         rows: [(name: String, amount: String, detail: String?, bundleID: String?)]) -> some View {
        let top = rows.first
        let body = cellBody(label, top?.name ?? "—", tint: tint, sub: top.map { String(localized: "\($0.amount) \(unit)") } ?? " ", valueSize: 17)
        var t: RecordTip? = nil
        if !rows.isEmpty {
            t = RecordTip(sections: [.init(title: label, amountTint: tint, rows: rows.enumerated().map { i, r in
                .init(rank: i + 1, goldRank: i == 0, appBundleID: r.bundleID, name: r.name, detail: r.detail, amount: r.amount)
            })])
        }
        return withTip(body, t)
    }

    // MARK: - hover → 中央 tooltip

    @ViewBuilder
    private func withTip<V: View>(_ view: V, _ t: RecordTip?) -> some View {
        view
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                switch phase {
                case .active(let p):
                    hover.tip = t
                    if t != nil { hover.point = p }
                case .ended:
                    if hover.tip == t { hover.tip = nil }
                }
            }
    }

    private func peakTip(perspective: (value: Double, refs: [ScaleRef])?, ctx: DayContext?, day: Date?) -> RecordTip? {
        var t = RecordTip()
        if let per = perspective, per.value > 0 { t.perspective = perspectiveText(per.value, per.refs) }
        if let ctx {
            if !ctx.keyboards.isEmpty {
                t.sections.append(.init(title: String(localized: "KEYBOARD"), rows: ctx.keyboards.map {
                    .init(name: $0.name, detail: TransportIcon.label($0.transport, deviceName: $0.name), amount: $0.keys.formatted(.number))
                }))
            }
            if !ctx.apps.isEmpty {
                t.sections.append(.init(title: String(localized: "APP"), rows: ctx.apps.map {
                    .init(name: $0.name, amount: $0.keys.formatted(.number))
                }))
            }
        }
        if let day, !t.sections.isEmpty { t.footer = recDate(day) }
        return t.isEmpty ? nil : t
    }

    /// 「≈ N× {已越过参照}」（大写）；低于最小参照 → 「x% OF A {下一档}」。
    private func perspectiveText(_ value: Double, _ refs: [ScaleRef]) -> String {
        let p = place(value: value, in: refs)
        if let below = p.below, let r = p.ratioBelow {
            let m = r >= 10 ? String(format: "%.0f", r) : String(format: "%.1f", r)
            return String(localized: "≈ \(m)× \(below.label.uppercased())")
        }
        if let above = p.above, let pr = p.progressAbove {
            return String(localized: "\(Int((pr * 100).rounded()))% OF A \(above.label.uppercased())")
        }
        return "—"
    }

    // MARK: - 小工具

    private func dateSub(_ d: Date?) -> String? { d.map(recDate) }
    private func recDate(_ d: Date) -> String { TimePresentation.date(d, calendar: app.statisticalCalendar) }
    /// en = 词数（estimatedWords）；zh/ja = 字数（estimatedCJKChars）——口径与书目参照同步切换。
    private var lifetimeWords: Int { Int(libraryScale(for: currentRecordLanguage).amount(app)) }
    private func nz(_ n: Int, _ body: () -> String) -> String { n > 0 ? body() : "—" }
    private func metersStr(_ m: Double) -> String {
        m >= 1000 ? String(localized: "\(String(format: "%.1f", m / 1000)) km")
                  : String(localized: "\(String(format: "%.0f", m)) m")
    }

    private func dur(_ seconds: Double) -> String {
        let s = Int(seconds), h = s / 3600, m = (s % 3600) / 60
        if h >= 100 { return String(localized: "\(h)h") }
        if h > 0 { return String(localized: "\(h)h \(m)m") }
        if m > 0 { return String(localized: "\(m)m") }
        return String(localized: "\(s)s")
    }

    private enum PeriodKind { case week, month, year }
    private func periodLabel(_ d: Date, _ p: PeriodKind) -> String {
        switch p {
        case .week:  return String(localized: "wk \(TimePresentation.monthDay(d, calendar: app.statisticalCalendar))")
        case .month: return TimePresentation.monthYear(d, calendar: app.statisticalCalendar)
        case .year:  return String(app.statisticalCalendar.component(.year, from: d))
        }
    }
}

// MARK: - Tooltip 数据模型 + 渲染

/// 指针移动只更新浮层；四张记录卡不订阅坐标。
@Observable private final class RecordHover {
    var tip: RecordTip?
    var point: CGPoint = .zero
}

private struct RecordHoverOverlay: View {
    let hover: RecordHover
    let size: CGSize

    var body: some View {
        if let tip = hover.tip, !tip.isEmpty {
            RecordTipBox(tip: tip)
                .fixedSize()
                .offset(tipOffset(hover.point))
                .allowsHitTesting(false)
        }
    }

    /// tooltip 落点：默认光标右下；贴右边缘翻到左侧；纵向夹在可视区内。
    private func tipOffset(_ tipPt: CGPoint) -> CGSize {
        let bw: CGFloat = 300, bh: CGFloat = 280
        let x = (tipPt.x + 16 + bw <= size.width) ? tipPt.x + 16 : max(8, tipPt.x - bw - 16)
        let y = min(max(tipPt.y + 12, 8), max(8, size.height - bh - 8))
        return CGSize(width: x, height: y)
    }
}

private struct RecordTip: Equatable {
    var perspective: String? = nil     // "≈ 19× EVEREST"
    var sections: [Section] = []
    var footer: String? = nil          // 记录日期

    struct Section: Equatable {
        var title: String? = nil
        var amountTint: Color = RKColor.domKeys
        var rows: [Row] = []
    }
    struct Row: Equatable {
        var rank: Int? = nil
        var goldRank: Bool = false
        var appBundleID: String? = nil
        var name: String
        var detail: String? = nil
        var amount: String? = nil
    }

    var isEmpty: Bool { perspective == nil && sections.allSatisfy { $0.rows.isEmpty } }
}

/// 跟随光标的方框（无箭头）。
private struct RecordTipBox: View {
    let tip: RecordTip

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let per = tip.perspective {
                VStack(alignment: .leading, spacing: 3) {
                    Text("IN PERSPECTIVE").font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary).tracking(0.8)
                    Text(per).font(RKFont.mono(13)).foregroundStyle(RKColor.achGold)
                }
                if !tip.sections.isEmpty { line }
            }
            ForEach(Array(tip.sections.enumerated()), id: \.offset) { _, sec in
                VStack(alignment: .leading, spacing: 5) {
                    if let title = sec.title {
                        Text(title).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary).tracking(0.8)
                    }
                    ForEach(Array(sec.rows.enumerated()), id: \.offset) { _, r in
                        HStack(spacing: 9) {
                            if let rank = r.rank {
                                Text("\(rank)").font(RKFont.mono(10))
                                    .foregroundStyle(r.goldRank ? RKColor.achGold : RKColor.textTertiary)
                                    .frame(width: 15, alignment: .trailing)
                            }
                            if let bid = r.appBundleID { AppIconView(bundleID: bid, size: 14) }
                            Text(r.name).font(RKFont.mono(11)).foregroundStyle(RKColor.textPrimary).lineLimit(1)
                            if let d = r.detail { Text(d).font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary) }
                            Spacer(minLength: 16)
                            if let a = r.amount { Text(a).font(RKFont.mono(11)).foregroundStyle(sec.amountTint) }
                        }
                    }
                }
            }
            if let footer = tip.footer {
                if !tip.sections.isEmpty { line }
                Text(footer).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
            }
        }
        .padding(14)
        .frame(minWidth: 200, maxWidth: 340, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(RKColor.base)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RKColor.border, lineWidth: 1))
        )
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }

    private var line: some View { Rectangle().fill(RKColor.separator).frame(height: 1) }
}

// MARK: - RecordCard

private struct RecordCard<Content: View>: View {
    let title: String
    let icon: String
    let domain: Color
    @ViewBuilder var content: Content

    init(_ title: String, icon: String, domain: Color, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.domain = domain
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RKPanelHeader(title, icon: icon, tint: domain)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .rkPanel()
    }
}
