import XCTest
@testable import RuaKey

@MainActor
final class SettingsIdentityTests: XCTestCase {
    func testAssignmentToCurrentIdentityShortCircuitsBeforeConflictCheck() {
        let incoming = deviceRow(key: "incoming", vendorID: 0x1111, productID: 0x2222, identityID: "desk")
        let conflictingMember = deviceRow(key: "member", vendorID: 0xAAAA, productID: 0xBBBB, identityID: "desk")

        let decision = KeyboardIdentitySettingsActions.assignmentDecision(
            incoming: incoming,
            targetIdentityID: "desk",
            targetMembers: [conflictingMember]
        )

        XCTAssertEqual(decision, .noOp)
    }

    func testAssignmentToDifferentIdentityRequiresConfirmationForAllVIDPIDConflicts() {
        let incoming = deviceRow(key: "incoming", vendorID: 0x1111, productID: 0x2222, identityID: nil)
        let sameVID = deviceRow(key: "same-vid", vendorID: 0x1111, productID: 0x9999, identityID: "desk")
        let samePID = deviceRow(key: "same-pid", vendorID: 0x9999, productID: 0x2222, identityID: "desk")
        let conflict = deviceRow(key: "conflict", vendorID: 0xAAAA, productID: 0xBBBB, identityID: "desk")

        let decision = KeyboardIdentitySettingsActions.assignmentDecision(
            incoming: incoming,
            targetIdentityID: "desk",
            targetMembers: [sameVID, samePID, conflict]
        )

        XCTAssertEqual(decision, .confirm([conflict]))
    }

    func testRiskPromptPresentsIncomingKeyboardBeforeConflictingMembers() {
        let incoming = deviceRow(key: "incoming", vendorID: 0x1111, productID: 0x2222, identityID: nil)
        let conflicts = (0..<4).map { index in
            deviceRow(
                key: "conflict-\(index)",
                vendorID: 0xAAAA + index,
                productID: 0xBBBB + index,
                identityID: "desk"
            )
        }

        let prompt = KeyboardIdentityAssignmentPrompt(incoming: incoming, conflicts: conflicts)

        XCTAssertEqual(prompt.incomingLine, "incoming (VID 0x1111, PID 0x2222)")
        XCTAssertEqual(prompt.visibleConflictLines.count, 3)
        XCTAssertEqual(prompt.visibleConflictLines.first, "conflict-0 (VID 0xAAAA, PID 0xBBBB)")
        XCTAssertEqual(prompt.remainingConflictCount, 1)
    }

    func testIdentitySummaryMetadataUsesMultipleFlagsInsteadOfRepresentativeValues() {
        let identity = KeyboardIdentitySectionRow(
            id: "desk",
            displayName: "Desk",
            members: [],
            totalKeystrokes: 0,
            lastConnected: nil,
            vendorID: 0x1111,
            productID: 0x2222,
            locationID: 0x3333,
            hasMultipleVendorIDs: true,
            hasMultipleProductIDs: false,
            hasMultipleLocationIDs: true
        )

        let metadata = KeyboardIdentitySummaryMetadata(identity: identity)

        XCTAssertEqual(metadata.vendorID, .multiple)
        XCTAssertEqual(metadata.productID, .value(0x2222))
        XCTAssertEqual(metadata.locationID, .multiple)
    }

    func testMutationReloadsAfterSaveAndSurfacesReloadFailure() async {
        enum ReloadFailure: Error { case injected }
        var events: [String] = []

        do {
            _ = try await KeyboardIdentityMutationCoordinator.perform(
                mutation: {
                    events.append("save")
                    return "identity-id"
                },
                reload: {
                    events.append("reload")
                    throw ReloadFailure.injected
                }
            )
            XCTFail("Expected reload failure")
        } catch let error as KeyboardIdentityMutationError {
            XCTAssertEqual(events, ["save", "reload"])
            guard case let .reloadFailed(underlying) = error else {
                return XCTFail("Expected wrapped reload failure")
            }
            XCTAssertTrue(underlying is ReloadFailure)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMutationSkipsReloadWhenSaveFails() async {
        enum SaveFailure: Error { case injected }
        var reloaded = false

        do {
            _ = try await KeyboardIdentityMutationCoordinator.perform(
                mutation: { () -> String in throw SaveFailure.injected },
                reload: { reloaded = true }
            )
            XCTFail("Expected save failure")
        } catch SaveFailure.injected {
            XCTAssertFalse(reloaded)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func deviceRow(
        key: String,
        vendorID: Int,
        productID: Int,
        identityID: String?
    ) -> KeyboardIdentityDeviceRow {
        KeyboardIdentityDeviceRow(
            device: makeDeviceMetadata(
                key: key,
                name: key,
                transport: "USB",
                vendorID: vendorID,
                productID: productID
            ),
            lifetimeKeystrokes: 0,
            identityID: identityID,
            isConnected: false
        )
    }
}
