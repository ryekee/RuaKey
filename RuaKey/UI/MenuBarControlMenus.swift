import SwiftUI

/// 菜单栏弹窗的「控件区」—— 点行后**页面内手风琴展开** RK 风格选项,单选项点选后自动收回。
/// 全套 token(无原生菜单 chrome);展开使弹窗纵向长高(不横向跳)。用户 2026-06-20 拍板:
/// dashboard 留弹窗 + 控件行点击下拉展开 + 点选收回 + 终端皮肤。
struct MenuBarControls: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Section: Hashable { case hud, sound, kpm }
    @State private var expanded: Section?

    var body: some View {
        VStack(spacing: 6) {
            row(.hud, icon: "rectangle.on.rectangle", label: String(localized: "HUD overlay"),
                value: hudValue, tint: app.hudVisible ? RKColor.amber : RKColor.textTertiary) { hudSection }
            row(.sound, icon: "speaker.wave.2.fill", label: String(localized: "Keyboard sound"),
                value: app.typingSoundEnabled ? packName : String(localized: "Off"),
                tint: app.typingSoundEnabled ? RKColor.amber : RKColor.textTertiary) { soundSection }
            row(.kpm, icon: "speedometer", label: String(localized: "KPM mode"),
                value: kpmName, tint: RKColor.textSecondary) { kpmSection }
            if app.permission == .granted {
                MBControlHeader(icon: app.isMonitoring ? "pause.circle" : "play.circle",
                                label: app.isMonitoring ? String(localized: "Pause capture") : String(localized: "Resume capture"),
                                value: app.listeningShortcutLabel,
                                tint: app.isMonitoring ? RKColor.textSecondary : RKColor.stLive,
                                isOpen: nil) {
                    collapse()
                    app.isMonitoring ? app.stop() : app.start()
                }
            }
        }
        .padding(.horizontal, MenuBarSpacing.groupInset).padding(.vertical, 10)
    }

    // MARK: - Row header + expand

    @ViewBuilder
    private func row<C: View>(_ section: Section, icon: String, label: String, value: String,
                              tint: Color,
                              @ViewBuilder content: () -> C) -> some View {
        let isOpen = expanded == section
        VStack(spacing: 0) {
            MBControlHeader(icon: icon, label: label, value: value,
                            tint: tint, isOpen: isOpen) {
                expanded = isOpen ? nil : section
            }
            .animation(reduceMotion ? nil : (isOpen ? RKMotion.disclosureOpen : RKMotion.disclosureClose), value: isOpen)

            DisclosureHeight(fraction: isOpen ? 1 : 0) {
                content().padding(.top, 5)
                    .opacity(isOpen ? 1 : 0)
                    .animation(reduceMotion ? nil : (isOpen ? RKMotion.disclosureReveal : RKMotion.disclosureHide),
                               value: isOpen)
            }
            .clipped()
            .contentShape(.interaction, Rectangle())
            .animation(reduceMotion ? nil : (isOpen ? RKMotion.disclosureOpen : RKMotion.disclosureClose), value: isOpen)
            .allowsHitTesting(isOpen)
            .accessibilityHidden(!isOpen)
            .disabled(!isOpen)
        }
    }

    private func collapse() { expanded = nil }

    /// 二级面板:最深的 well 底 + 顶部内阴影 → 「凹下去一层」的层级示意。
    private func panel<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 7).fill(RKColor.well)
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 12).allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(RKColor.separator, lineWidth: 1))
            )
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s).font(RKFont.mono(9.5)).tracking(1).foregroundStyle(RKColor.textTertiary)
    }

    // MARK: - HUD

    private var hudValue: String {
        guard app.hudVisible else { return String(localized: "Off") }
        switch app.hudLayout {
        case .strip: return String(localized: "Strip")
        case .column: return String(localized: "Column")
        case .mini: return String(localized: "Mini")
        }
    }

    private var hudSection: some View {
        @Bindable var app = app
        return panel {
            VStack(alignment: .leading, spacing: 11) {
                HStack { sectionLabel(String(localized: "SHOW OVERLAY")); Spacer(); RKSwitch(isOn: $app.hudVisible) }
                if app.hudVisible {
                    sectionLabel(String(localized: "STRIP · CORNER"))
                    hudStripGrid
                    sectionLabel(String(localized: "COLUMN · EDGE"))
                    hudColumnRow
                    hudMiniButton
                }
            }
        }
    }

    private var hudStripGrid: some View {
        let grid = AppState.HUDCorner.gridRows   // 共享布局,与 Settings ▸ HUD 同源
        return VStack(spacing: 5) {
            ForEach(grid.indices, id: \.self) { r in
                HStack(spacing: 5) {
                    ForEach(grid[r], id: \.rawValue) { pos in
                        let active = app.hudVisible && app.hudLayout == .strip && app.hudPosition == pos
                        Button {
                            app.hudLayout = .strip; app.hudPosition = pos; app.hudVisible = true; collapse()
                        } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(active ? RKColor.amber : RKColor.elevated)
                                .frame(height: 22).frame(maxWidth: .infinity)
                                .overlay(RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(active ? Color.clear : RKColor.border, lineWidth: 1))
                                .overlay(RKIcon(name: cornerSymbol(pos), size: 11,
                                                color: active ? RKColor.base : RKColor.textSecondary))
                                .contentShape(Rectangle())
                        }.buttonStyle(OptionHoverStyle(radius: 3))
                    }
                }
            }
        }
    }

    private func cornerSymbol(_ pos: AppState.HUDCorner) -> String {
        switch pos {
        case .topLeft:      return "arrow.up.left"
        case .topCenter:    return "arrow.up"
        case .topRight:     return "arrow.up.right"
        case .bottomLeft:   return "arrow.down.left"
        case .bottomCenter: return "arrow.down"
        case .bottomRight:  return "arrow.down.right"
        }
    }

    private var hudColumnRow: some View {
        HStack(spacing: 5) {
            ForEach(AppState.HUDSide.allCases) { side in
                hudPillButton(active: app.hudVisible && app.hudLayout == .column && app.hudColumnSide == side,
                              icon: side == .left ? "arrow.left.to.line" : "arrow.right.to.line",
                              title: side == .left ? String(localized: "Left") : String(localized: "Right")) {
                    app.hudLayout = .column; app.hudColumnSide = side; app.hudVisible = true; collapse()
                }
            }
        }
    }

    private var hudMiniButton: some View {
        hudPillButton(active: app.hudVisible && app.hudLayout == .mini, icon: "capsule", title: String(localized: "Mini · KPM only")) {
            app.hudLayout = .mini; app.hudVisible = true; collapse()
        }
    }

    private func hudPillButton(active: Bool, icon: String, title: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 6) {
                RKIcon(name: icon, size: 12, color: active ? RKColor.base : RKColor.textSecondary)
                Text(title).font(.system(size: 12)).foregroundStyle(active ? RKColor.base : RKColor.textSecondary)
            }
            .frame(maxWidth: .infinity).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 4).fill(active ? RKColor.amber : RKColor.elevated))
            .contentShape(Rectangle())
        }.buttonStyle(OptionHoverStyle(radius: 4))
    }

    // MARK: - Sound

    private var packName: String {
        TypingSoundPlayer.packs.first { $0.id == app.typingSoundPack }?.name ?? app.typingSoundPack
    }

    private var soundSection: some View {
        @Bindable var app = app
        return panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack { sectionLabel(String(localized: "ENABLE")); Spacer(); RKSwitch(isOn: $app.typingSoundEnabled) }
                if app.typingSoundEnabled {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            sectionLabel(String(localized: "PACK"))
                            Spacer()
                            SoundPreviewButton()
                        }
                        ScrollView {
                            VStack(spacing: 2) {
                                ForEach(TypingSoundPlayer.packs, id: \.id) { packRow($0) }
                            }
                        }
                        // 定高(不是 maxHeight):ScrollView 在按内容定高的面板里无固有高度,
                        // maxHeight 会被放任收成 0(列表看不见)。给死高度才稳定显示 + 内部滚动。
                        // 88(约 4 行)压低 Sound 展开后的整窗高度,减小撞屏底裁切 Quit 的概率。
                        .frame(height: 88)
                        .modifier(PackScrollEdges())
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        sectionLabel(String(localized: "VOLUME"))
                        RKSlider(index: Binding(
                            get: { Int((app.typingSoundVolume * 10).rounded()) },
                            set: { app.typingSoundVolume = Double($0) / 10.0 }),
                            count: 10, label: { "\($0 * 10)%" })
                    }
                    HStack {
                        Text("Mute modifier keys").font(.system(size: 12)).foregroundStyle(RKColor.textSecondary)
                        Spacer()
                        RKSwitch(isOn: $app.typingSoundMuteModifiers)
                    }
                }
            }
        }
    }

    /// 选音包不收回(声音段是多控件面板),仅显式试听时播放。
    private func packRow(_ pack: (id: String, name: String)) -> some View {
        let active = app.typingSoundPack == pack.id
        return Button {
            app.typingSoundPack = pack.id
        } label: {
            HStack(spacing: 8) {
                RKIcon(name: active ? "checkmark.circle.fill" : "circle", size: 12,
                       color: active ? RKColor.amber : RKColor.textTertiary)
                Text(pack.name).font(.system(size: 12)).foregroundStyle(active ? RKColor.textPrimary : RKColor.textSecondary).lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(active ? RKColor.elevated : Color.clear))
            .contentShape(Rectangle())
        }.buttonStyle(OptionHoverStyle(radius: 4))
    }

    // MARK: - KPM

    private var kpmName: String {
        switch app.kpmMode {
        case .all: return String(localized: "All")
        case .noMods: return String(localized: "Active")
        case .onScreen: return String(localized: "Effective")
        }
    }

    private var kpmSection: some View {
        let opts: [(mode: KPMMode, title: String, desc: String)] = [
            (.all, String(localized: "All"), String(localized: "every key")),
            (.noMods, String(localized: "Active"), String(localized: "no modifiers")),
            (.onScreen, String(localized: "Effective"), String(localized: "on-screen chars")),
        ]
        return panel {
            VStack(spacing: 2) {
                ForEach(opts, id: \.mode) { opt in
                    Button { app.kpmMode = opt.mode; collapse() } label: {
                        HStack(spacing: 8) {
                            RKIcon(name: app.kpmMode == opt.mode ? "largecircle.fill.circle" : "circle", size: 13,
                                   color: app.kpmMode == opt.mode ? RKColor.amber : RKColor.textTertiary)
                            Text(opt.title).font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
                            Spacer(minLength: 6)
                            Text(opt.desc).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                        }
                        .padding(.vertical, 6).padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }.buttonStyle(OptionHoverStyle(radius: 4))
                }
            }
        }
    }

}

/// 一级控件行头:套 footer 同款 hover 样式(hover 或展开时 elevated 底 + 描边 + r-1 圆角)。
private struct MBControlHeader: View {
    let icon: String
    let label: String
    let value: String
    let tint: Color
    let isOpen: Bool?
    let onTap: () -> Void
    @State private var hover = false

    var body: some View {
        let lit = hover || isOpen == true
        Button(action: onTap) {
            HStack(spacing: MenuBarSpacing.gap) {
                RKIcon(name: icon, size: 13, color: tint).frame(width: MenuBarSpacing.iconWidth)
                Text(label).font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
                Spacer(minLength: 8)
                if !value.isEmpty { Text(value).font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary).lineLimit(1) }
                if let isOpen {
                    RKIcon(name: "chevron.down", size: 9, color: RKColor.textTertiary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
            }
            .padding(.horizontal, MenuBarSpacing.rowInset).padding(.vertical, 7)
            .rkRowHover(lit: lit)
            .contentShape(Rectangle())
        }
        .buttonStyle(RKIconPressStyle())
        .onHover { hover = $0 }
    }
}

// Keep the content at its natural height as the panel makes room for it.
struct DisclosureHeight: Layout {
    var fraction: CGFloat
    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * fraction)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: nil))
    }
}

private struct PackScrollEdges: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var upper: CGFloat = 0
    @State private var lower: CGFloat = 0

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: EdgeStrength.self) { geometry in
            let visible = geometry.visibleRect
            guard geometry.contentSize.height > geometry.containerSize.height + 1 else {
                return EdgeStrength(top: 0, bottom: 0)
            }
            return EdgeStrength(top: visible.minY, bottom: geometry.contentSize.height - visible.maxY)
        } action: { _, edges in
            // Reveal the boundary row immediately, even if a spring was in flight.
            withAnimation(reduceMotion || edges.top == 0 ? nil : RKMotion.scrollEdge) { upper = edges.top }
            withAnimation(reduceMotion || edges.bottom == 0 ? nil : RKMotion.scrollEdge) { lower = edges.bottom }
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(1 - upper), .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 12)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(1 - lower)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 12)
            }
        }
    }

    struct EdgeStrength: Equatable {
        var top: CGFloat
        var bottom: CGFloat
        init(top: CGFloat, bottom: CGFloat) {
            self.top = top <= 1 ? 0 : min(1, top / 46)
            self.bottom = bottom <= 1 ? 0 : min(1, bottom / 46)
        }
    }
}
