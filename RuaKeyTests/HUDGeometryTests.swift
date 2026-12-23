import XCTest
@testable import RuaKey

final class HUDGeometryTests: XCTestCase {
    func testEveryExpansionKeepsItsScreenEdgeAndCornerAnchor() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for edge in [HUDExpansionEdge.top, .bottom, .left, .right] {
            for align in [CGFloat(0), 0.5, 1] {
                let anchor = CGPoint(x: edge == .left ? 24 : edge == .right ? 1416 : 720,
                                     y: edge == .top ? 876 : edge == .bottom ? 24 : 450)
                let a = HUDGeometry.frame(size: CGSize(width: 240, height: 80), anchor: anchor, edge: edge, alignment: align, visibleFrame: bounds)
                let b = HUDGeometry.frame(size: CGSize(width: 420, height: 250), anchor: anchor, edge: edge, alignment: align, visibleFrame: bounds)
                switch edge {
                case .top: XCTAssertEqual(a.maxY, b.maxY)
                case .bottom: XCTAssertEqual(a.minY, b.minY)
                case .left: XCTAssertEqual(a.minX, b.minX)
                case .right: XCTAssertEqual(a.maxX, b.maxX)
                }
                if edge == .top || edge == .bottom { XCTAssertEqual(a.minX + a.width * align, b.minX + b.width * align) }
            }
        }
    }
    func testNarrowOrReplacedScreenClampsEntireBodyInsideVisibleFrame() {
        let bounds = CGRect(x: -400, y: 100, width: 300, height: 400)
        let frame = HUDGeometry.frame(size: CGSize(width: 420, height: 250), anchor: CGPoint(x: 900, y: 900), edge: .top, alignment: 0.5, visibleFrame: bounds)
        XCTAssertTrue(bounds.contains(frame))
    }
    func testFollowResultStartedBeforeBriefCannotMoveFrozenPanel() {
        var state = HUDFollowState()
        let old = state.beginRequest()!
        state.freeze(displayID: 1)
        XCTAssertFalse(state.finishRequest(old)); XCTAssertNil(state.beginRequest())
        XCTAssertEqual(state.frozenDisplayID, 1)
        state.freeze(displayID: 2) // screen 1 disconnected; relocate explicitly
        XCTAssertFalse(state.finishRequest(old)); XCTAssertEqual(state.frozenDisplayID, 2)
        state.unfreeze()
        let fresh = state.beginRequest()!
        XCTAssertTrue(state.finishRequest(fresh))
    }
}
