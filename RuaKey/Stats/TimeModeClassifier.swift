import Foundation

/// Splits only existing category-level source intervals; never creates per-key timing.
enum TimeModeClassifier {
    private struct Edge { let time: Date; let keyboard: Int; let mouse: Int }
    static func classify(keyboard: [DateInterval], mouse: [DateInterval]) -> ModeDay {
        let edges = (keyboard.flatMap { [Edge(time: $0.start, keyboard: 1, mouse: 0), Edge(time: $0.end, keyboard: -1, mouse: 0)] }
            + mouse.flatMap { [Edge(time: $0.start, keyboard: 0, mouse: 1), Edge(time: $0.end, keyboard: 0, mouse: -1)] }).sorted { $0.time < $1.time }
        var output = ModeDay(), keys = 0, clicks = 0
        var previous: Date?
        for edge in edges {
            if let start = previous, edge.time > start, keys > 0 || clicks > 0 {
                let kind: ModeKind = keys > 0 ? (clicks > 0 ? .mixed : .typing) : .pointing
                let seconds = Int(floor(edge.time.timeIntervalSince1970) - floor(start.timeIntervalSince1970))
                switch kind {
                case .typing: output.typingSeconds += seconds
                case .pointing: output.pointingSeconds += seconds
                case .mixed: output.mixedSeconds += seconds
                }
                if let last = output.segments.last, last.kind == kind && last.end == start {
                    output.segments[output.segments.count - 1] = ModeSegment(start: last.start, end: edge.time, kind: kind)
                } else { output.segments.append(ModeSegment(start: start, end: edge.time, kind: kind)) }
            }
            keys += edge.keyboard; clicks += edge.mouse; previous = edge.time
        }
        return output
    }
}
