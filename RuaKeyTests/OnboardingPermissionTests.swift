import XCTest
@testable import RuaKey

@MainActor
final class OnboardingPermissionTests: XCTestCase {
    func testOnlyDeniedPermissionRequiresOnboarding() {
        XCTAssertFalse(AppState.PermissionState.unknown.requiresOnboarding)
        XCTAssertFalse(AppState.PermissionState.granted.requiresOnboarding)
        XCTAssertTrue(AppState.PermissionState.denied.requiresOnboarding)
    }
}
