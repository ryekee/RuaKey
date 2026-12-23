import SwiftUI

struct KPMSettingsTab: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 20) {
            settingsGroup(String(localized: "Counting mode")) {
                settingsRow(String(localized: "Mode"), last: true) {
                    RKSegmented(selection: $app.kpmMode, options: [
                        (.all, String(localized: "All")), (.noMods, String(localized: "Active")), (.onScreen, String(localized: "Effective")),
                    ])
                    .help(kpmModeDesc)
                    .accessibilityHint(kpmModeDesc)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("KEYS COUNTED")
                    .font(.system(size: 11, weight: .semibold)).tracking(1.2)
                    .foregroundStyle(RKColor.textSecondary).padding(.leading, 4)
                ScrollView(.horizontal) {
                    KPMCoverageKeyboard(mode: app.kpmMode).padding(12)
                }
                .rkPanel(padding: 0)
                HStack(spacing: 16) {
                    legend(RKColor.domKeys.opacity(0.92), String(localized: "counted"))
                    legend(RKColor.noData, String(localized: "ignored"))
                    Spacer()
                    Group {
                        if app.kpmMode == .all {
                            Text("Counts every key, not just the ones shown")
                        } else {
                            Text("\(countedCount) keys counted")
                        }
                    }
                    .font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var kpmModeDesc: String {
        switch app.kpmMode {
        case .all:      return String(localized: "All · counts every keystroke.")
        case .noMods:   return String(localized: "Active · skips modifier keys (⌘ ⌃ ⌥ ⇧).")
        case .onScreen: return String(localized: "Effective · only keys that put text on screen: letters, digits, space, return.")
        }
    }

    private var countedCount: Int {
        KBLayouts.macbook.clusters.flatMap(\.keys).filter {
            app.kpmMode.counts(usagePage: $0.page, usage: $0.usage)
        }.count
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 12, height: 12)
            Text(t).font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
        }
    }
}

/// KPM 口径可视化：渲染 Mac 布局，按当前 KPMMode 把「计入」的键染琥珀、其余染冷灰。
/// 复用 KeyboardBoardView 几何（单一布局真源）。
struct KPMCoverageKeyboard: View {
    let mode: KPMMode

    private static let radius: CGFloat = 5

    var body: some View {
        KeyboardBoardView(layout: KBLayouts.macbook) { k in cell(k) }
    }

    private func counted(_ k: KBKey) -> Bool {
        mode.counts(usagePage: k.page, usage: k.usage)
    }

    @ViewBuilder
    private func cell(_ k: KBKey) -> some View {
        let on = counted(k)
        ZStack {
            Rectangle().fill(on ? RKColor.domKeys.opacity(0.92) : RKColor.noData)
            LinearGradient(stops: [
                .init(color: .white.opacity(0.05), location: 0),
                .init(color: .clear, location: 0.12),
                .init(color: .clear, location: 0.78),
                .init(color: .black.opacity(0.26), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            Text(k.label)
                .font(RKFont.mono(k.label.count > 1 ? 8 : 9.5, weight: .medium))
                .foregroundStyle(on ? RKColor.onAccent : RKColor.textTertiary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius))
        .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(.black.opacity(0.42), lineWidth: 1))
        .shadow(color: on ? RKColor.domKeys.opacity(0.32) : .clear, radius: on ? 3 : 0)
        .help("\(k.resolvedHelp) · \(on ? String(localized: "counted") : String(localized: "not counted"))")
    }
}
