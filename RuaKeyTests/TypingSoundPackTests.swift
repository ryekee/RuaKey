import XCTest
@testable import RuaKey

final class TypingSoundPackTests: XCTestCase {
    func testUnavailablePackRestoresDefault() {
        for savedID in [nil, "", "removed-pack"] {
            XCTAssertEqual(TypingSoundPlayer.restoredPackID(savedID), "cream")
        }
    }

    func testAvailablePacksKeepTheirSelection() {
        for pack in TypingSoundPlayer.packs {
            XCTAssertEqual(TypingSoundPlayer.restoredPackID(pack.id), pack.id)
        }
    }

    func testMenuMatchesBundledSoundPacks() throws {
        let directory = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("Sounds")
        let configs = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("config.json").path) }
        let ids = TypingSoundPlayer.packs.map(\.id)
        XCTAssertEqual(ids.sorted(), configs.map(\.lastPathComponent).sorted())
        XCTAssertTrue(ids.contains(TypingSoundPlayer.defaultPackID))
    }
}
