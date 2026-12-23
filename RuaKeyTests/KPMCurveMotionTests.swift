import SwiftUI
import XCTest
@testable import RuaKey

final class KPMCurveMotionTests: XCTestCase {
    private let day = Date(timeIntervalSinceReferenceDate: 0)
    // One normalized vertical unit spans 100 pt, with 4 pt chart padding.
    private let size = CGSize(width: 100, height: 108)

    private func times(_ seconds: [Int]) -> [Date] {
        seconds.map { day.addingTimeInterval(Double($0)) }
    }

    private func curve(_ seconds: [Int], _ rates: [Int]) -> KPMCurveVector {
        let end = Double(seconds.last!)
        let points = zip(seconds, rates).map { CGPoint(x: Double($0) / end, y: Double($1)) }
        return KPMCurveVector(points: points, times: times(seconds), maxV: 100)
    }

    func testCancellingAndScalingToZeroPreserveTheAdditiveIdentityAndFirstPoint() {
        let line = curve([0, 5, 10], [0, 25, 75])
        let other = curve([0, 5, 10, 15], [10, 40, 50, 60])
        let cancelled = other - other
        var scaled = other
        scaled.scale(by: 0)
        XCTAssertEqual(cancelled, .zero)
        XCTAssertEqual(.zero, scaled)
        XCTAssertEqual(line + cancelled, line)
        XCTAssertEqual((line + scaled).points(in: size), [
            CGPoint(x: 0, y: 104), CGPoint(x: 50, y: 79), CGPoint(x: 100, y: 29)
        ])
    }

    func testLiveAppendMovesSharedSamplesAndExtendsFromVisibleEndpoint() {
        let old = curve([0, 5], [20, 40])
        let target = curve([0, 5, 10], [40, 80, 100])
        var change = target - old
        change.scale(by: 0.5)
        let presentation = old + change
        let points = presentation.points(in: size)
        let expected = [CGPoint(x: 0, y: 74), CGPoint(x: 75, y: 44), CGPoint(x: 100, y: 34)]
        XCTAssertEqual(points.count, expected.count)
        for (actual, expected) in zip(points, expected) {
            XCTAssertEqual(actual.x, expected.x, accuracy: 0.0001)
            XCTAssertEqual(actual.y, expected.y, accuracy: 0.0001)
        }

        // A second append interrupts the first. Starting the next spring at
        // zero progress must reproduce that exact, still-moving presentation.
        let next = curve([0, 5, 10, 15], [40, 30, 50, 60])
        var nextChange = next - presentation
        nextChange.scale(by: 0)
        XCTAssertEqual((presentation + nextChange).points(in: size), points)
    }

    func testDownsampledLastPointHasItsOwnTimeAfterAppend() {
        let old = curve([0, 10, 15], [20, 40, 80])
        let target = curve([0, 10, 20], [20, 40, 60])
        XCTAssertEqual(KPMCurveGrid(day: day, times: times([0, 10, 15])),
                       KPMCurveGrid(day: day, times: times([0, 10, 20])))
        var change = target - old
        change.scale(by: 0.5)
        let points = (old + change).points(in: size)
        guard points.count == 4 else { return XCTFail("Expected both terminal timestamps during the morph") }
        XCTAssertEqual(points[2].x, 75, accuracy: 0.0001) // t=15 retires toward t=10
        XCTAssertEqual(points[2].y, 44, accuracy: 0.0001)
        XCTAssertEqual(points[3].x, 100, accuracy: 0.0001) // t=20 extends from the old endpoint
        XCTAssertEqual(points[3].y, 34, accuracy: 0.0001)
    }

    func testChangedDayStartOrCadenceAndInternalGapDoNotMorph() {
        let original = KPMCurveGrid(day: day, times: times([0, 5, 10]))
        XCTAssertNotNil(original)
        XCTAssertEqual(original, KPMCurveGrid(day: day, times: times([0, 5, 10, 15])))
        XCTAssertNotEqual(original, KPMCurveGrid(day: day.addingTimeInterval(86400), times: times([0, 5, 10])))
        XCTAssertNotEqual(original, KPMCurveGrid(day: day, times: times([60, 65, 70])))
        XCTAssertNotEqual(original, KPMCurveGrid(day: day, times: times([0, 10, 20])))
        XCTAssertNil(KPMCurveGrid(day: day, times: times([0, 5, 30, 35])))
    }
}

extension KPMCurveMotionTests {
    func testHoverChoosesEarlierTieAndInterpolatesOnlyInsideABurst() {
        let points = [CGPoint(x: 0, y: 10), CGPoint(x: 0.5, y: 30), CGPoint(x: 1, y: 70)]
        XCTAssertNil(KPMHoverLookup.nearestPoint(in: [], at: 0.5))
        XCTAssertEqual(KPMHoverLookup.nearestPoint(in: points, at: -1), 0)
        XCTAssertEqual(KPMHoverLookup.nearestPoint(in: points, at: 0.25), 0)
        XCTAssertEqual(KPMHoverLookup.nearestPoint(in: points, at: 0.75), 1)
        XCTAssertEqual(KPMHoverLookup.nearestPoint(in: points, at: 2), 2)
        let segments = [Array(points.prefix(2)), [CGPoint(x: 0.8, y: 5), points[2]]]
        XCTAssertNil(KPMHoverLookup.burstValue(in: [], at: 0))
        XCTAssertNil(KPMHoverLookup.burstValue(in: segments, at: -1))
        XCTAssertEqual(KPMHoverLookup.burstValue(in: segments, at: 0.25), 20)
        XCTAssertEqual(KPMHoverLookup.burstValue(in: segments, at: 0.5), 30)
        XCTAssertNil(KPMHoverLookup.burstValue(in: segments, at: 0.6))
        XCTAssertEqual(KPMHoverLookup.burstValue(in: segments, at: 1), 70)
        XCTAssertNil(KPMHoverLookup.burstValue(in: segments, at: 2))
    }
}
