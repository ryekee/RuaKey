import Foundation

/// Pure state machine. Candidate changes are not committed until the writer saves them.
struct StatisticalDayTracker {
    private(set) var state: DayTrackerState

    init(state: DayTrackerState) { self.state = state }

    mutating func advance(_ observation: DayObservation) -> DayAdvance {
        let at = observation.instant
        let incoming = observation.context
        let changed = !state.current.context.hasSameRules(as: incoming)
        var opened: [StatisticalDayChange] = []
        var closed: [StatisticalDayChange] = []

        switch observation {
        case .resume where changed:
            open(at: at, label: incoming.localDay(at: at), context: incoming,
                 continuity: .unknown, opened: &opened, closed: &closed)
        case .wallClockCorrection:
            if at < state.lastObservedAt {
                state.continuity = .unknown
                updateContext(incoming)
            } else if at >= state.nextBoundary {
                open(at: at, label: incoming.localDay(at: at), context: incoming,
                     continuity: .unknown, opened: &opened, closed: &closed)
            } else {
                updateContext(incoming)
            }
        case .confirmedTimeZoneChange:
            // Natural midnights already experienced before the observed travel remain real days.
            advanceNatural(to: at, opened: &opened, closed: &closed)
            let destination = incoming.localDay(at: at)
            if destination > state.current.label {
                open(at: at, label: destination, context: incoming,
                     continuity: .confirmed, opened: &opened, closed: &closed)
            } else {
                updateContext(incoming)
            }
        case .clockTick, .resume:
            if changed {
                // A missing notification is not evidence of a known travel boundary.
                open(at: at, label: incoming.localDay(at: at), context: incoming,
                     continuity: .unknown, opened: &opened, closed: &closed)
            } else if at < state.lastObservedAt {
                state.continuity = .unknown
            } else {
                advanceNatural(to: at, opened: &opened, closed: &closed)
            }
        }
        state.lastObservedAt = at
        return DayAdvance(assignment: state.current, openedDays: opened, closedDays: closed,
                          continuity: state.continuity, state: state)
    }

    private mutating func advanceNatural(to instant: Date,
                                         opened: inout [StatisticalDayChange],
                                         closed: inout [StatisticalDayChange]) {
        while state.nextBoundary <= instant {
            let boundary = state.nextBoundary
            let context = state.current.context
            open(at: boundary, label: context.localDay(at: boundary), context: context,
                 continuity: .confirmed, opened: &opened, closed: &closed)
        }
    }

    private mutating func updateContext(_ context: TimeContext) {
        guard !state.current.context.hasSameRules(as: context) else { return }
        state.current = DayAssignment(dayID: state.current.dayID, sequence: state.current.sequence,
                                      label: state.current.label, context: context)
    }

    private mutating func open(at instant: Date, label: LocalDay, context: TimeContext,
                              continuity: DayContinuity,
                              opened: inout [StatisticalDayChange],
                              closed: inout [StatisticalDayChange]) {
        closed.append(StatisticalDayChange(assignment: state.current, openedAt: state.openedAt,
                                          endedAt: max(state.openedAt, instant), continuity: state.continuity))
        let next = DayAssignment(dayID: UUID(), sequence: state.current.sequence + 1,
                                 label: label, context: context)
        state = DayTrackerState(current: next, openedAt: instant,
                                lastObservedAt: instant, continuity: continuity)
        opened.append(StatisticalDayChange(assignment: next, openedAt: instant,
                                          endedAt: nil, continuity: continuity))
    }
}
