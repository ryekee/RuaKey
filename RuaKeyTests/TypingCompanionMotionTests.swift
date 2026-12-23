import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import RuaKey

final class TypingCompanionMotionTests: XCTestCase {
    func testAllLayoutsPreserveKeyCountClustersSpacebarAndOrientation() throws {
        for layout in KBLayouts.all {
            let keyboard = CompanionKeyboard(layout: layout)
            let expectedKeys = layout.clusters.flatMap(\.keys).count
            XCTAssertEqual(keyboard.keyCount, expectedKeys, layout.id)
            XCTAssertEqual(keyboard.layoutSpec.id, layout.id)
            XCTAssertEqual(keyboard.layoutSpec.clusters.count, layout.clusters.count, layout.id)
            XCTAssertEqual(keyboard.layoutSpec.clusters.flatMap(\.keys).count, expectedKeys, layout.id)

            let spaceIdx = try XCTUnwrap(keyboard.keyIndex(page: 0x07, usage: 0x2C), layout.id)
            let letterAIdx = try XCTUnwrap(keyboard.keyIndex(page: 0x07, usage: 0x04), layout.id)
            let letterPIdx = try XCTUnwrap(keyboard.keyIndex(page: 0x07, usage: 0x13), layout.id)

            let spacePos = try XCTUnwrap(keyboard.normalizedPosition(forKeyIndex: spaceIdx))
            let aPos = try XCTUnwrap(keyboard.normalizedPosition(forKeyIndex: letterAIdx))
            let pPos = try XCTUnwrap(keyboard.normalizedPosition(forKeyIndex: letterPIdx))

            // Dog faces the board: spacebar is nearest the dog (smaller ny),
            // user-left keys (A) sit on screen-right (larger nx than P).
            XCTAssertLessThan(spacePos.y, aPos.y, layout.id)
            XCTAssertGreaterThan(aPos.x, pPos.x, layout.id)

            let flatSpecs = keyboard.layoutSpec.clusters.flatMap(\.keys)
            XCTAssertEqual(flatSpecs.map(\.i), Array(0..<expectedKeys), layout.id)
            XCTAssertTrue(flatSpecs[spaceIdx].space, layout.id)
            XCTAssertFalse(flatSpecs[letterAIdx].space, layout.id)
            XCTAssertFalse(flatSpecs[letterAIdx].control, layout.id)
        }

        let mac = CompanionKeyboard(layout: KBLayouts.macbook)
        XCTAssertEqual(mac.keyIndex(page: 0x0C, usage: 0x70), mac.keyIndex(page: 0x07, usage: 0x3A))
        XCTAssertNil(CompanionKeyboard(layout: KBLayouts.hhkb).keyIndex(page: 0x07, usage: 0x3A))
    }

    func testSerializedLayoutSpecContainsOnlyGeometryAndZeroKeyLabels() throws {
        let forbiddenFields = Set(["label", "help", "usage", "page", "altPage", "altUsage", "text", "char"])
        for layout in KBLayouts.all {
            let keyboard = CompanionKeyboard(layout: layout)
            let json = keyboard.layoutSpecJSON()
            let data = try XCTUnwrap(json.data(using: .utf8))
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(root["id"] as? String, layout.id)

            let clusters = try XCTUnwrap(root["clusters"] as? [[String: Any]])
            XCTAssertEqual(clusters.count, layout.clusters.count)
            for cluster in clusters {
                let keys = try XCTUnwrap(cluster["keys"] as? [[String: Any]])
                for key in keys {
                    XCTAssertEqual(Set(key.keys), Set(["i", "x", "y", "w", "h", "control", "space"]), layout.id)
                    XCTAssertTrue(forbiddenFields.isDisjoint(with: Set(key.keys)), layout.id)
                }
            }

            // Ensure no human-readable key labels or help strings leak into the serialized payload.
            for forbiddenSnippet in ["Brightness", "Spotlight", "Escape", "Backspace", "Return", "Space"] {
                XCTAssertFalse(json.contains(forbiddenSnippet), "\(layout.id) leaked \(forbiddenSnippet)")
            }
        }
    }

    @MainActor
    func testAnimatorTranslatesInputToPrivacySafeCommandsAndRespectsLifecycle() throws {
        let animator = TypingCompanionAnimator(layout: KBLayouts.macbook)
        var commands: [TypingCompanionCommand] = []
        animator.commandSink = { commands.append($0) }

        // Hidden animator must drop live input events.
        animator.pressKey(page: 0x07, usage: 0x04)
        animator.press(.trackpad)
        animator.lookToward(CGVector(dx: 0.5, dy: -0.5))
        XCTAssertTrue(commands.isEmpty)

        animator.setVisible(true)
        defer { animator.setVisible(false) }

        // Key press translates HID (page, usage) -> opaque integer index only.
        let expectedF1 = try XCTUnwrap(animator.keyboard.keyIndex(page: 0x07, usage: 0x3A))
        animator.pressKey(page: 0x0C, usage: 0x70) // MacBook Brightness- alt code maps to F1 index
        XCTAssertEqual(commands.last, .pressKey(expectedF1))

        // Changing layout to HHKB (no F-row) drops F1 and rebinds A to HHKB's index.
        animator.setLayout(KBLayouts.hhkb)
        commands.removeAll()
        animator.pressKey(page: 0x07, usage: 0x3A)
        XCTAssertTrue(commands.isEmpty)
        let expectedHHKBA = try XCTUnwrap(animator.keyboard.keyIndex(page: 0x07, usage: 0x04))
        animator.pressKey(page: 0x07, usage: 0x04)
        XCTAssertEqual(commands, [.pressKey(expectedHHKBA)])

        // Trackpad emits abstract `.trackpad` without raw click coordinates.
        commands.removeAll()
        animator.press(.trackpad)
        XCTAssertEqual(commands, [.trackpad])

        // Pointer direction is clamped to [-1, 1] and handles non-finite inputs safely.
        commands.removeAll()
        animator.lookToward(CGVector(dx: 420.0, dy: -999.0))
        XCTAssertEqual(commands.last, .pointer(dx: 1.0, dy: -1.0))
        animator.lookToward(CGVector(dx: CGFloat.nan, dy: CGFloat.infinity))
        XCTAssertEqual(commands.last, .pointer(dx: 0.0, dy: 0.0))

        // Reduce motion suppresses pointer gaze updates.
        commands.removeAll()
        animator.setReduceMotion(true)
        animator.lookToward(CGVector(dx: 0.8, dy: -0.4))
        XCTAssertTrue(commands.isEmpty)
    }

    @MainActor
    func testNormalizedCursorDirectionNeverExposesRawScreenPixels() {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let panel = CGRect(x: 2264, y: 16, width: 280, height: 201.25)

        let farUpRight = TypingCompanionController.normalizedCursorDirection(
            cursor: NSPoint(x: 99_999, y: 99_999),
            panelFrame: panel,
            screenFrame: display
        )
        XCTAssertGreaterThan(farUpRight.dx, 0.99)
        XCTAssertLessThanOrEqual(farUpRight.dx, 1.0)
        XCTAssertLessThan(farUpRight.dy, -0.99)
        XCTAssertGreaterThanOrEqual(farUpRight.dy, -1.0)

        let farDownLeft = TypingCompanionController.normalizedCursorDirection(
            cursor: NSPoint(x: -99_999, y: -99_999),
            panelFrame: panel,
            screenFrame: display
        )
        XCTAssertLessThan(farDownLeft.dx, -0.99)
        XCTAssertGreaterThanOrEqual(farDownLeft.dx, -1.0)
        XCTAssertGreaterThan(farDownLeft.dy, 0.99)
        XCTAssertLessThanOrEqual(farDownLeft.dy, 1.0)

        // Far-half screen cursor movement must keep ample dynamic range for trackpad gliding.
        let leftEdge = TypingCompanionController.normalizedCursorDirection(
            cursor: NSPoint(x: 120, y: 800),
            panelFrame: panel,
            screenFrame: display
        )
        let centerScreen = TypingCompanionController.normalizedCursorDirection(
            cursor: NSPoint(x: 1280, y: 800),
            panelFrame: panel,
            screenFrame: display
        )
        XCTAssertLessThan(leftEdge.dx, centerScreen.dx - 0.15)
        XCTAssertGreaterThan(leftEdge.dx, -1.0)
        XCTAssertLessThan(centerScreen.dx, 0.0)
    }

    @MainActor
    func testPointerMovementKeepsBuddyAwakeAndEmitsNormalizedDirections() async throws {
        _ = try XCTUnwrap(NSScreen.screens.first)
        var now = 200.0
        var pointer = NSPoint(x: 120, y: 400)
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = TypingCompanionController(
            corner: .bottomRight,
            dodgeCursor: false,
            autoHideSeconds: 3,
            mouseLocation: { pointer },
            uptime: { now }
        )
        defer { controller.setShown(false) }
        controller.setPointerTracking(true)
        controller.setShown(true)

        let panel = try XCTUnwrap(NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) } as? NSPanel)
        XCTAssertTrue(panel.isVisible)

        // Advance time near idle threshold, then move cursor without clicking: activity refreshes.
        now = 202.5
        pointer = NSPoint(x: 640, y: 720)
        try await Task.sleep(for: .milliseconds(120))
        now = 204.5
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(panel.isVisible, "Cursor movement while visible should keep auto-hide awake.")

        // Once pointer stops moving past autoHideSeconds, panel hides cleanly.
        now = 207.0
        try await expectVisibility(false, of: panel)
    }

    @MainActor
    func testPointerMovementAndScrollWakeAnAutoHiddenBuddy() async throws {
        _ = try XCTUnwrap(NSScreen.screens.first)
        var now = 100.0
        var pointer = NSPoint(x: 120, y: 400)
        var scrollCount: UInt32 = 0
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = TypingCompanionController(
            corner: .bottomRight, dodgeCursor: false, autoHideSeconds: 3,
            mouseLocation: { pointer }, scrollEventCount: { scrollCount }, uptime: { now }
        )
        controller.setPointerTracking(true)
        controller.setShown(true)
        defer { controller.setShown(false) }
        let panel = try XCTUnwrap(NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) })

        now = 103.1
        try await expectVisibility(false, of: panel)
        pointer.x += 30
        try await expectVisibility(true, of: panel)

        now = 106.2
        try await expectVisibility(false, of: panel)
        scrollCount += 1
        try await expectVisibility(true, of: panel)

        now = 109.3
        try await expectVisibility(false, of: panel)
        controller.setPointerTracking(false)
        pointer.x += 30
        scrollCount += 1
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(panel.isVisible)
    }

    func testStaticFallbackLoadsSeatedImageWithRedCollar() throws {
        let image = try XCTUnwrap(ShibaStaticFallback.seatedImage)
        XCTAssertEqual(image.width, 280)
        XCTAssertEqual(image.height, 250)

        let bytesPerRow = image.width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * image.height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: &pixels,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

        var blueCollarPixels = 0
        var redCollarPixels = 0
        for y in 116...138 {
            for x in 110...172 {
                let offset = (y * image.width + x) * 4
                let a = Int(pixels[offset + 3])
                guard a > 20 else { continue }
                let r = Int(pixels[offset]) * 255 / a
                let g = Int(pixels[offset + 1]) * 255 / a
                let b = Int(pixels[offset + 2]) * 255 / a
                if b > r + 12 { blueCollarPixels += 1 }
                if r > 130 && r - b > 60 && r - g > 50 { redCollarPixels += 1 }
            }
        }
        XCTAssertEqual(blueCollarPixels, 0, "Boot fallback should have no leftover blue collar pixels.")
        XCTAssertGreaterThan(redCollarPixels, 100, "Boot fallback should render the recolored red collar.")
    }

    @MainActor
    func testLocalThreeScenePresentsOfflineAndEnforcesPrivacyContract() async throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let panel = NSPanel(contentRect: CGRect(x: screen.visibleFrame.minX, y: screen.visibleFrame.minY,
                                              width: 320, height: 230),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let animator = TypingCompanionAnimator(layout: KBLayouts.macbook)
        animator.setVisible(true)
        defer { animator.setVisible(false) }

        let host = NSHostingView(rootView: ShibaThreeView(animator: animator, showsStaticFallback: false))
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        func metalView(in view: NSView) -> ShibaMetalHostingView? {
            (view as? ShibaMetalHostingView) ?? view.subviews.lazy.compactMap { metalView(in: $0) }.first
        }
        func webView(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
        }

        for _ in 0..<60 {
            if let metal = metalView(in: host), let renderer = metal.renderer {
                XCTAssertNil(webView(in: host), "Native Metal companion must not spawn any WKWebView.")
                XCTAssertGreaterThanOrEqual(renderer.rig.boneCount, 16)

                renderer.setLayout(CompanionKeyboard(layout: KBLayouts.alice).layoutSpec)
                renderer.setLayout(CompanionKeyboard(layout: KBLayouts.macbook).layoutSpec)
                renderer.handle(.pressKey(0))
                renderer.handle(.trackpad)
                renderer.handle(.pointer(dx: 0.5, dy: -0.5))

                let pixels = try XCTUnwrap(renderer.renderOffscreen(width: 640, height: 460, dt: 1.0 / 60.0))
                XCTAssertEqual(pixels[3], 0, "Top-left background pixel must remain transparent.")
                var opaqueCount = 0
                for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] > 220 {
                    opaqueCount += 1
                }
                XCTAssertGreaterThan(opaqueCount, 5000, "Native Metal scene should render visible Shiba and desk geometry.")
                if let dumpPath = ProcessInfo.processInfo.environment["RUAKEY_DUMP_METAL_PNG"] {
                    Self.writeBGRAAsPNG(pixels, width: 640, height: 460, to: dumpPath)
                }
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The Buddy panel did not mount the native Metal ShibaMetalHostingView.")
    }

    private static func writeBGRAAsPNG(_ bgra: [UInt8], width: Int, height: Int, to path: String) {
        var rgba = bgra
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let b = rgba[i]
            rgba[i] = rgba[i + 2]
            rgba[i + 2] = b
        }
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &rgba, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let img = ctx.makeImage()
        else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    @MainActor
    func testNativeMetalActiveCPUBudget() throws {
        guard ProcessInfo.processInfo.environment["RUAKEY_RUN_METAL_BENCH"] == "1" else { return }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let panel = NSPanel(
            contentRect: CGRect(x: screen.visibleFrame.minX, y: screen.visibleFrame.minY, width: 280, height: 201),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let metalView = ShibaMetalHostingView(frame: CGRect(x: 0, y: 0, width: 280, height: 201))
        panel.contentView = metalView
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        let renderer = try XCTUnwrap(ShibaMetalRenderer(layout: CompanionKeyboard(layout: KBLayouts.macbook).layoutSpec))
        let layer = try XCTUnwrap(metalView.layer as? CAMetalLayer)
        layer.device = renderer.shared.device
        layer.drawableSize = CGSize(width: 560, height: 402)
        layer.contentsScale = 2.0

        func threadCPUMicroseconds() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) * 1_000_000.0 + Double(ts.tv_nsec) / 1_000.0
        }

        // Warmup 30 frames
        for i in 0 ..< 30 {
            renderer.handle(.pressKey(i % 40))
            _ = renderer.render(to: layer, dt: 1.0 / 60.0)
        }

        let frames = 300 // 5 seconds at 60 FPS
        // Scenario 0: Pure CPU simulation + Metal encoding (no VSync stall on nextDrawable)
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: 560, height: 402, mipmapped: false
        )
        texDesc.usage = [.renderTarget]
        texDesc.storageMode = .private
        let offTex = try XCTUnwrap(renderer.shared.device.makeTexture(descriptor: texDesc))

        let ts0 = threadCPUMicroseconds()
        for f in 0 ..< frames {
            if f % 10 == 0 { renderer.handle(.pressKey((f / 10) % 50)) }
            renderer.renderToTexture(offTex, dt: 1.0 / 60.0)
        }
        let pureTypingUs = (threadCPUMicroseconds() - ts0) / Double(frames)
        let pureTypingPct = (pureTypingUs * 60.0) / 1_000_000.0 * 100.0

        let ts1 = threadCPUMicroseconds()
        for f in 0 ..< frames {
            if f % 2 == 0 {
                let phase = Double(f) * 0.1
                renderer.handle(.pointer(dx: sin(phase), dy: cos(phase) * 0.6))
            }
            renderer.renderToTexture(offTex, dt: 1.0 / 60.0)
        }
        let purePointerUs = (threadCPUMicroseconds() - ts1) / Double(frames)
        let purePointerPct = (purePointerUs * 60.0) / 1_000_000.0 * 100.0

        // Scenario 1: Typing every 165 ms (~every 10 frames) with live CAMetalLayer present
        let t0 = threadCPUMicroseconds()
        for f in 0 ..< frames {
            if f % 10 == 0 { renderer.handle(.pressKey((f / 10) % 50)) }
            _ = renderer.render(to: layer, dt: 1.0 / 60.0)
        }
        let typingUsPerFrame = (threadCPUMicroseconds() - t0) / Double(frames)
        let typingCPUPct = (typingUsPerFrame * 60.0) / 1_000_000.0 * 100.0

        // Scenario 2: Pointer updated at 24 Hz (~every 2.5 frames) with live CAMetalLayer present
        let t1 = threadCPUMicroseconds()
        for f in 0 ..< frames {
            if f % 2 == 0 {
                let phase = Double(f) * 0.1
                renderer.handle(.pointer(dx: sin(phase), dy: cos(phase) * 0.6))
            }
            _ = renderer.render(to: layer, dt: 1.0 / 60.0)
        }
        let pointerUsPerFrame = (threadCPUMicroseconds() - t1) / Double(frames)
        let pointerCPUPct = (pointerUsPerFrame * 60.0) / 1_000_000.0 * 100.0

        print(String(format: "[METAL_BENCH] pure_typing: %.1f us/frame (%.3f%% CPU @ 60fps, %.1fx vs 21.1%%)",
                     pureTypingUs, pureTypingPct, 21.1 / max(0.0001, pureTypingPct)))
        print(String(format: "[METAL_BENCH] pure_pointer: %.1f us/frame (%.3f%% CPU @ 60fps, %.1fx vs 24.9%%)",
                     purePointerUs, purePointerPct, 24.9 / max(0.0001, purePointerPct)))
        print(String(format: "[METAL_BENCH] layer_typing: %.1f us/frame (%.3f%% CPU @ 60fps, %.1fx vs 21.1%%)",
                     typingUsPerFrame, typingCPUPct, 21.1 / max(0.0001, typingCPUPct)))
        print(String(format: "[METAL_BENCH] layer_pointer: %.1f us/frame (%.3f%% CPU @ 60fps, %.1fx vs 24.9%%)",
                     pointerUsPerFrame, pointerCPUPct, 24.9 / max(0.0001, pointerCPUPct)))
    }

    @MainActor
    func testAllAnchorsStayOnAnOffsetDisplayAndFitSmallerScreens() {
        let display = CGRect(x: -1000, y: 30, width: 920, height: 480)
        let frames = AppState.HUDCorner.allCases.map { TypingCompanionController.frame(in: display, corner: $0) }
        XCTAssertEqual(Set(frames.map(\.origin.x)).count, 3)
        XCTAssertEqual(Set(frames.map(\.origin.y)).count, 2)
        XCTAssertTrue(frames.allSatisfy { display.contains($0) })

        let smaller = CGRect(x: 0, y: 0, width: 280, height: 194)
        let fitted = TypingCompanionController.frame(in: smaller, corner: .bottomRight)
        XCTAssertTrue(smaller.contains(fitted))
        XCTAssertEqual(fitted.width / fitted.height, 320 / 230.0, accuracy: 0.001)
    }

    @MainActor
    func testPanelOrdersInWithoutActivationAndRemainsClickThrough() async throws {
        _ = try XCTUnwrap(NSScreen.screens.first)
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        let previousKeyWindow = NSApp.keyWindow
        let controller = TypingCompanionController(corner: .bottomRight, dodgeCursor: false)
        defer { controller.setShown(false) }
        controller.setShown(true)

        let panel = try XCTUnwrap(NSApp.windows
            .first { !existing.contains(ObjectIdentifier($0)) } as? NSPanel)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertTrue(NSApp.keyWindow === previousKeyWindow)

        let content = try XCTUnwrap(panel.contentView)
        func findMetalView(in view: NSView) -> ShibaMetalHostingView? {
            (view as? ShibaMetalHostingView) ?? view.subviews.lazy.compactMap { findMetalView(in: $0) }.first
        }
        var alpha: CGFloat = 0
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(25))
            if let metal = findMetalView(in: content), metal.hasRenderedFirstFrame, let renderer = metal.renderer,
               let pixels = renderer.renderOffscreen(width: 320, height: 230, dt: 0) {
                let x = Int(320.0 * 0.50)
                let y = Int(230.0 * 0.45)
                alpha = CGFloat(pixels[(y * 320 + x) * 4 + 3]) / 255.0
                if alpha > 0.9 { break }
            }
        }
        XCTAssertGreaterThan(alpha, 0.9, "The transparent panel must composite the dog's first frame.")

        let frame = panel.frame
        controller.setCorner(.topLeft)
        XCTAssertNotEqual(panel.frame, frame)
        controller.setShown(false)
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    func testBuddyHidesOnHoverAndReturnsOnlyWhenStillEnabled() async throws {
        _ = try XCTUnwrap(NSScreen.screens.first)
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        let outside = NSPoint(x: -100_000, y: -100_000)
        var hovering = false
        var panelRef: NSWindow?
        let controller = TypingCompanionController(corner: .bottomRight, mouseLocation: {
            if hovering, let frame = panelRef?.frame {
                return NSPoint(x: frame.midX, y: frame.midY)
            }
            return outside
        })
        defer { controller.setShown(false) }
        controller.setShown(true)
        let panel = try XCTUnwrap(NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) } as? NSPanel)
        panelRef = panel
        XCTAssertTrue(panel.isVisible)

        hovering = true
        try await expectVisibility(false, of: panel)
        hovering = false
        try await expectVisibility(true, of: panel)

        hovering = true
        try await expectVisibility(false, of: panel)
        controller.setDodgeCursor(false)
        XCTAssertTrue(panel.isVisible)
        controller.setDodgeCursor(true)
        XCTAssertFalse(panel.isVisible)
        controller.setShown(false)
        hovering = false
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    private func expectVisibility(_ visible: Bool, of panel: NSWindow) async throws {
        for _ in 0..<24 where panel.isVisible != visible {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(panel.isVisible, visible)
    }

    @MainActor
    func testBuddyAutoHideWakesOnKeyboardAndMouseInput() async throws {
        var now = 100.0
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = TypingCompanionController(corner: .bottomRight, dodgeCursor: false,
                                                    autoHideSeconds: 3, uptime: { now })
        defer { controller.setShown(false) }
        controller.setShown(true)
        let panel = try XCTUnwrap(NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) })
        XCTAssertTrue(panel.isVisible)
        now = 103.1
        try await expectVisibility(false, of: panel)
        controller.pressKey(page: 7, usage: 0x04)
        XCTAssertTrue(panel.isVisible)
        now = 106.2
        try await expectVisibility(false, of: panel)
        controller.press(.trackpad)
        XCTAssertTrue(panel.isVisible)
        now = 109.3
        try await expectVisibility(false, of: panel)
        controller.setAutoHideSeconds(0)
        XCTAssertTrue(panel.isVisible)
    }

    @MainActor
    func testBuddySpacesFollowTheFullScreenPreference() throws {
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = TypingCompanionController(corner: .bottomRight, dodgeCursor: false)
        defer { controller.setShown(false) }
        controller.setShown(true)
        let panel = try XCTUnwrap(NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) })
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenNone]))
        XCTAssertFalse(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        controller.setHideInFullScreen(false)
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]))
        XCTAssertFalse(panel.collectionBehavior.contains(.fullScreenNone))
    }

    @MainActor
    func testAutoHiddenBuddyDoesNotWakeOverFullScreenVideo() async throws {
        _ = try XCTUnwrap(NSScreen.screens.first)
        var now = 100.0
        var pointer = NSPoint(x: 120, y: 400)
        var scrollCount: UInt32 = 0
        var fullScreenVideo = false
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = TypingCompanionController(
            corner: .bottomRight, dodgeCursor: false, autoHideSeconds: 3,
            mouseLocation: { pointer }, scrollEventCount: { scrollCount },
            isFullScreen: { includeForegroundWindow in includeForegroundWindow && fullScreenVideo },
            uptime: { now }
        )
        controller.setPointerTracking(true)
        controller.setShown(true)
        defer { controller.setShown(false) }
        let panel = try XCTUnwrap(NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) })
        XCTAssertTrue(panel.isVisible)

        now = 103.1
        try await expectVisibility(false, of: panel)
        fullScreenVideo = true
        controller.pressKey(page: 7, usage: 0x2C)
        controller.press(.trackpad)
        XCTAssertFalse(panel.isVisible)
        pointer.x += 30
        scrollCount += 1
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(panel.isVisible)

        controller.setHideInFullScreen(false)
        XCTAssertTrue(panel.isVisible)
    }

    @MainActor
    func testOverlayDisplayPrefersTheFocusedWindowAcrossOffsetScreens() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1440, height: 900),
            CGRect(x: -1024, y: 150, width: 1024, height: 768)
        ]
        XCTAssertEqual(OverlayScreenTarget.targetIndex(windowCenter: CGPoint(x: -500, y: 350),
                       primaryHeight: 900, pointer: CGPoint(x: 300, y: 400), screenFrames: screens), 1)
        XCTAssertEqual(OverlayScreenTarget.targetIndex(windowCenter: nil,
                       primaryHeight: 900, pointer: CGPoint(x: -500, y: 550), screenFrames: screens), 1)
        XCTAssertTrue(OverlayScreenTarget.fillsDisplay(
            windowBounds: CGRect(x: -1024, y: -18, width: 1024, height: 768), primaryHeight: 900, display: screens[1]))
        XCTAssertFalse(OverlayScreenTarget.fillsDisplay(
            windowBounds: CGRect(x: -1024, y: 10, width: 1024, height: 716), primaryHeight: 900, display: screens[1]))
        XCTAssertTrue(OverlayScreenTarget.fillsDisplay(windowBounds: CGRect(x: -2056, y: 434, width: 2056, height: 1290),
            primaryHeight: 2160, display: CGRect(x: -2056, y: 436, width: 2056, height: 1329), safeTopInset: 39))
    }

    @MainActor
    func testBuddyMovesItsLivePanelToASecondaryDisplay() throws {
        let screens = NSScreen.screens
        let primary = try XCTUnwrap(screens.first)
        guard let secondary = screens.dropFirst().first else { throw XCTSkip("Requires two displays.") }
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = TypingCompanionController(corner: .bottomRight, dodgeCursor: false)
        defer { controller.setShown(false) }
        controller.setShown(true)
        let panel = try XCTUnwrap(NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) })
        controller.follow(screen: primary)
        XCTAssertEqual(panel.screen?.frame, primary.frame)
        controller.follow(screen: secondary)
        XCTAssertEqual(panel.screen?.frame, secondary.frame)
        controller.setCorner(.topLeft)
        let expected = TypingCompanionController.frame(in: secondary.visibleFrame, corner: .topLeft).origin
        XCTAssertEqual(panel.frame.origin.x, expected.x, accuracy: 1)
        XCTAssertEqual(panel.frame.origin.y, expected.y, accuracy: 1)
    }
}
