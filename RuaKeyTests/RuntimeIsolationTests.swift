import XCTest
import SwiftData
@testable import RuaKey

final class RuntimeIsolationTests: XCTestCase {
    @MainActor func testIdleThresholdSetterDoesNotReenterAndClampsPersistedValues() {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "briefIdleMinutes")
        defer {
            if let original { defaults.set(original, forKey: "briefIdleMinutes") }
            else { defaults.removeObject(forKey: "briefIdleMinutes") }
        }
        let app = AppState()
        // Exercise the real @Observable setter reached by the HUD settings slider.
        for input in Array(1...30) + Array((1...30).reversed()) + [0, Int.min, 31, Int.max, 5, 5] {
            app.briefIdleMinutes = input
            XCTAssertEqual(app.briefIdleMinutes, min(30, max(1, input)))
            XCTAssertEqual(defaults.integer(forKey: "briefIdleMinutes"), app.briefIdleMinutes)
        }
    }

    @MainActor func testUnitTestHostNeverOpensTheUserStore() {
        XCTAssertTrue(DataStore.shared.container.configurations.allSatisfy(\.isStoredInMemoryOnly))
    }

    @MainActor func testAppStateUsesIsolatedIdentityPreferences() {
        let previousApp = RuaKeyAppDelegate.sharedAppState
        defer { RuaKeyAppDelegate.sharedAppState = previousApp }
        XCTAssertTrue(AppState().keyboardIdentityStore.usesIsolatedPreferences)
    }

    @MainActor func testIsolatedIdentityRecoveryDoesNotConsumeExternalSoundPreferences() throws {
        let suite = "RuaKeyTests.IdentityIsolation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let token = "identity:external-keyboard"
        let journal = KeyboardIdentityStore.SoundMutationJournal(
            beforeTokens: [token], afterTokens: [], expectedState: .identityTablesEmpty
        )
        let journalData = try JSONEncoder().encode(journal)
        defaults.set([token], forKey: KeyboardIdentityStore.scopedDevicesKey)
        defaults.set(journalData, forKey: KeyboardIdentityStore.pendingSoundMutationKey)

        let store = KeyboardIdentityStore(container: try TestDB.container(), defaults: defaults,
                                          isolatePreferences: true)
        _ = try store.snapshot()
        XCTAssertTrue(store.selectedSoundTokens().isEmpty)
        XCTAssertEqual(defaults.stringArray(forKey: KeyboardIdentityStore.scopedDevicesKey), [token])
        XCTAssertEqual(defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey), journalData)
    }
}
