import SwiftUI
import XCTest
@testable import RuaKey

@MainActor
final class MotionLayoutTests: XCTestCase {
    func testMouseTilesUseActualWidthAtFirstLayoutAndMoveThroughAnIntermediateRowHeight() throws {
        func render(width: CGFloat, mix: CGFloat) throws -> CGFloat {
            let cards = MouseTileLayout(fourColumnMix: mix) {
                ForEach(0..<4) { _ in Color.blue.frame(height: 40) }
            }.frame(width: width)
            return try XCTUnwrap(ImageRenderer(content: cards).nsImage).size.height
        }

        let three = try render(width: 760, mix: -1)
        let four = try render(width: 800, mix: -1)
        XCTAssertEqual(three, 96, accuracy: 1)
        XCTAssertEqual(four, 40, accuracy: 1)
        let midway = try render(width: 800, mix: 0.5)
        XCTAssertGreaterThan(midway, four)
        XCTAssertLessThan(midway, three)
    }

    func testDisclosureMakesRoomWithoutCompressingItsContent() throws {
        func render(_ fraction: CGFloat) throws -> CGFloat {
            let panel = DisclosureHeight(fraction: fraction) { Color.green.frame(height: 88) }
                .clipped().frame(width: 220)
            return try XCTUnwrap(ImageRenderer(content: panel).nsImage).size.height
        }
        XCTAssertEqual(try render(1), 88, accuracy: 1)
        XCTAssertEqual(try render(0.5), 44, accuracy: 1)
    }
}

@MainActor
final class ChartComparisonTests: XCTestCase {
    func testWeekComparisonRequiresTwoAlignedWeeksAndNonzeroBaseline() {
        let history = (0..<14).map {
            DailyCount(day: Date(timeIntervalSinceReferenceDate: Double($0) * 86400), count: $0 + 1)
        }
        let week = Array(history.suffix(7))
        XCTAssertEqual(DashboardComparison.previousWeek(in: history, current: week), 28)
        XCTAssertNil(DashboardComparison.previousWeek(in: Array(history.dropFirst()), current: week))
        XCTAssertNil(DashboardComparison.previousWeek(in: history, current: Array(week.reversed())))
        XCTAssertEqual(DashboardComparison.change(20, from: 0), "—")
        XCTAssertEqual(DashboardComparison.change(30, from: 20), "+50%")
        XCTAssertEqual(DashboardComparison.change(0, from: 20), "-100%")
    }

    func testDeviceRingIncludesLongTail() {
        let rows = (1...7).map {
            KeyboardBreakdown(id: String($0), displayName: "Keyboard", transport: "USB",
                              keystrokes: 8 - $0, share: Double(8 - $0) / 28)
        }
        let groups = DashboardComparison.devices(rows)
        XCTAssertEqual(groups.count, 6)
        XCTAssertEqual(groups.last?.keystrokes, 3)
        XCTAssertEqual(groups.reduce(0) { $0 + $1.keystrokes }, 28)
        XCTAssertEqual(groups.reduce(0.0) { $0 + $1.share }, 1, accuracy: 0.0001)
    }

    func testBaselineRequiresFourExperiencedMatchingWeekdaysAcrossDST() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let day = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 15)))
        let today = DailyCount(day: day, count: 999)
        var prior = try (1...4).map { i in
            DailyCount(day: try XCTUnwrap(cal.date(byAdding: .day, value: -7 * i, to: day)), count: i)
        }
        func baseline(_ first: Date? = nil) -> Int? {
            RhythmView.weekdayBaselines(history: [today], calendarDays: prior, firstDay: first, calendar: cal)[day]
        }
        XCTAssertEqual(baseline(), 3)
        XCTAssertNil(baseline(prior[2].day))
        prior[0].isExperienced = false
        XCTAssertNil(baseline())
    }
}

@MainActor
final class IconPresentationTests: XCTestCase {
    func testMenuBarPreservesPixelRDirection() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "menubar-normal", withExtension: "png"))
        let icon = try XCTUnwrap(NSImage(contentsOf: url))
        icon.size = NSSize(width: 18, height: 18)
        let composed = MenuBarImageRenderer.image(icon: icon, text: nil, font: .systemFont(ofSize: 14))
        XCTAssertTrue(composed.isTemplate)
        let data = try XCTUnwrap(composed.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
        // Top stroke is solid at the center. The two legs leave a gap below it.
        let x = bitmap.pixelsWide / 2
        let top = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 6))
        let bottom = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh * 5 / 6))
        XCTAssertGreaterThan(top.alphaComponent, 0.8)
        XCTAssertLessThan(bottom.alphaComponent, 0.2)
    }

    func testEveryIconHasMotionFrames() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "RKIcons", withExtension: "json"))
        let index = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: url))
        let sheet = try XCTUnwrap(NSImage(named: "RKMotion")?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(sheet.width, 20 * 48)
        XCTAssertEqual(sheet.height, (try XCTUnwrap(index.values.max()) + 1) * 48)
    }
}

@MainActor
final class IconPlaybackTests: XCTestCase {
    func testPressAndHoverReturnToRest() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "System animations disabled")
        for chart in [false, true] {
            func icon(_ active: Bool) -> some View {
                RKIcon(name: chart ? "keyboard" : "gearshape", size: 36,
                       color: .white, kind: chart ? .chart : .ui)
                    .environment(\.rkIconPressed, chart ? nil : active)
                    .environment(\.rkChartHover, chart ? active : nil)
                    .frame(width: 48, height: 48).background(.black)
            }
            let host = NSHostingView(rootView: icon(false))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 48, height: 48),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            func snapshot() throws -> Data {
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            }
            try await Task.sleep(for: .milliseconds(100))
            let resting = try snapshot()
            host.rootView = icon(true)
            try await Task.sleep(for: .milliseconds(145))
            let moving = try snapshot()
            XCTAssertNotEqual(resting, moving, "chart=\(chart)")
            try await Task.sleep(for: .milliseconds(560))
            XCTAssertEqual(resting, try snapshot(), "chart=\(chart)")
        }
    }
}
