import Foundation
import SwiftData

@Model
final class KeyboardIdentity {
    @Attribute(.unique) var identityID: String
    var displayName: String
    var createdAt: Date
    var updatedAt: Date

    init(identityID: String = UUID().uuidString, displayName: String,
         createdAt: Date = .now, updatedAt: Date = .now) {
        self.identityID = identityID
        self.displayName = displayName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@Model
final class KeyboardIdentityMember {
    @Attribute(.unique) var deviceKey: String
    var identityID: String
    var assignedAt: Date
    var soundScopeSelectedBeforeGrouping: Bool

    init(deviceKey: String, identityID: String, assignedAt: Date = .now,
         soundScopeSelectedBeforeGrouping: Bool) {
        self.deviceKey = deviceKey
        self.identityID = identityID
        self.assignedAt = assignedAt
        self.soundScopeSelectedBeforeGrouping = soundScopeSelectedBeforeGrouping
    }
}
