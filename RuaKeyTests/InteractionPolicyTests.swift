import AppKit
import XCTest
@testable import RuaKey

@MainActor
final class InteractionPolicyTests: XCTestCase {
    func testAvailableRangesMatchPageCapabilities() {
        for page in [MainView.apps, .sources, .heatmap, .mouse, .fingerprint] {
            XCTAssertEqual(page.rangeChoices.map { $0.0 }, [.day, .week, .month, .all])
        }
        XCTAssertEqual(MainView.rhythm.rangeChoices.map { $0.0 }, [.week, .biweek, .month, .all])
        for page in [MainView.dashboard, .records, .balance] {
            XCTAssertTrue(page.rangeChoices.isEmpty)
        }
    }

    func testPlacementAlwaysKeepsAnEntryPoint() {
        for choice in [IconPlacement.dock, .menu, .both] {
            XCTAssertTrue(choice.showsDock || choice.showsMenu)
            XCTAssertEqual(IconPlacement(dock: choice.showsDock, menu: choice.showsMenu), choice)
        }
        XCTAssertEqual(IconPlacement(dock: false, menu: false), .dock)
    }

    func testDockRestoresWhiteThenSwitchesBackToDefaultPixelR() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "appIconName")
        let previousApp = RuaKeyAppDelegate.sharedAppState
        let previousIcon = NSApp.applicationIconImage
        defer {
            defaults.set(saved, forKey: "appIconName")
            RuaKeyAppDelegate.sharedAppState = previousApp
            NSApp.applicationIconImage = previousIcon
        }

        let white = "ruakey-appicon-white"
        defaults.set(white, forKey: "appIconName")
        let app = AppState()
        XCTAssertEqual(app.appIconName, white)
        app.applyAppIcon()
        try assertPixelR(NSApp.applicationIconImage, lightInk: false)

        app.appIconName = AppState.defaultAppIconName
        try assertPixelR(NSApp.applicationIconImage, lightInk: true)

        defaults.set("retired-icon", forKey: "appIconName")
        XCTAssertEqual(AppState().appIconName, AppState.defaultAppIconName)
    }

    // AppKit can return a 2x snapshot. Sample the stem, counter, lower gap and leg
    // of the R in normalized coordinates so a correctly sized paw also fails.
    private func assertPixelR(_ image: NSImage?, lightInk: Bool,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let cg = try XCTUnwrap(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: cg)
        for (x, y, ink) in [(0.39, 0.38, true), (0.49, 0.38, false),
                            (0.49, 0.56, false), (0.63, 0.56, true)] {
            let color = try XCTUnwrap(bitmap.colorAt(x: Int(x * Double(cg.width)),
                                                     y: Int(y * Double(cg.height)))?.usingColorSpace(.sRGB))
            XCTAssertEqual(color.brightnessComponent > 0.5, ink == lightInk,
                           "Unexpected pixel at (\(x), \(y))", file: file, line: line)
        }
    }

    func testEveryDockStyleHasABundledIcon() {
        for option in AppState.appIconOptions {
            XCTAssertNotNil(BrandAssets.appIcon(option.id), option.id)
        }
    }
}
