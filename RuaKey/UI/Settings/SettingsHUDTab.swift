import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct HUDSettingsTab: View {
    @Environment(AppState.self) private var app
    @State private var diagnosticExportError: String?

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 24) {
            settingsGroup(String(localized: "Overlay")) {
                settingsRow(String(localized: "Live HUD overlay"), last: !app.hudVisible) {
                    settingsToggle($app.hudVisible)
                }
                if app.hudVisible {
                    settingsRow(String(localized: "Layout")) {
                        RKSegmented(selection: $app.hudLayout,
                                    options: [(.strip, String(localized: "Strip")), (.column, String(localized: "Column")), (.mini, String(localized: "Mini"))])
                    }
                    settingsRow(String(localized: "HUD position")) {
                        if app.hudLayout == .column {
                            hudSidePicker($app.hudColumnSide)
                        } else {
                            SettingsScreenPositionPicker(selection: $app.hudPosition)
                        }
                    }
                    settingsRow(String(localized: "HUD auto-hide")) {
                        OverlayAutoHideSlider(seconds: $app.hudAutoHideSeconds)
                    }
                    settingsRow(String(localized: "Dodge the cursor")) {
                        settingsToggle($app.hudDodgeCursor)
                    }
                    settingsRow(String(localized: "Hide in full-screen apps"),
                                sub: String(localized: "Hides the HUD and skips Briefs in full screen"), last: true) {
                        settingsToggle($app.hudHideInFullScreen)
                    }
                }
            }
            settingsGroup(String(localized: "Brief")) {
                settingsRow(String(localized: "Session Brief"),
                            sub: String(localized: "Briefs appear after sessions with at least 100 keystrokes.")) {
                    settingsToggle($app.briefEnabled)
                }
                if app.briefEnabled && app.hudVisible {
                    settingsRow(String(localized: "Idle threshold"),
                                sub: String(localized: "After idle, the previous Brief appears when your next session begins")) {
                        RKSlider(index: Binding(get: { app.briefIdleMinutes - 1 },
                                                set: { app.briefIdleMinutes = $0 + 1 }),
                                 count: 29, label: { String(localized: "\($0 + 1) min") })
                    }
                }
                settingsLinkRow(String(localized: "Preview Brief"),
                                icon: "play.circle", hint: "chevron.right") {
                    app.previewBriefFromSettings()
                }
                settingsLinkRow(String(localized: "Export Brief diagnostics"),
                                sub: String(localized: "Last 4 hours in memory. Cleared when RuaKey quits. No input contents or pointer coordinates."),
                                icon: "square.and.arrow.up", hint: "chevron.right", last: true) {
                    exportDiagnostics()
                }
            }
            if app.hudVisible && app.hudLayout != .mini {
                modulesGroup
                if !app.hudHiddenModules.contains(.funny) {
                    settingsGroup(String(localized: "Funny art")) {
                        settingsRow(String(localized: "Art")) {
                            Picker("", selection: $app.funnyArt) {
                                ForEach(FunnyArt.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden().frame(width: 150)
                        }
                        funnyPreview
                    }
                }
            }
        }
        .alert("Export failed", isPresented: Binding(get: { diagnosticExportError != nil },
            set: { if !$0 { diagnosticExportError = nil } })) {
            Button("OK") { diagnosticExportError = nil }
        } message: { Text(diagnosticExportError ?? "") }
    }

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "RuaKey-Brief-\(Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-" )).json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try BriefDiagnostics.shared.exportData().write(to: url, options: .atomic) }
            catch { diagnosticExportError = error.localizedDescription }
        }
    }

    /// 选中猫的实时预览(放在 HUD 同款黑底小块上,始终循环播放)。
    private var funnyPreview: some View {
        FunnyArtPreview()
            .frame(width: 72, height: 72)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(RKColor.base))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 14)
    }

    // MARK: 模块拖拽列表

    private var movable: [HUDModule] { app.hudModuleOrder.filter { $0 != .kpm } }

    private var modulesGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MODULES")
                .font(.system(size: 11, weight: .semibold)).tracking(1.2)
                .foregroundStyle(RKColor.textSecondary).padding(.leading, 4)
            VStack(spacing: 0) {
                moduleRow(.kpm, locked: true)
                List {
                    ForEach(movable) { m in
                        moduleRow(m, locked: false)
                            .listRowBackground(RKColor.panel)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
                    }
                    .onMove { from, to in
                        var arr = movable
                        arr.move(fromOffsets: from, toOffset: to)
                        app.hudModuleOrder = [.kpm] + arr
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .frame(height: CGFloat(movable.count) * 44)
            }
            .rkPanel(padding: 0)
        }
    }

    private func moduleRow(_ m: HUDModule, locked: Bool) -> some View {
        HStack(spacing: 12) {
            RKIcon(name: "line.3.horizontal", size: 12,
                   color: locked ? RKColor.textTertiary.opacity(0.4) : RKColor.textTertiary)
            Text(m.label).font(.system(size: 13)).foregroundStyle(RKColor.textPrimary)
            Spacer()
            if locked {
                HStack(spacing: 5) {
                    RKIcon(name: "lock.fill", size: 11, color: RKColor.textTertiary)
                    Text("always on").font(RKFont.mono(10)).foregroundStyle(RKColor.textTertiary)
                }
            } else {
                settingsToggle(hiddenBinding(m))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(height: 44)
        .background(locked ? Color.clear : RKColor.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(RKColor.separator).frame(height: 1) }
    }

    /// 开关 ON = 可见（不在 hidden 集）。KPM 无此开关，故不会被加进 hidden。
    private func hiddenBinding(_ m: HUDModule) -> Binding<Bool> {
        Binding(
            get: { !app.hudHiddenModules.contains(m) },
            set: { on in
                if on { app.hudHiddenModules.remove(m) } else { app.hudHiddenModules.insert(m) }
            }
        )
    }

    // MARK: HUD 屏幕位置 mini 选择器

    /// 竖排贴边选择器:两根竖长条,呼应「贴左/右边」语义。
    private func hudSidePicker(_ binding: Binding<AppState.HUDSide>) -> some View {
        HStack(spacing: 4) {
            ForEach(AppState.HUDSide.allCases) { s in
                Button { binding.wrappedValue = s } label: {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(binding.wrappedValue == s ? RKColor.amber : RKColor.elevated)
                        .frame(width: 12, height: 27)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 4).fill(RKColor.base))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(RKColor.border, lineWidth: 1))
    }
}
