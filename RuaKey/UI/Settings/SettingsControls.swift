import SwiftUI

/// Settings 各 tab 共享的排版控件（从原 MainSettingsView 抽出，命名加 settings 前缀避免歧义）。

@ViewBuilder
func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold)).tracking(1.2)
            .foregroundStyle(RKColor.textSecondary).padding(.leading, 4)
        VStack(spacing: 0) { content() }.rkPanel(padding: 0)
    }
}

@ViewBuilder
func settingsRow<Trailing: View>(_ label: String, sub: String? = nil, last: Bool = false,
                                 @ViewBuilder trailing: () -> Trailing) -> some View {
    VStack(spacing: 0) {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
                if let sub {
                    Text(sub).font(.system(size: 11)).foregroundStyle(RKColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        if !last { Rectangle().fill(RKColor.separator).frame(height: 1) }
    }
}

func settingsToggle(_ binding: Binding<Bool>) -> some View { RKSwitch(isOn: binding) }

struct OverlayAutoHideSlider: View {
    @Binding var seconds: Int

    var body: some View {
        RKSlider(index: Binding(
            get: { seconds <= 0 ? 0 : min(13, max(1, seconds - 2)) },
            set: { seconds = $0 == 0 ? 0 : $0 + 2 }
        ), count: 13, label: { $0 == 0 ? String(localized: "Never") : String(localized: "\($0 + 2)s") })
    }
}

struct SettingsScreenPositionPicker: View {
    @Binding var selection: AppState.HUDCorner

    var body: some View {
        let rows = AppState.HUDCorner.gridRows
        VStack(spacing: 3) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: 3) {
                    ForEach(rows[index], id: \.rawValue) { position in
                        Button { selection = position } label: {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(selection == position ? RKColor.amber : RKColor.elevated)
                                .frame(width: 18, height: 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(label(for: position))
                        .accessibilityAddTraits(selection == position ? .isSelected : [])
                    }
                }
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 4).fill(RKColor.base))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(RKColor.border, lineWidth: 1))
    }

    private func label(for position: AppState.HUDCorner) -> LocalizedStringKey {
        switch position {
        case .topLeft: return "Top left"
        case .topCenter: return "Top center"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomCenter: return "Bottom center"
        case .bottomRight: return "Bottom right"
        }
    }
}

/// 整行可点的动作行(macOS 系统设置惯例:行即按钮,不放小按钮 → 没有宽度不齐的问题)。
/// 左 = 图标 + 标题(+副文),右 = 可选值 + 跳转提示;悬停整行高亮。
/// `hint`:离开 app 的跳转(系统设置/Finder/网页)用 `"arrow.up.forward"`,应用内(弹窗/面板)用
/// `"chevron.right"`,传 nil 不画(如破坏性动作)。`destructive` 红字红图标(Erase 这类)。
func settingsLinkRow(_ label: String, sub: String? = nil, icon: String? = nil,
                     value: String? = nil, hint: String? = "arrow.up.forward",
                     destructive: Bool = false, last: Bool = false,
                     action: @escaping () -> Void) -> some View {
    SettingsLinkRow(label: label, sub: sub, icon: icon, value: value, hint: hint,
                    destructive: destructive, last: last, action: action)
}

private struct SettingsLinkRow: View {
    let label: String
    let sub: String?
    let icon: String?
    let value: String?
    let hint: String?
    let destructive: Bool
    let last: Bool
    let action: () -> Void
    @State private var hovering = false

    private var tint: Color { destructive ? RKColor.stError : RKColor.textPrimary }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(alignment: .center, spacing: 12) {
                    if let icon {
                        RKIcon(name: icon, size: 12, color: destructive ? RKColor.stError : RKColor.textSecondary)
                            .frame(width: 16)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label).font(.system(size: 13)).foregroundStyle(tint)
                        if let sub {
                            Text(sub).font(.system(size: 11)).foregroundStyle(RKColor.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 12)
                    if let value {
                        Text(value).font(.system(size: 12)).foregroundStyle(RKColor.textTertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    if let hint {
                        RKIcon(name: hint, size: 10, color: RKColor.textTertiary)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .contentShape(Rectangle())
                .background(hovering ? RKColor.panelHover : Color.clear)
            }
            .buttonStyle(RKIconPressStyle())
            .onHover { hovering = $0 }
            if !last { Rectangle().fill(RKColor.separator).frame(height: 1) }
        }
    }
}

/// Settings 用的细 slider —— 离散 index `0...count`，贴 token 风格（琥珀细轨 + 小滑块 + 右侧读数），
/// 不用原生 `Slider`（避免 native chrome）。`label` 把 index 映射成读数文案（如 `Off` / `8s`）。
struct RKSlider: View {
    @Binding var index: Int
    let count: Int                    // 最大 index（最小 0）
    let label: (Int) -> String
    var trackWidth: CGFloat = 150

    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let inset: CGFloat = 7                       // 滑块半径,两端留出 → 刻度与滑块对齐
                let usable = max(1, w - inset * 2)
                let frac = count > 0 ? CGFloat(min(max(index, 0), count)) / CGFloat(count) : 0
                let cx = inset + frac * usable
                ZStack(alignment: .leading) {
                    Capsule().fill(RKColor.elevated).frame(height: 3)
                    Capsule().fill(RKColor.amber).frame(width: cx, height: 3)
                    // 档位刻度 —— 每一步一根小竖线(轨道下方),配合拖动吸附,做出 macOS 系统设置 slider 的「档位感」。
                    ForEach(0...max(count, 0), id: \.self) { i in
                        RoundedRectangle(cornerRadius: 0.5)
                            .fill(RKColor.textTertiary.opacity(0.55))
                            .frame(width: 1, height: 5)
                            .position(x: inset + (count > 0 ? CGFloat(i) / CGFloat(count) : 0) * usable,
                                      y: h / 2 + 7)
                    }
                    Circle().fill(RKColor.amber)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().strokeBorder(RKColor.base, lineWidth: 2))
                        .position(x: cx, y: h / 2)
                }
                .frame(height: h)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    guard count > 0, usable > 0 else { return }
                    let f = min(max(0, (v.location.x - inset) / usable), 1)
                    let i = Int((f * CGFloat(count)).rounded())   // 吸附到最近档
                    if i != index { index = i }
                })
            }
            .frame(width: trackWidth, height: 22)
            Text(label(index))
                .font(RKFont.mono(11)).foregroundStyle(RKColor.textSecondary)
                .frame(width: 44, alignment: .trailing)
                .contentTransition(.numericText())
        }
        .animation(.easeOut(duration: 0.12), value: index)
    }
}

extension Bundle {
    var shortVersion: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "—" }
    /// CFBundleVersion（project.yml 的 CURRENT_PROJECT_VERSION）。
    var buildNumber: String { infoDictionary?["CFBundleVersion"] as? String ?? "—" }
}
