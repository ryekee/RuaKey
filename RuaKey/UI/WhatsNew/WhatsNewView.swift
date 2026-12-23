import SwiftUI

/// What's New 面板内容 —— 全 token 层。段标题走 catalog（LocalizedStringKey），
/// bullet 正文走 JSON 四语（`language` 挑选）。
struct WhatsNewView: View {
    let sections: [(kind: String, lines: [WhatsNewLine])]
    let fromVersion: String?          // 手动入口/首段时为 nil（只显当前版本）
    let toVersion: String
    let language: String              // appLanguage
    let onOK: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(sections, id: \.kind) { section in
                        sectionBlock(kind: section.kind, lines: section.lines)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26)
                .padding(.vertical, 20)
            }
            footer
        }
        .frame(width: 440, height: 560)
        .background(RKColor.base)
        .onExitCommand(perform: onOK)   // Esc 关
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 72, height: 72)
            versionPill
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 34)
        .padding(.bottom, 16)
    }

    private var versionPill: some View {
        HStack(spacing: 8) {
            if let from = fromVersion {
                Text(verbatim: from).foregroundStyle(RKColor.textSecondary)
                RKIcon(name: "arrow.right", size: 10, color: RKColor.textTertiary)
            }
            Text(verbatim: toVersion).foregroundStyle(RKColor.achGold)
            Text(verbatim: "🎉")
        }
        .font(RKFont.mono(14))
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Capsule().fill(RKColor.well))
        .overlay(Capsule().strokeBorder(RKColor.border, lineWidth: 1))
    }

    private func sectionBlock(kind: String, lines: [WhatsNewLine]) -> some View {
        let meta = Self.meta(for: kind)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RKIcon(name: meta.icon, size: 18, color: RKColor.domKeys)
                Text(meta.title)
                    .font(RKFont.display(18)).textCase(.uppercase)
                    .foregroundStyle(RKColor.textPrimary)
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top, spacing: 10) {
                    Text(verbatim: "•").foregroundStyle(RKColor.domKeys)
                    Text(verbatim: line.text(for: language))
                        .foregroundStyle(RKColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 13))
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(RKColor.separator).frame(height: 1)
            Button(action: onOK) {
                Text("OK")
                    .font(RKFont.mono(13, weight: .medium))
                    .foregroundStyle(RKColor.base)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(RKColor.domKeys))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)   // Return 关
            .padding(16)
        }
    }

    /// kind → 段标题（catalog key = 英文）+ 图标。未知 kind 兜底。
    static func meta(for kind: String) -> (title: LocalizedStringKey, icon: String) {
        switch kind {
        case "new":      return ("New Features", "emoji.sparkles")
        case "improved": return ("Improvements", "emoji.bolt")
        case "fixed":    return ("Fixes", "emoji.ladybug")
        default:         return (LocalizedStringKey(kind), "circle")
        }
    }
}
