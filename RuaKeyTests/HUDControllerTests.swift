import XCTest
import AppKit
@testable import RuaKey

final class HUDControllerTests: XCTestCase {
    @MainActor func testHUDSpacesFollowTheFullScreenPreference() throws {
        let app = previewTestApp(hudEnabled: false, briefEnabled: false)
        let controller = HUDController(appState: app)
        defer { controller.close() }
        let panel = try XCTUnwrap(controller.window)
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenNone]))
        XCTAssertFalse(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        controller.setHideInFullScreen(false)
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        XCTAssertFalse(panel.collectionBehavior.contains(.fullScreenNone))
    }

    @MainActor func testHoverExitDuringPreviewCollapseDoesNotReenterRefresh() async throws {
        try await verifyPreviewHoverExit(hudEnabled: true)
        try await verifyPreviewHoverExit(hudEnabled: false)
    }

    @MainActor private func verifyPreviewHoverExit(hudEnabled: Bool) async throws {
        let app = previewTestApp(hudEnabled: hudEnabled, briefEnabled: true)
        var pointer = NSPoint(x: -100_000, y: -100_000)
        let controller = HUDController(appState: app, mouseLocation: { pointer })
        app.hudController = controller
        defer { controller.close(); app.hudController = nil }
        controller.previewBrief(.settingsPreview())
        try await Task.sleep(for: .milliseconds(600))
        let frame = try XCTUnwrap(controller.window).frame
        pointer = NSPoint(x: frame.midX, y: frame.midY)
        controller.syncHoverTimer()
        controller.dismissBriefPreview()
        XCTAssertTrue(controller.isShowingBrief, "Retain the rendered content while it collapses")
        XCTAssertNil(app.briefPresentation.visible)
        // The dismiss button was under the pointer; the shrinking contour moves away.
        pointer = NSPoint(x: -100_000, y: -100_000)
        controller.syncHoverTimer()
        pointer = NSPoint(x: frame.midX, y: frame.midY)
        controller.syncHoverTimer()
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertFalse(controller.isShowingBrief)
        XCTAssertFalse(controller.isPreviewingBrief)
        XCTAssertNil(app.briefPresentation.visible)
        if !hudEnabled { XCTAssertNil(app.hudController) }
    }

    @MainActor func testHoverExitDuringRealBriefCollapseDoesNotReenterRefresh() async throws {
        let app = previewTestApp(hudEnabled: true, briefEnabled: true)
        var pointer = NSPoint(x: -100_000, y: -100_000)
        let controller = HUDController(appState: app, mouseLocation: { pointer })
        app.hudController = controller
        defer { controller.close(); app.hudController = nil }
        let summary = briefFixture()
        app.briefPresentation.receive(.ended(summary, reason: .keyboardSwitch), visibility: app.briefVisibility,
                                      now: ProcessInfo.processInfo.systemUptime)
        app.syncBriefPresentation()
        try await Task.sleep(for: .milliseconds(600))
        let frame = try XCTUnwrap(controller.window).frame
        pointer = NSPoint(x: frame.midX, y: frame.midY)
        controller.syncHoverTimer()
        app.dismissBrief(id: summary.id)
        pointer = NSPoint(x: -100_000, y: -100_000)
        controller.syncHoverTimer()
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertFalse(controller.isShowingBrief)
        XCTAssertNil(app.briefPresentation.visible)
        XCTAssertNil(app.briefTimer)
    }

    @MainActor private func previewTestApp(hudEnabled: Bool, briefEnabled: Bool) -> AppState {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "hudVisible")
        defer {
            if let saved { defaults.set(saved, forKey: "hudVisible") }
            else { defaults.removeObject(forKey: "hudVisible") }
        }
        let app = AppState()
        app.restoringPrefs = true
        app.hudVisible = hudEnabled
        app.briefEnabled = briefEnabled
        app.hudHideInFullScreen = true
        app.restoringPrefs = false
        app.hudDesktopReady = true
        return app
    }

    @MainActor func testPreviewWithHUDAndBriefOffLeavesPreferencesAndSessionUntouched() async throws {
        let defaults = UserDefaults.standard
        let savedHUD = defaults.object(forKey: "hudVisible") as? Bool
        let savedBrief = defaults.object(forKey: "briefEnabled") as? Bool
        let app = previewTestApp(hudEnabled: false, briefEnabled: false)
        XCTAssertFalse(app.hudVisible)
        let epoch = app.briefEpoch
        let controller = HUDController(appState: app)
        app.hudController = controller
        defer { controller.close(); app.hudController = nil }
        let keyWindow = NSApp.keyWindow
        controller.previewBrief(.settingsPreview())
        XCTAssertTrue(controller.isPreviewingBrief)
        XCTAssertTrue(try XCTUnwrap(controller.window).isVisible)
        XCTAssertTrue(NSApp.keyWindow === keyWindow)
        // Replaying must replace the sample, not create an input session or enable features.
        controller.previewBrief(.settingsPreview())
        XCTAssertNil(app.briefPresentation.visible)
        XCTAssertNil(app.briefPresentation.pending)
        XCTAssertEqual(app.briefEpoch, epoch)
        XCTAssertFalse(app.hudVisible)
        XCTAssertFalse(app.briefEnabled)
        XCTAssertEqual(defaults.object(forKey: "hudVisible") as? Bool, savedHUD)
        XCTAssertEqual(defaults.object(forKey: "briefEnabled") as? Bool, savedBrief)
        controller.dismissBriefPreview()
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertFalse(controller.isPreviewingBrief)
        XCTAssertFalse(controller.window!.isVisible)
        XCTAssertNil(app.hudController, "A preview-only HUD must be released after collapse")
    }

    @MainActor func testPreviewRespectsFullScreenAndDoesNotReplayOnReturn() throws {
        let app = previewTestApp(hudEnabled: false, briefEnabled: false)
        let controller = HUDController(appState: app)
        app.hudController = controller
        defer { controller.close(); app.hudController = nil }
        controller.previewBrief(.settingsPreview())
        app.hudFullScreen = true
        controller.refreshBrief()
        XCTAssertFalse(controller.isPreviewingBrief)
        XCTAssertFalse(try XCTUnwrap(controller.window).isVisible)
        XCTAssertNil(app.hudController)
        app.hudFullScreen = false
        controller.refreshBrief()
        XCTAssertFalse(controller.window!.isVisible)
    }

    @MainActor func testPreviewPreservesPendingRealBrief() async throws {
        let app = previewTestApp(hudEnabled: true, briefEnabled: true)
        let real = briefFixture()
        app.briefPresentation.receive(.ended(real, reason: .idle), visibility: app.briefVisibility,
                                      now: ProcessInfo.processInfo.systemUptime)
        let controller = HUDController(appState: app)
        app.hudController = controller
        defer { controller.close(); app.hudController = nil }
        controller.previewBrief(.settingsPreview())
        XCTAssertEqual(app.briefPresentation.pending, real)
        XCTAssertNil(app.briefPresentation.visible)
        controller.dismissBriefPreview()
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(app.briefPresentation.pending, real)
    }

    @MainActor func testHardSuppressionRestoresCompactContourAndOpacity() async throws {
        let keys = ["hudVisible", "hudDodgeCursor", "hudAutoHideSeconds", "hudLayout", "briefEnabled", "hudHideInFullScreen"]
        let defaults = UserDefaults.standard
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer { for key in keys { if let value = saved[key] ?? nil { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) } } }
        let app = AppState()
        app.hudVisible = true; app.hudDesktopReady = true; app.hudDodgeCursor = false
        app.hudAutoHideSeconds = 0; app.hudLayout = .mini
        app.briefEnabled = true; app.hudHideInFullScreen = true
        let controller = HUDController(appState: app)
        defer { controller.close() }
        controller.setShown(true)
        let compactSize = try XCTUnwrap(controller.window).frame.size
        let keyWindow = NSApp.keyWindow
        app.briefPresentation.receive(.ended(briefFixture(), reason: .keyboardSwitch), visibility: app.briefVisibility, now: 0)
        controller.refreshBrief()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertGreaterThan(controller.window!.frame.width, compactSize.width)
        XCTAssertTrue(NSApp.keyWindow === keyWindow, "A Brief must not steal keyboard focus")
        app.hudFullScreen = true
        app.briefPresentation.updateVisibility(app.briefVisibility, now: 1)
        controller.refreshBrief()
        XCTAssertFalse(controller.window!.isVisible)
        app.hudFullScreen = false
        controller.refreshBrief()
        XCTAssertTrue(controller.window!.isVisible)
        XCTAssertEqual(controller.window!.frame.width, compactSize.width, accuracy: 0.5)
        XCTAssertEqual(controller.window!.frame.height, compactSize.height, accuracy: 0.5)
        XCTAssertEqual(controller.compactContentOpacity, 1)
    }
}
