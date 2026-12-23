import XCTest
@testable import RuaKey

final class KeyboardIdentityPresentationTests: XCTestCase {
    func testMergeSuggestionRequiresKnownModelAndNameAndStaysOptional() {
        func row(_ id: String, _ name: String, _ vendor: Int, _ count: Int) -> KeyboardIdentityDeviceRow {
            .init(device: makeDeviceMetadata(key: id, name: name, vendorID: vendor, productID: 5,
                                             locationID: nil, lastSeenAt: .distantPast),
                  lifetimeKeystrokes: count, identityID: nil, isConnected: false)
        }
        let rows = [row("a", "Desk", 1, 1), row("b", "desk", 1, 9), row("c", "Travel", 1, 99),
                    row("d", "Desk", 0, 60), row("e", "Desk", 0, 59)]
        let model = KeyboardIdentityPresentation(identities: [], individualKeyboards: rows)
        XCTAssertEqual(model.suggestedMerge.map(\.id), ["b", "a"])
        XCTAssertTrue(model.hasSortableRows)
        XCTAssertTrue(model.identities.isEmpty)
        XCTAssertFalse(KeyboardIdentityPresentation(identities: [], individualKeyboards: [rows[0]]).hasSortableRows)
    }

    func testMakeSeparatesIdentitiesFromUnassignedDevicesAndDerivesIdentityValues() {
        let early = localDate(2026, 8, 1)
        let late = localDate(2026, 8, 2)
        let snapshot = KeyboardIdentitySnapshot(
            identitiesByID: [
                "desk": .init(id: "desk", displayName: "Desk", createdAt: .distantPast, updatedAt: .distantPast),
                "travel": .init(id: "travel", displayName: "Travel", createdAt: .distantPast, updatedAt: .distantPast)
            ],
            identityIDByDeviceKey: ["a": "desk", "b": "desk"],
            memberKeysByIdentityID: ["desk": ["a", "b"], "travel": []],
            devicesByKey: [
                "a": makeDeviceMetadata(key: "a", name: "Alpha", vendorID: 9, productID: 20, locationID: nil, lastSeenAt: early),
                "b": makeDeviceMetadata(key: "b", name: "Beta", vendorID: 2, productID: 10, locationID: 40, lastSeenAt: late),
                "c": makeDeviceMetadata(key: "c", name: "Carry", vendorID: 7, productID: 8, locationID: nil, lastSeenAt: early)
            ]
        )

        let presentation = KeyboardIdentityPresentation.make(
            snapshot: snapshot,
            lifetimeTotals: ["a": 12, "b": 8, "c": 4],
            connectedDeviceKeys: ["b"],
            sortKey: .totalKeystrokes,
            direction: .descending
        )

        XCTAssertEqual(presentation.identities.map(\.id), ["desk", "travel"])
        XCTAssertEqual(presentation.individualKeyboards.map(\.id), ["c"])

        let desk = try! XCTUnwrap(presentation.identities.first)
        XCTAssertEqual(desk.displayName, "Desk")
        XCTAssertEqual(desk.members.map(\.id), ["a", "b"])
        XCTAssertEqual(desk.totalKeystrokes, 20)
        XCTAssertEqual(desk.lastConnected, late)
        XCTAssertEqual(desk.vendorID, 2)
        XCTAssertEqual(desk.productID, 10)
        XCTAssertEqual(desk.locationID, 40)
        XCTAssertTrue(desk.hasMultipleVendorIDs)
        XCTAssertTrue(desk.hasMultipleProductIDs)
        XCTAssertTrue(desk.hasMultipleLocationIDs, "A missing location and a concrete location are inconsistent")
        XCTAssertTrue(desk.members.contains(where: \.isConnected))
        XCTAssertEqual(presentation.identities[1].members, [])
        XCTAssertEqual(presentation.identities[1].totalKeystrokes, 0)
        XCTAssertNil(presentation.identities[1].lastConnected)
    }

    func testMakeKeepsMissingSortValuesLastForBothDirectionsAndUsesStableNameKeyTieBreakers() {
        let seen = localDate(2026, 8, 1)
        let snapshot = KeyboardIdentitySnapshot(devicesByKey: [
            "z": makeDeviceMetadata(key: "z", name: "Bravo", vendorID: 4, productID: 1, locationID: nil, lastSeenAt: seen),
            "a": makeDeviceMetadata(key: "a", name: "Alpha", vendorID: 4, productID: 1, locationID: 2, lastSeenAt: seen),
            "b": makeDeviceMetadata(key: "b", name: "Alpha", vendorID: 4, productID: 1, locationID: 1, lastSeenAt: seen)
        ])

        let ascending = KeyboardIdentityPresentation.make(
            snapshot: snapshot, lifetimeTotals: [:], connectedDeviceKeys: [],
            sortKey: .locationID, direction: .ascending
        )
        let descending = KeyboardIdentityPresentation.make(
            snapshot: snapshot, lifetimeTotals: [:], connectedDeviceKeys: [],
            sortKey: .locationID, direction: .descending
        )

        XCTAssertEqual(ascending.individualKeyboards.map(\.id), ["b", "a", "z"])
        XCTAssertEqual(descending.individualKeyboards.map(\.id), ["a", "b", "z"])

        let tied = KeyboardIdentityPresentation.make(
            snapshot: snapshot, lifetimeTotals: [:], connectedDeviceKeys: [],
            sortKey: .vendorID, direction: .ascending
        )
        XCTAssertEqual(tied.individualKeyboards.map(\.id), ["a", "b", "z"])
    }

    func testMakeSortsIdentityContainersByRequestedKeysAndKeepsEmptyIdentityLast() {
        let older = localDate(2026, 8, 1)
        let newer = localDate(2026, 8, 2)
        let snapshot = KeyboardIdentitySnapshot(
            identitiesByID: [
                "desk": .init(id: "desk", displayName: "Desk", createdAt: .distantPast, updatedAt: .distantPast),
                "portable": .init(id: "portable", displayName: "Portable", createdAt: .distantPast, updatedAt: .distantPast),
                "empty": .init(id: "empty", displayName: "Empty", createdAt: .distantPast, updatedAt: .distantPast)
            ],
            identityIDByDeviceKey: ["a": "desk", "b": "portable"],
            memberKeysByIdentityID: ["desk": ["a"], "portable": ["b"], "empty": []],
            devicesByKey: [
                "a": makeDeviceMetadata(key: "a", name: "A", vendorID: 1, productID: 2, locationID: 1, lastSeenAt: older),
                "b": makeDeviceMetadata(key: "b", name: "B", vendorID: 9, productID: 8, locationID: 9, lastSeenAt: newer)
            ]
        )

        let byLast = KeyboardIdentityPresentation.make(
            snapshot: snapshot, lifetimeTotals: ["a": 1, "b": 5], connectedDeviceKeys: [],
            sortKey: .lastConnected, direction: .descending
        )
        let byVID = KeyboardIdentityPresentation.make(
            snapshot: snapshot, lifetimeTotals: ["a": 1, "b": 5], connectedDeviceKeys: [],
            sortKey: .vendorID, direction: .ascending
        )

        XCTAssertEqual(byLast.identities.map(\.id), ["portable", "desk", "empty"])
        XCTAssertEqual(byVID.identities.map(\.id), ["desk", "portable", "empty"])
    }

    func testConflictsOnlyWhenBothVendorAndProductDiffer() {
        func row(_ key: String, vendorID: Int, productID: Int) -> KeyboardIdentityDeviceRow {
            KeyboardIdentityDeviceRow(
                device: makeDeviceMetadata(key: key, name: key, vendorID: vendorID, productID: productID),
                lifetimeKeystrokes: 0, identityID: nil, isConnected: false
            )
        }

        let incoming = row("in", vendorID: 1, productID: 2)
        XCTAssertTrue(KeyboardIdentityPresentation.conflicts(
            incoming: incoming, targetMembers: [row("same", vendorID: 1, productID: 2)]
        ).isEmpty)
        XCTAssertTrue(KeyboardIdentityPresentation.conflicts(
            incoming: incoming, targetMembers: [row("sameVendor", vendorID: 1, productID: 9)]
        ).isEmpty)
        XCTAssertTrue(KeyboardIdentityPresentation.conflicts(
            incoming: incoming, targetMembers: [row("sameProduct", vendorID: 9, productID: 2)]
        ).isEmpty)
        XCTAssertEqual(KeyboardIdentityPresentation.conflicts(
            incoming: incoming,
            targetMembers: [row("different", vendorID: 9, productID: 9), row("sameProduct", vendorID: 8, productID: 2)]
        ).map(\.id), ["different"])
    }
}
