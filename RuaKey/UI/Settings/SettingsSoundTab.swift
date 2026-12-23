import SwiftUI

struct SoundKeyboardRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case identity(String)
        case raw(String)
        case orphan(String)
    }

    let token: String
    let displayName: String
    let memberCount: Int?
    let connected: Bool
    let transport: String
    let selected: Bool
    let kind: Kind

    var id: String { token }
}

/// 按键音设置页。作用域偏好保存 raw deviceKey 或 `identity:<id>` 逻辑 token；
/// AppState 推给 HID monitor 前统一展开成 raw deviceKey。
struct SoundSettingsTab: View {
    @Environment(AppState.self) private var app
    @State private var soundScopeError: String?

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 24) {
            settingsGroup(String(localized: "Typing sound")) {
                settingsRow(String(localized: "Enable"), last: !app.typingSoundEnabled) {
                    settingsToggle($app.typingSoundEnabled)
                }
                if app.typingSoundEnabled {
                    settingsRow(String(localized: "Pack")) {
                        SoundPreviewButton()
                        Picker("", selection: $app.typingSoundPack) {
                            ForEach(TypingSoundPlayer.packs, id: \.id) { Text($0.name).tag($0.id) }
                        }
                        .labelsHidden().frame(width: 150)
                    }
                    settingsRow(String(localized: "Volume")) {
                        RKSlider(index: Binding(
                            get: { Int((app.typingSoundVolume * 10).rounded()) },
                            set: { app.typingSoundVolume = Double($0) / 10.0 }),
                            count: 10, label: { String(localized: "\($0 * 10)%") })
                    }
                    settingsRow(String(localized: "Mute modifier keys"), last: true) {
                        settingsToggle($app.typingSoundMuteModifiers)
                    }
                }
            }

            if app.typingSoundEnabled {
                VStack(alignment: .leading, spacing: 8) {
                    settingsGroup(String(localized: "Per-keyboard")) {
                        settingsRow(String(localized: "Apply to")) {
                            RKSegmented(selection: $app.typingSoundScope,
                                        options: [(.only, String(localized: "Only these")), (.except, String(localized: "All except"))])
                        }
                        keyboardList
                    }
                    if let soundScopeError {
                        Text(soundScopeError)
                            .font(RKFont.mono(11))
                            .foregroundStyle(RKColor.stError)
                            .padding(.leading, 4)
                    }
                    if app.typingSoundScopedDevices.isEmpty && app.typingSoundScope == .only {
                        Text("// no keyboards selected. sound won't play")
                            .font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary).padding(.leading, 4)
                    }
                }
            }
        }
    }

    /// Identity 永远只占一行；它的 raw members 不会再作为独立行或 orphan 重复出现。
    /// 未分配设备来自持久快照并合并当前 live 设备，因此断开的历史键盘仍可管理。
    static func makeRows(
        snapshot: KeyboardIdentitySnapshot,
        liveDevices: [HIDDeviceInfo],
        scopedTokens: Set<String>
    ) -> [SoundKeyboardRow] {
        let keyboardDevices = liveDevices.filter { $0.kind == .keyboard }
        var liveByKey: [String: HIDDeviceInfo] = [:]
        for device in keyboardDevices { liveByKey[device.id] = device }

        let identities = snapshot.identitiesByID.values.sorted {
            let order = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let validMemberKeys = Set(identities.flatMap {
            snapshot.memberKeysByIdentityID[$0.id] ?? []
        })

        var rows: [SoundKeyboardRow] = identities.map { identity in
            let members = snapshot.memberKeysByIdentityID[identity.id] ?? []
            let liveMembers = members.compactMap { liveByKey[$0] }
            let transports = Set(members.compactMap { key in
                liveByKey[key]?.transport.nonEmpty ?? snapshot.devicesByKey[key]?.transport.nonEmpty
            }.map { $0.lowercased() })
            return SoundKeyboardRow(
                token: "identity:\(identity.id)",
                displayName: identity.displayName,
                memberCount: members.count,
                connected: liveMembers.contains(where: \.connected),
                transport: transports.count == 1 ? (transports.first ?? "") : (transports.isEmpty ? "" : "multiple"),
                selected: scopedTokens.contains("identity:\(identity.id)"),
                kind: .identity(identity.id)
            )
        }

        let rawKeys = Set(snapshot.devicesByKey.keys).union(keyboardDevices.map(\.id))
            .subtracting(validMemberKeys)
        let rawRows = rawKeys.map { key -> SoundKeyboardRow in
            let live = liveByKey[key]
            let metadata = snapshot.devicesByKey[key]
            return SoundKeyboardRow(
                token: key,
                displayName: live?.displayName ?? metadata?.displayName ?? key,
                memberCount: nil,
                connected: live?.connected == true,
                transport: live?.transport ?? metadata?.transport ?? "",
                selected: scopedTokens.contains(key),
                kind: .raw(key)
            )
        }.sorted {
            if $0.connected != $1.connected { return $0.connected && !$1.connected }
            let leftDate = snapshot.devicesByKey[$0.token]?.lastSeenAt ?? .distantPast
            let rightDate = snapshot.devicesByKey[$1.token]?.lastSeenAt ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            let order = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            return order == .orderedSame ? $0.token < $1.token : order == .orderedAscending
        }
        rows.append(contentsOf: rawRows)

        let validIdentityTokens = Set(identities.map { "identity:\($0.id)" })
        let knownTokens = validIdentityTokens.union(rawKeys).union(validMemberKeys)
        rows.append(contentsOf: scopedTokens.subtracting(knownTokens).sorted().map { token in
            SoundKeyboardRow(
                token: token,
                displayName: String(localized: "Disconnected keyboard"),
                memberCount: nil,
                connected: false,
                transport: "",
                selected: true,
                kind: .orphan(token)
            )
        })
        return rows
    }

    @ViewBuilder private var keyboardList: some View {
        let rows = Self.makeRows(
            snapshot: app.keyboardIdentitySnapshot,
            liveDevices: app.devices,
            scopedTokens: app.typingSoundScopedDevices
        )
        if rows.isEmpty {
            settingsRow(String(localized: "Keyboards"), last: true) {
                Text("// none detected yet").font(RKFont.mono(11)).foregroundStyle(RKColor.textTertiary)
            }
        } else {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                keyboardRow(row, last: index == rows.count - 1)
            }
        }
    }

    private func keyboardRow(_ row: SoundKeyboardRow, last: Bool) -> some View {
        let plays = app.typingSoundScope == .only ? row.selected : !row.selected
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.displayName)
                        .font(.system(size: 13))
                        .foregroundStyle(RKColor.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.displayName)
                    Text(rowSubtitle(row))
                        .font(.system(size: 11))
                        .foregroundStyle(RKColor.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) {
                    Text(String(localized: plays ? "plays" : "silent"))
                        .font(RKFont.mono(10))
                        .foregroundStyle(plays ? RKColor.domKeys : RKColor.textTertiary)
                    Button { toggle(row) } label: {
                        RKIcon(name: row.selected ? "checkmark.circle.fill" : "circle", size: 16,
                               color: row.selected ? RKColor.domKeys : RKColor.textTertiary)
                    }
                    .buttonStyle(RKIconPressStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            if !last { Rectangle().fill(RKColor.separator).frame(height: 1) }
        }
    }

    private func rowSubtitle(_ row: SoundKeyboardRow) -> String {
        if let memberCount = row.memberCount {
            let count = memberCount == 1
                ? String(localized: "1 member")
                : String(format: String(localized: "%lld members"), Int64(memberCount))
            let connection = row.connected ? String(localized: "Connected") : String(localized: "Disconnected")
            return "\(String(localized: "Keyboard Identity")) · \(count) · \(connection)"
        }
        if case .orphan = row.kind {
            return String(localized: "Saved preference · tap to remove")
        }
        if !row.connected { return String(localized: "Disconnected") }
        return TransportIcon.label(row.transport, deviceName: row.displayName)
    }

    private func toggle(_ row: SoundKeyboardRow) {
        do {
            try Self.commitToggle(row: row, store: app.keyboardIdentityStore) {
                app.typingSoundScopedDevices = $0
            }
            soundScopeError = nil
        } catch {
            soundScopeError = String(localized: "Sound scope could not be saved. Try again.")
        }
    }

    /// Store 返回完整且已序列化提交的 token 集合后，才允许 UI/AppState 显示成功状态。
    static func commitToggle(
        row: SoundKeyboardRow,
        store: KeyboardIdentityStore,
        apply: (Set<String>) -> Void
    ) throws {
        let tokens: Set<String>
        switch row.kind {
        case let .identity(identityID):
            tokens = try store.setIdentitySoundSelected(id: identityID, selected: !row.selected)
        case let .raw(token), let .orphan(token):
            tokens = try store.setSoundTokenSelected(token, selected: !row.selected)
        }
        apply(tokens)
    }

}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

struct SoundPreviewButton: View {
    var body: some View {
        Button { TypingSoundPlayer.shared.preview() } label: {
            HStack(spacing: 4) {
                RKIcon(name: "play.fill", size: 10, color: RKColor.amber)
                Text("Preview sound").font(.system(size: 11)).foregroundStyle(RKColor.amber)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(RKIconPressStyle())
    }
}
