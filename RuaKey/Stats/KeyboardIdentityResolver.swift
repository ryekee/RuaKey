import Foundation

struct KeyboardDeviceMetadata: Equatable, Sendable {
    let deviceKey: String
    let displayName: String
    let transport: String
    let vendorID: Int
    let productID: Int
    let serialNumber: String?
    let locationID: Int?
    let firstSeenAt: Date
    let lastSeenAt: Date
}

struct KeyboardIdentityValue: Equatable, Sendable {
    let id: String
    let displayName: String
    let createdAt: Date
    let updatedAt: Date
}

struct KeyboardIdentitySnapshot: Equatable, Sendable {
    var identitiesByID: [String: KeyboardIdentityValue] = [:]
    var identityIDByDeviceKey: [String: String] = [:]
    var memberKeysByIdentityID: [String: Set<String>] = [:]
    var devicesByKey: [String: KeyboardDeviceMetadata] = [:]

    static let empty = KeyboardIdentitySnapshot()
}

struct KeyboardIdentityResolver: Sendable {
    private static let identityPrefix = "identity:"

    let snapshot: KeyboardIdentitySnapshot

    func canonicalID(for deviceKey: String) -> String {
        guard let identityID = identityID(for: deviceKey) else { return deviceKey }
        return Self.identityPrefix + identityID
    }

    func displayName(for deviceKeyOrCanonicalID: String) -> String {
        if let identityID = identityID(for: deviceKeyOrCanonicalID) {
            return snapshot.identitiesByID[identityID]?.displayName ?? deviceKeyOrCanonicalID
        }
        return snapshot.devicesByKey[deviceKeyOrCanonicalID]?.displayName ?? deviceKeyOrCanonicalID
    }

    func transport(for deviceKey: String) -> String {
        transport(forCanonicalID: canonicalID(for: deviceKey))
    }

    func transport(forCanonicalID canonicalID: String) -> String {
        if identityID(for: canonicalID) != nil {
            let transports = Set(
                memberKeys(for: canonicalID).compactMap { snapshot.devicesByKey[$0]?.transport.lowercased() }
            )
            switch transports.count {
            case 0: return ""
            case 1: return transports.first ?? ""
            default: return "multiple"
            }
        }
        return snapshot.devicesByKey[canonicalID]?.transport.lowercased() ?? ""
    }

    func memberKeys(for canonicalID: String) -> Set<String> {
        if let identityID = identityID(for: canonicalID) {
            return snapshot.memberKeysByIdentityID[identityID] ?? []
        }
        return canonicalID.hasPrefix(Self.identityPrefix) ? [] : [canonicalID]
    }

    private func identityID(for deviceKeyOrCanonicalID: String) -> String? {
        let identityID: String
        if deviceKeyOrCanonicalID.hasPrefix(Self.identityPrefix) {
            identityID = String(deviceKeyOrCanonicalID.dropFirst(Self.identityPrefix.count))
        } else {
            guard let mappedIdentityID = snapshot.identityIDByDeviceKey[deviceKeyOrCanonicalID] else {
                return nil
            }
            identityID = mappedIdentityID
        }
        return snapshot.identitiesByID[identityID] == nil ? nil : identityID
    }
}
