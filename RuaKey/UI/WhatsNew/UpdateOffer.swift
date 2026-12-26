import SwiftUI
import Sparkle

struct UpdateOffer: View {
    let installed: String
    let available: String
    let notes: String
    let choose: (SPUUserUpdateChoice) -> Void

    private var lines: [String] {
        notes.split(whereSeparator: \.isNewline).map {
            String($0).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "•")))
        }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let url = Bundle.main.url(forResource: "UpdateKeyboard", withExtension: "png"),
               let keyboard = NSImage(contentsOf: url) {
                Image(nsImage: keyboard)
                    .resizable().scaledToFill().frame(width: 464, height: 132).clipped()
                    .overlay(LinearGradient(colors: [.clear, RKColor.base], startPoint: .init(x: 0.5, y: 0.72), endPoint: .bottom))
                    .accessibilityHidden(true)
            } else { Color.clear.frame(height: 24) }
            Text("RuaKey update available", tableName: "Update")
                .font(.title2.bold()).foregroundStyle(RKColor.textPrimary)
            HStack(spacing: 9) {
                Text(verbatim: installed).foregroundStyle(RKColor.textSecondary)
                Image(systemName: "arrow.right").foregroundStyle(RKColor.textTertiary)
                Text(verbatim: available).foregroundStyle(RKColor.domKeys)
            }
            .font(RKFont.mono(RKFont.RKType.m1, weight: .semibold)).padding(.top, 8)
            .padding(.bottom, 22)
            if !lines.isEmpty {
                Divider()
                ViewThatFits(in: .vertical) {
                    changes.fixedSize(horizontal: false, vertical: true)
                    ScrollView { changes }
                }.frame(maxHeight: 240)
            }
            Divider()
            HStack(spacing: 12) {
                Button(action: { choose(.skip) }) { Text("Skip", tableName: "Update") }
                    .buttonStyle(OfferButtonStyle(.quiet))
                Spacer()
                Button(action: { choose(.dismiss) }) { Text("Later", tableName: "Update") }
                    .buttonStyle(OfferButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button(action: { choose(.install) }) { Text("Update", tableName: "Update") }
                    .buttonStyle(OfferButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 24).padding(.vertical, 18)
        }
        .frame(width: 464).fixedSize(horizontal: true, vertical: true)
        .background(RKColor.base).preferredColorScheme(.dark)
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What’s New", tableName: "Update")
                .font(.headline).foregroundStyle(RKColor.textPrimary)
            ForEach(lines.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(verbatim: "•").foregroundStyle(RKColor.domKeys)
                    Text(verbatim: lines[index]).foregroundStyle(RKColor.textSecondary)
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: RKFont.RKType.b1))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 26).padding(.vertical, 20)
    }
}

private struct OfferButtonStyle: ButtonStyle {
    enum Role { case quiet, secondary, primary }
    let role: Role
    init(_ role: Role) { self.role = role }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: RKFont.RKType.b1, weight: .medium))
            .foregroundStyle(role == .primary ? RKColor.well : role == .quiet ? RKColor.textSecondary : RKColor.textPrimary)
            .frame(minWidth: role == .quiet ? 0 : 80, minHeight: 34)
            .padding(.horizontal, 6)
            .background(role == .primary ? RKColor.domKeys : role == .quiet ? Color.clear : RKColor.elevated,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
