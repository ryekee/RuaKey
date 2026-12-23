import Foundation

enum KeyboardIdentitySortKey: String, CaseIterable, Identifiable, Sendable {
    case lastConnected
    case totalKeystrokes
    case vendorID
    case productID
    case locationID

    var id: String { rawValue }
}

enum KeyboardIdentitySortDirection: String, Sendable {
    case ascending
    case descending
}

struct KeyboardIdentityDeviceRow: Identifiable, Equatable, Sendable {
    var id: String { device.deviceKey }

    let device: KeyboardDeviceMetadata
    let lifetimeKeystrokes: Int
    let identityID: String?
    let isConnected: Bool
}

struct KeyboardIdentitySectionRow: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let members: [KeyboardIdentityDeviceRow]
    let totalKeystrokes: Int
    let lastConnected: Date?
    let vendorID: Int?
    let productID: Int?
    let locationID: Int?
    let hasMultipleVendorIDs: Bool
    let hasMultipleProductIDs: Bool
    let hasMultipleLocationIDs: Bool
}

struct KeyboardIdentityPresentation: Equatable, Sendable {
    let identities: [KeyboardIdentitySectionRow]
    let individualKeyboards: [KeyboardIdentityDeviceRow]

    static func make(
        snapshot: KeyboardIdentitySnapshot,
        lifetimeTotals: [String: Int],
        connectedDeviceKeys: Set<String>,
        sortKey: KeyboardIdentitySortKey,
        direction: KeyboardIdentitySortDirection
    ) -> Self {
        let validIdentityIDs = Set(snapshot.identitiesByID.keys)
        let assignedIdentityIDByDeviceKey = snapshot.identityIDByDeviceKey.filter {
            validIdentityIDs.contains($0.value)
        }

        let deviceRows = snapshot.devicesByKey.values.map { device in
            KeyboardIdentityDeviceRow(
                device: device,
                lifetimeKeystrokes: lifetimeTotals[device.deviceKey, default: 0],
                identityID: assignedIdentityIDByDeviceKey[device.deviceKey],
                isConnected: connectedDeviceKeys.contains(device.deviceKey)
            )
        }
        let deviceRowsByKey = Dictionary(uniqueKeysWithValues: deviceRows.map { ($0.id, $0) })

        let identities = snapshot.identitiesByID.values.map { identity in
            let memberKeys = snapshot.memberKeysByIdentityID[identity.id, default: []]
            let members = sortDevices(
                memberKeys.compactMap { key in
                    guard assignedIdentityIDByDeviceKey[key] == identity.id else { return nil }
                    return deviceRowsByKey[key]
                },
                sortKey: sortKey,
                direction: direction
            )

            return KeyboardIdentitySectionRow(
                id: identity.id,
                displayName: identity.displayName,
                members: members,
                totalKeystrokes: members.reduce(0) { $0 + $1.lifetimeKeystrokes },
                lastConnected: members.map(\.device.lastSeenAt).max(),
                vendorID: firstValue(in: members, keyPath: \.device.vendorID),
                productID: firstValue(in: members, keyPath: \.device.productID),
                locationID: firstValue(in: members, keyPath: \.device.locationID),
                hasMultipleVendorIDs: hasMultipleValues(in: members, keyPath: \.device.vendorID),
                hasMultipleProductIDs: hasMultipleValues(in: members, keyPath: \.device.productID),
                hasMultipleLocationIDs: hasMultipleValues(in: members, keyPath: \.device.locationID)
            )
        }

        return Self(
            identities: sortIdentities(identities, sortKey: sortKey, direction: direction),
            individualKeyboards: sortDevices(
                deviceRows.filter { $0.identityID == nil },
                sortKey: sortKey,
                direction: direction
            )
        )
    }

    var hasSortableRows: Bool {
        individualKeyboards.count > 1 || identities.count > 1 || identities.contains { $0.members.count > 1 }
    }

    /// Only propose an exact model match. The user can opt out or select other devices.
    var suggestedMerge: [KeyboardIdentityDeviceRow] {
        let candidates = individualKeyboards.sorted { $0.lifetimeKeystrokes > $1.lifetimeKeystrokes }
        for row in candidates where row.device.vendorID > 0 && row.device.productID > 0 {
            let matches = candidates.filter {
                $0.device.vendorID == row.device.vendorID &&
                $0.device.productID == row.device.productID &&
                $0.device.displayName.localizedCaseInsensitiveCompare(row.device.displayName) == .orderedSame
            }
            if matches.count > 1 { return matches }
        }
        return []
    }

    static func conflicts(
        incoming: KeyboardIdentityDeviceRow,
        targetMembers: [KeyboardIdentityDeviceRow]
    ) -> [KeyboardIdentityDeviceRow] {
        targetMembers.filter {
            incoming.device.vendorID != $0.device.vendorID
                && incoming.device.productID != $0.device.productID
        }
    }

    private static func sortDevices(
        _ rows: [KeyboardIdentityDeviceRow],
        sortKey: KeyboardIdentitySortKey,
        direction: KeyboardIdentitySortDirection
    ) -> [KeyboardIdentityDeviceRow] {
        rows.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sortKey {
            case .lastConnected:
                comparison = compare(lhs.device.lastSeenAt, rhs.device.lastSeenAt, direction: direction)
            case .totalKeystrokes:
                comparison = compare(lhs.lifetimeKeystrokes, rhs.lifetimeKeystrokes, direction: direction)
            case .vendorID:
                comparison = compare(lhs.device.vendorID, rhs.device.vendorID, direction: direction)
            case .productID:
                comparison = compare(lhs.device.productID, rhs.device.productID, direction: direction)
            case .locationID:
                comparison = compare(lhs.device.locationID, rhs.device.locationID, direction: direction)
            }
            return comparison == .orderedSame
                ? tieBreak(lhs.device.displayName, lhs.id, rhs.device.displayName, rhs.id)
                : comparison == .orderedAscending
        }
    }

    private static func sortIdentities(
        _ rows: [KeyboardIdentitySectionRow],
        sortKey: KeyboardIdentitySortKey,
        direction: KeyboardIdentitySortDirection
    ) -> [KeyboardIdentitySectionRow] {
        rows.sorted { lhs, rhs in
            if lhs.members.isEmpty != rhs.members.isEmpty {
                return !lhs.members.isEmpty
            }

            let comparison: ComparisonResult
            switch sortKey {
            case .lastConnected:
                comparison = compare(lhs.lastConnected, rhs.lastConnected, direction: direction)
            case .totalKeystrokes:
                comparison = compare(lhs.totalKeystrokes, rhs.totalKeystrokes, direction: direction)
            case .vendorID:
                comparison = compare(lhs.vendorID, rhs.vendorID, direction: direction)
            case .productID:
                comparison = compare(lhs.productID, rhs.productID, direction: direction)
            case .locationID:
                comparison = compare(lhs.locationID, rhs.locationID, direction: direction)
            }
            return comparison == .orderedSame
                ? tieBreak(lhs.displayName, lhs.id, rhs.displayName, rhs.id)
                : comparison == .orderedAscending
        }
    }

    private static func compare<T: Comparable>(
        _ lhs: T?,
        _ rhs: T?,
        direction: KeyboardIdentitySortDirection
    ) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil):
            return .orderedSame
        case (nil, _):
            return .orderedDescending
        case (_, nil):
            return .orderedAscending
        case let (lhs?, rhs?) where lhs == rhs:
            return .orderedSame
        case let (lhs?, rhs?):
            let ascending = lhs < rhs
            if direction == .ascending {
                return ascending ? .orderedAscending : .orderedDescending
            }
            return ascending ? .orderedDescending : .orderedAscending
        }
    }

    private static func tieBreak(_ lhsName: String, _ lhsID: String, _ rhsName: String, _ rhsID: String) -> Bool {
        let nameOrder = lhsName.localizedCaseInsensitiveCompare(rhsName)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return lhsID < rhsID
    }

    private static func firstValue<T: Comparable>(
        in rows: [KeyboardIdentityDeviceRow],
        keyPath: KeyPath<KeyboardIdentityDeviceRow, T>
    ) -> T? {
        rows.map { $0[keyPath: keyPath] }.sorted().first
    }

    private static func firstValue<T: Comparable>(
        in rows: [KeyboardIdentityDeviceRow],
        keyPath: KeyPath<KeyboardIdentityDeviceRow, T?>
    ) -> T? {
        rows.compactMap { $0[keyPath: keyPath] }.sorted().first
    }

    private static func hasMultipleValues<T: Hashable>(
        in rows: [KeyboardIdentityDeviceRow],
        keyPath: KeyPath<KeyboardIdentityDeviceRow, T>
    ) -> Bool {
        Set(rows.map { $0[keyPath: keyPath] }).count > 1
    }

    private static func hasMultipleValues<T: Hashable>(
        in rows: [KeyboardIdentityDeviceRow],
        keyPath: KeyPath<KeyboardIdentityDeviceRow, T?>
    ) -> Bool {
        Set(rows.map { $0[keyPath: keyPath] }).count > 1
    }
}
