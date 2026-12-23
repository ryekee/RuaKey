import SwiftUI

/// Settings 独立窗口根视图：左侧扁平 sidebar（tab 切换）+ 右侧 detail，跟主窗口同一套交互。
/// 不用 native 偏好工具栏（会引入 native chrome，违背「整屏连贯走 token 层」铁律）。
struct SettingsWindowView: View {
    @Environment(AppState.self) private var app

    /// 当前 tab 存在 AppState（命令面板/深链可预设并切到指定 tab）。
    private var tab: SettingsTab { app.settingsTab }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 150)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(RKColor.base)
        }
        .frame(width: 720, height: 620)
        .background(RKColor.base)
        .tint(RKColor.amber)
        .preferredColorScheme(.dark)
        .focusEffectDisabled()
    }

    // 左侧 sidebar —— 跟主窗口 navRow 同款（图标 + 标签，选中 amber + elevated 底），右缘一条分隔线。
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("SETTINGS")
                .font(.system(size: 11, weight: .semibold)).tracking(1.2)
                .foregroundStyle(RKColor.textSecondary)
                .padding(.horizontal, 8).padding(.bottom, 10)
            ForEach(SettingsTab.allCases) { navRow($0) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RKColor.base)
        .overlay(alignment: .trailing) { Rectangle().fill(RKColor.separator).frame(width: 1) }
    }

    private func navRow(_ t: SettingsTab) -> some View {
        let active = tab == t
        return Button { app.settingsTab = t } label: {
            HStack(spacing: 9) {
                RKIcon(name: t.icon, size: 15, color: active ? RKColor.amber : RKColor.textSecondary)
                    .frame(width: 18)
                Text(t.label)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(active ? RKColor.amber : RKColor.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .rkSidebarRow(active: active)
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .general: GeneralSettingsTab()
        case .kpm:     KPMSettingsTab()
        case .hud:     HUDSettingsTab()
        case .typingBuddy: TypingBuddySettingsTab()
        case .sound:   SoundSettingsTab()
        case .identity: SettingsIdentityTab()
        case .privacy: PrivacyDataSettingsTab()
        case .about:   AboutSettingsTab()
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, kpm, hud, typingBuddy, sound, identity, privacy, about
    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return String(localized: "General")
        case .kpm:     return "KPM"
        case .hud:     return String(localized: "HUD")
        case .typingBuddy: return String(localized: "Buddy")
        case .sound:   return String(localized: "Sound")
        case .identity:return String(localized: "Identity")
        case .privacy: return String(localized: "Privacy")
        case .about:   return String(localized: "About")
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .kpm:     return "speedometer"
        case .hud:     return "rectangle.on.rectangle"
        case .typingBuddy: return "pawprint"
        case .sound:   return "speaker.wave.2.fill"
        case .identity:return "rectangle.3.group"
        case .privacy: return "lock.shield"
        case .about:   return "info.circle"
        }
    }
}
