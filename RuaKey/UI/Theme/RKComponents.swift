import SwiftUI

// MARK: - Sidebar

private struct RKSidebarRow: ViewModifier {
    let active: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .buttonStyle(RKIconPressStyle())
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(active ? RKColor.elevated : RKColor.panelHover)
                    .opacity(active || (enabled && hovering) ? 1 : 0)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(RKColor.amber.opacity(active && enabled && hovering ? 0.07 : 0))
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            }
            .onHover { hovering = $0 }
    }
}

extension View {
    func rkSidebarRow(active: Bool = false) -> some View {
        modifier(RKSidebarRow(active: active))
    }
}

// MARK: - Panel chrome

/// 全局布局常量。
enum RKLayout {
    /// 内容区最大宽度。窗口更宽时内容**不再拉伸**、保持此宽并居中(卡片过宽不好看)。
    static let maxContentWidth: CGFloat = 920
}

extension View {
    /// 页面内容容器:外层铺满 + 居中,内层把内容限制在 `maxContentWidth`。窗口变宽 → 内容居中、卡片不跟着变宽。
    /// 用在每页 ScrollView 的内容(`LazyVStack`)的 `.padding(20)` 之后。
    func rkPageWidth() -> some View {
        self.frame(maxWidth: RKLayout.maxContentWidth)
            .frame(maxWidth: .infinity, alignment: .top)
    }

    /// **Soft Elevated 卡片(v3.1 全局默认)**:`panel` 填充 + 1px line 边 + `r-3`(12px)圆角
    /// + 顶部 1px `insetHi` 内高光 + 微投影。hover:底色抬至 `panelHover`、边线转 strong、投影加深、
    /// 上浮 1px(120ms)。替代旧的扁平 3px 直角面板;高密度列表区用 `rkFlatPanel()`(Flat Terminal)。
    /// 内边距默认 `sp-6`(24);列表行等紧凑场景显式传更小值。
    func rkPanel(padding: CGFloat = 24) -> some View {
        modifier(RKPanelModifier(padding: padding, style: .soft))
    }

    /// **Flat Terminal 变体**:4px 直角 + 1px 边 + 无投影/无上浮,hover 仅底色抬一档。
    /// 给高密度列表 / 表格区(Apps 表等)用,保留终端"密集读数"质感。
    func rkFlatPanel(padding: CGFloat = 16) -> some View {
        modifier(RKPanelModifier(padding: padding, style: .flat))
    }

    /// 屏幕级深色底,铺满安全区。
    func rkScreenBackground() -> some View {
        self.background(RKColor.base.ignoresSafeArea())
    }
}

private struct RKPanelModifier: ViewModifier {
    enum Style { case soft, flat }
    let padding: CGFloat
    let style: Style
    @SwiftUI.State private var hovering = false

    private var radius: CGFloat { style == .soft ? 12 : 4 }

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovering ? RKColor.panelHover : RKColor.panel)
                    // The opaque background defines the entire shadow, including when the chart changes.
                    .shadow(color: .black.opacity(style == .soft ? (hovering ? 0.35 : 0.25) : 0),
                            radius: style == .soft ? (hovering ? 16 : 0.5) : 0,
                            x: 0, y: style == .soft ? (hovering ? 4 : 1) : 0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(hovering ? RKColor.borderStrong : RKColor.border, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .overlay(alignment: .top) {
                if style == .soft {
                    Rectangle().fill(RKColor.insetHi)
                        .frame(height: 1)
                        .padding(.horizontal, radius)
                        .allowsHitTesting(false)
                }
            }
            .offset(y: style == .soft && hovering ? -1 : 0)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Section header (Departure Mono)

/// 区块标题 —— Departure Mono、琥珀、全大写。Dashboard / 统计页的 section 用。
struct RKSectionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(RKFont.display(RKFont.RKType.d3))   // 20pt — 最小展示档(像素字 ≥20)
            .tracking(1.0)
            .foregroundStyle(RKColor.domKeys)
    }
}

// MARK: - Panel header (icon + ALL CAPS label + optional trailing)

/// 面板内的小标头:双色线性图标 + 全大写 SF Pro 标签 + 可选右侧控件。
struct RKPanelHeader<Trailing: View>: View {
    @State private var hovering = false
    let icon: String
    let label: String
    let tint: Color
    @ViewBuilder var trailing: () -> Trailing

    init(_ label: String, icon: String, tint: Color = RKColor.amber,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.label = label
        self.icon = icon
        self.tint = tint
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            HStack(spacing: 6) {
                RKIcon(name: icon, size: 14, color: tint, kind: .chart)
                Text(label.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(1.0)
                    .foregroundStyle(RKColor.textSecondary)
            }
            .environment(\.rkChartHover, hovering)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// 图例沿用各数据域的颜色，字号由所在面板指定。
struct RKChartLegend: View {
    @State private var hovering = false
    let title: Text
    let icon: String
    let tint: Color

    var body: some View {
        Label { title } icon: {
            RKIcon(name: icon, size: 11, color: tint, kind: .chart)
        }
        .foregroundStyle(tint)
        .environment(\.rkChartHover, hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

extension RKPanelHeader where Trailing == EmptyView {
    init(_ label: String, icon: String, tint: Color = RKColor.amber) {
        self.init(label, icon: icon, tint: tint) { EmptyView() }
    }
}

// MARK: - Metric tile (panel + header + dominant number) — 共享给非 Dashboard 页

/// 简单读数卡:RKPanelHeader + Departure 大数字(带辉光)+ 可选副标题 + 可选七日对比徽标。无 sparkline。
struct RKMetricTile: View {
    let icon: String
    let label: String
    let value: String
    var tint: Color = RKColor.amber
    var caption: String? = nil
    var trend: RKTrendBadge? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RKPanelHeader(label, icon: icon, tint: tint)
            Text(value)
                .font(RKFont.display(28))
                .foregroundStyle(tint)
                .shadow(color: tint.opacity(0.30), radius: 4)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
                .animation(RKMotion.grow, value: value)   // 切 range/日期 → 数字跳动到新值
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(RKColor.textTertiary)
                    .lineLimit(1)
            }
            if let trend { trend }
        }
        .rkPanel()
    }
}

// MARK: - Trend badge (今日 vs 前 7 日均值)

/// 七日对比徽标:`📈/📉 <七日均值>`。当前值 ≥ 均值 → 绿色 uptrend 图标;< → 红色 downtrend。
/// 图标后直接跟七日平均的数字(无 "7d avg" 字样,语义靠 tooltip)。`average == 0`(过去 7 天
/// 全空、无基线)时只显示 `—`。
struct RKTrendBadge: View {
    let current: Double
    let average: Double
    /// 均值的展示格式(默认整数千分位;时长 / 百分比卡片传自定义闭包)。
    var format: (Double) -> String = { $0.rounded().formatted(.number) }
    /// 「越高越好」的指标(多数如此)→ 高于均值染绿。退格率这类「越低越好」传 false → 反转配色。
    var higherIsBetter: Bool = true

    private var hasBaseline: Bool { average > 0 }
    private var up: Bool { current >= average }
    /// 箭头方向只表「升/降」;配色表「好/坏」—— 据 higherIsBetter 决定升=好还是降=好。
    private var good: Bool { higherIsBetter ? up : !up }

    var body: some View {
        HStack(spacing: 4) {
            if hasBaseline {
                RKIcon(name: up ? "arrowtriangle.up.circle" : "arrowtriangle.down.circle",
                       size: 13, color: good ? RKColor.jdBetter : RKColor.jdWorse, kind: .chart)
                    .accessibilityLabel(up ? Text("↑") : Text("↓"))
                Text(format(average))
                    .font(.caption)
                    .foregroundStyle(RKColor.textTertiary)
                    .lineLimit(1)
            } else {
                Text("—")
                    .font(.caption)
                    .foregroundStyle(RKColor.textTertiary)
            }
        }
        .help("7-day average: \(hasBaseline ? format(average) : "—")")
    }
}

// MARK: - Stat readout (machine readout: small label + dominant number)

/// 机器读数块:小标签压一个 Departure Mono 大数字(数字视觉压住标签,对齐 DESIGN.md)。
struct RKStatReadout: View {
    let label: String
    let value: String
    var tint: Color = RKColor.amber
    var size: CGFloat = 30
    var caption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(1.2)
                .foregroundStyle(RKColor.textTertiary)
            Text(value)
                .font(RKFont.display(size))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
                .animation(RKMotion.grow, value: value)   // 数字跳动到新值
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(RKColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Keycap (mechanical-keyboard look)

/// 机械键盘键帽:深色外裙 + 略亮的键面(elevated→panel 渐变)+ SF Mono 字面。
/// `hot` 时字面染 peach + peach 描边(combo 的 base key、HUD 当前键)。
/// 多字符标签(如 "esc"/"⌘")字号自动缩到 0.7,保持方块匀称。
struct RKKeycap: View {
    let label: String
    var hot: Bool = false
    var width: CGFloat = 34
    var height: CGFloat = 36
    var fontSize: CGFloat = 13

    private var resolvedFont: CGFloat {
        label.count > 1 ? (fontSize * 0.7).rounded() : fontSize
    }

    var body: some View {
        ZStack {
            // 外裙
            RoundedRectangle(cornerRadius: 6, style: .continuous)   // r-1
                .fill(RKColor.base)
            // 键面
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(LinearGradient(colors: [RKColor.elevated, RKColor.panel],
                                     startPoint: .top, endPoint: .bottom))
                .padding(2)
            Text(label)
                .font(RKFont.mono(resolvedFont, weight: .medium))
                .foregroundStyle(hot ? RKColor.domKeys : RKColor.textPrimary)
                .lineLimit(1)
        }
        .frame(width: width, height: height)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(hot ? RKColor.domKeys.opacity(0.6) : RKColor.border, lineWidth: 1)
        )
    }
}

/// 修饰键组合:各修饰符独立键帽用 `+` 串联 + base key(hot)+ 计数。
struct RKCombo: View {
    let modifiers: String       // 已排序的符号串,如 "⌘⇧"
    let baseKey: String
    var count: Int? = nil
    var keycapSize: CGFloat = 28
    var fontSize: CGFloat = 12
    var spacing: CGFloat = 6

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Array(modifiers.enumerated()), id: \.offset) { _, ch in
                RKKeycap(label: String(ch), width: keycapSize, height: keycapSize, fontSize: fontSize)
                Text("+").font(RKFont.mono(fontSize - 1)).foregroundStyle(RKColor.textTertiary)
            }
            RKKeycap(label: baseKey, hot: true, width: keycapSize, height: keycapSize, fontSize: fontSize)
            if let count {
                Text("×\(count.formatted(.number))")
                    .font(RKFont.mono(fontSize))
                    .foregroundStyle(RKColor.textTertiary)
                    .padding(.leading, 2)
            }
        }
    }
}

/// 状态灯:小圆点 + 标签。listening/paused 带微辉光。
struct RKStatusLamp: View {
    enum State {
        case listening, paused, denied, idle
        var color: Color {
            switch self {
            case .listening: return RKColor.stLive     // green
            case .paused:    return RKColor.stPaused   // yellow(双轨制:paused 不再用 peach)
            case .denied:    return RKColor.stError    // red
            case .idle:      return RKColor.stIdle     // gray
            }
        }
        var label: String {
            switch self {
            case .listening: return String(localized: "Listening")
            case .paused:    return String(localized: "Paused")
            case .denied:    return String(localized: "Denied")
            case .idle:      return String(localized: "Idle")
            }
        }
        var glows: Bool { self == .listening || self == .paused }
    }
    let state: State

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(state.color)
                .frame(width: 8, height: 8)
                .shadow(color: state.glows ? state.color.opacity(0.7) : .clear, radius: state.glows ? 4 : 0)
            Text(state.label)
                .font(.system(size: 12))
                .foregroundStyle(RKColor.textTertiary)
        }
    }
}

// MARK: - Bar sparkline (lightweight rects + grow-in)

/// 轻量条形 sparkline:HStack 细条,载入时从底部生长。条数少(≤30),用矩形比
/// SwiftUI Chart 轻得多(切 tab 不卡),又能做生长动画。
struct RKBarSparkline: View {
    @Environment(\.rkValueAnimation) private var updateAnimation
    let values: [Int]
    var xLabels: [String]? = nil
    var tint: Color = RKColor.amber
    var height: CGFloat = 32
    @SwiftUI.State private var grow = false
    @SwiftUI.State private var hover: Int? = nil
    @SwiftUI.State private var hoverPt: CGPoint = .zero

    private var gap: CGFloat { values.count > 40 ? 0.5 : 1 }

    var body: some View {
        let maxV = CGFloat(max(values.max() ?? 1, 1))
        GeometryReader { geo in
            let count = max(values.count, 1)
            let bw = (geo.size.width - gap * CGFloat(max(values.count - 1, 0))) / CGFloat(count)
            ZStack(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(values.indices, id: \.self) { i in
                        let frac = CGFloat(values[i]) / maxV
                        RoundedRectangle(cornerRadius: 1)
                            .fill(tint.opacity(0.7))
                            .brightness(hover == i ? 0.22 : 0)
                            .frame(height: max(grow ? height * frac : 0, values[i] > 0 ? 1 : 0))
                            .frame(maxWidth: .infinity, alignment: .bottom)
                    }
                }
                .animation(updateAnimation, value: values)   // 数据变 → 柱高升/降到新值(不收空)
                // values 为空时 hover 钳到 -1,h < count 挡不住负数 → indices.contains
                if let h = hover, values.indices.contains(h), values[h] > 0 {
                    rkReadoutLabel(values[h].formatted(.number),
                                   coord: (xLabels?.indices.contains(h) ?? false) ? xLabels?[h] : nil)
                        .position(x: min(max(hoverPt.x, 24), geo.size.width - 24),
                                  y: max(hoverPt.y - 15, 10))
                }
            }
            .frame(height: height, alignment: .bottom)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = min(max(Int(p.x / max(bw + gap, 1)), 0), values.count - 1); hoverPt = p
                case .ended: hover = nil
                }
            }
        }
        .frame(height: height)
        .onAppear { withAnimation(RKMotion.grow) { grow = true } }
    }
}

// MARK: - Segmented control (terminal style)

/// 终端风分段控件:base 底 + 1px 边 + 内含小段,选中段 elevated 底 + peach 字。
struct SegmentPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : RKMotion.press, value: configuration.isPressed)
    }
}

struct RKSegmented<T: Hashable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var plate
    @Binding var selection: T
    let options: [(value: T, label: String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { opt in
                let active = selection == opt.value
                Button {
                    selection = opt.value
                } label: {
                    Text(opt.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(active ? RKColor.domKeys : RKColor.textTertiary)
                        .transaction { $0.animation = nil } // Only the plate should travel.
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6).fill(RKColor.elevated)
                                    .matchedGeometryEffect(id: "selection", in: plate)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(SegmentPressStyle())
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : RKMotion.selection, value: selection)
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8).fill(RKColor.base)   // r-2
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8).strokeBorder(RKColor.border, lineWidth: 1)
        )
    }
}

// MARK: - Row hover chrome

/// hover/激活时的行底:elevated 底 + border 描边 + r-1 圆角。菜单栏 footer 按钮和控件行头共用。
struct RKRowHover: ViewModifier {
    let lit: Bool
    var radius: CGFloat = 4
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius).fill(lit ? RKColor.elevated : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(lit ? RKColor.border : Color.clear, lineWidth: 1))
    }
}
extension View {
    func rkRowHover(lit: Bool, radius: CGFloat = 4) -> some View { modifier(RKRowHover(lit: lit, radius: radius)) }
}

/// 二级面板/列表里选项的 hover 反馈:在元素既有底色上叠一层很淡的提亮(适配 amber / elevated / clear 各种底)。
struct OptionHoverStyle: ButtonStyle {
    var radius: CGFloat = 4
    func makeBody(configuration: Configuration) -> some View {
        OptionHoverBody(radius: radius, pressed: configuration.isPressed) { configuration.label.environment(\.rkIconPressed, configuration.isPressed) }
    }
}
private struct OptionHoverBody<V: View>: View {
    let radius: CGFloat
    let pressed: Bool
    @ViewBuilder var label: () -> V
    @State private var hover = false
    var body: some View {
        label()
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .fill(RKColor.textPrimary.opacity((hover || pressed) ? 0.09 : 0))
                    .allowsHitTesting(false)
            )
            .onHover { hover = $0 }
    }
}

// MARK: - Icon button (bordered, quiet)

/// 细边图标按钮(头部栏的日期箭头等)。整个 frame 是点击热区;hover 抬 elevated + peach。
struct RKIconButton: View {
    let systemImage: String
    var disabled: Bool = false
    let action: () -> Void
    @SwiftUI.State private var hovering = false

    var body: some View {
        Button(action: action) {
            RKIcon(name: systemImage, size: 12,
                   color: disabled ? RKColor.textTertiary : (hovering ? RKColor.domKeys : RKColor.textSecondary))
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 8)   // r-2
                        .fill(hovering && !disabled ? RKColor.elevated : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(hovering && !disabled ? RKColor.borderStrong : RKColor.border, lineWidth: 1)
                )
                .contentShape(Rectangle())   // 整块可点,不是只有 icon
        }
        .buttonStyle(RKIconPressStyle())
        .accessibilityLabel(Text(Image(systemName: systemImage)))
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { if !disabled { hovering = $0 } }
    }
}

// MARK: - Switch (terminal segmented OFF/ON)

/// 终端分段开关 `[ OFF │ ON ]` —— 直角 3px、mono 大写、细线分隔;激活侧填充,ON 为 peach
/// 带微辉光。无滑块。源真 comp-switch.html。
struct RKSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 0) {
                seg(String(localized: "OFF"), active: !isOn, on: false)
                Rectangle().fill(RKColor.border).frame(width: 1)
                seg(String(localized: "ON"), active: isOn, on: true)
            }
            .frame(height: 20)
            .background(RKColor.base)
            .clipShape(RoundedRectangle(cornerRadius: 8))   // r-2
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(RKColor.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func seg(_ text: String, active: Bool, on: Bool) -> some View {
        Text(text)
            .font(RKFont.mono(9, weight: on && active ? .bold : .regular))
            .tracking(0.8)
            .foregroundStyle(active ? (on ? RKColor.onAccent : RKColor.textPrimary) : RKColor.textTertiary)
            .shadow(color: (on && active) ? RKColor.amber.opacity(0.5) : .clear, radius: 3)
            .padding(.horizontal, 9)
            .frame(maxHeight: .infinity)
            .background(active ? (on ? RKColor.amber : RKColor.elevated) : Color.clear)
    }
}

// MARK: - Header bar (in-content, replaces the macOS toolbar)

/// 内容区头部栏:左侧 标题 + 副标题,右侧 trailing 控件(日期导航 / 暂停)。
/// 固定、不随内容滚动,底部一条细线。
struct RKHeaderBar<Center: View, Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var center: () -> Center
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ZStack {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(RKColor.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(RKColor.textTertiary)
                    }
                }
                Spacer(minLength: 8)
                trailing()
            }
            // center 用 ZStack 绝对居中 —— 严格屏幕居中,不被 title / 右侧 datepicker 的宽度推动。
            center()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(RKColor.base)
        .overlay(alignment: .bottom) {
            Rectangle().fill(RKColor.separator).frame(height: 1)
        }
    }
}

// MARK: - Metric grid (column count capped at card count)

private struct RKWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

extension View {
    /// 把自身宽度写进 binding。务必挂在「宽度等于可用宽度」的视图上(如 ScrollView 视口),
    /// 不要挂在会被内容缩窄的视图上,否则量到的是缩窄后的宽度。
    func rkMeasureWidth(into width: Binding<CGFloat>) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: RKWidthKey.self, value: g.size.width)
        })
        .onPreferenceChange(RKWidthKey.self) { width.wrappedValue = $0 }
    }
}

/// 给定列数的卡片网格(列数由调用方按可用宽度算好传入,见 `rkColumns`)。纯 `.flexible()`,
/// 卡片等分填满整行。
struct MetricGrid<Content: View>: View {
    let columns: Int
    var spacing: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top),
                           count: max(columns, 1)),
            alignment: .leading,
            spacing: spacing
        ) {
            content
        }
    }
}

/// 由可用宽度算列数:能放几列就几列,**封顶 `maxColumns`**(= 卡片张数,不开多余空列)。
func rkColumns(available: CGFloat, maxColumns: Int, minCardWidth: CGFloat = 180, spacing: CGFloat = 16) -> Int {
    guard available > 0 else { return maxColumns }   // 未测到宽度前先按满列(避免初帧塌成 1 列)
    return max(1, min(maxColumns, Int((available + spacing) / (minCardWidth + spacing))))
}

// MARK: - Chip (flat, square — not a pill)

/// 扁平方角小标签(非胶囊)。
struct RKChip: View {
    let text: String
    var tint: Color = RKColor.amber

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.medium))
            .tracking(0.8)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6)   // r-1
                    .fill(tint.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(tint.opacity(0.35), lineWidth: 1)
            )
    }
}
