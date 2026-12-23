import SwiftUI

enum KeyboardIdentityAssignmentDecision: Equatable {
    case noOp
    case assign
    case confirm([KeyboardIdentityDeviceRow])
}

struct KeyboardIdentityAssignmentPrompt: Equatable {
    let incoming: KeyboardIdentityDeviceRow
    let conflicts: [KeyboardIdentityDeviceRow]

    var incomingLine: String { Self.deviceLine(incoming) }
    var visibleConflictLines: [String] { conflicts.prefix(3).map(Self.deviceLine) }
    var remainingConflictCount: Int { max(0, conflicts.count - 3) }

    private static func deviceLine(_ row: KeyboardIdentityDeviceRow) -> String {
        "\(row.device.displayName) (VID \(hex(row.device.vendorID)), PID \(hex(row.device.productID)))"
    }

    private static func hex(_ value: Int) -> String {
        String(format: "0x%04X", value)
    }
}

enum KeyboardIdentitySummaryValue: Equatable {
    case unavailable
    case value(Int)
    case multiple
}

struct KeyboardIdentitySummaryMetadata: Equatable {
    let vendorID: KeyboardIdentitySummaryValue
    let productID: KeyboardIdentitySummaryValue
    let locationID: KeyboardIdentitySummaryValue

    init(identity: KeyboardIdentitySectionRow) {
        vendorID = Self.value(identity.vendorID, isMultiple: identity.hasMultipleVendorIDs)
        productID = Self.value(identity.productID, isMultiple: identity.hasMultipleProductIDs)
        locationID = Self.value(identity.locationID, isMultiple: identity.hasMultipleLocationIDs)
    }

    private static func value(_ value: Int?, isMultiple: Bool) -> KeyboardIdentitySummaryValue {
        if isMultiple { return .multiple }
        return value.map(KeyboardIdentitySummaryValue.value) ?? .unavailable
    }
}

enum KeyboardIdentitySettingsActions {
    static func assignmentDecision(
        incoming: KeyboardIdentityDeviceRow,
        targetIdentityID: String,
        targetMembers: [KeyboardIdentityDeviceRow]
    ) -> KeyboardIdentityAssignmentDecision {
        guard incoming.identityID != targetIdentityID else { return .noOp }
        let conflicts = KeyboardIdentityPresentation.conflicts(
            incoming: incoming,
            targetMembers: targetMembers
        )
        return conflicts.isEmpty ? .assign : .confirm(conflicts)
    }
}

private struct PendingIdentityAssignment: Identifiable {
    let id = UUID()
    let incoming: KeyboardIdentityDeviceRow
    let targetIdentityID: String
    let conflicts: [KeyboardIdentityDeviceRow]
}

private enum SettingsIdentityErrorRecovery {
    case retryLoad
    case reload
}

private struct SettingsIdentityErrorState {
    let message: String
    let recovery: SettingsIdentityErrorRecovery
}

private struct PendingIdentityDeletion: Identifiable {
    let id = UUID()
    let identityID: String
    let displayName: String
    let memberCount: Int
}

private enum IdentityEditorMode {
    case merge
    case create(assigning: String)
    case rename(identityID: String)
}

private struct IdentityEditorState: Identifiable {
    let id = UUID()
    let mode: IdentityEditorMode
    var name: String
    var keys: Set<String> = []
}

struct SettingsIdentityTab: View {
    @Environment(AppState.self) private var app
    @State private var sortKey: KeyboardIdentitySortKey = .lastConnected
    @State private var direction: KeyboardIdentitySortDirection = .descending
    @State private var expandedDeviceIDs: Set<String> = []
    @State private var expandedIdentityIDs: Set<String> = []
    @State private var pendingAssignment: PendingIdentityAssignment?
    @State private var pendingDelete: PendingIdentityDeletion?
    @State private var editor: IdentityEditorState?
    @State private var errorState: SettingsIdentityErrorState?
    @State private var isLoading = true
    @State private var isSubmitting = false

    private var presentation: KeyboardIdentityPresentation {
        KeyboardIdentityPresentation.make(
            snapshot: app.keyboardIdentitySnapshot,
            lifetimeTotals: app.rawKeyboardLifetimeTotals,
            connectedDeviceKeys: Set(app.devices.filter(\.connected).map(\.id)),
            sortKey: sortKey,
            direction: direction
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            let rows = presentation
            if let errorState { errorBanner(errorState) }
            if isLoading {
                loadingState
            } else {
                if rows.hasSortableRows { header }
                if rows.individualKeyboards.count >= 2 {
                    settingsLinkRow(String(localized: "Merge keyboards"), icon: "rectangle.3.group",
                                    hint: "chevron.right", last: true) {
                        let suggested = rows.suggestedMerge
                        editor = IdentityEditorState(mode: .merge, name: suggested.first?.device.displayName ?? "",
                                                     keys: Set(suggested.map(\.id)))
                    }
                    .disabled(isSubmitting)
                    .rkFlatPanel(padding: 0)
                }
                if !rows.identities.isEmpty {
                    identitiesSection.help("Treat multiple physical devices as one keyboard without changing raw history.")
                }
                if !rows.individualKeyboards.isEmpty || rows.identities.isEmpty { keyboardsSection }
            }
        }
        .task { await loadIdentities() }
        .sheet(item: $editor) { _ in editorSheet }
        .alert(
            String(localized: "Merge different keyboards?"),
            isPresented: Binding(
                get: { pendingAssignment != nil },
                set: { if !$0 { pendingAssignment = nil } }
            )
        ) {
            Button(String(localized: "Cancel"), role: .cancel) { pendingAssignment = nil }
            Button(String(localized: "Merge"), role: .destructive) {
                guard let pending = pendingAssignment else { return }
                pendingAssignment = nil
                submit(String(localized: "Assign keyboard")) {
                    try await app.assignKeyboard(
                        deviceKey: pending.incoming.id,
                        to: pending.targetIdentityID
                    )
                }
            }
        } message: {
            Text(assignmentWarning)
        }
        .confirmationDialog(
            pendingDelete.map {
                String(format: String(localized: "Delete \"%@\"?"), $0.displayName)
            } ?? String(localized: "Delete Identity"),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete Identity"), role: .destructive) {
                guard let pending = pendingDelete else { return }
                pendingDelete = nil
                deleteIdentity(id: pending.identityID)
            }
            Button(String(localized: "Cancel"), role: .cancel) { pendingDelete = nil }
        } message: {
            Text(deleteWarning)
        }
    }

    private var header: some View {
        settingsGroup(String(localized: "Keyboard Identity")) {
            settingsRow(String(localized: "Sort by"), last: true) {
                HStack(spacing: 8) {
                    Menu {
                        Picker(String(localized: "Sort by"), selection: $sortKey) {
                            ForEach(KeyboardIdentitySortKey.allCases) { key in
                                Text(sortLabel(key)).tag(key)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        menuLabel(sortLabel(sortKey))
                    }
                    .menuStyle(.button)
                    .buttonStyle(RKIconPressStyle())
                    .menuIndicator(.hidden)
                    RKSegmented(selection: $direction, options: [
                        (.ascending, String(localized: "Ascending")),
                        (.descending, String(localized: "Descending"))
                    ])
                    RKIconButton(systemImage: "arrow.clockwise") {
                        Task { await loadIdentities() }
                    }
                    .accessibilityLabel(String(localized: "Reload"))
                    .help(String(localized: "Reload"))
                }
                .disabled(isLoading || isSubmitting)
            }
        }
    }

    // Keep both menu labels in SwiftUI so AppKit doesn't extract the raw icon.
    private func menuLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(RKColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            RKIcon(name: "chevron.up.chevron.down", size: 12, color: RKColor.textSecondary)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(RKColor.elevated))
        .contentShape(Rectangle())
    }

    private var loadingState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("// \(String(localized: "loading keyboard identities"))")
                .font(RKFont.mono(RKFont.RKType.m2))
                .foregroundStyle(RKColor.textTertiary)
            ForEach(0..<3, id: \.self) { index in
                RoundedRectangle(cornerRadius: 2)
                    .fill(index == 0 ? RKColor.elevated : RKColor.panel)
                    .frame(height: index == 0 ? 42 : 66)
            }
        }
        .rkPanel()
        .accessibilityLabel(String(localized: "Loading keyboard identities"))
    }

    private var identitiesSection: some View {
        settingsGroup(String(localized: "Identities")) {
            if presentation.identities.isEmpty {
                emptyRow(String(localized: "// no keyboard identities yet"))
            } else {
                ForEach(Array(presentation.identities.enumerated()), id: \.element.id) { index, identity in
                    identityRow(identity)
                    if index != presentation.identities.count - 1 {
                        Rectangle().fill(RKColor.separator).frame(height: 1)
                    }
                }
            }
        }
    }

    private var keyboardsSection: some View {
        settingsGroup(String(localized: "Individual Keyboards")) {
            if presentation.individualKeyboards.isEmpty {
                emptyRow(String(localized: "Connect a keyboard to get started."))
            } else {
                ForEach(Array(presentation.individualKeyboards.enumerated()), id: \.element.id) { index, row in
                    deviceRow(row, nested: false)
                    if index != presentation.individualKeyboards.count - 1 {
                        Rectangle().fill(RKColor.separator).frame(height: 1)
                    }
                }
            }
        }
    }

    private func identityRow(_ identity: KeyboardIdentitySectionRow) -> some View {
        let expanded = expandedIdentityIDs.contains(identity.id)
        let summaryMetadata = KeyboardIdentitySummaryMetadata(identity: identity)
        return VStack(spacing: 0) {
            Button {
                guard !identity.members.isEmpty else { return }
                if expanded {
                    expandedIdentityIDs.remove(identity.id)
                } else {
                    expandedIdentityIDs.insert(identity.id)
                }
            } label: {
                HStack(spacing: 10) {
                    RKIcon(
                        name: identity.members.isEmpty
                            ? "minus"
                            : (expanded ? "chevron.down" : "chevron.right"),
                        size: 10,
                        color: identity.members.isEmpty ? RKColor.textTertiary : RKColor.domKeys
                    )
                    .frame(width: 16, height: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(identity.displayName)
                            .font(.system(size: 13))
                            .foregroundStyle(RKColor.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(identity.displayName)
                        Text(identitySummary(identity))
                            .font(.system(size: 11))
                            .foregroundStyle(RKColor.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        if expanded || [.vendorID, .productID, .locationID].contains(sortKey) {
                            HStack(spacing: 12) {
                                identityMetadata(String(localized: "VID"), summaryValue(summaryMetadata.vendorID, width: 4))
                                identityMetadata(String(localized: "PID"), summaryValue(summaryMetadata.productID, width: 4))
                                identityMetadata(String(localized: "Location ID"), summaryValue(summaryMetadata.locationID, width: 8))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 16)
                .padding(.trailing, 84) // 16 inset + two 24 pt actions + two 10 pt gaps
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(RKIconPressStyle())
            .disabled(isSubmitting || identity.members.isEmpty)
            .overlay(alignment: .trailing) {
                HStack(spacing: 10) {
                    Button {
                        editor = IdentityEditorState(
                            mode: .rename(identityID: identity.id),
                            name: identity.displayName
                        )
                    } label: {
                        RKIcon(name: "pencil", size: 11, color: RKColor.textSecondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RKIconPressStyle())
                    .disabled(isSubmitting)
                    .help(String(localized: "Rename Identity"))

                    Button {
                        requestDelete(identity)
                    } label: {
                        RKIcon(name: "trash", size: 11, color: RKColor.stError)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RKIconPressStyle())
                    .disabled(isSubmitting)
                    .help(String(localized: "Delete Identity"))
                }
                .padding(.trailing, 16)
            }

            if expanded {
                Rectangle().fill(RKColor.separator).frame(height: 1)
                ForEach(Array(identity.members.enumerated()), id: \.element.id) { index, member in
                    deviceRow(member, nested: true)
                    if index != identity.members.count - 1 {
                        Rectangle().fill(RKColor.separator).frame(height: 1).padding(.leading, 32)
                    }
                }
            }
        }
        .opacity(isSubmitting ? 0.55 : 1)
    }

    private func deviceSortValue(_ row: KeyboardIdentityDeviceRow) -> String {
        switch sortKey {
        case .lastConnected: return dateText(row.device.lastSeenAt)
        case .totalKeystrokes:
            return String(format: String(localized: "%@ keystrokes"), row.lifetimeKeystrokes.formatted(.number))
        case .vendorID: return sortLabel(sortKey) + " " + hex(row.device.vendorID, width: 4)
        case .productID: return sortLabel(sortKey) + " " + hex(row.device.productID, width: 4)
        case .locationID: return sortLabel(sortKey) + " " + optionalHex(row.device.locationID, width: 8)
        }
    }

    private func deviceRow(_ row: KeyboardIdentityDeviceRow, nested: Bool) -> some View {
        let expanded = expandedDeviceIDs.contains(row.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    if expanded {
                        expandedDeviceIDs.remove(row.id)
                    } else {
                        expandedDeviceIDs.insert(row.id)
                    }
                } label: {
                    HStack(spacing: 10) {
                        RKIcon(name: expanded ? "chevron.down" : "chevron.right",
                               size: 11, color: RKColor.textTertiary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.device.displayName)
                                .font(.system(size: 13))
                                .foregroundStyle(RKColor.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(row.device.displayName)
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(row.isConnected ? RKColor.stLive : RKColor.stIdle)
                                    .frame(width: 6, height: 6)
                                Text(row.isConnected ? String(localized: "Connected") : String(localized: "Disconnected"))
                                Text(verbatim: "·")
                                Text(deviceSortValue(row))
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(RKColor.textTertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RKIconPressStyle())
                assignmentMenu(for: row)
                    .frame(maxWidth: 180, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if expanded {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        metadata(String(localized: "VID"), hex(row.device.vendorID, width: 4))
                        metadata(String(localized: "PID"), hex(row.device.productID, width: 4))
                        metadata(String(localized: "Location ID"), optionalHex(row.device.locationID, width: 8))
                    }
                    GridRow {
                        metadata(String(localized: "Serial"), row.device.serialNumber ?? String(localized: "Unknown"))
                        metadata(String(localized: "Last Connected"), dateText(row.device.lastSeenAt))
                        metadata(String(localized: "Total Keystrokes"), row.lifetimeKeystrokes.formatted(.number))
                    }
                }
                .padding(.leading, 26)
            }
        }
        .padding(.leading, nested ? 42 : 16)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
        .background(nested ? RKColor.well.opacity(0.34) : Color.clear)
        .opacity(isSubmitting ? 0.55 : 1)
    }

    private func metadata(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .font(.system(size: RKFont.RKType.l1, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(RKColor.textTertiary)
            Text(value)
                .font(RKFont.mono(RKFont.RKType.m2))
                .foregroundStyle(RKColor.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func identityMetadata(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: RKFont.RKType.l1, weight: .semibold))
                .foregroundStyle(RKColor.textTertiary)
            Text(value)
                .font(RKFont.mono(RKFont.RKType.m3))
                .foregroundStyle(value == String(localized: "Multiple") ? RKColor.domKeys : RKColor.textSecondary)
                .lineLimit(1)
        }
    }

    private func assignmentMenu(for row: KeyboardIdentityDeviceRow) -> some View {
        let sortedIdentities = app.keyboardIdentitySnapshot.identitiesByID.values.sorted {
            let order = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let currentName = row.identityID.flatMap {
            app.keyboardIdentitySnapshot.identitiesByID[$0]?.displayName
        } ?? String(localized: "As Detected")

        return Menu {
            Button(String(localized: "As Detected")) { selectIdentity(nil, for: row) }
            ForEach(sortedIdentities, id: \.id) { identity in
                Button {
                    selectIdentity(identity.id, for: row)
                } label: {
                    Text(identity.displayName)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 220, alignment: .leading)
                }
                .help(identity.displayName)
            }
            Divider()
            Button(String(localized: "Create Identity...")) {
                editor = IdentityEditorState(mode: .create(assigning: row.id), name: row.device.displayName)
            }
        } label: {
            menuLabel(currentName)
        }
        .menuStyle(.button)
        .buttonStyle(RKIconPressStyle())
        .menuIndicator(.hidden)
        .disabled(isSubmitting)
        .accessibilityLabel(String(localized: "Assign to"))
        .help(currentName)
    }

    private func emptyRow(_ message: String) -> some View {
        Text(message)
            .font(RKFont.mono(RKFont.RKType.m2))
            .foregroundStyle(RKColor.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
    }

    private func errorBanner(_ error: SettingsIdentityErrorState) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RKIcon(name: "exclamationmark.triangle.fill", size: 12, color: RKColor.stError)
            Text(error.message)
                .font(.system(size: RKFont.RKType.l1))
                .foregroundStyle(RKColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(error.recovery == .retryLoad
                   ? String(localized: "Retry")
                   : String(localized: "Reload")) {
                Task { await loadIdentities() }
            }
            .buttonStyle(.plain)
            .font(.system(size: RKFont.RKType.l1, weight: .semibold))
            .foregroundStyle(RKColor.domKeys)
            .disabled(isLoading || isSubmitting)
        }
        .rkPanel(padding: 12)
    }

    private var mergeSelection: some View {
        let rows = presentation.individualKeyboards
        let selected = rows.filter { editor?.keys.contains($0.id) == true }
        let conflict = selected.contains { incoming in
            !KeyboardIdentityPresentation.conflicts(incoming: incoming, targetMembers: selected).isEmpty
        }
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        Toggle(isOn: Binding(get: { editor?.keys.contains(row.id) == true }, set: { checked in
                            if checked {
                                if editor?.name.isEmpty == true { editor?.name = row.device.displayName }
                                editor?.keys.insert(row.id)
                            } else { editor?.keys.remove(row.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.device.displayName).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: [row.device.transport, optionalHex(row.device.locationID, width: 8),
                                                row.lifetimeKeystrokes.formatted(.number), dateText(row.device.lastSeenAt)]
                                    .joined(separator: " · "))
                                    .font(.caption).foregroundStyle(RKColor.textSecondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(CGFloat(rows.count) * 48, 222))
            if conflict {
                Text("These keyboards have different vendor and product IDs.")
                    .font(.caption).foregroundStyle(RKColor.stPaused)
            }
        }
        .disabled(isSubmitting)
    }

    private var editorSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editorTitle)
                .font(RKFont.display(RKFont.RKType.d3))
                .foregroundStyle(RKColor.domKeys)
            if case .merge = editor?.mode { mergeSelection }
            TextField(
                String(localized: "Identity name"),
                text: Binding(
                    get: { editor?.name ?? "" },
                    set: { editor?.name = $0 }
                )
            )
            .textFieldStyle(.plain)
            .lineLimit(1)
            .font(.system(size: RKFont.RKType.b2))
            .foregroundStyle(RKColor.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(RKColor.well)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(RKColor.border))
            )
            if let errorState {
                Text(errorState.message)
                    .font(.system(size: RKFont.RKType.l1))
                    .foregroundStyle(RKColor.stError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel")) {
                    editor = nil
                    errorState = nil
                }
                .keyboardShortcut(.cancelAction)
                Button(editorActionTitle) { submitEditor() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(editorNameIsInvalid || isSubmitting)
            }
        }
        .padding(20)
        .frame(width: 410)
        .background(RKColor.popover)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isSubmitting)
    }

    private var editorTitle: String {
        guard let editor else { return String(localized: "Keyboard Identity") }
        switch editor.mode {
        case .merge: return String(localized: "Merge keyboards")
        case .create: return String(localized: "Create Identity")
        case .rename: return String(localized: "Rename Identity")
        }
    }

    private var editorActionTitle: String {
        guard let editor else { return String(localized: "Save") }
        switch editor.mode {
        case .merge: return String(localized: "Merge")
        case .create: return String(localized: "Create")
        case .rename: return String(localized: "Rename")
        }
    }

    private var editorNameIsInvalid: Bool {
        guard let name = editor?.name.trimmingCharacters(in: .whitespacesAndNewlines) else { return true }
        if let editor, case .merge = editor.mode {
            let eligible = Set(presentation.individualKeyboards.map(\.id))
            if editor.keys.count < 2 || !editor.keys.isSubset(of: eligible) { return true }
        }
        return name.isEmpty || name.count > 80
    }

    private var assignmentWarning: String {
        guard let pendingAssignment,
              let target = app.keyboardIdentitySnapshot.identitiesByID[pendingAssignment.targetIdentityID]
        else { return "" }
        let prompt = KeyboardIdentityAssignmentPrompt(
            incoming: pendingAssignment.incoming,
            conflicts: pendingAssignment.conflicts
        )
        var lines = [String(
            format: String(localized: "This keyboard has a different VID and PID from keyboards already in \"%@\". Merge anyway?"),
            target.displayName
        )]
        lines += [
            "\(String(localized: "Keyboard being added")): \(prompt.incomingLine)",
            "\(String(localized: "Conflicts with")):"
        ]
        lines += prompt.visibleConflictLines
        if prompt.remainingConflictCount > 0 {
            lines.append(String(
                format: String(localized: "and %lld more"),
                Int64(prompt.remainingConflictCount)
            ))
        }
        return lines.joined(separator: "\n")
    }

    private var deleteWarning: String {
        guard let pendingDelete else { return "" }
        if pendingDelete.memberCount == 1 {
            return String(localized: "This keyboard will return to As Detected. No statistics will be deleted.")
        }
        return String(
            format: String(localized: "%lld keyboards will return to As Detected. No statistics will be deleted."),
            Int64(pendingDelete.memberCount)
        )
    }

    private func loadIdentities() async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await app.reloadKeyboardIdentities()
            errorState = nil
        } catch {
            errorState = SettingsIdentityErrorState(
                message: operationError(error, operation: String(localized: "Load Identity")),
                recovery: .retryLoad
            )
        }
    }

    private func selectIdentity(_ targetIdentityID: String?, for row: KeyboardIdentityDeviceRow) {
        guard let targetIdentityID else {
            guard row.identityID != nil else { return }
            submit(String(localized: "Remove assignment")) {
                try await app.unassignKeyboard(deviceKey: row.id)
            }
            return
        }
        guard let target = presentation.identities.first(where: { $0.id == targetIdentityID }) else { return }
        switch KeyboardIdentitySettingsActions.assignmentDecision(
            incoming: row,
            targetIdentityID: targetIdentityID,
            targetMembers: target.members
        ) {
        case .noOp:
            return
        case .assign:
            submit(String(localized: "Assign keyboard")) {
                try await app.assignKeyboard(deviceKey: row.id, to: targetIdentityID)
            }
        case let .confirm(conflicts):
            pendingAssignment = PendingIdentityAssignment(
                incoming: row,
                targetIdentityID: targetIdentityID,
                conflicts: conflicts
            )
        }
    }

    private func submitEditor() {
        guard let currentEditor = editor else { return }
        let operation: String
        switch currentEditor.mode {
        case .merge: operation = String(localized: "Merge keyboards")
        case .create: operation = String(localized: "Create Identity")
        case .rename: operation = String(localized: "Rename Identity")
        }
        isSubmitting = true
        errorState = nil
        Task { @MainActor in
            do {
                switch currentEditor.mode {
                case .merge:
                    let id = try await app.mergeKeyboards(name: currentEditor.name, keys: currentEditor.keys)
                    expandedIdentityIDs.insert(id)
                case let .create(deviceKey):
                    try await app.createKeyboardIdentity(
                        name: currentEditor.name,
                        assigning: deviceKey
                    )
                case let .rename(identityID):
                    try await app.renameKeyboardIdentity(id: identityID, name: currentEditor.name)
                }
                editor = nil
            } catch {
                if error is KeyboardIdentityMutationError {
                    editor = nil
                }
                errorState = SettingsIdentityErrorState(
                    message: operationError(error, operation: operation),
                    recovery: .reload
                )
            }
            isSubmitting = false
        }
    }

    private func requestDelete(_ identity: KeyboardIdentitySectionRow) {
        guard !identity.members.isEmpty else {
            deleteIdentity(id: identity.id)
            return
        }
        pendingDelete = PendingIdentityDeletion(
            identityID: identity.id,
            displayName: identity.displayName,
            memberCount: identity.members.count
        )
    }

    private func deleteIdentity(id: String) {
        submit(String(localized: "Delete Identity")) {
            try await app.deleteKeyboardIdentity(id: id)
        }
    }

    private func submit(_ operation: String, action: @escaping @MainActor () async throws -> Void) {
        isSubmitting = true
        errorState = nil
        Task { @MainActor in
            do { try await action() }
            catch {
                errorState = SettingsIdentityErrorState(
                    message: operationError(error, operation: operation),
                    recovery: .reload
                )
            }
            isSubmitting = false
        }
    }

    private func operationError(_ error: Error, operation: String) -> String {
        let reason: String
        if error is KeyboardIdentityMutationError {
            reason = String(localized: "Changes were saved, but the keyboard list could not be reloaded. Reload to verify.")
        } else {
            switch error as? KeyboardIdentityStoreError {
            case .emptyName: reason = String(localized: "Identity name can't be empty.")
            case .nameTooLong: reason = String(localized: "Identity names can contain up to 80 characters.")
            case .duplicateName: reason = String(localized: "An Identity with this name already exists.")
            case .identityNotFound: reason = String(localized: "The Identity no longer exists. Reload and try again.")
            case .deviceNotFound: reason = String(localized: "The keyboard no longer exists. Reconnect it and try again.")
            case .saveFailed: reason = String(localized: "Changes could not be saved. Try again.")
            case nil: reason = error.localizedDescription
            }
        }
        return "\(operation): \(reason)"
    }

    private func identitySummary(_ identity: KeyboardIdentitySectionRow) -> String {
        let members = identity.members.count == 1
            ? String(localized: "1 member")
            : String(format: String(localized: "%lld members"), Int64(identity.members.count))
        let total = String(
            format: String(localized: "%@ keystrokes"),
            identity.totalKeystrokes.formatted(.number)
        )
        let last = String(
            format: String(localized: "last %@"),
            dateText(identity.lastConnected)
        )
        return "\(members)  ·  \(total)  ·  \(last)"
    }

    private func sortLabel(_ key: KeyboardIdentitySortKey) -> String {
        switch key {
        case .lastConnected: return String(localized: "Last Connected")
        case .totalKeystrokes: return String(localized: "Total Keystrokes")
        case .vendorID: return String(localized: "VID")
        case .productID: return String(localized: "PID")
        case .locationID: return String(localized: "Location ID")
        }
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return String(localized: "Never") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func hex(_ value: Int, width: Int) -> String {
        String(format: "0x%0*X", width, value)
    }

    private func optionalHex(_ value: Int?, width: Int) -> String {
        value.map { hex($0, width: width) } ?? String(localized: "Unknown")
    }

    private func summaryValue(_ value: KeyboardIdentitySummaryValue, width: Int) -> String {
        switch value {
        case .unavailable: return String(localized: "Unknown")
        case let .value(value): return hex(value, width: width)
        case .multiple: return String(localized: "Multiple")
        }
    }
}
