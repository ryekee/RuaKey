import SwiftUI

struct CommandPaletteView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openSettings) private var openSettings
    @State private var query: String = ""
    @State private var highlightedID: PaletteCommand.ID?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            // Click-outside dismiss layer
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                TextField("Type a command: Dashboard, Pause, Export…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .foregroundStyle(RKColor.textPrimary)
                    .tint(RKColor.amber)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .focused($fieldFocused)
                    .onKeyPress(.escape) {
                        close()
                        return .handled
                    }
                    .onKeyPress(.return) {
                        runHighlighted()
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        move(by: 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        move(by: -1)
                        return .handled
                    }
                    .onSubmit { runHighlighted() }
                Rectangle().fill(RKColor.separator).frame(height: 1)
                resultsList
            }
            .frame(width: 480)
            .frame(maxHeight: 380)
            .background(RKColor.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(RKColor.borderStrong, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
            .padding(.top, 80)
        }
        .onAppear {
            fieldFocused = true
            highlightedID = filteredCommands.first?.id
        }
        .onChange(of: query) { _, _ in
            highlightedID = filteredCommands.first?.id
        }
    }

    // MARK: - Results

    @ViewBuilder
    private var resultsList: some View {
        let results = filteredCommands
        if results.isEmpty {
            Text(query.isEmpty ? "// type to search" : "// no matches")
                .font(RKFont.mono(12))
                .foregroundStyle(RKColor.textTertiary)
                .frame(maxWidth: .infinity, minHeight: 80)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results) { cmd in
                            Button { run(cmd) } label: {
                                row(cmd, isHighlighted: cmd.id == highlightedID)
                            }
                            .buttonStyle(RKIconPressStyle())
                            .id(cmd.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: highlightedID) { _, new in
                    if let id = new { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func row(_ cmd: PaletteCommand, isHighlighted: Bool) -> some View {
        let fg = isHighlighted ? RKColor.onAccent : (cmd.destructive ? RKColor.err : RKColor.textPrimary)
        return HStack(spacing: 10) {
            RKIcon(name: cmd.systemImage, size: 14,
                   color: isHighlighted ? RKColor.onAccent : RKColor.textTertiary)
                .frame(width: 18)
            Text(cmd.title).font(.system(size: 13)).foregroundStyle(fg)
            Spacer()
            if let hint = cmd.hint {
                Text(hint.uppercased())
                    .font(RKFont.mono(9)).tracking(0.6)
                    .foregroundStyle(isHighlighted ? RKColor.onAccent.opacity(0.7) : RKColor.textTertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(isHighlighted ? RKColor.amber : Color.clear)
        .onHover { hovering in
            if hovering { highlightedID = cmd.id }
        }
    }

    // MARK: - Command catalog

    private var commands: [PaletteCommand] {
        var list: [PaletteCommand] = [
            .init(id: "nav.dashboard", title: String(localized: "Go to Dashboard"), systemImage: "chart.bar.fill",      hint: String(localized: "Stats"), action: .navigate("dashboard")),
            .init(id: "nav.records", title: String(localized: "Records"), systemImage: "trophy", hint: String(localized: "Stats"), action: .navigate("records")),
            .init(id: "nav.heatmap",   title: String(localized: "Go to Heatmap"),   systemImage: "app.background.dotted", hint: String(localized: "Stats"), action: .navigate("heatmap")),
            .init(id: "nav.fingerprint", title: String(localized: "Go to Fingerprint"), systemImage: "hand.raised.fingers.spread", hint: String(localized: "Stats"), action: .navigate("fingerprint")),
            .init(id: "nav.rhythm", title: String(localized: "Go to Rhythm"), systemImage: "cup.and.heat.waves", hint: String(localized: "Stats"), action: .navigate("rhythm")),
            .init(id: "nav.balance", title: String(localized: "Go to Balance"), systemImage: "circle.lefthalf.filled.inverse", hint: String(localized: "Stats"), action: .navigate("balance")),
            .init(id: "nav.mouse",     title: String(localized: "Go to Mouse"),     systemImage: "cursorarrow.click",   hint: String(localized: "Stats"), action: .navigate("mouse")),
            .init(id: "nav.apps",      title: String(localized: "Go to Apps"),      systemImage: "app.badge",           hint: String(localized: "Stats"), action: .navigate("apps")),
            .init(id: "nav.sources",   title: String(localized: "Go to Keyboards"), systemImage: "keyboard",            hint: String(localized: "Stats"), action: .navigate("sources")),
            .init(id: "nav.settings",  title: String(localized: "Go to Settings"),  systemImage: "gearshape",           hint: String(localized: "Stats"), action: .openSettings(.general)),
            .init(id: "hud.toggle",    title: app.hudVisible ? String(localized: "Hide floating HUD") : String(localized: "Show floating HUD"),
                  systemImage: "rectangle.on.rectangle", hint: String(localized: "Overlay"), action: .toggleHUD),
        ]
        let page = MainView(rawValue: app.mainSelection) ?? .dashboard
        if app.timeReady {
            if page != .records && (page.rangeChoices.isEmpty || app.viewRange != .all) && !app.isViewingToday {
                list.append(.init(id: "date.today", title: String(localized: "Jump to today"),
                                  systemImage: "calendar.badge.clock", hint: String(localized: "Date"), action: .jumpToToday))
            }
            for (range, label) in page.rangeChoices where range != app.viewRange {
                list.append(.init(id: "range." + range.rawValue, title: label, systemImage: "calendar",
                                  hint: String(localized: "Range"), action: .setRange(range)))
            }
            if app.lifetimeTotal > 0 && !app.erasingStats && !app.exportingStats {
                list.append(.init(id: "data.export", title: String(localized: "Export keyboard statistics"),
                                  systemImage: "square.and.arrow.up", hint: String(localized: "Data"), action: .export))
            }
        }
        if app.permission == .granted {
            list.append(.init(
                id: "monitor.toggle",
                title: app.isMonitoring ? String(localized: "Pause capture") : String(localized: "Resume capture"),
                systemImage: app.isMonitoring ? "pause.circle" : "play.circle",
                hint: String(localized: "Capture"),
                action: .toggleCapture
            ))
        }
        list.append(.init(
            id: "data.erase",
            title: String(localized: "Erase all data…"),
            systemImage: "trash",
            hint: String(localized: "Data"),
            action: .openSettings(.privacy),
            destructive: true
        ))
        return list
    }

    private var filteredCommands: [PaletteCommand] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return commands }
        return commands.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.id.localizedCaseInsensitiveContains(trimmed)
                || ($0.hint?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    // MARK: - Actions

    private func runHighlighted() {
        guard let id = highlightedID,
              let cmd = filteredCommands.first(where: { $0.id == id })
        else { return }
        run(cmd)
    }

    private func run(_ cmd: PaletteCommand) {
        switch cmd.action {
        case .navigate(let view):
            app.mainSelection = view
        case .openSettings(let settingsTab):
            app.settingsTab = settingsTab
            openSettings()
        case .jumpToToday:
            app.goToToday()
        case .setRange(let r):
            app.viewRange = r
        case .export:
            app.requestStatsExport = true
            app.settingsTab = .privacy
            openSettings()
        case .toggleHUD:
            app.hudVisible.toggle()
        case .toggleCapture:
            app.isMonitoring ? app.stop() : app.start()
        }
        close()
    }

    private func move(by delta: Int) {
        let results = filteredCommands
        guard !results.isEmpty else { return }
        let currentIdx = results.firstIndex(where: { $0.id == highlightedID }) ?? -1
        let next = max(0, min(results.count - 1, currentIdx + delta))
        highlightedID = results[next].id
    }

    private func close() {
        app.paletteVisible = false
    }
}

// MARK: - Command model

private struct PaletteCommand: Identifiable {
    enum Action {
        case navigate(String)
        case openSettings(SettingsTab)
        case jumpToToday
        case setRange(ViewRange)
        case export
        case toggleHUD
        case toggleCapture
    }
    let id: String
    let title: String
    let systemImage: String
    let hint: String?
    let action: Action
    var destructive: Bool = false
}
