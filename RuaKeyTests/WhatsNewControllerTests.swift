import AppKit
import SwiftUI
import XCTest
@testable import RuaKey

@MainActor
final class WhatsNewControllerTests: XCTestCase {
    private let key = "whatsNewLastShownBuild"

    private func withController(last: Int?, _ test: (WhatsNewController, UserDefaults) throws -> Void) throws {
        let suite = "RuaKey.WhatsNewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        if let last { defaults.set(last, forKey: key) }
        let controller = WhatsNewController(defaults: defaults)
        defer {
            controller.panel?.close()
            defaults.removePersistentDomain(forName: suite)
        }
        try test(controller, defaults)
    }

    func testSparkleRestartShowsOneIndependentPanelAndAcknowledgesOnDismissal() throws {
        try withController(last: 54) { controller, defaults in
            let policy = NSApp.activationPolicy()
            let active = NSApp.isActive
            let mainWindow = NSApp.mainWindow
            controller.handleLaunch(.updateRestart, current: 55)
            let panel = try XCTUnwrap(controller.panel)
            let content = try XCTUnwrap(panel.contentView as? NSHostingView<WhatsNewView>).rootView
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(panel.hidesOnDeactivate)
            XCTAssertEqual(NSApp.activationPolicy(), policy)
            XCTAssertEqual(NSApp.isActive, active)
            XCTAssertTrue(NSApp.mainWindow === mainWindow)
            XCTAssertEqual(content.fromVersion, "1.6.0")
            XCTAssertEqual(content.toVersion, "1.6.1")
            XCTAssertEqual(content.sections.map(\.kind), ["new", "improved", "fixed"])
            XCTAssertTrue(controller.hasUnread)
            XCTAssertEqual(defaults.integer(forKey: key), 54)

            controller.showCurrent()
            XCTAssertTrue(controller.panel === panel)
            XCTAssertEqual(defaults.integer(forKey: key), 54)
            content.onOK()
            XCTAssertNil(controller.panel)
            XCTAssertFalse(controller.hasUnread)
            XCTAssertEqual(defaults.integer(forKey: key), 55)

            let next = WhatsNewController(defaults: defaults)
            defer { next.panel?.close() }
            next.handleLaunch(.foreground, current: 55)
            XCTAssertNil(next.panel)
            next.showCurrent()
            let manual = try XCTUnwrap(next.panel?.contentView as? NSHostingView<WhatsNewView>)
            XCTAssertNil(manual.rootView.fromVersion)
            XCTAssertFalse(next.hasUnread)
        }
    }

    func testManualUpgradeCombinesUnreadVersionsAndDoesNotAdvanceWhenHidden() throws {
        try withController(last: 53) { controller, defaults in
            controller.handleLaunch(.foreground, current: 55)
            let panel = try XCTUnwrap(controller.panel)
            let content = try XCTUnwrap(panel.contentView as? NSHostingView<WhatsNewView>).rootView
            XCTAssertEqual(content.fromVersion, "1.5.1")
            XCTAssertEqual(content.toVersion, "1.6.1")
            let entries = WhatsNew.load().filter { [54, 55].contains($0.build) }
            XCTAssertEqual(entries.count, 2)
            XCTAssertEqual(content.sections.flatMap(\.lines).count, entries.flatMap(\.sections).flatMap(\.items).count)
            panel.orderOut(nil)
            XCTAssertEqual(defaults.integer(forKey: key), 53)
            controller.showCurrent()
            XCTAssertTrue(panel.isVisible)
            panel.close()
            XCTAssertEqual(defaults.integer(forKey: key), 55)
        }
    }

    func testLoginDefersUntilMainWindowOpens() throws {
        try withController(last: 54) { controller, defaults in
            controller.handleLaunch(.login, current: 55)
            XCTAssertNil(controller.panel)
            XCTAssertTrue(controller.hasUnread)
            XCTAssertEqual(defaults.integer(forKey: key), 54)
            controller.showPendingIfNeeded()
            let panel = try XCTUnwrap(controller.panel)
            XCTAssertTrue(panel.isVisible)
            controller.showPendingIfNeeded()
            XCTAssertTrue(controller.panel === panel)
            panel.close()
            controller.showPendingIfNeeded()
            XCTAssertNil(controller.panel)
            XCTAssertFalse(controller.hasUnread)
        }
    }

    func testFirstLaunchEmptyUpdateAndDowngradeStaySilent() throws {
        try withController(last: nil) { controller, defaults in
            controller.handleLaunch(.foreground, current: 54)
            XCTAssertNil(controller.panel)
            XCTAssertEqual(defaults.integer(forKey: key), 54)
            let empty = WhatsNewVersion(version: "1.6.1", build: 55, sections: [])
            controller.handleLaunch(.updateRestart, current: 55, versions: [empty])
            XCTAssertNil(controller.panel)
            XCTAssertEqual(defaults.integer(forKey: key), 55)
            controller.handleLaunch(.foreground, current: 54)
            XCTAssertFalse(controller.hasUnread)
            XCTAssertNil(controller.panel)
            XCTAssertEqual(defaults.integer(forKey: key), 55)
        }
    }
}
