import AppKit

extension AppState {
    var briefVisibility: BriefVisibility {
        BriefVisibility(hudEnabled: hudVisible, briefEnabled: briefEnabled,
                        desktopReady: hudDesktopReady, fullScreen: hudFullScreen,
                        hideInFullScreen: hudHideInFullScreen)
    }
    func configureBrief() {
        guard !restoringPrefs else { return }
        // Newly attached keyboards may not exist in the startup database snapshot yet.
        // Keep canonical identity mappings, but prefer live device display metadata.
        var identities = keyboardIdentitySnapshot
        for device in devices where device.kind == .keyboard {
            identities.devicesByKey[device.id] = KeyboardDeviceMetadata(
                deviceKey: device.id, displayName: device.displayName, transport: device.transport,
                vendorID: device.vendorID, productID: device.productID, serialNumber: device.serialNumber,
                locationID: device.locationID, firstSeenAt: identities.devicesByKey[device.id]?.firstSeenAt ?? .now,
                lastSeenAt: .now)
        }
        monitor.aggregator.configureBrief(BriefConfiguration(
            enabled: hudStartupCompleted && hudVisible && briefEnabled && isMonitoring && !Self.isRunningTests && !Self.isBriefPreview,
            idleThreshold: Double(briefIdleMinutes) * 60, epoch: briefEpoch, identities: identities))
    }
    func resetBrief() {
        briefEpoch &+= 1
        briefPresentation.reset()
        briefTimer?.invalidate(); briefTimer = nil
        monitor.aggregator.configureBrief(BriefConfiguration(enabled: false,
            idleThreshold: Double(briefIdleMinutes) * 60, epoch: briefEpoch, identities: keyboardIdentitySnapshot))
        hudController?.refreshBrief()
    }
    func receiveBriefSignal(_ signal: BriefSignal) {
        guard signal.epoch == briefEpoch else {
            BriefDiagnostics.shared.record(.init(event: .presentation, decision: .staleEpoch, epoch: signal.epoch))
            return
        }
        briefPresentation.receive(signal, epoch: briefEpoch, visibility: briefVisibility,
                                  now: ProcessInfo.processInfo.systemUptime)
        syncBriefPresentation()
    }
    func updateBriefVisibility() {
        briefPresentation.updateVisibility(briefVisibility, now: ProcessInfo.processInfo.systemUptime)
        syncBriefPresentation()
    }
    func syncBriefPresentation() {
        hudController?.refreshBrief()
        let id = briefPresentation.visible?.id
        if id == nil { briefTimer?.invalidate(); briefTimer = nil; return }
        // A generation-bound timer: a queued callback for the replaced Brief cannot close a new one.
        briefTimer?.invalidate()
        briefTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.briefPresentation.visible?.id == id else { return }
                self.briefPresentation.advance(now: ProcessInfo.processInfo.systemUptime)
                if self.briefPresentation.visible == nil { self.syncBriefPresentation() }
            }
        }
    }
    func hoverBrief(_ inside: Bool) {
        // Ignore events from retained closing content. Only a visible -> expired change
        // below needs a refresh; an already-empty presentation has nothing to synchronize.
        guard briefPresentation.visible != nil else { return }
        briefPresentation.hover(inside, now: ProcessInfo.processInfo.systemUptime)
        if briefPresentation.visible == nil { syncBriefPresentation() }
    }
    func dismissBrief(id: UUID) {
        briefPresentation.dismiss(id: id)
        syncBriefPresentation()
    }
    func syncHUDSystemObserver() {
        guard hudStartupCompleted, !restoringPrefs, !Self.isRunningTests else { return }
        guard hudVisible || typingCompanionEnabled || hudController?.isPreviewingBrief == true else {
            hudSystemObserver?.stop(); hudSystemObserver = nil
            hudDesktopReady = false
            monitor.aggregator.setBriefDesktopReady(false)
            return
        }
        guard hudSystemObserver == nil else { return }
        let observer = HUDSystemStateObserver()
        observer.onFocusedScreen = { [weak self] screen in
            self?.typingCompanionController?.follow(screen: screen)
        }
        observer.onBoundary = { [weak self] reason, at in
            guard let self, self.hudVisible || self.hudController?.isPreviewingBrief == true else { return }
            BriefDiagnostics.shared.record(.init(time: at.wall, event: .lifecycle, source: reason.diagnosticSource))
            self.monitor.aggregator.endBrief(reason, at: at)
        }
        observer.onChange = { [weak self] full, ready in
            guard let self else { return }
            if self.hudVisible || self.hudController?.isPreviewingBrief == true {
                BriefDiagnostics.shared.record(.init(event: .desktop, desktopReady: ready,
                    fullScreen: full, hideInFullScreen: self.hudHideInFullScreen))
            }
            self.hudFullScreen = full; self.hudDesktopReady = ready
            self.monitor.aggregator.setBriefDesktopReady(ready)
            self.updateBriefVisibility()
            self.syncTypingCompanionVisibility()
        }
        hudSystemObserver = observer
        observer.start()
    }
}
