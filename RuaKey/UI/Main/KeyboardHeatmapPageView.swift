import SwiftUI

/// 键盘热力图页 —— 终端皮肤。Range 段控(Today / 7D / 30D / All)驱动 `AppState.heatmapRange`,
/// AppState 重拉 `keyHeatmap`。Overview 三块读数 + 整块键盘热力图 + Top keys 排行。
struct KeyboardHeatmapPageView: View {
    @Environment(AppState.self) private var app
    @State private var contentWidth: CGFloat = 0
    private var cardsWidth: CGFloat { min(contentWidth, RKLayout.maxContentWidth) - 40 }

    private var totalPresses: Int { app.keyHeatmap.reduce(0) { $0 + $1.count } }
    private var distinctKeys: Int { app.keyHeatmap.filter { $0.count > 0 }.count }
    /// Top keys / 最常用键只看 Keyboard page(0x07)的物理键,按 count 降序。
    private var topKeys: [KeyCount] {
        app.keyHeatmap.filter { $0.usagePage == 0x07 && $0.count > 0 }.sorted { $0.count > $1.count }
    }

    /// Least used / 最少用键:非零、page 0x07,升序;排除已出现在 Top 15 里的键,取最少 5 个。
    /// 仅当能凑齐 5 个不重叠的键(等价 distinctKeys >= 20)才显示面板,避免与 Top keys 重叠。
    private var leastUsedKeys: [KeyCount] {
        let topIDs = Set(topKeys.prefix(15).map(\.id))
        return Array(topKeys.reversed().filter { !topIDs.contains($0.id) }.prefix(5))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if totalPresses == 0 {
                    ActivityEmptyView(.heatmap)
                } else {
                    section(String(localized: "Overview")) { tilesGrid }
                    KeyboardHeatmapPanel(totalPresses: totalPresses)
                }
                if !topKeys.isEmpty {
                    section(String(localized: "Top keys")) { topKeysPanel }
                }
                if leastUsedKeys.count == 5 {
                    section(String(localized: "Least used keys")) { leastUsedPanel }
                }
            }
            .padding(20)
            .rkPageWidth()
        }
        .tint(RKColor.amber)
        .rkScreenBackground()
        .rkMeasureWidth(into: $contentWidth)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            RKSectionHeader(title)
            content()
        }
    }

    // MARK: - Overview tiles

    /// 七日对比只在 Today 档有意义(其余档本就是多日聚合,不再叠加七日基线)。
    private var showTrend: Bool { app.viewRange == .day }

    private var tilesGrid: some View {
        MetricGrid(columns: rkColumns(available: cardsWidth, maxColumns: 3)) {
            RKMetricTile(icon: "keyboard", label: String(localized: "Total presses"),
                         value: totalPresses.formatted(.number), tint: RKColor.amber,
                         trend: showTrend ? RKTrendBadge(current: Double(totalPresses), average: app.heatTotalAvg7) : nil)
            RKMetricTile(icon: "square.grid.3x3.fill", label: String(localized: "Distinct keys"),
                         value: distinctKeys.formatted(.number), tint: RKColor.amber,
                         caption: String(localized: "keys hit"),
                         trend: showTrend ? RKTrendBadge(current: Double(distinctKeys), average: app.heatDistinctAvg7) : nil)
            if let top = topKeys.first {
                RKMetricTile(icon: "trophy.fill", label: String(localized: "Most pressed"),
                             value: HIDUsageMapper.baseKeyLabel(usagePage: top.usagePage, usage: top.usage),
                             tint: RKColor.achGold,   // 记录语义 = 成就金
                             caption: String(localized: "\(top.count.formatted(.number)) presses"),
                             trend: showTrend ? RKTrendBadge(current: Double(top.count), average: app.heatTopAvg7) : nil)
            } else {
                RKMetricTile(icon: "trophy", label: String(localized: "Most pressed"),
                             value: "—", tint: RKColor.textTertiary, caption: String(localized: "no data yet"))
            }
        }
    }

    // MARK: - Top keys

    private var topKeysPanel: some View {
        let top = Array(topKeys.prefix(15))
        let maxCount = top.first?.count ?? 1
        return VStack(spacing: 10) {
            ForEach(Array(top.enumerated()), id: \.element.id) { idx, item in
                HStack(spacing: 12) {
                    Text("#\(idx + 1)")
                        .font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                        .frame(width: 26, alignment: .leading)
                    RKKeycap(label: keycapLabel(item.usagePage, item.usage),
                             hot: idx == 0, width: 30, height: 30, fontSize: 13)
                    RKProgressBar(value: Double(item.count) / Double(maxCount))
                    Text(item.count.formatted(.number))
                        .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                        .frame(minWidth: 64, alignment: .trailing)
                }
            }
        }
        .rkPanel()
    }

    private var leastUsedPanel: some View {
        let least = leastUsedKeys
        let maxCount = least.map(\.count).max() ?? 1   // 组内归一化(对最少用里最大的那个),否则全空
        return VStack(spacing: 10) {
            ForEach(Array(least.enumerated()), id: \.element.id) { idx, item in
                HStack(spacing: 12) {
                    Text("#\(idx + 1)")
                        .font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                        .frame(width: 26, alignment: .leading)
                    RKKeycap(label: keycapLabel(item.usagePage, item.usage),
                             hot: false, width: 30, height: 30, fontSize: 13)
                    RKProgressBar(value: Double(item.count) / Double(maxCount))
                    Text(item.count.formatted(.number))
                        .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                        .frame(minWidth: 64, alignment: .trailing)
                }
            }
        }
        .rkPanel()
    }

    /// 键帽上用紧凑符号(空格→␣、退格→⌫…),让特殊键也能塞进方形键帽;其余落回词表。
    private func keycapLabel(_ page: UInt32, _ usage: UInt32) -> String {
        if page == 0x07 {
            switch usage {
            case 0x2C: return "␣"           // Space
            case 0x2A: return "⌫"           // Backspace
            case 0x28: return "↩"           // Return (Keypad Enter 0x58 走 baseKeyLabel → "K↩",区分主回车)
            case 0x2B: return "⇥"           // Tab
            case 0x29: return "esc"
            case 0x39: return "⇪"           // Caps Lock
            // 左右修饰键分开标 —— rank 里同时出现 L/R 时不再都显示成同一个 glyph 引起困惑。
            case 0xE0: return "L⌃"
            case 0xE4: return "R⌃"
            case 0xE1: return "L⇧"
            case 0xE5: return "R⇧"
            case 0xE2: return "L⌥"
            case 0xE6: return "R⌥"
            case 0xE3: return "L⌘"
            case 0xE7: return "R⌘"
            case 0x4F: return "→"
            case 0x50: return "←"
            case 0x51: return "↓"
            case 0x52: return "↑"
            default: break
            }
        }
        return HIDUsageMapper.baseKeyLabel(usagePage: page, usage: usage)
    }
}

/// 键间悬停只更新本面板的读数，避免重新计算页面排行。
private struct KeyboardHeatmapPanel: View {
    @Environment(AppState.self) private var app
    let totalPresses: Int
    @State private var hovered: HeatHoverInfo?   // 当前悬停的键 → 喂 rampLegend 那行读数

    var body: some View {
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 14) {
            RKPanelHeader(String(localized: "Key heatmap"), icon: "keyboard")   // Range 段控已移到顶部 header(影响整页)
            HStack(spacing: 8) {
                Text("LAYOUT")
                    .font(.system(size: 10, weight: .semibold)).tracking(1.0)
                    .foregroundStyle(RKColor.textTertiary)
                RKSegmented(selection: $app.heatmapLayout,
                            options: KBLayouts.all.map { ($0.id, $0.name) })
                Spacer(minLength: 0)
            }
            rampLegend
            ViewThatFits(in: .horizontal) {
                HStack { Spacer(minLength: 0); board; Spacer(minLength: 0) }
                ScrollView(.horizontal) { board }
            }
            .padding(.top, 4)
        }
        .rkPanel(padding: 20)
    }

    private var board: some View {
        KeyboardHeatmapView(counts: app.keyHeatmap,
                            layout: KBLayouts.layout(app.heatmapLayout),
                            hovered: $hovered)
    }

    /// dim ▸ [ramp] ▸ hot —— 热度色阶图例;右侧挂悬停读数(NAME · 次数 · 占比)。
    private var rampLegend: some View {
        HStack(spacing: 6) {
            Text("dim").font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
            RoundedRectangle(cornerRadius: 2)
                .fill(LinearGradient(colors: [
                    RKColor.ramp(RKColor.domKeys, 0), RKColor.ramp(RKColor.domKeys, 0.25), RKColor.ramp(RKColor.domKeys, 0.5),
                    RKColor.ramp(RKColor.domKeys, 0.72), RKColor.ramp(RKColor.domKeys, 0.88), RKColor.ramp(RKColor.domKeys, 1),
                ], startPoint: .leading, endPoint: .trailing))
                .frame(width: 96, height: 8)
            Text("hot").font(RKFont.mono(9)).foregroundStyle(RKColor.textTertiary)
            Spacer(minLength: 8)
            hoverReadout
        }
        .frame(height: 16)   // 钉死行高:无论读数行有无内容,都不让键盘上下抖
    }

    /// 悬停读数:鼠标扫过键帽时显示 NAME · 次数 · 占比。
    @ViewBuilder
    private var hoverReadout: some View {
        if let h = hovered {
            let share = totalPresses > 0 ? Double(h.count) / Double(totalPresses) : 0
            HStack(spacing: 6) {
                Text(h.name).font(RKFont.mono(11, weight: .medium)).foregroundStyle(RKColor.amber)
                Text("·").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                Text(h.count.formatted(.number)).font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                Text("·").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
                Text(share.formatted(.percent.precision(.fractionLength(1))))
                    .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
            }
            .lineLimit(1)
        }
    }
}
