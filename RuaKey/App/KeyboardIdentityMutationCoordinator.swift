import Foundation

enum KeyboardIdentityMutationError: Error {
    case reloadFailed(any Error)
}

/// Application-layer save → reload boundary shared by every Identity command.
/// A successful save is never reported as a save failure merely because projection reload failed.
enum KeyboardIdentityMutationCoordinator {
    @MainActor
    static func perform<Result>(
        mutation: () throws -> Result,
        reload: () async throws -> Void
    ) async throws -> Result {
        let result = try mutation()
        do {
            try await reload()
        } catch {
            throw KeyboardIdentityMutationError.reloadFailed(error)
        }
        return result
    }
}
