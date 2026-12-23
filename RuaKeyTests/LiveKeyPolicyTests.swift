import XCTest
@testable import RuaKey

@MainActor
final class LiveKeyPolicyTests: XCTestCase {
    func testMenuBarKeyReceivesUpdatesWithoutHUDAndTracksPreferenceChanges() async {
        let defaults = UserDefaults.standard
        let keys = ["hudVisible", "showMenuBarIcon", "menuBarReadout", "showDockIcon", "appLanguage", "AppleLanguages"]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        let previousApp = RuaKeyAppDelegate.sharedAppState
        defaults.set(true, forKey: "showDockIcon")
        let aggregator = EventAggregator()
        let app = AppState(liveKeyAggregator: aggregator)
        defer {
            RuaKeyAppDelegate.sharedAppState = previousApp
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }

        app.hudVisible = false
        app.typingCompanionEnabled = false
        app.showMenuBarIcon = true
        app.menuBarReadout = .lastKey
        XCTAssertFalse(app.hudStartupCompleted)
        await assertDelivery(false, from: aggregator)
        app.completeHUDStartup()
        XCTAssertNil(app.hudController, "The test host must not create a HUD")
        await assertDelivery(true, from: aggregator)

        app.hudVisible = true
        app.liveKeyLabel = "A"
        app.hudVisible = false
        XCTAssertEqual(app.liveKeyLabel, "A", "Closing HUD must preserve the menu-bar Key readout")
        await assertDelivery(true, from: aggregator)

        app.menuBarReadout = .kpm
        XCTAssertEqual(app.liveKeyLabel, "—")
        await assertDelivery(false, from: aggregator)

        app.menuBarReadout = .lastKey
        await assertDelivery(true, from: aggregator)
        app.showMenuBarIcon = false
        await assertDelivery(false, from: aggregator)

        app.hudVisible = true
        await assertDelivery(true, from: aggregator)
        app.hudVisible = false
        await assertDelivery(false, from: aggregator)

        app.typingCompanionEnabled = true
        XCTAssertFalse(app.needsLiveKeyReadouts)
        XCTAssertEqual(app.liveKeyLabel, "—")
        XCTAssertNil(app.typingCompanionController, "The test host must not open the companion")
        await assertDelivery(true, from: aggregator)
        app.typingCompanionEnabled = false
        await assertDelivery(false, from: aggregator)
    }

    private func assertDelivery(_ enabled: Bool, from aggregator: EventAggregator) async {
        let delivery = expectation(description: enabled ? "live key delivered" : "live key disabled")
        delivery.isInverted = !enabled
        aggregator.onLiveKeyUpdate = { _ in delivery.fulfill() }
        // Unknown Consumer events exercise the display stream without recording counts or text.
        aggregator.ingest(deviceKey: "live-key-policy-test", usagePage: 0x0C, usage: 0x41, isKeyDown: true)
        await fulfillment(of: [delivery], timeout: enabled ? 1 : 0.15)
    }
}
