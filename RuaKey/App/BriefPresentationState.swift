import Foundation

struct BriefVisibility: Equatable, Sendable {
    var hudEnabled: Bool
    var briefEnabled: Bool
    var desktopReady: Bool
    var fullScreen: Bool
    var hideInFullScreen: Bool
    var permitsHUD: Bool { hudEnabled && desktopReady && !(hideInFullScreen && fullScreen) }
    var permitsBrief: Bool { briefEnabled && permitsHUD }
}

/// No timers or AppKit: display eligibility and elapsed visible time are explicit inputs.
struct BriefPresentationState {
    private let diagnosticScope: BriefDiagnostics.Scope
    private let diagnostics: BriefDiagnostics
    init(diagnosticScope: BriefDiagnostics.Scope = .session, diagnostics: BriefDiagnostics = .shared) {
        self.diagnosticScope = diagnosticScope; self.diagnostics = diagnostics
    }
    private func record(_ decision: BriefDiagnostics.Decision, summary: BriefSummary? = nil,
                        reason: BriefEndReason? = nil, visibility: BriefVisibility? = nil) {
        diagnostics.record(.init(event: .presentation, scope: diagnosticScope,
            reason: reason?.diagnosticSource, decision: decision, summaryID: summary?.id,
            enabled: visibility.map { $0.hudEnabled && $0.briefEnabled },
            desktopReady: visibility?.desktopReady, fullScreen: visibility?.fullScreen,
            hideInFullScreen: visibility?.hideInFullScreen))
    }
    private struct PendingBrief {
        let summary: BriefSummary
        let requiresNextSession: Bool
        var nextSessionBegan = false
    }
    private var waiting: PendingBrief?
    private(set) var visible: BriefSummary?
    var pending: BriefSummary? { waiting?.summary }
    private var remainingSeconds: TimeInterval = 0
    private var lastTick: TimeInterval?
    private var isHovered = false

    mutating func receive(_ signal: BriefSignal, epoch: UInt64, visibility: BriefVisibility, now: TimeInterval) {
        guard signal.epoch == epoch else { record(.staleEpoch); return }
        for effect in signal.effects { receive(effect, visibility: visibility, now: now) }
    }
    mutating func receive(_ effect: BriefEffect, visibility: BriefVisibility, now: TimeInterval) {
        guard visibility.hudEnabled && visibility.briefEnabled else { reset(decision: .disabled); return }
        switch effect {
        case .began: waiting?.nextSessionBegan = true
        case let .ended(summary, reason):
            waiting = summary.map { PendingBrief(summary: $0, requiresNextSession: reason == .idle) }
            if let summary {
                record(reason == .idle ? .waitingNextInput : (visibility.desktopReady ? .queued : .waitingDesktop),
                       summary: summary, reason: reason, visibility: visibility)
            }
        }
        updateVisibility(visibility, now: now)
    }
    mutating func updateVisibility(_ visibility: BriefVisibility, now: TimeInterval) {
        guard visibility.hudEnabled && visibility.briefEnabled else { reset(decision: .disabled); return }
        if !visibility.permitsBrief { dismiss(decision: .hidden) }
        guard let candidate = waiting, visibility.desktopReady,
              !candidate.requiresNextSession || candidate.nextSessionBegan else { return }
        waiting = nil // One opportunity, including a full-screen discard. Never replay it.
        guard visibility.permitsBrief else {
            record(.fullScreenSkip, summary: candidate.summary, visibility: visibility)
            return
        }
        record(.shown, summary: candidate.summary, visibility: visibility)
        visible = candidate.summary
        remainingSeconds = 12; lastTick = now // Preserve an existing hover across replacement.
    }
    mutating func hover(_ inside: Bool, now: TimeInterval) {
        advance(now: now)
        isHovered = inside
    }
    mutating func advance(now: TimeInterval) {
        guard visible != nil, let lastTick else { return }
        if !isHovered { remainingSeconds -= max(0, now - lastTick) }
        self.lastTick = max(now, lastTick)
        if remainingSeconds <= 0.000_001 { dismiss(decision: .expired) }
    }
    mutating func dismiss(id: UUID? = nil, decision: BriefDiagnostics.Decision = .dismissed) {
        if let id, visible?.id != id { return }
        if let visible { record(decision, summary: visible) }
        visible = nil; remainingSeconds = 0; lastTick = nil; isHovered = false
    }
    mutating func reset(decision: BriefDiagnostics.Decision = .reset) {
        if let waiting { record(decision, summary: waiting.summary) }
        waiting = nil; dismiss(decision: decision)
    }
}
