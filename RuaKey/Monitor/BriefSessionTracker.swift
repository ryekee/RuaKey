import Foundation

/// Queue-owned, memory-only session reducer. Retains aggregates, never key identities or sequences.
struct BriefSessionTracker {
    private struct AppTotals {
        var name: String
        var active: TimeInterval = 0
        var keys = 0
    }
    private var idleThreshold: TimeInterval
    private var context: AppContext = .unknown
    private var start: BriefInstant?
    private var lastActivity: BriefInstant?
    var diagnosticLastActivity: BriefInstant? { lastActivity }
    var diagnosticHasSession: Bool { start != nil }
    private var keyboard: BriefKeyboard?
    private var cursor: TimeInterval = 0
    private var keys = 0
    // Highest actual Live KPM readout observed within this session; never a daily peak.
    private var peakKPM = 0
    private var clicks = 0
    private var scroll = 0
    private var apps: [String: AppTotals] = [:]
    private struct ForegroundSlice {
        let bundleID: String
        var start: TimeInterval
        var end: TimeInterval
    }
    // Only foreground-app spans after the last confirmed activity. They allow a delayed
    // system-idle sample to split time without retaining key events. Active credit is always
    // clipped to 60 seconds; inactive spans are kept until the next sample or session end.
    private var tail: [ForegroundSlice] = []

    init(idleThreshold: TimeInterval = 300) { self.idleThreshold = max(60, idleThreshold) }
    mutating func setIdleThreshold(_ seconds: TimeInterval) { idleThreshold = min(1800, max(60, seconds)) }
    mutating func reidentifyCurrentKeyboard(_ value: BriefKeyboard) { if keyboard != nil { keyboard = value } }
    mutating func reset() { self = Self(idleThreshold: idleThreshold) }

    mutating func apply(_ input: BriefInput) -> [BriefEffect] {
        switch input {
        case let .kpm(value, at):
            guard let start, let lastActivity, at.monotonic >= start.monotonic,
                  at.monotonic - lastActivity.monotonic < idleThreshold else { return [] }
            peakKPM = max(peakKPM, value)
            return [] // A readout must not start, extend, or split an input session.
        case let .app(app, at):
            accrue(to: at.monotonic)
            context = app
            if var total = apps[app.bundleID] { total.name = app.displayName; apps[app.bundleID] = total }
            return []
        case let .advance(at): return advance(at)
        case let .end(reason, at):
            guard start != nil else { return [] }
            return [finish(reason, at: effective(at))]
        case let .activity(lastInput, sampled):
            guard let last = lastActivity, lastInput.monotonic <= sampled.monotonic else { return [] }
            // Foreground observations may be newer than this sample's real input time.
            // Only the activity watermark decides whether the sample adds new information.
            if lastInput.monotonic > last.monotonic {
                if lastInput.monotonic - last.monotonic >= idleThreshold {
                    return [finish(.idle, at: last)]
                }
                recordActivity(lastInput)
            }
            return advance(sampled)
        case let .key(value, modifier, at):
            let at = effective(at)
            var effects = advance(at)
            if let keyboard, keyboard.id != value.id, start != nil {
                effects.append(finish(.keyboardSwitch, at: at))
            }
            effects += beginIfNeeded(at)
            recordActivity(at)
            keyboard = value
            keys += 1
            if !modifier { apps[context.bundleID, default: AppTotals(name: context.displayName)].keys += 1 }
            return effects
        case let .click(at):
            let at = effective(at)
            var effects = advance(at)
            effects += beginIfNeeded(at)
            recordActivity(at)
            clicks += 1
            return effects
        case let .scroll(lines, at):
            guard lines > 0 else { return [] }
            let at = effective(at)
            var effects = advance(at)
            effects += beginIfNeeded(at)
            recordActivity(at)
            scroll += lines
            return effects
        }
    }

    private func effective(_ at: BriefInstant) -> BriefInstant {
        guard start != nil, at.monotonic < cursor else { return at }
        return BriefInstant(wall: at.wall.addingTimeInterval(cursor - at.monotonic), monotonic: cursor)
    }
    private mutating func beginIfNeeded(_ at: BriefInstant) -> [BriefEffect] {
        guard start == nil else { return [] }
        start = at; lastActivity = at; cursor = at.monotonic
        return [.began]
    }
    private mutating func advance(_ at: BriefInstant) -> [BriefEffect] {
        guard let last = lastActivity else { return [] }
        if at.monotonic - last.monotonic >= idleThreshold { return [finish(.idle, at: last)] }
        accrue(to: at.monotonic)
        return []
    }
    private mutating func accrue(to time: TimeInterval) {
        guard lastActivity != nil, time > cursor else { return }
        if tail.last?.bundleID == context.bundleID {
            tail[tail.count - 1].end = time
        } else {
            tail.append(ForegroundSlice(bundleID: context.bundleID, start: cursor, end: time))
        }
        if apps[context.bundleID] == nil { apps[context.bundleID] = AppTotals(name: context.displayName) }
        cursor = time
    }
    private mutating func commitTail(through boundary: TimeInterval) {
        guard let last = lastActivity else { return }
        let activeEnd = min(boundary, last.monotonic + 60)
        for slice in tail {
            let seconds = max(0, min(slice.end, activeEnd) - max(slice.start, last.monotonic))
            apps[slice.bundleID, default: AppTotals(name: slice.bundleID)].active += seconds
        }
        // Retain only the unconfirmed foreground interval after the newly known activity.
        tail = tail.compactMap { slice in
            guard slice.end > boundary else { return nil }
            var remainder = slice; remainder.start = max(slice.start, boundary)
            return remainder
        }
    }
    private mutating func recordActivity(_ at: BriefInstant) {
        accrue(to: at.monotonic)
        commitTail(through: at.monotonic)
        lastActivity = at
    }
    private mutating func finish(_ reason: BriefEndReason, at: BriefInstant) -> BriefEffect {
        guard let start else { return .ended(nil, reason: reason) }
        if reason != .idle { accrue(to: at.monotonic); commitTail(through: at.monotonic) }
        let metrics = apps.compactMap { id, total -> BriefAppMetric? in
            guard id != AppContext.unknown.bundleID, !id.isEmpty else { return nil }
            return BriefAppMetric(bundleID: id, displayName: total.name, activeSeconds: total.active, keystrokes: total.keys)
        }
        let active = metrics.filter { $0.activeSeconds > 0 }.sorted {
            if $0.activeSeconds != $1.activeSeconds { return $0.activeSeconds > $1.activeSeconds }
            if $0.keystrokes != $1.keystrokes { return $0.keystrokes > $1.keystrokes }
            return $0.bundleID < $1.bundleID
        }.first
        let mostKeys = metrics.filter { $0.keystrokes > 0 }.sorted {
            if $0.keystrokes != $1.keystrokes { return $0.keystrokes > $1.keystrokes }
            if $0.activeSeconds != $1.activeSeconds { return $0.activeSeconds > $1.activeSeconds }
            return $0.bundleID < $1.bundleID
        }.first
        let summary = keys >= 100 ? keyboard.map {
            BriefSummary(id: UUID(), keyboard: $0, startedAt: start.wall, endedAt: at.wall,
                         duration: max(0, at.monotonic - start.monotonic), keystrokes: keys, peakKPM: peakKPM,
                         clicks: clicks, scrollLines: scroll, mostActive: active, mostKeys: mostKeys, startedTimeZone: start.timeZoneIdentifier, endedTimeZone: at.timeZoneIdentifier)
        } : nil
        self.start = nil; lastActivity = nil; keyboard = nil
        keys = 0; clicks = 0; scroll = 0; apps.removeAll(); tail.removeAll()
        peakKPM = 0
        return .ended(summary, reason: reason)
    }
}
