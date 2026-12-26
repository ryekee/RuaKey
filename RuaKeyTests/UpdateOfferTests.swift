import AppKit
import Sparkle
import SwiftUI
import XCTest
@testable import RuaKey

@MainActor
final class UpdateOfferTests: XCTestCase {
    func testEachChoiceEndsSessionExactlyOnce() throws {
        let driver = UpdateDriver(hostBundle: .main, delegate: nil)
        defer { driver.dismissUpdateInstallation() }
        for choice in [SPUUserUpdateChoice.skip, .dismiss, .install] {
            var replies: [SPUUserUpdateChoice] = []
            driver.present(installed: "1.6.3", available: "1.7.0", notes: "• New installer", activate: false) {
                replies.append($0)
            }
            let view = try XCTUnwrap(driver.panel?.contentView as? NSHostingView<UpdateOffer>)
            XCTAssertEqual(view.rootView.available, "1.7.0")
            XCTAssertEqual(view.rootView.notes, "• New installer")
            view.rootView.choose(choice)
            view.rootView.choose(.dismiss)
            XCTAssertEqual(replies, [choice])
            XCTAssertNil(driver.panel)
        }
    }

    func testClosingDefersAndCancellationClearsPendingReply() throws {
        let driver = UpdateDriver(hostBundle: .main, delegate: nil)
        var replies: [SPUUserUpdateChoice] = []
        driver.present(installed: "1", available: "2", notes: "", activate: false) { replies.append($0) }
        let small = try XCTUnwrap(driver.panel)
        small.performClose(nil)
        XCTAssertEqual(replies, [.dismiss])
        let notes = String(repeating: "• A change in this version.\n", count: 60)
        driver.present(installed: "1", available: "2", notes: notes, activate: false) { replies.append($0) }
        let large = try XCTUnwrap(driver.panel)
        XCTAssertLessThanOrEqual(large.frame.height - small.frame.height, 245)
        driver.dismissUpdateInstallation()
        XCTAssertNil(driver.panel)
        XCTAssertFalse(large.isVisible)
        XCTAssertEqual(replies, [.dismiss])
    }
}
