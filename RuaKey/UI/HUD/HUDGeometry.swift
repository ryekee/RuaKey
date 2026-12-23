import Foundation

enum HUDExpansionEdge: Equatable { case top, bottom, left, right }
struct HUDMorphFrame: Equatable {
    let body: CGRect
    let cornerRadius: CGFloat
    let contentOpacity: Double
    let contentOffset: CGSize
}
enum HUDGeometry {
    static func frame(size: CGSize, anchor: CGPoint, edge: HUDExpansionEdge,
                      alignment: CGFloat, visibleFrame: CGRect) -> CGRect {
        let w = min(size.width, visibleFrame.width), h = min(size.height, visibleFrame.height)
        let x: CGFloat, y: CGFloat
        switch edge {
        case .top: x = anchor.x - w * alignment; y = anchor.y - h
        case .bottom: x = anchor.x - w * alignment; y = anchor.y
        case .left: x = anchor.x; y = anchor.y - h * alignment
        case .right: x = anchor.x - w; y = anchor.y - h * alignment
        }
        return CGRect(x: min(max(x, visibleFrame.minX), visibleFrame.maxX - w),
                      y: min(max(y, visibleFrame.minY), visibleFrame.maxY - h), width: w, height: h)
    }
}

/// A request token outlives the background query. Freezing invalidates even an in-flight result.
struct HUDFollowState {
    private(set) var generation: UInt64 = 0
    private(set) var frozenDisplayID: UInt32?
    private var inFlight: UInt64?
    mutating func beginRequest() -> UInt64? {
        guard frozenDisplayID == nil, inFlight == nil else { return nil }
        inFlight = generation
        return generation
    }
    mutating func finishRequest(_ token: UInt64) -> Bool {
        if inFlight == token { inFlight = nil }
        return token == generation && frozenDisplayID == nil
    }
    mutating func freeze(displayID: UInt32) { generation &+= 1; frozenDisplayID = displayID }
    mutating func unfreeze() { generation &+= 1; frozenDisplayID = nil }
}
