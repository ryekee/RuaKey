import AppKit

extension AppState {
    /// Explicit, presentation-only preview. It never starts or ends an input session.
    func previewBriefFromSettings() {
        guard hudStartupCompleted, !Self.isRunningTests else { return }
        if hudController == nil { hudController = HUDController(appState: self) }
        hudController?.previewBrief(.settingsPreview())
    }
}

extension BriefSummary {
    static func settingsPreview(now: Date = .now) -> BriefSummary {
        BriefSummary(id: UUID(), keyboard: BriefKeyboard(id: "preview", displayName: String(localized: "Sample keyboard")),
                     startedAt: now.addingTimeInterval(-2640), endedAt: now, duration: 2640,
                     keystrokes: 2368, peakKPM: 186, clicks: 192, scrollLines: 864,
                     mostActive: BriefAppMetric(bundleID: "com.apple.dt.Xcode", displayName: "Xcode", activeSeconds: 1524, keystrokes: 836),
                     mostKeys: BriefAppMetric(bundleID: "com.apple.Terminal", displayName: "Terminal", activeSeconds: 648, keystrokes: 1532))
    }
}

#if DEBUG
extension AppState {
    /// Opt-in isolated native replay. The preview bundle has a separate defaults domain and memory store.
    func showBriefPreview() {
        guard Self.isBriefPreview else { return }
        let args = ProcessInfo.processInfo.arguments
        func option(_ prefix: String) -> String? { args.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) } }
        if let value = option("--brief-layout="), let layout = HUDLayout(rawValue: value) { hudLayout = layout }
        if let value = option("--brief-position="), let position = HUDCorner(rawValue: value) { hudPosition = position }
        if let value = option("--brief-side="), let side = HUDSide(rawValue: value) { hudColumnSide = side }
        if args.contains("--brief-settings") {
            hudVisible = false
            mainSelection = "settings"
            settingsTab = .hud
            return
        }
        hudVisible = true
        hudDodgeCursor = false
        hudAutoHideSeconds = 0
        hudDesktopReady = true
        isMonitoring = true
        keyboardMonitorStatus = .listening
        liveKPM = 126
        hudActive = true
        let largeValues = args.contains("--brief-large-values")
        let appA = BriefAppMetric(bundleID: "com.apple.dt.Xcode", displayName: "Xcode", activeSeconds: 1524, keystrokes: 1482)
        let summary = BriefSummary(id: UUID(), keyboard: BriefKeyboard(id: "preview", displayName: args.contains("--brief-long-name") ? "HHKB Professional HYBRID Type-S — Long keyboard display name" : "HHKB Professional HYBRID"),
            startedAt: Date().addingTimeInterval(-2640), endedAt: Date(), duration: 2640,
            keystrokes: largeValues ? Int.max : 2368, peakKPM: largeValues ? Int.max : 186,
            clicks: 192, scrollLines: 864, mostActive: appA, mostKeys: args.contains("--brief-two-apps")
                ? BriefAppMetric(bundleID: "com.apple.Terminal", displayName: "Terminal", activeSeconds: 648, keystrokes: 1632) : appA)
        briefPresentation.receive(.ended(summary, reason: .keyboardSwitch), visibility: briefVisibility,
                                  now: ProcessInfo.processInfo.systemUptime)
        syncBriefPresentation()
        // Hold the opt-in sample for visual inspection; production still expires after 12 seconds.
        briefPresentation.hover(true, now: ProcessInfo.processInfo.systemUptime)
        for window in NSApp.windows where window.canBecomeMain && window !== hudController?.window { window.orderOut(nil) }
    }
}
#endif
